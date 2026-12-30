import Foundation
import GRDB
import Testing
#if os(visionOS) && !VPSTUDIO_DEVICE_SEASON_BASELINE
import SwiftUI
import UIKit
#endif
@testable import VPStudio

@Suite("On This Device download handoff", .serialized)
@MainActor
struct DeviceCatalogPlaybackTests {
    private let movie = MediaItem(id: "movie-imdb-tt9912001", type: .movie, title: "The Last Light",
        year: 2025, overview: "A saved movie synopsis.", tmdbId: 912001)
    private let series = MediaItem(id: "series-tmdb-912001", type: .series, title: "The Last Light", tmdbId: 912001)

    @Test func offlineSeasonSearchKeepsTheRequestedFilesAndTheirOwnPositionAboveOtherSeasons() async throws {
        let fixture = try await setup()
        defer { fixture.remove() }
        _ = try await fixture.add("other-season", mediaID: series.id, type: .series, episodeID: "s1e1")
        let requested = try await fixture.add("season-two", mediaID: series.id, type: .series, episodeID: "s2e1")
        _ = try await fixture.add("next-season", mediaID: series.id, type: .series, episodeID: "s3e1")
        _ = try await fixture.add("unproved", mediaID: series.id, type: .series, episodeID: "opaque",
                                  season: 2, episode: 9, name: "The.Last.Light.S02E09.mp4")
        let next = Episode(id: "s3e1", mediaId: series.id, seasonNumber: 3, episodeNumber: 1, title: "New Year")
        try await fixture.db.saveEpisodes([next])
        func bookmark(_ episode: String, time: Double, date: Double, finished: Bool = false) -> WatchHistory {
            .init(id: "history-\(episode)", mediaId: series.id, episodeId: episode, title: series.title,
                  progress: time, duration: 120, watchedAt: Date(timeIntervalSince1970: date), isCompleted: finished)
        }
        try await fixture.db.saveWatchHistory(bookmark("s2e1", time: 31.375, date: 100))
        try await fixture.db.saveWatchHistory(bookmark("s1e1", time: 68, date: 200))
        try await fixture.db.saveWatchHistory(bookmark("s2e2", time: 120, date: 300, finished: true),
                                               nextEpisode: .init(episode: next))
        let search = DeviceCatalogSearch(database: fixture.db)
        let query = DeviceCatalogQuery(text: "The Last Light · Season 2", type: nil)
        let page = try await search.search(query)
        try #require(page.titles.map(\.id) == [series.id])
        let title = try #require(page.titles.first)
        let wholeSeries = try await fixture.app.deviceCatalogDownloads(for: title)
        #expect(wholeSeries.resume?.task.id == "other-season")
        #expect(wholeSeries.next?.episode == next)
        #if VPSTUDIO_DEVICE_SEASON_BASELINE
        let library = wholeSeries
        #else
        let library = try await fixture.app.deviceCatalogDownloads(for: title, requestedSeason: query.titleIntent.requestedSeason)
        #endif
        try #require(library.requestedFiles.map(\.id) == ["season-two"])
        #expect(library.otherFiles.map(\.id) == ["other-season", "next-season"])
        #expect(library.resume?.task.id == "season-two" && library.resume?.time == 31.375)
        #expect(library.next == nil && library.requestedChapters.isEmpty)
        let file = try #require(library.requestedFiles.first)
        let saved = try #require(library.resume(for: file))
        let prepared = try await fixture.app.prepareDeviceCatalogPlayback(file, title: title, intent: .checkedResume(saved))
        #expect(prepared.stream.streamURL == requested && prepared.playbackScope == .downloadsOnly)
        #expect(prepared.initialDownloadedStart == .resume(31.375) && prepared.episodeId == "s2e1")
        #expect(fixture.app.activePlayerSession == nil)
        #if !VPSTUDIO_DEVICE_SEASON_BASELINE
        let missing = try await fixture.app.deviceCatalogDownloads(for: title, requestedSeason: 9)
        #expect(missing.requestedFiles.isEmpty && missing.resume == nil && missing.next == nil)
        #expect(missing.otherFiles.map(\.id) == ["other-season", "season-two", "next-season"])
        let matchingNext = try await fixture.app.deviceCatalogDownloads(for: title, requestedSeason: 3)
        #expect(matchingNext.next?.episode == next && matchingNext.resume == nil)
        let exact = try await fixture.app.deviceCatalogDownloads(for: title, requestedEpisode: .init(season: 2, episode: 1),
                                                                 requestedSeason: 3)
        #expect(exact.requestedSeason == nil && exact.requestedFiles.map(\.id) == ["season-two"])
        #expect(try await search.search(.init(text: query.text, type: .movie)).titles.isEmpty)
        #if os(visionOS)
        if let folder = ProcessInfo.processInfo.environment["VPSTUDIO_DEVICE_SEASON_RENDER"] {
            for (name, current) in [("match", library), ("missing", missing)] {
                for (sizeName, size) in [("standard", DynamicTypeSize.large), ("largest", .accessibility5)] {
                    let content = DeviceCatalogDownloadShelf(title: title, library: current, isOpening: false,
                        openDownload: { _, _ in Issue.record("Rendering must not open media") },
                        openNext: { _ in Issue.record("Rendering must not open the next episode") },
                        checkPositions: {}, openDownloads: {})
                        .padding(16)
                        .frame(width: 586)
                        .environment(\.dynamicTypeSize, size)
                        .environment(\.colorScheme, .dark)
                    let image = try #require(ImageRenderer(content: content.background(Color(white: 0.07))).uiImage)
                    #expect(image.size.width == 586 && (120...1200).contains(image.size.height))
                    try #require(image.pngData()).write(to: URL(fileURLWithPath: folder).appending(path: "\(name)-\(sizeName).png"))
                }
            }
        }
        #endif
        #endif
    }

    @Test(arguments: ["mkv", "mp4"])
    func exactEpisodeSearchFindsAProvedChapterWithoutBorrowingItsSiblingPosition(_ container: String) async throws {
        let fixture = try await setup()
        defer { fixture.remove() }
        let source = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/NativeMedia/NativeMediaCombinedEpisodeChapters.\(container)")
        let bytes = try Data(contentsOf: source)
        let name = "The.Last.Light.S02E01E04.H264.\(container)"
        let fileURL = fixture.root.appendingPathComponent(name)
        try bytes.write(to: fileURL)
        let task = DownloadTask(id: "combined", mediaId: series.id, episodeId: "s2e1", fileName: name,
            status: .completed, bytesWritten: Int64(bytes.count), totalBytes: Int64(bytes.count),
            destinationPath: fileURL.path, mediaTitle: series.title, mediaType: "series", seasonNumber: 2, episodeNumber: 1)
        try await fixture.db.saveDownloadTask(task)
        _ = try await fixture.add("unverified", mediaID: series.id, type: .series, episodeID: "s2e1", season: 2, episode: 1,
            name: "The.Last.Light.S02E01E04.Unauthored.H264.mp4")
        let episode = Episode(id: "verified-s2e4", mediaId: series.id, seasonNumber: 2, episodeNumber: 4, title: "The Crossing")
        try await fixture.db.saveEpisodes([episode])
        let fingerprint = try #require(DownloadPlaybackPolicy.fingerprint(for: task))
        let earlier = WatchHistory(id: "earlier-chapter", mediaId: series.id, episodeId: "s2e1", title: series.title,
            progress: 3, duration: 12, downloadedCopyFingerprint: fingerprint, watchedAt: Date(timeIntervalSince1970: 100),
            isCompleted: false, episodeInterval: 0..<6.125)
        try await fixture.db.saveWatchHistory(earlier)
        let query = DeviceCatalogQuery(text: "The Last Light S02E04", type: nil)
        let page = try await DeviceCatalogSearch(database: fixture.db).search(query)
        let title = try #require(page.titles.first)
        let target = try #require(query.titleIntent.episode)
        #expect(title.id == series.id)
        let library = try await fixture.app.deviceCatalogDownloads(for: title, requestedEpisode: target)
        #expect(library.requestedFiles.isEmpty)
        #expect(library.otherFiles.map(\.id) == ["unverified"], "An authored exact chapter must not be buried under other episodes.")
        #if !VPSTUDIO_DEVICE_CATALOG_EXACT_CHAPTERS_BASELINE
        let chapter = try #require(library.requestedChapters.first)
        let interval = 6.125..<12.0
        #expect(library.requestedChapters.map(\.id) == [task.id] && chapter.interval == interval)
        #expect(chapter.file.task.destinationURL == fileURL && chapter.coordinate == target)
        let gap = try await fixture.app.deviceCatalogDownloads(for: title, requestedEpisode: .init(season: 2, episode: 3))
        #expect(gap.requestedChapters.isEmpty)

        let initial = try await fixture.app.prepareDeviceCatalogPlayback(chapter.file, title: title,
            intent: .openChapter(chapter), requestedEpisode: target, historyCommitFence: ResumeHistoryCommitFence())
        #expect(initial.stream.streamURL == fileURL && initial.episodeId == episode.id && initial.playbackScope == .downloadsOnly)
        #expect(initial.initialDownloadedStart == .beginning)
        let proof = try #require(initial.downloadedEpisodeChapter(for: initial.stream, episodeID: episode.id))
        #expect(try proof.position(in: initial.stream, resuming: nil) == interval.lowerBound)
        #expect(initial.downloadedEpisodeChapter(for: initial.stream, episodeID: "s2e1") == nil)

        try await fixture.db.saveWatchHistory(WatchHistory(id: "requested-chapter", mediaId: series.id, episodeId: episode.id,
            title: series.title, progress: 8.375, duration: 12, downloadedCopyFingerprint: fingerprint,
            watchedAt: Date(timeIntervalSince1970: 200), isCompleted: false, episodeInterval: interval), catalogEpisode: episode)
        let fence = ResumeHistoryCommitFence()
        let resume = try await fixture.app.prepareDeviceCatalogPlayback(chapter.file, title: title,
            intent: .openChapter(chapter), requestedEpisode: target, historyCommitFence: fence)
        #expect(resume.initialDownloadedStart == .offerResume(time: 8.375, duration: 12, episodeInterval: interval))
        #expect(fence.isConfirmed)
        await #expect(throws: DeviceCatalogPlaybackError.chapterUnavailable) {
            try await fixture.app.prepareDeviceCatalogPlayback(chapter.file, title: title, intent: .openChapter(chapter),
                requestedEpisode: .init(season: 2, episode: 1))
        }
        try bytes.write(to: fileURL, options: .atomic)
        await #expect(throws: DeviceCatalogPlaybackError.chapterUnavailable) {
            try await fixture.app.prepareDeviceCatalogPlayback(chapter.file, title: title, intent: .openChapter(chapter), requestedEpisode: target)
        }
        #expect(try Data(contentsOf: fileURL) == bytes && fixture.app.activePlayerSession == nil)
        #endif
    }

    @Test func savedTitleKeepsPerCopyResumeAndAnExactOfflineNextAction() async throws {
        let fixture = try await setup()
        defer { fixture.remove() }
        let earlyPath = try await fixture.add("early", mediaID: series.id, type: .series, episodeID: "s1e1")
        _ = try await fixture.add("other-cut", mediaID: series.id, type: .series, episodeID: "s1e1")
        let laterPath = try await fixture.add("late", mediaID: series.id, type: .series, episodeID: "s2e1")
        let nextPath = try await fixture.add("next", mediaID: series.id, type: .series, episodeID: "s3e1")
        let successor = Episode(id: "s3e1", mediaId: series.id, seasonNumber: 3, episodeNumber: 1, title: "Fresh Start")
        try await fixture.db.saveEpisodes([successor])
        let earlyTask = try #require(try await fixture.db.fetchDownloadTask(id: "early"))
        let earlyKey = try #require(DownloadPlaybackPolicy.fingerprint(for: earlyTask))
        func history(_ id: String, episode: String, time: Double, date: Double, finished: Bool = false,
                     fingerprint: String? = nil) -> WatchHistory {
            WatchHistory(id: id, mediaId: series.id, episodeId: episode, title: series.title, progress: time, duration: 120,
                downloadedCopyFingerprint: fingerprint, watchedAt: Date(timeIntervalSince1970: date), isCompleted: finished)
        }
        try await fixture.db.saveWatchHistory(history("earlier", episode: "s1e1", time: 29.25, date: 100, fingerprint: earlyKey))
        try await fixture.db.saveWatchHistory(history("later", episode: "s2e1", time: 53.5, date: 200))
        try await fixture.db.saveWatchHistory(history("finished", episode: "s2e2", time: 120, date: 300, finished: true),
            nextEpisode: .init(episode: successor))
        let library = try await fixture.app.deviceCatalogDownloads(for: series)
        let earlier = try #require(library.files.first(where: { $0.id == "early" }))
        let later = try #require(library.files.first(where: { $0.id == "late" }))
        #expect(library.resume?.task.id == later.id)
        #expect(library.playIntent(for: earlier) == .startOver, "Earlier saved cuts need their own visible Resume and Start Over.")
        #if !VPSTUDIO_DEVICE_CATALOG_CONTINUITY_BASELINE
        let early = try #require(library.resume(for: earlier))
        #expect(early.time == 29.25)
        let alternate = try #require(library.files.first(where: { $0.id == "other-cut" }))
        #expect(library.resume(for: alternate) == nil && library.playIntent(for: alternate) == .play)
        let opened = try await fixture.app.prepareDeviceCatalogPlayback(earlier, title: series, intent: .checkedResume(early),
            historyCommitFence: ResumeHistoryCommitFence())
        #expect(opened.stream.streamURL == earlyPath && opened.initialDownloadedStart == .resume(29.25))
        #expect(library.resume(for: later)?.task.destinationURL == laterPath)
        let next = try #require(library.next)
        #expect(next.episode == successor && next.task.destinationURL == nextPath)
        let nextRequest = try await fixture.app.prepareDeviceCatalogNext(next, title: series,
            historyCommitFence: ResumeHistoryCommitFence(), ownsSelection: { true })
        #expect(nextRequest.stream.streamURL == nextPath && nextRequest.episodeId == successor.id)
        #expect(nextRequest.initialDownloadedStart == .beginning && nextRequest.playbackScope == .downloadsOnly)
        await #expect(throws: DeviceCatalogPlaybackError.nextUnavailable) {
            try await fixture.app.prepareDeviceCatalogNext(next, title: movie, ownsSelection: { true })
        }
        let requested = try await fixture.app.deviceCatalogDownloads(for: series,
            requestedEpisode: EpisodePlaybackCoordinate(season: 1, episode: 1))
        #expect(requested.next == nil && requested.resume?.task.id == earlier.id)
        #expect(requested.resume(for: later)?.time == 53.5)
        try await fixture.db.saveWatchHistory(history("earlier", episode: "s1e1", time: 35, date: 400, fingerprint: earlyKey))
        await #expect(throws: DeviceCatalogPlaybackError.checkpointUnavailable) {
            try await fixture.app.prepareDeviceCatalogPlayback(earlier, title: series, intent: .checkedResume(early))
        }
        try await fixture.db.saveWatchHistory(history("started", episode: successor.id, time: 16, date: 500))
        await #expect(throws: DeviceCatalogPlaybackError.nextUnavailable) {
            try await fixture.app.prepareDeviceCatalogNext(next, title: series, ownsSelection: { true })
        }
        let started = try await fixture.app.deviceCatalogDownloads(for: series)
        #expect(started.next == nil && started.resume?.task.destinationURL == nextPath && started.resume?.time == 16)
        try await fixture.app.settingsManager.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        let guest = try await fixture.app.deviceCatalogDownloads(for: series)
        #expect(guest.files.count == 4 && guest.resume == nil && guest.next == nil && guest.resumesByID.isEmpty)
        await #expect(throws: DeviceCatalogPlaybackError.nextUnavailable) {
            try await fixture.app.prepareDeviceCatalogNext(next, title: series, ownsSelection: { true })
        }
        #expect(fixture.app.activePlayerSession == nil)
        #endif
    }

    @Test func titleOffersOnlyPlayableCopiesFromItsTypedIdentity() async throws {
        let fixture = try await setup()
        defer { fixture.remove() }
        let a = try await fixture.add("edition-2", mediaID: "movie-tmdb-912001", type: .movie)
        let b = try await fixture.add("edition-10", mediaID: movie.id, type: .movie)
        _ = try await fixture.add("wrong-type", mediaID: series.id, type: .series, episodeID: "s1e2")
        _ = try await fixture.add("pending", mediaID: movie.id, type: .movie, status: .downloading)
        let lost = try await fixture.add("lost", mediaID: movie.id, type: .movie)
        try FileManager.default.removeItem(at: lost)
        let changed = try await fixture.add("truncated", mediaID: movie.id, type: .movie)
        try Data([0]).write(to: changed)

        let results = try await DeviceCatalogSearch(database: fixture.db).search(.init(text: "last light", type: .movie))
        let cached = try #require(results.titles.first)
        let library = try await fixture.app.deviceCatalogDownloads(for: cached)
        #expect(library.files.map(\.id) == ["edition-2", "edition-10"])
        #expect(library.files.map(\.task.destinationURL) == [a, b])
        #expect(library.resume == nil)
        let selected = try #require(library.files.last)
        let request = try await fixture.app.prepareDeviceCatalogPlayback(selected, title: cached, intent: .play)
        #expect(request.playbackScope == .downloadsOnly)
        #expect(request.stream.streamURL == b && request.stream.debridService == "local")
        #expect(request.episodeId == nil && request.initialDownloadedStart == .beginning)
        #expect(request.mediaDetails?.overview == movie.overview)
        #expect(fixture.app.activePlayerSession == nil)
        #expect(try await fixture.db.fetchDownloadTasks().count == 6)
    }

    @Test func seriesUsesProvenEpisodesAndOpensItsExactSavedPosition() async throws {
        let fixture = try await setup()
        defer { fixture.remove() }
        let older = try await fixture.add("older", mediaID: series.id, type: .series, episodeID: "s1e2")
        let exact = try await fixture.add("exact", mediaID: series.id, type: .series, episodeID: "tmdb-episode-154",
            season: 2, episode: 2)
        _ = try await fixture.add("wrong-proof", mediaID: series.id, type: .series, episodeID: "tmdb-episode-155",
            season: 2, episode: 3)
        _ = try await fixture.add("no-proof", mediaID: series.id, type: .series, episodeID: "opaque-episode",
            season: 2, episode: 4)
        _ = try await fixture.add("other-film", mediaID: movie.id, type: .movie)
        let seasonTwo = Episode(id: "tmdb-episode-154", mediaId: series.id, seasonNumber: 2, episodeNumber: 2,
            title: "New Season")
        let foreign = Episode(id: "tmdb-episode-155", mediaId: "series-tmdb-999999", seasonNumber: 2, episodeNumber: 3)
        try await fixture.db.saveEpisodes([seasonTwo, foreign])
        let history = try await fixture.db.saveWatchHistory(WatchHistory(id: "test-resume", mediaId: series.id,
            episodeId: seasonTwo.id, title: series.title, progress: 47.625, duration: 120,
            watchedAt: Date(timeIntervalSince1970: 2_000), isCompleted: false), catalogEpisode: seasonTwo)
        _ = try await fixture.db.saveWatchHistory(WatchHistory(id: "older-bookmark", mediaId: series.id,
            episodeId: "s1e2", title: series.title, progress: 20.25, duration: 120,
            watchedAt: Date(timeIntervalSince1970: 1_900), isCompleted: false))

        let library = try await fixture.app.deviceCatalogDownloads(for: series)
        #expect(library.files.map(\.task.destinationURL) == [older, exact])
        #expect(library.files.map { $0.episode?.seasonNumber } == [1, 2])
        #expect(library.resume?.task.id == "exact")
        #expect(library.resume?.episodeTitle == "S02E02 - New Season")
        let earlier = try #require(library.files.first)
        #if !VPSTUDIO_DEVICE_CATALOG_CONTINUITY_BASELINE
        #expect(library.playIntent(for: earlier) == .startOver)
        #expect(library.resume(for: earlier)?.time == 20.25)
        #endif
        let earlierRequest = try await fixture.app.prepareDeviceCatalogPlayback(earlier, title: series, intent: .play)
        #expect(earlierRequest.downloadedStart(for: earlierRequest.stream, episodeID: "s1e2")
            == .offerResume(time: 20.25, duration: 120))

        let file = try #require(library.files.last)
        let request = try await fixture.app.prepareDeviceCatalogPlayback(file, title: series, intent: .resume)
        #expect(request.stream.streamURL == exact)
        #expect(request.episodeId == seasonTwo.id)
        #expect(request.episodeDisplayTitle == seasonTwo.displayTitle)
        #expect(request.pendingNextEpisodeLookup == EpisodePlaybackCoordinate(season: 2, episode: 2))
        #expect(request.downloadedStart(for: request.stream, episodeID: seasonTwo.id) == .resume(47.625))
        #expect(try await fixture.db.fetchEpisodePlaybackStates(mediaId: series.id, episodeIDs: [seasonTwo.id])[seasonTwo.id] == history)
    }

    @Test func anExplicitEpisodeSearchOffersItsOwnResumeBeforeOtherDownloads() async throws {
        let fixture = try await setup()
        defer { fixture.remove() }
        let otherSeason = try await fixture.add("other-season", mediaID: series.id, type: .series, episodeID: "s1e4")
        let exact = try await fixture.add("target", mediaID: series.id, type: .series, episodeID: "tmdb-episode-904",
            season: 2, episode: 4)
        _ = try await fixture.add("newer", mediaID: series.id, type: .series, episodeID: "s2e3")
        _ = try await fixture.add("unverified", mediaID: series.id, type: .series, episodeID: "unverified-episode",
            season: 2, episode: 9)
        let expected = Episode(id: "tmdb-episode-904", mediaId: series.id, seasonNumber: 2, episodeNumber: 4,
            title: "Lanterns")
        try await fixture.db.saveEpisodes([expected])
        for (episodeID, pos, date) in [("s1e4", 68.0, 100.0), (expected.id, 31.375, 200.0), ("s2e3", 54.0, 300.0)] {
            try await fixture.db.saveWatchHistory(WatchHistory(id: "history-\(episodeID)", mediaId: series.id,
                episodeId: episodeID, title: series.title, progress: pos, duration: 120,
                watchedAt: Date(timeIntervalSince1970: date), isCompleted: false))
        }
        let query = DeviceCatalogQuery(text: "The Last Light S02E04", type: nil)
        let page = try await DeviceCatalogSearch(database: fixture.db).search(query)
        let selected = try #require(page.titles.first)
        #expect(page.titles.map(\.id) == [series.id])
        let library = try await fixture.app.deviceCatalogDownloads(for: selected, requestedEpisode: query.titleIntent.episode)
        #expect(library.requestedFiles.map(\.id) == ["target"])
        #expect(library.otherFiles.map(\.task.destinationURL).first == otherSeason)
        #expect(Set(library.otherFiles.map(\.id)) == ["other-season", "newer"])
        #expect(library.resume?.task.id == "target" && library.resume?.time == 31.375)
        let file = try #require(library.requestedFiles.first)
        let request = try await fixture.app.prepareDeviceCatalogPlayback(file, title: selected, intent: .resume)
        #expect(request.episodeId == expected.id && request.stream.streamURL == exact)
        #expect(request.initialDownloadedStart == .resume(31.375))
        #expect(try await fixture.app.deviceCatalogDownloads(for: selected).resume?.task.id == "newer")

        let missing = try await fixture.app.deviceCatalogDownloads(for: selected,
            requestedEpisode: EpisodePlaybackCoordinate(season: 2, episode: 9))
        #expect(missing.requestedFiles.isEmpty && missing.resume == nil)
        #expect(Set(missing.otherFiles.map(\.id)) == ["other-season", "newer", "target"])

        var localized = series
        localized.catalogOriginalTitle = "La dernière lumière"
        try await fixture.db.saveMediaItem(localized)
        let original = DeviceCatalogQuery(text: "La derniere lumiere S02E04", type: nil)
        let alternative = try await DeviceCatalogSearch(database: fixture.db).search(original)
        let sameTitle = try #require(alternative.titles.first)
        #expect(alternative.originalTitleMatchIDs == [series.id] && sameTitle.id == series.id)
        let ownedDownloads = try await fixture.app.deviceCatalogDownloads(for: sameTitle,
                                                                         requestedEpisode: original.titleIntent.episode)
        let sameCut = try #require(ownedDownloads.requestedFiles.first)
        let sameRequest = try await fixture.app.prepareDeviceCatalogPlayback(sameCut, title: sameTitle, intent: .resume)
        #expect(sameRequest.episodeId == expected.id && sameRequest.stream.streamURL == exact)
        #expect(sameRequest.initialDownloadedStart == .resume(31.375) && sameRequest.playbackScope == .downloadsOnly)
    }

    @Test func fileLostOrReplacedAfterBrowsingIsNotOpened() async throws {
        let fixture = try await setup()
        defer { fixture.remove() }
        let original = try await fixture.add("original", mediaID: movie.id, type: .movie)
        let first = try #require(try await fixture.app.deviceCatalogDownloads(for: movie).files.first)
        try FileManager.default.removeItem(at: original)
        await #expect(throws: DeviceCatalogPlaybackError.fileUnavailable) {
            try await fixture.app.prepareDeviceCatalogPlayback(first, title: movie, intent: .play)
        }
        let replacement = try await fixture.add("original", mediaID: movie.id, type: .movie, name: "Different cut.mp4")
        await #expect(throws: DeviceCatalogPlaybackError.fileUnavailable) {
            try await fixture.app.prepareDeviceCatalogPlayback(first, title: movie, intent: .play)
        }
        let refreshed = try #require(try await fixture.app.deviceCatalogDownloads(for: movie).files.first)
        let request = try await fixture.app.prepareDeviceCatalogPlayback(refreshed, title: movie, intent: .play)
        #expect(request.stream.streamURL == replacement)
        #expect(fixture.app.activePlayerSession == nil)
    }

    @Test func explicitBeginningAndResumeStayBoundToTheChosenLocalCopy() async throws {
        let fixture = try await setup()
        defer { fixture.remove() }
        _ = try await fixture.add("preferred-cut", mediaID: movie.id, type: .movie)
        _ = try await fixture.add("alternate-cut", mediaID: movie.id, type: .movie)
        let canonicalID = try #require(IMDbIdentifierPolicy.canonicalMediaID(from: movie.id, type: .movie))
        let context = try #require(StreamRecoveryContext(infoHash: String(repeating: "1", count: 40),
            preferredService: .realDebrid, mediaID: canonicalID, mediaType: .movie,
            resolvedFileName: "preferred-cut.mp4", resolvedFileSizeBytes: Int64(Fixture.payload.count)))
        let expected = try await fixture.db.saveWatchHistory(WatchHistory(id: "known-cut", mediaId: movie.id,
            title: movie.title, progress: 38.75, duration: 120,
            recoveryContextJSON: String(decoding: try JSONEncoder().encode(context), as: UTF8.self),
            watchedAt: Date(timeIntervalSince1970: 2_000), isCompleted: false))
        let library = try await fixture.app.deviceCatalogDownloads(for: movie)
        let preferred = try #require(library.files.first { $0.id == "preferred-cut" })
        let alternate = try #require(library.files.first { $0.id == "alternate-cut" })
        #expect(library.resume?.task.id == preferred.id)
        #expect(library.playIntent(for: preferred) == .startOver)
        let start = try await fixture.app.prepareDeviceCatalogPlayback(preferred, title: movie, intent: library.playIntent(for: preferred))
        let resume = try await fixture.app.prepareDeviceCatalogPlayback(preferred, title: movie, intent: .resume)
        let alternateStart = try await fixture.app.prepareDeviceCatalogPlayback(alternate, title: movie, intent: .play)
        #expect(start.downloadedStart(for: start.stream, episodeID: nil) == .beginning)
        #expect(resume.downloadedStart(for: start.stream, episodeID: nil) == .resume(38.75))
        #expect(alternateStart.downloadedStart(for: alternateStart.stream, episodeID: nil) == .beginning)
        #expect(start.downloadedStart(for: alternateStart.stream, episodeID: nil) == nil)
        #expect(resume.downloadedStart(for: alternateStart.stream, episodeID: nil) == nil)
        #expect(start.downloadedStart(for: start.stream, episodeID: "s2e3") == nil)
        await #expect(throws: DeviceCatalogPlaybackError.checkpointUnavailable) {
            try await fixture.app.prepareDeviceCatalogPlayback(alternate, title: movie, intent: .resume)
        }
        let archive = try JSONEncoder().encode(start)
        let keys = try #require(JSONSerialization.jsonObject(with: archive) as? [String: Any])
        #expect(Set(keys.keys) == ["id"])
        #expect(try JSONDecoder().decode(PlayerSessionRequest.self, from: archive).initialDownloadedStart == nil)
        #expect(try await fixture.db.fetchMoviePlaybackCheckpoint(mediaID: movie.id) == expected)
    }

    @Test func resumeNeverGuessesBetweenMultipleCopiesOrInGuestMode() async throws {
        let fixture = try await setup()
        defer { fixture.remove() }
        _ = try await fixture.add("original", mediaID: movie.id, type: .movie)
        _ = try await fixture.db.saveWatchHistory(WatchHistory(id: "test-resume", mediaId: movie.id, title: movie.title,
            progress: 24.125, duration: 120, watchedAt: Date(), isCompleted: false))
        let single = try await fixture.app.deviceCatalogDownloads(for: movie)
        #expect(single.resume?.time == 24.125)
        let displayed = try #require(single.files.first)
        try await fixture.app.settingsManager.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        let guest = try await fixture.app.deviceCatalogDownloads(for: movie)
        #expect(guest.files.count == 1 && guest.resume == nil)
        await #expect(throws: DeviceCatalogPlaybackError.checkpointUnavailable) {
            try await fixture.app.prepareDeviceCatalogPlayback(displayed, title: movie, intent: .resume)
        }
        try await fixture.app.settingsManager.setBool(key: SettingsKeys.guestModeEnabled, value: false)
        _ = try await fixture.add("alternate", mediaID: movie.id, type: .movie)
        let multiple = try await fixture.app.deviceCatalogDownloads(for: movie)
        #expect(multiple.files.count == 2 && multiple.resume == nil)
        await #expect(throws: DeviceCatalogPlaybackError.checkpointUnavailable) {
            try await fixture.app.prepareDeviceCatalogPlayback(displayed, title: movie, intent: .resume)
        }
        let play = try await fixture.app.prepareDeviceCatalogPlayback(displayed, title: movie, intent: .play)
        #expect(play.downloadedStart(for: play.stream, episodeID: nil) == .beginning)
    }

    #if os(visionOS)
    @Test func fileRemovedAfterEngineAdmissionNeverReachesThePlayer() async throws {
        let fixture = try await setup { root in
            let path = root.appendingPathComponent("original.mp4")
            return .init(beforeFinalResumeCopyRead: {
                do { try FileManager.default.removeItem(at: path) }
                catch { Issue.record(error) }
            })
        }
        defer { fixture.remove() }
        let path = try await fixture.add("original", mediaID: movie.id, type: .movie)
        let file = try #require(try await fixture.app.deviceCatalogDownloads(for: movie).files.first)
        await #expect(throws: DeviceCatalogPlaybackError.fileUnavailable) {
            try await fixture.app.prepareDeviceCatalogPlayback(file, title: movie, intent: .play)
        }
        #expect(!FileManager.default.fileExists(atPath: path.path))
        #expect(fixture.app.activePlayerSession == nil)
        #expect(try await fixture.db.fetchDownloadTask(id: file.id)?.status == .completed)
    }

    @Test func aSavedAVPlayerPreferenceStillOpensAFileItCannotPlayItself() async throws {
        let fixture = try await setup()
        defer { fixture.remove() }
        let path = try await fixture.add("legacy", mediaID: movie.id, type: .movie, name: "Legacy.avi")
        let file = try #require(try await fixture.app.deviceCatalogDownloads(for: movie).files.first)
        let settings = fixture.app.settingsManager
        try await settings.setString(key: SettingsKeys.playerPlaybackMode, value: PlayerPlaybackMode.apple.rawValue)
        let fallback = try await fixture.app.prepareDeviceCatalogPlayback(file, title: movie, intent: .play)
        #expect(fallback.stream.streamURL == path)
        #expect(try await settings.getString(key: SettingsKeys.playerPlaybackMode) == PlayerPlaybackMode.apple.rawValue)
        #expect(fixture.app.activePlayerSession == nil)
        try await settings.setString(key: SettingsKeys.playerPlaybackMode, value: PlayerPlaybackMode.ksPlayerDirect.rawValue)
        let play = try await fixture.app.prepareDeviceCatalogPlayback(file, title: movie, intent: .play)
        #expect(play.stream.streamURL == path)
        #expect(try Data(contentsOf: path) == Fixture.payload)
    }
    #endif

    #if !VPSTUDIO_DEVICE_CATALOG_CONTINUITY_BASELINE
    @Test func aHistoryReadFailureKeepsTheFileAndRequiresAnExplicitRestart() async throws {
        let fixture = try await setup()
        defer { fixture.remove() }
        let path = try await fixture.add("original", mediaID: movie.id, type: .movie)
        try await fixture.db.saveWatchHistory(WatchHistory(id: "prior", mediaId: movie.id,
            title: movie.title, progress: 19, duration: 120, watchedAt: .now, isCompleted: false))
        let before = try await fixture.app.deviceCatalogDownloads(for: movie)
        let file = try #require(before.files.first)
        let resume = try #require(before.resume(for: file))
        try await fixture.db.writeInTransaction {
            try $0.execute(sql: "ALTER TABLE watch_history RENAME TO fixture_unavailable_history")
        }
        let unavailable = try await fixture.app.deviceCatalogDownloads(for: movie)
        #expect(unavailable.files.map(\.id) == [file.id] && unavailable.positionsUnavailable && unavailable.resume == nil)
        #expect(unavailable.playIntent(for: file) == .startOver)
        for intent in [DeviceCatalogPlaybackIntent.play, .checkedResume(resume)] {
            await #expect(throws: DeviceCatalogPlaybackError.positionsUnavailable) {
                try await fixture.app.prepareDeviceCatalogPlayback(file, title: movie, intent: intent)
            }
        }
        let explicit = try await fixture.app.prepareDeviceCatalogPlayback(file, title: movie, intent: .startOver)
        #expect(explicit.stream.streamURL == path && explicit.initialDownloadedStart == .beginning)
        try await fixture.db.writeInTransaction {
            try $0.execute(sql: "ALTER TABLE fixture_unavailable_history RENAME TO watch_history")
        }
        let recovered = try await fixture.app.deviceCatalogDownloads(for: movie)
        #expect(!recovered.positionsUnavailable && recovered.resume(for: file)?.time == 19)
        #expect(fixture.app.activePlayerSession == nil)
    }
    #endif

    @Test func dismissedSelectionCannotOpenARequestAndTheReturnBookmarkIsOneShot() async throws {
        let fixture = try await setup()
        defer { fixture.remove() }
        _ = try await fixture.add("original", mediaID: movie.id, type: .movie)
        let file = try #require(try await fixture.app.deviceCatalogDownloads(for: movie).files.first)
        var checks = 0
        await #expect(throws: CancellationError.self) {
            try await fixture.app.prepareDeviceCatalogPlayback(file, title: movie, intent: .play, ownsSelection: {
                checks += 1
                return checks == 1
            })
        }
        #expect(checks > 1 && fixture.app.activePlayerSession == nil)
        let request = try await fixture.app.prepareDeviceCatalogPlayback(file, title: movie, intent: .play)
        let bookmark = DeviceCatalogPlaybackBookmark(query: .init(text: "last light", type: .movie), title: movie)
        fixture.app.selectedTab = .search
        fixture.app.beginEmbeddedPlayerSession(request, restoringDeviceCatalog: bookmark)
        #expect(fixture.app.consumeDeviceCatalogPlaybackReturn() == nil)
        fixture.app.beginClosingPlayerSession(request.id)
        fixture.app.releaseClosingPlayerSessionIdentity(request.id)
        #expect(fixture.app.consumeDeviceCatalogPlaybackReturn() == nil)
        fixture.app.finishClosingPlayerSession(request.id)
        #expect(fixture.app.consumeDeviceCatalogPlaybackReturn()?.bookmark == bookmark)
        #expect(fixture.app.consumeDeviceCatalogPlaybackReturn() == nil)
    }

    @Test func returningTitleWaitsForItsOwnShortSuccessorCheckpoint() async throws {
        let fixture = try await setup()
        defer { fixture.remove() }
        _ = try await fixture.add("previous", mediaID: series.id, type: .series, episodeID: "s2e3")
        _ = try await fixture.add("successor", mediaID: series.id, type: .series, episodeID: "s2e4")
        _ = try await fixture.add("untouched", mediaID: series.id, type: .series, episodeID: "s2e5")
        let older = WatchHistory(id: "previous-progress", mediaId: series.id, episodeId: "s2e3",
            title: series.title, progress: 39.25, duration: 120,
            watchedAt: Date(timeIntervalSince1970: 1_000), isCompleted: false)
        let next = WatchHistory(id: "successor-progress", mediaId: series.id, episodeId: "s2e4",
            title: series.title, progress: 11.26, duration: 120,
            watchedAt: Date(timeIntervalSince1970: 2_000), isCompleted: false)
        let untouched = WatchHistory(id: "untouched-progress", mediaId: series.id, episodeId: "s2e5",
            title: series.title, progress: 0, duration: 120,
            watchedAt: Date(timeIntervalSince1970: 3_000), isCompleted: false)
        try await fixture.db.saveWatchHistory(older)
        try await fixture.db.saveWatchHistory(untouched)
        let library = try await fixture.app.deviceCatalogDownloads(for: series)
        #expect(library.resume?.task.id == "previous")
        let file = try #require(library.files.first)
        let request = try await fixture.app.prepareDeviceCatalogPlayback(file, title: series, intent: .resume)
        let bookmark = DeviceCatalogPlaybackBookmark(query: .init(text: "last light", type: .series), title: series)
        fixture.app.selectedTab = .search
        fixture.app.beginEmbeddedPlayerSession(request, restoringDeviceCatalog: bookmark)
        fixture.app.beginClosingPlayerSession(request.id)

        let (release, gate) = AsyncStream<Void>.makeStream()
        defer { gate.finish() }
        let checkpoint = fixture.app.playbackCheckpointQueue.enqueue {
            for await _ in release { break }
            do { try await fixture.db.saveWatchHistory(next) } catch { Issue.record(error) }
        }
        fixture.app.attachDeviceCatalogClosingCheckpoint(sessionID: request.id, task: checkpoint)
        fixture.app.attachDeviceCatalogClosingCheckpoint(sessionID: UUID(), task: nil)
        fixture.app.finishClosingPlayerSession(request.id)
        let route = try #require(fixture.app.consumeDeviceCatalogPlaybackReturn())
        #expect(route.sessionID == request.id)
        #expect(route.closingCheckpoint != nil)
        var didRead = false
        let returningRead = Task { @MainActor in
            defer { didRead = true }
            return try await fixture.app.deviceCatalogDownloads(for: series, returning: route)
        }
        // The browser can read an unrelated title before the held write
        // finishes. Only the returned title's shelf should wait.
        let other = try await fixture.app.deviceCatalogDownloads(for: movie, returning: route)
        #expect(other.files.isEmpty)
        #expect(!didRead)
        gate.yield(())
        gate.finish()
        let restored = try await returningRead.value
        #expect(restored.resume?.task.id == "successor")
        #expect(restored.resume?.time == next.progress)
        #expect(restored.files.count == 3)
        #expect(try await fixture.db.fetchEpisodePlaybackStates(mediaId: series.id, episodeIDs: ["s2e3"])["s2e3"]?.progress == older.progress)
        let successor = try #require(restored.files.first { $0.id == "successor" })
        let reopened = try await fixture.app.prepareDeviceCatalogPlayback(successor, title: series, intent: .resume)
        #expect(reopened.episodeId == "s2e4")
        #expect(reopened.initialDownloadedStart == .resume(next.progress))
        #expect(WatchProgressResumePolicy.resumeTime(for: next) == next.progress)
    }

    private func setup(testHooks: (URL) -> AppState.TestHooks = { _ in .init() }) async throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("catalog-downloads-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        try await db.saveMediaItem(movie)
        try await db.saveMediaItem(series)
        let downloads = DownloadManager(database: db, downloadsDirectory: root, resumePersistedDownloadsOnInit: false)
        let app = AppState(database: db, secretStore: TestSecretStore(), downloadManager: downloads, testHooks: testHooks(root))
        return Fixture(db: db, app: app, root: root)
    }

    private struct Fixture {
        // File admission is checked here. These bytes aren't a decoding test.
        static let payload = Data(repeating: 0x4c, count: 32)
        let db: DatabaseManager
        let app: AppState
        let root: URL

        func add(_ id: String, mediaID: String, type: MediaType, episodeID: String? = nil,
                 season: Int? = nil, episode: Int? = nil, status: DownloadStatus = .completed,
                 name: String? = nil) async throws -> URL {
            let file = root.appendingPathComponent(name ?? "\(id).mp4")
            try Self.payload.write(to: file)
            let size = Int64(Self.payload.count)
            try await db.saveDownloadTask(DownloadTask(id: id, mediaId: mediaID, episodeId: episodeID,
                fileName: file.lastPathComponent, status: status, bytesWritten: size, totalBytes: size,
                destinationPath: file.path, mediaTitle: "The Last Light", mediaType: type.rawValue,
                seasonNumber: season, episodeNumber: episode))
            return file
        }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }
}
