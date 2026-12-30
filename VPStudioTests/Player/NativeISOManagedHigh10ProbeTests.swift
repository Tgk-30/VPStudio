import Foundation
import Testing
@testable import VPStudio

@Suite("Identify untagged managed High 10 without playback")
struct NativeISOManagedHigh10ProbeTests {
    @Test func actualConfigurationNominatesTheUntaggedCopyButNotOrdinaryAVC() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "iso-probe-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let plain = folder.appending(path: "Episode 4.mp4")
        try FileManager.default.copyItem(at: fixture("NativeProgressive.Hi10P.mp4"), to: plain)
        let high10 = managed(plain)
        #expect(!NativeMediaVODSession.canAttempt(high10))
        #expect(NativeISOManagedHigh10Probe.canInspect(high10))
        let inspected = try await NativeISOManagedHigh10Probe.inspect(high10)
        let pin = try #require(inspected)
        _ = try NativeMediaFileReader(url: plain, representationPin: pin)

        let ordinary = managed(fixture("ForegroundResumeSilent.mp4"))
        #expect(NativeISOManagedHigh10Probe.canInspect(ordinary))
        #expect(try await NativeISOManagedHigh10Probe.inspect(ordinary) == nil)
    }

    @Test func successfulProbePinsTheActualLocalRepresentation() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "iso-pin-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let local = folder.appending(path: "Episode 4.mp4")
        let bytes = try Data(contentsOf: fixture("NativeProgressive.Hi10P.mp4"))
        try bytes.write(to: local)
        let result = try await NativeISOManagedHigh10Probe.inspect(managed(local))
        let pin = try #require(result)
        try bytes.write(to: local, options: .atomic)
        #expect(throws: NativeMediaFileReader.Failure.changedRepresentation) {
            _ = try NativeMediaFileReader(url: local, representationPin: pin)
        }
    }

    @Test func refusesUnmanagedRemoteStereoAndUnrelatedContainerInputs() async throws {
        let source = fixture("NativeProgressive.Hi10P.mp4")
        var unmanaged = managed(source)
        unmanaged.downloadedCopyFingerprint = nil
        var stereo = managed(source)
        stereo.fileName = "Movie.HSBS.mp4"
        var other = managed(source)
        other.fileName = "Movie.mkv"
        let remote = Fixtures.stream(url: "https://example.test/stream", codec: .unknown, fileName: "Episode.mp4")
        for stream in [unmanaged, stereo, other, remote] {
            #expect(!NativeISOManagedHigh10Probe.canInspect(stream))
            #expect(try await NativeISOManagedHigh10Probe.inspect(stream) == nil)
        }
    }

    @Test func advisoryHeaderProbeIsBoundedAndDrained() async throws {
        let url = fixture("NativeProgressive.Hi10P.mp4")
        let source = try NativeISOAssetSource(reader: NativeMediaFileReader(url: url),
                                             maximumDeliveryBytes: NativeISOManagedHigh10Probe.maximumMetadataBytes)
        #expect(try await source.hasAVCHigh10Video())
        let stats = source.snapshot
        let byteCount = try #require(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        print("ISO profile probe requests=\(stats.requests) bytes=\(stats.deliveredBytes) fileBytes=\(byteCount)")
        #expect(stats.deliveredBytes > 0 && stats.deliveredBytes <= NativeISOManagedHigh10Probe.maximumMetadataBytes)
        #expect(stats.activeRequests == 0 && stats.stopped)
        let tiny = try NativeISOAssetSource(reader: NativeMediaFileReader(url: url), maximumDeliveryBytes: 32)
        await #expect(throws: NativeISOAssetSource.Failure.deliveryLimit) {
            _ = try await tiny.hasAVCHigh10Video()
        }
        #expect(tiny.snapshot.activeRequests == 0 && tiny.snapshot.stopped)
    }

    @Test func pinnedUntaggedSourceProducesNativeFragmentsAndTheSavedCaption() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "iso-fragments-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let plain = folder.appending(path: "Episode 4.mp4")
        try FileManager.default.copyItem(at: fixture("NativeProgressive.Hi10P.mp4"), to: plain)
        let inspected = try await NativeISOManagedHigh10Probe.inspect(managed(plain))
        let pin = try #require(inspected)
        let bridge = try NativeMediaVODSession(container: .isoBaseMedia, maximumVideoLookahead: 0) { _ in
            try NativeMediaFileReader(url: plain, representationPin: pin)
        }
        defer { bridge.stop() }
        // Prepare resources only; never create or start an AVPlayer.
        let endpoint = try await bridge.start(preparingSourceTime: 4.2)
        #expect(endpoint.host == "127.0.0.1")
        let master = String(decoding: try await bridge.resource(.master), as: UTF8.self)
        #expect(master.contains("hvc1.2.") && master.contains("TIME-OFFSET=4.200000"))
        let description = try NativeMediaHLSVideoDescription(initialization: await bridge.resource(.initialization(track: 0)))
        #expect(description.bitDepth == 10)
        _ = try await bridge.resource(.subtitle(track: 1, sequence: 2))
        #expect(bridge.captionPresentation(track: 1, at: 4.2)?.text == "Colour and captions at the saved position.")
        #expect(try #require(bridge.captionPresentation(track: 1, at: 4.9)).text == nil)
        await bridge.shutdown()
        #expect(bridge.snapshot.stopped && bridge.snapshot.activeJobs == 0)
    }

    @Test func standardCatalogStillLoadsThroughTheSameReader() async throws {
        let ordinary = fixture("ForegroundResumeSilent.mp4")
        let source = try NativeISOAssetSource(reader: NativeMediaFileReader(url: ordinary))
        let catalog = try await source.readCatalog()
        #expect(catalog.tracks.contains { $0.formats.contains { $0.mediaSubtype == 0x61766331 } })
        #expect(source.snapshot.activeRequests == 0 && source.snapshot.stopped)
    }

    @Test func onlyTheOptionalCaptionAdapterGetsADirectRetry() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let engine = try String(contentsOf: root.appending(path: "VPStudio/Services/Player/Engines/AVPlayerEngine.swift"), encoding: .utf8)
        let view = try String(contentsOf: root.appending(path: "VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        #expect(engine.contains("if remuxMatroska || localHigh10Pin != nil {\n            usesProgressiveCaptionAdapter = false"))
        #expect(engine.contains("item = adapted\n            usesProgressiveCaptionAdapter = true"))
        #expect(engine.contains("localRepresentationPin: localHigh10Pin"))
        #expect(view.contains("preparedProgressiveCaptionBridge = prepared.usesProgressiveCaptionAdapter"))
        #expect(view.contains("inspectsManagedISOHigh10: playbackMode == .apple"))
    }

    @Test func missingOrCorruptHeaderDoesNotSelectTheBridge() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "iso-invalid-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let local = folder.appending(path: "Episode 4.mp4")
        #expect(try await NativeISOManagedHigh10Probe.inspect(managed(local)) == nil)
        try Data(repeating: 0, count: 100).write(to: local)
        #expect(try await NativeISOManagedHigh10Probe.inspect(managed(local)) == nil)
    }

    private func managed(_ url: URL) -> StreamInfo {
        var stream = Fixtures.stream(url: url.absoluteString, codec: .unknown, fileName: url.lastPathComponent,
                                     debridService: "local")
        stream.downloadedCopyFingerprint = "probe-managed-fixture"
        return stream
    }

    private func fixture(_ name: String) -> URL {
        TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Fixtures/NativeMedia/\(name)")
    }
}
