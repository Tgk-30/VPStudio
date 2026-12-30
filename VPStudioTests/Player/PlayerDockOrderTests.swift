#if os(visionOS)
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

@MainActor @Suite("Custom dock priority")
struct PlayerDockOrderTests {
    typealias Shortcut = PlayerControlPreferences.DockShortcut
    typealias Edit = PlayerDockShortcutEdit

    private func pinned(_ pins: [Shortcut]) -> PlayerControlPreferences {
        var value = PlayerControlPreferences.standard
        for pin in pins { value.toggleDockShortcut(pin) }
        return value
    }

    private func edit(_ action: Edit.Action, _ preferences: PlayerControlPreferences) throws -> PlayerControlPreferences {
        let command = Edit(action, in: preferences)
        let updated = try #require(command.applying(to: preferences))
        let saved = PlayerControlPreferences.decode(updated.encoded)
        #expect(saved == updated)
        return saved
    }

    private func window(width: CGFloat = 760, height: CGFloat = 412) throws -> PlayerDockPreviewContext {
        try #require(PlayerDockPreviewContext(size: .init(width: width, height: height), reservesEpisodeSpace: true, hasNextEpisode: true,
            mediaTitle: "Harbor House", episodeTitle: "S2 · E6",
            shortcuts: .init(episodes: true, audio: false, window: .auto, versionsAvailable: true,
                             zoomAvailable: true, chaptersAvailable: true, timeJumpAvailable: true)))
    }

    @Test func raisingAHiddenShortcutChangesTheOneAvailableSlotWithoutDroppingNext() throws {
        let context = try window()
        let before = pinned([.audio, .viewing, .versions, .episodes])
        let after = try edit(.earlier(.versions), before)
        let plan = context.arrangement(for: after, usesAccessibilityText: false).plan
        #expect(after.dockPins == [.audio, .versions, .viewing, .episodes])
        #expect(context.arrangement(for: before, usesAccessibilityText: false).plan.shortcuts == [.viewing])
        #expect(plan.showsNextInRow && plan.shortcuts == [.versions])
        #expect(PlayerDockOrder.Placement(.versions, in: context, plan: plan) == .visible)
        #expect(PlayerDockOrder.Placement(.audio, in: context, plan: plan) == .unavailable)
        #expect(PlayerDockOrder.Placement(.viewing, in: context, plan: plan) == .crowded)
        let wide = try window(width: 960, height: 540)
        #expect(wide.arrangement(for: after, usesAccessibilityText: false).plan.shortcuts == [.versions, .viewing, .episodes])
        #expect(try edit(.later(.versions), after) == before)
    }

    @Test func allPinsCanBecomeFirstAndTheOriginalKeyKeepsTheTopPriority() throws {
        let pins = Shortcut.allCases.filter { $0 != .off && $0 != .automatic }
        let before = pinned(pins)
        for (index, pin) in pins.enumerated() {
            var current = before
            for _ in 0..<index { current = try edit(.earlier(pin), current) }
            #expect(current.dockPins == [pin] + pins.filter { $0 != pin })
            let json = try #require(JSONSerialization.jsonObject(with: current.encoded) as? [String: Any])
            #expect(json["dockShortcutName"] as? String == pin.rawValue)
            #expect(Edit(.earlier(pin), in: current).applying(to: current) == nil)
            for _ in 0..<index { current = try edit(.later(pin), current) }
            #expect(current == before)
        }
        let last = try #require(pins.last)
        #expect(Edit(.later(last), in: before).applying(to: before) == nil)
        #expect(Edit(.restore, in: before).applying(to: before) == nil)
    }

    @Test func switchingModesAndReopeningNeverExposesOrDropsSavedPins() throws {
        for pins: [Shortcut] in [[.jump], [.viewing, .window, .versions, .chapters, .jump]] {
            let active = pinned(pins)
            let auto = try edit(.select(.automatic), active)
            let hidden = try edit(.select(.off), auto)
            let switched = try edit(.select(.automatic), hidden)
            #expect(auto == switched)
            let preset = PlayerControlPreset.focused.applying(to: switched)
            let context = try window()
            for paused in [auto, hidden, preset] {
                #expect(paused.dockPins.isEmpty && paused.inactiveDockPins == pins)
                #expect(Edit(.earlier(.window), in: paused).applying(to: paused) == nil)
                #expect(Edit(.select(.zoom), in: paused).applying(to: paused) == nil)
                var plain = paused
                plain.dockShortcut = paused.dockShortcut
                #expect(context.arrangement(for: paused, usesAccessibilityText: false).plan ==
                        context.arrangement(for: plain, usesAccessibilityText: false).plan)
                let restored = try edit(.restore, paused)
                #expect(restored.dockPins == pins && restored.inactiveDockPins.isEmpty)
                #expect(restored.layout == paused.layout && restored.position == paused.position)
            }
        }
    }

    @Test func removingTheLastPinDoesNotLeaveAGhostRestoreAction() throws {
        let active = pinned([.jump])
        let paused = try edit(.select(.off), active)
        let restored = try edit(.restore, paused)
        let empty = try edit(.select(.jump), restored)
        #expect(empty.dockShortcut == .off && empty.inactiveDockPins.isEmpty)
        #expect(Edit(.restore, in: empty).applying(to: empty) == nil)
        #expect(try edit(.select(.automatic), empty) == .standard)
    }

    @Test func aRetiredArrowCannotUndoAnEditInAnotherWindow() throws {
        let initial = pinned([.viewing, .jump, .versions])
        let arrow = Edit(.earlier(.jump), in: initial)
        let changed = try edit(.later(.jump), initial)
        #expect(arrow.applying(to: changed) == nil)
        let off = try edit(.select(.off), initial)
        #expect(arrow.applying(to: off) == nil)
        let paused = try edit(.select(.automatic), initial)
        let replacement = try edit(.select(.automatic), changed)
        #expect(Edit(.restore, in: paused).applying(to: replacement) == nil)
        var concurrent = initial
        concurrent.hideAfterSeconds = 12
        concurrent.prefersDockLabels = false
        concurrent.skipBackwardSeconds = 30
        let accepted = try #require(arrow.applying(to: concurrent))
        #expect(accepted.dockPins == [.jump, .viewing, .versions])
        #expect(accepted.hideAfterSeconds == 12 && !accepted.prefersDockLabels && accepted.skipBackwardSeconds == 30)
        #expect(arrow.applying(to: accepted) == nil)
    }

    @Test func unknownAndDuplicateStoredValuesCannotCreateInvisiblePriorities() throws {
        var json = try #require(JSONSerialization.jsonObject(with: PlayerControlPreferences.standard.encoded) as? [String: Any])
        json["inactiveDockShortcutNames"] = ["unknown", "automatic", "window", "window", "off", "jump"]
        let paused = PlayerControlPreferences.decode(try JSONSerialization.data(withJSONObject: json))
        #expect(paused.inactiveDockPins == [.window, .jump])
        #expect(try edit(.restore, paused).dockPins == [.window, .jump])
        json["dockShortcutName"] = "episodes"
        let active = PlayerControlPreferences.decode(try JSONSerialization.data(withJSONObject: json))
        #expect(active == pinned([.episodes]))
    }

    @MainActor private final class Recorder {
        var triggers: [() -> Void] = []
        var commands: [Edit.Action] = []
        var backs = 0
    }

    private struct Capture: PrimitiveButtonStyle {
        let recorder: Recorder
        @Environment(\.isEnabled) private var enabled
        func makeBody(configuration: Configuration) -> some View {
            if enabled { recorder.triggers.append { configuration.trigger() } }
            return configuration.label.padding(1)
        }
    }

    @Test func buttonCallbacksOnlyOfferValidMovesAndRestore() throws {
        let active = pinned([.chapters, .window, .jump])
        let paused = try edit(.select(.automatic), active)
        let recorder = Recorder()
        let view = VStack {
            PlayerDockOrder(preferences: active, context: nil,
                onEdit: { recorder.commands.append($0.action) }, onBack: { recorder.backs += 1 })
            PlayerDockRestorePins(preferences: paused, onEdit: { recorder.commands.append($0.action) })
        }
        .buttonStyle(Capture(recorder: recorder)).frame(width: 640)
        let renderer = ImageRenderer(content: view)
        _ = try #require(renderer.uiImage)
        #expect(recorder.commands.isEmpty && recorder.backs == 0)
        withExtendedLifetime(renderer) { for trigger in recorder.triggers { trigger() } }
        let expected: [Edit.Action] = [.later(.chapters), .earlier(.window), .later(.window), .earlier(.jump), .restore]
        #expect(recorder.backs == 1)
        #expect(expected.allSatisfy { recorder.commands.contains($0) })
        #expect(recorder.commands.allSatisfy { expected.contains($0) })
    }

    private func pixels(_ png: Data) throws -> [UInt8] {
        let image = try #require(UIImage(data: png)?.cgImage)
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try #require(CGContext(data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return bytes
    }

    @Test func orderAndRestoreRenderAtNarrowAndAccessibilityWidths() throws {
        let active = pinned([.audio, .viewing, .versions, .episodes, .window])
        let promoted = try edit(.earlier(.versions), active)
        let hidden = try edit(.select(.off), promoted)
        let auto = try edit(.select(.automatic), hidden)
        let restored = try edit(.restore, auto)
        #expect(restored == promoted)
        let context = try window()
        for (width, size) in [(CGFloat(680), DynamicTypeSize.large), (340, .xxxLarge), (430, .accessibility5),
                              (630, .accessibility5)] {
            let live = size.isAccessibilitySize && width > 450 ? nil : context
            func render(_ value: PlayerControlPreferences, arranging: Bool, name: String) throws -> Data {
                let panel = VStack(alignment: .leading, spacing: VPSpace.normal) {
                    if let live { PlayerWindowDockPreview(preferences: value, context: live) }
                    if arranging {
                        PlayerDockOrder(preferences: value, context: live,
                            onEdit: { _ in Issue.record("Unexpected edit") }, onBack: { Issue.record("Unexpected back") })
                            .buttonStyle(.plain)
                    } else {
                        PlayerDockShortcutPicker(preferences: value, previewContext: live,
                            onSelect: { _ in Issue.record("Unexpected edit") })
                    }
                }
                .padding(12).frame(width: width).background(VPColor.abyss)
                .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
                let image = try #require(ImageRenderer(content: panel).uiImage)
                #expect(image.size.width == width)
                let bytes = try #require(image.pngData())
                if let path = ProcessInfo.processInfo.environment["VPSTUDIO_DOCK_OUT"] {
                    let dest = URL(fileURLWithPath: path).appendingPathComponent("\(name)-\(Int(width))-\(size).png")
                    try bytes.write(to: dest)
                }
                return bytes
            }
            let start = try render(active, arranging: true, name: "order")
            let changed = try render(promoted, arranging: true, name: "promoted")
            #expect(start != changed)
            _ = try render(active, arranging: false, name: "picker")
            _ = try render(hidden, arranging: false, name: "off")
            _ = try render(auto, arranging: false, name: "auto")
            // The renderer can round a blended edge differently by one step.
            let again = try render(restored, arranging: true, name: "restored")
            let (before, after) = (try pixels(changed), try pixels(again))
            #expect(before.count == after.count)
            #expect(zip(before, after).allSatisfy { abs(Int($0) - Int($1)) <= 1 })
        }
    }
}
#endif
