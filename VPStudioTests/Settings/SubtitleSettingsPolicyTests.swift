import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@Suite("SubtitleSettingsPolicy")
struct SubtitleSettingsPolicyTests {
    @Test func orderedEditingRetainsLegacyVariantsUntilExplicitlyChanged() throws {
        var captions = PlaybackLanguageDraft(kind: .subtitles, saved: "por_BR, pt-PT, fr")
        #expect(captions.codes == ["pt-BR", "pt-PT", "fr"])
        captions.select("pt-BR")
        captions.moveToFirst("fr")
        captions.remove("pt-PT")
        #expect(captions.serialized == "fr, pt-BR")
        captions.remove("pt-BR")
        captions.remove("fr")
        #expect(captions.codes == ["fr"])
        captions.followDeviceLanguages()
        #expect(captions.canSave && captions.serialized == nil)

        let locale = Locale(identifier: "en_US")
        let choices = PlaybackLanguageDraft.choices(in: locale, keeping: ["en-029"])
        #expect(choices.count == Set(choices.map(\.id)).count)
        #expect(choices.contains { $0.id == "en-029" })
        for (code, name) in [("pt-BR", "Brazil"), ("pt-PT", "Portugal"), ("zh-Hant", "Traditional"),
                             ("zh-Hans", "Simplified"), ("ja", "Japanese")] {
            let choice = try #require(choices.first { $0.id == code })
            #expect(choice.matches(name))
        }
    }

    @Test func preferencesSurviveAColdDatabaseOpenWithoutOverwritingOtherSettings() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("language.sqlite").path
        let audio = PlaybackLanguageKind.audio
        let subtitles = PlaybackLanguageKind.subtitles
        do {
            let database = try DatabaseManager(path: path)
            try await database.migrate()
            let manager = SettingsManager(database: database, secretStore: TestSecretStore())
            let legacy = "en, pt_PT"
            try await manager.setString(key: audio.settingsKey, value: legacy)
            try await manager.setString(key: subtitles.settingsKey, value: "zh-Hans")
            var captions = PlaybackLanguageDraft(kind: subtitles,
                saved: SubtitleSettingsPolicy.resolvedLanguage(try await manager.getString(key: subtitles.settingsKey)))
            captions.select("zh-Hant")
            captions.moveToFirst("zh-Hant")
            try await manager.setString(key: captions.kind.settingsKey, value: captions.serialized)
            // Merely loading an old audio list must not migrate it or drop its backups.
            #expect(try await manager.getString(key: audio.settingsKey) == legacy)
        }
        do {
            let database = try DatabaseManager(path: path)
            let manager = SettingsManager(database: database, secretStore: TestSecretStore())
            #expect(try await manager.getString(key: subtitles.settingsKey) == "zh-Hant, zh-Hans")
            var draft = PlaybackLanguageDraft(kind: audio,
                saved: SubtitleSettingsPolicy.resolvedLanguage(try await manager.getString(key: audio.settingsKey)))
            draft.select("pt-BR")
            try await manager.setString(key: draft.kind.settingsKey, value: draft.serialized)
        }
        let reopened = SettingsManager(database: try DatabaseManager(path: path), secretStore: TestSecretStore())
        #expect(try await reopened.getString(key: audio.settingsKey) == "pt-BR")
        #expect(try await reopened.getString(key: subtitles.settingsKey) == "zh-Hant, zh-Hans")
        var device = PlaybackLanguageDraft(kind: subtitles, saved: "zh-Hant, zh-Hans")
        device.followDeviceLanguages()
        try await reopened.setString(key: device.kind.settingsKey, value: device.serialized)
        let live = try await reopened.getString(key: subtitles.settingsKey)
        #expect(live == nil)
        #expect(PlayerSubtitlePolicy.automaticSubtitleLanguageCodes(configuredLanguageSetting: live,
            systemPreferredLanguages: ["fr-CA"], closedCaptioningEnabled: false) == ["fr-CA"])
    }

    #if os(visionOS)
    @MainActor
    @Test(arguments: [false, true])
    func rendersPlaybackLanguageCardAtStandardAndAccessibilityWidths(largest: Bool) throws {
        let width: CGFloat = largest ? 400 : 620
        let content = PlaybackLanguageSettingsCard(subtitleLanguages: "pt-BR, ja, en", audioLanguages: "ja",
            loaded: [.subtitles, .audio], isLoading: false,
            onEdit: { _ in Issue.record("Rendering must not edit settings") },
            onRetry: { Issue.record("Rendering must not reload settings") })
            .padding(16)
            .frame(width: width)
            .background(VPColor.abyss)
            .environment(\.colorScheme, .dark)
            .environment(\.locale, Locale(identifier: "en_US"))
            .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        let image = try #require(renderer.uiImage)
        #expect(image.size.width == width && image.size.height > 190)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_LANGUAGE_RENDER_OUTPUT"] {
            let png = try #require(image.pngData())
            try png.write(to: URL(fileURLWithPath: output)
                .appendingPathComponent(largest ? "languages-accessibility5.png" : "languages-standard.png"))
        }
    }
    #endif

    @Test
    func resolvedLanguageFallsBackToEnglishForMissingOrBlankValues() {
        #expect(SubtitleSettingsPolicy.resolvedLanguage(nil) == "en")
        #expect(SubtitleSettingsPolicy.resolvedLanguage("") == "en")
        #expect(SubtitleSettingsPolicy.resolvedLanguage(" \n\t ") == "en")
    }

    @Test
    func resolvedLanguageTrimsWhitespaceForStoredValues() {
        #expect(SubtitleSettingsPolicy.resolvedLanguage("  es  ") == "es")
        #expect(SubtitleSettingsPolicy.resolvedLanguage("fr") == "fr")
    }

    @Test
    func resolvedAutoSearchUsesStoredValueOrDefault() {
        #expect(SubtitleSettingsPolicy.resolvedAutoSearch(true))
        #expect(SubtitleSettingsPolicy.resolvedAutoSearch(false) == false)
        #expect(SubtitleSettingsPolicy.resolvedAutoSearch(nil))
    }

    @Test
    func resolvedFontSizeUsesDefaultForMissingOrInvalidValues() {
        #expect(SubtitleSettingsPolicy.resolvedFontSize(nil) == 24)
        #expect(SubtitleSettingsPolicy.resolvedFontSize("") == 24)
        #expect(SubtitleSettingsPolicy.resolvedFontSize("not-a-number") == 24)
    }

    @Test
    func resolvedFontSizeClampsToAllowedRange() {
        #expect(SubtitleSettingsPolicy.resolvedFontSize("12") == 12)
        #expect(SubtitleSettingsPolicy.resolvedFontSize("16") == 16)
        #expect(SubtitleSettingsPolicy.resolvedFontSize("24") == 24)
        #expect(SubtitleSettingsPolicy.resolvedFontSize("48") == 48)
        #expect(SubtitleSettingsPolicy.resolvedFontSize("60") == 48)
        #expect(SubtitleSettingsPolicy.resolvedFontSize("20.5") == 20.5)
        #expect(SubtitleSettingsPolicy.resolvedFontSize(" 30 ") == 30)
    }
}
