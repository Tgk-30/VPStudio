import AVFoundation
import Foundation
import Testing
@testable import VPStudio

@Suite("Pinned ISO asset source", .timeLimit(.minutes(1)))
struct NativeISOAssetSourceTests {
    @Test(arguments: ["ForegroundResumeSilent", "NativeMediaISOChapterTrackVideoOnly"])
    func noAuthoredCaptionExitsBeforeTheSampleWalk(_ name: String) async throws {
        let url = try fixture(name)
        let reader = try ISOAssetTestReader(url: url)
        let source = try NativeISOAssetSource(reader: reader)
        // One sample is insufficient for either fixture. This distinguishes
        // a metadata-only exit from inspecting video samples then falling back.
        await #expect(throws: NativeISOSampleCatalog.Failure.noProgressiveCaptionTrack) {
            _ = try await source.readCatalog(maximumSamples: 1, requiresProgressiveCaptionTrack: true)
        }
        #expect(reader.readCount > 0 && reader.cancelCount == 1)
        #expect(source.snapshot.stopped && source.snapshot.activeRequests == 0)
        let general = try NativeISOAssetSource(reader: ISOAssetTestReader(url: url))
        await #expect(throws: NativeISOSampleCatalog.Failure.limitExceeded) {
            _ = try await general.readCatalog(maximumSamples: 1)
        }
    }

    @Test func realCaptionBesideChapterTrackUsesTheFullCatalog() async throws {
        let url = try fixture("NativeLocalChapteredCaption")
        let source = try NativeISOAssetSource(reader: ISOAssetTestReader(url: url))
        let catalog = try await source.readCatalog(requiresProgressiveCaptionTrack: true)
        #expect(catalog.chapterTrackIDs.count == 1)
        #expect(NativeMediaVODSession.hasProgressiveCaptionInventory(catalog))
        #expect(catalog.tracks.count == 2)
        #expect(catalog.tracks.reduce(0) { $0 + $1.samples.count } > 1_400)

        let limited = try NativeISOAssetSource(reader: ISOAssetTestReader(url: url))
        await #expect(throws: NativeISOSampleCatalog.Failure.limitExceeded) {
            _ = try await limited.readCatalog(maximumSamples: 1, requiresProgressiveCaptionTrack: true)
        }
    }

    @Test func actualResourceLoaderPreservesTheCompleteLocalCatalogAndClosesItsReaderOnce() async throws {
        let url = try fixture()
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true,
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue])
        let expected = try await NativeISOSampleCatalog.read(asset: asset, sourceLength: Int64(Data(contentsOf: url).count))
        let reader = try ISOAssetTestReader(url: url)
        let source = try NativeISOAssetSource(reader: reader)
        let actual = try await source.readCatalog()
        #expect(actual.duration == expected.duration)
        #expect(actual.sourceLength == expected.sourceLength)
        #expect(actual.tracks.count == expected.tracks.count)
        for (lhs, rhs) in zip(actual.tracks, expected.tracks) {
            #expect(lhs.id == rhs.id && lhs.mediaType == rhs.mediaType && lhs.timeScale == rhs.timeScale)
            #expect(lhs.samples == rhs.samples)
            #expect(lhs.formats == rhs.formats)
            #expect(lhs.edits.count == rhs.edits.count)
            for (left, right) in zip(lhs.edits, rhs.edits) {
                #expect(left.source == right.source && left.target == right.target)
            }
        }
        #expect(reader.readCount > 0 && reader.mainThreadCalls == 0 && reader.cancelCount == 1)
        #expect(source.snapshot.requests > 0 && source.snapshot.deliveredBytes > 0)
        #expect(source.snapshot.activeRequests == 0 && source.snapshot.stopped)
        source.cancel()
        source.cancel()
        #expect(reader.cancelCount == 1)
        do {
            _ = try await source.readCatalog()
            Issue.record("One-shot source was reused")
        } catch NativeISOAssetSource.Failure.alreadyStarted {}
    }

    @Test func actualHTTPRangeReaderSuppliesTheAssetWithoutGivingAVFoundationTheRemoteURL() async throws {
        let url = try fixture()
        let server = try NativeMediaRangeFixtureServer(media: Data(contentsOf: url))
        defer { server.stop() }
        let endpoint = try server.start()
        let stream = Fixtures.stream(url: endpoint.absoluteString, fileName: "native.HEVC.mp4").markingTrustedConfiguredServerURL()
        let pin = NativeMediaHTTPRangeReader.RepresentationPin()
        let reader = try NativeMediaHTTPRangeReader(stream: stream, chunkBytes: 1_024, representationPin: pin)
        let source = try NativeISOAssetSource(reader: reader)
        let catalog = try await source.readCatalog()
        #expect(catalog.tracks.count == 5)
        #expect(source.snapshot.activeRequests == 0 && source.snapshot.stopped)
        #expect(server.connectionCount == 1 && !server.receivedRequests.isEmpty)
        #expect(server.receivedRequests.allSatisfy { $0.contains("Range: bytes=") && $0.contains("Accept-Encoding: identity") })
    }

    @Test func deliveryLimitFailsInsteadOfReturningAPartialIndex() async throws {
        let reader = try ISOAssetTestReader(url: fixture())
        let source = try NativeISOAssetSource(reader: reader, maximumDeliveryBytes: 1)
        do {
            _ = try await source.readCatalog()
            Issue.record("Partial index returned after delivery budget exhaustion")
        } catch NativeISOAssetSource.Failure.deliveryLimit {}
        #expect(source.snapshot.deliveredBytes <= 1 && source.snapshot.activeRequests == 0)
        #expect(reader.cancelCount == 1)
    }

    @Test func representationFailureRemainsTheActualSourceFailure() async throws {
        let reader = try ISOAssetTestReader(url: fixture(), readError: NativeMediaHTTPRangeReader.Failure.changedRepresentation)
        let source = try NativeISOAssetSource(reader: reader)
        do {
            _ = try await source.readCatalog()
            Issue.record("Changed source unexpectedly indexed")
        } catch NativeMediaHTTPRangeReader.Failure.changedRepresentation {}
        #expect(reader.cancelCount == 1 && source.snapshot.activeRequests == 0)
    }

    @Test func cancellingAnActualPendingResourceReadInterruptsAndDrainsIt() async throws {
        let reader = try ISOAssetTestReader(url: fixture(), holdRead: true)
        let source = try NativeISOAssetSource(reader: reader)
        let task = Task { try await source.readCatalog() }
        try await waitForRead(reader)
        task.cancel()
        do {
            _ = try await task.value
            Issue.record("Canceled metadata read returned")
        } catch is CancellationError {}
        #expect(reader.cancelCount == 1 && source.snapshot.activeRequests == 0 && source.snapshot.stopped)
    }

    @Test func aSecondReadCannotCancelTheFirstActiveRead() async throws {
        let reader = try ISOAssetTestReader(url: fixture(), holdRead: true)
        let source = try NativeISOAssetSource(reader: reader)
        let first = Task { try await source.readCatalog() }
        try await waitForRead(reader)
        do {
            _ = try await source.readCatalog()
            Issue.record("Concurrent source read accepted")
        } catch NativeISOAssetSource.Failure.alreadyStarted {}
        #expect(reader.cancelCount == 0)
        first.cancel()
        do { _ = try await first.value; Issue.record("Canceled first read returned") }
        catch is CancellationError {}
        #expect(reader.cancelCount == 1 && source.snapshot.activeRequests == 0)
    }

    @Test func explicitSourceCancellationDrainsWithoutCancellingTheCallerTask() async throws {
        let reader = try ISOAssetTestReader(url: fixture(), holdRead: true)
        let source = try NativeISOAssetSource(reader: reader)
        let task = Task { try await source.readCatalog() }
        try await waitForRead(reader)
        source.cancel()
        do { _ = try await task.value; Issue.record("Explicitly stopped source returned") }
        catch NativeISOAssetSource.Failure.stopped {}
        #expect(!task.isCancelled && reader.cancelCount == 1 && source.snapshot.activeRequests == 0)
    }

    @Test @MainActor func preStartCancellationDoesNotReadTheSource() async throws {
        let reader = try ISOAssetTestReader(url: fixture())
        let source = try NativeISOAssetSource(reader: reader)
        let task = Task { @MainActor in try await source.readCatalog() }
        task.cancel()
        do { _ = try await task.value; Issue.record("Pre-canceled source returned") }
        catch is CancellationError {}
        #expect(reader.readCount == 0 && reader.cancelCount == 1 && source.snapshot.activeRequests == 0)
    }

    @Test(arguments: [Int64(0), -1])
    func invalidSourceLengthsFailBeforeLoadingAnyAssetBytes(_ length: Int64) async throws {
        let reader = try ISOAssetTestReader(url: fixture(), reportedLength: length)
        let source = try NativeISOAssetSource(reader: reader)
        do { _ = try await source.readCatalog(); Issue.record("Invalid source length accepted") }
        catch NativeISOAssetSource.Failure.invalidLength {}
        #expect(reader.readCount == 0 && reader.cancelCount == 1 && source.snapshot.requests == 0)
    }

    @Test(arguments: [0, -1, 1_000_001])
    func invalidSampleBudgetsDoNotStartTheAsset(_ budget: Int) async throws {
        let reader = try ISOAssetTestReader(url: fixture())
        let source = try NativeISOAssetSource(reader: reader)
        do { _ = try await source.readCatalog(maximumSamples: budget); Issue.record("Invalid sample budget accepted") }
        catch NativeISOSampleCatalog.Failure.limitExceeded {}
        #expect(reader.readCount == 0 && reader.cancelCount == 0 && source.snapshot.requests == 0)
        source.cancel()
        #expect(reader.cancelCount == 1)
    }

    @Test(arguments: [0, -1, 64 * 1_024 * 1_024 + 1])
    func invalidDeliveryBudgetsDoNotTakeReaderOwnership(_ budget: Int) throws {
        let reader = try ISOAssetTestReader(url: fixture())
        #expect(throws: NativeISOAssetSource.Failure.invalidConfiguration) {
            try NativeISOAssetSource(reader: reader, maximumDeliveryBytes: budget)
        }
        #expect(reader.readCount == 0 && reader.cancelCount == 0)
    }

    private func fixture(_ name: String = "NativeMediaRange") throws -> URL {
        try #require(Bundle(for: ISOAssetSourceBundleMarker.self).url(forResource: name, withExtension: "mp4"))
    }

    private func waitForRead(_ reader: ISOAssetTestReader) async throws {
        for _ in 0..<150 {
            if reader.waiting { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        reader.releaseHold()
        Issue.record("Actual AVFoundation resource read did not begin")
        throw ISOAssetTestReader.Failure.holdExpired
    }
}

private final class ISOAssetSourceBundleMarker: NSObject {}

private final class ISOAssetTestReader: NativeMediaByteReader, @unchecked Sendable {
    enum Failure: Error { case holdExpired }
    private let base: NativeMediaFileReader
    private let lock = NSLock()
    private let hold = NSCondition()
    private let holdRead: Bool
    private let readError: Error?
    private let reportedLength: Int64?
    private var reads = 0, cancels = 0, mainCalls = 0
    private var didWait = false, released = false
    var readCount: Int { lock.withLock { reads } }
    var cancelCount: Int { lock.withLock { cancels } }
    var mainThreadCalls: Int { lock.withLock { mainCalls } }
    var waiting: Bool { hold.withLock { didWait } }

    init(url: URL, holdRead: Bool = false, readError: Error? = nil, reportedLength: Int64? = nil) throws {
        base = try NativeMediaFileReader(url: url)
        self.holdRead = holdRead
        self.readError = readError
        self.reportedLength = reportedLength
    }

    func size() throws -> Int64 {
        lock.withLock { if Thread.isMainThread { mainCalls += 1 } }
        if let reportedLength { return reportedLength }
        return try base.size()
    }

    func seek(to offset: Int64, relativeTo origin: Int32) throws -> Int64 {
        lock.withLock { if Thread.isMainThread { mainCalls += 1 } }
        return try base.seek(to: offset, relativeTo: origin)
    }

    func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
        lock.withLock { reads += 1; if Thread.isMainThread { mainCalls += 1 } }
        if let readError { throw readError }
        if holdRead {
            hold.lock()
            didWait = true
            let deadline = Date().addingTimeInterval(5)
            while !released && hold.wait(until: deadline) {}
            let didRelease = released
            hold.unlock()
            if !didRelease { throw Failure.holdExpired }
        }
        return try base.read(into: buffer, count: count)
    }

    func releaseHold() { hold.withLock { released = true; hold.broadcast() } }

    func cancel() {
        lock.withLock { cancels += 1 }
        base.cancel()
        releaseHold()
    }
}
