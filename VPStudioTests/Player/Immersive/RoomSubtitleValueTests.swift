#if os(visionOS)
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

/// J63: in a room the Subtitles button said "On". It now says what the
/// window dock's says: the playing track's name, or "Off".
@Suite("Room Subtitles value")
@MainActor
struct RoomSubtitleValueTests {
    private func subtitlesValue(_ host: SwiftUIViewDiagnosticHost.LiveHost) -> String? {
        SwiftUIViewDiagnosticHost.elements(host.rootView).first {
            $0.accessibilityLabel == "Subtitles" && $0.accessibilityTraits.contains(.button)
        }?.accessibilityValue
    }

    @Test(arguments: [false, true])
    func theRoomButtonNamesThePlayingTrack(wideDeck: Bool) async throws {
        let engine = VPPlayerEngine()
        engine.playbackState = .playing
        engine.subtitlesEnabled = true
        engine.subtitleStatusTitle = "English"
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            ImmersivePlayerControlsView(showsScreenSizeControl: false, hideRoomControls: {}, usesWideCinemaDeck: wideDeck)
                .environment(engine), width: wideDeck ? 760 : 520, height: 760)
        defer { host.close() }
        let named = await SwiftUIViewDiagnosticHost.waitUntil { subtitlesValue(host) == "English" }
        #expect(named, "\(String(describing: subtitlesValue(host)))")

        engine.subtitlesEnabled = false
        engine.subtitleStatusTitle = "Off"
        let off = await SwiftUIViewDiagnosticHost.waitUntil { subtitlesValue(host) == "Off" }
        #expect(off, "\(String(describing: subtitlesValue(host)))")
    }
}
#endif
