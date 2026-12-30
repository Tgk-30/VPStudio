#if os(visionOS)
import AVFoundation
import Combine
import CryptoKit
import Foundation
import GroupActivities

/// The invitation is a description, not permission to play. A participant
/// must obtain their own source and prove its edition independently.
struct WatchTogetherTitle: Codable, Equatable, Sendable {
    let imdbID: String
    let type: MediaType
    let episode: EpisodePlaybackCoordinate?

    init?(imdbID: String, type: MediaType, episode: EpisodePlaybackCoordinate? = nil) {
        guard let id = IMDbIdentifierPolicy.appScopedID(in: imdbID),
              id.utf8.dropFirst(2).allSatisfy({ (48...57).contains($0) }),
              (type == .series) == (episode != nil) else { return nil }
        if let episode,
           EpisodePlaybackCoordinate(season: episode.season, episode: episode.episode) == nil { return nil }
        self.imdbID = id
        self.type = type
        self.episode = episode
    }

    private enum CodingKeys: String, CodingKey { case imdbID, type, episode }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let id = try fields.decode(String.self, forKey: .imdbID)
        let type = try fields.decode(MediaType.self, forKey: .type)
        let episode = try fields.decodeIfPresent(EpisodePlaybackCoordinate.self, forKey: .episode)
        guard let value = Self(imdbID: id, type: type, episode: episode), value.imdbID == id else {
            throw DecodingError.dataCorruptedError(forKey: .imdbID, in: fields, debugDescription: "Invalid viewing identity.")
        }
        self = value
    }
}

struct WatchTogetherEdition: Codable, Equatable, Sendable {
    let title: WatchTogetherTitle
    let digest: String
    let durationMilliseconds: Int64
    let protocolVersion: Int

    fileprivate init?(title: WatchTogetherTitle, digest: String, duration: TimeInterval) {
        guard Self.validDigest(digest), duration.isFinite, duration >= 1, duration <= 86_400 else { return nil }
        self.title = title
        self.digest = digest
        durationMilliseconds = Int64((duration * 1_000).rounded())
        protocolVersion = 1
    }

    private enum CodingKeys: String, CodingKey { case title, digest, durationMilliseconds, protocolVersion }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let version = try fields.decode(Int.self, forKey: .protocolVersion)
        let milliseconds = try fields.decode(Int64.self, forKey: .durationMilliseconds)
        let digest = try fields.decode(String.self, forKey: .digest)
        let title = try fields.decode(WatchTogetherTitle.self, forKey: .title)
        guard version == 1, (1_000...86_400_000).contains(milliseconds),
              let value = Self(title: title, digest: digest, duration: Double(milliseconds) / 1_000) else {
            throw DecodingError.dataCorruptedError(forKey: .digest, in: fields, debugDescription: "Invalid viewing edition.")
        }
        self = value
    }

    var coordinationIdentifier: String {
        let episode = title.episode.map { "s\($0.season)e\($0.episode)" } ?? "movie"
        return "vpstudio-watch-v1/\(title.type.rawValue)/\(title.imdbID)/\(episode)/\(digest)/\(durationMilliseconds)"
    }

    private static func validDigest(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

enum WatchTogetherLinkError: LocalizedError {
    case unavailableEdition
    case differentEdition
    case staleItem
    case alreadyCoordinated
    case sessionUnavailable

    var errorDescription: String? {
        switch self {
        case .unavailableEdition: "This copy can’t be verified for shared playback."
        case .differentEdition: "Open the same episode and edition before joining."
        case .staleItem: "Playback changed before shared viewing could start."
        case .alreadyCoordinated: "This player is already connected to another viewing session."
        case .sessionUnavailable: "This SharePlay session is no longer available."
        }
    }
}

/// Local proof deliberately has no Codable conformance. It binds the
/// advertisement to the asset URL that was independently resolved here.
struct WatchTogetherLocalProof: Sendable {
    let edition: WatchTogetherEdition
    fileprivate let assetURL: URL

    /// The caller supplies an admitted, resolved debrid stream, not an
    /// indexer result. Require exact file evidence from the resolved context.
    static func resolvedRelease(_ stream: StreamInfo, title: WatchTogetherTitle,
                                duration: TimeInterval) -> Self? {
        guard !stream.streamURL.isFileURL, PlayerStreamURLPolicy.isLaunchable(stream), let context = stream.recoveryContext,
              let hash = DebridHashValidator.normalizedInfoHash(context.infoHash),
              context.mediaType == title.type,
              IMDbIdentifierPolicy.appScopedID(in: context.mediaID) == title.imdbID,
              context.seasonNumber == title.episode?.season,
              context.episodeNumber == title.episode?.episode,
              let name = context.resolvedFileName, name == stream.fileName,
              !name.isEmpty, name.utf8.count <= 1_024,
              !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              let bytes = context.resolvedFileSizeBytes, bytes > 0, stream.sizeBytes == bytes else { return nil }
        // Length framing avoids concatenation ambiguity; neither the archive
        // hash, file name nor any of the transport is put into the activity.
        let fields = ["vpstudio-release-v1", hash, name, String(bytes)]
        let payload = Data(fields.flatMap { field in Array("\(field.utf8.count):\(field)".utf8) })
        let digest = hex(SHA256.hash(data: payload))
        guard let edition = WatchTogetherEdition(title: title, digest: digest, duration: duration) else { return nil }
        return Self(edition: edition, assetURL: stream.streamURL)
    }

    /// Call only with a file already admitted by the managed Downloads
    /// policy. Hash off the UI actor, in bounded chunks, and reject a changed
    /// file. A renamed byte-identical copy proves the same edition.
    static func verifiedDownload(_ url: URL, title: WatchTogetherTitle,
                                 duration: TimeInterval) async throws -> Self {
        guard url.isFileURL, duration.isFinite, (1...86_400).contains(duration) else {
            throw WatchTogetherLinkError.unavailableEdition
        }
        let worker = Task.detached(priority: .utility) {
            let keys: Set<URLResourceKey> = [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey,
                                             .contentModificationDateKey, .fileResourceIdentifierKey]
            let original = url.standardizedFileURL
            let before = try original.resourceValues(forKeys: keys)
            guard before.isRegularFile == true, before.isSymbolicLink != true,
                  let bytes = before.fileSize, bytes > 0 else { throw WatchTogetherLinkError.unavailableEdition }
            var sha = SHA256()
            sha.update(data: Data("vpstudio-download-v1:".utf8))
            let reader = try FileHandle(forReadingFrom: original)
            defer { try? reader.close() }
            var counted = 0
            while let chunk = try reader.read(upToCount: 1024 * 1024), !chunk.isEmpty {
                try Task.checkCancellation()
                guard chunk.count <= bytes - counted else { throw WatchTogetherLinkError.unavailableEdition }
                counted += chunk.count
                sha.update(data: chunk)
            }
            // A new URL value avoids consulting the first URL's resource cache.
            let after = try URL(fileURLWithPath: original.path).resourceValues(forKeys: keys)
            let beforeID = before.fileResourceIdentifier as? NSObject
            let afterID = after.fileResourceIdentifier as? NSObject
            guard counted == bytes, after.fileSize == bytes, after.isRegularFile == true,
                  after.isSymbolicLink != true, beforeID != nil, beforeID == afterID,
                  before.contentModificationDate == after.contentModificationDate,
                  let edition = WatchTogetherEdition(title: title, digest: hex(sha.finalize()), duration: duration)
            else { throw WatchTogetherLinkError.unavailableEdition }
            return Self(edition: edition, assetURL: original)
        }
        return try await withTaskCancellationHandler {
            let proof = try await worker.value
            try Task.checkCancellation()
            return proof
        } onCancel: {
            worker.cancel()
        }
    }

    private static func hex(_ digest: SHA256Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}

struct VPStudioWatchTogetherActivity: GroupActivity {
    static let activityIdentifier = "com.tgk30.VPStudio.watch-together.v1"
    let edition: WatchTogetherEdition

    var metadata: GroupActivityMetadata {
        var value = GroupActivityMetadata()
        value.title = "Watch Together in VPStudio"
        value.type = .watchTogether
        return value
    }
}

private final class WatchTogetherItemIdentity: NSObject, AVPlayerPlaybackCoordinatorDelegate, @unchecked Sendable {
    private let item: ObjectIdentifier
    private let identifier: String
    private let unrelatedItem = "vpstudio-unshared/\(UUID().uuidString)"

    init(item: AVPlayerItem, identifier: String) {
        self.item = ObjectIdentifier(item)
        self.identifier = identifier
    }

    func playbackCoordinator(_ coordinator: AVPlayerPlaybackCoordinator, identifierFor playerItem: AVPlayerItem) -> String {
        ObjectIdentifier(playerItem) == item ? identifier : unrelatedItem
    }
}

/// Owns the AVFoundation identity for one proved item, before it is
/// enqueued. Connecting players after enqueue can synchronize seek but
/// leave both players paused. Do not rebuild a playing item in place.
@MainActor
final class WatchTogetherPlaybackBinding {
    private let identity: WatchTogetherItemIdentity
    private weak var player: AVPlayer?
    private let item: AVPlayerItem
    private var medium: AVPlaybackCoordinationMedium?
    private var connected = false
    private var enqueued = false

    init(player: AVPlayer, item: AVPlayerItem, proof: WatchTogetherLocalProof,
         invitation: WatchTogetherEdition) async throws {
        guard proof.edition == invitation else { throw WatchTogetherLinkError.differentEdition }
        guard player.currentItem == nil, let asset = item.asset as? AVURLAsset,
              asset.url == proof.assetURL else { throw WatchTogetherLinkError.staleItem }
        let duration = try await asset.load(.duration).seconds
        try Task.checkCancellation()
        guard player.currentItem == nil, duration.isFinite,
              abs(duration * 1_000 - Double(invitation.durationMilliseconds)) <= 1 else {
            throw WatchTogetherLinkError.staleItem
        }
        let coordinator = player.playbackCoordinator
        guard coordinator.delegate == nil, coordinator.playbackCoordinationMedium == nil else {
            throw WatchTogetherLinkError.alreadyCoordinated
        }
        self.player = player
        self.item = item
        identity = WatchTogetherItemIdentity(item: item, identifier: invitation.coordinationIdentifier)
        coordinator.delegate = identity
    }

    var isCurrent: Bool {
        guard let player else { return false }
        return enqueued && player.currentItem === item && player.playbackCoordinator.delegate === identity
    }

    @MainActor deinit { detach() }

    private func claimEmptyPlayer() throws -> AVPlayer {
        guard let player, player.currentItem == nil, !enqueued,
              player.playbackCoordinator.delegate === identity else { throw WatchTogetherLinkError.staleItem }
        return player
    }

    /// Local multi-player verification uses the same item-identity and
    /// ownership rules without consuming a FaceTime or nearby session.
    func connect(to medium: AVPlaybackCoordinationMedium) throws {
        let player = try claimEmptyPlayer()
        guard !connected else { throw WatchTogetherLinkError.alreadyCoordinated }
        try player.playbackCoordinator.coordinate(using: medium)
        self.medium = medium
        connected = true
    }

    fileprivate func connect(to session: GroupSession<VPStudioWatchTogetherActivity>) throws {
        let player = try claimEmptyPlayer()
        guard !connected else { throw WatchTogetherLinkError.alreadyCoordinated }
        player.playbackCoordinator.coordinateWithSession(session)
        connected = true
    }

    func enqueueVerifiedItem() throws {
        let player = try claimEmptyPlayer()
        guard connected else { throw WatchTogetherLinkError.sessionUnavailable }
        enqueued = true
        player.replaceCurrentItem(with: item)
    }

    func detach() {
        guard let player else { return }
        let coordinator = player.playbackCoordinator
        if let medium, coordinator.playbackCoordinationMedium === medium {
            try? coordinator.coordinate(using: nil)
        }
        if coordinator.delegate === identity { coordinator.delegate = nil }
        self.player = nil
    }
}

/// The real GroupActivities connection, separate from the local test medium.
/// The player UI must own the returned object and leave before source changes.
@MainActor
final class NativeWatchTogetherLink {
    private let session: GroupSession<VPStudioWatchTogetherActivity>
    private let playback: WatchTogetherPlaybackBinding
    private var stateTask: Task<Void, Never>?
    private var activityTask: Task<Void, Never>?
    private var itemObservation: NSKeyValueObservation?
    private var hasLeft = false

    init(joining session: GroupSession<VPStudioWatchTogetherActivity>, player: AVPlayer,
         item: AVPlayerItem, proof: WatchTogetherLocalProof) async throws {
        guard case .waiting = session.state else { throw WatchTogetherLinkError.sessionUnavailable }
        let playback = try await WatchTogetherPlaybackBinding(player: player, item: item, proof: proof,
            invitation: session.activity.edition)
        guard case .waiting = session.state, session.activity.edition == proof.edition else {
            playback.detach()
            throw WatchTogetherLinkError.sessionUnavailable
        }
        do {
            try playback.connect(to: session)
            try playback.enqueueVerifiedItem()
        }
        catch { playback.detach(); throw error }
        self.session = session
        self.playback = playback
        itemObservation = player.observe(\.currentItem, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, !self.playback.isCurrent else { return }
                self.leave()
            }
        }
        session.join()
        stateTask = Task { [weak self, weak session] in
            guard let session else { return }
            for await state in session.$state.values {
                guard !Task.isCancelled else { return }
                if case .invalidated = state {
                    self?.leave()
                    return
                }
            }
        }
        activityTask = Task { [weak self, weak session] in
            guard let session else { return }
            for await activity in session.$activity.values {
                guard !Task.isCancelled else { return }
                if activity.edition != proof.edition {
                    self?.leave()
                    return
                }
            }
        }
    }

    @MainActor deinit { leave() }

    func leave() {
        guard !hasLeft else { return }
        hasLeft = true
        stateTask?.cancel()
        activityTask?.cancel()
        stateTask = nil
        activityTask = nil
        itemObservation?.invalidate()
        itemObservation = nil
        if case .invalidated = session.state {} else { session.leave() }
        playback.detach()
    }
}
#endif
