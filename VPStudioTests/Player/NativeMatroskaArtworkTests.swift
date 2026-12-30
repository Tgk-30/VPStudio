import AVFoundation
import CoreVideo
import Foundation
import Libavcodec
import Libavformat
import Testing
@testable import VPStudio

@Suite("Native Matroska cover attachments", .serialized)
@MainActor
struct NativeMatroskaArtworkTests {
    @Test(arguments: [false, true])
    func jpgAndPngCoversDoNotBlockTheActualMovieAndItsTracks(_ usesHTTP: Bool) async throws {
        let file = try fixture("NativeMatroskaCoverArt")
        let sourceBytes = try Data(contentsOf: file)
        let origin = usesHTTP ? try NativeMediaRangeFixtureServer(media: sourceBytes) : nil
        defer { origin?.stop() }
        let session: NativeMediaVODSession
        if let origin {
            let url = try origin.start()
            try #require(url.pathExtension.isEmpty)
            let stream = Fixtures.stream(url: url.absoluteString, codec: .h264,
                fileName: "Seekable AVC.mkv").markingTrustedConfiguredServerURL()
            #expect(NativeMediaVODSession.canAttempt(stream))
            session = try NativeMediaVODSession(stream: stream)
        } else {
            session = try NativeMediaVODSession(maximumVideoLookahead: 0) { _ in try NativeMediaFileReader(url: file) }
        }
        defer { session.stop() }
        let master = try await session.start(preparingSourceTime: 6.5)
        let playlist = try await text(master)
        #expect(playlist.contains("CODECS=\"avc1."))
        #expect(playlist.contains("t0/index.m3u8"))
        #expect(!playlist.contains("t5/") && !playlist.contains("t6/") && !playlist.contains("cover_"))
        #expect(playlist.split(separator: "\n").filter { $0.contains("TYPE=AUDIO") }.count == 2)
        #expect(playlist.split(separator: "\n").filter { $0.contains("TYPE=SUBTITLES") }.count == 2)
        let item = AVPlayerItem(url: master)
        let audio = try #require(try await item.asset.loadMediaSelectionGroup(for: .audible))
        let subtitles = try #require(try await item.asset.loadMediaSelectionGroup(for: .legible))
        #expect(audio.options.count == 2 && subtitles.options.count == 2)
        let english = try await text(resource("t3/s6.vtt", from: master))
        let french = try await text(resource("t4/s6.vtt", from: master))
        #expect(english.contains("Native English cue 2") && !english.contains("Native French"))
        #expect(french.contains("Native French cue 2") && !french.contains("Native English"))
        #expect(!english.contains("cover"))
        let unavailable = try resource("t5/index.m3u8", from: master)
        let (absent, refused) = try await URLSession.shared.data(from: unavailable)
        let refusalStatus = try #require((refused as? HTTPURLResponse)?.statusCode)
        #expect((400...599).contains(refusalStatus) && absent.isEmpty)

        // Each of these picture intervals is fetched independently, not by
        // watching the whole file to reach the desired time.
        let cold = try await bytes(resource("t0/s6.m4s", from: master))
        let late = try await bytes(resource("t0/s9.m4s", from: master))
        let earlier = try await bytes(resource("t0/s2.m4s", from: master))
        #expect(cold != earlier && cold != late && late != earlier)
        #expect(try await bytes(resource("t0/s6.m4s", from: master)) == cold)
        let initBytes = try await bytes(resource("t0/init.mp4", from: master))
        try await requireDecodedPictures(initBytes + cold)
        #expect(session.snapshot.videoEncodingAttempts == 0)
        if let origin { #expect(origin.receivedRequests.contains { $0.lowercased().contains("\r\nrange: bytes=") }) }
        #expect(try Data(contentsOf: file) == sourceBytes)

        if !usesHTTP, let path = ProcessInfo.processInfo.environment["VPSTUDIO_MATROSKA_ARTWORK_EXPORT"] {
            let directory = URL(fileURLWithPath: path, isDirectory: true)
            for index in 0...2 {
                let track = "t\(index)"
                var data = try await bytes(resource("\(track)/init.mp4", from: master))
                let parts = try await text(resource("\(track)/index.m3u8", from: master))
                for line in parts.split(separator: "\n") where line.hasSuffix(".m4s") {
                    data += try await bytes(resource("\(track)/\(line)", from: master))
                }
                try data.write(to: directory.appendingPathComponent("\(track).mp4"), options: .atomic)
            }
            try playlist.write(to: directory.appendingPathComponent("master.m3u8"), atomically: true, encoding: .utf8)
        }
        await session.shutdown()
        #expect(session.snapshot.stopped && session.snapshot.activeJobs == 0)
    }

    @Test func directRemuxDoesNotTreatTheCoverPacketAsTimedMedia() async throws {
        let file = try fixture("NativeMatroskaCoverArt")
        try await Task.detached {
            let reader = try NativeMediaFileReader(url: file)
            let producer = try NativeMediaRemuxProducer(input: NativeMediaInput(reader: reader), seekingToSourceTime: 6.5)
            var sawVideo = false, sawEnglish = false
            try producer.run { event in
                switch event {
                case .manifest(let manifest):
                    #expect(manifest.tracks.map(\.index) == [0, 1, 2, 3, 4])
                case .fragment(let fragment):
                    #expect(fragment.trackIndex <= 2)
                    if fragment.trackIndex == 0 { sawVideo = true }
                case .subtitle(let cue):
                    if cue.trackIndex == 3, cue.text.contains("Native English cue 2") { sawEnglish = true }
                default: break
                }
            }
            #expect(sawVideo && sawEnglish)
        }.value
    }

    @Test func knownCoverCanCoexistWithAnAssFontAttachment() async throws {
        let file = try fixture("NativeMatroskaASSWithCover")
        let session = try NativeMediaVODSession(maximumVideoLookahead: 0) { _ in try NativeMediaFileReader(url: file) }
        defer { session.stop() }
        let master = try await session.start(preparingSourceTime: 4.2)
        let playlist = try await text(master)
        #expect(playlist.contains("adapted ASS") && !playlist.contains("t4/") && !playlist.contains("t5/"))
        let variants = try await text(resource("t2/index.m3u8", from: master))
        var captions = ""
        for line in variants.split(separator: "\n") where line.hasSuffix(".vtt") {
            captions += try await text(resource("t2/\(line)", from: master))
        }
        #expect(captions.contains("Crosses the seek boundary, stays visible."))
        #expect(session.snapshot.videoEncodingAttempts == 0)
        await session.shutdown()
    }

    @Test func realSecondTimedVideoStillCannotBeDropped() async throws {
        let file = try fixture("NativeMatroskaTwoTimedVideos")
        try await Task.detached {
            let input = try NativeMediaInput(reader: NativeMediaFileReader(url: file))
            try input.withContext { context in
                let videos = (0..<Int(context.pointee.nb_streams)).compactMap { context.pointee.streams[$0] }
                    .filter { $0.pointee.codecpar.pointee.codec_type == AVMEDIA_TYPE_VIDEO }
                #expect(videos.count == 2)
                #expect(videos.allSatisfy { $0.pointee.disposition & AV_DISPOSITION_ATTACHED_PIC == 0 })
            }
        }.value
        let session = try NativeMediaVODSession(maximumVideoLookahead: 0) { _ in try NativeMediaFileReader(url: file) }
        defer { session.stop() }
        await #expect(throws: NativeMediaVODSession.Failure.unsupported) { _ = try await session.start() }
        await session.shutdown()
        #expect(session.snapshot.activeJobs == 0)
    }

    @Test func stillPacketsRequireTheCatalogBoundaryAndBoundedRecognizedPayloads() async throws {
        let file = try fixture("NativeMatroskaCoverArt")
        try await Task.detached {
            let reader = try NativeMediaFileReader(url: file)
            let catalog = try NativeMatroskaCueCatalog.read(from: reader)
            #expect(catalog.tracks.count == 5)
            let input = try NativeMediaInput(reader: reader)
            try input.withContext { context in
                let classify = NativeMediaRemuxProducer.coverArtIndices
                #expect(try classify(context, { catalog.tracks.count }) == [5, 6])
                #expect(throws: NativeMediaRemuxProducer.Failure.unsupportedTracks) {
                    _ = try classify(context, { nil })
                }
                #expect(throws: NativeMediaRemuxProducer.Failure.unsupportedTracks) {
                    _ = try classify(context, { 6 })
                }
                let cover = try #require(context.pointee.streams[5])
                let original = cover.pointee.attached_pic.size
                cover.pointee.attached_pic.size = 2 * 1_024 * 1_024 + 1
                defer { cover.pointee.attached_pic.size = original }
                #expect(throws: NativeMediaRemuxProducer.Failure.unsupportedTracks) {
                    _ = try classify(context, { catalog.tracks.count })
                }
            }
        }.value
    }

    private func fixture(_ name: String) throws -> URL {
        let base = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
        let path = base.appendingPathComponent("Fixtures/NativeMedia/\(name).mkv")
        let bundled = Bundle(for: ArtworkFixtureBundle.self).url(forResource: name, withExtension: "mkv")
        return try #require([bundled, path].compactMap { $0 }.first { FileManager.default.fileExists(atPath: $0.path) })
    }

    private func resource(_ path: String, from master: URL) throws -> URL {
        try #require(URL(string: path, relativeTo: master)?.absoluteURL)
    }

    private func bytes(_ url: URL) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(from: url)
        try #require((response as? HTTPURLResponse)?.statusCode == 200)
        return data
    }

    private func text(_ url: URL) async throws -> String { String(decoding: try await bytes(url), as: UTF8.self) }

    private func requireDecodedPictures(_ data: Data) async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = AVURLAsset(url: url)
        let video = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: video, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ])
        reader.add(output)
        try #require(reader.startReading())
        var count = 0
        while let sample = output.copyNextSampleBuffer() {
            let image = try #require(CMSampleBufferGetImageBuffer(sample))
            #expect(CVPixelBufferGetWidth(image) == 64 && CVPixelBufferGetHeight(image) == 48)
            count += 1
        }
        #expect(reader.status == .completed && count == 24)
    }
}

private final class ArtworkFixtureBundle {}
