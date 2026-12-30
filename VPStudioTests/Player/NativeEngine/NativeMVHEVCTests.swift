import CoreMedia
import CoreVideo
import Foundation
import Libavutil
import Testing
import VideoToolbox
@testable import VPStudio

/// MV-HEVC in VPStudio Player (batch 43), on silent fixtures made on the Mac
/// with Apple's encoder (review/fixes/batch43/probe/make_mvhevc.swift):
/// 640×360, 2 s, 24 fps, B-frames, no audio stream. The left eye has a bright
/// bar at x = 160 and the right eye at x = 198. `BaseOnly` has its `lhvC`
/// box renamed `free`; `Reversed` sets `stri`'s eye-views-reversed bit.
///
/// The decode tests need VideoToolbox's MV-HEVC decoder in the test host;
/// where it is missing they are skipped (visible as skipped, not passed).
/// The Mac-side probe (decode_mvhevc.swift) is the evidence there.
@Suite("MV-HEVC in VPStudio Player", .serialized)
struct NativeMVHEVCTests {
    static let stereo = "NativeMVHEVCStereo.mov"

    static func views(_ name: String) throws -> NativeMVHEVCViews {
        let reader = try NativeMediaFileReader(url: try NativeEngineFixtures.url(name))
        return NativeMVHEVCViews(boxes: try NativeEngineISOAmbient.sampleEntryBoxes(
            trackID: 1, names: NativeMVHEVCViews.boxNames, from: reader))
    }

    /// Whether this host's VideoToolbox decodes both MV-HEVC layers.
    static let decoderAvailable: Bool = {
        guard let views = try? NativeMVHEVCTests.views(NativeMVHEVCTests.stereo) else { return false }
        return (try? NativeMVHEVCDecoder(views: views, width: 640, height: 360, tenBit: false, fullRange: false,
                                         timeBase: AVRational(num: 1, den: 600), period: CMTime(value: 1, timescale: 24),
                                         reorderDepth: 2)) != nil
    }()

    private func pipeline(_ name: String, hardware: Bool = true) async throws -> NativeEnginePipeline {
        let url = try NativeEngineFixtures.url(name)
        let input = try await Task.detached {
            try NativeMediaInput(reader: NativeMediaFileReader(url: url), container: .isoBaseMedia)
        }.value
        return NativeEnginePipeline(input: input, hardwareDecodingEnabled: hardware)
    }

    private struct Frame { let seconds: Double; let width: Int; let bars: (left: Int, right: Int) }

    private func frames(_ pipe: NativeEnginePipeline, limit: Int = .max) async throws -> [Frame] {
        var result: [Frame] = []
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline, result.count < limit {
            if let sample = pipe.video.pop() {
                guard !NativeEngineSamples.isHidden(sample) else { continue }
                let image = try #require(CMSampleBufferGetImageBuffer(sample))
                result.append(Frame(seconds: CMSampleBufferGetPresentationTimeStamp(sample).seconds,
                                    width: CVPixelBufferGetWidth(image), bars: Self.bars(image)))
            } else if pipe.video.isDrained {
                break
            } else {
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        return result
    }

    /// The first bright luma column in each half of the packed picture's middle row.
    static func bars(_ image: CVPixelBuffer) -> (left: Int, right: Int) {
        CVPixelBufferLockBaseAddress(image, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        let half = CVPixelBufferGetWidth(image) / 2
        let y = CVPixelBufferGetHeight(image) / 2
        let row = CVPixelBufferGetBytesPerRowOfPlane(image, 0)
        guard let base = CVPixelBufferGetBaseAddressOfPlane(image, 0) else { return (-1, -1) }
        let format = CVPixelBufferGetPixelFormatType(image)
        let wide = format == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange || format == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
        func bright(_ x: Int) -> Bool {
            wide ? base.load(fromByteOffset: y * row + x * 2, as: UInt16.self) >> 6 > 600
                 : base.load(fromByteOffset: y * row + x, as: UInt8.self) > 150
        }
        let left = (0..<half).first(where: bright) ?? -1
        let right = (half..<(half * 2)).first(where: bright).map { $0 - half } ?? -1
        return (left, right)
    }

    // MARK: Recognition (container boxes, not the name)

    @Test func theSampleEntryTellsTwoViewsFromOneAndWhichEyeIsTheBase() throws {
        let stereo = try Self.views(Self.stereo)
        #expect(stereo.isMultiview && stereo.hasBothEyes && !stereo.baseIsRight)
        #expect(stereo.hvcC != nil && stereo.lhvC != nil)
        let reversed = try Self.views("NativeMVHEVCReversed.mov")
        #expect(reversed.isMultiview && reversed.baseIsRight)
        let baseOnly = try Self.views("NativeMVHEVCBaseOnly.mov")
        #expect(!baseOnly.isMultiview && baseOnly.claimsStereoWithoutSecondLayer && baseOnly.lhvC == nil)
        // The repository's own fixtures: an Apple multiview file, and APMP
        // frame-packed video, which declares both eyes in one picture and must
        // keep its own route.
        #expect(try Self.views("SpatialFixtureMultiview.mov").isMultiview)
        let packed = try Self.views("SpatialFixtureFlatPacked.mov")
        #expect(!packed.isMultiview && !packed.claimsStereoWithoutSecondLayer && !packed.hasBothEyes)
        // An ordinary HEVC file says nothing about views.
        let plain = NativeMVHEVCViews(boxes: [:])
        #expect(!plain.isMultiview && !plain.claimsStereoWithoutSecondLayer)
    }

    @Test func aFileThatClaimsTwoViewsWithoutTheSecondLayerRefusesSoAnotherPlayerCanTry() async throws {
        let pipe = try await pipeline("NativeMVHEVCBaseOnly.mov")
        defer { pipe.stop() }
        do {
            _ = try await Task.detached { try pipe.open() }.value
            Issue.record("a one-eyed MV-HEVC file opened in VPStudio Player")
        } catch let failure as NativeEnginePipeline.Failure {
            #expect(failure == .unsupportedVideo("mv-hevc second view"))
            // A format refusal, which hands the file to the next engine.
            let reason = NativeEngineFallback.classify(failure)
            #expect(NativeEngineFallback.allowsHandOver(reason), "\(reason)")
        }
    }

    // MARK: Decode (both views, packed side by side)

    @Test(.enabled(if: NativeMVHEVCTests.decoderAvailable, "this host's VideoToolbox has no MV-HEVC decoder"),
          arguments: [true, false])
    func bothViewsArriveAsOnePackedPictureInPresentationOrder(hardwareSetting: Bool) async throws {
        // The hardware-decoding setting doesn't choose this decoder: MV-HEVC
        // always uses VideoToolbox's two-layer session.
        let pipe = try await pipeline(Self.stereo, hardware: hardwareSetting)
        defer { pipe.stop() }
        let opened = try await Task.detached { try pipe.open() }.value
        #expect(opened.stereo?.packing == .sideBySide && opened.stereo?.fullResolutionPerEye == true)
        #expect(opened.stereo?.rightEyeFirst == false)
        #expect(opened.audioTracks.isEmpty)
        pipe.start(at: 0)
        let result = try await frames(pipe)
        #expect(result.count == 48)
        #expect(result.allSatisfy { $0.width == 1_280 })
        // Decode order differs from display order in this fixture (B-frames).
        #expect(zip(result, result.dropFirst()).allSatisfy { $0.seconds < $1.seconds }, "\(result.map(\.seconds))")
        // Both eyes are in every packed picture, so a paused Swap Eyes has the
        // other eye's picture to show.
        let wrong = result.filter { abs($0.bars.left - 160) > 2 || abs($0.bars.right - 198) > 2 }
        #expect(wrong.isEmpty, "bars \(wrong.prefix(3).map { "\($0.bars)" })")
    }

    @Test(.enabled(if: NativeMVHEVCTests.decoderAvailable, "this host's VideoToolbox has no MV-HEVC decoder"))
    func tenBitViewsArePackedWithoutLosingEitherEye() async throws {
        let pipe = try await pipeline("NativeMVHEVCStereo10.mov")
        defer { pipe.stop() }
        _ = try await Task.detached { try pipe.open() }.value
        pipe.start(at: 0)
        let result = try await frames(pipe, limit: 12)
        #expect(result.count == 12)
        #expect(result.allSatisfy { abs($0.bars.left - 160) <= 2 && abs($0.bars.right - 198) <= 2 }, "\(result.map { "\($0.bars)" })")
    }

    @Test(.enabled(if: NativeMVHEVCTests.decoderAvailable, "this host's VideoToolbox has no MV-HEVC decoder"))
    func aReversedFileShowsTheBaseLayerToTheRightEye() async throws {
        let pipe = try await pipeline("NativeMVHEVCReversed.mov")
        defer { pipe.stop() }
        let opened = try await Task.detached { try pipe.open() }.value
        #expect(opened.stereo?.rightEyeFirst == true)
    }

    @Test(.enabled(if: NativeMVHEVCTests.decoderAvailable, "this host's VideoToolbox has no MV-HEVC decoder"))
    func aSeekNeverShowsAPictureFromBeforeIt() async throws {
        let pipe = try await pipeline(Self.stereo)
        defer { pipe.stop() }
        _ = try await Task.detached { try pipe.open() }.value
        pipe.start(at: 0)
        _ = try await frames(pipe, limit: 6)
        pipe.seek(to: 1.0)
        let after = try await frames(pipe)
        #expect(!after.isEmpty)
        #expect(after.allSatisfy { $0.seconds >= 1.0 - 0.001 }, "\(after.prefix(4).map(\.seconds))")
        #expect(zip(after, after.dropFirst()).allSatisfy { $0.seconds < $1.seconds })
    }

    @Test(.enabled(if: NativeMVHEVCTests.decoderAvailable, "this host's VideoToolbox has no MV-HEVC decoder"))
    func closingWhileDecodingDeliversNothingLater() async throws {
        let pipe = try await pipeline(Self.stereo)
        _ = try await Task.detached { try pipe.open() }.value
        pipe.start(at: 0)
        _ = try await frames(pipe, limit: 1)
        pipe.stop()
        // With room again, a decoder that went on would fill it. Only the picture being decoded at the stop may still arrive.
        while pipe.video.pop() != nil {}
        try await Task.sleep(for: .milliseconds(300))
        #expect(pipe.video.level.count <= 1, "\(pipe.video.level.count) pictures after the stop")
    }

    // MARK: The system takes the decoder back

    @Test func aSessionTakenBackIsToldFromAPictureThatFails() {
        typealias Failure = NativeMVHEVCDecoder.Failure
        for status in [kVTInvalidSessionErr, kVTVideoDecoderNotAvailableNowErr, kVTVideoDecoderRemovedErr] {
            #expect(Failure.picture(status, hasDecoded: false) == .lost(status))
            #expect(Failure.picture(status, hasDecoded: true) == .lost(status))
        }
        for status in [kVTVideoDecoderMalfunctionErr, kVTSessionMalfunctionErr] {
            #expect(Failure.picture(status, hasDecoded: false) == .decode(status))
            #expect(Failure.picture(status, hasDecoded: true) == .lost(status))
        }
        #expect(Failure.picture(kVTVideoDecoderBadDataErr, hasDecoded: true) == .decode(kVTVideoDecoderBadDataErr))
    }

    /// A film this hardware cannot decode fails at once, so that Apple's player gets its turn without a wait.
    @Test(.enabled(if: NativeMVHEVCTests.decoderAvailable, "this host's VideoToolbox has no MV-HEVC decoder"))
    func aMalfunctionAtTheFirstPictureEndsTheFilmAtOnce() async throws {
        let pipe = try await pipeline(Self.stereo)
        defer { pipe.stop() }
        _ = try await Task.detached { try pipe.open() }.value
        try #require(pipe.mvhevc).answer(kVTVideoDecoderMalfunctionErr)
        pipe.start(at: 0)
        #expect(await NativeEngineFixtures.wait(5) { pipe.currentFailure == .unsupportedVideo("mv-hevc") }, "no failure")
        #expect(!pipe.decoderIsLost)
    }

    /// No failure, nothing read on meanwhile, and the next seek brings both eyes back.
    @Test(.enabled(if: NativeMVHEVCTests.decoderAvailable, "this host's VideoToolbox has no MV-HEVC decoder"))
    func aLostSessionWaitsForASeek() async throws {
        let pipe = try await pipeline(Self.stereo)
        defer { pipe.stop() }
        _ = try await Task.detached { try pipe.open() }.value
        pipe.start(at: 0)
        #expect(try await frames(pipe, limit: 4).count == 4)
        try #require(pipe.mvhevc).loseSession()
        try #require(await NativeEngineFixtures.wait(5) { _ = pipe.video.pop(); return pipe.decoderIsLost })
        #expect(await !NativeEngineFixtures.wait(0.5) { !pipe.decoderHasWork }, "the waiting packets were thrown away")
        #expect(pipe.currentFailure == nil && !pipe.video.isDrained)
        pipe.seek(to: 0.5)
        #expect(!pipe.decoderIsLost)
        let after = try await frames(pipe)
        #expect(after.count == 36 && abs((after.first?.seconds ?? 0) - 0.5) < 0.001, "\(after.count) from \(after.first?.seconds ?? -1)")
        #expect(after.allSatisfy { abs($0.bars.left - 160) <= 2 && abs($0.bars.right - 198) <= 2 })
    }

    /// `sessions`: how often in a row the system takes it back.
    @MainActor
    @Test(.enabled(if: NativeMVHEVCTests.decoderAvailable, "this host's VideoToolbox has no MV-HEVC decoder"), arguments: [1, 3])
    func aFilmWithTwoViewsGoesOnAfterItsDecoderWasTakenBack(sessions: Int) async throws {
        let stage = try await TwoViewStage()
        defer { stage.player.close() }
        try #require(stage.player.pipeline?.mvhevc).loseSession(times: sessions)
        #expect(await NativeEngineFixtures.wait(10) { stage.player.currentTime > 1.6 }, "\(stage.player.state) at \(stage.player.currentTime)")
        #expect(stage.flushes.count == sessions, "\(stage.flushes.count) tries")
        #expect(stage.player.pipeline?.currentFailure == nil && !stage.player.isPlayingBaseView)
    }

    @MainActor
    @Test(.enabled(if: NativeMVHEVCTests.decoderAvailable, "this host's VideoToolbox has no MV-HEVC decoder"))
    func aFilmWithTwoViewsWaitsOffTheDisplay() async throws {
        let stage = try await TwoViewStage()
        defer { stage.player.close() }
        var isShown = false
        stage.player.mayDecode = { isShown }
        try #require(stage.player.pipeline?.mvhevc).loseSession()
        try #require(await NativeEngineFixtures.wait(5) { stage.player.state == .buffering }, "\(stage.player.state)")
        let place = stage.player.currentTime
        #expect(await !NativeEngineFixtures.wait(1.5) { stage.player.state != .buffering }, "\(stage.player.state)")
        #expect(stage.flushes.count == 0)
        isShown = true
        #expect(await NativeEngineFixtures.wait(10) { stage.player.currentTime > min(1.6, place + 0.3) }, "\(stage.player.state)")
        #expect(stage.flushes.count == 1)
    }

    /// A picture that is damaged can be answered like a decoder the system took. With the app on the display all the time the
    /// film ends soon, with the reason it always had; after an absence the system gets its full time. The clock runs five times
    /// as fast here.
    @MainActor
    @Test(.enabled(if: NativeMVHEVCTests.decoderAvailable, "this host's VideoToolbox has no MV-HEVC decoder"), arguments: [false, true])
    func aFilmWithTwoViewsWhosePicturesAllFailEnds(wasAway: Bool) async throws {
        let stage = try await TwoViewStage()
        defer { stage.player.close() }
        let player = stage.player, began = ProcessInfo.processInfo.systemUptime
        player.machineClock = { began + (ProcessInfo.processInfo.systemUptime - began) * 5 }
        player.mayDecode = { !wasAway }
        try #require(player.pipeline?.mvhevc).answer(kVTVideoDecoderMalfunctionErr, times: 1_000)
        if wasAway {
            try #require(await NativeEngineFixtures.wait(5) { player.state == .buffering }, "\(player.state)")
            player.mayDecode = { true }
        }
        let all = wasAway ? NativeEnginePlayer.decoderTriesAllowed : NativeEnginePlayer.decoderTriesForAPicture
        let reason = wasAway ? NativeEnginePlayer.decoderWithheld : "\(NativeEnginePipeline.Failure.unsupportedVideo("mv-hevc"))"
        #expect(await NativeEngineFixtures.wait(30) { player.state == .failed(reason) }, "\(player.state)")
        #expect(stage.flushes.count == all, "\(stage.flushes.count) tries")
    }

    /// Paused, the loss shows only when something is decoded again: here at a jump.
    @MainActor
    @Test(.enabled(if: NativeMVHEVCTests.decoderAvailable, "this host's VideoToolbox has no MV-HEVC decoder"))
    func aPausedFilmWithTwoViewsStaysPausedAtItsPlace() async throws {
        let stage = try await TwoViewStage(autoplay: false)
        defer { stage.player.close() }
        let player = stage.player
        // Until as many pictures wait as may, so that the next packet is the jump's.
        try await Task.sleep(for: .milliseconds(500))
        try #require(player.pipeline?.mvhevc).loseSession()
        player.seek(to: 1)
        #expect(await NativeEngineFixtures.wait(10) { stage.flushes.count == 2 && player.state == .paused },
                "\(player.state), \(stage.flushes.count) flushes")
        #expect(await !NativeEngineFixtures.wait(0.5) { player.state != .paused }, "\(player.state)")
        #expect(abs(player.currentTime - 1) < 0.05 && player.pipeline?.currentFailure == nil, "at \(player.currentTime)")
        player.play()
        #expect(await NativeEngineFixtures.wait(10) { player.currentTime > 1.4 }, "\(player.state) at \(player.currentTime)")
    }

    /// The film plays, with a second or more still to be decoded, or stands at its beginning.
    @MainActor
    private struct TwoViewStage {
        final class Flushes: @unchecked Sendable {
            private let lock = NSLock()
            private var number = 0
            var count: Int { lock.withLock { number } }
            func add() { lock.withLock { number += 1 } }
        }
        let player = NativeEnginePlayer(muted: true)
        let flushes = Flushes()

        init(autoplay: Bool = true) async throws {
            let flushes = self.flushes, flush = player.flushVideo
            player.flushVideo = { renderer, done in
                flushes.add()
                flush(renderer, done)
            }
            player.mayDecode = { true }
            await player.open(try await ContainerFixtures.open(NativeMVHEVCTests.stereo), autoplay: autoplay)
            let player = self.player
            try #require(await NativeEngineFixtures.wait(5) {
                autoplay ? player.state == .playing && player.currentTime > 0.1 : player.state == .paused
            }, "\(player.diagnostics)")
        }
    }

    // MARK: Routing

    @Test func movMVHEVCPlaysInTheDefaultPlayerWithTheOtherAsFallback() throws {
        let selector = PlayerEngineSelector()
        let stream = Fixtures.stream(codec: .h265, fileName: "Spatial.Video.MV-HEVC.mov")
        for bridge in [true, false] {
            #expect(selector.engineOrder(for: stream, playbackMode: .ksPlayerDirect, nativeBridgeSupported: bridge)
                    == [.ksPlayer, .avPlayer])
            #expect(selector.engineOrder(for: stream, playbackMode: .apple, nativeBridgeSupported: bridge)
                    == [.avPlayer, .ksPlayer])
        }
        #expect(selector.admitsAppleExpanded(stream))
        #expect(!selector.requiresCustomStereoSurface(for: stream))
    }

    @Test func mkvOrNamelessMVHEVCKeepsTodaysAppleRoute() throws {
        let selector = PlayerEngineSelector()
        for name in ["Spatial.MV-HEVC.mkv", "Spatial.MV-HEVC", "Spatial.MV-HEVC.webm"] {
            let stream = Fixtures.stream(codec: .h265, fileName: name)
            for mode in PlayerPlaybackMode.allCases {
                #expect(selector.engineOrder(for: stream, playbackMode: mode, nativeBridgeSupported: false) == [.avPlayer],
                        "\(name) \(mode)")
            }
        }
    }

    @Test func settingsNoLongerSayVPStudioPlayerCannotPlaySpatialVideo() {
        #expect(!PlayerPlaybackMode.directWarning.contains("spatial"))
        #expect(PlayerPlaybackMode.directWarning.contains("180° and 360° video still require Apple's player"))
    }
}
