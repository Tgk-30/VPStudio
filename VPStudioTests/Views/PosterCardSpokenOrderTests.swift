#if os(visionOS)
import Foundation
import SwiftUI
import Testing
@testable import VPStudio

/// A poster card is spoken title first, then type and year, then the rating
/// (IMDb's or TMDB's), and without a rating it names no rating at all.
@MainActor
@Suite("Poster card spoken order", .serialized)
struct PosterCardSpokenOrderTests {
    private func spoken(_ preview: MediaPreview) -> String {
        SwiftUIViewDiagnosticHost.accessibleText(MediaCardView(item: preview), width: 220, height: 420)
            .joined(separator: " | ")
    }

    private func preview(imdb: Double? = nil, tmdb: Double? = nil) -> MediaPreview {
        var item = MediaPreview(id: "movie-omdb-tt15239678", type: .movie, title: "Dune: Part Two", year: 2024,
                                imdbRating: imdb, tmdbId: 693134)
        item.tmdbRating = tmdb
        return item
    }

    @Test(arguments: [("IMDb", 8.5), ("TMDB", 8.1)])
    func titleThenTypeAndYearThenTheRating(source: String, score: Double) throws {
        let text = spoken(source == "IMDb" ? preview(imdb: score) : preview(tmdb: score))
        let title = try #require(text.range(of: "Dune: Part Two"), "\(text)")
        let year = try #require(text.range(of: "2024", range: title.upperBound..<text.endIndex), "year after title: \(text)")
        let rating = try #require(text.range(of: "\(source) rating \(score)", range: year.upperBound..<text.endIndex),
                                  "rating after year: \(text)")
        #expect(title.lowerBound < year.lowerBound && year.lowerBound < rating.lowerBound)
        #expect(text.range(of: "rating", options: .caseInsensitive, range: text.startIndex..<year.lowerBound) == nil,
                "a rating is spoken before the title or year: \(text)")
    }

    @Test func withoutARatingTheCardNamesNone() throws {
        let text = spoken(preview())
        let title = try #require(text.range(of: "Dune: Part Two"), "\(text)")
        #expect(text.range(of: "2024", range: title.upperBound..<text.endIndex) != nil, "\(text)")
        #expect(!text.localizedCaseInsensitiveContains("rating"), "\(text)")
    }
}
#endif
