import SwiftUI

/// Like the selected list and folder, this lives above the browser window.
/// It is deliberately not observable: changing rows must not invalidate Library.
@MainActor
final class LibraryPosterViewport {
    struct Scope: Equatable {
        let list: UserLibraryEntry.ListType
        let folderID: String?
        let sort: LibrarySortOption
        let query: LibraryTextFilter.Query

        fileprivate var location: Location { .init(list: list, folderID: folderID) }
    }

    fileprivate struct Location: Hashable {
        let list: UserLibraryEntry.ListType
        let folderID: String?
    }

    private struct Bookmark {
        let scope: Scope
        let candidates: [String]
    }

    private struct Surface {
        let owner: UUID
        let scope: Scope
        let ids: [String]
        let indexByID: [String: Int]

        init(owner: UUID, scope: Scope, ids: [String]) {
            self.owner = owner
            self.scope = scope
            self.ids = ids
            indexByID = Dictionary(ids.enumerated().map { ($0.element, $0.offset) },
                                   uniquingKeysWith: { first, _ in first })
        }
    }

    private static let locationLimit = 64
    private var bookmarks: [Location: Bookmark] = [:]
    private var recentLocations: [Location] = []
    private var surface: Surface?

    fileprivate func keepsLeadingBookmark(in ids: [String], scope: Scope, owner: UUID) -> Bool {
        guard let surface, surface.owner == owner, surface.scope == scope,
              let bookmark = bookmarks[scope.location], bookmark.scope == scope,
              let anchor = bookmark.candidates.first, let index = surface.indexByID[anchor],
              ids.indices.contains(index) else { return false }
        return surface.ids.prefix(through: index).elementsEqual(ids.prefix(through: index))
    }

    func attach(owner: UUID, scope: Scope, ids: [String]) -> String? {
        let next = Surface(owner: owner, scope: scope, ids: ids)
        surface = next
        guard !ids.isEmpty else { return nil }
        let location = scope.location
        // Bound folder history without doing recency work on scroll callbacks.
        recentLocations.removeAll { $0 == location }
        recentLocations.append(location)
        if recentLocations.count > Self.locationLimit {
            bookmarks[recentLocations.removeFirst()] = nil
        }
        guard let bookmark = bookmarks[location], bookmark.scope == scope,
              let target = bookmark.candidates.first(where: { next.indexByID[$0] != nil }) else {
            bookmarks[location] = nil
            return nil
        }
        remember(target, owner: owner)
        return target == ids.first ? nil : target
    }

    func remember(_ id: String, owner: UUID) {
        guard let surface, surface.owner == owner, let index = surface.indexByID[id] else { return }
        var candidates = [id]
        // If the viewer removes/moves this card, keep them beside it rather
        // than jumping to the start or to an unrelated index after a re-sort.
        if index + 1 < surface.ids.count { candidates.append(surface.ids[index + 1]) }
        if index > 0 { candidates.append(surface.ids[index - 1]) }
        bookmarks[surface.scope.location] = .init(scope: surface.scope, candidates: candidates)
    }

    func rememberVisible(_ ids: [String], owner: UUID) {
        guard let surface, surface.owner == owner else { return }
        var first = surface.ids.endIndex
        for id in ids {
            if let index = surface.indexByID[id] { first = min(first, index) }
        }
        if first < surface.ids.endIndex { remember(surface.ids[first], owner: owner) }
    }

    func detach(owner: UUID) {
        if surface?.owner == owner { surface = nil }
    }

    func owns(owner: UUID) -> Bool { surface?.owner == owner }

    func reset() {
        surface = nil
        bookmarks.removeAll()
        recentLocations.removeAll()
    }
}

/// The viewer owns an in-progress gesture, even when the grid reloads in
/// the middle of it. Bookmark recovery must not interrupt that movement.
struct LibraryPosterScrollRestoration {
    private var phase: ScrollPhase = .idle
    private var pendingTarget: String?
    private var awaitingTarget: String?

    mutating func prepare(target: String?) {
        awaitingTarget = nil
        pendingTarget = phase == .idle ? target : nil
    }

    mutating func phaseChanged(to next: ScrollPhase) {
        let wasAnimating = phase == .animating
        phase = next
        if next == .tracking || next == .interacting || next == .decelerating {
            pendingTarget = nil
            awaitingTarget = nil
        } else if next == .idle && wasAnimating {
            awaitingTarget = nil
        }
    }

    mutating func takeTarget() -> String? {
        guard phase == .idle, let target = pendingTarget else { return nil }
        pendingTarget = nil
        awaitingTarget = target
        return target
    }

    mutating func shouldRemember(visible ids: [String]) -> Bool {
        guard let target = pendingTarget ?? awaitingTarget else { return true }
        if ids.contains(target) {
            // If it was still pending, the layout already kept it visible.
            // Don't issue a redundant scroll or replace it with a neighbour.
            pendingTarget = nil
            awaitingTarget = nil
        }
        return false
    }
}

@MainActor
final class LibraryPosterScrollSession {
    struct Layout: Equatable {
        let scope: LibraryPosterViewport.Scope
        let ids: [String]
        let minimumWidth: CGFloat
        let spacing: CGFloat
        let textSize: DynamicTypeSize
        var ratingsInCaption = false

        func hasSameGrid(as other: Self) -> Bool {
            scope == other.scope && minimumWidth == other.minimumWidth &&
                spacing == other.spacing && textSize == other.textSize
                && ratingsInCaption == other.ratingsInCaption
        }
    }

    typealias Ownership = BrowserScrollCallbackOwner<Layout>
    private let ownership = Ownership()
    private weak var viewport: LibraryPosterViewport?
    private var restoration = LibraryPosterScrollRestoration()

    func attach(_ input: Ownership.Input, viewport: LibraryPosterViewport, replacing previous: Ownership.Lease?) -> Ownership.Lease? {
        let sameViewport = self.viewport === viewport
        let previousWasLive = previous.map(accepts) == true
        guard let lease = ownership.renew(input, replacing: previous, live: previousWasLive) else { return nil }
        if !sameViewport {
            if let previous { self.viewport?.detach(owner: previous.owner) }
            restoration = .init()
        }
        self.viewport = viewport
        let layout = input.layout
        let keepsMountedAnchor = sameViewport && previousWasLive && previous.map {
            $0.input.layout.hasSameGrid(as: layout) &&
                viewport.keepsLeadingBookmark(in: layout.ids, scope: layout.scope, owner: $0.owner)
        } == true
        let target = viewport.attach(owner: lease.owner, scope: layout.scope, ids: layout.ids)
        // Edits below the anchor still renew callbacks and update neighbours.
        // Leave the live offset and any already-issued restore alone.
        if keepsMountedAnchor { return lease }
        // Only a new folder, list, sort or query explicitly starts over.
        // A same-scope refresh without a surviving neighbour can clamp itself.
        let previousLayout = sameViewport ? previous?.input.layout : nil
        let first = previousLayout.map { $0.scope != layout.scope } == true ? layout.ids.first : nil
        restoration.prepare(target: target ?? first)
        return lease
    }

    func accepts(_ lease: Ownership.Lease) -> Bool {
        ownership.represents(lease) && viewport?.owns(owner: lease.owner) == true
    }

    func visibleChanged(_ ids: [String], lease: Ownership.Lease) {
        guard accepts(lease), restoration.shouldRemember(visible: ids) else { return }
        viewport?.rememberVisible(ids, owner: lease.owner)
    }

    func phaseChanged(_ phase: ScrollPhase, lease: Ownership.Lease) {
        guard accepts(lease) else { return }
        restoration.phaseChanged(to: phase)
    }

    func takeRestore(lease: Ownership.Lease) -> String? {
        guard accepts(lease) else { return nil }
        return restoration.takeTarget()
    }

    func detach(_ lease: Ownership.Lease) -> Bool {
        guard ownership.retire(lease) else { return false }
        viewport?.detach(owner: lease.owner)
        viewport = nil
        restoration = .init()
        return true
    }
}

struct LibraryPosterWorkspace<Cards: View>: View {
    let viewport: LibraryPosterViewport
    let scope: LibraryPosterViewport.Scope
    let ids: [String]
    let minimumWidth: CGFloat
    let spacing: CGFloat
    @ViewBuilder let cards: () -> Cards
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.browserCoveredByHostedPlayback) private var covered

    @State private var session = LibraryPosterScrollSession()
    @State private var installed: LibraryPosterScrollSession.Ownership.Lease?
    var body: some View {
        let layout = LibraryPosterScrollSession.Layout(scope: scope, ids: ids, minimumWidth: minimumWidth,
            spacing: spacing, textSize: dynamicTypeSize,
            ratingsInCaption: VPAppearanceStore.shared.preferences.posterRatings.resolved(for: dynamicTypeSize) == .caption)
        let request: LibraryPosterScrollSession.Ownership.Input? = covered ? nil : .init(viewport: ObjectIdentifier(viewport), layout: layout)
        let previous = installed
        let rendered = request != nil && previous?.input == request ? previous : nil
        ScrollViewReader { proxy in
            ScrollView {
                let column = GridItem(.adaptive(minimum: minimumWidth), spacing: spacing, alignment: .topLeading)
                LazyVGrid(columns: [column], spacing: spacing) {
                    cards()
                }
                .scrollTargetLayout()
                .padding(.horizontal, LibraryGridPolicy.horizontalPadding)
                .padding(.top, LibraryGridPolicy.topContentPadding)
                .padding(.bottom, LibraryGridPolicy.bottomContentPadding)
            }
            .onAppear { update(request, replacing: previous) }
            .onChange(of: request) { _, request in update(request, replacing: previous) }
            .onDisappear { update(nil, replacing: previous) }
            .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.25) { ids in
                if let rendered { session.visibleChanged(ids, lease: rendered) }
            }
            .onScrollPhaseChange { _, phase in
                if let rendered { session.phaseChanged(phase, lease: rendered) }
            }
            .task(id: rendered?.owner) {
                guard let rendered else { return }
                // The lazy grid needs its current targets before the jump.
                await Task.yield()
                guard !Task.isCancelled, let id = session.takeRestore(lease: rendered) else { return }
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) { proxy.scrollTo(id, anchor: .top) }
            }
        }
    }

    private func update(_ request: LibraryPosterScrollSession.Ownership.Input?, replacing previous: LibraryPosterScrollSession.Ownership.Lease?) {
        if let request {
            if let next = session.attach(request, viewport: viewport, replacing: previous) { installed = next }
        } else if let previous, session.detach(previous) {
            installed = nil
        }
    }
}
