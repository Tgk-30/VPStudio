import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@MainActor
@Suite("Live window dock preview", .serialized)
struct LiveDockPreviewTests {
    @Test func automaticPreviewIncludesTheRealMovieAndSeriesActions() throws {
        for series in [false, true] {
            let window = try #require(PlayerDockPreviewContext(size: .init(width: 960, height: 540),
                reservesEpisodeSpace: series, hasNextEpisode: series,
                shortcuts: .init(episodes: series, audio: true, window: .auto)))
            let (width, plan) = window.arrangement(for: .standard, usesAccessibilityText: false)
            let expected = PlayerChromeLayoutPolicy.dockPlan(width: width, reservesNext: series, prefersSpeed: true)
                .addingShortcuts(width: width, episodes: series, audio: true, shape: true)
            #expect(plan == expected)
            #expect(plan.shortcuts == (series ? [.episodes, .audio] : [.audio, .window]))
            #expect(plan.toolbarWidth == 6 * VPSpace.minTapTarget)
        }
    }

    @Test func legacyAndFutureChoicesLeaveUnrelatedControlsAlone() throws {
        var prefs = PlayerControlPreferences.standard
        prefs.skipForwardSeconds = 30
        prefs.hideAfterSeconds = 12
        var json = try #require(JSONSerialization.jsonObject(with: prefs.encoded) as? [String: Any])
        #expect(json["dockShortcutName"] == nil)
        json["dockShortcutName"] = "unrecognized"
        let future = try JSONSerialization.data(withJSONObject: json)
        #expect(PlayerControlPreferences.decode(future) == prefs)
        for choice in PlayerControlPreferences.DockShortcut.allCases {
            prefs.dockShortcut = choice
            let saved = PlayerControlPreferences.decode(prefs.encoded)
            #expect(saved == prefs)
            #expect(PlayerControlPreset.focused.applying(to: saved).dockShortcut == choice)
            #expect(saved.skipForwardSeconds == 30 && saved.hideAfterSeconds == 12)
        }
    }

    @Test func unavailablePinsUseNoSpaceAndDoNotInventActions() throws {
        let window = try #require(PlayerDockPreviewContext(size: .init(width: 960, height: 540),
            reservesEpisodeSpace: false, hasNextEpisode: false,
            shortcuts: .init(episodes: false, audio: false, window: nil)))
        var preferences = PlayerControlPreferences.standard
        for choice in [PlayerControlPreferences.DockShortcut.episodes, .audio, .window, .off, .automatic] {
            preferences.dockShortcut = choice
            let plan = window.arrangement(for: preferences, usesAccessibilityText: false).plan
            #expect(plan.shortcuts.isEmpty)
            #expect(plan.showsInlineVolume && plan.showsSpeedInRow)
            let notice = window.shortcutNotice(for: plan, preferences: preferences)
            #expect((notice == nil) == (choice == .automatic || choice == .off))
        }
    }

    @Test func pinNeverCrowdsPlayNextOrCreatesAnotherRow() throws {
        for layout in PlayerControlPreferences.Layout.allCases {
            var preferences = PlayerControlPreferences.standard
            preferences.layout = layout
            for series in [true, false] {
                for width in stride(from: CGFloat(400), through: 840, by: 2) {
                    let base = PlayerChromeLayoutPolicy.dockPlan(width: width, reservesNext: series,
                        prefersSpeed: true, layout: layout)
                    let minimum = PlayerChromeLayoutPolicy.compactInlineWidth(includesNext: base.showsNextInRow)
                    for choice in PlayerControlPreferences.DockShortcut.allCases where choice != .automatic {
                        preferences.dockShortcut = choice
                        let plan = PlayerChromeLayoutPolicy.dockPlan(width: width, hasEpisodes: series,
                            preferences: preferences, shortcuts: .init(episodes: series, audio: true, window: .auto))
                        #expect(plan.showsNextInRow == base.showsNextInRow)
                        if plan.shortcuts.isEmpty {
                            #expect(plan == base)
                            continue
                        }
                        #expect(plan.shortcuts == [choice] && choice != .off)
                        let rail: CGFloat = layout == .compact && width >= minimum ? 184 + 8 : 0
                        let volume: CGFloat = plan.showsInlineVolume ? 156 + 8 : 0
                        let transport = PlayerChromeLayoutPolicy.transportClusterWidth(includesNext: base.showsNextInRow)
                        let sidebarGap: CGFloat = layout == .comfortable ? 8 : 0
                        #expect(transport + plan.toolbarWidth + 24 + 8 + rail + volume + sidebarGap <= width)
                    }
                }
            }
        }
    }

    #if os(visionOS)
    @Test func aPinnedViewingButtonCanReplaceSpeedButNeverExpandOrPlayNext() throws {
        var preferences = PlayerControlPreferences.decode(Data())
        preferences.dockShortcut = .viewing
        let required = PlayerChromeLayoutPolicy.compactInlineWidth(includesNext: true) + VPSpace.minTapTarget
        for width in [required - 0.5, required, required + 4] {
            let context = try #require(PlayerDockPreviewContext(size: .init(width: width + 40, height: 408),
                reservesEpisodeSpace: true, hasNextEpisode: true))
            let plan = context.arrangement(for: preferences, usesAccessibilityText: false).plan
            #expect(plan.layout == .compact && plan.showsNextInRow && !plan.showsSpeedInRow)
            #expect(plan.showsViewing == (width >= required))
            #expect(plan.toolbarWidth == (width >= required ? 4 : 3) * VPSpace.minTapTarget)
            #expect(context.overflow(for: plan, preferences: preferences) == ["Volume", "Speed"])
            #expect((context.shortcutNotice(for: plan, preferences: preferences) != nil) == (width < required))
        }
        preferences.layout = .compact
        let accessible = try #require(PlayerDockPreviewContext(size: .init(width: 760, height: 408),
            reservesEpisodeSpace: true, hasNextEpisode: true))
        let stacked = accessible.arrangement(for: preferences, usesAccessibilityText: true).plan
        #expect(stacked.showsNextInRow && stacked.showsSpeedInRow && stacked.showsViewing)
    }

    @Test func multipleShortcutsRetainPriorityThroughReopeningAndPresetChanges() throws {
        var prefs = PlayerControlPreferences.standard
        prefs.dockShortcut = .viewing
        prefs.toggleDockShortcut(.versions)
        prefs.toggleDockShortcut(.episodes)
        prefs.toggleDockShortcut(.window)
        let saved = PlayerControlPreferences.decode(prefs.encoded)
        #expect(saved.dockPins == [.viewing, .versions, .episodes, .window])
        #expect(PlayerControlPreset.focused.applying(to: saved).dockPins == saved.dockPins)
        prefs.toggleDockShortcut(.versions)
        prefs.toggleDockShortcut(.viewing)
        #expect(prefs.dockPins == [.episodes, .window])
        prefs.toggleDockShortcut(.episodes)
        prefs.toggleDockShortcut(.window)
        #expect(prefs.dockShortcut == .off && prefs.dockPins.isEmpty)
        prefs.toggleDockShortcut(.audio)
        prefs.toggleDockShortcut(.viewing)
        prefs.toggleDockShortcut(.automatic)
        #expect(prefs.dockShortcut == .automatic && prefs.dockPins.isEmpty)
        #expect(PlayerControlPreferences.decode(prefs.encoded).inactiveDockPins == [.audio, .viewing])
        // Explicit replacement is still a reset, unlike switching modes in the picker.
        prefs.dockShortcut = .automatic
        #expect(prefs == .standard)
        var json = try #require(JSONSerialization.jsonObject(with: saved.encoded) as? [String: Any])
        json["additionalDockShortcutNames"] = ["off", "audio", "unknown", "viewing", "automatic", "audio", "window"]
        let recovered = PlayerControlPreferences.decode(try JSONSerialization.data(withJSONObject: json))
        #expect(recovered.dockPins == [.viewing, .audio, .window])
        #expect(PlayerControlPreferences.decode(recovered.encoded) == recovered)
    }

    @Test func versionsNeedsAnotherAdmittedCopyAndDoesNotDisplaceAutomaticAudioOrNext() {
        let current = StreamInfo(streamURL: URL(fileURLWithPath: "/absent-film.mp4"),
            quality: .hd1080p, codec: .h265, audio: .unknown, source: .webDL, hdr: .hdr10,
            fileName: "Film.mp4", sizeBytes: nil, debridService: "local")
        var other = current
        other.fileName = "Another.mp4"
        other.streamURL = URL(string: "https://example.invalid/another.mp4")!
        typealias Availability = PlayerChromeLayoutPolicy.DockAvailability
        #expect(!Availability.hasAlternative(to: current, in: [current, current], scope: .standard))
        #expect(!Availability.hasAlternative(to: current, in: [current, other], scope: .downloadsOnly))
        #expect(Availability.hasAlternative(to: current, in: [other, current], scope: .standard))
        for series in [true, false] {
            let plan = PlayerChromeLayoutPolicy.dockPlan(width: 840, hasEpisodes: series, preferences: .standard,
                shortcuts: .init(episodes: series, audio: true, window: .auto, versionsAvailable: true))
            #expect(plan.showsNextInRow == series)
            #expect(plan.shortcuts == (series ? [.episodes, .audio] : [.audio, .versions]))
            #expect(plan.showsInlineVolume && plan.showsSpeedInRow)
        }
    }

    @Test func pinsSkipMissingTracksAndReturnInOrderWhenMoreRoomIsAvailable() throws {
        var preferences = PlayerControlPreferences.standard
        for pin in [PlayerControlPreferences.DockShortcut.audio, .viewing, .versions, .episodes, .window] {
            preferences.toggleDockShortcut(pin)
        }
        for (width, height) in [(760, 412), (960, 540)] {
            let window = try #require(PlayerDockPreviewContext(size: .init(width: CGFloat(width), height: CGFloat(height)),
                reservesEpisodeSpace: true, hasNextEpisode: true, mediaTitle: "Harbor House", episodeTitle: "S2 · E6",
                shortcuts: .init(episodes: true, audio: false, window: .auto, versionsAvailable: true)))
            let plan = window.arrangement(for: preferences, usesAccessibilityText: false).plan
            #expect(plan.showsNextInRow)
            #expect(plan.shortcuts == (height == 412 ? [.viewing] : [.viewing, .versions, .episodes, .window]))
            let notice = try #require(window.shortcutNotice(for: plan, preferences: preferences))
            #expect(notice.contains("Audio") && notice.contains("Versions") == (height == 412))
            for large in [false, true] {
                let panel = VStack(alignment: .leading, spacing: 16) {
                    PlayerWindowDockPreview(preferences: preferences, context: window)
                    PlayerDockShortcutPicker(preferences: preferences, onSelect: { _ in Issue.record("Changed a pin") })
                }
                try PlayerDockPresetExperienceTests.saveRender(panel, width: large ? 430 : 680,
                    size: large ? .accessibility5 : .large, name: "pins-\(width)-\(large ? "largest" : "standard")")
            }
        }
    }

    @Test func theSeparateCompactRailNeverTakesTheNextEpisodeSlot() {
        var preferences = PlayerControlPreferences.standard
        preferences.layout = .compact
        func dock(_ width: CGFloat, large: Bool = true) -> PlayerChromeLayoutPolicy.DockPlan {
            PlayerChromeLayoutPolicy.dockPlan(width: width, hasEpisodes: true, preferences: preferences,
                shortcuts: .init(episodes: true, audio: true, window: .auto, versionsAvailable: true),
                usesAccessibilityText: large)
        }
        #expect(!dock(463.5).showsNextInRow)
        #expect(dock(464).showsNextInRow && !dock(464).showsSpeedInRow)
        #expect(dock(524).showsNextInRow && dock(524).showsSpeedInRow)
        #expect(dock(584).shortcuts == [.episodes])
        #expect(dock(644).shortcuts == [.episodes, .audio])
        preferences.toggleDockShortcut(.versions)
        preferences.toggleDockShortcut(.episodes)
        #expect(dock(523.5).showsNextInRow && dock(523.5).shortcuts.isEmpty)
        #expect(dock(524).shortcuts == [.versions] && !dock(524).showsSpeedInRow)
        #expect(dock(584).shortcuts == [.versions, .episodes])
        #expect(dock(644).showsSpeedInRow && dock(644).showsNextInRow)
        #expect(!dock(644).showsInlineVolume && dock(644).layout == .compact)
        #expect(!dock(644, large: false).showsNextInRow && dock(644, large: false).shortcuts.isEmpty)
        preferences.prefersNextInDock = false
        #expect(!dock(584).showsNextInRow && dock(584).showsSpeedInRow)
    }

    @Test func manualPinsRespectEveryWindowThreshold() {
        for layout in PlayerControlPreferences.Layout.allCases {
            var prefs = PlayerControlPreferences.standard
            prefs.layout = layout
            for pin in [PlayerControlPreferences.DockShortcut.versions, .viewing, .audio, .episodes, .window] {
                prefs.toggleDockShortcut(pin)
            }
            for series in [true, false] {
                for large in [true, false] {
                    for width in stride(from: CGFloat(380), through: 840, by: 0.5) {
                        let base = PlayerChromeLayoutPolicy.dockPlan(width: width, hasEpisodes: series, preferences: prefs,
                            usesAccessibilityText: large)
                        let plan = PlayerChromeLayoutPolicy.dockPlan(width: width, hasEpisodes: series, preferences: prefs,
                            shortcuts: .init(episodes: series, audio: true, window: .auto, versionsAvailable: true),
                            usesAccessibilityText: large)
                        let visible = prefs.dockPins.filter { series || $0 != .episodes }
                        let rail = layout == .compact && !large
                            && width >= PlayerChromeLayoutPolicy.compactInlineWidth(includesNext: base.showsNextInRow)
                        let transport = PlayerChromeLayoutPolicy.transportClusterWidth(includesNext: base.showsNextInRow)
                        let available = width - transport - 32 - (rail ? 192 : 0) - (layout == .comfortable ? 8 : 0)
                        let expected = min(visible.count, max(0, Int((available - 180) / 60)))
                        #expect(plan.showsNextInRow == base.showsNextInRow)
                        #expect(plan.shortcuts == Array(visible.prefix(expected)))
                        if !plan.shortcuts.isEmpty {
                            #expect(plan.toolbarWidth + (plan.showsInlineVolume ? 164 : 0) <= available)
                        }
                    }
                }
            }
        }
    }

    @Test func narrowPinLabelsMoveToSeparateRowsRatherThanVerticalLetters() throws {
        var prefs = PlayerControlPreferences.standard
        for pin in [PlayerControlPreferences.DockShortcut.versions, .viewing, .episodes] {
            prefs.toggleDockShortcut(pin)
        }
        let picker = PlayerDockShortcutPicker(preferences: prefs, onSelect: { _ in Issue.record("Changed a pin") })
            .padding(12).frame(width: 340).background(.black)
            .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, .xxxLarge)
        let image = try #require(ImageRenderer(content: picker).cgImage)
        let ctx = try #require(CGContext(data: nil, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = try #require(ctx.data).assumingMemoryBound(to: UInt8.self)
        defer { withExtendedLifetime(ctx) {} }
        // Ignore lettering, but keep the eight-point gaps between pills.
        // The old three-column grid painted two tall slivers instead.
        // A pinned shortcut is the plum selection since batch 77a (journey J48); it was a white
        // pill when this test was written, and the test looked for white (it found no rows from
        // candidate 77 on). Plum over black is redder than it is green; white lettering, the
        // unpinned pills' grey and the backdrop are not.
        var spans: [Int] = []
        var last = -1
        for y in 0..<image.height {
            let bright = (0..<image.width).reduce(0) { count, x in
                let i = (y * image.width + x) * 4
                return count + (Int(bytes[i]) >= 30 && Int(bytes[i]) - Int(bytes[i + 1]) >= 10 ? 1 : 0)
            }
            guard bright >= 65 else { continue }
            if last < 0 || y - last > 6 { spans.append(1) }
            else { spans[spans.count - 1] += y - last }
            last = y
        }
        let selected = spans.filter { $0 > 24 }
        #expect(selected.count == 3)
        #expect(selected.allSatisfy { (54...66).contains($0) })
    }

    @Test func fitAndFreeResizeNeverUseTheExpandGlyph() throws {
        for ratio in AspectRatioSelection.allCases {
            let actions = PlayerChromeLayoutPolicy.DockAvailability(episodes: false, audio: true, window: ratio)
            #expect(actions.windowSymbol != PlayerAppleTheaterPolicy.PrimaryControl.expand.symbol)
            #expect(actions.windowAction == (ratio == .freeform ? "Fit window to video" : "Free Resize"))
            #expect(actions.windowSymbol == (ratio == .freeform ? "aspectratio" : "rectangle.dashed"))
        }
    }

    @Test func shortWindowAndLargeTextShowTheSelectedShortcutAndOverflow() throws {
        let context = try #require(PlayerDockPreviewContext(size: .init(width: 760, height: 412),
            reservesEpisodeSpace: true, hasNextEpisode: true, mediaTitle: "Harbor House", episodeTitle: "S2 · E6"))
        for choice in PlayerControlPreferences.DockShortcut.allCases {
            var preferences = PlayerControlPreferences.decode(Data())
            preferences.dockShortcut = choice
            for large in [true, false] {
                let panel = VStack(alignment: .leading, spacing: 16) {
                    PlayerWindowDockPreview(preferences: preferences, context: context)
                    PlayerDockShortcutPicker(preferences: preferences, onSelect: { _ in Issue.record("Render changed a choice") })
                }
                try PlayerDockPresetExperienceTests.saveRender(panel, width: large ? 430 : 680,
                    size: large ? .accessibility5 : .large, name: "pin-\(choice.id)-\(large ? "largest" : "standard")")
            }
        }
    }
    #endif

    @Test func shortMovieUsesItsOwnCompactPlanAndDoesNotInventNext() throws {
        let window = try #require(PlayerDockPreviewContext(size: CGSize(width: 890, height: 458),
            reservesEpisodeSpace: false, hasNextEpisode: false))
        let preferences = PlayerControlPreferences.standard
        let plan = window.arrangement(for: preferences, usesAccessibilityText: false)
        #expect(plan.plan.layout == .compact && plan.width == 800)
        #expect(!plan.plan.showsNextInRow && plan.plan.showsSpeedInRow && !plan.plan.showsInlineVolume)
        #expect(window.overflow(for: plan.plan, preferences: preferences) == ["Volume"])
        #expect(window.arrangement(for: preferences, usesAccessibilityText: true).plan.layout == .comfortable)
        try render(window, preferences: preferences, size: .large, width: 630, name: "short-movie")
    }

    @Test func pictureFirstShowsNextInTheWideSeriesAndToolsInTheNarrowOne() throws {
        var preferences = PlayerControlPreferences.standard
        preferences.position = .belowPicture
        let wide = try #require(PlayerDockPreviewContext(size: CGSize(width: 1010, height: 570),
            reservesEpisodeSpace: true, hasNextEpisode: true))
        let narrow = try #require(PlayerDockPreviewContext(size: CGSize(width: 470, height: 580),
            reservesEpisodeSpace: true, hasNextEpisode: true))
        let widePlan = wide.arrangement(for: preferences, usesAccessibilityText: false).plan
        let narrowPlan = narrow.arrangement(for: preferences, usesAccessibilityText: true).plan
        #expect(widePlan.showsNextInRow && widePlan.showsInlineVolume && widePlan.showsSpeedInRow)
        #expect(wide.overflow(for: widePlan, preferences: preferences).isEmpty)
        #expect(narrow.overflow(for: narrowPlan, preferences: preferences) == ["Volume", "Speed", "Play Next"])
        try render(wide, preferences: preferences, size: .large, width: 630, name: "wide-series")
        try render(narrow, preferences: preferences, size: .accessibility5, width: 466, name: "narrow-series-largest")
    }

    @Test func wideningAShortSeriesDoesNotMovePlayNextIntoTools() throws {
        var preferences = PlayerControlPreferences.standard
        preferences.position = .belowPicture
        for width: CGFloat in [640, 672, 695, 696, 700, 735, 756, 890] {
            let window = try #require(PlayerDockPreviewContext(size: CGSize(width: width, height: 458),
                reservesEpisodeSpace: true, hasNextEpisode: true))
            let plan = window.arrangement(for: preferences, usesAccessibilityText: false).plan
            #expect(plan.showsNextInRow, "The saved shortcut must stay visible at \(width) points")
            #expect(plan.layout == (width >= 696 ? .compact : .comfortable))
            #expect(!window.overflow(for: plan, preferences: preferences).contains("Play Next"))
            let accessible = window.arrangement(for: preferences, usesAccessibilityText: true).plan
            #expect(accessible.layout == .comfortable && accessible.showsNextInRow)
        }

        let borderline = try #require(PlayerDockPreviewContext(size: CGSize(width: 700, height: 458),
            reservesEpisodeSpace: true, hasNextEpisode: true))
        try render(borderline, preferences: preferences, size: .large, width: 650, name: "short-series-next-standard")
        try render(borderline, preferences: preferences, size: .accessibility5, width: 540, name: "short-series-next-largest")
        preferences.prefersNextInDock = false
        let optedOut = borderline.arrangement(for: preferences, usesAccessibilityText: false).plan
        #expect(optedOut.layout == .compact && !optedOut.showsNextInRow)
        #expect(borderline.overflow(for: optedOut, preferences: preferences).contains("Play Next"))
    }

    @Test func onlyActualEpisodeAndSpeedShortcutsAreListedInTools() throws {
        let window = try #require(PlayerDockPreviewContext(size: CGSize(width: 450, height: 490),
            reservesEpisodeSpace: true, hasNextEpisode: false))
        var preferences = PlayerControlPreferences.focused
        preferences.showsSpeedShortcut = false
        let layout = window.arrangement(for: preferences, usesAccessibilityText: false)
        #expect(window.overflow(for: layout.plan, preferences: preferences) == ["Volume"])
        #expect(PlayerDockPreviewContext(size: .zero, reservesEpisodeSpace: true, hasNextEpisode: true) == nil)
    }

    private func render(_ context: PlayerDockPreviewContext, preferences: PlayerControlPreferences,
                        size: DynamicTypeSize, width: CGFloat, name: String) throws {
        let view = PlayerControlLayoutPanel(preferences: preferences, canUndo: false, onPreset: { _ in }, onUndo: {},
            previewContext: context)
        try PlayerDockPresetExperienceTests.saveRender(view, width: width, size: size, name: name)
    }
}
