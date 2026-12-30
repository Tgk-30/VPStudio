import Testing
@testable import VPStudio

@Suite("TabBarAccessibilityPolicy")
struct TabBarAccessibilityPolicyTests {

    // MARK: - Label

    /// Which tab is selected is a trait on its button (NavOrnamentCraftTests), never a word in the label.
    @Test(arguments: SidebarTab.allCases)
    func aTabsLabelIsJustItsVisibleName(tab: SidebarTab) {
        #expect(TabBarAccessibilityPolicy.accessibilityLabel(for: tab) == tab.navigationTitle)
    }

    // MARK: - Hints

    @Test(arguments: SidebarTab.allCases)
    func hintTextIsNonEmptyForAllTabs(tab: SidebarTab) {
        let hint = TabBarAccessibilityPolicy.accessibilityHint(for: tab)
        #expect(!hint.isEmpty,
                "Hint for \(tab.navigationTitle) must be non-empty")
    }

    @Test
    func hintsAreDistinctPerTab() {
        let hints = SidebarTab.allCases.map { TabBarAccessibilityPolicy.accessibilityHint(for: $0) }
        let uniqueHints = Set(hints)
        #expect(uniqueHints.count == SidebarTab.allCases.count,
                "Each tab should have a unique hint")
    }
}
