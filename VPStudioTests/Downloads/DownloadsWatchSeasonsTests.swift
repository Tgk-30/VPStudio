import Foundation
import SwiftUI
import Testing
#if os(visionOS)
import UIKit
#endif
@testable import VPStudio

@Suite("Season navigation for downloaded shows")
@MainActor
struct DownloadsWatchSeasonsTests {
    private var files: [DownloadTask] {
        [task("special", season: 0, episode: 1),
         task("s1e1", season: 1, episode: 1),
         task("s2e3-main", season: 2, episode: 3),
         task("s2e3-alternate", season: 2, episode: 3),
         task("s2e4", season: 2, episode: 4),
         task("s11e2", season: 11, episode: 2),
         task("unsorted", season: nil, episode: nil),
         task("not-ready", season: 12, episode: 4, status: .paused)]
    }

    @Test func theShelfShowsOneSeasonAndKeepsBothVersionsOfTheExactEpisode() throws {
        let ready = try readyFiles(matching: "")
        let initial = DownloadWatchSeasonSlice(tasks: ready, preferred: nil, groupsBySeason: true)
        #expect(initial.options.map(\.id) == [.numbered(1), .numbered(2), .numbered(11), .numbered(0), .other])
        #expect(initial.options.map(\.fileCount) == [1, 3, 1, 1, 1])
        #expect(initial.visibleTasks.map(\.id) == ["s1e1"])

        let picked = DownloadWatchSeasonSlice(tasks: ready, preferred: .numbered(2), groupsBySeason: true)
        #expect(picked.selected?.id == .numbered(2))
        #expect(picked.visibleTasks == Array(ready[2...4]))
        #expect(picked.visibleTasks.prefix(2).allSatisfy { $0.episodeId == "show-s2e3" })
        #expect(Set(picked.visibleTasks.prefix(2).map(\.destinationPath)).count == 2)
        #expect(DownloadWatchSeasonSlice(tasks: ready, preferred: .other, groupsBySeason: true)
            .visibleTasks.map(\.id) == ["unsorted"])
    }

    @Test func selectingASeasonDoesNotScopeSearchOrEraseTheRememberedChoice() throws {
        let workspace = DownloadsBrowseWorkspace()
        workspace.selectWatchSeason(.numbered(2), for: "show")
        workspace.updateWatchSearch("northern pass")
        let acrossSeasons = try readyFiles(matching: workspace.watchSearch)
        let search = DownloadWatchSeasonSlice(tasks: acrossSeasons, preferred: workspace.watchSeason(for: "show"),
                                             groupsBySeason: false)
        #expect(search.options.isEmpty && search.selected == nil)
        #expect(search.visibleTasks == acrossSeasons)
        workspace.updateWatchSearch("Northern Pass S11E02")
        let exact = try readyFiles(matching: workspace.watchSearch)
        #expect(exact.map(\.id) == ["s11e2"])
        workspace.updateWatchSearch("")
        #expect(workspace.watchSeason(for: "show") == .numbered(2))
    }

    @Test func theChoiceAndTitleScrollAnchorSurviveAReplacementWindow() {
        let workspace = DownloadsBrowseWorkspace()
        let start = UUID()
        let targets: [DownloadWatchScrollTarget] = [.top, .title("first"), .title("show"), .title("next")]
        let scope = workspace.watchScope
        _ = workspace.watchViewport.attach(owner: start, scope: scope, targets: targets)
        workspace.watchViewport.rememberVisible([.title("show")], owner: start)
        workspace.selectWatchSeason(.numbered(11), for: "show")
        workspace.selectWatchSeason(.other, for: "next")
        workspace.watchViewport.detach(owner: start)
        #expect(workspace.watchScope == scope)
        #expect(workspace.watchViewport.attach(owner: UUID(), scope: scope, targets: targets) == .title("show"))
        #expect(workspace.watchSeason(for: "show") == .numbered(11))
        #expect(workspace.watchSeason(for: "next") == .other)
        workspace.clearWatchState()
        #expect(workspace.watchSeason(for: "show") == nil && workspace.watchSeason(for: "next") == nil)
    }

    @Test func aMissingSeasonFallsBackWithoutHidingSpecialsOrAOneSeasonShow() throws {
        let ready = try readyFiles(matching: "")
        let new = ready.filter { $0.seasonNumber != 2 }
        let fallback = DownloadWatchSeasonSlice(tasks: new, preferred: .numbered(2), groupsBySeason: true)
        #expect(fallback.selected?.id == .numbered(1))
        let specialsAndLegacy = new.filter { ($0.seasonNumber ?? 0) == 0 }
        let onlySpecialsAndLegacy = DownloadWatchSeasonSlice(tasks: specialsAndLegacy, preferred: nil, groupsBySeason: true)
        #expect(onlySpecialsAndLegacy.selected?.id == .numbered(0))
        #expect(onlySpecialsAndLegacy.options.map(\.id.title) == ["Specials", "Other episodes"])
        let one = ready.filter { $0.seasonNumber == 2 }
        let onlyOneSeason = DownloadWatchSeasonSlice(tasks: one, preferred: .numbered(1), groupsBySeason: true)
        #expect(onlyOneSeason.selected == nil && onlyOneSeason.options.isEmpty && onlyOneSeason.visibleTasks == one)
    }

    #if !VPSTUDIO_DOWNLOAD_ACTIVITY_SEASON_BASELINE
    @Test func seriesActivityFollowsTheExactVisibleCopyAndNeverOverridesAnAvailableChoice() throws {
        let rows = Array(try readyFiles(matching: ""))
        let older = rows[1]
        let inProgress = rows[2]
        let next = rows[5]
        let now = Date(timeIntervalSince1970: 1_796_100_000)
        func activity(_ task: DownloadTask, at date: Date) throws -> DownloadWatchResume {
            let id = try #require(task.episodeId)
            let episode = Episode(id: id, mediaId: task.mediaId,
                seasonNumber: try #require(task.seasonNumber), episodeNumber: try #require(task.episodeNumber))
            let history = WatchHistory(id: task.id, mediaId: task.mediaId, episodeId: id,
                title: task.mediaTitle, progress: 30, duration: 120, watchedAt: date, isCompleted: false)
            return .init(task: task, title: task.mediaTitle, episode: episode, time: 30, duration: 120,
                         savedFrame: nil, checkpoint: history)
        }
        let resumes = [older.id: try activity(older, at: now.addingTimeInterval(-60)),
                       inProgress.id: try activity(inProgress, at: now)]
        let nextEpisode = try #require(try activity(next, at: now).episode)
        let offer = DownloadWatchSuggestion.playNext(.init(task: next, title: next.mediaTitle, episode: nextEpisode,
            completion: .init(id: "finished", mediaId: next.mediaId, episodeId: "s10e8", title: next.mediaTitle,
                              progress: 120, duration: 120, watchedAt: now.addingTimeInterval(60), isCompleted: true)))
        func slice(_ tasks: [DownloadTask], chosen: DownloadWatchSeason? = nil, grouped: Bool = true,
                   headline: DownloadWatchSuggestion? = nil) -> DownloadWatchSeasonSlice {
            .init(tasks: tasks, preferred: chosen, groupsBySeason: grouped,
                  activitySeason: DownloadWatchSeasonSlice.seasonFromActivity(in: tasks, resumes: resumes, headline: headline))
        }
        #expect(slice(rows).selected?.id == .numbered(2))
        #expect(slice(rows, headline: offer).selected?.id == .numbered(11))
        #expect(slice(rows, chosen: .numbered(1), headline: offer).selected?.id == .numbered(1))
        #expect(slice(rows, chosen: .numbered(4), headline: offer).selected?.id == .numbered(11))
        #expect(slice(rows, grouped: false, headline: offer).visibleTasks == rows)
        // Filtered-out or replaced copies (including under the same ID)
        // can't steer the season of the current collection.
        #expect(slice(rows.filter { $0.id != next.id }, headline: offer).selected?.id == .numbered(2))
        var replacement = inProgress
        replacement.destinationPath = "/fixture/new-edition.mp4"
        let filtered = rows.map { $0.id == inProgress.id ? replacement : $0 }.filter { $0.id != next.id }
        #expect(slice(filtered, headline: offer).selected?.id == .numbered(1))
    }
    #endif

    #if os(visionOS)
    @Test func productionPickerAndChoicesRenderAtStandardAndLargestText() throws {
        guard let path = ProcessInfo.processInfo.environment["VPSTUDIO_TEST_DOWNLOADS_SEASONS_RENDER"] else { return }
        let out = URL(fileURLWithPath: path, isDirectory: true)
        let season = DownloadWatchSeasonSlice(tasks: try readyFiles(matching: ""), preferred: .numbered(2), groupsBySeason: true)
        let selected = try #require(season.selected)
        let states: [(String, DynamicTypeSize)] = [("standard", .large), ("largest", .accessibility5)]
        for (suffix, typeSize) in states {
            let picker = DownloadWatchSeasonPicker(title: "Northern Pass", current: selected, options: season.options) { _ in }
            let choices = DownloadWatchSeasonChoices(options: season.options, selected: selected.id) { _ in }
            let moved = DownloadWatchSeasonChoices(options: season.options, selected: .numbered(11)) { _ in }
            try render(picker, size: typeSize, to: out.appending(path: "picker-\(suffix).png"))
            try render(choices, size: typeSize, to: out.appending(path: "choices-\(suffix).png"))
            try render(moved, size: typeSize, to: out.appending(path: "changed-\(suffix).png"))
        }
    }

    private func render(_ view: some View, size: DynamicTypeSize, to url: URL) throws {
        let renderer = ImageRenderer(content: view
            .frame(width: 350, alignment: .leading)
            .padding(14)
            .background(Color(red: 0.075, green: 0.080, blue: 0.105))
            .environment(\.dynamicTypeSize, size)
            .environment(\.colorScheme, .dark))
        renderer.scale = 2
        let image = try #require(renderer.uiImage)
        try #require(image.pngData()).write(to: url)
    }
    #endif

    private func readyFiles(matching query: String) throws -> [DownloadTask] {
        let group = DownloadMediaGroup(mediaId: "show", mediaTitle: "Northern Pass", mediaType: "series",
                                       posterPath: nil, tasks: files)
        return try #require(DownloadWatchCatalog.readyGroups(in: [group], matching: .init(query)).first).tasks
    }

    private func task(_ id: String, season: Int?, episode: Int?, status: DownloadStatus = .completed) -> DownloadTask {
        let episodeID = season.flatMap { number in episode.map { "show-s\(number)e\($0)" } }
        return DownloadTask(id: id, mediaId: "show", episodeId: episodeID, fileName: "\(id).mp4", status: status,
                            bytesWritten: 8, destinationPath: "/fixture/\(id).mp4", mediaTitle: "Northern Pass",
                            mediaType: "series", seasonNumber: season, episodeNumber: episode)
    }
}
