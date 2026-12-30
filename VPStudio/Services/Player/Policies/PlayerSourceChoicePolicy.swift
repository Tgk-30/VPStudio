import Foundation
import Observation

struct PlayerSavedMovieVersion: Identifiable, Sendable {
    let task: DownloadTask
    let stream: StreamInfo
    private let pin: NativeMediaFileReader.RepresentationPin

    var id: String { task.id }

    init?(_ task: DownloadTask, excluding current: StreamInfo) {
        guard task.mediaType == MediaType.movie.rawValue, task.episodeId == nil,
              let stream = DownloadPlaybackPolicy.sessionRequest(for: task)?.stream,
              PlaybackSessionScope.downloadsOnly.admits(stream),
              stream.managedDownloadID != current.managedDownloadID,
              stream.streamURL.standardizedFileURL != current.streamURL.standardizedFileURL,
              let reader = try? NativeMediaFileReader(url: stream.streamURL) else { return nil }
        self.task = task
        self.stream = stream
        pin = reader.representationPin
    }

    func stillDescribes(_ task: DownloadTask) -> Bool {
        DownloadWatchCatalog.isSameCopy(self.task, task) && isIntact
    }

    var isIntact: Bool { pin.stillDescribes(stream.streamURL) }

    enum Failure: LocalizedError {
        case copyChanged, engineChanged, notPlayable(EmbeddedPlaybackAdmission)

        var errorDescription: String? {
            switch self {
            case .copyChanged: "This saved file changed. Check Saved Versions again. Your video hasn’t changed."
            case .engineChanged: "The saved player changed. Check the available versions again."
            case .notPlayable(let admission): admission.message
            }
        }
    }
}

enum PlayerSourceChoicePolicy {
    enum Route: Equatable {
        case checkingEngine
        case avPlayer
        case ksPlayer
        case requiresKSPlayer
        case requiresCustomStereo
        case refusedCopy(PlayerPlaybackMode)
        case unavailable

        var canSelect: Bool { self == .avPlayer || self == .ksPlayer }

        var unavailableLabel: String {
            switch self {
            case .requiresKSPlayer: "Requires VPStudio Player"
            case .requiresCustomStereo: "Uses VPStudio’s 3D player, not Apple Expanded View"
            case .refusedCopy(let mode): "This copy already failed in \(mode.title)"
            default: "Source unavailable"
            }
        }
    }

    enum Selection: Equatable {
        case obsolete
        case unavailable
        case routeChanged
        case switchTo(StreamInfo)
    }

    struct RecoverySelection {
        let selection: Selection
        var checkedDuration: PlayerSourcePositionMismatch.CheckedLocalDuration? = nil
        var positionMismatch: PlayerSourcePositionMismatch? = nil
        var excludedBySourceLimits = false
    }

    enum QueuedSourceLimits: LocalizedError, Equatable {
        case excluded
        case unavailable

        enum ReadState: Equatable {
            case checking
            case confirmed(SourceFilterOptions)
            case unavailable

            func shows(_ stream: StreamInfo, scope: PlaybackSessionScope) -> Bool {
                guard QueuedSourceLimits.applies(to: stream, scope: scope) else { return true }
                guard case .confirmed(let options) = self else { return false }
                return QueuedSourceLimits.admits(stream, scope: scope, options: options)
            }
        }

        struct VisibleVersions {
            enum Notice: Equatable {
                case checking, unavailable, hidden(count: Int)
            }

            let rows: [Row]
            let notice: Notice?

            init(rows: [Row], scope: PlaybackSessionScope, state: ReadState) {
                self.rows = rows.filter { state.shows($0.stream, scope: scope) }
                let hidden = rows.count - self.rows.count
                if hidden == 0 {
                    notice = nil
                } else {
                    switch state {
                    case .checking: notice = .checking
                    case .unavailable: notice = .unavailable
                    case .confirmed: notice = .hidden(count: hidden)
                    }
                }
            }
        }

        @MainActor @Observable
        final class Preference {
            private(set) var state: ReadState = .checking
            private(set) var revision: UInt64 = 0
            @ObservationIgnored private var requestID: UUID?

            func invalidate() {
                revision &+= 1
                requestID = nil
                state = .checking
            }

            func refresh(read: @escaping @MainActor () async throws -> SourceFilterOptions) async {
                guard !Task.isCancelled else { return }
                let id = UUID()
                requestID = id
                state = .checking
                defer { if requestID == id { requestID = nil } }
                do {
                    let options = try await QueuedSourceLimits.load(ownsChoice: { requestID == id }, read: read)
                    guard !Task.isCancelled, requestID == id else { return }
                    state = .confirmed(options)
                } catch is CancellationError {
                    // Closing the chooser or changing settings retires the old read.
                } catch {
                    guard !Task.isCancelled, requestID == id else { return }
                    state = .unavailable
                }
            }
        }

        var errorDescription: String? {
            switch self {
            case .excluded:
                "This version doesn’t match your saved source limits. Choose another ready version. Your video hasn’t changed."
            case .unavailable:
                "Couldn’t read your saved source limits. Your video hasn’t changed. Try again."
            }
        }

        static func applies(to stream: StreamInfo, scope: PlaybackSessionScope) -> Bool {
            scope.allowsOnlineFeatures && !stream.streamURL.isFileURL
        }

        static func admits(_ stream: StreamInfo, scope: PlaybackSessionScope, options: SourceFilterOptions) -> Bool {
            !applies(to: stream, scope: scope) || SourceFilterPolicy.shouldKeepResolved(stream, options: options)
        }

        @MainActor
        static func load(ownsChoice: () -> Bool, timeout: Duration = PlayerPlaybackSettingsRead.budget,
                         read: @escaping @MainActor () async throws -> SourceFilterOptions) async throws -> SourceFilterOptions {
            guard !Task.isCancelled, ownsChoice() else { throw CancellationError() }
            do {
                let options = try await PlayerPlaybackSettingsRead.value(timeout: timeout, read: read)
                guard !Task.isCancelled, ownsChoice() else { throw CancellationError() }
                return options
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                guard !Task.isCancelled, ownsChoice() else { throw CancellationError() }
                throw Self.unavailable
            }
        }

        @MainActor
        static func confirm(_ stream: StreamInfo, scope: PlaybackSessionScope, ownsChoice: () -> Bool,
                            read: @escaping @MainActor () async throws -> SourceFilterOptions) async throws {
            guard !Task.isCancelled, ownsChoice() else { throw CancellationError() }
            guard applies(to: stream, scope: scope) else { return }
            let options = try await load(ownsChoice: ownsChoice, read: read)
            guard admits(stream, scope: scope, options: options) else { throw Self.excluded }
        }
    }

    struct CheckedDestinationChanged: LocalizedError {
        static let message = "This source changed during the check. Choose it again. Your video hasn’t changed."
        var errorDescription: String? { Self.message }
    }

    /// Before admission, a catalog row may pick up a renewed delivery. Once
    /// checked, however, its file and runtime authority must still be exact.
    /// Neither the row ID nor Codable equality includes all of that evidence.
    static func matchesCheckedDestination(_ checked: StreamInfo, current live: StreamInfo) -> Bool {
        live.id == checked.id && live == checked && live.matchesPlaybackRequest(checked)
            && live.localCheckpointFingerprint == checked.localCheckpointFingerprint
            && live.managedDownloadID == checked.managedDownloadID
            && live.isTrustedConfiguredServerURL == checked.isTrustedConfiguredServerURL
            && live.isTrustedDebridDirectURL == checked.isTrustedDebridDirectURL
            && live.issuedReadyFileLength == checked.issuedReadyFileLength
            && live.issuedDebridFileLength == checked.issuedDebridFileLength
            && live.issuedDebridFileRequiresURLResolution == checked.issuedDebridFileRequiresURLResolution
            && live.permitsUntaggedReadyAVIInspection == checked.permitsUntaggedReadyAVIInspection
    }

    struct RecoveryAttempts {
        private(set) var sourceIDs: Set<String> = []
        private var incompatibleCopyIDs: Set<String> = []

        mutating func record(_ id: String, issue: NativePlaybackStartupIssue?) {
            sourceIDs.insert(id)
            if issue?.prefersAlternateSource == true { incompatibleCopyIDs.insert(id) }
        }

        func rejectingCopies(including currentID: String?, issue: NativePlaybackStartupIssue?) -> Set<String> {
            guard let currentID, issue?.prefersAlternateSource == true else { return incompatibleCopyIDs }
            return incompatibleCopyIDs.union([currentID])
        }
    }

    /// A signed link can change while the actual file stays the same.
    /// Keep refusals local to this player and the engine that refused it.
    struct CopyRefusals {
        var files: [PlayerPlaybackMode: [StreamInfo]] = [:]

        func contains(_ candidate: StreamInfo, in mode: PlayerPlaybackMode?) -> Bool {
            guard let mode, let rejected = files[mode] else { return false }
            return isKnownRejectedCopy(candidate, in: rejected)
        }
    }

    enum ReadyFinderRefusal: LocalizedError, Equatable {
        case currentVersion
        case indistinguishableVersion
        case refusedCopy(PlayerPlaybackMode)

        var errorDescription: String? {
            switch self {
            case .currentVersion: "This is the version already open. Choose another source."
            case .indistinguishableVersion: "This link can’t be distinguished from the open version. Your video hasn’t changed."
            case .refusedCopy(let mode): "This link leads to a copy that already failed in \(mode.title). Choose another version."
            }
        }

        var playbackRestriction: SourceRowPolicy.PlaybackRestriction? {
            guard case .refusedCopy(let mode) = self else { return nil }
            return .init(title: Route.refusedCopy(mode).unavailableLabel,
                         detail: "Choose another version.", showsSettings: false)
        }
    }

    struct ReadyFinderPlayback {
        let stream: StreamInfo
        let hasFailed: Bool
        var completion = CompletionBoundary(wasFinished: false)
        var refusals = CopyRefusals()
        var expandedPosition: NativeExpandedSourcePreparation.SelectionPosition?
    }

    /// Finishing or replaying changes whether a version selection continues
    /// the movie or starts it from the beginning. A pending check is not
    /// permission to silently turn one action into the other.
    struct CompletionBoundary: Equatable {
        enum Change: LocalizedError, Equatable {
            case finished, restarted

            var errorDescription: String? {
                switch self {
                case .finished: "Playback ended during the check. Choose a version again to start from the beginning."
                case .restarted: "Playback started again during the check. Choose a version again to keep your new position."
                }
            }
        }

        let wasFinished: Bool
        var revision: UInt64 = 0

        func change(comparedTo latest: Self) -> Change? {
            guard self != latest else { return nil }
            return latest.wasFinished ? .finished : .restarted
        }
    }

    struct ReadyFinderObservation {
        let row: TorrentResult
        let resolved: StreamInfo
    }

    /// Keep the provider's ranking within each group. A failed copy can
    /// still explain what went wrong, but shouldn't precede another option.
    struct RecoveryResults {
        let rows: [TorrentResult]
        let knownUnavailable: Int

        init(_ delivered: [TorrentResult], current: ReadyFinderPlayback?, mode: PlayerPlaybackMode?,
             observations: [TorrentResult.ID: ReadyFinderObservation]) {
            // A windowed fallback can be playing successfully while this
            // same file has already failed in the requested player.
            guard let current, !delivered.isEmpty,
                  current.hasFailed || current.refusals.contains(current.stream, in: mode) else {
                rows = delivered
                knownUnavailable = 0
                return
            }
            var choices: [TorrentResult] = []
            var unavailable: [TorrentResult] = []
            for row in delivered {
                if readyFinderRowRelation(row, observation: observations[row.id], current: current, mode: mode) == nil {
                    choices.append(row)
                } else {
                    unavailable.append(row)
                }
            }
            knownUnavailable = unavailable.count
            rows = unavailable.isEmpty ? delivered : choices + unavailable
        }
    }

    /// A newly signed CDN address is not a different version. Require exact
    /// request equality or positive file/provider evidence; names and ranks
    /// in a catalog row are not evidence of the file it will resolve.
    static func readyFinderRelation(_ candidate: StreamInfo, current: ReadyFinderPlayback,
                                    mode: PlayerPlaybackMode? = nil) -> ReadyFinderRefusal? {
        let playing = current.stream
        if let mode, current.refusals.contains(candidate, in: mode) { return .refusedCopy(mode) }
        if candidate.matchesPlaybackRequest(playing) {
            return .currentVersion
        }
        if !current.hasFailed && representsSameResolvedProviderFile(playing, candidate) {
            return .currentVersion
        }
        return nil
    }

    static func isCurrentReadyFinderRow(_ row: TorrentResult, observation: ReadyFinderObservation?,
                                        current: ReadyFinderPlayback) -> Bool {
        readyFinderRowRelation(row, observation: observation, current: current, mode: nil) == .currentVersion
    }

    static func readyFinderRowRelation(_ row: TorrentResult, observation: ReadyFinderObservation?,
                                       current: ReadyFinderPlayback, mode: PlayerPlaybackMode?) -> ReadyFinderRefusal? {
        if let observation, row.matchesReadyListing(observation.row),
           let relation = readyFinderRelation(observation.resolved, current: current, mode: mode) { return relation }
        guard !row.requiresDebridResolution, let direct = row.directStreamInfo else { return nil }
        if let mode, current.refusals.contains(direct, in: mode) { return .refusedCopy(mode) }
        return direct.matchesPlaybackRequest(current.stream) ? .currentVersion : nil
    }

    private static func representsSameResolvedProviderFile(_ lhs: StreamInfo, _ rhs: StreamInfo) -> Bool {
        guard !lhs.streamURL.isFileURL, !rhs.streamURL.isFileURL,
              lhs.requestHeaders == rhs.requestHeaders,
              let a = lhs.recoveryContext, let b = rhs.recoveryContext,
              let hash = DebridHashValidator.normalizedInfoHash(a.infoHash),
              hash == DebridHashValidator.normalizedInfoHash(b.infoHash),
              let provider = a.resolvedDebridServiceType, provider == b.resolvedDebridServiceType,
              a.effectiveResolutionAuthority == b.effectiveResolutionAuthority,
              a.mediaID == b.mediaID, a.mediaType == b.mediaType,
              a.seasonNumber == b.seasonNumber, a.episodeNumber == b.episodeNumber,
              let file = a.resolvedFileName, !file.isEmpty, file == b.resolvedFileName,
              let bytes = a.resolvedFileSizeBytes, bytes > 0, bytes == b.resolvedFileSizeBytes,
              lhs.sizeBytes.map({ $0 == bytes }) ?? true, rhs.sizeBytes.map({ $0 == bytes }) ?? true else { return false }
        return true
    }

    struct Row: Identifiable {
        enum ExpansionOption: Equatable {
            case candidate, customStereo
        }

        let stream: StreamInfo
        let route: Route
        var id: String { stream.id }

        var expansionOption: ExpansionOption? {
            guard route == .avPlayer else { return nil }
            return PlayerEngineSelector().requiresCustomStereoSurface(for: stream) ? .customStereo : .candidate
        }
    }

    struct VersionFilter: Equatable {
        var name = ""
        var resolution: VideoQuality?
        var onlyExpandedCandidates = false
        var hidesCombinedFiles = false

        var isActive: Bool {
            hidesCombinedFiles || onlyExpandedCandidates || resolution != nil || SourceReleaseQuery(name).isActive
        }

        var withoutResolution: Self {
            var copy = self
            copy.resolution = nil
            return copy
        }
    }

    /// Filter the presentation of the already-admitted session rows. This
    /// neither checks another link nor changes the row handed to selection.
    struct VersionInventory {
        let rows: [Row]
        let resolutions: [VideoQuality]
        let hasCombinedFiles: Bool
        private let fileNames: [String]
        private let combinedFiles: [Bool]

        init(_ rows: [Row]) {
            self.rows = rows
            resolutions = Set(rows.map(\.stream.quality)).sorted { $0.sortOrder > $1.sortOrder }
            fileNames = rows.map { SourceReleaseQuery.index(PlayerSourceChoicePolicy.displayName(for: $0.stream)) }
            let combined = rows.map { PlayerSourceChoicePolicy.combinedEpisodeLabel(for: $0.stream) != nil }
            combinedFiles = combined
            hasCombinedFiles = combined.contains(true)
        }

        // Keep sibling resolutions reachable after one is selected. A row
        // shown only to explain a refusal is not a switching opportunity.
        func selectableResolutions(for filter: VersionFilter) -> [VideoQuality] {
            let choices = matching(filter.withoutResolution).lazy.filter(\.route.canSelect)
            return Set(choices.map(\.stream.quality)).sorted(by: >)
        }

        func matching(_ filter: VersionFilter) -> [Row] {
            let query = SourceReleaseQuery(filter.name)
            guard query.isActive || filter.resolution != nil || filter.onlyExpandedCandidates || filter.hidesCombinedFiles
            else { return rows }
            return rows.indices.compactMap { index in
                let row = rows[index]
                guard filter.resolution == nil || row.stream.quality == filter.resolution,
                      !filter.onlyExpandedCandidates || row.expansionOption == .candidate,
                      !filter.hidesCombinedFiles || !combinedFiles[index],
                      query.matches(fileNames[index]) else { return nil }
                return row
            }
        }
    }

    struct WindowedContext: Equatable {
        let sourceID: String
        let sourceRevision: UUID
        let episodeID: String?
        let scope: PlaybackSessionScope
    }

    struct WindowedCommitSettings: Sendable {
        let mode: PlayerPlaybackMode
        let limits: SourceFilterOptions?
    }

    enum WindowedCommitRefusal: LocalizedError, Equatable {
        case engineChanged, settingsUnavailable

        var errorDescription: String? {
            switch self {
            case .engineChanged: "Your saved player changed. Choose a source for the current engine. Your video hasn’t changed."
            case .settingsUnavailable: "Couldn’t confirm the saved player and source limits. Your video hasn’t changed. Try again."
            }
        }
    }

    @MainActor
    static func confirmWindowedCommit(_ stream: StreamInfo, expectedMode: PlayerPlaybackMode, scope: PlaybackSessionScope,
                                      release: TorrentResult? = nil, ownsChoice: () -> Bool,
                                      read: @escaping @MainActor (Bool) async throws -> WindowedCommitSettings) async throws {
        guard !Task.isCancelled, ownsChoice() else { throw CancellationError() }
        let checksLimits = QueuedSourceLimits.applies(to: stream, scope: scope)
        let saved: WindowedCommitSettings
        do {
            saved = try await PlayerPlaybackSettingsRead.value { try await read(checksLimits) }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            guard !Task.isCancelled, ownsChoice() else { throw CancellationError() }
            throw WindowedCommitRefusal.settingsUnavailable
        }
        guard !Task.isCancelled, ownsChoice() else { throw CancellationError() }
        guard saved.mode == expectedMode else { throw WindowedCommitRefusal.engineChanged }
        if checksLimits {
            guard let limits = saved.limits else { throw WindowedCommitRefusal.settingsUnavailable }
            guard QueuedSourceLimits.admits(stream, scope: scope, options: limits),
                  release.map({ SourceFilterPolicy.shouldKeep($0, options: limits) }) ?? true else {
                throw QueuedSourceLimits.excluded
            }
        }
    }

    @MainActor
    @Observable
    final class WindowedSelection {
        struct Request: Identifiable {
            let id = UUID()
            let row: Row
            let context: WindowedContext
            let completion: CompletionBoundary
        }

        enum Outcome {
            case accepted(StreamInfo, mode: PlayerPlaybackMode, duration: PlayerSourcePositionMismatch.CheckedLocalDuration? = nil)
            case refused(String)
            case superseded
        }

        private(set) var request: Request?
        private(set) var error: String?

        func begin(_ row: Row, context: WindowedContext,
                   completion: CompletionBoundary = .init(wasFinished: false)) {
            guard request == nil, row.route.canSelect else { return }
            error = nil
            request = Request(row: row, context: context, completion: completion)
        }

        func resolve(_ request: Request,
                     confirm: (Request, () -> Bool) async -> Outcome,
                     accept: (Request, StreamInfo, PlayerPlaybackMode, PlayerSourcePositionMismatch.CheckedLocalDuration?) -> String?) async {
            func ownsRequest() -> Bool { !Task.isCancelled && self.request?.id == request.id }
            guard ownsRequest() else { return }
            let outcome = await confirm(request, ownsRequest)
            guard ownsRequest() else { return }
            self.request = nil
            switch outcome {
            case .accepted(let stream, let mode, let duration): error = accept(request, stream, mode, duration)
            case .refused(let message): error = message
            case .superseded: break
            }
        }

        func retire() {
            request = nil
            error = nil
        }

        func cancel(_ id: UUID) {
            guard request?.id == id else { return }
            retire()
        }

        func dismissError(_ message: String) {
            guard request == nil, error == message else { return }
            error = nil
        }
    }

    /// A check owns the right to commit, separately from the lifetime of
    /// its panel. A cancelled provider or file operation may return late.
    @MainActor
    @Observable
    final class PendingCheck {
        private(set) var id: UUID?
        @ObservationIgnored private var work: Task<Void, Never>?

        func start(_ check: @escaping @MainActor (UUID) async -> Void) -> UUID? {
            guard id == nil else { return nil }
            let id = UUID()
            self.id = id
            work = Task { [weak self] in
                guard !Task.isCancelled, self?.id == id else { return }
                await check(id)
                self?.finish(id)
            }
            return id
        }

        func finish(_ id: UUID) {
            guard self.id == id else { return }
            self.id = nil
            work = nil
        }

        #if DEBUG
        func waitForCurrent() async {
            await work?.value
        }
        #endif

        func cancel(_ id: UUID? = nil) {
            guard self.id != nil, id == nil || self.id == id else { return }
            let pending = work
            self.id = nil
            work = nil
            pending?.cancel()
        }
    }

    struct ExpandedContext: Equatable {
        let presentationID: UUID
        let sourceID: String
        let sourceRevision: UUID
        let episodeID: String?
        let scope: PlaybackSessionScope
    }

    @MainActor
    struct ExpandedPanel: Identifiable {
        let id = UUID()
        let context: ExpandedContext
        var error: String?
        let check = PendingCheck()

        func owns(panelID: UUID?, current: ExpandedContext?) -> Bool {
            id == panelID && context == current
        }
    }

    struct FailureContext: Equatable {
        let sourceID: String
        let episodeID: String?
        // The button that authorized discovery must not be interchangeable
        // with one that only authorized reviewing a local list.
        var opensReadyFinder = false
    }

    struct FailurePanel: Equatable, Identifiable {
        let id = UUID()
        let context: FailureContext

        func isCurrent(presented: Self?, failure: FailureContext?) -> Bool {
            presented?.id == id && context == failure
        }
    }

    static func failureContext(state: PlayerPlaybackState, currentID: String, episodeID: String?,
                               queue: [StreamInfo], scope: PlaybackSessionScope, canSearchReady: Bool = false,
                               canBrowseSavedMovies: Bool = false) -> FailureContext? {
        guard state == .failed else { return nil }
        let canReview = (canBrowseSavedMovies && scope == .downloadsOnly && episodeID == nil)
            || queue.contains(where: { $0.id != currentID && scope.admits($0) })
        guard canReview || (canSearchReady && scope.allowsOnlineFeatures) else { return nil }
        return FailureContext(sourceID: currentID, episodeID: episodeID, opensReadyFinder: !canReview)
    }

    static func menuRows(currentID: String, in queue: [StreamInfo],
                         mode: PlayerPlaybackMode?, scope: PlaybackSessionScope,
                         requiresAppleExpanded: Bool = false, refusals: CopyRefusals = .init()) -> [Row] {
        var seen: Set<String> = [currentID]
        return queue.compactMap { stream in
            guard scope.admits(stream), seen.insert(stream.id).inserted else { return nil }
            let route = route(for: stream, mode: mode, scope: scope, requiresAppleExpanded: requiresAppleExpanded)
            let effectiveMode = requiresAppleExpanded ? .apple : mode
            if let effectiveMode, route.canSelect, refusals.contains(stream, in: effectiveMode) {
                return Row(stream: stream, route: .refusedCopy(effectiveMode))
            }
            return Row(stream: stream, route: route)
        }
    }

    @MainActor
    static func expandedDestination(for row: Row, panel: ExpandedPanel?,
                                    panelID: UUID, current: ExpandedContext?, in queue: [StreamInfo]) -> StreamInfo? {
        guard let panel, panel.owns(panelID: panelID, current: current),
              row.route == .avPlayer, row.id != panel.context.sourceID,
              let destination = queue.first(where: { $0.id == row.id }),
              route(for: destination, mode: .apple, scope: panel.context.scope,
                    requiresAppleExpanded: true) == .avPlayer else { return nil }
        return destination
    }

    static func displayName(for stream: StreamInfo) -> String {
        let name = stream.fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "Video source" : String(name.prefix(180))
    }

    static func combinedEpisodeLabel(for stream: StreamInfo) -> String? {
        guard stream.recoveryContext?.mediaType != .movie else { return nil }
        return EpisodeTokenMatcher.combinedEpisodeLabel(inFileName: stream.fileName)
    }

    static func metadata(for stream: StreamInfo, currentEngine: PlayerEngineKind? = nil) -> String {
        let origin: String?
        if stream.streamURL.isFileURL && stream.debridService == "local" {
            origin = "Downloaded"
        } else if stream.isTrustedConfiguredServerURL {
            origin = "YAWF Stream"
        } else {
            origin = DebridServiceType(rawValue: stream.debridService)?.displayName
        }
        let player = currentEngine.map { "Current player: \($0.displayName)" }
        return [player, origin, stream.qualityBadge, stream.sizeString]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    static func route(for stream: StreamInfo, mode: PlayerPlaybackMode?,
                      scope: PlaybackSessionScope = .standard, requiresAppleExpanded: Bool = false) -> Route {
        guard scope.admits(stream) else { return .unavailable }
        guard let mode = requiresAppleExpanded ? .apple : mode else { return .checkingEngine }
        guard PlayerStreamURLPolicy.isLaunchable(stream) else { return .unavailable }
        let selector = PlayerEngineSelector()
        // Apple Expanded View can't present a frame-packed source, whichever
        // engine plays it in the window: say so instead of offering it.
        if requiresAppleExpanded, selector.requiresCustomStereoSurface(for: stream) { return .requiresCustomStereo }
        switch selector.engineOrder(for: stream, playbackMode: mode).first {
        case .avPlayer: return .avPlayer
        case .ksPlayer: return .ksPlayer
        case nil: return .requiresKSPlayer
        }
    }

    /// Prefer the next queued release, then check earlier alternatives once.
    /// A previously refused release must not make a failed player cycle.
    static func nextRecoveryCandidate(after currentID: String, in queue: [StreamInfo],
                                      mode: PlayerPlaybackMode, scope: PlaybackSessionScope,
                                      excluding attemptedIDs: Set<String>,
                                      rejectingCopiesOf rejectedCopyIDs: Set<String> = [],
                                      eligible: (StreamInfo) -> Bool = { _ in true }) -> StreamInfo? {
        guard let index = queue.firstIndex(where: { $0.id == currentID }) else { return nil }
        // A fresh delivery URL can repair an expired link, not an already
        // established file-format/track/index failure. Don't infer file
        // equality from matching titles, codecs or release names.
        let rejectedCopies = rejectedCopyIDs.isEmpty ? [] : queue.filter { rejectedCopyIDs.contains($0.id) }
        func isEligible(_ candidate: StreamInfo) -> Bool {
            candidate.id != currentID && !attemptedIDs.contains(candidate.id)
                && eligible(candidate) && route(for: candidate, mode: mode, scope: scope).canSelect
                && !isKnownRejectedCopy(candidate, in: rejectedCopies)
        }
        return queue[(index + 1)...].first(where: isEligible) ?? queue[..<index].first(where: isEligible)
    }

    private static func isKnownRejectedCopy(_ candidate: StreamInfo, in rejectedCopies: [StreamInfo]) -> Bool {
        rejectedCopies.contains { rejected in
            if matchesCheckedDestination(candidate, current: rejected) { return true }
            if let local = candidate.localCheckpointFingerprint, local == rejected.localCheckpointFingerprint {
                return true
            }
            return representsSameResolvedProviderFile(candidate, rejected)
        }
    }

    @MainActor
    static func selection(id: String, currentID: String,
                          isCurrent: () -> Bool, currentQueue: () -> [StreamInfo],
                          readMode: () async throws -> PlayerPlaybackMode,
                          scope: PlaybackSessionScope = .standard,
                          expectedRoute: Route? = nil,
                          requiresAppleExpanded: Bool = false,
                          requiredSavedMode: PlayerPlaybackMode? = nil,
                          refusals: () -> CopyRefusals = { .init() },
                          verifyManagedAVI: (StreamInfo, NativeMediaFileReader.RepresentationPin) async -> Bool
                              = NativeMediaVODSession.verifiesManagedAVIIndex) async throws -> Selection {
        guard !Task.isCancelled, isCurrent(), id != currentID else { return .obsolete }
        let mode = try await readMode()
        guard !Task.isCancelled, isCurrent() else { return .obsolete }
        guard requiredSavedMode == nil || mode == requiredSavedMode else { return .routeChanged }
        // Re-read the live queue after the settings read: a delivery link or
        // its transport authority can have been replaced in the meantime.
        guard let destination = currentQueue().first(where: { $0.id == id }) else { return .obsolete }
        let route = route(for: destination, mode: mode, scope: scope, requiresAppleExpanded: requiresAppleExpanded)
        guard route.canSelect else { return .unavailable }
        guard expectedRoute == nil || expectedRoute == route else { return .routeChanged }
        if refusals().contains(destination, in: mode) { throw ReadyFinderRefusal.refusedCopy(mode) }
        let result = try await confirm(destination, route: route, mode: mode, scope: scope,
            requiresAppleExpanded: requiresAppleExpanded, isCurrent: isCurrent, currentQueue: currentQueue,
            readMode: readMode, verifyManagedAVI: verifyManagedAVI)
        if case .switchTo(let checked) = result, refusals().contains(checked, in: mode) {
            throw ReadyFinderRefusal.refusedCopy(mode)
        }
        return result
    }

    static func requiresManagedIndexCheck(_ stream: StreamInfo, route: Route) -> Bool {
        route == .avPlayer && NativeMediaVODSession.isUntaggedManagedAVI(stream)
    }

    @MainActor
    static func recoverySelection(after currentID: String, excluding attemptedIDs: (PlayerPlaybackMode) -> Set<String>,
                                  rejectingCopiesOf: (PlayerPlaybackMode) -> Set<String> = { _ in [] },
                                  scope: PlaybackSessionScope,
                                  isCurrent: () -> Bool, currentQueue: () -> [StreamInfo],
                                  readMode: () async throws -> PlayerPlaybackMode,
                                  requiredSavedMode: PlayerPlaybackMode? = nil,
                                  isModeCurrent: () -> Bool = { true },
                                  readSourceLimits: (@MainActor () async throws -> SourceFilterOptions)? = nil,
                                  position: (StreamInfo) -> TimeInterval? = { _ in nil },
                                  loadDuration: (StreamInfo) async -> PlayerSourcePositionMismatch.CheckedLocalDuration? = {
                                      await PlayerSourcePositionMismatch.CheckedLocalDuration.read(for: $0)
                                  }) async throws -> RecoverySelection {
        guard !Task.isCancelled, isCurrent() else { return .init(selection: .obsolete) }
        let mode = try await readMode()
        guard !Task.isCancelled, isCurrent() else { return .init(selection: .obsolete) }
        // A visible Next Source action for a refused engine means another
        // copy in that engine, not a setting-driven switch to another player.
        guard requiredSavedMode == nil || mode == requiredSavedMode else { return .init(selection: .routeChanged) }
        var skipped = attemptedIDs(mode)
        var positionMismatch: PlayerSourcePositionMismatch?
        var limits: SourceFilterOptions?
        var limitsUnavailable = false
        if let readSourceLimits, nextRecoveryCandidate(after: currentID, in: currentQueue(), mode: mode, scope: scope,
            excluding: skipped, rejectingCopiesOf: rejectingCopiesOf(mode),
            eligible: { QueuedSourceLimits.applies(to: $0, scope: scope) }) != nil {
            do {
                limits = try await QueuedSourceLimits.load(ownsChoice: isCurrent, read: readSourceLimits)
            } catch QueuedSourceLimits.unavailable {
                // A failed online-settings read must not strand a local copy.
                limitsUnavailable = true
            }
        }
        func admits(_ stream: StreamInfo) -> Bool {
            if limitsUnavailable { return !QueuedSourceLimits.applies(to: stream, scope: scope) }
            return limits.map { QueuedSourceLimits.admits(stream, scope: scope, options: $0) } ?? true
        }
        var excludedBySourceLimits = false
        // A version can pass admission but still be too short to resume.
        // Keep the original checkpoint while screening this bounded batch.
        for _ in 0..<4 {
            guard !Task.isCancelled, isCurrent() else { return .init(selection: .obsolete) }
            guard isModeCurrent() else { return .init(selection: .routeChanged) }
            let queue = currentQueue()
            let rejected = rejectingCopiesOf(mode)
            guard let candidate = nextRecoveryCandidate(after: currentID, in: queue,
                mode: mode, scope: scope, excluding: skipped, rejectingCopiesOf: rejected, eligible: admits) else {
                excludedBySourceLimits = nextRecoveryCandidate(after: currentID, in: queue, mode: mode, scope: scope,
                    excluding: skipped, rejectingCopiesOf: rejected, eligible: { !admits($0) }) != nil
                break
            }
            let route = route(for: candidate, mode: mode, scope: scope)
            let outcome = try await confirm(candidate, route: route,
                mode: mode, scope: scope, requiresAppleExpanded: false, isCurrent: isCurrent, currentQueue: currentQueue,
                readMode: readMode, verifyManagedAVI: NativeMediaVODSession.verifiesManagedAVIIndex)
            skipped.insert(candidate.id)
            switch outcome {
            case .unavailable:
                continue
            case .obsolete, .routeChanged:
                return .init(selection: outcome)
            case .switchTo(let destination):
                guard isModeCurrent() else { return .init(selection: .routeChanged) }
                guard route == .avPlayer, destination.localCheckpointFingerprint != nil,
                      let start = position(destination), start.isFinite, start > 0
                else { return .init(selection: outcome) }
                let checked = await loadDuration(destination)
                guard !Task.isCancelled, isCurrent() else { return .init(selection: .obsolete) }
                guard isModeCurrent() else { return .init(selection: .routeChanged) }
                let queue = currentQueue()
                guard let live = queue.first(where: { $0.id == destination.id }),
                      matchesCheckedDestination(destination, current: live),
                      queue.contains(where: { $0.id == currentID }),
                      position(destination) == start else { return .init(selection: .obsolete) }
                guard Self.route(for: live, mode: mode, scope: scope) == route else { continue }
                if let mismatch = checked?.mismatch(position: start, destination: live) {
                    positionMismatch = mismatch
                    continue
                }
                return .init(selection: outcome, checkedDuration: checked)
            }
        }
        if excludedBySourceLimits, limitsUnavailable, positionMismatch == nil { throw QueuedSourceLimits.unavailable }
        return .init(selection: .unavailable, positionMismatch: positionMismatch,
                     excludedBySourceLimits: excludedBySourceLimits && !limitsUnavailable)
    }

    @MainActor
    private static func confirm(_ destination: StreamInfo, route: Route, mode: PlayerPlaybackMode,
                                scope: PlaybackSessionScope, requiresAppleExpanded: Bool,
                                isCurrent: () -> Bool, currentQueue: () -> [StreamInfo],
                                readMode: () async throws -> PlayerPlaybackMode,
                                verifyManagedAVI: (StreamInfo, NativeMediaFileReader.RepresentationPin) async -> Bool) async throws -> Selection {
        guard route.canSelect, !Task.isCancelled, isCurrent() else { return .obsolete }
        guard requiresManagedIndexCheck(destination, route: route) else { return .switchTo(destination) }

        let representation = NativeMediaFileReader.RepresentationPin()
        let valid = await verifyManagedAVI(destination, representation)
        guard !Task.isCancelled, isCurrent() else { return .obsolete }
        // The index belongs to this copy, not a later queue entry. A setting
        // saved while the reader was suspended must not switch the engine.
        let confirmedMode = try await readMode()
        guard !Task.isCancelled, isCurrent() else { return .obsolete }
        guard mode == confirmedMode else { return .routeChanged }
        guard let live = currentQueue().first(where: { $0.id == destination.id }),
              matchesCheckedDestination(destination, current: live) else { return .obsolete }
        // A queue row can still be equal while the file at its URL has
        // changed. Keep the current video; recheck the copy on a fresh tap.
        if representation.isBound, !representation.stillDescribes(live.streamURL) { return .obsolete }
        return valid && representation.isBound && Self.route(for: live, mode: mode, scope: scope,
            requiresAppleExpanded: requiresAppleExpanded) == route ? .switchTo(live) : .unavailable
    }
}
