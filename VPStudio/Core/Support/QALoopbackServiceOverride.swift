import Foundation

#if DEBUG
/// QA only: points one outside service at a mock on this Mac, so acceptance
/// can press a flow that otherwise needs a live account. A launch variable
/// names the mock's base URL (for example
/// `VPSTUDIO_QA_SUBTITLES_BASE_URL=http://127.0.0.1:8765/api/v1`).
///
/// An override is accepted only in a DEBUG QA launch that also keeps every
/// connection on this Mac (`VPSTUDIO_QA_LOOPBACK_ONLY=1`, `QALoopbackOnly`),
/// and only for a plain loopback address: 127.x.x.x, ::1 or localhost, http
/// or https, with no credentials, query or fragment. Anything else is refused
/// with one `VPSTUDIO_QA_OVERRIDE_REFUSED` line on standard error, and the
/// service keeps its real address. None of this is compiled into release.
enum QALoopbackServiceOverride {
    enum Service: String, CaseIterable, Sendable {
        case subtitles
        /// The Settings page's key checks only (`MetadataCredentialValidationRunner`).
        case tmdbKeyCheck, omdbKeyCheck

        var variable: String {
            switch self {
            case .subtitles: "VPSTUDIO_QA_SUBTITLES_BASE_URL"
            case .tmdbKeyCheck: "VPSTUDIO_QA_TMDB_BASE_URL"
            case .omdbKeyCheck: "VPSTUDIO_QA_OMDB_BASE_URL"
            }
        }
    }

    enum Refusal: String, Sendable, Equatable {
        /// The launch isn't a QA launch kept on loopback.
        case notLoopbackOnlyLaunch = "not-a-loopback-only-qa-launch"
        /// The value isn't a plain http(s) URL on a loopback address.
        case notLoopbackAddress = "not-a-loopback-address"
    }

    enum Outcome: Sendable, Equatable {
        case absent
        case accepted(URL)
        case refused(Refusal)
    }

    /// What `environment` asks for `service`. Pure, so tests can stand in for
    /// a launch.
    static func evaluate(_ service: Service, environment: QARuntimeOptions.EnvironmentSnapshot) -> Outcome {
        guard let raw = environment.string(service.variable) else { return .absent }
        guard environment.isQAEnabled, environment.value("VPSTUDIO_QA_LOOPBACK_ONLY") == "1" else {
            return .refused(.notLoopbackOnlyLaunch)
        }
        guard let url = URL(string: raw), isPlainLoopbackURL(url) else { return .refused(.notLoopbackAddress) }
        return .accepted(url)
    }

    /// The accepted base URL, or nil. One line goes to `log` either way.
    static func resolve(_ service: Service, environment: QARuntimeOptions.EnvironmentSnapshot,
                        log: (String) -> Void) -> URL? {
        switch evaluate(service, environment: environment) {
        case .absent:
            return nil
        case .accepted(let url):
            log("VPSTUDIO_QA_OVERRIDE_ACCEPTED variable=\(service.variable)")
            return url
        case .refused(let refusal):
            // The variable and the reason only: never the value, which could
            // carry a host, path or query worth keeping out of logs.
            log("VPSTUDIO_QA_OVERRIDE_REFUSED variable=\(service.variable) reason=\(refusal.rawValue)")
            return nil
        }
    }

    /// This launch's override for `service`, or nil.
    static func baseURL(for service: Service) -> URL? {
        launchOverrides[service] ?? nil
    }

    /// Whether `url` is on the same scheme, host and port as `base`: the only
    /// answers and links a service admits from its accepted mock.
    static func isSameOrigin(_ url: URL?, as base: URL) -> Bool {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == base.scheme?.lowercased(),
              let host = url.host()?.lowercased(), host == base.host()?.lowercased() else { return false }
        return effectivePort(url) == effectivePort(base)
    }

    static func isPlainLoopbackURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { return false }
        return isLoopbackHost(url.host())
    }

    static func isLoopbackHost(_ host: String?) -> Bool {
        guard let host = host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]")), !host.isEmpty else {
            return false
        }
        if host == "localhost" || host == "::1" { return true }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count == 4, labels.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }) else {
            return false
        }
        let parts = labels.compactMap { Int($0) }
        return parts.count == 4 && parts[0] == 127 && parts.allSatisfy { (0...255).contains($0) }
    }

    private static func effectivePort(_ url: URL) -> Int? {
        url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80)
    }

    private static let launchOverrides: [Service: URL?] = {
        var overrides: [Service: URL?] = [:]
        for service in Service.allCases {
            overrides[service] = resolve(service, environment: QARuntimeOptions.environment) {
                FileHandle.standardError.write(Data(($0 + "\n").utf8))
            }
        }
        return overrides
    }()
}
#endif
