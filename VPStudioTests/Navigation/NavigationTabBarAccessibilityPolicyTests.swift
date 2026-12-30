import Testing
@testable import VPStudio

struct NavigationTabBarAccessibilityPolicyTests {

    @Test
    func test_accessibilityLabel() {
        #expect(TabBarAccessibilityPolicy.accessibilityLabel(for: .discover) == "Home")
        #expect(TabBarAccessibilityPolicy.accessibilityLabel(for: .search) == "Search")
        #expect(TabBarAccessibilityPolicy.accessibilityLabel(for: .settings) == "Settings")
    }

    @Test func titlesDoNotChangeStoredRoutes() {
        for tab in SidebarTab.allCases {
            #expect(SidebarTab.navigationTab(tab.navigationKey) == tab)
            #expect(TabBarAccessibilityPolicy.accessibilityLabel(for: tab) == tab.navigationTitle)
        }
        #expect(SidebarTab(rawValue: "Explore") == .search)
        #expect(SidebarTab(rawValue: "Discover") == .discover)
    }

    @Test func onlyAutomaticLabelsReflowTheDockAtAccessibilitySizes() {
        for choice in [VPNavigationLabels.auto, .labels, .icons] {
            #expect(choice.effectiveLayout(.bottomTabBar, accessibility: false) == .bottomTabBar)
            #expect(choice.effectiveLayout(.leftSidebar, accessibility: true) == .leftSidebar)
            let expected: NavigationLayout = choice == .auto ? .leftSidebar : .bottomTabBar
            #expect(choice.effectiveLayout(.bottomTabBar, accessibility: true) == expected)
        }
    }

    @Test
    func test_accessibilityHint() {
        #expect(TabBarAccessibilityPolicy.accessibilityHint(for: .discover) == "Browse featured and trending content")
        #expect(TabBarAccessibilityPolicy.accessibilityHint(for: .search) == "Search for movies and TV shows")
        #expect(TabBarAccessibilityPolicy.accessibilityHint(for: .library) == "View your saved media library")
        #expect(TabBarAccessibilityPolicy.accessibilityHint(for: .downloads) == "View and manage active downloads")
        #expect(TabBarAccessibilityPolicy.accessibilityHint(for: .environments) == "Choose an immersive environment")
        #expect(TabBarAccessibilityPolicy.accessibilityHint(for: .settings) == "Configure app preferences and accounts")
    }
}
