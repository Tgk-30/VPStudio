import AVFoundation
import Foundation
import Testing
@testable import VPStudio

@Suite("Responsive native item preparation", .serialized)
@MainActor
struct AVPlayerItemPreparationTests {
    @Test func directConstructionRunsOffMainAndRetainsTheRequestedAsset() async throws {
        let url = URL(fileURLWithPath: "/nonexistent/fixture.mp4")
        let item = try await AVPlayerItemPreparation.makeDirect {
            #expect(!Thread.isMainThread)
            return AVPlayerItem(url: url)
        }
        #expect((item.asset as? AVURLAsset)?.url == url)
    }

    @Test func cancellationDuringConstructionNeverReturnsAPlayableItem() async throws {
        let (entered, signal) = AsyncStream<Bool>.makeStream()
        let release = DispatchSemaphore(value: 0)
        let pending = Task {
            try await AVPlayerItemPreparation.makeDirect {
                signal.yield(!Thread.isMainThread)
                signal.finish()
                _ = release.wait(timeout: .now() + 10)
                return AVPlayerItem(url: URL(fileURLWithPath: "/nonexistent/cancelled-fixture.mp4"))
            }
        }
        var iterator = entered.makeAsyncIterator()
        #expect(await iterator.next() == true)
        pending.cancel()
        release.signal()
        await #expect(throws: CancellationError.self) {
            _ = try await pending.value
        }
    }
}
