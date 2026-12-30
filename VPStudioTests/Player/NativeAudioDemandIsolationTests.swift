import CryptoKit
import Foundation
import Testing
@testable import VPStudio

@Suite("Native on-demand audio isolation", .serialized)
struct NativeAudioDemandIsolationTests {
    @Test(arguments: [false, true])
    func remoteConvertedAudioBatchesSequentialReadsAndKeepsTheColdRendition(shortRanges: Bool) async throws {
        let file = try fixture("NativeMediaMixedDTSClock.mkv")
        let media = try Data(contentsOf: file)
        let server = try NativeMediaRangeFixtureServer(media: media, maximumResponseBytes: shortRanges ? 64 * 1_024 : nil,
            mediaPath: "/movie", rangeResponseDelay: 0.04)
        defer { server.stop() }
        let stream = StreamInfo(streamURL: try server.start(), quality: .hd1080p, codec: .h265, audio: .unknown,
            source: .unknown, hdr: .sdr, fileName: "Movie.mkv", sizeBytes: Int64(media.count),
            debridService: "test").markingTrustedConfiguredServerURL()
        let remote = try NativeMediaVODSession(stream: stream)
        let local = try NativeMediaVODSession(maximumVideoLookahead: 0) { _ in try NativeMediaFileReader(url: file) }
        defer { remote.stop(); local.stop() }
        let at = 44.75
        _ = try await local.start(preparingSourceTime: at)

        let startedAt = ProcessInfo.processInfo.systemUptime
        _ = try await remote.start(preparingSourceTime: at)
        let startupSeconds = ProcessInfo.processInfo.systemUptime - startedAt
        let initialRequests = server.receivedRequests.count
        let initialBytes = server.responseBodyByteCount

        // This earlier segment was not generated or decoded at startup.
        let audio = NativeMediaVODSession.Resource.segment(track: 1, sequence: 6)
        let beforeAudioSeconds = ProcessInfo.processInfo.systemUptime
        let earlier = try await remote.resource(audio)
        let audioSeconds = ProcessInfo.processInfo.systemUptime - beforeAudioSeconds
        let audioRequests = server.receivedRequests.count - initialRequests
        let audioBytes = server.responseBodyByteCount - initialBytes
        let timing = try NativeFragmentTiming(fragment: earlier)
        let digest = SHA256.hash(data: earlier).map { String(format: "%02x", $0) }.joined()
        print("NATIVE_CONVERTED_AUDIO_RANGE capped=\(shortRanges) sourceBytes=\(media.count) startupRequests=\(initialRequests) startupBytes=\(initialBytes) startupSeconds=\(startupSeconds) seekRequests=\(audioRequests) seekBytes=\(audioBytes) seekSeconds=\(audioSeconds) digest=\(digest)")
        #expect(earlier == (try await local.resource(audio)))
        #expect(timing.sequenceNumber == 7 && timing.sampleCount > 90)
        #expect(abs(Double(timing.decodeTime) / 48_000 - 12.083) < 0.06)
        let bookmarkAudio = NativeMediaVODSession.Resource.segment(track: 1, sequence: 22)
        let localBookmark = try await local.resource(bookmarkAudio)
        let localMaster = try await local.resource(.master)
        #expect(try await remote.resource(bookmarkAudio) == localBookmark)
        #expect(try await remote.resource(.master) == localMaster)
        #expect(remote.snapshot.videoEncodingAttempts == 0)
        let requests = server.receivedRequests
        #expect(requests.allSatisfy { request in
            let lower = request.lowercased()
            return lower.contains("\r\nrange: bytes=") && !lower.contains("\r\nauthorization:")
                && !lower.contains("\r\ncookie:")
        })
        #expect(requests.dropFirst().allSatisfy { $0.lowercased().contains("\r\nif-range:") })
        #expect(requests.count == initialRequests + audioRequests)
        #expect(try await remote.resource(audio) == earlier)
        #expect(server.receivedRequests.count == requests.count)
        #expect(shortRanges == (server.shortenedResponseCount > 0))
        #expect(Double(initialBytes + audioBytes) < 0.45 * Double(media.count))
        // A cold conversion scans large interleaved picture packets even
        // though only one audio variant is being decoded.
        if !shortRanges { #expect((1...24).contains(audioRequests)) }
        await remote.shutdown()
        await local.shutdown()
        #expect(remote.snapshot.activeJobs == 0 && remote.snapshot.sourceCacheBytes == 0)
    }

    @Test func coldPreparationAndPictureDemandDoNotDecodeUnrequestedAudio() async throws {
        let readers = DemandReaders(file: try fixture("NativeMediaMixedAudioClock.mkv"))
        let session = try NativeMediaVODSession(maximumVideoLookahead: 0, readerFactory: { _ in try readers.open() })
        defer { session.stop() }
        _ = try await session.start(preparingSourceTime: 44.75)
        // One inventory reader, three original audio anchors, two copied
        // intervals and three audio renditions at the requested interval.
        let prepared = readers.opened
        #expect(prepared == 9)
        let current = try await session.resource(.segment(track: 3, sequence: 22))
        #expect(try NativeFragmentTiming(fragment: current).sampleCount > 90)
        #expect(readers.opened == prepared)
        let next = try await session.resource(.segment(track: 3, sequence: 23))
        #expect(try NativeFragmentTiming(fragment: next).sequenceNumber == 24)
        #expect(readers.opened == prepared + 1)

        let beforePicture = readers.opened
        let video = try await session.resource(.segment(track: 0, sequence: 6))
        #expect(try NativeFragmentTiming(fragment: video).sampleCount == 48)
        #expect(readers.opened == beforePicture + 1)
        let copiedAAC = try await session.resource(.segment(track: 1, sequence: 6))
        #expect(try NativeFragmentTiming(fragment: copiedAAC).sampleCount > 90)
        #expect(readers.opened == beforePicture + 1)
        print("NATIVE_AUDIO_DEMAND startupReaders=\(prepared) pictureAndCopiedAudioReaders=\(readers.opened - beforePicture)")
        let pictureProgress = session.snapshot.lastGenerationUptime
        for (ordinal, track) in [Int32(4), 2, 3].enumerated() {
            let segment = NativeMediaVODSession.Resource.segment(track: track, sequence: 6)
            let audio = try await session.resource(segment)
            let timing = try NativeFragmentTiming(fragment: audio)
            #expect(timing.sequenceNumber == 7 && timing.sampleCount > 90)
            let sampleRate: Double = track == 4 ? 96_000 : 48_000
            #expect(abs(Double(timing.decodeTime) / sampleRate - 12.083) < 0.06)
            #expect(readers.opened == beforePicture + 2 + ordinal)
            #expect(try await session.resource(segment) == audio)
            #expect(readers.opened == beforePicture + 2 + ordinal)
        }
        #expect(session.snapshot.lastGenerationUptime == pictureProgress)
        await session.shutdown()
        #expect(session.snapshot.activeJobs == 0 && session.snapshot.cacheBytes == 0)
    }

    @Test(arguments: [false, true])
    func anAudioReadDoesNotBlockPictureAndCanBeRetiredIndependently(encodedPicture: Bool) async throws {
        let file = encodedPicture ? "NativeMediaVorbisVP9.webm" : "NativeMediaMP2Stereo44.mkv"
        let readers = DemandReaders(file: try fixture(file))
        let session = try NativeMediaVODSession(maximumVideoLookahead: encodedPicture ? 2 : 0,
            memoryHeadroom: { false }, readerFactory: { _ in try readers.open() })
        defer { session.stop() }
        _ = try await session.start(preparingSourceTime: 4.2)
        let beforeDemand = session.snapshot
        let gate = readers.blockNext()
        let audio = Task { try await session.resource(.segment(track: 1, sequence: 0)) }
        defer { audio.cancel(); gate.cancel() }
        let didEnter = try await gate.waitUntilHoldingRead(timeout: .seconds(5))
        try #require(didEnter)
        // Assert ordering, not encoder speed. The read has its own deadlock
        // deadline; a picture delivered after that deadline must still fail.
        let pictureBytes = try await session.resource(.segment(track: 0, sequence: 0))
        #expect(gate.isHoldingRead && !gate.isCancelled)
        audio.cancel()
        await #expect(throws: (any Error).self) { _ = try await audio.value }
        #expect(gate.isCancelled)
        #expect(try NativeFragmentTiming(fragment: pictureBytes).sampleCount > 30)
        #expect(session.snapshot.videoEncodingAttempts == beforeDemand.videoEncodingAttempts + (encodedPicture ? 1 : 0))

        let audioResource = NativeMediaVODSession.Resource.segment(track: 1, sequence: 0)
        let reopened = readers.opened
        let replacement = try await session.resource(audioResource)
        #expect(try NativeFragmentTiming(fragment: replacement).sampleCount > 30)
        #expect(readers.opened == reopened + 1)
        #expect(try await session.resource(.segment(track: 0, sequence: 0)) == pictureBytes)
        #expect(readers.opened == reopened + 1)

        let shutdownGate = readers.blockNext()
        let outstanding = Task { try await session.resource(.segment(track: 1, sequence: 1)) }
        defer { outstanding.cancel(); shutdownGate.cancel() }
        let reachedShutdownGate = try await shutdownGate.waitUntilHoldingRead(timeout: .seconds(5))
        try #require(reachedShutdownGate)
        await session.shutdown()
        await #expect(throws: (any Error).self) { _ = try await outstanding.value }
        #expect(shutdownGate.isCancelled && session.snapshot.activeJobs == 0)
        #expect(session.snapshot.stopped && session.snapshot.cacheBytes == 0 && session.snapshot.sourceCacheBytes == 0)
    }

    @Test func loopbackDeliversPictureWhileTheClientsOtherRenditionIsStillWaiting() async throws {
        let readers = DemandReaders(file: try fixture("NativeMediaMixedAudioClock.mkv"))
        let session = try NativeMediaVODSession(maximumVideoLookahead: 0, readerFactory: { _ in try readers.open() })
        defer { session.stop() }
        let endpoint = try await session.start(preparingSourceTime: 44.75)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 6
        configuration.timeoutIntervalForResource = 6
        let client = URLSession(configuration: configuration)
        defer { client.invalidateAndCancel() }
        let gate = readers.blockNext()
        defer { gate.cancel() }
        let audioURL = try #require(URL(string: NativeMediaVODSession.Resource.segment(track: 4, sequence: 8).path,
                                       relativeTo: endpoint)?.absoluteURL)
        let audio = Task { try await client.data(from: audioURL) }
        defer { audio.cancel() }
        let didEnter = try await gate.waitUntilHoldingRead(timeout: .seconds(4))
        try #require(didEnter)

        let picture = NativeMediaVODSession.Resource.segment(track: 0, sequence: 8)
        let videoURL = try #require(URL(string: picture.path, relativeTo: endpoint)?.absoluteURL)
        let (bytes, response) = try await client.data(from: videoURL)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(try NativeFragmentTiming(fragment: bytes).sampleCount == 48)
        let transport = try #require(session.transportSnapshot)
        // The audio request owns an active worker, not an entry waiting for
        // HTTP admission. The video connection may still be flushing its EOF.
        #expect(!gate.isCancelled && session.snapshot.activeJobs == 1)
        #expect(transport.acceptedRequests == 2 && transport.pendingRequests == 0)
        print("NATIVE_AUDIO_DEMAND HTTP=200 pictureBytes=\(bytes.count) audioHeld=\(!gate.isCancelled)")
        #expect(try await session.resource(picture) == bytes)

        await session.shutdown()
        if case .success(let result) = await audio.result {
            #expect((result.1 as? HTTPURLResponse)?.statusCode != 200)
        }
        #expect(gate.isCancelled && session.snapshot.activeJobs == 0 && session.snapshot.cacheBytes == 0)
    }

    private func fixture(_ file: String) throws -> URL {
        let path = file as NSString
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let url = Bundle(for: DemandFixture.self).url(forResource: path.deletingPathExtension, withExtension: path.pathExtension)
            ?? root.appendingPathComponent("VPStudioTests/Fixtures/NativeMedia/\(file)")
        try #require(FileManager.default.fileExists(atPath: url.path))
        return url
    }
}

private final class DemandFixture {}

private final class DemandReaders: @unchecked Sendable {
    private let file: URL
    private let lock = NSLock()
    private let pin = NativeMediaFileReader.RepresentationPin()
    private var count = 0
    private var nextGate: DemandReadGate?
    var opened: Int { lock.withLock { count } }

    init(file: URL) { self.file = file }

    func blockNext() -> DemandReadGate {
        lock.withLock {
            precondition(nextGate == nil)
            let gate = DemandReadGate()
            nextGate = gate
            return gate
        }
    }

    func open() throws -> any NativeMediaByteReader {
        let gate = lock.withLock {
            count += 1
            let gate = nextGate
            nextGate = nil
            return gate
        }
        let base = try NativeMediaFileReader(url: file, representationPin: pin)
        if let gate { return BlockedDemandReader(reader: base, gate: gate) }
        return base
    }
}

private final class DemandReadGate: @unchecked Sendable {
    private let condition = NSCondition()
    private var cancelled = false
    private var holdingRead = false
    var isHoldingRead: Bool { condition.lock(); defer { condition.unlock() }; return holdingRead }
    var isCancelled: Bool { condition.lock(); defer { condition.unlock() }; return cancelled }

    func waitUntilHoldingRead(timeout: Duration) async throws -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !isHoldingRead {
            guard !isCancelled, ContinuousClock.now < deadline else { return false }
            try await Task.sleep(for: .milliseconds(10))
        }
        return true
    }

    func waitForCancellation() throws -> Never {
        condition.lock(); defer { condition.unlock() }
        holdingRead = true
        defer { holdingRead = false }
        let deadline = Date().addingTimeInterval(12)
        while !cancelled, condition.wait(until: deadline) {}
        if cancelled { throw CancellationError() }
        throw NativeMediaHTTPRangeReader.Failure.timedOut
    }

    func cancel() {
        condition.lock()
        cancelled = true
        condition.broadcast()
        condition.unlock()
    }
}

private final class BlockedDemandReader: NativeMediaByteReader {
    let reader: NativeMediaFileReader
    let gate: DemandReadGate
    init(reader: NativeMediaFileReader, gate: DemandReadGate) { self.reader = reader; self.gate = gate }
    func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
        try gate.waitForCancellation()
    }
    func seek(to offset: Int64, relativeTo origin: Int32) throws -> Int64 { try reader.seek(to: offset, relativeTo: origin) }
    func size() throws -> Int64 { try reader.size() }
    func cancel() { gate.cancel(); reader.cancel() }
}
