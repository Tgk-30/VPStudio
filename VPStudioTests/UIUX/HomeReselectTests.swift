import Testing
@testable import VPStudio

/// Re-selecting Home returns to Home's root, including from a watch-order page.
@MainActor
@Suite("Home re-select")
struct HomeReselectTests {
    @Test func reselectingHomeLeavesTheServiceBrowser() throws {
        let browser = try #require(ServiceBrowser.local(MetadataProviderConfiguration(omdbApiKey: "fixture-not-a-key")))
        browser.open(.franchises)
        try #require(browser.path == [.franchises], "\(browser.path)")
        RootTabSelectionPolicy.returnHome(browser)
        #expect(browser.path.isEmpty)
        RootTabSelectionPolicy.returnHome(nil)
        #expect(RootTabSelectionPolicy.navigationAction(currentTab: .discover, selectedTab: .discover) == .resetStack)
    }
}
