import Foundation
import Testing
#if os(visionOS)
import AVFoundation
import SwiftUI
import UIKit
#endif
@testable import VPStudio

@Suite
@MainActor
struct LocalHistoryResumeTests {
    private let seriesID = "series-omdb-tt1234667"
    private let legacyID = "series-tmdb-5511"
    private let encodedEpisode = "series-tmdb-5511-s2e3"
    private let catalogEpisode = "episode-omdb-tt7654871"

    @Test(arguments: ["mp4", "mkv"], [false, true])
    func unwatchedNextChapterPlaysTheCurrentDownloadWithoutAnotherRow(container: String, cached: Bool) async throws {
        let indexer = LocalContinuationIndexer()
        let fixture = try await fixture(indexer: indexer)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        try await fixture.db.saveMediaItem(MediaItem(id: seriesID, type: .series, title: "Night Shift", tmdbId: 5511))
        let first = try #require(EpisodePlaybackCoordinate(season: 2, episode: 1))
        let second = try #require(EpisodePlaybackCoordinate(season: 2, episode: 2))
        let target = cached ? Episode(id: catalogEpisode, mediaId: seriesID, seasonNumber: 2, episodeNumber: 2,
            title: "The next stop") : ManualEpisodeFallbackPolicy.episode(mediaID: seriesID, coordinate: second)
        if cached { try await fixture.db.saveEpisodes([target]) }
        let file = try await installAdjacentCombinedDownload(in: fixture, container: container)
        var opened = try #require(DownloadPlaybackPolicy.sessionRequest(for: file))
        opened.playbackScope = .downloadsOnly
        fixture.app.activePlayerSession = opened
        let next = try #require(try await fixture.app.successorForPlayingEpisode(first, mediaId: seriesID,
            imdbId: nil, tmdbId: 5511, title: "Night Shift", year: nil, fromDownload: true,
            playingDownload: opened.stream, scope: .downloadsOnly))
        #expect(next.episodeId == target.id && next.title == target.displayTitle)
        #expect(next.openingStatus == "Opening next chapter…")
        #expect(opened.playbackScope.admits(next))
        #expect(next.savedFile?.downloadID == file.id)
        #expect(next.savedFile?.combinedSuccessor?.interval == 6.125..<12)
        let originalEpisodeID = try #require(opened.episodeId)
        #expect(fixture.app.retainPlayerEpisodeSuccessor(sessionID: opened.id, episodeID: originalEpisodeID,
            requested: first, successor: next))
        #expect(fixture.app.activePlayerSession?.nextEpisode == next)
        let (stream, resume) = try await fixture.app.continueQueuedPlayerEpisode(next: next, mediaId: seriesID,
            imdbId: nil, tmdbId: 5511, title: "Night Shift", scope: .downloadsOnly, presentation: .appleExpanded(UUID()))
        #expect(stream == opened.stream && resume == nil)
        #if os(visionOS)
        let prepared = try await AVPlayerEngine(resolveStream: { $0 }).prepare(stream: stream,
            remuxMatroska: container == "mkv", episodeStart: PlayerAuthoredEpisodeStart(
                position: nil, coordinate: second, fileName: stream.fileName))
        do {
            try await checkDecodedNextChapter(prepared, stream: stream, episode: second)
        } catch {
            await AVPlayerEngine.discardPreparedSession(prepared)
            throw error
        }
        await AVPlayerEngine.discardPreparedSession(prepared)
        #endif
        #expect(fixture.app.retainContinuedPlayerEpisode(sessionID: opened.id, episode: next, stream: stream))
        #expect(fixture.app.activePlayerSession?.id == opened.id && fixture.app.activePlayerSession?.episodeId == next.episodeId)
        #expect(try await fixture.db.fetchWatchHistory(mediaId: seriesID, episodeId: target.id) == nil)
        #expect(try await fixture.db.fetchDownloadTask(id: file.id)?.episodeId == originalEpisodeID)
        #expect(await fixture.provider.readyRequests == 0)
        #expect(await indexer.indexReads.isEmpty)
    }

    @Test(arguments: ["mp4", "mkv"])
    func completedCombinedDownloadOffersItsNextChapterFromDownloadsAndDiscover(container: String) async throws {
        let indexer = LocalContinuationIndexer()
        let fixture = try await fixture(indexer: indexer)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        try await fixture.db.saveMediaItem(MediaItem(id: seriesID, type: .series, title: "Night Shift", tmdbId: 5511))
        let file = try await installAdjacentCombinedDownload(in: fixture, container: container)
        let next = Episode(id: catalogEpisode, mediaId: seriesID, seasonNumber: 2, episodeNumber: 2,
            title: "The next stop", stillPath: "/next-stop.jpg")
        try await fixture.db.saveEpisodes([next])
        let fingerprint = try #require(DownloadPlaybackPolicy.fingerprint(for: file))
        let history = WatchHistory(id: "completed-first", mediaId: seriesID, episodeId: "s2e1", title: "Night Shift",
            progress: 6.125, duration: 12, downloadedCopyFingerprint: fingerprint,
            watchedAt: .now, isCompleted: true, episodeInterval: 0..<6.125)
        try await fixture.db.saveWatchHistory(history, nextEpisode: .init(episode: next))
        let saved = try #require(try await fixture.db.fetchWatchHistory(mediaId: seriesID, episodeId: "s2e1"))
        let stored = try #require(try await fixture.db.fetchDownloadTask(id: file.id))
        let snapshot = try await fixture.app.downloadWatchPlaybackSnapshot(in: [stored])
        let suggestion = try #require(snapshot.suggestion)
        guard case .playNext(let item) = suggestion else {
            Issue.record("The finished download must offer its verified next chapter from the shelf")
            return
        }
        #expect(item.task.id == file.id && item.episode == next && item.completion == saved)
        #expect(item.combinedInterval == 6.125..<12)
        #expect(item.availabilityMessage == "Next episode is in the same download")
        #expect(suggestion.artwork.frame == nil && suggestion.artwork.still?.lastPathComponent == "next-stop.jpg")

        let selection = try #require(DiscoverPlayNextSelection(completion: saved, preview: .init(
            id: seriesID, type: .series, title: "Night Shift", episodeId: next.id, seasonNumber: 2, episodeNumber: 2)))
        let downloaded = try #require(try await fixture.app.prepareDownloadWatchNext(item, ownsSelection: { true }))
        let discover = try #require(try await fixture.app.prepareDiscoverDownloadedNext(selection, ownsSelection: { true }))
        let coordinate = try #require(EpisodePlaybackCoordinate(season: 2, episode: 2))
        #expect(downloaded.playbackScope == .downloadsOnly && discover.playbackScope == .standard)
        for request in [downloaded, discover] {
            #expect(request.episodeId == next.id && request.episodeDisplayTitle == next.displayTitle)
            #expect(request.pendingNextEpisodeLookup == coordinate)
            #expect(request.stream.streamURL == file.destinationURL && request.stream.localCheckpointFingerprint == fingerprint)
            #expect(request.downloadedStart(for: request.stream, episodeID: next.id) == .beginning)
            #expect(request.downloadedStart(for: request.stream, episodeID: "s2e1") == nil)
        }
        #if os(visionOS)
        let stream = downloaded.stream
        let prepared = try await AVPlayerEngine(resolveStream: { $0 }).prepare(stream: stream,
            remuxMatroska: container == "mkv", episodeStart: PlayerAuthoredEpisodeStart(
                position: nil, coordinate: downloaded.pendingNextEpisodeLookup, fileName: stream.fileName))
        do {
            try await checkDecodedNextChapter(prepared, stream: stream, episode: coordinate)
        } catch {
            await AVPlayerEngine.discardPreparedSession(prepared)
            throw error
        }
        await AVPlayerEngine.discardPreparedSession(prepared)
        #endif

        let url = try #require(file.destinationURL)
        let original = try Data(contentsOf: url)
        let changedChapter = try replaceChapter("S02E02", with: "Titles", in: original)
        var reachedAdmission = false
        let notReopened = try await fixture.app.playerSessionForDownloadedNext(item, admit: { stream in
            guard stream.streamURL == url else { return false }
            do { try changedChapter.write(to: url) }
            catch { Issue.record(error); return false }
            reachedAdmission = true
            return true
        })
        #expect(reachedAdmission && notReopened == nil)
        #expect(try await fixture.app.downloadWatchSuggestion(in: [stored]) == nil)
        try original.write(to: url)
        let wrongBounds = WatchHistory(id: history.id, mediaId: seriesID, episodeId: history.episodeId,
            title: history.title, progress: 6.5, duration: 12, downloadedCopyFingerprint: fingerprint,
            watchedAt: history.watchedAt.addingTimeInterval(2), isCompleted: true, episodeInterval: 0..<6.5)
        try await fixture.db.saveWatchHistory(wrongBounds, nextEpisode: .init(episode: next))
        #expect(try await fixture.app.downloadWatchSuggestion(in: [stored]) == nil)
        #expect(try await fixture.db.fetchWatchHistory(mediaId: seriesID, episodeId: next.id) == nil)
        #expect(try await fixture.db.fetchDownloadTask(id: file.id)?.episodeId == "s2e1")
        #expect(await indexer.indexReads.isEmpty)
        #expect(await fixture.provider.readyRequests == 0)
        #expect(fixture.app.activePlayerSession == nil)
    }

    @Test(arguments: ["mp4", "mkv"])
    func downloadsFileActionsResumeAndRestartTheLaterChapterNotTheDownloadRow(container: String) async throws {
        let fixture = try await fixture(indexer: LocalContinuationIndexer())
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        try await fixture.db.saveMediaItem(MediaItem(id: seriesID, type: .series, title: "Night Shift", tmdbId: 5511))
        let file = try await installAdjacentCombinedDownload(in: fixture, container: container)
        let target = Episode(id: catalogEpisode, mediaId: seriesID, seasonNumber: 2, episodeNumber: 2, title: "The next stop")
        try await fixture.db.saveEpisodes([target])
        let stored = try #require(try await fixture.db.fetchDownloadTask(id: file.id))
        let url = try #require(stored.destinationURL)
        let fingerprint = try #require(DownloadPlaybackPolicy.fingerprint(for: stored))
        let now = Date()
        try await fixture.db.saveWatchHistory(.init(id: "older-first-position", mediaId: seriesID, episodeId: "s2e1",
            title: "Night Shift", progress: 3, duration: 12, downloadedCopyFingerprint: fingerprint,
            watchedAt: now.addingTimeInterval(-30), isCompleted: false, episodeInterval: 0..<6.125))
        try await fixture.db.saveWatchHistory(.init(id: "newer-second-position", mediaId: seriesID, episodeId: target.id,
            title: "Night Shift", progress: 8, duration: 12, downloadedCopyFingerprint: fingerprint,
            watchedAt: now, isCompleted: false, episodeInterval: 6.125..<12))
        let checkpoint = try #require(try await fixture.db.fetchWatchHistory(mediaId: seriesID, episodeId: target.id))
        let snapshot = try await fixture.app.downloadWatchPlaybackSnapshot(in: [stored])
        let row = try #require(snapshot.resumesByID[stored.id])
        try #require(row.episode == target && row.checkpoint == checkpoint)
        #expect(snapshot.suggestion == .resume(row) && row.displayTime == 1.875)
        #expect(row.isCombinedEpisode)

        let coordinate = try #require(EpisodePlaybackCoordinate(season: 2, episode: 2))
        let resume = try await fixture.app.prepareDownloadWatchPlayback(stored, action: .resume(row))
        let prompted = try await fixture.app.prepareDownloadWatchPlayback(stored, action: .play)
        let restart = try await fixture.app.prepareDownloadWatchPlayback(stored, action: .startOverEpisode(row))
        for request in [resume, prompted, restart] {
            #expect(request.stream.streamURL == url && request.stream.localCheckpointFingerprint == fingerprint)
            #expect(request.episodeId == target.id && request.episodeDisplayTitle == target.displayTitle)
            #expect(request.pendingNextEpisodeLookup == coordinate && request.playbackScope == .downloadsOnly)
        }
        #expect(resume.downloadedStart(for: resume.stream, episodeID: target.id) == .resume(8))
        #expect(prompted.downloadedStart(for: prompted.stream, episodeID: target.id) == row.offeredStart)
        #expect(restart.downloadedStart(for: restart.stream, episodeID: target.id) == .beginning)
        let originalEpisode = try await fixture.app.prepareDownloadWatchPlayback(stored, action: .startOver)
        #expect(originalEpisode.episodeId == "s2e1")
        #expect(try await fixture.db.fetchWatchHistory(mediaId: seriesID, episodeId: target.id) == checkpoint)
        #expect(try await fixture.db.fetchDownloadTask(id: stored.id) == stored)

        #if os(visionOS)
        try renderCombinedDownloadResume(row, name: container)
        let stream = resume.stream
        let prepared = try await AVPlayerEngine(resolveStream: { $0 }).prepare(stream: stream,
            remuxMatroska: container == "mkv", sourceTime: 8)
        do {
            try await checkDecodedNextChapter(prepared, stream: stream, episode: coordinate, resumeAt: 8)
        } catch {
            await AVPlayerEngine.discardPreparedSession(prepared)
            throw error
        }
        await AVPlayerEngine.discardPreparedSession(prepared)
        #endif

        let original = try Data(contentsOf: url)
        let otherChapter = try replaceChapter("S02E02", with: "Titles", in: original)
        let manager = DownloadManager(database: fixture.db, downloadsDirectory: fixture.directory, resumePersistedDownloadsOnInit: false)
        let recheck = AppState(database: fixture.db, secretStore: TestSecretStore(), downloadManager: manager,
            testHooks: .init(beforeFinalResumeCopyRead: { try? otherChapter.write(to: url) }))
        do {
            _ = try await recheck.prepareDownloadWatchPlayback(stored, action: .resume(row))
            Issue.record("Resume accepted a changed chapter after admission")
        } catch DownloadWatchPlaybackError.checkpointChanged {}
        #expect(recheck.activePlayerSession == nil)
        try original.write(to: url)
        var completed = checkpoint
        completed.isCompleted = true
        completed.progress = 12
        completed.watchedAt = now.addingTimeInterval(5)
        try await fixture.db.saveWatchHistory(completed)
        let afterCompletion = try await fixture.app.downloadWatchPlaybackSnapshot(in: [stored])
        #expect(afterCompletion.suggestion == nil && afterCompletion.resumesByID[stored.id] == nil)
        #expect(await fixture.provider.readyRequests == 0 && fixture.app.activePlayerSession == nil)
        await manager.shutdownAndAwaitAllJobs()
    }

    @Test func unbookmarkedCombinedNextDoesNotSkipAGapOrOpenAChangedChapter() async throws {
        let fixture = try await fixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let first = try #require(EpisodePlaybackCoordinate(season: 2, episode: 1))
        var file = try await installAdjacentCombinedDownload(in: fixture, container: "mp4")
        let url = try #require(file.destinationURL)
        func suggestion() async throws -> PlayerSessionRequest.NextEpisodeCandidate? {
            let stream = try #require(DownloadPlaybackPolicy.sessionRequest(for: file)?.stream)
            return try await fixture.app.successorForPlayingEpisode(first, mediaId: seriesID, imdbId: nil, tmdbId: 5511,
                title: "Night Shift", year: nil, fromDownload: true, playingDownload: stream, scope: .downloadsOnly)
        }
        let contiguousName = file.fileName
        file.fileName = "Night.Shift.S02E01E04.H264.mp4"
        try await fixture.db.saveDownloadTask(file)
        #expect(try await suggestion() == nil)
        file.fileName = contiguousName
        try await fixture.db.saveDownloadTask(file)
        let next = try #require(try await suggestion())
        let original = try Data(contentsOf: url)
        let replaced = try replaceChapter("S02E02", with: "Titles", in: original)
        try replaced.write(to: url)
        #expect(try await suggestion() == nil)
        await #expect(throws: PlayerSavedEpisodeError.fileUnavailableInDownloadsOnly) {
            _ = try await fixture.app.continueQueuedPlayerEpisode(next: next, mediaId: seriesID, imdbId: nil,
                tmdbId: 5511, title: "Night Shift", scope: .downloadsOnly)
        }
        try original.write(to: url)
        let alternate = try await fixture.download(id: "other-next-cut", media: seriesID, episode: next.episodeId, number: 2)
        let alternateRow = try #require(try await fixture.db.fetchDownloadTask(id: "other-next-cut"))
        let fingerprint = try #require(DownloadPlaybackPolicy.fingerprint(for: alternateRow))
        _ = try await fixture.db.saveWatchHistory(.init(id: "other-next-copy", mediaId: seriesID, episodeId: next.episodeId,
            title: "Night Shift", progress: 90, duration: 1_000, downloadedCopyFingerprint: fingerprint,
            watchedAt: .now, isCompleted: false))
        let (stream, resume) = try await fixture.app.continueQueuedPlayerEpisode(next: next, mediaId: seriesID,
            imdbId: nil, tmdbId: 5511, title: "Night Shift", scope: .downloadsOnly)
        #expect(stream.streamURL == alternate && resume?.position(for: stream, episodeID: next.episodeId) == 90)
        #expect(fixture.app.activePlayerSession == nil)
        #expect(await fixture.provider.readyRequests == 0)
    }

    private func installAdjacentCombinedDownload(in fixture: LocalResumeFixture, container: String) async throws -> DownloadTask {
        let before = try Data(contentsOf: recordedCombinedFile(container: container))
        let media = try replaceChapter("S02E04", with: "S02E02", in: before)
        let url = fixture.directory.appendingPathComponent("adjacent.\(container)")
        try media.write(to: url)
        let task = DownloadTask(id: "adjacent", mediaId: seriesID, episodeId: "s2e1",
            fileName: "Night.Shift.S02E01E02.H264.\(container)", status: .completed,
            bytesWritten: Int64(media.count), totalBytes: Int64(media.count), destinationPath: url.path,
            mediaTitle: "Night Shift", mediaType: "series", seasonNumber: 2, episodeNumber: 1)
        try await fixture.db.saveDownloadTask(task)
        return task
    }

    @Test(arguments: ["mkv", "mp4"])
    func exactDownloadsSearchOpensTheChapterNotTheLatestSibling(container: String) async throws {
        let fixture = try await fixture(indexer: LocalContinuationIndexer())
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        try await fixture.db.saveMediaItem(MediaItem(id: seriesID, type: .series, title: "Night Shift", tmdbId: 5511))
        let file = try await installAdjacentCombinedDownload(in: fixture, container: container)
        let stored = try #require(try await fixture.db.fetchDownloadTask(id: file.id))
        let url = try #require(stored.destinationURL)
        let fingerprint = try #require(DownloadPlaybackPolicy.fingerprint(for: stored))
        let first = Episode(id: "s2e1", mediaId: seriesID, seasonNumber: 2, episodeNumber: 1)
        let second = Episode(id: catalogEpisode, mediaId: seriesID, seasonNumber: 2, episodeNumber: 2, title: "The next stop")
        try await fixture.db.saveEpisodes([second])
        try await fixture.db.saveWatchHistory(.init(id: "first-position", mediaId: seriesID, episodeId: first.id,
            title: "Night Shift", progress: 3, duration: 12, downloadedCopyFingerprint: fingerprint,
            watchedAt: Date(timeIntervalSince1970: 1_796_100_000), isCompleted: false, episodeInterval: 0..<6.125))
        let mark = try #require(try await fixture.db.fetchWatchHistory(mediaId: seriesID, episodeId: first.id))
        let workspace = DownloadsBrowseWorkspace()
        workspace.updateWatchSearch("Night Shift Season 2 Episode 2")
        #if VPSTUDIO_DOWNLOAD_EPISODE_LABEL_BASELINE
        let query = LibraryTextFilter.Query(workspace.watchSearch)
        #else
        let query = workspace.watchQuery
        #endif
        let group = DownloadMediaGroup(mediaId: seriesID, mediaTitle: "Night Shift", mediaType: "series",
            posterPath: nil, tasks: [stored])
        let selected = try #require(DownloadWatchCatalog.readyGroups(in: [group], matching: query).first?.tasks.first)
        #expect(selected.id == stored.id)
        let coordinate = try #require(DownloadWatchCatalog.searchedCombinedEpisode(in: selected, matching: query))
        let oldAction = try await fixture.app.prepareDownloadWatchPlayback(stored, action: .play)
        #expect(oldAction.episodeId == first.id && oldAction.initialDownloadedStart == .offerResume(time: 3, duration: 12, episodeInterval: 0..<6.125))
        #expect(oldAction.downloadedEpisodeChapter(for: oldAction.stream, episodeID: first.id) == nil)
        let firstOpen = try await fixture.app.prepareDownloadWatchPlayback(stored, action: .openEpisode(coordinate))
        #expect(firstOpen.episodeId == second.id && firstOpen.episodeDisplayTitle == second.displayTitle)
        #expect(firstOpen.pendingNextEpisodeLookup == coordinate && firstOpen.playbackScope == .downloadsOnly)
        #expect(firstOpen.initialDownloadedStart == .beginning && firstOpen.stream.streamURL == url)
        let chapter = try #require(firstOpen.downloadedEpisodeChapter(for: firstOpen.stream, episodeID: second.id))
        #expect(try chapter.position(in: firstOpen.stream, resuming: nil) == 6.125)
        #expect(chapter.acceptsLanding(in: firstOpen.stream, requested: 6.125, actual: 6.125, completed: true))
        #expect(!chapter.acceptsLanding(in: firstOpen.stream, requested: 6.125, actual: 6.124, completed: true))
        #expect(!chapter.acceptsLanding(in: firstOpen.stream, requested: 6.125, actual: 6.125, completed: false))
        #expect(firstOpen.downloadedEpisodeChapter(for: firstOpen.stream, episodeID: first.id) == nil)
        var changedOwner = firstOpen
        changedOwner.episodeId = first.id
        #expect(changedOwner.downloadedEpisodeChapter(for: changedOwner.stream, episodeID: first.id) == nil)
        var otherCopy = firstOpen.stream
        otherCopy.downloadedCopyFingerprint = String(repeating: "a", count: 64)
        #expect(firstOpen.downloadedEpisodeChapter(for: otherCopy, episodeID: second.id) == nil)
        #expect(throws: DownloadWatchPlaybackError.self) { try chapter.position(in: firstOpen.stream, resuming: 3) }
        #expect(throws: DownloadWatchPlaybackError.self) { try chapter.position(in: firstOpen.stream, resuming: 12) }
        let archived = try JSONDecoder().decode(PlayerSessionRequest.self, from: JSONEncoder().encode(firstOpen))
        #expect(archived.initialDownloadedEpisodeChapter == nil)

        try await fixture.db.saveWatchHistory(.init(id: "second-position", mediaId: seriesID, episodeId: second.id,
            title: "Night Shift", progress: 8, duration: 12, downloadedCopyFingerprint: fingerprint,
            watchedAt: mark.watchedAt.addingTimeInterval(-60), isCompleted: false, episodeInterval: 6.125..<12))
        let nextMark = try #require(try await fixture.db.fetchWatchHistory(mediaId: seriesID, episodeId: second.id))
        let resume = try await fixture.app.prepareDownloadWatchPlayback(stored, action: .openEpisode(coordinate))
        #expect(resume.episodeId == second.id && resume.stream.streamURL == url)
        #expect(resume.initialDownloadedStart == .offerResume(time: 8, duration: 12, episodeInterval: 6.125..<12))
        let resumeChapter = try #require(resume.downloadedEpisodeChapter(for: resume.stream, episodeID: second.id))
        #expect(try resumeChapter.position(in: resume.stream, resuming: 8) == 8)
        #expect(try resumeChapter.position(in: resume.stream, resuming: nil) == 6.125)
        let firstCoordinate = try #require(EpisodePlaybackCoordinate(season: 2, episode: 1))
        let firstAgain = try await fixture.app.prepareDownloadWatchPlayback(stored, action: .openEpisode(firstCoordinate))
        #expect(firstAgain.episodeId == first.id && firstAgain.initialDownloadedStart == oldAction.initialDownloadedStart)
        let firstChapter = try #require(firstAgain.downloadedEpisodeChapter(for: firstAgain.stream, episodeID: first.id))
        #expect(try firstChapter.position(in: firstAgain.stream, resuming: nil) == 0)

        let original = try Data(contentsOf: url)
        let changed = try replaceChapter("S02E02", with: "Titles", in: original)
        let manager = DownloadManager(database: fixture.db, downloadsDirectory: fixture.directory, resumePersistedDownloadsOnInit: false)
        let recheck = AppState(database: fixture.db, secretStore: TestSecretStore(), downloadManager: manager,
            testHooks: .init(beforeFinalResumeCopyRead: { try? changed.write(to: url) }))
        do {
            _ = try await recheck.prepareDownloadWatchPlayback(stored, action: .openEpisode(coordinate))
            Issue.record("Opened an episode after its named chapter was withdrawn")
        } catch DownloadWatchPlaybackError.episodeChapterUnavailable {}
        #expect(try Data(contentsOf: url).count == original.count)
        #expect(throws: DownloadWatchPlaybackError.self) { try resumeChapter.position(in: resume.stream, resuming: 8) }
        #expect(!resumeChapter.acceptsLanding(in: resume.stream, requested: 8, actual: 8, completed: true))
        #expect(recheck.activePlayerSession == nil && fixture.app.activePlayerSession == nil)
        #expect(try await fixture.db.fetchWatchHistory(mediaId: seriesID, episodeId: first.id) == mark)
        #expect(try await fixture.db.fetchWatchHistory(mediaId: seriesID, episodeId: second.id) == nextMark)
        #expect(try await fixture.db.fetchDownloadTask(id: stored.id) == stored)
        #expect(await fixture.provider.readyRequests == 0)
        await manager.shutdownAndAwaitAllJobs()
    }

    private func replaceChapter(_ name: String, with replacement: String, in data: Data) throws -> Data {
        let from = Data(name.utf8), to = Data(replacement.utf8)
        try #require(from.count == to.count && from != to && data.range(of: from) != nil)
        var output = data
        while let range = output.range(of: from) { output.replaceSubrange(range, with: to) }
        return output
    }

    #if os(visionOS)
    private func renderCombinedDownloadResume(_ resume: DownloadWatchResume, name: String) throws {
        for size in [DynamicTypeSize.large, .accessibility5] {
            let content = DownloadWatchFileActions(label: "S02E01", resume: resume, disabled: false) { _ in }
                .frame(width: 390, alignment: .leading)
                .padding(20)
                .background(Color(red: 0.06, green: 0.07, blue: 0.11))
                .environment(\.colorScheme, .dark)
                .environment(\.dynamicTypeSize, size)
            let renderer = ImageRenderer(content: content)
            renderer.scale = 2
            let image = try #require(renderer.uiImage)
            #expect(image.size.width == 430 && image.size.height > 60)
            if let directory = ProcessInfo.processInfo.environment["VPSTUDIO_DOWNLOAD_COMBINED_RESUME_OUTPUT"] {
                let url = URL(fileURLWithPath: directory).appendingPathComponent("\(name)-\(size).png")
                try #require(image.pngData()).write(to: url)
            }
        }
    }

    private func checkDecodedNextChapter(_ prepared: PreparedPlaybackSession, stream: StreamInfo,
                                         episode: EpisodePlaybackCoordinate, resumeAt: TimeInterval? = nil) async throws {
        let player = try #require(prepared.avPlayer)
        player.isMuted = true
        player.volume = 0
        let item = try #require(player.currentItem)
        try #require(try await item.asset.loadTracks(withMediaType: .audio).isEmpty)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        item.add(output)
        defer { item.remove(output) }
        let position = resumeAt ?? 6.125
        let landing = try await AVPlayerEngine.checkExpandedCandidate(prepared, stream: stream, resumeAt: resumeAt, episode: episode)
        #expect(landing.position == position && player.rate == 0)
        var displayed = CMTime.invalid
        var frame: CVPixelBuffer?
        let deadline = ContinuousClock.now + .seconds(4)
        while frame == nil && ContinuousClock.now < deadline {
            frame = output.copyPixelBuffer(forItemTime: player.currentTime(), itemTimeForDisplay: &displayed)
            if frame == nil { try await Task.sleep(for: .milliseconds(15)) }
        }
        let buffer = try #require(frame)
        #expect(displayed.seconds == position)
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let base = try #require(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
        let pixel = base + CVPixelBufferGetBytesPerRow(buffer) * (CVPixelBufferGetHeight(buffer) / 2)
            + 4 * (CVPixelBufferGetWidth(buffer) / 2)
        #expect(Int(pixel[1]) > Int(pixel[0]) + 32 && Int(pixel[1]) > Int(pixel[2]) + 32)
    }
    #endif

    @Test(arguments: ["mp4", "mkv"], [false, true])
    func laterEpisodeResumesFromTheExactDownloadFiledUnderAnEarlierEpisode(
        container: String, opaqueIDs: Bool
    ) async throws {
        let indexer = LocalContinuationIndexer()
        let fixture = try await fixture(indexer: indexer)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        try await fixture.db.saveMediaItem(MediaItem(id: seriesID, type: .series, title: "Night Shift", tmdbId: 5511))
        let origin = Episode(id: opaqueIDs ? "episode-omdb-tt4441100" : "s2e1", mediaId: seriesID,
            seasonNumber: 2, episodeNumber: 1, title: "The opening")
        let target = Episode(id: opaqueIDs ? "episode-omdb-tt4444400" : "s2e4", mediaId: seriesID,
            seasonNumber: 2, episodeNumber: 4, title: "The crossing")
        try await fixture.db.saveEpisodes([origin, target])
        let source = recordedCombinedFile(container: container)
        let url = fixture.directory.appendingPathComponent("copy.\(container)")
        try FileManager.default.copyItem(at: source, to: url)
        let bytes = Int64(try Data(contentsOf: url).count)
        let copy = DownloadTask(id: "combined-original", mediaId: seriesID, episodeId: origin.id,
            fileName: "Night.Shift.S02E01E04.H264.\(container)", status: .completed, bytesWritten: bytes, totalBytes: bytes,
            destinationPath: url.path, mediaTitle: "Night Shift", mediaType: "series",
            seasonNumber: 2, episodeNumber: 1, episodeTitle: "The opening")
        try await fixture.db.saveDownloadTask(copy)
        let alternate = try await fixture.download(id: "other-cut", media: seriesID, episode: target.id, number: 4)
        let fingerprint = try #require(DownloadPlaybackPolicy.fingerprint(for: copy))
        let history = WatchHistory(id: "saved-e4", mediaId: seriesID, episodeId: target.id, title: "Night Shift",
            progress: 8, duration: 12, downloadedCopyFingerprint: fingerprint,
            watchedAt: .now, isCompleted: false, episodeInterval: 6.125..<12)
        try await fixture.db.saveWatchHistory(history)
        let saved = try #require(try await fixture.db.fetchWatchHistory(mediaId: seriesID, episodeId: target.id))
        let request = try #require(try await fixture.app.resolveContinueWatchingSession(history: saved, preview: preview(saved)))
        #expect(request.stream.streamURL == url && request.stream.streamURL != alternate)
        #expect(request.stream.localCheckpointFingerprint == fingerprint)
        #expect(request.episodeId == target.id && request.episodeDisplayTitle == target.displayTitle)
        #expect(request.pendingNextEpisodeLookup == .init(season: 2, episode: 4))
        #expect(request.continueWatchingResume(for: request.stream, episodeID: target.id) == 8)
        #expect(request.continueWatchingResume(for: request.stream, episodeID: origin.id) == nil)

        let restart = try #require(try await fixture.app.resolveContinueWatchingSession(history: saved,
            preview: preview(saved), startsOver: true))
        #expect(restart.stream.streamURL == url && restart.episodeId == target.id)
        #expect(restart.continueWatchingStartsOver(for: restart.stream, episodeID: target.id))
        let (nextStream, nextResume) = try await fixture.app.continueQueuedPlayerEpisode(next: .init(episode: target),
            mediaId: seriesID, imdbId: nil, tmdbId: 5511, title: "Night Shift", scope: .downloadsOnly)
        #expect(nextStream == request.stream && nextResume?.position(for: nextStream, episodeID: target.id) == 8)

        let model = DetailViewModel(appState: fixture.app)
        await model.loadDetail(preview: preview(saved), configuration: .init())
        await model.refreshDownloadedPrimaryCopy()
        #expect(model.selectedEpisode?.id == target.id && model.hasDownloadedPrimaryCopy)
        #expect(await !model.shouldAutoSearchPlaybackSources())
        guard case .savedResume(let stream, let position) = await model.resolvePrimaryPlaybackSource(isExplicitResume: true) else {
            Issue.record("Detail must resolve the existing download at the saved position")
            return
        }
        #expect(stream == request.stream && position == 8)
        #expect(await fixture.provider.readyRequests == 0)
        #expect(await indexer.indexReads.isEmpty)
        #expect(await indexer.titleReads.isEmpty)
        #expect(fixture.app.activePlayerSession == nil)
        #expect(try await fixture.db.fetchWatchHistory(mediaId: seriesID, episodeId: target.id) == saved)
        #expect(try await fixture.db.fetchDownloadTask(id: copy.id)?.episodeId == origin.id)
    }

    @Test func earlierFiledDownloadNeedsTheSavedBoundsAndMustStillContainThatAuthoredEpisode() async throws {
        let fixture = try await fixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let originID = "s2e1", targetID = "s2e4"
        let url = fixture.directory.appendingPathComponent("shared.mp4")
        let original = try Data(contentsOf: recordedCombinedFile(container: "mp4"))
        try original.write(to: url)
        let size = Int64(original.count)
        let task = DownloadTask(id: "shared", mediaId: seriesID, episodeId: originID,
            fileName: "Night.Shift.S02E01E04.H264.mp4", status: .completed, bytesWritten: size, totalBytes: size,
            destinationPath: url.path, mediaTitle: "Night Shift", mediaType: "series", seasonNumber: 2, episodeNumber: 1)
        try await fixture.db.saveDownloadTask(task)
        let fingerprint = try #require(DownloadPlaybackPolicy.fingerprint(for: task))
        func record(_ interval: Range<TimeInterval>?, _ date: Date) -> WatchHistory {
            .init(id: "bookmark", mediaId: seriesID, episodeId: targetID, title: "Night Shift",
                progress: 8, duration: 12, downloadedCopyFingerprint: fingerprint,
                watchedAt: date, isCompleted: false, episodeInterval: interval)
        }
        let start = Date()
        let unverified = try await fixture.db.saveWatchHistory(record(nil, start))
        await #expect(throws: ContinueWatchingResumeError.savedDownloadUnavailable) {
            _ = try await fixture.app.resolveContinueWatchingSession(history: unverified, preview: preview(unverified))
        }
        let saved = try await fixture.db.saveWatchHistory(record(6.125..<12, start.addingTimeInterval(2)))
        let admitted = try await fixture.app.resolveContinueWatchingSession(history: saved, preview: preview(saved))
        #expect(admitted?.stream.streamURL == url)

        // Same row, filename, path and byte count; only its authored identity
        // changed. The bookkeeping fingerprint alone must not admit it.
        var wrongChapter = original
        let from = Data("S02E04".utf8), to = Data("Titles".utf8)
        try #require(wrongChapter.range(of: from) != nil)
        while let range = wrongChapter.range(of: from) { wrongChapter.replaceSubrange(range, with: to) }
        #expect(wrongChapter.count == original.count)
        try wrongChapter.write(to: url)
        await #expect(throws: ContinueWatchingResumeError.savedDownloadUnavailable) {
            _ = try await fixture.app.resolveContinueWatchingSession(history: saved, preview: preview(saved))
        }

        // Restore the real chapters, but declare one more episode in the
        // download row. End of file is not proof for an unlocated successor.
        try original.write(to: url)
        var incomplete = task
        incomplete.fileName = "Night.Shift.S02E01E04E06.H264.mp4"
        try await fixture.db.saveDownloadTask(incomplete)
        var uncertain = record(6.125..<12, start.addingTimeInterval(4))
        uncertain.downloadedCopyFingerprint = try #require(DownloadPlaybackPolicy.fingerprint(for: incomplete))
        uncertain = try await fixture.db.saveWatchHistory(uncertain)
        await #expect(throws: ContinueWatchingResumeError.savedDownloadUnavailable) {
            _ = try await fixture.app.resolveContinueWatchingSession(history: uncertain, preview: preview(uncertain))
        }
        #expect(await fixture.provider.readyRequests == 0 && fixture.app.activePlayerSession == nil)
        #expect(try await fixture.db.fetchWatchHistory(mediaId: seriesID, episodeId: targetID)?.progress == 8)
    }

    private func recordedCombinedFile(container: String) -> URL {
        TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/NativeMedia/NativeMediaCombinedEpisodeChapters.\(container)")
    }

    @Test(arguments: [true, false])
    func directHistoryResumeUsesOnlyTheCurrentExactLink(matches: Bool) async throws {
        let source = TorrentResult.fromSearch(infoHash: String(repeating: "a", count: 40),
            title: "Night.Shift.S02E03.1080p", sizeBytes: 8, seeders: 0, leechers: 0,
            indexerName: "TestAddon", directStreamURL: "https://8.8.8.8/edition.mp4?sig=fixture-secret",
            directStreamRequestHeaders: ["User-Agent": "Resume fixture"])
        var alternate = source
        alternate.directStreamURL = "https://8.8.8.8/edition.mp4?sig=other-link"
        let indexer = LocalContinuationIndexer(rows: matches ? [alternate, source] : [alternate])
        let fixture = try await fixture(indexer: indexer)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        try await fixture.db.saveMediaItem(MediaItem(id: seriesID, type: .series, title: "Night Shift", tmdbId: 5511))
        _ = try await fixture.download(id: "unrelated-offline-cut", media: seriesID, episode: encodedEpisode, number: 3)
        let original = try #require(source.directPlaybackStream(mediaID: seriesID, type: .series, season: 2, episode: 3))
        let snapshot = try #require(PlayerWatchProgressPolicy.makeSnapshot(mediaId: seriesID, episodeId: encodedEpisode,
            mediaTitle: "Night Shift", stream: original, currentTime: 157.75, duration: 1_000))
        let saved = try await fixture.db.saveWatchHistory(snapshot)
        let storedBeforeResume = try #require(try await fixture.db.fetchWatchHistory(mediaId: seriesID, episodeId: encodedEpisode))
        // A SQLite read can round Date(). Compare persisted rows on both sides
        // of Resume instead of comparing a stored timestamp with its input.
        var expectedStored = saved
        expectedStored.watchedAt = storedBeforeResume.watchedAt
        #expect(storedBeforeResume == expectedStored)
        #expect(saved.streamURL == nil)
        #expect(saved.recoveryContextJSON?.contains("fixture-secret") == false)
        #expect(saved.recoveryContextJSON?.contains("Resume fixture") == false)
        #expect(saved.matchesPlaybackCopy(original))
        #expect(!saved.matchesPlaybackCopy(original.withStreamURL(try #require(URL(string: alternate.directStreamURL!)))))
        var renamed = original
        renamed.fileName = "changed-cut.mp4"
        #expect(!saved.matchesPlaybackCopy(renamed))
        let preview = MediaPreview(id: seriesID, type: .series, title: "Night Shift", year: 2024,
            posterPath: nil, backdropPath: nil, imdbRating: nil, tmdbId: 5511, episodeId: encodedEpisode)
        if matches {
            let request = try #require(try await fixture.app.resolveContinueWatchingSession(history: saved, preview: preview))
            #expect(request.stream == original)
            #expect(request.stream.requestHeaders == original.requestHeaders)
            #expect(request.initialContinueWatchingResume == 157.75 && request.episodeId == encodedEpisode)
        } else {
            await #expect(throws: ContinueWatchingResumeError.savedSourceUnavailable) {
                _ = try await fixture.app.resolveContinueWatchingSession(history: saved, preview: preview)
            }
        }
        #expect(await indexer.indexReads == ["2:3"])
        #expect(await fixture.provider.readyRequests == 0)
        #expect(fixture.app.activePlayerSession == nil)
        let storedAfterResume = try await fixture.db.fetchWatchHistory(mediaId: seriesID, episodeId: encodedEpisode)
        #expect(storedAfterResume == storedBeforeResume)
    }

    @Test func discoverStartOverUsesTheExactDownloadWithoutErasingTheUsableCheckpoint() async throws {
        let fixture = try await fixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let expected = try await fixture.download(id: "saved-file", media: seriesID, episode: encodedEpisode, number: 3)
        let alternate = try await fixture.download(id: "alternate", media: seriesID, episode: encodedEpisode, number: 3)
        let savedFile = try #require(try await fixture.db.fetchDownloadTask(id: "saved-file"))
        var bookmark = history("saved-before-restart", media: seriesID, episode: encodedEpisode, progress: 157.75)
        bookmark.downloadedCopyFingerprint = try #require(DownloadPlaybackPolicy.fingerprint(for: savedFile))
        let latest = try await fixture.db.saveWatchHistory(bookmark)
        let storedBefore = try #require(try await fixture.db.fetchWatchHistory(mediaId: seriesID, episodeId: encodedEpisode))
        let request = try #require(try await fixture.app.resolveContinueWatchingSession(history: latest,
            preview: preview(latest), startsOver: true))
        #expect(request.stream.streamURL == expected.standardizedFileURL)
        #expect(request.stream.localCheckpointFingerprint == bookmark.downloadedCopyFingerprint)
        #expect(request.continueWatchingStartsOver(for: request.stream, episodeID: encodedEpisode))
        #expect(request.continueWatchingResume(for: request.stream, episodeID: encodedEpisode) == nil)
        #expect(!request.continueWatchingStartsOver(for: request.stream, episodeID: "s1e3"))
        #expect(!request.continueWatchingStartsOver(for: request.stream.withStreamURL(alternate), episodeID: encodedEpisode))
        var replacedCopy = request.stream
        replacedCopy.downloadedCopyFingerprint = "new-file-at-the-old-path"
        #expect(!request.continueWatchingStartsOver(for: replacedCopy, episodeID: encodedEpisode))
        #expect(!request.permitsCheckpointDuringContinueWatchingRestart(episodeID: encodedEpisode, position: 12, hasPlayed: false))
        #expect(!request.permitsCheckpointDuringContinueWatchingRestart(episodeID: encodedEpisode, position: 0.9, hasPlayed: true))
        #expect(request.permitsCheckpointDuringContinueWatchingRestart(episodeID: encodedEpisode, position: 1, hasPlayed: true))
        #expect(request.permitsCheckpointDuringContinueWatchingRestart(episodeID: "s2e4", position: 0, hasPlayed: false))
        let restored = try JSONDecoder().decode(PlayerSessionRequest.self, from: JSONEncoder().encode(request))
        #expect(!restored.continueWatchingStartsOver(for: request.stream, episodeID: encodedEpisode))
        #expect(!restored.initialContinueWatchingRestart)
        #expect(try await fixture.db.fetchWatchHistory(mediaId: seriesID, episodeId: encodedEpisode) == storedBefore)
        #expect(await fixture.provider.readyRequests == 0)
        #expect(fixture.app.activePlayerSession == nil)

        try FileManager.default.removeItem(at: expected)
        await #expect(throws: ContinueWatchingResumeError.savedDownloadUnavailable) {
            try await fixture.app.resolveContinueWatchingSession(history: latest, preview: preview(latest), startsOver: true)
        }
        #expect(FileManager.default.fileExists(atPath: alternate.path))
        #expect(try await fixture.db.fetchWatchHistory(mediaId: seriesID, episodeId: encodedEpisode) == storedBefore)
    }

    @Test(arguments: [false, true])
    func discoverStartOverChecksTheBookmarkAgainAfterTheReadyReply(bookmarkChanges: Bool) async throws {
        let fixture = try await fixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let context = try #require(StreamRecoveryContext(infoHash: "1234567890abcdef1234567890abcdef12345678",
            preferredService: .realDebrid, seasonNumber: 2, episodeNumber: 3, mediaID: seriesID, mediaType: .series,
            torrentId: "held-transfer", resolvedDebridService: DebridServiceType.realDebrid.rawValue,
            resolvedFileName: fixture.remote.fileName, resolvedFileSizeBytes: fixture.remote.sizeBytes))
        var bookmark = history("saved-remote-cut", media: seriesID, episode: encodedEpisode, progress: 143.5)
        bookmark.recoveryContextJSON = String(decoding: try JSONEncoder().encode(context), as: UTF8.self)
        let latest = try await fixture.db.saveWatchHistory(bookmark)
        if bookmarkChanges {
            var changed = latest
            changed.watchedAt.addTimeInterval(30)
            changed.progress = 156.5
            let updated = changed, db = fixture.db
            await fixture.provider.setBeforeReply { _ = try await db.saveWatchHistory(updated) }
        }
        do {
            let request = try #require(try await fixture.app.resolveContinueWatchingSession(history: latest,
                preview: preview(latest), startsOver: true))
            #expect(!bookmarkChanges)
            #expect(request.stream.streamURL == fixture.remote.streamURL)
            #expect(request.stream.recoveryContext?.reuseExistingTransferOnly == true)
            #expect(request.continueWatchingStartsOver(for: request.stream, episodeID: encodedEpisode))
        } catch ContinueWatchingResumeError.checkpointChanged {
            #expect(bookmarkChanges)
        }
        #expect(await fixture.provider.readyRequests == 1)
        #expect(try await fixture.db.fetchWatchHistory(mediaId: seriesID, episodeId: encodedEpisode)?.progress
            == (bookmarkChanges ? 156.5 : 143.5))
        #expect(fixture.app.activePlayerSession == nil)
    }

    @Test func aBookmarkWithoutSourceEvidenceDoesNotOfferAnAutomaticRestartOfAnUnidentifiedCut() async throws {
        let fixture = try await fixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        _ = try await fixture.download(id: "only-copy-but-unproved", media: seriesID, episode: encodedEpisode, number: 3)
        let saved = try await fixture.db.saveWatchHistory(
            history("source-less", media: seriesID, episode: encodedEpisode, progress: 63))
        await #expect(throws: ContinueWatchingResumeError.savedSourceUnavailable) {
            try await fixture.app.resolveContinueWatchingSession(history: saved, preview: preview(saved), startsOver: true)
        }
        #expect(try await fixture.db.fetchWatchHistory(mediaId: seriesID, episodeId: encodedEpisode)?.progress == 63)
        #expect(await fixture.provider.readyRequests == 0)
    }

    @Test(arguments: ["ready", "missing", "moved"])
    func detailsResumeUsesTheSameDirectCheckpointWithoutAParallelSourceSearch(state: String) async throws {
        let mediaID = "movie-omdb-tt9847123"
        let item = MediaItem(id: mediaID, type: .movie, title: "Night Shift")
        let row = TorrentResult.fromSearch(infoHash: String(repeating: "a", count: 40),
            title: "Night.Shift.1080p", sizeBytes: 8, seeders: 0, leechers: 0, indexerName: "TestAddon",
            directStreamURL: "https://8.8.8.8/direct.mp4?sig=fixture")
        var alternate = row
        alternate.directStreamURL = "https://8.8.8.8/direct.mp4?sig=alternate"
        let indexer = LocalContinuationIndexer(rows: state == "missing" ? [alternate] : [alternate, row])
        let fixture = try await fixture(indexer: indexer)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        try await fixture.db.saveMediaItem(item)
        _ = try await fixture.download(id: "other-movie-cut", media: mediaID, episode: nil, movie: true)
        let original = try #require(row.directPlaybackStream(mediaID: mediaID, type: .movie, season: nil, episode: nil))
        let snapshot = try #require(PlayerWatchProgressPolicy.makeSnapshot(mediaId: mediaID, episodeId: nil,
            mediaTitle: item.title, stream: original, currentTime: 153.25, duration: 1_000))
        let saved = try await fixture.db.saveWatchHistory(snapshot)
        let model = DetailViewModel(appState: fixture.app)
        defer { model.cancelInFlightWork() }
        model.mediaItem = item
        model.setPreviewContext(preview(saved))
        await model.reloadWatchHistoryState()
        try #require(model.primaryPlaybackResumeTime == 153.25)
        await model.refreshDownloadedPrimaryCopy()
        #expect(!model.hasDownloadedPrimaryCopy)
        #expect(!(await model.shouldAutoSearchPlaybackSources()))
        #expect(await indexer.indexReads.isEmpty)

        if state == "moved" {
            var changed = saved
            changed.progress = 188.5
            changed.watchedAt.addTimeInterval(2)
            let newer = changed
            let db = fixture.db
            await indexer.setBeforeReply { _ = try await db.saveWatchHistory(newer) }
        }
        let result = await model.resolvePrimaryPlaybackSource(isExplicitResume: true)
        switch (state, result) {
        case ("ready", .savedResume(let stream, let position)):
            #expect(stream == original && position == 153.25)
        case ("missing", .savedResumeFailed(.savedSourceUnavailable)),
             ("moved", .savedResumeFailed(.checkpointChanged)):
            break
        default:
            Issue.record("Detail did not honor the saved direct source and checkpoint")
        }
        #expect(!model.isDiscoveringSources)
        #expect(await indexer.indexReads == ["-1:-1"])
        #expect(await fixture.provider.readyRequests == 0)
        #expect(fixture.app.activePlayerSession == nil)
        #expect(try await fixture.db.fetchWatchHistory(mediaId: mediaID, episodeId: nil)?.progress
            == (state == "moved" ? 188.5 : 153.25))
    }

    @Test func downloadPlayWaitsForTheFirstCheckpointButExplicitStartOverDoesNot() async throws {
        let fixture = try await fixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let media = "movie-omdb-tt7123456"
        _ = try await fixture.download(id: "owned-close", media: media, episode: nil, movie: true)
        let task = try #require(try await fixture.db.fetchDownloadTask(id: "owned-close"))
        let prepared = try #require(try await fixture.app.playerSessionForDownload(task))
        let fingerprint = try #require(prepared.stream.localCheckpointFingerprint)
        let (held, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        let writer = fixture.app.playbackCheckpointQueue.enqueue(checkpoint: .init(mediaID: media, episodeID: nil)) {
            var iterator = held.makeAsyncIterator()
            _ = await iterator.next()
            do {
                try await fixture.db.saveWatchHistory(.init(id: "owned-first-close", mediaId: media,
                    title: "Owned", progress: 47.5, duration: 900, downloadedCopyFingerprint: fingerprint,
                    watchedAt: Date(timeIntervalSince1970: 1_000), isCompleted: false))
            } catch { Issue.record(error) }
        }
        var playResult: Result<PlayerSessionRequest, Error>?
        var restartResult: Result<PlayerSessionRequest, Error>?
        let plays = Task {
            do { playResult = .success(try await fixture.app.prepareDownloadWatchPlayback(task, action: .play)) }
            catch { playResult = .failure(error) }
        }
        let restarts = Task {
            do { restartResult = .success(try await fixture.app.prepareDownloadWatchPlayback(task, action: .startOver)) }
            catch { restartResult = .failure(error) }
        }
        for _ in 0..<100 {
            if restartResult != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(restartResult != nil)
        #expect(playResult == nil)
        release.finish()
        await writer.value
        await plays.value
        await restarts.value
        let play = try #require(playResult).get()
        let restart = try #require(restartResult).get()
        #expect(play.downloadedStart(for: play.stream, episodeID: nil) == .offerResume(time: 47.5, duration: 900))
        #expect(restart.downloadedStart(for: restart.stream, episodeID: nil) == .beginning)
        #expect(await fixture.provider.readyRequests == 0)
    }

    @Test(arguments: ["debrid", "yawf", "legacy", "downloaded"])
    func manualSourcesConfirmTheSelectedEpisodeAndCopyBeforeReturningAHandoff(kind: String) async throws {
        let fixture = try await fixture(indexer: LocalContinuationIndexer())
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        try await fixture.db.saveMediaItem(MediaItem(id: seriesID, type: .series, title: "Night Shift", tmdbId: 5511))
        let episode = Episode(id: catalogEpisode, mediaId: seriesID, seasonNumber: 2, episodeNumber: 3)
        var saved = history("manual-saved", media: legacyID, episode: encodedEpisode, progress: 157.75)
        var chosen = fixture.remote
        if kind == "downloaded" {
            _ = try await fixture.download(id: "exact-manual-cut", media: legacyID, episode: encodedEpisode, number: 3)
            let local = try #require(try await fixture.app.resolveDownloadedPlayback(mediaID: legacyID, type: .series,
                episodeID: encodedEpisode, catalogEpisode: nil, savedContext: nil))
            chosen = local.stream
            saved.downloadedCopyFingerprint = try #require(chosen.localCheckpointFingerprint)
        } else if kind != "legacy" {
            let server = kind == "yawf"
            let context = try #require(StreamRecoveryContext(infoHash: String(repeating: "1", count: 40),
                preferredService: .realDebrid, seasonNumber: 2, episodeNumber: 3, mediaID: legacyID, mediaType: .series,
                torrentId: server ? nil : "held-transfer", resolvedDebridService: server ? "RD" : "real_debrid",
                resolvedFileName: chosen.fileName, resolvedFileSizeBytes: chosen.sizeBytes,
                resolutionAuthority: server ? .yawfStream : .localDebrid, reuseExistingTransferOnly: true))
            saved.recoveryContextJSON = String(decoding: try JSONEncoder().encode(context), as: UTF8.self)
            chosen = chosen.withRecoveryContext(context)
            if server { chosen = chosen.markingTrustedConfiguredServerURL() }
        }
        saved = try await fixture.db.saveWatchHistory(saved)
        _ = try await fixture.db.saveWatchHistory(history("neighbor", media: legacyID, episode: "s2e4", progress: 432))
        let current = PlayerSessionRequest(stream: fixture.remote, mediaTitle: "Night Shift", mediaId: seriesID, episodeId: "s2e2")
        fixture.app.activePlayerSession = current
        func confirm(_ stream: StreamInfo, choice: PlayerResumeChoice = .resume) async throws -> PlayerEpisodeResumeHandoff? {
            try await fixture.app.confirmManualEpisodeResume(episode: episode, mediaID: seriesID, stream: stream,
                choice: choice, scope: .standard, includesProgress: true, ownsSelection: { true })
        }
        let handoff = try #require(try await confirm(chosen))
        #expect(handoff.position(for: chosen, episodeID: episode.id) == 157.75)
        #expect(handoff.position(for: chosen, episodeID: "s2e4") == nil)
        if var otherContext = chosen.recoveryContext {
            var otherCut = chosen
            otherCut.fileName = "alternate-cut.mp4"
            otherContext.infoHash = String(repeating: "2", count: 40)
            let anotherHash = chosen.withRecoveryContext(otherContext)
            for other in [otherCut, anotherHash, chosen.withRecoveryContext(nil)] {
                await #expect(throws: PlayerEpisodeContinuationError.resumeNeedsMatchingVersion) {
                    _ = try await confirm(other)
                }
            }
            #expect(try await confirm(otherCut, choice: .startOver) == nil)
        } else if kind == "downloaded" {
            await #expect(throws: PlayerEpisodeContinuationError.resumeNeedsMatchingVersion) {
                _ = try await confirm(fixture.remote)
            }
            #expect(try await confirm(fixture.remote, choice: .startOver) == nil)
        }
        #expect(fixture.app.activePlayerSession?.id == current.id)
        #expect(fixture.app.activePlayerSession?.episodeId == "s2e2")
        #expect(try await fixture.db.fetchWatchHistory(mediaId: legacyID, episodeId: encodedEpisode) == saved)
        #expect(await fixture.provider.readyRequests == 0)
    }

    @Test func unreadManualResumeIsNotTheBeginningAndExplicitRestartSkipsTheRead() async throws {
        let fixture = try await fixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        try await fixture.db.saveMediaItem(MediaItem(id: seriesID, type: .series, title: "Night Shift", tmdbId: 5511))
        let episode = Episode(id: catalogEpisode, mediaId: seriesID, seasonNumber: 2, episodeNumber: 3)
        func confirm(_ choice: PlayerResumeChoice = .resume, scope: PlaybackSessionScope = .standard,
                     includesProgress: Bool = true, owns: Bool = true) async throws -> PlayerEpisodeResumeHandoff? {
            try await fixture.app.confirmManualEpisodeResume(episode: episode, mediaID: seriesID,
                stream: fixture.remote, choice: choice, scope: scope, includesProgress: includesProgress,
                ownsSelection: { owns })
        }
        #expect(try await confirm() == nil, "An episode with no saved time can start at the beginning")
        try await fixture.db.writeInTransaction { db in
            try db.execute(sql: "ALTER TABLE watch_history RENAME TO unavailable_watch_history")
        }
        await #expect(throws: ContinueWatchingResumeError.historyUnavailable) { _ = try await confirm() }
        await #expect(throws: CancellationError.self) { _ = try await confirm(owns: false) }
        #expect(try await confirm(.startOver) == nil)
        #expect(try await confirm(scope: .serverHistory) == nil)
        #expect(try await confirm(includesProgress: false) == nil)
        try await fixture.app.settingsManager.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        #expect(try await confirm() == nil)
        #expect(await fixture.provider.readyRequests == 0)
    }

    @Test(arguments: ["unchanged", "moved", "removed", "completed", "private", "progress-hidden"])
    func knownManualResumeDoesNotStartOverWhenItsPositionDisappears(change: String) async throws {
        let fixture = try await fixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        try await fixture.db.saveMediaItem(MediaItem(id: seriesID, type: .series, title: "Night Shift", tmdbId: 5511))
        let episode = Episode(id: catalogEpisode, mediaId: seriesID, seasonNumber: 2, episodeNumber: 3)
        let initial = try await fixture.db.saveWatchHistory(history("manual-opening", media: legacyID,
            episode: encodedEpisode, progress: 42.25))
        _ = try await fixture.db.saveWatchHistory(history("manual-sibling", media: legacyID, episode: "s2e4", progress: 91))
        let current = PlayerSessionRequest(stream: fixture.remote, mediaTitle: "Night Shift",
            mediaId: seriesID, episodeId: "s2e2")
        fixture.app.activePlayerSession = current
        func confirm(_ choice: PlayerResumeChoice) async throws -> PlayerEpisodeResumeHandoff? {
            try await fixture.app.confirmManualEpisodeResume(episode: episode, mediaID: seriesID, stream: fixture.remote,
                choice: choice, scope: .standard, includesProgress: change != "progress-hidden",
                requiresSavedPosition: true, ownsSelection: { fixture.app.activePlayerSession?.id == current.id })
        }

        // Source resolution is already in flight; the chooser carried the
        // requirement from the history row the viewer actually saw.
        switch change {
        case "moved", "completed":
            var updated = initial
            updated.watchedAt = initial.watchedAt.addingTimeInterval(10)
            updated.progress = change == "completed" ? updated.duration : 87.5
            updated.isCompleted = change == "completed"
            _ = try await fixture.db.saveWatchHistory(updated)
        case "removed":
            #expect(try await fixture.db.removeWatchHistorySnapshot(initial))
        case "private":
            try await fixture.app.settingsManager.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        default:
            break
        }
        if change == "unchanged" || change == "moved" {
            let handoff = try #require(try await confirm(.resume))
            #expect(handoff.position(for: fixture.remote, episodeID: episode.id) == (change == "moved" ? 87.5 : 42.25))
        } else {
            await #expect(throws: PlayerEpisodeContinuationError.resumePositionUnavailable) {
                _ = try await confirm(.resume)
            }
        }
        #expect(try await confirm(.startOver) == nil)
        #expect(fixture.app.activePlayerSession?.id == current.id)
        #expect(fixture.app.activePlayerSession?.episodeId == "s2e2")
        #expect(await fixture.provider.readyRequests == 0)
    }

    @Test func cachedMovieDetailsCanResumeTheLocalCopyWithoutMetadataSetup() async throws {
        let fixture = try await fixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let mediaID = "movie-omdb-tt7654007"
        let item = MediaItem(id: mediaID, type: .movie, title: "Night Shift",
                             posterPath: "/night-shift.jpg", overview: "A saved synopsis.")
        try await fixture.db.saveMediaItem(item)
        let file = try await fixture.download(id: "movie-local", media: mediaID, episode: nil, movie: true)
        let progress = history("movie-resume", media: mediaID, episode: nil, progress: 43)
        try await fixture.db.saveWatchHistory(progress)

        let model = DetailViewModel(appState: fixture.app)
        await model.loadDetail(preview: preview(progress), configuration: .init())
        await model.refreshDownloadedPrimaryCopy()
        #expect(model.error == nil)
        #expect(model.mediaItem?.posterPath == item.posterPath)
        #expect(model.mediaItem?.overview == item.overview)
        #expect(model.primaryPlaybackResumeTime == 43)
        #expect(model.hasDownloadedPrimaryCopy)
        guard case .downloaded(let stream) = await model.resolvePrimaryPlaybackSource(isExplicitResume: true) else {
            Issue.record("The cached movie did not open its managed file.")
            return
        }
        #expect(stream.streamURL.standardizedFileURL == file.standardizedFileURL)
        #expect(await fixture.provider.readyRequests == 0)

        try FileManager.default.removeItem(at: file)
        await model.refreshDownloadedPrimaryCopy()
        #expect(!model.hasDownloadedPrimaryCopy)
        #expect(model.error == nil)
    }

    @Test func offlineDetailsKeepTheExplicitEpisodeAheadOfTheNewerBookmark() async throws {
        let fixture = try await fixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        try await fixture.db.saveMediaItem(MediaItem(id: seriesID, type: .series, title: "Night Shift", tmdbId: 5511))
        let first = Episode(id: catalogEpisode, mediaId: seriesID, seasonNumber: 2, episodeNumber: 3, title: "Late Arrival")
        let second = Episode(id: "episode-omdb-tt7654872", mediaId: seriesID, seasonNumber: 3,
                             episodeNumber: 1, title: "New Shift")
        try await fixture.db.saveEpisodes([first, second])
        let file = try await fixture.download(id: "episode-local", media: seriesID, episode: first.id, number: 3)
        let progress = history("exact-episode", media: seriesID, episode: first.id, progress: 72)
        try await fixture.db.saveWatchHistory(progress)
        let bookmark = SeriesViewingPosition(seasonNumber: 3, episodeNumber: 1, episodeID: second.id,
                                             updatedAt: Date(timeIntervalSince1970: 2_000))
        try await fixture.db.saveSeriesViewingPosition(bookmark, mediaId: seriesID)

        let model = DetailViewModel(appState: fixture.app)
        await model.loadDetail(preview: preview(progress), configuration: .init())
        await model.refreshDownloadedPrimaryCopy()
        #expect(model.error == nil)
        #expect(model.selectedEpisode?.displayTitle == "S02E03 - Late Arrival")
        #expect(model.primaryPlaybackResumeTime == 72)
        #expect(model.hasDownloadedPrimaryCopy)
        #expect(model.seasons.isEmpty && model.episodes.isEmpty && model.offersManualEpisodeSearch)
        guard case .downloaded(let stream) = await model.resolvePrimaryPlaybackSource(isExplicitResume: true) else {
            Issue.record("The explicit cached episode did not resolve its own file.")
            return
        }
        #expect(stream.streamURL.standardizedFileURL == file.standardizedFileURL)
        #expect(await fixture.provider.readyRequests == 0)

        await model.loadDetail(preview: MediaPreview(id: seriesID, type: .series, title: "Night Shift"), configuration: .init())
        #expect(model.selectedSeason == 3)
        #expect(model.selectedEpisode?.displayTitle == "S03E01 - New Shift")
        #expect(model.primaryPlaybackResumeTime == nil)
        #expect(try await fixture.db.fetchSeriesViewingPosition(mediaId: seriesID) == bookmark)
    }

    @Test func offlineDetailsNeverSubstituteAForeignEpisodeOrMaskTheServerConfigurationFailure() async throws {
        let fixture = try await fixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let other = "series-omdb-tt7654333"
        let foreign = "episode-omdb-tt7654879"
        let item = MediaItem(id: seriesID, type: .series, title: "Night Shift", tmdbId: 5511)
        try await fixture.db.saveMediaItem(item)
        try await fixture.db.saveMediaItem(MediaItem(id: other, type: .series, title: "Another Show"))
        try await fixture.db.saveEpisodes([
            Episode(id: catalogEpisode, mediaId: seriesID, seasonNumber: 2, episodeNumber: 3),
            Episode(id: foreign, mediaId: other, seasonNumber: 2, episodeNumber: 3)
        ])
        _ = try await fixture.download(id: "not-requested", media: seriesID, episode: catalogEpisode, number: 3)
        let route = MediaPreview(id: seriesID, type: .series, title: "Night Shift",
                                 episodeId: foreign, seasonNumber: 2, episodeNumber: 3)
        let model = DetailViewModel(appState: fixture.app)
        await model.loadDetail(preview: route, configuration: .init())
        #expect(model.error == nil)
        #expect(model.selectedEpisode == nil)
        #expect(model.unavailableEpisodeTarget != nil)
        #expect(model.primaryPlaybackIdentity == nil)

        try await fixture.app.settingsManager.setBool(key: SettingsKeys.yawfStreamEnabled, value: true)
        await model.loadDetail(preview: route, configuration: .init())
        #expect(model.error == .metadataSetupRequired(feature: DetailMetadataConfigurationPolicy.setupRequiredFeature))
        #expect(model.mediaItem == nil && model.selectedEpisode == nil)
    }

    @Test
    func resumeFindsTheExactDownloadedEpisodeAcrossProvenAliasesWithoutAnyProvider() async throws {
        let fixture = try await fixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        try await fixture.db.saveMediaItem(MediaItem(id: seriesID, type: .series, title: "Night Shift", tmdbId: 5511))
        try await fixture.db.saveEpisodes([Episode(id: catalogEpisode, mediaId: seriesID, seasonNumber: 2,
                                                  episodeNumber: 3, title: "Late Arrival")])
        let expected = try await fixture.download(id: "chosen", media: seriesID, episode: catalogEpisode, number: 3)
        _ = try await fixture.download(id: "s1e3", media: legacyID, episode: "s1e3", season: 1, number: 3)
        _ = try await fixture.download(id: "next", media: legacyID, episode: "s2e4", number: 4)
        _ = try await fixture.download(id: "unproven-opaque", media: seriesID, episode: "bare-id", number: 3)
        _ = try await fixture.download(id: "foreign", media: "series-tmdb-5512", episode: "s2e3", number: 3)
        let target = history("current", media: legacyID, episode: encodedEpisode, progress: 157.75)
        try await fixture.db.saveWatchHistory(target)
        try await fixture.db.saveWatchHistory(history("older-season", media: seriesID, episode: "s1e3", progress: 62))
        let request = try #require(try await fixture.app.resolveContinueWatchingSession(history: target, preview: preview(target)))
        #expect(request.stream.streamURL.standardizedFileURL == expected.standardizedFileURL)
        #expect(request.stream.debridService == "local")
        #expect(request.mediaId == seriesID)
        #expect(request.episodeId == encodedEpisode)
        #expect(request.episodeDisplayTitle == "S02E03 - Late Arrival")
        #expect(request.pendingNextEpisodeLookup == EpisodePlaybackCoordinate(season: 2, episode: 3))
        #expect(request.shouldResumeOnOpen(episodeID: encodedEpisode))
        #expect(!request.shouldResumeOnOpen(episodeID: "s2e4"))
        #expect(request.continueWatchingResume(for: request.stream, episodeID: encodedEpisode) == 157.75)
        #expect(request.continueWatchingResume(for: request.stream, episodeID: "s2e4") == nil)
        #expect(request.continueWatchingResume(for: fixture.remote, episodeID: encodedEpisode) == nil)
        let stored = try await PlaybackResumeCheckpointLookup.history(
            in: fixture.db, mediaID: request.mediaId, episodeID: request.episodeId, catalogEpisode: nil
        )
        #expect(WatchProgressResumePolicy.resumeTime(for: stored) == 157.75)
        #expect(await fixture.provider.readyRequests == 0)
        #expect(fixture.app.activePlayerSession == nil) // Resolver must not launch playback.

        let archive = try JSONEncoder().encode(request)
        let fields = try #require(try JSONSerialization.jsonObject(with: archive) as? [String: String])
        #expect(Set(fields.keys) == ["id"])
        let restored = try JSONDecoder().decode(PlayerSessionRequest.self, from: archive)
        #expect(!restored.shouldResumeOnOpen(episodeID: nil))
        #expect(restored.continueWatchingResume(for: request.stream, episodeID: encodedEpisode) == nil)
    }

    @Test
    func knownReleaseUsesLocalExactCopyThenFallsBackToSavedReadyTransferAfterLoss() async throws {
        let fixture = try await fixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let copy = try await fixture.download(id: "exact", media: legacyID, episode: encodedEpisode, number: 3,
                                              name: fixture.remote.fileName)
        _ = try await fixture.download(id: "different-cut", media: legacyID, episode: encodedEpisode, number: 3)
        _ = try await fixture.download(id: "wrong-size", media: legacyID, episode: encodedEpisode, number: 3,
                                       name: fixture.remote.fileName, size: 7)
        let context = try #require(StreamRecoveryContext(infoHash: "1234567890abcdef1234567890abcdef12345678",
            preferredService: .realDebrid, seasonNumber: 2, episodeNumber: 3, mediaID: legacyID, mediaType: .series,
            torrentId: "held-transfer", resolvedDebridService: DebridServiceType.realDebrid.rawValue,
            resolvedFileName: fixture.remote.fileName, resolvedFileSizeBytes: fixture.remote.sizeBytes))
        var target = history("continue", media: legacyID, episode: encodedEpisode, progress: 535)
        target.recoveryContextJSON = String(decoding: try JSONEncoder().encode(context), as: UTF8.self)
        try await fixture.db.saveWatchHistory(target)
        let offline = try #require(try await fixture.app.resolveContinueWatchingSession(history: target, preview: preview(target)))
        #expect(offline.stream.streamURL.standardizedFileURL == copy.standardizedFileURL)
        #expect(await fixture.provider.readyRequests == 0)
        try FileManager.default.removeItem(at: copy)
        let fallback = try #require(try await fixture.app.resolveContinueWatchingSession(history: target, preview: preview(target)))
        #expect(fallback.stream.streamURL == fixture.remote.streamURL)
        #expect(fallback.stream.recoveryContext?.reuseExistingTransferOnly == true)
        #expect(fallback.shouldResumeOnOpen(episodeID: encodedEpisode))
        #expect(await fixture.provider.readyRequests == 1)
        #expect(try await fixture.db.fetchDownloadTask(id: "exact")?.destinationPath == copy.path)
    }

    @Test(arguments: ["ready", "lost", "new-checkpoint", "stale-card"])
    func detailResumeReopensTheSavedReadyTransferBeforeDiscoveringAnotherCut(state: String) async throws {
        var other = Fixtures.torrent(hash: "alternate-fixture", title: "Different Cut", quality: .hd1080p)
        other.directStreamURL = "https://8.8.8.8/alternate-cut.mp4"
        let indexer = LocalContinuationIndexer(rows: [other])
        let fixture = try await fixture(indexer: indexer)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let mediaID = "movie-omdb-tt7199842"
        let item = MediaItem(id: mediaID, type: .movie, title: "Night Shift")
        try await fixture.db.saveMediaItem(item)
        let context = try #require(StreamRecoveryContext(infoHash: String(repeating: "1", count: 40),
            mediaID: mediaID, mediaType: .movie, torrentId: "held-transfer",
            resolvedDebridService: DebridServiceType.realDebrid.rawValue,
            resolvedFileName: fixture.remote.fileName, resolvedFileSizeBytes: fixture.remote.sizeBytes))
        var checkpoint = history("detail-online", media: mediaID, episode: nil, progress: 153.25)
        checkpoint.recoveryContextJSON = String(decoding: try JSONEncoder().encode(context), as: UTF8.self)
        let stored = try await fixture.db.saveWatchHistory(checkpoint)
        let model = DetailViewModel(appState: fixture.app)
        defer { model.cancelInFlightWork() }
        model.mediaItem = item
        model.setPreviewContext(preview(checkpoint))
        await model.reloadWatchHistoryState()
        try #require(model.primaryPlaybackResumeTime == 153.25)

        let db = fixture.db
        var fresh = stored
        fresh.progress = 181.5
        fresh.watchedAt.addTimeInterval(2)
        let updated = fresh
        if state == "lost" {
            await fixture.provider.setBeforeReply { throw DebridReadyTransferReference.unavailable }
        } else if state == "new-checkpoint" {
            await fixture.provider.setBeforeReply { _ = try await db.saveWatchHistory(updated) }
        } else if state == "stale-card" {
            try await db.saveWatchHistory(updated)
        }
        let outcome = await model.resolvePrimaryPlaybackSource(isExplicitResume: true)
        switch (state, outcome) {
        case ("ready", .savedResume(let stream, let position)):
            #expect(stream.fileName == fixture.remote.fileName && position == 153.25)
            #expect(stream.recoveryContext?.reuseExistingTransferOnly == true)
            #expect(stored.matchesPlaybackCopy(stream))
            var differentCut = stream
            differentCut.fileName = "alternate-cut.mp4"
            #expect(!stored.matchesPlaybackCopy(differentCut))
            differentCut = stream
            differentCut.recoveryContext?.infoHash = String(repeating: "2", count: 40)
            #expect(!stored.matchesPlaybackCopy(differentCut))
        case ("lost", .savedResumeFailed(.savedSourceUnavailable)),
             ("new-checkpoint", .savedResumeFailed(.checkpointChanged)),
             ("stale-card", .savedResumeFailed(.checkpointChanged)):
            break
        default:
            Issue.record("Detail Resume did not preserve the original copy and checkpoint.")
        }
        #expect(await indexer.indexReads.isEmpty)
        #expect(await indexer.titleReads.isEmpty)
        #expect(await fixture.provider.readyRequests == (state == "stale-card" ? 0 : 1))
        #expect(fixture.app.activePlayerSession == nil)
        #expect(try await db.fetchMoviePlaybackCheckpoint(mediaID: mediaID)?.progress
            == (state == "new-checkpoint" || state == "stale-card" ? 181.5 : 153.25))
    }

    @Test
    func typedMovieAndEpisodeRoutesDoNotBorrowAmbiguousOrWrongFiles() async throws {
        let fixture = try await fixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        // A movie and series share the same provider number. Only the typed title is valid.
        _ = try await fixture.download(id: "movie", media: "movie-tmdb-5511", episode: nil, movie: true)
        _ = try await fixture.download(id: "opaque-sibling", media: legacyID, episode: "unknown-sibling", number: 3)
        _ = try await fixture.download(id: "conflicting-coordinate", media: legacyID, episode: "s2e3", number: 4)
        let series = history("series", media: legacyID, episode: encodedEpisode, progress: 42)
        try await fixture.db.saveWatchHistory(series)
        #expect(try await fixture.app.resolveContinueWatchingSession(history: series, preview: preview(series)) == nil)
        let movie = history("movie", media: "tmdb-5511", episode: nil, progress: 42)
        try await fixture.db.saveWatchHistory(movie)
        let movieRequest = try #require(try await fixture.app.resolveContinueWatchingSession(history: movie, preview: preview(movie)))
        #expect(movieRequest.stream.fileName == "movie.mp4")
        #expect(movieRequest.shouldResumeOnOpen(episodeID: nil))
        _ = try await fixture.download(id: "second-movie-cut", media: "movie-tmdb-5511", episode: nil, movie: true)
        #expect(try await fixture.app.resolveContinueWatchingSession(history: movie, preview: preview(movie)) == nil)
        var completed = movie
        completed.isCompleted = true
        try await fixture.db.saveWatchHistory(completed)
        await #expect(throws: ContinueWatchingResumeError.checkpointChanged) {
            try await fixture.app.resolveContinueWatchingSession(history: movie, preview: preview(movie))
        }
        #expect(await fixture.provider.readyRequests == 0)
    }

    @Test
    func discoverCanOfferAndResolveARealDownloadedEpisodeWithoutCachedMediaOrDuration() async throws {
        let fixture = try await fixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let file = try await fixture.download(id: "offline-episode", media: legacyID,
                                              episode: encodedEpisode, number: 3)
        var target = history("offline", media: legacyID, episode: encodedEpisode, progress: 173.5)
        target.duration = 0
        try await fixture.db.saveWatchHistory(target)
        try await fixture.db.saveWatchHistory(history("small-checkpoint", media: legacyID, episode: "s2e1", progress: 0.75))
        let discover = DiscoverViewModel(database: fixture.db)
        await discover.loadContinueWatching()
        #expect(discover.continueWatching.count == 1)
        let row = try #require(discover.continueWatching.first)
        #expect(row.preview.title == target.title)
        #expect(row.preview.episodeId == encodedEpisode && row.preview.seasonNumber == 2 && row.preview.episodeNumber == 3)
        #expect(ContinueWatchingCardPolicy.progress(for: row.history) == nil)
        #expect(ContinueWatchingCardPolicy.remainingSeconds(for: row.history) == nil)
        let request = try #require(try await fixture.app.resolveContinueWatchingSession(history: row.history, preview: row.preview))
        #expect(request.stream.streamURL.standardizedFileURL == file.standardizedFileURL)
        let stored = try await PlaybackResumeCheckpointLookup.history(
            in: fixture.db, mediaID: request.mediaId, episodeID: request.episodeId, catalogEpisode: nil
        )
        #expect(WatchProgressResumePolicy.resumeTime(for: stored) == 173.5)
        #expect(await fixture.provider.readyRequests == 0)
    }

    @Test
    func discoverResumesAnEarlyEpisodeCheckpointFromTheExactDownloadedCopy() async throws {
        let fixture = try await fixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let file = try await fixture.download(id: "opening", media: legacyID, episode: encodedEpisode, number: 3)
        var target = history("opening-position", media: legacyID, episode: encodedEpisode, progress: 1)
        target.duration = 2_700
        try await fixture.db.saveWatchHistory(target)

        let discover = DiscoverViewModel(database: fixture.db)
        await discover.loadContinueWatching()
        let row = try #require(discover.continueWatching.first)
        let request = try #require(try await fixture.app.resolveContinueWatchingSession(
            history: row.history, preview: row.preview, requiresCurrentCheckpoint: true))
        #expect(row.preview.episodeId == encodedEpisode)
        #expect(request.episodeId == encodedEpisode)
        #expect(request.stream.streamURL.standardizedFileURL == file.standardizedFileURL)
        #expect(request.continueWatchingResume(for: request.stream, episodeID: encodedEpisode) == 1)
        #expect(await fixture.provider.readyRequests == 0)
    }

    @Test
    func staleCardUsesTheLatestEditionAndItsOwnTimestampWithoutAnIndexer() async throws {
        let fixture = try await fixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let correct = try await fixture.download(id: "recent-cut", media: legacyID, episode: encodedEpisode,
            number: 3, name: "recent-cut.mp4")
        _ = try await fixture.download(id: "older-cut", media: legacyID, episode: encodedEpisode,
            number: 3, name: "older-cut.mp4")
        let stale = try withReadySource(history("history", media: legacyID, episode: encodedEpisode, progress: 42),
            fileName: "older-cut.mp4")
        var latest = try withReadySource(stale, fileName: "recent-cut.mp4")
        latest.progress = 157.75
        latest.watchedAt = stale.watchedAt.addingTimeInterval(5)
        try await fixture.db.saveWatchHistory(latest)

        let request = try #require(try await fixture.app.resolveContinueWatchingSession(history: stale, preview: preview(stale)))
        #expect(request.stream.streamURL.standardizedFileURL == correct.standardizedFileURL)
        #expect(request.continueWatchingResume(for: request.stream, episodeID: encodedEpisode) == 157.75)
        #expect(await fixture.provider.readyRequests == 0 && fixture.app.activePlayerSession == nil)
    }

    @Test
    func historyChangeDuringReadyLinkLookupCannotOpenTheOldSource() async throws {
        let fixture = try await fixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let selected = try withReadySource(history("pending", media: legacyID, episode: encodedEpisode, progress: 85),
            fileName: fixture.remote.fileName)
        let stored = try await fixture.db.saveWatchHistory(selected)
        guard let original = try await fixture.db.fetchWatchHistory(mediaId: legacyID, episodeId: stored.episodeId) else {
            Issue.record("Fixture did not save its checkpoint")
            return
        }
        let db = fixture.db
        await fixture.provider.setBeforeReply {
            let removed = try await db.removeWatchHistorySnapshot(original)
            #expect(removed)
        }

        await #expect(throws: ContinueWatchingResumeError.checkpointChanged) {
            try await fixture.app.resolveContinueWatchingSession(history: original, preview: preview(original))
        }
        #expect(await fixture.provider.readyRequests == 1)
        #expect(try await db.fetchWatchHistory(mediaId: legacyID, episodeId: original.episodeId) == nil)
        #expect(fixture.app.activePlayerSession == nil)
    }

    @Test
    func titleRefreshDuringReadyLookupDoesNotInvalidateTheSameCheckpoint() async throws {
        let fixture = try await fixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let selected = try withReadySource(history("pending", media: legacyID, episode: encodedEpisode, progress: 85),
            fileName: fixture.remote.fileName)
        let stored = try await fixture.db.saveWatchHistory(selected)
        var updated = stored
        updated.title = "Updated display title"
        let replacement = updated
        let db = fixture.db
        await fixture.provider.setBeforeReply { try await db.saveWatchHistory(replacement) }

        let request = try #require(try await fixture.app.resolveContinueWatchingSession(history: stored, preview: preview(stored)))
        #expect(request.continueWatchingResume(for: request.stream, episodeID: encodedEpisode) == 85)
        #expect(await fixture.provider.readyRequests == 1)
        #expect(fixture.app.activePlayerSession == nil)
    }

    @Test(arguments: [false, true])
    func unreadDownloadCatalogDoesNotTurnResumeIntoAnOnlineLookup(inPlayer: Bool) async throws {
        let indexer = LocalContinuationIndexer()
        let fixture = try await fixture(indexer: indexer)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let name = fixture.remote.fileName
        let cut = try await fixture.download(id: "exact-cut", media: legacyID, episode: encodedEpisode,
            number: 3, name: name)
        let proposed = try withReadySource(history("saved-position", media: legacyID, episode: encodedEpisode,
            progress: 73.75), fileName: name)
        let saved = try await fixture.db.saveWatchHistory(proposed)
        let episode = PlayerSessionRequest.NextEpisodeCandidate(episodeId: encodedEpisode,
            seasonNumber: 2, episodeNumber: 3, title: "Late Arrival")
        try await fixture.db.writeInTransaction { db in
            try db.execute(sql: "ALTER TABLE download_tasks RENAME TO unavailable_download_tasks")
        }

        await #expect(throws: ContinueWatchingResumeError.downloadLibraryUnavailable) {
            if inPlayer {
                _ = try await fixture.app.continuePlayerEpisode(next: episode, mediaId: legacyID, imdbId: nil,
                    tmdbId: 5511, title: saved.title, resumeHistory: saved)
            } else {
                _ = try await fixture.app.resolveContinueWatchingSession(history: saved, preview: preview(saved))
            }
        }
        #expect(await fixture.provider.readyRequests == 0)
        #expect(await indexer.indexReads.isEmpty)
        #expect(await indexer.titleReads.isEmpty)
        #expect(try await fixture.db.fetchWatchHistory(mediaId: legacyID, episodeId: encodedEpisode) == saved)
        #expect(fixture.app.activePlayerSession == nil && FileManager.default.fileExists(atPath: cut.path))

        try await fixture.db.writeInTransaction { db in
            try db.execute(sql: "ALTER TABLE unavailable_download_tasks RENAME TO download_tasks")
        }
        if inPlayer {
            let stream = try await fixture.app.continuePlayerEpisode(next: episode, mediaId: legacyID, imdbId: nil,
                tmdbId: 5511, title: saved.title, resumeHistory: saved)
            #expect(stream.streamURL == cut)
        } else {
            let retry = try #require(try await fixture.app.resolveContinueWatchingSession(history: saved, preview: preview(saved)))
            #expect(retry.stream.streamURL == cut)
            #expect(retry.continueWatchingResume(for: retry.stream, episodeID: encodedEpisode) == 73.75)
        }
        #expect(await fixture.provider.readyRequests == 0)
    }

    @Test func detailKeepsTheDownloadBadgeAndDoesNotSearchWhileTheCatalogIsUnreadable() async throws {
        let indexer = LocalContinuationIndexer()
        let fixture = try await fixture(indexer: indexer)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let mediaID = "movie-omdb-tt7654007"
        try await fixture.db.saveMediaItem(MediaItem(id: mediaID, type: .movie, title: "Night Shift"))
        let cut = try await fixture.download(id: "movie-local", media: mediaID, episode: nil, movie: true)
        let saved = try await fixture.db.saveWatchHistory(history("movie-resume", media: mediaID, episode: nil, progress: 43))
        let model = DetailViewModel(appState: fixture.app)
        await model.loadDetail(preview: preview(saved), configuration: .init())
        await model.refreshDownloadedPrimaryCopy()
        #expect(model.hasDownloadedPrimaryCopy && model.primaryPlaybackResumeTime == 43)
        try await fixture.db.writeInTransaction { db in
            try db.execute(sql: "ALTER TABLE download_tasks RENAME TO unavailable_download_tasks")
        }

        await model.refreshDownloadedPrimaryCopy()
        #expect(model.hasDownloadedPrimaryCopy)
        #expect(!(await model.shouldAutoSearchPlaybackSources()))
        guard case .downloadLibraryUnavailable = await model.resolvePrimaryPlaybackSource(isExplicitResume: true) else {
            Issue.record("Resume masked the failed download lookup")
            return
        }
        guard case .downloadLibraryUnavailable = await model.resolvePrimaryPlaybackSource() else {
            Issue.record("Play fell through to another source")
            return
        }
        #expect(!model.isDiscoveringSources && model.primaryPlaybackResumeTime == 43)
        #expect(await indexer.indexReads.isEmpty)
        #expect(await indexer.titleReads.isEmpty)
        try await fixture.db.writeInTransaction { db in
            try db.execute(sql: "ALTER TABLE unavailable_download_tasks RENAME TO download_tasks")
        }
        guard case .downloaded(let retry) = await model.resolvePrimaryPlaybackSource(isExplicitResume: true) else {
            Issue.record("Retry did not resolve the restored download")
            return
        }
        #expect(retry.streamURL == cut && model.primaryPlaybackResumeTime == 43)
        #expect(await fixture.provider.readyRequests == 0)
        #expect(try await fixture.db.fetchWatchHistory(mediaId: mediaID, episodeId: nil) == saved)
    }

    #if os(visionOS)
    @Test(arguments: [false, true])
    func startOverRecoveryAndCancelUseTheExplicitActionAtBothTextSizes(largestText: Bool) throws {
        var invoked = false
        let width: CGFloat = largestText ? 440 : 680
        let panel = VStack(alignment: .leading, spacing: 24) {
            SavedResumePendingControls(isStartingOver: true, onCancel: { invoked = true })
            ResumeReadyLinkRecovery(subject: "Night Shift · S02E03", failure: .missingDownload, isStartingOver: true,
                onRetry: { invoked = true }, onDetails: { invoked = true }, onDismiss: { invoked = true })
        }
        .padding(18)
        .frame(width: width, alignment: .leading)
        .background(.black)
        .environment(\.dynamicTypeSize, largestText ? .accessibility5 : .large)
        .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: panel)
        renderer.scale = 2
        let rendered = try #require(renderer.uiImage)
        #expect(rendered.size.width == width && rendered.size.height > 150)
        #expect(!invoked)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_PROGRESSIVE_OUTPUT"] {
            try #require(rendered.pngData()).write(to: URL(fileURLWithPath: output)
                .appendingPathComponent(largestText ? "start-over-largest.png" : "start-over-standard.png"))
        }
    }

    @Test(arguments: [false, true])
    func unreadDownloadRecoveryRendersWithoutLaunchingAPlayer(largestText: Bool) throws {
        let failure = try #require(ContinueWatchingResumeError.downloadLibraryUnavailable.sourceFailure)
        #expect(!failure.offersEngineSettings)
        var actionCount = 0
        let width: CGFloat = largestText ? 440 : 640
        let panel = ResumeReadyLinkRecovery(subject: "Night Shift · S02E03", failure: failure,
            onRetry: { actionCount += 1 }, onDetails: { actionCount += 1 }, onDismiss: { actionCount += 1 })
            .padding(12)
            .frame(width: width)
            .background(.black)
            .environment(\.dynamicTypeSize, largestText ? .accessibility5 : .large)
            .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: panel)
        renderer.scale = 2
        let rendered = try #require(renderer.uiImage)
        #expect(rendered.size.width == width && rendered.size.height > 100)
        #expect(actionCount == 0)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_PROGRESSIVE_OUTPUT"] {
            let name = largestText ? "resume-library-error-largest.png" : "resume-library-error-standard.png"
            try #require(rendered.pngData()).write(to: URL(fileURLWithPath: output).appendingPathComponent(name))
        }
    }
    #endif

    @Test(arguments: [false, true])
    func refusedReadyLinkKeepsTheExactCheckpointAndCanRetry(replaceCheckpoint: Bool) async throws {
        let indexer = LocalContinuationIndexer()
        let fixture = try await fixture(indexer: indexer)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let target = try withReadySource(history("refused", media: legacyID, episode: encodedEpisode, progress: 535),
                                        fileName: fixture.remote.fileName)
        let stored = try await fixture.db.saveWatchHistory(target)
        var replacement = stored
        replacement.progress = 550
        replacement.watchedAt = stored.watchedAt.addingTimeInterval(5)
        let update = replacement
        let database = fixture.db
        await fixture.provider.setBeforeReply {
            if replaceCheckpoint { try await database.saveWatchHistory(update) }
            throw DebridReadyTransferReference.unavailable
        }

        let expected: ContinueWatchingResumeError = replaceCheckpoint ? .checkpointChanged : .savedSourceUnavailable
        await #expect(throws: expected) {
            try await fixture.app.resolveContinueWatchingSession(history: stored, preview: preview(stored))
        }
        let progress = replaceCheckpoint ? 550.0 : 535.0
        let saved = try #require(try await database.fetchWatchHistory(mediaId: legacyID, episodeId: encodedEpisode))
        #expect(saved.progress == progress && saved.recoveryContextJSON == stored.recoveryContextJSON)
        #expect(fixture.app.activePlayerSession == nil)
        #expect(await fixture.provider.readyRequests == 1)
        #expect(await indexer.indexReads.isEmpty)
        #expect(await indexer.titleReads.isEmpty)

        await fixture.provider.setBeforeReply {}
        let retry = try #require(try await fixture.app.resolveContinueWatchingSession(history: saved, preview: preview(saved)))
        #expect(retry.episodeId == encodedEpisode && retry.stream.fileName == fixture.remote.fileName)
        #expect(retry.continueWatchingResume(for: retry.stream, episodeID: encodedEpisode) == progress)
        #expect(await fixture.provider.readyRequests == 2)
    }

    #if os(visionOS)
    @Test(arguments: [false, true])
    func incompatibleSavedCopyResumesInTheWindowWithoutChangingTheSavedEngine(downloaded: Bool) async throws {
        let indexer = LocalContinuationIndexer()
        let fixture = try await fixture(indexer: indexer, remoteFileName: "original-release.avi")
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let streamName = fixture.remote.fileName
        var target = history("resume-engine", media: legacyID, episode: encodedEpisode, progress: 153.25)
        let exactFile: URL?
        if downloaded {
            exactFile = try await fixture.download(id: "exact-avi", media: legacyID, episode: encodedEpisode,
                number: 3, name: streamName)
            let local = try #require(try await fixture.app.resolveDownloadedPlayback(mediaID: legacyID, type: .series,
                episodeID: encodedEpisode, catalogEpisode: nil, savedContext: nil))
            target.downloadedCopyFingerprint = try #require(local.stream.localCheckpointFingerprint)
        } else {
            exactFile = nil
            target = try withReadySource(target, fileName: streamName)
        }
        let saved = try await fixture.db.saveWatchHistory(target)
        let settings = fixture.app.settingsManager
        try await settings.setString(key: SettingsKeys.playerPlaybackMode, value: PlayerPlaybackMode.apple.rawValue)
        _ = try await fixture.download(id: "other-cut", media: legacyID, episode: encodedEpisode,
            number: 3, name: "other-cut.mp4")
        let fallback = try #require(try await fixture.app.resolveContinueWatchingSession(history: saved, preview: preview(saved)))
        #expect(fallback.stream.fileName == streamName)
        #expect(fallback.continueWatchingResume(for: fallback.stream, episodeID: encodedEpisode) == 153.25)
        #expect(try await settings.getString(key: SettingsKeys.playerPlaybackMode) == PlayerPlaybackMode.apple.rawValue)
        #expect(fixture.app.activePlayerSession == nil)
        #expect(try await fixture.db.fetchWatchHistory(mediaId: legacyID, episodeId: encodedEpisode) == saved)

        try await settings.setString(key: SettingsKeys.playerPlaybackMode, value: PlayerPlaybackMode.ksPlayerDirect.rawValue)
        let retry = try #require(try await fixture.app.resolveContinueWatchingSession(history: saved, preview: preview(saved)))
        #expect(retry.stream.fileName == streamName)
        if let exactFile { #expect(retry.stream.streamURL == exactFile) }
        #expect(retry.continueWatchingResume(for: retry.stream, episodeID: encodedEpisode) == 153.25)
        #expect(await fixture.provider.readyRequests == (downloaded ? 0 : 2))
        #expect(await indexer.indexReads.isEmpty)
        #expect(await indexer.titleReads.isEmpty)
    }
    #endif

    @Test func losingTheOriginalDownloadKeepsResumeOnTheSavedCopy() async throws {
        let indexer = LocalContinuationIndexer()
        let fixture = try await fixture(indexer: indexer)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let file = try await fixture.download(id: "lost", media: legacyID, episode: encodedEpisode, number: 3)
        let local = try #require(try await fixture.app.resolveDownloadedPlayback(mediaID: legacyID, type: .series,
            episodeID: encodedEpisode, catalogEpisode: nil, savedContext: nil))
        var target = history("missing-exact-copy", media: legacyID, episode: encodedEpisode, progress: 73.75)
        target.downloadedCopyFingerprint = try #require(local.stream.localCheckpointFingerprint)
        let saved = try await fixture.db.saveWatchHistory(target)
        let bytes = try Data(contentsOf: file)
        try FileManager.default.removeItem(at: file)
        let other = try await fixture.download(id: "other-edition", media: legacyID, episode: encodedEpisode, number: 3)

        await #expect(throws: ContinueWatchingResumeError.savedDownloadUnavailable) {
            try await fixture.app.resolveContinueWatchingSession(history: saved, preview: preview(saved))
        }
        #expect(FileManager.default.fileExists(atPath: other.path))
        #expect(try await fixture.db.fetchWatchHistory(mediaId: legacyID, episodeId: encodedEpisode) == saved)
        #expect(ContinueWatchingResumeError.savedDownloadUnavailable.sourceFailure?.offersEngineSettings == false)

        try bytes.write(to: file)
        let retry = try #require(try await fixture.app.resolveContinueWatchingSession(history: saved, preview: preview(saved)))
        #expect(retry.stream.streamURL == file)
        #expect(retry.continueWatchingResume(for: retry.stream, episodeID: encodedEpisode) == 73.75)
        #expect(await fixture.provider.readyRequests == 0)
        #expect(await indexer.indexReads.isEmpty)
        #expect(fixture.app.activePlayerSession == nil)
    }

    @Test(arguments: [false, true])
    func heldReadyLinkReturnsBeforeTheProviderAndNeverLosesTheCheckpoint(replaceCheckpoint: Bool) async throws {
        let fixture = try await fixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let episode = encodedEpisode
        let target = try withReadySource(history("held", media: legacyID, episode: episode, progress: 535),
            fileName: fixture.remote.fileName)
        let saved = try await fixture.db.saveWatchHistory(target)
        let hold = HeldHistoryReadyReply()
        await fixture.provider.setBeforeReply { await hold.waitForRelease() }

        var result: Result<PlayerSessionRequest?, Error>?
        let pending = Task {
            do {
                result = .success(try await fixture.app.resolveContinueWatchingSession(history: saved, preview: preview(saved)))
            } catch {
                result = .failure(error)
            }
        }
        let mutationTime = ContinuousClock.now + .seconds(2)
        while !(await hold.received) && ContinuousClock.now < mutationTime {
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(await hold.received)
        let expectedPosition = replaceCheckpoint ? 550.0 : 535.0
        if replaceCheckpoint {
            var changed = saved
            changed.progress = expectedPosition
            changed.watchedAt = saved.watchedAt.addingTimeInterval(5)
            try await fixture.db.saveWatchHistory(changed)
        }
        let stopWaiting = ContinuousClock.now + .seconds(5)
        while result == nil && ContinuousClock.now < stopWaiting {
            try? await Task.sleep(for: .milliseconds(20))
        }
        let completedBeforeReply = result != nil
        await hold.release()
        await pending.value
        #expect(completedBeforeReply)
        guard let result else { Issue.record("Resume never completed"); return }
        if case let .failure(error as ContinueWatchingResumeError) = result {
            if replaceCheckpoint {
                #expect(error == .checkpointChanged)
            } else {
                #expect(error == .readyLinkTimedOut)
            }
        } else {
            Issue.record("Held ready link did not produce a recoverable Resume outcome")
        }
        #expect(await fixture.provider.readyRequests == 1)
        let savedAfter = try await fixture.db.fetchWatchHistory(mediaId: legacyID, episodeId: episode)
        #expect(savedAfter?.progress == expectedPosition)
        #expect(savedAfter?.recoveryContextJSON == saved.recoveryContextJSON)
        #expect(fixture.app.activePlayerSession == nil)

        // A Retry after the retired link can still open the exact saved edition.
        await fixture.provider.setBeforeReply {}
        let retry = try #require(try await fixture.app.resolveContinueWatchingSession(history: saved, preview: preview(saved)))
        #expect(retry.episodeId == episode && retry.stream.fileName == fixture.remote.fileName)
        #expect(retry.continueWatchingResume(for: retry.stream, episodeID: episode) == expectedPosition)
        #expect(await fixture.provider.readyRequests == 2)
    }

    @Test
    func cancellingResumeReturnsWithoutWaitingForProviderAndDoesNotChangeHistory() async throws {
        let fixture = try await fixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let target = try withReadySource(history("navigate-away", media: legacyID, episode: encodedEpisode, progress: 535),
            fileName: fixture.remote.fileName)
        let saved = try await fixture.db.saveWatchHistory(target)
        let hold = HeldHistoryReadyReply()
        await fixture.provider.setBeforeReply { await hold.waitForRelease() }
        var cancelled: Bool?
        let pending = Task {
            do {
                _ = try await fixture.app.resolveContinueWatchingSession(history: saved, preview: preview(saved))
                cancelled = false
            } catch {
                cancelled = error is CancellationError
            }
        }
        let readyDeadline = ContinuousClock.now + .seconds(2)
        while !(await hold.received) && ContinuousClock.now < readyDeadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(await hold.received)
        pending.cancel()
        let cancelDeadline = ContinuousClock.now + .seconds(1)
        while cancelled == nil && ContinuousClock.now < cancelDeadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(cancelled == true)
        await hold.release()
        await pending.value
        #expect(await fixture.provider.readyRequests == 1)
        let stored = try await fixture.db.fetchWatchHistory(mediaId: saved.mediaId, episodeId: saved.episodeId)
        #expect(stored?.progress == saved.progress)
        #expect(stored?.recoveryContextJSON == saved.recoveryContextJSON)
        #expect(fixture.app.activePlayerSession == nil)
    }

    @Test
    func movieResumeDoesNotTakeANewerEpisodeCheckpoint() async throws {
        let fixture = try await fixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let movie = history("movie", media: "movie-tmdb-5511", episode: nil, progress: 31)
        var foreign = history("episode", media: movie.mediaId, episode: "s2e3", progress: 200)
        foreign.watchedAt = movie.watchedAt.addingTimeInterval(10)
        try await fixture.db.saveWatchHistory(movie)
        try await fixture.db.saveWatchHistory(foreign)
        let latest = try await PlaybackResumeCheckpointLookup.history(in: fixture.db, mediaID: movie.mediaId,
            episodeID: nil, catalogEpisode: nil)
        #expect(latest?.id == movie.id)
        #expect(WatchProgressResumePolicy.resumeTime(for: latest) == 31)
    }

    private func withReadySource(_ saved: WatchHistory, fileName: String) throws -> WatchHistory {
        let context = try #require(StreamRecoveryContext(infoHash: String(repeating: "1", count: 40),
            preferredService: .realDebrid, seasonNumber: 2, episodeNumber: 3, mediaID: legacyID, mediaType: .series,
            torrentId: "held-transfer", resolvedDebridService: DebridServiceType.realDebrid.rawValue,
            resolvedFileName: fileName, resolvedFileSizeBytes: 8))
        var history = saved
        history.recoveryContextJSON = String(decoding: try JSONEncoder().encode(context), as: UTF8.self)
        return history
    }

    @Test
    func openAnotherSeasonUsesItsExactLocalCopyBeforeSearchingAndHonorsTheResumeRelease() async throws {
        let indexer = LocalContinuationIndexer()
        let fixture = try await fixture(indexer: indexer)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        try await fixture.db.saveMediaItem(MediaItem(id: seriesID, type: .series, title: "Night Shift", tmdbId: 5511))
        let episode = Episode(id: catalogEpisode, mediaId: seriesID, seasonNumber: 2, episodeNumber: 3)
        let next = PlayerSessionRequest.NextEpisodeCandidate(episode: episode)
        _ = try await fixture.download(id: "previous-season", media: legacyID, episode: "s1e3", season: 1, number: 3)
        let expected = try await fixture.download(id: "chosen", media: legacyID, episode: encodedEpisode,
            number: 3, name: fixture.remote.fileName)
        let play = try await fixture.app.continuePlayerEpisode(next: next, mediaId: seriesID, imdbId: nil,
            tmdbId: 5511, title: "Night Shift")
        #expect(play.streamURL.standardizedFileURL == expected.standardizedFileURL)
        #expect(await indexer.indexReads.isEmpty)
        #expect(await indexer.titleReads.isEmpty)

        _ = try await fixture.download(id: "other-release", media: seriesID, episode: catalogEpisode, number: 3)
        _ = try await fixture.download(id: "wrong-size", media: seriesID, episode: catalogEpisode,
            number: 3, name: fixture.remote.fileName, size: 7)
        let context = try #require(StreamRecoveryContext(infoHash: String(repeating: "1", count: 40),
            preferredService: .realDebrid, seasonNumber: 2, episodeNumber: 3, mediaID: legacyID, mediaType: .series,
            resolvedFileName: fixture.remote.fileName, resolvedFileSizeBytes: fixture.remote.sizeBytes))
        var saved = history("current", media: legacyID, episode: encodedEpisode, progress: 157.75)
        saved.recoveryContextJSON = String(decoding: try JSONEncoder().encode(context), as: UTF8.self)
        try await fixture.db.saveWatchHistory(saved)
        let states = try await fixture.db.fetchEpisodePlaybackStates(mediaId: seriesID, episodeIDs: [episode.id],
            catalogEpisodes: [episode])
        let resume = try await fixture.app.continuePlayerEpisode(next: next, mediaId: seriesID, imdbId: nil,
            tmdbId: 5511, title: "Night Shift", resumeHistory: try #require(states[episode.id]))
        #expect(resume.streamURL.standardizedFileURL == expected.standardizedFileURL)
        #expect(WatchProgressResumePolicy.resumeTime(for: states[episode.id]) == 157.75)
        #expect(await indexer.indexReads.isEmpty)
        #expect(await indexer.titleReads.isEmpty)

        try FileManager.default.removeItem(at: expected)
        await #expect(throws: PlayerEpisodeContinuationError.savedResumeSourceUnavailable) {
            try await fixture.app.continuePlayerEpisode(next: next, mediaId: seriesID, imdbId: nil,
                tmdbId: 5511, title: "Night Shift", resumeHistory: states[episode.id])
        }
        #expect(await indexer.indexReads.isEmpty)
        #expect(await indexer.titleReads.isEmpty)
        #expect(await fixture.provider.readyRequests == 0)
        #expect(try await fixture.db.fetchDownloadTask(id: "chosen")?.status == .completed)
        #expect(fixture.app.activePlayerSession == nil)
    }

    @Test func inPlayerResumeReopensTheReadySavedCutBeforeSearching() async throws {
        let indexer = LocalContinuationIndexer()
        let fixture = try await fixture(indexer: indexer)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        try await fixture.db.saveMediaItem(MediaItem(id: seriesID, type: .series, title: "Night Shift", tmdbId: 5511))
        let episode = Episode(id: catalogEpisode, mediaId: seriesID, seasonNumber: 2, episodeNumber: 3)
        _ = try await fixture.download(id: "different-cut", media: legacyID, episode: encodedEpisode, number: 3)
        let saved = try withReadySource(history("picker", media: legacyID, episode: encodedEpisode, progress: 157.75),
                                        fileName: fixture.remote.fileName)
        let original = try await fixture.db.saveWatchHistory(saved)
        var updated = original
        updated.title = "Updated display title"
        let replacement = updated
        await fixture.provider.setBeforeReply { try await fixture.db.saveWatchHistory(replacement) }
        let next = PlayerSessionRequest.NextEpisodeCandidate(episode: episode)

        let stream = try await fixture.app.continuePlayerEpisode(next: next, mediaId: seriesID, imdbId: nil,
            tmdbId: 5511, title: "Night Shift", resumeHistory: original)
        #expect(stream.streamURL == fixture.remote.streamURL)
        #expect(stream.recoveryContext?.reuseExistingTransferOnly == true)
        #expect(stream.recoveryContext?.seasonNumber == 2 && stream.recoveryContext?.episodeNumber == 3)
        #expect(await fixture.provider.readyRequests == 1)
        #expect(await indexer.indexReads.isEmpty)
        #expect(await indexer.titleReads.isEmpty)
        #expect(fixture.app.activePlayerSession == nil)
        let confirmed = try await PlaybackResumeCheckpointLookup.history(in: fixture.db, mediaID: seriesID,
            episodeID: episode.id, catalogEpisode: episode)
        #expect(WatchProgressResumePolicy.resumeTime(for: confirmed) == 157.75)
        #expect(confirmed?.title == replacement.title)

        let resume = PlayerEpisodeResumeHandoff(episodeID: episode.id, stream: stream, time: 157.75)
        var otherCopy = stream
        otherCopy.fileName = "different-cut.mp4"
        #expect(resume.position(for: stream, episodeID: episode.id) == 157.75)
        #expect(resume.position(for: otherCopy, episodeID: episode.id) == nil)
        #expect(resume.position(for: stream, episodeID: "s1e3") == nil)
        let oldSession = PlayerSessionRequest(stream: otherCopy, mediaTitle: "Night Shift", mediaId: seriesID,
                                              episodeId: "s1e3")
        fixture.app.activePlayerSession = oldSession
        #expect(fixture.app.retainContinuedPlayerEpisode(sessionID: oldSession.id, episode: next, stream: stream, resume: resume))
        #expect(fixture.app.activePlayerSession?.continueWatchingResume(for: stream, episodeID: episode.id) == 157.75)
        #expect(fixture.app.retainContinuedPlayerEpisode(sessionID: oldSession.id, episode: next, stream: otherCopy))
        #expect(fixture.app.activePlayerSession?.continueWatchingResume(for: otherCopy, episodeID: episode.id) == nil)
        #expect(fixture.app.activePlayerSession?.shouldResumeOnOpen(episodeID: episode.id) == false)
    }

    @Test(arguments: [false, true])
    func inPlayerResumeRequiresTheExactSavedPositionThroughReadyLinkResolution(_ changesBeforeTap: Bool) async throws {
        let indexer = LocalContinuationIndexer()
        let fixture = try await fixture(indexer: indexer)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        try await fixture.db.saveMediaItem(MediaItem(id: seriesID, type: .series, title: "Night Shift", tmdbId: 5511))
        let episode = Episode(id: catalogEpisode, mediaId: seriesID, seasonNumber: 2, episodeNumber: 3)
        let shown = try withReadySource(history("picker", media: legacyID, episode: encodedEpisode, progress: 157.75),
                                        fileName: fixture.remote.fileName)
        let original = try await fixture.db.saveWatchHistory(shown)
        let db = fixture.db
        if changesBeforeTap {
            var changed = original
            changed.progress = 205
            try await db.saveWatchHistory(changed)
        } else {
            await fixture.provider.setBeforeReply {
                let removed = try await db.removeWatchHistorySnapshot(original)
                #expect(removed)
            }
        }

        await #expect(throws: ContinueWatchingResumeError.checkpointChanged) {
            try await fixture.app.continuePlayerEpisode(next: .init(episode: episode), mediaId: seriesID, imdbId: nil,
                tmdbId: 5511, title: "Night Shift", resumeHistory: original)
        }
        #expect(await fixture.provider.readyRequests == (changesBeforeTap ? 0 : 1))
        #expect(await indexer.indexReads.isEmpty)
        #expect(await indexer.titleReads.isEmpty)
        #expect(fixture.app.activePlayerSession == nil)
    }

    @Test(arguments: ["unchanged", "before-tap", "during-search", "restart", "guest", "progress-unavailable"])
    func catalogPlayCannotBorrowANewCheckpointFromAnotherCut(stage: String) async throws {
        var candidate = Fixtures.torrent(hash: "different-cut", title: "Night Shift S02E03 1080p x264.mp4")
        candidate.directStreamURL = "https://8.8.8.8/alternate-cut.mp4"
        let indexer = LocalContinuationIndexer(rows: [candidate])
        let fixture = try await fixture(indexer: indexer)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let db = fixture.db
        try await db.saveMediaItem(MediaItem(id: seriesID, type: .series, title: "Night Shift", tmdbId: 5511))
        let episode = Episode(id: catalogEpisode, mediaId: seriesID, seasonNumber: 2, episodeNumber: 3)
        let next = PlayerSessionRequest.NextEpisodeCandidate(episode: episode)
        let saved = try withReadySource(history("catalog-play", media: legacyID, episode: encodedEpisode, progress: 157.75),
                                        fileName: fixture.remote.fileName)
        let mediaID = seriesID
        var seasonReads = 0
        let model = PlayerEpisodeBrowserModel(preferredSeason: 2, makeCatalog: {
            PlayerEpisodeCatalog(episodes: { _ in
                seasonReads += 1
                guard seasonReads == 1 else { throw URLError(.notConnectedToInternet) }
                return [episode]
            }, seasons: { [Season(id: 2, seasonNumber: 2, name: "Season 2", episodeCount: 3)] })
        }, loadHistory: { episodes in
            if stage == "progress-unavailable" { throw URLError(.cannotOpenFile) }
            return try await db.fetchEpisodePlaybackStates(mediaId: mediaID, episodeIDs: episodes.map(\.id),
                catalogEpisodes: episodes)
        })
        await model.load()
        if stage == "progress-unavailable" {
            #expect(model.historyAvailability == .unavailable)
            #expect(!model.canChooseCatalogEpisode(episode))
            try #require(model.canChooseCatalogEpisode(episode, choice: .startOver))
        } else {
            try #require(model.canChooseCatalogEpisode(episode))
        }
        let shown = model.watchStates[episode.id]
        #expect(shown == nil)
        #expect(PlayerEpisodeBrowserModel.primaryAction(shown) == "Play")
        if ["before-tap", "restart", "guest", "progress-unavailable"].contains(stage) {
            try await db.saveWatchHistory(saved)
        } else if stage == "during-search" {
            await indexer.setBeforeReply { try await db.saveWatchHistory(saved) }
        }
        let current = PlayerSessionRequest(stream: fixture.remote, mediaTitle: "Night Shift", mediaId: mediaID,
                                           episodeId: "s2e2")
        fixture.app.activePlayerSession = current
        if stage == "guest" {
            try await fixture.app.settingsManager.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        }
        func open(_ shown: WatchHistory?, choice: PlayerResumeChoice) async throws -> (StreamInfo, PlayerEpisodeResumeHandoff?) {
            try await fixture.app.resolveCatalogPlayerEpisode(next: next, mediaId: mediaID, imdbId: nil, tmdbId: 5511,
                title: "Night Shift", shownHistory: shown, choice: choice, scope: .standard, presentation: .windowed)
        }
        if ["unchanged", "restart", "guest", "progress-unavailable"].contains(stage) {
            let explicitStart = stage == "restart" || stage == "progress-unavailable"
            let (stream, handoff) = try await open(shown, choice: explicitStart ? .startOver : .resume)
            #expect(stream.streamURL.absoluteString == candidate.directStreamURL)
            #expect(handoff == nil)
            #expect(await fixture.provider.readyRequests == 0)
        } else {
            await #expect(throws: ContinueWatchingResumeError.checkpointChanged) {
                try await open(shown, choice: .resume)
            }
            #expect(await indexer.indexReads == (stage == "before-tap" ? [] : ["2:3"]))
            #expect(await fixture.provider.readyRequests == 0)
            await model.refreshHistory()
            try #require(model.canChooseCatalogEpisode(episode))
            #expect(model.selectedSeason == 2 && model.episodes == [episode] && seasonReads == 1)
            let refreshed = try #require(model.watchStates[episode.id])
            #expect(PlayerEpisodeBrowserModel.primaryAction(refreshed) == "Resume")
            let (stream, handoff) = try await open(refreshed, choice: .resume)
            #expect(stream.streamURL == fixture.remote.streamURL)
            #expect(stream.streamURL.absoluteString != candidate.directStreamURL)
            #expect(handoff?.position(for: stream, episodeID: episode.id) == 157.75)
            #expect(await fixture.provider.readyRequests == 1)
        }
        #expect(fixture.app.activePlayerSession?.id == current.id)
        #expect(fixture.app.activePlayerSession?.episodeId == "s2e2")
        let stored = try await db.fetchWatchHistory(mediaId: legacyID, episodeId: encodedEpisode)
        #expect(stored?.progress == (stage == "unchanged" ? nil : 157.75))
        #expect(seasonReads == 1)
    }

    @Test func unavailableReadyCutCannotFallThroughToAnIndexerOrAnotherCopy() async throws {
        let indexer = LocalContinuationIndexer()
        let fixture = try await fixture(indexer: indexer)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        try await fixture.db.saveMediaItem(MediaItem(id: seriesID, type: .series, title: "Night Shift", tmdbId: 5511))
        let episode = Episode(id: catalogEpisode, mediaId: seriesID, seasonNumber: 2, episodeNumber: 3)
        let otherCopy = try await fixture.download(id: "different-cut", media: legacyID, episode: encodedEpisode, number: 3)
        let shown = try withReadySource(history("picker", media: legacyID, episode: encodedEpisode, progress: 157.75),
                                        fileName: fixture.remote.fileName)
        let original = try await fixture.db.saveWatchHistory(shown)
        await fixture.provider.setBeforeReply { throw DebridReadyTransferReference.unavailable }

        let next = PlayerSessionRequest.NextEpisodeCandidate(episode: episode)
        await #expect(throws: PlayerEpisodeContinuationError.savedResumeSourceUnavailable) {
            try await fixture.app.continuePlayerEpisode(next: next, mediaId: seriesID, imdbId: nil, tmdbId: 5511,
                title: "Night Shift", resumeHistory: original)
        }
        #expect(await fixture.provider.readyRequests == 1)
        let explicitPlay = try await fixture.app.continuePlayerEpisode(next: next, mediaId: seriesID, imdbId: nil,
            tmdbId: 5511, title: "Night Shift")
        #expect(explicitPlay.streamURL.standardizedFileURL == otherCopy.standardizedFileURL)
        #expect(await indexer.indexReads.isEmpty)
        #expect(await indexer.titleReads.isEmpty)
        #expect(try await fixture.db.fetchWatchHistory(mediaId: legacyID, episodeId: encodedEpisode) == original)
        #expect(fixture.app.activePlayerSession == nil)
    }

    @Test func reusedEncodedEpisodeIDCannotBorrowTheSavedCutFromAnotherSeason() async throws {
        let indexer = LocalContinuationIndexer()
        let fixture = try await fixture(indexer: indexer)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let shown = try withReadySource(history("picker", media: legacyID, episode: encodedEpisode, progress: 157.75),
                                        fileName: fixture.remote.fileName)
        let original = try await fixture.db.saveWatchHistory(shown)
        let reused = Episode(id: encodedEpisode, mediaId: legacyID, seasonNumber: 3, episodeNumber: 3)
        await #expect(throws: ContinueWatchingResumeError.checkpointChanged) {
            try await fixture.app.continuePlayerEpisode(next: .init(episode: reused), mediaId: legacyID, imdbId: nil,
                tmdbId: 5511, title: "Night Shift", resumeHistory: original)
        }
        #expect(await fixture.provider.readyRequests == 0)
        #expect(await indexer.indexReads.isEmpty)
        #expect(await indexer.titleReads.isEmpty)
    }

    @Test(arguments: ["conflict", "matching-and-conflict", "legacy", "two-legacy"])
    func queuedResumeDoesNotPreferAConflictingOrAmbiguousDownload(kind: String) async throws {
        let indexer = LocalContinuationIndexer()
        let fixture = try await fixture(indexer: indexer)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        try await fixture.db.saveMediaItem(MediaItem(id: seriesID, type: .series, title: "Night Shift", tmdbId: 5511))
        let episode = Episode(id: encodedEpisode, mediaId: seriesID, seasonNumber: 2, episodeNumber: 3)
        try await fixture.db.saveEpisodes([episode])
        let shown = try withReadySource(history("next-release", media: legacyID, episode: encodedEpisode, progress: 157.75),
                                        fileName: fixture.remote.fileName)
        let saved = try await fixture.db.saveWatchHistory(shown)
        let queuedURL = try await fixture.download(id: "queued", media: seriesID, episode: episode.id, number: 3,
                                                   name: fixture.remote.fileName)
        let matching = try #require(shown.savedPlaybackContext(type: .series,
            mediaIDs: [seriesID, legacyID], cachedEpisode: episode))
        if kind == "conflict" || kind == "matching-and-conflict" {
            var copy = try #require(try await fixture.db.fetchDownloadTask(id: "queued"))
            var otherRelease = matching
            otherRelease.infoHash = String(repeating: "2", count: 40)
            copy.recoveryContext = otherRelease
            try await fixture.db.saveDownloadTask(copy)
        }
        var expectedURL = kind == "legacy" ? queuedURL : fixture.remote.streamURL
        if kind == "matching-and-conflict" || kind == "two-legacy" {
            let alternate = try await fixture.download(id: "alternate", media: seriesID, episode: episode.id,
                number: 3, name: fixture.remote.fileName)
            if kind == "matching-and-conflict" {
                var copy = try #require(try await fixture.db.fetchDownloadTask(id: "alternate"))
                copy.recoveryContext = matching
                try await fixture.db.saveDownloadTask(copy)
                expectedURL = alternate
            }
        }
        let queued = try #require(try await fixture.db.fetchDownloadTask(id: "queued"))
        let offered = try #require(PlayerSavedEpisode(download: queued))
        var next = PlayerSessionRequest.NextEpisodeCandidate(episode: episode)
        next.savedFile = .init(offered)
        let current = PlayerSessionRequest(stream: fixture.remote,
            mediaTitle: "Night Shift", mediaId: seriesID, episodeId: "s2e2")
        fixture.app.activePlayerSession = current

        let (stream, resume) = try await fixture.app.continueQueuedPlayerEpisode(next: next, mediaId: seriesID,
            imdbId: nil, tmdbId: 5511, title: "Night Shift", scope: .standard)
        #expect(stream.streamURL == expectedURL)
        #expect(resume?.position(for: stream, episodeID: episode.id) == 157.75)
        #expect(resume?.position(for: stream, episodeID: current.episodeId) == nil)
        #expect(try await fixture.db.fetchWatchHistory(mediaId: legacyID, episodeId: encodedEpisode) == saved)
        #expect(fixture.app.activePlayerSession?.id == current.id)
        #expect(await fixture.provider.readyRequests == (expectedURL.isFileURL ? 0 : 1))
        #expect(await indexer.indexReads.isEmpty)
        #expect(await indexer.titleReads.isEmpty)
    }

    @Test func playNextResumesTheExactSavedDownloadInsteadOfAnotherCut() async throws {
        let indexer = LocalContinuationIndexer()
        let fixture = try await fixture(indexer: indexer)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        try await fixture.db.saveMediaItem(MediaItem(id: seriesID, type: .series, title: "Night Shift", tmdbId: 5511))
        let episode = Episode(id: catalogEpisode, mediaId: seriesID, seasonNumber: 2, episodeNumber: 3)
        try await fixture.db.saveEpisodes([episode])
        let originalFile = try await fixture.download(id: "original-cut", media: seriesID, episode: catalogEpisode, number: 3)
        let offeredFile = try await fixture.download(id: "other-cut", media: seriesID, episode: catalogEpisode, number: 3)
        let files = try await fixture.app.playerSavedEpisodes(mediaID: seriesID, includesProgress: false).seasons.flatMap(\.files)
        let savedCut = try #require(files.first(where: { $0.id == "original-cut" }))
        let otherCut = try #require(files.first(where: { $0.id == "other-cut" }))
        var otherSeason = history("season-one", media: legacyID, episode: "series-tmdb-5511-s1e3", progress: 205)
        otherSeason.watchedAt = Date(timeIntervalSince1970: 2_000)
        try await fixture.db.saveWatchHistory(otherSeason)
        var saved = history("next-s2e3", media: legacyID, episode: encodedEpisode, progress: 157.75)
        saved.downloadedCopyFingerprint = savedCut.downloadedCopyFingerprint
        let snapshot = try await fixture.db.saveWatchHistory(saved)
        var next = PlayerSessionRequest.NextEpisodeCandidate(episode: episode)
        next.savedFile = .init(otherCut)

        let (stream, resume) = try await fixture.app.continueQueuedPlayerEpisode(next: next, mediaId: seriesID, imdbId: nil,
            tmdbId: 5511, title: "Night Shift", scope: .downloadsOnly)
        #expect(stream.streamURL.standardizedFileURL == originalFile.standardizedFileURL)
        #expect(stream.streamURL.standardizedFileURL != offeredFile.standardizedFileURL)
        #expect(resume?.position(for: stream, episodeID: episode.id) == 157.75)
        #expect(resume?.position(for: stream, episodeID: "series-tmdb-5511-s1e3") == nil)
        var active = PlayerSessionRequest(stream: stream, mediaTitle: "Night Shift", mediaId: seriesID, episodeId: "s2e2")
        active.playbackScope = .downloadsOnly
        fixture.app.activePlayerSession = active
        #expect(fixture.app.retainContinuedPlayerEpisode(sessionID: active.id, episode: next, stream: stream, resume: resume))
        #expect(fixture.app.activePlayerSession?.downloadedStart(for: stream, episodeID: episode.id) == .resume(157.75))
        #expect(fixture.app.activePlayerSession?.downloadedStart(for: stream, episodeID: "s2e2") == nil)

        try FileManager.default.removeItem(at: originalFile)
        do {
            _ = try await fixture.app.continueQueuedPlayerEpisode(next: next, mediaId: seriesID, imdbId: nil,
                tmdbId: 5511, title: "Night Shift", scope: .downloadsOnly)
            Issue.record("Next cannot silently start a different download.")
        } catch PlayerSavedEpisodeError.checkpointCopyUnavailable {
            // The exact saved edition is gone; leave the saved position intact.
        }
        #expect(try await fixture.db.fetchWatchHistory(mediaId: legacyID, episodeId: encodedEpisode) == snapshot)
        #expect(await fixture.provider.readyRequests == 0)
        #expect(await indexer.indexReads.isEmpty)
        #expect(await indexer.titleReads.isEmpty)
    }

    @Test(arguments: [false, true])
    func queuedEpisodeStartsNormallyForCompletedHistoryOrGuestMode(guest: Bool) async throws {
        let fixture = try await fixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        try await fixture.db.saveMediaItem(MediaItem(id: seriesID, type: .series, title: "Night Shift", tmdbId: 5511))
        let episode = Episode(id: catalogEpisode, mediaId: seriesID, seasonNumber: 2, episodeNumber: 3)
        try await fixture.db.saveEpisodes([episode])
        let expected = try await fixture.download(id: "next-local", media: seriesID, episode: catalogEpisode, number: 3)
        var played = history("next-s2e3", media: legacyID, episode: encodedEpisode, progress: 157.75)
        played.isCompleted = !guest
        let saved = try await fixture.db.saveWatchHistory(played)
        try await fixture.app.settingsManager.setBool(key: SettingsKeys.guestModeEnabled, value: guest)

        let (stream, resume) = try await fixture.app.continueQueuedPlayerEpisode(next: .init(episode: episode),
            mediaId: seriesID, imdbId: nil, tmdbId: 5511, title: "Night Shift", scope: .downloadsOnly)
        #expect(stream.streamURL.standardizedFileURL == expected.standardizedFileURL)
        #expect(resume == nil)
        #expect(await fixture.provider.readyRequests == 0)
        #expect(try await fixture.db.fetchWatchHistory(mediaId: legacyID, episodeId: encodedEpisode) == saved)
    }

    @Test func queuedEpisodeRejectsChangedCheckpointWhileExactReadyLinkIsResolving() async throws {
        let indexer = LocalContinuationIndexer()
        let fixture = try await fixture(indexer: indexer)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        try await fixture.db.saveMediaItem(MediaItem(id: seriesID, type: .series, title: "Night Shift", tmdbId: 5511))
        let episode = Episode(id: catalogEpisode, mediaId: seriesID, seasonNumber: 2, episodeNumber: 3)
        let shown = try withReadySource(history("next-s2e3", media: legacyID, episode: encodedEpisode, progress: 157.75),
                                        fileName: fixture.remote.fileName)
        let original = try await fixture.db.saveWatchHistory(shown)
        var replacement = original
        replacement.progress = 200
        let latest = replacement
        await fixture.provider.setBeforeReply { try await fixture.db.saveWatchHistory(latest) }
        await #expect(throws: ContinueWatchingResumeError.checkpointChanged) {
            try await fixture.app.continueQueuedPlayerEpisode(next: .init(episode: episode), mediaId: seriesID,
                imdbId: nil, tmdbId: 5511, title: "Night Shift", scope: .standard)
        }
        #expect(await fixture.provider.readyRequests == 1)
        #expect(await indexer.indexReads.isEmpty)
        #expect(await indexer.titleReads.isEmpty)
        #expect(fixture.app.activePlayerSession == nil)
        #expect(try await fixture.db.fetchWatchHistory(mediaId: legacyID, episodeId: encodedEpisode)?.progress == 200)
    }

    private func history(_ id: String, media: String, episode: String?, progress: Double) -> WatchHistory {
        WatchHistory(id: id, mediaId: media, episodeId: episode, title: "Night Shift",
                     progress: progress, duration: 2_500, watchedAt: Date(timeIntervalSince1970: 1_000), isCompleted: false)
    }

    private func preview(_ record: WatchHistory) -> MediaPreview {
        MediaPreview(id: record.mediaId, type: record.episodeId == nil ? .movie : .series, title: record.title,
                     year: nil, posterPath: nil, backdropPath: nil, imdbRating: nil, tmdbId: 5511, episodeId: record.episodeId)
    }

    private func fixture(indexer: LocalContinuationIndexer? = nil,
                         remoteFileName: String = "original-release.mp4") async throws -> LocalResumeFixture {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("local-resume-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let remote = StreamInfo(streamURL: URL(string: "https://cdn.example.com/saved.mp4")!,
            quality: .hd1080p, codec: .h264, audio: .aac, source: .unknown, hdr: .sdr,
            fileName: remoteFileName, sizeBytes: 8, debridService: DebridServiceType.realDebrid.rawValue)
        let provider = LocalResumeReadyProvider(stream: remote)
        let secretStore = TestSecretStore()
        let key = SecretKey.debridToken(service: .realDebrid, configId: "local-resume")
        try await secretStore.setSecret("fixture-secret", for: key)
        try await db.saveDebridConfig(DebridConfig(id: "local-resume", serviceType: .realDebrid,
            apiTokenRef: SecretReference.encode(key: key), isActive: true, priority: 0, createdAt: Date(), updatedAt: Date()))
        let debrid = DebridManager(database: db, secretStore: secretStore, serviceFactory: { _, _ in provider })
        let download = DownloadManager(database: db, downloadsDirectory: directory, resumePersistedDownloadsOnInit: false)
        let indexers = indexer.map {
            IndexerManager(database: db, secretStore: secretStore, indexers: [$0], hasInitialized: true)
        }
        let app = AppState(database: db, secretStore: secretStore, debridManager: debrid,
            indexerManager: indexers, downloadManager: download)
        return LocalResumeFixture(db: db, app: app, directory: directory, remote: remote, provider: provider)
    }
}

private actor HeldHistoryReadyReply {
    private(set) var received = false
    private var released = false
    private var waiter: CheckedContinuation<Void, Never>?

    func waitForRelease() async {
        received = true
        guard !released else { return }
        await withCheckedContinuation { waiter = $0 }
    }

    func release() {
        released = true
        waiter?.resume()
        waiter = nil
    }
}

private actor LocalContinuationIndexer: TorrentIndexer {
    nonisolated let name = "Episode continuation fixture"
    private(set) var indexReads: [String] = []
    private(set) var titleReads: [String] = []
    let rows: [TorrentResult]
    private var beforeReply: (@Sendable () async throws -> Void)?

    init(rows: [TorrentResult] = []) {
        self.rows = rows
    }

    func setBeforeReply(_ operation: @escaping @Sendable () async throws -> Void) {
        beforeReply = operation
    }

    func search(imdbId: String, type: MediaType, season: Int?, episode: Int?) async throws -> [TorrentResult] {
        indexReads.append("\(season ?? -1):\(episode ?? -1)")
        try await beforeReply?()
        return rows
    }

    func searchByQuery(query: String, type: MediaType) async throws -> [TorrentResult] {
        titleReads.append(query)
        return rows
    }
}

private struct LocalResumeFixture {
    let db: DatabaseManager
    let app: AppState
    let directory: URL
    let remote: StreamInfo
    let provider: LocalResumeReadyProvider

    func download(id: String, media: String, episode: String?, season: Int = 2, number: Int? = nil,
                  name: String? = nil, size: Int64 = 8, movie: Bool = false) async throws -> URL {
        let file = directory.appendingPathComponent("\(id).mp4")
        try Data(repeating: 1, count: Int(size)).write(to: file)
        try await db.saveDownloadTask(DownloadTask(id: id, mediaId: media, episodeId: episode,
            fileName: name ?? file.lastPathComponent, status: .completed, bytesWritten: size, totalBytes: size,
            destinationPath: file.path, mediaTitle: "Night Shift", mediaType: movie ? "movie" : "series",
            seasonNumber: movie ? nil : season, episodeNumber: number, episodeTitle: movie ? nil : "Late Arrival"))
        return file
    }
}

private actor LocalResumeReadyProvider: DebridReadyTransferProviding {
    let serviceType = DebridServiceType.realDebrid
    let stream: StreamInfo
    private(set) var readyRequests = 0
    private var beforeReply: (@Sendable () async throws -> Void)?

    init(stream: StreamInfo) { self.stream = stream }

    func setBeforeReply(_ operation: @escaping @Sendable () async throws -> Void) {
        beforeReply = operation
    }

    func getReadyStream(for reference: DebridReadyTransferReference) async throws -> StreamInfo {
        readyRequests += 1
        #expect(reference.torrentID == "held-transfer")
        #expect(reference.matches(fileName: stream.fileName, size: stream.sizeBytes))
        try await beforeReply?()
        return stream
    }

    func validateToken() async throws -> Bool { true }
    func getAccountInfo() async throws -> DebridAccountInfo { throw forbidden() }
    func checkCache(hashes: [String]) async throws -> [String: CacheStatus] { throw forbidden() }
    func addMagnet(hash: String) async throws -> String { throw forbidden() }
    func selectFiles(torrentId: String, fileIds: [Int]) async throws { throw forbidden() }
    func getStreamURL(torrentId: String) async throws -> StreamInfo { throw forbidden() }
    func unrestrict(link: String) async throws -> URL { throw forbidden() }

    private func forbidden() -> DebridError {
        Issue.record("Resume unexpectedly tried a provider action other than reading the saved ready transfer.")
        return DebridReadyTransferReference.unavailable
    }
}
