import Observation
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

#if os(visionOS)
/// The navigation ornament (owner, 2026-12-22): a squircle bar whose selected tab is a
/// squircle tile, three corner looks with concentric corners, tabs that are whole 60 pt
/// targets with no dead gap between neighbours, and labels that fit at the standard size.
/// The numbers are checked as numbers; the bar and the rail are mounted for their frames;
/// the tile is rendered for its shape. None of this shows the gaze highlight or the glass
/// itself: those need the headset.
@MainActor
@Suite("Navigation ornament craft", .serialized, .timeLimit(.minutes(5)))
struct NavOrnamentCraftTests {
    private func store() throws -> (VPNavigationStore, () -> Void) {
        let name = "nav-ornament-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        return (VPNavigationStore(defaults: defaults), {
            defaults.removePersistentDomain(forName: name)
            UserDefaults.standard.removeSuite(named: name)
        })
    }

    /// Where the bar really stands is in a window of its own, so only a frame shows it. This holds the choice: the edge
    /// that touches the page is the bar's right one in English and its left one in Arabic (U69).
    @Test func theSideBarHangsByItsInnerEdgeInBothDirections() {
        #expect(ContentView.sidebarContentAlignment(rightToLeft: false) == .trailing)
        #expect(ContentView.sidebarContentAlignment(rightToLeft: true) == .leading)
    }

    // MARK: Geometry, as numbers

    @Test func aPillIsBoxyASquircleOrACapsuleByTheCornerLook() {
        // In-between keeps the design tokens at the usual control sizes.
        #expect(abs(VPRadius.pill(60, corners: .standard) - 16) < 0.001)
        #expect(abs(VPRadius.pill(45, corners: .standard) - 12) < 0.001)
        #expect(VPRadius.pill(60, corners: .sharp) < 8)
        #expect(VPRadius.pill(60, corners: .round) == 30)
        for side in [CGFloat(36), 44, 60, 64, 72] {
            let boxy = VPRadius.pill(side, corners: .sharp), between = VPRadius.pill(side, corners: .standard)
            let circular = VPRadius.pill(side, corners: .round)
            #expect(boxy > 0 && boxy < between && between < circular && circular == side / 2, "\(side)")
        }
        // A tall control (several lines at the largest text sizes) stops at the limit's corner.
        for corners in VPInterfaceCorners.allCases {
            #expect(VPRadius.pill(160, corners: corners) == VPRadius.pill(VPRadius.pillThicknessLimit, corners: corners))
        }
        #expect(VPRadius.pill(0) == 0 && VPRadius.pill(-.infinity) == 0)
    }

    @Test func thePillShapeNeverExceedsACapsuleAndInsetsItsCorner() {
        let size = CGSize(width: 96, height: 64)
        #expect(VPPillShape(corners: .round).cornerRadius(in: size) == 32)
        #expect(abs(VPPillShape(corners: .standard).cornerRadius(in: size) - 64 * 4 / 15) < 0.001)
        // A fixed corner larger than half the short side is still only a capsule.
        #expect(VPPillShape(corners: .standard, radius: 80).cornerRadius(in: size) == 32)
        // Inset by 2: an explicit corner shrinks by the inset, as concentric corners do.
        #expect(VPPillShape(corners: .standard, radius: 20).inset(by: 2).cornerRadius(in: size) == 18)
        #expect(VPPillShape(corners: .standard).cornerRadius(in: .zero) == 0)
    }

    @Test func nestedCornersAreNeverTheSameNumber() {
        #expect(VPRadius.outer(16, gap: 6) == 22)
        #expect(VPRadius.inner(22, gap: 6) == 16)
        #expect(VPRadius.inner(4, gap: 6) == 0)
    }

    @Test(arguments: VPInterfaceCorners.allCases)
    func theRailAndItsTilesAreConcentric(corners: VPInterfaceCorners) {
        for scale in [CGFloat(1), 1.1, 1.25] {
            let rail = SidebarLayoutPolicy.railCornerRadius(corners: corners, chromeScale: scale)
            let tile = SidebarLayoutPolicy.tileCornerRadius(corners: corners, chromeScale: scale)
            let gap = (SidebarLayoutPolicy.railChromeInset + SidebarLayoutPolicy.tileGap) * scale
            #expect(abs(rail - tile - gap) < 0.001, "\(corners) at \(scale): rail \(rail), tile \(tile), gap \(gap)")
        }
        let rail = SidebarLayoutPolicy.railCornerRadius(corners: corners, chromeScale: 1)
        switch corners {
        case .standard: #expect(abs(rail - SidebarLayoutPolicy.cornerRadius) < 0.5, "\(rail)")
        case .round: #expect(rail == SidebarLayoutPolicy.resolvedRailWidth(chromeScale: 1) / 2, "the rail ends in a half circle")
        case .sharp: #expect(rail < SidebarLayoutPolicy.cornerRadius)
        }
    }

    /// The selected label is drawn semibold in a tile that stands 2 pt inside the tab on
    /// each side; the tab's width is measured from the medium weight. It must still fit.
    @Test(arguments: SidebarTab.allCases)
    func aSelectedLabelFitsItsTileAtTheStandardSize(tab: SidebarTab) {
        let title = NavigationLanguage.english.title(tab)
        let width = BottomTabItemLayoutPolicy.width(title: title, textSize: 12, minimumWidth: 72, chromeScale: 1)
        let drawn = (title as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: 12, weight: .semibold)]).width
        #expect(width - 2 * 2 >= drawn.rounded(.up) + 12, "\(title): tab \(width), label \(drawn)")
    }

    // MARK: Targets, mounted

    private func buttons(_ host: SwiftUIViewDiagnosticHost.LiveHost, _ names: [String]) -> [(name: String, frame: CGRect)] {
        let origin = host.rootView.accessibilityFrame.origin
        return names.compactMap { name in
            let element = SwiftUIViewDiagnosticHost.elements(host.rootView).first {
                let label = $0.accessibilityLabel ?? ""
                return (label == name || label.hasPrefix(name + ":") || label.hasPrefix(name + ",")) && $0.accessibilityTraits.contains(.button)
            }
            return element.map { (name, $0.accessibilityFrame.offsetBy(dx: -origin.x, dy: -origin.y)) }
        }
    }

    @Test func everyBottomTabIsAWholeTargetAndNeighboursTouch() async throws {
        let (navigationStore, removeSuite) = try store()
        defer { removeSuite() }
        let window = CGSize(width: 1_280, height: 300)
        let bar = VPBottomTabBar(selectedTab: .constant(.discover), opensEnvironmentPicker: false,
            onOpenEnvironmentPicker: {}, onTabSelection: { _ in }, settingsWarningCount: 1, calendarNewEpisodeCount: 3,
            availableSize: CGSize(width: 1_280, height: 780), navigationStore: navigationStore)
            .environment(IsolatedAppState.make())
            .environment(\.browsingExperience, .advanced)
            .environment(\.dynamicTypeSize, .large)
        let host = SwiftUIViewDiagnosticHost.LiveHost(bar, width: window.width, height: window.height)
        defer { host.close() }
        let names = ["Home", "Search", "Library", "Calendar", "Downloads", "Environments", "Settings"]
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { buttons(host, names).count == names.count },
                     "tabs found: \(buttons(host, names).map(\.name)); shown: \(host.accessibleText())")
        let tabs = buttons(host, names).sorted { $0.frame.minX < $1.frame.minX }
        print("NAV_ORNAMENT bar \(tabs.map { "\($0.name) \($0.frame)" })")
        #expect(tabs.map(\.name) == names, "order on screen")
        for tab in tabs {
            #expect(tab.frame.width >= VPSpace.minTapTarget - 0.5 && tab.frame.height >= VPSpace.minTapTarget - 0.5,
                    "\(tab.name) is \(tab.frame.size)")
        }
        for (left, right) in zip(tabs, tabs.dropFirst()) {
            let gap = right.frame.minX - left.frame.maxX
            #expect(abs(gap) <= 0.75, "\(gap) pt between \(left.name) and \(right.name): a pinch there presses nothing")
            #expect(abs(left.frame.minY - right.frame.minY) <= 0.5 && abs(left.frame.height - right.frame.height) <= 0.5)
        }
    }

    @Test func everyRailTabIsAWholeTargetAndNeighboursTouch() async throws {
        let (navigationStore, removeSuite) = try store()
        defer { removeSuite() }
        let window = CGSize(width: 1_280, height: 780)
        let rail = VPSidebarView(selectedTab: .constant(.discover), opensEnvironmentPicker: false,
            onOpenEnvironmentPicker: {}, onTabSelection: { _ in }, availableSize: window, navigationStore: navigationStore)
            .environment(IsolatedAppState.make())
            .environment(\.browsingExperience, .advanced)
            .environment(\.dynamicTypeSize, .large)
        let host = SwiftUIViewDiagnosticHost.LiveHost(rail, width: 400, height: window.height)
        defer { host.close() }
        // The rail itself; Environments has its own small rail under it.
        let names = ["Home", "Search", "Library", "Calendar", "Downloads", "Settings"]
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { buttons(host, names).count == names.count },
                     "tabs found: \(buttons(host, names).map(\.name)); shown: \(host.accessibleText())")
        let tabs = buttons(host, names).sorted { $0.frame.minY < $1.frame.minY }
        print("NAV_ORNAMENT rail \(tabs.map { "\($0.name) \($0.frame)" })")
        #expect(tabs.map(\.name) == names, "order on screen")
        for tab in tabs {
            #expect(tab.frame.width >= VPSpace.minTapTarget - 0.5 && tab.frame.height >= VPSpace.minTapTarget - 0.5,
                    "\(tab.name) is \(tab.frame.size)")
        }
        for (upper, lower) in zip(tabs, tabs.dropFirst()) {
            let gap = lower.frame.minY - upper.frame.maxY
            #expect(abs(gap) <= 0.75, "\(gap) pt between \(upper.name) and \(lower.name): a pinch there presses nothing")
        }
    }

    // MARK: The mark answers the press

    @MainActor @Observable final class Selection {
        var tab: SidebarTab = .discover
        var isShown = false
    }

    private struct SelectionBar: View {
        @Bindable var selection: Selection
        let store: VPNavigationStore

        var body: some View {
            VPBottomTabBar(selectedTab: $selection.tab, opensEnvironmentPicker: false, onOpenEnvironmentPicker: {},
                onTabSelection: { _ in }, availableSize: CGSize(width: 1_280, height: 780), navigationStore: store)
        }
    }

    private struct SelectionRail: View {
        @Bindable var selection: Selection
        let store: VPNavigationStore

        var body: some View {
            VPSidebarView(selectedTab: $selection.tab, opensEnvironmentPicker: false, onOpenEnvironmentPicker: {},
                onTabSelection: { _ in }, availableSize: CGSize(width: 1_280, height: 780), navigationStore: store)
        }
    }

    private struct FadingMark: View {
        let selection: Selection
        var body: some View {
            VPNavTabTile(isSelected: selection.isShown, shape: VPPillShape(corners: .standard))
                .frame(width: 96, height: 64)
                .frame(width: 200, height: 200)
        }
    }

    /// The accent marks inside `area` and how much of each shows, read from the layers the system is
    /// about to draw. Not from a picture: in this simulator a window can't draw itself into one
    /// (candidate 92: a mark at rest and a white backdrop both read as the empty dark picture).
    private func marks(_ host: SwiftUIViewDiagnosticHost.LiveHost, in area: CGRect) -> [Double] {
        host.rootView.setNeedsLayout()
        host.rootView.layoutIfNeeded()
        let root = host.rootView.layer
        var found: [Double] = []
        func walk(_ layer: CALayer, shown: Double) {
            guard !layer.isHidden else { return }
            let shown = shown * Double((layer.presentation() ?? layer).opacity)
            let frame = layer.convert(layer.bounds, to: root)
            let long = max(frame.width, frame.height), thin = min(frame.width, frame.height)
            if area.contains(CGPoint(x: frame.midX, y: frame.midY)), (2...6).contains(thin),
               abs(long / thin - VPNavTabTileStyle.markLength / VPNavTabTileStyle.markThickness) < 0.7 { found.append(shown) }
            for child in layer.sublayers ?? [] { walk(child, shown: shown) }
        }
        walk(root, shown: 1)
        return found
    }

    /// The marks in `area` the first time there is one at all, however faint.
    private func firstMarks(_ host: SwiftUIViewDiagnosticHost.LiveHost, in area: CGRect) async throws -> [Double] {
        let deadline = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadline {
            let now = marks(host, in: area)
            if !now.isEmpty { return now }
            try await Task.sleep(for: .milliseconds(5))
        }
        return []
    }

    /// The page behind a tab is built on the thread that would draw a fade, so a fading mark
    /// stalls while it is still empty and the press shows nothing (seen 85 to 283 ms on
    /// 2026-12-23). The mark is whole in the first frame, even inside a caller's animation.
    @Test(arguments: [false, true])
    func theMarkIsWholeInTheFirstFrameAfterThePress(rail: Bool) async throws {
        let (navigationStore, removeSuite) = try store()
        defer { removeSuite() }
        let selection = Selection()
        let view = Group {
            if rail { SelectionRail(selection: selection, store: navigationStore) }
            else { SelectionBar(selection: selection, store: navigationStore) }
        }
        .environment(IsolatedAppState.make())
        .environment(\.browsingExperience, .advanced)
        .environment(\.dynamicTypeSize, .large)
        let host = SwiftUIViewDiagnosticHost.LiveHost(view, width: rail ? 400 : 1_280, height: rail ? 780 : 300)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { buttons(host, ["Home", "Library"]).count == 2 },
                     "shown: \(host.accessibleText())")
        let tabs = buttons(host, ["Home", "Library"])
        let home = try #require(tabs.first { $0.name == "Home" }).frame
        let library = try #require(tabs.first { $0.name == "Library" }).frame
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { marks(host, in: home) == [1] },
                     "the mark under Home was not found at rest: \(marks(host, in: home))")
        #expect(marks(host, in: library).isEmpty)

        withAnimation(.linear(duration: 2)) { selection.tab = .library }
        let arrived = try await firstMarks(host, in: library), left = marks(host, in: home)
        print("NAV_ORNAMENT mark rail=\(rail) first frame library=\(arrived) home=\(left)")
        #expect(arrived == [1], "the mark is still arriving: \(arrived)")
        #expect(left.isEmpty, "the old mark is still leaving: \(left)")
    }

    /// VoiceOver reads "selected" from the button's trait, once, in the system's words and
    /// language. The label is the tab's name alone, in the dock and the rail, at both text sizes.
    @Test(arguments: [false, true], [DynamicTypeSize.large, .accessibility5])
    func theSelectedTabHasTheTraitAndNoTabSaysTheWord(rail: Bool, size: DynamicTypeSize) async throws {
        let (navigationStore, removeSuite) = try store()
        defer { removeSuite() }
        navigationStore.update { $0.labels = .labels }
        let selection = Selection()
        let view = Group {
            if rail { SelectionRail(selection: selection, store: navigationStore) }
            else { SelectionBar(selection: selection, store: navigationStore) }
        }
        .environment(IsolatedAppState.make())
        .environment(\.browsingExperience, .advanced)
        .environment(\.dynamicTypeSize, size)
        let host = SwiftUIViewDiagnosticHost.LiveHost(view, width: 1_280, height: 780)
        defer { host.close() }
        let titles = Set(SidebarTab.allCases.map(\.navigationTitle))
        func tabs() -> [NSObject] {
            SwiftUIViewDiagnosticHost.elements(host.rootView).filter {
                $0.accessibilityTraits.contains(.button) && titles.contains($0.accessibilityLabel ?? "")
            }
        }
        func selected() -> Set<String> {
            Set(tabs().filter { $0.accessibilityTraits.contains(.selected) }.compactMap(\.accessibilityLabel))
        }
        for tab in [SidebarTab.discover, .library, .settings] {
            selection.tab = tab
            #expect(await SwiftUIViewDiagnosticHost.waitUntil { selected() == [tab.navigationTitle] },
                    "\(tab.navigationTitle) should be the one selected tab: \(selected()) of \(tabs().map { $0.accessibilityLabel ?? "" })")
            #expect(tabs().count >= 6, "tabs found by their plain names: \(tabs().map { $0.accessibilityLabel ?? "" })")
            #expect(!host.accessibleText().contains { $0.localizedCaseInsensitiveContains("selected") }, "\(host.accessibleText())")
        }
    }

    /// The control for the mark's test: the same mark, allowed to fade, is seen faint first and whole
    /// at the end. Without the second half a measurement that sees nothing would pass here too.
    @Test func aFadeIsNotWholeInItsFirstFrame() async throws {
        let selection = Selection()
        let host = SwiftUIViewDiagnosticHost.LiveHost(FadingMark(selection: selection), width: 200, height: 200)
        defer { host.close() }
        let area = CGRect(x: 0, y: 0, width: 200, height: 200)
        #expect(marks(host, in: area).isEmpty)
        withAnimation(.linear(duration: 1)) { selection.isShown = true }
        let first = try await firstMarks(host, in: area)
        print("NAV_ORNAMENT fading mark first=\(first)")
        #expect(first.count == 1 && first[0] < 0.7, "this check can't see a fade: \(first)")
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { marks(host, in: area) == [1] },
                "the mark never became whole: \(marks(host, in: area))")
    }

    // MARK: The tile, rendered

    private struct Bitmap {
        let width: Int, height: Int, data: [UInt8]
        func at(_ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int) {
            let i = (min(max(y, 0), height - 1) * width + min(max(x, 0), width - 1)) * 4
            return (Int(data[i]), Int(data[i + 1]), Int(data[i + 2]))
        }
    }

    private static let backdrop = Color(red: 0.07, green: 0.06, blue: 0.09)

    private func bitmap(_ view: some View) throws -> Bitmap {
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, .dark).background(Self.backdrop))
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try #require(CGContext(data: &data, width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        // Drawn as it is: row 0 of a bitmap context's buffer is already the picture's top row.
        // (Run 84 showed the mark and the badge at the mirrored height: an extra flip here.)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Bitmap(width: image.width, height: image.height, data: data)
    }

    @Test func theBitmapReadsTopDown() throws {
        let picture = try bitmap(VStack(spacing: 0) { Color.white.frame(width: 20, height: 10); Color.black.frame(width: 20, height: 30) })
        #expect(picture.at(10, 3).r > 240 && picture.at(10, 30).r < 15, "row 0 isn't the top row: \(picture.at(10, 3)) \(picture.at(10, 30))")
    }

    private func differs(_ a: (r: Int, g: Int, b: Int), _ b: (r: Int, g: Int, b: Int), by amount: Int = 6) -> Bool {
        abs(a.r - b.r) > amount || abs(a.g - b.g) > amount || abs(a.b - b.b) > amount
    }

    /// 96 x 64: a point 6 pt in from the top leading corner is inside a squircle (corner
    /// about 17 pt) and a boxy tile, and outside a capsule (corner 32 pt).
    @Test func theSelectedTileIsASquircleByDefaultAndACapsuleOnlyInTheCircularLook() throws {
        func tile(_ corners: VPInterfaceCorners) throws -> Bitmap {
            try bitmap(VPNavTabTile(isSelected: true, shape: VPPillShape(corners: corners)).frame(width: 96, height: 64))
        }
        let empty = try bitmap(Color.clear.frame(width: 96, height: 64)).at(48, 32)
        let between = try tile(.standard), circular = try tile(.round), boxy = try tile(.sharp)
        print("NAV_ORNAMENT tile empty=\(empty) between corner=\(between.at(6, 6)) centre=\(between.at(48, 32)) circular corner=\(circular.at(6, 6)) boxy corner=\(boxy.at(6, 6))")
        #expect(differs(between.at(48, 32), empty), "the selected tile draws nothing at its centre")
        #expect(differs(between.at(6, 6), empty), "the in-between tile is not filled near its corner: it is rounder than a squircle")
        #expect(!differs(circular.at(6, 6), empty), "the circular tile is filled where a capsule is empty")
        #expect(differs(boxy.at(6, 6), empty) && differs(boxy.at(2, 2), empty), "the boxy tile's corner is cut away")
        #expect(!differs(between.at(1, 1), empty, by: 12), "the in-between tile has a square corner")
    }

    @Test func theSelectedTileCarriesAnAccentMarkAndAnUnselectedTabDrawsNothing() throws {
        let accent = try bitmap(VPColor.accentLight.frame(width: 8, height: 8)).at(4, 4)
        let bottom = try bitmap(VPNavTabTile(isSelected: true, shape: VPPillShape(corners: .standard)).frame(width: 96, height: 64))
        let leading = try bitmap(VPNavTabTile(isSelected: true, shape: VPPillShape(corners: .standard), mark: .leading)
            .frame(width: 70, height: 70))
        let markY = 64 - Int(VPNavTabTileStyle.markInset) - 2, markX = Int(VPNavTabTileStyle.markInset) + 1
        print("NAV_ORNAMENT mark accent=\(accent) bottom=\(bottom.at(48, markY)) fill=\(bottom.at(48, 32)) leading=\(leading.at(markX, 35))")
        #expect(!differs(bottom.at(48, markY), accent, by: 24), "no accent mark under the label: \(bottom.at(48, markY))")
        #expect(differs(bottom.at(48, 32), accent, by: 40), "the tile is an accent slab, not a mark")
        #expect(!differs(leading.at(markX, 35), accent, by: 24), "no accent mark on the rail tile's leading edge: \(leading.at(markX, 35))")
        let off = try bitmap(VPNavTabTile(isSelected: false, shape: VPPillShape(corners: .standard)).frame(width: 96, height: 64))
        let empty = try bitmap(Color.clear.frame(width: 96, height: 64))
        #expect(!differs(off.at(48, 32), empty.at(48, 32)) && !differs(off.at(48, markY), empty.at(48, markY)))
    }

    /// The marker hangs on the glyph's corner and leaves the glyph where it was. The marker
    /// is under an `if`, as in the dock and the rail: placed with guides inside the
    /// condition it sat inside the glyph instead (candidate 85, pixel (46, 22) empty).
    @Test func aBadgeSitsOnTheGlyphsCornerWithoutMovingTheGlyph() throws {
        func glyph(badged: Bool) -> some View {
            Color.white.frame(width: 20, height: 20)
                .tabBadgeOnGlyphCorner {
                    if badged { TabBadgeMarker(tab: .settings, calendarNewEpisodeCount: 0, dotSize: 10) }
                }
                .frame(width: 72, height: 64)
        }
        let plain = try bitmap(glyph(badged: false)), badged = try bitmap(glyph(badged: true))
        // The glyph square spans x 26..<46, y 22..<42 in both.
        #expect(!differs(plain.at(30, 36), badged.at(30, 36)) && !differs(plain.at(27, 40), badged.at(27, 40)), "the glyph moved")
        #expect(plain.at(30, 36).r > 240)
        // The dot's centre is half a point right of the glyph's trailing edge, on its top edge.
        let dot = badged.at(46, 22), warning = try bitmap(TabBadgePolicy.badgeColor(for: .settings).frame(width: 8, height: 8)).at(4, 4)
        print("NAV_ORNAMENT badge dot=\(dot) warning=\(warning)")
        #expect(!differs(dot, warning, by: 24), "no marker on the glyph's top trailing corner: \(dot)")
        #expect(differs(badged.at(46, 22), plain.at(46, 22)))
        // Above the glyph and beside it, where a marker inside the glyph never reaches.
        #expect(differs(badged.at(46, 18), plain.at(46, 18)) && differs(badged.at(50, 22), plain.at(50, 22)),
                "the marker is inside the glyph: \(badged.at(46, 18)) \(badged.at(50, 22))")
    }

    /// A long count lies further back over the glyph instead of leaving its tile.
    @Test func aLongCountStaysWithinItsReach() throws {
        #expect(TabBadgeMarker.overlap(width: 13, reach: 14) == TabBadgeMarker.glyphOverlap)
        #expect(TabBadgeMarker.overlap(width: 33, reach: 14) == 19)
        #expect(TabBadgeMarker.overlap(width: 33, reach: -4) == 33, "no room at all: the marker stays on the glyph")
        func glyph(count: Int, reach: CGFloat) -> some View {
            Color.white.frame(width: 20, height: 20)
                .tabBadgeOnGlyphCorner(reach: reach) {
                    TabBadgeMarker(tab: .calendar, calendarNewEpisodeCount: count, dotSize: 10)
                }
                .frame(width: 72, height: 64)
                .environment(\.dynamicTypeSize, .large)
        }
        let empty = try bitmap(Color.clear.frame(width: 72, height: 64))
        // The glyph's trailing edge is x 46; with 10 pt of reach nothing is drawn from x 56 on.
        let long = try bitmap(glyph(count: 132, reach: 10)), short = try bitmap(glyph(count: 3, reach: 10))
        func lastDrawn(_ picture: Bitmap) -> Int {
            (46..<72).last { x in (10..<34).contains { y in differs(picture.at(x, y), empty.at(x, y)) } } ?? 0
        }
        print("NAV_ORNAMENT count reach long=\(lastDrawn(long)) short=\(lastDrawn(short))")
        #expect(lastDrawn(long) >= 52 && lastDrawn(long) <= 56, "99+ ends at x \(lastDrawn(long)), its reach ends at 56")
        #expect(lastDrawn(short) >= 52 && lastDrawn(short) <= 56, "a short count ends at x \(lastDrawn(short))")
        // With room to spare a short count keeps the usual overlap: 6 pt back over the glyph
        // (x 40), so the glyph shows at x 38 and the marker covers it at x 44.
        let roomy = try bitmap(glyph(count: 3, reach: 24))
        #expect(roomy.at(38, 24).r > 240 && roomy.at(38, 24).b > 240, "the marker lies more than 6 pt back: \(roomy.at(38, 24))")
        #expect(roomy.at(44, 24).r < 200, "the marker doesn't reach back over the glyph: \(roomy.at(44, 24))")
    }
}
#endif
