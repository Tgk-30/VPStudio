import CoreMedia
import Foundation
import Libavcodec
import Libavformat
import Testing
@testable import VPStudio

/// No transport, playback or audio output. A separate cursor per open or
/// preview, and a shared observation log which does not retain the lease.
private final class BoundReadLog: @unchecked Sendable {
    let condition = NSCondition()
    private var starts: [Int] = []
    private var readers = 0
    private var closed = 0
    private var cancellations = 0
    private var releases = 0
    var offsets: [Int] { condition.withLock { starts } }
    var cursorCount: Int { condition.withLock { readers } }
    var closedCount: Int { condition.withLock { closed } }
    var cancelCount: Int { condition.withLock { cancellations } }
    var releaseCount: Int { condition.withLock { releases } }
    func open() { condition.withLock { readers += 1 } }
    func close() { condition.withLock { closed += 1 } }
    func release() { condition.withLock { releases += 1 } }
    func noteRead(_ cursor: Int) { starts.append(cursor) } // under condition
    func noteCancel() { cancellations += 1; condition.broadcast() } // under condition
}

private final class BoundFixture: NativeSourceInput {
    let data: Data
    let log: BoundReadLog
    let issue: NativeSourceFailure?
    let hold: Bool

    init(_ data: Data = Data(), log: BoundReadLog = BoundReadLog(), issue: NativeSourceFailure? = nil, hold: Bool = false) {
        self.data = data
        self.log = log
        self.issue = issue
        self.hold = hold
    }

    deinit { log.release() }

    func makeReader() throws -> any NativeMediaByteReader {
        log.open()
        return Cursor(data, log: log, issue: issue, hold: hold)
    }

    private final class Cursor: NativeMediaByteReader, @unchecked Sendable {
        let data: Data
        let log: BoundReadLog
        let issue: NativeSourceFailure?
        let hold: Bool
        var offset = 0
        var cancelled = false

        init(_ data: Data, log: BoundReadLog, issue: NativeSourceFailure?, hold: Bool) {
            self.data = data
            self.log = log
            self.issue = issue
            self.hold = hold
        }

        deinit { log.close() }

        func cancel() {
            log.condition.withLock {
                if !cancelled { cancelled = true; log.noteCancel() }
            }
        }

        func size() throws -> Int64 { Int64(data.count) }

        func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
            try log.condition.withLock {
                log.noteRead(offset)
                let deadline = Date().addingTimeInterval(8)
                while hold && !cancelled && log.condition.wait(until: deadline) {}
                if cancelled { throw NativeSourceFailure.cancelled }
                if hold { throw NativeSourceFailure.timedOut }
                if let issue { throw issue }
                let amount = min(count, data.count - offset)
                if amount > 0 { data.copyBytes(to: buffer, from: offset..<(offset + amount)) }
                offset += amount
                return amount
            }
        }

        func seek(to distance: Int64, relativeTo origin: Int32) throws -> Int64 {
            let base = origin == SEEK_CUR ? offset : origin == SEEK_END ? data.count : 0
            let target = Int64(base).addingReportingOverflow(distance)
            guard !target.overflow, (0...Int64(data.count)).contains(target.partialValue) else {
                throw NativeSourceFailure.invalidSeek
            }
            offset = Int(target.partialValue)
            return target.partialValue
        }
    }
}

private final class BoundURLTrap: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var requests = 0
    static var count: Int { lock.withLock { requests } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.withLock { Self.requests += 1 }
        client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
    }
    override func stopLoading() {}
}

@MainActor
@Suite("Native bound source input", .serialized)
struct NativeEngineSourceInputTests {
    private func stream(_ source: BoundFixture, name: String = "Film.mkv") -> StreamInfo {
        let url = URL(string: "https://\(UUID().uuidString).invalid/asset")!
        return StreamInfo(streamURL: url, quality: .hd720p, codec: .h264, audio: .unknown, source: .unknown,
                          hdr: .sdr, fileName: name, sizeBytes: Int64(source.data.count), debridService: "share")
            .withSourceInput(source)
    }

    @Test func exactLiveBindingOnly() throws {
        let source = BoundFixture()
        let original = stream(source)
        let restored = try JSONDecoder().decode(StreamInfo.self, from: JSONEncoder().encode(original))
        #expect(original == restored && Set([original, restored]).count == 1)
        #expect(restored.sourceInput == nil)
        #expect(!PlayerStreamURLPolicy.isLaunchable(restored))
        #expect(!original.matchesPlaybackRequest(restored))
        var changed = original
        changed.fileName = "Other.mkv"
        changed.fileName = original.fileName
        #expect(changed.sourceInput == nil)
        changed = original
        changed.sizeBytes = 1
        #expect(changed.sourceInput == nil)
        #expect(original.withStreamURL(original.streamURL.appendingPathComponent("other")).sourceInput == nil)
        #expect(original.withRequestHeaders(["Accept": "video/*"]).sourceInput == nil)
        #expect(original.sourceInput === source)
    }

    @Test func offlineAdmissionAndResumeBelongToTheSameLease() throws {
        let bound = stream(BoundFixture())
        let plain = try JSONDecoder().decode(StreamInfo.self, from: JSONEncoder().encode(bound))
        #expect(EmbeddedPlaybackAdmission.allowsOpen(bound, mode: .offline))
        #expect(!EmbeddedPlaybackAdmission.allowsOpen(plain, mode: .offline))
        #expect(EmbeddedPlaybackAdmission.allowsOpen(bound, mode: .fullLocal))
        #expect(EmbeddedPlaybackAdmission.allowsOpen(plain, mode: .fullLocal)
                == NetworkModePolicy.allowsPlayback(of: plain.streamURL, mode: .fullLocal))
        #expect(!PlaybackSessionScope.downloadsOnly.admits(plain))
        #expect(PlaybackSessionScope.downloadsOnly.admits(bound))
        #expect(!PlaybackSessionScope.downloadsOnly.allowsOnlineFeatures)
        var request = PlayerSessionRequest(stream: bound, mediaTitle: "Film", mediaId: "fixture")
        request.initialDownloadedStart = .offerResume(time: 45, duration: 180)
        #expect(request.downloadedStart(for: bound, episodeID: nil) == nil)
        request.playbackScope = .downloadsOnly
        #expect(request.downloadedStart(for: bound, episodeID: nil) == .offerResume(time: 45, duration: 180))
        let other = bound.withSourceInput(BoundFixture())
        #expect(request.downloadedStart(for: other, episodeID: nil) == nil)
        #expect(request.downloadedStart(for: plain, episodeID: nil) == nil)
    }

    @Test func directOnlyWithoutProviderPreflight() async throws {
        let bound = stream(BoundFixture())
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [BoundURLTrap.self]
        let before = BoundURLTrap.count
        let resolved = try await PlaybackStreamURLResolver.resolve(bound, configuration: config, lookup: { _ in
            Issue.record("The placeholder reached DNS")
            return []
        })
        #expect(resolved.sourceInput === bound.sourceInput)
        #expect(!PlayerStreamURLPolicy.permitsResolvedDestination(bound))
        #expect(PlayerEngineSelector().engineOrder(for: bound, playbackMode: .apple) == [.ksPlayer])
        #expect(PlayerEngineSelector().engineOrder(for: bound, strategy: .adaptive) == [.ksPlayer])
        #expect(!AVPlayerEngine().canHandle(stream: bound))
        #expect(!NativeMediaVODSession.canAttempt(bound))
        #expect(!ExternalPlayerRouting.supportsURLOnlyHandoff(bound))
        #expect(PlayerStreamLinkRecovery.refreshPlan(for: bound, priorAttempts: 0) == nil)
        let engine = KSPlayerEngine(resolveStream: { _ in throw NativeSourceFailure.blocked })
        let prepared = try await engine.prepare(stream: bound)
        defer { prepared.playbackSession?.shutdown() }
        #expect(prepared.playbackRequest?.stream.sourceInput === bound.sourceInput)
        #expect(BoundURLTrap.count == before)
    }

    @Test func sniffIndexedSkipAndPreviewNeverLoadThePlaceholder() async throws {
        // Demux and inspect only. No audio is ever sent to a renderer.
        let data = try Data(contentsOf: NativeEngineFixtures.url("NativeSeekSixMinutesSilent.mkv"))
        let source = BoundFixture(data)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [BoundURLTrap.self]
        let before = BoundURLTrap.count
        let input = try await NativeEngineSource.openTask(stream(source, name: "Unnamed"), configuration: config).value
        defer { input.close() }
        #expect(input.readsFromNetwork && input.readsNetwork)
        #expect(source.log.cursorCount == 2)
        let marker = source.log.offsets.count
        try await Task.detached {
            try input.withContext { context in
                // Invalid offsets are recoverable, just as on a file reader.
                guard let io = context.pointee.pb, let seek = io.pointee.seek else { throw NativeSourceFailure.blocked }
                let invalid = seek(io.pointee.opaque, -1, SEEK_SET)
                #expect(invalid == -Int64(EINVAL))
                let found = input.boundedIndexSearch {
                    NativeEnginePipeline.seekByVideoIndex(context, video: 0, to: 300, flags: AVSEEK_FLAG_BACKWARD) >= 0
                }
                guard found else { throw NativeSourceFailure.invalidSeek }
                var owned = av_packet_alloc()
                defer { av_packet_free(&owned) }
                guard let packet = owned, av_read_frame(context, packet) >= 0 else { throw NativeSourceFailure.unreachable }
            }
        }.value
        let offsets = source.log.offsets.dropFirst(marker)
        #expect(offsets.contains { $0 > data.count * 3 / 4 })
        #expect(!offsets.contains { $0 > data.count / 4 && $0 < data.count / 2 })
        let preview = PlayerSeekPreviewInput(bound: stream(source))
        let image = await preview.provider.frame(at: 60)
        #expect(image != nil)
        #expect(source.log.cursorCount == 3)
        #expect(BoundURLTrap.count == before)
    }

    @Test func errorsStayOnTheSourceWithoutRetries() async throws {
        let issues: [NativeSourceFailure] = [.authentication, .notFound, .unreachable, .timedOut, .rangeUnsupported,
                                             .changed, .invalidSeek, .cancelled, .blocked, .sourceRemoved]
        for issue in issues {
            let source = BoundFixture(Data(count: 128), issue: issue)
            let bound = stream(source)
            do {
                let input = try await NativeEngineSource.openTask(bound).value
                input.close()
                Issue.record("An input that always fails opened")
            } catch {
                if issue == .cancelled { #expect(error as? NativeMediaInput.Failure == .cancelled) }
                else { #expect(error as? NativeSourceFailure == issue) }
            }
            let reason = NativeEngineFallback.classify(issue)
            #expect(!NativeEngineFallback.allowsHandOver(reason))
            #expect(!reason.isTemporary)
            #expect(issue.localizedDescription.count > 10)
            #expect(source.log.cursorCount == 1)
        }
        let cancelled = BoundFixture(Data(count: 128), issue: .cancelled)
        do {
            let input = try await NativeEngineSource.openTask(stream(cancelled, name: "Unknown")).value
            input.close()
            Issue.record("A cancelled probe opened")
        } catch { #expect(error as? NativeMediaInput.Failure == .cancelled) }
        #expect(cancelled.log.cursorCount == 1)

        let playlist = BoundFixture()
        do {
            let input = try await NativeEngineSource.openTask(stream(playlist, name: "Playlist.m3u8")).value
            input.close()
            Issue.record("A bound file cannot authorize playlist children")
        } catch { #expect(error as? NativeSourceFailure == .blocked) }
        #expect(playlist.log.cursorCount == 0)
    }

    @Test func replacementAndCloseInterruptHeldReadsAndReleaseBothLeases() async throws {
        let a = BoundReadLog(), b = BoundReadLog()
        let session = VPPlaybackSession(muted: true)
        defer { session.shutdown() }
        session.prepare(.init(stream: stream(BoundFixture(log: a, hold: true))))
        let started = await NativeEngineFixtures.wait(3) { !a.offsets.isEmpty }
        try #require(started)
        session.prepare(.init(stream: stream(BoundFixture(log: b, hold: true))))
        let replaced = await NativeEngineFixtures.wait(2) {
            a.cancelCount == 1 && a.closedCount == 1 && a.releaseCount == 1 && !b.offsets.isEmpty
        }
        #expect(replaced)
        session.close()
        let closed = await NativeEngineFixtures.wait(2) {
            b.cancelCount == 1 && b.closedCount == 1 && b.releaseCount == 1
        }
        #expect(closed)
    }

    @Test func closeReleasesAnOpenedLeaseEvenWhileTheInputIsRetained() async throws {
        let data = try Data(contentsOf: NativeEngineFixtures.url("NativeSeekSixMinutesSilent.mkv"))
        let log = BoundReadLog()
        let input = try await NativeEngineSource.openTask(stream(BoundFixture(data, log: log))).value
        #expect(log.releaseCount == 0)
        input.close()
        let closed = await NativeEngineFixtures.wait(3) {
            input.hasReleasedContext && log.closedCount == 1 && log.releaseCount == 1
        }
        #expect(closed)
    }
}
