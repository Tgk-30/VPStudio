import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@MainActor
@Suite("YAWF player episode guide visits")
struct YAWFPlayerGuideVisitTests {
    private let seasons = (4...6).map { Season(id: $0, seasonNumber: $0, name: "Season \($0)", episodeCount: 3) }
    private let playing = Episode(id: "88-s4e2", mediaId: "tmdb-88", seasonNumber: 4, episodeNumber: 2)
    private let visited = Episode(id: "88-s5e1", mediaId: "tmdb-88", seasonNumber: 5, episodeNumber: 1,
        title: "A Lantern Across the Bay", airDate: "2025-03-02")

    @Test(arguments: [false, true])
    func reopenUsesTheLastNonemptySeasonInsteadOfAnUnconfirmedVisit(empty: Bool) async throws {
        let guide = YAWFPlayerEpisodeGuideWorkspace()
        var committed: [Int] = []
        await guide.loadSeasons(preferred: playing.seasonNumber, ownsGuide: { true }) { seasons }
        guide.chooseSeason(visited.seasonNumber)
        let visitedRead = try #require(guide.pendingEpisodesRead)
        await guide.loadEpisodesIfNeeded(visitedRead, ownsGuide: { true }, rememberSeason: { committed.append($0) }) { [visited] }
        #expect(committed == [5] && guide.episodes == [visited])

        guide.chooseSeason(6)
        let unsuccessful = try #require(guide.pendingEpisodesRead)
        await guide.loadEpisodesIfNeeded(unsuccessful, ownsGuide: { true }, rememberSeason: { committed.append($0) }) {
            if empty { return [] }
            throw URLError(.timedOut)
        }
        #expect(committed == [5] && guide.season == 6)
        #expect(guide.episodesRecovery == unsuccessful)

        let reopened = YAWFPlayerEpisodeGuideWorkspace()
        let index = try #require(reopened.pendingSeasonsRead)
        await reopened.loadSeasonsIfNeeded(index, preferred: playing.seasonNumber, visited: committed.last,
            ownsGuide: { true }) { seasons }
        #expect(reopened.season == 5 && reopened.episodes == nil)
        let refreshed = try #require(reopened.pendingEpisodesRead)
        #expect(refreshed.number == visited.seasonNumber && refreshed != visitedRead)
        await reopened.loadEpisodesIfNeeded(refreshed, ownsGuide: { true }) { [visited] }
        #expect(reopened.episodes == [visited])
        #expect(reopened.goToPlaying(playing) == .queued)
        #expect(reopened.season == 4)
    }

    @Test func aLateReadFromADismissedGuideDoesNotPublishAVisit() async throws {
        let guide = YAWFPlayerEpisodeGuideWorkspace()
        await guide.loadSeasons(preferred: 4, ownsGuide: { true }) { seasons }
        guide.chooseSeason(5)
        let read = try #require(guide.pendingEpisodesRead)
        var ownsPanel = true
        var committed: [Int] = []
        await guide.loadEpisodesIfNeeded(read, ownsGuide: { ownsPanel }, rememberSeason: { committed.append($0) }) {
            await Task.yield()
            ownsPanel = false
            return [visited]
        }
        #expect(guide.episodes == nil && committed.isEmpty)
    }

    @Test func anUnlistedBookmarkFallsBackToThePlayingSeason() async {
        let guide = YAWFPlayerEpisodeGuideWorkspace()
        await guide.loadSeasons(preferred: 4, visited: 5, ownsGuide: { true }) { seasons.filter { $0.seasonNumber != 5 } }
        #expect(guide.season == 4)
    }

    @Test func aVisitIsBoundToTheLiveServerEpisodeAndDataGeneration() {
        let session = UUID(), authorizedEpisode = UUID()
        let here = YAWFPlayerEpisodeGuideVisit.Scope(playerSessionID: session, authorizedEpisodeID: authorizedEpisode, dataGeneration: 11)
        let visit = YAWFPlayerEpisodeGuideVisit(scope: here, season: 5)
        #expect(visit.season(in: here) == 5)
        #expect(visit.season(in: .init(playerSessionID: UUID(), authorizedEpisodeID: authorizedEpisode, dataGeneration: 11)) == nil)
        #expect(visit.season(in: .init(playerSessionID: session, authorizedEpisodeID: UUID(), dataGeneration: 11)) == nil)
        #expect(visit.season(in: .init(playerSessionID: session, authorizedEpisodeID: authorizedEpisode, dataGeneration: 12)) == nil)
    }

    @Test func playerRetainsOnlyTheSeasonAndFencesItsPublication() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let player = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let panel = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/YAWFPlayerNextPanel.swift"), encoding: .utf8)
        let invalidation = try #require(player.range(of: "private func invalidateServerNextAuthority()"))
        let end = try #require(player.range(of: "private var windowedServerNextPanel", range: invalidation.upperBound..<player.endIndex))
        #expect(player[invalidation.upperBound..<end.lowerBound].contains("serverNextGuideVisit = nil"))
        #expect(player.contains("visitedSeason: serverNextGuideVisit?.season(in: context.guideVisitScope)"))
        let publication = try #require(player.range(of: "rememberSeason: { season in"))
        let done = try #require(player.range(of: "onDone:", range: publication.upperBound..<player.endIndex))
        let callback = player[publication.upperBound..<done.lowerBound]
        #expect(callback.contains("guard ownsServerNext(panel) else { return }"))
        #expect(callback.contains("serverNextGuideVisit = .init(scope: panel.context.guideVisitScope, season: season)"))
        #expect(panel.contains("visited: visitedSeason, ownsGuide: { ownsGuide }"))
        #expect(panel.contains("ownsGuide: { ownsGuide }, rememberSeason: rememberSeason"))
    }

    private var rows: [Episode] {
        ["Coming Home", "The Last Train", "The Lanterns Across the Bay", "Night Crossing"].enumerated().map {
            Episode(id: "88-s4e\($0.offset + 1)", mediaId: "tmdb-88", seasonNumber: 4, episodeNumber: $0.offset + 1,
                title: $0.element, airDate: "2025-03-02", runtime: 30)
        }
    }

    private func entry(_ episode: Episode, media: String = "tmdb-88", date: Double = 1,
                       position: Double = 1800, duration: Double? = 1800, completed: Bool = true) -> YAWFViewingHistory.Entry {
        .init(id: .init(media: media, episode: episode.id), title: "Northern Passage", type: .series, year: nil,
              coordinate: .init(episodeID: episode.id), watchedAt: Date(timeIntervalSince1970: date),
              position: position, duration: duration, completed: completed)
    }

    private func progress(_ entries: [YAWFViewingHistory.Entry]) throws -> YAWFPlayerGuideProgress {
        let catalog = try #require(YAWFDetailResumeCatalog(verified: .init(id: "tt8088888", type: .series,
            title: "Northern Passage", year: nil, posterPath: nil, backdropPath: nil, tmdbId: 88)))
        return .init(catalog: catalog, entries: entries)
    }

    private func loadedGuide(_ episodes: [Episode]) async -> YAWFPlayerEpisodeGuideWorkspace {
        let guide = YAWFPlayerEpisodeGuideWorkspace()
        await guide.loadSeasons(preferred: 4, ownsGuide: { true }) {
            [Season(id: 4, seasonNumber: 4, name: "Season 4", episodeCount: episodes.count)]
        }
        await guide.loadEpisodes(4, ownsGuide: { true }) { episodes }
        await guide.loadProgress(ownsGuide: { true }) {
            try progress([entry(episodes[0]), entry(episodes[1]), entry(episodes[2]),
                entry(episodes[2], media: "tt8088888", date: 2, position: 450, completed: false), entry(visited)])
        }
        return guide
    }

    @Test func hidingWatchedKeepsTheCurrentEpisodeAndRewatchAndRejectsHiddenRows() async throws {
        let today = try #require(ReleaseCalendarDay(rawValue: "2026-12-14"))
        let episodes = rows
        let guide = await loadedGuide(episodes)
        let hide = try #require(guide.watchFilter(for: playing, today: today))
        guide.toggleWatched(hide, playing: playing, today: today)
        guide.toggleWatched(hide, playing: playing, today: today)
        #expect(guide.find.matches == Array(episodes.dropFirst()))
        #expect(!guide.ownsDisplayedEpisode(episodes[0]) && guide.ownsDisplayedEpisode(episodes[2]))
        #expect(guide.goToPlaying(playing) == .queued)
        #expect(guide.playingJumpCommand(for: playing)?.hasExactRow == true)
        guide.openFinder()
        guide.editFinder("S04E01")
        #expect(guide.find.hasOnlyHiddenWatchedMatches && !guide.find.isEmptySeason)
        guide.editFinder("S04E09")
        #expect(!guide.find.hasOnlyHiddenWatchedMatches && guide.find.matches == [])
        guide.editFinder("Coming Home")
        let show = try #require(guide.watchFilter(for: playing, today: today))
        guide.toggleWatched(show, playing: playing, today: today)
        #expect(guide.findText == "Coming Home" && guide.find.matches == [episodes[0]])
        #expect(guide.ownsDisplayedEpisode(episodes[0]) && guide.pendingEpisodesRead == nil)
    }

    @Test func filterIsScopedToTheLoadedSeasonAndVerifiedReleasedHistory() async throws {
        let today = try #require(ReleaseCalendarDay(rawValue: "2026-12-14"))
        let guide = YAWFPlayerEpisodeGuideWorkspace()
        var future = rows[0]
        future.airDate = "2099-01-01"
        await guide.loadSeasons(preferred: 4, ownsGuide: { true }) { seasons }
        await guide.loadEpisodes(4, ownsGuide: { true }) { [future, playing] }
        await guide.loadProgress(ownsGuide: { true }) { throw URLError(.timedOut) }
        #expect(guide.watchFilter(for: playing, today: today) == nil && guide.retryProgress())
        await guide.loadProgress(ownsGuide: { true }) { try progress([entry(playing), entry(future), entry(visited)]) }
        #expect(guide.watchFilter(for: playing, today: today) == nil)
        guide.openFinder()
        guide.editFinder("S05E01")
        guide.followFinder(try #require(guide.find.seasonOffer))
        await guide.loadEpisodes(5, ownsGuide: { true }) { [visited] }
        let hide = try #require(guide.watchFilter(for: playing, today: today))
        guide.toggleWatched(hide, playing: playing, today: today)
        guide.closeFinder()
        #expect(guide.find.hasOnlyHiddenWatchedMatches && guide.episodesRecovery == nil)
        guide.chooseSeason(4)
        guide.chooseSeason(5)
        await guide.loadEpisodes(5, ownsGuide: { true }) { [visited] }
        guide.toggleWatched(hide, playing: playing, today: today)
        #expect(!guide.find.isHidingWatched && guide.ownsDisplayedEpisode(visited))
    }

    @Test func progressRailUsesOnlyTheExactNewerUnfinishedCopy() throws {
        let today = try #require(ReleaseCalendarDay(rawValue: "2026-12-14"))
        let episode = rows[2]
        func mark(duration: Double?, date: Double = 2) throws -> YAWFPlayerGuideProgress.Mark? {
            try progress([entry(episode), entry(episode, media: "tt8088888", date: date,
                position: 450, duration: duration, completed: false)]).mark(for: episode)
        }
        let expected = try #require(try mark(duration: 1800))
        #expect(expected.status == .stoppedAt("Stopped at 7:30") && expected.fraction == 0.25)
        let unknown = try #require(try mark(duration: nil))
        #expect(unknown.status == expected.status && unknown.fraction == nil)
        #expect(try mark(duration: 1800, date: 1) == nil)
        let completed = try #require(try mark(duration: 1800, date: 0))
        #expect(completed.status == .watched && completed.fraction == nil)
        var row = YAWFPlayerEpisodeGuideRow(episode: episode, isCurrent: false, today: today,
            progress: expected.status, fraction: expected.fraction) { Issue.record("Unexpected source check") }
        #expect(row.resumeFraction == 0.25)
        row.fraction = .nan
        #expect(row.resumeFraction == nil)
        let current = YAWFPlayerEpisodeGuideRow(episode: episode, isCurrent: true, today: today,
            progress: expected.status, fraction: expected.fraction) { Issue.record("Unexpected source check") }
        #expect(current.resumeFraction == nil)
    }

    @Test func alreadyWatchedChecksVersionsOnlyOnAnExplicitCurrentOffer() async throws {
        let today = try #require(ReleaseCalendarDay(rawValue: "2026-12-14"))
        let workspace = YAWFPlayerNextWorkspace()
        var navigation = YAWFPlayerEpisodeGuideNavigation(tab: .next)
        func offer(_ episode: Episode) async throws -> UUID {
            await workspace.load(ownsPanel: { true }) { .next(.alreadyWatched(episode)) }
            return try #require(workspace.offerID)
        }
        func check(_ episode: Episode, _ id: UUID) -> Bool {
            navigation.checkReplay(episode, offerID: id, in: workspace, current: playing, today: today)
        }
        let next = rows[2]
        let old = try await offer(next)
        let fresh = try await offer(next)
        #expect(!check(next, old) && !check(visited, fresh))
        #expect(check(next, fresh))
        let page = try #require(navigation.sourcesPage)
        #expect(page.episode == next && navigation.versions == .episode(page))
        #expect(!check(next, fresh) && workspace.read?.choices.isEmpty == true)
        workspace.retire()
        let returned = navigation.applySystemPath([])
        #expect(returned && navigation.versions == .next && !check(next, fresh))
        var foreign = next
        foreign.mediaId = "tmdb-301"
        var future = next
        future.airDate = "2099-03-02"
        for rejected in [playing, foreign, future] {
            let id = try await offer(rejected)
            #expect(!check(rejected, id))
        }
        let openerID = try await offer(visited)
        #expect(check(visited, openerID) && navigation.sourcesPage?.episode == visited)
    }

    #if os(visionOS)
    @Test(arguments: [false, true])
    func watchedAndUnfinishedEpisodesStayDistinctInTheGuide(largest: Bool) async throws {
        let today = try #require(ReleaseCalendarDay(rawValue: "2026-12-14"))
        let episodes = rows
        let guide = await loadedGuide(episodes)
        let current = episodes[1]
        let unexpected: () -> Void = { Issue.record("Rendering ran a guide action") }
        let suffix = largest ? "largest" : "standard"
        let width: CGFloat = largest ? 384 : 636
        func capture<V: View>(_ view: V, name: String) throws {
            let surface = VStack(alignment: .leading, spacing: VPSpace.normal) { view }
                .padding(16).frame(width: width, alignment: .leading).background(VPColor.abyss)
                .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
            let renderer = ImageRenderer(content: surface)
            renderer.scale = 1
            let image = try #require(renderer.uiImage)
            #expect(image.size.width == width && image.size.height > 100)
            if let output = ProcessInfo.processInfo.environment["VPSTUDIO_YAWF_GUIDE_VISIT_RENDER"] {
                try #require(image.pngData()).write(to: URL(fileURLWithPath: output)
                    .appendingPathComponent("\(name)-\(suffix).png"))
            }
        }
        func content() -> some View {
            YAWFPlayerEpisodeGuideContent(seasons: guide.seasons, selectedSeason: guide.season, find: guide.find,
                isFinding: guide.findText != nil, searchText: .constant(guide.findText ?? ""), seasonsFailed: false,
                episodesFailed: false, current: current, progress: guide.progress, toggleWatched: unexpected,
                today: today, chooseSeason: { _ in unexpected() }, openFinder: unexpected, closeFinder: unexpected,
                followFinder: { _ in unexpected() }, retrySeasons: unexpected, retryEpisodes: unexpected,
                showEpisode: { _ in unexpected() })
        }
        let hide = try #require(guide.watchFilter(for: current, today: today))
        try capture(content(), name: "all")
        guide.toggleWatched(hide, playing: current, today: today)
        try capture(content(), name: "filtered")
        guide.openFinder()
        guide.editFinder("S04E01")
        try capture(content(), name: "hidden-match")
        let next = YAWFPlayerNextContent(read: .next(.alreadyWatched(episodes[2])), isOpening: false,
            message: nil, retry: unexpected, choose: { _ in unexpected() }, checkReplay: { _ in unexpected() })
        try capture(next, name: "watched-next")
    }

    @Test(arguments: [false, true])
    func theReopenedGuideShowsTheVisitedSeasonAndTheDistinctPlayingEpisode(largest: Bool) async throws {
        let guide = YAWFPlayerEpisodeGuideWorkspace()
        let allSeasons = seasons
        let current = playing
        let row = visited
        await guide.loadSeasons(preferred: current.seasonNumber, visited: row.seasonNumber, ownsGuide: { true }) { allSeasons }
        await guide.loadEpisodes(row.seasonNumber, ownsGuide: { true }) { [row] }
        #expect(guide.season == 5 && guide.ownsDisplayedEpisode(row))
        let today = try #require(ReleaseCalendarDay(rawValue: "2026-12-02"))
        let unexpected: () -> Void = { Issue.record("Layout must not start playback or change the guide") }
        let width: CGFloat = largest ? 440 : 650
        let view = VStack(alignment: .leading, spacing: VPSpace.normal) {
            VPPageHeading(title: "Episode Guide", subtitle: "Now playing · \(current.shortLabel)")
            YAWFPlayerEpisodeGuideContent(seasons: guide.seasons, selectedSeason: guide.season, find: guide.find,
                isFinding: false, searchText: .constant(""), seasonsFailed: guide.seasonsFailed,
                episodesFailed: guide.episodesFailed, current: current, today: today,
                chooseSeason: { _ in unexpected() }, openFinder: unexpected, closeFinder: unexpected,
                followFinder: { _ in unexpected() }, retrySeasons: unexpected, retryEpisodes: unexpected,
                showEpisode: { _ in unexpected() })
        }
        .padding(16).frame(width: width, alignment: .leading).background(VPColor.abyss)
        .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.uiImage)
        #expect(image.size.width == width)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_YAWF_GUIDE_VISIT_RENDER"] {
            try #require(image.pngData()).write(to: URL(fileURLWithPath: output)
                .appendingPathComponent("reopened-\(largest ? "largest" : "standard").png"))
        }
    }
    #endif
}
