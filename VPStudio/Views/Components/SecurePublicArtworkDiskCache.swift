import CryptoKit
import Foundation

/// Only these public, unsigned image paths can share pixels across TMDB sizes.
enum PublicTMDBArtwork {
    static func asset(for url: URL) -> (size: Substring, name: Substring)? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme == "https", components.host?.lowercased() == "image.tmdb.org",
              components.port == nil || components.port == 443, components.user == nil,
              components.password == nil, components.percentEncodedQuery == nil,
              components.percentEncodedFragment == nil else { return nil }
        let path = components.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false)
        guard path.count == 5, path[0].isEmpty, path[1] == "t", path[2] == "p",
              ["w185", "w300", "w342", "w500", "w780", "w1280", "original"].contains(path[3]),
              let image = path.last, (5...96).contains(image.utf8.count),
              image.utf8.allSatisfy({
                  (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
                      || $0 == 45 || $0 == 46 || $0 == 95
              }),
              image.first != ".", ["jpeg", "jpg", "png", "webp"].contains(image.split(separator: ".").last?.lowercased() ?? "")
        else { return nil }
        return (path[3], image)
    }
}

/// Best-effort offline cover art, not a credential or network-response cache.
/// Each fixed slot stores its complete identity before the bounded image body.
actor SecurePublicArtworkDiskCache {
    static let maximumImageBytes = 128 * 1024
    static let shared = SecurePublicArtworkDiskCache(
        directory: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("VPStudio", isDirectory: true)
            .appendingPathComponent("PublicArtwork-v1", isDirectory: true),
        memory: .shared)

    private struct Key {
        let digest: Data
        var slot: String { String(format: "%02x.art", Int(digest[0])) }

        init?(_ url: URL) {
            guard let image = PublicTMDBArtwork.asset(for: url)?.name else { return nil }
            // TMDB identifies a picture by its asset name, not the size
            // variant. Reuse it only for the small offline presentation.
            digest = Data(SHA256.hash(data: Data(image.utf8)))
        }
    }

    private let directory: URL?
    private let memory: SecureArtworkMemoryCache
    private var resetLeases = Set<UUID>()

    init(directory: URL?, memory: SecureArtworkMemoryCache) {
        self.directory = directory
        self.memory = memory
    }

    nonisolated static func permitsRetention(of url: URL, response: URLResponse) -> Bool {
        guard Key(url) != nil, let response = response as? HTTPURLResponse,
              response.statusCode == 200, response.url == url,
              response.value(forHTTPHeaderField: "Set-Cookie") == nil else { return false }
        let rejectedDirectives: Set<Substring> = ["private", "no-store", "no-cache"]
        let directives = (response.value(forHTTPHeaderField: "Cache-Control") ?? "").lowercased()
            .split { $0 == "," || $0 == "=" || $0.isWhitespace }
        let vary = (response.value(forHTTPHeaderField: "Vary") ?? "").lowercased()
            .split { $0 == "," || $0.isWhitespace }
        return !directives.contains(where: rejectedDirectives.contains)
            && !vary.contains(where: { ["*", "authorization", "cookie"].contains($0) })
    }

    func beginDataReset() -> UUID {
        let lease = UUID()
        resetLeases.insert(lease)
        return lease
    }

    func finishDataReset(_ lease: UUID) {
        resetLeases.remove(lease)
    }

    func data(for url: URL, generation: Int) -> Data? {
        guard !Task.isCancelled, resetLeases.isEmpty, memory.generation == generation,
              let key = Key(url), let directory, Self.isDirectory(directory),
              Self.isDirectory(directory.deletingLastPathComponent()) else { return nil }
        let slot = directory.appendingPathComponent(key.slot)
        guard let bytes = Self.readSlot(slot), bytes.starts(with: key.digest) else { return nil }
        return Data(bytes.dropFirst(key.digest.count))
    }

    /// Called only after the bounded image decoder accepts the response.
    func rememberDecodedBody(_ data: Data, for url: URL, generation: Int) {
        guard !Task.isCancelled, resetLeases.isEmpty, memory.generation == generation,
              !data.isEmpty, data.count <= Self.maximumImageBytes,
              let key = Key(url), let directory else { return }
        let parent = directory.deletingLastPathComponent()
        do {
            guard (try? parent.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { return }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            guard Self.isDirectory(directory), Self.isDirectory(parent) else { return }
            let slot = directory.appendingPathComponent(key.slot)
            let bytes = key.digest + data
            guard (try? slot.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { return }
            guard Self.readSlot(slot) != bytes else { return }
            // 256 possible filenames; collisions replace the old slot, never
            // return an unrelated image. An atomic write can't expose a torn record.
            try bytes.write(to: slot, options: .atomic)
        } catch { /* A read-only or full cache never prevents artwork from showing. */ }
    }

    private static func isDirectory(_ url: URL) -> Bool {
        guard let properties = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return false }
        return properties.isDirectory == true && properties.isSymbolicLink != true
    }

    private static func readSlot(_ url: URL) -> Data? {
        let budget = 32 + maximumImageBytes
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, (33...budget).contains(size),
              let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: budget + 1), data.count == size else { return nil }
        return data
    }
}
