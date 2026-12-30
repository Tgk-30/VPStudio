import os
import SwiftUI

/// QA only (C10): one stderr line per Home banner preload decision, written
/// where the decision is taken. Armed by `VPSTUDIO_QA_NETWORK_PATH_HOOK=1` in a
/// DEBUG QA launch; nothing is written otherwise, and release builds have no
/// sink. Position and kind only: no URL, no title.
enum DiscoverPreloadTrace {
    enum Kind: String, Sendable { case backdrop, logo }
    enum Decision: String, Sendable { case requested, skipped, cancelled }
    enum Reason: String, Sendable { case network, preference, budget, alreadyCached, rotation }

    struct Event: Equatable, Sendable {
        let banner: Int
        let kind: Kind
        let decision: Decision
        let reason: Reason?

        var line: String {
            "VPSTUDIO_QA_PRELOAD banner=\(banner) kind=\(kind.rawValue) decision=\(decision.rawValue)"
                + (reason.map { " reason=\($0.rawValue)" } ?? "")
        }
    }

    typealias Sink = @Sendable (Event) -> Void

    /// The launch's sink: stderr with the hook armed, otherwise none.
    @MainActor static let live: Sink? = {
        #if DEBUG
        guard QANetworkPathHook.isOn else { return nil }
        return lines { FileHandle.standardError.write(Data(($0 + "\n").utf8)) }
        #else
        return nil
        #endif
    }()

    #if DEBUG
    /// The banner re-evaluates its plan on every render: a decision is written
    /// once, until something different happens to that kind.
    static func lines(_ write: @escaping @Sendable (String) -> Void) -> Sink {
        let last = OSAllocatedUnfairLock<[Kind: Event]>(initialState: [:])
        return { event in
            let isNew = last.withLock { state in
                guard state[event.kind] != event else { return false }
                state[event.kind] = event
                return true
            }
            if isNew { write(event.line) }
        }
    }
    #endif
}

struct DiscoverFeaturedPreload: Equatable {
    static let storageKey = "discover.hero.smart_preloading"
    static let defaultValue = true

    let rotation: DiscoverFeaturedWorkspace.RotationRequest
    let request: SecureArtworkRequestPool.Request
    /// The next title's logo, at the banner's size, once its details name one:
    /// otherwise each turn paints the typeset title first.
    let logo: SecureArtworkRequestPool.Request?
    let generation: Int
    /// The next banner's position in the lineup (what is preloaded).
    let banner: Int

    init?(rotation: DiscoverFeaturedWorkspace.RotationRequest?, items: [MediaPreview],
          enabled: Bool, networkAllows: Bool, generation: Int, logo logoURL: (MediaPreview) -> URL? = { _ in nil }) {
        guard case .preload(let plan) = Self.decide(rotation: rotation, items: items, enabled: enabled,
            networkAllows: networkAllows, generation: generation, logo: logoURL) else { return nil }
        self = plan
    }

    private init(rotation: DiscoverFeaturedWorkspace.RotationRequest, request: SecureArtworkRequestPool.Request,
                 logo: SecureArtworkRequestPool.Request?, generation: Int, banner: Int) {
        self.rotation = rotation; self.request = request; self.logo = logo
        self.generation = generation; self.banner = banner
    }

    enum Outcome {
        case preload(DiscoverFeaturedPreload)
        /// Not preloaded, and why (a line when there is a next banner).
        case skipped(banner: Int?, DiscoverPreloadTrace.Reason)
    }

    /// The one decision: the init and the banner (with its QA line) both use it.
    static func decide(rotation: DiscoverFeaturedWorkspace.RotationRequest?, items: [MediaPreview],
                       enabled: Bool, networkAllows: Bool, generation: Int,
                       logo logoURL: (MediaPreview) -> URL? = { _ in nil }) -> Outcome {
        guard let rotation, items.count > 1, rotation.lineup == items.map(\.id),
              let current = rotation.lineup.firstIndex(of: rotation.titleID) else { return .skipped(banner: nil, .rotation) }
        let next = DiscoverHeroRotationPolicy.nextIndex(current: current, count: items.count)
        guard enabled else { return .skipped(banner: next, .preference) }
        guard networkAllows else { return .skipped(banner: next, .network) }
        guard let request = DiscoverFeaturedArtwork.primary(items[next]),
              PublicTMDBArtwork.asset(for: request.url) != nil else { return .skipped(banner: nil, .rotation) }
        // The next banner shows the artwork already on screen.
        guard request.url != DiscoverFeaturedArtwork.backdrop(items[current]),
              request.url != DiscoverFeaturedArtwork.poster(items[current]) else { return .skipped(banner: next, .alreadyCached) }
        let logo = logoURL(items[next]).flatMap { url in
            PublicTMDBArtwork.asset(for: url) == nil ? nil
                : SecureArtworkRequestPool.Request(url: url, maximumPixelSize: DiscoverFeaturedStageLayout.logoPixelSize)
        }
        return .preload(.init(rotation: rotation, request: request, logo: logo, generation: generation, banner: next))
    }

    /// The banner's plan, writing the QA line for a skip.
    static func plan(rotation: DiscoverFeaturedWorkspace.RotationRequest?, items: [MediaPreview],
                     enabled: Bool, networkAllows: Bool, generation: Int, trace: DiscoverPreloadTrace.Sink?,
                     logo logoURL: (MediaPreview) -> URL? = { _ in nil }) -> DiscoverFeaturedPreload? {
        switch decide(rotation: rotation, items: items, enabled: enabled, networkAllows: networkAllows,
                      generation: generation, logo: logoURL) {
        case .preload(let plan): return plan
        case .skipped(let banner, let reason):
            if let banner { trace?(.init(banner: banner, kind: .backdrop, decision: .skipped, reason: reason)) }
            return nil
        }
    }

    /// - Parameters:
    ///   - trace: where QA lines go (`DiscoverPreloadTrace.live` from the banner).
    ///   - cancelReason: why the banner withdrew this plan (path, preference, rotation).
    @MainActor
    func prepare(in pool: SecureArtworkRequestPool, delay: Duration = .milliseconds(1_200),
                 trace: DiscoverPreloadTrace.Sink? = nil,
                 cancelReason: () -> DiscoverPreloadTrace.Reason = { .rotation },
                 current: () -> DiscoverFeaturedPreload?) async {
        // Don't enqueue behind the initial grid. Recheck briefly for an idle
        // slot, leaving the rotation timer independent of network/decoder work.
        var pending: [(request: SecureArtworkRequestPool.Request, kind: DiscoverPreloadTrace.Kind)] =
            [(request, .backdrop)] + (logo.map { [($0, .logo)] } ?? [])
        func record(_ kind: DiscoverPreloadTrace.Kind, _ decision: DiscoverPreloadTrace.Decision,
                    _ reason: DiscoverPreloadTrace.Reason?) {
            trace?(.init(banner: banner, kind: kind, decision: decision, reason: reason))
        }
        func withdraw() {
            let reason = cancelReason()
            for item in pending { record(item.kind, .cancelled, reason) }
        }
        for _ in 0..<4 {
            do { try await Task.sleep(for: delay) } catch { withdraw(); return }
            guard !Task.isCancelled, current() == self else { withdraw(); return }
            slots: while let next = pending.first {
                if await pool.hasCachedImage(next.request, generation: generation) {
                    record(next.kind, .skipped, .alreadyCached)
                    pending.removeFirst()
                    continue
                }
                let result = await pool.preloadIfIdle(next.request, generation: generation)
                if result == .ready {
                    record(next.kind, .requested, nil)
                    pending.removeFirst()
                }
                // A withdrawn plan cancels its in-flight request: the task's
                // cancellation reaches the pool's waiter and the loader.
                guard !Task.isCancelled, current() == self else { withdraw(); return }
                switch result {
                case .busy: break slots
                case .ready: continue
                case .skipped:
                    // The pool refused the transfer (restricted path) or it failed.
                    record(next.kind, .skipped, .network)
                    pending.removeFirst()
                }
            }
            if pending.isEmpty { return }
        }
        // No idle slot in four tries: the visible grid keeps the workers.
        for item in pending { record(item.kind, .skipped, .budget) }
    }
}

/// What the banner asks the details store for: re-asked when either the
/// titles or the store's generation change.
struct DiscoverFeaturedDetailLoad: Hashable {
    let titles: [String]
    let generation: UInt64
}

struct DiscoverFeaturedStage: View {
    nonisolated static func controlsTarget(selectedID: String, gestureMoved: Bool) -> String? {
        // During paging even the nearest ID can refer to a half-visible
        // backdrop. Keep the copy mounted, but hidden and inert until idle.
        gestureMoved ? nil : selectedID
    }

    let items: [MediaPreview]
    let workspace: DiscoverFeaturedWorkspace
    let height: CGFloat
    let stacksInformation: Bool
    let isSurfaceActive: Bool
    let primaryAction: (MediaPreview) -> DiscoverFeaturedPlaybackPresentation
    let isOpening: Bool
    let onPlay: (MediaPreview, DiscoverFeaturedPlaybackPresentation) -> Void
    let onDetails: (MediaPreview) -> Void
    var recoveryIsShowing = false
    var historyRevision: UUID?
    var onManuallySelect: (String) -> Void = { _ in }
    var details: (MediaPreview) -> FeaturedTitleDetails? = { _ in nil }
    /// The details store's generation: a provider change empties it, and the
    /// title already on screen must be asked for again.
    var detailsGeneration: UInt64 = 0
    var logoLanguage: CatalogLocale.Language = .english
    var showsWatchlist = false
    /// Asks for banner extras for the title on screen and the one after it.
    var loadDetails: ([MediaPreview]) async -> Void = { _ in }

    @AppStorage(DiscoverHeroRotationPolicy.autoplayStorageKey) private var heroAutoplayEnabled = true
    @AppStorage(DiscoverFeaturedPreload.storageKey) private var smartPreloading = DiscoverFeaturedPreload.defaultValue
    @Environment(AppState.self) private var appState
    @Environment(\.artworkDemandSuspended) private var artworkSuspended
    @Environment(\.artworkViewportVisible) private var viewportVisible
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var owner: UUID?
    @State private var isVisible = false
    @State private var position = ScrollPosition(idType: String.self)
    @State private var pageGesture: PageGesture?
    @State private var pageSettlement: Task<Void, Never>?

    private struct PageGesture: Equatable {
        let id = UUID()
        let lineup: [String]
        var moved = false
    }

    private var lineup: [String] { items.map(\.id) }
    private var selectedID: String? { workspace.selectedTitle(in: lineup) }
    private var isShowingLineup: Bool {
        guard let owner else { return false }
        return workspace.isLineupPresented(owner: owner)
    }
    private var lineupSheet: Binding<Bool> {
        Binding(get: { isShowingLineup }, set: setLineupPresented)
    }
    private var reduceMotion: Bool { VPAppearanceStore.shared.preferences.motion.reducesMotion(system: systemReduceMotion) }
    private var rotationRequest: DiscoverFeaturedWorkspace.RotationRequest? {
        guard isVisible, isSurfaceActive, !isOpening, scenePhase == .active, !recoveryIsShowing,
              pageGesture == nil, let owner,
              DiscoverHeroRotationPolicy.shouldRotate(count: lineup.count, autoplayEnabled: heroAutoplayEnabled,
                                                       voiceOver: voiceOver, reduceMotion: reduceMotion) else { return nil }
        return workspace.rotationRequest(in: lineup, owner: owner)
    }

    /// Why a running preload's plan was withdrawn, for its QA line.
    private var preloadWithdrawalReason: DiscoverPreloadTrace.Reason {
        if !appState.networkMonitor.allowsArtworkPreloading { return .network }
        return smartPreloading ? .rotation : .preference
    }

    private var preload: DiscoverFeaturedPreload? {
        guard !artworkSuspended, viewportVisible, let rotationRequest else { return nil }
        return DiscoverFeaturedPreload.plan(rotation: rotationRequest, items: items, enabled: smartPreloading,
                                            networkAllows: appState.networkMonitor.allowsArtworkPreloading,
                                            generation: SecureArtworkMemoryCache.shared.generation,
                                            trace: DiscoverPreloadTrace.live) { next in
            // Stacked (large-text) banners show the typeset title, not the logo.
            stacksInformation ? nil
                : FeaturedHeroMetadataPolicy.logoURL(for: next, details: details(next), language: logoLanguage)
        }
    }

    var body: some View {
        Group {
            if let selectedID, let index = items.firstIndex(where: { $0.id == selectedID }) {
                VStack(spacing: VPSpace.tight) {
                    // Banners run edge to edge; a stacked (narrow or large-text)
                    // card and the title controls keep the page margin.
                    if stacksInformation {
                        // Long titles, progress and delayed synopses change the
                        // card's height. Keep Next in place for a second press.
                        VStack(spacing: VPSpace.tight) {
                            if items.count > 1 {
                                titleControls(selectedIndex: index, overlaysBanner: false)
                                    .accessibilitySortPriority(-1)
                            }
                            banner(for: items[index], stacks: true)
                        }
                        .padding(.horizontal, MediaRowScrollCuePolicy.horizontalEffectMargin)
                        .accessibilityElement(children: .contain)
                    } else if items.count == 1 {
                        banner(for: items[index], stacks: false)
                    } else {
                        // The title controls sit on the banner's foot, level
                        // with its actions, so the banner ends cleanly.
                        pager.overlayPreferenceValue(FeaturedPageTint.self) { tints in
                            let target = Self.controlsTarget(selectedID: selectedID, gestureMoved: pageGesture?.moved == true)
                            banner(for: items[index], stacks: false, layer: .copy(tints[selectedID]))
                                .opacity(target == nil ? 0 : 1)
                                .disabled(target == nil)
                                .allowsHitTesting(target != nil)
                                .accessibilityHidden(target == nil)
                        }
                        .overlay(alignment: .bottomTrailing) {
                            titleControls(selectedIndex: index, overlaysBanner: true)
                                .padding(.trailing, MediaRowScrollCuePolicy.horizontalEffectMargin)
                                .padding(.bottom, DiscoverFeaturedStageLayout.overlayControlsBottomInset)
                        }
                    }
                }
                .accessibilityHidden(isShowingLineup)
                .onScrollVisibilityChange(threshold: 0.35) { visible in
                    isVisible = visible
                    if !visible, let owner { workspace.cancelPendingPlay(owner: owner) }
                }
            }
        }
        .environment(\.featuredInteraction, owner.map { FeaturedInteraction(workspace: workspace, owner: $0) })
        .onChange(of: historyRevision) { _, _ in
            if let owner { workspace.cancelPendingPlay(owner: owner) }
        }
        .onChange(of: pendingAction) { _, action in
            guard let owner, let pending = workspace.pendingPlay else { return }
            guard let action else {
                workspace.cancelPendingPlay(owner: owner)
                return
            }
            if workspace.takeReadyPlay(for: pending, action: action, owner: owner) {
                open(pending.id) { onPlay($0, action) }
            }
        }
        .onAppear {
            let token = workspace.attach(lineup: lineup)
            workspace.setRecoveryPresented(recoveryIsShowing, owner: token)
            owner = token
        }
        .onChange(of: recoveryIsShowing) { _, presented in
            if let owner { workspace.setRecoveryPresented(presented, owner: owner) }
        }
        .onChange(of: lineup) { _, lineup in
            if let owner { workspace.updateLineup(lineup, owner: owner) }
        }
        .onChange(of: showsWatchlist ? lineup : [], initial: true) { _, titles in
            // Asked for before the banner turns to them, so each button starts with its answer.
            if !titles.isEmpty { appState.featuredWatchlist.learn(titles, in: appState.database) }
        }
        .onDisappear {
            if let owner { workspace.detach(owner) }
            owner = nil
            isVisible = false
            cancelPaging()
        }
        .onChange(of: isSurfaceActive) { _, active in
            if !active {
                if let owner { workspace.cancelPendingPlay(owner: owner) }
                setLineupPresented(false)
                cancelPaging()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active, let owner { workspace.cancelPendingPlay(owner: owner) }
        }
        .sheet(isPresented: lineupSheet) {
            DiscoverFeaturedLineupSheet(
                choices: DiscoverHeroPresentationPolicy.controlItems(for: items),
                selectedID: selectedID,
                compactWindow: stacksInformation,
                onSelect: { choose($0.id) },
                onDone: { setLineupPresented(false) }
            )
        }
        .task(id: DiscoverFeaturedDetailLoad(titles: detailRequest.map(\.id), generation: detailsGeneration)) {
            let request = detailRequest
            guard !request.isEmpty else { return }
            await loadDetails(request)
        }
        .task(id: preload, priority: .utility) { [preload] in
            guard let preload else { return }
            await preload.prepare(in: .shared, trace: DiscoverPreloadTrace.live,
                                  cancelReason: { self.preloadWithdrawalReason }) { self.preload }
        }
        .task(id: rotationRequest) {
            guard let request = rotationRequest else { return }
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            guard !Task.isCancelled, rotationRequest == request,
                  workspace.advance(request, in: lineup), let selectedID else { return }
            alignPager(to: selectedID, animated: true)
        }
        #if DEBUG && targetEnvironment(simulator)
        .task { await exerciseFeaturedContinuationIfRequested() }
        #endif
    }

    private var pendingAction: DiscoverFeaturedPlaybackPresentation? {
        guard let pending = workspace.pendingPlay, isSurfaceActive, scenePhase == .active,
              !isOpening, !isShowingLineup, pageGesture?.moved != true,
              selectedID == pending.id, items.contains(pending) else { return nil }
        return primaryAction(pending)
    }

    private var allowsRotationControl: Bool { !voiceOver && !reduceMotion }

    private func titleControls(selectedIndex index: Int, overlaysBanner: Bool) -> some View {
        DiscoverFeaturedTitleControls(
            choices: DiscoverHeroPresentationPolicy.controlItems(for: items),
            selectedIndex: index, autoplayEnabled: heroAutoplayEnabled && !workspace.isRotationHeldBySelection,
            allowsRotationControl: allowsRotationControl,
            onSelect: { choose($0.id) },
            onShowLineup: { setLineupPresented(true) },
            onToggleAutoplay: toggleRotation,
            rotationTemporarilyBlocked: recoveryIsShowing,
            overlaysBanner: overlaysBanner
        )
        .disabled(isOpening)
    }

    /// The selected title, then the next in rotation, so the banner's
    /// extras are usually ready before it turns.
    private var detailRequest: [MediaPreview] {
        guard isSurfaceActive, let selectedID, let index = items.firstIndex(where: { $0.id == selectedID }) else { return [] }
        let next = DiscoverHeroRotationPolicy.nextIndex(current: index, count: items.count)
        return next == index ? [items[index]] : [items[index], items[next]]
    }

    private var pager: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(items) { item in
                    banner(for: item, stacks: false, layer: .artwork)
                        .containerRelativeFrame(.horizontal)
                        .frame(height: height)
                        .limitArtworkDemandToScrollViewport()
                        // A mounted neighbour isn't on screen; VoiceOver
                        // reaches only the featured title and its controls.
                        .accessibilityHidden(item.id != selectedID)
                        .id(item.id)
                }
            }
            .scrollTargetLayout()
        }
        .scrollIndicators(.hidden)
        .scrollDisabled(isOpening)
        .scrollTargetBehavior(.paging)
        .scrollPosition($position)
        .frame(height: height)
        .onChange(of: lineup, initial: true) { _, _ in
            guard pageGesture == nil, let selectedID else { return }
            alignPager(to: selectedID, animated: false)
        }
        .onScrollPhaseChange { _, phase in handleScrollPhase(phase) }
        .onDisappear { cancelPaging() }
    }

    private func handleScrollPhase(_ phase: ScrollPhase) {
        if phase == .tracking || phase == .interacting || phase == .decelerating {
            pageSettlement?.cancel()
            pageSettlement = nil
            var gesture = pageGesture ?? PageGesture(lineup: lineup)
            if phase == .interacting || phase == .decelerating { gesture.moved = true }
            pageGesture = gesture
        } else if phase == .idle, let gesture = pageGesture {
            pageSettlement?.cancel()
            pageSettlement = Task { @MainActor in
                await Task.yield() // Let SwiftUI publish the settled page ID.
                guard !Task.isCancelled, pageGesture == gesture else { return }
                pageSettlement = nil
                if gesture.moved, gesture.lineup == lineup, let item = position.viewID(type: String.self),
                   item != selectedID {
                    choose(item, animated: false)
                } else if let selectedID, position.viewID(type: String.self) != selectedID {
                    alignPager(to: selectedID, animated: false)
                }
                pageGesture = nil
            }
        }
    }

    private func choose(_ id: String, animated: Bool = true) {
        guard let owner, isSurfaceActive, !isOpening,
              workspace.select(id, in: lineup, owner: owner, holdRotation: true) else { return }
        cancelPaging()
        onManuallySelect(id)
        alignPager(to: id, animated: animated)
        setLineupPresented(false)
    }

    private func toggleRotation() {
        guard let owner, isSurfaceActive, !isOpening, !recoveryIsShowing else { return }
        if workspace.isRotationHeldBySelection {
            guard workspace.releaseSelectionHold(owner: owner) else { return }
            if !heroAutoplayEnabled { heroAutoplayEnabled = true }
        } else {
            heroAutoplayEnabled.toggle()
        }
    }

    private func setLineupPresented(_ presented: Bool) {
        guard let owner, !presented || isSurfaceActive,
              workspace.setLineupPresented(presented, owner: owner) else { return }
        if presented { cancelPaging() }
    }

    private func cancelPaging() {
        pageSettlement?.cancel()
        pageSettlement = nil
        pageGesture = nil
    }

    private func alignPager(to id: String, animated: Bool) {
        guard !stacksInformation, items.count > 1 else { return }
        if animated && !reduceMotion {
            withAnimation(.easeInOut(duration: 0.3)) { position.scrollTo(id: id, anchor: .center) }
        } else {
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) { position.scrollTo(id: id, anchor: .center) }
        }
    }

    private func banner(for item: MediaPreview, stacks: Bool, layer: FeaturedHeroView.Layer = .complete) -> some View {
        let action = primaryAction(item)
        // Lazy realization isn't demand. Selection also invalidates an
        // already-mounted neighbor so it can paint a newly warmed bitmap.
        let requestsEnabled = isSurfaceActive && (item.id == selectedID || pageGesture?.moved == true)
        let reserve = stacks || items.count < 2 ? 0 : DiscoverFeaturedTitleControls.overlayWidth(
            count: items.count, allowsRotationControl: allowsRotationControl) + VPSpace.roomy
        return FeaturedHeroView(item: item, height: height, stacksInformation: stacks,
                         primaryAction: action, isOpening: isOpening || workspace.pendingPlay == item,
                         requestsEnabled: requestsEnabled,
                         edgeToEdge: true, details: details(item), logoLanguage: logoLanguage,
                         showsWatchlist: showsWatchlist, trailingReserve: reserve, layer: layer, onPlay: {
            guard let owner, workspace.pendingPlay == nil else { return }
            open(item.id) { current in
                if action.isChecking {
                    guard scenePhase == .active, !isOpening else { return }
                    workspace.rememberPlay(current, owner: owner)
                } else {
                    onPlay(current, action)
                }
            }
        }, onShowInfo: {
            open(item.id, using: onDetails)
        })
    }

    private func open(_ id: String, using action: (MediaPreview) -> Void) {
        guard pageGesture?.moved != true else { return }
        let realign = selectedID != id
        guard let owner, isSurfaceActive, !isShowingLineup, let item = items.first(where: { $0.id == id }),
              workspace.select(id, in: lineup, owner: owner) else { return }
        cancelPaging()
        if realign { alignPager(to: id, animated: false) }
        action(item)
    }

    #if DEBUG && targetEnvironment(simulator)
    @MainActor
    private func exerciseFeaturedContinuationIfRequested() async {
        guard let mode = FunctionalSimulatorQA.featuredContinuationMode,
              FunctionalSimulatorQA.claimFeaturedContinuation() else { return }
        let id = FunctionalSimulatorQA.featuredContinuationTitleID
        do {
            try await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, isSurfaceActive, let item = items.first(where: { $0.id == id }) else { return }
            setLineupPresented(true)
            guard isShowingLineup else { return }
            PlaybackTrace.emit("QA Featured lineup opened")
            try await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, isShowingLineup else { return }
            choose(id)
            guard selectedID == id, !isShowingLineup else { return }
            try await Task.sleep(for: .seconds(2))
            let action = primaryAction(item)
            guard action.continuationIdentity != nil else { return }
            PlaybackTrace.emit("QA Featured selected \(id) action=\(action.title)")
            if FunctionalSimulatorQA.checksFullFeaturedLineup {
                try await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled, selectedID == id else { return }
                setLineupPresented(true)
                guard isShowingLineup else { return }
                PlaybackTrace.emit("QA Featured lineup reopened on current title")
                try await Task.sleep(for: .seconds(6))
                guard !Task.isCancelled, isShowingLineup else { return }
                setLineupPresented(false)
                guard !isShowingLineup, selectedID == id else { return }
                PlaybackTrace.emit("QA Featured lineup dismissed without changing title")
            }
            if mode == "resume" || mode == "next" {
                try await Task.sleep(for: .seconds(5))
                let expected = mode == "resume" ? "Resume" : "Play Next"
                guard !Task.isCancelled, selectedID == id, action.title == expected else { return }
                open(id) { onPlay($0, action) }
            }
        } catch { return }
    }
    #endif
}
