import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@MainActor @Suite("Franchise story paths", .serialized)
struct FranchiseStoryTests {
    private final class Feed: @unchecked Sendable {
        private let lock = NSLock()
        private var revision = 0
        private var paths = [String]()
        var calls: [String] { lock.withLock { paths } }
        func update(_ value: Int) { lock.withLock { revision = value } }
        let release = DispatchSemaphore(value: 0)
        let holdTitle: Bool

        init(holdTitle: Bool = false) { self.holdTitle = holdTitle }

        func reply(_ request: URLRequest) throws -> (HTTPURLResponse, Data) {
            guard let url = request.url, url.host == "watchlist.wxlter.dev",
                  request.value(forHTTPHeaderField: "Authorization") == nil,
                  let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            else { throw URLError(.badURL) }
            let version = lock.withLock { paths.append(url.path); return revision }
            let data: String
            switch url.path {
            case "/api/v1/franchises":
                data = #"{"franchises":[{"id":"test","name":"Test","orders":[{"id":"release","name":"Release"}]}]}"#
            case "/api/v1/franchises/test":
                let routes = version == 2 ? "[]" : Self.pathsJSON
                data = Self.timeline(routes, offset: version)
            case "/api/v1/titles/series":
                if holdTitle && release.wait(timeout: .now() + 5) != .success { throw URLError(.timedOut) }
                data = #"{"id":"series","title":"Series","imdbId":"tt1234567","tmdbType":"tv","kind":"series","franchises":[{"id":"test"}]}"#
            case "/api/v1/titles/movie":
                data = #"{"id":"movie","title":"Finale","imdbId":"tt1122334","tmdbType":"movie","kind":"movie","franchises":[{"id":"test"}]}"#
            default: throw URLError(.badURL)
            }
            return (response, Data(data.utf8))
        }

        static let pathsJSON = """
        [{"id":"prep","kind":"prep","name":"Catch up","titleIds":["series#2"],"targetTitleId":"movie","url":"https://example.invalid"},
         {"id":"arc","kind":"character","name":"Éowyn","titleIds":["movie","series"]}]
        """

        static func timeline(_ routes: String, offset: Int = 0) -> String {
            """
            {"id":"test","continuities":[{"id":"one","name":"One"},{"id":"two","name":"Two"}],
             "order":{"id":"release","items":[
               {"titleId":"series","position":\(1+offset),"season":2,"title":"S2","kind":"series","continuityId":"one"},
               {"titleId":"series","position":\(2+offset),"season":1,"title":"S1","kind":"series","continuityId":"one"},
               {"titleId":"movie","position":\(3+offset),"title":"Finale","kind":"movie","continuityId":"two"}]},
             "routes":\(routes)}
            """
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

    @Test func storyOrderAndWholeSeriesAreIndependentOfFullTimeline() async throws {
        let feed = Feed()
        let browser = try await model(feed)
        let timeline = try #require(browser.timeline)
        let paths = timeline.stories
        #expect(paths.map(\.id) == ["prep", "arc"])
        #expect(FranchiseStory.matching(paths, query: " eowyn ").map(\.id) == ["arc"])
        #expect(FranchiseStory.matching(paths, query: "Finale").count == 2)
        #expect(FranchiseStory.matching(paths, query: "missing").isEmpty)
        browser.continuity = "two"
        browser.timelineAnchor = 3
        browser.selectStory("unknown")
        #expect(browser.story == nil)
        browser.selectStory("arc")
        let arc = try #require(browser.story)
        #expect(arc.steps.map(\.position) == [3, 2, 1])
        #expect(arc.steps.compactMap(\.season) == [1, 2])
        #expect(feed.calls.count == 2)
        browser.back()
        #expect(browser.timelineAnchor == 3 && browser.continuity == "two" && browser.story == nil)
        #expect(browser.timeline?.order.items.map(\.position) == [1, 2, 3])
        browser.opening = arc.steps[1]
        let filtered = await browser.resolve(arc.steps[1])
        #expect(filtered == nil && feed.calls.count == 2)
        browser.back()
        #expect(browser.screen == .franchises)
    }

    @Test func catchUpOpensExactSeasonAndThenTheDestinationInApp() async throws {
        let feed = Feed()
        let browser = try await model(feed)
        browser.selectStory("prep")
        let story = try #require(browser.story)
        let wrong = try #require(browser.timeline?.order.items.last { $0.season == 1 })
        browser.opening = wrong
        let rejected = await browser.resolve(wrong)
        #expect(rejected == nil && browser.opening == nil && feed.calls.count == 2)
        let season = try #require(story.steps.first)
        browser.opening = season
        let series = try #require(await browser.resolve(season))
        #expect(series.preview.id == "series-omdb-tt1234567" && series.preview.seasonNumber == 2)
        #expect(series.initialAction == .browseEpisodes && series.preview.requestsExactGuideSeason)
        let target = try #require(story.destination.first)
        browser.opening = target
        let movie = try #require(await browser.resolve(target))
        #expect(movie.preview.id == "movie-omdb-tt1122334" && movie.initialAction == .none)
        #expect(feed.calls == ["/api/v1/franchises", "/api/v1/franchises/test", "/api/v1/titles/series", "/api/v1/titles/movie"])
    }

    @Test func refreshedPositionsFollowTheTitleAndRemovedPathsReturnToTheOrder() async throws {
        let feed = Feed()
        let browser = try await model(feed)
        browser.timelineAnchor = 2
        browser.selectStory("prep")
        browser.storyAnchor = 1
        feed.update(1)
        await browser.refresh(force: true)
        #expect(browser.storyID == "prep" && browser.storyAnchor == 2 && browser.timelineAnchor == 3)
        feed.update(2)
        await browser.refresh(force: true)
        #expect(browser.storyID == nil && browser.storyAnchor == nil && browser.storyUnavailable)
        #expect(browser.timelineAnchor == 4 && browser.timeline?.order.items.count == 3)
        browser.retire()
        #expect(browser.timeline == nil && !browser.storyUnavailable)
    }

    @Test func lateResponseCannotOpenOrClearAReselectedRow() async throws {
        let feed = Feed(holdTitle: true)
        let browser = try await model(feed)
        browser.selectStory("prep")
        let row = try #require(browser.story?.steps.first)
        browser.opening = row
        let before = browser.openingID
        let first = Task { await browser.resolve(row) }
        defer { feed.release.signal() }
        for _ in 0..<200 where feed.calls.count < 3 { try await Task.sleep(for: .milliseconds(5)) }
        try #require(feed.calls.count == 3)
        browser.back()
        browser.selectStory("arc")
        browser.opening = row
        #expect(browser.openingID != before)
        feed.release.signal()
        let obsolete = await first.value
        #expect(obsolete == nil && browser.opening == row && browser.failedEntry == nil)
    }

    @Test func malformedPathsCannotSpoilTheGuideOrSendAStaleReference() throws {
        func decode(_ json: String) throws -> FranchiseTimeline {
            try JSONDecoder().decode(FranchiseTimeline.self, from: Data(Feed.timeline(json).utf8))
        }
        let mixed = """
        [null,5,{"id":"missing","kind":"prep","name":"Lost","titleIds":["series#4"]},
         {"id":"twice","kind":"theme","name":"Duplicate","titleIds":["series","series#1"]},
         {"id":"stale","kind":"prep","name":"Old","titleIds":["series"],"targetTitleId":"gone"},
         {"id":"ok","kind":"theme","name":"Finale","titleIds":["movie"]},
         {"id":"repeat","kind":"theme","name":"Path 1","titleIds":["movie"]},
         {"id":"repeat","kind":"theme","name":"Path 2","titleIds":["movie"]},
         {"id":"bad","kind":"theme","name":"Invalid","titleIds":["series#1#2"]}]
        """
        #expect(try decode(mixed).stories.map(\.id) == ["ok"])
        for bad in ["../a", "series#02", "series#", "movie#1", "series#-1", "https://example.invalid"] {
            let input = #"[{"id":"bad","kind":"prep","name":"Invalid","titleIds":["\#(bad)"]}]"#
            #expect(try decode(input).stories.isEmpty)
        }
        for invalid in ["{}", "null", "false", "[]"] {
            let parsed = try decode(invalid)
            #expect(parsed.stories.isEmpty && parsed.order.items.count == 3)
        }
    }

    @Test func capturedPathsKeepThePublishersSequenceAcrossOrders() throws {
        let fixture = try GuideOrderFixture()
        defer { fixture.close() }
        for file in ["marvel.json", "marvel-release.json"] {
            let bytes = try Data(contentsOf: fixture.directory.appendingPathComponent(file))
            let timeline = try JSONDecoder().decode(FranchiseTimeline.self, from: bytes)
            let story = try #require(timeline.stories.first { $0.id == "agent" })
            #expect(story.steps.map(\.titleId) == ["marvels-agent-carter-2015", "finale"])
            #expect(story.steps.first?.season == 1)
        }

        guard let root = ProcessInfo.processInfo.environment["VPSTUDIO_PUBLIC_GUIDE_BYTES"] else { return }
        for (slug, count) in [("marvel", 29), ("star-wars", 6), ("star-trek", 3)] {
            func read(_ suffix: String) throws -> FranchiseTimeline {
                let url = URL(fileURLWithPath: root).appendingPathComponent(slug + suffix + ".json")
                return try JSONDecoder().decode(FranchiseTimeline.self, from: Data(contentsOf: url))
            }
            let timeline = try read("")
            let release = try read("-release")
            func sequence(_ list: FranchiseTimeline) -> [String: [String]] {
                Dictionary(uniqueKeysWithValues: list.stories.map { story in
                    let ids = (story.steps + story.destination).map { $0.titleId + "#" + String($0.season ?? -1) }
                    return (story.id, ids)
                })
            }
            #expect(timeline.stories.count == count && release.stories.count == count)
            #expect(sequence(timeline) == sequence(release))
            if slug == "marvel" {
                let prep = try #require(timeline.stories.first { $0.id == "prep-avengers-doomsday-2026" })
                #expect(prep.steps.filter { $0.titleId == "loki-2021" }.compactMap(\.season) == [1, 2])
                #expect(prep.destination.first?.titleId == "avengers-doomsday-2026")
                #expect(timeline.stories.first { $0.id == "infinity-saga" }?.steps.count == 23)
            }
            print("STORIES \(slug) paths=\(timeline.stories.count) steps=\(timeline.stories.reduce(0) { $0 + $1.steps.count })")
            #if os(visionOS)
            if let out = ProcessInfo.processInfo.environment["VPSTUDIO_HOME_LIBRARY"] {
                let story = try #require(timeline.stories.first { $0.kind == .prep } ?? timeline.stories.first)
                for (name, width, size) in [("wide", CGFloat(900), DynamicTypeSize.large),
                                           ("compact", 450, .large), ("large", 510, .accessibility5)] {
                    let view = VStack(alignment: .leading, spacing: 14) {
                        FranchiseStoryShelf(stories: timeline.stories) { _ in }
                        Divider()
                        FranchiseStoryHeading(story: story)
                        ForEach(Array(story.steps.prefix(2).enumerated()), id: \.element.id) { index, entry in
                            GuideStep(item: entry, opening: false, failed: false, number: index + 1) {}
                        }
                        if let entry = story.destination.first {
                            Text("Then Watch").font(.title3.bold())
                            GuideStep(item: entry, opening: false, failed: false, isDestination: true) {}
                        }
                    }
                    .frame(width: width).padding(24).foregroundStyle(VPColor.textPrimary).background(VPColor.abyss)
                    .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
                    let image = try #require(ImageRenderer(content: view).uiImage)
                    #expect(image.size.width == width + 48)
                    try #require(image.pngData()).write(to: URL(fileURLWithPath: out).appendingPathComponent(slug + "-" + name + ".png"))
                }
            }
            #endif
        }
    }
}
