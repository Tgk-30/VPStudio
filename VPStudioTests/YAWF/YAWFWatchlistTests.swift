import Foundation
import Testing
#if os(visionOS)
import SwiftUI
#endif
@testable import VPStudio

@Suite("Profile-scoped YAWF Watchlist")
struct YAWFWatchlistTests {
    @Test func savedSearchUnderstandsTheSameSequelAcrossServerListsWithoutEditingThem() async throws {
        let fixture = WatchlistFixture()
        let sequel = "tt14986406"
        fixture.appendTitle(id: sequel, title: "Localized", type: .series, year: 2022)
        fixture.appendTitle(id: "tt0434665", title: "Bleach", type: .series, year: 2004)
        fixture.appendTitle(id: "tt9998887", title: "Bleach: Thousand-Year Blood War", type: .series, year: 2022)
        fixture.setHistory([
            WatchlistFixture.checkpoint(sequel, episode: "s2e4", seconds: 300, minute: 12),
            WatchlistFixture.checkpoint(sequel, episode: "s2e40", seconds: 80, minute: 13),
            WatchlistFixture.checkpoint("tt0434665", episode: "s2e4", seconds: 30, minute: 14)
        ])
        let client = try await fixture.client()
        let list = try await client.serverWatchlist()
        let history = try await client.viewingHistory()
        #expect(list.matching("bleach thousand year blood wars").map(\.id) == [sequel])
        #expect(list.matching("Bleach TYBW (2004)").isEmpty)
        let matches = history.matching("Bleach TYBW Season 2 Episode 4", filter: .inProgress)
        #expect(matches.map(\.id) == [.init(media: sequel, episode: "s2e4")])
        #expect(matches.first?.position == 300)
        #expect(history.matching("Bleach TYBW S2E4", filter: .watched).isEmpty)
        #expect(fixture.writes.isEmpty)
    }

    @Test func exactCopyAndRemovalAreConfirmedAndDoNotCrossProfiles() async throws {
        let fixture = WatchlistFixture()
        let client = try await fixture.client()
        let work = try await client.serverWatchlist()
        #expect(work.identity.displayName == "Evening")
        #expect(work.entries.map(\.title) == ["Night Shift"])
        let edited = try await client.editServerWatchlist(.add(WatchlistFixture.selected), from: work)
        let new = try #require(edited.entries.first { $0.title == "City Lights" })
        #expect(new.id == "tt1731108")
        #expect(new.preview?.tmdbId == 301)
        #expect(edited.matching("city 2021").map(\.id) == [new.id])
        let duplicate = try await client.editServerWatchlist(.add(WatchlistFixture.selected), from: edited)
        #expect(duplicate == edited)
        let final = try await client.editServerWatchlist(.remove(new), from: edited)
        #expect(final == work)
        #expect(fixture.writes.map(\.httpMethod) == ["PUT", "DELETE"])
        #expect(fixture.writes.map { $0.url?.path } == (0..<2).map { _ in "/yawf/api/library/watchlist/tt1731108" })
        #expect(fixture.writes.allSatisfy { $0.value(forHTTPHeaderField: "X-CSRF-Token") == "fixture-csrf" })

        fixture.changeProfile()
        let other = try await client.serverWatchlist()
        #expect(other.identity.displayName == "Weekend")
        #expect(other.entries.map(\.title) == ["Other Profile Title"])
    }

    @Test func browsingBracketsTheListWithExactlyTwoSessionReads() async throws {
        let fixture = WatchlistFixture()
        let client = try await fixture.client()
        let original = try await client.serverWatchlist()
        let start = fixture.readPaths.count
        let current = try await client.serverWatchlist()
        #expect(current == original)
        #expect(Array(fixture.readPaths.dropFirst(start)) == [
            "/yawf/api/auth/session", "/yawf/api/library/watchlist", "/yawf/api/auth/session"
        ])
        #expect(fixture.writes.isEmpty)
    }

    @Test func returningToFilteredPostersUsesTheCurrentListAndATitleOrItsNeighbor() async throws {
        let fixture = WatchlistFixture()
        let client = try await fixture.client()
        let prior = "tt0303333", opened = "tt0404444", next = "tt0505555", unrelated = "tt0606666"
        fixture.appendTitle(id: prior, title: "Night Train")
        fixture.appendTitle(id: opened, title: "Night Crossing")
        fixture.appendTitle(id: unrelated, title: "Sunrise")
        fixture.appendTitle(id: next, title: "Night Flight")
        let initial = try await client.serverWatchlist()
        var browse = YAWFWatchlist.BrowseContext()
        browse.received(initial)
        browse.search = "night"
        let canOpenUnrelated = browse.opened(unrelated, in: initial)
        let canOpenMatch = browse.opened(opened, in: initial)
        #expect(!canOpenUnrelated)
        #expect(canOpenMatch)
        browse.cancelScroll() // Leaving the surface cancels an outstanding jump, not the return context.
        browse.received(try await client.serverWatchlist())
        #expect(browse.search == "night")
        let exact = try #require(browse.scrollTarget)
        #expect(exact.id == opened)
        let restored = browse.takeScrollTarget(exact)
        let alreadyConsumed = browse.takeScrollTarget(exact)
        #expect(restored && !alreadyConsumed)

        let canOpenAgain = browse.opened(opened, in: initial)
        #expect(canOpenAgain)
        browse.received(try await client.serverWatchlist())
        let later = try #require(browse.scrollTarget)
        #expect(later.id == exact.id)
        let retiredJump = browse.takeScrollTarget(exact)
        #expect(!retiredJump)
        #expect(browse.scrollTarget == later)

        let canOpenBeforeRemoval = browse.opened(opened, in: initial)
        #expect(canOpenBeforeRemoval)
        browse.cancelScroll()
        fixture.removeFromActiveProfile(id: opened)
        let updated = try await client.serverWatchlist()
        browse.received(updated)
        let neighbor = try #require(browse.scrollTarget)
        #expect(neighbor.id == next)
        browse.search = "sunrise"
        let filterChanged = browse.takeScrollTarget(neighbor)
        #expect(!filterChanged)
        #expect(browse.scrollTarget == nil)

        browse.search = "night"
        let canOpenLast = browse.opened(next, in: updated)
        #expect(canOpenLast)
        fixture.removeFromActiveProfile(id: next)
        browse.received(try await client.serverWatchlist())
        #expect(browse.scrollTarget?.id == prior)
        #expect(fixture.writes.isEmpty)
    }

    @Test(arguments: ["other-profile", "reconnected", "restricted"])
    func returningCannotCarrySearchOrPosterIntoADifferentScope(change: String) async throws {
        let fixture = WatchlistFixture()
        let client = try await fixture.client()
        let first = try await client.serverWatchlist()
        let id = try #require(first.entries.first?.id)
        var browse = YAWFWatchlist.BrowseContext()
        browse.received(first)
        browse.search = "night"
        let opened = browse.opened(id, in: first)
        #expect(opened)
        switch change {
        case "other-profile": fixture.changeProfile(copyRows: true)
        case "reconnected": await client.clearSession()
        default: fixture.restrictActiveProfile()
        }
        let replacement = try await client.serverWatchlist()
        #expect(replacement.entries == first.entries)
        browse.received(replacement)
        #expect(browse.search.isEmpty)
        #expect(browse.scrollTarget == nil)
        if change == "restricted" {
            #expect(!replacement.canEdit)
            let restricted = browse.opened(id, in: replacement)
            #expect(!restricted)
        }
        #expect(fixture.writes.isEmpty)
    }

    @Test(arguments: ["played", "tie", "reset", "finished"])
    func theWatchlistAndGuideReconcileMacAndNativeCopiesWithoutRevivingAReset(_ mode: String) async throws {
        let fixture = WatchlistFixture()
        let client = try await fixture.client()
        fixture.appendTitle(id: "series-tmdb-88", title: "Northern Passage", type: .series)
        let native = WatchlistFixture.checkpoint("series-tmdb-88", episode: "88-s4e7", seconds: 810, minute: 20)
        let seconds: Double = mode == "reset" ? 0 : mode == "finished" ? 1_800 : 425
        let mac = WatchlistFixture.checkpoint("tmdb-88", episode: "s4e7", seconds: seconds,
                                               minute: mode == "tie" ? 20 : 21, completed: mode == "finished")
        fixture.setHistory([native, mac])
        let list = try await client.serverWatchlist()
        let activity = try await client.serverWatchlistActivity(for: list)
        let result = try await client.serverTitleResume(WatchlistFixture.resumeSeries)
        let episode = Episode(id: "88-s4e7", mediaId: "tmdb-88", seasonNumber: 4, episodeNumber: 7)
        let catalog = try #require(YAWFDetailResumeCatalog(verified: .init(id: "tt8088888", type: .series,
            title: "Northern Passage", year: nil, posterPath: nil, backdropPath: nil, tmdbId: 88)))
        let history = try await client.viewingHistory()
        let progress = YAWFPlayerGuideProgress(catalog: catalog, entries: history.entries)
        switch mode {
        case "played":
            guard case .saved(let bookmark) = result else { Issue.record("Missing desktop bookmark"); return }
            let selected = try #require(activity["series-tmdb-88"]?.resumeSelection)
            #expect(selected.entry == bookmark.entry && bookmark.entry.id.episode == "s4e7")
            #expect(progress.status(for: episode) == .stoppedAt("Stopped at 7:05"))
            let sources = try await client.historyResumeSources(scoped: selected)
            #expect(sources.canSaveProgress && sources.entry.id == selected.entry.id)
        case "finished":
            guard case .watchedEpisode(let bookmark) = result else { Issue.record("Lost completion"); return }
            #expect(bookmark.entry.id.episode == "s4e7")
            #expect(activity["series-tmdb-88"] == .watched(.init(season: 4, episode: 7)))
            #expect(progress.status(for: episode) == .watched)
        default:
            #expect(activity.isEmpty && progress.mark(for: episode) == nil)
            #expect(result == .none)
        }
        #expect(fixture.writes.isEmpty)
    }

    @Test func aVerifiedIMDbBookmarkSavesToItsOriginalMacRowAndResumesTheNextEpisode() async throws {
        let fixture = WatchlistFixture()
        let client = try await fixture.client()
        fixture.setHistory([WatchlistFixture.checkpoint("tt8088888", episode: "s4e7", seconds: 216, minute: 22)])
        guard case .saved(let saved) = try await client.serverTitleResume(WatchlistFixture.resumeSeries) else {
            Issue.record("Missing IMDb bookmark"); return
        }
        let selection = try await client.historyResumeSources(scoped: saved)
        let active = try await client.resolveHistoryResume(#require(selection.choices.first), selection: selection)
        let current = try #require(active.playingHistoryEpisode)
        #expect(active.episodeId == "88-s4e7")
        #expect(active.serverResume(for: active.stream, episodeID: "88-s4e7") == 216)
        let checkpoint = try #require(active.serverProgressCheckpoint)
        let sample = try #require(YAWFHistoryProgressSample(position: 270, duration: 1_800, startingAt: 216))
        #expect(try await client.saveHistoryProgress(sample, checkpoint: checkpoint) == .saved)
        let puts = fixture.writes.filter { $0.httpMethod == "PUT" }
        #expect(puts.count == 1 && puts.first?.url?.path == "/yawf/api/history/tt8088888/conditional-progress")
        #expect(puts.first?.url?.query == "episodeId=s4e7")

        fixture.changeNextFixture("same-season")
        fixture.setHistory([WatchlistFixture.checkpoint("tt8088888", episode: "s4e8", seconds: 425, minute: 23)])
        guard case .resume(let next) = try await client.serverPlayingNext(after: current) else {
            Issue.record("Next must resume, not start a second row"); return
        }
        #expect(next.entry.id.episode == "s4e8")
        let sources = try await client.historyResumeSources(scoped: next)
        let grant = try await client.resolveSavedServerPlayingNext(#require(sources.choices.first), selection: sources, from: current)
        let replacement = try #require(grant.replacing(active))
        #expect(replacement.episodeId == "88-s4e8")
        #expect(replacement.serverResume(for: replacement.stream, episodeID: "88-s4e8") == 425)
    }

    @Test(arguments: ["s04e07", "S4E7", "s4e7", "88-s4e7", "s4e0", "s201e7", "s4e7-extra", "301-s4e7"])
    func onlyCanonicalEpisodeKeysBelongToTheRequestedSeries(_ id: String) async throws {
        let fixture = WatchlistFixture()
        let client = try await fixture.client()
        var collision = WatchlistFixture.checkpoint("tmdb-88", episode: "s4e6", seconds: 123, minute: 23)
        collision["preview"] = ["type": "movie", "title": "Different Film"]
        fixture.setHistory(["tmdb-88", "series-tmdb-88", "tmdb-301"].map {
            WatchlistFixture.checkpoint($0, episode: id, seconds: 216, minute: 22)
        } + [collision])
        let history = try await client.viewingHistory()
        let matches = history.entries.filter { $0.guideEpisodeID(tmdbID: 88) != nil }
        let expected = id == "s4e7" ? ["tmdb-88"] : id == "88-s4e7" ? ["series-tmdb-88", "tmdb-88"] : []
        #expect(matches.map { $0.id.media }.sorted() == expected)
        #expect(fixture.writes.isEmpty)
    }

    @Test func watchlistShowsSeparateMovieAndEpisodeActivityAndFindsOnlyReadySources() async throws {
        let fixture = WatchlistFixture()
        let client = try await fixture.client()
        fixture.appendTitle(id: "movie-tmdb-88", title: "Same Number, Different Film")
        fixture.appendTitle(id: "series-tmdb-88", title: "Northern Passage", type: .series)
        let series = WatchlistFixture.checkpoint("series-tmdb-88", episode: "88-s4e7", seconds: 810, minute: 22)
        fixture.setHistory([
            series,
            WatchlistFixture.checkpoint("tmdb-88", seconds: 1_800, minute: 25, completed: true),
            WatchlistFixture.checkpoint("series-tmdb-88", episode: "88-s4e8", seconds: 0, minute: 26),
            WatchlistFixture.checkpoint("series-tmdb-88", episode: "99-s4e8", seconds: 770, minute: 27)
        ])
        let list = try await client.serverWatchlist()
        #expect(!fixture.readPaths.contains("/yawf/api/history"))
        let activity = try await client.serverWatchlistActivity(for: list)
        #expect(activity["movie-tmdb-88"] == .watched(nil))
        let selection = try #require(activity["series-tmdb-88"]?.resumeSelection)
        #expect(selection.entry.coordinate == .init(season: 4, episode: 7))
        #expect(selection.entry.position == 810)
        #expect(selection.entry.progressFraction == 0.45)
        #expect(selection.authority == list.authority)
        #expect(fixture.readPaths.filter { $0 == "/yawf/api/history" }.count == 1)
        #expect(activity.count == 2)

        let sources = try await client.historyResumeSources(scoped: selection)
        #expect(sources.entry.id.episode == "88-s4e7")
        #expect(sources.choices.map(\.infoHash) == [String(repeating: "a", count: 40)])
        fixture.setHistory([WatchlistFixture.checkpoint("series-tmdb-88", episode: "88-s4e7", seconds: 840, minute: 23)])
        await #expect(throws: YAWFHistoryResumeError.checkpointChanged) {
            try await client.historyResumeSources(scoped: selection)
        }
        #expect(fixture.readPaths.filter { $0 == "/yawf/api/streams/tt8088888" }.count == 1)
        #expect(fixture.writes.isEmpty)
    }

    @Test(arguments: ["completed", "reset", "tie-episode", "tie-copy"])
    func latestPlayedEpisodeDoesNotFallBackToAnOlderProgressBar(scenario: String) async throws {
        let fixture = WatchlistFixture()
        let client = try await fixture.client()
        fixture.appendTitle(id: "series-tmdb-88", title: "Northern Passage", type: .series)
        let previous = WatchlistFixture.checkpoint("series-tmdb-88", episode: "88-s4e7", seconds: 810, minute: 20)
        var rows = [previous]
        switch scenario {
        case "completed":
            rows.append(WatchlistFixture.checkpoint("tmdb-88", episode: "88-s4e8", seconds: 1_800, minute: 21, completed: true))
            rows.append(WatchlistFixture.checkpoint("tmdb-88", episode: "88-s4e9", seconds: 0, minute: 22))
        case "reset":
            rows.append(WatchlistFixture.checkpoint("tmdb-88", episode: "88-s4e7", seconds: 0, minute: 21))
        case "tie-episode":
            rows.append(WatchlistFixture.checkpoint("tmdb-88", episode: "88-s4e8", seconds: 400, minute: 20))
        default:
            rows.append(WatchlistFixture.checkpoint("tmdb-88", episode: "88-s4e7", seconds: 460, minute: 20))
        }
        fixture.setHistory(rows)
        let list = try await client.serverWatchlist()
        let activity = try await client.serverWatchlistActivity(for: list)
        if scenario == "completed" {
            #expect(activity["series-tmdb-88"] == .watched(.init(season: 4, episode: 8)))
        } else {
            #expect(activity.isEmpty)
        }
        #expect(fixture.writes.isEmpty)
    }

    @Test(arguments: ["changed-profile", "changed-rules", "outage"])
    func watchlistActivityRequiresTheSameViewerAndDoesNotOwnTheList(scenario: String) async throws {
        let fixture = WatchlistFixture()
        let client = try await fixture.client()
        let list = try await client.serverWatchlist()
        fixture.setHistory([WatchlistFixture.checkpoint("tt0901234", episode: "209-s2e3", seconds: 300, minute: 22)])
        switch scenario {
        case "changed-profile", "changed-rules":
            fixture.changeAfterNextHistory(scenario)
            await #expect(throws: YAWFWatchlistError.changed) { try await client.serverWatchlistActivity(for: list) }
        default:
            fixture.setHistoryUnavailable(true)
            await #expect(throws: YAWFStreamError.self) { try await client.serverWatchlistActivity(for: list) }
            #expect(try await client.serverWatchlist() == list)
            fixture.setHistoryUnavailable(false)
            let activity = try await client.serverWatchlistActivity(for: list)
            #expect(activity["tt0901234"]?.resumeSelection?.entry.coordinate == .init(season: 2, episode: 3))
        }
        #expect(fixture.writes.isEmpty)
    }

    @Test func watchlistActivityNeverReturnsHistoryThroughGuestOrAChangedPrivacyEpoch() async throws {
        let hold = WatchlistHistoryHold()
        let fixture = WatchlistFixture(onHistoryRead: { hold.waitForRelease() })
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        let client = try await fixture.client(using: db)
        let list = try await client.serverWatchlist()
        fixture.setHistory([WatchlistFixture.checkpoint("tt0901234", episode: "209-s2e3", seconds: 300, minute: 22)])
        let settings = SettingsManager(database: db, secretStore: TestSecretStore())
        let before = fixture.readPaths
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        #expect(try await client.serverWatchlistActivity(for: list).isEmpty)
        #expect(fixture.readPaths == before)
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: false)
        let work = Task { try await client.serverWatchlistActivity(for: list) }
        defer { hold.release.signal(); work.cancel() }
        let deadline = ContinuousClock.now + .seconds(3)
        while !hold.started, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(hold.started)
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: false)
        hold.release.signal()
        #expect(try await work.value.isEmpty)
        #expect(fixture.readPaths.filter { $0 == "/yawf/api/history" }.count == 1)
        #expect(fixture.writes.isEmpty)
    }

    @Test func watchlistActivityWorkspaceKeepsAReplacementReadAndDiscardsRetiredReplies() throws {
        var workspace = YAWFWatchlist.ActivityWorkspace()
        workspace.reset(read: true)
        let old = try #require(workspace.request)
        workspace.reset(read: true)
        let current = try #require(workspace.request)
        workspace.received(["tt999": .watched(nil)], for: current)
        workspace.unavailable(for: old)
        workspace.received(["tt888": .watched(nil)], for: old)
        #expect(workspace.rows == ["tt999": .watched(nil)] && !workspace.failed)
        workspace.unavailable(for: current)
        #expect(workspace.rows.isEmpty && workspace.failed)
        workspace.reset(read: false)
        workspace.received(["tt999": .watched(nil)], for: current)
        #expect(workspace.rows.isEmpty && !workspace.failed && workspace.request == nil)
    }

    @Test func detailsFindsTheExactOlderEpisodeAndAdmitsOnlyItsReadyFile() async throws {
        let fixture = WatchlistFixture()
        let client = try await fixture.client()
        let hiddenByRecentWindow = (1...100).map {
            WatchlistFixture.checkpoint("movie-tmdb-\(1000 + $0)", seconds: 1_800, minute: 57, completed: true)
        }
        fixture.setHistory(hiddenByRecentWindow + [
            WatchlistFixture.checkpoint("tmdb-88", episode: "88-s4e7", seconds: 490, minute: 20),
            WatchlistFixture.checkpoint("tt8088888", episode: "88-s4e7", seconds: 810, minute: 22),
            WatchlistFixture.checkpoint("series-tmdb-88", episode: "88-s4e8", seconds: 0, minute: 27)
        ])
        guard case .saved(let selection) = try await client.serverTitleResume(WatchlistFixture.resumeSeries) else {
            Issue.record("Expected the exact old IMDb checkpoint")
            return
        }
        #expect(selection.entry.id == .init(media: "tt8088888", episode: "88-s4e7"))
        #expect(selection.entry.position == 810)
        #expect(fixture.readPaths == [
            "/yawf/api/bootstrap", "/yawf/api/auth/session", "/yawf/api/media/detail",
            "/yawf/api/history/tmdb-88/entries", "/yawf/api/history/series-tmdb-88/entries",
            "/yawf/api/history/tt8088888/entries", "/yawf/api/auth/session"
        ])
        let sources = try await client.historyResumeSources(scoped: selection)
        #expect(sources.choices.count == 1)
        let request = try await client.resolveHistoryResume(try #require(sources.choices.first), selection: sources)
        #expect(request.initialServerResume == 810)
        #expect(request.episodeId == "88-s4e7")
        #expect(request.mediaId == "series-omdb-tt8088888")
        #expect(request.playbackScope == .serverHistory)
        #expect(request.stream.fileName == "Northern Passage S04E07.mp4")
        #expect(fixture.writes.map { $0.url?.path } == ["/yawf/api/streams/resolve-ready"])
    }

    @Test(arguments: ["newer-third-alias", "catalog-rebound", "restricted-profile"])
    func detailsRefusesARetiredReadySelectionBeforeResolving(scenario: String) async throws {
        let fixture = WatchlistFixture()
        let client = try await fixture.client()
        let original = WatchlistFixture.checkpoint("series-tmdb-88", episode: "88-s4e7", seconds: 810, minute: 22)
        fixture.setHistory([original])
        guard case .saved(let selection) = try await client.serverTitleResume(WatchlistFixture.resumeSeries) else {
            Issue.record("Expected the exact server checkpoint")
            return
        }
        let sources = try await client.historyResumeSources(scoped: selection)
        let ready = try #require(sources.choices.first)
        switch scenario {
        case "newer-third-alias":
            fixture.setHistory([original,
                WatchlistFixture.checkpoint("tt8088888", episode: "88-s4e7", seconds: 920, minute: 23)])
            await #expect(throws: YAWFHistoryResumeError.checkpointChanged) {
                try await client.resolveHistoryResume(ready, selection: sources)
            }
        case "catalog-rebound":
            fixture.changeResumeCatalogID("tt8181818")
            await #expect(throws: YAWFHistoryResumeError.checkpointChanged) {
                try await client.resolveHistoryResume(ready, selection: sources)
            }
        default:
            fixture.restrictActiveProfile()
            await #expect(throws: YAWFCatalogError.accessDenied) {
                try await client.resolveHistoryResume(ready, selection: sources)
            }
        }
        #expect(fixture.writes.isEmpty)
    }

    enum LastWatchedScenario: CaseIterable {
        case saved, desktop, completed, moved, replacedProfile, missingRow, guest
    }

    @MainActor @Test(arguments: LastWatchedScenario.allCases)
    func lastWatchedGuideUsesTheExactServerEpisodeWithoutOpeningPlayback(_ scenario: LastWatchedScenario) async throws {
        let fixture = WatchlistFixture()
        fixture.seedNext("finale")
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        let client = try await fixture.client(using: database)
        var configuration = MetadataProviderConfiguration()
        configuration.yawfCatalog = try await client.catalogAccess()
        let secrets = TestSecretStore()
        let app = AppState(database: database, secretStore: secrets,
            settingsManager: SettingsManager(database: database, secretStore: secrets))
        let model = DetailViewModel(appState: app, yawfStreamProvider: client)
        defer { model.cancelInFlightWork() }
        var preview = WatchlistFixture.resumeSeries
        preview.seasonNumber = 5
        preview.episodeNumber = 1
        preview.episodeId = "88-s5e1"
        await model.loadDetail(preview: preview, configuration: configuration)
        try #require(model.selectedEpisode?.id == "88-s5e1")
        try #require(model.canBrowseEpisodeSeasons)

        let originalRows = model.episodes
        let history = try await database.fetchWatchHistory()
        let mediaID = try #require(DetailMediaIdentityPolicy.canonicalMediaID(mediaItem: model.mediaItem, preview: preview))
        let bookmark = try await database.fetchSeriesViewingPosition(mediaId: mediaID)
        let before = fixture.readPaths.count
        fixture.setHistory([
            WatchlistFixture.checkpoint("tt8088888", episode: scenario == .missingRow ? "88-s4e99" : scenario == .desktop ? "s4e7" : "88-s4e7",
                seconds: scenario == .completed ? 1_800 : 810, minute: 22, completed: scenario == .completed),
            WatchlistFixture.checkpoint("series-tmdb-88", episode: "88-s5e1", seconds: 0, minute: 24),
        ])
        if scenario == .moved { fixture.changeAfterLastWatchedSeasonRead("moved") }
        if scenario == .replacedProfile { fixture.changeAfterLastWatchedSeasonRead("profile") }
        if scenario == .guest { _ = try await database.setGuestModeAndUpdateSearchHistoryAuthority("true") }

        let outcome = await model.goToLastWatchedEpisode(configuration: configuration)
        let recentRequests = Array(fixture.readPaths.dropFirst(before))
        if scenario == .saved || scenario == .desktop || scenario == .completed {
            #expect(outcome == .selected(try #require(EpisodePlaybackCoordinate(season: 4, episode: 7))))
            #expect(model.selectedSeason == 4 && model.selectedEpisode?.id == "88-s4e7")
            #expect(model.episodeRailRestorationID == "88-s4e7")
            #expect(recentRequests.filter { $0.hasSuffix("/api/history/tt8088888/entries") }.count == 2)
        } else {
            let expected: DetailViewModel.LastWatchedGuideOutcome = switch scenario {
            case .guest: .guest
            case .moved: .changed
            default: .unavailable
            }
            #expect(outcome == expected)
            #expect(model.selectedSeason == 5 && model.selectedEpisode?.id == "88-s5e1" && model.episodes == originalRows)
        }
        if scenario == .guest { #expect(recentRequests.isEmpty) }
        if scenario == .replacedProfile {
            #expect(recentRequests.filter { $0.hasSuffix("/api/history/tt8088888/entries") }.count == 1)
        }
        #expect(!recentRequests.contains { $0.contains("/api/streams") || $0 == "/yawf/api/history" })
        #expect(fixture.writes.isEmpty && app.activePlayerSession == nil)
        #expect(try await database.fetchWatchHistory() == history)
        #expect(try await database.fetchSeriesViewingPosition(mediaId: mediaID) == bookmark)
    }

    @Test func detailsReportsGuestRestrictedWatchedAndMissingWithoutGuessingATimestamp() async throws {
        let fixture = WatchlistFixture(restricted: true)
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        let client = try await fixture.client(using: db)
        let settings = SettingsManager(database: db, secretStore: TestSecretStore())
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        #expect(try await client.serverTitleResume(WatchlistFixture.resumeSeries) == .hidden)
        #expect(fixture.readPaths.isEmpty)
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: false)
        #expect(try await client.serverTitleResume(WatchlistFixture.resumeSeries) == .restricted)
        #expect(!fixture.readPaths.contains(where: { $0.contains("/history") || $0.contains("/media/detail") }))
        fixture.allowActiveProfile()
        #expect(try await client.serverTitleResume(WatchlistFixture.resumeSeries) == .none)
        fixture.setHistory([
            WatchlistFixture.checkpoint("tt8088888", episode: "88-s4e7", seconds: 1_800, minute: 22, completed: true),
            WatchlistFixture.checkpoint("series-tmdb-88", episode: "88-s4e8", seconds: 0, minute: 23)
        ])
        let completion = try await fixture.finishedSeries(using: client)
        #expect(completion.entry.coordinate == .init(season: 4, episode: 7))
        #expect(fixture.writes.isEmpty)
    }

    @Test(arguments: ["total-tie", "catalog-type", "profile-replaced", "guest-cycle"])
    func detailsNeverPublishesUnverifiedTitleHistory(scenario: String) async throws {
        let hold = WatchlistHistoryHold()
        let onRead: (@Sendable () -> Void)?
        if scenario == "guest-cycle" { onRead = { hold.waitForRelease() } }
        else { onRead = nil }
        let fixture = WatchlistFixture(onHistoryRead: onRead)
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        let client = try await fixture.client(using: db)
        fixture.setHistory([
            WatchlistFixture.checkpoint("tmdb-88", episode: "88-s4e7", seconds: 810, minute: 22),
            WatchlistFixture.checkpoint("tt8088888", episode: "88-s4e7", seconds: 460, minute: 22),
            WatchlistFixture.checkpoint("series-tmdb-88", episode: "88-s4e7", seconds: 810, minute: 22)
        ])
        switch scenario {
        case "total-tie":
            #expect(try await client.serverTitleResume(WatchlistFixture.resumeSeries) == .none)
        case "catalog-type":
            let misleading = MediaPreview(id: "tmdb-88", type: .movie, title: "Same Number", tmdbId: 88)
            await #expect(throws: YAWFWatchlistError.unsupportedTitle) { try await client.serverTitleResume(misleading) }
            #expect(!fixture.readPaths.contains(where: { $0.contains("/history") }))
        case "profile-replaced":
            fixture.changeAfterNextHistory("changed-profile")
            await #expect(throws: YAWFCatalogError.connectionChanged) {
                try await client.serverTitleResume(WatchlistFixture.resumeSeries)
            }
        default:
            let settings = SettingsManager(database: db, secretStore: TestSecretStore())
            let work = Task { try await client.serverTitleResume(WatchlistFixture.resumeSeries) }
            defer { hold.release.signal(); work.cancel() }
            let deadline = ContinuousClock.now + .seconds(3)
            while !hold.started, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            try #require(hold.started)
            try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: true)
            try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: false)
            hold.release.signal()
            let result = try await work.value
            #expect(result == YAWFDetailResumeRead.hidden)
            #expect(fixture.readPaths.filter { $0.contains("/history/") } == ["/yawf/api/history/tmdb-88/entries"])
        }
        #expect(fixture.writes.isEmpty)
    }

    @Test @MainActor func detailResumePanelRejectsAnOldReadAfterOpeningAnotherTitle() async throws {
        let workspace = DetailYAWFResumeWorkspace()
        let hold = WatchlistReadGate()
        let retired = Task { await workspace.load(ownsRequest: { true }) {
            await hold.hold()
            return .hidden
        } }
        await hold.waitUntilHeld()
        workspace.retire()
        await workspace.load(ownsRequest: { true }) { .none }
        await hold.release()
        await retired.value
        #expect(workspace.phase == .result(.none))
        await workspace.load(ownsRequest: { false }) {
            Issue.record("A dismissed sheet must not ask for history")
            return .hidden
        }
        #expect(workspace.phase == .result(.none))
    }

    @Test(arguments: ["same-season", "finale"])
    func completedDetailsAdmitsOnlyTheVerifiedReadySuccessor(kind: String) async throws {
        let fixture = WatchlistFixture()
        let client = try await fixture.client()
        fixture.seedNext(kind)
        let completion = try await fixture.finishedSeries(using: client)
        guard case .sources(let offer) = try await client.serverTitleNext(after: completion) else {
            Issue.record("Expected one ready successor"); return
        }
        let id = kind == "finale" ? "88-s5e1" : "88-s4e8"
        #expect(offer.episode.id == id)
        #expect(offer.choices.map(\.infoHash) == [String(repeating: "a", count: 40)])
        #expect(fixture.writes.isEmpty)
        let source = try #require(offer.choices.first)
        let request = try await client.resolveServerTitleNext(source, offer: offer)
        #expect(request.episodeId == id)
        #expect(request.initialServerResume == nil)
        #expect(request.serverProgressCheckpoint == nil)
        #expect(request.playbackScope == .serverHistory && !request.playbackScope.tracksLocalViewing)
        #expect(request.renewableHistoryLink(for: request.stream, episodeID: id) != nil)
        #expect(request.renewableHistoryLink(for: request.stream, episodeID: "88-s4e7") == nil)
        #expect(fixture.writes.map { $0.url?.path } == ["/yawf/api/streams/resolve-ready"])
    }

    @Test(arguments: ["gap", "future", "uncached", "partway", "already-watched", "conflict"])
    func nextEpisodeDistinguishesAvailabilityAndARealSavedPosition(kind: String) async throws {
        let fixture = WatchlistFixture()
        let client = try await fixture.client()
        fixture.seedNext(kind)
        let completion = try await fixture.finishedSeries(using: client)
        let next = try await client.serverTitleNext(after: completion)
        switch (kind, next) {
        case ("gap", .noReleasedSuccessor), ("future", .noReleasedSuccessor): break
        case ("uncached", .sources(let offer)):
            #expect(offer.episode.id == "88-s4e8" && offer.choices.isEmpty)
        case ("partway", .resume(let saved)):
            #expect(saved.entry.id.episode == "88-s4e8" && saved.entry.position == 425)
        case ("already-watched", .alreadyWatched(let episode)), ("conflict", .unverifiedPosition(let episode)):
            #expect(episode.id == "88-s4e8")
        default: Issue.record("Incorrect next episode state for \(kind)")
        }
        #expect(fixture.readPaths.contains("/yawf/api/streams/tt8088888") == (kind == "uncached"))
        #expect(fixture.writes.isEmpty)
    }

    @Test(arguments: ["changed-guide", "progress-before-grant", "progress-after-grant", "switched-viewer"])
    func readySuccessorNeverOverwritesNewProgressOrMovesAfterTheOfferChanges(kind: String) async throws {
        let fixture = WatchlistFixture()
        let client = try await fixture.client()
        fixture.seedNext(kind)
        let completion = try await fixture.finishedSeries(using: client)
        guard case .sources(let offer) = try await client.serverTitleNext(after: completion) else {
            Issue.record("Expected a ready source"); return
        }
        if kind == "changed-guide" { fixture.changeNextFixture("future") }
        if kind == "progress-before-grant" { fixture.addNextHistory(seconds: 425) }
        if kind == "switched-viewer" { fixture.changeProfile(copyRows: true) }
        let source = try #require(offer.choices.first)
        if kind == "switched-viewer" {
            await #expect(throws: YAWFCatalogError.connectionChanged) {
                try await client.resolveServerTitleNext(source, offer: offer)
            }
        } else {
            await #expect(throws: YAWFHistoryResumeError.checkpointChanged) {
                try await client.resolveServerTitleNext(source, offer: offer)
            }
        }
        #expect(fixture.writes.map { $0.url?.path } ==
            (kind == "progress-after-grant" ? ["/yawf/api/streams/resolve-ready"] : []))
    }

    @Test @MainActor func aRetiredNextEpisodeReplyCannotReplaceTheCurrentDetailsSheet() async throws {
        let fixture = WatchlistFixture()
        let client = try await fixture.client()
        fixture.seedNext("same-season")
        let completion = try await fixture.finishedSeries(using: client)
        let next = try await client.serverTitleNext(after: completion)
        let workspace = DetailYAWFResumeWorkspace()
        let gate = WatchlistReadGate()
        await workspace.load(ownsRequest: { true }) { .watchedEpisode(completion) }
        let retired = Task {
            await workspace.findNext(after: completion, ownsRequest: { true }) { await gate.hold(); return next }
        }
        await gate.waitUntilHeld()
        workspace.retire()
        await workspace.load(ownsRequest: { true }) { .none }
        await gate.release()
        await retired.value
        #expect(workspace.phase == .result(.none))
        #expect(fixture.writes.isEmpty)
    }

    @Test @MainActor func retryKeepsTheEpisodeButClosingDuringAReadyGrantRejectsLatePlayback() async throws {
        let fixture = WatchlistFixture()
        let client = try await fixture.client()
        fixture.seedNext("uncached")
        let completion = try await fixture.finishedSeries(using: client)
        let workspace = DetailYAWFResumeWorkspace()
        await workspace.load(ownsRequest: { true }) { .watchedEpisode(completion) }
        await workspace.findNext(after: completion, ownsRequest: { true }) { try await client.serverTitleNext(after: completion) }
        guard case .next(.sources(let empty), from: _) = workspace.phase else {
            Issue.record("Expected the exact empty episode"); return
        }
        #expect(empty.choices.isEmpty)
        fixture.changeNextFixture("same-season")
        await workspace.findNext(after: completion, ownsRequest: { true }) { try await client.serverTitleNext(after: completion) }
        guard case .next(.sources(let offer), from: _) = workspace.phase else {
            Issue.record("Expected Retry to keep the next episode"); return
        }
        #expect(offer.episode == empty.episode)
        let source = try #require(offer.choices.first)
        let request = try await client.resolveServerTitleNext(source, offer: offer)
        let gate = WatchlistReadGate()
        let opening = Task {
            await workspace.open(source, from: offer, ownsRequest: { true }) { await gate.hold(); return request }
        }
        await gate.waitUntilHeld()
        let duplicate = await workspace.open(source, from: offer, ownsRequest: { true }) {
            Issue.record("Only one ready-source request may own the sheet")
            return request
        }
        #expect(duplicate == nil)
        workspace.retire()
        await workspace.load(ownsRequest: { true }) { .none }
        await gate.release()
        #expect(await opening.value == nil)
        #expect(workspace.phase == .result(.none))
        #expect(fixture.writes.map { $0.url?.path } == ["/yawf/api/streams/resolve-ready"])
    }

    @Test(arguments: ["same-season", "finale"])
    func playingNextKeepsTheSessionAndNeverCarriesTheOldPosition(kind: String) async throws {
        let fixture = WatchlistFixture()
        let client = try await fixture.client()
        let active = try await fixture.startedSeries(using: client)
        let otherStart = try await fixture.startedSeries(using: client)
        let current = try #require(active.playingHistoryEpisode)
        let other = try #require(otherStart.playingHistoryEpisode)
        fixture.changeNextFixture(kind)
        let beforeLookup = fixture.readPaths.count
        guard case .sources(let offer) = try await client.serverPlayingNext(after: current) else {
            Issue.record("Expected ready successor while predecessor is only partly watched")
            return
        }
        let expected = kind == "finale" ? "88-s5e1" : "88-s4e8"
        #expect(offer.episode.id == expected)
        #expect(offer.choices.count == 1)
        #expect(!fixture.readPaths.dropFirst(beforeLookup).contains { $0 == "/yawf/api/history" || $0.hasSuffix("/entries") })
        let source = try #require(offer.choices.first)
        await #expect(throws: YAWFHistoryResumeError.sourceUnavailable) {
            try await client.resolveServerPlayingNext(source, offer: offer, from: other)
        }
        await #expect(throws: YAWFHistoryResumeError.sourceUnavailable) {
            try await client.resolveServerTitleNext(source, offer: offer)
        }
        #expect(fixture.writes.count == 2)
        let receipt = try await client.resolveServerPlayingNext(source, offer: offer, from: current)
        let replacement = try #require(receipt.replacing(active))
        #expect(replacement.id == active.id && replacement.episodeId == expected)
        #expect(replacement.playbackScope == .serverHistory)
        #expect(replacement.playbackScope.admits(replacement.stream))
        #expect(!replacement.playbackScope.allowsOnlineFeatures && !replacement.playbackScope.tracksLocalViewing)
        #expect(replacement.playingHistoryEpisode?.episode == offer.episode)
        #expect(replacement.serverResume(for: replacement.stream, episodeID: expected) == nil)
        #expect(replacement.serverProgressCheckpoint == nil)
        #expect(replacement.renewableHistoryLink(for: replacement.stream, episodeID: expected) != nil)
        #expect(receipt.replacing(otherStart) == nil)
        #expect(receipt.replacing(replacement) == nil)
        let restored = try JSONDecoder().decode(PlayerSessionRequest.self, from: JSONEncoder().encode(active))
        #expect(restored.playingHistoryEpisode == nil && receipt.replacing(restored) == nil)
        #expect(fixture.writes.map { $0.url?.path } == Array(repeating: "/yawf/api/streams/resolve-ready", count: 3))
    }

    @Test(arguments: ["resume", "changed-position", "changed-profile"])
    func playingNextUsesOnlyTheSuccessorsConfirmedResume(kind: String) async throws {
        let fixture = WatchlistFixture()
        let client = try await fixture.client()
        let active = try await fixture.startedSeries(using: client)
        let current = try #require(active.playingHistoryEpisode)
        fixture.changeNextFixture("same-season")
        fixture.addNextHistory(seconds: 425)
        guard case .resume(let saved) = try await client.serverPlayingNext(after: current) else {
            Issue.record("Expected S4E8’s own saved position"); return
        }
        let selection = try await client.historyResumeSources(scoped: saved)
        let source = try #require(selection.choices.first)
        #expect(saved.entry.id.episode == "88-s4e8" && saved.entry.position == 425)
        #expect(active.serverResume(for: active.stream, episodeID: "88-s4e7") == 216)
        if kind == "changed-position" {
            fixture.setHistory([WatchlistFixture.checkpoint("tt8088888", episode: "88-s4e8", seconds: 487, minute: 24)])
            await #expect(throws: YAWFHistoryResumeError.checkpointChanged) {
                try await client.resolveSavedServerPlayingNext(source, selection: selection, from: current)
            }
        } else if kind == "changed-profile" {
            fixture.changeProfile(copyRows: true)
            await #expect(throws: YAWFCatalogError.connectionChanged) {
                try await client.resolveSavedServerPlayingNext(source, selection: selection, from: current)
            }
        } else {
            let receipt = try await client.resolveSavedServerPlayingNext(source, selection: selection, from: current)
            let replacement = try #require(receipt.replacing(active))
            #expect(replacement.id == active.id && replacement.episodeId == "88-s4e8")
            #expect(replacement.serverResume(for: replacement.stream, episodeID: "88-s4e8") == 425)
            #expect(replacement.serverResume(for: active.stream, episodeID: "88-s4e7") == nil)
            #expect(replacement.serverProgressCheckpoint != active.serverProgressCheckpoint)
        }
        #expect(fixture.writes.map { $0.url?.path } ==
            Array(repeating: "/yawf/api/streams/resolve-ready", count: kind == "resume" ? 2 : 1))
    }

    @Test func inPlayerGuideShowsLatestProgressWithoutResolvingAnyVersions() async throws {
        let fixture = WatchlistFixture()
        let client = try await fixture.client()
        let active = try await fixture.startedSeries(using: client)
        let current = try #require(active.playingHistoryEpisode)
        fixture.changeNextFixture("manual-season")
        let rows = try await client.serverPlayingEpisodes(5, current: current)
        let episode = try #require(rows.first)
        let watched = Episode(id: "88-s4e6", mediaId: "tmdb-88", seasonNumber: 4, episodeNumber: 6)
        let reset = Episode(id: "88-s4e5", mediaId: "tmdb-88", seasonNumber: 4, episodeNumber: 5)
        let conflict = Episode(id: "88-s4e4", mediaId: "tmdb-88", seasonNumber: 4, episodeNumber: 4)
        let foreign = Episode(id: episode.id, mediaId: "tmdb-301", seasonNumber: 5, episodeNumber: 3)
        let contradictory = Episode(id: episode.id, mediaId: episode.mediaId, seasonNumber: 5, episodeNumber: 4)
        fixture.setHistory([
            WatchlistFixture.checkpoint("tmdb-88", episode: episode.id, seconds: 1_800, minute: 19, completed: true),
            WatchlistFixture.checkpoint("tt8088888", episode: episode.id, seconds: 425, minute: 20),
            WatchlistFixture.checkpoint("series-tmdb-88", episode: watched.id, seconds: 1_800, minute: 21, completed: true),
            WatchlistFixture.checkpoint("tmdb-88", episode: reset.id, seconds: 950, minute: 19),
            WatchlistFixture.checkpoint("tt8088888", episode: reset.id, seconds: 0, minute: 22),
            WatchlistFixture.checkpoint("tmdb-88", episode: conflict.id, seconds: 140, minute: 23),
            WatchlistFixture.checkpoint("tt8088888", episode: conflict.id, seconds: 450, minute: 23),
            WatchlistFixture.checkpoint("tmdb-301", episode: episode.id, seconds: 1_800, minute: 24, completed: true),
            WatchlistFixture.checkpoint("tmdb-88", episode: "301-s5e3", seconds: 1_800, minute: 25, completed: true)
        ])
        let start = fixture.readPaths.count
        let writeCount = fixture.writes.count
        let progress = try await client.serverPlayingGuideProgress(current)
        #expect(progress.status(for: episode) == .stoppedAt("Stopped at 7:05"))
        #expect(progress.status(for: watched) == .watched)
        for row in [reset, conflict, foreign, contradictory] { #expect(progress.status(for: row) == nil) }
        #expect(Array(fixture.readPaths.dropFirst(start)) == [
            "/yawf/api/auth/session", "/yawf/api/media/detail", "/yawf/api/history/tmdb-88/entries",
            "/yawf/api/history/series-tmdb-88/entries", "/yawf/api/history/tt8088888/entries", "/yawf/api/auth/session"
        ])
        #expect(fixture.writes.count == writeCount)

        // A different active profile cannot publish rows acquired before the change.
        fixture.changeAfterNextHistory("changed-profile")
        await #expect(throws: YAWFCatalogError.connectionChanged) {
            try await client.serverPlayingGuideProgress(current)
        }
        #expect(fixture.writes.count == writeCount)
    }

    @Test @MainActor func guideProgressFailureAndRetryKeepTheSeasonAndFindResults() async throws {
        let guide = YAWFPlayerEpisodeGuideWorkspace()
        let current = Episode(id: "88-s4e3", mediaId: "tmdb-88", seasonNumber: 4, episodeNumber: 3)
        let row = Episode(id: "88-s5e3", mediaId: "tmdb-88", seasonNumber: 5, episodeNumber: 3, title: "A Lantern")
        await guide.loadSeasons(preferred: 5, ownsGuide: { true }) {
            [.init(id: 5, seasonNumber: 5, name: "Season 5", episodeCount: 1)]
        }
        await guide.loadEpisodes(5, ownsGuide: { true }) { [row] }
        guide.openFinder()
        guide.editFinder("lantern")
        await guide.loadProgress(ownsGuide: { true }) { throw YAWFStreamError.invalidResponse }
        #expect(guide.progressFailed)
        #expect(guide.ownsDisplayedEpisode(row))
        let retries = guide.retryProgress()
        #expect(retries)
        let catalog = try #require(YAWFDetailResumeCatalog(verified: .init(id: "tt8088888", type: .series,
            title: "Northern Passage", year: nil, posterPath: nil, backdropPath: nil, tmdbId: 88)))
        let progress = YAWFPlayerGuideProgress(catalog: catalog, entries: [])
        var ownsGuide = true
        await guide.loadProgress(ownsGuide: { ownsGuide }) {
            ownsGuide = false
            return progress
        }
        #expect(guide.progress == nil && !guide.progressFailed)
        await guide.loadProgress(ownsGuide: { true }) { progress }
        #expect(guide.progress == progress)
        #expect(guide.season == 5 && guide.find.matches == [row])
        #expect(guide.ownsDisplayedEpisode(row) && !guide.ownsDisplayedEpisode(current))
    }

    @Test(arguments: ["new", "resume", "watched", "changed-watch", "changed-profile"])
    func browsingASeparateSeasonResolvesOnlyItsExplicitEpisode(kind: String) async throws {
        let fixture = WatchlistFixture()
        let client = try await fixture.client()
        let active = try await fixture.startedSeries(using: client)
        let current = try #require(active.playingHistoryEpisode)
        fixture.changeNextFixture("manual-season")
        let seasons = try await client.serverPlayingSeasons(current)
        #expect(seasons.map(\.seasonNumber) == [4, 5])
        let rows = try await client.serverPlayingEpisodes(5, current: current)
        #expect(rows.map(\.id) == ["88-s5e3", "88-s5e4"])
        let episode = try #require(rows.first)
        let upcoming = try #require(rows.last)
        await #expect(throws: YAWFHistoryResumeError.sourceUnavailable) {
            try await client.serverPlayingSelection(upcoming, from: current)
        }
        await #expect(throws: YAWFHistoryResumeError.sourceUnavailable) {
            try await client.serverPlayingSelection(current.episode, from: current)
        }
        #expect(fixture.writes.count == 1)
        if kind == "resume" || kind == "watched" || kind == "changed-watch" {
            fixture.setHistory([WatchlistFixture.checkpoint("tt8088888", episode: episode.id,
                seconds: kind == "resume" ? 425 : 1_800, minute: 23, completed: kind != "resume")])
        }
        let read = try await client.serverPlayingSelection(episode, from: current)
        #expect(fixture.writes.count == 1)
        let receipt: YAWFHistoryEpisodeAdvance
        switch read {
        case .sources(let offer):
            #expect(kind != "resume" && offer.episode == episode && offer.choices.count == 1)
            #expect(offer.replaysCompletedEpisode == (kind == "watched" || kind == "changed-watch"))
            let choice = try #require(offer.choices.first)
            await #expect(throws: YAWFHistoryResumeError.sourceUnavailable) {
                try await client.resolveServerPlayingNext(choice, offer: offer, from: current)
            }
            if kind == "changed-watch" {
                fixture.setHistory([WatchlistFixture.checkpoint("tt8088888", episode: episode.id, seconds: 280, minute: 24)])
                await #expect(throws: YAWFHistoryResumeError.checkpointChanged) {
                    try await client.resolveServerPlayingNext(choice, offer: offer, from: current, selectedEpisode: episode)
                }
                #expect(fixture.writes.count == 1)
                return
            } else if kind == "changed-profile" {
                fixture.changeProfile()
                await #expect(throws: YAWFCatalogError.connectionChanged) {
                    try await client.resolveServerPlayingNext(choice, offer: offer, from: current, selectedEpisode: episode)
                }
                #expect(fixture.writes.count == 1)
                return
            }
            receipt = try await client.resolveServerPlayingNext(choice, offer: offer, from: current, selectedEpisode: episode)
        case .resume(let saved):
            #expect(kind == "resume" && saved.entry.id.episode == episode.id && saved.entry.position == 425)
            let selection = try await client.historyResumeSources(scoped: saved)
            receipt = try await client.resolveSavedServerPlayingNext(#require(selection.choices.first),
                selection: selection, from: current, selectedEpisode: episode)
        default:
            Issue.record("Expected a ready selection or a confirmed saved position for S05E03.")
            return
        }
        try await client.confirmServerPlayingAdvance(receipt)
        let request = try #require(receipt.replacing(active))
        #expect(request.id == active.id && request.episodeId == episode.id && request.playbackScope == .serverHistory)
        #expect(request.serverResume(for: request.stream, episodeID: episode.id) == (kind == "resume" ? 425 : nil))
        #expect(request.playingHistoryEpisode?.canSaveFirstProgress == (kind == "new"))
        #expect(request.renewableHistoryLink(for: request.stream, episodeID: episode.id) != nil)
        #expect(receipt.replacing(request) == nil)
        #expect(fixture.writes.map { $0.url?.path } == Array(repeating: "/yawf/api/streams/resolve-ready", count: 2))
    }

    @Test @MainActor func episodeGuideKeepsTheNewSeasonWhenAnOlderReadReturns() async throws {
        let guide = YAWFPlayerEpisodeGuideWorkspace()
        let seasons = [Season(id: 4, seasonNumber: 4, name: "Season 4", episodeCount: 8),
                       Season(id: 5, seasonNumber: 5, name: "Season 5", episodeCount: 4)]
        await guide.loadSeasons(preferred: 4, ownsGuide: { true }) { seasons }
        #expect(guide.season == 4)
        let gate = WatchlistReadGate()
        let initial = Episode(id: "88-s4e7", mediaId: "tmdb-88", seasonNumber: 4, episodeNumber: 7)
        let next = Episode(id: "88-s5e3", mediaId: "tmdb-88", seasonNumber: 5, episodeNumber: 3)
        let old = Task {
            await guide.loadEpisodes(4, ownsGuide: { true }) {
                await gate.hold()
                return [initial]
            }
        }
        await gate.waitUntilHeld()
        guide.chooseSeason(20)
        #expect(guide.season == 4)
        guide.chooseSeason(5)
        await guide.loadEpisodes(5, ownsGuide: { true }) { throw URLError(.timedOut) }
        #expect(guide.episodesFailed && guide.episodes == nil && guide.season == 5)
        await guide.loadEpisodes(5, ownsGuide: { true }) { [next] }
        await gate.release()
        await old.value
        #expect(guide.episodes == [next] && !guide.episodesFailed)
        await guide.loadSeasons(preferred: 4, ownsGuide: { true }) { seasons }
        #expect(guide.season == 5 && guide.episodes == [next])
    }

    @Test func guideEmptyStatesScheduleTheSameRealReadsAsFailureRecovery() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        var path = root.appendingPathComponent("VPStudio/Views/Windows/Player/YAWFPlayerNextPanel.swift")
        #if VPSTUDIO_YAWF_GUIDE_EMPTY_BASELINE
        if let baseline = ProcessInfo.processInfo.environment["VPSTUDIO_YAWF_GUIDE_BASELINE_SOURCE"] {
            path = URL(fileURLWithPath: baseline)
        }
        #endif
        let source = try String(contentsOf: path, encoding: .utf8)
        #expect(source.contains("guide.retrySeasons(seasonsRecovery)"))
        #expect(source.contains("guide.retryEpisodes(episodesRecovery)"))
        #expect(source.contains(".task(id: seasonsRead)") && source.contains("guide.loadSeasonsIfNeeded(seasonsRead,"))
        #expect(source.contains(".task(id: episodesRead)") && source.contains("guide.loadEpisodesIfNeeded(episodesRead,"))
        #expect(source.contains("actionTitle: \"Check Season Again\", action: retryEpisodes"))
        #expect(!source.contains("if guide.seasons == nil || guide.seasonsFailed"))
    }

    #if !VPSTUDIO_YAWF_GUIDE_EMPTY_BASELINE
    @Test @MainActor func checkingAnEmptySeasonIndexReadsItAgainWithoutResolvingPlayback() async throws {
        let fixture = WatchlistFixture()
        let client = try await fixture.client()
        let request = try await fixture.startedSeries(using: client)
        let playing = try #require(request.playingHistoryEpisode)
        let firstWriteCount = fixture.writes.count
        let firstReadCount = fixture.readPaths.count
        let guide = YAWFPlayerEpisodeGuideWorkspace()
        let first = try #require(guide.pendingSeasonsRead)
        fixture.changeNextFixture("empty-season-list")
        await guide.loadSeasonsIfNeeded(first, preferred: 4, ownsGuide: { true }) {
            try await client.serverPlayingSeasons(playing)
        }
        #expect(guide.seasons == [] && guide.season == nil && guide.pendingSeasonsRead == nil)
        #expect(guide.pendingEpisodesRead == nil)
        await guide.loadSeasonsIfNeeded(first, preferred: 4, ownsGuide: { true }) {
            Issue.record("A remount must retain the completed empty response until Check Again")
            return []
        }

        let checkAgain = try #require(guide.seasonsRecovery)
        guide.retrySeasons(checkAgain)
        let second = try #require(guide.pendingSeasonsRead)
        #expect(second != first && guide.seasonsRecovery == nil && guide.pendingEpisodesRead == nil)
        guide.retrySeasons(checkAgain)
        #expect(guide.pendingSeasonsRead == second)
        fixture.changeNextFixture("manual-season")
        await guide.loadSeasonsIfNeeded(second, preferred: 4, ownsGuide: { true }) {
            try await client.serverPlayingSeasons(playing)
        }
        #expect(guide.seasons?.map(\.seasonNumber) == [4, 5] && guide.season == 4)
        #expect(guide.seasonsRecovery == nil && guide.pendingSeasonsRead == nil)
        let read = try #require(guide.pendingEpisodesRead)
        await guide.loadEpisodesIfNeeded(read, ownsGuide: { true }) {
            try await client.serverPlayingEpisodes(read.number, current: playing)
        }
        #expect(guide.episodes?.map(\.id) == ["88-s4e7", "88-s4e8"])
        let reads = Array(fixture.readPaths.dropFirst(firstReadCount))
        #expect(reads.filter { $0 == "/yawf/api/media/seasons" }.count == 2)
        #expect(reads.filter { $0 == "/yawf/api/media/episodes" }.count == 1)
        #expect(reads.allSatisfy { !$0.contains("/streams/") } && fixture.writes.count == firstWriteCount)
    }

    @Test @MainActor func checkingAnEmptyEpisodeListKeepsTheFinderAndRetiresLateSeasonReplies() async throws {
        let fixture = WatchlistFixture()
        let client = try await fixture.client()
        let playing = try #require(try await fixture.startedSeries(using: client).playingHistoryEpisode)
        let writes = fixture.writes.count
        let guide = YAWFPlayerEpisodeGuideWorkspace()
        fixture.changeNextFixture("empty-episode-list")
        let seasons = try #require(guide.pendingSeasonsRead)
        await guide.loadSeasonsIfNeeded(seasons, preferred: 5, ownsGuide: { true }) {
            try await client.serverPlayingSeasons(playing)
        }
        let first = try #require(guide.pendingEpisodesRead)
        #expect(first.number == 5)
        await guide.loadEpisodesIfNeeded(first, ownsGuide: { true }) {
            try await client.serverPlayingEpisodes(first.number, current: playing)
        }
        #expect(guide.find.isEmptySeason && guide.pendingEpisodesRead == nil)
        guide.openFinder()
        guide.editFinder("S05E03")
        let retry = try #require(guide.episodesRecovery)
        guide.retryEpisodes(retry)
        let checked = try #require(guide.pendingEpisodesRead)
        #expect(checked != first && guide.season == 5 && guide.findText == "S05E03")
        #expect(!guide.find.isEmptySeason && guide.find.matches == nil)
        await guide.loadEpisodesIfNeeded(checked, ownsGuide: { true }) { throw URLError(.timedOut) }
        let afterFailure = try #require(guide.episodesRecovery)
        #expect(guide.episodesFailed && guide.pendingEpisodesRead == nil && afterFailure != retry)
        guide.retryEpisodes(retry)
        #expect(guide.episodesRecovery == afterFailure)
        guide.retryEpisodes(afterFailure)
        let heldRead = try #require(guide.pendingEpisodesRead)
        fixture.changeNextFixture("manual-season")
        let gate = WatchlistReadGate()
        let held = Task {
            await guide.loadEpisodesIfNeeded(heldRead, ownsGuide: { true }) {
                // Hold validated rows so changing season tests publication, not just cancellation before a read.
                let result: Result<[Episode], Error>
                do { result = .success(try await client.serverPlayingEpisodes(heldRead.number, current: playing)) }
                catch { result = .failure(error); Issue.record("Fixture should return actual Season 5 rows: \(error)") }
                await gate.hold()
                return try result.get()
            }
        }
        await gate.waitUntilHeld()
        guide.chooseSeason(4)
        if let seasonFour = guide.pendingEpisodesRead {
            await guide.loadEpisodesIfNeeded(seasonFour, ownsGuide: { true }) {
                try await client.serverPlayingEpisodes(seasonFour.number, current: playing)
            }
        } else {
            Issue.record("The newly selected season should request its own rows")
        }
        await gate.release()
        await held.value
        #expect(guide.season == 4 && guide.episodes?.map(\.id) == ["88-s4e7", "88-s4e8"])
        let goBack = try #require(guide.find.seasonOffer)
        guide.followFinder(goBack)
        let returned = try #require(guide.pendingEpisodesRead)
        await guide.loadEpisodesIfNeeded(returned, ownsGuide: { true }) {
            try await client.serverPlayingEpisodes(returned.number, current: playing)
        }
        let match = try #require(guide.find.matches?.first)
        #expect(guide.find.matches?.map(\.id) == ["88-s5e3"] && guide.ownsDisplayedEpisode(match))
        #expect(guide.episodesRecovery == nil && fixture.writes.count == writes)
    }
    #endif

    #if os(visionOS)
    @Test(arguments: ["empty-index", "empty-season", "checking-season"], [false, true])
    @MainActor
    func guideEmptyRecoveryRendersRealActionsAndProgress(_ state: String, largest: Bool) throws {
        let today = try #require(ReleaseCalendarDay(rawValue: "2026-12-02"))
        let current = Episode(id: "88-s4e7", mediaId: "tmdb-88", seasonNumber: 4, episodeNumber: 7)
        let seasons: [Season] = state == "empty-index" ? [] : [
            .init(id: 4, seasonNumber: 4, name: "Season 4", episodeCount: 8),
            .init(id: 5, seasonNumber: 5, name: "Season 5", episodeCount: 6),
        ]
        let selected: Int? = seasons.isEmpty ? nil : 5
        let find = YAWFPlayerEpisodeGuideFindProjection(text: nil, season: selected,
            seasons: seasons, episodes: state == "empty-season" ? [] : nil)
        var actions = 0
        let width: CGFloat = largest ? 440 : 650
        let content = VStack(alignment: .leading, spacing: VPSpace.normal) {
            YAWFPlayerEpisodeGuideContent(seasons: seasons, selectedSeason: selected, find: find, isFinding: false,
                searchText: .constant(""), seasonsFailed: false, episodesFailed: false, current: current, today: today,
                chooseSeason: { _ in actions += 1 }, openFinder: { actions += 1 }, closeFinder: { actions += 1 },
                followFinder: { _ in actions += 1 }, retrySeasons: { actions += 1 }, retryEpisodes: { actions += 1 },
                showEpisode: { _ in actions += 1 })
        }
        .padding(16).frame(width: width, alignment: .leading).background(VPColor.abyss)
        .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        let image = try #require(renderer.uiImage)
        let raster = try #require(image.cgImage)
        #expect(raster.width == Int(width * 2) && raster.height > 100 && actions == 0)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_YAWF_GUIDE_RENDER"] {
            let suffix = largest ? "largest" : "standard"
            try #require(image.pngData()).write(to: URL(fileURLWithPath: output).appendingPathComponent("\(state)-\(suffix).png"))
        }
    }

    @Test(arguments: [false, true])
    @MainActor
    func guideProgressStatusAndRetryRenderWithoutPromisingReadySources(largest: Bool) throws {
        let today = try #require(ReleaseCalendarDay(rawValue: "2026-12-02"))
        func episode(_ number: Int, _ title: String, date: String = "2025-03-01") -> Episode {
            .init(id: "88-s4e\(number)", mediaId: "tmdb-88", seasonNumber: 4, episodeNumber: number,
                title: title, airDate: date)
        }
        var opens = 0
        func row(_ episode: Episode, current: Bool = false, progress: YAWFPlayerGuideProgress.Status? = nil)
            -> YAWFPlayerEpisodeGuideRow {
            .init(episode: episode, isCurrent: current, today: today, progress: progress) { opens += 1 }
        }
        let width: CGFloat = largest ? 390 : 610
        let content = VStack(alignment: .leading, spacing: 10) {
            row(episode(7, "The Passage at Dawn"), current: true, progress: .watched)
            row(episode(8, "A Signal Across the Water"), progress: .stoppedAt("Stopped at 7:05"))
            row(episode(9, "The Lantern"), progress: .watched)
            row(episode(10, "A Cold Crossing"))
            row(episode(11, "The Promise", date: "2099-01-01"), progress: .watched)
            YAWFPlayerGuideProgressNotice { opens += 1 }
        }
        .padding(16)
        .frame(width: width)
        .background(VPColor.abyss)
        .environment(\.colorScheme, .dark)
        .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        let image = try #require(renderer.uiImage)
        #expect(image.size.width == width && image.size.height > 370 && opens == 0)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_YAWF_GUIDE_RENDER"] {
            try #require(image.pngData()).write(to: URL(filePath: output)
                .appendingPathComponent(largest ? "guide-progress-largest.png" : "guide-progress-standard.png"))
        }
    }

    @Test(arguments: [false, true])
    @MainActor
    func guideRowsShowNowPlayingAndDoNotOfferAnUnreleasedEpisode(largest: Bool) throws {
        let today = try #require(ReleaseCalendarDay(rawValue: "2026-12-02"))
        let now = Episode(id: "88-s4e7", mediaId: "tmdb-88", seasonNumber: 4, episodeNumber: 7,
            title: "The Passage at Dawn", airDate: "2025-03-01")
        let later = Episode(id: "88-s4e8", mediaId: "tmdb-88", seasonNumber: 4, episodeNumber: 8,
            title: "A Signal Across the Water", airDate: "2025-03-08")
        let future = Episode(id: "88-s4e9", mediaId: "tmdb-88", seasonNumber: 4, episodeNumber: 9,
            title: "The Promise", airDate: "2099-03-15")
        var calls = 0
        func row(_ episode: Episode, current: Bool) -> YAWFPlayerEpisodeGuideRow {
            YAWFPlayerEpisodeGuideRow(episode: episode, isCurrent: current, today: today) { calls += 1 }
        }
        #expect(!row(now, current: true).canShowSources)
        #expect(row(later, current: false).canShowSources)
        #expect(!row(future, current: false).canShowSources)
        let width: CGFloat = largest ? 390 : 610
        let view = VStack(alignment: .leading, spacing: 8) {
            row(now, current: true)
            row(later, current: false)
            row(future, current: false)
        }
        .padding(16)
        .frame(width: width)
        .background(VPColor.abyss)
        .environment(\.colorScheme, .dark)
        .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.uiImage)
        #expect(image.size.width == width && image.size.height > 180 && calls == 0)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_YAWF_GUIDE_RENDER"] {
            try #require(image.pngData()).write(to: URL(fileURLWithPath: output)
                .appendingPathComponent(largest ? "episode-rows-largest.png" : "episode-rows-standard.png"))
        }
    }
    #endif

    @Test func goToPlayingUsesAnEpisodeAnchorOnlyAfterTheGuideAcceptsItsCommand() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/YAWFPlayerNextPanel.swift"),
                                encoding: .utf8)
        #expect(source.contains("YAWFPlayerGoToPlayingButton {"))
        #expect(source.contains("guide.goToPlaying(current.episode)"))
        #expect(source.contains(".id(YAWFPlayerEpisodeGuideWorkspace.ScrollAnchor.episode(.init(episode)))"))
        let start = try #require(source.range(of: "private var guideViewport: some View"))
        let finish = try #require(source.range(of: "private var guideContent: some View",
            range: start.upperBound..<source.endIndex))
        let viewport = source[start.upperBound..<finish.lowerBound]
        #expect(viewport.contains("ScrollViewReader { reader in"))
        #expect(viewport.contains("phase == .tracking || phase == .interacting"))
        #expect(viewport.contains("await Task.yield()"))
        #expect(viewport.contains("guide.consumePlayingJump(command, for: current.episode)"))
        #expect(viewport.contains("reader.scrollTo(anchor, anchor: .top)"))
    }

    @Test @MainActor func goToPlayingWaitsForTheExactSeasonThenYieldsToTheViewersScroll() async throws {
        let fixture = WatchlistFixture()
        let client = try await fixture.client()
        let request = try await fixture.startedSeries(using: client)
        let playing = try #require(request.playingHistoryEpisode)
        let current = playing.episode
        fixture.changeNextFixture("manual-season")
        let guide = YAWFPlayerEpisodeGuideWorkspace()
        await guide.loadSeasons(preferred: 5, ownsGuide: { true }) {
            try await client.serverPlayingSeasons(playing)
        }
        await guide.loadEpisodes(5, ownsGuide: { true }) {
            try await client.serverPlayingEpisodes(5, current: playing)
        }
        guide.openFinder()
        guide.editFinder("05x03")
        #expect(guide.season == 5 && guide.find.matches?.map(\.id) == ["88-s5e3"])
        func episodeReads() -> Int { fixture.readPaths.filter { $0 == "/yawf/api/media/episodes" }.count }
        let before = episodeReads()
        let started = guide.goToPlaying(current)
        #expect(started == .queued && guide.season == 4 && guide.findText == nil)
        #expect(guide.playingJumpCommand(for: current) == nil && episodeReads() == before)
        await guide.loadEpisodes(4, ownsGuide: { true }) {
            try await client.serverPlayingEpisodes(4, current: playing)
        }
        let first = try #require(guide.playingJumpCommand(for: current))
        #expect(first.hasExactRow && episodeReads() == before + 1)
        guide.takeScrollControl()
        #expect(guide.consumePlayingJump(first, for: current) == nil)
        guide.goToPlaying(current)
        let second = try #require(guide.playingJumpCommand(for: current))
        #expect(second != first)
        #expect(guide.consumePlayingJump(second, for: current) == .episode(.init(current)))
        #expect(guide.consumePlayingJump(second, for: current) == nil)
        #expect(guide.missingPlayingEpisode == nil && fixture.writes.count == 1 && episodeReads() == before + 1)
    }

    @Test(arguments: [false, true])
    @MainActor
    func aMissingOrDuplicatedPlayingRowOffersARealReloadWithoutChoosingANeighbor(duplicate: Bool) async throws {
        let current = Episode(id: "88-s4e7", mediaId: "tmdb-88", seasonNumber: 4, episodeNumber: 7)
        let other = Episode(id: "88-s4e8", mediaId: "tmdb-88", seasonNumber: 4, episodeNumber: 8)
        let wrongMedia = Episode(id: current.id, mediaId: "tmdb-999", seasonNumber: 4, episodeNumber: 7)
        let wrongCoordinate = Episode(id: current.id, mediaId: current.mediaId, seasonNumber: 4, episodeNumber: 6)
        let guide = YAWFPlayerEpisodeGuideWorkspace()
        #expect(guide.goToPlaying(current) == .unavailable)
        await guide.loadSeasons(preferred: 4, ownsGuide: { true }) {
            [.init(id: 4, seasonNumber: 4, name: "Season 4", episodeCount: 8)]
        }
        await guide.loadEpisodes(4, ownsGuide: { true }) {
            [other, wrongMedia, wrongCoordinate] + (duplicate ? [current, current] : [])
        }
        guide.goToPlaying(current)
        let lookup = try #require(guide.playingJumpCommand(for: current))
        #expect(!lookup.hasExactRow)
        #expect(guide.consumePlayingJump(lookup, for: current) == .missingPlayingEpisode)
        let missing = try #require(guide.missingPlayingEpisode)
        #expect(missing.label == "S04E07" && guide.ownsDisplayedEpisode(other))
        guide.takeScrollControl()
        #expect(guide.missingPlayingEpisode == missing)
        #expect(!guide.retryMissingPlayingEpisode(wrongMedia, expected: missing))
        #expect(guide.retryMissingPlayingEpisode(current, expected: missing))
        #expect(guide.episodes == nil && guide.missingPlayingEpisode == nil && guide.playingJumpCommand(for: current) == nil)
        var updated = current
        updated.title = "The New Catalog Name"
        await guide.loadEpisodes(4, ownsGuide: { true }) { [other, updated] }
        let verified = try #require(guide.playingJumpCommand(for: current))
        #expect(verified != lookup && verified.hasExactRow)
        #expect(guide.consumePlayingJump(verified, for: current) == .episode(.init(current)))
    }

    @Test @MainActor func goToPlayingRetriesAFailedCurrentSeasonAndOpeningFindRetiresTheJump() async throws {
        let current = Episode(id: "88-s4e7", mediaId: "tmdb-88", seasonNumber: 4, episodeNumber: 7)
        let guide = YAWFPlayerEpisodeGuideWorkspace()
        await guide.loadSeasons(preferred: 4, ownsGuide: { true }) {
            [.init(id: 4, seasonNumber: 4, name: "Season 4", episodeCount: 8),
             .init(id: 5, seasonNumber: 5, name: "Season 5", episodeCount: 4)]
        }
        await guide.loadEpisodes(4, ownsGuide: { true }) { throw URLError(.timedOut) }
        #expect(guide.episodesFailed)
        #expect(guide.goToPlaying(current) == .retrySeason)
        #expect(!guide.episodesFailed && guide.episodes == nil)
        guide.openFinder()
        guide.editFinder("05x03")
        await guide.loadEpisodes(4, ownsGuide: { true }) { [current] }
        #expect(guide.playingJumpCommand(for: current) == nil && guide.find.seasonOffer?.destination.seasonNumber == 5)
        #expect(guide.goToPlaying(current) == .queued)
        let queued = try #require(guide.playingJumpCommand(for: current))
        guide.chooseSeason(5)
        #expect(guide.consumePlayingJump(queued, for: current) == nil && guide.season == 5)
    }

    #if os(visionOS)
    @Test(arguments: [false, true])
    @MainActor
    func goToPlayingRecoveryNamesTheCurrentEpisodeAtStandardAndLargestText(largest: Bool) throws {
        let width: CGFloat = largest ? 390 : 650
        var actions = 0
        let content = VStack(alignment: .leading, spacing: 16) {
            YAWFPlayerGoToPlayingButton { actions += 1 }.buttonStyle(.bordered)
            YAWFPlayerMissingPlayingEpisode(label: "S04E07", retry: { actions += 1 })
        }
        .padding(16)
        .frame(width: width, alignment: .leading)
        .background(VPColor.abyss)
        .environment(\.colorScheme, .dark)
        .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        let image = try #require(renderer.uiImage)
        #expect(image.size.width == width && image.size.height > 220 && actions == 0)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_YAWF_GUIDE_RENDER"] {
            try #require(image.pngData()).write(to: URL(fileURLWithPath: output)
                .appendingPathComponent(largest ? "go-to-playing-largest.png" : "go-to-playing-standard.png"))
        }
    }
    #endif

    @Test func theYAWFGuideWiresFindToTheLiveSeasonWithoutKeepingHiddenRowsActionable() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/YAWFPlayerNextPanel.swift"),
                                encoding: .utf8)
        #expect(source.contains("EpisodeSeasonNavigator(seasons: seasons"))
        #expect(source.contains("PlayerEpisodeFinder(text: $searchText"))
        #expect(source.contains("suggestedSeason: offer?.destination"))
        #expect(source.contains("guide.followFinder($0)"))
        #expect(source.contains("guide.ownsDisplayedEpisode(episode)"))
        let handler = try #require(source.range(of: "func editFinder("))
        let close = try #require(source.range(of: "func closeFinder()", range: handler.upperBound..<source.endIndex))
        #expect(!source[handler.upperBound..<close.lowerBound].contains("chooseSeason("))
    }

    @Test(arguments: [false, true])
    @MainActor
    func findSuggestsAnotherSeasonWithoutFetchingUntilChosenEvenWhenTheCurrentGuideFailed(failed: Bool) async throws {
        let fixture = WatchlistFixture()
        let client = try await fixture.client()
        let request = try await fixture.startedSeries(using: client)
        let current = try #require(request.playingHistoryEpisode)
        fixture.changeNextFixture("manual-season")
        let guide = YAWFPlayerEpisodeGuideWorkspace()
        await guide.loadSeasons(preferred: 4, ownsGuide: { true }) { try await client.serverPlayingSeasons(current) }
        if failed {
            await guide.loadEpisodes(4, ownsGuide: { true }) { throw URLError(.timedOut) }
            #expect(guide.episodesFailed)
        } else {
            await guide.loadEpisodes(4, ownsGuide: { true }) { [] }
            #expect(guide.episodes == [])
        }
        func episodeReads() -> Int { fixture.readPaths.filter { $0 == "/yawf/api/media/episodes" }.count }
        let oldReads = episodeReads()
        guide.openFinder()
        #expect(guide.findText == "")
        guide.editFinder("０５ｘ０３")
        let obsolete = try #require(guide.find.seasonOffer)
        #expect(guide.season == 4 && obsolete.destination.seasonNumber == 5 && episodeReads() == oldReads)
        guide.editFinder("Season 5, Episode 4")
        guide.followFinder(obsolete)
        #expect(guide.season == 4 && episodeReads() == oldReads)
        guide.editFinder("S09E03")
        #expect(guide.find.unavailableSeason == 9 && guide.find.seasonOffer == nil)
        guide.editFinder("０５ｘ０３")
        let fresh = try #require(guide.find.seasonOffer)
        guide.followFinder(fresh)
        #expect(guide.season == 5 && guide.findText == "０５ｘ０３" && guide.episodes == nil)
        #expect(episodeReads() == oldReads)
        await guide.loadEpisodes(5, ownsGuide: { true }) { try await client.serverPlayingEpisodes(5, current: current) }
        #expect(episodeReads() == oldReads + 1)
        let exact = try #require(guide.find.matches?.first)
        #expect(guide.find.matches == [exact] && exact.id == "88-s5e3" && guide.find.seasonOffer == nil)
        #expect(guide.ownsDisplayedEpisode(exact))
        let neighbor = try #require(guide.episodes?.last)
        #expect(neighbor.id == "88-s5e4" && !guide.ownsDisplayedEpisode(neighbor))
        guide.editFinder("Episode ０４")
        #expect(guide.find.matches == [neighbor] && !guide.ownsDisplayedEpisode(exact))
        guide.editFinder("NORTHERN PASS")
        #expect(guide.find.matches == [exact] && guide.ownsDisplayedEpisode(exact))
        guide.closeFinder()
        guide.editFinder("S04E07")
        #expect(guide.findText == nil && guide.find.matches == guide.episodes)
        #expect(fixture.writes.count == 1 && episodeReads() == oldReads + 1)
    }

    @Test func theSharedEpisodeFinderAcceptsFullwidthNumbersWithoutGuessingOtherNumerals() {
        #expect(PlayerEpisodeFindQuery("０４") == .number(4))
        #expect(PlayerEpisodeFindQuery("Ｅｐｉｓｏｄｅ　０４") == .number(4))
        #expect(PlayerEpisodeFindQuery("Episode ٤") == .title(["episode", "٤"]))
        #expect(PlayerEpisodeFindQuery("０４-０５") == .title(["04", "05"]))
    }

    #if os(visionOS)
    @Test(arguments: [false, true])
    @MainActor
    func finderRendersASeparateSeasonActionAndFailureRetryWithoutStartingPlayback(largest: Bool) throws {
        let today = try #require(ReleaseCalendarDay(rawValue: "2026-12-02"))
        let current = Episode(id: "88-s4e7", mediaId: "tmdb-88", seasonNumber: 4, episodeNumber: 7)
        let seasons = [Season(id: 4, seasonNumber: 4, name: "Season 4", episodeCount: 8),
                       Season(id: 5, seasonNumber: 5, name: "Season 5", episodeCount: 4)]
        let text = "05x03"
        let find = YAWFPlayerEpisodeGuideFindProjection(text: text, season: 4, seasons: seasons, episodes: nil)
        let width: CGFloat = largest ? 390 : 650
        var actions = 0
        let content = VStack(alignment: .leading, spacing: VPSpace.normal) {
            YAWFPlayerEpisodeGuideContent(seasons: seasons, selectedSeason: 4, find: find, isFinding: true,
                searchText: .constant(text), seasonsFailed: false, episodesFailed: true, current: current, today: today,
                chooseSeason: { _ in actions += 1 }, openFinder: { actions += 1 }, closeFinder: { actions += 1 },
                followFinder: { _ in actions += 1 }, retrySeasons: { actions += 1 },
                retryEpisodes: { actions += 1 }, showEpisode: { _ in actions += 1 })
        }
        .padding(16)
        .frame(width: width, alignment: .leading)
        .background(VPColor.abyss)
        .environment(\.colorScheme, .dark)
        .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        let image = try #require(renderer.uiImage)
        #expect(image.size.width == width && image.size.height > 220 && actions == 0)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_YAWF_GUIDE_RENDER"] {
            try #require(image.pngData()).write(to: URL(fileURLWithPath: output)
                .appendingPathComponent(largest ? "find-recovery-largest.png" : "find-recovery-standard.png"))
        }
    }
    #endif

    @Test func theGuideKeepsItsRootViewportAndPushesAScopedSourcesPage() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/YAWFPlayerNextPanel.swift"),
                                encoding: .utf8)
        #expect(source.contains("NavigationStack(path: Binding(get: { navigation.path }, set: applyNavigationPath))"))
        #expect(source.contains(".navigationDestination(for: YAWFPlayerEpisodeGuideNavigation.SourcesPage.self)"))
        let normal = try #require(source.range(of: "private var episodeRoot: some View"))
        let pushed = try #require(source.range(of: "private func selectedEpisodePage(", range: normal.upperBound..<source.endIndex))
        let rootPage = source[normal.upperBound..<pushed.lowerBound]
        #expect(rootPage.contains("YAWFPlayerEpisodeGuideTabs"))
        #expect(!rootPage.contains("navigation.sourcesPage"))
        #expect(rootPage.contains(".id(navigation.tab)"))
        let back = try #require(source.range(of: "private func applyNavigationPath(", range: pushed.upperBound..<source.endIndex))
        let switchTab = try #require(source.range(of: "private func showTab(", range: back.upperBound..<source.endIndex))
        let sources = source[pushed.upperBound..<back.lowerBound]
        #expect(sources.contains("VPPageShell(title: \"Choose a Version\", subtitle: \"Still playing"))
        #expect(sources.contains("YAWFPlayerEpisodeSourcesHeader(episode: page.episode)"))
        #expect(sources.contains("if navigation.sourcesPage == page { versionContent(for: .episode(page)) }"))
        #expect(source[back.upperBound..<switchTab.lowerBound].contains("resetVersions()"))
    }

    @Test func onlyTheCurrentSeasonCanPushAndBackCreatesAFreshEpisodeOfferScope() throws {
        let today = try #require(ReleaseCalendarDay(rawValue: "2026-12-02"))
        let current = Episode(id: "88-s4e7", mediaId: "tmdb-88", seasonNumber: 4, episodeNumber: 7, airDate: "2025-03-01")
        let released = Episode(id: "88-s5e3", mediaId: "tmdb-88", seasonNumber: 5, episodeNumber: 3, airDate: "2025-03-02")
        let upcoming = Episode(id: "88-s5e4", mediaId: "tmdb-88", seasonNumber: 5, episodeNumber: 4, airDate: "2099-03-01")
        var navigation = YAWFPlayerEpisodeGuideNavigation(tab: .next)
        func select(_ episode: Episode, season: Int, rows: [Episode]) -> Bool {
            navigation.select(episode, in: rows, season: season, current: current, today: today)
        }
        func applyPath(_ path: [YAWFPlayerEpisodeGuideNavigation.SourcesPage]) -> Bool {
            navigation.applySystemPath(path)
        }
        func show(_ tab: YAWFPlayerEpisodeGuideNavigation.Tab) -> Bool { navigation.switchTab(to: tab) }
        #expect(navigation.versions == .next && !navigation.showsGuide)
        #expect(!select(released, season: 5, rows: [released]))
        #expect(show(.guide))
        #expect(navigation.versions == nil && navigation.showsGuide)
        #expect(!select(released, season: 4, rows: [released]))
        #expect(!select(released, season: 5, rows: [upcoming]))
        #expect(!select(upcoming, season: 5, rows: [upcoming]))
        #expect(!select(current, season: 4, rows: [current]))
        #expect(select(released, season: 5, rows: [released, upcoming]))
        let first = try #require(navigation.sourcesPage)
        #expect(navigation.versions == .episode(first) && navigation.path == [first])
        #expect(!show(.next) && !select(released, season: 5, rows: [released]))
        #expect(!applyPath([.init(episode: upcoming)]))
        #expect(navigation.path == [first] && navigation.tab == .guide)
        #expect(applyPath([]))
        #expect(navigation.showsGuide && navigation.versions == nil)
        #expect(!applyPath([first]))
        #expect(select(released, season: 5, rows: [released]))
        let second = try #require(navigation.sourcesPage)
        #expect(second.episode == first.episode && second != first)
        #expect(navigation.versions == .episode(second))
    }

    @Test @MainActor func backingOutOfASelectedEpisodeRetiresAHeldResultWithoutChangingTheGuide() async throws {
        let fixture = WatchlistFixture()
        let client = try await fixture.client()
        let request = try await fixture.startedSeries(using: client)
        let current = try #require(request.playingHistoryEpisode)
        fixture.changeNextFixture("manual-season")
        let seasons = try await client.serverPlayingSeasons(current)
        let rows = try await client.serverPlayingEpisodes(5, current: current)
        let episode = try #require(rows.first)
        let read = try await client.serverPlayingSelection(episode, from: current)
        let guide = YAWFPlayerEpisodeGuideWorkspace()
        await guide.loadSeasons(preferred: 5, ownsGuide: { true }) { seasons }
        await guide.loadEpisodes(5, ownsGuide: { true }) { rows }
        let today = try #require(ReleaseCalendarDay(rawValue: "2026-12-02"))
        var navigation = YAWFPlayerEpisodeGuideNavigation(tab: .guide)
        func show() -> Bool { navigation.select(episode, in: guide.episodes ?? [], season: guide.season, current: current.episode, today: today) }
        func back() -> Bool { navigation.applySystemPath([]) }
        try #require(show())
        let first = try #require(navigation.versions)
        let workspace = YAWFPlayerNextWorkspace()
        let gate = WatchlistReadGate()
        let old = Task {
            await workspace.load(ownsPanel: { navigation.versions == first }) {
                await gate.hold()
                return .next(.noReleasedSuccessor)
            }
        }
        await gate.waitUntilHeld()
        defer { old.cancel() }
        let movedBack = back()
        workspace.retire()
        #expect(movedBack && navigation.showsGuide && guide.season == 5 && guide.episodes == rows)
        let reopened = show()
        #expect(reopened && first != navigation.versions)
        let currentRoute = navigation.versions
        await workspace.load(ownsPanel: { navigation.versions == currentRoute }) { .next(read) }
        await gate.release()
        await old.value
        #expect(workspace.read?.choices.count == 1)
        #expect(fixture.writes.count == 1)
    }

    #if os(visionOS)
    @Test(arguments: [false, true])
    @MainActor
    func selectedEpisodeHeaderKeepsTheDestinationApartFromTheStillPlayingEpisode(largest: Bool) throws {
        let episode = Episode(id: "88-s5e3", mediaId: "tmdb-88", seasonNumber: 5, episodeNumber: 3,
            title: "A Signal Across the Water", airDate: "2025-03-02")
        let width: CGFloat = largest ? 390 : 620
        var selections = 0
        let view = VStack(alignment: .leading, spacing: VPSpace.normal) {
            VPPageHeading(title: "Choose a Version", subtitle: "Still playing · S04E07")
            YAWFPlayerEpisodeSourcesHeader(episode: episode)
        }
        .padding(16)
        .frame(width: width)
        .background(VPColor.abyss)
        .environment(\.colorScheme, .dark)
        .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.uiImage)
        #expect(image.size.width == width && image.size.height > 100)

        let tabs = YAWFPlayerEpisodeGuideTabs(tab: .next) { _ in selections += 1 }
            .padding(16)
            .frame(width: width)
            .background(VPColor.abyss)
            .environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
        let tabsRenderer = ImageRenderer(content: tabs)
        tabsRenderer.scale = 2
        let toolbar = try #require(tabsRenderer.uiImage)
        #expect(toolbar.size.width == width && toolbar.size.height >= 92 && selections == 0)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_YAWF_GUIDE_RENDER"] {
            let suffix = largest ? "largest" : "standard"
            let directory = URL(fileURLWithPath: output)
            try #require(image.pngData()).write(to: directory.appendingPathComponent("selected-episode-\(suffix).png"))
            try #require(toolbar.pngData()).write(to: directory.appendingPathComponent("guide-tabs-\(suffix).png"))
        }
    }
    #endif

    @Test @MainActor func aRetiredGuideOfferCannotChooseASourceInAReplacementOfferWithTheSameRows() async throws {
        let fixture = WatchlistFixture()
        let client = try await fixture.client()
        let request = try await fixture.startedSeries(using: client)
        let current = try #require(request.playingHistoryEpisode)
        fixture.changeNextFixture("manual-season")
        let episodes = try await client.serverPlayingEpisodes(5, current: current)
        let episode = try #require(episodes.first)
        let read = try await client.serverPlayingSelection(episode, from: current)
        let workspace = YAWFPlayerNextWorkspace()
        await workspace.load(ownsPanel: { true }) { .next(read) }
        let choice = try #require(workspace.read?.choices.first)
        let first = try #require(workspace.offerID)
        #expect(workspace.accepts(choice, offerID: first))
        workspace.retire()
        await workspace.load(ownsPanel: { true }) { .next(read) }
        let refreshed = try #require(workspace.offerID)
        #expect(refreshed != first && workspace.accepts(choice, offerID: refreshed))
        #expect(!workspace.accepts(choice, offerID: first))
        await workspace.open(choice, offerID: first, ownsPanel: { true }) { _, _, _ in
            Issue.record("The old source button cannot resolve the replacement page's ready file.")
        }
        var advances = 0
        await workspace.open(choice, offerID: refreshed, ownsPanel: { true }) { _, _, ownsChoice in
            #expect(ownsChoice())
            advances += 1
        }
        #expect(advances == 1 && fixture.writes.count == 1)
    }

    @Test @MainActor func closingPlayerNextRetiresAReadyChoiceWithoutTouchingTheReplacementPanel() async throws {
        let fixture = WatchlistFixture()
        let client = try await fixture.client()
        let request = try await fixture.startedSeries(using: client)
        let current = try #require(request.playingHistoryEpisode)
        fixture.changeNextFixture("same-season")
        let read = try await client.serverPlayingNext(after: current)
        let workspace = YAWFPlayerNextWorkspace()
        await workspace.load(ownsPanel: { true }) { .next(read) }
        let choice = try #require(workspace.read?.choices.first)
        let offerID = try #require(workspace.offerID)
        let gate = WatchlistReadGate()
        let task = Task {
            await workspace.open(choice, offerID: offerID, ownsPanel: { true }) { _, _, ownsChoice in
                await gate.hold()
                #expect(!ownsChoice())
                throw PlayerEpisodeContinuationError.sourceUnavailableInExpandedView
            }
        }
        await gate.waitUntilHeld()
        #expect(workspace.isOpening)
        await workspace.open(choice, offerID: offerID, ownsPanel: { true }) { _, _, _ in
            Issue.record("A duplicate row tap must not resolve a second link.")
        }
        workspace.retire()
        await workspace.load(ownsPanel: { true }) { .next(.noReleasedSuccessor) }
        await gate.release()
        await task.value
        guard case .next(.noReleasedSuccessor)? = workspace.read else { Issue.record("Lost replacement read"); return }
        #expect(workspace.message == nil && !workspace.isOpening)
    }

    @Test(arguments: ["saved", "legacy", "changed-at-read", "changed-at-write", "guest-cycle", "rebound-title", "bad-ack"])
    func savingAFirstPlayNeverFallsBackToAnUnconditionalWrite(kind: String) async throws {
        let fixture = WatchlistFixture()
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        let client = try await fixture.client(using: database)
        let active = try await fixture.startedSeries(using: client)
        let current = try #require(active.playingHistoryEpisode)
        #expect(active.serverFirstPlay(for: active.stream, episodeID: active.episodeId) == nil)
        fixture.changeNextFixture("same-season")
        guard case .sources(let offer) = try await client.serverPlayingNext(after: current) else {
            Issue.record("Expected an unstarted next episode"); return
        }
        let receipt = try await client.resolveServerPlayingNext(#require(offer.choices.first), offer: offer, from: current)
        let next = try #require(receipt.replacing(active))
        let episode = try #require(next.serverFirstPlay(for: next.stream, episodeID: next.episodeId))
        #expect(next.serverFirstPlay(for: active.stream, episodeID: active.episodeId) == nil)
        #expect(next.serverFirstPlay(for: next.stream, episodeID: "88-s4e9") == nil)
        let restored = try JSONDecoder().decode(PlayerSessionRequest.self, from: JSONEncoder().encode(next))
        #expect(restored.serverFirstPlay(for: next.stream, episodeID: next.episodeId) == nil)
        #expect(YAWFHistoryProgressSample(position: 0.5, duration: 1_800, startingAt: 0) == nil)
        #expect(!fixture.readPaths.contains { $0.hasSuffix("/conditional-start") })

        fixture.useFirstSave(kind)
        if kind == "guest-cycle" {
            let settings = SettingsManager(database: database, secretStore: TestSecretStore())
            try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: true)
            try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: false)
        }
        let sample = try #require(YAWFHistoryProgressSample(position: 37, duration: 1_800, startingAt: 0))
        if kind == "rebound-title" {
            await #expect(throws: YAWFHistoryResumeError.checkpointChanged) {
                try await client.saveFirstHistoryProgress(sample, episode: episode)
            }
        } else if kind == "bad-ack" {
            await #expect(throws: YAWFStreamError.invalidResponse) {
                try await client.saveFirstHistoryProgress(sample, episode: episode)
            }
        } else {
            let expected: YAWFHistoryProgressFeedback = switch kind {
            case "saved": .saved
            case "legacy": .firstPlayUnavailable
            case "guest-cycle": .trackingDisabled
            default: .conflict
            }
            #expect(try await client.saveFirstHistoryProgress(sample, episode: episode) == expected)
        }
        let startPath = "/yawf/api/history/tt8088888/conditional-start"
        let expectedWrite = ["saved", "changed-at-write", "bad-ack"].contains(kind) ? [startPath] : []
        #expect(fixture.writes.map { $0.url?.path } == Array(repeating: "/yawf/api/streams/resolve-ready", count: 2) + expectedWrite)
        #expect(fixture.readPaths.filter { $0 == startPath }.count == (kind == "guest-cycle" ? 0 : 1))
        if kind == "saved" {
            guard case .saved(let bookmark) = try await client.serverTitleResume(WatchlistFixture.resumeSeries) else {
                Issue.record("First play did not become the latest episode"); return
            }
            #expect(bookmark.entry.id == .init(media: "tmdb-88", episode: "88-s4e8"))
            #expect(bookmark.entry.position == 37)
            let sources = try await client.historyResumeSources(scoped: bookmark)
            let cold = try await client.resolveHistoryResume(#require(sources.choices.first), selection: sources)
            #expect(cold.serverResume(for: cold.stream, episodeID: "88-s4e8") == 37)
            #expect(cold.serverFirstPlay(for: cold.stream, episodeID: cold.episodeId) == nil)
        }
    }

    @Test(arguments: [false, true])
    func firstPlayKeepsItsExactEpisodeAfterReadyLinkRenewal(enteredGuestMode: Bool) async throws {
        let fixture = WatchlistFixture()
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        let client = try await fixture.client(using: database)
        let active = try await fixture.startedSeries(using: client)
        let current = try #require(active.playingHistoryEpisode)
        fixture.changeNextFixture("same-season")
        fixture.useReadyVersions("renew-unstarted-initial")
        guard case .sources(let offer) = try await client.serverPlayingNext(after: current) else {
            Issue.record("Expected an unstarted successor"); return
        }
        let grant = try await client.resolveServerPlayingNext(#require(offer.choices.first), offer: offer, from: current)
        let next = try #require(grant.replacing(active))
        let stale = next.stream
        let episodeID = try #require(next.episodeId)
        let origin = try #require(next.serverFirstPlay(for: stale, episodeID: episodeID))
        let link = try #require(next.renewableHistoryLink(for: stale, episodeID: episodeID))
        guard case .renewReadyLink(let context)? = PlayerStreamLinkRecovery.readyLinkPlan(for: stale, priorAttempts: 0) else {
            Issue.record("Expected a same-file renewal"); return
        }
        fixture.useReadyVersions("renew-unstarted")
        let stream = try await client.renewHistoryPlaybackLink(link, from: stale, context: context)
        let replacement = try #require(next.adoptingRenewedHistoryStream(stream, replacing: stale, episodeID: episodeID))
        let verifiedEpisode = try #require(replacement.serverFirstPlay(for: stream, episodeID: episodeID))
        #expect(verifiedEpisode == origin && replacement.id == next.id)
        #expect(replacement.serverProgressStart(for: stream, episodeID: episodeID) == 0)
        #expect(replacement.serverFirstPlay(for: stale, episodeID: episodeID) == nil)
        #expect(replacement.serverFirstPlay(for: stream, episodeID: "88-s4e9") == nil)
        #expect(replacement.renewableHistoryLink(for: stream, episodeID: episodeID) == nil)
        let restored = try JSONDecoder().decode(PlayerSessionRequest.self, from: JSONEncoder().encode(replacement))
        #expect(restored.serverFirstPlay(for: stream, episodeID: episodeID) == nil)
        fixture.useFirstSave("saved")
        if enteredGuestMode {
            let settings = SettingsManager(database: database, secretStore: TestSecretStore())
            try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        }
        let sample = try #require(YAWFHistoryProgressSample(position: 37, duration: 1_800, startingAt: 0))
        let outcome = try await client.saveFirstHistoryProgress(sample, episode: verifiedEpisode)
        #expect(outcome == (enteredGuestMode ? .trackingDisabled : .saved))
        let firstPlay = enteredGuestMode ? [] : ["/yawf/api/history/tt8088888/conditional-start"]
        #expect(fixture.writes.map { $0.url?.path } == Array(repeating: "/yawf/api/streams/resolve-ready", count: 3) + firstPlay)
    }

    @Test func dataSaverFindsAReadyVersionBeyondTheOrdinaryCap() async throws {
        let fixture = WatchlistFixture()
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        let client = try await fixture.client(using: database)
        let active = try await fixture.startedSeries(using: client)
        let current = try #require(active.playingHistoryEpisode)
        fixture.changeNextFixture("same-season")
        fixture.useReadyVersions("bulk")
        let settings = SettingsManager(database: database, secretStore: TestSecretStore())
        var filters = SourceFilterOptions.default
        filters.dataSaverEnabled = true
        try await settings.saveSourceFilterOptions(filters)
        guard case .sources(let offer) = try await client.serverPlayingNext(after: current) else {
            Issue.record("Expected the matching ready version"); return
        }
        let source = try #require(offer.choices.first)
        #expect(offer.choices.count == 1 && source.quality == .hd720p)
        #expect(offer.versions.hiddenByFilters == 45)
        #expect(offer.versions.filterMessage == "45 ready versions are hidden by your Playback filters.")
        let advance = try await client.resolveServerPlayingNext(source, offer: offer, from: current)
        #expect(advance.request.stream.quality == .hd720p)
        #expect(advance.replacing(active)?.episodeId == "88-s4e8")
        #expect(fixture.writes.map { $0.url?.path } == Array(repeating: "/yawf/api/streams/resolve-ready", count: 2))
    }

    @Test(arguments: ["zero", "resume"])
    func nativeEpisodeRevalidationUsesTheExistingGrantAndRejectsANewerPosition(start: String) async throws {
        let fixture = WatchlistFixture()
        let client = try await fixture.client()
        let active = try await fixture.startedSeries(using: client)
        let current = try #require(active.playingHistoryEpisode)
        fixture.changeNextFixture("same-season")
        if start == "resume" { fixture.addNextHistory(seconds: 425) }
        let next = try await client.serverPlayingNext(after: current)
        let grant: YAWFHistoryEpisodeAdvance
        switch next {
        case .sources(let offer):
            #expect(start == "zero")
            grant = try await client.resolveServerPlayingNext(#require(offer.choices.first), offer: offer, from: current)
        case .resume(let saved):
            #expect(start == "resume")
            let selection = try await client.historyResumeSources(scoped: saved)
            grant = try await client.resolveSavedServerPlayingNext(#require(selection.choices.first), selection: selection, from: current)
        default:
            Issue.record("Expected a ready native episode handoff"); return
        }
        try await client.confirmServerPlayingAdvance(grant)
        #expect(grant.request.serverResume(for: grant.request.stream, episodeID: "88-s4e8") == (start == "resume" ? 425 : nil))
        fixture.setHistory([
            WatchlistFixture.checkpoint("tt8088888", episode: "88-s4e7", seconds: 216, minute: 22),
            WatchlistFixture.checkpoint("tt8088888", episode: "88-s4e8", seconds: 527, minute: 27)
        ])
        await #expect(throws: YAWFHistoryResumeError.checkpointChanged) {
            try await client.confirmServerPlayingAdvance(grant)
        }
        #expect(active.serverResume(for: active.stream, episodeID: "88-s4e7") == 216)
        #expect(fixture.writes.map { $0.url?.path } == Array(repeating: "/yawf/api/streams/resolve-ready", count: 2))
    }

    @Test(arguments: ["watch", "bookmark-changed", "profile-changed", "save-conflict"])
    func explicitNextRestartPreservesTheBookmarkUntilRealProgress(mode: String) async throws {
        let fixture = WatchlistFixture()
        let client = try await fixture.client()
        let active = try await fixture.startedSeries(using: client)
        let current = try #require(active.playingHistoryEpisode)
        fixture.changeNextFixture("same-season")
        fixture.addNextHistory(seconds: 425)
        guard case .resume(let saved) = try await client.serverPlayingNext(after: current) else {
            Issue.record("Expected S4E8’s existing bookmark"); return
        }
        let selection = try await client.historyResumeSources(scoped: saved)
        let source = try #require(selection.choices.first)
        let grant = try await client.resolveSavedServerPlayingNext(source, selection: selection, from: current, start: .startOver)
        let playback = try #require(grant.replacing(active))
        let checkpoint = try #require(playback.serverProgressCheckpoint)
        let episode = try #require(playback.episodeId)
        #expect(playback.id == active.id && episode == "88-s4e8")
        #expect(playback.serverResume(for: playback.stream, episodeID: episode) == nil)
        #expect(playback.serverFirstPlay(for: playback.stream, episodeID: episode) == nil)
        #expect(playback.serverProgressStart(for: playback.stream, episodeID: episode) == 0)
        #expect(playback.serverProgressStart(for: playback.stream, episodeID: "88-s4e7") == nil)
        #expect(playback.serverProgressStart(for: active.stream, episodeID: episode) == nil)
        let restored = try JSONDecoder().decode(PlayerSessionRequest.self, from: JSONEncoder().encode(playback))
        #expect(restored.serverProgressStart(for: playback.stream, episodeID: episode) == nil)
        #expect(restored.serverProgressCheckpoint == nil)
        #expect(fixture.writes.map { $0.url?.path } == Array(repeating: "/yawf/api/streams/resolve-ready", count: 2))
        switch mode {
        case "bookmark-changed":
            fixture.setHistory(Self.newerRestartBookmark)
            await #expect(throws: YAWFHistoryResumeError.checkpointChanged) {
                try await client.confirmServerPlayingAdvance(grant)
            }
        case "profile-changed":
            fixture.changeProfile(copyRows: true)
            await #expect(throws: YAWFCatalogError.connectionChanged) {
                try await client.confirmServerPlayingAdvance(grant)
            }
        default:
            try await client.confirmServerPlayingAdvance(grant)
            guard case .resume(let unchanged) = try await client.serverPlayingNext(after: current) else {
                Issue.record("Resolving Start Over must not change the server row"); return
            }
            #expect(unchanged.entry.position == 425)
            let initial = try #require(playback.serverProgressStart(for: playback.stream, episodeID: episode))
            #expect(YAWFHistoryProgressSample(position: 0, duration: 1_800, startingAt: initial) == nil)
            #expect(fixture.writes.allSatisfy { $0.httpMethod == "POST" })
            if mode == "save-conflict" { fixture.setHistory(Self.newerRestartBookmark) }
            let viewed = try #require(YAWFHistoryProgressSample(position: 37, duration: 1_800, startingAt: initial))
            let result = try await client.saveHistoryProgress(viewed, checkpoint: checkpoint)
            #expect(result == (mode == "save-conflict" ? .conflict : .saved))
            guard case .resume(let observed) = try await client.serverPlayingNext(after: current) else {
                Issue.record("Expected an authoritative bookmark after viewing"); return
            }
            #expect(observed.entry.position == (mode == "save-conflict" ? 527 : 37))
            #expect(fixture.writes.map { $0.url?.path } == [
                "/yawf/api/streams/resolve-ready", "/yawf/api/streams/resolve-ready",
                "/yawf/api/history/tt8088888/conditional-progress"
            ])
        }
        #expect(active.serverResume(for: active.stream, episodeID: "88-s4e7") == 216)
    }

    private static var newerRestartBookmark: [[String: Any]] {
        [WatchlistFixture.checkpoint("tt8088888", episode: "88-s4e7", seconds: 216, minute: 22),
         WatchlistFixture.checkpoint("tt8088888", episode: "88-s4e8", seconds: 527, minute: 27)]
    }

    @Test(arguments: ["library", "title", "title-stale", "library-profile-change"])
    func savedTitleOffersAnExplicitBeginningWithoutReplacingItsBookmark(path: String) async throws {
        let fixture = WatchlistFixture()
        let client = try await fixture.client()
        let episode = "88-s4e7"
        fixture.setHistory([WatchlistFixture.checkpoint("tt8088888", episode: episode, seconds: 216, minute: 22)])
        let selection: YAWFHistoryResumeSources
        if path.hasPrefix("library") {
            let history = try await client.viewingHistory()
            let row = try #require(history.entries.first(where: { $0.id.episode == episode }))
            selection = try await client.historyResumeSources(entry: row, authority: history.authority)
        } else {
            guard case .saved(let result) = try await client.serverTitleResume(WatchlistFixture.resumeSeries) else {
                Issue.record("Expected the catalog-verified episode bookmark"); return
            }
            selection = try await client.historyResumeSources(scoped: result)
        }
        let choice = try #require(selection.choices.first)
        #expect(selection.entry.position == 216)
        switch path {
        case "title-stale":
            fixture.setHistory([WatchlistFixture.checkpoint("tt8088888", episode: episode, seconds: 380, minute: 24)])
            await #expect(throws: YAWFHistoryResumeError.checkpointChanged) {
                try await client.resolveHistoryResume(choice, selection: selection, start: .startOver)
            }
            #expect(fixture.writes.isEmpty)
        case "library-profile-change":
            fixture.changeProfile(copyRows: true)
            await #expect(throws: YAWFCatalogError.connectionChanged) {
                try await client.resolveHistoryResume(choice, selection: selection, start: .startOver)
            }
            #expect(fixture.writes.isEmpty)
        default:
            let restart = try await client.resolveHistoryResume(choice, selection: selection, start: .startOver)
            #expect(restart.episodeId == episode && restart.playbackScope == .serverHistory)
            #expect(restart.serverResume(for: restart.stream, episodeID: episode) == nil)
            #expect(restart.serverProgressStart(for: restart.stream, episodeID: episode) == 0)
            #expect(restart.serverFirstPlay(for: restart.stream, episodeID: episode) == nil)
            let saved = try await client.viewingHistory()
            #expect(saved.entries.first(where: { $0.id.episode == episode })?.position == 216)
            let resumed = try await client.resolveHistoryResume(choice, selection: selection)
            #expect(resumed.serverResume(for: resumed.stream, episodeID: episode) == 216)
            #expect(resumed.serverProgressCheckpoint == restart.serverProgressCheckpoint)
            #expect(fixture.writes.map { $0.url?.path } == Array(repeating: "/yawf/api/streams/resolve-ready", count: 2))
        }
    }

    @Test(arguments: ["next-stale", "next-actual-quality", "resume-stale", "resume-actual-size"])
    func serverHistoryHonorsNewLimitsAndChecksTheGrantedFile(kind: String) async throws {
        let fixture = WatchlistFixture()
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        let client = try await fixture.client(using: database)
        let active = try await fixture.startedSeries(using: client)
        let current = try #require(active.playingHistoryEpisode)
        fixture.changeNextFixture("same-season")
        fixture.useReadyVersions(kind)
        let settings = SettingsManager(database: database, secretStore: TestSecretStore())
        var filters = SourceFilterOptions.default
        filters.dataSaverEnabled = true
        let stale = kind.hasSuffix("stale")
        if !stale { try await settings.saveSourceFilterOptions(filters) }
        if kind.hasPrefix("next") {
            guard case .sources(let offer) = try await client.serverPlayingNext(after: current) else {
                Issue.record("Expected sources for S4E8"); return
            }
            let source = try #require(offer.choices.first)
            if stale { try await settings.saveSourceFilterOptions(filters) }
            await #expect(throws: SourceFilterError.self) {
                try await client.resolveServerPlayingNext(source, offer: offer, from: current)
            }
            if stale {
                guard case .sources(let refreshed) = try await client.serverPlayingNext(after: current) else {
                    Issue.record("Expected an explanation for excluded versions"); return
                }
                #expect(refreshed.episode == offer.episode && refreshed.choices.isEmpty)
                #expect(refreshed.versions.hiddenByFilters == 1)
            }
        } else {
            fixture.addNextHistory(seconds: 425)
            guard case .resume(let saved) = try await client.serverPlayingNext(after: current) else {
                Issue.record("Expected saved S4E8 position"); return
            }
            let selection = try await client.historyResumeSources(scoped: saved)
            let source = try #require(selection.choices.first)
            if stale { try await settings.saveSourceFilterOptions(filters) }
            await #expect(throws: SourceFilterError.self) {
                try await client.resolveSavedServerPlayingNext(source, selection: selection, from: current)
            }
            #expect(selection.entry.position == 425)
        }
        #expect(active.serverResume(for: active.stream, episodeID: "88-s4e7") == 216)
        #expect(fixture.writes.map { $0.url?.path } ==
            Array(repeating: "/yawf/api/streams/resolve-ready", count: stale ? 1 : 2))
    }

    @Test(arguments: ["after-read", "before-remove", "wrong-catalog-title", "row-replaced", "restricted"])
    func staleOrUnverifiedScopeNeverSendsAMutation(change: String) async throws {
        let fixture = WatchlistFixture(switchOnNextList: change == "after-read",
            wrongCatalogType: change == "wrong-catalog-title", restricted: change == "restricted")
        let client = try await fixture.client()
        if change == "after-read" {
            await #expect(throws: YAWFWatchlistError.changed) { try await client.serverWatchlist() }
        } else {
            let list = try await client.serverWatchlist()
            if change == "before-remove" { fixture.changeProfile() }
            if change == "row-replaced" { fixture.changeFirstDate() }
            if change == "wrong-catalog-title" {
                await #expect(throws: YAWFWatchlistError.unsupportedTitle) {
                    try await client.editServerWatchlist(.add(WatchlistFixture.selected), from: list)
                }
            } else {
                let row = try #require(list.entries.first)
                await #expect(throws: YAWFWatchlistError.changed) {
                    try await client.editServerWatchlist(.remove(row), from: list)
                }
            }
        }
        #expect(fixture.writes.isEmpty)
    }

    @Test func acknowledgingAnUnappliedWriteIsNotReportedAsSuccessOrReplayed() async throws {
        let fixture = WatchlistFixture(ignoreWrites: true)
        let client = try await fixture.client()
        let list = try await client.serverWatchlist()
        await #expect(throws: YAWFWatchlistError.unconfirmed) {
            try await client.editServerWatchlist(.add(WatchlistFixture.selected), from: list)
        }
        #expect(fixture.writes.count == 1)
        #expect(try await client.serverWatchlist() == list)
    }

    @Test func aMismatchedStoredPreviewNeverOffersAnotherTitle() async throws {
        let fixture = WatchlistFixture(mismatchedPreview: true)
        let client = try await fixture.client()
        let list = try await client.serverWatchlist()
        #expect(list.entries.first?.preview == nil)
        #expect(list.entries.first?.canRemove == true)
        #expect(fixture.writes.isEmpty)
        var inconsistent = WatchlistFixture.selected
        inconsistent.tmdbId = 999
        #expect(YAWFWatchlist.catalogID(inconsistent) == nil)
        inconsistent.tmdbId = 301
        inconsistent.episodeId = "S01E01"
        #expect(YAWFWatchlist.catalogID(inconsistent) == nil)
    }

    @Test func detailsVerifiesThisTitleThenSavesAndRemovesTheSameServerEntry() async throws {
        let fixture = WatchlistFixture()
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        let client = try await fixture.client(using: database)
        try await database.saveMediaItem(MediaItem(id: WatchlistFixture.selected.id, type: .movie,
                                                  title: WatchlistFixture.selected.title))
        try await database.addToLibraryIfMissing(mediaId: WatchlistFixture.selected.id, listType: .watchlist)
        let localList = try await database.fetchLibraryEntries(listType: .watchlist)
        #expect(localList.map(\.mediaId) == [WatchlistFixture.selected.id])
        let target = try await client.serverWatchlistTitle(WatchlistFixture.selected)
        #expect(target.title.id == "tt1731108" && target.title.title == "City Lights")
        #expect(target.list.identity.displayName == "Evening")
        #expect(target.membership == .notSaved && fixture.writes.isEmpty)
        let saved = try await client.editServerWatchlistTitle(target)
        guard case .saved(let row) = saved.membership else {
            Issue.record("The confirmed server row did not mark this title as saved.")
            return
        }
        #expect(row.id == target.title.id && row.preview?.tmdbId == 301)
        #expect(fixture.writes.map(\.httpMethod) == ["PUT"])
        let removed = try await client.editServerWatchlistTitle(saved)
        #expect(removed.membership == .notSaved && removed.list == target.list)
        #expect(fixture.writes.map(\.httpMethod) == ["PUT", "DELETE"])
        #expect(try await database.fetchLibraryEntries(listType: .watchlist) == localList)
        fixture.changeProfile()
        let other = try await client.serverWatchlistTitle(WatchlistFixture.selected)
        #expect(other.list.entries.map(\.title) == ["Other Profile Title"])
        #expect(other.membership == .notSaved)
    }

    @Test(arguments: ["profile", "catalog", "already-saved"])
    func detailsRejectsAChangedReviewWithoutSendingTheOldEdit(_ change: String) async throws {
        let fixture = WatchlistFixture()
        let client = try await fixture.client()
        let target = try await client.serverWatchlistTitle(WatchlistFixture.selected)
        if change == "profile" { fixture.changeProfile() }
        if change == "catalog" { fixture.changeCatalogID("tt1877555") }
        if change == "already-saved" { fixture.appendCityLights(id: "tt1731108", type: .movie) }
        await #expect(throws: YAWFWatchlistError.changed) { try await client.editServerWatchlistTitle(target) }
        #expect(fixture.writes.isEmpty)
    }

    @Test func detailsDistinguishesAConflictingAliasARestrictedProfileAndASeriesWithTheSameNumber() async throws {
        let fixture = WatchlistFixture()
        fixture.appendCityLights(id: "tt1183244", type: .series)
        let client = try await fixture.client()
        let movie = try await client.serverWatchlistTitle(WatchlistFixture.selected)
        #expect(movie.membership == .notSaved)
        fixture.appendCityLights(id: "tt1183245", type: .movie)
        let unresolved = try await client.serverWatchlistTitle(WatchlistFixture.selected)
        #expect(unresolved.membership == .unverified && unresolved.edit == nil)
        await #expect(throws: YAWFWatchlistError.changed) { try await client.editServerWatchlistTitle(unresolved) }
        #expect(fixture.writes.isEmpty)

        let restricted = WatchlistFixture(restricted: true)
        let restrictedClient = try await restricted.client()
        let readOnly = try await restrictedClient.serverWatchlistTitle(WatchlistFixture.selected)
        #expect(!readOnly.list.canEdit && readOnly.membership == .notSaved && readOnly.edit == nil)
        await #expect(throws: YAWFWatchlistError.changed) { try await restrictedClient.editServerWatchlistTitle(readOnly) }
        #expect(restricted.writes.isEmpty)
    }

    @Test @MainActor func editorDiscardsHeldEffectsAndDoesNotReplayAnUnconfirmedWrite() async throws {
        let fixture = WatchlistFixture(ignoreWrites: true)
        let client = try await fixture.client()
        let target = try await client.serverWatchlistTitle(WatchlistFixture.selected)
        let editor = DetailYAWFWatchlistEditor()
        let gate = WatchlistReadGate()
        let retired = Task {
            await editor.load { await gate.hold(); return target }
        }
        await gate.waitUntilHeld()
        editor.retire()
        fixture.changeProfile()
        let replacement = try await client.serverWatchlistTitle(WatchlistFixture.selected)
        await editor.load { replacement }
        await gate.release()
        await retired.value
        #expect(editor.phase == .ready(replacement))
        await editor.commit(target) {
            Issue.record("A retired review must not start a write.")
            return target
        }
        #expect(fixture.writes.isEmpty)

        await editor.commit(replacement) { try await client.editServerWatchlistTitle(replacement) }
        #expect(editor.phase == .failed(YAWFWatchlistError.unconfirmed.localizedDescription))
        await editor.commit(replacement) {
            Issue.record("An unconfirmed mutation must not be replayed.")
            return replacement
        }
        #expect(fixture.writes.count == 1)
        await editor.load { try await client.serverWatchlistTitle(WatchlistFixture.selected) }
        #expect(editor.phase == .ready(replacement))
    }
}

private actor WatchlistReadGate {
    private var reader: CheckedContinuation<Void, Never>?
    private var waiter: CheckedContinuation<Void, Never>?

    func hold() async {
        await withCheckedContinuation { reader = $0; waiter?.resume(); waiter = nil }
    }

    func waitUntilHeld() async {
        if reader == nil { await withCheckedContinuation { waiter = $0 } }
    }

    func release() { reader?.resume(); reader = nil }
}

private final class WatchlistHistoryHold: @unchecked Sendable {
    private let lock = NSLock()
    private var isStarted = false
    let release = DispatchSemaphore(value: 0)
    var started: Bool { lock.withLock { isStarted } }

    func waitForRelease() {
        lock.withLock { isStarted = true }
        _ = release.wait(timeout: .now() + 8)
    }
}

final class WatchlistFixture: @unchecked Sendable {
    static let selected = MediaPreview(id: "movie-tmdb-301", type: .movie, title: "Local City Lights", tmdbId: 301)
    static let resumeSeries = MediaPreview(id: "series-tmdb-88", type: .series, title: "Northern Passage", tmdbId: 88)
    private let lock = NSLock()
    private var profile = "fixture_first"
    private var requests: [URLRequest] = []
    private var saved: [String: [[String: Any]]]
    private var switchOnNextList: Bool
    private let wrongCatalogType: Bool
    private var restricted: Bool
    private let ignoreWrites: Bool
    private let onHistoryRead: (@Sendable () -> Void)?
    private var historyRows: [[String: Any]] = []
    private var historyUnavailable = false
    private var changeAfterHistory: String?
    private var catalogID = "tt1731108"
    private var resumeCatalogID = "tt8088888"
    private var nextFixture: String?
    private var firstSaveFixture: String?
    private var readyVersionsFixture: String?
    private var lastWatchedSeasonReadChange: String?
    var writes: [URLRequest] { lock.withLock { requests.filter { $0.httpMethod != "GET" } } }
    var readPaths: [String] { lock.withLock { requests.filter { $0.httpMethod == "GET" }.compactMap { $0.url?.path } } }

    init(switchOnNextList: Bool = false, wrongCatalogType: Bool = false, restricted: Bool = false,
         ignoreWrites: Bool = false, mismatchedPreview: Bool = false, onHistoryRead: (@Sendable () -> Void)? = nil) {
        self.switchOnNextList = switchOnNextList
        self.wrongCatalogType = wrongCatalogType
        self.restricted = restricted
        self.ignoreWrites = ignoreWrites
        self.onHistoryRead = onHistoryRead
        saved = [
            "fixture_first": [["mediaId": "tt0901234", "addedAt": "2026-11-20T00:00:00Z",
                "preview": ["id": mismatchedPreview ? "tt4512333" : "tt0901234", "title": "Night Shift",
                            "type": "series", "year": 2025, "tmdbId": 209]]],
            "fixture_second": [["mediaId": "tt0801234", "addedAt": "2026-11-25T00:00:00Z",
                "preview": ["id": "tt0801234", "title": "Other Profile Title", "type": "movie", "year": 2024, "tmdbId": 105]]]
        ]
    }

    func changeProfile(copyRows: Bool = false) {
        lock.withLock {
            if copyRows { saved["fixture_second"] = saved[profile] }
            profile = "fixture_second"
        }
    }
    func restrictActiveProfile() { lock.withLock { restricted = true } }
    func allowActiveProfile() { lock.withLock { restricted = false } }
    func changeFirstDate() { lock.withLock { saved["fixture_first"]?[0]["addedAt"] = "2026-11-26T00:00:00Z" } }
    func changeCatalogID(_ id: String) { lock.withLock { catalogID = id } }
    func changeResumeCatalogID(_ id: String) { lock.withLock { resumeCatalogID = id } }
    func changeNextFixture(_ kind: String) { lock.withLock { nextFixture = kind } }
    func changeAfterLastWatchedSeasonRead(_ kind: String) { lock.withLock { lastWatchedSeasonReadChange = kind } }
    func useFirstSave(_ kind: String) { lock.withLock { firstSaveFixture = kind } }
    func useReadyVersions(_ kind: String) { lock.withLock { readyVersionsFixture = kind } }

    func seedNext(_ kind: String) {
        lock.withLock {
            nextFixture = kind
            historyRows = [Self.checkpoint("tt8088888", episode: "88-s4e7", seconds: 1_800, minute: 22, completed: true)]
            switch kind {
            case "partway":
                historyRows.append(Self.checkpoint("series-tmdb-88", episode: "88-s4e8", seconds: 425, minute: 20))
            case "already-watched":
                historyRows.append(Self.checkpoint("tmdb-88", episode: "88-s4e8", seconds: 1_800, minute: 20, completed: true))
            case "conflict":
                historyRows.append(Self.checkpoint("tmdb-88", episode: "88-s4e8", seconds: 415, minute: 20))
                historyRows.append(Self.checkpoint("tt8088888", episode: "88-s4e8", seconds: 425, minute: 20))
            default: break
            }
        }
    }

    func addNextHistory(seconds: Double) {
        lock.withLock { historyRows.append(Self.checkpoint("tt8088888", episode: "88-s4e8", seconds: seconds, minute: 23)) }
    }

    func finishedSeries(using client: YAWFStreamClient) async throws -> YAWFExactSearchResume {
        let result = try await client.serverTitleResume(Self.resumeSeries)
        if case .watchedEpisode(let completion) = result { return completion }
        Issue.record("Expected an exact completed episode")
        throw WatchlistFixtureError.notFinished
    }

    func startedSeries(using client: YAWFStreamClient) async throws -> PlayerSessionRequest {
        setHistory([Self.checkpoint("tt8088888", episode: "88-s4e7", seconds: 216, minute: 22)])
        guard case .saved(let saved) = try await client.serverTitleResume(Self.resumeSeries) else {
            Issue.record("Expected the current episode’s unfinished position")
            throw WatchlistFixtureError.notFinished
        }
        let selection = try await client.historyResumeSources(scoped: saved)
        return try await client.resolveHistoryResume(#require(selection.choices.first), selection: selection)
    }

    private enum WatchlistFixtureError: Error { case notFinished }

    func appendTitle(id: String, title: String, type: MediaType = .movie, year: Int = 2024) {
        lock.withLock {
            saved[profile, default: []].append(["mediaId": id, "addedAt": "2026-11-28T00:00:00Z",
                "preview": ["id": id, "title": title, "type": type.rawValue, "year": year]])
        }
    }

    static func checkpoint(_ media: String, episode: String? = nil, seconds: Double, minute: Int,
                           completed: Bool = false) -> [String: Any] {
        ["mediaId": media, "episodeId": episode as Any? ?? NSNull(), "progressSeconds": seconds,
         "durationSeconds": 1_800, "completed": completed,
         "lastWatched": "2026-11-28T12:\(minute):00Z",
         "preview": ["title": episode == nil ? "Same Number, Different Film" : "Northern Passage",
                     "type": episode == nil ? "movie" : "series"]]
    }

    func setHistory(_ rows: [[String: Any]]) { lock.withLock { historyRows = rows } }
    func setHistoryUnavailable(_ unavailable: Bool) { lock.withLock { historyUnavailable = unavailable } }
    func changeAfterNextHistory(_ scenario: String) { lock.withLock { changeAfterHistory = scenario } }

    func removeFromActiveProfile(id: String) {
        lock.withLock { saved[profile]?.removeAll { $0["mediaId"] as? String == id } }
    }

    func appendCityLights(id: String, type: MediaType) {
        lock.withLock {
            saved[profile, default: []].append(["mediaId": id, "addedAt": "2026-11-28T00:00:00Z",
                "preview": ["id": id, "title": "City Lights", "type": type.rawValue, "tmdbId": 301]])
        }
    }

    func client(using database: DatabaseManager? = nil) async throws -> YAWFStreamClient {
        let db = try database ?? DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let settings = SettingsManager(database: db, secretStore: TestSecretStore())
        try await settings.setBool(key: SettingsKeys.yawfStreamEnabled, value: true)
        try await settings.setString(key: SettingsKeys.yawfStreamBaseURL, value: "https://watchlist.example.test/yawf")
        return YAWFStreamClient(settingsManager: settings, session: URLProtocolHarness.makeSession(handler: respond))
    }

    private func respond(_ request: URLRequest) throws -> (HTTPURLResponse, Data) {
        let url = try #require(request.url)
        #expect(url.host == "watchlist.example.test")
        if ["/yawf/api/history", "/yawf/api/history/tmdb-88/entries"].contains(url.path) { onHistoryRead?() }
        return try lock.withLock {
            requests.append(request)
            let identity: [String: Any] = ["username": "fixture", "role": "member", "userId": "user_fixture",
                "sessionId": "session_fixture", "profileId": profile,
                "displayName": profile == "fixture_first" ? "Evening" : "Weekend",
                "isKid": restricted, "maturityMax": restricted ? "PG" as Any : NSNull()]
            let response: [String: Any]
            var status = 200
            var headers = ["Content-Type": "application/json"]
            switch (request.httpMethod, url.path) {
            case ("GET", "/yawf/api/bootstrap"):
                headers["Set-Cookie"] = "ds_session=fixture-cookie; Path=/yawf; HttpOnly; Secure"
                response = ["setupRequired": false, "session": identity, "csrfToken": "fixture-csrf"]
            case ("GET", "/yawf/api/auth/session"):
                response = ["session": identity]
            case ("GET", "/yawf/api/library/watchlist"):
                response = ["items": saved[profile] ?? []]
                if switchOnNextList { profile = "fixture_second"; switchOnNextList = false }
            case ("GET", "/yawf/api/history"):
                #expect(url.query == "limit=100")
                status = historyUnavailable ? 503 : 200
                response = historyUnavailable ? ["error": "Fixture outage"] : ["items": Array(historyRows.prefix(100))]
                if changeAfterHistory == "changed-profile" { profile = "fixture_second" }
                if changeAfterHistory == "changed-rules" { restricted = true }
                changeAfterHistory = nil
            case ("GET", "/yawf/api/history/tt8088888/conditional-start"):
                #expect(url.query == "tmdbId=88&episodeId=88-s4e8")
                if firstSaveFixture == "legacy" { status = 404 }
                if firstSaveFixture == "rebound-title" { resumeCatalogID = "tt8089999" }
                response = ["revision": firstSaveFixture == "changed-at-read"
                    ? NSNull() : String(repeating: "c", count: 64) as Any]
            case ("GET", let path) where path.hasPrefix("/yawf/api/history/"):
                let keys = path.split(separator: "/")
                let mediaID = String(keys[3])
                if keys.last == "entries" {
                    response = ["items": historyRows.filter { $0["mediaId"] as? String == mediaID }]
                    if changeAfterHistory == "changed-profile" { profile = "fixture_second" }
                    changeAfterHistory = nil
                } else {
                    let episode = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                        .first(where: { $0.name == "episodeId" })?.value
                    let row = historyRows.first { $0["mediaId"] as? String == mediaID && $0["episodeId"] as? String == episode }
                    var payload: [String: Any] = ["item": row as Any? ?? NSNull()]
                    if keys.last == "conditional-progress" { payload["revision"] = String(repeating: "a", count: 64) }
                    response = payload
                }
            case ("GET", "/yawf/api/media/detail"):
                let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
                let id = items?.first(where: { $0.name == "id" })?.value
                if id == "tmdb-88" || id == "tt8088888" {
                    response = ["item": ["id": resumeCatalogID, "tmdbId": 88, "type": "series", "title": "Northern Passage"],
                                "related": [] as [[String: Any]]]
                } else {
                    #expect(items?.first { $0.name == "id" }?.value == "tmdb-301")
                    #expect(items?.first { $0.name == "type" }?.value == "movie")
                    response = ["item": ["id": catalogID, "title": "City Lights", "type": wrongCatalogType ? "series" : "movie",
                                         "year": 2021, "tmdbId": 301]]
                }
            case ("GET", "/yawf/api/media/episodes"):
                if nextFixture == "empty-episode-list", url.query?.contains("season=5") == true {
                    response = ["episodes": []]
                } else if nextFixture == "manual-season", url.query?.contains("season=5") == true {
                    var upcoming = Self.guideEpisode(season: 5, episode: 4, date: "2099-01-01")
                    upcoming["title"] = "An Unsent Message"
                    response = ["episodes": [upcoming, Self.guideEpisode(season: 5, episode: 3)]]
                } else if nextFixture == "finale", url.query?.contains("season=5") == true {
                    response = ["episodes": [Self.guideEpisode(season: 5, episode: 1)]]
                } else {
                    #expect(url.query?.contains("season=4") == true)
                    var episodes = [Self.guideEpisode(season: 4, episode: 7)]
                    if let nextFixture, nextFixture != "finale" {
                        episodes.append(Self.guideEpisode(season: 4, episode: nextFixture == "gap" ? 9 : 8,
                                                          date: nextFixture == "future" ? "2099-01-01" : "2025-03-01"))
                    }
                    response = ["episodes": episodes]
                    if lastWatchedSeasonReadChange == "moved" {
                        historyRows.append(Self.checkpoint("tt8088888", episode: "88-s5e1", seconds: 90, minute: 28))
                    }
                    if lastWatchedSeasonReadChange == "profile" { profile = "fixture_second" }
                    lastWatchedSeasonReadChange = nil
                }
            case ("GET", "/yawf/api/media/seasons"):
                #expect(["finale", "manual-season", "empty-season-list", "empty-episode-list"].contains(nextFixture ?? ""))
                response = ["seasons": nextFixture == "empty-season-list" ? [] : [
                    ["id": 4, "seasonNumber": 4, "name": "Season 4", "episodeCount": 7],
                    ["id": 5, "seasonNumber": 5, "name": "Season 5", "episodeCount": 6]
                ]]
            case ("GET", "/yawf/api/streams/tt8088888"):
                let coordinates = nextFixture == "manual-season" ? (5, 3) : nextFixture == "finale" ? (5, 1) : (4, nextFixture == nil ? 7 : 8)
                #expect(url.query == "type=series&season=\(coordinates.0)&episode=\(coordinates.1)")
                let filename = Self.releaseTitle(season: coordinates.0, episode: coordinates.1)
                var rows: [[String: Any]] = [["cacheStatus": "not_cached", "result": [
                    "infoHash": String(repeating: "b", count: 40), "title": "Northern Passage uncached"]]]
                if nextFixture != "uncached" {
                    let small = ["bulk", "next-actual-quality", "resume-actual-size"].contains(readyVersionsFixture)
                    // "three-d": the ready release says 3D and names no layout.
                    let quality = readyVersionsFixture == "three-d" ? " 3D 1080p AVC" : small ? " 720p AVC" : " 1080p AVC"
                    rows.insert(["cacheStatus": "cached", "readyOn": "torbox", "result": [
                        "infoHash": String(repeating: "a", count: 40), "title": filename + quality,
                        "sizeBytes": 1_420_000_000]], at: 0)
                    if nextFixture == "same-season" || nextFixture == "finale" {
                        rows.append(["cacheStatus": "cached", "readyOn": "torbox", "result": [
                            "infoHash": String(repeating: "c", count: 40),
                            "title": Self.releaseTitle(season: 4, episode: 7) + " 1080p AVC"]])
                    }
                    if readyVersionsFixture == "bulk" {
                        let larger: [[String: Any]] = (1...45).map { index in
                            ["cacheStatus": "cached", "readyOn": "torbox", "result": [
                                "infoHash": String(format: "%040x", index), "title": filename + " 2160p release \(index)",
                                "sizeBytes": 12_000_000_000]]
                        }
                        rows.insert(contentsOf: larger, at: 0)
                    }
                }
                response = ["readyPlaybackProviders": ["torbox"], "rows": rows]
            case ("POST", "/yawf/api/history/tt8088888/conditional-start"):
                #expect(url.query == "tmdbId=88&episodeId=88-s4e8")
                #expect(request.value(forHTTPHeaderField: "x-csrf-token") == "fixture-csrf")
                let fields = try #require(JSONSerialization.jsonObject(with: Self.body(request)) as? [String: Any])
                #expect(fields["revision"] as? String == String(repeating: "c", count: 64))
                #expect(fields["title"] as? String == "Northern Passage")
                #expect(fields["progressSeconds"] as? Double == 37 && fields["durationSeconds"] as? Double == 1_800)
                if firstSaveFixture == "changed-at-write" { status = 409 }
                if firstSaveFixture == "saved" {
                    historyRows.append(Self.checkpoint("tmdb-88", episode: "88-s4e8", seconds: 37, minute: 24))
                }
                response = ["saved": true, "progressSeconds": firstSaveFixture == "bad-ack" ? 36 : 37, "durationSeconds": 1_800]
            case ("PUT", "/yawf/api/history/tt8088888/conditional-progress") where url.query == "episodeId=s4e7":
                let body = try #require(JSONSerialization.jsonObject(with: Self.body(request)) as? [String: Any])
                #expect(body["revision"] as? String == String(repeating: "a", count: 64))
                #expect(body["progressSeconds"] as? Double == 270 && body["durationSeconds"] as? Double == 1_800)
                response = ["saved": true, "progressSeconds": 270, "durationSeconds": 1_800]
            case ("PUT", "/yawf/api/history/tt8088888/conditional-progress"):
                #expect(url.query == "episodeId=88-s4e8")
                #expect(request.value(forHTTPHeaderField: "x-csrf-token") == "fixture-csrf")
                let body = try #require(JSONSerialization.jsonObject(with: Self.body(request)) as? [String: Any])
                #expect(body["revision"] as? String == String(repeating: "a", count: 64))
                #expect(body["progressSeconds"] as? Double == 37 && body["durationSeconds"] as? Double == 1_800)
                if let row = historyRows.firstIndex(where: {
                    $0["mediaId"] as? String == "tt8088888" && $0["episodeId"] as? String == "88-s4e8"
                }), historyRows[row]["progressSeconds"] as? Double == 425 {
                    historyRows[row] = Self.checkpoint("tt8088888", episode: "88-s4e8", seconds: 37, minute: 28)
                    response = ["saved": true, "progressSeconds": 37, "durationSeconds": 1_800]
                } else {
                    status = 409
                    response = ["error": "Fixture revision conflict"]
                }
            case ("POST", "/yawf/api/streams/resolve-ready"):
                let body = try Self.body(request)
                let fields = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
                let returningToFirstSave = historyRows.contains { $0["mediaId"] as? String == "tmdb-88"
                    && $0["episodeId"] as? String == "88-s4e8" } && firstSaveFixture == "saved"
                #expect(fields["mediaId"] as? String == (returningToFirstSave ? "tmdb-88" : "tt8088888"))
                let coordinates = nextFixture == "manual-season" ? (5, 3) : nextFixture == "finale" ? (5, 1) : (4, nextFixture == nil ? 7 : 8)
                #expect(fields["season"] as? Int == coordinates.0 && fields["episode"] as? Int == coordinates.1)
                #expect(fields["infoHash"] as? String == String(repeating: "a", count: 40))
                #expect(fields["preferredService"] as? String == "torbox")
                if nextFixture == "progress-after-grant" {
                    historyRows.append(Self.checkpoint("tt8088888", episode: "88-s4e8", seconds: 425, minute: 24))
                }
                var granted: [String: Any] = ["streamURL": "/yawf/api/stream/fixture",
                    "fileName": Self.releaseTitle(season: coordinates.0, episode: coordinates.1) + ".mp4",
                    "debridService": "torbox",
                    "playbackAuthorization": "Bearer \(String(repeating: "g", count: 40))"]
                switch readyVersionsFixture {
                case "bulk": granted["quality"] = "720p"
                case "renew-unstarted-initial": granted["sizeBytes"] = 1_420_000_000
                case "renew-unstarted":
                    granted["streamURL"] = "/yawf/api/stream/renewed"
                    granted["sizeBytes"] = 1_420_000_000
                case "next-actual-quality": granted["quality"] = "4K"
                case "resume-actual-size":
                    granted["quality"] = "720p"
                    granted["sizeBytes"] = 5_368_709_121 as Int64
                default: break
                }
                response = ["stream": granted]
            case ("PUT", "/yawf/api/library/watchlist/tt1731108"):
                let raw = try Self.body(request)
                let object = try #require(JSONSerialization.jsonObject(with: raw) as? [String: Any])
                let preview = try #require(object["preview"] as? [String: Any])
                #expect(preview["id"] as? String == "tt1731108")
                #expect(preview["title"] as? String == "City Lights")
                if !ignoreWrites {
                    saved[profile, default: []].insert(["mediaId": "tt1731108", "addedAt": "2026-11-27T00:00:00Z",
                                                       "preview": preview], at: 0)
                }
                response = ["ok": true]
            case ("DELETE", let path) where path.hasPrefix("/yawf/api/library/watchlist/"):
                if !ignoreWrites { saved[profile]?.removeAll { $0["mediaId"] as? String == url.lastPathComponent } }
                response = ["ok": true]
            default:
                throw URLError(.unsupportedURL)
            }
            return (try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)),
                    try JSONSerialization.data(withJSONObject: response))
        }
    }

    private static func guideEpisode(season: Int, episode: Int, date: String = "2025-02-15") -> [String: Any] {
        ["id": "88-s\(season)e\(episode)", "mediaId": "tmdb-88", "seasonNumber": season, "episodeNumber": episode,
         "title": episode == 7 ? "The Crossing" : "Beyond the Northern Pass", "airDate": date]
    }

    private static func releaseTitle(season: Int, episode: Int) -> String {
        String(format: "Northern Passage S%02dE%02d", season, episode)
    }

    private static func body(_ request: URLRequest) throws -> Data {
        if let data = request.httpBody { return data }
        let stream = try #require(request.httpBodyStream)
        stream.open()
        defer { stream.close() }
        var bytes = [UInt8](repeating: 0, count: 1_024), result = Data()
        while stream.hasBytesAvailable {
            let read = stream.read(&bytes, maxLength: bytes.count)
            guard read > 0 else { break }
            result.append(contentsOf: bytes.prefix(read))
        }
        return result
    }
}
