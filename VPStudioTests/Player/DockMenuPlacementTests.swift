import SwiftUI
import Testing
import UIKit
@testable import VPStudio

#if os(visionOS)
/// Acceptance Turn X: the Playback Speed panel covered half the picture with its last row behind
/// the dock, and the Subtitles menu covered the subtitle line. Turn Y: at the largest size Tools
/// and Speed reached over the dock and the Subtitles menu hid the line again.
///
/// The mounted checks here use a STAND-IN DOCK, not the player: the real menus, drawn by the
/// real in-window panel layer (`playerDockPanelLayer`, candidate 68 decision: no system
/// popovers from the dock over the picture) at the default player window size (1280 × 533)
/// under a fake deck of the measured height. They say so in their names. The real player
/// window is checked in PlayerWindowBehaviourTests.
@MainActor
@Suite("Dock menu placement (stand-in dock)", .serialized)
struct DockMenuPlacementTests {
    @Test func theSpeedPanelIsCappedAtTheSpaceAboveTheDock() {
        let standard = PlayerSpeedPanelSize(container: CGSize(width: 1_280, height: 720), deckHeight: 150, dockPadding: 20,
                                            usesAccessibilityText: false)
        #expect(standard.maxHeight == 440 && standard.minHeight == 160, "\(standard)")
        let short = PlayerSpeedPanelSize(container: CGSize(width: 960, height: 540), deckHeight: 200, dockPadding: 20,
                                         usesAccessibilityText: true)
        #expect(short.maxHeight == 296 && short.minHeight == 240, "the space above the dock limits it: \(short)")
    }

    /// Numbers only: with subtitles on, every dock menu leaves a band at the top for the line.
    @Test func captionBandNumbersShrinkTheMenusAndHoldTheLine() {
        #expect(PlayerDockMenuCaptionPolicy.band(subtitlesOn: false, usesAccessibilityText: true) == 0)
        #expect(PlayerDockMenuCaptionPolicy.band(subtitlesOn: true, usesAccessibilityText: false) == 80)
        #expect(PlayerDockMenuCaptionPolicy.band(subtitlesOn: true, usesAccessibilityText: true) == 140)
        let window = CGSize(width: 1_280, height: 533)
        let plain = PlayerSpeedPanelSize(container: window, deckHeight: 150, dockPadding: 20, usesAccessibilityText: true)
        let banded = PlayerSpeedPanelSize(container: window, deckHeight: 150, dockPadding: 20, usesAccessibilityText: true,
                                          captionBand: 140)
        #expect(plain.maxHeight == 339 && banded.maxHeight == 199, "\(plain) \(banded)")
        let canvas = PlayerDockMenuCanvas(container: window, deckHeight: 150, dockPadding: 20,
            preferredWidth: PlayerToolsColumns.preferredWidth, usesAccessibilityText: false, captionBand: 80)
        #expect(canvas.maxHeight == 259, "\(canvas)")
        // A tall menu no longer pushes the line past the band's lower edge.
        #expect(PlayerDockMenuCaptionPolicy.inset(base: 170, openMenuHeight: 560, containerHeight: 533, band: 140) == 393)
        #expect(PlayerDockMenuCaptionPolicy.inset(base: 170, openMenuHeight: 199, containerHeight: 533, band: 140) == 381)
    }

    /// Batch 6, numbers only: Tools takes three columns when each shows three rows or more,
    /// otherwise two, otherwise one; when none does, the count that shows the most rows.
    @Test func toolsColumnsFollowWhatFits() {
        typealias Fit = PlayerToolsColumns.Fit
        #expect(PlayerToolsColumns.choose(maxColumns: 3) { _ in Fit(shown: [3, 3, 3], held: [5, 4, 3]) } == 3)
        #expect(PlayerToolsColumns.choose(maxColumns: 3) { count in
            count == 3 ? Fit(shown: [1, 1, 1], held: [5, 4, 3]) : count == 2 ? Fit(shown: [3, 3], held: [8, 4])
                : Fit(shown: [4], held: [12])
        } == 2)
        #expect(PlayerToolsColumns.choose(maxColumns: 3) { count in
            count == 1 ? Fit(shown: [3], held: [12]) : Fit(shown: Array(repeating: 1, count: count), held: [12])
        } == 1)
        // None shows three each: the most rows (here three columns of two).
        #expect(PlayerToolsColumns.choose(maxColumns: 3) { count in
            Fit(shown: Array(repeating: 2, count: count), held: Array(repeating: 4, count: count))
        } == 3)
        #expect(Fit(shown: [2, 0], held: [2, 0]).showsThreeEach, "a two-row column shown whole counts")
    }

    /// Batch 7, numbers only: the band follows the subtitle's own size, not the app's text size;
    /// the panel layer caps every panel below it.
    @Test func theCaptionBandFollowsTheSubtitleSizeAndCapsPanels() {
        #expect(PlayerDockMenuCaptionPolicy.band(subtitlesOn: false, fontSize: 48) == 0)
        #expect(PlayerDockMenuCaptionPolicy.band(subtitlesOn: true, fontSize: 24) == 72)
        #expect(PlayerDockMenuCaptionPolicy.band(subtitlesOn: true, fontSize: 48) == 100)
        #expect(PlayerDockPanelPlacement.maxHeight(dockTop: 453, gap: 8, captionBand: 72) == 365)
        #expect(PlayerDockPanelPlacement.maxHeight(dockTop: 60, gap: 8, captionBand: 72) == 0)
    }

    /// Batch 8, numbers only: an overflowing Tools panel ends on an edge that cuts no row in
    /// any column.
    @Test func anOverflowingPanelEndsOnAWholeRowInEveryColumn() {
        typealias Span = PlayerToolsRowBottoms.Span
        // Two columns of 60-pt rows from 40, one row longer than the other.
        let rows = [Span(top: 40, bottom: 100), Span(top: 101, bottom: 161), Span(top: 162, bottom: 222),
                    Span(top: 40, bottom: 100), Span(top: 101, bottom: 161)]
        #expect(PlayerToolsRowBottoms.wholeRowEdge(rows, limit: 200) == 161)
        #expect(PlayerToolsRowBottoms.wholeRowEdge(rows, limit: 230) == 222)
        #expect(PlayerToolsRowBottoms.wholeRowEdge(rows, limit: 90) == nil)
        // A third column of 90-pt rows (40–130, 131–191): every edge below 200 cuts a row.
        #expect(PlayerToolsRowBottoms.wholeRowEdge(rows + [Span(top: 40, bottom: 130), Span(top: 131, bottom: 191)],
                                                   limit: 200) == nil)
        // The title (52), the rows down to the whole-row edge (161) and the hairline under it (1).
        let overflowing: CGFloat = PlayerDockPanelHeight.fittedHeight(listContentHeight: 300, rowBottoms: rows,
                                                                      accessibility: false, maxHeight: 252)
        #expect(abs(overflowing - 214) < 0.01, "\(overflowing)")
        #expect(PlayerDockPanelHeight.fittedHeight(listContentHeight: 120, rowBottoms: rows, accessibility: false,
                                                   maxHeight: 400) == 172, "as tall as its content, no more")
        // Run 93, the title's details at the largest text: 446 pt for 431, all of it the lower margin.
        func tight(_ list: CGFloat?, title: CGFloat = 88, max: CGFloat = 431) -> Bool {
            PlayerDockPanelHeight.fitsWithTightMargins(listContentHeight: list, titleHeight: title, maxHeight: max)
        }
        #expect(tight(358))
        #expect(!tight(343), "it fits as it is")
        #expect(!tight(360), "halved margins are not enough: it scrolls, with its full margins")
        #expect(!tight(nil) && !tight(358, title: 0), "nothing has been measured yet")
    }

    /// What waits while the film moves (lead, 18:56): exactly what would refuse the press.
    @Test func aDockControlWaitsOnlyWhenItsPressWouldBeRefused() {
        typealias Move = PlayerChromeLayoutPolicy.DockMove
        func held(_ move: Move) -> Set<String> {
            Set(PlayerControlPreferences.DockShortcut.allCases.filter { move.holds($0) }.map(\.rawValue))
        }
        typealias Pin = PlayerControlPreferences.DockShortcut
        #expect(held(.none).isEmpty && !Move.none.holdsSubtitles && !Move.room.holdsSubtitles && Move.applePlayer.holdsSubtitles)
        #expect(held(.room) == Set([Pin.episodes, .viewing, .window, .jump, .zoom].map(\.rawValue)))
        #expect(held(.applePlayer) == Set([Pin.episodes, .chapters, .picture, .versions, .viewing, .window, .jump].map(\.rawValue)))
        // The window's dock back over an open room: what the room has itself waits.
        #expect(held(.openRoom) == Set([Pin.episodes, .picture, .versions, .viewing, .window, .jump].map(\.rawValue)) && Move.openRoom.holdsSubtitles)
        // Subtitles (nil) and what the room has too, against what it has not.
        for pin in [Pin.episodes, .versions, .viewing, nil] { #expect(Move.openRoom.reason(for: pin) == "Shown in the room", "\(pin?.rawValue ?? "subtitles")") }
        for pin in [Pin.jump, .chapters, .zoom, .window] { #expect(Move.openRoom.reason(for: pin) == "Not available in a room", "\(pin.rawValue)") }
        #expect(Move.room.reason(for: .jump) == Move.reason && Move.applePlayer.reason() == Move.reason)
        for word in ["Reconnecting", Move.reason, "Getting ready", "Press Play first", "Shown in the room", "Not available in a room",
                     "Not available after the end", "Not available for this video"] {
            #expect(PlayerDockText.translatedTitles.contains(word), "\(word) is only in English")
        }
    }

    @Test func playIsAskedForOnlyWhenTheViewerPausedBeforeTheFirstPicture() {
        func says(_ hasPicture: Bool, _ isPreparing: Bool, _ isAsked: Bool) -> String {
            PlayerChromeLayoutPolicy.firstPictureWait(hasPicture: hasPicture, isPreparing: isPreparing, isAsked: isAsked)
        }
        #expect(says(false, false, false) == "Press Play first")
        #expect(says(false, false, true) == "Getting ready", "between two openings: Play has been pressed already")
        for rest in [says(false, true, false), says(false, true, true), says(true, false, false), says(true, false, true)] {
            #expect(rest == "Getting ready")
        }
    }

    @Test func subtitlesWaitsOnlyWithoutAFilmToChooseFor() {
        func waits(hasFailed: Bool = false, isOpening: Bool = false, keepsOldPicture: Bool = false,
                   hasPlayer: Bool = true, hasPlayed: Bool = true) -> Bool {
            PlayerChromeLayoutPolicy.subtitlesHaveNoFilm(hasFailed: hasFailed, isOpening: isOpening, keepsOldPicture: keepsOldPicture,
                                                         hasPlayer: hasPlayer, hasPlayed: hasPlayed)
        }
        #expect(!waits())
        #expect(waits(isOpening: true) && waits(keepsOldPicture: true))
        #expect(waits(hasPlayer: false, hasPlayed: false), "paused before the first picture: the opening is given up until Play")
        #expect(!waits(hasFailed: true, isOpening: true, keepsOldPicture: true, hasPlayer: false, hasPlayed: false),
                "after a failure the full list is offered")
    }

    @Test func anOpenDockMenuLiftsTheSubtitleLineAboveIt() {
        #expect(PlayerDockMenuCaptionPolicy.inset(base: 160, openMenuHeight: 0, containerHeight: 720) == 160)
        #expect(PlayerDockMenuCaptionPolicy.inset(base: 160, openMenuHeight: 300, containerHeight: 720) == 472)
        #expect(PlayerDockMenuCaptionPolicy.inset(base: 160, openMenuHeight: 900, containerHeight: 720) == 612,
                "kept inside the window")
    }

    /// A fake dock at the default player window's size (1280 × 533): a scrubber row above
    /// a row of buttons, marked as the dock space its menus anchor against.
    private struct Dock<Menu: View>: View {
        let menu: Menu
        var backdrop: Color = .clear
        var body: some View {
            VStack(spacing: 0) {
                Color.clear
                VStack(spacing: 8) {
                    Capsule().fill(.white).frame(height: 24).accessibilityElement().accessibilityLabel("Scrubber")
                    HStack { Spacer(); menu; Spacer().frame(width: 120) }
                    Text("Title row").frame(height: 30)
                }
                .padding(12)
                .frame(height: DockMenuPlacementTests.deckHeight)
                .playerDockSpace()
                .environment(\.playerDockPanelsInWindow, true)
                .padding(.bottom, DockMenuPlacementTests.dockPadding)
            }
            .frame(width: 1_280, height: 533)
            .background(backdrop)
            .playerDockPanelLayer()
        }
    }
    /// The menu's `isPresented` as real view state. A Binding over a captured local never
    /// re-rendered the menu, so its popover never opened (run 67: nothing presented in 3 s).
    private struct Shown<Menu: View>: View {
        @State private var shown = false
        let menu: (Binding<Bool>) -> Menu
        var body: some View { menu($shown) }
    }

    static let deckHeight: CGFloat = 150
    static let dockPadding: CGFloat = 20

    /// `size` sets the text size on the whole stand-in window. The panel layer draws a menu's
    /// content, so a size set on the menu's button alone never reaches the panel.
    private func open(_ menu: some View, button: String, backdrop: Color = .clear, size: DynamicTypeSize = .large) async throws
        -> (host: SwiftUIViewDiagnosticHost.LiveHost, panel: CGRect, scrubber: CGRect, presented: UIView) {
        let host = SwiftUIViewDiagnosticHost.LiveHost(Dock(menu: menu, backdrop: backdrop).environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, size), width: 1_280, height: 533)
        let source = try #require(SwiftUIViewDiagnosticHost.elements(host.rootView).first { $0.accessibilityLabel == button })
        let scrubber = try #require(SwiftUIViewDiagnosticHost.elements(host.rootView).first { $0.accessibilityLabel == "Scrubber" })
            .accessibilityFrame
        try #require(source.accessibilityActivate())
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(3)) { host.dockPanelFrame != nil },
                     "no panel opened in the window: \(host.accessibleText())")
        try await Task.sleep(for: .milliseconds(400))
        #expect(host.rootView.window?.rootViewController?.presentedViewController == nil, "a popover was presented")
        let panel = try #require(host.dockPanelFrame)
        return (host, panel, scrubber, host.rootView)
    }

    /// The part of the panel its list shows: the scroll view's frame, on screen.
    private func listWindow(_ root: UIView, in panel: CGRect) -> CGRect? {
        if let scroll = root as? UIScrollView {
            let frame = UIAccessibility.convertToScreenCoordinates(scroll.bounds, in: scroll)
            if frame.height > 0, panel.insetBy(dx: -1, dy: -1).contains(frame) { return frame }
        }
        for view in root.subviews {
            if let found = listWindow(view, in: panel) { return found }
        }
        return nil
    }

    /// Buttons the viewer would see cut at rest: a track row partly inside the list's window, or
    /// any other button partly inside the panel. Track rows are judged against the list, not the
    /// panel: the list scrolls between the header and the fixed actions, and a row waiting below
    /// the list's edge has a frame that reaches under the actions without being drawn there.
    /// (Runs 77 to 85 failed on exactly that: "Track 5" at y 345.5, when the list's window ended
    /// at 278 on the third whole row and the panel at 355.)
    private func cutAtRest(_ root: UIView, panel: CGRect, isTrack: (String) -> Bool) throws -> [String] {
        let window = try #require(listWindow(root, in: panel), "no list inside the panel")
        return SwiftUIViewDiagnosticHost.elements(root).compactMap { element in
            let frame = element.accessibilityFrame, label = element.accessibilityLabel ?? ""
            guard element.accessibilityTraits.contains(.button), frame.height > 0 else { return nil }
            let edge = isTrack(label) ? window : panel
            guard frame.intersects(edge.insetBy(dx: 2, dy: 2)), !edge.insetBy(dx: -1, dy: -1).contains(frame) else { return nil }
            return "\(label)@\(frame)"
        }
    }

    /// A scroll view in the panel with more content than it shows: rows past its edge are
    /// reached by scrolling inside the space above the dock (where the panel's lower fade shows).
    private func scrollsInside(_ root: UIView) -> Bool {
        if let scroll = root as? UIScrollView, scroll.contentSize.height > scroll.bounds.height + 1 { return true }
        return root.subviews.contains { scrollsInside($0) }
    }

    /// A menu with one row, which closes it, as Viewing does in Player Tools.
    private struct ClosingRow: View {
        @MainActor final class Log { var mounted = 0; var closedWhileMounted: Bool? }
        let log: Log
        @State private var shown = false
        var body: some View {
            Button { shown = true } label: { Text("Tools").frame(width: 60, height: 60) }
                .playerDockPopover(isPresented: $shown, placement: .above) {
                    Button { shown = false } label: { Text("Viewing").frame(width: 200, height: 60) }
                        .onAppear { log.mounted += 1 }
                        .onDisappear { log.mounted -= 1 }
                }
                // Right after the update that closed it.
                .onChange(of: shown) { if !shown { DispatchQueue.main.async { log.closedWhileMounted = log.mounted == 1 } } }
        }
    }

    /// F54: a row that closed its own panel was taken down in the same update as its release, and SwiftUI's release
    /// feedback then read a button that was gone. Closed is out of sight and out of reach at once, taken down a
    /// moment later; opened again within that moment, the panel stays.
    @Test func aPanelClosedByItsOwnRowOutlivesTheRelease() async throws {
        let log = ClosingRow.Log()
        let (host, _, _, _) = try await open(ClosingRow(log: log), button: "Tools")
        defer { host.close() }
        func named(_ label: String) -> NSObject? {
            SwiftUIViewDiagnosticHost.elements(host.rootView).first { $0.accessibilityLabel == label }
        }
        func settle(_ milliseconds: Int) async throws { try await Task.sleep(for: .milliseconds(milliseconds)) }
        #expect(log.mounted == 1)
        try #require(named("Viewing")?.accessibilityActivate() == true)
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { host.dockPanelFrame == nil })
        // Written in the turn after the closing update.
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { log.closedWhileMounted != nil })
        #expect(log.closedWhileMounted == true, "the panel went with the press")
        #expect(named("Viewing") == nil)
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { log.mounted == 0 }, "a closed panel stayed")
        // Closed and opened again at once: the late removal must not take the new one.
        try #require(named("Tools")?.accessibilityActivate() == true)
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { named("Viewing") != nil })
        try #require(named("Viewing")?.accessibilityActivate() == true)
        try await settle(20)
        try #require(named("Tools")?.accessibilityActivate() == true)
        try await settle(600)
        #expect(named("Viewing") != nil && host.dockPanelFrame != nil && log.mounted == 1, "\(host.accessibleText()), \(log.mounted)")
    }

    /// Jump to Time, its Back, Zoom and the picture controls' Done take their own button away: that waits for the
    /// press to be over, and then happens once.
    @Test func aButtonThatTakesItselfAwayWaitsForItsPress() async throws {
        var calls = 0
        PlayerPressRelease.then { calls += 1 }
        #expect(calls == 0)
        try await Task.sleep(for: .milliseconds(40))
        #expect(calls == 0, "the button went with the press")
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { calls == 1 })
        try await Task.sleep(for: PlayerPressRelease.time * 2)
        #expect(calls == 1)
    }

    /// Player Tools at 1280 × 533, in a stand-in dock: three columns side by side, never over the
    /// scrubber. At the standard size every row is inside the panel. At accessibility5 the columns
    /// cannot hold every row in the space above the dock, so the panel keeps that height and
    /// scrolls inside it (with its lower fade): every row is inside the panel or below it in that
    /// scroll view, and the first row of each column shows.
    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func standInDockEveryToolsRowIsReachableAboveTheDock(size: DynamicTypeSize) async throws {
        let canvas = PlayerDockMenuCanvas(container: CGSize(width: 1_280, height: 533), deckHeight: Self.deckHeight,
            dockPadding: Self.dockPadding, preferredWidth: PlayerToolsColumns.preferredWidth,
            usesAccessibilityText: size.isAccessibilitySize)
        #expect(canvas.maxHeight <= 533 - Self.deckHeight - Self.dockPadding, "\(canvas)")
        let names = [["Audio", "Repeat & Frame Step", "Jump to Time", "Chapters"],
                     ["Picture", "Zoom", "Window fit", "Viewing & Environments"],
                     ["Subtitles", "Playback speed", "Settings", "Customize"]]
        let menu = Shown { shown in PlayerBoundMenu(isPresented: shown, title: "Player Tools",
            presentationMinWidth: canvas.minWidth, presentationMaxWidth: canvas.maxWidth,
            presentationMinHeight: canvas.minHeight, presentationMaxHeight: canvas.maxHeight,
            usesToolsGrid: true, toolsColumns: true, placement: .aboveTrailing) {
                ForEach(Array(names.enumerated()), id: \.offset) { index, rows in
                    PlayerToolsGroup(title: ["Playback", "Picture & View", "More"][index]) {
                        ForEach(rows, id: \.self) { row in
                            Button {} label: { PlayerToolsMenuRow(icon: "circle", title: row, opensPage: true) }
                        }
                    }
                }
            } label: { Text("Tools").frame(width: 60, height: 60) } }
        let (host, panel, scrubber, presented) = try await open(menu.environment(\.dynamicTypeSize, size), button: "Tools")
        defer { host.close() }
        let rows = SwiftUIViewDiagnosticHost.elements(presented).filter { element in names.joined().contains { ($0 == element.accessibilityLabel) } }
        print("QA_TOOLS_533 \(size) panel=\(panel) scrubber=\(scrubber) rows=\(rows.map { "\($0.accessibilityLabel ?? "")@\(Int($0.accessibilityFrame.minX)),\(Int($0.accessibilityFrame.minY))" })")
        #expect(rows.count == 12, "rows found: \(rows.count)")
        let scrolls = scrollsInside(presented)
        for row in rows {
            let inside = panel.insetBy(dx: -1, dy: -1).contains(row.accessibilityFrame)
            let belowInScroll = scrolls && row.accessibilityFrame.minX >= panel.minX - 1
                && row.accessibilityFrame.maxX <= panel.maxX + 1 && row.accessibilityFrame.minY >= panel.minY
            if size.isAccessibilitySize {
                #expect(inside || belowInScroll, "\(row.accessibilityLabel ?? "") is neither shown nor reachable by scrolling")
            } else {
                #expect(inside, "\(row.accessibilityLabel ?? "") is outside the panel")
            }
        }
        for first in names.map(\.[0]) {
            let row = rows.first { $0.accessibilityLabel == first }
            #expect(row.map { panel.insetBy(dx: -1, dy: -1).contains($0.accessibilityFrame) } == true,
                    "the first row of a column, \(first), is not shown")
        }
        #expect(panel.height <= canvas.maxHeight + 1, "taller than the space above the dock: \(panel) vs \(canvas)")
        #expect(!panel.intersects(scrubber.insetBy(dx: 0, dy: 1)), "the panel covers the scrubber: \(panel) vs \(scrubber)")
    }

    /// Playback Speed at 1280 × 533, in a stand-in dock: all nine speeds visible without
    /// scrolling, never over the scrubber.
    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func standInDockAllNineSpeedsAreVisibleAboveTheScrubber(size: DynamicTypeSize) async throws {
        let canvas = PlayerDockMenuCanvas(container: CGSize(width: 1_280, height: 533), deckHeight: Self.deckHeight,
            dockPadding: Self.dockPadding, preferredWidth: PlayerDockSpeedChoices.stripWidth,
            usesAccessibilityText: size.isAccessibilitySize)
        let height = PlayerSpeedPanelSize(container: CGSize(width: 1_280, height: 533), deckHeight: Self.deckHeight,
            dockPadding: Self.dockPadding, usesAccessibilityText: size.isAccessibilitySize)
        let engine = VPPlayerEngine()
        engine.duration = 600
        engine.currentTime = 60
        let menu = Shown { shown in PlayerBoundMenu(isPresented: shown, title: "Playback Speed",
            presentationMinWidth: canvas.minWidth, presentationMaxWidth: canvas.maxWidth,
            presentationMinHeight: height.minHeight, presentationMaxHeight: height.maxHeight, usesToolsGrid: true,
            titleAccessory: AnyView(Text("Hold for 2×")), placement: .above) {
                PlayerDockSpeedChoices(engine: engine, layout: .strip, episodeInterval: nil) { _ in }
            } label: { Text("Speed").frame(width: 60, height: 60) } }
        let (host, panel, scrubber, presented) = try await open(menu.environment(\.dynamicTypeSize, size), button: "Speed")
        defer { host.close() }
        let chips = SwiftUIViewDiagnosticHost.elements(presented).filter {
            ($0 as? UIAccessibilityIdentification)?.accessibilityIdentifier?.hasPrefix("player.speed.") == true
                || ($0.accessibilityLabel ?? "").hasSuffix("times") || $0.accessibilityLabel == "Normal speed"
        }
        print("QA_SPEED_533 \(size) panel=\(panel) scrubber=\(scrubber) chips=\(chips.count)")
        #expect(chips.count == 9, "speeds found: \(chips.count)")
        if !size.isAccessibilitySize {
            #expect(Set(chips.map { $0.accessibilityFrame.minY.rounded() }).count == 1, "the speeds broke into rows: \(chips.map(\.accessibilityFrame))")
        }
        for chip in chips {
            #expect(panel.insetBy(dx: -1, dy: -1).contains(chip.accessibilityFrame), "\(chip.accessibilityLabel ?? "") is cut off")
        }
        #expect(!panel.intersects(scrubber.insetBy(dx: 0, dy: 1)), "the panel covers the scrubber: \(panel) vs \(scrubber)")
        #expect(host.menuText().filter { $0.contains("left at") }.count <= 1, "more than one time-left line")
        // Batch 8: the panel is as tall as its content, not the room the layer allows (on 73 Speed
        // sat in a container as tall as that room, over the subtitle line).
        let lowest = chips.map { $0.accessibilityFrame.maxY }.max() ?? panel.minY
        #expect(panel.maxY - lowest <= 96, "the Speed panel runs \(panel.maxY - lowest) pt below its last chip: \(panel)")
    }

    /// The Subtitles button and its real panel in the real dock popover, with subtitles on.
    private struct SubtitlesButton: View {
        let band: CGFloat
        @State private var shown = false
        var body: some View {
            Button { shown = true } label: { Text("Subtitles").frame(width: 60, height: 60) }
                .playerDockPopover(isPresented: $shown, placement: .above) {
                    let space = PlayerSpeedPanelSize(container: CGSize(width: 1_280, height: 533),
                        deckHeight: DockMenuPlacementTests.deckHeight, dockPadding: DockMenuPlacementTests.dockPadding,
                        usesAccessibilityText: band > 80, captionBand: band)
                    PlayerDockSubtitles(choices: (1...12).map { index in
                        .init(id: .native("\(index)"), track: .init(name: "Track \(index)", language: "en"),
                              selected: index == 1, select: { false })
                    }, isOff: false, canFind: true, container: CGSize(width: 1_280, height: 533),
                    aboveDockHeight: space.maxHeight, choose: { _ in }, turnOff: {}, manage: {}, find: {}, close: {})
                    .presentationCompactAdaptation(.popover)
                }
        }
    }

    @MainActor private final class Reported { var height: CGFloat = 0 }

    /// Candidate 75 (lead's press of 81a): with the real "Hold for 2×" button in its title row,
    /// the Speed panel was a few points short: "About 2m left at 1×" ended on the surface's edge
    /// and a scroll arrow showed with nothing below. The real button style here; both sizes.
    /// Also its corners (four checks' fourth, read from the window's layers): just inside the
    /// panel's bounding box but outside its 24-pt rounded corner, the white backdrop shows,
    /// not a black square.
    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func standInDockSpeedHoldsItsLastLineAndHasRoundCorners(size: DynamicTypeSize) async throws {
        let engine = VPPlayerEngine()
        engine.duration = 600
        engine.currentTime = 60
        let hold = Button("Hold for 2×") {}.buttonStyle(VPButtonStyle(kind: .secondary))
        let menu = Shown { shown in PlayerBoundMenu(isPresented: shown, title: "Playback Speed",
            presentationMinWidth: 692, presentationMaxWidth: 692, presentationMinHeight: 160, presentationMaxHeight: 440,
            usesToolsGrid: true, titleAccessory: AnyView(hold), placement: .above) {
                PlayerDockSpeedChoices(engine: engine, layout: .strip, episodeInterval: nil) { _ in }
            } label: { Text("Speed").frame(width: 60, height: 60) } }
        let (host, panel, _, presented) = try await open(menu.environment(\.dynamicTypeSize, size), button: "Speed",
                                                         backdrop: .white)
        defer { host.close() }
        try await Task.sleep(for: .milliseconds(400))
        let line = SwiftUIViewDiagnosticHost.elements(presented).first { ($0.accessibilityLabel ?? "").contains("left at") }?
            .accessibilityFrame
        print("QA_SPEED_LAST_LINE \(size) panel=\(panel) line=\(String(describing: line))")
        if size == .large {
            let last = try #require(line, "no time-left line")
            #expect(last.maxY + 8 <= panel.maxY, "the time-left line ends on the panel's edge: \(last) vs \(panel)")
            #expect(!scrollsInside(presented), "the Speed panel scrolls though everything fits")
        }

        // The corners. The backdrop and the panel must both be in the picture, or it proves nothing.
        let picture = try #require(WindowPicture(host.rootView), "this host drew nothing")
        let origin = host.rootView.accessibilityFrame.origin
        let local = panel.offsetBy(dx: -origin.x, dy: -origin.y)
        let backdrop = try #require(picture.brightness(at: CGPoint(x: 6, y: 6)))
        let surface = try #require(picture.brightness(at: CGPoint(x: local.minX + 6, y: local.midY)))
        print("QA_SPEED_CORNERS \(size) backdrop=\(backdrop) surface=\(surface)")
        try #require(backdrop > 0.85 && surface < 0.6, "the backdrop or the panel is not in the picture: \(backdrop), \(surface)")
        for corner in [CGPoint(x: local.minX + 2, y: local.minY + 2), CGPoint(x: local.maxX - 3, y: local.minY + 2),
                       CGPoint(x: local.minX + 2, y: local.maxY - 3), CGPoint(x: local.maxX - 3, y: local.maxY - 3)] {
            let value = try #require(picture.brightness(at: corner))
            #expect(value > 0.45, "a dark square corner outside the rounded surface at \(corner): \(value)")
        }
    }

    /// Subtitles with two tracks, its content's own height reported to `reported`.
    private struct ShortSubtitlesButton: View {
        let reported: Reported
        @State private var shown = false
        var body: some View {
            Button { shown = true } label: { Text("Subtitles").frame(width: 60, height: 60) }
                .playerDockPopover(isPresented: $shown, placement: .above) {
                    PlayerDockSubtitles(choices: (1...2).map { index in
                        .init(id: .native("\(index)"), track: .init(name: "Track \(index)", language: "en"),
                              selected: index == 1, select: { false })
                    }, isOff: false, canFind: true, container: CGSize(width: 1_280, height: 533),
                    choose: { _ in }, turnOff: {}, manage: {}, find: {}, close: {})
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { reported.height = $0 }
                }
        }
    }

    /// Batch 8 (lead's check on 81a): in the real panel layer, a short panel's drawn surface is
    /// exactly its content's reported height (within 1 pt) and less than the layer's cap. On 73
    /// a flexible maxHeight frame made every surface as tall as the cap (494 pt in acceptance's
    /// window) with the content floating in it. Speed and Subtitles, stand-in dock, both sizes.
    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func standInDockShortPanelsAreExactlyTheirContentsHeight(size: DynamicTypeSize) async throws {
        func cap(below scrubber: CGRect) -> CGFloat {
            // The stand-in dock's top is 12 pt above its scrubber; the layer here has no caption band.
            PlayerDockPanelPlacement.maxHeight(dockTop: scrubber.minY - 12, gap: PlayerDockSpace.gap, captionBand: 0)
        }
        let speedReported = Reported()
        let engine = VPPlayerEngine()
        engine.duration = 600
        engine.currentTime = 60
        let speed = Shown { shown in PlayerBoundMenu(isPresented: shown, title: "Playback Speed",
            presentationMinWidth: 692, presentationMaxWidth: 692, presentationMinHeight: 160, presentationMaxHeight: 440,
            usesToolsGrid: true, placement: .above, onPanelHeight: { speedReported.height = $0 }) {
                PlayerDockSpeedChoices(engine: engine, layout: .strip, episodeInterval: nil) { _ in }
            } label: { Text("Speed").frame(width: 60, height: 60) } }
        do {
            let (host, panel, scrubber, _) = try await open(speed.environment(\.dynamicTypeSize, size), button: "Speed")
            defer { host.close() }
            let limit = cap(below: scrubber)
            print("QA_SHORT_SPEED \(size) surface=\(panel.height) content=\(speedReported.height) cap=\(limit)")
            #expect(abs(panel.height - speedReported.height) <= 1,
                    "Speed's surface is \(panel.height) pt but its content \(speedReported.height) pt")
            #expect(panel.height < limit - 1 || speedReported.height >= limit - 1, "Speed's surface is the cap's height: \(panel.height) of \(limit)")
        }
        let subtitlesReported = Reported()
        do {
            let (host, panel, scrubber, _) = try await open(
                ShortSubtitlesButton(reported: subtitlesReported).environment(\.dynamicTypeSize, size), button: "Subtitles")
            defer { host.close() }
            let limit = cap(below: scrubber)
            print("QA_SHORT_SUBTITLES \(size) surface=\(panel.height) content=\(subtitlesReported.height) cap=\(limit)")
            #expect(abs(panel.height - subtitlesReported.height) <= 1,
                    "Subtitles' surface is \(panel.height) pt but its content \(subtitlesReported.height) pt")
            #expect(panel.height < limit - 1 || subtitlesReported.height >= limit - 1, "Subtitles' surface is the cap's height: \(panel.height) of \(limit)")
        }
    }

    /// Twelve tracks: more than fit.
    private struct LongSubtitlesButton: View {
        @State private var shown = false
        var body: some View {
            Button { shown = true } label: { Text("Subtitles").frame(width: 60, height: 60) }
                .playerDockPopover(isPresented: $shown, placement: .above) {
                    PlayerDockSubtitles(choices: (1...12).map { index in
                        .init(id: .native("\(index)"), track: .init(name: "Track \(index)", language: "en"),
                              selected: index == 1, select: { false })
                    }, isOff: false, canFind: true, container: CGSize(width: 1_280, height: 533),
                    choose: { _ in }, turnOff: {}, manage: {}, find: {}, close: {})
                }
        }
    }

    /// Batch 8 (lead): every panel the layer draws has a definite ideal height.
    /// (1) The now-playing details panel's path (PlayerBoundMenu over a List, as
    ///     nowPlayingDetailsMenu builds it): its surface is over 100 pt and equals its content.
    /// (2) Subtitles with twelve tracks: the surface fills the cap, less at most one row (the list
    ///     stops on a whole row), the list scrolls, and no row is cut at rest.
    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func standInDockTallAndListPanelsKeepTheirOwnHeights(size: DynamicTypeSize) async throws {
        let detailsReported = Reported()
        let details = Shown { shown in PlayerBoundMenu(isPresented: shown, title: "About This Video",
            interactionMinHeight: VPSpace.minTapTarget, presentationMinWidth: 348, presentationMaxWidth: 436,
            presentationMinHeight: 160, presentationMaxHeight: 440, placement: .above,
            onPanelHeight: { detailsReported.height = $0 }) {
                Text("Harbor").font(.headline)
                Text("2010 · Drama · 1h 40m")
                Text("A quiet film about a harbour town and the people who stay.")
            } label: { Text("Details").frame(width: 60, height: 60) } }
        do {
            let (host, panel, _, _) = try await open(details.environment(\.dynamicTypeSize, size), button: "Details")
            defer { host.close() }
            print("QA_DETAILS \(size) surface=\(panel.height) content=\(detailsReported.height)")
            // U31: the panel's close button takes a 60 pt press (candidate 91: 44).
            let close = host.dockPanelElements().filter {
                $0.accessibilityLabel == PlayerCinematicChromePolicy.closeMenuTitle && $0.accessibilityTraits.contains(.button)
            }.map(\.accessibilityFrame)
            #expect(close.contains { $0.width >= VPSpace.minTapTarget - 0.5 && $0.height >= VPSpace.minTapTarget - 0.5 },
                    "the close button is \(close)")
            #expect(panel.height > 100, "the details panel collapsed: \(panel.height) pt")
            #expect(abs(panel.height - detailsReported.height) <= 1,
                    "the details surface is \(panel.height) pt but its content \(detailsReported.height) pt")
        }
        do {
            let (host, panel, scrubber, presented) = try await open(LongSubtitlesButton().environment(\.dynamicTypeSize, size),
                                                                    button: "Subtitles")
            defer { host.close() }
            let limit = PlayerDockPanelPlacement.maxHeight(dockTop: scrubber.minY - 12, gap: PlayerDockSpace.gap, captionBand: 0)
            print("QA_LONG_SUBTITLES \(size) surface=\(panel.height) cap=\(limit)")
            #expect(panel.height <= limit + 1 && panel.height >= limit - 100,
                    "twelve tracks: the surface is \(panel.height) pt, cap \(limit)")
            #expect(scrollsInside(presented), "twelve tracks don't scroll")
            let cut = try cutAtRest(presented, panel: panel) { $0.hasPrefix("Track ") }
            print("QA_LONG_SUBTITLES \(size) panel=\(panel) list=\(String(describing: listWindow(presented, in: panel)))")
            #expect(cut.isEmpty, "rows cut at rest: \(cut)")
        }
    }

    /// The film in the gallery at the largest text size: two tracks, the chosen one with a second
    /// line, and all three actions. `tracks` adds more.
    private struct LargestTextSubtitlesButton: View {
        let tracks: Int
        let cap: CGFloat
        @State private var shown = false
        var body: some View {
            let choices: [PlayerDockSubtitles.Choice] = (1...tracks).map { index in
                .init(id: .native("\(index)"), track: .init(name: index == 1 ? "Français" : "Track \(index)",
                                                            language: index == 1 ? "fr" : "en"),
                      selected: index == 1, select: { false })
            }
            Button { shown = true } label: { Text("Subtitles").frame(width: 60, height: 60) }
                .playerDockPopover(isPresented: $shown, placement: .above) {
                    PlayerDockSubtitles(choices: choices, isOff: false, canFind: true,
                        container: CGSize(width: 1_280, height: 533), aboveDockHeight: cap,
                        choose: { _ in }, turnOff: {}, manage: {}, find: {}, close: {},
                        timing: PlayerDockSubtitleTiming.Target(choices: choices, revision: 0).map {
                            .init(target: $0, track: "Français", milliseconds: 0, scope: .title, perform: { _ in })
                        })
                }
        }
    }

    /// Numbers only: where Subtitles' actions stand.
    @Test func subtitlesActionsStandBesideTheTracksOnlyAtTheLargestSizesInAWideWindow() {
        typealias Arrangement = PlayerDockSubtitlesArrangement
        let window = CGSize(width: 1_280, height: 533)
        #expect(Arrangement.panelWidth(limit: 436, container: window, accessibility: false, inWindow: true) == 384)
        #expect(Arrangement.panelWidth(limit: 530, container: window, accessibility: true, inWindow: false) == 480)
        #expect(Arrangement.panelWidth(limit: 530, container: window, accessibility: true, inWindow: true) == 640)
        #expect(Arrangement.panelWidth(limit: 400, container: CGSize(width: 440, height: 480), accessibility: true,
                                       inWindow: true) == 400, "a narrow window keeps the actions underneath")
        // The header and its padding (80) and three 60-pt actions 8 pt apart (196).
        #expect(Arrangement.actionsBeside(panelWidth: 640, maxHeight: 276, actions: 3))
        #expect(!Arrangement.actionsBeside(panelWidth: 640, maxHeight: 275, actions: 3), "the column would be cut")
        #expect(!Arrangement.actionsBeside(panelWidth: 480, maxHeight: 500, actions: 3))
        #expect(!Arrangement.actionsBeside(panelWidth: 640, maxHeight: 500, actions: 0))
    }

    /// Candidate 81 at the largest text size with the dock over the picture (gallery frame
    /// player-film-over-ax5-menu-subtitles): about 300 pt above the dock, the three actions
    /// wrapped to two rows under the tracks and the list was left 75 pt, so "Français" was cut
    /// through its second line. Now the actions stand beside the tracks: every action is whole,
    /// both tracks are whole, and a long list stops on a whole row.
    @Test(arguments: [2, 12])
    func standInDockSubtitlesAtTheLargestSizeKeepWholeTracksBesideWholeActions(tracks: Int) async throws {
        let cap: CGFloat = 300
        let (host, panel, _, presented) = try await open(LargestTextSubtitlesButton(tracks: tracks, cap: cap),
                                                         button: "Subtitles", size: .accessibility5)
        defer { host.close() }
        func isTrack(_ label: String) -> Bool { label.hasPrefix("Français") || label.hasPrefix("Track ") }
        let window = try #require(listWindow(presented, in: panel), "no list inside the panel")
        let buttons = SwiftUIViewDiagnosticHost.elements(presented).filter {
            $0.accessibilityTraits.contains(.button) && $0.accessibilityFrame.height > 0
        }
        let shown = buttons.filter { isTrack($0.accessibilityLabel ?? "") && $0.accessibilityFrame.intersects(window.insetBy(dx: 2, dy: 2)) }
        print("QA_LARGEST_SUBTITLES tracks=\(tracks) panel=\(panel) list=\(window) shown=\(shown.map { "\($0.accessibilityLabel ?? "")@\($0.accessibilityFrame)" })")
        #expect(panel.height <= cap + 1, "the panel is \(panel.height) pt, over its \(cap) pt cap")
        let cut = try cutAtRest(presented, panel: panel, isTrack: isTrack)
        #expect(cut.isEmpty, "cut at rest: \(cut)")
        #expect(shown.count >= 2, "the list shows \(shown.count) whole track(s)")
        #expect((shown.first?.accessibilityLabel ?? "").hasPrefix("Français"), "the chosen track isn't first")
        #expect(scrollsInside(presented) == (tracks > shown.count), "\(tracks) tracks, \(shown.count) shown")
        for name in ["All subtitles and tools", "Adjust subtitle timing", "Find subtitles online"] {
            let action = try #require(buttons.first { $0.accessibilityLabel == name }, "no \(name): \(host.menuText())").accessibilityFrame
            #expect(panel.insetBy(dx: -1, dy: -1).contains(action), "\(name) at \(action) is outside the panel \(panel)")
            #expect(action.height >= VPSpace.minTapTarget - 0.5 && action.width >= VPSpace.minTapTarget - 0.5, "\(name) is \(action.size)")
            #expect(action.minX >= window.maxX, "\(name) is not beside the tracks: \(action) and \(window)")
        }
    }

    /// Owner item 4 (candidate 75, acceptance case a): the now-playing details panel's synopsis
    /// ran 38 pt past its surface, because the List it used reports no row edges and the panel
    /// took its cap. In the window the details are whole blocks in a stack: an overflowing panel
    /// ends below a block, so nothing in it is partly outside at rest, and one that fits ends
    /// under its last block. The real PlayerMediaInformationView, a long synopsis, both sizes.
    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func standInDockTheDetailsPanelEndsBelowAWholeBlock(size: DynamicTypeSize) async throws {
        let synopsis = String(repeating: "A harbour town keeps its ferry running through a long winter "
            + "while the people who stay decide what is worth keeping. ", count: 4)
        let media = MediaItem(id: "harbor", type: .movie, title: "Harbor", year: 2010, overview: synopsis,
                              genres: ["Drama"], runtime: 100)
        let information = PlayerMediaInformation(title: "Harbor", episodeID: nil, episodeTitle: nil,
            details: PlayerMediaDetails(media: media, preview: MediaPreview(id: "harbor", type: .movie, title: "Harbor",
                                                                            year: 2010)),
            episode: nil, posterURL: nil, quality: "1080p", player: "VPStudio Player", warnings: [], notice: nil)
        let details = Shown { shown in PlayerBoundMenu(isPresented: shown, title: "About This Movie",
            interactionMinHeight: VPSpace.minTapTarget, presentationMinWidth: 348, presentationMaxWidth: 436,
            presentationMinHeight: 160, presentationMaxHeight: 440, stacksInWindow: true, placement: .above) {
                PlayerMediaInformationView(information: information)
            } label: { Text("Details").frame(width: 60, height: 60) } }
        let (host, panel, scrubber, presented) = try await open(details.environment(\.dynamicTypeSize, size),
                                                                button: "Details")
        defer { host.close() }
        let limit = PlayerDockPanelPlacement.maxHeight(dockTop: scrubber.minY - 12, gap: PlayerDockSpace.gap, captionBand: 0)
        let elements = SwiftUIViewDiagnosticHost.elements(presented).filter {
            $0.accessibilityFrame.height > 0 && $0.accessibilityLabel != PlayerDockPanelPlacement.accessibilityLabel
        }
        let cut: [String] = elements.filter {
            $0.accessibilityFrame.intersects(panel.insetBy(dx: 2, dy: 2))
                && !panel.insetBy(dx: -1, dy: -1).contains($0.accessibilityFrame)
        }.map { "\(($0.accessibilityLabel ?? "").prefix(30))@\($0.accessibilityFrame)" }
        let scrolls = scrollsInside(presented)
        print("QA_DETAILS_BLOCKS \(size) panel=\(panel) cap=\(limit) scrolls=\(scrolls) cut=\(cut)")
        #expect(elements.contains { ($0.accessibilityLabel ?? "").contains("harbour town") }, "no synopsis in the panel")
        #expect(panel.height <= limit + 1, "the details panel is taller than the room above the dock: \(panel.height) of \(limit)")
        #expect(cut.isEmpty, "details blocks partly outside the panel at rest: \(cut)")
        if !scrolls {
            let lowest = elements.filter { panel.insetBy(dx: -1, dy: -1).contains($0.accessibilityFrame) }
                .map(\.accessibilityFrame.maxY).max() ?? panel.minY
            #expect(panel.maxY - lowest <= 24, "\(panel.maxY - lowest) pt of empty surface under the last block")
        }
    }

    /// Subtitles at 1280 × 533, in a stand-in dock, at both sizes: with twelve tracks the panel
    /// stops short of the band, so the band above it is free, and the line, placed by the
    /// player's own rule for the panel's measured height, sits inside the band above the panel.
    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func standInDockTheSubtitlesPanelLeavesTheLineItsBand(size: DynamicTypeSize) async throws {
        let band = PlayerDockMenuCaptionPolicy.band(subtitlesOn: true, usesAccessibilityText: size.isAccessibilitySize)
        let (host, panel, scrubber, _) = try await open(SubtitlesButton(band: band).environment(\.dynamicTypeSize, size),
                                                        button: "Subtitles")
        defer { host.close() }
        let window = UIAccessibility.convertToScreenCoordinates(host.rootView.bounds, in: host.rootView)
        let base = PlayerChromeLayoutPolicy.captionInset(controlsVisible: true, dockBottomPadding: Self.dockPadding,
                                                         deckHeight: Self.deckHeight)
        let inset = PlayerDockMenuCaptionPolicy.inset(base: base, openMenuHeight: panel.height,
                                                      containerHeight: window.height, band: band)
        let lineBottom = window.maxY - inset
        print("QA_SUBTITLES_533 \(size) panel=\(panel) band=\(band) lineBottom=\(lineBottom)")
        #expect(panel.minY - window.minY >= band - 1, "the panel reaches into the band: \(panel), band \(band)")
        #expect(lineBottom <= panel.minY + 1, "the line is behind the panel: bottom \(lineBottom), panel \(panel)")
        #expect(lineBottom - window.minY >= band - 1, "the line has less than the band above it: \(lineBottom)")
        #expect(!panel.intersects(scrubber.insetBy(dx: 0, dy: 1)), "the panel covers the scrubber: \(panel) vs \(scrubber)")
    }
}
#endif
