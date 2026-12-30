import Foundation
import Synchronization
import Testing
#if canImport(UIKit)
import SwiftUI
import UIKit
#endif
@testable import VPStudio

private func browserEpisode(_ season: Int, _ episode: Int, id: String? = nil) -> Episode {
    Episode(id: id ?? "show-s\(season)e\(episode)", mediaId: "show", seasonNumber: season,
            episodeNumber: episode, title: "Episode \(episode)")
}

private func browserSeason(_ number: Int) -> Season {
    Season(id: number, seasonNumber: number, name: number == 0 ? "Specials" : "Season \(number)",
           episodeCount: 8)
}

private actor BrowserEpisodeGate {
    var entered = false
    private var continuation: CheckedContinuation<[Episode], Never>?
    func wait() async -> [Episode] {
        entered = true
        return await withCheckedContinuation { continuation = $0 }
    }
    func release() { continuation?.resume(returning: [browserEpisode(1, 1)]); continuation = nil }
}

private actor PreviousSeasonIndexFeed {
    let initial: [Season]
    let corrected: [Season]
    private var readCount = 0

    init(initial: [Season], corrected: [Season]) {
        self.initial = initial
        self.corrected = corrected
    }

    func read() -> [Season] {
        readCount += 1
        return readCount == 1 ? initial : corrected
    }
}

private actor PastedEpisodeCatalogStub {
    let target: Episode
    private(set) var requests: [Int] = []

    init(target: Episode) { self.target = target }

    func episodes(in season: Int) -> [Episode] {
        requests.append(season)
        return season == target.seasonNumber ? [browserEpisode(2, 3), target] : [browserEpisode(1, 4)]
    }
}

@Suite("Player Episode Browser") @MainActor
struct PlayerEpisodeBrowserTests {
    #if os(visionOS)
    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func sourceStartPositionKeepsSavedOnlyOptionalAndBeginningDistinct(textSize: DynamicTypeSize) throws {
        let width: CGFloat = textSize.isAccessibilitySize ? 420 : 620
        func render(_ fromBeginning: Bool, requiresSavedPosition: Bool) throws -> Data {
            let view = PlayerEpisodeSourceStartOptions(startsFromBeginning: .constant(fromBeginning),
                requiresSavedPosition: requiresSavedPosition)
                .padding(16)
                .frame(width: width, alignment: .leading)
                .background(VPColor.abyss)
                .environment(\.colorScheme, .dark)
                .environment(\.dynamicTypeSize, textSize)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let image = try #require(renderer.uiImage)
            #expect(image.size.width == width)
            return try #require(image.pngData())
        }
        let saved = try render(false, requiresSavedPosition: true)
        let optional = try render(false, requiresSavedPosition: false)
        let restarted = try render(true, requiresSavedPosition: true)
        #expect(saved != optional)
        #expect(saved != restarted)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_PROGRESSIVE_OUTPUT"] {
            let size = textSize.isAccessibilitySize ? "largest" : "standard"
            let root = URL(fileURLWithPath: output)
            try saved.write(to: root.appending(path: "source-start-\(size)-saved.png"))
            try optional.write(to: root.appending(path: "source-start-\(size)-optional.png"))
            try restarted.write(to: root.appending(path: "source-start-\(size)-beginning.png"))
        }
    }
    #endif

    @Test func expandedRecoveryOpensTheExactEpisodeOnlyWithinItsScope() throws {
        let target = PlayerSessionRequest.NextEpisodeCandidate(episode: browserEpisode(3, 1, id: "opaque-next"))
        let changed = PlayerSessionRequest.NextEpisodeCandidate(episode: browserEpisode(3, 2))
        let source = ExpandedEpisodeBrowserRoute(recovery: .sources, next: target)
        let downloads = ExpandedEpisodeBrowserRoute(recovery: .downloads, next: target)
        #expect(source.owns(next: target, scope: .standard))
        #expect(!source.owns(next: nil, scope: .standard))
        #expect(!source.owns(next: changed, scope: .standard))
        #expect(!source.owns(next: target, scope: .downloadsOnly))
        #expect(!source.owns(next: target, scope: .serverHistory))
        #expect(downloads.owns(next: target, scope: .downloadsOnly))
        #expect(!downloads.owns(next: target, scope: .standard))
        #expect(!downloads.owns(next: changed, scope: .downloadsOnly))
        #expect(downloads.sourceEpisode(mediaID: "show") == nil)
        #expect(downloads.workspace(for: Fixtures.stream()) == .downloads)

        let episode = try #require(source.sourceEpisode(mediaID: "show"))
        #expect(episode.mediaId == "show" && episode.id == "opaque-next")
        #expect(episode.seasonNumber == 3 && episode.episodeNumber == 1)
        #expect(episode.displayTitle == "S03E01 - Episode 1")
        #expect(ExpandedEpisodeBrowserRoute.nextSources(.init(episodeId: "bad", seasonNumber: 3,
            episodeNumber: 0, title: "Invalid")).sourceEpisode(mediaID: "show") == nil)
    }

    @Test func expandedEpisodeBrowserContextDoesNotCarryAcrossScenesOrEpisodes() {
        let presentation = UUID(), revision = UUID()
        func context(_ native: UUID? = nil, source: String = "source",
                     revision sourceRevision: UUID? = nil, episode: String = "episode1",
                     scope: PlaybackSessionScope = .standard, guest: Bool = false) -> ExpandedEpisodeBrowserContext {
            .init(presentationID: native ?? presentation, sourceID: source, sourceRevision: sourceRevision ?? revision,
                episodeID: episode, scope: scope, isGuest: guest)
        }
        let original = context()
        #expect(original == context())
        #expect(original != context(UUID()))
        #expect(original != context(source: "other source"))
        #expect(original != context(revision: UUID()))
        #expect(original != context(episode: "episode2"))
        #expect(original != context(scope: .downloadsOnly))
        #expect(original != context(guest: true))
    }

    #if os(visionOS)
    @Test func replacingTheRoomBrowserRetiresItsHeldSeasonAndOldCompletion() async throws {
        let picker = ImmersiveTrackPicker()
        let database = try DatabaseManager(inMemoryNamed: "room-episodes-\(UUID().uuidString)")
        let secretStore = TestSecretStore()
        let state = AppState(database: database, secretStore: secretStore,
            settingsManager: SettingsManager(database: database, secretStore: secretStore))
        let gate = BrowserEpisodeGate()
        defer { Task { await gate.release() } }
        let old = PlayerEpisodeBrowserModel(preferredSeason: 1, makeCatalog: {
            PlayerEpisodeCatalog(episodes: { _ in await gate.wait() }, seasons: { [browserSeason(1)] })
        }, loadHistory: { _ in [:] })
        let replacement = PlayerEpisodeBrowserModel(preferredSeason: 2, currentEpisodeID: "show-s2e2", makeCatalog: {
            PlayerEpisodeCatalog(episodes: { [browserEpisode($0, 1), browserEpisode($0, 2)] },
                seasons: { [browserSeason(2)] })
        }, loadHistory: { _ in [:] })
        var ownsEpisode = true
        func show(_ model: PlayerEpisodeBrowserModel, lease: UUID) throws -> UUID {
            picker.showEpisodes(.init(id: lease, appState: state, title: "Show", episodeTitle: nil,
                mediaID: "show", imdbID: nil, tmdbID: nil, backdropURL: nil, includesProgress: false,
                allowsOnlineCatalog: true, workspace: .catalog, model: model, onSelect: { _, _, _ in }),
                ownsInventory: { ownsEpisode })
            return try #require(picker.presentation?.id)
        }
        let firstLease = UUID(), nextLease = UUID()
        let first = try show(old, lease: firstLease)
        #expect(picker.ownsEpisodeBrowser(firstLease))
        let firstLoad = Task { await old.load() }
        for _ in 0..<100 { if await gate.entered { break }; try await Task.sleep(for: .milliseconds(10)) }
        try #require(await gate.entered)
        let next = try show(replacement, lease: nextLease)
        picker.finishEpisodeBrowser(firstLease)
        picker.dismiss(first)
        #expect(picker.episodes(in: next)?.model === replacement)
        #expect(!picker.ownsEpisodeBrowser(firstLease) && picker.ownsEpisodeBrowser(nextLease))
        await gate.release()
        await firstLoad.value
        #expect(old.episodes.isEmpty)
        await replacement.load()
        #expect(replacement.playingEpisode?.id == "show-s2e2")
        #expect(replacement.episodes.map(\.id) == ["show-s2e1", "show-s2e2"])
        ownsEpisode = false
        #expect(picker.episodes(in: next) == nil && !picker.ownsEpisodeBrowser(nextLease))
        picker.finishEpisodeBrowser(nextLease)
        #expect(picker.presentation == nil)
    }
    #endif

    @Test func findingKnownEpisodesDoesNotChangePlayingIdentityOrOpenAnotherSeason() async throws {
        var requested: [Int] = []
        let model = PlayerEpisodeBrowserModel(preferredSeason: 2, currentEpisodeID: "show-s2e18", makeCatalog: {
            PlayerEpisodeCatalog(episodes: { season in
                requested.append(season)
                return (1...24).map { browserEpisode(season, $0) }
            }, seasons: { [browserSeason(1), browserSeason(2)] })
        }, loadHistory: { _ in [:] })
        await model.load()
        #expect(PlayerEpisodeFindQuery("18").matching(model.episodes).map(\.id) == ["show-s2e18"])
        let crossSeason = PlayerEpisodeFindQuery("s01 e18")
        #expect(crossSeason.matching(model.episodes).isEmpty)
        #expect(crossSeason.suggestedSeason(current: model.selectedSeason, known: model.seasons)?.seasonNumber == 1)
        #expect(requested == [2] && model.playingEpisode?.id == "show-s2e18")
        await model.selectSeason(1)
        #expect(crossSeason.matching(model.episodes).map(\.id) == ["show-s1e18"])
        #expect(PlayerEpisodeFindQuery("S03E18").suggestedSeason(current: model.selectedSeason, known: model.seasons) == nil)
        #expect(requested == [2, 1] && model.confirmedPlayingEpisode?.id == "show-s2e18")
    }

    @Test(arguments: [false, true], ["S02 · E04", "2x04"])
    func aKnownSeasonCanBeFoundAfterAnEmptyOrFailedGuide(fails: Bool, label: String) async throws {
        var requests: [Int] = []
        let model = PlayerEpisodeBrowserModel(preferredSeason: 1, includesProgress: false, makeCatalog: {
            PlayerEpisodeCatalog(episodes: { season in
                requests.append(season)
                if season == 1 {
                    if fails { throw URLError(.timedOut) }
                    return []
                }
                return [browserEpisode(2, 3), browserEpisode(2, 4), browserEpisode(2, 5)]
            }, seasons: { [browserSeason(1), browserSeason(2)] })
        }, loadHistory: { _ in [:] })
        await model.load()
        #expect(model.episodes.isEmpty && model.canFindEpisodes)
        let find = PlayerEpisodeFindQuery(label)
        let verified = try #require(model.seasonSuggestedByFinder(find))
        #expect(verified.seasonNumber == 2)
        #expect(model.seasonSuggestedByFinder(PlayerEpisodeFindQuery("S03 · E04")) == nil)
        #expect(requests == [1]) // A suggestion alone is not a request.

        await model.selectSeason(verified.seasonNumber)
        #expect(requests == [1, 2] && model.phase == .loaded)
        #expect(model.seasonSuggestedByFinder(find) == nil)
        #expect(find.matching(model.episodes).map(\.id) == ["show-s2e4"])
    }

    @Test func finderDoesNotInventASeasonWhenTheIndexIsUnavailable() async {
        let model = PlayerEpisodeBrowserModel(preferredSeason: 1, makeCatalog: {
            PlayerEpisodeCatalog(episodes: { _ in Issue.record("No season is admitted"); return [] },
                                 seasons: { throw URLError(.timedOut) })
        }, loadHistory: { _ in [:] })
        await model.load()
        #expect(!model.canFindEpisodes)
        #expect(model.seasonSuggestedByFinder(PlayerEpisodeFindQuery("S02E04")) == nil)
    }

    @Test func finderUsesTheSameCoordinatesAsSearchWithoutTreatingTitlesAsLabels() {
        let target = browserEpisode(2, 4)
        let episodes = [target, browserEpisode(2, 14), browserEpisode(3, 4)]
        for label in ["S02 · E04", "[S02:E04]", "Season 2, Episode 4", "S02. E04", "s 02 e 04", "2x04", "[02X004]"] {
            #expect(PlayerEpisodeFindQuery(label).matching(episodes) == [target])
        }
        for text in ["Another show S02 · E04", "S02 · E04 S03E04", "Show.S02E04.1080p", "2x4", "3840x2160", "2x04-05"] {
            #expect(PlayerEpisodeFindQuery(text).matching(episodes).isEmpty)
        }
    }

    @Test func aPastedEpisodeLabelMatchesBothTheCoordinateAndTitle() {
        var target = browserEpisode(2, 4)
        target.title = "Après — le retour"
        var otherSeason = browserEpisode(3, 4)
        otherSeason.title = target.title
        var otherEpisode = browserEpisode(2, 5)
        otherEpisode.title = target.title
        let episodes = [otherEpisode, otherSeason, target]
        for text in [target.displayTitle, "Ｓ０２Ｅ０４ – APRES le retour", "2x04 — Après", "Season 2, Episode 4 - Apres le retour"] {
            let find = PlayerEpisodeFindQuery(text)
            #expect(find.matching(episodes) == [target])
            let detail = DetailEpisodeGuideProjection(text: text, season: 2,
                seasons: [browserSeason(2), browserSeason(3)], episodes: episodes)
            #expect(detail.episodes == [target])
            #expect(detail.suggestedSeason == nil)
        }
        #expect(PlayerEpisodeFindQuery("S02E04 - A different cut").matching(episodes).isEmpty)
        #expect(PlayerEpisodeFindQuery("Apres retour").matching(episodes) == episodes)
    }

    @Test func splitDigitsAndCopiedRangesDoNotInventAnotherEpisode() {
        let target = browserEpisode(2, 4)
        let farAway = browserEpisode(2, 204)
        let episodes = [target, farAway]
        let seasons = [browserSeason(1), browserSeason(2)]
        for input in ["2 04", "Episode 2 04", "E0 4", "S0 2 E0 4", "S02E04 - 05", "S02E04 - E05", "S02E04 - S02E05"] {
            let find = PlayerEpisodeFindQuery(input)
            #expect(find.matching(episodes).isEmpty, "Unexpected match for \(input)")
            #expect(find.suggestedSeason(current: 1, known: seasons) == nil)
        }
        for input in ["S 02 E 04", "Ｅ　０４", "Episode 04"] {
            #expect(PlayerEpisodeFindQuery(input).matching(episodes) == [target])
        }
        #expect(PlayerEpisodeFindQuery("204").matching(episodes) == [farAway])
    }

    @Test func aPastedLabelSuggestsALoadedSeasonWithoutRequestingItUntilChosen() async throws {
        var target = browserEpisode(2, 4)
        target.title = "The Return"
        let catalog = PastedEpisodeCatalogStub(target: target)
        let model = PlayerEpisodeBrowserModel(preferredSeason: 1, includesProgress: false, makeCatalog: {
            PlayerEpisodeCatalog(episodes: { await catalog.episodes(in: $0) },
                                 seasons: { [browserSeason(1), browserSeason(2)] })
        }, loadHistory: { _ in [:] })
        await model.load()
        let query = PlayerEpisodeFindQuery(target.displayTitle)
        let suggested = try #require(model.seasonSuggestedByFinder(query))
        #expect(suggested.seasonNumber == 2)
        #expect(await catalog.requests == [1])
        #expect(query.matching(model.episodes).isEmpty)
        await model.selectSeason(suggested.seasonNumber)
        #expect(await catalog.requests == [1, 2])
        #expect(model.seasonSuggestedByFinder(query) == nil)
        #expect(query.matching(model.episodes) == [target])
    }

    #if os(visionOS)
    @Test func pastedEpisodeFinderRendersItsRealSeasonSuggestion() throws {
        let folder = ProcessInfo.processInfo.environment["VPSTUDIO_PASTED_EPISODE_RENDER"]
        let input = "S02E04 - The Return"
        let guide = DetailEpisodeGuideProjection(text: input, season: 1,
            seasons: [browserSeason(1), browserSeason(2)], episodes: [browserEpisode(1, 4)])
        for (name, size) in [("standard", DynamicTypeSize.large), ("ax5", .accessibility5)] {
            var selections: [Int] = []
            let panel = PlayerEpisodeFinder(text: .constant(input), seasonLabel: "Season 1", matchCount: nil,
                suggestedSeason: guide.suggestedSeason, onShowSeason: { selections.append($0) }, onClose: { Issue.record("Closed Find") })
                .padding(20).frame(width: 520, alignment: .leading).background(VPColor.abyss)
                .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
            let host = SwiftUIViewDiagnosticHost.LiveHost(panel)
            defer { host.close() }
            let text = host.accessibleText()
            #expect(text.contains("Search Season 2"), "\(text)")
            #expect(host.activate("Search Season 2"))
            #expect(selections == [2])
            guard let folder else { continue }
            let png = try #require(ImageRenderer(content: panel).uiImage?.pngData())
            try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("pasted-episode-\(name).png"))
        }
    }
    #endif

    @Test func theGuideUsesVerifiedSeasonSuggestionsEvenWhileTheSelectedPageIsUnavailable() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appending(path: "VPStudio/Views/Windows/Player/PlayerEpisodesSheet.swift"),
                                encoding: .utf8)
        #expect(source.contains("else if model.canFindEpisodes"))
        #expect(source.contains("suggestedSeason: suggestedSeason, onShowSeason: selectSeasonFromFinder"))
        let starts = try #require(source.range(of: "private func selectSeasonFromFinder("))
        let finishes = try #require(source.range(of: "private func takeCatalogScrollControl(",
            range: starts.upperBound..<source.endIndex))
        let handler = source[starts.upperBound..<finishes.lowerBound]
        #expect(handler.contains("model.seasonSuggestedByFinder(PlayerEpisodeFindQuery(findText))?.seasonNumber == season"))
        #expect(handler.contains("selectSeason(season, preservingFind: true)"))
    }

    #if os(visionOS)
    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func finderAndFailureActionsStayVisibleTogether(size: DynamicTypeSize) throws {
        let width: CGFloat = size.isAccessibilitySize ? 440 : 620
        var actions = 0
        let panel = VStack(alignment: .leading, spacing: 16) {
            PlayerEpisodeFinder(text: .constant("S02 · E04"), seasonLabel: "Season 1", matchCount: nil,
                suggestedSeason: browserSeason(2), onShowSeason: { _ in actions += 1 }, onClose: { actions += 1 })
            PlayerEpisodeCatalogFailureNotice(season: "Season 1", message: "The episode guide took too long to respond. Try again.",
                onRetry: { actions += 1 })
        }
        .padding(22).frame(width: width, alignment: .leading).background(VPColor.abyss)
        .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
        let image = try #require(ImageRenderer(content: panel).uiImage)
        #expect(image.size.width == width && image.size.height > 160 && actions == 0)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_EPISODE_FINDER_RECOVERY_OUTPUT"] {
            let file = size.isAccessibilitySize ? "guide-finder-largest.png" : "guide-finder-standard.png"
            try #require(image.pngData()).write(to: URL(fileURLWithPath: output).appending(path: file))
        }
    }
    #endif

    @Test func episodeLookupKeepsNumericExactnessAndMatchesAccentedTitleWords() {
        var first = browserEpisode(2, 1)
        first.title = "Après — le retour"
        let episodes = [first, browserEpisode(2, 10), browserEpisode(2, 11), browserEpisode(2, 12)]
        for spelling in ["1", "01", "E01", "episode 1", "S02E01", "apres RETOUR"] {
            #expect(PlayerEpisodeFindQuery(spelling).matching(episodes).map(\.id) == [first.id])
        }
        #expect(PlayerEpisodeFindQuery("épisode").matching(episodes).map(\.episodeNumber) == [10, 11, 12])
        #expect(PlayerEpisodeFindQuery("retour absent").matching(episodes).isEmpty)
        #expect(PlayerEpisodeFindQuery("Show.RELEASE-S02E01").matching(episodes).isEmpty)
        #expect(PlayerEpisodeFindQuery("  \n ").matching(episodes) == episodes)
        #expect(PlayerEpisodeFindQuery(String(repeating: "a", count: 121)) == PlayerEpisodeFindQuery(String(repeating: "a", count: 120)))
    }

    @Test func loadsThePlayingSeasonAndRealProgressWithoutInventingEntries() async {
        let history = WatchHistory(id: "progress", mediaId: "show", episodeId: "show-s2e3", title: "Show", progress: 45,
                                   duration: 120, watchedAt: .now, isCompleted: false)
        var requested: [String] = []
        let model = PlayerEpisodeBrowserModel(preferredSeason: 2, makeCatalog: {
            PlayerEpisodeCatalog(episodes: { [browserEpisode($0, 3), browserEpisode($0, 1), browserEpisode($0, 3)] },
                                 seasons: { [browserSeason(2), browserSeason(0), browserSeason(1), browserSeason(2)] })
        }, loadHistory: { requested = $0.map(\.id); return ["show-s2e3": history] })
        await model.load()
        #expect(model.phase == .loaded)
        #expect(model.selectedSeason == 2)
        #expect(model.seasons.map(\.seasonNumber) == [0, 1, 2])
        #expect(model.episodes.map(\.episodeNumber) == [1, 3])
        #expect(requested == ["show-s2e1", "show-s2e3"])
        #expect(PlayerEpisodeBrowserModel.status(model.watchStates["show-s2e3"]) == "Resume from 0:45")
        #expect(PlayerEpisodeBrowserModel.candidate(model.episodes[1]).title == "S02E03 - Episode 3")
    }

    @Test func catalogCanBeBrowsedWhileSavedPositionsAreStillReading() async throws {
        let gate = BrowserEpisodeGate()
        defer { Task { await gate.release() } }
        let episode = browserEpisode(2, 4)
        let checkpoint = WatchHistory(id: "held", mediaId: "show", episodeId: episode.id, title: "Show",
            progress: 72, duration: 240, watchedAt: .now, isCompleted: false)
        let model = PlayerEpisodeBrowserModel(preferredSeason: 2, makeCatalog: {
            PlayerEpisodeCatalog(episodes: { [browserEpisode($0, 4)] }, seasons: { [browserSeason(2)] })
        }, loadHistory: { _ in
            _ = await gate.wait()
            return [episode.id: checkpoint]
        })
        let loading = Task { await model.load() }
        for _ in 0..<100 where !(await gate.entered) { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await gate.entered)
        #expect(model.phase == .loaded)
        #expect(model.historyAvailability == .checking)
        #expect(!model.canChooseCatalogEpisode(episode))
        #expect(PlayerEpisodeFindQuery("E04").matching(model.episodes) == [episode])
        #expect(model.watchStates.isEmpty)
        await gate.release()
        await loading.value
        #expect(model.watchStates[episode.id] == checkpoint)
        #expect(model.canChooseCatalogEpisode(episode))
        #expect(PlayerEpisodeBrowserModel.status(model.watchStates[episode.id]) == "Resume from 1:12")
    }

    @Test func anUnavailablePreferredSeasonUsesTheActualCatalogAndSupportsSpecials() async {
        let model = PlayerEpisodeBrowserModel(preferredSeason: 99, makeCatalog: {
            PlayerEpisodeCatalog(episodes: { [browserEpisode($0, 1)] }, seasons: { [browserSeason(0), browserSeason(2)] })
        }, loadHistory: { _ in [:] })
        await model.load()
        #expect(model.selectedSeason == 0)
        await model.selectSeason(2)
        #expect(model.episodes.first?.seasonNumber == 2)
        await model.selectSeason(9)
        #expect(model.selectedSeason == 2)
    }

    @Test func emptyMetadataAndErrorsStayTruthfulAndRetryCanRecover() async {
        var fail = true
        let model = PlayerEpisodeBrowserModel(preferredSeason: nil, makeCatalog: {
            if fail { throw URLError(.notConnectedToInternet) }
            return PlayerEpisodeCatalog(episodes: { _ in [] }, seasons: { [] })
        }, loadHistory: { _ in [:] })
        await model.load()
        if case .failed = model.phase { } else { Issue.record("Expected an actual metadata failure") }
        fail = false; await model.load()
        #expect(model.phase == .loaded)
        #expect(model.seasons.isEmpty && model.episodes.isEmpty && model.selectedSeason == nil)
    }

    @Test(arguments: [false, true])
    func aProgressReadFailureDoesNotClaimUnwatchedOrHideTheCatalog(cancelledRead: Bool) async {
        let episode = browserEpisode(1, 1)
        let history = WatchHistory(id: "restored", mediaId: "show", episodeId: episode.id, title: "Show",
            progress: 72, duration: 240, watchedAt: .now, isCompleted: false)
        var catalogReads = 0, progressReads = 0
        let model = PlayerEpisodeBrowserModel(preferredSeason: 1, makeCatalog: {
            PlayerEpisodeCatalog(episodes: { _ in catalogReads += 1; return [episode] },
                seasons: { [browserSeason(1)] })
        }, loadHistory: { _ in
            progressReads += 1
            if progressReads == 1 {
                if cancelledRead { throw CancellationError() }
                throw URLError(.cannotOpenFile)
            }
            return [episode.id: history]
        })
        await model.load()
        #expect(model.phase == .loaded && model.episodes.count == 1)
        #expect(model.historyAvailability == .unavailable && model.watchStates.isEmpty)
        #expect(!model.canChooseCatalogEpisode(episode))
        #expect(model.canChooseCatalogEpisode(episode, choice: .startOver))
        #expect(!model.canChooseCatalogEpisode(browserEpisode(2, 1), choice: .startOver))
        await model.retryHistory()
        #expect(model.phase == .loaded && model.episodes == [episode])
        #expect(model.historyAvailability == .confirmed && model.canChooseCatalogEpisode(episode))
        #expect(model.watchStates[episode.id] == history)
        #expect(!model.canChooseCatalogEpisode(browserEpisode(2, 1)))
        #expect(catalogReads == 1 && progressReads == 2)
    }

    @Test func sameSeasonRefreshRetainsTheResumeCardUntilProgressIsConfirmed() async throws {
        let episode = browserEpisode(1, 2)
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        func save(_ seconds: Double) async throws {
            try await database.saveWatchHistory(.init(id: "resume", mediaId: "show", episodeId: episode.id,
                title: "Show", progress: seconds, duration: 240, watchedAt: .now, isCompleted: false))
        }
        try await save(72)
        let gate = BrowserEpisodeGate()
        defer { Task { await gate.release() } }
        var catalogReads = 0, progressReads = 0
        let model = PlayerEpisodeBrowserModel(preferredSeason: 1, makeCatalog: {
            PlayerEpisodeCatalog(episodes: { _ in catalogReads += 1; return [episode] }, seasons: { [browserSeason(1)] })
        }, loadHistory: { rows in
            progressReads += 1
            if progressReads == 2 {
                _ = await gate.wait()
                throw URLError(.cannotOpenFile)
            }
            return try await database.fetchEpisodePlaybackStates(mediaId: "show", episodeIDs: rows.map(\.id), catalogEpisodes: rows)
        })
        func capture(_ state: String) throws {
            #if canImport(UIKit)
            guard let output = ProcessInfo.processInfo.environment["VPSTUDIO_EPISODE_PROGRESS_CAPTURES"] else { return }
            for size in [DynamicTypeSize.large, .accessibility5] {
                let card = PlayerEpisodeCatalogCard(episode: episode, history: model.watchStates[episode.id],
                    current: false, seriesBackdropURL: nil, isPlaybackReady: model.canChooseCatalogEpisode(episode),
                    offersStartFromBeginning: !model.canChooseCatalogPlayback && model.canChooseCatalogEpisode(episode, choice: .startOver),
                    onPlay: {}, onRestart: {}, onSources: {})
                    .frame(width: 440, alignment: .leading)
                    .background(VPColor.abyss)
                    .environment(\.dynamicTypeSize, size)
                    .environment(\.colorScheme, .dark)
                let renderer = ImageRenderer(content: card)
                renderer.scale = 2
                let image = try #require(renderer.uiImage)
                let png = try #require(image.pngData())
                let name = "\(state)-\(size.isAccessibilitySize ? "largest" : "standard").png"
                try png.write(to: URL(fileURLWithPath: output).appending(path: name))
            }
            #endif
        }
        await model.load()
        #expect(model.canChooseCatalogEpisode(episode))
        #expect(model.watchStates[episode.id]?.progress == 72)
        try capture("initial")
        let refresh = Task { await model.refreshHistory() }
        for _ in 0..<100 where !(await gate.entered) { try await Task.sleep(for: .milliseconds(5)) }
        let entered = await gate.entered
        try #require(entered)
        #expect(model.historyAvailability == .checking)
        #expect(!model.canChooseCatalogEpisode(episode))
        #expect(model.canChooseCatalogEpisode(episode, choice: .startOver))
        let heldProgress = model.watchStates[episode.id]?.progress
        #expect(heldProgress == 72)
        #expect(PlayerEpisodeBrowserModel.status(model.watchStates[episode.id], lastChecked: true) == "Last known position: 1:12")
        try capture("checking")
        await model.retryHistory()
        #expect(progressReads == 2)
        await gate.release()
        await refresh.value
        #expect(model.historyAvailability == .unavailable)
        #expect(!model.canChooseCatalogEpisode(episode))
        let unavailableProgress = model.watchStates[episode.id]?.progress
        #expect(unavailableProgress == 72)
        try capture("unavailable")
        try await save(97)
        await model.retryHistory()
        #expect(model.historyAvailability == .confirmed && model.canChooseCatalogEpisode(episode))
        #expect(model.watchStates[episode.id]?.progress == 97)
        #expect(catalogReads == 1 && progressReads == 3)
        try capture("confirmed")
    }

    @Test func guestModeRetiresHeldHistoryAndRequiresAFreshReadAfterExit() async throws {
        let episode = browserEpisode(1, 2)
        let held = BrowserEpisodeGate()
        let checkingAfterExit = BrowserEpisodeGate()
        defer { Task { await held.release(); await checkingAfterExit.release() } }
        func row(_ seconds: Double) -> WatchHistory {
            .init(id: "resume", mediaId: "show", episodeId: episode.id, title: "Show",
                progress: seconds, duration: 240, watchedAt: .now, isCompleted: false)
        }
        var reads = 0
        let model = PlayerEpisodeBrowserModel(preferredSeason: 1, makeCatalog: {
            PlayerEpisodeCatalog(episodes: { _ in [episode] }, seasons: { [browserSeason(1)] })
        }, loadHistory: { _ in
            reads += 1
            switch reads {
            case 1: return [episode.id: row(72)]
            case 2: _ = await held.wait(); return [episode.id: row(83)]
            case 3: _ = await checkingAfterExit.wait(); return [episode.id: row(97)]
            default: Issue.record("Unexpected progress read"); return [:]
            }
        })
        await model.load()
        #expect(model.watchStates[episode.id]?.progress == 72)
        let first = Task { await model.refreshHistory() }
        for _ in 0..<100 where !(await held.entered) { try await Task.sleep(for: .milliseconds(5)) }
        let entered = await held.entered
        try #require(entered)
        model.setIncludesProgress(false)
        #expect(!model.includesProgress && model.watchStates.isEmpty)
        #expect(model.canChooseCatalogEpisode(episode))
        await model.refreshHistory()
        #expect(reads == 2)

        model.setIncludesProgress(true)
        #expect(model.historyAvailability == .checking && model.watchStates.isEmpty)
        #expect(!model.canChooseCatalogEpisode(episode))
        let second = Task { await model.retryHistory() }
        for _ in 0..<100 where !(await checkingAfterExit.entered) { try await Task.sleep(for: .milliseconds(5)) }
        let startedNewRead = await checkingAfterExit.entered
        try #require(startedNewRead)
        await held.release()
        await first.value
        #expect(model.historyAvailability == .checking && model.watchStates.isEmpty)
        #expect(!model.canChooseCatalogEpisode(episode))
        await checkingAfterExit.release()
        await second.value
        #expect(model.watchStates[episode.id]?.progress == 97)
        #expect(model.canChooseCatalogEpisode(episode) && reads == 3)
    }

    @Test func aGuestOpeningAndPrivacyChangeDuringSeasonLoadKeepTheGuideUsable() async throws {
        let second = browserEpisode(2, 1)
        let gate = BrowserEpisodeGate()
        defer { Task { await gate.release() } }
        var reads = 0
        let model = PlayerEpisodeBrowserModel(preferredSeason: 1, includesProgress: false, makeCatalog: {
            PlayerEpisodeCatalog(episodes: { season in
                if season == 2 { _ = await gate.wait() }
                return [browserEpisode(season, 1)]
            }, seasons: { [browserSeason(1), browserSeason(2)] })
        }, loadHistory: { rows in
            reads += 1
            #expect(rows == [second])
            return [:]
        })
        await model.load()
        #expect(reads == 0 && model.canChooseCatalogEpisode(browserEpisode(1, 1)))
        let selection = Task { await model.selectSeason(2) }
        for _ in 0..<100 where !(await gate.entered) { try await Task.sleep(for: .milliseconds(5)) }
        let entered = await gate.entered
        try #require(entered)
        model.setIncludesProgress(true)
        await gate.release()
        await selection.value
        #expect(model.selectedSeason == 2 && model.episodes == [second])
        #expect(reads == 1 && model.canChooseCatalogEpisode(second))
    }

    @Test(arguments: ["return", "previous-path", "guest"])
    func switchingToDownloadsDoesNotFreezeEpisodeProgress(_ route: String) async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let playing = browserEpisode(2, 4)
        let next = browserEpisode(2, 5)
        let later = browserEpisode(2, 6)
        let rows = [playing, next, later]
        func save(_ episode: Episode, time: Double, completed: Bool, date: Double) async throws {
            _ = try await database.saveWatchHistory(.init(id: episode.id, mediaId: episode.mediaId, episodeId: episode.id,
                title: "Show", progress: time, duration: 600, watchedAt: Date(timeIntervalSince1970: date),
                isCompleted: completed), catalogEpisode: episode)
        }
        try await save(next, time: 72, completed: false, date: 1_000)
        var seasonReads = 0
        var catalogReads = 0
        var progressReads = 0
        let model = PlayerEpisodeBrowserModel(preferredSeason: 2, currentEpisodeID: playing.id,
            includesProgress: route != "guest", makeCatalog: {
                PlayerEpisodeCatalog(episodes: { season in
                    catalogReads += 1
                    #expect(season == 2)
                    return rows
                }, seasons: {
                    seasonReads += 1
                    return [browserSeason(1), browserSeason(2)]
                })
            }, loadHistory: { episodes in
                progressReads += 1
                return try await database.fetchEpisodePlaybackStates(mediaId: playing.mediaId,
                    episodeIDs: episodes.map(\.id), catalogEpisodes: episodes)
            })
        await model.resumeCatalog()
        let query = PlayerEpisodeFindQuery("S02E05")
        #expect(model.catalogMatches(query, hidingWatched: true).episodes == [next])
        #expect(model.watchStates[next.id]?.progress == (route == "guest" ? nil : 72))
        var scroll = PlayerEpisodeCatalogScroll()
        let initial = try #require(scroll.pendingCommand(in: model, controlsScrollWithList: false, isFinding: false))
        let opened = scroll.consume(initial)
        #expect(opened)

        if route == "previous-path" { model.cancel() } else { model.suspendCatalog() }
        #expect(model.phase == .loaded && model.selectedSeason == 2 && model.episodes == rows)
        if route == "return" {
            #expect(model.historyAvailability == .checking)
            #expect(!model.canChooseCatalogEpisode(next))
            #expect(model.watchStates[next.id]?.progress == 72)
        }
        try await save(next, time: 600, completed: true, date: 1_100)
        try await save(later, time: 128, completed: false, date: 1_200)
        await model.resumeCatalog()
        #expect(model.playingEpisode == playing && model.selectedSeason == 2 && model.episodes == rows)
        #expect(seasonReads == 1 && catalogReads == 1)
        #expect(model.canChooseCatalogEpisode(next))
        #expect(scroll.pendingCommand(in: model, controlsScrollWithList: false, isFinding: true) == nil)
        let match = model.catalogMatches(query, hidingWatched: true)
        switch route {
        case "return":
            #expect(progressReads == 2 && model.historyAvailability == .confirmed)
            #expect(model.watchStates[next.id]?.isCompleted == true && model.watchStates[later.id]?.progress == 128)
            #expect(match.episodes.isEmpty && match.hiddenWatchedCount == 1)
            #expect(PlayerEpisodeBrowserModel.playbackChoice(model.watchStates[next.id]) == .startOver)
        case "previous-path":
            #expect(progressReads == 1 && model.watchStates[next.id]?.progress == 72)
            #expect(match.episodes == [next] && match.hiddenWatchedCount == 0)
        default:
            #expect(progressReads == 0 && model.watchStates.isEmpty)
            #expect(match.episodes == [next] && match.hiddenWatchedCount == 0)
        }
    }

    @Test(arguments: [false, true])
    func returnFromDownloadsDoesNotReopenAnUnusablePendingSeason(interrupted: Bool) async throws {
        let working = browserEpisode(2, 4)
        let requested = browserEpisode(1, 1)
        let gate = BrowserEpisodeGate()
        defer { Task { await gate.release() } }
        let provider = Mutex((requestedSeasons: [Int](), recovered: false))
        var visits: [Int] = []
        var historyReads: [[String]] = []
        let model = PlayerEpisodeBrowserModel(preferredSeason: 2, currentEpisodeID: working.id,
            onBrowseSeason: { visits.append($0) }, makeCatalog: {
                PlayerEpisodeCatalog(episodes: { season in
                    let (recovered, attempts) = provider.withLock { state in
                        state.requestedSeasons.append(season)
                        return (state.recovered, state.requestedSeasons.filter { $0 == 1 }.count)
                    }
                    if season == 2 { return [working] }
                    if recovered { return [requested] }
                    if interrupted && attempts == 1 { return await gate.wait() }
                    throw URLError(.timedOut)
                }, seasons: { [browserSeason(1), browserSeason(2)] })
            }, loadHistory: { rows in
                historyReads.append(rows.map(\.id))
                return [:]
            })
        await model.resumeCatalog()
        #expect(model.episodes == [working] && visits == [2])
        let pending = Task { await model.selectSeason(1) }
        if interrupted {
            for _ in 0..<100 where !(await gate.entered) { try await Task.sleep(for: .milliseconds(5)) }
            try #require(await gate.entered)
            #expect(model.phase == .loading)
        } else {
            await pending.value
            #expect(model.phase == .failed("The episode guide took too long to respond. Try again."))
        }
        #expect(model.selectedSeason == 1 && visits == [2])

        model.suspendCatalog()
        await model.resumeCatalog()
        if interrupted {
            await gate.release()
            await pending.value
        }
        #expect(model.phase == .loaded && model.selectedSeason == 2 && model.episodes == [working])
        #expect(visits == [2] && historyReads == [[working.id], [working.id]])
        #expect(provider.withLock { $0.requestedSeasons } == [2, 1, 2])

        provider.withLock { $0.recovered = true }
        await model.selectSeason(1)
        #expect(model.episodes == [requested] && visits == [2, 1])
    }

    @Test(arguments: [false, true])
    func lateProgressCannotReplaceANewerSeasonOrAReopenedRead(switchSeason: Bool) async throws {
        let gate = BrowserEpisodeGate()
        defer { Task { await gate.release() } }
        let first = browserEpisode(1, 1)
        let second = browserEpisode(2, 1)
        func history(_ episode: Episode, id: String, seconds: Double) -> WatchHistory {
            .init(id: id, mediaId: "show", episodeId: episode.id, title: "Show",
                progress: seconds, duration: 240, watchedAt: .now, isCompleted: false)
        }
        let retired = history(first, id: "retired", seconds: 55)
        let chosen = switchSeason ? second : first
        let confirmed = history(chosen, id: "confirmed", seconds: 97)
        var reads = 0
        let model = PlayerEpisodeBrowserModel(preferredSeason: 1, makeCatalog: {
            PlayerEpisodeCatalog(episodes: { [browserEpisode($0, 1)] },
                seasons: { [browserSeason(1), browserSeason(2)] })
        }, loadHistory: { _ in
            reads += 1
            if reads == 1 {
                _ = await gate.wait()
                return [first.id: retired]
            }
            return [chosen.id: confirmed]
        })
        let old = Task { await model.load() }
        for _ in 0..<100 where !(await gate.entered) { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await gate.entered)
        await model.retryHistory()
        #expect(reads == 1) // No duplicate read while the same owner is active.
        if switchSeason {
            await model.selectSeason(2)
        } else {
            model.cancel()
            await model.retryHistory()
        }
        #expect(model.watchStates == [chosen.id: confirmed])
        await gate.release()
        await old.value
        #expect(model.episodes == [chosen] && model.watchStates == [chosen.id: confirmed])
        #expect(model.canChooseCatalogEpisode(chosen))
    }

    #if canImport(UIKit)
    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func rendersTheSameLongEpisodeWithItsResumeActions(textSize: DynamicTypeSize) throws {
        let output = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_PROGRESSIVE_OUTPUT"]
        var episode = browserEpisode(2, 4)
        episode.title = "The Crossing at the Far End of the Harbor"
        episode.runtime = 47
        episode.overview = "Midnight at the harbor changes everything. A letter reaches the ferry just as two travelers rediscover the promise that brought them there. With the last crossing about to depart, they have to choose what to leave behind."
        episode.stillPath = "/episode-deck-\(UUID()).jpg"
        let still = try #require(episode.stillURL)
        let context = try #require(CGContext(data: nil, width: 320, height: 180, bitsPerComponent: 8,
            bytesPerRow: 320 * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0.09, green: 0.51, blue: 0.82, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 320, height: 180))
        let stillBitmap = try #require(context.makeImage())
        SecureArtworkMemoryCache.shared.store(stillBitmap, for: still,
            maximumPixelSize: MediaCardPresentation.continueWatching.maximumPixelSize)
        let checkpoint = WatchHistory(id: "deck-time", mediaId: "show", episodeId: episode.id,
            title: "Harbor", progress: 72, duration: 240, watchedAt: .now, isCompleted: false)
        var activations = 0
        let card = PlayerEpisodeCatalogCard(episode: episode, history: checkpoint, current: false,
            seriesBackdropURL: nil, onPlay: { activations += 1 }, onRestart: { activations += 1 },
            onSources: { activations += 1 })
            .frame(width: 440, alignment: .leading)
            .background(VPColor.abyss)
            .environment(\.dynamicTypeSize, textSize)
            .environment(\.colorScheme, .dark)
            .environment(\.artworkDemandSuspended, true)
        let renderer = ImageRenderer(content: card)
        renderer.scale = 2
        let image = try #require(renderer.uiImage)
        #expect(image.size.width == 440 && image.size.height > 100)
        #expect(activations == 0)
        if let output {
            let name = textSize.isAccessibilitySize ? "episode-deck-largest.png" : "episode-deck-standard.png"
            try #require(image.pngData()).write(to: URL(fileURLWithPath: output).appending(path: name))
        }
    }

    @Test func cardUsesFittedPosterWithoutCroppingAndSynopsisCanShowItsFullCopy() throws {
        let still = try #require(URL(string: "https://image.tmdb.org/t/p/w500/deck-still-\(UUID()).jpg"))
        let backdrop = try #require(URL(string: "https://image.tmdb.org/t/p/w500/deck-backdrop-\(UUID()).jpg"))
        let poster = try #require(URL(string: "https://image.tmdb.org/t/p/w500/deck-poster-\(UUID()).jpg"))
        let cache = SecureArtworkMemoryCache.shared
        func seed(_ url: URL, size: CGSize, color: UIColor, dimension: Int) throws {
            let bitmap = try #require(UIGraphicsImageRenderer(size: size).image { renderer in
                color.setFill()
                renderer.fill(CGRect(origin: .zero, size: size))
            }.cgImage)
            cache.store(bitmap, for: url, maximumPixelSize: dimension)
        }
        try seed(poster, size: .init(width: 120, height: 180), color: .magenta,
            dimension: MediaCardPresentation.poster.maximumPixelSize)
        cache.rememberMissing(still, ifGeneration: cache.generation)
        cache.rememberMissing(backdrop, ifGeneration: cache.generation)

        let output = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_PROGRESSIVE_OUTPUT"]
        func capture(_ view: some View, name: String) throws -> UIImage {
            let renderer = ImageRenderer(content: view
                .environment(\.artworkDemandSuspended, true)
                .environment(\.colorScheme, .dark))
            renderer.scale = 2
            let image = try #require(renderer.uiImage)
            if let output {
                try #require(image.pngData()).write(to: URL(fileURLWithPath: output).appending(path: name + ".png"))
            }
            return image
        }
        let artwork = try capture(EpisodeLandscapeArtwork(episodeStillURL: still, seriesBackdropURL: backdrop,
            seriesPosterURL: poster) { Color.black }.frame(width: 144, height: 81).background(.black),
            name: "episode-deck-fitted-poster")

        func pixel(_ image: CGImage, _ x: Int, _ y: Int) throws -> [UInt8] {
            let crop = try #require(image.cropping(to: .init(x: x, y: y, width: 1, height: 1)))
            var rgba = [UInt8](repeating: 0, count: 4)
            try rgba.withUnsafeMutableBytes { buffer in
                let context = try #require(CGContext(data: buffer.baseAddress, width: 1, height: 1,
                    bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
                context.draw(crop, in: .init(x: 0, y: 0, width: 1, height: 1))
            }
            return rgba
        }
        let image = try #require(artwork.cgImage)
        let center = try pixel(image, image.width / 2, image.height / 2)
        let matte = try pixel(image, 24, image.height / 2)
        #expect(center[0] > 200 && center[1] < 40 && center[2] > 200)
        #expect(matte[0] < 40 && matte[2] < 40)

        var episode = browserEpisode(2, 4)
        episode.title = "The Crossing at the Far End of the Harbor"
        let card = PlayerEpisodeCatalogCard(episode: episode, history: nil, current: true,
            seriesBackdropURL: nil, seriesPosterURL: poster, onPlay: {}, onRestart: {}, onSources: {})
            .frame(width: 440)
        let dark = try #require(capture(card.background(.black), name: "episode-deck-current-with-poster").cgImage)
        let bright = try #require(capture(card.background(.white), name: "episode-deck-current-in-bright-room").cgImage)
        let cardFill = try pixel(dark, 12, dark.height / 2)
        #expect(try pixel(bright, 12, bright.height / 2) == cardFill)
        #expect(cardFill.prefix(3).allSatisfy { $0 < 90 })

        let plot = "Midnight changes everything. Two travelers rediscover why they left. A final letter waits under the lantern."
        let disclosure = PlayerEpisodeSynopsis(text: plot, episodeLabel: episode.shortLabel, isExpanded: .constant(true))
            .frame(width: 420, alignment: .leading).padding(12)
            .background(.black).environment(\.dynamicTypeSize, .accessibility5)
        let expanded = try capture(disclosure, name: "episode-deck-expanded-synopsis")
        #expect(expanded.size.height > 170)
    }

    @Test func progressStatusKeepsTheEpisodeCardReadableWhileRecoveryIsAvailable() throws {
        let output = ProcessInfo.processInfo.environment["VPSTUDIO_RESUME_GEOMETRY_OUTPUT"]
        var episode = browserEpisode(2, 4)
        episode.title = "The Ferry Crossing"
        let checkpoint = WatchHistory(id: "recovered", mediaId: "show", episodeId: episode.id,
            title: "Show", progress: 72, duration: 240, watchedAt: .now, isCompleted: false)
        for (name, size) in [("regular", DynamicTypeSize.large), ("largest", .accessibility5)] {
            for (state, availability) in [("checking", PlayerEpisodeBrowserModel.HistoryAvailability.checking),
                ("retry", .unavailable), ("ready", .confirmed)] {
                var retries = 0
                let ready = availability == .confirmed
                let view = VStack(alignment: .leading, spacing: 12) {
                    PlayerEpisodeProgressNotice(availability: availability, onRetry: { retries += 1 })
                    PlayerEpisodeCatalogCard(episode: episode, history: ready ? checkpoint : nil, current: false,
                        seriesBackdropURL: nil, isPlaybackReady: ready, onPlay: {}, onRestart: {}, onSources: {})
                }
                .padding(16)
                .frame(width: 440)
                .background(Color.black)
                .environment(\.dynamicTypeSize, size)
                .environment(\.colorScheme, .dark)
                let host = SwiftUIViewDiagnosticHost.LiveHost(view)
                defer { host.close() }
                let text = host.accessibleText()
                #expect(text.contains { $0.contains("The Ferry Crossing") }, "\(text)")
                #expect(text.contains { $0.contains("Checking saved positions") } == (availability == .checking))
                #expect(text.contains("Retry Progress") == (availability == .unavailable))
                #expect(host.activate("Retry Progress") == (availability == .unavailable))
                #expect(retries == (availability == .unavailable ? 1 : 0))
                guard let output else { continue }
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                let image = try #require(renderer.uiImage?.pngData())
                try image.write(to: URL(fileURLWithPath: output).appendingPathComponent("\(name)-\(state).png"))
            }
        }
    }
    #endif

    @Test func refreshRetainsTheBrowsedSeasonAndClearsStaleProgressAfterFailure() async {
        var fails = false
        let model = PlayerEpisodeBrowserModel(preferredSeason: 1, makeCatalog: {
            if fails { throw URLError(.notConnectedToInternet) }
            return PlayerEpisodeCatalog(episodes: { [browserEpisode($0, 1)] },
                                        seasons: { [browserSeason(1), browserSeason(2)] })
        }, loadHistory: { episodes in
            [episodes[0].id: WatchHistory(id: "saved", mediaId: "show", episodeId: episodes[0].id, title: "Show",
                progress: 30, duration: 120, watchedAt: .now, isCompleted: false)]
        })
        await model.load(); await model.selectSeason(2); await model.load()
        #expect(model.selectedSeason == 2 && model.episodes.first?.seasonNumber == 2)
        fails = true; await model.load()
        #expect(model.watchStates.isEmpty && model.episodes.isEmpty)
        fails = false; await model.load()
        #expect(model.selectedSeason == 2 && model.episodes.first?.seasonNumber == 2)
    }

    @Test func lateSeasonResultsCannotReplaceANewerSelection() async throws {
        let gate = BrowserEpisodeGate()
        let model = PlayerEpisodeBrowserModel(preferredSeason: 2, makeCatalog: {
            PlayerEpisodeCatalog(episodes: { s in s == 1 ? await gate.wait() : [browserEpisode(s, 1)] },
                                 seasons: { [browserSeason(1), browserSeason(2), browserSeason(3)] })
        }, loadHistory: { _ in [:] })
        await model.load()
        let old = Task { await model.selectSeason(1) }
        for _ in 0..<200 where !(await gate.entered) { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await gate.entered)
        await model.selectSeason(3); await gate.release(); await old.value
        #expect(model.selectedSeason == 3 && model.episodes.first?.seasonNumber == 3)
    }

    @Test func dismissedBrowsersRejectAnUncooperativeLateCatalog() async throws {
        let gate = BrowserEpisodeGate()
        let model = PlayerEpisodeBrowserModel(preferredSeason: 1, makeCatalog: {
            PlayerEpisodeCatalog(episodes: { _ in await gate.wait() }, seasons: { [browserSeason(1)] })
        }, loadHistory: { _ in [:] })
        let pending = Task { await model.load() }
        for _ in 0..<200 where !(await gate.entered) { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await gate.entered)
        model.cancel(); pending.cancel(); await gate.release(); await pending.value
        #expect(model.episodes.isEmpty)
    }

    @Test func playingCoordinatesAreNotGuessedFromFilenamesOrPartialIDs() {
        #expect(PlayerEpisodeBrowserModel.preferredSeason(episodeID: "series-omdb-tt1234567-s12e100", recoverySeason: 2) == 12)
        #expect(PlayerEpisodeBrowserModel.preferredSeason(episodeID: "s0e1", recoverySeason: nil) == 0)
        #expect(PlayerEpisodeBrowserModel.preferredSeason(episodeID: "opaque", recoverySeason: 3) == 3)
        #expect(PlayerEpisodeBrowserModel.preferredSeason(episodeID: "Movie.S01E02.mkv", recoverySeason: nil) == nil)
        #expect(PlayerEpisodeBrowserModel.preferredSeason(episodeID: "series-s1e0", recoverySeason: nil) == nil)
        #expect(PlayerEpisodeBrowserModel.preferredSeason(episodeID: nil, recoverySeason: -1) == nil)
        #expect(PlayerEpisodeBrowserModel.status(nil) == nil)
    }

    @Test func lateSeasonUsesThePlayingCoordinateAndNeverSelectsSameNumberInAnotherSeason() async {
        let coordinate = EpisodePlaybackCoordinate(season: 2, episode: 18)
        let model = PlayerEpisodeBrowserModel(preferredSeason: 1, currentEpisodeID: "old-opaque", currentCoordinate: coordinate,
            makeCatalog: {
                PlayerEpisodeCatalog(episodes: { season in (1...24).map { browserEpisode(season, $0) } },
                    seasons: { [browserSeason(1), browserSeason(2)] })
            }, loadHistory: { _ in [:] })
        await model.load()
        #expect(model.selectedSeason == 2)
        #expect(model.playingEpisode?.id == "show-s2e18")
        await model.selectSeason(1)
        #expect(model.playingEpisode == nil)
        #expect(model.playingSeason == 2)
        await model.selectSeason(2)
        #expect(model.playingEpisode?.episodeNumber == 18)
        #expect(PlayerEpisodeBrowserModel.playingEpisode(in: model.episodes, episodeID: "download.S02E18.mkv",
            coordinate: nil) == nil)
    }

    @Test func openingCatalogRevealsTheNextExactEpisodeWithoutTakingOverSearchOrSeasonNavigation() async {
        let model = PlayerEpisodeBrowserModel(preferredSeason: 2, currentEpisodeID: "show-s2e18", makeCatalog: {
            PlayerEpisodeCatalog(episodes: { season in [20, 19, 18, 17].map { browserEpisode(season, $0) } },
                                 seasons: { [browserSeason(1), browserSeason(2)] })
        }, loadHistory: { _ in [:] })
        func anchor(_ position: PlayerEpisodeBrowserModel.CatalogPosition = .opening,
                    scrollsControls: Bool = false, filtering: Bool = false) -> String? {
            model.catalogScrollEpisodeID(for: position, controlsScrollWithList: scrollsControls, isFiltering: filtering)
        }
        #expect(anchor() == nil)
        #expect(model.openingShortcutEpisode(for: .opening, controlsScrollWithList: true, isFinding: false) == nil)
        await model.load()
        #expect(anchor() == "show-s2e19")
        #expect(anchor(scrollsControls: true) == nil)
        #expect(model.openingShortcutEpisode(for: .opening, controlsScrollWithList: true, isFinding: false)?.id == "show-s2e19")
        #expect(model.openingShortcutEpisode(for: .opening, controlsScrollWithList: false, isFinding: false) == nil)
        #expect(model.openingShortcutEpisode(for: .opening, controlsScrollWithList: true, isFinding: true) == nil)
        #expect(model.openingShortcutEpisode(for: .seasonBeginning, controlsScrollWithList: true, isFinding: false) == nil)
        #expect(anchor(filtering: true) == nil)
        #expect(anchor(.seasonBeginning) == nil)
        let jump = PlayerEpisodeBrowserModel.CatalogPosition.playing(season: 2, requestID: UUID())
        #expect(anchor(jump, scrollsControls: true) == "show-s2e18")
        #expect(anchor(jump, filtering: true) == nil)
        #expect(model.openingShortcutEpisode(for: jump, controlsScrollWithList: true, isFinding: false) == nil)
        await model.selectSeason(1)
        #expect(anchor() == nil && anchor(jump) == nil)
        #expect(model.openingShortcutEpisode(for: .opening, controlsScrollWithList: true, isFinding: false) == nil)
        await model.selectSeason(2)
        #expect(anchor(.seasonBeginning) == nil && anchor(jump) == "show-s2e18")
    }

    @Test func openingCatalogDoesNotTreatASparseGuideOrAnotherSeasonAsTheNextEpisode() async {
        let model = PlayerEpisodeBrowserModel(preferredSeason: 2, currentEpisodeID: "show-s2e18", makeCatalog: {
            PlayerEpisodeCatalog(episodes: { season in
                season == 2 ? [browserEpisode(2, 18), browserEpisode(3, 19), browserEpisode(2, 20)]
                    : [browserEpisode(3, 19)]
            }, seasons: { [browserSeason(2), browserSeason(3)] })
        }, loadHistory: { _ in [:] })
        await model.load()
        #expect(model.catalogScrollEpisodeID(for: .opening, controlsScrollWithList: false, isFiltering: false) == "show-s2e18")
        #expect(model.openingShortcutEpisode(for: .opening, controlsScrollWithList: true, isFinding: false) == nil)
        await model.selectSeason(3)
        #expect(model.catalogScrollEpisodeID(for: .opening, controlsScrollWithList: false, isFiltering: false) == nil)
    }

    @Test(arguments: [false, true])
    func episodeGuideNeverChoosesAConflictingRowByArrivalOrder(reverse: Bool) async {
        let current = browserEpisode(2, 2)
        let oneVersion = browserEpisode(2, 3, id: "episode-cut-a")
        let otherVersion = browserEpisode(2, 3, id: "episode-cut-b")
        let mismatched = browserEpisode(2, 4, id: "show-s2e9")
        let reusedFirst = browserEpisode(2, 5, id: "reused-episode-id")
        let reusedSecond = browserEpisode(2, 6, id: "reused-episode-id")
        let verified = browserEpisode(2, 7)
        var foreignRecord = browserEpisode(2, 8)
        foreignRecord.mediaId = "another-series"
        let foreign = foreignRecord
        let received = [current, oneVersion, otherVersion, mismatched, reusedFirst, reusedSecond,
                        verified, verified, foreign]
        let rows = reverse ? Array(received.reversed()) : received
        let model = PlayerEpisodeBrowserModel(preferredSeason: 2, currentEpisodeID: current.id, makeCatalog: {
            PlayerEpisodeCatalog(episodes: { _ in rows }, seasons: { [browserSeason(2)] }, seriesAliases: ["show"])
        }, loadHistory: { _ in [:] })
        await model.load()
        #expect(model.episodes == [current, verified])
        #expect(model.conflictingEpisodeNumbers == [3, 4, 5, 6])
        #expect(model.playingEpisode == current)
        #expect(model.canChooseCatalogEpisode(verified))
        for untrusted in [oneVersion, otherVersion, mismatched, reusedFirst, reusedSecond, foreign] {
            #expect(!model.canChooseCatalogEpisode(untrusted, choice: .startOver))
        }
        #expect(model.openingShortcutEpisode(for: .opening, controlsScrollWithList: true, isFinding: false) == nil)
    }

    @Test func freshEpisodeGuideReadRestoresTheVerifiedSuccessorWithoutChangingSeasons() async {
        let current = browserEpisode(2, 2)
        let ambiguous = [browserEpisode(2, 3, id: "release-A"), browserEpisode(2, 3, id: "release-B")]
        let verified = browserEpisode(2, 3, id: "verified-episode")
        let later = browserEpisode(2, 4)
        let model = PlayerEpisodeBrowserModel(preferredSeason: 2, currentEpisodeID: current.id, makeCatalog: {
            PlayerEpisodeCatalog(episodes: { season in
                [current] + (EpisodeCatalogReadPolicy.freshSeason == season ? [verified] : ambiguous) + [later]
            }, seasons: { [browserSeason(2), browserSeason(3)] })
        }, loadHistory: { _ in [:] })
        await model.load()
        #expect(model.episodes == [current, later] && model.playingEpisode == current)
        #expect(model.conflictingEpisodeNumbers == [3])
        #expect(model.canChooseCatalogEpisode(later))
        await model.retryEpisodes()
        #expect(model.selectedSeason == 2 && model.episodes == [current, verified, later])
        #expect(model.conflictingEpisodeNumbers.isEmpty && model.playingEpisode == current)
        #expect(model.canChooseCatalogEpisode(verified) && !model.canChooseCatalogEpisode(ambiguous[0]))
        #expect(model.openingShortcutEpisode(for: .opening, controlsScrollWithList: true, isFinding: false) == verified)
    }

    @Test func hiddenEpisodeConflictsCannotTurnAnInconsistentSeasonIntoAFinale() async {
        let current = browserEpisode(2, 1)
        let acceptedNextSeason = PlayerSessionRequest.NextEpisodeCandidate(episode: browserEpisode(3, 1))
        var declared = browserSeason(2)
        declared.episodeCount = 1
        let season = declared
        let ambiguous = [browserEpisode(2, 2, id: "release-A"), browserEpisode(2, 2, id: "release-B")]
        let model = PlayerEpisodeBrowserModel(preferredSeason: 2, currentEpisodeID: current.id, makeCatalog: {
            PlayerEpisodeCatalog(episodes: { _ in [current] + ambiguous }, seasons: { [season, browserSeason(3)] })
        }, loadHistory: { _ in [:] })
        await model.load()
        #expect(model.episodes == [current] && model.conflictingEpisodeNumbers == [2])
        #expect(model.nextSeasonTarget(for: acceptedNextSeason) == nil)
        #expect(model.catalogScrollEpisodeID(for: .opening, controlsScrollWithList: false, isFiltering: false) == nil)
    }

    #if os(visionOS)
    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func conflictNoticeKeepsRefreshAndFailureReadable(textSize: DynamicTypeSize) throws {
        let width: CGFloat = textSize.isAccessibilitySize ? 390 : 640
        let output = ProcessInfo.processInfo.environment["VPSTUDIO_EPISODE_GUIDE_CONFLICT_OUTPUT"]
        var refreshes = 0
        func render(_ refresh: PlayerEpisodeBrowserModel.SeasonRefresh, name: String) throws -> Data {
            let notice = PlayerEpisodeCatalogConflictNotice(numbers: [3, 4, 5, 6], refresh: refresh) { refreshes += 1 }
                .padding(12)
                .frame(width: width)
                .background(VPColor.abyss)
                .environment(\.colorScheme, .dark)
                .environment(\.dynamicTypeSize, textSize)
            let image = try #require(ImageRenderer(content: notice).uiImage)
            #expect(image.size.width == width)
            let png = try #require(image.pngData())
            if let output {
                let sizeName = textSize.isAccessibilitySize ? "largest" : "standard"
                try png.write(to: URL(fileURLWithPath: output).appending(path: "conflicts-\(sizeName)-\(name).png"))
            }
            return png
        }
        let idle = try render(.idle, name: "refresh")
        let checking = try render(.checking, name: "checking")
        let failed = try render(.failed("The episode guide took too long to respond. Try again."), name: "retry")
        #expect(idle != checking && idle != failed && refreshes == 0)
    }
    #endif

    @Test func previousEpisodeRevealsTheExactWatchedNeighborWithoutChangingPlayback() async throws {
        let playing = browserEpisode(2, 3)
        let previous = browserEpisode(2, 2)
        let saved = WatchHistory(id: "watched", mediaId: previous.mediaId, episodeId: previous.id,
            title: "Show", progress: 1_200, duration: 1_200, watchedAt: .now, isCompleted: true)
        let model = PlayerEpisodeBrowserModel(preferredSeason: 2, currentEpisodeID: playing.id, makeCatalog: {
            PlayerEpisodeCatalog(episodes: { _ in [browserEpisode(2, 1), previous, playing, browserEpisode(2, 4)] },
                                 seasons: { [browserSeason(2)] })
        }, loadHistory: { _ in [previous.id: saved] })
        await model.load()
        let target = try #require(model.previousEpisodeTarget)
        #expect(target.season == 2 && model.previousEpisode(for: target) == previous)
        var scroll = PlayerEpisodeCatalogScroll()
        scroll.navigate(to: .previous(target), season: 2)
        #expect(scroll.pendingCommand(in: model, controlsScrollWithList: false, isFinding: true) == nil)
        let command = try #require(scroll.pendingCommand(in: model, controlsScrollWithList: true, isFinding: false))
        #expect(command.anchor == .episode(previous.id))
        let consumed = scroll.consume(command)
        #expect(consumed)
        #expect(scroll.pendingCommand(in: model, controlsScrollWithList: true, isFinding: false) == nil)
        #expect(model.playingEpisode == playing && model.watchStates[previous.id] == saved)
        #expect(PlayerEpisodeBrowserModel.playbackChoice(model.watchStates[previous.id]) == .startOver)
        let staleTarget = PlayerEpisodePreviousTarget(playingID: "previous-session",
            playing: try #require(EpisodePlaybackCoordinate(season: 2, episode: 3)))
        scroll.navigate(to: .previous(staleTarget), season: 2)
        #expect(scroll.pendingCommand(in: model, controlsScrollWithList: true, isFinding: false) == nil)
    }

    @Test(arguments: [false, true])
    func previousEpisodeCrossesOnlyAProvenSeasonBoundary(countIsKnown: Bool) async throws {
        let playing = browserEpisode(2, 1)
        let finale = browserEpisode(1, 3)
        var prior = browserSeason(1)
        prior.episodeCount = countIsKnown ? 3 : 0
        let priorSeason = prior
        let model = PlayerEpisodeBrowserModel(preferredSeason: 2, currentEpisodeID: playing.id, makeCatalog: {
            PlayerEpisodeCatalog(episodes: { season in
                guard season == 1 else { return [playing] }
                return EpisodeCatalogReadPolicy.freshSeason == 1
                    ? [browserEpisode(1, 1), browserEpisode(1, 2), finale]
                    : countIsKnown ? [browserEpisode(1, 1), browserEpisode(1, 2)] : [browserEpisode(1, 1), finale]
            }, seasons: { [browserSeason(0), priorSeason, browserSeason(2)] })
        }, loadHistory: { _ in [:] })
        await model.load()
        let target = try #require(model.previousEpisodeTarget)
        #expect(target.season == 1 && model.previousEpisode(for: target) == nil)
        var scroll = PlayerEpisodeCatalogScroll()
        scroll.navigate(to: .previous(target), season: 1)
        #expect(scroll.pendingCommand(in: model, controlsScrollWithList: true, isFinding: false) == nil)
        await model.selectSeason(target.season)
        let incomplete = try #require(scroll.pendingCommand(in: model, controlsScrollWithList: true, isFinding: false))
        #expect(incomplete.anchor == .start && model.previousEpisode(for: target) == nil)
        let consumed = scroll.consume(incomplete)
        #expect(consumed)

        scroll.navigate(to: .previous(target), season: 1)
        await model.retryEpisodes()
        #expect(model.previousEpisode(for: target) == finale && model.playingSeason == 2)
        #expect(scroll.pendingCommand(in: model, controlsScrollWithList: true, isFinding: false)?.anchor == .episode(finale.id))
        scroll.takeControl()
        #expect(scroll.pendingCommand(in: model, controlsScrollWithList: true, isFinding: false) == nil)
    }

    @Test func previousEpisodeDoesNotGuessAnInterveningSeasonOrTheSpecials() async {
        for (playing, seasons) in [(browserEpisode(1, 1), [browserSeason(0), browserSeason(1)]),
                                   (browserEpisode(3, 1), [browserSeason(1), browserSeason(3)])] {
            let model = PlayerEpisodeBrowserModel(preferredSeason: playing.seasonNumber, currentEpisodeID: playing.id,
                makeCatalog: { PlayerEpisodeCatalog(episodes: { [browserEpisode($0, 1)] }, seasons: { seasons }) },
                loadHistory: { _ in [:] })
            await model.load()
            #expect(model.previousEpisodeTarget == nil)
        }
    }

    @Test(arguments: [false, true])
    func previousEpisodeDoesNotChooseASeasonFinaleFromTheFirstDeclaredCount(reverse: Bool) async throws {
        let playing = browserEpisode(2, 1)
        let rows = (1...3).map { browserEpisode(1, $0) }
        var shorter = browserSeason(1)
        shorter.episodeCount = 3
        var longer = shorter
        longer.episodeCount = 4
        let seasons = (reverse ? [longer, shorter] : [shorter, longer]) + [browserSeason(2)]
        let index = PreviousSeasonIndexFeed(initial: seasons, corrected: [shorter, browserSeason(2)])
        let model = PlayerEpisodeBrowserModel(preferredSeason: 2, currentEpisodeID: playing.id, makeCatalog: {
            PlayerEpisodeCatalog(episodes: { $0 == 1 ? rows : [playing] }, seasons: { await index.read() })
        }, loadHistory: { _ in [:] })
        await model.load()
        let target = try #require(model.previousEpisodeTarget)
        await model.selectSeason(1)
        #expect(model.previousEpisode(for: target) == nil)
        #expect(model.episodes == rows && model.selectedSeason == 1)
        #expect(model.requiresSeasonIndexReview(for: target))
        await model.load()
        #expect(model.selectedSeason == 1 && model.playingSeason == 2)
        #expect(!model.requiresSeasonIndexReview(for: target) && model.previousEpisode(for: target) == rows.last)
    }

    #if os(visionOS)
    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func previousEpisodeAndItsRecoveryRenderAtBothTextSizes(textSize: DynamicTypeSize) throws {
        let width: CGFloat = textSize.isAccessibilitySize ? 390 : 600
        let output = ProcessInfo.processInfo.environment["VPSTUDIO_EPISODE_GUIDE_NAV_OUTPUT"]
        var actions = 0
        func capture<Content: View>(_ content: Content, name: String) throws {
            let card = content.frame(maxWidth: .infinity, alignment: .leading)
                .padding(16).frame(width: width).background(VPColor.abyss)
                .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, textSize)
            let image = try #require(ImageRenderer(content: card).uiImage)
            #expect(image.size.width == width)
            if let output {
                let sizeName = textSize.isAccessibilitySize ? "largest" : "standard"
                try #require(image.pngData()).write(to: URL(fileURLWithPath: output)
                    .appending(path: "previous-\(sizeName)-\(name).png"))
            }
        }
        try capture(PlayerEpisodePreviousButton { actions += 1 }, name: "action")
        try capture(PlayerEpisodePreviousRecovery(season: "Season 1", refresh: .checking) { actions += 1 }, name: "checking")
        try capture(PlayerEpisodePreviousRecovery(season: "Season 1",
            refresh: .failed("The episode guide took too long to respond. Try again.")) { actions += 1 }, name: "retry")
        try capture(PlayerEpisodePreviousRecovery(season: "Season 1", refresh: .idle,
            requiresSeasonReview: true) { actions += 1 }, name: "season-counts")
        #expect(actions == 0)
    }
    #endif

    @Test func latePlayingIdentityCannotTakeTheGuideBackFromTheViewer() async throws {
        let gate = BrowserEpisodeGate()
        defer { Task { await gate.release() } }
        let playing = browserEpisode(2, 18, id: "opaque-playing")
        let next = browserEpisode(2, 19)
        let model = PlayerEpisodeBrowserModel(preferredSeason: 2, currentEpisodeID: playing.id, makeCatalog: {
            PlayerEpisodeCatalog(episodes: { _ in [next, playing, browserEpisode(2, 3)] },
                                 seasons: { [browserSeason(2)] })
        }, loadCachedPlayingEpisode: {
            _ = await gate.wait()
            return playing
        }, loadHistory: { _ in [:] })
        let pending = Task { await model.load() }
        for _ in 0..<200 {
            if await gate.entered, model.phase == .loaded { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(await gate.entered)
        try #require(model.phase == .loaded && model.isCheckingPlayingEpisode)

        var scrolled = PlayerEpisodeCatalogScroll()
        let untouched = PlayerEpisodeCatalogScroll()
        #expect(scrolled.pendingCommand(in: model, controlsScrollWithList: false, isFinding: false) == nil)
        scrolled.takeControl()
        await gate.release(); await pending.value
        #expect(model.playingEpisode == playing)
        // The old task key included this late change, so it would scroll.
        #expect(model.catalogScrollEpisodeID(for: .opening, controlsScrollWithList: false, isFiltering: false) == next.id)
        #expect(untouched.pendingCommand(in: model, controlsScrollWithList: false, isFinding: false)?.anchor == .episode(next.id))
        #expect(scrolled.pendingCommand(in: model, controlsScrollWithList: false, isFinding: false) == nil)
        #expect(model.openingShortcutEpisode(for: .opening, controlsScrollWithList: true, isFinding: false) == next)
        #expect(!scrolled.mayOfferOpeningShortcut && untouched.mayOfferOpeningShortcut)
        var withVisibleShortcut = untouched
        withVisibleShortcut.takeControl(keepingOpeningShortcut: true)
        #expect(withVisibleShortcut.mayOfferOpeningShortcut)
        withVisibleShortcut.takeControl()
        #expect(withVisibleShortcut.mayOfferOpeningShortcut)

        scrolled.navigate(to: .playing(season: 2, requestID: UUID()), season: 2)
        let requested = try #require(scrolled.pendingCommand(in: model, controlsScrollWithList: false, isFinding: false))
        #expect(requested.anchor == .episode(playing.id))
        scrolled.takeControl()
        let consumedAfterManualScroll = scrolled.consume(requested)
        #expect(!consumedAfterManualScroll)
        scrolled.navigate(to: .playing(season: 2, requestID: UUID()), season: 2)
        let consumedAfterReplacement = scrolled.consume(requested)
        #expect(!consumedAfterReplacement)
        let replacement = try #require(scrolled.pendingCommand(in: model, controlsScrollWithList: false, isFinding: false))
        let consumedReplacement = scrolled.consume(replacement)
        let consumedTwice = scrolled.consume(replacement)
        #expect(consumedReplacement && !consumedTwice)
    }

    @Test(arguments: [false, true])
    func onlyExplicitSeasonNavigationPositionsTheGuideWhileFinding(inline: Bool) async throws {
        let model = PlayerEpisodeBrowserModel(preferredSeason: 2, currentEpisodeID: "show-s2e18", makeCatalog: {
            PlayerEpisodeCatalog(episodes: { [browserEpisode($0, 18), browserEpisode($0, 19)] },
                                 seasons: { [browserSeason(2), browserSeason(3)] })
        }, loadHistory: { _ in [:] })
        var scroll = PlayerEpisodeCatalogScroll()
        await model.load()
        let opening = try #require(scroll.pendingCommand(in: model, controlsScrollWithList: inline, isFinding: false))
        #expect(opening.anchor == (inline ? nil : .episode("show-s2e19")))
        let opened = scroll.consume(opening)
        #expect(opened)
        #expect(scroll.pendingCommand(in: model, controlsScrollWithList: !inline, isFinding: false) == nil)
        #expect(scroll.pendingCommand(in: model, controlsScrollWithList: inline, isFinding: true) == nil)

        let find = PlayerEpisodeFindQuery("S03E19")
        #expect(find.suggestedSeason(current: model.selectedSeason, known: model.seasons)?.seasonNumber == 3)
        scroll.navigate(to: .seasonBeginning, season: 3, preservingFind: true)
        #expect(scroll.pendingCommand(in: model, controlsScrollWithList: inline, isFinding: true) == nil)
        await model.selectSeason(3)
        let found = try #require(scroll.pendingCommand(in: model, controlsScrollWithList: inline, isFinding: true))
        #expect(found.anchor == (inline ? .finder : .start))
        #expect(find.matching(model.episodes).map(\.id) == ["show-s3e19"])
        let positionedInSeason = scroll.consume(found)
        #expect(positionedInSeason)
        #expect(scroll.pendingCommand(in: model, controlsScrollWithList: inline, isFinding: true) == nil)
        #expect(scroll.pendingCommand(in: model, controlsScrollWithList: inline, isFinding: false) == nil)
        await model.refreshHistory()
        #expect(scroll.pendingCommand(in: model, controlsScrollWithList: inline, isFinding: false) == nil)
    }

    @Test func uncachedOpaqueCatalogRowsReceiveTheirExactSavedResumeButNotOtherSeasons() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        for (id, season, time) in [("saved", 2, 45.0), ("other-season", 1, 80.0)] {
            try await database.saveWatchHistory(WatchHistory(id: id, mediaId: "show", episodeId: "show-s\(season)e19",
                title: "Show", progress: time, duration: 120, watchedAt: .now, isCompleted: false))
        }
        let episode = browserEpisode(2, 19, id: "opaque-catalog-19")
        let exactOnly = try await database.fetchEpisodePlaybackStates(mediaId: "show", episodeIDs: [episode.id])
        #expect(exactOnly.isEmpty)
        let model = PlayerEpisodeBrowserModel(preferredSeason: 2, makeCatalog: {
            PlayerEpisodeCatalog(episodes: { _ in [episode] }, seasons: { [browserSeason(2)] })
        }, loadHistory: { rows in
            try await database.fetchEpisodePlaybackStates(mediaId: "show", episodeIDs: rows.map(\.id), catalogEpisodes: rows)
        })
        await model.load()
        #expect(model.watchStates[episode.id]?.progress == 45)
        #expect(PlayerEpisodeBrowserModel.primaryAction(model.watchStates[episode.id]) == "Resume")
        #expect(PlayerEpisodeBrowserModel.primaryAction(nil) == "Play")
    }

    @Test func aConfirmedOpaquePlayingEpisodeRemainsTheJumpTargetAcrossSeasonChanges() async {
        let onScreen = browserEpisode(2, 3, id: "playing-opaque")
        let wrongReuse = browserEpisode(1, 4, id: onScreen.id)
        let sameNumber = browserEpisode(1, 3)
        let alias = browserEpisode(2, 3, id: "new-provider")
        let model = PlayerEpisodeBrowserModel(preferredSeason: 2, currentEpisodeID: onScreen.id, makeCatalog: {
            PlayerEpisodeCatalog(episodes: { $0 == 2 ? [onScreen] : [sameNumber, wrongReuse] },
                                 seasons: { [browserSeason(1), browserSeason(2)] })
        }, loadHistory: { _ in [:] })
        await model.load()
        #expect(model.playingEpisode == onScreen && model.jumpToPlayingSeason == 2)
        await model.selectSeason(1)
        #expect(model.episodes == [sameNumber] && model.playingEpisode == nil)
        #expect(model.confirmedPlayingEpisode?.displayTitle == onScreen.displayTitle)
        #expect(model.jumpToPlayingSeason == 2)
        #expect(!model.isPlaying(sameNumber) && model.isPlaying(alias))
        await model.selectSeason(2)
        #expect(model.playingEpisode == onScreen)
    }

    @Test func theExactCachedEpisodeOpensTheCorrectSeasonWithoutAPlaybackRecoveryLink() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        var cached = browserEpisode(4, 3, id: "episode-omdb-tt1000023")
        cached.title = "The season that was playing"
        try await db.saveEpisodes([cached, browserEpisode(1, 3, id: "neighbor")])
        let id = "episode-imdb-TT1000023"
        let alias = browserEpisode(4, 3, id: "provider-b-opaque")
        let model = PlayerEpisodeBrowserModel(preferredSeason: 1, currentEpisodeID: id, makeCatalog: {
            PlayerEpisodeCatalog(episodes: { $0 == 4 ? [alias] : [browserEpisode($0, 3)] },
                                 seasons: { [browserSeason(1), browserSeason(4)] })
        }, loadCachedPlayingEpisode: { try await db.fetchCachedEpisode(mediaId: "show", episodeId: id) },
           loadHistory: { _ in [:] })
        await model.load()
        #expect(model.selectedSeason == 4 && model.playingEpisode == alias)
        await model.selectSeason(1)
        #expect(model.jumpToPlayingSeason == 4 && model.confirmedPlayingEpisode?.seasonNumber == 4)
        let rejectsForeign = PlayerEpisodeBrowserModel(preferredSeason: 1, currentEpisodeID: id, makeCatalog: {
            PlayerEpisodeCatalog(episodes: { [browserEpisode($0, 3)] }, seasons: { [browserSeason(1), browserSeason(4)] })
        }, loadCachedPlayingEpisode: { try await db.fetchCachedEpisode(mediaId: "other-series", episodeId: id) },
           loadHistory: { _ in [:] })
        await rejectsForeign.load()
        #expect(rejectsForeign.selectedSeason == 1 && rejectsForeign.playingSeason == nil)
    }

    @Test(arguments: [false, true])
    func seasonChoicesArriveBeforeThePlayingEpisodeCache(_ picksAnotherSeason: Bool) async throws {
        let gate = BrowserEpisodeGate()
        defer { Task { await gate.release() } }
        let cached = browserEpisode(3, 3, id: "current-opaque")
        let currentAlias = browserEpisode(3, 3, id: "catalog-s3e3")
        let row = browserEpisode(2, 5)
        var reads: [Int] = []
        let seasons = [2, 3].map(browserSeason)
        let model = PlayerEpisodeBrowserModel(preferredSeason: 2, currentEpisodeID: cached.id, makeCatalog: {
            PlayerEpisodeCatalog(episodes: { season in
                reads.append(season)
                return season == 2 ? [row] : [currentAlias]
            }, seasons: { seasons })
        }, loadCachedPlayingEpisode: {
            _ = await gate.wait()
            return cached
        }, loadHistory: { _ in [:] })
        let loading = Task { await model.load() }
        for _ in 0..<100 {
            if await gate.entered, !model.seasons.isEmpty { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await gate.entered)
        #expect(model.seasons == seasons)
        #expect(model.selectedSeason == nil && reads.isEmpty)
        #expect(model.isCheckingPlayingEpisode)
        #if canImport(UIKit)
        try renderWaitingSeasonGuide(model)
        #endif
        if picksAnotherSeason {
            await model.selectSeason(2)
            #expect(model.phase == .loaded && model.episodes == [row] && reads == [2])
            #expect(!model.canChooseCatalogEpisode(row))
            #expect(!model.canChooseCatalogEpisode(row, choice: .startOver))
        }
        await gate.release()
        await loading.value
        #expect(model.confirmedPlayingEpisode?.seasonNumber == 3)
        #expect(model.jumpToPlayingSeason == 3)
        #expect(!model.isCheckingPlayingEpisode)
        if picksAnotherSeason {
            #expect(model.selectedSeason == 2 && reads == [2])
            #expect(model.canChooseCatalogEpisode(row))
        } else {
            #expect(model.selectedSeason == 3 && reads == [3])
            #expect(model.playingEpisode == currentAlias)
            #expect(!model.canChooseCatalogEpisode(currentAlias))
            #expect(!model.canChooseCatalogEpisode(currentAlias, choice: .startOver))
        }
    }

    @Test func aSingleSeasonDoesNotWaitToShowItsEpisodesAndRejectsAReusedPlayingID() async throws {
        let gate = BrowserEpisodeGate()
        defer { Task { await gate.release() } }
        let cached = browserEpisode(3, 3, id: "current-opaque")
        let incorrect = browserEpisode(3, 2, id: cached.id)
        let current = browserEpisode(3, 3, id: "catalog-s3e3")
        let next = browserEpisode(3, 4)
        let model = PlayerEpisodeBrowserModel(preferredSeason: nil, currentEpisodeID: cached.id, makeCatalog: {
            PlayerEpisodeCatalog(episodes: { _ in [incorrect, current, next] }, seasons: { [browserSeason(3)] })
        }, loadCachedPlayingEpisode: { _ = await gate.wait(); return cached }, loadHistory: { _ in [:] })
        let loading = Task { await model.load() }
        for _ in 0..<100 {
            if await gate.entered, model.phase == .loaded { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(model.selectedSeason == 3 && model.episodes.contains(next))
        #expect(model.historyAvailability == .confirmed && model.isCheckingPlayingEpisode)
        #expect(model.playingEpisode == nil && model.jumpToPlayingSeason == nil)
        #expect(!model.canChooseCatalogEpisode(next))
        await gate.release()
        await loading.value
        #expect(model.playingEpisode == current && model.episodes == [current, next])
        #expect(!model.canChooseCatalogEpisode(current) && model.canChooseCatalogEpisode(next))
    }

    @Test func retiredPlayingIdentityCannotUngateOrRelocateAReopenedGuide() async throws {
        let old = BrowserEpisodeGate(), reopened = BrowserEpisodeGate()
        defer { Task { await old.release(); await reopened.release() } }
        let current = browserEpisode(3, 3, id: "current-opaque"), row = browserEpisode(2, 5)
        var reads = 0
        let model = PlayerEpisodeBrowserModel(preferredSeason: 2, currentEpisodeID: current.id, makeCatalog: {
            PlayerEpisodeCatalog(episodes: { _ in [row] }, seasons: { [2, 3, 4].map(browserSeason) })
        }, loadCachedPlayingEpisode: {
            reads += 1
            if reads == 1 {
                _ = await old.wait()
                return browserEpisode(4, 2, id: current.id)
            }
            _ = await reopened.wait()
            return current
        }, loadHistory: { _ in [:] })
        let loading = Task { await model.load() }
        for _ in 0..<100 {
            if await old.entered, !model.seasons.isEmpty { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        await model.selectSeason(2)
        model.cancel()
        model.identifyPlayingEpisodeIfNeeded()
        for _ in 0..<100 where !(await reopened.entered) { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await reopened.entered)
        await old.release()
        await loading.value
        #expect(model.isCheckingPlayingEpisode && model.confirmedPlayingEpisode == nil)
        #expect(model.selectedSeason == 2 && !model.canChooseCatalogEpisode(row))
        await reopened.release()
        for _ in 0..<100 where model.isCheckingPlayingEpisode { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.confirmedPlayingEpisode == current && model.jumpToPlayingSeason == 3)
        #expect(model.episodes == [row] && model.canChooseCatalogEpisode(row))
    }

    #if canImport(UIKit)
    private func renderWaitingSeasonGuide(_ model: PlayerEpisodeBrowserModel) throws {
        guard let output = ProcessInfo.processInfo.environment["VPSTUDIO_RESUME_GEOMETRY_OUTPUT"] else { return }
        let guide = EpisodeSeasonGuide(seasons: model.seasons, selectedNumber: model.selectedSeason)
        #expect(guide.selected == nil && guide.allowsSelection(2) && guide.allowsSelection(3))
        for (name, size) in [("regular", DynamicTypeSize.large), ("largest", .accessibility5)] {
            #expect(guide.presentation(atAccessibilitySize: size.isAccessibilitySize) == .picker)
            let view = VStack(alignment: .leading, spacing: 12) {
                // ImageRenderer can't draw the platform Menu. Use its
                // production label with the same actual selection.
                EpisodeSeasonMenuLabel(season: guide.selected, showsIndicator: true)
                PlayerEpisodeIdentityNotice()
            }
            .padding(16).frame(width: 440)
            .background(Color.black)
            .environment(\.dynamicTypeSize, size)
            .environment(\.colorScheme, .dark)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let image = try #require(renderer.uiImage?.pngData())
            try image.write(to: URL(fileURLWithPath: output).appendingPathComponent("\(name)-season-identity.png"))
        }
    }
    #endif

    @Test func anUnavailablePlayingRowDoesNotPretendToBeAnInSeasonScrollTarget() async {
        var returnedEpisode = true
        let playing = browserEpisode(2, 3, id: "exact")
        let model = PlayerEpisodeBrowserModel(preferredSeason: 2, currentEpisodeID: playing.id, makeCatalog: {
            let rows = returnedEpisode ? [playing] : [browserEpisode(2, 1)]
            return PlayerEpisodeCatalog(episodes: { _ in rows }, seasons: { [browserSeason(2)] })
        }, loadHistory: { _ in [:] })
        await model.load()
        #expect(model.jumpToPlayingSeason == 2)
        returnedEpisode = false
        await model.load()
        #expect(model.confirmedPlayingEpisode == playing)
        #expect(model.playingEpisode == nil && model.jumpToPlayingSeason == nil)
    }

    @Test func restartIsOnlyOfferedForAnEligibleCheckpointAndChangesThePlaybackIntent() {
        var state = WatchHistory(id: "saved", mediaId: "show", episodeId: "show-s1e20", title: "Show",
            progress: 45, duration: 120, watchedAt: .now, isCompleted: false)
        #expect(PlayerEpisodeBrowserModel.offersRestart(state))
        #expect(PlayerEpisodeBrowserModel.playbackChoice(state) == .resume)
        #expect(PlayerEpisodeBrowserModel.playbackChoice(state, restarting: true) == .startOver)

        state.isCompleted = true
        #expect(!PlayerEpisodeBrowserModel.offersRestart(state))
        #expect(PlayerEpisodeBrowserModel.primaryAction(state) == "Play Again")
        #expect(PlayerEpisodeBrowserModel.playbackChoice(state) == .startOver)

        state.isCompleted = false
        state.progress = 0
        #expect(!PlayerEpisodeBrowserModel.offersRestart(state))
        #expect(!PlayerEpisodeBrowserModel.offersRestart(nil))
        #expect(PlayerEpisodeBrowserModel.primaryAction(state) == "Play")
    }

    @Test func latestProgressReadIsEpisodeScopedChunkedAndReadOnly() async throws {
        let database = try DatabaseManager(inMemoryNamed: "episode-browser-\(UUID().uuidString)")
        try await database.migrate()
        try await database.saveWatchHistory(WatchHistory(id: "completed", mediaId: "show", episodeId: "ep-1", title: "Show",
            progress: 120, duration: 120, watchedAt: Date(timeIntervalSince1970: 100), isCompleted: true))
        for number in 1...270 {
            try await database.saveWatchHistory(WatchHistory(id: "row-\(number)", mediaId: "show", episodeId: "ep-\(number)",
                title: "Show", progress: 45, duration: 120, watchedAt: Date(timeIntervalSince1970: 200), isCompleted: false))
        }
        try await database.saveWatchHistory(WatchHistory(id: "foreign", mediaId: "other", episodeId: "ep-1", title: "Other",
            progress: 70, duration: 120, watchedAt: .now, isCompleted: false))
        let before = try await database.fetchWatchHistory(limit: 1000)
        let states = try await database.fetchEpisodePlaybackStates(mediaId: "show", episodeIDs: (1...270).map { "ep-\($0)" } + ["ep-1", ""])
        #expect(states.count == 270)
        #expect(states["ep-1"]?.progress == 45 && states["ep-1"]?.isCompleted == false)
        #expect(try await database.fetchEpisodePlaybackStates(mediaId: "show", episodeIDs: []).isEmpty)
        #expect(try await database.fetchWatchHistory(limit: 1000) == before)
    }
}
