import AVFoundation
import CoreMedia
import Foundation
import Testing
@testable import VPStudio

@Suite("Asset spatial video format")
struct AssetSpatialVideoFormatTests {
    private final class FixtureMarker {}

    @Test func tagged180WithBothEyeFlagsIsNotMultiviewHEVC() async throws {
        let asset = try fixture("SpatialFixture180")
        #expect(await SpatialVideoTitleDetector.detectAssetFormat(from: asset) == .projected(.halfEquirectangular))
        #expect(await !SpatialVideoTitleDetector.detectMVHEVC(from: asset))
    }

    @Test func distinguishesMonoscopic360RectilinearPackingAndAnUntaggedFile() async throws {
        let pano = try fixture("SpatialFixture360")
        let flatPacked = try fixture("SpatialFixtureFlatPacked")
        let untagged = try fixture("SpatialFixtureUntagged")
        #expect(await SpatialVideoTitleDetector.detectAssetFormat(from: pano) == .projected(.equirectangular))
        #expect(await SpatialVideoTitleDetector.detectAssetFormat(from: flatPacked) == .sideBySide)
        #expect(await !SpatialVideoTitleDetector.detectMVHEVC(from: flatPacked))
        #expect(await SpatialVideoTitleDetector.detectAssetFormat(from: untagged) == nil)
    }

    @Test @MainActor func actualProjectionOverridesSBSFilenameForNativeExpansion() async throws {
        let engine = VPPlayerEngine()
        engine.updateStereoMode(from: "Fixture.SBS.mov")
        #expect(engine.requiresCustomStereoSurface)
        #expect(engine.spatialPresentationLabel == "3D")

        let asset = try fixture("SpatialFixture180")
        let format = try #require(await SpatialVideoTitleDetector.detectAssetFormat(from: asset))
        engine.applyAssetSpatialFormat(format)
        #expect(!engine.requiresCustomStereoSurface)
        #expect(!engine.allowsFlatVideoPreviews)
        #expect(engine.spatialPresentationLabel == "180° Video")
        #if os(visionOS)
        #expect(NativeApplePlayerPolicy.canPresent(activeEngine: .avPlayer, hasAVPlayer: true,
            requiresCustomStereoSurface: engine.requiresCustomStereoSurface))
        #expect(!NativeApplePlayerPolicy.canPresent(activeEngine: .ksPlayer, hasAVPlayer: false,
            requiresCustomStereoSurface: engine.requiresCustomStereoSurface))
        #endif
    }

    @Test @MainActor func projectedPresentationDoesNotFollowThePreviousMovie() {
        let engine = VPPlayerEngine()
        engine.applyAssetSpatialFormat(.projected(.equirectangular))
        #expect(engine.spatialPresentationLabel == "360° Video")
        engine.updateStereoMode(from: "A New Movie.mov")
        #expect(engine.nativeVideoProjection == nil && engine.allowsFlatVideoPreviews)

        engine.applyAssetSpatialFormat(.projected(.appleImmersive))
        engine.resetSessionState()
        #expect(engine.spatialPresentationLabel == nil && engine.allowsFlatVideoPreviews)
    }

    @Test func onlyUnpackedDualEyeHEVCIsNativeMultiview() throws {
        let eyes: [String: Any] = [
            kCMFormatDescriptionExtension_HasLeftStereoEyeView as String: true,
            kCMFormatDescriptionExtension_HasRightStereoEyeView as String: true
        ]
        let hevc = try description(codec: kCMVideoCodecType_HEVC, extensions: eyes)
        let avc = try description(codec: kCMVideoCodecType_H264, extensions: eyes)
        #expect(SpatialVideoTitleDetector.assetFormat(from: hevc) == .multiviewHEVC)
        #expect(SpatialVideoTitleDetector.assetFormat(from: avc) == nil)

        var packed = eyes
        packed[kCMFormatDescriptionExtension_ViewPackingKind as String] = kCMFormatDescriptionViewPackingKind_OverUnder
        let overUnder = try description(codec: kCMVideoCodecType_HEVC, extensions: packed)
        #expect(SpatialVideoTitleDetector.assetFormat(from: overUnder) == .overUnder)
        packed[kCMFormatDescriptionExtension_ProjectionKind as String] = "UnrecognizedProjection"
        let unknown = try description(codec: kCMVideoCodecType_HEVC, extensions: packed)
        #expect(SpatialVideoTitleDetector.assetFormat(from: unknown) == nil)
    }

    private func fixture(_ name: String) throws -> AVURLAsset {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let file = Bundle(for: FixtureMarker.self).url(forResource: name, withExtension: "mov")
            ?? root.appendingPathComponent("VPStudioTests/Fixtures/NativeMedia/\(name).mov")
        try #require(FileManager.default.fileExists(atPath: file.path))
        return AVURLAsset(url: file)
    }

    private func description(codec: CMVideoCodecType, extensions: [String: Any]) throws -> CMVideoFormatDescription {
        var format: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreate(allocator: kCFAllocatorDefault, codecType: codec,
            width: 320, height: 160, extensions: extensions as CFDictionary, formatDescriptionOut: &format)
        try #require(status == noErr)
        return try #require(format)
    }
}
