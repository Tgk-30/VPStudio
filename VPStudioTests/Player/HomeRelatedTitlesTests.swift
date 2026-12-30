import Foundation
import Testing
@testable import VPStudio

/// Journey J66: a film started from Home ended without More Like This.
@MainActor
@Suite("Home related titles", .serialized)
struct HomeRelatedTitlesTests {
    /// Records each read; nothing leaves the process.
    private actor Catalog: DetailMetadataProviding {
        nonisolated var detailLookupPreference: DetailMetadataLookupPreference { .providerIDOrStableID }
        private(set) var reads: [String] = []
        let items: [MediaPreview]
        init(_ items: [MediaPreview]) { self.items = items }
        func getDetail(id: String, type: MediaType) async throws -> MediaItem { throw URLError(.unsupportedURL) }
        func getSeasons(id: String, type: MediaType) async throws -> [Season] { [] }
        func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] { [] }
        func getRecommendations(tmdbId: Int, type: MediaType, page: Int) async throws -> MetadataSearchResult {
            reads.append("\(type.rawValue) \(tmdbId)")
            return MetadataSearchResult(items: items, page: 1, totalPages: 1, totalResults: items.count)
        }
    }

    private let titles = [6_001, 6_101, 6_102, 6_103, 6_104].map { (number: Int) in
        MediaPreview(id: "movie-tmdb-\(number)", type: .movie, title: "Film \(number)", tmdbId: number)
    }

    private func state(_ change: (inout PlayerSessionRequest) -> Void = { _ in }) -> (AppState, UUID) {
        let state = IsolatedAppState.make()
        var request = PlayerSessionRequest(stream: Fixtures.stream(url: "https://example.test/film.mkv", fileName: "Film.mkv"),
                                           mediaTitle: "Film 6001", mediaId: "movie-tmdb-6001")
        request.tmdbId = 6_001
        change(&request)
        state.selectedTab = .discover
        state.activePlayerSession = request
        return (state, request.id)
    }

    @Test func aFilmStartedFromHomeEndsWithThreeOthersAndOpensTheChosenOneAboveHome() async throws {
        let catalog = Catalog(titles)
        let (state, session) = state()
        let read = try #require(state.loadHomeRelatedTitles(for: session, provider: catalog))
        #expect(state.loadHomeRelatedTitles(for: session, provider: catalog) == nil, "one read for one film")
        await read.value
        #expect(await catalog.reads == ["movie 6001"])
        #expect(state.homeRelatedTitles(for: session).map(\.id) == ["movie-tmdb-6101", "movie-tmdb-6102", "movie-tmdb-6103"],
                "three titles, never the film itself")
        #expect(state.homeRelatedTitles(for: UUID()).isEmpty, "another session's list")
        #expect(state.activePlayerSession?.moreLikeThis == nil, "Back to title stays with title pages (J67)")

        #expect(!state.openHomeRelatedTitle(titles[4], from: session), "not one of the three shown")
        #expect(state.discoverDetailRoute == nil)
        #expect(state.openHomeRelatedTitle(titles[2], from: session))
        #expect(state.discoverDetailRoute?.preview.id == "movie-tmdb-6102")
    }

    /// A catalogue can name the film by either number alone, so each half of the rule is tried
    /// without the other.
    @Test func theFilmIsLeftOutByEitherOfItsNumbers() async throws {
        let sameID = MediaPreview(id: "movie-tmdb-6001", type: .movie, title: "Film 6001")
        let sameNumber = MediaPreview(id: "tt6001001", type: .movie, title: "Film 6001", tmdbId: 6_001)
        for film in [sameID, sameNumber] {
            let (state, session) = state()
            await state.loadHomeRelatedTitles(for: session, provider: Catalog([film, titles[1]]))?.value
            #expect(state.homeRelatedTitles(for: session).map(\.id) == ["movie-tmdb-6101"], "\(film.id)")
        }
    }

    @Test func anEpisodeAsksForItsSeries() async throws {
        let catalog = Catalog(titles)
        let (state, session) = state { $0.episodeId = "s01e02" }
        await state.loadHomeRelatedTitles(for: session, provider: catalog)?.value
        #expect(await catalog.reads == ["series 6001"])
    }

    /// The title page brings its own list; a download or a local file has no catalogue behind it.
    @Test func nothingIsReadWhereTheRowDoesNotBelong() async throws {
        let catalog = Catalog(titles)
        let own = try #require(PlayerMoreLikeThis(originTitleID: "movie-tmdb-6001", titles: titles))
        for change in [{ $0.moreLikeThis = own }, { $0.playbackScope = .downloadsOnly }, { $0.tmdbId = nil }] as [(inout PlayerSessionRequest) -> Void] {
            let (state, session) = state(change)
            #expect(state.loadHomeRelatedTitles(for: session, provider: catalog) == nil)
        }
        let (library, first) = state()
        library.selectedTab = .library
        #expect(library.loadHomeRelatedTitles(for: first, provider: catalog) == nil)
        let (page, second) = state()
        page.discoverDetailRoute = DiscoverNavigationPolicy.browseRoute(for: titles[0])
        #expect(page.loadHomeRelatedTitles(for: second, provider: catalog) == nil)
        #expect(await catalog.reads.isEmpty)
    }

    @Test func offlineReadsNothing() async throws {
        let catalog = Catalog(titles)
        let (state, session) = state()
        let before = NetworkModeState.shared.mode
        NetworkModeState.shared.mode = .offline
        defer { NetworkModeState.shared.mode = before }
        #expect(state.loadHomeRelatedTitles(for: session, provider: catalog) == nil)
        #expect(await catalog.reads.isEmpty && state.homeRelatedTitles(for: session).isEmpty)
    }

    /// The list arrives after the viewer left: nothing is kept for a film that is gone.
    @Test func aListForAClosedFilmIsDropped() async throws {
        let (state, session) = state()
        let read = try #require(state.loadHomeRelatedTitles(for: session, provider: Catalog(titles)))
        state.activePlayerSession = nil
        await read.value
        #expect(state.homeRelatedTitles?.titles.isEmpty == true)
    }
}
