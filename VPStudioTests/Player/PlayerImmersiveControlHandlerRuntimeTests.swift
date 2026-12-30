#if os(visionOS)
import AVFoundation
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

/// Its own in-memory store with no indexers: a Play Next lookup here used to
/// search the shared test-host database's public indexers (torrentio, apibay).
@MainActor
private func isolatedPlayerAppState() async throws -> AppState {
    let database = try DatabaseManager(inMemoryNamed: "player-runtime-\(UUID().uuidString)")
    try await database.migrate()
    return AppState(database: database, secretStore: TestSecretStore(),
                    indexerManager: IndexerManager(database: database, indexers: [], hasInitialized: true),
                    testHooks: .init())
}

@MainActor
@Suite("PlayerView Immersive Control Handler Runtime", .serialized)
struct PlayerImmersiveControlHandlerRuntimeTests {
    @Test func playerViewReceivesEveryImmersiveControlNotificationOnVisionOS() async throws {
        let stream = StreamInfo(
            streamURL: URL(string: "https://cdn.example.com/vision-player-controls.mp4")!,
            quality: .hd1080p,
            codec: .h264,
            audio: .aac,
            source: .webDL,
            hdr: .sdr,
            fileName: "Vision.Player.Controls.1080p.mp4",
            sizeBytes: 1_024,
            debridService: "fixture"
        )
        let appState = try await isolatedPlayerAppState()
        let engine = VPPlayerEngine()
        engine.currentTime = 55
        engine.duration = 200
        engine.chapters = [
            VPPlayerEngine.ChapterInfo(id: 0, title: "Opening", startTime: 0, endTime: 100),
            VPPlayerEngine.ChapterInfo(id: 1, title: "Middle", startTime: 100, endTime: 200),
        ]
        let probe = ImmersiveControlEventProbe()

        let hosted = try hostPlayerImmersiveControlWindow(
            PlayerView(
                stream: stream,
                mediaTitle: "Vision Player Controls",
                mediaId: "vision-player-controls",
                sessionID: UUID(),
                initialPlaybackState: .playing,
                initialActiveEngine: nil,
                disablesAutomaticTasks: true,
                onImmersiveControlEvent: { probe.record($0) }
            )
            .environment(appState)
            .environment(engine)
            .environment(CinemaSettings(loadPersisted: false))
            .frame(width: 980, height: 620)
        )
        defer { tearDownPlayerImmersiveControlWindow(hosted.window) }

        hosted.host.view.setNeedsLayout()
        hosted.host.view.layoutIfNeeded()
        spinPlayerRuntimeLoop(for: 0.12)

        appState.immersiveSpaceDidAppear(.cinemaEnvironment)
        let notifications: [(Notification.Name, Any?)] = [
            (.immersiveTapCatcherDidFire, nil),
            (.immersiveControlSeekBack, nil),
            (.immersiveControlSeekForward, nil),
            (.immersiveControlSeekToTime, ImmersiveTimelineSeek(sourceRevision: UUID(), time: 10)),
            (.immersiveControlSeekToTime, NSNumber(value: 20)),
            (.immersiveControlSeekToTime, ImmersiveTimelineSeek(sourceRevision: engine.immersiveTimelineRevision, time: 84.25)),
            (.immersiveControlTogglePlayPause, nil),
            (.immersiveControlPreviousChapter, nil),
            (.immersiveControlNextChapter, nil),
            (.immersiveControlCycleRate, nil),
            (.immersiveControlToggleSubtitles, nil),
            (.immersiveControlToggleAudio, nil),
            (.immersiveControlRequestEnvironmentSwitch, nil),
            (.immersiveControlDismiss, nil),
        ]

        for (name, object) in notifications {
            NotificationCenter.default.post(name: name, object: object)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))

        #expect(probe.events == [
            .toggleControls,
            .seekBack,
            .seekForward,
            .seekToTime(84.25),
            .togglePlayPause,
            .previousChapter,
            .nextChapter,
            .cycleRate,
            .toggleSubtitles,
            .toggleAudio,
            .requestEnvironmentSwitch,
            .dismiss,
        ])
        #expect(engine.currentTime >= 0)
        #expect(hosted.host.view.bounds.width > 0)
    }
}

@MainActor
@Suite("PlayerView Autoplay Control Handler Runtime", .serialized)
struct PlayerAutoplayControlHandlerRuntimeTests {
    @Test(arguments: [false, true])
    func replayClearsThePreviousPassAndRearmsManualUpNext(wasCancelled: Bool) async throws {
        let appState = try await isolatedPlayerAppState()
        // These cases drive the AVPlayer hooks; KSPlayer Direct is the unsaved default.
        try await appState.settingsManager.setString(key: SettingsKeys.playerPlaybackMode, value: PlayerPlaybackMode.apple.rawValue)
        try await appState.settingsManager.setBool(key: SettingsKeys.autoPlayNext, value: false)
        let engine = VPPlayerEngine()
        let probe = AutoplayRuntimeProbe()
        let player = AVPlayer()
        let observer = AVTimeObserverRuntimeProbe()
        let stream = makeAutoplayStream()
        let sessionID = UUID()
        appState.activePlayerSession = PlayerSessionRequest(
            id: sessionID, stream: stream, mediaTitle: "Replay", mediaId: "replay-runtime"
        )
        let hosted = try hostPlayerImmersiveControlWindow(
            PlayerView(
                stream: stream, mediaTitle: "Replay", mediaId: "replay-runtime",
                episodeId: "s1e1", nextEpisode: makeNextEpisode(), sessionID: sessionID,
                onAutoplayRuntimeEvent: { probe.record($0) },
                prepareAVPlayerSessionOverride: { stream in
                    PreparedPlaybackSession(engineKind: .avPlayer, streamURL: stream.streamURL,
                                            avPlayer: player, playbackSession: nil, playbackRequest: nil)
                },
                waitUntilAVPlayerReadyOverride: { _, onState in onState(.playing, nil) },
                avTimeObserverHooks: PlayerViewAVTimeObserverHooks(
                    addPeriodicTimeObserver: { _, _, callback in
                        observer.capture(callback)
                        return observer.token
                    },
                    removeTimeObserver: { _, token in observer.remove(token) }
                )
            )
            .environment(appState)
            .environment(engine)
            .environment(CinemaSettings(loadPersisted: false))
            .frame(width: 980, height: 620)
        )
        defer { tearDownPlayerImmersiveControlWindow(hosted.window) }
        await waitForPlayerRuntimeAsync(timeout: 2) { observer.hasCallback() }
        #expect(observer.hasCallback())

        NotificationCenter.default.post(name: .playerAutoplayControlProgress, object: nil, userInfo: [
            PlayerAutoplayControlNotificationKey.currentTime: TimeInterval(95),
            PlayerAutoplayControlNotificationKey.duration: TimeInterval(100),
        ])
        await waitForPlayerRuntimeMainActor { probe.snapshots.last?.isShowingAutoPlayNextPrompt == true }
        #expect(probe.snapshots.last?.isShowingAutoPlayNextPrompt == true)
        if wasCancelled {
            NotificationCenter.default.post(name: .playerAutoplayControlCancel, object: nil)
            #expect(probe.snapshots.last?.didCancelAutoPlayNextPrompt == true)
        }

        engine.currentTime = 100
        engine.duration = 100
        engine.hasPlaybackEnded = true
        engine.isPlaying = false
        let beforeReplay = probe.snapshots.count
        NotificationCenter.default.post(name: .immersiveControlTogglePlayPause, object: nil)
        #expect(engine.currentTime == 0)
        #expect(!engine.hasPlaybackEnded)
        #expect(probe.snapshots.count > beforeReplay)
        #expect(probe.snapshots.last == PlayerAutoplayRuntimeSnapshot(
            didRequestAutoplayNext: false, didCancelAutoPlayNextPrompt: false,
            isShowingAutoPlayNextPrompt: false, isResolvingAutoPlayNextEpisode: false,
            countdownRemaining: PlayerAutoplayNextPolicy.countdownDurationSeconds
        ))

        NotificationCenter.default.post(name: .playerAutoplayControlProgress, object: nil, userInfo: [
            PlayerAutoplayControlNotificationKey.currentTime: TimeInterval(95),
            PlayerAutoplayControlNotificationKey.duration: TimeInterval(100),
        ])
        await waitForPlayerRuntimeMainActor { probe.snapshots.last?.isShowingAutoPlayNextPrompt == true }
        #expect(probe.snapshots.last?.isShowingAutoPlayNextPrompt == true)
        #expect(probe.snapshots.last?.didCancelAutoPlayNextPrompt == false)
        #expect(probe.snapshots.last?.isResolvingAutoPlayNextEpisode == false)
        NotificationCenter.default.post(name: .playerAutoplayControlCancel, object: nil)
    }

    @Test func playerViewAutoplayNotificationsDrivePlayNowAndCancelBranches() async throws {
        let appState = try await isolatedPlayerAppState()
        try await appState.settingsManager.setBool(key: SettingsKeys.autoPlayNext, value: true)
        let probe = AutoplayRuntimeProbe()

        let hosted = try hostPlayerImmersiveControlWindow(
            PlayerView(
                stream: makeAutoplayStream(),
                mediaTitle: "Autoplay Runtime",
                mediaId: "autoplay-runtime",
                episodeId: "s1e1",
                nextEpisode: makeNextEpisode(),
                sessionID: UUID(),
                initialPlaybackState: .playing,
                initialIsShowingAutoPlayNextPrompt: true,
                initialAutoPlayNextCountdownRemaining: 4,
                disablesAutomaticTasks: true,
                onAutoplayRuntimeEvent: { probe.record($0) }
            )
            .environment(appState)
            .environment(VPPlayerEngine())
            .environment(CinemaSettings(loadPersisted: false))
            .frame(width: 980, height: 620)
        )
        defer { tearDownPlayerImmersiveControlWindow(hosted.window) }

        hosted.host.view.setNeedsLayout()
        hosted.host.view.layoutIfNeeded()
        spinPlayerRuntimeLoop(for: 0.12)

        NotificationCenter.default.post(name: .playerAutoplayControlPlayNow, object: nil)
        runPlayerRuntimeLoop(until: {
            probe.snapshots.contains { $0.isResolvingAutoPlayNextEpisode }
        })
        await waitForPlayerRuntimeMainActor(timeout: 5) {
            probe.snapshots.last.map {
                $0.didRequestAutoplayNext &&
                $0.isShowingAutoPlayNextPrompt &&
                !$0.isResolvingAutoPlayNextEpisode
            } ?? false
        }
        #expect(probe.snapshots.last?.isShowingAutoPlayNextPrompt == true)
        #expect(probe.snapshots.last?.isResolvingAutoPlayNextEpisode == false)

        let attemptsBeforeRetry = probe.snapshots.filter { $0.isResolvingAutoPlayNextEpisode }.count
        NotificationCenter.default.post(name: .playerAutoplayControlPlayNow, object: nil)
        await waitForPlayerRuntimeMainActor(timeout: 5) {
            probe.snapshots.filter { $0.isResolvingAutoPlayNextEpisode }.count > attemptsBeforeRetry &&
            probe.snapshots.last?.isResolvingAutoPlayNextEpisode == false
        }
        #expect(probe.snapshots.filter { $0.isResolvingAutoPlayNextEpisode }.count > attemptsBeforeRetry)
        #expect(probe.snapshots.last?.isShowingAutoPlayNextPrompt == true)

        NotificationCenter.default.post(name: .playerAutoplayControlCancel, object: nil)
        runPlayerRuntimeLoop(until: {
            probe.snapshots.contains {
                $0.didCancelAutoPlayNextPrompt &&
                !$0.isShowingAutoPlayNextPrompt
            }
        })

        #expect(probe.events.contains(.playNowRequested))
        #expect(probe.events.contains(.cancelRequested))
        #expect(probe.snapshots.contains { $0.countdownRemaining == 0 && $0.didRequestAutoplayNext })
        #expect(probe.snapshots.contains { $0.isResolvingAutoPlayNextEpisode })
        #expect(probe.snapshots.contains { $0.didCancelAutoPlayNextPrompt && !$0.isShowingAutoPlayNextPrompt })
    }

    @Test func disabledAutoplayOffersManualNextWithoutStartingResolution() async throws {
        let appState = try await isolatedPlayerAppState()
        try await appState.settingsManager.setBool(key: SettingsKeys.autoPlayNext, value: false)
        let probe = AutoplayRuntimeProbe()

        let hosted = try hostPlayerImmersiveControlWindow(
            PlayerView(
                stream: makeAutoplayStream(),
                mediaTitle: "Autoplay Progress",
                mediaId: "autoplay-progress",
                episodeId: "s1e1",
                nextEpisode: makeNextEpisode(),
                sessionID: UUID(),
                initialPlaybackState: .playing,
                disablesAutomaticTasks: true,
                onAutoplayRuntimeEvent: { probe.record($0) }
            )
            .environment(appState)
            .environment(VPPlayerEngine())
            .environment(CinemaSettings(loadPersisted: false))
            .frame(width: 980, height: 620)
        )
        defer { tearDownPlayerImmersiveControlWindow(hosted.window) }

        hosted.host.view.setNeedsLayout()
        hosted.host.view.layoutIfNeeded()
        spinPlayerRuntimeLoop(for: 0.12)

        NotificationCenter.default.post(
            name: .playerAutoplayControlProgress,
            object: nil,
            userInfo: [
                PlayerAutoplayControlNotificationKey.currentTime: TimeInterval(95),
                PlayerAutoplayControlNotificationKey.duration: TimeInterval(100),
            ]
        )
        await waitForPlayerRuntimeMainActor {
            probe.snapshots.last.map {
                $0.didRequestAutoplayNext &&
                $0.isShowingAutoPlayNextPrompt &&
                !$0.isResolvingAutoPlayNextEpisode
            } ?? false
        }

        #expect(probe.events.contains(.progressObserved(currentTime: 95, duration: 100)))
        #expect(probe.snapshots.contains { $0.didRequestAutoplayNext })
        #expect(probe.snapshots.contains { $0.isShowingAutoPlayNextPrompt })
        #expect(!probe.snapshots.contains { $0.isResolvingAutoPlayNextEpisode })

        NotificationCenter.default.post(name: .playerAutoplayControlPlayNow, object: nil)
        runPlayerRuntimeLoop(until: { probe.snapshots.contains { $0.isResolvingAutoPlayNextEpisode } })
        #expect(probe.events.contains(.playNowRequested))
        #expect(probe.snapshots.contains { $0.isResolvingAutoPlayNextEpisode })
        NotificationCenter.default.post(name: .playerAutoplayControlCancel, object: nil)
        runPlayerRuntimeLoop(until: {
            probe.snapshots.contains { $0.didCancelAutoPlayNextPrompt && !$0.isResolvingAutoPlayNextEpisode }
        })
        #expect(probe.snapshots.contains {
            $0.didCancelAutoPlayNextPrompt && !$0.isShowingAutoPlayNextPrompt && !$0.isResolvingAutoPlayNextEpisode
        })
    }
}

@MainActor
@Suite("PlayerView Subtitle Control Handler Runtime", .serialized)
struct PlayerSubtitleControlHandlerRuntimeTests {
    @Test func activeSessionInvalidationRequestsCloseWhileSubtitlePickerIsPresented() async throws {
        let stream = makeAutoplayStream()
        let request = PlayerSessionRequest(
            stream: stream,
            mediaTitle: "Modal Invalidation",
            mediaId: "modal-invalidation"
        )
        let appState = try await isolatedPlayerAppState()
        appState.activePlayerSession = request
        let engine = VPPlayerEngine()
        var didRequestClose = false

        let hosted = try hostPlayerImmersiveControlWindow(
            PlayerView(
                stream: stream,
                mediaTitle: request.mediaTitle,
                mediaId: request.mediaId,
                sessionID: request.id,
                sessionRequest: request,
                initialIsShowingSubtitlePicker: true,
                disablesAutomaticTasks: true,
                onCloseRequested: { didRequestClose = true }
            )
            .environment(appState)
            .environment(engine)
            .environment(CinemaSettings(loadPersisted: false))
            .frame(width: 980, height: 620)
        )
        defer { tearDownPlayerImmersiveControlWindow(hosted.window) }

        spinPlayerRuntimeLoop(for: 0.12)
        appState.activePlayerSession = nil
        runPlayerRuntimeLoop(until: { didRequestClose })

        #expect(didRequestClose)
    }

    @Test func playerViewHookedAVPreparationDrivesObserverAndCleanup() async throws {
        let stream = makeAutoplayStream()
        let sessionID = UUID()
        let appState = try await isolatedPlayerAppState()
        // These cases drive the AVPlayer hooks; KSPlayer Direct is the unsaved default.
        try await appState.settingsManager.setString(key: SettingsKeys.playerPlaybackMode, value: PlayerPlaybackMode.apple.rawValue)
        appState.activePlayerSession = PlayerSessionRequest(
            id: sessionID,
            stream: stream,
            mediaTitle: "Hooked AV Preparation",
            mediaId: "hooked-av-preparation"
        )
        let engine = VPPlayerEngine()
        let observerProbe = AVTimeObserverRuntimeProbe()
        let player = AVPlayer()

        let hosted = try hostPlayerImmersiveControlWindow(
            PlayerView(
                stream: stream,
                mediaTitle: "Hooked AV Preparation",
                mediaId: "hooked-av-preparation",
                sessionID: sessionID,
                disablesAutomaticTasks: false,
                prepareAVPlayerSessionOverride: { stream in
                    PreparedPlaybackSession(
                        engineKind: .avPlayer,
                        streamURL: stream.streamURL,
                        avPlayer: player,
                        playbackSession: nil,
                        playbackRequest: nil
                    )
                },
                waitUntilAVPlayerReadyOverride: { _, onState in
                    onState(.playing, "AVPlayer test hook is ready.")
                },
                avTimeObserverHooks: PlayerViewAVTimeObserverHooks(
                    addPeriodicTimeObserver: { _, _, callback in
                        observerProbe.capture(callback)
                        return observerProbe.token
                    },
                    removeTimeObserver: { _, token in
                        observerProbe.remove(token)
                    }
                )
            )
            .environment(appState)
            .environment(engine)
            .environment(CinemaSettings(loadPersisted: false))
            .frame(width: 980, height: 620)
        )

        defer {
            if hosted.window.rootViewController != nil { tearDownPlayerImmersiveControlWindow(hosted.window) }
        }
        await waitForPlayerRuntimeAsync(timeout: 10) {
            observerProbe.hasCallback()
        }
        try #require(observerProbe.hasCallback(), "Player preparation must register its observer before a clock tick is fired.")
        observerProbe.fire(CMTime(seconds: 2.5, preferredTimescale: 600))
        await waitForPlayerRuntimeMainActor(timeout: 2) {
            engine.currentTime == 2.5
        }
        #expect(engine.currentTime == 2.5)

        tearDownPlayerImmersiveControlWindow(hosted.window)
        runPlayerRuntimeLoop(until: { appState.activePlayerSession == nil })
        runPlayerRuntimeLoop(until: { observerProbe.didRemoveToken() }, timeout: 2)

        #expect(observerProbe.didRemoveToken())
        #expect(appState.activePlayerSession == nil)
    }

    @Test func playerViewHookedAVPreparationAutoLoadsSubtitlesWithInjectedService() async throws {
        let appState = try await isolatedPlayerAppState()
        // These cases drive the AVPlayer hooks; KSPlayer Direct is the unsaved default.
        try await appState.settingsManager.setString(key: SettingsKeys.playerPlaybackMode, value: PlayerPlaybackMode.apple.rawValue)

        let engine = VPPlayerEngine()
        var stream = makeAutoplayStream()
        stream.recoveryContext = StreamRecoveryContext(
            infoHash: "0123456789abcdef0123456789abcdef01234567",
            seasonNumber: 1,
            episodeNumber: 2
        )
        let service = PlayerSubtitleRuntimeService(
            searchResult: .success([
                makeSubtitle(id: "empty", fileName: "Autoload.Empty.en.vtt", fileId: 87, format: .vtt),
                makeSubtitle(id: "auto", fileName: "Autoload.Runtime.en.srt", fileId: 88, format: .srt),
            ]),
            downloadResult: .success(Self.fixtureSubtitleContent),
            downloadOverrides: [87: "WEBVTT\n\nNOTE No timed captions.\n"]
        )
        let probe = SubtitleRuntimeProbe()
        let player = AVPlayer()

        let hosted = try hostPlayerImmersiveControlWindow(
            PlayerView(
                stream: stream,
                mediaTitle: "Subtitle Autoload Runtime",
                mediaId: "tt7654321",
                episodeId: "s1e2",
                sessionID: UUID(),
                disablesAutomaticTasks: false,
                onSubtitleRuntimeEvent: { probe.record($0) },
                subtitleRuntimeSettings: PlayerSubtitleRuntimeSettings(
                    openSubtitlesAPIKey: "subtitle-key",
                    subtitleLanguage: "en",
                    subtitleAutoSearch: true
                ),
                prepareAVPlayerSessionOverride: { stream in
                    PreparedPlaybackSession(
                        engineKind: .avPlayer,
                        streamURL: stream.streamURL,
                        avPlayer: player,
                        playbackSession: nil,
                        playbackRequest: nil
                    )
                },
                waitUntilAVPlayerReadyOverride: { _, onState in
                    onState(.playing, "AVPlayer test hook is ready.")
                },
                avTimeObserverHooks: PlayerViewAVTimeObserverHooks(
                    addPeriodicTimeObserver: { _, _, _ in NSObject() },
                    removeTimeObserver: { _, _ in }
                ),
                subtitleServiceFactory: { _ in service }
            )
            .environment(appState)
            .environment(engine)
            .environment(CinemaSettings(loadPersisted: false))
            .frame(width: 980, height: 620)
        )
        defer { tearDownPlayerImmersiveControlWindow(hosted.window) }

        await waitForPlayerRuntimeAsync(timeout: 15) {
            await service.downloadFileIDs().count == 2
        }
        await waitForPlayerRuntimeMainActor(timeout: 15) {
            engine.selectedSubtitleTrack == 0 && engine.subtitlesEnabled
        }

        let requests = await service.searchRequests()
        #expect(requests.count == 1)
        #expect(await service.downloadFileIDs() == [87, 88])
        #expect(requests.allSatisfy { $0.imdbId == "tt7654321" })
        #expect(requests.allSatisfy { $0.tmdbId == nil })
        #expect(requests.allSatisfy { $0.query == nil })
        #expect(requests.allSatisfy { $0.languages == ["en"] })
        #expect(requests.allSatisfy { $0.season == 1 && $0.episode == 2 })
        #expect(engine.selectedSubtitleTrack == 0)
        #expect(engine.subtitlesEnabled)
        #expect(probe.snapshots.contains { $0.selectedSubtitleTrack == 0 && $0.subtitlesEnabled })
    }

    /// A search sends the title to a subtitle service. The other setting shows that the same player does search.
    @Test(.timeLimit(.minutes(2)), arguments: [SettingsKeys.subtitleAutoSearch, "fixture_other_setting"])
    func anUnreadAutoSearchSwitchSearchesNothing(unread: String) async throws {
        let appState = try await isolatedPlayerAppState()
        try await appState.settingsManager.setString(key: SettingsKeys.playerPlaybackMode, value: PlayerPlaybackMode.apple.rawValue)
        try await appState.settingsManager.setBool(key: SettingsKeys.subtitleAutoSearch, value: unread != SettingsKeys.subtitleAutoSearch)
        try await appState.settingsManager.setString(key: "fixture_other_setting", value: "1")
        try await appState.database.writeInTransaction { try $0.execute(sql: UnreadableSetting.away(unread)) }
        var stream = makeAutoplayStream()
        stream.recoveryContext = StreamRecoveryContext(
            infoHash: "0123456789abcdef0123456789abcdef01234567", seasonNumber: 1, episodeNumber: 2)
        let service = PlayerSubtitleRuntimeService(
            searchResult: .success([makeSubtitle(id: "auto", fileName: "Autoload.Runtime.en.srt", fileId: 88, format: .srt)]),
            downloadResult: .success(Self.fixtureSubtitleContent))
        let player = AVPlayer()
        let hosted = try hostPlayerImmersiveControlWindow(
            PlayerView(
                stream: stream, mediaTitle: "Subtitle Autoload Runtime", mediaId: "tt7654321", episodeId: "s1e2",
                sessionID: UUID(), disablesAutomaticTasks: false,
                subtitleRuntimeSettings: PlayerSubtitleRuntimeSettings(openSubtitlesAPIKey: "subtitle-key", subtitleLanguage: "en"),
                prepareAVPlayerSessionOverride: { stream in
                    PreparedPlaybackSession(engineKind: .avPlayer, streamURL: stream.streamURL, avPlayer: player,
                                            playbackSession: nil, playbackRequest: nil)
                },
                waitUntilAVPlayerReadyOverride: { _, onState in onState(.playing, "AVPlayer test hook is ready.") },
                avTimeObserverHooks: PlayerViewAVTimeObserverHooks(
                    addPeriodicTimeObserver: { _, _, _ in NSObject() }, removeTimeObserver: { _, _ in }),
                subtitleServiceFactory: { _ in service }
            )
            .environment(appState)
            .environment(VPPlayerEngine())
            .environment(CinemaSettings(loadPersisted: false))
            .frame(width: 980, height: 620)
        )
        defer { tearDownPlayerImmersiveControlWindow(hosted.window) }

        guard unread == SettingsKeys.subtitleAutoSearch else {
            await waitForPlayerRuntimeAsync(timeout: 15) { await service.searchRequests().count == 1 }
            #expect(await service.searchRequests().count == 1)
            return
        }
        await waitForPlayerRuntimeAsync(timeout: 8) { await !service.searchRequests().isEmpty }
        #expect(await service.searchRequests().isEmpty)
        // Asked for by the viewer, it searches.
        NotificationCenter.default.post(name: .playerSubtitleControlRefreshCatalog, object: nil)
        await waitForPlayerRuntimeAsync(timeout: 15) { await service.searchRequests().count == 1 }
        #expect(await service.searchRequests().count == 1)
    }

    @Test func playerViewSubtitleRefreshNotificationSearchesCatalogWithInjectedService() async throws {
        let appState = try await isolatedPlayerAppState()

        let service = PlayerSubtitleRuntimeService(
            searchResult: .success([
                makeSubtitle(id: "supported", fileName: "Autoplay.Runtime.en.srt", fileId: 42, format: .srt),
                makeSubtitle(id: "unsupported", fileName: "Autoplay.Runtime.txt", fileId: 43, format: .unknown),
            ]),
            downloadResult: .success(Self.fixtureSubtitleContent)
        )
        let probe = SubtitleRuntimeProbe()
        var stream = makeAutoplayStream()
        stream.recoveryContext = StreamRecoveryContext(
            infoHash: "0123456789abcdef0123456789abcdef01234567",
            seasonNumber: 1,
            episodeNumber: 2
        )

        let hosted = try hostPlayerImmersiveControlWindow(
            PlayerView(
                stream: stream,
                mediaTitle: "Subtitle Catalog",
                mediaId: "tt1234567",
                tmdbId: 55_555,
                episodeId: "s1e2",
                sessionID: UUID(),
                initialPlaybackState: .playing,
                disablesAutomaticTasks: true,
                onSubtitleRuntimeEvent: { probe.record($0) },
                subtitleRuntimeSettings: PlayerSubtitleRuntimeSettings(
                    openSubtitlesAPIKey: "subtitle-key",
                    subtitleLanguage: "en"
                ),
                subtitleServiceFactory: { _ in service }
            )
            .environment(appState)
            .environment(VPPlayerEngine())
            .environment(CinemaSettings(loadPersisted: false))
            .frame(width: 980, height: 620)
        )
        defer { tearDownPlayerImmersiveControlWindow(hosted.window) }

        hosted.host.view.setNeedsLayout()
        hosted.host.view.layoutIfNeeded()
        spinPlayerRuntimeLoop(for: 0.12)

        NotificationCenter.default.post(name: .playerSubtitleControlRefreshCatalog, object: nil)
        await waitForPlayerRuntimeAsync {
            await service.searchRequests().count == 1
        }

        let requests = await service.searchRequests()
        #expect(probe.events.contains(.refreshRequested))
        #expect(probe.snapshots.contains { $0.isRefreshingSubtitleCatalog })
        #expect(requests.count == 1)
        #expect(requests.first?.imdbId == "tt1234567")
        // IMDb-first policy (see lookupIDsPreferIMDbAndUseTMDBOnlyAsLegacyFallback):
        // when an IMDb id is present, the TMDb id is dropped from subtitle lookup.
        #expect(requests.first?.tmdbId == nil)
        #expect(requests.first?.languages == ["en"])
        #expect(requests.first?.season == 1)
        #expect(requests.first?.episode == 2)
    }

    @Test func playerViewSubtitleRefreshNotificationReportsMissingAPIKeyWithoutSearching() async throws {
        let appState = try await isolatedPlayerAppState()
        let service = PlayerSubtitleRuntimeService(
            searchResult: .success([
                makeSubtitle(id: "unused", fileName: "Unused.en.srt", fileId: 42, format: .srt),
            ]),
            downloadResult: .success(Self.fixtureSubtitleContent)
        )
        let probe = SubtitleRuntimeProbe()

        let hosted = try hostPlayerImmersiveControlWindow(
            PlayerView(
                stream: makeAutoplayStream(),
                mediaTitle: "Subtitle Missing Key",
                mediaId: "tt1234567",
                sessionID: UUID(),
                initialPlaybackState: .playing,
                disablesAutomaticTasks: true,
                onSubtitleRuntimeEvent: { probe.record($0) },
                subtitleRuntimeSettings: PlayerSubtitleRuntimeSettings(openSubtitlesAPIKey: nil),
                subtitleServiceFactory: { _ in service }
            )
            .environment(appState)
            .environment(VPPlayerEngine())
            .environment(CinemaSettings(loadPersisted: false))
            .frame(width: 980, height: 620)
        )
        defer { tearDownPlayerImmersiveControlWindow(hosted.window) }

        hosted.host.view.setNeedsLayout()
        hosted.host.view.layoutIfNeeded()
        spinPlayerRuntimeLoop(for: 0.12)

        NotificationCenter.default.post(name: .playerSubtitleControlRefreshCatalog, object: nil)
        await waitForPlayerRuntimeMainActor {
            probe.snapshots.contains {
                $0.catalogMessage == PlayerSubtitleServicePolicy.missingCatalogAPIKeyMessage &&
                !$0.isRefreshingSubtitleCatalog
            }
        }

        let requests = await service.searchRequests()
        #expect(probe.events.contains(.refreshRequested))
        #expect(requests.isEmpty)
        #expect(probe.snapshots.contains {
            $0.catalogMessage == PlayerSubtitleServicePolicy.missingCatalogAPIKeyMessage &&
            !$0.isRefreshingSubtitleCatalog
        })
    }

    @Test func playerViewSubtitleRefreshNotificationSurfacesSearchFailure() async throws {
        let appState = try await isolatedPlayerAppState()

        let service = PlayerSubtitleRuntimeService(
            searchResult: .failure(PlayerRuntimeTestError.searchFailed),
            downloadResult: .success(Self.fixtureSubtitleContent)
        )
        let probe = SubtitleRuntimeProbe()

        let hosted = try hostPlayerImmersiveControlWindow(
            PlayerView(
                stream: makeAutoplayStream(),
                mediaTitle: "Subtitle Search Failure",
                mediaId: "tt1234567",
                sessionID: UUID(),
                initialPlaybackState: .playing,
                disablesAutomaticTasks: true,
                onSubtitleRuntimeEvent: { probe.record($0) },
                subtitleRuntimeSettings: PlayerSubtitleRuntimeSettings(
                    openSubtitlesAPIKey: "subtitle-key",
                    subtitleLanguage: "en"
                ),
                subtitleServiceFactory: { _ in service }
            )
            .environment(appState)
            .environment(VPPlayerEngine())
            .environment(CinemaSettings(loadPersisted: false))
            .frame(width: 980, height: 620)
        )
        defer { tearDownPlayerImmersiveControlWindow(hosted.window) }

        hosted.host.view.setNeedsLayout()
        hosted.host.view.layoutIfNeeded()
        spinPlayerRuntimeLoop(for: 0.12)

        NotificationCenter.default.post(name: .playerSubtitleControlRefreshCatalog, object: nil)
        await waitForPlayerRuntimeAsync {
            await service.searchRequests().count == 1
        }
        await waitForPlayerRuntimeMainActor {
            probe.snapshots.contains {
                $0.catalogMessage == PlayerRuntimeTestError.searchFailed.localizedDescription &&
                !$0.isRefreshingSubtitleCatalog
            }
        }

        let requests = await service.searchRequests()
        #expect(requests.count == 1)
        #expect(probe.snapshots.contains {
            $0.candidateCount == 0 &&
            $0.catalogMessage == PlayerRuntimeTestError.searchFailed.localizedDescription &&
            !$0.isRefreshingSubtitleCatalog
        })
    }

    @Test func playerViewSubtitleDownloadNotificationDownloadsAndSelectsSubtitle() async throws {
        let appState = try await isolatedPlayerAppState()
        let engine = VPPlayerEngine()
        let service = PlayerSubtitleRuntimeService(
            searchResult: .success([]),
            downloadResult: .success(Self.fixtureSubtitleContent)
        )
        let probe = SubtitleRuntimeProbe()
        let subtitle = makeSubtitle(id: "downloadable", fileName: "Runtime.Download.en.srt", fileId: 77, format: .srt)

        let hosted = try hostPlayerImmersiveControlWindow(
            PlayerView(
                stream: makeAutoplayStream(),
                mediaTitle: "Subtitle Download",
                mediaId: "tt1234567",
                sessionID: UUID(),
                initialPlaybackState: .playing,
                disablesAutomaticTasks: true,
                onSubtitleRuntimeEvent: { probe.record($0) },
                subtitleRuntimeSettings: PlayerSubtitleRuntimeSettings(openSubtitlesAPIKey: "subtitle-key"),
                subtitleServiceFactory: { _ in service }
            )
            .environment(appState)
            .environment(engine)
            .environment(CinemaSettings(loadPersisted: false))
            .frame(width: 980, height: 620)
        )
        defer { tearDownPlayerImmersiveControlWindow(hosted.window) }

        hosted.host.view.setNeedsLayout()
        hosted.host.view.layoutIfNeeded()
        spinPlayerRuntimeLoop(for: 0.12)

        NotificationCenter.default.post(name: .playerSubtitleControlDownload, object: subtitle)
        await waitForPlayerRuntimeAsync {
            await service.downloadFileIDs().contains(77)
        }
        runPlayerRuntimeLoop(until: {
            engine.selectedSubtitleTrack == 0 && engine.subtitlesEnabled
        })
        let downloadedIDs = await service.downloadFileIDs()

        #expect(probe.events.contains(.downloadRequested(fileID: 77)))
        #expect(downloadedIDs.contains(77), "download IDs: \(downloadedIDs), snapshots: \(probe.snapshots)")
        #expect(engine.selectedSubtitleTrack == 0)
        #expect(engine.subtitlesEnabled)
    }

    @Test func playerViewSubtitleDownloadNotificationRejectsUnsupportedSubtitle() async throws {
        let appState = try await isolatedPlayerAppState()
        let service = PlayerSubtitleRuntimeService(
            searchResult: .success([]),
            downloadResult: .success(Self.fixtureSubtitleContent)
        )
        let probe = SubtitleRuntimeProbe()
        let subtitle = makeSubtitle(id: "unsupported", fileName: "Runtime.Download.txt", fileId: 78, format: .unknown)

        let hosted = try hostPlayerImmersiveControlWindow(
            PlayerView(
                stream: makeAutoplayStream(),
                mediaTitle: "Subtitle Unsupported",
                mediaId: "tt1234567",
                sessionID: UUID(),
                initialPlaybackState: .playing,
                disablesAutomaticTasks: true,
                onSubtitleRuntimeEvent: { probe.record($0) },
                subtitleRuntimeSettings: PlayerSubtitleRuntimeSettings(openSubtitlesAPIKey: "subtitle-key"),
                subtitleServiceFactory: { _ in service }
            )
            .environment(appState)
            .environment(VPPlayerEngine())
            .environment(CinemaSettings(loadPersisted: false))
            .frame(width: 980, height: 620)
        )
        defer { tearDownPlayerImmersiveControlWindow(hosted.window) }

        hosted.host.view.setNeedsLayout()
        hosted.host.view.layoutIfNeeded()
        spinPlayerRuntimeLoop(for: 0.12)

        NotificationCenter.default.post(name: .playerSubtitleControlDownload, object: subtitle)
        await waitForPlayerRuntimeMainActor {
            probe.snapshots.contains {
                $0.catalogMessage == PlayerSubtitleServicePolicy.unsupportedSubtitleMessage
            }
        }

        let downloadedIDs = await service.downloadFileIDs()
        #expect(probe.events.contains(.downloadRequested(fileID: 78)))
        #expect(downloadedIDs.isEmpty)
        #expect(probe.snapshots.contains {
            $0.catalogMessage == PlayerSubtitleServicePolicy.unsupportedSubtitleMessage &&
            !$0.isDownloadingSubtitle
        })
    }

    @Test func playerViewSubtitleDownloadNotificationReportsMissingAPIKey() async throws {
        let appState = try await isolatedPlayerAppState()
        let service = PlayerSubtitleRuntimeService(
            searchResult: .success([]),
            downloadResult: .success(Self.fixtureSubtitleContent)
        )
        let probe = SubtitleRuntimeProbe()
        let subtitle = makeSubtitle(id: "missing-key", fileName: "Runtime.Download.en.srt", fileId: 79, format: .srt)

        let hosted = try hostPlayerImmersiveControlWindow(
            PlayerView(
                stream: makeAutoplayStream(),
                mediaTitle: "Subtitle Missing Download Key",
                mediaId: "tt1234567",
                sessionID: UUID(),
                initialPlaybackState: .playing,
                disablesAutomaticTasks: true,
                onSubtitleRuntimeEvent: { probe.record($0) },
                subtitleRuntimeSettings: PlayerSubtitleRuntimeSettings(openSubtitlesAPIKey: nil),
                subtitleServiceFactory: { _ in service }
            )
            .environment(appState)
            .environment(VPPlayerEngine())
            .environment(CinemaSettings(loadPersisted: false))
            .frame(width: 980, height: 620)
        )
        defer { tearDownPlayerImmersiveControlWindow(hosted.window) }

        hosted.host.view.setNeedsLayout()
        hosted.host.view.layoutIfNeeded()
        spinPlayerRuntimeLoop(for: 0.12)

        NotificationCenter.default.post(name: .playerSubtitleControlDownload, object: subtitle)
        await waitForPlayerRuntimeMainActor {
            probe.snapshots.contains {
                $0.catalogMessage == PlayerSubtitleServicePolicy.missingDownloadAPIKeyMessage
            }
        }

        let downloadedIDs = await service.downloadFileIDs()
        #expect(probe.events.contains(.downloadRequested(fileID: 79)))
        #expect(downloadedIDs.isEmpty)
        #expect(probe.snapshots.contains {
            $0.catalogMessage == PlayerSubtitleServicePolicy.missingDownloadAPIKeyMessage &&
            !$0.isDownloadingSubtitle
        })
    }

    @Test func playerViewSubtitleDownloadNotificationSurfacesDownloadFailure() async throws {
        let appState = try await isolatedPlayerAppState()
        let service = PlayerSubtitleRuntimeService(
            searchResult: .success([]),
            downloadResult: .failure(PlayerRuntimeTestError.downloadFailed)
        )
        let probe = SubtitleRuntimeProbe()
        let subtitle = makeSubtitle(id: "download-failure", fileName: "Runtime.Download.en.srt", fileId: 80, format: .srt)

        let hosted = try hostPlayerImmersiveControlWindow(
            PlayerView(
                stream: makeAutoplayStream(),
                mediaTitle: "Subtitle Download Failure",
                mediaId: "tt1234567",
                sessionID: UUID(),
                initialPlaybackState: .playing,
                disablesAutomaticTasks: true,
                onSubtitleRuntimeEvent: { probe.record($0) },
                subtitleRuntimeSettings: PlayerSubtitleRuntimeSettings(openSubtitlesAPIKey: "subtitle-key"),
                subtitleServiceFactory: { _ in service }
            )
            .environment(appState)
            .environment(VPPlayerEngine())
            .environment(CinemaSettings(loadPersisted: false))
            .frame(width: 980, height: 620)
        )
        defer { tearDownPlayerImmersiveControlWindow(hosted.window) }

        hosted.host.view.setNeedsLayout()
        hosted.host.view.layoutIfNeeded()
        spinPlayerRuntimeLoop(for: 0.12)

        NotificationCenter.default.post(name: .playerSubtitleControlDownload, object: subtitle)
        await waitForPlayerRuntimeAsync {
            await service.downloadFileIDs().contains(80)
        }
        await waitForPlayerRuntimeMainActor {
            probe.snapshots.contains {
                $0.catalogMessage == PlayerRuntimeTestError.downloadFailed.localizedDescription &&
                !$0.isDownloadingSubtitle
            }
        }

        let downloadedIDs = await service.downloadFileIDs()
        #expect(probe.events.contains(.downloadRequested(fileID: 80)))
        #expect(downloadedIDs.contains(80))
        #expect(probe.snapshots.contains { $0.isDownloadingSubtitle })
        #expect(probe.snapshots.contains {
            $0.catalogMessage == PlayerRuntimeTestError.downloadFailed.localizedDescription &&
            !$0.isDownloadingSubtitle
        })
    }

    private static let fixtureSubtitleContent = """
    1
    00:00:00,000 --> 00:00:01,000
    Runtime subtitle
    """
}

@MainActor
private final class ImmersiveControlEventProbe {
    private(set) var events: [PlayerImmersiveControlEvent] = []

    func record(_ event: PlayerImmersiveControlEvent) {
        events.append(event)
    }
}

@MainActor
private final class AutoplayRuntimeProbe {
    private(set) var events: [PlayerAutoplayRuntimeEvent] = []

    var snapshots: [PlayerAutoplayRuntimeSnapshot] {
        events.compactMap { event in
            if case .stateChanged(let snapshot) = event { return snapshot }
            return nil
        }
    }

    func record(_ event: PlayerAutoplayRuntimeEvent) {
        events.append(event)
    }
}

@MainActor
private final class SubtitleRuntimeProbe {
    private(set) var events: [PlayerSubtitleRuntimeEvent] = []

    var snapshots: [PlayerSubtitleRuntimeSnapshot] {
        events.compactMap { event in
            if case .stateChanged(let snapshot) = event { return snapshot }
            return nil
        }
    }

    func record(_ event: PlayerSubtitleRuntimeEvent) {
        events.append(event)
    }
}

private enum PlayerRuntimeTestError: LocalizedError {
    case searchFailed
    case downloadFailed

    var errorDescription: String? {
        switch self {
        case .searchFailed:
            return "Subtitle search failed"
        case .downloadFailed:
            return "Subtitle download failed"
        }
    }
}

private actor PlayerSubtitleRuntimeService: OpenSubtitlesServicing {
    struct SearchRequest: Equatable {
        var imdbId: String?
        var tmdbId: Int?
        var query: String?
        var season: Int?
        var episode: Int?
        var languages: [String]
    }

    private let searchResult: Result<[Subtitle], Error>
    private let downloadResult: Result<String, Error>
    private let downloadOverrides: [Int: String]
    private var recordedSearchRequests: [SearchRequest] = []
    private var recordedDownloadFileIDs: [Int] = []

    init(searchResult: Result<[Subtitle], Error>, downloadResult: Result<String, Error>, downloadOverrides: [Int: String] = [:]) {
        self.searchResult = searchResult
        self.downloadResult = downloadResult
        self.downloadOverrides = downloadOverrides
    }

    func search(
        imdbId: String?,
        tmdbId: Int?,
        query: String?,
        season: Int?,
        episode: Int?,
        languages: [String]
    ) async throws -> [Subtitle] {
        recordedSearchRequests.append(SearchRequest(
            imdbId: imdbId,
            tmdbId: tmdbId,
            query: query,
            season: season,
            episode: episode,
            languages: languages
        ))
        return try searchResult.get()
    }

    func downloadSubtitle(fileId: Int) async throws -> String {
        recordedDownloadFileIDs.append(fileId)
        if let override = downloadOverrides[fileId] { return override }
        return try downloadResult.get()
    }

    func downloadFirstMatch(
        query: String,
        languages: [String]
    ) async throws -> Subtitle {
        guard let subtitle = try searchResult.get().first else {
            throw SubtitleError.noSubtitlesFound
        }
        return subtitle
    }

    func searchRequests() -> [SearchRequest] {
        recordedSearchRequests
    }

    func downloadFileIDs() -> [Int] {
        recordedDownloadFileIDs
    }

}

@MainActor
private final class AVTimeObserverRuntimeProbe {
    let token = NSObject()
    private var callback: ((CMTime) -> Void)?
    private var removedToken: Any?

    func capture(_ callback: @escaping (CMTime) -> Void) {
        self.callback = callback
    }

    func remove(_ token: Any) {
        removedToken = token
    }

    func fire(_ time: CMTime) {
        callback?(time)
    }

    func hasCallback() -> Bool {
        callback != nil
    }

    func didRemoveToken() -> Bool {
        guard let removedToken else { return false }
        return (removedToken as AnyObject) === token
    }
}

private func makeAutoplayStream() -> StreamInfo {
    StreamInfo(
        streamURL: URL(string: "https://cdn.example.com/autoplay-runtime.mp4")!,
        quality: .hd1080p,
        codec: .h264,
        audio: .aac,
        source: .webDL,
        hdr: .sdr,
        fileName: "Autoplay.Runtime.1080p.mp4",
        sizeBytes: 1_024,
        debridService: "fixture"
    )
}

private func makeSubtitle(
    id: String,
    fileName: String,
    fileId: Int?,
    format: SubtitleFormat
) -> Subtitle {
    Subtitle(
        id: id,
        language: "en",
        fileName: fileName,
        url: "https://subtitles.example.com/\(fileName)",
        format: format,
        fileId: fileId,
        rating: 8.0,
        downloadCount: 12,
        isHearingImpaired: false,
        source: "OpenSubtitles"
    )
}

private func makeNextEpisode() -> PlayerSessionRequest.NextEpisodeCandidate {
    PlayerSessionRequest.NextEpisodeCandidate(
        episodeId: "s1e2",
        seasonNumber: 1,
        episodeNumber: 2,
        title: "Episode 2"
    )
}

@MainActor
private func runPlayerRuntimeLoop(
    until condition: @MainActor () -> Bool,
    timeout: TimeInterval = 5.0
) {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition(), Date() < deadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }
}

@MainActor
private func spinPlayerRuntimeLoop(for interval: TimeInterval) {
    RunLoop.main.run(until: Date().addingTimeInterval(interval))
}

private func waitForPlayerRuntimeAsync(
    timeout: TimeInterval = 5.0,
    condition: () async -> Bool
) async {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if await condition() { return }
        try? await Task.sleep(for: .milliseconds(20))
    }
}

@MainActor
private func waitForPlayerRuntimeMainActor(
    timeout: TimeInterval = 5.0,
    condition: @MainActor () -> Bool
) async {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return }
        try? await Task.sleep(for: .milliseconds(20))
    }
}

@MainActor
private func hostPlayerImmersiveControlWindow<Content: View>(
    _ rootView: Content
) throws -> (host: UIHostingController<AnyView>, window: UIWindow) {
    let scene = try #require(
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    )
    let host = UIHostingController(rootView: AnyView(rootView))
    host.view.backgroundColor = .clear
    let window = UIWindow(windowScene: scene)
    window.rootViewController = host
    window.frame = CGRect(x: 0, y: 0, width: 980, height: 620)
    window.makeKeyAndVisible()
    host.view.setNeedsLayout()
    host.view.layoutIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.12))
    return (host, window)
}

@MainActor
private func tearDownPlayerImmersiveControlWindow(_ window: UIWindow) {
    window.endEditing(true)
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    window.isUserInteractionEnabled = false
    window.resignKey()
    window.isHidden = true
    window.rootViewController = nil
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
}
#endif
