import Foundation
import GRDB
import Testing
@testable import VPStudio

@MainActor
@Suite("External playback preserves saved position and access")
struct PreferredExternalPlaybackHandoffTests {
    @Test func newPublicStreamUsesThePreferredAppAndKeepsTheURLIntact() async {
        let fixture = Fixture()
        let accepted = await fixture.attempt()
        #expect(accepted)
        #expect(fixture.calls == ["settings", "checkpoint", "validate", "open"])
        let params = fixture.opened.first.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems }
        #expect(params == [URLQueryItem(name: "url", value: fixture.stream.streamURL.absoluteString)])
    }

    @Test func explicitResumeNeverConsultsExternalSettingsOrOpensTheOtherApp() async {
        let fixture = Fixture()
        let accepted = await fixture.attempt(isExplicitResume: true)
        #expect(!accepted)
        #expect(fixture.calls.isEmpty)
    }

    @Test func ordinaryPlayWithPersistedPositionStaysInVPStudio() async {
        let fixture = Fixture()
        fixture.hasSavedPosition = true
        let accepted = await fixture.attempt()
        #expect(!accepted)
        #expect(fixture.calls == ["settings", "checkpoint"])
    }

    @Test func unreadableHistoryDoesNotStartAnExternalAppAtZero() async {
        let fixture = Fixture()
        fixture.checkpointFails = true
        let accepted = await fixture.attempt()
        #expect(!accepted)
        #expect(fixture.calls == ["settings", "checkpoint"])
    }

    @Test func pendingMovieSaveBlocksExternalHandoffBothBeforeAndAfterCommit() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let movie = "movie-imdb-tt1234567"
        let checkpoint = WatchHistory(id: "closing", mediaId: movie, title: "Movie", progress: 127.5,
                                      duration: 1800, watchedAt: Date(), isCompleted: false)
        let queue = PlaybackCheckpointQueue(readTimeout: .milliseconds(200))
        let (gate, release) = AsyncStream<Void>.makeStream()
        let saving = queue.enqueue(checkpoint: .init(mediaID: movie, episodeID: nil)) {
            for await _ in gate {}
            guard !Task.isCancelled else { return }
            do { try await database.saveWatchHistory(checkpoint) }
            catch { Issue.record(error) }
        }
        let safety = Task {
            try await Task.sleep(for: .seconds(2))
            release.finish()
        }
        defer { safety.cancel(); release.finish() }

        let fixture = Fixture()
        var unavailable = false
        var position: TimeInterval?
        fixture.checkpointLookup = {
            do {
                let history = try await PlaybackResumeCheckpointLookup.history(
                    in: database, mediaID: movie, episodeID: nil, catalogEpisode: nil, afterSubmittedWrites: queue)
                position = WatchProgressResumePolicy.resumeTime(for: history)
                return position != nil
            } catch ContinueWatchingResumeError.historyUnavailable {
                unavailable = true
                throw ContinueWatchingResumeError.historyUnavailable
            }
        }
        let first = await fixture.attempt()
        #expect(!first && unavailable && !saving.isCancelled)
        #expect(fixture.calls == ["settings", "checkpoint"])
        release.finish()
        await saving.value
        let second = await fixture.attempt()
        #expect(!second && position == 127.5)
        #expect(fixture.calls == ["settings", "checkpoint", "settings", "checkpoint"])
        #expect(fixture.opened.isEmpty)
    }

    @Test func headersConfiguredServerAndLocalDownloadsCannotUseURLOnlyHandoff() async {
        let fixture = Fixture()
        var needsHeaders = fixture.stream
        needsHeaders.requestHeaders = ["Referer": "https://provider.example.com/"]
        var server = fixture.stream
        server.isTrustedConfiguredServerURL = true
        var download = fixture.stream
        download.streamURL = URL(fileURLWithPath: "/fixture/download.mp4")
        for stream in [needsHeaders, server, download] {
            fixture.stream = stream
            let accepted = await fixture.attempt()
            #expect(!accepted)
        }
        #expect(fixture.calls.isEmpty)
    }

    @Test func noCheckpointIOMakesTheBuiltInDefaultFast() async {
        let fixture = Fixture()
        fixture.preference = ExternalPlayerPreference(app: .builtIn)
        let accepted = await fixture.attempt()
        #expect(!accepted)
        #expect(fixture.calls == ["settings"])
    }

    @Test func staleRouteOrNewPlayerAfterAwaitDoesNotHandOff() async {
        for stage in ["settings", "checkpoint", "validate"] {
            let fixture = Fixture()
            fixture.invalidatedAt = stage
            let accepted = await fixture.attempt()
            #expect(!accepted)
            #expect(fixture.calls.last == stage)
            #expect(fixture.opened.isEmpty)
        }
    }

    @Test func rejectedDestinationAndDeclinedAppFallBackWithoutSendingAnotherRequest() async {
        let unsafe = Fixture()
        unsafe.destinationAllowed = false
        let destinationAccepted = await unsafe.attempt()
        #expect(!destinationAccepted)
        #expect(unsafe.calls == ["settings", "checkpoint", "validate"])

        let declined = Fixture()
        declined.appAccepts = false
        let appAccepted = await declined.attempt()
        #expect(!appAccepted)
        #expect(declined.opened.count == 1)
    }

    @Test func cancellationBeforeOSHandoffCannotOpenTheOtherApp() async {
        let fixture = Fixture()
        fixture.cancelsDuringValidation = true
        let task = Task { await fixture.attempt() }
        let accepted = await task.value
        #expect(!accepted)
        #expect(fixture.calls == ["settings", "checkpoint", "validate"])
        #expect(fixture.opened.isEmpty)
    }

    @Test func persistedEpisodeAliasProtectsTheRightCheckpointOnly() async throws {
        let database = try DatabaseManager(inMemoryNamed: "external-resume-\(UUID().uuidString)")
        try await database.migrate()
        let show = "series-tmdb-523"
        let opaque = "episode-omdb-tt1234567"
        let storedEpisode = Episode(id: opaque, mediaId: show, seasonNumber: 2, episodeNumber: 4,
                                    title: "The Crossing", overview: nil, airDate: nil, stillPath: nil, runtime: nil)
        let checkpoint = WatchHistory(id: "watching", mediaId: show, episodeId: opaque, title: "The Crossing",
                                      progress: 54.25, duration: 1800, watchedAt: Date(timeIntervalSince1970: 1_700_000_000),
                                      isCompleted: false)
        try await database.writeInTransaction { db in
            try storedEpisode.save(db)
            try checkpoint.save(db)
        }

        let continuing = Fixture()
        continuing.checkpointLookup = {
            let history = try await PlaybackResumeCheckpointLookup.history(
                in: database, mediaID: show, episodeID: "\(show)-s02e04", catalogEpisode: nil)
            #expect(history?.episodeId == opaque)
            #expect(WatchProgressResumePolicy.resumeTime(for: history) == 54.25)
            return WatchProgressResumePolicy.resumeTime(for: history) != nil
        }
        let continuingHandoff = await continuing.attempt()
        #expect(!continuingHandoff)
        #expect(continuing.opened.isEmpty)

        let otherEpisode = Fixture()
        otherEpisode.checkpointLookup = {
            let history = try await PlaybackResumeCheckpointLookup.history(
                in: database, mediaID: show, episodeID: "\(show)-s02e05", catalogEpisode: nil)
            #expect(history == nil)
            return WatchProgressResumePolicy.resumeTime(for: history) != nil
        }
        let newHandoff = await otherEpisode.attempt()
        #expect(newHandoff)
        #expect(otherEpisode.opened.count == 1)
    }

    @Test func explicitResumeEntryPointsAndPlayerUseTheSharedBoundary() throws {
        let discover = try source("VPStudio/Views/Windows/Discover/DiscoverView.swift")
        let library = try source("VPStudio/Views/Windows/Library/LibraryView.swift")
        let detail = try source("VPStudio/Views/Windows/Detail/DetailView.swift")
        let player = try source("VPStudio/Views/Windows/Player/PlayerView.swift")
        #expect(!discover.contains("ExternalPlayerRouting.launchURL"))
        #expect(!library.contains("ExternalPlayerRouting.launchURL"))
        #expect(discover.contains("case .success(.some(let request)) where appState.activePlayerSession == nil:"))
        #expect(library.contains("let request = try await appState.resolveContinueWatchingSession"))
        let begin = try #require(detail.range(of: "private func beginInitialPlayback"))
        let end = try #require(detail.range(of: "case .savedResumeFailed", range: begin.upperBound..<detail.endIndex))
        let resume = detail[begin.upperBound..<end.lowerBound]
        #expect(resume.contains("func ownsResume() -> Bool { canContinueInitialPlayback() && vm.primaryPlaybackIdentity == identity }"))
        #expect(resume.contains("await vm.resolvePrimaryPlaybackSource(isExplicitResume: true, historyCommitFence: fence)\n        guard ownsResume()"))
        let launches = resume.components(separatedBy: "await openPlayer(").dropFirst()
        #expect(launches.count == 3)
        for launch in launches {
            #expect(launch.contains("isExplicitResume: true"))
            #expect(launch.contains("canOpen: ownsResume"))
        }
        #expect(resume.contains("confirmedResumePosition: position"))
        #expect(detail.contains("let resumesInVPStudio = isExplicitResume || sourceRecovery != nil"))
        let handoff = try #require(detail.range(of: "await PreferredExternalPlaybackHandoff.attempt("))
        #expect(detail[handoff.upperBound...].contains("isExplicitResume: resumesInVPStudio"))
        #expect(detail[handoff.upperBound...].contains("PlaybackResumeCheckpointLookup.history("))
        #expect(player.contains("PlaybackResumeCheckpointLookup.history("))
    }

    private func source(_ relative: String) throws -> String {
        let root = TestSourceTree.url(#filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(relative), encoding: .utf8)
    }
}

@MainActor
private final class Fixture {
    var stream = StreamInfo(
        streamURL: URL(string: "https://media.example.com/video.mp4?token=fixture&track=en")!,
        quality: .hd1080p, codec: .h264, audio: .aac, source: .webDL, hdr: .sdr,
        fileName: "fixture.mp4", sizeBytes: nil, debridService: "Fixture")
    var preference = ExternalPlayerPreference(app: .infuse)
    var hasSavedPosition = false
    var checkpointLookup: (() async throws -> Bool)?
    var checkpointFails = false
    var invalidatedAt: String?
    var cancelsDuringValidation = false
    var destinationAllowed = true
    var appAccepts = true
    var calls: [String] = []
    var opened: [URL] = []
    private var isCurrent = true

    private func record(_ stage: String) {
        calls.append(stage)
        if stage == invalidatedAt { isCurrent = false }
    }

    func attempt(isExplicitResume: Bool = false) async -> Bool {
        await PreferredExternalPlaybackHandoff.attempt(
            stream: stream, isExplicitResume: isExplicitResume,
            ownsLaunch: { isCurrent },
            loadPreference: {
                record("settings")
                return preference
            },
            hasSavedPosition: {
                record("checkpoint")
                if checkpointFails { throw CocoaError(.fileReadUnknown) }
                if let checkpointLookup { return try await checkpointLookup() }
                return hasSavedPosition
            },
            prepareURL: { url, preference in
                record("validate")
                if cancelsDuringValidation { withUnsafeCurrentTask { $0?.cancel() } }
                return ExternalPlayerRouting.launchURL(for: url, preference: preference,
                                                       destinationPolicy: { _ in destinationAllowed })
            },
            openURL: { url in
                record("open")
                opened.append(url)
                return appAccepts
            }
        )
    }
}
