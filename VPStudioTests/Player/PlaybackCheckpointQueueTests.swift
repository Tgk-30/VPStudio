import Foundation
import Testing
@testable import VPStudio

@MainActor
@Suite("Ordered player checkpoints")
struct PlaybackCheckpointQueueTests {
    @Test func playbackCheckpointAndSlateArtworkRequireCurrentTrackingAuthority() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let player = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"),
            encoding: .utf8)
        let capture = try #require(player.range(of: "private func persistCurrentWatchProgress"))
        let end = try #require(player.range(of: "private func persistCompletionIfCrossedThreshold",
            range: capture.upperBound..<player.endIndex))
        let checkpoint = player[capture.lowerBound..<end.lowerBound]
        #expect(checkpoint.contains("let trackingAuthority = playbackTrackingAuthority"))
        #expect(checkpoint.contains("trackingAuthority: trackingAuthority"))
        #expect(checkpoint.contains("trackingAuthority: receipt.trackingAuthority"))
        let frame = try #require(player.range(of: "private func captureLastFrameIfDue"))
        let store = try #require(player.range(of: "staged.publish()", range: frame.upperBound..<player.endIndex))
        let captureFrame = player[frame.lowerBound..<store.lowerBound]
        #expect(captureFrame.components(separatedBy: "await readPlaybackTrackingAuthority() == authority").count == 3)
        let suppression = try #require(player.range(of: "private func shouldSuppressPlaybackTracking()"))
        let loadMode = try #require(player.range(of: "private func loadPlayerPlaybackMode()",
            range: suppression.upperBound..<player.endIndex))
        #expect(player[suppression.lowerBound..<loadMode.lowerBound].contains("await readPlaybackTrackingAuthority() == nil"))
    }

    @Test func aQueuedCheckpointCannotSaveDuringOrAfterAnInterveningGuestSession() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: TestSecretStore())
        let original = try #require(try await database.playbackTrackingAuthority())
        let queue = PlaybackCheckpointQueue(), hold = CheckpointTestBarrier()
        defer { hold.release() }
        let issued = checkpoint("s2e1", progress: 47.5, watchedAt: Date(timeIntervalSince1970: 1234))
        let pending = queue.enqueue(checkpoint: .init(mediaID: issued.mediaId, episodeID: issued.episodeId)) {
            await hold.pause()
            await #expect(throws: PlaybackTrackingAuthority.Revoked.self) {
                try await database.saveWatchHistory(issued, trackingAuthority: original)
            }
        }
        await hold.waitForArrival()
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        #expect(try await database.playbackTrackingAuthority() == nil)
        await #expect(throws: PlaybackTrackingAuthority.Revoked.self) {
            try await database.saveWatchHistory(issued, trackingAuthority: original)
        }
        #expect(try await database.fetchWatchHistory().isEmpty)
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: false)
        let current = try #require(try await database.playbackTrackingAuthority())
        #expect(current != original)
        hold.release()
        await pending.value
        #expect(try await database.fetchWatchHistory().isEmpty)
        try await database.saveWatchHistory(issued, trackingAuthority: current)
        #expect(try await database.fetchWatchHistory().map(\.progress) == [47.5])
    }

    @Test func anUnreadableOrUnrecognizedPrivacySettingCannotAuthorizeCaptures() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: TestSecretStore())
        let original = try #require(try await database.playbackTrackingAuthority())
        try await settings.setValue("invalid-fixture", forKey: SettingsKeys.guestModeEnabled)
        #expect(try await database.playbackTrackingAuthority() == nil)
        let attempted = checkpoint("s1e3", progress: 85)
        await #expect(throws: PlaybackTrackingAuthority.Revoked.self) {
            try await database.saveWatchHistory(attempted, trackingAuthority: original)
        }
        try await database.writeInTransaction { db in
            try db.execute(sql: "ALTER TABLE app_settings RENAME TO unavailable_app_settings")
        }
        await #expect(throws: (any Error).self) { try await database.playbackTrackingAuthority() }
        await #expect(throws: (any Error).self) {
            try await database.saveWatchHistory(attempted, trackingAuthority: original)
        }
        #expect(try await database.fetchWatchHistory().isEmpty)
    }

    @Test func completedEpisodeCannotPublishALateSuccessorAcrossAGuestToggle() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: TestSecretStore())
        let authority = try #require(try await database.playbackTrackingAuthority())
        let finished = checkpoint("s2e1", progress: 1_750, completed: true)
        let first = Episode(id: "s2e1", mediaId: finished.mediaId, seasonNumber: 2, episodeNumber: 1, title: "First")
        let second = Episode(id: "s2e2", mediaId: finished.mediaId, seasonNumber: 2, episodeNumber: 2, title: "Second")
        let next = PlayerSessionRequest.NextEpisodeCandidate(episode: second)
        try await database.saveEpisodes([first, second])
        let saved = try await database.saveWatchHistory(finished, catalogEpisode: first, trackingAuthority: authority)
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: false)
        #expect(try await database.attachLateDiscoverEpisodeContinuation(to: saved, nextEpisode: next,
            trackingAuthority: authority) == false)
        #expect(try await database.fetchWatchHistory() == [saved])
        let current = try #require(try await database.playbackTrackingAuthority())
        #expect(try await database.attachLateDiscoverEpisodeContinuation(to: saved, nextEpisode: next,
            trackingAuthority: current))
    }

    @Test func aQuickReopenRequiresTheCapturedCloseToSettleBeforeReading() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let player = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"),
            encoding: .utf8)
        let lookup = try #require(player.range(of: "private func loadResumeHistory()"))
        let end = try #require(player.range(of: "private func resolveInitialResumeTarget", range: lookup.upperBound..<player.endIndex))
        #expect(player[lookup.lowerBound..<end.lowerBound].contains(
            "afterSubmittedWrites: appState.playbackCheckpointQueue"))
        let capture = try #require(player.range(of: "private func persistCurrentWatchProgress"))
        let captureEnd = try #require(player.range(of: "private func persistLateDiscoverSuccessorIfReady",
            range: capture.upperBound..<player.endIndex))
        #expect(player[capture.lowerBound..<captureEnd.lowerBound].contains(
            "playbackCheckpointQueue.enqueue(checkpoint:"))
        let detail = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Detail/DetailView.swift"),
            encoding: .utf8)
        let preflight = try #require(detail.range(of: "hasSavedPosition: {"))
        let handoff = try #require(detail.range(of: "prepareURL:", range: preflight.upperBound..<detail.endIndex))
        #expect(detail[preflight.lowerBound..<handoff.lowerBound].contains(
            "afterSubmittedWrites: appState.playbackCheckpointQueue"))
    }

    @Test func fastNextAndCloseKeepBothEpisodesInReopenedHistory() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("resume.sqlite").path
        let database = try DatabaseManager(path: path)
        try await database.migrate()

        let queue = PlaybackCheckpointQueue()
        let hold = CheckpointTestBarrier()
        let e18 = checkpoint("s1e18", progress: 701.25)
        let e19 = checkpoint("s1e19", progress: 41.5)
        var committed: [String] = []
        let outgoing = queue.enqueue {
            await hold.pause()
            guard !Task.isCancelled else { return }
            await save(e18, to: database)
            committed.append(e18.id)
        }
        await hold.waitForArrival()
        let closing = queue.enqueue {
            await save(e19, to: database)
            committed.append(e19.id)
        }
        // The terminal handle is what the browser and source recovery await.
        hold.release()
        await closing.value
        #expect(committed == [e18.id, e19.id])
        await outgoing.value

        let reopened = try DatabaseManager(path: path)
        try await reopened.migrate()
        let history = try await reopened.fetchWatchHistory()
        #expect(history.count == 2)
        #expect(history.first(where: { $0.episodeId == e18.episodeId })?.progress == 701.25)
        #expect(history.first(where: { $0.episodeId == e19.episodeId })?.progress == 41.5)
    }

    @Test func reopeningAMovieReadsItsNewCloseWithoutWaitingForANewerUnrelatedWrite() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("reopen.sqlite").path
        let database = try DatabaseManager(path: path)
        try await database.migrate()
        let mediaID = "movie-omdb-tt7123456", otherID = "movie-omdb-tt7123457"
        let old = WatchHistory(id: "old-movie", mediaId: mediaID, title: "Owned movie", progress: 32.25,
            duration: 900, watchedAt: Date(timeIntervalSince1970: 300), isCompleted: false)
        let fresh = WatchHistory(id: "new-movie", mediaId: mediaID, title: "Owned movie", progress: 83.5,
            duration: 900, watchedAt: Date(timeIntervalSince1970: 305), isCompleted: false)
        try await database.saveWatchHistory(old)
        let queue = PlaybackCheckpointQueue(), close = CheckpointTestBarrier(), unrelated = CheckpointTestBarrier()
        defer { close.release(); unrelated.release() }
        let pending = queue.enqueue(checkpoint: .init(mediaID: mediaID, episodeID: nil)) {
            await close.pause()
            await save(fresh, to: database)
        }
        await close.waitForArrival()
        let other = queue.enqueue(checkpoint: .init(mediaID: otherID, episodeID: nil)) { await unrelated.pause() }
        // Reopen via the independently scoped IMDb spelling and a new reader.
        let reader = try DatabaseManager(path: path)
        let alias = "movie-imdb-tt7123456"
        func lookup(after queue: PlaybackCheckpointQueue?) async throws -> TimeInterval? {
            let saved = try await PlaybackResumeCheckpointLookup.history(in: reader, mediaID: alias, episodeID: nil,
                catalogEpisode: nil, afterSubmittedWrites: queue)
            return WatchProgressResumePolicy.resumeTime(for: saved)
        }
        #expect(try await lookup(after: nil) == 32.25)
        var result: Result<TimeInterval?, Error>?
        let reopening = Task {
            do { result = .success(try await lookup(after: queue)) }
            catch { result = .failure(error) }
        }
        #expect(!(await observe { result != nil }))
        close.release()
        await unrelated.waitForArrival()
        #expect(await observe(attempts: 100) { result != nil })
        unrelated.release()
        await reopening.value
        #expect(try #require(result).get() == 83.5)
        await pending.value
        await other.value
    }

    @Test func aTimedOutMovieReopenOffersRetryWithoutReadingTheOldRowOrCancellingClose() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let mediaID = "movie-omdb-tt7123456"
        let old = WatchHistory(id: "previous", mediaId: mediaID, title: "Movie", progress: 57.5,
            duration: 1_800, watchedAt: Date(timeIntervalSince1970: 5000), isCompleted: false)
        let fresh = WatchHistory(id: "latest", mediaId: mediaID, title: "Movie", progress: 317.25,
            duration: 1_800, watchedAt: Date(timeIntervalSince1970: 5001), isCompleted: false)
        try await database.saveWatchHistory(old)
        let queue = PlaybackCheckpointQueue(readTimeout: .milliseconds(200))
        let held = CheckpointTestBarrier()
        defer { held.release() }
        let writing = queue.enqueue(checkpoint: .init(mediaID: mediaID, episodeID: nil)) {
            await held.pause()
            guard !Task.isCancelled else { return }
            await save(fresh, to: database)
        }
        await held.waitForArrival()
        func reopen() async throws -> TimeInterval? {
            let history = try await PlaybackResumeCheckpointLookup.history(in: database, mediaID: "movie-imdb-tt7123456",
                episodeID: nil, catalogEpisode: nil, afterSubmittedWrites: queue)
            return WatchProgressResumePolicy.resumeTime(for: history)
        }
        var result: Result<TimeInterval?, Error>?
        let attempted = Task {
            do { result = .success(try await reopen()) }
            catch { result = .failure(error) }
        }
        let endedWhileHeld = await observe(attempts: 150) { result != nil }
        #expect(endedWhileHeld)
        #expect(!writing.isCancelled)
        #expect(try await database.fetchMoviePlaybackCheckpoint(mediaID: mediaID)?.progress == 57.5)
        held.release()
        await writing.value
        await attempted.value
        let failure = try #require(result)
        #expect(throws: ContinueWatchingResumeError.historyUnavailable) { try failure.get() }
        #expect(try await reopen() == 317.25)
    }

    @Test func aSeriesReaderCanTimeOutWithoutSkippingAnEpisodeOrHoldingAnotherSeason() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let queue = PlaybackCheckpointQueue(readTimeout: .milliseconds(200))
        let held = CheckpointTestBarrier()
        defer { held.release() }
        let saved = checkpoint("s2e1", progress: 89)
        let writing = queue.enqueue(checkpoint: .init(mediaID: saved.mediaId, episodeID: saved.episodeId)) {
            await held.pause()
            await save(saved, to: database)
        }
        await held.waitForArrival()
        let safety = Task {
            try await Task.sleep(for: .seconds(2))
            held.release()
        }
        defer { safety.cancel() }
        try await queue.settleSubmittedEpisodeWrites(mediaID: saved.mediaId, episodeIDs: ["s1e1"],
                                                     catalogEpisodes: [], in: database)
        await #expect(throws: ContinueWatchingResumeError.historyUnavailable) {
            try await queue.settleSubmittedSeriesWrites(mediaID: saved.mediaId, in: database)
        }
        await #expect(throws: ContinueWatchingResumeError.historyUnavailable) {
            try await queue.settleSubmittedEpisodeWrites(mediaID: saved.mediaId, episodeIDs: ["s2e1", "s2e2"],
                                                         catalogEpisodes: [], in: database)
        }
        #expect(!writing.isCancelled)
        held.release()
        await writing.value
        try await queue.settleSubmittedSeriesWrites(mediaID: saved.mediaId, in: database)
        #expect(try await database.fetchWatchHistory().map(\.progress) == [89])
    }

    @Test func anOpaqueEpisodeCloseMatchesItsProvedCoordinateButNotAnotherSeason() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let mediaID = "series-omdb-tt7123456", opaqueID = "opaque-episode", typed = "s2e1"
        let episode = Episode(id: opaqueID, mediaId: mediaID, seasonNumber: 2, episodeNumber: 1, title: "Premiere")
        let sibling = WatchHistory(id: "other-season", mediaId: mediaID, episodeId: "s1e1", title: "Earlier premiere",
            progress: 61.0, duration: 900, watchedAt: Date(timeIntervalSince1970: 300), isCompleted: false)
        try await database.saveWatchHistory(sibling)
        let queue = PlaybackCheckpointQueue(), held = CheckpointTestBarrier()
        defer { held.release() }
        let writing = queue.enqueue(checkpoint: .init(mediaID: mediaID, episodeID: opaqueID), catalogEpisode: episode) {
            await held.pause()
            do {
                try await database.saveWatchHistory(.init(id: "latest-episode", mediaId: mediaID, episodeId: opaqueID,
                    title: "Premiere", progress: 47.5, duration: 900,
                    watchedAt: Date(timeIntervalSince1970: 305), isCompleted: false), catalogEpisode: episode)
            } catch { Issue.record(error) }
        }
        await held.waitForArrival()
        func lookup(_ episodeID: String) async throws -> WatchHistory? {
            try await PlaybackResumeCheckpointLookup.history(in: database, mediaID: mediaID, episodeID: episodeID,
                catalogEpisode: nil, afterSubmittedWrites: queue)
        }
        var correct: Result<WatchHistory?, Error>?, wrongSeason: Result<WatchHistory?, Error>?
        let exact = Task {
            do { correct = .success(try await lookup(typed)) }
            catch { correct = .failure(error) }
        }
        let unrelated = Task {
            do { wrongSeason = .success(try await lookup("s1e1")) }
            catch { wrongSeason = .failure(error) }
        }
        #expect(await observe(attempts: 100) { wrongSeason != nil })
        #expect(correct == nil)
        held.release()
        await writing.value
        await exact.value
        await unrelated.value
        let saved = try #require(correct).get()
        #expect(saved?.episodeId == opaqueID)
        #expect(WatchProgressResumePolicy.resumeTime(for: saved) == 47.5)
        #expect(WatchProgressResumePolicy.resumeTime(for: try #require(wrongSeason).get()) == 61.0)
    }

    @Test func episodeGuideWaitsForBothVisibleCheckpointsButNotAnotherSeason() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let keys = TestSecretStore()
        let settings = SettingsManager(database: database, secretStore: keys)
        let app = AppState(database: database, secretStore: keys, settingsManager: settings)
        let mediaID = "series-omdb-tt7123456", alias = "series-tmdb-59112"
        let first = Episode(id: "s2e1", mediaId: mediaID, seasonNumber: 2, episodeNumber: 1)
        let second = Episode(id: "s2e2", mediaId: mediaID, seasonNumber: 2, episodeNumber: 2)
        let opaque = Episode(id: "episode-omdb-tt9977702", mediaId: alias, seasonNumber: 2, episodeNumber: 1)
        try await database.saveMediaItem(.init(id: mediaID, type: .series, title: "Fixture", tmdbId: 59112))
        let one = CheckpointTestBarrier(), two = CheckpointTestBarrier(), otherSeason = CheckpointTestBarrier()
        defer { one.release(); two.release(); otherSeason.release() }
        let queue = app.playbackCheckpointQueue
        let writeOne = queue.enqueue(checkpoint: .init(mediaID: alias, episodeID: opaque.id), catalogEpisode: opaque) {
            await one.pause()
            do {
                try await database.saveEpisodes([opaque])
                try await database.saveWatchHistory(.init(id: "first", mediaId: alias, episodeId: opaque.id,
                    title: "Fixture", progress: 47.5, duration: 900, watchedAt: .now, isCompleted: false), catalogEpisode: opaque)
            } catch { Issue.record(error) }
        }
        await one.waitForArrival()
        let writeTwo = queue.enqueue(checkpoint: .init(mediaID: mediaID, episodeID: second.id)) {
            await two.pause()
            await save(.init(id: "second", mediaId: mediaID, episodeId: second.id, title: "Fixture",
                progress: 62.0, duration: 900, watchedAt: .now, isCompleted: false), to: database)
        }
        let unrelated = queue.enqueue(checkpoint: .init(mediaID: mediaID, episodeID: "s1e1")) {
            await otherSeason.pause()
        }
        let model = PlayerEpisodeBrowserModel(preferredSeason: 2, makeCatalog: {
            PlayerEpisodeCatalog(episodes: { _ in [first, second] },
                seasons: { [Season(id: 2, seasonNumber: 2, name: "Season 2", episodeCount: 2)] })
        }, loadHistory: { episodes in
            try await app.playerCatalogEpisodePlaybackStates(mediaID: mediaID, episodes: episodes)
        })
        let read = Task { await model.load() }
        let reachedGuide = await observe(attempts: 100) { model.phase == .loaded }
        #expect(reachedGuide)
        #expect(model.episodes == [first, second])
        #expect(model.historyAvailability == .checking && !model.canChooseCatalogPlayback)
        one.release()
        await two.waitForArrival()
        // The first matching write can retire but the second still owns the
        // rows displayed by this guide.
        let publishedEarly = await observe { model.historyAvailability != .checking }
        #expect(!publishedEarly)
        two.release()
        await otherSeason.waitForArrival()
        let reachedConfirmation = await observe(attempts: 100) { model.historyAvailability == .confirmed }
        #expect(reachedConfirmation)
        #expect(model.watchStates[first.id]?.episodeId == opaque.id)
        #expect(model.watchStates[first.id]?.progress == 47.5)
        #expect(model.watchStates[second.id]?.progress == 62)
        #expect(model.canChooseCatalogEpisode(first) && model.canChooseCatalogEpisode(second))
        otherSeason.release()
        await read.value
        await writeOne.value
        await writeTwo.value
        await unrelated.value
    }

    @Test func closingTheReopenedPlayerCancelsItsWaitWithoutCancellingTheCheckpoint() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let queue = PlaybackCheckpointQueue(), held = CheckpointTestBarrier()
        defer { held.release() }
        let saved = checkpoint("s2e1", progress: 47.5)
        let close = queue.enqueue(checkpoint: .init(mediaID: saved.mediaId, episodeID: saved.episodeId)) {
            await held.pause()
            guard !Task.isCancelled else { return }
            await save(saved, to: database)
        }
        await held.waitForArrival()
        var cancelled = false
        var returned = false
        let reopen = Task {
            do {
                _ = try await PlaybackResumeCheckpointLookup.history(in: database, mediaID: saved.mediaId,
                    episodeID: saved.episodeId, catalogEpisode: nil, afterSubmittedWrites: queue)
                returned = true
            } catch is CancellationError {
                cancelled = true
            } catch { Issue.record(error) }
        }
        #expect(!(await observe { returned }))
        reopen.cancel()
        #expect(await observe(attempts: 100) { cancelled })
        #expect(!returned && !close.isCancelled)
        held.release()
        await close.value
        await reopen.value
        #expect(try await database.fetchWatchHistory().map(\.progress) == [47.5])
    }

    @Test func completionCannotEraseNewerReplayCheckpoint() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let queue = PlaybackCheckpointQueue()
        let hold = CheckpointTestBarrier()
        let finishedAt = Date(timeIntervalSince1970: 1_771_000_000)
        let watched = checkpoint("s2e1", progress: 1_760, completed: true, watchedAt: finishedAt)
        // GRDB stores milliseconds, and equal timestamps favor completion.
        let replay = checkpoint("s2e1", progress: 32.5, watchedAt: finishedAt.addingTimeInterval(1))
        let completion = queue.enqueue {
            await hold.pause()
            guard !Task.isCancelled else { return }
            await save(watched, to: database)
        }
        await hold.waitForArrival()
        let restarted = queue.enqueue { await save(replay, to: database) }
        let independentProbe = Task { @MainActor in
            try await Task.sleep(for: .milliseconds(80))
            return try await database.fetchWatchHistory()
        }
        let beforeRelease = await independentProbe.result
        hold.release()
        await restarted.value
        await completion.value
        #expect(try beforeRelease.get().isEmpty)
        let rows = try await database.fetchWatchHistory()
        #expect(rows.filter(\.isCompleted).map(\.progress) == [1_760])
        #expect(rows.filter { !$0.isCompleted }.map(\.progress) == [32.5])
    }

    @Test func resetDrainsAnAdmittedWriteAndSkipsTheQueuedCheckpoint() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let queue = PlaybackCheckpointQueue()
        let gate = DataMutationGate()
        let hold = CheckpointTestBarrier()
        let before = checkpoint("s1e4", progress: 90)
        let cancelled = checkpoint("s1e5", progress: 90)
        try await database.saveWatchHistory(before)
        let admitted = queue.enqueue {
            do {
                try await gate.withPermit(generation: 0) {
                    // Some admitted operations finish despite cancellation.
                    await hold.pause()
                }
            } catch { Issue.record(error) }
        }
        await hold.waitForArrival()
        let queued = queue.enqueue {
            await save(cancelled, to: database)
        }
        queue.cancelAll()
        let reset = Task { @MainActor in
            await gate.beginReset(nextGeneration: 1)
            try await database.resetAllData()
            await gate.finishReset()
        }
        while await gate.isCurrent(generation: 0) { await Task.yield() }
        let beforeDrain = await Task { try await database.fetchWatchHistory() }.result
        hold.release()
        await admitted.value
        await queued.value
        try await reset.value
        #expect(admitted.isCancelled)
        #expect(queued.isCancelled)
        #expect(try beforeDrain.get().map(\.episodeId) == [before.episodeId])
        #expect(try await database.fetchWatchHistory().isEmpty)

        let fresh = checkpoint("s3e1", progress: 24.25)
        await queue.enqueue {
            do {
                try await gate.withPermit(generation: 1) { try await database.saveWatchHistory(fresh) }
            } catch { Issue.record(error) }
        }.value
        #expect(try await database.fetchWatchHistory().map(\.progress) == [24.25])
    }

    private func checkpoint(
        _ episode: String, progress: Double, completed: Bool = false, watchedAt: Date = Date()
    ) -> WatchHistory {
        WatchHistory(id: "checkpoint-fixture-\(episode)-progress", mediaId: "checkpoint-fixture",
                     episodeId: episode, title: "Fixture", progress: progress, duration: 1_800,
                     watchedAt: watchedAt, isCompleted: completed)
    }

    private func save(_ history: WatchHistory, to database: DatabaseManager) async {
        do { try await database.saveWatchHistory(history) }
        catch { Issue.record(error) }
    }

    private func observe(attempts: Int = 15, _ condition: () -> Bool) async -> Bool {
        for _ in 0..<attempts {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }
}

@MainActor
private final class CheckpointTestBarrier {
    private var paused: CheckedContinuation<Void, Never>?
    private var observer: CheckedContinuation<Void, Never>?

    func pause() async {
        await withCheckedContinuation {
            paused = $0
            observer?.resume()
            observer = nil
        }
    }

    func waitForArrival() async {
        if paused != nil { return }
        await withCheckedContinuation { observer = $0 }
    }

    func release() {
        paused?.resume()
        paused = nil
    }
}
