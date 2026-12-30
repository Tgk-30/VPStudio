import Foundation

struct YAWFSubtitleSearchRequest: Encodable, Equatable, Sendable {
    let imdbId: String?
    let query: String?
    let season: Int?
    let episode: Int?
    let languages: [String]
}

enum YAWFSubtitleCatalogPolicy {
    static let maximumSearchReplyBytes = 1_024 * 1_024
    static let maximumFetchReplyBytes = 16 * 1_024 * 1_024
    static let maximumResults = 30
    static let requiresIdentityMessage = "YAWF Stream needs this title’s name or IMDb ID. Specials need an exact episode IMDb ID."

    static func languages(_ values: [String]) -> [String] {
        var seen = Set<String>()
        var normalized: [String] = []
        for rawValue in values {
            let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard (1...12).contains(value.utf8.count),
                  value.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }),
                  seen.insert(value).inserted else { continue }
            normalized.append(value)
            if normalized.count == 10 { break }
        }
        return normalized.isEmpty ? ["en"] : normalized
    }

    static func errorMessage(_ error: any Error) -> String {
        guard let error = error as? YAWFStreamError else { return "Couldn’t load a readable subtitle from YAWF Stream." }
        switch error {
        case .subtitleCatalogChanged:
            return "The YAWF Stream connection changed. Search again before downloading."
        case .notEnabled, .invalidServerURL, .insecureHTTPRequiresOptIn, .insecureHTTPLocalOnly, .setupRequired,
             .credentialsRequired, .twoFactorCodeRequired, .signInRequired, .savedSessionUnreadable, .invalidTwoFactorCode:
            return error.localizedDescription
        case .server(400, _):
            return "Check the OpenSubtitles key in YAWF Stream’s settings."
        case .server(401, _):
            return "Your YAWF Stream session expired. Try again or reconnect in Settings."
        case .server(403, _):
            return "Subtitle access is restricted for this YAWF Stream profile."
        case .server(404, _), .server(405, _), .server(501, _):
            return "This YAWF Stream server doesn’t offer subtitle search or downloads."
        case .server(429, _):
            return "Too many subtitle requests. Wait a moment, then try again."
        case .server(422, _), .invalidResponse:
            return "YAWF Stream returned no readable subtitle."
        default:
            return "Couldn’t load subtitles from YAWF Stream. Check the server connection and try again."
        }
    }
}
