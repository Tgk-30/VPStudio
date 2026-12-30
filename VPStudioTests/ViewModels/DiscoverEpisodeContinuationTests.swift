import Foundation
import GRDB
import Testing
#if os(visionOS)
import SwiftUI
import UIKit
#endif
@testable import VPStudio

@MainActor
@Suite("Discover Play Next")
struct DiscoverEpisodeContinuationTests {
    private let seriesID = "series-omdb-tt1254432"

    private func history(_ id: String, episode: String?, complete: Bool, time: TimeInterval = 10) -> WatchHistory {
        .init(id: id, mediaId: seriesID, episodeId: episode, title: "Tide Country",
              progress: complete ? 96 : 37, duration: 100,
              watchedAt: Date(timeIntervalSince1970: time), isCompleted: complete)
    }

    private func next(_ id: String, _ season: Int, _ episode: Int, title: String = "") -> PlayerSessionRequest.NextEpisodeCandidate {
        .init(episodeId: id, seasonNumber: season, episodeNumber: episode, title: title)
    }

    @Test func downloadedNextMatchesTheDisplayedCompletionAndOpaqueEpisode() throws {
        let completion = history("done", episode: "episode-omdb-tt8428091", complete: true)
        var preview = Fixtures.mediaPreview(id: seriesID, type: .series)
        preview.episodeId = "episode-omdb-tt9136254"
        preview.seasonNumber = 2
        preview.episodeNumber = 1
        let selection = try #require(DiscoverPlayNextSelection(completion: completion, preview: preview))
        let exact = Episode(id: "episode-omdb-tt9136254", mediaId: seriesID, seasonNumber: 2, episodeNumber: 1)
        let other = Episode(id: "episode-omdb-tt9136255", mediaId: seriesID, seasonNumber: 2, episodeNumber: 1)
        #expect(selection.matchesDownloadedTarget(history: completion, episode: exact))
        #expect(!selection.matchesDownloadedTarget(history: completion, episode: other))
        #expect(!selection.matchesDownloadedTarget(history: history("done", episode: completion.episodeId, complete: true, time: 99),
                                                   episode: exact))
    }

    @Test func verifiedFinaleKeepsAnExactPlayNextCardAcrossADatabaseReopenAndHideUndo() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("discover-next-\(UUID())")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url) }
        let path = url.appendingPathComponent("shelf.sqlite").path
        let original = try DatabaseManager(path: path)
        try await original.migrate()
        let old = history("old-checkpoint", episode: "s01e03", complete: false, time: 2)
        try await original.saveWatchHistory(old)
        let finale = history("watched-finale", episode: "episode-omdb-tt8428091", complete: true)
        let catalog = Episode(id: "episode-omdb-tt8428091", mediaId: seriesID, seasonNumber: 1, episodeNumber: 4,
                              stillPath: "/finished-finale.jpg")
        let opening = Episode(id: "episode-omdb-tt9136254", mediaId: seriesID, seasonNumber: 2, episodeNumber: 1,
                              title: "Low Tide", stillPath: "/next-season-opening.jpg")
        try await original.saveEpisodes([opening])
        try await original.saveWatchHistory(finale, catalogEpisode: catalog,
            nextEpisode: next("episode-omdb-tt9136254", 2, 1, title: "S02E01 - Low Tide"))

        let cold = try DatabaseManager(path: path)
        try await cold.migrate()
        let model = DiscoverViewModel(database: cold)
        await model.loadContinueWatching()
        let card = try #require(model.continueWatching.first)
        #expect(model.continueWatching.count == 1)
        #expect(card.history.isCompleted && card.history.id == finale.id)
        #expect(card.preview.episodeId == "episode-omdb-tt9136254")
        #expect(card.preview.seasonNumber == 2 && card.preview.episodeNumber == 1 && card.preview.episodeTitle == "Low Tide")
        #expect(card.preview.episodeStillPath == opening.stillPath)
        #expect(card.preview.episodeStillURL?.lastPathComponent == "next-season-opening.jpg")
        let removal = try #require(try await cold.removeFromContinueWatching(card.history))
        #expect(try await cold.fetchDiscoverEpisodeContinuations().isEmpty)
        #expect(try await cold.fetchWatchHistory().count == 2)
        #expect(try await cold.undoContinueWatchingRemoval(removal))
        #expect(try await cold.fetchDiscoverEpisodeContinuations().first?.episode.id == "episode-omdb-tt9136254")

        try await cold.saveWatchHistory(history("resumed", episode: "episode-omdb-tt9136254", complete: false, time: 20),
            catalogEpisode: Episode(id: "episode-omdb-tt9136254", mediaId: seriesID, seasonNumber: 2, episodeNumber: 1))
        await model.loadContinueWatching()
        #expect(try await cold.fetchDiscoverEpisodeContinuations().isEmpty)
        #expect(model.continueWatching.first?.history.id == "resumed")
        #expect(model.continueWatching.first?.history.progress == 37)
        #expect(model.continueWatching.first?.preview.episodeId == card.preview.episodeId)
    }

    @Test(arguments: [false, true])
    func aFailedNextEpisodeReadDoesNotEraseTheShelfOrLookLikeAnEmptyResult(preload: Bool) async throws {
        let db = try DatabaseManager(inMemoryNamed: "discover-next-outage-\(UUID())")
        try await db.migrate()
        let opening = Episode(id: "episode-omdb-tt9136254", mediaId: seriesID, seasonNumber: 2, episodeNumber: 1,
                              title: "Low Tide", stillPath: "/next-season-opening.jpg")
        try await db.saveEpisodes([opening])
        let completion = try await db.saveWatchHistory(
            history("finished-finale", episode: "s01e04", complete: true, time: 30),
            nextEpisode: next(opening.id, 2, 1))
        let resume = try await db.saveWatchHistory(WatchHistory(id: "in-progress", mediaId: "movie-tmdb-3052",
            episodeId: nil, title: "A different title", progress: 120, duration: 5_400,
            watchedAt: Date(timeIntervalSince1970: 20), isCompleted: false))
        let verifiedHistory = try await db.fetchWatchHistory()
        let model = DiscoverViewModel(database: db)
        if preload {
            await model.loadContinueWatching()
            #expect(model.continueWatching.map(\.history) == [completion, resume])
        }
        try await db.writeInTransaction { sqlite in
            try sqlite.execute(sql: "ALTER TABLE discover_episode_continuations RENAME TO qa_held_episode_continuations")
        }
        await model.loadContinueWatching()
        #expect(model.continueWatchingNeedsRetry, "A failed Play Next query is not a successful empty result.")
        #expect(model.error == nil)
        #expect(model.continueWatching.map(\.history) == (preload ? [completion, resume] : [resume]))
        if preload {
            let card = try #require(model.continueWatching.first)
            #expect(card.preview.episodeId == opening.id)
            #expect(card.preview.episodeStillPath == opening.stillPath)
            let selection = try #require(DiscoverPlayNextSelection(completion: card.history, preview: card.preview))
            let app = AppState(database: db)
            await #expect(throws: DatabaseError.self) {
                _ = try await app.prepareDiscoverDownloadedNext(selection) { true }
            }
            #expect(app.activePlayerSession == nil)
        }
        #expect(try await db.fetchWatchHistory() == verifiedHistory)

        try await db.writeInTransaction { sqlite in
            try sqlite.execute(sql: "ALTER TABLE qa_held_episode_continuations RENAME TO discover_episode_continuations")
        }
        await model.loadContinueWatching()
        #expect(!model.continueWatchingNeedsRetry)
        #expect(model.continueWatching.map(\.history) == [completion, resume])
        #expect(model.continueWatching.first?.preview.episodeId == opening.id)
        #expect(try await db.fetchWatchHistory() == verifiedHistory)
    }

    @Test(arguments: ["unchanged", "advanced", "hidden"])
    func failedNextReadStillPublishesNewResumeAndRechecksRetainedNext(change: String) async throws {
        let db = try DatabaseManager(inMemoryNamed: "discover-next-partial-\(UUID())")
        try await db.migrate()
        let opening = Episode(id: "episode-omdb-tt9136254", mediaId: seriesID, seasonNumber: 2, episodeNumber: 1,
                              title: "Low Tide", stillPath: "/next-season-opening.jpg")
        try await db.saveEpisodes([opening])
        let completion = try await db.saveWatchHistory(
            history("finale", episode: "s01e04", complete: true, time: 30), nextEpisode: next(opening.id, 2, 1))
        let movie = WatchHistory(id: "movie-checkpoint", mediaId: "movie-tmdb-3052", title: "A different title",
            progress: 120, duration: 5_400, watchedAt: Date(timeIntervalSince1970: 20), isCompleted: false)
        let earlier = try await db.saveWatchHistory(movie)
        let model = DiscoverViewModel(database: db)
        await model.loadContinueWatching()
        #expect(model.continueWatching.map(\.history) == [completion, earlier])
        if change == "hidden" {
            // A hide in another workspace can have already committed before
            // this Home instance encounters a failed continuation refresh.
            _ = try #require(try await db.removeFromContinueWatching(completion))
        }
        try await db.writeInTransaction { sqlite in
            try sqlite.execute(sql: "ALTER TABLE discover_episode_continuations RENAME TO qa_held_episode_continuations")
        }

        var advancedMovie = movie
        advancedMovie.progress = 317
        advancedMovie.watchedAt = Date(timeIntervalSince1970: 50)
        let latest = try await db.saveWatchHistory(advancedMovie)
        let expected: [WatchHistory]
        switch change {
        case "advanced":
            let resumed = try await db.saveWatchHistory(history("new-episode", episode: "s02e01", complete: false, time: 40),
                                                        catalogEpisode: nil)
            expected = [latest, resumed]
        case "hidden":
            expected = [latest]
        default:
            expected = [latest, completion]
        }
        let stored = try await db.fetchWatchHistory()
        await model.loadContinueWatching()
        #expect(model.continueWatchingNeedsRetry)
        #expect(model.continueWatching.map(\.history) == expected)
        #expect(WatchProgressResumePolicy.resumeTime(for: model.continueWatching.first?.history) == 317)
        if change == "unchanged" {
            #expect(model.continueWatching.last?.preview.episodeId == opening.id)
            #expect(model.continueWatching.last?.preview.episodeStillPath == opening.stillPath)
        }

        try await db.writeInTransaction { sqlite in
            try sqlite.execute(sql: "ALTER TABLE qa_held_episode_continuations RENAME TO discover_episode_continuations")
        }
        await model.loadContinueWatching()
        #expect(!model.continueWatchingNeedsRetry)
        #expect(model.continueWatching.map(\.history) == expected)
        #expect(try await db.fetchWatchHistory() == stored)
    }

    @Test func choosingAnAdjacentEpisodeBeforeUpNextLoadsKeepsOneCardUntilItsFirstBookmark() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        try await db.saveMediaItem(.init(id: seriesID, type: .series, title: "Tide Country"))
        var five = history("five", episode: "s02e05", complete: false)
        five.progress = 940
        five.duration = 1200
        let six = next("s02e06", 2, 6, title: "Low Tide")
        let hint = PlayerWatchProgressPolicy.recordAdvance(&five, from: .init(season: 2, episode: 5),
            to: six, queued: nil, inCredits: false)
        #expect(five.isCompleted && hint == six)
        let stored = try await db.saveWatchHistory(five, nextEpisode: hint)
        var start = history("six", episode: six.episodeId, complete: false, time: 20)
        start.progress = 0.5
        start.duration = 1200
        try await db.saveWatchHistory(start)
        let model = DiscoverViewModel(database: db)
        await model.loadContinueWatching()
        #expect(model.continueWatching.map(\.history) == [stored])
        #expect(model.continueWatching.first?.preview.episodeId == six.episodeId)

        start.progress = 73
        start.watchedAt = Date(timeIntervalSince1970: 30)
        let resumed = try await db.saveWatchHistory(start)
        await model.loadContinueWatching()
        #expect(model.continueWatching.map(\.history) == [resumed])
        #expect(WatchProgressResumePolicy.resumeTime(for: resumed) == 73)
    }

    @Test func guideJumpDoesNotImplySkippedEpisodesOrOverwriteACatalogSuccessor() {
        let here = EpisodePlaybackCoordinate(season: 2, episode: 5)
        var five = history("five", episode: "s02e05", complete: false)
        five.progress = 77
        let six = next("s02e06", 2, 6)
        for selection in [next("s02e04", 2, 4), next("s02e07", 2, 7), next("s03e01", 3, 1), next("s02e09", 2, 6)] {
            let hint = PlayerWatchProgressPolicy.recordAdvance(&five, from: here, to: selection, queued: nil, inCredits: true)
            #expect(!five.isCompleted && hint == nil)
        }
        five.progress = 1
        let early = PlayerWatchProgressPolicy.recordAdvance(&five, from: here, to: six, queued: nil, inCredits: false)
        #expect(!five.isCompleted && early == nil)
        five.progress = 77
        let queued = next("catalog-six", 2, 6, title: "Low Tide")
        let authoritative = PlayerWatchProgressPolicy.recordAdvance(&five, from: here, to: six, queued: queued, inCredits: false)
        #expect(five.isCompleted && authoritative == queued)
    }

    @Test func guideAdvanceQueuedBeforeTheCompletionWriteFinishesUsesTheStoredEventOnce() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let queue = PlaybackCheckpointQueue()
        let owner = UUID()
        let pending = PlayerPendingDiscoverCompletion()
        let five = history("resume::\(seriesID)::s02e05", episode: "s02e05", complete: true, time: 10.123456)
        let six = next("s02e06", 2, 6)
        let authority = try #require(try await db.playbackTrackingAuthority())
        _ = queue.enqueue {
            do {
                let stored = try await db.saveWatchHistory(five, trackingAuthority: authority)
                pending.receipt = .init(history: stored, completionSessionID: owner, episodeID: "s02e05",
                    dataGeneration: 2, trackingAuthority: authority)
            } catch { Issue.record(error) }
        }
        #expect(pending.receipt == nil)
        let link = queue.enqueue {
            do {
                let receipt = try #require(pending.receipt)
                #expect(receipt.belongs(to: owner, episode: "s02e05", generation: 2))
                #expect(try await db.attachLateDiscoverEpisodeContinuation(to: receipt.history, nextEpisode: six,
                    trackingAuthority: receipt.trackingAuthority))
            } catch { Issue.record(error) }
        }
        await link.value
        let stored = try #require(pending.receipt?.history)
        #expect(stored.id != five.id)
        #expect(try await db.fetchWatchHistory() == [stored])
        #expect(try await db.fetchDiscoverEpisodeContinuations().map(\.episode.id) == [six.episodeId])
    }

    @Test func quickCloseKeepsTheExactNextEpisodeUntilResumeIsAvailable() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("quick-close.sqlite").path
        let db = try DatabaseManager(path: path)
        try await db.migrate()
        try await db.saveWatchHistory(history("old-episode", episode: "s01e03", complete: false, time: 2))
        let target = Episode(id: "episode-omdb-tt9136254", mediaId: seriesID, seasonNumber: 2, episodeNumber: 1,
                             title: "Low Tide", stillPath: "/next-season-opening.jpg")
        try await db.saveEpisodes([target])
        let completion = try await db.saveWatchHistory(history("finale", episode: "s01e04", complete: true),
            nextEpisode: next(target.id, 2, 1))
        var start = history("opening-checkpoint", episode: "s02e01", complete: false, time: 20)
        start.progress = 0.5
        start.duration = 2_700
        try await db.saveWatchHistory(start)

        let reopened = try DatabaseManager(path: path)
        try await reopened.migrate()
        let model = DiscoverViewModel(database: reopened)
        await model.loadContinueWatching()
        let card = try #require(model.continueWatching.first)
        #expect(card.history == completion)
        #expect(card.preview.episodeId == target.id && card.preview.episodeStillPath == target.stillPath)
        #expect(try await reopened.fetchDownloadedPlayNextTarget(mediaID: seriesID)?.episode == target)
        if let selection = DiscoverPlayNextSelection(completion: completion, preview: card.preview) {
            #expect(try await reopened.isCurrentDiscoverPlayNext(selection, selectedEpisode: target))
            let hidden = try #require(try await reopened.removeFromContinueWatching(completion))
            #expect(try await !reopened.isCurrentDiscoverPlayNext(selection, selectedEpisode: target))
            #expect(try await reopened.undoContinueWatchingRemoval(hidden))
            #expect(try await reopened.isCurrentDiscoverPlayNext(selection, selectedEpisode: target))
        }

        // The same exact episode becomes Resume at the one-second
        // checkpoint threshold, even for a regular 45-minute episode.
        start.progress = 1
        start.watchedAt = Date(timeIntervalSince1970: 30)
        try await reopened.saveWatchHistory(start)
        await model.loadContinueWatching()
        let resumed = try #require(model.continueWatching.first)
        #expect(resumed.history.id == start.id)
        #expect(resumed.preview.seasonNumber == 2 && resumed.preview.episodeNumber == 1)
        #expect(WatchProgressResumePolicy.resumeTime(for: resumed.history) == 1)
        #expect(try await reopened.fetchDownloadedPlayNextTarget(mediaID: seriesID) == nil)
        #expect(try await reopened.fetchWatchHistory().map(\.id) == [start.id, completion.id, "old-episode"])
    }

    @Test func anotherEpisodeOrPriorTargetWatchStillRetiresThePlayNextCard() async throws {
        for earlierTargetWatch in [false, true] {
            let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
            try await db.migrate()
            if earlierTargetWatch {
                try await db.saveWatchHistory(history("old-target-watch", episode: "s02e01", complete: true, time: 2))
            }
            let target = next("s02e01", 2, 1)
            try await db.saveWatchHistory(history("finale", episode: "s01e04", complete: true), nextEpisode: target)
            if !earlierTargetWatch {
                var different = history("other-start", episode: "s03e02", complete: false, time: 15)
                different.progress = 0.5
                try await db.saveWatchHistory(different)
                #expect(try await db.fetchDiscoverEpisodeContinuations().isEmpty)
            }
            var quick = history("quick-start", episode: target.episodeId, complete: false, time: 20)
            quick.progress = 0.5
            try await db.saveWatchHistory(quick)
            #expect(try await db.fetchDiscoverEpisodeContinuations().isEmpty)
            #expect(try await db.fetchDownloadedPlayNextTarget(mediaID: seriesID) == nil)
        }
    }

    @Test func onlyConsecutiveProvedIdentitiesAreStored() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let current = history("current", episode: "s02e03", complete: true)
        for invalid in [next("s02e05", 2, 5), next("s02e03", 2, 3), next("s03e02", 3, 2),
                        next("s02e06", 2, 4), next("https://example.invalid/secret", 2, 4)] {
            try await db.saveWatchHistory(current, nextEpisode: invalid)
        }
        let movie = history("movie", episode: nil, complete: true, time: 20)
        try await db.saveWatchHistory(movie, nextEpisode: next("s02e04", 2, 4))
        #expect(try await db.removeFromContinueWatching(movie) == nil)
        #expect(try await db.fetchDiscoverEpisodeContinuations().isEmpty)
        #expect(try await db.writeInTransaction { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM discover_episode_continuations") } == 0)

        try await db.saveWatchHistory(current, nextEpisode: next("s02e04", 2, 4, title: "S02E04"))
        let visible = try #require(try await db.fetchDiscoverEpisodeContinuations().first)
        #expect(visible.episode.shortLabel == "S02E04" && visible.episode.title == nil)
        try await db.setSetting(key: SettingsKeys.guestModeEnabled, value: "true")
        #expect(try await db.fetchDiscoverEpisodeContinuations().isEmpty)
    }

    @Test func longSeriesReturnRanksStartsWithoutHintsAndLeavesHistoryIntact() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        try await db.writeInTransaction { database in
            // Imported watches have no next-episode hint. Do not sort the
            // same series once per completion while returning to Home.
            try database.execute(sql: """
                WITH RECURSIVE episodes(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM episodes WHERE i < 1980)
                INSERT INTO watch_history(id, mediaId, episodeId, title, progress, duration, watchedAt, isCompleted)
                SELECT 'past-' || i, 'series-tmdb-41', 's01e' || i, 'Series', 96, 100,
                       datetime(1700000000 + i, 'unixepoch'), 1 FROM episodes
                """)
        }
        let model = DiscoverViewModel(database: db)
        let attempt = try #require(model.beginInitialLoadAttempt())
        model.finishInitialLoadAttempt(attempt, completed: true)
        await model.refreshAfterBrowserReturn(configuration: nil)
        #expect(model.continueWatching.isEmpty && !model.continueWatchingNeedsRetry)

        func save(_ id: String, episode: String, progress: Double, nextEpisode: Int? = nil) async throws {
            let row = WatchHistory(id: id, mediaId: "series-tmdb-41", episodeId: episode, title: "Series",
                progress: progress, duration: 100, watchedAt: Date(timeIntervalSince1970: 1_700_003_000),
                isCompleted: nextEpisode != nil)
            try await db.saveWatchHistory(row, nextEpisode: nextEpisode.map { next("s02e\($0)", 2, $0) })
            await model.refreshAfterBrowserReturn(configuration: nil)
        }
        // Tied timestamps: use the same stable ID ordering as the full History.
        try await save("a", episode: "s02e1", progress: 96, nextEpisode: 2)
        try await save("b", episode: "s02e2", progress: 96, nextEpisode: 3)
        try await save("c", episode: "s02e3", progress: 0.5)
        #expect(model.continueWatching.map(\.history.id) == ["b"])
        #expect(model.continueWatching.first?.preview.episodeNumber == 3)
        try await save("d", episode: "s02e4", progress: 40)
        #expect(model.continueWatching.map(\.history.id) == ["d"])
        #expect(try await db.fetchDiscoverEpisodeContinuations().isEmpty)
        #expect(try await db.readSnapshot { try WatchHistory.fetchCount($0) } == 1984)
    }

    @Test func onlyAFullVisibleShelfCanSkipOlderNextEpisodes() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let model = DiscoverViewModel(database: db)
        let older = try await db.saveWatchHistory(history("older", episode: "s01e01", complete: true, time: 20),
                                                  nextEpisode: next("s01e02", 1, 2))
        for index in 0..<10 {
            try await db.saveWatchHistory(WatchHistory(id: "movie-\(index)", mediaId: "movie-tmdb-\(100 + index)",
                title: "Movie \(index)", progress: 150, duration: 1000,
                watchedAt: Date(timeIntervalSince1970: 100.125 + Double(index)), isCompleted: false))
        }
        await model.loadContinueWatching()
        let oldest = try #require(model.continueWatching.last?.history)
        #expect(oldest.id == "movie-0" && model.continueWatching.count == 10)
        #expect(try await db.fetchDiscoverEpisodeContinuations(notBefore: oldest.watchedAt).isEmpty)
        let removal = try #require(try await db.removeFromContinueWatching(oldest))
        await model.loadContinueWatching()
        #expect(model.continueWatching.count == 10 && model.continueWatching.last?.history == older)
        #expect(try await db.undoContinueWatchingRemoval(removal))

        var tied = history("tie", episode: "s02e02", complete: true, time: 100.125)
        tied.mediaId = "series-tmdb-201"
        let sameTime = try await db.saveWatchHistory(tied, nextEpisode: next("s02e03", 2, 3))
        var later = history("later", episode: "s03e03", complete: true, time: 100.126)
        later.mediaId = "series-tmdb-202"
        let newer = try await db.saveWatchHistory(later, nextEpisode: next("s03e04", 3, 4))
        let candidates = try await db.fetchDiscoverEpisodeContinuations(notBefore: oldest.watchedAt)
        #expect(candidates.map(\.history) == [newer, sameTime])
        await model.loadContinueWatching()
        #expect(model.continueWatching.count == 10 && model.continueWatching.last?.history == newer)
        #expect(try await db.fetchDiscoverEpisodeContinuations().map(\.history) == [newer, sameTime, older])
    }

    @Test func playNextScansPastHiddenAndIneligibleCompletions() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("deep-shelf.sqlite").path
        let db = try DatabaseManager(path: path)
        try await db.migrate()
        let conflictingID = "episode-omdb-tt9136254"
        try await db.saveEpisodes([Episode(id: conflictingID, mediaId: "series-tmdb-9999",
                                          seasonNumber: 2, episodeNumber: 1, title: "Wrong Show")])
        func seed(_ prefix: String, index: Int, series: Int, successor: String,
                  hide: Bool = false, title: String? = nil) async throws {
            var completion = history(String(format: "%@-%02d", prefix, index), episode: "s01e04",
                                     complete: true, time: 3_000.123)
            completion.mediaId = "series-tmdb-\(series)"
            completion.title = title ?? "Series \(series)"
            let saved = try await db.saveWatchHistory(completion, nextEpisode: next(successor, 2, 1,
                title: title == nil ? "" : "S02E01 - Low Tide"))
            if hide { _ = try #require(try await db.removeFromContinueWatching(saved)) }
        }
        // A tie across multiple pages exercises the stored timestamp + ID
        // cursor. Hidden and wrong-series rows must not exhaust the shelf.
        for index in 0..<12 {
            try await seed("available", index: index, series: 100 + index, successor: "s02e01",
                           title: index == 11 ? "Tide Country" : nil)
        }
        for index in 0..<24 {
            try await seed("hidden", index: index, series: 200 + index, successor: "s02e01", hide: true)
        }
        for index in 0..<45 {
            try await seed("wrong", index: index, series: 300 + index, successor: conflictingID)
        }

        let cold = try DatabaseManager(path: path)
        try await cold.migrate()
        let before = try await cold.fetchWatchHistory(limit: 100)
        #expect(before.count == 81)
        let model = DiscoverViewModel(database: cold)
        await model.loadContinueWatching()
        #expect(model.continueWatching.map(\.history.id) == (2...11).reversed().map {
            String(format: "available-%02d", $0)
        })
        let first = try #require(model.continueWatching.first)
        #expect(first.history.isCompleted && first.preview.title == "Tide Country")
        #expect(first.preview.episodeId == "s02e01" && first.preview.seasonNumber == 2 && first.preview.episodeNumber == 1)
        #expect(first.preview.episodeTitle == "Low Tide")
        let selection = try #require(DiscoverPlayNextSelection(completion: first.history, preview: first.preview))
        let episode = Episode(id: "s02e01", mediaId: first.preview.id, seasonNumber: 2, episodeNumber: 1)
        #expect(try await cold.isCurrentDiscoverPlayNext(selection, selectedEpisode: episode))
        #expect(try await cold.fetchWatchHistory(limit: 100) == before)
        #if os(visionOS)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_PROGRESSIVE_OUTPUT"] {
            for size in [DynamicTypeSize.large, .accessibility5] {
                let renderer = ImageRenderer(content: MediaCardView(item: first.preview, presentation: .continueWatching,
                    offersNextEpisode: true)
                    .environment(\.dynamicTypeSize, size)
                    .environment(\.colorScheme, .dark))
                renderer.scale = 2
                let data = try #require(renderer.uiImage?.pngData())
                try data.write(to: URL(fileURLWithPath: output).appendingPathComponent("recovered-play-next-\(size).png"))
            }
        }
        #endif
    }

    @Test func playNextRouteExpiresWhenPlaybackAdvancesDuringSourcePreparation() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let finished = try await db.saveWatchHistory(history("finale", episode: "s01e09", complete: true),
            nextEpisode: next("episode-omdb-tt9136254", 2, 1, title: "Low Tide"))
        let model = DiscoverViewModel(database: db)
        await model.loadContinueWatching()
        let row = try #require(model.continueWatching.first)
        let route = DiscoverNavigationPolicy.playNextRoute(for: row.preview, after: row.history)
        let request = try #require(route.playbackRequest)
        let selection = try #require(request.discoverPlayNext)
        #expect(route.initialAction == .playBestCached)
        #expect(DiscoverNavigationPolicy.playRoute(for: row.preview).playbackRequest?.discoverPlayNext == nil)
        #expect(request.claim(isCurrent: { true }))
        #expect(!request.claim(isCurrent: { true }))
        // The current Details catalog can use a different ID for the same
        // proved series and coordinate. The card itself keeps the opaque ID.
        let catalog = Episode(id: "s02e01", mediaId: seriesID, seasonNumber: 2, episodeNumber: 1)
        #expect(try await db.isCurrentDiscoverPlayNext(selection, selectedEpisode: catalog))
        #expect(try await db.fetchWatchHistory() == [finished])

        let started = try await db.saveWatchHistory(history("new-checkpoint", episode: "s02e01", complete: false, time: 40))
        #expect(model.continueWatching.first?.history == finished)
        #expect(try await !db.isCurrentDiscoverPlayNext(selection, selectedEpisode: catalog))
        await model.loadContinueWatching()
        #expect(model.continueWatching.first?.history == started)
        #expect(model.continueWatching.first?.preview.episodeNumber == 1)
        #expect(try await db.fetchWatchHistory() == [started, finished])
    }

    @Test func playNextRouteRequiresACurrentHintAndTheExactSelectedCatalogEpisode() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let finale = try await db.saveWatchHistory(history("finale", episode: "s01e09", complete: true),
            nextEpisode: next("episode-omdb-tt9136254", 2, 1, title: "Low Tide"))
        let model = DiscoverViewModel(database: db)
        await model.loadContinueWatching()
        let row = try #require(model.continueWatching.first)
        #expect(row.preview.episodeStillURL == nil)
        var unverified = row.preview
        unverified.episodeNumber = nil
        #expect(DiscoverNavigationPolicy.playNextRoute(for: unverified, after: row.history).playbackRequest == nil)

        let selection = try #require(DiscoverNavigationPolicy.playNextRoute(for: row.preview, after: finale)
            .playbackRequest?.discoverPlayNext)
        let correct = Episode(id: selection.episodeID, mediaId: seriesID, seasonNumber: 2, episodeNumber: 1)
        var wrong = correct
        wrong.mediaId = "series-omdb-tt2222222"
        #expect(try await !db.isCurrentDiscoverPlayNext(selection, selectedEpisode: wrong))
        wrong.mediaId = seriesID
        wrong.episodeNumber = 2
        #expect(try await !db.isCurrentDiscoverPlayNext(selection, selectedEpisode: wrong))
        wrong.episodeNumber = 1
        wrong.id = "s02e02"
        #expect(try await !db.isCurrentDiscoverPlayNext(selection, selectedEpisode: wrong))

        let removal = try #require(try await db.removeFromContinueWatching(finale))
        #expect(try await !db.isCurrentDiscoverPlayNext(selection, selectedEpisode: correct))
        #expect(try await db.undoContinueWatchingRemoval(removal))
        #expect(try await db.isCurrentDiscoverPlayNext(selection, selectedEpisode: correct))
        try await db.setSetting(key: SettingsKeys.guestModeEnabled, value: "1")
        #expect(try await !db.isCurrentDiscoverPlayNext(selection, selectedEpisode: correct))
        try await db.setSetting(key: SettingsKeys.guestModeEnabled, value: "0")
        try await db.saveWatchHistory(finale, nextEpisode: next("episode-omdb-tt9136255", 2, 1))
        #expect(try await !db.isCurrentDiscoverPlayNext(selection, selectedEpisode: correct))
        #expect(try await db.fetchWatchHistory() == [finale])
    }

    @Test func watchedAliasAndConflictingCatalogIdentityNeverOfferAReplayAsNext() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let opaqueID = "episode-omdb-tt9136254"
        let current = history("current", episode: "s02e03", complete: true, time: 10)
        let watchedAlready = history("watched-alias", episode: "s02e04", complete: true, time: 2)
        try await db.saveWatchHistory(watchedAlready)
        try await db.saveWatchHistory(current, nextEpisode: next(opaqueID, 2, 4))
        #expect(try await db.fetchDiscoverEpisodeContinuations().isEmpty)
        try await db.writeInTransaction { db in
            _ = try WatchHistory.deleteOne(db, key: watchedAlready.id)
        }
        #expect(try await db.fetchDiscoverEpisodeContinuations().first?.episode.id == opaqueID)
        try await db.saveEpisodes([Episode(id: opaqueID, mediaId: "other-show", seasonNumber: 2, episodeNumber: 4,
                                          stillPath: "/other-shows-still.jpg")])
        #expect(try await db.fetchDiscoverEpisodeContinuations().isEmpty)
    }

    @Test func deletingCompletionRemovesItsHintWithoutBackfillingAnOlderEpisode() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        try await db.saveWatchHistory(history("completed", episode: "s01e01", complete: true),
                                      nextEpisode: next("s01e02", 1, 2))
        let completion = try #require(try await db.fetchDiscoverEpisodeContinuations().first?.history)
        try await db.writeInTransaction { db in
            _ = try WatchHistory.deleteOne(db, key: completion.id)
        }
        #expect(try await db.fetchDiscoverEpisodeContinuations().isEmpty)
        #expect(try await db.writeInTransaction { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM discover_episode_continuations") } == 0)
    }

    @Test func successorArrivingAfterTheCommitUsesTheStoredCompletionWithoutRewritingIt() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("late-successor-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("watch.sqlite").path
        let database = try DatabaseManager(path: path)
        try await database.migrate()
        let episodeID = "episode-omdb-tt8428091"
        let input = history("resume::\(seriesID)::\(episodeID)", episode: episodeID, complete: true, time: 10.1234567)
        let episode = Episode(id: episodeID, mediaId: seriesID, seasonNumber: 1, episodeNumber: 4)
        let committed = try await database.saveWatchHistory(input, catalogEpisode: episode)
        #expect(committed.id != input.id)
        #expect(try await database.fetchWatchHistory() == [committed])
        #expect(try await database.fetchDiscoverEpisodeContinuations().isEmpty)

        let successor = next("episode-omdb-tt9136254", 2, 1, title: "S02E01 - Low Tide")
        #expect(try await database.attachLateDiscoverEpisodeContinuation(to: committed, nextEpisode: successor))
        #expect(try await !database.attachLateDiscoverEpisodeContinuation(to: committed, nextEpisode: successor))

        let reopened = try DatabaseManager(path: path)
        try await reopened.migrate()
        let model = DiscoverViewModel(database: reopened)
        await model.loadContinueWatching()
        #expect(model.continueWatching.first?.preview.episodeId == successor.episodeId)
        #expect(model.continueWatching.first?.preview.episodeTitle == "Low Tide")
        #expect(try await reopened.fetchWatchHistory() == [committed])
    }

    @Test func aLateLookupCannotReinstatePlayNextAfterNewerPlaybackOrGuestMode() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let finished = try await db.saveWatchHistory(history("finished", episode: "s1e2", complete: true))
        let successor = next("s1e3", 1, 3)
        try await db.setSetting(key: SettingsKeys.guestModeEnabled, value: "1")
        #expect(try await !db.attachLateDiscoverEpisodeContinuation(to: finished, nextEpisode: successor))
        try await db.setSetting(key: SettingsKeys.guestModeEnabled, value: "0")

        var stale = finished
        stale.progress = 99
        #expect(try await !db.attachLateDiscoverEpisodeContinuation(to: stale, nextEpisode: successor))
        let checkpoint = try await db.saveWatchHistory(history("new", episode: "s1e3", complete: false, time: 20))
        #expect(try await !db.attachLateDiscoverEpisodeContinuation(to: finished, nextEpisode: successor))
        #expect(try await db.fetchWatchHistory() == [checkpoint, finished])
        #expect(try await db.writeInTransaction { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM discover_episode_continuations") } == 0)

        try await db.writeInTransaction { _ = try WatchHistory.deleteOne($0, key: finished.id) }
        #expect(try await !db.attachLateDiscoverEpisodeContinuation(to: finished, nextEpisode: successor))
        #expect(try await db.fetchWatchHistory() == [checkpoint])
    }

    @Test func completionReceiptRejectsAnotherPreparationEpisodeOrResetGeneration() {
        let owner = UUID()
        let snapshot = history("finished", episode: "s1e2", complete: true)
        let receipt = PlayerDiscoverCompletionReceipt(history: snapshot, completionSessionID: owner,
            episodeID: "s1e2", dataGeneration: 42, trackingAuthority: .init(guestModeEpoch: nil))
        #expect(receipt.belongs(to: owner, episode: "s1e2", generation: 42))
        #expect(!receipt.belongs(to: UUID(), episode: "s1e2", generation: 42))
        #expect(!receipt.belongs(to: owner, episode: "s1e3", generation: 42))
        #expect(!receipt.belongs(to: owner, episode: "s1e2", generation: 43))
    }

    @Test func aLateSuccessorRejectsOlderTargetHistoryAndNewerUnrelatedEpisodeHistory() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let targetAlias = try await db.saveWatchHistory(history("old-target", episode: "s1e3", complete: true, time: 2))
        let completed = try await db.saveWatchHistory(history("current", episode: "s1e2", complete: true, time: 10))
        let successor = next("episode-omdb-tt9136254", 1, 3)
        #expect(try await !db.attachLateDiscoverEpisodeContinuation(to: completed, nextEpisode: successor))

        try await db.writeInTransaction { _ = try WatchHistory.deleteOne($0, key: targetAlias.id) }
        let newer = try await db.saveWatchHistory(history("later", episode: "s1e1", complete: true, time: 20))
        #expect(try await !db.attachLateDiscoverEpisodeContinuation(to: completed, nextEpisode: successor))
        #expect(try await db.fetchWatchHistory() == [newer, completed])
        #expect(try await db.writeInTransaction { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM discover_episode_continuations") } == 0)
    }
}
