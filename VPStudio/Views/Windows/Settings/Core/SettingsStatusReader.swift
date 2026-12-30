import Foundation

/// Both the navigation badge and Settings use the same warning-bearing
/// inputs. The badge must not depend on optional accounts or the catalog.
@MainActor
enum SettingsStatusReader {
    static func read(in state: AppState, experience: BrowsingExperience,
                     includingDetails: Bool) async throws -> SettingsStatusSnapshot {
        try Task.checkCancellation()
        let settings = state.settingsManager
        let counts = try await state.database.rootNavigationSourceCounts()
        try Task.checkCancellation()
        let configuration = try await settings.getMetadataProviderConfiguration()
        var snapshot = SettingsStatusSnapshot()
        snapshot.activeDebridCount = counts.debrid
        snapshot.activeIndexerCount = counts.indexers
        snapshot.hasMetadataKey = configuration.isConfigured
        snapshot.metadataProviderSummary = configuration.isConfigured ? configuration.providerSummary : nil
        snapshot.omdbKeyRejected = configuration.omdbApiKey.map(OMDbService.isKeyRejectedThisSession(apiKey:)) ?? false

        func value(_ key: String) async throws -> String? {
            try Task.checkCancellation()
            return try await settings.getString(key: key)
        }
        func hasValue(_ key: String, fallback: String = "") async throws -> Bool {
            let raw = try await value(key) ?? fallback
            return !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }

        if experience.allows(.ai) {
            let provider = try await value(SettingsKeys.defaultAIProvider)
            snapshot.aiProvider = provider.flatMap(AIProviderKind.init(rawValue:)) ?? .anthropic
            snapshot.hasOpenAIKey = try await hasValue(SettingsKeys.openAIApiKey)
            snapshot.hasAnthropicKey = try await hasValue(SettingsKeys.anthropicApiKey)
            snapshot.hasGeminiKey = try await hasValue(SettingsKeys.geminiApiKey)
            // Same rule as the AI manager: the localhost placeholder is not a
            // provider, so it can't make AI look half set up.
            snapshot.hasOllamaEndpoint = AIAvailabilityPolicy.isViewerConfiguredOllamaEndpoint(
                try await value(SettingsKeys.ollamaEndpoint))
            snapshot.hasOpenRouterKey = try await hasValue(SettingsKeys.openRouterApiKey)
            snapshot.hasMistralKey = try await hasValue(SettingsKeys.mistralApiKey)
            snapshot.hasMiniMaxKey = try await hasValue(SettingsKeys.minimaxApiKey)
            if LocalCoreMLReleasePolicy.isAvailable {
                let local = await state.localAIProviderConfiguration()
                snapshot.isLocalAIEnabled = local.isEnabled
                snapshot.hasUsableLocalModel = local.isUsable
            }
        }
        try Task.checkCancellation()
        guard includingDetails else { return snapshot }

        // A temporary failure in an optional service must not blank the
        // other rows or make the warning badge depend on that service.
        snapshot.hasOpenSubtitlesKey = (try? await hasValue(SettingsKeys.openSubtitlesApiKey)) ?? false
        snapshot.isYAWFStreamEnabled = (try? await settings.getBool(key: SettingsKeys.yawfStreamEnabled)) ?? false
        let hasURL = (try? await hasValue(SettingsKeys.yawfStreamBaseURL)) ?? false
        let hasUsername = (try? await hasValue(SettingsKeys.yawfStreamUsername)) ?? false
        if hasURL && hasUsername {
            snapshot.hasYAWFStreamConfiguration = (try? await hasValue(SettingsKeys.yawfStreamPassword)) ?? false
        }

        try Task.checkCancellation()
        snapshot.environmentAssetCount = (try? await state.database.savedEnvironmentAssetCount()) ?? 0
        let client = try? await value(SettingsKeys.traktClientId)
        let secret = try? await value(SettingsKeys.traktClientSecret)
        snapshot.hasTraktCredentials = TraktDefaults.resolvedCredentials(userClientId: client, userClientSecret: secret) != nil
        if snapshot.hasTraktCredentials {
            snapshot.hasTraktConnection = (try? await hasValue(SettingsKeys.traktAccessToken)) ?? false
        }
        if (try? await hasValue(SettingsKeys.simklClientId)) == true {
            snapshot.hasSimklCredentials = (try? await hasValue(SettingsKeys.simklAccessToken)) ?? false
        }
        try Task.checkCancellation()
        return snapshot
    }
}
