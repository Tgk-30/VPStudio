import Foundation
import Testing
@testable import VPStudio

@Suite("Settings Destination Contracts Coverage")
struct SettingsDestinationContractsCoverageTests {
    // These tests are intentionally "source contract" tests:
    // they read the Swift source for low-coverage Settings destinations and assert
    // security/UX invariants without spawning UI runtimes, simulators, or network calls.

    @Test
    func subtitleSettingsView_persistsThroughSettingsManager_andSavesCaptionSize() throws {
        // The key's secure field, that it is never shown, and that an unreadable key is left untouched are
        // behavioural now: SettingsSecretDisplayTests (savedOpenSubtitlesKeyIsNeverReadable,
        // anUnreadableOpenSubtitlesKeyIsReportedAndLeftUntouched).
        let source = try loadSource(at: "VPStudio/Views/Windows/Settings/Destinations/SubtitleSettingsView.swift")

        // Persistence must route through SettingsManager so blank values delete securely (keychain cleanup lives there).
        #expect(source.contains("let settingsManager = appState.settingsManager"))
        #expect(source.contains("try await settingsManager.setString(key: key, value: value)"))
        #expect(source.contains("if key == SettingsKeys.openSubtitlesApiKey {"))
        #expect(source.contains("NotificationCenter.default.post(name: .openSubtitlesDidChange, object: nil)"))
        #expect(source.contains("let saved = try await appState.settingsManager.playerSubtitleFontSize()"))
        #expect(source.contains("sizeRevision == captionSizeRevision"))
        #expect(source.contains("fontSize = SubtitleSettingsPolicy.resolvedSavedFontSize(saved)"))
        #expect(SubtitleSettingsPolicy.resolvedSavedFontSize(nil) == 24)
        #expect(SubtitleSettingsPolicy.resolvedSavedFontSize(11) == 12)
        #expect(SubtitleSettingsPolicy.resolvedSavedFontSize(22.5) == 22.5)
        #expect(SubtitleSettingsPolicy.resolvedSavedFontSize(49) == 48)
        #expect(source.contains("PlayerCaptionAppearanceControl(fontSize: fontSize, appearance: captionAppearance"))
        #expect(source.contains("let size = SubtitleSettingsPolicy.clampedFontSize(proposed)"))
        #expect(source.contains("guard !resetInvalidated, revision == captionSizeRevision else { return }"))
        #expect(source.contains("try await manager.savePlayerSubtitleFontSize(size, respectsGuestMode: false)"))
        #expect(source.contains("captionSizeSaveFailed = true"))
    }

    // MARK: - Helpers

    private func loadSource(at relativePath: String) throws -> String {
        try String(contentsOf: repoRootURL().appendingPathComponent(relativePath), encoding: .utf8)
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
