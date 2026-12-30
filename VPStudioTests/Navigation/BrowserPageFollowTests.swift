import QuartzCore
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

// A press on the tab bar is answered at once: the bar marks the tab, and the page follows
// one turn later (`BrowserPageFollow`). Mounted here with the app's own tab bar and tab
// hosts and stand-in pages. Most tests hold that turn back and let it go by hand, so what
// is on screen between the press and the page can be looked at for as long as it takes.
// What this does not show: the time between the two on a screen (that is the bench's), or
// the bar in its ornament (here it stands under the pages in one window).

/// The turn after a press, held until the test lets it run.
@MainActor
private final class HeldTurn {
    private(set) var waiting: [@MainActor () -> Void] = []
    func hold(_ change: @escaping @MainActor () -> Void) { waiting.append(change) }
    func run() {
        let now = waiting
        waiting = []
        now.forEach { $0() }
    }
}

/// What the browser did. Not observed: writing it from a page never evaluates a view.
@MainActor
private final class PageLog {
    /// Every tab whose page was asked for, in order, repeats left out.
    var asked: [SidebarTab] = []
    var homeInFront: [Bool] = []
    var homes = Set<UUID>()
    /// What the hosts told the window that is on screen.
    var shown: [SidebarTab?] = []
    /// What the other pages were told about being on screen.
    var toldShown = Set<Bool?>()
}

private struct SettingsPage: Hashable { let name: String }

private struct HomePage: View {
    @Environment(AppState.self) private var state
    @Environment(\.browserHomeIsInFront) private var isInFront
    @State private var token = UUID()
    let log: PageLog

    var body: some View {
        Text("Page \(SidebarTab.discover.rawValue)")
            .onChange(of: isInFront, initial: true) { _, now in
                log.homeInFront.append(now)
                log.homes.insert(token)
            }
            .navigationDestination(item: state.retainedBrowserDestination(.discover, \.discoverDetailRoute)) {
                Text("Opened \($0.preview.title)")
            }
    }
}

private struct OtherPage: View {
    @Environment(AppState.self) private var state
    @Environment(\.browserPageIsShown) private var isShown
    let tab: SidebarTab
    let log: PageLog

    var body: some View {
        let _ = log.toldShown.insert(isShown)
        let text = Text("Page \(tab.rawValue)")
        switch tab {
        case .search:
            text.navigationDestination(item: state.retainedBrowserDestination(.search, \.searchDetailSelection)) { Text("Opened \($0.title)") }
        case .calendar:
            text.navigationDestination(item: state.retainedBrowserDestination(.calendar, \.calendarDetailSelection)) { Text("Opened \($0.title)") }
        case .settings:
            text.navigationDestination(for: SettingsPage.self) { Text("Settings page \($0.name)") }
        default: text
        }
    }
}

/// The browser as `ContentView` puts it together: the hosts, the bar, and what a press does
/// (`selectRootTab`: the settings path is emptied and the tab changes in one transaction).
private struct Browser: View {
    @Environment(AppState.self) private var state
    let log: PageLog
    let turn: HeldTurn?
    let reduceMotion: Bool
    let navigation: VPNavigationStore
    /// A settings page to open with the next press of Settings, as Quick Jump does.
    let jump: SettingsPage?
    @State private var path = NavigationPath()

    var body: some View {
        @Bindable var state = state
        VStack(spacing: 0) {
            BrowserTabHosts(rootPath: $path, homeModel: state.discoverViewModel, retention: BrowserHomeRetention(isEnabled: true),
                            followsPress: true, follow: { change in
                                if let turn { turn.hold(change) } else { BrowserPageFollow.afterTheMark(change) }
                            }, onShown: { log.shown.append($0) }, home: HomePage(log: log)) { tab in
                let _ = { if log.asked.last != tab { log.asked.append(tab) } }()
                OtherPage(tab: tab, log: log)
            }
            VPBottomTabBar(selectedTab: $state.selectedTab, opensEnvironmentPicker: false, onOpenEnvironmentPicker: {},
                           onTabSelection: { tab in
                               withTransaction(TabTransitionPolicy(reduceMotion: reduceMotion).selectionTransaction) {
                                   path = NavigationPath()
                                   state.selectedTab = tab
                               }
                           }, availableSize: CGSize(width: 1_280, height: 800), navigationStore: navigation)
        }
        .onChange(of: state.selectedTab) { _, tab in
            if tab == .settings, let jump { path.append(jump) }
        }
    }
}

@MainActor
@Suite("A pressed tab is marked before its page", .serialized, .timeLimit(.minutes(3)))
struct BrowserPageFollowTests {
    @MainActor private final class Mounted {
        let state: AppState
        let log = PageLog()
        let turn: HeldTurn?
        let host: SwiftUIViewDiagnosticHost.LiveHost
        private let defaults: UserDefaults
        private let suite: String

        @MainActor init(_ first: SidebarTab, held: Bool = true, reduceMotion: Bool = false, jump: String? = nil) throws {
            suite = "VPStudio.PageFollowTests.\(UUID())"
            defaults = try #require(UserDefaults(suiteName: suite))
            let navigation = VPNavigationStore(defaults: defaults)
            navigation.update {
                $0.labels = .labels
                for tab in SidebarTab.allCases { $0.setVisible(true, for: tab) }
            }
            state = IsolatedAppState.make()
            state.selectedTab = first
            turn = held ? HeldTurn() : nil
            host = SwiftUIViewDiagnosticHost.LiveHost(
                Browser(log: log, turn: turn, reduceMotion: reduceMotion, navigation: navigation,
                        jump: jump.map(SettingsPage.init)).environment(state),
                width: 1_280, height: 800)
        }

        @MainActor var text: [String] { host.accessibleText() }
        @MainActor func shows(_ label: String) -> Bool { text.contains { $0 == label || $0.hasPrefix(label + ":") } }
        @MainActor func page(_ tab: SidebarTab) -> Bool { shows("Page \(tab.rawValue)") }
        /// The tab the bar marks carries the system's selected trait, and no other does. The only
        /// place in this file that knows how the bar says so: change it here if the bar changes.
        @MainActor func marks(_ tab: SidebarTab) -> Bool {
            let titles = Set(SidebarTab.allCases.map(\.navigationTitle))
            let marked = SwiftUIViewDiagnosticHost.elements(host.rootView)
                .filter { $0.accessibilityTraits.contains([.button, .selected]) }
                .compactMap(\.accessibilityLabel).filter(titles.contains)
            return Set(marked) == [tab.navigationTitle]
        }
        @MainActor func press(_ tab: SidebarTab) -> Bool { host.activate(tab.navigationTitle) }
        @MainActor func close() {
            host.close()
            defaults.removePersistentDomain(forName: suite)
        }
    }

    private func until(_ condition: () -> Bool) async -> Bool {
        await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5), condition)
    }

    /// (a), (c) and (f): the same with Reduce Motion, which only changes the press's transaction.
    @Test(arguments: [false, true])
    func thePressIsMarkedWhileTheOldPageIsUpAndThePageFollowsInTheNextTurn(reduceMotion: Bool) async throws {
        let browser = try Mounted(.discover, reduceMotion: reduceMotion)
        defer { browser.close() }
        let turn = try #require(browser.turn)
        try #require(await until { browser.page(.discover) && browser.marks(.discover) }, "\(browser.text)")
        #expect(turn.waiting.isEmpty, "the first page waited for a turn")
        #expect(browser.log.homeInFront == [true])

        try #require(browser.press(.library))
        try #require(await until { browser.marks(.library) }, "the bar did not mark the pressed tab: \(browser.text)")
        // Between the press and its page. Time passes here on purpose: nothing but the held turn may change it.
        try await Task.sleep(for: .milliseconds(200))
        #expect(turn.waiting.count == 1)
        #expect(browser.page(.discover) && !browser.page(.library), "\(browser.text)")
        #expect(browser.log.asked.isEmpty, "Library was built before the turn")
        #expect(browser.log.homeInFront == [true], "Home was told it had left while it was still on screen")
        #expect(browser.log.shown == [.discover], "the window was told of the page before it was on screen")

        turn.run()
        #expect(await until { browser.page(.library) && !browser.page(.discover) }, "\(browser.text)")
        #expect(browser.marks(.library))
        #expect(await until { browser.log.homeInFront == [true, false] })
        #expect(browser.log.shown == [.discover, .library])
        #expect(browser.log.toldShown == [true])

        // Back to the kept Home: the same order, and Home is not told a turn early.
        try #require(browser.press(.discover))
        try #require(await until { browser.marks(.discover) }, "\(browser.text)")
        try await Task.sleep(for: .milliseconds(200))
        #expect(browser.page(.library) && !browser.page(.discover), "\(browser.text)")
        #expect(browser.log.homeInFront == [true, false], "Home was told it was in front while Library was on screen")
        turn.run()
        #expect(await until { browser.page(.discover) && !browser.page(.library) }, "\(browser.text)")
        #expect(await until { browser.log.homeInFront == [true, false, true] })
        #expect(browser.log.homes.count == 1, "Home was rebuilt")
    }

    /// (b), with the turn held and with the app's own.
    @Test(arguments: [true, false])
    func threePressesInOneTurnShowTheLastAndNeverBuildTheOthers(held: Bool) async throws {
        let browser = try Mounted(.discover, held: held)
        defer { browser.close() }
        try #require(await until { browser.page(.discover) }, "\(browser.text)")
        for tab in [SidebarTab.library, .calendar, .settings] { try #require(browser.press(tab)) }
        try #require(await until { browser.marks(.settings) }, "\(browser.text)")
        browser.turn?.run()
        #expect(await until { browser.page(.settings) }, "\(browser.text)")
        try await Task.sleep(for: .milliseconds(200))
        browser.turn?.run()
        #expect(browser.page(.settings) && browser.marks(.settings))
        #expect(browser.log.asked == [.settings], "built on the way: \(browser.log.asked)")
    }

    /// Presses that reach the browser in updates of their own, before the page has followed.
    @Test func aSecondPressBeforeThePageHasFollowedReplacesTheFirstAndOneTakenBackChangesNothing() async throws {
        let browser = try Mounted(.discover)
        defer { browser.close() }
        let turn = try #require(browser.turn)
        try #require(await until { browser.page(.discover) }, "\(browser.text)")
        browser.state.selectedTab = .library
        try #require(await until { turn.waiting.count == 1 })
        browser.state.selectedTab = .calendar
        try #require(await until { turn.waiting.count == 2 })
        turn.run()
        #expect(await until { browser.page(.calendar) }, "\(browser.text)")
        #expect(browser.log.asked == [.calendar])

        browser.state.selectedTab = .discover
        try #require(await until { turn.waiting.count == 1 })
        browser.state.selectedTab = .calendar
        try #require(await until { browser.marks(.calendar) })
        turn.run()
        try await Task.sleep(for: .milliseconds(200))
        #expect(browser.page(.calendar) && !browser.page(.discover), "\(browser.text)")
        #expect(browser.log.homeInFront == [true, false], "Home came forward for a press that was taken back")
    }

    private func title(_ id: String) -> MediaPreview {
        MediaPreview(id: id, type: .movie, title: id, year: 2026, posterPath: nil, backdropPath: nil, tmdbId: 9_301)
    }

    /// (d): a title page set together with its tab.
    @Test func aTitleSetTogetherWithATabOpensOnThatTab() async throws {
        let browser = try Mounted(.discover)
        defer { browser.close() }
        let turn = try #require(browser.turn), state = browser.state
        try #require(await until { browser.page(.discover) }, "\(browser.text)")

        state.searchDetailSelection = title("Harbor Lights")
        state.selectedTab = .search
        try #require(await until { browser.marks(.search) })
        #expect(browser.page(.discover), "\(browser.text)")
        turn.run()
        #expect(await until { browser.shows("Opened Harbor Lights") }, "\(browser.text)")
        #expect(state.searchDetailSelection != nil)

        state.calendarDetailSelection = title("Salt Road")
        state.selectedTab = .calendar
        try #require(await until { browser.marks(.calendar) })
        #expect(browser.shows("Opened Harbor Lights"), "the page being left lost its title early: \(browser.text)")
        turn.run()
        #expect(await until { browser.shows("Opened Salt Road") }, "\(browser.text)")
        // The page that left must not take its title with it: it is there on the way back.
        #expect(state.searchDetailSelection != nil && state.calendarDetailSelection != nil)

        // Home, kept behind the others, opens its title in the Home that was kept.
        state.discoverDetailRoute = DiscoverNavigationPolicy.browseRoute(for: title("North Pier"))
        state.selectedTab = .discover
        try #require(await until { browser.marks(.discover) })
        turn.run()
        #expect(await until { browser.shows("Opened North Pier") }, "\(browser.text)")
        #expect(browser.log.homes.count == 1, "the kept Home was dropped for a title of its own")
        #expect(state.discoverDetailRoute != nil)
    }

    /// The system's own Back on the page over a tab's root, as its bar button or a swipe sends it.
    private func goBack(_ browser: Mounted) -> Bool {
        func stacks(_ controller: UIViewController?) -> [UINavigationController] {
            guard let controller else { return [] }
            return ((controller as? UINavigationController).map { [$0] } ?? []) + controller.children.flatMap(stacks)
        }
        let stack = stacks(browser.host.rootView.window?.rootViewController).first { $0.viewControllers.count > 1 }
        return stack?.popViewController(animated: false) != nil
    }

    /// Home does not work out its page for a change of tab, so a title over it is left through
    /// a Back it made before two of them: here a press taken back before its page had followed.
    @Test func aTitleOverHomeStillGoesBackAfterAPressThatWasTakenBack() async throws {
        let browser = try Mounted(.discover)
        defer { browser.close() }
        let turn = try #require(browser.turn), state = browser.state
        try #require(await until { browser.page(.discover) }, "\(browser.text)")
        state.discoverDetailRoute = DiscoverNavigationPolicy.browseRoute(for: title("North Pier"))
        try #require(await until { browser.shows("Opened North Pier") }, "\(browser.text)")
        state.selectedTab = .library
        try #require(await until { turn.waiting.count == 1 })
        state.selectedTab = .discover
        try #require(await until { browser.marks(.discover) })
        turn.run()
        try await Task.sleep(for: .milliseconds(200))
        #expect(browser.shows("Opened North Pier") && browser.log.homes.count == 1, "\(browser.text)")
        try #require(goBack(browser), "no page to go back from")
        #expect(await until { state.discoverDetailRoute == nil && browser.page(.discover) },
                "Back left \(state.discoverDetailRoute == nil ? "no" : "the") title behind: \(browser.text)")
    }

    /// A kept Home that comes back after two other tabs shows its own page, and a title opened
    /// from it goes back to it.
    @Test func aKeptHomeComesBackToItsPageAndATitleFromItGoesBackThere() async throws {
        let browser = try Mounted(.discover)
        defer { browser.close() }
        let turn = try #require(browser.turn), state = browser.state
        try #require(await until { browser.page(.discover) }, "\(browser.text)")
        let stamp = state.homeNavigationRevision
        for tab in [SidebarTab.library, .settings, .discover] {
            state.selectedTab = tab
            try #require(await until { turn.waiting.count == 1 })
            turn.run()
            try #require(await until { browser.page(tab) }, "\(browser.text)")
        }
        #expect(browser.log.homes.count == 1, "Home was rebuilt")
        #expect(state.homeNavigationRevision == stamp, "a kept Home was reported gone")
        state.discoverDetailRoute = DiscoverNavigationPolicy.browseRoute(for: title("North Pier"))
        try #require(await until { browser.shows("Opened North Pier") }, "\(browser.text)")
        try #require(goBack(browser), "no page to go back from")
        #expect(await until { state.discoverDetailRoute == nil && browser.page(.discover) }, "\(browser.text)")
        #expect(browser.log.homes.count == 1, "Home was rebuilt")
    }

    /// A Home left with a title over it is taken away and built again: the title is still there,
    /// nothing the old Home sends closes it, and the new one goes back from it.
    @Test func aTitleLeftOverHomeIsThereOnReturnAndGoesBack() async throws {
        let browser = try Mounted(.discover)
        defer { browser.close() }
        let turn = try #require(browser.turn), state = browser.state
        state.discoverDetailRoute = DiscoverNavigationPolicy.browseRoute(for: title("North Pier"))
        try #require(await until { browser.shows("Opened North Pier") }, "\(browser.text)")
        let stamp = state.homeNavigationRevision
        state.selectedTab = .library
        try #require(await until { turn.waiting.count == 1 })
        #expect(state.homeNavigationRevision == stamp, "Home was reported gone while it was still on screen")
        turn.run()
        try #require(await until { browser.page(.library) }, "\(browser.text)")
        // Without this report a late Back from the Home that left closes the title below.
        #expect(await until { state.homeNavigationRevision > stamp }, "nothing said that Home was taken away")
        state.selectedTab = .discover
        try #require(await until { turn.waiting.count == 1 })
        turn.run()
        try #require(await until { browser.shows("Opened North Pier") }, "\(browser.text)")
        try await Task.sleep(for: .milliseconds(300))
        #expect(state.discoverDetailRoute != nil && browser.shows("Opened North Pier"), "\(browser.text)")
        #expect(browser.log.homes.count == 2, "Home was kept with a title over it")
        try #require(goBack(browser), "no page to go back from")
        #expect(await until { state.discoverDetailRoute == nil && browser.page(.discover) }, "\(browser.text)")
    }

    /// (d): a title opened above Home from the player's end card changes no tab, so nothing waits.
    @Test func aTitleOpenedAboveHomeWithoutAPressDoesNotWait() async throws {
        let browser = try Mounted(.discover)
        defer { browser.close() }
        try #require(await until { browser.page(.discover) }, "\(browser.text)")
        browser.state.discoverDetailRoute = DiscoverNavigationPolicy.browseRoute(for: title("North Pier"))
        #expect(await until { browser.shows("Opened North Pier") }, "\(browser.text)")
        #expect(browser.turn?.waiting.isEmpty == true)
    }

    /// (d): Quick Jump opens a settings page together with the tab. The settings path is
    /// emptied and filled in the turn of the press; only Settings itself may show it.
    @Test func aSettingsPageSetWithTheTabOpensThereAndTheOneBeingLeftStaysUpUntilItsPageGoes() async throws {
        let browser = try Mounted(.library, jump: "Playback")
        defer { browser.close() }
        let turn = try #require(browser.turn)
        try #require(await until { browser.page(.library) }, "\(browser.text)")

        try #require(browser.press(.settings))
        try #require(await until { browser.marks(.settings) })
        try await Task.sleep(for: .milliseconds(200))
        #expect(browser.page(.library) && !browser.shows("Settings page Playback"), "\(browser.text)")
        turn.run()
        #expect(await until { browser.shows("Settings page Playback") }, "\(browser.text)")

        // Leaving: the press empties the path, but the settings page must not fold up on screen first.
        try #require(browser.press(.library))
        try #require(await until { browser.marks(.library) })
        try await Task.sleep(for: .milliseconds(200))
        #expect(browser.shows("Settings page Playback"), "the page being left went back to its root: \(browser.text)")
        turn.run()
        #expect(await until { browser.page(.library) && !browser.shows("Settings page Playback") }, "\(browser.text)")
    }

    /// (e): a relaunch opens on the saved tab, in the first frame, without building Home.
    @Test func theTabTheAppOpensOnIsThereAtOnce() async throws {
        let browser = try Mounted(.library)
        defer { browser.close() }
        #expect(await until { browser.page(.library) && browser.marks(.library) }, "\(browser.text)")
        #expect(browser.turn?.waiting.isEmpty == true)
        #expect(browser.log.homes.isEmpty)
    }

    /// Erasing all data replaces the page at once: the page being erased is not built again empty.
    @Test func aResetDoesNotWaitForATurn() async throws {
        let browser = try Mounted(.library)
        defer { browser.close() }
        try #require(await until { browser.page(.library) }, "\(browser.text)")
        browser.state.selectedTab = .discover
        browser.state.navigationResetID = UUID()
        #expect(await until { browser.page(.discover) && !browser.page(.library) }, "\(browser.text)")
        #expect(browser.turn?.waiting.isEmpty == true)
    }

    /// The app's own turn: whatever was waiting to be laid out has been, before the page's change runs.
    @Test func theAppsOwnTurnComesAfterThePressHasBeenLaidOut() async throws {
        final class Mark: UIView {
            var laidOut: () -> Void = {}
            override func layoutSubviews() { super.layoutSubviews(); laidOut() }
        }
        let scene = try #require(VisibleTestWindow.scene)
        let window = UIWindow(windowScene: scene)
        let controller = UIViewController()
        window.rootViewController = controller
        window.frame = CGRect(x: 0, y: 0, width: 320, height: 200)
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        let mark = Mark(frame: controller.view.bounds)
        controller.view.addSubview(mark)
        CATransaction.flush()

        var order: [String] = []
        mark.laidOut = { order.append("mark") }
        mark.setNeedsLayout()
        BrowserPageFollow.afterTheMark { order.append("page") }
        #expect(order.isEmpty, "the page came in the turn of the press")
        #expect(await until { order.contains("page") })
        #expect(order == ["mark", "page"])
    }

    @Test func thePageShownIsTheOneOnScreenUntilItsTurn() {
        let reset = UUID()
        func id(_ tab: SidebarTab, _ reset: UUID) -> RootNavigationContentIdentity { .init(tab: tab, resetID: reset) }
        let home = id(.discover, reset), library = id(.library, reset)
        #expect(BrowserPageFollow.page(shown: nil, pressed: library, followsPress: true) == library)
        #expect(BrowserPageFollow.page(shown: home, pressed: library, followsPress: true) == home)
        #expect(BrowserPageFollow.page(shown: home, pressed: library, followsPress: false) == library)
        let erased = id(.discover, UUID())
        #expect(BrowserPageFollow.page(shown: library, pressed: erased, followsPress: true) == erased)
    }

    @Test func thePageFollowsUnlessALaunchSaysZero() {
        func follows(_ values: [String: String]) -> Bool {
            QARuntimeOptions.pageFollowsPress(from: QARuntimeOptions.EnvironmentSnapshot(values))
        }
        #expect(follows([:]) && follows(["VPSTUDIO_QA_PAGE_FOLLOWS_PRESS": "1"]))
        #expect(!follows(["VPSTUDIO_QA_PAGE_FOLLOWS_PRESS": "0"]))
        #expect(!follows(["SIMCTL_CHILD_VPSTUDIO_QA_PAGE_FOLLOWS_PRESS": " 0 "]))
    }
}
