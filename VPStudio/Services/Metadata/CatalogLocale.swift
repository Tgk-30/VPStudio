import Foundation

/// Display metadata is independent of original-language filtering, the app's
/// interface language, playback track preferences and maturity controls.
struct CatalogLocale: Codable, Equatable, Sendable {
    enum Language: String, Codable, CaseIterable, Sendable {
        case english = "en-US", portuguese = "pt-BR", french = "fr-FR", spanish = "es-ES"
        case german = "de-DE", italian = "it-IT", arabic = "ar-AE", japanese = "ja-JP"

        var title: String {
            switch self {
            case .english: "English (US)"
            case .portuguese: "Português (Brasil)"
            case .french: "Français (France)"
            case .spanish: "Español (España)"
            case .german: "Deutsch (Deutschland)"
            case .italian: "Italiano (Italia)"
            case .arabic: "العربية (الإمارات)"
            case .japanese: "日本語"
            }
        }
    }

    enum Region: String, Codable, CaseIterable, Sendable {
        case us = "US", canada = "CA", uk = "GB", australia = "AU", brazil = "BR"
        case france = "FR", spain = "ES", germany = "DE", italy = "IT", uae = "AE", japan = "JP"

        var title: String {
            switch self {
            case .us: "United States"
            case .canada: "Canada"
            case .uk: "United Kingdom"
            case .australia: "Australia"
            case .brazil: "Brazil"
            case .france: "France"
            case .spain: "Spain"
            case .germany: "Germany"
            case .italy: "Italy"
            case .uae: "United Arab Emirates"
            case .japan: "Japan"
            }
        }
    }

    var language: Language = .english
    var region: Region = .us

    /// One edit maps to one profile PUT. Never serialize the rest of the profile.
    enum Change: Sendable {
        case language(Language), region(Region)

        var field: String {
            switch self {
            case .language: "metadata_language"
            case .region: "metadata_region"
            }
        }

        var value: String {
            switch self {
            case .language(let language): language.rawValue
            case .region(let region): region.rawValue
            }
        }
    }

    func applying(_ change: Change) -> Self {
        var updated = self
        switch change {
        case .language(let language): updated.language = language
        case .region(let region): updated.region = region
        }
        return updated
    }

    static func stored(_ raw: String?) throws -> Self {
        guard let raw else { return .init() }
        return try JSONDecoder().decode(Self.self, from: Data(raw.utf8))
    }
}

enum CatalogLocaleError: Error { case changed, unconfirmed }

struct YAWFCatalogLocale: Equatable, Sendable {
    let authority: YAWFHistoryAuthority
    let viewer: YAWFViewingProfiles.Profile
    let canEdit: Bool
    let locale: CatalogLocale

    /// Decode only the two catalog fields, never retain arbitrary account settings.
    struct Response: Decodable {
        struct Values: Decodable {
            enum CodingKeys: String, CodingKey {
                case metadataLanguage = "metadata_language"
                case metadataRegion = "metadata_region"
            }

            let metadataLanguage: CatalogLocale.Language?
            let metadataRegion: CatalogLocale.Region?
        }
        let settings: Values

        var locale: CatalogLocale {
            .init(language: settings.metadataLanguage ?? .english, region: settings.metadataRegion ?? .us)
        }
    }
}
