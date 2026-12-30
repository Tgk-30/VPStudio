import Foundation
import Testing
#if os(visionOS)
import SwiftUI
import UIKit
#endif
@testable import VPStudio

@Suite("Resume from an exact Search result")
@MainActor
struct SearchSpotlightResumeTests {
    @Test func quickActionRequiresAConfirmedEmptyHistoryForThisExactResult() {
        var workspace = SearchSpotlightResumeWorkspace()
        let target = SearchSpotlightResumeWorkspace.Target(resultID: "a", query: "Film", searchGeneration: 1, dataGeneration: 0)
        let other = SearchSpotlightResumeWorkspace.Target(resultID: "b", query: "Film", searchGeneration: 1, dataGeneration: 0)
        let read = workspace.request(for: target)
        #expect(!workspace.confirmsNoContinuation(nil))
        #expect(!workspace.confirmsNoContinuation(read))
        workspace.fail(read, current: read)
        #expect(!workspace.confirmsNoContinuation(read))
        workspace.complete(nil, request: read, current: read)
        #expect(workspace.confirmsNoContinuation(read))
        #expect(!workspace.confirmsNoContinuation(workspace.request(for: other)))
        workspace.invalidate(keepingCard: true)
        #expect(!workspace.confirmsNoContinuation(read))
    }

    @Test func viewportKeepsTheResumeSlotWhileItsHistoryIsBeingRechecked() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Search/SearchView.swift"),
                                encoding: .utf8)
        #expect(source.contains("spotlightResumeWorkspace.presentation("))
        #expect(source.contains("resumeSummary: presentation?.selection.resumeLayoutSummary"))
        #expect(source.contains("savedEpisode: presentation?.verifiedSelection?.destination"))
        #expect(source.contains("invalidateSpotlightResume(keepingCard: true)"))
    }

    @Test func savedPositionSpellsOutTheEpisodeAndDoesNotInventProgress() {
        let item = MediaPreview(id: "series-omdb-tt14986406", type: .series, title: "Bleach: Thousand-Year Blood War")
        var episode = item
        episode.seasonNumber = 3; episode.episodeNumber = 1; episode.episodeId = "s3e1"
        let known = WatchHistory(id: "resume", mediaId: item.id, episodeId: episode.episodeId, title: item.title,
            progress: 3_723, duration: 7_446, watchedAt: .now, isCompleted: false)
        let selection = SearchSpotlightResume(history: known, destination: episode, position: 3_723)
        #expect(selection.episodeLabel == "Season 3 · Episode 1")
        #expect(selection.positionLabel == "Resume from 1:02:03")
        #expect(selection.progressFraction == 0.5)

        var unknown = known
        unknown.duration = 0
        let withoutDuration = SearchSpotlightResume(history: unknown, destination: episode, position: 3_723)
        #expect(withoutDuration.positionLabel == selection.positionLabel)
        #expect(withoutDuration.progressFraction == nil)
        #expect(withoutDuration.resumeLayoutSummary != selection.resumeLayoutSummary)
        unknown.duration = 12
        #expect(SearchSpotlightResume(history: unknown, destination: episode, position: 3_723).progressFraction == nil)
        unknown.duration = .infinity
        #expect(SearchSpotlightResume(history: unknown, destination: episode, position: 3_723).progressFraction == nil)
    }

    @Test func aCombinedSourceOnlyShowsProgressInsideTheSavedEpisodesOwnInterval() {
        var episode = MediaPreview(id: "series-tmdb-1336", type: .series, title: "The Long Way Round")
        episode.seasonNumber = 2; episode.episodeNumber = 4; episode.episodeId = "s2e4"
        let history = WatchHistory(id: "episode", mediaId: episode.id, episodeId: episode.episodeId,
            title: episode.title, progress: 1_800, duration: 4_800, watchedAt: .now, isCompleted: false,
            episodeInterval: 1_200..<2_400)
        let resume = SearchSpotlightResume(history: history, destination: episode, position: 1_800)
        #expect(resume.episodeLabel == "Season 2 · Episode 4")
        #expect(resume.positionLabel == "Resume from 10:00")
        #expect(resume.position == 1_800 && resume.progressFraction == 0.5)

        for time in [1_199.0, 2_400, 2_401, .nan] {
            #expect(SearchSpotlightResume(history: history, destination: episode, position: time).progressFraction == nil)
        }
    }

    @Test func stagedResumeKeepsOnlyLayoutUntilTheNewHistoryReadCommits() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let item = MediaPreview(id: "movie-tmdb-3421", type: .movie, title: "After the Storm")
        try await database.saveMediaItem(.init(id: item.id, type: .movie, title: item.title))
        func save(_ position: Double, secondsLater: Double, completed: Bool = false) async throws {
            try await database.saveWatchHistory(.init(id: "after-storm", mediaId: item.id, title: item.title,
                progress: position, duration: 2_000, watchedAt: .now.addingTimeInterval(secondsLater), isCompleted: completed))
        }
        try await save(742, secondsLater: 0)
        let target = SearchSpotlightResumeWorkspace.Target(
            resultID: item.id, query: item.title, searchGeneration: 3, dataGeneration: 0)
        var workspace = SearchSpotlightResumeWorkspace()
        let prior = workspace.request(for: target)
        let cached = try #require(try await SearchSpotlightResume.load(spotlight: item, query: item.title, database: database))
        workspace.complete(cached, request: prior, current: prior)
        #expect(!workspace.confirmsNoContinuation(prior))
        #expect(workspace.presentation(for: target, request: prior)?.verifiedSelection?.position == 742)

        // Enter playback, then simulate returning before the DB reply.
        #expect(workspace.presentation(for: target, request: nil)?.verifiedSelection == nil)
        workspace.invalidate(keepingCard: true)
        let returnRead = workspace.request(for: target)
        workspace.complete(cached, request: prior, current: returnRead)
        #expect(workspace.presentation(for: target, request: returnRead)?.status == .checking)
        #expect(workspace.presentation(for: target, request: returnRead)?.verifiedSelection == nil)
        workspace.fail(returnRead, current: returnRead)
        #expect(workspace.presentation(for: target, request: returnRead)?.status == .unavailable)
        #expect(workspace.presentation(for: target, request: returnRead)?.verifiedSelection == nil)

        try await save(803, secondsLater: 4)
        workspace.invalidate(keepingCard: true)
        let retry = workspace.request(for: target)
        let refreshed = try await SearchSpotlightResume.load(spotlight: item, query: item.title, database: database)
        workspace.complete(refreshed, request: retry, current: retry)
        #expect(workspace.presentation(for: target, request: retry)?.verifiedSelection?.position == 803)
        var privacyReset = workspace
        privacyReset.invalidate(keepingCard: false)
        let privateRequest = privacyReset.request(for: target)
        privacyReset.complete(refreshed, request: retry, current: privateRequest)
        #expect(privacyReset.presentation(for: target, request: privateRequest) == nil)
        let newQuery = SearchSpotlightResumeWorkspace.Target(
            resultID: item.id, query: "After the Storm (2024)", searchGeneration: 4, dataGeneration: 0)
        #expect(workspace.presentation(for: newQuery, request: workspace.request(for: newQuery)) == nil)

        try await save(2_000, secondsLater: 8, completed: true)
        workspace.invalidate(keepingCard: true)
        let completion = workspace.request(for: target)
        #expect(workspace.presentation(for: target, request: completion)?.status == .checking)
        workspace.complete(try await SearchSpotlightResume.load(spotlight: item, query: item.title, database: database),
            request: completion, current: completion)
        #expect(workspace.presentation(for: target, request: completion) == nil)

        workspace.invalidate(keepingCard: false)
        workspace.complete(cached, request: completion, current: workspace.request(for: target))
        #expect(workspace.presentation(for: target, request: workspace.request(for: target)) == nil)
    }

    @Test(arguments: ["S02E05", "2x05 [2022]"])
    func typedEpisodeResolvesItsActualReadyCopyAndNeverAnotherEpisodesCheckpoint(coordinate: String) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("search-resume-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = try DatabaseManager(path: folder.appendingPathComponent("search.sqlite").path)
        try await database.migrate()
        let preview = MediaPreview(id: "series-omdb-tt14986406", type: .series,
            title: "Bleach: Thousand-Year Blood War", year: 2022)
        let target = Episode(id: "opaque-episode-5", mediaId: preview.id, seasonNumber: 2, episodeNumber: 5, title: "Episode Five")
        try await database.saveMediaItem(.init(id: preview.id, type: .series, title: preview.title))
        try await database.saveEpisodes([target])
        let history = WatchHistory(id: "target", mediaId: preview.id, episodeId: target.id, title: preview.title,
            progress: 3.25, duration: 12, watchedAt: .now.addingTimeInterval(-60), isCompleted: false)
        try await database.saveWatchHistory(history)
        try await database.saveWatchHistory(.init(id: "other", mediaId: preview.id, episodeId: "S03E01", title: preview.title,
            progress: 8, duration: 60, watchedAt: .now, isCompleted: false))
        let source = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/NativeMedia/WatchTogetherSilent.mp4")
        let file = folder.appendingPathComponent("Exact.mp4")
        try FileManager.default.copyItem(at: source, to: file)
        let length = Int64(try #require(file.resourceValues(forKeys: [.fileSizeKey]).fileSize))
        try await database.saveDownloadTask(.init(id: "exact", mediaId: preview.id, episodeId: target.id,
            fileName: file.lastPathComponent, status: .completed, bytesWritten: length, totalBytes: length,
            destinationPath: file.path, mediaTitle: preview.title, mediaType: "series", seasonNumber: 2, episodeNumber: 5))

        let query = "bleach thousand year blood wars \(coordinate)"
        let selected = try #require(try await SearchSpotlightResume.load(spotlight: preview, query: query, database: database))
        #expect(selected.destination.episodeId == target.id)
        #expect(selected.description == "S2 · E5 · 0:03")
        #expect(selected.position == 3.25)
        let latest = try #require(try await SearchSpotlightResume.load(spotlight: preview,
            query: "bleach tybw", database: database))
        #expect(latest.destination.seasonNumber == 3 && latest.destination.episodeNumber == 1)
        #expect(latest.position == 8)
        #expect(try await SearchSpotlightResume.load(spotlight: preview, query: "bleach tybw S02E06", database: database) == nil)
        #expect(try await SearchSpotlightResume.load(spotlight: preview, query: "bleach", database: database) == nil)

        let manager = DownloadManager(database: database, downloadsDirectory: folder, resumePersistedDownloadsOnInit: false)
        let state = AppState(database: database, secretStore: TestSecretStore(), downloadManager: manager)
        let request = try #require(try await state.resolveContinueWatchingSession(history: selected.history,
            preview: selected.destination, requiresCurrentCheckpoint: true))
        #expect(request.episodeId == target.id && request.stream.streamURL == file)
        #expect(request.continueWatchingResume(for: request.stream, episodeID: target.id) == 3.25)
        #expect(await state.confirmEmbeddedPlayback(request.stream) == .allowed)
        #expect(await state.confirmEmbeddedPlayback(request.stream, ownsLaunch: { false }) == .superseded)
        #if os(visionOS)
        let savedDefault = try await state.settingsManager.getString(key: SettingsKeys.playerPlaybackMode)
        #expect(savedDefault == nil)
        let route = PlayerEngineSelector().engineOrder(for: request.stream, playbackMode: .resolved(savedDefault))
        // KSPlayer Direct is the unsaved default.
        #expect(route == [.ksPlayer])
        #endif
        #expect(state.activePlayerSession == nil)
        #expect(try await database.fetchDownloadTasks().map(\.id) == ["exact"])

        var newer = history
        newer.watchedAt = .now
        newer.progress = 5
        try await database.saveWatchHistory(newer)
        await #expect(throws: ContinueWatchingResumeError.checkpointChanged) {
            try await state.resolveContinueWatchingSession(history: selected.history,
                preview: selected.destination, requiresCurrentCheckpoint: true)
        }
        await manager.shutdownAndAwaitAllJobs()
    }

    @Test func exactMovieUsesCurrentIncompletePositionAndNeverTheOlderEdition() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let modern = MediaPreview(id: "movie-omdb-tt7788990", type: .movie, title: "Quiet River", year: 2024)
        let old = MediaPreview(id: "movie-omdb-tt7788991", type: .movie, title: "Quiet River", year: 1980)
        for item in [modern, old] {
            try await database.saveMediaItem(.init(id: item.id, type: .movie, title: item.title, year: item.year))
            try await database.saveWatchHistory(.init(id: item.id, mediaId: item.id, title: item.title,
                progress: item == modern ? 80.25 : 180, duration: 600, watchedAt: .now, isCompleted: false))
        }
        let active = try #require(try await SearchSpotlightResume.load(spotlight: modern,
            query: "Quiet River (2024)", database: database))
        #expect(active.destination.id == modern.id && active.description == "From 1:20")
        #expect(try await SearchSpotlightResume.load(spotlight: old, query: "Quiet River (2024)", database: database) == nil)
        let state = AppState(database: database, secretStore: TestSecretStore())
        #expect(try await state.resolveContinueWatchingSession(history: active.history, preview: active.destination,
            requiresCurrentCheckpoint: true) == nil)
        #expect(try await database.fetchDownloadTasks().isEmpty)
        try await database.saveWatchHistory(.init(id: "finished", mediaId: modern.id, title: modern.title,
            progress: 600, duration: 600, watchedAt: .now.addingTimeInterval(1), isCompleted: true))
        #expect(try await SearchSpotlightResume.load(spotlight: modern, query: "Quiet River", database: database) == nil)
    }

    @Test(arguments: [false, true], ["newer", "completed", "queued", "unrelated-queued", "unrelated-write", "marked-sibling", "marked-current", "steady"])
    func seriesResumeRechecksTheScopeThatSuppliedTheVisibleCard(explicitEpisode: Bool, change: String) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("search-title-handoff-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try DatabaseManager(path: directory.appendingPathComponent("resume.sqlite").path)
        try await database.migrate()
        let title = MediaPreview(id: "series-omdb-tt14986406", type: .series,
            title: "Bleach: Thousand-Year Blood War", year: 2022)
        let later = Episode(id: "opaque-next-episode", mediaId: "series-tmdb-37854", seasonNumber: 3, episodeNumber: 1)
        let unrelatedID = "series-omdb-tt7123456"
        try await database.saveMediaItem(.init(id: title.id, type: .series, title: title.title, tmdbId: 37_854))
        try await database.saveMediaItem(.init(id: unrelatedID, type: .series, title: "Independent series"))
        let file = directory.appendingPathComponent("On-device.mp4")
        let fixture = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/NativeMedia/WatchTogetherSilent.mp4")
        try FileManager.default.copyItem(at: fixture, to: file)
        let size = Int64(try #require(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize))
        let download = DownloadTask(id: "last-episode-copy", mediaId: title.id, episodeId: "s2e4",
            fileName: file.lastPathComponent, status: .completed, bytesWritten: size, totalBytes: size,
            destinationPath: file.path, mediaTitle: title.title, mediaType: "series", seasonNumber: 2, episodeNumber: 4)
        try await database.saveDownloadTask(download)
        let fingerprint = try #require(DownloadPlaybackPolicy.fingerprint(for: download))
        let initial = try await database.saveWatchHistory(.init(id: "earlier", mediaId: title.id, episodeId: "s2e4",
            title: title.title, progress: 3.25, duration: 12, downloadedCopyFingerprint: fingerprint,
            watchedAt: Date(timeIntervalSince1970: 1_000), isCompleted: false))
        let query = explicitEpisode ? "bleach thousand year blood wars S02E04" : "bleach thousand year blood wars"
        let shown = try #require(try await SearchSpotlightResume.load(spotlight: title, query: query, database: database))
        #expect(shown.history.id == initial.id)
        let copyRead = SearchResumeHandoffGate()
        let siblingWrite = SearchResumeHandoffGate()
        let downloads = DownloadManager(database: database, downloadsDirectory: directory, resumePersistedDownloadsOnInit: false)
        let state = AppState(database: database, secretStore: TestSecretStore(), downloadManager: downloads,
            testHooks: .init(beforeFinalResumeCopyRead: { await copyRead.pause() }))
        let fence = ResumeHistoryCommitFence()
        var reply: Result<PlayerSessionRequest?, Error>?
        let request = Task { @MainActor in
            do {
                reply = .success(try await state.resolveContinueWatchingSession(history: shown.history,
                    preview: shown.destination, requiresCurrentCheckpoint: true,
                    requiresLatestSeriesCheckpoint: !explicitEpisode, historyCommitFence: fence))
            } catch { reply = .failure(error) }
        }

        guard await copyRead.arrived() else {
            await copyRead.release()
            await request.value
            await downloads.shutdownAndAwaitAllJobs()
            Issue.record("Resume did not reach its final saved-copy read")
            return
        }
        let newHistory = WatchHistory(id: "later", mediaId: later.mediaId, episodeId: later.id, title: title.title,
            progress: change == "completed" ? 900 : 83, duration: 900,
            watchedAt: Date(timeIntervalSince1970: 1_020), isCompleted: change == "completed")
        var pending: Task<Void, Never>?
        do {
            switch change {
            case "newer", "completed":
                try await database.saveWatchHistory(newHistory, catalogEpisode: later)
            case "marked-sibling":
                try await database.markEpisodeWatched(mediaId: later.mediaId, episodeId: later.id,
                    title: title.title, catalogEpisode: later, reviewedAt: newHistory.watchedAt)
                #expect(try await SearchSpotlightResume.load(spotlight: title, query: query, database: database) == shown)
            case "marked-current":
                try await database.markEpisodeWatched(mediaId: title.id, episodeId: "s2e4",
                    title: title.title, reviewedAt: newHistory.watchedAt)
            case "unrelated-write":
                try await database.saveWatchHistory(.init(id: "unrelated", mediaId: unrelatedID, episodeId: "s1e3",
                    title: "Independent series", progress: 150, duration: 900,
                    watchedAt: newHistory.watchedAt, isCompleted: false))
            case "queued", "unrelated-queued":
                let key = PlaybackCheckpointReadKey(mediaID: change == "queued" ? later.mediaId : unrelatedID, episodeID: later.id)
                pending = state.playbackCheckpointQueue.enqueue(checkpoint: key) {
                    await siblingWrite.pause()
                    if change == "queued" {
                        do { try await database.saveWatchHistory(newHistory, catalogEpisode: later) }
                        catch { Issue.record(error) }
                    }
                }
                #expect(await siblingWrite.arrived())
            default: break
            }
            if ["newer", "completed", "unrelated-write", "marked-sibling", "marked-current"].contains(change) {
                fence.recordHistoryChange()
                #expect(fence.hasUnconfirmedChanges)
            }
        } catch {
            await copyRead.release()
            await siblingWrite.release()
            await request.value
            await pending?.value
            await downloads.shutdownAndAwaitAllJobs()
            throw error
        }
        await copyRead.release()
        if pending != nil {
            let shouldWait = change == "queued" && !explicitEpisode
            let quickDeadline = ContinuousClock.now + .milliseconds(240)
            while reply == nil && ContinuousClock.now < quickDeadline { try await Task.sleep(for: .milliseconds(5)) }
            #expect((reply == nil) == shouldWait)
        }
        await siblingWrite.release()
        await request.value
        await pending?.value
        await downloads.shutdownAndAwaitAllJobs()
        let outcome = try #require(reply)
        if change == "marked-current" || (!explicitEpisode && ["newer", "completed", "queued"].contains(change)) {
            #expect(throws: ContinueWatchingResumeError.checkpointChanged) { try outcome.get() }
            let reloaded = try await SearchSpotlightResume.load(spotlight: title, query: query, database: database)
            if ["completed", "marked-current"].contains(change) {
                #expect(reloaded == nil)
            } else {
                #expect(reloaded?.destination.episodeId == later.id && reloaded?.position == 83)
            }
        } else {
            let resolved = try #require(try outcome.get())
            #expect(fence.isConfirmed)
            #expect(resolved.episodeId == "s2e4" && resolved.initialContinueWatchingResume == 3.25)
            #expect(resolved.stream.streamURL == file && resolved.stream.localCheckpointFingerprint == fingerprint)
            if change == "marked-sibling" {
                #expect(try await SearchSpotlightResume.load(spotlight: title, query: query, database: database) == shown)
                #expect(try await database.fetchWatchHistory(mediaId: title.id, episodeId: later.id)?.isCompleted == true)
            }
        }
        #expect(state.activePlayerSession == nil)
        #expect(try await database.fetchDownloadTasks().map(\.id) == [download.id])
    }

    @Test func markingTheResumedEpisodeThroughAnotherCatalogIDDoesNotReviveItsOldCheckpoint() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let title = MediaPreview(id: "series-omdb-tt14986406", type: .series,
            title: "Bleach: Thousand-Year Blood War", year: 2022)
        let current = Episode(id: "episode-omdb-tt9012345", mediaId: title.id, seasonNumber: 2, episodeNumber: 4)
        let alias = "series-omdb-tt14986406-s2e4"
        let date = Date(timeIntervalSince1970: 1_000)
        try await database.saveMediaItem(.init(id: title.id, type: .series, title: title.title))
        let checkpoint = try await database.saveWatchHistory(.init(id: "playing", mediaId: title.id, episodeId: current.id,
            title: title.title, progress: 84, duration: 600, watchedAt: date, isCompleted: false), catalogEpisode: current)
        #expect(try await SearchSpotlightResume.load(spotlight: title, query: title.title, database: database)?.position == 84)

        // A legacy import can retain both rows; the read must still honor
        // completion of the selected episode under a proven alias.
        let marker = WatchHistory(id: "imported-mark", mediaId: title.id, episodeId: alias, title: title.title,
            progress: 1, duration: 1, watchedAt: date.addingTimeInterval(2), isCompleted: true)
        try await database.writeInTransaction { try marker.insert($0) }
        #expect(try await database.fetchWatchHistory(mediaId: title.id, episodeId: current.id) == checkpoint)
        for query in [title.title, "\(title.title) S02E04"] {
            #expect(try await SearchSpotlightResume.load(spotlight: title, query: query, database: database) == nil)
        }
    }

    @Test func owningSearchRouteRevalidatesPrivacyAndCheckpointBeforeOpening() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Search/SearchView.swift"), encoding: .utf8)
        #expect(source.contains("!viewModel.isUsingYAWFCatalog, !viewModel.catalogNeedsReload"))
        #expect(source.contains("scope == spotlightResumeReadScope && verifiedSpotlightResume(in: scope) == selection"))
        #expect(source.contains("preview: selection.destination, requiresCurrentCheckpoint: true"))
        #expect(source.contains("requiresLatestSeriesCheckpoint: selection.destination.type == .series"))
        #expect(source.contains("openDetail(for: selection.destination, action: .chooseSources)"))
        #expect(source.contains("opening.scope != scope { cancelSpotlightResumeOpening() }"))
        #expect(source.contains("!isShowingDeviceCatalog && !isShowingFilters && !isShowingMetadataSettings"))
        #expect(source.components(separatedBy: "SettingsKeys.guestModeEnabled").count >= 3)
    }

    #if os(visionOS)
    @Test(arguments: [false, true], [false, true])
    func verifiedCheckingOpeningAndUnavailableLeaveTheGridAtTheSamePoint(largest: Bool, isMovie: Bool) throws {
        let item = isMovie
            ? MediaPreview(id: "movie-omdb-tt7788990", type: .movie, title: "Quiet River", year: 2024)
            : MediaPreview(id: "series-omdb-tt14986406", type: .series, title: "Bleach: Thousand-Year Blood War", year: 2022)
        var episode = item
        if !isMovie {
            episode.episodeId = "s2e5"; episode.seasonNumber = 2; episode.episodeNumber = 5
        }
        let history = WatchHistory(id: "slot", mediaId: item.id, episodeId: episode.episodeId,
            title: item.title, progress: 742, duration: isMovie ? 0 : 1_380, watchedAt: .now, isCompleted: false)
        let selection = SearchSpotlightResume(history: history, destination: episode, position: 742)
        var measured: [Int] = []
        for (name, status, opening) in [
            ("verified", SearchSpotlightResumeReadStatus.ready, false), ("checking", .checking, false),
            ("unavailable", .unavailable, false), ("opening", .ready, true),
        ] {
            let content = SearchResultStage(spotlight: item, hasOtherResults: true, onSpotlightSelect: { _ in },
                resume: selection, isResuming: opening, resumeReadStatus: status) {
                    Color(red: 1, green: 0, blue: 1).frame(height: 40)
                }
                .frame(width: largest ? 400 : 660)
                .background(VPColor.abyss)
                .environment(\.colorScheme, .dark)
                .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
            let renderer = ImageRenderer(content: content)
            renderer.scale = 1
            let image = try #require(renderer.cgImage)
            measured.append(try #require(firstMarkerY(in: image)))
            if let folder = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_SEARCH_RESUME_OUTPUT"] {
                try #require(renderer.uiImage?.pngData()).write(to: URL(fileURLWithPath: folder)
                    .appendingPathComponent("slot-\(name)-\(largest ? "ax5" : "standard")\(isMovie ? "-movie" : "").png"))
            }
        }
        #expect(Set(measured).count == 1)
        print("QA_SEARCH_RESUME_SLOT largest=\(largest) movie=\(isMovie) measurements=\(measured)")
    }

    @Test(arguments: [false, true])
    func measuredResumeInsertionKeepsTheSameGridPoint(largest: Bool) throws {
        let item = MediaPreview(id: "series-omdb-tt14986406", type: .series,
            title: "Bleach: Thousand-Year Blood War", year: 2022)
        let history = WatchHistory(id: "geometry", mediaId: item.id, episodeId: "s2e5",
            title: item.title, progress: 742, duration: 1_380, watchedAt: .now, isCompleted: false)
        var episode = item
        episode.episodeId = history.episodeId
        episode.seasonNumber = 2
        episode.episodeNumber = 5
        let resume = SearchSpotlightResume(history: history, destination: episode, position: 742)
        let width: CGFloat = largest ? 400 : 660
        func position(_ resume: SearchSpotlightResume?) throws -> CGFloat {
            // A one-color fixture marks the first grid row on the real stage.
            let stage = SearchResultStage(spotlight: item, hasOtherResults: true,
                onSpotlightSelect: { _ in }, resume: resume) {
                Color(red: 1, green: 0, blue: 1).frame(height: 180)
            }
            .frame(width: width)
            .background(.black)
            .environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
            let renderer = ImageRenderer(content: stage)
            renderer.scale = 1
            let rendered = try #require(renderer.cgImage)
            return CGFloat(try #require(firstMarkerY(in: rendered)))
        }
        let before = try position(nil)
        let after = try position(resume)
        #expect(after > before + 40)
        print("QA_SEARCH_RESUME_GRID largest=\(largest) before=\(before) after=\(after)")
        let bare = SearchViewportLayout(width: width, posterWidth: 170, spacing: 16,
            textSize: largest ? "accessibility5" : "large", spotlightID: item.id, gridOrigin: before)
        var ready = bare
        ready.gridOrigin = after
        let bookmark = SearchViewportBookmark(offset: before + 51, layout: bare, visibleID: "neighbor")
        #expect(bookmark.target(in: ready, contains: { $0 == "neighbor" }) == .point(after + 51))
        let returned = SearchViewportBookmark(offset: after + 51, layout: ready, visibleID: "neighbor")
        #expect(returned.target(in: bare, contains: { $0 == "neighbor" }) == .point(before + 51))
    }

    private func firstMarkerY(in image: CGImage) -> Int? {
        let width = image.width
        let height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        return bytes.withUnsafeMutableBytes { buffer -> Int? in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return (0..<height).first { y in
                let offset = (y * width + width / 2) * 4
                return buffer[offset] > 240 && buffer[offset + 1] < 15 && buffer[offset + 2] > 240
            }
        }
    }

    @Test(arguments: [("standard", false, false), ("ax5", true, false), ("opening-ax5", true, true)])
    func resumePresentationKeepsDetailsAndTheExactEpisodeActionReadable(name: String, largest: Bool, opening: Bool) throws {
        let preview = MediaPreview(id: "series-omdb-tt14986406", type: .series, title: "Bleach: Thousand-Year Blood War", year: 2022)
        var episode = preview
        episode.episodeId = "s02e05"; episode.seasonNumber = 2; episode.episodeNumber = 5
        let history = WatchHistory(id: "render", mediaId: preview.id, episodeId: episode.episodeId, title: preview.title,
            progress: 742.0, duration: 1380, watchedAt: .now, isCompleted: false)
        let selection = SearchSpotlightResume(history: history, destination: episode, position: 742)
        let content = SearchResultStage(spotlight: preview, hasOtherResults: true,
            onSpotlightSelect: { _ in Issue.record("Rendering must not open details") }, resume: selection, isResuming: opening,
            onResume: { Issue.record("Rendering must not play") },
            onCancelResume: { Issue.record("Rendering must not cancel") }) { EmptyView() }
            .frame(width: largest ? 400 : 660)
            .padding(16)
            .background(VPColor.abyss)
            .environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        let rendered = try #require(renderer.uiImage)
        #expect(rendered.size.height > 240)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_SEARCH_RESUME_OUTPUT"] {
            let png = try #require(rendered.pngData())
            try png.write(to: URL(fileURLWithPath: output).appendingPathComponent("resume-\(name).png"))
        }
    }
    #endif
}

@Suite("Search survives playback return", .serialized)
@MainActor
struct SearchPlaybackReturnTests {
    private var standardLayout: SearchViewportLayout { layout(width: 1_080) }

    private func layout(width: CGFloat, spotlight: String? = nil) -> SearchViewportLayout {
        SearchViewportLayout(width: width, posterWidth: 170, spacing: 16, textSize: "large", spotlightID: spotlight)
    }

    @Test func uniqueMatchCannotBeReusedForAnotherGenerationOrDraft() async throws {
        let film = Fixtures.mediaPreview(id: "film", title: "Harbor Passage", year: 2024)
        let other = Fixtures.mediaPreview(id: "b", title: "Harbor Passage Two", year: 2025)
        let service = PagedProvider(pages: [[film, other]])
        let model = SearchViewModel(metadataService: service, paginationCooldown: .zero)
        model.search(queryText: film.title)
        try await waitForIdle(model)
        let stamp = model.searchGeneration
        #expect(model.quickTitleDestination(film, query: film.title, generation: stamp) == film)
        #expect(model.quickTitleDestination(other, query: film.title, generation: stamp) == nil)
        #expect(model.quickTitleDestination(film, query: film.title, generation: stamp - 1) == nil)
        model.queryDraft = "Something Else"
        #expect(model.quickTitleDestination(film, query: film.title, generation: stamp) == nil)
    }

    @Test func twoExactEditionsMustNotOfferInstantPlay() async throws {
        let film = Fixtures.mediaPreview(id: "film", title: "Harbor Passage", year: 2024)
        let remake = Fixtures.mediaPreview(id: "remake", title: film.title, year: 2025)
        let service = PagedProvider(pages: [[film, remake]])
        let model = SearchViewModel(metadataService: service, paginationCooldown: .zero)
        model.search(queryText: film.title)
        try await waitForIdle(model)
        #expect(model.exactTitleMatches.count == 2)
        #expect(model.quickTitleDestination(film, query: film.title, generation: model.searchGeneration) == nil)
    }

    @Test func postPlayerResumeRowRemovalAndReturnDoesNotReplayTheOldAbsoluteOffset() async throws {
        let exact = Fixtures.mediaPreview(id: "harbor", title: "Harbor Passage", year: 2024)
        let rows = (1...4).map { Fixtures.mediaPreview(id: "row-\($0)", title: "Other Title \($0)") }
        let service = PagedProvider(pages: [[exact, rows[0]], Array(rows.dropFirst())])
        let model = SearchViewModel(metadataService: service, paginationCooldown: .zero)
        model.search(queryText: exact.title)
        try await waitForIdle(model)
        model.loadMore()
        try await waitForIdle(model)
        let currentPage = model.currentPage
        let presentedResults = model.results
        try #require(model.displayedTitleSpotlight == exact)
        let anchor = rows[2].id
        var withResume = layout(width: 1_080, spotlight: exact.id)
        withResume.gridOrigin = 312
        var withoutResume = withResume
        withoutResume.gridOrigin = 211

        let initial = UUID()
        #expect(model.attachSearchViewport(owner: initial, layout: withResume) == .start)
        model.rememberSearchViewport(offset: 754, layout: withResume, owner: initial, visibleID: anchor)
        model.detachSearchViewport(owner: initial)
        let returning = UUID()
        #expect(model.attachSearchViewport(owner: returning, layout: withoutResume) == .point(653))
        model.beginSearchViewportSettlement(owner: returning, layout: withoutResume)
        model.rememberSearchViewport(offset: 653, layout: withoutResume, owner: returning, visibleID: anchor)
        // The history read can finish before the returning scroll view has
        // published its first settled geometry sample.
        let ready = UUID()
        #expect(model.attachSearchViewport(owner: ready, layout: withResume) == .point(754))
        model.rememberSearchViewport(offset: 12, layout: withoutResume, owner: returning, visibleID: rows[0].id)
        #expect(model.searchViewportBookmark?.offset == 754)
        #expect(model.currentPage == currentPage && model.results == presentedResults)
        #expect(await service.calls == [1, 2])
    }

    @Test func measuredBannerChangeDoesNotOverrideOtherReflowOrJumpAReaderIntoTheGrid() {
        var original = layout(width: 1_080, spotlight: "exact")
        original.gridOrigin = 360
        var shifted = original
        shifted.gridOrigin = 220
        let reading = SearchViewportBookmark(offset: 100, layout: original, visibleID: "poster")
        #expect(reading.target(in: shifted, contains: { _ in true }) == .point(100))
        let removed = SearchViewportBookmark(offset: 260, layout: original, visibleID: "poster")
        #expect(removed.target(in: shifted, contains: { _ in true }) == .point(220))
        var wrapped = layout(width: 640, spotlight: "exact")
        wrapped.gridOrigin = 450
        let deep = SearchViewportBookmark(offset: 660, layout: original, visibleID: "poster")
        #expect(deep.target(in: wrapped, contains: { _ in true }) == .result("poster"))
        shifted.gridOrigin = .infinity
        #expect(deep.target(in: shifted, contains: { _ in true }) == .result("poster"))
    }

    @Test func returningAboveTheGridKeepsReadingPositionInsteadOfAStalePoster() async throws {
        let title = "Harbor Passage"
        let exact = Fixtures.mediaPreview(id: "harbor", title: title, year: 2024)
        let related = Fixtures.mediaPreview(id: "related", title: "Passage by Sea", year: 2023)
        let deep = Fixtures.mediaPreview(id: "deep", title: "A Different Coast", year: 2025)
        let remake = Fixtures.mediaPreview(id: "remake", title: title, year: 2026)
        let provider = PagedProvider(pages: [[exact, related], [deep], [remake]])
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        model.search(queryText: title)
        try await waitForIdle(model)
        model.loadMore()
        try await waitForIdle(model)
        try #require(model.displayedTitleSpotlight?.id == exact.id)

        var initialLayout = layout(width: 1_080, spotlight: exact.id)
        initialLayout.gridOrigin = 430
        let initial = UUID()
        _ = model.attachSearchViewport(owner: initial, layout: initialLayout, allowsAutomaticPaging: false)
        model.searchViewportVisibilityChanged([deep.id], owner: initial)
        model.rememberSearchViewport(offset: 810, layout: initialLayout, owner: initial, visibleID: deep.id)
        // Scroll back to read the exact match. SwiftUI no longer reports
        // visible posters, but the workspace still knows the previous row.
        model.searchViewportVisibilityChanged([], owner: initial)
        model.rememberSearchViewport(offset: 128, layout: initialLayout, owner: initial, visibleID: nil)
        #expect(model.searchViewportBookmark?.visibleID == deep.id)
        model.detachSearchViewport(owner: initial)

        let wrapped = SearchViewportLayout(width: 704, posterWidth: 190, spacing: 16,
            textSize: "accessibility5", spotlightID: exact.id, gridOrigin: 690)
        let returned = UUID()
        #expect(model.attachSearchViewport(owner: returned, layout: wrapped, allowsAutomaticPaging: false) == .point(128))
        var shorter = wrapped
        shorter.gridOrigin = 96
        #expect(model.attachSearchViewport(owner: UUID(), layout: shorter, allowsAutomaticPaging: false) == .point(96))
        #expect(model.currentPage == 2 && model.results.count == 3)
        #expect(await provider.calls == [1, 2])

        // An ambiguous later title correctly retires the banner. Don’t send
        // the viewer into the previous grid row when its prefix disappears.
        model.loadMore()
        try await waitForIdle(model)
        #expect(model.displayedTitleSpotlight == nil)
        #expect(model.attachSearchViewport(owner: UUID(), layout: layout(width: 704), allowsAutomaticPaging: false) == .start)
        #expect(model.currentPage == 3 && Set(model.results.map(\.id)) == [exact.id, related.id, deep.id, remake.id])
        #expect(await provider.calls == [1, 2, 3])
    }

    @Test func firstEligiblePageRanksTheExactTitleFirstButOnlyShowsItOnceAfterReturn() async throws {
        let title = "Harbor Passage"
        let filtered = Fixtures.mediaPreview(id: "previous", title: title, year: 1980)
        let other = Fixtures.mediaPreview(id: "neighbor", title: "Fog at the Harbor", year: 2024)
        let exact = Fixtures.mediaPreview(id: "current", title: title, year: 2024)
        let later = Fixtures.mediaPreview(id: "new-page", title: "A Different Coast", year: 2025)
        let secondMatch = Fixtures.mediaPreview(id: "remake", title: title, year: 2026)
        let service = PagedProvider(pages: [[filtered], [other, exact], [later], [secondMatch]])
        let model = SearchViewModel(metadataServiceFactory: { _ in service }, paginationCooldown: .zero)
        let configuration = MetadataProviderConfiguration(omdbApiKey: "fixture")
        model.configure(configuration: configuration)
        model.yearRangePreset = .recent
        model.search(queryText: title)
        try await waitForIdle(model)
        let spotlight = try #require(model.exactTitleSpotlight)
        #expect(spotlight == exact && model.currentPage == 2)
        // The first page was filtered away. The following page ranks exact
        // matches ahead of alternatives even when it supplies the first grid.
        #expect(model.results == [exact, other])
        let grid = model.searchGridRows(excluding: spotlight.id)
        #expect(Array(grid) == [other])

        let viewLayout = layout(width: 1_080, spotlight: spotlight.id)
        let original = UUID()
        _ = model.attachSearchViewport(owner: original, layout: viewLayout)
        model.rememberSearchViewport(offset: 142, layout: viewLayout, owner: original, visibleID: other.id)
        model.detachSearchViewport(owner: original)
        model.restoreAfterNavigation(configuration: configuration)
        #expect(model.attachSearchViewport(owner: UUID(), layout: viewLayout) == .point(142))
        #expect(Array(model.searchGridRows(excluding: spotlight.id)) == [other])

        model.loadMore()
        try await waitForIdle(model)
        #expect(Array(model.searchGridRows(excluding: model.exactTitleSpotlight?.id)) == [other, later])
        #expect(Array(grid) == [other]) // A held view snapshot stays stable.
        model.loadMore()
        try await waitForIdle(model)
        #expect(model.exactTitleSpotlight == nil)
        #expect(Array(model.searchGridRows(excluding: model.exactTitleSpotlight?.id)) == [exact, other, later, secondMatch])
        #expect(await service.calls == [1, 2, 3, 4])
    }

    @Test func nonLeadingSpotlightIsNeitherDuplicatedNorUsedAsAReturnAnchor() {
        let model = SearchViewModel()
        let lead = Fixtures.mediaPreview(id: "lead", title: "A Different Coast")
        let spotlight = Fixtures.mediaPreview(id: "spotlight", title: "Harbor Passage")
        let later = Fixtures.mediaPreview(id: "later", title: "The Last Voyage")
        model.results = [lead, spotlight, later]
        let original = UUID()
        let first = layout(width: 1_080, spotlight: spotlight.id)
        _ = model.attachSearchViewport(owner: original, layout: first)
        model.rememberSearchViewport(offset: 720, layout: first, owner: original, visibleID: lead.id)
        model.searchViewportVisibilityChanged([spotlight.id, later.id, lead.id], owner: original)
        model.detachSearchViewport(owner: original)

        let narrower = layout(width: 760, spotlight: spotlight.id)
        #expect(model.attachSearchViewport(owner: UUID(), layout: narrower) == .result(lead.id))
        #expect(model.searchViewportBookmark?.visibleNeighbors == [lead.id, later.id])
        #expect(Array(model.searchGridRows(excluding: spotlight.id)) == [lead, later])
    }

    @Test func exactTitleSurvivesReturnAndUnrelatedPagesButDoesNotHideARemake() async throws {
        let exact = Fixtures.mediaPreview(id: "exact-1931", title: "Frankenstein", year: 1931)
        let sequel = Fixtures.mediaPreview(id: "sequel", title: "Bride of Frankenstein", year: 1935)
        let retelling = Fixtures.mediaPreview(id: "retelling", title: "Mary Shelley's Frankenstein", year: 1994)
        let remake = Fixtures.mediaPreview(id: "remake-2025", title: "Frankenstein", year: 2025)
        let service = PagedProvider(pages: [[sequel, exact], [retelling], [remake]])
        let model = SearchViewModel(metadataServiceFactory: { _ in service }, paginationCooldown: .zero)
        let config = MetadataProviderConfiguration(omdbApiKey: "fixture")
        model.configure(configuration: config)
        model.search(queryText: "Frankenstein")
        try await waitForIdle(model)
        #expect(model.results.map(\.id) == [exact.id, sequel.id])
        #expect(model.exactTitleSpotlight == exact)

        let featuredLayout = layout(width: 1_080, spotlight: exact.id)
        let original = UUID()
        #expect(model.attachSearchViewport(owner: original, layout: featuredLayout) == .start)
        model.rememberSearchViewport(offset: 271, layout: featuredLayout, owner: original, visibleID: sequel.id)
        model.detachSearchViewport(owner: original)
        model.restoreAfterNavigation(configuration: config)
        #expect(model.attachSearchViewport(owner: UUID(), layout: featuredLayout) == .point(271))
        #expect(model.exactTitleSpotlight == exact)

        model.loadMore()
        try await waitForIdle(model)
        #expect(model.exactTitleSpotlight == exact)
        #expect(model.results.map(\.id) == [exact.id, sequel.id, retelling.id])
        model.loadMore()
        try await waitForIdle(model)
        #expect(model.exactTitleSpotlight == nil)
        #expect(model.results.map(\.id) == [exact.id, sequel.id, retelling.id, remake.id])
        #expect(model.attachSearchViewport(owner: UUID(), layout: standardLayout) == .result(sequel.id))
        #expect(await service.calls == [1, 2, 3])
    }

    @Test func lateExactResultsDoNotInsertABannerAndExplicitSortIsRespected() async throws {
        let exact = Fixtures.mediaPreview(id: "exact-1931", title: "Frankenstein", year: 1931)
        let sequel = Fixtures.mediaPreview(id: "sequel", title: "Bride of Frankenstein", year: 1935)
        let service = PagedProvider(pages: [[sequel], [exact]])
        let model = SearchViewModel(metadataService: service, paginationCooldown: .zero)
        model.search(queryText: "Frankenstein")
        try await waitForIdle(model)
        #expect(model.exactTitleSpotlight == nil)
        model.loadMore()
        try await waitForIdle(model)
        #expect(model.results.map(\.id) == [sequel.id, exact.id])
        #expect(model.exactTitleSpotlight == nil)

        let mixed = PagedProvider(pages: [[exact, sequel]])
        let sorted = SearchViewModel(metadataService: mixed)
        sorted.sortOption = .releaseDateDesc
        sorted.search(queryText: "Frankenstein")
        try await waitForIdle(sorted)
        #expect(sorted.results.map(\.id) == [sequel.id, exact.id])
        #expect(sorted.exactTitleSpotlight == nil)
    }

    @Test func aSingleExactTitleIsFeaturedImmediatelyWithoutSpendingTheNextPage() async throws {
        let exact = Fixtures.mediaPreview(id: "exact-1931", title: "Frankenstein", year: 1931)
        let sequel = Fixtures.mediaPreview(id: "sequel", title: "Bride of Frankenstein", year: 1935)
        let remake = Fixtures.mediaPreview(id: "remake", title: "Frankenstein", year: 2025)
        let service = PagedProvider(pages: [[exact], [sequel], [remake]])
        let model = SearchViewModel(metadataService: service, paginationCooldown: .zero)
        model.search(queryText: "Frankenstein")
        try await waitForIdle(model)
        #expect(model.hasMore && model.currentPage == 1)
        #expect(model.displayedTitleSpotlight == exact)
        let firstGridRows = model.searchGridRows(excluding: model.displayedTitleSpotlight?.id)
        #expect(firstGridRows.isEmpty)
        #expect(!model.shouldTriggerPagination(for: exact.id))
        // Don't run old-build automatic paging in this control. Check the
        // admission decision first; a tap is still allowed to advance.
        #expect(await service.calls == [1])
        model.loadMore()
        try await waitForIdle(model)
        #expect(model.displayedTitleSpotlight == exact)
        #expect(Array(model.searchGridRows(excluding: model.displayedTitleSpotlight?.id)) == [sequel])
        #expect(model.shouldTriggerPagination(for: sequel.id))
        model.loadMore()
        try await waitForIdle(model)
        #expect(model.displayedTitleSpotlight == nil)
        #expect(Array(model.searchGridRows(excluding: nil)) == [exact, sequel, remake])
        #expect(await service.calls == [1, 2, 3])
    }

    @Test func theReportedBleachSearchOffersTheSequelAndItsOwnCheckpointBeforeLaterPages() async throws {
        let query = "bleach thousand year blood wars"
        let exact = Fixtures.mediaPreview(id: "series-omdb-tt14986406", type: .series,
            title: "Bleach: Thousand-Year Blood War", year: 2022, tmdbId: nil)
        let previous = Fixtures.mediaPreview(id: "series-omdb-tt0434665", type: .series, title: "Bleach", year: 2004, tmdbId: nil)
        let provider = PagedProvider(pages: [[exact], [previous]])
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        for item in [exact, previous] {
            try await database.saveMediaItem(.init(id: item.id, type: .series, title: item.title))
        }
        try await database.saveWatchHistory(.init(id: "sequel", mediaId: exact.id, episodeId: "s2e4", title: exact.title,
            progress: 143, duration: 1_300, watchedAt: .now.addingTimeInterval(-2), isCompleted: false))
        try await database.saveWatchHistory(.init(id: "original", mediaId: previous.id, episodeId: "s1e4", title: previous.title,
            progress: 321, duration: 1_300, watchedAt: .now, isCompleted: false))

        model.search(queryText: query)
        try await waitForIdle(model)
        #expect(model.results == [exact] && model.hasMore && !model.hasProvisionalTitleResults)
        let spotlight = try #require(model.displayedTitleSpotlight)
        #expect(spotlight == exact)
        let resume = try #require(try await SearchSpotlightResume.load(spotlight: spotlight, query: query, database: database))
        #expect(resume.destination.id == exact.id && resume.destination.episodeId == "s2e4")
        #expect(resume.position == 143 && resume.positionLabel == "Resume from 2:23")
        let owner = UUID()
        _ = model.attachSearchViewport(owner: owner, layout: layout(width: 900, spotlight: spotlight.id))
        model.searchViewportVisibilityChanged([spotlight.id], owner: owner)
        #expect(!model.isLoadingMore && model.currentPage == 1)
        #expect(await provider.calls == [1])
    }

    @Test func returningKeepsPagesAnchorAndPagination() async throws {
        let service = PagedProvider()
        let model = SearchViewModel(metadataServiceFactory: { _ in service }, paginationCooldown: .zero)
        let config = MetadataProviderConfiguration(omdbApiKey: "fixture")
        model.configure(configuration: config)
        model.search(queryText: "Movie")
        try await waitForIdle(model)
        model.loadMore()
        try await waitForIdle(model)
        let ids = model.results.map(\.id)
        let generation = model.searchGeneration
        let originalSurface = UUID()
        #expect(model.attachSearchViewport(owner: originalSurface, layout: standardLayout) == .start)
        model.rememberSearchViewport(offset: 627, layout: standardLayout, owner: originalSurface, visibleID: ids.last)
        model.cancelInFlightWork()
        model.detachSearchViewport(owner: originalSurface)
        model.restoreAfterNavigation(configuration: config)
        #expect(model.results.map(\.id) == ids)
        #expect(model.currentPage == 2)
        #expect(model.visibleResultID == ids.last)
        #expect(model.attachSearchViewport(owner: UUID(), layout: standardLayout) == .point(627))
        #expect(model.searchGeneration == generation)
        #expect(await service.calls == [1, 2])
        model.loadMore()
        try await waitForIdle(model)
        #expect(model.currentPage == 3)
        #expect(Set(model.results.map(\.id)).count == 60)
        #expect(await service.calls == [1, 2, 3])
    }

    @Test func explicitRefreshStillRequeriesAndClearsTheOldAnchor() async throws {
        let service = PagedProvider()
        let model = SearchViewModel(metadataServiceFactory: { _ in service })
        let config = MetadataProviderConfiguration(omdbApiKey: "fixture")
        model.configure(configuration: config)
        model.search(queryText: "Movie")
        try await waitForIdle(model)
        let originalSurface = UUID()
        _ = model.attachSearchViewport(owner: originalSurface, layout: standardLayout)
        model.rememberSearchViewport(offset: 627, layout: standardLayout, owner: originalSurface, visibleID: model.results.last?.id)
        model.restoreAfterNavigation(configuration: config, forceReload: true)
        try await waitForIdle(model)
        #expect(await service.calls == [1, 1])
        #expect(model.visibleResultID == nil)
        // Late geometry from the previous generation cannot undo the reset.
        model.rememberSearchViewport(offset: 701, layout: standardLayout, owner: originalSurface, visibleID: "stale")
        #expect(model.searchViewportBookmark == nil)
        #expect(model.attachSearchViewport(owner: UUID(), layout: standardLayout) == .start)
    }

    #if os(visionOS)
    @Test func retainedTitleSpotlightDoesNotShiftTheViewportWhileRetryIsInFlight() async throws {
        let exact = Fixtures.mediaPreview(id: "harbor", title: "Harbor Passage", year: 2024)
        let other = Fixtures.mediaPreview(id: "other", title: "Harbor Passage at Dawn", year: 2025)
        let visible = Fixtures.mediaPreview(id: "visible", title: "Farther From Shore", year: 2025)
        let service = PagedProvider(pages: [[other, exact], [visible], [Fixtures.mediaPreview(id: "tail")]])
        let model = SearchViewModel(metadataService: service, paginationCooldown: .zero)
        defer { Task { await service.releaseFirstPage(fail: true) } }
        model.search(queryText: exact.title)
        try await waitForIdle(model)
        model.loadMore()
        try await waitForIdle(model)
        try #require(model.displayedTitleSpotlight == exact && model.currentPage == 2)
        try renderStage(model, state: "delivered")
        let owner = UUID()
        _ = model.attachSearchViewport(owner: owner, layout: layout(width: 1_080, spotlight: exact.id))
        model.rememberSearchViewport(offset: 267, layout: layout(width: 1_080, spotlight: exact.id),
                                     owner: owner, visibleID: visible.id)
        model.detachSearchViewport(owner: owner)

        await service.holdNextFirstPage()
        model.search(queryText: exact.title)
        try #require(await waitForHeldFirstPage(service))
        #expect(model.isSearching && model.currentPage == 2 && model.hasMore)
        #expect(model.exactTitleSpotlight == exact, "The model already retains the confirmed title.")
        let refreshedLayout = layout(width: 1_080, spotlight: model.displayedTitleSpotlight?.id)
        #expect(model.displayedTitleSpotlight == exact)
        #expect(model.attachSearchViewport(owner: UUID(), layout: refreshedLayout) == .point(267))
        #expect(model.searchGridRows(excluding: model.displayedTitleSpotlight?.id).map(\.id) == [other.id, visible.id])
        try renderStage(model, state: "refreshing")

        await service.releaseFirstPage(fail: true)
        try await waitForIdle(model)
        #expect(model.error != nil && model.currentPage == 2)
        #expect(model.displayedTitleSpotlight == exact)
        try renderStage(model, state: "failed")

        await service.holdNextFirstPage()
        model.search(queryText: "Unrelated")
        try #require(await waitForHeldFirstPage(service))
        #expect(model.displayedTitleSpotlight == nil)
        #expect(model.results.isEmpty && model.searchViewportBookmark == nil)
        await service.releaseFirstPage(fail: true)
        try await waitForIdle(model)
    }

    private func renderStage(_ model: SearchViewModel, state: String) throws {
        guard let output = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_SEARCH_REFRESH_OUTPUT"] else { return }
        let spotlight = model.displayedTitleSpotlight
        let rows = model.searchGridRows(excluding: spotlight?.id)
        for (width, size) in [(720.0, DynamicTypeSize.large), (400.0, .accessibility5)] {
            let preferences = VPAppearanceStore.shared.preferences
            let cardWidth = preferences.posterSize.width(accessibilitySize: size.isAccessibilitySize)
            let spacing = preferences.density.spacing
            let columns = [GridItem(.adaptive(minimum: cardWidth + 4), spacing: spacing,
                                    alignment: size.isAccessibilitySize ? .top : nil)]
            let stage = SearchResultStage(spotlight: spotlight, hasOtherResults: !rows.isEmpty,
                onSpotlightSelect: { _ in }) {
                LazyVGrid(columns: columns, spacing: spacing) {
                    ForEach(rows) { item in
                        MediaCardView(item: item)
                    }
                }
            }
            .frame(width: width, alignment: .leading)
            .padding(16)
            .background(Color(white: 0.12))
            .environment(\.colorScheme, .dark)
            .environment(\.artworkDemandSuspended, true)
            .environment(\.dynamicTypeSize, size)
            let renderer = ImageRenderer(content: stage)
            renderer.scale = 1
            let image = try #require(renderer.uiImage)
            #expect(image.size.height >= cardWidth * 1.5)
            let data = try #require(image.pngData())
            try data.write(to: URL(fileURLWithPath: output).appendingPathComponent("\(state)-\(Int(width)).png"))
        }
    }
    #endif

    @Test func aDifferentSubmittedTitleDoesNotPresentThePreviousPagesAsItsResults() async throws {
        let destination = Fixtures.mediaPreview(id: "dune", title: "Dune", year: 2021)
        let service = PagedProvider(firstPagesByQuery: ["Dune": [destination]])
        let model = SearchViewModel(metadataService: service, paginationCooldown: .zero)
        model.search(queryText: "Movie")
        try await waitForIdle(model)
        model.loadMore()
        try await waitForIdle(model)
        try #require(model.results.count == 40 && model.currentPage == 2)
        let owner = UUID()
        _ = model.attachSearchViewport(owner: owner, layout: standardLayout)
        model.rememberSearchViewport(offset: 433, layout: standardLayout, owner: owner, visibleID: model.results.last?.id)

        await service.holdNextFirstPage()
        model.search(queryText: "Dune")
        let held = await waitForHeldFirstPage(service)
        #expect(held)
        #expect(model.submittedQuery == "Dune")
        #expect(model.isSearching)
        #expect(model.results.isEmpty)
        #expect(model.totalResults == 0)
        #expect(SearchLoadingPresentationPolicy.presentationMode(explorePhase: model.explorePhase,
            resultCount: model.results.count, aiRecommendationCount: 0) == .blockingSkeleton)
        #expect(model.searchViewportBookmark == nil)
        #expect(model.currentPage == 1)
        await service.releaseFirstPage(fail: false)
        try await waitForIdle(model)
        #expect(model.results.map(\.id) == [destination.id])
        #expect(await service.calls == [1, 2, 1])
    }

    @Test func aChangedYearDoesNotOfferAnExcludedEditionWhileTheNewFirstPageIsLoading() async throws {
        let old = Fixtures.mediaPreview(id: "dune-1984", title: "Dune", year: 1984)
        let newer = Fixtures.mediaPreview(id: "dune-2021", title: "Dune", year: 2021)
        let service = PagedProvider(pages: [[old, newer]])
        let model = SearchViewModel(metadataService: service, paginationCooldown: .zero)
        model.search(queryText: "Dune")
        try await waitForIdle(model)
        try #require(model.results.count == 2)
        await service.holdNextFirstPage()
        model.applyYearFilter(2021)
        #expect(await waitForHeldFirstPage(service))
        #expect(model.yearFilter == 2021 && model.submittedQuery == "Dune")
        #expect(model.results.isEmpty && model.totalResults == 0)
        await service.releaseFirstPage(fail: false)
        try await waitForIdle(model)
        #expect(model.results.map(\.id) == [newer.id])
    }

    @Test func failedRepeatSearchKeepsCurrentPageAndLetsTheViewerContinueFromThere() async throws {
        let service = PagedProvider()
        let model = SearchViewModel(metadataService: service, paginationCooldown: .zero)
        model.search(queryText: "Movie")
        try await waitForIdle(model)
        model.loadMore()
        try await waitForIdle(model)
        let ids = model.results.map(\.id)
        let last = try #require(ids.last)
        let trigger = model.scrollToTopTrigger
        let owner = UUID()
        _ = model.attachSearchViewport(owner: owner, layout: standardLayout)
        model.rememberSearchViewport(offset: 627, layout: standardLayout, owner: owner, visibleID: last)
        let bookmark = model.searchViewportBookmark

        await service.holdNextFirstPage()
        model.search(queryText: "Movie")
        let started = await waitForHeldFirstPage(service)
        #expect(started)
        #expect(model.isSearching)
        #expect(model.currentPage == 2 && model.totalPages == 4 && model.totalResults == 80)
        #expect(model.scrollToTopTrigger == trigger)
        #expect(model.searchViewportBookmark == bookmark)
        #expect(model.results.map(\.id) == ids)
        await service.releaseFirstPage(fail: true)
        try await waitForIdle(model)
        #expect(model.error != nil && model.paginationError == nil)
        #expect(model.results.map(\.id) == ids && model.currentPage == 2)
        #expect(model.searchViewportBookmark == bookmark && model.visibleResultID == last)
        #expect(!model.shouldTriggerPagination(for: last))

        model.loadMore()
        try await waitForIdle(model)
        #expect(model.error == nil && model.currentPage == 3 && model.results.count == 60)
        #expect(model.searchViewportBookmark == bookmark)
        #expect(await service.calls == [1, 2, 1, 3])
    }

    @Test func retryOfAnIdenticalFirstPagePreservesDeliveredPagesAndViewport() async throws {
        let service = PagedProvider()
        let model = SearchViewModel(metadataService: service, paginationCooldown: .zero)
        model.search(queryText: "Movie")
        try await waitForIdle(model)
        model.loadMore()
        try await waitForIdle(model)
        let delivered = model.results
        let trigger = model.scrollToTopTrigger
        let owner = UUID()
        _ = model.attachSearchViewport(owner: owner, layout: standardLayout)
        model.rememberSearchViewport(offset: 627, layout: standardLayout, owner: owner, visibleID: delivered.last?.id)
        let bookmark = try #require(model.searchViewportBookmark)
        await service.holdNextFirstPage()
        model.search(queryText: "Movie")
        #expect(await waitForHeldFirstPage(service))
        await service.releaseFirstPage(fail: true)
        try await waitForIdle(model)
        model.retry()
        try await waitForIdle(model)
        try #require(model.currentPage == 2)
        #expect(model.error == nil && model.results == delivered)
        #expect(model.scrollToTopTrigger == trigger && model.searchViewportBookmark == bookmark)
        model.detachSearchViewport(owner: owner)
        #expect(model.attachSearchViewport(owner: UUID(), layout: standardLayout) == .point(627))
        #expect(await service.calls == [1, 2, 1, 1])
        model.loadMore()
        try await waitForIdle(model)
        #expect(model.currentPage == 3 && Set(model.results.map(\.id)).count == 60)
        #expect(await service.calls == [1, 2, 1, 1, 3])
    }

    @Test func retryPreservesTheWorkspaceUntilTheReplacementFirstPageArrives() async throws {
        let service = PagedProvider()
        let model = SearchViewModel(metadataService: service, paginationCooldown: .zero)
        model.search(queryText: "Movie")
        try await waitForIdle(model)
        model.loadMore()
        try await waitForIdle(model)
        let trigger = model.scrollToTopTrigger
        let owner = UUID()
        _ = model.attachSearchViewport(owner: owner, layout: standardLayout)
        model.rememberSearchViewport(offset: 627, layout: standardLayout, owner: owner, visibleID: model.results.last?.id)

        await service.holdNextFirstPage()
        model.search(queryText: "Movie")
        let failingRequestStarted = await waitForHeldFirstPage(service)
        #expect(failingRequestStarted)
        await service.releaseFirstPage(fail: true)
        try await waitForIdle(model)
        #expect(model.error != nil)
        #expect(model.currentPage == 2)

        await service.holdNextFirstPage()
        model.retry()
        let retryStarted = await waitForHeldFirstPage(service)
        #expect(retryStarted)
        #expect(model.scrollToTopTrigger == trigger && model.searchViewportBookmark?.offset == 627)
        #expect(model.currentPage == 2 && model.results.count == 40)
        await service.replaceTitlePageOneWith([Fixtures.mediaPreview(id: "changed-title", title: "New Movie")])
        await service.releaseFirstPage(fail: false)
        try await waitForIdle(model)
        #expect(model.error == nil && model.currentPage == 1 && model.results.map(\.id) == ["changed-title"])
        #expect(model.scrollToTopTrigger == trigger + 1 && model.searchViewportBookmark == nil)
        #expect(await service.calls == [1, 2, 1, 1])
    }

    @Test func aDifferentCatalogRouteDoesNotBorrowAnIdenticalFirstPagesOldCursor() async throws {
        let service = PagedProvider()
        let model = SearchViewModel(metadataService: service, paginationCooldown: .zero)
        model.search(queryText: "Movie")
        try await waitForIdle(model)
        model.loadMore()
        try await waitForIdle(model)
        let trigger = model.scrollToTopTrigger
        await service.setTitleSource(.imdbFallback)
        model.retry()
        try await waitForIdle(model)
        #expect(model.currentPage == 1 && model.results.count == 20)
        #expect(model.scrollToTopTrigger == trigger + 1)
        #expect(await service.calls == [1, 2, 1])
    }

    #if !VPSTUDIO_SEARCH_RETRY_BASELINE
    @Test func aRetryAfterConfigurationRevalidationDoesNotSubmitTheDraft() async throws {
        let service = PagedProvider()
        let config = MetadataProviderConfiguration(omdbApiKey: "fixture")
        let model = SearchViewModel(metadataServiceFactory: { _ in service }, paginationCooldown: .zero)
        model.configure(configuration: config)
        model.search(queryText: "Movie")
        try await waitForIdle(model)
        model.loadMore()
        try await waitForIdle(model)
        let old = model.results
        let trigger = model.scrollToTopTrigger
        model.queryDraft = "Unsubmitted"
        await model.restoreAfterNavigation(configurationLoader: { config }, retryingFailure: true)
        try await waitForIdle(model)
        #expect(model.submittedQuery == "Movie" && model.queryDraft == "Unsubmitted")
        #expect(model.currentPage == 2 && model.results == old && model.scrollToTopTrigger == trigger)
        #expect(await service.calls == [1, 2, 1])
    }
    #endif

    @Test func failedSearchWithNewFiltersCannotReuseAnIncompatibleWorkspace() async throws {
        let service = PagedProvider()
        let model = SearchViewModel(metadataService: service)
        model.search(queryText: "Movie")
        try await waitForIdle(model)
        let trigger = model.scrollToTopTrigger

        await service.holdNextFirstPage()
        model.selectedType = .series
        model.search(queryText: "Movie")
        let started = await waitForHeldFirstPage(service)
        #expect(started)
        #expect(model.scrollToTopTrigger == trigger + 1)
        await service.releaseFirstPage(fail: true)
        try await waitForIdle(model)
        #expect(model.results.isEmpty && model.explorePhase == .error)
        #expect(await service.calls == [1, 1])
    }

    @Test func leavingDuringARefreshKeepsTheCursorAndRejectsTheLateFirstPage() async throws {
        let service = PagedProvider()
        let model = SearchViewModel(metadataService: service, paginationCooldown: .zero)
        model.search(queryText: "Movie")
        try await waitForIdle(model)
        model.loadMore()
        try await waitForIdle(model)
        let trigger = model.scrollToTopTrigger
        let owner = UUID()
        _ = model.attachSearchViewport(owner: owner, layout: standardLayout)
        model.rememberSearchViewport(offset: 627, layout: standardLayout, owner: owner, visibleID: model.results.last?.id)

        await service.holdNextFirstPage()
        model.search(queryText: "Movie")
        let started = await waitForHeldFirstPage(service)
        #expect(started)
        model.cancelInFlightWork()
        model.detachSearchViewport(owner: owner)
        await service.releaseFirstPage(fail: false)
        model.restoreAfterNavigation(configuration: MetadataProviderConfiguration())
        #expect(model.attachSearchViewport(owner: UUID(), layout: standardLayout) == .point(627))
        model.loadMore()
        try await waitForIdle(model)
        #expect(model.scrollToTopTrigger == trigger && model.currentPage == 3 && model.results.count == 60)
        #expect(model.error == nil)
        #expect(await service.calls == [1, 2, 1, 3])
    }

    @Test func changedLayoutUsesTheVisibleTitleNotTheOldCoordinate() {
        let model = SearchViewModel()
        model.results = [Fixtures.mediaPreview(id: "valid")]
        let current = UUID()
        _ = model.attachSearchViewport(owner: current, layout: standardLayout)
        model.rememberSearchViewport(offset: 320, layout: standardLayout, owner: current, visibleID: "valid")
        #expect(model.attachSearchViewport(owner: UUID(), layout: layout(width: 720)) == .result("valid"))
        model.results.removeAll()
        #expect(model.attachSearchViewport(owner: UUID(), layout: layout(width: 720)) == .start)
    }

    @Test func layoutChangeDoesNotScrollTheGridToAnIDNowInTheSeparateFeaturedCard() {
        let model = SearchViewModel()
        let promoted = Fixtures.mediaPreview(id: "featured")
        let resident = Fixtures.mediaPreview(id: "grid-row")
        model.results = [promoted, resident]
        let owner = UUID()
        _ = model.attachSearchViewport(owner: owner, layout: standardLayout)
        model.rememberSearchViewport(offset: 320, layout: standardLayout, owner: owner, visibleID: promoted.id)
        model.detachSearchViewport(owner: owner)
        let resized = layout(width: 720, spotlight: promoted.id)
        // The former row is now above the grid. An ordinary top position
        // exposes the requested title; a row scroll command can't find it.
        let remounted = UUID()
        #expect(model.attachSearchViewport(owner: remounted, layout: resized) == .start)
        model.rememberSearchViewport(offset: 210, layout: resized, owner: remounted, visibleID: resident.id)
        #expect(model.attachSearchViewport(owner: UUID(), layout: layout(width: 900, spotlight: promoted.id))
            == .result(resident.id))
    }

    @Test func oldSurfaceCannotEraseTheCurrentViewport() {
        let model = SearchViewModel()
        let old = UUID(), current = UUID()
        _ = model.attachSearchViewport(owner: old, layout: standardLayout)
        model.rememberSearchViewport(offset: 250, layout: standardLayout, owner: old, visibleID: "old")
        _ = model.attachSearchViewport(owner: current, layout: standardLayout)
        model.detachSearchViewport(owner: old)
        model.rememberSearchViewport(offset: 0, layout: standardLayout, owner: old, visibleID: nil)
        model.rememberVisibleSearchResult("old", owner: old)
        model.rememberSearchViewport(offset: 500, layout: standardLayout, owner: current, visibleID: "visible")
        model.rememberSearchViewport(offset: .infinity, layout: standardLayout, owner: current, visibleID: nil)
        #expect(model.searchViewportBookmark?.offset == 500)
        #expect(model.visibleResultID == "visible")
    }

    @Test func changedLayoutKeepsTheFirstSurvivingVisibleNeighborWhenTheAnchorLeavesTheGrid() {
        let model = SearchViewModel()
        let first = Fixtures.mediaPreview(id: "promoted")
        let retired = Fixtures.mediaPreview(id: "removed")
        let next = Fixtures.mediaPreview(id: "next-visible")
        let last = Fixtures.mediaPreview(id: "last-visible")
        let unseen = Fixtures.mediaPreview(id: "unseen")
        model.results = [unseen, first, retired, next, last]
        let owner = UUID()
        _ = model.attachSearchViewport(owner: owner, layout: standardLayout)
        // Visibility can arrive before the first geometry callback.
        model.searchViewportVisibilityChanged([first.id, retired.id, next.id, last.id], owner: owner)
        model.rememberSearchViewport(offset: 532, layout: standardLayout, owner: owner, visibleID: first.id)
        model.searchViewportVisibilityChanged([], owner: owner)
        model.searchViewportVisibilityChanged([unseen.id], owner: owner, isSettled: false)
        model.detachSearchViewport(owner: owner)

        #expect(model.attachSearchViewport(owner: UUID(), layout: standardLayout) == .point(532))
        model.results = [unseen, first, next, last]
        model.searchViewportVisibilityChanged([unseen.id], owner: owner)
        #expect(model.attachSearchViewport(owner: UUID(), layout: layout(width: 720, spotlight: first.id))
            == .result(next.id))
        model.results = [unseen, first]
        #expect(model.attachSearchViewport(owner: UUID(), layout: layout(width: 720, spotlight: first.id)) == .start)
    }

    @Test func settledVisibilityAfterGeometryKeepsTheNeighborForAnotherReflow() {
        let model = SearchViewModel()
        let first = Fixtures.mediaPreview(id: "first")
        let next = Fixtures.mediaPreview(id: "next")
        model.results = [first, next]
        let owner = UUID()
        _ = model.attachSearchViewport(owner: owner, layout: standardLayout)
        model.beginSearchViewportSettlement(owner: owner, layout: standardLayout, delay: .seconds(60))
        model.rememberSearchViewport(offset: 534, layout: standardLayout, owner: owner, visibleID: first.id)
        model.searchViewportVisibilityChanged([first.id, next.id], owner: owner)
        model.interruptSearchViewportSettlement(owner: owner)
        model.finishSearchViewportInteraction(owner: owner)
        model.detachSearchViewport(owner: owner)

        #expect(model.attachSearchViewport(owner: UUID(), layout: layout(width: 720, spotlight: first.id))
            == .result(next.id))
    }

    @Test func aNewGeometryAnchorDoesNotFallBackToPreviouslyVisibleRowsFromSomewhereElse() {
        let model = SearchViewModel()
        let old = Fixtures.mediaPreview(id: "old")
        let oldNeighbor = Fixtures.mediaPreview(id: "old-neighbor")
        let current = Fixtures.mediaPreview(id: "current")
        model.results = [old, oldNeighbor, current]
        let owner = UUID()
        _ = model.attachSearchViewport(owner: owner, layout: standardLayout)
        model.searchViewportVisibilityChanged([old.id, oldNeighbor.id], owner: owner)
        model.rememberSearchViewport(offset: 1200, layout: standardLayout, owner: owner, visibleID: current.id)
        model.detachSearchViewport(owner: owner)

        #expect(model.attachSearchViewport(owner: UUID(), layout: layout(width: 720, spotlight: current.id)) == .start)
    }

    @Test func canceledInitialSearchCanRestartWithoutClearingDeliveredPages() async throws {
        let service = PagedProvider()
        let model = SearchViewModel(metadataServiceFactory: { _ in service })
        let config = MetadataProviderConfiguration(omdbApiKey: "fixture")
        model.configure(configuration: config)
        model.queryDraft = "Movie"
        model.search()
        model.cancelInFlightWork()
        model.restoreAfterNavigation(configuration: config)
        try await waitForIdle(model)
        #expect(model.results.count == 20)
        #expect(model.currentPage == 1)
    }

    @Test func canceledConfigurationReloadDoesNotBecomeAKeyRemoval() async throws {
        let service = PagedProvider()
        let model = SearchViewModel(metadataServiceFactory: { _ in service })
        model.configure(configuration: MetadataProviderConfiguration(omdbApiKey: "fixture"))
        model.search(queryText: "Movie")
        try await waitForIdle(model)
        let ids = model.results.map(\.id)
        let reload = Task { @MainActor in
            await model.restoreAfterNavigation(configurationLoader: { MetadataProviderConfiguration() })
        }
        reload.cancel()
        await reload.value
        #expect(model.results.map(\.id) == ids)
        #expect(await service.calls == [1])
    }

    @Test(arguments: [false, true])
    func interruptedBrowseCannotKeepAnotherFeedsPostersOrPageCursor(opensNewReleases: Bool) async throws {
        let service = PagedProvider()
        let configuration = MetadataProviderConfiguration(omdbApiKey: "fixture")
        let model = SearchViewModel(metadataServiceFactory: { _ in service }, paginationCooldown: .zero)
        model.configure(configuration: configuration)
        model.selectGenre(Genre(id: 28, name: "Action"))
        try await waitForIdle(model)
        model.loadMore()
        try await waitForIdle(model)
        let previous = model.results.map(\.id)
        try #require(!previous.isEmpty && model.currentPage == 2 && model.hasMore)
        let firstOwner = UUID()
        _ = model.attachSearchViewport(owner: firstOwner, layout: standardLayout)
        model.rememberSearchViewport(offset: 627, layout: standardLayout, owner: firstOwner, visibleID: previous.last)

        await service.holdNextFirstPage()
        if opensNewReleases {
            let card = ExploreGenreCatalog.cards.first(where: \.isNewReleases)
            model.selectMoodCard(try #require(card))
        } else {
            model.selectGenre(Genre(id: 18, name: "Drama"))
        }
        guard await waitForHeldFirstPage(service) else {
            await service.releaseFirstPage(fail: false)
            Issue.record("Changed feed did not request its first page")
            return
        }
        #expect(model.results.isEmpty && model.totalResults == 0)
        #expect(!model.hasMore && model.currentPage == 1)
        #expect(model.searchViewportBookmark == nil)
        #expect(model.explorePhase == .searching)

        model.cancelInFlightWork()
        model.detachSearchViewport(owner: firstOwner)
        await service.releaseFirstPage(fail: false)
        model.restoreAfterNavigation(configuration: configuration)
        try await waitForIdle(model)
        let newFeed = opensNewReleases ? "releases" : "genre-18"
        #expect(model.results.map(\.id) == ["\(newFeed)-page-1"])
        #expect(model.totalResults == 3)
        let returnedOwner = UUID()
        #expect(model.attachSearchViewport(owner: returnedOwner, layout: standardLayout) == .start)

        // An ordinary return from the now-delivered feed still keeps the
        // results and bookmark without another request for page one.
        model.rememberSearchViewport(offset: 90, layout: standardLayout, owner: returnedOwner,
            visibleID: model.results.first?.id)
        model.cancelInFlightWork()
        model.detachSearchViewport(owner: returnedOwner)
        model.restoreAfterNavigation(configuration: configuration)
        #expect(model.attachSearchViewport(owner: UUID(), layout: standardLayout) == .point(90))
        #expect(await service.discoverCalls == ["genre-28-page-1", "genre-28-page-2", "\(newFeed)-page-1", "\(newFeed)-page-1"])
        model.loadMore()
        try await waitForIdle(model)
        #expect(model.results.map(\.id) == ["\(newFeed)-page-1", "\(newFeed)-page-2"])
        #expect(await service.discoverCalls.last == "\(newFeed)-page-2")
    }

    @Test(arguments: [false, true])
    func releaseBrowseKeepsChosenOrderAcrossRetryPaginationAndReturn(upcoming: Bool) async throws {
        let service = PagedProvider()
        let configuration = MetadataProviderConfiguration(omdbApiKey: "fixture")
        let model = SearchViewModel(metadataServiceFactory: { _ in service }, paginationCooldown: .zero)
        model.configure(configuration: configuration)
        let releaseCard = ExploreGenreCatalog.cards.first { upcoming ? $0.isFutureReleases : $0.isNewReleases }
        let card = try #require(releaseCard)
        let defaultOrder: DiscoverFilters.SortOption = upcoming ? .popularityDesc : .releaseDateDesc
        model.selectMoodCard(card)
        try await waitForIdle(model)
        let initialRequests = await service.discoveryRequests
        let initial = try #require(initialRequests.first)
        #expect(initial.sortBy == defaultOrder)
        #expect(initial.releaseDateGte != nil && initial.releaseDateLte != nil)

        await service.holdNextFirstPage()
        var draft = model.currentFilterDraft
        draft.sortOption = .titleAsc
        draft.selectedMinimumRating = 7
        model.applyFilterDraft(draft)
        let started = await waitForHeldFirstPage(service)
        await service.releaseFirstPage(fail: true)
        try #require(started)
        try await waitForIdle(model)
        #expect(model.error != nil)
        #expect(model.currentFilterDraft.sortOption == .titleAsc)

        model.retry()
        try await waitForIdle(model)
        #expect(model.results.map(\.id) == ["alphabetical-releases-page-1"])
        model.loadMore()
        try await waitForIdle(model)
        #expect(model.results.map(\.id) == ["alphabetical-releases-page-1", "alphabetical-releases-page-2"])

        let owner = UUID()
        _ = model.attachSearchViewport(owner: owner, layout: standardLayout)
        model.rememberSearchViewport(offset: 128, layout: standardLayout, owner: owner,
            visibleID: model.results.last?.id)
        model.cancelInFlightWork()
        model.detachSearchViewport(owner: owner)
        model.restoreAfterNavigation(configuration: configuration)
        #expect(model.currentPage == 2)
        #expect(model.attachSearchViewport(owner: UUID(), layout: standardLayout) == .point(128))
        #expect(await service.discoverCalls.count == 4)

        model.selectedType = .series
        model.handleSelectedTypeChange()
        try await waitForIdle(model)
        #expect(model.results.first?.type == .series)
        #expect(model.currentFilterDraft.sortOption == .titleAsc)
        let revised = Array(await service.discoveryRequests.dropFirst())
        #expect(revised.map(\.page) == [1, 1, 2, 1])
        #expect(revised.allSatisfy {
            $0.sortBy == .titleAsc && $0.minRating == 7
                && $0.releaseDateGte == initial.releaseDateGte && $0.releaseDateLte == initial.releaseDateLte
        })

        model.clearAllFilters()
        try await waitForIdle(model)
        #expect(model.activeMoodCard?.id == card.id && model.sortOption == defaultOrder)
        let cleared = await service.discoveryRequests.last
        #expect(cleared?.sortBy == defaultOrder && cleared?.minRating == nil && cleared?.page == 1)
    }

    @Test func failedConfigurationReadKeepsDeliveredPages() async throws {
        let service = PagedProvider()
        let model = SearchViewModel(metadataServiceFactory: { _ in service })
        model.configure(configuration: MetadataProviderConfiguration(omdbApiKey: "fixture"))
        model.search(queryText: "Movie")
        try await waitForIdle(model)
        let ids = model.results.map(\.id)
        await model.restoreAfterNavigation(configurationLoader: { throw URLError(.cancelled) })
        #expect(model.catalogAccess == .ready)
        #expect(model.results.map(\.id) == ids)
        #expect(await service.calls == [1])
    }

    @Test func successfulReadOfARealKeyRemovalStillClearsTheWorkspace() async throws {
        let service = PagedProvider()
        let model = SearchViewModel(metadataServiceFactory: { _ in service })
        model.configure(configuration: MetadataProviderConfiguration(omdbApiKey: "fixture"))
        model.search(queryText: "Movie")
        try await waitForIdle(model)
        await model.restoreAfterNavigation(configurationLoader: { MetadataProviderConfiguration() })
        #expect(model.catalogAccess == .needsSetup)
        #expect(model.results.isEmpty)
        #expect(model.currentPage == 1)
    }

    @Test func searchEntryDistinguishesCheckingMissingConfigurationAndReadFailure() async throws {
        let service = PagedProvider()
        let model = SearchViewModel(metadataServiceFactory: { _ in service })
        #expect(model.catalogAccess == .checking)
        await model.restoreAfterNavigation(configurationLoader: { throw CancellationError() })
        #expect(model.catalogAccess == .checking)
        await model.restoreAfterNavigation(configurationLoader: { throw URLError(.cannotLoadFromNetwork) })
        #expect(model.catalogAccess == .checkFailed)
        await model.restoreAfterNavigation(configurationLoader: { MetadataProviderConfiguration() })
        #expect(model.catalogAccess == .needsSetup)
        #expect(await service.calls.isEmpty)

        await model.restoreAfterNavigation(configurationLoader: { MetadataProviderConfiguration(omdbApiKey: "fixture") })
        #expect(model.catalogAccess == .ready)
        model.search(queryText: "Movie")
        try await waitForIdle(model)
        #expect(model.results.count == 20)
        #expect(await service.calls == [1])
    }

    @Test func delayedEmptyConfigurationCannotHideARecentlyConnectedCatalog() async throws {
        let service = PagedProvider()
        let model = SearchViewModel(metadataServiceFactory: { _ in service })
        var didEnter = false
        let (stream, gate) = AsyncStream<Void>.makeStream()
        defer { gate.finish() }
        let oldRead = Task { @MainActor in
            await model.restoreAfterNavigation(configurationLoader: {
                didEnter = true
                for await _ in stream { break }
                return MetadataProviderConfiguration()
            })
        }
        while !didEnter { await Task.yield() }
        await model.restoreAfterNavigation(configurationLoader: { MetadataProviderConfiguration(omdbApiKey: "fixture") })
        model.search(queryText: "Movie")
        try await waitForIdle(model)
        let ids = model.results.map(\.id)
        gate.yield(())
        gate.finish()
        await oldRead.value
        #expect(model.catalogAccess == .ready)
        #expect(model.results.map(\.id) == ids)
        #expect(await service.calls == [1])
    }

    @Test func repeatedDraftKeepsPagesButExplicitSubmitStillRefreshes() async throws {
        let service = PagedProvider()
        let model = SearchViewModel(metadataServiceFactory: { _ in service },
                                    debounceInterval: .zero, debounceSleeper: { _ in }, paginationCooldown: .zero)
        model.configure(configuration: MetadataProviderConfiguration(omdbApiKey: "fixture"))
        model.search(queryText: "Movie")
        try await waitForIdle(model)
        model.loadMore()
        try await waitForIdle(model)
        let ids = model.results.map(\.id)
        model.visibleResultID = ids.last
        model.debouncedSearch(queryText: " Movie ")
        try await Task.sleep(for: .milliseconds(50))
        #expect(model.results.map(\.id) == ids)
        #expect(model.currentPage == 2)
        #expect(model.visibleResultID == ids.last)
        #expect(await service.calls == [1, 2])
        model.search(queryText: "Movie")
        try await waitForIdle(model)
        #expect(model.currentPage == 1)
        #expect(await service.calls == [1, 2, 1])
    }

    @Test func browserUsesTheAppOwnedWorkspaceAndStoredAnchor() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let content = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/ContentView.swift"), encoding: .utf8)
        let search = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Search/SearchView.swift"), encoding: .utf8)
        #expect(content.contains("SearchView(initialViewModel: appState.searchViewModel)"))
        #expect(search.contains("SearchViewportTracking(model: viewModel"))
        #expect(search.contains(".onScrollGeometryChange(for: OffsetSample?.self)"))
        #expect(search.contains("model.rememberSearchViewport("))
        #expect(search.contains("model.beginSearchViewportSettlement(owner: owner, layout: layout)"))
        #expect(search.contains("position.scrollTo(x: 0, y: y)"))
        #expect(search.contains("initialSearchDraft.isEmpty ? initialViewModel?.queryDraft ?? \"\" : initialSearchDraft"))
        let seed = try #require(search.range(of: ".onChange(of: seed)"))
        let submit = try #require(search.range(of: ".onSubmit(commitFromReturn)", range: seed.upperBound..<search.endIndex))
        #expect(search[seed.lowerBound..<submit.lowerBound].contains("localDraft = newValue.text"))
        #expect(!search[seed.lowerBound..<submit.lowerBound].contains("debouncedSearch"))
        #expect(search.contains("TextField(placeholder, text: userDraft, prompt: .fieldPrompt(placeholder))"))
        #expect(search.contains("Button(navText.title(.search), action: commitDraft)"))
        #expect(!search.contains("suppressNextDraftDebounce"))
        let fixture = try String(contentsOf: root.appendingPathComponent("VPStudio/Core/Support/FunctionalSimulatorQA.swift"), encoding: .utf8)
        #expect(fixture.contains("browserReturnTask = Task { @MainActor in"))
        #expect(fixture.contains("browser playback never started"))
        #expect(fixture.contains("appState.activePlayerSession == nil, !appState.isMainWindowSuppressedForPlayer"))
    }

    @Test func retainedSearchFeedbackStaysOutOfResultRowLayout() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let views = root.appendingPathComponent("VPStudio/Views/Windows/Search")
        let search = try String(contentsOf: views.appendingPathComponent("SearchView.swift"), encoding: .utf8)
        let start = try #require(search.range(of: "private func resultsSection(showRefreshIndicator:"))
        let end = try #require(search.range(of: "private var emptyStateQuery", range: start.upperBound..<search.endIndex))
        let section = search[start.lowerBound..<end.lowerBound]
        #expect(section.contains("resultsHeaderSection(showRefreshIndicator: showRefreshIndicator)"))
        #expect(!section.contains("InlineLoadingStatusView("))
        #expect(!section.contains("AppErrorInlineView("))
        #expect(section.contains(".safeAreaInset(edge: .bottom) { searchResultsInset }"))
        #expect(section.contains("let isPageFailure = viewModel.paginationError != nil"))
        #expect(section.contains("error: isPageFailure ? nil : viewModel.error"))
        #expect(section.contains("coverageIssue: isTitleSearch && !isPageFailure ? viewModel.titleSearchCoverageIssue : nil"))
        #expect(section.contains("onRetry: { retryCatalogRequest() }"))
        #expect(section.contains("onOpenSettings: openMetadataSettings"))
        #expect(search.contains("if viewModel.isUsingYAWFCatalog { refreshMetadataConfiguration(retryingFailure: true) }"))
        #expect(search.contains("else { viewModel.retry() }"))

        let chrome = try String(contentsOf: views.appendingPathComponent("SearchRetainedResultsChrome.swift"), encoding: .utf8)
        #expect(chrome.contains(".overlay(alignment: .trailing)"))
        #expect(chrome.contains(".overlay(alignment: dynamicTypeSize.isAccessibilitySize ? .bottom : .top)"))
        #expect(chrome.contains(".fixedSize(horizontal: false, vertical: true)"))
        #expect(chrome.contains("VPBottomViewportScrim(height: SearchResultsPresentationPolicy.bottomViewportInset)"))
    }

    private func waitForIdle(_ model: SearchViewModel) async throws {
        for _ in 0..<200 {
            if !model.isSearching && !model.isLoadingMore { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Search did not finish")
    }

    private func waitForHeldFirstPage(_ service: PagedProvider) async -> Bool {
        for _ in 0..<200 {
            if await service.isHoldingFirstPage { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    private actor PagedProvider: MetadataProvider {
        var calls: [Int] = []
        var discoverCalls: [String] = []
        var discoveryRequests: [DiscoverFilters] = []
        let pages: [[MediaPreview]]?
        let firstPagesByQuery: [String: [MediaPreview]]
        private var shouldHoldFirstPage = false
        private var heldFirstPage: CheckedContinuation<Bool, Never>?
        private var replacementTitlePageOne: [MediaPreview]?
        private var titleSource: MetadataTitleSearchSource?
        var isHoldingFirstPage: Bool { heldFirstPage != nil }

        init(pages: [[MediaPreview]]? = nil, firstPagesByQuery: [String: [MediaPreview]] = [:]) {
            self.pages = pages
            self.firstPagesByQuery = firstPagesByQuery
        }

        func holdNextFirstPage() { shouldHoldFirstPage = true }
        func replaceTitlePageOneWith(_ rows: [MediaPreview]) { replacementTitlePageOne = rows }
        func setTitleSource(_ source: MetadataTitleSearchSource) { titleSource = source }
        func releaseFirstPage(fail: Bool) {
            shouldHoldFirstPage = false
            heldFirstPage?.resume(returning: fail)
            heldFirstPage = nil
        }

        func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
            calls.append(page)
            try Task.checkCancellation()
            if page == 1, shouldHoldFirstPage {
                shouldHoldFirstPage = false
                let fail = await withCheckedContinuation { heldFirstPage = $0 }
                if fail { throw URLError(.timedOut) }
            }
            if page == 1, let first = firstPagesByQuery[query] {
                return MetadataSearchResult(items: first, page: page, totalPages: 1, totalResults: first.count)
            }
            if let pages {
                return MetadataSearchResult(items: pages.indices.contains(page - 1) ? pages[page - 1] : [],
                    page: page, totalPages: pages.count, totalResults: pages.reduce(0) { $0 + $1.count })
            }
            let defaultItems = (0..<20).map { index in
                MediaPreview(id: "movie-\(page)-\(index)", type: .movie, title: "Movie \(page)-\(index)",
                    year: 2024, posterPath: nil, backdropPath: nil, imdbRating: nil, tmdbId: nil)
            }
            let items = page == 1 ? (replacementTitlePageOne ?? defaultItems) : defaultItems
            return MetadataSearchResult(items: items, page: page, totalPages: 4, totalResults: 80,
                titleSearchSource: titleSource)
        }
        func getDetail(id: String, type: MediaType) async throws -> MediaItem { throw CancellationError() }
        func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult { throw CancellationError() }
        func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult { throw CancellationError() }
        func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult {
            let feed = filters.genreId.map { "genre-\($0)" } ?? "releases"
            let prefix = filters.sortBy == .titleAsc ? "alphabetical-" : ""
            let id = "\(prefix)\(feed)-page-\(filters.page)"
            discoverCalls.append(id)
            discoveryRequests.append(filters)
            if filters.page == 1, shouldHoldFirstPage {
                shouldHoldFirstPage = false
                let fail = await withCheckedContinuation { heldFirstPage = $0 }
                if fail { throw URLError(.timedOut) }
            }
            let item = Fixtures.mediaPreview(id: id, type: type, title: id, year: 2024, tmdbId: nil)
            return MetadataSearchResult(items: [item], page: filters.page, totalPages: 3, totalResults: 3)
        }
        func getGenres(type: MediaType) async throws -> [Genre] { [] }
        func getSeasons(tmdbId: Int) async throws -> [Season] { [] }
        func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] { [] }
        func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds { ExternalIds(imdbId: nil, tvdbId: nil) }
    }
}

private actor SearchResumeHandoffGate {
    private var didArrive = false
    private var isReleased = false
    private var continuation: CheckedContinuation<Void, Never>?

    func pause() async {
        didArrive = true
        guard !isReleased else { return }
        await withCheckedContinuation { continuation = $0 }
    }

    func arrived() async -> Bool {
        let deadline = ContinuousClock.now + .seconds(3)
        while !didArrive, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        return didArrive
    }

    func release() {
        isReleased = true
        continuation?.resume()
        continuation = nil
    }
}
