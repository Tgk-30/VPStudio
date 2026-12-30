#if os(visionOS)
import AVFoundation
import Foundation
import MediaPlayer
import Observation
import os
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

/// What the player window does, read from a mounted player (silent,
/// video-only local file, muted output, isolated store) or a mounted
/// timeline. Replaces source-text checks in PlayerTheaterAndChromeTests and
/// PlayerTransportLayoutRegressionTests.
@MainActor
@Suite("Player window behaviour", .serialized, .timeLimit(.minutes(5)))
struct PlayerWindowBehaviourTests {
    struct Mounted: CustomReflectable {
        /// As in QuietTestDescriptions: a failed check must not print the mounted player.
        nonisolated var customMirror: Mirror { Mirror(self, children: EmptyCollection<Mirror.Child>()) }
        let host: SwiftUIViewDiagnosticHost.LiveHost
        let engine: VPPlayerEngine
        let state: AppState
        let request: PlayerSessionRequest
        let frame: PlayerWindowFrame
        /// The player's own preference store, read live through @AppStorage.
        let defaults: UserDefaults
        let finish: () -> Void
    }

    private final class Closing { var allowed = false }

    /// The player on a silent local file, NativeMediaAuthoredChapters.mkv by
    /// default (one H.264 stream, no audio). The dock stays up unless the
    /// test passes a hide delay. The player fills `frame`, which a test can
    /// narrow inside a window that keeps the starting size.
    private func mountPlayer(title: String = "Harbor", width: CGFloat = 1280, height: CGFloat = 720,
                             fixture: String = "NativeMediaAuthoredChapters.mkv", fileURL: URL? = nil, remote: StreamInfo? = nil,
                             alternates: [String] = [],
                             mode: PlayerPlaybackMode = .ksPlayerDirect, waitsForPlayback: Bool = true,
                             startsAtBeginning: Bool = true,
                             beforeMount: (AppState) async throws -> Void = { _ in },
                             immersive: ImmersiveSpaceActions? = nil,
                             teardown: PlayerTeardownRecorder? = nil, closes: Bool = false,
                             dockRows: PlayerDockRowRecorder? = nil,
                             textSize: DynamicTypeSize = .large,
                             episodeId: String? = nil,
                             looksForNext: EpisodePlaybackCoordinate? = nil,
                             savedNext: String? = nil,
                             savedSpeed: Float? = nil,
                             testHooks: AppState.TestHooks = .init(),
                             offersWindowShape: Bool = false,
                             appleReadiness: (@MainActor () async -> Void)? = nil,
                             headset: PlayerHeadset? = nil,
                             configure: (inout PlayerControlPreferences) -> Void = { $0.hideAfterSeconds = 0 })
        async throws -> Mounted {
        // The next episode, saved on the device.
        let nextFolder = FileManager.default.temporaryDirectory.appendingPathComponent("next-\(UUID().uuidString)", isDirectory: true)
        let state: AppState
        if let savedNext, let looksForNext {
            let database = IsolatedAppState.migratedDatabase()
            try FileManager.default.createDirectory(at: nextFolder, withIntermediateDirectories: true)
            let source = try NativeEngineFixtures.url(savedNext)
            let file = nextFolder.appendingPathComponent(source.lastPathComponent)
            try FileManager.default.copyItem(at: source, to: file)
            let bytes = Int64(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
            try await database.saveDownloadTask(DownloadTask(id: "next", mediaId: "harbor",
                episodeId: "harbor-s\(looksForNext.season)e\(looksForNext.episode + 1)",
                fileName: file.lastPathComponent, status: .completed, bytesWritten: bytes, totalBytes: bytes,
                destinationPath: file.path, mediaTitle: title, mediaType: "series",
                seasonNumber: looksForNext.season, episodeNumber: looksForNext.episode + 1))
            try await database.setSetting(key: SettingsKeys.autoPlayNext, value: "false")
            state = IsolatedAppState.make(database: database, downloadManager: DownloadManager(database: database,
                downloadsDirectory: nextFolder, resumePersistedDownloadsOnInit: false), testHooks: testHooks)
        } else {
            state = IsolatedAppState.make(testHooks: testHooks)
        }
        try await state.database.setSetting(key: SettingsKeys.subtitleAutoSearch, value: "false")
        try await state.database.setSetting(key: SettingsKeys.playerPlaybackMode, value: mode.rawValue)
        if let savedSpeed {
            // As a viewer who last watched this title at that speed.
            let key = try #require(PlayerTitlePreferences.storageKey(mediaID: "harbor", episodeID: episodeId))
            try await state.settingsManager.savePlayerTitlePreferences(.init(playbackRate: savedSpeed), forKey: key)
        }
        try await beforeMount(state)
        let stream = try remote ?? StreamInfo.nativeLocal(try fileURL ?? NativeEngineFixtures.url(fixture))
        let streams = [stream] + (try alternates.map { StreamInfo.nativeLocal(try NativeEngineFixtures.url($0)) })
        var request = PlayerSessionRequest(stream: stream, availableStreams: streams, mediaTitle: title, mediaId: "harbor",
                                           episodeId: episodeId)
        if remote == nil || remote?.managedDownloadID != nil {
            request.playbackScope = .downloadsOnly
            if startsAtBeginning { request.initialDownloadedStart = .beginning }
        }
        request.pendingNextEpisodeLookup = looksForNext
        state.activePlayerSession = request
        let engine = VPPlayerEngine()
        let domain = "player-window-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defaults.set(PlayerOutputPreference.standard.togglingMute().encoded, forKey: PlayerOutputPreference.storageKey)
        var controls = PlayerControlPreferences.standard
        configure(&controls)
        defaults.set(controls.encoded, forKey: PlayerControlPreferences.storageKey)
        let closing = Closing()
        closing.allowed = closes
        let frame = PlayerWindowFrame(width: width, height: height)
        let view = PlayerView(stream: stream, availableStreams: streams, mediaTitle: request.mediaTitle,
            mediaId: request.mediaId, episodeId: episodeId, sessionID: request.id, sessionRequest: request,
            // Apple's player: stands for the check that lets the opening report ready; the film already plays.
            waitUntilAVPlayerReadyOverride: appleReadiness.map { hold in { _, _ in await hold(); try Task.checkCancellation() } })
            .environment(state).environment(engine).environment(CinemaSettings(loadPersisted: false, defaults: defaults))
            .defaultAppStorage(defaults).environment(\.artworkDemandSuspended, true)
            .environment(\.immersiveSpaceActions, immersive)
            .environment(\.playerTeardownRecorder, teardown)
            .environment(\.playerDockRowRecorder, dockRows)
            .environment(\.dynamicTypeSize, textSize)
            // A player in the browser's window offers the window's shape only when that window
            // says it can be resized. Named by the frame, not a scene, so nothing is resized.
            .environment(\.resizablePlaybackHost, offersWindowShape ? ObjectIdentifier(frame) : nil)
            .environment(\.closeBrowserHostedPlayback, { session in
                if !closing.allowed || session != request.id { Issue.record("Unexpected player close") }
            })
        let host = SwiftUIViewDiagnosticHost.LiveHost(FramedPlayer(frame: frame, headset: headset, content: view), width: width, height: height)
        let mounted = Mounted(host: host, engine: engine, state: state, request: request, frame: frame, defaults: defaults) {
            closing.allowed = true
            host.close()
            defaults.removePersistentDomain(forName: domain)
            if savedNext != nil { try? FileManager.default.removeItem(at: nextFolder) }
        }
        guard waitsForPlayback else { return mounted }
        let playing = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            engine.isPlaying && engine.currentTime > 0
        }
        if !playing { mounted.finish() }
        try #require(playing, "the fixture never played")
        return mounted
    }

    /// The enabled button with this label. A hidden or changing dock can leave a disabled
    /// copy mounted, and activating that copy does nothing.
    private func button(_ host: SwiftUIViewDiagnosticHost.LiveHost, _ label: String) -> NSObject? {
        SwiftUIViewDiagnosticHost.elements(host.rootView).first {
            $0.accessibilityLabel == label && $0.accessibilityTraits.contains(.button)
                && !$0.accessibilityTraits.contains(.notEnabled)
        }
    }

    /// Enabled buttons with this label. A hidden dock stays mounted but
    /// disabled, so only enabled buttons are controls a person can use.
    private func liveButtons(_ host: SwiftUIViewDiagnosticHost.LiveHost, _ label: String) -> [NSObject] {
        SwiftUIViewDiagnosticHost.elements(host.rootView).filter {
            $0.accessibilityLabel == label && $0.accessibilityTraits.contains(.button)
                && !$0.accessibilityTraits.contains(.notEnabled)
        }
    }

    /// VPStudio Player's own answer, for a film that is ready and stands. "Playing" is what its session tells the system's
    /// controls, looked at every 50 ms; the clock is the one its pictures are shown by, read twice half a second apart.
    /// Not playing with the clock stopped: it waits for more of the file. The player's check at eight seconds stands aside
    /// then, and only the engine's own 25 s limit ends it. Playing with a clock that does not move: that check opens the
    /// film again; it looks once, so the same after a wait that outlasted it goes unnoticed (fixes lane, 24 December).
    /// Now Playing belongs to the whole app: the word holds only while no other test has a player mounted.
    private func engineAnswer(_ host: SwiftUIViewDiagnosticHost.LiveHost) async -> String {
        func surface(_ view: UIView) -> NativeEngineVideoView? {
            if let found = view as? NativeEngineVideoView { return found }
            for child in view.subviews { if let found = surface(child) { return found } }
            return nil
        }
        func look() -> String {
            let rate = MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] as? Float
            let word = rate.map { $0 > 0 ? "playing" : "not playing" } ?? "nothing said"
            let layer = surface(host.rootView)?.layer.sublayers?.compactMap { $0 as? AVSampleBufferDisplayLayer }.first
            guard let clock = layer?.sampleBufferRenderer.timebase else { return "\(word), no picture surface" }
            return "\(word), clock \(CMTimebaseGetTime(clock).seconds) at rate \(CMTimebaseGetRate(clock))"
        }
        let first = look()
        try? await Task.sleep(for: .milliseconds(500))
        return "\(first); half a second later \(look())"
    }

    // MARK: Play and pause

    /// Was compactVisualPlayButtonKeepsItsInteractionTarget: the transport's
    /// play button is a full 60 pt target that pauses and resumes the movie.
    @Test func thePlayButtonIsAFullSizeTargetThatPausesAndResumes() async throws {
        let player = try await mountPlayer()
        defer { player.finish() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { button(player.host, "Pause") != nil },
                     "\(player.host.accessibleText())")
        let pause = try #require(button(player.host, "Pause"))
        #expect(pause.accessibilityFrame.width >= VPSpace.minTapTarget - 1 && pause.accessibilityFrame.height >= VPSpace.minTapTarget - 1,
                "play target \(pause.accessibilityFrame)")
        try #require(pause.accessibilityActivate())
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            !player.engine.isPlaybackRequested && button(player.host, "Play") != nil
        }, "did not pause: requested=\(player.engine.isPlaybackRequested)")
        let play = try #require(button(player.host, "Play"))
        #expect(play.accessibilityFrame.width >= VPSpace.minTapTarget - 1 && play.accessibilityFrame.height >= VPSpace.minTapTarget - 1)
        try #require(play.accessibilityActivate())
        // Resuming waits for the engine, which is slow under load; it is not a fixed delay.
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) { player.engine.isPlaybackRequested },
                "did not resume: \(player.host.accessibleText())")
    }

    // MARK: Pause screen

    /// Headset feedback item 9: a viewer's pause in the movie window brings up the pause card
    /// ("Paused", the title, Resume) after its short delay, not at once; Resume hides it and
    /// plays again. PlayerPauseScreenTests covers the card mounted alone; this is the player.
    @Test func aViewersPauseShowsThePauseCardAndItsResumePlays() async throws {
        let player = try await mountPlayer()
        defer { player.finish() }
        func labels() -> [String] { SwiftUIViewDiagnosticHost.elements(player.host.rootView).compactMap(\.accessibilityLabel) }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { button(player.host, "Pause") != nil },
                     "\(player.host.accessibleText())")
        #expect(button(player.host, "Resume") == nil, "a pause card while playing: \(labels())")
        try #require(button(player.host, "Pause")?.accessibilityActivate() == true)
        // The card waits out PlayerPauseScreenPolicy.revealDelay, so it is not there yet.
        let atOnce = labels()
        #expect(!atOnce.contains("Resume"), "the card flashed up at once: \(atOnce)")

        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            !player.engine.isPlaybackRequested && button(player.host, "Resume") != nil
        }, "no pause card: requested=\(player.engine.isPlaybackRequested) \(labels())")
        let shown = labels()
        let elements = SwiftUIViewDiagnosticHost.elements(player.host.rootView)
        #expect(shown.contains { $0.caseInsensitiveCompare("Paused") == .orderedSame }, "\(shown)")
        #expect(elements.contains { $0.accessibilityLabel == "Harbor" && $0.accessibilityTraits.contains(.header) },
                "the card does not name the title: \(shown)")

        try #require(button(player.host, "Resume")?.accessibilityActivate() == true)
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            player.engine.isPlaybackRequested && button(player.host, "Resume") == nil
        }, "Resume did not play and hide the card: requested=\(player.engine.isPlaybackRequested) \(labels())")
    }

    /// U72: the player's own card, through two skips in a paused film. Taken away and put back it is missing for at least its
    /// own delay (0.9 s), so looks 30 ms apart over 1.5 s cannot miss that.
    @Test(.timeLimit(.minutes(1))) func skipsInAPausedFilmLeaveThePauseCardUp() async throws {
        let player = try await mountPlayer(fixture: "PGSRec709.mkv")
        defer { player.finish() }
        let forward = PlayerDockText.skip(backward: false, seconds: PlayerControlPreferences.standard.skipForwardSeconds, .english)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { button(player.host, "Pause") != nil })
        try #require(button(player.host, "Pause")?.accessibilityActivate() == true)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            !player.engine.isPlaybackRequested && button(player.host, "Resume") != nil
        }, "no pause card: \(player.host.accessibleText())")
        for press in 1...2 {
            let from = player.engine.currentTime
            try #require(liveButtons(player.host, forward).first?.accessibilityActivate() == true, "\(player.host.accessibleText())")
            var looks = 0, missing = 0
            let end = ContinuousClock.now + .milliseconds(1_500)
            while ContinuousClock.now < end {
                looks += 1
                if button(player.host, "Resume") == nil { missing += 1 }
                try await Task.sleep(for: .milliseconds(30))
            }
            print("U72_CARD press=\(press) looks=\(looks) missing=\(missing) from=\(from) to=\(player.engine.currentTime)")
            try #require(player.engine.currentTime > from + 5, "skip \(press) went nowhere: \(from) to \(player.engine.currentTime)")
            try #require(looks >= 5, "too few looks: \(looks)")
            #expect(missing == 0, "skip \(press): the card was gone in \(missing) of \(looks) looks")
        }
        try #require(button(player.host, "Resume")?.accessibilityActivate() == true)
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            player.engine.isPlaybackRequested && button(player.host, "Resume") == nil
        }, "Resume did not play after the skips")
    }

    // MARK: Redraw cost

    /// Headset feedback item 22 (lag): the player read its control preferences by parsing JSON
    /// dozens of times on every redraw. While a mounted movie plays for three seconds, its
    /// unchanged stored preferences are served from the cache, not decoded again. Without the
    /// cache this count grows by hundreds; the margin allows decodes by suites running alongside.
    @Test func aPlayingMovieDoesNotDecodeItsUnchangedPreferencesOnEveryRedraw() async throws {
        let player = try await mountPlayer()
        defer { player.finish() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { button(player.host, "Pause") != nil },
                     "\(player.host.accessibleText())")
        let start = player.engine.currentTime
        let before = PlayerControlPreferences.decodeCount
        try await Task.sleep(for: .seconds(3))
        let decodes = PlayerControlPreferences.decodeCount - before
        let advanced = player.engine.currentTime - start
        try #require(player.engine.isPlaying && advanced > 1, "the movie stopped: advanced \(advanced) s")
        #expect(decodes < 20, "\(decodes) preference decodes in 3 s of playback")
    }

    // MARK: Speed

    /// Was PlayerTheaterAndChromeTests.appSpeedIsPublishedBeforeTheNativePickerCanReadItBack: on
    /// AVPlayer, a speed chosen while paused becomes the player's default rate at once (so the
    /// system picker reads it back) without starting the movie; Play then runs at that speed.
    /// NativeLocalEmbeddedCaption.mp4: one H.264 stream and one mov_text track, no audio.
    @Test func aSpeedChosenWhilePausedIsTheMoviesRateWithoutStartingIt() async throws {
        let player = try await mountPlayer(fixture: "NativeLocalEmbeddedCaption.mp4", mode: .apple)
        defer { player.finish() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            player.state.activeAVPlayer != nil
        }, "the movie did not open in AVPlayer")
        let avPlayer = try #require(player.state.activeAVPlayer)
        avPlayer.isMuted = true
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { button(player.host, "Pause") != nil }, "\(player.host.accessibleText())")
        try #require(button(player.host, "Pause")?.accessibilityActivate() == true)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            !player.engine.isPlaybackRequested && avPlayer.rate == 0
        }, "did not pause: rate \(avPlayer.rate)")

        try #require(player.host.rootView.window?.rootViewController != nil)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { button(player.host, "Playback speed") != nil },
                     "no speed control: \(player.host.accessibleText())")
        try #require(button(player.host, "Playback speed")?.accessibilityActivate() == true)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
            player.host.menuText().contains { $0.contains("1.5") }
        }, "the speed menu did not open: \(player.host.menuText())")
        try #require(player.host.activateMenu(PlaybackStartDefaults.speedLabel(1.5))
                     || activatePresented(containing: "1.5", in: player.host), "\(player.host.menuText())")
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
            avPlayer.defaultRate == 1.5 && !player.host.isMenuOpen
        }, "default rate \(avPlayer.defaultRate)")
        #expect(avPlayer.rate == 0 && !player.engine.isPlaybackRequested, "choosing a speed started the movie: rate \(avPlayer.rate)")

        try #require(await SwiftUIViewDiagnosticHost.waitUntil { button(player.host, "Play") != nil })
        try #require(button(player.host, "Play")?.accessibilityActivate() == true)
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) { avPlayer.rate == 1.5 },
                "Play did not run at the chosen speed: rate \(avPlayer.rate)")
    }

    /// With PlayerViewDeepContractTests.initialCheckpointReadFailureStopsBeforeAnyEngineOrAudioStartup:
    /// when the saved position can't be read (the history table is unreadable in the test store),
    /// the opening stops with its own message and a retry, and no engine starts on a guessed position.
    @Test func anUnreadableSavedPositionStopsTheOpeningWithARetryAndNoEngine() async throws {
        let player = try await mountPlayer(waitsForPlayback: false, startsAtBeginning: false, beforeMount: { state in
            try await state.database.writeInTransaction {
                try $0.execute(sql: "ALTER TABLE watch_history RENAME TO fixture_unreadable_history")
            }
        })
        defer { player.finish() }
        let failed = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            player.host.accessibleText().contains { $0.contains(PlayerResumePromptPolicy.unavailableTitle) }
        }
        let shown = player.host.accessibleText()
        try #require(failed, "no saved-position failure: \(shown)")
        #expect(shown.contains { $0.hasPrefix("Try Again") || $0.hasPrefix("Retry") }, "no retry: \(shown)")
        try await Task.sleep(for: .milliseconds(500))
        #expect(!player.engine.isPlaying && player.engine.currentTime == 0 && player.state.activeAVPlayer == nil,
                "an engine started on a guessed position: playing \(player.engine.isPlaying), time \(player.engine.currentTime)")
        #expect(player.state.activePlayerSession?.id == player.request.id, "the session was cleared")
        #expect(shown.contains { $0.contains(PlayerResumePromptPolicy.retryMessage) }, "no retry explanation: \(shown)")

        // Once the position can be read again, Try Again opens the same file.
        try await player.state.database.writeInTransaction {
            try $0.execute(sql: "ALTER TABLE fixture_unreadable_history RENAME TO watch_history")
        }
        try #require(button(player.host, "Try Again")?.accessibilityActivate() == true, "no Try Again: \(shown)")
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            player.engine.isPlaying && player.engine.currentTime > 0
        }, "Try Again did not open the file: \(player.host.accessibleText())")
    }

    /// With PlayerTheaterPresentationTests.playbackReadFailureIsActionableNotAnInventedPreference:
    /// when the saved playback engine can't be read (the settings table is unreadable in the test
    /// store), the player says so with a retry, starts no engine and keeps its session.
    @Test func anUnreadablePlaybackSettingFailsWithItsOwnMessageAndKeepsTheSession() async throws {
        let player = try await mountPlayer(waitsForPlayback: false, beforeMount: { state in
            try await state.database.writeInTransaction {
                try $0.execute(sql: "ALTER TABLE app_settings RENAME TO fixture_unreadable_settings")
            }
        })
        defer { player.finish() }
        let failed = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            // The window shows the summary; the "saved playback engine" detail is on the details page.
            player.host.accessibleText().contains { $0.contains("Couldn’t load playback settings") }
        }
        let shown = player.host.accessibleText()
        try #require(failed, "no engine-setting failure: \(shown)")
        #expect(shown.contains { $0.hasPrefix("Try Again") || $0.hasPrefix("Retry") }, "no retry: \(shown)")
        #expect(!player.engine.isPlaying && player.state.activeAVPlayer == nil, "an engine started anyway")
        #expect(player.state.activePlayerSession?.id == player.request.id, "the session was cleared")
    }

    /// Was speedPopoverKeepsTheSharedAnchorAndExistingRateHandler: choosing a
    /// speed in the dock's speed menu sets the movie's rate, closes the menu
    /// and the control then reads the new speed.
    @Test func choosingASpeedSetsTheRateClosesTheMenuAndUpdatesTheControl() async throws {
        let player = try await mountPlayer()
        defer { player.finish() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { button(player.host, "Playback speed") != nil },
                     "no speed control in the dock: \(player.host.accessibleText())")
        try #require(player.host.rootView.window?.rootViewController != nil)
        try #require(button(player.host, "Playback speed")?.accessibilityActivate() == true)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
            player.host.menuText().contains { $0.contains("1.5") }
        }, "the speed menu did not open: \(player.host.menuText())")
        try #require(player.host.activateMenu(PlaybackStartDefaults.speedLabel(1.5))
                     || activatePresented(containing: "1.5", in: player.host), "\(player.host.menuText())")
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
            player.engine.playbackRate == 1.5 && !player.host.isMenuOpen
        }, "rate \(player.engine.playbackRate), menu open: \(player.host.isMenuOpen)")
        #expect(button(player.host, "Playback speed")?.accessibilityValue == PlayerDockText.speed(1.5, .english))
        #expect(player.engine.isPlaybackRequested)
    }

    /// Presses the button labelled `label` in whatever the player presented, the way a tap
    /// does. SwiftUI buttons answer accessibilityActivate. A UIKit bar button (a menu's
    /// toolbar Close) returns false there, as UIKit controls do, so that control gets one
    /// primary action instead. Returns nil once pressed, or what was found when nothing was.
    private func pressPresented(_ label: String, in host: SwiftUIViewDiagnosticHost.LiveHost) -> String? {
        var found: [String] = []
        // The dock's menus are panels in the window (PlayerDockPopover.swift); sheets still present.
        var groups: [[NSObject]] = [host.dockPanelElements()]
        var presented = host.rootView.window?.rootViewController?.presentedViewController
        while let controller = presented {
            if controller.isViewLoaded { groups.append(SwiftUIViewDiagnosticHost.elements(controller.view)) }
            presented = controller.presentedViewController
        }
        for group in groups {
            do {
                for element in group where element.accessibilityLabel == label {
                    let control = Self.control(for: element)
                    found.append("\(type(of: element)) traits=\(element.accessibilityTraits.rawValue) control=\(control.map { "\(type(of: $0)) enabled=\($0.isEnabled)" } ?? "none")")
                    guard !element.accessibilityTraits.contains(.notEnabled) else { continue }
                    if element.accessibilityActivate() { return nil }
                    if let control, control.isEnabled {
                        control.sendActions(for: control.allControlEvents.contains(.primaryActionTriggered)
                            ? .primaryActionTriggered : .touchUpInside)
                        return nil
                    }
                }
            }
        }
        return found.isEmpty ? "no element labelled \(label) in \(host.menuText())" : found.joined(separator: "; ")
    }

    private static func control(for element: NSObject) -> UIControl? {
        var view = (element as? UIView) ?? ((element as? UIAccessibilityElement)?.accessibilityContainer as? UIView)
        while let current = view {
            if let control = current as? UIControl { return control }
            view = current.superview
        }
        return nil
    }

    private func activatePresented(containing text: String, in host: SwiftUIViewDiagnosticHost.LiveHost) -> Bool {
        host.activateMenu(containing: text)
    }

    // MARK: Subtitles

    /// Was nativeSubtitleSheetHasACancelRouteWithoutChangingTheSelection: the
    /// subtitle page has a Done that returns to the movie and leaves the
    /// selected subtitle exactly as it was.
    ///
    /// Which page a film without subtitles opens (decided 2026-12-23): for the first seconds the
    /// player is still asking the file for its tracks, so a press opens the dock's panel, which
    /// says it is looking and then that there are none. An open panel is never exchanged for
    /// another page. Once the film is known to have none, a press opens the full list at once,
    /// where Find and Add File are, and not a panel with nothing to choose. The early press loses
    /// nothing: Add Subtitles in that panel opens the same full list.
    @Test func subtitlesDoneReturnsToTheMovieWithoutChangingTheSelection() async throws {
        let player = try await mountPlayer()
        defer { player.finish() }
        let before = player.engine.selectedSubtitleTrack
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { button(player.host, "Subtitles") != nil },
                     "\(player.host.accessibleText())")
        try #require(player.host.rootView.window?.rootViewController != nil)
        try #require(button(player.host, "Subtitles")?.accessibilityActivate() == true)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { player.host.dockPanelFrame != nil },
                     "a press while the tracks are read opened \(player.host.menuText())")
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            player.host.menuText().contains { $0.contains("No subtitle tracks are listed") }
        }, "the panel never said there are none: \(player.host.menuText())")
        #expect(player.host.dockPanelFrame != nil && !player.host.menuText().contains("Done"), "the panel turned into the full list")
        try #require(player.host.activateMenu("Add subtitles"), "no way on: \(player.host.menuText())")
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
            player.host.dockPanelFrame == nil && player.host.isPresentationOnScreen && player.host.menuText().contains("Done")
        }, "Add Subtitles did not open the full list: \(player.host.menuText())")
        try await Task.sleep(for: .milliseconds(500))
        let fromPanel = Set(player.host.menuText())
        try #require(player.host.activateMenu("Done"))
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { !player.host.isMenuOpen })

        try #require(button(player.host, "Subtitles")?.accessibilityActivate() == true)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
            player.host.isMenuOpen && player.host.menuText().contains("Done")
        }, "the subtitle page did not open with Done: \(player.host.menuText())")
        #expect(player.host.dockPanelFrame == nil, "a film known to have none opened the panel")
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { Set(player.host.menuText()) == fromPanel },
                "two different pages: \(Set(player.host.menuText()).symmetricDifference(fromPanel))")
        try #require(player.host.activateMenu("Done"))
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { !player.host.isMenuOpen })
        #expect(player.engine.selectedSubtitleTrack == before)
        #expect(player.engine.isPlaybackRequested)
    }

    // MARK: Dock fit

    /// Whether the product's own dock plan puts Speed in the row for a
    /// player of this size with no episodes. The test uses it to pick
    /// window widths on either side of that edge.
    private static func speedFits(width: CGFloat, height: CGFloat, _ preferences: PlayerControlPreferences) -> Bool {
        let layout = PlayerChromeLayoutPolicy.presentationLayout(preferred: preferences.layout,
            container: CGSize(width: width, height: height), usesAccessibilityText: false)
        let deck = PlayerChromeLayoutPolicy.deckWidth(containerWidth: width, compactPreference: layout == .compact,
            preferences: preferences)
        return PlayerChromeLayoutPolicy.dockPlan(width: deck, hasEpisodes: false, preferences: preferences,
            presentationLayout: layout).showsSpeedInRow
    }

    /// A width 20 pt inside the edge where Speed leaves the row.
    private static func narrowWidth(height: CGFloat, _ preferences: PlayerControlPreferences) -> CGFloat? {
        stride(from: CGFloat(1_280), through: 320, by: -2)
            .first { !speedFits(width: $0, height: height, preferences) }
            .map { $0 - 20 }
    }

    private static func dockPreferences(_ layout: PlayerControlPreferences.Layout) -> (inout PlayerControlPreferences) -> Void {
        { preferences in
            preferences.hideAfterSeconds = 0
            preferences.layout = layout
            // No pinned shortcuts, so only the controls this test reads compete for the row.
            preferences.dockShortcut = .off
        }
    }

    private func applying(_ configure: (inout PlayerControlPreferences) -> Void) -> PlayerControlPreferences {
        var preferences = PlayerControlPreferences.standard
        configure(&preferences)
        return preferences
    }

    /// Was toolbarReservesOnlyTheActiveTargets, comfortableReflowKeepsOneSetOfTheLiveActionAnchors
    /// and (with the next test and loadedCaptionsClearWindowControlsAndReturnOnReplayWithoutReselection)
    /// playerClampsToTheActualParentProposalAndKeepsItsRealCallbacks: in a wide and a narrow
    /// window the dock has exactly one live set of controls, all inside the player and each a
    /// full-size target that does not overlap another. Speed is in the row only where it fits,
    /// and the narrowed dock's controls still work.
    @Test(arguments: PlayerControlPreferences.Layout.allCases)
    func theDockKeepsOneLiveSetOfControlsInsideTheWindowAtEveryWidth(layout: PlayerControlPreferences.Layout) async throws {
        #expect(PlayerChromeLayoutPolicy.primaryToolbarWidth(includesSpeed: false) == VPSpace.minTapTarget * 3)
        #expect(PlayerChromeLayoutPolicy.primaryToolbarWidth(includesSpeed: true) == VPSpace.minTapTarget * 4)
        let configure = Self.dockPreferences(layout)
        let preferences = applying(configure)
        let height: CGFloat = 720
        try #require(Self.speedFits(width: 1_280, height: height, preferences), "the plan has no Speed slot at 1280 pt")
        let narrow = try #require(Self.narrowWidth(height: height, preferences), "Speed never leaves the row")
        try #require(narrow >= 320 && !Self.speedFits(width: narrow, height: height, preferences))

        let player = try await mountPlayer(width: 1_280, height: height, configure: configure)
        defer { player.finish() }
        for width in [CGFloat(1_280), narrow] {
            player.frame.width = width
            let speedCount = Self.speedFits(width: width, height: height, preferences) ? 1 : 0
            let labels = ["Pause", "Subtitles", "Player Tools"]
            let settled = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
                labels.allSatisfy { liveButtons(player.host, $0).count == 1 }
                    && liveButtons(player.host, "Playback speed").count == speedCount
            }
            let counts = (labels + ["Playback speed"]).map { "\($0)=\(liveButtons(player.host, $0).count)" }
            try #require(settled, "at \(width) pt: \(counts), \(player.host.accessibleText())")

            let bounds = UIAccessibility.convertToScreenCoordinates(CGRect(x: 0, y: 0, width: width, height: height),
                                                                    in: player.host.rootView).insetBy(dx: -1, dy: -1)
            let targets = (labels + (speedCount == 1 ? ["Playback speed"] : [])).map {
                ($0, liveButtons(player.host, $0)[0].accessibilityFrame)
            }
            for (label, frame) in targets {
                #expect(bounds.contains(frame), "\(label) \(frame) is outside the \(width) pt player \(bounds)")
                #expect(frame.width >= VPSpace.minTapTarget - 1 && frame.height >= VPSpace.minTapTarget - 1,
                        "\(label) target \(frame) at \(width) pt")
            }
            for (index, (label, frame)) in targets.enumerated() {
                for (other, otherFrame) in targets[(index + 1)...] {
                    let overlap = frame.intersection(otherFrame)
                    #expect(overlap.isNull || overlap.width * overlap.height < 1,
                            "\(label) \(frame) overlaps \(other) \(otherFrame) at \(width) pt")
                }
            }
            let timeline = SwiftUIViewDiagnosticHost.elements(player.host.rootView).filter {
                $0.accessibilityLabel == "Playback position" && $0.accessibilityTraits.contains(.adjustable)
            }
            #expect(timeline.count == 1, "\(timeline.count) live timelines at \(width) pt")
            if let rail = timeline.first { #expect(bounds.contains(rail.accessibilityFrame), "timeline \(rail.accessibilityFrame)") }
        }

        // The narrowed dock is the live one: its controls reach the movie.
        try #require(liveButtons(player.host, "Pause").first?.accessibilityActivate() == true)
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) {
            !player.engine.isPlaybackRequested && liveButtons(player.host, "Play").count == 1
        }, "pause at \(narrow) pt did not reach the movie")
        try #require(liveButtons(player.host, "Play").first?.accessibilityActivate() == true)
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { player.engine.isPlaybackRequested })
        try #require(player.host.rootView.window?.rootViewController != nil)
        try #require(liveButtons(player.host, "Player Tools").first?.accessibilityActivate() == true)
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
            player.host.menuText().contains(PlayerCinematicChromePolicy.closeMenuTitle)
        }, "Player Tools did not open at \(narrow) pt: \(player.host.menuText())")
        let closed = pressPresented(PlayerCinematicChromePolicy.closeMenuTitle, in: player.host)
        #expect(closed == nil, "Close Menu was not pressed: \(closed ?? "")")
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { !player.host.isMenuOpen })
    }

    /// With the test above, was playerClampsToTheActualParentProposalAndKeepsItsRealCallbacks:
    /// a speed menu that is open when the window narrows past Speed's slot closes, and
    /// the movie keeps its speed and keeps playing.
    @Test func anOpenSpeedMenuClosesWhenTheWindowNarrowsPastItsSlot() async throws {
        let configure = Self.dockPreferences(.comfortable)
        let preferences = applying(configure)
        let height: CGFloat = 720
        try #require(Self.speedFits(width: 1_280, height: height, preferences))
        let narrow = try #require(Self.narrowWidth(height: height, preferences))
        let player = try await mountPlayer(width: 1_280, height: height, configure: configure)
        defer { player.finish() }
        try #require(player.host.rootView.window?.rootViewController != nil)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { liveButtons(player.host, "Playback speed").count == 1 },
                     "\(player.host.accessibleText())")
        try #require(liveButtons(player.host, "Playback speed").first?.accessibilityActivate() == true)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
            player.host.menuText().contains { $0.contains("1.5") }
        }, "the speed menu did not open: \(player.host.menuText())")

        player.frame.width = narrow
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
            !player.host.isMenuOpen && liveButtons(player.host, "Playback speed").isEmpty
        }, "menu open: \(player.host.isMenuOpen), speed controls: \(liveButtons(player.host, "Playback speed").count)")
        #expect(player.engine.playbackRate == 1)
        #expect(player.engine.isPlaybackRequested)
    }

    /// Was openingBoundToolsKeepsTheirPresentationAnchorMounted: while Player Tools is open
    /// the dock it opened from stays up past the hide delay; once the menu closes the dock
    /// hides again on its own.
    @Test func theToolsMenuKeepsItsDockUpUntilItCloses() async throws {
        // PGSRec709.mkv: 60 s of H.264, no audio, long enough for two hide delays.
        // Mount with the dock pinned up, so it is still up however slowly playback starts.
        let player = try await mountPlayer(fixture: "PGSRec709.mkv") { $0.hideAfterSeconds = 0 }
        defer { player.finish() }
        try #require(player.host.rootView.window?.rootViewController != nil)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) {
            liveButtons(player.host, "Player Tools").count == 1
        }, "the dock never came up: \(player.host.accessibleText())")
        // Then turn on a 5 s hide delay (the player schedules a hide when its preferences
        // change) and open the menu straight away.
        var controls = PlayerControlPreferences.standard
        controls.hideAfterSeconds = 5
        player.defaults.set(controls.encoded, forKey: PlayerControlPreferences.storageKey)
        try #require(liveButtons(player.host, "Player Tools").first?.accessibilityActivate() == true,
                     "Player Tools could not be pressed: \(player.host.accessibleText())")
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
            player.host.menuText().contains(PlayerCinematicChromePolicy.closeMenuTitle)
        }, "Player Tools did not open: \(player.host.menuText())")

        try await Task.sleep(for: .seconds(6.5))
        #expect(player.host.isMenuOpen, "the menu closed by itself")
        #expect(liveButtons(player.host, "Player Tools").count == 1, "the dock hid under its open menu")

        let closed = pressPresented(PlayerCinematicChromePolicy.closeMenuTitle, in: player.host)
        try #require(closed == nil, "Close Menu was not pressed: \(closed ?? "")")
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { !player.host.isMenuOpen })
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(9)) {
            liveButtons(player.host, "Player Tools").isEmpty
        }, "the dock stayed up after the menu closed")
        #expect(player.engine.isPlaybackRequested)
    }

    /// U71, U74: on this page "Text Caption Style" began left of its neighbours, by 8 pixels of the frame at the standard
    /// text and 30 at the largest. Read from what the window draws, because an element's frame is the whole row.
    @Test(.timeLimit(.minutes(2)), arguments: [DynamicTypeSize.large, .accessibility5])
    func everyNameOnPlaybackSettingsBeginsAtOneEdge(_ size: DynamicTypeSize) async throws {
        let player = try await mountPlayer(fixture: "PGSRec709.mkv", textSize: size)
        defer { player.finish() }
        let host = player.host
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { liveButtons(host, "Player Tools").count == 1 },
                     "the dock never came up: \(host.accessibleText())")
        try #require(liveButtons(host, "Player Tools").first?.accessibilityActivate() == true)
        func lists(in view: UIView) -> [UIScrollView] {
            ((view as? UIScrollView).map { [$0] } ?? []) + view.subviews.flatMap(lists)
        }
        // A page builds its rows as they scroll in.
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(8)) {
            if host.activateMenu("Playback Settings") { return true }
            guard let panel = host.dockPanelFrame else { return false }
            for list in lists(in: host.rootView)
            where panel.insetBy(dx: -2, dy: -2).contains(UIAccessibility.convertToScreenCoordinates(list.bounds, in: list)) {
                let end = max(0, list.contentSize.height - list.bounds.height)
                list.setContentOffset(CGPoint(x: list.contentOffset.x, y: min(end, list.contentOffset.y + 60)), animated: false)
            }
            return false
        }, "no Playback Settings: \(host.menuText())")
        let names = ["Picture", "Text Caption Style", "Subtitle Timing", "Playback Controls", "Keyboard Shortcuts"]
        func rows() -> [(name: String, frame: CGRect)] {
            guard let panel = host.dockPanelFrame else { return [] }
            return host.dockPanelElements().compactMap { element in
                guard let name = names.first(where: { $0 == element.accessibilityLabel }), element.accessibilityTraits.contains(.button),
                      panel.contains(element.accessibilityFrame) else { return nil }
                return (name, element.accessibilityFrame)
            }
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
            Set(rows().map(\.name)).isSuperset(of: ["Picture", "Text Caption Style"])
        }, "the page's first two rows are not in view: \(host.menuText())")
        // The page slides in.
        try await Task.sleep(for: .milliseconds(700))
        let picture = try #require(WindowPicture(host.rootView), "this host drew nothing")
        let origin = UIAccessibility.convertToScreenCoordinates(host.rootView.bounds, in: host.rootView).origin
        var edges: [String: Int] = [:]
        for (name, frame) in rows() {
            // The middle of the row: a list's hairlines lie on its edges.
            let band = frame.offsetBy(dx: -origin.x, dy: -origin.y).insetBy(dx: 0, dy: frame.height * 0.2)
            let columns: [CGFloat] = stride(from: band.minX, to: band.maxX, by: 1).map { x in
                stride(from: band.minY, to: band.maxY, by: 1).compactMap { picture.brightness(at: CGPoint(x: x, y: $0)) }.max() ?? 0
            }
            let ground = columns.min() ?? 0
            // The first ink after a gap wider than any inside a symbol or a word: where the name begins.
            var blank = 0, seenSymbol = false, edge: Int?
            for (x, light) in columns.enumerated() {
                guard light > ground + 0.25 else { blank += 1; continue }
                if seenSymbol, blank >= 7 { edge = Int(band.minX) + x; break }
                seenSymbol = true
                blank = 0
            }
            edges[name] = try #require(edge, "\(name): no name drawn in \(frame)")
        }
        print("U71_EDGES \(size) \(edges.sorted { $0.key < $1.key })")
        // P and K begin a little inside their own space, T at its edge: 1 point at the standard text, 3 at the largest.
        let spread = (edges.values.max() ?? 0) - (edges.values.min() ?? 0)
        #expect(edges.count >= 2 && spread <= (size == .large ? 2 : 4), "\(size): the names begin at \(edges)")
    }

    /// Headset feedback item 1: the dock's Subtitles menu appeared and vanished, and nothing in
    /// it could be chosen. On a movie with an embedded English track (NativeLocalEmbeddedCaption.mp4:
    /// H.264 and mov_text, no audio), the menu opens and is still open 1.5 s later; choosing a
    /// row changes the subtitle the dock reports (owner item 4: the label names the playing
    /// track). The row chosen is whichever is not current, English or Off.
    @Test func theSubtitlesMenuStaysOpenAndAChoiceChangesTheDocksTrack() async throws {
        let player = try await mountPlayer(fixture: "NativeLocalEmbeddedCaption.mp4")
        defer { player.finish() }
        func subtitles() -> NSObject? { liveButtons(player.host, "Subtitles").first }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { subtitles() != nil }, "\(player.host.accessibleText())")
        try #require(player.host.rootView.window?.rootViewController != nil)
        let before = subtitles()?.accessibilityValue ?? ""
        let showingEnglish = before.localizedCaseInsensitiveContains("English")
        try #require(subtitles()?.accessibilityActivate() == true)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
            player.host.isMenuOpen && player.host.menuText().contains { $0.contains("English") }
        }, "the Subtitles menu did not open with the English track: \(player.host.menuText())")
        try await Task.sleep(for: .seconds(1.5))
        #expect(player.host.isMenuOpen, "the Subtitles menu dismissed itself")
        // The Off row is labelled "Turn off subtitles".
        let choice = showingEnglish ? "Turn off subtitles" : "English"
        try #require(activatePresented(containing: choice, in: player.host) || pressPresented(choice, in: player.host) == nil,
                     "no \(choice) row could be chosen: \(player.host.menuText())")
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
            let now = subtitles()?.accessibilityValue ?? ""
            return showingEnglish ? !now.localizedCaseInsensitiveContains("English") : now.localizedCaseInsensitiveContains("English")
        }, "choosing \(choice) did not change the dock's track: before \(before), now \(subtitles()?.accessibilityValue ?? "none")")
        #expect(player.engine.isPlaybackRequested)
    }

    // MARK: In-window dock panels

    /// Candidate 68 decision: Tools, Speed and Subtitles are panels the app draws in the player
    /// window above the dock, not system popovers (the system sized a popover from the dock in
    /// both directions and cut the Tools columns). In the real player window at its default
    /// size, 1280 × 533, at both text sizes: each opens as a panel inside the window and above
    /// the dock (nothing is presented), one at a time, with its rows inside it; Speed shows all
    /// nine speeds; with subtitles on, the panel leaves the caption band at the top free.
    /// NativeLocalEmbeddedCaption.mp4: H.264 and an English mov_text track, no audio.
    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func dockMenusAreWindowPanelsAboveTheDock(textSize: DynamicTypeSize) async throws {
        // Acceptance's over-picture window (Balanced, 1400 × 583).
        let player = try await mountPlayer(width: 1_400, height: 583, fixture: "NativeLocalEmbeddedCaption.mp4",
                                           textSize: textSize)
        defer { player.finish() }
        let host = player.host
        let window = UIAccessibility.convertToScreenCoordinates(host.rootView.bounds, in: host.rootView)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) {
            liveButtons(host, "Player Tools").count == 1
        }, "the dock never came up: \(host.accessibleText())")
        // The scrubber's line (the middle of its 62-pt touch area), else the dock's buttons.
        let scrubber = SwiftUIViewDiagnosticHost.elements(host.rootView)
            .first { $0.accessibilityLabel == "Playback position" }?.accessibilityFrame
        let toolsButton = SwiftUIViewDiagnosticHost.elements(host.rootView)
            .first { $0.accessibilityLabel == "Player Tools" }?.accessibilityFrame
        let lowestDockTop: CGFloat? = scrubber.map { $0.midY } ?? toolsButton.map { $0.minY }
        let dockTop = try #require(lowestDockTop, "no dock: \(host.accessibleText())")

        func open(_ label: String) async throws -> CGRect {
            try #require(liveButtons(host, label).first?.accessibilityActivate() == true, "\(label) could not be pressed")
            try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
                host.dockPanelFrame != nil && !host.dockPanelElements().isEmpty
            }, "\(label) opened no panel in the window: \(host.accessibleText())")
            try await Task.sleep(for: .milliseconds(500))
            #expect(host.rootView.window?.rootViewController?.presentedViewController == nil, "\(label) presented a popover")
            let panel = try #require(host.dockPanelFrame)
            print("QA_DOCK_PANEL \(textSize) \(label) panel=\(panel) dockTop=\(dockTop) window=\(window)")
            #expect(window.insetBy(dx: -1, dy: -1).contains(panel), "\(label) runs outside the window: \(panel)")
            #expect(panel.maxY <= dockTop + 1, "\(label) covers the dock: \(panel) vs dock top \(dockTop)")
            let markers = SwiftUIViewDiagnosticHost.elements(host.rootView)
                .filter { $0.accessibilityLabel == PlayerDockPanelPlacement.accessibilityLabel }
            #expect(markers.count == 1, "\(markers.count) panels open after \(label)")
            return panel
        }

        // Tools over the picture: the panel runs from above the deck up to the caption band; at
        // the standard size its rows drop to 52 pt if that is what it takes to show them all.
        let tools = try await open("Player Tools")
        let rows = SwiftUIViewDiagnosticHost.elements(host.rootView).filter { element in
            let frame = element.accessibilityFrame
            return element.accessibilityTraits.contains(.button)
                && element.accessibilityLabel != PlayerDockPanelPlacement.accessibilityLabel
                && frame.midX >= tools.minX && frame.midX <= tools.maxX && frame.minY >= tools.minY - 1
                && frame.minY < dockTop - 1
        }
        let inside = rows.filter { tools.insetBy(dx: -1, dy: -1).contains($0.accessibilityFrame) }
        // Batch 7 item 2: over the picture at the standard size every Tools row shows (compact
        // rows if the full height needs them); at the largest size at least three whole rows.
        print("QA_OVERPICTURE_TOOLS \(textSize) rows=\(rows.count) inside=\(inside.count) panel=\(tools)")
        if textSize == .large {
            #expect(inside.count >= 8 && inside.count == rows.count, "\(rows.count - inside.count) Tools rows cut over the picture")
            #expect(!scrollsWithin(tools, in: host.rootView), "the Tools panel still scrolls over the picture at the standard size")
        } else {
            #expect(inside.count >= 3, "only \(inside.count) Tools rows fully in view over the picture at accessibility5")
        }

        // Speed: opening it closes Tools; all nine speeds show.
        let speed = try await open("Playback speed")
        checkSpeedChips(in: speed, host: host, textSize: textSize)

        // Subtitles: while a track is on, the band above the panel stays free for the line.
        let subtitleValue = liveButtons(host, "Subtitles").first?.accessibilityValue ?? ""
        let subtitlesOn = !subtitleValue.isEmpty && !subtitleValue.localizedCaseInsensitiveContains("off")
        let subtitles = try await open("Subtitles")
        let band = PlayerDockMenuCaptionPolicy.band(subtitlesOn: subtitlesOn, fontSize: 24)
        print("QA_DOCK_PANEL subtitles value=\(subtitleValue) band=\(band)")
        #expect(subtitles.minY - window.minY >= band - 1, "the Subtitles panel reaches into the caption band: \(subtitles)")
    }

    /// All nine speeds in the Speed panel, none with its rate cut. At the standard size every
    /// chip is inside the panel; at the largest sizes the chips grow with the text (batch 6: "0.2…"
    /// on 69), so a row below may need the panel's scroll, but each chip is wide enough for its rate.
    private func checkSpeedChips(in speed: CGRect, host: SwiftUIViewDiagnosticHost.LiveHost, textSize: DynamicTypeSize) {
        let chips = SwiftUIViewDiagnosticHost.elements(host.rootView).filter { element in
            let label = element.accessibilityLabel ?? ""
            let frame = element.accessibilityFrame
            // The nine rates only: "Hold for 2×" in the title row ends in "×" too (chain 77).
            return element.accessibilityTraits.contains(.button) && !label.hasPrefix("Hold")
                && (label.hasSuffix("×") || label.hasSuffix("times") || label == "Normal speed")
                && frame.midX >= speed.minX && frame.midX <= speed.maxX && frame.minY >= speed.minY - 1
        }
        #expect(chips.count == 9, "speeds found: \(chips.compactMap(\.accessibilityLabel))")
        let font = UIFont.preferredFont(forTextStyle: .headline, compatibleWith: UITraitCollection(
            preferredContentSizeCategory: textSize.isAccessibilitySize ? .accessibilityExtraExtraExtraLarge : .large))
        for chip in chips {
            let label = chip.accessibilityLabel ?? ""
            let rate = label == "Normal speed" ? Float(1) : Float(label.split(separator: " ").first ?? "") ?? 1
            let needed = (PlaybackStartDefaults.speedLabel(rate) as NSString).size(withAttributes: [.font: font]).width * 0.7
            #expect(chip.accessibilityFrame.width >= needed, "\(label) is too narrow for its rate: \(chip.accessibilityFrame.width) < \(needed)")
            if textSize == .large {
                #expect(speed.insetBy(dx: -1, dy: -1).contains(chip.accessibilityFrame), "\(label) is cut by the panel")
            }
        }
    }

    /// Batch 8 item 5, asserted for every panel a test opens:
    /// 1. the cue's frame doesn't intersect the panel's frame (the panel's own marker, which is
    ///    the whole drawn container, so a container taller than the panel is caught);
    /// 2. no row or chip is partly outside the panel at rest (fully inside, or fully outside and
    ///    reached by scrolling);
    /// 3. the dock isn't intersected: over the picture the panel ends above the scrubber's line;
    ///    below the picture it ends inside the window;
    /// 4. (owner item 4) the surface ends under its content: with nothing to scroll, the lowest
    ///    element in it ends 6 to 24 pt above its bottom (on 75: Tools with a 62-pt empty band,
    ///    Speed's time-left line on the edge); a list that scrolls has at least a row's worth
    ///    (40 pt) below the edge (on 75: Speed scrolled a few points under a scroll arrow).
    private func checkPanelAtRest(_ label: String, panel: CGRect, cue: CGRect?,
                                  host: SwiftUIViewDiagnosticHost.LiveHost, window: CGRect, belowPicture: Bool) {
        if let cue {
            #expect(!cue.intersects(panel.insetBy(dx: 0, dy: 1)), "\(label): the subtitle line is under the panel: \(cue) vs \(panel)")
        }
        // The panel's own rows and chips only. The dock's buttons sit under the panel's lower edge
        // when the dock is below the picture and were counted as rows cut by it (chain 77).
        // A row of a list inside the panel is cut or not by the list's own edge. A row wholly
        // under that edge is not drawn, though its frame can still reach into the panel: the
        // third track beside a taller column of actions (run 91).
        let lists = scrollViews(within: panel, in: host.rootView).map { scroll in
            let shown = UIAccessibility.convertToScreenCoordinates(scroll.bounds, in: scroll)
            let top = shown.minY - scroll.contentOffset.y
            return (shown: shown, content: CGRect(x: shown.minX, y: top, width: shown.width, height: scroll.contentSize.height))
        }
        let cut = host.dockPanelElements().filter { element in
            let frame = element.accessibilityFrame
            guard element.accessibilityTraits.contains(.button), frame.height > 0 else { return false }
            // The innermost list comes last: a list inside a scrolling page is cut by its own edge.
            let visible = lists.last { $0.content.insetBy(dx: -2, dy: -2).contains(frame) }?.shown.intersection(panel) ?? panel
            return frame.intersects(visible.insetBy(dx: 2, dy: 2)) && !visible.insetBy(dx: -1, dy: -1).contains(frame)
        }
        #expect(cut.isEmpty, "\(label): rows or chips cut by the panel at rest: \(cut.map { "\($0.accessibilityLabel ?? "")@\($0.accessibilityFrame)" })")
        if belowPicture {
            #expect(panel.maxY <= window.maxY, "\(label): the panel runs past the window's bottom: \(panel)")
        } else if let scrubber = SwiftUIViewDiagnosticHost.elements(host.rootView)
            .first(where: { $0.accessibilityLabel == "Playback position" })?.accessibilityFrame {
            #expect(panel.maxY <= scrubber.midY, "\(label): the panel covers the dock: \(panel) vs scrubber \(scrubber)")
        }
        let overflow = scrollOverflow(within: panel, in: host.rootView)
        if overflow <= 0.5 {
            let lowest = host.dockPanelElements().map(\.accessibilityFrame)
                .filter { $0.height > 0 && panel.insetBy(dx: -1, dy: -1).contains($0) }.map(\.maxY).max() ?? panel.minY
            let band = panel.maxY - lowest
            print("QA_PANEL_FOOT \(label) band=\(band) panel=\(panel)")
            #expect(band <= 24, "\(label): \(band) pt of empty surface under its last row")
            #expect(band >= 6, "\(label): its last line sits on the surface's edge (\(band) pt)")
        } else {
            print("QA_PANEL_FOOT \(label) scrolls=\(overflow) panel=\(panel)")
            #expect(overflow >= 40, "\(label): it scrolls by \(overflow) pt with nothing below to reach")
        }
    }

    /// The scroll views shown inside `panel`, innermost last.
    private func scrollViews(within panel: CGRect, in root: UIView) -> [UIScrollView] {
        var found: [UIScrollView] = []
        if let scroll = root as? UIScrollView, scroll.window != nil, !scroll.isHidden,
           panel.insetBy(dx: -2, dy: -2).contains(UIAccessibility.convertToScreenCoordinates(scroll.bounds, in: scroll)) {
            found.append(scroll)
        }
        return found + root.subviews.flatMap { scrollViews(within: panel, in: $0) }
    }

    /// How far the most overflowing scroll view inside `panel` runs past its own bottom (0 if none).
    private func scrollOverflow(within panel: CGRect, in root: UIView) -> CGFloat {
        var most: CGFloat = 0
        if let scroll = root as? UIScrollView, scroll.window != nil, !scroll.isHidden,
           panel.insetBy(dx: -2, dy: -2).contains(UIAccessibility.convertToScreenCoordinates(scroll.bounds, in: scroll)) {
            most = max(0, scroll.contentSize.height + scroll.adjustedContentInset.top + scroll.adjustedContentInset.bottom
                - scroll.bounds.height)
        }
        for child in root.subviews { most = max(most, scrollOverflow(within: panel, in: child)) }
        return most
    }

    /// A scroll view inside `panel` with more content than it shows.
    private func scrollsWithin(_ panel: CGRect, in root: UIView) -> Bool {
        if let scroll = root as? UIScrollView, scroll.window != nil,
           panel.insetBy(dx: -2, dy: -2).contains(UIAccessibility.convertToScreenCoordinates(scroll.bounds, in: scroll)),
           scroll.contentSize.height > scroll.bounds.height + 1 { return true }
        return root.subviews.contains { scrollsWithin(panel, in: $0) }
    }

    /// The default dock, below the picture, is an ornament (player.detachedTransportDock). Its
    /// Tools, Speed and Subtitles buttons open the same panels inside the player window as the
    /// dock over the picture: nothing is presented, the panel sits inside the window above its
    /// bottom edge, one at a time, with all its rows in view (Tools at the standard size), all
    /// nine speeds, and the Subtitles list. Real player window, 1280 × 533, both text sizes.
    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func theDetachedDocksMenusOpenAsWindowPanels(textSize: DynamicTypeSize) async throws {
        let player = try await mountPlayer(width: 1_280, height: 533, fixture: "NativeLocalEmbeddedCaption.mp4",
                                           textSize: textSize) {
            $0.position = .belowPicture
            $0.hideAfterSeconds = 0
        }
        defer { player.finish() }
        let host = player.host
        let window = UIAccessibility.convertToScreenCoordinates(host.rootView.bounds, in: host.rootView)
        func dockButton(_ label: String) -> NSObject? {
            host.sceneElements().first {
                $0.accessibilityLabel == label && $0.accessibilityTraits.contains(.button)
                    && !$0.accessibilityTraits.contains(.notEnabled)
            }
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { dockButton("Player Tools") != nil },
                     "the detached dock's buttons are not reachable in the test host: \(host.sceneElements().compactMap(\.accessibilityLabel))")

        func open(_ label: String) async throws -> CGRect {
            let pressed = dockButton(label)?.accessibilityActivate() == true
            try #require(pressed, "\(label) could not be pressed in the detached dock")
            try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
                host.dockPanelFrame != nil && !host.dockPanelElements().isEmpty
            }, "\(label) opened no panel in the window: \(host.accessibleText())")
            try await Task.sleep(for: .milliseconds(500))
            #expect(host.rootView.window?.rootViewController?.presentedViewController == nil, "\(label) presented a popover")
            let panel = try #require(host.dockPanelFrame)
            print("QA_DETACHED_PANEL \(textSize) \(label) panel=\(panel) window=\(window)")
            #expect(window.insetBy(dx: -1, dy: -1).contains(panel), "\(label) runs outside the window: \(panel)")
            let markers = SwiftUIViewDiagnosticHost.elements(host.rootView)
                .filter { $0.accessibilityLabel == PlayerDockPanelPlacement.accessibilityLabel }
            #expect(markers.count == 1, "\(markers.count) panels open after \(label)")
            return panel
        }

        // The buttons on screen before the panel opens are the dock's own. Since Tools became as
        // wide as the dock (journey J43) they sit under the panel, inside its width, and three of
        // them share a Tools row's name; from candidate 77 on they were counted as rows cut by the
        // panel's lower edge ("Subtitles@(792, 490, 92, 84)": a dock button, not a row).
        func buttonKeys() -> [(key: String, element: NSObject)] {
            SwiftUIViewDiagnosticHost.elements(host.rootView)
                .filter { $0.accessibilityTraits.contains(.button) }
                .map { ("\($0.accessibilityLabel ?? "")@\($0.accessibilityFrame)", $0) }
        }
        // The window's copies stand together in the middle until the dock has said where its buttons
        // are. Noted before that, all three were counted as rows once they had moved (run 93).
        var last: [String] = [], same = 0
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
            let now = buttonKeys().map(\.key).sorted()
            same = now == last ? same + 1 : 0
            last = now
            let places = ["Subtitles", "Playback speed", "Player Tools"].compactMap { dockButton($0)?.accessibilityFrame.midX }
            return same >= 8 && Set(places).count == 3
        }, "the dock's buttons do not come to rest: \(last)")
        let docks = Set(last)
        let tools = try await open("Player Tools")
        // Every Tools row, including any scrolled below the panel's edge: the buttons the panel
        // brought, under its top, whose centre is within its width.
        let rows = buttonKeys().filter { !docks.contains($0.key) }.map(\.element).filter { element in
            let frame = element.accessibilityFrame
            return element.accessibilityLabel != PlayerDockPanelPlacement.accessibilityLabel
                && frame.midX >= tools.minX && frame.midX <= tools.maxX && frame.minY >= tools.minY - 1
        }
        let inside = rows.filter { tools.insetBy(dx: -1, dy: -1).contains($0.accessibilityFrame) }
        print("QA_DETACHED_TOOLS \(textSize) rows=\(rows.count) inside=\(inside.count) panel=\(tools)")
        #expect(rows.count >= 8, "Tools rows found: \(rows.compactMap(\.accessibilityLabel))")
        if textSize == .large {
            // The default window and dock: every row in view, nothing to scroll (candidate 69).
            let cut: [String] = rows.filter { !inside.contains($0) }
                .map { "\($0.accessibilityLabel ?? "")@\($0.accessibilityFrame)" }
            #expect(inside.count == rows.count, "\(cut.count) of \(rows.count) Tools rows are cut: \(cut)")
            #expect(!scrollsWithin(tools, in: host.rootView), "the Tools panel still scrolls at the standard size")
        } else {
            // Batch 6: at accessibility5 the columns follow what fits; at least three whole rows show.
            #expect(inside.count >= 3, "only \(inside.count) of \(rows.count) Tools rows are fully in view at accessibility5")
        }

        if dockButton("Playback speed") != nil {
            let speed = try await open("Playback speed")
            checkSpeedChips(in: speed, host: host, textSize: textSize)
        } else {
            Issue.record("no Playback speed button in the detached dock at \(textSize)")
        }

        let subtitles = try await open("Subtitles")
        // Batch 7 item 3: every track and action is in the panel or reachable by its scroll;
        // the last action ("Find subtitles online", when offered) included.
        let subtitleRows = SwiftUIViewDiagnosticHost.elements(host.rootView).filter { element in
            let frame = element.accessibilityFrame
            return element.accessibilityTraits.contains(.button)
                && element.accessibilityLabel != PlayerDockPanelPlacement.accessibilityLabel
                && frame.midX >= subtitles.minX && frame.midX <= subtitles.maxX && frame.minY >= subtitles.minY - 1
                && !["Subtitles", "Playback speed", "Player Tools"].contains(element.accessibilityLabel ?? "")
        }
        #expect(!subtitleRows.isEmpty, "the Subtitles list is empty")
        let outside: [NSObject] = subtitleRows.filter { !subtitles.insetBy(dx: -1, dy: -1).contains($0.accessibilityFrame) }
        print("QA_DETACHED_SUBTITLES \(textSize) rows=\(subtitleRows.count) outside=\(outside.compactMap { $0.accessibilityLabel })")
        if !outside.isEmpty {
            #expect(scrollsWithin(subtitles, in: host.rootView),
                    "Subtitles rows are cut with no scroll to reach them: \(outside.compactMap { $0.accessibilityLabel })")
        }
        #expect(subtitles.maxY <= window.maxY, "the Subtitles panel runs below the window: \(subtitles)")
    }

    /// Batch 6 item 6: with the dock over the picture and Tools open, the subtitle line was gone
    /// (the top chrome's inset plus the lifted bottom left it no clearance). A cue is held on
    /// screen (one SRT cue covering the whole film, selected); while each dock panel is open its
    /// text must stay on screen and clear of the panel, in both dock positions and both sizes.
    ///
    /// Batch 7: on 72 this would have passed while acceptance saw the line gone under Tools in three
    /// of four cases. It opened Tools first; acceptance opened Subtitles first, and the closing
    /// Subtitles panel reset the lift after Tools had set it. It now opens Subtitles, then Tools,
    /// then Speed, then Tools again, at acceptance's window sizes (1400 × 583 over the picture,
    /// 1280 × 533 below it), and also requires the panel to stay clear of the caption band.
    ///
    /// Owner item 4 (acceptance Turn AD part 2 on 75): it ran the dock below the picture at
    /// 1280 × 533, while acceptance's four cases are all 1400 × 583, so it never saw Tools cut
    /// on a band at the largest size. Both positions now use 1400 × 583; below the picture the
    /// title is in the dock (acceptance's case a), and its details panel is opened too; at the
    /// largest size every Tools column shows whole rows only, at least three below the picture
    /// and two over it (the lead's ruling for that one combination).
    @Test(arguments: [false, true], [false, true])
    func theSubtitleLineStaysOnScreenWhileEachDockPanelIsOpen(belowPicture: Bool, largest: Bool) async throws {
        try await heldCueWhileEachDockPanelIsOpen(belowPicture: belowPicture, largest: largest, width: 1_400, height: 583)
    }

    /// The same, at the review simulator's 1280 × 533 window with the default dock below the
    /// picture (the lead: cover both window sizes users see).
    @Test(arguments: [false, true])
    func theSubtitleLineStaysOnScreenWhileEachDockPanelIsOpenInTheSmallerWindow(largest: Bool) async throws {
        try await heldCueWhileEachDockPanelIsOpen(belowPicture: true, largest: largest, width: 1_280, height: 533)
    }

    private func heldCueWhileEachDockPanelIsOpen(belowPicture: Bool, largest: Bool, width: CGFloat,
                                                 height: CGFloat) async throws {
        let recorder = PlayerDockRowRecorder()
        let player = try await mountPlayer(width: width, height: height,
                                           // 60 s and silent. The six-second caption file ended during the walk when the
                                           // machine was busy, and the dock with it (run 90).
                                           fixture: "PGSRec709.mkv", dockRows: recorder,
                                           textSize: largest ? .accessibility5 : .large) {
            $0.position = belowPicture ? .belowPicture : .bottom
            $0.hideAfterSeconds = 0
            if belowPicture { $0.prefersTitleInDock = true }
        }
        defer { player.finish() }
        let host = player.host
        let cue = "Held cue for the panel test"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("held-\(UUID().uuidString).srt")
        try "1\n00:00:00,000 --> 01:00:00,000\n\(cue)\n".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        player.engine.loadExternalSubtitles([Subtitle(id: "held", language: "en", fileName: "Held.srt",
                                                      url: url.absoluteString, format: .srt)])
        player.engine.selectSubtitleTrack(0)
        func line() -> CGRect? {
            SwiftUIViewDiagnosticHost.elements(host.rootView).first { ($0.accessibilityLabel ?? "").contains(cue) }?
                .accessibilityFrame
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(6)) { line() != nil },
                     "the held cue never showed: \(host.accessibleText())")
        func dockButton(_ label: String) -> NSObject? {
            host.ownSceneElements().first {
                $0.accessibilityLabel == label && $0.accessibilityTraits.contains(.button)
                    && !$0.accessibilityTraits.contains(.notEnabled)
            }
        }
        let window = UIAccessibility.convertToScreenCoordinates(host.rootView.bounds, in: host.rootView)
        // The cue shows as soon as the subtitle file is loaded, which can be before the picture
        // starts: on run 86 the first case (cold) still showed the start-up card's "Cancel
        // playback" and no dock, so every button was "not in the dock". Wait for the dock itself.
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) { dockButton("Player Tools") != nil },
                     "the dock never came up: \(host.ownSceneElements().filter { $0.accessibilityTraits.contains(.button) }.compactMap(\.accessibilityLabel))")
        let detailsHint = "Opens title, episode and playback details."
        let order = ["Subtitles", "Player Tools", "Playback speed", "Player Tools", detailsHint]
        for label in order {
            let found = label == detailsHint ? host.ownSceneElements().first {
                $0.accessibilityHint == detailsHint && $0.accessibilityTraits.contains(.button)
            } : dockButton(label)
            // What the dock offers, for a failure's message: label, hint, frame, enabled or not.
            func offered() -> [String] {
                host.ownSceneElements().filter { $0.accessibilityTraits.contains(.button) }.map {
                    "\($0.accessibilityLabel ?? "")|\($0.accessibilityHint ?? "")@\($0.accessibilityFrame)"
                        + ($0.accessibilityTraits.contains(.notEnabled) ? " off" : "")
                }
            }
            guard let button = found else {
                if label != "Playback speed" { Issue.record("no \(label) in the dock: \(offered())") }
                continue
            }
            try #require(button.accessibilityActivate(), "\(label) could not be pressed")
            try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { host.dockPanelFrame != nil },
                         "\(label) opened no panel; \(recorder.fullLists); pressed \(button.accessibilityFrame) in \(window); the dock offers \(offered())")
            try await Task.sleep(for: .milliseconds(500))
            let panel = try #require(host.dockPanelFrame)
            let shown = line()
            print("QA_HELD_CUE \(Int(width)) \(belowPicture ? "below" : "over") \(largest ? "ax5" : "standard") \(label) line=\(String(describing: shown)) panel=\(panel)")
            #expect(shown != nil, "\(label): the subtitle line is gone while the panel is open")
            if let shown {
                #expect(shown.minY >= window.minY - 1, "\(label): the line is above the window: \(shown)")
            }
            // Batch 8 item 5: the three checks for every panel opened, and owner item 4's fourth.
            checkPanelAtRest(label, panel: panel, cue: shown, host: host, window: window, belowPicture: belowPicture)
            if label == "Player Tools" && largest {
                // Whole Tools rows in each column, ignoring the title row's Close button.
                let rows = host.dockPanelElements().map(\.accessibilityFrame)
                    .filter { $0.width >= 200 && $0.height >= 44 && panel.insetBy(dx: -1, dy: -1).contains($0) }
                let columns = Dictionary(grouping: rows) { Int(($0.minX / 40).rounded()) }.mapValues(\.count)
                let fewest = columns.values.min() ?? 0
                print("QA_HELD_CUE_TOOLS_ROWS \(belowPicture ? "below" : "over") columns=\(columns)")
                #expect(fewest >= (belowPicture ? 3 : 2),
                        "Tools shows \(fewest) whole rows in a column at the largest size \(belowPicture ? "below" : "over") the picture")
            }
        }
    }

    /// U30: with the dock over the picture the title sits at the top of the window, and its details
    /// were the system's popover: a small window outside the picture. They are the dock's panel in
    /// both positions now: the same width, inside the window, above the dock, nothing presented.
    @Test(.timeLimit(.minutes(2)), arguments: [DynamicTypeSize.large, .accessibility5])
    func theTitlesDetailsAreTheSamePanelInBothDockPositions(size: DynamicTypeSize) async throws {
        var widths: [CGFloat] = []
        for belowPicture in [false, true] {
            let player = try await mountPlayer(width: 1_280, height: 533, fixture: "PGSRec709.mkv", textSize: size) {
                $0.position = belowPicture ? .belowPicture : .bottom
                $0.hideAfterSeconds = 0
                $0.prefersTitleInDock = belowPicture
            }
            defer { player.finish() }
            let host = player.host
            func details() -> NSObject? {
                host.ownSceneElements().first {
                    $0.accessibilityHint == "Opens title, episode and playback details."
                        && $0.accessibilityTraits.contains(.button) && !$0.accessibilityTraits.contains(.notEnabled)
                }
            }
            try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) { details() != nil },
                         "no title to press: \(host.accessibleText())")
            try #require(try #require(details()).accessibilityActivate())
            try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { host.dockPanelFrame != nil },
                         "the details opened no panel in the window")
            try await Task.sleep(for: .milliseconds(500))
            let panel = try #require(host.dockPanelFrame)
            let window = UIAccessibility.convertToScreenCoordinates(host.rootView.bounds, in: host.rootView)
            print("QA_TITLE_DETAILS \(belowPicture ? "below" : "over") \(size) panel=\(panel) window=\(window)")
            #expect(window.insetBy(dx: -1, dy: -1).contains(panel), "outside the window: \(panel)")
            #expect(host.rootView.window?.rootViewController?.presentedViewController == nil, "a popover is up")
            widths.append(panel.width)
        }
        try #require(widths.count == 2)
        #expect(abs(widths[0] - widths[1]) <= 1, "one panel, two widths: \(widths)")
    }

    /// A title wider than the window must not widen the window the player lays out for: with the
    /// dock over the picture an unseen copy of the title did, so Tools was wider than the window
    /// and the panels left it (batch 39, found by the checker before candidate 93).
    @Test(.timeLimit(.minutes(2)), arguments: [(CGFloat(900), DynamicTypeSize.large), (1_280, .accessibility5)])
    func aTitleLongerThanTheWindowKeepsEveryPanelInsideIt(width: CGFloat, size: DynamicTypeSize) async throws {
        let title = String(String(repeating: "The Lighthouse Keepers of the Northern Harbor ", count: 3).prefix(120))
        let recorder = PlayerDockRowRecorder()
        let player = try await mountPlayer(title: title, width: width, height: 533, fixture: "PGSRec709.mkv",
                                           dockRows: recorder, textSize: size) {
            $0.position = .bottom
            $0.hideAfterSeconds = 0
            $0.prefersTitleInDock = false
        }
        defer { player.finish() }
        let host = player.host
        func control(_ matches: (NSObject) -> Bool) -> NSObject? {
            SwiftUIViewDiagnosticHost.elements(host.rootView).first {
                $0.accessibilityTraits.contains(.button) && !$0.accessibilityTraits.contains(.notEnabled) && matches($0)
            }
        }
        let window = UIAccessibility.convertToScreenCoordinates(host.rootView.bounds, in: host.rootView)
        let presses: [(name: String, find: () -> NSObject?)] = [
            ("Tools", { control { $0.accessibilityLabel == "Player Tools" } }),
            ("Details", { control { $0.accessibilityHint == "Opens title, episode and playback details." } }),
        ]
        for press in presses {
            try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) { press.find() != nil },
                         "no \(press.name) to press: \(host.accessibleText())")
            try #require(try #require(press.find()).accessibilityActivate())
            try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { host.dockPanelFrame != nil },
                         "\(press.name) opened no panel")
            try await Task.sleep(for: .milliseconds(500))
            let panel = try #require(host.dockPanelFrame)
            print("QA_LONG_TITLE \(Int(width)) \(size) \(press.name) panel=\(panel) window=\(window)")
            #expect(window.insetBy(dx: PlayerDockPanelPlacement.margin - 1, dy: -1).contains(panel),
                    "\(press.name) is not inside the window: \(panel) in \(window)")
            // The title's button is under the open panel's layer: each panel is closed first.
            try #require(host.activateMenu(PlayerCinematicChromePolicy.closeMenuTitle), "\(press.name) has no Close: \(host.menuText())")
            try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { host.dockPanelFrame == nil })
        }
        #expect(recorder.rows.allSatisfy { $0.width <= width }, "the dock was planned \(recorder.rows.map(\.width)) wide in \(width)")
    }

    /// While a film named by its file opens there is no artwork card and no dock, and the title bar
    /// shows. Its title was a button there: a press hid the title and Back and opened nothing, and
    /// the panel came up by itself when the film started. It is only read until there is a dock.
    @Test(.timeLimit(.minutes(1))) func theTitleIsNoButtonUntilThereIsADockToOpenItsDetails() async throws {
        @MainActor final class Opening { var isHeld = true }
        let opening = Opening()
        let name = "NativeMediaAuthoredChapters.mkv"
        let hooks = AppState.TestHooks(beforePlayerReportsReady: { @MainActor in
            while opening.isHeld, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
        })
        // The hold comes after the film has started, and a film that runs brings the dock at 0.25 s.
        // At a quarter of its speed that is a second away, well after the reading below.
        let player = try await mountPlayer(title: name, width: 1_280, height: 533, waitsForPlayback: false,
                                           savedSpeed: 0.25, testHooks: hooks) {
            $0.position = .bottom
            $0.hideAfterSeconds = 0
            $0.prefersTitleInDock = false
        }
        defer { opening.isHeld = false; player.finish() }
        let host = player.host
        func details() -> NSObject? {
            SwiftUIViewDiagnosticHost.elements(host.rootView).first {
                $0.accessibilityHint == "Opens title, episode and playback details." && $0.accessibilityTraits.contains(.button)
            }
        }
        func title() -> NSObject? {
            SwiftUIViewDiagnosticHost.elements(host.rootView).first {
                ($0.accessibilityLabel ?? "").contains("NativeMediaAuthoredChapters") && $0.accessibilityFrame.height > 0
            }
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) { title() != nil && button(host, "Close player") != nil },
                     "the title bar does not show while the film opens: \(host.accessibleText())")
        try await Task.sleep(for: .milliseconds(500))
        #expect(button(host, "Player Tools") == nil, "there is a dock already, so this is not the opening")
        #expect(details() == nil, "the title is a button with no dock to open its details over")
        opening.isHeld = false
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(20)) { button(host, "Player Tools") != nil && details() != nil },
                     "the title never became the details button: \(host.accessibleText())")
        #expect(host.dockPanelFrame == nil, "the details opened by themselves as the film started")
        #expect(button(host, "Close player") != nil)
        try #require(try #require(details()).accessibilityActivate())
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { host.dockPanelFrame != nil }, "the details open no panel")
    }

    /// The title's own Picture button, in the dock below the picture: it is there when the dock
    /// appears and does not go again (batch 43). The dock is an ornament this host does not show (it
    /// finds the window's copies of the four menus and nothing else), so this reads what the row was
    /// told to draw; how it looks and that it keeps its place is seen in the simulator.
    @Test(.timeLimit(.minutes(1))) func theTitlesPictureButtonIsThereFromTheDocksFirstAppearance() async throws {
        let recorder = PlayerDockRowRecorder()
        let player = try await mountPlayer(width: 1_400, height: 583, waitsForPlayback: false, dockRows: recorder, savedSpeed: 0.25) {
            $0.position = .belowPicture
            $0.hideAfterSeconds = 0
            $0.prefersTitleInDock = true
        }
        defer { player.finish() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(20)) { recorder.rows.last?.titlePicture == .ready },
                     "Picture never became ready: \(recorder.rows)")
        let clock = player.engine.currentTime
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(20)) { player.engine.currentTime > clock + 0.5 })
        let pictures = recorder.rows.map(\.titlePicture)
        print("QA_TITLE_PICTURE ready at \(clock) s, row by row \(pictures)")
        #expect(!pictures.contains(.absent), "the dock was shown without it: \(pictures)")
        #expect(pictures.last == .ready)
    }

    /// The dock's row is laid out once (lead, 11:25): every control has its place when the dock
    /// appears, one that is not ready is there and disabled, and nothing moves when the film
    /// counts as started a quarter second later. Pinned: three that used to arrive late, on a
    /// film with chapters. Below the picture this host does not draw the ornament's row; there the row's plan is compared.
    @Test(.timeLimit(.minutes(3)), arguments: [false, true], [DynamicTypeSize.large, .accessibility5])
    func nothingInTheDockMovesWhenTheFilmGetsGoing(belowPicture: Bool, size: DynamicTypeSize) async throws {
        let recorder = PlayerDockRowRecorder()
        // The dock appears when the film counts as started, at 0.25 s, never before: the row is
        // read at its first appearance, and a quarter of the speed keeps that reading close to it.
        let player = try await mountPlayer(width: 1_400, height: 583, waitsForPlayback: false, dockRows: recorder,
                                           textSize: size, savedSpeed: 0.25) {
            $0.position = belowPicture ? .belowPicture : .bottom
            $0.hideAfterSeconds = 0
            if belowPicture { $0.prefersTitleInDock = true }
            $0.prefersVolumeInDock = false
            $0.dockShortcut = .chapters
            for pin in [PlayerControlPreferences.DockShortcut.zoom, .picture] { $0.toggleDockShortcut(pin) }
        }
        defer { player.finish() }
        let host = player.host
        struct Control: Equatable { let frame: CGRect; let enabled: Bool; let value: String }
        /// The deck's own buttons: in its band, never an element of an open panel.
        func dock() -> [String: Control] {
            let buttons = SwiftUIViewDiagnosticHost.elements(host.rootView).filter { $0.accessibilityTraits.contains(.button) }
            guard let tools = buttons.first(where: { $0.accessibilityLabel == "Player Tools" })?.accessibilityFrame,
                  tools.height > 0 else { return [:] }
            var found: [String: Control] = [:]
            for button in buttons where abs(button.accessibilityFrame.midY - tools.midY) < 8 {
                let name = button.accessibilityLabel ?? ""
                // Play's own label follows what it does next; its place is what counts.
                let key = ["Play", "Pause"].contains(name) ? "Play or Pause" : name
                found[key] = Control(frame: button.accessibilityFrame, enabled: !button.accessibilityTraits.contains(.notEnabled),
                                     value: button.accessibilityValue ?? "")
            }
            return found
        }
        let pinned = ["Chapters", "Adjust Picture", "Picture"]
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(20)) { !recorder.rows.isEmpty },
                     "the dock never appeared: \(host.accessibleText())")
        if !belowPicture {
            try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { !dock().isEmpty })
        }
        let clock = player.engine.currentTime
        let first = dock()
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(20)) { player.engine.currentTime > clock + 1 },
                     "the film did not get going: \(player.engine.currentTime)")
        let later = dock()
        print("QA_DOCK_ROW \(belowPicture ? "below" : "over") \(size) first at \(clock) s "
              + "rows=\(recorder.rows.count) "
              + "waiting=\(first.filter { !$0.value.enabled }.keys.sorted()) pins=\(recorder.rows.last?.plan.shortcuts.map(\.rawValue) ?? [])")
        #expect(recorder.rows.allSatisfy { $0.plan == recorder.rows.first?.plan }, "the row was laid out again: \(recorder.rows.map(\.plan.shortcuts))")
        #expect(Set(recorder.rows.map(\.width)).count == 1)
        #expect(recorder.rows.first?.plan.shortcuts == [.chapters, .zoom, .picture], "\(String(describing: recorder.rows.first))")
        guard !belowPicture else { return }
        #expect(pinned.allSatisfy { first[$0] != nil }, "not in the dock at first: \(first.keys.sorted())")
        for name in pinned where first[name]?.enabled == false {
            #expect(["Getting ready", "Not available for this video"].contains(first[name]?.value ?? ""),
                    "\(name) waits without saying why: \(first[name]?.value ?? "")")
        }
        #expect(first.mapValues(\.frame) == later.mapValues(\.frame), "moved: \(first.filter { later[$0.key]?.frame != $0.value.frame })")
        #expect(pinned.allSatisfy { later[$0]?.enabled == true }, "still waiting: \(later.filter { !$0.value.enabled }.keys.sorted())")
    }

    /// An episode's Next has its place from the dock's first appearance (lead, 11:53): dimmed and
    /// disabled, saying why, while the next episode is looked for and when there is none. A film
    /// has no such place. Nothing beside it moves when the look-up is answered.
    ///
    /// `heldBack`: the look-up's answer is held until the dock is up. Without the hold the empty
    /// library answers "none" from its own database before the dock appears: there is nothing to
    /// keep a place for, the row is laid out without Next and nothing moves. That is why the first
    /// version of this test failed (run 92), and the second case here records it: Next has a place
    /// exactly when the dock was up before the answer.
    @Test(.timeLimit(.minutes(2)), arguments: [(true, true), (true, false), (false, false)])
    func nextKeepsItsPlaceWhileTheNextEpisodeIsLookedFor(episode: Bool, heldBack: Bool) async throws {
        @MainActor final class Answer { var isHeld = false; var dockWasUp: Bool? }
        let answer = Answer()
        answer.isHeld = heldBack
        let recorder = PlayerDockRowRecorder()
        let hooks = AppState.TestHooks(beforeNextEpisodeAnswer: { @MainActor in
            answer.dockWasUp = !recorder.rows.isEmpty
            while answer.isHeld, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
        })
        let player = try await mountPlayer(width: 1_400, height: 583, waitsForPlayback: false, dockRows: recorder,
                                           episodeId: episode ? "harbor-s1e1" : nil,
                                           looksForNext: episode ? .init(season: 1, episode: 2) : nil, testHooks: hooks) {
            $0.position = .bottom
            $0.hideAfterSeconds = 0
            $0.prefersNextInDock = true
        }
        defer { player.finish() }
        let host = player.host
        func element(_ label: String) -> NSObject? {
            SwiftUIViewDiagnosticHost.elements(host.rootView).first {
                $0.accessibilityLabel == label && $0.accessibilityTraits.contains(.button)
            }
        }
        func skips() -> [CGRect] {
            SwiftUIViewDiagnosticHost.elements(host.rootView)
                .filter { ($0.accessibilityLabel ?? "").hasSuffix("10 seconds") && $0.accessibilityTraits.contains(.button) }
                .map(\.accessibilityFrame)
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(20)) { !skips().isEmpty },
                     "the dock never appeared: \(host.accessibleText())")
        let first = (next: element("Next Episode"), skips: skips())
        print("QA_DOCK_NEXT episode=\(episode) held=\(heldBack) at \(player.engine.currentTime) s value=\(first.next?.accessibilityValue ?? "none") dockUpBeforeAnswer=\(String(describing: answer.dockWasUp)) rows=\(recorder.rows.map(\.holdsNext))")
        if heldBack {
            try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { answer.dockWasUp != nil }, "the look-up never ran")
            #expect(first.next?.accessibilityValue == "Looking for the next episode", "\(String(describing: first.next?.accessibilityValue))")
        }
        if !episode {
            #expect(first.next == nil && answer.dockWasUp == nil, "a film has a place for Next, or looked for one")
        } else if !heldBack {
            try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { answer.dockWasUp != nil }, "the look-up never ran")
            #expect((first.next != nil) == answer.dockWasUp, "a place without a look-up to wait for, or none during one")
        }
        #expect(first.next.map { $0.accessibilityTraits.contains(.notEnabled) } ?? true)
        let place = first.next?.accessibilityFrame
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(20)) { player.engine.currentTime > 1.5 })
        answer.isHeld = false
        if first.next != nil {
            // Nothing follows in this isolated library, so the look-up's answer is "none".
            #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
                element("Next Episode")?.accessibilityValue == "No next episode found"
            }, "\(String(describing: element("Next Episode")?.accessibilityValue))")
        }
        #expect(element("Next Episode")?.accessibilityFrame == place)
        #expect(skips() == first.skips)
        #expect(Set(recorder.rows.map(\.holdsNext)).count == 1, "Next's place came or went: \(recorder.rows.map(\.holdsNext))")
    }

    /// Subtitles pressed as soon as the dock offers it: the dock's panel opens, not the full
    /// list. On candidate 91 that first press opened the full list and every later one the panel.
    /// Without a loaded file the list is empty until the film's own tracks are reported: the
    /// panel says it is reading them (or has them already) and fills in. The dock appears when
    /// the film counts as started (0.25 s), so no press can come before that; a quarter of the
    /// speed, as if the viewer had kept it, keeps the press close to it. The film time of the
    /// press is printed, not required. A dock that is up while the opening is still unfinished
    /// is another case, not covered here.
    @Test(.timeLimit(.minutes(2)), arguments: [false, true], [false, true])
    func subtitlesPressedAsTheFilmStartsOpensTheDocksPanel(belowPicture: Bool, loadedFile: Bool) async throws {
        let player = try await mountPlayer(width: 1_400, height: 583, fixture: "PGSRec709.mkv", waitsForPlayback: false,
                                           savedSpeed: 0.25) {
            $0.position = belowPicture ? .belowPicture : .bottom
            $0.hideAfterSeconds = 0
            if belowPicture { $0.prefersTitleInDock = true }
        }
        defer { player.finish() }
        let host = player.host
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("first-\(UUID().uuidString).srt")
        try "1\n00:00:00,000 --> 01:00:00,000\nHeld cue\n".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        func panelText() -> [String] { host.dockPanelElements().compactMap(\.accessibilityLabel) }
        func subtitles() -> NSObject? {
            host.ownSceneElements().first {
                $0.accessibilityLabel == "Subtitles" && $0.accessibilityTraits.contains(.button)
                    && !$0.accessibilityTraits.contains(.notEnabled)
            }
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(20)) { player.engine.isPlaying && subtitles() != nil },
                     "the dock never offered Subtitles: \(host.accessibleText())")
        // Loaded any earlier, the opening's own start dropped it, and the film's tracks stood in for it.
        if loadedFile {
            player.engine.loadExternalSubtitles([Subtitle(id: "held", language: "en", fileName: "Held.srt",
                                                          url: url.absoluteString, format: .srt)])
            player.engine.selectSubtitleTrack(0)
        }
        let clock = player.engine.currentTime
        try #require(subtitles()?.accessibilityActivate() == true)
        let opened = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { host.dockPanelFrame != nil }
        let first = panelText()
        print("QA_FIRST_SUBTITLES \(belowPicture ? "below" : "over") file=\(loadedFile) rows=\(first) pressed at \(clock) s "
              + "panel=\(String(describing: host.dockPanelFrame)) sheet=\(host.isPresentationOnScreen)")
        #expect(opened && !host.isPresentationOnScreen,
                "pressed at \(clock) s, Subtitles opened \(host.presentedText().prefix(8)) instead of the dock's panel")
        if loadedFile {
            #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { panelText().contains { $0.contains("Held") } },
                    "the loaded file is not in the list: \(panelText())")
        } else {
            #expect(first.contains { $0.contains("PGS") || $0.contains("Looking for subtitles") }, "the panel opened blank: \(first)")
        }
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(8)) { panelText().contains { $0.contains("English PGS") } },
                "the film's own tracks never filled in: \(panelText())")
        // It stays through the moment the film counts as started.
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) { player.engine.currentTime > clock + 1 })
        #expect(host.dockPanelFrame != nil, "the panel closed by itself as the film got going")
    }

    /// The film is up and its room is being prepared, in either player: the dock's Subtitles opens
    /// the dock's panel, not the full list, and Picture is there and works. Both waited for the
    /// opening to end before. The step is held before the system is asked for the room, then refused:
    /// no room opens here. What the dock does between that request and the room appearing is not seen
    /// by this test. Picture is pressed where this host shows it, pinned in the dock over the picture;
    /// the title's own, below the picture, is read from the row it was laid out in.
    @Test(.timeLimit(.minutes(3)), arguments: [PlayerPlaybackMode.ksPlayerDirect, .apple], [false, true])
    func theDockWorksWhileTheRoomIsBeingPrepared(mode: PlayerPlaybackMode, belowPicture: Bool) async throws {
        let recorder = PlayerDockRowRecorder()
        struct Steps { var isHeld = true, asked = 0, ended = 0 }
        let steps = OSAllocatedUnfairLock(initialState: Steps())
        let hooks = AppState.TestHooks(
            playerRoomStep: { step in
                guard step == .asked else { return false }
                steps.withLock { $0.asked += 1 }
                while steps.withLock({ $0.isHeld }), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(20)) }
                return false
            },
            playerEvent: { event in if event == .openingEnded { steps.withLock { $0.ended += 1 } } })
        let fixture = mode == .apple ? "NativeLocalEmbeddedCaption.mp4" : "PGSRec709.mkv"
        // The Apple film is short: at a quarter of its speed it outlasts the held room.
        let player = try await mountPlayer(width: 1_400, height: 583, fixture: fixture, mode: mode, waitsForPlayback: false,
                                           dockRows: recorder, savedSpeed: 0.25, testHooks: hooks) {
            $0.position = belowPicture ? .belowPicture : .bottom
            $0.hideAfterSeconds = 0
            if belowPicture { $0.prefersTitleInDock = true } else { $0.toggleDockShortcut(.picture) }
        }
        defer { steps.withLock { $0.isHeld = false }; player.finish() }
        func dockButton(_ label: String) -> NSObject? {
            player.host.ownSceneElements().first {
                $0.accessibilityLabel == label && $0.accessibilityTraits.contains(.button)
                    && !$0.accessibilityTraits.contains(.notEnabled) && $0.accessibilityFrame.height > 0
            }
        }
        func inPanel(_ label: String) -> NSObject? {
            player.host.dockPanelElements().first { $0.accessibilityLabel == label }
        }
        func pictureIsReady() -> Bool {
            belowPicture ? recorder.rows.last?.titlePicture == .ready : dockButton("Picture") != nil
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("room-\(UUID().uuidString).srt")
        try "1\n00:00:00,000 --> 01:00:00,000\nHeld cue\n".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(20)) {
            steps.withLock { $0.asked } == 1 && dockButton("Subtitles") != nil
        }, "asked \(steps.withLock { $0.asked }): \(player.host.accessibleText())")
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { pictureIsReady() },
                "no Picture to press while the room is prepared: \(recorder.rows.map(\.titlePicture))")
        let place = dockButton("Picture")?.accessibilityFrame
        if !belowPicture {
            try #require(dockButton("Picture")?.accessibilityActivate() == true)
            #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { player.host.dockPanelFrame != nil },
                    "Picture opened nothing while the room is prepared")
        }
        try #require(dockButton("Subtitles")?.accessibilityActivate() == true)
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { player.host.dockPanelFrame != nil }
                    && !player.host.isPresentationOnScreen,
                "Subtitles opened \(player.host.presentedText().prefix(8)) instead of the dock's panel: \(recorder.fullLists)")
        // Over an open Picture page, the panel is the Subtitles one only once it has Subtitles' Close.
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { inPanel("Close subtitles") != nil })
        if mode == .ksPlayerDirect {
            // The file comes once the dock is there, and is chosen as a viewer chooses it. Loaded any earlier, the
            // opening's own start dropped it, and the panel spoke for the film's picture track, which has no lines.
            player.engine.loadExternalSubtitles([Subtitle(id: "held", language: "en", fileName: "Held.srt",
                                                          url: url.absoluteString, format: .srt)])
            func heldRow() -> NSObject? {
                player.host.dockPanelElements().first {
                    $0.accessibilityTraits.contains(.button) && ($0.accessibilityLabel ?? "").contains("Held")
                }
            }
            try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { heldRow() != nil },
                         "the loaded file is not in the list: \(player.host.dockPanelElements().compactMap(\.accessibilityLabel))")
            try #require(heldRow()?.accessibilityActivate() == true)
            // A choice closes the panel.
            try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
                player.host.dockPanelFrame == nil && dockButton("Subtitles") != nil
            }, "choosing a subtitle left its panel open")
            #expect(player.engine.hasSelectedLoadedTextSubtitle, "the chosen file is not the one shown")
            try #require(dockButton("Subtitles")?.accessibilityActivate() == true)
            try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { inPanel("Close subtitles") != nil })
            // Matching a line asks for a finished opening. Offered before that, every press would say
            // that the timing had changed.
            try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(8)) { inPanel("Adjust subtitle timing") != nil },
                         "no timing for the loaded file: \(player.host.dockPanelElements().compactMap(\.accessibilityLabel))")
            try #require(inPanel("Adjust subtitle timing")?.accessibilityActivate() == true)
            try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { inPanel("Back to subtitles") != nil })
            #expect(player.host.menuText().contains { $0.contains("Held") }, "the timing is another track's: \(player.host.menuText())")
            #expect(inPanel("Match a subtitle line") == nil, "a line can be matched before the opening has ended")
            #expect(player.host.menuText().contains { $0.contains("Getting ready") }, "no word why no line can be matched: \(player.host.menuText())")
        }
        // The opening really was unfinished all that time, and its end closes nothing.
        #expect(steps.withLock { $0.ended } == 0, "the opening had ended: this shows nothing")
        steps.withLock { $0.isHeld = false }
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { steps.withLock { $0.ended } == 1 })
        try await Task.sleep(for: .milliseconds(300))
        #expect(player.host.dockPanelFrame != nil, "the panel closed when the opening ended")
        if mode == .ksPlayerDirect {
            #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { inPanel("Match a subtitle line") != nil },
                    "no line to match once the opening had ended: \(player.host.dockPanelElements().compactMap(\.accessibilityLabel))")
        }
        // With the panel closed again, Picture is where it was while the room was prepared, and still works.
        try #require(inPanel("Close subtitles")?.accessibilityActivate() == true)
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) {
            player.host.dockPanelFrame == nil && pictureIsReady() && dockButton("Picture")?.accessibilityFrame == place
        }, "Picture was at \(String(describing: place)), now \(String(describing: dockButton("Picture")?.accessibilityFrame))")
    }

    /// The dock appears with the film's clock, a moment before the opening's own check has seen the
    /// film run (run 93: ten failures from one press in that moment). Held there, a press on Subtitles
    /// opens the dock's panel, in either player, also with no track known yet, and Picture can be
    /// pressed; the opening's end then closes nothing. In 93 the same press opened the full list.
    @Test(.timeLimit(.minutes(2)), arguments: [(PlayerPlaybackMode.ksPlayerDirect, true), (.ksPlayerDirect, false), (.apple, false)])
    func subtitlesPressedBeforeTheOpeningIsConfirmedOpensTheDocksPanel(mode: PlayerPlaybackMode, loadedFile: Bool) async throws {
        struct Steps { var isHeld = true, held = 0, ended = 0 }
        let steps = OSAllocatedUnfairLock(initialState: Steps())
        @Sendable func hold() async {
            steps.withLock { $0.held += 1 }
            while steps.withLock({ $0.isHeld }), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(20)) }
        }
        let hooks = AppState.TestHooks(
            beforePlayerReportsReady: { await hold() },
            playerEvent: { event in if event == .openingEnded { steps.withLock { $0.ended += 1 } } })
        let recorder = PlayerDockRowRecorder()
        let appleReadiness: (@MainActor () async -> Void)? = if mode == .apple { { await hold() } } else { nil }
        let speed: Float? = mode == .apple ? 0.25 : nil
        // The Apple film is short: at a quarter of its speed it outlasts the hold.
        let player = try await mountPlayer(width: 1_400, height: 583,
                                           fixture: mode == .apple ? "NativeLocalEmbeddedCaption.mp4" : "PGSRec709.mkv", mode: mode,
                                           waitsForPlayback: false, dockRows: recorder, savedSpeed: speed,
                                           testHooks: hooks, appleReadiness: appleReadiness) {
            $0.position = .bottom
            $0.hideAfterSeconds = 0
            $0.toggleDockShortcut(.picture)
        }
        defer { steps.withLock { $0.isHeld = false }; player.finish() }
        let host = player.host
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("early-\(UUID().uuidString).srt")
        try "1\n00:00:00,000 --> 01:00:00,000\nHeld cue\n".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(20)) {
            steps.withLock { $0.held } == 1 && button(host, "Subtitles") != nil
        }, "held \(steps.withLock { $0.held }), no dock before the opening is confirmed: \(host.accessibleText())")
        // Loaded any earlier, the opening's own start dropped it, and the film's tracks stood in for it.
        if loadedFile {
            player.engine.loadExternalSubtitles([Subtitle(id: "held", language: "en", fileName: "Held.srt",
                                                          url: url.absoluteString, format: .srt)])
            player.engine.selectSubtitleTrack(0)
        }
        #expect(button(host, "Picture") != nil, "Picture still waits though the film plays")
        try #require(button(host, "Subtitles")?.accessibilityActivate() == true)
        let opened = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { host.dockPanelFrame != nil }
        let rows = host.dockPanelElements().compactMap(\.accessibilityLabel)
        print("QA_EARLY_SUBTITLES \(mode) file=\(loadedFile) at \(player.engine.currentTime) s opened=\(opened) rows=\(rows) \(recorder.fullLists)")
        #expect(opened && !host.isPresentationOnScreen, "the full list came up: \(recorder.fullLists)")
        if loadedFile {
            #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
                host.dockPanelElements().contains { ($0.accessibilityLabel ?? "").contains("Held") }
            }, "the loaded file is not in the list: \(host.dockPanelElements().compactMap(\.accessibilityLabel))")
        } else {
            #expect(rows.contains { $0.contains("PGS") || $0.contains("Looking for subtitles")
                                    || (mode == .apple && $0 != "Subtitles" && $0 != "Close subtitles") }, "the panel opened blank: \(rows)")
        }
        #expect(steps.withLock { $0.ended } == 0, "the opening had ended: this shows nothing")
        steps.withLock { $0.isHeld = false }
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) { steps.withLock { $0.ended } == 1 })
        if mode == .ksPlayerDirect {
            #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(8)) {
                host.dockPanelElements().contains { ($0.accessibilityLabel ?? "").contains("English PGS") }
            }, "the film's own tracks never filled in: \(host.dockPanelElements().compactMap(\.accessibilityLabel))")
        }
        try await Task.sleep(for: .milliseconds(300))
        #expect(host.dockPanelFrame != nil && !host.isPresentationOnScreen, "the panel closed when the opening was confirmed")
    }

    /// The second half of that wait: the system has been asked for the room and it has not appeared.
    /// An open Subtitles panel stays, a press opens it again, and Picture stays where it is. Once the
    /// room is there the window's panel closes. No room opens here: only the app's own two marks are set.
    /// Picture is pressed where this host shows it, pinned in the dock over the picture; the title's own,
    /// below the picture, is read from the row it was laid out in.
    @Test(.timeLimit(.minutes(2)), arguments: [false, true]) func theDockWorksUntilTheRoomAppears(belowPicture: Bool) async throws {
        let recorder = PlayerDockRowRecorder()
        let player = try await mountPlayer(width: 1_400, height: 583, fixture: "PGSRec709.mkv", dockRows: recorder, savedSpeed: 0.25) {
            $0.position = belowPicture ? .belowPicture : .bottom
            $0.hideAfterSeconds = 0
            if belowPicture { $0.prefersTitleInDock = true } else { $0.toggleDockShortcut(.picture) }
        }
        defer {
            player.state.isImmersiveSpaceOpen = false
            player.state.cancelImmersiveTransition()
            player.finish()
        }
        func dockButton(_ label: String) -> NSObject? {
            player.host.ownSceneElements().first {
                $0.accessibilityLabel == label && $0.accessibilityTraits.contains(.button)
                    && !$0.accessibilityTraits.contains(.notEnabled) && $0.accessibilityFrame.height > 0
            }
        }
        func panel(isOpen: Bool, within seconds: Int = 4) async -> Bool {
            await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(seconds)) { (player.host.dockPanelFrame != nil) == isOpen }
        }
        func pictureIsReady() -> Bool {
            belowPicture ? recorder.rows.last?.titlePicture == .ready : dockButton("Picture") != nil
        }
        func closeSubtitles() -> NSObject? {
            player.host.dockPanelElements().first { $0.accessibilityLabel == "Close subtitles" }
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(20)) {
            dockButton("Subtitles") != nil && pictureIsReady()
        }, "\(player.host.accessibleText())")
        let place = dockButton("Picture")?.accessibilityFrame
        try #require(dockButton("Subtitles")?.accessibilityActivate() == true)
        try #require(await panel(isOpen: true))

        try #require(player.state.beginImmersiveTransition())
        #expect(await !panel(isOpen: false, within: 1), "the open panel closed when the room was asked for")
        try #require(closeSubtitles()?.accessibilityActivate() == true)
        try #require(await panel(isOpen: false))
        #expect(pictureIsReady() && dockButton("Picture")?.accessibilityFrame == place,
                "Picture went, or moved, while the room was on its way: \(recorder.rows.map(\.titlePicture))")
        if !belowPicture {
            try #require(dockButton("Picture")?.accessibilityActivate() == true)
            #expect(await panel(isOpen: true), "a press on Picture did nothing while the room was on its way")
        }
        try #require(dockButton("Subtitles")?.accessibilityActivate() == true)
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { closeSubtitles() != nil },
                "a press on Subtitles did nothing while the room was on its way")
        #expect(!player.host.isPresentationOnScreen)

        player.state.isImmersiveSpaceOpen = true
        player.state.cancelImmersiveTransition()
        #expect(await panel(isOpen: false), "the window's panel stayed once the room was there")
    }

    /// The full subtitle list was open when a room came by itself: it stayed, unseen, and the room
    /// offered no search or translation until somebody closed it. It stays while the room is on its
    /// way and goes when the room is there. The app's own marks are set, no room opens.
    @Test(.timeLimit(.minutes(1))) func theFullSubtitleListClosesWhenTheRoomIsThere() async throws {
        let player = try await mountPlayer()
        defer {
            player.state.isImmersiveSpaceOpen = false
            player.state.cancelImmersiveTransition()
            player.finish()
        }
        let host = player.host
        func listIsOpen() -> Bool { host.isPresentationOnScreen && host.menuText().contains("Done") }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { button(host, "Subtitles") != nil }, "\(host.accessibleText())")
        try #require(button(host, "Subtitles")?.accessibilityActivate() == true)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            listIsOpen() || host.menuText().contains { $0.contains("No subtitle tracks are listed") }
        }, "\(host.menuText())")
        if !listIsOpen() { try #require(host.activateMenu("Add subtitles"), "\(host.menuText())") }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { listIsOpen() }, "\(host.menuText())")

        try #require(player.state.beginImmersiveTransition())
        #expect(await !SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(1)) { !listIsOpen() },
                "the list closed though the room was only asked for")
        player.state.isImmersiveSpaceOpen = true
        player.state.cancelImmersiveTransition()
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { !host.isMenuOpen },
                "the list is still open under the room: \(host.menuText())")
    }

    /// A saved subtitle was being read when the room came. The list used to stop the read as it closed.
    /// The read is held until the room is there, then finishes there; if the saved copy is gone by then,
    /// the room's Subtitles says so in the list's words.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func aSubtitleBeingReadIsNotLostToTheRoom(copyIsStillThere: Bool) async throws {
        @MainActor final class Read { var isHeld = true; var began = false }
        let read = Read()
        let hooks = AppState.TestHooks(beforeSubtitleFileRead: { @MainActor in
            read.began = true
            while read.isHeld, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
        })
        let film = try NativeEngineFixtures.url("NativeMediaAuthoredChapters.mkv")
        let bytes = Int64(try film.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        let copy = DownloadTask(id: "saved-\(UUID())", mediaId: "harbor", episodeId: nil, fileName: film.lastPathComponent,
                                status: .completed, bytesWritten: bytes, totalBytes: bytes, destinationPath: film.path, mediaType: "movie")
        let stream = try #require(DownloadPlaybackPolicy.sessionRequest(for: copy)?.stream)
        let scope = try #require(SavedDownloadSubtitleScope(stream: stream, episodeID: nil))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("saved-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let text = folder.appendingPathComponent("Dialogue.en.srt")
        try "1\n00:00:00,000 --> 00:02:00,000\nSaved line\n".write(to: text, atomically: true, encoding: .utf8)
        let saved = try PreparedExternalSubtitle.loadLocalFile(text, keepBody: true)
        let player = try await mountPlayer(remote: stream, beforeMount: { state in
            try await state.database.saveDownloadTask(copy)
            try await state.database.saveDownloadSubtitle(saved, in: scope, replacing: nil)
        }, testHooks: hooks)
        defer {
            read.isHeld = false
            player.state.isImmersiveSpaceOpen = false
            player.state.cancelImmersiveTransition()
            player.finish()
        }
        let host = player.host
        func listIsOpen() -> Bool { host.isPresentationOnScreen && host.menuText().contains("Done") }
        /// Presses a button in the list, wherever it has to be scrolled to.
        func pressInList(_ label: String) async -> Bool {
            await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
                if host.activateMenu(containing: label) { return true }
                var views = [host.rootView.window?.rootViewController?.presentedViewController?.view].compactMap { $0 }
                while !views.isEmpty {
                    let view = views.removeFirst()
                    if let list = view as? UIScrollView, list.contentSize.height > list.bounds.height, list.bounds.height > 200 {
                        let bottom = list.contentSize.height - list.bounds.height
                        let next = list.contentOffset.y >= bottom - 1 ? 0 : min(bottom, list.contentOffset.y + list.bounds.height * 0.5)
                        list.setContentOffset(CGPoint(x: list.contentOffset.x, y: next), animated: false)
                        list.layoutIfNeeded()
                        return false
                    }
                    views += view.subviews
                }
                return false
            }
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { button(host, "Subtitles") != nil }, "\(host.accessibleText())")
        try #require(button(host, "Subtitles")?.accessibilityActivate() == true)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            listIsOpen() || host.menuText().contains { $0.contains("No subtitle tracks are listed") }
        }, "\(host.menuText())")
        if !listIsOpen() { try #require(host.activateMenu("Add subtitles"), "\(host.menuText())") }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { listIsOpen() }, "\(host.menuText())")
        try #require(await pressInList("Use Saved Subtitle"), "\(host.menuText())")
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { read.began }, "the read never began: \(host.menuText())")

        try #require(player.state.beginImmersiveTransition())
        player.state.isImmersiveSpaceOpen = true
        player.state.cancelImmersiveTransition()
        #expect(await !SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(1)) { !listIsOpen() }, "the list closed over the read")
        // The room's own Subtitles is open meanwhile; it is asked again once the list is gone.
        let picker = player.engine.immersiveTrackPicker
        picker.showSubtitles(choices: [], ownsInventory: { true }) { _ in false }
        let opened = try #require(picker.presentation?.id)
        if !copyIsStillThere { try await player.state.database.forgetDownloadSubtitle(in: scope, expectedID: saved.subtitle.id) }
        read.isHeld = false
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(6)) { !host.isMenuOpen },
                "the list is still open under the room: \(host.menuText())")
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { picker.presentation.map { $0.id != opened } == true },
                "the room's Subtitles still shows what it could do under the list")
        #expect(player.engine.subtitleTracks.contains { $0.name.contains("Dialogue") } == copyIsStillThere)
        #expect((picker.presentation?.note == nil) == copyIsStillThere, "\(picker.presentation?.note ?? "no line")")
    }

    /// Work in the list is not lost to the room, and a list opened in the room is left alone.
    @Test func theRoomClosesOnlyAListThatIsLeftOpenAndIdle() {
        func closes(isOpen: Bool = true, roomCameOverIt: Bool = true, isRoomThere: Bool = true, isWorking: Bool = false) -> Bool {
            PlayerCinemaEnvironmentPolicy.closesSubtitleList(isOpen: isOpen, roomCameOverIt: roomCameOverIt, isRoomThere: isRoomThere,
                                                             isWorking: isWorking)
        }
        #expect(closes())
        #expect(!closes(isOpen: false) && !closes(roomCameOverIt: false) && !closes(isRoomThere: false) && !closes(isWorking: true))
    }

    /// The room says what the closed list lost: an open file picker, an error nobody read, a search.
    @Test func theRoomSaysWhatTheClosedListLost() {
        func note(isChoosingFile: Bool = false, message: String? = nil, hasUnfinishedSearch: Bool = false) -> String? {
            PlayerCinemaEnvironmentPolicy.closedSubtitleListNote(isChoosingFile: isChoosingFile, message: message,
                                                                 hasUnfinishedSearch: hasUnfinishedSearch)
        }
        #expect(note() == nil)
        #expect(note(isChoosingFile: true)?.contains("Add it in the movie window") == true)
        #expect(note(message: "The download failed.", hasUnfinishedSearch: true) == "The download failed.")
        #expect(note(hasUnfinishedSearch: true)?.contains("Find Subtitles") == true)
        // While the list still works, only a translation is stopped by another choice.
        let waits = PlayerCinemaEnvironmentPolicy.subtitleListWorkingNote
        #expect(waits(false).hasSuffix("when it is here."))
        #expect(waits(true) == waits(false) + " Choosing another subtitle or Off stops the translation.")
    }

    /// A reconnect on the same link opens the film again and leaves the translation page's last word standing: "translating".
    /// It is the word of the opening before, so the list closes for the room and nothing is said to be on its way.
    @Test func aTranslationFromAnEarlierOpeningNoLongerRuns() {
        let first = UUID(), reopened = UUID()
        var translation = PlayerWindowTranslation()
        #expect(translation.phase(in: first) == .idle)
        translation.report(.failed("The server is away."), from: first)
        #expect(translation.phase(in: first) == .failed("The server is away.") && translation.phase(in: reopened) == .idle)
        // The page that was left behind still speaks for its own opening.
        translation.report(.idle, from: first)
        translation.report(.finished, from: reopened)
        #expect(translation.phase(in: reopened) == .finished)
    }

    /// While a room is on its way, Viewing, Episodes and Jump to Time are dimmed in their places,
    /// take no press and say why; Versions goes on working, and the row does not move. The app's own
    /// mark is set, no room opens. A pending move into Apple's player is not made here (it would open
    /// it): its table is tested in DockMenuPlacementTests, its look is for the simulator.
    @Test(.timeLimit(.minutes(2)), arguments: [false, true]) func whatWaitsForARoomSaysSoInItsPlace(episode: Bool) async throws {
        typealias Pin = PlayerControlPreferences.DockShortcut
        let pins: [Pin] = episode ? [.episodes, .jump] : [.viewing, .versions, .jump]
        let player = try await mountPlayer(width: 1_400, height: 583, fixture: "PGSRec709.mkv",
                                           alternates: ["NativeMediaAuthoredChapters.mkv"],
                                           episodeId: episode ? "harbor-s01e02" : nil, savedSpeed: 0.25) {
            $0.position = .bottom
            $0.hideAfterSeconds = 0
            $0.dockShortcut = pins[0]
            for pin in pins.dropFirst() { $0.toggleDockShortcut(pin) }
        }
        defer { player.state.cancelImmersiveTransition(); player.finish() }
        let host = player.host
        let waiting = [episode ? "Browse episodes" : "Viewing & Environments", "Jump to Time"]
        let names = waiting + (episode ? [] : ["Versions"])
        func control(_ name: String) -> NSObject? {
            host.ownSceneElements().first {
                $0.accessibilityLabel == name && $0.accessibilityTraits.contains(.button) && $0.accessibilityFrame.height > 0
            }
        }
        func waits(_ name: String) -> Bool { control(name)?.accessibilityTraits.contains(.notEnabled) == true }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) { names.allSatisfy { control($0) != nil && !waits($0) } },
                     "\(names.map { "\($0) \(control($0) != nil) waits=\(waits($0))" })")
        let places = names.map { control($0)?.accessibilityFrame }

        try #require(player.state.beginImmersiveTransition())
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { waiting.allSatisfy(waits) },
                "still takes a press: \(waiting.filter { !waits($0) })")
        for name in waiting {
            #expect(control(name)?.accessibilityValue == PlayerChromeLayoutPolicy.DockMove.reason,
                    "\(name) waits and says \(control(name)?.accessibilityValue ?? "nothing")")
        }
        #expect(names.map { control($0)?.accessibilityFrame } == places, "the row moved")
        if !episode {
            #expect(!waits("Versions"))
            try #require(control("Versions")?.accessibilityActivate() == true)
            #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { host.dockPanelFrame != nil },
                    "a press on Versions did nothing while the room was on its way")
        }

        player.state.cancelImmersiveTransition()
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { names.allSatisfy { control($0) != nil && !waits($0) } },
                "a control still waits after the room was refused")
        #expect(episode || host.dockPanelFrame != nil, "Versions closed when the room was refused")
    }

    /// What a viewer's first press meets at normal speed, for the record: the film and wall time
    /// at which the dock first offers Subtitles here, and what a press then opens. Nothing is
    /// required of the times; what the first press must open is the test above.
    @Test(.timeLimit(.minutes(1)))
    func theFirstSubtitlesPressAtNormalSpeedIsTimed() async throws {
        let began = ContinuousClock.now
        let player = try await mountPlayer(width: 1_400, height: 583, fixture: "PGSRec709.mkv", waitsForPlayback: false) {
            $0.position = .bottom
            $0.hideAfterSeconds = 0
        }
        defer { player.finish() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(20)) {
            player.engine.isPlaying && button(player.host, "Subtitles") != nil
        }, "the dock never offered Subtitles: \(player.host.accessibleText())")
        let film = player.engine.currentTime, wall = ContinuousClock.now - began
        try #require(button(player.host, "Subtitles")?.accessibilityActivate() == true)
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { player.host.isMenuOpen })
        print("QA_FIRST_SUBTITLES_NORMAL film=\(film) s wall=\(wall) panel=\(player.host.dockPanelFrame != nil) "
              + "startedAt=\(PlayerViewStatePolicy.postStartProgressMinimumTime) s")
    }

    /// The dock's four panels (Subtitles, Tools, Speed, the title's details) replace one
    /// another: with one open, a press on another's control closes it and opens the new one.
    /// On candidate 87 the details button, and Subtitles, did nothing while another panel was
    /// up (run 87: the details press left the Tools panel's exact frame in place). Every
    /// ordered pair, both dock positions, the real player. A panel is told by its width:
    /// Subtitles 384, details 436 and Speed 692 with what the corner look adds, Tools the width of the dock's canvas.
    @Test(arguments: [false, true])
    func eachDockPanelReplacesEachOfTheOthers(belowPicture: Bool) async throws {
        // PGSRec709.mkv: 60 s, silent. The walk outlasts the six-second caption fixture.
        let player = try await mountPlayer(width: 1_400, height: 583, fixture: "PGSRec709.mkv") {
            $0.position = belowPicture ? .belowPicture : .bottom
            $0.hideAfterSeconds = 0
            if belowPicture { $0.prefersTitleInDock = true }
        }
        defer { player.finish() }
        let host = player.host
        // A track to choose, so Subtitles opens its dock panel and not the full picker.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("switch-\(UUID().uuidString).srt")
        try "1\n00:00:00,000 --> 01:00:00,000\nHeld cue\n".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        player.engine.loadExternalSubtitles([Subtitle(id: "held", language: "en", fileName: "Held.srt",
                                                      url: url.absoluteString, format: .srt)])
        player.engine.selectSubtitleTrack(0)

        let detailsHint = "Opens title, episode and playback details."
        func control(_ name: String) -> NSObject? {
            host.ownSceneElements().first { element in
                element.accessibilityTraits.contains(.button) && !element.accessibilityTraits.contains(.notEnabled)
                    && (name == "Details" ? element.accessibilityHint == detailsHint : element.accessibilityLabel == name)
            }
        }
        func isOpen(_ name: String) -> Bool {
            guard let width = host.dockPanelFrame?.width else { return false }
            switch name {
            case "Subtitles": return abs(width - 384) <= 2
            case "Details": return abs(width - 436 - PlayerPanelCorners.growth()) <= 2
            case "Playback speed": return abs(width - 692 - PlayerPanelCorners.growth()) <= 2
            default: return width > 900
            }
        }
        let names = ["Subtitles", "Player Tools", "Playback speed", "Details"]
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) { names.allSatisfy { control($0) != nil } },
                     "the dock does not offer all four: \(names.filter { control($0) == nil }) missing")
        // A walk that takes every ordered pair once (S T P D S P T D T S D P S).
        let walk = [0, 1, 2, 3, 0, 2, 1, 3, 1, 0, 3, 2, 0].map { names[$0] }
        var before = "nothing"
        for name in walk {
            let button = try #require(control(name), "\(name) is not in the dock with \(before) open")
            try #require(button.accessibilityActivate(), "\(name) could not be pressed with \(before) open")
            let opened = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { isOpen(name) }
            let markers = SwiftUIViewDiagnosticHost.elements(host.rootView)
                .filter { $0.accessibilityLabel == PlayerDockPanelPlacement.accessibilityLabel }
            print("QA_DOCK_SWITCH \(belowPicture ? "below" : "over") \(before) -> \(name) panel=\(String(describing: host.dockPanelFrame)) markers=\(markers.count)")
            #expect(opened, "pressing \(name) with \(before) open left \(String(describing: host.dockPanelFrame))")
            #expect(markers.count == 1, "\(markers.count) panels open after \(before) -> \(name)")
            #expect(host.rootView.window?.rootViewController?.presentedViewController == nil,
                    "a popover or sheet is up with \(name)")
            before = name
            try await Task.sleep(for: .milliseconds(300))
        }
    }

    /// The lead's ruling of 05:22: no press on a dock control is silently ignored. A dock
    /// shortcut that opens a page of the Tools panel (Chapters, Versions, Jump to Time) replaces
    /// whichever of the four panels is open, and each of the four replaces its page; Tools,
    /// pressed over one of its own pages, shows Tools. Before, these shortcuts did nothing while
    /// a panel was up. One shortcut per case, pinned alone so the dock is sure to offer it; the
    /// real player. A page is told by what only it shows. Only the dock over the picture: the
    /// detached dock is an ornament this host does not show (it finds the window's copies of its
    /// four menus and no other button, run 90), so its shortcuts are pressed in the simulator.
    @Test(arguments: ["Chapters", "Versions", "Jump to Time"])
    func aDockShortcutsPageAndTheFourPanelsReplaceOneAnother(shortcut: String) async throws {
        let belowPicture = false
        // Chapters needs the file with chapters (16 s); the others play the 60 s file.
        let fixture = shortcut == "Chapters" ? "NativeMediaAuthoredChapters.mkv" : "PGSRec709.mkv"
        let alternates = shortcut == "Versions" ? ["NativeMediaAuthoredChapters.mkv"] : []
        let recorder = PlayerDockRowRecorder()
        let player = try await mountPlayer(width: 1_400, height: 583, fixture: fixture, alternates: alternates, dockRows: recorder) {
            $0.position = .bottom
            $0.hideAfterSeconds = 0
            $0.dockShortcut = shortcut == "Chapters" ? .chapters : shortcut == "Versions" ? .versions : .jump
        }
        defer { player.finish() }
        let host = player.host
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("page-\(UUID().uuidString).srt")
        try "1\n00:00:00,000 --> 01:00:00,000\nHeld cue\n".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        player.engine.loadExternalSubtitles([Subtitle(id: "held", language: "en", fileName: "Held.srt",
                                                      url: url.absoluteString, format: .srt)])
        player.engine.selectSubtitleTrack(0)
        let other = alternates.isEmpty ? "" : PlayerSourceChoicePolicy.displayName(for: try #require(player.request.availableStreams.last))

        let detailsHint = "Opens title, episode and playback details."
        /// The dock's own control: never a row inside the open panel (Tools lists rows of the same names).
        func control(_ name: String) -> NSObject? {
            let panel = host.dockPanelFrame
            return host.ownSceneElements().first { element in
                let frame = element.accessibilityFrame
                guard element.accessibilityTraits.contains(.button), !element.accessibilityTraits.contains(.notEnabled),
                      panel?.contains(CGPoint(x: frame.midX, y: frame.midY)) != true else { return false }
                return name == "Details" ? element.accessibilityHint == detailsHint : element.accessibilityLabel == name
            }
        }
        func shows(_ text: String) -> Bool { host.menuText().contains { $0.contains(text) } }
        func isOpen(_ name: String) -> Bool {
            guard let width = host.dockPanelFrame?.width else { return false }
            switch name {
            case "Subtitles": return abs(width - 384) <= 2
            case "Details": return abs(width - 436 - PlayerPanelCorners.growth()) <= 2
            case "Playback speed": return abs(width - 692 - PlayerPanelCorners.growth()) <= 2
            case "Player Tools": return width > 900 && shows("Customize Controls")
            case "Chapters": return width > 900 && shows("Closing Credits") && !shows("Customize Controls")
            case "Versions": return width > 900 && shows(other) && !shows("Customize Controls")
            default: return width > 900 && shows("Delete last digit")
            }
        }
        let panels = ["Subtitles", "Player Tools", "Playback speed", "Details"]
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) { (panels + [shortcut]).allSatisfy { control($0) != nil } },
                     "the dock does not offer \((panels + [shortcut]).filter { control($0) == nil }): \(host.ownSceneElements().filter { $0.accessibilityTraits.contains(.button) }.compactMap(\.accessibilityLabel))")
        // Each panel, then the shortcut over it; the next panel is then pressed over the page.
        let walk = panels.flatMap { [$0, shortcut] } + ["Subtitles"]
        var before = "nothing"
        for name in walk {
            let button = try #require(control(name), "\(name) is not in the dock with \(before) open")
            try #require(button.accessibilityActivate(), "\(name) could not be pressed with \(before) open")
            let opened = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { isOpen(name) }
            let markers = SwiftUIViewDiagnosticHost.elements(host.rootView)
                .filter { $0.accessibilityLabel == PlayerDockPanelPlacement.accessibilityLabel }
            print("QA_DOCK_PAGE \(shortcut) over \(before) -> \(name) opened=\(opened) panel=\(String(describing: host.dockPanelFrame)) markers=\(markers.count)")
            #expect(opened, "pressing \(name) with \(before) open left \(String(describing: host.dockPanelFrame)): \(host.menuText().prefix(12)) \(recorder.fullLists)")
            #expect(markers.count == 1, "\(markers.count) panels open after \(before) -> \(name)")
            before = name
            try await Task.sleep(for: .milliseconds(250))
        }
    }

    /// Jump to Time in the default window (533 pt high, the smallest a film opens in), from the
    /// dock's shortcut and from its row in Tools, at both text sizes and both dock positions.
    /// The panel has to settle (candidate 89 never did), show every key whole, and end just
    /// under the pad (candidate 88 left more than half of it empty at the largest text).
    @Test(arguments: [DynamicTypeSize.large, .accessibility5], [false, true])
    func jumpToTimeOpensFromTheDockAndFromToolsInAPanelAsTallAsItsPad(size: DynamicTypeSize, belowPicture: Bool) async throws {
        let player = try await mountPlayer(width: 1_280, height: 533, fixture: "PGSRec709.mkv", textSize: size) {
            $0.position = belowPicture ? .belowPicture : .bottom
            $0.hideAfterSeconds = 0
            if belowPicture { $0.prefersTitleInDock = true }
            $0.dockShortcut = .jump
        }
        defer { player.finish() }
        let host = player.host
        // The detached dock's shortcuts are in an ornament this host does not show; its Tools
        // menu has a copy in the window, so below the picture the page is opened from there.
        let pressesShortcut = !belowPicture
        let keyNames = (0...9).map(String.init) + ["Clear time", "Delete last digit", "Jump to 0:00"]
        func isButton(_ element: NSObject, _ label: String) -> Bool {
            element.accessibilityLabel == label && element.accessibilityTraits.contains(.button)
        }
        func dockControl(_ name: String) -> NSObject? {
            let panel = host.dockPanelFrame
            return host.ownSceneElements().first {
                isButton($0, name) && !$0.accessibilityTraits.contains(.notEnabled)
                    && panel?.contains(CGPoint(x: $0.accessibilityFrame.midX, y: $0.accessibilityFrame.midY)) != true
            }
        }
        func keys() -> [CGRect] {
            let elements = host.dockPanelElements()
            return keyNames.compactMap { name in elements.first { isButton($0, name) }?.accessibilityFrame }
        }
        func check(_ route: String) async throws {
            try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(6)) { keys().count == keyNames.count },
                         "\(route): \(keys().count) of \(keyNames.count) keys: \(host.menuText().prefix(12))")
            try await Task.sleep(for: .milliseconds(400))
            let first = try #require(host.dockPanelFrame)
            try await Task.sleep(for: .milliseconds(400))
            let panel = try #require(host.dockPanelFrame)
            let found = keys(), lowest = found.map(\.maxY).max() ?? 0
            print("QA_JUMP_PANEL \(size) \(belowPicture ? "below" : "over") \(route) panel=\(panel) under the pad=\(panel.maxY - lowest)")
            #expect(first == panel, "\(route): the panel is still moving: \(first), then \(panel)")
            for key in found {
                #expect(panel.insetBy(dx: -1, dy: -1).contains(key), "\(route): a key at \(key) is cut by the panel \(panel)")
            }
            #expect(panel.maxY - lowest >= 4 && panel.maxY - lowest <= 24, "\(route): \(panel.maxY - lowest) pt under the pad in \(panel)")
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            dockControl("Player Tools") != nil && (!pressesShortcut || dockControl("Jump to Time") != nil)
        }, "the dock does not offer Tools and Jump to Time: \(host.ownSceneElements().compactMap(\.accessibilityLabel))")

        if pressesShortcut {
            try #require(dockControl("Jump to Time")?.accessibilityActivate() == true)
            try await check("shortcut")
        }

        // Tools pressed over its own page shows Tools; its row opens the page again.
        try #require(dockControl("Player Tools")?.accessibilityActivate() == true)
        func row() -> NSObject? { host.dockPanelElements().first { isButton($0, "Jump to Time") } }
        // Over the picture at the largest size the row is below the panel's fold, where Tools
        // has not built it yet (run 91): scroll down to it, a little at a time.
        let reached = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(8)) {
            guard keys().isEmpty else { return false }
            if row() != nil { return true }
            guard let panel = host.dockPanelFrame,
                  let list = scrollViews(within: panel, in: host.rootView).max(by: { $0.contentSize.height < $1.contentSize.height })
            else { return false }
            let end = max(0, list.contentSize.height - list.bounds.height)
            list.setContentOffset(CGPoint(x: list.contentOffset.x, y: min(end, list.contentOffset.y + 60)), animated: false)
            return false
        }
        try #require(reached, "Tools has no Jump to Time row: \(host.menuText().prefix(20))")
        try #require(row()?.accessibilityActivate() == true)
        try await check("Tools")
    }

    /// The window shape shortcut acts at once. With a dock panel open it still acts, and the
    /// panel closes: a panel is placed by the window's shape. Before, the press did nothing
    /// while a panel was up.
    @Test func theWindowShapeShortcutActsAndClosesAnOpenPanel() async throws {
        let player = try await mountPlayer(width: 1_400, height: 583, fixture: "PGSRec709.mkv", offersWindowShape: true) {
            $0.hideAfterSeconds = 0
            $0.dockShortcut = .window
        }
        defer { player.finish() }
        let host = player.host
        let shapes = ["Fit window to video", "Free Resize"]
        func shape() -> NSObject? {
            let panel = host.dockPanelFrame
            return host.ownSceneElements().first { element in
                let frame = element.accessibilityFrame
                return element.accessibilityTraits.contains(.button) && shapes.contains(element.accessibilityLabel ?? "")
                    && panel?.contains(CGPoint(x: frame.midX, y: frame.midY)) != true
            }
        }
        func tools() -> NSObject? {
            host.ownSceneElements().first { $0.accessibilityLabel == "Player Tools" && $0.accessibilityTraits.contains(.button) }
        }
        func reading() -> String { shape().map { "\($0.accessibilityLabel ?? "")|\($0.accessibilityValue ?? "")" } ?? "none" }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) { shape() != nil && tools() != nil },
                     "the dock does not offer the window shape shortcut: \(host.ownSceneElements().filter { $0.accessibilityTraits.contains(.button) }.compactMap(\.accessibilityLabel))")
        // With nothing open, so the case below is about the panel and not about this host.
        let first = reading()
        try #require(shape()?.accessibilityActivate() == true)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(3)) { reading() != first },
                     "the window shape does not change in this host even with no panel open: \(first)")
        let second = reading()
        try #require(tools()?.accessibilityActivate() == true)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { host.dockPanelFrame != nil }, "Tools did not open")
        try #require(shape()?.accessibilityActivate() == true, "the shape shortcut could not be pressed with Tools open")
        let acted = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(3)) { reading() != second }
        let closed = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(3)) { host.dockPanelFrame == nil }
        print("QA_DOCK_SHAPE \(first) -> \(second) -> \(reading()) acted=\(acted) closed=\(closed)")
        #expect(acted, "the shape shortcut did nothing with Tools open: still \(reading())")
        #expect(closed, "Tools stayed open after the window's shape changed: \(String(describing: host.dockPanelFrame))")
    }

    /// Zoom from the dock also acts at once: with a panel open it closes the panel and opens the
    /// picture editor. Where this host's dock does not offer Zoom the case says so and checks
    /// nothing (the source check in PlayerDockFaceTests still holds the guard).
    @Test func theZoomShortcutOpensTheEditorAndClosesAnOpenPanel() async throws {
        let player = try await mountPlayer(width: 1_400, height: 583, fixture: "PGSRec709.mkv") {
            $0.hideAfterSeconds = 0
            $0.dockShortcut = .zoom
        }
        defer { player.finish() }
        let host = player.host
        func outsidePanel(_ label: String) -> NSObject? {
            let panel = host.dockPanelFrame
            return host.ownSceneElements().first { element in
                let frame = element.accessibilityFrame
                return element.accessibilityTraits.contains(.button) && !element.accessibilityTraits.contains(.notEnabled)
                    && element.accessibilityLabel == label && panel?.contains(CGPoint(x: frame.midX, y: frame.midY)) != true
            }
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) { outsidePanel("Player Tools") != nil },
                     "the dock never came up: \(host.accessibleText())")
        guard await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(6), { outsidePanel("Adjust Picture") != nil }) else {
            print("QA_DOCK_ZOOM not offered by this host's dock: \(host.ownSceneElements().filter { $0.accessibilityTraits.contains(.button) }.compactMap(\.accessibilityLabel))")
            return
        }
        try #require(outsidePanel("Player Tools")?.accessibilityActivate() == true)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { host.dockPanelFrame != nil }, "Tools did not open")
        try #require(outsidePanel("Adjust Picture")?.accessibilityActivate() == true, "Zoom could not be pressed with Tools open")
        let closed = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(3)) { host.dockPanelFrame == nil }
        let editing = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(3)) {
            host.ownSceneElements().contains { ($0.accessibilityLabel ?? "").localizedCaseInsensitiveContains("adjusting picture") }
        }
        print("QA_DOCK_ZOOM closed=\(closed) editing=\(editing)")
        #expect(closed, "Tools stayed open when Zoom was pressed: \(String(describing: host.dockPanelFrame))")
        #expect(editing, "the picture editor did not open: \(host.accessibleText())")
    }

    /// The Episodes shortcut opens its guide as a sheet, like Audio and Viewing, and the dock
    /// panel that is open closes. It was shown disabled whenever a dock panel was up. An episode
    /// of a series, the shortcut pinned alone; the real player.
    @Test func theEpisodesShortcutOpensItsGuideAndClosesAnOpenPanel() async throws {
        let player = try await mountPlayer(width: 1_400, height: 583, fixture: "PGSRec709.mkv", episodeId: "harbor-s01e02") {
            $0.hideAfterSeconds = 0
            $0.dockShortcut = .episodes
        }
        defer { player.finish() }
        let host = player.host
        func all(_ label: String) -> [NSObject] {
            let panel = host.dockPanelFrame
            return host.ownSceneElements().filter { element in
                let frame = element.accessibilityFrame
                return element.accessibilityTraits.contains(.button) && element.accessibilityLabel == label
                    && panel?.contains(CGPoint(x: frame.midX, y: frame.midY)) != true
            }
        }
        func enabled(_ label: String) -> NSObject? { all(label).first { !$0.accessibilityTraits.contains(.notEnabled) } }
        func sheetUp() -> Bool { host.isPresentationOnScreen }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            enabled("Player Tools") != nil && enabled("Browse episodes") != nil
        }, "the dock does not offer Episodes: \(host.ownSceneElements().filter { $0.accessibilityTraits.contains(.button) }.compactMap(\.accessibilityLabel))")
        try #require(enabled("Player Tools")?.accessibilityActivate() == true)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { host.dockPanelFrame != nil }, "Tools did not open")
        try await Task.sleep(for: .milliseconds(300))
        let episodes = try #require(enabled("Browse episodes"),
                                    "Episodes is shown disabled while Tools is open: \(all("Browse episodes").count) found")
        try #require(episodes.accessibilityActivate(), "Episodes could not be pressed with Tools open")
        let opened = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { sheetUp() }
        let closed = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(3)) { host.dockPanelFrame == nil }
        print("QA_DOCK_EPISODES sheet=\(opened) panelClosed=\(closed) presented=\(host.presentedText().prefix(8))")
        #expect(opened, "the guide did not open from the Episodes shortcut with Tools open")
        #expect(closed, "Tools stayed open under the guide: \(String(describing: host.dockPanelFrame))")
    }

    /// Under a real sheet (Customize Controls) the dock's panel controls stay inert, as before:
    /// a press there opens no panel and leaves the sheet up.
    @Test func aDockPanelPressUnderASheetOpensNothing() async throws {
        let player = try await mountPlayer(width: 1_400, height: 583, fixture: "PGSRec709.mkv") {
            $0.position = .belowPicture
            $0.hideAfterSeconds = 0
            $0.prefersTitleInDock = true
        }
        defer { player.finish() }
        let host = player.host
        let detailsHint = "Opens title, episode and playback details."
        func dockButton(_ label: String) -> NSObject? {
            host.ownSceneElements().first { $0.accessibilityLabel == label && $0.accessibilityTraits.contains(.button) }
        }
        func details() -> NSObject? {
            host.ownSceneElements().first { $0.accessibilityHint == detailsHint && $0.accessibilityTraits.contains(.button) }
        }
        func sheetUp() -> Bool { host.isPresentationOnScreen }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) { dockButton("Player Tools") != nil && details() != nil },
                     "the dock never came up: \(host.accessibleText())")
        // Before the sheet: the controls to press, as the dock offers them.
        let subtitles = try #require(dockButton("Subtitles")), title = try #require(details())
        try #require(dockButton("Player Tools")?.accessibilityActivate() == true)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { host.dockPanelFrame != nil }, "Tools did not open")
        // The panel has its frame a moment before its rows are laid out (run 91).
        func customizeRow() -> NSObject? {
            host.dockPanelElements().first {
                $0.accessibilityLabel == "Customize Controls" && $0.accessibilityTraits.contains(.button)
            }
        }
        _ = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { customizeRow() != nil }
        let customize = try #require(customizeRow(), "no Customize Controls row: \(host.menuText())")
        try #require(customize.accessibilityActivate(), "Customize Controls could not be pressed")
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { sheetUp() && host.dockPanelFrame == nil },
                     "the Customize Controls sheet did not come up: \(host.presentedText())")
        for (name, button) in [("Details", title), ("Subtitles", subtitles)] {
            _ = button.accessibilityActivate()
            try await Task.sleep(for: .milliseconds(900))
            #expect(host.dockPanelFrame == nil, "\(name) opened a panel under the sheet: \(String(describing: host.dockPanelFrame))")
            #expect(sheetUp(), "the sheet went away when \(name) was pressed")
        }
    }

    /// Run 86's printout: Subtitles and Playback speed spoke the hint "Subtitles, Subtitles,
    /// Subtitles" (the label's help text, once for each part of the label) and the details
    /// button spoke its panel's title. Every control the player shows speaks at most one hint:
    /// no phrase twice, not just its own name; and the dock's own controls each speak one
    /// sentence that says what they do. Both dock positions, the real player.
    @Test(arguments: [false, true])
    func everyDockControlSpeaksOneHintOnce(belowPicture: Bool) async throws {
        let player = try await mountPlayer(width: 1_400, height: 583, fixture: "NativeLocalEmbeddedCaption.mp4") {
            $0.position = belowPicture ? .belowPicture : .bottom
            $0.hideAfterSeconds = 0
            if belowPicture { $0.prefersTitleInDock = true }
        }
        defer { player.finish() }
        let host = player.host
        func buttons() -> [NSObject] {
            host.ownSceneElements().filter { $0.accessibilityTraits.contains(.button) && $0.accessibilityFrame.minX > -5_000 }
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            buttons().contains { $0.accessibilityLabel == "Player Tools" }
        }, "the dock never came up: \(buttons().compactMap(\.accessibilityLabel))")
        let controls = buttons()
        print("QA_DOCK_HINTS \(belowPicture ? "below" : "over") \(controls.map { "\($0.accessibilityLabel ?? "")|\($0.accessibilityHint ?? "")" })")
        for control in controls {
            let label = control.accessibilityLabel ?? "", hint = control.accessibilityHint ?? ""
            guard !hint.isEmpty else { continue }
            let phrases = hint.components(separatedBy: ", ").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            #expect(Set(phrases).count == phrases.count, "\(label) says a phrase twice: \"\(hint)\"")
            #expect(hint.lowercased() != label.lowercased(), "\(label)'s hint is only its name")
        }
        // The dock's own controls, where this window shows them.
        let named = ["Subtitles", "Playback speed", "Player Tools", "Mute", "Unmute", "Browse episodes", "Audio tracks",
                     "Viewing & Environments", "Fit window to video", "Free Resize"]
        for control in controls where named.contains(control.accessibilityLabel ?? "") {
            let label = control.accessibilityLabel ?? "", hint = control.accessibilityHint ?? ""
            #expect(hint.hasSuffix(".") && !hint.dropLast().contains(". ") && hint.count >= 20,
                    "\(label)'s hint is not one sentence: \"\(hint)\"")
        }
        for name in ["Subtitles", "Player Tools"] {
            #expect(controls.contains { $0.accessibilityLabel == name }, "no \(name) in the dock: \(controls.compactMap(\.accessibilityLabel))")
        }
        if belowPicture {
            #expect(controls.contains { $0.accessibilityHint == "Opens title, episode and playback details." },
                    "the title's details button does not say what it does")
        }
    }

    // MARK: Dock idle

    /// Headset feedback item 19: the dock stays up while its skip buttons are being used.
    /// With a 3 s hide delay, Forward pressed at 0, 2 and 3.5 s keeps the dock up past 5 s (a
    /// dock that ignored the presses would be gone by 3 s and the last press would find no
    /// button); once the presses stop it hides on its own. PlayerControlsIdleClockTests covers
    /// the timing rule, this covers the buttons' wiring to it. PGSRec709.mkv: 60 s, no audio.
    @Test func usingTheSkipButtonsKeepsTheDockUpUntilTheyStop() async throws {
        let player = try await mountPlayer(fixture: "PGSRec709.mkv") { $0.hideAfterSeconds = 0 }
        defer { player.finish() }
        let forward = PlayerDockText.skip(backward: false, seconds: PlayerControlPreferences.standard.skipForwardSeconds, .english)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { liveButtons(player.host, forward).count == 1 },
                     "the dock never came up: \(player.host.accessibleText())")
        var controls = PlayerControlPreferences.standard
        controls.hideAfterSeconds = 3
        player.defaults.set(controls.encoded, forKey: PlayerControlPreferences.storageKey)
        let start = ContinuousClock.now
        for at in [0.0, 2.0, 3.5] {
            let wait = Duration.seconds(at) - (ContinuousClock.now - start)
            if wait > .zero { try await Task.sleep(for: wait) }
            let button = liveButtons(player.host, forward).first
            try #require(button?.accessibilityActivate() == true,
                         "the dock hid while its skip button was in use (press at \(at) s): \(player.host.accessibleText())")
        }
        try await Task.sleep(for: .seconds(1.5))
        #expect(liveButtons(player.host, forward).count == 1, "the dock hid 1.5 s after the last press")
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(8)) { liveButtons(player.host, forward).isEmpty },
                "the dock stayed up after the presses stopped")
        #expect(player.engine.isPlaybackRequested)
    }

    // MARK: Dropped connection

    /// Headset feedback item 15: an MKV dropped its connection after about an hour and every
    /// retry restarted at 0:00. Here a remote film plays from a loopback range server like a
    /// debrid CDN link: NativeRemoteDropVideoOnly.mkv, 150 s of H.264 at 1 Mbit/s with no audio
    /// (18.9 MB), so the player's 4 MiB range reads keep coming during playback (candidate 62's
    /// 3 MB fixture was read whole before the drop began). After 8 s the
    /// server starts closing every connection; once the player has had requests dropped and
    /// shown no failure, the server comes back. The film must play on from where it was (no
    /// more than the 2 s rewind earlier, never from the start) and keep advancing, without a
    /// failure page.
    @Test func aDroppedConnectionMidFilmPlaysOnFromWhereItWasNotFromTheStart() async throws {
        let body = try Data(contentsOf: try NativeEngineFixtures.url("NativeRemoteDropVideoOnly.mkv"))
        let server = try NativeMediaMultiFixtureServer(resources: ["/dld/movie": body])
        let origin = try server.start()
        defer { server.stop() }
        let stream = Fixtures.stream(url: origin.appendingPathComponent("dld/movie").absoluteString,
                                     fileName: "Remote.Movie.2013.1080p.mkv").markingTrustedConfiguredServerURL()
        let player = try await mountPlayer(remote: stream)
        defer { player.finish() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(30)) { player.engine.currentTime > 8 },
                     "the film never got 8 s in: \(player.engine.currentTime)")

        server.setDropping(true)
        let droppedAt = player.engine.currentTime
        let requestsBefore = server.timedRanges.count
        let dropped = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(75)) { server.droppedRequests >= 2 }
        try await Task.sleep(for: .seconds(1))
        server.setDropping(false)
        let restoredAt = max(player.engine.currentTime, droppedAt)
        let ranges = server.timedRanges.map(\.range)
        let dropReport = "\(server.droppedRequests) requests dropped in 75 s; \(requestsBefore) before the drop, "
            + "\(ranges.count) in all: \(ranges.suffix(12)); film at \(player.engine.currentTime) of \(player.engine.duration) s, "
            + "playing \(player.engine.isPlaying)"
        try #require(dropped, "\(dropReport)")

        var lowest = Double.infinity
        let resumed = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(45)) {
            let now = player.engine.currentTime
            if now > 0 { lowest = min(lowest, now) }
            return player.engine.isPlaying && now > restoredAt + 4
        }
        let text = player.host.accessibleText()
        let resumeReport = "the film did not play on after the server came back: at \(player.engine.currentTime) s "
            + "(dropped at \(droppedAt), restored at \(restoredAt)); requests after: \(server.timedRanges.map(\.range).suffix(8)); \(text)"
        #expect(resumed, "\(resumeReport)")
        #expect(lowest >= droppedAt - PlayerMidPlaybackRecovery.rewind - 1,
                "playback went back to \(lowest) s after dropping at \(droppedAt) s")
        #expect(!text.contains { $0.contains("This copy") || $0.contains("Try Again") }, "a failure was shown: \(text)")
    }

    // MARK: 3D

    /// Owner item 1 ("Watch in 3D must lead to real 3D playback"), the step after the toggle:
    /// a 3D download opens in VPStudio Player, not AVPlayer, even with Apple's player as the
    /// saved default, and the player reports it as 3D. NativeMediaStereoSBS.mkv (1 s, H.264
    /// side by side with the container's 3D flag, no audio), copied under release names the
    /// 3D search finds: one naming its layout, one naming only "3D" (the title's own claim).
    @Test(arguments: ["Harbor.2010.3D.SBS.1080p.x264.mkv", "Harbor.2010.3D.1080p.x264.mkv"])
    func aThreeDDownloadPlaysInVPStudioPlayerAsThreeDEvenWithAppleAsTheDefault(_ name: String) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("three-d-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let copy = folder.appendingPathComponent(name)
        try FileManager.default.copyItem(at: try NativeEngineFixtures.url("NativeMediaStereoSBS.mkv"), to: copy)
        let player = try await mountPlayer(fileURL: copy, mode: .apple, waitsForPlayback: false)
        defer { player.finish() }
        // The clip is 1 s long and may end between two looks, so every sample is kept: what
        // played, for how long, on which engine, and whether it was shown as 3D.
        var samples: [String] = []
        var played = false, inAVPlayer = false, shownAs3D = false
        let start = ContinuousClock.now
        while ContinuousClock.now - start < .seconds(10) {
            let e = player.engine
            if e.currentTime > 0 || e.hasPlaybackEnded && e.duration > 0 { played = true }
            if player.state.activeAVPlayer != nil { inAVPlayer = true }
            if e.is3DContent { shownAs3D = true }
            if samples.count < 40 || samples.last?.hasPrefix("t=\(e.currentTime)") == false {
                samples.append("t=\(e.currentTime) d=\(e.duration) playing=\(e.isPlaying) ended=\(e.hasPlaybackEnded) "
                    + "av=\(player.state.activeAVPlayer != nil) stereo=\(e.stereoMode) error=\(e.error.map { "\($0)" } ?? "none")")
            }
            if played && shownAs3D && e.hasPlaybackEnded { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let trace = samples.suffix(40).joined(separator: " | ")
        print("THREE_D_DOWNLOAD \(name) \(trace)")
        #expect(played, "\(name) never played: \(trace); \(player.host.accessibleText())")
        #expect(!inAVPlayer, "\(name) opened in AVPlayer: \(trace)")
        #expect(shownAs3D, "\(name) is not shown as 3D: \(trace)")
    }

    // MARK: Rooms

    /// What the room's opener and closer were asked, standing in for the system's immersive
    /// space (batch 41's ImmersiveSpaceActions). An opened space reports itself the way the
    /// room's own view does when it appears, so the player sees VPStudio Cinema open.
    @MainActor final class RoomSpace {
        var opens: [String] = []
        var dismissals = 0
    }

    private func roomActions(_ calls: RoomSpace, state: @escaping @MainActor () -> AppState?,
                             result: OpenImmersiveSpaceAction.Result) -> ImmersiveSpaceActions {
        ImmersiveSpaceActions(open: { id in
            calls.opens.append(id)
            if case .opened = result { state()?.immersiveSpaceDidAppear(.cinemaEnvironment) }
            return result
        }, dismiss: {
            calls.dismissals += 1
            state()?.immersiveSpaceDidDisappear()
        })
    }

    /// Owner item 6 and feedback 3/18: the player window steps aside while a room's screen shows
    /// the film and comes back on leaving it; a refused or cancelled open leaves the window as it
    /// was. Mounted player on the silent 60 s PGSRec709.mkv; VPStudio Cinema is chosen from the
    /// Viewing menu (dock shortcut), and the system's immersive space is the RoomSpace stand-in.
    /// Leaving uses the notification the room deck's Exit button posts.
    @Test(arguments: ["opened", "refused", "cancelled"])
    func theWindowStepsAsideForCinemaAndReturnsAndARefusedOpenChangesNothing(_ outcome: String) async throws {
        let result: OpenImmersiveSpaceAction.Result = outcome == "opened" ? .opened : outcome == "refused" ? .error : .userCancelled
        let calls = RoomSpace()
        final class Holder { weak var state: AppState? }
        let holder = Holder()
        let player = try await mountPlayer(fixture: "PGSRec709.mkv",
            beforeMount: { holder.state = $0 },
            immersive: roomActions(calls, state: { holder.state }, result: result)) {
            $0.hideAfterSeconds = 0
            $0.dockShortcut = .viewing
        }
        defer { player.finish() }
        func report() -> String {
            "opens \(calls.opens), dismissals \(calls.dismissals), space open \(player.state.isImmersiveSpaceOpen), "
                + "environment \(String(describing: player.state.activeEnvironment)), hides window \(player.state.hidesPlayerWindowForRoom), "
                + "playing \(player.engine.isPlaying); window: \(player.host.accessibleText()); sheet: \(player.host.menuText())"
        }
        let labels = [PlayerControlPreferences.DockShortcut.viewing.title, "Viewing"]
        func viewing() -> NSObject? { labels.lazy.compactMap { liveButtons(player.host, $0).first }.first }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { viewing() != nil && !liveButtons(player.host, "Player Tools").isEmpty },
                     "no Viewing shortcut: \(report())")
        try #require(viewing()?.accessibilityActivate() == true)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(6)) {
            player.host.menuText().contains { $0.contains("VPStudio Cinema") }
        }, "Viewing did not offer VPStudio Cinema: \(report())")
        let pressed = activatePresented(containing: "VPStudio Cinema", in: player.host)
            || pressPresented("VPStudio Cinema", in: player.host) == nil
        try #require(pressed, "the VPStudio Cinema card could not be pressed: \(report())")
        let asked = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(8)) {
            calls.opens == [EnvironmentType.cinemaEnvironment.immersiveSpaceId]
        }
        let askedReport = report()
        try #require(asked, "the player did not ask once for VPStudio Cinema's space: \(askedReport)")

        switch outcome {
        case "opened":
            let hidden = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) {
                player.state.hidesPlayerWindowForRoom && liveButtons(player.host, "Player Tools").isEmpty
            }
            let hiddenReport = report()
            #expect(hidden, "the window did not step aside while Cinema shows the film: \(hiddenReport)")
            #expect(player.engine.isPlaybackRequested, "opening Cinema stopped the film")
            NotificationCenter.default.post(name: .immersiveControlDismiss, object: nil)
            let back = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(6)) {
                calls.dismissals == 1 && !player.state.hidesPlayerWindowForRoom && !liveButtons(player.host, "Player Tools").isEmpty
            }
            let backReport = report()
            #expect(back, "leaving Cinema did not bring the window back: \(backReport)")
        default:
            let settled = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(8)) {
                !player.state.isImmersiveTransitionInFlight && !liveButtons(player.host, "Player Tools").isEmpty
            }
            // A window that hides, or a dismissal, can still come a moment later.
            try await Task.sleep(for: .milliseconds(500))
            let afterReport = report()
            #expect(settled, "the \(outcome) open never settled: \(afterReport)")
            #expect(!player.state.isImmersiveSpaceOpen && !player.state.hidesPlayerWindowForRoom,
                    "a \(outcome) open changed the window: \(afterReport)")
            #expect(!liveButtons(player.host, "Player Tools").isEmpty, "the dock went away after a \(outcome) open: \(afterReport)")
            #expect(calls.dismissals == 0 && player.engine.isPlaybackRequested, "\(afterReport)")
            if outcome == "refused" {
                let message = PlayerImmersiveTransitionPolicy.openFailedMessage(assetName: "Cinema")
                #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
                    player.host.accessibleText().contains { $0.contains(message) }
                }, "no failure message for a refused open: \(afterReport)")
            }
        }
    }

    /// U42 (walks of 95 and 96): a room asked for while the living room is still dark keeps that light over its film.
    /// A room chosen in the Viewing page, and one that opens by itself with a film, is asked for a quarter second after
    /// the window has let the light back, no sooner. Counted from the start of the change, which is never later than the
    /// window's own words. Dim is on, as it is for a viewer who has chosen a room: with it off there is nothing to wait for.
    @Test(.timeLimit(.minutes(1)), arguments: ["chosen", "automatic"])
    func aRoomIsAskedForOnlyWhenTheLightIsBack(_ opening: String) async throws {
        @MainActor final class Moments { var began: ContinuousClock.Instant?, asked: [ContinuousClock.Instant] = [], waits: [PlayerViewPolicy.LightWait] = [] }
        let moments = Moments(), isChosen = opening == "chosen"
        let player = try await mountPlayer(fixture: "PGSRec709.mkv", beforeMount: { state in
            try await state.database.setSetting(key: SettingsKeys.playerDimPassthrough, value: "1")
            if !isChosen { _ = try await state.database.saveEnvironmentPlaybackStart(.cinema) }
            withObservationTracking { _ = state.isImmersiveTransitionInFlight } onChange: {
                MainActor.assumeIsolated { moments.began = .now }
            }
        }, immersive: ImmersiveSpaceActions(open: { _ in moments.asked.append(.now); return .userCancelled }, dismiss: {}),
           testHooks: .init(roomLightWait: { wait in MainActor.assumeIsolated { moments.waits.append(wait) } })) {
            $0.hideAfterSeconds = 0
            $0.dockShortcut = .viewing
        }
        defer { player.finish() }
        func report() -> String {
            "\(opening): asked \(moments.asked.map { at in moments.began.map { "\(at - $0)" } ?? "before any change" }) after the change began, "
                + "waits \(moments.waits.map(\.rawValue)), Dim stored \(player.state.playerDimPreference.storedValue ?? "nothing"), playing \(player.engine.isPlaying)"
        }
        defer { print("light test,", report()) }
        if isChosen {
            // Dark first: otherwise nothing is due and the test proves nothing.
            try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(6)) {
                player.state.playerDimPreference.storedValue == "1"
                    && PlayerViewPolicy.surroundingsRequest(isDimmed: true, in: player.state) == .dark
            }, "\(report())")
            let labels = [PlayerControlPreferences.DockShortcut.viewing.title, "Viewing"]
            func viewing() -> NSObject? { labels.lazy.compactMap { liveButtons(player.host, $0).first }.first }
            try #require(await SwiftUIViewDiagnosticHost.waitUntil { viewing() != nil }, "\(player.host.accessibleText())")
            try #require(viewing()?.accessibilityActivate() == true)
            try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(6)) {
                player.host.menuText().contains { $0.contains("VPStudio Cinema") }
            }, "\(player.host.menuText())")
            try #require(moments.began == nil && moments.asked.isEmpty, "a room was on its way before the press: \(report())")
            let pressed = activatePresented(containing: "VPStudio Cinema", in: player.host)
                || pressPresented("VPStudio Cinema", in: player.host) == nil
            try #require(pressed, "\(player.host.menuText())")
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) { !moments.asked.isEmpty }, "no room was asked for: \(report())")
        let began = try #require(moments.began)
        #expect(moments.asked.count == 1 && moments.asked[0] - began >= .milliseconds(250), "\(report())")
        #expect(moments.waits == [.floorMet], "\(report())")
        #expect(PlayerViewPolicy.lightFloor == .milliseconds(250))
    }

    /// The film ends while a chosen room is on its way (Grok on UI 80): it is marked as over in the last moment before
    /// the system is asked, after every earlier look. No room is asked for, and the viewer hears why. The test above is
    /// the control: the same press without the end asks for the room once. A room that opens by itself passes the same
    /// line; it is not mounted here, because it can come before the film counts as begun, and only a begun film can be over.
    @Test(.timeLimit(.minutes(1)))
    func aFilmThatEndsWhileAChosenRoomIsOnItsWayGetsNoRoom() async throws {
        @MainActor final class Moments { var waits: [PlayerViewPolicy.LightWait] = []; weak var engine: VPPlayerEngine? }
        let moments = Moments(), calls = RoomSpace()
        let player = try await mountPlayer(fixture: "PGSRec709.mkv", immersive: roomActions(calls, state: { nil }, result: .userCancelled),
           testHooks: .init(roomLightWait: { wait in
               MainActor.assumeIsolated {
                   moments.waits.append(wait)
                   moments.engine?.markPlaybackEnded(at: moments.engine?.currentTime ?? 0)
               }
           })) {
            $0.hideAfterSeconds = 0
            $0.dockShortcut = .viewing
        }
        defer { player.finish() }
        moments.engine = player.engine
        func report() -> String {
            "opens \(calls.opens), waits \(moments.waits.map(\.rawValue)), ended \(player.engine.hasPlaybackEnded), at \(player.engine.currentTime), "
                + "on its way \(player.state.isImmersiveTransitionInFlight); window: \(player.host.accessibleText()); sheet: \(player.host.menuText())"
        }
        let labels = [PlayerControlPreferences.DockShortcut.viewing.title, "Viewing"]
        func viewing() -> NSObject? { labels.lazy.compactMap { liveButtons(player.host, $0).first }.first }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { viewing() != nil && player.engine.currentTime > 1 }, "\(report())")
        try #require(viewing()?.accessibilityActivate() == true)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(6)) {
            player.host.menuText().contains { $0.contains("VPStudio Cinema") }
        }, "\(report())")
        try #require(moments.waits.isEmpty && !player.engine.hasPlaybackEnded, "a room was on its way before the press: \(report())")
        let pressed = activatePresented(containing: "VPStudio Cinema", in: player.host)
            || pressPresented("VPStudio Cinema", in: player.host) == nil
        try #require(pressed, "\(report())")
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) { !moments.waits.isEmpty }, "no room was on its way: \(report())")
        let said = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(2)) {
            player.host.accessibleText().contains { $0.contains(PlayerCinemaEnvironmentPolicy.roomRefusedAtEndMessage) }
        }
        #expect(said, "the viewer does not hear why no room came: \(report())")
        #expect(calls.opens.isEmpty && moments.waits.count == 1, "a room was asked for after the end: \(report())")
        #expect(!player.state.isImmersiveTransitionInFlight, "the next room would be refused: \(report())")
    }

    /// The headset comes off in VPStudio Cinema and goes on again (checker on UI 77). In the middle of the film the
    /// room is asked for again. Once the film is over it is not: it would close at once, and the finished card waits.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func theHeadsetBackOnBringsTheRoomBackOnlyWhileTheFilmGoesOn(hasEnded: Bool) async throws {
        let calls = RoomSpace(), headset = PlayerHeadset()
        final class Holder { weak var state: AppState? }
        let holder = Holder()
        let player = try await mountPlayer(fixture: hasEnded ? "NativeFileCaptionPicture.mp4" : "PGSRec709.mkv", beforeMount: { holder.state = $0 },
            immersive: roomActions(calls, state: { holder.state }, result: .userCancelled), headset: headset)
        defer { player.finish() }
        func report() -> String {
            "opens \(calls.opens), dismissals \(calls.dismissals), ended \(player.engine.hasPlaybackEnded), at \(player.engine.currentTime); \(player.host.accessibleText())"
        }
        if hasEnded {
            try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(15)) { player.engine.hasPlaybackEnded }, "\(report())")
        }
        player.state.immersiveSpaceDidAppear(.cinemaEnvironment)
        headset.phase = .background
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { calls.dismissals == 1 && !player.state.isImmersiveSpaceOpen }, "\(report())")
        try #require(player.state.shouldRestoreImmersiveAfterSuspension, "nothing to bring back: this test proves nothing")
        headset.phase = .active
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(8)) { !player.state.shouldRestoreImmersiveAfterSuspension }, "\(report())")
        if hasEnded {
            // Longer than the longest hold before a room is asked for.
            try await Task.sleep(for: .seconds(2))
            #expect(calls.opens.isEmpty, "a room was asked for after the end: \(report())")
        } else {
            #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(8)) { calls.opens == [EnvironmentType.cinemaEnvironment.immersiveSpaceId] }, "\(report())")
        }
    }

    // MARK: Teardown

    /// What a closed player still holds, read from batch 42's teardown snapshots (taken at the
    /// end of cleanupPlayback and closePlayer, and at the start and end of onDisappear). The
    /// player is closed with its own Close button, then unmounted. VPStudio Player on the silent
    /// PGSRec709.mkv, and AVPlayer on NativeLocalEmbeddedCaption.mp4 (no audio track).
    /// The snapshots prove that a step happened, not its order: order checks stay where they are.
    @Test(arguments: [PlayerPlaybackMode.ksPlayerDirect, .apple])
    func closingThePlayerReleasesItsTasksObserverPlayerAndSurfaces(_ mode: PlayerPlaybackMode) async throws {
        let recorder = PlayerTeardownRecorder()
        let fixture = mode == .apple ? "NativeLocalEmbeddedCaption.mp4" : "PGSRec709.mkv"
        let player = try await mountPlayer(fixture: fixture, mode: mode, teardown: recorder, closes: true)
        var unmounted = false
        defer { if !unmounted { player.finish() } }
        if mode == .apple {
            try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) { player.state.activeAVPlayer != nil },
                         "the movie did not open in AVPlayer")
            player.state.activeAVPlayer?.isMuted = true
        }
        func report() -> String {
            recorder.snapshots.map { "\($0.label): tasks \($0.tasksHeld), observer \($0.holdsTimeObserver), "
                + "AVPlayer \($0.holdsAVPlayer) rate \(String(describing: $0.avPlayerRate)), session \($0.holdsPlaybackSession), "
                + "subtitles \($0.holdsSubtitleService), shared AVPlayer released \($0.sharedAVPlayerReleased), "
                + "shared renderer released \($0.sharedVideoRendererReleased)" }.joined(separator: " | ")
                + "; dismantled \(recorder.dismantled)"
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { !liveButtons(player.host, "Close player").isEmpty },
                     "no Close player: \(player.host.accessibleText())")
        // A cleanup can also run while the film opens; only one after Close counts below.
        let cleanupsBeforeClose = recorder.snapshots.filter { $0.label == "cleanupPlayback" }.count
        try #require(liveButtons(player.host, "Close player").first?.accessibilityActivate() == true)
        let closed = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(6)) { recorder.last("closePlayer") != nil }
        let closedReport = report()
        try #require(closed, "Close player recorded no close: \(closedReport)")
        // On visionOS closePlayer defers cleanupPlayback to the next main-actor turn so it cannot
        // hold up the Back transition (fixes lane, batch 48, first63.md); wait for it before unmounting.
        let cleaned = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
            recorder.snapshots.filter { $0.label == "cleanupPlayback" }.count > cleanupsBeforeClose
        }
        let cleanedReport = report()
        #expect(cleaned, "Close never ran cleanupPlayback: \(cleanedReport)")
        let sharedReleasedAtCleanup = recorder.last("cleanupPlayback")?.sharedAVPlayerReleased
        player.finish()
        unmounted = true
        let gone = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(6)) { recorder.last("onDisappear.end") != nil }
        let finalReport = report()
        #expect(gone, "unmounting recorded no onDisappear: \(finalReport)")

        // PlayerResourceLifecycleTests' cleanupPlayback lines: the refresh and subtitle tasks,
        // the periodic observer, the AVPlayer and the subtitle service are all gone.
        let cleanup = try #require(recorder.last("cleanupPlayback"), "cleanupPlayback was never recorded: \(finalReport)")
        let cleanupTasks = ["avMediaOptionRefresh", "audioTrackRefresh", "subtitleCatalog", "subtitleDownload"]
        #expect(Set(cleanup.tasksHeld).isDisjoint(with: cleanupTasks), "cleanupPlayback left \(cleanup.tasksHeld): \(finalReport)")
        #expect(!cleanup.holdsTimeObserver && !cleanup.holdsAVPlayer, "cleanupPlayback kept its observer or player: \(finalReport)")
        // closePlayer's lines: its tasks, including the vision lifecycle ones, are gone.
        let close = try #require(recorder.last("closePlayer"))
        let closeTasks = ["audioTrackRefresh", "environmentAssets", "initialPlayerState", "preparePlayback",
                          "subtitleCatalog", "subtitleDownload", "memoryPressure", "scenePhase"]
        #expect(Set(close.tasksHeld).isDisjoint(with: closeTasks), "closePlayer left \(close.tasksHeld): \(finalReport)")
        if mode == .apple {
            // Apple's player is released by the deferred cleanup, one step after closePlayer returns.
            #expect(sharedReleasedAtCleanup == true, "the app still holds this player's AVPlayer after cleanup: \(finalReport)")
        } else {
            #expect(close.sharedAVPlayerReleased, "the app still holds this player's AVPlayer after close: \(finalReport)")
        }
        // onDisappear's lines: the vision geometry task is gone by the end.
        if let end = recorder.last("onDisappear.end") {
            #expect(!end.tasksHeld.contains("visionGeometry"), "onDisappear left \(end.tasksHeld): \(finalReport)")
        }
        if mode == .apple {
            // In Apple mode the window shows NativeApplePlayerSurface (AVPlayerViewController), not
            // AVPlayerSurfaceView; batch 48 added its dismantle site.
            #expect(recorder.dismantled.contains("NativeApplePlayerSurface"), "Apple's player surface was not dismantled: \(finalReport)")
        }
    }

    // MARK: Largest text

    /// Acceptance Turn X (candidate 63, largest text): the "Finished watching" card sat above the
    /// window, its heading cut off by the top of the view, at accessibility5 (at the standard size it
    /// is inside the window, centred). The silent 5 s NativeFileCaptionPicture.mp4 plays to its end
    /// in a 1280 × 720 window at both sizes; the card's heading and its actions must lie inside the
    /// window. EXPECTED RED at accessibility5 until the UI lane's batch 3 lands.
    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func theFinishedWatchingCardIsInsideTheWindowAtEveryTextSize(_ size: DynamicTypeSize) async throws {
        let player = try await mountPlayer(fixture: "NativeFileCaptionPicture.mp4", textSize: size)
        defer { player.finish() }
        func card() -> [NSObject] {
            SwiftUIViewDiagnosticHost.elements(player.host.rootView).filter {
                let label = $0.accessibilityLabel ?? ""
                return label.hasPrefix("Finished watching") || label == "Replay" || label == "Close player"
            }
        }
        let ended = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(15)) {
            card().contains { ($0.accessibilityLabel ?? "").hasPrefix("Finished watching") }
        }
        try #require(ended, "\(size): no finished card after the film: \(player.host.accessibleText())")
        let origin = player.host.rootView.accessibilityFrame.origin
        let window = player.host.rootView.bounds
        let outside = card().compactMap { element -> String? in
            let frame = element.accessibilityFrame.offsetBy(dx: -origin.x, dy: -origin.y)
            return window.insetBy(dx: -1, dy: -1).contains(frame) ? nil : "\(element.accessibilityLabel ?? "?") at \(frame)"
        }
        #expect(outside.isEmpty, "\(size): the finished card reaches outside the \(window.size) window: \(outside)")
    }

    // MARK: Viewing

    /// U57 (walk of 95): after the end a room could still be chosen; it opened and closed again within a second.
    /// The silent 5 s NativeFileCaptionPicture.mp4 plays to its end. A room pressed then opens nothing and says why.
    /// After Replay, and once the next episode plays (the saved 60 s PGSRec709.mkv), the same press asks for the room.
    @Test(.timeLimit(.minutes(1)), arguments: ["Replay", "Play Next"])
    func aRoomChosenAfterTheEndWaitsUntilTheFilmPlaysAgain(_ goesOn: String) async throws {
        let calls = RoomSpace()
        let hasNext = goesOn == "Play Next"
        let player = try await mountPlayer(fixture: "NativeFileCaptionPicture.mp4", beforeMount: { state in
            try await state.database.saveEnvironmentAsset(EnvironmentAsset(id: EnvironmentCatalogManager.bundledGameRoomID,
                name: "Game Room", sourceType: .bundled, assetPath: "bundle://GameRoom.usdz", previewImagePath: "bundle://GameRoomPreview.jpg"))
        }, immersive: roomActions(calls, state: { nil }, result: .userCancelled), episodeId: hasNext ? "harbor-s1e1" : nil,
           looksForNext: hasNext ? .init(season: 1, episode: 1) : nil, savedNext: hasNext ? "PGSRec709.mkv" : nil) {
            $0.hideAfterSeconds = 0
            $0.dockShortcut = .viewing
        }
        defer { player.finish() }
        func report() -> String {
            "\(goesOn): opens \(calls.opens), next \(player.state.activePlayerSession?.nextEpisode?.episodeId ?? "none"), "
                + "ended \(player.engine.hasPlaybackEnded), at \(player.engine.currentTime) of \(player.engine.duration); "
                + "window: \(player.host.accessibleText()); sheet: \(player.host.menuText())"
        }
        func openViewing() async throws {
            let labels = [PlayerControlPreferences.DockShortcut.viewing.title, "Viewing"]
            func viewing() -> NSObject? { labels.lazy.compactMap { liveButtons(player.host, $0).first }.first }
            try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { viewing() != nil }, "no Viewing: \(report())")
            try #require(viewing()?.accessibilityActivate() == true)
            try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(6)) {
                player.host.menuText().contains { $0.contains("Game Room") }
            }, "Viewing did not offer the room: \(report())")
        }
        defer { print("after the end,", report()) }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(15)) { player.engine.hasPlaybackEnded }, "\(report())")
        if !hasNext {
            try await openViewing()
            let waiting = player.host.menuText().filter { $0.contains(PlayerCinemaEnvironmentPolicy.roomsWaitAtEnd) }
            for place in ["Game Room", "VPStudio Cinema", "More Rooms"] {
                #expect(waiting.contains { $0.contains(place) }, "\(place) does not say why it waits: \(report())")
            }
            _ = activatePresented(containing: "Game Room", in: player.host)
            try await Task.sleep(for: .seconds(1))
            #expect(calls.opens.isEmpty, "a room was asked for after the end: \(report())")
            try #require(player.host.activatePresented("Done"), "\(report())")
            try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { !player.host.isPresentationOnScreen }, "\(report())")
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(6)) {
            liveButtons(player.host, goesOn).first?.accessibilityActivate() == true
        }, "no \(goesOn): \(report())")
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            player.engine.isPlaying && !player.engine.hasPlaybackEnded && (!hasNext || player.engine.duration > 30)
        }, "\(goesOn) did not play: \(report())")
        // "Playing" is said as soon as the next file is ready, with its clock still at nought and the opening card up. The
        // dock comes once the clock has moved a quarter second. Seven seconds, because at eight the player opens a film again
        // that plays with a still clock: that must be red here, not waited out. One that waits for more of the file is left
        // to the engine's own 25 s limit, and is red here too.
        let ready = ContinuousClock.now
        let moves = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(7)) {
            button(player.host, "Pause") != nil && (!hasNext || player.engine.currentTime > 0)
        }
        if moves {
            print("\(goesOn): the dock came \(ContinuousClock.now - ready) after the film said it plays")
        } else {
            let answer = await engineAnswer(player.host)
            print("\(goesOn) stands:", answer)
        }
        try #require(moves, "\(goesOn) is ready but its clock or its dock did not come: \(report())")
        // Five seconds would be over again before the room is pressed.
        try #require(button(player.host, "Pause")?.accessibilityActivate() == true, "\(report())")
        try await openViewing()
        #expect(!player.host.menuText().contains { $0.contains(PlayerCinemaEnvironmentPolicy.roomsWaitAtEnd) }, "\(report())")
        let pressed = activatePresented(containing: "Game Room", in: player.host) || pressPresented("Game Room", in: player.host) == nil
        try #require(pressed, "\(report())")
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(8)) { calls.opens.count == 1 },
                "the room was not asked for once after \(goesOn): \(report())")
    }

    /// Owner item 4: the Viewing menu lists the rooms inline. Opened from the dock's Viewing
    /// shortcut on a mounted player, it shows a card for each installed room by name, with
    /// More Rooms beside them; opening it changes nothing about playback. (The cards are drawn
    /// only when the player hands the sheet a room action, so this fails if that wiring goes.)
    @Test func theViewingMenuListsTheInstalledRoomsAsCards() async throws {
        let player = try await mountPlayer(beforeMount: { state in
            for (id, name, file) in [(EnvironmentCatalogManager.bundledLakesideCabinID, "Lakeside Cabin", "LakesideCabin"),
                                     (EnvironmentCatalogManager.bundledGameRoomID, "Game Room", "GameRoom")] {
                try await state.database.saveEnvironmentAsset(EnvironmentAsset(id: id, name: name, sourceType: .bundled,
                    assetPath: "bundle://\(file).usdz", previewImagePath: "bundle://\(file)Preview.jpg"))
            }
        }) {
            $0.hideAfterSeconds = 0
            $0.dockShortcut = .viewing
        }
        defer { player.finish() }
        let labels = [PlayerControlPreferences.DockShortcut.viewing.title, "Viewing"]
        func viewing() -> NSObject? { labels.lazy.compactMap { liveButtons(player.host, $0).first }.first }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { viewing() != nil },
                     "no Viewing shortcut in the dock: \(player.host.accessibleText())")
        try #require(player.host.rootView.window?.rootViewController != nil)
        try #require(viewing()?.accessibilityActivate() == true)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(6)) {
            let text = player.host.menuText()
            return player.host.isMenuOpen && text.contains { $0.contains("Lakeside Cabin") }
                && text.contains { $0.contains("Game Room") }
        }, "the Viewing menu did not list the rooms: \(player.host.menuText())")
        let text = player.host.menuText()
        #expect(text.contains { $0.contains("More Rooms") }, "\(text)")
        #expect(!player.state.isImmersiveSpaceOpen, "opening Viewing opened a room")
        #expect(player.engine.isPlaybackRequested, "opening Viewing paused the movie")
    }

    // MARK: Versions

    private func activatePresentedButton(containing text: String, in host: SwiftUIViewDiagnosticHost.LiveHost) -> Bool {
        activatePresented(containing: text, in: host)
    }

    /// Was dockVersionsOpensTheGuardedChooserNotAnotherPlaybackAttempt: the dock's Versions
    /// shortcut opens the version list straight away, and opening it starts nothing; the movie
    /// keeps playing. After it closes, Player Tools opens its own menu again, not the
    /// version list. Choosing the other version plays that version and the list goes away.
    @Test func theVersionsShortcutOpensTheListWithoutStartingAnotherVersion() async throws {
        // Versions stays in Player Tools whatever else is available.
        #expect(PlayerToolsMenuPlan(available: []).tools.contains(.versions))
        // Both files are silent: NativeMediaAuthoredChapters.mkv (16 s) and PGSRec709.mkv (60 s).
        let player = try await mountPlayer(alternates: ["PGSRec709.mkv"]) {
            $0.hideAfterSeconds = 0
            $0.dockShortcut = .versions
        }
        defer { player.finish() }
        let other = PlayerSourceChoicePolicy.displayName(for: try #require(player.request.availableStreams.last))
        try #require(player.host.rootView.window?.rootViewController != nil)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { liveButtons(player.host, "Versions").count == 1 },
                     "no Versions shortcut in the dock: \(player.host.accessibleText())")
        let duration = player.engine.duration
        try #require(duration > 10 && duration < 20, "first movie duration \(duration)")
        let before = player.engine.currentTime

        try #require(liveButtons(player.host, "Versions").first?.accessibilityActivate() == true)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
            let text = player.host.menuText()
            return text.contains { $0.contains(other) } && text.contains(PlayerCinematicChromePolicy.closeMenuTitle)
        }, "the version list did not open: \(player.host.menuText())")
        try await Task.sleep(for: .seconds(1))
        #expect(player.engine.isPlaybackRequested && player.engine.currentTime > before,
                "opening the list interrupted playback: \(before) -> \(player.engine.currentTime)")
        #expect(abs(player.engine.duration - duration) < 0.5, "another version started: \(player.engine.duration)")

        let closed = pressPresented(PlayerCinematicChromePolicy.closeMenuTitle, in: player.host)
        try #require(closed == nil, "Close Menu was not pressed: \(closed ?? "")")
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { !player.host.isMenuOpen })
        try #require(liveButtons(player.host, "Player Tools").first?.accessibilityActivate() == true)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
            player.host.menuText().contains(PlayerCinematicChromePolicy.closeMenuTitle)
        }, "Player Tools did not open: \(player.host.menuText())")
        #expect(!player.host.menuText().contains { $0.contains(other) },
                "Player Tools reopened on the version list: \(player.host.menuText())")
        let toolsClosed = pressPresented(PlayerCinematicChromePolicy.closeMenuTitle, in: player.host)
        #expect(toolsClosed == nil, "Close Menu was not pressed: \(toolsClosed ?? "")")
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { !player.host.isMenuOpen })

        // Choosing the other version plays it, and the list for the old one closes.
        try #require(liveButtons(player.host, "Versions").first?.accessibilityActivate() == true)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
            player.host.menuText().contains { $0.contains(other) }
        })
        try #require(activatePresentedButton(containing: other, in: player.host), "\(player.host.menuText())")
        // A different running time can ask whether to start from the beginning.
        if await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(2), {
            player.host.menuText().contains { $0.hasPrefix("Start ") && $0.contains(other) }
        }) {
            #expect(activatePresentedButton(containing: "Start \(other)", in: player.host))
        }
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            abs(player.engine.duration - 60) < 1 && player.engine.isPlaying
        }, "the other version did not play: duration \(player.engine.duration), \(player.host.menuText())")
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { !player.host.isMenuOpen },
                "the old version list stayed open: \(player.host.menuText())")
    }

    // MARK: Timeline

    @Observable @MainActor fileprivate final class Scrub {
        var isScrubbing = false
        var time: TimeInterval = .nan
        var seeks: [Double] = []
        var ends = 0
    }

    private struct Timeline: View {
        let engine: VPPlayerEngine
        @Bindable var scrub: Scrub
        var body: some View {
            PlayerProgressScrubberView(engine: engine, isScrubbing: $scrub.isScrubbing, scrubTime: $scrub.time,
                sourceRevision: UUID(), ownsSource: { true }, motionAnimationsEnabled: false, seekInterval: 10,
                seekPreviewImage: nil, onScrubBegin: {}, onPreviewRequest: { _ in },
                onSeek: { scrub.seeks.append($0) }, onScrubEnd: { scrub.ends += 1 })
            .frame(width: 700, height: 80).background(.black)
        }
    }

    @MainActor fileprivate final class Ownership { var owns = true }

    private struct AdjustableTimeline: View {
        let engine: VPPlayerEngine
        @Bindable var scrub: Scrub
        let ownership: Ownership
        let enabled: Bool
        var body: some View {
            PlayerProgressScrubberView(engine: engine, isScrubbing: $scrub.isScrubbing, scrubTime: $scrub.time,
                sourceRevision: UUID(), ownsSource: { ownership.owns }, motionAnimationsEnabled: false, seekInterval: 10,
                seekPreviewImage: nil, onScrubBegin: {}, onPreviewRequest: { _ in },
                onSeek: { scrub.seeks.append($0) }, onScrubEnd: { scrub.ends += 1 }, forwardSeekInterval: 30)
            .disabled(!enabled)
            .frame(width: 700, height: 80).background(.black)
        }
    }

    /// With bothDocksUseTheSharedActionWithSourceOwnershipAndNoDragCollision: the timeline's
    /// accessible adjustment seeks back and forward by its own two intervals, and only while
    /// the timeline is enabled, belongs to the current source and is not being dragged.
    @Test func anAccessibleTimelineAdjustmentSeeksOnlyFromAnIdleOwnedTimeline() async throws {
        let engine = VPPlayerEngine()
        engine.duration = 120
        engine.currentTime = 50
        let scrub = Scrub()
        let ownership = Ownership()
        let host = SwiftUIViewDiagnosticHost.LiveHost(AdjustableTimeline(engine: engine, scrub: scrub,
            ownership: ownership, enabled: true), width: 720, height: 100)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil {
            position(host)?.accessibilityTraits.contains(.adjustable) == true
        }, "\(host.accessibleText())")
        position(host)?.accessibilityIncrement()
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { scrub.seeks.count == 1 }, "\(scrub.seeks)")
        #expect(abs((scrub.seeks.first ?? 0) - 80) < 0.01, "forward is 30 s: \(scrub.seeks)")
        position(host)?.accessibilityDecrement()
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { scrub.seeks.count == 2 }, "\(scrub.seeks)")
        #expect(abs((scrub.seeks.last ?? 0) - 40) < 0.01, "back is 10 s: \(scrub.seeks)")

        // A timeline that no longer belongs to the playing source, or one being dragged, does not seek.
        ownership.owns = false
        position(host)?.accessibilityIncrement()
        ownership.owns = true
        scrub.isScrubbing = true
        try await Task.sleep(for: .milliseconds(100))
        position(host)?.accessibilityIncrement()
        try await Task.sleep(for: .milliseconds(300))
        #expect(scrub.seeks.count == 2, "seeked while not owned or while dragging: \(scrub.seeks)")

        // A disabled timeline does not seek either.
        host.close()
        let disabledScrub = Scrub()
        let disabled = SwiftUIViewDiagnosticHost.LiveHost(AdjustableTimeline(engine: engine, scrub: disabledScrub,
            ownership: Ownership(), enabled: false), width: 720, height: 100)
        defer { disabled.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { position(disabled) != nil }, "\(disabled.accessibleText())")
        position(disabled)?.accessibilityIncrement()
        try await Task.sleep(for: .milliseconds(300))
        #expect(disabledScrub.seeks.isEmpty, "a disabled timeline seeked: \(disabledScrub.seeks)")
    }

    /// With bothDocksUseTheSharedActionWithSourceOwnershipAndNoDragCollision: in the movie window
    /// the timeline adjustment moves the movie by the saved forward and back skip intervals.
    @Test func theMovieTimelineSkipsByTheSavedIntervals() async throws {
        // PGSRec709.mkv: 60 s of H.264, no audio.
        let player = try await mountPlayer(fixture: "PGSRec709.mkv") {
            $0.hideAfterSeconds = 0
            $0.skipBackwardSeconds = 10
            $0.skipForwardSeconds = 30
        }
        defer { player.finish() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) {
            position(player.host)?.accessibilityTraits.contains(.adjustable) == true
        }, "no adjustable timeline: \(player.host.accessibleText())")
        let start = player.engine.currentTime
        position(player.host)?.accessibilityIncrement()
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(8)) {
            player.engine.currentTime >= start + 25
        }, "forward skip: \(start) -> \(player.engine.currentTime)")
        let forward = player.engine.currentTime
        position(player.host)?.accessibilityDecrement()
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(8)) {
            player.engine.currentTime <= forward - 7 && player.engine.currentTime >= forward - 13
        }, "back skip: \(forward) -> \(player.engine.currentTime)")
    }

    private func position(_ host: SwiftUIViewDiagnosticHost.LiveHost) -> NSObject? {
        SwiftUIViewDiagnosticHost.elements(host.rootView).first { $0.accessibilityLabel == "Playback position" }
    }

    /// Was aMissingDurationUsesOnlyThePassiveTimelineAndDiscardsAStaleDrag:
    /// without a duration the timeline says so and offers no seek; a scrub
    /// that is under way when the duration disappears ends without seeking.
    @Test func aMissingDurationLeavesAPassiveTimelineAndEndsAStaleScrubWithoutSeeking() async throws {
        let engine = VPPlayerEngine()
        engine.duration = 0
        engine.currentTime = 12
        let scrub = Scrub()
        let host = SwiftUIViewDiagnosticHost.LiveHost(Timeline(engine: engine, scrub: scrub), width: 720, height: 100)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { position(host) != nil }, "\(host.accessibleText())")
        let passive = try #require(position(host))
        #expect((passive.accessibilityValue ?? "").contains("Duration unavailable."), "\(passive.accessibilityValue ?? "")")
        #expect(!passive.accessibilityTraits.contains(.adjustable))
        passive.accessibilityIncrement()
        #expect(scrub.seeks.isEmpty)

        // With a real duration the same timeline is adjustable and seeks.
        engine.duration = 120
        try #require(await SwiftUIViewDiagnosticHost.waitUntil {
            position(host)?.accessibilityTraits.contains(.adjustable) == true
        }, "no adjustable timeline once the duration is known")
        position(host)?.accessibilityIncrement()
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { scrub.seeks.count == 1 }, "\(scrub.seeks)")
        #expect((scrub.seeks.first ?? 0) > 12)

        // A scrub in progress when the duration disappears ends, unseeked.
        scrub.seeks = []
        scrub.ends = 0
        scrub.isScrubbing = true
        engine.duration = 0
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { scrub.ends == 1 }, "the stale scrub was kept")
        #expect(scrub.seeks.isEmpty && !scrub.isScrubbing)
    }
}

/// The size of the mounted player; a test narrows it inside a window that
/// keeps its starting size.
@Observable @MainActor
final class PlayerWindowFrame {
    var width: CGFloat
    var height: CGFloat
    init(width: CGFloat, height: CGFloat) { self.width = width; self.height = height }
}

/// The app's window as the headset comes off and goes on again.
@MainActor @Observable final class PlayerHeadset { var phase = ScenePhase.active }

private struct FramedPlayer<Content: View>: View {
    @Environment(\.scenePhase) private var scenePhase
    let frame: PlayerWindowFrame
    var headset: PlayerHeadset?
    let content: Content
    var body: some View {
        content.frame(width: frame.width, height: frame.height)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .environment(\.scenePhase, headset?.phase ?? scenePhase)
    }
}
#endif
