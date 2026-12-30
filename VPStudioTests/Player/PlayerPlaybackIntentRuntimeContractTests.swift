import Foundation
import Testing
@testable import VPStudio

@Suite("Player Playback Intent Runtime Contracts")
struct PlayerPlaybackIntentRuntimeContractTests {
    @Test
    func nativeUserSeekingDoesNotLandOnAnEarlierIntroKeyframe() throws {
        let source = try playbackIntentSource("VPStudio/Views/Windows/Player/PlayerView.swift")
        let start = try #require(source.range(of: "private func seek(to time: TimeInterval, showsNativeSeekFeedback:"))
        let end = try #require(source.range(of: "private func togglePlayPause()", range: start.upperBound..<source.endIndex))
        let body = String(source[start.lowerBound..<end.lowerBound])
        #expect(body.contains("toleranceBefore: .zero, toleranceAfter: .zero"))
    }

    @Test
    func nativeAutomaticSelectionUsesTheSameSavedLanguagesAsTheTrackPicker() throws {
        let source = try playbackIntentSource("VPStudio/Views/Windows/Player/PlayerView.swift")
        #expect(source.contains("configureAVMediaSelectionPreferences(for: player)"))
        #expect(source.contains("preferredLanguages: audioLanguages, preferredMediaCharacteristics: audioCharacteristics"))
        #expect(source.contains("for: titlePlaybackPreferences.audio, system: PlayerNativeAudioPolicy.systemPreferredCharacteristics()"))
        #expect(source.contains("preferredLanguages: subtitleLanguages, preferredMediaCharacteristics: PlayerNativeSubtitlePolicy.preferredCharacteristics("))
        #expect(source.contains("for: titlePlaybackPreferences.subtitle, systemWantsSDH: systemClosedCaptioningEnabled"))
        #expect(source.contains("forMediaCharacteristic: .audible"))
        #expect(source.contains("forMediaCharacteristic: .legible"))
        #expect(source.contains("let subtitleLanguages = (titlePlaybackPreferences.subtitle?.preferredLanguageIdentifier).map { [$0] } ?? defaults.subtitles"))
        #expect(source.contains("let preferredSubtitleLanguages = (titlePlaybackPreferences.subtitle?.preferredLanguageIdentifier).map { [$0] } ?? defaults.subtitles"))
        let start = try #require(source.range(of: "private func configureAVMediaSelectionPreferences("))
        let end = try #require(source.range(of: "private func refreshAVMediaOptions(", range: start.upperBound..<source.endIndex))
        #expect(!source[start.lowerBound..<end.lowerBound].contains("await"))
        #expect(source.contains("readsNewLanguageDefaults: Bool = false"))
        #expect(source.contains("if readsNewLanguageDefaults,\n           let snapshot = try? await PlayerTitlePreferenceLoader.Snapshot.read(key: nil"))
        #expect(source.contains("let defaults = refreshedDefaults ?? playbackTrackLanguageDefaults"))
    }

    @Test
    func compatibilitySeekingUsesExplicitPlaybackIntentInsteadOfAutoplayDefault() throws {
        let source = try playbackIntentSource("VPStudio/Views/Windows/Player/PlayerView.swift")
        let seekStart = try #require(source.range(of: "private func seek(to time: TimeInterval, showsNativeSeekFeedback:"))
        let seekEnd = try #require(source.range(of: "private func togglePlayPause()", range: seekStart.upperBound..<source.endIndex))
        let body = String(source[seekStart.lowerBound..<seekEnd.lowerBound])
        #expect(body.contains("if !isPlaybackRequestedByUser { pausedSeekFrameState = .waiting(target) }"))
        #expect(body.contains("session.seek(to: target) { finished in"))
        #expect(body.contains("guard ksPausedSeekRequestID == requestID,"))
        let owner = try #require(body.range(of: "isCurrentPlaybackSession(coordinator), playbackSession === session"))
        let play = try #require(body.range(of: "if isPlaybackRequestedByUser, !session.isInterrupted { session.play() }"))
        #expect(owner.lowerBound < play.lowerBound)
        #expect(!body.contains("session.seek(to: target, autoplay:"))
    }

    @Test
    func compatibilityBitmapSwitchUsesTheOwnedTrackAndPendingClockWithoutSeeking() throws {
        let source = try playbackIntentSource("VPStudio/Views/Windows/Player/PlayerView.swift")
        let start = try #require(source.range(of: "private func selectKSSubtitle("))
        let end = try #require(source.range(of: "private func selectExternalSubtitle(", range: start.upperBound..<source.endIndex))
        let body = source[start.lowerBound..<end.lowerBound]
        let track = try #require(body.range(of: "choice.owns($0, in: scope)"))
        let select = try #require(body.range(of: "model.select(subtitleInfo)"))
        let draw = try #require(body.range(of: "case let .waiting(target): model.update(at: target)"))
        #expect(track.lowerBound < select.lowerBound)
        #expect(select.lowerBound < draw.lowerBound)
        #expect(!body.contains("seek(to:"))
    }

    @Test
    @MainActor
    func sharedEngineSnapshotDrivesTheSamePolicyAsWindowControls() {
        let engine = VPPlayerEngine()
        engine.playbackState = .buffering
        engine.isPlaybackRequested = true
        engine.isPlaying = false

        let waiting = PlayerPlayPauseControlState.from(
            playbackState: engine.playbackState,
            isPlaybackRequested: engine.isPlaybackRequested,
            isCurrentlyPlaying: engine.isPlaying,
            hasPlaybackEnded: engine.hasPlaybackEnded
        )
        #expect(waiting == .buffering)
        #expect(waiting.action == .pause)

        engine.isPlaybackRequested = false
        let paused = PlayerPlayPauseControlState.from(
            playbackState: engine.playbackState,
            isPlaybackRequested: engine.isPlaybackRequested,
            isCurrentlyPlaying: engine.isPlaying,
            hasPlaybackEnded: engine.hasPlaybackEnded
        )
        #expect(paused == .paused)
        #expect(paused.action == .play)
    }

    @Test
    func playerViewUsesOneResolvedStateForPresentationAndCommands() throws {
        let source = try playbackIntentSource("VPStudio/Views/Windows/Player/PlayerView.swift")

        #expect(source.contains("private var playPauseControlState: PlayerPlayPauseControlState"))
        #expect(source.contains("isPlaybackRequested: isPlaybackRequestedByUser"))
        #expect(source.contains("hasPlaybackEnded: engine.hasPlaybackEnded"))
        #expect(source.contains("let action = playPauseControlState.action"))
        #expect(source.contains("case .pause:\n            pausePlaybackFromUser()"))
        #expect(source.contains("case .retry:\n            retryPlayback()"))
        #expect(!source.contains("if layer.state.isPlaying {"))
        #expect(!source.contains("if avPlayer.timeControlStatus == .playing || avPlayer.rate > 0 {"))
    }

    @Test
    func intentIsPublishedToImmersiveControlsAndSurvivesInternalFailoverCleanup() throws {
        let player = try playbackIntentSource("VPStudio/Views/Windows/Player/PlayerView.swift")
        let immersive = try playbackIntentSource("VPStudio/Views/Immersive/ImmersivePlayerControlsView.swift")
        let engine = try playbackIntentSource("VPStudio/Services/Player/State/VPPlayerEngine.swift")

        #expect(player.contains("engine.isPlaybackRequested = isRequested"))
        #expect(player.contains("resetPlaybackIntent: Bool = true"))
        #expect(player.contains("cleanupPlayback(clearSession: false, resetPlaybackIntent: false)"))
        #expect(immersive.contains("isPlaybackRequested: engine.isPlaybackRequested"))
        #expect(immersive.contains("PlayerControlPresentationMapper.playPause(for: playPauseControlState)"))
        #expect(!immersive.contains("engine.isPlaying ? \"pause.fill\" : \"play.fill\""))
        #expect(!immersive.contains(".accessibilityLabel(engine.isPlaying ? \"Pause\" : \"Play\")"))
        #expect(engine.contains("var isPlaybackRequested = false"))
        #expect(engine.contains("var playbackState: PlayerPlaybackState = .preparing"))
        #expect(engine.contains("var hasPlaybackEnded = false"))
    }

    @Test
    func explicitStartupPauseKeepsTransportAvailableWithoutLoadingCopy() throws {
        let player = try playbackIntentSource("VPStudio/Views/Windows/Player/PlayerView.swift")
        let overlay = try playbackIntentSource("VPStudio/Views/Windows/Player/PlayerStartupStateOverlayView.swift")

        #expect(player.contains("isPlaybackRequested: isPlaybackRequestedByUser"))
        #expect(player.contains("if isPlaybackRequestedByUser,"))
        #expect(player.contains("activePreparePlaybackID = nil"))
        #expect(player.contains("playbackMessage = \"Paused\""))
        // Shared policy keeps loading copy out of an explicitly paused player
        // and suppresses the stage badge while the startup overlay owns status.
        #expect(overlay.contains("&& !hasPlayedOnce"))
        #expect(overlay.contains("isPlaybackRequested"))
        #expect(overlay.contains("private var isLoading: Bool"))
        #expect(overlay.contains("} else if isLoading {"))
    }
}

private func playbackIntentSource(_ relativePath: String) throws -> String {
    var root = TestSourceTree.url(#filePath).deletingLastPathComponent()
    while !FileManager.default.fileExists(atPath: root.appendingPathComponent("Package.swift").path) {
        let parent = root.deletingLastPathComponent()
        if parent.path == root.path { break }
        root = parent
    }
    return try String(contentsOf: root.appendingPathComponent(relativePath), encoding: .utf8)
}
