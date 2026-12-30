import Foundation

enum PlayerPlaybackSettingsRead {
    static let budget: Duration = .seconds(3)

    @MainActor
    static func value<Value: Sendable>(timeout: Duration = budget,
                                       read: @escaping @MainActor () async throws -> Value) async throws -> Value {
        try await value(until: ContinuousClock.now + max(.zero, timeout), read: read)
    }

    @MainActor
    static func value<Value: Sendable>(until deadline: ContinuousClock.Instant,
                                       read: @escaping @MainActor () async throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
        let (events, reply) = AsyncStream<Result<Value, Error>>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let reader = Task { @MainActor in
            defer { reply.finish() }
            guard !Task.isCancelled, ContinuousClock.now < deadline else { return }
            let result: Result<Value, Error>
            do { result = .success(try await read()) }
            catch { result = .failure(error) }
            guard !Task.isCancelled, ContinuousClock.now < deadline else { return }
            reply.yield(result)
        }
        let timer = Task {
            do { try await ContinuousClock().sleep(until: deadline) }
            catch { return }
            reply.finish()
        }
        // Cancel the waiting reader but don't join it. A database operation
        // already queued behind a write can finish later without owning Play.
        defer { reply.finish(); reader.cancel(); timer.cancel() }
        var iterator = events.makeAsyncIterator()
        let result = await iterator.next()
        try Task.checkCancellation()
        guard let result else { throw URLError(.timedOut) }
        return try result.get()
    }
}

enum EmbeddedPlaybackAdmission: Equatable {
    case allowed
    case unsupported(PlayerPlaybackMode)
    case sourceChanged
    case settingsUnavailable
    case superseded
    case offline

    var message: String? {
        switch self {
        case .offline:
            NetworkModePolicy.blockedMessage
        case .unsupported(.apple):
            "This file can’t open in Apple's player. Find another source for Apple expanded view, or choose VPStudio Player in Playback Settings to play this file without Apple expanded view."
        case .unsupported(let mode):
            "This file can’t open in \(mode.title). Choose another source."
        case .sourceChanged:
            "This download changed while it was being checked. Nothing was opened. Check the download and try again."
        case .settingsUnavailable:
            "Playback settings couldn’t be read. Try again. No player was opened."
        case .allowed, .superseded:
            nil
        }
    }

    /// The placeholder is never a destination. A bound transport checks its
    /// actual host against the current mode on each request.
    static func allowsOpen(_ stream: StreamInfo, mode: NetworkMode) -> Bool {
        if stream.sourceInput != nil { return PlayerStreamURLPolicy.isLaunchable(stream) }
        return NetworkModePolicy.allowsPlayback(of: stream.streamURL, mode: mode)
    }

    /// A route check, not a decoder probe. Untagged managed AVI uses its
    /// authored index as local evidence, without opening a codec or a link.
    @MainActor
    static func confirm(
        stream: StreamInfo, ownsLaunch: () -> Bool, requiredMode: PlayerPlaybackMode? = nil,
        readTimeout: Duration = PlayerPlaybackSettingsRead.budget,
        fallback: PlayerWindowFallback = .saved(),
        readMode: @escaping @MainActor () async throws -> PlayerPlaybackMode
    ) async -> Self {
        guard !Task.isCancelled, ownsLaunch() else { return .superseded }
        // Offline mode plays local files and media on your own network only.
        guard allowsOpen(stream, mode: NetworkModeState.shared.mode) else { return .offline }
        do {
            var mode = try await PlayerPlaybackSettingsRead.value(timeout: readTimeout, read: readMode)
            guard !Task.isCancelled, ownsLaunch(), requiredMode == nil || mode == requiredMode else { return .superseded }
            if mode == .apple, NativeMediaVODSession.isUntaggedManagedAVI(stream) {
                let representation = NativeMediaFileReader.RepresentationPin()
                let validIndex = await NativeMediaVODSession.verifiesManagedAVIIndex(stream, representationPin: representation)
                guard !Task.isCancelled, ownsLaunch() else { return .superseded }
                // The settings sheet may have changed the confirmed engine
                // while the local reader was working.
                mode = try await PlayerPlaybackSettingsRead.value(timeout: readTimeout, read: readMode)
                guard !Task.isCancelled, ownsLaunch(), requiredMode == nil || mode == requiredMode else { return .superseded }
                // Neither a successful index nor a refusal applies to a
                // replacement that appeared during the final settings read.
                if representation.isBound, !representation.stillDescribes(stream.streamURL) { return .sourceChanged }
                if mode == .apple, !validIndex || !representation.isBound {
                    // A damaged index can still play in KSPlayer.
                    return PlayerEngineSelector().fallsBackToWindow(stream, playbackMode: mode, fallback: fallback) ? .allowed : .unsupported(mode)
                }
            }
            return PlayerEngineSelector().canOpenInWindow(stream, playbackMode: mode, fallback: fallback) ? .allowed : .unsupported(mode)
        } catch {
            guard !Task.isCancelled, ownsLaunch() else { return .superseded }
            return .settingsUnavailable
        }
    }
}

/// For replacing a live Direct session only. Cold source selection and remote
/// links must not pay for or open a second copy of this read.
enum PlayerNativeBridgeRestartAdmission: Equatable {
    case allowed, unsupported, sourceUnavailable, settingsUnavailable, superseded

    private enum Index: Sendable {
        case avi, matroska

        init?(_ stream: StreamInfo) {
            guard stream.localCheckpointFingerprint != nil else { return nil }
            if AVIContainerName.matches(fileName: stream.fileName) {
                self = .avi
                return
            }
            switch (stream.fileName as NSString).pathExtension.lowercased() {
            case "mkv", "webm": self = .matroska
            default: return nil
            }
        }
    }

    static func needsLocalIndexCheck(_ stream: StreamInfo) -> Bool {
        Index(stream) != nil
    }

    @MainActor
    static func confirm(stream: StreamInfo, allowsIndexedPGS: Bool = false, ownsRestart: () -> Bool,
                        readMode: () async throws -> PlayerPlaybackMode) async -> Self {
        func isCurrent() -> Bool { !Task.isCancelled && ownsRestart() }
        guard let index = Index(stream), isCurrent() else { return .superseded }
        do {
            let initialMode = try await readMode()
            guard isCurrent(), initialMode == .apple else { return .superseded }
            let representation = NativeMediaFileReader.RepresentationPin()
            let checked = await verify(index, stream: stream, allowsIndexedPGS: allowsIndexedPGS,
                                       representation: representation)
            guard isCurrent() else { return .superseded }
            let latestMode = try await readMode()
            guard isCurrent(), latestMode == .apple else { return .superseded }
            // The last Settings read can outlive the checked download. Path
            // equality cannot authorize a replacement or carry over a refusal.
            guard checked != .sourceUnavailable,
                  (try? NativeMediaFileReader(url: stream.streamURL, representationPin: representation)) != nil
            else { return .sourceUnavailable }
            guard checked == .allowed else { return checked }
            return PlayerEngineSelector().supportsNativeBridge(for: stream) ? .allowed : .unsupported
        } catch {
            return isCurrent() ? .settingsUnavailable : .superseded
        }
    }

    private static func verify(_ index: Index, stream: StreamInfo, allowsIndexedPGS: Bool,
                               representation: NativeMediaFileReader.RepresentationPin) async -> Self {
        let worker = Task.detached(priority: .userInitiated) {
            do {
                try Task.checkCancellation()
                let reader = try NativeMediaFileReader(url: stream.streamURL, representationPin: representation)
                try await withTaskCancellationHandler {
                    try Task.checkCancellation()
                    switch index {
                    case .avi:
                        _ = try NativeAVICueCatalog.read(from: reader) { try Task.checkCancellation() }
                    case .matroska:
                        let catalog = try NativeMatroskaCueCatalog.read(from: reader, allowsIndexedPGS: allowsIndexedPGS)
                        // Match the native video window's admission. An authored
                        // PGS index alone can omit clears or hide unsupported blocks.
                        if catalog.tracks.contains(where: \.isPGS) {
                            _ = try catalog.verifiedPGSTimeline(from: reader)
                        }
                    }
                    try Task.checkCancellation()
                } onCancel: {
                    reader.cancel()
                }
                return Self.allowed
            } catch is NativeAVICueCatalog.Failure {
                return .unsupported
            } catch is NativeMatroskaCueCatalog.Failure {
                return .unsupported
            } catch {
                // A missing or changing file is not a codec refusal. Allow
                // another explicit attempt if the download becomes readable.
                return .sourceUnavailable
            }
        }
        return await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
    }
}

struct PlayerNativeRestartRefusal: Sendable, Equatable {
    let streamID: String
    let sourceRevision: UUID
    private let allowsIndexedPGS: Bool?

    init(streamID: String, sourceRevision: UUID, allowsIndexedPGS: Bool? = nil) {
        self.streamID = streamID
        self.sourceRevision = sourceRevision
        self.allowsIndexedPGS = allowsIndexedPGS
    }

    func matches(streamID: String, sourceRevision: UUID, allowsIndexedPGS: Bool = false) -> Bool {
        self.streamID == streamID && self.sourceRevision == sourceRevision
            && (self.allowsIndexedPGS == nil || self.allowsIndexedPGS == allowsIndexedPGS)
    }
}

enum PlayerDirectStartupAdmission: Equatable {
    case startDirect, openAVPlayer, settingsUnavailable, obsolete

    @MainActor
    static func confirm(ownsPreparation: () -> Bool, preferenceRevision: () -> UInt64,
                        timeout: Duration = PlayerPlaybackSettingsRead.budget,
                        readMode: @escaping @MainActor () async throws -> PlayerPlaybackMode) async -> Self {
        do {
            let mode = try await PlayerPlaybackEngineRoute.resolvePlaybackMode(
                retained: nil, preferenceRevision: preferenceRevision,
                ownsRequest: ownsPreparation, timeout: timeout, read: readMode)
            guard !Task.isCancelled, ownsPreparation() else { return .obsolete }
            return mode == .ksPlayerDirect ? .startDirect : .openAVPlayer
        } catch {
            return !Task.isCancelled && ownsPreparation() ? .settingsUnavailable : .obsolete
        }
    }
}

/// AVPlayer is always tried first. When it can't open a file, playing it in
/// KSPlayer is better than refusing to play it, so this is on until someone
/// turns it off. An explicit Off is always respected.
enum PlayerWindowFallback: String, Sendable {
    case disabled, allowKSPlayer
    static let storageKey = "playback.allowWindowFallback.v1"

    static func saved(in defaults: UserDefaults = .standard) -> Self {
        guard let value = defaults.object(forKey: storageKey) as? String else { return .allowKSPlayer }
        return Self(rawValue: value) ?? .allowKSPlayer
    }

    func mayRecover(nativeAlternative: Bool, playbackRequested: Bool) -> Bool {
        self == .allowKSPlayer && playbackRequested && !nativeAlternative
    }
}

struct PlayerPlaybackEngineRoute: Sendable, Equatable {
    let streamID: String
    let playbackMode: PlayerPlaybackMode?
    private let orderedEngines: [PlayerEngineKind]
    private var rejectedNativeFile = false

    init(streamID: String, playbackMode: PlayerPlaybackMode?, orderedEngines: [PlayerEngineKind]) {
        self.streamID = streamID
        self.playbackMode = playbackMode
        self.orderedEngines = orderedEngines
    }

    func engineOrder(for streamID: String) -> [PlayerEngineKind] {
        self.streamID == streamID ? orderedEngines : []
    }

    func retainedMode(for streamID: String, recoveryStreamID: String?) -> PlayerPlaybackMode? {
        guard self.streamID == streamID, recoveryStreamID == streamID else { return nil }
        return playbackMode
    }

    static func recoveryMode(for streamID: String, recoveryStreamID: String?,
                             explicit: PlayerPlaybackMode?, route: Self?) -> PlayerPlaybackMode? {
        guard recoveryStreamID == streamID else { return nil }
        // A refreshed delivery URL can change StreamInfo.id without changing
        // the movie. Only its preparation-scoped recovery context may carry
        // the old mode across that identity change.
        return explicit ?? route?.retainedMode(for: streamID, recoveryStreamID: recoveryStreamID)
    }

    @MainActor
    static func resolvePlaybackMode(retained: PlayerPlaybackMode?,
                                    preferenceRevision: () -> UInt64 = { 0 },
                                    ownsRequest: () -> Bool = { true },
                                    timeout: Duration = PlayerPlaybackSettingsRead.budget,
                                    read: @escaping @MainActor () async throws -> PlayerPlaybackMode) async throws -> PlayerPlaybackMode {
        try Task.checkCancellation()
        guard ownsRequest() else { throw CancellationError() }
        // Saving Direct is for the next video. Saving AVPlayer withdraws
        // consent to Direct, even for a recovery of the current video.
        if retained == .apple { return .apple }
        let deadline = ContinuousClock.now + max(.zero, timeout)
        while true {
            let revision = preferenceRevision()
            let result: Result<PlayerPlaybackMode, Error>
            do { result = .success(try await PlayerPlaybackSettingsRead.value(until: deadline, read: read)) }
            catch { result = .failure(error) }
            try Task.checkCancellation()
            guard ownsRequest() else { throw CancellationError() }
            if revision == preferenceRevision() { return try result.get() }
            guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
        }
    }

    func needsSavedNativeMode(_ saved: PlayerPlaybackMode, for streamID: String) -> Bool {
        // A compatibility recovery already tried this saved preference.
        // A foreground notification must not tear down its working decoder.
        saved == .apple && !isCompatibilityRecovery(for: streamID) && engineOrder(for: streamID).contains(.ksPlayer)
    }

    func isCompatibilityRecovery(for streamID: String) -> Bool {
        playbackMode == .apple && engineOrder(for: streamID) == [.ksPlayer]
    }

    /// The last entry is conditional: compatibilityRecovery must still admit
    /// it after the reader drains. A mounted failure already spent the native
    /// attempt; never reopen it or carry the failure into a different route.
    func openingAttempts(allowingCompatibility: Bool, mountedRefusal: NativeItemFormatIssue?,
                         fallback: PlayerWindowFallback = .disabled) -> [PlayerEngineKind] {
        guard fallback == .allowKSPlayer, allowingCompatibility, playbackMode == .apple, orderedEngines == [.avPlayer] else {
            return mountedRefusal == nil ? orderedEngines : []
        }
        return mountedRefusal == nil ? [.avPlayer, .ksPlayer] : [.ksPlayer]
    }

    /// This is a one-way opening retry, not a new player preference. The
    /// result cannot authorize another retry or restart a movie in progress.
    func compatibilityRecovery(after failures: [Error], for stream: StreamInfo, current: StreamInfo,
                               scope: PlaybackSessionScope, requiresNative: Bool, hasStarted: Bool,
                               requestsPlayback: Bool) -> Self? {
        guard playbackMode == .apple, engineOrder(for: stream.id) == [.avPlayer],
              requestsPlayback, !hasStarted, PlayerSourceChoicePolicy.matchesCheckedDestination(stream, current: current),
              let issue = NativePlaybackStartupIssue(soleFailureIn: failures),
              PlayerEngineSelector().canTryCompatibility(issue,
                  stream: stream, scope: scope, requiresNative: requiresNative) else { return nil }
        var recovered = Self(streamID: stream.id, playbackMode: .apple, orderedEngines: [.ksPlayer])
        recovered.rejectedNativeFile = issue.prefersAlternateSource
        return recovered
    }

    func expansionRefusals(for current: StreamInfo) -> PlayerSourceChoicePolicy.CopyRefusals {
        guard rejectedNativeFile, isCompatibilityRecovery(for: current.id) else { return .init() }
        return .init(files: [.apple: [current]])
    }

    func canResumeOpenedDirectVideo(streamID: String, sourceRevision: UUID, action: PlayerPlayPauseControlAction,
                                    refusal: PlayerNativeRestartRefusal?, hasPlayableMountedDecoder: Bool,
                                    allowsIndexedPGS: Bool = false) -> Bool {
        // Resume the previously authorized decoder, never prepare another
        // Direct source or replay an ended item against the saved preference.
        action == .play && hasPlayableMountedDecoder && playbackMode == .ksPlayerDirect
            && engineOrder(for: streamID) == [.ksPlayer]
            && refusal?.matches(streamID: streamID, sourceRevision: sourceRevision, allowsIndexedPGS: allowsIndexedPGS) == true
    }

    static func decodedVideoFailureMessage(for engine: PlayerEngineKind) -> String {
        "Video stopped advancing in \(engine.displayName). Retry this source or choose another one."
    }
}
