import Foundation
import Testing
@testable import VPStudio

@Suite("Windowed control lock")
struct PlayerControlLockTests {
    @Test func lockRequiresAUsableVideoAndDoesNotHideRescueControls() {
        for state: PlayerPlaybackState in [.preparing, .buffering, .playing, .failed] {
            for played in [false, true] {
                for ended in [false, true] {
                    for scrubbing in [false, true] {
                        #expect(PlayerControlLockPolicy.canLock(playbackState: state, hasPlayedOnce: played,
                            hasEnded: ended, isScrubbing: scrubbing) == (state == .playing && played && !ended && !scrubbing))
                    }
                }
            }
        }
    }

    @Test func lockedChromeDoesNotReserveDockSpaceForCaptions() {
        let unlocked = PlayerControlLockPolicy.showsDock(isShowingControls: true, isLocked: false)
        let locked = PlayerControlLockPolicy.showsDock(isShowingControls: true, isLocked: true)
        #expect(unlocked)
        #expect(!locked)
        #expect(!PlayerControlLockPolicy.showsDock(isShowingControls: false, isLocked: false))
        #expect(PlayerChromeLayoutPolicy.captionInset(controlsVisible: unlocked, dockBottomPadding: 18, deckHeight: 224) == 260)
        #expect(PlayerChromeLayoutPolicy.captionInset(controlsVisible: locked, dockBottomPadding: 18, deckHeight: 224) == 36)
    }

    @Test func lockedPlayerRendersAnUnlockButtonInsteadOfAnInteractiveDock() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        func read(_ name: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/\(name)"), encoding: .utf8)
        }
        let source = try read("PlayerView.swift")
        let start = try #require(source.range(of: "private var controlsOverlay: some View"))
        let end = try #require(source.range(of: "private var showsWindowedChrome:", range: start.upperBound..<source.endIndex))
        let chrome = source[start.lowerBound..<end.lowerBound]
        #expect(chrome.contains("if isControlsLocked {\n            PlayerControlUnlockButton(onUnlock: unlockControlsIfNeeded)"))
        #expect(source.contains("showsDock: (showsTransportDeck || windowedNextEpisodeUsesDock) && !didInitiateClose"))
        #expect(source.contains("showsTransport: transportDockPresentation == .belowPicture"))
        #expect(source.contains("showsChapterAction: windowedChapterActionPlacement == .belowPicture"))
        #expect(source.contains("showsSharedPlayerChrome && showsWindowedChrome && isTransportDockVisible"))
        #expect(source.contains("PlayerControlLockPolicy.showsDock(isShowingControls: isShowingControls, isLocked: isControlsLocked)"))
        #expect(source.contains("isEnabled: enabled && !isControlsLocked"))
        #expect(source.contains("guard !isControlsLocked else { return }"))
        #expect(source.contains("if ended, acceptsPlayerLifecycleCallbacks { unlockControlsIfNeeded() }"))
        let button = try read("PlayerControlLock.swift")
        #expect(button.contains("minHeight: VPSpace.minTapTarget"))
        #expect(button.contains(".accessibilityLabel(\"Unlock Playback Controls\")"))
        #expect(button.contains(".keyboardShortcut(.escape, modifiers: [])"))
    }
}
