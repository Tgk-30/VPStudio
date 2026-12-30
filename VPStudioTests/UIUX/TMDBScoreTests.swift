import Foundation
import SwiftUI
import Testing
@testable import VPStudio

/// OMDb is enrichment: with it, the IMDb rating; without it, TMDB's own score
/// labelled TMDB, never IMDb, and no empty chip. A TMDB title without an IMDb
/// ID says what source search does instead.
@MainActor
@Suite("TMDB score and missing IMDb note", .serialized)
struct TMDBScoreTests {
    private func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }

    @Test func imdbWinsAndTMDBNamesItselfAndZeroIsNoScore() {
        #expect(MediaRatingPolicy.score(imdb: 8.0, tmdb: 7.4) == .init(value: "8.0", source: "IMDb"))
        #expect(MediaRatingPolicy.score(imdb: nil, tmdb: 7.4) == .init(value: "7.4", source: "TMDB"))
        #expect(MediaRatingPolicy.score(imdb: nil, tmdb: 0) == nil)
        #expect(MediaRatingPolicy.score(imdb: nil, tmdb: nil) == nil)
        #expect(MediaRatingPolicy.score(imdb: nil, tmdb: 7.4)?.accessibilityLabel == "TMDB rating 7.4 out of 10")
    }

    @Test func tmdbRowsAndDetailsCarryTheirOwnScoreNotAnIMDbRating() throws {
        let row = try decoder().decode(TMDBSearchResult.self, from: Data(#"""
            {"id": 438631, "title": "Dune: Part Two", "media_type": "movie", "release_date": "2024-02-27",
             "vote_average": 8.1, "poster_path": "/p.jpg"}
            """#.utf8))
        let preview = try #require(row.toMediaPreview())
        #expect(preview.imdbRating == nil)
        #expect(preview.tmdbRating == 8.1)
        let detail = try decoder().decode(TMDBDetailResponse.self, from: Data(#"""
            {"id": 438631, "title": "Dune: Part Two", "release_date": "2024-02-27", "vote_average": 8.1,
             "runtime": 166, "genres": [], "external_ids": {"imdb_id": "tt15239678"}}
            """#.utf8))
        let item = detail.toMediaItem(type: .movie)
        #expect(item.imdbRating == nil)
        #expect(item.tmdbRating == 8.1)
    }

    @Test func theFactsRowShowsTMDBsScoreOnlyWithoutAnIMDbRating() {
        var tmdbOnly = MediaItem(id: "movie-tmdb-438631", type: .movie, title: "Dune: Part Two", year: 2024, tmdbId: 438_631)
        tmdbOnly.tmdbRating = 8.1
        let text = SwiftUIViewDiagnosticHost.accessibleText(
            DetailFactsRow(mediaType: .movie, item: tmdbOnly, seasons: [], contentRating: nil) { EmptyView() },
            width: 900, height: 200)
        #expect(text.contains("TMDB rating 8.1"), "\(text)")
        #expect(!text.contains { $0.contains("IMDb") }, "\(text)")

        var both = tmdbOnly
        both.imdbRating = 8.5
        let bothText = SwiftUIViewDiagnosticHost.accessibleText(
            DetailFactsRow(mediaType: .movie, item: both, seasons: [], contentRating: nil) { EmptyView() },
            width: 900, height: 200)
        #expect(bothText.contains("IMDb rating 8.5"), "\(bothText)")
        #expect(!bothText.contains { $0.contains("TMDB") }, "\(bothText)")

        let unrated = MediaItem(id: "movie-tmdb-1", type: .movie, title: "Unrated", year: 2026, tmdbId: 1)
        let unratedText = SwiftUIViewDiagnosticHost.accessibleText(
            DetailFactsRow(mediaType: .movie, item: unrated, seasons: [], contentRating: nil) { EmptyView() },
            width: 900, height: 200)
        #expect(!unratedText.contains { $0.contains("rating") }, "\(unratedText)")
    }

    @Test func aPosterLabelsATMDBScoreAsTMDB() {
        var preview = MediaPreview(id: "movie-tmdb-438631", type: .movie, title: "Dune: Part Two", year: 2024,
                                   tmdbId: 438_631)
        preview.tmdbRating = 8.1
        let text = SwiftUIViewDiagnosticHost.accessibleText(MediaCardView(item: preview), width: 300, height: 520)
        #expect(text.contains { $0.contains("TMDB rating 8.1 out of 10") }, "\(text)")
        #expect(!text.contains { $0.contains("IMDb rating") }, "\(text)")
    }

    @Test func aTMDBTitleWithoutAnIMDbIDSaysHowSourcesAreFound() {
        let tmdbOnly = MetadataProviderConfiguration(tmdbApiKey: "fixture-not-a-key")
        let noIMDb = MediaItem(id: "movie-tmdb-777", type: .movie, title: "Small Film", year: 2025, tmdbId: 777)
        let note = SeriesDetailPresentationPolicy.missingIMDbNote(item: noIMDb, configuration: tmdbOnly)
        #expect(note == "TMDB lists no IMDb ID for this title, so sources are searched by its name and year (2025).")
        let withIMDb = MediaItem(id: "movie-omdb-tt15239678", type: .movie, title: "Dune: Part Two", tmdbId: 438_631)
        #expect(SeriesDetailPresentationPolicy.missingIMDbNote(item: withIMDb, configuration: tmdbOnly) == nil)
        #expect(SeriesDetailPresentationPolicy.missingIMDbNote(item: nil, configuration: tmdbOnly) == nil)
    }
}
