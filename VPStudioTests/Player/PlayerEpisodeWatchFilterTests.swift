import Foundation
import Testing
#if os(visionOS)
import SwiftUI
import UIKit
#endif
@testable import VPStudio

private actor WatchedFilterReadGate {
    private var continuation: CheckedContinuation<Void, Never>?
    var isHeld: Bool { continuation != nil }

    func hold() async { await withCheckedContinuation { continuation = $0 } }
    func release() {
        let current = continuation
        continuation = nil
        current?.resume()
    }
}

@MainActor
@Suite("Watched filter in the episode guide")
struct PlayerEpisodeWatchFilterTests {
    private static let mediaID = "series-tmdb-44001"

    private func episode(_ number: Int, season: Int = 2) -> Episode {
        .init(id: "show-s\(season)e\(number)", mediaId: Self.mediaID, seasonNumber: season,
              episodeNumber: number, title: "Episode \(number)")
    }

    private func checkpoint(_ episode: Episode, completed: Bool) -> WatchHistory {
        .init(id: "played-\(episode.id)", mediaId: episode.mediaId, episodeId: episode.id,
              title: "Guide fixture", progress: completed ? 240 : 83, duration: 240,
              watchedAt: .now, isCompleted: completed)
    }

    private func model(_ episodes: [Episode], playing: Episode? = nil,
                       loadHistory: @escaping ([Episode]) async throws -> [String: WatchHistory]) -> PlayerEpisodeBrowserModel {
        let seasons = Set(episodes.map(\.seasonNumber)).sorted().map { season in
            Season(id: season, seasonNumber: season, name: "Season \(season)",
                   episodeCount: episodes.lazy.filter { $0.seasonNumber == season }.count)
        }
        return .init(preferredSeason: 2, currentEpisodeID: playing?.id,
            makeCatalog: { PlayerEpisodeCatalog(episodes: { season in
                episodes.filter { $0.seasonNumber == season }
            }, seasons: { seasons }) }, loadHistory: loadHistory)
    }

    @Test func realHistoryHidesCompletedButKeepsCurrentAndInProgress() async throws {
        let playing = episode(4), completed = episode(3), resumed = episode(5), new = episode(6)
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        for (episode, finished) in [(playing, true), (completed, true), (resumed, false)] {
            try await db.saveWatchHistory(checkpoint(episode, completed: finished), catalogEpisode: episode)
        }
        let guide = model([new, playing, completed, resumed], playing: playing) { season in
            try await db.fetchEpisodePlaybackStates(mediaId: Self.mediaID,
                episodeIDs: season.map(\.id), catalogEpisodes: season)
        }
        await guide.load()
        #expect(guide.canFilterWatchedEpisodes)
        #expect(guide.watchStates[resumed.id]?.progress == 83)
        let filtered = guide.catalogMatches(.all, hidingWatched: true)
        #expect(filtered.episodes == [playing, resumed, new])
        #expect(filtered.hiddenWatchedCount == 1)
        #expect(!filtered.hasOnlyHiddenWatchedMatches)

        let exactSearch = PlayerEpisodeFindQuery("2x03")
        let hidden = guide.catalogMatches(exactSearch, hidingWatched: true)
        #expect(hidden.episodes.isEmpty && hidden.hiddenWatchedCount == 1)
        #expect(hidden.hasOnlyHiddenWatchedMatches)
        #expect(guide.catalogMatches(exactSearch, hidingWatched: false).episodes == [completed])
        let different = guide.catalogMatches(.init("2x09"), hidingWatched: true)
        #expect(different.episodes.isEmpty && different.hiddenWatchedCount == 0)
        #expect(!different.hasOnlyHiddenWatchedMatches)
    }

    @Test func retainedSeasonCheckDoesNotFlashCompletedRowsAndStillRechecksHistory() async throws {
        let completed = episode(1), upcoming = episode(2)
        let gate = WatchedFilterReadGate()
        let finished = checkpoint(completed, completed: true)
        var historyReads = 0
        let guide = model([completed, upcoming]) { _ in
            historyReads += 1
            if historyReads == 2 {
                await gate.hold()
                throw URLError(.timedOut)
            }
            return historyReads == 1 ? [completed.id: finished] : [:]
        }
        await guide.load()
        #expect(guide.catalogMatches(.all, hidingWatched: true).episodes == [upcoming])
        let checking = Task { await guide.retryEpisodes() }
        for _ in 0..<100 where !(await gate.isHeld) { try await Task.sleep(for: .milliseconds(5)) }
        let isHeld = await gate.isHeld
        guard isHeld else {
            checking.cancel()
            Issue.record("The expected history read was not reached")
            return
        }
        #expect(guide.historyAvailability == .checking)
        #expect(guide.catalogMatches(.all, hidingWatched: true).episodes == [upcoming])
        await gate.release()
        await checking.value
        #expect(guide.historyAvailability == .unavailable)
        #expect(guide.catalogMatches(.all, hidingWatched: true).episodes == [upcoming])
        await guide.retryHistory()
        #expect(guide.historyAvailability == .confirmed)
        #expect(guide.catalogMatches(.all, hidingWatched: true).episodes == [completed, upcoming])
        #expect(historyReads == 3)
    }

    @Test func unknownNewSeasonAndGuestNeverUseAnotherSeasonsWatchedState() async {
        let watched = episode(1), other = episode(1, season: 3)
        let finished = checkpoint(watched, completed: true)
        let guide = model([watched, other]) { rows in
            if rows.contains(other) { throw URLError(.timedOut) }
            return [watched.id: finished]
        }
        await guide.load()
        let allWatched = guide.catalogMatches(.all, hidingWatched: true)
        #expect(allWatched.episodes.isEmpty && allWatched.hiddenWatchedCount == 1)
        await guide.selectSeason(3)
        #expect(!guide.canFilterWatchedEpisodes && guide.historyAvailability == .unavailable)
        #expect(guide.catalogMatches(.all, hidingWatched: true).episodes == [other])
        await guide.selectSeason(2)
        #expect(guide.canFilterWatchedEpisodes)
        guide.setIncludesProgress(false)
        #expect(!guide.canFilterWatchedEpisodes && guide.watchStates.isEmpty)
        #expect(guide.catalogMatches(.all, hidingWatched: true).episodes == [watched])
    }

    #if os(visionOS)
    @Test func guideFilterAndRecoveryRenderAtLargestText() throws {
        guard let output = ProcessInfo.processInfo.environment["VPSTUDIO_GUIDE_WATCH_FILTER_RENDER"] else { return }
        for size in [DynamicTypeSize.large, .accessibility5] {
            let view = VStack(alignment: .leading, spacing: VPSpace.normal) {
                PlayerEpisodeWatchFilterButton(isHidingWatched: false, onToggle: {})
                PlayerEpisodeWatchFilterButton(isHidingWatched: true, onToggle: {})
                PlayerEpisodeWatchFilterEmpty(isFinding: true, onShowWatched: {})
            }
            .padding(16)
            .frame(width: 380)
            .background(VPColor.abyss)
            .environment(\.dynamicTypeSize, size)
            .environment(\.colorScheme, .dark)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let image = try #require(renderer.uiImage)
            #expect(image.size.width == 380)
            let png = try #require(image.pngData())
            let url = URL(fileURLWithPath: output, isDirectory: true)
            try png.write(to: url.appendingPathComponent(size.isAccessibilitySize ? "filter-largest.png" : "filter-standard.png"))
        }
    }
    #endif
}
