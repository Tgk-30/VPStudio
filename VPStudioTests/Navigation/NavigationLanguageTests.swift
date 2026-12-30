import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import VPStudio

@MainActor
@Suite("Navigation language")
struct NavigationLanguageTests {
    #if os(visionOS)
    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func shortListAndSearchLabelsStillHaveFullTargets(size: DynamicTypeSize) async throws {
        let controls = VStack(spacing: 16) {
            LibraryNavigationPicker(selectedList: .constant(.watchlist))
            SearchContentTypePicker(selectedType: .movie, isBrowsing: false, onSelect: { _ in })
        }
        .environment(\.vpLanguage, .english)
        .environment(\.dynamicTypeSize, size)
        let host = SwiftUIViewDiagnosticHost.LiveHost(controls, width: 840, height: 520)
        defer { host.close() }
        let labels = ["Watchlist", "Favorites", "History", "All", "Movies", "TV Shows"]
        let ready = await SwiftUIViewDiagnosticHost.waitUntil {
            let elements = SwiftUIViewDiagnosticHost.elements(host.rootView)
            return labels.allSatisfy { name in
                elements.contains { $0.accessibilityLabel == name && $0.accessibilityFrame.width > 0 }
            }
        }
        try #require(ready)
        let elements = SwiftUIViewDiagnosticHost.elements(host.rootView)
        for name in labels {
            let frame = try #require(elements.first { $0.accessibilityLabel == name }?.accessibilityFrame)
            #expect(frame.width >= 60 && frame.height >= 60, "\(name) has \(frame) at \(size)")
        }
    }

    /// U58: the bar hangs outside the window, where the window's direction does not reach it. Only the language does.
    @Test(.timeLimit(.minutes(1)), arguments: [NavigationLanguage.arabic, .english])
    func theBottomBarFollowsTheLanguagesDirection(language: NavigationLanguage) async throws {
        let domain = "Languages.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let bar = VPBottomTabBar(selectedTab: .constant(.discover), opensEnvironmentPicker: false, onOpenEnvironmentPicker: {},
                                 onTabSelection: { _ in }, availableSize: CGSize(width: 1_300, height: 800),
                                 navigationStore: VPNavigationStore(defaults: defaults))
            .modifier(NavigationLanguageDirection())
            .environment(\.vpLanguage, language)
            .environment(\.layoutDirection, .leftToRight)
        let host = SwiftUIViewDiagnosticHost.LiveHost(bar, width: 1_300, height: 200)
        defer { host.close() }
        func middle(_ tab: SidebarTab) -> CGFloat? {
            SwiftUIViewDiagnosticHost.elements(host.rootView)
                .first { $0.accessibilityLabel == language.title(tab) && $0.accessibilityFrame.width > 0 }?.accessibilityFrame.midX
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { middle(.discover) != nil && middle(.settings) != nil })
        let home = try #require(middle(.discover)), search = try #require(middle(.search)), settings = try #require(middle(.settings))
        #expect(language == .arabic ? home > search && search > settings : home < search && search < settings,
                "\(language): home \(home), search \(search), settings \(settings)")
    }

    private func drawing(_ view: some View, _ direction: LayoutDirection) throws -> (width: Int, height: Int, data: [UInt8]) {
        let renderer = ImageRenderer(content: view.environment(\.layoutDirection, direction).environment(\.colorScheme, .dark))
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try #require(CGContext(data: &data, width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return (image.width, image.height, data)
    }

    /// U58: in Arabic, Previous and Next changed places and their arrows pointed at each other. The whole control
    /// right to left is the mirror image of the control left to right; without rotation it holds nothing one-sided.
    @Test func previousAndNextPointAwayFromEachOtherInBothDirections() throws {
        let choices = DiscoverHeroPresentationPolicy.controlItems(for: (0..<6).map {
            MediaPreview(id: "u58-\($0)", type: .movie, title: "Title \($0)")
        })
        let controls = DiscoverFeaturedTitleControls(choices: choices, selectedIndex: 1, autoplayEnabled: false,
            allowsRotationControl: false, onSelect: { _ in }, onShowLineup: {}, onToggleAutoplay: {}, overlaysBanner: true)
            .background(.black)
        let english = try drawing(controls, .leftToRight), arabic = try drawing(controls, .rightToLeft)
        try #require(english.width == arabic.width && english.height == arabic.height)
        func different(mirrored: Bool) -> Int {
            var count = 0
            for y in 0..<english.height {
                for x in 0..<english.width {
                    let other = mirrored ? english.width - 1 - x : x
                    if abs(Int(arabic.data[(y * english.width + x) * 4]) - Int(english.data[(y * english.width + other) * 4])) > 128 { count += 1 }
                }
            }
            return count
        }
        let mirror = different(mirrored: true), same = different(mirrored: false)
        print("U58_ARROWS mirror=\(mirror) same=\(same) size=\(english.width)x\(english.height)")
        #expect(same > 200, "the drawing shows nothing to compare")
        // Pixels, at two a point, whose red differs by more than half between the control and its mirror image. A true
        // mirror image is not zero: each symbol is set to whole pixels, so it can stand one pixel off its mirror place.
        // Drawn on the Mac, that costs up to 27 for each arrow and 64 for the stack of cards, 118 in all; candidate 97
        // had 60. One arrow that does not turn costs 250 or more, both about 500 (candidate 96's frames in Arabic).
        #expect(mirror < 180, "an arrow is not turned: \(mirror)")
    }

    /// The names backward and forward changed nothing for a reader from left to right: the drawings are the same to the
    /// last pixel. Right to left each one turns.
    @Test(arguments: [("chevron.left", "chevron.backward"), ("chevron.right", "chevron.forward"), ("arrow.right", "arrow.forward"),
                      ("arrow.right.circle", "arrow.forward.circle"), ("arrow.uturn.left", "arrow.uturn.backward"),
                      ("arrow.uturn.left.circle", "arrow.uturn.backward.circle"),
                      ("rectangle.portrait.and.arrow.right", "rectangle.portrait.and.arrow.forward")])
    func theTurningArrowsAreTheOldOnesInEnglish(old: String, new: String) throws {
        for font in [Font.caption, .body.weight(.semibold), .largeTitle.bold()] {
            func symbol(_ name: String) -> some View { Image(systemName: name).font(font).foregroundStyle(.white).padding(8).background(.black) }
            let before = try drawing(symbol(old), .leftToRight), after = try drawing(symbol(new), .leftToRight)
            let isSame = before.width == after.width && before.data == after.data
            #expect(isSame, "\(new) is drawn differently from \(old)")
            #expect(after.data.contains { $0 > 200 }, "\(new) draws nothing")
            let turns = try drawing(symbol(new), .rightToLeft).data != after.data
            #expect(turns, "\(new) does not turn")
        }
    }

    /// The highlight under the eyes on Settings leaves out the gap at the side it was told, in both directions.
    @Test(arguments: [LayoutDirection.leftToRight, .rightToLeft])
    func anInsetAtTheLeftStaysAtTheLeft(direction: LayoutDirection) throws {
        let shape = try drawing(VPSideInsetShape(shape: Rectangle(), left: 10).fill(.black).frame(width: 60, height: 60), direction)
        let row = (shape.height / 2) * shape.width
        let drawn = (0..<shape.width).filter { shape.data[(row + $0) * 4 + 3] > 128 }
        #expect(drawn.first == 20 && drawn.last == shape.width - 1, "\(direction): \(String(describing: drawn.first)) to \(String(describing: drawn.last))")
    }
    #endif

    /// SOURCE LINT, not a behavioural test (lead, 24 December). An arrow in the browser that means the way of reading is
    /// named backward or forward. A name with left or right in it needs a reason here, and a reason nobody uses goes.
    @Test func noArrowOfTheBrowserIsNamedLeftOrRight() throws {
        let meant = ["arrow.up.right": "opens something elsewhere: a sign, the same in every language",
                     "arrow.up.right.square": "leaves the app: the same",
                     "arrow.turn.down.right": "marks a place in a list; there is no form of it that turns"]
        // The player and the rooms run left to right in every language, as time does. Two of their files mean the sides
        // themselves: they move the picture to the left and to the right.
        let leftToRight = ["VPStudio/Views/Windows/Player/", "VPStudio/Views/Immersive/"]
        let sides = ["PlayerPictureFraming.swift", "PlayerZoomChoice.swift"]
        var used: Set<String> = [], wrong: [String] = [], moving: [String] = []
        let files = SourceLintTests.productionFiles()
        try #require(files.count > 300, "the checkout was not found")
        for url in files {
            let path = SourceLintTests.relative(url, to: SourceLintTests.root), name = url.lastPathComponent
            let isPlayer = leftToRight.contains { path.hasPrefix($0) }
            guard !isPlayer || sides.contains(name) else { continue }
            for (index, line) in try String(contentsOf: url, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false).enumerated()
            where line.contains("arrow.") || line.contains("chevron.") {
                for text in line.split(separator: "\"").map(String.init) {
                    let words = text.split(separator: ".")
                    guard words.contains("arrow") || words.contains("chevron"),
                          words.contains("left") != words.contains("right") else { continue }
                    if isPlayer { moving.append("\(name) \(text)") }
                    else if meant[text] != nil { used.insert(text) }
                    else { wrong.append("\(path):\(index + 1) \(text)") }
                }
            }
        }
        #expect(wrong.isEmpty, "use backward or forward, or give the reason: \(wrong.joined(separator: ", "))")
        #expect(used == Set(meant.keys), "a reason nobody uses any more")
        #expect(moving.sorted() == sides.flatMap { ["\($0) arrow.left", "\($0) arrow.right"] })
    }

    @Test func resolvesDeviceOrderVariantsFallbackAndDirection() {
        #expect(NavigationLanguage.system.resolved(preferred: ["ja", "pt-PT", "en"]) == .portuguese)
        #expect(NavigationLanguage.system.resolved(preferred: ["fr_CA", "es"]) == .french)
        #expect(NavigationLanguage.system.resolved(preferred: ["AR-eg"]) == .arabic)
        #expect(NavigationLanguage.system.resolved(preferred: ["ja"]) == .english)
        #expect(NavigationLanguage.german.resolved(preferred: ["ar"]) == .german)
        #expect(NavigationLanguage.allCases.filter { $0.direction == .rightToLeft } == [.arabic])
    }

    @Test func savedLanguageDoesNotChangeTheOpenEpisodeOrPersistedTab() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let settings = SettingsManager(database: db, secretStore: TestSecretStore())
        let client = YAWFStreamClient(settingsManager: settings)
        let state = AppState(testHooks: .init())
        state.isBootstrapping = false
        state.selectedTab = .search
        state.openSearchDetail(.init(id: "series", type: .series, title: "Show", seasonNumber: 2, episodeNumber: 6),
                               initialAction: .browseEpisodes)
        let origin = try #require(QuickJumpOrigin(state))
        try await settings.setString(key: SettingsKeys.lastSelectedTab, value: SidebarTab.search.rawValue)
        let store = state.navigationLanguage
        await store.restore(for: nil, settings: settings, client: client)
        let first = store.display(for: nil)
        #expect(first.language == .system && first.canChoose && !first.canFollow)
        await store.apply(.choose(.arabic), from: first, settings: settings, client: client)
        await store.apply(.choose(.german), from: first, settings: settings, client: client)
        #expect(store.display(for: nil).language == .arabic)
        #expect(QuickJumpOrigin(state) == origin)
        #expect(state.selectedTab == .search && state.searchDetailSelection?.episodeNumber == 6)
        #expect(state.searchDetailInitialAction == .browseEpisodes)
        let restored = NavigationLanguageStore()
        await restored.restore(for: nil, settings: settings, client: client)
        #expect(restored.display(for: nil).language == .arabic)
        #expect(try await settings.getString(key: SettingsKeys.lastSelectedTab) == "Explore")
        #expect(try await settings.getString(key: SettingsKeys.catalogLocale) == nil)
        restored.invalidate()
        #expect(restored.display(for: nil).language == .system)
    }

    @Test func unsupportedPreferenceDoesNotGetRewritten() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let settings = SettingsManager(database: db, secretStore: TestSecretStore())
        let client = YAWFStreamClient(settingsManager: settings)
        let store = NavigationLanguageStore()
        let future = #"{"language":"future","follow":false}"#
        try await settings.setString(key: NavigationLanguageStore.key, value: future)
        await store.restore(for: nil, settings: settings, client: client)
        #expect(store.failed && !store.display(for: nil).canChoose)
        await store.apply(.choose(.french), from: store.display(for: nil), settings: settings, client: client)
        #expect(try await settings.getString(key: NavigationLanguageStore.key) == future)
    }

    @Test func localizedJumpCommandsKeepOriginalRoutesAndCatalogText() {
        for language in NavigationLanguage.allCases where language != .system {
            func matches(_ text: String, mode: BrowsingExperience = .advanced) -> [QuickJump] {
                QuickJump.results(text, preferences: .init(), canSaveTheme: false, experience: mode, language: language)
            }
            #expect(matches(language.languageTitle).contains(.tab(.settings)))
            #expect(matches(language.tour).contains(.tour))
            #expect(!matches(language.title(.calendar), mode: .simple).contains(.tab(.calendar)))
            for tab in SidebarTab.allCases {
                let title = language.title(tab)
                let label = TabBarAccessibilityPolicy.accessibilityLabel(for: tab, language: language)
                #expect(label == title)
                #expect(matches(title).contains(.tab(tab)))
                #expect(matches(tab.navigationTitle).contains(.tab(tab)))
                #expect(matches(title).first == .catalog(title))
                #expect(SidebarTab.navigationTab(tab.navigationKey) == tab)
            }
            for list in UserLibraryEntry.ListType.libraryTopTabs {
                #expect(matches(language.list(list)).contains(.list(list)))
            }
        }
        let spoken = TabBadgePolicy.accessibilityValue(for: .calendar, calendarNewEpisodeCount: 132, language: .french)
        #expect(spoken == "Nouveaux épisodes: 132")
    }

    #if canImport(UIKit)
    @Test func realRailsListsAndTourInBothDirections() throws {
        guard let root = ProcessInfo.processInfo.environment["VPSTUDIO_LANGUAGE_OUTPUT"] else { return }
        let directory = URL(fileURLWithPath: root)
        let domain = "Languages.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = VPNavigationStore(defaults: defaults)
        let state = AppState(testHooks: .init())
        state.isBootstrapping = false
        let origin = try #require(QuickJumpOrigin(state))
        let tour = NavigationTour(origin: origin, preferences: .init())
        let size = CGSize(width: 1800, height: 2100)
        for language in NavigationLanguage.allCases where language != .system {
            func capture(_ view: some View, _ name: String, large: Bool = false) throws {
                let content = view.padding(12).background(VPColor.abyss)
                    .environment(\.colorScheme, .dark)
                    .environment(\.vpLanguage, language)
                    .environment(\.layoutDirection, language.direction)
                    .environment(\.dynamicTypeSize, large ? .accessibility5 : .large)
                let image = try #require(ImageRenderer(content: content).uiImage)
                try #require(image.pngData()).write(to: directory.appending(path: "\(language.rawValue)-\(name).png"))
            }
            let dock = VPBottomTabBar(selectedTab: .constant(.downloads), opensEnvironmentPicker: false,
                onOpenEnvironmentPicker: {}, onTabSelection: { _ in }, availableSize: size, navigationStore: store)
            let rail = VPSidebarView(selectedTab: .constant(.downloads), opensEnvironmentPicker: false,
                onOpenEnvironmentPicker: {}, onTabSelection: { _ in }, calendarNewEpisodeCount: 132,
                availableSize: size, navigationStore: store)
            try capture(dock, "dock")
            try capture(rail, "sidebar", large: true)
            let lists = LibraryNavigationPicker(selectedList: .constant(.watchlist))
            try capture(lists.frame(width: 550), "lists")
            try capture(lists.frame(width: 395), "lists-large", large: true)
            guard language == .french || language == .arabic || language == .german else { continue }
            let card = NavigationTourCard(tour: tour) { _ in }
            try capture(card.frame(width: 474), "tour")
            let display = NavigationLanguageStore.Display(viewer: nil, follows: false, language: language,
                                                          canChoose: true, canFollow: false)
            let options = LanguageOptions(display: display, busy: false, failed: false) { _ in }
            try capture(options.frame(width: 435), "choices", large: true)
            let rows = QuickJump.results(language.title(.downloads), preferences: .init(), canSaveTheme: false, language: language)
            try capture(QuickJumpRows(rows: rows, active: rows.first, appearance: .init()) { _ in }.frame(width: 480), "jump")
        }
    }
    #endif
}
