import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@Suite("Exact series episode restoration", .serialized)
@MainActor
struct SeriesEpisodeRestorationTests {
    private let mediaID = "series-omdb-tt2981000"
    private let old = Date(timeIntervalSince1970: 1_000)
    private let recent = Date(timeIntervalSince1970: 2_000)
    private let lastEpisodeID = "episode-omdb-tt9281001"
    private let oldEpisodeID = "episode-omdb-tt9281002"

    @Test func visibleSeasonIsSelectableBeforeBackgroundHistoryCanRestoreAChoice() async throws {
        let chosen = Episode(id: "episode-omdb-tt9281003", mediaId: mediaID, seasonNumber: 4, episodeNumber: 2)
        let (vm, db) = try await fixture(extraEpisode: chosen)
        await vm.loadDetail(preview: preview(), apiKey: "fixture")
        try await db.saveSeriesViewingPosition(.init(seasonNumber: 4, episodeNumber: 3, episodeID: lastEpisodeID,
            updatedAt: old), mediaId: mediaID)
        try await db.saveWatchHistory(.init(id: "held-progress", mediaId: mediaID, episodeId: chosen.id,
            title: "Night Shift", progress: 51, duration: 400, watchedAt: old.addingTimeInterval(-10),
            isCompleted: false), catalogEpisode: chosen)

        // Hold the actual SQLite read, not the provider or the main actor.
        let (entered, signal) = AsyncStream<Void>.makeStream()
        let release = DispatchSemaphore(value: 0)
        defer { release.signal(); signal.finish() }
        let writer = Task {
            try await db.writeInTransaction { _ in
                signal.yield()
                guard release.wait(timeout: .now() + 5) == .success else { throw URLError(.timedOut) }
            }
        }
        var entry = entered.makeAsyncIterator()
        _ = await entry.next()
        let load = Task { await vm.loadSeason(4, apiKey: "fixture") }
        try await waitUntil { vm.episodes.contains(chosen) }
        let visible = try #require(vm.episodes.first { $0.id == chosen.id })
        #expect(!vm.isLoading(.seasonEpisodes) && vm.isRestoringSeasonSelection)
        #expect(vm.firstEpisodeForUnstartedSeries == nil)
        #expect(vm.selectEpisodeFromVisibleGuide(visible))
        #expect(!vm.isRestoringSeasonSelection)
        #expect(vm.primaryPlaybackIdentity?.episodeID == visible.id)
        release.signal()
        try await writer.value
        await load.value
        #expect(vm.selectedEpisode == visible)
        #expect(vm.primaryPlaybackResumeTime == 51)
    }

    @Test func explicitEpisodeNeverBorrowsANeighborAtTheSameCoordinate() async throws {
        let (vm, db) = try await fixture()
        try await saveOldPosition(in: db)
        let requested = "episode-omdb-tt9281099"
        let bookmark = try await db.fetchSeriesViewingPosition(mediaId: mediaID)
        await vm.loadDetail(preview: preview(episodeID: requested, season: 4, episode: 3), apiKey: "fixture")
        #expect(vm.selectedSeason == 4 && vm.episodes.map(\.id) == [lastEpisodeID])
        #expect(vm.selectedEpisode == nil && vm.primaryPlaybackIdentity == nil)
        #expect(vm.unavailableEpisodeTarget?.id == requested)
        #expect(vm.episodeRailRestorationID == nil && !vm.torrentSearch.didSearch)
        #expect(vm.firstEpisodeForUnstartedSeries == nil)
        #expect(try await db.fetchSeriesViewingPosition(mediaId: mediaID) == bookmark)
    }

    @Test func staleCachedCoordinatesCannotOverrideAnExplicitEpisodeCard() async throws {
        let (vm, db) = try await fixture()
        try await db.saveEpisodes([Episode(id: lastEpisodeID, mediaId: mediaID, seasonNumber: 1, episodeNumber: 7)])
        #expect(try await db.fetchCachedEpisode(mediaId: mediaID, episodeId: lastEpisodeID)?.seasonNumber == 1)
        await vm.loadDetail(preview: preview(episodeID: lastEpisodeID, season: 4, episode: 3), apiKey: "fixture")
        #expect(vm.selectedSeason == 4 && vm.selectedEpisode?.episodeNumber == 3)
        #expect(vm.primaryPlaybackIdentity?.episodeID == lastEpisodeID)
        #expect(vm.unavailableEpisodeTarget == nil)
        #expect(vm.episodeRailRestorationID == lastEpisodeID)
    }

    @Test func renumberedSavedEpisodeDoesNotBecomeTheSelectedEpisode() async throws {
        let (vm, db) = try await fixture()
        let saved = SeriesViewingPosition(seasonNumber: 4, episodeNumber: 2, episodeID: lastEpisodeID, updatedAt: old)
        try await db.saveSeriesViewingPosition(saved, mediaId: mediaID)
        await vm.loadDetail(preview: preview(), apiKey: "fixture")
        #expect(vm.selectedSeason == 4)
        #expect(vm.selectedEpisode == nil && vm.primaryPlaybackIdentity == nil)
        #expect(vm.episodeRailRestorationID == nil)
        #expect(vm.firstEpisodeForUnstartedSeries == nil)
        #expect(try await db.fetchSeriesViewingPosition(mediaId: mediaID) == saved)
        let visible = try #require(vm.episodes.first)
        #expect(vm.selectEpisodeFromVisibleGuide(visible))
        #expect(vm.selectedEpisode == visible && vm.primaryPlaybackIdentity?.episodeID == visible.id)
        try await waitUntil {
            (try? await db.fetchSeriesViewingPosition(mediaId: mediaID))?.episodeNumber == visible.episodeNumber
        }
    }

    @Test func oneTapCanStillOpenTheGuideFirstEpisodeOfAnUnstartedSeries() async throws {
        let (vm, _) = try await fixture()
        await vm.loadDetail(preview: preview(), apiKey: "fixture")
        #expect(vm.selectedEpisode == nil)
        let first = try #require(vm.firstEpisodeForUnstartedSeries)
        #expect(first.id == oldEpisodeID)
        #expect(vm.selectEpisodeFromVisibleGuide(first))
        #expect(vm.primaryPlaybackIdentity?.episodeID == first.id && vm.primaryPlaybackResumeTime == nil)
        #expect(vm.firstEpisodeForUnstartedSeries == nil)
    }

    @Test(arguments: [4, 9])
    func requestedSeasonNeverSubstitutesTheLastWatchedSeason(_ season: Int) async throws {
        let (vm, db) = try await fixture()
        try await saveOldPosition(in: db)
        let oldEpisode = Episode(id: oldEpisodeID, mediaId: mediaID, seasonNumber: 1, episodeNumber: 3)
        _ = try await db.saveWatchHistory(.init(id: "other-season-checkpoint", mediaId: mediaID, episodeId: oldEpisodeID,
            title: "Night Shift", progress: 73, duration: 410, watchedAt: recent, isCompleted: false), catalogEpisode: oldEpisode)
        let bookmark = try await db.fetchSeriesNavigationCheckpoint(mediaID: mediaID)
        let target = try #require(TitleSearchQueryPolicy.seasonDestination(for: preview(), query: "Night Shift · Season \(season)"))
        await vm.loadDetail(preview: target, apiKey: "fixture")
        #expect(vm.selectedSeason == season && vm.selectedEpisode == nil)
        #expect(vm.primaryPlaybackIdentity == nil && vm.primaryPlaybackResumeTime == nil)
        if season == 4 {
            #expect(vm.episodes.map(\.id) == [lastEpisodeID])
            #expect(vm.unavailableEpisodeTarget == nil)
        } else {
            #expect(vm.episodes.isEmpty)
            #expect(vm.unavailableEpisodeTarget?.requestsExactSeason == true)
            #expect(vm.unavailableEpisodeTarget?.preferredSeason == season)
        }
        #expect(try await db.fetchSeriesNavigationCheckpoint(mediaID: mediaID) == bookmark)
    }

    @Test func detailsFinderKeepsTheSelectedCheckpointUntilTheExactResultIsChosen() async throws {
        let (vm, db) = try await fixture()
        try await saveOldPosition(in: db)
        let saved = Episode(id: lastEpisodeID, mediaId: mediaID, seasonNumber: 4, episodeNumber: 3)
        try await db.saveWatchHistory(WatchHistory(id: "saved-finder", mediaId: mediaID, episodeId: lastEpisodeID,
            title: "Night Shift", progress: 156.75, duration: 925, watchedAt: recent, isCompleted: false), catalogEpisode: saved)
        await vm.loadDetail(preview: preview(episodeID: oldEpisodeID, season: 1, episode: 3), apiKey: "fixture")
        let other = try #require(vm.selectedEpisode)
        try #require(other.id == oldEpisodeID)
        let origin = try #require(vm.primaryPlaybackIdentity)
        let unfiltered = DetailEpisodeGuideProjection(text: nil, season: 1, seasons: vm.seasons, episodes: vm.episodes)
        #expect(unfiltered.actionEpisode(selected: other, playback: origin, isLoading: false) == other)
        #expect(unfiltered.actionEpisode(selected: other, playback: origin, isLoading: true) == nil)
        #expect(unfiltered.actionEpisode(selected: nil, playback: origin, isLoading: false) == nil)
        let search = DetailEpisodeGuideProjection(text: "S04E03", season: 1, seasons: vm.seasons,
            episodes: vm.episodes + [saved])
        #expect(search.episodes.isEmpty && search.suggestedSeason?.seasonNumber == 4)
        #expect(search.actionEpisode(selected: other, playback: origin, isLoading: false) == nil)
        #expect(vm.primaryPlaybackIdentity == origin)
        #expect(!vm.selectEpisodeFromVisibleGuide(saved))
        #expect(vm.primaryPlaybackIdentity == origin)

        // Match the explicit suggestion, then select the row that actually
        // arrived. Both seasons offer an Episode 3 with different IDs.
        await vm.loadSeason(4, apiKey: "fixture", restoresPreviousEpisode: false)
        let results = DetailEpisodeGuideProjection(text: "S04E03", season: vm.selectedSeason, seasons: vm.seasons,
            episodes: vm.episodes)
        let chosen = try #require(results.episodes.first)
        #expect(results.episodes.map(\.id) == [lastEpisodeID] && results.suggestedSeason == nil)
        #expect(vm.selectedEpisode == nil)
        #expect(!vm.selectEpisodeFromVisibleGuide(other))
        #expect(vm.selectEpisodeFromVisibleGuide(chosen))
        #expect(vm.primaryPlaybackIdentity?.episodeID == lastEpisodeID)
        #expect(vm.primaryPlaybackResumeTime == 156.75)
        let current = try #require(vm.primaryPlaybackIdentity)
        let season = DetailEpisodeGuideProjection(text: nil, season: 4, seasons: vm.seasons, episodes: vm.episodes)
        #expect(season.actionEpisode(selected: chosen, playback: current, isLoading: false) == chosen)
        #expect(season.actionEpisode(selected: chosen, playback: origin, isLoading: false) == nil)
        #expect(unfiltered.actionEpisode(selected: chosen, playback: current, isLoading: false) == nil)

        var wrongSeries = chosen
        wrongSeries.mediaId = "a-different-series"
        #expect(results.displayedEpisode(matching: wrongSeries) == nil)
        #expect(results.actionEpisode(selected: wrongSeries, playback: current, isLoading: false) == nil)
        #expect(!vm.selectEpisodeFromVisibleGuide(wrongSeries))
        #expect(vm.selectedEpisode == chosen)
        try await waitUntil {
            (try? await db.fetchSeriesViewingPosition(mediaId: mediaID))?.episodeID == self.lastEpisodeID
        }
    }

    @Test func aSeriesLevelHistoryRowCannotHideTheActualEpisodeOnReturnOrColdOpen() async throws {
        let (vm, db) = try await fixture()
        try await saveOldPosition(in: db)
        await vm.loadDetail(preview: preview(), apiKey: "fixture")
        try #require(vm.selectedEpisode?.id == oldEpisodeID)
        let episode = Episode(id: lastEpisodeID, mediaId: mediaID, seasonNumber: 4, episodeNumber: 3)
        try await db.saveWatchHistory(WatchHistory(id: "played-episode", mediaId: mediaID, episodeId: episode.id,
            title: "Night Shift", progress: 156.75, duration: 925, watchedAt: recent, isCompleted: false), catalogEpisode: episode)
        try await db.saveWatchHistory(WatchHistory(id: "no-episode", mediaId: mediaID, title: "Night Shift",
            progress: 51, duration: 132, watchedAt: recent.addingTimeInterval(1), isCompleted: false))
        #expect(try await db.fetchWatchHistory(mediaId: mediaID)?.episodeId == nil)

        await vm.restoreSeriesPositionAfterPlayback(for: mediaID)
        #expect(vm.selectedEpisode?.id == lastEpisodeID)
        #expect(vm.primaryPlaybackResumeTime == 156.75)
        #expect(vm.episodeRailRestorationID == lastEpisodeID)

        let cold = model(db)
        await cold.loadDetail(preview: preview(), apiKey: "fixture")
        #expect(cold.selectedSeason == 4)
        #expect(cold.selectedEpisode?.id == lastEpisodeID)
        #expect(cold.primaryPlaybackResumeTime == 156.75)
        #expect(try await db.fetchWatchHistory().count == 2)
    }

    @Test(arguments: [false, true])
    func coldOpeningWithUnreadableHistoryNeverOffersTheOlderBookmarkedEpisode(_ cachedOnly: Bool) async throws {
        let (vm, db) = try await fixture()
        try await db.saveMediaItem(MediaItem(id: mediaID, type: .series, title: "Night Shift"))
        try await saveOldPosition(in: db)
        try await db.saveEpisodes([Episode(id: oldEpisodeID, mediaId: mediaID, seasonNumber: 1, episodeNumber: 3)])
        let played = Episode(id: lastEpisodeID, mediaId: mediaID, seasonNumber: 4, episodeNumber: 3)
        try await db.saveWatchHistory(.init(id: "cold-opening-checkpoint", mediaId: mediaID, episodeId: played.id,
            title: "Night Shift", progress: 156.75, duration: 925, watchedAt: recent, isCompleted: false),
            catalogEpisode: played)
        let bookmark = try #require(try await db.fetchSeriesViewingPosition(mediaId: mediaID))
        let checkpoint = try #require(try await db.fetchSeriesNavigationCheckpoint(mediaID: mediaID))
        let configuration = MetadataProviderConfiguration(omdbApiKey: cachedOnly ? nil : "fixture")
        try await db.writeInTransaction {
            try $0.execute(sql: "ALTER TABLE watch_history RENAME TO fixture_unavailable_cold_history")
        }
        await vm.loadDetail(preview: preview(), configuration: configuration)
        #expect(vm.mediaItem?.title == "Night Shift")
        #expect(vm.selectedEpisode == nil)
        #expect(vm.primaryPlaybackIdentity == nil)
        #expect(vm.seriesOpeningReadFailed)
        #expect(!vm.offersManualEpisodeSearch)
        await vm.retrySeriesOpeningCheckpoint()
        #expect(vm.seriesOpeningReadFailed)
        #expect(vm.primaryPlaybackIdentity == nil)
        try await db.writeInTransaction {
            try $0.execute(sql: "ALTER TABLE fixture_unavailable_cold_history RENAME TO watch_history")
        }
        await vm.retrySeriesOpeningCheckpoint()
        #expect(!vm.seriesOpeningReadFailed)
        #expect(vm.selectedSeason == 4)
        #expect(vm.primaryPlaybackIdentity?.episodeID == played.id)
        #expect(vm.primaryPlaybackResumeTime == 156.75)
        #expect(try await db.fetchSeriesViewingPosition(mediaId: mediaID) == bookmark)
        #expect(try await db.fetchSeriesNavigationCheckpoint(mediaID: mediaID) == checkpoint)
    }

    @Test(arguments: [false, true])
    func markingAnotherEpisodeWatchedDoesNotReplaceTheCurrentEpisode(_ bulk: Bool) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("resume.sqlite").path
        let db = try DatabaseManager(path: path)
        try await db.migrate()
        try await saveOldPosition(in: db)
        let played = Episode(id: lastEpisodeID, mediaId: mediaID, seasonNumber: 4, episodeNumber: 3)
        let marked = Episode(id: oldEpisodeID, mediaId: mediaID, seasonNumber: 1, episodeNumber: 3)
        let vm = model(db)
        await vm.loadDetail(preview: preview(), apiKey: "fixture")
        try #require(vm.selectedEpisode?.id == marked.id)
        try await db.saveWatchHistory(.init(id: "actual-watch", mediaId: mediaID, episodeId: played.id,
            title: "Night Shift", progress: 156.75, duration: 925, watchedAt: recent, isCompleted: false), catalogEpisode: played)
        if bulk {
            try await db.markEpisodesWatched(mediaId: mediaID,
                episodes: [.init(episodeId: marked.id, title: "Night Shift", catalogEpisode: marked)])
        } else {
            try await db.markEpisodeWatched(mediaId: mediaID, episodeId: marked.id, title: "Night Shift", catalogEpisode: marked)
        }
        let before = try await db.fetchWatchHistory()
        try #require(before.count == 2 && before.first?.episodeId == marked.id && before.first?.isCompleted == true)

        await vm.restoreSeriesPositionAfterPlayback(for: mediaID)
        print("EPISODE_MARK_RETURN bulk=\(bulk) season=\(vm.selectedSeason) time=\(vm.primaryPlaybackResumeTime ?? -1)")
        #expect(vm.selectedSeason == played.seasonNumber)
        #expect(vm.selectedEpisode?.id == played.id && vm.episodeRailRestorationID == played.id)
        #expect(vm.primaryPlaybackResumeTime == 156.75)

        let reopened = try DatabaseManager(path: path)
        let cold = model(reopened)
        await cold.loadDetail(preview: preview(), apiKey: "fixture")
        print("EPISODE_MARK_COLD bulk=\(bulk) season=\(cold.selectedSeason) time=\(cold.primaryPlaybackResumeTime ?? -1)")
        #expect(cold.selectedSeason == played.seasonNumber)
        #expect(cold.selectedEpisode?.id == played.id && cold.episodeRailRestorationID == played.id)
        #expect(cold.primaryPlaybackResumeTime == 156.75)
        #expect(cold.isEpisodeWatched(marked))
        #expect(try await reopened.fetchWatchHistory() == before)
    }

    @Test func aManualCompletionAloneDoesNotMoveTheSeriesButActualCompletionDoes() async throws {
        let (vm, db) = try await fixture()
        let laterSeason = Episode(id: lastEpisodeID, mediaId: mediaID, seasonNumber: 4, episodeNumber: 3)
        try await db.markEpisodeWatched(mediaId: mediaID, episodeId: laterSeason.id, title: "Night Shift",
                                       catalogEpisode: laterSeason)
        await vm.loadDetail(preview: preview(), apiKey: "fixture")
        #expect(vm.selectedSeason == 1 && vm.selectedEpisode == nil)
        #expect(vm.isEpisodeWatched(laterSeason))
        #expect(!vm.torrentSearch.didSearch)

        // Genuine completion still participates in navigation, even without a restorable offset.
        try await db.saveWatchHistory(.init(id: "actual-completion", mediaId: mediaID, episodeId: laterSeason.id,
            title: "Night Shift", progress: 925, duration: 925, watchedAt: Date().addingTimeInterval(2),
            isCompleted: true), catalogEpisode: laterSeason)
        await vm.restoreSeriesPositionAfterPlayback(for: mediaID)
        #expect(vm.selectedSeason == laterSeason.seasonNumber && vm.selectedEpisode?.id == laterSeason.id)
        #expect(vm.isEpisodeWatched(laterSeason) && vm.primaryPlaybackResumeTime == nil)
    }

    @Test func ordinarySeasonBrowseRestoresAnExactCheckpointButFinderKeepsTheChoiceExplicit() async throws {
        let (vm, db) = try await fixture()
        try await saveOldPosition(in: db)
        let episode = Episode(id: lastEpisodeID, mediaId: mediaID, seasonNumber: 4, episodeNumber: 3)
        try await db.saveWatchHistory(.init(id: "played-season-four", mediaId: mediaID, episodeId: episode.id,
            title: "Night Shift", progress: 78.25, duration: 520, watchedAt: old.addingTimeInterval(-1),
            isCompleted: false), catalogEpisode: episode)
        await vm.loadDetail(preview: preview(), apiKey: "fixture")
        #expect(vm.selectedSeason == 1 && vm.selectedEpisode?.id == oldEpisodeID)
        await vm.loadSeason(4, apiKey: "fixture", restoresPreviousEpisode: false)
        #expect(vm.selectedEpisode == nil && vm.primaryPlaybackIdentity == nil)
        await vm.loadSeason(1, apiKey: "fixture")
        #expect(vm.selectedEpisode?.id == oldEpisodeID && vm.primaryPlaybackResumeTime == nil)
        await vm.loadSeason(4, apiKey: "fixture")
        #expect(vm.selectedEpisode?.id == lastEpisodeID && vm.episodeRailRestorationID == lastEpisodeID)
        #expect(vm.primaryPlaybackResumeTime == 78.25)
        await vm.restoreSeriesPositionAfterPlayback(for: mediaID)
        #expect(vm.selectedEpisode?.id == lastEpisodeID && vm.primaryPlaybackResumeTime == 78.25)
        #expect(!vm.torrentSearch.didSearch)
    }

    @Test(arguments: ["app_settings", "watch_history"])
    func unreadableSeasonBookmarkDoesNotSelectAnOlderEpisodeAndRetryKeepsTheGuide(fault: String) async throws {
        let older = Episode(id: "episode-omdb-tt9281003", mediaId: mediaID, seasonNumber: 4, episodeNumber: 2)
        let outage = RestorationOutage()
        let (vm, db) = try await fixture(outage: outage, extraEpisode: older)
        try await db.saveWatchHistory(.init(id: "older-season-four", mediaId: mediaID, episodeId: older.id,
            title: "Night Shift", progress: 45, duration: 500, watchedAt: old.addingTimeInterval(-50), isCompleted: false),
            catalogEpisode: older)
        try await db.saveSeriesViewingPosition(.init(seasonNumber: 4, episodeNumber: 3, episodeID: lastEpisodeID,
            updatedAt: old.addingTimeInterval(-10)), mediaId: mediaID)
        try await saveOldPosition(in: db)
        await vm.loadDetail(preview: preview(), apiKey: "fixture")
        try #require(vm.selectedSeason == 1 && vm.selectedEpisode?.id == oldEpisodeID)

        let parked = "fixture_unreadable_season_state"
        // Rename only an allowlisted table in this disposable database.
        try #require(["app_settings", "watch_history"].contains(fault))
        try await db.writeInTransaction { try $0.execute(sql: "ALTER TABLE \(fault) RENAME TO \(parked)") }
        await vm.loadSeason(4, apiKey: "fixture")
        #expect(vm.selectedSeason == 4)
        #expect(Set(vm.episodes.map(\.id)) == Set([older.id, lastEpisodeID]))
        #expect(!vm.isLoading(.seasonEpisodes))
        #expect(vm.seasonBookmarkRecovery == .retryAvailable)
        #expect(vm.selectedEpisode == nil && vm.primaryPlaybackIdentity == nil)

        await outage.block("episodes")
        await vm.retrySeasonBookmark()
        #expect(vm.seasonBookmarkRecovery == .retryAvailable && vm.selectedEpisode == nil)
        try await db.writeInTransaction { try $0.execute(sql: "ALTER TABLE \(parked) RENAME TO \(fault)") }
        await vm.retrySeasonBookmark()
        #expect(vm.seasonBookmarkRecovery == nil)
        #expect(vm.selectedEpisode?.id == lastEpisodeID && vm.episodeRailRestorationID == lastEpisodeID)
        #expect(vm.primaryPlaybackIdentity?.episodeID == lastEpisodeID && vm.primaryPlaybackResumeTime == nil)
        #expect(await outage.rejections == 0)
        #expect(try await db.fetchSeriesEpisodeSelection(mediaId: mediaID, season: 4)?.episodeID == lastEpisodeID)
        #expect(try await db.fetchWatchHistory().first?.progress == 45)
    }

    @Test func choosingAnEpisodeRetiresTheOlderSeasonRecovery() async throws {
        let older = Episode(id: "episode-omdb-tt9281003", mediaId: mediaID, seasonNumber: 4, episodeNumber: 2)
        let (vm, db) = try await fixture(extraEpisode: older)
        try await db.saveSeriesViewingPosition(.init(seasonNumber: 4, episodeNumber: 3, episodeID: lastEpisodeID,
            updatedAt: old.addingTimeInterval(-10)), mediaId: mediaID)
        try await saveOldPosition(in: db)
        await vm.loadDetail(preview: preview(), apiKey: "fixture")
        try await db.writeInTransaction { try $0.execute(sql: "ALTER TABLE watch_history RENAME TO fixture_parked_guide_history") }
        await vm.loadSeason(4, apiKey: "fixture")
        try #require(vm.seasonBookmarkRecovery == .retryAvailable)
        let visible = try #require(vm.episodes.first(where: { $0.id == older.id }))
        #expect(vm.selectEpisodeFromVisibleGuide(visible))
        #expect(vm.seasonBookmarkRecovery == nil)
        try await db.writeInTransaction { try $0.execute(sql: "ALTER TABLE fixture_parked_guide_history RENAME TO watch_history") }
        await vm.retrySeasonBookmark()
        #expect(vm.primaryPlaybackIdentity?.episodeID == older.id)
    }

    #if os(visionOS)
    @Test(arguments: [false, true])
    func seasonBookmarkRecoveryNoticeKeepsItsActionAndGuideAvailable(largestText: Bool) throws {
        var invoked = false
        let width: CGFloat = largestText ? 390 : 620
        let view = VStack(alignment: .leading, spacing: 16) {
            DetailSeasonBookmarkNotice(seasonName: "Season 4", isRetrying: false) { invoked = true }
            DetailSeasonBookmarkNotice(seasonName: "Season 4", isRetrying: true) { invoked = true }
        }
        .frame(width: width, alignment: .leading)
        .environment(\.colorScheme, .dark)
        .environment(\.dynamicTypeSize, largestText ? .accessibility5 : .large)
        .background(.black)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.uiImage)
        #expect(image.size.width == width && image.size.height > 130 && !invoked)
        if let destination = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_PROGRESSIVE_OUTPUT"] {
            try #require(image.pngData()).write(to: URL(fileURLWithPath: destination)
                .appendingPathComponent(largestText ? "season-bookmark-largest.png" : "season-bookmark-standard.png"))
        }
    }
    #endif

    @Test func typedHistoryLookupUsesVerifiedAliasesButRejectsAnOppositeMediaType() async throws {
        let (_, db) = try await fixture()
        let linkedMovie = "movie-omdb-tt2981001"
        try await db.saveMediaItem(MediaItem(id: mediaID, type: .series, title: "Night Shift", tmdbId: 841))
        try await db.saveMediaItem(MediaItem(id: linkedMovie, type: .movie, title: "Night Shift", tmdbId: 841))
        let expectedEpisode = try await db.saveWatchHistory(WatchHistory(id: "series-progress", mediaId: mediaID,
            episodeId: "s4e3", title: "Night Shift", progress: 75, duration: 400, watchedAt: old, isCompleted: false))
        let expectedMovie = try await db.saveWatchHistory(WatchHistory(id: "movie-progress", mediaId: linkedMovie,
            title: "Night Shift", progress: 125, duration: 600, watchedAt: recent, isCompleted: false))
        try await db.saveWatchHistory(WatchHistory(id: "blank-episode", mediaId: mediaID, episodeId: "  ", title: "Night Shift",
            progress: 44, duration: 100, watchedAt: recent, isCompleted: false))

        #expect(try await db.fetchTitlePlaybackCheckpoint(mediaID: "tmdb-841", type: .series)?.id == expectedEpisode.id)
        #expect(try await db.fetchMoviePlaybackCheckpoint(mediaID: "tmdb-841")?.id == expectedMovie.id)
        #expect(try await db.fetchTitlePlaybackCheckpoint(mediaID: linkedMovie, type: .series) == nil)
        #expect(try await db.fetchMoviePlaybackCheckpoint(mediaID: mediaID) == nil)
    }

    @Test func returningAcrossSeasonsRestoresResumeBeforeAdjacentSeasonMetadata() async throws {
        let gate = AdjacentSeasonGate()
        let (vm, db) = try await fixture(adjacentSeason: gate)
        try await saveOldPosition(in: db)
        await vm.loadDetail(preview: preview(), apiKey: "fixture")
        try #require(vm.selectedEpisode?.id == oldEpisodeID)
        let played = Episode(id: lastEpisodeID, mediaId: mediaID, seasonNumber: 4, episodeNumber: 3)
        try await db.saveWatchHistory(WatchHistory(id: "current-episode", mediaId: mediaID, episodeId: played.id,
            title: "Night Shift", progress: 156.75, duration: 925, watchedAt: recent, isCompleted: false), catalogEpisode: played)

        var completedReturn = false
        let returning = Task {
            await vm.restoreSeriesPositionAfterPlayback(for: mediaID)
            completedReturn = true
        }
        defer { returning.cancel(); Task { await gate.release() } }
        try await waitUntil { await gate.entered }
        #expect(vm.selectedSeason == 4 && !vm.isLoading(.seasonEpisodes))
        #expect(vm.primaryPlaybackIdentity?.episodeID == lastEpisodeID)
        #expect(vm.episodeRailRestorationID == lastEpisodeID)
        #expect(vm.primaryPlaybackResumeTime == 156.75)
        try await waitUntil { completedReturn }

        await gate.release()
        await returning.value
        #expect(vm.primaryPlaybackIdentity?.episodeID == lastEpisodeID)
        #expect(vm.primaryPlaybackResumeTime == 156.75)
    }

    @Test(arguments: ["return", "detail", "seasons", "episodes"])
    func metadataOutageDoesNotEraseTheExactSavedEpisode(_ stage: String) async throws {
        let outage = RestorationOutage()
        let (vm, db) = try await fixture(outage: outage)
        try await saveOldPosition(in: db)
        await vm.loadDetail(preview: preview(), apiKey: "fixture")
        try #require(vm.selectedEpisode?.id == oldEpisodeID)
        let saved = Episode(id: lastEpisodeID, mediaId: mediaID, seasonNumber: 4, episodeNumber: 3)
        let history = WatchHistory(id: "played-before-outage", mediaId: mediaID, episodeId: saved.id,
            title: "Night Shift", progress: 156.75, duration: 925, watchedAt: recent, isCompleted: false)
        try await db.saveWatchHistory(history, catalogEpisode: saved)
        await outage.block(stage == "return" ? "episodes" : stage)
        let reopening: DetailViewModel
        if stage == "return" {
            reopening = vm
            await reopening.restoreSeriesPositionAfterPlayback(for: mediaID)
        } else {
            reopening = model(db, outage: outage)
            await reopening.loadDetail(preview: preview(), apiKey: "fixture")
        }
        #expect(await outage.rejections > 0)
        #expect(reopening.selectedSeason == 4 && reopening.selectedEpisode?.id == lastEpisodeID)
        #expect(reopening.primaryPlaybackResumeTime == 156.75)
        #expect(reopening.episodeRailRestorationID == lastEpisodeID)
        #expect(reopening.episodes.isEmpty)
        #expect(reopening.seasons.isEmpty && reopening.savedEpisodeGuideIssue == .unavailable)
        #expect(reopening.error == nil)
        #expect(try await db.fetchWatchHistory(mediaId: mediaID, episodeId: lastEpisodeID) == history)
    }

    @Test func refreshingAfterTheOutageKeepsTheEpisodeReachedDuringPlayback() async throws {
        let outage = RestorationOutage()
        let (vm, db) = try await fixture(outage: outage)
        await vm.loadDetail(preview: preview(episodeID: oldEpisodeID, season: 1, episode: 3), apiKey: "fixture")
        try #require(vm.selectedEpisode?.id == oldEpisodeID)
        let saved = Episode(id: lastEpisodeID, mediaId: mediaID, seasonNumber: 4, episodeNumber: 3)
        try await db.saveWatchHistory(.init(id: "continued-before-outage", mediaId: mediaID, episodeId: saved.id,
            title: "Night Shift", progress: 156.75, duration: 925, watchedAt: recent, isCompleted: false), catalogEpisode: saved)
        await outage.block("episodes")
        await vm.restoreSeriesPositionAfterPlayback(for: mediaID)
        try #require(vm.savedEpisodeGuideIssue == .unavailable && vm.selectedEpisode?.id == saved.id)
        await outage.block(nil)
        await vm.refreshSavedEpisodeGuide()
        #expect(vm.savedEpisodeGuideIssue == nil)
        #expect(vm.selectedSeason == 4 && vm.episodes.map(\.id) == [saved.id])
        #expect(vm.primaryPlaybackIdentity?.episodeID == saved.id && vm.primaryPlaybackResumeTime == 156.75)
    }

    @Test(arguments: ["cold-season", "cold-episode", "return-season", "return-episode", "return-same-season", "refresh"])
    func incompleteGuideKeepsTheExactSavedResume(_ journey: String) async throws {
        let outage = RestorationOutage()
        let (vm, db) = try await fixture(outage: outage)
        try await saveOldPosition(in: db)
        await vm.loadDetail(preview: preview(), apiKey: "fixture")
        try #require(vm.selectedEpisode?.id == oldEpisodeID)
        let sameSeason = journey == "return-same-season"
        let saved = Episode(id: sameSeason ? "episode-omdb-tt9281004" : lastEpisodeID, mediaId: mediaID,
                            seasonNumber: sameSeason ? 1 : 4, episodeNumber: sameSeason ? 4 : 3)
        let history = WatchHistory(id: "played-before-partial-guide", mediaId: mediaID, episodeId: saved.id,
            title: "Night Shift", progress: 156.75, duration: 925, watchedAt: recent, isCompleted: false)
        try await db.saveWatchHistory(history, catalogEpisode: saved)
        let incompleteSeason = journey == "cold-season" || journey == "return-season"
        await outage.omitSavedEpisode(season: saved.seasonNumber, alsoOmitSeason: incompleteSeason)
        let detail: DetailViewModel
        if journey.hasPrefix("cold") {
            detail = model(db, outage: outage)
            await detail.loadDetail(preview: preview(), apiKey: "fixture")
        } else if journey == "refresh" {
            await outage.block("episodes")
            await vm.restoreSeriesPositionAfterPlayback(for: mediaID)
            try #require(vm.savedEpisodeGuideIssue == .unavailable)
            await outage.block(nil)
            await vm.refreshSavedEpisodeGuide()
            detail = vm
        } else {
            if journey == "return-season" {
                // The browser last opened before the provider listed S4.
                let withoutSeason = model(db, outage: outage)
                await withoutSeason.loadDetail(preview: preview(episodeID: oldEpisodeID, season: 1, episode: 3), apiKey: "fixture")
                try #require(withoutSeason.selectedEpisode?.id == oldEpisodeID && withoutSeason.seasons.map(\.seasonNumber) == [1])
                detail = withoutSeason
            } else {
                detail = vm
            }
            await detail.restoreSeriesPositionAfterPlayback(for: mediaID)
        }
        #expect(detail.selectedSeason == saved.seasonNumber && detail.selectedEpisode?.id == saved.id)
        #expect(detail.primaryPlaybackIdentity?.episodeID == saved.id && detail.primaryPlaybackResumeTime == 156.75)
        #expect(!detail.episodes.contains(where: { $0.id == saved.id }))
        #expect(detail.savedEpisodeGuideIssue == .episodeMissing)
        #expect(detail.error == nil && detail.unavailableEpisodeTarget == nil)
        #expect(try await db.fetchWatchHistory(mediaId: mediaID, episodeId: saved.id) == history)
        await detail.reloadWatchHistoryState()
        #expect(detail.primaryPlaybackResumeTime == 156.75)
        if incompleteSeason {
            #expect(detail.seasons.map(\.seasonNumber) == [1] && detail.episodes.isEmpty)
        } else if journey == "refresh" {
            await outage.restoreFullGuide()
            await detail.refreshSavedEpisodeGuide()
            #expect(detail.savedEpisodeGuideIssue == nil)
            #expect(detail.episodes.map(\.id) == [saved.id])
            #expect(detail.primaryPlaybackIdentity?.episodeID == saved.id && detail.primaryPlaybackResumeTime == 156.75)
        } else if let alternate = detail.episodes.first {
            #expect(alternate.id == (sameSeason ? oldEpisodeID : "episode-omdb-tt9281098"))
            #expect(detail.selectEpisodeFromVisibleGuide(alternate))
            #expect(detail.savedEpisodeGuideIssue == nil)
            #expect(detail.primaryPlaybackIdentity?.episodeID == alternate.id && detail.primaryPlaybackResumeTime == nil)
        } else {
            Issue.record("The real guide neighbors were lost.")
        }
    }

    @Test(arguments: ["missing-season", "missing-episode", "offline-detail", "newer-browse-choice",
                      "unknown-id", "conflicting-coordinate", "uncached-episode", "server-mode", "watched-marker"])
    func historyLinkKeepsItsOwnCheckpointWhenTheGuideChanges(_ scenario: String) async throws {
        let outage = RestorationOutage()
        let (detail, db) = try await fixture(outage: outage)
        let earlier = Episode(id: oldEpisodeID, mediaId: mediaID, seasonNumber: 1, episodeNumber: 3, title: "Earlier Story")
        let latest = Episode(id: lastEpisodeID, mediaId: mediaID, seasonNumber: 4, episodeNumber: 3, title: "New Story")
        try await db.saveMediaItem(MediaItem(id: mediaID, type: .series, title: "Night Shift"))
        if scenario == "watched-marker" {
            try await db.markEpisodeWatched(mediaId: mediaID, episodeId: earlier.id,
                title: "Night Shift", catalogEpisode: earlier)
        } else {
            try await db.saveWatchHistory(.init(id: "older-history-link", mediaId: mediaID, episodeId: earlier.id,
                title: "Night Shift", progress: 84.25, duration: 925, watchedAt: old, isCompleted: false),
                catalogEpisode: scenario == "uncached-episode" ? nil : earlier)
        }
        try await db.saveWatchHistory(.init(id: "newer-history-link", mediaId: mediaID, episodeId: latest.id,
            title: "Night Shift", progress: 231.5, duration: 925, watchedAt: recent, isCompleted: false),
            catalogEpisode: latest)
        if scenario == "newer-browse-choice" {
            try await db.saveSeriesViewingPosition(.init(seasonNumber: 4, episodeNumber: 3,
                episodeID: latest.id, updatedAt: recent.addingTimeInterval(60)), mediaId: mediaID)
        }
        if scenario == "server-mode" {
            let settings = SettingsManager(database: db, secretStore: TestSecretStore())
            try await settings.setBool(key: SettingsKeys.yawfStreamEnabled, value: true)
        }
        let history = try await db.fetchWatchHistory()
        let bookmark = try await db.fetchSeriesViewingPosition(mediaId: mediaID)
        await outage.omitSavedEpisode(season: 1, alsoOmitSeason: scenario == "missing-season")
        if scenario == "offline-detail" { await outage.block("detail") }
        let route = preview(episodeID: scenario == "unknown-id" ? "episode-omdb-tt9281099" : "tt9281002",
            season: 1, episode: scenario == "conflicting-coordinate" ? 4 : 3)
        await detail.loadDetail(preview: route, apiKey: "fixture")

        let canRestore = ["missing-season", "missing-episode", "offline-detail", "newer-browse-choice"].contains(scenario)
        if canRestore {
            #expect(detail.selectedSeason == earlier.seasonNumber)
            #expect(detail.selectedEpisode == earlier)
            #expect(detail.primaryPlaybackIdentity?.episodeID == earlier.id)
            #expect(detail.primaryPlaybackResumeTime == 84.25)
            #expect(detail.savedEpisodeGuideIssue == (scenario == "offline-detail" ? .unavailable : .episodeMissing))
            #expect(detail.unavailableEpisodeTarget == nil && detail.error == nil)
            let expectedGuide = scenario == "missing-episode" || scenario == "newer-browse-choice"
                ? ["episode-omdb-tt9281098"] : []
            #expect(detail.episodes.map(\.id) == expectedGuide)
            await detail.reloadWatchHistoryState()
            #expect(detail.primaryPlaybackResumeTime == 84.25)
            await outage.restoreFullGuide()
            await outage.block(nil)
            await detail.refreshSavedEpisodeGuide()
            #expect(detail.savedEpisodeGuideIssue == nil)
            #expect(detail.primaryPlaybackIdentity?.episodeID == earlier.id && detail.primaryPlaybackResumeTime == 84.25)
            let anotherDetail = model(db, outage: outage)
            await anotherDetail.loadDetail(preview: preview(), apiKey: "fixture")
            #expect(anotherDetail.selectedEpisode?.id == latest.id && anotherDetail.primaryPlaybackResumeTime == 231.5)
        } else {
            #expect(detail.savedEpisodeGuideIssue == nil)
            #expect(detail.primaryPlaybackIdentity == nil && detail.primaryPlaybackResumeTime == nil)
        }
        #expect(try await db.fetchWatchHistory() == history)
        #expect(try await db.fetchSeriesViewingPosition(mediaId: mediaID) == bookmark)
    }

    @Test(arguments: ["other-route", "newer-choice", "server-enabled", "missing-exact-row"])
    func incompleteGuideCannotBorrowACompetingHistoryRow(_ reason: String) async throws {
        let outage = RestorationOutage()
        let (_, db) = try await fixture(outage: outage)
        let saved = Episode(id: lastEpisodeID, mediaId: mediaID, seasonNumber: 4, episodeNumber: 3)
        let history = WatchHistory(id: "unrelated-partial-guide-history", mediaId: mediaID, episodeId: saved.id,
            title: "Night Shift", progress: 156.75, duration: 925, watchedAt: recent, isCompleted: false)
        try await db.saveMediaItem(MediaItem(id: mediaID, type: .series, title: "Night Shift"))
        try await db.saveWatchHistory(history, catalogEpisode: reason == "missing-exact-row" ? nil : saved)
        if reason == "newer-choice" {
            try await db.saveSeriesViewingPosition(.init(seasonNumber: 1, episodeNumber: 3, episodeID: oldEpisodeID,
                updatedAt: recent.addingTimeInterval(30)), mediaId: mediaID)
        } else if reason == "server-enabled" {
            let settings = SettingsManager(database: db, secretStore: TestSecretStore())
            try await settings.setBool(key: SettingsKeys.yawfStreamEnabled, value: true)
        }
        let cold = model(db, outage: outage)
        await outage.omitSavedEpisode(season: 4, alsoOmitSeason: true)
        let route = reason == "other-route" ? preview(episodeID: "other-S04E05", season: 4, episode: 5) : preview()
        await cold.loadDetail(preview: route, apiKey: "fixture")
        #expect(cold.selectedEpisode?.id != saved.id && cold.primaryPlaybackResumeTime == nil)
        #expect(cold.savedEpisodeGuideIssue == nil)
        if reason == "newer-choice" { #expect(cold.selectedEpisode?.id == oldEpisodeID) }
        #expect(try await db.fetchWatchHistory(mediaId: mediaID, episodeId: saved.id) == history)
    }

    @Test(arguments: ["missing-catalog-row", "different-explicit-episode", "server-enabled", "authorization-failure"])
    func anOutageNeverSubstitutesAnUnverifiedOrUnauthorizedEpisode(_ scenario: String) async throws {
        let outage = RestorationOutage()
        let (vm, db) = try await fixture(outage: outage)
        await vm.loadDetail(preview: preview(), apiKey: "fixture")
        let saved = Episode(id: lastEpisodeID, mediaId: mediaID, seasonNumber: 4, episodeNumber: 3)
        let history = WatchHistory(id: "scoped-before-outage", mediaId: mediaID, episodeId: saved.id,
            title: "Night Shift", progress: 156.75, duration: 925, watchedAt: recent, isCompleted: false)
        try await db.saveWatchHistory(history, catalogEpisode: scenario == "missing-catalog-row" ? nil : saved)
        if scenario == "missing-catalog-row" {
            try await db.saveEpisodes([Episode(id: "episode-omdb-tt9281099", mediaId: mediaID, seasonNumber: 4, episodeNumber: 3)])
        }
        if scenario == "server-enabled" {
            let settings = SettingsManager(database: db, secretStore: TestSecretStore())
            try await settings.setBool(key: SettingsKeys.yawfStreamEnabled, value: true)
        }
        await outage.block("detail", unauthorized: scenario == "authorization-failure")
        let cold = model(db, outage: outage)
        let requested = scenario == "different-explicit-episode"
            ? preview(episodeID: "episode-omdb-tt9281099", season: 4, episode: 3) : preview()
        await cold.loadDetail(preview: requested, apiKey: "fixture")
        #expect(cold.savedEpisodeGuideIssue == nil && cold.selectedEpisode == nil)
        #expect(cold.primaryPlaybackIdentity == nil && cold.primaryPlaybackResumeTime == nil)
        #expect(cold.error != nil)
        #expect(try await db.fetchWatchHistory(mediaId: mediaID, episodeId: lastEpisodeID) == history)
    }

    @Test(arguments: [false, true])
    func aSeasonPreviewSurvivesEpisodeSelectionButNotChangingSeasons(_ changeSeason: Bool) async throws {
        let gate = AdjacentSeasonGate()
        let (vm, db) = try await fixture(adjacentSeason: gate)
        defer { Task { await gate.release() } }
        try await saveOldPosition(in: db)
        await vm.loadDetail(preview: preview(), apiKey: "fixture")
        try await db.markEpisodeWatched(mediaId: mediaID, episodeId: lastEpisodeID, title: "Night Shift")
        await vm.loadSeason(4, apiKey: "fixture")
        try await waitUntil { await gate.entered }

        vm.selectEpisode(try #require(vm.episodes.first))
        #expect(vm.selectedEpisode?.id == lastEpisodeID)
        #expect(vm.nextPlaybackAction == nil)
        if changeSeason { await vm.loadSeason(1, apiKey: "fixture") }

        await gate.release()
        try await waitUntil { await gate.wasCancelled != nil }
        #expect(await gate.wasCancelled == changeSeason)
        if changeSeason {
            #expect(vm.selectedSeason == 1 && vm.nextPlaybackAction == nil)
        } else {
            try await waitUntil { vm.nextPlaybackAction?.episode.id == "fixture-s5e1" }
            #expect(vm.primaryPlaybackIdentity?.episodeID == lastEpisodeID)
        }
    }

    @Test func coldOpenAndReturnUseSavedOpaqueCatalogEpisodeWithoutAStreamLink() async throws {
        let (vm, db) = try await fixture()
        try await saveOldPosition(in: db)
        await vm.loadDetail(preview: preview(), apiKey: "fixture")
        #expect(vm.selectedEpisode?.id == oldEpisodeID)

        let watched = WatchHistory(id: "downloaded-watch", mediaId: mediaID, episodeId: lastEpisodeID, title: "Night Shift",
                                   progress: 156.75, duration: 925, watchedAt: recent, isCompleted: false)
        let catalog = Episode(id: lastEpisodeID, mediaId: mediaID, seasonNumber: 4, episodeNumber: 3)
        try await db.saveWatchHistory(watched, catalogEpisode: catalog)
        #expect(try await db.fetchWatchHistory(mediaId: mediaID, episodeId: lastEpisodeID)?.recoveryContextJSON == nil)
        await vm.restoreSeriesPositionAfterPlayback(for: mediaID)
        #expect(vm.selectedSeason == 4)
        #expect(vm.selectedEpisode?.id == lastEpisodeID)
        #expect(vm.episodeRailRestorationID == lastEpisodeID)
        #expect(vm.primaryPlaybackResumeTime == 156.75)

        let cold = model(db)
        await cold.loadDetail(preview: preview(), apiKey: "fixture")
        #expect(cold.selectedSeason == 4)
        #expect(cold.selectedEpisode?.id == lastEpisodeID)
        #expect(cold.primaryPlaybackResumeTime == 156.75)
        #expect(cold.episodeRailRestorationID == lastEpisodeID)
    }

    @Test func missingExplicitEpisodeNeverBindsToAnUnrelatedSavedChoiceOrTheSameNumberInAnotherSeason() async throws {
        let (vm, db) = try await fixture()
        try await saveOldPosition(in: db)
        let absent = preview(episodeID: "outside-season-S09E03", season: 9, episode: 3)
        await vm.loadDetail(preview: absent, apiKey: "fixture")

        // Browsing remains available but does not select or search another episode.
        #expect(vm.selectedSeason == 1)
        #expect(vm.episodes.first?.episodeNumber == 3)
        #expect(vm.selectedEpisode == nil)
        #expect(vm.primaryPlaybackIdentity == nil)
        #expect(vm.unavailableEpisodeTarget?.coordinate == EpisodePlaybackCoordinate(season: 9, episode: 3))
        #expect(vm.episodeRailRestorationID == nil)
        #expect(!vm.torrentSearch.didSearch)
        #expect(!DetailInitialActionPolicy.mayDefaultToFirstEpisode(.resumePlayback, preview: absent))
        #expect(!DetailInitialActionPolicy.mayDefaultToFirstEpisode(.playBestCached, preview: absent))
        #expect(DetailInitialActionPolicy.mayDefaultToFirstEpisode(.playBestCached, preview: preview()))

        await vm.restoreSeriesPositionAfterPlayback(for: mediaID)
        #expect(vm.selectedEpisode == nil)
        vm.selectEpisode(try #require(vm.episodes.first))
        #expect(vm.unavailableEpisodeTarget == nil)
        #expect(vm.primaryPlaybackIdentity?.episodeID == oldEpisodeID)
    }

    @Test func backgroundLibraryAndHistoryRefreshDoNotRetargetTheEpisodeButMatchingPlaybackReturnDoes() async throws {
        let (vm, db) = try await fixture()
        try await saveOldPosition(in: db)
        await vm.loadDetail(preview: preview(), apiKey: "fixture")
        try #require(vm.selectedEpisode?.id == oldEpisodeID)
        let railAnchor = vm.episodeRailRestorationID
        let original = try #require(vm.selectedEpisode)
        let other = Episode(id: lastEpisodeID, mediaId: mediaID, seasonNumber: 4, episodeNumber: 3)
        try await db.saveWatchHistory(WatchHistory(id: "browsed-progress", mediaId: mediaID,
            episodeId: original.id, title: "Night Shift", progress: 35, duration: 300,
            watchedAt: recent.addingTimeInterval(-5), isCompleted: false), catalogEpisode: original)
        try await db.saveWatchHistory(WatchHistory(id: "background-progress", mediaId: mediaID,
            episodeId: other.id, title: "Night Shift", progress: 75, duration: 300,
            watchedAt: recent, isCompleted: false), catalogEpisode: other)

        await vm.applyLibraryMembership(vm.libraryMembershipIntent(for: .favorites, included: true))
        await vm.reloadLibraryState()
        #expect(vm.isInFavorites)
        #expect(vm.mediaLibrary.watchHistory?.episodeId == other.id)
        #expect(vm.selectedEpisode?.id == original.id)
        #expect(vm.primaryPlaybackResumeTime == 35)
        #expect(vm.episodeRailRestorationID == railAnchor)
        await vm.reloadWatchHistoryState()
        await vm.restoreSeriesPositionAfterPlayback(for: "series-omdb-tt2981001")
        #expect(vm.selectedSeason == 1)
        #expect(vm.selectedEpisode?.id == original.id)

        // The old notification handler called this same navigation path for
        // every background update. A real return for this series still uses it.
        await vm.restoreSeriesPositionAfterPlayback(for: mediaID)
        #expect(vm.selectedSeason == 4)
        #expect(vm.selectedEpisode?.id == other.id)
        #expect(vm.primaryPlaybackResumeTime == 75)
    }

    @Test(arguments: ["series-imdb-tt2981000", "series-tmdb-44001"])
    func playbackReturnFollowsTheSameSeriesAcrossCatalogIDs(playedMediaID: String) async throws {
        let (vm, db) = try await fixture(tmdbID: 44_001)
        try await saveOldPosition(in: db)
        await vm.loadDetail(preview: preview(), apiKey: "fixture")
        try #require(vm.selectedEpisode?.id == oldEpisodeID)
        let played = Episode(id: lastEpisodeID, mediaId: playedMediaID, seasonNumber: 4, episodeNumber: 3)
        try await db.saveWatchHistory(.init(id: "linked-catalog-playback", mediaId: playedMediaID,
            episodeId: played.id, title: "Night Shift", progress: 156.75, duration: 925,
            watchedAt: recent, isCompleted: false), catalogEpisode: played)
        let stored = try await db.fetchSeriesNavigationCheckpoint(mediaID: mediaID)
        try #require(stored?.episodeId == lastEpisodeID)

        // TMDB's Movie and TV numbers overlap. An untyped number, an episode
        // ID, and a similarly named but different series aren't return proof.
        for other in ["movie-tmdb-44001", "tmdb-44001", "44001", "episode-tmdb-44001",
                      "movie-omdb-tt2981000", "series-tmdb-44002", "series-omdb-tt2981001"] {
            await vm.restoreSeriesPositionAfterPlayback(for: other)
            #expect(vm.selectedSeason == 1 && vm.selectedEpisode?.id == oldEpisodeID)
        }

        await vm.restoreSeriesPositionAfterPlayback(for: playedMediaID)
        #expect(vm.selectedSeason == 4)
        #expect(vm.selectedEpisode?.id == lastEpisodeID)
        #expect(vm.primaryPlaybackResumeTime == 156.75)
        #expect(vm.episodeRailRestorationID == lastEpisodeID)
    }

    @Test func playbackReturnDoesNotInferMissingOrConflictingCrossReferences() {
        let unlinked = MediaItem(id: mediaID, type: .series, title: "Night Shift")
        #expect(!DetailMediaIdentityPolicy.matchesSeriesPlaybackReturn("series-tmdb-44001",
            currentID: mediaID, series: unlinked))
        let conflict = MediaItem(id: "series-tmdb-44001", type: .series, title: "Night Shift", tmdbId: 44_002)
        #expect(!DetailMediaIdentityPolicy.matchesSeriesPlaybackReturn("series-tmdb-44002",
            currentID: conflict.id, series: conflict))
        #expect(DetailMediaIdentityPolicy.matchesSeriesPlaybackReturn(conflict.id, currentID: conflict.id, series: conflict))
    }

    @Test func opaqueRequestedEpisodeUsesCatalogToOpenTheRightSeasonBeforeLoadingLiveEpisodeRows() async throws {
        let (vm, db) = try await fixture()
        try await saveOldPosition(in: db)
        // Saved local catalog and live provider use different IDs for the same coordinate.
        try await db.saveEpisodes([Episode(id: "episode-omdb-tt9401002", mediaId: mediaID,
                                           seasonNumber: 4, episodeNumber: 3)])
        await vm.loadDetail(preview: preview(episodeID: "tt9401002"), apiKey: "fixture")
        #expect(vm.selectedSeason == 4)
        #expect(vm.selectedEpisode?.id == lastEpisodeID)
        #expect(vm.unavailableEpisodeTarget == nil)
    }

    @Test func anotherSeriesCannotSupplyAnOpaqueEpisodesCoordinate() async throws {
        let (vm, db) = try await fixture()
        try await saveOldPosition(in: db)
        let foreign = "series-omdb-tt2981001"
        let foreignEpisode = "episode-omdb-tt9401002"
        try await db.saveMediaItem(MediaItem(id: foreign, type: .series, title: "Another Shift"))
        try await db.saveEpisodes([Episode(id: foreignEpisode, mediaId: foreign, seasonNumber: 4, episodeNumber: 3)])
        await vm.loadDetail(preview: preview(episodeID: foreignEpisode), apiKey: "fixture")
        #expect(vm.selectedSeason == 1)
        #expect(vm.selectedEpisode == nil)
        #expect(vm.unavailableEpisodeTarget?.id == foreignEpisode)
        #expect(vm.unavailableEpisodeTarget?.coordinate == nil)
    }

    @Test func sameTitleRerouteCannotKeepTheOldEpisodeWhenMetadataIsUnavailable() async throws {
        let (vm, db) = try await fixture()
        try await saveOldPosition(in: db)
        await vm.loadDetail(preview: preview(), apiKey: "fixture")
        #expect(vm.selectedEpisode?.id == oldEpisodeID)
        await vm.loadDetail(preview: preview(episodeID: "unknown-episode"), configuration: .init())
        #expect(vm.selectedEpisode == nil)
        #expect(vm.primaryPlaybackIdentity == nil)
        #expect(try await db.fetchSeriesViewingPosition(mediaId: mediaID)?.episodeID == oldEpisodeID)
    }

    private func saveOldPosition(in db: DatabaseManager) async throws {
        try await db.saveSeriesViewingPosition(.init(seasonNumber: 1, episodeNumber: 3,
                                                       episodeID: oldEpisodeID, updatedAt: old), mediaId: mediaID)
    }

    private func waitUntil(_ ready: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadline {
            if await ready() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(await ready())
    }

    private func preview(episodeID: String? = nil, season: Int? = nil, episode: Int? = nil) -> MediaPreview {
        MediaPreview(id: mediaID, type: .series, title: "Night Shift", episodeId: episodeID,
                     seasonNumber: season, episodeNumber: episode)
    }

    private func fixture(adjacentSeason: AdjacentSeasonGate? = nil,
                         outage: RestorationOutage? = nil, extraEpisode: Episode? = nil,
                         tmdbID: Int? = nil) async throws -> (DetailViewModel, DatabaseManager) {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        return (model(db, adjacentSeason: adjacentSeason, outage: outage, extraEpisode: extraEpisode, tmdbID: tmdbID), db)
    }

    private func model(_ db: DatabaseManager, adjacentSeason: AdjacentSeasonGate? = nil,
                       outage: RestorationOutage? = nil, extraEpisode: Episode? = nil,
                       tmdbID: Int? = nil) -> DetailViewModel {
        let secrets = TestSecretStore()
        let app = AppState(database: db, secretStore: secrets,
                           settingsManager: SettingsManager(database: db, secretStore: secrets))
        let metadata = RestorationCatalog(
            item: MediaItem(id: mediaID, type: .series, title: "Night Shift", tmdbId: tmdbID),
            rows: [
                Episode(id: oldEpisodeID, mediaId: mediaID, seasonNumber: 1, episodeNumber: 3),
                Episode(id: lastEpisodeID, mediaId: mediaID, seasonNumber: 4, episodeNumber: 3)
            ] + (extraEpisode.map { [$0] } ?? []) + (adjacentSeason == nil ? [] : [
                Episode(id: "fixture-s5e1", mediaId: mediaID, seasonNumber: 5, episodeNumber: 1)
            ]), adjacentSeason: adjacentSeason, outage: outage)
        return DetailViewModel(appState: app, metadataProviderFactory: { _ in metadata },
                               indexerManager: StubIndexerManager(), debridManager: StubDebridManager(),
                               downloadManager: StubDownloadManager())
    }
}

private struct RestorationCatalog: DetailMetadataProviding {
    let item: MediaItem
    let rows: [Episode]
    let adjacentSeason: AdjacentSeasonGate?
    let outage: RestorationOutage?

    func getDetail(id: String, type: MediaType) async throws -> MediaItem {
        try await outage?.check("detail")
        return item
    }
    func getSeasons(id: String, type: MediaType) async throws -> [Season] {
        try await outage?.check("seasons")
        let missing = await outage?.omittedSeason
        return Set(rows.map(\.seasonNumber)).sorted().filter { $0 != missing }
            .map { Season(id: $0, seasonNumber: $0, name: "Season \($0)", episodeCount: 3) }
    }
    func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] {
        try await outage?.check("episodes")
        if season == 5, let adjacentSeason { await adjacentSeason.hold() }
        if await outage?.incompleteEpisodeSeason == season {
            return [Episode(id: "episode-omdb-tt9281098", mediaId: item.id, seasonNumber: season, episodeNumber: 2)]
        }
        return rows.filter { $0.seasonNumber == season }
    }
    func getRecommendations(tmdbId: Int, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        MetadataSearchResult(items: [], page: page, totalPages: 1, totalResults: 0)
    }
}

private actor RestorationOutage {
    private var stage: String?
    private var unauthorized = false
    private(set) var rejections = 0
    private(set) var omittedSeason: Int?
    private(set) var incompleteEpisodeSeason: Int?

    func omitSavedEpisode(season: Int, alsoOmitSeason: Bool) {
        omittedSeason = alsoOmitSeason ? season : nil
        incompleteEpisodeSeason = season
    }

    func restoreFullGuide() {
        omittedSeason = nil
        incompleteEpisodeSeason = nil
    }

    func block(_ stage: String?, unauthorized: Bool = false) {
        self.stage = stage
        self.unauthorized = unauthorized
    }

    func check(_ stage: String) throws {
        guard stage == self.stage else { return }
        rejections += 1
        if unauthorized { throw OMDbError.unauthorized }
        throw URLError(.notConnectedToInternet)
    }
}

private actor AdjacentSeasonGate {
    private var waiter: CheckedContinuation<Void, Never>?
    private var released = false
    private(set) var entered = false
    private(set) var wasCancelled: Bool?

    func hold() async {
        entered = true
        if !released { await withCheckedContinuation { waiter = $0 } }
        wasCancelled = Task.isCancelled
    }

    func release() {
        released = true
        waiter?.resume()
        waiter = nil
    }
}
