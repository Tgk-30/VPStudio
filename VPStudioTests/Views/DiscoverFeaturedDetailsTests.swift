import CoreGraphics
import Foundation
import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import VPStudio

private typealias Logo = FeaturedTitleDetails.Logo

private func logo(_ path: String, _ language: String?, ratio: Double = 3, votes: Double = 5, width: Int = 800) -> Logo {
    Logo(filePath: path, language: language, aspectRatio: ratio, voteAverage: votes, width: width)
}

@Suite("Featured banner logo choice")
struct FeaturedTitleLogoPolicyTests {
    @Test func catalogLanguageThenEnglishThenLanguageNeutral() {
        let logos = [logo("/neutral.png", nil, votes: 9), logo("/en.png", "en", votes: 6), logo("/fr.png", "fr", votes: 1)]
        #expect(FeaturedTitleLogoPolicy.preferred(in: logos, language: .french)?.filePath == "/fr.png")
        #expect(FeaturedTitleLogoPolicy.preferred(in: logos, language: .english)?.filePath == "/en.png")
        #expect(FeaturedTitleLogoPolicy.preferred(in: logos, language: .german)?.filePath == "/en.png")
        #expect(FeaturedTitleLogoPolicy.preferred(in: [logos[0], logos[2]], language: .japanese)?.filePath == "/neutral.png")
        // Another market's lettering is never chosen.
        #expect(FeaturedTitleLogoPolicy.preferred(in: [logo("/ja.png", "ja")], language: .english) == nil)
    }

    @Test func bestVotedThenWidestWithinALanguage() {
        let logos = [logo("/a.png", "en", votes: 5, width: 400), logo("/b.png", "en", votes: 7, width: 300),
                     logo("/c.png", "en", votes: 7, width: 900)]
        #expect(FeaturedTitleLogoPolicy.preferred(in: logos, language: .english)?.filePath == "/c.png")
    }

    @Test func rejectsVectorAndTallMarks() {
        #expect(FeaturedTitleLogoPolicy.preferred(in: [logo("/vector.svg", "en")], language: .english) == nil)
        #expect(FeaturedTitleLogoPolicy.preferred(in: [logo("/stack.png", "en", ratio: 1.1)], language: .english) == nil)
        #expect(FeaturedTitleLogoPolicy.preferred(in: [logo("/nan.png", "en", ratio: .nan)], language: .english) == nil)
        let chosen = FeaturedTitleLogoPolicy.preferred(in: [logo("/stack.png", "en", ratio: 1.1), logo("/wide.png", nil)],
                                                       language: .english)
        #expect(chosen?.filePath == "/wide.png")
    }

    @Test func urlUsesTheBannerRenditionOnTMDB() throws {
        let url = try #require(FeaturedTitleLogoPolicy.url(for: logo("/wordmark.png", "en")))
        // w500 was upscaled about 1.7× in a 420pt (840 px) logo slot.
        #expect(url.absoluteString == "https://image.tmdb.org/t/p/original/wordmark.png")
        #expect(DiscoverFeaturedStageLayout.logoPixelSize >= Int(DiscoverFeaturedStageLayout.logoWidth * 2))
        #expect(DiscoverFeaturedStageLayout.logoPixelSize <= SecureArtworkImagePolicy.thumbnailDimension)
        #expect(PublicTMDBArtwork.asset(for: url) != nil)
        #expect(FeaturedTitleLogoPolicy.url(for: nil) == nil)
        #expect(FeaturedTitleLogoPolicy.url(for: logo("https://example.com/x.png", "en")) == nil)
    }
}

@Suite("Featured banner TMDB details")
struct TMDBFeaturedDetailsResponseTests {
    private func decode(_ json: String) throws -> TMDBFeaturedDetailsResponse {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(TMDBFeaturedDetailsResponse.self, from: Data(json.utf8))
    }

    @Test func movieCarriesLogosRuntimeAndOneRegionalCertification() throws {
        let response = try decode("""
        {"id": 569094, "overview": "Miles returns.", "runtime": 140,
         "genres": [{"id": 16, "name": "Animation"}, {"id": 28, "name": "Action"}, {"id": 12, "name": "Adventure"}],
         "images": {"logos": [{"file_path": "/logo.png", "iso_639_1": "en", "aspect_ratio": 3.4, "vote_average": 5.3, "width": 1500},
                              {"file_path": "/bad", "iso_639_1": "en"}]},
         "release_dates": {"results": [
            {"iso_3166_1": "US", "release_dates": [{"certification": "PG"}, {"certification": ""}, {"certification": "PG"}]},
            {"iso_3166_1": "GB", "release_dates": [{"certification": "12A"}]}]}}
        """)
        let details = response.details(titleID: "movie-tmdb-569094", type: .movie, region: .us)
        #expect(details.titleID == "movie-tmdb-569094")
        #expect(details.overview == "Miles returns.")
        #expect(details.genres == ["Animation", "Action", "Adventure"])
        #expect(details.runtimeMinutes == 140 && details.seasonCount == nil)
        #expect(details.contentRating == "PG")
        #expect(details.logos == [Logo(filePath: "/logo.png", language: "en", aspectRatio: 3.4, voteAverage: 5.3, width: 1500)])
        #expect(response.details(titleID: "x", type: .movie, region: .uk).contentRating == "12A")
        #expect(response.details(titleID: "x", type: .movie, region: .japan).contentRating == nil)
    }

    @Test func conflictingCutsInOneMarketShowNoRating() throws {
        let response = try decode("""
        {"id": 1, "release_dates": {"results": [{"iso_3166_1": "US",
            "release_dates": [{"certification": "R"}, {"certification": "NC-17"}]}]}}
        """)
        #expect(response.details(titleID: "m", type: .movie, region: .us).contentRating == nil)
    }

    @Test func seriesUsesSeasonsAndContentRatings() throws {
        let response = try decode("""
        {"id": 126308, "number_of_seasons": 1, "episode_run_time": [58], "genres": [{"id": 18, "name": "Drama"}],
         "content_ratings": {"results": [{"iso_3166_1": "US", "rating": "TV-MA"}]}}
        """)
        let details = response.details(titleID: "series-tmdb-126308", type: .series, region: .us)
        #expect(details.seasonCount == 1 && details.runtimeMinutes == nil)
        #expect(details.contentRating == "TV-MA")
    }

    @Test func malformedOptionalSectionsDoNotFailTheRead() throws {
        let response = try decode("""
        {"id": 7, "genres": "oops", "images": {"logos": 4}, "release_dates": [], "runtime": "long"}
        """)
        let details = response.details(titleID: "m", type: .movie, region: .us)
        #expect(details.genres.isEmpty && details.logos.isEmpty && details.runtimeMinutes == nil && details.contentRating == nil)
    }
}

@Suite("Featured banner metadata line")
struct FeaturedHeroMetadataPolicyTests {
    private let movie = MediaPreview(id: "movie-tmdb-569094", type: .movie, title: "Across the Spider-Verse",
                                     year: 2023, imdbRating: 8.6, tmdbId: 569094)
    private let series = MediaPreview(id: "series-omdb-tt2788316", type: .series, title: "Shogun", year: 2024, imdbRating: 8.6)

    @Test func movieLineReadsYearGenresRuntimeRating() {
        let details = FeaturedTitleDetails(titleID: movie.id, type: .movie, genres: ["Animation", "Action", "Adventure"],
                                           runtimeMinutes: 140, contentRating: "PG")
        #expect(FeaturedHeroMetadataPolicy.line(for: movie, details: details) == "2023 · Animation, Action · 2h 20m · PG")
    }

    @Test func seriesLineCountsSeasonsAndFallsBackToIMDb() {
        let details = FeaturedTitleDetails(titleID: series.id, type: .series, genres: ["Drama"], seasonCount: 1)
        #expect(FeaturedHeroMetadataPolicy.line(for: series, details: details) == "2024 · Drama · 1 Season · IMDb 8.6")
        var three = details
        three.seasonCount = 3
        #expect(FeaturedHeroMetadataPolicy.fields(for: series, details: three).contains("3 Seasons"))
    }

    @Test func withoutDetailsTheLineStillDescribesTheTitle() {
        #expect(FeaturedHeroMetadataPolicy.line(for: series, details: nil) == "2024 · \(MediaType.series.displayName) · IMDb 8.6")
        #expect(FeaturedHeroMetadataPolicy.synopsis(for: series, details: nil) == nil)
    }

    @Test func anotherTitlesDetailsNeverDecorateTheBanner() {
        let other = FeaturedTitleDetails(titleID: "movie-tmdb-1", type: .movie, overview: "Wrong", genres: ["Horror"],
                                         runtimeMinutes: 90, logos: [logo("/wrong.png", "en")])
        #expect(FeaturedHeroMetadataPolicy.line(for: movie, details: other) == "2023 · \(MediaType.movie.displayName) · IMDb 8.6")
        #expect(FeaturedHeroMetadataPolicy.synopsis(for: movie, details: other) == nil)
        #expect(FeaturedHeroMetadataPolicy.logoURL(for: movie, details: other, language: .english) == nil)
        let wrongType = FeaturedTitleDetails(titleID: movie.id, type: .series, overview: "Wrong")
        #expect(FeaturedHeroMetadataPolicy.synopsis(for: movie, details: wrongType) == nil)
    }

    @Test func runtimeAndSynopsisFormatting() {
        #expect(FeaturedHeroMetadataPolicy.runtimeLabel(minutes: 45) == "45m")
        #expect(FeaturedHeroMetadataPolicy.runtimeLabel(minutes: 120) == "2h")
        #expect(FeaturedHeroMetadataPolicy.runtimeLabel(minutes: 0) == nil)
        #expect(FeaturedHeroMetadataPolicy.runtimeLabel(minutes: nil) == nil)
        let blank = FeaturedTitleDetails(titleID: movie.id, type: .movie, overview: "  \n ")
        #expect(FeaturedHeroMetadataPolicy.synopsis(for: movie, details: blank) == nil)
        let padded = FeaturedTitleDetails(titleID: movie.id, type: .movie, overview: "  Miles returns. ")
        #expect(FeaturedHeroMetadataPolicy.synopsis(for: movie, details: padded) == "Miles returns.")
    }

    @Test func omdbDetailSuppliesSynopsisGenresAndRuntimeButNoLogo() {
        let detail = MediaItem(id: "movie-omdb-tt9362722", type: .movie, title: "Across the Spider-Verse",
                               overview: "Miles returns.", genres: ["Animation", "Action"], runtime: 140)
        let details = FeaturedTitleDetails(titleID: movie.id, type: .movie, detail: detail)
        #expect(FeaturedHeroMetadataPolicy.line(for: movie, details: details) == "2023 · Animation, Action · 2h 20m · IMDb 8.6")
        #expect(FeaturedHeroMetadataPolicy.logoURL(for: movie, details: details, language: .english) == nil)
        let seriesDetail = MediaItem(id: series.id, type: .series, title: "Shogun", runtime: 58)
        #expect(FeaturedTitleDetails(titleID: series.id, type: .series, detail: seriesDetail).runtimeMinutes == nil)
    }
}

// MARK: - Details store

private actor FeaturedReadLog {
    var featured: [String] = []
    var details: [String] = []
    func recordFeatured(_ id: String) { featured.append(id) }
    func recordDetail(_ id: String) { details.append(id) }
}

private struct FeaturedDetailsProvider: MetadataProvider {
    let log: FeaturedReadLog
    var supportsTMDB = true
    var gate: AsyncStream<Void>? = nil

    func getFeaturedDetails(for item: MediaPreview) async throws -> FeaturedTitleDetails {
        await log.recordFeatured(item.id)
        if let gate { for await _ in gate { break } }
        try Task.checkCancellation()
        guard supportsTMDB else { throw MetadataProviderError.unsupportedIdentifier("featured-details") }
        return FeaturedTitleDetails(titleID: item.id, type: item.type, overview: "TMDB \(item.title)",
                                    logos: [logo("/\(item.title).png", "en")])
    }

    func getDetail(id: String, type: MediaType) async throws -> MediaItem {
        await log.recordDetail(id)
        return MediaItem(id: id, type: type, title: "Detail", overview: "OMDb overview", genres: ["Drama"], runtime: 101)
    }

    private var empty: MetadataSearchResult { MetadataSearchResult(items: [], page: 1, totalPages: 1, totalResults: 0) }
    func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult { empty }
    func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult { empty }
    func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult { empty }
    func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult { empty }
    func searchPersonCredits(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult { empty }
    func getRecommendations(tmdbId: Int, type: MediaType, page: Int) async throws -> MetadataSearchResult { empty }
    func getGenres(type: MediaType) async throws -> [Genre] { [] }
    func getSeasons(tmdbId: Int) async throws -> [Season] { [] }
    func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] { [] }
    func getSeasons(id: String, type: MediaType) async throws -> [Season] { [] }
    func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] { [] }
    func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds { ExternalIds(imdbId: nil, tvdbId: nil) }
}

@MainActor
@Suite("Featured banner details store")
struct DiscoverFeaturedDetailsStoreTests {
    private let one = MediaPreview(id: "movie-tmdb-1", type: .movie, title: "One", tmdbId: 1)
    private let two = MediaPreview(id: "series-omdb-tt2", type: .series, title: "Two")

    @Test func readsEachTitleOnceAndKeysByCatalogID() async {
        let log = FeaturedReadLog()
        let store = DiscoverFeaturedDetails()
        let provider = FeaturedDetailsProvider(log: log)
        await store.load([one, two], using: provider)
        await store.load([one, two], using: provider)
        #expect(await log.featured == [one.id, two.id])
        #expect(store.details(for: one)?.overview == "TMDB One")
        #expect(store.details(for: two)?.titleID == two.id)
        var sameIDOtherType = one
        sameIDOtherType.type = .series
        #expect(store.details(for: sameIDOtherType) == nil)
    }

    @Test func withoutTMDBTheOrdinaryDetailFillsTheBanner() async {
        let log = FeaturedReadLog()
        let store = DiscoverFeaturedDetails()
        await store.load([two], using: FeaturedDetailsProvider(log: log, supportsTMDB: false))
        #expect(await log.details == [two.id])
        let details = store.details(for: two)
        #expect(details?.overview == "OMDb overview" && details?.genres == ["Drama"])
        #expect(details?.runtimeMinutes == nil) // a series shows seasons, never an episode length
        #expect(details?.logos.isEmpty == true)
    }

    @Test func aProviderChangeDropsLateRepliesAndAllowsANewRead() async {
        let log = FeaturedReadLog()
        let store = DiscoverFeaturedDetails()
        let (gate, open) = AsyncStream<Void>.makeStream()
        let load = Task { await store.load([one], using: FeaturedDetailsProvider(log: log, gate: gate)) }
        while await log.featured.isEmpty { await Task.yield() }
        store.reset()
        open.yield()
        await load.value
        #expect(store.details(for: one) == nil)
        await store.load([one], using: FeaturedDetailsProvider(log: log))
        #expect(store.details(for: one)?.overview == "TMDB One")
        #expect(await log.featured.count == 2)
    }

    @Test func aCancelledReadIsNotRememberedAsAFailure() async {
        let log = FeaturedReadLog()
        let store = DiscoverFeaturedDetails()
        let (gate, open) = AsyncStream<Void>.makeStream()
        let load = Task { await store.load([one], using: FeaturedDetailsProvider(log: log, gate: gate)) }
        while await log.featured.isEmpty { await Task.yield() }
        load.cancel()
        open.yield()
        await load.value
        #expect(store.details(for: one) == nil)
        await store.load([one], using: FeaturedDetailsProvider(log: log))
        #expect(store.details(for: one) != nil)
    }

    @Test func aProviderChangeAsksAgainForTheTitleAlreadyOnScreen() async {
        let log = FeaturedReadLog()
        let store = DiscoverFeaturedDetails()
        await store.load([one], using: FeaturedDetailsProvider(log: log))
        let before = DiscoverFeaturedDetailLoad(titles: [one.id], generation: store.generation)
        store.reset()
        // The banner's request for the same selection is a new one.
        let after = DiscoverFeaturedDetailLoad(titles: [one.id], generation: store.generation)
        #expect(before != after)
        #expect(store.details(for: one) == nil)
        await store.load([one], using: FeaturedDetailsProvider(log: log))
        #expect(store.details(for: one) != nil)
        #expect(await log.featured.count == 2)
    }

    @Test func evictionKeepsTheStoreBounded() async {
        let log = FeaturedReadLog()
        let store = DiscoverFeaturedDetails()
        let items = (0..<(DiscoverFeaturedDetails.capacity + 5)).map {
            MediaPreview(id: "movie-tmdb-\($0 + 10)", type: .movie, title: "T\($0)", tmdbId: $0 + 10)
        }
        await store.load(items, using: FeaturedDetailsProvider(log: log))
        #expect(store.byTitle.count == DiscoverFeaturedDetails.capacity)
        #expect(store.details(for: items[0]) == nil)
        #expect(store.details(for: items.last!) != nil)
    }
}

// MARK: - Rendering

@MainActor
@Suite("Featured banner rendering")
struct FeaturedHeroLogoRenderTests {
    /// Opaque magenta inside a transparent canvas, like a wordmark PNG.
    private func wordmark() throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: 600, height: 160, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.clear(CGRect(x: 0, y: 0, width: 600, height: 160))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 20, width: 600, height: 120))
        return try #require(context.makeImage())
    }

    private func magentaPixels(_ image: CGImage) throws -> Int {
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let context = try #require(CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var count = 0
        for index in stride(from: 0, to: pixels.count, by: 4)
        // Colour management renders pure magenta at about (255, 64, 255).
        where pixels[index] > 200 && pixels[index + 1] < 120 && pixels[index + 2] > 200 { count += 1 }
        return count
    }

    private func render(_ item: MediaPreview, details: FeaturedTitleDetails?, stacked: Bool = false,
                        size: DynamicTypeSize = .large) throws -> CGImage {
        let banner = FeaturedHeroView(item: item, height: 440, stacksInformation: stacked, requestsEnabled: false,
                                      edgeToEdge: true, details: details, onPlay: {}, onShowInfo: {})
            .frame(width: 1_200)
            .background(Color.black)
            .environment(\.dynamicTypeSize, size)
            .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: banner)
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        if let path = ProcessInfo.processInfo.environment["VPSTUDIO_FEATURED_LOGO_OUTPUT"] {
            let name = "\(details?.logos.isEmpty == false ? "logo" : "typeset")-\(stacked ? "stacked" : "banner")-\(size).png"
            try UIImage(cgImage: image).pngData()?.write(to: URL(fileURLWithPath: path).appending(path: name))
        }
        return image
    }

    @Test func aCachedLogoReplacesTheTypesetTitleAndFallsBackWithoutOne() throws {
        let path = "/vp-featured-logo-\(UUID().uuidString.prefix(8)).png"
        let item = MediaPreview(id: "movie-tmdb-42", type: .movie, title: "Harbor Lights", year: 2024, tmdbId: 42)
        let details = FeaturedTitleDetails(titleID: item.id, type: .movie, overview: "A lighthouse keeper.",
                                           genres: ["Drama"], runtimeMinutes: 118, contentRating: "PG-13",
                                           logos: [logo(path, "en", ratio: 3.75)])
        let url = try #require(FeaturedHeroMetadataPolicy.logoURL(for: item, details: details, language: .english))
        let cache = SecureArtworkMemoryCache.shared
        // The shared cache also serves the running app; seed it again if a
        // concurrent clear dropped the bitmap before the render read it.
        var painted = 0, cached = false
        var withLogo: CGImage?
        for _ in 0..<3 where painted <= 5_000 {
            cache.store(try wordmark(), for: url, maximumPixelSize: DiscoverFeaturedStageLayout.logoPixelSize)
            let image = try render(item, details: details)
            cached = cache.image(for: url, maximumPixelSize: DiscoverFeaturedStageLayout.logoPixelSize) != nil
            painted = try magentaPixels(image)
            withLogo = image
        }
        let rendered = try #require(withLogo)
        #expect(rendered.width == 1_200 && rendered.height >= 440)
        #expect(painted > 5_000, "logo pixels \(painted); bitmap still cached: \(cached)")

        var textOnly = details
        textOnly.logos = []
        #expect(try magentaPixels(try render(item, details: textOnly)) < 500)
        // Large text keeps the typeset title, which scales with Dynamic Type.
        #expect(try magentaPixels(try render(item, details: details, stacked: true, size: .accessibility5)) < 500)
    }

    @Test func homeStagePaintsBothTopCornersButNotTheStackedCardMargins() throws {
        let item = MediaPreview(id: "feature", type: .movie, title: "Harbor")
        let app = AppState(testHooks: .init())
        for stacked in [false, true] {
            let stage = DiscoverFeaturedStage(items: [item], workspace: DiscoverFeaturedWorkspace(),
                height: 440, stacksInformation: stacked, isSurfaceActive: false, primaryAction: { _ in .play },
                isOpening: false, onPlay: { _, _ in Issue.record("Unexpected playback") }, onDetails: { _ in })
                .environment(app).environment(\.artworkDemandSuspended, true)
                .frame(width: 1_200).environment(\.colorScheme, .dark)
            let image = try #require(ImageRenderer(content: stage).cgImage)
            let width = image.width
            let rgba = try TestBitmap.rgba(image)
            func alpha(_ x: Int) -> UInt8 { rgba[4 * (width + x) + 3] }
            // The bottom of the banner fades into the page; sample only the top.
            #expect(alpha(width / 2) > 200)
            for x in [1, width - 2] {
                #expect(alpha(x) == (stacked ? 0 : 255), "stacked=\(stacked), x=\(x)")
            }
        }
    }

    @Test func compactFeaturedActionsMoveInBothDirectionsAndToggleRotation() {
        let choices = DiscoverHeroPresentationPolicy.controlItems(for: ["A", "B", "C"].map {
            MediaPreview(id: $0, type: .movie, title: $0)
        })
        for autoplay in [true, false] {
            var actions: [String] = []
            let host = SwiftUIViewDiagnosticHost.LiveHost(DiscoverFeaturedTitleControls(choices: choices,
                selectedIndex: 0, autoplayEnabled: autoplay, allowsRotationControl: true,
                onSelect: { actions.append($0.title) }, onShowLineup: { actions.append("lineup") },
                onToggleAutoplay: { actions.append("toggle") }, overlaysBanner: true))
            defer { host.close() }
            #expect(host.activate("Featured lineup"))
            #expect(host.activate("Next featured title"))
            #expect(host.activate("Previous featured title"))
            #expect(host.activate(autoplay ? "Pause Rotation" : "Start Rotation"))
            #expect(actions == ["lineup", "B", "C", "toggle"], "\(host.accessibleText())")
        }
    }

    @Test func titleControlsCapsuleFitsTheSpaceTheBannerKeepsClear() throws {
        for count in [2, 5, 10, 14] {
            for rotation in [true, false] {
                let choices = DiscoverHeroPresentationPolicy.controlItems(for: (0..<count).map {
                    MediaPreview(id: "t\($0)", type: .movie, title: "Title \($0)")
                })
                let controls = DiscoverFeaturedTitleControls(choices: choices, selectedIndex: 1, autoplayEnabled: true,
                    allowsRotationControl: rotation, onSelect: { _ in }, onShowLineup: {}, onToggleAutoplay: {},
                    overlaysBanner: true)
                let renderer = ImageRenderer(content: controls.environment(\.colorScheme, .dark))
                renderer.scale = 1
                let image = try #require(renderer.cgImage)
                let reserve = DiscoverFeaturedTitleControls.overlayWidth(count: count, allowsRotationControl: rotation)
                #expect(CGFloat(image.width) <= reserve + 1, "\(count) titles, rotation \(rotation): \(image.width) > \(reserve)")
                #expect(CGFloat(image.height) <= VPSpace.minTapTarget)
            }
        }
    }

    /// Measured 2026-12-19: at .xLarge every Home height (340–560pt) held the
    /// worst-case copy, so only banners under 320pt stack.
    @Test func extraLargeTextStacksWheneverTheBannerCouldNotHoldIt() throws {
        let item = MediaPreview(id: "movie-tmdb-77", type: .movie, title: "The Last Evening at the Old Observatory",
                                year: 2024, imdbRating: 7.8, tmdbId: 77)
        let details = FeaturedTitleDetails(titleID: item.id, type: .movie,
            overview: String(repeating: "A long synopsis that runs well past two lines of copy. ", count: 6),
            genres: ["Drama", "Mystery"], runtimeMinutes: 128, contentRating: "PG-13")
        let action = DiscoverFeaturedPlaybackPresentation(title: "Resume", context: "Resume from 1h 4m · 1h 2m left")
        var natural: [String] = []
        for height in [CGFloat(340), 380, 420, 440, 480, 560] {
            let banner = FeaturedHeroView(item: item, height: height, primaryAction: action, requestsEnabled: false,
                                          edgeToEdge: true, details: details, onPlay: {}, onShowInfo: {})
                .frame(width: 1_280)
                .environment(\.dynamicTypeSize, .xLarge)
                .environment(\.colorScheme, .dark)
            let renderer = ImageRenderer(content: banner)
            renderer.scale = 1
            let image = try #require(renderer.cgImage)
            natural.append("\(Int(height))→\(image.height)")
            if !DiscoverFeaturedStageLayout.stacksInformation(viewportIsNarrow: false, textSize: .xLarge, heroHeight: height) {
                // The pager clips the banner at its height: the copy must fit.
                #expect(CGFloat(image.height) <= height + 1, "\(height)pt banner needs \(image.height)pt")
            }
        }
        print("FEATURED_XLARGE natural heights:", natural.joined(separator: " "))
    }

    @Test func logoHeightScalesWithTheBannerWithinBounds() {
        #expect(DiscoverFeaturedStageLayout.logoHeight(bannerHeight: 200) == 72)
        #expect(abs(DiscoverFeaturedStageLayout.logoHeight(bannerHeight: 440) - 114.4) < 0.01)
        #expect(DiscoverFeaturedStageLayout.logoHeight(bannerHeight: 900) == 150)
        #expect(DiscoverFeaturedStageLayout.logoHeight(bannerHeight: .nan) == 96)
    }
}

@Suite("Featured banner watchlist")
struct DiscoverFeaturedWatchlistMembershipTests {
    @Test func membershipBelongsToOneTitle() {
        let item = MediaPreview(id: "movie-tmdb-1", type: .movie, title: "One")
        var other = item
        other.id = "movie-tmdb-2"
        let saved = DiscoverFeaturedWatchlistMembership(titleID: item.id, saved: true)
        #expect(saved.isSaved(item))
        #expect(!saved.isSaved(other))
    }

    @Test @MainActor func aFailedMembershipReadIsTriedAgainSoThePlusIsNotStuck() async {
        var calls = 0
        let read = await DiscoverFeaturedWatchlistMembership.read(titleID: "one", retryDelay: .zero) {
            calls += 1
            if calls < 3 { throw CancellationError() }
            return true
        }
        #expect(read == DiscoverFeaturedWatchlistMembership(titleID: "one", saved: true))
        #expect(calls == 3)
        var failures = 0
        let none = await DiscoverFeaturedWatchlistMembership.read(titleID: "one", retryDelay: .zero) {
            failures += 1
            throw CancellationError()
        }
        #expect(none == nil && failures == DiscoverFeaturedWatchlistMembership.readAttempts)
    }

    @Test @MainActor func reduceMotionSwapsTheSymbolWithoutAnimating() {
        #expect(DiscoverFeaturedWatchlistButton.symbolTransition(reduceMotion: true) == .identity)
        #expect(DiscoverFeaturedWatchlistButton.symbolTransition(reduceMotion: false) != .identity)
    }

    @Test func aRememberedAnswerStandsUntilTheButtonHasItsOwn() {
        let item = MediaPreview(id: "movie-tmdb-1", type: .movie, title: "One")
        var state = FeaturedWatchlistState()
        #expect(state.isSaved(item, remembered: true) && !state.isSaved(item, remembered: false) && !state.isSaved(item))
        // A press on the tick removes, as it says; a press on an unknown plus still adds.
        #expect(state.begin(item, remembered: true) == false)
        state.finish(success: false)
        #expect(state.isSaved(item, remembered: true), "a failed removal did not put the tick back")
        state.membership = .init(titleID: item.id, saved: false)
        #expect(!state.isSaved(item, remembered: true))
        state.membership = .init(titleID: "movie-tmdb-2", saved: false)
        #expect(state.isSaved(item, remembered: true), "another title's answer was used")
    }

    /// Reads that wait until the test answers them.
    @MainActor private final class HeldReads {
        var asked: [[String]] = []
        private var waiting: [CheckedContinuation<[String: Bool], any Error>] = []
        func read(_: DatabaseManager, _ titles: [String]) async throws -> [String: Bool] {
            asked.append(titles)
            return try await withCheckedThrowingContinuation { waiting.append($0) }
        }
        func answer(_ result: Result<[String: Bool], any Error>) { waiting.removeFirst().resume(with: result) }
        func asks(_ count: Int) async -> Bool {
            for _ in 0..<400 where asked.count < count { try? await Task.sleep(for: .milliseconds(5)) }
            return asked.count == count
        }
    }

    /// A notification answered on the main actor has been answered: the memory's own turn
    /// was asked for first, so it comes first. No time is waited for.
    @MainActor private func answered() async {
        for _ in 0..<3 { await Task { @MainActor in }.value }
    }

    /// With a notification centre of its own: other tests change libraries at the same time,
    /// and each such change would ask this memory for one more read.
    @Test @MainActor func theLineupIsReadOnceAndAgainAfterALibraryChangeAndAnOvertakenReadIsNotShown() async throws {
        let reads = HeldReads(), database = DatabaseManager.unavailable(message: "fixture")
        let center = NotificationCenter()
        let memory = FeaturedWatchlistMemory(center: center, read: reads.read)
        let first = memory.learn(["a", "b"], in: database)
        memory.learn(["a", "b"], in: database)
        try #require(await reads.asks(1))
        // The library changes while the first read is under way: its answer is already old.
        center.post(name: .libraryDidChange, object: nil)
        await answered()
        reads.answer(.success(["a": false, "b": false]))
        try #require(await reads.asks(2))
        #expect(memory.saved.isEmpty, "the overtaken read was shown")
        reads.answer(.success(["a": true, "b": false]))
        await first?.value
        #expect(memory.saved == ["a": true, "b": false])

        // Another lineup keeps what is known of the titles it shares, at once.
        let second = memory.learn(["c", "a"], in: database)
        #expect(memory.saved == ["a": true])
        try #require(await reads.asks(3))
        #expect(reads.asked.last == ["c", "a"])
        // A read that fails leaves what was known.
        reads.answer(.failure(CancellationError()))
        await second?.value
        #expect(memory.saved == ["a": true])

        memory.note(.init(titleID: "c", saved: true))
        memory.note(.init(titleID: "z", saved: true))
        #expect(memory.saved == ["a": true, "c": true], "a title outside the lineup was kept")
    }

    @Test @MainActor func aResetForgetsAndAReadUnderWayDoesNotBringItBack() async throws {
        let reads = HeldReads()
        let center = NotificationCenter()
        let memory = FeaturedWatchlistMemory(center: center, read: reads.read)
        let task = memory.learn(["a"], in: .unavailable(message: "fixture"))
        try #require(await reads.asks(1))
        memory.reset()
        reads.answer(.success(["a": true]))
        await task?.value
        #expect(memory.saved.isEmpty)
        center.post(name: .libraryDidChange, object: nil)
        await answered()
        #expect(reads.asked.count == 1, "asked again after everything was erased")
    }

    #if os(visionOS)
    /// The button's own reads cannot answer here, so the tick can only come from what is remembered.
    @Test @MainActor func aButtonBuiltAnewShowsTheTickWithoutWaitingForItsRead() async throws {
        let state = IsolatedAppState.make(database: .unavailable(message: "fixture"))
        let item = MediaPreview(id: "movie-tmdb-1", type: .movie, title: "One")
        state.featuredWatchlist.learn([item.id], in: state.database)
        state.featuredWatchlist.note(.init(titleID: item.id, saved: true))
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            DiscoverFeaturedWatchlistButton(item: item, details: nil).environment(state), width: 300, height: 200)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains { $0.hasSuffix("Watchlist") } })
        #expect(host.accessibleText().contains("Remove One from Watchlist"), "\(host.accessibleText())")
    }

    /// A remembered tick is pressed before the button's own read has answered. With the title
    /// saved, the press removes it from the Watchlist and from nothing else. With a memory out
    /// of date (already removed elsewhere), the press neither fails nor adds it.
    @Test(arguments: [true, false])
    @MainActor func aPressOnARememberedTickRemovesBeforeTheButtonsOwnReadHasAnswered(stillSaved: Bool) async throws {
        let state = IsolatedAppState.make()
        let item = MediaPreview(id: "movie-tmdb-1", type: .movie, title: "One", tmdbId: 1)
        try await state.database.addToLibraryIfMissing(mediaId: item.id, listType: .favorites)
        if stillSaved { try await state.database.addToLibraryIfMissing(mediaId: item.id, listType: .watchlist) }
        // Re-reads of the memory fail here, so only the note and the button can change it.
        state.featuredWatchlist.learn([item.id], in: .unavailable(message: "fixture"))
        state.featuredWatchlist.note(.init(titleID: item.id, saved: true))
        // The button's own read never answers while the button is on screen.
        let button = DiscoverFeaturedWatchlistButton(item: item, details: nil, isInWatchlist: { _, _ in
            try await Task.sleep(for: .seconds(600))
            return true
        })
        let host = SwiftUIViewDiagnosticHost.LiveHost(button.environment(state), width: 300, height: 200)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains("Remove One from Watchlist") },
                     "\(host.accessibleText())")

        try #require(host.activate("Remove One from Watchlist"))
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { state.featuredWatchlist.saved[item.id] == false }, "the removal never finished")
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains("Add One to Watchlist") },
                "\(host.accessibleText())")
        try await Task.sleep(for: .milliseconds(300))
        #expect(host.accessibleText().contains("Add One to Watchlist"), "the tick came back: \(host.accessibleText())")
        #expect(try await state.database.isInLibrary(mediaId: item.id, listType: .watchlist) == false)
        #expect(try await state.database.isInLibrary(mediaId: item.id, listType: .favorites), "the press reached another list")
    }
    #endif

    @Test func cacheRecordUsesOnlyThisTitlesFactsAndStaysStale() {
        let item = MediaPreview(id: "movie-tmdb-1", type: .movie, title: "One", year: 2020, posterPath: "/p.jpg",
                                backdropPath: "/b.jpg", imdbRating: 7.1, tmdbId: 1)
        let facts = FeaturedTitleDetails(titleID: item.id, type: .movie, overview: "Plot", genres: ["Drama"], runtimeMinutes: 99)
        let record = DiscoverFeaturedWatchlistMembership.cacheRecord(for: item, details: facts)
        #expect(record.id == item.id && record.title == "One" && record.year == 2020 && record.tmdbId == 1)
        #expect(record.posterPath == "/p.jpg" && record.backdropPath == "/b.jpg")
        #expect(record.overview == "Plot" && record.genres == ["Drama"] && record.runtime == 99)
        #expect(record.lastFetched == nil)
        let stranger = FeaturedTitleDetails(titleID: "movie-tmdb-9", type: .movie, overview: "Other")
        let bare = DiscoverFeaturedWatchlistMembership.cacheRecord(for: item, details: stranger)
        #expect(bare.overview == nil && bare.genres.isEmpty)
    }
}
