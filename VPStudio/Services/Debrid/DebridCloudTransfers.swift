import CryptoKit
import Foundation

/// Browsing the provider's transfer list is separate from unlocking or
/// downloading its files. This interface never exposes provider links.
protocol DebridCloudTransferProviding: DebridReadyTransferProviding {
    func cloudTransfers(offset: Int) async throws -> DebridCloudTransferPage
    func cloudVideoFiles(in transfer: DebridCloudTransfer) async throws -> [DebridCloudVideoFile]
}

protocol DebridCloudTransferRemoving: DebridCloudTransferProviding {
    /// Re-read the provider's exact item before the separate account ownership
    /// check authorizes one destructive request.
    func removeCloudTransfer(_ transfer: DebridCloudTransfer,
                             beforeRemoval: @Sendable () async throws -> Void) async throws
}

struct DebridCloudTransferAccount: Identifiable, Equatable, Sendable {
    let id: String
    let service: DebridServiceType

    init?(config: DebridConfig) {
        guard config.isActive, config.serviceType == .torBox || config.serviceType == .realDebrid else { return nil }
        id = config.id
        service = config.serviceType
    }
}

struct DebridCloudTransferConnection: Sendable {
    struct Identity: Equatable, Sendable {
        let account: DebridCloudTransferAccount
        let credentialDigest: SHA256.Digest
    }

    let identity: Identity
    let provider: any DebridCloudTransferProviding

    init(account: DebridCloudTransferAccount, token: String, provider: any DebridCloudTransferProviding) {
        identity = Identity(account: account, credentialDigest: SHA256.hash(data: Data(token.utf8)))
        self.provider = provider
    }
}

struct DebridCloudTransfer: Identifiable, Equatable, Sendable {
    enum Status: Equatable, Sendable {
        case finished, downloading, preparing, queued, paused, needsAttention, unknown
    }

    let id: String
    let title: String
    let sizeBytes: Int64?
    let status: Status
    let progress: Double?
    let hash: String?

    init(id: String, title: String?, sizeBytes: Int64?, status: Status, fraction: Double?, hash: String? = nil) throws {
        guard Self.isValidID(id) else {
            throw DebridCloudTransferError.invalidPage
        }
        self.id = id
        self.title = Self.displayText(title) ?? "Untitled transfer"
        self.sizeBytes = sizeBytes.flatMap { $0 > 0 ? $0 : nil }
        self.status = status
        self.progress = fraction.flatMap { $0.isFinite && (0...1).contains($0) ? $0 : nil }
        self.hash = hash.flatMap(DebridHashValidator.normalizedInfoHash)
    }

    var canBrowseVideoFiles: Bool { status == .finished && hash != nil }

    static func isValidID(_ id: String) -> Bool {
        (1...128).contains(id.utf8.count) && id.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    static func displayText(_ value: String?) -> String? {
        guard let value else { return nil }
        let scalars = value.unicodeScalars.prefix(240).filter {
            !CharacterSet.controlCharacters.contains($0) && $0.properties.generalCategory != .format
        }
        let text = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}

struct DebridCloudVideoFile: Identifiable, Equatable, Sendable {
    struct Candidate {
        let id: Int?
        let path: String?
        let matchName: String?
        let size: Int64?
        var hasIndividualLink = true
    }

    private struct SizedName: Hashable {
        let name: String
        let size: Int64
    }

    private static let videoExtensions: Set<String> = [
        "mp4", "m4v", "mov", "mkv", "webm", "avi", "divx", "ts", "mts", "m2ts", "mpg", "mpeg", "wmv", "flv", "ogv", "vob", "3gp"
    ]

    let id: Int
    let name: String
    let folder: String?
    let reference: DebridReadyTransferReference

    private init?(id: Int, path: String, reference: DebridReadyTransferReference) {
        guard id >= 0, (1...1024).contains(path.utf8.count),
              path.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        let components = path.split(separator: "/")
        guard let leaf = components.last.map(String.init),
              Self.videoExtensions.contains((leaf as NSString).pathExtension.lowercased()),
              let name = DebridCloudTransfer.displayText(leaf) else { return nil }
        self.id = id
        self.name = name
        self.folder = DebridCloudTransfer.displayText(components.dropLast().joined(separator: "/"))
        self.reference = reference
    }

    /// Count across the whole selected file set, including unplayable entries.
    /// This keeps large packs linear and rejects any file the ready lookup
    /// could not distinguish unambiguously.
    static func choices(in candidates: [Candidate], service: DebridServiceType,
                        torrentID: String, hash: String) -> [Self] {
        var ids: [Int: Int] = [:]
        var names: [String: Int] = [:]
        var sizedNames: [SizedName: Int] = [:]
        for file in candidates {
            if let id = file.id { ids[id, default: 0] += 1 }
            guard let name = file.matchName else { continue }
            names[name, default: 0] += 1
            if let size = file.size { sizedNames[SizedName(name: name, size: size), default: 0] += 1 }
        }
        return candidates.compactMap { file in
            guard file.hasIndividualLink, let id = file.id, ids[id] == 1,
                  let path = file.path, let name = file.matchName else { return nil }
            let matches = file.size.flatMap { sizedNames[SizedName(name: name, size: $0)] } ?? names[name]
            guard matches == 1,
                  let reference = DebridReadyTransferReference(service: service, torrentID: torrentID, hash: hash,
                      fileName: name, sizeBytes: file.size, fileID: id) else { return nil }
            return Self(id: id, path: path, reference: reference)
        }
    }
}

struct DebridCloudFileBrowser: Identifiable, Hashable, Sendable {
    let id = UUID()
    let transfer: DebridCloudTransfer
    let identity: DebridCloudTransferConnection.Identity

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

struct DebridCloudRemovalRequest: Identifiable, Sendable {
    let id = UUID()
    let transfer: DebridCloudTransfer
    let identity: DebridCloudTransferConnection.Identity
}

struct DebridCloudTransferPage: Equatable, Sendable {
    static let pageSize = 24
    let transfers: [DebridCloudTransfer]
    let nextOffset: Int?

    static func validateOffset(_ offset: Int) throws {
        guard offset >= 0, offset <= Int.max - pageSize else { throw DebridCloudTransferError.invalidPage }
    }

    init(transfers: [DebridCloudTransfer], offset: Int) throws {
        try Self.validateOffset(offset)
        guard transfers.count <= Self.pageSize, Set(transfers.map(\.id)).count == transfers.count else {
            throw DebridCloudTransferError.invalidPage
        }
        self.transfers = transfers
        nextOffset = transfers.count == Self.pageSize ? offset + transfers.count : nil
    }
}

enum DebridCloudTransferError: Error, Equatable {
    case disconnected, changedAccount, invalidPage, repeatedPage, fileUnavailable
    case transferChanged, removalUnavailable, removalUnconfirmed
}
