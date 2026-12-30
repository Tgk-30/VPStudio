#if os(visionOS)
import Foundation
import SwiftUI
import Testing
@testable import VPStudio

/// From a live-data review; recorded-shape OMDb and TMDB replies through
/// LiveCatalogHarness, no network, no keys.
@MainActor
@Suite("One synopsis and runtime per title", .serialized)
struct FeaturedDetailConsistencyTests {
    // MARK: (1) One synopsis and runtime per title

    /// OMDb and TMDB describe Dune: Part Two differently. The banner and the
    /// title page come from one provider stack and must agree, whichever
    /// identity the banner's preview carries.
    @Test(arguments: ["movie-tmdb-693134", "movie-omdb-tt15239678"])
    func theBannerAndTheTitlePageShowTheSameSynopsisAndRuntime(previewID: String) async throws {
        let tmdbMovie: [String: Any] = [
            "id": 693134, "title": "Dune: Part Two", "original_title": "Dune: Part Two",
            "release_date": "2024-02-27", "runtime": 166,
            "overview": "TMDB: Paul unites with Chani and the Fremen on a path of revenge.",
            "genres": [["id": 878, "name": "Science Fiction"]],
            "poster_path": "/tmdb-poster.jpg", "backdrop_path": "/tmdb-backdrop.jpg",
            "external_ids": ["imdb_id": "tt15239678"],
            "images": ["logos": [], "backdrops": [], "posters": []],
            "release_dates": ["results": []]
        ]
        let catalog = LiveCatalogHarness(
            tmdb: [
                "/3/movie/693134": tmdbMovie,
                "/3/movie/693134/external_ids": ["id": 693134, "imdb_id": "tt15239678"],
                "/3/find/tt15239678": ["movie_results": [[
                    "id": 693134, "title": "Dune: Part Two", "release_date": "2024-02-27",
                    "poster_path": "/tmdb-poster.jpg", "backdrop_path": "/tmdb-backdrop.jpg", "media_type": "movie"
                ]], "tv_results": []]
            ],
            omdb: ["tt15239678": [
                "Title": "Dune: Part Two", "Year": "2024", "Rated": "PG-13", "Released": "01 Mar 2024",
                "Runtime": "155 min", "Genre": "Action, Adventure, Drama",
                "Plot": "OMDb: Paul Atreides unites with the Fremen while seeking revenge.",
                "Poster": "N/A", "imdbRating": "8.5", "imdbID": "tt15239678", "Type": "movie", "Response": "True"
            ]])
        let provider = catalog.composite()
        let preview = MediaPreview(id: previewID, type: .movie, title: "Dune: Part Two", year: 2024, tmdbId: 693134)

        let banner = DiscoverFeaturedDetails()
        await banner.load([preview], using: provider)
        let shown = try #require(banner.details(for: preview), "the banner read failed: \(catalog.reads)")
        let page = try await provider.getDetail(id: preview.id, type: .movie)

        #expect(shown.overview != nil && page.overview != nil)
        #expect(shown.overview == page.overview, "banner: \(shown.overview ?? "nil") · page: \(page.overview ?? "nil")")
        #expect(shown.runtimeMinutes != nil && shown.runtimeMinutes == page.runtime,
                "banner: \(shown.runtimeMinutes.map(String.init) ?? "nil") min · page: \(page.runtime.map(String.init) ?? "nil") min")
    }
}
#endif
