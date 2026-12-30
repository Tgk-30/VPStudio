import Foundation
import CoreGraphics
import AVFoundation

/// A late release from a removed dock must not retire the current control's drag.
struct PlayerDockAdjustmentHold {
    struct Token: Equatable {
        let sourceRevision: UUID
        let controlID: UUID
    }

    private var owner: Token?

    func isActive(sourceRevision: UUID) -> Bool { owner?.sourceRevision == sourceRevision }

    @discardableResult
    mutating func update(isEditing: Bool, token: Token, sourceRevision: UUID) -> Bool {
        guard token.sourceRevision == sourceRevision else { return false }
        if isEditing {
            guard owner != token else { return false }
            owner = token
        } else {
            guard owner == token else { return false }
            owner = nil
        }
        return true
    }
}

enum PlayerAudioTrackAvailability: Equatable {
    case checking, selectable, videoOnly, sourceAudio, notSelectable, unavailable

    static func compatibility(hasCurrentInventory: Bool, trackCount: Int) -> Self {
        guard hasCurrentInventory else { return .checking }
        return trackCount > 0 ? .selectable : .videoOnly
    }

    static func native(selectableCount: Int, groupReadSucceeded: Bool, previous: Self?) -> Self {
        if selectableCount > 0 { return .selectable }
        if previous == .sourceAudio { return .sourceAudio }
        if previous == .videoOnly { return .videoOnly }
        return groupReadSucceeded ? .notSelectable : .unavailable
    }

    static func canInspectLocalTracks(at url: URL) -> Bool {
        // A remote or HLS asset can play audio without exposing a file track.
        url.isFileURL && ["mp4", "m4v", "mov"].contains(url.pathExtension.lowercased())
    }

    var summary: String {
        switch self {
        case .checking: "Checking tracks…"
        case .selectable: "Default"
        case .videoOnly: "No audio track"
        case .sourceAudio: "Source audio"
        case .notSelectable: "No track choices"
        case .unavailable: "Tracks unavailable"
        }
    }

    var emptyMessage: String {
        switch self {
        case .checking: "Checking for audio tracks in this video."
        case .selectable, .notSelectable: "This source doesn’t offer a choice of audio tracks."
        case .videoOnly: "This video has no audio track."
        case .sourceAudio: "Audio plays as provided by the source, without a track choice."
        case .unavailable: "Audio tracks couldn’t be read. Try Refresh Track List."
        }
    }
}

enum PlayerViewStatePolicy {
    enum MainWindowAction: Equatable {
        case none
        case dismissMainAndMarkSuppressed
        case openMainAndMarkRestored
    }

    enum ActiveSessionChangeAction: Equatable {
        case keepOpen
        case closeCurrentSession
        case closeStaleScene
    }

    struct AutoplayPromptFields: Equatable {
        var didRequestAutoplayNext: Bool
        var didCancelAutoPlayNextPrompt: Bool
        var isShowingAutoPlayNextPrompt: Bool
        var isResolvingAutoPlayNextEpisode: Bool
        var countdownRemaining: Int
    }

    struct AutoplayFailureCopy: Equatable {
        let status: String
        let detail: String
    }

    struct StreamTransitionPlan: Equatable {
        var stream: StreamInfo
        var message: String
    }

    enum TrackRefreshRoute: Equatable {
        case avPlayer
        case ksPlayer
        case none
    }

    enum AVPlayerStartupAction: Equatable {
        case playImmediately
        case playAfterMinimizingStalls
    }

    enum DecodedVideoObservation: Equatable {
        case unconfirmed
        case newFrame
        case stalled
    }

    static let postStartProgressTimeoutSeconds: Int64 = 8
    static let postStartProgressMinimumTime: TimeInterval = 0.25
    static let midPlaybackRebufferTimeoutSeconds: Int64 = 18

    /// Overall bound on a startup or mid-playback stream-link recovery.
    /// Debrid resolution can otherwise run into the minutes; past this deadline the
    /// player surfaces a distinct, user-visible timeout instead of an indefinite
    /// generic rebuffering surface.
    static let streamLinkRecoveryDeadlineSeconds: Int64 = 45
    static let streamLinkRecoveryTimeoutMessage = "The stream link didn’t refresh in time."

    // Native container metadata is attacker-controlled for remote streams. These
    // limits are deliberately generous for real-world discs, HLS manifests, and
    // long-form media while keeping every app-owned collection and label bounded.
    static let maximumNativeAudioTrackCount = 128
    static let maximumNativeSubtitleTrackCount = 128
    static let maximumNativeChapterCount = 256
    static let maximumNativeMetadataFieldUTF8Bytes = 512
    static let maximumNativeChapterHydrationDuration: Duration = .seconds(2)

    enum ControlsToggleAction: Equatable {
        case keepVisibleForPresentedModal
        case keepVisibleAndCancelScheduledHide
        case showAndScheduleHide
        case hideAndCancelScheduledHide
    }

    struct ControlModalImmersiveFlags: Equatable {
        var isShowingEnvironmentPicker: Bool
        var isShowingCinemaSettings: Bool
    }

    struct MediaTrackSnapshot: Equatable {
        var trackID: Int
        var name: String
        var description: String
        var languageCode: String?
        var isEnabled: Bool
        var sourceChannelCount: Int? = nil
    }

    struct KSSubtitleOptionFields: Equatable {
        var id: String
        var name: String
        var language: String?
    }

    struct SubtitleLookupRequest: Equatable {
        var apiKey: String
        var languages: [String]
        var query: String
    }

    enum AutoPlayNextPreflight: Equatable {
        case finishUnavailable
        case proceed(PlayerSessionRequest.NextEpisodeCandidate)
    }

    enum AutoSubtitlePreflight: Equatable {
        case skip
        case download(SubtitleLookupRequest)
    }

    enum SubtitleCatalogPreflight: Equatable {
        case missingAPIKey(message: String)
        case emptyQuery(message: String)
        case search(SubtitleLookupRequest)
    }

    enum SubtitleDownloadPreflight: Equatable {
        case skip
        case unsupported(message: String)
        case missingAPIKey(message: String)
        case download(apiKey: String, fileID: Int)
    }

    static func mainWindowSuppressionAction(isSuppressed: Bool) -> MainWindowAction {
        isSuppressed ? .none : .dismissMainAndMarkSuppressed
    }

    static func mainWindowRestoreAction(isSuppressed: Bool) -> MainWindowAction {
        isSuppressed ? .openMainAndMarkRestored : .none
    }

    static func activeSessionChangeAction(
        activeSessionID: UUID?,
        playerSessionID: UUID?
    ) -> ActiveSessionChangeAction {
        if activeSessionID == playerSessionID {
            return .keepOpen
        }

        if activeSessionID == nil {
            return .closeCurrentSession
        }

        return .closeStaleScene
    }

    static func canMutateSharedPlayerState(
        activeSessionID: UUID?,
        playerSessionID: UUID?
    ) -> Bool {
        guard let activeSessionID else { return true }
        return activeSessionID == playerSessionID
    }

    static func autoplayPromptState(
        hasNextEpisode: Bool,
        didRequestAutoplayNext: Bool,
        didCancelAutoPlayNextPrompt: Bool,
        isShowingAutoPlayNextPrompt: Bool,
        isResolvingAutoPlayNextEpisode: Bool,
        countdownRemaining: Int
    ) -> PlayerAutoplayNextPolicy.PromptState {
        PlayerAutoplayNextPolicy.PromptState(
            hasNextEpisode: hasNextEpisode,
            didRequestAutoplayNext: didRequestAutoplayNext,
            didCancelAutoPlayNextPrompt: didCancelAutoPlayNextPrompt,
            isShowingAutoPlayNextPrompt: isShowingAutoPlayNextPrompt,
            isResolvingAutoPlayNextEpisode: isResolvingAutoPlayNextEpisode,
            countdownRemaining: countdownRemaining
        )
    }

    static func autoplayPromptFields(from state: PlayerAutoplayNextPolicy.PromptState) -> AutoplayPromptFields {
        AutoplayPromptFields(
            didRequestAutoplayNext: state.didRequestAutoplayNext,
            didCancelAutoPlayNextPrompt: state.didCancelAutoPlayNextPrompt,
            isShowingAutoPlayNextPrompt: state.isShowingAutoPlayNextPrompt,
            isResolvingAutoPlayNextEpisode: state.isResolvingAutoPlayNextEpisode,
            countdownRemaining: state.countdownRemaining
        )
    }

    static func nextStream(after current: StreamInfo, in queue: [StreamInfo]) -> StreamInfo? {
        PlayerStreamFailoverPlanner.nextStream(after: current, in: queue)
    }

    static func streamTransitionPlan(from current: StreamInfo, to candidate: StreamInfo) -> StreamTransitionPlan? {
        guard candidate.id != current.id else { return nil }
        return StreamTransitionPlan(
            stream: candidate,
            message: "Switching stream to \(candidate.quality.rawValue)..."
        )
    }

    static func trackRefreshRoute(
        activeEngine: PlayerEngineKind?,
        hasAVPlayer: Bool,
        hasKSPlayerCoordinator: Bool
    ) -> TrackRefreshRoute {
        switch activeEngine {
        case .avPlayer where hasAVPlayer:
            return .avPlayer
        case .ksPlayer where hasKSPlayerCoordinator:
            return .ksPlayer
        default:
            return .none
        }
    }

    static func resolvedEngineStrategy(from rawValue: String?) -> PlayerEngineStrategy {
        PlayerEngineStrategy(rawValue: rawValue ?? "") ?? .compatibility
    }

    static func controlsToggleAction(
        isControlModalPresented: Bool,
        isShowingControls: Bool,
        playbackState: PlayerPlaybackState,
        isPlaying: Bool,
        isScrubbing: Bool,
        isShowingSubtitlePicker: Bool,
        isShowingAudioPicker: Bool,
        isControlsLocked: Bool,
        isShowingEnvironmentPicker: Bool,
        isShowingCinemaSettings: Bool,
        isVoiceOverRunning: Bool = false,
        isAdjustingDockControl: Bool = false
    ) -> ControlsToggleAction {
        if isControlModalPresented {
            return .keepVisibleForPresentedModal
        }

        guard isShowingControls else { return .showAndScheduleHide }

        // Manual hide is a choice, not an inactivity timer. A paused picture
        // must remain inspectable without transport covering it; automatic hide
        // still requires actual playback through shouldAutoHideControls.
        let canHideControls = shouldAutoHideControls(
            playbackState: playbackState,
            isPlaying: true,
            isScrubbing: isScrubbing,
            isShowingSubtitlePicker: isShowingSubtitlePicker,
            isShowingAudioPicker: isShowingAudioPicker,
            isControlsLocked: isControlsLocked,
            isShowingEnvironmentPicker: isShowingEnvironmentPicker,
            isShowingCinemaSettings: isShowingCinemaSettings,
            isVoiceOverRunning: isVoiceOverRunning,
            isAdjustingDockControl: isAdjustingDockControl
        )

        return canHideControls ? .hideAndCancelScheduledHide : .keepVisibleAndCancelScheduledHide
    }

    static func shouldShowControlsForModalPresentation(isShowingControls: Bool) -> Bool {
        !isShowingControls
    }

    /// Engine-specific proof that a video frame can safely replace stage artwork.
    /// AVPlayer aspect metadata can arrive while its layer is still black, whereas KSPlayer uses
    /// ratio discovery as its final compatibility signal because it has no equivalent mounted
    /// `readyForDisplay` callback.
    static func hasProvenVideoFrame(
        activeEngine: PlayerEngineKind?,
        isAVPlayerSurfaceReadyForDisplay: Bool,
        hasDecodedVideoFrame: Bool,
        hasDetectedVideoRatio: Bool
    ) -> Bool {
        switch activeEngine {
        case .avPlayer:
            return isAVPlayerSurfaceReadyForDisplay || hasDecodedVideoFrame
        case .ksPlayer:
            return hasDecodedVideoFrame || hasDetectedVideoRatio
        case .none:
            return false
        }
    }

    static func shouldElevatePlayerStageFallback(
        playbackState: PlayerPlaybackState,
        hasPlayedOnce: Bool,
        hasDetectedVideoFrame: Bool = true,
        hasExhaustedVideoFrameDetection: Bool = false,
        hasRenderablePlayerSurface: Bool = true
    ) -> Bool {
        if !hasRenderablePlayerSurface {
            return true
        }

        if playbackState == .failed || !hasPlayedOnce {
            return true
        }

        if hasDetectedVideoFrame {
            return false
        }

        if hasExhaustedVideoFrameDetection && playbackState == .playing {
            return true
        }

        if playbackState == .playing {
            return false
        }

        return true
    }

    static func shouldShowTransportDock(
        playbackState: PlayerPlaybackState,
        hasPlayedOnce: Bool,
        isPlaybackRequested: Bool = true
    ) -> Bool {
        playbackState == .playing
            || hasPlayedOnce
            || (!isPlaybackRequested && playbackState != .failed)
    }

    static func subtitleBottomPadding(
        isShowingControls: Bool,
        showsTransportDock: Bool,
        subtitleFontSize: CGFloat = 24,
        containerSize: CGSize = .zero,
        usesAppleEnvironmentMode: Bool = false,
        videoAspectRatio: CGFloat? = nil,
        videoUsesAspectFit: Bool = false
    ) -> CGFloat {
        let dynamicExtra = PlayerCinematicChromePolicy.subtitleDynamicBottomPaddingExtra(
            fontSize: subtitleFontSize
        )
        let basePadding: CGFloat
        if isShowingControls && showsTransportDock {
            basePadding = PlayerCinematicChromePolicy.resolvedOverlayBottomPaddingAboveTransportDock(
                containerSize: containerSize,
                usesAppleEnvironmentMode: usesAppleEnvironmentMode
            )
        } else {
            basePadding = PlayerCinematicChromePolicy.resolvedSubtitleHiddenControlsBottomPadding(
                containerSize: containerSize
            )
        }
        // Letterboxed aspect-fit video: subtitles stay pinned inside the
        // picture, never in the bottom bar. Zero (no-op) for aspect-fill,
        // unmeasured containers, or an unknown video ratio.
        let letterboxBar = videoUsesAspectFit
            ? PlayerCinematicChromePolicy.letterboxBarHeight(
                containerSize: containerSize,
                videoAspectRatio: videoAspectRatio
            )
            : 0
        let letterboxFloor = letterboxBar > 0
            ? letterboxBar + PlayerCinematicChromePolicy.subtitleLetterboxClearance
            : 0
        return max(basePadding, letterboxFloor) + dynamicExtra
    }

    static func autoPlayNextBottomPadding(
        isShowingControls: Bool,
        showsTransportDock: Bool,
        hasVisibleSubtitles: Bool = false,
        subtitleFontSize: CGFloat = 24,
        containerSize: CGSize = .zero,
        usesAppleEnvironmentMode: Bool = false
    ) -> CGFloat {
        let subtitleExtra = hasVisibleSubtitles
            ? PlayerCinematicChromePolicy.subtitleDynamicBottomPaddingExtra(fontSize: subtitleFontSize)
            : 0

        guard isShowingControls && showsTransportDock else {
            let hiddenBase = PlayerCinematicChromePolicy.resolvedAutoPlayHiddenControlsBottomPadding(
                containerSize: containerSize,
                hasVisibleSubtitles: hasVisibleSubtitles
            )
            return hasVisibleSubtitles ? hiddenBase + subtitleExtra : hiddenBase
        }

        let basePadding = PlayerCinematicChromePolicy.resolvedOverlayBottomPaddingAboveTransportDock(
            containerSize: containerSize,
            usesAppleEnvironmentMode: usesAppleEnvironmentMode
        )
        return hasVisibleSubtitles
            ? basePadding + PlayerCinematicChromePolicy.autoPlaySubtitleSeparation + subtitleExtra
            : basePadding
    }

    static func avPlayerObservedPlaybackState(
        currentState: PlayerPlaybackState,
        isPlaying: Bool,
        isBuffering: Bool,
        hasPlayedOnce: Bool,
        currentTime: TimeInterval,
        startupBaselineTime: TimeInterval = 0,
        bufferedPercent _: Double = 0,
        bufferedSecondsAhead _: TimeInterval = 0
    ) -> PlayerPlaybackState {
        // Late KVO/delegate callbacks from a torn-down engine must not revive a
        // terminal failure. A new preparation explicitly resets the state.
        guard currentState != .failed else { return .failed }
        if !hasPlayedOnce,
           !hasAdvancedPostStartProgress(
               currentTime: currentTime,
               baselineTime: startupBaselineTime
           ) {
            if isPlaying || isBuffering || currentState == .playing {
                return .buffering
            }
            return currentState
        }

        if isBuffering {
            return .buffering
        }

        // Status/bytes cannot clear a buffering state. The periodic progress
        // tick below owns that transition because it has a real delta signal.
        if currentState == .buffering || currentState == .preparing {
            return currentState
        }

        if isPlaying {
            return .playing
        }

        return currentState
    }

    static func avPlayerPlaybackStateAfterProgressTick(
        currentState: PlayerPlaybackState,
        transportCanPresent: Bool,
        didAdvancePlaybackTime: Bool,
        didDecodeNewVideoFrame: Bool = false,
        currentTime: TimeInterval,
        duration: TimeInterval,
        startupBaselineTime: TimeInterval = 0
    ) -> PlayerPlaybackState {
        guard currentState == .preparing || currentState == .buffering else {
            return currentState
        }
        // A queued clock callback can arrive while transport is already
        // waiting, paused, or recovering a previously working decoder.
        guard transportCanPresent,
              PlayerBufferingPolicy.canExitBuffering(
                didAdvancePlaybackTime: didAdvancePlaybackTime,
                didDecodeNewVideoFrame: didDecodeNewVideoFrame
              ) else {
            return currentState
        }
        guard shouldRecordPlaybackProgress(currentTime: currentTime, duration: duration) else {
            return currentState
        }
        guard hasAdvancedPostStartProgress(
            currentTime: currentTime,
            baselineTime: startupBaselineTime
        ) else {
            return currentState
        }
        return .playing
    }

    static func avPlayerObservedIsPlaying(
        isTimeControlPlaying: Bool,
        isWaitingToPlayAtSpecifiedRate: Bool,
        rate: Float
    ) -> Bool {
        // AVPlayer can retain a positive requested rate while its time-control
        // status is waiting. Waiting must win so the rebuffer watchdog remains
        // armed instead of mistaking the stalled request for active playback.
        guard !isWaitingToPlayAtSpecifiedRate else { return false }
        return isTimeControlPlaying || rate > 0
    }

    static func avPlayerObservedPlaybackIntent(
        hasPlayedOnce: Bool,
        isRestoringNativeTransport: Bool,
        isPlaying: Bool,
        isPaused: Bool,
        rate: Float
    ) -> Bool? {
        guard hasPlayedOnce, !isRestoringNativeTransport else { return nil }
        if isPlaying { return true }
        if isPaused, rate == 0 { return false }
        return nil
    }

    static func avPlayerObservedBuffering(
        isWaitingToPlayAtSpecifiedRate: Bool,
        isPlaybackBufferEmpty: Bool,
        isPlaybackLikelyToKeepUp: Bool,
        hasPlayedOnce _: Bool,
        isTimeControlPlaying: Bool = false,
        isPlaybackPaused: Bool = false,
        bufferedPercent _: Double = 0,
        bufferedSecondsAhead _: TimeInterval = 0
    ) -> Bool {
        if isPlaybackPaused { return false }
        if isWaitingToPlayAtSpecifiedRate { return true }
        // HLS can retain an empty-item flag after transport has resumed.
        // AVPlayer's actual playing status outranks that stale queue snapshot.
        if isTimeControlPlaying { return false }
        if isPlaybackBufferEmpty { return true }
        if isPlaybackLikelyToKeepUp { return false }
        return false
    }

    /// A film opened paused reports "ready" until it first plays, again after every skip or change of sound,
    /// where one that has played reports "paused". It waits for nothing then: it stands where the viewer left it.
    static func standsPaused(session: VPPlaybackSession.State, hasPlayedOnce: Bool, playbackRequested: Bool,
                             pausedSeek: PlayerPausedSeekFrameState) -> Bool {
        if case .waiting = pausedSeek { return false }
        return session == .paused && hasPlayedOnce && !playbackRequested
    }

    /// A paused film keeps "playing" as its phase; only then can the pause card show. Read again from its place (a skip, a
    /// change of sound, a decoder the system took back) it went to "buffering", and nothing led out until Play.
    static func phaseStandingPaused(_ phase: PlayerPlaybackState, standsPaused: Bool) -> PlayerPlaybackState {
        standsPaused && phase == .buffering ? .playing : phase
    }

    static func ksPlayerObservedPlaybackState(
        currentState: PlayerPlaybackState,
        observedState: PlayerDecoderState,
        hasPlayedOnce _: Bool,
        bufferedPercent _: Double = 0,
        currentPlaybackTime _: TimeInterval = 0,
        startupBaselineTime _: TimeInterval = 0
    ) -> PlayerPlaybackState {
        guard currentState != .failed else { return .failed }
        switch observedState {
        case .initialized, .preparing:
            return .preparing
        case .readyToPlay, .buffering:
            return .buffering
        case .bufferFinished:
            // Preserve an already-playing state, but never promote buffering
            // merely because KSPlayer finished filling its byte queue.
            return currentState == .playing ? .playing : .buffering
        case .paused, .playedToTheEnd:
            return currentState
        case .error:
            return .failed
        }
    }

    static func ksPlaybackIntent(after state: PlayerDecoderState, currentIntent: Bool) -> Bool {
        switch state {
        // The layer sends .error before didFinish. A transport failure
        // is not a request to pause the replacement stream.
        case .paused, .playedToTheEnd: false
        default: currentIntent
        }
    }

    enum PausedRecoveryResult {
        case superseded, timedOut, picture, play

        var confirmsCheckpoint: Bool { self == .picture }
        var clearsPendingRecovery: Bool { confirmsCheckpoint || self == .play }
    }

    @MainActor
    static func preparePausedRecovery(player: VPPlaybackSession, target: TimeInterval,
                                      maximumPollCount: Int = KSPlayerPausedFrameWaiter.maximumPollCount,
                                      begin: () -> Void, isCurrent: () -> Bool,
                                      playRequested: () -> Bool) async -> PausedRecoveryResult {
        guard !Task.isCancelled, isCurrent() else { return .superseded }
        // PlayerView prepares a fresh session before admitting the surface.
        // Its first paused picture may already be visible by the time we enter.
        begin()
        let refreshed = await KSPlayerPausedFrameWaiter.refresh(
            maximumPollCount: maximumPollCount,
            seekResult: { player.decoderState == .error ? false : true },
            isCurrent: { isCurrent() && !playRequested() },
            hasNewFrame: {
                player.isReadyToPlay && player.state == .paused
                    && abs(player.currentTime - target) <= 0.05 && player.hasDisplayedPicture
            },
            requestFrame: {}
        )
        guard !Task.isCancelled, isCurrent() else { return .superseded }
        if playRequested() { return .play }
        return refreshed ? .picture : .timedOut
    }

    /// A remote-command or interruption resume restarts KSPlayer through its own
    /// `play()` without routing through the app's play path, so the app never
    /// restores playback intent it cleared on the matching external pause. When
    /// the engine has observably (re)started playback while intent is still
    /// cleared, the caller must restore intent so the transport button and the
    /// decoded-frame stall monitor track reality. Never restores while intent is
    /// already set or the stream has failed.
    static func shouldRestorePlaybackIntent(
        currentIntent: Bool,
        observedState: PlayerDecoderState,
        isEnginePlaying: Bool,
        playbackState: PlayerPlaybackState
    ) -> Bool {
        guard !currentIntent, playbackState != .failed else { return false }
        return KSPlayerEngine.readinessObservation(for: observedState).hasStartedPlayback
            || isEnginePlaying
    }

    static func ksPlayerPlaybackStateAfterProgressTick(
        currentState: PlayerPlaybackState,
        observedState: PlayerDecoderState,
        didAdvancePlaybackTime: Bool = false,
        currentTime: TimeInterval,
        duration: TimeInterval,
        startupBaselineTime: TimeInterval = 0
    ) -> PlayerPlaybackState {
        guard currentState == .preparing || currentState == .buffering else {
            return currentState
        }
        guard observedState == .readyToPlay || observedState == .buffering || observedState == .bufferFinished else {
            return currentState
        }
        guard PlayerBufferingPolicy.canExitBuffering(
            didAdvancePlaybackTime: didAdvancePlaybackTime
        ) else {
            return currentState
        }
        guard shouldRecordKSPlaybackProgress(currentTime: currentTime, duration: duration) else {
            return currentState
        }
        guard hasAdvancedPostStartProgress(
            currentTime: currentTime,
            baselineTime: startupBaselineTime
        ) else {
            return currentState
        }
        return .playing
    }

    /// Whether a KSPlayer time-tick reflects genuine decode progress. KSPlayer's
    /// played-to-the-end path emits one final synthetic tick with
    /// `currentTime == duration`, even when a dead/truncated stream ended after a
    /// few seconds, so ticks at (or past) the reported duration are not treated
    /// as real progress.
    static func shouldRecordKSPlaybackProgress(
        currentTime: TimeInterval,
        duration: TimeInterval
    ) -> Bool {
        shouldRecordPlaybackProgress(currentTime: currentTime, duration: duration)
    }

    private static func shouldRecordPlaybackProgress(
        currentTime: TimeInterval,
        duration: TimeInterval
    ) -> Bool {
        guard currentTime.isFinite, currentTime >= 0 else { return false }
        guard duration.isFinite, duration > 0 else { return true }
        return currentTime < duration
    }

    /// Classifies a nil-error KSPlayer finish. FFmpeg reports a dead/truncated
    /// stream ("File ended prematurely") as a plain end-of-file, which KSPlayer
    /// surfaces as `.playedToTheEnd` with no error. Treat the finish as a
    /// failure when genuine playback never got close to the container's
    /// declared runtime.
    static func isPrematureKSPlayerFinish(
        lastObservedPlaybackTime: TimeInterval,
        duration: TimeInterval,
        tolerance: TimeInterval = 30
    ) -> Bool {
        guard duration.isFinite, duration > tolerance else { return false }
        guard lastObservedPlaybackTime.isFinite, lastObservedPlaybackTime >= 0 else { return true }
        return lastObservedPlaybackTime + tolerance < duration
    }

    static func playbackMessageAfterObservedState(
        currentMessage: String?,
        observedPlaybackState: PlayerPlaybackState,
        hasPlayedOnce: Bool
    ) -> String? {
        if observedPlaybackState == .buffering, hasPlayedOnce {
            return nil
        }
        return currentMessage
    }

    static func immersiveControlModalFlags(
        includesImmersiveControls: Bool,
        isShowingEnvironmentPicker: Bool,
        isShowingCinemaSettings: Bool
    ) -> ControlModalImmersiveFlags {
        ControlModalImmersiveFlags(
            isShowingEnvironmentPicker: includesImmersiveControls && isShowingEnvironmentPicker,
            isShowingCinemaSettings: includesImmersiveControls && isShowingCinemaSettings
        )
    }

    static func autoHideDelayNanoseconds(delaySeconds: TimeInterval = PlayerControlVisibilityPolicy.autoHideDelay) -> UInt64 {
        UInt64(delaySeconds * 1_000_000_000)
    }

    static func shouldAutoHideControls(
        playbackState: PlayerPlaybackState,
        isPlaying: Bool,
        isScrubbing: Bool,
        isShowingSubtitlePicker: Bool,
        isShowingAudioPicker: Bool,
        isControlsLocked: Bool,
        isShowingEnvironmentPicker: Bool,
        isShowingCinemaSettings: Bool,
        isShowingPlaybackOptionsPopover: Bool = false,
        isShowingEnvironmentQuickMenu: Bool = false,
        isVoiceOverRunning: Bool = false,
        isAdjustingDockControl: Bool = false
    ) -> Bool {
        guard !isAdjustingDockControl,
              !isShowingPlaybackOptionsPopover,
              !isShowingEnvironmentQuickMenu else {
            return false
        }

        return PlayerControlVisibilityPolicy.shouldAutoHide(
            playbackState: playbackState,
            isPlaying: isPlaying,
            isScrubbing: isScrubbing,
            isShowingSubtitlePicker: isShowingSubtitlePicker,
            isShowingAudioPicker: isShowingAudioPicker,
            isControlsLocked: isControlsLocked,
            isShowingEnvironmentPicker: isShowingEnvironmentPicker,
            isShowingCinemaSettings: isShowingCinemaSettings,
            isVoiceOverRunning: isVoiceOverRunning
        )
    }

    /// Returns a bounded set of source indices and keeps the current native
    /// selection visible even when it falls beyond the retained prefix.
    static func boundedNativeMetadataIndices(
        totalCount: Int,
        maximumCount: Int,
        preserving preferredIndex: Int? = nil
    ) -> [Int] {
        guard totalCount > 0, maximumCount > 0 else { return [] }

        let retainedCount = min(totalCount, maximumCount)
        var indices = Array(0..<retainedCount)
        guard let preferredIndex,
              preferredIndex >= 0,
              preferredIndex < totalCount,
              preferredIndex >= retainedCount else {
            return indices
        }

        indices[indices.count - 1] = preferredIndex
        return indices
    }

    static func boundedNativeMetadataText(_ value: String) -> String {
        guard value.utf8.count > maximumNativeMetadataFieldUTF8Bytes else {
            return value
        }

        var byteCount = 0
        var scalars = String.UnicodeScalarView()
        for scalar in value.unicodeScalars {
            let scalarByteCount = scalar.utf8.count
            guard byteCount + scalarByteCount <= maximumNativeMetadataFieldUTF8Bytes else {
                break
            }
            scalars.append(scalar)
            byteCount += scalarByteCount
        }
        return String(scalars)
    }

    static func boundedNativeMetadataText(_ value: String?) -> String? {
        value.map(boundedNativeMetadataText)
    }

    static func nativeMetadataTextRequiresBounding(_ value: String?) -> Bool {
        (value?.utf8.count ?? 0) > maximumNativeMetadataFieldUTF8Bytes
    }

    @MainActor
    static func mediaTrackSnapshot(from track: any VPPlaybackTrack) -> MediaTrackSnapshot {
        MediaTrackSnapshot(
            trackID: Int(track.trackID),
            name: boundedNativeMetadataText(track.name),
            description: boundedNativeMetadataText(track.description),
            languageCode: boundedNativeMetadataText(track.languageCode),
            isEnabled: track.isEnabled,
            sourceChannelCount: track.mediaType == .audio ? track.sourceChannelCount : nil
        )
    }

    static func ksAudioTrackInfos(from snapshots: [MediaTrackSnapshot]) -> [VPPlayerEngine.TrackInfo] {
        snapshots.map { snapshot in
            VPPlayerEngine.TrackInfo(
                id: snapshot.trackID,
                name: ksTrackDisplayName(name: snapshot.name, description: snapshot.description),
                language: snapshot.languageCode,
                codec: nil,
                sourceChannelCount: snapshot.sourceChannelCount
            )
        }
    }

    static func selectedKSTrackID(from snapshots: [MediaTrackSnapshot]) -> Int? {
        snapshots.first(where: \.isEnabled)?.trackID
    }

    static func ksSubtitleOptionFields(
        from snapshot: MediaTrackSnapshot,
        modelName: String?,
        index: Int
    ) -> KSSubtitleOptionFields {
        let id = String(snapshot.trackID)
        return KSSubtitleOptionFields(
            id: id,
            name: boundedNativeMetadataText(PlayerSubtitlePolicy.mediaTrackDisplayName(
                fallback: boundedNativeMetadataText(modelName),
                name: snapshot.name,
                description: snapshot.description,
                index: index,
                kind: "Subtitle"
            )),
            language: snapshot.languageCode
        )
    }

    static func shouldMarkSubtitlesEnabled(selectedKSSubtitleID: String?) -> Bool {
        selectedKSSubtitleID != nil
    }

    static func scheduledKSTrackRefreshDelaysMilliseconds() -> [Int] {
        [300, 1_200, 2_500]
    }

    static func shouldRunScheduledKSTrackRefresh(
        requestedStreamID: String,
        currentStreamID: String?,
        hasCurrentCoordinator: Bool
    ) -> Bool {
        hasCurrentCoordinator &&
        PlayerViewPolicy.audioTrackRefreshShouldRun(
            requestedStreamID: requestedStreamID,
            currentStreamID: currentStreamID
        )
    }

    static func autoplayNextPreflight(
        isCancelled: Bool,
        nextEpisode: PlayerSessionRequest.NextEpisodeCandidate?
    ) -> AutoPlayNextPreflight {
        guard !isCancelled, let nextEpisode else { return .finishUnavailable }
        return .proceed(nextEpisode)
    }

    static func autoplayNextLoadingMessage(for nextEpisode: PlayerSessionRequest.NextEpisodeCandidate) -> String {
        "Loading \(nextEpisode.title)..."
    }

    static func autoplayNextFailureCopy(
        for nextEpisode: PlayerSessionRequest.NextEpisodeCandidate,
        errorDescription: String
    ) -> AutoplayFailureCopy {
        let detail = userVisibleErrorDescription(errorDescription)
        // Up Next already shows the episode title above the failure detail.
        return AutoplayFailureCopy(status: "Couldn't open \(nextEpisode.title). \(detail)", detail: detail)
    }

    static func autoplayResolutionFinishOutcome(hasQueuedNextEpisode: Bool) -> PlayerAutoplayNextPolicy.ResolutionOutcome {
        hasQueuedNextEpisode ? .unavailable : .succeeded
    }

    static func currentTitle(mediaTitle: String?, streamFileName: String) -> String {
        let trimmedTitle = mediaTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let title = trimmedTitle, !title.isEmpty else {
            return streamFileName
        }
        return title
    }

    static func preparationStartMessage() -> String {
        "Checking this source…"
    }

    static func preparationAttemptMessage(for kind: PlayerEngineKind, adaptingNativeStream: Bool = false) -> String {
        if kind == .avPlayer && adaptingNativeStream {
            return "Preparing this stream for Apple's player…"
        }
        return "Opening in \(kind.displayName)…"
    }

    static func preparationResumeMessage(for seconds: TimeInterval, using kind: PlayerEngineKind) -> String {
        guard seconds.isFinite, seconds > 0 else { return preparationAttemptMessage(for: kind) }
        return "\(kind.displayName) is restoring \(seconds.formattedDuration)…"
    }

    static func preparationSuccessMessage(for kind: PlayerEngineKind, didResume: Bool) -> String {
        let action = didResume ? "Resumed" : "Playing"
        return "\(action) with \(kind.displayName)."
    }

    static func postStartProgressPendingMessage(for kind: PlayerEngineKind) -> String {
        "\(kind.displayName) is ready; waiting for playback to advance."
    }

    static func acceptedStartupPlaybackState(
        currentTime: TimeInterval,
        startupBaselineTime: TimeInterval = 0
    ) -> PlayerPlaybackState {
        hasAdvancedPostStartProgress(
            currentTime: currentTime,
            baselineTime: startupBaselineTime
        ) ? .playing : .buffering
    }

    static func playbackStartRate(_ playbackRate: Float) -> Float {
        guard playbackRate.isFinite else { return 0.1 }
        return max(0.1, playbackRate)
    }

    static func hasReachedPostStartProgress(currentTime: TimeInterval) -> Bool {
        hasAdvancedPostStartProgress(currentTime: currentTime, baselineTime: 0)
    }

    static func hasAdvancedPostStartProgress(
        currentTime: TimeInterval,
        baselineTime: TimeInterval
    ) -> Bool {
        guard currentTime.isFinite, baselineTime.isFinite else { return false }
        let baseline = max(0, baselineTime)
        return currentTime >= baseline + postStartProgressMinimumTime
    }

    static func startupBaselineForUserSeek(target: TimeInterval, hasPlayedOnce: Bool) -> TimeInterval? {
        guard hasPlayedOnce, target.isFinite else { return nil }
        return max(0, target)
    }

    static func shouldFailPostStartNoProgress(
        playbackState: PlayerPlaybackState,
        isPlaybackRequested: Bool,
        currentTime: TimeInterval,
        startupBaselineTime: TimeInterval = 0
    ) -> Bool {
        // AVPlayer reports `isPlaying == false` while it is waiting to play at
        // the requested rate. Using that transient engine flag here disarmed the
        // watchdog for the exact stuck-at-0:00 state it is meant to recover.
        // Track user intent instead: an explicit pause clears the request, while
        // buffering/waiting keeps it armed.
        guard isPlaybackRequested else { return false }
        guard !hasAdvancedPostStartProgress(
            currentTime: currentTime,
            baselineTime: startupBaselineTime
        ) else { return false }
        switch playbackState {
        case .preparing, .buffering:
            return true
        case .playing:
            return true
        case .failed:
            return false
        }
    }

    /// A film nobody asked to play has no stall. Only our own player always knows that wish: Play in Apple's own
    /// controls is not known while that player waits for data, so a wait there counts whatever the wish says.
    static func shouldMonitorMidPlaybackRebuffer(
        playbackState: PlayerPlaybackState,
        isPlaying: Bool,
        isBuffering: Bool,
        hasPlayedOnce: Bool,
        kind: PlayerEngineKind,
        playbackRequested: Bool
    ) -> Bool {
        hasPlayedOnce
            && (kind == .avPlayer || playbackRequested)
            && playbackState == .buffering
            && isBuffering
            && !isPlaying
    }

    static func shouldFailMidPlaybackRebuffer(
        playbackState: PlayerPlaybackState,
        isPlaying: Bool,
        isBuffering: Bool,
        hasPlayedOnce: Bool,
        kind: PlayerEngineKind,
        playbackRequested: Bool
    ) -> Bool {
        shouldMonitorMidPlaybackRebuffer(
            playbackState: playbackState,
            isPlaying: isPlaying,
            isBuffering: isBuffering,
            hasPlayedOnce: hasPlayedOnce,
            kind: kind,
            playbackRequested: playbackRequested
        )
    }

    static func avPlayerStartupAction(
        automaticallyWaitsToMinimizeStalling: Bool
    ) -> AVPlayerStartupAction {
        automaticallyWaitsToMinimizeStalling ? .playAfterMinimizingStalls : .playImmediately
    }

    static func preparationFailureLine(kind: PlayerEngineKind, errorDescription: String) -> String {
        "\(kind.displayName): \(userVisibleErrorDescription(errorDescription))"
    }

    static func preparationFailureReason(failures: [String]) -> String {
        failures.isEmpty ? "No compatible player engine was available." : failures.joined(separator: "\n")
    }

    /// The card describes the failure. Its actual buttons, not an error
    /// string, tell the viewer whether another source is available.
    static func playbackFailureCopy(failures: [String], stream: StreamInfo? = nil) -> (summary: String, detail: String) {
        if stream?.savedSourceWasRemoved == true {
            let message = NativeSourceFailure.sourceRemoved.localizedDescription
            return (message, message)
        }
        let joined = failures.joined(separator: "\n").lowercased()
        // Not known to be the copy, so another one is not the first advice. A film that stops during an opening comes back
        // here with the finished sentence.
        if joined.contains(NativeEnginePlayer.decoderWithheld.lowercased()) || joined.contains(decoderWithheldDetail.lowercased()) {
            return ("The picture didn’t come back.", decoderWithheldDetail)
        }
        if joined.contains("permission") || joined.contains("forbidden")
            || joined.contains("403") || joined.contains("401") {
            return ("This source declined the connection.", "This source declined the connection. Try another stream.")
        }
        if joined.contains("timed out") || joined.contains("timeout") || joined.contains("timed-out") {
            if isTorBoxStream(stream) {
                return ("TorBox connected but didn’t send any video.", torBoxNoDataMessage)
            }
            return ("The source took too long to respond.",
                    "The stream took too long to respond. Check your connection, then retry or pick another source.")
        }
        if joined.contains("404") || joined.contains("not found") || joined.contains("no longer")
            || joined.contains("expired") || joined.contains("gone") {
            return ("This link is no longer available.", "This stream is no longer available. Refresh the link or try another source.")
        }
        if joined.contains("can't open input") || joined.contains("cannot open")
            || joined.contains("avformat") || joined.contains("no compatible") || joined.contains("unsupported") {
            return ("This copy couldn’t be opened.", "This stream couldn't be opened. Try another source.")
        }
        if joined.contains("decode") || joined.contains("codec") {
            return ("This device couldn’t decode the video.", "This stream couldn't be decoded on this device. Try another source.")
        }
        if joined.contains("network") || joined.contains("connection")
            || joined.contains("offline") || joined.contains("internet") {
            return ("Check your internet connection.", "A network problem interrupted playback. Check your connection, then retry.")
        }
        return ("This copy couldn’t be played.", "This stream couldn't be played. Try another source.")
    }

    static func noProgressFailureMessage(for stream: StreamInfo?) -> String {
        isTorBoxStream(stream)
            ? torBoxNoDataMessage
            : "Playback never advanced past 0:00. The source may be stalled; retry or try another stream."
    }

    static func midPlaybackRebufferFailureMessage(for stream: StreamInfo?) -> String {
        isTorBoxStream(stream)
            ? "The TorBox stream stalled while buffering. Retry once, then refresh the source or pick another stream."
            : "Playback stalled while buffering. Retry or try another stream."
    }

    private static let decoderWithheldDetail =
        "The video was interrupted and couldn’t start again. Choose Try Again to continue where you were."

    private static var torBoxNoDataMessage: String {
        "The TorBox link connected but did not send video data. Retry once, then refresh the source or pick another stream."
    }

    private static func isTorBoxStream(_ stream: StreamInfo?) -> Bool {
        TorBoxPlaybackPolicy.isTorBoxStream(stream)
    }

    static func userVisibleErrorDescription(_ errorDescription: String) -> String {
        var sanitized = errorDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sanitized.isEmpty else { return "Playback failed." }

        let replacements: [(pattern: String, replacement: String)] = [
            (#"(https?|ftp|file)://[^\s<>"']+"#, "[redacted URL]"),
            (#"\b(bearer)\s+[A-Za-z0-9._~+/=-]{8,}"#, "$1 [redacted]"),
            (#"\b(access_token|refresh_token|client_secret|token|apikey|api_key|signature|sig|auth)=([^&\s]+)"#, "$1=[redacted]"),
        ]
        for replacement in replacements {
            sanitized = sanitized.replacingOccurrences(
                of: replacement.pattern,
                with: replacement.replacement,
                options: [.regularExpression, .caseInsensitive]
            )
        }
        return sanitized
    }

    static func autoSubtitlePreflight(
        requestedStreamID: String,
        currentStreamID: String?,
        autoSearchEnabled: Bool,
        rawAPIKey: String?,
        configuredLanguageSetting: String?,
        systemPreferredLanguages: [String],
        closedCaptioningEnabled: Bool,
        streamFileName: String,
        savedTrack: PlayerTitlePreferences.Track? = nil
    ) -> AutoSubtitlePreflight {
        guard requestedStreamID == currentStreamID, autoSearchEnabled else { return .skip }
        guard let request = subtitleLookupRequest(
            rawAPIKey: rawAPIKey,
            configuredLanguageSetting: configuredLanguageSetting,
            systemPreferredLanguages: systemPreferredLanguages,
            closedCaptioningEnabled: closedCaptioningEnabled,
            streamFileName: streamFileName,
            savedTrack: savedTrack
        ) else {
            return .skip
        }
        return .download(request)
    }

    static func subtitleCatalogPreflight(
        rawAPIKey: String?,
        configuredLanguageSetting: String?,
        systemPreferredLanguages: [String],
        closedCaptioningEnabled: Bool,
        streamFileName: String
    ) -> SubtitleCatalogPreflight {
        guard let apiKey = PlayerSubtitleServicePolicy.normalizedAPIKey(rawAPIKey) else {
            return .missingAPIKey(message: PlayerSubtitleServicePolicy.missingCatalogAPIKeyMessage)
        }

        let languages = PlayerSubtitlePolicy.automaticCatalogLanguages(
            savedTrack: nil,
            configuredLanguageSetting: configuredLanguageSetting,
            systemPreferredLanguages: systemPreferredLanguages,
            closedCaptioningEnabled: closedCaptioningEnabled
        )
        let query = PlayerSubtitlePolicy.subtitleSearchQuery(from: streamFileName)
        guard !query.isEmpty else {
            return .emptyQuery(message: PlayerSubtitleServicePolicy.emptyCatalogQueryMessage)
        }

        return .search(SubtitleLookupRequest(apiKey: apiKey, languages: languages, query: query))
    }

    static func subtitleDownloadPreflight(
        requestedStreamID: String,
        currentStreamID: String?,
        subtitle: Subtitle,
        rawAPIKey: String?
    ) -> SubtitleDownloadPreflight {
        guard requestedStreamID == currentStreamID else { return .skip }
        guard let fileID = subtitle.fileId else { return .skip }
        guard subtitle.isSupportedSubtitle else {
            return .unsupported(message: PlayerSubtitleServicePolicy.unsupportedSubtitleMessage)
        }
        guard let apiKey = PlayerSubtitleServicePolicy.normalizedAPIKey(rawAPIKey) else {
            return .missingAPIKey(message: PlayerSubtitleServicePolicy.missingDownloadAPIKeyMessage)
        }
        return .download(apiKey: apiKey, fileID: fileID)
    }

    private static func ksTrackDisplayName(name: String, description: String) -> String {
        name.isEmpty ? description : name
    }

    private static func subtitleLookupRequest(
        rawAPIKey: String?,
        configuredLanguageSetting: String?,
        systemPreferredLanguages: [String],
        closedCaptioningEnabled: Bool,
        streamFileName: String,
        savedTrack: PlayerTitlePreferences.Track?
    ) -> SubtitleLookupRequest? {
        guard let apiKey = PlayerSubtitleServicePolicy.normalizedAPIKey(rawAPIKey) else { return nil }
        let languages = PlayerSubtitlePolicy.automaticCatalogLanguages(
            savedTrack: savedTrack,
            configuredLanguageSetting: configuredLanguageSetting,
            systemPreferredLanguages: systemPreferredLanguages,
            closedCaptioningEnabled: closedCaptioningEnabled
        )
        let query = PlayerSubtitlePolicy.subtitleSearchQuery(from: streamFileName)
        guard !query.isEmpty, !languages.isEmpty else { return nil }
        return SubtitleLookupRequest(apiKey: apiKey, languages: languages, query: query)
    }
}

/// Decision logic for the deferred environment auto-open (extracted so it is
/// testable without the private, visionOS-only ImmersiveSpace call).
enum PlayerEnvironmentAutoOpenPolicy {
    /// A queued environment auto-open fires only after a playback engine reports
    /// startup success, and only while an intent is still queued. The caller
    /// consumes the intent immediately, so the auto-open runs at most once per
    /// session even across engine failover or recovery restarts.
    static func shouldRunDeferredAutoOpen(
        isQueued: Bool,
        didReachStartupSuccess: Bool
    ) -> Bool {
        isQueued && didReachStartupSuccess
    }

    enum Destination: Equatable {
        case cinema
        case asset(EnvironmentAsset)
    }

    @MainActor
    static func destinationForAutoOpen(
        readDefaults: () async throws -> EnvironmentPlaybackDefaults,
        canContinue: () -> Bool,
        selectedAsset: () -> EnvironmentAsset?,
        suggestedAsset: () async -> EnvironmentAsset?,
        selectSuggestedAsset: (EnvironmentAsset) async -> Bool
    ) async -> Destination? {
        func isCurrent() -> Bool { !Task.isCancelled && canContinue() }
        guard isCurrent() else { return nil }
        do {
            // Read one committed choice, not flags from different saves.
            let defaults = try await readDefaults()
            guard isCurrent(), defaults.start != .movieWindow else { return nil }
            if defaults.start == .cinema { return .cinema }
            guard !defaults.roomWasCleared else { return nil }
            if defaults.start == .smartRoom, selectedAsset() == nil {
                let match = await suggestedAsset()
                guard isCurrent() else { return nil }
                if let match, selectedAsset() == nil {
                    guard await selectSuggestedAsset(match) else { return nil }
                    guard isCurrent() else { return nil }
                }
            }
            return isCurrent() ? selectedAsset().map(Destination.asset) : nil
        } catch {
            // A missing key returns its real default. An unreadable/cancelled
            // preference is not permission to open a space over the movie.
            return nil
        }
    }

    @MainActor
    static func finishAutomaticOpenBeforeExplicitRequest(_ task: Task<Void, Never>?) async {
        // An OS space-open request can finish despite task cancellation. Join
        // it before deciding which app space to dismiss. Cancellation belongs
        // to the caller: cancelling a native expansion resets its controller.
        await task?.value
    }

    static func shouldCancelAutomaticTask(hasIssuedPresentation: Bool, isClosing: Bool) -> Bool {
        !hasIssuedPresentation || isClosing
    }
}

struct PlayerEnvironmentAutoOpenIntent {
    enum Presentation: Equatable { case nativeTheater, appSpace }

    private(set) var requestID: UUID? = UUID()
    private(set) var isQueued = false
    private(set) var didReachStartupSuccess = false
    private var cinemaRevision: UInt64?
    private var presentation: Presentation?
    var hasIssuedPresentation: Bool { presentation != nil }
    var isOpeningAppSpace: Bool { presentation == .appSpace }
    private var didQueue = false
    private var didAskForAppSpace = false
    /// A film that stops takes its automatic room back while the system has not been asked for it: a room
    /// can wait for the living room's light first, and by then it counts as issued.
    var canBeWithdrawn: Bool { presentation == nil || presentation == .appSpace && !didAskForAppSpace }

    mutating func queue() {
        guard !didQueue else { return }
        didQueue = true
        isQueued = requestID != nil
    }

    mutating func startupSucceeded() {
        didReachStartupSuccess = true
    }

    // The preference read races the normal startup path. A late read must
    // never interrupt an already playing title or authorize another choice.
    mutating func noteCinemaChoice(_ revision: UInt64) {
        guard requestID != nil, !didReachStartupSuccess else { return }
        cinemaRevision = revision
    }

    func canPrepareCinema(revision: UInt64) -> Bool {
        isQueued && !didReachStartupSuccess && cinemaRevision == revision
    }

    mutating func consumePreparedCinema(revision: UInt64) -> UUID? {
        guard canPrepareCinema(revision: revision) else { return nil }
        isQueued = false
        return requestID
    }

    mutating func consumeReadyRequestID() -> UUID? {
        guard PlayerEnvironmentAutoOpenPolicy.shouldRunDeferredAutoOpen(
            isQueued: isQueued, didReachStartupSuccess: didReachStartupSuccess
        ) else { return nil }
        isQueued = false
        return requestID
    }

    func isCurrent(_ id: UUID) -> Bool { requestID == id }

    mutating func beginPresentation(for id: UUID, kind: Presentation) -> Bool {
        guard isCurrent(id) else { return false }
        presentation = kind
        didAskForAppSpace = false
        return true
    }

    mutating func willAskForAppSpace() { didAskForAppSpace = true }

    mutating func settled() {
        presentation = nil
    }

    mutating func supersede() {
        requestID = nil
        isQueued = false
    }
}

enum PlayerStreamLinkRecoveryOutcome: Equatable, Sendable {
    case refreshed(StreamInfo)
    case notEligible
    case failed
    case timedOut
    case cancelled
}
