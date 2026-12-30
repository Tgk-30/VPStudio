import Foundation
import SwiftUI
import Testing
#if os(visionOS)
import UIKit
#endif
@testable import VPStudio

@Suite("Service logos and universes", .serialized)
@MainActor
struct ServiceUniverseTests {
    private final class Requests: @unchecked Sendable {
        private let lock = NSLock()
        private var log: [URL] = []
        var calls: [URL] { lock.withLock { log } }
        func record(_ url: URL) { lock.withLock { log.append(url) } }
    }

    private static func query(_ url: URL) -> [String: String] {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
    }

    /// TMDB and the watch-order directory, offline. `failCredits` makes every
    /// universe (credit-filtered) listing fail while ordinary listings work.
    private func browser(_ requests: Requests, failCredits: Bool = false, duplicatePages: Bool = false,
                         failingSeriesCall: Int? = nil) -> ServiceBrowser {
        let session = URLProtocolHarness.makeSession { request in
            guard let url = request.url else { throw URLError(.badURL) }
            requests.record(url)
            let query = Self.query(url)
            var status = 200
            let data: Data
            if url.host == "api.themoviedb.org" {
                guard query["language"] == "fr-FR" else { throw URLError(.badURL) }
                let credits = query["with_companies"] ?? query["with_keywords"]
                // Only the art fallback may leave the region and the service.
                if url.path.hasPrefix("/3/discover"), query["with_watch_providers"] == nil {
                    guard let credits, !failCredits else { throw URLError(.badURL) }
                    let first = Int(credits.split(separator: "|").first ?? "") ?? 0
                    data = Data(#"{"page":1,"results":[{"id":\#(8_000 + first),"title":"Anywhere \#(first)","backdrop_path":"/any\#(first).jpg"}]}"#.utf8)
                    return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
                }
                guard url.path.hasPrefix("/3/search") || query["watch_region"] == "CA" else { throw URLError(.badURL) }
                switch url.path {
                case "/3/search/collection":
                    data = query["query"] == "Marvel"
                        ? Data(#"{"page":1,"results":[{"id":5,"name":"Other","backdrop_path":"/other.jpg"},{"id":86311,"name":"The Marvel Collection","backdrop_path":"/marvel-collection.jpg"}]}"#.utf8)
                        : Data(#"{"page":1,"results":[{"id":7,"name":"No art"}]}"#.utf8)
                case "/3/search/multi":
                    data = Data(#"{"page":1,"results":[{"id":11,"media_type":"movie","title":"Star Wars","backdrop_path":"/star-wars.jpg"}]}"#.utf8)
                case "/3/watch/providers/movie":
                    data = Data(#"{"results":[{"provider_id":1796,"provider_name":"Netflix Standard with Ads","display_priority":0,"logo_path":"/ads.jpg"},{"provider_id":8,"provider_name":"Netflix","display_priority":1,"logo_path":"/netflix.jpg"},{"provider_id":337,"provider_name":"Disney Plus","display_priority":2,"logo_path":"/disney.jpg"},{"provider_id":15,"provider_name":"Hulu","logo_path":"/../hulu.jpg"},{"provider_id":4000,"provider_name":"New Studio"}]}"#.utf8)
                case "/3/watch/providers/tv":
                    data = Data(#"{"results":[{"provider_id":337,"provider_name":"Disney+","logo_path":"/disney-tv.jpg"}]}"#.utf8)
                case "/3/discover/movie", "/3/discover/tv":
                    guard query["include_adult"] == "false", query["with_watch_monetization_types"] == "flatrate|ads|free"
                    else { throw URLError(.badURL) }
                    let series = url.path.hasSuffix("tv")
                    if duplicatePages && !series {
                        let page = Int(query["page"] ?? "") ?? 1
                        data = Data(#"{"page":\#(page),"total_pages":5,"results":[{"id":10,"title":"First"},{"id":11,"title":"Second"}]}"#.utf8)
                        break
                    }
                    if series, let failingSeriesCall, requests.calls.filter({ $0.path == url.path }).count == failingSeriesCall {
                        status = 404
                        data = Data("{}".utf8)
                        break
                    }
                    if let companies = query["with_companies"] {
                        if failCredits { status = 404; data = Data("{}".utf8); break }
                        // Every universe gets its own title, keyed by its first credit.
                        let first = Int(companies.split(separator: "|").first ?? "") ?? 0
                        let title = series ? #""name":"Hub \#(first) Series""# : #""title":"Hub \#(first)""#
                        let art = first == 7521 ? "" : #","backdrop_path":"/hub\#(first).jpg""#
                        let sorted = query["sort_by"] == "popularity.desc" ? "" : " New"
                        data = Data(#"{"page":1,"total_pages":1,"results":[{"id":\#(9_000 + first),\#(title.dropLast())\#(sorted)"\#(art),"poster_path":"/p\#(first).jpg"}]}"#.utf8)
                    } else if series {
                        data = Data(#"{"page":1,"total_pages":1,"results":[{"id":10,"name":"A series"}]}"#.utf8)
                    } else {
                        data = Data(#"{"page":1,"total_pages":2,"results":[{"id":10,"title":"First"},{"id":11,"title":"Second"}]}"#.utf8)
                    }
                default: throw URLError(.badURL)
                }
            } else {
                guard url.host == "watchlist.wxlter.dev", url.path == "/api/v1/franchises" else { throw URLError(.badURL) }
                data = Data(#"{"franchises":[{"id":"marvel","name":"Marvel","orders":[{"id":"release","name":"Release"}]},{"id":"star-wars","name":"Star Wars","orders":[{"id":"release","name":"Release"}]}]}"#.utf8)
            }
            return (HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!, data)
        }
        let tmdb = TMDBService(apiKey: "fixture-only", locale: .init(language: .french, region: .canada), session: session)
        return ServiceBrowser(region: .canada, tmdb: tmdb, guides: FranchiseDirectory(session: session))
    }

    @Test(arguments: [false, true])
    func aDuplicatePageEndsTheGrid(inUniverse: Bool) async throws {
        let requests = Requests()
        let model = browser(requests, duplicatePages: true)
        await model.load(.services)
        let disney = try #require(model.services.first { $0.id == "Disney+" })
        model.open(.service(disney))
        if inUniverse {
            let marvel = try #require(disney.universes.first { $0.id == "marvel" })
            model.open(.universe(disney, marvel))
        }
        await model.load(.titles)
        #expect(model.nextPage == 2)
        await model.load(.titles, more: true)
        #expect(model.titles.map(\.id) == ["movie-tmdb-10", "movie-tmdb-11"])
        #expect(model.nextPage == nil)
        let count = requests.calls.count
        await model.load(.titles, more: true)
        #expect(requests.calls.count == count)
    }

    @Test(arguments: [false, true])
    func partialUniverseShelvesAreRetryableEvenAfterAFreshLoad(previouslyLoaded: Bool) async throws {
        let requests = Requests()
        let model = browser(requests, failingSeriesCall: previouslyLoaded ? 2 : 1)
        await model.load(.services)
        let disney = try #require(model.services.first { $0.id == "Disney+" })
        let marvel = try #require(disney.universes.first { $0.id == "marvel" })
        model.open(.service(disney))
        model.open(.universe(disney, marvel))
        let now = Date()
        if previouslyLoaded {
            await model.load(.shelves, now: now)
            #expect(model.hasLoaded(.shelves))
        }
        await model.load(.shelves, force: previouslyLoaded, now: now)
        #expect(model.shelves["movies"]?.first?.title == "Hub 420")
        #expect(model.shelves["newest"]?.first?.title == "Hub 420 New")
        #expect((model.shelves["series"] != nil) == previouslyLoaded)
        #expect(model.failures.contains(.shelves))
        #expect(!model.hasLoaded(.shelves))
        let count = requests.calls.count
        await model.load(.shelves, now: now.addingTimeInterval(60))
        #expect(requests.calls.count > count)
        #expect(model.hasLoaded(.shelves) && !model.failures.contains(.shelves))
        #expect(model.shelves["series"]?.first?.title == "Hub 420 Series")
    }

    @Test func aWatchOrderBannerNeedsTheGuidesOwnNameNotJustItsLetters() {
        // A wrong franchise's art would stay on the banner all session.
        func rank(_ candidate: String, _ query: String) -> Int? { TMDBService.guideNameRank(candidate, query: query) }
        #expect(rank("Saw", "Saw") == 0)
        #expect(rank("The Marvel Collection", "Marvel") == 1)
        #expect(rank("Indiana Jones Collection", "Indiana Jones") == 1)
        #expect(rank("Fate/Zero", "Fate") == 2)
        #expect(rank("Saw II", "Saw") == 2)
        #expect(rank("LEGO Star Wars: The Skywalker Saga", "Star Wars") == 3)
        #expect(rank("The Fate of the Furious", "Fate") == nil)
        #expect(rank("It's a Wonderful Life", "It") == nil)
        #expect(rank("Kites", "It") == nil)
        #expect(rank("Dark Waters", "The Dark") == nil)
        #expect(rank("Pokémon", "Pokemon") == 0, "accents don't matter")

        let results = ["The Fate of the Furious", "Fate/stay night: Unlimited Blade Works", "Fate"]
        #expect(TMDBService.bestGuideMatch(results, query: "Fate", name: { $0 }) == "Fate")
        #expect(TMDBService.bestGuideMatch(["Iron Man", "Avengers: Endgame"], query: "Indiana Jones", name: { $0 }) == nil,
                "no banner beats an unrelated one")
    }

    @Test func providerLogosComeFromTheCanonicalListingAndOnlyPlainTMDBPaths() async throws {
        let model = browser(Requests())
        await model.load(.services)
        let netflix = try #require(model.services.first { $0.id == "Netflix" })
        // The ad tier sorts first but the canonical listing's mark wins.
        #expect(netflix.logoURL?.absoluteString == "https://image.tmdb.org/t/p/w300/netflix.jpg")
        #expect(model.services.first { $0.id == "Disney+" }?.logoURL?.absoluteString == "https://image.tmdb.org/t/p/w300/disney-tv.jpg")
        #expect(model.services.first { $0.id == "Hulu" }?.logoURL == nil)
        #expect(model.services.first { $0.id == "New Studio" }?.logoURL == nil)
        for path in ["https://image.tmdb.org/t/p/w300/a.jpg", "//evil.example/a.jpg", "/a?b=1.jpg", "/a#b.jpg", "/a.svg", "/", "a.jpg"] {
            let service = StreamingService(id: "X", name: "X", movies: [1], series: [], priority: 0, logoPath: path)
            #expect(service.logoURL == nil, "\(path)")
        }
    }

    @Test func everyListedUniverseHasRealCreditsAndUniqueIDs() {
        for (service, universes) in ServiceUniverse.catalog {
            #expect(!universes.isEmpty, "\(service)")
            #expect(Set(universes.map(\.id)).count == universes.count, "\(service)")
            for universe in universes { #expect(universe.valid, "\(service) \(universe.id)") }
        }
        let disney = StreamingService(id: "Disney+", name: "Disney+", movies: [337], series: [337], priority: 0)
        #expect(disney.universes.map(\.name) == ["Marvel", "Star Wars", "Pixar", "Disney", "National Geographic", "20th Century"])
        let apple = StreamingService(id: "Apple TV", name: "Apple TV", movies: [350], series: [350], priority: 0)
        #expect(apple.universes.map(\.id) == ["apple-studios"])
        #expect(StreamingService(id: "New Studio", name: "New Studio", movies: [1], series: [], priority: 0).universes.isEmpty)
        let bad = ServiceUniverse(id: "../x", name: "X", credit: "X", companies: [1])
        #expect(!bad.valid)
        #expect(!ServiceUniverse(id: "x", name: "X", credit: "X").valid)
        #expect(!ServiceUniverse(id: "x", name: "X", credit: "X", companies: [0]).valid)
    }

    @Test func aUniverseListsOnlyItsCreditsOnThatServiceAndBackRestoresTheListing() async throws {
        let requests = Requests()
        let model = browser(requests)
        await model.load(.services)
        let disney = try #require(model.services.first { $0.id == "Disney+" })
        let netflix = try #require(model.services.first { $0.id == "Netflix" })
        let marvel = try #require(disney.universes.first { $0.id == "marvel" })

        // Not from Home, and not with another service's listing open.
        model.open(.universe(disney, marvel))
        #expect(model.screen == .home)
        model.open(.service(disney))
        model.open(.universe(netflix, marvel))
        #expect(model.screen == .service(disney))

        await model.refresh()
        #expect(model.titles.map(\.title) == ["First", "Second"])
        // Every universe card got art from its own credit-filtered listing.
        #expect(Set(model.showcases.keys) == Set(disney.universes.map(\.id)))
        for universe in disney.universes {
            let pick = try #require(model.showcases[universe.id])
            // A universe with no listed backdrop tries series, then the credit anywhere.
            let expected = universe.id == "national-geographic" ? "any7521.jpg" : "hub\(universe.companies[0]).jpg"
            #expect(pick.backdropURL?.lastPathComponent == expected)
        }
        let artCalls = requests.calls.filter { Self.query($0)["with_companies"] != nil }
        #expect(artCalls.count == disney.universes.count + 2)
        #expect(Set(artCalls.compactMap { Self.query($0)["with_companies"] })
                == Set(disney.universes.map { $0.companies.map(String.init).joined(separator: "|") }))
        let listed = artCalls.filter { Self.query($0)["with_watch_providers"] != nil }
        #expect(listed.allSatisfy { Self.query($0)["with_watch_providers"] == "337" && Self.query($0)["watch_region"] == "CA" })
        #expect(listed.filter { $0.path == "/3/discover/tv" }.map { Self.query($0)["with_companies"] } == ["7521"])
        #expect(artCalls.filter { Self.query($0)["with_watch_providers"] == nil }.map { Self.query($0)["with_companies"] } == ["7521"])

        model.titleAnchor = "movie-tmdb-11"
        model.sort = .newest
        await model.load(.titles)
        let serviceListing = model.titles.map(\.id)
        model.titleAnchor = "movie-tmdb-11"
        model.open(.universe(disney, marvel))
        #expect(model.screen == .universe(disney, marvel))
        #expect(model.titles.isEmpty && model.sort == .popular && model.titleAnchor == nil)
        await model.refresh()
        #expect(model.titles.map(\.title) == ["Hub 420"])
        let hubCalls = requests.calls.filter { Self.query($0)["with_companies"] == "420|7505" }.suffix(4)
        #expect(hubCalls.allSatisfy { Self.query($0)["with_watch_providers"] == "337" })
        // The grid plus three artwork rows: popular movies, popular series, newest.
        #expect(Set(hubCalls.map { "\($0.path) \(Self.query($0)["sort_by"] ?? "")" }) == [
            "/3/discover/movie popularity.desc", "/3/discover/tv popularity.desc", "/3/discover/movie primary_release_date.desc"])
        #expect(UniverseShelf.rows(for: disney).map(\.id) == ["movies", "series", "newest"])
        #expect(model.shelves["movies"]?.map(\.title) == ["Hub 420"])
        #expect(model.shelves["series"]?.map(\.title) == ["Hub 420 Series"])
        #expect(model.shelves["newest"]?.map(\.title) == ["Hub 420 New"])
        #expect(model.franchises.map(\.id).contains("marvel"))
        let marvelGuide = try #require(model.franchises.first { $0.id == "marvel" })
        await model.loadGuideArt(marvelGuide)
        #expect(model.guideArt["marvel"]?.absoluteString == "https://image.tmdb.org/t/p/w780/marvel-collection.jpg")
        let starWars = try #require(model.franchises.first { $0.id == "star-wars" })
        await model.loadGuideArt(starWars)
        #expect(model.guideArt["star-wars"]?.lastPathComponent == "star-wars.jpg", "No collection art falls back to the best title.")
        let searches = requests.calls.filter { $0.path.hasPrefix("/3/search") }.count
        await model.loadGuideArt(marvelGuide)
        #expect(requests.calls.filter { $0.path.hasPrefix("/3/search") }.count == searches)

        model.mediaType = .series
        #expect(model.titles.isEmpty)
        await model.load(.titles)
        #expect(model.titles.map(\.title) == ["Hub 420 Series"])
        #expect(requests.calls.last?.path == "/3/discover/tv")

        // A related watch order opens on top, and Back returns to the universe.
        let guide = try #require(model.franchises.first { $0.id == "marvel" })
        model.open(.guide(guide))
        #expect(model.screen == .guide(guide))
        model.back()
        #expect(model.screen == .universe(disney, marvel))

        let count = requests.calls.count
        model.back()
        #expect(model.screen == .service(disney))
        #expect(model.titles.map(\.id) == serviceListing && model.titleAnchor == "movie-tmdb-11")
        #expect(model.mediaType == .movie && model.sort == .newest && model.studio == nil)
        await model.refresh()
        #expect(requests.calls.count == count, "The service listing and its cards come back without new requests.")

        model.back()
        #expect(model.screen == .home && model.showcases.isEmpty && model.titles.isEmpty && model.shelves.isEmpty)
        model.retire()
        #expect(model.guideArt.isEmpty)
    }

    @Test func creditAndKeywordFiltersCannotStackWithAStudio() async throws {
        let requests = Requests()
        let model = browser(requests)
        let tmdb = try #require(model.tmdb)
        let crunchyroll = StreamingService(id: "Crunchyroll", name: "Crunchyroll", movies: [283], series: [283], priority: 0)
        let anime = try #require(crunchyroll.universes.first { $0.id == "anime" })
        _ = try await tmdb.serviceTitles(crunchyroll, type: .series, page: 1, sort: .popular, studio: nil, universe: anime)
        let call = try #require(requests.calls.last)
        #expect(Self.query(call)["with_keywords"] == "210024" && Self.query(call)["with_companies"] == nil)
        let studio = CatalogStudio(id: 3, name: "Pixar", originCountry: "US")
        let marvel = try #require(StreamingService(id: "Disney+", name: "Disney+", movies: [337], series: [], priority: 0).universes.first)
        await #expect(throws: TMDBError.self) {
            _ = try await tmdb.serviceTitles(crunchyroll, type: .movie, page: 1, sort: .popular, studio: studio, universe: marvel)
        }
    }

    @Test func universeCardsStillOpenWhenTheirArtCannotLoad() async throws {
        let model = browser(Requests(), failCredits: true)
        await model.load(.services)
        let disney = try #require(model.services.first { $0.id == "Disney+" })
        model.open(.service(disney))
        await model.refresh()
        #expect(model.showcases.isEmpty && model.failures.contains(.universes))
        #expect(model.titles.count == 2, "The ordinary listing doesn't depend on the cards.")
        let pixar = try #require(disney.universes.first { $0.id == "pixar" })
        model.open(.universe(disney, pixar))
        #expect(model.screen == .universe(disney, pixar))
        await model.refresh()
        #expect(model.failures.contains(.titles) && model.titles.isEmpty)
        #expect(model.failures.contains(.shelves) && model.shelves.isEmpty)
        model.back()
        #expect(model.screen == .service(disney) && model.titles.count == 2)
    }

    #if os(visionOS)
    private func swatch(_ color: UIColor, size: CGSize) throws -> CGImage {
        let renderer = UIGraphicsImageRenderer(size: size, format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f }())
        return try #require(renderer.image { context in
            color.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }.cgImage)
    }

    private func pixel(_ image: CGImage, x: Int, y: Int) -> (r: Int, g: Int, b: Int) {
        var bytes = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
        return (Int(bytes[0]), Int(bytes[1]), Int(bytes[2]))
    }

    private func render(_ view: some View, width: CGFloat, size: DynamicTypeSize) throws -> CGImage {
        let content = view.frame(width: width).padding(24).foregroundStyle(VPColor.textPrimary).background(VPColor.abyss)
            .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 1
        return try #require(renderer.cgImage)
    }

    @Test func tilesPaintTheListedLogoAndCardsPaintTheirUniverseArt() throws {
        let cache = SecureArtworkMemoryCache.shared
        let logo = try #require(URL(string: "https://image.tmdb.org/t/p/w300/qa-service-logo.jpg"))
        let backdrop = try #require(URL(string: "https://image.tmdb.org/t/p/w1280/qa-universe-art.jpg"))
        cache.store(try swatch(.magenta, size: CGSize(width: 300, height: 300)), for: logo, maximumPixelSize: 300)
        cache.store(try swatch(.green, size: CGSize(width: 768, height: 432)), for: backdrop, maximumPixelSize: UniverseCard.artPixels)

        let tile = try render(ServiceTile(title: "Disney+", logo: logo) {}.frame(width: 188), width: 188, size: .large)
        let center = pixel(tile, x: tile.width / 2, y: 24 + 14 + 30)
        #expect(center.r > 200 && center.g < 60 && center.b > 200, "The logo leads the tile: \(center)")
        let plain = try render(ServiceTile(title: "Disney+") {}.frame(width: 188), width: 188, size: .large)
        let plainCenter = pixel(plain, x: plain.width / 2, y: 24 + 14 + 30)
        #expect(!(plainCenter.r > 200 && plainCenter.g < 60 && plainCenter.b > 200))

        let marvel = ServiceUniverse(id: "marvel", name: "Marvel", credit: "Marvel Studios", companies: [420])
        let showcase = MediaPreview(id: "movie-tmdb-1", type: .movie, title: "A", year: nil,
                                    posterPath: nil, backdropPath: backdrop.absoluteString, imdbRating: nil, tmdbId: 1)
        let card = try render(UniverseCard(universe: marvel, showcase: showcase) {}, width: 420, size: .large)
        let art = pixel(card, x: card.width / 2, y: 24 + 30)
        #expect(art.g > 180 && art.r < 80, "The universe banner shows its art: \(art)")
        #expect(card.height < 24 * 2 + 420 * 9 / 16 + 4, "Large text keeps the 16:9 banner.")
        let bare = try render(UniverseCard(universe: marvel, showcase: nil) {}, width: 420, size: .large)
        let empty = pixel(bare, x: bare.width / 2, y: 24 + 30)
        #expect(!(empty.g > 180 && empty.r < 80 && empty.b < 80))
        let large = try render(UniverseCard(universe: marvel, showcase: showcase) {}, width: 420, size: .accessibility5)
        #expect(large.height > card.height, "Accessibility sizes move the name below the art.")
        // The hero title scales with Dynamic Type instead of shrinking to fit.
        let longName = ServiceUniverse(id: "long", name: "National Geographic Documentary Films and Series",
                                       credit: "National Geographic", companies: [7521])
        let heroLarge = try render(UniverseHero(universe: longName, service: "Disney+", showcase: showcase), width: 900, size: .large)
        let heroAX = try render(UniverseHero(universe: longName, service: "Disney+", showcase: showcase), width: 900, size: .accessibility5)
        #expect(heroAX.height > heroLarge.height + 120, "\(heroLarge.height) → \(heroAX.height)")

        if let folder = ProcessInfo.processInfo.environment["VPSTUDIO_SERVICE_UNIVERSE_OUTPUT"] {
            let names = ["Netflix", "Disney+", "HBO Max", "Paramount+", "Hulu"]
            let shelf = HStack(spacing: 14) {
                ForEach(names, id: \.self) { name in ServiceTile(title: name, logo: name == "Hulu" ? nil : logo) {}.frame(width: 188) }
            }
            let disney = StreamingService(id: "Disney+", name: "Disney+", movies: [337], series: [337], priority: 0)
            let grid = LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 18)], spacing: 18) {
                ForEach(disney.universes) { universe in
                    UniverseCard(universe: universe, showcase: universe.id == "national-geographic" ? nil : showcase) {}
                }
            }
            for (name, image) in [("shelf", try render(shelf, width: 1_000, size: .large)),
                                  ("universes", try render(grid, width: 1_000, size: .large)),
                                  ("universes-ax5", try render(grid, width: 560, size: .accessibility5))] {
                let data = try #require(UIImage(cgImage: image).pngData())
                try data.write(to: URL(fileURLWithPath: folder).appendingPathComponent("service-\(name).png"))
            }
        }
    }

    /// Opt-in visual tour: a fixture catalog that names real TMDB images, the
    /// production artwork pipeline fetching them, and before/after renders.
    /// Set VPSTUDIO_SERVICE_UNIVERSE_TOUR to an existing empty directory.
    @Test func realArtworkTourBeforeAndAfter() async throws {
        guard let folder = ProcessInfo.processInfo.environment["VPSTUDIO_SERVICE_UNIVERSE_TOUR"] else { return }
        let art: [Int: (backdrop: String, poster: String?, title: String)] = [
            420: ("/7RyHsO4yDXtBv1zUU3mTpHeQ0d5.jpg", nil, "Avengers: Endgame"),
            1: ("/zqkmTXzjkAgXmEWLRsY4UpTWCeo.jpg", "/aSrMJYmQX8kpF26LijkCsYhBMvm.jpg", "Star Wars"),
            3: ("/xg27NrXi7VXCGUr7MG75UqLl6Vg.jpg", nil, "Inside Out 2"),
            2: ("/qLVNZFHYUR6Li64He67SWl6BHQe.jpg", nil, "Moana"),
            7521: ("/z2uuQasY4gQJ8VDAFki746JWeQJ.jpg", nil, "Free Solo"),
            25: ("/vL5LR6WdxWPjLPFRLe133jXWsh5.jpg", nil, "Avatar"),
        ]
        let session = URLProtocolHarness.makeSession { request in
            guard let url = request.url else { throw URLError(.badURL) }
            let query = Self.query(url)
            let data: Data
            switch url.path {
            case "/3/watch/providers/movie", "/3/watch/providers/tv":
                data = Data(#"{"results":[{"provider_id":8,"provider_name":"Netflix","display_priority":1,"logo_path":"/rK1KljqmbvO9HQa1PBFLILWah72.png"},{"provider_id":337,"provider_name":"Disney Plus","display_priority":2,"logo_path":"/5eZ872CghnHFLB1j8grszbrx0dx.png"},{"provider_id":1899,"provider_name":"HBO Max","display_priority":3,"logo_path":"/skypuy7SXuugIQeYg0IglmzoKaS.png"}]}"#.utf8)
            case "/3/discover/movie", "/3/discover/tv":
                let first = Int((query["with_companies"] ?? "").split(separator: "|").first ?? "") ?? 0
                if url.path.hasSuffix("tv") {
                    data = Data(#"{"page":1,"total_pages":1,"results":[{"id":82856,"name":"The Mandalorian","backdrop_path":"/9zcbqSxdsRMZWHYtyCd1nXPr2xq.jpg"}]}"#.utf8)
                } else if first == 420 {
                    data = Data(#"{"page":1,"total_pages":1,"results":[{"id":299534,"title":"Avengers: Endgame","backdrop_path":"/7RyHsO4yDXtBv1zUU3mTpHeQ0d5.jpg"},{"id":1726,"title":"Iron Man","poster_path":"/78lPtwv72eTNqFW9COBYI0dWDJa.jpg","backdrop_path":"/cKvDv2LpwVEqbdXWoQl4XgGN6le.jpg"}]}"#.utf8)
                } else if let pick = art[first] {
                    let poster = pick.poster.map { #","poster_path":"\#($0)""# } ?? ""
                    data = Data(#"{"page":1,"total_pages":1,"results":[{"id":\#(first + 10),"title":"\#(pick.title)","backdrop_path":"\#(pick.backdrop)"\#(poster)}]}"#.utf8)
                } else {
                    data = Data(#"{"page":1,"total_pages":1,"results":[{"id":1726,"title":"Iron Man","poster_path":"/78lPtwv72eTNqFW9COBYI0dWDJa.jpg","backdrop_path":"/cKvDv2LpwVEqbdXWoQl4XgGN6le.jpg"}]}"#.utf8)
                }
            case "/3/search/collection":
                let path = query["query"] == "Star Wars" ? "/9zcbqSxdsRMZWHYtyCd1nXPr2xq.jpg" : "/cKvDv2LpwVEqbdXWoQl4XgGN6le.jpg"
                data = Data(#"{"page":1,"results":[{"id":10,"name":"\#(query["query"] ?? "") Collection","backdrop_path":"\#(path)"}]}"#.utf8)
            case "/api/v1/franchises":
                data = Data(#"{"franchises":[{"id":"marvel","name":"Marvel","orders":[{"id":"release","name":"Release"}]},{"id":"star-wars","name":"Star Wars","orders":[{"id":"release","name":"Release"}]},{"id":"indiana-jones","name":"Indiana Jones","orders":[{"id":"release","name":"Release"}]}]}"#.utf8)
            default: throw URLError(.badURL)
            }
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
        }
        let tmdb = TMDBService(apiKey: "fixture-only", locale: .init(language: .english, region: .us), session: session)
        let model = ServiceBrowser(region: .us, tmdb: tmdb, guides: FranchiseDirectory(session: session))
        await model.load(.services)
        let disney = try #require(model.services.first { $0.id == "Disney+" })
        model.open(.service(disney))
        await model.refresh()
        for guide in model.franchises { await model.loadGuideArt(guide) }
        let marvel = try #require(disney.universes.first)
        let showcases = model.showcases

        // Real bytes from image.tmdb.org through the production pool, at the sizes each view asks for.
        let cache = SecureArtworkMemoryCache.shared
        var wanted: [(URL, Int)] = model.services.compactMap { $0.logoURL.map { ($0, 300) } }
        wanted += showcases.values.compactMap { $0.backdropURL.map { ($0, UniverseCard.artPixels) } }
        wanted += model.guideArt.values.map { ($0, UniverseCard.artPixels) }
        // Only the hero uses the large-artwork budget, as in the app.
        if let hero = showcases[marvel.id]?.backdropURL { wanted.append((hero, SecureArtworkImagePolicy.featuredBackdropDimension)) }
        for (url, size) in wanted {
            _ = try await SecureArtworkRequestPool.shared.image(for: .init(url: url, maximumPixelSize: size), generation: cache.generation)
        }

        model.open(.universe(disney, marvel))
        await model.refresh()
        let movies = model.shelves["movies"] ?? []
        for item in movies { if let url = item.posterURL { _ = try? await SecureArtworkRequestPool.shared.image(for: .init(url: url, maximumPixelSize: 512), generation: cache.generation) } }

        func write(_ name: String, _ view: some View, width: CGFloat) throws {
            let content = view.frame(width: width, alignment: .leading).padding(32)
                .foregroundStyle(VPColor.textPrimary).background(VPColor.abyss)
                .environment(\.colorScheme, .dark)
            let renderer = ImageRenderer(content: content)
            renderer.scale = 2
            let image = try #require(renderer.uiImage)
            try #require(image.pngData()).write(to: URL(fileURLWithPath: folder).appendingPathComponent("tour-\(name).png"))
        }
        let byID = Dictionary(model.franchises.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

        // Before: the name-only tiles and watch-order chips the service screen used.
        try write("1-home-before", VStack(alignment: .leading, spacing: 14) {
            Text("Browse by Service").font(.title2.bold())
            HStack(spacing: 14) { ForEach(model.services) { ServiceTile(title: $0.name) {}.frame(width: 188) } }
        }, width: 1_000)
        try write("1-home-after", VStack(alignment: .leading, spacing: 14) {
            Text("Browse by Service").font(.title2.bold())
            HStack(spacing: 14) { ForEach(model.services) { ServiceTile(title: $0.name, logo: $0.logoURL) {}.frame(width: 188) } }
        }, width: 1_000)
        try write("2-service-before", VStack(alignment: .leading, spacing: 18) {
            Text("Disney+").font(.largeTitle.bold())
            Label("All Watch Orders", systemImage: "list.number")
            ServiceGuideGroups(service: disney, guides: model.franchises, select: { _ in })
        }.environment(\.dynamicTypeSize, .accessibility1), width: 1_000)
        try write("2-service-after", VStack(alignment: .leading, spacing: 18) {
            Text("Disney+").font(.largeTitle.bold())
            Text("Universes").font(.title2.bold())
            Grid(horizontalSpacing: 18, verticalSpacing: 18) {
                ForEach(0..<2) { row in
                    GridRow {
                        ForEach(disney.universes[(row * 3)..<(row * 3 + 3)]) { universe in
                            UniverseCard(universe: universe, showcase: showcases[universe.id]) {}
                        }
                    }
                }
            }
            Text("Lucasfilm").font(.title2.bold())
            HStack(spacing: 16) {
                ForEach(["star-wars", "indiana-jones"].compactMap { byID[$0] }) { GuideBanner(guide: $0, art: model.guideArt[$0.id]) {} }
            }
        }, width: 1_000)
        try write("3-universe-after", VStack(alignment: .leading, spacing: 28) {
            UniverseHero(universe: marvel, service: disney.name, showcase: showcases[marvel.id])
            VStack(alignment: .leading, spacing: 12) {
                Text("Watch Orders").font(.title2.bold())
                HStack(spacing: 16) { ForEach(["marvel"].compactMap { byID[$0] }) { GuideBanner(guide: $0, art: model.guideArt[$0.id]) {} } }
            }
            VStack(alignment: .leading, spacing: 12) {
                Text("Popular Movies").font(.title2.bold())
                HStack(alignment: .top, spacing: 16) { ForEach(movies) { MediaCardView(item: $0, posterWidth: 150) } }
            }
        }, width: 1_000)
        // States: pending art, failed art (name only), a long service name and a long universe name.
        let long = ServiceUniverse(id: "long", name: "National Geographic Documentary Films", credit: "National Geographic Partners and Studios", companies: [7521])
        try write("4-states", VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                ServiceTile(title: "Netflix Standard with Ads and Extra Member", logo: model.services.first?.logoURL) {}.frame(width: 188)
                ServiceTile(title: "A service with no listed logo") {}.frame(width: 188)
            }
            HStack(spacing: 18) {
                UniverseCard(universe: long, showcase: showcases["national-geographic"]) {}
                UniverseCard(universe: long, showcase: nil) {}
            }
        }, width: 1_000)
        let indiana = try #require(byID["indiana-jones"])
        try write("4-states-ax5", VStack(alignment: .leading, spacing: 18) {
            ServiceTile(title: "Netflix Standard with Ads and Extra Member", logo: model.services.first?.logoURL) {}
            UniverseCard(universe: long, showcase: showcases["national-geographic"]) {}
            GuideBanner(guide: indiana, art: model.guideArt["indiana-jones"]) {}
        }.environment(\.dynamicTypeSize, .accessibility5), width: 560)
        try write("3-universe-ax5", VStack(alignment: .leading, spacing: 28) {
            UniverseHero(universe: marvel, service: disney.name, showcase: showcases[marvel.id])
            Text("Watch Orders").font(.title2.bold())
            ForEach(["marvel"].compactMap { byID[$0] }) { GuideBanner(guide: $0, art: model.guideArt[$0.id]) {} }
        }.environment(\.dynamicTypeSize, .accessibility5), width: 560)
        print("SERVICE_TOUR services=\(model.services.count) showcases=\(showcases.count) guideArt=\(model.guideArt.count) movies=\(movies.count) fetched=\(wanted.count)")
    }
    #endif
}
