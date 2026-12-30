#if os(visionOS)
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

@Suite("Immersive Room Tools")
@MainActor
struct ImmersiveRoomToolsTests {
    @Test func renderDetachedRoomDeckWithDirectExpansion() throws {
        let engine = VPPlayerEngine()
        engine.currentTitle = "The Long Way Home"
        engine.currentTime = 80
        engine.duration = 450
        engine.playbackState = .playing
        engine.subtitlesEnabled = true
        engine.playbackRate = 1.25
        engine.immersiveExpansionControl = .init(
            context: .init(sourceRevision: engine.immersiveTimelineRevision,
                room: .cinemaEnvironment, assetID: nil, roomRevision: 1),
            action: .expand, feedback: nil
        )
        for (name, size) in textSizes {
            let screen = ImmersivePlayerControlsView(showsScreenSizeControl: false,
                showsCinemaSeatControl: true, hideRoomControls: {})
                .environment(engine)
            try render(screen, named: "deck-compact-\(name)", size: size, width: 520)
            let wide = ImmersivePlayerControlsView(showsScreenSizeControl: false,
                showsCinemaSeatControl: true, hideRoomControls: {}, usesWideCinemaDeck: true)
                .environment(engine)
            try render(wide, named: "deck-wide-\(name)", size: size, width: 760)
        }
        #expect(engine.currentTime == 80 && !engine.isPlaying)
    }

    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func unavailableExpansionUsesOneLineAndKeepsItsExplanation(size: DynamicTypeSize) async throws {
        let engine = VPPlayerEngine()
        engine.immersiveExpansionControl = .init(
            context: .init(sourceRevision: engine.immersiveTimelineRevision,
                room: .cinemaEnvironment, assetID: nil, roomRevision: 1),
            action: .windowOnly, feedback: nil
        )
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            ImmersivePlayerControlsView(showsScreenSizeControl: false, hideRoomControls: {})
                .environment(engine).environment(\.dynamicTypeSize, size), width: 760, height: 760)
        defer { host.close() }
        let ready = await SwiftUIViewDiagnosticHost.waitUntil {
            host.accessibleText().contains("To expand, choose another source.")
        }
        try #require(ready)
        let elements = SwiftUIViewDiagnosticHost.elements(host.rootView)
        let note = try #require(elements.first { $0.accessibilityLabel == "To expand, choose another source." })
        let button = try #require(elements.first { $0.accessibilityLabel == "This source can’t expand" && $0.accessibilityTraits.contains(.button) })
        #expect(button.accessibilityTraits.contains(.notEnabled))
        #expect(button.accessibilityHint?.contains("movie window") == true)
        #expect(note.accessibilityFrame.height > 0 && note.accessibilityFrame.height < 44)
    }

    #if !VPSTUDIO_ROOM_TOOLS_BASELINE
    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func screenControlsStayInTheRoomAndReturnToTools(size: DynamicTypeSize) async throws {
        let picture = PlayerPicturePresentation()
        let room = try #require(RoomScreenPreferences.Room(type: .customEnvironment, assetID: UUID().uuidString))
        picture.screen.activate(room)
        var dismissed = false
        let panel = ImmersiveRoomToolsPanel(showsScreenSizeControl: true, showsCinemaSeatControl: false,
            rateLabel: "1×", picture: picture, onBack: { dismissed = true }, onSelect: { _ in })
        let host = SwiftUIViewDiagnosticHost.LiveHost(panel.environment(\.dynamicTypeSize, size),
            width: 464, height: 620)
        defer { host.close() }
        let ready = await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains("Cycle Screen Size") }
        try #require(ready)
        let screen = try #require(SwiftUIViewDiagnosticHost.elements(host.rootView).first {
            $0.accessibilityLabel == "Screen" && $0.accessibilityTraits.contains(.button)
        })
        #expect(screen.accessibilityFrame.height >= 60)
        try #require(host.activate("Screen"))
        let editing = await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains { $0.hasPrefix("Distance") } }
        try #require(editing)
        let sliders = SwiftUIViewDiagnosticHost.elements(host.rootView).filter {
            $0.accessibilityTraits.contains(.adjustable)
        }
        let defaults = [("Size", "100%"), ("Distance", "0%"), ("Height", "0%"), ("Tilt", "0°"), ("Curve", "0°")]
        for (label, value) in defaults {
            let matching = sliders.filter { $0.accessibilityLabel == label }
            #expect(matching.count == 1, "\(sliders.compactMap { $0.accessibilityLabel })")
            #expect(matching.first?.accessibilityValue == value)
        }
        try #require(host.activate("Back to Room Tools"))
        let returned = await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains("Change Environment") }
        #expect(returned && !dismissed)
        picture.screen.activate(nil)
        let cleared = await SwiftUIViewDiagnosticHost.waitUntil {
            !SwiftUIViewDiagnosticHost.elements(host.rootView).contains { $0.accessibilityLabel == "Screen" }
        }
        #expect(cleared)
    }

    @Test func toolsRespectRoomCapabilitiesAndKeepExistingActions() {
        typealias Action = ImmersiveRoomToolsPanel.Action
        let cinema = Action.available(screenSize: false, cinemaSeats: true)
        let imported = Action.available(screenSize: true, cinemaSeats: false)
        #expect(cinema == [.about, .speed, .cinemaSeats, .environment])
        #expect(imported == [.about, .speed, .screenSize, .environment])
        #expect(Action.available(screenSize: false, cinemaSeats: false) == [.about, .speed, .environment])
        #expect(cinema.map(\.notification) == [.immersiveControlShowAbout, .immersiveControlChooseSpeed,
            .immersiveControlChooseCinemaSeat, .immersiveControlRequestEnvironmentSwitch])
        #expect(imported[2].notification == .immersiveControlCycleScreenSize)
    }

    @MainActor private final class Posts {
        var expand: [ImmersiveExpansionControl.Request] = []
        var dismiss = 0
    }

    /// Was directExpandAndExitStayOnTheDeckAndToolsCheckOwnership: Expand and Exit are on the room
    /// deck itself; Expand asks for this source's expansion, Exit asks to leave the room. Room Tools
    /// opens the engine's tools for the current source only, and its Back closes them again.
    @Test func expandAndExitStayOnTheDeckAndRoomToolsOpenOnlyForTheCurrentSource() async throws {
        let engine = VPPlayerEngine()
        engine.currentTitle = "The Long Way Home"
        engine.currentTime = 80
        engine.duration = 450
        let context = ImmersiveExpansionControl.Context(sourceRevision: engine.immersiveTimelineRevision,
            room: .cinemaEnvironment, assetID: nil, roomRevision: 1)
        engine.immersiveExpansionControl = .init(context: context, action: .expand, feedback: nil)
        let posts = Posts()
        let center = NotificationCenter.default
        let expandObserver = center.addObserver(forName: .immersiveControlExpandPlayer, object: nil, queue: .main) { note in
            guard let request = note.object as? ImmersiveExpansionControl.Request else { return }
            MainActor.assumeIsolated { posts.expand.append(request) }
        }
        let dismissObserver = center.addObserver(forName: .immersiveControlDismiss, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { posts.dismiss += 1 }
        }
        defer { center.removeObserver(expandObserver); center.removeObserver(dismissObserver) }
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            ImmersivePlayerControlsView(showsScreenSizeControl: false, hideRoomControls: {})
                .environment(engine), width: 760, height: 760)
        defer { host.close() }
        func button(_ label: String) -> NSObject? {
            SwiftUIViewDiagnosticHost.elements(host.rootView).first {
                $0.accessibilityLabel == label && $0.accessibilityTraits.contains(.button)
                    && !$0.accessibilityTraits.contains(.notEnabled)
            }
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil {
            button("Expand Player") != nil && button("Exit immersive space") != nil && button("Room Tools") != nil
        }, "the deck lacks Expand, Exit or Room Tools: \(host.accessibleText())")

        try #require(button("Expand Player")?.accessibilityActivate() == true)
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { posts.expand.count == 1 })
        #expect(posts.expand.first == ImmersiveExpansionControl.Request(context: context, action: .expand))
        try #require(button("Exit immersive space")?.accessibilityActivate() == true)
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { posts.dismiss == 1 })

        // Room Tools opens for the current source, and Back closes exactly those tools.
        try #require(button("Room Tools")?.accessibilityActivate() == true)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil {
            engine.immersiveRoomToolsID != nil && button("Back to playback controls") != nil
        }, "Room Tools did not open: \(host.accessibleText())")
        try #require(button("Back to playback controls")?.accessibilityActivate() == true)
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { engine.immersiveRoomToolsID == nil && button("Room Tools") != nil })

        // Tools still open when the deck goes away are closed with it.
        try #require(button("Room Tools")?.accessibilityActivate() == true)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { engine.immersiveRoomToolsID != nil })
        host.close()
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { engine.immersiveRoomToolsID == nil },
                "tools stayed open after the deck went away")

        // Tools opened for an earlier source are refused, and closing someone else's tools does nothing.
        #expect(engine.openImmersiveRoomTools(source: UUID()) == nil)
        let open = try #require(engine.openImmersiveRoomTools(source: engine.immersiveTimelineRevision))
        #expect(!engine.closeImmersiveRoomTools(UUID()) && engine.immersiveRoomToolsID == open)
        #expect(engine.closeImmersiveRoomTools(open))
    }

    @Test func currentRoomToolsHoldAutoHideAndOldPresentationsCannotDismissThem() throws {
        let engine = VPPlayerEngine()
        let source = engine.immersiveTimelineRevision
        #expect(!engine.hasOpenImmersiveControlPanel)
        let first = try #require(engine.openImmersiveRoomTools(source: source))
        #expect(!ImmersiveControlsPolicy.shouldAutoDismissControls(
            isVoiceOverRunning: false, isChoosingTrack: engine.hasOpenImmersiveControlPanel))
        let replacement = try #require(engine.openImmersiveRoomTools(source: source))
        #expect(!engine.closeImmersiveRoomTools(first))
        #expect(engine.immersiveRoomToolsID == replacement)
        #expect(engine.closeImmersiveRoomTools(replacement))
        #expect(ImmersiveControlsPolicy.shouldAutoDismissControls(
            isVoiceOverRunning: false, isChoosingTrack: engine.hasOpenImmersiveControlPanel))
        let beforeSwitch = try #require(engine.openImmersiveRoomTools(source: source))
        engine.invalidateImmersiveTimeline()
        #expect(!engine.hasOpenImmersiveControlPanel && !engine.closeImmersiveRoomTools(beforeSwitch))
        #expect(engine.openImmersiveRoomTools(source: source) == nil)
        engine.immersiveTrackPicker.showSpeed(currentRate: 1.25, ownsInventory: { true }, onSelect: { _ in })
        #expect(engine.hasOpenImmersiveControlPanel)
        #expect(engine.openImmersiveRoomTools(source: engine.immersiveTimelineRevision) == nil)
    }

    @Test func renderRoomToolsWithCurrentSpeedAndRoomSpecificControls() throws {
        for (name, size) in textSizes {
            for cinema in [true, false] {
                try render(ImmersiveRoomToolsPanel(showsScreenSizeControl: !cinema,
                    showsCinemaSeatControl: cinema, rateLabel: "1.25×", onBack: {}, onSelect: { _ in })
                    .padding(.horizontal, 28).padding(.vertical, 18),
                    named: cinema ? "tools-cinema-\(name)" : "tools-imported-\(name)", size: size, width: 520)
            }
        }
    }
    #endif

    private var textSizes: [(String, DynamicTypeSize)] { [("standard", .large), ("largest", .accessibility5)] }

    private func render<Content: View>(_ content: Content, named name: String,
                                      size: DynamicTypeSize, width: CGFloat) throws {
        let renderer = ImageRenderer(content: content
            .environment(\.dynamicTypeSize, size)
            .environment(\.colorScheme, .dark)
            .frame(width: width)
            .background(Color(white: 0.12)))
        renderer.scale = 2
        let image = try #require(renderer.uiImage)
        #expect(image.size.width == width && image.size.height > 100)
        if let path = ProcessInfo.processInfo.environment["VPSTUDIO_ROOM_TOOLS_RENDER_OUTPUT"] {
            try #require(image.pngData()).write(to: URL(fileURLWithPath: path).appendingPathComponent(name + ".png"))
        }
    }
}
#endif
