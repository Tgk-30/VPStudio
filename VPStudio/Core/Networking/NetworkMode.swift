import Foundation
import os

/// YAWF Stream's privacy mode: which outside connections the app may make.
enum NetworkMode: String, CaseIterable, Identifiable, Sendable {
    case standard, fullLocal, offline

    var id: String { rawValue }

    /// Never set is Standard. A stored text that names no mode is nil: it may have been a restriction.
    static func resolved(_ raw: String?) -> Self? {
        guard let raw else { return .standard }
        return Self(rawValue: raw)
    }

    var title: String {
        switch self {
        case .standard: "Standard"
        case .fullLocal: "Full Local"
        case .offline: "Offline"
        }
    }

    var summary: String {
        switch self {
        case .standard: "All app connections are available."
        case .fullLocal: "Keep the media essentials and turn off extras."
        case .offline: "Use cached titles and downloaded files."
        }
    }

    var detail: String {
        switch self {
        case .standard:
            "Allows metadata, artwork, ratings, debrid, indexers, subtitles, sync, environment downloads and external AI."
        case .fullLocal:
            "Allows metadata, artwork, ratings, debrid, indexers, subtitles, video streaming, your YAWF server and your media sources, including signed-in Google Drive, Dropbox and OneDrive accounts. Blocks external AI, Trakt and Simkl sync, environment downloads and trailers."
        case .offline:
            "Browse saved titles and play downloads. Only a YAWF server and media on your local network can connect. Internet services and AI connections are off."
        }
    }
}

/// What a connection is for. Each URLSession is tagged with one.
enum NetworkCategory: String, CaseIterable, Sendable {
    case metadata, artwork, debrid, indexers, subtitles, yawfServer, streaming, ai, sync, environments
}

enum NetworkModePolicy {
    static func allows(_ category: NetworkCategory, mode: NetworkMode, host: String?) -> Bool {
        switch mode {
        case .standard:
            return true
        case .fullLocal:
            switch category {
            case .metadata, .artwork, .debrid, .indexers, .subtitles, .yawfServer, .streaming: return true
            case .ai, .sync, .environments: return false
            }
        case .offline:
            // Your own server or media on the local network stays reachable.
            guard category == .yawfServer || category == .streaming else { return false }
            return isLocal(host)
        }
    }

    /// Loopback, link-local, private IPv4 ranges and `.local` names.
    static func isLocal(_ host: String?) -> Bool {
        guard let host = host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]")), !host.isEmpty else {
            return false
        }
        if host == "localhost" || host.hasSuffix(".local") || host == "::1" { return true }
        if host.hasPrefix("fe80:") || host.hasPrefix("fc") || host.hasPrefix("fd") { return host.contains(":") }
        // Do not discard DNS labels and accidentally classify a public name as a LAN address.
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count == 4, labels.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return false }
        let parts = labels.compactMap { Int($0) }
        guard parts.count == 4, parts.allSatisfy({ (0...255).contains($0) }) else { return false }
        switch (parts[0], parts[1]) {
        case (127, _), (10, _), (192, 168), (169, 254): return true
        case (172, 16...31): return true
        default: return false
        }
    }

    /// Whether a stream URL may be played in this mode. Local files always can.
    static func allowsPlayback(of url: URL, mode: NetworkMode) -> Bool {
        if url.isFileURL { return true }
        return allows(.streaming, mode: mode, host: url.host())
    }

    static var blockedMessage: String {
        NetworkModeState.shared.known == nil
            ? "VPStudio can’t read your privacy setting, so internet streaming stays off. Your downloaded titles still play from Downloads."
            : "Internet streaming is turned off in Offline mode. Your downloaded titles still play from Downloads."
    }

    /// What a refused connection says, shared by the gate and the player's
    /// own refusals (Translate, batch 53c). Nil: the mode can't be read.
    static func refusalMessage(for mode: NetworkMode?) -> String {
        guard let mode else {
            return "VPStudio can’t read your privacy setting, so this connection stays off. Choose a mode in Settings → Privacy & Data."
        }
        return mode == .offline
            ? "VPStudio is in Offline mode. Change it in Settings → Privacy & Data."
            : "VPStudio is in Full Local mode, which turns this connection off. Change it in Settings → Privacy & Data."
    }
}

/// Thrown where an online source was refused by Offline mode.
struct NetworkModeBlockedError: LocalizedError, Equatable {
    var errorDescription: String? { NetworkModePolicy.blockedMessage }
}

/// The mode in effect for this process, read by the URL protocol gate on
/// URLSession's own threads.
final class NetworkModeState: @unchecked Sendable {
    static let shared: NetworkModeState = {
        #if DEBUG
        // A test run has no viewer whose choice could be waiting to be read.
        if TestNetworkGuard.armedVia != nil { return NetworkModeState(known: .standard) }
        #endif
        return NetworkModeState()
    }()
    private let lock: OSAllocatedUnfairLock<NetworkMode?>

    init(known: NetworkMode? = nil) { lock = OSAllocatedUnfairLock(initialState: known) }

    /// The viewer's choice as last read or made; nil until then.
    var known: NetworkMode? {
        get { lock.withLock { $0 } }
        set { lock.withLock { $0 = newValue } }
    }

    /// The mode in force. Until the choice is read, Offline's rules hold: they are the strictest rules the app
    /// has, so nothing opens that the viewer may have closed. What Offline allows, a YAWF server and media on
    /// the local network, stays allowed then too.
    var mode: NetworkMode {
        get { known ?? .offline }
        set { known = newValue }
    }
}

/// Refuses a request that the current mode doesn't allow, before anything is
/// sent. Allowed requests are not intercepted at all.
class NetworkModeGate: URLProtocol {
    class var category: NetworkCategory { .metadata }

    override class func canInit(with request: URLRequest) -> Bool {
        guard let url = request.url, url.scheme == "http" || url.scheme == "https" else { return false }
        return refuses(category, mode: NetworkModeState.shared.mode, host: url.host(),
                       loopbackOnly: QALoopbackOnly.isOn, liveCatalog: QALoopbackOnly.admitsLiveCatalog)
    }

    /// The mode's refusal, plus (QA loopback-only launches) every non-local
    /// host. The QA rule can only add refusals. With `liveCatalog`, a
    /// loopback-only launch still reaches the catalogue (metadata and artwork)
    /// at its real hosts; every other kind of connection stays on this Mac.
    static func refuses(_ category: NetworkCategory, mode: NetworkMode, host: String?, loopbackOnly: Bool,
                        liveCatalog: Bool = false) -> Bool {
        if !NetworkModePolicy.allows(category, mode: mode, host: host) { return true }
        guard loopbackOnly, !NetworkModePolicy.isLocal(host) else { return false }
        return !(liveCatalog && (category == .metadata || category == .artwork))
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let known = NetworkModeState.shared.known
        if NetworkModePolicy.allows(Self.category, mode: known ?? .offline, host: request.url?.host()) {
            // Only the QA loopback-only rule refuses an allowed request.
            let host = request.url?.host() ?? "?"
            FileHandle.standardError.write(Data("VPSTUDIO_QA_LOOPBACK_REFUSED category=\(Self.category.rawValue) host=\(host)\n".utf8))
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet, userInfo: [
                NSLocalizedDescriptionKey: "This QA launch only reaches this Mac's own services."
            ]))
            return
        }
        let error = URLError(.notConnectedToInternet, userInfo: [
            NSLocalizedDescriptionKey: NetworkModePolicy.refusalMessage(for: known)
        ])
        client?.urlProtocol(self, didFailWithError: error)
    }

    override func stopLoading() {}
}

/// QA only: `VPSTUDIO_QA_LOOPBACK_ONLY=1` in a DEBUG QA launch keeps every
/// gated session on loopback and LAN hosts, so a flow can be pressed against
/// local mocks with nothing reaching the internet. Off in release builds.
enum QALoopbackOnly {
    #if DEBUG
    static let isOn = QARuntimeOptions.isEnabled
        && QARuntimeOptions.environment.value("VPSTUDIO_QA_LOOPBACK_ONLY") == "1"
    /// `VPSTUDIO_QA_LIVE_CATALOG=1` beside the loopback-only flag: the
    /// catalogue (metadata and artwork) keeps its real hosts, so a session can
    /// browse real titles while sources, debrid, subtitles, AI and sync stay on
    /// local stand-ins. It only narrows what the loopback-only rule refuses.
    static let admitsLiveCatalog = isOn && QARuntimeOptions.environment.bool("VPSTUDIO_QA_LIVE_CATALOG")
    #else
    static let isOn = false
    static let admitsLiveCatalog = false
    #endif
}

final class MetadataNetworkGate: NetworkModeGate { override class var category: NetworkCategory { .metadata } }
final class ArtworkNetworkGate: NetworkModeGate { override class var category: NetworkCategory { .artwork } }
final class DebridNetworkGate: NetworkModeGate { override class var category: NetworkCategory { .debrid } }
final class IndexerNetworkGate: NetworkModeGate { override class var category: NetworkCategory { .indexers } }
final class SubtitleNetworkGate: NetworkModeGate { override class var category: NetworkCategory { .subtitles } }
final class YAWFServerNetworkGate: NetworkModeGate { override class var category: NetworkCategory { .yawfServer } }
final class StreamingNetworkGate: NetworkModeGate { override class var category: NetworkCategory { .streaming } }
final class AINetworkGate: NetworkModeGate { override class var category: NetworkCategory { .ai } }
final class SyncNetworkGate: NetworkModeGate { override class var category: NetworkCategory { .sync } }
final class EnvironmentNetworkGate: NetworkModeGate { override class var category: NetworkCategory { .environments } }

extension NetworkCategory {
    var gate: NetworkModeGate.Type {
        switch self {
        case .metadata: MetadataNetworkGate.self
        case .artwork: ArtworkNetworkGate.self
        case .debrid: DebridNetworkGate.self
        case .indexers: IndexerNetworkGate.self
        case .subtitles: SubtitleNetworkGate.self
        case .yawfServer: YAWFServerNetworkGate.self
        case .streaming: StreamingNetworkGate.self
        case .ai: AINetworkGate.self
        case .sync: SyncNetworkGate.self
        case .environments: EnvironmentNetworkGate.self
        }
    }
}

extension URLSessionConfiguration {
    /// Puts this session behind the privacy mode gate for `category`.
    func gated(_ category: NetworkCategory) -> URLSessionConfiguration {
        var classes = protocolClasses ?? []
        #if DEBUG
        // After any injected transport (a test harness), before the system's own.
        let system = Set((URLSessionConfiguration.ephemeral.protocolClasses ?? []).map(ObjectIdentifier.init))
        let firstSystem = classes.firstIndex { system.contains(ObjectIdentifier($0)) } ?? classes.endIndex
        classes.insert(TestNetworkGuard.self, at: firstSystem)
        #endif
        protocolClasses = [category.gate] + classes
        return self
    }
}

#if DEBUG
/// The test process may not reach a provider. In a test run, a request on an
/// app-built gated session with no injected transport is refused before it is
/// sent, and its host is recorded so a test can assert that nothing went out.
/// Loopback and LAN hosts pass. Not Offline mode: no layout or setting changes,
/// and outside a test run nothing is intercepted.
final class TestNetworkGuard: URLProtocol {
    /// Which launch variable armed the guard, or nil (a normal or QA-flagged
    /// launch). Read from the launch environment only, so the answer is the
    /// same whenever it is first read. VP_BUNDLE is the shared run's bridge,
    /// which loads the test bundle into a normally launched app; the others
    /// are Xcode's test runner.
    static let armedVia: String? = {
        let environment = ProcessInfo.processInfo.environment
        return ["VP_BUNDLE", "XCTestConfigurationFilePath", "XCTestBundlePath", "XCTestSessionIdentifier"]
            .first { environment[$0] != nil }
    }()

    private static let state: OSAllocatedUnfairLock<(armed: Bool, refused: [String])> = {
        if let armedVia {
            FileHandle.standardError.write(Data("VPSTUDIO_TEST_NETWORK_GUARD armed via=\(armedVia)\n".utf8))
        }
        return OSAllocatedUnfairLock(initialState: (armed: armedVia != nil, refused: []))
    }()

    static var isArmed: Bool {
        get { state.withLock { $0.armed } }
        set { state.withLock { $0.armed = newValue } }
    }

    /// Hosts refused so far in this process, in order (host only, never a path or query).
    static var refusedHosts: [String] { state.withLock { $0.refused } }

    override class func canInit(with request: URLRequest) -> Bool {
        guard let url = request.url, url.scheme == "http" || url.scheme == "https", isArmed else { return false }
        return !NetworkModePolicy.isLocal(url.host())
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let host = request.url?.host() ?? "?"
        Self.state.withLock { $0.refused.append(host) }
        FileHandle.standardError.write(Data("VPSTUDIO_TEST_NETWORK_REFUSED host=\(host)\n".utf8))
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet, userInfo: [
            NSLocalizedDescriptionKey: "Tests may not reach the network; inject a URLProtocol session."
        ]))
    }

    override func stopLoading() {}
}
#endif
