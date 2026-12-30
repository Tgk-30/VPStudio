import Foundation
import Testing
@testable import VPStudio

@MainActor
@Suite("Episode guide workspace return", .serialized)
struct PlayerEpisodeWorkspaceReturnTests {
    @Test func returningFromDownloadsKeepsTheMeasuredRowWithoutReloadingTheSeason() async throws {
        let db = try DatabaseManager(inMemoryNamed: "episode-workspace-return-\(UUID())")
        try await db.migrate()
        let rows = (1...12).map { row($0) }
        let playing = rows[1]
        let visible = rows[7]
        let watched = rows[3]
        _ = try await db.saveWatchHistory(.init(id: "watched", mediaId: watched.mediaId, episodeId: watched.id,
            title: "Waypoint", progress: 1_200, duration: 1_200,
            watchedAt: Date(timeIntervalSince1970: 1_765_000_000), isCompleted: true), catalogEpisode: watched)
        let saved = try await db.saveWatchHistory(.init(id: "paused", mediaId: visible.mediaId, episodeId: visible.id,
            title: "Waypoint", progress: 117, duration: 1_200,
            watchedAt: Date(timeIntervalSince1970: 1_765_000_600), isCompleted: false), catalogEpisode: visible)

        var seasonReads = 0, episodeReads = 0, historyReads = 0
        let model = PlayerEpisodeBrowserModel(preferredSeason: 2, currentEpisodeID: playing.id, makeCatalog: {
            PlayerEpisodeCatalog(episodes: { season in
                #expect(season == 2)
                episodeReads += 1
                return rows
            }, seasons: {
                seasonReads += 1
                return [Season(id: 2, seasonNumber: 2, name: "Season 2", episodeCount: rows.count)]
            })
        }, loadHistory: { episodes in
            historyReads += 1
            return try await db.fetchEpisodePlaybackStates(mediaId: playing.mediaId,
                episodeIDs: episodes.map(\.id), catalogEpisodes: episodes)
        })
        await model.resumeCatalog()
        var navigation = PlayerEpisodeCatalogScroll()
        let opening = try #require(navigation.pendingCommand(in: model, controlsScrollWithList: false, isFinding: false))
        // The pinned header already identifies the playing episode.
        #expect(opening.anchor == .episode(rows[2].id))
        let consumed = navigation.consume(opening)
        try #require(consumed)

        let viewport = PlayerEpisodeWorkspaceViewport()
        let catalog = scope(hidesWatched: true)
        let filtered = model.catalogMatches(catalog.query, hidingWatched: catalog.hidesWatched).episodes
        #expect(!filtered.contains(watched))
        measure(viewport, scope: catalog, rows: filtered, visible: [.episode(rows[10].id), .episode(visible.id)])
        viewport.switchWorkspace(toCatalog: false, scope: catalog, rows: filtered, navigationPending: navigation.hasPendingNavigation)
        model.suspendCatalog()
        #expect(model.historyAvailability == .checking)
        viewport.switchWorkspace(toCatalog: true, scope: nil, rows: [], navigationPending: navigation.hasPendingNavigation)
        await model.resumeCatalog()
        let refreshed = model.catalogMatches(catalog.query, hidingWatched: catalog.hidesWatched).episodes
        let command = try #require(viewport.pendingReturn(scope: catalog, rows: refreshed, navigationPending: navigation.hasPendingNavigation))
        #expect(command.anchor == .episode(visible.id))
        #expect(viewport.takeReturn(command, scope: catalog, rows: refreshed, navigationPending: false))
        #expect(viewport.pendingReturn(scope: catalog, rows: refreshed, navigationPending: false) == nil)
        #expect(seasonReads == 1 && episodeReads == 1 && historyReads == 2)
        #expect(model.playingEpisode == playing && model.selectedSeason == 2)
        #expect(model.watchStates[visible.id] == saved)
    }

    @Test func aTopPositionBeatsAVisibleEpisodeAndAnUnmeasuredListDoesNotGuess() throws {
        let viewport = PlayerEpisodeWorkspaceViewport(), catalog = scope()
        let rows = [row(1), row(2)]
        viewport.observeVisible([.episode(rows[0].id)], rows: rows, scope: catalog, visit: viewport.visit)
        switchAwayAndBack(viewport, scope: catalog, rows: rows)
        #expect(viewport.pendingReturn(scope: catalog, rows: rows, navigationPending: false) == nil)

        measure(viewport, scope: catalog, rows: rows, visible: [.episode(rows[0].id)], atTop: true)
        switchAwayAndBack(viewport, scope: catalog, rows: rows)
        let command = try #require(viewport.pendingReturn(scope: catalog, rows: rows, navigationPending: false))
        #expect(command.anchor == .start)
    }

    @Test func changingScopeOrReusingAnEpisodeIDDoesNotRestoreTheOldRow() throws {
        let viewport = PlayerEpisodeWorkspaceViewport(), catalog = scope(showsFinder: true, query: .title(["signal"]))
        let original = row(8)
        measure(viewport, scope: catalog, rows: [original], visible: [.episode(original.id)])
        switchAwayAndBack(viewport, scope: catalog, rows: [original])
        for changed in [
            scope(season: 3, showsFinder: true, query: catalog.query),
            scope(showsFinder: true, query: .title(["waypoint"])),
            scope(hidesWatched: true, showsFinder: true, query: catalog.query),
            scope(showsFinder: true, query: catalog.query, includesProgress: false),
            scope(showsFinder: true, query: catalog.query, generation: 2),
        ] {
            #expect(viewport.pendingReturn(scope: changed, rows: [original], navigationPending: false) == nil)
        }
        let captured = try #require(viewport.pendingReturn(scope: catalog, rows: [original], navigationPending: false))
        var replaced = original
        replaced.episodeNumber = 9
        #expect(!viewport.takeReturn(captured, scope: catalog, rows: [replaced], navigationPending: false))
        #expect(viewport.pendingReturn(scope: catalog, rows: [replaced], navigationPending: false)?.anchor == .start)
        #expect(viewport.pendingReturn(scope: catalog, rows: [], navigationPending: false)?.anchor == .start)
    }

    @Test func refiningAScrolledListDoesNotRequireCrossingTheTopAgain() throws {
        let viewport = PlayerEpisodeWorkspaceViewport(), catalog = scope()
        let refined = scope(hidesWatched: true)
        let removed = row(7), held = row(8), next = row(9)
        measure(viewport, scope: catalog, rows: [removed, held, next], visible: [.episode(removed.id), .episode(held.id)])

        // A hide-watched change can alter target visibility without changing
        // the viewport's quantized "not at top" geometry.
        viewport.observeVisible([.episode(next.id), .episode(held.id)], rows: [held, next], scope: refined, visit: viewport.visit)
        switchAwayAndBack(viewport, scope: refined, rows: [held, next])
        let command = try #require(viewport.pendingReturn(scope: refined, rows: [held, next], navigationPending: false))
        #expect(command.anchor == .episode(held.id))
    }

    @Test func unchangedCallbacksCanOnlyCarryAStillVisibleIdentityIntoTheRefinedList() throws {
        let viewport = PlayerEpisodeWorkspaceViewport(), catalog = scope()
        let refined = scope(showsFinder: true, query: .title(["signal"]))
        let hidden = row(6), held = row(7), untouched = row(8)
        let rows = [hidden, held, untouched]
        measure(viewport, scope: catalog, rows: rows, visible: [.episode(held.id), .episode(hidden.id)])
        switchAwayAndBack(viewport, scope: refined, rows: [held, untouched])
        #expect(viewport.pendingReturn(scope: refined, rows: [held, untouched], navigationPending: false)?.anchor == .episode(held.id))

        viewport.retire()
        var replaced = held
        replaced.episodeNumber = 10
        measure(viewport, scope: catalog, rows: rows, visible: [.episode(hidden.id), .episode(held.id)])
        switchAwayAndBack(viewport, scope: refined, rows: [untouched, replaced])
        #expect(viewport.pendingReturn(scope: refined, rows: [untouched, replaced], navigationPending: false) == nil)
    }

    @Test func changedCatalogCannotReuseAnotherCatalogsTopOrVisibleTargets() {
        let viewport = PlayerEpisodeWorkspaceViewport(), catalog = scope()
        let changedGeneration = scope(hidesWatched: true, generation: 2)
        let visible = row(7), rows = [visible]
        for atTop in [true, false] {
            measure(viewport, scope: catalog, rows: rows, visible: [.episode(visible.id)], atTop: atTop)
            switchAwayAndBack(viewport, scope: changedGeneration, rows: rows)
            #expect(viewport.pendingReturn(scope: changedGeneration, rows: rows, navigationPending: false) == nil)
        }
    }

    @Test func staleObservationsAndRapidWorkspaceSwitchesCannotDisplaceTheBookmark() throws {
        let viewport = PlayerEpisodeWorkspaceViewport(), catalog = scope()
        let first = row(1), later = row(8)
        let rows = [first, later]
        let oldVisit = viewport.visit
        measure(viewport, scope: catalog, rows: rows, visible: [.episode(later.id)])
        switchAwayAndBack(viewport, scope: catalog, rows: rows)
        let staleCommand = try #require(viewport.pendingReturn(scope: catalog, rows: rows, navigationPending: false))

        measure(viewport, scope: catalog, rows: rows, visible: [.episode(first.id)], atTop: true)
        switchAwayAndBack(viewport, scope: catalog, rows: rows)
        #expect(!viewport.takeReturn(staleCommand, scope: catalog, rows: rows, navigationPending: false))
        viewport.observeTop(true, scope: catalog, visit: oldVisit)
        viewport.observeVisible([.episode(first.id)], rows: rows, scope: catalog, visit: oldVisit)
        let active = try #require(viewport.pendingReturn(scope: catalog, rows: rows, navigationPending: false))
        #expect(active.anchor == staleCommand.anchor)
        #expect(viewport.takeReturn(active, scope: catalog, rows: rows, navigationPending: false))
        measure(viewport, scope: catalog, rows: rows, visible: [.episode(first.id)], atTop: true)
        switchAwayAndBack(viewport, scope: catalog, rows: rows)
        #expect(viewport.pendingReturn(scope: catalog, rows: rows, navigationPending: false)?.anchor == .episode(later.id))
    }

    @Test func anExplicitJumpOrInteractionRetiresTheWorkspaceRestore() throws {
        let viewport = PlayerEpisodeWorkspaceViewport(), catalog = scope(), rows = [row(8)]
        measure(viewport, scope: catalog, rows: rows, visible: [.episode(rows[0].id)])
        viewport.switchWorkspace(toCatalog: false, scope: catalog, rows: rows, navigationPending: true)
        viewport.switchWorkspace(toCatalog: true, scope: nil, rows: [], navigationPending: true)
        #expect(viewport.pendingReturn(scope: catalog, rows: rows, navigationPending: false) == nil)

        measure(viewport, scope: catalog, rows: rows, visible: [.episode(rows[0].id)])
        switchAwayAndBack(viewport, scope: catalog, rows: rows)
        let old = try #require(viewport.pendingReturn(scope: catalog, rows: rows, navigationPending: false))
        #expect(!viewport.takeReturn(old, scope: catalog, rows: rows, navigationPending: true))
        viewport.cancelReturn()
        #expect(!viewport.takeReturn(old, scope: catalog, rows: rows, navigationPending: false))
        viewport.retire()
        #expect(viewport.pendingReturn(scope: catalog, rows: rows, navigationPending: false) == nil)
    }

    @Test func theGuideSavesTheMeasuredPositionBeforeReplacingItsScrollView() throws {
        let repo = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: repo.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerEpisodesSheet.swift"), encoding: .utf8)
        #expect(source.contains(".onScrollTargetVisibilityChange(idType: PlayerEpisodeCatalogScroll.Anchor.self"))
        #expect(source.contains("catalogWorkspaceViewport.observeTop"))
        #expect(source.contains("catalogWorkspaceViewport.observeVisible(visible, rows: matches.episodes"))
        #expect(source.contains("catalogWorkspaceViewport.takeReturn(workspaceReturn"))
        #expect(source.contains("reader.scrollTo(workspaceReturn.anchor, anchor: .top)"))
        let save = try #require(source.range(of: "catalogWorkspaceViewport.switchWorkspace(toCatalog: option == .catalog"))
        let unmount = try #require(source.range(of: "workspace = option", range: save.upperBound..<source.endIndex))
        #expect(source[save.lowerBound..<unmount.lowerBound].contains("scope: scope, rows: rows"))
        #expect(source[save.lowerBound..<unmount.lowerBound].contains("model.suspendCatalog()"))
    }

    private func row(_ number: Int) -> Episode {
        Episode(id: "series-omdb-tt1000819-s2e\(number)", mediaId: "series-omdb-tt1000819",
                seasonNumber: 2, episodeNumber: number, title: "The Signal")
    }

    private func scope(season: Int = 2, hidesWatched: Bool = false, showsFinder: Bool = false,
                       query: PlayerEpisodeFindQuery = .all, includesProgress: Bool = true,
                       generation: UInt64 = 1) -> PlayerEpisodeWorkspaceViewport.Scope {
        .init(mediaID: "series-omdb-tt1000819", season: season, query: query, showsFinder: showsFinder,
              hidesWatched: hidesWatched, includesProgress: includesProgress, dataGeneration: generation)
    }

    private func measure(_ viewport: PlayerEpisodeWorkspaceViewport, scope: PlayerEpisodeWorkspaceViewport.Scope,
                         rows: [Episode], visible: [PlayerEpisodeCatalogScroll.Anchor], atTop: Bool = false) {
        viewport.observeTop(atTop, scope: scope, visit: viewport.visit)
        viewport.observeVisible(visible, rows: rows, scope: scope, visit: viewport.visit)
    }

    private func switchAwayAndBack(_ viewport: PlayerEpisodeWorkspaceViewport, scope: PlayerEpisodeWorkspaceViewport.Scope,
                                   rows: [Episode]) {
        viewport.switchWorkspace(toCatalog: false, scope: scope, rows: rows, navigationPending: false)
        viewport.switchWorkspace(toCatalog: true, scope: nil, rows: [], navigationPending: false)
    }
}
