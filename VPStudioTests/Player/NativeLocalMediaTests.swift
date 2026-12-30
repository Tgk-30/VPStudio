import AVFoundation
import CoreVideo
import Foundation
import Libavcodec
import Libavutil
import Testing
@testable import VPStudio

@Suite("Downloaded native movie integration", .serialized)
struct NativeLocalMediaTests {
    @Test func existingLocalMatroskaIsACandidateWithoutBroadeningOtherFormats() throws {
        let source = try Self.source()
        #expect(NativeMediaVODSession.canAttempt(Self.stream(source)))
        #expect(!NativeMediaVODSession.canAttempt(Self.stream(source.deletingLastPathComponent().appendingPathComponent("missing.mkv"))))
        // Dolby Vision in Matroska may be tried; `start` then reads the file and takes Profile 8 only.
        #expect(NativeMediaVODSession.canAttempt(Self.stream(source, hdr: .dolbyVision)))
        #expect(!NativeMediaVODSession.canAttempt(Self.stream(source, hdr: .dolbyVision, name: "movie.webm")))
        #expect(!NativeMediaVODSession.canAttempt(Self.stream(source, name: "movie.mp4")))
    }

    @Test func unknownDownloadMetadataStillRequiresSupportedActualSDRVideo() {
        #expect(NativeMediaVODSession.supportsSDRVideo(codec: AV_CODEC_ID_HEVC, transfer: AVCOL_TRC_BT709, hasHDRMetadata: false))
        #expect(NativeMediaVODSession.supportsSDRVideo(codec: AV_CODEC_ID_H264, transfer: AVCOL_TRC_UNSPECIFIED, hasHDRMetadata: false))
        #expect(!NativeMediaVODSession.supportsSDRVideo(codec: AV_CODEC_ID_AV1, transfer: AVCOL_TRC_BT709, hasHDRMetadata: false))
        #expect(!NativeMediaVODSession.supportsSDRVideo(codec: AV_CODEC_ID_HEVC, transfer: AVCOL_TRC_SMPTE2084, hasHDRMetadata: false))
        #expect(!NativeMediaVODSession.supportsSDRVideo(codec: AV_CODEC_ID_HEVC, transfer: AVCOL_TRC_ARIB_STD_B67, hasHDRMetadata: false))
        #expect(!NativeMediaVODSession.supportsSDRVideo(codec: AV_CODEC_ID_HEVC, transfer: AVCOL_TRC_UNSPECIFIED, hasHDRMetadata: true))
    }

    @MainActor @Test func productionPreparerReadsLocalMovieAndAllTracksWithoutAnHTTPOrigin() async throws {
        let source = try Self.source()
        let prepared = try await AVPlayerEngine(resolveStream: { $0 }).prepare(stream: Self.stream(source), remuxMatroska: true, sourceTime: 44.75,
            makePlayer: silentFixturePlayer)
        let player = try #require(prepared.avPlayer)
        let item = try #require(player.currentItem as? NativeMediaVODPlayerItem)
        let owner = item.nativeMediaSession
        do {
            try await AVPlayerEngine.waitUntilItemReady(player: player, timeout: 18)
            let audio = try #require(try await item.asset.loadMediaSelectionGroup(for: .audible))
            let subtitles = try #require(try await item.asset.loadMediaSelectionGroup(for: .legible))
            #expect(audio.options.count == 4 && subtitles.options.count == 2)
            #expect(Set(audio.options.compactMap(\.extendedLanguageTag)) == ["en", "fr", "ja", "de"])
            #expect(owner.snapshot.sourceCacheBytes == 0)
            #expect(prepared.streamURL == source)
            #expect(player.automaticallyWaitsToMinimizeStalling && item.preferredForwardBufferDuration >= 2.5)
            await AVPlayerEngine.discardPreparedSession(prepared)
            #expect(owner.snapshot.stopped && owner.snapshot.activeJobs == 0 && owner.snapshot.cacheBytes == 0)
        } catch {
            owner.stop()
            await AVPlayerEngine.discardPreparedSession(prepared)
            await owner.shutdown()
            throw error
        }
    }

    #if os(visionOS)
    @MainActor @Test(arguments: ["ja", "de"], [false, true])
    func expandedDownloadedMovieKeepsActualPicturesAcrossPausedSeekAndReturn(language: String, remoteControl: Bool) async throws {
        func stage(_ value: String) {
            print("NATIVE_LOCAL_PHASE stage=\(value) language=\(language) remote=\(remoteControl)")
        }
        stage("reference-remux.begin")
        let referenceFixture = try await Task.detached {
            try NativeMediaLoopbackServerTests.remuxedFixtureResources(resource: "NativeMediaClosedHEVCAC3Clock")
        }.value
        stage("reference-remux.complete")
        stage("reference-decode.begin")
        let reference = try await NativeMediaLoopbackServerTests.referenceFrames(referenceFixture.resources,
            timeRange: CMTimeRange(start: CMTime(seconds: 43, preferredTimescale: 1_000), duration: CMTime(seconds: 3, preferredTimescale: 1_000)),
            pixelFormat: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        stage("reference-decode.complete")
        let local = try Self.source()
        let origin = remoteControl ? try NativeMediaRangeFixtureServer(media: Data(contentsOf: local)) : nil
        defer { origin?.stop() }
        let stream = try origin.map { origin in
            Fixtures.stream(url: try origin.start().absoluteString, codec: .h265, audio: .dts,
                            fileName: "remote-control.HEVC.DTS.mkv").markingTrustedConfiguredServerURL()
        } ?? Self.stream(local)
        stage("prepare.begin")
        let prepared = try await AVPlayerEngine(resolveStream: { $0 }).prepare(stream: stream,
            remuxMatroska: true, sourceTime: 30,
            makePlayer: silentFixturePlayer)
        stage("prepare.complete")
        let player = try #require(prepared.avPlayer)
        let item = try #require(player.currentItem as? NativeMediaVODPlayerItem)
        let owner = item.nativeMediaSession
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
        item.add(output)
        player.isMuted = true // Pixel/transport acceptance, not acoustic listening.
        defer { item.remove(output) }
        var host: VODNativePresentationHost?
        do {
            stage("item-ready.begin")
            try await AVPlayerEngine.waitUntilItemReady(player: player, timeout: 18)
            stage("item-ready.complete")
            stage("audible.begin")
            let audio = try #require(try await item.asset.loadMediaSelectionGroup(for: .audible))
            stage("audible.complete")
            stage("legible.begin")
            let subtitles = try #require(try await item.asset.loadMediaSelectionGroup(for: .legible))
            stage("legible.complete")
            let selectedAudio = try #require(audio.options.first { $0.extendedLanguageTag == language })
            let selectedSubtitle = try #require(subtitles.options.first { $0.extendedLanguageTag == "en" })
            item.select(selectedAudio, in: audio); item.select(selectedSubtitle, in: subtitles)
            player.play()
            stage("surface-ready.begin")
            try await AVPlayerEngine.waitUntilReady(player: player, isMountedSurfaceReady: { true }, timeout: 18, onState: { _, _ in })
            stage("surface-ready.complete")
            stage("initial-seek.begin")
            try #require(await player.seek(to: CMTime(seconds: 30, preferredTimescale: 1_000), toleranceBefore: .zero, toleranceAfter: .zero))
            stage("initial-seek.complete")
            stage("initial-picture.begin")
            _ = try await NativeMediaLoopbackServerTests().nativePicture(player: player, output: output, after: 29.99)
            stage("initial-picture.complete")
            let presentation = try VODNativePresentationHost(player: player, subtitles: subtitles, usesAppPresentation: true)
            host = presentation
            stage("expand.begin")
            try #require(await presentation.expand(player: player))
            stage("expand.complete")
            let start = player.currentTime().seconds, deadline = ContinuousClock.now + .seconds(45)
            try #require(start.isFinite)
            print("NATIVE_LOCAL_BEGIN language=\(language) remote=\(remoteControl) time=\(start) rate=\(player.rate) status=\(player.timeControlStatus.rawValue) waits=\(player.automaticallyWaitsToMinimizeStalling) buffer=\(item.preferredForwardBufferDuration)")
            while player.currentTime().seconds - start < 30 {
                if ContinuousClock.now >= deadline {
                    print("NATIVE_LOCAL_DEADLINE language=\(language) time=\(player.currentTime().seconds) rate=\(player.rate) status=\(player.timeControlStatus.rawValue) waiting=\(player.reasonForWaitingToPlay?.rawValue ?? "none") item=\(item.status.rawValue) errorCode=\((item.error as NSError?)?.code ?? 0) jobs=\(owner.snapshot.activeJobs) stopped=\(owner.snapshot.stopped)")
                }
                try #require(ContinuousClock.now < deadline, "The actual local native expanded movie must keep progressing")
                let time = player.currentTime()
                if output.hasNewPixelBuffer(forItemTime: time) { _ = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) }
                try await Task.sleep(for: .milliseconds(50))
            }
            print("NATIVE_LOCAL_EXPANDED language=\(language) start=\(start) end=\(player.currentTime().seconds) sourceCacheBytes=\(owner.snapshot.sourceCacheBytes)")
            stage("sustained.complete")
            player.pause()
            stage("paused-seek.begin")
            let seek = AVPlayerSeekRequest(player: player, to: 44.75, refreshesPausedRendering: true)
            let outcome = await seek.wait()
            print("NATIVE_LOCAL_SEEK language=\(language) remote=\(remoteControl) outcome=\(outcome.rawValue) time=\(player.currentTime().seconds) rate=\(player.rate) status=\(player.timeControlStatus.rawValue) waiting=\(player.reasonForWaitingToPlay?.rawValue ?? "none") item=\(item.status.rawValue) errorCode=\((item.error as NSError?)?.code ?? 0) empty=\(item.isPlaybackBufferEmpty) keepUp=\(item.isPlaybackLikelyToKeepUp) jobs=\(owner.snapshot.activeJobs) generations=\(owner.snapshot.generations) stopped=\(owner.snapshot.stopped)")
            for event in item.errorLog()?.events ?? [] {
                print("NATIVE_LOCAL_ERROR domain=\(event.errorDomain) code=\(event.errorStatusCode)")
            }
            if let transport = owner.transportSnapshot {
                print("NATIVE_LOCAL_TRANSPORT language=\(language) remote=\(remoteControl) connections=\(transport.activeConnections) loads=\(transport.activeLoads) accepted=\(transport.acceptedRequests) rejected=\(transport.rejectedConnections) expired=\(transport.expiredResponses) sendErrors=\(transport.sendErrors) busy=\(transport.busyResponses) pending=\(transport.pendingRequests) queued=\(transport.queuedRequests)")
            }
            if outcome != .completed {
                if let failedPicture = try? await NativeMediaLoopbackServerTests().nativePicture(player: player, output: output, after: 44.74) {
                    print("NATIVE_LOCAL_FAILED_SEEK_PICTURE language=\(language) remote=\(remoteControl) time=\(failedPicture.time) matchesSource=\(reference.contains { $0.hash == failedPicture.hash })")
                }
            }
            try #require(outcome == .completed)
            stage("paused-seek.complete")
            stage("paused-picture.begin")
            let expanded = try await NativeMediaLoopbackServerTests().nativePicture(player: player, output: output, after: 44.74)
            stage("paused-picture.complete")
            #expect(reference.contains { $0.hash == expanded.hash })
            stage("collapse.begin")
            await presentation.collapse()
            stage("collapse.complete")
            stage("returned-picture.begin")
            let returned = try await NativeMediaLoopbackServerTests().nativePicture(player: player, output: output, after: 44.74)
            stage("returned-picture.complete")
            #expect(reference.contains { $0.hash == returned.hash })
            #expect(player.rate == 0 && abs(player.currentTime().seconds - 44.75) < 0.002 && player.currentItem === item)
            #expect(item.currentMediaSelection.selectedMediaOption(in: audio) == selectedAudio)
            #expect(item.currentMediaSelection.selectedMediaOption(in: subtitles) == selectedSubtitle)
            if remoteControl { #expect(owner.snapshot.sourceCacheBytes > 0) }
            else { #expect(owner.snapshot.sourceCacheBytes == 0) }
            stage("close.begin")
            await presentation.close()
            stage("close.complete")
            stage("discard.begin")
            await AVPlayerEngine.discardPreparedSession(prepared)
            stage("discard.complete")
            #expect(owner.snapshot.stopped && owner.snapshot.activeJobs == 0 && owner.snapshot.cacheBytes == 0)
        } catch {
            stage("failure.before-close")
            print("NATIVE_LOCAL_FAILURE time=\(player.currentTime().seconds) rate=\(player.rate) status=\(player.timeControlStatus.rawValue) waiting=\(player.reasonForWaitingToPlay?.rawValue ?? "none") item=\(item.status.rawValue) errorCode=\((item.error as NSError?)?.code ?? 0) jobs=\(owner.snapshot.activeJobs) stopped=\(owner.snapshot.stopped)")
            owner.stop(); player.pause()
            await host?.close()
            stage("failure.after-close")
            await AVPlayerEngine.discardPreparedSession(prepared)
            stage("failure.after-discard")
            await owner.shutdown()
            stage("failure.after-drain")
            throw error
        }
    }
    #endif

    private static func source() throws -> URL {
        try #require(Bundle(for: NativeLocalBundleMarker.self).url(forResource: "NativeMediaMixedAudioClock", withExtension: "mkv"))
    }

    private static func stream(_ url: URL, hdr: HDRFormat = .sdr, name: String = "download.HEVC.DTS.mkv") -> StreamInfo {
        Fixtures.stream(url: url.absoluteString, quality: .unknown, codec: .unknown, audio: .unknown,
                        source: .unknown, hdr: hdr, fileName: name, debridService: "local")
    }
}

private final class NativeLocalBundleMarker: NSObject {}
