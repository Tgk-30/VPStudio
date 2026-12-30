import Foundation
import AVFoundation
import Testing
@testable import VPStudio

@Suite("Player View State Policy")
struct PlayerViewStatePolicyTests {
    @Test
    func nativeProbeClockRequiresRepeatedRecentProgressInsteadOfReportedPlaying() {
        var clock = NativeVideoProbeClockEvidence()
        func record(_ time: TimeInterval, at uptime: TimeInterval, playing: Bool = true, rate: Float = 1) -> Bool {
            clock.observe(transportIsPlaying: playing, mediaTime: time, uptime: uptime, rate: rate)
        }
        #expect(!record(10, at: 1))
        #expect(!record(10.25, at: 1.25))
        #expect(record(10.5, at: 1.5))
        #expect(record(10.5, at: 1.75))
        // Still reports Playing, but hasn't advanced and can't corroborate a
        // missing pixel output any longer.
        #expect(!record(10.5, at: 2.3))
        #expect(!record(10.75, at: 2.55))
        #expect(record(11, at: 2.8))
    }

    @Test
    func nativeProbeClockDoesNotTreatSeekOrWaitingAsPresentationProgress() {
        var clock = NativeVideoProbeClockEvidence()
        func record(_ time: TimeInterval, at uptime: TimeInterval, playing: Bool = true, rate: Float = 1) -> Bool {
            clock.observe(transportIsPlaying: playing, mediaTime: time, uptime: uptime, rate: rate)
        }
        #expect(!record(0, at: 1, rate: 0.25))
        #expect(!record(0.0625, at: 1.25, rate: 0.25))
        #expect(record(0.125, at: 1.5, rate: 0.25))
        #expect(!record(40, at: 1.75))
        #expect(!record(10, at: 2))
        #expect(!record(10.25, at: 2.25))
        #expect(!record(10.5, at: 2.5, playing: false))
        #expect(!record(10.5, at: 2.75))
        #expect(!record(11.5, at: 6))
        #expect(!record(.nan, at: 6.1))
    }

    @Test @MainActor
    func nativeProbeIsScopedToTheCurrentPlaybackItem() throws {
        let item = AVPlayerItem(asset: AVMutableComposition())
        let player = AVPlayer(playerItem: item)
        let probe = try #require(AVPlayerEngine.makeDecodedFrameMonitor(for: player))
        let output = try #require(item.outputs.first)
        #expect(probe.monitorsCurrentItem(of: player))
        #expect(!probe.observeNativeTransportProgress(player: player, acceptsWindowState: true))
        #expect(item.outputs.first === output)

        let replacement = AVPlayerItem(asset: AVMutableComposition())
        player.replaceCurrentItem(with: replacement)
        #expect(!probe.monitorsCurrentItem(of: player))
        probe.detach()
        #expect(item.outputs.isEmpty)
        #expect(player.currentItem === replacement)
        #expect(replacement.outputs.isEmpty)
    }

    @Test
    func watchdogEngineFailoverIsAvailableOnlyOnceAndOnlyWithAnAlternate() {
        #expect(PlayerWatchdogEngineFailoverPolicy.maximumAttemptsPerStall == 1)
        #expect(PlayerWatchdogEngineFailoverPolicy.shouldAttemptAlternateEngine(
            priorAttempts: 0,
            failedEngine: .avPlayer,
            engineOrder: [.avPlayer, .ksPlayer]
        ))
        #expect(!PlayerWatchdogEngineFailoverPolicy.shouldAttemptAlternateEngine(
            priorAttempts: 1,
            failedEngine: .avPlayer,
            engineOrder: [.avPlayer, .ksPlayer]
        ))
        #expect(!PlayerWatchdogEngineFailoverPolicy.shouldAttemptAlternateEngine(
            priorAttempts: 0,
            failedEngine: .ksPlayer,
            engineOrder: [.ksPlayer]
        ))
    }

    @Test
    func autoplayPromptStateRoundTripsTransientFieldsWithoutPersistingDerivedNextEpisodeFlag() {
        let state = PlayerViewStatePolicy.autoplayPromptState(
            hasNextEpisode: true,
            didRequestAutoplayNext: true,
            didCancelAutoPlayNextPrompt: false,
            isShowingAutoPlayNextPrompt: true,
            isResolvingAutoPlayNextEpisode: true,
            countdownRemaining: 3
        )

        #expect(state.hasNextEpisode)
        #expect(state.didRequestAutoplayNext)
        #expect(!state.didCancelAutoPlayNextPrompt)
        #expect(state.isShowingAutoPlayNextPrompt)
        #expect(state.isResolvingAutoPlayNextEpisode)
        #expect(state.countdownRemaining == 3)

        let fields = PlayerViewStatePolicy.autoplayPromptFields(from: state)
        #expect(fields.didRequestAutoplayNext)
        #expect(!fields.didCancelAutoPlayNextPrompt)
        #expect(fields.isShowingAutoPlayNextPrompt)
        #expect(fields.isResolvingAutoPlayNextEpisode)
        #expect(fields.countdownRemaining == 3)
    }

    @Test
    func streamTransitionPlanRejectsCurrentStreamAndBuildsPremiumSwitchMessageForNewStream() {
        let current = Self.stream(fileName: "Movie.1080p.mkv", quality: .hd1080p)
        let next = Self.stream(fileName: "Movie.2160p.mkv", quality: .uhd4k)

        #expect(PlayerViewStatePolicy.streamTransitionPlan(from: current, to: current) == nil)

        let plan = PlayerViewStatePolicy.streamTransitionPlan(from: current, to: next)
        #expect(plan?.stream == next)
        #expect(plan?.message == "Switching stream to 4K...")
    }

    @Test
    func nextStreamDelegatesToFailoverPlannerOrdering() {
        let first = Self.stream(fileName: "Movie.720p.mkv", quality: .hd720p)
        let second = Self.stream(fileName: "Movie.1080p.mkv", quality: .hd1080p)
        let third = Self.stream(fileName: "Movie.2160p.mkv", quality: .uhd4k)

        #expect(PlayerViewStatePolicy.nextStream(after: first, in: [first, second, third]) == second)
        #expect(PlayerViewStatePolicy.nextStream(after: third, in: [first, second, third]) == nil)
    }

    @Test
    func trackRefreshRouteRequiresTheMatchingEngineAndBackingPlayerObject() {
        #expect(
            PlayerViewStatePolicy.trackRefreshRoute(
                activeEngine: .avPlayer,
                hasAVPlayer: true,
                hasKSPlayerCoordinator: true
            ) == .avPlayer
        )
        #expect(
            PlayerViewStatePolicy.trackRefreshRoute(
                activeEngine: .ksPlayer,
                hasAVPlayer: true,
                hasKSPlayerCoordinator: true
            ) == .ksPlayer
        )
        #expect(
            PlayerViewStatePolicy.trackRefreshRoute(
                activeEngine: .avPlayer,
                hasAVPlayer: false,
                hasKSPlayerCoordinator: true
            ) == .none
        )
        #expect(
            PlayerViewStatePolicy.trackRefreshRoute(
                activeEngine: .ksPlayer,
                hasAVPlayer: true,
                hasKSPlayerCoordinator: false
            ) == .none
        )
        #expect(
            PlayerViewStatePolicy.trackRefreshRoute(
                activeEngine: nil,
                hasAVPlayer: true,
                hasKSPlayerCoordinator: true
            ) == .none
        )
    }

    @Test
    func resolvedEngineStrategyFallsBackToCompatibilityForMissingOrUnknownSettings() {
        #expect(PlayerViewStatePolicy.resolvedEngineStrategy(from: PlayerEngineStrategy.adaptive.rawValue) == .adaptive)
        #expect(PlayerViewStatePolicy.resolvedEngineStrategy(from: PlayerEngineStrategy.performance.rawValue) == .performance)
        #expect(PlayerViewStatePolicy.resolvedEngineStrategy(from: nil) == .compatibility)
        #expect(PlayerViewStatePolicy.resolvedEngineStrategy(from: "future-mode") == .compatibility)
    }

    @Test
    func controlsToggleActionKeepsMenusResponsiveWithoutStutteringAutoHideState() {
        #expect(
            PlayerViewStatePolicy.controlsToggleAction(
                isControlModalPresented: true,
                isShowingControls: false,
                playbackState: .playing,
                isPlaying: true,
                isScrubbing: false,
                isShowingSubtitlePicker: false,
                isShowingAudioPicker: false,
                isControlsLocked: false,
                isShowingEnvironmentPicker: false,
                isShowingCinemaSettings: false
            ) == .keepVisibleForPresentedModal
        )
        #expect(
            PlayerViewStatePolicy.controlsToggleAction(
                isControlModalPresented: false,
                isShowingControls: false,
                playbackState: .playing,
                isPlaying: false,
                isScrubbing: false,
                isShowingSubtitlePicker: false,
                isShowingAudioPicker: false,
                isControlsLocked: false,
                isShowingEnvironmentPicker: false,
                isShowingCinemaSettings: false
            ) == .showAndScheduleHide
        )
        #expect(
            PlayerViewStatePolicy.controlsToggleAction(
                isControlModalPresented: false,
                isShowingControls: true,
                playbackState: .playing,
                isPlaying: true,
                isScrubbing: false,
                isShowingSubtitlePicker: false,
                isShowingAudioPicker: false,
                isControlsLocked: false,
                isShowingEnvironmentPicker: false,
                isShowingCinemaSettings: false
            ) == .hideAndCancelScheduledHide
        )
    }

    @Test
    func manualToggleHidesPausedPictureButProtectsFailuresAndLocks() {
        #expect(
            PlayerViewStatePolicy.controlsToggleAction(
                isControlModalPresented: false,
                isShowingControls: true,
                playbackState: .playing,
                isPlaying: false,
                isScrubbing: false,
                isShowingSubtitlePicker: false,
                isShowingAudioPicker: false,
                isControlsLocked: false,
                isShowingEnvironmentPicker: false,
                isShowingCinemaSettings: false
            ) == .hideAndCancelScheduledHide
        )
        #expect(
            PlayerViewStatePolicy.controlsToggleAction(
                isControlModalPresented: false,
                isShowingControls: true,
                playbackState: .buffering,
                isPlaying: true,
                isScrubbing: false,
                isShowingSubtitlePicker: false,
                isShowingAudioPicker: false,
                isControlsLocked: false,
                isShowingEnvironmentPicker: false,
                isShowingCinemaSettings: false
            ) == .keepVisibleAndCancelScheduledHide
        )
        #expect(
            PlayerViewStatePolicy.controlsToggleAction(
                isControlModalPresented: false,
                isShowingControls: true,
                playbackState: .failed,
                isPlaying: false,
                isScrubbing: false,
                isShowingSubtitlePicker: false,
                isShowingAudioPicker: false,
                isControlsLocked: false,
                isShowingEnvironmentPicker: false,
                isShowingCinemaSettings: false
            ) == .keepVisibleAndCancelScheduledHide
        )
        #expect(
            PlayerViewStatePolicy.controlsToggleAction(
                isControlModalPresented: false,
                isShowingControls: true,
                playbackState: .playing,
                isPlaying: true,
                isScrubbing: false,
                isShowingSubtitlePicker: false,
                isShowingAudioPicker: false,
                isControlsLocked: true,
                isShowingEnvironmentPicker: false,
                isShowingCinemaSettings: false
            ) == .keepVisibleAndCancelScheduledHide
        )
    }

    @Test(arguments: [false, true], [false, true])
    func manualToggleCannotStrandVoiceOver(visible: Bool, playing: Bool) {
        let action = PlayerViewStatePolicy.controlsToggleAction(
            isControlModalPresented: false, isShowingControls: visible, playbackState: .playing,
            isPlaying: playing, isScrubbing: false, isShowingSubtitlePicker: false, isShowingAudioPicker: false,
            isControlsLocked: false, isShowingEnvironmentPicker: false, isShowingCinemaSettings: false,
            isVoiceOverRunning: true
        )
        #expect(action == (visible ? .keepVisibleAndCancelScheduledHide : .showAndScheduleHide))
    }

    @Test
    func modalPresentationOnlyRaisesHiddenBoundPopoverChrome() {
        #expect(PlayerViewStatePolicy.shouldShowControlsForModalPresentation(isShowingControls: false))
        #expect(!PlayerViewStatePolicy.shouldShowControlsForModalPresentation(isShowingControls: true))
    }

    @Test
    func elevatedPlayerStageFallbackStaysAboveOpaqueSurfacesUntilPlaybackHasRendered() {
        #expect(
            PlayerViewStatePolicy.shouldElevatePlayerStageFallback(
                playbackState: .preparing,
                hasPlayedOnce: false
            )
        )
        #expect(
            PlayerViewStatePolicy.shouldElevatePlayerStageFallback(
                playbackState: .buffering,
                hasPlayedOnce: false
            )
        )
        #expect(
            PlayerViewStatePolicy.shouldElevatePlayerStageFallback(
                playbackState: .playing,
                hasPlayedOnce: false
            )
        )
        #expect(
            PlayerViewStatePolicy.shouldElevatePlayerStageFallback(
                playbackState: .failed,
                hasPlayedOnce: true
            )
        )
        #expect(
            !PlayerViewStatePolicy.shouldElevatePlayerStageFallback(
                playbackState: .playing,
                hasPlayedOnce: true,
                hasDetectedVideoFrame: true
            )
        )
        #expect(
            !PlayerViewStatePolicy.shouldElevatePlayerStageFallback(
                playbackState: .playing,
                hasPlayedOnce: true,
                hasDetectedVideoFrame: false
            )
        )
        #expect(
            PlayerViewStatePolicy.shouldElevatePlayerStageFallback(
                playbackState: .playing,
                hasPlayedOnce: true,
                hasDetectedVideoFrame: false,
                hasRenderablePlayerSurface: false
            )
        )
        #expect(
            PlayerViewStatePolicy.shouldElevatePlayerStageFallback(
                playbackState: .buffering,
                hasPlayedOnce: true,
                hasDetectedVideoFrame: false
            )
        )
        #expect(
            PlayerViewStatePolicy.shouldElevatePlayerStageFallback(
                playbackState: .preparing,
                hasPlayedOnce: true,
                hasDetectedVideoFrame: false
            )
        )
        #expect(
            PlayerViewStatePolicy.shouldElevatePlayerStageFallback(
                playbackState: .playing,
                hasPlayedOnce: true,
                hasDetectedVideoFrame: false,
                hasExhaustedVideoFrameDetection: true
            )
        )
        #expect(
            PlayerViewStatePolicy.shouldElevatePlayerStageFallback(
                playbackState: .buffering,
                hasPlayedOnce: true,
                hasDetectedVideoFrame: false,
                hasExhaustedVideoFrameDetection: true
            )
        )
        #expect(
            !PlayerViewStatePolicy.shouldElevatePlayerStageFallback(
                playbackState: .buffering,
                hasPlayedOnce: true,
                hasDetectedVideoFrame: true
            )
        )
    }

    @Test
    func displayedFrameEvidenceIsEngineSpecific() {
        #expect(
            !PlayerViewStatePolicy.hasProvenVideoFrame(
                activeEngine: .avPlayer,
                isAVPlayerSurfaceReadyForDisplay: false,
                hasDecodedVideoFrame: false,
                hasDetectedVideoRatio: true
            )
        )
        #expect(
            PlayerViewStatePolicy.hasProvenVideoFrame(
                activeEngine: .avPlayer,
                isAVPlayerSurfaceReadyForDisplay: true,
                hasDecodedVideoFrame: false,
                hasDetectedVideoRatio: false
            )
        )
        #expect(
            PlayerViewStatePolicy.hasProvenVideoFrame(
                activeEngine: .ksPlayer,
                isAVPlayerSurfaceReadyForDisplay: false,
                hasDecodedVideoFrame: false,
                hasDetectedVideoRatio: true
            )
        )
        #expect(
            !PlayerViewStatePolicy.hasProvenVideoFrame(
                activeEngine: nil,
                isAVPlayerSurfaceReadyForDisplay: true,
                hasDecodedVideoFrame: true,
                hasDetectedVideoRatio: true
            )
        )
    }

    @Test
    func transportDockHidesDuringInitialLoadingStates() {
        #expect(!PlayerViewStatePolicy.shouldShowTransportDock(playbackState: .preparing, hasPlayedOnce: false))
        #expect(!PlayerViewStatePolicy.shouldShowTransportDock(playbackState: .buffering, hasPlayedOnce: false))
        #expect(PlayerViewStatePolicy.shouldShowTransportDock(playbackState: .playing, hasPlayedOnce: false))
        #expect(PlayerViewStatePolicy.shouldShowTransportDock(playbackState: .buffering, hasPlayedOnce: true))
        #expect(PlayerViewStatePolicy.shouldShowTransportDock(playbackState: .failed, hasPlayedOnce: true))
        #expect(PlayerViewStatePolicy.shouldShowTransportDock(
            playbackState: .preparing,
            hasPlayedOnce: false,
            isPlaybackRequested: false
        ))
        #expect(!PlayerViewStatePolicy.shouldShowTransportDock(
            playbackState: .failed,
            hasPlayedOnce: false,
            isPlaybackRequested: false
        ))
    }

    @Test
    func subtitlesLiftAboveVisibleTransportDock() {
        #expect(
            PlayerViewStatePolicy.subtitleBottomPadding(
                isShowingControls: false,
                showsTransportDock: true
            ) == PlayerCinematicChromePolicy.subtitleHiddenControlsBottomPadding
        )
        #expect(
            PlayerViewStatePolicy.subtitleBottomPadding(
                isShowingControls: true,
                showsTransportDock: false
            ) == PlayerCinematicChromePolicy.subtitleHiddenControlsBottomPadding
        )
        #expect(
            PlayerViewStatePolicy.subtitleBottomPadding(
                isShowingControls: true,
                showsTransportDock: true
            ) == PlayerCinematicChromePolicy.overlayBottomPaddingAboveTransportDock
        )
        #expect(
            PlayerViewStatePolicy.subtitleBottomPadding(
                isShowingControls: true,
                showsTransportDock: true,
                subtitleFontSize: 42
            ) == PlayerCinematicChromePolicy.overlayBottomPaddingAboveTransportDock
                + PlayerCinematicChromePolicy.subtitleDynamicBottomPaddingExtra(fontSize: 42)
        )
    }

    @Test
    func autoPlayNextPromptLiftsAboveVisibleTransportDock() {
        #expect(
            PlayerViewStatePolicy.autoPlayNextBottomPadding(
                isShowingControls: false,
                showsTransportDock: true
            ) == PlayerCinematicChromePolicy.autoPlayHiddenControlsBottomPadding
        )
        #expect(
            PlayerViewStatePolicy.autoPlayNextBottomPadding(
                isShowingControls: true,
                showsTransportDock: false
            ) == PlayerCinematicChromePolicy.autoPlayHiddenControlsBottomPadding
        )
        #expect(
            PlayerViewStatePolicy.autoPlayNextBottomPadding(
                isShowingControls: false,
                showsTransportDock: true,
                hasVisibleSubtitles: true
            ) == PlayerCinematicChromePolicy.autoPlayHiddenControlsWithSubtitlesBottomPadding
        )
        #expect(
            PlayerViewStatePolicy.autoPlayNextBottomPadding(
                isShowingControls: true,
                showsTransportDock: true
            ) == PlayerCinematicChromePolicy.overlayBottomPaddingAboveTransportDock
        )
        #expect(
            PlayerViewStatePolicy.autoPlayNextBottomPadding(
                isShowingControls: true,
                showsTransportDock: true,
                hasVisibleSubtitles: true
            ) == PlayerCinematicChromePolicy.overlayBottomPaddingAboveTransportDock
                + PlayerCinematicChromePolicy.autoPlaySubtitleSeparation
        )
        #expect(
            PlayerViewStatePolicy.autoPlayNextBottomPadding(
                isShowingControls: true,
                showsTransportDock: true,
                hasVisibleSubtitles: true,
                subtitleFontSize: 42
            ) == PlayerCinematicChromePolicy.overlayBottomPaddingAboveTransportDock
                + PlayerCinematicChromePolicy.autoPlaySubtitleSeparation
                + PlayerCinematicChromePolicy.subtitleDynamicBottomPaddingExtra(fontSize: 42)
        )
    }

    @Test
    func avPlayerObservationNeverClearsBufferingFromFlagsOrQueuedBytes() {
        #expect(
            PlayerViewStatePolicy.avPlayerObservedPlaybackState(
                currentState: .buffering,
                isPlaying: true,
                isBuffering: false,
                hasPlayedOnce: true,
                currentTime: 12
            ) == .buffering
        )
        #expect(
            PlayerViewStatePolicy.avPlayerObservedPlaybackState(
                currentState: .playing,
                isPlaying: false,
                isBuffering: true,
                hasPlayedOnce: true,
                currentTime: 12
            ) == .buffering
        )
        #expect(
            PlayerViewStatePolicy.avPlayerObservedPlaybackState(
                currentState: .playing,
                isPlaying: false,
                isBuffering: true,
                hasPlayedOnce: true,
                currentTime: 12,
                bufferedPercent: 0.99
            ) == .buffering
        )
        #expect(
            PlayerViewStatePolicy.avPlayerObservedPlaybackState(
                currentState: .buffering,
                isPlaying: false,
                isBuffering: true,
                hasPlayedOnce: false,
                currentTime: 0.25,
                bufferedPercent: 0.99
            ) == .buffering
        )
        #expect(
            PlayerViewStatePolicy.avPlayerObservedPlaybackState(
                currentState: .buffering,
                isPlaying: false,
                isBuffering: true,
                hasPlayedOnce: false,
                currentTime: 0.25,
                bufferedPercent: 0.02,
                bufferedSecondsAhead: 2.2
            ) == .buffering
        )
        #expect(
            PlayerViewStatePolicy.avPlayerObservedPlaybackState(
                currentState: .buffering,
                isPlaying: false,
                isBuffering: false,
                hasPlayedOnce: true,
                currentTime: 12
            ) == .buffering
        )
        #expect(
            PlayerViewStatePolicy.avPlayerObservedPlaybackState(
                currentState: .buffering,
                isPlaying: false,
                isBuffering: false,
                hasPlayedOnce: false,
                currentTime: 0
            ) == .buffering
        )
        #expect(
            PlayerViewStatePolicy.avPlayerObservedPlaybackState(
                currentState: .failed,
                isPlaying: false,
                isBuffering: false,
                hasPlayedOnce: true,
                currentTime: 12
            ) == .failed
        )
        #expect(
            PlayerViewStatePolicy.avPlayerObservedPlaybackState(
                currentState: .failed,
                isPlaying: false,
                isBuffering: true,
                hasPlayedOnce: true,
                currentTime: 12
            ) == .failed
        )
    }

    @Test
    func avPlayerObservationDoesNotPromoteStartupBeforePlaybackProgress() {
        #expect(
            PlayerViewStatePolicy.avPlayerObservedPlaybackState(
                currentState: .buffering,
                isPlaying: true,
                isBuffering: false,
                hasPlayedOnce: false,
                currentTime: 0
            ) == .buffering
        )
        #expect(
            PlayerViewStatePolicy.avPlayerObservedPlaybackState(
                currentState: .buffering,
                isPlaying: false,
                isBuffering: true,
                hasPlayedOnce: false,
                currentTime: 0,
                bufferedPercent: 1
            ) == .buffering
        )
        #expect(
            PlayerViewStatePolicy.avPlayerObservedPlaybackState(
                currentState: .playing,
                isPlaying: false,
                isBuffering: false,
                hasPlayedOnce: false,
                currentTime: 0
            ) == .buffering
        )
        #expect(
            PlayerViewStatePolicy.avPlayerObservedPlaybackState(
                currentState: .buffering,
                isPlaying: true,
                isBuffering: false,
                hasPlayedOnce: false,
                currentTime: 0.25
            ) == .buffering
        )
        #expect(
            PlayerViewStatePolicy.avPlayerObservedPlaybackState(
                currentState: .buffering,
                isPlaying: true,
                isBuffering: false,
                hasPlayedOnce: false,
                currentTime: 65,
                startupBaselineTime: 65
            ) == .buffering
        )
        #expect(
            PlayerViewStatePolicy.avPlayerObservedPlaybackState(
                currentState: .buffering,
                isPlaying: true,
                isBuffering: false,
                hasPlayedOnce: false,
                currentTime: 65.25,
                startupBaselineTime: 65
            ) == .buffering
        )
    }

    @Test
    func avPlayerObservedBufferingUsesItemBufferFlagsAfterPlaybackStarts() {
        #expect(PlayerViewStatePolicy.avPlayerObservedBuffering(
            isWaitingToPlayAtSpecifiedRate: true,
            isPlaybackBufferEmpty: false,
            isPlaybackLikelyToKeepUp: true,
            hasPlayedOnce: false
        ))
        #expect(PlayerViewStatePolicy.avPlayerObservedBuffering(
            isWaitingToPlayAtSpecifiedRate: true,
            isPlaybackBufferEmpty: false,
            isPlaybackLikelyToKeepUp: false,
            hasPlayedOnce: false
        ))
        #expect(PlayerViewStatePolicy.avPlayerObservedBuffering(
            isWaitingToPlayAtSpecifiedRate: false,
            isPlaybackBufferEmpty: true,
            isPlaybackLikelyToKeepUp: true,
            hasPlayedOnce: false
        ))
        #expect(PlayerViewStatePolicy.avPlayerObservedBuffering(
            isWaitingToPlayAtSpecifiedRate: false,
            isPlaybackBufferEmpty: true,
            isPlaybackLikelyToKeepUp: true,
            hasPlayedOnce: true
        ))
        #expect(PlayerViewStatePolicy.avPlayerObservedBuffering(
            isWaitingToPlayAtSpecifiedRate: false,
            isPlaybackBufferEmpty: true,
            isPlaybackLikelyToKeepUp: false,
            hasPlayedOnce: false
        ))
        #expect(!PlayerViewStatePolicy.avPlayerObservedBuffering(
            isWaitingToPlayAtSpecifiedRate: false,
            isPlaybackBufferEmpty: false,
            isPlaybackLikelyToKeepUp: false,
            hasPlayedOnce: true
        ))
        #expect(!PlayerViewStatePolicy.avPlayerObservedBuffering(
            isWaitingToPlayAtSpecifiedRate: false,
            isPlaybackBufferEmpty: false,
            isPlaybackLikelyToKeepUp: false,
            hasPlayedOnce: false
        ))
        #expect(!PlayerViewStatePolicy.avPlayerObservedBuffering(
            isWaitingToPlayAtSpecifiedRate: false,
            isPlaybackBufferEmpty: false,
            isPlaybackLikelyToKeepUp: true,
            hasPlayedOnce: true
        ))
        #expect(PlayerViewStatePolicy.avPlayerObservedBuffering(
            isWaitingToPlayAtSpecifiedRate: true,
            isPlaybackBufferEmpty: true,
            isPlaybackLikelyToKeepUp: false,
            hasPlayedOnce: true,
            bufferedPercent: 0.99
        ))
        #expect(PlayerViewStatePolicy.avPlayerObservedBuffering(
            isWaitingToPlayAtSpecifiedRate: true,
            isPlaybackBufferEmpty: false,
            isPlaybackLikelyToKeepUp: false,
            hasPlayedOnce: true,
            bufferedPercent: 0.02,
            bufferedSecondsAhead: 2.2
        ))
    }

    @Test
    func nativePlayingStatusOutranksStaleItemBufferFlags() {
        for started in [false, true] {
            for likelyToKeepUp in [false, true] {
                #expect(!PlayerViewStatePolicy.avPlayerObservedBuffering(
                    isWaitingToPlayAtSpecifiedRate: false,
                    isPlaybackBufferEmpty: true,
                    isPlaybackLikelyToKeepUp: likelyToKeepUp,
                    hasPlayedOnce: started,
                    isTimeControlPlaying: true
                ))
            }
        }
    }

    @Test
    func waitingStillWinsOverAConflictingPlayingSnapshot() {
        for empty in [false, true] {
            #expect(PlayerViewStatePolicy.avPlayerObservedBuffering(
                isWaitingToPlayAtSpecifiedRate: true,
                isPlaybackBufferEmpty: empty,
                isPlaybackLikelyToKeepUp: true,
                hasPlayedOnce: true,
                isTimeControlPlaying: true
            ))
        }
        #expect(!PlayerViewStatePolicy.avPlayerObservedBuffering(
            isWaitingToPlayAtSpecifiedRate: false,
            isPlaybackBufferEmpty: true,
            isPlaybackLikelyToKeepUp: false,
            hasPlayedOnce: true,
            isTimeControlPlaying: true,
            isPlaybackPaused: true
        ))
    }

    @Test
    func nativeBufferingObservationUsesActualTimeControlNotRequestedRate() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let start = try #require(source.range(of: "let nowBuffering = PlayerViewStatePolicy.avPlayerObservedBuffering("))
        let end = try #require(source.range(of: "if engine.isPlaying != nowPlaying", range: start.upperBound..<source.endIndex))
        let observation = source[start.lowerBound..<end.lowerBound]
        #expect(observation.contains("isTimeControlPlaying: timeControlStatus == .playing"))
        #expect(!observation.contains("isTimeControlPlaying: nowPlaying"))
    }

    @Test
    func avPlayerObservedBufferingClearsWhenPlayerIsPaused() {
        #expect(!PlayerViewStatePolicy.avPlayerObservedBuffering(
            isWaitingToPlayAtSpecifiedRate: false,
            isPlaybackBufferEmpty: false,
            isPlaybackLikelyToKeepUp: false,
            hasPlayedOnce: true,
            isPlaybackPaused: true
        ))
        #expect(!PlayerViewStatePolicy.avPlayerObservedBuffering(
            isWaitingToPlayAtSpecifiedRate: false,
            isPlaybackBufferEmpty: true,
            isPlaybackLikelyToKeepUp: false,
            hasPlayedOnce: true,
            isPlaybackPaused: true
        ))
        #expect(PlayerViewStatePolicy.avPlayerObservedBuffering(
            isWaitingToPlayAtSpecifiedRate: true,
            isPlaybackBufferEmpty: false,
            isPlaybackLikelyToKeepUp: false,
            hasPlayedOnce: true,
            isPlaybackPaused: false
        ))
    }

    @Test
    func ksPlayerObservationNeverPromotesBufferedBytesToPlaying() {
        #expect(
            PlayerViewStatePolicy.ksPlayerObservedPlaybackState(
                currentState: .buffering,
                observedState: .readyToPlay,
                hasPlayedOnce: false,
                bufferedPercent: 0.99,
                currentPlaybackTime: 0
            ) == .buffering
        )
        #expect(
            PlayerViewStatePolicy.ksPlayerObservedPlaybackState(
                currentState: .buffering,
                observedState: .readyToPlay,
                hasPlayedOnce: false,
                bufferedPercent: 0,
                currentPlaybackTime: 0.01
            ) == .buffering
        )
        #expect(
            PlayerViewStatePolicy.ksPlayerObservedPlaybackState(
                currentState: .buffering,
                observedState: .readyToPlay,
                hasPlayedOnce: false,
                bufferedPercent: 0,
                currentPlaybackTime: 0.25
            ) == .buffering
        )
        #expect(
            PlayerViewStatePolicy.ksPlayerObservedPlaybackState(
                currentState: .buffering,
                observedState: .buffering,
                hasPlayedOnce: true,
                bufferedPercent: 0.99,
                currentPlaybackTime: 120
            ) == .buffering
        )
        #expect(
            PlayerViewStatePolicy.ksPlayerObservedPlaybackState(
                currentState: .playing,
                observedState: .buffering,
                hasPlayedOnce: true,
                bufferedPercent: 0.4,
                currentPlaybackTime: 120
            ) == .buffering
        )
        #expect(
            PlayerViewStatePolicy.ksPlayerObservedPlaybackState(
                currentState: .buffering,
                observedState: .bufferFinished,
                hasPlayedOnce: false,
                bufferedPercent: 1,
                currentPlaybackTime: 0
            ) == .buffering
        )
        #expect(
            PlayerViewStatePolicy.ksPlayerObservedPlaybackState(
                currentState: .buffering,
                observedState: .bufferFinished,
                hasPlayedOnce: false,
                bufferedPercent: 1,
                currentPlaybackTime: 0.01
            ) == .buffering
        )
        #expect(
            PlayerViewStatePolicy.ksPlayerObservedPlaybackState(
                currentState: .buffering,
                observedState: .bufferFinished,
                hasPlayedOnce: false,
                bufferedPercent: 1,
                currentPlaybackTime: 0.25
            ) == .buffering
        )
        #expect(
            PlayerViewStatePolicy.ksPlayerObservedPlaybackState(
                currentState: .buffering,
                observedState: .bufferFinished,
                hasPlayedOnce: false,
                bufferedPercent: 1,
                currentPlaybackTime: 65,
                startupBaselineTime: 65
            ) == .buffering
        )
        #expect(
            PlayerViewStatePolicy.ksPlayerObservedPlaybackState(
                currentState: .buffering,
                observedState: .bufferFinished,
                hasPlayedOnce: false,
                bufferedPercent: 1,
                currentPlaybackTime: 65.25,
                startupBaselineTime: 65
            ) == .buffering
        )
        #expect(
            PlayerViewStatePolicy.ksPlayerObservedPlaybackState(
                currentState: .buffering,
                observedState: .paused,
                hasPlayedOnce: true
            ) == .buffering
        )
        #expect(
            PlayerViewStatePolicy.ksPlayerObservedPlaybackState(
                currentState: .playing,
                observedState: .error,
                hasPlayedOnce: true
            ) == .failed
        )
        #expect(
            PlayerViewStatePolicy.ksPlayerObservedPlaybackState(
                currentState: .playing,
                observedState: .bufferFinished,
                hasPlayedOnce: true,
                bufferedPercent: 1,
                currentPlaybackTime: 120
            ) == .playing
        )
        #expect(
            PlayerViewStatePolicy.ksPlayerObservedPlaybackState(
                currentState: .failed,
                observedState: .preparing,
                hasPlayedOnce: true
            ) == .failed
        )
        #expect(
            PlayerViewStatePolicy.ksPlayerObservedPlaybackState(
                currentState: .failed,
                observedState: .bufferFinished,
                hasPlayedOnce: true
            ) == .failed
        )
    }

    @Test
    func shouldRestorePlaybackIntentRestoresWhenEngineResumedExternally() {
        // Intent cleared by an external pause, engine has observably resumed:
        // restore. `.paused` maps to hasStartedPlayback == true.
        #expect(PlayerViewStatePolicy.shouldRestorePlaybackIntent(
            currentIntent: false,
            observedState: .paused,
            isEnginePlaying: false,
            playbackState: .buffering
        ))
        // Engine reports playing even on a state that does not itself mark
        // startup (bufferFinished): the live-playing signal restores intent.
        #expect(PlayerViewStatePolicy.shouldRestorePlaybackIntent(
            currentIntent: false,
            observedState: .bufferFinished,
            isEnginePlaying: true,
            playbackState: .playing
        ))
    }

    @Test
    func shouldRestorePlaybackIntentHoldsWhenIntentSetFailedOrIdle() {
        // Already requested: nothing to restore.
        #expect(!PlayerViewStatePolicy.shouldRestorePlaybackIntent(
            currentIntent: true,
            observedState: .paused,
            isEnginePlaying: true,
            playbackState: .playing
        ))
        // Failed stream must never be resurrected into a play-intent.
        #expect(!PlayerViewStatePolicy.shouldRestorePlaybackIntent(
            currentIntent: false,
            observedState: .paused,
            isEnginePlaying: true,
            playbackState: .failed
        ))
        // Not started and not playing (still buffering the start): stay cleared.
        #expect(!PlayerViewStatePolicy.shouldRestorePlaybackIntent(
            currentIntent: false,
            observedState: .buffering,
            isEnginePlaying: false,
            playbackState: .buffering
        ))
    }

    @Test
    func ksPlayerProgressTickClearsStaleBufferingOnlyForRealPlaybackProgress() {
        #expect(
            PlayerViewStatePolicy.ksPlayerPlaybackStateAfterProgressTick(
                currentState: .buffering,
                observedState: .buffering,
                didAdvancePlaybackTime: true,
                currentTime: 3.0,
                duration: 3_600
            ) == .playing
        )
        #expect(
            PlayerViewStatePolicy.ksPlayerPlaybackStateAfterProgressTick(
                currentState: .preparing,
                observedState: .readyToPlay,
                didAdvancePlaybackTime: true,
                currentTime: 0.25,
                duration: 0
            ) == .playing
        )
        #expect(
            PlayerViewStatePolicy.ksPlayerPlaybackStateAfterProgressTick(
                currentState: .buffering,
                observedState: .buffering,
                didAdvancePlaybackTime: true,
                currentTime: 0.249,
                duration: 3_600
            ) == .buffering
        )
        #expect(
            PlayerViewStatePolicy.ksPlayerPlaybackStateAfterProgressTick(
                currentState: .buffering,
                observedState: .buffering,
                didAdvancePlaybackTime: true,
                currentTime: 0,
                duration: 3_600
            ) == .buffering
        )
        #expect(
            PlayerViewStatePolicy.ksPlayerPlaybackStateAfterProgressTick(
                currentState: .buffering,
                observedState: .buffering,
                didAdvancePlaybackTime: true,
                currentTime: 3_600,
                duration: 3_600
            ) == .buffering
        )
        #expect(
            PlayerViewStatePolicy.ksPlayerPlaybackStateAfterProgressTick(
                currentState: .buffering,
                observedState: .bufferFinished,
                didAdvancePlaybackTime: true,
                currentTime: 65,
                duration: 3_600,
                startupBaselineTime: 65
            ) == .buffering
        )
        #expect(
            PlayerViewStatePolicy.ksPlayerPlaybackStateAfterProgressTick(
                currentState: .buffering,
                observedState: .bufferFinished,
                didAdvancePlaybackTime: true,
                currentTime: 65.25,
                duration: 3_600,
                startupBaselineTime: 65
            ) == .playing
        )
        #expect(
            PlayerViewStatePolicy.ksPlayerPlaybackStateAfterProgressTick(
                currentState: .buffering,
                observedState: .paused,
                didAdvancePlaybackTime: true,
                currentTime: 3.0,
                duration: 3_600
            ) == .buffering
        )
        #expect(
            PlayerViewStatePolicy.ksPlayerPlaybackStateAfterProgressTick(
                currentState: .failed,
                observedState: .buffering,
                didAdvancePlaybackTime: true,
                currentTime: 3.0,
                duration: 3_600
            ) == .failed
        )
        #expect(
            PlayerViewStatePolicy.ksPlayerPlaybackStateAfterProgressTick(
                currentState: .buffering,
                observedState: .bufferFinished,
                didAdvancePlaybackTime: false,
                currentTime: 120,
                duration: 3_600
            ) == .buffering
        )
    }

    @Test
    func avPlayerProgressTickClearsStaleBufferingOnlyForRealForwardPlaybackProgress() {
        #expect(
            PlayerViewStatePolicy.avPlayerPlaybackStateAfterProgressTick(
                currentState: .buffering,
                transportCanPresent: true,
                didAdvancePlaybackTime: true,
                currentTime: 3.0,
                duration: 3_600
            ) == .playing
        )
        #expect(
            PlayerViewStatePolicy.avPlayerPlaybackStateAfterProgressTick(
                currentState: .preparing,
                transportCanPresent: true,
                didAdvancePlaybackTime: true,
                currentTime: 0.25,
                duration: 0
            ) == .playing
        )
        #expect(
            PlayerViewStatePolicy.avPlayerPlaybackStateAfterProgressTick(
                currentState: .buffering,
                transportCanPresent: true,
                didAdvancePlaybackTime: true,
                currentTime: 0.249,
                duration: 3_600
            ) == .buffering
        )
        #expect(
            PlayerViewStatePolicy.avPlayerPlaybackStateAfterProgressTick(
                currentState: .buffering,
                transportCanPresent: true,
                didAdvancePlaybackTime: false,
                currentTime: 3.0,
                duration: 3_600
            ) == .buffering
        )
        #expect(
            PlayerViewStatePolicy.avPlayerPlaybackStateAfterProgressTick(
                currentState: .buffering,
                transportCanPresent: true,
                didAdvancePlaybackTime: true,
                currentTime: 0,
                duration: 3_600
            ) == .buffering
        )
        #expect(
            PlayerViewStatePolicy.avPlayerPlaybackStateAfterProgressTick(
                currentState: .buffering,
                transportCanPresent: true,
                didAdvancePlaybackTime: true,
                currentTime: 3_600,
                duration: 3_600
            ) == .buffering
        )
        #expect(
            PlayerViewStatePolicy.avPlayerPlaybackStateAfterProgressTick(
                currentState: .buffering,
                transportCanPresent: true,
                didAdvancePlaybackTime: true,
                currentTime: 65,
                duration: 3_600,
                startupBaselineTime: 65
            ) == .buffering
        )
        #expect(
            PlayerViewStatePolicy.avPlayerPlaybackStateAfterProgressTick(
                currentState: .buffering,
                transportCanPresent: true,
                didAdvancePlaybackTime: true,
                currentTime: 65.25,
                duration: 3_600,
                startupBaselineTime: 65
            ) == .playing
        )
        #expect(
            PlayerViewStatePolicy.avPlayerPlaybackStateAfterProgressTick(
                currentState: .failed,
                transportCanPresent: true,
                didAdvancePlaybackTime: true,
                currentTime: 3.0,
                duration: 3_600
            ) == .failed
        )
    }

    @Test
    func observedRebufferingClearsStalePreparationSuccessMessageOnlyAfterPlaybackStarted() {
        #expect(
            PlayerViewStatePolicy.playbackMessageAfterObservedState(
                currentMessage: "Playing with VPStudio Player.",
                observedPlaybackState: .buffering,
                hasPlayedOnce: true
            ) == nil
        )
        #expect(
            PlayerViewStatePolicy.playbackMessageAfterObservedState(
                currentMessage: "Resumed with AVPlayer.",
                observedPlaybackState: .buffering,
                hasPlayedOnce: true
            ) == nil
        )
        #expect(
            PlayerViewStatePolicy.playbackMessageAfterObservedState(
                currentMessage: "Trying AVPlayer...",
                observedPlaybackState: .buffering,
                hasPlayedOnce: false
            ) == "Trying AVPlayer..."
        )
        #expect(
            PlayerViewStatePolicy.playbackMessageAfterObservedState(
                currentMessage: "This stream failed during playback.",
                observedPlaybackState: .failed,
                hasPlayedOnce: true
            ) == "This stream failed during playback."
        )
    }

    @Test(arguments: [false, true])
    func lateClockTickCannotClearBufferingWhenTransportCannotPresent(decodedFrame: Bool) {
        let state = PlayerViewStatePolicy.avPlayerPlaybackStateAfterProgressTick(
            currentState: .buffering,
            transportCanPresent: false,
            didAdvancePlaybackTime: true,
            didDecodeNewVideoFrame: decodedFrame,
            currentTime: 47,
            duration: 120
        )
        #expect(state == .buffering)
        #expect(PlayerViewStatePolicy.shouldMonitorMidPlaybackRebuffer(
            playbackState: state, isPlaying: false, isBuffering: true, hasPlayedOnce: true,
            kind: .avPlayer, playbackRequested: true
        ))
    }

    @Test
    func newPictureCanClearBufferingBeforeTheNextClockTickWhenTransportIsPlaying() {
        #expect(PlayerViewStatePolicy.avPlayerPlaybackStateAfterProgressTick(
            currentState: .buffering,
            transportCanPresent: true,
            didAdvancePlaybackTime: false,
            didDecodeNewVideoFrame: true,
            currentTime: 47,
            duration: 120
        ) == .playing)
    }

    @Test
    func postStartNoProgressWatchdogFailsAcceptedStartupThatNeverAdvances() {
        #expect(PlayerViewStatePolicy.postStartProgressTimeoutSeconds == 8)
        #expect(PlayerViewStatePolicy.postStartProgressMinimumTime == 0.25)
        #expect(PlayerViewStatePolicy.midPlaybackRebufferTimeoutSeconds == 18)
        #expect(!PlayerViewStatePolicy.hasReachedPostStartProgress(currentTime: 0))
        #expect(!PlayerViewStatePolicy.hasReachedPostStartProgress(currentTime: 0.249))
        #expect(PlayerViewStatePolicy.hasReachedPostStartProgress(currentTime: 0.25))
        #expect(!PlayerViewStatePolicy.hasReachedPostStartProgress(currentTime: .nan))
        #expect(!PlayerViewStatePolicy.hasAdvancedPostStartProgress(currentTime: 65, baselineTime: 65))
        #expect(!PlayerViewStatePolicy.hasAdvancedPostStartProgress(currentTime: 65.249, baselineTime: 65))
        #expect(PlayerViewStatePolicy.hasAdvancedPostStartProgress(currentTime: 65.25, baselineTime: 65))

        #expect(PlayerViewStatePolicy.shouldFailPostStartNoProgress(
            playbackState: .playing,
            isPlaybackRequested: true,
            currentTime: 0
        ))
        #expect(PlayerViewStatePolicy.shouldFailPostStartNoProgress(
            playbackState: .playing,
            isPlaybackRequested: true,
            currentTime: .nan
        ))
        #expect(!PlayerViewStatePolicy.shouldFailPostStartNoProgress(
            playbackState: .playing,
            isPlaybackRequested: true,
            currentTime: 0.25
        ))
        #expect(PlayerViewStatePolicy.shouldFailPostStartNoProgress(
            playbackState: .playing,
            isPlaybackRequested: true,
            currentTime: 65,
            startupBaselineTime: 65
        ))
        #expect(!PlayerViewStatePolicy.shouldFailPostStartNoProgress(
            playbackState: .playing,
            isPlaybackRequested: true,
            currentTime: 65.25,
            startupBaselineTime: 65
        ))
        #expect(!PlayerViewStatePolicy.shouldFailPostStartNoProgress(
            playbackState: .playing,
            isPlaybackRequested: false,
            currentTime: 0
        ))
        // Waiting/buffering is still an active playback request. This is the
        // AVPlayer stuck-at-0:00 case that must not silently disarm recovery.
        #expect(PlayerViewStatePolicy.shouldFailPostStartNoProgress(
            playbackState: .buffering,
            isPlaybackRequested: true,
            currentTime: 0
        ))
        #expect(PlayerViewStatePolicy.shouldFailPostStartNoProgress(
            playbackState: .preparing,
            isPlaybackRequested: true,
            currentTime: 0
        ))
        // An explicit pause clears user intent and must never be classified as
        // a decoder/network startup failure.
        #expect(!PlayerViewStatePolicy.shouldFailPostStartNoProgress(
            playbackState: .buffering,
            isPlaybackRequested: false,
            currentTime: 0
        ))
        #expect(!PlayerViewStatePolicy.shouldFailPostStartNoProgress(
            playbackState: .failed,
            isPlaybackRequested: true,
            currentTime: 0
        ))
    }

    @Test
    func replayAndBackwardSeekProgressAreMeasuredFromTheNewPosition() throws {
        let replay = try #require(PlayerViewStatePolicy.startupBaselineForUserSeek(target: 0, hasPlayedOnce: true))
        #expect(replay == 0)
        #expect(!PlayerViewStatePolicy.hasAdvancedPostStartProgress(currentTime: 11.47, baselineTime: 97.89))
        #expect(PlayerViewStatePolicy.hasAdvancedPostStartProgress(currentTime: 11.47, baselineTime: replay))
        #expect(!PlayerViewStatePolicy.shouldFailPostStartNoProgress(
            playbackState: .playing, isPlaybackRequested: true, currentTime: 11.47, startupBaselineTime: replay))
        let backward = try #require(PlayerViewStatePolicy.startupBaselineForUserSeek(target: 50, hasPlayedOnce: true))
        #expect(PlayerViewStatePolicy.hasAdvancedPostStartProgress(currentTime: 50.25, baselineTime: backward))
        #expect(PlayerViewStatePolicy.shouldFailPostStartNoProgress(
            playbackState: .buffering, isPlaybackRequested: true, currentTime: 50, startupBaselineTime: backward))
        #expect(PlayerViewStatePolicy.startupBaselineForUserSeek(target: -10, hasPlayedOnce: true) == 0)
        #expect(PlayerViewStatePolicy.startupBaselineForUserSeek(target: 0, hasPlayedOnce: false) == nil)
        for invalid: TimeInterval in [.nan, .infinity, -.infinity] {
            #expect(PlayerViewStatePolicy.startupBaselineForUserSeek(target: invalid, hasPlayedOnce: true) == nil)
        }
    }

    @Test
    func avPlayerWaitingStatusWinsOverRetainedPositiveRate() {
        #expect(!PlayerViewStatePolicy.avPlayerObservedIsPlaying(
            isTimeControlPlaying: false,
            isWaitingToPlayAtSpecifiedRate: true,
            rate: 1
        ))
        #expect(!PlayerViewStatePolicy.avPlayerObservedIsPlaying(
            isTimeControlPlaying: true,
            isWaitingToPlayAtSpecifiedRate: true,
            rate: 1
        ))

        #expect(PlayerViewStatePolicy.avPlayerObservedIsPlaying(
            isTimeControlPlaying: true,
            isWaitingToPlayAtSpecifiedRate: false,
            rate: 0
        ))
        #expect(PlayerViewStatePolicy.avPlayerObservedIsPlaying(
            isTimeControlPlaying: false,
            isWaitingToPlayAtSpecifiedRate: false,
            rate: 1
        ))
        #expect(!PlayerViewStatePolicy.avPlayerObservedIsPlaying(
            isTimeControlPlaying: false,
            isWaitingToPlayAtSpecifiedRate: false,
            rate: 0
        ))
    }

    @Test
    func nativeTransportRestorationDoesNotPublishTemporaryPlaybackIntent() {
        for playing in [false, true] {
            for paused in [false, true] {
                for rate in [Float(0), Float(1)] {
                    #expect(PlayerViewStatePolicy.avPlayerObservedPlaybackIntent(
                        hasPlayedOnce: true, isRestoringNativeTransport: true,
                        isPlaying: playing, isPaused: paused, rate: rate
                    ) == nil)
                }
            }
        }
    }

    @Test
    func restoredPlayIntentSurvivesBufferingAndRealUserPauseStillApplies() {
        var requested = true
        func observe(restoring: Bool, playing: Bool, paused: Bool, rate: Float) {
            if let value = PlayerViewStatePolicy.avPlayerObservedPlaybackIntent(
                hasPlayedOnce: true, isRestoringNativeTransport: restoring,
                isPlaying: playing, isPaused: paused, rate: rate
            ) { requested = value }
        }
        observe(restoring: true, playing: false, paused: true, rate: 0)
        #expect(requested)
        observe(restoring: false, playing: false, paused: false, rate: 1)
        #expect(requested)
        observe(restoring: false, playing: true, paused: false, rate: 1)
        #expect(requested)
        observe(restoring: false, playing: false, paused: true, rate: 0)
        #expect(!requested)
        observe(restoring: true, playing: true, paused: false, rate: 1)
        #expect(!requested)
        #expect(PlayerViewStatePolicy.avPlayerObservedPlaybackIntent(
            hasPlayedOnce: false, isRestoringNativeTransport: false,
            isPlaying: false, isPaused: true, rate: 0
        ) == nil)
    }

    @Test func aFilmThatStandsPausedIsNotWaiting() {
        func stands(_ session: VPPlaybackSession.State, played: Bool = true, wanted: Bool = false,
                    seek: PlayerPausedSeekFrameState = .idle) -> Bool {
            PlayerViewStatePolicy.standsPaused(session: session, hasPlayedOnce: played, playbackRequested: wanted, pausedSeek: seek)
        }
        #expect(stands(.paused) && stands(.paused, seek: .failed(12)))
        #expect(!stands(.paused, wanted: true), "Play was pressed: it waits to start")
        #expect(!stands(.paused, played: false), "a first opening")
        #expect(!stands(.paused, seek: .waiting(12)), "its picture is not there yet")
        for session in [VPPlaybackSession.State.buffering, .seeking, .playing, .preparing, .ended] { #expect(!stands(session), "\(session)") }
    }

    @Test func aPausedFilmThatWasReadAgainIsPausedAgain() {
        #expect(PlayerViewStatePolicy.phaseStandingPaused(.buffering, standsPaused: true) == .playing)
        #expect(PlayerViewStatePolicy.phaseStandingPaused(.buffering, standsPaused: false) == .buffering)
        for phase in [PlayerPlaybackState.preparing, .playing, .failed] {
            #expect(PlayerViewStatePolicy.phaseStandingPaused(phase, standsPaused: true) == phase, "\(phase)")
        }
    }

    /// Ours is silent on a film nobody asked to play. Apple's still acts: Play in its own controls is not known while it waits.
    @Test(arguments: [PlayerEngineKind.ksPlayer, .avPlayer], [true, false])
    func aFilmNobodyAskedToPlayIsNoStallOnOurPlayerAndStillOneOnApples(kind: PlayerEngineKind, wanted: Bool) {
        let acts = kind == .avPlayer || wanted
        #expect(PlayerViewStatePolicy.shouldMonitorMidPlaybackRebuffer(playbackState: .buffering, isPlaying: false,
            isBuffering: true, hasPlayedOnce: true, kind: kind, playbackRequested: wanted) == acts)
        #expect(PlayerViewStatePolicy.shouldFailMidPlaybackRebuffer(playbackState: .buffering, isPlaying: false,
            isBuffering: true, hasPlayedOnce: true, kind: kind, playbackRequested: wanted) == acts)
    }

    @Test
    func midPlaybackRebufferWatchdogOnlyFailsGenuineStallsAfterPlaybackStarts() {
        #expect(PlayerViewStatePolicy.shouldMonitorMidPlaybackRebuffer(
            playbackState: .buffering,
            isPlaying: false,
            isBuffering: true,
            hasPlayedOnce: true,
            kind: .ksPlayer,
            playbackRequested: true
        ))
        #expect(PlayerViewStatePolicy.shouldFailMidPlaybackRebuffer(
            playbackState: .buffering,
            isPlaying: false,
            isBuffering: true,
            hasPlayedOnce: true,
            kind: .ksPlayer,
            playbackRequested: true
        ))
        #expect(!PlayerViewStatePolicy.shouldMonitorMidPlaybackRebuffer(
            playbackState: .buffering,
            isPlaying: false,
            isBuffering: true,
            hasPlayedOnce: false,
            kind: .ksPlayer,
            playbackRequested: true
        ))
        #expect(!PlayerViewStatePolicy.shouldMonitorMidPlaybackRebuffer(
            playbackState: .buffering,
            isPlaying: true,
            isBuffering: true,
            hasPlayedOnce: true,
            kind: .ksPlayer,
            playbackRequested: true
        ))
        #expect(!PlayerViewStatePolicy.shouldMonitorMidPlaybackRebuffer(
            playbackState: .playing,
            isPlaying: false,
            isBuffering: true,
            hasPlayedOnce: true,
            kind: .ksPlayer,
            playbackRequested: true
        ))
        #expect(!PlayerViewStatePolicy.shouldMonitorMidPlaybackRebuffer(
            playbackState: .buffering,
            isPlaying: false,
            isBuffering: false,
            hasPlayedOnce: true,
            kind: .ksPlayer,
            playbackRequested: true
        ))
    }

    @Test
    func immersiveControlModalFlagsAreExcludedOutsideVisionPresentationContext() {
        #expect(
            PlayerViewStatePolicy.immersiveControlModalFlags(
                includesImmersiveControls: true,
                isShowingEnvironmentPicker: true,
                isShowingCinemaSettings: false
            ) == PlayerViewStatePolicy.ControlModalImmersiveFlags(
                isShowingEnvironmentPicker: true,
                isShowingCinemaSettings: false
            )
        )
        #expect(
            PlayerViewStatePolicy.immersiveControlModalFlags(
                includesImmersiveControls: false,
                isShowingEnvironmentPicker: true,
                isShowingCinemaSettings: true
            ) == PlayerViewStatePolicy.ControlModalImmersiveFlags(
                isShowingEnvironmentPicker: false,
                isShowingCinemaSettings: false
            )
        )
    }

    @Test
    func autoHideTimingAndGuardsUseSharedPremiumPlayerPolicy() {
        #expect(PlayerViewStatePolicy.autoHideDelayNanoseconds(delaySeconds: 0.25) == 250_000_000)
        #expect(PlayerViewStatePolicy.autoHideDelayNanoseconds(delaySeconds: 10) == 10_000_000_000)

        #expect(
            PlayerViewStatePolicy.shouldAutoHideControls(
                playbackState: .playing,
                isPlaying: true,
                isScrubbing: false,
                isShowingSubtitlePicker: false,
                isShowingAudioPicker: false,
                isControlsLocked: false,
                isShowingEnvironmentPicker: false,
                isShowingCinemaSettings: false
            )
        )
        #expect(
            !PlayerViewStatePolicy.shouldAutoHideControls(
                playbackState: .playing,
                isPlaying: true,
                isScrubbing: false,
                isShowingSubtitlePicker: false,
                isShowingAudioPicker: false,
                isControlsLocked: false,
                isShowingEnvironmentPicker: false,
                isShowingCinemaSettings: false,
                isShowingPlaybackOptionsPopover: true
            )
        )
        #expect(
            !PlayerViewStatePolicy.shouldAutoHideControls(
                playbackState: .playing,
                isPlaying: true,
                isScrubbing: false,
                isShowingSubtitlePicker: false,
                isShowingAudioPicker: false,
                isControlsLocked: false,
                isShowingEnvironmentPicker: false,
                isShowingCinemaSettings: false,
                isShowingEnvironmentQuickMenu: true
            )
        )
        #expect(
            !PlayerViewStatePolicy.shouldAutoHideControls(
                playbackState: .playing,
                isPlaying: true,
                isScrubbing: false,
                isShowingSubtitlePicker: false,
                isShowingAudioPicker: false,
                isControlsLocked: false,
                isShowingEnvironmentPicker: true,
                isShowingCinemaSettings: false
            )
        )
        #expect(
            !PlayerViewStatePolicy.shouldAutoHideControls(
                playbackState: .buffering,
                isPlaying: true,
                isScrubbing: false,
                isShowingSubtitlePicker: false,
                isShowingAudioPicker: false,
                isControlsLocked: false,
                isShowingEnvironmentPicker: false,
                isShowingCinemaSettings: false
            )
        )
        #expect(
            !PlayerViewStatePolicy.shouldAutoHideControls(
                playbackState: .playing,
                isPlaying: true,
                isScrubbing: false,
                isShowingSubtitlePicker: false,
                isShowingAudioPicker: false,
                isControlsLocked: true,
                isShowingEnvironmentPicker: false,
                isShowingCinemaSettings: false
            )
        )
        #expect(
            PlayerViewStatePolicy.shouldAutoHideControls(
                playbackState: .playing,
                isPlaying: true,
                isScrubbing: false,
                isShowingSubtitlePicker: false,
                isShowingAudioPicker: false,
                isControlsLocked: false,
                isShowingEnvironmentPicker: false,
                isShowingCinemaSettings: false
            )
        )
    }

    @Test
    func mainWindowSuppressionAndRestoreActionsAreIdempotent() {
        #expect(PlayerViewStatePolicy.mainWindowSuppressionAction(isSuppressed: false) == .dismissMainAndMarkSuppressed)
        #expect(PlayerViewStatePolicy.mainWindowSuppressionAction(isSuppressed: true) == .none)
        #expect(PlayerViewStatePolicy.mainWindowRestoreAction(isSuppressed: true) == .openMainAndMarkRestored)
        #expect(PlayerViewStatePolicy.mainWindowRestoreAction(isSuppressed: false) == .none)
    }

    @Test
    func activeSessionChangeActionDistinguishesOwnerCloseFromStaleSceneClose() {
        let owner = UUID()
        let replacement = UUID()

        #expect(PlayerViewStatePolicy.activeSessionChangeAction(
            activeSessionID: owner,
            playerSessionID: owner
        ) == .keepOpen)
        #expect(PlayerViewStatePolicy.activeSessionChangeAction(
            activeSessionID: nil,
            playerSessionID: nil
        ) == .keepOpen)
        #expect(PlayerViewStatePolicy.activeSessionChangeAction(
            activeSessionID: nil,
            playerSessionID: owner
        ) == .closeCurrentSession)
        #expect(PlayerViewStatePolicy.activeSessionChangeAction(
            activeSessionID: replacement,
            playerSessionID: owner
        ) == .closeStaleScene)
        #expect(PlayerViewStatePolicy.activeSessionChangeAction(
            activeSessionID: replacement,
            playerSessionID: nil
        ) == .closeStaleScene)
    }

    @Test
    func sharedPlayerStateMutationsRequireCurrentSessionOwnership() {
        let owner = UUID()
        let replacement = UUID()

        #expect(PlayerViewStatePolicy.canMutateSharedPlayerState(
            activeSessionID: owner,
            playerSessionID: owner
        ))
        #expect(PlayerViewStatePolicy.canMutateSharedPlayerState(
            activeSessionID: nil,
            playerSessionID: owner
        ))
        #expect(!PlayerViewStatePolicy.canMutateSharedPlayerState(
            activeSessionID: replacement,
            playerSessionID: owner
        ))
        #expect(!PlayerViewStatePolicy.canMutateSharedPlayerState(
            activeSessionID: replacement,
            playerSessionID: nil
        ))
    }

    @Test
    func compatibilityAudioRequiresTheCurrentDecoderInventory() {
        typealias Availability = PlayerAudioTrackAvailability
        #expect(Availability.compatibility(hasCurrentInventory: false, trackCount: 0) == .checking)
        #expect(Availability.compatibility(hasCurrentInventory: false, trackCount: 2) == .checking)
        #expect(Availability.compatibility(hasCurrentInventory: true, trackCount: 0) == .videoOnly)
        #expect(Availability.compatibility(hasCurrentInventory: true, trackCount: 1) == .selectable)
    }

    @Test
    func absenceOfANativeSelectionGroupIsNotAbsenceOfAudio() throws {
        typealias Availability = PlayerAudioTrackAvailability
        #expect(Availability.native(selectableCount: 0, groupReadSucceeded: true, previous: nil) == .notSelectable)
        #expect(Availability.native(selectableCount: 0, groupReadSucceeded: false, previous: nil) == .unavailable)
        #expect(Availability.native(selectableCount: 0, groupReadSucceeded: false, previous: .videoOnly) == .videoOnly)
        #expect(Availability.native(selectableCount: 0, groupReadSucceeded: true, previous: .sourceAudio) == .sourceAudio)
        #expect(Availability.native(selectableCount: 2, groupReadSucceeded: true, previous: .videoOnly) == .selectable)
        #expect(Availability.canInspectLocalTracks(at: URL(fileURLWithPath: "/movie.MP4")))
        #expect(!Availability.canInspectLocalTracks(at: URL(fileURLWithPath: "/movie.m3u8")))
        let remote = try #require(URL(string: "https://example.test/movie.mp4"))
        #expect(!Availability.canInspectLocalTracks(at: remote))
    }

    @Test
    @MainActor
    func ksAudioTrackSnapshotsMapToEngineTracksAndCurrentSelection() {
        let snapshots = [
            PlayerViewStatePolicy.MediaTrackSnapshot(
                trackID: 10,
                name: "",
                description: "Main 5.1",
                languageCode: "en",
                isEnabled: false
            ),
            PlayerViewStatePolicy.MediaTrackSnapshot(
                trackID: 11,
                name: "Commentary",
                description: "Commentary fallback",
                languageCode: "fr",
                isEnabled: true
            ),
        ]

        let tracks = PlayerViewStatePolicy.ksAudioTrackInfos(from: snapshots)

        #expect(tracks.map(\.id) == [10, 11])
        #expect(tracks.map(\.name) == ["Main 5.1", "Commentary"])
        #expect(tracks.map(\.language) == ["en", "fr"])
        #expect(tracks.allSatisfy { $0.codec == nil })
        #expect(PlayerViewStatePolicy.selectedKSTrackID(from: snapshots) == 11)
        #expect(PlayerViewStatePolicy.selectedKSTrackID(from: snapshots.map { snapshot in
            PlayerViewStatePolicy.MediaTrackSnapshot(
                trackID: snapshot.trackID,
                name: snapshot.name,
                description: snapshot.description,
                languageCode: snapshot.languageCode,
                isEnabled: false
            )
        }) == nil)
    }

    @Test
    @MainActor
    func mediaTrackSnapshotCopiesMediaPlayerTrackFields() {
        let track = FakeMediaPlayerTrack(
            trackID: 42,
            name: "Director Commentary",
            description: "English 5.1",
            languageCode: "en",
            isEnabled: true
        )

        let snapshot = PlayerViewStatePolicy.mediaTrackSnapshot(from: track)

        #expect(snapshot.trackID == 42)
        #expect(snapshot.name == "Director Commentary")
        #expect(snapshot.description == "English 5.1")
        #expect(snapshot.languageCode == "en")
        #expect(snapshot.isEnabled)
    }

    @Test
    func ksSubtitleOptionFieldsUseModelNamesWhenAvailableAndKeepTrackIDsDistinct() {
        let unnamed = PlayerViewStatePolicy.MediaTrackSnapshot(
            trackID: 7,
            name: "",
            description: "Subtitle Track",
            languageCode: "es",
            isEnabled: true
        )
        let named = PlayerViewStatePolicy.MediaTrackSnapshot(
            trackID: 8,
            name: "Forced",
            description: "Subtitle Track",
            languageCode: nil,
            isEnabled: false
        )

        let modelBacked = PlayerViewStatePolicy.ksSubtitleOptionFields(
            from: unnamed,
            modelName: "Spanish SDH",
            index: 0
        )
        let direct = PlayerViewStatePolicy.ksSubtitleOptionFields(
            from: named,
            modelName: nil,
            index: 1
        )

        #expect(modelBacked.id == "7")
        #expect(modelBacked.name == "Spanish SDH")
        #expect(modelBacked.language == "es")
        #expect(direct.id == "8")
        #expect(direct.name == "Forced")
        #expect(direct.language == nil)
        #expect(PlayerViewStatePolicy.shouldMarkSubtitlesEnabled(selectedKSSubtitleID: "7"))
        #expect(!PlayerViewStatePolicy.shouldMarkSubtitlesEnabled(selectedKSSubtitleID: nil))
    }

    @Test
    func scheduledKSTrackRefreshPolicyMatchesStreamAndCoordinatorBeforeRefreshingMenus() {
        #expect(PlayerViewStatePolicy.scheduledKSTrackRefreshDelaysMilliseconds() == [300, 1_200, 2_500])
        #expect(
            PlayerViewStatePolicy.shouldRunScheduledKSTrackRefresh(
                requestedStreamID: "stream-1",
                currentStreamID: "stream-1",
                hasCurrentCoordinator: true
            )
        )
        #expect(
            !PlayerViewStatePolicy.shouldRunScheduledKSTrackRefresh(
                requestedStreamID: "stream-1",
                currentStreamID: "stream-2",
                hasCurrentCoordinator: true
            )
        )
        #expect(
            !PlayerViewStatePolicy.shouldRunScheduledKSTrackRefresh(
                requestedStreamID: "stream-1",
                currentStreamID: "stream-1",
                hasCurrentCoordinator: false
            )
        )
    }

    @Test
    func autoplayRuntimePreflightAndMessagesKeepResolutionStatePredictable() {
        let nextEpisode = PlayerSessionRequest.NextEpisodeCandidate(
            episodeId: "show-s01e02",
            seasonNumber: 1,
            episodeNumber: 2,
            title: "The Next Signal"
        )

        #expect(
            PlayerViewStatePolicy.autoplayNextPreflight(
                isCancelled: true,
                nextEpisode: nextEpisode
            ) == .finishUnavailable
        )
        #expect(
            PlayerViewStatePolicy.autoplayNextPreflight(
                isCancelled: false,
                nextEpisode: nil
            ) == .finishUnavailable
        )
        #expect(
            PlayerViewStatePolicy.autoplayNextPreflight(
                isCancelled: false,
                nextEpisode: nextEpisode
            ) == .proceed(nextEpisode)
        )
        #expect(PlayerViewStatePolicy.autoplayNextLoadingMessage(for: nextEpisode) == "Loading The Next Signal...")
        let failure = PlayerViewStatePolicy.autoplayNextFailureCopy(
            for: nextEpisode, errorDescription: "No cached files"
        )
        #expect(failure.status == "Couldn't open The Next Signal. No cached files")
        #expect(failure.detail == "No cached files")
        #expect(PlayerViewStatePolicy.autoplayResolutionFinishOutcome(hasQueuedNextEpisode: false) == .succeeded)
        #expect(PlayerViewStatePolicy.autoplayResolutionFinishOutcome(hasQueuedNextEpisode: true) == .unavailable)
    }

    @Test
    func userVisiblePlaybackErrorsRedactSignedURLsAndTokens() {
        let nextEpisode = PlayerSessionRequest.NextEpisodeCandidate(
            episodeId: "show-s01e02",
            seasonNumber: 1,
            episodeNumber: 2,
            title: "The Next Signal"
        )

        #expect(
            PlayerViewStatePolicy.preparationFailureLine(
                kind: .avPlayer,
                errorDescription: "Invalid stream URL: https://cdn.example.com/movie.mkv?token=secret&sig=abc"
            ) == "Apple's player: Invalid stream URL: [redacted URL]"
        )
        #expect(
            PlayerViewStatePolicy.userVisibleErrorDescription(
                "Request failed: token=abc123 access_token=def456 Bearer redactionfixture"
            ) == "Request failed: token=[redacted] access_token=[redacted] Bearer [redacted]"
        )
        let failure = PlayerViewStatePolicy.autoplayNextFailureCopy(
            for: nextEpisode,
            errorDescription: "Refresh failed for https://cdn.example.com/next.mkv?signature=abc"
        )
        #expect(failure.status == "Couldn't open The Next Signal. Refresh failed for [redacted URL]")
        #expect(failure.detail == "Refresh failed for [redacted URL]")
        #expect(PlayerViewStatePolicy.userVisibleErrorDescription("   ") == "Playback failed.")
    }

    @Test
    func preparationRuntimeCopyAndRatesStayPremiumAndDefensive() {
        #expect(PlayerViewStatePolicy.currentTitle(mediaTitle: "Dune", streamFileName: "Dune.2160p.mkv") == "Dune")
        #expect(PlayerViewStatePolicy.currentTitle(mediaTitle: "  Dune  ", streamFileName: "Dune.2160p.mkv") == "Dune")
        #expect(PlayerViewStatePolicy.currentTitle(mediaTitle: "", streamFileName: "Dune.2160p.mkv") == "Dune.2160p.mkv")
        #expect(PlayerViewStatePolicy.currentTitle(mediaTitle: "   \n", streamFileName: "Dune.2160p.mkv") == "Dune.2160p.mkv")
        #expect(PlayerViewStatePolicy.currentTitle(mediaTitle: nil, streamFileName: "Dune.2160p.mkv") == "Dune.2160p.mkv")
        #expect(PlayerViewStatePolicy.preparationStartMessage() == "Checking this source…")
        #expect(PlayerViewStatePolicy.preparationAttemptMessage(for: .ksPlayer) == "Opening in VPStudio Player…")
        #expect(PlayerViewStatePolicy.preparationAttemptMessage(for: .avPlayer) == "Opening in Apple's player…")
        #expect(PlayerViewStatePolicy.preparationAttemptMessage(for: .avPlayer, adaptingNativeStream: true)
            == "Preparing this stream for Apple's player…")
        #expect(PlayerViewStatePolicy.preparationAttemptMessage(for: .ksPlayer, adaptingNativeStream: true)
            == "Opening in VPStudio Player…")
        #expect(PlayerViewStatePolicy.preparationResumeMessage(for: 65, using: .avPlayer) == "Apple's player is restoring 1:05…")
        #expect(PlayerViewStatePolicy.preparationResumeMessage(for: 65, using: .ksPlayer) == "VPStudio Player is restoring 1:05…")
        for invalid in [0, -1, .infinity, .nan] {
            #expect(PlayerViewStatePolicy.preparationResumeMessage(for: invalid, using: .avPlayer) == "Opening in Apple's player…")
        }
        #expect(PlayerViewStatePolicy.preparationSuccessMessage(for: .ksPlayer, didResume: false) == "Playing with VPStudio Player.")
        #expect(PlayerViewStatePolicy.preparationSuccessMessage(for: .avPlayer, didResume: true) == "Resumed with Apple's player.")
        #expect(PlayerViewStatePolicy.postStartProgressPendingMessage(for: .avPlayer) == "Apple's player is ready; waiting for playback to advance.")
        #expect(PlayerViewStatePolicy.acceptedStartupPlaybackState(currentTime: 0) == .buffering)
        #expect(PlayerViewStatePolicy.acceptedStartupPlaybackState(currentTime: 0.25) == .playing)
        #expect(PlayerViewStatePolicy.acceptedStartupPlaybackState(currentTime: 65, startupBaselineTime: 65) == .buffering)
        #expect(PlayerViewStatePolicy.acceptedStartupPlaybackState(currentTime: 65.25, startupBaselineTime: 65) == .playing)
        #expect(PlayerViewStatePolicy.playbackStartRate(-2) == 0.1)
        #expect(PlayerViewStatePolicy.playbackStartRate(0) == 0.1)
        #expect(PlayerViewStatePolicy.playbackStartRate(1.5) == 1.5)
        #expect(PlayerViewStatePolicy.playbackStartRate(.infinity) == 0.1)
        #expect(PlayerViewStatePolicy.playbackStartRate(.nan) == 0.1)
        #expect(
            PlayerViewStatePolicy.avPlayerStartupAction(
                automaticallyWaitsToMinimizeStalling: false
            ) == .playImmediately
        )
        #expect(
            PlayerViewStatePolicy.avPlayerStartupAction(
                automaticallyWaitsToMinimizeStalling: true
            ) == .playAfterMinimizingStalls
        )
        #expect(
            PlayerViewStatePolicy.preparationFailureLine(
                kind: .ksPlayer,
                errorDescription: "decoder failed"
            ) == "VPStudio Player: decoder failed"
        )
        #expect(
            PlayerViewStatePolicy.preparationFailureReason(failures: []) ==
            "No compatible player engine was available."
        )
        #expect(
            PlayerViewStatePolicy.preparationFailureReason(failures: ["VPStudio Player: failed", "AVPlayer: failed"]) ==
            "VPStudio Player: failed\nAVPlayer: failed"
        )
    }

    @Test
    func friendlyPlaybackFailureSummaryHidesEngineInternalsAndStaysActionable() {
        // FFmpeg / engine internals never reach the viewer.
        let ffmpeg = PlayerViewStatePolicy.playbackFailureCopy(
            failures: [
                "AVPlayer: You do not have permission to access the requested resource.",
                "VPStudio Player: VPStudio Player decode error: avformat can't open input"
            ]
        ).detail
        #expect(ffmpeg == "This source declined the connection. Try another stream.")
        #expect(!ffmpeg.lowercased().contains("avformat"))
        #expect(!ffmpeg.contains("VPStudio Player"))
        #expect(!ffmpeg.contains("AVPlayer"))

        #expect(
            PlayerViewStatePolicy.playbackFailureCopy(
                failures: ["VPStudio Player: avformat can't open input"]
            ).detail == "This stream couldn't be opened. Try another source."
        )
        #expect(
            PlayerViewStatePolicy.playbackFailureCopy(
                failures: ["AVPlayer: Operation timed out"]
            ).detail == "The stream took too long to respond. Check your connection, then retry or pick another source."
        )
        let torBoxStream = Self.stream(
            fileName: "Teach.You.a.Lesson.S01E06.2160p.x265.DVp5.mp4",
            quality: .uhd4k,
            debridService: DebridServiceType.torBox.rawValue
        )
        #expect(
            PlayerViewStatePolicy.playbackFailureCopy(
                failures: ["VPStudio Player: VPStudio Player timed out before playback started."],
                stream: torBoxStream
            ).detail == "The TorBox link connected but did not send video data. Retry once, then refresh the source or pick another stream."
        )
        #expect(
            PlayerViewStatePolicy.noProgressFailureMessage(for: torBoxStream) ==
            "The TorBox link connected but did not send video data. Retry once, then refresh the source or pick another stream."
        )
        #expect(
            PlayerViewStatePolicy.midPlaybackRebufferFailureMessage(for: torBoxStream) ==
            "The TorBox stream stalled while buffering. Retry once, then refresh the source or pick another stream."
        )
        let legacyTorBoxStream = Self.stream(
            fileName: "Teach.You.a.Lesson.S01E06.2160p.x265.DVp5.mp4",
            quality: .uhd4k,
            debridService: "TOR_BOX"
        )
        #expect(
            PlayerViewStatePolicy.noProgressFailureMessage(for: legacyTorBoxStream) ==
            "The TorBox link connected but did not send video data. Retry once, then refresh the source or pick another stream."
        )
        #expect(
            PlayerViewStatePolicy.noProgressFailureMessage(for: Self.stream(fileName: "Movie.mkv", quality: .hd1080p)) ==
            "Playback never advanced past 0:00. The source may be stalled; retry or try another stream."
        )
        #expect(
            PlayerViewStatePolicy.midPlaybackRebufferFailureMessage(for: Self.stream(fileName: "Movie.mkv", quality: .hd1080p)) ==
            "Playback stalled while buffering. Retry or try another stream."
        )
        #expect(
            PlayerViewStatePolicy.playbackFailureCopy(
                failures: ["VPStudio Player: server returned 404 not found"]
            ).detail == "This stream is no longer available. Refresh the link or try another source."
        )
        #expect(
            PlayerViewStatePolicy.playbackFailureCopy(
                failures: ["VPStudio Player: unsupported codec, decode error"]
            ).detail == "This stream couldn't be opened. Try another source."
        )
        // The headset kept the decoder: the engine's own text, through everything that cleans it for the screen.
        let withheld = PlayerViewErrorPresentationPolicy.displayMessage(for: NSError(
            domain: "VPStudio.NativeEngine", code: 1, userInfo: [NSLocalizedDescriptionKey: NativeEnginePlayer.decoderWithheld]))
        let words = PlayerViewStatePolicy.playbackFailureCopy(failures: [withheld])
        #expect(words.summary == "The picture didn’t come back.")
        #expect(words.detail.contains("Try Again") && !words.detail.contains("another source"))
        // The page opens such a film anew by itself. The opening ends at its own limit, or meets the stopped film with the
        // finished sentence. Neither may turn into a slow link or a copy that can't be decoded.
        for again in [NativeEnginePlayer.decoderWithheld, "VPStudio Player decode error: \(IndexerLogSanitizer.redactedMessage(words.detail))"] {
            let line = PlayerViewStatePolicy.preparationFailureLine(kind: .ksPlayer, errorDescription:
                PlayerViewErrorPresentationPolicy.displayMessage(for: PlayerEngineError.initializationFailed(.ksPlayer, again)))
            let shown = PlayerViewStatePolicy.playbackFailureCopy(failures: [line, "Apple's player: timed out before playback started."])
            #expect(shown.summary == words.summary && shown.detail == words.detail, "\(line): \(shown)")
        }
        #expect(
            PlayerViewStatePolicy.playbackFailureCopy(failures: []).detail
                == "This stream couldn't be played. Try another source."
        )
        #expect(
            PlayerViewStatePolicy.playbackFailureCopy(failures: ["  "]).detail
                == "This stream couldn't be played. Try another source."
        )
    }

    @Test
    func recoveryExplainsTheCauseWithoutPromisingAnUnavailableSourceOrPrintingTheRelease() {
        let examples = [
            ("403", "This source declined the connection."),
            ("timed out", "The source took too long to respond."),
            ("expired", "This link is no longer available."),
            ("unsupported", "This copy couldn’t be opened."),
            ("codec", "This device couldn’t decode the video."),
            ("offline", "Check your internet connection."),
            ("unknown", "This copy couldn’t be played.")
        ]
        for (failure, expected) in examples {
            let copy = PlayerViewStatePolicy.playbackFailureCopy(failures: [
                "AVPlayer: \(failure) https://example.invalid/movie?token=fixture-only"
            ])
            #expect(copy.summary == expected)
            #expect(!copy.detail.contains("example.invalid"))
            #expect(!copy.detail.contains("fixture-only"))
        }
        let stream = Self.stream(fileName: "Movie.mp4", quality: .hd1080p, debridService: "TOR_BOX")
        #expect(PlayerViewStatePolicy.playbackFailureCopy(failures: ["timeout"], stream: stream).summary
            == "TorBox connected but didn’t send any video.")
        #expect(PlayerViewStatePolicy.playbackFailureCopy(failures: []).summary == "This copy couldn’t be played.")
    }

    @Test
    func automaticSubtitlePreflightRequiresCurrentStreamAutoSearchKeyAndQuery() {
        let active = PlayerViewStatePolicy.autoSubtitlePreflight(
            requestedStreamID: "stream-1",
            currentStreamID: "stream-1",
            autoSearchEnabled: true,
            rawAPIKey: "  api-key  ",
            configuredLanguageSetting: "fr, en",
            systemPreferredLanguages: ["es-MX"],
            closedCaptioningEnabled: false,
            streamFileName: "Show.S01E02.1080p.mkv"
        )

        #expect(
            active == .download(
                PlayerViewStatePolicy.SubtitleLookupRequest(
                    apiKey: "api-key",
                    languages: ["fr", "en"],
                    query: "Show S01E02 1080p"
                )
            )
        )
        #expect(
            PlayerViewStatePolicy.autoSubtitlePreflight(
                requestedStreamID: "stream-1",
                currentStreamID: "stream-2",
                autoSearchEnabled: true,
                rawAPIKey: "api-key",
                configuredLanguageSetting: nil,
                systemPreferredLanguages: ["en-US"],
                closedCaptioningEnabled: true,
                streamFileName: "Show.mkv"
            ) == .skip
        )
        #expect(
            PlayerViewStatePolicy.autoSubtitlePreflight(
                requestedStreamID: "stream-1",
                currentStreamID: "stream-1",
                autoSearchEnabled: false,
                rawAPIKey: "api-key",
                configuredLanguageSetting: nil,
                systemPreferredLanguages: ["en-US"],
                closedCaptioningEnabled: true,
                streamFileName: "Show.mkv"
            ) == .skip
        )
        #expect(
            PlayerViewStatePolicy.autoSubtitlePreflight(
                requestedStreamID: "stream-1",
                currentStreamID: "stream-1",
                autoSearchEnabled: true,
                rawAPIKey: " ",
                configuredLanguageSetting: nil,
                systemPreferredLanguages: ["en-US"],
                closedCaptioningEnabled: true,
                streamFileName: "Show.mkv"
            ) == .skip
        )
        #expect(
            PlayerViewStatePolicy.autoSubtitlePreflight(
                requestedStreamID: "stream-1",
                currentStreamID: "stream-1",
                autoSearchEnabled: true,
                rawAPIKey: "api-key",
                configuredLanguageSetting: nil,
                systemPreferredLanguages: ["en-US"],
                closedCaptioningEnabled: true,
                streamFileName: "   "
            ) == .skip
        )
    }

    @Test
    func subtitleCatalogPreflightSeparatesMissingKeyEmptyQueryAndSearchRequest() {
        #expect(
            PlayerViewStatePolicy.subtitleCatalogPreflight(
                rawAPIKey: nil,
                configuredLanguageSetting: nil,
                systemPreferredLanguages: [],
                closedCaptioningEnabled: false,
                streamFileName: "Show.mkv"
            ) == .missingAPIKey(message: PlayerSubtitleServicePolicy.missingCatalogAPIKeyMessage)
        )
        #expect(
            PlayerViewStatePolicy.subtitleCatalogPreflight(
                rawAPIKey: "api-key",
                configuredLanguageSetting: nil,
                systemPreferredLanguages: [],
                closedCaptioningEnabled: false,
                streamFileName: "   "
            ) == .emptyQuery(message: PlayerSubtitleServicePolicy.emptyCatalogQueryMessage)
        )
        #expect(
            PlayerViewStatePolicy.subtitleCatalogPreflight(
                rawAPIKey: "api-key",
                configuredLanguageSetting: nil,
                systemPreferredLanguages: ["de-DE", "en-US"],
                closedCaptioningEnabled: true,
                streamFileName: "Movie.2160p.WEB-DL.mkv"
            ) == .search(
                PlayerViewStatePolicy.SubtitleLookupRequest(
                    apiKey: "api-key",
                    languages: ["de", "en"],
                    query: "Movie 2160p WEB-DL"
                )
            )
        )
    }

    @Test
    func subtitleDownloadPreflightProtectsStreamFormatKeyAndFileID() {
        let supported = Subtitle(
            id: "sub-1",
            language: "en",
            fileName: "movie.en.srt",
            url: "https://example.com/movie.en.srt",
            format: .srt,
            fileId: 42,
            rating: nil,
            downloadCount: nil,
            isHearingImpaired: false,
            source: "OpenSubtitles"
        )
        let unsupported = Subtitle(
            id: "sub-2",
            language: "en",
            fileName: "movie.en.txt",
            url: "https://example.com/movie.en.txt",
            format: .unknown,
            fileId: 43,
            rating: nil,
            downloadCount: nil,
            isHearingImpaired: false,
            source: "OpenSubtitles"
        )
        let missingFileID = Subtitle(
            id: "sub-3",
            language: "en",
            fileName: "movie.en.srt",
            url: "https://example.com/movie.en.srt",
            format: .srt,
            fileId: nil,
            rating: nil,
            downloadCount: nil,
            isHearingImpaired: false,
            source: "OpenSubtitles"
        )

        #expect(
            PlayerViewStatePolicy.subtitleDownloadPreflight(
                requestedStreamID: "stream-1",
                currentStreamID: "stream-2",
                subtitle: supported,
                rawAPIKey: "api-key"
            ) == .skip
        )
        #expect(
            PlayerViewStatePolicy.subtitleDownloadPreflight(
                requestedStreamID: "stream-1",
                currentStreamID: "stream-1",
                subtitle: missingFileID,
                rawAPIKey: "api-key"
            ) == .skip
        )
        #expect(
            PlayerViewStatePolicy.subtitleDownloadPreflight(
                requestedStreamID: "stream-1",
                currentStreamID: "stream-1",
                subtitle: unsupported,
                rawAPIKey: "api-key"
            ) == .unsupported(message: PlayerSubtitleServicePolicy.unsupportedSubtitleMessage)
        )
        #expect(
            PlayerViewStatePolicy.subtitleDownloadPreflight(
                requestedStreamID: "stream-1",
                currentStreamID: "stream-1",
                subtitle: supported,
                rawAPIKey: nil
            ) == .missingAPIKey(message: PlayerSubtitleServicePolicy.missingDownloadAPIKeyMessage)
        )
        #expect(
            PlayerViewStatePolicy.subtitleDownloadPreflight(
                requestedStreamID: "stream-1",
                currentStreamID: "stream-1",
                subtitle: supported,
                rawAPIKey: "  api-key  "
            ) == .download(apiKey: "api-key", fileID: 42)
        )
    }

    private static func stream(
        fileName: String,
        quality: VideoQuality,
        debridService: String = "realdebrid"
    ) -> StreamInfo {
        StreamInfo(
            streamURL: URL(string: "https://example.com/\(fileName)")!,
            quality: quality,
            codec: .h264,
            audio: .aac,
            source: .webDL,
            hdr: .sdr,
            fileName: fileName,
            sizeBytes: 100,
            debridService: debridService
        )
    }
}

private final class FakeMediaPlayerTrack: VPPlaybackTrack {
    let trackID: Int32
    let name: String
    let languageCode: String?
    let mediaType: AVMediaType = .audio
    var isEnabled: Bool
    let isImageSubtitle = false
    let sourceChannelCount: Int? = nil
    let description: String

    init(
        trackID: Int32,
        name: String,
        description: String,
        languageCode: String?,
        isEnabled: Bool
    ) {
        self.trackID = trackID
        self.name = name
        self.description = description
        self.languageCode = languageCode
        self.isEnabled = isEnabled
    }
}
