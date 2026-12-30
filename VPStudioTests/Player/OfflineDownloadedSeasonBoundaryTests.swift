import Foundation
import Testing
@testable import VPStudio

@Suite("Retained cross-season Downloads Only continuation")
@MainActor
struct OfflineDownloadedSeasonBoundaryTests {
    private struct Fixture {
        let app: AppState
        let database: DatabaseManager
        let directory: URL
        let mediaID: String
        let finale: Episode
        let opener: Episode
        let coordinate: EpisodePlaybackCoordinate

        func saveCopy(_ id: String, for episode: Episode) async throws -> URL {
            let url = directory.appendingPathComponent("\(id).mp4")
            // A regular managed copy is enough for route admission. These
            // bytes cannot be used as a playback fixture.
            try Data(repeating: 15, count: 8).write(to: url)
            try await database.saveDownloadTask(.init(id: id, mediaId: episode.mediaId, episodeId: episode.id,
                fileName: url.lastPathComponent, status: .completed, bytesWritten: 8, totalBytes: 8,
                destinationPath: url.path, mediaTitle: "Harbor Hour", mediaType: "series"))
            return url
        }

        func rememberBoundary() async throws -> WatchHistory {
            let completion = WatchHistory(id: "finished-finale", mediaId: mediaID, episodeId: finale.id,
                title: "Harbor Hour", progress: 600, duration: 600,
                watchedAt: Date(timeIntervalSince1970: 18_000), isCompleted: true)
            return try await database.saveWatchHistory(completion, catalogEpisode: finale, nextEpisode: .init(episode: opener))
        }

        func offer(episodeID: String? = nil) async throws -> PlayerSessionRequest.NextEpisodeCandidate? {
            #if VPSTUDIO_OFFLINE_SEASON_BASELINE
            try await app.successorForPlayingEpisode(coordinate, mediaId: mediaID, imdbId: nil, tmdbId: nil,
                title: "Harbor Hour", year: nil, scope: .downloadsOnly)
            #else
            try await app.successorForPlayingEpisode(coordinate, mediaId: mediaID, imdbId: nil, tmdbId: nil,
                title: "Harbor Hour", year: nil, scope: .downloadsOnly, playingEpisodeID: episodeID ?? finale.id)
            #endif
        }

        func prepare(_ next: PlayerSessionRequest.NextEpisodeCandidate) async throws
            -> (stream: StreamInfo, resume: PlayerEpisodeResumeHandoff?) {
            try await app.continueQueuedPlayerEpisode(next: next, mediaId: mediaID, imdbId: nil, tmdbId: nil,
                title: "Harbor Hour", scope: .downloadsOnly)
        }
    }

    private func fixture() async throws -> Fixture {
        let directory = FileManager.default.temporaryDirectory.appending(path: "season-edge-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let downloads = DownloadManager(database: database, downloadsDirectory: directory, resumePersistedDownloadsOnInit: false)
        let app = AppState(database: database, secretStore: TestSecretStore(), downloadManager: downloads)
        let mediaID = "series-omdb-tt11280740"
        try await database.saveMediaItem(.init(id: mediaID, type: .series, title: "Harbor Hour"))
        let finale = Episode(id: "episode-omdb-tt8820008", mediaId: mediaID, seasonNumber: 1, episodeNumber: 8, title: "Finale")
        let opener = Episode(id: "episode-omdb-tt8821001", mediaId: mediaID, seasonNumber: 2, episodeNumber: 1,
            title: "Renewal", stillPath: "/opener.jpg")
        try await database.saveEpisodes([finale, opener])
        return .init(app: app, database: database, directory: directory, mediaID: mediaID, finale: finale, opener: opener,
                     coordinate: try #require(EpisodePlaybackCoordinate(season: 1, episode: 8)))
    }

    @Test func aSettledDownloadedFinaleCanFindThePremiereAfterItFinishesDownloading() async throws {
        let fx = try await fixture()
        defer { try? FileManager.default.removeItem(at: fx.directory) }
        _ = try await fx.saveCopy("finale", for: fx.finale)
        let currentCopy = try #require(try await fx.database.fetchDownloadTask(id: "finale"))
        var session = try #require(DownloadPlaybackPolicy.sessionRequest(for: currentCopy, cachedEpisodes: [fx.finale.id: fx.finale]))
        session.playbackScope = .downloadsOnly
        session.pendingNextEpisodeLookup = nil
        fx.app.activePlayerSession = session
        let completion = try await fx.rememberBoundary()
        let distant = Episode(id: "s2e2", mediaId: fx.mediaID, seasonNumber: 2, episodeNumber: 2)
        _ = try await fx.saveCopy("not-premiere", for: distant)
        #if !VPSTUDIO_FINISHED_DOWNLOAD_BASELINE
        let empty = try await fx.app.recheckFinishedDownloadSuccessor(sessionID: session.id, episodeID: fx.finale.id,
            stream: session.stream, ownsCheck: { true })
        #expect(empty == nil && fx.app.activePlayerSession?.nextEpisode == nil)
        #endif

        _ = try await fx.saveCopy("premiere-broadcast", for: fx.opener)
        _ = try await fx.saveCopy("premiere-restored", for: fx.opener)
        #if VPSTUDIO_FINISHED_DOWNLOAD_BASELINE
        let available = try await fx.offer()
        _ = fx.app.retainPlayerEpisodeSuccessor(sessionID: session.id, episodeID: fx.finale.id,
            requested: fx.coordinate, successor: available)
        let found = fx.app.activePlayerSession?.nextEpisode
        #else
        var checks = 0
        await #expect(throws: CancellationError.self) {
            try await fx.app.recheckFinishedDownloadSuccessor(sessionID: session.id, episodeID: fx.finale.id,
                stream: session.stream, ownsCheck: { checks += 1; return checks == 1 })
        }
        #expect(checks == 2 && fx.app.activePlayerSession?.nextEpisode == nil)
        var foreign = session.stream
        foreign.streamURL = fx.directory.appendingPathComponent("incorrect.mp4")
        await #expect(throws: CancellationError.self) {
            try await fx.app.recheckFinishedDownloadSuccessor(sessionID: session.id, episodeID: fx.finale.id,
                stream: foreign, ownsCheck: { true })
        }
        let found = try await fx.app.recheckFinishedDownloadSuccessor(sessionID: session.id, episodeID: fx.finale.id,
            stream: session.stream, ownsCheck: { true })
        #endif
        let target = try #require(found)
        #expect(target.downloadCoordinate == EpisodePlaybackCoordinate(season: 2, episode: 1))
        #expect(target.episodeId == fx.opener.id && target.needsDownloadChoice && target.savedFile == nil)
        #expect(fx.app.activePlayerSession?.nextEpisode == target && fx.app.activePlayerSession?.pendingNextEpisodeLookup == nil)
        #expect(fx.app.activePlayerSession?.stream == session.stream && fx.app.activePlayerSession?.episodeId == fx.finale.id)
        #expect(try await fx.database.fetchWatchHistory().map(\.id) == [completion.id])
    }

    @Test func anExactRetainedFinaleOpensTheSavedSeasonPremiereWithItsOwnCheckpoint() async throws {
        let fx = try await fixture()
        defer { try? FileManager.default.removeItem(at: fx.directory) }
        let chosen = try await fx.saveCopy("premiere", for: fx.opener)
        let beforeProof = try await fx.offer()
        #expect(beforeProof == nil)
        let completion = try await fx.rememberBoundary()
        let row = try #require(try await fx.database.fetchDownloadTasks().first { $0.id == "premiere" })
        let checkpoint = WatchHistory(id: "premiere-bookmark", mediaId: fx.mediaID, episodeId: fx.opener.id,
            title: "Harbor Hour", progress: 73.25, duration: 600,
            downloadedCopyFingerprint: DownloadPlaybackPolicy.fingerprint(for: row),
            watchedAt: Date(timeIntervalSince1970: 18_500), isCompleted: false)
        let saved = try await fx.database.saveWatchHistory(checkpoint, catalogEpisode: fx.opener)
        let offer = try #require(try await fx.offer())
        #expect(offer.episodeId == fx.opener.id && offer.seasonNumber == 2 && offer.episodeNumber == 1)
        #expect(offer.title.contains("Renewal") && offer.savedFile?.downloadID == "premiere")
        let (stream, resume) = try await fx.prepare(offer)
        #expect(stream.streamURL.standardizedFileURL == chosen.standardizedFileURL)
        #expect(PlaybackSessionScope.downloadsOnly.admits(stream))
        #expect(resume?.position(for: stream, episodeID: offer.episodeId) == 73.25)
        #expect(try await fx.database.fetchWatchHistory().map(\.id) == [saved.id, completion.id])
        #expect(fx.app.activePlayerSession == nil)
    }

    #if !VPSTUDIO_OFFLINE_SEASON_BASELINE
    #if !VPSTUDIO_NEXT_SAVED_GUIDE_BASELINE
    @Test func downloadsGuideUsesTheVerifiedPremiereAndNeverPlaysOrRewritesHistory() async throws {
        let fx = try await fixture()
        defer { try? FileManager.default.removeItem(at: fx.directory) }
        let first = try await fx.saveCopy("premiere-a", for: fx.opener)
        let second = try await fx.saveCopy("premiere-b", for: fx.opener)
        let later = Episode(id: "episode-omdb-tt8821002", mediaId: fx.mediaID, seasonNumber: 2, episodeNumber: 2)
        try await fx.database.saveEpisodes([later])
        _ = try await fx.saveCopy("later", for: later)
        let before = try await fx.app.playerSavedEpisodes(mediaID: fx.mediaID, includesProgress: false)
        #expect(before.nextEpisode(from: fx.coordinate, playingID: fx.finale.id, verifiedNext: nil) == nil)
        let bookmark = try await fx.rememberBoundary()
        let proof = try #require(try await fx.offer())
        let group = try #require(before.nextEpisode(from: fx.coordinate, playingID: fx.finale.id, verifiedNext: proof))
        #expect(group.shortLabel == "S02E01" && group.title == "Renewal" && group.fileIDs == ["premiere-a", "premiere-b"])
        #expect(before.nextEpisode(from: fx.coordinate, playingID: fx.opener.id, verifiedNext: proof) == nil)
        var wrongPremiere = proof
        wrongPremiere.episodeId = later.id
        #expect(before.nextEpisode(from: fx.coordinate, playingID: fx.finale.id, verifiedNext: wrongPremiere) == nil)
        let bonus = Episode(id: "s1e10", mediaId: fx.mediaID, seasonNumber: 1, episodeNumber: 10)
        let laterOldSeasonFile = try await fx.saveCopy("bonus", for: bonus)
        let disprovingInventory = try await fx.app.playerSavedEpisodes(mediaID: fx.mediaID, includesProgress: false)
        #expect(disprovingInventory.nextEpisode(from: fx.coordinate, playingID: fx.finale.id, verifiedNext: proof) == nil)
        try FileManager.default.removeItem(at: laterOldSeasonFile)
        try FileManager.default.removeItem(at: first)
        try FileManager.default.removeItem(at: second)
        let after = try await fx.app.playerSavedEpisodes(mediaID: fx.mediaID, includesProgress: false)
        #expect(after.nextEpisode(from: fx.coordinate, playingID: fx.finale.id, verifiedNext: proof) == nil)
        #expect(try await fx.database.fetchWatchHistory().map(\.id) == [bookmark.id])
        #expect(fx.app.activePlayerSession == nil)
    }
    #endif

    @Test func aNewCachedEpisodeDisprovesTheOldFinaleEvenIfThePremiereFileIsIntact() async throws {
        let fx = try await fixture()
        defer { try? FileManager.default.removeItem(at: fx.directory) }
        let file = try await fx.saveCopy("premiere", for: fx.opener)
        _ = try await fx.rememberBoundary()
        let offer = try #require(try await fx.offer())
        #expect(offer.retainedSeasonBoundary?.predecessorID == fx.finale.id)
        try await fx.database.saveEpisodes([Episode(id: "episode-omdb-tt8820009", mediaId: fx.mediaID,
            seasonNumber: 1, episodeNumber: 9, title: "Bonus finale")])
        #expect(try await fx.offer() == nil)
        await #expect(throws: PlayerEpisodeContinuationError.retainedSeasonBoundaryChanged) {
            try await fx.prepare(offer)
        }
        #expect(FileManager.default.fileExists(atPath: file.path) && fx.app.activePlayerSession == nil)
    }

    @Test func anUnrelatedPositionOrGuestModeCannotReuseTheStoredBoundary() async throws {
        let fx = try await fixture()
        defer { try? FileManager.default.removeItem(at: fx.directory) }
        _ = try await fx.saveCopy("premiere", for: fx.opener)
        _ = try await fx.rememberBoundary()
        #expect(try await fx.offer(episodeID: fx.opener.id) == nil)
        let offer = try #require(try await fx.offer())
        try await fx.app.settingsManager.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        #expect(try await fx.offer() == nil)
        await #expect(throws: PlayerEpisodeContinuationError.retainedSeasonBoundaryChanged) {
            try await fx.prepare(offer)
        }
    }

    @Test func thePremiereNeverSilentlySelectsAnEditionOrJumpsPastAMissingCopy() async throws {
        let fx = try await fixture()
        defer { try? FileManager.default.removeItem(at: fx.directory) }
        let chosen = try await fx.saveCopy("first-cut", for: fx.opener)
        let second = try await fx.saveCopy("second-cut", for: fx.opener)
        let later = Episode(id: "episode-omdb-tt8821002", mediaId: fx.mediaID, seasonNumber: 2, episodeNumber: 2, title: "Later")
        try await fx.database.saveEpisodes([later])
        _ = try await fx.saveCopy("later", for: later)
        _ = try await fx.rememberBoundary()
        let ambiguous = try #require(try await fx.offer())
        #expect(ambiguous.needsDownloadChoice && ambiguous.savedFile == nil)
        #expect(ambiguous.downloadCoordinate?.season == 2 && ambiguous.downloadCoordinate?.episode == 1)
        try FileManager.default.removeItem(at: second)
        let one = try #require(try await fx.offer())
        #expect(one.savedFile?.downloadID == "first-cut" && !one.needsDownloadChoice)
        try FileManager.default.removeItem(at: chosen)
        #expect(try await fx.offer() == nil)
        await #expect(throws: PlayerSavedEpisodeError.fileUnavailableInDownloadsOnly) {
            try await fx.prepare(one)
        }
    }
    #endif
}
