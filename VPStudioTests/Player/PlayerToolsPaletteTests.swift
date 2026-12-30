#if os(visionOS)
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

@MainActor @Suite("Player Tools palette")
struct PlayerToolsPaletteTests {
    typealias Plan = PlayerToolsMenuPlan
    typealias Tool = PlayerToolsMenuPlan.Tool

    @Test func frameEffectsRequireAnUnambiguousFlatSource() {
        func eligible(_ format: PlayerPictureFormat?) -> Bool { PlayerView.supportsFrameEffects(format) }
        #expect(!eligible(nil))
        var flat = PlayerPictureFormat(name: "Test.mkv", container: nil, stereo: nil, baseView: false)
        #expect(eligible(flat))
        flat.projectionChoice = .half
        #expect(!eligible(flat))
        flat.projectionChoice = .flat
        flat.eyeChoice = .overUnder
        #expect(!eligible(flat))
        var sphere = PlayerPictureFormat(name: "Test.mkv", container: .full, stereo: nil, baseView: false)
        sphere.projectionChoice = .flat
        #expect(!eligible(sphere))
        #expect(!eligible(.init(name: "Test.mkv", container: nil, stereo: nil, baseView: true)))
    }

    @Test func repeatAndFrameStepHaveOneHomeInPlayback() {
        let plan = Plan(available: [.repeatAndStep, .speed, .jump])
        #expect(plan.sections.first?.group == .playback)
        #expect(plan.sections.first?.tools == [.audio, .speed, .repeatAndStep, .jump])
        #expect(Tool.repeatAndStep.opensPage)
        #expect(!Plan(available: []).tools.contains(.repeatAndStep))
    }

    private struct TransportPage: View {
        let engine: VPPlayerEngine

        var body: some View {
            let paused = !engine.isPlaybackRequested
            List {
                PlayerRepeatAndStepRows(paused: paused,
                    repeatControls: PlayerRepeatControls(engine: engine, episode: nil, available: true) {},
                    frameControls: PlayerFrameControls(engine: engine, session: nil, player: nil,
                        episode: nil, available: paused, seek: { _ in Issue.record("Unexpected seek") }))
            }
        }
    }

    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func stepOrderFollowsEntryButNotLaterPlayOrPause(size: DynamicTypeSize) async throws {
        for pausedAtEntry in [true, false] {
            let engine = VPPlayerEngine()
            engine.duration = 90
            engine.isPlaybackRequested = !pausedAtEntry
            let page = TransportPage(engine: engine).environment(\.dynamicTypeSize, size)
            let host = SwiftUIViewDiagnosticHost.LiveHost(page, width: 520, height: 1_300)
            defer { host.close() }
            for paused in [pausedAtEntry, !pausedAtEntry] {
                engine.isPlaybackRequested = !paused
                let explanation = paused ? "Wait for the video to finish loading." : "Pause the video to move one frame."
                let settled = await SwiftUIViewDiagnosticHost.waitUntil {
                    host.accessibleText().contains(explanation)
                }
                try #require(settled, "\(host.accessibleText())")
                let elements = SwiftUIViewDiagnosticHost.elements(host.rootView)
                func frame(_ label: String) throws -> CGRect {
                    let buttons = elements.filter {
                        $0.accessibilityLabel == label && $0.accessibilityTraits.contains(.button)
                    }
                    try #require(buttons.count == 1, "\(label): \(buttons.count)")
                    return try #require(buttons.first?.accessibilityFrame)
                }
                let previous = try frame("Previous Frame")
                let next = try frame("Next Frame")
                let mark = try frame("Mark A")
                #expect(previous.height >= 60 && next.height >= 60)
                #expect(previous.maxY <= next.minY)
                #expect(pausedAtEntry ? next.maxY <= mark.minY : mark.maxY <= previous.minY)
            }
        }
    }

    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func systemStepRequiresAnExplicitStartAndDoesNotQueueDirections(size: DynamicTypeSize) async throws {
        var starts = 0
        let prompt = PlayerFrameStepSetup(preparing: false, error: "No decoded picture is available.") {
            starts += 1
        }.environment(\.dynamicTypeSize, size)
        let setup = SwiftUIViewDiagnosticHost.LiveHost(prompt, width: 440, height: 900)
        defer { setup.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil {
            setup.accessibleText().contains("No decoded picture is available.")
        })
        let elements = SwiftUIViewDiagnosticHost.elements(setup.rootView)
        let warning = try #require(elements.first { $0.accessibilityLabel?.hasPrefix("The picture may move back") == true })
        let button = try #require(elements.first { $0.accessibilityLabel == "Start Frame Step" })
        #expect(warning.accessibilityFrame.maxY <= button.accessibilityFrame.minY)
        #expect(button.accessibilityFrame.height >= 60)
        #expect(starts == 0)
        try #require(button.accessibilityActivate())
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { starts == 1 })

        let engine = VPPlayerEngine()
        engine.duration = 120
        let request = engine.transportTools.beginSystemFrameStep()
        let controls = PlayerFrameControls(engine: engine, session: nil, player: nil, episode: nil,
            available: true, usesNativePlayerSurface: true, seek: { _ in Issue.record("Unexpected seek") })
        let host = SwiftUIViewDiagnosticHost.LiveHost(controls.environment(\.dynamicTypeSize, size),
                                                      width: 440, height: 1_100)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil {
            host.accessibleText().contains { $0.contains("Lining up the picture") }
        }, "\(host.accessibleText())")
        #expect(!host.accessibleText().contains("Start Frame Step"))
        for title in ["Previous Frame", "Next Frame"] {
            let action = try #require(SwiftUIViewDiagnosticHost.elements(host.rootView).first {
                $0.accessibilityLabel == title && $0.accessibilityTraits.contains(.button)
            })
            #expect(action.accessibilityTraits.contains(.notEnabled))
            #expect(action.accessibilityFrame.height >= 60)
        }
        #expect(engine.transportTools.systemFrameRequest == request)
        #expect(starts == 1)
    }

    private struct ToolsAnchor: View {
        @State private var showing = false

        var body: some View {
            PlayerBoundMenu(isPresented: $showing, title: "Player Tools") {
                Text("Tools content")
            } label: {
                Text("Player Tools").frame(minWidth: 60, minHeight: 60)
            }
        }
    }

    @Test func onePressDuringToolsDismissalReopensExactlyOnce() async throws {
        let host = SwiftUIViewDiagnosticHost.LiveHost(ToolsAnchor())
        defer { host.close() }
        let presenter = try #require(host.rootView.window?.rootViewController)
        // The bar's own element and the app's button inside it are both listed; the one that
        // takes the press is found by pressing (the button is the app's own since U31).
        func closeButtons() -> [NSObject] {
            guard let panel = presenter.presentedViewController, !panel.isBeingPresented,
                  !panel.isBeingDismissed, panel.transitionCoordinator == nil,
                  let view = panel.viewIfLoaded, host.presentedText().contains("Tools content") else { return [] }
            return SwiftUIViewDiagnosticHost.elements(view).filter {
                $0.accessibilityLabel == PlayerCinematicChromePolicy.closeMenuTitle &&
                    $0.accessibilityTraits.contains(.button) && !$0.accessibilityTraits.contains(.notEnabled)
            }
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains("Player Tools") })
        let button = try #require(SwiftUIViewDiagnosticHost.elements(host.rootView).first {
            $0.accessibilityLabel == "Player Tools" && $0.accessibilityTraits.contains(.button)
        })
        try #require(button.accessibilityActivate())
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { !closeButtons().isEmpty })
        let old = try #require(presenter.presentedViewController)
        try #require(closeButtons().contains { $0.accessibilityActivate() }, "Close Menu takes no press")
        try #require(await SwiftUIViewDiagnosticHost.waitUntil {
            old.isBeingDismissed || old.transitionCoordinator != nil
        })
        try #require(button.accessibilityActivate())
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
            presenter.presentedViewController !== old && !closeButtons().isEmpty
        }, "\(host.presentedText())")
        try #require(closeButtons().contains { $0.accessibilityActivate() }, "Close Menu takes no press")
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
            presenter.presentedViewController == nil && presenter.transitionCoordinator == nil
        })
    }

    @Test func aStoppedClockAtTheRepeatBoundaryIsNotAPauseRequest() {
        func atEnd(_ time: Double, repeats: Bool = true, requested: Bool = true, seeking: Bool = false) -> Bool {
            PlayerView.awaitingRepeatEnd(repeats: repeats, requested: requested, seeking: seeking, time: time, end: 90)
        }
        #expect(atEnd(90))
        #expect(!atEnd(90, requested: false))
        #expect(!atEnd(90, seeking: true))
        #expect(!atEnd(90, repeats: false))
        #expect(!atEnd(89.9))
        #expect(!atEnd(.infinity))
    }

    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func repeatMarksAreSpokenOnTheEpisodeClock(size: DynamicTypeSize) async throws {
        let engine = VPPlayerEngine()
        engine.duration = 180
        engine.currentTime = 63
        let controls = VStack {
            PlayerProgressScrubberView(engine: engine, isScrubbing: .constant(false), scrubTime: .constant(0),
                sourceRevision: UUID(), ownsSource: { true }, motionAnimationsEnabled: false,
                seekInterval: 10, seekPreviewImage: nil, onScrubBegin: {}, onPreviewRequest: { _ in },
                onSeek: { _ in Issue.record("Marking an endpoint must not seek") },
                onScrubEnd: {}, episodeInterval: 60..<120)
            PlayerRepeatControls(engine: engine, episode: 60..<120, available: true) {}
        }.environment(\.dynamicTypeSize, size)
        let host = SwiftUIViewDiagnosticHost.LiveHost(controls, width: 420, height: 950)
        defer { host.close() }
        let appeared = await SwiftUIViewDiagnosticHost.waitUntil {
            host.accessibleText().contains { $0.hasPrefix("Mark A") }
        }
        try #require(appeared)
        try #require(host.activate("Mark A"))
        let a = "A \(TimeInterval(3).formattedDuration)"
        let b = "B \(TimeInterval(9).formattedDuration)"
        // The instruction starts with “Mark B” too. Wait for the actual
        // button to re-enable after the clock advances, not just a rail redraw.
        func markB() -> NSObject? {
            SwiftUIViewDiagnosticHost.elements(host.rootView).first {
                $0.accessibilityLabel == "Mark B" && $0.accessibilityTraits.contains(.button)
            }
        }
        let marked = await SwiftUIViewDiagnosticHost.waitUntil {
            host.accessibleText().contains { $0.contains(", " + a) }
                && markB()?.accessibilityTraits.contains(.notEnabled) == true
        }
        try #require(marked, "\(host.accessibleText())")
        engine.currentTime = 69
        let enabled = await SwiftUIViewDiagnosticHost.waitUntil {
            markB()?.accessibilityTraits.contains(.notEnabled) == false
        }
        try #require(enabled, "\(host.accessibleText())")
        let button = try #require(markB())
        try #require(button.accessibilityActivate())
        let repeated = await SwiftUIViewDiagnosticHost.waitUntil {
            host.accessibleText().contains { $0.contains(", " + a + ", " + b) }
        }
        #expect(repeated, "\(host.accessibleText())")
        #expect(engine.transportTools.bookmark(engine.currentTime - 1) == 69)
        try #require(host.activate("Clear A"))
        let cleared = await SwiftUIViewDiagnosticHost.waitUntil {
            !host.accessibleText().contains { $0.contains(", " + a) }
        }
        #expect(cleared)
        #expect(engine.transportTools.mode == .off)
    }

    @Test(arguments: [false, true])
    func closingInsideAPassageSavesTheSamePointToBothHistories(looping: Bool) throws {
        let engine = VPPlayerEngine()
        engine.duration = 180
        let tools = engine.transportTools
        if looping {
            tools.markA(at: 63, duration: engine.duration)
            tools.markB(at: 69, duration: engine.duration)
        }
        let stream = StreamInfo(streamURL: URL(fileURLWithPath: "/fixture.mkv"), quality: .hd1080p,
            codec: .h265, audio: .unknown, source: .webDL, hdr: .hdr10, fileName: "Fixture.mkv",
            sizeBytes: nil, debridService: "fixture")
        // The owned transport has advanced beyond the last published UI tick.
        engine.currentTime = 65
        let closing = PlayerProgressBookmark(at: 65.125, engine: engine)
        tools.reset()
        engine.duration = 0
        let server = try #require(closing.serverSample(startingAt: 60))
        let local = try #require(closing.localSnapshot(mediaId: "series", episodeId: "episode",
            mediaTitle: "Fixture", stream: stream, authoredEpisodeStart: 60, followingEpisodeStart: 120,
            lastFrameImagePath: nil))
        let expected = looping ? 69.0 : 65.125
        #expect(server.position == expected && server.duration == 180)
        #expect(local.progress == expected && local.duration == 180)
    }

    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func unavailableBoostExplainsTheRouteAndTheTradeoff(size: DynamicTypeSize) async throws {
        let page = List { PlayerVolumeBoostSection(session: nil) }.environment(\.dynamicTypeSize, size)
        let host = SwiftUIViewDiagnosticHost.LiveHost(page, width: 520, height: 900)
        defer { host.close() }
        let ready = await SwiftUIViewDiagnosticHost.waitUntil {
            let labels = host.accessibleText()
            return labels.contains { $0.contains("Volume boost requires audio decoded by VPStudio Player.") }
                && labels.contains { $0.contains("Boost can flatten loud passages.") }
        }
        #expect(ready, "\(host.accessibleText())")
    }

    @Test func wrappingUsesWholeTargetsAndAvoidsStrandedTiles() {
        // Still the layout of the streaming-quality chooser.
        let grid = PlayerToolsGrid(minimumWidth: 90, singleColumn: false)
        #expect(grid.rowCounts(count: 0, width: 300).isEmpty)
        #expect(grid.rowCounts(count: 7, width: 286) == [3, 2, 2])
        #expect(grid.rowCounts(count: 8, width: 285.5) == [2, 2, 2, 2])
        #expect(grid.rowCounts(count: 8, width: 286) == [3, 3, 2])
        #expect(grid.rowCounts(count: 4, width: 436) == [2, 2])
        #expect(grid.rowCounts(count: 2, width: 187.5) == [1, 1])
        #expect(grid.rowCounts(count: 2, width: 188) == [2])
        let accessible = PlayerToolsGrid(minimumWidth: 90, singleColumn: true)
        for count in 1...12 {
            #expect(accessible.rowCounts(count: count, width: 530) == Array(repeating: 1, count: count))
        }
    }

    @Test func everyToolHasExactlyOneHomeAndNothingIsDropped() {
        let homes = Plan.Group.allCases.flatMap(\.tools)
        #expect(Set(homes) == Set(Tool.allCases))
        #expect(homes.count == Tool.allCases.count)
        let everything = Plan(available: Set(Tool.allCases))
        // Only the YAWF fallback yields, and only to the device's own Next.
        #expect(Set(everything.tools) == Set(Tool.allCases).subtracting([.serverNext]))
        #expect(Plan(available: Set(Tool.allCases).subtracting([.nextEpisode])).tools.contains(.serverNext))
    }

    @Test func mostUsedComeFirstAndEmptyGroupsAreLeftOut() {
        let movie = Plan(available: [.jump, .zoom])
        #expect(movie.sections.map(\.group) == [.playback, .picture, .more])
        #expect(movie.sections.map(\.tools) == [[.audio, .jump], [.versions, .zoom],
                                                [.information, .customize, .settings]])
        let series = Plan(available: [.nextEpisode, .speed, .episodes, .chapters, .viewing, .phoneRemote])
        #expect(series.sections.first?.group == .upNext)
        #expect(series.sections.first?.group.title == nil)
        #expect(series.tools.first == .nextEpisode)
        #expect(series.sections[1].tools == [.audio, .speed, .chapters, .episodes])
        #expect(series.sections.last?.tools == [.information, .phoneRemote, .customize, .settings])
        // Something the viewer adjusts while watching never sits below the settings.
        let settings = series.tools.firstIndex(of: .settings)!
        for tool in [Tool.audio, .speed, .chapters, .episodes, .viewing] {
            #expect(series.tools.firstIndex(of: tool)! < settings)
        }
    }

    @Test func viewingValuesStayShortLabels() {
        typealias Readiness = PlayerAppleTheaterPolicy.ExpansionReadiness
        let states: [Readiness] = [.ready, .waitingForWindow, .waitingForPlayer, .waitingForSeek,
                                   .positionUnconfirmed, .compatibility, .customStereo, .sourceFailed, .unavailable]
        for state in states {
            for queue in [false, true] {
                for refused in [false, true] {
                    let value = PlayerAppleTheaterPolicy.viewingToolValue(readiness: state, canQueueNative: queue,
                        systemRefusedExpansion: refused)
                    #expect((value?.count ?? 0) <= 14)
                    // The spoken detail keeps the full status.
                    if value != nil {
                        #expect(PlayerAppleTheaterPolicy.viewingShortcutDetail(readiness: state,
                            canQueueNative: queue, systemRefusedExpansion: refused) != nil)
                    }
                }
            }
        }
    }

    private func height<V: View>(_ view: V, width: CGFloat, size: DynamicTypeSize = .large) -> CGFloat {
        let host = UIHostingController(rootView: view.buttonStyle(.plain).frame(width: width)
            .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, size))
        return host.sizeThatFits(in: CGSize(width: width, height: 10_000)).height
    }

    @Test func aRowKeepsItsTitleOnOneLineAndItsValueToTwo() {
        let long = "English · Dolby Digital Plus 5.1 · Commentary with the director and the cast"
        for (width, size) in [(CGFloat(300), DynamicTypeSize.large), (360, .xxxLarge)] {
            let plain = height(PlayerToolsMenuRow(icon: "waveform", title: "A Long Tool Name That Must Not Wrap"),
                               width: width, size: size)
            let short = height(PlayerToolsMenuRow(icon: "waveform", title: "Audio", value: "Off"), width: width, size: size)
            let twice = height(PlayerToolsMenuRow(icon: "waveform", title: "Audio", value: long), width: width, size: size)
            let more = height(PlayerToolsMenuRow(icon: "waveform", title: "Audio", value: long + " " + long + " " + long),
                              width: width, size: size)
            // One line of title: no taller than a single-line row.
            #expect(abs(plain - short) < 0.5, "\(size): title wrapped (\(plain) vs \(short))")
            // A long value may take a second line (inside the row's target),
            // never a third: three times the text is no taller.
            #expect(twice >= short && short >= VPSpace.minTapTarget)
            #expect(abs(more - twice) < 0.5, "\(size): value ran past two lines (\(more) vs \(twice))")
        }
        // The largest sizes stack the value under the title instead.
        let stacked = height(PlayerToolsMenuRow(icon: "waveform", title: "Audio", value: "Off"), width: 420,
                             size: .accessibility5)
        let alone = height(PlayerToolsMenuRow(icon: "waveform", title: "Audio"), width: 420, size: .accessibility5)
        // Every row keeps the value line there, so rows are one height and a panel can end
        // on a whole row in every column (candidate 76).
        #expect(abs(stacked - alone) < 0.5, "\(stacked) vs \(alone)")
    }

    /// Journey J84: asked for a size at no real width, the columns answer for their preferred
    /// width, not for one 1-pt column whose height (over 1,100 pt) left the panel at its full
    /// height with an empty band under its rows.
    @Test func aDegenerateWidthIsMeasuredAtThePreferredWidth() {
        let preferred = PlayerToolsColumns.preferredWidth - 32
        for width: CGFloat? in [nil, 0, 1, 64, .infinity, .nan, -20] {
            #expect(PlayerToolsColumns.layoutWidth(proposed: width) == preferred, "\(String(describing: width))")
        }
        for width: CGFloat in [248, 480, 992, 1_400] {
            #expect(PlayerToolsColumns.layoutWidth(proposed: width) == width)
        }
        #expect(PlayerToolsColumns.columnCount(for: preferred) == 3)
    }

    @Test func jumpToTimeOpensItsPageAndActionsDoNot() {
        #expect(Tool.jump.opensPage)
        for tool in [Tool.audio, .chapters, .episodes, .versions, .viewing, .information, .customize, .settings] {
            #expect(tool.opensPage, "\(tool)")
        }
        for tool in [Tool.nextEpisode, .volume, .speed, .zoom, .windowFit, .surroundings, .moveDock] {
            #expect(!tool.opensPage, "\(tool)")
        }
        // A page row carries the chevron, so it is wider than its content alone.
        func ideal(_ opens: Bool) -> CGFloat {
            UIHostingController(rootView: PlayerToolsMenuRow(icon: "clock", title: "Jump to Time", opensPage: opens)
                .fixedSize()).sizeThatFits(in: CGSize(width: 1_000, height: 200)).width
        }
        #expect(ideal(Tool.jump.opensPage) > ideal(false))
    }

    @Test func aDimSurroundingsSaveFailureIsExplainedUnderItsRow() {
        let message = "Couldn’t save Dim Surroundings. It stays on for this video."
        let quiet = height(PlayerToolsSurroundingsRow(isDimmed: true, accessibilityValue: "On") {}, width: 360)
        let failed = height(PlayerToolsSurroundingsRow(isDimmed: true, feedback: message, accessibilityValue: "On") {},
                            width: 360)
        #expect(abs(quiet - VPSpace.minTapTarget) < 0.5)
        #expect(failed > quiet + 12, "The message sits in the row itself")
    }

    @Test func theShapeActionInToolsActsOnlyOnTheMenuItWasTappedIn() {
        typealias Fit = PlayerWindowFitPolicy
        let revision = UUID()
        #expect(Fit.acceptsToolsTap(tappedRevision: revision, currentRevision: revision, isToolsOpen: true,
                                    showsToolsPage: false, isPinned: true, dockShowsShape: false))
        let stale: [(String, Bool)] = [
            ("another source", Fit.acceptsToolsTap(tappedRevision: revision, currentRevision: UUID(), isToolsOpen: true,
                                                   showsToolsPage: false, isPinned: true, dockShowsShape: false)),
            ("menu closed", Fit.acceptsToolsTap(tappedRevision: revision, currentRevision: revision, isToolsOpen: false,
                                                showsToolsPage: false, isPinned: true, dockShowsShape: false)),
            ("on a page", Fit.acceptsToolsTap(tappedRevision: revision, currentRevision: revision, isToolsOpen: true,
                                              showsToolsPage: true, isPinned: true, dockShowsShape: false)),
            ("unpinned", Fit.acceptsToolsTap(tappedRevision: revision, currentRevision: revision, isToolsOpen: true,
                                             showsToolsPage: false, isPinned: false, dockShowsShape: false)),
            ("back on the dock", Fit.acceptsToolsTap(tappedRevision: revision, currentRevision: revision, isToolsOpen: true,
                                                     showsToolsPage: false, isPinned: true, dockShowsShape: true)),
        ]
        for (name, accepted) in stale { #expect(!accepted, "Accepted with \(name)") }

        // Freeform and the fitted shape swap; a stale or withdrawn choice does nothing.
        #expect(Fit.toggled(from: .freeform, current: .freeform, offered: .freeform) == .auto)
        #expect(Fit.toggled(from: .auto, current: .auto, offered: .auto) == .freeform)
        #expect(Fit.toggled(from: .auto, current: .freeform, offered: .auto) == nil)
        #expect(Fit.toggled(from: .auto, current: .auto, offered: nil) == nil)
        #expect(Fit.toggled(from: .auto, current: .auto, offered: .freeform) == nil)
    }
}
#endif
