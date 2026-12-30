import SwiftUI
import Testing
@testable import VPStudio

/// What the shared loading, error, empty and recommendation views actually
/// present, read the way VoiceOver reads them.
@MainActor
@Suite("Shared state views behaviour", .serialized)
struct StateViewBehaviourTests {
    private func recommendation() -> AIMovieRecommendation {
        AIMovieRecommendation(title: "The Matrix", year: 1999, type: .movie, reason: "Mind-bending action",
                              tmdbId: 603, score: 0.9)
    }

    @Test func recommendationCardShowsItsTitleAndReason() {
        let text = SwiftUIViewDiagnosticHost.accessibleText(
            AIRecommendationCard(recommendation: recommendation(), onDetails: {}, onPlay: {}).frame(width: 420))
        #expect(text.contains { $0.contains("The Matrix") }, "\(text)")
        #expect(text.contains { $0.contains("Mind-bending action") }, "\(text)")
    }

    @Test func recommendationPlayAndDetailsAreSeparateActions() async {
        var details = 0, play = 0
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            AIRecommendationCard(recommendation: recommendation(), onDetails: { details += 1 }, onPlay: { play += 1 })
                .frame(width: 420), width: 500, height: 600)
        defer { host.close() }
        await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains { $0.hasPrefix("Play") } }
        let labels = host.accessibleText()
        let playLabel = labels.first { $0.hasPrefix("Play") }
        let detailsLabel = labels.first { $0.hasPrefix("Details") || $0.contains("details") && !$0.hasPrefix("Play") }
        #expect(playLabel != nil && detailsLabel != nil, "\(labels)")
        if let playLabel { host.activate(playLabel) }
        await SwiftUIViewDiagnosticHost.waitUntil { play + details > 0 }
        #expect(play == 1 && details == 0, "play \(play) details \(details)")
        if let detailsLabel { host.activate(detailsLabel) }
        await SwiftUIViewDiagnosticHost.waitUntil { play + details > 1 }
        #expect(play == 1 && details == 1, "play \(play) details \(details)")
    }

    @Test func loadingOverlayShowsItsTitleAndMessage() {
        let text = SwiftUIViewDiagnosticHost.accessibleText(LoadingOverlay(title: "Loading sources", message: "Checking cache"))
        #expect(text.contains { $0.contains("Loading sources") }, "\(text)")
        #expect(text.contains { $0.contains("Checking cache") }, "\(text)")
    }

    @Test func inlineErrorShowsTheDescriptionAndWhatToDo() {
        let error = AppError.unknown("The catalog is unavailable.")
        let text = SwiftUIViewDiagnosticHost.accessibleText(AppErrorInlineView(error: error).frame(width: 500))
        #expect(text.contains { $0.contains("The catalog is unavailable.") }, "\(text)")
        #expect(text.contains { $0.contains(error.recoverySuggestion ?? "-") }, "\(text)")
    }

    @Test func exploreErrorOffersRetry() async {
        var retried = 0
        let host = SwiftUIViewDiagnosticHost.LiveHost(ExploreErrorView(error: .unknown("Offline"), onRetry: { retried += 1 }))
        defer { host.close() }
        await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains { $0.contains("Offline") } }
        let text = host.accessibleText()
        #expect(text.contains { $0.contains("Offline") }, "\(text)")
        let retry = text.first { $0.hasPrefix("Retry") || $0.hasPrefix("Try Again") }
        #expect(retry != nil, "\(text)")
        if let retry { host.activate(retry) }
        await SwiftUIViewDiagnosticHost.waitUntil { retried > 0 }
        #expect(retried == 1)
    }

    @Test func emptySearchWithASuggestionOffersTheCorrectedTitle() async {
        var searched: String?
        let host = SwiftUIViewDiagnosticHost.LiveHost(ExploreEmptyView(query: "Dnue", suggestedSearch: "Dune",
                                                                       onSearchSuggestion: { searched = $0 }))
        defer { host.close() }
        await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains { $0.contains("Did you mean?") } }
        let text = host.accessibleText()
        // The card reads "Did you mean?, Dune"; its action is a button of its own.
        #expect(text.contains { $0.contains("Did you mean?") && $0.contains("Dune") }, "\(text)")
        #expect(host.activate("Search Corrected Title"), "\(text)")
        await SwiftUIViewDiagnosticHost.waitUntil { searched != nil }
        #expect(searched == "Dune")
    }

    @Test func emptySearchWithoutASuggestionNamesTheQuery() {
        let text = SwiftUIViewDiagnosticHost.accessibleText(ExploreEmptyView(query: "Dnue"))
        #expect(text.contains { $0.contains("Nothing matched") && $0.contains("Dnue") }, "\(text)")
    }
}
