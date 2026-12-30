import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@Suite("Go to the last watched episode", .serialized)
@MainActor
struct DetailLastWatchedGuideTests {
    private nonisolated static let series = MediaItem(id: "series-omdb-tt1234567", type: .series, title: "Fixture Series")
    private nonisolated static let watched = Episode(id: "tt12345671", mediaId: series.id, seasonNumber: 2, episodeNumber: 4,
        title: "The Return", runtime: 42)
    private nonisolated static let browsed = Episode(id: "tt12345672", mediaId: series.id, seasonNumber: 4, episodeNumber: 5,
        title: "A Later Season")
    private nonisolated static let marked = Episode(id: "tt12345673", mediaId: series.id, seasonNumber: 4, episodeNumber: 6,
        title: "A Watched Marker")
    private let configuration = MetadataProviderConfiguration()

    @Test(arguments: [false, true])
    func opensThePlayedEpisodeDespiteNewerBrowsingAndWatchedMarkers(legacyCoordinate: Bool) async throws {
        let (model, app, provider) = try await fixture(legacyCoordinate: legacyCoordinate)
        let before = try await app.database.fetchWatchHistory()
        let old = try #require(try await app.database.fetchSeriesViewingPosition(mediaId: Self.series.id))
        #expect(old.seasonNumber == 4 && old.episodeID == Self.browsed.id)
        let result = await model.goToLastWatchedEpisode(configuration: configuration)
        let expected = try #require(EpisodePlaybackCoordinate(season: 2, episode: 4))
        #expect(result == .selected(expected))
        #expect(model.selectedSeason == 2 && model.selectedEpisode == Self.watched)
        #expect(model.primaryPlaybackResumeTime == 118.75 && model.episodeRailRestorationID == Self.watched.id)
        #expect(model.canFilterCompletedGuideEpisodes)
        #expect(await provider.reads.filter { $0 == 2 }.count == 1)

        let deadline = ContinuousClock.now + .seconds(2)
        var bookmark = try await app.database.fetchSeriesViewingPosition(mediaId: Self.series.id)
        while bookmark?.episodeID != Self.watched.id && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
            bookmark = try await app.database.fetchSeriesViewingPosition(mediaId: Self.series.id)
        }
        #expect(bookmark?.episodeID == Self.watched.id && bookmark?.seasonNumber == 2)
        #expect(try await app.database.fetchWatchHistory() == before && app.activePlayerSession == nil)
    }

    @Test func repositionsTheExistingSeasonWithoutLoadingItsCatalogAgain() async throws {
        let (model, app, provider) = try await fixture()
        let neighbor = Episode(id: "tt12345674", mediaId: Self.series.id, seasonNumber: 2, episodeNumber: 5)
        model.selectedSeason = 2
        model.episodes = [Self.watched, neighbor]
        model.selectedEpisode = neighbor
        let oldVisit = model.episodeGuideVisitID
        let result = await model.goToLastWatchedEpisode(configuration: configuration)
        let expected = try #require(EpisodePlaybackCoordinate(season: 2, episode: 4))
        #expect(result == .selected(expected))
        #expect(model.selectedEpisode == Self.watched && model.episodeGuideVisitID != oldVisit)
        #expect(await provider.reads.isEmpty && app.activePlayerSession == nil)
    }

    @Test func aReplacementAtTheSameNumberCannotTakeOverTheCurrentGuide() async throws {
        let (model, app, provider) = try await fixture()
        var replacement = Self.watched
        replacement.id = "other-episode-at-the-same-coordinate"
        await provider.replace(replacement)
        let before = try await app.database.fetchSeriesViewingPosition(mediaId: Self.series.id)
        let result = await model.goToLastWatchedEpisode(configuration: configuration)
        #expect(result == .unavailable)
        #expect(model.selectedEpisode == Self.browsed && model.episodes == [Self.browsed, Self.marked])
        #expect(try await app.database.fetchSeriesViewingPosition(mediaId: Self.series.id) == before)
        #expect(app.activePlayerSession == nil)
    }

    enum Change: CaseIterable, Sendable {
        case newCheckpoint, guestMode, retiredView
    }

    @Test(arguments: Change.allCases)
    func aReadHeldBeforeNavigationCannotOverrideNewerState(change: Change) async throws {
        let (model, app, provider) = try await fixture()
        await provider.holdNext()
        let before = try await app.database.fetchSeriesViewingPosition(mediaId: Self.series.id)
        var ownsNavigation = true
        let request = Task {
            await model.goToLastWatchedEpisode(configuration: configuration, stillOwnsNavigation: { ownsNavigation })
        }
        defer { Task { await provider.release() } }
        let deadline = ContinuousClock.now + .seconds(2)
        while !(await provider.isHeld), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(await provider.isHeld)
        let expected: DetailViewModel.LastWatchedGuideOutcome
        switch change {
        case .newCheckpoint:
            try await app.database.saveWatchHistory(checkpoint(Self.browsed, at: 300, seconds: 33))
            expected = .changed
        case .guestMode:
            _ = try await app.database.setGuestModeAndUpdateSearchHistoryAuthority("true")
            expected = .guest
        case .retiredView:
            ownsNavigation = false
            expected = .superseded
        }
        await provider.release()
        #expect(await request.value == expected)
        #expect(model.selectedEpisode == Self.browsed && model.selectedSeason == 4)
        #expect(try await app.database.fetchSeriesViewingPosition(mediaId: Self.series.id) == before)
        #expect(app.activePlayerSession == nil)
    }

    @Test func guestModeDoesNotLookUpAnySeason() async throws {
        let (model, app, provider) = try await fixture()
        _ = try await app.database.setGuestModeAndUpdateSearchHistoryAuthority("true")
        let result = await model.goToLastWatchedEpisode(configuration: configuration)
        #expect(result == .guest)
        #expect(await provider.reads.isEmpty && model.selectedEpisode == Self.browsed)
    }

    @Test func choosingLastWatchedWaitsForTheSeriesCheckpointAlreadySubmittedByClose() async throws {
        let (model, app, provider) = try await fixture()
        let (held, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        var writeStarted = false
        let write = app.playbackCheckpointQueue.enqueue(
            checkpoint: .init(mediaID: Self.series.id, episodeID: Self.marked.id), catalogEpisode: Self.marked
        ) {
            writeStarted = true
            for await _ in held {}
            do { try await app.database.saveWatchHistory(checkpoint(Self.marked, at: 310, seconds: 43.25)) }
            catch { Issue.record(error) }
        }
        let deadline = ContinuousClock.now + .seconds(2)
        while !writeStarted, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(writeStarted)
        var outcome: DetailViewModel.LastWatchedGuideOutcome?
        let choose = Task { outcome = await model.goToLastWatchedEpisode(configuration: configuration) }
        for _ in 0..<35 where outcome == nil { try await Task.sleep(for: .milliseconds(5)) }
        let returnedWhileHeld = outcome != nil
        #expect(!returnedWhileHeld)
        #expect(model.selectedSeason == 4 && model.selectedEpisode == Self.browsed)
        #expect(await provider.reads.isEmpty)
        release.finish()
        await write.value
        await choose.value
        let expected = try #require(EpisodePlaybackCoordinate(season: 4, episode: 6))
        #expect(outcome == .selected(expected))
        #expect(model.selectedEpisode == Self.marked && model.primaryPlaybackResumeTime == 43.25)
        #expect(app.activePlayerSession == nil)
    }

    @Test func aHeldCheckpointForAnotherSeriesDoesNotDelayTheGuide() async throws {
        let (model, app, _) = try await fixture()
        let (held, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        var writeStarted = false
        let write = app.playbackCheckpointQueue.enqueue(
            checkpoint: .init(mediaID: "series-omdb-tt99999999", episodeID: "s2e4")
        ) {
            writeStarted = true
            for await _ in held {}
        }
        let deadline = ContinuousClock.now + .seconds(2)
        while !writeStarted, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(writeStarted)
        var outcome: DetailViewModel.LastWatchedGuideOutcome?
        let choose = Task { outcome = await model.goToLastWatchedEpisode(configuration: configuration) }
        let completion = ContinuousClock.now + .seconds(1)
        while outcome == nil, ContinuousClock.now < completion { try await Task.sleep(for: .milliseconds(5)) }
        let expected = try #require(EpisodePlaybackCoordinate(season: 2, episode: 4))
        #expect(outcome == .selected(expected))
        release.finish()
        await write.value
        await choose.value
        #expect(model.selectedEpisode == Self.watched && app.activePlayerSession == nil)
    }

    #if os(visionOS)
    @Test(arguments: [false, true])
    func theShortcutAndItsRecoveryKeepTheirFullLabels(largest: Bool) throws {
        let width = largest ? 368 : 548
        for (name, checking, outcome) in [("ready", false, nil), ("checking", true, nil),
                ("unavailable", false, DetailViewModel.LastWatchedGuideOutcome.unavailable)] {
            func doNotActivate() { Issue.record("Detached render invoked a guide action") }
            let view = DetailLastWatchedGuideAction(isChecking: checking, isDisabled: false, outcome: outcome,
                open: doNotActivate, cancel: doNotActivate)
                .padding(16).frame(width: CGFloat(width), alignment: .leading)
                .background(VPColor.abyss)
                .environment(\.colorScheme, .dark)
                .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let image = try #require(renderer.uiImage)
            #expect(image.size.width == Double(width) && image.size.height >= 76)
            if let output = ProcessInfo.processInfo.environment["VPSTUDIO_LAST_WATCHED_GUIDE_RENDER"] {
                let url = URL(fileURLWithPath: output).appendingPathComponent("\(name)-\(largest ? "largest" : "standard").png")
                try #require(image.pngData()).write(to: url)
            }
        }
    }
    #endif

    private func fixture(legacyCoordinate: Bool = false) async throws -> (DetailViewModel, AppState, Catalog) {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        try await db.saveMediaItem(Self.series)
        try await db.saveEpisodes([Self.watched, Self.browsed, Self.marked])
        var actual = checkpoint(Self.watched, at: 100, seconds: 118.75)
        if legacyCoordinate { actual.episodeId = "s02e04" }
        try await db.saveWatchHistory(actual)
        try await db.saveWatchHistory(checkpoint(Self.marked, at: 250, seconds: 1, isCompleted: true))
        try await db.saveSeriesViewingPosition(.init(seasonNumber: 4, episodeNumber: 5, episodeID: Self.browsed.id,
            updatedAt: Date(timeIntervalSince1970: 200)), mediaId: Self.series.id)
        let secrets = TestSecretStore()
        let app = AppState(database: db, secretStore: secrets, settingsManager: SettingsManager(database: db, secretStore: secrets))
        let provider = Catalog()
        let model = DetailViewModel(appState: app, metadataProviderFactory: { _ in provider })
        model.mediaItem = Self.series
        model.seasons = Self.seasons
        model.selectedSeason = 4
        model.episodes = [Self.browsed, Self.marked]
        model.selectedEpisode = Self.browsed
        return (model, app, provider)
    }

    private func checkpoint(_ episode: Episode, at time: TimeInterval, seconds: Double, isCompleted: Bool = false) -> WatchHistory {
        .init(id: episode.id, mediaId: episode.mediaId, episodeId: episode.id, title: episode.title ?? "",
            progress: seconds, duration: isCompleted ? 1 : 2_400,
            watchedAt: Date(timeIntervalSince1970: time), isCompleted: isCompleted)
    }

    private nonisolated static let seasons = [Season(id: 2, seasonNumber: 2, name: "Season 2", episodeCount: 4),
                                  Season(id: 4, seasonNumber: 4, name: "Season 4", episodeCount: 6)]

    private actor Catalog: DetailMetadataProviding {
        private var target = DetailLastWatchedGuideTests.watched
        private(set) var reads: [Int] = []
        private var willHold = false
        private var pending: CheckedContinuation<Void, Never>?
        var isHeld: Bool { pending != nil }
        func holdNext() { willHold = true }
        func release() {
            willHold = false
            pending?.resume()
            pending = nil
        }
        func replace(_ episode: Episode) { target = episode }
        func getDetail(id: String, type: MediaType) async throws -> MediaItem { DetailLastWatchedGuideTests.series }
        func getSeasons(id: String, type: MediaType) async throws -> [Season] { DetailLastWatchedGuideTests.seasons }
        func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] {
            reads.append(season)
            if willHold {
                willHold = false
                await withCheckedContinuation { pending = $0 }
            }
            return season == 2 ? [target] : [DetailLastWatchedGuideTests.browsed, DetailLastWatchedGuideTests.marked]
        }
        func getRecommendations(tmdbId: Int, type: MediaType, page: Int) async throws -> MetadataSearchResult {
            .init(items: [], page: page, totalPages: 1, totalResults: 0)
        }
    }
}
