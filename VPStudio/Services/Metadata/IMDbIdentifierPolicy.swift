import Foundation

enum IMDbIdentifierPolicy {
    static func normalizedID(from value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              // Keep legacy short fixture IDs readable while placing a hard
              // bound on provider-controlled IDs before they become cache keys,
              // URLs, database identities, or SwiftUI identifiers.
              trimmed.range(of: #"^tt\d{1,12}$"#, options: [.caseInsensitive, .regularExpression]) != nil else {
            return nil
        }
        return trimmed.lowercased()
    }

    static func firstID(in value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        if let direct = normalizedID(from: trimmed) {
            return direct
        }

        guard let components = URLComponents(string: trimmed),
              let host = components.host?.lowercased(),
              host == "imdb.com" || host.hasSuffix(".imdb.com") else {
            return nil
        }

        return components.path
            .split(separator: "/", omittingEmptySubsequences: true)
            .lazy
            .compactMap { normalizedID(from: String($0)) }
            .first
    }

    static func appScopedID(in value: String?) -> String? {
        scopedID(
            in: value,
            prefixes: [
                "imdb-",
                "omdb-",
                "movie-imdb-",
                "series-imdb-",
                "movie-omdb-",
                "series-omdb-",
            ]
        )
    }

    static func episodeScopedID(in value: String?) -> String? {
        scopedID(
            in: value,
            prefixes: [
                "episode-imdb-",
                "episode-omdb-",
            ]
        )
    }

    /// The single application identity used for an IMDb-backed title.
    ///
    /// OMDb's HTTP API accepts a bare IMDb id, but a bare id does not carry the
    /// media kind needed by local joins and can collide with legacy, unscoped
    /// provider ids. Keep the scoped value everywhere inside the app and call
    /// `bareIDForOMDbRequest(from:)` only while building an OMDb request.
    static func canonicalMediaID(imdbID: String, type: MediaType) -> String? {
        guard let normalized = normalizedID(from: imdbID) else { return nil }
        return "\(type.rawValue)-omdb-\(normalized)"
    }

    static func canonicalMediaID(from value: String?, type: MediaType) -> String? {
        guard let imdbID = appScopedID(in: value) else { return nil }
        return canonicalMediaID(imdbID: imdbID, type: type)
    }

    static func canonicalEpisodeID(imdbID: String) -> String? {
        guard let normalized = normalizedID(from: imdbID) else { return nil }
        return "episode-omdb-\(normalized)"
    }

    static func canonicalEpisodeID(from value: String?) -> String? {
        guard let imdbID = episodeScopedID(in: value) else { return nil }
        return canonicalEpisodeID(imdbID: imdbID)
    }

    /// Strips app scoping at the OMDb transport boundary.
    static func bareIDForOMDbRequest(from value: String?) -> String? {
        appScopedID(in: value)
    }

    private static func scopedID(in value: String?, prefixes: [String]) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        if let direct = firstID(in: trimmed) {
            return direct
        }

        let lower = trimmed.lowercased()
        for prefix in prefixes {
            guard lower.hasPrefix(prefix) else { continue }
            return normalizedID(from: String(lower.dropFirst(prefix.count)))
        }
        return nil
    }
}
