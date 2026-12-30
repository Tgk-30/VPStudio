import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@MainActor
@Suite
struct PlayerEpisodeGuideVisitTests {
    enum SeasonResponse: String, Sendable { case loaded, unavailable, empty, conflicting }

    @Test func reopeningReturnsToTheBrowsedSeasonAndReadsItsFreshCheckpoint() async throws {
        let provider = Provider()
        let visit = VisitState()
        let scope = scope()
        let first = guide(provider, visit: visit, scope: scope)
        await first.load()
        #expect(first.selectedSeason == 2)
        await first.selectSeason(3)
        let other = try #require(first.episodes.first)
        #expect(first.selectedSeason == 3)
        #expect(first.watchStates[other.id]?.progress == 68)
        first.cancel()

        await provider.setProgress(92)
        let reopened = guide(provider, visit: visit, scope: scope)
        await reopened.load()
        #expect(reopened.selectedSeason == 3)
        #expect(reopened.episodes == [other])
        #expect(reopened.watchStates[other.id]?.progress == 92)
        #expect(reopened.playingSeason == 2 && reopened.jumpToPlayingSeason == 2)
        #expect(reopened.playingEpisode == nil)
        #expect(reopened.playingLabel(fallbackTitle: "The Turning Point") == "S02E07 - The Turning Point")
        #expect(await provider.requestedSeasons == [2, 3, 3])

        await reopened.selectSeason(2)
        #expect(reopened.playingEpisode?.id == scope.episodeID)
        #expect(reopened.playingLabel(fallbackTitle: "S02E07 - The Turning Point") == "S02E07 - The Turning Point")
    }

    @Test(arguments: [SeasonResponse.unavailable, .empty, .conflicting])
    func unusableSeasonDoesNotReplaceTheLastWorkingGuideVisit(response: SeasonResponse) async throws {
        let provider = Provider()
        let visit = VisitState()
        let scope = scope()
        let first = guide(provider, visit: visit, scope: scope)
        await first.load()
        await first.selectSeason(3)
        let original = try #require(first.episodes.first?.id)
        await provider.respond(response, for: 1)
        await first.selectSeason(1)
        #expect(first.selectedSeason == 1 && first.episodes.isEmpty)
        if response == .conflicting { #expect(first.conflictingEpisodeNumbers == [1]) }
        #expect(visit.remembered(in: scope) == 3)
        first.cancel()

        await provider.setProgress(123.75)
        let reopened = guide(provider, visit: visit, scope: scope)
        await reopened.load()
        #expect(reopened.selectedSeason == 3 && reopened.episodes.first?.id == original)
        #expect(reopened.watchStates[original]?.progress == 123.75)
        #expect(reopened.playingSeason == 2 && reopened.jumpToPlayingSeason == 2)

        await reopened.selectSeason(1)
        #expect(visit.remembered(in: scope) == 3)
        await provider.respond(.loaded, for: 1)
        await reopened.retryEpisodes()
        #expect(reopened.selectedSeason == 1 && reopened.episodes.map(\.id) == ["season-1-premiere"])
        #expect(visit.remembered(in: scope) == 1)
        reopened.cancel()

        let afterRetry = guide(provider, visit: visit, scope: scope)
        await afterRetry.load()
        #expect(afterRetry.selectedSeason == 1 && afterRetry.playingSeason == 2)
        #expect(afterRetry.watchStates["season-1-premiere"]?.progress == 123.75)
    }

    @Test func lateSeasonReadCannotMoveTheGuideOnReopenOrAfterANewerSelection() async throws {
        let provider = Provider()
        let visit = VisitState()
        let scope = scope()
        let first = guide(provider, visit: visit, scope: scope)
        await first.load()
        await first.selectSeason(3)
        await provider.holdNextRead(in: 1)
        let late = Task { await first.selectSeason(1) }
        defer { Task { await provider.releaseHeldRead() } }

        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(2)
        while await !provider.hasHeldRead, clock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(await provider.hasHeldRead)
        #expect(first.selectedSeason == 1 && first.phase == .loading)
        #expect(visit.remembered(in: scope) == 3)
        first.cancel()

        let reopened = guide(provider, visit: visit, scope: scope)
        await reopened.load()
        #expect(reopened.selectedSeason == 3)
        await reopened.selectSeason(2)
        await provider.releaseHeldRead()
        await late.value
        #expect(first.episodes.isEmpty)
        #expect(visit.remembered(in: scope) == 2)
        #expect(reopened.playingEpisode?.id == scope.episodeID && reopened.selectedSeason == 2)
        #expect(await provider.requestedSeasons == [2, 3, 1, 3, 2])
    }

    @Test func retiredGuideAndChangedScopeCannotWriteTheNextVisit() {
        var visit = PlayerEpisodeGuideVisit()
        let firstScope = scope()
        let first = visit.begin(in: firstScope)
        visit.remember(3, for: first, in: firstScope)
        let second = visit.begin(in: firstScope)
        #expect(second.initialSeason == 3)
        visit.remember(7, for: first, in: firstScope)
        visit.remember(8, for: second, in: scope(guest: true))
        visit.remember(9, for: second, in: nil)
        visit.remember(-1, for: second, in: firstScope)
        #expect(visit.begin(in: firstScope).initialSeason == 3)

        for changed in [scope(generation: 1), scope(guest: true), scope(episodeNumber: 8),
                        scope(mediaID: "another-series"), scope(playback: .downloadsOnly)] {
            var copy = visit
            #expect(copy.begin(in: changed).initialSeason == nil)
        }
    }

    @Test func removedRememberedSeasonFallsBackToPlayingNotTheFirstCatalogSeason() async {
        let provider = Provider()
        let visit = VisitState()
        let scope = scope()
        let first = visit.value.begin(in: scope)
        visit.value.remember(3, for: first, in: scope)
        await provider.removeSeason(3)
        let reopened = guide(provider, visit: visit, scope: scope)
        await reopened.load()
        #expect(reopened.selectedSeason == 2)
        #expect(reopened.playingEpisode?.id == scope.episodeID)
        #expect(await provider.requestedSeasons == [2])
    }

    @Test func everyOrdinaryGuideSharesTheScopedVisitButRecoveryDoesNotWriteIt() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let player = try String(contentsOf: root.appending(path: "VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let guide = try String(contentsOf: root.appending(path: "VPStudio/Views/Windows/Player/PlayerEpisodesSheet.swift"), encoding: .utf8)
        #expect(player.contains("remembersBrowsedSeason: route == .episodes"))
        #expect(player.contains("remembersBrowsedSeason: sourceRecoveryTarget == nil && downloadVersionTarget == nil"))
        #expect(player.contains("remembersBrowsedSeason: downloadVersionTarget == nil, ownsBrowser: ownsBrowser"))
        #expect(player.contains("episodeGuideVisit.remember(season, for: visit, in: episodeGuideVisitScope)"))
        #expect(guide.contains("playing: model.playingLabel(fallbackTitle: currentEpisodeTitle)"))
        #expect(guide.contains("guard model.jumpToPlayingSeason == season else { return }"))
    }

    #if canImport(UIKit)
    @Test func retainedSeasonAndPlayingEpisodeRenderAsSeparateIdentities() async throws {
        let provider = Provider()
        let visit = VisitState()
        let scope = scope()
        let first = guide(provider, visit: visit, scope: scope)
        await first.load()
        await first.selectSeason(3)
        await provider.respond(.unavailable, for: 1)
        await first.selectSeason(1)
        first.cancel()
        let model = guide(provider, visit: visit, scope: scope)
        await model.load()
        let episode = try #require(model.episodes.first)
        #expect(model.selectedSeason == 3 && model.jumpToPlayingSeason == 2)
        for (name, textSize, width) in [("standard", DynamicTypeSize.large, CGFloat(680)), ("largest", .accessibility5, 420)] {
            let content = VStack(alignment: .leading, spacing: VPSpace.normal) {
                PlayerEpisodeGuideHeading(title: "The Night Signal",
                    playing: model.playingLabel(fallbackTitle: "The Signal That Came Back After Midnight"), goToPlaying: {})
                EpisodeSeasonMenuLabel(season: model.selectedCatalogSeason, showsIndicator: true)
                PlayerEpisodeCatalogCard(episode: episode, history: model.watchStates[episode.id], current: model.isPlaying(episode),
                    seriesBackdropURL: nil, onPlay: {}, onRestart: {}, onSources: {})
            }
            .frame(width: width, alignment: .leading)
            .padding(12)
            .background(VPColor.abyss)
            .environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, textSize)
            let renderer = ImageRenderer(content: content)
            renderer.scale = 2
            let image = try #require(renderer.uiImage)
            #expect(image.size.width == width + 24)
            if let output = ProcessInfo.processInfo.environment["VPSTUDIO_EPISODE_GUIDE_VISIT_RENDERS"] {
                let png = try #require(image.pngData())
                try png.write(to: URL(fileURLWithPath: output).appending(path: "\(name).png"))
            }
        }
    }
    #endif

    private func guide(_ provider: Provider, visit: VisitState, scope: PlayerEpisodeGuideVisit.Scope) -> PlayerEpisodeBrowserModel {
        let lease = visit.value.begin(in: scope)
        return PlayerEpisodeBrowserModel(preferredSeason: 2, currentEpisodeID: scope.episodeID,
            currentCoordinate: scope.coordinate, initialBrowsedSeason: lease.initialSeason,
            onBrowseSeason: { visit.value.remember($0, for: lease, in: scope) },
            makeCatalog: { .init(episodes: { try await provider.episodes(in: $0) }, seasons: { await provider.seasons() }) },
            loadHistory: { await provider.history(for: $0) })
    }

    private func scope(mediaID: String = "signal", episodeNumber: Int = 7, generation: UInt64 = 0,
                       guest: Bool = false, playback: PlaybackSessionScope = .standard) -> PlayerEpisodeGuideVisit.Scope {
        .init(mediaID: mediaID, episodeID: "playing-\(episodeNumber)", coordinate: .init(season: 2, episode: episodeNumber),
              playbackScope: playback, dataGeneration: generation, isGuest: guest)
    }

    private final class VisitState {
        var value = PlayerEpisodeGuideVisit()
        func remembered(in scope: PlayerEpisodeGuideVisit.Scope) -> Int? {
            var snapshot = value
            return snapshot.begin(in: scope).initialSeason
        }
    }

    private actor Provider {
        private(set) var requestedSeasons: [Int] = []
        private var available = [1, 2, 3]
        private var progress: Double = 68
        private var responses: [Int: SeasonResponse] = [:]
        private var holdSeason: Int?
        private var heldRead: CheckedContinuation<Void, Never>?

        func setProgress(_ value: Double) { progress = value }
        func removeSeason(_ season: Int) { available.removeAll { $0 == season } }
        func respond(_ response: SeasonResponse, for season: Int) { responses[season] = response }
        func holdNextRead(in season: Int) { holdSeason = season }
        var hasHeldRead: Bool { heldRead != nil }
        func releaseHeldRead() {
            let previous = heldRead
            heldRead = nil
            previous?.resume()
        }

        func seasons() -> [Season] {
            available.map { .init(id: $0, seasonNumber: $0, name: $0 == 3 ? "The Return" : "Season \($0)", episodeCount: 1) }
        }

        func episodes(in season: Int) async throws -> [Episode] {
            requestedSeasons.append(season)
            if holdSeason == season {
                holdSeason = nil
                await withCheckedContinuation { heldRead = $0 }
            }
            let episode = Episode(id: season == 2 ? "playing-7" : "season-\(season)-premiere",
                mediaId: "signal", seasonNumber: season, episodeNumber: season == 2 ? 7 : 1,
                title: season == 2 ? "The Turning Point" : "Windows Across the Water")
            switch responses[season] ?? .loaded {
            case .loaded: return [episode]
            case .unavailable: throw URLError(.timedOut)
            case .empty: return []
            case .conflicting:
                return [episode, .init(id: "alternate-\(season)", mediaId: episode.mediaId,
                    seasonNumber: episode.seasonNumber, episodeNumber: episode.episodeNumber)]
            }
        }

        func history(for episodes: [Episode]) -> [String: WatchHistory] {
            Dictionary(uniqueKeysWithValues: episodes.map { episode in
                (episode.id, WatchHistory(id: episode.id, mediaId: episode.mediaId, episodeId: episode.id,
                    title: episode.title ?? "", progress: progress, duration: 600, watchedAt: .distantPast, isCompleted: false))
            })
        }
    }
}
