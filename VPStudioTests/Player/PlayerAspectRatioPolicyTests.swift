import AVFoundation
import CoreGraphics
import Foundation
import Testing
@testable import VPStudio

@Suite("Player Aspect Ratio Policy")
struct PlayerAspectRatioPolicyTests {

    @Test
    func autoUsesDetectedRatioWhenAvailable() {
        let resolved = PlayerAspectRatioPolicy.resolvedRatio(for: .auto, detectedRatio: 2.39)
        #expect(resolved == 2.39)
    }

    @Test
    func autoFallsBackToDefaultRatio() {
        let resolved = PlayerAspectRatioPolicy.resolvedRatio(for: .auto, detectedRatio: nil)
        #expect(resolved == PlayerAspectRatioPolicy.defaultRatio)
    }

    @Test
    func trackSeedsOnlyUntilTheFirstPictureAndCannotOverrideALaterShape() throws {
        let track = CGSize(width: 1920, height: 1080)
        let wide = CGSize(width: 1920, height: 800)
        var trackReads = 0
        func readTrack() -> CGSize {
            trackReads += 1
            return track
        }
        // #require captures call arguments eagerly, including an autoclosure.
        let opening = PlayerAspectRatioPolicy.presentationChange(.zero, previous: nil, trackSize: readTrack())
        let seed = try #require(opening)
        #expect(seed.size == track)
        let next = PlayerAspectRatioPolicy.presentationChange(wide, previous: seed.ratio, trackSize: readTrack())
        let change = try #require(next)
        #expect(change.ratio == 2.4)
        // Seek flush, broken sample, same aspect at another bitrate, paused picture.
        for size: CGSize? in [nil, .zero, CGSize(width: 1024, height: 1), CGSize(width: 1280, height: 533), wide] {
            let update = PlayerAspectRatioPolicy.presentationChange(size, previous: change.ratio, trackSize: readTrack())
            #expect(update == nil)
        }
        let portrait = CGSize(width: 720, height: 1280)
        let turn = PlayerAspectRatioPolicy.presentationChange(portrait, previous: change.ratio, trackSize: readTrack())
        let rotated = try #require(turn)
        #expect(rotated.ratio == 9.0 / 16)
        #expect(trackReads == 1)
    }

    @Test
    func latePictureSupersedesAnUnusableTrackWithoutNeedingATimeChange() throws {
        let broken = CGSize(width: 1, height: 160)
        #expect(PlayerAspectRatioPolicy.presentationChange(nil, previous: nil, trackSize: broken) == nil)
        let current = CGSize(width: 1440, height: 1080)
        let update = try #require(PlayerAspectRatioPolicy.presentationChange(
            current, previous: nil, trackSize: CGSize(width: 1920, height: 1080)))
        #expect(update.ratio == 4.0 / 3)
        #expect(PlayerAspectRatioPolicy.resolvedRatio(for: .freeform, detectedRatio: update.ratio) == nil)
        #expect(PlayerAspectRatioPolicy.resolvedRatio(for: .sixteenByNine, detectedRatio: update.ratio) == 16.0 / 9)
        #expect(PlayerAspectRatioPolicy.resolvedRatio(for: .auto, detectedRatio: update.ratio) == 4.0 / 3)
    }

    @Test
    func displayLayerUsesCleanApertureAndPixelSpacingOnce() throws {
        var image: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, 720, 480, kCVPixelFormatType_32BGRA, nil, &image)
        #expect(status == kCVReturnSuccess)
        let buffer = try #require(image)
        let spacing = [kCVImageBufferPixelAspectRatioHorizontalSpacingKey as String: 40,
                       kCVImageBufferPixelAspectRatioVerticalSpacingKey as String: 33]
        let aperture = [kCVImageBufferCleanApertureWidthKey as String: 704,
                        kCVImageBufferCleanApertureHeightKey as String: 480,
                        kCVImageBufferCleanApertureHorizontalOffsetKey as String: 0,
                        kCVImageBufferCleanApertureVerticalOffsetKey as String: 0]
        CVBufferSetAttachment(buffer, kCVImageBufferPixelAspectRatioKey, spacing as CFDictionary, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferCleanApertureKey, aperture as CFDictionary, .shouldPropagate)
        let displayed = PlayerAspectRatioPolicy.frameSize(
            image: buffer, pixels: CGSize(width: 720, height: 480), pixelAspect: CGSize(width: 40, height: 33))
        let change = try #require(PlayerAspectRatioPolicy.presentationChange(displayed, previous: 1.5))
        #expect(abs(change.ratio - 16.0 / 9) < 0.0001)
    }

    @Test
    func softwareSurfaceUsesTheRenderedShapeNotJustCodedWidth() throws {
        let coded = CGSize(width: 720, height: 576)
        let size = PlayerAspectRatioPolicy.frameSize(image: nil, pixels: coded, pixelAspect: CGSize(width: 16, height: 15))
        let change = try #require(PlayerAspectRatioPolicy.presentationChange(size, previous: nil))
        #expect(change.ratio == 4.0 / 3)
        #expect(PlayerAspectRatioPolicy.frameSize(image: nil, pixels: coded, pixelAspect: .zero) == nil)
    }

    #if os(visionOS)
    @Test @MainActor
    func autoKeepsTheFreeWindowWidthInsideConsistentSceneBounds() throws {
        for width: CGFloat in [640, 864, 900, 960, 1280, 2400, 3840] {
            for ratio: CGFloat in [0.2, 9.0 / 16, 1, 4.0 / 3, 16.0 / 9, 2.39, 2.4, 5] {
                let fitted = PlayerAspectRatioPolicy.fittedWindow(width: width, ratio: ratio)
                let prefs = PlayerWindowGeometryPreferences.fitted(size: fitted, ratio: ratio)
                #expect(prefs.resizingRestrictions == .uniform)
                #expect(prefs.size == fitted)
                let low = try #require(prefs.minimumSize)
                let high = try #require(prefs.maximumSize)
                #expect(low.width >= 640 && low.height >= 360)
                #expect(high.width <= 3840 && high.height <= 3840)
                #expect((low.width...high.width).contains(fitted.width))
                #expect((low.height...high.height).contains(fitted.height))
                if (360...3840).contains(width / ratio) { #expect(fitted.width == width) }
                for size in [low, fitted, high] { #expect(abs(size.width / size.height - ratio) < 0.0001) }
            }
        }
    }
    #endif

    @Test
    func autoRejectsNonFiniteAndExtremeDetectedRatios() {
        // Non-finite or out-of-bounds detected ratios must fall back to the
        // default rather than driving a degenerate explicit window geometry.
        let degenerates: [CGFloat] = [
            .infinity,
            -.infinity,
            .nan,
            0,
            -2.0,
            0.05,
            12.0,
            10_000,
        ]
        for degenerate in degenerates {
            #expect(PlayerAspectRatioPolicy.resolvedRatio(for: .auto, detectedRatio: degenerate)
                == PlayerAspectRatioPolicy.defaultRatio)
        }
    }

    @Test
    func autoAcceptsRatiosAtTheUsableBounds() {
        #expect(PlayerAspectRatioPolicy.resolvedRatio(for: .auto, detectedRatio: PlayerAspectRatioPolicy.minimumRatio)
            == PlayerAspectRatioPolicy.minimumRatio)
        #expect(PlayerAspectRatioPolicy.resolvedRatio(for: .auto, detectedRatio: PlayerAspectRatioPolicy.maximumRatio)
            == PlayerAspectRatioPolicy.maximumRatio)
    }

    @Test
    func usableRatioBoundsAreFiniteAndOrdered() {
        #expect(PlayerAspectRatioPolicy.minimumRatio == 0.2)
        #expect(PlayerAspectRatioPolicy.maximumRatio == 5.0)
        #expect(PlayerAspectRatioPolicy.minimumRatio < PlayerAspectRatioPolicy.maximumRatio)
        #expect(PlayerAspectRatioPolicy.isUsableRatio(16.0 / 9.0))
        #expect(!PlayerAspectRatioPolicy.isUsableRatio(.infinity))
        #expect(!PlayerAspectRatioPolicy.isUsableRatio(.nan))
        #expect(!PlayerAspectRatioPolicy.isUsableRatio(0))
        #expect(!PlayerAspectRatioPolicy.isUsableRatio(6.0))
        // Every fixed preset must itself resolve within the usable bounds.
        for selection in AspectRatioSelection.allCases {
            if let resolved = PlayerAspectRatioPolicy.resolvedRatio(for: selection, detectedRatio: nil) {
                #expect(PlayerAspectRatioPolicy.isUsableRatio(resolved))
            }
        }
    }

    @Test
    func ratioRejectsNonFiniteResults() {
        // An infinite width slips past the positive-dimension guard but yields a
        // non-finite ratio, which must be rejected so it is never stored.
        #expect(PlayerAspectRatioPolicy.ratio(from: CGSize(width: CGFloat.infinity, height: 1)) == nil)
    }

    @Test
    func fixedRatiosResolveToExpectedValues() throws {
        let sixteenByNine = try #require(PlayerAspectRatioPolicy.resolvedRatio(for: .sixteenByNine, detectedRatio: nil))
        let twentyOneByNine = try #require(PlayerAspectRatioPolicy.resolvedRatio(for: .twentyOneByNine, detectedRatio: nil))
        let fourByThree = try #require(PlayerAspectRatioPolicy.resolvedRatio(for: .fourByThree, detectedRatio: nil))

        #expect(sixteenByNine == CGFloat(16.0 / 9.0))
        #expect(twentyOneByNine == CGFloat(21.0 / 9.0))
        #expect(fourByThree == CGFloat(4.0 / 3.0))
    }

    @Test
    func freeformUnlocksRatioAndUsesLetterboxGravity() {
        #expect(PlayerAspectRatioPolicy.resolvedRatio(for: .freeform, detectedRatio: 16.0 / 9.0) == nil)
        #expect(PlayerAspectRatioPolicy.videoGravity(for: .freeform) == .resizeAspect)
    }

    @Test
    func everyCurrentPresetPreservesTheCompleteDecodedFrame() {
        for selection in AspectRatioSelection.allCases {
            #expect(PlayerAspectRatioPolicy.videoGravity(for: selection) == .resizeAspect)
            #expect(PlayerAspectRatioPolicy.videoGravity(for: selection) != .resizeAspectFill)
        }
    }

    @Test
    func qaValueParsingSupportsUserAndAliasStrings() {
        #expect(AspectRatioSelection(qaValue: "freeflow") == .freeform)
        #expect(AspectRatioSelection(qaValue: "16x9") == .sixteenByNine)
        #expect(AspectRatioSelection(qaValue: "auto") == .auto)
        #expect(AspectRatioSelection(qaValue: "4:3") == .fourByThree)
        #expect(AspectRatioSelection(qaValue: "  CINEMASCOPE  ") == .twentyOneByNine)
        #expect(AspectRatioSelection(qaValue: "unlock") == .freeform)
        #expect(AspectRatioSelection(qaValue: "native") == .auto)
        #expect(AspectRatioSelection(qaValue: "unknown") == nil)
    }

    @Test
    func selectionMetadataMatchesControlSemantics() {
        #expect(AspectRatioSelection.auto.label == "Auto (Native)")
        #expect(AspectRatioSelection.sixteenByNine.icon == "rectangle")
        #expect(AspectRatioSelection.twentyOneByNine.icon == "aspectratio")
        #expect(AspectRatioSelection.fourByThree.icon == "rectangle.portrait")
        #expect(AspectRatioSelection.freeform.icon == "rectangle.dashed")
        #expect(AspectRatioSelection.auto.locksWindowRatio)
        #expect(AspectRatioSelection.freeform.locksWindowRatio == false)
    }

    @Test
    func ratioRejectsDegenerateSizesAndUsesWidthOverHeight() throws {
        #expect(PlayerAspectRatioPolicy.ratio(from: .zero) == nil)
        #expect(PlayerAspectRatioPolicy.ratio(from: CGSize(width: 1920, height: 0)) == nil)
        #expect(PlayerAspectRatioPolicy.ratio(from: CGSize(width: -1920, height: 1080)) == nil)
        let resolved = try #require(PlayerAspectRatioPolicy.ratio(from: CGSize(width: 1920, height: 1080)))
        #expect(abs(resolved - (16.0 / 9.0)) < 0.0001)
    }

    @Test
    func windowAspectSizeIsNilWhenUnlocked() {
        #expect(PlayerAspectRatioPolicy.windowAspectSize(for: nil) == nil)
        let size = PlayerAspectRatioPolicy.windowAspectSize(for: 16.0 / 9.0)
        #expect(size?.height == 9)
        #expect(size?.width == 16)
    }

    @Test
    func windowAspectSizeUsesNineUnitHeightForArbitraryRatio() {
        let size = PlayerAspectRatioPolicy.windowAspectSize(for: 2.0)
        #expect(size?.height == 9)
        #expect(size?.width == 18)
    }

    // MARK: - shouldRequestGeometry (BUG 4: KSPlayer window aspect ratio)

    @Test
    func shouldRequestGeometryRequiresBothRatioAndScene() {
        #expect(PlayerAspectRatioPolicy.shouldRequestGeometry(
            detectedRatio: 16.0 / 9.0,
            sceneAvailable: true
        ) == true)
    }

    @Test
    func shouldRequestGeometryDefersWhenSceneUnavailable() {
        #expect(PlayerAspectRatioPolicy.shouldRequestGeometry(
            detectedRatio: 16.0 / 9.0,
            sceneAvailable: false
        ) == false)
    }

    @Test
    func shouldRequestGeometryDefersWhenRatioMissing() {
        #expect(PlayerAspectRatioPolicy.shouldRequestGeometry(
            detectedRatio: nil,
            sceneAvailable: true
        ) == false)
    }

    @Test
    func shouldRequestGeometryRejectsDegenerateRatios() {
        #expect(PlayerAspectRatioPolicy.shouldRequestGeometry(detectedRatio: 0, sceneAvailable: true) == false)
        #expect(PlayerAspectRatioPolicy.shouldRequestGeometry(detectedRatio: -1.5, sceneAvailable: true) == false)
        #expect(PlayerAspectRatioPolicy.shouldRequestGeometry(detectedRatio: .infinity, sceneAvailable: true) == false)
        #expect(PlayerAspectRatioPolicy.shouldRequestGeometry(detectedRatio: .nan, sceneAvailable: true) == false)
    }
}
