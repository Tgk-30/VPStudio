import SwiftUI
import Testing
import UIKit
@testable import VPStudio

#if os(visionOS)
private struct FilmographyStub: MetadataProvider {
    let credits: [MediaPreview]
    var capabilities: MetadataProviderCapabilities {
        MetadataProviderCapabilities(suppliesIMDbRatings: false, supportsYearFiltering: true,
            supportsGenreFiltering: false, supportsReleaseDateRangeFiltering: false,
            supportsOriginalLanguageFiltering: false, acceptsLegacyNumericIdentifiers: false,
            supportsPersonCreditSearch: true, discoverySemantics: .live, artworkCoverage: .none)
    }
    private func page(_ items: [MediaPreview]) -> MetadataSearchResult {
        MetadataSearchResult(items: items, page: 1, totalPages: 1, totalResults: items.count)
    }
    func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult { self.page([]) }
    func search(query: String, type: MediaType?, page: Int, year: Int?, language: String?) async throws
        -> MetadataSearchResult { self.page([]) }
    func getDetail(id: String, type: MediaType) async throws -> MediaItem { MediaItem(id: id, type: type, title: id) }
    func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult { self.page([]) }
    func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult { self.page([]) }
    func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult { self.page([]) }
    func searchPersonCredits(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult { self.page([]) }
    func getPersonFilmography(tmdbId: Int) async throws -> [MediaPreview] { credits }
    func getGenres(type: MediaType) async throws -> [Genre] { [] }
    func getSeasons(tmdbId: Int) async throws -> [Season] { [] }
    func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] { [] }
    func getSeasons(id: String, type: MediaType) async throws -> [Season] { [] }
    func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] { [] }
    func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds { ExternalIds(imdbId: nil, tvdbId: nil) }
}

/// The lead's journey, leg 2a (review/journey/FINDINGS.md). J21: the person page
/// looked like another app (pale glass, the name twice, full-width rows, a sort
/// button of another height). J24: selected chips had three looks.
@MainActor
@Suite("Journey batch 2", .serialized)
struct JourneyBatch2Tests {
    private func frames(_ root: UIView) -> [(label: String, frame: CGRect)] {
        let origin = root.accessibilityFrame.origin
        return SwiftUIViewDiagnosticHost.elements(root).map {
            ($0.accessibilityLabel ?? "", $0.accessibilityFrame.offsetBy(dx: -origin.x, dy: -origin.y))
        }
    }

    /// J21: the name once, the role below the photo, a poster grid, and one row of equal-height controls.
    @Test func thePersonPageIsAnOrdinaryPageWithAPosterGrid() async throws {
        let credits = (1...4).map {
            MediaPreview(id: "movie-tmdb-\(9_100 + $0)", type: .movie, title: "Credit \($0)", year: 2020 + $0)
        }
        let person = TitleCastMember(id: 77, name: "Ada Fixture", character: "Lead Role", profilePath: nil)
        let state = IsolatedAppState.make()
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            NavigationStack { PersonFilmographyView(person: person, provider: FilmographyStub(credits: credits)) }
                .environment(state).environment(\.secureArtworkRequestPool, NoNetworkHarness.artworkPool()),
            width: 1_280, height: 900)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) {
            host.accessibleText().contains("4 of 4 credits shown")
        }, "\(host.accessibleText())")
        let all = frames(host.rootView)
        print("JOURNEY_PERSON \(all.map { "\($0.label)@\(Int($0.frame.minX)),\(Int($0.frame.minY)) \(Int($0.frame.width))x\(Int($0.frame.height))" })")
        #expect(all.filter { $0.label == "Ada Fixture" }.count <= 1, "the name is shown more than once: \(all.map(\.label))")
        #expect(all.contains { $0.label == "Role: Lead Role" }, "\(all.map(\.label))")
        // Poster grid: the first two credits sit side by side.
        let cards = all.filter { $0.label.hasPrefix("Credit 1") || $0.label.hasPrefix("Credit 2") }
        try #require(cards.count >= 2, "\(all.map(\.label))")
        #expect(abs(cards[0].frame.minY - cards[1].frame.minY) < 2 && cards[0].frame.minX != cards[1].frame.minX,
                "credits are rows, not a grid: \(cards.map(\.frame))")
        // One row of equal-height controls.
        let controls = ["All Titles", "Movies", "TV Shows", "Sort credits"].compactMap { name in all.first { $0.label == name } }
        try #require(controls.count == 4, "\(all.map(\.label))")
        let height = controls[0].frame.height
        for control in controls {
            #expect(abs(control.frame.height - height) <= 1, "\(control.label) is \(control.frame.height) pt, not \(height)")
            #expect(abs(control.frame.midY - controls[0].frame.midY) <= 2, "\(control.label) sits on another row: \(control.frame)")
        }
    }

    private func pixel(_ view: some View, x: Int) throws -> (r: Int, g: Int, b: Int) {
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, .dark).background(Color(red: 0.07, green: 0.06, blue: 0.09)))
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try #require(CGContext(data: &data, width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let i = ((image.height / 2) * image.width + x) * 4
        return (Int(data[i]), Int(data[i + 1]), Int(data[i + 2]))
    }

    /// J24: a selected chip, the person page's category and the series page's season, draws the plum nav selection.
    @Test func selectedChipsUseThePlumSelection() throws {
        let plum = try pixel(VPNavSelectionBackground(isSelected: true, shape: Capsule()).frame(width: 140, height: 60), x: 30)
        let chip = try pixel(Button("Movies") {}.buttonStyle(VPButtonStyle(kind: .selected)).frame(width: 140, height: 60), x: 30)
        let white = try pixel(Button("Movies") {}.buttonStyle(VPButtonStyle(kind: .primary)).frame(width: 140, height: 60), x: 30)
        print("JOURNEY_CHIP plum=\(plum) chip=\(chip) white=\(white)")
        #expect(abs(chip.r - plum.r) <= 8 && abs(chip.g - plum.g) <= 8 && abs(chip.b - plum.b) <= 8, "\(chip) vs \(plum)")
        #expect(chip.g < white.g - 60, "the selected chip is still the white primary fill: \(chip)")
        let seasons = [Season(id: 1, seasonNumber: 1, name: "Season 1", episodeCount: 9),
                       Season(id: 2, seasonNumber: 2, name: "Season 2", episodeCount: 9)]
        let navigator = EpisodeSeasonNavigator(seasons: seasons, selectedNumber: 1, accessibilityID: "qa.season", onSelect: { _ in })
            .fixedSize()
        // Inside the chip's 16-point leading padding: x 30 fell on the "Season 1" text in run 67
        // and read the text colour (187, 179, 183), not the fill.
        let season = try pixel(navigator, x: Int(VPSpace.normal / 2))
        print("JOURNEY_SEASON \(season)")
        #expect(abs(season.r - plum.r) <= 10 && abs(season.g - plum.g) <= 10 && abs(season.b - plum.b) <= 10,
                "season chip \(season) vs plum \(plum)")
        #expect(!(season.r > season.g + 60), "the season chip is still coral: \(season)")
    }
}
#endif
