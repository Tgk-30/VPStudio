import Foundation
import Testing
#if os(visionOS)
import SwiftUI
import UIKit
#endif
@testable import VPStudio

@MainActor
@Suite("Reviewed series watch progress", .serialized)
struct SeriesWatchProgressReviewTests {
    private let id = "tt0944947"

    @Test func clearingASeasonKeepsUnfinishedEpisodesAndOtherSeasons() async throws {
        let (model, db) = try await fixture()
        try await saveResume(db, episode: "s2e2", seconds: 137)
        let resume = try #require(try await db.fetchWatchHistory(mediaId: id, episodeId: "s2e2"))
        #expect(resume.progress == 137)
        try await db.markEpisodeWatched(mediaId: id, episodeId: "s2e1", title: "Opening")
        try await db.markEpisodeWatched(mediaId: id, episodeId: "s1e1", title: "Other Season")
        await model.loadEpisodeWatchStates()
        let choice = try #require(model.reviewWatchProgress(.season, markWatched: false))
        #expect(choice.scopeTitle == "Season Two")
        #expect(choice.episodes.map(\.id) == ["s2e1", "s2e2"])
        // Opening or dismissing the review has no write side effect.
        #expect(try await db.fetchEpisodeWatchStates(mediaId: id)["s2e1"]?.isCompleted == true)
        #expect(await model.applyWatchProgress(choice) == nil)
        #expect(try await db.fetchWatchHistory(mediaId: id, episodeId: "s2e2") == resume)
        let states = try await db.fetchEpisodeWatchStates(mediaId: id)
        #expect(states["s2e1"] == nil && states["s1e1"]?.isCompleted == true)
        #expect(model.playbackHistory(for: model.episodes[1])?.progress == 137)
    }

    @Test func clearingSeriesMarksDoesNotRemoveNewerCompletionsOrResumePoints() async throws {
        let (model, db) = try await fixture()
        try await saveResume(db, episode: "s2e2", seconds: 189)
        let resume = try #require(try await db.fetchWatchHistory(mediaId: id, episodeId: "s2e2"))
        #expect(resume.progress == 189)
        try await db.markEpisodeWatched(mediaId: id, episodeId: "s2e1", title: "Opening")
        let choice = try #require(model.reviewWatchProgress(.series, markWatched: false))
        _ = try await db.saveWatchHistory(WatchHistory(id: "new-completion", mediaId: id, episodeId: "s3e1",
            title: "New completion", progress: 1, duration: 1, watchedAt: choice.reviewedAt.addingTimeInterval(1), isCompleted: true))
        #expect(await model.applyWatchProgress(choice) == nil)
        let states = try await db.fetchEpisodeWatchStates(mediaId: id)
        #expect(states["s2e1"] == nil && states["s3e1"]?.isCompleted == true)
        #expect(try await db.fetchWatchHistory(mediaId: id, episodeId: "s2e2") == resume)
    }

    @Test func wholeSeasonCompletionKeepsProgressRecordedAfterTheReview() async throws {
        let (model, db) = try await fixture()
        try await saveResume(db, episode: "s2e1", seconds: 42)
        let choice = try #require(model.reviewWatchProgress(.season, markWatched: true))
        try await saveResume(db, episode: "s2e2", seconds: 210, at: choice.reviewedAt.addingTimeInterval(2))
        let latest = try #require(try await db.fetchWatchHistory(mediaId: id, episodeId: "s2e2"))
        #expect(latest.progress == 210)
        #expect(await model.applyWatchProgress(choice) == nil)
        let rows = try await db.fetchWatchHistory()
        #expect(!rows.contains { $0.episodeId == "s2e1" && !$0.isCompleted })
        #expect(rows.contains(latest))
        #expect(model.playbackHistory(for: model.episodes[1])?.progress == 210)
    }

    @Test func seasonChangeOrTitleReplacementInvalidatesConfirmation() async throws {
        let (model, db) = try await fixture()
        let choice = try #require(model.reviewWatchProgress(.season, markWatched: true))
        model.selectedSeason = 3
        #expect(model.reviewWatchProgress(.season, markWatched: true) == nil)
        #expect(await model.applyWatchProgress(choice) != nil)
        let entire = try #require(model.reviewWatchProgress(.series, markWatched: false))
        model.mediaItem = MediaItem(id: "tt0903747", type: .series, title: "Different Series")
        #expect(await model.applyWatchProgress(entire) != nil)
        #expect(try await db.fetchWatchHistory().isEmpty)
    }

    @Test func aProvenCrossProviderEpisodeAliasLosesTheMarkButKeepsANewerRewatch() async throws {
        let (model, db) = try await fixture()
        let providerID = "previous-provider-opening"
        try await db.saveEpisodes([Episode(id: providerID, mediaId: id, seasonNumber: 2, episodeNumber: 1, title: "Opening")])
        try await db.markEpisodeWatched(mediaId: id, episodeId: providerID, title: "Opening")
        try await saveResume(db, episode: "s2e1", seconds: 96, at: Date().addingTimeInterval(1))
        let review = try #require(model.reviewWatchProgress(.season, markWatched: false))
        #expect(await model.applyWatchProgress(review) == nil)
        let states = try await db.fetchEpisodeWatchStates(mediaId: id)
        #expect(states[providerID] == nil)
        #expect(try await db.fetchWatchHistory(mediaId: id, episodeId: "s2e1")?.progress == 96)
    }

    @Test func contradictoryEpisodeCoordinateRefusesTheWholeSeasonEdit() async throws {
        let (model, db) = try await fixture()
        let identifier = "conflicting-provider-id"
        try await db.saveEpisodes([Episode(id: identifier, mediaId: id, seasonNumber: 1, episodeNumber: 2, title: "Previous Season")])
        model.episodes[1] = Episode(id: identifier, mediaId: id, seasonNumber: 2, episodeNumber: 2, title: "Night Watch")
        try await db.markEpisodeWatched(mediaId: id, episodeId: identifier, title: "Previous Season")
        try await db.markEpisodeWatched(mediaId: id, episodeId: "s2e1", title: "Season Two")
        let review = try #require(model.reviewWatchProgress(.season, markWatched: false))
        #expect(await model.applyWatchProgress(review)?.contains("couldn’t be matched safely") == true)
        let states = try await db.fetchEpisodeWatchStates(mediaId: id)
        #expect(states[identifier]?.isCompleted == true && states["s2e1"]?.isCompleted == true)
    }

    @Test(arguments: ["episode row", "Details action"])
    func clearingAnEpisodeMarkLeavesTheActiveRewatchAndItsHomeCard(action: String) async throws {
        let (model, db) = try await fixture()
        let episode = try #require(model.selectedEpisode)
        try await saveEarlierCompletion(db, episode: episode.id)
        try await saveResume(db, episode: episode.id, seconds: 164.25)
        let before = try #require(try await db.fetchWatchHistory(mediaId: id, episodeId: episode.id))
        await model.loadEpisodeWatchStates()
        #expect(model.isEpisodeWatched(episode))
        #expect(model.primaryPlaybackResumeTime == 164.25)

        if action == "episode row" {
            await model.toggleEpisodeWatched(episode)
        } else {
            await model.toggleCurrentWatchState()
        }
        #expect(try await db.fetchEpisodeWatchStates(mediaId: id).isEmpty)
        #expect(try await db.fetchWatchHistory() == [before])
        #expect(model.primaryPlaybackResumeTime == 164.25)
        let home = DiscoverViewModel(database: db)
        await home.loadContinueWatching()
        #expect(home.continueWatching.map(\.history) == [before])
    }

    @Test(arguments: ["episode", "season"])
    func reviewedMarkSkipsAnAlreadyWatchedProviderAliasWithoutClearingItsRewatch(scope: String) async throws {
        let (model, db) = try await fixture()
        let alias = "previous-catalog-opening"
        try await db.saveEpisodes([Episode(id: alias, mediaId: id, seasonNumber: 2, episodeNumber: 1)])
        try await saveEarlierCompletion(db, episode: alias)
        try await saveResume(db, episode: "s2e1", seconds: 192.25)
        let resume = try #require(try await db.fetchWatchHistory(mediaId: id, episodeId: "s2e1"))
        // The visible guide hasn't received its refreshed watch badges.
        #expect(model.selectedEpisode.map(model.isEpisodeWatched) == false)
        let edit = try #require(model.reviewWatchProgress(scope == "episode" ? .episode : .season, markWatched: true))
        #expect(await model.applyWatchProgress(edit) == nil)
        #expect(try await db.fetchWatchHistory(mediaId: id, episodeId: "s2e1") == resume)
        let finished = try await db.fetchWatchHistory().filter(\.isCompleted)
        #expect(Set(finished.compactMap(\.episodeId)) == (scope == "episode" ? [alias] : [alias, "s2e2"]))
        #expect(try await db.fetchDiscoverEpisodeContinuations().isEmpty)
    }

    @Test func reviewedMarkDoesNotSkipAnEpisodeWhoseCachedWatchedBadgeIsStale() async throws {
        let (model, db) = try await fixture()
        let episode = try #require(model.selectedEpisode)
        try await saveEarlierCompletion(db, episode: episode.id)
        await model.loadEpisodeWatchStates()
        #expect(model.isEpisodeWatched(episode))
        let edit = try #require(model.reviewWatchProgress(.season, markWatched: true))
        try await db.clearEpisodeWatchCompletions(mediaId: id, episodes: [episode], reviewedAt: Date())
        #expect(model.isEpisodeWatched(episode))
        #expect(await model.applyWatchProgress(edit) == nil)
        let watched = try await db.fetchEpisodeWatchStates(mediaId: id)
        #expect(Set(watched.keys) == ["s2e1", "s2e2"])
    }

    #if os(visionOS)
    @Test func rewatchProgressSheetRendersCompletionAndResumeAsSeparateStates() async throws {
        guard let folder = ProcessInfo.processInfo.environment["VPSTUDIO_REWATCH_RENDER"] else { return }
        let (model, db) = try await fixture()
        let episode = try #require(model.selectedEpisode)
        try await saveEarlierCompletion(db, episode: episode.id)
        try await saveResume(db, episode: episode.id, seconds: 164.25)
        await model.loadEpisodeWatchStates()
        #expect(model.isEpisodeWatched(episode) && model.primaryPlaybackResumeTime == 164.25)
        for (name, size) in [("standard", DynamicTypeSize.large), ("ax5", .accessibility5)] {
            let view = SeriesWatchProgressContent(viewModel: model, review: nil, notice: nil, failed: false,
                isSaving: false, onReview: { _, _ in }, onConfirm: {}, onCancel: {})
                .frame(width: 520)
                .padding(20)
                .background(.black)
                .environment(\.colorScheme, .dark)
                .environment(\.dynamicTypeSize, size)
            let png = try #require(ImageRenderer(content: view).uiImage?.pngData())
            try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("rewatch-progress-\(name).png"))
        }
    }
    #endif

    private func saveEarlierCompletion(_ db: DatabaseManager, episode: String) async throws {
        try await db.saveWatchHistory(WatchHistory(id: "completed-\(episode)", mediaId: id, episodeId: episode,
            title: "Harbor", progress: 2_400, duration: 2_400, watchedAt: Date().addingTimeInterval(-120), isCompleted: true))
    }

    private func fixture() async throws -> (DetailViewModel, DatabaseManager) {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let title = MediaItem(id: id, type: .series, title: "Harbor at Dusk")
        try await db.saveMediaItem(title)
        let model = DetailViewModel(appState: AppState(database: db, secretStore: TestSecretStore()))
        model.mediaItem = title
        model.seasons = [Season(id: 2, seasonNumber: 2, name: "Season Two", overview: nil,
            posterPath: nil, episodeCount: 2, airDate: nil)]
        model.selectedSeason = 2
        model.episodes = [Episode(id: "s2e1", mediaId: id, seasonNumber: 2, episodeNumber: 1, title: "The Opening"),
                          Episode(id: "s2e2", mediaId: id, seasonNumber: 2, episodeNumber: 2, title: "Night Watch")]
        model.selectedEpisode = model.episodes.first
        return (model, db)
    }

    private func saveResume(_ db: DatabaseManager, episode: String, seconds: Double,
                            at date: Date = Date().addingTimeInterval(-30)) async throws {
        _ = try await db.saveWatchHistory(WatchHistory(id: "resume-\(episode)", mediaId: id, episodeId: episode, title: "Harbor",
            progress: seconds, duration: 2_400, watchedAt: date, isCompleted: false))
    }
}
