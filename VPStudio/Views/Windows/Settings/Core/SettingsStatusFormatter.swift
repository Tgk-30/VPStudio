import Foundation

enum SettingsStatusKind: Equatable, Sendable {
    case positive
    case warning
    case neutral
}

struct SettingsDestinationStatus: Equatable, Sendable {
    let message: String
    let kind: SettingsStatusKind
}

struct SettingsStatusSnapshot: Equatable, Sendable {
    var activeDebridCount = 0
    var activeIndexerCount = 0
    var hasMetadataKey = false
    var metadataProviderSummary: String?
    /// OMDb refused the saved key this session (titles load from TMDB meanwhile).
    var omdbKeyRejected = false
    var hasOpenSubtitlesKey = false
    var environmentAssetCount = 0
    var aiProvider: AIProviderKind = .anthropic
    var hasOpenAIKey = false
    var hasAnthropicKey = false
    var hasGeminiKey = false
    var hasOllamaEndpoint = true
    var hasOpenRouterKey = false
    var hasMistralKey = false
    var hasMiniMaxKey = false
    var isLocalAIEnabled = false
    var hasUsableLocalModel = false
    var hasTraktCredentials = false
    var hasTraktConnection = false
    var hasSimklCredentials = false
    var isYAWFStreamEnabled = false
    var hasYAWFStreamConfiguration = false
}

enum SettingsStatusFormatter {
    /// There is no Simkl sync, so its row exists only to remove an old sign-in.
    static let savedSimklSignIn = "Saved sign-in"

    static func status(
        for destination: SettingsDestination,
        snapshot: SettingsStatusSnapshot
    ) -> SettingsDestinationStatus {
        switch destination {
        case .debrid:
            if snapshot.activeDebridCount > 0 {
                let suffix = snapshot.activeDebridCount == 1 ? "service" : "services"
                return SettingsDestinationStatus(
                    message: "\(snapshot.activeDebridCount) active \(suffix)",
                    kind: .positive
                )
            }
            return SettingsDestinationStatus(message: "Not configured", kind: .warning)

        case .debridCloud:
            if snapshot.activeDebridCount > 0 {
                return SettingsDestinationStatus(message: "Ready to refresh", kind: .neutral)
            }
            return SettingsDestinationStatus(message: "No providers", kind: .neutral)

        case .yawfStream:
            if snapshot.isYAWFStreamEnabled, snapshot.hasYAWFStreamConfiguration {
                return SettingsDestinationStatus(message: "Enabled", kind: .positive)
            }
            if snapshot.hasYAWFStreamConfiguration {
                return SettingsDestinationStatus(message: "Saved, disabled", kind: .neutral)
            }
            return SettingsDestinationStatus(message: "Optional", kind: .neutral)

        case .indexers:
            if snapshot.activeIndexerCount > 0 {
                let suffix = snapshot.activeIndexerCount == 1 ? "indexer" : "indexers"
                return SettingsDestinationStatus(
                    message: "\(snapshot.activeIndexerCount) active \(suffix)",
                    kind: .positive
                )
            }
            return SettingsDestinationStatus(message: "No active indexers", kind: .warning)

        case .metadata:
            if snapshot.omdbKeyRejected {
                return SettingsDestinationStatus(message: "OMDb key not accepted", kind: .warning)
            }
            if snapshot.hasMetadataKey {
                return SettingsDestinationStatus(message: snapshot.metadataProviderSummary ?? "Metadata configured", kind: .positive)
            }
            return SettingsDestinationStatus(message: "TMDB key required", kind: .warning)

        case .ai:
            if snapshot.aiProvider == .local, !LocalCoreMLReleasePolicy.isAvailable {
                return SettingsDestinationStatus(
                    message: "On-device AI unavailable — choose a provider",
                    kind: .warning
                )
            }

            let availableProviders = availableAIProviders(for: snapshot)
            let resolvedProvider = AIAssistantManager.resolvedDefaultProvider(
                preferredProvider: snapshot.aiProvider,
                availableProviders: availableProviders
            )

            if let resolvedProvider {
                if resolvedProvider == snapshot.aiProvider {
                    return SettingsDestinationStatus(
                        message: "\(resolvedProvider.displayName) configured",
                        kind: .positive
                    )
                }

                return SettingsDestinationStatus(
                    message: "\(snapshot.aiProvider.displayName) unavailable — choose a provider",
                    kind: .warning
                )
            }

            if snapshot.aiProvider == .local {
                let provider = snapshot.aiProvider.displayName
                let message = snapshot.isLocalAIEnabled
                    ? "\(provider) needs a downloaded model"
                    : "\(provider) is disabled"
                return SettingsDestinationStatus(message: message, kind: .neutral)
            }

            return SettingsDestinationStatus(
                message: "\(snapshot.aiProvider.displayName) not set",
                kind: .neutral
            )

        case .trakt:
            if snapshot.hasTraktConnection {
                return SettingsDestinationStatus(message: "Connected", kind: .positive)
            }
            if snapshot.hasTraktCredentials {
                return SettingsDestinationStatus(message: "Ready to connect", kind: .neutral)
            }
            return SettingsDestinationStatus(message: "Optional", kind: .neutral)

        case .simkl:
            if snapshot.hasSimklCredentials {
                return SettingsDestinationStatus(message: savedSimklSignIn, kind: .neutral)
            }
            return SettingsDestinationStatus(message: "Unavailable in this build", kind: .neutral)

        case .imdbImport:
            return SettingsDestinationStatus(message: "CSV import via IMDb exports", kind: .neutral)

        case .player:
            return SettingsDestinationStatus(message: "Playback preferences", kind: .neutral)

        case .subtitles:
            if snapshot.hasOpenSubtitlesKey {
                return SettingsDestinationStatus(message: "OpenSubtitles enabled", kind: .positive)
            }
            return SettingsDestinationStatus(message: "Local subtitles only", kind: .neutral)

        case .appearance:
            return SettingsDestinationStatus(message: "Saved on this device", kind: .neutral)

        case .environments:
            if snapshot.environmentAssetCount > 0 {
                let suffix = snapshot.environmentAssetCount == 1 ? "asset" : "assets"
                return SettingsDestinationStatus(
                    message: "\(snapshot.environmentAssetCount) \(suffix)",
                    kind: .positive
                )
            }
            return SettingsDestinationStatus(message: "Playback spaces", kind: .neutral)

        case .library:
            return SettingsDestinationStatus(message: "Browse your library", kind: .neutral)

        case .downloads:
            return SettingsDestinationStatus(message: "Manage downloads", kind: .neutral)

        case .privacy:
            guard let mode = NetworkModeState.shared.known else {
                return SettingsDestinationStatus(message: "Can’t be read", kind: .warning)
            }
            return SettingsDestinationStatus(message: mode.title, kind: mode == .standard ? .neutral : .warning)

        case .resetData:
            return SettingsDestinationStatus(message: "Erase all app data", kind: .neutral)

        case .testMode:
            return SettingsDestinationStatus(message: "10 screens to preview", kind: .neutral)
        }
    }

    private static func availableAIProviders(for snapshot: SettingsStatusSnapshot) -> [AIProviderKind] {
        let cloudProviders = AISettingsPolicy.enabledCloudProviders(
            candidates: [
                (.anthropic, snapshot.hasAnthropicKey ? "configured" : ""),
                (.openAI, snapshot.hasOpenAIKey ? "configured" : ""),
                (.gemini, snapshot.hasGeminiKey ? "configured" : ""),
                (.openRouter, snapshot.hasOpenRouterKey ? "configured" : ""),
                (.mistral, snapshot.hasMistralKey ? "configured" : ""),
                (.minimax, snapshot.hasMiniMaxKey ? "configured" : ""),
            ]
        )

        return AIAssistantManager.availableDefaultProviders(
            configuredCloudProviders: cloudProviders,
            hasOllamaEndpoint: snapshot.hasOllamaEndpoint,
            hasUsableLocalProvider: snapshot.isLocalAIEnabled && snapshot.hasUsableLocalModel
        )
    }
}
