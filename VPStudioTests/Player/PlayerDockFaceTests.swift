import SwiftUI
import Testing
@testable import VPStudio

@MainActor @Suite("Window dock control names and picture shortcut")
struct PlayerDockFaceTests {
    @Test func existingLayoutsGainNamesWithoutChangingTheirPlacementOrPins() throws {
        for preset in PlayerControlPreset.allCases {
            var saved = preset.applying(to: .standard)
            saved.toggleDockShortcut(.window)
            let legacy = try #require(JSONSerialization.jsonObject(with: saved.encoded) as? [String: Any])
            #expect(legacy["showsDockLabels"] == nil)
            #expect(PlayerControlPreferences.decode(saved.encoded).prefersDockLabels)
            saved.prefersDockLabels = false
            saved.toggleDockShortcut(.zoom)
            let reopened = PlayerControlPreferences.decode(saved.encoded)
            #expect(reopened == saved && !reopened.prefersDockLabels)
            let changed = PlayerControlPreset.focused.applying(to: reopened)
            #expect(!changed.prefersDockLabels && changed.dockPins == [.window, .zoom])
            #expect(reopened.position == preset.applying(to: .standard).position)
        }
    }

    @Test func zoomIsOptInAndYieldsToNextAndTheSeekLane() {
        let shape = PlayerChromeLayoutPolicy.DockAvailability(episodes: true, audio: false, window: .auto,
                                                              zoomAvailable: true)
        var saved = PlayerControlPreferences.standard
        for layout in PlayerControlPreferences.Layout.allCases {
            saved.layout = layout
            for width in stride(from: CGFloat(400), through: 840, by: 4) {
                func plan(_ available: Bool) -> PlayerChromeLayoutPolicy.DockPlan {
                    var offer = shape
                    offer.zoomAvailable = available
                    return PlayerChromeLayoutPolicy.dockPlan(width: width, hasEpisodes: true, preferences: saved,
                                                            shortcuts: offer)
                }
                saved.dockShortcut = .automatic
                #expect(!plan(true).shortcuts.contains(.zoom))
                saved.dockShortcut = .zoom
                let blocked = plan(false)
                let enabled = plan(true)
                #expect(blocked.shortcuts.isEmpty && blocked.showsNextInRow == enabled.showsNextInRow)
                let minimum = PlayerChromeLayoutPolicy.compactInlineWidth(includesNext: enabled.showsNextInRow)
                if layout == .compact && width >= minimum && width < minimum + VPSpace.minTapTarget {
                    #expect(enabled.shortcuts.isEmpty)
                }
                saved.prefersDockLabels.toggle()
                #expect(plan(true) == enabled)
                if width == 840 { #expect(enabled.shortcuts == [.zoom]) }
            }
        }
        #expect(PlayerControlPreferences.DockShortcut.zoom.symbol != shape.windowSymbol)
    }

    @Test func zoomUsesTheExistingEditorAndOverflowPrecedesTheSettingsList() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let path = root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift")
        let player = try String(contentsOf: path, encoding: .utf8)
        #expect(player.contains("pictureAdjustment(stage, fromDock: true)"))
        #expect(player.contains("pictureAdjustment(stage, fromDock: false)"))
        let start = try #require(player.range(of: "private func pictureAdjustment("))
        let begin = try #require(player.range(of: "windowPicture.begin()", range: start.upperBound..<player.endIndex))
        let checks = player[start.lowerBound..<begin.lowerBound]
        #expect(checks.contains("revision == trackSourceRevision, canAdjustPicture"))
        // The dock's Zoom is refused under a sheet or picker, no longer under one of the dock's
        // own panels (the lead's ruling, 2026-12-23: no press on a dock control is silently
        // ignored); with a panel open it closes the panel and opens the editor. That is
        // checked in the player: theZoomShortcutOpensTheEditorAndClosesAnOpenPanel.
        #expect(checks.contains("transportDockPlan.shortcuts.contains(.zoom), !isModalOverDockPresented"))
        let tools = PlayerToolsMenuPlan(available: [.zoom, .windowFit, .speed]).tools
        #expect(tools.firstIndex(of: .zoom)! < tools.firstIndex(of: .settings)!)
        #expect(tools.firstIndex(of: .speed)! < tools.firstIndex(of: .customize)!)
    }

    #if os(visionOS)
    @Observable final class DockState {
        var isShown = false
        var chapters = true
        var source = UUID()
        var row: PlayerDockRowHold?
        var next: PlayerDockRowHold {
            .init(key: .init(source: .init(sourceID: "cut", sourceRevision: source, episodeID: nil, scope: .standard),
                             pins: [.chapters], first: .chapters),
                  slots: .init(episodes: false, audio: false, window: nil, chaptersAvailable: chapters))
        }
    }

    private struct HeldDock: View {
        @Bindable var state: DockState
        var body: some View {
            Text("dock").modifier(PlayerDockRowHolder(isShown: state.isShown, next: state.next, held: $state.row))
        }
    }

    /// The row a dock appeared with stays while it is shown, whatever becomes ready or falls
    /// away. It is taken again after the dock has gone, or at once for another source.
    @Test func aShownDockKeepsItsRowUntilItIsBuiltAgain() async throws {
        let state = DockState()
        let host = SwiftUIViewDiagnosticHost.LiveHost(HeldDock(state: state), width: 300, height: 100)
        defer { host.close() }
        func holds(_ chapters: Bool) async -> Bool {
            await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(3)) { state.row?.slots.chaptersAvailable == chapters }
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(state.row == nil, "a dock that was never shown holds no row")
        state.isShown = true
        #expect(await holds(true))
        state.chapters = false
        try await Task.sleep(for: .milliseconds(900))
        #expect(state.row?.slots.chaptersAvailable == true, "the row changed while the dock was shown")
        state.isShown = false
        try await Task.sleep(for: .milliseconds(100))
        #expect(state.row?.slots.chaptersAvailable == true, "the row changed as the dock was fading")
        #expect(await holds(false), "the next dock would still keep the place")
        state.isShown = true
        try await Task.sleep(for: .milliseconds(200))
        state.chapters = true
        try await Task.sleep(for: .milliseconds(300))
        #expect(state.row?.slots.chaptersAvailable == false, "a control was put into a shown dock")
        state.source = UUID()
        #expect(await holds(true), "another source did not get its own row")
    }

    @Test func namesDistinguishExpandFromItsOptionsAndCancellation() {
        typealias State = PlayerAppleTheaterPolicy.PrimaryControl
        #expect(State.expand.dockTitle == "Expand")
        // Journey J31: the face says "Expand" (the ellipsis was cut off); the label tells them apart.
        #expect(State.viewingOptions.dockTitle == "Expand")
        #expect(State.viewingOptions.title == "Expand view options" && State.expand.title == "Expand view")
        #expect(State.cancelExpansion.dockTitle == "Cancel")
        #expect(State.opening.dockTitle == "Opening")
    }

    // A standalone ImageRenderer has no UIKit switch host. Keep the label
    // identical so a change in the switch itself can't pass the preview check.
    private struct LabelOnlyToggle: ToggleStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
        }
    }

    @Test func namesPreferenceUpdatesThePreviewAndKeepsItsLayout() throws {
        func render(_ names: Bool, size: DynamicTypeSize) throws -> UIImage {
            var preferences = PlayerControlPreferences.standard
            preferences.prefersDockLabels = names
            preferences.toggleDockShortcut(.zoom)
            let panel = PlayerControlLayoutPanel(preferences: preferences, canUndo: false,
                onPreset: { _ in }, onUndo: {}, onShortcut: { _ in }, showsLabels: .constant(names))
                .toggleStyle(LabelOnlyToggle())
                .padding(12).frame(width: 680).background(VPColor.abyss)
                .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
            let image = try #require(ImageRenderer(content: panel).uiImage)
            if let out = ProcessInfo.processInfo.environment["VPSTUDIO_DOCK_OUT"] {
                let url = URL(fileURLWithPath: out).appending(path: "panel-\(size)-\(names).png")
                try #require(image.pngData()).write(to: url)
            }
            return image
        }
        for size in [DynamicTypeSize.large, .accessibility5] {
            let named = try render(true, size: size)
            let icons = try render(false, size: size)
            #expect(named.size == icons.size && named.size.width == 680)
            #expect((named.pngData() == icons.pngData()) == size.isAccessibilitySize)
        }
    }

    @Test func labelsAndSelectedStatesChangePixelsButNotTargetsOrDeckHeight() throws {
        func render(_ labels: Bool, active: Bool, size: DynamicTypeSize, compact: Bool) throws -> UIImage {
            let plan = PlayerChromeLayoutPolicy.DockPlan(showsNextInRow: false, showsSpeedInRow: true,
                showsInlineVolume: false, layout: compact ? .compact : .comfortable, shortcuts: compact ? [] : [.zoom])
            let timeline = PlayerTimelineStrip(readout: .init(displayTime: 1034, duration: 3801)) {
                Capsule().fill(.white.opacity(0.35)).frame(height: 5)
                    .frame(height: PlayerCinematicChromePolicy.progressHitHeight)
            }
            let transport = HStack(spacing: PlayerChromeLayoutPolicy.transportButtonSpacing) {
                ForEach(["gobackward.10", "play.fill", "goforward.10"], id: \.self) { icon in
                    Image(systemName: icon).frame(width: VPSpace.minTapTarget, height: VPSpace.minTapTarget)
                }
            }
            let toolbar = HStack(spacing: 0) {
                PlayerDockToolFace(symbol: active ? "captions.bubble.fill" : "captions.bubble",
                                   title: "Subtitles", active: active)
                PlayerDockToolFace(symbol: "speedometer", title: "Speed", rate: active ? Float(1.25) : 1)
                PlayerDockToolFace(symbol: "ellipsis", title: "Player Tools")
                PlayerDockToolFace(symbol: "arrow.up.left.and.arrow.down.right", title: "Expand", prominent: true)
            }
            let pin = PlayerDockToolFace(symbol: "crop", title: "Zoom")
            let deck = PlayerTransportDeck(plan: plan, timeline: AnyView(timeline), transport: AnyView(transport),
                toolbar: AnyView(toolbar), shortcuts: compact ? nil : AnyView(pin), showsLabels: labels)
                .frame(width: compact ? 680 : 840).background(Color.black)
                .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
            return try #require(ImageRenderer(content: deck).uiImage)
        }
        for compact in [false, true] {
            for size in [DynamicTypeSize.large, .xxxLarge, .accessibility5] {
                let names = try render(true, active: false, size: size, compact: compact)
                let icons = try render(false, active: false, size: size, compact: compact)
                let active = try render(true, active: true, size: size, compact: compact)
                #expect(names.size == icons.size && names.size == active.size)
                #expect((names.pngData() == icons.pngData()) == size.isAccessibilitySize)
                #expect(names.pngData() != active.pngData())
                if let out = ProcessInfo.processInfo.environment["VPSTUDIO_DOCK_OUT"] {
                    let folder = URL(fileURLWithPath: out)
                    let layout = compact ? "compact" : "wide"
                    for (state, image) in [("names", names), ("icons", icons), ("active", active)] {
                        try #require(image.pngData()).write(to: folder.appending(path: "\(layout)-\(size)-\(state).png"))
                    }
                }
            }
        }
    }

    /// Red, green, blue and alpha at one point of an image.
    private func pixel(_ image: UIImage, _ x: CGFloat, _ y: CGFloat) throws -> [UInt8] {
        let source = try #require(image.cgImage)
        let at = CGRect(x: x * image.scale, y: y * image.scale, width: 1, height: 1)
        let sample = try #require(source.cropping(to: at))
        var value = [UInt8](repeating: 0, count: 4)
        try value.withUnsafeMutableBytes { buffer in
            let context = try #require(CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return value
    }

    /// The largest text sizes drop the dock's captions, and the glyphs used to stay at their
    /// standard size: the dock was the smallest thing on the screen (`player-film-below-ax5-playing`).
    @Test func theLargestTextSizesDrawLargerDockGlyphsInTheSameTarget() throws {
        /// How many pixels of a 60 pt face are lit.
        func ink(_ face: PlayerDockToolFace, _ size: DynamicTypeSize) throws -> Int {
            let renderer = ImageRenderer(content: face.background(Color.black)
                .environment(\.dynamicTypeSize, size).environment(\.playerDockShowsLabels, false))
            renderer.scale = 1
            let image = try #require(renderer.uiImage)
            #expect(image.size == CGSize(width: VPSpace.minTapTarget, height: VPSpace.minTapTarget))
            var lit = 0
            for x in 0..<60 { for y in 0..<60 where try pixel(image, CGFloat(x), CGFloat(y))[0] > 96 { lit += 1 } }
            return lit
        }
        for face in [PlayerDockToolFace(symbol: "list.bullet.rectangle", title: "Chapters"),
                     PlayerDockToolFace(symbol: "speedometer", title: "Speed", rate: 1)] {
            let standard = try ink(face, .large), largest = try ink(face, .accessibility5)
            print("DOCK_GLYPH_INK \(face.title) standard=\(standard) largest=\(largest)")
            #expect(standard > 0 && Double(largest) > Double(standard) * 1.2)
        }
    }

    /// A panel page hides the film completely, in every theme and in a light window too: Daybreak's
    /// colours are light there, and the panel's text is white.
    @Test func aPanelPageCoversTheFilmAndStaysDarkInEveryTheme() throws {
        for theme in VPInterfaceTheme.allCases {
            let image = try VPColor.$themeOverride.withValue(theme) {
                let renderer = ImageRenderer(content: Color.clear.frame(width: 80, height: 60).playerPanelPage()
                    .background(Color.yellow).environment(\.colorScheme, .light))
                renderer.scale = 1
                return try #require(renderer.uiImage)
            }
            let value = try pixel(image, 40, 30)
            #expect(value[3] == 255 && value.prefix(3).allSatisfy { $0 < 48 }, "\(theme): \(value)")
        }
    }

    /// Every page of a player panel is one list: its rows are there, and a page longer than the
    /// panel scrolls instead of being cut.
    @Test(.timeLimit(.minutes(1))) func aPanelPagesListShowsItsRowsAndScrolls() async throws {
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            PlayerPanelList { ForEach(0..<40, id: \.self) { Text("Row \($0)") } }.playerPanelPage()
        }, width: 420, height: 320)
        defer { host.close() }
        func scrollViews(_ view: UIView) -> [UIScrollView] {
            (view as? UIScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews)
        }
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            scrollViews(host.rootView).contains { $0.contentSize.height > $0.bounds.height * 2 }
        }, "the page does not scroll: \(scrollViews(host.rootView).map(\.contentSize))")
        #expect(host.accessibleText().contains("Row 0") && !host.accessibleText().contains("Row 39"))
        let list = try #require(scrollViews(host.rootView).first { $0.contentSize.height > $0.bounds.height * 2 })
        // Rows are made as they are reached, and the content's height is settled on the way.
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            list.setContentOffset(CGPoint(x: 0, y: list.contentSize.height - list.bounds.height + list.adjustedContentInset.bottom),
                                  animated: false)
            return host.accessibleText().contains("Row 39")
        }, "the last row is out of reach: \(host.accessibleText())")
    }
    #endif
}
