import Foundation
import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import VPStudio

@Suite("Detail Scroll Regressions", .serialized)
struct DetailScrollRegressionTests {
    #if !VPSTUDIO_EPISODE_RAIL_ALIAS_BASELINE
    @Test @MainActor func episodeRailRemountUsesTheManualAnchorInsteadOfRecenteringTheSavedEpisode() {
        let viewport = DetailEpisodeRailViewport(), visit = UUID()
        let episodes = railInventory(["s4e2", "s4e3", "s4e8", "s4e9"])
        let original = viewport.attach(visit: visit, inventory: episodes)
        #expect(viewport.restore(savedEpisode: "s4e3", visit: visit, layout: original) == .center("s4e3"))
        #expect(viewport.restore(savedEpisode: "s4e3", visit: visit, layout: original) == nil)

        viewport.update(.tracking, visibleEpisode: "s4e3", layout: original)
        #expect(viewport.restore(savedEpisode: "s4e2", visit: visit, layout: original) == nil)
        viewport.update(.moved, visibleEpisode: "s4e8", layout: original)
        viewport.visibilityChanged("s4e9", layout: original)
        viewport.visibilityChanged(nil, layout: original)
        viewport.update(.still, visibleEpisode: nil, layout: original)
        #expect(viewport.restore(savedEpisode: "s4e3", visit: visit, layout: original) == nil)

        // A finder or large-text branch replaces the horizontal scroll view.
        viewport.detach(owner: original.owner)
        let remount = viewport.attach(visit: visit, inventory: episodes)
        viewport.update(.moved, visibleEpisode: "s4e2", layout: original)
        viewport.detach(owner: original.owner)
        #expect(viewport.restore(savedEpisode: "s4e3", visit: visit, layout: remount) == .leading("s4e9"))
        viewport.visibilityChanged("s4e2", layout: remount) // passive layout
        #expect(viewport.restore(savedEpisode: "s4e3", visit: visit, layout: remount) == nil)

        let newVisit = UUID()
        let fresh = viewport.attach(visit: newVisit, inventory: episodes)
        #expect(viewport.restore(savedEpisode: "s4e3", visit: visit, layout: fresh) == nil)
        #expect(viewport.restore(savedEpisode: "s4e3", visit: newVisit, layout: fresh) == .center("s4e3"))
    }

    @Test @MainActor func episodeRailWaitsForTheActualTargetAndDoesNotGuessDuringReflowOrTouch() throws {
        let viewport = DetailEpisodeRailViewport(), visit = UUID()
        let episodes = railInventory(["s5e1", "s5e2", "s5e7"])
        let mount = viewport.attach(visit: visit, inventory: episodes)
        viewport.update(.tracking, visibleEpisode: "s5e1", layout: mount)
        #expect(viewport.restore(savedEpisode: "s5e7", visit: visit, layout: mount) == nil)
        viewport.update(.still, visibleEpisode: "s5e1", layout: mount)
        let partial = try #require(viewport.replaceInventory(railInventory(["s5e1"]), replacing: mount))
        #expect(viewport.restore(savedEpisode: "s5e7", visit: visit, layout: partial) == nil)
        let complete = try #require(viewport.replaceInventory(episodes, replacing: partial))
        #expect(viewport.restore(savedEpisode: "s5e7", visit: visit, layout: complete) == .center("s5e7"))
        viewport.update(.moved, visibleEpisode: "s5e2", layout: complete)
        viewport.update(.still, visibleEpisode: "s4e2", layout: complete)
        viewport.detach(owner: complete.owner)
        let remount = viewport.attach(visit: visit, inventory: railInventory(["s5e1", "s5e7"]))
        #expect(viewport.restore(savedEpisode: "s5e7", visit: visit, layout: remount) == nil)
        let restored = try #require(viewport.replaceInventory(episodes, replacing: remount))
        #expect(viewport.restore(savedEpisode: "s5e7", visit: visit, layout: restored) == .leading("s5e2"))
    }

    @Test @MainActor func oldEpisodeInventoryCannotEndAnActiveGestureOrOverwriteItsAnchor() throws {
        let viewport = DetailEpisodeRailViewport(), visit = UUID()
        let shown = railInventory(["s5e1", "s5e18", "s5e19"])
        let first = viewport.attach(visit: visit, inventory: shown)
        viewport.update(.moved, visibleEpisode: "s5e18", layout: first)
        let fresh = try #require(viewport.replaceInventory(railInventory(["s5e1", "provider-s5e18", "s5e19"]), replacing: first))
        // Same ID in both layouts: membership alone couldn't reject this.
        viewport.visibilityChanged("s5e19", layout: first)
        viewport.update(.still, visibleEpisode: "s5e19", layout: first)
        #expect(viewport.replaceInventory(shown, replacing: first) == nil)
        #expect(viewport.restore(savedEpisode: "s5e1", visit: visit, layout: fresh) == nil)
        viewport.update(.still, visibleEpisode: nil, layout: fresh)
        #expect(viewport.restore(savedEpisode: "s5e1", visit: visit, layout: fresh) == .leading("provider-s5e18"))
        #expect(viewport.restore(savedEpisode: "s5e1", visit: visit, layout: fresh) == nil)
    }

    @Test @MainActor func rebindingDeclinesAnAmbiguousForeignOrRecycledCatalogRow() throws {
        let viewport = DetailEpisodeRailViewport(), visit = UUID()
        let shown = railInventory(["s5e1", "s5e18"])
        var layout = viewport.attach(visit: visit, inventory: shown)
        viewport.update(.moved, visibleEpisode: "s5e18", layout: layout)
        viewport.update(.still, visibleEpisode: nil, layout: layout)
        let refusals = [
            railInventory(["provider-s5e18"], mediaID: "another-title"),
            railInventory(["provider-s5e18", "second-s5e18"]),
            railInventory(["provider-s5e18", "provider-s5e18"]),
            DetailEpisodeRailInventory([
                Episode(id: "s5e18", mediaId: "this-series", seasonNumber: 5, episodeNumber: 19),
                Episode(id: "provider-s5e18", mediaId: "this-series", seasonNumber: 5, episodeNumber: 18)
            ]),
            DetailEpisodeRailInventory([Episode(id: "provider-s5e19", mediaId: "this-series", seasonNumber: 5, episodeNumber: 18)])
        ]
        for inventory in refusals {
            layout = try #require(viewport.replaceInventory(inventory, replacing: layout))
            #expect(viewport.restore(savedEpisode: "s5e1", visit: visit, layout: layout) == nil)
        }
        let agreed = try #require(viewport.replaceInventory(railInventory(["provider-s5e18"]), replacing: layout))
        #expect(viewport.restore(savedEpisode: nil, visit: visit, layout: agreed) == .leading("provider-s5e18"))
    }

    @Test @MainActor func reappearingEpisodeCanRestoreOnceWithoutMovingOnTailAppends() throws {
        let viewport = DetailEpisodeRailViewport(), visit = UUID()
        let first = viewport.attach(visit: visit, inventory: railInventory(["s5e1", "s5e18"]))
        viewport.update(.moved, visibleEpisode: "s5e18", layout: first)
        viewport.update(.still, visibleEpisode: nil, layout: first)
        let partial = try #require(viewport.replaceInventory(railInventory(["s5e1"]), replacing: first))
        #expect(viewport.restore(savedEpisode: "s5e1", visit: visit, layout: partial) == nil)
        let settled = try #require(viewport.replaceInventory(railInventory(["s5e1", "s5e18"]), replacing: partial))
        #expect(viewport.restore(savedEpisode: "s5e1", visit: visit, layout: settled) == .leading("s5e18"))
        let appended = try #require(viewport.replaceInventory(railInventory(["s5e1", "s5e18", "s5e20"]), replacing: settled))
        #expect(viewport.restore(savedEpisode: "s5e1", visit: visit, layout: appended) == nil)
    }

    private func railInventory(_ ids: [String], mediaID: String = "this-series") -> DetailEpisodeRailInventory {
        .init(ids.map { id in
            let coordinate = EpisodePlaybackCoordinate(episodeID: id)!
            return Episode(id: id, mediaId: mediaID, seasonNumber: coordinate.season, episodeNumber: coordinate.episode)
        })
    }
    #endif

    @Test @MainActor func sameSeasonRemountKeepsTheEpisodeWhenOnlyItsCatalogIDChanges() {
        let viewport = DetailEpisodeRailViewport(), visit = UUID()
        #if VPSTUDIO_EPISODE_RAIL_ALIAS_BASELINE
        let first = viewport.attach(visit: visit)
        viewport.update(.moved, visibleEpisode: "s5e18", in: ["s5e1", "s5e18", "s5e19"], owner: first)
        viewport.detach(owner: first)
        let remount = viewport.attach(visit: visit)
        let restored = viewport.restore(savedEpisode: "s5e1", in: ["s5e1", "new-catalog-s5e18", "s5e19"], visit: visit, owner: remount)
        #else
        let first = viewport.attach(visit: visit, inventory: railInventory(["s5e1", "s5e18", "s5e19"]))
        viewport.update(.moved, visibleEpisode: "s5e18", layout: first)
        viewport.detach(owner: first.owner)
        let remount = viewport.attach(visit: visit, inventory: railInventory(["s5e1", "new-catalog-s5e18", "s5e19"]))
        let restored = viewport.restore(savedEpisode: "s5e1", visit: visit, layout: remount)
        #endif
        #expect(restored == .leading("new-catalog-s5e18"))
    }

    @Test @MainActor func returningToAnEarlierSeasonRestoresItsLateSavedEpisode() async throws {
        let appState = try await makeIsolatedAppState()
        let database = appState.database
        let mediaID = "series-omdb-tt1234567"
        let pilot = makeEpisode(mediaID: mediaID, season: 1, episode: 1, title: "Pilot")
        let selectedEarlier = makeEpisode(mediaID: mediaID, season: 1, episode: 2, title: "Remember This Episode")
        let latest = makeEpisode(mediaID: mediaID, season: 2, episode: 1, title: "The New Season")
        let title = "Remember Both Seasons"
        let metadata = ScrollRegressionMetadataProvider(detailResult: MediaItem(id: mediaID, type: .series, title: title),
            seasonsResult: [Season(id: 1, seasonNumber: 1, name: "Season 1", episodeCount: 2),
                            Season(id: 2, seasonNumber: 2, name: "Season 2", episodeCount: 1)],
            episodesBySeason: [1: [pilot, selectedEarlier], 2: [latest]])
        let now = Date()
        let current = SeriesViewingPosition(seasonNumber: 2, episodeNumber: 1, episodeID: latest.id,
                                            updatedAt: now.addingTimeInterval(-60))
        try await database.saveSeriesViewingPosition(current, mediaId: mediaID)
        // A prior Detail view's earlier decision finishes after the newer one.
        try await database.saveSeriesViewingPosition(.init(seasonNumber: 1, episodeNumber: 2,
            episodeID: selectedEarlier.id, updatedAt: now.addingTimeInterval(-120)), mediaId: mediaID)

        let model = DetailViewModel(appState: appState, metadataProviderFactory: { _ in metadata },
            indexerManager: ScrollRegressionIndexerManager(resultsByContext: [:]))
        let preview = MediaPreview(id: mediaID, type: .series, title: title)
        await model.loadDetail(preview: preview, apiKey: "fixture")
        try #require(model.selectedSeason == 2 && model.selectedEpisode?.id == latest.id)
        let beforeVisit = model.episodeGuideVisitID
        await model.loadSeason(1, apiKey: "fixture")
        #expect(model.selectedEpisode?.id == selectedEarlier.id && model.episodeRailRestorationID == selectedEarlier.id)
        #expect(model.episodes.map(\.id) == [pilot.id, selectedEarlier.id])
        let earlierVisit = model.episodeGuideVisitID
        #expect(earlierVisit != beforeVisit)
        #expect(model.selectEpisodeFromVisibleGuide(pilot))
        #expect(model.episodeGuideVisitID == earlierVisit)
        #expect(try await database.fetchWatchHistory().isEmpty)
    }

    #if os(visionOS)
    /// On the real page, the season control stays usable while another
    /// season's episodes are still loading, so a slow season can't lock it:
    /// choosing another season through it starts that season's read. Text size
    /// is pinned so the control's layout doesn't follow the simulator setting.
    @Test @MainActor func theSeasonControlStaysUsableWhileASeasonLoads() async throws {
        let typeSize = DynamicTypeSize.large
        let app = try await makeIsolatedAppState()
        let series = MediaItem(id: "series-omdb-tt1000322", type: .series, title: "The Way South")
        let seasons = (1...3).map { Season(id: $0, seasonNumber: $0, name: "Season \($0)",
            overview: nil, posterPath: nil, episodeCount: 1, airDate: nil) }
        let old = makeEpisode(mediaID: series.id, season: 2, episode: 1, title: "Detour")
        let chosen = makeEpisode(mediaID: series.id, season: 3, episode: 1, title: "Arrival")
        let provider = HeldGuideSeasonReads(series: series, seasons: seasons, old: old, chosen: chosen, oldReadFails: false)
        defer { Task { await provider.release() } }
        let model = DetailViewModel(appState: app, metadataProviderFactory: { _ in provider },
            indexerManager: ScrollRegressionIndexerManager(resultsByContext: [:]))
        model.mediaItem = series
        model.seasons = seasons
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            DetailView(preview: MediaPreview(id: series.id, type: .series, title: series.title),
                       initialViewModel: model, disablesAutomaticLoading: true)
        }.environment(app).environment(\.dynamicTypeSize, typeSize), width: 1_100, height: 1_600)
        defer { host.close() }
        let mounted = ContinuousClock.now + .seconds(3)
        while !host.accessibleText().contains(where: { $0.contains("Season 3") }), ContinuousClock.now < mounted {
            try await Task.sleep(for: .milliseconds(25))
        }
        let configuration = MetadataProviderConfiguration(omdbApiKey: "offline-fixture")
        #expect(model.chooseSeasonFromGuide(2, configuration: configuration))
        let deadline = ContinuousClock.now + .seconds(2)
        while await !provider.isHolding, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        let holding = await provider.isHolding, loading = model.isLoading(.seasonEpisodes)
        try #require(holding && loading)

        var control: NSObject?
        let shown = ContinuousClock.now + .seconds(2)
        while control == nil, ContinuousClock.now < shown {
            control = SwiftUIViewDiagnosticHost.elements(host.rootView).first { $0.accessibilityLabel == "Season 3" }
            if control == nil { try await Task.sleep(for: .milliseconds(25)) }
        }
        let traits = control?.accessibilityTraits ?? []
        #expect(control != nil, "no season control: \(host.accessibleText())")
        #expect(!traits.contains(.notEnabled), "the season control is locked while a season loads")

        // Use it: Season 3 is chosen and its read starts while Season 2 is still held.
        #expect(control?.accessibilityActivate() == true, "the season control didn't respond")
        let choiceDeadline = ContinuousClock.now + .seconds(3)
        while await !provider.requests.contains(3), ContinuousClock.now < choiceDeadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        let requests = await provider.requests, season = model.selectedSeason
        #expect(season == 3)
        #expect(requests.contains(3), "choosing Season 3 didn't load it: \(requests)")
    }
    #endif

    @Test(arguments: [false, true])
    @MainActor
    func theNewestGuideSeasonOpensWhileTheOldProviderReadIsStillHeld(oldReadFails: Bool) async throws {
        let app = try await makeIsolatedAppState()
        let series = MediaItem(id: "series-omdb-tt1000321", type: .series, title: "The Way North")
        let seasons = (1...3).map { Season(id: $0, seasonNumber: $0, name: "Season \($0)",
            overview: nil, posterPath: nil, episodeCount: 1, airDate: nil) }
        let old = makeEpisode(mediaID: series.id, season: 2, episode: 1, title: "Detour")
        let chosen = makeEpisode(mediaID: series.id, season: 3, episode: 1, title: "Arrival")
        let provider = HeldGuideSeasonReads(series: series, seasons: seasons, old: old, chosen: chosen,
                                            oldReadFails: oldReadFails)
        let model = DetailViewModel(appState: app, metadataProviderFactory: { _ in provider },
            indexerManager: ScrollRegressionIndexerManager(resultsByContext: [:]))
        model.mediaItem = series
        model.seasons = seasons
        try await app.database.saveMediaItem(series)
        let configuration = MetadataProviderConfiguration(omdbApiKey: "offline-fixture")
        #expect(!model.chooseSeasonFromGuide(1, configuration: configuration))
        #expect(!model.chooseSeasonFromGuide(4, configuration: configuration))
        #expect(model.chooseSeasonFromGuide(2, configuration: configuration))

        let clock = ContinuousClock()
        let heldDeadline = clock.now + .seconds(2)
        while await !provider.isHolding && clock.now < heldDeadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        let didHold = await provider.isHolding
        #expect(didHold)
        #expect(model.selectedSeason == 2 && model.isLoading(.seasonEpisodes))
        #expect(try await app.database.fetchSeriesViewingPosition(mediaId: series.id) == nil)
        #expect(model.canBrowseEpisodeSeasons)
        #expect(!model.chooseSeasonFromGuide(2, configuration: configuration))
        #expect(model.chooseSeasonFromGuide(3, configuration: configuration))
        let chosenDeadline = clock.now + .seconds(2)
        while (model.selectedSeason != 3 || model.isLoading(.seasonEpisodes)
               || model.isRestoringSeasonSelection) && clock.now < chosenDeadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await provider.isHolding)
        #expect(model.selectedSeason == 3 && model.episodes == [chosen])
        #expect(model.error == nil)
        await provider.release()
        let releaseDeadline = clock.now + .seconds(2)
        while await provider.oldReadWasCancelled == nil && clock.now < releaseDeadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await provider.oldReadWasCancelled == true)
        #expect(await provider.requests == [2, 3])
        #expect(try await app.database.fetchSeriesViewingPosition(mediaId: series.id)?.seasonNumber == 3)
        #expect(try await app.database.fetchWatchHistory().isEmpty)
        #expect(model.episodes == [chosen] && model.error == nil)
        #expect(app.activePlayerSession == nil)
    }

    @Test(arguments: [false, true])
    @MainActor
    func findAnExactEpisodeInAnotherSeasonWhenTheCurrentGuideIsUnavailable(timesOut: Bool) async throws {
        let app = try await makeIsolatedAppState()
        let series = MediaItem(id: "series-omdb-tt1000324", type: .series, title: "Out of the Fog")
        let seasons = [2, 4].map { Season(id: $0, seasonNumber: $0, name: "Season \($0)", episodeCount: 4) }
        let target = makeEpisode(mediaID: series.id, season: 4, episode: 3, title: "Found")
        let decoy = makeEpisode(mediaID: series.id, season: 4, episode: 2, title: "Neighbor")
        let provider = ScrollRegressionMetadataProvider(detailResult: series, seasonsResult: seasons,
            episodesBySeason: [4: [decoy, target]], failingSeason: timesOut ? 2 : nil)
        let indexer = ScrollRegressionIndexerManager(resultsByContext: [:])
        let model = DetailViewModel(appState: app, metadataProviderFactory: { _ in provider }, indexerManager: indexer)
        defer { model.cancelInFlightWork() }
        try await app.database.saveMediaItem(series)
        try await app.database.saveWatchHistory(.init(id: "saved-target", mediaId: series.id, episodeId: target.id,
            title: series.title, progress: 97.75, duration: 600, watchedAt: Date(), isCompleted: false), catalogEpisode: target)
        let savedPosition = SeriesViewingPosition(seasonNumber: 4, episodeNumber: 3, episodeID: target.id, updatedAt: Date())
        try await app.database.saveSeriesViewingPosition(savedPosition, mediaId: series.id)
        model.mediaItem = series
        model.seasons = seasons
        let configuration = MetadataProviderConfiguration(omdbApiKey: "offline-fixture")
        try #require(model.chooseSeasonFromGuide(2, configuration: configuration))
        try await waitForGuideSeason(model, season: 2)
        let failure = model.seasonGuideFailure
        #expect((failure != nil) == timesOut)
        #expect(model.episodes.isEmpty && model.selectedEpisode == nil && model.primaryPlaybackIdentity == nil)
        #expect(try await app.database.fetchSeriesViewingPosition(mediaId: series.id) == savedPosition)
        let unopened = DetailEpisodeGuideProjection(text: nil, season: 2, seasons: model.seasons, episodes: model.episodes)
        #expect(unopened.canFindEpisodes)
        let noAlternate = DetailEpisodeGuideProjection(text: nil, season: 2, seasons: Array(seasons.prefix(1)), episodes: [])
        #expect(!noAlternate.canFindEpisodes)

        let query = "Season 4, Episode 3"
        let find = DetailEpisodeGuideProjection(text: query, season: 2, seasons: model.seasons, episodes: model.episodes)
        let alternate = try #require(find.suggestedSeason)
        #expect(find.episodes.isEmpty && alternate.seasonNumber == 4)
        // This adapter supports both the IMDb and stable catalog IDs.
        // An empty or failed first lookup uses the second ID for the same season.
        let requestsBeforeChoice = await provider.episodeRequests
        #expect(requestsBeforeChoice == [2, 2])
        try #require(model.chooseSeasonFromGuide(alternate.seasonNumber, configuration: configuration, restoresPreviousEpisode: false))
        try await waitForGuideSeason(model, season: 4)
        if let failure { await model.retrySeasonGuide(failure, configuration: configuration) }
        #expect(model.seasonGuideFailure == nil && model.selectedEpisode == nil)
        let results = DetailEpisodeGuideProjection(text: query, season: 4, seasons: model.seasons, episodes: model.episodes)
        #expect(results.episodes == [target])
        #expect(model.selectEpisodeFromVisibleGuide(target))
        #expect(model.primaryPlaybackResumeTime == 97.75)
        let requestsAfterChoice = await provider.episodeRequests
        #expect(requestsAfterChoice == [2, 2, 4])
        #expect(model.torrentSearch.results.isEmpty && app.activePlayerSession == nil)
    }

    @Test @MainActor func retrySeasonFailureRereadsOnlyThatGuideAndCannotReuseAnOldError() async throws {
        let app = try await makeIsolatedAppState()
        let series = MediaItem(id: "series-omdb-tt1000325", type: .series, title: "Open Again")
        let episode = makeEpisode(mediaID: series.id, season: 2, episode: 4, title: "Back Again")
        let seasons = [Season(id: 2, seasonNumber: 2, name: "Season 2", episodeCount: 4)]
        let provider = ScrollRegressionMetadataProvider(detailResult: series, seasonsResult: seasons,
            episodesBySeason: [2: [episode]], failingSeason: 2)
        let model = DetailViewModel(appState: app, metadataProviderFactory: { _ in provider },
            indexerManager: ScrollRegressionIndexerManager(resultsByContext: [:]))
        model.mediaItem = series
        model.seasons = seasons
        try await app.database.saveMediaItem(series)
        let config = MetadataProviderConfiguration(omdbApiKey: "offline-fixture")
        try #require(model.chooseSeasonFromGuide(2, configuration: config, restoresPreviousEpisode: false))
        try await waitForGuideSeason(model, season: 2)
        let first = try #require(model.seasonGuideFailure)
        await model.retrySeasonGuide(first, configuration: config)
        let second = try #require(model.seasonGuideFailure)
        #expect(first != second && model.error == nil)
        await provider.restoreSeasonReads()
        await model.retrySeasonGuide(first, configuration: config)
        let requestsAfterStaleRetry = await provider.episodeRequests
        #expect(requestsAfterStaleRetry == [2, 2, 2, 2])
        await model.retrySeasonGuide(second, configuration: config)
        #expect(model.episodes == [episode] && model.seasonGuideFailure == nil)
        #expect(model.selectedEpisode == nil && model.primaryPlaybackIdentity == nil)
        let requestsAfterRecovery = await provider.episodeRequests
        #expect(requestsAfterRecovery == [2, 2, 2, 2, 2])
        #expect(try await app.database.fetchWatchHistory().isEmpty)
        #expect(app.activePlayerSession == nil && model.torrentSearch.results.isEmpty)
    }

    @Test(arguments: [false, true])
    @MainActor
    func failedSeasonNavigationPreservesResumeUntilItsGuideIsReady(newerBookmark: Bool) async throws {
        let app = try await makeIsolatedAppState()
        let series = MediaItem(id: "series-omdb-tt1000333", type: .series, title: "Start Again")
        let seasons = [1, 2].map { Season(id: $0, seasonNumber: $0, name: "Season \($0)", episodeCount: 4) }
        let prior = makeEpisode(mediaID: series.id, season: 1, episode: 3, title: "Last Working Episode")
        let next = makeEpisode(mediaID: series.id, season: 2, episode: 1, title: "New Season")
        let provider = ScrollRegressionMetadataProvider(detailResult: series, seasonsResult: seasons,
            episodesBySeason: [1: [prior], 2: [next]], failingSeason: 2)
        let config = MetadataProviderConfiguration(omdbApiKey: "offline-fixture")
        let db = app.database
        try await db.saveMediaItem(series)
        let earlier = Date(timeIntervalSince1970: 1_000)
        let original = SeriesViewingPosition(seasonNumber: 1, episodeNumber: 3, episodeID: prior.id, updatedAt: earlier)
        try await db.saveSeriesViewingPosition(original, mediaId: series.id)
        try await db.saveWatchHistory(.init(id: "before-unavailable-season", mediaId: series.id, episodeId: prior.id,
            title: series.title, progress: 123.75, duration: 700, watchedAt: earlier, isCompleted: false), catalogEpisode: prior)
        let originalHistory = try await db.fetchWatchHistory()
        let preview = MediaPreview(id: series.id, type: .series, title: series.title)
        func makeModel() -> DetailViewModel {
            DetailViewModel(appState: app, metadataProviderFactory: { _ in provider },
                indexerManager: ScrollRegressionIndexerManager(resultsByContext: [:]))
        }
        let model = makeModel()
        let reopened = makeModel()
        defer { model.cancelInFlightWork(); reopened.cancelInFlightWork() }
        await model.loadDetail(preview: preview, configuration: config)
        try #require(model.selectedEpisode == prior && model.primaryPlaybackResumeTime == 123.75)
        try #require(model.chooseSeasonFromGuide(2, configuration: config))
        try await waitForGuideSeason(model, season: 2)
        let failure = try #require(model.seasonGuideFailure)
        #expect(model.selectedEpisode == nil && model.primaryPlaybackIdentity == nil)
        #expect(try await db.fetchSeriesViewingPosition(mediaId: series.id) == original)
        await reopened.loadDetail(preview: preview, configuration: config)
        #expect(reopened.selectedEpisode == prior && reopened.primaryPlaybackResumeTime == 123.75)

        var chosenWhileOffline = original
        chosenWhileOffline.updatedAt = Date()
        if newerBookmark { try await db.saveSeriesViewingPosition(chosenWhileOffline, mediaId: series.id) }
        await provider.restoreSeasonReads()
        await model.retrySeasonGuide(failure, configuration: config)
        try #require(model.episodes == [next] && model.seasonGuideFailure == nil)
        if !newerBookmark {
            // The save is serialized but background-owned. Wait for the
            // database to report the completed visit, not just the new rows.
            let deadline = ContinuousClock.now + .seconds(2)
            while try await db.fetchSeriesViewingPosition(mediaId: series.id)?.seasonNumber != 2,
                  ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            #expect(try await db.fetchSeriesViewingPosition(mediaId: series.id)?.seasonNumber == 2)
        } else {
            #expect(try await db.fetchSeriesViewingPosition(mediaId: series.id) == chosenWhileOffline)
        }
        #expect(try await db.fetchSeriesEpisodeSelection(mediaId: series.id, season: 1)?.episodeID == prior.id)
        #expect(try await db.fetchWatchHistory() == originalHistory)
        #expect(app.activePlayerSession == nil)
    }

    @Test(arguments: [true, false])
    @MainActor
    func firstOpenRetriesOnlyTheKnownSeasonAndKeepsTheRequestedEpisode(matches: Bool) async throws {
        let app = try await makeIsolatedAppState()
        let series = MediaItem(id: "series-omdb-tt14986406", type: .series, title: "Bleach: Thousand-Year Blood War")
        let seasons = [1, 2].map { Season(id: $0, seasonNumber: $0, name: "Season \($0)", episodeCount: 4) }
        let prior = makeEpisode(mediaID: series.id, season: 1, episode: 4, title: "Earlier Season")
        let neighbor = makeEpisode(mediaID: series.id, season: 2, episode: 3, title: "Last Watched")
        let exact = makeEpisode(mediaID: series.id, season: 2, episode: 4, title: "Requested Episode")
        let rows = matches ? [neighbor, exact] : [neighbor]
        let provider = ScrollRegressionMetadataProvider(detailResult: series,
            seasonsResult: seasons, episodesBySeason: [1: [prior], 2: rows], failingSeason: 2)
        let model = DetailViewModel(appState: app, metadataProviderFactory: { _ in provider },
            indexerManager: ScrollRegressionIndexerManager(resultsByContext: [:]))
        defer { model.cancelInFlightWork() }
        let configuration = MetadataProviderConfiguration(omdbApiKey: "offline-fixture")
        let db = app.database
        try await db.saveMediaItem(series)
        let progress = WatchHistory(id: "neighbor-progress", mediaId: series.id, episodeId: neighbor.id,
            title: series.title, progress: 134.25, duration: 700, watchedAt: Date(), isCompleted: false)
        try await db.saveWatchHistory(progress, catalogEpisode: neighbor)
        let bookmark = SeriesViewingPosition(seasonNumber: 2, episodeNumber: 3, episodeID: neighbor.id, updatedAt: Date())
        try await db.saveSeriesViewingPosition(bookmark, mediaId: series.id)
        let storedBookmark = try await db.fetchSeriesViewingPosition(mediaId: series.id)
        var preview = MediaPreview(id: series.id, type: .series, title: series.title)
        preview.seasonNumber = 2
        preview.episodeNumber = 4

        await model.loadDetail(preview: preview, configuration: configuration)
        #expect(model.error == nil && model.mediaItem?.id == series.id && model.seasons == seasons)
        #expect(model.canBrowseEpisodeSeasons && model.selectedSeason == 2)
        #expect(model.selectedEpisode == nil && model.unavailableEpisodeTarget == nil)
        let first = try #require(model.seasonGuideFailure, "The first open needs the guide’s inline Retry")
        #expect(first.season == 2)
        await model.retrySeasonGuide(first, configuration: configuration)
        let second = try #require(model.seasonGuideFailure)
        #expect(first != second && model.selectedEpisode == nil)
        let before = await provider.episodeRequests
        await provider.restoreSeasonReads()
        await model.retrySeasonGuide(first, configuration: configuration)
        #expect(await provider.episodeRequests == before)
        await model.retrySeasonGuide(second, configuration: configuration)
        #expect(await provider.episodeRequests == before + [2])
        #expect(await provider.detailReads == 1)
        #expect(await provider.seasonReads == 1)
        #expect(model.error == nil && model.seasonGuideFailure == nil && model.episodes == rows)
        if matches {
            #expect(model.selectedEpisode == exact && model.episodeRailRestorationID == exact.id)
            #expect(model.unavailableEpisodeTarget == nil)
            #expect(model.primaryPlaybackResumeTime == nil)
        } else {
            #expect(model.selectedEpisode == nil && model.primaryPlaybackIdentity == nil)
            #expect(model.unavailableEpisodeTarget?.coordinate == .init(season: 2, episode: 4))
        }
        #expect(try await db.fetchSeriesViewingPosition(mediaId: series.id) == storedBookmark)
        #expect(try await db.fetchWatchHistory().map(\.id) == [progress.id])
        #expect(app.activePlayerSession == nil && model.torrentSearch.results.isEmpty)

        if !matches {
            try #require(model.chooseSeasonFromGuide(1, configuration: configuration, restoresPreviousEpisode: false))
            try await waitForGuideSeason(model, season: 1)
            #expect(model.episodes == [prior] && model.unavailableEpisodeTarget == nil)
        }
    }

    #if os(visionOS)
    @Test @MainActor func seasonGuideRecoveryActionsRenderAtStandardAndLargestText() throws {
        for (name, width, size) in [("standard", CGFloat(560), DynamicTypeSize.large),
                                    ("largest", CGFloat(380), .accessibility5)] {
            var actions = 0
            let recovery = VStack(alignment: .leading, spacing: VPSpace.snug) {
                DetailSeasonReadFailureCard(seasonName: "Season 2", isBusy: false) { actions += 1 }
                DetailEpisodeFindButton(searchesOtherSeasons: true, isOpening: false) { actions += 1 }
            }
            let renderer = ImageRenderer(content: recovery.padding(20).frame(width: width)
                .background(VPColor.abyss).environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, size))
            renderer.scale = 2
            let image = try #require(renderer.cgImage)
            #expect(image.width == Int(width * 2) && image.height > 300)
            #expect(actions == 0)
            if let path = ProcessInfo.processInfo.environment["VPSTUDIO_DETAIL_SEASON_RECOVERY_OUTPUT"] {
                let folder = URL(fileURLWithPath: path, isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let png = try #require(UIImage(cgImage: image).pngData())
                try png.write(to: folder.appending(path: "season-recovery-\(name).png"))
            }
        }
    }
    #endif

    @Test @MainActor func guideReusesLoadedSeasonsButRereadsTheLatestEpisodeCheckpoint() async throws {
        let app = try await makeIsolatedAppState()
        let mediaID = "series-omdb-tt1000322"
        let item = MediaItem(id: mediaID, type: .series, title: "Already Loaded")
        let preview = MediaPreview(id: mediaID, type: .series, title: item.title)
        let first = makeEpisode(mediaID: mediaID, season: 1, episode: 1, title: "Arrival")
        let next = makeEpisode(mediaID: mediaID, season: 2, episode: 1, title: "Departure")
        let latest = makeEpisode(mediaID: mediaID, season: 2, episode: 2, title: "Return")
        let provider = ScrollRegressionMetadataProvider(detailResult: item,
            seasonsResult: [Season(id: 1, seasonNumber: 1, name: "Season 1", episodeCount: 1),
                            Season(id: 2, seasonNumber: 2, name: "Season 2", episodeCount: 2)],
            episodesBySeason: [1: [first], 2: [next, latest]])
        let model = DetailViewModel(appState: app, metadataProviderFactory: { _ in provider },
            indexerManager: ScrollRegressionIndexerManager(resultsByContext: [:]))
        let configuration = MetadataProviderConfiguration(omdbApiKey: "local-fixture")
        await model.loadDetail(preview: preview, configuration: configuration)
        try #require(await provider.episodeRequests == [1, 2])
        try await app.database.saveSeriesViewingPosition(.init(seasonNumber: 2, episodeNumber: 2,
            episodeID: latest.id, updatedAt: Date()), mediaId: mediaID)
        try await app.database.saveWatchHistory(.init(id: "after-prefetch", mediaId: mediaID, episodeId: latest.id,
            title: item.title, progress: 73.25, duration: 300, watchedAt: Date(), isCompleted: false))

        try #require(model.chooseSeasonFromGuide(2, configuration: configuration))
        try await waitForGuideSeason(model, season: 2)
        #expect(model.episodes == [next, latest] && model.selectedEpisode == latest)
        #expect(model.episodeRailRestorationID == latest.id)
        #expect(model.primaryPlaybackResumeTime == 73.25)
        try #require(model.chooseSeasonFromGuide(1, configuration: configuration))
        try await waitForGuideSeason(model, season: 1)
        #expect(model.episodes == [first])
        try #require(model.chooseSeasonFromGuide(2, configuration: configuration, restoresPreviousEpisode: false))
        try await waitForGuideSeason(model, season: 2)
        #expect(model.episodes == [next, latest] && model.selectedEpisode == nil)
        let requests = await provider.episodeRequests
        print("QA_EPISODE_GUIDE_REQUESTS \(requests) checkpoint=73.25")
        #expect(requests == [1, 2])
        #expect(app.activePlayerSession == nil)
    }

    @Test @MainActor func guideDoesNotReuseASeasonAfterAProviderChangeOrExplicitReload() async throws {
        let app = try await makeIsolatedAppState()
        let mediaID = "series-omdb-tt1000323"
        let item = MediaItem(id: mediaID, type: .series, title: "Updated Catalog")
        let preview = MediaPreview(id: mediaID, type: .series, title: item.title)
        let seasons = (1...2).map { Season(id: $0, seasonNumber: $0, name: "Season \($0)", episodeCount: 1) }
        let first = makeEpisode(mediaID: mediaID, season: 1, episode: 1, title: "Arrival")
        let old = makeEpisode(mediaID: mediaID, season: 2, episode: 1, title: "Original")
        let replacement = Episode(id: "replacement-provider-s2e1", mediaId: mediaID, seasonNumber: 2,
            episodeNumber: 1, title: "Revised")
        let originalProvider = ScrollRegressionMetadataProvider(detailResult: item, seasonsResult: seasons,
            episodesBySeason: [1: [first], 2: [old]])
        let replacementProvider = ScrollRegressionMetadataProvider(detailResult: item, seasonsResult: seasons,
            episodesBySeason: [1: [first], 2: [replacement]])
        let original = MetadataProviderConfiguration(omdbApiKey: "original-fixture")
        let revised = MetadataProviderConfiguration(omdbApiKey: "revised-fixture")
        let model = DetailViewModel(appState: app, metadataConfigurationProviderFactory: {
            $0 == original ? originalProvider : replacementProvider
        }, indexerManager: ScrollRegressionIndexerManager(resultsByContext: [:]))

        await model.loadDetail(preview: preview, configuration: original)
        try #require(await originalProvider.episodeRequests == [1, 2])
        try #require(model.chooseSeasonFromGuide(2, configuration: revised))
        try await waitForGuideSeason(model, season: 2)
        #expect(model.episodes == [replacement])
        #expect(await replacementProvider.episodeRequests == [2])

        await model.loadDetail(preview: preview, configuration: revised)
        #expect(model.selectedSeason == 2 && model.episodes == [replacement])
        #expect(await replacementProvider.episodeRequests == [2, 2])
    }

    @MainActor
    private func waitForGuideSeason(_ model: DetailViewModel, season: Int) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while (model.selectedSeason != season || model.isLoading(.seasonEpisodes)
               || model.isRestoringSeasonSelection) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(model.selectedSeason == season && !model.isLoading(.seasonEpisodes)
                     && !model.isRestoringSeasonSelection && model.error == nil)
    }

    @Test
    func seriesScrollPolicyKeepsTorrentsSectionVisibleForSelectedEpisodeContext() {
        #expect(
            SeriesDetailScrollPolicy.shouldShowTorrentsSection(
                mediaType: .series,
                hasSelectedEpisode: true,
                isLoadingTorrentSearch: false,
                didSearch: false,
                hasTorrentResults: false
            )
        )

        #expect(
            SeriesDetailScrollPolicy.shouldShowTorrentsSection(
                mediaType: .series,
                hasSelectedEpisode: false,
                isLoadingTorrentSearch: false,
                didSearch: false,
                hasTorrentResults: false
            ) == false
        )

        #expect(
            SeriesDetailScrollPolicy.shouldShowTorrentsSection(
                mediaType: .series,
                hasSelectedEpisode: true,
                isLoadingTorrentSearch: true,
                didSearch: false,
                hasTorrentResults: false
            )
        )
    }

    @Test
    func scrollPolicyDoesNotAutoScrollEpisodeSelection() {
        #expect(
            SeriesDetailScrollPolicy.shouldScrollToResults(
                tappedEpisodeID: "s1e4",
                currentSelectedEpisodeID: "s1e4",
                isTaskCancelled: false
            ) == false
        )

        #expect(
            SeriesDetailScrollPolicy.shouldScrollToResults(
                tappedEpisodeID: "s1e4",
                currentSelectedEpisodeID: "s1e5",
                isTaskCancelled: false
            ) == false
        )

        #expect(
            SeriesDetailScrollPolicy.shouldScrollToResults(
                tappedEpisodeID: "s1e4",
                currentSelectedEpisodeID: "s1e4",
                isTaskCancelled: true
            ) == false
        )
    }

    @Test
    func primaryPlayPolicyTreatsSeasonSwitchingAsBusy() {
        #expect(
            SeriesPrimaryPlayPolicy.isBusy(
                isLocalPlayLoading: false,
                isPlayerOpening: false,
                isLoadingSeasonEpisodes: true
            )
        )

        #expect(
            SeriesPrimaryPlayPolicy.isBusy(
                isLocalPlayLoading: false,
                isPlayerOpening: false,
                isLoadingSeasonEpisodes: false
            ) == false
        )
    }

    @Test
    func seriesDetailPresentationPolicyFormatsMetadataAndEpisodeText() {
        #expect(SeriesDetailPresentationPolicy.seasonCountText(0) == nil)
        #expect(SeriesDetailPresentationPolicy.seasonCountText(1) == "1 Season")
        #expect(SeriesDetailPresentationPolicy.seasonCountText(3) == "3 Seasons")

        #expect(SeriesDetailPresentationPolicy.runtimeText(minutes: nil) == nil)
        #expect(SeriesDetailPresentationPolicy.runtimeText(minutes: 0) == nil)
        #expect(SeriesDetailPresentationPolicy.runtimeText(minutes: 42) == "42m")
        #expect(SeriesDetailPresentationPolicy.runtimeText(minutes: 151) == "2h 31m")
        #expect(SeriesDetailPresentationPolicy.imdbRatingText(nil) == nil)
        #expect(SeriesDetailPresentationPolicy.imdbRatingText(0) == nil)
        #expect(SeriesDetailPresentationPolicy.imdbRatingText(8.26) == "8.3 IMDb")

        #expect(SeriesDetailPresentationPolicy.episodeContextText(season: 2, episodeNumber: 7) == "S2:E7")
        #expect(SeriesDetailPresentationPolicy.episodeRuntimeText(minutes: nil) == nil)
        #expect(SeriesDetailPresentationPolicy.episodeRuntimeText(minutes: 0) == nil)
        #expect(SeriesDetailPresentationPolicy.episodeRuntimeText(minutes: 51) == "\u{2022} 51m")
        #expect(SeriesDetailPresentationPolicy.episodeTitle(nil, episodeNumber: 4) == "Episode 4")
        #expect(SeriesDetailPresentationPolicy.episodeTitle("", episodeNumber: 4) == "Episode 4")
        #expect(SeriesDetailPresentationPolicy.episodeTitle("Finale", episodeNumber: 4) == "Finale")
    }

    @Test
    func seriesDetailPresentationPolicyFormatsWatchStates() {
        #expect(SeriesDetailPresentationPolicy.episodeAccessibilityLabel(
            episodeNumber: 5,
            title: "The Return"
        ) == "Episode 5, The Return")
        #expect(SeriesDetailPresentationPolicy.episodeAccessibilityLabel(
            episodeNumber: 5,
            title: nil
        ) == "Episode 5")

        #expect(SeriesDetailPresentationPolicy.episodeAccessibilityValue(state: .watched, isSelected: true) == "Watched, selected")
        #expect(SeriesDetailPresentationPolicy.episodeAccessibilityValue(state: .watched, isSelected: false) == "Watched")
        #expect(SeriesDetailPresentationPolicy.episodeAccessibilityValue(state: .notWatched, isSelected: true) == "Not watched, selected")
        #expect(SeriesDetailPresentationPolicy.episodeAccessibilityValue(state: .notWatched, isSelected: false) == "Not watched")

        #expect(SeriesDetailPresentationPolicy.episodePlayback(history: nil, isWatched: true).state.label == "Watched")
        #expect(SeriesDetailPresentationPolicy.episodePlayback(history: nil, isWatched: false).state.label == "Not watched")
        #expect(SeriesDetailPresentationPolicy.episodeWatchActionTitle(isWatched: true) == "Mark Episode as Unwatched")
        #expect(SeriesDetailPresentationPolicy.episodeWatchActionTitle(isWatched: false) == "Mark Episode as Watched")

        #expect(SeriesDetailPresentationPolicy.watchStatusIcon(for: .watched) == "checkmark.circle.fill")
        #expect(SeriesDetailPresentationPolicy.watchStatusIcon(for: .inProgress) == "play.circle.fill")
        #expect(SeriesDetailPresentationPolicy.watchStatusIcon(for: .notWatched) == "circle")
        #expect(SeriesDetailPresentationPolicy.watchStatusIcon(for: .selectionRequired) == "rectangle.and.hand.point.up.left.fill")

        #expect(SeriesDetailPresentationPolicy.selectedEpisodeWatchState(
            hasSelectedEpisode: false,
            isSelectedEpisodeCompleted: true
        ) == .selectionRequired)
        #expect(SeriesDetailPresentationPolicy.selectedEpisodeWatchState(
            hasSelectedEpisode: true,
            isSelectedEpisodeCompleted: true
        ) == .watched)
        #expect(SeriesDetailPresentationPolicy.selectedEpisodeWatchState(
            hasSelectedEpisode: true,
            isSelectedEpisodeCompleted: false
        ) == .notWatched)
    }

    @Test
    func seriesWatchProgressLabelUsesSeasonTotalOrWatchedFallback() {
        #expect(SeriesDetailPresentationPolicy.seriesWatchProgressLabel(
            watchedCount: 0,
            seasonEpisodeCounts: []
        ) == "Series Actions")
        #expect(SeriesDetailPresentationPolicy.seriesWatchProgressLabel(
            watchedCount: 4,
            seasonEpisodeCounts: [10, 8]
        ) == "4/18 watched")
        #expect(SeriesDetailPresentationPolicy.seriesWatchProgressLabel(
            watchedCount: 6,
            seasonEpisodeCounts: [2, 1]
        ) == "6/6 watched")
    }

    @Test
    @MainActor
    func successfulSeriesSearchMarksCurrentEpisodeContextAndClearsFreshness() async throws {
        let appState = try await makeIsolatedAppState()
        let selectedEpisode = makeEpisode(mediaID: "ttscroll1", season: 1, episode: 1, title: "Pilot")
        let indexer = ScrollRegressionIndexerManager(
            resultsByContext: [
                "s1e1": [Fixtures.torrent(hash: "hash-s1e1", title: "Scroll.Show.S01E01.1080p")]
            ]
        )
        let viewModel = DetailViewModel(appState: appState, indexerManager: indexer)
        viewModel.mediaItem = MediaItem(id: "ttscroll1", type: .series, title: "Scroll Show", tmdbId: 101)
        viewModel.selectedSeason = 1
        viewModel.selectedEpisode = selectedEpisode

        await viewModel.searchTorrents()

        #expect(viewModel.torrentSearch.results.map(\.infoHash) == ["hash-s1e1"])
        #expect(viewModel.lastSearchEpisodeId == selectedEpisode.id)
        #expect(viewModel.lastSearchContextKey == "ttscroll1-s1e1")
        #expect(viewModel.requiresFreshEpisodeSearch == false)
    }

    @Test
    @MainActor
    func episodeChangeThenResearchClearsFreshnessForNewEpisode() async throws {
        let appState = try await makeIsolatedAppState()
        let episodeOne = makeEpisode(mediaID: "ttscroll2", season: 1, episode: 1, title: "Pilot")
        let episodeTwo = makeEpisode(mediaID: "ttscroll2", season: 1, episode: 2, title: "Episode 2")
        let indexer = ScrollRegressionIndexerManager(
            resultsByContext: [
                "s1e1": [Fixtures.torrent(hash: "hash-s1e1", title: "Scroll.Show.S01E01.1080p")],
                "s1e2": [Fixtures.torrent(hash: "hash-s1e2", title: "Scroll.Show.S01E02.1080p")]
            ]
        )
        let viewModel = DetailViewModel(appState: appState, indexerManager: indexer)
        viewModel.mediaItem = MediaItem(id: "ttscroll2", type: .series, title: "Scroll Show", tmdbId: 102)
        viewModel.selectedSeason = 1
        viewModel.selectedEpisode = episodeOne

        await viewModel.searchTorrents()
        #expect(viewModel.requiresFreshEpisodeSearch == false)

        viewModel.selectEpisode(episodeTwo)
        #expect(viewModel.requiresFreshEpisodeSearch)
        #expect(viewModel.torrentSearch.results.isEmpty)

        await viewModel.searchTorrents()

        #expect(viewModel.torrentSearch.results.map(\.infoHash) == ["hash-s1e2"])
        #expect(viewModel.lastSearchEpisodeId == episodeTwo.id)
        #expect(viewModel.lastSearchContextKey == "ttscroll2-s1e2")
        #expect(viewModel.requiresFreshEpisodeSearch == false)
    }

    @Test
    @MainActor
    func loadDetailPreselectsFirstSeasonButLeavesEpisodeUnselectedWithoutContext() async throws {
        let appState = try await makeIsolatedAppState()
        let seasonOneEpisodes = [
            makeEpisode(mediaID: "ttscroll3", season: 1, episode: 1, title: "Pilot"),
            makeEpisode(mediaID: "ttscroll3", season: 1, episode: 2, title: "Episode 2")
        ]
        let metadata = ScrollRegressionMetadataProvider(
            detailResult: MediaItem(id: "ttscroll3", type: .series, title: "Scroll Show", tmdbId: 103),
            seasonsResult: [
                Season(id: 1, seasonNumber: 1, name: "Season 1", overview: nil, posterPath: nil, episodeCount: 2, airDate: nil)
            ],
            episodesBySeason: [1: seasonOneEpisodes]
        )
        let viewModel = DetailViewModel(
            appState: appState,
            metadataProviderFactory: { _ in metadata },
            indexerManager: ScrollRegressionIndexerManager(resultsByContext: [:])
        )

        await viewModel.loadDetail(
            preview: MediaPreview(
                id: "ttscroll3",
                type: .series,
                title: "Scroll Show",
                year: 2026,
                posterPath: nil,
                imdbRating: nil,
                tmdbId: 103
            ),
            apiKey: "test-omdb-key"
        )

        #expect(viewModel.selectedSeason == 1)
        #expect(viewModel.selectedEpisode == nil)
        #expect(viewModel.episodes.map(\.id) == seasonOneEpisodes.map(\.id))
    }

    @Test
    @MainActor
    func seasonChangeClearsStaleEpisodeAndResultsBeforeNewEpisodesArrive() async throws {
        let appState = try await makeIsolatedAppState()
        let seasonOneEpisodes = [
            makeEpisode(mediaID: "ttscroll-loading", season: 1, episode: 1, title: "Pilot")
        ]
        let seasonTwoEpisodes = [
            makeEpisode(mediaID: "ttscroll-loading", season: 2, episode: 1, title: "Season 2 Premiere")
        ]
        let metadata = DelayedScrollRegressionMetadataProvider(
            detailResult: MediaItem(id: "ttscroll-loading", type: .series, title: "Scroll Show", tmdbId: 204),
            seasonsResult: [
                Season(id: 1, seasonNumber: 1, name: "Season 1", overview: nil, posterPath: nil, episodeCount: 1, airDate: nil),
                Season(id: 2, seasonNumber: 2, name: "Season 2", overview: nil, posterPath: nil, episodeCount: 1, airDate: nil)
            ],
            episodesBySeason: [
                1: seasonOneEpisodes,
                2: seasonTwoEpisodes
            ],
            delayedSeason: 2,
            delayNanoseconds: 50_000_000
        )
        let indexer = ScrollRegressionIndexerManager(
            resultsByContext: [
                "s1e1": [Fixtures.torrent(hash: "hash-s1e1", title: "Scroll.Show.S01E01.1080p")]
            ]
        )
        let viewModel = DetailViewModel(
            appState: appState,
            metadataProviderFactory: { _ in metadata },
            indexerManager: indexer
        )
        viewModel.error = .indexer(.queryFailed("stale"))

        await viewModel.loadDetail(
            preview: MediaPreview(
                id: "ttscroll-loading",
                type: .series,
                title: "Scroll Show",
                year: 2026,
                posterPath: nil,
                imdbRating: nil,
                tmdbId: 204
            ),
            apiKey: "test-omdb-key"
        )
        await viewModel.searchTorrents()

        let loadTask = Task {
            await viewModel.loadSeason(2, apiKey: "")
        }
        await Task.yield()

        #expect(viewModel.selectedSeason == 2)
        #expect(viewModel.selectedEpisode == nil)
        #expect(viewModel.episodes.isEmpty)
        #expect(viewModel.torrentSearch.results.isEmpty)
        #expect(viewModel.error == nil)
        #expect(viewModel.isLoading(.seasonEpisodes))

        await loadTask.value

        #expect(viewModel.selectedEpisode == nil)
        #expect(viewModel.episodes.map(\.id) == seasonTwoEpisodes.map(\.id))
    }

    @Test
    @MainActor
    func seasonChangeResetsSelectionInvalidatesOldResultsAndResearchClearsFreshness() async throws {
        let appState = try await makeIsolatedAppState()
        let seasonOneEpisodes = [
            makeEpisode(mediaID: "ttscroll4", season: 1, episode: 1, title: "Pilot"),
            makeEpisode(mediaID: "ttscroll4", season: 1, episode: 2, title: "Episode 2")
        ]
        let seasonTwoEpisodes = [
            makeEpisode(mediaID: "ttscroll4", season: 2, episode: 1, title: "Season 2 Premiere"),
            makeEpisode(mediaID: "ttscroll4", season: 2, episode: 2, title: "Season 2 Episode 2")
        ]
        let metadata = ScrollRegressionMetadataProvider(
            detailResult: MediaItem(id: "ttscroll4", type: .series, title: "Scroll Show", tmdbId: 104),
            seasonsResult: [
                Season(id: 1, seasonNumber: 1, name: "Season 1", overview: nil, posterPath: nil, episodeCount: 2, airDate: nil),
                Season(id: 2, seasonNumber: 2, name: "Season 2", overview: nil, posterPath: nil, episodeCount: 2, airDate: nil)
            ],
            episodesBySeason: [
                1: seasonOneEpisodes,
                2: seasonTwoEpisodes
            ]
        )
        let indexer = ScrollRegressionIndexerManager(
            resultsByContext: [
                "s1e1": [Fixtures.torrent(hash: "hash-s1e1", title: "Scroll.Show.S01E01.1080p")],
                "s2e1": [Fixtures.torrent(hash: "hash-s2e1", title: "Scroll.Show.S02E01.1080p")]
            ]
        )
        let viewModel = DetailViewModel(
            appState: appState,
            metadataProviderFactory: { _ in metadata },
            indexerManager: indexer
        )
        viewModel.streams = [Fixtures.stream(fileName: "old.mkv")]
        viewModel.error = .indexer(.queryFailed("stale"))

        await viewModel.loadDetail(
            preview: MediaPreview(
                id: "ttscroll4",
                type: .series,
                title: "Scroll Show",
                year: 2026,
                posterPath: nil,
                imdbRating: nil,
                tmdbId: 104
            ),
            apiKey: "test-omdb-key"
        )
        await viewModel.searchTorrents()
        #expect(viewModel.requiresFreshEpisodeSearch == false)

        viewModel.streams = [Fixtures.stream(fileName: "stale-after-search.mkv")]
        viewModel.error = .indexer(.queryFailed("stale again"))

        await viewModel.loadSeason(2, apiKey: "")

        #expect(viewModel.selectedSeason == 2)
        #expect(viewModel.selectedEpisode == nil)
        #expect(viewModel.torrentSearch.results.isEmpty)
        #expect(viewModel.streams.isEmpty)
        #expect(viewModel.error == nil)
        #expect(viewModel.requiresFreshEpisodeSearch)

        viewModel.selectEpisode(seasonTwoEpisodes[0])
        #expect(viewModel.requiresFreshEpisodeSearch)

        await viewModel.searchTorrents()

        #expect(viewModel.torrentSearch.results.map(\.infoHash) == ["hash-s2e1"])
        #expect(viewModel.lastSearchEpisodeId == seasonTwoEpisodes.first?.id)
        #expect(viewModel.lastSearchContextKey == "ttscroll4-s2e1")
        #expect(viewModel.requiresFreshEpisodeSearch == false)
    }

    @Test
    @MainActor
    func staleSeasonResponseDoesNotOverwriteNewerSeasonSelection() async throws {
        let appState = try await makeIsolatedAppState()
        let seasonOneEpisodes = [
            makeEpisode(mediaID: "ttscroll-race", season: 1, episode: 1, title: "Pilot")
        ]
        let seasonTwoEpisodes = [
            makeEpisode(mediaID: "ttscroll-race", season: 2, episode: 1, title: "Season 2 Premiere")
        ]
        let metadata = DelayedScrollRegressionMetadataProvider(
            detailResult: MediaItem(id: "ttscroll-race", type: .series, title: "Race Show", tmdbId: 304),
            seasonsResult: [
                Season(id: 1, seasonNumber: 1, name: "Season 1", overview: nil, posterPath: nil, episodeCount: 1, airDate: nil),
                Season(id: 2, seasonNumber: 2, name: "Season 2", overview: nil, posterPath: nil, episodeCount: 1, airDate: nil)
            ],
            episodesBySeason: [
                1: seasonOneEpisodes,
                2: seasonTwoEpisodes
            ],
            delayedSeason: 2,
            delayNanoseconds: 60_000_000
        )
        let viewModel = DetailViewModel(
            appState: appState,
            metadataProviderFactory: { _ in metadata },
            indexerManager: ScrollRegressionIndexerManager(resultsByContext: [:])
        )

        await viewModel.loadDetail(
            preview: MediaPreview(
                id: "ttscroll-race",
                type: .series,
                title: "Race Show",
                tmdbId: 304
            ),
            apiKey: "test-omdb-key"
        )

        let delayedSeasonLoad = Task {
            await viewModel.loadSeason(2, apiKey: "")
        }
        await Task.yield()
        await viewModel.loadSeason(1, apiKey: "")
        await delayedSeasonLoad.value

        #expect(viewModel.selectedSeason == 1)
        #expect(viewModel.selectedEpisode == nil)
        #expect(viewModel.episodes.map(\.id) == seasonOneEpisodes.map(\.id))
    }

    @Test
    @MainActor
    func retryReplaysLastFailedSeasonLoadInsteadOfTorrentSearch() async throws {
        let appState = try await makeIsolatedAppState()
        let seasonOneEpisodes = [
            makeEpisode(mediaID: "ttscroll-retry", season: 1, episode: 1, title: "Pilot")
        ]
        let seasonTwoEpisodes = [
            makeEpisode(mediaID: "ttscroll-retry", season: 2, episode: 1, title: "Recovered Episode")
        ]
        let metadata = FlakySeasonMetadataProvider(
            detailResult: MediaItem(id: "ttscroll-retry", type: .series, title: "Retry Show", tmdbId: 404),
            seasonsResult: [
                Season(id: 1, seasonNumber: 1, name: "Season 1", overview: nil, posterPath: nil, episodeCount: 1, airDate: nil),
                Season(id: 2, seasonNumber: 2, name: "Season 2", overview: nil, posterPath: nil, episodeCount: 1, airDate: nil)
            ],
            episodesBySeason: [
                1: seasonOneEpisodes,
                2: seasonTwoEpisodes
            ],
            failingSeason: 2
        )
        let viewModel = DetailViewModel(
            appState: appState,
            metadataProviderFactory: { _ in metadata },
            indexerManager: ScrollRegressionIndexerManager(resultsByContext: [:])
        )

        await viewModel.loadDetail(
            preview: MediaPreview(
                id: "ttscroll-retry",
                type: .series,
                title: "Retry Show",
                tmdbId: 404
            ),
            apiKey: "test-omdb-key"
        )
        await metadata.resetFailure()

        await viewModel.loadSeason(2, apiKey: "")
        #expect(viewModel.error != nil)
        #expect(viewModel.torrentSearch.results.isEmpty)

        await viewModel.retryLastFailedOperation(apiKey: "")

        #expect(viewModel.error == nil)
        #expect(viewModel.selectedSeason == 2)
        #expect(viewModel.selectedEpisode == nil)
        #expect(viewModel.episodes.map(\.id) == seasonTwoEpisodes.map(\.id))
        #expect(viewModel.torrentSearch.results.isEmpty)
    }

    @Test(arguments: [false, true])
    @MainActor
    func retryAfterPlaybackReturnRestoresTheExactEpisodeWithoutRewritingTheBookmark(allowsManualFallback: Bool) async throws {
        let appState = try await makeIsolatedAppState()
        let mediaID = allowsManualFallback ? "series-omdb-tt1234567" : "opaque-series-episode-retry"
        let first = makeEpisode(mediaID: mediaID, season: 1, episode: 1, title: "Pilot")
        let continued = makeEpisode(mediaID: mediaID, season: 2, episode: 1, title: "The Return")
        let neighbor = makeEpisode(mediaID: mediaID, season: 2, episode: 2, title: "Another Episode")
        let metadata = FlakySeasonMetadataProvider(
            detailResult: MediaItem(id: mediaID, type: .series, title: "Retry Show"),
            seasonsResult: [Season(id: 1, seasonNumber: 1, name: "Season 1", episodeCount: 1),
                            Season(id: 2, seasonNumber: 2, name: "Season 2", episodeCount: 2)],
            episodesBySeason: [1: [first], 2: [continued, neighbor]], failingSeason: 2
        )
        func makeModel() -> DetailViewModel {
            DetailViewModel(appState: appState, metadataProviderFactory: { _ in metadata },
                indexerManager: ScrollRegressionIndexerManager(resultsByContext: [:]))
        }
        let database = appState.database
        let now = Date()
        try await database.saveSeriesViewingPosition(.init(seasonNumber: 2, episodeNumber: 2,
            episodeID: neighbor.id, updatedAt: now.addingTimeInterval(-120)), mediaId: mediaID)
        try await database.saveSeriesViewingPosition(.init(seasonNumber: 1, episodeNumber: 1,
            episodeID: first.id, updatedAt: now.addingTimeInterval(-60)), mediaId: mediaID)
        let bookmark = try #require(try await database.fetchSeriesViewingPosition(mediaId: mediaID))
        let seasonTwoBookmark = try #require(try await database.fetchSeriesEpisodeSelection(mediaId: mediaID, season: 2))
        let preview = MediaPreview(id: mediaID, type: .series, title: "Retry Show")
        let viewModel = makeModel()
        await viewModel.loadDetail(preview: preview, apiKey: "fixture")
        try #require(viewModel.selectedEpisode?.id == first.id)
        try await database.saveWatchHistory(.init(id: "watched-season-two", mediaId: mediaID, episodeId: continued.id,
            title: "The Return", progress: 73.25, duration: 300, watchedAt: now, isCompleted: false))
        let checkpoint = try #require(try await database.fetchSeriesNavigationCheckpoint(mediaID: mediaID))

        await metadata.setOutage(true)
        await viewModel.restoreSeriesPositionAfterPlayback(for: mediaID)
        try #require(viewModel.selectedSeason == 2 && viewModel.selectedEpisode == nil)
        #expect(viewModel.error?.recoverySuggestion != nil)
        #expect(viewModel.offersManualEpisodeSearch == allowsManualFallback)
        #expect(try await database.fetchSeriesViewingPosition(mediaId: mediaID) == bookmark)

        // A repeat outage must not turn the Retry into a new browse choice.
        await viewModel.retryLastFailedOperation(apiKey: "fixture")
        #expect(viewModel.error != nil)
        await metadata.setOutage(false)
        await viewModel.retryLastFailedOperation(apiKey: "fixture")

        #expect(viewModel.error == nil)
        #expect(viewModel.selectedEpisode?.id == continued.id && viewModel.episodeRailRestorationID == continued.id)
        #expect(viewModel.playbackHistory(for: continued)?.progress == 73.25)
        #expect(viewModel.torrentSearch.results.isEmpty)
        #expect(try await database.fetchSeriesViewingPosition(mediaId: mediaID) == bookmark)
        #expect(try await database.fetchSeriesEpisodeSelection(mediaId: mediaID, season: 2) == seasonTwoBookmark)
        #expect(try await database.fetchSeriesNavigationCheckpoint(mediaID: mediaID) == checkpoint)

        let reopened = makeModel()
        await reopened.loadDetail(preview: preview, apiKey: "fixture")
        #expect(reopened.selectedSeason == 2 && reopened.selectedEpisode?.id == continued.id)
        #expect(reopened.playbackHistory(for: continued)?.progress == 73.25)
    }

    @Test(arguments: [false, true])
    @MainActor
    func unreadableHistoryOnPlaybackReturnKeepsTheSelectedEpisode(chooseAnotherSeason: Bool) async throws {
        let appState = try await makeIsolatedAppState()
        let database = appState.database
        let mediaID = "return-checkpoint-fixture"
        let older = makeEpisode(mediaID: mediaID, season: 1, episode: 1, title: "Pilot")
        let watched = makeEpisode(mediaID: mediaID, season: 2, episode: 1, title: "A New Season")
        let next = makeEpisode(mediaID: mediaID, season: 2, episode: 2, title: "The Next Morning")
        let metadata = ScrollRegressionMetadataProvider(
            detailResult: MediaItem(id: mediaID, type: .series, title: "Checkpoint Show"),
            seasonsResult: [Season(id: 1, seasonNumber: 1, name: "Season 1", episodeCount: 1),
                            Season(id: 2, seasonNumber: 2, name: "Season 2", episodeCount: 2)],
            episodesBySeason: [1: [older], 2: [watched, next]]
        )
        let now = Date()
        let bookmark = SeriesViewingPosition(seasonNumber: 1, episodeNumber: 1,
            episodeID: older.id, updatedAt: now.addingTimeInterval(-60))
        try await database.saveSeriesViewingPosition(bookmark, mediaId: mediaID)
        try await database.saveWatchHistory(.init(id: "current-return-checkpoint", mediaId: mediaID,
            episodeId: watched.id, title: watched.title ?? "A New Season", progress: 73.25, duration: 300,
            watchedAt: now, isCompleted: false))
        let checkpoint = try #require(try await database.fetchSeriesNavigationCheckpoint(mediaID: mediaID))
        let model = DetailViewModel(appState: appState, metadataProviderFactory: { _ in metadata },
            indexerManager: ScrollRegressionIndexerManager(resultsByContext: [:]))
        let preview = MediaPreview(id: mediaID, type: .series, title: "Checkpoint Show")
        await model.loadDetail(preview: preview, apiKey: "fixture")
        try #require(model.selectedEpisode?.id == watched.id)
        try #require(model.playbackHistory(for: watched)?.progress == 73.25)

        try await database.writeInTransaction {
            try $0.execute(sql: "ALTER TABLE watch_history RENAME TO fixture_unavailable_return_history")
        }
        await model.restoreSeriesPositionAfterPlayback(for: mediaID)
        #expect(model.seriesReturnRecovery == .retryAvailable)
        await model.retrySeriesPositionAfterPlayback()
        #expect(model.seriesReturnRecovery == .retryAvailable)
        #expect(model.selectedSeason == 2 && model.selectedEpisode?.id == watched.id)
        #expect(model.playbackHistory(for: watched)?.progress == 73.25)
        #expect(model.primaryPlaybackIdentity == nil && model.primaryPlaybackResumeTime == nil)
        try await database.writeInTransaction {
            try $0.execute(sql: "ALTER TABLE fixture_unavailable_return_history RENAME TO watch_history")
        }
        #expect(try await database.fetchSeriesViewingPosition(mediaId: mediaID) == bookmark)
        #expect(try await database.fetchSeriesNavigationCheckpoint(mediaID: mediaID) == checkpoint)
        try await database.saveWatchHistory(.init(id: "newest-return-checkpoint", mediaId: mediaID,
            episodeId: next.id, title: "The Next Morning", progress: 46.5, duration: 300,
            watchedAt: now.addingTimeInterval(1), isCompleted: false))
        if chooseAnotherSeason {
            await model.loadSeason(1, apiKey: "fixture")
            #expect(model.selectEpisodeFromVisibleGuide(older))
            #expect(model.seriesReturnRecovery == nil)
            await model.retrySeriesPositionAfterPlayback()
            #expect(model.selectedSeason == 1 && model.selectedEpisode?.id == older.id)
        } else {
            await model.retrySeriesPositionAfterPlayback()
            #expect(model.seriesReturnRecovery == nil)
            #expect(model.selectedSeason == 2 && model.selectedEpisode?.id == next.id)
            #expect(model.playbackHistory(for: next)?.progress == 46.5)
            #expect(try await database.fetchSeriesViewingPosition(mediaId: mediaID) == bookmark)
            let reopened = DetailViewModel(appState: appState, metadataProviderFactory: { _ in metadata },
                indexerManager: ScrollRegressionIndexerManager(resultsByContext: [:]))
            await reopened.loadDetail(preview: preview, apiKey: "fixture")
            #expect(reopened.selectedSeason == 2 && reopened.selectedEpisode?.id == next.id)
            #expect(reopened.playbackHistory(for: next)?.progress == 46.5)
        }
        #expect(try await database.fetchSeriesNavigationCheckpoint(mediaID: mediaID)?.id == "newest-return-checkpoint")
    }

    @Test(arguments: [false, true])
    @MainActor
    func retainedGuideCannotPlayTheOldEpisodeWhileReadingTheReturnCheckpoint(reselect: Bool) async throws {
        let app = try await makeIsolatedAppState()
        let db = app.database
        let mediaID = "series-omdb-tt1429800"
        let title = "Station After Dark"
        let old = makeEpisode(mediaID: mediaID, season: 2, episode: 1, title: "Before Close")
        let latest = makeEpisode(mediaID: mediaID, season: 2, episode: 2, title: "After Close")
        let provider = ScrollRegressionMetadataProvider(detailResult: MediaItem(id: mediaID, type: .series, title: title),
            seasonsResult: [Season(id: 2, seasonNumber: 2, name: "Season 2", episodeCount: 2)],
            episodesBySeason: [2: [old, latest]])
        let model = DetailViewModel(appState: app, metadataProviderFactory: { _ in provider },
            indexerManager: ScrollRegressionIndexerManager(resultsByContext: [:]))
        let preview = MediaPreview(id: mediaID, type: .series, title: title)
        let now = Date()
        try await db.saveWatchHistory(.init(id: "old-return", mediaId: mediaID, episodeId: old.id,
            title: title, progress: 38, duration: 350, watchedAt: now.addingTimeInterval(-20), isCompleted: false))
        await model.loadDetail(preview: preview, apiKey: "fixture")
        try #require(model.selectedEpisode == old && model.primaryPlaybackResumeTime == 38)
        try await db.saveWatchHistory(.init(id: "next-return", mediaId: mediaID, episodeId: latest.id,
            title: title, progress: 97.5, duration: 350, watchedAt: now, isCompleted: false))

        let (entered, signalEntered) = AsyncStream<Void>.makeStream()
        let (called, signalCalled) = AsyncStream<Void>.makeStream()
        let release = DispatchSemaphore(value: 0)
        defer { release.signal(); signalEntered.finish(); signalCalled.finish() }
        let writer = Task {
            try await db.writeInTransaction { _ in
                signalEntered.yield()
                guard release.wait(timeout: .now() + 5) == .success else { throw URLError(.timedOut) }
            }
        }
        var entry = entered.makeAsyncIterator()
        _ = await entry.next()
        let check = Task { @MainActor in
            signalCalled.yield()
            await model.restoreSeriesPositionAfterPlayback(for: mediaID)
        }
        var call = called.makeAsyncIterator()
        _ = await call.next()
        #expect(model.selectedEpisode == old)
        #expect(model.primaryPlaybackIdentity == nil && model.primaryPlaybackResumeTime == nil)
        #expect(await provider.episodeRequests == [2])
        if reselect {
            #expect(model.selectEpisodeFromVisibleGuide(old))
            #expect(model.primaryPlaybackIdentity?.episodeID == old.id)
        }
        release.signal()
        try await writer.value
        await check.value
        #expect(model.seriesReturnRecovery == nil)
        #expect(model.selectedEpisode == (reselect ? old : latest))
        #expect(model.primaryPlaybackResumeTime == (reselect ? 38 : 97.5))
        #expect(await provider.episodeRequests == [2])
        #expect(app.activePlayerSession == nil)
    }

    #if os(visionOS) && !VPSTUDIO_SERIES_RETURN_BASELINE
    @Test @MainActor func returnedEpisodeNoticeRendersWithoutBlockingEpisodeChoice() throws {
        guard let path = ProcessInfo.processInfo.environment["VPSTUDIO_EPISODE_RETURN_NOTICE_OUTPUT"] else { return }
        for (profile, width, size) in [("standard", 610.0, DynamicTypeSize.large), ("largest", 400.0, .accessibility5)] {
            for checking in [true, false] {
                let view = SeriesReturnRecoveryNotice(isRetrying: checking, showsRetry: !checking, canChooseEpisode: true) {
                    Issue.record("Detached render must not activate Retry")
                }
                .padding(16).frame(width: width).background(VPColor.abyss)
                .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, size)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                let image = try #require(renderer.uiImage)
                #expect(try #require(image.cgImage).width == Int(width * 2))
                try #require(image.pngData()).write(to: URL(fileURLWithPath: path)
                    .appending(path: "\(profile)-\(checking ? "checking" : "retry").png"))
            }
        }
    }
    #endif

    @MainActor
    private func makeIsolatedAppState() async throws -> AppState {
        let database = try DatabaseManager(inMemoryNamed: "detail-scroll-\(UUID().uuidString)")
        try await database.migrate()
        // In-memory secrets, no indexers or debrid account (never the real store).
        return IsolatedAppState.make(database: database)
    }

    private func makeEpisode(mediaID: String, season: Int, episode: Int, title: String) -> Episode {
        Episode(
            id: "\(mediaID)-s\(season)e\(episode)",
            mediaId: mediaID,
            seasonNumber: season,
            episodeNumber: episode,
            title: title,
            overview: nil,
            airDate: nil,
            stillPath: nil,
            runtime: nil
        )
    }
}

private actor HeldGuideSeasonReads: DetailMetadataProviding {
    let series: MediaItem
    let seasons: [Season]
    let old: Episode
    let chosen: Episode
    let oldReadFails: Bool
    private var gate: CheckedContinuation<Void, Never>?
    private var released = false
    private(set) var oldReadWasCancelled: Bool?
    private(set) var requests: [Int] = []
    var isHolding: Bool { gate != nil }

    init(series: MediaItem, seasons: [Season], old: Episode, chosen: Episode, oldReadFails: Bool) {
        self.series = series
        self.seasons = seasons
        self.old = old
        self.chosen = chosen
        self.oldReadFails = oldReadFails
    }

    func release() {
        released = true
        gate?.resume()
        gate = nil
    }

    func getDetail(id: String, type: MediaType) async throws -> MediaItem { series }
    func getSeasons(id: String, type: MediaType) async throws -> [Season] { seasons }
    func getRecommendations(tmdbId: Int, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        .init(items: [], page: page, totalPages: 1, totalResults: 0)
    }

    func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] {
        requests.append(season)
        if season == old.seasonNumber {
            if !released { await withCheckedContinuation { gate = $0 } }
            oldReadWasCancelled = Task.isCancelled
            if oldReadFails { throw CocoaError(.fileReadUnknown) }
            return [old]
        }
        return season == chosen.seasonNumber ? [chosen] : []
    }
}

private actor ScrollRegressionMetadataProvider: DetailMetadataProviding {
    // Detail rail is not under test here; an explicit empty keeps the protocol's
    // no-silent-default rule intact.
    func getRecommendations(tmdbId: Int, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        MetadataSearchResult(items: [], page: page, totalPages: 1, totalResults: 0)
    }

    let detailResult: MediaItem
    let seasonsResult: [Season]
    let episodesBySeason: [Int: [Episode]]
    private(set) var episodeRequests: [Int] = []
    private(set) var detailReads = 0
    private(set) var seasonReads = 0
    private var failingSeason: Int?

    init(detailResult: MediaItem, seasonsResult: [Season], episodesBySeason: [Int: [Episode]], failingSeason: Int? = nil) {
        self.detailResult = detailResult
        self.seasonsResult = seasonsResult
        self.episodesBySeason = episodesBySeason
        self.failingSeason = failingSeason
    }

    func restoreSeasonReads() { failingSeason = nil }

    func getDetail(id: String, type: MediaType) async throws -> MediaItem {
        detailReads += 1
        return detailResult
    }
    func getSeasons(id: String, type: MediaType) async throws -> [Season] {
        seasonReads += 1
        return seasonsResult
    }
    func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] {
        episodeRequests.append(season)
        if season == failingSeason { throw URLError(.timedOut) }
        return episodesBySeason[season] ?? []
    }
    func getSeasons(tmdbId: Int) async throws -> [Season] { seasonsResult }
    func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] { episodesBySeason[season] ?? [] }
}

private actor DelayedScrollRegressionMetadataProvider: DetailMetadataProviding {
    // Detail rail is not under test here; an explicit empty keeps the protocol's
    // no-silent-default rule intact.
    func getRecommendations(tmdbId: Int, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        MetadataSearchResult(items: [], page: page, totalPages: 1, totalResults: 0)
    }

    let detailResult: MediaItem
    let seasonsResult: [Season]
    let episodesBySeason: [Int: [Episode]]
    let delayedSeason: Int
    let delayNanoseconds: UInt64

    init(
        detailResult: MediaItem,
        seasonsResult: [Season],
        episodesBySeason: [Int: [Episode]],
        delayedSeason: Int,
        delayNanoseconds: UInt64
    ) {
        self.detailResult = detailResult
        self.seasonsResult = seasonsResult
        self.episodesBySeason = episodesBySeason
        self.delayedSeason = delayedSeason
        self.delayNanoseconds = delayNanoseconds
    }

    func getDetail(id: String, type: MediaType) async throws -> MediaItem { detailResult }
    func getSeasons(id: String, type: MediaType) async throws -> [Season] { seasonsResult }
    func getSeasons(tmdbId: Int) async throws -> [Season] { seasonsResult }

    func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] {
        if season == delayedSeason {
            try? await Task.sleep(nanoseconds: delayNanoseconds)
        }
        return episodesBySeason[season] ?? []
    }

    func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] {
        if season == delayedSeason {
            try? await Task.sleep(nanoseconds: delayNanoseconds)
        }
        return episodesBySeason[season] ?? []
    }
}

private actor FlakySeasonMetadataProvider: DetailMetadataProviding {
    // Detail rail is not under test here; an explicit empty keeps the protocol's
    // no-silent-default rule intact.
    func getRecommendations(tmdbId: Int, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        MetadataSearchResult(items: [], page: page, totalPages: 1, totalResults: 0)
    }

    let detailResult: MediaItem
    let seasonsResult: [Season]
    let episodesBySeason: [Int: [Episode]]
    let failingSeason: Int
    /// Fail every distinct provider alias during one logical lookup pass. The
    /// detail view intentionally retries an episode request across canonical and
    /// legacy aliases, so a single thrown request is not a failed season load.
    /// Once every alias has failed, the retry pass succeeds for those same IDs.
    private var failedLookupIDs: Set<String> = []
    private var outage: Bool?

    init(
        detailResult: MediaItem,
        seasonsResult: [Season],
        episodesBySeason: [Int: [Episode]],
        failingSeason: Int
    ) {
        self.detailResult = detailResult
        self.seasonsResult = seasonsResult
        self.episodesBySeason = episodesBySeason
        self.failingSeason = failingSeason
    }

    func getDetail(id: String, type: MediaType) async throws -> MediaItem { detailResult }
    func getSeasons(id: String, type: MediaType) async throws -> [Season] { seasonsResult }
    func getSeasons(tmdbId: Int) async throws -> [Season] { seasonsResult }

    func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] {
        if season == failingSeason, outage ?? failedLookupIDs.insert(id).inserted {
            throw URLError(.cannotLoadFromNetwork)
        }
        return episodesBySeason[season] ?? []
    }

    func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] {
        let lookupID = "tmdb-\(tmdbId)"
        if season == failingSeason, outage ?? failedLookupIDs.insert(lookupID).inserted {
            throw URLError(.cannotLoadFromNetwork)
        }
        return episodesBySeason[season] ?? []
    }

    func resetFailure() {
        failedLookupIDs.removeAll()
    }

    func setOutage(_ active: Bool) {
        outage = active
    }
}

private actor ScrollRegressionIndexerManager: DetailIndexerManaging {
    private let resultsByContext: [String: [TorrentResult]]

    init(resultsByContext: [String: [TorrentResult]]) {
        self.resultsByContext = resultsByContext
    }

    func initialize() async throws {}

    func search(imdbId: String, type: MediaType, season: Int?, episode: Int?) async throws -> [TorrentResult] {
        let key = "s\(season ?? 0)e\(episode ?? 0)"
        return resultsByContext[key] ?? resultsByContext["default"] ?? []
    }

    func searchByQuery(query: String, type: MediaType) async throws -> [TorrentResult] {
        guard type == .series,
              let episodeToken = query
                  .split(separator: " ")
                  .last?
                  .uppercased(),
              episodeToken.hasPrefix("S"),
              let episodeMarker = episodeToken.firstIndex(of: "E"),
              let season = Int(episodeToken[episodeToken.index(after: episodeToken.startIndex)..<episodeMarker]),
              let episode = Int(episodeToken[episodeToken.index(after: episodeMarker)...]) else {
            return resultsByContext["default"] ?? []
        }
        return resultsByContext["s\(season)e\(episode)"] ?? []
    }
}
