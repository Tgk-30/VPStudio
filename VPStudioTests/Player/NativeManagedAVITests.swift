#if os(visionOS)
import AVFoundation
import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@MainActor
@Suite("Native indexed AVI from managed Downloads", .serialized)
struct NativeManagedAVITests {
    @Test(arguments: ["avi", "DiVX"])
    func exactSavedCopyWithoutACodecLabelResumesWithTheSavedAVPlayerMode(_ suffix: String) async throws {
        let shelf = try await Shelf()
        defer { shelf.remove() }
        let name = "Saved Film.\(suffix)"
        let copy = try await shelf.save(Self.media("NativeManagedIndexedAVI"), as: name)
        _ = try await shelf.save(Self.media("NativeManagedIndexedAVI"), as: "Second Cut.avi")
        let original = try #require(DownloadPlaybackPolicy.fingerprint(for: copy))
        try await shelf.db.saveWatchHistory(WatchHistory(id: "avi-resume", mediaId: shelf.preview.id,
            title: shelf.preview.title, progress: 16.24, duration: 24, downloadedCopyFingerprint: original,
            watchedAt: Date(), isCompleted: false))
        let history = try #require(try await shelf.db.fetchMoviePlaybackCheckpoint(mediaID: shelf.preview.id))

        let request = try #require(try await shelf.app.resolveContinueWatchingSession(history: history, preview: shelf.preview,
            requiresCurrentCheckpoint: true))
        let stream = request.stream
        #expect(stream.codec == .unknown && stream.localCheckpointFingerprint == original)
        #expect(stream.fileName == name && stream.streamURL.path == copy.destinationPath)
        let resume = try #require(request.continueWatchingResume(for: stream, episodeID: nil))
        #expect(resume == 16.24)
        let selector = PlayerEngineSelector()
        #expect(PlayerSeekPreviewPolicy.localThumbnailContainer(for: stream.streamURL) == .avi)
        #expect(PlayerNativeBridgeRestartAdmission.needsLocalIndexCheck(stream))
        #expect(selector.engineOrder(for: stream, playbackMode: .apple) == [.avPlayer])
        #expect(selector.engineOrder(for: stream, playbackMode: .ksPlayerDirect) == [.ksPlayer])

        let prepared = try await AVPlayerEngine(resolveStream: { $0 }).prepare(stream: stream,
            remuxMatroska: selector.supportsNativeBridge(for: stream), sourceTime: resume)
        let player = try #require(prepared.avPlayer)
        player.isMuted = true
        let item = try #require(player.currentItem as? NativeMediaVODPlayerItem)
        let presenter = NativeApplePlayerPresentation()
        defer { presenter.reset(); player.replaceCurrentItem(with: nil); item.nativeMediaSession.stop() }
        let empty = AnyView(EmptyView())
        let controller = presenter.embeddedController(player: player, information: .init(title: shelf.preview.title),
            overlay: empty, interactiveOverlay: false, subtitles: empty, tools: empty, subtitleGroup: nil)
        try await AVPlayerEngine.waitUntilItemReady(player: player, timeout: 12)
        #expect(item.nativeMediaSession.authoredRenditionCounts?.audio == 0)
        let output = AVPlayerItemVideoOutput()
        item.add(output)
        defer { item.remove(output) }
        for target in [resume, 4.4, resume] {
            let seek = AVPlayerSeekRequest(player: player, to: target)
            let outcome = await seek.wait(timeout: .seconds(12))
            print("Managed AVI rate-zero seek outcome=\(outcome) target=\(target) landed=\(player.currentTime().seconds)")
            try #require(outcome == .completed)
            #expect(AVPlayerSeekRequest.acceptsLanding(actual: player.currentTime().seconds, target: target))
            #expect(player.rate == 0 && player.currentItem === item && controller.player === player)
        }
        await AVPlayerEngine.discardPreparedSession(prepared)
        #expect(item.nativeMediaSession.snapshot.stopped)
        #expect(try await shelf.db.fetchMoviePlaybackCheckpoint(mediaID: shelf.preview.id) == history)
        #expect(try await shelf.app.settingsManager.getString(key: SettingsKeys.playerPlaybackMode) == "apple")
        #expect(shelf.app.activePlayerSession == nil)
    }

    @Test(arguments: ["avi", "DiVX"])
    func aDamagedManagedIndexAndAnUnverifiedRemoteHintAreNotSilentlyAdmitted(_ suffix: String) async throws {
        let shelf = try await Shelf()
        defer { shelf.remove() }
        var bits = try Data(contentsOf: Self.media("NativeManagedIndexedAVI"))
        let index = try #require(bits.range(of: Data("idx1".utf8), options: .backwards))
        bits[index.lowerBound + 16] ^= 1
        let damaged = try await shelf.save(bits, as: "Truncated Index.\(suffix)")
        let request = try #require(DownloadPlaybackPolicy.sessionRequest(for: damaged))
        #expect(await shelf.app.confirmEmbeddedPlayback(request.stream) == .allowed, "VPStudio Player can still try the file")
        try await shelf.app.settingsManager.setString(key: SettingsKeys.playerPlaybackMode, value: "ksPlayerDirect")
        #expect(await shelf.app.confirmEmbeddedPlayback(request.stream) == .allowed)
        let remote = Fixtures.stream(url: "https://93.184.216.34/blob", codec: .unknown, fileName: "Same Label.\(suffix)")
        #expect(PlayerEngineSelector().engineOrder(for: remote, playbackMode: .apple).isEmpty)
    }

    @Test func opaqueDirectIndexerURLRetainsDivXFilenameWithoutInventingACodec() throws {
        let result = TorrentResult.fromSearch(infoHash: String(repeating: "a", count: 40),
            title: "Fixture S02E04", sizeBytes: 812_144, seeders: 8, leechers: 0, indexerName: "Stremio",
            directStreamURL: "https://93.184.216.34/opaque", directStreamFileName: "Fixture.S02E04.DiVX")
        let stream = try #require(result.directStreamInfo)
        #expect(stream.fileName == "Fixture.S02E04.DiVX" && stream.codec == .unknown)
        let selector = PlayerEngineSelector()
        #expect(selector.engineOrder(for: stream, playbackMode: .apple).isEmpty)
        #expect(selector.engineOrder(for: stream, playbackMode: .ksPlayerDirect) == [.ksPlayer])
        #expect(VideoCodec.parse(from: "Fixture.S02E04.DX50.divx") == .xvid)
    }

    @Test(arguments: ["LegacyU8", "LegacyLE24"])
    func realLegacyPCMWidthsKeepTheirSourceClock(name: String) async throws {
        let file = Self.media(name)
        // Exercise the actual container and audio plan apart from admission.
        let session = try NativeMediaVODSession(container: .avi, maximumVideoLookahead: 0,
            readerFactory: { _ in try NativeMediaFileReader(url: file) })
        defer { session.stop() }
        _ = try await session.start(preparingSourceTime: 2.24)
        #expect(session.snapshot.videoEncodingAttempts == 1)
        #expect(session.authoredRenditionCounts?.audio == 1 && session.authoredRenditionCounts?.text == 0)
        let master = String(decoding: try await session.resource(.master), as: UTF8.self)
        #expect(master.contains("mp4a.40.2") && master.contains("TIME-OFFSET=2.240000"))
        var fragments: [Int: Data] = [:]
        for seq in [2, 0, 3, 1] {
            fragments[seq] = try await session.resource(.segment(track: 1, sequence: seq))
            let picture = try await session.resource(.segment(track: 0, sequence: seq))
            let timing = try NativeFragmentTiming(fragment: picture)
            #expect(timing.sampleCount == 25 && timing.decodeTime == Int64(seq) * 90_000)
        }
        var encoded = try await session.resource(.initialization(track: 1))
        var end: Int64 = 0
        for seq in 0..<4 {
            let bytes = try #require(fragments[seq])
            let timing = try NativeFragmentTiming(fragment: bytes)
            #expect(timing.decodeTime == end)
            end = timing.decodeTime + Int64(timing.duration)
            encoded.append(bytes)
        }
        #expect(end >= (name == "LegacyU8" ? 128_000 : 192_000))
        if let folder = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_PROGRESSIVE_OUTPUT"] {
            let output = URL(fileURLWithPath: folder, isDirectory: true)
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            try encoded.write(to: output.appendingPathComponent(name + ".mp4"))
        }
        await session.shutdown()
        #expect(session.snapshot.stopped && session.snapshot.activeJobs == 0)
    }

    @Test func contradictoryWaveSpeakerMaskFailsBeforeNativeEncoding() async throws {
        let shelf = try await Shelf()
        defer { shelf.remove() }
        var data = try Data(contentsOf: Self.media("LegacyLE24"))
        let guid = try #require(data.range(of: Data([1, 0, 0, 0, 0, 0, 16, 0, 128, 0, 0, 170, 0, 56, 155, 113])))
        try #require(guid.lowerBound >= 4)
        data[guid.lowerBound - 4] = 6 // Front right + center, not the authored left/right mix.
        let copy = try await shelf.save(data, as: "Invalid Layout.avi")
        let request = try #require(DownloadPlaybackPolicy.sessionRequest(for: copy))
        #expect(await shelf.app.confirmEmbeddedPlayback(request.stream) == .allowed, "VPStudio Player can still try the file")
        let session = try NativeMediaVODSession(stream: request.stream)
        defer { session.stop() }
        await #expect(throws: NativeAVICueCatalog.Failure.self) { _ = try await session.start() }
        #expect(session.transportSnapshot == nil && session.snapshot.videoEncodingAttempts == 0)
        await session.shutdown()
    }

    private static func media(_ name: String) -> URL {
        Bundle(for: FixtureMarker.self).url(forResource: name, withExtension: "avi")
            ?? TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Fixtures/NativeMedia/\(name).avi")
    }

    private final class FixtureMarker {}

    @MainActor
    private struct Shelf {
        let db: DatabaseManager
        let app: AppState
        let folder: URL
        let preview = MediaPreview(id: "tt0429999", type: .movie, title: "Saved Film")

        init() async throws {
            db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
            try await db.migrate()
            folder = FileManager.default.temporaryDirectory.appendingPathComponent("managed-avi-\(UUID())", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let secrets = TestSecretStore()
            let downloads = DownloadManager(database: db, downloadsDirectory: folder, resumePersistedDownloadsOnInit: false)
            app = AppState(database: db, secretStore: secrets, downloadManager: downloads)
            try await app.settingsManager.setString(key: SettingsKeys.playerPlaybackMode, value: "apple")
        }

        func save(_ source: URL, as name: String) async throws -> DownloadTask {
            try await save(Data(contentsOf: source), as: name)
        }

        func save(_ bytes: Data, as name: String) async throws -> DownloadTask {
            let url = folder.appendingPathComponent(name)
            try bytes.write(to: url)
            let size = Int64(bytes.count)
            let task = DownloadTask(id: UUID().uuidString, mediaId: preview.id, fileName: name, status: .completed,
                bytesWritten: size, totalBytes: size, destinationPath: url.path, mediaTitle: preview.title, mediaType: "movie")
            try await db.saveDownloadTask(task)
            return task
        }

        func remove() { try? FileManager.default.removeItem(at: folder) }
    }
}
#endif
