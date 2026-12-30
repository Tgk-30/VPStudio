import Foundation
import Testing
@testable import VPStudio

@Suite(.serialized)
struct VPStudioAppTests {

    // MARK: - NavigationLayout

    @Test
    func navigationLayoutHasBottomTabBarAndLeftSidebarCases() throws {
        #expect(NavigationLayout.allCases.count == 2)
        #expect(NavigationLayout.bottomTabBar.rawValue == "bottom")
        #expect(NavigationLayout.leftSidebar.rawValue == "sidebar")
    }

    @Test
    func navigationLayoutDisplayNames() throws {
        #expect(NavigationLayout.bottomTabBar.displayName == "Bottom Tab Bar")
        #expect(NavigationLayout.leftSidebar.displayName == "Left Sidebar")
    }

    // MARK: - SidebarTab Main Tabs

    @Test
    func sidebarTabMainTabsExcludesSettings() throws {
        #expect(SidebarTab.mainTabs.contains(.settings) == false)
        #expect(SidebarTab.mainTabs.count == 6)
    }

    @Test
    func sidebarTabMainTabsContainsCorrectTabs() throws {
        #expect(SidebarTab.mainTabs.contains(.discover))
        #expect(SidebarTab.mainTabs.contains(.search))
        #expect(SidebarTab.mainTabs.contains(.library))
        #expect(SidebarTab.mainTabs.contains(.calendar))
        #expect(SidebarTab.mainTabs.contains(.downloads))
        #expect(SidebarTab.mainTabs.contains(.environments))
    }
}
