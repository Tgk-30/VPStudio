import AVFoundation
import ImageIO
import Testing
@testable import VPStudio
#if os(visionOS)
import AVKit
#endif

@Suite("Native player Info metadata")
@MainActor
struct NativePlayerItemInformationTests {
    private let metadata = TestMetadata()

    @Test func episodeSynopsisRequiresExactIdentityAndUsesTheCatalogPoster() throws {
        let series = MediaItem(id: "series-omdb-tt1234567", type: .series, title: "Signals", year: 2024,
                               overview: "Overview of the series.", genres: ["Drama", "Mystery"])
        let details = PlayerMediaDetails(media: series, preview: .init(id: series.id, type: .series,
            title: series.title, year: series.year, posterPath: nil, backdropPath: nil, imdbRating: nil, tmdbId: nil))
        let episode = PlayerEpisodeDetails(Episode(id: "s2e3", mediaId: series.id, seasonNumber: 2,
            episodeNumber: 3, title: "Departure", overview: "The third train leaves at dawn."))
        let info = NativePlayerInformation(title: "Signals", episodeID: "s2e3", episodeTitle: "S02E03 - Departure",
            details: details, episode: episode, posterPath: "/fixture-poster.jpg", backdropPath: "/backdrop.jpg")
        #expect(info.title == "Signals" && info.subtitle == "S02E03 - Departure")
        #expect(info.overview == "The third train leaves at dawn.")
        #expect(info.genre == "Drama · Mystery")
        #expect(info.artwork.map(\.path) == ["/t/p/w342/fixture-poster.jpg", "/t/p/w780/backdrop.jpg"])
        let different = NativePlayerInformation(title: series.title, episodeID: "s2e4", episodeTitle: "S02E04",
            details: details, episode: episode, posterPath: "http://image.tmdb.org/wrong.jpg",
            backdropPath: "https://unknown.example/backdrop.jpg")
        #expect(different.overview == nil)
        #expect(different.artwork.isEmpty)
        let show = NativePlayerInformation(title: "Signals", details: details)
        #expect(show.overview == series.overview && show.subtitle == "2024")
    }

    @Test func nativeItemPublishesFieldsWithoutPlayingOrReplacingItAndRestoresUnrelatedMetadata() throws {
        let item = AVPlayerItem(asset: AVMutableComposition())
        let player = AVPlayer(playerItem: item)
        let original = AVMutableMetadataItem()
        original.identifier = .commonIdentifierTitle
        original.value = "Asset title" as NSString
        let author = AVMutableMetadataItem()
        author.identifier = .commonIdentifierCreator
        author.value = "Original artist" as NSString
        metadata.write(item, [original, author])
        let publisher = metadata.makePublisher { _ in throw TestFailure.unavailable }
        let first = NativePlayerInformation(title: "Signals", episodeID: "s1e1", episodeTitle: "Pilot")
        publisher.update(first, player: player)
        #expect(text(.commonIdentifierTitle, item) == "Signals")
        #expect(text(.iTunesMetadataTrackSubTitle, item) == "Pilot")
        #expect(text(.commonIdentifierCreator, item) == "Original artist")
        publisher.update(.init(title: "Another movie"), player: player)
        #expect(text(.iTunesMetadataTrackSubTitle, item) == nil)
        #expect(player.currentItem === item && player.rate == 0)
        publisher.reset()
        #expect(text(.commonIdentifierTitle, item) == "Asset title")
        #expect(text(.commonIdentifierCreator, item) == "Original artist")
    }

    @Test func failedPosterFallsBackToArtworkBytesWithoutHoldingTitle() async throws {
        let image = try #require(jpeg(red: 0.6))
        let ledger = ArtworkLedger()
        let publisher = metadata.makePublisher { url in
            await ledger.append(url)
            guard url.lastPathComponent == "wide.jpg" else { throw TestFailure.unavailable }
            return image
        }
        let item = AVPlayerItem(asset: AVMutableComposition())
        let player = AVPlayer(playerItem: item)
        let info = NativePlayerInformation(title: "Signals", posterPath: "/unavailable.jpg", backdropPath: "/wide.jpg")
        publisher.update(info, player: player)
        #expect(text(.commonIdentifierTitle, item) == "Signals")
        #expect(artwork(in: item) == nil)
        publisher.update(info, player: player)
        try await waitUntil { artwork(in: item) == image }
        #expect(await ledger.requests() == ["unavailable.jpg", "wide.jpg"])
        publisher.reset()
        #expect(artwork(in: item) == nil)
        #expect(player.rate == 0)
    }

    @Test func unnamedEpisodeUsesTheMatchingStillAndCoordinateInsteadOfTheShowYear() throws {
        let series = MediaItem(id: "series-omdb-tt1234567", type: .series, title: "Signals", year: 2024)
        let details = PlayerMediaDetails(media: series, preview: .init(id: series.id, type: .series, title: series.title))
        let episode = PlayerEpisodeDetails(Episode(id: "opaque-catalog-id", mediaId: series.id, seasonNumber: 2,
            episodeNumber: 4, overview: "Last train.", stillPath: "/train.jpg"))
        let info = NativePlayerInformation(title: series.title, episodeID: episode.episodeID, details: details,
            episode: episode, posterPath: "/poster.jpg", backdropPath: "/wide.jpg")
        #expect(info.subtitle == "S02E04")
        #expect(info.artwork.map(\.lastPathComponent) == ["train.jpg", "poster.jpg", "wide.jpg"])
        let next = NativePlayerInformation(title: series.title, episodeID: "s2e5", details: details,
            episode: episode, posterPath: "/poster.jpg", backdropPath: "/wide.jpg")
        #expect(next.subtitle == "S02E05")
        #expect(next.overview == nil && !next.artwork.contains { $0.lastPathComponent == "train.jpg" })
        let unknown = NativePlayerInformation(title: series.title, episodeID: "opaque-new", details: details, episode: episode)
        #expect(unknown.subtitle == nil)
    }

    @Test(arguments: [false, true])
    func episodeInfoPublishesLandscapeStillOrFallsBackToPoster(portraitInStillSlot: Bool) async throws {
        let still = try #require(jpeg(red: 1, width: portraitInStillSlot ? 48 : 128))
        let poster = try #require(jpeg(red: 0))
        let ledger = ArtworkLedger()
        let publisher = metadata.makePublisher { url in
            await ledger.append(url)
            return url.lastPathComponent == "train.jpg" ? still : poster
        }
        let episode = PlayerEpisodeDetails(Episode(id: "s3e4", mediaId: "signals", seasonNumber: 3,
            episodeNumber: 4, stillPath: "/train.jpg"))
        let item = AVPlayerItem(asset: AVMutableComposition())
        let player = AVPlayer(playerItem: item)
        let info = NativePlayerInformation(title: "Signals", episodeID: episode.episodeID,
            episode: episode, posterPath: "/poster.jpg")
        let task = try #require(publisher.update(info, player: player))
        #expect(text(.iTunesMetadataTrackSubTitle, item) == "S03E04")
        await task.value
        #expect(artwork(in: item) == (portraitInStillSlot ? poster : still))
        #expect(await ledger.requests() == (portraitInStillSlot ? ["train.jpg", "poster.jpg"] : ["train.jpg"]))
        #expect(player.currentItem === item && player.rate == 0)
        publisher.reset()
    }

    @Test func aLateEpisodeStillCannotRepaintTheNextChapterOnTheSameItem() async throws {
        let first = try #require(jpeg(red: 1, width: 128))
        let second = try #require(jpeg(red: 0, width: 128))
        let gate = ArtworkGate()
        defer { Task { await gate.release() } }
        let publisher = metadata.makePublisher { url in
            if url.lastPathComponent == "old.jpg" { await gate.wait(); return first }
            return second
        }
        let item = AVPlayerItem(asset: AVMutableComposition())
        let player = AVPlayer(playerItem: item)
        func info(_ number: Int, path: String) -> NativePlayerInformation {
            let episode = PlayerEpisodeDetails(Episode(id: "s1e\(number)", mediaId: "signals",
                seasonNumber: 1, episodeNumber: number, stillPath: path))
            return .init(title: "Signals", episodeID: episode.episodeID, episode: episode)
        }
        let prior = try #require(publisher.update(info(1, path: "/old.jpg"), player: player))
        let deadline = ContinuousClock.now + .seconds(2)
        while !(await gate.started), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(await gate.started)
        let current = try #require(publisher.update(info(2, path: "/next.jpg"), player: player))
        await current.value
        #expect(artwork(in: item) == second)
        await gate.release()
        await prior.value
        #expect(artwork(in: item) == second && text(.iTunesMetadataTrackSubTitle, item) == "S01E02")
        #expect(player.currentItem === item && player.rate == 0)
        publisher.reset()
    }

    @Test(arguments: [PlaybackSessionScope.standard, .downloadsOnly, .serverHistory, .cloudTransfer])
    func playerInfoArtworkRespectsThePlaybackScope(_ scope: PlaybackSessionScope) throws {
        let episode = PlayerEpisodeDetails(Episode(id: "s1e7", mediaId: "signals",
            seasonNumber: 1, episodeNumber: 7, overview: "This episode.", stillPath: "/still.jpg"))
        let poster = try #require(MediaArtworkURLPolicy.url(for: "/poster.jpg", legacyTMDBSizePath: "w342"))
        let notice: PlayerMediaInformation.PlaybackNotice? = switch scope {
        case .standard: nil
        case .downloadsOnly: .downloadsOnly
        case .serverHistory: .serverHistory("Server profile")
        case .cloudTransfer: .cloudFile
        }
        let native = NativePlayerInformation(title: "Signals", episodeID: episode.episodeID,
            episode: episode, posterPath: "/poster.jpg", backdropPath: "/wide.jpg", scope: scope)
        let shared = PlayerMediaInformation(title: "Signals", episodeID: episode.episodeID,
            episodeTitle: nil, details: nil, episode: episode, posterURL: poster,
            quality: nil, player: nil, warnings: [], notice: notice)
        #expect(native.artwork.map(\.lastPathComponent) == (scope == .standard ? ["still.jpg", "poster.jpg", "wide.jpg"] : []))
        #expect(shared.episodeStillURL?.lastPathComponent == (scope == .standard || scope == .downloadsOnly ? "still.jpg" : nil))
        #expect(shared.posterURL == (scope == .standard || scope == .downloadsOnly ? poster : nil))
        #expect(native.subtitle == "S01E07" && native.overview == "This episode.")
        #expect(shared.episodeTitle == "S01E07" && shared.episode?.overview == "This episode.")
    }

    @Test func delayedArtworkCannotCrossAnItemReplacementOnTheSamePlayer() async throws {
        let red = try #require(jpeg(red: 1))
        let blue = try #require(jpeg(red: 0))
        let gate = ArtworkGate()
        let publisher = metadata.makePublisher { url in
            if url.lastPathComponent == "old.jpg" { await gate.wait(); return red }
            return blue
        }
        let prior = AVPlayerItem(asset: AVMutableComposition())
        let replacement = AVPlayerItem(asset: AVMutableComposition())
        let player = AVPlayer(playerItem: prior)
        let oldRequest = try #require(publisher.update(.init(title: "Old", posterPath: "/old.jpg"), player: player))
        try await waitUntil { await gate.started }
        player.replaceCurrentItem(with: replacement)
        // Deliberately change the item before giving the publisher an update.
        // The old task has not been canceled, so it must check the player's item.
        await gate.release()
        await oldRequest.value
        #expect(artwork(in: prior) == nil && artwork(in: replacement) == nil)

        publisher.update(.init(title: "New", posterPath: "/new.jpg"), player: player)
        try await waitUntil { artwork(in: replacement) == blue }
        #expect(artwork(in: replacement) == blue && artwork(in: prior) == nil)
        #expect(text(.commonIdentifierTitle, replacement) == "New")
        #expect(text(.commonIdentifierTitle, prior) == nil)
        #expect(player.currentItem === replacement && player.rate == 0)
        publisher.reset()
    }

    @Test func encodedArtworkIsARealBoundedImage() throws {
        let data = try #require(jpeg(red: 0.4))
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(decoded.width == 48 && decoded.height == 72)
        #expect(data.count < NativePlayerArtworkPolicy.maximumBytes)
        #expect(jpeg(red: 0.4, width: NativePlayerArtworkPolicy.maximumPixelSize + 1) == nil)
    }

    private func text(_ identifier: AVMetadataIdentifier, _ item: AVPlayerItem) -> String? {
        metadata.read(item).first { $0.identifier == identifier }?.stringValue
    }

    private func artwork(in item: AVPlayerItem) -> Data? {
        metadata.read(item).first { $0.identifier == .commonIdentifierArtwork }?.dataValue
    }

    private func jpeg(red: CGFloat, width: Int = 48) -> Data? {
        let context = CGContext(data: nil, width: width, height: 72, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        context?.setFillColor(red: red, green: 0.2, blue: 1 - red, alpha: 1)
        context?.fill(CGRect(x: 0, y: 0, width: width, height: 72))
        return context?.makeImage().flatMap(NativePlayerArtworkPolicy.jpeg(from:))
    }

    private func waitUntil(_ predicate: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while !(await predicate()), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(await predicate())
    }

    private enum TestFailure: Error { case unavailable }

    @MainActor
    private final class TestMetadata {
        #if !os(visionOS)
        private var storage: [ObjectIdentifier: [AVMetadataItem]] = [:]
        #endif

        func read(_ item: AVPlayerItem) -> [AVMetadataItem] {
            #if os(visionOS)
            item.externalMetadata
            #else
            storage[ObjectIdentifier(item)] ?? []
            #endif
        }

        func write(_ item: AVPlayerItem, _ fields: [AVMetadataItem]) {
            #if os(visionOS)
            item.externalMetadata = fields
            #else
            storage[ObjectIdentifier(item)] = fields
            #endif
        }

        func makePublisher(load: @escaping NativePlayerItemInformation.ArtworkLoader) -> NativePlayerItemInformation {
            #if os(visionOS)
            NativePlayerItemInformation(loadArtwork: load)
            #else
            NativePlayerItemInformation(metadata: .init(read: read, write: write), loadArtwork: load)
            #endif
        }
    }

    private actor ArtworkLedger {
        private var paths: [String] = []
        func append(_ url: URL) { paths.append(url.lastPathComponent) }
        func requests() -> [String] { paths }
    }

    private actor ArtworkGate {
        private var continuation: CheckedContinuation<Void, Never>?
        private(set) var started = false
        func wait() async { await withCheckedContinuation { continuation = $0; started = true } }
        func release() { continuation?.resume(); continuation = nil }
    }
}
