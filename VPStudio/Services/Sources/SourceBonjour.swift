import Darwin
import Foundation
import Network
import Synchronization
import dnssd

/// Discovery is opt-in. A result is only a suggestion; resolving a chosen
/// service reads its SRV record without opening a connection to the server.
struct SourceBonjour: Sendable {
    enum Service: String, CaseIterable, Sendable {
        case webDAV = "_webdav._tcp"
        case secureWebDAV = "_webdavs._tcp"
        case ftp = "_ftp._tcp"
        case nfs = "_nfs._tcp"

        var title: String {
            switch self {
            case .webDAV: "WebDAV"
            case .secureWebDAV: "WebDAV (HTTPS)"
            case .ftp: "FTP"
            case .nfs: "NFS"
            }
        }
    }

    struct Announcement: Hashable, Identifiable, Sendable {
        let name: String
        let service: Service
        let interface: UInt32
        var id: Self { self }
    }

    struct Target: Sendable {
        let host: String
        let port: UInt16
    }

    struct Choice: Sendable {
        let kind: MediaSource.Kind
        let address: String
    }

    var browse: @Sendable ([Service]) async throws -> [Announcement] = Self.systemBrowse
    var resolve: @Sendable (Announcement) async throws -> Target = Self.systemResolve

    func suggestions() async throws -> [Announcement] {
        try Task.checkCancellation()
        let results = try await browse(Service.allCases)
        try Task.checkCancellation()
        var unique = Set<Announcement>()
        for result in results where Self.valid(result) {
            unique.insert(result)
            if unique.count == 64 { break }
        }
        return unique.sorted { first, second in
            if first.name != second.name { return first.name.localizedStandardCompare(second.name) == .orderedAscending }
            if first.service != second.service { return first.service.rawValue < second.service.rawValue }
            return first.interface < second.interface
        }
    }

    private static func valid(_ entry: Announcement) -> Bool {
        !entry.name.isEmpty && entry.name.utf8.count <= 63 &&
            entry.name.rangeOfCharacter(from: .controlCharacters) == nil
    }

    func choose(_ entry: Announcement) async throws -> Choice {
        try Task.checkCancellation()
        guard Self.valid(entry) else { throw SourceIssue.address }
        let target = try await resolve(entry)
        try Task.checkCancellation()
        var host = target.host.lowercased()
        if host.hasSuffix(".") { host.removeLast() }
        guard target.port > 0, host.hasSuffix(".local"), host.utf8.count <= 253,
              host.components(separatedBy: ".").allSatisfy({ label in
                  (1...63).contains(label.utf8.count) && !label.hasPrefix("-") && !label.hasSuffix("-")
                      && label.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
              }), NetworkModePolicy.allows(.streaming, mode: NetworkModeState.shared.mode, host: host) else {
            throw SourceIssue.address
        }
        let authority = "\(host):\(target.port)"
        switch entry.service {
        case .webDAV: return Choice(kind: .webDAV, address: "http://\(authority)/")
        case .secureWebDAV: return Choice(kind: .webDAV, address: "https://\(authority)/")
        case .ftp: return Choice(kind: .ftp, address: "ftp://\(authority)/")
        case .nfs:
            // The advertised port is nfsd, not mountd. The viewer supplies the export.
            guard target.port == 2049 else { throw SourceIssue.address }
            return Choice(kind: .nfs, address: "nfs://\(host)/")
        }
    }

    private static func systemBrowse(_ types: [Service]) async throws -> [Announcement] {
        let queue = DispatchQueue(label: "VPStudio.Bonjour")
        let browsers = types.map { NWBrowser(for: .bonjour(type: $0.rawValue, domain: "local."), using: .tcp) }
        defer { browsers.forEach { $0.cancel() } }
        for browser in browsers {
            try Task.checkCancellation()
            browser.start(queue: queue)
        }
        try await Task.sleep(for: .seconds(3))
        var ready = false
        var results = [Announcement]()
        for (browser, service) in zip(browsers, types) {
            guard case .ready = browser.state else { continue }
            ready = true
            for result in browser.browseResults.prefix(64) {
                guard case let .service(name, type, domain, interface) = result.endpoint,
                      ["local.", "local"].contains(domain.lowercased()),
                      [service.rawValue, service.rawValue + "."].contains(type.lowercased()),
                      let index = UInt32(exactly: interface?.index ?? 0) else { continue }
                results.append(Announcement(name: name, service: service, interface: index))
            }
        }
        guard ready else { throw SourceIssue.unavailable }
        return results
    }

    private final class Answer {
        var target: Target?
    }

    private static func systemResolve(_ entry: Announcement) async throws -> Target {
        let cancelled = Mutex(false)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result {
                        try resolveSRV(entry) { cancelled.withLock { $0 } }
                    })
                }
            }
        } onCancel: { cancelled.withLock { $0 = true } }
    }

    /// Process only the selected service's reply. Keep DNS-SD creation, polling,
    /// callback and teardown on one worker; ignore TXT paths and user data.
    private static func resolveSRV(_ entry: Announcement, cancelled: () -> Bool) throws -> Target {
        guard !cancelled() else { throw CancellationError() }
        var ref: DNSServiceRef?
        let answer = Answer()
        let callback: DNSServiceResolveReply = { _, _, _, error, _, host, port, _, _, data in
            guard error == 0, let data, let host, let name = String(validatingCString: host) else { return }
            Unmanaged<Answer>.fromOpaque(data).takeUnretainedValue().target = Target(host: name, port: UInt16(bigEndian: port))
        }
        let result = DNSServiceResolve(&ref, 0, entry.interface, entry.name, entry.service.rawValue, "local.",
                                       callback, Unmanaged.passUnretained(answer).toOpaque())
        guard result == 0, let ref else { throw SourceIssue.unavailable }
        defer {
            DNSServiceRefDeallocate(ref)
            withExtendedLifetime(answer) {}
        }
        var fd = pollfd(fd: DNSServiceRefSockFD(ref), events: Int16(POLLIN), revents: 0)
        let deadline = ContinuousClock.now + .seconds(4)
        while ContinuousClock.now < deadline {
            if cancelled() { throw CancellationError() }
            let count = poll(&fd, 1, 50)
            if count == 0 || (count < 0 && errno == EINTR) { continue }
            guard count > 0, fd.revents & Int16(POLLIN) != 0, DNSServiceProcessResult(ref) == 0,
                  let target = answer.target else { throw SourceIssue.unavailable }
            return target
        }
        throw SourceIssue.slow
    }
}
