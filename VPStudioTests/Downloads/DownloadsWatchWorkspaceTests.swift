import Foundation
import GRDB
import SwiftUI
#if os(visionOS)
import UIKit
#endif
import Testing
@testable import VPStudio

@Suite
struct DownloadsWatchWorkspaceTests {
    @Test @MainActor
    func aDownloadedCutStagesAtTheBeginningWithoutChangingTheCurrentExpandedEngine() async throws {
        let mediaID = "movie-omdb-tt1234591"
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("expanded-cut-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let manager = DownloadManager(database: database, downloadsDirectory: dir, resumePersistedDownloadsOnInit: false)
        let app = AppState(database: database, secretStore: TestSecretStore(), downloadManager: manager)
        try await database.saveMediaItem(MediaItem(id: mediaID, type: .movie, title: "Night Shift"))
        func save(_ id: String, name: String) async throws -> DownloadTask {
            let file = dir.appendingPathComponent(name)
            try Data(repeating: 1, count: 8).write(to: file)
            let task = DownloadTask(id: id, mediaId: mediaID, fileName: name, status: .completed,
                bytesWritten: 8, totalBytes: 8, destinationPath: file.path, mediaTitle: "Night Shift", mediaType: "movie")
            try await database.saveDownloadTask(task)
            return task
        }
        let original = try await save("current", name: "Night Shift.mp4")
        let alternate = try await save("alternate", name: "Night Shift – Director’s Cut.mp4")
        _ = try await save("stereo", name: "Night Shift.SBS.mp4")
        let current = try #require(DownloadPlaybackPolicy.sessionRequest(for: original)?.stream)
        let choices = try await app.playerSavedMovieVersions(mediaID: mediaID, current: current)
        let selected = try #require(choices.first { $0.id == alternate.id })
        try await app.settingsManager.setString(key: SettingsKeys.playerPlaybackMode, value: PlayerPlaybackMode.ksPlayerDirect.rawValue)
        #if VPSTUDIO_EXPANDED_SAVED_MOVIES_BASELINE
        do {
            try await app.confirmPlayerSavedMovieVersion(selected, mediaID: mediaID, mode: .apple,
                requiresAppleExpanded: true, ownsSelection: { true })
        } catch {
            Issue.record("The windowed admission rejects AVPlayer when Direct is saved; Expanded needs its own retained route.")
        }
        #else
        var starts: [TimeInterval] = []
        var commits: [String] = []
        var discards: [String] = []
        try await app.replaceExpandedSavedMovieVersion(selected, mediaID: mediaID, ownsSelection: { true }, prepare: {
            starts.append($0)
            return "verified"
        }, commit: { commits.append($0) }, discard: { discards.append($0) })
        #expect(starts == [0] && commits == ["verified"] && discards.isEmpty)
        #expect(try await app.settingsManager.getString(key: SettingsKeys.playerPlaybackMode) == PlayerPlaybackMode.ksPlayerDirect.rawValue)
        await #expect(throws: PlayerSavedMovieVersion.Failure.self) {
            try await app.confirmPlayerSavedMovieVersion(selected, mediaID: mediaID, mode: .apple,
                requiresAppleExpanded: true, ownsSelection: { true })
        }
        let stereo = try #require(choices.first { $0.id == "stereo" })
        await #expect(throws: PlayerEpisodeContinuationError.sourceUnavailableInExpandedView) {
            try await app.replaceExpandedSavedMovieVersion(stereo, mediaID: mediaID, ownsSelection: { true }, prepare: {
                starts.append($0)
                return "stereo"
            }, commit: { commits.append($0) }, discard: { discards.append($0) })
        }
        #expect(starts == [0])
        var selectionIsCurrent = true
        await #expect(throws: CancellationError.self) {
            try await app.replaceExpandedSavedMovieVersion(selected, mediaID: mediaID,
                ownsSelection: { selectionIsCurrent }, prepare: { _ in
                    selectionIsCurrent = false
                    return "cancelled"
                }, commit: { commits.append($0) }, discard: { discards.append($0) })
        }

        let file = try #require(alternate.destinationURL)
        await #expect(throws: PlayerSavedMovieVersion.Failure.self) {
            try await app.replaceExpandedSavedMovieVersion(selected, mediaID: mediaID, ownsSelection: { true }, prepare: { _ in
                try Data(repeating: 2, count: 8).write(to: file, options: .atomic)
                return "replaced"
            }, commit: { commits.append($0) }, discard: { discards.append($0) })
        }
        let refreshed = try await app.playerSavedMovieVersions(mediaID: mediaID, current: current)
        let checked = try #require(refreshed.first { $0.id == alternate.id })
        await #expect(throws: PlayerSavedMovieVersion.Failure.self) {
            try await app.replaceExpandedSavedMovieVersion(checked, mediaID: mediaID, ownsSelection: { true }, prepare: { _ in
                try await database.deleteDownloadTask(id: alternate.id)
                return "withdrawn"
            }, commit: { commits.append($0) }, discard: { discards.append($0) })
        }
        #expect(commits == ["verified"] && discards == ["cancelled", "replaced", "withdrawn"])
        #expect(FileManager.default.fileExists(atPath: file.path) && app.activePlayerSession == nil)
        #endif
        await manager.shutdownAndAwaitAllJobs()
    }

    @Test @MainActor
    func failedOfflineMovieCanBrowseOnlyOtherIntactVersionsOfTheSameTitle() async throws {
        let mediaID = "movie-omdb-tt1234591"
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("saved-movie-versions-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let manager = DownloadManager(database: database, downloadsDirectory: dir, resumePersistedDownloadsOnInit: false)
        let app = AppState(database: database, secretStore: TestSecretStore(), downloadManager: manager)
        func save(_ id: String, titleID: String? = nil, type: MediaType = .movie, writesFile: Bool = true) async throws -> DownloadTask {
            let file = dir.appendingPathComponent("\(id).mp4")
            if writesFile { try Data(repeating: 1, count: 8).write(to: file) }
            let row = DownloadTask(id: id, mediaId: titleID ?? mediaID, episodeId: type == .series ? "s1e1" : nil,
                fileName: file.lastPathComponent, status: .completed, bytesWritten: 8, totalBytes: 8,
                destinationPath: file.path, mediaTitle: "Night Shift", mediaType: type.rawValue)
            try await database.saveDownloadTask(row)
            return row
        }
        try await database.saveMediaItem(MediaItem(id: mediaID, type: .movie, title: "Night Shift"))
        let old = try await save("failed-cut")
        let kept = try await save("other-cut")
        _ = try await save("missing", writesFile: false)
        _ = try await save("other-title", titleID: "movie-omdb-tt1234592")
        _ = try await save("episode", titleID: "series-omdb-tt1234591", type: .series)
        let current = try #require(DownloadPlaybackPolicy.sessionRequest(for: old)?.stream)
        #if VPSTUDIO_SAVED_MOVIE_VERSIONS_BASELINE
        let recovery = PlayerSourceChoicePolicy.failureContext(state: .failed, currentID: current.id,
            episodeID: nil, queue: [current], scope: .downloadsOnly)
        #expect(recovery != nil, "The failed movie needs an offline version chooser even when only the current file is queued.")
        #else
        let recovery = PlayerSourceChoicePolicy.failureContext(state: .failed, currentID: current.id,
            episodeID: nil, queue: [current], scope: .downloadsOnly, canBrowseSavedMovies: true)
        #expect(recovery != nil)
        #expect(PlayerSourceChoicePolicy.failureContext(state: .failed, currentID: current.id, episodeID: "s1e1",
            queue: [current], scope: .downloadsOnly, canBrowseSavedMovies: true) == nil)
        #expect(PlayerSourceChoicePolicy.failureContext(state: .failed, currentID: current.id, episodeID: nil,
            queue: [current], scope: .cloudTransfer, canBrowseSavedMovies: true) == nil)

        // KSPlayer Direct is the unsaved default; this case starts from AVPlayer.
        try await app.settingsManager.setString(key: SettingsKeys.playerPlaybackMode, value: PlayerPlaybackMode.apple.rawValue)
        let choices = try await app.playerSavedMovieVersions(mediaID: mediaID, current: current)
        #expect(choices.map(\.id) == [kept.id])
        let chosen = try #require(choices.first)
        #expect(chosen.stream.streamURL == kept.destinationURL)
        try await app.confirmPlayerSavedMovieVersion(chosen, mediaID: mediaID, mode: .apple,
            requiresAppleExpanded: true, ownsSelection: { true })
        #expect(app.activePlayerSession == nil)
        await #expect(throws: CancellationError.self) {
            try await app.confirmPlayerSavedMovieVersion(chosen, mediaID: mediaID, mode: .apple,
                requiresAppleExpanded: true, ownsSelection: { false })
        }
        try await app.settingsManager.setString(key: SettingsKeys.playerPlaybackMode, value: PlayerPlaybackMode.ksPlayerDirect.rawValue)
        await #expect(throws: PlayerSavedMovieVersion.Failure.self) {
            try await app.confirmPlayerSavedMovieVersion(chosen, mediaID: mediaID, mode: .apple,
                requiresAppleExpanded: true, ownsSelection: { true })
        }
        try await app.confirmPlayerSavedMovieVersion(chosen, mediaID: mediaID, mode: .ksPlayerDirect,
            requiresAppleExpanded: false, ownsSelection: { true })
        let file = try #require(kept.destinationURL)
        try Data(repeating: 2, count: 8).write(to: file, options: .atomic)
        #expect(!chosen.isIntact)
        await #expect(throws: PlayerSavedMovieVersion.Failure.self) {
            try await app.confirmPlayerSavedMovieVersion(chosen, mediaID: mediaID, mode: .ksPlayerDirect,
                requiresAppleExpanded: false, ownsSelection: { true })
        }
        let refreshed = try #require(try await app.playerSavedMovieVersions(mediaID: mediaID, current: current).first)
        #expect(refreshed.isIntact)
        try await database.deleteDownloadTask(id: kept.id)
        await #expect(throws: PlayerSavedMovieVersion.Failure.self) {
            try await app.confirmPlayerSavedMovieVersion(refreshed, mediaID: mediaID, mode: .ksPlayerDirect,
                requiresAppleExpanded: false, ownsSelection: { true })
        }
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(app.activePlayerSession == nil)
        #endif
        await manager.shutdownAndAwaitAllJobs()
    }

    private func task(_ id: String, season: Int, episode: Int, status: DownloadStatus = .completed,
                      path: String? = nil) -> DownloadTask {
        DownloadTask(id: id, mediaId: "show", episodeId: id, fileName: "episode.mp4", status: status,
                     bytesWritten: 8, destinationPath: path, mediaTitle: "Étoile", mediaType: "series",
                     seasonNumber: season, episodeNumber: episode, episodeTitle: "The Crossing")
    }

    @Test
    func watchIncludesCompletedEpisodesEvenWhenTheirSeriesHasOtherTransfers() throws {
        let rows = [
            task("paused", season: 1, episode: 1, status: .paused, path: "/local/paused.mp4"),
            task("s1e3", season: 1, episode: 3, path: "/local/s1e3.mp4"),
            task("s2e3", season: 2, episode: 3, path: "/local/s2e3.mp4"),
            task("active", season: 2, episode: 4, status: .downloading, path: "/local/partial.mp4"),
            task("failed", season: 2, episode: 5, status: .failed),
            task("missing", season: 2, episode: 6),
        ]
        let group = DownloadMediaGroup(mediaId: "show", mediaTitle: "Étoile", mediaType: "series",
                                       posterPath: "/show.jpg", tasks: rows)
        let ready = try #require(DownloadWatchCatalog.readyGroups(in: [group], matching: .init("")).first)
        #expect(group.hasActiveDownloads)
        #expect(group.tasks == rows)
        #expect(ready.posterPath == group.posterPath)
        #expect(ready.tasks.map(\.id) == ["s1e3", "s2e3"])
        let narrowed = DownloadWatchCatalog.readyGroups(in: [group], matching: .init("ETOILE S02 E03 crossing"))
        #expect(narrowed.flatMap(\.tasks).map(\.id) == ["s2e3"])
        #expect(DownloadWatchCatalog.readyGroups(in: [group], matching: .init("S02E04")).isEmpty)
        #expect(DownloadWatchCatalog.readyGroups(in: [group], matching: .init("S02E06")).isEmpty)
        #expect(DownloadWatchCatalog.readyGroups(in: [group], matching: .init("no results")).isEmpty)
    }

    @Test
    func downloadsFindTheExplicitMembersOfACombinedFileWithoutInventingEpisodes() {
        var combined = task("s2e1", season: 2, episode: 1, path: "/local/bundle.mp4")
        combined.fileName = "Étoile.S02E01E04.H264.mp4"
        var wrong = task("s3e1", season: 3, episode: 1, path: "/local/unmatched.mp4")
        wrong.fileName = combined.fileName
        let group = DownloadMediaGroup(mediaId: "show", mediaTitle: "Étoile", mediaType: "series",
            posterPath: nil, tasks: [combined, wrong])
        func ids(_ query: String) -> [String] {
            DownloadWatchCatalog.readyGroups(in: [group], matching: .init(query)).flatMap(\.tasks).map(\.id)
        }
        #expect(ids("ETOILE S2 E4") == [combined.id])
        #expect(ids("S02E01 S02E04") == [combined.id])
        #expect(ids("S02E03").isEmpty)
        #expect(ids("S03E04").isEmpty)
        #expect(ids("S03E01") == [wrong.id])
        #expect(DownloadWatchCatalog.searchedCombinedEpisode(in: combined, matching: .init("Étoile S2 E4"))
            == .init(season: 2, episode: 4))
        #expect(DownloadWatchCatalog.searchedCombinedEpisode(in: combined, matching: .init("S02E04 S2 E4"))
            == .init(season: 2, episode: 4))
        for query in ["Étoile", "S02E01 S02E04", "S02E03", "S03E04"] {
            #expect(DownloadWatchCatalog.searchedCombinedEpisode(in: combined, matching: .init(query)) == nil)
        }
        #expect(DownloadWatchCatalog.searchedCombinedEpisode(in: wrong, matching: .init("S02E04")) == nil)
        #expect(DownloadWatchCatalog.combinedLabel(for: combined) == "Season 2 · Episodes 1, 4")
        #expect(DownloadWatchCatalog.combinedLabel(for: wrong) == nil)
        #expect(DownloadWatchCatalog.fileCountLabel(1) == "1 saved file")
        #expect(DownloadWatchCatalog.fileCountLabel(3) == "3 saved files")
    }

    @Test @MainActor
    func downloadsSearchUnderstandsSeasonAndEpisodeLabelsWithoutMovingAnEquivalentQuery() throws {
        let workspace = DownloadsBrowseWorkspace()
        var bundle = task("bundle", season: 2, episode: 1, path: "/local/bundle.mp4")
        bundle.fileName = "Bleach.Thousand-Year.Blood.War.2022.S02E01E04.H264.mp4"
        let later = task("forty", season: 2, episode: 40, path: "/local/forty.mp4")
        let otherSeason = task("other", season: 3, episode: 4, path: "/local/other.mp4")
        let group = DownloadMediaGroup(mediaId: "show", mediaTitle: "Bleach: Thousand-Year Blood War",
            mediaType: "series", posterPath: nil, tasks: [bundle, later, otherSeason])
        func query(_ text: String) -> LibraryTextFilter.Query {
            workspace.updateWatchSearch(text)
            #if VPSTUDIO_DOWNLOAD_EPISODE_LABEL_BASELINE
            return .init(workspace.watchSearch)
            #else
            return workspace.watchQuery
            #endif
        }
        let title = "Bleach Thousand Year Blood War"
        let compact = query("\(title) S02E04")
        let scope = workspace.watchScope
        let expected = try #require(EpisodePlaybackCoordinate(season: 2, episode: 4))
        for label in ["Season 2 Episode 4", "Season 2, Episode 4", "Season 2 · Episode 4", "2x04", "Ｓ２ · Ｅ４"] {
            let entered = "\(title) \(label)"
            let parsed = query(entered)
            #expect(workspace.watchSearch == entered && workspace.watchScope == scope)
            #expect(parsed == compact)
            #expect(DownloadWatchCatalog.readyGroups(in: [group], matching: parsed).flatMap(\.tasks).map(\.id) == [bundle.id])
            #expect(DownloadWatchCatalog.searchedCombinedEpisode(in: bundle, matching: parsed) == expected)
        }
        let bare = query("Season 2 Episode 4")
        #expect(DownloadWatchCatalog.readyGroups(in: [group], matching: bare).flatMap(\.tasks).map(\.id) == [bundle.id])
        let qualified = query("\(title) (2022) Season 2 Episode 4")
        #expect(DownloadWatchCatalog.readyGroups(in: [group], matching: qualified).flatMap(\.tasks).map(\.id) == [bundle.id])
        for text in ["Season 2 Episode 3", "Season -2 Episode 4", "Season 2 Episode -4", "2x4", "S02E01 S02E40",
                     "\(title) (2004) Season 2 Episode 4"] {
            let parsed = query(text)
            #expect(DownloadWatchCatalog.readyGroups(in: [group], matching: parsed).isEmpty)
        }
        workspace.clearWatchState()
        #expect(workspace.watchSearch.isEmpty)
        #if !VPSTUDIO_DOWNLOAD_EPISODE_LABEL_BASELINE
        #expect(workspace.watchQuery.isEmpty)
        #endif
        let genericTitleQuery = LibraryTextFilter.Query("Season 2 Episode 4")
        #expect(genericTitleQuery.matches(titles: ["Season 2 Episode 4"], year: nil))
    }

    #if os(visionOS)
    @Test @MainActor
    func searchedEpisodeActionRendersEvenWhenTheFileHasASiblingResume() throws {
        let stored = task("s2e1", season: 2, episode: 1, path: "/local/bundle.mp4")
        let episode = Episode(id: "s2e1", mediaId: "show", seasonNumber: 2, episodeNumber: 1, title: "The Crossing")
        let checkpoint = WatchHistory(id: "first", mediaId: "show", episodeId: episode.id, title: "Étoile",
            progress: 30, duration: 125, watchedAt: .now, isCompleted: false, episodeInterval: 0..<55)
        let resume = DownloadWatchResume(task: stored, title: "Étoile", episode: episode, time: 30,
            duration: 125, savedFrame: nil, checkpoint: checkpoint)
        let coordinate = try #require(EpisodePlaybackCoordinate(season: 2, episode: 2))
        for (label, target) in [("file-default", nil), ("episode-result", coordinate)] {
            for (size, width) in [(DynamicTypeSize.large, CGFloat(420)), (.accessibility5, CGFloat(320))] {
                let content = DownloadWatchFileActions(label: "Étoile, Season 2 · Episodes 1–2", resume: resume,
                    disabled: false, searchedEpisode: target) { _ in Issue.record("Unexpected action during render") }
                    .frame(width: width, alignment: .leading)
                    .padding(20)
                    .background(Color(red: 0.06, green: 0.07, blue: 0.11))
                    .environment(\.colorScheme, .dark)
                    .environment(\.dynamicTypeSize, size)
                let renderer = ImageRenderer(content: content)
                renderer.scale = 2
                let image = try #require(renderer.uiImage)
                #expect(image.size.width == width + 40 && image.size.height > 55)
                if let output = ProcessInfo.processInfo.environment["VPSTUDIO_DOWNLOAD_SEARCH_ACTION_OUTPUT"] {
                    let url = URL(fileURLWithPath: output).appendingPathComponent("\(label)-\(size).png")
                    try #require(image.pngData()).write(to: url)
                }
            }
        }
    }

    @Test @MainActor
    func downloadsWatchHeroRendersContinueAndExactResumeAtRegularAndLargestText() throws {
        var file = task("s2e1", season: 2, episode: 1, path: "/local/bundle.mp4")
        file.fileName = "Night.Shift.S02E01E02.H264.mp4"
        let episode = Episode(id: "s2e2", mediaId: "show", seasonNumber: 2, episodeNumber: 2, title: "The next stop")
        let checkpoint = WatchHistory(id: "paused-e2", mediaId: "show", episodeId: episode.id, title: "Night Shift",
            progress: 81.053, duration: 128, watchedAt: Date(timeIntervalSince1970: 1_796_100_000), isCompleted: false,
            episodeInterval: 16..<128)
        var previous = WatchHistory(id: "finished-e1", mediaId: "show", episodeId: "s2e1", title: "Night Shift",
            progress: 16, duration: 128, watchedAt: checkpoint.watchedAt, isCompleted: true, episodeInterval: 0..<16)
        previous.watchedAt = checkpoint.watchedAt.addingTimeInterval(-300)
        let offers: [(String, DownloadWatchSuggestion)] = [
            ("next", .playNext(.init(task: file, title: "Night Shift", episode: episode, completion: previous,
                combinedInterval: 16..<128))),
            ("resume", .resume(.init(task: file, title: "Night Shift", episode: episode, time: 81.053, duration: 128,
                savedFrame: nil, checkpoint: checkpoint)))
        ]
        for (label, item) in offers {
            for (size, width) in [(DynamicTypeSize.large, CGFloat(780)), (.accessibility5, CGFloat(390))] {
                let content = DownloadsWatchHero(item: item, playbackDisabled: false) { _ in
                    Issue.record("Component rendering must not open playback")
                }
                .frame(width: width)
                .padding(20)
                .background(Color(red: 0.06, green: 0.07, blue: 0.11))
                .environment(\.colorScheme, .dark)
                .environment(\.dynamicTypeSize, size)
                let renderer = ImageRenderer(content: content)
                renderer.scale = 2
                let image = try #require(renderer.uiImage)
                #expect(image.size.width == width + 40 && image.size.height > 160)
                if let output = ProcessInfo.processInfo.environment["VPSTUDIO_DOWNLOAD_WATCH_HERO_OUTPUT"] {
                    let url = URL(fileURLWithPath: output).appendingPathComponent("\(label)-\(size).png")
                    try #require(image.pngData()).write(to: url)
                }
            }
        }
    }
    #endif

    @Test
    func snapshotAndPlayRecheckOnlyUseIntactManagedMediaWithoutRewritingRecords() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("download-watch-\(UUID())", isDirectory: true)
        let downloads = root.appendingPathComponent("Downloads", isDirectory: true)
        try fm.createDirectory(at: downloads, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let intact = downloads.appendingPathComponent("intact.mp4")
        let incomplete = downloads.appendingPathComponent("incomplete.mp4")
        let outside = root.appendingPathComponent("outside.mp4")
        let symlink = downloads.appendingPathComponent("symlink.mp4")
        let unsupported = downloads.appendingPathComponent("text.txt")
        let empty = downloads.appendingPathComponent("empty.mp4")
        let directory = downloads.appendingPathComponent("directory.mp4")
        try Data(repeating: 1, count: 8).write(to: intact)
        try Data(repeating: 1, count: 7).write(to: incomplete)
        try Data(repeating: 1, count: 8).write(to: outside)
        try fm.createSymbolicLink(at: symlink, withDestinationURL: intact)
        try Data(repeating: 1, count: 8).write(to: unsupported)
        try Data().write(to: empty)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let db = try DatabaseManager(path: root.appendingPathComponent("qa.sqlite").path)
        try await db.migrate()
        let manager = DownloadManager(database: db, downloadsDirectory: downloads, resumePersistedDownloadsOnInit: false)
        for (index, url) in [intact, incomplete, outside, symlink, unsupported, empty, directory].enumerated() {
            try await db.saveDownloadTask(task("\(index)", season: 2, episode: index + 1, path: url.path))
        }
        try await db.saveDownloadTask(task("partial", season: 2, episode: 8, status: .paused, path: intact.path))

        let snapshot = try await manager.listDownloads()
        #expect(Set(snapshot.filter(DownloadWatchCatalog.isReady).map(\.id)) == ["0"])
        #expect(snapshot.count == 8)
        #expect(snapshot.filter { $0.status == .completed }.count == 7)
        #expect(try await db.fetchDownloadTask(id: "1")?.destinationPath == incomplete.path)
        #expect(try await manager.playableDownload(id: "1") == nil)
        #expect(try await manager.playableDownload(id: "partial") == nil)
        #expect(try await manager.playableDownload(id: "nonexistent") == nil)

        let ready = try #require(try await manager.playableDownload(id: "0"))
        #expect(ready.destinationURL?.standardizedFileURL == intact.standardizedFileURL)
        try fm.removeItem(at: intact)
        #expect(try await manager.playableDownload(id: ready.id) == nil)
        #expect(try await manager.listDownloads().filter(DownloadWatchCatalog.isReady).isEmpty)
        #expect(try await db.fetchDownloadTask(id: ready.id)?.destinationPath == intact.path)
        await manager.shutdownAndAwaitAllJobs()
    }

    @Test
    func localPlayerRequestUsesExactEpisodeAndItsPersistedResumeCheckpoint() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let selected = task("s2e3", season: 2, episode: 3, path: "/local/s2e3.mp4")
        for (episode, position) in [("s1e3", 110.0), ("s2e3", 253.25), ("s2e4", 380.0)] {
            try await db.saveWatchHistory(WatchHistory(
                id: episode, mediaId: selected.mediaId, episodeId: episode, title: "Étoile",
                progress: position, duration: 1200, watchedAt: Date(), isCompleted: false
            ))
        }
        let request = try #require(DownloadPlaybackPolicy.sessionRequest(for: selected))
        #expect(request.stream.streamURL.isFileURL)
        #expect(request.stream.debridService == "local")
        #expect(request.mediaTitle == "Étoile")
        #expect(request.episodeDisplayTitle == "S02E03 - The Crossing")
        #expect(request.episodeId == "s2e3")
        let checkpoint = try await PlaybackResumeCheckpointLookup.history(
            in: db, mediaID: request.mediaId, episodeID: request.episodeId, catalogEpisode: nil
        )
        #expect(WatchProgressResumePolicy.resumeTime(for: checkpoint) == 253.25)
    }

    @Test @MainActor
    func continueCardSelectsOnlyAProvenLocalCopyAndRevalidatesItWithoutRemoteServices() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("download-resume-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let manager = DownloadManager(database: database, downloadsDirectory: dir, resumePersistedDownloadsOnInit: false)
        let app = AppState(database: database, secretStore: TestSecretStore(), downloadManager: manager)
        let series = "series-omdb-tt1234576"
        let now = Date()
        try await database.saveMediaItem(MediaItem(id: series, type: .series, title: "Étoile"))
        for (id, episode) in [("earlier", "s1e3"), ("next-a", "s2e3"), ("next-b", "s2e3")] {
            let url = dir.appendingPathComponent("\(id).mp4")
            try Data(repeating: 1, count: 8).write(to: url)
            try await database.saveDownloadTask(DownloadTask(id: id, mediaId: series, episodeId: episode,
                fileName: url.lastPathComponent, status: .completed, bytesWritten: 8, totalBytes: 8,
                destinationPath: url.path, mediaTitle: "Étoile", mediaType: "series",
                seasonNumber: id == "earlier" ? 1 : 2, episodeNumber: 3))
        }
        try await database.saveWatchHistory(WatchHistory(id: "earlier-progress", mediaId: series, episodeId: "s1e3",
            title: "Étoile", progress: 21.5, duration: 120, watchedAt: now.addingTimeInterval(-20), isCompleted: false))
        try await database.saveWatchHistory(WatchHistory(id: "latest-progress", mediaId: series, episodeId: "s2e3",
            title: "Étoile", progress: 38.25, duration: 120, watchedAt: now, isCompleted: false))
        let saved = try await manager.listDownloads()
        let earlier = try #require(try await app.downloadWatchResume(in: saved))
        #expect(earlier.task.id == "earlier")
        #expect(earlier.episodeTitle == "S01E03" && earlier.time == 21.5)

        let alternate = dir.appendingPathComponent("next-b.mp4")
        try Data([1]).write(to: alternate)
        let afterShorten = try #require(try await app.downloadWatchResume(in: saved))
        #expect(afterShorten.task.id == "next-a" && afterShorten.time == 38.25)
        let readyFiles = try await manager.listDownloads().filter(DownloadWatchCatalog.isReady)
        let playback = try await app.downloadWatchPlaybackSnapshot(in: readyFiles)
        let coldWorkspace = DownloadsBrowseWorkspace()
        let coldSelection: DownloadWatchSeasonSlice
        #if VPSTUDIO_DOWNLOAD_ACTIVITY_SEASON_BASELINE
        coldSelection = .init(tasks: readyFiles, preferred: coldWorkspace.watchSeason(for: series), groupsBySeason: true)
        #else
        coldSelection = .init(tasks: readyFiles, preferred: coldWorkspace.watchSeason(for: series), groupsBySeason: true,
            activitySeason: DownloadWatchSeasonSlice.seasonFromActivity(in: readyFiles, resumes: playback.resumesByID,
                                                                       headline: playback.suggestion))
        #endif
        #expect(coldSelection.selected?.id == .numbered(2))
        #expect(coldSelection.visibleTasks.map(\.id) == ["next-a"])
        #expect(coldWorkspace.watchSeason(for: series) == nil)
        var request = try #require(try await app.playerSessionForDownload(afterShorten.task))
        request.initialDownloadedStart = .resume(afterShorten.time)
        #expect(request.downloadedStart(for: request.stream, episodeID: "s2e3") == .resume(38.25))
        #expect(request.downloadedStart(for: request.stream, episodeID: "s1e3") == nil)
        let restored = try JSONDecoder().decode(PlayerSessionRequest.self, from: JSONEncoder().encode(request))
        #expect(restored.initialDownloadedStart == nil)

        try await database.markEpisodeWatched(mediaId: series, episodeId: "s2e3", title: "Étoile")
        #expect(try await app.downloadWatchResume(in: saved)?.task.id == "earlier")
        try await app.settingsManager.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        #expect(try await app.downloadWatchResume(in: saved) == nil)
        let guest = try await app.downloadWatchPlaybackSnapshot(in: readyFiles)
        #expect(guest.suggestion == nil && guest.resumesByID.isEmpty)
        #if !VPSTUDIO_DOWNLOAD_ACTIVITY_SEASON_BASELINE
        let guestSelection = DownloadWatchSeasonSlice(tasks: readyFiles, preferred: nil, groupsBySeason: true,
            activitySeason: DownloadWatchSeasonSlice.seasonFromActivity(in: readyFiles, resumes: guest.resumesByID,
                                                                       headline: guest.suggestion))
        #expect(guestSelection.selected?.id == .numbered(1))
        #endif
        #expect(try await database.fetchDownloadTask(id: "next-b")?.status == .completed)
        await manager.shutdownAndAwaitAllJobs()
    }

    @Test @MainActor
    func continueCardOffersTheProvenDownloadedSuccessorAcrossSeasonsAndDoesNotRewindIt() async throws {
        let fixture = try await NextFixture()
        defer { fixture.removeDirectory() }
        let app = fixture.app
        let ready = try await fixture.manager.listDownloads()
        let suggestion = try #require(try await app.downloadWatchSuggestion(in: ready))
        guard case .playNext(let item) = suggestion else {
            Issue.record("A verified next saved episode should outrank older Resume activity.")
            return
        }
        #expect(item.task.id == "next" && item.episode.displayTitle == "S03E01 - Fresh Start")
        #expect(item.completion.episodeId == "s02e07")
        #expect(item.completion.lastFrameImagePath != nil && suggestion.artwork.frame == nil)
        #expect(suggestion.artwork.still?.lastPathComponent == "vpstudio-qa-artwork-next.jpg")
        let request = try #require(try await app.playerSessionForDownloadedNext(item))
        #expect(request.episodeId == fixture.targetID)
        #expect(request.stream.streamURL == item.task.destinationURL)
        #expect(request.episodeDisplayTitle == item.episode.displayTitle)
        #expect(request.pendingNextEpisodeLookup == EpisodePlaybackCoordinate(season: 3, episode: 1))
        #expect(request.playbackScope == .downloadsOnly)
        #expect(request.downloadedStart(for: request.stream, episodeID: fixture.targetID) == .beginning)
        #expect(request.downloadedStart(for: request.stream, episodeID: "s02e07") == nil)

        var refreshedArtwork = item.episode
        refreshedArtwork.stillPath = "/vpstudio-qa-artwork-next-refreshed.jpg"
        try await fixture.db.saveEpisodes([refreshedArtwork])
        #expect(try await app.playerSessionForDownloadedNext(item)?.episodeId == fixture.targetID)

        try await fixture.db.saveWatchHistory(WatchHistory(id: "next-now-started", mediaId: fixture.series,
            episodeId: fixture.targetID, title: "Étoile", progress: 9.25, duration: 240,
            watchedAt: fixture.now.addingTimeInterval(25), isCompleted: false))
        #expect(try await app.playerSessionForDownloadedNext(item) == nil)
        guard case .resume(let resume)? = try await app.downloadWatchSuggestion(in: ready) else {
            Issue.record("The opened successor should now have an exact Resume action.")
            return
        }
        #expect(resume.task.id == "next" && resume.time == 9.25)
        #expect(DownloadWatchSuggestion.resume(resume).artwork.still?.lastPathComponent == "vpstudio-qa-artwork-next-refreshed.jpg")
        await fixture.manager.shutdownAndAwaitAllJobs()
    }

    @Test @MainActor
    func downloadedSeriesOffersItsOwnNextEvenWhenAnotherTitleOwnsTheHeadline() async throws {
        let fixture = try await NextFixture()
        defer { fixture.removeDirectory() }
        let movie = "movie-omdb-tt1234590"
        let movieFile = fixture.dir.appendingPathComponent("feature.mp4")
        try Data(repeating: 2, count: 8).write(to: movieFile)
        try await fixture.db.saveMediaItem(MediaItem(id: movie, type: .movie, title: "Another Feature"))
        try await fixture.db.saveDownloadTask(DownloadTask(id: "feature", mediaId: movie, fileName: "feature.mp4",
            status: .completed, bytesWritten: 8, totalBytes: 8, destinationPath: movieFile.path,
            mediaTitle: "Another Feature", mediaType: "movie"))
        try await fixture.db.saveWatchHistory(WatchHistory(id: "movie-resume", mediaId: movie,
            title: "Another Feature", progress: 71, duration: 300,
            watchedAt: fixture.now.addingTimeInterval(10), isCompleted: false))
        let ready = try await fixture.manager.listDownloads()
        var snapshot = try await fixture.app.downloadWatchPlaybackSnapshot(in: ready)
        let headline = try #require(snapshot.suggestion)
        #expect(headline.task.id == "feature")
        #expect(try await fixture.app.downloadWatchSuggestion(in: ready) == headline)

        #if VPSTUDIO_DOWNLOAD_SERIES_NEXT_BASELINE
        let candidate: DownloadWatchPlayNext? = if case .playNext(let item) = headline { item } else { nil }
        #else
        let candidate = snapshot.nextBySeries[fixture.series]
        #endif
        let item = try #require(candidate)
        #expect(item.episode.displayTitle == "S03E01 - Fresh Start")
        let files = ready.filter { $0.mediaId == fixture.series }
        let activity = DownloadWatchSeasonSlice.seasonFromActivity(in: files, resumes: snapshot.resumesByID, headline: .playNext(item))
        #expect(DownloadWatchSeasonSlice(tasks: files, preferred: nil, groupsBySeason: true, activitySeason: activity)
            .selected?.id == .numbered(3))
        #expect(DownloadWatchSeasonSlice(tasks: files, preferred: .numbered(2), groupsBySeason: true, activitySeason: activity)
            .selected?.id == .numbered(2))
        let request = try #require(try await fixture.app.prepareDownloadWatchNext(item, ownsSelection: { true }))
        #expect(request.stream.streamURL == item.task.destinationURL && request.episodeId == fixture.targetID)
        #expect(request.playbackScope == .downloadsOnly && request.initialDownloadedStart == .beginning)
        #expect(fixture.app.activePlayerSession == nil)

        #if !VPSTUDIO_DOWNLOAD_SERIES_NEXT_BASELINE
        var sameIDReplacement = item.task
        sameIDReplacement.destinationPath = fixture.dir.appendingPathComponent("unverified.mp4").path
        #expect(item.isInReadyGroup(files))
        #expect(!item.isInReadyGroup(files.filter { $0.id != item.task.id } + [sameIDReplacement]))
        let filtered = try await fixture.app.downloadWatchPlaybackSnapshot(in: ready.filter { $0.id != item.task.id })
        #expect(filtered.nextBySeries[fixture.series] == nil)

        _ = try await fixture.saveDownload(id: "alternate", episodeID: fixture.targetID, season: 3, number: 1)
        #expect(try await fixture.app.prepareDownloadWatchNext(item, ownsSelection: { true }) == nil)
        let ambiguous = try await fixture.app.downloadWatchPlaybackSnapshot(in: fixture.manager.listDownloads())
        #expect(ambiguous.suggestion == headline && ambiguous.nextBySeries.isEmpty)
        snapshot.invalidateNext(item)
        #expect(snapshot.suggestion == headline && snapshot.nextBySeries[fixture.series] == nil)

        try FileManager.default.removeItem(at: #require(item.task.destinationURL))
        var refreshed = try await fixture.app.downloadWatchPlaybackSnapshot(in: fixture.manager.listDownloads())
        #expect(refreshed.nextBySeries[fixture.series]?.task.id == "alternate")
        refreshed.invalidateNext(item)
        #expect(refreshed.suggestion == headline && refreshed.nextBySeries[fixture.series]?.task.id == "alternate")

        try await fixture.db.saveWatchHistory(WatchHistory(id: "next-started", mediaId: fixture.series,
            episodeId: fixture.targetID, title: "Étoile", progress: 19, duration: 240,
            watchedAt: fixture.now.addingTimeInterval(8), isCompleted: false))
        let started = try await fixture.app.downloadWatchPlaybackSnapshot(in: fixture.manager.listDownloads())
        #expect(started.suggestion == headline && started.nextBySeries[fixture.series] == nil)
        #expect(started.resumesByID["alternate"]?.time == 19)
        try await fixture.app.settingsManager.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        let guest = try await fixture.app.downloadWatchPlaybackSnapshot(in: fixture.manager.listDownloads())
        #expect(guest.suggestion == nil && guest.resumesByID.isEmpty && guest.nextBySeries.isEmpty)
        #endif
        await fixture.manager.shutdownAndAwaitAllJobs()
    }

    @Test
    func resumeFrameMustBelongToTheExactHistoryEpisode() {
        var record = WatchHistory(id: "resume", mediaId: "series-omdb-tt1234576", episodeId: "s03e01",
            title: "Étoile", progress: 22, duration: 120, watchedAt: Date(), isCompleted: false)
        #expect(DownloadWatchArtwork.savedFrame(for: record) == nil)
        record.lastFrameImagePath = "/frames/series-omdb-tt1234576-s02e07.jpg"
        #expect(DownloadWatchArtwork.savedFrame(for: record) == nil)
        record.lastFrameImagePath = "/frames/series-omdb-tt1234576-s03e01.jpg"
        #expect(DownloadWatchArtwork.savedFrame(for: record)?.path == record.lastFrameImagePath)
    }

    @Test @MainActor
    func playNextDoesNotSwapToAnotherDownloadIfTheSelectedCopyBecomesAmbiguousOrMissing() async throws {
        let fixture = try await NextFixture()
        defer { fixture.removeDirectory() }
        let initial = try await fixture.manager.listDownloads()
        guard case .playNext(let item)? = try await fixture.app.downloadWatchSuggestion(in: initial) else {
            Issue.record("No verified successor in the positive control.")
            return
        }
        let alternate = try await fixture.saveDownload(id: "alternate", episodeID: fixture.targetID, season: 3, number: 1)
        #expect(try await fixture.app.playerSessionForDownloadedNext(item) == nil)
        guard case .resume(let ambiguousFallback)? = try await fixture.app.downloadWatchSuggestion(
            in: fixture.manager.listDownloads()
        ) else {
            Issue.record("The older valid Resume should remain available.")
            return
        }
        #expect(ambiguousFallback.task.id == "previous")

        try FileManager.default.removeItem(at: item.task.destinationURL!)
        #expect(try await fixture.app.playerSessionForDownloadedNext(item) == nil)
        guard case .playNext(let replacement)? = try await fixture.app.downloadWatchSuggestion(in: fixture.manager.listDownloads()) else {
            Issue.record("A refreshed card can offer the only remaining verified copy.")
            return
        }
        #expect(replacement.task.id == alternate.id)
        try await fixture.app.settingsManager.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        #expect(try await fixture.app.playerSessionForDownloadedNext(replacement) == nil)
        #expect(try await fixture.app.downloadWatchSuggestion(in: fixture.manager.listDownloads()) == nil)
        await fixture.manager.shutdownAndAwaitAllJobs()
    }

    enum PlayNextAdmissionChange: Sendable {
        case withdrawn, secondCut
    }

    @Test(arguments: [PlayNextAdmissionChange.withdrawn, .secondCut])
    @MainActor
    func playNextRechecksTheLocalCatalogAfterEngineAdmission(change: PlayNextAdmissionChange) async throws {
        let fixture = try await NextFixture()
        defer { fixture.removeDirectory() }
        let ready = try await fixture.manager.listDownloads()
        let suggestion = try #require(try await fixture.app.downloadWatchSuggestion(in: ready))
        guard case .playNext(let item) = suggestion else {
            Issue.record("Expected the only managed copy of S03E01.")
            return
        }
        let path = try #require(item.task.destinationURL)
        let bytes = try Data(contentsOf: path)
        var didChange = false
        let request = try await fixture.app.playerSessionForDownloadedNext(item, admit: { stream in
            #expect(stream.streamURL == path)
            do {
                switch change {
                case .withdrawn:
                    // The transfer catalog can withdraw the row before its
                    // file is cleaned up. A path check can't see this.
                    try await fixture.db.deleteDownloadTask(id: item.task.id)
                case .secondCut:
                    try await fixture.saveDownload(id: "second-cut", episodeID: fixture.targetID, season: 3, number: 1)
                }
                didChange = true
            } catch {
                Issue.record(error)
            }
            return true
        })
        try #require(didChange)
        #expect(request == nil)
        #expect(try Data(contentsOf: path) == bytes)
        #expect(try await fixture.db.fetchDownloadedPlayNextTarget(mediaID: fixture.series)?.history == item.completion)
        #expect(fixture.app.activePlayerSession == nil)
        await fixture.manager.shutdownAndAwaitAllJobs()
    }

    #if os(visionOS)
    @Test @MainActor
    func nextDownloadUsesTheSavedEngineAndRefusesToOpenAfterLosingOwnership() async throws {
        let fixture = try await NextFixture()
        defer { fixture.removeDirectory() }
        try await fixture.db.deleteDownloadTask(id: "next")
        let compatibility = try await fixture.saveDownload(id: "next-compat", episodeID: fixture.targetID,
            season: 3, number: 1, suffix: "avi")
        let suggestion = try #require(try await fixture.app.downloadWatchSuggestion(in: fixture.manager.listDownloads()))
        guard case .playNext(let item) = suggestion else {
            Issue.record("Expected the unique compatibility copy.")
            return
        }
        try #require(DownloadWatchCatalog.isSameCopy(item.task, compatibility))
        // The default AVPlayer setting still opens it; KSPlayer takes over.
        _ = try await fixture.app.prepareDownloadWatchNext(item, ownsSelection: { true })
        try await fixture.app.settingsManager.setString(key: SettingsKeys.playerPlaybackMode,
            value: PlayerPlaybackMode.ksPlayerDirect.rawValue)
        let request = try #require(try await fixture.app.prepareDownloadWatchNext(item, ownsSelection: { true }))
        #expect(request.stream.streamURL == compatibility.destinationURL)
        #expect(request.pendingNextEpisodeLookup == EpisodePlaybackCoordinate(season: 3, episode: 1))
        #expect(request.initialDownloadedStart == .beginning && request.playbackScope == .downloadsOnly)
        await #expect(throws: CancellationError.self) {
            _ = try await fixture.app.prepareDownloadWatchNext(item, ownsSelection: { false })
        }
        #expect(fixture.app.activePlayerSession == nil)
        await fixture.manager.shutdownAndAwaitAllJobs()
    }
    #endif

    @Test @MainActor
    func eachEligibleFileGetsItsOwnResumeEvenWhenContinueWatchingOffersPlayNext() async throws {
        let fixture = try await NextFixture()
        defer { fixture.removeDirectory() }
        let older = try await fixture.saveDownload(id: "early-season", episodeID: "s01e04", season: 1, number: 4)
        try await fixture.db.saveWatchHistory(.init(id: "early-position", mediaId: fixture.series,
            episodeId: "s01e04", title: "Étoile", progress: 76.625, duration: 240,
            watchedAt: fixture.now.addingTimeInterval(-60), isCompleted: false))
        let snapshot = try await fixture.app.downloadWatchPlaybackSnapshot(in: fixture.manager.listDownloads())
        #expect(snapshot.suggestion?.task.id == "next")
        #expect(Set(snapshot.resumesByID.keys) == ["early-season", "previous"])
        let action = try #require(snapshot.resumesByID[older.id])
        #expect(action.episodeTitle == "S01E04" && action.time == 76.625)
        let resume = try await fixture.app.prepareDownloadWatchPlayback(older, action: .resume(action))
        let restart = try await fixture.app.prepareDownloadWatchPlayback(older, action: .startOver)
        let playBeforeSnapshot = try await fixture.app.prepareDownloadWatchPlayback(older, action: .play)
        #expect([resume, restart, playBeforeSnapshot].allSatisfy {
            $0.playbackScope == .downloadsOnly && $0.stream.streamURL == older.destinationURL
                && $0.pendingNextEpisodeLookup == .init(season: 1, episode: 4)
        })
        #expect(resume.downloadedStart(for: resume.stream, episodeID: older.episodeId) == .resume(76.625))
        #expect(restart.downloadedStart(for: restart.stream, episodeID: older.episodeId) == .beginning)
        #expect(playBeforeSnapshot.downloadedStart(for: playBeforeSnapshot.stream, episodeID: older.episodeId)
            == .offerResume(time: 76.625, duration: 240))
        #expect(resume.downloadedStart(for: resume.stream, episodeID: "s02e06") == nil)
        let history = try await fixture.db.fetchEpisodePlaybackStates(mediaId: fixture.series, episodeIDs: ["s01e04"])
        #expect(history["s01e04"] == action.checkpoint)
        #expect(fixture.app.activePlayerSession == nil)
        await fixture.manager.shutdownAndAwaitAllJobs()
    }

    @Test @MainActor
    func unreadableHistoryCannotTurnDownloadedPlayIntoStartOver() async throws {
        let fixture = try await NextFixture()
        defer { fixture.removeDirectory() }
        let files = try await fixture.manager.listDownloads()
        let file = try #require(files.first { $0.id == "previous" })
        let saved = try #require(try await fixture.app.downloadWatchResume(in: [file]))
        let expected = PlayerSessionRequest.DownloadedStart.offerResume(time: saved.time, duration: saved.duration)
        let original = try await fixture.app.prepareDownloadWatchPlayback(file, action: .play)
        #expect(original.initialDownloadedStart == expected)

        // Rename an in-memory fixture table so the real history read fails
        // while the exact downloaded file and reader for its row still work.
        try await fixture.db.writeInTransaction {
            try $0.execute(sql: "ALTER TABLE watch_history RENAME TO fixture_unavailable_history")
        }
        for action in [DownloadWatchFileAction.play, .resume(saved)] {
            do {
                let shortcut = try await fixture.app.prepareDownloadWatchPlayback(file, action: action)
                Issue.record("Unreadable resume metadata must not authorize \(String(describing: shortcut.initialDownloadedStart)).")
            } catch DownloadWatchPlaybackError.checkpointUnavailable {
                // A failed read is not the same as an absent checkpoint.
            }
        }
        await #expect(throws: DatabaseError.self) {
            _ = try await fixture.app.downloadWatchPlaybackSnapshot(in: files)
        }
        let explicitRestart = try await fixture.app.prepareDownloadWatchPlayback(file, action: .startOver)
        #expect(explicitRestart.initialDownloadedStart == .beginning)
        #expect(explicitRestart.stream.streamURL == file.destinationURL)
        #expect(fixture.app.activePlayerSession == nil)

        try await fixture.db.writeInTransaction {
            try $0.execute(sql: "ALTER TABLE fixture_unavailable_history RENAME TO watch_history")
        }
        let restored = try await fixture.app.prepareDownloadWatchPlayback(file, action: .play)
        #expect(restored.initialDownloadedStart == expected)
        #expect(try await fixture.app.downloadWatchResume(in: [file])?.checkpoint == saved.checkpoint)
        let shelf = try await fixture.app.downloadWatchPlaybackSnapshot(in: files)
        #expect(shelf.resumesByID[file.id]?.checkpoint == saved.checkpoint)
        await fixture.manager.shutdownAndAwaitAllJobs()
    }

    #if os(visionOS)
    @Test @MainActor
    func savedPositionNoticeRendersLoadingAndFailureWithLargeText() throws {
        for (state, name) in [(DownloadsWatchPositionStatus.unavailable, "unavailable"), (.retrying, "retrying")] {
            for size in [DynamicTypeSize.large, .accessibility5] {
                let content = DownloadsWatchPositionNotice(status: state, retry: {})
                    .frame(width: 420)
                    .padding(20)
                    .background(Color(red: 0.06, green: 0.07, blue: 0.11))
                    .environment(\.colorScheme, .dark)
                    .environment(\.dynamicTypeSize, size)
                let renderer = ImageRenderer(content: content)
                renderer.scale = 2
                let image = try #require(renderer.uiImage)
                #expect(image.size.width == 460 && image.size.height > 40)
                if let output = ProcessInfo.processInfo.environment["VPSTUDIO_DOWNLOAD_RESUME_NOTICE_OUTPUT"] {
                    let url = URL(fileURLWithPath: output).appendingPathComponent("\(name)-\(size).png")
                    try #require(image.pngData()).write(to: url)
                }
            }
        }
    }
    #endif

    @Test @MainActor
    func savedReleaseIsConsistentInDownloadsAndTheInPlayerPicker() async throws {
        let fixture = try await NextFixture()
        defer { fixture.removeDirectory() }
        var exact = try #require(try await fixture.db.fetchDownloadTask(id: "next"))
        var alternate = try await fixture.saveDownload(id: "conflicting-cut", episodeID: fixture.targetID, season: 3, number: 1)
        let savedRelease = try #require(StreamRecoveryContext(infoHash: String(repeating: "a", count: 40),
            preferredService: .realDebrid, seasonNumber: 3, episodeNumber: 1, mediaID: fixture.series, mediaType: .series,
            resolvedFileName: exact.fileName, resolvedFileSizeBytes: exact.expectedPlaybackBytes))
        var conflictingRelease = savedRelease
        conflictingRelease.infoHash = String(repeating: "b", count: 40)
        exact.recoveryContext = savedRelease
        alternate.recoveryContext = conflictingRelease
        alternate.fileName = exact.fileName
        try await fixture.db.saveDownloadTask(exact)
        try await fixture.db.saveDownloadTask(alternate)
        try await fixture.db.saveWatchHistory(.init(id: "online-checkpoint", mediaId: fixture.series,
            episodeId: fixture.targetID, title: "Étoile", progress: 53.5, duration: 240,
            recoveryContextJSON: String(decoding: try JSONEncoder().encode(savedRelease), as: UTF8.self),
            watchedAt: fixture.now.addingTimeInterval(2), isCompleted: false))

        let shelf = try await fixture.app.downloadWatchPlaybackSnapshot(in: [exact, alternate])
        #expect(shelf.resumesByID[exact.id]?.time == 53.5)
        #expect(shelf.resumesByID[alternate.id] == nil)
        let library = try await fixture.app.playerSavedEpisodes(mediaID: fixture.series, includesProgress: true)
        let history = try #require(library.history?[fixture.targetID])
        let files = library.seasons.flatMap(\.files)
        let goodRow = try #require(files.first { $0.id == exact.id })
        let otherRow = try #require(files.first { $0.id == alternate.id })
        #expect(goodRow.playbackHistory(history, mediaID: fixture.series) == history)
        #expect(otherRow.playbackHistory(history, mediaID: fixture.series) == nil)
        let resumed = try await fixture.app.openPlayerSavedEpisode(goodRow, mediaID: fixture.series, resuming: history)
        #expect(resumed.resume?.position(for: resumed.stream, episodeID: fixture.targetID) == 53.5)
        await #expect(throws: PlayerSavedEpisodeError.checkpointCopyUnavailable) {
            try await fixture.app.openPlayerSavedEpisode(otherRow, mediaID: fixture.series, resuming: history)
        }
        let beginning = try await fixture.app.openPlayerSavedEpisode(otherRow, mediaID: fixture.series)
        #expect(beginning.stream.streamURL == alternate.destinationURL && beginning.resume == nil)

        exact.recoveryContext = conflictingRelease
        try await fixture.db.saveDownloadTask(exact)
        await #expect(throws: PlayerSavedEpisodeError.checkpointCopyUnavailable) {
            try await fixture.app.openPlayerSavedEpisode(goodRow, mediaID: fixture.series, resuming: history)
        }
        #expect(fixture.app.activePlayerSession == nil)
        await fixture.manager.shutdownAndAwaitAllJobs()
    }

    @Test(arguments: ["play", "other-cut", "guest", "start-over"])
    @MainActor
    func aPositionArrivingDuringDownloadPlayDoesNotSilentlyRewindTheEpisode(_ scenario: String) async throws {
        let fixture = try await NextFixture()
        defer { fixture.removeDirectory() }
        let expected = try #require(try await fixture.db.fetchDownloadTask(id: "next"))
        let other = scenario == "other-cut"
            ? try await fixture.saveDownload(id: "late-other-version", episodeID: fixture.targetID, season: 3, number: 1)
            : nil
        let fingerprint = try #require(DownloadPlaybackPolicy.fingerprint(for: other ?? expected))
        let checkpoint = WatchHistory(id: "arrived-during-open", mediaId: fixture.series, episodeId: fixture.targetID,
            title: "Étoile", progress: 68.375, duration: 240, downloadedCopyFingerprint: fingerprint,
            watchedAt: fixture.now.addingTimeInterval(2), isCompleted: false)
        #expect(try await fixture.db.fetchWatchHistory(mediaId: fixture.series, episodeId: fixture.targetID) == nil)
        let db = fixture.db
        let app = AppState(database: db, secretStore: TestSecretStore(), downloadManager: fixture.manager,
            testHooks: .init(beforeFinalResumeCopyRead: { try? await db.saveWatchHistory(checkpoint) }))
        try await app.settingsManager.setBool(key: SettingsKeys.guestModeEnabled, value: scenario == "guest")

        let request = try await app.prepareDownloadWatchPlayback(expected, action: scenario == "start-over" ? .startOver : .play)
        #expect(request.stream.streamURL == expected.destinationURL)
        #expect(request.downloadedStart(for: request.stream, episodeID: fixture.targetID) ==
            (scenario == "play" ? .offerResume(time: 68.375, duration: 240) : .beginning))
        #expect(request.playbackScope == .downloadsOnly && app.activePlayerSession == nil)
        #expect(try await db.fetchWatchHistory(mediaId: fixture.series, episodeId: fixture.targetID)?.progress == 68.375)
        await fixture.manager.shutdownAndAwaitAllJobs()
    }

    @Test(arguments: ["same-copy", "sibling", "burst", "unfenced"])
    @MainActor
    func lateHistoryWritesMustNotCommitAnOutdatedDownloadResume(_ scenario: String) async throws {
        let fixture = try await NextFixture()
        defer { fixture.removeDirectory() }
        let file = try #require(try await fixture.db.fetchDownloadTask(id: "next"))
        let fingerprint = try #require(DownloadPlaybackPolicy.fingerprint(for: file))
        let readCount = FinalWatchReadCount()
        let fence = ResumeHistoryCommitFence()
        let db = fixture.db
        let original = WatchHistory(id: "exact-file-resume", mediaId: fixture.series, episodeId: fixture.targetID,
            title: "Étoile", progress: 42, duration: 240, downloadedCopyFingerprint: fingerprint,
            watchedAt: fixture.now.addingTimeInterval(2), isCompleted: false)
        try await db.saveWatchHistory(original)
        var updated = original
        updated.progress = 102.5
        updated.watchedAt = fixture.now.addingTimeInterval(3)
        if scenario == "sibling" {
            updated = WatchHistory(id: "previous-resume", mediaId: fixture.series, episodeId: "s02e06",
                title: "Étoile", progress: 51, duration: 240, watchedAt: updated.watchedAt, isCompleted: false)
        }
        let write = updated
        let app = AppState(database: db, secretStore: TestSecretStore(), downloadManager: fixture.manager,
            testHooks: .init(afterFinalResumeCheckpointRead: {
                let read = await readCount.increment()
                if read == 1 || scenario == "burst" {
                    var change = write
                    if scenario == "burst" {
                        change.progress += Double(read - 1)
                        change.watchedAt.addTimeInterval(Double(read - 1))
                    }
                    do { try await db.saveWatchHistory(change) } catch { Issue.record(error) }
                    await fence.recordHistoryChange()
                }
            }))
        let shelf = try await app.downloadWatchPlaybackSnapshot(in: [file])
        let shown = try #require(shelf.resumesByID[file.id])
        #expect(shown.time == 42)
        if scenario == "same-copy" || scenario == "burst" {
            do {
                _ = try await app.prepareDownloadWatchPlayback(file, action: .resume(shown), historyCommitFence: fence)
                Issue.record("An invalidated bookmark prepared a launch.")
            } catch DownloadWatchPlaybackError.checkpointChanged {
                #expect(scenario == "same-copy")
            } catch DownloadWatchPlaybackError.checkpointUnavailable {
                #expect(scenario == "burst")
            }
            #expect(await readCount.value == (scenario == "burst" ? 3 : 2))
            if scenario == "burst" {
                #expect(!fence.isConfirmed)
            } else {
                let refreshedShelf = try await app.downloadWatchPlaybackSnapshot(in: [file])
                let refreshed = try #require(refreshedShelf.resumesByID[file.id])
                #expect(refreshed.time == 102.5)
                let request = try await app.prepareDownloadWatchPlayback(file, action: .resume(refreshed),
                    historyCommitFence: fence)
                #expect(request.stream.streamURL == file.destinationURL && request.playbackScope == .downloadsOnly)
                #expect(request.downloadedStart(for: request.stream, episodeID: fixture.targetID) == .resume(102.5))
                #expect(fence.isConfirmed)
            }
        } else {
            // The unfenced control still admits the read snapshot even
            // though the same file's bookmark changed after that read.
            let request = try await app.prepareDownloadWatchPlayback(file, action: .resume(shown),
                historyCommitFence: scenario == "unfenced" ? nil : fence)
            #expect(request.stream.streamURL == file.destinationURL && request.playbackScope == .downloadsOnly)
            #expect(request.downloadedStart(for: request.stream, episodeID: fixture.targetID) == .resume(42))
            #expect(await readCount.value == (scenario == "unfenced" ? 1 : 2))
            #expect(fence.isConfirmed == (scenario == "sibling"))
            if fence.isConfirmed {
                fence.recordHistoryChange()
                #expect(!fence.isConfirmed)
            }
        }
        #expect(try await db.fetchWatchHistory(mediaId: write.mediaId, episodeId: write.episodeId)?.progress ==
            write.progress + (scenario == "burst" ? 2 : 0))
        #expect(app.activePlayerSession == nil)
        await fixture.manager.shutdownAndAwaitAllJobs()
    }

    @Test(arguments: ["play", "next", "start-over"])
    @MainActor
    func lateFirstCheckpointChangesPlayAndNextButNotExplicitStartOver(_ action: String) async throws {
        let fixture = try await NextFixture()
        defer { fixture.removeDirectory() }
        let file = try #require(try await fixture.db.fetchDownloadTask(id: "next"))
        let fingerprint = try #require(DownloadPlaybackPolicy.fingerprint(for: file))
        let db = fixture.db
        let readCount = FinalWatchReadCount()
        let fence = ResumeHistoryCommitFence()
        let checkpoint = WatchHistory(id: "new-exact-position", mediaId: fixture.series, episodeId: fixture.targetID,
            title: "Étoile", progress: 68.375, duration: 240, downloadedCopyFingerprint: fingerprint,
            watchedAt: fixture.now.addingTimeInterval(2), isCompleted: false)
        let app = AppState(database: db, secretStore: TestSecretStore(), downloadManager: fixture.manager,
            testHooks: .init(afterFinalResumeCheckpointRead: {
                if await readCount.increment() == 1 {
                    do { try await db.saveWatchHistory(checkpoint) } catch { Issue.record(error) }
                    await fence.recordHistoryChange()
                }
            }))
        let ready = try await fixture.manager.listDownloads()
        let suggestion = try #require(try await app.downloadWatchSuggestion(in: ready))
        guard case .playNext(let next) = suggestion else {
            Issue.record("Expected the completed season's downloaded successor.")
            return
        }
        if action == "next" {
            let outgoing = try await app.prepareDownloadWatchNext(next, ownsSelection: { true }, historyCommitFence: fence)
            #expect(outgoing == nil)
            let refreshed = try await app.downloadWatchPlaybackSnapshot(in: ready)
            #expect(refreshed.resumesByID[file.id]?.time == 68.375)
        } else {
            let request = try await app.prepareDownloadWatchPlayback(file, action: action == "play" ? .play : .startOver,
                historyCommitFence: action == "play" ? fence : nil)
            #expect(request.stream.streamURL == file.destinationURL && request.playbackScope == .downloadsOnly)
            #expect(request.downloadedStart(for: request.stream, episodeID: fixture.targetID) ==
                (action == "play" ? .offerResume(time: 68.375, duration: 240) : .beginning))
        }
        #expect(await readCount.value == (action == "start-over" ? 0 : 2))
        #expect(fence.isConfirmed == (action != "start-over"))
        let saved = try await db.fetchWatchHistory(mediaId: fixture.series, episodeId: fixture.targetID)
        #expect(saved?.progress == (action == "start-over" ? nil : 68.375))
        #expect(app.activePlayerSession == nil)
        await fixture.manager.shutdownAndAwaitAllJobs()
    }

    @Test(arguments: ["mkv", "mp4"])
    @MainActor
    func searchedChapterUsesTheLateBookmarkButStillRequiresTheSameFile(_ container: String) async throws {
        let fixture = try await NextFixture()
        defer { fixture.removeDirectory() }
        let source = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/NativeMedia/NativeMediaCombinedEpisodeChapters.\(container)")
        let bytes = try Data(contentsOf: source)
        let name = "Night.Shift.S02E01E04.H264.\(container)"
        let url = fixture.dir.appendingPathComponent(name)
        try bytes.write(to: url)
        let file = DownloadTask(id: "combined", mediaId: fixture.series, episodeId: "s2e1", fileName: name,
            status: .completed, bytesWritten: Int64(bytes.count), totalBytes: Int64(bytes.count),
            destinationPath: url.path, mediaTitle: "Étoile", mediaType: "series", seasonNumber: 2, episodeNumber: 1)
        let episode = Episode(id: "s2e4", mediaId: fixture.series, seasonNumber: 2, episodeNumber: 4, title: "The crossing")
        let coordinate = try #require(EpisodePlaybackCoordinate(season: 2, episode: 4))
        let bounds = 6.125..<12.0
        let db = fixture.db
        try await db.saveDownloadTask(file)
        try await db.saveEpisodes([episode])
        let stored = try #require(try await db.fetchDownloadTask(id: file.id))
        let fingerprint = try #require(DownloadPlaybackPolicy.fingerprint(for: stored))
        let checkpoint = WatchHistory(id: "searched-episode-position", mediaId: fixture.series, episodeId: episode.id,
            title: "Étoile", progress: 8.375, duration: 12, downloadedCopyFingerprint: fingerprint,
            watchedAt: fixture.now.addingTimeInterval(4), isCompleted: false, episodeInterval: bounds)
        let readCount = FinalWatchReadCount()
        let fence = ResumeHistoryCommitFence()
        let app = AppState(database: db, secretStore: TestSecretStore(), downloadManager: fixture.manager,
            testHooks: .init(afterFinalResumeCheckpointRead: {
                if await readCount.increment() == 1 {
                    do { try await db.saveWatchHistory(checkpoint, catalogEpisode: episode) } catch { Issue.record(error) }
                    await fence.recordHistoryChange()
                }
            }))
        let request = try await app.prepareDownloadWatchPlayback(stored, action: .openEpisode(coordinate),
            historyCommitFence: fence)
        #expect(request.stream.streamURL == url && request.episodeId == episode.id && request.playbackScope == .downloadsOnly)
        #expect(request.initialDownloadedStart == .offerResume(time: 8.375, duration: 12, episodeInterval: bounds))
        #expect(request.downloadedEpisodeChapter(for: request.stream, episodeID: episode.id)?.interval == bounds)
        #expect(await readCount.value == 2 && fence.isConfirmed)

        // An atomic replacement has a different file identity even when its
        // length and contents are indistinguishable to a catalog-row read.
        let replaced = AppState(database: db, secretStore: TestSecretStore(), downloadManager: fixture.manager,
            testHooks: .init(afterFinalResumeCheckpointRead: {
                do { try bytes.write(to: url, options: .atomic) } catch { Issue.record(error) }
            }))
        do {
            _ = try await replaced.prepareDownloadWatchPlayback(stored, action: .openEpisode(coordinate),
                historyCommitFence: ResumeHistoryCommitFence())
            Issue.record("A chapter proof survived a replacement after the final bookmark read.")
        } catch DownloadWatchPlaybackError.episodeChapterUnavailable {}
        #expect(try Data(contentsOf: url) == bytes)
        #expect(app.activePlayerSession == nil && replaced.activePlayerSession == nil)
        await fixture.manager.shutdownAndAwaitAllJobs()
    }

    @Test @MainActor
    func downloadPlayRechecksTheReleaseBeforeOfferingAResumePosition() async throws {
        let fixture = try await NextFixture()
        defer { fixture.removeDirectory() }
        var exact = try #require(try await fixture.db.fetchDownloadTask(id: "next"))
        let savedRelease = try #require(StreamRecoveryContext(infoHash: String(repeating: "a", count: 40),
            preferredService: .realDebrid, seasonNumber: 3, episodeNumber: 1, mediaID: fixture.series, mediaType: .series,
            resolvedFileName: exact.fileName, resolvedFileSizeBytes: exact.expectedPlaybackBytes))
        exact.recoveryContext = savedRelease
        try await fixture.db.saveDownloadTask(exact)
        try await fixture.db.saveWatchHistory(.init(id: "online-checkpoint", mediaId: fixture.series,
            episodeId: fixture.targetID, title: "Étoile", progress: 53.5, duration: 240,
            recoveryContextJSON: String(decoding: try JSONEncoder().encode(savedRelease), as: UTF8.self),
            watchedAt: fixture.now.addingTimeInterval(2), isCompleted: false))

        var replacement = exact
        var conflicting = savedRelease
        conflicting.infoHash = String(repeating: "b", count: 40)
        replacement.recoveryContext = conflicting
        let changed = replacement
        let db = fixture.db
        let app = AppState(database: db, secretStore: TestSecretStore(), downloadManager: fixture.manager,
            testHooks: .init(beforeFinalResumeCopyRead: { try? await db.saveDownloadTask(changed) }))
        do {
            _ = try await app.prepareDownloadWatchPlayback(exact, action: .play)
            Issue.record("Play offered the old position after the file's release evidence changed.")
        } catch DownloadWatchPlaybackError.checkpointChanged {}
        #expect(app.activePlayerSession == nil)
        #expect(try await fixture.db.fetchWatchHistory(mediaId: fixture.series, episodeId: fixture.targetID)?.progress == 53.5)
        await fixture.manager.shutdownAndAwaitAllJobs()
    }

    @Test @MainActor
    func knownEditionRetainsResumeButEvenAnIsolatedSearchResultCannotBorrowItsPosition() async throws {
        let fixture = try await NextFixture()
        defer { fixture.removeDirectory() }
        let exact = try await fixture.saveDownload(id: "feature-original", episodeID: fixture.targetID, season: 3, number: 1)
        let alternate = try await fixture.saveDownload(id: "feature-alternate", episodeID: fixture.targetID, season: 3, number: 1)
        try await fixture.db.saveWatchHistory(.init(id: "unknown-edition", mediaId: fixture.series,
            episodeId: fixture.targetID, title: "Étoile", progress: 53.5, duration: 240,
            watchedAt: fixture.now.addingTimeInterval(1), isCompleted: false))
        let ambiguous = try await fixture.app.downloadWatchPlaybackSnapshot(in: [exact])
        #expect(ambiguous.resumesByID.isEmpty)
        for file in [exact, alternate] {
            let play = try await fixture.app.prepareDownloadWatchPlayback(file, action: .play)
            #expect(play.playbackScope == .downloadsOnly && !play.playbackScope.allowsOnlineFeatures)
            #expect(play.stream.streamURL == file.destinationURL)
            #expect(play.downloadedStart(for: play.stream, episodeID: file.episodeId) == .beginning)
        }

        let context = try #require(StreamRecoveryContext(infoHash: String(repeating: "a", count: 40),
            preferredService: .realDebrid, seasonNumber: 3, episodeNumber: 1, mediaID: fixture.series, mediaType: .series,
            resolvedFileName: exact.fileName, resolvedFileSizeBytes: exact.expectedPlaybackBytes))
        try await fixture.db.saveWatchHistory(.init(id: "proven-edition", mediaId: fixture.series,
            episodeId: fixture.targetID, title: "Étoile", progress: 53.5, duration: 240,
            recoveryContextJSON: String(decoding: try JSONEncoder().encode(context), as: UTF8.self),
            watchedAt: fixture.now.addingTimeInterval(2), isCompleted: false))
        let proven = try await fixture.app.downloadWatchPlaybackSnapshot(in: [exact, alternate])
        let position = try #require(proven.resumesByID[exact.id])
        #expect(position.time == 53.5)
        #expect(proven.resumesByID[alternate.id] == nil)
        let playAlternate = try await fixture.app.prepareDownloadWatchPlayback(alternate, action: .play)
        #expect(playAlternate.downloadedStart(for: playAlternate.stream, episodeID: fixture.targetID) == .beginning)
        #expect(playAlternate.playbackScope == .downloadsOnly && playAlternate.stream.streamURL == alternate.destinationURL)
        await #expect(throws: DownloadWatchPlaybackError.self) {
            try await fixture.app.prepareDownloadWatchPlayback(alternate, action: .resume(position))
        }
        await fixture.manager.shutdownAndAwaitAllJobs()
    }

    @Test @MainActor
    func stalePositionPrivacyChangeAndReplacedFileCannotOpenAnOldAction() async throws {
        let fixture = try await NextFixture()
        defer { fixture.removeDirectory() }
        let rows = try await fixture.manager.listDownloads()
        let snapshot = try await fixture.app.downloadWatchPlaybackSnapshot(in: rows)
        let shown = try #require(snapshot.resumesByID["previous"])
        try await fixture.db.saveWatchHistory(.init(id: "new-checkpoint", mediaId: fixture.series,
            episodeId: "s02e06", title: "Étoile", progress: 64.125, duration: 240,
            watchedAt: fixture.now.addingTimeInterval(2), isCompleted: false))
        do {
            _ = try await fixture.app.prepareDownloadWatchPlayback(shown.task, action: .resume(shown))
            Issue.record("An old timestamp silently opened the updated checkpoint")
        } catch DownloadWatchPlaybackError.checkpointChanged {}

        let updated = try await fixture.app.downloadWatchPlaybackSnapshot(in: rows)
        let fresh = try #require(updated.resumesByID["previous"])
        #expect(fresh.time == 64.125)
        try await fixture.app.settingsManager.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        let privateSnapshot = try await fixture.app.downloadWatchPlaybackSnapshot(in: rows)
        #expect(privateSnapshot.resumesByID.isEmpty && privateSnapshot.suggestion == nil)
        do {
            _ = try await fixture.app.prepareDownloadWatchPlayback(fresh.task, action: .resume(fresh))
            Issue.record("A retained Resume action opened after entering Guest Mode")
        } catch DownloadWatchPlaybackError.checkpointChanged {}
        let privatePlay = try await fixture.app.prepareDownloadWatchPlayback(fresh.task, action: .play)
        #expect(privatePlay.downloadedStart(for: privatePlay.stream, episodeID: fresh.task.episodeId) == .beginning)

        var replaced = fresh.task
        replaced.destinationPath = fixture.dir.appendingPathComponent("replacement.mp4").path
        try Data(repeating: 4, count: 8).write(to: try #require(replaced.destinationURL))
        try await fixture.db.saveDownloadTask(replaced)
        do {
            _ = try await fixture.app.prepareDownloadWatchPlayback(fresh.task, action: .startOver)
            Issue.record("A retained Start Over action opened a replacement file")
        } catch DownloadWatchPlaybackError.copyChanged {}
        #expect(fixture.app.activePlayerSession == nil)
        await fixture.manager.shutdownAndAwaitAllJobs()
    }

    @Test @MainActor
    func savedLocalProgressSurvivesColdReopenAndAnIndistinguishableSecondReleaseName() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("local-copy-history-\(UUID())", isDirectory: true)
        let directory = root.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("history.sqlite").path
        let movieID = "movie-omdb-tt1234567"
        let initial = DownloadTask(id: "disk-copy-a", mediaId: movieID, fileName: "The.Last.Light.mp4",
            status: .completed, bytesWritten: 8, totalBytes: 8,
            destinationPath: directory.appendingPathComponent("original.mp4").path, mediaTitle: "The Last Light")
        let initialURL = try #require(initial.destinationURL)
        try Data(repeating: 1, count: 8).write(to: initialURL)
        do {
            let database = try DatabaseManager(path: path)
            try await database.migrate()
            try await database.saveDownloadTask(initial)
            let manager = DownloadManager(database: database, downloadsDirectory: directory, resumePersistedDownloadsOnInit: false)
            let app = AppState(database: database, secretStore: TestSecretStore(), downloadManager: manager)
            let request = try await app.prepareDownloadWatchPlayback(initial, action: .startOver)
            let checkpoint = try #require(PlayerWatchProgressPolicy.makeSnapshot(mediaId: request.mediaId,
                episodeId: request.episodeId, mediaTitle: request.mediaTitle, stream: request.stream,
                currentTime: 79.375, duration: 240))
            try await database.saveWatchHistory(checkpoint)
            await manager.shutdownAndAwaitAllJobs()
        }

        let reopened = try DatabaseManager(path: path)
        try await reopened.migrate()
        var alternate = initial
        alternate.id = "disk-copy-b"
        alternate.destinationPath = directory.appendingPathComponent("alternate.mp4").path
        let alternateURL = try #require(alternate.destinationURL)
        try Data(repeating: 2, count: 8).write(to: alternateURL)
        try await reopened.saveDownloadTask(alternate)
        let manager = DownloadManager(database: reopened, downloadsDirectory: directory, resumePersistedDownloadsOnInit: false)
        let app = AppState(database: reopened, secretStore: TestSecretStore(), downloadManager: manager)
        let snapshot = try await app.downloadWatchPlaybackSnapshot(in: manager.listDownloads())
        #expect(snapshot.resumesByID[alternate.id] == nil)
        let resume = try #require(snapshot.resumesByID[initial.id])
        let fingerprint = try #require(resume.checkpoint.downloadedCopyFingerprint)
        #expect(fingerprint.count == 64)
        let request = try await app.prepareDownloadWatchPlayback(initial, action: .resume(resume))
        #expect(request.stream.streamURL == initialURL)
        #expect(request.downloadedStart(for: request.stream, episodeID: nil) == .resume(79.375))
        #expect(resume.checkpoint.streamURL == nil && resume.checkpoint.recoveryContextJSON == nil)
        #expect(request.stream.localCheckpointFingerprint == fingerprint)
        let roundTrip = try JSONDecoder().decode(StreamInfo.self, from: JSONEncoder().encode(request.stream))
        #expect(roundTrip.localCheckpointFingerprint == nil)
        #expect(!resume.checkpoint.matchesPlaybackCopy(roundTrip))
        #expect(!resume.checkpoint.matchesPlaybackCopy(request.stream.withStreamURL(alternateURL)))
        let preview = MediaPreview(id: movieID, type: .movie, title: initial.mediaTitle)
        let fromHistory = try #require(try await app.resolveContinueWatchingSession(history: resume.checkpoint, preview: preview))
        #expect(fromHistory.stream.streamURL == initialURL)
        #expect(fromHistory.continueWatchingResume(for: fromHistory.stream, episodeID: nil) == 79.375)

        // Losing the original must not make the single remaining cut exact.
        try FileManager.default.removeItem(at: initialURL)
        await #expect(throws: ContinueWatchingResumeError.savedDownloadUnavailable) {
            try await app.resolveContinueWatchingSession(history: resume.checkpoint, preview: preview)
        }
        let remaining = try await app.downloadWatchPlaybackSnapshot(in: manager.listDownloads())
        #expect(remaining.resumesByID.isEmpty)
        let play = try await app.prepareDownloadWatchPlayback(alternate, action: .play)
        #expect(play.downloadedStart(for: play.stream, episodeID: nil) == .beginning)
        #expect(try await reopened.fetchMoviePlaybackCheckpoint(mediaID: movieID) == resume.checkpoint)
        await manager.shutdownAndAwaitAllJobs()
    }

    @Test @MainActor
    func inPlayerResumeAndSourceHandoffEnforceTheSameEpisodeCopy() async throws {
        let fixture = try await NextFixture()
        defer { fixture.removeDirectory() }
        let selected = try #require(try await fixture.manager.playableDownload(id: "next"))
        let request = try await fixture.app.prepareDownloadWatchPlayback(selected, action: .startOver)
        let saved = try #require(PlayerWatchProgressPolicy.makeSnapshot(mediaId: request.mediaId,
            episodeId: request.episodeId, mediaTitle: request.mediaTitle, stream: request.stream,
            currentTime: 51.25, duration: 240, watchedAt: fixture.now.addingTimeInterval(5)))
        try await fixture.db.saveWatchHistory(saved)
        let sibling = try await fixture.saveDownload(id: "same-episode-alternate", episodeID: fixture.targetID, season: 3, number: 1)
        let library = try await fixture.app.playerSavedEpisodes(mediaID: fixture.series, includesProgress: true)
        let history = try #require(library.history?[fixture.targetID])
        let files = library.seasons.flatMap(\.files)
        let exact = try #require(files.first { $0.id == selected.id })
        let alternate = try #require(files.first { $0.id == sibling.id })
        #expect(exact.playbackHistory(history, mediaID: fixture.series) == history)
        #expect(alternate.playbackHistory(history, mediaID: fixture.series) == nil)
        let opened = try await fixture.app.openPlayerSavedEpisode(exact, mediaID: fixture.series, resuming: history)
        #expect(opened.stream.streamURL == selected.destinationURL)
        let handoff = try #require(opened.resume)
        #expect(handoff.position(for: opened.stream, episodeID: exact.episode.id) == 51.25)
        #expect(handoff.position(for: opened.stream, episodeID: "s2e1") == nil)
        do {
            _ = try await fixture.app.openPlayerSavedEpisode(alternate, mediaID: fixture.series, resuming: history)
            Issue.record("The player's Downloads list applied history to another cut")
        } catch PlayerSavedEpisodeError.checkpointCopyUnavailable {}
        let target = PlayerSessionRequest.NextEpisodeCandidate(episode: exact.episode)
        let viaCatalog = try await fixture.app.continuePlayerEpisode(next: target, mediaId: fixture.series,
            imdbId: nil, tmdbId: nil, title: "Étoile", resumeHistory: history, scope: .downloadsOnly)
        #expect(viaCatalog.streamURL == selected.destinationURL)
        let updated = try #require(PlayerWatchProgressPolicy.makeSnapshot(mediaId: request.mediaId,
            episodeId: request.episodeId, mediaTitle: request.mediaTitle, stream: request.stream,
            currentTime: 72, duration: 240, watchedAt: fixture.now.addingTimeInterval(8)))
        try await fixture.db.saveWatchHistory(updated)
        #expect(handoff.position(for: opened.stream, episodeID: exact.episode.id) == 51.25)
        await #expect(throws: PlayerSavedEpisodeError.checkpointCopyUnavailable) {
            try await fixture.app.openPlayerSavedEpisode(exact, mediaID: fixture.series, resuming: history)
        }
        try await fixture.app.settingsManager.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        let updatedHistory = try #require(try await fixture.app.playerSavedEpisodes(
            mediaID: fixture.series, includesProgress: true).history?[fixture.targetID])
        #expect(updatedHistory.progress == 72)
        await #expect(throws: PlayerSavedEpisodeError.checkpointCopyUnavailable) {
            try await fixture.app.openPlayerSavedEpisode(exact, mediaID: fixture.series, resuming: updatedHistory)
        }
        try await fixture.app.settingsManager.setBool(key: SettingsKeys.guestModeEnabled, value: false)
        try FileManager.default.removeItem(at: opened.stream.streamURL)
        do {
            _ = try await fixture.app.continuePlayerEpisode(next: target, mediaId: fixture.series,
                imdbId: nil, tmdbId: nil, title: "Étoile", resumeHistory: updatedHistory, scope: .standard)
            Issue.record("Catalog Resume tried a fallback after the known copy was lost")
        } catch PlayerSavedEpisodeError.checkpointCopyUnavailable {}
        let explicitBeginning = try await fixture.app.openPlayerSavedEpisode(alternate, mediaID: fixture.series)
        #expect(explicitBeginning.stream.streamURL == sibling.destinationURL)
        #expect(explicitBeginning.resume == nil)
        #expect(handoff.position(for: explicitBeginning.stream, episodeID: exact.episode.id) == nil)
        await fixture.manager.shutdownAndAwaitAllJobs()
    }

    @Test
    func preFingerprintDatabaseUpgradePreservesCheckpointsAndDownloadPaths() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let task = task("old-download", season: 1, episode: 2, path: "/managed/Downloads/before.mp4")
        let checkpoint = WatchHistory(id: "v24-position", mediaId: task.mediaId, episodeId: task.episodeId,
            title: task.mediaTitle, progress: 58.875, duration: 300, watchedAt: Date(timeIntervalSince1970: 1_795_000_000),
            isCompleted: false)
        try await db.saveDownloadTask(task)
        try await db.saveWatchHistory(checkpoint)
        let stored = try #require(try await db.fetchWatchHistory(mediaId: task.mediaId, episodeId: task.episodeId))
        try await db.writeInTransaction { raw in
            try raw.execute(sql: "ALTER TABLE watch_history DROP COLUMN downloadedCopyFingerprint")
            try raw.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'v25_watch_history_downloaded_copy'")
        }
        try await db.migrate()
        #expect(try await db.fetchWatchHistory(mediaId: task.mediaId, episodeId: task.episodeId) == stored)
        #expect(try await db.fetchDownloadTask(id: task.id)?.destinationPath == task.destinationPath)
        var relocated = task
        relocated.destinationPath = "/preserved/Downloads/before.mp4"
        #expect(DownloadPlaybackPolicy.fingerprint(for: relocated) == DownloadPlaybackPolicy.fingerprint(for: task))
        relocated.destinationPath = "/preserved/Downloads/another.mp4"
        #expect(DownloadPlaybackPolicy.fingerprint(for: relocated) != DownloadPlaybackPolicy.fingerprint(for: task))
    }

    private actor FinalWatchReadCount {
        private(set) var value = 0

        func increment() -> Int {
            value += 1
            return value
        }
    }

    #if os(visionOS)
    private struct RetainedDownloads: View {
        let app: AppState
        let model: DownloadsViewModel

        var body: some View {
            let covered = app.activePlayerSession != nil
            VStack {
                Text(covered ? "Player above downloads" : "Downloads uncovered")
                NavigationStack { DownloadsView(viewModel: model) }
                    .environment(\.browserCoveredByHostedPlayback, covered)
            }
            .environment(app)
        }
    }

    @MainActor @Test func theRetainedDownloadsShelfUsesTheLastCheckpointOnReveal() async throws {
        let fixture = try await NextFixture()
        defer { fixture.removeDirectory() }
        let app = fixture.app
        let file = try #require(try await fixture.db.fetchDownloadTask(id: "next"))
        let copy = try #require(DownloadPlaybackPolicy.fingerprint(for: file))
        func commit(_ time: TimeInterval) async throws {
            try await fixture.db.saveWatchHistory(.init(id: "return", mediaId: fixture.series,
                episodeId: fixture.targetID, title: "Étoile", progress: time, duration: 240,
                downloadedCopyFingerprint: copy, watchedAt: fixture.now.addingTimeInterval(time), isCompleted: false))
        }
        try await commit(42)
        let vm = DownloadsViewModel(appState: app, downloadManager: fixture.manager)
        await vm.load()
        let domain = "cover-downloads-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let view = RetainedDownloads(app: app, model: vm)
            .defaultAppStorage(defaults).environment(\.artworkDemandSuspended, true)
        let host = SwiftUIViewDiagnosticHost.LiveHost(view, width: 1100, height: 1200)
        defer { host.close() }
        // The Continue Watching card's button reads "Resume <title>,
        // <episode> from <time>". Every other mounted check finds elements by
        // label, not by casting a SwiftUI node for its identifier. Series
        // rows below use the same wording, so start at the card's heading.
        func headline() -> String? {
            let labels = SwiftUIViewDiagnosticHost.elements(host.rootView).compactMap(\.accessibilityLabel)
            guard let card = labels.firstIndex(of: "Continue Watching") else { return nil }
            return labels[card...].first { $0.hasPrefix("Resume Étoile, ") }
        }
        func showing(_ time: TimeInterval) -> Bool {
            guard let label = headline() else { return false }
            return label.hasSuffix(" from " + time.formattedDuration)
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { showing(42) }, "\(host.accessibleText())")
        let request = try await app.prepareDownloadWatchPlayback(file, action: .play)
        app.activePlayerSession = request
        try #require(await SwiftUIViewDiagnosticHost.waitUntil {
            host.accessibleText().contains("Player above downloads")
        })
        for position in [81.0, 132.0] {
            try await commit(position)
            NotificationCenter.default.post(name: .watchHistoryDidChange, object: nil)
        }
        #expect(showing(42))
        app.activePlayerSession = nil
        try #require(await SwiftUIViewDiagnosticHost.waitUntil {
            host.accessibleText().contains("Downloads uncovered") && showing(132)
        })
        #expect(app.downloadsBrowseWorkspace.selectedTab == .watch)
        #expect(!showing(42) && !showing(81))
    }
    #endif

    private struct NextFixture {
        let dir: URL
        let db: DatabaseManager
        let manager: DownloadManager
        let app: AppState
        let series = "series-omdb-tt1234576"
        let targetID = "episode-omdb-tt1234589"
        let now = Date()

        @MainActor init() async throws {
            dir = FileManager.default.temporaryDirectory.appendingPathComponent("download-next-\(UUID())", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            do {
                db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
                try await db.migrate()
                manager = DownloadManager(database: db, downloadsDirectory: dir, resumePersistedDownloadsOnInit: false)
                app = AppState(database: db, secretStore: TestSecretStore(), downloadManager: manager)
                try await db.saveMediaItem(MediaItem(id: series, type: .series, title: "Étoile"))
                let target = Episode(id: targetID, mediaId: series, seasonNumber: 3,
                                     episodeNumber: 1, title: "Fresh Start", stillPath: "/vpstudio-qa-artwork-next.jpg")
                _ = try await saveDownload(id: "previous", episodeID: "s02e06", season: 2, number: 6)
                _ = try await saveDownload(id: "next", episodeID: targetID, season: 3, number: 1)
                try await db.saveEpisodes([target])
                try await db.saveWatchHistory(WatchHistory(id: "previous-resume", mediaId: series, episodeId: "s02e06",
                    title: "Étoile", progress: 32, duration: 240, watchedAt: now.addingTimeInterval(-30), isCompleted: false))
                try await db.saveWatchHistory(WatchHistory(id: "season-finished", mediaId: series, episodeId: "s02e07",
                    title: "Étoile", progress: 240, duration: 240,
                    lastFrameImagePath: "/frames/series-omdb-tt1234576-s02e07.jpg", watchedAt: now, isCompleted: true),
                    nextEpisode: .init(episode: target))
            } catch {
                try? FileManager.default.removeItem(at: dir)
                throw error
            }
        }

        func removeDirectory() { try? FileManager.default.removeItem(at: dir) }

        @discardableResult
        func saveDownload(id: String, episodeID: String, season: Int, number: Int, suffix: String = "mp4") async throws -> DownloadTask {
            let file = dir.appendingPathComponent("\(id).\(suffix)")
            try Data(repeating: 2, count: 8).write(to: file)
            let download = DownloadTask(id: id, mediaId: series, episodeId: episodeID, fileName: file.lastPathComponent,
                status: .completed, bytesWritten: 8, totalBytes: 8, destinationPath: file.path,
                mediaTitle: "Étoile", mediaType: "series", seasonNumber: season, episodeNumber: number)
            try await db.saveDownloadTask(download)
            return download
        }
    }
}
