import Foundation
import Testing
@testable import VPStudio

/// Journey J29 (candidate 63): in a room, a paused film keeps the panel up
/// until the viewer plays or dismisses it, and activating the accessibility
/// element "Playback controls" does what a tap on the picture does.
/// Policy and notification level; no immersive space is opened.
@MainActor
@Suite("Room panel: pause keeps it, activation shows it")
struct RoomPanelPauseAndActivationTests {
    @Test func aPausedFilmKeepsThePanelAndPlayingAgainLetsItHide() {
        #expect(!ImmersiveControlsPolicy.shouldAutoDismissControls(isVoiceOverRunning: false, isPaused: true))
        #expect(ImmersiveControlsPolicy.shouldAutoDismissControls(isVoiceOverRunning: false, isPaused: false))
        // The other holds still apply while playing.
        #expect(!ImmersiveControlsPolicy.shouldAutoDismissControls(isVoiceOverRunning: true, isPaused: false))
        #expect(!ImmersiveControlsPolicy.shouldAutoDismissControls(isVoiceOverRunning: false, isChoosingTrack: true,
                                                                   isPaused: false))
    }

    @Test func activatingTheElementPostsWhatATapPosts() async {
        final class Count: @unchecked Sendable { var value = 0 }
        let fired = Count()
        let observer = NotificationCenter.default.addObserver(forName: .immersiveTapCatcherDidFire, object: nil,
                                                              queue: nil) { _ in fired.value += 1 }
        defer { NotificationCenter.default.removeObserver(observer) }
        ImmersiveTapCatcherAccessibility.activate()
        #expect(fired.value == 1)
    }
}
