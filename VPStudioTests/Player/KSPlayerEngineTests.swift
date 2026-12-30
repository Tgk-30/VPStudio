import Foundation
import Testing
@testable import VPStudio

// MARK: - Timeout Tier Tests

@Suite("KSPlayerEngine - Timeout Tiers")
struct KSPlayerEngineTimeoutTests {

    // MARK: 24s — High-Demand Streams

    @Test func uhd4kStreamGets24sTimeout() {
        let stream = Fixtures.stream(quality: .uhd4k, fileName: "Movie.2160p.mkv")
        #expect(KSPlayerEngine.timeout(for: stream) == 24)
    }

    @Test func av1CodecGets24sTimeout() {
        let stream = Fixtures.stream(codec: .av1, fileName: "Movie.AV1.1080p.mkv")
        #expect(KSPlayerEngine.timeout(for: stream) == 24)
    }

    @Test func dolbyVisionGets24sTimeout() {
        let stream = Fixtures.stream(hdr: .dolbyVision, fileName: "Movie.DV.1080p.mkv")
        #expect(KSPlayerEngine.timeout(for: stream) == 24)
    }

    @Test func hdr10PlusGets24sTimeout() {
        let stream = Fixtures.stream(hdr: .hdr10Plus, fileName: "Movie.HDR10Plus.1080p.mkv")
        #expect(KSPlayerEngine.timeout(for: stream) == 24)
    }

    @Test func atmosAudioGets24sTimeout() {
        let stream = Fixtures.stream(audio: .atmos, fileName: "Movie.Atmos.1080p.mkv")
        #expect(KSPlayerEngine.timeout(for: stream) == 24)
    }

    @Test func trueHDAudioGets24sTimeout() {
        let stream = Fixtures.stream(audio: .trueHD, fileName: "Movie.TrueHD.1080p.mkv")
        #expect(KSPlayerEngine.timeout(for: stream) == 24)
    }

    @Test func dtsHDMAAudioGets24sTimeout() {
        let stream = Fixtures.stream(audio: .dtsHDMA, fileName: "Movie.DTS-HDMA.1080p.mkv")
        #expect(KSPlayerEngine.timeout(for: stream) == 24)
    }

    @Test func remuxFilenameGets24sTimeout() {
        let stream = Fixtures.stream(
            url: "https://cdn.example.com/movie.mp4",
            fileName: "Movie.2025.Remux.1080p.mp4"
        )
        #expect(KSPlayerEngine.timeout(for: stream) == 24)
    }

    @Test func bdremuxFilenameGets24sTimeout() {
        let stream = Fixtures.stream(
            url: "https://cdn.example.com/movie.mp4",
            fileName: "Movie.2025.BDRemux.1080p.mp4"
        )
        #expect(KSPlayerEngine.timeout(for: stream) == 24)
    }

    // MARK: 18s — Complex Container Formats

    @Test func mkvContainerGets18sTimeout() {
        let stream = Fixtures.stream(
            url: "https://cdn.example.com/movie.mkv",
            fileName: "Movie.1080p.mkv"
        )
        #expect(KSPlayerEngine.timeout(for: stream) == 18)
    }

    @Test func tsContainerGets18sTimeout() {
        let stream = Fixtures.stream(
            url: "https://cdn.example.com/movie.ts",
            fileName: "Movie.1080p.ts"
        )
        #expect(KSPlayerEngine.timeout(for: stream) == 18)
    }

    @Test func m2tsContainerGets18sTimeout() {
        let stream = Fixtures.stream(
            url: "https://cdn.example.com/movie.m2ts",
            fileName: "Movie.1080p.m2ts"
        )
        #expect(KSPlayerEngine.timeout(for: stream) == 18)
    }

    @Test func aviContainerGets18sTimeout() {
        let stream = Fixtures.stream(
            url: "https://cdn.example.com/movie.avi",
            fileName: "Movie.1080p.avi"
        )
        #expect(KSPlayerEngine.timeout(for: stream) == 18)
    }

    @Test func wmvContainerGets18sTimeout() {
        let stream = Fixtures.stream(
            url: "https://cdn.example.com/movie.wmv",
            fileName: "Movie.1080p.wmv"
        )
        #expect(KSPlayerEngine.timeout(for: stream) == 18)
    }

    @Test func flvContainerGets18sTimeout() {
        let stream = Fixtures.stream(
            url: "https://cdn.example.com/movie.flv",
            fileName: "Movie.1080p.flv"
        )
        #expect(KSPlayerEngine.timeout(for: stream) == 18)
    }

    @Test func webmContainerGets18sTimeout() {
        let stream = Fixtures.stream(
            url: "https://cdn.example.com/movie.webm",
            fileName: "Movie.1080p.webm"
        )
        #expect(KSPlayerEngine.timeout(for: stream) == 18)
    }

    @Test func extensionlessDebridURLUsesFilenameContainerForTimeout() {
        let stream = Fixtures.stream(
            url: "https://cdn.example.com/dld/opaque-token?auth=redacted",
            fileName: "Movie.1080p.mkv"
        )
        #expect(KSPlayerEngine.timeout(for: stream) == 18)
    }

    // MARK: 12s — Standard Streams

    @Test func mp4StreamGets12sDefault() {
        let stream = Fixtures.stream(
            url: "https://cdn.example.com/movie.mp4",
            fileName: "Movie.1080p.mp4"
        )
        #expect(KSPlayerEngine.timeout(for: stream) == 12)
    }

    @Test func movStreamGets12sDefault() {
        let stream = Fixtures.stream(
            url: "https://cdn.example.com/movie.mov",
            fileName: "Movie.1080p.mov"
        )
        #expect(KSPlayerEngine.timeout(for: stream) == 12)
    }

    @Test func m4vStreamGets12sDefault() {
        let stream = Fixtures.stream(
            url: "https://cdn.example.com/movie.m4v",
            fileName: "Movie.1080p.m4v"
        )
        #expect(KSPlayerEngine.timeout(for: stream) == 12)
    }

    // MARK: Priority — High-demand overrides container tier

    @Test func highDemand4kMkvGets24sNotEighteen() {
        let stream = Fixtures.stream(
            url: "https://cdn.example.com/movie.mkv",
            quality: .uhd4k,
            fileName: "Movie.4K.UHD.mkv"
        )
        // 4K triggers high-demand (24s), not the MKV container tier (18s)
        #expect(KSPlayerEngine.timeout(for: stream) == 24)
    }

    @Test func atmosMkvGets24sNotEighteen() {
        let stream = Fixtures.stream(
            url: "https://cdn.example.com/movie.mkv",
            audio: .atmos,
            fileName: "Movie.Atmos.1080p.mkv"
        )
        #expect(KSPlayerEngine.timeout(for: stream) == 24)
    }

    // MARK: Non-high-demand audio/HDR stay at container or default

    @Test func hdr10MkvGetsEighteen() {
        let stream = Fixtures.stream(
            url: "https://cdn.example.com/movie.mkv",
            hdr: .hdr10,
            fileName: "Movie.HDR10.1080p.mkv"
        )
        // HDR10 is NOT high-demand (only DV and HDR10+ are), so MKV container tier applies
        #expect(KSPlayerEngine.timeout(for: stream) == 18)
    }

    @Test func aacMp4GetsDefault12s() {
        let stream = Fixtures.stream(
            url: "https://cdn.example.com/movie.mp4",
            audio: .aac,
            fileName: "Movie.AAC.1080p.mp4"
        )
        #expect(KSPlayerEngine.timeout(for: stream) == 12)
    }
}

@Suite("KSPlayerEngine - Prepare")
@MainActor
struct KSPlayerEnginePrepareTests {
    @Test func prepareReturnsKSPlayerSessionWithDefaultOptions() async throws {
        let engine = KSPlayerEngine(resolveStream: { $0 })
        let stream = Fixtures.stream(
            url: "https://cdn.example.com/movie.mp4",
            quality: .hd1080p,
            hdr: .sdr,
            fileName: "Movie.1080p.WEBDL.mp4"
        )

        let prepared = try await engine.prepare(stream: stream)

        #expect(engine.canHandle(stream: stream))
        #expect(prepared.engineKind == .ksPlayer)
        #expect(prepared.avPlayer == nil)
        let session = try #require(prepared.playbackSession)
        let request = try #require(prepared.playbackRequest)
        #expect(session.decoderState == .initialized, "nothing opens until PlayerView prepares the request")
        #expect(request.stream.streamURL == stream.streamURL && request.stream.fileName == stream.fileName)
        #expect(request.start == 0 && !request.autoplay)
        #expect(request.selectsDefaultSubtitle)
    }

    @Test func prepareRejectsResolvedMissingLocalFile() async {
        let missingURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ksplayer-resolved-missing-\(UUID().uuidString).mkv")
        let engine = KSPlayerEngine(resolveStream: { stream in
            Fixtures.stream(
                url: missingURL.absoluteString,
                quality: stream.quality,
                codec: stream.codec,
                audio: stream.audio,
                source: stream.source,
                hdr: stream.hdr,
                fileName: "missing.mkv"
            )
        })
        let stream = Fixtures.stream(
            url: "https://cdn.example.com/movie.mkv",
            fileName: "movie.mkv"
        )

        await #expect(throws: PlayerEngineError.invalidStreamURL(
            IndexerLogSanitizer.redactedURLString(missingURL.absoluteString)
        )) {
            try await engine.prepare(stream: stream)
        }
    }

    @Test func canHandleUsesSharedLaunchableURLPolicy() throws {
        let engine = KSPlayerEngine(resolveStream: { $0 })
        let publicRemote = Fixtures.stream(url: "https://cdn.example.com/movie.mkv")
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ksplayer-existing-download-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let fileURL = tempDir.appendingPathComponent("movie.mkv")
        try Data([0]).write(to: fileURL)
        let downloadedFile = Fixtures.stream(url: fileURL.absoluteString)
        let missingDownloadedFile = Fixtures.stream(
            url: tempDir.appendingPathComponent("missing.mkv").absoluteString
        )
        let privateRemote = Fixtures.stream(url: "http://192.168.1.10/movie.mkv")

        #expect(engine.canHandle(stream: publicRemote))
        #expect(engine.canHandle(stream: downloadedFile))
        #expect(engine.canHandle(stream: missingDownloadedFile) == false)
        #expect(engine.canHandle(stream: privateRemote) == false)
    }

    @Test func prepareAppliesHighDemandTuningOptions() async throws {
        let engine = KSPlayerEngine(resolveStream: { $0 })
        let stream = Fixtures.stream(
            url: "https://cdn.example.com/movie.mkv",
            quality: .uhd4k,
            audio: .trueHD,
            hdr: .hdr10Plus,
            fileName: "Movie.2160p.HDR10Plus.TrueHD.Remux.mkv"
        )

        let prepared = try await engine.prepare(stream: stream)

        #expect(prepared.engineKind == PlayerEngineKind.ksPlayer)
        #expect(KSPlayerEngine.timeout(for: stream) == 24)
        #expect(prepared.playbackRequest?.selectsDefaultSubtitle == false)
    }

    @Test func prepareAppliesDirectStreamRequestHeadersToFFmpeg() async throws {
        let engine = KSPlayerEngine(resolveStream: { $0 })
        let stream = Fixtures.stream(
            url: "https://cdn.example.com/movie.mkv",
            fileName: "Movie.1080p.WEBDL.mkv"
        ).withRequestHeaders([
            "User-Agent": "Stremio",
            "Referer": "https://app.strem.io/",
            "Bad\nHeader": "ignored"
        ])

        let prepared = try await engine.prepare(stream: stream)
        // VPStudio's own range reader sends the stream's sanitized headers.
        var headers: [String: String] = [:]
        for (name, value) in PlayerStreamURLPolicy.sanitizedPlaybackRequestHeaders(
            try #require(prepared.playbackRequest).stream.requestHeaders) {
            headers[name] = value
        }

        #expect(headers["User-Agent"] == "Stremio")
        #expect(headers["Referer"] == "https://app.strem.io/")
        #expect(!headers.keys.contains { $0.contains("\n") })
    }
}
