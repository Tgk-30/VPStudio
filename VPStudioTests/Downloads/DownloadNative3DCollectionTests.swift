#if os(visionOS)
import AVFoundation
import Foundation
import Testing
@testable import VPStudio

@MainActor
@Suite("Native 3D Downloads")
struct DownloadNative3DCollectionTests {
    @Test(arguments: ["ordinary.mov", "Mislabeled.SBS.mov"])
    func verifiedDownloadKeepsNative3DWithKSPlayerDirectSaved(_ name: String) async throws {
        let file = try makeStereoDownload(named: name)
        defer { try? FileManager.default.removeItem(at: file.directory) }
        let asset = AVURLAsset(url: file.copy.url)
        let video = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let descriptions = try await video.load(.formatDescriptions)
        #expect(descriptions.contains { SpatialVideoTitleDetector.assetFormat(from: $0) == .multiviewHEVC })
        #expect(try await asset.loadTracks(withMediaType: .audio).isEmpty)
        let selector = PlayerEngineSelector()
        let direct = PlayerPlaybackMode.ksPlayerDirect
        #if VPSTUDIO_NATIVE_3D_ROUTE_BASELINE
        #expect(await DownloadNative3DProbe.inspect(file.copy, directory: file.directory) == .native3D)
        #expect(selector.engineOrder(for: file.request.stream, playbackMode: direct) == [.avPlayer])
        #else
        let inspected = await DownloadNative3DProbe.inspectForPlayback(file.copy, directory: file.directory)
        let proof = try #require(inspected.proof)
        #expect(inspected.format == .native3D)
        let launch = try proof.apply(to: file.request)
        #expect(launch.id == file.request.id && launch.initialDownloadedStart == .resume(13.75))
        #expect(launch.playbackScope == .downloadsOnly)
        #expect(launch.availableStreams.first?.requiresVerifiedNative3D == true)
        #expect(selector.engineOrder(for: file.request.stream, playbackMode: direct) == [.ksPlayer])
        // Batch 43: VPStudio Player plays the verified two-view copy in 3D;
        // the saved default goes first and the other player is the fallback.
        #expect(selector.engineOrder(for: launch.stream, playbackMode: direct) == [.ksPlayer, .avPlayer])
        #expect(selector.engineOrder(for: launch.stream, playbackMode: .apple) == [.avPlayer, .ksPlayer])
        #expect(!selector.requiresCustomStereoSurface(for: launch.stream))
        #expect(!selector.supportsNativeBridge(for: launch.stream))
        #expect(selector.admitsAppleExpanded(launch.stream))
        #expect((try await PlaybackStreamURLResolver.resolve(launch.stream)).requiresVerifiedNative3D)
        #expect(AVPlayerEngine.assetOptions(for: launch.stream)?[AVURLAssetReferenceRestrictionsKey] as? NSNumber
            == NSNumber(value: AVAssetReferenceRestrictions.forbidAll.rawValue))
        #endif
    }

    @Test func replacingTheProvedDownloadAtEqualSizeDoesNotOpenIt() async throws {
        let file = try makeStereoDownload(named: "ordinary.mov")
        defer { try? FileManager.default.removeItem(at: file.directory) }
        let url = file.request.stream.streamURL
        #if !VPSTUDIO_NATIVE_3D_ROUTE_BASELINE
        let inspected = await DownloadNative3DProbe.inspectForPlayback(file.copy, directory: file.directory)
        let proof = try #require(inspected.proof)
        let launch = try proof.apply(to: file.request)
        #expect(PlayerStreamURLPolicy.isLaunchable(launch.stream))
        #else
        #expect(await DownloadNative3DProbe.inspect(file.copy, directory: file.directory) == .native3D)
        let launch = file.request
        #endif
        let size = try #require(file.copy.expectedBytes)
        try Data(repeating: 0, count: Int(size)).write(to: url, options: .atomic)
        #expect(DownloadPlaybackPolicy.isAvailable(url, expectedBytes: size))
        #expect(!PlayerStreamURLPolicy.isLaunchable(launch.stream))
        #if !VPSTUDIO_NATIVE_3D_ROUTE_BASELINE
        #expect(throws: DownloadWatchPlaybackError.self) { try proof.apply(to: file.request) }
        #expect(PlayerStreamURLPolicy.isLaunchable(file.request.stream))
        #endif
    }

    #if !VPSTUDIO_NATIVE_3D_ROUTE_BASELINE
    @Test func proofStaysWithTheSelectedLocalDownloadAndIsNotSerialized() async throws {
        let file = try makeStereoDownload(named: "ordinary.mov")
        defer { try? FileManager.default.removeItem(at: file.directory) }
        let inspected = await DownloadNative3DProbe.inspectForPlayback(file.copy, directory: file.directory)
        let proof = try #require(inspected.proof)
        var other = file.request
        other.playbackScope = .standard
        #expect(throws: DownloadWatchPlaybackError.self) { try proof.apply(to: other) }
        other = file.request
        other.stream.managedDownloadID = "another-download"
        #expect(throws: DownloadWatchPlaybackError.self) { try proof.apply(to: other) }

        let launch = try proof.apply(to: file.request)
        let redacted = try JSONDecoder().decode(PlayerSessionRequest.self, from: JSONEncoder().encode(launch))
        #expect(redacted.isTransportRedactedRestoration && !redacted.stream.requiresVerifiedNative3D)
        let restoredStream = try JSONDecoder().decode(StreamInfo.self, from: JSONEncoder().encode(launch.stream))
        #expect(!restoredStream.requiresVerifiedNative3D)
        let moved = launch.stream.withStreamURL(file.directory.appendingPathComponent("other.mov"))
        #expect(!moved.requiresVerifiedNative3D)
    }
    #endif

    private func makeStereoDownload(named name: String) throws
        -> (directory: URL, copy: DownloadNative3DCopy, request: PlayerSessionRequest) {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent("native-3d-route-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            let url = directory.appendingPathComponent(name)
            try fm.copyItem(at: fixture("SpatialFixtureMultiview.mov"), to: url)
            let size = try #require(url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
            let task = row("verified-multiview", url: url, bytes: Int64(size))
            let copy = try #require(DownloadNative3DCopy(task))
            var request = try #require(DownloadPlaybackPolicy.sessionRequest(for: task))
            request.playbackScope = .downloadsOnly
            request.initialDownloadedStart = .resume(13.75)
            request.availableStreams = [request.stream]
            return (directory, copy, request)
        } catch {
            try? fm.removeItem(at: directory)
            throw error
        }
    }

    @Test func checksActualManagedVideoInsteadOfTrustingNamesOrPaths() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("3d-downloads-\(UUID())", isDirectory: true)
        let managed = root.appendingPathComponent("Downloads", isDirectory: true)
        try fm.createDirectory(at: managed, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let stereo = managed.appendingPathComponent("ordinary.mov")
        let mono = managed.appendingPathComponent("Pretending.MV-HEVC.mp4")
        let packed = managed.appendingPathComponent("Packed.mov")
        let outside = root.appendingPathComponent("outside.mov")
        let link = managed.appendingPathComponent("link.mov")
        let broken = managed.appendingPathComponent("broken.mp4")
        try fm.copyItem(at: fixture("SpatialFixtureMultiview.mov"), to: stereo)
        try fm.copyItem(at: fixture("NativeLocalChapteredCaption.mp4"), to: mono)
        try fm.copyItem(at: fixture("SpatialFixtureFlatPacked.mov"), to: packed)
        try fm.copyItem(at: stereo, to: outside)
        try fm.createSymbolicLink(at: link, withDestinationURL: stereo)
        try Data("invalid media".utf8).write(to: broken)

        let results: [(URL, DownloadNative3DProbe)] = [
            (stereo, .native3D), (mono, .other), (packed, .other),
            (outside, .unavailable), (link, .unavailable), (broken, .unavailable)
        ]
        for (url, expected) in results {
            let size = try #require(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
            let copy = try #require(DownloadNative3DCopy(row(url.lastPathComponent, url: url, bytes: Int64(size))))
            #expect(await DownloadNative3DProbe.inspect(copy, directory: managed) == expected)
        }
        let shortClaim = try #require(DownloadNative3DCopy(row("wrong-size", url: stereo, bytes: 8)))
        #expect(await DownloadNative3DProbe.inspect(shortClaim, directory: managed) == .unavailable)
        #expect(DownloadNative3DCopy(row("partial", url: stereo, status: .downloading)) == nil)
    }

    @Test func cachedResultsScopeExactCopiesWithoutBreakingSearchOrPreservingFailures() async throws {
        let workspace = DownloadsBrowseWorkspace()
        let verified = row("verified", url: URL(fileURLWithPath: "/fixture/ordinary.mov"))
        let ordinary = row("mono", url: URL(fileURLWithPath: "/fixture/other.mp4"))
        let failed = row("failed", url: URL(fileURLWithPath: "/fixture/fail.mov"))
        let copies = [verified, ordinary, failed].compactMap(DownloadNative3DCopy.init)
        let inspector = RecordingInspector()
        let collection = workspace.native3D
        workspace.updateWatchSearch("North")
        let priorScope = workspace.watchScope
        workspace.selectNative3D(true)
        #expect(workspace.watchesNative3DOnly && workspace.watchSearch == "North" && workspace.watchScope != priorScope)
        await collection.scan(copies + copies) { await inspector.inspect($0) }
        #expect(collection.snapshot.matches.map(\.id) == ["verified"])
        #expect(collection.snapshot.checked == 3 && collection.snapshot.unavailable == 1)
        let group = DownloadMediaGroup(mediaId: "north", mediaTitle: "North", mediaType: "movie",
                                       posterPath: nil, tasks: [verified, ordinary, failed])
        let allowed = collection.snapshot.matches
        func matches(_ task: DownloadTask) -> Bool { DownloadNative3DCopy(task).map(allowed.contains) == true }
        #expect(DownloadWatchCatalog.readyGroups(in: [group], matching: .init("North"), including: matches)
            .flatMap(\.tasks).map(\.id) == ["verified"])
        #expect(DownloadWatchCatalog.readyGroups(in: [group], matching: .init("Other"), including: matches).isEmpty)
        await collection.scan(copies) { await inspector.inspect($0) }
        #expect(await inspector.reads == ["verified": 1, "mono": 1, "failed": 2])

        var replacement = verified
        replacement.destinationPath = "/fixture/replacement.mov"
        let replacedCopy = try #require(DownloadNative3DCopy(replacement))
        #expect(!matches(replacement))
        await collection.scan([replacedCopy]) { _ in .other }
        #expect(collection.snapshot.matches.isEmpty && collection.snapshot.checked == 1)
        workspace.clearWatchState()
        #expect(!workspace.watchesNative3DOnly && workspace.watchSearch.isEmpty && collection.snapshot.total == 0)
    }

    @Test func supersedingScanWaitsForItsOldPairAndDoesNotPublishStaleAdmissions() async throws {
        let collection = DownloadNative3DCollection()
        let gate = HeldReads()
        let copies = (0..<4).map { row("old-\($0)", url: URL(fileURLWithPath: "/fixture/old-\($0).mov")) }
            .compactMap(DownloadNative3DCopy.init)
        let replacement = try #require(DownloadNative3DCopy(row("new", url: URL(fileURLWithPath: "/fixture/new.mov"))))
        let first = Task { await collection.scan(copies) { await gate.inspect($0) } }
        // Always release the deliberately cancellation-insensitive parser.
        defer { Task { await gate.release() } }
        try await gate.waitForPair()
        collection.invalidate()
        let second = Task { await collection.scan([replacement]) { await gate.inspect($0) } }
        for _ in 0..<10 { await Task.yield() }
        #expect(await gate.reads.count == 2)
        #expect(collection.snapshot.matches.isEmpty)
        await gate.release()
        await first.value
        await second.value
        #expect(await gate.peak == 2)
        #expect(await gate.reads.count == 3)
        #expect(collection.snapshot.matches == [replacement])
    }

    private final class FixtureMarker {}
    private func fixture(_ name: String) -> URL {
        let file = URL(fileURLWithPath: name)
        return Bundle(for: FixtureMarker.self).url(forResource: file.deletingPathExtension().lastPathComponent,
            withExtension: file.pathExtension)
            ?? TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("VPStudioTests/Fixtures/NativeMedia/\(name)")
    }

    private func row(_ id: String, url: URL, bytes: Int64 = 8, status: DownloadStatus = .completed) -> DownloadTask {
        DownloadTask(id: id, mediaId: "north", fileName: url.lastPathComponent, status: status, bytesWritten: bytes,
                     totalBytes: bytes, destinationPath: url.path, mediaTitle: "North", mediaType: "movie")
    }

    private actor RecordingInspector {
        private(set) var reads: [String: Int] = [:]
        func inspect(_ copy: DownloadNative3DCopy) -> DownloadNative3DProbe {
            reads[copy.id, default: 0] += 1
            return switch copy.id {
            case "verified": .native3D
            case "failed": .unavailable
            default: .other
            }
        }
    }

    private actor HeldReads {
        private var held: [CheckedContinuation<Void, Never>] = []
        private var released = false
        private var inFlight = 0
        private(set) var reads: [String] = []
        private(set) var peak = 0

        func inspect(_ copy: DownloadNative3DCopy) async -> DownloadNative3DProbe {
            reads.append(copy.id)
            inFlight += 1
            peak = max(peak, inFlight)
            if !released { await withCheckedContinuation { held.append($0) } }
            inFlight -= 1
            return .native3D
        }

        func waitForPair() async throws {
            for _ in 0..<200 {
                if held.count == 2 { return }
                try await Task.sleep(for: .milliseconds(5))
            }
            throw URLError(.timedOut)
        }

        func release() {
            released = true
            for continuation in held { continuation.resume() }
            held.removeAll()
        }
    }
}
#endif
