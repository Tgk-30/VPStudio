import SwiftUI
import Testing
import UIKit
@testable import VPStudio

/// Regression for the endless-scroll bug: episode progress bars inside
/// horizontal rails nested in the page's vertical scroll view once caused a
/// layout feedback loop, so the page kept moving with nobody touching it.
/// With nothing happening, the scroll position and content size must settle.
@MainActor
@Suite("Episode rail layout stability", .serialized)
struct EpisodeRailLayoutStabilityTests {
    private func episode(_ number: Int) -> Episode {
        Episode(id: "stable-s1e\(number)", mediaId: "stable-series", seasonNumber: 1, episodeNumber: number,
                title: "Episode \(number)", overview: "Overview \(number)", airDate: "2024-01-0\(min(number, 9))",
                stillPath: nil, runtime: 45)
    }

    private func progress(_ episode: Episode, _ fraction: Double) -> WatchHistory {
        WatchHistory(id: "stable-\(episode.id)", mediaId: episode.mediaId, episodeId: episode.id, title: episode.displayTitle,
                     progress: 3_600 * fraction, duration: 3_600, watchedAt: Date(timeIntervalSince1970: 100),
                     isCompleted: fraction >= 1)
    }

    private func scrollViews(_ view: UIView) -> [UIScrollView] {
        ((view as? UIScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrollViews)
    }

    @Test func nestedRailsWithProgressBarsComeToRest() async throws {
        let episodes = (1...10).map(episode)
        let page = ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 24) {
                ForEach(0..<2, id: \.self) { _ in
                    ScrollView(.horizontal) {
                        HStack(spacing: 16) {
                            ForEach(Array(episodes.enumerated()), id: \.element.id) { index, item in
                                EpisodeCardView(episode: item, watchState: progress(item, Double(index % 4) / 4 + 0.1),
                                                isSelected: index == 0, onSelect: {}, onToggleWatched: {})
                            }
                        }
                    }
                }
            }
        }
        let host = SwiftUIViewDiagnosticHost.LiveHost(page, width: 900, height: 600)
        defer { host.close() }
        try? await Task.sleep(for: .milliseconds(600))
        let scrolls = scrollViews(host.rootView)
        #expect(scrolls.count >= 3, "expected the page and two rails, found \(scrolls.count)")

        func snapshot() -> [CGFloat] {
            scrolls.flatMap { [$0.contentOffset.x, $0.contentOffset.y, $0.contentSize.width, $0.contentSize.height] }
        }
        let settled = snapshot()
        for _ in 0..<10 {
            try? await Task.sleep(for: .milliseconds(100))
            #expect(snapshot() == settled, "layout kept changing with no input")
        }
    }

    @Test func theSeriesPageWithPartWatchedEpisodesComesToRest() async throws {
        let database = try DatabaseManager(inMemoryNamed: "series-stability-\(UUID().uuidString)")
        try await database.migrate()
        let state = AppState(database: database, secretStore: TestSecretStore(), testHooks: .init())
        try await state.settingsManager.setString(key: SettingsKeys.omdbApiKey, value: "qa-fixture-not-a-key")
        let episodes = (1...12).map { number in
            Episode(id: "series-stable-\(number)", mediaId: "tt-series-stable", seasonNumber: 1, episodeNumber: number,
                    title: "Episode \(number)", overview: "Overview", airDate: "2024-01-01", stillPath: nil, runtime: 45)
        }
        for (index, item) in episodes.enumerated() where index % 3 == 0 {
            try await database.saveWatchHistory(progress(item, 0.2 + Double(index % 4) * 0.2))
        }
        let metadata = StubMetadataProvider()
        await metadata.setDetailResult(MediaItem(id: "tt-series-stable", type: .series, title: "Stable Series", tmdbId: 9_191))
        await metadata.setSeasonsResult([Season(id: 1, seasonNumber: 1, name: "Season 1", episodeCount: 12)])
        await metadata.setEpisodesResult(episodes)
        let viewModel = DetailViewModel(appState: state, metadataProviderFactory: { _ in metadata },
                                        indexerManager: StubIndexerManager(), debridManager: StubDebridManager(),
                                        downloadManager: StubDownloadManager())
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            DetailView(preview: MediaPreview(id: "tt-series-stable", type: .series, title: "Stable Series", tmdbId: 9_191),
                       initialAction: .none, initialViewModel: viewModel)
        }.environment(state), width: 980, height: 820)
        defer { host.close() }
        for _ in 0..<50 where viewModel.episodes.count < 12 { try? await Task.sleep(for: .milliseconds(100)) }
        #expect(viewModel.episodes.count == 12)
        try? await Task.sleep(for: .milliseconds(800))
        let scrolls = scrollViews(host.rootView)
        #expect(!scrolls.isEmpty)
        func snapshot() -> [CGFloat] {
            scrolls.flatMap { [$0.contentOffset.x, $0.contentOffset.y, $0.contentSize.width, $0.contentSize.height] }
        }
        let settled = snapshot()
        for _ in 0..<15 {
            try? await Task.sleep(for: .milliseconds(100))
            #expect(snapshot() == settled, "the series page kept moving with no input")
        }
    }
}
