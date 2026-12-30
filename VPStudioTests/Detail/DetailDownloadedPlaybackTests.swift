import AVFoundation
import CoreVideo
import Foundation
import GRDB
import Synchronization
import Testing
@testable import VPStudio

@Suite
@MainActor
struct DetailDownloadedPlaybackTests {
    #if os(visionOS)
    @Test(arguments: PlayerPlaybackMode.allCases)
    func resumeKeepsTheDownloadedAVIAndSavedModeEvenWithAReadyRemoteSource(_ mode: PlayerPlaybackMode) async throws {
        let fixture = try await fixture(type: .series, cached: true)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let episode = Episode(id: "series-omdb-tt1000214-s2e3", mediaId: fixture.mediaID,
                              seasonNumber: 2, episodeNumber: 3)
        fixture.vm.selectedSeason = 2
        fixture.vm.episodes = [episode]
        fixture.vm.selectedEpisode = episode
        let path = try await fixture.saveDownload(id: "saved", episode: episode, suffix: "avi")
        let before = try Data(contentsOf: path)
        try await fixture.db.saveWatchHistory(WatchHistory(id: "checkpoint", mediaId: fixture.mediaID,
            episodeId: episode.id, title: "Night Shift", progress: 127.5, duration: 360,
            watchedAt: Date(timeIntervalSince1970: 1_000), isCompleted: false))
        await fixture.vm.loadEpisodeWatchStates()
        try await fixture.app.settingsManager.setString(key: SettingsKeys.playerPlaybackMode, value: mode.rawValue)
        await fixture.vm.refreshDownloadedPrimaryCopy()
        #expect(fixture.vm.hasDownloadedPrimaryCopy)
        let source = await fixture.vm.resolvePrimaryPlaybackSource(isExplicitResume: true)
        try await checkLocalAVI(source, in: fixture, path: path, before: before, mode: mode, episode: episode)
        #expect(fixture.vm.primaryPlaybackResumeTime == 127.5)
    }

    @Test
    func applePlayKeepsTheAVIAndDoesNotSearchEvenWithoutAReadyRemoteSource() async throws {
        let fixture = try await fixture(type: .movie)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let path = try await fixture.saveDownload(id: "saved", episode: nil, suffix: "avi")
        let before = try Data(contentsOf: path)
        try await fixture.app.settingsManager.setString(key: SettingsKeys.playerPlaybackMode, value: PlayerPlaybackMode.apple.rawValue)
        let source = await fixture.vm.resolvePrimaryPlaybackSource()
        try await checkLocalAVI(source, in: fixture, path: path, before: before, mode: .apple, episode: nil)
    }

    private func checkLocalAVI(_ source: DetailPrimaryPlaybackSource, in fixture: DetailDownloadedFixture,
                               path: URL, before: Data, mode: PlayerPlaybackMode, episode: Episode?) async throws {
        guard case .downloaded(let stream) = source else {
            Issue.record("The local AVI should be offered before any provider lookup.")
            return
        }
        let session = fixture.vm.makePlayerSessionRequest(stream: stream, preview: fixture.preview)
        #expect(session.episodeId == episode?.id)
        #expect(session.stream.streamURL.standardizedFileURL == path.standardizedFileURL)
        let order = PlayerEngineSelector().engineOrder(for: session.stream, playbackMode: mode)
        let route = PlayerPlaybackEngineRoute(streamID: stream.id, playbackMode: mode, orderedEngines: order)
        if mode == .apple {
            // This unindexed file fails the native reader. Exercise opening
            // recovery, not decoding, without ever starting a player.
            let refusal = NativeItemFormatIssue.unrecognizedFormat
            let attempts = route.openingAttempts(allowingCompatibility: true, mountedRefusal: refusal, fallback: .saved())
            #expect(attempts == [.ksPlayer])
            let recovery = route.compatibilityRecovery(after: [refusal], for: stream, current: session.stream,
                scope: session.playbackScope, requiresNative: false, hasStarted: false, requestsPlayback: true)
            #expect(recovery?.isCompatibilityRecovery(for: stream.id) == true)
        } else {
            #expect(order == [.ksPlayer])
        }
        #expect(fixture.vm.hasDownloadedPrimaryCopy)
        #expect(await fixture.provider.searchCount == 0)
        #expect(await fixture.provider.resolutionCount == 0)
        #expect(try Data(contentsOf: path) == before)
        #expect(try await fixture.db.fetchDownloadTask(id: "saved")?.destinationPath == path.path)
        #expect(try await fixture.app.settingsManager.getString(key: SettingsKeys.playerPlaybackMode) == mode.rawValue)
        #expect(fixture.app.activePlayerSession == nil)
    }

    @Test
    func projectedAVIWithoutAWindowFallbackOrReadyStreamOffersRecovery() async throws {
        let fixture = try await fixture(type: .movie)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let path = try await fixture.saveDownload(id: "saved", episode: nil, suffix: "360.avi")
        let before = try Data(contentsOf: path)
        try await fixture.app.settingsManager.setString(key: SettingsKeys.playerPlaybackMode, value: PlayerPlaybackMode.apple.rawValue)
        guard case .noPlayableDownloadOrReadySource(.apple) = await fixture.vm.resolvePrimaryPlaybackSource() else {
            Issue.record("Expected an actionable AVPlayer admission message without starting a transfer.")
            return
        }
        #expect(!fixture.vm.hasDownloadedPrimaryCopy)
        #expect(await fixture.provider.searchCount == 1)
        #expect(await fixture.provider.resolutionCount == 0)
        #expect(DetailPlaybackCopyPolicy.unsupportedDownloadMessage(for: .apple).contains("Your file is still in Downloads"))
        #expect(try Data(contentsOf: path) == before)
        #expect(try await fixture.db.fetchDownloadTask(id: "saved")?.destinationPath == path.path)
        #expect(fixture.app.activePlayerSession == nil)
    }
    #endif

    @Test func aNewerEpisodeLikeRecordCannotHideMovieResume() async throws {
        let fixture = try await fixture(type: .movie)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let watched = Date(timeIntervalSince1970: 1_000)
        let checkpoint = try await fixture.db.saveWatchHistory(WatchHistory(id: "movie-checkpoint", mediaId: fixture.mediaID,
            title: "Night Shift", progress: 31, duration: 425, watchedAt: watched, isCompleted: false))
        try await fixture.db.saveWatchHistory(WatchHistory(id: "ignored-episode", mediaId: fixture.mediaID,
            episodeId: "s3e4", title: "Night Shift", progress: 200, duration: 425,
            watchedAt: watched.addingTimeInterval(1), isCompleted: false))

        await fixture.vm.reloadWatchHistoryState()
        #expect(fixture.vm.primaryPlaybackIdentity?.checkpointID == checkpoint.id)
        #expect(fixture.vm.primaryPlaybackResumeTime == 31)
        #expect(fixture.vm.currentWatchStatusState == .inProgress)
        #expect(await fixture.provider.searchCount == 0)
    }

    @Test
    func selectedEpisodeUsesTheReadyFileWithoutASourceSearch() async throws {
        let fixture = try await fixture(type: .series)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let selected = Episode(id: "series-omdb-tt1000214-s2e3", mediaId: fixture.mediaID,
                               seasonNumber: 2, episodeNumber: 3, title: "The Crossing")
        let other = Episode(id: "series-omdb-tt1000214-s1e3", mediaId: fixture.mediaID,
                            seasonNumber: 1, episodeNumber: 3, title: "The Crossing")
        fixture.vm.selectedSeason = 2
        fixture.vm.episodes = [selected]
        fixture.vm.selectedEpisode = selected
        let path = try await fixture.saveDownload(id: "s2e3", episode: selected)
        _ = try await fixture.saveDownload(id: "s1e3", episode: other)
        try await fixture.db.saveWatchHistory(WatchHistory(id: "position", mediaId: fixture.mediaID,
            episodeId: selected.id, title: "Night Shift", progress: 127.5, duration: 3_000,
            watchedAt: Date(timeIntervalSince1970: 1_000), isCompleted: false))
        await fixture.vm.loadEpisodeWatchStates()
        await fixture.vm.refreshDownloadedPrimaryCopy()
        #expect(fixture.vm.primaryPlaybackResumeTime == 127.5)
        #expect(fixture.vm.hasDownloadedPrimaryCopy)
        guard case .downloaded(let stream) = await fixture.vm.resolvePrimaryPlaybackSource() else {
            Issue.record("The selected finished episode did not resolve locally.")
            return
        }
        #expect(stream.streamURL.standardizedFileURL == path.standardizedFileURL)
        let session = fixture.vm.makePlayerSessionRequest(stream: stream, preview: fixture.preview, availableStreams: [stream])
        #expect(session.episodeId == selected.id)
        #expect(session.episodeDisplayTitle == "S02E03 - The Crossing")
        #expect(session.availableStreams.count == 1 && session.availableStreams.first?.streamURL == stream.streamURL)
        #expect(await fixture.provider.searchCount == 0)
        #expect(await fixture.provider.resolutionCount == 0)
        #expect(fixture.app.activePlayerSession == nil)

        fixture.vm.selectedEpisode = other
        #expect(!fixture.vm.hasDownloadedPrimaryCopy) // Do not reuse an earlier episode's badge.
        await fixture.vm.refreshDownloadedPrimaryCopy()
        #expect(fixture.vm.hasDownloadedPrimaryCopy)
        guard case .downloaded(let otherStream) = await fixture.vm.resolvePrimaryPlaybackSource() else {
            Issue.record("The second episode did not resolve its own copy.")
            return
        }
        #expect(otherStream.streamURL.lastPathComponent == "s1e3.mp4")
    }

    @Test
    func unavailableFileClearsOldBadgeAndFallsBackToAnInstantStream() async throws {
        let fixture = try await fixture(type: .movie, cached: true)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let path = try await fixture.saveDownload(id: "movie", episode: nil)
        await fixture.vm.refreshDownloadedPrimaryCopy()
        #expect(fixture.vm.hasDownloadedPrimaryCopy)
        try FileManager.default.removeItem(at: path)
        guard case .instant(let stream, _) = await fixture.vm.resolvePrimaryPlaybackSource() else {
            Issue.record("Expected the existing instant-stream fallback after file removal.")
            return
        }
        #expect(!fixture.vm.hasDownloadedPrimaryCopy)
        #expect(!stream.streamURL.isFileURL)
        #expect(await fixture.provider.searchCount == 1)
        #expect(await fixture.provider.resolutionCount == 1)
        #expect(try await fixture.db.fetchDownloadTask(id: "movie")?.destinationPath == path.path)
    }

    @Test func aStalledCheckOfAnAdvertisedDownloadDoesNotStreamInstead() async throws {
        let fixture = try await fixture(type: .movie, cached: true, useFileCatalog: true)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let path = try await fixture.saveDownload(id: "promised-copy", episode: nil)
        await fixture.vm.refreshDownloadedPrimaryCopy()
        try #require(fixture.vm.hasDownloadedPrimaryCopy)
        let entered = Mutex(false)
        let release = DispatchSemaphore(value: 0)
        try await fixture.db.readSnapshot { db in
            db.trace { event in
                let sql = event.expandedDescription.uppercased()
                guard sql.contains("SELECT"), sql.contains("FROM \"DOWNLOAD_TASKS\"") else { return }
                let first = entered.withLock { value in
                    let first = !value
                    value = true
                    return first
                }
                if first { _ = release.wait(timeout: .now() + 9) }
            }
        }
        var outcome: DetailPrimaryPlaybackSource?
        let attempt = Task { outcome = await fixture.vm.resolvePrimaryPlaybackSource() }
        defer {
            release.signal()
            attempt.cancel()
            fixture.vm.cancelInFlightWork()
        }
        let deadline = ContinuousClock.now + .seconds(6)
        while outcome == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        let refusedToStream: Bool
        if case .downloadLibraryUnavailable = outcome { refusedToStream = true }
        else { refusedToStream = false }
        let searches = await fixture.provider.searchCount
        let resolutions = await fixture.provider.resolutionCount
        #expect(entered.withLock { $0 } && refusedToStream && searches == 0 && resolutions == 0)
        #expect(fixture.vm.hasDownloadedPrimaryCopy && fixture.app.activePlayerSession == nil)
        release.signal()
        attempt.cancel()
        await attempt.value
        try await fixture.db.readSnapshot { $0.trace() }
        #expect(FileManager.default.fileExists(atPath: path.path))
    }

    @Test(arguments: [MediaType.movie, .series])
    func detailResumeDoesNotOpenARemoteOrAlternateCutAfterLosingTheWatchedDownload(type: MediaType) async throws {
        let fixture = try await fixture(type: type, cached: true)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let episode = type == .series ? Episode(id: "s2e3", mediaId: fixture.mediaID, seasonNumber: 2, episodeNumber: 3) : nil
        if let episode {
            fixture.vm.selectedSeason = 2
            fixture.vm.episodes = [episode]
            fixture.vm.selectedEpisode = episode
            _ = try await fixture.saveDownload(id: "other-season", episode: Episode(id: "s1e3", mediaId: fixture.mediaID,
                seasonNumber: 1, episodeNumber: 3))
        }
        let path = try await fixture.saveDownload(id: "watched-file", episode: episode)
        _ = try await fixture.saveDownload(id: "alternate-file", episode: episode)
        let task = try #require(try await fixture.db.fetchDownloadTask(id: "watched-file"))
        let request = try #require(DownloadPlaybackPolicy.sessionRequest(for: task))
        let saved = try #require(PlayerWatchProgressPolicy.makeSnapshot(mediaId: fixture.mediaID,
            episodeId: episode?.id, mediaTitle: "Night Shift", stream: request.stream, currentTime: 137.625, duration: 420))
        try await fixture.db.saveWatchHistory(saved)
        await fixture.vm.reloadWatchHistoryState()
        if episode != nil { await fixture.vm.loadEpisodeWatchStates() }
        #expect(fixture.vm.primaryPlaybackResumeTime == 137.625)
        guard case let .savedResume(exact, position) = await fixture.vm.resolvePrimaryPlaybackSource(isExplicitResume: true) else {
            Issue.record("The watched copy should remain eligible when both cuts are present.")
            return
        }
        #expect(exact.streamURL == path)
        #expect(position == 137.625)
        #expect(fixture.vm.makePlayerSessionRequest(stream: exact, preview: fixture.preview).episodeId == episode?.id)
        try FileManager.default.removeItem(at: path)
        guard case .savedDownloadUnavailable(mode: nil) = await fixture.vm.resolvePrimaryPlaybackSource(isExplicitResume: true) else {
            Issue.record("Resume should not play a different cut after the watched file is removed.")
            return
        }
        #expect(!fixture.vm.hasDownloadedPrimaryCopy)
        #expect(fixture.vm.primaryPlaybackResumeTime == 137.625)
        #expect(await fixture.provider.searchCount == 0)
        #expect(await fixture.provider.resolutionCount == 0)
    }

    @Test
    func missingCopyAndUnconfirmedSourcesDoesNotStartAResolution() async throws {
        let fixture = try await fixture(type: .movie)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let path = try await fixture.saveDownload(id: "shortened", episode: nil)
        try Data(repeating: 1, count: 7).write(to: path)
        guard case .noInstantSource = await fixture.vm.resolvePrimaryPlaybackSource() else {
            Issue.record("Unconfirmed source or incomplete file was treated as instant playback.")
            return
        }
        #expect(await fixture.provider.searchCount == 1)
        #expect(await fixture.provider.resolutionCount == 0)
        #expect(!fixture.vm.hasDownloadedPrimaryCopy)
    }

    #if os(visionOS)
    @Test(arguments: [false, true], [false, true])
    func coldMissingGuideStillResumesTheExactDownloadedEpisodeInAVPlayer(_ incompleteGuide: Bool,
                                                                          _ openEarlierHistory: Bool) async throws {
        let fixture = try await fixture(type: .series)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let catalogItem = try #require(fixture.vm.mediaItem)
        try await fixture.db.saveMediaItem(catalogItem)
        let episode = Episode(id: "episode-omdb-tt1019364", mediaId: fixture.mediaID, seasonNumber: 2, episodeNumber: 3)
        let media = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/NativeMedia/ForegroundResumeSilent.mp4")
        let bytes = try Data(contentsOf: media)
        let path = try await fixture.saveDownload(id: "watched-file", episode: episode, bytes: bytes)
        _ = try await fixture.saveDownload(id: "alternate-cut", episode: episode)
        let task = try #require(try await fixture.db.fetchDownloadTask(id: "watched-file"))
        let original = try #require(DownloadPlaybackPolicy.sessionRequest(for: task))
        let saved = try #require(PlayerWatchProgressPolicy.makeSnapshot(mediaId: fixture.mediaID,
            episodeId: episode.id, mediaTitle: "Night Shift", stream: original.stream, currentTime: 12.625, duration: 36))
        try await fixture.db.saveWatchHistory(saved, catalogEpisode: episode)
        let persisted = try #require(try await fixture.db.fetchWatchHistory(mediaId: fixture.mediaID, episodeId: episode.id))
        let preview: MediaPreview
        if openEarlierHistory {
            let newer = Episode(id: "episode-omdb-tt1019363", mediaId: fixture.mediaID, seasonNumber: 1, episodeNumber: 1)
            try await fixture.db.saveWatchHistory(.init(id: "newer-series-checkpoint", mediaId: fixture.mediaID,
                episodeId: newer.id, title: "Night Shift", progress: 410, duration: 600,
                watchedAt: persisted.watchedAt.addingTimeInterval(60), isCompleted: false), catalogEpisode: newer)
            preview = LibraryHistoryPolicy.row(for: persisted, metadata: [catalogItem.id: catalogItem],
                cachedEpisodes: [persisted.id: episode]).preview
        } else {
            preview = fixture.preview
        }
        let historyBeforeResume = try await fixture.db.fetchWatchHistory()

        let cold = DetailViewModel(appState: fixture.app, metadataProviderFactory: { _ in
            DownloadedEpisodeCatalog(item: catalogItem, incomplete: incompleteGuide)
        },
            indexerManager: fixture.provider, debridManager: fixture.provider,
            yawfStreamProvider: fixture.provider, downloadManager: fixture.app.downloadManager)
        await cold.loadDetail(preview: preview, apiKey: "fixture")
        try #require(cold.savedEpisodeGuideIssue == (incompleteGuide ? .episodeMissing : .unavailable))
        try #require(cold.primaryPlaybackIdentity?.episodeID == episode.id)
        guard case let .savedResume(exact, position) = await cold.resolvePrimaryPlaybackSource(isExplicitResume: true) else {
            Issue.record("The missing guide blocked the original local copy.")
            return
        }
        #expect(exact.streamURL == path && position == 12.625)
        #expect(cold.makePlayerSessionRequest(stream: exact, preview: preview).episodeId == episode.id)
        #expect(await fixture.provider.searchCount == 0)
        #expect(await fixture.provider.resolutionCount == 0)

        let prepared = try await AVPlayerEngine(resolveStream: { $0 }).prepare(stream: exact, remuxMatroska: false, sourceTime: position)
        let player = try #require(prepared.avPlayer)
        player.isMuted = true
        player.volume = 0
        let item = try #require(player.currentItem)
        let video = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ])
        item.add(video)
        defer { player.pause(); item.remove(video); player.replaceCurrentItem(with: nil) }
        try await AVPlayerEngine.waitUntilItemReady(player: player, timeout: 12)
        let seek = AVPlayerSeekRequest(player: player, to: position)
        try #require(await seek.wait(timeout: .seconds(12)) == .completed)
        let deadline = ContinuousClock.now + .seconds(6)
        var stamp = CMTime.invalid
        var pixels: CVPixelBuffer?
        while pixels == nil, ContinuousClock.now < deadline {
            pixels = video.copyPixelBuffer(forItemTime: player.currentTime(), itemTimeForDisplay: &stamp)
            if pixels == nil { try await Task.sleep(for: .milliseconds(25)) }
        }
        try #require(pixels != nil)
        #expect(player.rate == 0 && abs(stamp.seconds - position) < 0.06)
        print("QA_SAVED_EPISODE_FRAME incomplete=\(incompleteGuide) earlier=\(openEarlierHistory) target=\(position) pts=\(stamp.seconds) rate=\(player.rate)")

        player.play()
        let playingDeadline = ContinuousClock.now + .seconds(5)
        var playingPTS = CMTime.invalid
        while ContinuousClock.now < playingDeadline {
            let clock = player.currentTime()
            if video.hasNewPixelBuffer(forItemTime: clock),
               video.copyPixelBuffer(forItemTime: clock, itemTimeForDisplay: &playingPTS) != nil,
               playingPTS.seconds >= position + 0.5 { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(playingPTS.seconds >= position + 0.5 && player.rate == 1)
        print("QA_SAVED_EPISODE_PLAYING incomplete=\(incompleteGuide) earlier=\(openEarlierHistory) pts=\(playingPTS.seconds) rate=\(player.rate)")
        #expect(try await fixture.db.fetchWatchHistory() == historyBeforeResume)
    }
    #endif

    @Test func preferredInstantSourceCanFailWithoutReplacingTheSuccessfulFallback() async throws {
        let targetHash = "1234567890abcdef1234567890abcdef12345678"
        let alternateHash = "1234567890abcdef1234567890abcdef12345679"
        let waitingHash = "1234567890abcdef1234567890abcdef12345670"
        let ready = [
            Fixtures.torrent(hash: alternateHash, title: "Night.Shift.2025.1080p", quality: .hd1080p, cached: true),
            Fixtures.torrent(hash: targetHash, title: "Night.Shift.2025.720p", quality: .hd720p, cached: true),
            Fixtures.torrent(hash: waitingHash, title: "Night.Shift.2025.720p", quality: .hd720p, seeders: 900)
        ]
        let fixture = try await fixture(type: .movie, ready: ready, failingHash: targetHash)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        try await fixture.app.settingsManager.setString(key: SettingsKeys.preferredQuality, value: VideoQuality.hd720p.rawValue)
        guard case .instant(let accepted, _) = await fixture.vm.resolvePrimaryPlaybackSource() else {
            Issue.record("The first failure prevented the next ready source from playing.")
            return
        }
        #expect(await fixture.provider.searchCount == 1)
        #expect(await fixture.provider.resolvedHashes == [targetHash, alternateHash])
        #expect(fixture.vm.streams.map(\.streamURL) == [accepted.streamURL])
        #expect(fixture.vm.error == nil)
        #expect(fixture.app.activePlayerSession == nil)
    }

    @Test(arguments: [false, true])
    func resumeWithoutSavedSourceRechecksTheShownPosition(downloaded: Bool) async throws {
        let fixture = try await fixture(type: .movie, cached: true, holdsSearch: !downloaded)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        if downloaded { _ = try await fixture.saveDownload(id: "local", episode: nil) }
        var row = try await fixture.db.saveWatchHistory(WatchHistory(id: "shown", mediaId: fixture.mediaID,
            title: "Night Shift", progress: 42.5, duration: 600,
            watchedAt: Date(timeIntervalSince1970: 1_000), isCompleted: false))
        await fixture.vm.reloadWatchHistoryState()
        try #require(fixture.vm.primaryPlaybackResumeTime == 42.5 && WatchProgressResumePolicy.savedSource(for: row) == nil)
        let fence = ResumeHistoryCommitFence()
        row.progress = 86.75
        row.watchedAt.addTimeInterval(10)
        if downloaded {
            // The visible title still has the old row when the local lookup starts.
            try await fixture.db.saveWatchHistory(row)
            fence.recordHistoryChange()
        }
        let opening = Task { await fixture.vm.resolvePrimaryPlaybackSource(isExplicitResume: true, historyCommitFence: fence) }
        if !downloaded {
            await fixture.provider.waitUntilSearching()
            do {
                try await fixture.db.saveWatchHistory(row)
                fence.recordHistoryChange()
            } catch {
                await fixture.provider.releaseSearch()
                throw error
            }
            await fixture.provider.releaseSearch()
        }
        switch (downloaded, await opening.value) {
        case (_, .savedResumeFailed(.checkpointUnconfirmed)): break
        case (true, .downloaded), (false, .instant):
            Issue.record("Resume accepted a source after the displayed checkpoint moved.")
            return
        default:
            Issue.record("Expected the changed checkpoint to be refused, not an unrelated resolution failure.")
            return
        }
        #expect(!fence.isConfirmed)
        #expect(fixture.app.activePlayerSession == nil)
        await fixture.vm.reloadWatchHistoryState()
        try #require(fixture.vm.primaryPlaybackResumeTime == 86.75)
        let retryFence = ResumeHistoryCommitFence()
        let retry = await fixture.vm.resolvePrimaryPlaybackSource(isExplicitResume: true, historyCommitFence: retryFence)
        switch (downloaded, retry) {
        case (true, .downloaded), (false, .instant): break
        default: Issue.record("The refreshed checkpoint should admit the requested source.")
        }
        try retryFence.requireConfirmationForHandoff()
        retryFence.recordHistoryChange()
        #expect(throws: ContinueWatchingResumeError.checkpointUnconfirmed) { try retryFence.requireConfirmationForHandoff() }
    }

    #if DEBUG && targetEnvironment(simulator)
    /// The Featured-download QA gate and the page's own badge read can
    /// overlap. The page's later read discards the gate read's badge update,
    /// so the gate must use its own read's answer, not the badge.
    @Test
    func theFeaturedDownloadGateUsesItsOwnReadWhenThePageReadOverlapsIt() async throws {
        let fixture = try await fixture(type: .movie)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        _ = try await fixture.saveDownload(id: "featured", episode: nil)
        // Both start on the main actor in this order: the gate's read
        // suspends on the library, then the page's read begins after it.
        let gate = Task { await DetailFeaturedDownloadGate.admitted(fixture.vm) }
        let page = Task { await fixture.vm.refreshDownloadedPrimaryCopy() }
        let admitted = await gate.value
        #expect(admitted, "the gate skipped a playable download because a newer badge read was still running")
        let pageFound = await page.value
        #expect(pageFound)
        #expect(fixture.vm.hasDownloadedPrimaryCopy)
        #expect(fixture.app.activePlayerSession == nil)
    }
    #endif

    @Test
    func changingEpisodesDuringAStreamSearchCannotPlayTheOldEpisode() async throws {
        let fixture = try await fixture(type: .series, cached: true, holdsSearch: true)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let first = Episode(id: "s2e3", mediaId: fixture.mediaID, seasonNumber: 2, episodeNumber: 3)
        let second = Episode(id: "s2e4", mediaId: fixture.mediaID, seasonNumber: 2, episodeNumber: 4)
        fixture.vm.selectedSeason = 2
        fixture.vm.episodes = [first, second]
        fixture.vm.selectedEpisode = first
        let selection = Task { await fixture.vm.resolvePrimaryPlaybackSource() }
        await fixture.provider.waitUntilSearching()
        fixture.vm.selectEpisode(second)
        await fixture.provider.releaseSearch()
        guard case .superseded = await selection.value else {
            Issue.record("The old episode search was accepted after selection changed.")
            return
        }
        #expect(fixture.vm.selectedEpisode?.id == second.id)
        #expect(await fixture.provider.resolutionCount == 0)
        #expect(fixture.app.activePlayerSession == nil)
    }

    private func fixture(type: MediaType, cached: Bool = false, holdsSearch: Bool = false,
                         ready: [TorrentResult]? = nil, failingHash: String? = nil,
                         useFileCatalog: Bool = false) async throws -> DetailDownloadedFixture {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("detail-local-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let db = try useFileCatalog ? DatabaseManager(path: directory.appendingPathComponent("catalog.sqlite").path)
            : DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let provider = DetailDownloadedProvider(cached: cached, holdsSearch: holdsSearch,
                                                ready: ready, failingHash: failingHash)
        let download = DownloadManager(database: db, downloadsDirectory: directory, resumePersistedDownloadsOnInit: false)
        let app = AppState(database: db, secretStore: TestSecretStore(), downloadManager: download)
        let vm = DetailViewModel(appState: app, indexerManager: provider, debridManager: provider,
                                 yawfStreamProvider: provider, downloadManager: download)
        let id = "\(type.rawValue)-omdb-tt1000214"
        vm.mediaItem = MediaItem(id: id, type: type, title: "Night Shift", year: 2025)
        let preview = MediaPreview(id: id, type: type, title: "Night Shift", year: 2025,
                                   posterPath: nil, backdropPath: nil, imdbRating: nil, tmdbId: nil)
        vm.setPreviewContext(preview)
        return DetailDownloadedFixture(db: db, directory: directory, vm: vm, app: app, provider: provider, preview: preview)
    }
}

private struct DetailDownloadedFixture {
    let db: DatabaseManager
    let directory: URL
    let vm: DetailViewModel
    let app: AppState
    let provider: DetailDownloadedProvider
    let preview: MediaPreview
    var mediaID: String { preview.id }

    func saveDownload(id: String, episode: Episode?, suffix: String = "mp4",
                      bytes: Data = Data(repeating: 1, count: 8)) async throws -> URL {
        let file = directory.appendingPathComponent("\(id).\(suffix)")
        try bytes.write(to: file)
        try await db.saveDownloadTask(DownloadTask(id: id, mediaId: mediaID, episodeId: episode?.id,
            fileName: file.lastPathComponent, status: .completed, bytesWritten: Int64(bytes.count),
            totalBytes: Int64(bytes.count), destinationPath: file.path,
            mediaTitle: preview.title, mediaType: preview.type.rawValue, seasonNumber: episode?.seasonNumber,
            episodeNumber: episode?.episodeNumber, episodeTitle: episode?.title))
        return file
    }
}

private struct DownloadedEpisodeCatalog: DetailMetadataProviding {
    let item: MediaItem
    let incomplete: Bool

    func getDetail(id: String, type: MediaType) async throws -> MediaItem {
        guard incomplete else { throw URLError(.notConnectedToInternet) }
        return item
    }

    func getSeasons(id: String, type: MediaType) async throws -> [Season] {
        [Season(id: 1, seasonNumber: 1, name: "Season 1", episodeCount: 1)]
    }

    func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] {
        [Episode(id: "episode-omdb-tt1019363", mediaId: item.id, seasonNumber: 1, episodeNumber: 1)]
    }
    func getRecommendations(tmdbId: Int, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        throw URLError(.notConnectedToInternet)
    }
}

private actor DetailDownloadedProvider: DetailIndexerManaging, DetailDebridManaging, DetailYAWFStreamProviding {
    let cached: Bool
    private var holdsSearch: Bool
    private var enteredSearch: CheckedContinuation<Void, Never>?
    private var release: CheckedContinuation<Void, Never>?
    private(set) var searchCount = 0
    private(set) var resolutionCount = 0
    private(set) var resolvedHashes: [String] = []
    private let ready: [TorrentResult]?
    private let failingHash: String?

    init(cached: Bool, holdsSearch: Bool, ready: [TorrentResult]?, failingHash: String?) {
        self.cached = cached
        self.holdsSearch = holdsSearch
        self.ready = ready
        self.failingHash = failingHash
    }
    func waitUntilSearching() async {
        if searchCount == 0 { await withCheckedContinuation { enteredSearch = $0 } }
    }
    func releaseSearch() {
        holdsSearch = false
        release?.resume()
        release = nil
    }
    func initialize() async throws {}
    func search(imdbId: String, type: MediaType, season: Int?, episode: Int?) async throws -> [TorrentResult] {
        searchCount += 1
        enteredSearch?.resume()
        enteredSearch = nil
        if holdsSearch { await withCheckedContinuation { release = $0 } }
        if let ready { return ready }
        return [Fixtures.torrent(hash: "1234567890abcdef1234567890abcdef12345678",
                                 title: "Night.Shift.2025.1080p", quality: .hd1080p, cached: cached)]
    }
    func searchByQuery(query: String, type: MediaType) async throws -> [TorrentResult] { [] }
    func checkCacheAcrossServices(hashes: [String]) async throws -> [String: (CacheStatus, DebridServiceType)] { [:] }
    func resolveStream(hash: String, preferredService: DebridServiceType?, magnetURI: String?,
                       seasonNumber: Int?, episodeNumber: Int?) async throws -> StreamInfo {
        Issue.record("Automatic Detail playback must not use Wait & Play")
        throw DebridError.fileNotReady("The fixture only accepts ready playback.")
    }
    func resolveInstantStream(hash: String, preferredService: DebridServiceType?, magnetURI: String?,
                              seasonNumber: Int?, episodeNumber: Int?) async throws -> StreamInfo {
        resolutionCount += 1
        resolvedHashes.append(hash)
        if hash == failingHash { throw DebridError.fileNotReady("The preferred release went away.") }
        return Fixtures.stream(url: "https://cdn.example.com/night-shift.mp4", fileName: "Night.Shift.2025.1080p.mp4")
    }
    func search(imdbID: String, type: MediaType, season: Int?, episode: Int?, title: String?,
                year: Int?) async throws -> [TorrentResult] { [] }
    func resolveStream(infoHash: String, preferredService: DebridServiceType?, mediaID: String?,
                       mediaType: MediaType?, seasonNumber: Int?, episodeNumber: Int?) async throws -> StreamInfo {
        Issue.record("The fixture must not attempt YAWF playback.")
        throw DebridError.fileNotReady("Fixture has no YAWF stream.")
    }
}
