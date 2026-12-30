#if os(visionOS)
import Foundation
import SwiftUI
import Testing
@testable import VPStudio

/// From a live-data review; recorded-shape OMDb and TMDB replies through
/// LiveCatalogHarness, no network, no keys.
@MainActor
@Suite("Search word ranking and near-duplicates", .serialized)
struct SearchWordRankingTests {
    // MARK: (4) Search ranking and near-duplicate titles

    /// A one-word search: titles containing the whole word come before titles
    /// where it is only the start of a longer word, regardless of provider order.
    @Test func aWholeTitleWordRanksAbovePartialWordMatches() async throws {
        let catalog = LiveCatalogHarness(omdbSearch: [
            ["Title": "Starship Troopers", "Year": "1997", "imdbID": "tt0120201", "Type": "movie", "Poster": "N/A"],
            ["Title": "Stardust", "Year": "2007", "imdbID": "tt0486655", "Type": "movie", "Poster": "N/A"],
            ["Title": "Star Wars", "Year": "1977", "imdbID": "tt0076759", "Type": "movie", "Poster": "N/A"],
            ["Title": "Lone Star", "Year": "1996", "imdbID": "tt0116905", "Type": "movie", "Poster": "N/A"]
        ])
        let lookup = try await TitleSearchQueryPolicy.search(service: catalog.omdbService(), query: "star", type: nil,
                                                             page: 1, year: nil, language: nil)
        let titles = lookup.result.items.map(\.title)
        try #require(Set(titles) == ["Starship Troopers", "Stardust", "Star Wars", "Lone Star"], "\(titles)")
        let whole = ["Star Wars", "Lone Star"].compactMap { titles.firstIndex(of: $0) }
        let partial = ["Starship Troopers", "Stardust"].compactMap { titles.firstIndex(of: $0) }
        #expect(whole.max()! < partial.min()!, "\(titles)")
    }

    /// The same release spelled with "&" and with "and" is one result.
    @Test func titlesDifferingOnlyByAmpersandAndAndAreListedOnce() async throws {
        let catalog = LiveCatalogHarness(omdbSearch: [
            ["Title": "Fast & Furious", "Year": "2009", "imdbID": "tt1013752", "Type": "movie", "Poster": "N/A"],
            ["Title": "Fast and Furious", "Year": "2009", "imdbID": "tt31013752", "Type": "movie", "Poster": "N/A"],
            ["Title": "Fast Five", "Year": "2011", "imdbID": "tt1596343", "Type": "movie", "Poster": "N/A"]
        ])
        let lookup = try await TitleSearchQueryPolicy.search(service: catalog.omdbService(), query: "fast", type: nil,
                                                             page: 1, year: nil, language: nil)
        let titles = lookup.result.items.map(\.title)
        let pair = titles.filter { $0.replacingOccurrences(of: "&", with: "and").lowercased() == "fast and furious" }
        #expect(pair.count == 1, "\(titles)")
        #expect(titles.contains("Fast Five"), "\(titles)")
    }
}
#endif
