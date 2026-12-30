import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import Testing
@testable import VPStudio

/// Frame-packed 3D on VPStudio Player: telling half from full packing, tagging
/// frames the way visionOS reads them, the eye order, the container's own 3D
/// flag, and routing a 3D Matroska file to the player that can show it.
@Suite("VPStudio Player 3D")
struct StereoPlaybackTests {
    private let packingKey = kCMFormatDescriptionExtension_ViewPackingKind as String
    private let aspectKey = kCMFormatDescriptionExtension_PixelAspectRatio as String
    private let horizontal = kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing as String
    private let vertical = kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing as String

    @Test func halfAndFullPackingAreToldApartByShapeAndByName() {
        let sbs = StereoFramePacking(.sideBySide)
        #expect(sbs.eyesAreSqueezed(width: 1920, height: 1080))
        #expect(!sbs.eyesAreSqueezed(width: 3840, height: 1080))
        #expect(sbs.eyeDisplaySize(width: 1920, height: 1080) == CGSize(width: 1920, height: 1080))
        #expect(sbs.eyeDisplaySize(width: 3840, height: 1080) == CGSize(width: 1920, height: 1080))
        let ou = StereoFramePacking(.overUnder)
        #expect(ou.eyesAreSqueezed(width: 1920, height: 1080))
        #expect(!ou.eyesAreSqueezed(width: 1920, height: 2160))
        #expect(ou.eyeDisplaySize(width: 1920, height: 1080) == CGSize(width: 1920, height: 1080))
        #expect(ou.eyeDisplaySize(width: 1920, height: 2160) == CGSize(width: 1920, height: 1080))

        #expect(StereoFramePacking.halfHint("Film.2010.3D.1080p.Half-SBS.x264.mkv") == true)
        #expect(StereoFramePacking.halfHint("Film.3D.HSBS.mkv") == true)
        #expect(StereoFramePacking.halfHint("Film.3D.Half-OU.mkv") == true)
        #expect(StereoFramePacking.halfHint("Film.3D.Full-SBS.mkv") == false)
        #expect(StereoFramePacking.halfHint("Film.3D.FSBS.mkv") == false)
        #expect(StereoFramePacking.halfHint("Film.3D.SBS.mkv") == nil)
        #expect(StereoFramePacking.halfHint("Film.3D.H-SBS.mkv") == true)
        #expect(StereoFramePacking.halfHint("Film.3D.Half.OU.mkv") == true)
        // Whole words only: a language or word ending in h/f isn't a hint.
        #expect(StereoFramePacking.halfHint("Film.3D.English-SBS.mkv") == nil)
        #expect(StereoFramePacking.halfHint("Film.3D.French-OU.mkv") == nil)
        #expect(StereoFramePacking.halfHint("Film.3D.Self-SBS.mkv") == nil)
        // The name wins over the shape: full SBS of a 4:3 film is under 3:1.
        let named = StereoFramePacking(mode: .sideBySide, title: "Film.3D.Full-SBS.mkv")
        #expect(named?.isHalf == false)
        #expect(named?.eyesAreSqueezed(width: 2880, height: 1080) == false)
        #expect(StereoFramePacking(mode: .mono) == nil && StereoFramePacking(mode: .mvHevc) == nil && StereoFramePacking(mode: .sphere180) == nil)
    }

    @Test func framesAreTaggedWithCoreMediaKeysWithoutInventingAPixelShape() throws {
        let tags = StereoFramePacking(.sideBySide).extensions()
        #expect(tags[packingKey] as? String == kCMFormatDescriptionViewPackingKind_SideBySide as String)
        #expect(tags[kCMFormatDescriptionExtension_HasLeftStereoEyeView as String] as? Bool == true)
        #expect(tags[kCMFormatDescriptionExtension_HasRightStereoEyeView as String] as? Bool == true)
        #expect(tags[kCMFormatDescriptionExtension_HeroEye as String] as? String == kCMFormatDescriptionHeroEye_Left as String)
        #expect(tags[kCMFormatDescriptionExtension_ProjectionKind as String] as? String
            == kCMFormatDescriptionProjectionKind_Rectilinear as String)
        // CoreMedia refuses a sample whose description disagrees with its
        // buffer, so the frame's own pixel shape passes through untouched.
        #expect(tags[aspectKey] == nil)
        let anamorphic: [String: Any] = [aspectKey: [horizontal: 4, vertical: 3]]
        let kept = try #require(StereoFramePacking(.overUnder).extensions(propagating: anamorphic)[aspectKey] as? [String: Int])
        #expect(kept == [horizontal: 4, vertical: 3])
        #expect(StereoFramePacking(.overUnder).extensions()[packingKey] as? String
            == kCMFormatDescriptionViewPackingKind_OverUnder as String)
    }

    @Test func aHalfPackedFrameIsAcceptedAndItsScreenIsStretchedBackToShape() throws {
        // 1920×1080 half side-by-side: each eye is 960 wide in the file.
        let frame = try Self.buffer(width: 192, height: 108) { _, _ in (0, 0, 0) }
        var cache: CMVideoFormatDescription?
        let sample = try #require(KSCinemaFrameBridge.sampleBuffer(frame, time: .zero, packing: .init(.sideBySide), cache: &cache))
        #expect(CMSampleBufferIsValid(sample) && CMSampleBufferGetImageBuffer(sample) === frame)
        let eye = StereoFramePacking(.sideBySide).eyeDisplaySize(width: 1920, height: 1080)
        let aspect = Float(eye.width / eye.height)
        // Whatever shape RealityKit gives the eye (squeezed 0.89 or full 1.78),
        // the screen ends up 16:9 and fits the window.
        for mesh in [SIMD2<Float>(0.889, 1), SIMD2<Float>(1.778, 1)] {
            let scale = StereoVideoSurface.scale(mesh: mesh, eyeAspect: aspect, in: [1.778, 2])
            let shown = SIMD2(mesh.x * scale.x, mesh.y * scale.y)
            #expect(abs(shown.x / shown.y - 1.778) < 0.01, "\(mesh) → \(shown)")
            #expect(shown.x <= 1.779 && shown.y <= 2.001)
            #expect(scale.y == scale.z)
        }
        #expect(StereoVideoSurface.scale(mesh: .zero, eyeAspect: aspect, in: [1, 1]) == .zero)
        // Level with the window plane the screen lost the depth test and the
        // window showed only its black backing.
        #expect(StereoVideoSurface.depthOffset > 0.001)
        #expect(StereoVideoSurface.scale(mesh: [1.778, 1], eyeAspect: nil, in: [1.778, 1]) == SIMD3(1, 1, 1))
    }

    @Test func theAVPlayerTagsUseTheSameCoreMediaKeys() {
        let apmp = APMPInjector.stereoMetadataExtensions(for: .sideBySide)
        #expect(apmp[kCMFormatDescriptionExtension_HeroEye as String] as? String == kCMFormatDescriptionHeroEye_Left as String)
        #expect(apmp["HeroStereoEye"] == nil)
    }

    @Test func theScreenBridgeTagsFramesOnlyFor3DAndFollowsChanges() throws {
        let buffer = try Self.buffer(width: 32, height: 16) { _, _ in (0, 0, 0) }
        var cache: CMVideoFormatDescription?
        func arrangement(_ packing: StereoFramePacking?) throws -> StereoFramePacking.Arrangement? {
            let sample = try #require(KSCinemaFrameBridge.sampleBuffer(buffer, time: .zero, packing: packing, cache: &cache))
            #expect(CMSampleBufferGetImageBuffer(sample) === buffer)
            return StereoFramePacking.tagged(in: try #require(CMSampleBufferGetFormatDescription(sample)))
        }
        #expect(try arrangement(nil) == nil)
        #expect(try arrangement(.init(.sideBySide)) == .sideBySide)
        #expect(try arrangement(.init(.overUnder)) == .overUnder)
        #expect(try arrangement(nil) == nil)
    }

    @Test func rightEyeFirstFilesAreSwappedSoTheLeftEyeLeads() throws {
        let red: (UInt8, UInt8, UInt8) = (0, 0, 255), blue: (UInt8, UInt8, UInt8) = (255, 0, 0)
        let rotator = NativePictureRotator()
        let sideBySide = try Self.buffer(width: 4, height: 2) { x, _ in x < 2 ? red : blue }
        let swapped = try #require(rotator.swapEyes(sideBySide, sideBySide: true))
        #expect(try Self.pixel(swapped, 0, 0) == blue && Self.pixel(swapped, 3, 1) == red)

        let overUnder = try Self.buffer(width: 2, height: 4) { _, y in y < 2 ? red : blue }
        let flipped = try #require(rotator.swapEyes(overUnder, sideBySide: false))
        #expect(try Self.pixel(flipped, 0, 0) == blue && Self.pixel(flipped, 1, 3) == red)
    }

    /// The pipeline supplies decoded pictures; it is the screen bridge, not
    /// the demuxer, that stamps the stereo description on the displayed sample.
    @MainActor @Test func decodedPackedFramesReachTheScreenInEyeOrder() async throws {
        var cache: CMVideoFormatDescription?
        for (name, expected, half) in [
            ("HalfSBS", StereoFramePacking.Arrangement.sideBySide, true), ("FullSBS", .sideBySide, false),
            ("HalfOU", .overUnder, true), ("FullOU", .overUnder, false)
        ] {
            let (pipeline, opened) = try await NativeEngineFixtures.pipeline("NativePacked\(name).mkv")
            defer { pipeline.stop() }
            try #require(opened.decodesVideo && opened.audioTracks.isEmpty)
            let layout = try #require(opened.stereo)
            let packing = StereoFramePacking(layout.packing == .sideBySide ? .sideBySide : .overUnder)
            #expect(!layout.rightEyeFirst)
            pipeline.start(at: 0)
            let ready = await NativeEngineFixtures.wait(10) { pipeline.video.level.count > 0 }
            try #require(ready, "\(name) produced no decoded picture")
            let first = pipeline.video.pop()
            let decoded = try #require(first)
            let frame = try #require(CMSampleBufferGetImageBuffer(decoded))
            let time = CMSampleBufferGetPresentationTimeStamp(decoded)
            let bridged = KSCinemaFrameBridge.sampleBuffer(frame, time: time, packing: packing, cache: &cache)
            let sample = try #require(bridged)
            let format = try #require(CMSampleBufferGetFormatDescription(sample))
            #expect(StereoFramePacking.tagged(in: format) == expected, "\(name)")
            #expect(CMSampleBufferGetPresentationTimeStamp(sample) == time && time.isNumeric)
            let image = try #require(CMSampleBufferGetImageBuffer(sample))
            let w = CVPixelBufferGetWidth(image), h = CVPixelBufferGetHeight(image)
            #expect(w == (name == "FullSBS" ? 320 : 160) && h == (name == "FullOU" ? 180 : 90))
            #expect(packing.eyesAreSqueezed(width: w, height: h) == half)
            #expect(packing.eyeDisplaySize(width: w, height: h) == CGSize(width: 160, height: 90))
            try #require(CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess)
            defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
            let luma = try #require(CVPixelBufferGetBaseAddressOfPlane(image, 0)).assumingMemoryBound(to: UInt8.self)
            let stride = CVPixelBufferGetBytesPerRowOfPlane(image, 0)
            for y in [h / 4, 3 * h / 4] {
                for x in [w / 4, 3 * w / 4] {
                    let left = expected == .sideBySide ? x < w / 2 : y < h / 2
                    #expect(luma[y * stride + x] == (left ? 48 : 208), "\(name): \(x), \(y)")
                }
            }
        }
    }

    @Test func theContainersOwn3DFlagIsRead() async throws {
        for (name, expected) in [("NativeMediaStereoSBS.mkv", NativeStereoLayout(packing: .sideBySide)),
                                 ("NativeMediaStereoRightLeft.mkv", NativeStereoLayout(packing: .sideBySide, rightEyeFirst: true)),
                                 ("NativeMediaStereoOU.mkv", NativeStereoLayout(packing: .overUnder))] {
            let (pipeline, opened) = try await NativeEngineFixtures.pipeline(name)
            #expect(opened.stereo == expected, "\(name): \(String(describing: opened.stereo))")
            pipeline.stop()
        }
        let (flat, opened) = try await NativeEngineFixtures.pipeline("NativeMediaRotated.mp4")
        #expect(opened.stereo == nil)
        flat.stop()
    }

    @Test func theRemuxBridgeTellsAVPlayerWhatTheContainerSaid() async throws {
        // A remuxed stream can't carry Matroska's StereoMode, so the session
        // reports it from the source it inspected.
        for (name, expected) in [("NativeMediaStereoRightLeft.mkv", NativeStereoLayout(packing: .sideBySide, rightEyeFirst: true)),
                                 ("NativeMediaStereoOU.mkv", NativeStereoLayout(packing: .overUnder))] {
            let file = try NativeEngineFixtures.url(name)
            let owner = try NativeMediaVODSession(maximumVideoLookahead: 0, memoryHeadroom: { true },
                readerFactory: { _ in try NativeMediaFileReader(url: file) })
            _ = try await owner.start(preparingSourceTime: 0)
            #expect(owner.containerStereo == expected, "\(name)")
            owner.stop()
            #expect(owner.containerStereo == nil)
        }
    }

    @Test func aStereoScreenFitsInsideTheWindowLikeAnAspectFitPicture() {
        #expect(StereoVideoSurface.fitScale(mesh: [1.78, 1], in: [0.89, 1]) == 0.5)
        #expect(StereoVideoSurface.fitScale(mesh: [1.78, 1], in: [3.56, 0.5]) == 0.5)
        #expect(StereoVideoSurface.fitScale(mesh: .zero, in: [1, 1]) == 0)
        #expect(StereoVideoSurface.fitScale(mesh: [1, 1], in: .zero) == 0)
    }

    @Test func packed3DMatroskaPlaysInVPStudioPlayerEvenWithAppleAsTheDefault() {
        let selector = PlayerEngineSelector()
        let hevc3D = Fixtures.stream(fileName: "Film.2010.3D.1080p.Half-SBS.x265.mkv")
        #expect(selector.requiresCustomStereoSurface(for: hevc3D))
        #expect(selector.engineOrder(for: hevc3D, playbackMode: .apple) == [.ksPlayer])
        #expect(selector.engineOrder(for: hevc3D, playbackMode: .ksPlayerDirect) == [.ksPlayer])
        let ouMatroska = Fixtures.stream(fileName: "Film.2010.3D.1080p.Half-OU.h265.mkv")
        #expect(selector.engineOrder(for: ouMatroska, playbackMode: .apple) == [.ksPlayer])
        // Every frame-packed container plays in VPStudio Player: a Half-SBS MP4
        // on AVPlayer stalled on the headset once a room took the picture.
        for name in ["Iron Man 3 (2013) 3D HSBS 1080p BluRay H264 DolbyD 5.1 + nickarad.mp4",
                     "Iron Man 3 (2013) 3D HSBS 1080p BluRay H264 DolbyD 5.1", "Film.2010.3D.HSBS.1080p.H264.mkv"] {
            let stream = Fixtures.stream(fileName: name)
            #expect(selector.engineOrder(for: stream, playbackMode: .apple) == [.ksPlayer], "\(name)")
            // If another route ever lands on AVPlayer, the window fallback may still reach VPStudio Player.
            #expect(!selector.requiresProjectedSurface(for: stream))
        }
        // Flat Matroska is unchanged by this rule.
        let flat = Fixtures.stream(fileName: "Film.2010.1080p.x265.mkv")
        #expect(!selector.requiresCustomStereoSurface(for: flat))
        // MV-HEVC: Apple's player first in Apple mode, VPStudio Player as its fallback (batch 43).
        #expect(selector.engineOrder(for: Fixtures.stream(fileName: "Film.MV-HEVC.mov"), playbackMode: .apple) == [.avPlayer, .ksPlayer])
        // 180°/360° video isn't frame-packed 3D: it stays with AVPlayer.
        for name in ["Film.180.VR.h264.mp4", "Film.360.3D.h264.mp4"] {
            let sphere = Fixtures.stream(fileName: name)
            #expect(selector.engineOrder(for: sphere, playbackMode: .apple) == [.avPlayer], "\(name)")
            #expect(selector.requiresProjectedSurface(for: sphere))
        }
    }

    // MARK: - Pixel helpers (BGRA)

    static func buffer(width: Int, height: Int, color: (Int, Int) -> (UInt8, UInt8, UInt8)) throws -> CVPixelBuffer {
        var created: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        #expect(CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attributes, &created) == kCVReturnSuccess)
        let buffer = try #require(created)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let base = try #require(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<height {
            for x in 0..<width {
                let (b, g, r) = color(x, y)
                let p = base + y * stride + x * 4
                p[0] = b; p[1] = g; p[2] = r; p[3] = 255
            }
        }
        return buffer
    }

    static func pixel(_ buffer: CVPixelBuffer, _ x: Int, _ y: Int) throws -> (UInt8, UInt8, UInt8) {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let base = try #require(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
        let p = base + y * CVPixelBufferGetBytesPerRow(buffer) + x * 4
        // Snap to the nearest primary: Core Image may round a channel by one.
        func snap(_ value: UInt8) -> UInt8 { value > 127 ? 255 : 0 }
        return (snap(p[0]), snap(p[1]), snap(p[2]))
    }
}
