import Foundation
import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import VPStudio

@MainActor
@Suite("Local Search Assistant")
struct SearchAssistantWorkspaceTests {
    @Test func preservesCorrectCatalogIdentityAndRejectsWrongYearTypeAndAmbiguity() throws {
        let result = Self.row("movie-tmdb-22", title: "Amélie", year: 2001)
        let remake = Self.row("movie-tmdb-23", title: "Amélie", year: 2025)
        let otherType = Self.row("series-tmdb-24", type: .series, title: "Amélie", year: 2001)
        let unrelated = Self.row("movie-tmdb-25", title: "The Making of Amélie", year: 2001)
        let suggestion = Self.suggestion("Amelie", year: 2001)
        #expect(SearchAssistantCatalog.match(suggestion, in: [unrelated, remake, otherType]) == nil)
        #expect(SearchAssistantCatalog.match(suggestion, in: [unrelated, remake, otherType, result, result]) == result)
        #expect(SearchAssistantCatalog.match(Self.suggestion("Amelie", year: nil), in: [remake, result]) == nil)
        #expect(SearchAssistantCatalog.match(suggestion, in: [result, Self.row("not-the-same", title: "Amelie", year: 2001)]) == nil)
    }

    @Test func explicitPromptAndCatalogOnlyRetryNeverOpenAnUnconfirmedTitle() async throws {
        let catalog = Catalog()
        let prompts = PromptRecorder()
        let workspace = SearchAssistantWorkspace(catalog: catalog) { text in
            await prompts.record(text)
            return [Self.suggestion("Amelie", year: 2001), Self.suggestion("Made Up Film", year: nil)]
        }
        #expect(workspace.state == .ready && !workspace.isWorking)
        workspace.submit(" ")
        workspace.submit(String(repeating: "X", count: 501))
        #expect(await prompts.values.isEmpty)
        #expect(await catalog.requests.isEmpty)

        workspace.submit("  Something uplifting  ")
        try await waitUntil { workspace.state == .results([]) }
        let row = Self.row("movie-tmdb-22", title: "Amélie", year: 2001)
        await catalog.load(["Amelie": [row]])
        workspace.retryCatalog()
        try await waitUntil { !workspace.isWorking }
        guard case .results(let picks) = workspace.state else { Issue.record("Expected catalog results"); return }
        #expect(picks.count == 1)
        let pick = try #require(picks.first)
        #expect(workspace.destination(for: pick) == row && pick.reason == "A good fit for the prompt.")
        #expect(workspace.destination(for: .init(preview: Self.row("bogus-id", title: "Made Up Film"), reason: "")) == nil)
        #expect(await prompts.values == ["Something uplifting"])
        #expect(await catalog.requests.sorted() == ["Amelie", "Amelie", "Made Up Film", "Made Up Film"])
    }

    @Test func lateCancelledRecommendationCannotLoadCatalogOrReplaceNewResults() async throws {
        let catalog = Catalog()
        let arriving = LatePrompt()
        let current = Self.row("movie-tmdb-101", title: "Moon", year: 2009)
        await catalog.load(["Moon": [current]])
        let workspace = SearchAssistantWorkspace(catalog: catalog) { prompt in
            if prompt == "Held" { await arriving.wait() }
            return [Self.suggestion(prompt == "Held" ? "Outdated" : "Moon", year: prompt == "Held" ? nil : 2009)]
        }
        defer { Task { await arriving.release() } }
        workspace.submit("Held")
        try await waitUntil { await arriving.entered }
        workspace.cancel()
        #expect(workspace.state == .ready)
        workspace.submit("Fresh")
        try await waitUntil { !workspace.isWorking }
        await arriving.release()
        try await waitUntil { await arriving.finished }
        guard case .results(let picks) = workspace.state else { Issue.record("Fresh result was replaced"); return }
        #expect(picks.map(\.preview) == [current])
        #expect(await catalog.requests == ["Moon"])
    }

    @Test func aMissingProviderIsDifferentFromAnEmptyResponseOrFailure() async throws {
        let catalog = Catalog()
        let workspace = SearchAssistantWorkspace(catalog: catalog) { prompt in
            switch prompt {
            case "Unconfigured": throw AIError.noProviderConfigured
            case "Unread": throw AIError.providerChoiceUnreadable
            case "Failed": throw URLError(.networkConnectionLost)
            default: return []
            }
        }
        for (prompt, state) in [("Unconfigured", SearchAssistantWorkspace.State.needsProvider),
                                ("Unread", .providerUnread), ("Failed", .failed), ("Empty", .noSuggestions)] {
            workspace.submit(prompt)
            try await waitUntil { !workspace.isWorking }
            #expect(workspace.state == state)
        }
        #expect(await catalog.requests.isEmpty)
    }

    @Test func limitsCatalogWorkAndKeepsRecommendationOrder() async {
        let catalog = Catalog()
        let titles = (1...12).map { "Title \($0)" }
        await catalog.load(Dictionary(uniqueKeysWithValues: titles.enumerated().map {
            ($0.element, [Self.row("catalog-\($0.offset)", title: $0.element, year: 2020)])
        }))
        let picks = await SearchAssistantCatalog.resolve(titles.map { Self.suggestion($0, year: 2020) }, using: catalog)
        #expect(picks.map(\.preview.title) == Array(titles.prefix(8)))
        #expect(await catalog.requests.count == 8)
    }

    @Test func rendersPromptAndVerifiedResultAtStandardAndLargestText() throws {
        let pick = SearchAssistantPick(preview: Self.row("movie-tmdb-22", title: "Amélie", year: 2001),
            reason: "A warm, playful story about finding connection in ordinary moments.")
        var actions = 0
        let sizes: [(String, CGFloat, DynamicTypeSize)] = [("wide", 720, .large), ("large-text", 400, .accessibility5)]
        for (name, width, size) in sizes {
            let content = VStack(spacing: 20) {
                SearchAssistantPromptCard(prompt: .constant("A film about finding connection"), working: false,
                    examples: ["Cozy mysteries for a rainy night"], onRecommend: { actions += 1 }, onCancel: { actions += 1 })
                SearchAssistantResultCard(pick: pick, onDetails: { actions += 1 })
            }
            let renderer = ImageRenderer(content: content.padding(12).frame(width: width)
                .background(Color(red: 0.10, green: 0.13, blue: 0.18)).environment(\.colorScheme, .dark)
                .environment(\.dynamicTypeSize, size))
            renderer.scale = 2
            let image = try #require(renderer.cgImage)
            #expect(image.width == Int(width * 2) && image.height > 300)
            #if canImport(UIKit)
            if let directory = ProcessInfo.processInfo.environment["VPSTUDIO_QUIET_ASSISTANT_OUTPUT"] {
                let folder = URL(fileURLWithPath: directory, isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try #require(UIImage(cgImage: image).pngData()).write(to: folder.appending(path: name + ".png"))
            }
            #endif
        }
        #expect(actions == 0)
    }

    private nonisolated static func row(_ id: String, type: MediaType = .movie, title: String, year: Int? = nil) -> MediaPreview {
        .init(id: id, type: type, title: title, year: year)
    }

    private nonisolated static func suggestion(_ title: String, year: Int?) -> AIMovieRecommendation {
        .init(title: title, year: year, type: .movie, reason: "A good fit for the prompt.", imdbId: "tt9999999", tmdbId: 999)
    }

    private func waitUntil(_ condition: () async -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < end {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(await condition())
    }

    private actor PromptRecorder {
        private(set) var values: [String] = []
        func record(_ value: String) { values.append(value) }
    }

    private actor LatePrompt {
        private var waiter: CheckedContinuation<Void, Never>?
        private var released = false
        private(set) var entered = false
        private(set) var finished = false
        func wait() async {
            entered = true
            if !released { await withCheckedContinuation { waiter = $0 } }
            finished = true
        }
        func release() { released = true; waiter?.resume(); waiter = nil }
    }

    private actor Catalog: MetadataProvider {
        private var storage: [String: [MediaPreview]] = [:]
        private(set) var requests: [String] = []
        func load(_ rows: [String: [MediaPreview]]) { storage = rows }
        func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
            requests.append(query)
            let matches = storage[query] ?? []
            return .init(items: matches, page: 1, totalPages: 1, totalResults: matches.count)
        }
        func getDetail(id: String, type: MediaType) async throws -> MediaItem { throw URLError(.resourceUnavailable) }
        func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult { empty(page) }
        func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult { empty(page) }
        func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult { empty(filters.page) }
        func getGenres(type: MediaType) async throws -> [Genre] { [] }
        func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds { .init(imdbId: nil, tvdbId: nil) }
        private func empty(_ page: Int) -> MetadataSearchResult { .init(items: [], page: page, totalPages: 1, totalResults: 0) }
    }
}
