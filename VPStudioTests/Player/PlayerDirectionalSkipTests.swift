import Foundation
import SwiftUI
import Testing
#if os(visionOS)
import UIKit
#endif
@testable import VPStudio

@MainActor
@Suite("Independent player skip controls")
struct PlayerDirectionalSkipTests {
    @Test func legacyValuesStayPairedUntilTheViewerChangesOneDirection() throws {
        var legacy = PlayerControlPreferences.standard
        legacy.seekInterval = 15
        legacy.hideAfterSeconds = 8
        let oldPayload = try #require(JSONSerialization.jsonObject(with: legacy.encoded) as? [String: Any])
        #expect(oldPayload["backwardSkipOverride"] == nil && oldPayload["forwardSkipOverride"] == nil)
        var saved = PlayerControlPreferences.decode(legacy.encoded)
        #expect(saved.skipBackwardSeconds == 15 && saved.skipForwardSeconds == 15)
        saved.skipForwardSeconds = 30
        #expect(saved.skipBackwardSeconds == 15 && saved.skipForwardSeconds == 30)
        saved.skipBackwardSeconds = 5
        let plain = PlayerControlPreferences.decode(saved.encoded)
        #expect(plain.skipBackwardSeconds == 5 && plain.skipForwardSeconds == 30)
        #expect(plain.backSymbol == "gobackward.5" && plain.forwardSymbol == "goforward.30")
        #expect(plain.hideAfterSeconds == 8)
        let preset = PlayerControlPreset.focused.applying(to: plain)
        #expect(preset.skipBackwardSeconds == 5 && preset.skipForwardSeconds == 30)
        saved.skipBackwardSeconds = 15
        let reopened = PlayerControlPreferences.decode(saved.encoded)
        #expect(reopened.skipBackwardSeconds == 15 && reopened.skipForwardSeconds == 30)
    }

    @Test func malformedDirectionalIntervalDoesNotResetTheOtherDirection() throws {
        var stored = PlayerControlPreferences.standard
        stored.seekInterval = 15
        stored.skipForwardSeconds = 30
        var payload = try #require(JSONSerialization.jsonObject(with: stored.encoded) as? [String: Any])
        payload["backwardSkipOverride"] = 47
        let decoded = PlayerControlPreferences.decode(try JSONSerialization.data(withJSONObject: payload))
        #expect(decoded.skipBackwardSeconds == 15 && decoded.skipForwardSeconds == 30)
    }

    @Test func doubleTapsKeyboardAndTimelineAgreeInBothDirections() throws {
        let prefs = configured()
        let back = TimeInterval(prefs.skipBackwardSeconds)
        let forward = TimeInterval(prefs.skipForwardSeconds)
        func tap(_ x: Double, width: Double = 100) -> TimeInterval? {
            PlayerGesturePolicy.doubleTapSeekOffset(tapX: x, surfaceWidth: width,
                seekInterval: back, forwardSeekInterval: forward)
        }
        #expect(tap(15) == -5 && tap(85) == 30)
        #expect(tap(50) == nil && tap(10, width: .infinity) == nil)
        let keyboard = prefs.keyboardConfiguration
        #expect(PlayerKeyboardPolicy.action(key: "left", configuration: keyboard) == .seekRelative(-5))
        #expect(PlayerKeyboardPolicy.action(key: "right", isRepeat: true, configuration: keyboard) == .seekRelative(30))
        #expect(PlayerKeyboardPolicy.action(key: "J", configuration: keyboard) == .seekRelative(-10))
        #expect(PlayerKeyboardPolicy.action(key: "L", configuration: keyboard) == .seekRelative(10))
        var classic = prefs
        classic.keyboardMode = .classic
        #expect(PlayerKeyboardPolicy.action(key: "right", configuration: classic.keyboardConfiguration) == .seekRelative(5))
        func adjust(_ direction: AccessibilityAdjustmentDirection, at time: TimeInterval,
                    duration: TimeInterval = 100) -> TimeInterval? {
            PlayerViewPolicy.scrubberAdjustmentTarget(direction, currentTime: time,
                duration: duration, seekInterval: prefs.skipBackwardSeconds, forwardSeekInterval: prefs.skipForwardSeconds)
        }
        #expect(adjust(.decrement, at: 30) == 25 && adjust(.increment, at: 30) == 60)
        #expect(adjust(.decrement, at: 3) == 0 && adjust(.increment, at: 80) == 100)
        #expect(adjust(.decrement, at: 0) == nil && adjust(.increment, at: 100) == nil)
        #expect(adjust(.increment, at: 25, duration: .nan) == nil)
    }

    @Test func productionSettingsAndHandlersUseTheDirectionTheyDisplay() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        func read(_ name: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent("VPStudio/Views/\(name)"), encoding: .utf8)
        }
        let view = try read("Windows/Player/PlayerView.swift")
        let settings = try read("Windows/Player/PlayerCustomizationView.swift")
        let room = try read("Immersive/ImmersivePlayerControlsView.swift")
        #expect(settings.contains("binding(\\.skipBackwardSeconds)") && settings.contains("binding(\\.skipForwardSeconds)"))
        #expect(view.components(separatedBy: "seekRelative(-TimeInterval(controlPreferences.skipBackwardSeconds))").count == 3)
        #expect(view.components(separatedBy: "seekRelative(TimeInterval(controlPreferences.skipForwardSeconds))").count == 3)
        #expect(view.contains("forwardSeekInterval: TimeInterval(controlPreferences.skipForwardSeconds)"))
        #expect(room.contains("seekInterval: controlPreferences.skipBackwardSeconds,"))
        #expect(room.contains("forwardSeekInterval: controlPreferences.skipForwardSeconds,"))
        #expect(room.contains("seekInterval: seekInterval, forwardSeekInterval: forwardSeekInterval,"))
        #expect(room.contains("onScrubEnd: endDrag, forwardSeekInterval: forwardSeekInterval,"))
    }

    #if os(visionOS)
    @Test(arguments: [false, true])
    func selectedIntervalsAndMatchingKeyboardGuideRenderAtBothSizes(largest: Bool) throws {
        let prefs = configured()
        let size: DynamicTypeSize = largest ? .accessibility5 : .large
        let width: CGFloat = largest ? 400 : 590
        try render(PlayerSkipIntervalSettings(backward: .constant(prefs.skipBackwardSeconds),
            forward: .constant(prefs.skipForwardSeconds)), width: width, size: size, name: "intervals")
        try render(PlayerKeyboardGuideContent(configuration: prefs.keyboardConfiguration),
            width: width, size: size, name: "shortcut-guide")
    }

    private func render(_ view: some View, width: CGFloat, size: DynamicTypeSize, name: String) throws {
        let content = view.padding(16).frame(width: width, alignment: .leading)
            .background(VPColor.abyss)
            .environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, size)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 1
        let picture = try #require(renderer.cgImage)
        #expect(picture.width == Int(width) && picture.height > 80)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_DIRECTIONAL_SKIP_OUTPUT"] {
            let url = URL(fileURLWithPath: output).appendingPathComponent("\(name)-\(size.isAccessibilitySize ? "largest" : "standard").png")
            try #require(UIImage(cgImage: picture).pngData()).write(to: url)
        }
    }
    #endif

    private func configured() -> PlayerControlPreferences {
        var prefs = PlayerControlPreferences.standard
        prefs.skipBackwardSeconds = 5
        prefs.skipForwardSeconds = 30
        prefs.keyboardMode = .matchSkipButtons
        return PlayerControlPreferences.decode(prefs.encoded)
    }
}
