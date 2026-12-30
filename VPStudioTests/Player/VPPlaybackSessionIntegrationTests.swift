import Foundation
import AVFoundation
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

/// The window adapter is gone. Exercise its replacements through the actual
/// session (only picture-only clips or verified digital silence; always muted).
@Suite("VPStudio session and window integration", .serialized)
@MainActor
struct VPPlaybackSessionIntegrationTests {
    #if os(visionOS)
    /// On a flat title with estimated depth and a brightness change, choosing
    /// Side by Side or a 180° projection in Viewing (the same model writes the
    /// picker makes) turns both off; going back to the original layout brings
    /// neither back. Real mounted player, muted, on a video-only BT.709 H.264
    /// file (its bitmap caption tracks are not audible): undeclared colour is
    /// refused for adjustment by design, so the fixture must declare SDR.
    @Test(arguments: ["sideBySide", "hemisphere"])
    func aPackedOrProjectedLayoutClearsDepthAndBrightnessAndReturningRestoresNeither(layout: String) async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        try await database.setSetting(key: SettingsKeys.subtitleAutoSearch, value: "false")
        try await database.setSetting(key: SettingsKeys.playerPlaybackMode, value: PlayerPlaybackMode.ksPlayerDirect.rawValue)
        let app = AppState(database: database, secretStore: TestSecretStore(), testHooks: .init())
        let stream = StreamInfo.nativeLocal(try NativeEngineFixtures.url("PGSRec709.mkv"))
        var request = PlayerSessionRequest(stream: stream, availableStreams: [stream],
                                           mediaTitle: "Harbor", mediaId: "harbor")
        request.playbackScope = .downloadsOnly
        request.initialDownloadedStart = .beginning
        app.activePlayerSession = request
        let engine = VPPlayerEngine()
        let domain = "layout-reset-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set(PlayerOutputPreference.standard.togglingMute().encoded, forKey: PlayerOutputPreference.storageKey)
        var closing = false
        let view = PlayerView(stream: stream, availableStreams: [stream], mediaTitle: request.mediaTitle,
            mediaId: request.mediaId, sessionID: request.id, sessionRequest: request)
            .environment(app).environment(engine).environment(CinemaSettings(loadPersisted: false, defaults: defaults))
            .defaultAppStorage(defaults).environment(\.artworkDemandSuspended, true)
            .environment(\.closeBrowserHostedPlayback, { session in
                if !closing || session != request.id { Issue.record("Unexpected player close") }
            }).frame(width: 1100, height: 680)
        let host = SwiftUIViewDiagnosticHost.LiveHost(view, width: 1100, height: 680)
        defer { closing = true; host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            engine.isPlaying && engine.currentTime > 0 && engine.picturePresentation.formatOwner != nil
        })
        let session = try #require(engine.picturePresentation.formatOwner)
        let effects = session.frameEffects
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { effects.context.flat })
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { session.pictureAdjustmentSource.reason == nil },
                     "picture adjustments unavailable: \(session.pictureAdjustmentSource.reason ?? "none")")
        let signal = try #require(session.frameSignal)
        effects.enable(.depth, signal: signal, acceptingWarning: true, thermal: .nominal)
        try #require(effects.showsDepth)
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { session.pictureAdjustmentSource.reason == nil },
                "with depth on: \(session.pictureAdjustmentSource.reason ?? "none")")
        session.pictureAdjustments.apply(.init(brightness: 0.1), source: session.pictureAdjustmentSource, in: effects)
        try #require(!session.pictureAdjustments.levels.isNeutral)

        if layout == "sideBySide" {
            engine.picturePresentation.format?.eyeChoice = .sideBySide
        } else {
            engine.picturePresentation.format?.projectionChoice = .half
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { !effects.context.flat })
        let cleared = await SwiftUIViewDiagnosticHost.waitUntil {
            !effects.isActive && session.pictureAdjustments.levels.isNeutral
        }
        #expect(cleared, "depth=\(effects.showsDepth) levels=\(session.pictureAdjustments.levels)")
        #expect(effects.notice != nil)

        engine.picturePresentation.format?.eyeChoice = nil
        engine.picturePresentation.format?.projectionChoice = nil
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { effects.context.flat })
        #expect(!effects.isActive && session.pictureAdjustments.levels.isNeutral)
        #expect(engine.isPlaybackRequested && app.activePlayerSession?.id == request.id)
    }
    #endif

    #if os(visionOS)
    @Test func roomRendererLifecycleReleasesTheOldMirrorAndPreservesItsSuccessor() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        try await database.setSetting(key: SettingsKeys.subtitleAutoSearch, value: "false")
        try await database.setSetting(key: SettingsKeys.playerPlaybackMode, value: PlayerPlaybackMode.ksPlayerDirect.rawValue)
        let app = AppState(database: database, secretStore: TestSecretStore(), testHooks: .init())
        let stream = StreamInfo.nativeLocal(try NativeEngineFixtures.url("NativeMediaAuthoredChapters.mkv"))
        var request = PlayerSessionRequest(stream: stream, availableStreams: [stream],
                                           mediaTitle: "Harbor", mediaId: "harbor")
        request.playbackScope = .downloadsOnly
        request.initialDownloadedStart = .beginning
        app.activePlayerSession = request
        let engine = VPPlayerEngine()
        let domain = "owned-mirror-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set(PlayerOutputPreference.standard.togglingMute().encoded, forKey: PlayerOutputPreference.storageKey)
        var closing = false
        let view = PlayerView(stream: stream, availableStreams: [stream], mediaTitle: request.mediaTitle,
            mediaId: request.mediaId, sessionID: request.id, sessionRequest: request)
            .environment(app).environment(engine).environment(CinemaSettings(loadPersisted: false, defaults: defaults))
            .defaultAppStorage(defaults).environment(\.artworkDemandSuspended, true)
            .environment(\.closeBrowserHostedPlayback, { session in
                if !closing || session != request.id { Issue.record("Unexpected player close") }
            }).frame(width: 1100, height: 680)
        let host = SwiftUIViewDiagnosticHost.LiveHost(view, width: 1100, height: 680)
        defer {
            if !closing {
                closing = true
                app.isImmersiveSpaceOpen = false
                host.close()
            }
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            engine.isPlaying && engine.currentTime > 0
        })
        try #require(app.activeVideoRenderer == nil && app.activeAVPlayer == nil)
        let transport = engine.transportTools.source
        // Only publish the room state to the mounted player. No scene opens.
        app.isImmersiveSpaceOpen = true
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { app.activeVideoRenderer != nil })
        let original = try #require(app.activeVideoRenderer)
        app.isImmersiveSpaceOpen = false
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { app.activeVideoRenderer == nil })
        app.isImmersiveSpaceOpen = true
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { app.activeVideoRenderer != nil })
        try #require(app.activeVideoRenderer !== original)
        let mirrorReleased = { [weak retiring = app.activeVideoRenderer] in retiring == nil }
        #expect(engine.transportTools.source == transport && engine.isPlaybackRequested)

        let replacement = PlayerSessionRequest(stream: stream, availableStreams: [stream],
                                               mediaTitle: "Harbor", mediaId: "harbor")
        let successor = AVSampleBufferVideoRenderer()
        app.activePlayerSession = replacement
        app.activeVideoRenderer = successor
        try #require(!mirrorReleased())
        closing = true
        host.close()
        // A matching reference immediately after close would pass even if
        // the old window hadn't torn down. Wait for its own mirror to die.
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(mirrorReleased))
        #expect(app.activePlayerSession?.id == replacement.id && app.activeVideoRenderer === successor)
    }
    #endif

    @Test func openingInARoomRegistersTheRendererAndOffSkipsSubtitlePreroll() async throws {
        let live = PlayerSoundStageRegistry.shared.liveTargetCount
        let prepared = try await KSPlayerEngine(resolveStream: { $0 }).prepare(
            stream: Fixtures.stream(fileName: "Episode.mkv"), initialSubtitle: .init(isOff: true))
        let session = try #require(prepared.playbackSession)
        defer { session.shutdown() }
        #expect(PlayerSoundStageRegistry.shared.liveTargetCount == live + 1)
        let request = try #require(prepared.playbackRequest)
        #expect(request.startsWithSubtitlesOff && !request.selectsDefaultSubtitle)
    }

    @Test func sessionSelectionChangesPrerollAndPublishesTheSameTimedTextToBothSurfaces() async throws {
        let session = VPPlaybackSession(muted: true)
        defer { session.shutdown() }
        let room = ImmersiveEmbeddedCaptions(model: session.subtitles)
        session.prepare(.init(stream: .nativeLocal(try NativeEngineFixtures.url("NativeMediaLateCaption.mkv")), start: 9))
        try #require(await NativeEngineFixtures.wait(10) { session.isReadyToPlay })
        let track = try #require(session.subtitles.tracks.first)
        session.subtitles.select(track)
        try #require(await NativeEngineFixtures.wait(5) { room.content != nil })
        let line = try #require(session.subtitles.parts.first?.text?.string)
        #expect(room.content == .plain(line))
        session.subtitles.delay = 10
        #expect(room.content == nil && session.subtitles.parts.isEmpty)
        session.subtitles.delay = 0
        #expect(room.content == .plain(line))
        session.subtitles.select(nil)
        session.rebuild(at: 9)
        #expect(session.request?.startsWithSubtitlesOff == true)
        try #require(await NativeEngineFixtures.wait(10) { session.isReadyToPlay })
        #expect(room.content == nil && session.subtitles.selected == nil)
    }

    @Test func pausedBitmapSelectionAndOffUseOneActualDecoderDisplaySet() async throws {
        let opened = try await VPSessionFixture.openPaused(.init(
            stream: .nativeLocal(try NativeEngineFixtures.url("PGSTrackSwitch.mkv")), start: 7))
        defer { opened.close() }
        let model = opened.session.subtitles
        let room = ImmersiveEmbeddedCaptions(model: model)
        try #require(model.tracks.count == 2)
        for track in model.tracks {
            model.select(track)
            try #require(await NativeEngineFixtures.wait(5) { !room.regions.isEmpty })
            let bitmap = try #require(model.parts.first)
            #expect(bitmap.image != nil && bitmap.isActive(at: 7))
            #expect(room.regions.first?.origin == bitmap.origin)
            #expect(room.regions.first?.canvas == bitmap.bitmapCanvasSize)
            #expect(room.content == nil && !opened.session.isPlaying)
        }
        model.select(nil)
        #expect(room.regions.isEmpty && model.parts.isEmpty)
    }

    @Test(arguments: [false, true])
    func openingSelectsTheSavedMixBeforePlayback(saved: Bool) async throws {
        let url = try NativeEngineFixtures.url("NativeMediaNamedMixes.mkv")
        let prepared = try await KSPlayerEngine(resolveStream: { $0 }).prepare(
            stream: Fixtures.stream(fileName: "Example.mkv"),
            audioPreference: saved ? .init(name: "Director Commentary", language: "en") : nil,
            preferredAudioLanguages: ["ja"], initialSubtitle: .init())
        let session = try #require(prepared.playbackSession)
        session.isMuted = true
        defer { session.shutdown() }
        var request = try #require(prepared.playbackRequest)
        request.stream = .nativeLocal(url)
        session.prepare(request)
        try #require(await NativeEngineFixtures.wait(10) { session.isReadyToPlay })
        let enabled = session.audioTracks.first { $0.isEnabled }
        let active = try #require(enabled)
        #expect(active.name.contains(saved ? "Director Commentary" : "Japanese Soundtrack"))
        #expect(session.state == .paused && session.selectedAudio == active.id)
    }

    @Test func rebuildKeepsAudioChoiceTimingSpeedAndPauseIntent() async throws {
        let session = VPPlaybackSession(muted: true)
        defer { session.shutdown() }
        session.prepare(.init(stream: .nativeLocal(try NativeEngineFixtures.url("NativeMediaNamedMixes.mkv")), start: 3))
        try #require(await NativeEngineFixtures.wait(10) { session.isReadyToPlay })
        let choice = try #require(session.audioTracks.first { !$0.isEnabled })
        session.selectAudio(choice.id)
        #expect(session.selectedAudio == choice.id && choice.isEnabled)
        #expect(session.supportsAudioTiming && session.setAudioDelay(0.12))
        #expect(!session.setAudioDelay(.infinity))
        session.rate = 1.5
        session.rebuild(at: 4)
        try #require(await NativeEngineFixtures.wait(10) { session.isReadyToPlay })
        #expect(session.audioTracks.filter(\.isEnabled).map(\.id) == [choice.id])
        #expect(session.rate == 1.5 && session.audioDelay == 0.12)
        #expect(session.state == .paused && abs(session.currentTime - 4) < 0.2)
        session.play()
        try #require(await NativeEngineFixtures.wait(5) { session.currentTime > 4.5 })
        session.pause()
        #expect(await NativeEngineFixtures.wait(5) { session.state == .paused })
    }

    @Test func aRemoteSessionBoundsReadsResumesAfterALongSkipAndReleasesItsRequest() async throws {
        let body = try Data(contentsOf: try ContainerFixtures.url("NativeSeekSixMinutesSilent.mkv"))
        let server = try NativeMediaMultiFixtureServer(resources: ["/dld/movie": body])
        let origin = try server.start()
        defer { server.stop() }
        let stream = Fixtures.stream(url: origin.appendingPathComponent("dld/movie").absoluteString,
                                     fileName: "Remote.Clip.mkv").markingTrustedConfiguredServerURL()
        let session = VPPlaybackSession(muted: true)
        defer { session.shutdown() }
        session.prepare(.init(stream: stream, autoplay: true, startsWithSubtitlesOff: true))
        try #require(await NativeEngineFixtures.wait(15) { session.currentTime > 1 })
        #expect(session.bufferedTime - session.currentTime <= 40)
        var acknowledged: Bool?
        session.seek(to: 301) { acknowledged = $0 }
        try #require(await NativeEngineFixtures.wait(15) { session.isPlaying && session.currentTime > 302 })
        // No window is attached. The completion must still reach the caller.
        #expect(acknowledged == true)
        session.pause()
        session.rebuild(at: 303)
        try #require(await NativeEngineFixtures.wait(15) { session.state == .paused })
        #expect(abs(session.currentTime - 303) < 0.2)
        #expect(server.peakOpenConnections <= 1)
        session.shutdown()
        #expect(session.request == nil && session.networkVideoReadAhead == nil)
    }

    @Test(arguments: [true, false])
    func pausedRemoteSeekWaitsForThePictureOrTheEngineWatchdog(replies: Bool) async throws {
        let body = try Data(contentsOf: ContainerFixtures.url("NativeSeekSixMinutesSilent.mkv"))
        let server = try NativeMediaMultiFixtureServer(resources: ["/movie": body])
        defer { server.stop() }
        let url = try server.start().appendingPathComponent("movie")
        let stream = Fixtures.stream(url: url.absoluteString, fileName: "Delayed.mkv").markingTrustedConfiguredServerURL()
        // The whole silent fixture fits in one production range. Use the
        // remote engine tests' smaller ranges so a skip needs another read.
        let timeout: TimeInterval = replies ? 15 : 4
        let session = VPPlaybackSession(muted: true, noProgressTimeout: timeout) { stream, _ in
            Task.detached { try NativeEngineSource.open(stream, networkChunkBytes: 64 * 1_024) }
        }
        let window = try await VPSessionFixture.displayWindow()
        let view = session.view
        view.frame = CGRect(x: 0, y: 0, width: 320, height: 180)
        window.addSubview(view)
        defer { session.shutdown(); view.removeFromSuperview() }
        session.prepare(.init(stream: stream, startsWithSubtitlesOff: true))
        try #require(await NativeEngineFixtures.wait(12) {
            session.state == .paused && session.hasDisplayedPicture && (session.networkVideoReadAhead ?? 0) >= 30
        }, "\(VPSessionFixture.status(session, in: window)) \(session.diagnostics)")
        let before = try #require(session.displayedPicture())
        let count = server.timedRanges.count
        server.setStall(fromRequest: count + 1, seconds: replies ? 3 : 30)
        let target = 250.0
        let began = ProcessInfo.processInfo.systemUptime
        var receipts: [Bool] = []
        var elapsed = 0.0
        var changedAtReceipt = false
        session.seek(to: target) { finished in
            elapsed = ProcessInfo.processInfo.systemUptime - began
            changedAtReceipt = DisplayedPictureProbe.changed(from: before, to: session.displayedPicture())
            receipts.append(finished)
        }
        try #require(await NativeEngineFixtures.wait(3) { server.timedRanges.count > count })
        if replies { server.clearStall() } // The in-flight response is already delayed.
        let offset = server.timedRanges[count].range.split(separator: "=").last?
            .split(separator: "-").first.flatMap { Int($0) }
        try #require((offset ?? 0) > body.count / 2, "The delayed read must be near the target, not opening metadata.")
        try await Task.sleep(for: .seconds(2))
        #expect(receipts.isEmpty && session.isHoldingPlaybackClock && !session.isPlaying)
        #expect(!DisplayedPictureProbe.changed(from: before, to: session.displayedPicture()))
        try #require(await NativeEngineFixtures.wait(12) { !receipts.isEmpty }, "\(session.diagnostics)")
        #expect(receipts == [replies])
        #expect(!session.isHoldingPlaybackClock && !session.isPlaying)
        if replies {
            #expect(elapsed >= 3 && changedAtReceipt)
            #expect(session.state == .paused && abs(session.currentTime - target) < 0.05)
        } else {
            #expect(elapsed >= timeout && !changedAtReceipt)
            #expect(session.decoderState == .error)
        }
    }

    @Test func shutdownDisarmsCallbacksEvenWhileOpening() async throws {
        let session = VPPlaybackSession(muted: true)
        session.onTimeChanged = { _, _ in Issue.record("retired clock") }
        session.onFinish = { _ in Issue.record("retired finish") }
        session.onBufferChanged = { _ in Issue.record("retired buffer") }
        session.onStateChanged = { _ in }
        session.prepare(.init(stream: .nativeLocal(try NativeEngineFixtures.url("NativeMediaTwoEpisodes.mkv"))))
        session.shutdown()
        #expect(session.onTimeChanged == nil && session.onFinish == nil)
        #expect(session.onBufferChanged == nil && session.onStateChanged == nil)
        #expect(session.state == .idle && session.request == nil)
    }

    /// Require actual pictures and progression, not just successful probing
    /// or a ticking media clock. All inputs have video only or digital silence.
    @Test(arguments: ["NativeManagedIndexedAVI.avi", "NativeSeekVP8.ogv", "NativeSeekWebMVP8Clock.webm",
                      "NativeContainerSorenson.flv", "NativeMediaStereoSBS.mkv", "NativeMediaStereoOU.mkv",
                      "NativeMediaRotated.mp4", "NativeSeekM2TS.m2ts", "NativeSeekRM.rm", "NativeContainerTS.ts",
                      "NativeContainerWMV.wmv", "NativeContainerPS.mpg", "NativeContainerFLV.flv",
                      "NativeSeekHLS/seekPlain.m3u8"])
    func windowSessionDisplaysAndAdvancesEachContainer(_ file: String) async throws {
        let url = try ContainerFixtures.url(file)
        let opened = try await VPSessionFixture.openPaused(.init(stream: .nativeLocal(url)))
        defer { opened.close() }
        let session = opened.session
        let first = try #require(session.displayedPicture())
        let start = session.currentTime
        if file.contains("Stereo") { #expect(session.containerStereo != nil) }
        session.play()
        let progressed = await NativeEngineFixtures.wait(10) {
            session.currentTime > start + 0.25 && DisplayedPictureProbe.changed(from: first, to: session.displayedPicture())
        }
        #expect(progressed, "\(file): \(session.diagnostics)")
    }
}
