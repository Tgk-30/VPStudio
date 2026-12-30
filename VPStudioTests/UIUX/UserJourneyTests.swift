import SwiftUI
import Testing
import UIKit
@testable import VPStudio

#if os(visionOS)
/// Journeys a person walks without a relaunch (owner, 2026-12-22: "test the app out like a user
/// from scratch to finish"; lead's journey findings, review/journey/FINDINGS.md). Each test mounts
/// the real screens on an isolated store with stand-in services, takes one step at a time the way
/// a person would, and checks what is on screen after each step, not internal state. A failure
/// says which step and prints what the screen showed. No request leaves the process.
@MainActor
@Suite("User journeys", .serialized)
struct UserJourneyTests {
    /// The UI lane's words for candidate 64 (Self.setupCardTitle and
    /// Self.catalogueSkipNote), spelled out so this file also type-checks
    /// against a build from before they landed.
    private static let setupCardTitle = "Set up VPStudio"
    private static let catalogueSkipNote = "Browsing and search stay off until a key is added. Saved videos play without one."
    /// Home in its navigation stack, with the setup wizard presented as ContentView presents it
    /// (a sheet on AppState.isShowingSetup, with the same appearance modifier).
    private struct HomeWithSetup: View {
        @Bindable var state: AppState
        let model: DiscoverViewModel
        var body: some View {
            NavigationStack { DiscoverView(viewModel: model) }
                .sheet(isPresented: $state.isShowingSetup) {
                    SetupWizardView().modifier(VPCinematicAppearanceModifier())
                }
        }
    }

    private func elements(_ host: SwiftUIViewDiagnosticHost.LiveHost) -> [NSObject] {
        var all = SwiftUIViewDiagnosticHost.elements(host.rootView)
        var presented = host.rootView.window?.rootViewController?.presentedViewController
        while let controller = presented {
            if controller.isViewLoaded { all += SwiftUIViewDiagnosticHost.elements(controller.view) }
            presented = controller.presentedViewController
        }
        return all
    }

    /// Everything a person can read: the window and anything presented over it.
    private func screen(_ host: SwiftUIViewDiagnosticHost.LiveHost) -> [String] {
        host.accessibleText() + host.presentedText()
    }

    private func press(_ label: String, in host: SwiftUIViewDiagnosticHost.LiveHost) -> Bool {
        elements(host).first {
            $0.accessibilityLabel == label && $0.accessibilityTraits.contains(.button)
                && !$0.accessibilityTraits.contains(.notEnabled)
        }?.accessibilityActivate() == true
    }

    private func step(_ host: SwiftUIViewDiagnosticHost.LiveHost) -> String? {
        elements(host).first { $0.accessibilityLabel == "Setup progress" }?.accessibilityValue
    }

    /// Journey 1a, a new install: Home with nothing configured shows the set-up card; Start Setup
    /// opens the wizard; Get Started, then Skip for Now on the catalogue and on the streaming
    /// account, Continue on the defaults, and Start Exploring closes it. Back on Home the card is
    /// still there (nothing was configured) and no catalogue key or debrid account was saved.
    @Test func aNewInstallWalksFromTheSetupCardThroughTheWizardAndBackHome() async throws {
        let refusedBefore = TestNetworkGuard.refusedHosts.count
        let state = IsolatedAppState.make()
        let model = DiscoverViewModel(metadataSession: NoNetworkHarness.session())
        await model.load(configuration: MetadataProviderConfiguration())
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            HomeWithSetup(state: state, model: model)
                .environment(state)
                .environment(\.secureArtworkRequestPool, NoNetworkHarness.artworkPool()),
            width: 1_280, height: 900)
        defer { host.close() }

        // 1. Home: one card that names what the app needs.
        let card = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(6)) {
            screen(host).contains(Self.setupCardTitle)
        }
        let home = screen(host)
        try #require(card, "step 1, Home: no set-up card: \(home)")
        #expect(!home.contains { $0 == "Movies" || $0 == "Customize Home" }, "step 1, Home: catalogue controls with no catalogue: \(home)")
        try #require(press("Start Setup", in: host), "step 1, Home: Start Setup could not be pressed: \(home)")

        // 2. The wizard's welcome.
        let welcome = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(6)) { step(host) == "Step 1 of 5" }
        let welcomeText = screen(host)
        try #require(welcome, "step 2: Start Setup did not open the wizard's first step: \(welcomeText)")
        try #require(press("Get Started", in: host), "step 2, welcome: no Get Started: \(welcomeText)")

        // 3. The catalogue, left empty: it says what skipping means and offers Skip for Now
        // (journey J55: the catalogue comes before the streaming account).
        let catalogue = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { step(host) == "Step 2 of 5" }
        let catalogueText = screen(host)
        try #require(catalogue, "step 3: Get Started did not reach the catalogue step: \(catalogueText)")
        #expect(catalogueText.contains(Self.catalogueSkipNote), "step 3, catalogue: no note: \(catalogueText)")
        #expect(!catalogueText.contains("Continue"), "step 3, catalogue: Continue with no key: \(catalogueText)")
        try #require(press("Skip for Now", in: host), "step 3, catalogue: no Skip for Now: \(catalogueText)")

        // 4. The streaming account, left empty.
        let account = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { step(host) == "Step 3 of 5" }
        let accountText = screen(host)
        try #require(account, "step 4: skipping the catalogue did not reach the account step: \(accountText)")
        try #require(press("Skip for Now", in: host), "step 4, account: no Skip for Now with no key: \(accountText)")

        // 5. Defaults: Continue, once it is ready.
        let defaults = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { step(host) == "Step 4 of 5" }
        let defaultsText = screen(host)
        try #require(defaults, "step 5: skipping the catalogue did not reach the defaults step: \(defaultsText)")
        let continued = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { press("Continue", in: host) }
        try #require(continued, "step 5, defaults: Continue could not be pressed: \(screen(host))")

        // 6. The last step closes the wizard.
        let last = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { step(host) == "Step 5 of 5" }
        let lastText = screen(host)
        try #require(last, "step 6: Continue did not reach the last step: \(lastText)")
        try #require(press("Start Exploring", in: host), "step 6, last step: no Start Exploring: \(lastText)")
        let closed = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) {
            !state.isShowingSetup && host.rootView.window?.rootViewController?.presentedViewController == nil
        }
        try #require(closed, "step 6: Start Exploring did not close the wizard: \(screen(host))")

        // 7. Home again, as it was: nothing was configured.
        let back = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { screen(host).contains(Self.setupCardTitle) }
        #expect(back, "step 7, Home: the set-up card is gone after skipping everything: \(screen(host))")
        let tmdb = try await state.settingsManager.getString(key: SettingsKeys.tmdbApiKey)
        let debrid = try await state.database.fetchAllDebridConfigs()
        #expect((tmdb ?? "").isEmpty && debrid.isEmpty, "skipping saved a key or an account: TMDB \(tmdb ?? "none"), debrid \(debrid.count)")
        #expect(TestNetworkGuard.refusedHosts.count == refusedBefore, "no request may leave the test process")
    }

    // MARK: Journey 1b

    /// One catalogue title, served as Home's trending and Featured lineup.
    private struct JourneyCatalog: MetadataProvider {
        static let tmdbID = 7_300_001
        static let title = "Journey Harbor"
        private static func page() -> MetadataSearchResult {
            let item = MediaPreview(id: "movie-tmdb-\(tmdbID)", type: .movie, title: title, year: 2021,
                                    posterPath: "/journey-poster.jpg", backdropPath: "/journey-backdrop.jpg", tmdbId: tmdbID)
            return MetadataSearchResult(items: [item], page: 1, totalPages: 1, totalResults: 1)
        }
        func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult { Self.page() }
        func search(query: String, type: MediaType?, page: Int, year: Int?, language: String?) async throws
            -> MetadataSearchResult { Self.page() }
        func getDetail(id: String, type: MediaType) async throws -> MediaItem { MediaItem(id: id, type: type, title: Self.title) }
        func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult {
            type == .movie ? Self.page() : MetadataSearchResult(items: [], page: 1, totalPages: 1, totalResults: 0)
        }
        func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult { Self.page() }
        func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult { Self.page() }
        func searchPersonCredits(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult { Self.page() }
        func getGenres(type: MediaType) async throws -> [Genre] { [] }
        func getSeasons(tmdbId: Int) async throws -> [Season] { [] }
        func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] { [] }
        func getSeasons(id: String, type: MediaType) async throws -> [Season] { [] }
        func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] { [] }
        func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds { ExternalIds(imdbId: nil, tvdbId: nil) }
    }

    /// The search source: one ready-to-cache release of the title, and a record of what it was asked.
    private final class JourneyIndexer: TorrentIndexer, @unchecked Sendable {
        static let hash = "7300001a7300001a7300001a7300001a7300001a"
        let name = "Journey Source"
        private let lock = NSLock()
        private var asked: [String] = []
        var searches: [String] { lock.withLock { asked } }
        private func result() -> [TorrentResult] {
            [Fixtures.torrent(hash: Self.hash, title: "Journey.Harbor.2021.1080p.WEB-DL.x264", seeders: 120,
                              indexerName: name, sizeBytes: 2_400_000_000)]
        }
        func search(imdbId: String, type: MediaType, season: Int?, episode: Int?) async throws -> [TorrentResult] {
            lock.withLock { asked.append("id:\(imdbId)") }
            return result()
        }
        func searchByQuery(query: String, type: MediaType) async throws -> [TorrentResult] {
            lock.withLock { asked.append("title:\(query)") }
            return result()
        }
    }

    /// Journey 1b: Home's Featured banner Play opens the title page, the page runs its own source
    /// search, finds the version the debrid account has ready, and asks the browser to open the
    /// player with it. The journey stops at that request: the push is recorded, no player or engine
    /// is created. Stand-ins: the catalogue (Home's lineup and the title's TMDB record, served by
    /// URL path), one search source, and a debrid account whose service is the app's own QA fixture.
    @Test func homesBannerPlayGoesThroughTheTitlePagesSourceSearchToAPlayerRequest() async throws {
        let refusedBefore = TestNetworkGuard.refusedHosts.count
        let tmdbID = JourneyCatalog.tmdbID
        let tmdb = LiveCatalogHarness(tmdb: [
            "/3/movie/\(tmdbID)": ["id": tmdbID, "title": JourneyCatalog.title, "release_date": "2021-04-02", "runtime": 104,
                                  "overview": "A journey fixture.", "genres": [["id": 18, "name": "Drama"]], "vote_average": 7.1,
                                  "external_ids": ["imdb_id": "tt7300001"]],
        ])
        let database = try DatabaseManager(inMemoryNamed: "journey-play-\(UUID().uuidString)")
        try await database.migrate()
        let secrets = TestSecretStore()
        let streamURL = try #require(URL(string: "https://cdn.example.com/journey/Journey.Harbor.2021.1080p.WEB-DL.x264.mkv"))
        let fixture = QADebridFixture(hash: JourneyIndexer.hash, serviceType: .realDebrid, streamURLs: [streamURL],
                                      fileName: "Journey.Harbor.2021.1080p.WEB-DL.x264.mkv")
        let tokenKey = SecretKey.debridToken(service: .realDebrid, configId: "journey-account")
        try await secrets.setSecret("journey-token", for: tokenKey)
        try await database.saveDebridConfig(DebridConfig(id: "journey-account", serviceType: .realDebrid,
            apiTokenRef: SecretReference.encode(key: tokenKey), isActive: true, priority: 0, createdAt: Date(), updatedAt: Date()))
        let debrid = DebridManager(database: database, secretStore: secrets,
                                   serviceFactory: { _, _ in QADebridService(fixture: fixture) })
        try await debrid.initialize()
        let indexer = JourneyIndexer()
        let state = IsolatedAppState.make(database: database, secretStore: secrets, indexers: [indexer], debridManager: debrid)
        try await state.settingsManager.setString(key: SettingsKeys.tmdbApiKey, value: "fixture-not-a-key")
        let model = DiscoverViewModel(metadataConfigurationServiceFactory: { _ in JourneyCatalog() },
                                      metadataSession: NoNetworkHarness.session())
        await model.load(configuration: MetadataProviderConfiguration(tmdbApiKey: "fixture-not-a-key"))
        try #require(!model.featuredBackdrops.isEmpty, "fixture produced no Featured lineup")
        final class Requests { var pushed: [PlayerSessionRequest] = [] }
        let requests = Requests()
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            NavigationStack { DiscoverView(viewModel: model) }
                .environment(state)
                .environment(\.metadataSession, tmdb.session())
                .environment(\.secureArtworkRequestPool, NoNetworkHarness.artworkPool())
                // The title page loads some artwork outside the pool (candidate 61 refused one such
                // request on Home); with demand suspended nothing is fetched.
                .environment(\.artworkDemandSuspended, true)
                .environment(\.pushPlayerFromBrowser, BrowserPlayerPush { request in requests.pushed.append(request); return true }),
            width: 1_280, height: 1_000)
        defer { host.close() }
        func report() -> String {
            "searches \(indexer.searches), TMDB reads \(tmdb.reads), pushed \(requests.pushed.count), "
                + "session \(state.activePlayerSession?.mediaTitle ?? "none"); screen: \(screen(host))"
        }

        // 1. Home: the banner offers Play for the title.
        let play = "Play \(JourneyCatalog.title)"
        let banner = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(6)) { press(play, in: host) }
        let homeReport = report()
        try #require(banner, "step 1, Home: no \(play) on the banner: \(homeReport)")

        // 2. The title page opens on the title.
        let page = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(8)) {
            elements(host).contains { $0.accessibilityLabel == JourneyCatalog.title && $0.accessibilityTraits.contains(.header) }
        }
        let pageReport = report()
        #expect(page, "step 2: banner Play did not open the title page: \(pageReport)")

        // 3. Its own source search runs, and the ready version is opened.
        let asked = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(8)) { !indexer.searches.isEmpty }
        let searchReport = report()
        #expect(asked, "step 3: the title page asked no source: \(searchReport)")

        // 4. A player request carrying that version, and nothing else asked of the player.
        let requested = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) { !requests.pushed.isEmpty }
        let requestReport = report()
        try #require(requested, "step 4: no player request after the search: \(requestReport)")
        let request = try #require(requests.pushed.first)
        #expect(requests.pushed.count == 1, "more than one player request: \(requestReport)")
        #expect(request.stream.streamURL == streamURL, "the request carries \(request.stream.streamURL), not the ready version")
        #expect(request.mediaTitle == JourneyCatalog.title && request.mediaId == "movie-tmdb-\(tmdbID)" || request.imdbId == "tt7300001",
                "the request names another title: \(request.mediaTitle ?? "none") \(request.mediaId)")
        #expect(state.activePlayerSession?.id == request.id, "the app did not record the session it asked to open")
        #expect(TestNetworkGuard.refusedHosts.count == refusedBefore, "no request may leave the test process")
    }

    // MARK: Journey 1c

    /// A Real-Debrid-shaped stand-in (the fixes lane's J38 test uses the same shape): an https
    /// link for the first play, a renewed one when the same ready transfer is reopened.
    private actor ResumeProvider: DebridReadyTransferProviding {
        nonisolated let serviceType = DebridServiceType.realDebrid
        private(set) var reopened: [String] = []
        func validateToken() async throws -> Bool { true }
        func getAccountInfo() async throws -> DebridAccountInfo {
            DebridAccountInfo(username: "journey", email: nil, premiumExpiry: nil, isPremium: true)
        }
        func checkCache(hashes: [String]) async throws -> [String: CacheStatus] {
            Dictionary(uniqueKeysWithValues: hashes.map { ($0, .cached(fileId: nil, fileName: nil, fileSize: nil)) })
        }
        func addMagnet(hash: String) async throws -> String { "JOURNEY7" }
        func selectFiles(torrentId: String, fileIds: [Int]) async throws {}
        func getStreamURL(torrentId: String) async throws -> StreamInfo { link("https://1.1.1.1/journey-first") }
        func unrestrict(link: String) async throws -> URL { throw URLError(.unsupportedURL) }
        func getReadyStream(for reference: DebridReadyTransferReference) async throws -> StreamInfo {
            reopened.append(reference.torrentID)
            return link("https://1.1.1.1/journey-renewed")
        }
        private func link(_ url: String) -> StreamInfo {
            StreamInfo(streamURL: URL(string: url)!, quality: .hd1080p, codec: .h264, audio: .aac, source: .webDL,
                       hdr: .sdr, fileName: "Journey.Resume.2020.1080p.WEB-DL.x264.mkv", sizeBytes: 42,
                       debridService: serviceType.rawValue)
        }
    }

    /// Journey 1c: a title watched to 20:00 of 100:00 shows on Home's Continue Watching; pressing
    /// its card resumes it: the saved debrid file is reopened and the browser is asked to open the
    /// player at that position. Stops at the request (recorded; no player). The position is saved
    /// the way a played title saves it: from a stream the debrid manager resolved, with its
    /// recovery context. The fixes lane's J38 test covers the same reopening at model level and the
    /// QA fixture route; this is the mounted walk from Home.
    @Test func aSavedPositionResumesFromContinueWatchingIntoAPlayerRequestAtThatPosition() async throws {
        let refusedBefore = TestNetworkGuard.refusedHosts.count
        let database = try DatabaseManager(inMemoryNamed: "journey-resume-\(UUID().uuidString)")
        try await database.migrate()
        let secrets = TestSecretStore()
        let provider = ResumeProvider()
        let debrid = DebridManager(database: database, secretStore: secrets, serviceFactory: { _, _ in provider })
        _ = try await debrid.persistConfiguration(.init(id: "journey-resume-debrid", serviceType: .realDebrid, apiTokenRef: ""),
                                                  token: "journey-placeholder")
        let state = IsolatedAppState.make(database: database, secretStore: secrets, indexers: [], debridManager: debrid)
        state.selectedTab = .discover
        try await state.settingsManager.setString(key: SettingsKeys.tmdbApiKey, value: "fixture-not-a-key")

        // Watched once: the stream as the debrid manager resolved it, saved at 20 of 100 minutes.
        let hash = String(repeating: "7c", count: 20)
        let first = try await debrid.resolveInstantStream(hash: hash, preferredService: .realDebrid,
                                                         magnetURI: nil, seasonNumber: nil, episodeNumber: nil)
        let context = try #require(first.recoveryContext, "a resolved stream carries its recovery context")
        let contextJSON = try #require(String(data: try JSONEncoder().encode(context), encoding: .utf8))
        try await database.saveMediaItem(MediaItem(id: "tt7300002", type: .movie, title: "Journey Resume", year: 2020,
            posterPath: nil, backdropPath: nil, overview: nil, genres: [], imdbRating: nil, runtime: 100, status: nil,
            tmdbId: nil, lastFetched: Date()))
        try await database.saveWatchHistory(WatchHistory(id: "journey-resume-history", mediaId: "tt7300002", title: "Journey Resume",
            progress: 1_200, duration: 6_000, quality: "1080p", debridService: DebridServiceType.realDebrid.rawValue,
            streamURL: first.streamURL.absoluteString, recoveryContextJSON: contextJSON, watchedAt: Date(), isCompleted: false))

        let model = DiscoverViewModel(database: database, metadataConfigurationServiceFactory: { _ in JourneyCatalog() },
                                      metadataSession: NoNetworkHarness.session())
        await model.load(configuration: MetadataProviderConfiguration(tmdbApiKey: "fixture-not-a-key"))
        await model.loadContinueWatching()
        try #require(model.continueWatching.count == 1, "fixture: \(model.continueWatching.count) titles to continue")
        final class Requests { var pushed: [PlayerSessionRequest] = [] }
        let requests = Requests()
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            NavigationStack { DiscoverView(viewModel: model) }
                .environment(state)
                .environment(\.metadataSession, NoNetworkHarness.session())
                .environment(\.secureArtworkRequestPool, NoNetworkHarness.artworkPool())
                .environment(\.artworkDemandSuspended, true)
                .environment(\.pushPlayerFromBrowser, BrowserPlayerPush { request in requests.pushed.append(request); return true }),
            width: 1_280, height: 2_000)
        defer { host.close() }
        func report() async -> String {
            "reopened \(await provider.reopened), pushed \(requests.pushed.count), session \(state.activePlayerSession?.mediaTitle ?? "none"); "
                + "screen: \(screen(host))"
        }
        func card() -> NSObject? {
            elements(host).first {
                $0.accessibilityHint == "Resume from your saved position." && $0.accessibilityTraits.contains(.button)
                    && !$0.accessibilityTraits.contains(.notEnabled)
            }
        }

        // 1. Home: the title waits on Continue Watching with its time left.
        let shelf = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(6)) {
            card() != nil && screen(host).contains { $0.hasPrefix("Continue Watching") }
        }
        let homeReport = await report()
        try #require(shelf, "step 1, Home: no Continue Watching card to resume: \(homeReport)")

        // 2. Resume from the card.
        try #require(card()?.accessibilityActivate() == true, "step 2: the card could not be pressed: \(homeReport)")

        // 3. The saved file is reopened and the player is asked to open at the saved position.
        let requested = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) { !requests.pushed.isEmpty }
        let requestReport = await report()
        try #require(requested, "step 3: no player request after Resume: \(requestReport)")
        let request = try #require(requests.pushed.first)
        #expect(requests.pushed.count == 1, "more than one player request: \(requestReport)")
        #expect(await provider.reopened == ["JOURNEY7"], "the saved transfer was not reopened: \(requestReport)")
        #expect(request.stream.streamURL.absoluteString == "https://1.1.1.1/journey-renewed",
                "the request carries \(request.stream.streamURL), not the reopened file")
        let position = request.initialContinueWatchingResume ?? -1
        #expect(abs(position - 1_200) <= 5, "the request resumes at \(position) s, not the saved 1200 s (resumeOnOpen \(request.resumeOnOpen))")
        #expect(state.activePlayerSession?.id == request.id, "the app did not record the session it asked to open")
        #expect(TestNetworkGuard.refusedHosts.count == refusedBefore, "no request may leave the test process")
    }
}
#endif
