import Foundation
import Testing
@testable import VPStudio

@Suite("Sparse Detail cache replies", .serialized)
struct DetailSparseCacheBenchmarks {
    @Test func sparseAvailabilityReportsPreserveTheWholeCatalog() {
        let total = 3_000
        let offsets = (0..<160).map { $0 * 17 }
        let releases = (0..<total).map {
            Fixtures.torrent(hash: String(format: "%040d", $0 + 1), title: "Fixture release \($0)")
        }
        let replies: [PlaybackSourceCacheResults] = offsets.enumerated().map { index, offset in
            let status: CacheStatus = index.isMultiple(of: 4)
                ? .cached(fileId: nil, fileName: nil, fileSize: nil) : .notCached
            return [releases[offset].infoHash: (status, .torBox)]
        }
        // Include the one-time cost of accepting the catalog (and building
        // any indexes), not just the warm reply loop.
        let start = ContinuousClock.now
        var buffer = DetailSourceDiscoveryBuffer()
        buffer.receive(releases, filters: .default)
        let seeded = ContinuousClock.now
        for reply in replies { buffer.applyCache(reply) }
        let finished = ContinuousClock.now
        let ready = buffer.partialRows.filter(\.isInstantPlaybackCandidate)
        #expect(ready.map(\.title) == offsets.enumerated().compactMap { index, offset in
            index.isMultiple(of: 4) ? releases[offset].title : nil
        })
        #expect(buffer.partialRows.filter { $0.cacheAvailability == .notCached }.count == 120)
        #expect(buffer.partialRows.count == total)
        print("DETAIL_SPARSE_BUFFER seeded=\(start.duration(to: seeded)) replies=\(seeded.duration(to: finished)) total=\(start.duration(to: finished))")
    }

    @MainActor
    @Test func noOpReportsKeepTheFinishedPickerInPlace() {
        let releases = (0..<3_000).map {
            Fixtures.torrent(hash: String(format: "%040d", $0 + 1), title: "Fixture release \($0)")
        }
        let reply: PlaybackSourceCacheResults = [releases[2_000].infoHash: (.notCached, .torBox)]
        let start = ContinuousClock.now
        let state = TorrentSearchState()
        state.setSearchResults(releases, initialBatchSize: 24)
        state.updateCacheStatus(reply)
        let visible = state.results
        let seeded = ContinuousClock.now
        for _ in 0..<120 { state.updateCacheStatus(reply) }
        let finished = ContinuousClock.now
        #expect(state.results == visible)
        #expect(state.allResultsSnapshot.count == releases.count)
        #expect(state.allResultsSnapshot.filter { $0.cacheAvailability == .notCached }.map(\.infoHash) == Array(reply.keys))
        print("DETAIL_SPARSE_PICKER seeded=\(start.duration(to: seeded)) replies=\(seeded.duration(to: finished)) total=\(start.duration(to: finished))")
    }
}
