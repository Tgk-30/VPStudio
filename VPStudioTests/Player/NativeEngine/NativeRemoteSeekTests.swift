import Foundation
import Testing
@testable import VPStudio

/// Skips and saved positions on VPStudio Player's network path: a Matroska
/// file with an audio and a subtitle track, read over HTTP byte ranges from a
/// local server (what a debrid CDN link is to the player).
///
/// On the headset a +300 s skip, and every resume at a saved position, ended
/// in "the stream stopped responding". The subtitle preroll discarded video
/// and then let FFmpeg pick the stream to seek by; it picked one whose index
/// only covered what had been played, and read the whole file from the old
/// position to the target. These tests pin where the bytes are read.
@Suite("VPStudio Player skips over HTTP", .serialized)
@MainActor
struct NativeRemoteSeekTests {
    /// 6 min, 160×90 H.264 at about 64 kbps, silent AAC, one subtitle track
    /// (3 MB; tools/native-engine/make-container-fixtures.sh).
    private static let fixture = "NativeSeekSixMinutesSilent.mkv"
    private static let duration = 360.0
    /// Small ranges, so the file spans about 47 requests of 7.6 s each.
    private static let chunk = 64 * 1_024

    @MainActor
    private struct Session {
        let server: NativeMediaMultiFixtureServer
        let player: NativeEnginePlayer
        let view: NativeEngineVideoView
        let size: Int
        func close() { player.close(); view.removeFromSuperview(); server.stop() }

        /// Start offsets of the requests made after request number `count`.
        func offsets(after count: Int) -> [Int64] {
            server.timedRanges.dropFirst(count).compactMap { entry in
                entry.range.split(separator: "=").last?.split(separator: "-").first.flatMap { Int64($0) }
            }
        }

        /// Roughly where a time sits in this near-constant-bitrate file.
        func byte(at time: Double) -> Int64 { Int64(Double(size) * max(0, time) / NativeRemoteSeekTests.duration) }
    }

    private func start(at startTime: Double = 0) async throws -> Session {
        let body = try Data(contentsOf: try ContainerFixtures.url(Self.fixture))
        let server = try NativeMediaMultiFixtureServer(resources: ["/dld/movie": body])
        let origin = try server.start()
        // Extensionless like a debrid CDN link; the provider's file name decides the container.
        let stream = Fixtures.stream(url: origin.appendingPathComponent("dld/movie").absoluteString,
                                     fileName: "Remote.Movie.2013.1080p.mkv").markingTrustedConfiguredServerURL()
        let chunk = Self.chunk
        let input = try await Task.detached { try NativeEngineSource.open(stream, networkChunkBytes: chunk) }.value
        let player = NativeEnginePlayer(muted: true)
        let view = try ContainerFixtures.mount(player.displayLayer)
        await player.open(input, at: startTime, autoplay: true)
        #expect(await NativeEngineFixtures.wait(20) { player.state == .playing && player.currentTime > startTime + 2 },
                "\(player.diagnostics)")
        return Session(server: server, player: player, view: view, size: body.count)
    }

    /// Skips to `target` and waits until playback is 2 s past it. Returns how
    /// long that took (nil if it didn't happen) and the request offsets made meanwhile.
    private func skip(_ s: Session, to target: Double, limit: TimeInterval) async -> (resumedAfter: TimeInterval?, offsets: [Int64]) {
        let requestsBefore = s.server.timedRanges.count
        let began = ProcessInfo.processInfo.systemUptime
        s.player.seek(to: target)
        let resumed = await NativeEngineFixtures.wait(limit) { s.player.state == .playing && s.player.currentTime > target + 2 }
        return (resumed ? ProcessInfo.processInfo.systemUptime - began : nil, s.offsets(after: requestsBefore))
    }

    /// Requests that read the stretch of film between the old position and
    /// the target (30 s of slack before the target covers the subtitle
    /// preroll and the keyframe before it). One straggler from the old
    /// read-ahead is allowed.
    private func readsInBetween(_ offsets: [Int64], from oldEdge: Int64, target: Double, in s: Session) -> [Int64] {
        let lower = oldEdge + Int64(Self.chunk), upper = s.byte(at: target - 30) - Int64(Self.chunk)
        guard upper > lower else { return [] }
        return offsets.filter { $0 > lower && $0 < upper }
    }

    @Test func aLongSkipReadsAtItsTargetNotEverythingBeforeIt() async throws {
        let s = try await start(); defer { s.close() }
        let oldEdge = s.byte(at: s.player.bufferedTime)
        let target = s.player.currentTime + 300
        let result = await skip(s, to: target, limit: 15)
        #expect(result.resumedAfter != nil, "\(s.player.diagnostics)")
        let between = readsInBetween(result.offsets, from: oldEdge, target: target, in: s)
        #expect(between.count <= 1, "read \(between.count) ranges between the old position and the target: \(result.offsets)")
        #expect(result.offsets.count <= 20, "\(result.offsets.count) requests for one skip: \(result.offsets)")
    }

    @Test func aSkipFromLaterInTheFilmReadsAtItsTargetToo() async throws {
        // A different starting point: the distance isn't special, nor is one spot in the file.
        let s = try await start(at: 40); defer { s.close() }
        let oldEdge = s.byte(at: s.player.bufferedTime)
        let target = s.player.currentTime + 250
        let result = await skip(s, to: target, limit: 15)
        #expect(result.resumedAfter != nil, "\(s.player.diagnostics)")
        let between = readsInBetween(result.offsets, from: oldEdge, target: target, in: s)
        #expect(between.count <= 1, "read \(between.count) ranges in between: \(result.offsets)")
    }

    @Test func resumingAtASavedPositionReadsThereNotFromTheStart() async throws {
        // Resume, Jump to Time and a reconnect all open the file at a position.
        let s = try await start(at: 300); defer { s.close() }
        #expect(s.player.currentTime > 300)
        let between = readsInBetween(s.offsets(after: 0), from: 0, target: 300, in: s)
        #expect(between.count <= 1, "opening at 300 s read \(between.count) ranges before it: \(s.offsets(after: 0))")
    }

    @Test func aLongSkipOnASlowServerStillResumes() async throws {
        // One second to the first byte of every request. Reading the film in
        // between took longer than the engine's 25 s no-progress limit.
        let s = try await start(); defer { s.close() }
        s.server.setResponseDelay(1)
        let result = await skip(s, to: s.player.currentTime + 300, limit: 24)
        #expect(result.resumedAfter != nil, "state \(s.player.state); requests \(result.offsets)")
    }

    @Test func aPausedSkipLandsAndPlaysOnResume() async throws {
        let s = try await start(); defer { s.close() }
        s.server.setResponseDelay(0.3)
        s.player.pause()
        #expect(await NativeEngineFixtures.wait(3) { s.player.state == .paused })
        let before = s.player.videoRenderer.displayedPixelBuffer()
        let target = s.player.currentTime + 120
        s.player.seek(to: target)
        #expect(await NativeEngineFixtures.wait(15) {
            guard s.player.state == .paused, let now = s.player.videoRenderer.displayedPixelBuffer() else { return false }
            return DisplayedPictureProbe.changed(from: before, to: now)
        }, "the paused skip shows its target picture: \(s.player.diagnostics)")
        #expect(abs(s.player.currentTime - target) < 1)
        s.player.play()
        #expect(await NativeEngineFixtures.wait(10) { s.player.state == .playing && s.player.currentTime > target + 2 },
                "Resume plays on from the target: \(s.player.diagnostics)")
    }

    @Test func aShortSkipInsideTheBufferIsImmediate() async throws {
        let s = try await start(); defer { s.close() }
        let target = s.player.currentTime + 10
        try #require(s.player.bufferedTime > target + 1, "the buffer already covers the skip")
        let result = await skip(s, to: target, limit: 6)
        #expect(result.resumedAfter != nil, "\(s.player.diagnostics)")
    }

    @Test func aServerThatStopsAnsweringFailsTheSkipInsteadOfHangingForever() async throws {
        let s = try await start(); defer { s.close() }
        s.player.noProgressTimeout = 4
        s.server.setStall(fromRequest: s.server.timedRanges.count + 1, seconds: 30)
        s.player.seek(to: s.player.currentTime + 300)
        #expect(await NativeEngineFixtures.wait(12) { if case .failed = s.player.state { true } else { false } },
                "state \(s.player.state)")
    }
}
