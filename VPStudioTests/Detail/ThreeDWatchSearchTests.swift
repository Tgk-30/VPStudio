import Foundation
import Testing
@testable import VPStudio

/// Watch in 3D on the title page, through the real view model and an indexer:
/// the toggle's extra search asks for "<Title> 3D <Year>" once, and the page
/// shows only the 3D copy it found; turning 3D off shows the flat copy again.
@MainActor
@Suite("Watch in 3D finds a 3D copy", .serialized)
struct ThreeDWatchSearchTests {
    /// Answers the IMDb-id search with a flat copy and the "<Title> 3D <Year>"
    /// text search with a side-by-side copy, and records every text it is asked.
    private actor ThreeDIndexer: TorrentIndexer {
        nonisolated let name = "3D fixture"
        let flat: TorrentResult
        let stereo: TorrentResult
        let threeDText: String
        private(set) var asked: [String] = []
        private(set) var idSearches = 0

        init(flat: TorrentResult, stereo: TorrentResult, threeDText: String) {
            self.flat = flat; self.stereo = stereo; self.threeDText = threeDText
        }

        func search(imdbId: String, type: MediaType, season: Int?, episode: Int?) async throws -> [TorrentResult] {
            idSearches += 1
            return [flat]
        }

        func searchByQuery(query: String, type: MediaType) async throws -> [TorrentResult] {
            asked.append(query)
            return query == threeDText ? [stereo] : [flat]
        }
    }

    private func settle(_ condition: () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return await condition()
    }

    @Test func turningOn3DAsksForThe3DTitleOnceAndShowsOnlyThe3DCopy() async throws {
        let flat = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Harbor.2009.1080p.BluRay.x264")
        let stereo = Fixtures.torrent(hash: String(repeating: "b", count: 40), title: "Harbor.2009.3D.HSBS.1080p")
        let movie = PlaybackSourceQuery(imdbID: "tt0499549", type: .movie, season: nil, episode: nil, title: "Harbor", year: 2009)
        let threeDText = ThreeDReleaseSearchPolicy.query(for: movie).text
        #expect(threeDText == "Harbor 3D 2009")
        let indexer = ThreeDIndexer(flat: flat, stereo: stereo, threeDText: threeDText)
        let database = IsolatedAppState.migratedDatabase()
        let app = IsolatedAppState.make(database: database)
        let manager = IndexerManager(database: database, secretStore: TestSecretStore(), indexers: [indexer], hasInitialized: true)
        let model = DetailViewModel(appState: app, indexerManager: manager, downloadManager: StubDownloadManager())
        defer { model.cancelInFlightWork() }
        model.mediaItem = MediaItem(id: "tt0499549", type: .movie, title: "Harbor", year: 2009)

        await model.searchTorrents()
        #expect(model.torrentSearch.results.map(\.infoHash) == [flat.infoHash], "the plain search shows the flat copy")
        let plainAsked = await indexer.asked
        #expect(plainAsked.isEmpty, "the plain search asked a text: \(plainAsked)")

        model.setWatchesIn3D(true)
        let settled = await settle {
            await indexer.asked.contains(threeDText) && !model.isLoadingTorrents && model.threeDVersionCount == 1
        }
        let asked3D = await indexer.asked
        let shown = model.torrentSearch.results.map(\.title)
        try #require(settled, "3D search: asked \(asked3D), count \(model.threeDVersionCount), loading \(model.isLoadingTorrents), shown \(shown)")
        #expect(model.threeDVersionCount == 1)
        #expect(model.torrentSearch.results.map(\.infoHash) == [stereo.infoHash], "\(shown)")
        #expect(asked3D == [threeDText], "the 3D text was asked \(asked3D)")

        model.setWatchesIn3D(false)
        #expect(await settle { model.torrentSearch.results.contains { $0.infoHash == flat.infoHash } },
                "the flat copy is not back: \(model.torrentSearch.results.map(\.title))")
        let askedAfter = await indexer.asked
        #expect(askedAfter == [threeDText], "turning 3D off searched again: \(askedAfter)")
    }
}
