import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@MainActor @Suite("Finding a place in a watch order", .serialized)
struct FranchiseOrderTests {
    private final class Feed: @unchecked Sendable {
        enum Edition { case initial, moved, removed, duplicate, failed, reclassified }
        private let lock = NSLock()
        private var requests = [String]()
        private var edition = Edition.initial
        var calls: [String] { lock.withLock { requests } }
        func change(_ value: Edition) { lock.withLock { edition = value } }

        func reply(_ request: URLRequest) throws -> (HTTPURLResponse, Data) {
            guard let url = request.url, url.host == "watchlist.wxlter.dev", request.httpMethod == "GET",
                  request.value(forHTTPHeaderField: "Authorization") == nil,
                  let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            else { throw URLError(.badURL) }
            let version = lock.withLock { requests.append(url.absoluteString); return edition }
            let body: String
            switch url.path {
            case "/api/v1/franchises":
                body = """
                {"franchises":[{"id":"test","name":"Test","orders":[
                  {"id":"release","name":"Release"},{"id":"chronological","name":"Chronological"}]}]}
                """
            case "/api/v1/franchises/test":
                guard version != .failed else { throw URLError(.timedOut) }
                let order = url.query == "order=release&lang=en" ? "release" : "chronological"
                let position = version == .moved ? 44 : order == "release" ? 6 : 17
                let rating = version == .reclassified ? "optional" : "essential"
                func episode(_ number: Int) -> String {
                    """
                    {"position":\(number),"titleId":"saga","title":"Éowyn’s Journey","season":2,"kind":"series",
                     "continuityId":"a","releaseDate":"2022-03-05","importance":"\(rating)"}
                    """
                }
                var items = [
                    #"{"position":1,"titleId":"saga","title":"Éowyn’s Journey","season":20,"kind":"series","continuityId":"a","importance":"recommended"}"#,
                    #"{"position":2,"titleId":"other","title":"Other film","kind":"movie","continuityId":"b","importance":"essential"}"#,
                    #"{"position":3,"titleId":"side","title":"Side-Story","kind":"movie","continuityId":"a","importance":"optional"}"#,
                    #"{"position":4,"titleId":"lost","title":"Unrated","kind":"movie","continuityId":"b","importance":{"bad":true}}"#,
                    #"{"position":5,"titleId":"future","title":"New tag","kind":"movie","continuityId":"a","importance":"new"}"#
                ]
                if version != .removed { items.append(episode(position)) }
                if version == .duplicate { items.append(episode(99)) }
                body = """
                {"id":"test","continuities":[{"id":"a","name":"A"},{"id":"b","name":"B"}],
                 "order":{"id":"\(order)","items":[\(items.joined(separator: ","))]},
                 "routes":[{"id":"prep","kind":"prep","name":"Before the film","titleIds":["side"],"targetTitleId":"other"}]}
                """
            case "/api/v1/titles/saga":
                body = #"{"id":"saga","title":"Journey","kind":"series","tmdbType":"tv","imdbId":"tt1111111","franchises":[{"id":"test"}]}"#
            default: throw URLError(.badURL)
            }
            return (response, Data(body.utf8))
        }
    }

    private func model(_ feed: Feed) async throws -> ServiceBrowser {
        let session = URLProtocolHarness.makeSession { try feed.reply($0) }
        let browser = ServiceBrowser(region: .canada, tmdb: nil, guides: FranchiseDirectory(session: session))
        browser.open(.franchises)
        await browser.refresh()
        browser.open(.guide(try #require(browser.franchises.first)))
        await browser.refresh()
        return browser
    }

    @Test func findRecognizesExactSeasonsYearsAndOriginalNumbersWithoutCallingThePublisher() async throws {
        let feed = Feed()
        let browser = try await model(feed)
        let guide = try #require(browser.timeline)
        #expect(guide.find(" Éowyn's  S02 ").map(\.position) == [6])
        #expect(guide.find("journey season 2").map(\.position) == [6])
        #expect(guide.find("2022 eowyn").map(\.position) == [6])
        #expect(guide.find("eowyn s20").map(\.position) == [1])
        #expect(guide.find("side story").map(\.position) == [3])
        #expect(guide.find("sidestory").map(\.position) == [3])
        #expect(guide.find("#6").map(\.season) == [2])
        #expect(guide.find(" #abc ").isEmpty && guide.find("#7").isEmpty && guide.find(" - ").isEmpty)
        #expect(guide.find("").count == 6 && guide.find(String(repeating: "x", count: 513)).isEmpty)
        #expect(feed.calls.count == 2 && browser.visitID == nil && browser.openingID == nil)
    }

    @Test func plansKeepOriginalNumbersAndNeverRemoveOptionalRowsFromAStory() async throws {
        let feed = Feed()
        let browser = try await model(feed)
        let guide = try #require(browser.timeline)
        #expect(browser.plan.lengths == [.full, .highlights, .essentials])
        #expect(browser.plan.count(.highlights) == 3 && browser.plan.count(.essentials) == 2)
        let hidden = try #require(guide.find("#3").first)
        browser.opening = hidden
        browser.chooseLength(.highlights, revision: guide.revision)
        #expect(browser.plan.rows.map(\.position) == [1, 2, 6] && browser.opening == nil)
        browser.continuity = "a"
        #expect(browser.plan.rows.map(\.position) == [1, 6] && browser.plan.total == 4)
        browser.chooseLength(.essentials, revision: guide.revision)
        #expect(browser.plan.rows.map(\.position) == [6])
        browser.opening = hidden
        let refused = await browser.resolve(hidden)
        #expect(refused == nil && browser.opening == nil)
        browser.selectStory("prep")
        #expect(browser.story?.steps == [hidden] && browser.story?.destination.first?.position == 2)
        #expect(!browser.locate(hidden, revision: guide.revision))
        browser.back()
        #expect(browser.plan.length == .essentials && browser.continuity == "a")
        #expect(browser.locate(hidden, revision: guide.revision))
        #expect(browser.plan.length == .full && browser.continuity == nil && browser.timelineAnchor == 3)
        #expect(browser.locatedPosition == 3 && browser.visitID == nil && feed.calls.count == 2)
        browser.back()
        #expect(browser.timelineAnchor == nil && browser.locatedPosition == nil && browser.plan.rows.isEmpty)
        #expect(!browser.locate(hidden, revision: guide.revision))
    }

    @Test func orderAndRefreshMoveTheSameSeasonWithoutOldSheetOrPositionReuse() async throws {
        let feed = Feed()
        let browser = try await model(feed)
        let old = try #require(browser.timeline)
        let row = try #require(old.find("#6").first)
        browser.continuity = "a"
        browser.chooseLength(.essentials, revision: old.revision)
        #expect(browser.locate(row, revision: old.revision))
        browser.orderID = "chronological"
        feed.change(.failed)
        await browser.refresh()
        #expect(browser.timeline == nil && browser.failures.contains(.order))
        feed.change(.initial)
        await browser.refresh(force: true)
        #expect(browser.timelineAnchor == 17 && browser.locatedPosition == 17 && browser.continuity == "a")
        #expect(browser.plan.length == .essentials && browser.plan.rows.map(\.position) == [17])
        browser.chooseLength(.full, revision: old.revision)
        #expect(!browser.locate(row, revision: old.revision) && browser.plan.length == .essentials)
        feed.change(.moved)
        await browser.refresh(force: true)
        #expect(browser.timelineAnchor == 44 && browser.locatedPosition == 44)
        feed.change(.duplicate)
        await browser.refresh(force: true)
        #expect(browser.timelineAnchor == nil && browser.locatedPosition == nil && browser.locationUnavailable)
        #expect(!feed.calls.contains { $0.contains("/titles/") })
    }

    @Test func missingOrAmbiguousCounterpartsNeverSelectADifferentSeason() async throws {
        for version in [Feed.Edition.removed, .duplicate, .reclassified] {
            let feed = Feed()
            let browser = try await model(feed)
            let guide = try #require(browser.timeline)
            browser.chooseLength(.essentials, revision: guide.revision)
            browser.timelineAnchor = 6
            browser.orderID = "chronological"
            feed.change(version)
            await browser.refresh()
            #expect(browser.timelineAnchor == nil && browser.locatedPosition == nil && browser.locationUnavailable)
            #expect(browser.plan.rows.allSatisfy { $0.season != 20 } && feed.calls.count == 3)
            browser.retire()
            #expect(browser.plan.rows.isEmpty && !browser.locationUnavailable)
        }
    }

    @Test func changingCutsDuringLookupAndEquivalentCutsKeepSelectionSafe() async throws {
        let feed = Feed()
        let browser = try await model(feed)
        let guide = try #require(browser.timeline)
        let row = try #require(guide.find("#6").first)
        browser.opening = row
        let route = await browser.resolve(row, privacy: {
            browser.chooseLength(.highlights, revision: guide.revision)
            return PlaybackTrackingAuthority(guestModeEpoch: "current")
        })
        #expect(route == nil && browser.openingID == nil && browser.visitID == nil && feed.calls.count == 2)
        browser.continuity = "b"
        #expect(browser.plan.lengths == [.full, .essentials])
        #expect(browser.plan.length == .essentials && browser.plan.rows.map(\.position) == [2])
    }

    @Test func firstInACutIsOnlyAnAnchorWhenExplicitlyChosen() async throws {
        let feed = Feed()
        let browser = try await model(feed)
        browser.timelineAnchor = 1
        browser.orderID = "chronological"
        await browser.refresh()
        #expect(browser.timelineAnchor == nil && browser.locatedPosition == nil)
        let guide = try #require(browser.timeline)
        browser.continuity = "a"
        browser.chooseLength(.essentials, revision: guide.revision)
        let row = try #require(browser.plan.rows.first)
        browser.opening = row
        let route = await browser.resolve(row, privacy: { PlaybackTrackingAuthority(guestModeEpoch: "current") })
        #expect(route != nil && browser.returnedPosition == 17)
        browser.timelineAnchor = row.position
        browser.orderID = "release"
        await browser.refresh()
        #expect(browser.timelineAnchor == 6 && browser.locatedPosition == 6)
    }

    @Test func explicitReturnRestoresTheCutButNeverHidesTheRequestedSeason() async throws {
        let viewer = PlaybackTrackingAuthority(guestModeEpoch: "current")
        for version in [Feed.Edition.moved, .reclassified] {
            let feed = Feed()
            let browser = try await model(feed)
            let guide = try #require(browser.timeline)
            let row = try #require(guide.find("#6").first)
            browser.chooseLength(.essentials, revision: guide.revision)
            browser.opening = row
            let route = await browser.resolve(row, privacy: { viewer })
            #expect(route?.preview.seasonNumber == 2 && route?.preview.requestsExactGuideSeason == true)
            let id = try #require(browser.visitID)
            browser.back()
            feed.change(version)
            await browser.returnToVisit(id, privacy: { viewer })
            await browser.refresh()
            #expect(browser.plan.length == (version == .moved ? .essentials : .full))
            #expect(browser.returnedPosition == (version == .moved ? 44 : 6))
            #expect(browser.plan.rows.contains { $0.position == browser.timelineAnchor && $0.season == 2 })
            #expect(feed.calls.filter { $0.contains("/titles/") }.count == 1)
        }
    }

    @Test func capturedOrdersOfferTheRightCutsAndFindSeasonTwo() throws {
        guard let root = ProcessInfo.processInfo.environment["VPSTUDIO_PUBLIC_GUIDE_BYTES"] else { return }
        for (slug, total, highlights, essentials) in [("marvel", 296, 75, 18), ("star-wars", 64, 16, 7), ("star-trek", 27, 16, 5)] {
            for suffix in ["-release", ""] {
                let url = URL(fileURLWithPath: root).appendingPathComponent(slug + suffix + ".json")
                let guide = try JSONDecoder().decode(FranchiseTimeline.self, from: Data(contentsOf: url))
                let plan = FranchiseTimeline.Plan(items: guide.order.items, continuity: nil, length: .essentials)
                #expect(plan.rows.count == essentials && plan.total == total && plan.count(.highlights) == highlights)
                #expect(plan.rows == guide.order.items.filter { $0.importance == .essential })
                print("CUT \(slug) \(guide.order.id) full=\(plan.total) highlights=\(plan.count(.highlights)) essentials=\(plan.rows.count)")
                if slug == "marvel" {
                    let matches = guide.find("loki s2")
                    #expect(matches.map(\.position) == [suffix.isEmpty ? 80 : 250])
                    #expect(matches == guide.find("Loki season 2"))
                    let documentary = guide.find("Making of Loki Season 2")
                    #expect(documentary.count == 1 && documentary.first?.season == nil)
                    #if os(visionOS)
                    if suffix.isEmpty { try render(plan, guide: guide, located: try #require(matches.first)) }
                    #endif
                }
            }
        }
    }

    #if os(visionOS)
    private func render(_ plan: FranchiseTimeline.Plan, guide: FranchiseTimeline, located: FranchiseTimeline.Entry) throws {
        guard let out = ProcessInfo.processInfo.environment["VPSTUDIO_HOME_LIBRARY"] else { return }
        let outside = try #require(guide.order.items.first { $0.importance == .optional })
        for (name, width, size) in [("wide", CGFloat(890), DynamicTypeSize.large),
                                   ("compact", 408, .large), ("large", 500, .accessibility5)] {
            let panel = VStack(alignment: .leading, spacing: 14) {
                FranchiseLengthControl(plan: plan) { _ in }
                GuideStep(item: located, opening: false, failed: false, located: true, showImportance: false) {}
                GuideStep(item: outside, opening: false, failed: false, jump: .fullOrder) {}
            }
            .frame(width: width).padding(24).foregroundStyle(VPColor.textPrimary).background(VPColor.abyss)
            .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
            let image = try #require(ImageRenderer(content: panel).uiImage)
            #expect(image.size.width == width + 48)
            try #require(image.pngData()).write(to: URL(fileURLWithPath: out).appendingPathComponent("plan-\(name).png"))
        }
    }
    #endif
}
