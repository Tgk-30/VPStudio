import Foundation
import SQLite3
import SwiftUI
import Testing
@testable import VPStudio

@Suite("SetupWizardPersistencePolicy")
struct SetupWizardPersistencePolicyTests {
    @Test
    func metadataSavePlanRequiresOneTrimmedMetadataKey() {
        let decision = SetupWizardPersistencePolicy.metadataSavePlan(
            omdbApiKey: " \n ",
            tmdbApiKey: " \t ",
            selectedAIProvider: .openAI,
            aiApiKey: " key "
        )

        #expect(decision == .invalid(message: SetupWizardValidationPolicy.requiredMetadataKeyMessage))
    }

    /// Owner decision 2026-12-20: a TMDB key alone is a full catalog, so setup saves it
    /// without an OMDb key. With no key at all setup still refuses
    /// (metadataSavePlanRequiresOneTrimmedMetadataKey).
    @Test
    func metadataSavePlanAcceptsATMDBKeyAlone() throws {
        let decision = SetupWizardPersistencePolicy.metadataSavePlan(
            omdbApiKey: " \n ",
            tmdbApiKey: " tmdb-key ",
            selectedAIProvider: .none,
            aiApiKey: ""
        )
        let plan = try #require(savePlan(from: decision), "a TMDB key alone was refused: \(decision)")

        #expect(plan.tmdbApiKey == "tmdb-key")
        #expect(plan.omdbApiKey.isEmpty)
    }

    @Test
    func metadataSavePlanPersistsSelectedProviderPlans() throws {
        let decision = SetupWizardPersistencePolicy.metadataSavePlan(
            omdbApiKey: " omdb-key ",
            tmdbApiKey: " tmdb-key ",
            omdbPlan: .paid,
            tmdbPlan: .paid,
            selectedAIProvider: .none,
            aiApiKey: ""
        )
        let plan = try #require(savePlan(from: decision))

        #expect(plan.omdbApiKey == "omdb-key")
        #expect(plan.tmdbApiKey == "tmdb-key")
        #expect(plan.omdbPlanRawValue == MetadataProviderPlan.paid.rawValue)
        #expect(plan.tmdbPlanRawValue == MetadataProviderPlan.paid.rawValue)
    }

    @Test
    func metadataSavePlanSkipsDefaultAIProviderWhenNoneSelected() throws {
        let decision = SetupWizardPersistencePolicy.metadataSavePlan(
            omdbApiKey: " omdb-key ",
            selectedAIProvider: .none,
            aiApiKey: " ignored "
        )
        let plan = try #require(savePlan(from: decision))

        #expect(plan.omdbApiKey == "omdb-key")
        #expect(plan.tmdbApiKey == "")
        #expect(plan.omdbPlanRawValue == MetadataProviderPlan.free.rawValue)
        #expect(plan.tmdbPlanRawValue == MetadataProviderPlan.free.rawValue)
        #expect(plan.defaultAIProviderRawValue == nil)
        #expect(plan.aiKeyWrite == nil)
    }

    @Test
    func metadataSavePlanSavesAIKeyOnlyWhenProviderAndTrimmedKeyPresent() throws {
        let decision = SetupWizardPersistencePolicy.metadataSavePlan(
            omdbApiKey: "\tomdb\n",
            selectedAIProvider: .openRouter,
            aiApiKey: " router-key "
        )
        let plan = try #require(savePlan(from: decision))

        #expect(plan.omdbApiKey == "omdb")
        #expect(plan.defaultAIProviderRawValue == AIProviderOption.openRouter.rawValue)
        #expect(
            plan.aiKeyWrite == SetupWizardPersistencePolicy.AIKeyWrite(
                settingsKey: SettingsKeys.openRouterApiKey,
                apiKey: "router-key"
            )
        )
    }

    @Test
    func metadataSavePlanOmitsBlankAIKeyEvenWhenProviderSelected() throws {
        let decision = SetupWizardPersistencePolicy.metadataSavePlan(
            omdbApiKey: "omdb",
            selectedAIProvider: .gemini,
            aiApiKey: "  "
        )
        let plan = try #require(savePlan(from: decision))

        #expect(plan.defaultAIProviderRawValue == AIProviderOption.gemini.rawValue)
        #expect(plan.aiKeyWrite == nil)
    }

    private func savePlan(
        from decision: SetupWizardPersistencePolicy.MetadataDecision
    ) -> SetupWizardPersistencePolicy.MetadataSavePlan? {
        guard case .save(let plan) = decision else { return nil }
        return plan
    }
}

@MainActor
@Suite("Quick Defaults edit only the saved choices the viewer changes")
struct SetupPlaybackDefaultsTests {
    @Test
    func untouchedSetupKeepsCustomSourceRulesAndQuality() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let settings = SettingsManager(database: db, secretStore: TestSecretStore())
        try await settings.setValue(VideoQuality.uhd4k.rawValue, forKey: SettingsKeys.preferredQuality)
        try await settings.setValue("eng, spa, jpn", forKey: SettingsKeys.subtitleLanguage)
        var custom = SourceFilterPreset.custom.defaultOptions
        custom.minimumQuality = .sd480p
        custom.minimumSeeders = 23
        custom.dataSaverEnabled = true
        try await settings.saveSourceFilterOptions(custom)

        #if VPSTUDIO_DEFAULTS_BEFORE
        let plan = SetupWizardPersistencePolicy.preferencesSavePlan(
            selectedQuality: .hd1080p, selectedSubtitleLanguage: .none)
        try await settings.setValue(plan.preferredQualityRawValue, forKey: SettingsKeys.preferredQuality)
        try await settings.setValue(plan.sourceFilterPresetRawValue, forKey: SettingsKeys.sourceFilterPreset)
        #else
        let saved = try await settings.setupPlaybackDefaults()
        #expect(saved.quality == .uhd4k && saved.sourcePreset == .custom && saved.subtitleLanguages == "eng, spa, jpn")
        let edits = SetupWizardPersistencePolicy.playbackEdits(saved: saved, selectedQuality: saved.quality,
            selectedSubtitleLanguage: .none, selectedSourceFilterPreset: saved.sourcePreset)
        #expect(edits.isEmpty)
        try await settings.saveSetupPlaybackDefaults(edits)
        #endif
        #expect(try await settings.getPreferredQuality() == .uhd4k)
        #expect(try await settings.sourceFilterOptions() == custom)
        #expect(try await settings.getValue(forKey: SettingsKeys.subtitleLanguage) == "eng, spa, jpn")
    }

    #if !VPSTUDIO_DEFAULTS_BEFORE
    @Test
    func aSingleEditPreservesNewerUneditedValues() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let settings = SettingsManager(database: db, secretStore: TestSecretStore())
        try await settings.setValue(VideoQuality.unknown.rawValue, forKey: SettingsKeys.preferredQuality)
        let saved = try await settings.setupPlaybackDefaults()
        #expect(saved.quality == .unknown)
        // Another Settings window can change fields while this draft stays mounted.
        try await settings.setValue(SourceFilterPreset.instant.rawValue, forKey: SettingsKeys.sourceFilterPreset)
        try await settings.setValue("spa, jpn", forKey: SettingsKeys.subtitleLanguage)
        let edits = SetupWizardPersistencePolicy.playbackEdits(saved: saved, selectedQuality: .sd480p,
            selectedSubtitleLanguage: .none, selectedSourceFilterPreset: saved.sourcePreset)
        #expect(edits == .init(quality: .sd480p))
        try await settings.saveSetupPlaybackDefaults(edits)
        let refreshed = try await settings.setupPlaybackDefaults()
        #expect(refreshed == .init(quality: .sd480p, sourcePreset: .instant, subtitleLanguages: "spa, jpn"))
    }

    @Test
    func playbackDefaultsAreNotWrittenWhenTheReadFailed() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        let settings = SettingsManager(database: db, secretStore: TestSecretStore())
        await #expect(throws: (any Error).self) { try await settings.setupPlaybackDefaults() }
        let edits = SetupWizardPersistencePolicy.playbackEdits(saved: nil, selectedQuality: .uhd4k,
            selectedSubtitleLanguage: .japanese, selectedSourceFilterPreset: .cinema)
        #expect(edits.isEmpty)
        // Must be a no-op even while the settings table is unavailable.
        try await settings.saveSetupPlaybackDefaults(edits)
        let rows = SetupWizardValidationPolicy.completionSummaryRows(selectedService: .realDebrid, debridApiKey: "",
            omdbApiKey: "", selectedAIProvider: .none, selectedQuality: .uhd4k,
            selectedSubtitleLanguage: .japanese, selectedSourceFilterPreset: .cinema, verifiedPlaybackDefaults: false)
        #expect(rows.map(\.text) == ["Existing playback defaults kept"])
    }

    @Test
    func aRejectedSubtitleWriteDoesNotPartiallyChangeQualityOrFilters() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("settings.sqlite").path
        let db = try DatabaseManager(path: path)
        try await db.migrate()
        let settings = SettingsManager(database: db, secretStore: TestSecretStore())
        try await settings.setValue("spa, eng", forKey: SettingsKeys.subtitleLanguage)
        let saved = try await settings.setupPlaybackDefaults()
        let edits = SetupWizardPersistencePolicy.playbackEdits(saved: saved, selectedQuality: .uhd4k,
            selectedSubtitleLanguage: .japanese, selectedSourceFilterPreset: .instant)
        var connection: OpaquePointer?
        let result = sqlite3_open(path, &connection)
        defer { sqlite3_close(connection) }
        try #require(result == SQLITE_OK)
        let trigger = """
            CREATE TRIGGER reject_subtitle_edit BEFORE INSERT ON app_settings
            WHEN NEW.key = 'subtitle_language' AND NEW.value = 'jpn'
            BEGIN SELECT RAISE(ABORT, 'fixture rejection'); END
            """
        try #require(sqlite3_exec(connection, trigger, nil, nil, nil) == SQLITE_OK)
        await #expect(throws: (any Error).self) { try await settings.saveSetupPlaybackDefaults(edits) }
        #expect(try await settings.setupPlaybackDefaults() == saved)
        try #require(sqlite3_exec(connection, "DROP TRIGGER reject_subtitle_edit", nil, nil, nil) == SQLITE_OK)
        try await settings.saveSetupPlaybackDefaults(edits)
        #expect(try await settings.setupPlaybackDefaults() == .init(quality: .uhd4k, sourcePreset: .instant,
                                                                    subtitleLanguages: "jpn"))
    }

    #if os(visionOS)
    @Test
    func rendersSavedDefaultsAndRecoveryWithoutOpeningAMenu() throws {
        guard let path = ProcessInfo.processInfo.environment["VPSTUDIO_SETUP_DEFAULTS_RENDER"] else { return }
        for (suffix, size) in [("standard", DynamicTypeSize.large), ("accessibility", .accessibility5)] {
            let defaults = SetupPlaybackDefaults(quality: .uhd4k, sourcePreset: .custom, subtitleLanguages: "eng, spa, jpn")
            let ready = SetupPlaybackDefaultsRows(saved: defaults, quality: .constant(.uhd4k),
                sourcePreset: .constant(.custom), subtitleLanguage: .constant(.none),
                sourceDescription: "Your saved source-filter preferences.")
            for (state, view) in [
                ("ready", AnyView(ready)),
                ("checking", AnyView(SetupPlaybackDefaultsStatusRow(failed: false, retry: {}))),
                ("retry", AnyView(SetupPlaybackDefaultsStatusRow(failed: true, retry: {})))
            ] {
                let content = view.padding(24).frame(width: 560)
                    .background(Color.black)
                    .environment(\.dynamicTypeSize, size)
                    .environment(\.colorScheme, .dark)
                    .environment(\.locale, Locale(identifier: "en_US"))
                let renderer = ImageRenderer(content: content)
                renderer.scale = 2
                let png = try #require(renderer.uiImage?.pngData())
                try png.write(to: URL(fileURLWithPath: path).appendingPathComponent("\(state)-\(suffix).png"))
            }
        }
    }
    #endif
    #endif
}

@MainActor
@Suite("SetupGuestMode")
struct SetupGuestModeTests {
    @Test
    func continuingWithoutEditingKeepsExistingGuestMode() async throws {
        let settings = try await makeSettings()
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        #if VPSTUDIO_SETUP_BEFORE
        // The previous wizard unconditionally wrote the plan's default false.
        let plan = SetupWizardPersistencePolicy.preferencesSavePlan(
            selectedQuality: .hd1080p, selectedSubtitleLanguage: .none
        )
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: plan.guestModeEnabled)
        #else
        let current = try await settings.getBool(key: SettingsKeys.guestModeEnabled)
        let draft = SetupGuestModeDraft.saved(current)
        #expect(draft.value == true)
        #expect(try await draft.persistChange(using: settings) == nil)
        #endif
        #expect(try await settings.getBool(key: SettingsKeys.guestModeEnabled))
        #expect(try await settings.playbackTrackingAuthority() == nil)
    }

    #if !VPSTUDIO_SETUP_BEFORE
    @Test(arguments: [SetupGuestModeDraft.loading, .unavailable])
    func pendingAndFailedReadCannotMakeAnEditOrRestoreTracking(_ state: SetupGuestModeDraft) async throws {
        let settings = try await makeSettings()
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        var draft = state
        draft.edit(false)
        #expect(draft == state)
        #expect(draft.value == nil)
        #expect(try await draft.persistChange(using: settings) == nil)
        #expect(try await settings.playbackTrackingAuthority() == nil)
    }

    @Test
    func changingTheSwitchThenChangingItBackDoesNotOverwriteAnotherWindow() async throws {
        let settings = try await makeSettings()
        var draft = SetupGuestModeDraft.saved(false)
        draft.edit(true)
        draft.edit(false)
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        #expect(try await draft.persistChange(using: settings) == nil)
        #expect(try await settings.recentSearchHistorySnapshot() == .guest)
    }

    @Test
    func explicitGuestModeEditsRevokeTheOldHistoryAndPlaybackAuthority() async throws {
        let settings = try await makeSettings()
        let priorAuthority = try #require(try await settings.playbackTrackingAuthority())
        guard case .available(_, let searchAuthority) = try await settings.recentSearchHistorySnapshot() else {
            Issue.record("Expected owner workspace")
            return
        }
        var enable = SetupGuestModeDraft.saved(false)
        enable.edit(true)
        #expect(try await enable.persistChange(using: settings) == true)
        #expect(try await settings.recentSearchHistorySnapshot() == .guest)
        #expect(try await settings.playbackTrackingAuthority() == nil)

        var disable = SetupGuestModeDraft.saved(true)
        disable.edit(false)
        #expect(try await disable.persistChange(using: settings) == false)
        #expect(try await settings.playbackTrackingAuthority() != priorAuthority)
        #expect(try await settings.saveRecentSearchHistory("[]", authority: searchAuthority) == false)
    }

    #if os(visionOS)
    @Test
    func rendersExitAndGuestModeRecoverySilently() throws {
        guard let path = ProcessInfo.processInfo.environment["VPSTUDIO_SETUP_RENDER"] else { return }
        // The native UISwitch requires a mounted visionOS UI context. Standalone
        // image rendering covers the Exit action and the non-switch recovery states.
        for (name, state) in [("loading", SetupGuestModeDraft.loading), ("retry", .unavailable)] {
            for (nameSuffix, size) in [("standard", DynamicTypeSize.large), ("accessibility", .accessibility5)] {
                let content = VStack(alignment: .leading, spacing: 16) {
                    SetupWizardExitButton(isSaving: false, action: {})
                    SetupGuestModeRow(draft: .constant(state), retry: {})
                }
                .padding(24)
                .frame(width: 620)
                .background(Color.black)
                .environment(\.colorScheme, .dark)
                .environment(\.dynamicTypeSize, size)
                let renderer = ImageRenderer(content: content)
                renderer.scale = 2
                let png = try #require(renderer.uiImage?.pngData())
                try png.write(to: URL(fileURLWithPath: path).appendingPathComponent("\(name)-\(nameSuffix).png"))
            }
        }
    }
    #endif
    #endif

    private func makeSettings() async throws -> SettingsManager {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        return SettingsManager(database: db, secretStore: TestSecretStore())
    }
}
