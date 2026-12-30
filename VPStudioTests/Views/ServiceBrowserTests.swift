import Foundation
import SwiftUI
import Testing
#if os(visionOS)
import UIKit
#endif
@testable import VPStudio

@Suite("Home streaming services and watch orders", .serialized)
@MainActor
struct ServiceBrowserTests {
    private final class Requests: @unchecked Sendable {
        private let lock = NSLock()
        private var log: [URL] = []
        var calls: [URL] { lock.withLock { log } }
        func record(_ url: URL) { lock.withLock { log.append(url) } }
    }

    private func browser(_ requests: Requests, captures: URL? = nil) -> ServiceBrowser {
        let session = URLProtocolHarness.makeSession { request in
            guard let url = request.url, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
            else { throw URLError(.badURL) }
            requests.record(url)
            let query = Dictionary(uniqueKeysWithValues: (parts.queryItems ?? []).map { ($0.name, $0.value ?? "") })
            let data: Data
            if url.host == "api.themoviedb.org" {
                if url.path != "/3/search/company" {
                    guard query["watch_region"] == "CA", query["language"] == "fr-FR" else { throw URLError(.badURL) }
                }
                switch url.path {
                case "/3/search/company":
                    guard query["query"] == "Pixar" else { throw URLError(.badURL) }
                    data = Data(#"{"page":1,"results":[{"id":3,"name":"Pixar","origin_country":"US"},{"id":3,"name":"Pixar Duplicate"},{"id":7,"name":"Another Pixar"},{"id":0,"name":"Bad"}]}"#.utf8)
                case "/3/watch/providers/movie":
                    data = Data(#"{"results":[{"provider_id":8,"provider_name":"Netflix","display_priority":1},{"provider_id":337,"provider_name":"Disney Plus"},{"provider_id":1796,"provider_name":"Netflix Standard with Ads"},{"provider_id":8,"provider_name":"Netflix"},{"provider_id":531,"provider_name":"Paramount Plus"},{"provider_id":15,"provider_name":"Hulu"},{"provider_id":1899,"provider_name":"HBO Max"},{"provider_id":4000,"provider_name":"New Studio"}]}"#.utf8)
                case "/3/watch/providers/tv":
                    data = Data(#"{"results":[{"provider_id":8,"provider_name":"Netflix"},{"provider_id":337,"provider_name":"Disney+"}]}"#.utf8)
                case "/3/discover/movie":
                    guard query["include_adult"] == "false", query["with_watch_monetization_types"] == "flatrate|ads|free"
                    else { throw URLError(.badURL) }
                    if query["page"] == "2" {
                        data = Data(#"{"page":2,"total_pages":2,"results":[{"id":10,"title":"First"},{"id":12,"title":"Last"}]}"#.utf8)
                    } else {
                        data = Data(#"{"page":1,"total_pages":2,"results":[{"id":10,"title":"First"},{"id":4,"name":"Wrong type"},{"id":10,"title":"Repeated"}]}"#.utf8)
                    }
                case "/3/discover/tv":
                    data = Data(#"{"page":1,"total_pages":1,"results":[{"id":10,"name":"A series"}]}"#.utf8)
                default: throw URLError(.badURL)
                }
            } else {
                guard url.host == "watchlist.wxlter.dev", query["api_key"] == nil,
                      request.value(forHTTPHeaderField: "Authorization") == nil else { throw URLError(.badURL) }
                switch url.path {
                case "/api/v1/franchises":
                    if let captures { data = try Data(contentsOf: captures.appendingPathComponent("providers-spec.json")) }
                    else {
                        data = Data(#"{"franchises":[{"id":"marvel","name":"Marvel","orders":[{"id":"release","name":"Release"},{"id":"chronological","name":"Chronological"}]},{"id":"../bad","name":"Invalid","orders":[{"id":"release","name":"Release"}]}]}"#.utf8)
                    }
                case "/api/v1/franchises/marvel", "/api/v1/franchises/star-wars", "/api/v1/franchises/star-trek":
                    if let captures {
                        let suffix = query["order"] == "release" ? "-release.json" : ".json"
                        data = try Data(contentsOf: captures.appendingPathComponent(url.lastPathComponent + suffix))
                    } else {
                        data = Data(#"{"id":"marvel","order":{"id":"chronological","items":[{"position":1,"titleId":"example","title":"Example S2","season":2,"kind":"series"}]},"continuities":[]}"#.utf8)
                    }
                case "/api/v1/titles/example":
                    data = Data(#"{"id":"example","title":"Example","tmdbId":123,"tmdbType":"tv","imdbId":"tt1234567","kind":"series","franchises":[{"id":"marvel"}]}"#.utf8)
                case "/api/v1/titles/star-wars-young-jedi-adventures-2023", "/api/v1/titles/star-trek-enterprise-2001":
                    guard let captures else { throw URLError(.badURL) }
                    data = try Data(contentsOf: captures.appendingPathComponent(url.lastPathComponent + ".json"))
                case "/api/v1/titles/marvels-agent-carter-2015":
                    guard let captures else { throw URLError(.badURL) }
                    data = try Data(contentsOf: captures.appendingPathComponent("title.json"))
                default: throw URLError(.badURL)
                }
            }
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
        }
        let tmdb = TMDBService(apiKey: "fixture-only", locale: .init(language: .french, region: .canada), session: session)
        return ServiceBrowser(region: .canada, tmdb: tmdb, guides: FranchiseDirectory(session: session))
    }

    @Test func regionalProvidersRefreshWithoutLeakingOneMediaTypeIntoTheOther() async throws {
        let requests = Requests()
        let model = browser(requests)
        let now = Date()
        await model.load(.services, now: now)
        #expect(model.services.map(\.name) == ["Netflix", "Disney+", "HBO Max", "Paramount+", "Hulu", "New Studio"])
        let first = try #require(model.services.first)
        #expect(first.movies == [8, 1796] && first.series == [8])
        await model.load(.services, now: now.addingTimeInterval(21_599))
        #expect(requests.calls.count == 2)
        await model.load(.services, now: now.addingTimeInterval(21_600))
        #expect(requests.calls.count == 4)
        model.open(.service(first))
        await model.load(.titles)
        #expect(model.titles.map(\.id) == ["movie-tmdb-10"])
        #expect(requests.calls.last?.absoluteString.contains("with_watch_providers=8%7C1796") == true)
        await model.load(.titles, more: true)
        #expect(model.titles.map(\.title) == ["First", "Last"])
        #expect(model.nextPage == nil)
        model.mediaType = .series
        model.sort = .oldest
        #expect(model.titles.isEmpty)
        await model.load(.titles)
        #expect(model.titles.map(\.id) == ["series-tmdb-10"])
        let tvURL = try #require(requests.calls.last)
        #expect(tvURL.absoluteString.contains("first_air_date.asc"))
        #expect(!tvURL.absoluteString.contains("1796"))
    }

    @Test func studioFilterStaysInsideOneRegionalServiceThroughPagingAndBack() async throws {
        let requests = Requests()
        let model = browser(requests)
        await model.refresh()
        let disney = try #require(model.services.first { $0.matches(" Disney plus ") })
        let tmdb = try #require(model.tmdb)
        #expect(disney.suggestedStudios.contains("Pixar"))
        #expect(disney.collections.flatMap(\.1).contains("star-wars"))
        #expect(disney.collections.flatMap(\.1).contains("marvel"))
        #expect(model.services.first { $0.matches("Paramount Plus") }?.collections.flatMap(\.1).contains("star-trek") == true)
        let studios = try await tmdb.studios(matching: " Pixar ")
        #expect(studios.map(\.id) == [3, 7])
        #expect(studios.first?.label == "Pixar · US")
        model.open(.service(disney))
        await model.load(.titles)
        model.studio = studios.first
        #expect(model.titles.isEmpty && model.nextPage == nil)
        await model.load(.titles)
        await model.load(.titles, more: true)
        model.mediaType = .series
        await model.load(.titles)
        for url in requests.calls.suffix(3) {
            let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
            let params = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
            #expect(params["with_companies"] == "3" && params["with_watch_providers"] == "337")
            #expect(params["watch_region"] == "CA" && url.host == "api.themoviedb.org")
        }
        model.open(.franchises)
        model.back()
        #expect(model.studio == studios.first && model.titles.count == 1)
        model.studio = nil
        await model.load(.titles)
        #expect(requests.calls.last?.absoluteString.contains("with_companies") == false)
        model.studio = studios.first
        model.back()
        #expect(model.studio == nil && model.titles.isEmpty)
    }

    @Test func guideSelectionRetainsTheSeasonAndBackStackWithoutLaunchingAnything() async throws {
        let requests = Requests()
        let model = browser(requests)
        await model.refresh()
        model.open(.directory)
        model.serviceSearch = "Disney"
        model.open(.service(try #require(model.services.first { $0.name == "Disney+" })))
        await model.refresh()
        #expect(model.franchises.count == 1)
        let guide = try #require(model.franchises.first)
        model.titleAnchor = "movie-tmdb-10"
        model.open(.guide(guide))
        #expect(model.orderID == "release")
        await model.refresh()
        #expect(model.failures.contains(.order))
        #expect(model.timeline == nil, "A mismatched order must not be relabelled.")
        model.orderID = "chronological"
        await model.refresh()
        let entry = try #require(model.timeline?.order.items.first)
        model.opening = entry
        let route = try #require(await model.resolve(entry))
        #expect(route.preview.id == "series-tmdb-123")
        #expect(route.preview.requestsExactGuideSeason && route.preview.seasonNumber == 2)
        #expect(route.initialAction == .browseEpisodes)
        model.back()
        #expect(model.titleAnchor == "movie-tmdb-10")
        #expect(model.titles.first?.title == "First")
        model.back()
        #expect(model.screen == .directory && model.serviceSearch == "Disney")
        model.back()
        #expect(model.screen == .home)
        model.retire()
        let count = requests.calls.count
        await model.refresh(force: true)
        #expect(model.services.isEmpty && model.franchises.isEmpty && requests.calls.count == count)
    }

    @Test func unsafeIDsAndTitlesFromAnotherGuideCannotOpen() throws {
        for value in ["", "../a", "a?b", "/#", "a\\b", "%2f", String(repeating: "a", count: 500)] {
            #expect(!CatalogText.slug(value))
        }
        let entry = FranchiseTimeline.Entry(position: 1, titleId: "a", title: "A", kind: "series",
                                            season: 3, releaseDate: nil, continuityId: nil)
        let wrong = GuideTitle(id: "b", title: "A", tmdbId: 12, tmdbType: "tv", imdbId: nil, releaseDate: nil, kind: "series", franchises: [.init(id: "source")])
        #expect(throws: URLError.self) { try wrong.preview(for: entry, in: "source", allowsTMDB: true) }
        let only = GuideTitle(id: "a", title: "A", tmdbId: 12, tmdbType: "tv", imdbId: "tt1111111", releaseDate: nil, kind: "series", franchises: [.init(id: "source")])
        #expect(throws: URLError.self) { try only.preview(for: entry, in: "other", allowsTMDB: true) }
        let preview = try only.preview(for: entry, in: "source", allowsTMDB: false)
        #expect(preview.id == "series-omdb-tt1111111" && preview.tmdbId == nil)
        // A TMDB key alone is a whole catalog (owner, 2026-12-20); no key, no browser.
        #expect(ServiceBrowser.local(.init(tmdbApiKey: "unused")) != nil)
        #expect(ServiceBrowser.local(.init()) == nil)
    }

    @Test func aBrandIsNotARegionOrAProviderEntitlement() throws {
        let directory = ["marvel", "star-wars", "pixar", "star-trek", "new-universe"].map {
            FranchiseGuide(id: $0, name: $0, orders: [.init(id: "release", name: "Release")])
        }
        func ids(_ brand: String?, _ query: String) -> [String] {
            FranchiseBrand.sections(in: directory, brandID: brand, search: query).flatMap(\.guides).map(\.id)
        }
        #expect(ids(nil, "") == directory.map(\.id))
        #expect(ids(nil, "Disney plus") == ["marvel", "star-wars", "pixar"])
        #expect(ids(nil, "Lucasfilm") == ["star-wars"])
        #expect(ids("Paramount+", "") == ["star-trek"])
        #expect(ids("Disney+", "Star") == ["star-wars"])
        #expect(ids(nil, "new-universe") == ["new-universe"])
        let home = ServiceBrowser(region: .canada, tmdb: nil)
        home.open(.franchises)
        home.brandID = "Hulu"
        #expect(home.services.isEmpty && home.screen == .franchises)
        home.back()
        home.open(.franchises)
        #expect(home.brandID == nil)
    }

    @Test func shelfOrderRespectsCustomLayouts() throws {
        let layout = DiscoverHomeLayout()
        #expect(Array(layout.order.prefix(3)) == [.featured, .continueWatching, .services])
        let old = try #require(DiscoverHomeLayout.decode(Data(#"{"version":1,"order":["featured","recommendations","continue-watching"],"hidden":["continue-watching"]}"#.utf8)))
        #expect(Array(old.order.prefix(4)) == [.featured, .services, .recommendations, .continueWatching])
        #expect(!old.isShown(.continueWatching))
    }

    #if os(visionOS)
    @Test func capturedFranchisesAndSeasonDetailsUseTheActualProductionParser() async throws {
        let fixture = try GuideOrderFixture()
        defer { fixture.close() }
        let local = browser(Requests(), captures: fixture.directory)
        local.open(.franchises)
        await local.refresh()
        let marvel = try #require(local.franchises.first { $0.id == "marvel" })
        local.open(.guide(marvel))
        await local.refresh()
        #expect(local.timeline?.order.items.map(\.titleId) == ["finale", "marvels-agent-carter-2015"])
        local.orderID = "chronological"
        await local.refresh()
        let first = try #require(local.timeline?.order.items.first)
        #expect(first.titleId == "marvels-agent-carter-2015" && first.season == 1)
        local.opening = first
        let resolved = await local.resolve(first)
        let destination = try #require(resolved)
        #expect(destination.preview.id == "series-tmdb-61550" && destination.preview.seasonNumber == 1)
        #expect(destination.preview.requestsExactGuideSeason && destination.initialAction == .browseEpisodes)

        guard let path = ProcessInfo.processInfo.environment["VPSTUDIO_PUBLIC_GUIDE_BYTES"] else { return }
        let model = browser(Requests(), captures: URL(fileURLWithPath: path))
        await model.refresh()
        await model.load(.franchises)
        let directory = model.franchises
        #expect(directory.count >= 100)
        let ids = Set(directory.map(\.id))
        let assigned = Set(FranchiseBrand.all.flatMap { $0.collections.flatMap(\.1) })
        print("BRAND_INDEX brands=\(FranchiseBrand.all.count) assigned=\(assigned.intersection(ids).count) all=\(ids.count)")
        for brand in FranchiseBrand.all {
            let sections = FranchiseBrand.sections(in: directory, brandID: brand.id, search: "")
            #expect(!sections.isEmpty)
            let listed = sections.flatMap(\.guides).map(\.id)
            #expect(Set(listed).count == listed.count)
        }
        for slug in ["marvel", "star-wars", "star-trek"] {
            let guide = try #require(directory.first { $0.id == slug })
            model.open(.guide(guide))
            await model.refresh()
            let release = try #require(model.timeline?.order)
            #expect(release.id == "release")
            model.orderID = "chronological"
            #expect(model.timeline == nil)
            await model.refresh()
            let timeline = try #require(model.timeline)
            #expect(timeline.order.items.count >= 20)
            #expect(timeline.order.id == "chronological")
            #expect(release.items.first?.titleId != timeline.order.items.first?.titleId)
            print("ORDERS \(slug) release=\(release.items.first?.titleId ?? "-") chronological=\(timeline.order.items.first?.titleId ?? "-")")
            print("GUIDE \(slug) entries=\(timeline.order.items.count) directory=\(directory.count)")
            if slug == "marvel" {
                let entry = try #require(timeline.order.items.first { $0.titleId == "marvels-agent-carter-2015" && $0.season == 1 })
                model.opening = entry
                let route = try #require(await model.resolve(entry))
                #expect(route.preview.id == "series-tmdb-61550" && route.preview.seasonNumber == 1)
            } else {
                let entry = try #require(timeline.order.items.first)
                model.opening = entry
                let route = try #require(await model.resolve(entry))
                #expect(route.preview.id == (slug == "star-wars" ? "series-tmdb-202998" : "series-tmdb-314"))
            }
            if let folder = ProcessInfo.processInfo.environment["VPSTUDIO_HOME_LIBRARY"] {
                let service = try #require(model.services.first { $0.id == (slug == "star-trek" ? "Paramount+" : "Disney+") })
                for size in [DynamicTypeSize.large, .accessibility5] {
                    let width: CGFloat = size == .large ? 900 : 530
                    let view = VStack(alignment: .leading, spacing: 18) {
                        if size == .large {
                            HStack { ForEach(model.services.prefix(5)) { service in ServiceTile(title: service.name) {} } }
                        }
                        Text(guide.name).font(.largeTitle.bold())
                        ForEach(timeline.order.items.prefix(4)) { item in
                            GuideStep(item: item, opening: false, failed: false) {}
                        }
                        if size == .accessibility5 {
                            ServiceGuideGroups(service: service, guides: directory, select: { _ in })
                        }
                    }
                    .frame(width: width).padding(24).foregroundStyle(VPColor.textPrimary).background(VPColor.abyss)
                    .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
                    let image = try #require(ImageRenderer(content: view).uiImage)
                    let bytes = try #require(image.pngData())
                    let name = slug + (size == .large ? "-steps" : "-large")
                    try bytes.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
                }
            }
            model.back()
        }
    }
    #endif
}
