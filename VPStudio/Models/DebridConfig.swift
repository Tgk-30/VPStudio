import Foundation
import GRDB

enum SecretReferenceBindingError: LocalizedError, Equatable, Sendable {
    case mismatchedConfigurationReference

    var errorDescription: String? {
        "Stored credential reference does not belong to this configuration. Re-enter the credential."
    }
}

enum StremioEndpointSecretPolicy {
    private struct Payload: Codable {
        let baseURL: String
        let endpointPath: String
        let apiKey: String?
    }

    static func requiresProtection(baseURL: String?, endpointPath: String) -> Bool {
        guard let baseURL,
              let components = URLComponents(string: baseURL) else {
            return false
        }
        if components.user?.isEmpty == false || components.password?.isEmpty == false
            || components.query != nil || components.fragment != nil {
            return true
        }

        let baseSegments = secretBearingSegments(in: components.path)
        let endpointSegments = secretBearingSegments(in: endpointPath)
        return !baseSegments.isEmpty || !endpointSegments.isEmpty
    }

    static func encodedPayload(baseURL: String, endpointPath: String, apiKey: String? = nil) throws -> String {
        let data = try JSONEncoder().encode(Payload(
            baseURL: baseURL,
            endpointPath: endpointPath,
            apiKey: apiKey
        ))
        guard let value = String(data: data, encoding: .utf8) else {
            throw SecretReferenceBindingError.mismatchedConfigurationReference
        }
        return value
    }

    static func decodedPayload(_ value: String) -> (baseURL: String, endpointPath: String, apiKey: String?)? {
        guard let data = value.data(using: .utf8),
              let payload = try? JSONDecoder().decode(Payload.self, from: data) else {
            return nil
        }
        return (payload.baseURL, payload.endpointPath, payload.apiKey)
    }

    static func publicOrigin(from baseURL: String) -> String? {
        guard var components = URLComponents(string: baseURL),
              components.scheme != nil,
              components.host?.isEmpty == false else {
            return nil
        }
        components.user = nil
        components.password = nil
        components.path = ""
        components.query = nil
        components.fragment = nil
        return components.url?.absoluteString
    }

    private static func secretBearingSegments(in path: String) -> [Substring] {
        path.split(separator: "/").filter {
            $0.caseInsensitiveCompare("manifest.json") != .orderedSame
        }
    }
}

enum DebridServiceType: String, Codable, Sendable, CaseIterable, Identifiable {
    case realDebrid = "real_debrid"
    case allDebrid = "all_debrid"
    case premiumize = "premiumize"
    case torBox = "torbox"
    case debridLink = "debrid_link"
    case offcloud = "offcloud"
    case easyNews = "easynews"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .realDebrid: return "Real-Debrid"
        case .allDebrid: return "AllDebrid"
        case .premiumize: return "Premiumize"
        case .torBox: return "TorBox"
        case .debridLink: return "Debrid-Link"
        case .offcloud: return "Offcloud"
        case .easyNews: return "EasyNews"
        }
    }

    var baseURL: String {
        switch self {
        case .realDebrid: return "https://api.real-debrid.com/rest/1.0"
        case .allDebrid: return "https://api.alldebrid.com/v4"
        case .premiumize: return "https://www.premiumize.me/api"
        case .torBox: return "https://api.torbox.app/v1/api"
        case .debridLink: return "https://debrid-link.com/api/v2"
        case .offcloud: return "https://offcloud.com/api"
        case .easyNews: return "https://members.easynews.com"
        }
    }
}

struct DebridConfig: Codable, Sendable, Identifiable, Equatable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "debrid_configs"

    var id: String
    var serviceType: DebridServiceType
    var apiTokenRef: String
    var isActive: Bool
    var priority: Int
    var createdAt: Date
    var updatedAt: Date

    enum Columns: String, ColumnExpression {
        case id, serviceType, apiTokenRef, isActive, priority, createdAt, updatedAt
    }

    func encode(to container: inout PersistenceContainer) {
        container[Columns.id] = id
        container[Columns.serviceType] = serviceType.rawValue
        container[Columns.apiTokenRef] = apiTokenRef
        container[Columns.isActive] = isActive
        container[Columns.priority] = priority
        container[Columns.createdAt] = createdAt
        container[Columns.updatedAt] = updatedAt
    }

    init(row: Row) throws {
        id = row[Columns.id]
        let typeRaw: String = row[Columns.serviceType]
        serviceType = DebridServiceType(rawValue: typeRaw) ?? .realDebrid
        apiTokenRef = row[Columns.apiTokenRef]
        isActive = row[Columns.isActive]
        priority = row[Columns.priority]
        createdAt = row[Columns.createdAt]
        updatedAt = row[Columns.updatedAt]
    }

    init(
        id: String = UUID().uuidString,
        serviceType: DebridServiceType,
        apiTokenRef: String,
        isActive: Bool = true,
        priority: Int = 0,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.serviceType = serviceType
        self.apiTokenRef = apiTokenRef
        self.isActive = isActive
        self.priority = priority
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// EasyNews does not participate in the shared magnet resolve flow.
    var supportsSharedMagnetResolveFlow: Bool {
        serviceType != .easyNews
    }
}

extension DebridConfig {
    nonisolated static func secretKey(for id: String, serviceType: DebridServiceType) -> String {
        SecretKey.debridToken(service: serviceType, configId: id)
    }

    nonisolated var secretKey: String {
        Self.secretKey(for: id, serviceType: serviceType)
    }

    private var legacyServiceSecretKey: String {
        SecretKey.debridToken(service: serviceType)
    }

    private func permits(referenceKey: String) -> Bool {
        referenceKey == secretKey || referenceKey == legacyServiceSecretKey
    }

    private var normalizedStoredToken: String? {
        let storedToken = apiTokenRef.trimmingCharacters(in: .whitespacesAndNewlines)
        return storedToken.isEmpty ? nil : storedToken
    }

    var shouldDeleteStoredSecretAfterPersisting: Bool {
        normalizedStoredToken == nil
    }

    func resolvedToken(using secretStore: any SecretStore) async throws -> String? {
        guard let storedToken = normalizedStoredToken else {
            return nil
        }

        if let referenceKey = SecretReference.decode(storedToken) {
            guard permits(referenceKey: referenceKey) else {
                throw SecretReferenceBindingError.mismatchedConfigurationReference
            }
            let token = try await secretStore.getSecret(for: referenceKey)
            if referenceKey != secretKey, let token {
                try await secretStore.setSecret(token, for: secretKey)
            }
            return token
        }

        // Legacy plaintext rows are only readable after they pass through the
        // current secret-store path; callers should not treat plaintext DB
        // storage as a normal steady-state read format.
        try await secretStore.setSecret(storedToken, for: secretKey)
        return storedToken
    }

    func resolvedCopy(using secretStore: any SecretStore) async throws -> DebridConfig {
        var copy = self
        copy.apiTokenRef = try await resolvedToken(using: secretStore) ?? ""
        return copy
    }

    func persistedCopy(using secretStore: any SecretStore) async throws -> (config: DebridConfig, changed: Bool) {
        var copy = self
        guard let normalizedToken = normalizedStoredToken else {
            copy.apiTokenRef = ""
            return (copy, copy.apiTokenRef != apiTokenRef)
        }

        if let referenceKey = SecretReference.decode(normalizedToken) {
            guard permits(referenceKey: referenceKey) else {
                throw SecretReferenceBindingError.mismatchedConfigurationReference
            }
            if referenceKey != secretKey,
               let token = try await secretStore.getSecret(for: referenceKey) {
                try await secretStore.setSecret(token, for: secretKey)
            }
            let encoded = SecretReference.encode(key: secretKey)
            copy.apiTokenRef = encoded
            return (copy, encoded != apiTokenRef)
        }

        try await secretStore.setSecret(normalizedToken, for: secretKey)
        let encoded = SecretReference.encode(key: secretKey)
        copy.apiTokenRef = encoded
        return (copy, true)
    }

    func deleteStoredSecret(using secretStore: any SecretStore) async throws {
        try await secretStore.deleteSecret(for: secretKey)
    }
}

struct IndexerConfig: Codable, Sendable, Identifiable, Equatable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "indexer_configs"

    var id: String
    var name: String
    var indexerType: IndexerType
    var baseURL: String?
    var apiKey: String?
    var isActive: Bool
    var priority: Int
    var providerSubtype: ProviderSubtype
    var endpointPath: String
    var categoryFilter: String?
    var apiKeyTransport: APIKeyTransport

    enum IndexerType: String, Codable, Sendable, CaseIterable {
        case apiBay = "apibay"
        case yts = "yts"
        case eztv = "eztv"
        case jackett = "jackett"
        case prowlarr = "prowlarr"
        case torznab = "torznab"
        case zilean = "zilean"
        case stremio = "stremio"
    }

    enum ProviderSubtype: String, Codable, Sendable, CaseIterable {
        case jackett
        case prowlarr
        case customTorznab = "custom_torznab"
        case stremioAddon = "stremio_addon"
        case builtIn = "built_in"
    }

    enum APIKeyTransport: String, Codable, Sendable, CaseIterable {
        case query
        case header
    }

    enum Columns: String, ColumnExpression {
        case id, name, indexerType, baseURL, apiKey, isActive, priority
        case providerSubtype, endpointPath, categoryFilter, apiKeyTransport
    }

    func encode(to container: inout PersistenceContainer) {
        container[Columns.id] = id
        container[Columns.name] = name
        container[Columns.indexerType] = indexerType.rawValue
        container[Columns.baseURL] = baseURL
        container[Columns.apiKey] = apiKey
        container[Columns.isActive] = isActive
        container[Columns.priority] = priority
        container[Columns.providerSubtype] = providerSubtype.rawValue
        container[Columns.endpointPath] = endpointPath
        container[Columns.categoryFilter] = categoryFilter
        container[Columns.apiKeyTransport] = apiKeyTransport.rawValue
    }

    init(row: Row) throws {
        id = row[Columns.id]
        name = row[Columns.name]
        let typeRaw: String = row[Columns.indexerType]
        indexerType = IndexerType(rawValue: typeRaw) ?? .torznab
        baseURL = row[Columns.baseURL]
        apiKey = row[Columns.apiKey]
        isActive = row[Columns.isActive]
        priority = row[Columns.priority]

        if let subtypeRaw: String = row[Columns.providerSubtype],
           let parsedSubtype = ProviderSubtype(rawValue: subtypeRaw) {
            providerSubtype = parsedSubtype
        } else {
            providerSubtype = indexerType.defaultProviderSubtype
        }

        if let endpointPathValue: String = row[Columns.endpointPath], !endpointPathValue.isEmpty {
            endpointPath = endpointPathValue
        } else {
            endpointPath = indexerType.defaultEndpointPath
        }

        categoryFilter = row[Columns.categoryFilter]

        if let transportRaw: String = row[Columns.apiKeyTransport],
           let parsedTransport = APIKeyTransport(rawValue: transportRaw) {
            apiKeyTransport = parsedTransport
        } else {
            apiKeyTransport = indexerType.defaultAPIKeyTransport
        }
    }

    init(
        id: String = UUID().uuidString,
        name: String,
        indexerType: IndexerType,
        baseURL: String? = nil,
        apiKey: String? = nil,
        isActive: Bool = true,
        priority: Int = 0,
        providerSubtype: ProviderSubtype? = nil,
        endpointPath: String? = nil,
        categoryFilter: String? = nil,
        apiKeyTransport: APIKeyTransport? = nil
    ) {
        self.id = id
        self.name = name
        self.indexerType = indexerType
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.isActive = isActive
        self.priority = priority
        self.providerSubtype = providerSubtype ?? indexerType.defaultProviderSubtype
        self.endpointPath = endpointPath ?? indexerType.defaultEndpointPath
        self.categoryFilter = categoryFilter
        self.apiKeyTransport = apiKeyTransport ?? indexerType.defaultAPIKeyTransport
    }
}

extension IndexerConfig {
    nonisolated static func secretKey(for id: String) -> String {
        SecretKey.setting("indexer.\(id).api_key")
    }

    nonisolated var secretKey: String {
        Self.secretKey(for: id)
    }

    func resolvedAPIKey(using secretStore: any SecretStore) async throws -> String? {
        guard let storedAPIKey = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines),
              !storedAPIKey.isEmpty else {
            return nil
        }

        if let referenceKey = SecretReference.decode(storedAPIKey) {
            guard referenceKey == secretKey else {
                throw SecretReferenceBindingError.mismatchedConfigurationReference
            }
            return try await secretStore.getSecret(for: secretKey)
        }

        return storedAPIKey
    }

    func resolvedCopy(using secretStore: any SecretStore) async throws -> IndexerConfig {
        var copy = self
        if indexerType == .stremio,
           let storedReference = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines),
           let referenceKey = SecretReference.decode(storedReference) {
            guard referenceKey == secretKey else {
                throw SecretReferenceBindingError.mismatchedConfigurationReference
            }
            guard let storedPayload = try await secretStore.getSecret(for: secretKey),
                  let endpoint = StremioEndpointSecretPolicy.decodedPayload(storedPayload) else {
                throw SecretReferenceBindingError.mismatchedConfigurationReference
            }
            copy.baseURL = endpoint.baseURL
            copy.endpointPath = endpoint.endpointPath
            copy.apiKey = endpoint.apiKey
            return copy
        }
        copy.apiKey = try await resolvedAPIKey(using: secretStore)
        return copy
    }

    var shouldDeleteStoredSecretAfterPersisting: Bool {
        guard let normalizedAPIKey = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return true
        }
        return normalizedAPIKey.isEmpty
    }

    func persistedCopy(using secretStore: any SecretStore) async throws -> (config: IndexerConfig, changed: Bool) {
        var copy = self
        let normalizedAPIKey = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines)

        if indexerType == .stremio,
           let normalizedAPIKey,
           !normalizedAPIKey.isEmpty,
           SecretReference.decode(normalizedAPIKey) == nil,
           let baseURL = baseURL?.trimmingCharacters(in: .whitespacesAndNewlines),
           !baseURL.isEmpty,
           let publicOrigin = StremioEndpointSecretPolicy.publicOrigin(from: baseURL) {
            let payload = try StremioEndpointSecretPolicy.encodedPayload(
                baseURL: baseURL,
                endpointPath: endpointPath,
                apiKey: normalizedAPIKey
            )
            try await secretStore.setSecret(payload, for: secretKey)
            copy.baseURL = publicOrigin
            copy.endpointPath = "/manifest.json"
            copy.apiKey = SecretReference.encode(key: secretKey)
            return (copy, true)
        }

        guard let normalizedAPIKey, !normalizedAPIKey.isEmpty else {
            if indexerType == .stremio,
               let baseURL = baseURL?.trimmingCharacters(in: .whitespacesAndNewlines),
               !baseURL.isEmpty,
               StremioEndpointSecretPolicy.requiresProtection(
                   baseURL: baseURL,
                   endpointPath: endpointPath
               ),
               let publicOrigin = StremioEndpointSecretPolicy.publicOrigin(from: baseURL) {
                let payload = try StremioEndpointSecretPolicy.encodedPayload(
                    baseURL: baseURL,
                    endpointPath: endpointPath
                )
                try await secretStore.setSecret(payload, for: secretKey)
                copy.baseURL = publicOrigin
                copy.endpointPath = "/manifest.json"
                copy.apiKey = SecretReference.encode(key: secretKey)
                return (copy, true)
            }
            copy.apiKey = nil
            return (copy, apiKey != nil)
        }

        if let referenceKey = SecretReference.decode(normalizedAPIKey) {
            guard referenceKey == secretKey else {
                throw SecretReferenceBindingError.mismatchedConfigurationReference
            }
            let encoded = SecretReference.encode(key: secretKey)
            copy.apiKey = encoded
            return (copy, encoded != apiKey)
        }

        try await secretStore.setSecret(normalizedAPIKey, for: secretKey)
        let encoded = SecretReference.encode(key: secretKey)
        copy.apiKey = encoded
        return (copy, true)
    }

    func deleteStoredSecret(using secretStore: any SecretStore) async throws {
        try await secretStore.deleteSecret(for: secretKey)
    }
}

enum IndexerURLSecurityPolicy {
    static let validationMessage = "Enter a valid HTTPS base URL, or HTTP localhost, .local, or LAN IP URL."
    static let apiKeyTransportValidationMessage = "API-key indexers must use HTTPS, or HTTP localhost/loopback for same-device services."
    static let protectedStremioTransportValidationMessage = "Stremio endpoints containing a token or private configuration path must use HTTPS, or HTTP localhost/loopback for same-device services."

    static func permits(url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              !hasEmbeddedCredentials(components) else {
            return false
        }
        return permits(scheme: components.scheme, host: components.host)
    }

    static func permitsBaseURL(_ value: String) -> Bool {
        guard let components = URLComponents(string: value),
              let scheme = components.scheme,
              let host = components.host,
              !host.isEmpty,
              !hasEmbeddedCredentials(components),
              components.query == nil,
              components.fragment == nil else {
            return false
        }
        return permits(scheme: scheme, host: host)
    }

    static func permitsAPIKeyTransport(baseURL value: String, apiKey: String?) -> Bool {
        guard hasAPIKey(apiKey) else { return true }
        guard let components = URLComponents(string: value),
              let scheme = components.scheme,
              let host = components.host,
              !host.isEmpty else {
            return false
        }
        return permitsAPIKeyTransport(scheme: scheme, host: host)
    }

    static func permitsStremioEndpointTransport(baseURL value: String, endpointPath: String) -> Bool {
        guard permitsBaseURL(value) else { return false }
        guard StremioEndpointSecretPolicy.requiresProtection(
            baseURL: value,
            endpointPath: endpointPath
        ) else {
            return true
        }
        guard let components = URLComponents(string: value) else { return false }
        return permitsAPIKeyTransport(scheme: components.scheme, host: components.host)
    }

    static func permitsAPIKeyTransport(url: URL, apiKey: String?) -> Bool {
        guard hasAPIKey(apiKey) else { return true }
        return permitsCredentialedTransport(url: url)
    }

    static func permitsCredentialedTransport(url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme,
              let host = components.host,
              !host.isEmpty else {
            return false
        }
        return permitsAPIKeyTransport(scheme: scheme, host: host)
    }

    private static func hasEmbeddedCredentials(_ components: URLComponents) -> Bool {
        components.user?.isEmpty == false || components.password?.isEmpty == false
    }

    private static func hasAPIKey(_ value: String?) -> Bool {
        value?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }

    static func permits(scheme: String?, host: String?) -> Bool {
        guard let scheme = scheme?.lowercased(),
              let host,
              !host.isEmpty else {
            return false
        }

        if scheme == "https" {
            return true
        }

        // Cleartext HTTP is only permitted to an explicit local/private destination
        // (localhost, `.local`, or a literal private IP) — not to a bare single-label
        // DNS name, which must use HTTPS as a user-typed indexer base URL.
        return scheme == "http" && isExplicitLocalOrPrivateHost(host)
    }

    static func permitsAPIKeyTransport(scheme: String?, host: String?) -> Bool {
        guard let scheme = scheme?.lowercased(),
              let host,
              !host.isEmpty else {
            return false
        }

        if scheme == "https" {
            return true
        }

        return scheme == "http" && isLoopbackHost(host)
    }

    /// This device only: an API key may go here without encryption.
    static func isLoopbackHost(_ host: String) -> Bool {
        LocalNetworkAddress.kind(of: host) == .thisDevice
    }

    /// The viewer's own device or network, a name without a dot included.
    /// Wider than what `permits` allows over cleartext HTTP.
    static func isLocalOrPrivateHost(_ host: String) -> Bool {
        LocalNetworkAddress.kind(of: host) != nil
    }

    /// Where an indexer without an API key may use cleartext HTTP. A name
    /// without a dot needs HTTPS here, as a typed base URL: `http://prowlarr`
    /// is refused while `http://192.168.1.5` and `http://nas.local` are allowed.
    static func isExplicitLocalOrPrivateHost(_ host: String) -> Bool {
        guard let kind = LocalNetworkAddress.kind(of: host) else { return false }
        return kind.allowsPlainHTTP && kind != .shortName
    }
}

extension IndexerConfig.IndexerType {
    var displayName: String {
        switch self {
        case .apiBay:
            return "APiBay"
        case .yts:
            return "YTS"
        case .eztv:
            return "EZTV"
        case .jackett:
            return "Jackett"
        case .prowlarr:
            return "Prowlarr"
        case .torznab:
            return "Torznab"
        case .zilean:
            return "Zilean"
        case .stremio:
            return "Stremio"
        }
    }

    var isBuiltIn: Bool {
        switch self {
        case .apiBay, .yts, .eztv:
            return true
        case .jackett, .prowlarr, .torznab, .zilean, .stremio:
            return false
        }
    }

    var defaultProviderSubtype: IndexerConfig.ProviderSubtype {
        switch self {
        case .apiBay, .yts, .eztv:
            return .builtIn
        case .jackett:
            return .jackett
        case .prowlarr:
            return .prowlarr
        case .torznab, .zilean:
            return .customTorznab
        case .stremio:
            return .stremioAddon
        }
    }

    var defaultEndpointPath: String {
        switch self {
        case .apiBay, .yts, .eztv:
            return ""
        case .jackett:
            return "/api/v2.0/indexers/all/results/torznab/api"
        case .prowlarr:
            return "/api/v1/search"
        case .torznab, .zilean:
            return "/api"
        case .stremio:
            return "/manifest.json"
        }
    }

    var defaultAPIKeyTransport: IndexerConfig.APIKeyTransport {
        switch self {
        case .jackett, .prowlarr, .torznab:
            return .header
        default:
            return .query
        }
    }
}
