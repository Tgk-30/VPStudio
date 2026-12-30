import Foundation
import Testing
@testable import VPStudio

@MainActor
@Suite("Quick Jump")
struct QuickJumpTests {
    private func browser() -> AppState {
        let state = AppState(testHooks: .init())
        state.isBootstrapping = false
        state.selectedTab = .discover
        return state
    }

    @Test func everyRouteIsUniqueAndVisibleInItsOwnRight() {
        let rows = QuickJump.results("", preferences: .init(), canSaveTheme: true, offersSimklCleanup: true)
        #expect(Set(rows).count == rows.count)
        for tab in SidebarTab.allCases { #expect(rows.contains(.tab(tab))) }
        for list in UserLibraryEntry.ListType.allCases { #expect(rows.contains(.list(list))) }
        for theme in VPInterfaceTheme.allCases { #expect(rows.contains(.theme(theme))) }
        for setting in SettingsNavigationCatalog.destinations(includingDebugOnly: false) where setting != .resetData {
            #expect(rows.contains(.setting(setting)))
        }
        #expect(!rows.contains(.setting(.resetData)))
        #expect(!rows.contains(.setting(.testMode)))
        #expect(rows.contains(.shortcuts))
        #expect(rows.contains(.welcome))
        #expect(rows.contains(.setup))
        #expect(!rows.contains(.catalog("")))
    }

    @Test func cleanupRequiresKnownStatusEvenIfThePaletteAlreadySelectedIt() throws {
        let state = browser()
        let origin = try #require(QuickJumpOrigin(state))
        let command = QuickJump.setting(.simkl)
        for query in ["", "Simkl"] {
            let unknown = QuickJump.results(query, preferences: .init(), canSaveTheme: false)
            #expect(!unknown.contains(command))
            let known = QuickJump.results(query, preferences: .init(), canSaveTheme: false, offersSimklCleanup: true)
            #expect(known.filter { $0 == command }.count == 1)
        }
        var opened: [SettingsDestination] = []
        for available in [false, true] {
            let performed = origin.perform(command, in: state, preferences: .init(), offersSimklCleanup: available) { _, item in
                if let item { opened.append(item) }
            }
            #expect(performed == available)
        }
        #expect(opened == [.simkl])
    }

    @Test func guideLinksAlwaysUseAnAvailableCommand() throws {
        for hidden in [true, false] {
            var prefs = VPNavigationPreferences()
            prefs.setVisible(!hidden, for: .search)
            prefs.setVisible(!hidden, for: .library)
            let commands = QuickJump.results("", preferences: prefs, canSaveTheme: false)
            for lesson in QuickJumpLesson.allCases {
                let links = lesson.links(prefs)
                #expect(!links.isEmpty)
                for link in links {
                    #expect(commands.contains(link))
                    let state = browser()
                    let origin = try #require(QuickJumpOrigin(state))
                    let used = origin.perform(link, in: state, preferences: prefs) { tab, _ in state.selectedTab = tab }
                    #expect(used)
                    #expect(state.isShowingSetup || state.selectedTab != .discover)
                }
            }
        }
        #expect(QuickJump.results("welcome tour", preferences: .init(), canSaveTheme: true).contains(.welcome))
    }

    @Test func changingThemePreservesPersonalEditsAndRefusesReadOnlyPreferences() throws {
        let domain = "QuickJump.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = VPAppearanceStore(defaults: defaults)
        var expected = VPAppearancePreferences()
        expected.accent = .green
        expected.density = .compact
        store.update { $0 = expected }
        for theme in VPInterfaceTheme.allCases {
            let changed = QuickJump.theme(theme).applyTheme(to: store)
            #expect(changed)
            expected.theme = theme
            #expect(VPAppearanceStore(defaults: defaults).preferences == expected)
        }
        let future = Data(#"{"version":999}"#.utf8)
        defaults.set(future, forKey: VPAppearanceStore.storageKey)
        let protected = VPAppearanceStore(defaults: defaults)
        let accepted = QuickJump.theme(.aurora).applyTheme(to: protected)
        #expect(!accepted)
        #expect(defaults.data(forKey: VPAppearanceStore.storageKey) == future)
    }

    @Test func commandsAndMovieTitlesCanHaveTheSameName() {
        let rows = QuickJump.results("  Home\n", preferences: .init(), canSaveTheme: true)
        #expect(rows.first == .catalog("Home"))
        #expect(rows.contains(.tab(.discover)))
        #expect(QuickJump.move(.catalog("Home"), by: -1, in: rows) == rows.last)
        #expect(QuickJump.move(rows.last, by: 1, in: rows) == rows.first)
        #expect(QuickJump.move(.setup, by: 1, in: rows) == rows[1])
        #expect(QuickJump.move(nil, by: -1, in: []) == nil)
    }

    @Test(arguments: ["Discover", "EXPLORE", "AVPlayer", "Settings captions", "recent watched", "theme Midnight", "Setup wizard", "hotkeys"])
    func searchMatchesOlderNamesAndEveryWord(_ term: String) throws {
        let expected: [String: QuickJump] = [
            "Discover": .tab(.discover), "EXPLORE": .tab(.search), "AVPlayer": .setting(.player),
            "Settings captions": .setting(.subtitles), "recent watched": .list(.history),
            "theme Midnight": .theme(.midnight), "Setup wizard": .setup, "hotkeys": .shortcuts
        ]
        let target = try #require(expected[term])
        #expect(QuickJump.results(term, preferences: .init(), canSaveTheme: true).contains(target))
    }

    @Test func preferencesAndReorderedDestinationsApplyAtUseAsWellAsAtDisplay() throws {
        var prefs = VPNavigationPreferences()
        prefs.order = ["calendar", "library", "search", "discover", "downloads"]
        prefs.setVisible(false, for: .search)
        prefs.setVisible(false, for: .library)
        let rows = QuickJump.results("", preferences: prefs, canSaveTheme: false)
        #expect(rows.first == .tab(.calendar))
        #expect(!rows.contains(.tab(.search)))
        #expect(!rows.contains(.tab(.library)))
        #expect(!rows.contains(.list(.history)))
        #expect(!rows.contains(.theme(.studio)))
        #expect(QuickJump.results("The Crossing", preferences: prefs, canSaveTheme: false).isEmpty)
        let state = browser()
        let origin = try #require(QuickJumpOrigin(state))
        let denied: [QuickJump] = [.tab(.search), .list(.history), .catalog("Secret"), .setting(.resetData), .setting(.testMode)]
        for command in denied {
            let acted = origin.perform(command, in: state, preferences: prefs) { _, _ in Issue.record("Unexpected route") }
            #expect(!acted)
        }
        #expect(state.searchViewModel.queryDraft.isEmpty)
        #expect(state.libraryActiveList == nil)
    }

    @Test func aDirectListJumpLeavesTheOtherTabsDetailAndEpisodeIntentAlone() throws {
        let state = browser()
        let item = MediaPreview(id: "series-test", type: .series, title: "Example", seasonNumber: 2, episodeNumber: 6)
        state.selectedTab = .search
        state.openSearchDetail(item, initialAction: .browseEpisodes)
        state.libraryDetailSelection = item
        let start = try #require(QuickJumpOrigin(state))
        let acted = start.perform(.list(.history), in: state, preferences: .init()) { tab, setting in
            #expect(setting == nil)
            state.selectedTab = tab
        }
        #expect(acted)
        #expect(state.selectedTab == .library)
        #expect(state.libraryActiveList == .history)
        #expect(state.libraryDetailSelection == nil)
        #expect(state.searchDetailSelection == item)
        #expect(state.searchDetailInitialAction == .browseEpisodes)
        let second = try #require(QuickJumpOrigin(state))
        second.perform(.tab(.search), in: state, preferences: .init()) { tab, _ in state.selectedTab = tab }
        #expect(state.selectedTab == .search)
        #expect(state.searchDetailSelection?.episodeNumber == 6)
        #expect(state.searchDetailInitialAction == .browseEpisodes)
        let stale = start.perform(.setup, in: state, preferences: .init()) { _, _ in Issue.record("Stale presentation") }
        #expect(!stale)
        #expect(!state.isShowingSetup)
    }

    @Test func settingsAndSetupUseDifferentPresentationPaths() throws {
        let state = browser()
        let start = try #require(QuickJumpOrigin(state))
        var destination: SettingsDestination?
        start.perform(.setting(.subtitles), in: state, preferences: .init()) { tab, setting in
            state.selectedTab = tab
            destination = setting
        }
        #expect(state.selectedTab == .settings)
        #expect(destination == .subtitles)
        #expect(!state.isShowingSetup)
        let second = try #require(QuickJumpOrigin(state))
        second.perform(.setup, in: state, preferences: .init()) { _, _ in Issue.record("Setup switched tabs") }
        #expect(state.isShowingSetup)
        #expect(QuickJumpOrigin(state) == nil)
    }

    @Test func browserLifecycleInvalidatesPendingCommands() throws {
        let state = browser()
        state.isBootstrapping = true
        #expect(QuickJumpOrigin(state) == nil)
        state.isBootstrapping = false
        let start = try #require(QuickJumpOrigin(state))
        state.navigationResetID = UUID()
        #expect(QuickJumpOrigin(state) != start)
        let next = try #require(QuickJumpOrigin(state))
        state.isMainWindowSuppressedForPlayer = true
        #expect(QuickJumpOrigin(state) == nil)
        state.isMainWindowSuppressedForPlayer = false
        let acted = next.perform(.catalog("A stale draft"), in: state, preferences: .init()) { _, _ in Issue.record("Unexpected navigation") }
        #expect(!acted)
        #expect(state.searchViewModel.quickJumpRevision == 0)
    }

    @Test func catalogIntentClearsOnlyTheDestinationAndChecksConfigurationFirst() throws {
        let state = browser()
        let item = MediaPreview(id: "old-test", type: .movie, title: "Old")
        state.libraryDetailSelection = item
        state.openSearchDetail(item, initialAction: .browseEpisodes)
        let start = try #require(QuickJumpOrigin(state))
        let term = "Bleach Thousand Year Blood Wars 2022 Season 2 Episode 4"
        start.perform(.catalog(" \(term) "), in: state, preferences: .init()) { tab, _ in state.selectedTab = tab }
        #expect(state.selectedTab == .search)
        #expect(state.libraryDetailSelection == item)
        #expect(state.searchDetailSelection == nil)
        #expect(state.searchDetailInitialAction == .none)
        #expect(state.searchViewModel.queryDraft == term)
        #expect(state.searchViewModel.catalogAccess == .checking)
        #expect(state.searchViewModel.submittedQuery.isEmpty)
        #expect(!state.searchViewModel.isSearching)
        #expect(state.searchViewModel.quickJumpRevision == 1)
    }

    @Test func staleOrFailedConfigurationCannotSendAJumpThroughTheLastProvider() async throws {
        let old = StubMetadataProvider()
        let fresh = StubMetadataProvider()
        let series = MediaPreview(id: "bleach-test", type: .series, title: "Bleach: Thousand-Year Blood War", year: 2022)
        await fresh.setSearchResult(.init(items: [series], page: 1, totalPages: 1, totalResults: 1))
        let model = SearchViewModel(metadataServiceFactory: { $0 == "new" ? fresh : old })
        let first = MetadataProviderConfiguration(omdbApiKey: "old")
        model.configure(configuration: first)
        let term = "Bleach Thousand Year Blood Wars 2022 Season 2 Episode 4"
        await model.restoreAfterNavigation(configurationLoader: {
            _ = model.prepareQuickJump(term)
            return first
        })
        #expect(model.catalogAccess == .checking)
        #expect(!model.isSearching)
        await model.restoreAfterNavigation(configurationLoader: { throw CancellationError() })
        #expect(model.catalogAccess == .checking)
        await model.restoreAfterNavigation(configurationLoader: { throw CocoaError(.fileReadUnknown) })
        #expect(model.catalogAccess == .checkFailed)
        #expect(model.submittedQuery.isEmpty)
        #expect(!model.isSearching)
        model.restoreAfterNavigation(configuration: .init(omdbApiKey: "new"))
        for _ in 0..<200 where model.isSearching { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!model.isSearching)
        #expect(model.submittedQuery == term)
        #expect(model.results == [series])
        let selected = model.episodeGuideDestination(for: series, committedQuery: term, generation: model.searchGeneration)
        #expect(selected?.seasonNumber == 2)
        #expect(selected?.episodeNumber == 4)
        let generation = model.searchGeneration
        model.restoreAfterNavigation(configuration: .init(omdbApiKey: "new"))
        #expect(model.searchGeneration == generation)
        #expect(model.recentSearches.isEmpty)
    }

    @Test func unavailableSearchLeavesTheLastExplicitDraftForDeviceSearchOnly() {
        let model = SearchViewModel(metadataServiceFactory: { _ in StubMetadataProvider() })
        _ = model.prepareQuickJump("First")
        _ = model.prepareQuickJump("Latest")
        let blank = model.prepareQuickJump("  ")
        #expect(!blank)
        #expect(model.quickJumpRevision == 2)
        model.restoreAfterNavigation(configuration: .init())
        #expect(model.catalogAccess == .needsSetup)
        #expect(model.queryDraft == "Latest")
        model.restoreAfterNavigation(configuration: .init(omdbApiKey: "new"))
        #expect(model.submittedQuery.isEmpty)
        #expect(!model.isSearching)
    }
}
