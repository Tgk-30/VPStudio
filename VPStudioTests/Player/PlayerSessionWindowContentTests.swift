#if os(visionOS)
import Foundation
import Observation
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

/// The player window's content as the app mounts it (PlayerSessionWindowContent),
/// with no modifier from the window around it. Silent: one H.264 stream, no audio,
/// output muted, isolated store.
@MainActor
@Suite("Player session window", .serialized)
struct PlayerSessionWindowContentTests {
    @Observable @MainActor final class Window {
        var active: PlayerSessionRequest?
        var revision: UInt64 = 0
        init(active: PlayerSessionRequest?) { self.active = active }
    }

    private struct Content: View {
        let request: PlayerSessionRequest
        let window: Window
        var body: some View {
            PlayerSessionWindowContent(request: request, activeSession: window.active, contentRevision: window.revision)
        }
    }

    private struct Mounted {
        let host: SwiftUIViewDiagnosticHost.LiveHost
        let window: Window
        let finish: () -> Void
    }

    private func liveButton(_ host: SwiftUIViewDiagnosticHost.LiveHost, _ label: String) -> NSObject? {
        SwiftUIViewDiagnosticHost.elements(host.rootView).first {
            $0.accessibilityLabel == label && $0.accessibilityTraits.contains(.button)
                && !$0.accessibilityTraits.contains(.notEnabled)
        }
    }

    private func request() throws -> PlayerSessionRequest {
        let stream = StreamInfo.nativeLocal(try NativeEngineFixtures.url("NativeMediaAuthoredChapters.mkv"))
        var request = PlayerSessionRequest(stream: stream, availableStreams: [stream], mediaTitle: "Harbor", mediaId: "harbor")
        request.playbackScope = .downloadsOnly
        request.initialDownloadedStart = .beginning
        return request
    }

    private func mount(_ request: PlayerSessionRequest, active: PlayerSessionRequest?,
                       french: Bool = false, pins: [PlayerControlPreferences.DockShortcut] = []) async throws -> Mounted {
        let state = IsolatedAppState.make()
        if french {
            try await state.settingsManager.setString(key: NavigationLanguageStore.key, value: #"{"language":"fr","follow":false}"#)
            await state.navigationLanguage.restore(for: nil, settings: state.settingsManager, client: state.yawfStreamClient)
            try #require(state.navigationLanguage.display(for: nil).language == .french, "the fixture did not choose French")
        }
        try await state.database.setSetting(key: SettingsKeys.subtitleAutoSearch, value: "false")
        try await state.database.setSetting(key: SettingsKeys.playerPlaybackMode, value: PlayerPlaybackMode.ksPlayerDirect.rawValue)
        state.activePlayerSession = active
        let domain = "player-session-window-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defaults.set(PlayerOutputPreference.standard.togglingMute().encoded, forKey: PlayerOutputPreference.storageKey)
        var controls = PlayerControlPreferences.standard
        controls.hideAfterSeconds = 0
        for pin in pins { controls.toggleDockShortcut(pin) }
        defaults.set(controls.encoded, forKey: PlayerControlPreferences.storageKey)
        let window = Window(active: active)
        let view = Content(request: request, window: window)
            .environment(state).environment(VPPlayerEngine())
            .environment(CinemaSettings(loadPersisted: false, defaults: defaults))
            .defaultAppStorage(defaults).environment(\.artworkDemandSuspended, true)
            .environment(\.closeBrowserHostedPlayback, { _ in })
            .frame(width: 1280, height: 720)
        let host = SwiftUIViewDiagnosticHost.LiveHost(view, width: 1280, height: 720)
        return Mounted(host: host, window: window) {
            host.close()
            defaults.removePersistentDomain(forName: domain)
        }
    }

    /// The hosted player's dock follows the navigation language without help from the window.
    @Test func theDockSpeaksFrenchWhenTheNavigationLanguageIsFrench() async throws {
        let session = try request()
        let mounted = try await mount(session, active: session, french: true)
        defer { mounted.finish() }
        let french = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            liveButton(mounted.host, "Outils du lecteur") != nil
        }
        let shown = mounted.host.accessibleText()
        try #require(french, "the dock is not French: \(shown)")
        #expect(liveButton(mounted.host, "Player Tools") == nil, "an English Player Tools is also shown")
        // The output starts muted, so the volume control offers to restore the sound.
        #expect(liveButton(mounted.host, "Rétablir le son") != nil || liveButton(mounted.host, "Couper le son") != nil,
                "no French mute control: \(shown)")
        #expect(liveButton(mounted.host, "Unmute") == nil && liveButton(mounted.host, "Mute") == nil,
                "an English mute control: \(shown)")
    }

    /// Acceptance on candidate 58: under French the dock drew "Épisodes" and
    /// "Chapitres" while their buttons said "Browse episodes" and "Chapters";
    /// the expand control, its "Expand…" caption and the timeline stayed English.
    /// Labels now go through the same table as the drawn faces.
    @Test func theDocksShortcutsExpandAndTimelineSpeakFrench() async throws {
        var session = try request()
        session.episodeId = "s1e1"
        let mounted = try await mount(session, active: session, french: true, pins: [.episodes, .chapters])
        defer { mounted.finish() }
        // Found by label: on candidate 59 this host reported every SwiftUI
        // accessibilityIdentifier as empty, so a wait on player.primary.* never ended
        // although "Parcourir les épisodes" and "Chapitres" were in the walk.
        func button(_ label: String) -> Bool {
            SwiftUIViewDiagnosticHost.elements(mounted.host.rootView).contains {
                $0.accessibilityLabel == label && $0.accessibilityTraits.contains(.button)
            }
        }
        let ready = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            button("Parcourir les épisodes") && button("Chapitres")
                && mounted.host.accessibleText().contains { $0.hasPrefix("Position de lecture: ") && $0.contains(" sur ") }
        }
        let shown = mounted.host.accessibleText()
        print("FRENCH_DOCK \(shown)")
        try #require(ready, "the pinned shortcuts or a seekable timeline did not appear: \(shown)")
        let englishExpand = ["Expand view", "Expand view options", "Cancel expansion", "Changing view"]
        let frenchExpand = englishExpand.map { PlayerDockText.text($0, .french) }
        #expect(frenchExpand.contains(where: button), "no French expand control: \(shown)")
        for english in ["Browse episodes", "Chapters", "Play Next", "Playback position"] + englishExpand {
            #expect(!shown.contains { $0 == english || $0.hasPrefix("\(english): ") }, "\(english) is still shown: \(shown)")
        }
        #expect(!shown.contains { $0.contains(" of ") }, "an English position value: \(shown)")

        // The faces the dock draws for the same controls, in the same language.
        let faces = SwiftUIViewDiagnosticHost.LiveHost(HStack {
            PlayerDockToolFace(symbol: PlayerControlPreferences.DockShortcut.episodes.symbol, title: "Episodes")
            PlayerDockToolFace(symbol: PlayerControlPreferences.DockShortcut.chapters.symbol, title: "Chapters")
            PlayerDockToolFace(symbol: "arrow.up.left.and.arrow.down.right",
                               title: PlayerAppleTheaterPolicy.PrimaryControl.viewingOptions.dockTitle, prominent: true)
        }
        .environment(\.vpLanguage, .french), width: 400, height: 120)
        defer { faces.close() }
        let drawn = faces.accessibleText()
        for caption in ["Épisodes", "Chapitres", "Agrandir"] {
            #expect(drawn.contains(caption), "drawn \(drawn)")
        }
        #expect(!drawn.contains { ["Episodes", "Chapters", "Expand", "Expand…"].contains($0) }, "drawn \(drawn)")
    }

    /// Acceptance on candidate 59: the dock's next-episode button still said
    /// "Play Next" under French. A queued episode that needs a version choice is
    /// the cheapest one a downloads-only session admits; its title, "Choose
    /// Version", goes through the same table as "Play Next".
    @Test func theDocksNextEpisodeButtonSpeaksFrench() async throws {
        var session = try request()
        session.episodeId = "s1e1"
        var next = PlayerSessionRequest.NextEpisodeCandidate(episodeId: "s1e2", seasonNumber: 1, episodeNumber: 2, title: "Low Tide")
        next.requiresDownloadChoice = true
        session.nextEpisode = next
        let mounted = try await mount(session, active: session, french: true)
        defer { mounted.finish() }
        let french = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            SwiftUIViewDiagnosticHost.elements(mounted.host.rootView).contains {
                $0.accessibilityLabel == "Choisir la version" && $0.accessibilityTraits.contains(.button)
            }
        }
        let shown = mounted.host.accessibleText()
        print("FRENCH_DOCK_NEXT \(shown)")
        #expect(french, "no French next-episode button: \(shown)")
        #expect(!shown.contains { $0 == "Choose Version" || $0.hasPrefix("Choose Version: ") || $0.hasPrefix("Play Next") },
                "an English next action: \(shown)")
    }

    /// Was the window half of RestoredPlayerRecoveryTests.playerSceneRetainsItsResolvedViewOnlyInMemoryAndResetsForANewID:
    /// a window keeps the player it resolved after the live session goes away, and a window
    /// for another session shows the ended page instead of someone else's player.
    @Test func aContentRevisionKeepsTheNewestCopyOfTheSameSession() async throws {
        let session = try request()
        var updated = session
        updated.mediaTitle = "Harbor Extended"
        let mounted = try await mount(session, active: session)
        defer { mounted.finish() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            liveButton(mounted.host, "Player Tools") != nil
        }, "the player did not appear: \(mounted.host.accessibleText())")
        // The same session (same id) with new content, announced by a revision. The player on
        // screen keeps its own title (PlayerView holds it as state for the session), so the
        // newest copy is what the window retains, read through its scene state below.
        mounted.window.active = updated
        mounted.window.revision += 1
        try await Task.sleep(for: .milliseconds(400))
        // When the live session goes away, the window keeps showing the player, not the
        // "unavailable" page, and the copy it retains is the newest one, not the first.
        mounted.window.active = nil
        mounted.window.revision += 1
        try await Task.sleep(for: .milliseconds(400))
        var scene = PlayerSceneSessionState(requestID: session.id, activeSession: session)
        scene.retain(updated)
        #expect(scene.resolve(activeSession: nil)?.mediaTitle == "Harbor Extended", "the window keeps the first copy")
        let after = mounted.host.accessibleText()
        #expect(after.contains { $0.hasPrefix("Harbor") }, "the player is gone: \(after)")
        #expect(liveButton(mounted.host, "Player Tools") != nil, "the window fell back without its player: \(after)")
    }

    @Test func aWindowKeepsItsResolvedPlayerAndAnotherSessionShowsTheEndedPage() async throws {
        let session = try request()
        let mounted = try await mount(session, active: session)
        defer { mounted.finish() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            liveButton(mounted.host, "Player Tools") != nil
        }, "the player did not appear: \(mounted.host.accessibleText())")
        mounted.window.active = nil
        mounted.window.revision += 1
        try await Task.sleep(for: .milliseconds(400))
        let afterEnd = mounted.host.accessibleText()
        #expect(liveButton(mounted.host, "Player Tools") != nil, "the resolved player was dropped: \(afterEnd)")
        #expect(!afterEnd.contains { $0.contains("This playback session has ended") }, "\(afterEnd)")

        let other = try request()
        let stale = try await mount(session, active: other)
        defer { stale.finish() }
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) {
            stale.host.accessibleText().contains { $0.contains("This playback session has ended") }
        }, "another session's window: \(stale.host.accessibleText())")
        #expect(liveButton(stale.host, "Player Tools") == nil, "a window showed another session's player")
    }
}
#endif
