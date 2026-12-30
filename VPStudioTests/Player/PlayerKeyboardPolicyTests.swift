import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@Suite("Player keyboard shortcuts")
struct PlayerKeyboardPolicyTests {
    @Test(arguments: [" ", "k", "K"])
    func playbackKeys(_ key: String) {
        #expect(PlayerKeyboardPolicy.action(key: key) == .togglePlayback)
        #expect(PlayerKeyboardPolicy.action(key: key, isRepeat: true) == nil)
    }

    @Test(arguments: ["left", "right", "j", "J", "l", "L", "up", "down"])
    func continuousKeysMayRepeat(_ key: String) {
        #expect(PlayerKeyboardPolicy.action(key: key)?.allowsRepeat == true)
        #expect(PlayerKeyboardPolicy.action(key: key, isRepeat: true) == PlayerKeyboardPolicy.action(key: key))
    }

    @Test func transportAndVolumeDirections() {
        #expect(PlayerKeyboardPolicy.action(key: "left") == .seekRelative(-5))
        #expect(PlayerKeyboardPolicy.action(key: "right") == .seekRelative(5))
        #expect(PlayerKeyboardPolicy.action(key: "j") == .seekRelative(-10))
        #expect(PlayerKeyboardPolicy.action(key: "l") == .seekRelative(10))
        #expect(PlayerKeyboardPolicy.action(key: "up") == .changeVolume(0.1))
        #expect(PlayerKeyboardPolicy.action(key: "down") == .changeVolume(-0.1))
    }

    @Test(arguments: Array(0...9))
    func numberKeysSeekToTenths(_ digit: Int) {
        #expect(PlayerKeyboardPolicy.action(key: String(digit)) == .seekToFraction(Double(digit) / 10))
        #expect(PlayerKeyboardPolicy.action(key: String(digit), isRepeat: true) == nil)
    }

    @Test(arguments: ["m", "M", "f", "F", "?", "home", "end"])
    func oneShotKeysDoNotRepeat(_ key: String) {
        #expect(PlayerKeyboardPolicy.action(key: key) != nil)
        #expect(PlayerKeyboardPolicy.action(key: key, isRepeat: true) == nil)
    }

    @Test func helpMuteAndViewing() {
        #expect(PlayerKeyboardPolicy.action(key: "m") == .toggleMute)
        #expect(PlayerKeyboardPolicy.action(key: "f") == .expandViewing)
        #expect(PlayerKeyboardPolicy.action(key: "?") == .showHelp)
        #expect(PlayerKeyboardPolicy.action(key: "home") == .seekToFraction(0))
        #expect(PlayerKeyboardPolicy.action(key: "end") == .seekToFraction(1))
    }

    @Test(arguments: ["k", "left", "m", "f", "?", "1"])
    func otherRespondersAndSystemModifiersWin(_ key: String) {
        #expect(PlayerKeyboardPolicy.action(key: key, hasCommandModifier: true) == nil)
        #expect(PlayerKeyboardPolicy.action(key: key, isEnabled: false) == nil)
    }

    @Test(arguments: ["", "return", "escape", "tab", "a", "10", "-1", "é"])
    func unrelatedKeysAreNotConsumed(_ key: String) {
        #expect(PlayerKeyboardPolicy.action(key: key) == nil)
    }

    @Test(arguments: [0.0, -1.0, Double.infinity, -.infinity, .nan, .greatestFiniteMagnitude])
    func invalidDurationCannotSeek(_ duration: Double) {
        #expect(!PlayerKeyboardPolicy.canSeek(duration: duration))
    }

    @Test func validDurationCanSeek() {
        #expect(PlayerKeyboardPolicy.canSeek(duration: 120))
    }

    @Test func absoluteKeysUseTheVisibleEpisodeTimelineNotTheFileClock() throws {
        let timeline = PlayerEpisodeTimeline(sourceDuration: 3_600, sourceTime: 1_450, episodeInterval: 1_200..<1_800)
        for (key, expected) in [("home", 1_200.0), ("0", 1_200), ("5", 1_500), ("9", 1_740), ("end", 1_799.75)] {
            guard case .seekToFraction(let fraction) = PlayerKeyboardPolicy.action(key: key) else {
                Issue.record("Missing timeline key \(key)")
                continue
            }
            let target = try #require(PlayerKeyboardPolicy.fractionalSeekTarget(fraction, in: timeline,
                playbackState: .playing, hasOwnedTransport: true))
            #expect(target == expected && timeline.episodeInterval?.contains(target) == true)
        }
    }

    @Test func completedEpisodeAndWholeFileUseTheirOwnVisibleBoundaries() {
        let endOfEpisode = PlayerEpisodeTimeline(sourceDuration: 3_600, sourceTime: 1_800,
            episodeInterval: 1_200..<1_800, completedEpisodeBoundary: 1_800)
        let outside = PlayerEpisodeTimeline(sourceDuration: 3_600, sourceTime: 1_804, episodeInterval: 1_200..<1_800)
        #expect(endOfEpisode.episodeInterval != nil && outside.episodeInterval == nil)
        #expect(PlayerKeyboardPolicy.fractionalSeekTarget(0, in: endOfEpisode, playbackState: .buffering,
            hasOwnedTransport: true) == 1_200)
        #expect(PlayerKeyboardPolicy.fractionalSeekTarget(1, in: endOfEpisode, playbackState: .playing,
            hasOwnedTransport: true) == 1_799.75)
        #expect(PlayerKeyboardPolicy.fractionalSeekTarget(0.5, in: outside, playbackState: .playing,
            hasOwnedTransport: true) == 1_800)
        #expect(PlayerKeyboardPolicy.fractionalSeekTarget(1, in: outside, playbackState: .playing,
            hasOwnedTransport: true) == 3_600)
    }

    @Test func fractionalKeysDoNotActOnUnownedFailedOrUnseekableTimelines() {
        let timeline = PlayerEpisodeTimeline(sourceDuration: 3_600, sourceTime: 1_450, episodeInterval: 1_200..<1_800)
        for state in [PlayerPlaybackState.failed, .preparing] {
            #expect(PlayerKeyboardPolicy.fractionalSeekTarget(0.5, in: timeline, playbackState: state,
                hasOwnedTransport: true) == nil)
        }
        #expect(PlayerKeyboardPolicy.fractionalSeekTarget(0.5, in: timeline, playbackState: .playing,
            hasOwnedTransport: false) == nil)
        for invalid in [-0.1, 1.1, .nan, .infinity] {
            #expect(PlayerKeyboardPolicy.fractionalSeekTarget(invalid, in: timeline, playbackState: .playing,
                hasOwnedTransport: true) == nil)
        }
        let unknown = PlayerEpisodeTimeline(sourceDuration: 0, sourceTime: 1_800, episodeInterval: nil)
        #expect(PlayerKeyboardPolicy.fractionalSeekTarget(0.5, in: unknown, playbackState: .playing,
            hasOwnedTransport: true) == nil)
    }

    @Test func theWindowRejectsAnUnreadyAbsoluteSeekBeforeRevealingChromeOrDispatching() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let player = try String(contentsOf: root.appendingPathComponent(
            "VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let keyboard = try String(contentsOf: root.appendingPathComponent(
            "VPStudio/Views/Windows/Player/PlayerKeyboardShortcuts.swift"), encoding: .utf8)
        let start = try #require(player.range(of: "private func handleKeyboardAction("))
        let end = try #require(player.range(of: "private func presentKeyboardHelpAfterMenuDismissal("))
        let handler = player[start.lowerBound..<end.lowerBound]
        let admission = try #require(handler.range(of: "guard let target = keyboardFractionalSeekTarget(fraction) else { return false }"))
        let chrome = try #require(handler.range(of: "keepControlsVisibleForMenuAction()"))
        let seek = try #require(handler.range(of: "seek(to: absoluteTarget)"))
        #expect(admission.lowerBound < chrome.lowerBound && chrome.lowerBound < seek.lowerBound)
        #expect(player.contains("guard playbackCheckpointIdentity != nil, !isAwaitingInitialAVResume"))
        #expect(player.contains("fractionalSeekTarget(fraction, in: episodePlaybackTimeline,"))
        #expect(keyboard.contains("return onAction(action) ? .handled : .ignored"))
    }

    #if os(visionOS)
    @MainActor @Test(arguments: [false, true])
    func keyboardGuideExplainsEpisodeRelativeKeysAtBothTextSizes(largest: Bool) throws {
        let view = PlayerKeyboardGuideContent(configuration: .init())
            .padding(24).frame(width: largest ? 440 : 630, alignment: .leading)
            .background(VPColor.abyss)
            .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
            .environment(\.colorScheme, .dark)
        let image = try #require(ImageRenderer(content: view).uiImage)
        #expect(image.size.width == (largest ? 440 : 630) && image.size.height > 400)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_KEYBOARD_EPISODE_RENDER"] {
            try #require(image.pngData()).write(to: URL(fileURLWithPath: output)
                .appendingPathComponent(largest ? "largest.png" : "standard.png"))
        }
    }
    #endif

    @Test func shortcutHelpParticipatesInThePlayerModalLifecycle() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent(
            "VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        #expect(source.contains(".sheet(isPresented: $isShowingKeyboardShortcuts)"))
        #expect(source.contains("isShowingPlayerCustomization || isShowingKeyboardShortcuts ||"))
        #expect(source.contains("if isShowingKeyboardShortcuts, !requiresImmediatePlayerClose"))
        #expect(source.contains("keyboardHelpPresentationTask?.cancel()"))
        #expect(source.contains("keyboardHelpPresentationTask = nil\n            guard acceptsWindowedKeyboardShortcuts else { return }"))
        #expect(source.contains("!nativeApplePlayer.isTransitioning && pendingAppleTheaterHandoff == nil"))
    }
}
