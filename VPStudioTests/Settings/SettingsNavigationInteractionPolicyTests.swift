import Foundation
import Testing
@testable import VPStudio

@Suite("Settings Navigation Interaction Policy")
struct SettingsNavigationInteractionPolicyTests {
    @Test
    func persistedDestinationMatchesRawValue() {
        for destination in SettingsNavigationCatalog.orderedDestinations {
            let persisted = SettingsNavigationInteractionPolicy.persistedDestinationRawValue(for: destination)
            #expect(persisted == destination.rawValue)
        }
    }

    @Test
    func settingsRootKeepsBottomRowsClearOfVisionWindowChrome() throws {

        #expect(SettingsRootLayoutPolicy.bottomContentPadding >= VPSpace.minTapTarget * 2)
        #expect(SettingsRootLayoutPolicy.bottomViewportInset >= VPSpace.minTapTarget)
        #expect(SettingsRootLayoutPolicy.bottomViewportInset < 100)
        #expect(SettingsRootLayoutPolicy.bottomViewportScrimMaxOpacity <= 0.5)
    }

    private func settingsRootURL() -> URL {
        repoRootURL().appendingPathComponent("VPStudio/Views/Windows/Settings/Root/SettingsRootView.swift")
    }

    private func containersURL() -> URL {
        repoRootURL().appendingPathComponent("VPStudio/Design/Components/VPContainers.swift")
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

    private func section(
        from startToken: String,
        to endToken: String,
        in source: String
    ) throws -> String {
        let startRange = try requiredRange(of: startToken, in: source)
        let endRange = try requiredRange(of: endToken, in: source, after: startRange.upperBound)
        return String(source[startRange.lowerBound..<endRange.lowerBound])
    }

    private func requiredRange(
        of token: String,
        in source: String,
        after lowerBound: String.Index? = nil
    ) throws -> Range<String.Index> {
        let start = lowerBound ?? source.startIndex
        guard let range = source.range(of: token, range: start..<source.endIndex) else {
            Issue.record("Missing source range for token: \(token)")
            throw NSError(domain: "SettingsNavigationInteractionPolicyTests", code: 1)
        }
        return range
    }
}
