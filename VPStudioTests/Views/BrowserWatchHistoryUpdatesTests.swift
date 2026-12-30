import Foundation
import Testing
@testable import VPStudio

@Suite("Watch history delivery for the retained browser")
@MainActor
struct BrowserWatchHistoryUpdatesTests {
    @Test func onlyTheCoveredWindowDefersAndEmptyReturnsDoNotRefresh() {
        let covered = BrowserWatchHistoryDelivery()
        let visible = BrowserWatchHistoryDelivery()
        #expect(!covered.flush(isCovered: false))
        for _ in 0..<20 {
            #expect(!covered.record(isCovered: true))
            #expect(visible.record(isCovered: false))
        }
        #expect(!covered.flush(isCovered: true))
        #expect(!visible.flush(isCovered: false))
        #expect(covered.flush(isCovered: false))
        #expect(!covered.flush(isCovered: false))
        #expect(covered.record(isCovered: false))
    }

    @Test func aSaveArrivingDuringRevealConsumesTheDeferredDelivery() {
        let delivery = BrowserWatchHistoryDelivery()
        #expect(!delivery.record(isCovered: true))
        // The environment can change before SwiftUI's onChange fires.
        #expect(delivery.record(isCovered: false))
        #expect(!delivery.flush(isCovered: false))
    }

    @Test func clearingPersonalDataDiscardsTheOldPendingProjection() {
        let delivery = BrowserWatchHistoryDelivery()
        #expect(!delivery.record(isCovered: true))
        delivery.discard()
        #expect(!delivery.flush(isCovered: false))
        #expect(!delivery.record(isCovered: true))
        #expect(delivery.flush(isCovered: false))
    }

    @Test func allHiddenCheckpointsPersistAndOneRefreshRevealsTheNewEpisodeAndPosition() async throws {
        let db = try DatabaseManager(inMemoryNamed: "covered-history-\(UUID())")
        try await db.migrate()
        let model = DiscoverViewModel(database: db)
        let delivery = BrowserWatchHistoryDelivery()
        let seriesID = "series-omdb-tt1234567"
        let first = "1234567-s2e8"
        let next = "1234567-s3e1"

        func write(_ episode: String, _ position: Double, timestamp: Int) async throws {
            try await db.saveWatchHistory(.init(id: "checkpoint-\(episode)", mediaId: seriesID, episodeId: episode,
                title: "Fixture series", progress: position, duration: 1_200,
                watchedAt: Date(timeIntervalSince1970: Double(timestamp)), isCompleted: false))
        }

        try await write(first, 45, timestamp: 1_737_000_000)
        await model.loadContinueWatching()
        try #require(model.continueWatching.first?.history.progress == 45)
        try #require(model.continueWatching.first?.preview.episodeId == first)

        for step in 1...24 {
            let episode = step <= 12 ? first : next
            let position = 45 + Double(step) * 5
            try await write(episode, position, timestamp: 1_737_000_000 + step)
            #expect(try await db.fetchWatchHistory(mediaId: seriesID, episodeId: episode)?.progress == position)
            #expect(!delivery.record(isCovered: true))
        }
        #expect(model.continueWatching.first?.history.progress == 45)
        #expect(model.continueWatching.first?.preview.episodeId == first)

        try #require(delivery.flush(isCovered: false))
        await model.loadContinueWatching()
        let returned = try #require(model.continueWatching.first)
        #expect(returned.history.progress == 165 && returned.preview.episodeId == next)
        #expect(returned.preview.seasonNumber == 3 && returned.preview.episodeNumber == 1)
        #expect(!delivery.flush(isCovered: false))

        // Close doesn't wait for the terminal write. If it lands after
        // reveal, the still-visible browser receives it normally.
        try await write(next, 169.25, timestamp: 1_737_000_025)
        try #require(delivery.record(isCovered: false))
        await model.loadContinueWatching()
        #expect(model.continueWatching.first?.history.progress == 169.25)
        #expect(model.continueWatching.first?.preview.episodeId == next)
    }

}
