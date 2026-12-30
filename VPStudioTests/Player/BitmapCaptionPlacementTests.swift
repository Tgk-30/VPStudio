import CoreGraphics
import Testing
@testable import VPStudio

@Suite("Bitmap caption placement")
struct BitmapCaptionPlacementTests {
    private let canvas = CGSize(width: 1920, height: 1080)
    private let image = CGSize(width: 384, height: 108)

    @Test func aspectFitUsesThePictureInsteadOfTheWindowOrControls() {
        let result = BitmapCaptionPlacement.frame(
            image: image, origin: CGPoint(x: 192, y: 864), canvas: canvas,
            stage: CGSize(width: 960, height: 680), videoAspectRatio: nil,
            fillsVideoSurface: false, bottomInset: 160
        )
        #expect(result == CGRect(x: 96, y: 502, width: 192, height: 54))
    }

    @Test func aspectFitHonorsPillarboxing() {
        let result = BitmapCaptionPlacement.frame(
            image: CGSize(width: 100, height: 40), origin: CGPoint(x: 40, y: 60),
            canvas: CGSize(width: 400, height: 300), stage: CGSize(width: 1000, height: 600),
            videoAspectRatio: nil, fillsVideoSurface: false, bottomInset: 0
        )
        #expect(result == CGRect(x: 180, y: 120, width: 200, height: 80))
    }

    @Test func aspectFillKeepsPositionsRelativeToTheCroppedPicture() {
        let square = CGSize(width: 1080, height: 1080)
        let result = BitmapCaptionPlacement.frame(
            image: image, origin: CGPoint(x: 192, y: 108), canvas: canvas,
            stage: square, videoAspectRatio: 16.0 / 9, fillsVideoSurface: true, bottomInset: 0
        )
        #expect(result == CGRect(x: -228, y: 108, width: 384, height: 108))
    }

    @Test func observedDisplayAspectCanDifferFromTheBitmapCanvas() {
        let result = BitmapCaptionPlacement.frame(
            image: CGSize(width: 360, height: 120), origin: CGPoint(x: 180, y: 240),
            canvas: CGSize(width: 720, height: 480), stage: CGSize(width: 960, height: 720),
            videoAspectRatio: 16.0 / 9, fillsVideoSurface: false, bottomInset: 0
        )
        #expect(result == CGRect(x: 240, y: 360, width: 480, height: 135))
    }

    @Test(arguments: [nil as CGSize?, CGSize.zero, CGSize(width: 319, height: 240)])
    func absentOrInconsistentCanvasUsesABoundedReadableFallback(missingCanvas: CGSize?) throws {
        let result = try #require(BitmapCaptionPlacement.frame(
            image: image, origin: CGPoint(x: 192, y: 864), canvas: missingCanvas,
            stage: CGSize(width: 900, height: 600), videoAspectRatio: 16.0 / 9,
            fillsVideoSurface: false, bottomInset: 68))
        #expect(result.size.width == 512)
        #expect(result.midX == 450)
        #expect(result.maxY == 520)
        #expect(result.size.height == 144)
    }

    @Test func unusableBitmapOrStageDoesNotCreateALayoutFrame() {
        for size in [CGSize.zero, CGSize(width: -1, height: 200), CGSize(width: CGFloat.infinity, height: 200)] {
            #expect(BitmapCaptionPlacement.frame(image: size, origin: .zero, canvas: canvas, stage: canvas,
                videoAspectRatio: nil, fillsVideoSurface: false, bottomInset: 0) == nil)
            #expect(BitmapCaptionPlacement.frame(image: image, origin: .zero, canvas: canvas, stage: size,
                videoAspectRatio: nil, fillsVideoSurface: false, bottomInset: 0) == nil)
        }
    }
}
