#if os(visionOS)
import SwiftUI

struct PlayerReadySourceSearchRefinements: Equatable {
    private let name: String
    private let quality: VideoQuality?
    private let hidesCombinedFiles: Bool

    init(_ filter: PlayerSourceChoicePolicy.VersionFilter = .init()) {
        let boundedName = String(filter.name.prefix(SourceReleaseQuery.maximumInputLength))
        name = SourceReleaseQuery(boundedName).isActive ? boundedName : ""
        quality = filter.resolution
        hidesCombinedFiles = filter.hidesCombinedFiles
    }

    @MainActor func apply(to search: TorrentSearchState) {
        search.setPickerFilters(.init(instantOnly: true, quality: quality, hidesCombinedFiles: hidesCombinedFiles))
        search.setReleaseSearchText(name)
    }
}

struct PlayerSourceChoiceList: View {
    typealias FindSources = (PlayerReadySourceSearchRefinements) -> Void

    enum Action {
        typealias PendingSelection = PlayerSourceChoicePolicy.WindowedSelection
        case select((PlayerSourceChoicePolicy.Row) -> Void)
        case confirm(context: PlayerSourceChoicePolicy.WindowedContext,
                     check: (PendingSelection.Request, () -> Bool) async -> PendingSelection.Outcome,
                     accept: (PendingSelection.Request, StreamInfo, PlayerPlaybackMode, PlayerSourcePositionMismatch.CheckedLocalDuration?) -> String?)
    }

    struct RoomFinder {
        let id: UUID
        let access: PlayerReadySourceFinderAccess
        let onDone: () -> Void
    }

    @Environment(AppState.self) private var appState
    let current: StreamInfo
    let streams: [StreamInfo]
    let scope: PlaybackSessionScope
    var currentSourceFailed = false
    var isExpanded = false
    var activeEngine: PlayerEngineKind? = nil
    let action: Action
    let onFindMore: FindSources?
    var readySearch: PlayerReadySourceFinderAccess? = nil
    var onClose: (() -> Void)? = nil
    var isRoom = false
    var selectionFailure: PlayerSourceCheckInset.Failure? = nil
    var onCancelCheck: (() -> Void)? = nil
    var roomFinder: RoomFinder? = nil
    var onlyExpandedCandidates = false
    var captureCompletion: @MainActor () -> PlayerSourceChoicePolicy.CompletionBoundary = { .init(wasFinished: false) }
    var refusals = PlayerSourceChoicePolicy.CopyRefusals()
    var savedMovies: PlayerSavedMovieVersionsAccess? = nil
    var opensReadyFinder = false
    @State private var preference = PlayerPlaybackModePreference()
    @State private var sourceLimits = PlayerSourceChoicePolicy.QueuedSourceLimits.Preference()
    @State private var windowedSelection = PlayerSourceChoicePolicy.WindowedSelection()
    @State private var isFindingSources = false
    @State private var finderOnlyExpandedCandidates = false
    @State private var finderRefinements = PlayerReadySourceSearchRefinements()
    @State private var showsSavedMovies = false

    private struct SourceLimitsTask: Equatable {
        let needsRead: Bool
        let revision: UInt64
        let settings: ObjectIdentifier
    }

    private var needsSourceLimits: Bool {
        roomFinder == nil && scope.allowsOnlineFeatures && streams.contains {
            $0.id != current.id && PlayerSourceChoicePolicy.QueuedSourceLimits.applies(to: $0, scope: scope)
        }
    }

    var body: some View {
        let request = windowedSelection.request
        let settings = appState.settingsManager
        Group {
            if let roomFinder {
                PlayerReadySourceFinderPage(access: roomFinder.access, isExpanded: false,
                    windowedMode: preference.mode, onDone: roomFinder.onDone, isRoom: true,
                    engineReadFailed: preference.errorMessage != nil, onRetryEngine: retryFinderEngine)
                    .id(roomFinder.id)
            } else if opensReadyFinder, let readySearch, !onlyExpandedCandidates || preference.mode != .ksPlayerDirect {
                PlayerReadySourceFinderPage(access: readySearch, isExpanded: false,
                    windowedMode: preference.mode, onDone: returnFromReadySourceFinder,
                    engineReadFailed: preference.errorMessage != nil, onRetryEngine: retryFinderEngine,
                    onlyExpandedCandidates: onlyExpandedCandidates)
            } else {
                sourceList(request: request)
            }
        }
        .task { if !isExpanded { await refreshMode() } }
        .task(id: SourceLimitsTask(needsRead: needsSourceLimits, revision: sourceLimits.revision,
                                   settings: ObjectIdentifier(settings))) {
            guard needsSourceLimits else { return }
            await sourceLimits.refresh { try await SourceFilterOptions.load(settings: settings) }
        }
        .task(id: request?.id) {
            guard let request, case .confirm(_, let confirm, let accept) = action else { return }
            await windowedSelection.resolve(request, confirm: confirm, accept: accept)
        }
        .onChange(of: windowedContext) { _, _ in windowedSelection.retire() }
        .onChange(of: current.id) { _, _ in
            isFindingSources = false
            showsSavedMovies = false
        }
        .onDisappear {
            sourceLimits.invalidate()
            windowedSelection.retire()
        }
        .onReceive(NotificationCenter.default.publisher(for: .sourceFilterOptionsDidChange)) { notification in
            guard (notification.object as? SettingsManager) === settings else { return }
            sourceLimits.invalidate()
        }
        .onReceive(NotificationCenter.default.publisher(for: .playerPlaybackModeDidChange)) { notification in
            guard !isExpanded, (notification.object as? SettingsManager) === appState.settingsManager else { return }
            preference.invalidate()
            Task { await refreshMode() }
        }
    }

    private func sourceList(request: Action.PendingSelection.Request?) -> some View {
        let cancel = request.map { pending in { windowedSelection.cancel(pending.id) } } ?? onCancelCheck
        let failure = windowedSelection.error.map { message in
            PlayerSourceCheckInset.Failure(message: message, dismiss: { windowedSelection.dismissError(message) })
        } ?? selectionFailure
        let findMore: FindSources? = onlyExpandedCandidates ? nil
            : readySearch == nil ? onFindMore : { beginFindingSources(onlyExpandedCandidates: false, refinements: $0) }
        let findExpanded: FindSources? = readySearch != nil && !isExpanded && (!onlyExpandedCandidates || preference.mode == .apple)
            ? { beginFindingSources(onlyExpandedCandidates: true, refinements: $0) } : nil
        return ScrollView {
            VStack(alignment: .leading, spacing: VPSpace.snug) {
                if savedMovies != nil {
                    Button("Browse Saved Versions", systemImage: "arrow.down.circle") { showsSavedMovies = true }
                        .buttonStyle(VPButtonStyle(kind: .secondary))
                        .accessibilityIdentifier("player.sources.savedMovies")
                        .disabled(cancel != nil)
                }
                PlayerSourceChoiceContent(current: current, streams: streams, scope: scope,
                    mode: preference.mode, errorMessage: preference.errorMessage, currentSourceFailed: currentSourceFailed,
                    isExpanded: isExpanded, activeEngine: activeEngine,
                    onSelect: selectSource, onFindMore: findMore,
                    onRetry: { Task { await refreshMode() } },
                    isCheckingSelection: cancel != nil, findsSourcesInPlayer: readySearch != nil || (isRoom && findMore != nil),
                    onFindExpanded: findExpanded, onlyExpandedCandidates: onlyExpandedCandidates, refusals: refusals,
                    sourceLimits: sourceLimits.state, onRetrySourceLimits: { sourceLimits.invalidate() })
            }
            .padding(isRoom ? VPSpace.micro : VPSpace.normal)
        }
        .modifier(PlayerSourceCheckInset(cancel: cancel, failure: failure))
        .modifier(PlayerSourceReadingSurface())
        .navigationTitle(onlyExpandedCandidates ? "Sources for Expanded View" : "Playback Sources")
        .navigationBarTitleDisplayMode(.inline)
        .keptDestination(isPresented: $isFindingSources) {
            if let readySearch {
                let access = readySearch.withRefinements(finderRefinements)
                PlayerReadySourceFinderPage(access: access, isExpanded: isExpanded,
                    windowedMode: preference.mode, onDone: returnFromReadySourceFinder,
                    engineReadFailed: preference.errorMessage != nil, onRetryEngine: retryFinderEngine,
                    onlyExpandedCandidates: finderOnlyExpandedCandidates)
                    .id(finderOnlyExpandedCandidates)
            }
        }
        .keptDestination(isPresented: $showsSavedMovies) {
            if let savedMovies {
                PlayerSavedMovieVersionsPage(access: savedMovies, mode: isExpanded ? .apple : preference.mode,
                    requiresExpanded: isExpanded || onlyExpandedCandidates, retainsExpandedPlayer: isExpanded,
                    refusals: refusals, onRetryEngine: retryFinderEngine)
            }
        }
        .toolbar {
            if let onClose {
                ToolbarItem(placement: .primaryAction) {
                    Button(action: onClose) {
                        if isExpanded {
                            Label("Back to Tools", systemImage: "chevron.left")
                        } else {
                            Label(PlayerCinematicChromePolicy.closeMenuTitle,
                                  systemImage: PlayerCinematicChromePolicy.closeMenuIconName)
                        }
                    }
                    .buttonStyle(VPBarButtonStyle())
                    .accessibilityLabel(isExpanded ? "Back to Tools" : PlayerCinematicChromePolicy.closeMenuTitle)
                }
            }
        }
    }

    private func beginFindingSources(onlyExpandedCandidates: Bool, refinements: PlayerReadySourceSearchRefinements) {
        guard !onlyExpandedCandidates || !isExpanded && preference.mode == .apple else { return }
        finderOnlyExpandedCandidates = onlyExpandedCandidates
        finderRefinements = refinements
        isFindingSources = true
    }

    private func returnFromReadySourceFinder() {
        isFindingSources = false
        onClose?()
    }

    private func selectSource(_ row: PlayerSourceChoicePolicy.Row) {
        guard sourceLimits.state.shows(row.stream, scope: scope) else { return }
        switch action {
        case .select(let select): select(row)
        case .confirm(let context, _, _): windowedSelection.begin(row, context: context, completion: captureCompletion())
        }
    }

    private var windowedContext: PlayerSourceChoicePolicy.WindowedContext? {
        if case .confirm(let context, _, _) = action { return context }
        return nil
    }

    private func refreshMode() async {
        await preference.refresh {
            try await appState.settingsManager.getString(key: SettingsKeys.playerPlaybackMode)
        }
    }

    private func retryFinderEngine() {
        Task { await refreshMode() }
    }
}

struct PlayerSavedMovieVersionsAccess {
    let load: @MainActor () async throws -> [PlayerSavedMovieVersion]
    let select: @MainActor (PlayerSavedMovieVersion, PlayerPlaybackMode, @MainActor () -> Bool) async throws -> Void
}

private struct PlayerSavedMovieVersionsPage: View {
    let access: PlayerSavedMovieVersionsAccess
    let mode: PlayerPlaybackMode?
    let requiresExpanded: Bool
    let retainsExpandedPlayer: Bool
    let refusals: PlayerSourceChoicePolicy.CopyRefusals
    let onRetryEngine: () -> Void
    @State private var versions: [PlayerSavedMovieVersion]?
    @State private var loadFailed = false
    @State private var refresh = 0
    @State private var check = PlayerSourceChoicePolicy.PendingCheck()
    @State private var notice: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: VPSpace.normal) {
                PlayerSavedMovieVersionIntro(retainsExpandedPlayer: retainsExpandedPlayer)
                if let notice {
                    Label(notice, systemImage: "exclamationmark.circle")
                        .font(.callout).foregroundStyle(VPColor.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if loadFailed {
                    VPStateCard(systemImage: "exclamationmark.circle", title: "Couldn’t check saved versions",
                        message: "Your video hasn’t changed.", actionTitle: "Check Again", action: reload)
                } else if let versions {
                    if versions.isEmpty {
                        VPStateCard(systemImage: "film.stack", title: "No other saved versions",
                            message: "There isn’t another finished download for this movie on this device.",
                            actionTitle: "Check Again", action: reload)
                    } else {
                        if mode == nil {
                            Button("Check Playback Engine", systemImage: "arrow.clockwise", action: onRetryEngine)
                        }
                        ForEach(versions) { version in
                            let route = PlayerSourceChoicePolicy.route(for: version.stream, mode: mode,
                                scope: .downloadsOnly, requiresAppleExpanded: requiresExpanded)
                            let refused = mode.map { refusals.contains(version.stream, in: $0) } == true
                            let reason: String? = if refused { "This version already failed in \(mode?.title ?? "this player")." }
                                else if requiresExpanded && (mode != .apple || !route.canSelect) { "Not available for Apple Expanded View." }
                                else if route.canSelect { nil }
                                else { route.unavailableLabel }
                            PlayerSavedMovieVersionRow(stream: version.stream, unavailable: reason, busy: check.id != nil) {
                                select(version)
                            }
                        }
                        Button("Check Again", systemImage: "arrow.clockwise", action: reload)
                            .disabled(check.id != nil)
                    }
                } else {
                    InlineLoadingStatusView(title: "Checking saved versions…")
                }
            }
            .padding(VPSpace.normal)
        }
        .navigationTitle("Saved Versions")
        .navigationBarTitleDisplayMode(.inline)
        .modifier(PlayerSourceReadingSurface())
        .modifier(PlayerSourceCheckInset(cancel: check.id.map { id in { check.cancel(id) } }, failure: nil))
        .task(id: refresh) {
            do {
                let loaded = try await access.load()
                if !Task.isCancelled { versions = loaded }
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled { loadFailed = true }
            }
        }
        .onDisappear { check.cancel() }
    }

    private func reload() {
        guard check.id == nil else { return }
        notice = nil
        versions = nil
        loadFailed = false
        refresh &+= 1
    }

    private func select(_ selected: PlayerSavedMovieVersion) {
        guard let mode else { return }
        notice = nil
        _ = check.start { id in
            @MainActor func owns() -> Bool { check.id == id && !Task.isCancelled }
            do {
                try await access.select(selected, mode, owns)
            } catch is CancellationError {
                return
            } catch {
                guard owns() else { return }
                notice = PlayerViewStatePolicy.userVisibleErrorDescription(error.localizedDescription)
            }
        }
    }
}

struct PlayerSavedMovieVersionIntro: View {
    let retainsExpandedPlayer: Bool

    var body: some View {
        Text(retainsExpandedPlayer
             ? "Choose a downloaded version that opens in Apple's player. It starts from the beginning and stays in Expanded View."
             : "Choose another file saved on this device. It starts from the beginning; it won’t use the current file’s position.")
            .font(.callout)
            .foregroundStyle(VPColor.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct PlayerSavedMovieVersionRow: View {
    let stream: StreamInfo
    let unavailable: String?
    let busy: Bool
    let select: () -> Void

    var body: some View {
        VPCard(padding: VPSpace.snug) {
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                Text(PlayerSourceChoicePolicy.displayName(for: stream))
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                if let bytes = stream.sizeBytes, bytes > 0 {
                    Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                        .font(.caption).foregroundStyle(VPColor.textSecondary)
                }
                if let unavailable {
                    Text(unavailable).font(.callout).foregroundStyle(VPColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Button("Start This Version", systemImage: "play.fill", action: select)
                        .buttonStyle(VPButtonStyle(kind: .primary))
                        .accessibilityLabel("Start \(PlayerSourceChoicePolicy.displayName(for: stream)) from the beginning")
                        .disabled(busy)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct PlayerReadySourceFinderChoice {
    enum Failure: LocalizedError, Equatable {
        case sourceLimitsChanged, sourceLimitsUnavailable

        var errorDescription: String? {
            switch self {
            case .sourceLimitsChanged:
                "This version no longer matches your saved source limits. Your video hasn’t changed. Choose another ready version."
            case .sourceLimitsUnavailable:
                "Couldn’t read your saved source limits. Your video hasn’t changed. Try again."
            }
        }
    }

    let release: TorrentResult
    let stream: StreamInfo

    @MainActor
    func confirmLimits(read: () async throws -> SourceFilterOptions, ownsChoice: () -> Bool) async throws {
        guard !Task.isCancelled, ownsChoice() else { throw CancellationError() }
        let limits: SourceFilterOptions
        do {
            limits = try await read()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            guard !Task.isCancelled, ownsChoice() else { throw CancellationError() }
            throw Failure.sourceLimitsUnavailable
        }
        guard !Task.isCancelled, ownsChoice() else { throw CancellationError() }
        // The release carries the swarm facts; the ready URL carries the
        // actual file's size, quality, and release markers.
        guard SourceFilterPolicy.shouldKeep(release, options: limits),
              SourceFilterPolicy.shouldKeepResolved(stream, options: limits) else {
            throw Failure.sourceLimitsChanged
        }
    }
}

struct PlayerReadySourceFinderAccess {
    let target: PlayerInSessionSourceTarget
    let ownsPage: @MainActor () -> Bool
    let accept: @MainActor (PlayerReadySourceFinderChoice, PlayerReadySourceFinderRoute, PlayerSourceChoicePolicy.CompletionBoundary,
                           NativeExpandedSourcePreparation.SelectionPosition?, @MainActor () -> Bool) async throws -> Void
    var currentPlayback: @MainActor () -> PlayerSourceChoicePolicy.ReadyFinderPlayback? = { nil }
    var resumeVersions: @MainActor () -> PlayerResumeVersions? = { nil }
    var startingRefinements = PlayerReadySourceSearchRefinements()

    func withRefinements(_ refinements: PlayerReadySourceSearchRefinements) -> Self {
        var access = self
        access.startingRefinements = refinements
        return access
    }

    @MainActor func configure(_ model: DetailViewModel) {
        target.configure(model)
        startingRefinements.apply(to: model.torrentSearch)
    }

    /// This is a short list from the failed opening, not a completed search.
    /// Search Again must still perform normal discovery.
    @MainActor func prepareResumeVersions(in model: DetailViewModel, route: PlayerReadySourceFinderRoute) async -> UUID? {
        guard !Task.isCancelled, ownsPage(), route.mode == .apple, !route.requiresAppleExpanded,
              route.owns(model.torrentSearch), let id = resumeVersions()?.id,
              await model.refreshSourceFilters(), !Task.isCancelled, ownsPage(), route.owns(model.torrentSearch),
              let versions = resumeVersions(), versions.id == id else { return nil }
        model.torrentSearch.setSearchResults(versions.rows, initialBatchSize: versions.rows.count)
        let playback = currentPlayback()
        let hasChoice = target.readyRows(in: model).contains { row in
            guard let playback else { return true }
            return PlayerSourceChoicePolicy.readyFinderRowRelation(row, observation: nil, current: playback, mode: route.mode) == nil
        }
        guard hasChoice else {
            model.torrentSearch.setSearchResults([], initialBatchSize: 0)
            return nil
        }
        return id
    }

    @MainActor func ownsResumeVersions(_ id: UUID?) -> Bool {
        id == nil || resumeVersions()?.id == id
    }
}

/// The Finder can authorize a resolved choice while Viewing is on screen,
/// but only the dismissal callback may take that choice to the player.
@MainActor
struct PlayerViewingReadySourceHandoff {
    struct Commit {
        let id = UUID()
        let ownsSource: @MainActor () -> Bool
        let recheck: @MainActor (@MainActor () -> Bool) async throws -> Void
        let useSource: @MainActor (@MainActor () -> Bool) throws -> Void

        @MainActor
        func run(ownsDismissedViewing: @MainActor () -> Bool) async throws {
            @MainActor func ownsCommit() -> Bool {
                !Task.isCancelled && ownsDismissedViewing() && ownsSource()
            }
            guard ownsCommit() else { throw CancellationError() }
            try await recheck(ownsCommit)
            guard ownsCommit() else { throw CancellationError() }
            try useSource(ownsCommit)
        }
    }

    private var pending: Commit?
    private(set) var presentationRevision = UUID()

    mutating func stage(_ commit: Commit, isViewingPresented: Bool) -> Bool {
        guard isViewingPresented, pending == nil else { return false }
        pending = commit
        return true
    }

    mutating func takeAfterDismissal(isViewingPresented: Bool) -> Commit? {
        guard !isViewingPresented, let pending else { return nil }
        self.pending = nil
        return pending
    }

    mutating func retire() {
        pending = nil
        presentationRevision = UUID()
    }
}

struct PlayerReadySourceFinderRoute: Equatable {
    enum Failure: LocalizedError, Equatable {
        case engineChanged

        var errorDescription: String? {
            "The saved player changed. Choose a compatible version again. Your video hasn’t changed."
        }
    }

    let context: SourcePickerPlaybackContext
    let mode: PlayerPlaybackMode?
    let onlyExpandedCandidates: Bool
    private let savedWindowedMode: PlayerPlaybackMode?
    var requiresAppleExpanded: Bool { context.retainsAVPlayer || onlyExpandedCandidates }
    var engineIsKnown: Bool { context.retainsAVPlayer || savedWindowedMode != nil }

    init(isExpanded: Bool, windowedMode: PlayerPlaybackMode?, onlyExpandedCandidates: Bool = false) {
        context = isExpanded ? .expandedEpisode : .playerEpisode
        self.onlyExpandedCandidates = !isExpanded && onlyExpandedCandidates
        savedWindowedMode = isExpanded ? nil : windowedMode
        mode = isExpanded ? .apple : onlyExpandedCandidates && windowedMode != .apple ? nil : windowedMode
    }

    var alternateCandidateScope: Self? {
        // This is a search refinement, not permission to leave the real
        // Expanded session or to change the saved engine.
        guard !context.retainsAVPlayer, let savedWindowedMode,
              onlyExpandedCandidates || savedWindowedMode == .apple else { return nil }
        return .init(isExpanded: false, windowedMode: savedWindowedMode,
                     onlyExpandedCandidates: !onlyExpandedCandidates)
    }

    private var filter: ReadyPlaybackModePolicy? {
        mode.map { .init(mode: $0, allowsExternalPlayback: false, requiresAppleExpanded: requiresAppleExpanded) }
    }

    @MainActor @discardableResult
    func apply(to search: TorrentSearchState) -> Bool {
        guard !search.hasPickerPlaybackRoute(filter, context: context) else { return false }
        search.setPickerPlaybackRoute(filter, context: context)
        return true
    }

    @MainActor func owns(_ search: TorrentSearchState) -> Bool {
        mode != nil && search.hasPickerPlaybackRoute(filter, context: context)
    }

    @MainActor func restriction(for row: TorrentResult, in search: TorrentSearchState) -> SourceRowPolicy.PlaybackRestriction? {
        search.playbackRestriction(for: row, route: filter, context: context)
    }

    @MainActor
    func confirm(readSavedMode: () async throws -> PlayerPlaybackMode, ownsChoice: () -> Bool) async throws -> PlayerPlaybackMode {
        guard !Task.isCancelled, ownsChoice(), let mode else { throw CancellationError() }
        if context.retainsAVPlayer { return .apple }
        let confirmed: PlayerPlaybackMode
        do { confirmed = try await readSavedMode() }
        catch is CancellationError { throw CancellationError() }
        catch {
            guard !Task.isCancelled, ownsChoice() else { throw CancellationError() }
            throw PlayerEpisodeContinuationError.playbackSettingsUnavailable
        }
        guard !Task.isCancelled, ownsChoice() else { throw CancellationError() }
        guard confirmed == mode else { throw Failure.engineChanged }
        return confirmed
    }

    var blockedTitle: String {
        requiresAppleExpanded ? "Unavailable in Expanded View" : "Unavailable in Apple's player"
    }

    var blockedMessage: String {
        if context.retainsAVPlayer { return "These ready versions can’t stay expanded. Keep watching or try another version." }
        if onlyExpandedCandidates { return "These ready versions can’t expand. Include windowed versions to see more results." }
        return "These ready versions can’t open here. Keep watching or try another version."
    }
}

struct PlayerReadyFinderSearchVisit {
    private var revision: Int?

    /// A finder opened as the sheet root appears before its parent has read
    /// the saved engine. Don't bypass the previous search or start new work
    /// until that read succeeds. Later preference changes reproject in place.
    static func request(_ revision: Int, route: PlayerReadySourceFinderRoute, hasModel: Bool) -> Int? {
        hasModel || route.engineIsKnown ? revision : nil
    }

    /// A remount (including return from settings) reuses completed discovery.
    /// Only Search Again consumes a new revision.
    mutating func requestsNewSearch(_ revision: Int) -> Bool {
        defer { self.revision = revision }
        return self.revision.map { $0 != revision } ?? false
    }
}

private struct PlayerReadySourceFinderPage: View {
    @Environment(AppState.self) private var appState
    let access: PlayerReadySourceFinderAccess
    let isExpanded: Bool
    let windowedMode: PlayerPlaybackMode?
    let onDone: () -> Void
    var isRoom = false
    var engineReadFailed = false
    var onRetryEngine: () -> Void = {}
    var onlyExpandedCandidates = false

    @State private var model: DetailViewModel?
    @State private var check = PlayerSourceChoicePolicy.PendingCheck()
    @State private var openingRow: TorrentResult?
    @State private var error: String?
    @State private var searchRevision = 0
    @State private var searchVisit = PlayerReadyFinderSearchVisit()
    @State private var resumeVersionID: UUID?
    @State private var sourceLimitsRevision = 0
    @State private var showsSourceLimits = false
    @State private var expandedCandidateFilter: Bool?
    @State private var observations: [TorrentResult.ID: PlayerSourceChoicePolicy.ReadyFinderObservation] = [:]

    private struct SourceLimitsReadKey: Equatable {
        let revision: Int
        let editorIsOpen: Bool
    }

    private var finderRoute: PlayerReadySourceFinderRoute {
        .init(isExpanded: isExpanded, windowedMode: windowedMode,
              onlyExpandedCandidates: expandedCandidateFilter ?? onlyExpandedCandidates)
    }

    var body: some View {
        let route = finderRoute
        let requestedSearch = PlayerReadyFinderSearchVisit.request(searchRevision, route: route, hasModel: model != nil)
        let routeIsCurrent = model.map { route.owns($0.torrentSearch) } ?? false
        let delivered = routeIsCurrent ? model.map { access.target.readyRows(in: $0) } ?? [] : []
        let results = PlayerSourceChoicePolicy.RecoveryResults(delivered,
            current: isExpanded || isRoom ? nil : access.currentPlayback(), mode: route.mode, observations: observations)
        let rows = results.rows
        let openingID = model.flatMap { model in
            openingRow.flatMap { access.target.currentReadySelection($0, in: model)?.id }
        }
        let blockedCount = routeIsCurrent ? model?.torrentSearch.matchingBlockedReadyCount ?? 0 : 0
        let isSearching = model?.isLoading(.torrentSearch) ?? true
        let limitsFailure = model?.sourceLimitsFailure
        let searchFailure = isSearching || limitsFailure != nil ? nil : model?.sourceSearchFailure
        let sourceLimits = model.flatMap {
            PlayerReadyFinderSourceLimits(search: $0.torrentSearch,
                searchSettled: routeIsCurrent && !isSearching && searchFailure == nil && limitsFailure == nil)
        }
        let isRefined = model?.torrentSearch.pickerFilters.hasPickerRefinements == true
            || model?.torrentSearch.isFindingRelease == true
        let isCheckingAvailability = model?.isCheckingSourceAvailability ?? false
        let cacheRecovery = routeIsCurrent && !isSearching && searchFailure == nil && limitsFailure == nil ? model.flatMap {
            SourceCacheRecoveryPresentation(unconfirmedCount: $0.unconfirmedSourceAvailabilityCount,
                isSearching: false, hasSearchFailure: false, isChecking: isCheckingAvailability)
        } : nil
        ScrollView {
            VStack(alignment: .leading, spacing: VPSpace.normal) {
                if !isRoom && !isExpanded {
                    PlayerReadyFinderWindowHeader(preview: access.target.preview,
                        search: routeIsCurrent ? model?.torrentSearch : nil,
                        showsPreviousResults: resumeVersionID != nil,
                        knownUnavailable: results.knownUnavailable,
                        scopeAction: route.alternateCandidateScope.map { alternate in
                            PlayerReadySourceFinderScopeAction(expandedCandidates: alternate.onlyExpandedCandidates) {
                                changeCandidateScope(from: route)
                            }
                        })
                        .disabled(model == nil || check.id != nil)
                } else {
                    PlayerReadySourceFinderHeading(preview: access.target.preview, isExpanded: isExpanded,
                        isRoom: isRoom, onlyExpandedCandidates: route.onlyExpandedCandidates)
                    if routeIsCurrent, let model {
                        PlayerReadySourceFinderRefinements(search: model.torrentSearch, includesEpisodeFiles: access.target.preview.type == .series)
                            .disabled(check.id != nil)
                    }
                }
                if !routeIsCurrent {
                    if !isExpanded && engineReadFailed {
                        VPStateCard(systemImage: "exclamationmark.circle", title: "Couldn’t check the playback engine",
                            message: "Your current video hasn’t changed.", actionTitle: "Retry Engine Check", action: onRetryEngine)
                    } else if route.onlyExpandedCandidates && windowedMode == .ksPlayerDirect {
                        Label("VPStudio Player is selected. Include windowed versions to use your saved player.",
                              systemImage: "info.circle")
                            .font(.callout)
                            .foregroundStyle(VPColor.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        InlineLoadingStatusView(title: "Checking playback options…")
                    }
                } else if let limitsFailure, let model {
                    SourcePickerLimitsRecoveryCard(failure: limitsFailure, isDisabled: isSearching || check.id != nil) { action in
                        await model.recoverSourceLimits(limitsFailure, action: action, ownsPage: access.ownsPage)
                    }
                } else if let searchFailure {
                    DetailSourceSearchFailureCard(error: searchFailure, isRetryDisabled: check.id != nil, onRetry: searchAgain)
                } else if rows.isEmpty {
                    if isSearching || isCheckingAvailability {
                        InlineLoadingStatusView(title: "Checking for ready sources…")
                    } else {
                        PlayerReadySourceFinderEmpty(isRefined: isRefined, canRecheck: cacheRecovery != nil,
                            clearFilters: clearFilters, recheck: recheckAvailability, searchAgain: searchAgain,
                            incompatibleRoute: blockedCount > 0 ? finderRoute : nil, sourceLimitsExcludedReleases: sourceLimits != nil)
                            .disabled(check.id != nil)
                    }
                }
                LazyVStack(spacing: VPSpace.tight) {
                    ForEach(rows) { source in
                        PlayerReadySourceFinderRow(source: source, isOpening: check.id != nil,
                            isSelected: openingID == source.id, restriction: restriction(for: source),
                            currentVersion: currentVersion(for: source),
                            isKnownCombined: model?.torrentSearch.isKnownCombinedFile(source) == true) {
                                openSource(source)
                            }
                    }
                }
                .disabled(limitsFailure != nil)
                if routeIsCurrent, let model, model.torrentSearch.canRevealMorePickerRows {
                    Button("More Ready Sources", systemImage: "plus.circle") { model.loadMoreTorrentResults() }
                        .buttonStyle(VPButtonStyle(kind: .secondary))
                        .disabled(check.id != nil)
                }
                if !rows.isEmpty && searchFailure == nil && limitsFailure == nil {
                    // Settling the search must not insert a status row above
                    // a ready link the viewer is about to select.
                    if let cacheRecovery {
                        SourceCacheCheckNotice(presentation: cacheRecovery, showsDebridSettings: false,
                            onRetry: recheckAvailability)
                            .disabled(check.id != nil)
                    } else if isSearching || isCheckingAvailability {
                        InlineLoadingStatusView(title: "Looking for more ready sources…")
                    } else if blockedCount > 0 {
                        Label(blockedCount == 1 ? "1 ready version unavailable for this player"
                            : "\(blockedCount) ready versions unavailable for this player", systemImage: "film.stack")
                            .font(.callout)
                            .foregroundStyle(VPColor.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let sourceLimits {
                    PlayerReadyFinderSourceLimitsNotice(report: sourceLimits, editsInSheet: !isRoom) {
                        guard access.ownsPage(), check.id == nil else { return }
                        showsSourceLimits = true
                    }
                    .disabled(check.id != nil)
                }
                let roomLimitsReplacedEmptyState = sourceLimits != nil && !isRefined
                    && blockedCount == 0 && cacheRecovery == nil && !isCheckingAvailability
                if isRoom && !isSearching && searchFailure == nil && limitsFailure == nil && (!rows.isEmpty || roomLimitsReplacedEmptyState) {
                    searchAgainButton(isDisabled: check.id != nil)
                }
            }
            .padding(VPSpace.normal)
        }
        .modifier(PlayerSourceReadingSurface())
        .modifier(PlayerSourceCheckInset(cancel: check.id.map { _ in { cancelSelection() } },
            failure: selectionFailure(in: rows)))
        .navigationTitle(route.onlyExpandedCandidates ? "Expanded Candidates" : "Ready Versions")
        .keptDestination(isPresented: $showsSourceLimits) {
            if !isRoom { PlayerSettingsView(sourceLimitsOnly: true) }
        }
        .toolbar {
            if !isRoom {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done", action: closeWithoutChoosing).buttonStyle(VPBarButtonStyle(isText: true))
                        .accessibilityHint("Closes Playback Sources without starting another version.")
                        .accessibilityIdentifier("player.sources.finder.done")
                }
                ToolbarItem(placement: .primaryAction) {
                    searchAgainButton(isDisabled: !routeIsCurrent || isSearching || check.id != nil || limitsFailure != nil)
                        .buttonStyle(VPBarButtonStyle())
                }
            }
        }
        .task(id: requestedSearch) {
            guard let requestedSearch, access.ownsPage(), !Task.isCancelled else { return }
            let newSearch = searchVisit.requestsNewSearch(requestedSearch)
            if let model {
                applyFinderRoute(to: model)
                if !newSearch, let resumeVersionID, access.ownsResumeVersions(resumeVersionID) {
                    await model.refreshSourceFilters()
                    return
                }
                resumeVersionID = nil
                if newSearch { await model.searchTorrents() }
                else { await model.prepareEpisodeSourceSelection() }
            } else {
                let model = DetailViewModel(appState: appState)
                access.configure(model)
                applyFinderRoute(to: model)
                self.model = model
                let offered = await access.prepareResumeVersions(in: model, route: finderRoute)
                guard !Task.isCancelled, access.ownsPage() else { return }
                resumeVersionID = offered
                if offered == nil { await model.prepareEpisodeSourceSelection() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .sourceFilterOptionsDidChange)) { notification in
            guard (notification.object as? SettingsManager) === appState.settingsManager, access.ownsPage() else { return }
            sourceLimitsRevision &+= 1
        }
        .task(id: SourceLimitsReadKey(revision: sourceLimitsRevision, editorIsOpen: showsSourceLimits)) {
            guard sourceLimitsRevision != 0, !showsSourceLimits, access.ownsPage(), let model else { return }
            await model.refreshSourceFilters()
        }
        .onChange(of: finderRoute) { _, _ in
            cancelSelection()
            if let model, access.ownsPage() { applyFinderRoute(to: model) }
        }
        .onDisappear {
            cancelSelection()
            model?.cancelInFlightWork()
        }
    }

    private func applyFinderRoute(to model: DetailViewModel) {
        if finderRoute.apply(to: model.torrentSearch) {
            model.refreshInFlightReadySourcePreview()
        }
    }

    private func changeCandidateScope(from presented: PlayerReadySourceFinderRoute) {
        let current = finderRoute
        guard access.ownsPage(), current == presented, check.id == nil, let model,
              let alternate = current.alternateCandidateScope else { return }
        cancelSelection()
        expandedCandidateFilter = alternate.onlyExpandedCandidates
        // Reproject the delivered and in-flight rows in the same model. Do
        // not re-run the search or reset its release and episode filters.
        if alternate.apply(to: model.torrentSearch) { model.refreshInFlightReadySourcePreview() }
    }

    private func searchAgainButton(isDisabled: Bool) -> some View {
        Button("Search Again", systemImage: "arrow.clockwise", action: searchAgain)
            .disabled(isDisabled)
    }

    private func restriction(for source: TorrentResult) -> SourceRowPolicy.PlaybackRestriction? {
        if let current = access.currentPlayback(), let blocked = PlayerSourceChoicePolicy.readyFinderRowRelation(
            source, observation: observations[source.id], current: current, mode: finderRoute.mode)?.playbackRestriction {
            return blocked
        }
        return model.flatMap { finderRoute.restriction(for: source, in: $0.torrentSearch) }
    }

    private func currentVersion(for source: TorrentResult) -> PlayerSourceChoicePolicy.ReadyFinderPlayback? {
        guard let current = access.currentPlayback(),
              PlayerSourceChoicePolicy.isCurrentReadyFinderRow(source, observation: observations[source.id],
                current: current) else { return nil }
        return current
    }

    private func searchAgain() {
        guard access.ownsPage(), check.id == nil, model?.isLoading(.torrentSearch) == false,
              model?.sourceLimitsFailure == nil else { return }
        error = nil
        openingRow = nil
        observations.removeAll()
        model?.torrentSearch.clearResolvedCombinedFiles()
        searchRevision &+= 1
    }

    private func clearFilters() {
        guard access.ownsPage(), check.id == nil, let search = model?.torrentSearch else { return }
        search.setPickerFilters(.init(instantOnly: true))
        search.setReleaseSearchText("")
    }

    private func recheckAvailability() {
        guard access.ownsPage(), check.id == nil else { return }
        model?.retrySourceAvailability()
    }

    private func cancelSelection() {
        check.cancel()
        openingRow = nil
        error = nil
    }

    private func selectionFailure(in rows: [TorrentResult]) -> PlayerSourceCheckInset.Failure? {
        guard check.id == nil, let error else { return nil }
        let retry: (() -> Void)?
        if let openingRow, let model, rows.contains(where: { $0.id == openingRow.id }),
           let row = access.target.currentReadySelection(openingRow, in: model),
           currentVersion(for: row) == nil, restriction(for: row) == nil {
            retry = { openSource(openingRow) }
        } else {
            retry = nil
        }
        return .init(message: error, retry: retry, dismiss: {
            guard check.id == nil, self.error == error else { return }
            openingRow = nil
            self.error = nil
        })
    }

    private func closeWithoutChoosing() {
        cancelSelection()
        onDone()
    }

    private func openSource(_ presented: TorrentResult) {
        let confirmedRoute = finderRoute
        guard let model, model.sourceLimitsFailure == nil, check.id == nil, access.ownsPage(),
              confirmedRoute.owns(model.torrentSearch) else { return }
        let offered = resumeVersionID
        guard access.ownsResumeVersions(offered), let row = access.target.currentReadySelection(presented, in: model) else {
            showChangedSelection()
            return
        }
        guard currentVersion(for: row) == nil, restriction(for: row) == nil else { return }
        let id = row.id
        let playback = access.currentPlayback()
        let completion = playback?.completion ?? PlayerSourceChoicePolicy.CompletionBoundary(wasFinished: false)
        let position = playback?.expandedPosition
        if confirmedRoute.context.retainsAVPlayer {
            guard let position else { return }
            do { try position.requireConfirmed() }
            catch {
                openingRow = row
                self.error = error.localizedDescription
                return
            }
        }
        let reportUnsupported = model.resolvedReadyFileRejectionHandler(for: row,
            requiresAppleExpanded: confirmedRoute.requiresAppleExpanded)
        openingRow = row
        error = nil
        _ = check.start { requestID in
            @MainActor func ownsChoice() -> Bool {
                !Task.isCancelled && check.id == requestID && access.ownsPage()
                    && confirmedRoute.owns(model.torrentSearch)
            }
            @MainActor func ownsCheckedChoice() -> Bool {
                ownsChoice() && access.ownsResumeVersions(offered) && access.target.currentReadySelection(row, in: model) != nil
            }
            if let position {
                guard ownsCheckedChoice(), let current = access.currentPlayback()?.expandedPosition else { return }
                do { try position.validate(current: current) }
                catch {
                    self.error = error.localizedDescription
                    return
                }
            }
            let result = await access.target.resolve(row, in: model, ownsPage: ownsCheckedChoice)
            guard ownsChoice() else { return }
            guard ownsCheckedChoice() else { showChangedSelection(); return }
            switch result {
            case .ready(let stream):
                if offered != nil, access.resumeVersions()?.matchesVideo(stream, target: access.target) != true {
                    openingRow = nil
                    error = "This file doesn’t match your video. Choose another version or search again."
                    return
                }
                if access.target.preview.type == .series, model.torrentSearch.rejectsCombinedReadyFile(stream, for: row) {
                    openingRow = nil
                    error = "This link selects a combined episode file. Your video hasn’t changed. Turn off Hide combined files to consider it."
                    return
                }
                do {
                    try await access.accept(.init(release: row, stream: stream), confirmedRoute, completion, position, ownsCheckedChoice)
                    onDone()
                } catch is CancellationError {
                    if ownsChoice(), !ownsCheckedChoice() { showChangedSelection() }
                } catch PlayerSourceChoicePolicy.ReadyFinderRefusal.currentVersion {
                    guard ownsChoice() else { return }
                    observations[id] = .init(row: row, resolved: stream)
                    if currentVersion(for: row) != nil {
                        openingRow = nil
                    } else {
                        error = PlayerSourceChoicePolicy.ReadyFinderRefusal.currentVersion.errorDescription
                    }
                } catch let refusal as PlayerSourceChoicePolicy.ReadyFinderRefusal {
                    guard ownsChoice() else { return }
                    if case .refusedCopy = refusal { observations[id] = .init(row: row, resolved: stream) }
                    error = refusal.errorDescription
                } catch {
                    guard ownsChoice() else { return }
                    if let mode = (error as? PlayerEpisodeContinuationError)?.resolvedFileRejectionMode {
                        reportUnsupported(stream, mode)
                    }
                    self.error = PlayerViewStatePolicy.userVisibleErrorDescription(error.localizedDescription)
                }
            case .readyLinkTimedOut:
                error = "The ready link took too long. Your video hasn’t changed."
            case .failed:
                error = "This version isn’t ready to open. Your video hasn’t changed."
            case .superseded:
                break
            }
        }
    }

    private func showChangedSelection() {
        openingRow = nil
        if access.ownsResumeVersions(resumeVersionID) {
            error = PlayerSourceChoicePolicy.CheckedDestinationChanged.message
        } else {
            error = "These versions have expired. Choose Search Again for current results."
        }
    }
}

struct PlayerResumeVersionsNotice: View {
    var body: some View {
        Label("From your last search. Different cuts may resume at a different scene.", systemImage: "clock.arrow.circlepath")
            .font(.callout)
            .foregroundStyle(VPColor.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct PlayerReadySourceFinderScopeAction: View {
    let expandedCandidates: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            Label(expandedCandidates ? "Expanded only" : "All versions",
                  systemImage: expandedCandidates ? "arrow.up.left.and.arrow.down.right" : "rectangle.on.rectangle")
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(VPButtonStyle(kind: .secondary))
        .accessibilityIdentifier("player.sources.finder.changeCandidateScope")
        .accessibilityHint(expandedCandidates ? "Shows candidates for Apple Expanded View without starting a new search."
            : "Includes windowed versions without clearing the other filters.")
    }
}

/// In the movie window, keep the first version next to the title instead
/// of below every possible filter. A hidden filter still needs a label.
struct PlayerReadyFinderWindowHeader: View {
    let preview: MediaPreview
    let search: TorrentSearchState?
    let showsPreviousResults: Bool
    var knownUnavailable = 0
    let scopeAction: PlayerReadySourceFinderScopeAction?
    @State var showsFilters = false

    var episodeLabel: String? {
        guard preview.type == .series, let season = preview.seasonNumber, let episode = preview.episodeNumber,
              EpisodePlaybackCoordinate(season: season, episode: episode) != nil else { return nil }
        // An opaque catalog ID may not contain the numbers. Use the live
        // target's coordinates when checking a possibly stale title prefix.
        return PlayerOpeningIdentity(scope: .standard, mediaTitle: preview.title, fileName: "",
            episodeID: "s\(season)e\(episode)", episodeTitle: preview.episodeTitle, details: nil)?.episode
            ?? "S\(season) E\(episode)"
    }

    var activeFilters: [String] { filterLabels(includeResolution: true) }

    private func filterLabels(includeResolution: Bool) -> [String] {
        guard let search else { return [] }
        let filters = search.pickerFilters
        var labels: [String] = []
        if search.isFindingRelease { labels.append(search.releaseSearchText) }
        if includeResolution, let quality = filters.quality {
            labels.append(quality == .unknown ? "Unknown resolution" : quality.rawValue)
        }
        if let codec = filters.codec { labels.append(codec == .unknown ? "Unknown codec" : codec.rawValue) }
        if filters.hidesCombinedFiles { labels.append("Combined files hidden") }
        return labels
    }

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: VPSpace.normal) {
                    identity.fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 0)
                    controls.fixedSize(horizontal: true, vertical: false)
                }
                VStack(alignment: .leading, spacing: VPSpace.tight) {
                    identity
                    controls
                }
            }
            if scopeAction?.expandedCandidates == false {
                Text(onlyUnavailableMatches
                     ? "Choose All versions to include window-only options, or search again."
                     : "Open a version here, then expand once it’s ready.")
                    .font(.callout)
                    .foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if showsPreviousResults { PlayerResumeVersionsNotice() }
            if let search, showsFilters {
                PlayerReadySourceFinderRefinements(search: search, includesEpisodeFiles: preview.type == .series)
            } else if let search {
                PlayerVersionResolutionPicker(ready: search)
                let otherFilters = filterLabels(includeResolution: false)
                if !otherFilters.isEmpty {
                    Text(otherFilters.joined(separator: " · "))
                        .font(VPFont.captionEmph)
                        .foregroundStyle(VPColor.textSecondary)
                        .accessibilityLabel("Active filters: \(otherFilters.joined(separator: ", "))")
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var identity: some View {
        VStack(alignment: .leading, spacing: VPSpace.micro) {
            Text(preview.title).font(VPFont.title2).accessibilityAddTraits(.isHeader)
            if let episodeLabel { Text(episodeLabel).font(VPFont.body) }
            if let search, !showsFilters, search.pickerSummary.instant > 0 {
                let count = search.matchingResultCount
                let more = search.pickerSummary.hasMorePreviewMatches
                Text(resultLabel(count, more: more))
                    .font(VPFont.captionEmph)
                    .foregroundStyle(VPColor.textSecondary)
                    .accessibilityIdentifier("source.filter-ready-count")
            }
        }
    }

    var onlyUnavailableMatches: Bool {
        guard let search, knownUnavailable > 0 else { return false }
        return !search.canRevealMorePickerRows && search.matchingResultCount == knownUnavailable
    }

    func resultLabel(_ count: Int, more: Bool) -> String {
        if knownUnavailable > 0 {
            // Don't count unseen, unchecked pages as alternatives.
            if more || search?.canRevealMorePickerRows == true { return "\(count)\(more ? "+" : "") results" }
            let others = count - knownUnavailable
            if others <= 0 { return "No other ready versions" }
            return others == 1 ? "1 other ready version" : "\(others) other ready versions"
        }
        return "\(count)\(more ? "+" : "") \(count == 1 && !more ? "ready version" : "ready versions")"
    }

    private var controls: some View {
        FlowLayout(spacing: VPSpace.tight, wrapsWideItems: true) {
            if let search, showsFilters || !activeFilters.isEmpty || search.pickerSummary.instant > 1
                || (preview.type == .series && search.pickerSummary.instant > 0) {
                Button {
                    showsFilters.toggle()
                } label: {
                    Label(showsFilters ? "Hide filters" : "Filters", systemImage: "line.3.horizontal.decrease")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .buttonStyle(VPButtonStyle(kind: activeFilters.isEmpty ? .secondary : .primary))
                .accessibilityValue(activeFilters.isEmpty ? "None applied" : activeFilters.joined(separator: ", "))
                .accessibilityHint("Filter by release name or format without starting a new search.")
                .accessibilityIdentifier("player.sources.finder.filters")
            }
            scopeAction
        }
    }
}

struct PlayerReadySourceFinderHeading: View {
    let preview: MediaPreview
    let isExpanded: Bool
    var isRoom = false
    var onlyExpandedCandidates = false

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            Text(preview.title).font(VPFont.title2).accessibilityAddTraits(.isHeader)
            if let season = preview.seasonNumber, let number = preview.episodeNumber {
                Text(preview.episodeTitle ?? "Season \(season) · Episode \(number)")
                    .font(VPFont.body)
                    .foregroundStyle(VPColor.textSecondary)
            }
            Text(onlyExpandedCandidates ? "Find ready versions that may support Expanded. A choice opens here; expand once the video is ready."
                : isRoom ? "Find a ready version without leaving this room."
                : isExpanded ? "Find a ready version without leaving Apple Expanded View."
                    : "Find a ready version without closing this video.")
                .font(VPFont.body)
            Text("Only ready links are checked. No downloads will start.")
                .font(.callout)
                .foregroundStyle(VPColor.textSecondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Shares the Details picker’s full-result filters without exposing its
/// All Sources scope or transfer actions.
struct PlayerReadySourceFinderRefinements: View {
    let search: TorrentSearchState
    var includesEpisodeFiles = false
    @State var showsReleaseFinder = false

    private var isOpen: Bool { showsReleaseFinder || !search.releaseSearchText.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            if search.pickerSummary.instant > 0 || search.pickerFilters.hasPickerRefinements || search.isFindingRelease {
                SourcePickerControls(summary: search.pickerSummary, matchingCount: search.matchingResultCount,
                    readiness: .none, isFindingRelease: search.isFindingRelease, showsReadyLinkCountOnly: true,
                    filters: Binding(get: { search.pickerFilters }, set: {
                        var filters = $0
                        filters.instantOnly = true
                        search.setPickerFilters(filters)
                    }))
            }
            if includesEpisodeFiles {
                Button {
                    var filters = search.pickerFilters
                    filters.hidesCombinedFiles.toggle()
                    search.setPickerFilters(filters)
                } label: {
                    Label("Hide combined files",
                          systemImage: search.pickerFilters.hidesCombinedFiles ? "checkmark.circle.fill" : "circle")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .accessibilityAddTraits(search.pickerFilters.hidesCombinedFiles ? .isSelected : [])
                .accessibilityHint("Checks the actual filename when a release doesn’t list its files.")
                .accessibilityIdentifier("player.sources.finder.hideCombinedFiles")
            }
            if search.pickerSummary.instant > 1 || isOpen {
                SourceReleaseFinder(isOpen: isOpen, text: Binding(get: { search.releaseSearchText },
                    set: { search.setReleaseSearchText($0) }),
                    onOpen: { showsReleaseFinder = true }, onClose: {
                        search.setReleaseSearchText("")
                        showsReleaseFinder = false
                    })
            }
        }
    }
}

struct PlayerReadyFinderSourceLimits: Equatable {
    let excludedReleases: Int
    let activeLimits: [String]

    @MainActor init?(search: TorrentSearchState, searchSettled: Bool) {
        guard searchSettled, search.didSearch, search.filteredResultCount > 0 else { return nil }
        excludedReleases = search.filteredResultCount
        activeLimits = search.activeFilterDescriptions
    }

    var title: String {
        excludedReleases == 1 ? "Source limits hid 1 release" : "Source limits hid \(excludedReleases) releases"
    }
}

struct PlayerReadyFinderSourceLimitsNotice: View {
    let report: PlayerReadyFinderSourceLimits
    var editsInSheet: Bool
    let onEdit: () -> Void

    var body: some View {
        VPCard {
            VStack(alignment: .leading, spacing: VPSpace.snug) {
                Label(report.title, systemImage: "line.3.horizontal.decrease.circle")
                    .font(VPFont.rowTitle)
                    .accessibilityAddTraits(.isHeader)
                Text(report.activeLimits.joined(separator: " · "))
                    .font(VPFont.body)
                Text("Excluded releases aren’t necessarily ready to play. Your current video hasn’t changed.")
                    .font(VPFont.caption)
                    .foregroundStyle(VPColor.textSecondary)
                if editsInSheet {
                    Button("Edit Source Limits", systemImage: "slider.horizontal.3", action: onEdit)
                        .buttonStyle(VPButtonStyle(kind: .secondary))
                        .accessibilityHint("Edits saved filters without starting a different version.")
                        .accessibilityIdentifier("player.sources.finder.editLimits")
                } else {
                    Text("Change these limits in Settings → Playback.")
                        .font(VPFont.caption)
                        .foregroundStyle(VPColor.textSecondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityIdentifier("player.sources.finder.sourceLimits")
    }
}

struct PlayerReadySourceFinderEmpty: View {
    let isRefined: Bool
    let canRecheck: Bool
    let clearFilters: () -> Void
    let recheck: () -> Void
    let searchAgain: () -> Void
    var incompatibleRoute: PlayerReadySourceFinderRoute? = nil
    var sourceLimitsExcludedReleases = false

    var body: some View {
        if let incompatibleRoute {
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                Text(incompatibleRoute.blockedTitle)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Text(incompatibleRoute.blockedMessage)
                    .font(.callout)
                    .foregroundStyle(VPColor.textSecondary)
                Button(isRefined ? "Clear Filters" : "Search Again", action: isRefined ? clearFilters : searchAgain)
                    .buttonStyle(VPButtonStyle(kind: .primary))
                if canRecheck {
                    Button("Check Availability Again", action: recheck)
                        .buttonStyle(VPButtonStyle(kind: .secondary))
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(VPSpace.normal)
            .frame(maxWidth: 520, alignment: .leading)
            .glassSurface(.rest, cornerRadius: VPRadius.surface)
        } else if canRecheck {
            VPStateCard(systemImage: "arrow.clockwise", title: "Availability not confirmed",
                message: "Some links couldn’t be checked. Check them again without restarting the search or downloading anything.",
                actionTitle: "Check Availability Again", action: recheck)
            if isRefined {
                Button("Clear Filters", systemImage: "xmark", action: clearFilters)
                    .buttonStyle(VPButtonStyle(kind: .secondary))
            }
        } else if isRefined {
            VPStateCard(systemImage: "line.3.horizontal.decrease.circle", title: "No ready links match",
                message: "Clear filters to widen the list of ready versions.",
                actionTitle: "Clear Filters", action: clearFilters)
        } else if !sourceLimitsExcludedReleases {
            VPStateCard(systemImage: "bolt.slash", title: "No ready sources found",
                message: "Keep watching, or search again. Nothing was downloaded.",
                actionTitle: "Search Again", action: searchAgain)
        }
    }
}

struct PlayerReadySourceFinderRow: View {
    let source: TorrentResult
    let isOpening: Bool
    let isSelected: Bool
    let restriction: SourceRowPolicy.PlaybackRestriction?
    var currentVersion: PlayerSourceChoicePolicy.ReadyFinderPlayback? = nil
    var isKnownCombined = false
    let onSwitch: () -> Void

    var body: some View {
        if let currentVersion {
            let windowOnly = !currentVersion.hasFailed && restriction != nil
                && currentVersion.refusals.contains(currentVersion.stream, in: .apple)
            PlayerSourceVersionCard(stream: currentVersion.stream, role: .current(failed: currentVersion.hasFailed),
                                    windowOnly: windowOnly)
        } else {
            VStack(alignment: .leading, spacing: VPSpace.micro) {
                if isKnownCombined {
                    Label("Combined episode file", systemImage: "film.stack")
                        .font(VPFont.captionEmph)
                        .foregroundStyle(VPColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                TorrentResultRow(torrent: source, isPlayerOpening: .constant(isOpening), playerOpeningError: .constant(nil),
                    isActivePlay: isSelected, openingAction: isSelected ? .play : nil, playbackRestriction: restriction,
                    onPlay: { action in
                        guard action == .play, source.isInstantPlaybackCandidate, !isOpening, restriction == nil else { return }
                        onSwitch()
                    }, onDownload: nil, readySwitchAction: true)
            }
        }
    }
}

struct PlayerSourceCheckInset: ViewModifier {
    struct Failure {
        let message: String
        var retry: (() -> Void)? = nil
        let dismiss: () -> Void
    }

    let cancel: (() -> Void)?
    var failure: Failure? = nil

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            if let cancel { PlayerSourceCheckBar(cancel: cancel) }
            else if let failure { PlayerSourceFailureBar(failure: failure) }
        }
    }
}

struct PlayerSourceFailureBar: View {
    let failure: PlayerSourceCheckInset.Failure
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        Group {
            if let retry = failure.retry {
                if textSize.isAccessibilitySize {
                    stacked(retry)
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: VPSpace.normal) {
                            notice.frame(idealWidth: 260, maxWidth: .infinity, alignment: .leading)
                            actions(retry)
                        }
                        stacked(retry)
                    }
                }
            } else {
                HStack(alignment: .top, spacing: VPSpace.tight) {
                    notice.frame(maxWidth: .infinity, alignment: .leading)
                    dismissButton
                }
            }
        }
        .padding(.horizontal, VPSpace.normal)
        .padding(.vertical, VPSpace.tight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(VPColor.abyss)
        .overlay(alignment: .top) { Divider() }
    }

    private var notice: some View {
        Label(failure.message, systemImage: "exclamationmark.circle")
            .font(.callout)
            .foregroundStyle(VPColor.warning)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("player.sources.failure")
    }

    private var dismissButton: some View {
        Button(action: failure.dismiss) {
            Label("Dismiss Message", systemImage: "xmark").labelStyle(.iconOnly)
        }
        .buttonStyle(VPButtonStyle(kind: .icon))
        .accessibilityLabel("Dismiss Message")
    }

    private func actions(_ retry: @escaping () -> Void) -> some View {
        HStack(spacing: VPSpace.tight) {
            retryButton(retry)
            dismissButton
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func stacked(_ retry: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            notice
            ViewThatFits(in: .horizontal) {
                actions(retry)
                VStack(alignment: .leading, spacing: VPSpace.tight) {
                    retryButton(retry)
                    dismissButton
                }
            }
        }
    }

    private func retryButton(_ retry: @escaping () -> Void) -> some View {
        Button("Try Again", systemImage: "arrow.clockwise", action: retry)
            .buttonStyle(VPButtonStyle(kind: .secondary))
            .accessibilityHint("Checks the same version without downloading it.")
    }
}

struct PlayerSourceCheckBar: View {
    let cancel: () -> Void
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        Group {
            if textSize.isAccessibilitySize {
                stacked
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: VPSpace.normal) {
                        status.fixedSize()
                        Spacer(minLength: 0)
                        cancelButton.fixedSize(horizontal: true, vertical: false)
                    }
                    stacked
                }
            }
        }
        .padding(.horizontal, VPSpace.normal)
        .padding(.vertical, VPSpace.tight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(VPColor.abyss)
        .overlay(alignment: .top) { Divider() }
    }

    private var stacked: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) { status; cancelButton }
    }

    private var status: some View {
        InlineLoadingStatusView(title: "Checking this source…")
            .fixedSize(horizontal: false, vertical: true)
    }

    private var cancelButton: some View {
        Button("Cancel Check", systemImage: "xmark", action: cancel)
            .buttonStyle(VPButtonStyle(kind: .secondary))
            .accessibilityIdentifier("player.sources.cancelCheck")
            .accessibilityHint("Stops checking without switching the video or leaving Playback Sources.")
    }
}

struct PlayerSourceReadingSurface: ViewModifier {
    func body(content: Content) -> some View {
        content
            .foregroundStyle(VPColor.textPrimary)
            // Keep filenames and format metadata against a stable surface,
            // including when the shared player continues behind this sheet.
            .playerPanelPage()
    }
}

struct PlayerSourceChoiceContent: View {
    let current: StreamInfo
    let streams: [StreamInfo]
    let scope: PlaybackSessionScope
    let mode: PlayerPlaybackMode?
    let errorMessage: String?
    var currentSourceFailed = false
    let isExpanded: Bool
    var activeEngine: PlayerEngineKind? = nil
    let onSelect: (PlayerSourceChoicePolicy.Row) -> Void
    let onFindMore: PlayerSourceChoiceList.FindSources?
    let onRetry: () -> Void
    var isCheckingSelection = false
    var findsSourcesInPlayer = false
    var onFindExpanded: PlayerSourceChoiceList.FindSources? = nil
    var onlyExpandedCandidates = false
    var refusals = PlayerSourceChoicePolicy.CopyRefusals()
    var sourceLimits: PlayerSourceChoicePolicy.QueuedSourceLimits.ReadState = .checking
    var onRetrySourceLimits: () -> Void = {}

    var body: some View {
        // Expanded already owns a native player. A saved Direct preference
        // for the next video must not change admission for this scene.
        let mode: PlayerPlaybackMode? = isExpanded ? .apple : self.mode
        let errorMessage = isExpanded ? nil : self.errorMessage
        let rows = PlayerSourceChoicePolicy.menuRows(currentID: current.id, in: streams, mode: mode, scope: scope,
            requiresAppleExpanded: isExpanded || onlyExpandedCandidates, refusals: refusals)
        let visibleRows = onlyExpandedCandidates ? (mode == .apple ? rows.filter { $0.expansionOption == .candidate } : []) : rows
        let versions = PlayerSourceChoicePolicy.QueuedSourceLimits.VisibleVersions(rows: visibleRows, scope: scope, state: sourceLimits)
        LazyVStack(alignment: .leading, spacing: VPSpace.snug) {
            PlayerSourceVersionCard(stream: current, role: .current(failed: currentSourceFailed), activeEngine: activeEngine)
            PlayerSourceVersionBrowser(inventory: .init(versions.rows), mode: mode, isExpanded: isExpanded,
                errorMessage: errorMessage,
                isChecking: isCheckingSelection, onSelect: onSelect, onFindMore: onFindMore, onRetry: onRetry,
                findsSourcesInPlayer: findsSourcesInPlayer, onFindExpanded: onFindExpanded,
                onlyExpandedCandidates: onlyExpandedCandidates, sourceLimitNotice: versions.notice,
                onRetrySourceLimits: onRetrySourceLimits)
                .id(current.id)
        }
    }

}

/// Own the temporary refinements here, below the source/engine admission
/// pass, so typing doesn't revalidate files or re-resolve playback links.
struct PlayerSourceVersionBrowser: View {
    let inventory: PlayerSourceChoicePolicy.VersionInventory
    let mode: PlayerPlaybackMode?
    let isExpanded: Bool
    let errorMessage: String?
    let isChecking: Bool
    let onSelect: (PlayerSourceChoicePolicy.Row) -> Void
    let onFindMore: PlayerSourceChoiceList.FindSources?
    let onRetry: () -> Void
    var findsSourcesInPlayer = false
    var onFindExpanded: PlayerSourceChoiceList.FindSources? = nil
    var onlyExpandedCandidates = false
    var sourceLimitNotice: PlayerSourceChoicePolicy.QueuedSourceLimits.VisibleVersions.Notice? = nil
    var onRetrySourceLimits: () -> Void = {}
    @State var showsFilters = false
    @State var filter = PlayerSourceChoicePolicy.VersionFilter()
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let matches = inventory.matching(filter)
        let eligible = matches.filter(\.route.canSelect)
        let blocked = matches.filter { !$0.route.canSelect }
        let hasSelectableSource = inventory.rows.contains { $0.route.canSelect }
        LazyVStack(alignment: .leading, spacing: VPSpace.snug) {
            switchHeader(promotesSearch: !hasSelectableSource || searchesExpandedCandidates && eligible.isEmpty)
            if let errorMessage {
                Text(errorMessage).font(.callout).foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Retry Loading Playback Engine", systemImage: "arrow.clockwise", action: onRetry)
                    .buttonStyle(VPButtonStyle(kind: .secondary))
            } else if onlyExpandedCandidates, mode == .ksPlayerDirect {
                filterNotice("Apple's player is no longer selected",
                    detail: "Go back to Viewing to check your default player or browse ordinary Playback Sources. Your video hasn’t changed.")
            } else if let mode {
                Text(isExpanded ? "Apple's player · Apple Expanded View" : "Saved engine: \(mode.title)")
                    .font(.callout).foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let sourceLimitNotice {
                    queuedSourceLimitStatus(sourceLimitNotice)
                }
                if showsFilters {
                    filterControls
                } else {
                    PlayerVersionResolutionPicker(options: inventory.selectableResolutions(for: filter),
                        selection: filter.resolution) { filter.resolution = $0 }
                        .disabled(isChecking)
                    if filter.withoutResolution.isActive {
                        PlayerSourceActiveFilters(filter: filter.withoutResolution, onClear: { filter = .init() })
                            .disabled(isChecking)
                    }
                }
                if onlyExpandedCandidates {
                    Text("These versions open in the movie window. You can expand a version after Apple's player opens it.")
                        .font(.callout)
                        .foregroundStyle(VPColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if inventory.rows.isEmpty {
                    if sourceLimitNotice == nil {
                        if onlyExpandedCandidates {
                            filterNotice("No Expanded candidates in this session",
                                detail: onFindExpanded == nil ? "Go back to browse other versions."
                                    : "Find ready candidates or go back to browse other versions.")
                        } else {
                            Text("No other sources are in this playback session.")
                                .font(.callout).foregroundStyle(VPColor.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                } else if matches.isEmpty && filter.hidesCombinedFiles {
                    filterNotice("No other files match",
                        detail: "Show combined files again or clear the other filters.")
                } else if matches.isEmpty && filter.onlyExpandedCandidates {
                    filterNotice("No Expanded candidates match",
                        detail: onFindMore == nil ? "Clear filters to see other versions."
                            : "Clear filters to see other versions, or find more ready sources.")
                } else if matches.isEmpty {
                    filterNotice("No versions match", detail: "Try a different release name or resolution.")
                } else if filter.isActive && eligible.isEmpty {
                    filterNotice("No playable matches",
                        detail: isExpanded ? "The matching versions can’t open in Apple Expanded View."
                            : "The matching versions can’t open with your saved engine.")
                } else if !hasSelectableSource {
                    Text(isExpanded ? "No other sources in this list work in Apple Expanded View."
                        : "No other source in this list is available for your saved engine.")
                        .font(.callout).foregroundStyle(VPColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(eligible) { row in
                    Button { onSelect(row) } label: {
                        PlayerSourceVersionCard(stream: row.stream, role: .choice,
                            expansionOption: isExpanded ? nil : row.expansionOption)
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .disabled(isChecking)
                    .accessibilityHint(PlayerSourceChoicePolicy.requiresManagedIndexCheck(row.stream, route: row.route)
                        ? "Checks this download’s seek index before switching to Apple's player."
                        : row.route == .avPlayer ? "Switches to this version in Apple's player." : "Switches to this version in VPStudio Player.")
                }
            } else {
                InlineLoadingStatusView(title: "Checking your saved playback engine…")
            }

            if mode != nil && !blocked.isEmpty && filter.isActive {
                Label("Unavailable Matches (\(blocked.count))", systemImage: "exclamationmark.circle")
                    .font(.callout.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                unavailableRows(blocked)
            } else if mode != nil && !blocked.isEmpty {
                DisclosureGroup {
                    unavailableRows(blocked).padding(.top, VPSpace.tight)
                } label: {
                    Label("Unavailable sources (\(blocked.count))", systemImage: "exclamationmark.circle")
                        .font(.callout.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: VPSpace.minTapTarget, alignment: .leading)
                }
                .padding(.horizontal, VPSpace.snug)
                .background(VPColor.glassTintRest, in: RoundedRectangle(cornerRadius: VPRadius.control))
                .accessibilityIdentifier("player.sources.unavailable")
            }
        }
    }

    @ViewBuilder
    private func queuedSourceLimitStatus(_ notice: PlayerSourceChoicePolicy.QueuedSourceLimits.VisibleVersions.Notice) -> some View {
        switch notice {
        case .checking:
            InlineLoadingStatusView(title: "Checking source limits…")
        case .unavailable:
            filterNotice("Couldn’t check saved source limits",
                detail: "Online versions are hidden. Your current version and local files aren’t affected.")
            Button("Retry Source Limits", systemImage: "arrow.clockwise", action: onRetrySourceLimits)
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .disabled(isChecking)
                .accessibilityIdentifier("player.sources.retryLimits")
        case .hidden(let count):
            Label(count == 1 ? "Saved limits hide 1 online version" : "Saved limits hide \(count) online versions",
                  systemImage: "line.3.horizontal.decrease")
                .font(.callout)
                .foregroundStyle(VPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("player.sources.hiddenByLimits")
        }
    }

    private func unavailableRows(_ rows: [PlayerSourceChoicePolicy.Row]) -> some View {
        LazyVStack(alignment: .leading, spacing: VPSpace.tight) {
            ForEach(rows) { row in
                PlayerSourceVersionCard(stream: row.stream, role: .unavailable(row.route.unavailableLabel))
            }
        }
    }

    private var canFilter: Bool {
        mode != nil && errorMessage == nil
            && (inventory.rows.count > 1 || inventory.hasCombinedFiles || showsFilters || filter.isActive
                || !onlyExpandedCandidates && mode == .apple && onFindExpanded != nil)
    }

    private var searchesExpandedCandidates: Bool { onlyExpandedCandidates || filter.onlyExpandedCandidates }

    private func switchHeader(promotesSearch: Bool) -> some View {
        let heading = Text("Other Versions")
            .font(.headline)
            .accessibilityAddTraits(.isHeader)
            .fixedSize(horizontal: false, vertical: true)
        return Group {
            if canFilter || onFindMore != nil || (searchesExpandedCandidates && mode == .apple && onFindExpanded != nil) {
                if textSize.isAccessibilitySize {
                    stackedHeader(heading, promotesSearch: promotesSearch)
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: VPSpace.snug) {
                            heading.fixedSize()
                            Spacer(minLength: VPSpace.tight)
                            HStack(spacing: VPSpace.tight) { headerActions(promotesSearch: promotesSearch) }
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        stackedHeader(heading, promotesSearch: promotesSearch)
                    }
                }
            } else {
                heading
            }
        }
    }

    private func stackedHeader(_ heading: some View, promotesSearch: Bool) -> some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            heading
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                headerActions(promotesSearch: promotesSearch)
            }
        }
    }

    @ViewBuilder
    private func headerActions(promotesSearch: Bool) -> some View {
        if canFilter {
            Button(showsFilters ? "Hide Filters" : "Filter Versions",
                systemImage: showsFilters ? "xmark" : "line.3.horizontal.decrease") {
                showsFilters.toggle()
            }
            .buttonStyle(VPButtonStyle(kind: .secondary))
            .disabled(isChecking)
            .accessibilityIdentifier("player.sources.filters")
            .accessibilityHint(showsFilters ? "Hides these controls without clearing your filters."
                : "Narrows the versions already in this list without searching for new sources.")
        }
        if searchesExpandedCandidates, mode == .apple, let onFindExpanded {
            Button {
                onFindExpanded(.init(filter))
            } label: {
                Label("Find Expanded Candidates", systemImage: "magnifyingglass")
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(VPButtonStyle(kind: promotesSearch ? .primary : .secondary))
            .disabled(isChecking || mode != .apple)
            .accessibilityHint("Searches for ready versions that can be checked for Expanded without closing the video.")
            .accessibilityIdentifier("player.sources.findExpandedCandidates")
        } else if !onlyExpandedCandidates, let onFindMore {
            Button(findsSourcesInPlayer ? "Find Ready Sources" : "Find More Sources",
                   systemImage: "magnifyingglass") { onFindMore(.init(filter)) }
                .buttonStyle(VPButtonStyle(kind: promotesSearch ? .primary : .secondary))
                .disabled(isChecking)
                .accessibilityHint(findsSourcesInPlayer ? "Searches ready versions without closing this video."
                    : "Returns to source search for this same video.")
                .accessibilityIdentifier("player.sources.findMore")
        }
    }

    private var filterControls: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            Text(inventory.hasCombinedFiles ? "Filter by name, resolution or file contents" : "Filter by release name or resolution")
                .font(.callout.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
            TextField("Release name", text: Binding(get: { filter.name }, set: {
                filter.name = String($0.prefix(SourceReleaseQuery.maximumInputLength))
            }), prompt: Text("e.g. Extended or Dual Audio"))
            .textFieldStyle(.plain)
            .padding(.horizontal, VPSpace.normal)
            .frame(minHeight: VPSpace.minTapTarget)
            .background(VPColor.contentPlane, in: RoundedRectangle(cornerRadius: VPRadius.control))
            .accessibilityIdentifier("player.sources.releaseName")
            .accessibilityHint("Filters the versions already available for this video.")
            if !isExpanded && !onlyExpandedCandidates && (mode == .apple || filter.onlyExpandedCandidates
                || inventory.rows.contains(where: { $0.expansionOption == .candidate })) {
                Button {
                    filter.onlyExpandedCandidates.toggle()
                } label: {
                    Label("Expanded candidates only",
                          systemImage: filter.onlyExpandedCandidates ? "checkmark.circle.fill" : "circle")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .accessibilityAddTraits(filter.onlyExpandedCandidates ? [.isSelected] : [])
                .accessibilityHint("Filters the versions in this list. Apple's player still checks the source when you switch.")
                .accessibilityIdentifier("player.sources.expandedCandidates")
                Text("Apple's player still checks the source when you switch.")
                    .font(.caption)
                    .foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if inventory.hasCombinedFiles || filter.hidesCombinedFiles {
                Button {
                    filter.hidesCombinedFiles.toggle()
                } label: {
                    Label("Hide combined files", systemImage: filter.hidesCombinedFiles ? "checkmark.circle.fill" : "circle")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .accessibilityAddTraits(filter.hidesCombinedFiles ? [.isSelected] : [])
                .accessibilityHint("Hides files whose filenames list multiple episodes. Your open video won’t change.")
                .accessibilityIdentifier("player.sources.hideCombinedFiles")
            }
            FlowLayout(spacing: VPSpace.tight) {
                Menu {
                    Picker("Resolution", selection: $filter.resolution) {
                        Text("Any Resolution").tag(nil as VideoQuality?)
                        ForEach(filterResolutions, id: \.self) { quality in
                            Text(resolutionLabel(quality)).tag(Optional(quality))
                        }
                    }
                } label: {
                    Label(filter.resolution.map(resolutionLabel) ?? "Any Resolution",
                          systemImage: "rectangle")
                }
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .accessibilityLabel("Resolution")
                .accessibilityValue(filter.resolution.map(resolutionLabel) ?? "Any")
                .accessibilityIdentifier("player.sources.resolution")

                if filter.isActive || !filter.name.isEmpty {
                    Button("Clear Filters", systemImage: "arrow.counterclockwise") { filter = .init() }
                        .buttonStyle(VPButtonStyle(kind: .tertiary))
                        .accessibilityIdentifier("player.sources.clearFilters")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .disabled(isChecking)
    }

    private var filterResolutions: [VideoQuality] {
        if let selected = filter.resolution, !inventory.resolutions.contains(selected) {
            return inventory.resolutions + [selected]
        }
        return inventory.resolutions
    }

    private func resolutionLabel(_ quality: VideoQuality) -> String {
        quality == .unknown ? "Unknown Resolution" : quality.rawValue
    }

    private func filterNotice(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: VPSpace.micro) {
            Text(title).font(VPFont.rowTitle).accessibilityAddTraits(.isHeader)
            Text(detail).font(.callout).foregroundStyle(VPColor.textSecondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct PlayerSourceActiveFilters: View {
    let filter: PlayerSourceChoicePolicy.VersionFilter
    let onClear: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.micro) {
            Text("Filters active").font(VPFont.captionEmph)
            FlowLayout(spacing: VPSpace.tight, wrapsWideItems: true) {
                if SourceReleaseQuery(filter.name).isActive {
                    Text("Release: \(filter.name)").fixedSize(horizontal: false, vertical: true)
                }
                if let resolution = filter.resolution {
                    Text(resolution == .unknown ? "Unknown resolution" : resolution.rawValue)
                }
                if filter.onlyExpandedCandidates { Text("Expanded candidates only") }
                if filter.hidesCombinedFiles { Text("Combined files hidden") }
            }
            .font(VPFont.caption)
            .foregroundStyle(VPColor.textSecondary)
            Button("Clear Filters", systemImage: "arrow.counterclockwise", action: onClear)
                .buttonStyle(VPButtonStyle(kind: .tertiary))
                .accessibilityIdentifier("player.sources.clearCollapsedFilters")
        }
        .padding(VPSpace.normal)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(.rest, cornerRadius: VPRadius.control)
    }
}

private struct PlayerSourceVersionCard: View {
    enum SourceRole {
        case current(failed: Bool)
        case choice
        case unavailable(String)

        var isCurrent: Bool {
            if case .current = self { return true }
            return false
        }
    }

    let stream: StreamInfo
    let role: SourceRole
    var windowOnly = false
    var activeEngine: PlayerEngineKind?
    var expansionOption: PlayerSourceChoicePolicy.Row.ExpansionOption?
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let name = PlayerSourceChoicePolicy.displayName(for: stream)
        let facts = PlayerSourceChoicePolicy.metadata(for: stream, currentEngine: role.isCurrent ? activeEngine : nil)
        return HStack(alignment: .center, spacing: VPSpace.snug) {
            VStack(alignment: .leading, spacing: VPSpace.micro) {
                if windowOnly {
                    Label("Current version · Window only", systemImage: "macwindow")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(VPColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if case .current(let failed) = role {
                    Label(failed ? "Current Source · Playback failed" : "Current Source · In use",
                        systemImage: failed ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(failed ? VPColor.warning : VPColor.success)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(name)
                    .font(.body.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                if let episodes = PlayerSourceChoicePolicy.combinedEpisodeLabel(for: stream) {
                    Label {
                        VStack(alignment: .leading, spacing: VPSpace.micro) {
                            Text("Combined episodes").font(.caption.weight(.semibold))
                            Text(episodes).font(.caption)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "rectangle.stack")
                            .accessibilityHidden(true)
                    }
                    .foregroundStyle(VPColor.textSecondary)
                }
                if let expansionOption {
                    Label(expansionOption == .candidate ? "Expanded view candidate" : "VPStudio 3D only",
                          systemImage: expansionOption == .candidate ? "arrow.up.left.and.arrow.down.right" : "visionpro")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(VPColor.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !facts.isEmpty {
                    Text(facts)
                        .font(.caption).foregroundStyle(VPColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if case .unavailable(let reason) = role {
                    Text(reason)
                        .font(.caption.weight(.medium)).foregroundStyle(VPColor.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if textSize.isAccessibilitySize, case .choice = role {
                    Label("Switch to this source", systemImage: "arrow.right")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(VPColor.textSecondary)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !textSize.isAccessibilitySize, case .choice = role {
                Label("Switch", systemImage: "arrow.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(VPColor.textSecondary)
                    .labelStyle(.iconOnly)
                    .accessibilityHidden(true)
            }
        }
        .padding(VPSpace.snug)
        .frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget, alignment: .leading)
        .background(role.isCurrent ? VPColor.contentPlane : VPColor.glassTintRest,
                    in: RoundedRectangle(cornerRadius: VPRadius.control))
        .contentShape(.interaction, RoundedRectangle(cornerRadius: VPRadius.control))
        .accessibilityElement(children: .combine)
    }
}

struct PlayerExpandedSourceButton: View {
    let sourceName: String
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: VPSpace.snug) {
                Image(systemName: "film.stack")
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: VPSpace.micro) {
                    Text("Playback Sources").foregroundStyle(.white)
                    Text(sourceName).font(.callout).foregroundStyle(.white.opacity(0.82))
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.82))
                    .accessibilityHidden(true)
            }
            .frame(minHeight: VPSpace.minTapTarget, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel("Playback Sources")
        .accessibilityValue(sourceName)
        .accessibilityHint("Shows sources in this Apple Expanded View")
        .accessibilityIdentifier("player.expanded.sources")
    }
}
#endif
