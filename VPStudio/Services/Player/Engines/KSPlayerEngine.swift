import Foundation
import AVFoundation

@MainActor
enum KSPlayerPausedFrameWaiter {
    // A paused open or seek can still be waiting on a slow (but valid) media read.
    // Abandoning it early leaves the old picture up indefinitely.
    static let recoveryTimeoutSeconds: Int64 = 35
    static let maximumPollCount = Int(recoveryTimeoutSeconds) * 20

    static func refresh(maximumPollCount: Int = maximumPollCount, seekResult: () -> Bool? = { true }, isCurrent: () -> Bool, hasNewFrame: () -> Bool,
                        requestFrame: () -> Void,
                        sleep: () async throws -> Void = { try await Task.sleep(for: .milliseconds(50)) }) async -> Bool {
        for _ in 0..<max(0, maximumPollCount) {
            guard !Task.isCancelled, isCurrent() else { return false }
            if seekResult() == false { return false }
            if seekResult() == true {
                if hasNewFrame() { return true }
                requestFrame()
                guard !Task.isCancelled, isCurrent() else { return false }
                if hasNewFrame() { return true }
            }
            do { try await sleep() } catch { return false }
        }
        return !Task.isCancelled && isCurrent() && seekResult() == true && hasNewFrame()
    }
}

enum KSPlayerPausedFrameAccuracyPolicy {
    static func pendingClockTarget(recoveryTarget: TimeInterval?, startupBaselineTime: TimeInterval,
                                   hasRenderedFrame: @autoclosure () -> Bool) -> TimeInterval? {
        var target = startupBaselineTime.isFinite && startupBaselineTime > 0 ? startupBaselineTime : nil
        if let recoveryTarget, recoveryTarget.isFinite, recoveryTarget >= 0 { target = recoveryTarget }
        // The last question, and only when the answer matters: it goes to the renderer.
        guard let target, !hasRenderedFrame() else { return nil }
        return target
    }

    static func matches(target: TimeInterval, frameTime: TimeInterval, frameDuration: TimeInterval) -> Bool {
        guard target.isFinite, target >= 0, frameTime.isFinite,
              frameDuration.isFinite, frameDuration > 0 else { return false }
        // Accept the frame spanning the target (including mux rounding), or at
        // most one adjacent movie frame. A later GOP is not a completed seek.
        return frameTime - target <= min(frameDuration, 0.05) + 0.005
            && target - frameTime <= frameDuration + 0.005
    }
}

/// The viewer's subtitle choice when a VPStudio Player session opens: a saved
/// track, the preferred languages, or Off.
struct KSInitialSubtitleSelection {
    var track: PlayerTitlePreferences.Track?
    var preferredLanguages: [String] = []
    var prefersSDH = false
    var isOff = false

    /// Show the container's default (or forced) track only when nothing was
    /// chosen; a saved track or Off is restored by the player window.
    var allowsContainerDefault: Bool { !isOff && track == nil }
}

enum KSSubtitleTrackPolicy {
    /// The role the container declares for an embedded subtitle track.
    @MainActor
    static func declaredRole(for track: any VPPlaybackTrack) -> PlayerTitlePreferences.Track.Role? {
        (track as? NativeSubtitleTrack)?.isForced == true ? .forced : nil
    }
}

/// The window engine (engine kind `.ksPlayer`): VPStudio Player, a
/// `VPPlaybackSession` over VPStudio's own native engine (LGPL FFmpeg demux,
/// system video decode). The kind keeps its historical name because saved
/// routes, settings and diagnostics use it; user-facing copy says
/// "VPStudio Player".
struct KSPlayerEngine: PlayerEngine {
    let kind: PlayerEngineKind = .ksPlayer
    private let resolveStream: @Sendable (StreamInfo) async throws -> StreamInfo

    init(resolveStream: @escaping @Sendable (StreamInfo) async throws -> StreamInfo = PlaybackStreamURLResolver.resolve) {
        self.resolveStream = resolveStream
    }

    struct ReadinessObservation: Equatable, Sendable {
        let playbackState: PlayerPlaybackState
        let message: String
        let hasStartedPlayback: Bool
        let terminalFailureMessage: String?
    }

    enum StalledStartupRecoveryAction: Equatable, Sendable {
        case none
        case replay
        case rebuild
        case failover
    }

    func canHandle(stream: StreamInfo) -> Bool {
        PlayerStreamURLPolicy.isLaunchable(stream)
    }

    @MainActor
    func prepare(stream: StreamInfo) async throws -> PreparedPlaybackSession {
        try await prepare(stream: stream, initialSubtitle: .init())
    }

    /// Resolves the link and creates the session. Nothing opens until the
    /// caller finishes the request (`configureInitialPosition`) and prepares it.
    @MainActor
    func prepare(stream: StreamInfo, audioPreference: PlayerTitlePreferences.Track? = nil,
                 preferredAudioLanguages: [String] = [], initialSubtitle: KSInitialSubtitleSelection) async throws -> PreparedPlaybackSession {
        // Direct play only — no transcode/remux. VPStudio Player reads the
        // original debrid stream bytes through VPStudio's own range reader and
        // never rewrites or re-encodes the media. See DirectPlayPolicy.
        guard PlayerStreamURLPolicy.isLaunchable(stream) else {
            throw PlayerEngineError.redactedInvalidStreamURL(stream.streamURL)
        }
        let stream = stream.sourceInput != nil ? stream : try await resolveStream(stream)
        guard PlayerStreamURLPolicy.isLaunchable(stream) else {
            throw PlayerEngineError.redactedInvalidStreamURL(stream.streamURL)
        }
        var request = VPPlaybackSession.Request(stream: stream)
        let maximumTracks = PlayerViewStatePolicy.maximumNativeAudioTrackCount
        request.selectAudio = { tracks in
            let candidates = tracks.prefix(maximumTracks).map {
                PlayerTitlePreferences.Track(name: VPPlaybackSession.AudioTrack.label(for: $0),
                    language: $0.language, sourceChannelCount: Int($0.channels))
            }
            let index = audioPreference?.matchingIndex(in: candidates)
                ?? (audioPreference == nil ? PlayerTitlePreferences.Track.preferredAudioIndex(
                    in: candidates, languages: preferredAudioLanguages) : nil)
            if let index { return tracks[index].index }
            guard candidates.contains(where: { $0.role == .commentary }),
                  let main = candidates.firstIndex(where: { $0.role == .main }) else { return nil }
            return tracks[main].index
        }
        request.startsWithSubtitlesOff = initialSubtitle.isOff
        request.selectsDefaultSubtitle = initialSubtitle.allowsContainerDefault && Self.selectsDefaultSubtitle(for: stream)
        return PreparedPlaybackSession(
            engineKind: kind,
            streamURL: stream.streamURL,
            avPlayer: nil,
            playbackSession: VPPlaybackSession(),
            playbackRequest: request
        )
    }

    // MARK: - Opening position

    static func authoredChapters(_ chapters: [VPPlaybackSession.Chapter]) -> [VPPlayerEngine.ChapterInfo] {
        chapters.enumerated().map { index, chapter in
            .init(id: index, title: chapter.title ?? "", startTime: chapter.start, endTime: chapter.end)
        }.sorted { $0.startTime < $1.startTime }
    }

    /// Where the session starts and the authored-episode rules for one
    /// episode of a combined file.
    static func configureInitialPosition(request: inout VPPlaybackSession.Request, resumeTarget: TimeInterval?,
                                         episodeBookmark: PlayerEpisodeBookmarkCheck? = nil,
                                         episodeStart: PlayerAuthoredEpisodeStart? = nil,
                                         episodeCoordinate: EpisodePlaybackCoordinate? = nil,
                                         fileName: String = "") {
        request.start = resumeTarget.flatMap { $0.isFinite ? max(0, $0) : nil } ?? 0
        var rules = VPPlaybackSession.AuthoredRules()
        rules.refusesStartAtEnd = true
        if resumeTarget == nil, let episodeStart {
            rules.start = { chapters, duration in
                episodeStart.position(chapters: authoredChapters(chapters), duration: duration)
            }
        }
        if let episodeBookmark {
            rules.validate = { position, chapters, duration in
                guard position == episodeBookmark.position,
                      let mismatch = episodeBookmark.mismatch(chapters: authoredChapters(chapters), duration: duration),
                      let start = mismatch.authoredEpisodeStart else { return nil }
                return .outsideEpisode(requested: position, duration: duration, episodeStart: start)
            }
        }
        if let episodeCoordinate, EpisodeTokenMatcher.combinedEpisodePlacement(in: fileName,
            for: .init(season: episodeCoordinate.season, episode: episodeCoordinate.episode))?.following != nil {
            rules.section = { chapters, duration in
                PlayerNativeEpisodeBoundary.verifiedInterval(coordinate: episodeCoordinate, fileName: fileName,
                    chapters: authoredChapters(chapters), duration: duration)
            }
        }
        request.rules = rules
    }

    /// Returns a stream-aware readiness timeout for `waitUntilReady`.
    ///
    /// Demanding streams need more time for codec probing, hardware-decoder
    /// negotiation, and initial network buffering:
    /// - 4K / HDR / lossless audio / AV1 → 24 s
    /// - Container formats that require FFmpeg demuxing (MKV, TS, AVI…) → 18 s
    /// - Standard HTTP streams → 12 s (unchanged default)
    static func timeout(for stream: StreamInfo) -> TimeInterval {
        if isHighDemandStream(stream) { return 24 }
        // Debrid delivery URLs are commonly extensionless. The original release
        // filename remains the authoritative container hint in that case.
        let ext = (stream.fileName as NSString).pathExtension.lowercased()
        if ["mkv", "ts", "m2ts", "avi", "wmv", "flv", "webm"].contains(ext) { return 18 }
        return 12
    }

    /// Demanding streams open without the container's default subtitle; the
    /// viewer's saved choice still applies once the file is open.
    static func selectsDefaultSubtitle(for stream: StreamInfo) -> Bool { !isHighDemandStream(stream) }

    // MARK: - Readiness Poll

    /// Not a slow source and not a broken copy; the failure screen has its own words for it.
    private static let decoderWithheld = PlayerEngineError.initializationFailed(.ksPlayer, NativeEnginePlayer.decoderWithheld)

    @MainActor
    static func initialPositionMismatch(in session: VPPlaybackSession?) -> PlayerSourcePositionMismatch? {
        switch session?.startRefusal {
        case .atOrBeyondEnd(let requested, let duration):
            PlayerSourcePositionMismatch(requested: requested, duration: duration)
        case .outsideEpisode(let requested, let duration, let episodeStart):
            PlayerSourcePositionMismatch(requested: requested, duration: duration, authoredEpisodeStart: episodeStart)
        case nil:
            nil
        }
    }

    @MainActor
    static func waitUntilReady(
        session: VPPlaybackSession,
        timeout: TimeInterval = 12,
        pollInterval: Duration = .milliseconds(150),
        startupBaselineTime: TimeInterval = 0,
        hasStartedSignal: @Sendable () -> Bool = { false },
        fallbackMark startMark: Int? = nil,
        onState: ((PlayerPlaybackState, String?) -> Void)? = nil,
        failureMessage: @escaping () -> String?
    ) async throws {
        guard timeout > 0 else {
            throw PlayerEngineError.initializationFailed(.ksPlayer, "Invalid readiness timeout.")
        }

        let startedAt = Date()
        let deadline = startedAt.addingTimeInterval(timeout)
        // The open can fail before this wait begins (the session starts
        // reading as soon as it is prepared), so callers pass the count taken
        // before they prepared it. Without it, a refused connection reads as
        // a decode error and never earns a renewed link.
        let fallbackMark = startMark ?? NativeEngineFallback.recordedCount
        var stalledStartupRecoveryAttempts = 0
        var decodedFrameProgressCount = 0
        var decodedFrameMonitor: DecodedFrameMonitor?
        defer { decodedFrameMonitor?.detach() }

        while Date() < deadline {
            try Task.checkCancellation()
            if let mismatch = initialPositionMismatch(in: session) { throw mismatch }
            let now = Date()
            // The onStateChanged callback latches a callback-delivered startup
            // state; the polled state can miss a fast transition.
            // A film that started and failed since is not ready.
            let state = session.decoderState
            if hasStartedSignal(), state != .error {
                onState?(.playing, "VPStudio Player is rendering.")
                return
            }
            switch state {
            case .error:
                // The onFinish callback may not have run yet when the state
                // reads failed, so failureMessage() can be nil. Give it a
                // brief window to populate the error.
                if failureMessage() == nil {
                    try await Task.sleep(for: .milliseconds(100))
                }
                // The connection failed (refused, dropped, timed out): report
                // delivery, so the link can be renewed, not "decode error".
                if session.request?.stream.sourceInput != nil {
                    let detail = failureMessage() ?? "This file couldn’t be opened. Try another copy."
                    throw PlayerEngineError.initializationFailed(.ksPlayer, IndexerLogSanitizer.redactedMessage(detail))
                }
                if NativeEngineFallback.deliveryFailed(since: fallbackMark) {
                    throw NativeStreamDeliveryIssue.interrupted
                }
                let detail = failureMessage()
                let message: String
                if let detail, !detail.isEmpty {
                    message = "VPStudio Player decode error: \(IndexerLogSanitizer.redactedMessage(detail))"
                } else {
                    message = "VPStudio Player failed to initialize (no error detail from decoder)"
                }
                throw PlayerEngineError.initializationFailed(.ksPlayer, message)

            default:
                let observation = readinessObservation(for: state)
                if let terminalFailureMessage = observation.terminalFailureMessage {
                    throw PlayerEngineError.initializationFailed(.ksPlayer, terminalFailureMessage)
                }
                onState?(observation.playbackState, observation.message)
                if decodedFrameMonitor == nil {
                    decodedFrameMonitor = makeDecodedFrameMonitor(session: session)
                }
                if decodedFrameMonitor?.pollForNewDecodedFrame() == true {
                    decodedFrameProgressCount += 1
                }
                // A sticky first picture is not proof that playback is alive.
                // Require two progressing pictures before accepting startup.
                let hasDecodedVideoFrame = decodedFrameProgressCount >= 2
                if hasDecodedVideoFrame,
                   state == .readyToPlay || state == .buffering || state == .bufferFinished || state == .paused {
                    onState?(.playing, "VPStudio Player decoded its first video frame.")
                    return
                }
                let stalledAction = stalledStartupRecoveryAction(
                    state: state,
                    hasDecodedVideoFrame: hasDecodedVideoFrame,
                    elapsed: now.timeIntervalSince(startedAt),
                    attempts: stalledStartupRecoveryAttempts
                )
                if stalledAction != .none {
                    stalledStartupRecoveryAttempts += 1
                    if stalledAction == .failover {
                        if session.isWaitingForDecoder { throw decoderWithheld }
                        // Nothing read ahead of the picture: the server isn't
                        // sending the file (a slow or failing CDN node), so
                        // report delivery, which can earn a renewed link,
                        // rather than a decoder that never got the data.
                        if startupWasStarved(session) {
                            throw NativeStreamDeliveryIssue.interrupted
                        }
                        throw PlayerEngineError.initializationFailed(
                            .ksPlayer,
                            "VPStudio Player did not produce progressing video frames after decoder recovery."
                        )
                    }
                    applyVideoStallRecovery(stalledAction == .rebuild ? .rebuild : .replay, session: session)
                    if stalledAction == .rebuild {
                        resetDecodedFrameObservationAfterRebuild(
                            monitor: &decodedFrameMonitor,
                            progressCount: &decodedFrameProgressCount
                        )
                    }
                    let message = stalledAction == .rebuild
                        ? "VPStudio Player has not decoded video; rebuilding the decoder."
                        : "VPStudio Player has not decoded video; replaying startup."
                    onState?(.buffering, message)
                }
                if state == .bufferFinished {
                    // Playing with data in hand is not readiness by itself:
                    // the picture has to progress.
                    onState?(.buffering, "VPStudio Player buffered data; waiting for a decoded video frame.")
                }
            }

            try await Task.sleep(for: pollInterval)
        }

        // An opening ends sooner than the player's own tries.
        throw session.isWaitingForDecoder ? decoderWithheld : PlayerEngineError.startupTimeout(.ksPlayer)
    }

    // MARK: - Decoded-picture evidence

    /// True once the session shows a decoded picture. Playback time and
    /// buffered data are deliberately ignored: sound can advance while the
    /// picture stays black.
    @MainActor
    static func bufferingSatisfiesReadiness(session: VPPlaybackSession) -> Bool {
        session.hasDisplayedPicture
    }

    /// Reports a new picture on screen with the clock moving since the last
    /// poll. An undecodable stream never shows a picture, so the watchdogs
    /// still hand over to recovery.
    @MainActor
    final class DecodedFrameMonitor {
        private weak var session: VPPlaybackSession?

        init(session: VPPlaybackSession) {
            self.session = session
        }

        func pollForNewDecodedFrame() -> Bool { session?.pollNewDisplayedFrame() ?? false }

        /// The film's time of a new picture, or nil. See `VPPlaybackSession.lookForNewPicture`.
        func newPicture(mayRest: Bool) -> TimeInterval? { session?.lookForNewPicture(mayRest: mayRest) }

        func monitors(_ candidate: VPPlaybackSession) -> Bool { session === candidate }

        func reattachIfNeeded() {}

        func detach() { session = nil }
    }

    @MainActor
    static func makeDecodedFrameMonitor(session: VPPlaybackSession) -> DecodedFrameMonitor? {
        DecodedFrameMonitor(session: session)
    }

    /// A rebuild opens new decoders; start counting progress afresh.
    @MainActor
    static func resetDecodedFrameObservationAfterRebuild(
        monitor: inout DecodedFrameMonitor?,
        progressCount: inout Int
    ) {
        monitor?.detach()
        monitor = nil
        progressCount = 0
    }

    /// Seconds VPStudio Player must hold ahead of the picture before a start
    /// without frames counts as the decoder's failure rather than the server's.
    static let starvedStartupReadAhead: TimeInterval = 1

    /// True when VPStudio Player is reading a network file and has almost
    /// no video read ahead of the picture: its demuxer is waiting on the
    /// server. Measured on the video edge (audio can trail it), never for a
    /// local file or a file already read to its end.
    @MainActor
    static func startupWasStarved(_ session: VPPlaybackSession?) -> Bool {
        guard let ahead = session?.networkVideoReadAhead else { return false }
        return ahead < starvedStartupReadAhead
    }

    static func stalledStartupRecoveryAction(
        state: PlayerDecoderState,
        hasDecodedVideoFrame: Bool,
        elapsed: TimeInterval,
        attempts: Int
    ) -> StalledStartupRecoveryAction {
        switch state {
        case .readyToPlay, .buffering, .bufferFinished:
            break
        default:
            return .none
        }

        switch PlayerVideoStallPolicy.action(
            phase: .startup,
            playbackRequested: true,
            userPaused: false,
            didDecodeNewVideoFrame: hasDecodedVideoFrame,
            elapsedWithoutVideoFrame: elapsed,
            recoveryAttempts: attempts
        ) {
        case .replay:
            return .replay
        case .rebuild:
            return .rebuild
        case .failover:
            return .failover
        case .none, .markBuffering:
            return .none
        }
    }

    /// Applies the local replay/rebuild stages shared by startup and continuous
    /// decoded-frame stall recovery. `.markBuffering`, `.failover`, and `.none`
    /// remain caller-owned state/routing decisions.
    @MainActor
    static func applyVideoStallRecovery(_ action: PlayerStallRecoveryAction, session: VPPlaybackSession) {
        switch action {
        case .replay:
            session.rate = PlayerViewStatePolicy.playbackStartRate(session.rate)
            session.play()
        case .rebuild:
            // A fresh reader and decoders at the same position, same session
            // (the window surface, rate and volume stay).
            session.rebuild()
        case .none, .markBuffering, .failover:
            break
        }
    }

    static func readinessObservation(for state: PlayerDecoderState) -> ReadinessObservation {
        switch state {
        case .initialized, .preparing:
            return ReadinessObservation(
                playbackState: .preparing,
                message: "Initializing VPStudio Player.",
                hasStartedPlayback: false,
                terminalFailureMessage: nil
            )

        case .readyToPlay:
            return ReadinessObservation(
                playbackState: .buffering,
                message: "VPStudio Player is ready; starting playback.",
                hasStartedPlayback: false,
                terminalFailureMessage: nil
            )

        case .buffering:
            // Buffering begins the moment play is requested, before any
            // picture or clock, so it must NOT satisfy startup readiness. A
            // stream stuck here past the budget fails with startupTimeout so
            // the UI can offer the next stream instead of waiting forever.
            return ReadinessObservation(
                playbackState: .buffering,
                message: "VPStudio Player is buffering the stream start.",
                hasStartedPlayback: false,
                terminalFailureMessage: nil
            )

        case .bufferFinished:
            return ReadinessObservation(
                playbackState: .buffering,
                message: "VPStudio Player buffered data; waiting for a decoded video frame.",
                hasStartedPlayback: false,
                terminalFailureMessage: nil
            )

        case .paused:
            // Paused after having played: the decoder is open and showing a
            // picture. Treat that as started so the caller proceeds to play.
            return ReadinessObservation(
                playbackState: .playing,
                message: "VPStudio Player is ready; starting playback.",
                hasStartedPlayback: true,
                terminalFailureMessage: nil
            )

        case .playedToTheEnd:
            return ReadinessObservation(
                playbackState: .failed,
                message: "VPStudio Player reached the end before playback started.",
                hasStartedPlayback: false,
                terminalFailureMessage: "VPStudio Player reached the end before playback started."
            )

        case .error:
            return ReadinessObservation(
                playbackState: .failed,
                message: "VPStudio Player failed to initialize.",
                hasStartedPlayback: false,
                terminalFailureMessage: "VPStudio Player failed to initialize."
            )
        }
    }

    /// Returns `true` for streams where codec initialisation and buffering are
    /// meaningfully slower than standard 1080p H.264 content.
    private static func isHighDemandStream(_ stream: StreamInfo) -> Bool {
        if stream.hasUltraHDHint { return true }
        if stream.codec == .av1 { return true }
        if stream.hdr == .dolbyVision || stream.hdr == .hdr10Plus { return true }
        if stream.audio == .atmos || stream.audio == .trueHD || stream.audio == .dtsHDMA { return true }
        let lower = stream.fileName.lowercased()
        return lower.contains("remux") || lower.contains("bdremux")
    }
}
