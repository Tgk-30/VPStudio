import Foundation
#if os(visionOS)
import AVFoundation
import SwiftUI
#endif
import Testing
@testable import VPStudio

@Suite("Truthful theater and engine presentation")
struct PlayerTheaterPresentationTests {
    @Test func simulatorSeparatesExpandedPlaybackFromUnsupportedAppleRooms() {
        #expect(PlayerAppleTheaterPolicy.experienceTitle(isSimulator: true) == "Expanded Player")
        let instructions = PlayerAppleTheaterPolicy.instructions(isSimulator: true)
        #expect(instructions.contains("You can expand video"))
        #expect(instructions.contains("built-in Environments aren’t supported in Simulator"))
        #expect(!instructions.contains("mountain menu"))
        #expect(!instructions.contains("Mount Hood"))
    }

    @Test func physicalInstructionsRetainThePublicSystemPicker() {
        #expect(PlayerAppleTheaterPolicy.experienceTitle(isSimulator: false) == "Apple Theater")
        let instructions = PlayerAppleTheaterPolicy.instructions(isSimulator: false)
        #expect(instructions.contains("mountain button"))
        #expect(instructions.contains("Mount Hood"))
        #expect(instructions.contains("docks the movie"))
        #expect(instructions.contains("Turning the Digital Crown alone"))
        #expect(!instructions.contains("reflecting floor"))
    }

    @Test(arguments: PlayerPlaybackMode.allCases)
    func nativePlaybackDoesNotDisplayACompatibilityWarning(saved: PlayerPlaybackMode) {
        #expect(explanation(native: true, active: .avPlayer, saved: saved) == nil)
    }

    @Test func savedAVPlayerAndActiveKSExplainsTheMismatchWithoutAskingToSelectAVPlayer() throws {
        let text = try #require(explanation(active: .ksPlayer, saved: .apple))
        #expect(text.contains("Apple's player is already selected"))
        #expect(text.contains("Restart in Apple's player"))
        #expect(text.contains("keep your position"))
        #expect(!text.contains("Choose Apple's player"))
    }

    @Test func onlyConfirmedNativeMismatchOffersAnExplicitRestart() {
        for active: PlayerEngineKind? in [nil, .avPlayer, .ksPlayer] {
            for saved: PlayerPlaybackMode? in [nil, .apple, .ksPlayerDirect] {
                for preparing in [false, true] {
                    for admits in [false, true] {
                        #expect(PlayerAppleTheaterPolicy.canRestartInAVPlayer(activeEngine: active,
                            savedMode: saved, isPreparing: preparing, sourceAdmitsAVPlayer: admits)
                            == (active == .ksPlayer && saved == .apple && !preparing && admits))
                    }
                }
            }
        }
    }

    @Test func explicitRestartRechecksTheSettingAndPreservesTransportWithoutExpanding() throws {
        let source = try read("VPStudio/Views/Windows/Player/PlayerView.swift")
        let start = try #require(source.range(of: "private func restartInSavedAVPlayerAfterMenuDismissal()"))
        let end = try #require(source.range(of: "private func scheduleDeferredEnvironmentMenuAction", range: start.upperBound..<source.endIndex))
        let handler = source[start.lowerBound..<end.lowerBound]
        #expect(handler.contains("retained: nil, preferenceRevision: { playbackModeRevision },"))
        #expect(handler.contains("ownsRequest: isCurrentRequest, read: loadPlayerPlaybackMode"))
        #expect(handler.contains("trackSourceRevision == sourceRevision && foregroundPositionRevision == positionRevision"))
        #expect(handler.contains("!isScrubbing && canMutateSharedPlayerState && !appState.isResettingAllData"))
        #expect(handler.contains("currentStream.id == streamID"))
        #expect(handler.contains("!Task.isCancelled"))
        #expect(handler.contains("!nativeApplePlayer.isTransitioning"))
        #expect(handler.contains("coordinator.map { isCurrentPlaybackSession($0) } == true"))
        #expect(handler.contains("await applySavedAVPlayerMode(ownsRequest: isCurrentRequest)"))
        #expect(!handler.contains("setString") && !handler.contains(".present("))
        #expect(!handler.contains("openAppleEnvironmentFromSystemPicker"))
        #expect(!handler.contains("pendingAppleTheaterHandoff = PlayerAppleTheaterHandoff"))
    }

    @Test func aCommittedPreferenceUpdatesKSWithoutExpandOrAnotherSettingsTap() throws {
        let source = try read("VPStudio/Views/Windows/Player/PlayerView.swift")
        let start = try #require(source.range(of: "private func reconcileSavedPlaybackMode()"))
        let end = try #require(source.range(of: "private func restartInSavedAVPlayerAfterMenuDismissal()", range: start.upperBound..<source.endIndex))
        let handler = source[start.lowerBound..<end.lowerBound]
        #expect(source.contains("publisher(for: .playerPlaybackModeDidChange)"))
        #expect(source.contains("(notification.object as? SettingsManager) === appState.settingsManager"))
        #expect(handler.contains("retained: nil, preferenceRevision: { playbackModeRevision }, read: loadPlayerPlaybackMode"))
        #expect(handler.contains("currentStream.id == streamID, playbackEngineRoute == route"))
        #expect(handler.contains("canMutateSharedPlayerState, !engine.hasPlaybackEnded"))
        #expect(handler.contains("needsSavedNativeMode(mode, for: streamID)"))
        #expect(handler.contains("hasPlayedOnce ? currentTime : max(startupPlaybackBaselineTime, currentTime)"))
        #expect(handler.contains("resumeTarget: position"))
        #expect(handler.contains("let startsPaused = !(requestsPlayback ?? isPlaybackRequestedByUser)"))
        #expect(handler.contains("startsPaused: startsPaused, prefersNativeMatroska: true, playbackMode: .apple"))
        #expect(!handler.contains("setString") && !handler.contains(".present("))
        #expect(!handler.contains("openAppleEnvironmentFromSystemPicker"))
    }

    @Test func rejectsUnsupportedNativeRestartBeforeTearingDownExistingPlayback() throws {
        let source = try read("VPStudio/Views/Windows/Player/PlayerView.swift")
        let start = try #require(source.range(of: "private func applySavedAVPlayerMode("))
        let end = try #require(source.range(of: "private func restartInSavedAVPlayerAfterMenuDismissal()", range: start.upperBound..<source.endIndex))
        let handler = source[start.lowerBound..<end.lowerBound]
        guard let rejection = handler.range(of: "if activeEngine == .ksPlayer, playbackSession != nil,"),
              let prepare = handler.range(of: "startPlaybackPreparation(for: currentStream") else {
            Issue.record("An already mounted VPStudio Player source must be checked before replacing it.")
            return
        }
        #expect(rejection.lowerBound < prepare.lowerBound)
        #expect(handler[rejection.upperBound..<prepare.lowerBound].contains("return false"))
        #expect(handler[rejection.upperBound..<prepare.lowerBound].contains("|| (!needsLocalIndex && !currentSourceAdmitsAVPlayer)"))
        // Kept: ThreeDFileNameClaimTests.aClaimedDownloadGoesToVPStudioPlayer proves the engine choice for a
        // stream whose name claims 3D, but not that this admission check reads the claimed stream.
        #expect(source.contains("playerEngineSelector.engineOrder(for: playbackRoutedStream(currentStream), playbackMode: .apple).contains(.avPlayer)"))
        #expect(source.contains("return await applySavedAVPlayerMode()"))
    }

    @Test(arguments: ["Episode.avi", "Episode.mp4", "Episode.mkv"])
    func restartUsesTheSameNativeAdmissionAsANewSource(fileName: String) {
        let stream = StreamInfo(streamURL: URL(string: "https://fixture.invalid/opaque-resource")!,
            quality: .hd1080p, codec: .h264, audio: .aac, source: .webDL, hdr: .sdr,
            fileName: fileName, sizeBytes: nil, debridService: "fixture")
        let admits = PlayerEngineSelector().engineOrder(for: stream, playbackMode: .apple).contains(.avPlayer)
        #expect(admits == (fileName != "Episode.avi"))
        #expect(PlayerAppleTheaterPolicy.canRestartInAVPlayer(activeEngine: .ksPlayer, savedMode: .apple,
            isPreparing: false, sourceAdmitsAVPlayer: admits) == admits)
        #expect(explanation(active: .ksPlayer, saved: .apple, admits: admits)?.contains("Restart in Apple's player") == admits)
    }

    @Test func foregroundReturnRechecksTheSavedRouteBeforeReanchoringTheSamePreparation() throws {
        let source = try read("VPStudio/Views/Windows/Player/PlayerView.swift")
        let start = try #require(source.range(of: "private func handleScenePhaseChange("))
        let end = try #require(source.range(of: "private func handleMemoryPressureWarning()", range: start.upperBound..<source.endIndex))
        let handler = source[start.lowerBound..<end.lowerBound]
        let check = try #require(handler.range(of: "let adoptedSavedAVPlayer = await reconcileSavedPlaybackMode()"))
        let reanchor = try #require(handler.range(of: "await PlayerForegroundResumeRecovery.restoreIfNeeded"))
        #expect(check.lowerBound < reanchor.lowerBound)
        #expect(handler.contains("activePreparePlaybackID == preparationID"))
        #expect(handler.contains("ownsRequest: isSamePreparation"))
        #expect(handler.contains("foregroundPositionRevision == positionRevision"))
        #expect(handler.contains("trackSourceRevision == sourceRevision && activeEpisodeId == episodeID"))
        #expect(handler.contains("departure.belongs(to: checkpoint, source: sourceRevision, positionRevision: positionRevision)"))
        #expect(handler.contains("avPlayer?.currentItem === item && playbackSession === coordinator"))
        #expect(handler.contains("guard ownsActiveScene() else { return }\n\n            if progressPersistTask"))
        #expect(!handler.contains("openAppleEnvironmentFromSystemPicker"))
    }

    @Test func nativePausedRecoveryIsSilentAndAcknowledgedBeforeRestoringTransport() throws {
        let source = try read("VPStudio/Views/Windows/Player/PlayerView.swift")
        #expect(source.contains("player.volume = warmsUpPausedTheater || isPausedSeekRecovery ? 0 : engine.volume"))
        #expect(source.contains("(pendingPausedSeekRecovery?.streamID == currentStream.id && activePreparePlaybackID != nil)"))
        let start = try #require(source.range(of: "if isPausedSeekRecovery, let recoveryContext {"))
        let end = try #require(source.range(of: "scheduleControlsHide()", range: start.upperBound..<source.endIndex))
        let restore = source[start.lowerBound..<end.lowerBound]
        let prerollCall = try #require(restore.range(of: "guard try await finishPausedAVPreroll(for: player, at: recoveryContext.resumeTarget,"))
        let clear = try #require(restore.range(of: "pendingPausedSeekRecovery = nil"))
        #expect(prerollCall.lowerBound < clear.lowerBound)
        let helperStart = try #require(source.range(of: "private func finishPausedAVPreroll("))
        let helperEnd = try #require(source.range(of: "private func updateAVPlayerSurfaceReadiness(", range: helperStart.upperBound..<source.endIndex))
        let preroll = source[helperStart.lowerBound..<helperEnd.lowerBound]
        #expect(preroll.contains("to: target, refreshesPausedRendering: refreshesCaptionRendering"))
        #expect(preroll.contains("selectedMediaOption(in: group) != nil"))
        let request = try #require(preroll.range(of: "let seek = AVPlayerSeekRequest(player: player,"))
        let captionLanguage = try #require(preroll.range(of: "pausedCaptionLanguage: captionLanguage)"))
        let completion = try #require(preroll.range(of: "let restored = await seek.wait()"))
        let ownership = try #require(preroll.range(of: "guard activePreparePlaybackID == preparationID, isCurrentAVPlayer(player)",
            range: completion.upperBound..<preroll.endIndex))
        let acknowledged = try #require(preroll.range(of: "guard restored == .completed else",
            range: ownership.upperBound..<preroll.endIndex))
        #expect(request.lowerBound < captionLanguage.lowerBound)
        #expect(captionLanguage.lowerBound < completion.lowerBound)
        #expect(completion.lowerBound < ownership.lowerBound && ownership.lowerBound < acknowledged.lowerBound)
        #expect(preroll.contains("if refreshesCaptionRendering, let item = player.currentItem"))
        #expect(preroll.contains("guard restored == .completed else"))
        #expect(preroll.contains("activePreparePlaybackID == preparationID, isCurrentAVPlayer(player)"))
        #expect(restore.contains("pendingPausedSeekRecovery = nil"))
        #expect(restore.contains("if isPlaybackRequestedByUser { startAVPlayerPlayback(player) }"))
        #expect(restore.contains("player.volume = engine.volume"))
    }

    @Test func explicitDirectModeExplainsTheLimitWithoutAskingToReselectAnEngine() {
        #expect(explanation(active: .ksPlayer, saved: .ksPlayerDirect) == PlayerAppleTheaterPolicy.compatibilityExplanation)
        #expect(PlayerAppleTheaterPolicy.compatibilityExplanation.contains("can’t expand"))
        #expect(!PlayerAppleTheaterPolicy.compatibilityExplanation.contains("Playback Settings"))
        #expect(PlayerAppleTheaterPolicy.compatibilityExplanation.count < 140)
    }

    @Test func unreadPreferenceDoesNotPretendEitherEngineWasSelected() throws {
        let text = try #require(explanation(active: .ksPlayer, saved: nil))
        #expect(!text.contains("already selected"))
        #expect(!text.contains("Playback Settings"))
        #expect(!text.contains("VPStudio Player Direct"))
    }

    @MainActor @Test func expansionAcknowledgesAnAlreadySavedAVPlayerChoice() async throws {
        let text = try #require(await PlayerAppleTheaterPolicy.expansionMessage(for: .compatibility,
            sourceAdmitsAVPlayer: true,
            readSavedMode: { .apple }, isCurrent: { true }))
        #expect(text.contains("Apple's player is already selected"))
        #expect(text.contains("Open Viewing"))
        #expect(text.contains("Restart in Apple's player"))
        #expect(!text.contains("Playback Settings"))
        #expect(!text.contains("below"))
    }

    @MainActor @Test func unsupportedCurrentSourceDoesNotOfferAnImpossibleRestart() async throws {
        let text = try #require(explanation(active: .ksPlayer, saved: .apple, admits: false))
        #expect(text.contains("Apple's player is already selected"))
        #expect(text.contains("Keep watching here"))
        #expect(text.contains("choose another source to expand"))
        #expect(!text.contains("Restart in Apple's player"))
        #expect(await PlayerAppleTheaterPolicy.expansionMessage(for: .compatibility,
            sourceAdmitsAVPlayer: false, readSavedMode: { .apple }, isCurrent: { true }) == text)
        let pending = try #require(explanation(active: .ksPlayer, saved: .apple, preparing: true))
        #expect(!pending.contains("Restart in Apple's player") && pending.contains("preparing"))
    }

    @MainActor @Test func directExpansionReportsTheLimitWithoutSendingTheViewerToSettings() async throws {
        let text = try #require(await PlayerAppleTheaterPolicy.expansionMessage(for: .compatibility,
            sourceAdmitsAVPlayer: false,
            readSavedMode: { .ksPlayerDirect }, isCurrent: { true }))
        #expect(text.contains("VPStudio Player can’t expand"))
        #expect(!text.contains("Playback Settings"))
    }

    @MainActor @Test func unreadExpansionPreferenceDoesNotInventASelectedEngine() async throws {
        struct Unreadable: Error {}
        let text = try #require(await PlayerAppleTheaterPolicy.expansionMessage(for: .compatibility,
            sourceAdmitsAVPlayer: true,
            readSavedMode: { throw Unreadable() }, isCurrent: { true }))
        #expect(text == PlayerAppleTheaterPolicy.ExpansionReadiness.compatibility.message)
        #expect(!text.contains("already selected"))
        #expect(!text.contains("Playback Settings"))
    }

    @MainActor @Test(arguments: [PlayerAppleTheaterPolicy.ExpansionReadiness.ready,
                                .waitingForPlayer, .waitingForWindow, .customStereo, .unavailable])
    func nativeExpansionDoesNotWaitOnOrReadAnUnrelatedSetting(readiness: PlayerAppleTheaterPolicy.ExpansionReadiness) async {
        var reads = 0
        #expect(await PlayerAppleTheaterPolicy.expansionMessage(for: readiness,
            sourceAdmitsAVPlayer: false,
            readSavedMode: { reads += 1; return .ksPlayerDirect }, isCurrent: { true }) == readiness.message)
        #expect(reads == 0)
    }

    @MainActor @Test func obsoleteExpansionDoesNotReadThePreferenceOrPostFeedback() async {
        var reads = 0
        #expect(await PlayerAppleTheaterPolicy.expansionMessage(for: .compatibility,
            sourceAdmitsAVPlayer: true,
            readSavedMode: { reads += 1; return .apple }, isCurrent: { false }) == nil)
        #expect(reads == 0)
        var current = true
        #expect(await PlayerAppleTheaterPolicy.expansionMessage(for: .compatibility,
            sourceAdmitsAVPlayer: true,
            readSavedMode: { current = false; return .apple }, isCurrent: { current }) == nil)
    }

    @MainActor @Test func cancellationDuringPreferenceReadDoesNotPostFeedback() async {
        let task = Task { @MainActor in
            await PlayerAppleTheaterPolicy.expansionMessage(for: .compatibility,
                sourceAdmitsAVPlayer: true,
                readSavedMode: {
                    withUnsafeCurrentTask { $0?.cancel() }
                    return .apple
                }, isCurrent: { true })
        }
        #expect(await task.value == nil)
    }

    @Test func expansionFeedbackRechecksSavedChoiceWithoutStartingAnotherEngine() throws {
        let source = try read("VPStudio/Views/Windows/Player/PlayerView.swift")
        let start = try #require(source.range(of: "private func showNativeExpansionFeedback("))
        let end = try #require(source.range(of: "private func openAppleEnvironmentFromSystemPicker(", range: start.upperBound..<source.endIndex))
        let handler = source[start.lowerBound..<end.lowerBound]
        #expect(handler.contains("retained: nil, preferenceRevision: { playbackModeRevision }, read: loadPlayerPlaybackMode"))
        #expect(handler.contains("currentStream.id == streamID && activePreparePlaybackID == preparationID"))
        #expect(handler.contains("requestIsCurrent() && acceptsEnvironmentOpen(automaticRequestID: automaticRequestID)"))
        #expect(handler.contains("nativeExpansionReadiness == readiness"))
        #expect(handler.contains("acceptsEnvironmentOpen(automaticRequestID: automaticRequestID)"))
        #expect(!handler.contains("startPlaybackPreparation("))
        #expect(!handler.contains("setString"))
        #expect(!source.contains("if let message = nativeExpansionReadiness.message"))
        let wait = try #require(source.range(of: "private func waitForNativeExpansionIfNeeded("))
        let waiting = source[wait.lowerBound..<start.lowerBound]
        #expect(waiting.contains("return nativeExpansionReadiness == .ready"))
        let pending = try #require(source.range(of: "let requestID = UUID()", range: end.upperBound..<source.endIndex))
        let immediate = source[end.lowerBound..<pending.lowerBound]
        #expect(immediate.contains("guard readiness.canRequestExpansion(confirmedNativeRoute: canQueueNativeExpansion) else {"))
        #expect(immediate.contains("await showNativeExpansionFeedback(automaticRequestID: automaticRequestID,"))
        #expect(immediate.contains("requestIsCurrent: { ownsRoom() && preferenceIsCurrent() }"))
        #expect(immediate.contains("reportFeedback: { reportFeedback($0) }"))
        #expect(!immediate.contains("startPlaybackPreparation("))
    }

    @Test func preparingAndUnavailableAreNotMislabelledAsKSPlayerDirect() throws {
        let preparing = try #require(explanation(active: nil, saved: .apple, preparing: true))
        let unavailable = try #require(explanation(active: nil, saved: .apple))
        #expect(preparing.contains("preparing"))
        #expect(unavailable.contains("isn’t ready"))
        #expect(!preparing.contains("VPStudio Player") && !unavailable.contains("VPStudio Player"))
    }


    @Test func settingsUsesConfirmedPreferenceInsteadOfOptimisticOnChangePersistence() throws {
        let source = try read("VPStudio/Views/Windows/Settings/Destinations/PlayerSettingsView.swift")
        let chooser = try read("VPStudio/Views/Windows/Settings/Destinations/PlayerPlaybackEngineSettingsContent.swift")
        let preference = try read("VPStudio/Views/Windows/Settings/Destinations/PlayerPlaybackModePreference.swift")
        #expect(source.contains("playbackModePreference.save(mode, in: appState.settingsManager)"))
        #expect(source.contains("playbackModePreference.reload(from: appState.settingsManager)"))
        #expect(preference.contains("await select(choice)") && preference.contains("await refresh"))
        #expect(source.contains("playbackModePreference.invalidate()"))
        #expect(!source.contains(".onChange(of: playerPlaybackMode)"))
        #expect(!source.contains("playerPlaybackModeRawValue: try?"))
        #expect(source.contains("PlayerPlaybackEngineSettingsContent(preference: playbackModePreference,"))
        #expect(chooser.contains("preference.isSaving"))
    }

    @Test func movieWindowReturnsToEmbeddedBeforeClearingOnlyAppEnvironmentSelection() throws {
        let source = try read("VPStudio/Views/Windows/Player/PlayerView.swift")
        let start = try #require(source.range(of: "private func clearEnvironmentSelection() async"))
        let end = try #require(source.range(of: "private func waitForMenuDismissal()", range: start.upperBound..<source.endIndex))
        let handler = source[start.lowerBound..<end.lowerBound]
        let immersive = try #require(handler.range(of: "await dismissImmersiveIfNeeded(reason: .userInitiated)"))
        let embedded = try #require(handler.range(of: "await nativeApplePlayer.dismiss()"))
        let clear = try #require(handler.range(of: "await appState.clearEnvironmentSelection()"))
        #expect(immersive.lowerBound < embedded.lowerBound && embedded.lowerBound < clear.lowerBound)
        #expect(handler[embedded.upperBound..<clear.lowerBound].contains("guard !nativeApplePlayer.isPresented"))
        #expect(handler[embedded.upperBound..<clear.lowerBound].contains("guard acceptsEnvironmentOpen"))
        #expect(!handler.contains("openAppleEnvironment"))
        #expect(!handler.contains("startPlaybackPreparation"))
    }

    #if os(visionOS)
    // Readiness is not playback: the startup policy samples currentTime()
    // after the readiness callback. Advance only when that callback fires.
    private class StartupClock: AVPlayer, @unchecked Sendable {
        private let lock = NSLock()
        private var time = CMTime.zero

        // Do not ask an itemless AVPlayer to start. Its real transport
        // waits forever even though this fixture advanced the clock.
        private var requestedRate: Float = 0
        private var started = false
        var receivedPlay: Bool { lock.withLock { started } }
        override var rate: Float {
            get { lock.withLock { requestedRate } }
            set { lock.withLock { requestedRate = newValue } }
        }
        private var stalled = false
        var waiting: Bool {
            get { lock.withLock { stalled } }
            set { lock.withLock { stalled = newValue } }
        }
        override var timeControlStatus: AVPlayer.TimeControlStatus {
            lock.withLock { requestedRate > 0 ? (stalled ? .waitingToPlayAtSpecifiedRate : .playing) : .paused }
        }
        override func play() { playImmediately(atRate: defaultRate) }
        override func playImmediately(atRate rate: Float) {
            lock.withLock {
                requestedRate = rate
                if rate > 0 { started = true }
            }
        }
        override func pause() { rate = 0 }

        func advance(to seconds: Double = 1) { lock.withLock { time = CMTime(seconds: seconds, preferredTimescale: 600) } }
        override func currentTime() -> CMTime { lock.withLock { time } }

        // Retry can carry forward the original zero start. An empty player
        // cannot acknowledge an item seek, so accept only that exact landing.
        override func seek(to target: CMTime, toleranceBefore: CMTime, toleranceAfter: CMTime,
                           completionHandler: @escaping @Sendable (Bool) -> Void) {
            guard target.isNumeric, target.seconds == 0 else {
                Issue.record("Unexpected resume position in a fresh session")
                completionHandler(false)
                return
            }
            lock.withLock { time = target }
            completionHandler(true)
        }
    }

    @MainActor private struct PlayingWindow {
        let host: SwiftUIViewDiagnosticHost.LiveHost
        let engine: VPPlayerEngine
        let cinema: CinemaSettings
        let defaults: UserDefaults
        let publish: (CMTime) -> Void

        var toolsAreEnabled: Bool {
            SwiftUIViewDiagnosticHost.elements(host.rootView).contains {
                $0.accessibilityLabel == "Player Tools" && $0.accessibilityTraits.contains(.button)
                    && !$0.accessibilityTraits.contains(.notEnabled) && !$0.accessibilityFrame.isEmpty
            }
        }

        /// The forward skip button's label alone. Its value says why it is
        /// unavailable here: this itemless clock has no duration.
        func showsForwardSkip(_ seconds: Int) -> Bool {
            SwiftUIViewDiagnosticHost.elements(host.rootView).contains {
                $0.accessibilityLabel == "Forward \(seconds) seconds"
            }
        }

        func setControls(hide: Int, skip: Int) {
            var preferences = PlayerControlPreferences.standard
            preferences.hideAfterSeconds = hide
            preferences.seekInterval = skip
            defaults.set(preferences.encoded, forKey: PlayerControlPreferences.storageKey)
        }
    }

    @MainActor private func withPlayingWindow(_ player: StartupClock,
        run: @MainActor (PlayingWindow) async throws -> Void) async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        try await database.setSetting(key: SettingsKeys.playerPlaybackMode, value: PlayerPlaybackMode.apple.rawValue)
        try await database.setSetting(key: SettingsKeys.subtitleAutoSearch, value: "false")
        let app = AppState(database: database, secretStore: TestSecretStore(), testHooks: .init())
        let engine = VPPlayerEngine()
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).mp4")
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let stream = StreamInfo(streamURL: file, quality: .hd1080p, codec: .h264, audio: .unknown,
            source: .webDL, hdr: .sdr, fileName: "Station.mp4", sizeBytes: nil, debridService: "local")
        let request = PlayerSessionRequest(stream: stream, availableStreams: [stream],
            mediaTitle: "Station", mediaId: "station")
        app.activePlayerSession = request
        player.isMuted = true
        player.volume = 0
        let domain = "window-observation-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        var tearingDown = false
        let cinema = CinemaSettings(loadPersisted: false, defaults: defaults)
        var controls = PlayerControlPreferences.standard
        controls.hideAfterSeconds = 0
        defaults.set(controls.encoded, forKey: PlayerControlPreferences.storageKey)
        var prepares = 0
        var tick: ((CMTime) -> Void)?
        let view = PlayerView(stream: stream, availableStreams: [stream], mediaTitle: request.mediaTitle,
            mediaId: request.mediaId, sessionID: request.id, sessionRequest: request,
            prepareAVPlayerSessionOverride: { selected in
                prepares += 1
                return PreparedPlaybackSession(engineKind: .avPlayer, streamURL: selected.streamURL,
                    avPlayer: player, playbackSession: nil, playbackRequest: nil)
            }, waitUntilAVPlayerReadyOverride: { _, update in
                player.advance()
                update(.playing, nil)
            }, avTimeObserverHooks: .init(addPeriodicTimeObserver: { _, _, callback in
                tick = callback
                return NSObject()
            }, removeTimeObserver: { _, _ in tick = nil }))
            .environment(app).environment(engine).environment(cinema)
            .environment(\.closeBrowserHostedPlayback, { session in
                if !tearingDown || session != request.id { Issue.record("Unexpected player close") }
            })
            .defaultAppStorage(defaults).environment(\.artworkDemandSuspended, true)
            .frame(width: 1100, height: 680)
        let host = SwiftUIViewDiagnosticHost.LiveHost(view, width: 1100, height: 680)
        defer { tearingDown = true; host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { tick != nil && engine.playbackState == .playing })
        let publish = try #require(tick)
        publish(player.currentTime())
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { engine.currentTime == 1 && engine.isPlaying })
        try await run(.init(host: host, engine: engine, cinema: cinema, defaults: defaults, publish: publish))
        #expect(prepares == 1)
    }

    @MainActor @Test func switchingToNeverKeepsTheWindowControlsThroughAnAlreadyScheduledHide() async throws {
        try await withPlayingWindow(StartupClock()) { held in
            // The skip label acknowledges each new preference value in the real dock.
            try #require(await SwiftUIViewDiagnosticHost.waitUntil { held.toolsAreEnabled })
            held.setControls(hide: 3, skip: 15)
            try #require(await SwiftUIViewDiagnosticHost.waitUntil {
                held.showsForwardSkip(15)
            })
            held.setControls(hide: 0, skip: 30)
            try #require(await SwiftUIViewDiagnosticHost.waitUntil {
                held.showsForwardSkip(30) && held.toolsAreEnabled
            })
            // The comparison player arms a later deadline. Seeing it actually
            // hide proves an idle interval passed without a fixed test sleep.
            try await withPlayingWindow(StartupClock()) { ordinary in
                try #require(await SwiftUIViewDiagnosticHost.waitUntil { ordinary.toolsAreEnabled })
                ordinary.setControls(hide: 3, skip: 15)
                try #require(await SwiftUIViewDiagnosticHost.waitUntil {
                    ordinary.showsForwardSkip(15) && ordinary.toolsAreEnabled
                })
                try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(7)) {
                    !ordinary.toolsAreEnabled || !held.toolsAreEnabled
                })
                #expect(!ordinary.toolsAreEnabled && held.toolsAreEnabled)
                #expect(ordinary.engine.isPlaying && held.engine.isPlaying)
                #expect(ordinary.host.rootView.window != nil && held.host.rootView.window != nil)
            }
        }
    }

    // Publish presentation dimensions without attaching a media item to an AVPlayer.
    private final class SizeItem: AVPlayerItem, @unchecked Sendable {
        private let lock = NSLock()
        private var reported = CGSize.zero
        override var presentationSize: CGSize { lock.withLock { reported } }
        func resize(_ size: CGSize) { lock.withLock { reported = size } }
    }

    private final class SizeClock: StartupClock, @unchecked Sendable {
        private let itemLock = NSLock()
        private var reported: AVPlayerItem?
        override var currentItem: AVPlayerItem? { itemLock.withLock { reported } }
        func report(_ item: AVPlayerItem?) { itemLock.withLock { reported = item } }
    }

    @MainActor @Test func aLateWindowSizeChangeAlsoReshapesTheCinemaScreen() async throws {
        let player = SizeClock()
        try await withPlayingWindow(player) { window in
            let item = SizeItem(asset: AVMutableComposition())
            player.report(item)
            defer { player.report(nil) }
            for (second, size) in [(2.0, CGSize(width: 960, height: 720)), (3.0, CGSize(width: 1920, height: 800))] {
                item.resize(size)
                player.advance(to: second)
                window.publish(player.currentTime())
                try #require(await SwiftUIViewDiagnosticHost.waitUntil {
                    window.engine.videoSize == size &&
                        abs(window.cinema.videoAspectRatio - Double(size.width / size.height)) < 0.0001
                })
            }
            item.resize(.zero)
            player.advance(to: 4)
            window.publish(player.currentTime())
            try #require(await SwiftUIViewDiagnosticHost.waitUntil { window.engine.currentTime == 4 })
            #expect(abs(window.cinema.videoAspectRatio - 2.4) < 0.0001)
        }
    }

    @MainActor @Test func aStallAfterAConfirmedFrameUsesInlineFeedbackInsteadOfReopeningTheTitle() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        try await database.setSetting(key: SettingsKeys.playerPlaybackMode, value: PlayerPlaybackMode.apple.rawValue)
        try await database.setSetting(key: SettingsKeys.subtitleAutoSearch, value: "false")
        let app = AppState(database: database, secretStore: TestSecretStore(), testHooks: .init())
        let engine = VPPlayerEngine()
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).mp4")
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let stream = StreamInfo(streamURL: file, quality: .hd1080p, codec: .h264, audio: .unknown,
            source: .webDL, hdr: .sdr, fileName: "Station.mp4", sizeBytes: nil, debridService: "local")
        let request = PlayerSessionRequest(stream: stream, availableStreams: [stream],
            mediaTitle: "Station", mediaId: "station")
        app.activePlayerSession = request
        let player = StartupClock()
        player.isMuted = true
        player.volume = 0
        let domain = "stall-transition-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        var tearingDown = false
        var admit = false
        var prepares = 0
        var tick: ((CMTime) -> Void)?
        let view = PlayerView(stream: stream, availableStreams: [stream], mediaTitle: request.mediaTitle,
            mediaId: request.mediaId, sessionID: request.id, sessionRequest: request,
            prepareAVPlayerSessionOverride: { selected in
                prepares += 1
                guard await SwiftUIViewDiagnosticHost.waitUntil({ admit || tearingDown }), !tearingDown else {
                    throw CancellationError()
                }
                return PreparedPlaybackSession(engineKind: .avPlayer, streamURL: selected.streamURL,
                    avPlayer: player, playbackSession: nil, playbackRequest: nil)
            }, waitUntilAVPlayerReadyOverride: { _, update in
                player.advance()
                update(.playing, nil)
            }, avTimeObserverHooks: .init(addPeriodicTimeObserver: { _, _, callback in
                tick = callback
                return NSObject()
            }, removeTimeObserver: { _, _ in tick = nil }))
            .environment(app).environment(engine).environment(CinemaSettings(loadPersisted: false, defaults: defaults))
            .environment(\.closeBrowserHostedPlayback, { session in
                if !tearingDown || session != request.id { Issue.record("Unexpected player close") }
            })
            .defaultAppStorage(defaults).environment(\.artworkDemandSuspended, true)
            .frame(width: 1100, height: 680)
        let host = SwiftUIViewDiagnosticHost.LiveHost(view, width: 1100, height: 680)
        defer { tearingDown = true; host.close() }
        func opening() -> Bool {
            SwiftUIViewDiagnosticHost.elements(host.rootView).contains {
                $0.accessibilityTraits.contains(.header) && $0.accessibilityLabel == "Station"
            }
        }
        func rebuffering() -> Bool {
            host.accessibleText().contains { $0.contains("Apple's player") && $0.contains("Buffering") }
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { prepares == 1 && opening() })
        #expect(!rebuffering())
        admit = true
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { tick != nil && engine.playbackState == .playing })
        let publish = try #require(tick)
        publish(player.currentTime())
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { engine.currentTime == 1 && !opening() })
        player.waiting = true
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { engine.playbackState == .buffering && rebuffering() })
        #expect(!opening() && engine.isPlaybackRequested)
        player.waiting = false
        player.advance(to: 2)
        publish(player.currentTime())
        try #require(await SwiftUIViewDiagnosticHost.waitUntil {
            engine.currentTime == 2 && engine.playbackState == .playing && !rebuffering()
        })
        #expect(!opening() && prepares == 1 && player.currentItem == nil)
    }

    @MainActor @Test func cancellingAnOpeningReappliesTheTitleOffsetToTheResetEngine() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let app = AppState(database: database, secretStore: TestSecretStore(), testHooks: .init())
        try await database.setSetting(key: SettingsKeys.playerPlaybackMode, value: PlayerPlaybackMode.apple.rawValue)
        try await database.setSetting(key: SettingsKeys.subtitleAutoSearch, value: "false")
        try await database.setSetting(key: SettingsKeys.subtitleOffsetMilliseconds, value: "-250")
        let key = try #require(PlayerSubtitleSyncPolicy.titleKey(imdbId: nil, mediaTitle: "Station"))
        let saved = try await app.settingsManager.savePlayerSubtitleTiming(500, forTitleKey: key)
        try #require(saved)
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).mp4")
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let stream = StreamInfo(streamURL: file, quality: .hd1080p, codec: .h264, audio: .unknown,
            source: .webDL, hdr: .sdr, fileName: "Station.mp4", sizeBytes: nil, debridService: "local")
        let request = PlayerSessionRequest(stream: stream, availableStreams: [stream],
            mediaTitle: "Station", mediaId: "station")
        app.activePlayerSession = request
        let engine = VPPlayerEngine()
        let domain = "offset-reset-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        var tearingDown = false
        var sourceBeforeCancellation: UUID?
        let view = PlayerView(stream: stream, availableStreams: [stream], mediaTitle: request.mediaTitle,
            mediaId: request.mediaId, sessionID: request.id, sessionRequest: request,
            prepareAVPlayerSessionOverride: { _ in
                let loaded = await SwiftUIViewDiagnosticHost.waitUntil { engine.subtitleOffset == 0.5 }
                if !loaded { Issue.record("Title offset was not loaded before cancellation") }
                sourceBeforeCancellation = engine.transportTools.source
                throw CancellationError()
            })
            .environment(app).environment(engine).environment(CinemaSettings(loadPersisted: false, defaults: defaults))
            .environment(\.closeBrowserHostedPlayback, { session in
                if !tearingDown || session != request.id { Issue.record("Unexpected player close") }
            })
            .defaultAppStorage(defaults).environment(\.artworkDemandSuspended, true)
            .frame(width: 1100, height: 680)
        let host = SwiftUIViewDiagnosticHost.LiveHost(view, width: 1100, height: 680)
        defer { tearingDown = true; host.close() }
        // A new transport owner proves cleanup ran; merely reading the saved offset would pass before reset.
        let reset = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(6)) {
            guard let previous = sourceBeforeCancellation else { return false }
            return engine.transportTools.source != previous
        }
        try #require(reset)
        #expect(app.activePlayerSession?.id == request.id)
        #expect(engine.subtitleOffset == 0.5)
        let track = try engine.addEmbeddedTextCopy(.init(cues: [.init(id: 1, startTime: 4, endTime: 5, text: "Gate")]),
                                                   session: request.id, track: 1, name: "English", language: "en")
        engine.selectSubtitleTrack(track)
        engine.updateSubtitleText(at: 3.5)
        #expect(engine.currentSubtitleText == "Gate")
        engine.updateSubtitleText(at: 4.5)
        #expect(engine.currentSubtitleText == nil)
    }

    @MainActor @Test(arguments: [false, true])
    func playbackStartupUsesTheSavedChoiceAndCanRetryAnUnreadableStore(initiallyReadable: Bool) async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        // Keep history and the player session healthy. Only the preferences
        // store is unavailable until its schema has been installed.
        let preferences = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        let secrets = TestSecretStore()
        let settings = SettingsManager(database: preferences, secretStore: secrets)
        func saveAppleChoice() async throws {
            try await preferences.migrate()
            try await preferences.setSetting(key: SettingsKeys.subtitleAutoSearch, value: "false")
            try await preferences.setSetting(key: SettingsKeys.playerPlaybackMode, value: PlayerPlaybackMode.apple.rawValue)
            let saved = try await settings.getString(key: SettingsKeys.playerPlaybackMode)
            try #require(saved == PlayerPlaybackMode.apple.rawValue)
        }
        if initiallyReadable {
            try await saveAppleChoice()
        } else {
            await #expect(throws: (any Error).self) {
                _ = try await settings.getString(key: SettingsKeys.playerPlaybackMode)
            }
        }

        // A regular file is required for local launch admission, but the
        // injected AVPlayer has no item and never opens the placeholder.
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).mp4")
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let stream = StreamInfo(streamURL: file, quality: .hd1080p, codec: .h264, audio: .unknown,
            source: .webDL, hdr: .sdr, fileName: "Station.mp4", sizeBytes: nil, debridService: "local")
        let request = PlayerSessionRequest(stream: stream, availableStreams: [stream],
            mediaTitle: "Station", mediaId: "station", episodeId: nil)
        let app = AppState(database: database, secretStore: secrets, settingsManager: settings)
        app.activePlayerSession = request
        let engine = VPPlayerEngine()
        let player = StartupClock()
        player.isMuted = true
        player.volume = 0
        let domain = "startup-mode.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        var prepared: [String] = []
        // This window borrows the browser scene. A standalone player would
        // request dismissal of that very scene on appearance.
        // Removing the host deliberately triggers the player's asynchronous
        // onDisappear close. Only that session may close, and only on teardown.
        let expectedSession = request.id
        var tearingDown = false
        let close: @MainActor @Sendable (UUID) -> Void = { session in
            if !tearingDown || session != expectedSession {
                Issue.record("Unexpected request to close the hosted player")
            }
        }
        let window = PlayerView(stream: stream, availableStreams: [stream], mediaTitle: request.mediaTitle,
            mediaId: request.mediaId, episodeId: nil, sessionID: request.id, sessionRequest: request,
            prepareAVPlayerSessionOverride: { selected in
                prepared.append(selected.id)
                return PreparedPlaybackSession(engineKind: .avPlayer, streamURL: selected.streamURL,
                    avPlayer: player, playbackSession: nil, playbackRequest: nil)
            }, waitUntilAVPlayerReadyOverride: { _, update in
                player.advance()
                update(.playing, nil)
            })
            .environment(app).environment(engine).environment(CinemaSettings(loadPersisted: false, defaults: defaults))
            .environment(\.closeBrowserHostedPlayback, close)
            .defaultAppStorage(defaults).environment(\.artworkDemandSuspended, true)
            .frame(width: 1_100, height: 680)
        let host = SwiftUIViewDiagnosticHost.LiveHost(window, width: 1_100, height: 680)
        defer {
            tearingDown = true
            host.close()
        }

        if !initiallyReadable {
            try #require(await SwiftUIViewDiagnosticHost.waitUntil {
                engine.playbackState == .failed && host.accessibleText().contains("Try Again")
            }, "\(host.accessibleText())")
            let error = try #require(engine.error)
            #expect(error.contains("saved playback engine") && error.contains("Retry"))
            #expect(app.activePlayerSession?.id == request.id)
            #expect(prepared.isEmpty && player.currentItem == nil)
            try await saveAppleChoice()
            let retried = host.activate("Try Again")
            try #require(retried)
        }
        let started = await SwiftUIViewDiagnosticHost.waitUntil {
            engine.playbackState == .playing && !prepared.isEmpty
        }
        try #require(started, "Prepared \(prepared.count) times; phase=\(engine.playbackState); \(host.accessibleText())")
        #expect(prepared == [stream.id])
        #expect(player.receivedPlay)
        #expect(engine.error == nil && player.currentItem == nil)
        #expect(app.activePlayerSession?.id == request.id)
        #expect(!app.isMainWindowSuppressedForPlayer)
        #expect(host.rootView.window?.windowScene != nil)
    }
    #endif

    // Startup failure and Retry are exercised above. The retained route,
    // live revision and intermediate cleanup flags are not visible after Retry.
    @Test func playbackReadFailureIsActionableNotAnInventedPreference() throws {
        let source = try read("VPStudio/Views/Windows/Player/PlayerView.swift")
        let start = try #require(source.range(of: "private func loadPlayerPlaybackMode()"))
        let end = try #require(source.range(of: "private func loadPlayerEngineStrategy()", range: start.upperBound..<source.endIndex))
        let load = source[start.lowerBound..<end.lowerBound]
        #expect(source.contains("retained: retainedPlaybackMode, preferenceRevision: { playbackModeRevision }"))
        // The failure itself (its own message and retry, no engine, the session kept) is behavioural in
        // PlayerWindowBehaviourTests.anUnreadablePlaybackSettingFailsWithItsOwnMessageAndKeepsTheSession.
        // Reusing the mode read for this source (retained, by revision) has no behavioural route yet.
        _ = load
    }

    private func explanation(native: Bool = false, active: PlayerEngineKind?, saved: PlayerPlaybackMode?,
                             preparing: Bool = false, admits: Bool = true) -> String? {
        PlayerAppleTheaterPolicy.viewingExplanation(nativePlayback: native, activeEngine: active,
            savedMode: saved, isPreparing: preparing, sourceAdmitsAVPlayer: admits)
    }

    private func read(_ path: String) throws -> String {
        let root = TestSourceTree.url(#filePath).resolvingSymlinksInPath()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }
}

@Suite("Loaded caption ownership while expanding")
struct PlayerLoadedCaptionExpansionTests {
    private struct Selection: Equatable {
        let trackID: Int
        let revision: UInt64
    }

    @Test func aCaptionChosenDuringTheMoveRetiresAnUncaptionedOffer() {
        let requested: Selection? = nil
        #expect(PlayerLoadedCaptionExpansionPolicy.stillOwns(requested, current: nil) { false })
        let current = Selection(trackID: 4, revision: 1)
        #expect(!PlayerLoadedCaptionExpansionPolicy.stillOwns(requested, current: current) { true })
    }

    @Test func aDifferentImportOrNewRevisionRetiresThePreparedCaption() {
        let requested = Selection(trackID: 4, revision: 1)
        #expect(PlayerLoadedCaptionExpansionPolicy.stillOwns(requested, current: requested) { true })
        #expect(!PlayerLoadedCaptionExpansionPolicy.stillOwns(requested, current: Selection(trackID: 5, revision: 2)) { true })
        #expect(!PlayerLoadedCaptionExpansionPolicy.stillOwns(requested, current: Selection(trackID: 4, revision: 2)) { true })
        #expect(!PlayerLoadedCaptionExpansionPolicy.stillOwns(requested, current: nil) { true })
    }

    @Test func theChosenCaptionRequiresCurrentTimingButAnOptionalMenuDoesNot() {
        let requested = Selection(trackID: 4, revision: 1)
        #expect(!PlayerLoadedCaptionExpansionPolicy.stillOwns(requested, current: requested) { false })
        var reads = 0
        #expect(PlayerLoadedCaptionExpansionPolicy.stillOwns(nil as Selection?, current: nil) {
            reads += 1
            return false
        })
        #expect(reads == 0)
    }

    @Test func theActualAVKitTransitionRetainsTheCaptionOwnershipCheckAcrossSuspension() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let folder = root.appendingPathComponent("VPStudio/Views/Windows/Player")
        let player = try String(contentsOf: folder.appendingPathComponent("PlayerView.swift"), encoding: .utf8)
        let presentation = try String(contentsOf: folder.appendingPathComponent("NativeApplePlayerPresentation.swift"), encoding: .utf8)
        let start = try #require(player.range(of: "private func openAppleEnvironmentFromSystemPicker("))
        let present = try #require(player.range(of: "let opened = await nativeApplePlayer.present(", range: start.upperBound..<player.endIndex))
        let captionOwner = try #require(player.range(of: "ownsCaptionSelection: {", range: present.upperBound..<player.endIndex))
        let prepare = player[start.upperBound..<present.lowerBound]
        let liveCheck = player[present.upperBound..<captionOwner.lowerBound]
        #expect(prepare.contains("let selectedLoadedSubtitle = engine.externalSubtitleTimingSelection"))
        #expect(prepare.contains("engine.ownsNativeLoadedSubtitleSnapshot($0)"))
        #expect(liveCheck.contains("canContinue: {") && liveCheck.contains("&& ownsLoadedSubtitleSelection()"))
        let transition = try #require(presentation.range(of: "let result = await requestExpandedExperience(controller, canStart: canContinue)"))
        let recoverBeforeRestore = try #require(presentation.range(of: "if Task.isCancelled || !canContinue() {",
            range: transition.upperBound..<presentation.endIndex))
        let restore = try #require(presentation.range(of: "restoreInitialExpandedCaption(loadedText)",
            range: recoverBeforeRestore.upperBound..<presentation.endIndex))
        let refresh = try #require(presentation.range(of: "await refreshPausedEntryCaption(loadedText,",
            range: restore.upperBound..<presentation.endIndex))
        let recoverBeforePublish = try #require(presentation.range(of: "if Task.isCancelled || !canContinue() {",
            range: refresh.upperBound..<presentation.endIndex))
        let publish = try #require(presentation.range(of: "isPresented = experience.experience == .expanded",
            range: recoverBeforePublish.upperBound..<presentation.endIndex))
        for region in [presentation[recoverBeforeRestore.upperBound..<restore.lowerBound],
                       presentation[recoverBeforePublish.upperBound..<publish.lowerBound]] {
            #expect(region.contains("await recoverCancelledExpansion("))
            #expect(region.contains("return false"))
        }
        #expect(presentation[restore.upperBound..<refresh.lowerBound].contains("if !Task.isCancelled, canContinue(), restored.rate == 0"))
        let dispatch = try #require(presentation.range(of: "func requestExpandedExperience("))
        let starts = try #require(presentation.range(of: "return await transition(experience, .expanded)",
            range: dispatch.upperBound..<presentation.endIndex))
        #expect(presentation[dispatch.upperBound..<starts.lowerBound].contains("canStart(),"))
    }
}
