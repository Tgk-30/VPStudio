import Foundation
import Testing
@testable import VPStudio

@Suite("Episode checkpoint identity across catalogs")
struct EpisodeResumeIdentityTests {
    private let series = "series-omdb-tt11280740"
    private let otherSeries = "series-omdb-tt1184444"
    private let opaqueE4 = "episode-omdb-tt7778889"
    private let taggedE4 = "series-omdb-tt11280740-s2e4"

    @Test func realPlaybackPersistsOpaqueEpisodeProofWithoutASeededCatalog() async throws {
        let db = try await database()
        let played = episode(id: opaqueE4, number: 4)
        let saved = history(id: "checkpoint", episode: opaqueE4, seconds: 18, order: 1)
        try await db.saveWatchHistory(saved,
            catalogEpisode: PlayerEpisodeDetails(played).catalogEpisode(mediaID: series))
        let cached = try await db.cachedEpisodesForWatchHistory([saved])
        #expect(cached[saved.id]?.episodeNumber == 4)

        let result = try await db.fetchEpisodePlaybackStates(mediaId: series, episodeIDs: [taggedE4, "s02e04", "s2e40", "s3e4"])
        #expect(result[taggedE4]?.progress == 18)
        #expect(result["s02e04"]?.episodeId == opaqueE4)
        #expect(result["s2e40"] == nil && result["s3e4"] == nil)
    }

    @Test func currentOpaqueEpisodeUsesTaggedCheckpointInOtherDirectionWithoutCachingTheSeason() async throws {
        let db = try await database()
        let prior = history(id: "provider-one", episode: "42-s02e04", seconds: 75, order: 1)
        try await db.saveWatchHistory(prior)
        let shelf = [episode(id: opaqueE4, number: 4)]
        let state = try await db.fetchEpisodePlaybackStates(mediaId: series, episodeIDs: [opaqueE4], catalogEpisodes: shelf)
        #expect(state[opaqueE4]?.id == prior.id)
        #expect(try await db.fetchEpisodes(mediaId: series, season: 2).isEmpty)

        let sameEpisodeNumberInAnotherShow = [episode(id: opaqueE4, number: 4, media: otherSeries)]
        let rejected = try await db.fetchEpisodePlaybackStates(mediaId: series, episodeIDs: [opaqueE4],
            catalogEpisodes: sameEpisodeNumberInAnotherShow)
        #expect(rejected.isEmpty)
    }

    @Test func advancingOrFinishingReplacementSourceConsolidatesOnlyMatchingUnfinishedRows() async throws {
        let db = try await database()
        let opaque = episode(id: opaqueE4, number: 4)
        try await db.saveWatchHistory(history(id: "old", episode: opaqueE4, seconds: 18, order: 1), catalogEpisode: opaque)
        let past = history(id: "older-watch", episode: opaqueE4, seconds: 100, order: 0, completed: true)
        let sibling = history(id: "sibling", episode: "s2e5", seconds: 26, order: 2)
        let other = history(id: "another-show", episode: "s2e4", seconds: 39, order: 2, media: otherSeries)
        for row in [past, sibling, other] { try await db.saveWatchHistory(row) }
        let newEpisode = episode(id: taggedE4, number: 4)
        let current = history(id: "new", episode: taggedE4, seconds: 33, order: 3)
        try await db.saveWatchHistory(current, catalogEpisode: newEpisode)
        #expect(Set(try await db.fetchWatchHistory().map(\.id)) == ["new", "older-watch", "sibling", "another-show"])

        let finished = history(id: "finished", episode: taggedE4, seconds: 100, order: 4, completed: true)
        try await db.saveWatchHistory(finished, catalogEpisode: newEpisode)
        let oldestCatalog = try await db.fetchEpisodePlaybackStates(mediaId: series, episodeIDs: [opaqueE4])
        #expect(oldestCatalog[opaqueE4]?.id == finished.id)
        #expect(Set(try await db.fetchWatchHistory().map(\.id)) == ["finished", "older-watch", "sibling", "another-show"])
    }

    @Test func ambiguousCatalogProofAndPartialIDsNeverBridgeCheckpoints() async throws {
        let db = try await database()
        let record = history(id: "unambiguous", episode: opaqueE4, seconds: 41, order: 1)
        try await db.saveWatchHistory(record, catalogEpisode: episode(id: opaqueE4, number: 4))
        let inconsistent = episode(id: opaqueE4, number: 5)
        let state = try await db.fetchEpisodePlaybackStates(mediaId: series,
            episodeIDs: ["s2e4", "s2e5", "s2e4-extra", "prefixs2e4", opaqueE4], catalogEpisodes: [inconsistent])
        #expect(state["s2e4"] == nil && state["s2e5"] == nil)
        #expect(state["s2e4-extra"] == nil && state["prefixs2e4"] == nil)
        #expect(state[opaqueE4]?.id == record.id)
        #expect(EpisodePlaybackCoordinate(episodeID: "s2e4\n") == nil)
        #expect(EpisodePlaybackCoordinate(episodeID: "123-S02E10000")?.episode == 10_000)
    }

    @Test func newerSavedCompletionBeatsAnOlderAliasCheckpointForResume() async throws {
        let db = try await database()
        try await db.saveWatchHistory(history(id: "unfinished", episode: opaqueE4, seconds: 73, order: 1),
            catalogEpisode: episode(id: opaqueE4, number: 4))
        // Externally synced marker, not a replacement playback snapshot.
        try await db.saveWatchHistory(history(id: "completed", episode: taggedE4, seconds: 100, order: 2, completed: true))
        let states = try await db.fetchEpisodePlaybackStates(mediaId: series, episodeIDs: [taggedE4, opaqueE4])
        #expect(states[taggedE4]?.id == "completed" && states[opaqueE4]?.id == "completed")
    }

    private func database() async throws -> DatabaseManager {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        return db
    }

    private func episode(id: String, number: Int, media: String? = nil) -> Episode {
        Episode(id: id, mediaId: media ?? series, seasonNumber: 2, episodeNumber: number, title: "Episode \(number)")
    }

    private func history(id: String, episode: String, seconds: Double, order: Double,
                         completed: Bool = false, media: String? = nil) -> WatchHistory {
        WatchHistory(id: id, mediaId: media ?? series, episodeId: episode, title: "Series", progress: seconds,
            duration: 100, watchedAt: Date(timeIntervalSince1970: 1_700_000_000 + order), isCompleted: completed)
    }
}
