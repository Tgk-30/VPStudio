import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import VPStudio

@Suite("Navigation Tour")
@MainActor
struct NavigationTourTests {
    private func browser() -> AppState {
        let state = AppState(testHooks: .init())
        state.isBootstrapping = false
        state.selectedTab = .downloads
        return state
    }

    private func unexpected(_ tab: SidebarTab, _ destination: SettingsDestination?) {
        Issue.record("Unexpected navigation to \(tab)")
    }

    @Test func tourIsOptInAndDistinctFromSetupOrTheWelcomeGuide() {
        let request = QuickJumpRequest()
        let original = request.id
        #expect(request.intent == .quickJump)
        request.startTour()
        let tour = request.id
        #expect(request.intent == .startTour && tour != original)
        request.open()
        #expect(request.intent == .quickJump && request.id != tour)
        let matches = QuickJump.results("navigation tour", preferences: .init(), canSaveTheme: false)
        #expect(matches == [.catalog("navigation tour"), .tour])
        #expect(QuickJump.results("", preferences: .init(), canSaveTheme: false).filter { $0 == .tour }.count == 1)
    }

    @Test func followingTheTourBothWaysDoesNotResetAnEpisodeOrSwitchTabs() throws {
        let state = browser()
        state.selectedTab = .search
        let show = MediaPreview(id: "tour-example", type: .series, title: "Show", seasonNumber: 2, episodeNumber: 6)
        state.openSearchDetail(show, initialAction: .browseEpisodes)
        let origin = try #require(QuickJumpOrigin(state))
        var tour = NavigationTour(origin: origin, preferences: .init())
        #expect(tour.stops == [.home, .search, .watchlist, .settings])
        for (step, position) in [(NavigationTour.Action.back, 0), (.next, 1), (.next, 2), (.back, 1), (.next, 2), (.next, 3)] {
            tour = try #require(tour.applying(step, current: origin, state: state, preferences: .init(), navigate: unexpected))
            #expect(tour.index == position)
        }
        #expect(tour.isLast)
        #expect(tour.applying(.next, current: origin, state: state, preferences: .init(), navigate: unexpected) == nil)
        #expect(tour.applying(.close, current: origin, state: state, preferences: .init(), navigate: unexpected) == nil)
        #expect(QuickJumpOrigin(state) == origin)
        #expect(state.selectedTab == .search && state.searchDetailSelection?.episodeNumber == 6)
        #expect(state.searchDetailInitialAction == .browseEpisodes && !state.isShowingSetup)
    }

    @Test func watchlistOpensTheLocalListOnlyOnExplicitActivation() throws {
        let state = browser()
        state.libraryActiveList = .history
        state.libraryDetailSelection = MediaPreview(id: "movie", type: .movie, title: "Example")
        let origin = try #require(QuickJumpOrigin(state))
        var prefs = VPNavigationPreferences()
        prefs.move(.library, by: -1)
        prefs.move(.library, by: -1)
        prefs.setVisible(false, for: .discover)
        let tour = NavigationTour(origin: origin, preferences: prefs)
        #expect(tour.stops == [.watchlist, .search, .settings])
        #expect(tour.stop.tab == .library && state.libraryActiveList == .history)
        var visited: [SidebarTab] = []
        let finished = tour.applying(.open, current: origin, state: state, preferences: prefs) { tab, setting in
            visited.append(tab)
            #expect(setting == nil)
            state.selectedTab = tab
        }
        #expect(finished == nil && visited == [.library])
        #expect(state.libraryActiveList == .watchlist && state.libraryDetailSelection == nil)
    }

    @Test func outlinedLibraryUsesTheSameActionWhileOtherTabsKeepNormalNavigation() throws {
        let state = browser()
        let request = QuickJumpRequest()
        let origin = try #require(QuickJumpOrigin(state))
        var prefs = VPNavigationPreferences()
        prefs.setVisible(false, for: .discover)
        prefs.setVisible(false, for: .search)
        let tour = NavigationTour(origin: origin, preferences: prefs)
        #expect(!request.handles(.library))
        request.tour = tour
        let handled = request.handles(.library)
        #expect(handled && request.intent == .openStop(tour))
        let replacement = NavigationTour(origin: origin, preferences: prefs)
        request.tour = replacement
        #expect(request.intent != .openStop(replacement))
        let switched = request.handles(.downloads)
        #expect(!switched && request.tour == nil)
    }

    @Test func allVisibilityCombinationsUseRealTargetsAndAlwaysHaveAnExit() throws {
        let state = browser()
        let origin = try #require(QuickJumpOrigin(state))
        for mask in 0..<64 {
            var prefs = VPNavigationPreferences()
            for (index, tab) in SidebarTab.mainTabs.enumerated() {
                prefs.setVisible(mask & (1 << index) != 0, for: tab)
            }
            let tour = NavigationTour(origin: origin, preferences: prefs)
            let expected = [SidebarTab.discover, .search, .library, .settings].filter(prefs.isVisible)
            #expect(tour.stops.map(\.tab) == expected)
            let commands = QuickJump.results("", preferences: prefs, canSaveTheme: false)
            for stop in tour.stops { #expect(commands.contains(stop.destination)) }
            #expect(tour.isLast == (expected.count == 1))
        }
    }

    @Test func aRetiredTourCannotReopenTheBrowserOrReviveHiddenDestinations() throws {
        let state = browser()
        let origin = try #require(QuickJumpOrigin(state))
        let tour = NavigationTour(origin: origin, preferences: .init())
        var prefs = VPNavigationPreferences()
        prefs.setVisible(false, for: .discover)
        #expect(!tour.isCurrent(origin, preferences: prefs))
        #expect(tour.applying(.open, current: origin, state: state, preferences: prefs, navigate: unexpected) == nil)
        #expect(tour.applying(.open, current: nil, state: state, preferences: .init(), navigate: unexpected) == nil)
        state.navigationResetID = UUID()
        #expect(!tour.isCurrent(QuickJumpOrigin(state), preferences: .init()))
        #expect(tour.applying(.open, current: origin, state: state, preferences: .init(), navigate: unexpected) == nil)
        #expect(state.selectedTab == .downloads)
    }

    @Test func pinnedControlsMustLeaveOneCompleteTabOrScrollWithTheRest() {
        let height = SidebarLayoutPolicy.mainViewportHeight(tabCount: 5, rowHeight: 120, spacing: 5,
            availableHeight: 400, hasEnvironments: true, chromeScale: 1.25)
        #expect(NavigationRailLayout(content: 620, viewport: height, widest: 120) == .shared)
        #expect(NavigationRailLayout(content: 620, viewport: 120, widest: 120) == .pinned)
        #expect(NavigationRailLayout(content: 620, viewport: 620, widest: 120) == .fitting)
        #expect(NavigationRailLayout(content: 0, viewport: 0, widest: 120) == .fitting)
        let width = BottomTabItemLayoutPolicy.viewportWidth(contentWidth: 980, availableWidth: 320,
            pinnedWidth: 160, horizontalPadding: 14, containerInset: 4, spacing: 8, separatorPadding: 3)
        #expect(NavigationRailLayout(content: 980, viewport: width, widest: 190) == .shared)
    }

    #if canImport(UIKit)
    @Test func tourCardsAndRealRailsAtRegularAndAccessibleSizes() throws {
        let state = browser()
        let origin = try #require(QuickJumpOrigin(state))
        let directory = ProcessInfo.processInfo.environment["VPSTUDIO_NAVIGATION_TOUR_OUTPUT"]
        func capture(_ view: some View, _ name: String, _ type: DynamicTypeSize = .large) throws -> CGSize {
            let content = view.padding(12).background(VPColor.abyss)
                .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, type)
            let image = try #require(ImageRenderer(content: content).uiImage)
            if let directory {
                try #require(image.pngData()).write(to: URL(fileURLWithPath: directory).appendingPathComponent(name + ".png"))
            }
            return image.size
        }
        let domain = "Tour.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = VPNavigationStore(defaults: defaults)
        var tour = NavigationTour(origin: origin, preferences: .init())
        let size = CGSize(width: 1400, height: 1100)
        for number in 1...4 {
            let card = NavigationTourCard(tour: tour) { _ in Issue.record("Unexpected action") }
            let tab = tour.stop.tab
            let dock = VPBottomTabBar(selectedTab: .constant(.downloads), opensEnvironmentPicker: false,
                onOpenEnvironmentPicker: {}, onTabSelection: { _ in }, availableSize: size, navigationStore: store)
            let rail = VPSidebarView(selectedTab: .constant(.downloads), opensEnvironmentPicker: false,
                onOpenEnvironmentPicker: {}, onTabSelection: { _ in }, availableSize: size, navigationStore: store)
            let bottom = VStack { card.frame(width: 462); dock }.environment(\.navigationTourTarget, tab)
            let side = HStack { rail; card.frame(width: 462) }.environment(\.navigationTourTarget, tab)
            let dockSize = try capture(bottom, "bottom-\(number)")
            let railSize = try capture(side, "side-\(number)")
            let large = try capture(card.frame(width: 350), "large-\(number)", .accessibility5)
            #expect(dockSize.width > 486 && dockSize.height > 220)
            #expect(railSize.width > 486 && railSize.height > 360)
            #expect(abs(large.width - 374) < 1)
            if !tour.isLast {
                tour = try #require(tour.applying(.next, current: origin, state: state, preferences: .init(), navigate: unexpected))
            }
        }

        var prefs = VPNavigationPreferences()
        prefs.move(.search, by: -1)
        prefs.setVisible(false, for: .discover)
        prefs.setVisible(false, for: .library)
        prefs.labels = .labels
        store.update { $0 = prefs }
        let custom = NavigationTour(origin: origin, preferences: prefs)
        let rail = VPSidebarView(selectedTab: .constant(.downloads), opensEnvironmentPicker: false,
            onOpenEnvironmentPicker: {}, onTabSelection: { _ in }, availableSize: size, navigationStore: store)
        let customRail = HStack {
            rail
            NavigationTourCard(tour: custom) { _ in Issue.record("Unexpected action") }.frame(width: 462)
        }
        .environment(\.navigationTourTarget, custom.stop.tab)
        _ = try capture(customRail, "custom")
        prefs.setVisible(false, for: .search)
        let only = NavigationTour(origin: origin, preferences: prefs)
        let last = NavigationTourCard(tour: only) { _ in Issue.record("Unexpected action") }
        let narrow = try capture(last.frame(width: 300), "settings-only", .accessibility5)
        #expect(abs(narrow.width - 324) < 1)
    }
    #endif
}
