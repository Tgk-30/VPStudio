import CoreGraphics
import Foundation
import Testing
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
@testable import VPStudio

// MARK: - NavigationLayout Enum

@Suite("NavigationLayout - Enum Contract")
struct NavigationLayoutEnumTests {

    @Test func bottomTabBarRawValue() {
        #expect(NavigationLayout.bottomTabBar.rawValue == "bottom")
    }

    @Test func leftSidebarRawValue() {
        #expect(NavigationLayout.leftSidebar.rawValue == "sidebar")
    }

    @Test func allCasesCountIsTwo() {
        #expect(NavigationLayout.allCases.count == 2)
    }

    @Test func initFromRawValueBottom() {
        #expect(NavigationLayout(rawValue: "bottom") == .bottomTabBar)
    }

    @Test func initFromRawValueSidebar() {
        #expect(NavigationLayout(rawValue: "sidebar") == .leftSidebar)
    }

    @Test func initFromInvalidRawValueReturnsNil() {
        #expect(NavigationLayout(rawValue: "top") == nil)
        #expect(NavigationLayout(rawValue: "") == nil)
        #expect(NavigationLayout(rawValue: "BOTTOM") == nil)
    }

    @Test func displayNameBottomTabBar() {
        #expect(NavigationLayout.bottomTabBar.displayName == "Bottom Tab Bar")
    }

    @Test func displayNameLeftSidebar() {
        #expect(NavigationLayout.leftSidebar.displayName == "Left Sidebar")
    }

    @Test func isSendable() {
        let layout: NavigationLayout = .bottomTabBar
        let _: any Sendable = layout
    }
}

// MARK: - NavigationChromePolicy

@Suite("NavigationChromePolicy - Layout Routing")
struct NavigationChromePolicyTests {

    @Test func bottomLayoutUsesBottomTabBar() {
        #expect(NavigationChromePolicy.usesBottomTabBar(for: .bottomTabBar) == true)
    }

    @Test func bottomLayoutDoesNotUseSidebar() {
        #expect(NavigationChromePolicy.usesSidebar(for: .bottomTabBar) == false)
    }

    @Test func sidebarLayoutUsesSidebar() {
        #expect(NavigationChromePolicy.usesSidebar(for: .leftSidebar) == true)
    }

    @Test func sidebarLayoutDoesNotUseBottomTabBar() {
        #expect(NavigationChromePolicy.usesBottomTabBar(for: .leftSidebar) == false)
    }

    @Test(arguments: NavigationLayout.allCases)
    func layoutsAreMutuallyExclusive(layout: NavigationLayout) {
        let usesBottom = NavigationChromePolicy.usesBottomTabBar(for: layout)
        let usesSidebar = NavigationChromePolicy.usesSidebar(for: layout)
        #expect(usesBottom != usesSidebar, "Bottom and sidebar should be mutually exclusive")
    }

    @Test func bottomTabOrnamentChromeScaleIsRegular() {
        #expect(BottomTabOrnamentPolicy.visionRegularChromeScale == 1.0)
        #expect(BottomTabOrnamentPolicy.visionCompactChromeScale == 0.98)
    }
}

@Suite("BottomTabItemLayoutPolicy")
struct BottomTabItemLayoutPolicyTests {
    @Test @MainActor func environmentsDoesNotGetTheSameNarrowSlotAsShortNames() {
        let width = BottomTabItemLayoutPolicy.width(title: "Environments", textSize: 10, minimumWidth: 72, chromeScale: 1)
        #expect(width > 72)
        #expect(BottomTabItemLayoutPolicy.width(title: "Library", textSize: 10, minimumWidth: 72, chromeScale: 1) == 72)
    }

    @Test(arguments: SidebarTab.allCases, [CGFloat(1), 1.35, 2.2, 3.12])
    @MainActor func fullLabelFitsWithoutShrinkingAtEveryTextSize(tab: SidebarTab, scale: CGFloat) {
        for chrome in [CGFloat(0.98), 1] {
            let size = 10 * chrome * scale
            let minimum = max(VPSpace.minTapTarget, 72 * min(scale, 2.2) * chrome)
            let width = BottomTabItemLayoutPolicy.width(title: tab.rawValue, textSize: size, minimumWidth: minimum, chromeScale: chrome)
            #if canImport(UIKit)
            let font = UIFont.systemFont(ofSize: size, weight: .medium)
            #else
            let font = NSFont.systemFont(ofSize: size, weight: .medium)
            #endif
            let renderedLabelWidth = (tab.rawValue as NSString).size(withAttributes: [.font: font]).width
            #expect(width - 28 * chrome >= renderedLabelWidth)
            #expect(width >= VPSpace.minTapTarget)
        }
    }

    @Test @MainActor func explicitIconsDoNotReserveHiddenLabelSpace() {
        #expect(BottomTabItemLayoutPolicy.width(title: nil, textSize: 31.2, minimumWidth: 60, chromeScale: 1) == 60)
    }

    @Test func measuredWidthsNotItemCountDetermineTheScrollableContent() {
        #expect(BottomTabItemLayoutPolicy.contentWidth(itemWidths: [72, 72, 98], spacing: 8) == 258)
        #expect(BottomTabItemLayoutPolicy.contentWidth(itemWidths: [98], spacing: 8) == 98)
        #expect(BottomTabItemLayoutPolicy.contentWidth(itemWidths: [], spacing: 8) == 0)
    }

    @Test(arguments: [CGFloat(320), 480, 1100], [CGFloat(72), 190])
    func viewportReservesTheRealPinnedSettingsWidth(available: CGFloat, pinned: CGFloat) {
        let width = BottomTabItemLayoutPolicy.viewportWidth(contentWidth: 900, availableWidth: available,
            pinnedWidth: pinned, horizontalPadding: 14, containerInset: 4, spacing: 8, separatorPadding: 3)
        #expect(width == max(0, min(900, available - pinned - 83)))
        #expect(width >= 0 && width <= 900)
    }

    @Test func emptyAndVeryConstrainedViewportsDoNotBecomeNegative() {
        for content in [CGFloat(0), 1, 500] {
            let width = BottomTabItemLayoutPolicy.viewportWidth(contentWidth: content, availableWidth: 100,
                pinnedWidth: 190, horizontalPadding: 14, containerInset: 4, spacing: 8, separatorPadding: 3)
            #expect(width == 0)
        }
    }
}

@Suite("RootNavigationContentIdentity")
struct RootNavigationContentIdentityTests {
    @Test func tabChangeReplacesNavigationHost() {
        let resetID = UUID()
        #expect(
            RootNavigationContentIdentity(tab: .discover, resetID: resetID)
                != RootNavigationContentIdentity(tab: .settings, resetID: resetID)
        )
    }

    @Test func sameTabAndResetKeepNavigationHostStable() {
        let resetID = UUID()
        #expect(
            RootNavigationContentIdentity(tab: .settings, resetID: resetID)
                == RootNavigationContentIdentity(tab: .settings, resetID: resetID)
        )
    }
}

// MARK: - AppState Default

@Suite("NavigationLayout - AppState Defaults")
struct NavigationLayoutAppStateTests {

    @Test @MainActor func defaultLayoutIsBottomTabBar() {
        let state = AppState(testHooks: .init())
        #expect(state.navigationLayout == .bottomTabBar)
    }

    @Test @MainActor func layoutCanBeSetToSidebar() {
        let state = AppState(testHooks: .init())
        state.navigationLayout = .leftSidebar
        #expect(state.navigationLayout == .leftSidebar)
    }

    @Test @MainActor func layoutCanBeToggledBack() {
        let state = AppState(testHooks: .init())
        state.navigationLayout = .leftSidebar
        state.navigationLayout = .bottomTabBar
        #expect(state.navigationLayout == .bottomTabBar)
    }
}

// MARK: - Settings Key

@Suite("NavigationLayout - Settings Key")
struct NavigationLayoutSettingsKeyTests {

    @Test func settingsKeyExists() {
        #expect(SettingsKeys.navigationLayout == "navigation_layout")
    }

    @Test func settingsKeyIsNotEmpty() {
        #expect(!SettingsKeys.navigationLayout.isEmpty)
    }
}

// MARK: - Sidebar Layout Policy

@Suite("SidebarLayoutPolicy")
struct SidebarLayoutPolicyTests {

    @Test func collapsedWidthIsPositive() {
        #expect(SidebarLayoutPolicy.collapsedWidth > 0)
        #expect(SidebarLayoutPolicy.collapsedWidth == 52)
    }

    @Test func resolvedRailWidthNeverShrinksBelowTapTarget() {
        let unscaledWidth = SidebarLayoutPolicy.iconFrame + SidebarLayoutPolicy.railChromeInset * 2
        #expect(SidebarLayoutPolicy.resolvedRailWidth(chromeScale: 1) == unscaledWidth)
        #expect(SidebarLayoutPolicy.resolvedRailWidth(chromeScale: 1.25) == unscaledWidth * 1.25)
        #expect(SidebarLayoutPolicy.resolvedRailWidth(chromeScale: 1) > SidebarLayoutPolicy.iconFrame)
    }

    @Test func environmentButtonSpacingKeepsPickerClusteredWithRail() {
        #expect(SidebarLayoutPolicy.environmentButtonSpacing == 5)
        #expect(SidebarLayoutPolicy.environmentButtonSpacing < 10)
    }

    @Test func expandedWidthIsGreaterThanCollapsed() {
        #expect(SidebarLayoutPolicy.expandedWidth > SidebarLayoutPolicy.collapsedWidth)
    }

    @Test func cornerRadiusIsPositive() {
        #expect(SidebarLayoutPolicy.cornerRadius > 0)
    }

    @Test func sidebarMainTabsExcludesEnvironments() {
        #expect(!SidebarLayoutPolicy.sidebarMainTabs.contains(.environments))
    }

    @Test func sidebarMainTabsExcludesSettings() {
        #expect(!SidebarLayoutPolicy.sidebarMainTabs.contains(.settings))
    }

    @Test func sidebarMainTabsContainsCoreNavTabs() {
        #expect(SidebarLayoutPolicy.sidebarMainTabs.contains(.discover))
        #expect(SidebarLayoutPolicy.sidebarMainTabs.contains(.search))
        #expect(SidebarLayoutPolicy.sidebarMainTabs.contains(.library))
        #expect(SidebarLayoutPolicy.sidebarMainTabs.contains(.downloads))
    }

    @Test func sidebarMainTabsCountIncludesCalendar() {
        #expect(SidebarLayoutPolicy.sidebarMainTabs.count == 5)
        #expect(SidebarLayoutPolicy.sidebarMainTabs.contains(.calendar))
    }
}

// MARK: - BottomTabRoutingPolicy Compatibility

@Suite("NavigationLayout - BottomTabRoutingPolicy Compatibility")
struct NavigationLayoutRoutingCompatibilityTests {

    @Test(arguments: SidebarTab.allCases)
    func routingPolicyWorksWithBothLayouts(tab: SidebarTab) {
        // BottomTabRoutingPolicy is layout-agnostic — it should work for both layouts
        let withPicker = BottomTabRoutingPolicy.action(for: tab, opensEnvironmentPicker: true)
        let withoutPicker = BottomTabRoutingPolicy.action(for: tab, opensEnvironmentPicker: false)

        if tab == .environments {
            #expect(withPicker == .openEnvironmentPicker)
            #expect(withoutPicker == .select(.environments))
        } else {
            #expect(withPicker == .select(tab))
            #expect(withoutPicker == .select(tab))
        }
    }
}
