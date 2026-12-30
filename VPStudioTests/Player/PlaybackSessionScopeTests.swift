import Foundation
import Testing
@testable import VPStudio

@Suite("Downloads-only playback scope")
@MainActor
struct PlaybackSessionScopeTests {
    @Test func scopeRequiresFileTransportAndLocalIdentityAndSuppressesOnlineArtwork() {
        let scope = PlaybackSessionScope.downloadsOnly
        var local = Fixtures.stream(url: "file:///sandbox/Downloads/demo.mp4")
        local.debridService = "local"
        var remote = Fixtures.stream(url: "https://example.test/demo.mp4")
        remote.debridService = "local"
        let loopback = Fixtures.stream(url: "http://127.0.0.1:9116/movie.m3u8")
        #expect(scope.admits(local))
        #expect(!scope.admits(remote))
        #expect(!scope.admits(loopback))
        #expect(!scope.admits(Fixtures.stream(url: "file:///sandbox/movie.mp4")))
        #expect(!scope.allowsOnlineFeatures)
        #expect(scope.artworkPath("/poster.jpg") == nil)
        #expect(PlaybackSessionScope.standard.admits(remote))
        #expect(PlaybackSessionScope.standard.artworkPath("/poster.jpg") == "/poster.jpg")
    }

    @Test func scopeSurvivesSceneRemountAndBlocksOnlineSourceRecovery() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let app = AppState(database: db, secretStore: TestSecretStore())
        var source = Fixtures.stream(url: "file:///sandbox/Downloads/demo.mp4")
        source.debridService = "local"
        let next = PlayerSessionRequest.NextEpisodeCandidate(episodeId: "s2e3", seasonNumber: 2, episodeNumber: 3, title: "Next")
        var request = PlayerSessionRequest(stream: source, mediaTitle: "Night Shift", mediaId: "series-tmdb-912001",
            episodeId: "s2e2", nextEpisode: next)
        request.playbackScope = .downloadsOnly
        app.activePlayerSession = request
        #expect(!app.requestCurrentSourceRecovery(sessionID: request.id, episodeID: request.episodeId))
        #expect(!app.requestEpisodeSourceSelection(sessionID: request.id, next: next))
        #expect(!app.retainContinuedPlayerEpisode(sessionID: request.id, episode: next,
            stream: Fixtures.stream(url: "https://example.test/other.mp4")))
        #expect(app.episodeSourceSelection == nil)
        #expect(app.activePlayerSession?.episodeId == "s2e2")

        let archived = try JSONEncoder().encode(request)
        #expect((try JSONSerialization.jsonObject(with: archived) as? [String: String])?.keys.sorted() == ["id"])
        let redacted = try JSONDecoder().decode(PlayerSessionRequest.self, from: archived)
        #expect(redacted.isTransportRedactedRestoration)
        let remounted = PlayerSceneSessionState(requestID: redacted.id, activeSession: app.activePlayerSession)
        #expect(remounted.resolve(activeSession: nil)?.playbackScope == .downloadsOnly)
        #expect(remounted.resolve(activeSession: nil)?.stream.streamURL == source.streamURL)
        let cold = PlayerSceneSessionState(requestID: redacted.id, activeSession: redacted)
        #expect(cold.resolve(activeSession: nil) == nil)
    }

    @Test func changingPrivacyModeWhilePlayingUpdatesCatalogTranslationAndSourceChoices() {
        var session = PlayerNetworkAccess(scope: .standard, mode: .standard)
        #expect(session.canFindSources && session.canTranslate)
        #expect(session.allowsCatalog(.openSubtitles, playbackHost: nil))
        session.mode = .offline
        #expect(!session.canFindSources && !session.canTranslate)
        #expect(!session.allowsCatalog(.openSubtitles, playbackHost: "192.168.1.20"))
        #expect(!session.allowsCatalog(.yawfStream, playbackHost: nil))
        #expect(!session.allowsCatalog(.yawfStream, playbackHost: "outside.example"))
        #expect(session.allowsCatalog(.yawfStream, playbackHost: "media.local"))
        #expect(session.allowsCatalog(.yawfStream, playbackHost: "192.168.1.20"))
        session.mode = .fullLocal
        #expect(session.canFindSources && !session.canTranslate)
        #expect(session.allowsCatalog(.openSubtitles, playbackHost: nil))
        session.mode = .standard
        #expect(session.canFindSources && session.canTranslate)
        #expect(session.allowsCatalog(.openSubtitles, playbackHost: nil))
        #expect(session.allowsCatalog(.yawfStream, playbackHost: "outside.example"))
    }

    @Test(arguments: [PlaybackSessionScope.downloadsOnly, .serverHistory, .cloudTransfer])
    func privacyChangesNeverWidenARestrictedSession(scope: PlaybackSessionScope) {
        for mode in NetworkMode.allCases {
            let session = PlayerNetworkAccess(scope: scope, mode: mode)
            #expect(!session.canFindSources && !session.canTranslate)
            #expect(!session.allowsCatalog(.openSubtitles, playbackHost: nil))
            #expect(!session.allowsCatalog(.yawfStream, playbackHost: "media.local"))
        }
    }

    @Test func onlinePlayerEntryPointsAreGuardedWithoutRemovingFileImportOrHistory() throws {
        let repo = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let path = repo.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift")
        let code = try String(contentsOf: path, encoding: .utf8)
        for name in ["scheduleAutomaticSubtitleLoad", "performAutomaticSubtitleLoad", "refreshSubtitleCatalog",
                     "scheduleSubtitleDownload", "downloadAndSelectSubtitle",
                     "refreshedStreamLinkAfterEngineExhaustionIfNeeded", "enqueueScrobbleOperation"] {
            let entry = try #require(code.range(of: "private func \(name)("))
            _ = try #require(code[entry.upperBound...].firstIndex(of: "{"))
        }
        #expect(code.contains("if allowsOnlinePlaybackFeatures { appState.scheduleTraktSyncAfterLocalMutation() }"))
        #expect(code.contains("try await database.saveWatchHistory(history, catalogEpisode: catalogEpisode"))
        #expect(code.contains("PlayerSubtitleFileImportSection("))
    }
}
