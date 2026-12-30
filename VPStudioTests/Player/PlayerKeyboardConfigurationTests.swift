import ImageIO
import SwiftUI
import Testing
@testable import VPStudio

@Suite("Windowed player keyboard modes", .serialized)
@MainActor
struct PlayerKeyboardConfigurationTests {
    @Test(arguments: PlayerControlPreferences.seekIntervals)
    func arrowKeysFollowTheSavedTransportOnlyInMatchingMode(seconds: Int) {
        var preferences = PlayerControlPreferences.standard
        preferences.seekInterval = seconds
        #expect(PlayerKeyboardPolicy.action(key: "left", configuration: preferences.keyboardConfiguration) == .seekRelative(-5))
        preferences.keyboardMode = .matchSkipButtons
        let bindings = PlayerControlPreferences.decode(preferences.encoded).keyboardConfiguration
        #expect(bindings.arrowSeekSeconds == seconds)
        #expect(PlayerKeyboardPolicy.action(key: "left", configuration: bindings) == .seekRelative(-Double(seconds)))
        #expect(PlayerKeyboardPolicy.action(key: "right", isRepeat: true, configuration: bindings) == .seekRelative(Double(seconds)))
        #expect(PlayerKeyboardPolicy.action(key: "J", configuration: bindings) == .seekRelative(-10))
        #expect(PlayerKeyboardPolicy.action(key: "l", configuration: bindings) == .seekRelative(10))
        #expect(PlayerKeyboardPolicy.action(key: "left", hasCommandModifier: true, configuration: bindings) == nil)
        #expect(PlayerKeyboardPolicy.action(key: "right", isEnabled: false, configuration: bindings) == nil)
    }

    @Test func offConsumesNoAppKeyAndSurvivesRestartAndAPresetChange() throws {
        let name = "com.tgk30.VPStudio.QA.PlayerKeyboard.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var saved = PlayerControlPreferences.standard
        saved.keyboardMode = .off
        defaults.set(saved.encoded, forKey: PlayerControlPreferences.storageKey)
        let reopened = try #require(UserDefaults(suiteName: name))
        let preferences = PlayerControlPreferences.decode(try #require(reopened.data(forKey: PlayerControlPreferences.storageKey)))
        #expect(preferences.keyboardMode == .off)
        #expect(PlayerControlPreset.matching(preferences) == .balanced)
        let change = try #require(PlayerControlPresetChange(current: preferences, preset: .focused))
        #expect(change.applied.keyboardMode == .off && PlayerControlPreset.matching(change.applied) == .focused)
        #expect(change.undo(ifCurrent: change.applied) == preferences)
        for key in [" ", "K", "left", "right", "j", "L", "up", "down", "m", "f", "5", "home", "end", "?"] {
            #expect(PlayerKeyboardPolicy.action(key: key, configuration: change.applied.keyboardConfiguration) == nil)
        }
    }

    @Test func olderAndUnknownKeyboardSettingsKeepTheExistingControls() throws {
        var preferences = PlayerControlPreferences.focused
        preferences.position = .raised
        preferences.seekInterval = 15
        preferences.prefersNextInDock = false
        let saved = try #require(JSONSerialization.jsonObject(with: preferences.encoded) as? [String: Any])
        #expect(saved["keyboardModeName"] == nil)
        #expect(PlayerControlPreferences.decode(preferences.encoded) == preferences)
        var future = saved
        future["keyboardModeName"] = "a-mode-this-build-does-not-know"
        #expect(PlayerControlPreferences.decode(try JSONSerialization.data(withJSONObject: future)) == preferences)
    }

    @Test func rendersTheRealGuideAndModeControlsWithoutPlayback() throws {
        let root = ProcessInfo.processInfo.environment["VPSTUDIO_QA_KEYBOARD_MODE_OUTPUT"]
        let matching = PlayerKeyboardConfiguration(mode: .matchSkipButtons, buttonSkipSeconds: 30)
        try render(PlayerKeyboardCustomizationPanel(configuration: matching, onSelect: { _ in }),
                   width: 642, size: .large, root: root, name: "01-keyboard-settings")
        try render(PlayerKeyboardGuideContent(configuration: matching),
                   width: 644, size: .large, root: root, name: "02-keyboard-guide")
        try render(PlayerKeyboardGuideContent(configuration: matching),
                   width: 452, size: .accessibility5, root: root, name: "03-keyboard-guide-largest")
        try render(PlayerKeyboardGuideContent(configuration: .init(mode: .off)),
                   width: 452, size: .accessibility5, root: root, name: "04-keyboard-guide-off")
        try render(PlayerKeyboardCustomizationPanel(configuration: .init(mode: .off), onSelect: { _ in }),
                   width: 452, size: .accessibility5, root: root, name: "05-keyboard-settings-largest")
    }

    private func render<V: View>(_ component: V, width: CGFloat, size: DynamicTypeSize,
                                 root: String?, name: String) throws {
        let content = component.padding(VPSpace.normal)
            .frame(width: width, alignment: .leading)
            .background(VPColor.abyss)
            .environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, size)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 1
        let result = try #require(renderer.cgImage)
        #expect(result.width == Int(width) && result.height > 80)
        print("KEYBOARD_MODE_RENDER \(name) dimensions=\(result.width)x\(result.height)")
        if let root {
            let target = URL(fileURLWithPath: root, isDirectory: true).appendingPathComponent(name + ".png")
            let png = try #require(CGImageDestinationCreateWithURL(target as CFURL, "public.png" as CFString, 1, nil))
            CGImageDestinationAddImage(png, result, nil)
            try #require(CGImageDestinationFinalize(png))
        }
    }
}
