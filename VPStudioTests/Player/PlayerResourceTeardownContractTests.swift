import Foundation
import Testing
@testable import VPStudio

@Suite("Player Resource Teardown Contracts")
struct PlayerResourceTeardownContractTests {
    @Test
    func avPlayerSurfaceViewClearsPlayerOnDismantle() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/AVPlayerSurfaceView.swift")
        #expect(source.contains("static func dismantleNSView"))
        #expect(source.contains("static func dismantleUIView"))
        #expect(source.contains("nsView.dismantleSurface()"))
        #expect(source.contains("uiView.dismantleSurface()"))
        #expect(source.contains("player = nil"))
        #expect(source.contains("playerLayer.player = nil"))
        #expect(source.contains("readinessObservation?.invalidate()"))
        #expect(!source.contains("static func dismantleUIViewController"))
        #expect(!source.contains("AVPlayerViewController"))
    }

    @Test
    func playerViewScopesSurfaceReadinessAndInjectsItIntoAVStartup() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")

        #expect(source.contains("@State private var avPlayerSurfaceReadinessPlayerID: ObjectIdentifier?"))
        #expect(source.contains("avPlayerSurfaceReadinessPlayerID == ObjectIdentifier(player)"))
        #expect(source.contains("onReadyForDisplayChanged: { observedPlayer, isReady in"))
        #expect(source.contains("isMountedSurfaceReady: {"))
        #expect(source.contains("isAVPlayerSurfaceReadyForDisplay = false"))
        #expect(source.contains("avPlayerSurfaceReadinessPlayerID = nil"))
    }

    @Test
    func apmpRendererClearsDisplayLayerOnDismantle() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/APMPRendererView.swift")
        #expect(source.contains("static func dismantleUIView"))
        #expect(source.contains("func clearDisplayLayer()"))
        #expect(source.contains("hostedLayer?.sampleBufferRenderer.flush()"))
        #expect(source.contains("hostedLayer?.removeFromSuperlayer()"))
        #expect(source.contains("isolated deinit"))
    }

    @Test
    func headTrackerCancelsPollTaskInDeinit() throws {
        let source = try contents(of: "VPStudio/Services/Player/Immersive/HeadTracker.swift")
        #expect(source.contains("deinit"))
        #expect(source.contains("pollTask?.cancel()"))
    }

    @Test
    func apmpInjectorRunsFullStopPathInDeinit() throws {
        let source = try contents(of: "VPStudio/Services/Player/Immersive/APMPInjector.swift")
        #expect(source.contains("deinit"))
        #expect(source.contains("stop()"))
    }

    @Test
    func playerViewChecksCancellationDuringAsyncEnginePreparation() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        #expect(source.contains("let prepared = try await ksPlayerEngine.prepare("))
        #expect(source.contains("stream: stream, audioPreference: titlePlaybackPreferences.audio,"))
        #expect(source.contains("preferredAudioLanguages: playbackTrackLanguageDefaults.audio,"))
        #expect(source.contains("initialSubtitle: KSInitialSubtitleSelection(track: titlePlaybackPreferences.subtitle,"))
        #expect(source.contains("isOff: titlePlaybackPreferences.subtitlesOff == true)\n                    )\n                    try Task.checkCancellation()"))
        #expect(source.contains("let prepared: PreparedPlaybackSession"))
        #expect(source.contains("if let prepareAVPlayerSessionOverride {"))
        #expect(source.contains("prepared = try await prepareAVPlayerSessionOverride(stream)"))
        #expect(source.contains("prepared = try await avPlayerEngine.prepare(stream: stream)"))
        #expect(source.contains("}\n                    try Task.checkCancellation()"))
        #expect(source.contains("catch is CancellationError"))
        #expect(source.contains("guard Self.preparePlaybackShouldRun("))
        #expect(source.contains("cleanupPlayback(clearSession: false, resetPlaybackIntent: false)"))
        #expect(source.contains("@State private var preparePlaybackTask: Task<Void, Never>?"))
        #expect(source.contains("@State private var activePreparePlaybackID: UUID?"))
        #expect(source.contains("activePreparePlaybackID = preparationID"))
        #expect(source.contains("preparePlaybackTask?.cancel()"))
        #expect(source.contains("startPlaybackPreparation(for: currentStream)\n            await preparePlaybackTask?.value"))
        let schedulerBody = try functionBody(named: "startPlaybackPreparation", in: source)
        #expect(containsIgnoringWhitespace(
            schedulerBody,
            """
            preparePlaybackTask = Task {
                await preparePlayback(
                    for: stream,
                    preparationID: preparationID,
                    recoveryContext: recoveryContext,
                    retainedPlaybackMode: retainedPlaybackMode,
                    stagedExpandedCandidate: stagedExpandedCandidate
                )
                #if os(visionOS)
                if let theaterHandoff, pendingAppleTheaterHandoff == theaterHandoff,
                   !Task.isCancelled, acceptsPlayerLifecycleCallbacks, currentStream.id == theaterHandoff.streamID {
                    await completeAppleTheaterHandoff(theaterHandoff)
                } else if !Task.isCancelled, theaterHandoff == nil, !keepsExpandedAVPlayer,
                          currentStream.id == stream.id, playbackState == .failed, !hasPlayedOnce,
                          isPlaybackRequestedByUser, !startsPaused, !disablesAutomaticTasks,
                          !startupResumeCheckpointUnavailable, currentSourcePositionRecovery == nil,
                          !nativeApplePlayer.isPresented, !nativeApplePlayer.isTransitioning,
                          currentSourceRecoveryMode == .apple, startupFailureActionScope != nil,
                          (failedSourceAttempts[.apple]?.sourceIDs.count ?? 0) < AutomaticPlaybackSourceBudget.maximumAttempts - 1 {
                    if hasNextStream { requestPlayerSourceSelection(nil) }
                    else { tryOpeningReserve() }
                }
                #endif
            }
            """
        ))
        #expect(source.contains("static func preparePlaybackShouldRun(requestedPreparationID: UUID, activePreparationID: UUID?) -> Bool"))
        #expect(source.contains("guard await waitForPlayerSceneAttachmentIfNeeded(preparationID: preparationID)"))
        #expect(source.contains("private func waitForPlayerSceneAttachmentIfNeeded(preparationID: UUID) async -> Bool"))
        #expect(source.contains("PlayerLifecyclePolicy.playerSceneAttachmentWaitAttempts"))
    }

    @Test
    func playerViewAssignsNewPreparationIDBeforeCancellingPreviousTask() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        let taskBody = try functionBody(named: "startPlaybackPreparation", in: source)
        let assignRange = try requiredRange(of: "activePreparePlaybackID = preparationID", in: taskBody)
        let cancelRange = try requiredRange(of: "preparePlaybackTask?.cancel()", in: taskBody)
        #expect(assignRange.lowerBound < cancelRange.lowerBound)
    }

    @Test
    func playerViewCancelsSubtitleDownloadTasksAndGuardsStreamMutation() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        #expect(source.contains("@State private var subtitleDownloadTask: Task<Void, Never>?"))
        #expect(source.contains("@State private var subtitleCatalogTask: Task<Void, Never>?"))
        #expect(source.contains("@State private var initialPlayerStateTask: Task<Void, Never>?"))
        #expect(source.contains("initialPlayerStateTask?.cancel()"))
        #expect(source.contains("initialPlayerStateTask = Task { await loadInitialPlayerState() }"))
        #expect(source.contains("subtitleCatalogTask?.cancel()"))
        #expect(source.contains("subtitleCatalogTask = nil"))
        // Subtitle catalog refresh may be inlined or a named helper
        let hasSubtitleRefresh = source.contains("scheduleSubtitleCatalogRefresh") ||
            source.contains("refreshSubtitleCatalog(for:")
        #expect(hasSubtitleRefresh)
        #expect(source.contains("subtitleDownloadTask?.cancel()"))
        #expect(source.contains("subtitleDownloadTask = nil"))
        #expect(source.contains("nonisolated static func subtitleMutationShouldRun(requestedStreamID: String, currentStreamID: String?) -> Bool"))
        #expect(source.contains("currentStreamID == requestedStreamID"))
        #expect(source.contains("Self.subtitleMutationShouldRun("))
        #expect(source.contains("requestedStreamID: stream.id"))
        #expect(source.contains("requestedStreamID: streamID"))
    }

    @Test
    func playerViewEnvironmentReloadNotificationRespectsDisabledAutomaticTasks() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        let notificationBody = try section(
            from: ".onReceive(NotificationCenter.default.publisher(for: .environmentsDidChange))",
            to: ".onChange(of: appState.activePlayerSession?.id)",
            in: source
        )

        #expect(notificationBody.contains("guard !disablesAutomaticTasks else { return }"))
        #expect(notificationBody.contains("environmentAssetsTask?.cancel()"))
        #expect(notificationBody.contains("environmentAssetsTask = Task { await loadEnvironmentAssets() }"))
    }

    @Test
    func playerViewResetsSubtitleModeAcrossStreamTransitionsAndRefreshesKeyedSubtitleServices() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        #expect(source.contains("subtitleSelectionMode = .automaticPreferred"))
        #expect(source.contains("if let existing = subtitleService, subtitleServiceAPIKey == apiKey"))
        #expect(source.contains("subtitleServiceAPIKey = apiKey"))
        #expect(source.contains("preferredLanguageCodes("))
        #expect(source.contains("PlayerTitlePreferences.Track.preferredIndex(in: candidates.map(\\.track),"))
    }

    @Test
    func playerViewAppliesEngineAudioSelectionsInsteadOfOnlyMutatingState() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        #expect(source.contains("refreshKSAudioTracks(from: coordinator)"))
        #expect(source.contains("private func selectEngineAudio("))
        #expect(source.contains("player.selectAudio(mediaTrack.id)"))
        #expect(source.contains("selectEngineAudio(track, choice: choice)"))
    }

    @Test
    func playerViewClosePlayerCancelsTrackedLoadingTasksAndDismissesWindowBeforeImmersiveTeardown() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        let closePlayerBody = try functionBody(named: "closePlayer", in: source)
        let cleanupRange = try requiredRange(of: "cleanupPlayback(clearSession: true)", in: closePlayerBody)
        let transientUIResetRange = try requiredRange(of: "resetTransientPlayerUIForClose(", in: closePlayerBody)
        #expect(transientUIResetRange.lowerBound < cleanupRange.lowerBound)

        for taskName in [
            "initialPlayerStateTask",
            "preparePlaybackTask",
            "subtitleCatalogTask",
            "subtitleDownloadTask",
            "autoPlayNextCountdownTask",
            "autoPlayNextResolveTask"
        ] {
            let cancelRange = try requiredRange(of: "\(taskName)?.cancel()", in: closePlayerBody)
            let clearRange = try requiredRange(of: "\(taskName) = nil", in: closePlayerBody)

            #expect(cancelRange.lowerBound < clearRange.lowerBound)
            #expect(cancelRange.lowerBound < cleanupRange.lowerBound)
            #expect(clearRange.lowerBound < cleanupRange.lowerBound)
        }
        let statusObservationCancelRange = try requiredRange(
            of: "cancelAVPlayerStatusObservationIfNeeded()",
            in: closePlayerBody
        )
        #expect(statusObservationCancelRange.lowerBound < cleanupRange.lowerBound)

        let visionOSBranch = try section(
            from: "#if os(visionOS)",
            to: "#elseif os(macOS)",
            in: closePlayerBody
        )

        #expect(containsIgnoringWhitespace(
            visionOSBranch,
            "if PlayerLifecyclePolicy.closesDedicatedPlayerWindowOnBack { dismissDedicatedPlayerWindow() } if PlayerLifecyclePolicy.dismissesCurrentPresentationOnBack { dismiss() }"
        ))

        let dismissWindowRange = try requiredRange(
            of: "if PlayerLifecyclePolicy.closesDedicatedPlayerWindowOnBack",
            in: visionOSBranch
        )
        let dismissPresentationRange = try requiredRange(
            of: "if PlayerLifecyclePolicy.dismissesCurrentPresentationOnBack",
            in: visionOSBranch
        )
        let immersiveDismissScheduleRange = try requiredRange(
            of: "scheduleImmersiveDismiss(reason: .playerClosed, restoresMainWindow: true)",
            in: visionOSBranch
        )

        #expect(dismissWindowRange.lowerBound < dismissPresentationRange.lowerBound)
        #expect(dismissPresentationRange.lowerBound < immersiveDismissScheduleRange.lowerBound)
    }

    @Test
    func playerViewScopesActiveSessionChangesToCurrentOrStaleClosePath() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        let observerSection = try section(
            from: ".onChange(of: appState.activePlayerSession?.id)",
            to: "#if os(visionOS)",
            in: source
        )

        #expect(observerSection.contains("PlayerViewStatePolicy.activeSessionChangeAction"))
        #expect(observerSection.contains("case .keepOpen:"))
        #expect(observerSection.contains("case .closeCurrentSession:"))
        #expect(observerSection.contains("closePlayer(requiresImmediateClose: true)"))
        #expect(observerSection.contains("case .closeStaleScene:"))
        #expect(observerSection.contains("closeStalePlayerSceneForActiveSessionChange()"))
    }

    @Test
    func stalePlayerSceneCloseDoesNotUseGenericPlayerWindowDismissOrRestoreEnvironment() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        let staleCloseBody = try functionBody(
            named: "closeStalePlayerSceneForActiveSessionChange",
            in: source
        )
        let scopedCleanupRange = try requiredRange(
            of: "cleanupPlayback(clearSession: false, resetSharedEngineState: false)",
            in: staleCloseBody
        )
        let transientUIResetRange = try requiredRange(of: "resetTransientPlayerUIForClose()", in: staleCloseBody)
        #expect(transientUIResetRange.lowerBound < scopedCleanupRange.lowerBound)
        // The re-entrancy guard at the top of the function may dismiss the (already
        // cleaned-up) scene again without re-running cleanup, so assert the ordering on
        // the first-close path: scoped cleanup runs before the dismissal that follows it.
        let afterScopedCleanup = String(staleCloseBody[scopedCleanupRange.upperBound..<staleCloseBody.endIndex])

        #expect(staleCloseBody.contains("didCloseStalePlayerScene = true"))
        #expect(staleCloseBody.contains("didInitiateClose = true"))
        #expect(staleCloseBody.contains("cancelAVPlayerStatusObservationIfNeeded()"))
        #expect(!staleCloseBody.contains("engine.resetSessionState("))
        #expect(afterScopedCleanup.contains("dismissCurrentPlayerSceneOnly()"))
        #expect(!staleCloseBody.contains("scheduleImmersiveDismiss"))
        #expect(!staleCloseBody.contains("scheduleMainWindowRestoreIfNeeded"))

        let currentSceneDismissBody = try functionBody(named: "dismissCurrentPlayerSceneOnly", in: source)
        #expect(currentSceneDismissBody.contains("dismissWindow(id: \"player\", value: sessionRequest)"))
        #expect(currentSceneDismissBody.contains("dismiss()"))
        #expect(!currentSceneDismissBody.contains("dismissWindow(id: \"player\")"))
    }

    @Test
    func deferredCleanupScopesSharedEngineAndRendererResetToSessionOwner() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        let cleanupBody = try functionBody(named: "cleanupPlayback", in: source)

        #expect(cleanupBody.contains(
            "let resetsSharedEngineState = resetSharedEngineState && canMutateSharedPlayerState"
        ))
        #expect(cleanupBody.contains("if resetsSharedEngineState {\n            appState.activeVideoRenderer = nil"))
        #expect(cleanupBody.contains("if resetsSharedEngineState {\n            engine.resetSessionState(loadedSubtitleOwner: clearSession ? nil : loadedSubtitleOwner)"))
        #expect(cleanupBody.contains("resetSharedEngineState: resetsSharedEngineState && clearSession"))

        let staleCloseBody = try functionBody(
            named: "closeStalePlayerSceneForActiveSessionChange",
            in: source
        )
        #expect(staleCloseBody.contains("if canMutateSharedPlayerState"))
    }

    @Test
    func playerViewOnDisappearCancelsTrackedTasksBeforeCleanup() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        let onDisappearSection = try section(
            from: ".onDisappear {",
            to: "RuntimeMemoryDiagnostics.capture(",
            in: source
        )
        let cleanupRange = try requiredRange(
            of: "resetSharedEngineState: !didCloseStalePlayerScene",
            in: onDisappearSection
        )

        for taskName in [
            "initialPlayerStateTask",
            "preparePlaybackTask",
            "subtitleCatalogTask",
            "subtitleDownloadTask",
            "autoPlayNextCountdownTask",
            "autoPlayNextResolveTask"
        ] {
            let cancelRange = try requiredRange(of: "\(taskName)?.cancel()", in: onDisappearSection)
            #expect(cancelRange.lowerBound < cleanupRange.lowerBound)
        }
    }

    @Test
    func playerViewShowsCancellableCircularCountdownBeforeAutoPlayingNextEpisode() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        let promptSource = try contents(of: "VPStudio/Views/Windows/Player/PlayerAutoPlayNextPromptView.swift")
        #expect(source.contains("enum PlayerAutoplayNextPolicy"))
        #expect(source.contains("private var autoPlayNextOverlay"))
        #expect(source.contains("PlayerAutoPlayNextPromptView("))
        #expect(promptSource.contains("struct PlayerAutoPlayCountdownRing"))
        #expect(promptSource.contains("Circle()\n                .trim(from: 0, to: CGFloat(progress))"))
        #expect(promptSource.contains("Button(action: onPlayNow)"))
        #expect(promptSource.contains("Button(action: onCancel)"))
        #expect(source.contains("@State private var autoPlayNextCountdownTask: Task<Void, Never>?"))
        #expect(source.contains("@State private var autoPlayNextResolveTask: Task<Void, Never>?"))
        #expect(source.contains("private func cancelAutoPlayNextCountdown()"))
        #expect(source.contains("private func playNextEpisodeNow()"))
        #expect(source.contains("scheduleAutoPlayNextCountdownIfNeeded()"))
        #expect(source.contains("resetAutoPlayNextStateForStreamTransition()"))
    }

    @Test
    func playerViewLoadInitialStateBailsOutWhenCancelledBeforeSideEffects() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        let loadInitialBody = try functionBody(named: "loadInitialPlayerState", in: source)

        let initialCancellationRange = try requiredRange(
            of: "guard !Task.isCancelled, acceptsPlayerLifecycleCallbacks else { return }",
            in: loadInitialBody
        )
        let environmentIntentRange = try requiredRange(
            of: "environmentAutoOpenIntent.queue()",
            in: loadInitialBody
        )
        let streamQueueRange = try requiredRange(
            of: "await PlayerSessionRouting.rankOwnedQueue(sourceSnapshot, live:",
            in: loadInitialBody
        )
        #expect(initialCancellationRange.lowerBound < environmentIntentRange.lowerBound)
        #expect(environmentIntentRange.lowerBound < streamQueueRange.lowerBound)
        #expect(!loadInitialBody.contains("availableStreams"))
        #expect(loadInitialBody.contains("return sourceQueueSnapshot()"))
        #expect(loadInitialBody.contains("streamQueue = ranked"))
        let loadEnvironmentRange = try requiredRange(of: "await loadEnvironmentAssets()", in: loadInitialBody)
        let loadPrivacyRange = try requiredRange(of: "await loadPrivacyPreferences()", in: loadInitialBody)
        let afterPrivacyBody = String(loadInitialBody[loadPrivacyRange.upperBound..<loadInitialBody.endIndex])
        let postPrivacyCancellationRange = try requiredRange(
            of: "guard !Task.isCancelled, acceptsPlayerLifecycleCallbacks else { return }",
            in: afterPrivacyBody
        )
        let progressAfterPrivacyRange = try requiredRange(of: "startProgressPersistence()", in: afterPrivacyBody)
        #expect(loadEnvironmentRange.lowerBound < loadPrivacyRange.lowerBound)
        #expect(postPrivacyCancellationRange.lowerBound < progressAfterPrivacyRange.lowerBound)
        #expect(containsIgnoringWhitespace(
            loadInitialBody,
            "await loadSubtitleAppearance() guard !Task.isCancelled, acceptsPlayerLifecycleCallbacks else { return } scheduleControlsHide()"
        ))
        let switchStream = try functionBody(named: "switchToStream", in: source)
        #expect(!switchStream.contains("scheduleSubtitleCatalogRefresh("))
        // The full catalog is on demand. Only automatic selection can make a
        // provider request after an engine reports startup success.
        #expect(!loadInitialBody.contains("refreshSubtitleCatalog("))
        #expect(!loadInitialBody.contains("autoLoadSubtitlesIfEnabled"))
    }

    @Test
    func playerViewGuestModeSuppressesPlaybackTrackingEntryPoints() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")

        for functionName in ["scrobbleStart", "scrobblePause", "scrobbleResume", "scrobbleStop"] {
            let body = try functionBody(named: functionName, in: source)
            #expect(body.contains("enqueueScrobbleOperation"))
            #expect(body.contains("PlayerViewPolicy.scrobbleSyncID(mediaId: mediaId, imdbId: imdbId, tmdbId: tmdbId)"))
            #expect(!body.contains("PlayerViewPolicy.scrobbleIMDbID"))
        }
        let remote = try functionBody(named: "enqueueScrobbleOperation", in: source)
        #expect(remote.contains("let authority = playbackTrackingAuthority"))
        let drain = try requiredRange(of: "await previousTask?.value", in: remote)
        let confirm = try requiredRange(of: "await readPlaybackTrackingAuthority() == authority", in: remote)
        let send = try requiredRange(of: "await operation()", in: remote)
        #expect(drain.lowerBound < confirm.lowerBound && confirm.lowerBound < send.lowerBound)

        let persistBody = try functionBody(named: "persistCurrentWatchProgress", in: source)
        #expect(persistBody.contains("guard playbackScope.tracksLocalViewing, !guestModeEnabled, !appState.isResettingAllData,"))
        #expect(persistBody.contains("let trackingAuthority = playbackTrackingAuthority else { return nil }"))
        #expect(persistBody.contains("trackingAuthority: trackingAuthority"))

        let periodicBody = try functionBody(named: "startProgressPersistence", in: source)
        #expect(periodicBody.contains("let checkpoint = persistCurrentWatchProgress()"))
        #expect(periodicBody.contains("await checkpoint?.value"))

        let captureBody = try functionBody(named: "captureLastFrameIfDue", in: source)
        #expect(captureBody.contains("let authority = playbackTrackingAuthority,"))
        #expect(captureBody.components(separatedBy: "await readPlaybackTrackingAuthority() == authority").count == 3)

        let privacyBody = try functionBody(named: "readPlaybackTrackingAuthority", in: source)
        #expect(privacyBody.contains("try? await appState.database.playbackTrackingAuthority()"))
        #expect(privacyBody.contains("return Task.isCancelled ? nil : authority"))
    }

    @Test
    func playerViewCompletionLatchCommitsOnlyAfterDatabasePersistenceSucceeds() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")

        let body = try functionBody(named: "persistCurrentWatchProgress", in: source)
        #expect(body.contains("guard !didPersistCompletion, !isPersistingCompletion else { return nil }"))
        #expect(body.contains("isPersistingCompletion = true"))
        #expect(body.contains("defer {"))
        #expect(body.contains("isPersistingCompletion = false"))
        let saveRange = try requiredRange(of: "try await database.saveWatchHistory(history, catalogEpisode: catalogEpisode,", in: body)
        let commitBody = String(body[saveRange.upperBound..<body.endIndex])
        #expect(commitBody.contains("nextEpisode: discoverNextEpisode, trackingAuthority: trackingAuthority)"))
        #expect(commitBody.contains("if persistsCompletion, completionPersistenceSessionID == completionSessionID"))
        #expect(commitBody.contains("didPersistCompletion = true"))
        #expect(!String(body[..<saveRange.lowerBound]).contains("didPersistCompletion = true"))
    }

    @Test
    func aVerifiedSuccessorAndStoredCompletionCanMeetInEitherOrder() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        let completion = try functionBody(named: "persistCurrentWatchProgress", in: source)
        let lookup = try functionBody(named: "loadFollowingEpisode", in: source)
        let attach = try functionBody(named: "persistLateDiscoverSuccessorIfReady", in: source)
        let slot = try requiredRange(of: "pendingDiscoverCompletion = pending", in: completion)
        let save = try requiredRange(of: "try await database.saveWatchHistory(history", in: completion)
        let receipt = try requiredRange(of: "pending.receipt = .init(history: stored", in: completion)
        #expect(slot.upperBound < save.lowerBound && save.upperBound < receipt.lowerBound)
        #expect(completion.contains("persistLateDiscoverSuccessorIfReady(advance: discoverNextEpisode)"))
        #expect(completion.contains("persistLateDiscoverSuccessorIfReady()"))
        let publish = try requiredRange(of: "queuedNextEpisode = next", in: lookup)
        let commit = try requiredRange(of: "persistLateDiscoverSuccessorIfReady()", in: lookup)
        #expect(publish.lowerBound < commit.lowerBound)
        #expect(attach.contains("receipt.belongs(to: completionPersistenceSessionID, episode: activeEpisodeId"))
        let enqueue = try requiredRange(of: "appState.playbackCheckpointQueue.enqueue { [completionPersistenceSessionID, activeEpisodeId]", in: attach)
        let consume = try requiredRange(of: "let receipt = pending.receipt", in: attach)
        #expect(enqueue.upperBound < consume.lowerBound)
        #expect(attach.contains("gate.withPermit(generation: receipt.dataGeneration)"))
        #expect(attach.contains("attachLateDiscoverEpisodeContinuation(to: receipt.history"))
        #expect(!attach.contains("saveWatchHistory") && !attach.contains("scheduleTraktSyncAfterLocalMutation"))
    }

    @Test
    func playerViewRejectsRetiredClocksAndThumbnailsDuringPreparation() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        let start = try functionBody(named: "startPlaybackPreparation", in: source)
        let invalidation = try requiredRange(of: "preparedCheckpointIdentity = nil", in: start)
        let launch = try requiredRange(of: "preparePlaybackTask = Task {", in: start)
        #expect(invalidation.lowerBound < launch.lowerBound)

        let prepare = try functionBody(named: "preparePlayback", in: source)
        let resetClock = try requiredRange(of: "hasPlayedOnce = false", in: prepare)
        let bind = try requiredRange(of: "preparedCheckpointIdentity = PlaybackCheckpointIdentity(", in: prepare)
        #expect(resetClock.lowerBound < bind.lowerBound)

        let periodic = try functionBody(named: "startProgressPersistence", in: source)
        let identity = try requiredRange(of: "guard let identity = playbackCheckpointIdentity", in: periodic)
        let enqueue = try requiredRange(of: "let checkpoint = persistCurrentWatchProgress()", in: periodic)
        let capture = try requiredRange(of: "resumeFrameCapture.start", in: periodic)
        let wait = try requiredRange(of: "await checkpoint?.value", in: periodic)
        #expect(identity.upperBound < enqueue.lowerBound && enqueue.upperBound < capture.lowerBound)
        #expect(capture.upperBound < wait.lowerBound)
        #expect(!periodic.contains("await resumeFrameCapture"))

        let thumbnail = try functionBody(named: "captureLastFrameIfDue", in: source)
        let decode = try requiredRange(of: "await FrameCaptureService.captureAVPlayerFrameJPEG", in: thumbnail)
        let bridge = try requiredRange(of: "monitor.resumeArtwork(at: item.currentTime(), bounds: bounds)", in: thumbnail)
        let localOnly = try requiredRange(of: "guard currentStream.streamURL.isFileURL else { return }", in: thumbnail)
        let reserve = try requiredRange(of: "lastFrameCaptureAt = now", in: thumbnail)
        let store = try requiredRange(of: "staged.publish()", in: thumbnail)
        #expect(localOnly.upperBound < reserve.lowerBound && reserve.upperBound < bridge.lowerBound)
        #expect(bridge.upperBound < decode.lowerBound)
        #expect(thumbnail.contains("monitor.monitorsCurrentItem(of: avPlayer)"))
        #expect(thumbnail.contains("engine.allowsFlatVideoPreviews && avPlayer?.currentItem === nativeItem"))
        #expect(thumbnail.contains("FrameCaptureService.encodeResumeJPEG(image)"))
        #expect(thumbnail[decode.upperBound..<store.lowerBound].contains("guard let data = jpeg"))
        #expect(thumbnail.contains("playbackCheckpointIdentity == identity"))
        #expect(thumbnail.contains("foregroundPositionRevision == revision"))
        #expect(thumbnail.contains("!hasUnsettledSeekForAutomaticNext"))
        #expect(thumbnail[decode.upperBound..<store.lowerBound].contains("defer { staged.discard() }"))
        #expect(thumbnail[decode.upperBound..<store.lowerBound].contains("playbackTrackingAuthority == authority, ownsPicture()"))
    }

    @Test
    func playerViewQueuesScrobbleTransitionsWithoutCancellingThePriorLifecycleStep() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        let queueBody = try functionBody(named: "enqueueScrobbleOperation", in: source)

        #expect(queueBody.contains("let previousTask = scrobbleTask"))
        #expect(queueBody.contains("await withTaskCancellationHandler"))
        #expect(queueBody.contains("await previousTask?.value"))
        #expect(queueBody.contains("previousTask?.cancel()"))

        for functionName in ["scrobbleStart", "scrobblePause", "scrobbleResume", "scrobbleStop"] {
            let body = try functionBody(named: functionName, in: source)
            #expect(body.contains("enqueueScrobbleOperation"))
            #expect(!body.contains("scrobbleTask?.cancel()"))
        }

        let resetBody = try functionBody(named: "closePlayerForDataReset", in: source)
        #expect(resetBody.contains("scrobbleTask?.cancel()"))
    }

    @Test
    func playerViewBindsPlayPauseIconToControlPresentationMapper() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        #expect(source.contains("private var playPausePresentation: PlayerControlPresentation"))
        #expect(source.contains("PlayerControlPresentationMapper.playPause("))
        #expect(source.contains("playbackState: playbackState"))
        #expect(source.contains("isCurrentlyPlaying: isCurrentlyPlaying"))
        #expect(source.contains("Image(systemName: playPausePresentation.symbolName)"))
        #expect(source.contains(".accessibilityLabel(PlayerDockText.text(playPausePresentation.label, dockLanguage))"))
        #expect(source.contains(".accessibilityValue(PlayerDockText.text(playPausePresentation.accessibilityValue, dockLanguage))"))
    }

    @Test
    func playerViewUsesEnginePlaybackStateForPlayPauseIcon() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        let body = try section(
            from: "private var isCurrentlyPlaying: Bool {",
            to: "private var currentSubtitleSelectionIsOff: Bool {",
            in: source
        )

        #expect(body.contains("engine.isPlaying"))
        #expect(!body.contains("playbackSession?.isPlaying"))
        #expect(!body.contains("avPlayer?.timeControlStatus"))
    }

    @Test
    func playerViewSeedsAndResetsSessionTitleState() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        let policySource = try contents(of: "VPStudio/Views/Windows/Player/PlayerViewStatePolicy.swift")
        #expect(source.contains("engine.currentTitle = resolvedPlaybackTitle"))
        #expect(source.contains("engine.currentTitle = PlayerEpisodeDisplayPolicy.playbackTitle("))
        #expect(source.contains("episodeDisplayTitle: activeEpisodeDisplayTitle"))
        #expect(source.contains("_activeEpisodeDisplayTitle = State(initialValue: sessionRequest?.episodeDisplayTitle)"))
        #expect(source.contains("mediaTitle: activeMediaTitle"))
        #expect(source.contains("streamFileName: stream.fileName"))
        #expect(source.contains("private var resolvedMediaTitle: String"))
        #expect(source.contains("private func resolvedMediaTitleFrom(activeMediaTitle: String?, streamFileName: String) -> String"))
        #expect(!source.contains("activeMediaTitle ?? currentStream.fileName"))
        #expect(policySource.contains("static func currentTitle(mediaTitle: String?, streamFileName: String) -> String"))
        #expect(source.contains("engine.resetSessionState(loadedSubtitleOwner: clearSession ? nil : loadedSubtitleOwner)"))
        #expect(source.contains("Text(resolvedMediaTitle)"))
        #expect(containsIgnoringWhitespace(
            source,
            "engine.updateStereoMode(from: stream.fileName, codecHint: stream.codec.rawValue)"
        ))
    }

    @Test
    func playerViewBindsAutoHidePolicyToDynamicControlLockState() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        let scheduleBody = try functionBody(named: "scheduleControlsHide", in: source)

        #expect(source.contains("@State private var isControlsLocked = false"))
        #expect(scheduleBody.contains("isControlsLocked: isControlsLocked"))
        #expect(!scheduleBody.contains("isControlsLocked: false"))
    }

    @Test
    func playerViewEnvironmentSwitchOpensThePicker() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        let switchHandler = try section(
            from: "onRequestEnvironmentSwitch: {",
            to: "onDismiss:",
            in: source
        )

        #expect(switchHandler.contains("recordImmersiveControlEvent(.requestEnvironmentSwitch)"))
        #expect(switchHandler.contains("requestEnvironmentPicker()"))
        let recordRange = try requiredRange(of: "recordImmersiveControlEvent(.requestEnvironmentSwitch)", in: switchHandler)
        let requestRange = try requiredRange(of: "requestEnvironmentPicker()", in: switchHandler)
        #expect(recordRange.lowerBound < requestRange.lowerBound)
        #expect(source.contains("private func requestEnvironmentPicker()"))
        #expect(source.contains("presentControlModal(.environmentPicker)"))
    }

    @Test
    func playerViewKeepsCinemaReachableThroughViewingPickerAndOptionalShortcut() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        let menuSource = try contents(of: "VPStudio/Views/Windows/Player/PlayerEnvironmentMenu.swift")
        let topBarMenuSection = try section(
            from: "Section(\"Surroundings\") {",
            to: "#endif",
            in: source
        )
        let transportPillSection = try section(
            from: "if controlPreferences.showsEnvironmentShortcut {",
            to: ".animation(motionAnimationsEnabled ? .easeInOut(duration: 0.2) : nil, value: appState.isImmersiveSpaceOpen)",
            in: source
        )
        let systemPickerSection = try section(
            from: "private var playerSystemEnvironmentPickerEntries: some View {",
            to: "private var playerSurfaceFeedbackOverlay",
            in: source
        )
        let playerSurfaceContentSection = try section(
            from: "private var playerSurfaceContent: some View {",
            to: "#if os(visionOS)\n    @ViewBuilder\n    private var playerSystemEnvironmentPickerEntries",
            in: source
        )

        #expect(topBarMenuSection.contains("showEnvironmentPickerAfterMenuDismissal()"))
        #expect(topBarMenuSection.contains("showCinemaSettingsAfterMenuDismissal()"))
        let pickerPresentation = try section(
            from: ".sheet(isPresented: $isShowingEnvironmentPicker, onDismiss:",
            to: ".onChange(of: isShowingEnvironmentPicker)",
            in: source
        )
        #expect(pickerPresentation.contains("onSelectCinema:"))
        #expect(pickerPresentation.contains("openCinemaEnvironmentAfterMenuDismissal()"))
        #expect(pickerPresentation.contains("openEnvironmentAfterMenuDismissal(asset, source: importedRoomSource)"))
        #expect(pickerPresentation.contains("onAppleTheater: { openAppleEnvironmentAfterMenuDismissal() }"))
        #expect(pickerPresentation.contains("onWindow: { clearEnvironmentSelectionAfterMenuDismissal() }"))
        #expect(pickerPresentation.contains("onClear: { clearEnvironmentSelectionAfterMenuDismissal() }"))
        #expect(pickerPresentation.contains("dismissEnvironmentAfterMenuDismissal()"))

        #expect(transportPillSection.contains("PlayerEnvironmentButton("))
        #expect(transportPillSection.contains("openCinemaEnvironmentAfterMenuDismissal()"))
        #expect(transportPillSection.contains("PlayerCinemaEnvironmentPolicy.canOpen("))
        #expect(transportPillSection.contains("activeEngine: activeEngine"))
        #expect(transportPillSection.contains("hasAVPlayer: avPlayer != nil"))
        #expect(transportPillSection.contains("onShowCinemaSettings:"))
        #expect(transportPillSection.contains("onShowPicker:"))
        #expect(transportPillSection.contains("openEnvironmentAfterMenuDismissal(asset, source: importedRoomSource)"))
        #expect(source.contains(".immersiveEnvironmentPicker {"))
        #expect(source.contains("playerSystemEnvironmentPickerEntries"))
        #expect(!playerSurfaceContentSection.contains(".immersiveEnvironmentPicker"))
        // AVKit supplies the real Apple environment entries. Adding another
        // "Apple Environment" action here recursively expands the player instead.
        #expect(!systemPickerSection.contains("Text(EnvironmentPreviewRowPolicy.appleEnvironmentTitle)"))
        #expect(!systemPickerSection.contains("await openAppleEnvironmentFromSystemPicker()"))
        #expect(systemPickerSection.contains("Text(\"Cinema Environment\")"))
        #expect(systemPickerSection.contains("Text(\"VPStudio\")"))
        #expect(systemPickerSection.contains("openCinemaEnvironmentAfterMenuDismissal()"))
        #expect(systemPickerSection.contains("ForEach(environmentAssets, id: \\.id)"))
        #expect(systemPickerSection.contains("openEnvironmentAfterMenuDismissal(asset, source: importedRoomSource)"))
        #expect(systemPickerSection.contains("EnvironmentPreviewRowPolicy.assetTypeLabel("))
        #expect(systemPickerSection.contains(".disabled(!PlayerCinemaEnvironmentPolicy.canOpen("))
        #expect(menuSource.contains(#"title: "Cinema Environment""#))
        #expect(menuSource.contains("PlayerEnvironmentCinemaRow("))
        #expect(menuSource.contains("Label(\"Cinema Settings\", systemImage: \"slider.horizontal.3\")"))
        #expect(menuSource.contains("Text(\"No imported environments\")"))
        #expect(menuSource.contains("Label(\"Browse Environments\", systemImage: \"mountain.2\")"))
    }

    @Test
    func playerViewDefersEnvironmentMenuActionsUntilAfterMenuDismissal() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")

        for functionName in [
            "openCinemaEnvironmentAfterMenuDismissal",
            "openEnvironmentAfterMenuDismissal",
            "openAppleEnvironmentAfterMenuDismissal",
            "showEnvironmentPickerAfterMenuDismissal",
            "showCinemaSettingsAfterMenuDismissal",
            "dismissEnvironmentAfterMenuDismissal",
            "clearEnvironmentSelectionAfterMenuDismissal",
        ] {
            let body = try functionBody(named: functionName, in: source)
            #expect(body.contains("scheduleDeferredEnvironmentMenuAction"))
            #expect(!body.contains("environmentMenuActionTask = Task { @MainActor in"))
        }

        let schedulerBody = try functionBody(named: "scheduleDeferredEnvironmentMenuAction", in: source)
        #expect(schedulerBody.contains("dismissControlModalsForDeferredEnvironmentAction()"))
        #expect(schedulerBody.contains("cancelDeferredEnvironmentMenuAction()"))
        let cancelBody = try functionBody(named: "cancelDeferredEnvironmentMenuAction", in: source)
        #expect(cancelBody.contains("environmentMenuActionTask?.cancel()"))
        #expect(schedulerBody.contains("environmentMenuActionID = actionID"))
        #expect(schedulerBody.contains("environmentMenuActionTask = Task { @MainActor in"))
        #expect(schedulerBody.contains("defer {"))
        #expect(schedulerBody.contains("if environmentMenuActionID == actionID"))
        #expect(schedulerBody.contains("await waitForMenuDismissal()"))
        #expect(schedulerBody.contains("guard !Task.isCancelled, acceptsPlayerLifecycleCallbacks else { return }"))
        #expect(schedulerBody.contains("await operation()"))

        let dismissBody = try functionBody(named: "dismissControlModalsForDeferredEnvironmentAction", in: source)
        #expect(dismissBody.contains("closeSubtitlePicker()"))
        #expect(dismissBody.contains("isShowingAudioPicker = false"))
        #expect(dismissBody.contains("isShowingEnvironmentPicker = false"))
        #expect(dismissBody.contains("isShowingCinemaSettings = false"))

        let waitBody = try functionBody(named: "waitForMenuDismissal", in: source)
        #expect(waitBody.contains("await Task.yield()"))
        #expect(waitBody.contains("Task.sleep(for: PlayerCinemaEnvironmentPolicy.menuDismissalDelay)"))
    }

    @Test
    func playerEnvironmentPickerDefersActionsUntilAfterSheetDismissal() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        let sheetBody = try section(
            from: ".sheet(isPresented: $isShowingEnvironmentPicker, onDismiss:",
            to: ".sheet(isPresented: $isShowingCinemaSettings) {",
            in: source
        )

        #expect(sheetBody.contains("openEnvironmentAfterMenuDismissal(asset, source: importedRoomSource)"))
        #expect(sheetBody.contains("dismissEnvironmentAfterMenuDismissal()"))
        #expect(sheetBody.contains("openCinemaEnvironmentAfterMenuDismissal()"))
        #expect(sheetBody.contains("openAppleEnvironmentAfterMenuDismissal()"))
        #expect(!sheetBody.contains("Task { await openEnvironment(asset) }"))
        #expect(!sheetBody.contains("Task { await openCinemaEnvironment() }"))
        #expect(!sheetBody.contains("Task { await dismissImmersiveIfNeeded(reason: .userInitiated) }"))
    }

    @Test
    func playerEnvironmentPresentationWritesAreCoalesced() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        let pickerBody = try functionBody(named: "showEnvironmentPickerAfterMenuDismissal", in: source)
        let settingsBody = try functionBody(named: "showCinemaSettingsAfterMenuDismissal", in: source)
        let requestBody = try functionBody(named: "requestEnvironmentPicker", in: source)

        #expect(pickerBody.contains("guard !isShowingEnvironmentPickerForAutoHide else {"))
        #expect(settingsBody.contains("guard !isShowingCinemaSettingsForAutoHide else {"))
        #expect(pickerBody.contains("environmentMenuActionTask = nil"))
        #expect(settingsBody.contains("environmentMenuActionTask = nil"))
        #expect(requestBody.contains("guard !isShowingEnvironmentPickerForAutoHide else {"))
        #expect(requestBody.contains("environmentAssetsTask = Task { await loadEnvironmentAssets() }"))
    }

    @Test
    func immersiveDismissCompletesLocalStateBeforeSwitchReopen() throws {
        let playerSource = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        let appStateSource = try contents(of: "VPStudio/App/AppState.swift")
        let dismissBody = try functionBody(named: "dismissImmersiveIfNeeded", in: playerSource)
        let completionBody = try functionBody(named: "completeImmersiveDismissIfStillPending", in: appStateSource)

        let dismissRange = try requiredRange(of: "await dismissImmersiveSpace()", in: dismissBody)
        let completeRange = try requiredRange(of: "appState.completeImmersiveDismissIfStillPending()", in: dismissBody)
        #expect(dismissRange.lowerBound < completeRange.lowerBound)
        #expect(completionBody.contains("guard isImmersiveSpaceOpen || isImmersiveTransitionInFlight else { return }"))
        #expect(completionBody.contains("immersiveSpaceDidDisappear()"))
    }

    @Test
    func playerViewOpensAppleCinemaEnvironmentWithCurrentAVPlayerOnly() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        let body = try section(from: "private func openCinemaEnvironment(",
            to: "private func openImmersiveSpaceIfPossible(", in: source)

        #expect(body.contains("PlayerCinemaEnvironmentPolicy.canOpen(activeEngine: activeEngine, hasAVPlayer: avPlayer != nil)"))
        #expect(body.contains("PlayerImmersiveTransitionPolicy.cinemaOpenPlan("))
        #expect(body.contains("let player = activeEngine == .avPlayer ? avPlayer : nil"))
        #expect(body.contains("let ksCoordinator = activeEngine == .ksPlayer ? playbackSession : nil"))
        #expect(body.contains("case .unavailable(let message):"))
        #expect(body.contains("playbackMessage = message"))
        #expect(body.contains("appState.activeAVPlayer = player"))
        #expect(body.contains("await dismissImmersiveIfNeeded(reason: .switchingEnvironment)"))
        #expect(body.contains("let outcome = await appState.performImmersiveOpen"))
        #expect(body.contains("let ownsEngine = player.map(isCurrentAVPlayer)"))
        #expect(body.contains("&& ownsEngine && currentStream.id == streamID && trackSourceRevision == revision"))
        #expect(body.contains("guard ownsPlayer(), expectedPresentation.map({ nativePresentation() == $0 }) != false else { return }"))
        #expect(body.contains("openImmersiveSpace(id: EnvironmentType.cinemaEnvironment.immersiveSpaceId)"))
        #expect(body.contains("switch outcome"))
        #expect(body.contains("appState.spatialAudioManager.enterImmersiveMode()"))
        #expect(!body.contains("appState.cancelImmersiveTransition()"))

        let avPlayerAssignmentCount = body.components(separatedBy: "appState.activeAVPlayer = player").count - 1
        #expect(avPlayerAssignmentCount == 1)

        let firstAVPlayerAssignment = try requiredRange(of: "appState.activeAVPlayer = player", in: body)
        let openRange = try requiredRange(of: "openImmersiveSpace(id: EnvironmentType.cinemaEnvironment.immersiveSpaceId)", in: body)
        #expect(firstAVPlayerAssignment.lowerBound < openRange.lowerBound)
    }

    @Test
    func isolatedPlayerEnvironmentMenusAlwaysOfferCinemaEnvironment() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerEnvironmentMenu.swift")
        let menuSection = try section(
            from: "struct PlayerEnvironmentMenu: View {",
            to: "/// Compact environment toggle button",
            in: source
        )
        let buttonSection = try section(
            from: "struct PlayerEnvironmentButton: View {",
            to: "#endif",
            in: source
        )

        for section in [menuSection, buttonSection] {
            #expect(section.contains("let onSelectCinema: () -> Void"))
            #expect(section.contains("PlayerEnvironmentCinemaRow("))
            #expect(section.contains("spec: .cinema("))
            #expect(section.contains("action: { performMenuAction(onSelectCinema) }"))
        }
        #expect(source.contains(#"title: "Cinema Environment""#))
        #expect(source.contains("PlayerEnvironmentMenuPolicy.cinemaIconName("))

        #expect(menuSection.contains("ForEach(assets, id: \\.id)"))
        #expect(buttonSection.contains("Text(\"No imported environments\")"))
        #expect(buttonSection.contains("var onShowCinemaSettings: (() -> Void)? = nil"))
        #expect(buttonSection.contains("var onShowPicker: (() -> Void)? = nil"))
        #expect(buttonSection.contains("spec: .movieWindow(isSelected: isWindowSelected)"))
        #expect(buttonSection.contains("canOpenCinema"))
    }

    @Test
    func playerViewUsesIsolatedEnvironmentButtonForInfoPill() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        let infoPillsRow = try section(
            from: "private var infoPillsRow: some View {",
            to: "// Dim passthrough toggle pill",
            in: source
        )

        #expect(infoPillsRow.contains("PlayerEnvironmentButton("))
        #expect(infoPillsRow.contains("assets: environmentAssets"))
        #expect(infoPillsRow.contains("onClear:"))
        #expect(infoPillsRow.contains("onShowCinemaSettings:"))
        #expect(infoPillsRow.contains("onShowPicker:"))
        #expect(infoPillsRow.contains("clearEnvironmentSelectionAfterMenuDismissal()"))
        #expect(infoPillsRow.contains("PlayerCinemaEnvironmentPolicy.canOpen("))
    }

    @Test
    func environmentAssetIconsUseSharedCinemaPolicy() throws {
        let playerSource = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        let menuSource = try contents(of: "VPStudio/Views/Windows/Player/PlayerEnvironmentMenu.swift")

        let playerHelper = try functionBody(named: "environmentAssetIcon", in: playerSource)
        let menuHelper = try functionBody(named: "compactAssetIconName", in: menuSource)

        #expect(playerHelper.contains("PlayerCinemaEnvironmentPolicy.iconName(forAssetPath: asset.assetPath)"))
        #expect(menuHelper.contains("PlayerCinemaEnvironmentPolicy.iconName(forAssetPath: assetPath)"))
        #expect(!playerHelper.contains("pathExtension.lowercased()"))
        #expect(!menuHelper.contains("pathExtension.lowercased()"))
    }

    @Test
    func playerViewCoalescesNotificationDrivenRefreshTasks() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        #expect(source.contains("@State private var environmentAssetsTask: Task<Void, Never>?"))
        #expect(source.contains("environmentAssetsTask?.cancel()"))
        #expect(source.contains("environmentAssetsTask = Task { await loadEnvironmentAssets() }"))
        #expect(source.contains("@State private var scenePhaseTask: Task<Void, Never>?"))
        #expect(source.contains("scenePhaseTask?.cancel()"))
        #expect(source.contains("scenePhaseTask = Task { await handleScenePhaseChange(phase) }"))
        #expect(source.contains("@State private var memoryPressureTask: Task<Void, Never>?"))
        #expect(source.contains("memoryPressureTask?.cancel()"))
        #expect(source.contains("memoryPressureTask = Task { await handleMemoryPressureWarning() }"))
    }

    @Test
    func playerViewHasControlsOverlayAndTransportLayout() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        // Verify player has the core control overlays and transport elements
        #expect(source.contains(".overlay(alignment: .bottom)") || source.contains("transportBar") || source.contains("transportControls"))
        // Cinematic policies exist as separate files; usage may be direct or indirect
        let cinematicPolicySource = try contents(of: "VPStudio/Views/Windows/Player/PlayerCinematicVisualPolicy.swift")
        #expect(cinematicPolicySource.contains("enum PlayerCinematicVisualPolicy"))
        let chromePolicySource = try contents(of: "VPStudio/Views/Windows/Player/PlayerCinematicChromePolicy.swift")
        #expect(chromePolicySource.contains("enum PlayerCinematicChromePolicy"))
    }

    @Test
    func sharedTransportDeckKeepsTimelineAndTransportSeparateFromTheToolsMenu() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        let deck = try contents(of: "VPStudio/Views/Windows/Player/PlayerTransportDeck.swift")
        let transport = try section(from: "private var transportBar: some View {",
                                    to: "private var transportCardMinWidth: CGFloat {", in: source)
        let tools = try section(from: "private var playbackOptionsMenu: some View {",
                                to: "private var playbackPictureOptions:", in: source)
        let controls = try section(from: "struct PlayerTransportDeck: View {",
                                   to: "struct PlayerTimelineStrip", in: deck)
        #expect(transport.contains("timeline: AnyView(playerTimeline)"))
        #expect(transport.contains("transport: AnyView(transportControlsRow)"))
        #expect(!transport.contains("tools: AnyView"))
        #expect(!transport.contains("infoPillsRow"))
        #expect(tools.contains("PlayerBoundMenu("))
        #expect(transport.contains("plan: plan"))
        #expect(!transport.contains("availablePlayerTools"))
        let order = try section(from: "dockLayout {", to: "toolbar.frame(", in: controls)
        let timeline = try requiredRange(of: "timeline", in: order)
        let actions = try requiredRange(of: "stableTransport", in: order)
        #expect(timeline.lowerBound < actions.lowerBound)
        let comfortable = try section(from: "private struct PlayerComfortableTransportLayout: Layout {",
                                      to: "struct PlayerTransportDeck: View {", in: deck)
        #expect(comfortable.contains("sizes: subviews.dropFirst().map"))
        #expect(comfortable.contains("let timeline = subviews[0].sizeThatFits("))
        #expect(comfortable.contains("let actionY = timeline.height + PlayerChromeLayoutPolicy.transportRowSpacing"))
        #expect(comfortable.contains("[timelineFrame] + actions.frames.map { $0.offsetBy(dx: 0, dy: actionY) }"))
        #expect(!controls.contains("showsTools"))
        #expect(!controls.contains("PlayerQuickToolRows"))
    }

    @Test
    func playerViewTeardownCancelsNotificationTasksBeforeCleanup() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")

        let onDisappearSection = try closingSection(
            from: ".onDisappear {",
            to: ".onReceive(NotificationCenter.default.publisher(for: .environmentsDidChange))",
            in: source
        )
        let onDisappearCleanupRange = try requiredRange(
            of: "resetSharedEngineState: !didCloseStalePlayerScene",
            in: onDisappearSection
        )

        for taskName in [
            "environmentAssetsTask",
            "scenePhaseTask",
            "memoryPressureTask",
            "playerSceneActivationTask",
        ] {
            let cancelRange = try requiredRange(of: "\(taskName)?.cancel()", in: onDisappearSection)
            #expect(cancelRange.lowerBound < onDisappearCleanupRange.lowerBound)
        }

        let restoreRange = try requiredRange(of: "scheduleMainWindowRestoreIfNeeded()", in: onDisappearSection)
        #expect(onDisappearSection.contains("if !didCloseStalePlayerScene"))
        #expect(onDisappearCleanupRange.lowerBound < restoreRange.lowerBound)

        let closePlayerBody = try functionBody(named: "closePlayer", in: source)
        let closePlayerCleanupRange = try requiredRange(of: "cleanupPlayback(clearSession: true)", in: closePlayerBody)
        #expect(!closePlayerBody.contains("scheduleMainWindowRestoreIfNeeded()"))

        for taskName in [
            "environmentAssetsTask",
        ] {
            let cancelRange = try requiredRange(of: "\(taskName)?.cancel()", in: closePlayerBody)
            let clearRange = try requiredRange(of: "\(taskName) = nil", in: closePlayerBody)
            #expect(cancelRange.lowerBound < clearRange.lowerBound)
            #expect(clearRange.lowerBound < closePlayerCleanupRange.lowerBound)
        }

        #expect(closePlayerBody.contains("cancelVisionLifecycleTasksOnClose()"))

        let visionTaskCancelBody = try functionBody(
            named: "cancelVisionLifecycleTasksOnClose",
            in: source
        )
        for taskName in [
            "scenePhaseTask",
            "memoryPressureTask",
            "playerSceneActivationTask",
            "immersiveDismissTask",
        ] {
            let cancelRange = try requiredRange(of: "\(taskName)?.cancel()", in: visionTaskCancelBody)
            let clearRange = try requiredRange(of: "\(taskName) = nil", in: visionTaskCancelBody)
            #expect(cancelRange.lowerBound < clearRange.lowerBound)
        }
    }

    @Test
    func playerViewOnDisappearRestoresMainWindowOnlyAfterImmersiveDismissOnVisionOS() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        let onDisappearSection = try closingSection(
            from: ".onDisappear {",
            to: ".onReceive(NotificationCenter.default.publisher(for: .environmentsDidChange))",
            in: source
        )
        let visionOSSection = try section(
            from: "#if os(visionOS)",
            to: "#elseif os(macOS)",
            in: onDisappearSection
        )

        let scheduleRange = try requiredRange(
            of: "scheduleImmersiveDismiss(reason: .playerClosed, restoresMainWindow: true)",
            in: visionOSSection
        )
        #expect(visionOSSection.contains("if !didCloseStalePlayerScene"))

        let scheduleBody = try functionBody(named: "scheduleImmersiveDismiss", in: source)
        let dismissRange = try requiredRange(
            of: "await dismissImmersiveIfNeeded(reason: reason)",
            in: scheduleBody
        )
        let restoreRange = try requiredRange(
            of: "scheduleMainWindowRestoreIfNeeded()",
            in: scheduleBody
        )
        let exactDismissRange = try requiredRange(
            of: "dismissWindow(id: \"player\", value: sessionRequest)",
            in: scheduleBody
        )
        let nativeWaitRange = try requiredRange(of: "await nativeApplePlayer.waitForTeardown", in: scheduleBody)
        let reactivateRange = try requiredRange(of: "reactivate?()", in: scheduleBody)
        let hostedCloseRange = try requiredRange(of: "hostedClose(sessionID)", in: scheduleBody)
        let mediaWait = try requiredRange(of: "await nativeMediaTeardownTask?.value", in: scheduleBody)

        #expect(!scheduleBody.contains("didDismiss"))
        #expect(scheduleBody.contains("if restoresMainWindow || immersiveDismissWantsMainWindowRestore {"))
        #expect(scheduleRange.lowerBound < visionOSSection.endIndex)
        #expect(dismissRange.lowerBound < restoreRange.lowerBound)
        #expect(nativeWaitRange.lowerBound < exactDismissRange.lowerBound)
        #expect(exactDismissRange.lowerBound < reactivateRange.lowerBound)
        #expect(nativeWaitRange.lowerBound < hostedCloseRange.lowerBound)
        #expect(mediaWait.lowerBound < hostedCloseRange.lowerBound)
    }

    @Test
    func playerViewOnDisappearResetsWindowAspectBeforeRestoringMainWindowOnMacOS() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        let onDisappearSection = try closingSection(
            from: ".onDisappear {",
            to: ".onReceive(NotificationCenter.default.publisher(for: .environmentsDidChange))",
            in: source
        )
        let macOSSection = try section(
            from: "#elseif os(macOS)",
            to: "#endif",
            in: onDisappearSection
        )

        let resetRange = try requiredRange(of: "resetWindowAspectRatio()", in: macOSSection)
        let restoreRange = try requiredRange(of: "scheduleMainWindowRestoreIfNeeded()", in: macOSSection)
        #expect(resetRange.lowerBound < restoreRange.lowerBound)
    }

    @Test
    func playerWindowLayoutContractsApplyMinimumSizeAndFreeformAspectUnlocking() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        let configureBody = try functionBody(named: "configurePlayerWindow", in: source)
        let aspectBody = try functionBody(named: "applyWindowAspectRatio", in: source)

        #expect(configureBody.contains("window.minSize = NSSize(width: 960, height: 540)"))
        #expect(configureBody.contains("applyWindowAspectRatio(to: window)"))

        #expect(aspectBody.contains("PlayerAspectRatioPolicy.resolvedRatio("))
        #expect(aspectBody.contains("PlayerAspectRatioPolicy.windowAspectSize(for: ratio)"))
        #expect(aspectBody.contains("window.contentAspectRatio = NSSize(width: size.width, height: size.height)"))
        #expect(aspectBody.contains("window.contentAspectRatio = NSSize.zero"))
    }

    @Test
    func playerViewUsesHigherCadenceAVPlayerObserverForSubtitleUpdates() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        #expect(source.contains("static let avPlayerPeriodicObserverIntervalSeconds: TimeInterval = 0.25"))
        #expect(source.contains("engine.updateSubtitleText(at: newTime)"))
    }

    @Test
    func playerTrackPickerSeparatesVideoTracksFromLoadedSubtitlesWithoutMislabelingAudio() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        #expect(source.contains(#"Section("From This Video")"#))
        #expect(source.contains(#"Section("Loaded Text Subtitles")"#))
        let menu = try contents(of: "VPStudio/Views/Windows/Player/PlayerSubtitleTrackFilter.swift")
        #expect(source.contains("PlayerAudioTrackMenu(query: $audioTrackQuery, options: options)"))
        #expect(menu.contains("Section(\"Audio Tracks\")"))
        #expect(!source.contains("Section(\"Direct Link Audio\")") && !menu.contains("Section(\"Direct Link Audio\")"))
    }

    @Test
    func playerViewSurfacesKSPlayerEmbeddedSubtitlesFromDirectStreams() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        #expect(source.contains("@State private var ksSubtitleOptions: [KSSubtitleOption] = []"))
        #expect(source.contains("@State private var selectedKSSubtitleID: String?"))
        #expect(source.contains("@State private var subtitleTrackRefreshTask: Task<Void, Never>?"))
        #expect(source.contains("refreshKSSubtitleTracks(from: coordinator)"))
        #expect(source.contains("coordinator.subtitles.tracks"))
        #expect(source.contains("player.subtitles.tracks"))
        #expect(source.contains("private func selectKSSubtitle(_ track: KSSubtitleOption)"))
        #expect(source.contains("model.select(subtitleInfo)"))
        #expect(source.contains("coordinator.subtitles.select(nil)"))
        #expect(source.contains("choice.owns($0, in: scope)"))
        #expect(source.contains("clearKSSubtitleSelection()"))
    }

    @Test
    func playerViewChecksPreparationCancellationBeforeTearingDownPlaybackWithoutClearingActiveSession() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        let prepareBody = try functionBody(named: "preparePlayback", in: source)

        // Invariant (robust to interleaved state resets and to cancellation guards added
        // earlier in prepare): after resetting per-stream state (hasPlayedOnce = false),
        // prepare re-checks cancellation (a !Task.isCancelled guard) BEFORE it tears down
        // playback without clearing the session while preserving transport intent.
        // Extracting the reset-to-teardown region enforces the reset < teardown ordering
        // and lets us require a cancellation guard strictly between the two.
        let resetToTeardown = try section(
            from: "hasPlayedOnce = false",
            to: "cleanupPlayback(clearSession: false, resetPlaybackIntent: false)",
            in: prepareBody
        )
        #expect(resetToTeardown.contains("!Task.isCancelled else {"))
    }

    @Test
    func playerViewGuardsAsyncPlaybackCallbacksAgainstStaleSessions() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        #expect(source.contains("private func isCurrentAVPlayer(_ player: AVPlayer) -> Bool"))
        #expect(source.contains("private func isCurrentPlaybackSession(_ coordinator: VPPlaybackSession) -> Bool"))
        #expect(source.contains("guard self.isCurrentPlaybackSession(coordinator) else { return }"))
        #expect(source.contains("guard self.isCurrentAVPlayer(player) else { return }"))
        #expect(source.contains("scheduleAVHDRMetadataExtraction(from: asset, player: player)"))
        let refreshBody = try functionBody(named: "refreshAVPlayerPlaybackObservation", in: source)
        let owner = try requiredRange(of: "guard acceptsPlayerLifecycleCallbacks, isCurrentAVPlayer(player) else { return }", in: refreshBody)
        let measure = try requiredRange(of: "let size = item.presentationSize", in: refreshBody)
        let buffer = try requiredRange(of: "AVPlayerEngine.bufferUpgrade(for: size", in: refreshBody)
        // A frame-packed 3D size is reduced to one eye first (stereoShaped).
        let size = try requiredRange(of: "PlayerAspectRatioPolicy.presentationChange(stereoShaped(size)", in: refreshBody)
        let resume = try requiredRange(of: "guard !isAwaitingInitialAVResume", in: refreshBody)
        #expect(owner.upperBound < measure.lowerBound && measure.upperBound < buffer.lowerBound)
        #expect(buffer.upperBound < size.lowerBound && size.upperBound < resume.lowerBound)
        #expect(refreshBody.contains("scheduleAVVideoRatioDetection(from: item.asset, player: player)"))
        let fallback = try functionBody(named: "detectVideoRatio", in: source)
        #expect(fallback.contains("item.asset === asset, item.status != .failed"))
        let ksSnapshot = try functionBody(named: "syncKSPlaybackClockSnapshot", in: source)
        let ksOwner = try requiredRange(of: "guard isCurrentPlaybackSession(coordinator)", in: ksSnapshot)
        let ksSize = try requiredRange(of: "syncKSPresentationSize(from: layer)", in: ksSnapshot)
        let ksHold = try requiredRange(of: "KSPlayerPausedFrameAccuracyPolicy.pendingClockTarget(", in: ksSnapshot)
        #expect(ksOwner.upperBound < ksSize.lowerBound && ksSize.upperBound < ksHold.lowerBound)
        #expect(source.contains("if aspectRatioSelection == .auto { applyVisionOSWindowGeometry() }"))
        let playerOwnership = try functionBody(named: "isCurrentAVPlayer", in: source)
        #expect(playerOwnership.contains("acceptsPlayerLifecycleCallbacks && activeEngine == .avPlayer && avPlayer === player"))
        #expect(source.contains("guard isCurrentPlaybackSession(coordinator) else { return }"))
    }

    @Test
    func playerViewRebuildsSubtitleServiceWhenApiKeyChangesAndClearsSessionCacheOnCleanup() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        #expect(source.contains("@State private var subtitleServiceAPIKey: String?"))
        #expect(source.contains("if let existing = subtitleService, subtitleServiceAPIKey == apiKey"))
        #expect(source.contains("subtitleServiceAPIKey = apiKey"))
        #expect(source.contains("subtitleService = nil"))
        #expect(source.contains("subtitleServiceAPIKey = nil"))
    }

    @Test
    func playerViewManualSubtitleDownloadDoesNotRequireAutomaticSelectionMode() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        let downloadBody = try section(
            from: "private func downloadAndSelectSubtitle(",
            to: "private func writeExternalSubtitle(content: String, source: Subtitle) throws -> URL {",
            in: source
        )

        #expect(!downloadBody.contains("subtitleSelectionMode == .automaticPreferred"))
        #expect(downloadBody.contains("Self.subtitleMutationShouldRun("))
    }

    @Test
    func playerViewRoutesEngineAudioSelectionThroughActiveKSPlayerTracks() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        #expect(source.contains("selectEngineAudio(track, choice: choice)"))

        let selectEngineAudioBody = try section(
            from: "private func selectEngineAudio(_ track: VPPlayerEngine.TrackInfo,",
            to: "private func subtitleCatalogRequiresEpisode",
            in: source
        )

        #expect(selectEngineAudioBody.contains("guard mediaTrack.isEnabled"))
        #expect(selectEngineAudioBody.contains("player.audioTracks"))
        #expect(selectEngineAudioBody.contains("player.selectAudio(mediaTrack.id)"))
        #expect(selectEngineAudioBody.contains("refreshKSAudioTracks(from: coordinator)"))
    }

    @Test
    func customEnvironmentViewUsesSharedImmersiveFallbacksAndErrorSurface() throws {
        let source = try contents(of: "VPStudio/Views/Immersive/CustomEnvironmentView.swift")
        // The bar is placed per reveal (behaviour in RoomPlaybackTests), not head-followed.
        #expect(source.contains("RoomControlsPlacement.pose("))
        #expect(!source.contains("ImmersiveControlsPolicy.smoothedPosition("))
        #expect(source.contains("ImmersiveControlsPolicy.tapCatcherSize("))
        #expect(source.contains("ImmersiveControlsPolicy.tapCatcherPosition("))
        #expect(!source.contains("ShapeResource.generateBox(size: [200, 200, 0.5])"))
        #expect(!source.contains("tapCatcher.position = SIMD3<Float>(0, 0, -5)"))
        #expect(source.contains("Attachment(id: \"loadingIndicator\")"))
        #expect(source.contains("makeFallbackScreen()"))
        #expect(source.contains("setLoadingState(.failed"))
        #expect(source.contains("private func setLoadingState(_ state: LoadingState)"))
        #expect(!source.contains("loadingState = .failed"))
    }

    @Test
    func playerAccessibilityHelpersHonorReduceMotionAndSystemCaptionFallbacks() {
        #expect(!PlayerView.shouldAnimateForAccessibility(reduceMotion: true))
        #expect(PlayerView.shouldAnimateForAccessibility(reduceMotion: false))

        #expect(
            PlayerView.automaticSubtitleLanguageCodes(
                configuredLanguageSetting: "es, fr",
                systemPreferredLanguages: ["de-DE"],
                closedCaptioningEnabled: true
            ) == ["de-DE", "es", "fr"]
        )

        #expect(
            PlayerView.automaticSubtitleLanguageCodes(
                configuredLanguageSetting: nil,
                systemPreferredLanguages: ["fr-CA", "en-US"],
                closedCaptioningEnabled: true
            ) == ["fr-CA", "en-US"]
        )

        #expect(
            PlayerView.automaticSubtitleLanguageCodes(
                configuredLanguageSetting: nil,
                systemPreferredLanguages: ["fr-CA"],
                closedCaptioningEnabled: false
            ) == ["fr-CA"]
        )
    }

    @Test
    func playerAndImmersiveSourcesGateAnimationsBehindReduceMotion() throws {
        let playerSource = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        let immersiveControlsSource = try contents(of: "VPStudio/Views/Immersive/ImmersivePlayerControlsView.swift")
        let customEnvironmentSource = try contents(of: "VPStudio/Views/Immersive/CustomEnvironmentView.swift")
        let immersiveCaptionSource = try contents(of: "VPStudio/Views/Immersive/ImmersiveSubtitleRenderer.swift")
        let hdriSource = try contents(of: "VPStudio/Views/Immersive/HDRISkyboxEnvironment.swift")

        #expect(playerSource.contains("@Environment(\\.accessibilityReduceMotion)"))
        #expect(playerSource.contains("motionAnimationsEnabled"))
        #expect(playerSource.contains("performOptionalAnimation(.easeInOut(duration: PlayerControlVisibilityPolicy.fadeInDuration))"))
        #expect(playerSource.contains("performOptionalAnimation(.easeInOut(duration: PlayerControlVisibilityPolicy.fadeOutDuration))"))
        #expect(playerSource.contains("UIAccessibility.isClosedCaptioningEnabled"))
        #expect(playerSource.contains("if !engine.chapters.isEmpty"))
        #expect(!playerSource.contains("transportChapterIconButton("))
        #expect(!playerSource.contains("transportChapterControlDivider(isVisible:"))

        #expect(immersiveControlsSource.contains("@Environment(\\.accessibilityReduceMotion)"))
        #expect(immersiveControlsSource.contains("ImmersivePlayerTimeline(engine: engine, motionAnimationsEnabled: !accessibilityReduceMotion,"))
        #expect(immersiveControlsSource.contains(".animation(accessibilityReduceMotion ? nil : .easeInOut(duration: 0.18), value: hasChapters)"))
        #expect(immersiveControlsSource.contains("accessibilityReduceMotion ? .identity : .opacity.combined(with: .scale(scale: 0.92))"))
        #expect(playerSource.contains(".animation(motionAnimationsEnabled ? .easeInOut(duration: 0.15) : nil, value: knobIsExpanded)"))
        #expect(immersiveControlsSource.contains(".minimumScaleFactor(0.78)"))
        #expect(immersiveControlsSource.contains(".minimumScaleFactor(0.82)"))

        #expect(customEnvironmentSource.contains("@Environment(\\.accessibilityReduceMotion)"))
        #expect(customEnvironmentSource.contains("performOptionalAnimation(.easeInOut(duration: 0.25))"))
        #expect(customEnvironmentSource.contains("ImmersiveScreenCaptions(baseFontSize:"))
        #expect(immersiveCaptionSource.contains("transaction.animation = nil"))
        #expect(immersiveCaptionSource.contains("transaction.disablesAnimations = true"))

        #expect(hdriSource.contains("@Environment(\\.accessibilityReduceMotion)"))
        #expect(hdriSource.contains("performOptionalAnimation(.easeInOut(duration: 0.25))"))
    }

    @Test
    func playerSubtitleCatalogAndWarningsStayAccessibilityAligned() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        let policySource = try contents(of: "VPStudio/Views/Windows/Player/PlayerViewStatePolicy.swift")

        let settings = try functionBody(named: "subtitleLanguageSetting", in: source)
        #expect(settings.contains("titlePlaybackPreferences.subtitle?.preferredLanguageIdentifier"))
        let defaults = try functionBody(named: "trackLanguageDefaults", in: source)
        #expect(defaults.contains("let subtitleLanguages = Self.automaticSubtitleLanguageCodes("))
        #expect(defaults.contains("configuredLanguageSetting: subtitleRuntimeSettings?.subtitleLanguage ?? subtitles"))
        #expect(defaults.contains("systemPreferredLanguages: systemPreferredCaptionLanguages"))
        #expect(defaults.contains("closedCaptioningEnabled: systemClosedCaptioningEnabled"))
        let refresh = try functionBody(named: "refreshAVMediaOptions", in: source)
        #expect(refresh.contains("let defaults = refreshedDefaults ?? playbackTrackLanguageDefaults"))
        #expect(refresh.contains("let preferredSubtitleLanguages = (titlePlaybackPreferences.subtitle?.preferredLanguageIdentifier).map { [$0] } ?? defaults.subtitles"))
        #expect(refresh.contains("restoreTitleSubtitlePreference(defaultSubtitleLanguages: preferredSubtitleLanguages)"))
        #expect(policySource.contains("let languages = PlayerSubtitlePolicy.automaticCatalogLanguages("))
        #expect(source.contains("let preferred = PlayerSubtitlePolicy.automaticCatalogLanguages(savedTrack: nil,"))
        #expect(!source.contains("MACaptionAppearanceAddSelectedLanguage"))
        #expect(containsIgnoringWhitespace(
            source,
            """
            AnyView(warningsOverlay)
                                .padding(.top, 6)
                                .compositingGroup()
            """
        ))
    }

    @Test
    func playerWarningsNeverRenderASecondFailureBehindRecovery() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        let warningsBody = try section(
            from: "private var warningsOverlay: some View {",
            to: "private func clearSourceBoundPopovers()",
            in: source
        )

        #expect(!warningsBody.contains("playbackError"))
        #expect(!warningsBody.contains("playbackMessage"))
        let chrome = try section(from: "private var showsSharedPlayerChrome:", to: "private var usesNativePlayerSurface:", in: source)
        let gestures = try section(from: "private var playerSurfaceTapGestures:", to: "private var playerSurfaceContent:", in: source)
        let keyboard = try section(from: "private var acceptsWindowedKeyboardShortcuts:", to: "private func handleKeyboardAction(", in: source)
        for section in [chrome, gestures, keyboard] {
            #expect(section.contains("PlayerViewPolicy.allowsWindowedTransport(playbackState)"))
        }
        let failed = try section(from: "if newState == .failed {", to: "setPlaybackRequestedByUser(false)", in: source)
        #expect(failed.contains("isShowingPlaybackOptionsPopover = false"))
        #expect(failed.contains("isShowingPlaybackSpeedPopover = false"))
        #expect(failed.contains("cancelQuickToolPresentation()"))
        // The overlay bounds itself through the capability-warning policy rather
        // than rendering every warning untruncated: a 4K/HDR/Atmos stream yields
        // three ~85-character warnings, which used to stack across the picture.
        #expect(warningsBody.contains("PlayerCapabilityWarningPolicy.inlineMessage("))
        #expect(warningsBody.contains("PlayerCapabilityWarningPolicy.overflowCount("))
        #expect(!warningsBody.contains("ForEach(capabilityWarnings"))
        // Truncating is a visual economy only — VoiceOver still gets every warning.
        #expect(warningsBody.contains("capabilityWarnings.joined(separator: \". \")"))
        // Constrained-then-centred, like the title bar; a leading-aligned
        // infinite frame hangs off the window's left edge because the overlay
        // stack's coordinate space runs past it.
        #expect(warningsBody.contains(".frame(maxWidth: resolvedTopBarMaxWidth, alignment: .leading)"))
        // The corner is the design token now, so the box follows the corner preference (12 pt by default).
        #expect(warningsBody.contains(".background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: VPRadius.chip, style: .continuous))"))
        #expect(warningsBody.contains(".strokeBorder(.white.opacity(0.14), lineWidth: 0.5)"))
        // That a failed film shows the recovery card and no warnings: PlayerWindowLayoutTests.
    }

    @Test
    func subtitleAndAudioPickersKeepSelectionHandlersAndDismissalPaths() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        let subtitlePickerBody = try section(
            from: "private var subtitlePickerSheet: some View {",
            to: "private var audioPickerSheet: some View {",
            in: source
        )
        let audioPickerBody = try section(
            from: "private var audioPickerSheet: some View {",
            to: "private var playPausePresentation: PlayerControlPresentation {",
            in: source
        )

        #expect(subtitlePickerBody.contains("selectSubtitlesOff(dismissPicker: false)"))
        #expect(subtitlePickerBody.contains("selectAVSubtitle(track)"))
        #expect(subtitlePickerBody.contains("selectKSSubtitle(track)"))
        #expect(subtitlePickerBody.contains("selectExternalSubtitle(index: track.id)"))
        #expect(subtitlePickerBody.contains("if let route = windowSubtitleCatalogRoute { windowSubtitleCatalogPage(route) }"))
        let catalog = try functionBody(named: "windowSubtitleCatalogPage", in: source)
        #expect(catalog.contains("route.owns(windowSubtitleCatalogRoute, streamID: currentStream.id, sourceRevision: trackSourceRevision"))
        let ownership = try requiredRange(of: "guard ownsPage(), !isDownloadingSubtitle, visibleCatalogID == subtitleCatalogMutationID else { return }", in: catalog)
        let direct = try requiredRange(of: "scheduleSubtitleDownload(subtitle, streamID: stream.id, canPublish: ownsPage)", in: catalog)
        let server = try requiredRange(of: "scheduleSubtitleDownload(entry.subtitle, streamID: stream.id, serverEntry: entry, canPublish: ownsPage)", in: catalog)
        #expect(ownership.upperBound < direct.lowerBound && ownership.upperBound < server.lowerBound)
        #expect(subtitlePickerBody.contains("Button(action: closeSubtitlePicker)"))

        let options = try section(from: "private var audioPickerOptions:", to: "private var audioPickerSheet:", in: source)
        #expect(audioPickerBody.contains("let options = audioPickerOptions"))
        #expect(audioPickerBody.contains("PlayerAudioTrackMenu(query: $audioTrackQuery, options: options)"))
        #expect(options.contains("if selectAVAudio(track) { isShowingAudioPicker = false }"))
        #expect(options.contains("if selectEngineAudio(track, choice: choice) { isShowingAudioPicker = false }"))
        let menu = try contents(of: "VPStudio/Views/Windows/Player/PlayerSubtitleTrackFilter.swift")
        #expect(menu.contains("Button(action: option.select)"))
        #expect(audioPickerBody.contains("isShowingAudioPicker = false"))
        #expect(audioPickerBody.contains("Text(availability.emptyMessage)"))
    }

    private func functionBody(named functionName: String, in source: String) throws -> String {
        guard let signatureRange = source.range(of: "func \(functionName)(") else {
            throw NSError(
                domain: "PlayerResourceTeardownContractTests",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Missing function: \(functionName)"]
            )
        }

        var parameterDepth = 1
        var endOfParameters = signatureRange.upperBound
        while endOfParameters < source.endIndex, parameterDepth > 0 {
            if source[endOfParameters] == "(" { parameterDepth += 1 }
            if source[endOfParameters] == ")" { parameterDepth -= 1 }
            endOfParameters = source.index(after: endOfParameters)
        }
        guard parameterDepth == 0, let openingBrace = source.range(
            of: "{",
            range: endOfParameters..<source.endIndex
        )?.lowerBound else {
            throw NSError(
                domain: "PlayerResourceTeardownContractTests",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Missing opening brace for function: \(functionName)"]
            )
        }

        var depth = 0
        var cursor = openingBrace
        while cursor < source.endIndex {
            let character = source[cursor]
            if character == "{" {
                depth += 1
            } else if character == "}" {
                depth -= 1
                if depth == 0 {
                    let bodyStart = source.index(after: openingBrace)
                    return String(source[bodyStart..<cursor])
                }
            }
            cursor = source.index(after: cursor)
        }

        throw NSError(
            domain: "PlayerResourceTeardownContractTests",
            code: 3,
            userInfo: [NSLocalizedDescriptionKey: "Missing closing brace for function: \(functionName)"]
        )
    }

    /// The section that ends at `endToken` and starts at the LAST `startToken` before it: the
    /// player's own `.onDisappear`, not one a menu declares earlier in the file.
    private func closingSection(from startToken: String, to endToken: String, in source: String) throws -> String {
        let endRange = try requiredRange(of: endToken, in: source)
        guard let startRange = source.range(of: startToken, options: .backwards,
                                            range: source.startIndex..<endRange.lowerBound) else {
            throw NSError(domain: "PlayerResourceTeardownContractTests", code: 4,
                          userInfo: [NSLocalizedDescriptionKey: "Missing section start: \(startToken)"])
        }
        return String(source[startRange.upperBound..<endRange.lowerBound])
    }

    private func section(from startToken: String, to endToken: String, in source: String) throws -> String {
        let startRange = try requiredRange(of: startToken, in: source)
        guard let endRange = source.range(
            of: endToken,
            range: startRange.upperBound..<source.endIndex
        ) else {
            throw NSError(
                domain: "PlayerResourceTeardownContractTests",
                code: 4,
                userInfo: [NSLocalizedDescriptionKey: "Missing section terminator: \(endToken)"]
            )
        }
        return String(source[startRange.upperBound..<endRange.lowerBound])
    }

    private func requiredRange(of token: String, in source: String) throws -> Range<String.Index> {
        guard let range = source.range(of: token) else {
            throw NSError(
                domain: "PlayerResourceTeardownContractTests",
                code: 5,
                userInfo: [NSLocalizedDescriptionKey: "Missing token: \(token)"]
            )
        }
        return range
    }

    private func containsIgnoringWhitespace(_ source: String, _ snippet: String) -> Bool {
        normalizedWhitespace(source).contains(normalizedWhitespace(snippet))
    }

    private func normalizedWhitespace(_ source: String) -> String {
        source
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func contents(of relativePath: String) throws -> String {
        let absolutePath = repoRootURL().appendingPathComponent(relativePath).path
        return try String(contentsOfFile: absolutePath, encoding: .utf8)
    }

    private func repoRootURL() -> URL {
        var url = TestSourceTree.url(#filePath).deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: url.appendingPathComponent("Package.swift").path) {
            let parent = url.deletingLastPathComponent()
            if parent.path == url.path { break }
            url = parent
        }
        return url
    }
}
