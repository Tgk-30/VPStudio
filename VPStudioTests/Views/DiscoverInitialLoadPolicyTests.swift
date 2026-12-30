import Foundation
import Observation
import SwiftUI
import Testing
@testable import VPStudio

@Suite("Discover Initial Load Policy")
struct DiscoverInitialLoadPolicyTests {
    @Test
    func startsOnlyWhenInitialLoadHasNotCompleted() {
        #expect(DiscoverInitialLoadPolicy.shouldStart(hasPerformedInitialLoad: false))
        #expect(!DiscoverInitialLoadPolicy.shouldStart(hasPerformedInitialLoad: true))
    }

    @Test
    func marksCompletedOnlyWhenTaskWasNotCancelled() {
        #expect(DiscoverInitialLoadPolicy.shouldMarkCompleted(isCancelled: false))
        #expect(!DiscoverInitialLoadPolicy.shouldMarkCompleted(isCancelled: true))
    }

    #if os(visionOS)
    /// Leaving Home while its first load is still running stops that load, and it does not count
    /// as done: coming back runs it again. Once one has finished, coming back does not start over.
    @MainActor
    @Test(.timeLimit(.minutes(1)))
    func aFirstLoadStoppedByLeavingHomeRunsAgainOnTheWayBack() async throws {
        let database = try DatabaseManager(inMemoryNamed: "first-load-\(UUID().uuidString)")
        try await database.migrate()
        let state = IsolatedAppState.make(database: database)
        try await state.settingsManager.setString(key: SettingsKeys.tmdbApiKey, value: "fixture-not-a-key")
        let shelf = HeldShelf(), catalogue = CountedCatalogue()
        let model = DiscoverViewModel(database: database, metadataConfigurationServiceFactory: { _ in catalogue },
                                      continueWatchingRowsLoader: { _ in try await shelf.rows() },
                                      metadataSession: NoNetworkHarness.session())
        let front = HomeInFront()
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            HomePage(model: model, front: front)
                .environment(state)
                .environment(\.secureArtworkRequestPool, NoNetworkHarness.artworkPool())
                .environment(\.artworkDemandSuspended, true),
            width: 1_280, height: 900)
        defer { host.close() }

        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(8)) { shelf.started >= 1 }, "Home never began loading")
        #expect(!model.hasCompletedInitialLoad)
        front.isInFront = false
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(8)) { shelf.stopped >= 1 && !model.hasPerformedInitialLoad },
                     "the stopped load was counted as done")
        #expect(!model.hasCompletedInitialLoad)

        let before = shelf.started
        shelf.open()
        front.isInFront = true
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(8)) { model.hasCompletedInitialLoad }, "the load never ran again")
        #expect(shelf.started > before)

        // Coming back reads the local shelf again and nothing from the catalogue.
        let generation = model.initialLoadRetryGeneration, loads = catalogue.loads, reads = shelf.started
        #expect(loads > 0)
        front.isInFront = false
        _ = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .milliseconds(300)) { false }
        front.isInFront = true
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(8)) { shelf.started > reads }, "the return did nothing")
        _ = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .milliseconds(500)) { false }
        #expect(catalogue.loads == loads, "Home loaded a second time")
        #expect(model.hasCompletedInitialLoad && model.initialLoadRetryGeneration == generation)
    }

    /// Continue Watching rows that arrive only once the test lets them.
    private final class HeldShelf: @unchecked Sendable {
        private let lock = NSLock()
        private var isOpen = false, starts = 0, stops = 0
        var started: Int { lock.withLock { starts } }
        var stopped: Int { lock.withLock { stops } }
        func open() { lock.withLock { isOpen = true } }
        func rows() async throws -> [DiscoverContinueWatchingRow] {
            lock.withLock { starts += 1 }
            do { while !lock.withLock({ isOpen }) { try await Task.sleep(for: .milliseconds(10)) } } catch {
                lock.withLock { stops += 1 }
                throw error
            }
            return []
        }
    }

    /// Every full load of Home asks for what is trending.
    private final class CountedCatalogue: MetadataProvider, @unchecked Sendable {
        private let lock = NSLock()
        private var trending = 0
        var loads: Int { lock.withLock { trending } }
        var capabilities: MetadataProviderCapabilities {
            var result = MetadataProviderCapabilities.conservative
            result.discoverySemantics = .live
            return result
        }
        private static func page(_ type: MediaType) -> MetadataSearchResult {
            MetadataSearchResult(items: [MediaPreview(id: "\(type.rawValue)-tmdb-8301", type: type, title: "First Load", year: 2025, tmdbId: 8_301)],
                                 page: 1, totalPages: 1, totalResults: 1)
        }
        func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult {
            lock.withLock { trending += 1 }
            return Self.page(type)
        }
        func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult { Self.page(.movie) }
        func search(query: String, type: MediaType?, page: Int, year: Int?, language: String?) async throws
            -> MetadataSearchResult { Self.page(.movie) }
        func getDetail(id: String, type: MediaType) async throws -> MediaItem { MediaItem(id: id, type: type, title: id) }
        func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult { Self.page(type) }
        func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult { Self.page(type) }
        func searchPersonCredits(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult { Self.page(.movie) }
        func getGenres(type: MediaType) async throws -> [Genre] { [] }
        func getSeasons(tmdbId: Int) async throws -> [Season] { [] }
        func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] { [] }
        func getSeasons(id: String, type: MediaType) async throws -> [Season] { [] }
        func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] { [] }
        func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds { ExternalIds(imdbId: nil, tvdbId: nil) }
    }

    @MainActor @Observable
    final class HomeInFront { var isInFront = true }

    private struct HomePage: View {
        let model: DiscoverViewModel
        let front: HomeInFront
        var body: some View {
            NavigationStack { DiscoverView(viewModel: model) }
                .environment(\.browserHomeIsInFront, front.isInFront)
        }
    }
    #endif

    @Test
    func setupSurfaceKeepsActionsFocusedWithoutFakePreviewTiles() throws {
        let source = try Self.discoverViewSource()

        #expect(source.contains("if presentation.isSetupError"))
        #expect(!source.contains(#"text: "Go to Library""#))
        #expect(!source.contains(#"text: "Open Downloads""#))
        #expect(!source.contains("DiscoverLockedPreviewTile"))
        #expect(!source.contains("discoverSuppressedSetupBackdrop"))
        #expect(source.contains(#"Button("Watch Downloads", systemImage: "play.rectangle", action: watchDownloads)"#))
        #expect(source.contains("appState.downloadsBrowseWorkspace.selectedTab = .watch\n        appState.selectedTab = .downloads"))
        let shelf = try #require(source.range(of: "case .continueWatching:\n            VStack(alignment: .leading, spacing: 28) {\n                continueWatchingShelf"))
        let localNotice = try #require(source.range(of: "if noticePlacement == .afterContinueWatching",
            range: shelf.upperBound..<source.endIndex))
        #expect(shelf.lowerBound < localNotice.lowerBound)
    }

    @Test
    func catalogSetupOpensMetadataWithoutLeavingHomeOrDismissingTheNotice() throws {
        let source = try Self.discoverViewSource()
        let start = try #require(source.range(of: "if presentation.isSetupError {\n            VPCard"))
        let end = try #require(source.range(of: "private func catalogFailurePanel", range: start.upperBound..<source.endIndex))
        let setup = source[start.lowerBound..<end.lowerBound]
        #expect(setup.contains(#"Button("Connect Catalog", systemImage: "link", action: openMetadataSettings)"#))
        #expect(setup.contains("watchDownloadsButton"))
        #expect(!setup.contains("viewModel.error = nil"))
        let action = try #require(source.range(of: "private func openMetadataSettings()"))
        let after = try #require(source.range(of: "private func watchDownloads()", range: action.upperBound..<source.endIndex))
        let route = source[action.lowerBound..<after.lowerBound]
        #expect(route.contains("viewModel.error?.requiresMetadataSetupAction == true"))
        #expect(route.contains("isShowingMetadataSettings = true"))
        #expect(route.contains("isShowingMetadataSettings = false"))
        #expect(!route.contains("viewModel.error = nil"))
        #expect(!route.contains("selectedTab = ."))
        #expect(source.contains(#"MetadataSettingsSheet(doneAccessibilityID: "discover.metadataSettings.done", onDone: closeMetadataSettings)"#))
        #expect(source.contains("publisher(for: .metadataApiKeyDidChange)"))
    }

    private static func discoverViewSource() throws -> String {
        let testFile = TestSourceTree.url(#filePath)
        let projectRoot = testFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let sourceURL = projectRoot.appendingPathComponent(
            "VPStudio/Views/Windows/Discover/DiscoverView.swift"
        )
        return try String(contentsOf: sourceURL, encoding: .utf8)
    }
}

@Suite("Discover Error Presentation Policy")
struct DiscoverErrorPresentationPolicyTests {
    @Test
    func setupRequiredErrorUsesSetupCopyAndActions() {
        let presentation = DiscoverErrorPresentationPolicy.presentation(
            for: .metadataSetupRequired(feature: "Discover")
        )

        #expect(presentation.isSetupError)
        #expect(presentation.artworkName == "genre-art-new")
        #expect(presentation.tagText == "Setup needed")
        #expect(presentation.tagSymbol == "sparkles")
        #expect(presentation.headline == MetadataSetupCopy.title)
        #expect(presentation.message == DiscoverErrorPresentationPolicy.setupInlineMessage)
        #expect(presentation.retryTitle == "Retry Later")
        #expect(DiscoverErrorActionPolicy.retryBehavior(isSetupError: presentation.isSetupError) == .dismissOnly)
    }

    @Test
    func regularErrorUsesDescriptionAndRecoverySuggestion() {
        let presentation = DiscoverErrorPresentationPolicy.presentation(
            for: .network(.offline)
        )

        #expect(presentation.isSetupError == false)
        #expect(presentation.artworkName == "genre-art-deep")
        #expect(presentation.tagText == "Home needs attention")
        #expect(presentation.tagSymbol == "arrow.clockwise")
        #expect(presentation.headline == "No internet connection.")
        #expect(presentation.message == "Check your connection and retry.")
        #expect(presentation.retryTitle == "Retry")
        #expect(DiscoverErrorActionPolicy.retryBehavior(isSetupError: presentation.isSetupError) == .refreshAndDismiss)
    }

    @Test
    func unknownErrorUsesFallbackRecoveryMessage() {
        let presentation = DiscoverErrorPresentationPolicy.presentation(
            for: .unknown("Catalog unavailable")
        )

        #expect(presentation.isSetupError == false)
        #expect(presentation.headline == "Catalog unavailable")
        #expect(presentation.message == "Try again. If the issue continues, review app configuration.")
        #expect(presentation.retryTitle == "Retry")
    }
}
