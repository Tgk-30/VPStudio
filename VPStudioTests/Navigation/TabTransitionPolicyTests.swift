import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@MainActor
@Suite("Browser navigation motion")
struct TabTransitionPolicyTests {
    @Test func reducedMotionRemovesTheFadeAndDisablesTheSelectionTransaction() {
        let motion = TabTransitionPolicy(reduceMotion: true)
        #expect(motion.animation == nil)
        #expect(motion.selectionTransaction.animation == nil)
        #expect(motion.selectionTransaction.disablesAnimations)
    }

    @Test func normalSelectionLetsOnlyTheStageSupplyItsShortFade() {
        let motion = TabTransitionPolicy(reduceMotion: false)
        #expect(TabTransitionPolicy.crossfadeDuration > 0 && TabTransitionPolicy.crossfadeDuration <= 0.2)
        #expect(motion.animation == .easeInOut(duration: TabTransitionPolicy.crossfadeDuration))
        #expect(motion.selectionTransaction.animation == nil)
        #expect(!motion.selectionTransaction.disablesAnimations)
    }

    #if os(visionOS)
    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func aPinnedSettingsControlShowsSelectionAtEachTextSize(textSize: DynamicTypeSize) throws {
        let suite = "VPStudio.NavMotionTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = VPNavigationStore(defaults: defaults)
        store.update {
            $0.labels = .labels
            for tab in SidebarTab.allCases { $0.setVisible(false, for: tab) }
        }
        #expect(store.preferences.bottomTabs.isEmpty)
        let size = CGSize(width: 1240, height: 800)

        func render(_ tab: SidebarTab) throws -> Data {
            let dock = VPBottomTabBar(selectedTab: .constant(tab), opensEnvironmentPicker: false,
                onOpenEnvironmentPicker: {}, onTabSelection: { _ in }, availableSize: size, navigationStore: store)
                .padding(16)
                .background(VPColor.abyss)
                .environment(\.colorScheme, .dark)
                .environment(\.dynamicTypeSize, textSize)
            let renderer = ImageRenderer(content: dock)
            return try #require(renderer.uiImage?.pngData())
        }

        let unselected = try render(.discover)
        let settings = try render(.settings)
        #expect(unselected != settings, "A still render must distinguish selected Settings")
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_PROGRESSIVE_OUTPUT"] {
            let name = textSize.isAccessibilitySize ? "large" : "standard"
            try settings.write(to: URL(fileURLWithPath: output).appending(path: "dock-\(name).png"))
        }
    }
    #endif
}
