import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@MainActor
@Suite("In-player search across seasons")
struct PlayerOtherSeasonSearchTests {
    @Test func aTitleSearchChecksOtherSeasonsWithoutMovingTheGuideOrReadingHistory() async throws {
        let provider = Provider()
        var remembered: [Int] = []
        let model = makeGuide(provider) { remembered.append($0) }
        await model.load()
        let before = model.watchStates
        let scope = model.otherSeasonSearchScope(dataGeneration: 7)
        #expect(EpisodeOtherSeasonSearch(scope: scope, query: PlayerEpisodeFindQuery("2")) == nil)
        #expect(EpisodeOtherSeasonSearch(scope: scope, query: PlayerEpisodeFindQuery("S03E02")) == nil)
        #expect(model.seasonSuggestedByFinder(PlayerEpisodeFindQuery("S03E02"))?.seasonNumber == 3)
        let query = PlayerEpisodeFindQuery("Écho")
        #expect(model.catalogMatches(query, hidingWatched: false).episodes.isEmpty)
        var search = try #require(EpisodeOtherSeasonSearch(scope: scope, query: query))
        search.beginBatch()
        let batch = try #require(search.batch)
        #expect(batch.seasons == [2, 3, 4, 5, 6, 7])
        let result = await model.searchOtherSeasons(search, batch: batch, ownsIntent: { true })
        search.finish(batch, with: result)
        #expect(search.matches.map(\.id) == [2])
        #expect(search.matches.first?.preview.map(\.displayTitle) == ["S02E01 - The Echo Returns"])
        #expect(search.pending == [8] && search.failed == [2, 3, 4, 5])
        #expect(model.selectedSeason == 1 && model.playingEpisode?.id == "show-s1e1")
        #expect(model.watchStates == before && remembered == [1])
        #expect(await provider.historySeasons == [1])

        await provider.prepareRetry()
        search.beginBatch(retrying: true)
        let retry = try #require(search.batch)
        #expect(retry.seasons == [2, 3, 4, 5] && retry.isRetry)
        let retried = await model.searchOtherSeasons(search, batch: retry, ownsIntent: { true })
        search.finish(retry, with: retried)
        #expect(search.matches.map(\.id) == [2, 3] && search.failed == [4, 5])
        #expect(await provider.freshReads == [2, 3, 4, 5])

        search.beginBatch()
        let tail = try #require(search.batch)
        let remaining = await model.searchOtherSeasons(search, batch: tail, ownsIntent: { true })
        search.finish(tail, with: remaining)
        #expect(search.matches.map(\.id) == [2, 3, 8] && search.pending.isEmpty)
        #expect(await provider.seasonReads == [1, 2, 3, 4, 5, 6, 7, 2, 3, 4, 5, 8])
        #expect(await provider.historySeasons == [1])

        let match = try #require(search.matches.first { $0.id == 3 })
        await model.selectSeason(match.id)
        #expect(model.selectedSeason == 3 && model.playingSeason == 1)
        #expect(model.catalogMatches(query, hidingWatched: false).episodes == match.preview)
        #expect(remembered == [1, 3] && model.watchStates["show-s3e1"]?.progress == 123.75)
    }

    @Test(arguments: [false, true])
    func aRetiredFindIntentStopsBeforeTheNextProviderRead(leaveSeason: Bool) async throws {
        let provider = Provider()
        let model = makeGuide(provider)
        await model.load()
        await provider.holdNextRead()
        var search = try #require(EpisodeOtherSeasonSearch(scope: model.otherSeasonSearchScope(dataGeneration: 0),
            query: PlayerEpisodeFindQuery("Echo")))
        search.beginBatch()
        let snapshot = search
        let batch = try #require(snapshot.batch)
        var isCurrent = true
        let task = Task { await model.searchOtherSeasons(snapshot, batch: batch, ownsIntent: { isCurrent }) }
        defer { Task { await provider.releaseRead() } }
        let deadline = ContinuousClock.now + .seconds(2)
        while await !provider.isHeld, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(await provider.isHeld)
        if leaveSeason {
            // Return to the same season before the old provider replies.
            await model.selectSeason(6)
            await model.selectSeason(1)
        } else {
            isCurrent = false
        }
        await provider.releaseRead()
        #expect(await task.value == .abandoned)
        let reads = await provider.seasonReads
        #expect(reads == (leaveSeason ? [1, 2, 6, 1] : [1, 2]))
        #expect(model.selectedSeason == 1 && model.playingEpisode?.id == "show-s1e1")
    }

    @Test func returningFromDownloadsCreatesANewFinderLeaseWithoutReloadingTheCatalog() async throws {
        let provider = Provider()
        let model = makeGuide(provider)
        await model.load()
        let before = try #require(model.otherSeasonSearchScope(dataGeneration: 0))
        model.suspendCatalog()
        await model.resumeCatalog()
        let reopened = try #require(model.otherSeasonSearchScope(dataGeneration: 0))
        #expect(before != reopened && before.seasons == reopened.seasons)
        #expect(reopened != model.otherSeasonSearchScope(dataGeneration: 1))
        #expect(await provider.seasonReads == [1])
    }

    @Test func episodeFinderOpensASeasonWithTheQueryAndNeverInvokesTransport() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appending(path: "VPStudio/Views/Windows/Player/PlayerEpisodesSheet.swift"),
                                encoding: .utf8)
        let range = try #require(source.range(of: "private func otherSeasonFinder("))
        let end = try #require(source.range(of: "private func takeCatalogScrollControl(", range: range.upperBound..<source.endIndex))
        let finder = source[range.lowerBound..<end.lowerBound]
        #expect(finder.contains("selectSeason(season, preservingFind: true)"))
        #expect(finder.contains("selectSeason(target.coordinate.season, position: .foundEpisode(target))"))
        #expect(finder.contains("current.batch == batch"))
        #expect(source.contains(".task(id: activeOtherSearch?.batch?.id)"))
        #expect(!finder.contains("onSelect(") && !finder.contains("await select("))
        #expect(source.contains("!showsSavedEpisodes, !showsSources, allowsOnlineCatalog"))
    }

    @Test(arguments: [false, true])
    func openingAPlayerFindResultPositionsTheExactEpisodeWithoutSwitchingThePlayingEpisode(replaced: Bool) async throws {
        let provider = Provider()
        let model = makeGuide(provider)
        await model.load()
        var search = try #require(EpisodeOtherSeasonSearch(scope: model.otherSeasonSearchScope(dataGeneration: 0),
            query: PlayerEpisodeFindQuery("Echo")))
        search.beginBatch()
        let batch = try #require(search.batch)
        search.finish(batch, with: await model.searchOtherSeasons(search, batch: batch, ownsIntent: { true }))
        let found = try #require(search.matches.first?.preview.first)
        let target = try #require(EpisodeOtherSeasonSearch.Target(found))
        #expect(search.contains(target))
        var scroll = PlayerEpisodeCatalogScroll()
        scroll.navigate(to: .foundEpisode(target), season: target.coordinate.season)
        #expect(scroll.pendingCommand(in: model, controlsScrollWithList: false, isFinding: false) == nil)
        if replaced { await provider.replaceSeasonTwoEpisode() }
        await model.selectSeason(target.coordinate.season)
        let command = try #require(scroll.pendingCommand(in: model, controlsScrollWithList: false, isFinding: false))
        #expect(command.anchor == (replaced ? .start : .episode(found.id)))
        #expect(model.episodeFoundInOtherSeason(target) == (replaced ? nil : found))
        #expect(model.playingSeason == 1 && model.selectedSeason == 2)
        let consumed = scroll.consume(command)
        let replayed = scroll.consume(command)
        #expect(consumed && !replayed)
        scroll.navigate(to: .foundEpisode(target), season: target.coordinate.season)
        scroll.takeControl()
        #expect(scroll.pendingCommand(in: model, controlsScrollWithList: false, isFinding: false) == nil)
    }

    #if os(visionOS)
    @Test(arguments: [false, true])
    func searchAndPartialResultsRenderInThePlayerGuide(largest: Bool) async throws {
        let provider = Provider()
        let model = makeGuide(provider)
        await model.load()
        var search = try #require(EpisodeOtherSeasonSearch(scope: model.otherSeasonSearchScope(dataGeneration: 0),
            query: PlayerEpisodeFindQuery("Echo")))
        search.beginBatch()
        let batch = try #require(search.batch)
        search.finish(batch, with: await model.searchOtherSeasons(search, batch: batch, ownsIntent: { true }))
        let width: CGFloat = largest ? 410 : 690
        let output = ProcessInfo.processInfo.environment["VPSTUDIO_PLAYER_OTHER_SEASON_RENDER"]
        for (stage, data) in [("entry", nil), ("results", Optional(search))] {
            let noAction: () -> Void = { Issue.record("Rendering must not search or open an episode") }
            let view = EpisodeOtherSeasonFinder(search: data, onSearch: noAction, onRetry: noAction,
                onCancel: noAction, onOpen: { _ in noAction() }, accessibilityID: "player.episodes.find.otherSeasons")
                .padding(20).frame(width: width, alignment: .leading)
                .background(VPColor.abyss)
                .environment(\.colorScheme, .dark)
                .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let image = try #require(renderer.uiImage)
            #expect(image.size.width == width && image.size.height > (data == nil ? 57 : 160))
            if let output {
                try #require(image.pngData()).write(to: URL(fileURLWithPath: output)
                    .appendingPathComponent("\(stage)-\(largest ? "largest" : "standard").png"))
            }
        }
    }
    #endif

    private func makeGuide(_ provider: Provider, onBrowse: @escaping (Int) -> Void = { _ in }) -> PlayerEpisodeBrowserModel {
        PlayerEpisodeBrowserModel(preferredSeason: 1, currentEpisodeID: "show-s1e1", onBrowseSeason: onBrowse,
            makeCatalog: {
                .init(episodes: { try await provider.episodes(in: $0) }, seasons: { await provider.seasons },
                      seriesAliases: ["show"])
            }, loadHistory: { await provider.history(for: $0) })
    }

    private actor Provider {
        private(set) var seasonReads: [Int] = []
        private(set) var freshReads: [Int] = []
        private(set) var historySeasons: [Int] = []
        private var retried = false
        private var substitutesSeasonTwoEpisode = false
        private var holdsRead = false
        private var continuation: CheckedContinuation<Void, Never>?

        var seasons: [Season] {
            (1...8).map { .init(id: $0, seasonNumber: $0, name: "Season \($0)", episodeCount: $0 == 2 ? 2 : 1) }
        }

        var isHeld: Bool { continuation != nil }
        func holdNextRead() { holdsRead = true }
        func releaseRead() {
            let pending = continuation
            continuation = nil
            pending?.resume()
        }
        func prepareRetry() { retried = true }
        func replaceSeasonTwoEpisode() { substitutesSeasonTwoEpisode = true }

        func episodes(in season: Int) async throws -> [Episode] {
            seasonReads.append(season)
            if EpisodeCatalogReadPolicy.freshSeason == season { freshReads.append(season) }
            if holdsRead {
                holdsRead = false
                await withCheckedContinuation { continuation = $0 }
            }
            func row(_ title: String, number: Int = 1, series: String = "show") -> Episode {
                .init(id: "\(series)-s\(season)e\(number)", mediaId: series,
                    seasonNumber: season, episodeNumber: number, title: title)
            }
            switch season {
            case 2:
                var first = row("The Echo Returns")
                if substitutesSeasonTwoEpisode { first.id = "catalog-replacement-at-s2e1" }
                return [first] + (retried ? [row("Silent Night", number: 2)] : [])
            case 3: if retried { return [row("Mountain Echo")] }; throw URLError(.timedOut)
            case 4: return [row("Unrelated Echo", series: "unrelated")]
            case 5:
                return [row("The First Echo"), .init(id: "alternate", mediaId: "show", seasonNumber: 5, episodeNumber: 1)]
            case 8: return [row("The Final Echo")]
            default: return [row("Not a Match")]
            }
        }

        func history(for episodes: [Episode]) -> [String: WatchHistory] {
            historySeasons.append(contentsOf: episodes.map(\.seasonNumber))
            return Dictionary(uniqueKeysWithValues: episodes.map { episode in
                (episode.id, WatchHistory(id: episode.id, mediaId: episode.mediaId, episodeId: episode.id,
                    title: episode.title ?? "", progress: 123.75, duration: 600, watchedAt: .distantPast, isCompleted: false))
            })
        }
    }
}
