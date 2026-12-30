#if os(visionOS)
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

@MainActor @Suite("Compact dock with spare window width")
struct PlayerCompactDockWidthTests {
    typealias Shortcut = PlayerControlPreferences.DockShortcut
    typealias Policy = PlayerChromeLayoutPolicy

    private func pinned(_ choices: [Shortcut]) -> PlayerControlPreferences {
        var prefs = PlayerControlPreferences.standard
        for choice in choices { prefs.toggleDockShortcut(choice) }
        return prefs
    }

    private func window(_ width: CGFloat, height: CGFloat = 412, series: Bool = true,
                        audio: Bool = true, hasPicture: Bool = false) throws -> PlayerDockPreviewContext {
        try #require(PlayerDockPreviewContext(size: CGSize(width: width, height: height),
            reservesEpisodeSpace: series, hasNextEpisode: series,
            mediaTitle: "Harbor House", episodeTitle: series ? "S2 E6" : nil,
            pictureSignal: hasPicture ? .init(activeEngine: .avPlayer, streamID: "movie", route: nil,
                                              nativeBridge: false, picture: nil) : nil,
            shortcuts: .init(episodes: series, audio: audio, window: .auto, versionsAvailable: true,
                             zoomAvailable: true, chaptersAvailable: true, timeJumpAvailable: true)))
    }

    @Test func shortSeriesKeepsNextAndAddsPinsThenSpeedInWholeTargets() throws {
        let prefs = pinned([.viewing, .versions, .episodes, .window])
        for extra in 0...4 {
            let threshold = 760 + CGFloat(extra) * 60
            for width in [threshold, threshold + 59.5] {
                let context = try window(width)
                let (deck, plan) = context.arrangement(for: prefs, usesAccessibilityText: false)
                #expect(plan.layout == .compact && plan.showsNextInRow)
                let extensionWidth = extra == 4 ? width - threshold : 0
                #expect(deck == threshold - 40 + extensionWidth)
                #expect(plan.shortcuts == Array(prefs.dockPins.prefix(1 + extra)))
                #expect(plan.showsSpeedInRow == (extra == 4))
                #expect(context.overflow(for: plan, preferences: prefs).contains("Speed") == (extra < 4))
                #expect((context.shortcutNotice(for: plan, preferences: prefs) == nil) == (extra >= 3))
                let rail = deck - plan.toolbarWidth - Policy.transportClusterWidth(includesNext: true) - 40
                #expect(rail == 188 + extensionWidth)
            }
        }
    }

    @Test func movieAndOptedOutNextUseMovieBudgetWithoutAddingUnwantedControls() throws {
        for series in [false, true] {
            var prefs = pinned([.versions, .jump])
            prefs.prefersNextInDock = !series
            for speed in [false, true] {
                prefs.showsSpeedShortcut = speed
                let context = try window(1280, series: series)
                let (deck, plan) = context.arrangement(for: prefs, usesAccessibilityText: false)
                #expect(deck == (speed ? 1084 : 1024))
                #expect(plan.volume == .slider)
                #expect(!plan.showsNextInRow && plan.showsSpeedInRow == speed)
                #expect(plan.shortcuts == [.versions, .jump])
                let fixed = plan.volume.compactWidth + Policy.transportClusterWidth(includesNext: false) + 40
                #expect(deck - plan.toolbarWidth - fixed == 332)
            }
        }
    }

    @Test func onlyTheInlineRailGrowsAfterAutoOrOffAndInactivePinsStayHidden() throws {
        let manual = pinned([.viewing, .window, .jump])
        let tall = try window(1280, height: 620)
        let ordinary = tall.arrangement(for: manual, usesAccessibilityText: false)
        #expect(ordinary.width == 840 && ordinary.plan.layout == .comfortable)
        for series in [false, true] {
            let context = try window(1280, series: series)
            let base: CGFloat = series ? 720 : 680
            for mode: Shortcut in [.automatic, .off] {
                var prefs = manual
                prefs.toggleDockShortcut(mode)
                prefs.prefersVolumeInDock = false
                #expect(!prefs.inactiveDockPins.isEmpty)
                for speed in [false, true] {
                    prefs.showsSpeedShortcut = speed
                    let original = try window(base + 40, series: series)
                        .arrangement(for: prefs, usesAccessibilityText: false)
                    let wider = context.arrangement(for: prefs, usesAccessibilityText: false)
                    #expect(original.width == base && wider.width == base + 120)
                    #expect(original.plan == wider.plan)
                    #expect(wider.plan.showsSpeedInRow == speed)
                    #expect(wider.plan.shortcuts.count == (mode == .automatic && !speed ? 1 : 0))
                }
            }
            for width in [CGFloat.nan, .infinity, 0, -1] {
                #expect(Policy.deckWidth(containerWidth: width, compactPreference: true,
                    reservesNext: series, preferences: manual) == base)
            }
        }
    }

    @Test func extraSeekSpaceGrowsContinuouslyAfterTheLastRequestedButton() throws {
        for series in [false, true] {
            for count in 0...4 {
                let choices: [Shortcut] = [.viewing, .versions, .window, .jump]
                var prefs = pinned(Array(choices.prefix(count)))
                prefs.prefersVolumeInDock = false
                let start = CGFloat((series ? 760 : 720) + count * 60)
                let original = try window(start, series: series).arrangement(for: prefs, usesAccessibilityText: false)
                #expect(original.plan.showsSpeedInRow && original.plan.shortcuts == prefs.dockPins)
                for gain: CGFloat in [0.5, 1, 59.5, 60, 60.5, 119.5, 120, 121, 400] {
                    let context = try window(start + gain, series: series)
                    let wider = context.arrangement(for: prefs, usesAccessibilityText: false)
                    #expect(wider.width == original.width + min(120, gain))
                    #expect(wider.plan == original.plan)
                }
            }
        }
    }

    @Test func ineligiblePinsYieldToTheNextChoiceWithoutMovingEitherEndOfTheDock() throws {
        let prefs = pinned([.audio, .versions, .viewing, .jump])
        let missing = try window(820, audio: false)
        let (deck, plan) = missing.arrangement(for: prefs, usesAccessibilityText: false)
        #expect(plan.shortcuts == [.versions, .viewing])
        #expect(PlayerDockOrder.Placement(.audio, in: missing, plan: plan) == .unavailable)
        #expect(PlayerDockOrder.Placement(.viewing, in: missing, plan: plan) == .visible)
        #expect(PlayerDockOrder.Placement(.jump, in: missing, plan: plan) == .crowded)
        let ready = try window(820).arrangement(for: prefs, usesAccessibilityText: false)
        #expect(ready.width == deck && ready.plan.shortcuts == [.audio, .versions])
        let wider = try window(1280, audio: false).arrangement(for: prefs, usesAccessibilityText: false)
        let all = try window(1280).arrangement(for: prefs, usesAccessibilityText: false)
        #expect(wider.width == all.width && wider.plan.toolbarWidth + 60 == all.plan.toolbarWidth)
        #expect(wider.plan.showsSpeedInRow && all.plan.showsSpeedInRow)
    }

    @Test func manualCompactCreditsTheSeparateAccessibilityRailBeforeExtending() throws {
        var prefs = pinned([.viewing, .episodes, .chapters])
        prefs.layout = .compact
        let context = try window(1120, height: 620)
        let (width, plan) = context.arrangement(for: prefs, usesAccessibilityText: true)
        #expect(width == 884 && plan.showsSpeedInRow && plan.showsNextInRow && plan.showsInlineVolume)
        prefs.toggleDockShortcut(.jump)
        let stacked = context.arrangement(for: prefs, usesAccessibilityText: true)
        #expect(stacked.width == 944 && stacked.plan.showsSpeedInRow && stacked.plan.showsNextInRow)
        #expect(stacked.plan.showsInlineVolume)
        #expect(stacked.plan.shortcuts == prefs.dockPins)
        #expect(context.arrangement(for: prefs, usesAccessibilityText: false).width == 1080)
    }

    @Test func compactReservesTheSeekRailAndEveryShortcutBeforeAddingVolume() throws {
        let cases: [(Bool, Bool, [Shortcut], CGFloat)] = [
            (false, false, [], 840), (true, false, [], 880),
            (true, false, [.viewing, .episodes], 1000),
            (true, true, [.viewing, .episodes, .jump, .window], 820),
            (false, true, [], 720)
        ]
        for (series, stacked, pins, fullWidth) in cases {
            var prefs = pinned(pins)
            prefs.layout = .compact
            for spare: CGFloat in [0, 59.5, 60, 60.5, 163.5, 164, 164.5, 600] {
                let context = try window(fullWidth + spare, series: series)
                let (width, plan) = context.arrangement(for: prefs, usesAccessibilityText: stacked)
                let expected: Policy.DockVolume = spare < 60 ? .tools : (spare < 164 ? .mute : .slider)
                #expect(plan.volume == expected)
                #expect(width == fullWidth - 40 + expected.compactWidth)
                #expect(width <= context.size.width - 40 && plan.showsNextInRow == series)
                #expect(plan.showsSpeedInRow && plan.layout == .compact)
                #expect(context.overflow(for: plan, preferences: prefs) ==
                        (expected == .tools ? ["Volume"] : expected == .mute ? ["Volume slider"] : []))
                var disabled = prefs
                disabled.prefersVolumeInDock = false
                let original = context.arrangement(for: disabled, usesAccessibilityText: stacked)
                var withoutVolume = plan
                withoutVolume.volume = .tools
                #expect(original.plan == withoutVolume)
                #expect(original.width == width - plan.volume.compactWidth)
                if !pins.isEmpty { #expect(plan.shortcuts == pins) }
            }
        }
    }

    @Test func compactPreviewUsesTheSameWholeTargetsAboveAndBelowThePicture() throws {
        var prefs = PlayerControlPreferences.standard
        prefs.layout = .compact
        for size: DynamicTypeSize in [.large, .accessibility5] {
            let base = size.isAccessibilitySize ? 760 : 880
            for spare in [59, 60, 163, 164] {
                let width = CGFloat(base + spare)
                let context = try window(width)
                for position: PlayerControlPreferences.Position in [.bottom, .belowPicture] {
                    prefs.position = position
                    let preview = PlayerWindowDockPreview(preferences: prefs, context: context)
                        .frame(width: width).background(VPColor.abyss)
                        .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
                    let image = try #require(ImageRenderer(content: preview).uiImage)
                    #expect(image.size.width == width)
                    if let dir = ProcessInfo.processInfo.environment["VPSTUDIO_DOCK_OUT"] {
                        let name = "capacity-\(position.rawValue)-\(Int(width))-\(size).png"
                        try #require(image.pngData()).write(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
                    }
                }
            }
        }
    }

    @Test func everySelectedShortcutCanFitWithoutStealingTheSeekLane() throws {
        let pins = Shortcut.allCases.filter { $0 != .off && $0 != .automatic }
        let prefs = pinned(pins)
        for position in PlayerControlPreferences.Position.availableCases {
            var moved = prefs
            moved.position = position
            for width in stride(from: CGFloat(696), through: 1440, by: 3) {
                let (deck, plan) = try window(width, hasPicture: true).arrangement(for: moved, usesAccessibilityText: false)
                let lane = deck - plan.toolbarWidth - Policy.transportClusterWidth(includesNext: true)
                    - 2 * (Policy.horizontalPadding + Policy.actionClusterSpacing)
                #expect(plan.showsNextInRow && deck <= width - 40)
                #expect(lane >= Policy.compactTimelineMinimumWidth)
                if width >= 760 { #expect(lane == 188 + min(120, max(0, width - 1300))) }
                if width == 1440 { #expect(plan.shortcuts == pins && plan.showsSpeedInRow) }
            }
        }
    }

    @Test func previewUsesMovieWindowWidthRatherThanTheSettingsPanel() throws {
        var prefs = pinned([.viewing, .versions, .episodes, .window])
        prefs.layout = .compact
        for width: CGFloat in [760, 960, 1120] {
            let context = try window(width)
            for position in PlayerControlPreferences.Position.availableCases {
                prefs.position = position
                for size in [DynamicTypeSize.large, .accessibility5] {
                    let panel = PlayerWindowDockPreview(preferences: prefs, context: context)
                        .padding(12).frame(width: 680).background(VPColor.abyss)
                        .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
                    let image = try #require(ImageRenderer(content: panel).uiImage)
                    #expect(image.size.width == 680)
                    if let dir = ProcessInfo.processInfo.environment["VPSTUDIO_DOCK_OUT"] {
                        let name = "\(position.rawValue)-\(Int(width))-\(size).png"
                        try #require(image.pngData()).write(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
                    }
                }
            }
        }
    }
}
#endif
