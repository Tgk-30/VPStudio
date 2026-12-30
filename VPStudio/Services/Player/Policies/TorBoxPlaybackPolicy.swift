import Foundation

enum TorBoxPlaybackPolicy {
    static func isTorBoxStream(_ stream: StreamInfo?) -> Bool {
        guard let stream else { return false }
        return isTorBoxServiceIdentifier(stream.debridService)
            || isKnownPlaybackURL(stream.streamURL)
    }

    static func canBypassNetworkPreflight(_ stream: StreamInfo) -> Bool {
        guard isTorBoxServiceIdentifier(stream.debridService),
              stream.streamURL.scheme?.lowercased() == "https" else {
            return false
        }

        // Trusted provenance decouples the bypass from a CDN host allowlist: a URL
        // stamped by `TorBoxService` was minted by `/torrents/requestdl` and already
        // passed `DebridRemoteStreamURLPolicy` SSRF validation, so skipping the
        // extra Range preflight cannot open an unvalidated destination. This also
        // means a NEW TorBox CDN host no longer silently reintroduces the
        // extra-connection token-starvation bug. The synchronous SSRF host check in
        // `PlaybackStreamURLResolver.resolveUncached` still runs before this bypass,
        // so validation is never weakened for arbitrary URLs.
        if stream.isTrustedDebridDirectURL {
            return true
        }

        // Back-compat for streams reconstructed without provenance (e.g. decoded
        // from persistence): recognize the currently known direct-playback URL
        // shapes on the allowlisted CDN hosts.
        return isExpectedDirectPlaybackURL(stream.streamURL)
    }

    static func preferredService(for stream: StreamInfo) -> DebridServiceType? {
        if isTorBoxStream(stream) {
            return .torBox
        }
        return DebridServiceType(rawValue: stream.debridService)
    }

    static func isTorBoxServiceIdentifier(_ value: String?) -> Bool {
        guard let value else { return false }
        let normalized = value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .filter { $0.isLetter || $0.isNumber }
        return normalized == "torbox"
    }

    static func isKnownPlaybackURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              !host.isEmpty else {
            return false
        }

        return host == "cdn.torbox.app"
            || host.hasSuffix(".tb-cdn.io")
            || host == "torbox.cloud"
            || host.hasSuffix(".torbox.cloud")
    }

    private static func isExpectedDirectPlaybackURL(_ url: URL) -> Bool {
        guard isKnownPlaybackURL(url),
              let host = url.host?.lowercased() else {
            return false
        }

        let normalizedPath = url.path
            .split(separator: "/", omittingEmptySubsequences: true)
            .map { String($0).lowercased() }
        guard !normalizedPath.isEmpty else { return false }

        if host.hasSuffix(".tb-cdn.io") {
            return normalizedPath.first == "dld"
        }

        if host == "cdn.torbox.app" {
            return normalizedPath.first == "dl"
        }

        if host == "torbox.cloud" || host.hasSuffix(".torbox.cloud") {
            return normalizedPath.count >= 2
                && normalizedPath.first != "api"
                && normalizedPath.first != "oauth"
                && normalizedPath.first != "redirect"
        }

        return false
    }
}
