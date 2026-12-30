import AVFoundation
import ImageIO
import UniformTypeIdentifiers
#if os(visionOS)
import AVKit
#endif

struct NativePlayerInformation: Equatable, Sendable {
    let title: String
    let subtitle: String?
    let overview: String?
    let genre: String?
    let episodeStillURL: URL?
    let artwork: [URL]

    init(title: String, episodeID: String? = nil, episodeTitle: String? = nil, details: PlayerMediaDetails? = nil,
         episode: PlayerEpisodeDetails? = nil, posterPath: String? = nil, backdropPath: String? = nil,
         scope: PlaybackSessionScope = .standard, runtimeMinutes: Int? = nil) {
        self.title = PlayerMetadataTextPolicy.text(title, limit: 240) ?? ""
        let exactEpisode = episode?.matching(episodeID)
        subtitle = if episodeID == nil {
            PlayerMetadataTextPolicy.text(PlayerWindowRuntime.facts(details: details, episode: nil,
                minutes: runtimeMinutes, dock: false).joined(separator: " · "), limit: 240)
        } else {
            PlayerMetadataTextPolicy.episodeHeading(id: episodeID, title: episodeTitle, details: exactEpisode)
        }
        let synopsis = episodeID == nil ? details?.overview : exactEpisode?.overview
        overview = synopsis.map { String($0.prefix(3_000)) }
        genre = PlayerMetadataTextPolicy.text(details?.genres.joined(separator: " · "), limit: 240)
        // The AVKit publisher performs an online read, unlike the shared
        // About panel's saved-only path for Downloads.
        let poster = MediaArtworkURLPolicy.url(for: scope.artworkPath(posterPath), legacyTMDBSizePath: "w342")
        let backdrop = MediaArtworkURLPolicy.url(for: scope.artworkPath(backdropPath), legacyTMDBSizePath: "w780")
        let still = scope.allowsOnlineFeatures ? exactEpisode?.stillURL : nil
        episodeStillURL = still == poster || still == backdrop ? nil : still
        artwork = [episodeStillURL, poster, backdrop == poster ? nil : backdrop].compactMap { $0 }
    }
}

/// The system Info page reads external metadata from the exact playing item.
/// Text is immediate; no artwork operation gates native expansion or playback.
@MainActor
final class NativePlayerItemInformation {
    typealias ArtworkLoader = @Sendable (URL) async throws -> Data

    struct MetadataAccess {
        let read: (AVPlayerItem) -> [AVMetadataItem]
        let write: (AVPlayerItem, [AVMetadataItem]) -> Void
    }

    private static let managedIDs: Set<AVMetadataIdentifier> = [
        .commonIdentifierTitle, .iTunesMetadataTrackSubTitle,
        .commonIdentifierDescription, .quickTimeMetadataGenre, .commonIdentifierArtwork
    ]
    private let loadArtwork: ArtworkLoader
    private let metadata: MetadataAccess
    private weak var item: AVPlayerItem?
    private weak var ownerPlayer: AVPlayer?
    private var snapshot: NativePlayerInformation?
    private var originalFields: [AVMetadataItem] = []
    private var artworkData: Data?
    private var artworkTask: Task<Void, Never>?
    private var artworkRequestID: UUID?

    init(metadata: MetadataAccess, loadArtwork: @escaping ArtworkLoader) {
        self.metadata = metadata
        self.loadArtwork = loadArtwork
    }

    #if os(visionOS)
    convenience init(loadArtwork: @escaping ArtworkLoader) {
        self.init(metadata: .init(read: { $0.externalMetadata }, write: { $0.externalMetadata = $1 }),
                  loadArtwork: loadArtwork)
    }
    #endif

    @discardableResult
    func update(_ details: NativePlayerInformation, player: AVPlayer) -> Task<Void, Never>? {
        guard let currentItem = player.currentItem else { reset(); return nil }
        if item !== currentItem || ownerPlayer !== player {
            reset()
            item = currentItem
            ownerPlayer = player
            originalFields = metadata.read(currentItem).filter { identifierIsManaged($0) }
        } else if snapshot == details {
            return artworkTask
        }

        let artworkChanged = snapshot?.artwork != details.artwork || snapshot?.episodeStillURL != details.episodeStillURL
        snapshot = details
        if artworkChanged {
            artworkTask?.cancel()
            artworkTask = nil
            artworkRequestID = nil
            artworkData = nil
        }
        publish(details, to: currentItem)
        guard artworkChanged, !details.artwork.isEmpty else { return artworkTask }

        let requestID = UUID()
        artworkRequestID = requestID
        artworkTask = Task { [weak self, weak player, weak currentItem, loadArtwork] in
            for url in details.artwork {
                guard !Task.isCancelled else { return }
                guard let data = try? await loadArtwork(url),
                      !data.isEmpty, data.count <= NativePlayerArtworkPolicy.maximumBytes else { continue }
                if url == details.episodeStillURL, !NativePlayerArtworkPolicy.isLandscape(data) { continue }
                guard !Task.isCancelled, let self, let currentItem, let snapshot = self.snapshot,
                      self.artworkRequestID == requestID, self.item === currentItem,
                      player?.currentItem === currentItem else { return }
                self.artworkData = data
                self.publish(snapshot, to: currentItem)
                return
            }
        }
        return artworkTask
    }

    func reset() {
        artworkTask?.cancel()
        artworkTask = nil
        artworkRequestID = nil
        artworkData = nil
        if let item {
            metadata.write(item, metadata.read(item).filter { !identifierIsManaged($0) } + originalFields)
        }
        item = nil
        ownerPlayer = nil
        snapshot = nil
        originalFields = []
    }

    private func publish(_ details: NativePlayerInformation, to item: AVPlayerItem) {
        let text: [(AVMetadataIdentifier, String?)] = [
            (.commonIdentifierTitle, details.title.isEmpty ? nil : details.title),
            (.iTunesMetadataTrackSubTitle, details.subtitle),
            (.commonIdentifierDescription, details.overview),
            (.quickTimeMetadataGenre, details.genre)
        ]
        var overrides: [AVMetadataItem] = text.compactMap { identifier, value in
            guard let value else { return nil }
            return Self.field(identifier, value: value as NSString)
        }
        if let artworkData {
            overrides.append(Self.field(.commonIdentifierArtwork, value: artworkData as NSData))
        }
        let replaced = Set(overrides.compactMap(\.identifier))
        let fallback = originalFields.filter { entry in
            entry.identifier.map { !replaced.contains($0) } ?? true
        }
        metadata.write(item, metadata.read(item).filter { !identifierIsManaged($0) } + fallback + overrides)
    }

    private func identifierIsManaged(_ entry: AVMetadataItem) -> Bool {
        entry.identifier.map { Self.managedIDs.contains($0) } ?? false
    }

    private static func field(_ identifier: AVMetadataIdentifier, value: any NSCopying & NSObjectProtocol) -> AVMetadataItem {
        let metadata = AVMutableMetadataItem()
        metadata.identifier = identifier
        metadata.value = value
        metadata.extendedLanguageTag = "und"
        return metadata
    }
}

enum NativePlayerArtworkPolicy {
    static let maximumPixelSize = 512
    static let maximumBytes = 512 * 1_024

    nonisolated static func isLandscape(_ jpeg: Data) -> Bool {
        guard !jpeg.isEmpty, jpeg.count <= maximumBytes,
              let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return false }
        return height > 0 && width > height && width <= maximumPixelSize
    }

    nonisolated static func jpeg(from image: CGImage) -> Data? {
        guard image.width <= maximumPixelSize, image.height <= maximumPixelSize,
              let data = CFDataCreateMutable(nil, 0),
              let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        guard CGImageDestinationFinalize(destination), CFDataGetLength(data) <= maximumBytes else { return nil }
        return data as Data
    }
}
