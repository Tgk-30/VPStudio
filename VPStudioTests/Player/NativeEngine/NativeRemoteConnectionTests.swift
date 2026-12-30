import Foundation
import Testing
@testable import VPStudio

/// How VPStudio Player talks to a remote file while it plays. A debrid CDN
/// link allows about one connection and throttles a burst, so playback must
/// keep to one connection at a time and read only a little ahead.
@Suite("VPStudio Player remote connection use", .serialized)
@MainActor
struct NativeRemoteConnectionTests {
    @Test func remoteMatroskaReadsAboutThirtySecondsAheadOverOneConnection() async throws {
        // 6 min, 3 MB; 64 KB ranges make it about 47 requests end to end.
        let body = try Data(contentsOf: try ContainerFixtures.url("NativeSeekSixMinutesSilent.mkv"))
        let server = try NativeMediaMultiFixtureServer(resources: ["/dld/movie": body])
        let origin = try server.start()
        defer { server.stop() }
        let stream = Fixtures.stream(url: origin.appendingPathComponent("dld/movie").absoluteString,
                                     fileName: "Remote.Movie.2013.1080p.mkv").markingTrustedConfiguredServerURL()
        let input = try await Task.detached { try NativeEngineSource.open(stream, networkChunkBytes: 64 * 1_024) }.value
        let player = NativeEnginePlayer(muted: true)
        let view = try ContainerFixtures.mount(player.displayLayer)
        defer { player.close(); view.removeFromSuperview() }
        await player.open(input, autoplay: true)
        #expect(await NativeEngineFixtures.wait(15) { player.state == .playing }, "\(player.diagnostics)")
        try await Task.sleep(for: .seconds(8))
        let requests = server.timedRanges.count
        let summary = "played \(player.currentTime) s, buffered to \(player.bufferedTime) s, \(requests) requests, "
            + "\(server.acceptedConnections) connections, \(server.peakOpenConnections) open at once"
        #expect(player.currentTime > 5, "\(summary)")
        // Without the cap the whole file (about 47 ranges, 6 minutes) is read in the first seconds.
        #expect(player.bufferedTime - player.currentTime <= 40, "reads about 30 s ahead: \(summary)")
        #expect(requests <= 20, "a few ranges, not the whole file: \(summary)")
        #expect(server.peakOpenConnections <= 1, "\(summary)")
    }
}
