import Foundation
import Testing
@testable import VPStudio

@Suite("Root Navigation Contract")
struct RootNavigationContractTests {
    @Test
    func launchNavigationRestorationCoalescesPersistedAndQaOverrides() throws {
        let source = try contentViewSource()
        let launchBody = try section(
            from: "private func restoreLaunchNavigationState() async {",
            to: "private func refreshRootBadgeCounts() {",
            in: source
        )

        #expect(source.contains("await restoreLaunchNavigationState()"))
        #expect(source.contains("@State private var isRestoringLaunchNavigation = false"))
        #expect(launchBody.contains("guard !appState.didRestoreLaunchNavigation else { return }"))
        #expect(launchBody.contains("try Task.checkCancellation()"))
        #expect(!launchBody.contains("try?"))
        #expect(launchBody.contains("isRestoringLaunchNavigation = changed"))
        #expect(launchBody.contains("let launchTab = QARuntimeOptions.selectedTab ?? appState.browsingExperience.source.mode.navigation(VPNavigationStore.shared.preferences).startupTab(lastSelected: savedTab)"))
        #expect(launchBody.contains("appState.didRestoreLaunchNavigation = true"))
        #expect(launchBody.contains("appState.selectedTab = launchTab"))
        #expect(launchBody.contains("let launchLayout = QARuntimeOptions.navigationLayout ?? savedLayoutValue.flatMap"))
        #expect(launchBody.contains("appState.navigationLayout = launchLayout"))
        #expect(launchBody.contains("await Task.yield()"))
        #expect(launchBody.contains("isRestoringLaunchNavigation = false"))
        #expect(!launchBody.contains("Task { @MainActor"))
        #expect(!source.contains("appState.selectedTab = qaSelectedTab"))
    }

    private func contentViewSource() throws -> String {
        try String(contentsOf: repoRootURL().appendingPathComponent("VPStudio/Views/Windows/ContentView.swift"), encoding: .utf8)
    }

    private func section(from start: String, to end: String, in source: String) throws -> String {
        let startRange = try requiredRange(of: start, in: source)
        let endRange = try requiredRange(of: end, in: source, range: startRange.upperBound..<source.endIndex)
        return String(source[startRange.lowerBound..<endRange.lowerBound])
    }

    private func requiredRange(
        of needle: String,
        in source: String,
        range searchRange: Range<String.Index>? = nil
    ) throws -> Range<String.Index> {
        guard let range = source.range(of: needle, range: searchRange) else {
            Issue.record("Missing expected source text: \(needle)")
            throw NSError(
                domain: "RootNavigationContractTests",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "missing source text"]
            )
        }
        return range
    }

    private func repoRootURL() -> URL {
        var url = TestSourceTree.url(#filePath).deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: url.appendingPathComponent("Package.swift").path) {
            let parent = url.deletingLastPathComponent()
            if parent.path == url.path { break }
            url = parent
        }
        return url
    }
}
