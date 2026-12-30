import SwiftUI
import Testing
@testable import VPStudio

private final class QueueFixture: @unchecked Sendable {
    enum Change: Sendable {
        case none, moved, started, reset, kid, retired, unaired, missing, replaced, limited, legacy
        case differentAccount, newSession, switchDuringGuide, withdrawn, missingSeason
        case holdSession, related, badRelated
    }
    private var change: Change
    let rows: [[String: Any]]
    private let lock = NSLock()
    private var calls: [URLRequest] = []
    let releaseSession = DispatchSemaphore(value: 0)
    var requests: [URLRequest] { lock.withLock { calls } }
    func changeAfterDisplay(_ value: Change) { lock.withLock { change = value } }

    static func record(_ id: Int = 42, episode: String? = "s2e4", minute: Int = 4,
                       queued: Bool? = true, position: Int = 0, completed: Bool = false,
                       typed: Bool = false, movie: Bool = false) -> [String: Any] {
        let media = (typed ? "series-" : "") + "tmdb-\(id)"
        var row: [String: Any] = ["mediaId": media, "episodeId": episode as Any? ?? NSNull(),
            "progressSeconds": position, "durationSeconds": position == 0 ? NSNull() as Any : 3600,
            "completed": completed, "lastWatched": String(format: "2026-12-12T18:%02d:00.000Z", minute),
            "preview": ["id": media, "type": movie ? "movie" : "series",
                        "title": id == 42 ? "Harbor House" : "Series \(id)"]]
        row["queuedNext"] = queued
        return row
    }

    init(_ rows: [[String: Any]] = [record()], change: Change = .none) {
        self.rows = rows
        self.change = change
    }

    func load(audience: YAWFDiscoveryAudience = .full, database supplied: DatabaseManager? = nil) async throws
        -> (YAWFCatalogAccess, YAWFHomeContinueWatching, SettingsManager) {
        let database = try supplied ?? DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: TestSecretStore())
        try await settings.setBool(key: SettingsKeys.yawfStreamEnabled, value: true)
        try await settings.setString(key: SettingsKeys.yawfStreamBaseURL, value: "https://history.example.test/private")
        let client = YAWFStreamClient(settingsManager: settings, session: URLProtocolHarness.makeSession(handler: response))
        let access = try await client.catalogAccess()
        let result = try await client.homeContinueWatching(catalogAccess: access, audience: audience)
        return (access, try #require(result), settings)
    }

    private func response(_ request: URLRequest) throws -> (HTTPURLResponse, Data) {
        let url = try #require(request.url)
        let (hasGuide, change) = lock.withLock {
            calls.append(request)
            if self.change == .switchDuringGuide, url.lastPathComponent == "episodes" { self.change = .retired }
            return (calls.contains { $0.url?.lastPathComponent == "episodes" }, self.change)
        }
        var headers = ["Content-Type": "application/json"]
        let body: [String: Any]
        switch url.path {
        case "/private/api/bootstrap":
            headers["Set-Cookie"] = "ds_session=fixture; Path=/private; Secure; HttpOnly"
            body = ["session": [:], "csrfToken": "fixture-csrf", "setupRequired": false]
        case "/private/api/auth/session":
            if change == .holdSession {
                guard releaseSession.wait(timeout: .now() + 5) == .success else { throw URLError(.timedOut) }
            }
            var profile: [String: Any] = ["username": "one", "userId": "one", "displayName": "Evening", "role": "owner",
                "profileId": hasGuide && change == .retired ? "two" : "one", "sessionId": "first",
                "isKid": hasGuide && change == .kid]
            if change == .limited { profile["maturityMax"] = "PG" }
            if change == .legacy { profile["isKid"] = nil }
            if change == .differentAccount { profile["userId"] = "another" }
            if change == .newSession { profile["sessionId"] = "second" }
            body = ["session": profile]
        case "/private/api/history":
            body = ["items": rows]
        case "/private/api/history/tmdb-42/entries", "/private/api/history/series-tmdb-42/entries":
            let key = url.deletingLastPathComponent().lastPathComponent
            var history = rows.filter { $0["mediaId"] as? String == key }
            if key == "tmdb-42", change == .reset { history = [Self.record(queued: false)] }
            if key == "series-tmdb-42", change == .moved || change == .started {
                history.append(Self.record(episode: change == .moved ? "42-s3e1" : "42-s2e4", minute: 6,
                                           queued: false, position: 92, typed: true))
            }
            body = ["items": history]
        case "/private/api/history/tmdb-42", "/private/api/history/series-tmdb-42",
             "/private/api/history/series-tmdb-42/conditional-progress":
            let media = url.lastPathComponent == "conditional-progress"
                ? url.deletingLastPathComponent().lastPathComponent : url.lastPathComponent
            let episode = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .first { $0.name == "episodeId" }?.value
            let row = rows.first { $0["mediaId"] as? String == media && $0["episodeId"] as? String == episode }
            body = ["item": row as Any? ?? NSNull(), "revision": String(repeating: "a", count: 64)]
        case "/private/api/search":
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value
            let matches = query?.lowercased() == "harbor house"
            let series: [String: Any] = ["id": "tmdb-42", "tmdbId": 42, "title": "Harbor House", "type": "series", "year": 2025]
            body = ["items": matches ? [series] : [], "page": 1, "totalPages": 1, "totalResults": matches ? 1 : 0]
        case "/private/api/media/seasons":
            var rows: [[String: Any]] = [["id": 102, "seasonNumber": 2, "name": "Season 2", "episodeCount": 4],
                                         ["id": 103, "seasonNumber": 3, "name": "Season 3", "episodeCount": 2]]
            if change == .missingSeason { rows.removeLast() }
            body = ["seasons": rows]
        case "/private/api/media/detail":
            let related: [[String: Any]] = [
                ["id": "tmdb-42", "tmdbId": 42, "title": "Harbor House", "type": "series"],
                ["id": change == .badRelated ? "tmdb-88" : "tmdb-99", "tmdbId": 99, "title": "Inland", "type": "series"]
            ]
            body = ["item": ["id": "tt9912345", "type": "series", "title": "Harbor House", "tmdbId": 42],
                    "cast": [], "related": change == .related || change == .badRelated ? related : []]
        case "/private/api/streams/tt9912345":
            body = ["readyPlaybackProviders": ["torbox"], "rows": [["cacheStatus": "cached", "readyOn": "torbox",
                "result": ["infoHash": String(repeating: "a", count: 40), "title": "Harbor House S02E04 1080p AVC"]]]]
        case "/private/api/media/episodes":
            let season = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "season" }?.value
            if season == "3" {
                var rows: [[String: Any]] = [
                    ["id": "42-s3e1", "mediaId": "tmdb-42", "seasonNumber": 3, "episodeNumber": 1, "title": "Moonrise"],
                    ["id": "42-s3e2", "mediaId": "tmdb-42", "seasonNumber": 3, "episodeNumber": 2, "title": "Morning"]
                ]
                if change == .withdrawn { rows.removeLast() }
                body = ["episodes": change == .missing ? [] : rows]
                break
            }
            let guide: [[String: Any]] = [["id": "42-s2e3", "mediaId": "tmdb-42", "seasonNumber": 2,
                 "episodeNumber": 3, "title": "The Tide", "airDate": "2025-11-24"],
                ["id": "42-s2e4", "mediaId": "tmdb-42", "seasonNumber": 2,
                "episodeNumber": 4, "title": change == .replaced ? "A Different Episode" : "After the Tide",
                "airDate": change == .unaired ? "2099-01-03" : "2025-12-01"]]
            body = ["episodes": change == .missing ? [] : guide]
        default:
            Issue.record("Unexpected request: \(url.path)")
            throw URLError(.unsupportedURL)
        }
        return (try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers)),
                try JSONSerialization.data(withJSONObject: body))
    }
}

@Suite("Home and Search · queued Mac episodes")
struct YAWFQueuedEpisodeTests {
    private let harbor = MediaPreview(id: "series-tmdb-42", type: .series, title: "Harbor House", tmdbId: 42)

    @MainActor @Test(arguments: [false, true])
    func oneDetailReplySuppliesTheRailWithoutReusingItOnAnotherVisit(_ malformed: Bool) async throws {
        let fixture = QueueFixture(change: .related)
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        let (access, _, settings) = try await fixture.load(database: db)
        let app = AppState(database: db, secretStore: TestSecretStore(), settingsManager: settings)
        var configuration = MetadataProviderConfiguration()
        configuration.yawfCatalog = access
        let detail = DetailViewModel(appState: app, yawfStreamProvider: access.client)
        await detail.loadDetail(preview: harbor, configuration: configuration)
        #expect(detail.relatedTitles.map(\.id) == ["series-tmdb-99"])
        fixture.changeAfterDisplay(malformed ? .badRelated : .none)
        await detail.loadDetail(preview: harbor, configuration: configuration)
        #expect(detail.relatedTitles.isEmpty && detail.mediaItem?.title == harbor.title && detail.episodes.count == 2)
        #expect(fixture.requests.filter { $0.url?.lastPathComponent == "detail" }.count == 2)
    }

    @MainActor @Test(arguments: ["same", "replacement", "privacy"])
    func pendingEpisodePicksShareOnlyAnUnstartedViewerCheck(_ scenario: String) async throws {
        let fixture = QueueFixture()
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        let (access, _, settings) = try await fixture.load(database: db)
        let app = AppState(database: db, secretStore: TestSecretStore(), settingsManager: settings)
        var configuration = MetadataProviderConfiguration()
        configuration.yawfCatalog = access
        var card = harbor
        card.seasonNumber = 3
        card.requestsExactGuideSeason = true
        app.selectedTab = .search
        app.openSearchDetail(card, initialAction: .browseEpisodes)
        let context = app.relatedTitleNavigation.context(for: .search)
        let model = DetailViewModel(appState: app, yawfStreamProvider: access.client)
        await model.loadBrowserDetail(preview: card, action: .browseEpisodes, origin: .init(context: context, entryID: nil),
            returningFromPlayback: false, configuration: configuration)
        try #require(model.episodes.count == 2 && model.selectedEpisode == nil)
        let before = fixture.requests.count
        fixture.changeAfterDisplay(.holdSession)
        defer { fixture.releaseSession.signal() }
        let started = model.selectEpisodeFromVisibleGuide(model.episodes[0])
        try #require(started)
        let deadline = ContinuousClock.now + .seconds(2)
        while fixture.requests.count == before && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(fixture.requests.last?.url?.lastPathComponent == "session")
        for index in 1...31 {
            let accepted = model.selectEpisodeFromVisibleGuide(model.episodes[index % 2])
            try #require(accepted)
        }
        let visit = try #require(app.relatedTitleNavigation.guideBrowse(in: context))
        model.cancelInFlightWork()
        app.selectedTab = .downloads
        fixture.changeAfterDisplay(scenario == "replacement" ? .retired : .none)
        if scenario == "privacy" {
            _ = try await db.setGuestModeAndUpdateSearchHistoryAuthority("true")
            _ = try await db.setGuestModeAndUpdateSearchHistoryAuthority("false")
        }
        fixture.releaseSession.signal()
        await visit.save.value
        let checks = fixture.requests.dropFirst(before).compactMap { $0.url?.lastPathComponent }
        #expect(checks == ["session", "session"])
        let saved = try await db.fetchSeriesViewingPosition(mediaId: visit.mediaID, scope: visit.scope)
        switch scenario {
        case "same":
            #expect(saved?.episodeID == "42-s3e2" && saved?.updatedAt == visit.updatedAt)
        case "replacement":
            #expect(saved?.episodeID == "42-s3e1")
        default:
            let fresh = await SeriesGuideScope.resolve(access)
            #expect(try await db.fetchSeriesViewingPosition(mediaId: visit.mediaID, scope: fresh) == nil)
        }
        #expect(try await db.fetchSeriesViewingPosition(mediaId: visit.mediaID) == nil)
        #expect(try await db.fetchWatchHistory().isEmpty)
        #expect(fixture.requests.allSatisfy { $0.httpMethod == "GET" && $0.url?.path.contains("/streams") == false })
    }

    @MainActor @Test(arguments: ["episode", "season", "sameSeason", "guest", "empty", "withdrawn", "missingSeason", "switchDuringGuide"])
    func retainedGuideFollowsBrowsingButNeverOverwritesTheDevice(_ choice: String) async throws {
        let fixture = QueueFixture()
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        let (access, _, settings) = try await fixture.load(database: db)
        let app = AppState(database: db, secretStore: TestSecretStore(), settingsManager: settings)
        var configuration = MetadataProviderConfiguration()
        configuration.yawfCatalog = access
        var card = harbor
        card.episodeId = "42-s2e4"
        card.seasonNumber = 2
        card.episodeNumber = 4
        app.selectedTab = .search
        app.openSearchDetail(card, initialAction: .browseEpisodes)
        let device = SeriesViewingPosition(seasonNumber: 3, episodeNumber: 1, episodeID: "42-s3e1", updatedAt: .distantPast)
        let mediaID = "series-omdb-tt9912345"
        try await db.saveSeriesViewingPosition(device, mediaId: mediaID)
        if choice == "guest" { _ = try await db.setGuestModeAndUpdateSearchHistoryAuthority("true") }
        func open() async throws -> DetailViewModel {
            let detail = DetailViewModel(appState: app, yawfStreamProvider: access.client)
            let route = try #require(app.searchDetailSelection)
            let origin = DetailBrowserOrigin(context: app.relatedTitleNavigation.context(for: .search), entryID: nil)
            await detail.loadBrowserDetail(preview: route, action: app.searchDetailInitialAction, origin: origin,
                returningFromPlayback: false, configuration: configuration)
            #expect(!detail.torrentSearch.didSearch && app.activePlayerSession == nil)
            #expect(DetailMediaIdentityPolicy.canonicalMediaID(mediaItem: detail.mediaItem, preview: route) == mediaID)
            return detail
        }
        let first = try await open()
        try #require(first.selectedEpisode?.id == card.episodeId)
        if choice == "empty" { fixture.changeAfterDisplay(.missing) }
        if choice != "sameSeason" { await first.loadSeason(3, configuration: configuration) }
        if choice != "empty", choice != "season" {
            let pick = try #require(first.episodes.first { $0.id == (choice == "sameSeason" ? "42-s2e3" : "42-s3e2") })
            let accepted = first.selectEpisodeFromVisibleGuide(pick)
            try #require(accepted)
        }
        first.cancelInFlightWork()
        app.selectedTab = .downloads
        if choice == "empty" { fixture.changeAfterDisplay(.none) }
        if choice == "withdrawn" { fixture.changeAfterDisplay(.withdrawn) }
        if choice == "missingSeason" { fixture.changeAfterDisplay(.missingSeason) }
        if choice == "switchDuringGuide" { fixture.changeAfterDisplay(.switchDuringGuide) }
        app.selectedTab = .search
        let returned = try await open()
        let expected: String? = switch choice {
        case "episode": "42-s3e2"
        case "season": nil
        case "sameSeason": "42-s2e3"
        default: card.episodeId
        }
        #expect(returned.selectedSeason == (choice == "episode" || choice == "season" ? 3 : 2))
        #expect(returned.selectedEpisode?.id == expected && returned.episodeRailRestorationID == expected)
        app.openSearchDetail(card, initialAction: .browseEpisodes)
        let fresh = try await open()
        #expect(fresh.selectedSeason == 2 && fresh.selectedEpisode?.id == card.episodeId)
        #expect(try await db.fetchSeriesViewingPosition(mediaId: mediaID) == device)
        #expect(try await db.fetchSeriesEpisodeSelection(mediaId: mediaID, season: 3) == device)
        #expect(try await db.fetchWatchHistory().isEmpty)
        #expect(fixture.requests.allSatisfy { $0.httpMethod == "GET" && $0.url?.path.contains("/streams") == false })
    }

    @MainActor @Test(arguments: [false, true])
    func exactSeasonRechecksTheProfileEvenWhenOnlyTheEpisodeCanChange(_ newerSeasonVisit: Bool) async throws {
        let fixture = QueueFixture()
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        let (access, _, settings) = try await fixture.load(database: db)
        let app = AppState(database: db, secretStore: TestSecretStore(), settingsManager: settings)
        var configuration = MetadataProviderConfiguration()
        configuration.yawfCatalog = access
        var season = harbor
        season.seasonNumber = 3
        season.requestsExactGuideSeason = true
        func open(_ action: DetailInitialAction = .browseEpisodes) async throws -> DetailViewModel {
            let detail = DetailViewModel(appState: app, yawfStreamProvider: access.client)
            await detail.loadBrowserDetail(preview: season, action: action, origin: nil,
                returningFromPlayback: false, configuration: configuration)
            try #require(detail.selectedSeason == 3 && detail.episodes.count == 2)
            return detail
        }
        let first = try await open()
        let mediaID = try #require(DetailMediaIdentityPolicy.canonicalMediaID(mediaItem: first.mediaItem, preview: season))
        let scope = await SeriesGuideScope.resolve(access)
        try await db.saveSeriesViewingPosition(.init(seasonNumber: 3, episodeNumber: 2,
            episodeID: "42-s3e2", updatedAt: .distantPast), mediaId: mediaID, scope: scope)
        if newerSeasonVisit {
            try await db.saveSeriesViewingPosition(.init(seasonNumber: 2, updatedAt: Date()), mediaId: mediaID, scope: scope)
        }
        let same = try await open()
        try #require(same.selectedEpisode?.id == "42-s3e2")
        let before = fixture.requests.count
        _ = try await open(.chooseSources)
        #expect(!fixture.requests.dropFirst(before).contains { $0.url?.lastPathComponent == "session" })
        fixture.changeAfterDisplay(.switchDuringGuide)
        let changed = try await open()
        #expect(changed.selectedEpisode == nil && changed.episodeRailRestorationID == nil)
        #expect(fixture.requests.allSatisfy { $0.httpMethod == "GET" && $0.url?.path.contains("/streams") == false })
    }

    @MainActor @Test func profileGuideSurvivesSignInButIsNotSharedOrWritableAfterPrivacyChanges() async throws {
        let fixture = QueueFixture()
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        let (access, _, settings) = try await fixture.load(database: db)
        let app = AppState(database: db, secretStore: TestSecretStore(), settingsManager: settings)
        var configuration = MetadataProviderConfiguration()
        configuration.yawfCatalog = access
        func open(_ change: QueueFixture.Change) async -> DetailViewModel {
            fixture.changeAfterDisplay(change)
            let detail = DetailViewModel(appState: app, yawfStreamProvider: access.client)
            await detail.loadDetail(preview: harbor, configuration: configuration)
            return detail
        }
        let owner = await open(.none)
        let mediaID = try #require(DetailMediaIdentityPolicy.canonicalMediaID(mediaItem: owner.mediaItem, preview: harbor))
        let scope = await SeriesGuideScope.resolve(access)
        let chosen = SeriesViewingPosition(seasonNumber: 3, episodeNumber: 2, episodeID: "42-s3e2", updatedAt: .distantPast)
        try await db.saveSeriesViewingPosition(chosen, mediaId: mediaID, scope: scope)
        for change in [QueueFixture.Change.retired, .kid, .limited, .legacy, .differentAccount] {
            let other = await open(change)
            #expect(other.selectedSeason == 2 && other.selectedEpisode == nil)
            await other.loadSeason(3, configuration: configuration)
            #expect(other.episodes.count == 2 && other.selectedEpisode == nil)
        }
        let signedIn = await open(.newSession)
        #expect(signedIn.selectedEpisode?.id == chosen.episodeID && signedIn.episodeRailRestorationID == chosen.episodeID)
        let renewed = await SeriesGuideScope.resolve(access)
        #expect(scope != renewed)
        _ = try await db.setGuestModeAndUpdateSearchHistoryAuthority("true")
        _ = try await db.setGuestModeAndUpdateSearchHistoryAuthority("false")
        try await db.saveSeriesViewingPosition(.init(seasonNumber: 2, updatedAt: Date()), mediaId: mediaID, scope: renewed)
        #expect(try await db.fetchSeriesViewingPosition(mediaId: mediaID, scope: renewed) == nil)
        let original = await open(.none)
        #expect(original.selectedEpisode?.id == chosen.episodeID)
        await original.loadSeason(2, configuration: configuration)
        await original.loadSeason(3, configuration: configuration)
        #expect(original.selectedEpisode?.id == chosen.episodeID && original.episodeRailRestorationID == chosen.episodeID)
        #expect(try await db.fetchSeriesViewingPosition(mediaId: mediaID) == nil)
        #expect(try await db.fetchWatchHistory().isEmpty)
        #expect(fixture.requests.allSatisfy { $0.httpMethod == "GET" && $0.url?.path.contains("/streams") == false })
    }

    @MainActor @Test func queuesAndBookmarksShareOneOrderedSlotPerSeries() async throws {
        let server = QueueFixture([QueueFixture.record(), QueueFixture.record(51, minute: 6),
            QueueFixture.record(episode: "42-s2e3", minute: 3, queued: nil, position: 810, typed: true),
            QueueFixture.record(55, minute: 5, queued: nil, position: 90)])
        let (_, shelf, _) = try await server.load()
        let ids = shelf.presentedPreviews(with: nil).map(\.continueWatchingRowID)
        #expect(ids == ["series-tmdb-51#51-s2e4", "series-tmdb-55#55-s2e4", "series-tmdb-42#42-s2e4"])
        #expect(shelf.nextCandidate == nil)
        let card = try #require(shelf.cards.last)
        let entry = card.selection.entry
        #expect(entry.queuedNext && !entry.canChooseResumeSource && !entry.completed)
        #expect(entry.id.episode == "s2e4" && entry.status == "Up Next" && entry.progressFraction == nil)
        let action = DiscoverFeaturedContinuationPolicy.presentation(for: harbor, in: [], server: .ready(shelf))
        #expect(action.serverAction == .queued(card.selection))
        #expect(action.title == "Next Episode" && action.progress == nil && action.context == "S2 · E4")
        #expect(server.requests.allSatisfy { $0.httpMethod == "GET" && $0.url?.lastPathComponent != "episodes" })
    }

    @Test func oneShelfReadDoesNotFetchAGuideForEverySeries() async throws {
        let server = QueueFixture((1...12).map { QueueFixture.record($0, minute: $0) })
        let (_, history, _) = try await server.load()
        #expect(history.presentedPreviews(with: nil).map(\.id) == (5...12).reversed().map { "series-tmdb-\($0)" })
        #expect(server.requests.count == 4)
        #expect(server.requests.filter { $0.url?.lastPathComponent == "history" }.count == 1)
        let (_, restricted, _) = try await server.load(audience: .moviesOnly)
        #expect(restricted.cards.isEmpty && restricted.nextCandidate == nil)
    }

    @MainActor @Test func exactTitleMatchesHomeButExplicitEpisodeKeepsItsBookmark() async throws {
        let fixture = QueueFixture([QueueFixture.record(),
            QueueFixture.record(episode: "42-s2e3", minute: 3, queued: nil, position: 810, typed: true)])
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        let (access, home, settings) = try await fixture.load(database: db)
        let app = AppState(database: db, secretStore: TestSecretStore(), settingsManager: settings)
        app.selectedTab = .search
        let model = SearchViewModel(metadataService: YAWFCatalogProvider(access: access))
        model.search(queryText: "Harbor House")
        let deadline = ContinuousClock.now + .seconds(4)
        while (model.isSearching || model.isLoadingMore) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(!model.isSearching && !model.isLoadingMore && model.yawfResumeCatalogAccess == access)
        let preview = try #require(model.displayedTitleSpotlight)
        let client = access.client
        let series = try #require(YAWFExactSearchResumeTarget(spotlight: preview, query: model.submittedQuery))
        let selection = try #require(try await client.exactSearchResume(series, catalogAccess: access))
        #expect(selection == home.selections.first && selection.entry.queuedNext)
        #expect(try await !client.canOpenSavedSearchEpisode(selection))
        let next = try #require(try await client.nextSearchEpisode(after: selection, target: series))
        #expect(next.id == "42-s2e4" && next.title == "After the Tide")
        let target = try #require(series.nextEpisodeDestination(spotlight: preview, episode: next))
        #expect(target.episodeId == next.id && target.episodeTitle == next.title)
        #expect(fixture.requests.filter { $0.url?.lastPathComponent == "entries" }.count == 2)
        #expect(try await client.canOpenQueuedSearchEpisode(selection, episode: next))
        #expect(fixture.requests.filter { $0.url?.lastPathComponent == "entries" }.count == 4)

        let episode = try #require(YAWFExactSearchResumeTarget(spotlight: harbor, query: "Harbor House S02E03"))
        let exact = try #require(try await client.exactSearchResume(episode, catalogAccess: access))
        #expect(exact.entry.position == 810 && exact.entry.id.episode == "42-s2e3")
        #expect(try await client.nextSearchEpisode(after: selection, target: episode) == nil)
        #expect(try await client.nextSearchEpisode(after: exact, target: series) == nil)
        #expect(fixture.requests.filter { $0.url?.lastPathComponent == "episodes" }.count == 2)
        var configuration = MetadataProviderConfiguration()
        configuration.yawfCatalog = access
        for intent in [DetailInitialAction.browseEpisodes, .chooseSources] {
            app.openSearchDetail(target, initialAction: intent)
            let detail = DetailViewModel(appState: app, yawfStreamProvider: client)
            defer { detail.cancelInFlightWork() }
            let route = try #require(app.searchDetailSelection)
            let origin = DetailBrowserOrigin(context: app.relatedTitleNavigation.context(for: .search), entryID: nil)
            await detail.loadBrowserDetail(preview: route, action: app.searchDetailInitialAction, origin: origin,
                                           returningFromPlayback: false, configuration: configuration)
            #expect(app.searchDetailInitialAction == intent && app.searchDetailPlaybackRequest == nil)
            #expect(detail.selectedSeason == 2 && detail.selectedEpisode?.id == next.id)
            #expect(detail.episodeRailRestorationID == next.id && !detail.torrentSearch.didSearch)
            #expect(app.activePlayerSession == nil)
        }
        #expect(try await db.fetchWatchHistory().isEmpty)
        #expect(fixture.requests.allSatisfy { $0.httpMethod == "GET" && $0.url?.path.contains("/streams") == false })
    }

    @Test func sameEpisodeSearchQueueCannotEraseRealProgressOrBecomeAFalseResume() async throws {
        let target = try #require(YAWFExactSearchResumeTarget(spotlight: harbor, query: "Harbor House"))
        let exact = try #require(YAWFExactSearchResumeTarget(spotlight: harbor, query: "Harbor House S02E04"))
        for played in [false, true] {
            let bookmark = QueueFixture.record(episode: "42-s2e4", minute: 2, queued: nil, position: 471, typed: true)
            let fixture = QueueFixture([QueueFixture.record()] + (played ? [bookmark] : []))
            let (access, home, _) = try await fixture.load()
            let result = try #require(try await access.client.exactSearchResume(target, catalogAccess: access))
            #expect(result == home.selections.first && result.entry.canChooseResumeSource == played)
            let requested = try await access.client.exactSearchResume(exact, catalogAccess: access)
            if played {
                #expect(requested?.entry.position == 471 && requested == result)
            } else {
                #expect(requested == nil && result.entry.queuedNext)
            }
        }
    }

    @Test func queueNeedsConfirmedProfileRulesButLegacyBookmarksStillWork() async throws {
        let target = try #require(YAWFExactSearchResumeTarget(spotlight: harbor, query: "Harbor House"))
        let prior = QueueFixture.record(episode: "42-s2e3", minute: 3, queued: nil, position: 810, typed: true)
        for change in [QueueFixture.Change.limited, .legacy] {
            let fixture = QueueFixture([QueueFixture.record(), prior])
            let (access, _, _) = try await fixture.load()
            fixture.changeAfterDisplay(change)
            #expect(try await access.client.exactSearchResume(target, catalogAccess: access) == nil)
            #expect(!fixture.requests.contains { $0.url?.lastPathComponent == "episodes" })
        }
        let oldServer = QueueFixture([prior])
        let (access, _, _) = try await oldServer.load()
        oldServer.changeAfterDisplay(.legacy)
        #expect(try await access.client.exactSearchResume(target, catalogAccess: access)?.entry.position == 810)
    }

    @Test func searchRechecksTheDisplayedEpisodeAndBothKeysBeforeNavigation() async throws {
        let target = try #require(YAWFExactSearchResumeTarget(spotlight: harbor, query: "Harbor House"))
        for change in [QueueFixture.Change.started, .moved, .kid, .reset, .retired, .replaced, .unaired, .missing] {
            let fixture = QueueFixture()
            let (access, _, _) = try await fixture.load()
            let selection = try #require(try await access.client.exactSearchResume(target, catalogAccess: access))
            let shown = try #require(try await access.client.nextSearchEpisode(after: selection, target: target))
            fixture.changeAfterDisplay(change)
            let allowed = try? await access.client.canOpenQueuedSearchEpisode(selection, episode: shown)
            #expect(allowed != true, "Accepted stale selection after \(change)")
            #expect(fixture.requests.allSatisfy { $0.httpMethod == "GET" })
        }
    }

    @Test func searchCannotClaimAMissingOrUnairedQueueOrCarryItAcrossGuestMode() async throws {
        let target = try #require(YAWFExactSearchResumeTarget(spotlight: harbor, query: "Harbor House"))
        for change in [QueueFixture.Change.missing, .unaired, .none] {
            let fixture = QueueFixture(change: change)
            let (access, _, settings) = try await fixture.load()
            let selection = try #require(try await access.client.exactSearchResume(target, catalogAccess: access))
            let next = try await access.client.nextSearchEpisode(after: selection, target: target)
            if change == .none {
                let shown = try #require(next)
                try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: true)
                try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: false)
                let count = fixture.requests.count
                #expect(try await !access.client.canOpenQueuedSearchEpisode(selection, episode: shown))
                #expect(fixture.requests.count == count)
            } else {
                #expect(next == nil)
            }
        }
    }

    @Test func queueCannotReplaceProgressOrCompletionUnderTheOtherEpisodeKey() async throws {
        for completed in [true, false] {
            let server = QueueFixture([QueueFixture.record(),
                QueueFixture.record(episode: "42-s2e4", minute: 1, queued: nil, position: 471, completed: completed, typed: true)])
            let (_, history, _) = try await server.load()
            if completed {
                #expect(history.cards.isEmpty)
                #expect(history.nextCandidate?.completion.entry.completed == true)
            } else {
                let episode = try #require(history.cards.first)
                #expect(episode.selection.entry.canChooseResumeSource)
                #expect(episode.selection.entry.position == 471 && !episode.selection.entry.queuedNext)
            }
        }
    }

    @Test func newerPlaybackResetsAndTiesCannotResurrectAQueue() async throws {
        let server = QueueFixture([QueueFixture.record(), QueueFixture.record(episode: "s3e1", minute: 5,
            queued: false, position: 190), QueueFixture.record(51),
            QueueFixture.record(51, episode: "51-s2e4", minute: 7, queued: false, typed: true),
            QueueFixture.record(63), QueueFixture.record(63, episode: "s3e1"),
            QueueFixture.record(70), QueueFixture.record(70, episode: "70-s2e4", queued: false, typed: true)])
        let (_, history, _) = try await server.load()
        #expect(history.cards.map(\.preview.episodeId) == ["42-s3e1"])
        #expect(history.cards.first?.selection.entry.position == 190)
    }

    @Test func detailViewsSpecialsUnknownIdsAndMismatchedTitlesAreNotQueued() async throws {
        var withDuration = QueueFixture.record(99)
        withDuration["durationSeconds"] = 3600
        let server = QueueFixture([QueueFixture.record(queued: nil), QueueFixture.record(54, queued: false),
            QueueFixture.record(83, episode: "s0e1"), QueueFixture.record(84, episode: "85-s2e4"),
            QueueFixture.record(85, episode: "bogus"), QueueFixture.record(86, episode: nil, movie: true),
            QueueFixture.record(87, movie: true), QueueFixture.record(88, episode: "88-s2e4", movie: true), withDuration])
        let (_, history, _) = try await server.load()
        #expect(history.cards.isEmpty && history.nextCandidate == nil)
    }

    @MainActor @Test func queuedVersionsAndEpisodesRevalidateTheSameTargetWithoutAResolve() async throws {
        for typed in [false, true] {
            let server = QueueFixture([QueueFixture.record(episode: typed ? "42-s2e4" : "s2e4", typed: typed)])
            let (access, history, _) = try await server.load()
            let selection = try #require(history.cards.first?.selection)
            let primary = YAWFHomeEpisodeGuide.queuedVersions(selection, featured: false)
            let hero = YAWFHomeEpisodeGuide.queuedVersions(selection, featured: true)
            let secondary = YAWFHomeEpisodeGuide.saved(selection)
            for guide in [primary, hero, secondary] {
                let target = try #require(guide.destination(in: history, next: nil, nextIsOnHold: false, featured: harbor))
                let fallback = try #require(DiscoverNavigationPolicy.episodeGuideRoute(for: target))
                let route = guide.route(for: target, otherwise: fallback)
                #expect(route.preview.id == harbor.id && route.preview.episodeId == "42-s2e4")
                #expect(route.initialAction == (guide == secondary ? .browseEpisodes : .chooseSources))
                #expect(route.playbackRequest == nil)
                let allowed = try await guide.canOpen(using: access)
                #expect(allowed)
            }
            #expect(hero.destination(in: history, next: nil, nextIsOnHold: false, featured: nil) == nil)
            let paths = server.requests.compactMap { $0.url?.path }
            #expect(paths.filter { $0.hasSuffix("/episodes") }.count == 3)
            #expect(paths.filter { $0.hasSuffix("tmdb-42/entries") }.count == 6)
            #expect(server.requests.allSatisfy { $0.httpMethod == "GET" && $0.url?.path.contains("/streams") == false })
        }
    }

    @Test func staleRestrictedAndUnairedQueuesDoNotOpen() async throws {
        for change in [QueueFixture.Change.moved, .started, .reset, .kid, .retired, .unaired, .missing] {
            let server = QueueFixture(change: change)
            let (access, history, _) = try await server.load()
            let selection = try #require(history.cards.first?.selection)
            let guide = YAWFHomeEpisodeGuide.queuedVersions(selection, featured: false)
            let check = await YAWFHomeNextCheck.run { try await guide.canOpen(using: access) }
            switch check {
            case .checked(true): Issue.record("Opened after \(change)")
            case .retired, .unavailable, .checked(false): break
            }
            #expect(server.requests.allSatisfy { $0.httpMethod == "GET" })
        }
    }

    @Test func guestModeRevokesTheQueuedActionBeforeAnyGuideRead() async throws {
        let server = QueueFixture()
        let (access, history, settings) = try await server.load()
        let selection = try #require(history.cards.first?.selection)
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        let before = server.requests.count
        let allowed = try await access.client.canOpenQueuedHomeEpisode(selection)
        #expect(!allowed && server.requests.count == before)
    }

    @Test func preservedPositionStaysUsableWhenMacQueuesTheSameEpisode() async throws {
        let fixture = QueueFixture([QueueFixture.record(), QueueFixture.record(episode: "42-s2e4", minute: 2,
            queued: nil, position: 471, typed: true)])
        let (access, shelf, _) = try await fixture.load()
        let selection = try #require(shelf.cards.first?.selection)
        try #require(selection.entry.position == 471 && selection.entry.canChooseResumeSource)
        let plan = try await access.client.historyResumeSources(scoped: selection)
        #expect(plan.entry.position == 471 && plan.choices.count == 1)
        #expect(fixture.requests.allSatisfy { $0.httpMethod == "GET" })
    }

    @Test func identicalMacAndAppQueuesKeepOneStableActivationKey() async throws {
        let desktop = QueueFixture.record()
        let scoped = QueueFixture.record(episode: "42-s2e4", typed: true)
        for records in [[desktop, scoped], [scoped, desktop]] {
            let server = QueueFixture(records)
            let (access, history, _) = try await server.load()
            let selection = try #require(history.selections.first)
            #expect(history.selections.count == 1 && selection.entry.id.episode == "s2e4")
            #expect(history.featuredPosition(for: harbor) == .queued(selection))
            #expect(try await access.client.canOpenQueuedHomeEpisode(selection))
        }
    }

    @Test func inferredNextCannotJumpAheadOfNewerMacQueuesOrDisplaceTheEighthCard() async throws {
        for count in [2, 8] {
            let ended = QueueFixture.record(episode: "s2e3", minute: 1, queued: false, position: 3600, completed: true)
            let queues = (1...count).map { QueueFixture.record($0, minute: $0 + 2) }
            let (access, history, _) = try await QueueFixture([ended] + queues).load()
            let candidate = try #require(history.nextCandidate)
            let next = try #require(try await access.client.homeNextEpisode(after: candidate))
            let previews = history.presentedPreviews(with: next)
            #expect(history.presentedCards(with: next).count == count)
            #expect(previews.prefix(count).map(\.id) == (1...count).reversed().map { "series-tmdb-\($0)" })
            #expect(previews.count == min(count + 1, 8))
            if count == 2 { #expect(previews.last?.episodeId == "42-s2e4") }
        }
    }
}
