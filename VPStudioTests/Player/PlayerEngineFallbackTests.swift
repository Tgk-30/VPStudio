import Foundation
import AVFoundation
import Testing
import SwiftUI
#if os(visionOS)
import UIKit
#endif
@testable import VPStudio

@Suite("Player Engine Fallback")
struct PlayerEngineFallbackTests {
    private let selector = PlayerEngineSelector()

    @Test func selectorAdaptiveModeRoutesHevcMkvRemuxToKSPlayerFirst() {
        let stream = makeStream(
            url: "https://cdn.example.com/movie.remux.mkv",
            fileName: "Movie.2025.REMUX.2160p.DV.HEVC.mkv",
            codec: .h265
        )

        let order = selector.engineOrder(for: stream, strategy: .adaptive)
        #expect(order == [.ksPlayer, .avPlayer])
    }

    @Test func selectorCompatibilityModePrefersKSPlayerForRiskyStreamProfiles() {
        let stream = makeStream(
            url: "https://cdn.example.com/movie.remux.mkv",
            fileName: "Movie.2025.REMUX.2160p.DV.HEVC.mkv",
            codec: .h265
        )

        let order = selector.engineOrder(for: stream, strategy: .compatibility)
        // Risky HEVC/HDR-in-MKV is KSPlayer-first on every platform now.
        #expect(order == [.ksPlayer, .avPlayer])
    }

    @Test func selectorAdaptiveModeUsesKSPlayerFirstForLegacyContainers() {
        let stream = makeStream(
            url: "https://cdn.example.com/movie.avi",
            fileName: "Movie.2025.avi",
            codec: .h264
        )

        let order = selector.engineOrder(for: stream, strategy: .adaptive)
        #expect(order == [.ksPlayer, .avPlayer])
    }

    @Test func selectorAdaptiveModeUsesKSPlayerFirstForLegacyFilenameTokens() {
        for token in ["xvid", "vc1", "realvideo", "rmvb"] {
            let stream = makeStream(
                url: "https://cdn.example.com/movie.mp4",
                fileName: "Movie.2025.\(token).1080p.mp4",
                codec: .h264
            )

            let order = selector.engineOrder(for: stream, strategy: .adaptive)
            #if os(visionOS)
            #expect(order == [.avPlayer, .ksPlayer])
            #else
            #expect(order == [.ksPlayer, .avPlayer])
            #endif
        }
    }

    @Test func selectorPerformanceModePrefersAVPlayerForNormalStreams() {
        let stream = makeStream(
            url: "https://cdn.example.com/movie.mp4",
            fileName: "Movie.2025.1080p.WEB-DL.H264.mp4",
            codec: .h264
        )
        let order = selector.engineOrder(for: stream, strategy: .performance)
        #expect(order == [.avPlayer, .ksPlayer])
    }

    @Test func selectorRoutesTorBoxH264Mp4ToAVPlayerFirstWithKSPlayerFallback() {
        // FIX: TorBox streams are no longer forced to KSPlayer-only. A confidently
        // native H.264 MP4 keeps the native AVPlayer pipeline first, with KSPlayer
        // as the SEQUENTIAL fallback (one token connection at a time). This is what
        // restores hardware decode, Apple-environment expansion, and failover for
        // the user's plain-H.264 TorBox content.
        let stream = makeStream(
            url: "https://store-078.wnam.tb-cdn.io/dld/abc123?token=redacted",
            fileName: "Teach.You.a.Lesson.S01E06.1080p.WEB-DL.H264.mp4",
            codec: .h264,
            debridService: DebridServiceType.torBox.rawValue
        )

        for strategy in PlayerEngineStrategy.allCases {
            let order = selector.engineOrder(for: stream, strategy: strategy)
            #expect(order.count == 2)
            #expect(Set(order) == Set(PlayerEngineKind.allCases))
            #if os(visionOS)
            #expect(order == [.avPlayer, .ksPlayer])
            #else
            #expect(order.first == (strategy == .compatibility ? .ksPlayer : .avPlayer))
            #endif
        }
    }

    @Test func selectorRoutesTorBoxHevcMkvToKSPlayerFirstWithAVPlayerFallback() {
        // FIX: HEVC-in-MKV over TorBox keeps KSPlayer FIRST (AVFoundation cannot
        // reliably present HEVC/HDR from Matroska on visionOS) but now carries
        // AVPlayer as a genuine sequential fallback instead of KSPlayer-only.
        let stream = makeStream(
            url: "https://store-078.wnam.tb-cdn.io/dld/abc123?token=redacted",
            fileName: "Teach.You.a.Lesson.S01E06.2160p.x265.DVp5.mkv",
            codec: .h265,
            debridService: DebridServiceType.torBox.rawValue
        )

        for strategy in PlayerEngineStrategy.allCases {
            #expect(selector.engineOrder(for: stream, strategy: strategy) == [.ksPlayer, .avPlayer])
        }
    }

    @Test func selectorNoLongerForcesKSPlayerOnlyForTorBoxLabelsOrKnownHosts() {
        // Both a normalized TorBox label and a known TorBox CDN host used to be
        // pinned to [.ksPlayer]. They now follow content-based routing: a native
        // MP4 gets AVPlayer first with a real KSPlayer fallback.
        let legacyLabel = makeStream(
            url: "https://cdn.example.com/movie.mp4",
            fileName: "Movie.2025.1080p.H264.mp4",
            codec: .h264,
            debridService: " Tor Box "
        )
        let knownHost = makeStream(
            url: "https://store-078.wnam.tb-cdn.io/dld/abc123?token=redacted",
            fileName: "Movie.2025.1080p.H264.mp4",
            codec: .h264,
            debridService: "Stremio Torrentio"
        )

        for strategy in PlayerEngineStrategy.allCases {
            for order in [
                selector.engineOrder(for: legacyLabel, strategy: strategy),
                selector.engineOrder(for: knownHost, strategy: strategy),
            ] {
                #expect(order != [.ksPlayer])
                #expect(Set(order) == Set(PlayerEngineKind.allCases))
                #if os(visionOS)
                #expect(order == [.avPlayer, .ksPlayer])
                #endif
            }
        }
    }

    @Test func selectorHevcMkvOverridesEveryStrategyToKSPlayerFirstOnVisionOS() {
        // Extensionless debrid CDN URL — container/codec come from fileName only.
        let stream = makeStream(
            url: "https://store-079.wnam.rd-cdn.example/abc123?token=redacted",
            fileName: "teach.you.a.lesson.s01e07.2160p.web.h265-evelyn.mkv",
            codec: .h265
        )
        for strategy in PlayerEngineStrategy.allCases {
            let order = selector.engineOrder(for: stream, strategy: strategy)
            #if os(visionOS)
            #expect(order == [.ksPlayer, .avPlayer])
            #endif
        }
    }

    @Test func selectorKeepsH264MkvOnAVPlayerFirstOnVisionOS() {
        // The narrow predicate must NOT catch plain H.264/SDR MKV, which AVPlayer
        // plays fine (verified in-sim with a real 1080p H.264 debrid stream).
        let stream = makeStream(
            url: "https://store-030.weur.tb-cdn.st/def456?token=redacted",
            fileName: "Family.Guy.S24E05.1080p.WEB.h264-EDITH.mkv",
            codec: .h264
        )
        let order = selector.engineOrder(for: stream, strategy: .compatibility)
        #if os(visionOS)
        #expect(order == [.avPlayer, .ksPlayer])
        #endif
    }

    @Test func selectorKeepsHevcMp4OnAVPlayerFirstOnVisionOS() {
        // Container-scoped: HEVC in MP4/MOV keeps the native AVPlayer pipeline
        // (AVFoundation demuxes MP4 reliably; only Matroska is the problem).
        let stream = makeStream(
            url: "https://cdn.example.com/movie.mp4",
            fileName: "Movie.2025.2160p.WEB-DL.HEVC.mp4",
            codec: .h265
        )
        let order = selector.engineOrder(for: stream, strategy: .compatibility)
        #if os(visionOS)
        #expect(order == [.avPlayer, .ksPlayer])
        #endif
    }

    @Test func selectorIgnoresMisleadingContainerSuffixOnOpaqueDeliveryURL() {
        let stream = makeStream(
            url: "https://cdn.example.com/opaque-delivery.mkv?token=redacted",
            fileName: "Movie.2025.1080p.HEVC.mp4",
            codec: .h265
        )

        #if os(visionOS)
        for strategy in PlayerEngineStrategy.allCases {
            #expect(selector.engineOrder(for: stream, strategy: strategy) == [.avPlayer, .ksPlayer])
        }
        #endif
    }

    @Test func selectorIgnoresMisleadingLegacySuffixOnOpaqueDeliveryURL() {
        let stream = makeStream(
            url: "https://cdn.example.com/opaque-delivery.avi?token=redacted",
            fileName: "Movie.2025.1080p.H264.mp4",
            codec: .h264
        )

        for strategy in PlayerEngineStrategy.allCases {
            let expected: [PlayerEngineKind]
            #if os(visionOS)
            expected = [.avPlayer, .ksPlayer]
            #else
            expected = strategy == .compatibility ? [.ksPlayer, .avPlayer] : [.avPlayer, .ksPlayer]
            #endif
            #expect(selector.engineOrder(for: stream, strategy: strategy) == expected)
        }
    }

    @Test func mvHevcStreamsPreferAVPlayerWithVPStudioPlayerFallbackForEveryStrategy() {
        let stream = makeStream(
            url: "https://cdn.example.com/spatial.mov",
            fileName: "Spatial.Movie.MV-HEVC.mov",
            codec: .h265
        )

        for strategy in PlayerEngineStrategy.allCases {
            #expect(selector.engineOrder(for: stream, strategy: strategy) == [.avPlayer, .ksPlayer])
        }
    }

    @Test func torBoxMvHevcStreamsKeepTheSameOrder() {
        let stream = makeStream(
            url: "https://store-078.wnam.tb-cdn.io/dld/spatial?token=redacted",
            fileName: "Spatial.Movie.MV-HEVC.mov",
            codec: .h265,
            debridService: DebridServiceType.torBox.rawValue
        )

        for strategy in PlayerEngineStrategy.allCases {
            #expect(selector.engineOrder(for: stream, strategy: strategy) == [.avPlayer, .ksPlayer])
        }
    }

    @Test func strategyLabelsAndSummariesAreStableForSettingsUI() {
        #expect(PlayerEngineStrategy.adaptive.id == "adaptive")
        #expect(PlayerEngineStrategy.performance.displayName == "Performance")
        #expect(PlayerEngineStrategy.compatibility.displayName == "Compatibility")
        #expect(PlayerEngineStrategy.adaptive.summary.contains("Apple's player"))
        #expect(PlayerEngineStrategy.performance.summary.contains("Apple's player"))
        #expect(PlayerEngineStrategy.compatibility.summary.contains("VPStudio Player"))
    }

    @Test func selectorPrefersAVPlayerForSimpleStreams() {
        let stream = makeStream(
            url: "https://cdn.example.com/movie.mp4",
            fileName: "Movie.2025.1080p.WEBDL.mp4",
            codec: .h264
        )

        let order = selector.engineOrder(for: stream, strategy: .adaptive)
        #expect(order == [.avPlayer, .ksPlayer])
    }

    @Test func selectorPrefersAVPlayerForSpatialProfiles() {
        let stream = makeStream(
            url: "https://cdn.example.com/movie.spatial.mkv",
            fileName: "Movie.2025.Spatial.MV-HEVC.2160p.mkv",
            codec: .h265,
            hdr: .dolbyVision
        )

        let order = selector.engineOrder(for: stream, strategy: .adaptive)
        #expect(order == [.avPlayer])
    }

    @Test func selectorPrefersAVPlayerForDolbyVisionPlusStreams() {
        // HDR10+/DV in a native MP4/MOV container keeps AVPlayer's native HDR
        // pipeline (the Matroska override does not apply here).
        let stream = makeStream(
            url: "https://cdn.example.com/movie-hdr10plus.mp4",
            fileName: "Movie.2025.2160p.HDR10Plus.mp4",
            codec: .h265,
            hdr: .hdr10Plus
        )

        let order = selector.engineOrder(for: stream, strategy: .adaptive)
        #expect(order == [.avPlayer, .ksPlayer])
    }

    @Test func spatialAudioNameDoesNotForceMVHEVCOrAVPlayerForMKV() {
        let stream = makeStream(
            url: "https://cdn.example.com/movie.mkv",
            fileName: "Movie.2025.Spatial.Audio.Atmos.2160p.mkv",
            codec: .h265
        )

        #expect(SpatialVideoTitleDetector.stereoMode(fromTitle: stream.fileName) == .mono)
        for strategy in PlayerEngineStrategy.allCases {
            #expect(selector.engineOrder(for: stream, strategy: strategy) == [.ksPlayer, .avPlayer])
        }
    }

    @Test func webMUsesFFmpegFirstAcrossStrategies() {
        let stream = makeStream(
            url: "https://cdn.example.com/movie.webm",
            fileName: "Movie.2025.1080p.webm",
            codec: .av1
        )

        for strategy in PlayerEngineStrategy.allCases {
            #expect(selector.engineOrder(for: stream, strategy: strategy) == [.ksPlayer, .avPlayer])
        }
    }

    @Test func hlsUsesAVPlayerFirstOnVisionOS() {
        let stream = makeStream(
            url: "https://cdn.example.com/master.m3u8",
            fileName: "QA Sample.mp4",
            codec: .h264
        )

        #if os(visionOS)
        for strategy in PlayerEngineStrategy.allCases {
            #expect(selector.engineOrder(for: stream, strategy: strategy) == [.avPlayer, .ksPlayer])
        }
        #else
        #expect(selector.engineOrder(for: stream, strategy: .adaptive) == [.avPlayer, .ksPlayer])
        #expect(selector.engineOrder(for: stream, strategy: .performance) == [.avPlayer, .ksPlayer])
        #endif
    }

    @Test func noFirstFrameTimerDoesNotArmWhileWaitingForNetworkBuffer() {
        // A slow-first-byte CDN stream that is waiting for its network buffer
        // (toMinimizeStalls / evaluatingBufferingRate, buffer not yet likely to
        // keep up) must NOT accrue the 5s no-frame failover timer.
        #expect(
            AVPlayerEngine.shouldArmNoFirstFrameTimer(
                isPlaying: false,
                isWaitingToPlayAtSpecifiedRate: true,
                isWaitingForNetworkBuffering: true,
                isPlaybackLikelyToKeepUp: false
            ) == false
        )
    }

    @Test func noFirstFrameTimerArmsOnceBufferIsLikelyToKeepUp() {
        // Once the buffer is likely to keep up but the surface still shows no
        // frame, a missing frame is a genuine render failure — arm the timer.
        #expect(
            AVPlayerEngine.shouldArmNoFirstFrameTimer(
                isPlaying: false,
                isWaitingToPlayAtSpecifiedRate: true,
                isWaitingForNetworkBuffering: true,
                isPlaybackLikelyToKeepUp: true
            ) == true
        )
    }

    @Test func noFirstFrameTimerArmsWhenPlaybackClockProgresses() {
        #expect(
            AVPlayerEngine.shouldArmNoFirstFrameTimer(
                isPlaying: true,
                isWaitingToPlayAtSpecifiedRate: false,
                isWaitingForNetworkBuffering: false,
                isPlaybackLikelyToKeepUp: false
            ) == true
        )
    }

    @Test func noFirstFrameTimerArmsWhenWaitingForNonBufferingReason() {
        // Waiting for a NON-buffering reason (e.g. interstitial / coordinated
        // playback) is not network preroll, so the timer arms.
        #expect(
            AVPlayerEngine.shouldArmNoFirstFrameTimer(
                isPlaying: false,
                isWaitingToPlayAtSpecifiedRate: true,
                isWaitingForNetworkBuffering: false,
                isPlaybackLikelyToKeepUp: false
            ) == true
        )
    }

    @Test func noFirstFrameTimerDoesNotArmWhenNotRequestingPlayback() {
        #expect(
            AVPlayerEngine.shouldArmNoFirstFrameTimer(
                isPlaying: false,
                isWaitingToPlayAtSpecifiedRate: false,
                isWaitingForNetworkBuffering: false,
                isPlaybackLikelyToKeepUp: false
            ) == false
        )
    }

    @Test func networkBufferingWaitReasonClassification() {
        #expect(AVPlayerEngine.isNetworkBufferingWaitReason(.toMinimizeStalls))
        #expect(AVPlayerEngine.isNetworkBufferingWaitReason(.evaluatingBufferingRate))
        #expect(AVPlayerEngine.isNetworkBufferingWaitReason(.noItemToPlay) == false)
        #expect(AVPlayerEngine.isNetworkBufferingWaitReason(nil) == false)
    }

    @MainActor
    @Test func avPlayerReadinessFailureReturnsExplicitError() async {
        let player = AVPlayer()

        do {
            try await AVPlayerEngine.waitUntilReady(
                player: player,
                isMountedSurfaceReady: { false },
                timeout: 0.2
            )
            Issue.record("Expected readiness wait to fail with missing AVPlayerItem.")
        } catch let error as PlayerEngineError {
            if case .initializationFailed(let kind, _) = error {
                #expect(kind == .avPlayer)
            } else {
                Issue.record("Unexpected PlayerEngineError: \(error)")
            }
        } catch {
            Issue.record("Unexpected error type: \(error)")
        }
    }

    @MainActor
    @Test func avPlayerReadinessRejectsNonPositiveTimeout() async {
        // A local file: an item on a public URL starts a real request.
        let item = AVPlayerItem(url: TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/NativeMedia/ForegroundResumeSilent.mp4"))
        let player = AVPlayer(playerItem: item)

        do {
            try await AVPlayerEngine.waitUntilReady(
                player: player,
                isMountedSurfaceReady: { false },
                timeout: 0
            )
            Issue.record("Expected non-positive readiness timeout to fail.")
        } catch PlayerEngineError.initializationFailed(let kind, let message) {
            #expect(kind == .avPlayer)
            #expect(message.contains("Invalid readiness timeout"))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @MainActor
    @Test func avPlayerReadinessTimesOutForItemThatNeverStartsPlaying() async throws {
        let mediaURL = try makeSilentWAVFile()
        defer { try? FileManager.default.removeItem(at: mediaURL) }

        let item = AVPlayerItem(url: mediaURL)
        let player = AVPlayer(playerItem: item)
        var states: [PlayerPlaybackState] = []

        do {
            try await AVPlayerEngine.waitUntilReady(
                player: player,
                isMountedSurfaceReady: { false },
                timeout: 0.2,
                pollInterval: .milliseconds(5),
                onState: { state, _ in states.append(state) }
            )
            Issue.record("Expected readiness wait to time out.")
        } catch PlayerEngineError.startupTimeout(let kind) {
            #expect(kind == .avPlayer)
            #expect(states.contains(.preparing) || states.contains(.buffering))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @MainActor
    @Test func mountedSurfaceReadinessSucceedsWithoutAttachingPixelBufferOutput() async throws {
        let mediaURL = try makeSilentWAVFile()
        defer { try? FileManager.default.removeItem(at: mediaURL) }

        let item = AVPlayerItem(url: mediaURL)
        let player = AVPlayer(playerItem: item)
        let initialOutputCount = item.outputs.count

        try await AVPlayerEngine.waitUntilReady(
            player: player,
            isMountedSurfaceReady: { true },
            timeout: 0.5,
            pollInterval: .milliseconds(5)
        )

        #expect(item.outputs.count == initialOutputCount)
    }

    @MainActor
    @Test func avPlayerEnginePrepareReturnsAVSession() async throws {
        let engine = AVPlayerEngine(resolveStream: { $0 })
        let stream = makeStream(
            url: "https://cdn.example.com/movie.mp4",
            fileName: "Movie.2025.1080p.mp4",
            codec: .h264
        )

        let prepared = try await engine.prepare(stream: stream)
        #expect(prepared.engineKind == .avPlayer)
        #expect(prepared.avPlayer != nil)
        // Remote (non-file) streams enable stall-minimization and get a deeper
        // 2.5s forward buffer so a brief CDN hiccup doesn't drain the buffer and
        // rebuffer. (Local files keep waits-off + a 1.5s buffer for fast start.)
        #expect(prepared.avPlayer?.automaticallyWaitsToMinimizeStalling == true)
        #expect(prepared.avPlayer?.currentItem?.preferredForwardBufferDuration == 2.5)
    }

    @MainActor
    @Test func avPlayerEnginePrepareUsesLongerBufferForDemandingStreams() async throws {
        let engine = AVPlayerEngine(resolveStream: { $0 })
        let stream = makeStream(
            url: "https://cdn.example.com/movie.mp4",
            fileName: "Movie.2025.2160p.DV.mp4",
            codec: .h265,
            hdr: .dolbyVision
        )

        let prepared = try await engine.prepare(stream: stream)

        #expect(engine.canHandle(stream: stream))
        #expect(prepared.engineKind == .avPlayer)
        #expect(prepared.playbackSession == nil)
        #expect(prepared.playbackRequest == nil)
        #expect(prepared.avPlayer?.currentItem?.preferredForwardBufferDuration == 3.0)
    }

    @MainActor
    @Test func avPlayerEngineTreatsHLSAsAdaptiveHighDemandPlayback() async throws {
        let engine = AVPlayerEngine(resolveStream: { $0 })
        let stream = makeStream(
            url: "https://cdn.example.com/master.m3u8?token=redacted",
            fileName: "QA Sample.mp4",
            codec: .h264
        )

        let prepared = try await engine.prepare(stream: stream)

        #expect(AVPlayerEngine.isHighDemandStream(stream))
        #expect(prepared.avPlayer?.automaticallyWaitsToMinimizeStalling == true)
        #expect(prepared.avPlayer?.currentItem?.preferredForwardBufferDuration == 3.0)
    }

    @MainActor
    @Test func avPlayerEnginePrepareUsesLongerBufferForUHDAndHDR10Plus() async throws {
        let engine = AVPlayerEngine(resolveStream: { $0 })
        let uhdStream = StreamInfo(
            streamURL: URL(string: "https://cdn.example.com/movie-uhd.mp4")!,
            quality: .uhd4k,
            codec: .h265,
            audio: .aac,
            source: .webDL,
            hdr: .sdr,
            fileName: "Movie.2025.2160p.mp4",
            sizeBytes: 1_000,
            debridService: DebridServiceType.realDebrid.rawValue
        )
        let hdr10PlusStream = makeStream(
            url: "https://cdn.example.com/movie-hdr10plus.mp4",
            fileName: "Movie.2025.1080p.HDR10Plus.mp4",
            codec: .h265,
            hdr: .hdr10Plus
        )

        let uhdPrepared = try await engine.prepare(stream: uhdStream)
        let hdrPrepared = try await engine.prepare(stream: hdr10PlusStream)

        #expect(uhdPrepared.avPlayer?.currentItem?.preferredForwardBufferDuration == 3.0)
        #expect(hdrPrepared.avPlayer?.currentItem?.preferredForwardBufferDuration == 3.0)
    }

    @Test func streamFailoverPlannerReturnsNextStreamOnlyWhenAvailable() {
        let first = makeStream(url: "https://cdn.example.com/one.mp4", fileName: "one.mp4", codec: .h264)
        let second = makeStream(url: "https://cdn.example.com/two.mp4", fileName: "two.mp4", codec: .h264)
        let missing = makeStream(url: "https://cdn.example.com/missing.mp4", fileName: "missing.mp4", codec: .h264)

        #expect(PlayerStreamFailoverPlanner.nextStream(after: first, in: [first, second])?.id == second.id)
        #expect(PlayerStreamFailoverPlanner.nextStream(after: second, in: [first, second]) == nil)
        #expect(PlayerStreamFailoverPlanner.nextStream(after: missing, in: [first, second]) == nil)
    }

    private func makeSilentWAVFile() throws -> URL {
        let sampleRate: UInt32 = 8_000
        let channels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let sampleCount = 800
        let dataSize = UInt32(sampleCount * Int(channels) * Int(bitsPerSample / 8))
        let byteRate = sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign = channels * (bitsPerSample / 8)

        var data = Data()
        data.append(contentsOf: "RIFF".utf8)
        appendLittleEndian(UInt32(36) + dataSize, to: &data)
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        appendLittleEndian(UInt32(16), to: &data)
        appendLittleEndian(UInt16(1), to: &data)
        appendLittleEndian(channels, to: &data)
        appendLittleEndian(sampleRate, to: &data)
        appendLittleEndian(byteRate, to: &data)
        appendLittleEndian(blockAlign, to: &data)
        appendLittleEndian(bitsPerSample, to: &data)
        data.append(contentsOf: "data".utf8)
        appendLittleEndian(dataSize, to: &data)
        data.append(Data(repeating: 0, count: Int(dataSize)))

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("wav")
        try data.write(to: url, options: .atomic)
        return url
    }

    private func appendLittleEndian<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var littleEndian = value.littleEndian
        withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
    }

    private func makeStream(
        url: String,
        fileName: String,
        codec: VideoCodec,
        hdr: HDRFormat = .sdr,
        debridService: String = DebridServiceType.realDebrid.rawValue
    ) -> StreamInfo {
        StreamInfo(
            streamURL: URL(string: url)!,
            quality: .hd1080p,
            codec: codec,
            audio: .aac,
            source: .webDL,
            hdr: hdr,
            fileName: fileName,
            sizeBytes: 1_000,
            debridService: debridService
        )
    }
}


@Suite("Explicit Apple and direct compatibility playback", .serialized)
struct PlayerPlaybackModeTests {
    @Test func appleModeNeverSilentlyFallsBackToDirectPlayback() {
        for codec in [VideoCodec.h264, .h265, .av1, .unknown] {
            for name in ["Movie.mp4", "Movie.HEVC.mkv", "Movie.webm"] {
                let stream = Fixtures.stream(codec: codec, fileName: name)
                let order = PlayerEngineSelector().engineOrder(for: stream, playbackMode: .apple, nativeBridgeSupported: true)
                #expect(order == [.avPlayer])
            }
        }
    }

    @Test func savedCompatibilityRecoveryCannotDisableTheChosenAppleBridge() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let start = try #require(source.range(of: "let startsWithNativeBridge ="))
        let end = try #require(source.range(of: "let remuxMatroska", range: start.upperBound..<source.endIndex))
        #expect(!source[start.lowerBound..<end.lowerBound].contains("preferredEngine != .ksPlayer"))
        #expect(source.contains("Your playback setting has not changed."))
    }
    /// Decision 2026-12-18: AVPlayer often couldn't open files or buffered,
    /// so anything not explicitly saved as AVPlayer starts in KSPlayer Direct.
    @Test func unsavedOrOldValuesStartInKSPlayerAndAnExplicitAVPlayerChoiceIsKept() {
        for raw in [nil, "", "compatibility", "adaptive", "performance", "invalid"] as [String?] {
            #expect(PlayerPlaybackMode.resolved(raw) == .ksPlayerDirect)
        }
        #expect(PlayerPlaybackMode.resolved("apple") == .apple)
        #expect(PlayerPlaybackMode.resolved("ksPlayerDirect") == .ksPlayerDirect)
        #expect(PlayerPlaybackMode.directWarning.contains("does not support Apple expanded view"))
    }

    @Test func admittedMatroskaStartsNativeWithoutAnExpandAction() {
        let stream = Fixtures.stream(codec: .h265, fileName: "Movie.2160p.HEVC.mkv")
        let selector = PlayerEngineSelector()
        #expect(selector.engineOrder(for: stream, playbackMode: .apple, nativeBridgeSupported: true) == [.avPlayer])
        #expect(selector.engineOrder(for: stream, playbackMode: .ksPlayerDirect, nativeBridgeSupported: true) == [.ksPlayer])
    }

    @Test func nativeFormatsUseAVPlayerButDirectModeRemainsExplicit() {
        let stream = Fixtures.stream(codec: .h264, fileName: "Movie.mp4")
        let selector = PlayerEngineSelector()
        #expect(selector.engineOrder(for: stream, playbackMode: .apple, nativeBridgeSupported: false) == [.avPlayer])
        #expect(selector.engineOrder(for: stream, playbackMode: .ksPlayerDirect, nativeBridgeSupported: false) == [.ksPlayer])
    }

    @Test func unsupportedNativeSourcesNeverEscapeIntoDirectPlayback() {
        let selector = PlayerEngineSelector()
        for name in ["Movie.x265.mkv", "Movie.av1.webm", "Movie.xvid.avi", "Movie.vc1.wmv", "Movie.vob"] {
            let stream = Fixtures.stream(codec: .unknown, fileName: name)
            #expect(selector.engineOrder(for: stream, playbackMode: .apple, nativeBridgeSupported: false).isEmpty)
            #expect(selector.engineOrder(for: stream, playbackMode: .ksPlayerDirect, nativeBridgeSupported: false) == [.ksPlayer])
        }
    }

    @Test func modeWritesTheNewExplicitPreferenceRatherThanReinterpretingLegacyValues() {
        #expect(PlayerSettingsPolicy.playerPlaybackModeWrite(.ksPlayerDirect)
            == .string(key: SettingsKeys.playerPlaybackMode, value: "ksPlayerDirect"))
        #expect(PlayerSettingsPolicy.playerPlaybackModeWrite(.apple)
            == .string(key: SettingsKeys.playerPlaybackMode, value: "apple"))
    }
    @Test func explicitModePersistsWithoutChangingTheLegacyPreference() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: TestSecretStore())
        try await settings.setString(key: SettingsKeys.playerEngineStrategy, value: "compatibility")
        #expect(PlayerPlaybackMode.resolved(try await settings.getString(key: SettingsKeys.playerPlaybackMode)) == .ksPlayerDirect)
        for mode in PlayerPlaybackMode.allCases {
            try await settings.setString(key: SettingsKeys.playerPlaybackMode, value: mode.rawValue)
            let reopened = SettingsManager(database: database, secretStore: TestSecretStore())
            #expect(PlayerPlaybackMode.resolved(try await reopened.getString(key: SettingsKeys.playerPlaybackMode)) == mode)
        }
        #expect(try await settings.getString(key: SettingsKeys.playerEngineStrategy) == "compatibility")
    }

    @MainActor @Test func confirmedAVPlayerSelectionFeedsNativeRoutingAfterSettingsReopens() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: TestSecretStore())
        try await settings.setString(key: SettingsKeys.playerEngineStrategy, value: "compatibility")
        try await settings.setString(key: SettingsKeys.playerPlaybackMode, value: "ksPlayerDirect")
        let preference = PlayerPlaybackModePreference()
        await preference.load { try await settings.getString(key: SettingsKeys.playerPlaybackMode) }
        #expect(preference.mode == .ksPlayerDirect)
        await preference.select(.apple) { mode in
            try await settings.setString(key: SettingsKeys.playerPlaybackMode, value: mode.rawValue)
        }
        #expect(preference.mode == .apple && preference.errorMessage == nil)
        let reopened = SettingsManager(database: database, secretStore: TestSecretStore())
        let saved = try await PlayerPlaybackEngineRoute.resolvePlaybackMode(retained: nil) {
            PlayerPlaybackMode.resolved(try await reopened.getString(key: SettingsKeys.playerPlaybackMode))
        }
        #expect(saved == .apple)
        for codec in [VideoCodec.h264, .h265, .av1, .unknown] {
            for name in ["Movie.mp4", "Movie.HEVC.mkv", "Movie.webm"] {
                let stream = Fixtures.stream(codec: codec, fileName: name)
                let route = PlayerEngineSelector().engineOrder(for: stream, playbackMode: saved,
                    nativeBridgeSupported: true)
                #expect(route == [.avPlayer])
            }
        }
        #expect(try await reopened.getString(key: SettingsKeys.playerEngineStrategy) == "compatibility")
    }

    @Test func nativeSpatialVideoNeverLosesTheRequiredNativeRenderer() {
        let stream = Fixtures.stream(codec: .h265, fileName: "Spatial.MV-HEVC.mkv")
        #expect(PlayerEngineSelector().engineOrder(for: stream, playbackMode: .ksPlayerDirect,
            nativeBridgeSupported: false) == [.avPlayer])
    }

    #if os(visionOS)
    @MainActor @Test(arguments: PlayerPlaybackMode.allCases)
    func settingsShowsRealModeChoicesAndDirectWarning(mode: PlayerPlaybackMode) async throws {
        // This host draws a window as an empty dark picture, and the PNG of that is over 1,000
        // bytes too: the page is read as VoiceOver reads it.
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            PlayerSettingsView(initialPlayerPlaybackMode: mode, disablesAutomaticTasks: true)
        }.environment(IsolatedAppState.make()), width: 900, height: 4_000)
        defer { host.close() }
        let other = try #require(PlayerPlaybackMode.allCases.first { $0 != mode })
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
            host.accessibleText().contains("\(mode.title): Default")
        }, "\(host.accessibleText())")
        #expect(host.accessibleText().contains("\(other.title): Not selected"), "\(host.accessibleText())")
        // What VPStudio Player cannot do is said while it is the default, and only then.
        #expect(host.accessibleText().contains { $0.contains("180° and 360° video still need") } == (mode == .ksPlayerDirect))
    }
    #endif

}
