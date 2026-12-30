import AVFoundation
import Foundation
import Testing
@testable import VPStudio

@Suite("Native default and compatibility reader backpressure", .serialized)
struct NativeDefaultAndBufferTests {
    @Test func windowFallbackIsOnUntilItIsTurnedOffAndStaysAfterAVPlayer() throws {
        let key = PlayerWindowFallback.storageKey
        let name = "VPStudio.Tests.NativeDefault.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let route = PlayerPlaybackEngineRoute(streamID: "video", playbackMode: .apple, orderedEngines: [.avPlayer])
        func candidates(_ issue: NativeItemFormatIssue?) -> [PlayerEngineKind] {
            route.openingAttempts(allowingCompatibility: true, mountedRefusal: issue,
                                  fallback: PlayerWindowFallback.saved(in: defaults))
        }
        for stored in [nil, "compatibility", "auto", ""] as [String?] {
            defaults.set(stored, forKey: key)
            #expect(candidates(nil) == [.avPlayer, .ksPlayer])
            #expect(candidates(.unrecognizedFormat) == [.ksPlayer])
        }
        defaults.set(PlayerWindowFallback.disabled.rawValue, forKey: key)
        #expect(candidates(nil) == [.avPlayer])
        #expect(candidates(.unrecognizedFormat).isEmpty)
        #expect(!PlayerWindowFallback.saved(in: defaults).mayRecover(nativeAlternative: false, playbackRequested: true))
        defaults.set(PlayerWindowFallback.allowKSPlayer.rawValue, forKey: key)
        #expect(candidates(nil) == [.avPlayer, .ksPlayer])
        #expect(candidates(.missingDecoder) == [.ksPlayer])
        let enabled = PlayerWindowFallback.saved(in: defaults)
        #expect(!enabled.mayRecover(nativeAlternative: true, playbackRequested: true))
        #expect(!enabled.mayRecover(nativeAlternative: false, playbackRequested: false))
        #expect(enabled.mayRecover(nativeAlternative: false, playbackRequested: true))
        defaults.removeObject(forKey: key)
        #expect(PlayerWindowFallback.saved(in: defaults) == .allowKSPlayer)
        let direct = PlayerPlaybackEngineRoute(streamID: "video", playbackMode: .ksPlayerDirect, orderedEngines: [.ksPlayer])
        #expect(direct.openingAttempts(allowingCompatibility: false, mountedRefusal: nil) == [.ksPlayer])
    }

    #if os(visionOS)
    @Test func aFileAVPlayerRefusesStillOpensUnlessFallbackIsOffOrItNeedsAVPlayer() throws {
        var item = StreamInfo(streamURL: try #require(URL(string: "https://1.1.1.1/delivery")),
            quality: .sd, codec: .xvid, audio: .aac, source: .webDL, hdr: .sdr,
            fileName: "Feature.2001.DVDRip.wmv", sizeBytes: nil, debridService: "fixture")
        let selector = PlayerEngineSelector()
        #expect(selector.engineOrder(for: item, playbackMode: .apple).isEmpty)
        #expect(selector.canOpenInWindow(item, playbackMode: .apple, fallback: .allowKSPlayer))
        #expect(!selector.canOpenInWindow(item, playbackMode: .apple, fallback: .disabled))
        #expect(!selector.fallsBackToWindow(item, playbackMode: .ksPlayerDirect, fallback: .allowKSPlayer))
        item.fileName = "Feature.2160p.MV-HEVC.mov"
        #expect(!selector.fallsBackToWindow(item, playbackMode: .apple, fallback: .allowKSPlayer))
    }
    #endif

    @Test func highResolutionIsRecognizedOnOpaqueURLsAndDoesNotAllocateMoreFrames() throws {
        #if os(visionOS)
        var item = StreamInfo(streamURL: try #require(URL(string: "https://1.1.1.1/delivery")),
            quality: .unknown, codec: .h265, audio: .aac, source: .webDL, hdr: .hdr10,
            fileName: "Feature.2160p.HEVC.mkv", sizeBytes: nil, debridService: "fixture")
        let selector = PlayerEngineSelector()
        for file in ["Feature.2160p.HEVC.mkv", "Film.4K.mkv", "Film.UHD.mkv", "Movie.REMUX.1080p.mkv"] {
            item.fileName = file
            #expect(selector.supportsNativeBridge(for: item))
            #expect(selector.engineOrder(for: item, playbackMode: .apple) == [.avPlayer])
            #expect(selector.engineOrder(for: item, playbackMode: .ksPlayerDirect) == [.ksPlayer])
            // High demand: the longer opening budget, no container default subtitle.
            #expect(KSPlayerEngine.timeout(for: item) == 24 && !KSPlayerEngine.selectsDefaultSubtitle(for: item))
        }
        item.fileName = "Film.1080p.HEVC.mkv"
        #expect(KSPlayerEngine.selectsDefaultSubtitle(for: item))
        item.quality = .uhd4k
        #expect(!KSPlayerEngine.selectsDefaultSubtitle(for: item))
        #endif
    }

    @Test func nativeBufferAndReadinessUseReleaseHintsWithoutChangingTheSource() throws {
        var item = StreamInfo(streamURL: try #require(URL(string: "https://1.1.1.1/opaque")),
            quality: .unknown, codec: .h265, audio: .aac, source: .webDL, hdr: .hdr10,
            fileName: "Feature.mp4", sizeBytes: nil, debridService: "fixture")
        for file in ["Film.2160P.HEVC.mkv", "Film.4k.mp4", "Film.uhd.mov"] {
            item.fileName = file
            let original = item
            #expect(AVPlayerEngine.isHighDemandStream(item))
            #expect(AVPlayerEngine.readinessTimeout(for: item) == 24)
            for bridge in [false, true] {
                #expect(AVPlayerEngine.preferredForwardBufferDuration(for: item, usesNativeBridge: bridge) == 3)
            }
            #expect(item == original && item.quality == .unknown && item.id == original.id)
        }
        item.fileName = "Film.1080p.HEVC.mp4"
        item.streamURL = try #require(URL(string: "https://1.1.1.1/4K/2160p"))
        #expect(!AVPlayerEngine.isHighDemandStream(item))
        #expect(AVPlayerEngine.readinessTimeout(for: item) == 18)
        #expect(AVPlayerEngine.preferredForwardBufferDuration(for: item, usesNativeBridge: false) == 2.5)
        item.quality = .uhd4k
        #expect(AVPlayerEngine.preferredForwardBufferDuration(for: item, usesNativeBridge: false) == 3)
    }

    @Test func ordinaryLocalDownloadsOnlyUseTheSegmentBufferWhenBridged() {
        let item = StreamInfo(streamURL: URL(fileURLWithPath: "/fixture/Film.mp4"),
            quality: .hd1080p, codec: .h264, audio: .aac, source: .webDL, hdr: .sdr,
            fileName: "Film.mp4", sizeBytes: nil, debridService: "local")
        #expect(AVPlayerEngine.preferredForwardBufferDuration(for: item, usesNativeBridge: false) == 1.5)
        #expect(AVPlayerEngine.preferredForwardBufferDuration(for: item, usesNativeBridge: true) == 2.5)
        #expect(AVPlayerEngine.readinessTimeout(for: item) == 12)
    }

    @Test func productionChecksConsentBeforeFallbackAndAgainAtMount() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        func source(_ relative: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent(relative), encoding: .utf8)
        }
        let player = try source("VPStudio/Views/Windows/Player/PlayerView.swift")
        let choose = try #require(player.range(of: "mountedRefusal: mountedRefusal, fallback: PlayerWindowFallback.saved()"))
        let recover = try #require(player.range(of: "PlayerWindowFallback.saved().mayRecover("))
        let construct = try #require(player.range(of: "let prepared = try await ksPlayerEngine.prepare("))
        #expect(choose.lowerBound < recover.lowerBound && recover.lowerBound < construct.lowerBound)
        #expect(player.contains("nativeAlternative: hasNativeOpeningAlternative(after: engineErrors)"))
        let start = try #require(player.range(of: "private func admitPendingDirectStartup"))
        let end = try #require(player.range(of: "private func preparePausedSeekRecovery", range: start.upperBound..<player.endIndex))
        #expect(player[start.upperBound..<end.lowerBound].contains("PlayerWindowFallback.saved() == .allowKSPlayer"))
        let settings = try source("VPStudio/Views/Windows/Settings/Destinations/PlayerSettingsView.swift")
        #expect(settings.contains("@AppStorage(PlayerWindowFallback.storageKey)"))
        #expect(settings.contains("fallback = PlayerWindowFallback.allowKSPlayer"))
    }
}
