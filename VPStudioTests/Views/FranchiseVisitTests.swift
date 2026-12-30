import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@MainActor @Suite("Return to a Watch Order", .serialized)
struct FranchiseVisitTests {
    private let viewer = PlaybackTrackingAuthority(guestModeEpoch: "original")
    private let path = "prep"

    private final class Feed: @unchecked Sendable {
        enum Edition { case initial, renumbered, missing, duplicate, noPath, noOrder, newDestination, unavailable }
        private let lock = NSLock()
        private var edition = Edition.initial
        private var sent = [String]()
        func change(_ value: Edition) { lock.withLock { edition = value } }
        var calls: [String] { lock.withLock { sent } }

        func reply(_ request: URLRequest) throws -> (HTTPURLResponse, Data) {
            guard let url = request.url, url.host == "watchlist.wxlter.dev", request.httpMethod == "GET",
                  request.value(forHTTPHeaderField: "Authorization") == nil else { throw URLError(.badURL) }
            let version = lock.withLock { sent.append(url.path); return edition }
            let body: String
            switch url.path {
            case "/api/v1/franchises":
                let extra = version == .noOrder ? "" : #",{"id":"chronological","name":"Chronological"}"#
                body = #"{"franchises":[{"id":"marvel","name":"Marvel","orders":[{"id":"release","name":"Release"}\#(extra)]}]}"#
            case "/api/v1/franchises/marvel":
                guard version != .unavailable else { throw URLError(.timedOut) }
                let position = version == .initial ? 1 : 9
                let series = #"{"titleId":"series","season":2,"kind":"series","title":"Series · Season 2","continuityId":"one""#
                var rows = [
                    #"{"position":2,"titleId":"series","season":1,"kind":"series","title":"Series · Season 1","continuityId":"one"}"#,
                    #"{"position":3,"titleId":"movie","kind":"movie","title":"Finale","continuityId":"two"}"#
                ]
                if version != .missing { rows.insert(series + #","position":\#(position)}"#, at: 0) }
                if version == .duplicate { rows.append(series + #","position":10}"#) }
                let order = url.query?.contains("order=chronological") == true ? "chronological" : "release"
                var paths = #"[{"id":"prep","name":"The next chapter","kind":"prep","titleIds":["series#2"],"targetTitleId":"movie"}]"#
                if version == .noPath { paths = "[]" }
                if version == .newDestination {
                    paths = #"[{"id":"prep","name":"The next chapter","kind":"prep","titleIds":["movie"],"targetTitleId":"series#2"}]"#
                }
                body = """
                {"id":"marvel","continuities":[{"id":"one","name":"One"},{"id":"two","name":"Two"}],
                 "order":{"id":"\(order)","items":[\(rows.joined(separator: ","))]},"routes":\(paths)}
                """
            case "/api/v1/titles/series":
                body = #"{"id":"series","title":"Series","imdbId":"tt1234567","tmdbType":"tv","kind":"series","franchises":[{"id":"marvel"}]}"#
            case "/api/v1/titles/movie":
                body = #"{"id":"movie","title":"Finale","imdbId":"tt1122334","tmdbType":"movie","kind":"movie","franchises":[{"id":"marvel"}]}"#
            default: throw URLError(.badURL)
            }
            return (try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)), Data(body.utf8))
        }
    }

    private func model(_ feed: Feed) async throws -> ServiceBrowser {
        let session = URLProtocolHarness.makeSession { try feed.reply($0) }
        let browser = ServiceBrowser(region: .canada, tmdb: nil, guides: FranchiseDirectory(session: session))
        browser.open(.franchises)
        await browser.refresh()
        browser.open(.guide(try #require(browser.franchises.first)))
        browser.orderID = "chronological"
        await browser.refresh()
        try #require(browser.timeline?.order.items.count == 3)
        return browser
    }

    private func selectSeason(_ browser: ServiceBrowser) async throws -> UUID {
        let row = try #require(browser.timeline?.order.items.first { $0.season == 2 })
        browser.opening = row
        let detail = try #require(await browser.resolve(row, privacy: { viewer }) {
            $0.initialAction == .browseEpisodes && $0.preview.seasonNumber == 2
        })
        #expect(detail.preview.requestsExactGuideSeason)
        return try #require(browser.visitID)
    }

    @Test func restoresOnePreciseStepAfterBackingAllTheWayOutAndRefreshing() async throws {
        let feed = Feed()
        let browser = try await model(feed)
        browser.continuity = "two"
        browser.selectStory(path)
        let id = try await selectSeason(browser)
        browser.back()
        browser.back()
        browser.back()
        #expect(browser.screen == .home && browser.timeline == nil)
        feed.change(.renumbered)
        browser.open(.franchises)
        let before = feed.calls
        await browser.returnToVisit(id, privacy: { viewer })
        #expect(browser.orderID == "chronological" && browser.opening == nil)
        await browser.refresh()
        #expect(browser.storyID == path && browser.storyAnchor == 9 && browser.returnedPosition == 9)
        #expect(browser.continuity == "two" && browser.timelineAnchor == nil)
        #expect(feed.calls == before + ["/api/v1/franchises/marvel"])
        #expect(browser.story?.steps.first?.season == 2 && browser.opening == nil)
        browser.back()
        #expect(browser.storyID == nil && browser.returnedPosition == nil && browser.continuity == "two")
        browser.back()
        browser.open(.guide(try #require(browser.franchises.first)))
        await browser.refresh()
        #expect(browser.orderID == "release" && browser.storyID == nil && browser.timelineAnchor == nil)
    }

    @Test func ordinaryOrderKeepsTheFilterAndRetriesTheGuideNotTheTitle() async throws {
        let feed = Feed()
        let browser = try await model(feed)
        browser.continuity = "one"
        let id = try await selectSeason(browser)
        browser.back()
        await browser.returnToVisit(id, privacy: { viewer })
        feed.change(.unavailable)
        await browser.refresh()
        #expect(browser.failures.contains(.order) && browser.timeline == nil && browser.visitID == id)
        feed.change(.renumbered)
        await browser.load(.order, force: true)
        #expect(browser.timelineAnchor == 9 && browser.continuity == "one" && browser.storyID == nil)
        #expect(feed.calls.filter { $0.contains("/titles/") }.count == 1)
        browser.forgetVisit()
        #expect(browser.visitID == nil && browser.returnedPosition == nil)
    }

    @Test func changedMembershipCannotReturnToAnotherRoleSeasonOrPath() async throws {
        for edition in [Feed.Edition.missing, .duplicate, .noPath, .newDestination] {
            let feed = Feed()
            let browser = try await model(feed)
            browser.selectStory(path)
            let id = try await selectSeason(browser)
            browser.back()
            browser.back()
            feed.change(edition)
            await browser.returnToVisit(id, privacy: { viewer })
            await browser.refresh()
            #expect(browser.returnUnavailable && browser.visitID == nil && browser.storyID == nil)
            #expect(browser.timelineAnchor == nil && browser.returnedPosition == nil && browser.failures.isEmpty)
        }
    }

    @Test func removedOrderAndRetiredWorkspaceDiscardTheVisit() async throws {
        let feed = Feed()
        let browser = try await model(feed)
        let id = try await selectSeason(browser)
        browser.back()
        feed.change(.noOrder)
        await browser.refresh(force: true)
        await browser.returnToVisit(id, privacy: { viewer })
        #expect(browser.visitID == nil && browser.screen == .franchises)
        let fresh = try await model(Feed())
        let active = try await selectSeason(fresh)
        fresh.retire()
        await fresh.returnToVisit(active, privacy: { viewer })
        #expect(fresh.visitID == nil && fresh.screen == .home)
    }

    @Test func guestBlockedAndStaleDetailRequestsNeverCreateAShortcut() async throws {
        let browser = try await model(Feed())
        let row = try #require(browser.timeline?.order.items.first)
        browser.opening = row
        let declined = await browser.resolve(row, privacy: { viewer }, present: { _ in false })
        #expect(declined == nil && browser.visitID == nil)
        browser.opening = row
        let guest = await browser.resolve(row, privacy: { nil })
        #expect(guest != nil && browser.visitID == nil)
        browser.opening = row
        var reads = 0
        let stale = await browser.resolve(row, privacy: {
            reads += 1
            return reads == 1 ? viewer : .init(guestModeEpoch: "changed")
        }, present: { _ in Issue.record("Previous viewer's Details must not open"); return false })
        #expect(reads == 2 && stale == nil && browser.visitID == nil)
        let id = try await selectSeason(browser)
        browser.back()
        await browser.returnToVisit(id, privacy: { .init(guestModeEpoch: "changed") })
        #expect(browser.visitID == nil && browser.screen == .franchises)
    }

    @Test func staleShortcutCannotReplaceASelectedTitleOrReopenAfterDismissal() async throws {
        let browser = try await model(Feed())
        browser.selectStory(path)
        let first = try await selectSeason(browser)
        let end = try #require(browser.story?.destination.first)
        browser.opening = end
        let route = try #require(await browser.resolve(end, privacy: { viewer }))
        #expect(route.initialAction == .none)
        let id = try #require(browser.visitID)
        let visit = try #require(await browser.verifiedVisit(id, privacy: { viewer }))
        #expect(id != first && visit.isDestination)
        browser.back()
        browser.back()
        await browser.returnToVisit(first, privacy: { viewer })
        #expect(browser.screen == .franchises)
        await browser.returnToVisit(id, privacy: { browser.forgetVisit(); return viewer })
        #expect(browser.screen == .franchises && browser.visitID == nil)
    }

    @Test func posterIsOptionalAndCannotSupplyAnArbitraryDestination() throws {
        let prefix = "https://image.tmdb.org/t/p/w500/"
        func key(_ value: Any) throws -> String? {
            let json: [String: Any] = ["id": "movie", "kind": "movie", "title": "Movie", "tmdbType": "movie",
                                       "tmdbId": 12, "franchises": [["id": "marvel"]], "posterUrl": value]
            let data = try JSONSerialization.data(withJSONObject: json)
            return try JSONDecoder().decode(GuideTitle.self, from: data).posterUrl?.path
        }
        #expect(try key(prefix + "Az-0_1.jpg") == "/Az-0_1.jpg")
        let invalid: [Any] = [false, 5, NSNull(), ["path": "poster"], "https://example.com/image.jpg",
                              prefix + "../image.jpg", prefix + "a.jpg?q=2", prefix + "a.jpg#hash",
                              prefix + "%2Fimage.jpg", prefix + String(repeating: "a", count: 101) + ".jpg"]
        for value in invalid { #expect(try key(value) == nil) }
    }
}

extension FranchiseVisitTests {
    @Test func publishedStoriesReopenOnTheChosenSeasonOrDestination() async throws {
        guard let source = ProcessInfo.processInfo.environment["VPSTUDIO_STORY_RETURNS"] else { return }
        let root = URL(fileURLWithPath: source)
        let choices: [(String, String, String, Int?)] = [
            ("marvel", "prep-avengers-doomsday-2026", "loki-2021", 2),
            ("star-wars", "prep-the-mandalorian-and-grogu-2026", "the-mandalorian-and-grogu-2026", nil),
            ("star-trek", "jean-luc-picard", "star-trek-generations-1994", nil)
        ]
        for (slug, storyID, title, season) in choices {
            for order in ["release", "chronological"] {
                let session = URLProtocolHarness.makeSession { request in
                    let url = try #require(request.url)
                    let file: String
                    switch url.path {
                    case "/api/v1/franchises": file = "franchises"
                    case "/api/v1/franchises/\(slug)":
                        try #require(url.query == "order=\(order)&lang=en")
                        file = order == "release" ? slug + "-release" : slug
                    case "/api/v1/titles/\(title)": file = title
                    default: throw URLError(.badURL)
                    }
                    let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
                    return (response, try Data(contentsOf: root.appendingPathComponent(file + ".json")))
                }
                let browser = ServiceBrowser(region: .canada, tmdb: nil, guides: FranchiseDirectory(session: session))
                browser.open(.franchises)
                await browser.refresh()
                let guide = try #require(browser.franchises.first { $0.id == slug })
                browser.open(.guide(guide))
                browser.orderID = order
                await browser.refresh()
                browser.selectStory(storyID)
                let story = try #require(browser.story)
                let rows = story.steps + story.destination
                let row = try #require(rows.first { $0.titleId == title && $0.season == season })
                browser.opening = row
                let detail = try #require(await browser.resolve(row, privacy: { viewer }))
                let id = try #require(browser.visitID)
                let visit = try #require(await browser.verifiedVisit(id, privacy: { viewer }))
                #expect(visit.posterURL != nil && visit.posterURL == detail.preview.posterURL)
                #expect(visit.isDestination == (slug == "star-wars"))
                browser.back()
                browser.back()
                await browser.returnToVisit(id, privacy: { viewer })
                await browser.refresh()
                try #require(browser.orderID == order && browser.storyID == storyID)
                try #require(browser.storyAnchor == row.position && browser.returnedPosition == row.position)
                #expect(browser.opening == nil && !browser.returnUnavailable)
                print("GUIDE_RETURN \(slug) \(order) \(title) season=\(season ?? -1) row=\(row.position)")
                #if os(visionOS)
                if order == "chronological", let out = ProcessInfo.processInfo.environment["VPSTUDIO_HOME_LIBRARY"] {
                    for (name, width, size) in [("wide", CGFloat(840), DynamicTypeSize.large),
                                                ("tight", 390, .large), ("largest", 480, .accessibility5)] {
                        let content = VStack(alignment: .leading, spacing: 18) {
                            FranchiseReturnCard(visit: visit, guide: guide, resume: {}, forget: {})
                            GuideStep(item: row, opening: false, failed: false,
                                number: story.steps.firstIndex(of: row).map { $0 + 1 },
                                isDestination: visit.isDestination, lastOpened: true) {}
                        }
                        .frame(width: width).padding(20).foregroundStyle(VPColor.textPrimary).background(VPColor.abyss)
                        .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
                        .environment(\.artworkDemandSuspended, true)
                        let image = try #require(ImageRenderer(content: content).uiImage)
                        #expect(image.size.width == width + 40)
                        let file = URL(fileURLWithPath: out).appendingPathComponent("\(slug)-\(name).png")
                        try #require(image.pngData()).write(to: file)
                    }
                }
                #endif
            }
        }
    }
}
