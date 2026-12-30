import Foundation
import GRDB
import Testing
#if os(visionOS)
import SwiftUI
import UIKit
#endif
@testable import VPStudio

@Suite("DiscoverViewModel - Continue Watching")
@MainActor
struct DiscoverContinueWatchingTests {
    @Test func resumeWithoutAReadyCopyStaysOnHomeUntilDetailsIsChosen() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appendingPathComponent("VPStudio/Views/Windows/Discover/DiscoverView.swift")
        let source = try String(contentsOf: url, encoding: .utf8)
        let handler = try #require(source.range(of: "private func handleContinueWatchingTap"))
        let resolve = try #require(source.range(of: "switch resolution", range: handler.upperBound..<source.endIndex))
        let next = try #require(source.range(of: "private func openDiscoverPlayNext", range: resolve.upperBound..<source.endIndex))
        let result = source[resolve.upperBound..<next.lowerBound]
        #expect(result.contains("publishRecovery(.noReadyCopy)"))
        #expect(!result.contains("appState.discoverDetailRoute ="))
        #expect(result.contains("publishRecovery(.historyUnavailable)"))
        #expect(source.components(separatedBy: "guard ownsContinueWatchingRecovery(notice, showing: item.history, in: section)").count == 3)
    }

    @Test func aFailedResumeReadCanRetryTheSameEpisodeWithoutChangingItsCheckpoint() async throws {
        let db = try await makeDB()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("home-resume-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let downloads = DownloadManager(database: db, downloadsDirectory: directory, resumePersistedDownloadsOnInit: false)
        let app = AppState(database: db, secretStore: TestSecretStore(), downloadManager: downloads)
        let episodeID = "5-s2e4"
        let mediaID = "series-tmdb-5"
        let episode = Episode(id: episodeID, mediaId: mediaID,
            seasonNumber: 2, episodeNumber: 4, title: "Late Arrival")
        try await db.saveWatchHistory(.init(id: "home-resume", mediaId: mediaID, episodeId: episodeID,
            title: "Night Shift", progress: 75, duration: 600, watchedAt: Date(), isCompleted: false),
            catalogEpisode: episode)
        let model = DiscoverViewModel(database: db)
        await model.loadContinueWatching()
        let card = try #require(model.continueWatching.first)
        #expect(card.preview.episodeId == episodeID && card.preview.seasonNumber == 2 && card.preview.episodeNumber == 4)
        #expect(try await app.resolveContinueWatchingSession(history: card.history, preview: card.preview) == nil)

        try await db.writeInTransaction { try $0.execute(sql: "ALTER TABLE watch_history RENAME TO qa_held_watch_history") }
        await #expect(throws: ContinueWatchingResumeError.historyUnavailable) {
            try await app.resolveContinueWatchingSession(history: card.history, preview: card.preview)
        }
        #expect(app.activePlayerSession == nil && app.discoverDetailRoute == nil)
        try await db.writeInTransaction { try $0.execute(sql: "ALTER TABLE qa_held_watch_history RENAME TO watch_history") }

        // The copy became available while the viewer was on Home. Check the
        // exact file and resume request, but never open a player or decode it.
        let file = directory.appendingPathComponent("Night.Shift.S02E04.mp4")
        try Data(repeating: 1, count: 8).write(to: file)
        try await db.saveDownloadTask(DownloadTask(id: "matching-copy", mediaId: mediaID, episodeId: episodeID,
            fileName: file.lastPathComponent, status: .completed, bytesWritten: 8, totalBytes: 8,
            destinationPath: file.path, mediaTitle: card.preview.title, mediaType: "series",
            seasonNumber: 2, episodeNumber: 4, episodeTitle: episode.title))
        let prepared = try await app.resolveContinueWatchingSession(history: card.history, preview: card.preview)
        let request = try #require(prepared)
        #expect(request.stream.streamURL == file.standardizedFileURL && request.episodeId == episodeID)
        #expect(request.continueWatchingResume(for: request.stream, episodeID: episodeID) == 75)
        #expect(app.activePlayerSession == nil && app.discoverDetailRoute == nil)
        #expect(try await db.fetchWatchHistory() == [card.history])
        await downloads.shutdownAndAwaitAllJobs()
    }

    @Test func retiredOrChangedRecoveryCannotUseAReusedRow() {
        let checkpoint = WatchHistory(id: "resume", mediaId: "series-tmdb-5", episodeId: "5-s2e4",
            title: "Night Shift", progress: 75, duration: 600, watchedAt: Date(), isCompleted: false)
        let attempt = UUID()
        let notice = DiscoverSavedResumeNotice(attemptID: attempt, generation: 7, rowID: "row",
            failure: .historyUnavailable, restartHistory: nil)
        #expect(notice.owns(currentAttempt: attempt, generation: 7, displayed: checkpoint, current: checkpoint))
        #expect(!notice.owns(currentAttempt: UUID(), generation: 7, displayed: checkpoint, current: checkpoint))
        #expect(!notice.owns(currentAttempt: attempt, generation: 8, displayed: checkpoint, current: checkpoint))
        #expect(!notice.owns(currentAttempt: attempt, generation: 7, displayed: checkpoint, current: nil))
        var updated = checkpoint
        updated.progress = 113
        #expect(!notice.owns(currentAttempt: attempt, generation: 7, displayed: checkpoint, current: updated))
        #expect(DiscoverNavigationPolicy.continueWatchingRoute(for: .init(id: checkpoint.mediaId, type: .series,
            title: checkpoint.title, episodeId: checkpoint.episodeId, seasonNumber: 2, episodeNumber: 4)).initialAction == .none)
    }

    #if os(visionOS)
    @Test func resumeRecoveryShowsWhatFailedAndBothActionsAtLargestText() throws {
        let output = ProcessInfo.processInfo.environment["VPSTUDIO_HOME_RESUME_RECOVERY_RENDER"]
        var actions = 0
        let cases: [(SavedResumeSourceFailure, String)] = [(.noReadyCopy, "no-ready-copy"), (.historyUnavailable, "unread-position")]
        for (failure, name) in cases {
            for size: DynamicTypeSize in [.large, .accessibility5] {
                let view = ResumeReadyLinkRecovery(subject: "Night Shift · S02E04", failure: failure,
                    onRetry: { actions += 1 }, onDetails: { actions += 1 }, onDismiss: { actions += 1 })
                    .padding(20).frame(width: 580)
                    .background(Color(red: 0.08, green: 0.12, blue: 0.19))
                    .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
                let image = try #require(ImageRenderer(content: view).uiImage)
                #expect(Int(image.size.width.rounded()) == 580 && image.size.height > 150)
                if let output {
                    let file = URL(fileURLWithPath: output).appendingPathComponent("\(name)-\(size.isAccessibilitySize ? "ax5" : "standard").png")
                    try #require(image.pngData()).write(to: file)
                }
            }
        }
        #expect(actions == 0)
        #expect(SavedResumeSourceFailure.noReadyCopy.retryTitle(isStartingOver: false) == "Check Again")
        #expect(SavedResumeSourceFailure.historyUnavailable.retryTitle(isStartingOver: false) == "Retry Resume")
        #expect(!SavedResumeSourceFailure.historyUnavailable.positionStatus.contains("saved"))
    }
    #endif

    private enum ShelfReadFailure: Error {
        case unavailable
    }

    private actor SensitiveRowsGate {
        private var didStart = false
        private var isOpen = false
        private var startWaiters: [CheckedContinuation<Void, Never>] = []
        private var releaseWaiter: CheckedContinuation<Void, Never>?

        func waitUntilStarted() async {
            if didStart { return }
            await withCheckedContinuation { continuation in
                startWaiters.append(continuation)
            }
        }

        func waitForOpen() async {
            didStart = true
            let waiters = startWaiters
            startWaiters.removeAll(keepingCapacity: false)
            waiters.forEach { $0.resume() }
            if isOpen { return }
            await withCheckedContinuation { continuation in
                if isOpen {
                    continuation.resume()
                } else {
                    releaseWaiter = continuation
                }
            }
        }

        func open() {
            isOpen = true
            releaseWaiter?.resume()
            releaseWaiter = nil
        }
    }

    private static func waitUntil(
        timeout: Duration = .milliseconds(5000),
        _ condition: @MainActor () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            guard ContinuousClock.now < deadline else {
                Issue.record("waitUntil timed out after \(timeout)")
                return
            }
            await Task.yield()
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    private func makeDB() async throws -> DatabaseManager {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let db = try DatabaseManager(inMemoryNamed: "discover-test-\(UUID().uuidString)")
        try await db.migrate()
        return db
    }

    private func seedHistory(db: DatabaseManager, mediaId: String, title: String, progress: Double, duration: Double, completed: Bool) async throws {
        let item = MediaItem(
            id: mediaId, type: .movie, title: title, year: 2025,
            posterPath: "/poster.jpg", backdropPath: nil, overview: nil,
            genres: [], imdbRating: 7.0, runtime: 120, status: nil,
            tmdbId: 100, lastFetched: Date()
        )
        try await db.saveMediaItem(item)

        let history = WatchHistory(
            id: "\(mediaId)-history",
            mediaId: mediaId,
            episodeId: nil,
            title: title,
            progress: progress,
            duration: duration,
            quality: nil,
            debridService: nil,
            streamURL: nil,
            watchedAt: Date(),
            isCompleted: completed
        )
        try await db.saveWatchHistory(history)
    }

    @Test func continueWatchingLoadsInProgressItems() async throws {
        let db = try await makeDB()
        try await seedHistory(db: db, mediaId: "tt1234567", title: "Test Movie", progress: 3600, duration: 7200, completed: false)

        let vm = DiscoverViewModel(database: db)
        await vm.loadContinueWatching()

        #expect(vm.continueWatching.count == 1)
        #expect(vm.continueWatching.first?.preview.title == "Test Movie")
    }

    @Test(arguments: [false, true])
    func artworkCacheFailureKeepsCurrentAndColdResumeCards(warm: Bool) async throws {
        let db = try await makeDB()
        try await seedHistory(db: db, mediaId: "movie-tmdb-100", title: "Saved Movie",
            progress: 180, duration: 900, completed: false)
        let series = "series-tmdb-502"
        try await db.saveMediaItem(.init(id: series, type: .series, title: "Night Shift",
            posterPath: "/series.jpg", backdropPath: "/series-wide.jpg", tmdbId: 502))
        let episode = Episode(id: "502-s2e4", mediaId: series, seasonNumber: 2, episodeNumber: 4, title: "Late Arrival")
        try await db.saveWatchHistory(.init(id: "episode-progress", mediaId: series, episodeId: episode.id,
            title: "Night Shift", progress: 75, duration: 600, watchedAt: Date(), isCompleted: false),
            catalogEpisode: episode)
        let untargetedSeries = "series-tmdb-901"
        try await db.saveMediaItem(.init(id: untargetedSeries, type: .series, title: "Unspecified Episode", tmdbId: 901))
        try await db.saveWatchHistory(.init(id: "series-level-history", mediaId: untargetedSeries,
            title: "Unspecified Episode", progress: 90, duration: 600, watchedAt: Date(), isCompleted: false))

        let model = DiscoverViewModel(database: db)
        if warm {
            await model.loadContinueWatching()
            #expect(model.continueWatching.count == 2)
            #expect(model.continueWatching.first { $0.preview.type == .series }?.preview.backdropPath == "/series-wide.jpg")
        }
        var movie = try #require(try await db.fetchWatchHistory().first { $0.episodeId == nil && $0.title == "Saved Movie" })
        movie.progress = 217
        movie.watchedAt = movie.watchedAt.addingTimeInterval(10)
        try await db.saveWatchHistory(movie)
        let savedBeforeRead = try await db.fetchWatchHistory()
        try await db.writeInTransaction { try $0.execute(sql: "ALTER TABLE media_cache RENAME TO qa_held_media_cache") }

        await model.loadContinueWatching()
        #expect(model.continueWatchingReadIssue == nil)
        #expect(model.continueWatching.count == 2)
        let movieCard = try #require(model.continueWatching.first { $0.preview.type == .movie })
        let episodeCard = try #require(model.continueWatching.first { $0.preview.type == .series })
        #expect(movieCard.preview.title == "Saved Movie" && WatchProgressResumePolicy.resumeTime(for: movieCard.history) == 217)
        #expect(episodeCard.preview.title == "Night Shift" && WatchProgressResumePolicy.resumeTime(for: episodeCard.history) == 75)
        #expect(episodeCard.preview.episodeId == episode.id && episodeCard.preview.seasonNumber == 2
            && episodeCard.preview.episodeNumber == 4)
        #expect(movieCard.preview.posterPath == (warm ? "/poster.jpg" : nil))
        #expect(episodeCard.preview.backdropPath == (warm ? "/series-wide.jpg" : nil))
        #expect(try await db.fetchWatchHistory() == savedBeforeRead)

        try await db.writeInTransaction { try $0.execute(sql: "ALTER TABLE qa_held_media_cache RENAME TO media_cache") }
        try await db.saveMediaItem(.init(id: series, type: .series, title: "Night Shift",
            backdropPath: "/recovered-wide.jpg", tmdbId: 502))
        await model.loadContinueWatching()
        #expect(model.continueWatching.first { $0.preview.type == .series }?.preview.backdropPath == "/recovered-wide.jpg")
        #expect(model.continueWatchingReadIssue == nil && model.continueWatching.count == 2)
        #expect(try await db.fetchWatchHistory() == savedBeforeRead)
    }

    @Test func continueWatchingResolvesOMDbHistoryIDToCanonicalCachedItem() async throws {
        let db = try await makeDB()
        try await db.saveMediaItem(
            MediaItem(
                id: "tt0133093",
                type: .movie,
                title: "The Matrix",
                year: 1999,
                posterPath: "/matrix.jpg",
                backdropPath: nil,
                overview: nil,
                genres: [],
                imdbRating: 8.7,
                runtime: 136,
                status: nil,
                tmdbId: nil,
                lastFetched: Date()
            )
        )
        try await db.saveWatchHistory(
            WatchHistory(
                id: "matrix-omdb-history",
                mediaId: "movie-omdb-tt0133093",
                episodeId: nil,
                title: "The Matrix",
                progress: 3600,
                duration: 7200,
                quality: nil,
                debridService: nil,
                streamURL: nil,
                watchedAt: Date(),
                isCompleted: false
            )
        )

        let vm = DiscoverViewModel(database: db)
        await vm.loadContinueWatching()

        #expect(vm.continueWatching.count == 1)
        #expect(vm.continueWatching.first?.preview.id == "movie-omdb-tt0133093")
        #expect(vm.continueWatching.first?.preview.title == "The Matrix")
    }

    @Test func continueWatchingDedupesHistoryRowsAfterAliasResolution() async throws {
        let db = try await makeDB()
        try await db.saveMediaItem(
            MediaItem(
                id: "tt0133093",
                type: .movie,
                title: "The Matrix",
                year: 1999,
                posterPath: "/matrix.jpg",
                backdropPath: nil,
                overview: nil,
                genres: [],
                imdbRating: 8.7,
                runtime: 136,
                status: nil,
                tmdbId: nil,
                lastFetched: Date()
            )
        )
        let older = Date().addingTimeInterval(-60)
        let newer = Date()
        try await db.saveWatchHistory(
            WatchHistory(
                id: "matrix-imdb-history",
                mediaId: "tt0133093",
                episodeId: nil,
                title: "The Matrix",
                progress: 1200,
                duration: 7200,
                quality: nil,
                debridService: nil,
                streamURL: nil,
                watchedAt: older,
                isCompleted: false
            )
        )
        try await db.saveWatchHistory(
            WatchHistory(
                id: "matrix-omdb-history",
                mediaId: "movie-omdb-tt0133093",
                episodeId: nil,
                title: "The Matrix",
                progress: 3600,
                duration: 7200,
                quality: nil,
                debridService: nil,
                streamURL: nil,
                watchedAt: newer,
                isCompleted: false
            )
        )

        let vm = DiscoverViewModel(database: db)
        await vm.loadContinueWatching()

        #expect(vm.continueWatching.count == 1)
        #expect(vm.continueWatching.first?.preview.continueWatchingRowID == "movie-omdb-tt0133093")
        #expect(vm.continueWatching.first?.history.mediaId == "movie-omdb-tt0133093")
    }

    @Test func continueWatchingCarriesEpisodeContextIntoPreview() async throws {
        let db = try await makeDB()
        let item = MediaItem(
            id: "ttyoungpope", type: .series, title: "The Young Pope", year: 2016,
            posterPath: "/poster.jpg", backdropPath: nil, overview: nil,
            genres: [], imdbRating: 8.0, runtime: 60, status: nil,
            tmdbId: 123, lastFetched: Date()
        )
        try await db.saveMediaItem(item)

        let history = WatchHistory(
            id: "ttyoungpope-123-s2e5-history",
            mediaId: "ttyoungpope",
            episodeId: "123-s2e5",
            title: "Episode 5",
            progress: 1200,
            duration: 3600,
            quality: nil,
            debridService: nil,
            streamURL: nil,
            watchedAt: Date(),
            isCompleted: false
        )
        try await db.saveWatchHistory(history)

        let vm = DiscoverViewModel(database: db)
        await vm.loadContinueWatching()

        #expect(vm.continueWatching.count == 1)
        #expect(vm.continueWatching.first?.preview.episodeId == "123-s2e5")
    }

    @Test func continueWatchingUsesOnlyTheMatchingCachedEpisodeForTitleAndStill() async throws {
        let db = try await makeDB()
        let series = "series-tmdb-123"
        let otherSeries = "series-tmdb-456"
        for (id, title, tmdbID) in [(series, "Observatory", 123), (otherSeries, "Other Show", 456)] {
            try await db.saveMediaItem(MediaItem(
                id: id, type: .series, title: title, year: nil, posterPath: nil, backdropPath: "/show.jpg",
                overview: nil, genres: [], imdbRating: nil, runtime: nil, status: nil, tmdbId: tmdbID, lastFetched: Date()
            ))
        }
        try await db.saveEpisodes([
            Episode(id: "123-s1e5", mediaId: series, seasonNumber: 1, episodeNumber: 5,
                title: "  Rising Signal  ", overview: nil, airDate: nil, stillPath: "/rising.jpg", runtime: nil),
            Episode(id: "123-s2e5", mediaId: series, seasonNumber: 2, episodeNumber: 5,
                title: "Quiet Skies", overview: nil, airDate: nil, stillPath: "/quiet.jpg", runtime: nil),
            Episode(id: "123-s3e5", mediaId: series, seasonNumber: 1, episodeNumber: 5,
                title: "Wrong season", overview: nil, airDate: nil, stillPath: "/wrong-season.jpg", runtime: nil),
            Episode(id: "tt2345678", mediaId: otherSeries, seasonNumber: 2, episodeNumber: 5,
                title: "Wrong show", overview: nil, airDate: nil, stillPath: "/wrong-show.jpg", runtime: nil),
            Episode(id: "tt3456789", mediaId: series, seasonNumber: 4, episodeNumber: 5,
                title: "Midnight Camera", overview: nil, airDate: nil, stillPath: "/midnight.jpg", runtime: nil),
        ])
        let checkpoints = ["123-s1e5": 400.0, "123-s2e5": 500, "123-s3e5": 600, "tt2345678": 700, "tt3456789": 800]
        // Validate every artwork mapping while that episode is the most
        // recently played, without requiring duplicate cards on one shelf.
        let vm = DiscoverViewModel(database: db)
        var rows: [String: DiscoverContinueWatchingRow] = [:]
        for (offset, episodeID) in checkpoints.keys.sorted().enumerated() {
            let progress = try #require(checkpoints[episodeID])
            try await db.saveWatchHistory(WatchHistory(id: "history-\(episodeID)", mediaId: series,
                episodeId: episodeID, title: "Observatory", progress: progress, duration: 3_600,
                watchedAt: Date(timeIntervalSince1970: 1700000000 + Double(offset)), isCompleted: false))
            await vm.loadContinueWatching()
            #expect(vm.continueWatching.count == 1)
            let row = try #require(vm.continueWatching.first)
            let key = try #require(row.preview.episodeId)
            rows[key] = row
        }
        #expect(rows.count == 5)
        #expect(rows["123-s1e5"]?.preview.episodeTitle == "Rising Signal")
        #expect(rows["123-s1e5"]?.preview.episodeStillURL?.path == "/t/p/w500/rising.jpg")
        #expect(rows["123-s2e5"]?.preview.episodeTitle == "Quiet Skies")
        #expect(rows["123-s2e5"]?.preview.episodeStillURL?.path == "/t/p/w500/quiet.jpg")
        let matchedOpaque = try #require(rows["episode-omdb-tt3456789"])
        #expect(matchedOpaque.preview.episodeTitle == "Midnight Camera")
        #expect(matchedOpaque.preview.seasonNumber == 4)
        #expect(matchedOpaque.preview.episodeStillURL?.path == "/t/p/w500/midnight.jpg")
        #expect(rows["123-s3e5"]?.preview.seasonNumber == 3)
        #expect(rows["123-s3e5"]?.preview.episodeStillURL == nil)
        let wrongSeries = try #require(rows["episode-omdb-tt2345678"])
        #expect(wrongSeries.preview.episodeTitle == nil)
        #expect(wrongSeries.preview.episodeStillURL == nil)
        for (episodeID, progress) in checkpoints {
            let canonical = IMDbIdentifierPolicy.canonicalEpisodeID(from: episodeID) ?? episodeID
            #expect(rows[canonical]?.history.progress == progress)
        }
    }

    @Test func latestPlaybackOwnsOneSeriesSlotEvenWhenRewatchingAnEarlierEpisode() async throws {
        let db = try await makeDB()
        let model = DiscoverViewModel(database: db)
        let series = "series-tmdb-123"
        func save(_ episode: Int, at time: Double, completed: Bool = false) async throws {
            try await db.saveWatchHistory(WatchHistory(id: "h-\(episode)-\(time)", mediaId: series,
                episodeId: "123-s2e\(episode)", title: "Orbit", progress: completed ? 1200 : 420, duration: 1200,
                watchedAt: Date(timeIntervalSince1970: time), isCompleted: completed))
            await model.loadContinueWatching()
        }
        try await save(5, at: 1000)
        try await save(6, at: 2000)
        #expect(model.continueWatching.map(\.preview.episodeNumber) == [6])
        #expect(try await db.fetchWatchHistory(limit: 10).count == 2)
        try await save(6, at: 3000, completed: true)
        #expect(model.continueWatching.isEmpty)
        try await save(4, at: 4000)
        #expect(model.continueWatching.map(\.preview.episodeNumber) == [4])
    }

    @Test func continueWatchingExcludesCompletedItems() async throws {
        let db = try await makeDB()
        try await seedHistory(db: db, mediaId: "tt1111111", title: "Finished Movie", progress: 7000, duration: 7200, completed: true)

        let vm = DiscoverViewModel(database: db)
        await vm.loadContinueWatching()

        #expect(vm.continueWatching.isEmpty)
    }

    @Test func newerCompletionsDoNotDisplaceAnOlderEpisodeCheckpoint() async throws {
        let db = try await makeDB()
        let seriesID = "series-tmdb-420"
        let episodeID = "420-s3e4"
        let older = Date(timeIntervalSince1970: 1_700_000_000)
        let episode = Episode(id: episodeID, mediaId: seriesID, seasonNumber: 3, episodeNumber: 4,
                              title: "Second Signal", stillPath: "/second-signal.jpg")
        try await db.saveWatchHistory(
            WatchHistory(id: "paused-episode", mediaId: seriesID, episodeId: episodeID, title: "Observatory",
                         progress: 327, duration: 0, watchedAt: older, isCompleted: false),
            catalogEpisode: episode
        )
        for index in 0..<31 {
            try await db.saveWatchHistory(WatchHistory(id: "finished-\(index)", mediaId: "movie-tmdb-\(500 + index)",
                title: "Finished \(index)", progress: 100, duration: 100,
                watchedAt: older.addingTimeInterval(Double(index + 1)), isCompleted: true))
        }
        let activity = try await db.fetchWatchHistory(limit: 20)
        #expect(activity.count == 20 && activity.allSatisfy(\.isCompleted))

        let model = DiscoverViewModel(database: db)
        await model.loadContinueWatching()
        let row = try #require(model.continueWatching.first)
        #expect(model.continueWatching.count == 1)
        #expect(row.preview.episodeId == episodeID && row.preview.seasonNumber == 3 && row.preview.episodeNumber == 4)
        #expect(row.preview.episodeTitle == "Second Signal")
        #expect(WatchProgressResumePolicy.resumeTime(for: row.history) == 327)
        #expect(row.history.duration == 0 && !row.history.isCompleted)
        #expect(try await db.fetchCompletedWatchHistory().count == 31)
    }

    @Test func unfinishedHistoryScansPastIneligiblePagesAtTiedTimestampsAndFillsTheShelf() async throws {
        let db = try await makeDB()
        let baseline = Date(timeIntervalSince1970: 1_700_000_000)
        for index in 0..<13 {
            try await db.saveWatchHistory(WatchHistory(id: "eligible-\(index)", mediaId: "movie-tmdb-\(600 + index)",
                title: "Paused \(index)", progress: 80, duration: 200,
                watchedAt: baseline.addingTimeInterval(Double(index)), isCompleted: false))
        }
        let latest = baseline.addingTimeInterval(1_000)
        for index in 0..<63 {
            // These are valid persisted history rows, but not visible cards.
            let (title, progress): (String, Double) = switch index % 3 {
            case 0: ("Quick start", 2)
            case 1: ("Past completion threshold", 95)
            default: (" \t ", 40)
            }
            try await db.saveWatchHistory(WatchHistory(id: "excluded-\(index)", mediaId: "movie-tmdb-\(700 + index)",
                title: title, progress: progress, duration: 100, watchedAt: latest, isCompleted: false))
        }
        var cursor: LibraryHistoryCursor?
        var scannedIDs: [String] = []
        for _ in 0..<4 {
            let page = try await db.fetchUnfinishedWatchHistoryBatch(after: cursor)
            scannedIDs += page.records.map(\.id)
            cursor = page.next
            if cursor == nil { break }
        }
        // Numeric ineligibility belongs in the database window;
        // blank titles still require checking real cached metadata.
        #expect(scannedIDs.count == 34 && Set(scannedIDs).count == 34)
        #expect(cursor == nil)

        let model = DiscoverViewModel(database: db)
        await model.loadContinueWatching()
        #expect(model.continueWatching.map(\.history.id) == (3...12).reversed().map { "eligible-\($0)" })
        #expect(try await db.fetchWatchHistory(limit: 100).count == 76)
    }

    @Test func deepContinueWatchingReadsOnlyPossibleCheckpointsWithoutTrimmingHistory() async throws {
        let db = try await makeDB()
        let old = Date(timeIntervalSince1970: 1_700_000_000)
        let latest = old.addingTimeInterval(120)
        let rejectedCount = 1_200
        let wanted = (0..<12).map { "saved-cut-\(100 + $0)" }
        try await db.writeInTransaction { database in
            for (index, id) in wanted.enumerated() {
                // A timestamp tie must still keep whole rows in ID order.
                try WatchHistory(id: id, mediaId: "movie-tmdb-\(1_000 + index)", title: "Saved Cut \(index)",
                    progress: index == 11 ? 15 : 45, duration: index == 11 ? 0 : 90,
                    watchedAt: old, isCompleted: false).insert(database)
            }
            for index in 0..<rejectedCount {
                let timing: (Double, Double) = switch index % 4 {
                case 0: (14.999, 70) // Resume needs 15 seconds even with useful percentage.
                case 1: (20, 1_000) // Exactly 2% is not Continue Watching.
                case 2: (90, 100) // The completion threshold is exclusive.
                default: (30, 0) // Otherwise eligible, but explicitly marked watched.
                }
                try WatchHistory(id: "omitted-\(index)", mediaId: "movie-tmdb-\(8_000 + index)", title: "Earlier Activity \(index)",
                    progress: timing.0, duration: timing.1, watchedAt: latest, isCompleted: index % 4 == 3).insert(database)
            }
        }

        let expected = Array(wanted.reversed())
        var cursor: LibraryHistoryCursor?
        var scanned: [String] = []
        var reads = 0
        repeat {
            let page = try await db.fetchUnfinishedWatchHistoryBatch(after: cursor)
            scanned += page.records.map(\.id)
            cursor = page.next
            reads += 1
        } while cursor != nil && reads < 64
        #expect(scanned == expected)
        #expect(reads == 1 && cursor == nil)
        let clock = ContinuousClock()
        let started = clock.now
        let model = DiscoverViewModel(database: db)
        await model.loadContinueWatching()
        let elapsed = started.duration(to: clock.now)
        print("QA_CONTINUE_WATCHING reads=\(reads) scanned=\(scanned.count) shelf=\(model.continueWatching.count) elapsed=\(elapsed)")
        #expect(model.continueWatching.map(\.history.id) == Array(expected.prefix(10)))
        #expect(model.continueWatching.first?.history.duration == 0)
        #expect(WatchProgressResumePolicy.resumeTime(for: model.continueWatching.first?.history) == 15)
        #expect(try await db.fetchWatchHistory(limit: rejectedCount + wanted.count + 1).count == rejectedCount + wanted.count)
    }

    @Test func continueWatchingExcludesNearlyFinished() async throws {
        let db = try await makeDB()
        // 96% progress exceeds the shared completion threshold.
        try await seedHistory(db: db, mediaId: "tt2222222", title: "Almost Done", progress: 6912, duration: 7200, completed: false)

        let vm = DiscoverViewModel(database: db)
        await vm.loadContinueWatching()

        #expect(vm.continueWatching.isEmpty)
    }

    @Test func continueWatchingExcludesBarelyScrubbed() async throws {
        let db = try await makeDB()
        // 1% progress — should be excluded (<2% threshold)
        try await seedHistory(db: db, mediaId: "tt3333333", title: "Barely Started", progress: 72, duration: 7200, completed: false)

        let vm = DiscoverViewModel(database: db)
        await vm.loadContinueWatching()

        #expect(vm.continueWatching.isEmpty)
    }

    @Test func continueWatchingEmptyWhenNoHistory() async throws {
        let db = try await makeDB()

        let vm = DiscoverViewModel(database: db)
        await vm.loadContinueWatching()

        #expect(vm.continueWatching.isEmpty)
    }

    @Test(arguments: [false, true])
    func unreadShelfKeepsTheLastConfirmedCardsAndRetriesTheSameHistory(preload: Bool) async throws {
        let db = try await makeDB()
        try await db.saveWatchHistory(WatchHistory(id: "night-shift-ep4", mediaId: "series-tmdb-5", episodeId: "5-s2e4",
            title: "Night Shift", progress: 75, duration: 600, watchedAt: Date(), isCompleted: false))
        let stored = try #require(try await db.fetchWatchHistory().first)
        let model = DiscoverViewModel(database: db)
        if preload { await model.loadContinueWatching() }
        #expect(!model.continueWatchingNeedsRetry)

        try await db.writeInTransaction { db in
            try db.execute(sql: "ALTER TABLE watch_history RENAME TO qa_held_watch_history")
        }
        await model.loadContinueWatching()
        #expect(model.continueWatchingNeedsRetry)
        #expect(model.error == nil)
        #expect(model.continueWatching.map(\.history) == (preload ? [stored] : []))

        try await db.writeInTransaction { db in
            try db.execute(sql: "ALTER TABLE qa_held_watch_history RENAME TO watch_history")
        }
        await model.loadContinueWatching()
        #expect(!model.continueWatchingNeedsRetry)
        #expect(model.continueWatching.map(\.history) == [stored])
        #expect(model.continueWatching.first?.preview.episodeNumber == 4)
        #expect(model.continueWatching.first?.preview.seasonNumber == 2)
        #expect(WatchProgressResumePolicy.resumeTime(for: model.continueWatching.first?.history) == 75)
        #expect(try await db.fetchWatchHistory() == [stored])
    }

    @Test func successfulEmptyRetryAlsoClearsTheNotice() async throws {
        let db = try await makeDB()
        let model = DiscoverViewModel(database: db)
        try await db.writeInTransaction { db in
            try db.execute(sql: "ALTER TABLE watch_history RENAME TO qa_held_watch_history")
        }
        await model.loadContinueWatching()
        #expect(model.continueWatchingNeedsRetry && model.continueWatching.isEmpty)
        model.handleSensitiveDataReset()
        #expect(!model.continueWatchingNeedsRetry)
        await model.loadContinueWatching()
        #expect(model.continueWatchingNeedsRetry)
        try await db.writeInTransaction { db in
            try db.execute(sql: "ALTER TABLE qa_held_watch_history RENAME TO watch_history")
        }
        await model.loadContinueWatching()
        #expect(!model.continueWatchingNeedsRetry && model.continueWatching.isEmpty)
    }

    @Test(arguments: ["reset", "navigation", "cancelled"])
    func obsoleteReadFailureCannotPublishARetryNotice(reason: String) async throws {
        let db = try await makeDB()
        let gate = SensitiveRowsGate()
        var ownsShelf = true
        let model = DiscoverViewModel(database: db, continueWatchingRowsLoader: { _ in
            await gate.waitForOpen()
            throw ShelfReadFailure.unavailable
        })
        let load = Task { @MainActor in await model.loadContinueWatching(canPublish: { ownsShelf }) }
        await gate.waitUntilStarted()
        switch reason {
        case "reset": model.handleSensitiveDataReset()
        case "navigation": ownsShelf = false
        default: load.cancel()
        }
        await gate.open()
        await load.value
        #expect(!model.continueWatchingNeedsRetry && model.continueWatching.isEmpty)
    }

    #if os(visionOS)
    @Test(arguments: [false, true])
    func shelfRetryNoticeRendersAtStandardAndLargestText(hasRetainedCards: Bool) throws {
        let width: CGFloat = hasRetainedCards ? 440 : 680
        let size: DynamicTypeSize = hasRetainedCards ? .accessibility5 : .large
        var attempts = 0
        let notice = ContinueWatchingReadNotice(hasRetainedCards: hasRetainedCards, retry: { attempts += 1 })
            .padding(12)
            .frame(width: width)
            .background(.black)
            .environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, size)
        let renderer = ImageRenderer(content: notice)
        renderer.scale = 2
        let image = try #require(renderer.uiImage)
        #expect(image.size.width == width && image.size.height > 50)
        #expect(attempts == 0)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_PROGRESSIVE_OUTPUT"] {
            let file = hasRetainedCards ? "continue-watching-retry-retained-largest.png" : "continue-watching-retry-cold-standard.png"
            try #require(image.pngData()).write(to: URL(fileURLWithPath: output).appendingPathComponent(file))
        }
    }
    #endif

    @Test func continueWatchingLimitsTo10() async throws {
        let db = try await makeDB()

        for i in 0..<15 {
            try await seedHistory(
                db: db,
                mediaId: "tt\(String(format: "%07d", i))",
                title: "Movie \(i)",
                progress: 3600,
                duration: 7200,
                completed: false
            )
        }

        let vm = DiscoverViewModel(database: db)
        await vm.loadContinueWatching()

        #expect(vm.continueWatching.count == 10)
    }

    @Test func sensitiveResetClearsRetainedPersonalizationImmediately() {
        let vm = DiscoverViewModel(metadataService: UnconfiguredMetadataProvider())
        let history = WatchHistory(
            id: "retained-history",
            mediaId: "movie-omdb-tt1234567",
            episodeId: nil,
            title: "Retained title",
            progress: 120,
            duration: 240,
            quality: nil,
            debridService: nil,
            streamURL: nil,
            watchedAt: Date(),
            isCompleted: false
        )
        let preview = Fixtures.mediaPreview(id: history.mediaId, type: .movie)
        vm.continueWatching = [(history, preview)]
        vm.trendingMovies = [preview]
        vm.featuredBackdrops = [preview]
        vm.aiRecommendations = [AIMovieRecommendation(
            title: "Personalized title",
            year: 2026,
            type: .movie,
            reason: "Based on viewing history",
            imdbId: "tt1234567",
            tmdbId: nil
        )]
        vm.aiHeroPreview = preview
        vm.hasPerformedInitialLoad = true
        #expect(vm.discoverySemantics == .unavailable)

        vm.handleSensitiveDataReset()

        #expect(vm.continueWatching.isEmpty)
        #expect(vm.trendingMovies.isEmpty)
        #expect(vm.featuredBackdrops.isEmpty)
        #expect(vm.aiRecommendations.isEmpty)
        #expect(vm.aiHeroPreview == nil)
        #expect(!vm.isLoadingAIRecommendations)
        #expect(!vm.hasPerformedInitialLoad)
        #expect(vm.discoverySemantics == .curatedSnapshot)
    }

    @Test func preResetContinueWatchingTaskCannotRepublishStaleRows() async {
        let db = try? await makeDB()
        guard let db else {
            Issue.record("Failed to create test database")
            return
        }
        let gate = SensitiveRowsGate()
        let staleHistory = WatchHistory(
            id: "stale-history",
            mediaId: "movie-omdb-tt7654321",
            episodeId: nil,
            title: "Stale title",
            progress: 120,
            duration: 240,
            quality: nil,
            debridService: nil,
            streamURL: nil,
            watchedAt: Date(),
            isCompleted: false
        )
        let stalePreview = Fixtures.mediaPreview(id: staleHistory.mediaId, type: .movie)
        let vm = DiscoverViewModel(
            database: db,
            continueWatchingRowsLoader: { _ in
                await gate.waitForOpen()
                return [(staleHistory, stalePreview)]
            }
        )

        let loadTask = Task { @MainActor in
            await vm.loadContinueWatching()
        }
        await gate.waitUntilStarted()

        vm.handleSensitiveDataReset()
        #expect(vm.continueWatching.isEmpty)
        await gate.open()
        await loadTask.value

        #expect(vm.continueWatching.isEmpty)
    }

    @Test func hiddenShelfReadChecksItsOwnerAgainBeforePublishing() async throws {
        let db = try await makeDB()
        let gate = SensitiveRowsGate()
        let history = WatchHistory(id: "hidden", mediaId: "movie-omdb-tt7654321", title: "Hidden title",
            progress: 120, duration: 240, watchedAt: Date(), isCompleted: false)
        let preview = Fixtures.mediaPreview(id: history.mediaId, type: .movie)
        let model = DiscoverViewModel(database: db, continueWatchingRowsLoader: { _ in
            await gate.waitForOpen()
            return [(history, preview)]
        })
        var ownsHiddenBrowser = true
        let load = Task { @MainActor in await model.loadContinueWatching(canPublish: { ownsHiddenBrowser }) }
        await gate.waitUntilStarted()
        ownsHiddenBrowser = false
        await gate.open()
        await load.value
        #expect(model.continueWatching.isEmpty)

        await model.loadContinueWatching()
        #expect(model.continueWatching.first?.history.id == history.id)
    }

    @Test func discoverWorkspaceAndInjectedOverrideClearOnResetBeforeOptionalWork() throws {
        let repositoryRoot = TestSourceTree.url(#filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = try String(
            contentsOf: repositoryRoot.appendingPathComponent("VPStudio/Views/Windows/ContentView.swift"),
            encoding: .utf8
        )
        let resetHandler = try #require(source.range(of: ".onReceive(NotificationCenter.default.publisher(for: .appDidResetAllData)"))
        let tail = source[resetHandler.lowerBound...]
        let clear = try #require(tail.range(of: "discoverViewModelOverride?.handleSensitiveDataReset()"))
        let optionalWorkGuard = try #require(tail.range(of: "guard !disablesAutomaticTasks else { return }"))

        #expect(clear.lowerBound < optionalWorkGuard.lowerBound)
        let appState = try String(contentsOf: repositoryRoot.appendingPathComponent("VPStudio/App/AppState.swift"),
                                  encoding: .utf8)
        let appReset = try #require(appState.range(of: "// Clear in-memory state"))
        let resetBody = appState[appReset.lowerBound...]
        let clearWorkspace = try #require(resetBody.range(of: "discoverViewModel.handleSensitiveDataReset()"))
        let replaceWorkspace = try #require(resetBody.range(of: "discoverViewModel = DiscoverViewModel()"))
        #expect(clearWorkspace.lowerBound < replaceWorkspace.lowerBound)
    }

    @Test func activeDiscoverResetCancelsStaleMetadataHistoryAndResumeTasks() throws {
        let repositoryRoot = TestSourceTree.url(#filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = try String(
            contentsOf: repositoryRoot.appendingPathComponent("VPStudio/Views/Windows/Discover/DiscoverView.swift"),
            encoding: .utf8
        )
        let resetHandler = try #require(source.range(of: ".onReceive(NotificationCenter.default.publisher(for: .appDidResetAllData)"))
        let tail = source[resetHandler.lowerBound...]
        let end = try #require(tail.range(of: ".onDisappear"))
        let resetBlock = tail[..<end.lowerBound]

        #expect(resetBlock.contains("metadataReloadTask?.cancel()"))
        #expect(resetBlock.contains("tasteProfileRefreshTask?.cancel()"))
        #expect(source.contains("appState.browserTasteRatings.ratings"))
        let appState = try String(contentsOf: repositoryRoot.appendingPathComponent("VPStudio/App/AppState.swift"), encoding: .utf8)
        let dataReset = try #require(appState.range(of: "func resetAllData() async throws {"))
        let dataResetBody = appState[dataReset.upperBound...]
        let firstSuspension = try #require(dataResetBody.range(of: "\n        await "))
        let eagerReset = dataResetBody[..<firstSuspension.lowerBound]
        let resetStarts = try #require(eagerReset.range(of: "isResettingAllData = true"))
        let ratingsCleared = try #require(eagerReset.range(of: "browserTasteRatings.reset()"))
        #expect(resetStarts.lowerBound < ratingsCleared.lowerBound)
        #expect(resetBlock.contains("cancelContinueWatchingResume()"))

        let cancelStart = try #require(source.range(of: "private func cancelContinueWatchingResume("))
        let clearStart = try #require(source.range(of: "private func clearContinueWatchingResumeState("))
        let endOfClear = try #require(source.range(of: "private enum ContinueWatchingChange"))
        #expect(source[cancelStart.lowerBound..<clearStart.lowerBound].contains("continueWatchingResumeTask?.cancel()"))
        #expect(source[cancelStart.lowerBound..<clearStart.lowerBound].contains("clearContinueWatchingResumeState(for: attemptID)"))
        #expect(source[clearStart.lowerBound..<endOfClear.lowerBound].contains("resumingItemID = nil"))
    }

    @Test func lateDatabaseConfigurationRefreshesContinueWatchingAfterInitialLoad() async throws {
        let db = try await makeDB()
        try await seedHistory(
            db: db,
            mediaId: "tt7654321",
            title: "Configured Late",
            progress: 1800,
            duration: 7200,
            completed: false
        )

        let vm = DiscoverViewModel()
        vm.hasPerformedInitialLoad = true
        vm.configure(database: db)
        try await Self.waitUntil(timeout: .seconds(8)) { vm.continueWatching.count == 1 }

        #expect(vm.continueWatching.count == 1)
        #expect(vm.continueWatching.first?.preview.title == "Configured Late")
    }

    @Test func continueWatchingNavigationUsesResumePlaybackIntent() {
        let preview = MediaPreview(
            id: "ttyoungpope",
            type: .series,
            title: "The Young Pope",
            year: 2016,
            posterPath: "/poster.jpg",
            backdropPath: nil,
            imdbRating: 8.0,
            tmdbId: 123,
            episodeId: "123-s2e5",
            seasonNumber: 2,
            episodeNumber: 5
        )

        let route = DiscoverNavigationPolicy.continueWatchingRoute(for: preview)

        #expect(route.preview == preview)
        #expect(route.initialAction == .none)
        #expect(route.id == "ttyoungpope-123-s2e5-none")
    }

    @Test func browseNavigationDoesNotAutoResumePlayback() {
        let preview = MediaPreview(
            id: "tt1234567",
            type: .movie,
            title: "Test Movie",
            year: 2025,
            posterPath: "/poster.jpg",
            backdropPath: nil,
            imdbRating: 7.0,
            tmdbId: 100
        )

        let route = DiscoverNavigationPolicy.browseRoute(for: preview)

        #expect(route.preview == preview)
        #expect(route.initialAction == .none)
        #expect(route.id == "tt1234567-none-none")
    }

    @Test func heroPlayNavigationRequestsBestCachedPlayback() {
        let preview = MediaPreview(
            id: "tt1234567",
            type: .movie,
            title: "Test Movie",
            year: 2025,
            posterPath: "/poster.jpg",
            backdropPath: "/backdrop.jpg",
            imdbRating: 7.0,
            tmdbId: 100
        )

        let route = DiscoverNavigationPolicy.playRoute(for: preview)

        #expect(route.preview == preview)
        #expect(route.initialAction == .playBestCached)
        #expect(route.id.hasPrefix("tt1234567-none-playBestCached-"))
        #expect(route.playbackRequest != nil)
        #expect(route.id != DiscoverNavigationPolicy.playRoute(for: preview).id)
    }

    @Test func browseNavigationRouteIncludesEpisodeContextWhenPresent() {
        let preview = MediaPreview(
            id: "ttseries",
            type: .series,
            title: "Test Series",
            year: 2026,
            posterPath: nil,
            backdropPath: nil,
            imdbRating: nil,
            tmdbId: 321,
            episodeId: "321-s1e2",
            seasonNumber: 1,
            episodeNumber: 2
        )

        let route = DiscoverNavigationPolicy.browseRoute(for: preview)

        #expect(route.preview == preview)
        #expect(route.initialAction == .none)
        #expect(route.id == "ttseries-321-s1e2-none")
    }

    @Test func continueWatchingArtworkIgnoresMissingCachedFrameFiles() throws {
        let mediaId = "continue-watching-artwork-\(UUID().uuidString)"
        let corruptMediaId = "continue-watching-corrupt-\(UUID().uuidString)"
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("continue-watching-artwork-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer {
            FrameCaptureService.removeFrame(mediaId: mediaId, episodeId: nil)
            FrameCaptureService.removeFrame(mediaId: corruptMediaId, episodeId: nil)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let validPath = try #require(FrameCaptureService.store(
            jpegData: Data([0xFF, 0xD8, 0xFF, 0xD9]),
            mediaId: mediaId,
            episodeId: nil
        ))
        let validFrame = URL(fileURLWithPath: validPath).resolvingSymlinksInPath()

        let corruptFrame = try #require(FrameCaptureService.fileURL(mediaId: corruptMediaId, episodeId: nil))
        try Data([0x00, 0x01, 0x02, 0x03]).write(to: corruptFrame)

        let directory = tempDir.appendingPathComponent("not-a-frame", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let outsideFrame = tempDir.appendingPathComponent("outside-frame.jpg")
        try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: outsideFrame)

        #expect(FrameCaptureService.storedFrame(from: nil) == nil)
        #expect(FrameCaptureService.storedFrame(from: "   ") == nil)
        #expect(FrameCaptureService.storedFrame(from: tempDir.appendingPathComponent("missing.jpg").path) == nil)
        #expect(FrameCaptureService.storedFrame(from: directory.path) == nil)
        #expect(FrameCaptureService.storedFrame(from: corruptFrame.path)?.jpegData() == nil)
        #expect(FrameCaptureService.storedFrame(from: outsideFrame.path) == nil)
        let valid = try #require(FrameCaptureService.storedFrame(from: " \(validFrame.path) "))
        #expect(valid.url == validFrame)
        #expect(valid.jpegData() == Data([0xFF, 0xD8, 0xFF, 0xD9]))
    }
}
