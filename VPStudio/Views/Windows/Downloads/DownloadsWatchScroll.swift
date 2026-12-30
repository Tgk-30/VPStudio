import SwiftUI

@MainActor
final class DownloadWatchScrollSession {
    struct Layout: Equatable {
        let scope: UInt64
        let targets: [DownloadWatchScrollTarget]
        let headlinePending: Bool
    }

    typealias Ownership = BrowserScrollCallbackOwner<Layout>
    private let ownership = Ownership()
    private weak var viewport: DownloadWatchViewport?
    private var restoring: DownloadWatchScrollTarget?
    private var issuedRestore = false
    private var userScrolling = false

    func attach(_ input: Ownership.Input, viewport: DownloadWatchViewport, replacing previous: Ownership.Lease?) -> Ownership.Lease? {
        let sameViewport = self.viewport === viewport
        guard let lease = ownership.renew(input, replacing: previous, live: previous.map(accepts) == true) else { return nil }
        if !sameViewport {
            if let previous { self.viewport?.detach(owner: previous.owner) }
            userScrolling = false
            restoring = nil
        }
        let layout = input.layout
        let prior = sameViewport ? previous?.input.layout : nil
        let wasWaiting = sameViewport && previous.map { viewport.waitsForHeadline(owner: $0.owner) } == true
        let needsRestore = prior == nil || prior?.scope != layout.scope || wasWaiting ||
            prior?.targets.contains(where: \.isTitle) == false
        self.viewport = viewport
        let bookmark = viewport.attach(owner: lease.owner, scope: layout.scope, targets: layout.targets,
                                       headlinePending: needsRestore && !userScrolling && layout.headlinePending)
        // Live progress and artwork changes must not scroll the list.
        restoring = needsRestore && !userScrolling
            ? bookmark ?? (prior != nil && prior?.scope != layout.scope ? .top : nil)
            : restoring.flatMap { layout.targets.contains($0) ? $0 : nil }
        issuedRestore = false
        return lease
    }

    func accepts(_ lease: Ownership.Lease) -> Bool {
        ownership.represents(lease) && viewport?.owns(owner: lease.owner) == true
    }

    func visibleChanged(_ visible: [DownloadWatchScrollTarget], lease: Ownership.Lease) {
        guard accepts(lease) else { return }
        if let target = restoring {
            // An inserted card can be visible before we scroll it to the leading edge.
            if issuedRestore, visible.contains(target) { restoring = nil }
            return
        }
        viewport?.rememberVisible(visible, owner: lease.owner)
    }

    func phaseChanged(_ phase: ScrollPhase, lease: Ownership.Lease) {
        guard accepts(lease) else { return }
        userScrolling = phase == .tracking || phase == .interacting || phase == .decelerating
        if userScrolling {
            restoring = nil
            viewport?.cancelHeadlineRestore(owner: lease.owner)
        }
    }

    func takeRestore(lease: Ownership.Lease) -> DownloadWatchScrollTarget? {
        guard accepts(lease), !issuedRestore, let restoring else { return nil }
        issuedRestore = true
        return restoring
    }

    func detach(_ lease: Ownership.Lease) -> Bool {
        guard ownership.retire(lease) else { return false }
        viewport?.detach(owner: lease.owner)
        viewport = nil
        restoring = nil
        issuedRestore = false
        userScrolling = false
        return true
    }
}

struct DownloadsWatchScroll<Content: View>: View {
    let viewport: DownloadWatchViewport
    let scope: UInt64
    let targets: [DownloadWatchScrollTarget]
    var headlinePending = false
    let spacing: CGFloat
    let horizontalPadding: CGFloat
    let bottomPadding: CGFloat
    @ViewBuilder let content: () -> Content

    @Environment(\.browserCoveredByHostedPlayback) private var covered
    @State private var session = DownloadWatchScrollSession()
    @State private var installed: DownloadWatchScrollSession.Ownership.Lease?

    var body: some View {
        let layout = DownloadWatchScrollSession.Layout(scope: scope, targets: targets, headlinePending: headlinePending)
        let request: DownloadWatchScrollSession.Ownership.Input? = covered ? nil : .init(viewport: ObjectIdentifier(viewport), layout: layout)
        let previous = installed
        let rendered = request != nil && previous?.input == request ? previous : nil
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: spacing, content: content)
                    .scrollTargetLayout()
                    .padding(.horizontal, horizontalPadding)
                    .padding(.bottom, bottomPadding)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onAppear { update(request, replacing: previous) }
            .onChange(of: request) { _, request in update(request, replacing: previous) }
            .onDisappear { update(nil, replacing: previous) }
            .onScrollTargetVisibilityChange(idType: DownloadWatchScrollTarget.self, threshold: 0.04) { visible in
                if let rendered { session.visibleChanged(visible, lease: rendered) }
            }
            .onScrollPhaseChange { _, phase in
                if let rendered { session.phaseChanged(phase, lease: rendered) }
            }
            .task(id: rendered?.owner) {
                guard let rendered else { return }
                await Task.yield()
                guard !Task.isCancelled, let target = session.takeRestore(lease: rendered) else { return }
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) { proxy.scrollTo(target, anchor: .top) }
            }
        }
    }

    private func update(_ request: DownloadWatchScrollSession.Ownership.Input?, replacing previous: DownloadWatchScrollSession.Ownership.Lease?) {
        if let request {
            if let next = session.attach(request, viewport: viewport, replacing: previous) { installed = next }
        } else if let previous, session.detach(previous) {
            installed = nil
        }
    }
}
