import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@Suite("Selected episode action placement")
struct DetailEpisodeGuidePlacementTests {
    private let mediaID = "series-omdb-tt9988001"

    @Test func longUnfilteredSeasonKeepsItsSelectedActionAboveInventory() throws {
        let season = episodes
        let selected = try #require(season.last)
        let playback = playback(for: selected)
        for text in [nil, "", "  "] as [String?] {
            let guide = DetailEpisodeGuideProjection(text: text, season: 2, seasons: [], episodes: season)
            #expect(guide.actionPlacement == .guideHeader)
            #expect(guide.episodes.first?.episodeNumber == 1 && guide.episodes.count == 48)
            #expect(guide.actionEpisode(selected: selected, playback: playback, isLoading: false) == selected)
            #expect(!guide.showsRowActions(for: selected, selected: selected, directlySelectedID: nil))
            #expect(guide.showsRowActions(for: selected, selected: selected, directlySelectedID: selected.id))
            let first = try #require(guide.episodes.first)
            #expect(!guide.showsRowActions(for: first, selected: selected, directlySelectedID: first.id))
        }
    }

    @Test func filteringKeepsTheActionWithTheExactResultOnly() throws {
        let season = episodes
        let selected = try #require(season.last)
        let exact = DetailEpisodeGuideProjection(text: "S02E48", season: 2, seasons: [], episodes: season)
        #expect(exact.actionPlacement == .matchingRow && exact.episodes == [selected])
        #expect(exact.actionEpisode(selected: selected, playback: playback(for: selected), isLoading: false) == selected)
        #expect(exact.showsRowActions(for: selected, selected: selected, directlySelectedID: nil))
        let other = DetailEpisodeGuideProjection(text: "S02E01", season: 2, seasons: [], episodes: season)
        #expect(other.actionPlacement == .matchingRow && other.episodes.count == 1)
        #expect(other.actionEpisode(selected: selected, playback: playback(for: selected), isLoading: false) == nil)
        let different = try #require(other.episodes.first)
        #expect(!other.showsRowActions(for: different, selected: nil, directlySelectedID: different.id))
    }

    @Test func loadingAndObsoleteSelectionsDoNotOfferAnAction() throws {
        let season = episodes
        let first = try #require(season.first)
        let last = try #require(season.last)
        let guide = DetailEpisodeGuideProjection(text: nil, season: 2, seasons: [], episodes: season)
        #expect(guide.actionEpisode(selected: last, playback: playback(for: last), isLoading: true) == nil)
        #expect(guide.actionEpisode(selected: last, playback: playback(for: first), isLoading: false) == nil)
        var foreign = last
        foreign.mediaId = "another-series"
        #expect(guide.actionEpisode(selected: foreign, playback: playback(for: last), isLoading: false) == nil)
    }

    @Test @MainActor func hideWatchedKeepsTheSelectedEpisodeAndANewerRewatch() async throws {
        let season = Array(episodes.prefix(4))
        let item = MediaItem(id: mediaID, type: .series, title: "Fixture Series")
        let db = try DatabaseManager(inMemoryNamed: "guide-watch-filter-\(UUID())")
        try await db.migrate()
        try await db.saveMediaItem(item)
        try await db.saveEpisodes(season)
        for episode in season.prefix(3) {
            try await db.saveWatchHistory(.init(id: "completed-\(episode.id)", mediaId: item.id,
                episodeId: episode.id, title: item.title, progress: 200, duration: 200,
                watchedAt: Date(timeIntervalSince1970: 10), isCompleted: true), catalogEpisode: episode)
        }
        let rewatch = season[2]
        try await db.saveWatchHistory(.init(id: "rewatch", mediaId: item.id, episodeId: rewatch.id,
            title: item.title, progress: 42, duration: 200, watchedAt: Date(timeIntervalSince1970: 20),
            isCompleted: false), catalogEpisode: rewatch)
        let history = try await db.fetchWatchHistory()
        let secrets = TestSecretStore()
        let app = AppState(database: db, secretStore: secrets,
                           settingsManager: SettingsManager(database: db, secretStore: secrets))
        let vm = DetailViewModel(appState: app)
        vm.mediaItem = item
        vm.selectedSeason = 2
        vm.episodes = season
        // Refreshed display metadata does not change which exact episode is selected.
        var selected = season[0]
        selected.title = "Earlier metadata"
        vm.selectedEpisode = selected
        #expect(!vm.canFilterCompletedGuideEpisodes)
        #expect(vm.episodeGuideProjection(findText: nil, hidingWatched: true).episodes == season)
        #expect(await vm.loadEpisodeWatchStates())
        #expect(vm.canFilterCompletedGuideEpisodes)
        let filtered = vm.episodeGuideProjection(findText: nil, hidingWatched: true)
        #expect(filtered.episodes == [season[0], rewatch, season[3]])
        #expect(filtered.hiddenWatchedCount == 1)
        #expect(filtered.actionEpisode(selected: selected, playback: playback(for: selected), isLoading: false) == season[0])
        let searched = vm.episodeGuideProjection(findText: "S02E02", hidingWatched: true)
        #expect(searched.episodes.isEmpty && searched.hiddenWatchedCount == 1)
        #expect(searched.displayedEpisode(matching: season[1]) == nil)
        #expect(vm.episodeGuideProjection(findText: "S02E02", hidingWatched: false).episodes == [season[1]])
        let absent = vm.episodeGuideProjection(findText: "S02E98", hidingWatched: true)
        #expect(absent.episodes.isEmpty && absent.hiddenWatchedCount == 0)
        vm.selectedSeason = 3
        vm.selectedSeason = 2
        #expect(!vm.canFilterCompletedGuideEpisodes)
        #expect(vm.episodeGuideProjection(findText: nil, hidingWatched: true).episodes == season)
        #expect(vm.selectedEpisode == selected && app.activePlayerSession == nil)
        #expect(try await db.fetchWatchHistory() == history)
    }

    #if os(visionOS)
    @Test(arguments: [false, true])
    @MainActor func guideFilterAndRecoveryFitAtBothTextSizes(largest: Bool) throws {
        let width: CGFloat = largest ? 410 : 690
        let guide = DetailEpisodeGuideProjection(text: "S02E02", season: 2, seasons: [],
            episodes: episodes, keepingSelected: nil, hidesEpisode: { _ in true })
        var changes = 0
        let view = VStack(alignment: .leading, spacing: VPSpace.normal) {
            DetailEpisodeGuideTools(findText: .constant(nil), seasonName: "Season 2",
                guide: guide, isLoading: false, isOpening: false, onShowSeason: { _ in },
                isHidingWatched: true, onToggleWatched: { changes += 1 })
            DetailEpisodeWatchFilterStatus(hiddenCount: 4, visibleCount: 2, isFinding: false,
                onShowWatched: { changes += 1 })
            DetailEpisodeWatchFilterStatus(hiddenCount: guide.hiddenWatchedCount, visibleCount: guide.episodes.count,
                isFinding: true, onShowWatched: { changes += 1 })
        }
        .padding(24).frame(width: width, alignment: .leading)
        .background(VPColor.abyss)
        .environment(\.colorScheme, .dark)
        .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.uiImage)
        #expect(image.size.width == width && image.size.height > 180 && changes == 0)
        if let out = ProcessInfo.processInfo.environment["VPSTUDIO_EPISODE_WATCH_FILTER_RENDER"] {
            try #require(image.pngData()).write(to: URL(fileURLWithPath: out)
                .appendingPathComponent(largest ? "watch-filter-largest.png" : "watch-filter-standard.png"))
        }
    }
    #endif

    private var episodes: [Episode] {
        (1...48).map { number in
            Episode(id: "episode-s2e\(number)", mediaId: mediaID, seasonNumber: 2,
                    episodeNumber: number, title: "Episode \(number)")
        }
    }

    private func playback(for episode: Episode) -> DetailPrimaryPlaybackIdentity {
        .init(mediaID: mediaID, type: .series, episodeID: episode.id,
              checkpointID: "saved", checkpointDate: nil, revision: 1)
    }
}
