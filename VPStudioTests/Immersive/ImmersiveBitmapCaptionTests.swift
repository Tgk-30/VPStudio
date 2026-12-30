#if os(visionOS)
import RealityKit
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

@Suite("Room bitmap captions")
@MainActor
struct ImmersiveBitmapCaptionTests {
    private final class Track: VPSubtitleTrack {
        let subtitleID = "bitmap"
        let name = "English"
        let languageCode: String? = "en"
        let isForced = false
        let isImageSubtitle = true
        var searches = 0
        let cue: VPSubtitlePart

        init(_ cue: VPSubtitlePart) { self.cue = cue }

        func parts(at time: TimeInterval) -> [VPSubtitlePart] {
            searches += 1
            return (1..<3).contains(time) ? [cue] : []
        }
    }

    private func track(canvas: CGSize) -> Track {
        var cue = VPSubtitlePart(start: 1, end: 3)
        cue.origin = CGPoint(x: canvas.width / 4, y: canvas.height * 0.7)
        cue.bitmapCanvasSize = canvas
        let size = CGSize(width: canvas.width / 4, height: canvas.height / 10)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        cue.image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.green.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }.cgImage
        return Track(cue)
    }

    @Test func midCueEntryUsesThePublishedDisplaySetAndClearsWithTheWindow() throws {
        let track = track(canvas: CGSize(width: 1920, height: 1080))
        let model = VPSubtitleModel()
        model.select(track)
        model.delay = 0.75
        _ = model.update(at: 1.75)
        let searches = track.searches
        let app = AppState()
        let engine = VPPlayerEngine()
        engine.subtitlesEnabled = true
        engine.roomEmbeddedCaptions = ImmersiveEmbeddedCaptions(model: model)
        func regions() -> [BitmapCaptionOverlay.Region] {
            ImmersiveBitmapCaptions.currentRegions(engine: engine, appState: app)
        }
        let region = try #require(regions().first)
        #expect(region.size == CGSize(width: 480, height: 108))
        #expect(region.origin == CGPoint(x: 480, y: 756))
        #expect(region.canvas == track.cue.bitmapCanvasSize)
        #expect(ImmersiveScreenCaptions.currentCaption(engine: engine, appState: app) == nil)
        engine.subtitlesEnabled = false
        #expect(regions().isEmpty)
        engine.subtitlesEnabled = true
        engine.selectedSubtitleTrack = 1
        #expect(regions().isEmpty)
        engine.selectedSubtitleTrack = -1
        app.isNativePlayerExpanded = true
        #expect(regions().isEmpty)
        app.isNativePlayerExpanded = false
        engine.hasPlaybackEnded = true
        #expect(regions().isEmpty)
        engine.hasPlaybackEnded = false
        #expect(regions().count == 1)
        #expect(track.searches == searches)
        _ = model.update(at: 3.75)
        #expect(regions().isEmpty)
        _ = model.update(at: 2)
        #expect(regions().count == 1)
        _ = model.update(at: 0)
        #expect(regions().isEmpty)
        _ = model.update(at: 2)
        model.select(nil)
        #expect(regions().isEmpty)
    }

    @Test(arguments: [Float(16) / 9, 2.39, Float(4) / 3])
    func dvdPixelsFollowTheFittedPictureOnAnXZScreen(aspect: Float) throws {
        let model = VPSubtitleModel()
        model.select(track(canvas: CGSize(width: 720, height: 480)))
        _ = model.update(at: 2)
        let engine = VPPlayerEngine()
        engine.subtitlesEnabled = true
        engine.roomEmbeddedCaptions = ImmersiveEmbeddedCaptions(model: model)
        let stage = ImmersiveBitmapCaptions.canvas
        let renderer = ImageRenderer(content: ImmersiveBitmapCaptions().environment(engine).environment(AppState())
            .frame(width: stage.width, height: stage.height))
        renderer.scale = 1.0 / 3
        let image = try #require(renderer.cgImage)
        let context = try #require(CGContext(data: nil, width: 640, height: 360, bitsPerComponent: 8,
            bytesPerRow: 640 * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 640, height: 360))
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        let ink = (0..<(640 * 360)).filter { pixels[$0 * 4 + 3] > 127 }
        let first = try #require(ink.first)
        let last = try #require(ink.last)
        #expect(ink.count == 160 * 36)
        #expect(first == 252 * 640 + 160)
        #expect(last == 287 * 640 + 319)

        // The source plane has zero Y extent and is pitched about X.
        let mesh = Entity()
        mesh.orientation = simd_quatf(angle: .pi / 2, axis: [1, 0, 0])
        let fit = try #require(RoomScreenPicture.placement(center: [0, 0, -5],
            halfWidth: mesh.convert(position: [1.92, 0, 0], to: nil),
            halfHeight: mesh.convert(position: [0, 0, 1.08], to: nil), eye: .zero, aspect: aspect))
        let picture = Entity(), panel = Entity()
        picture.position = fit.center
        picture.orientation = fit.orientation
        let metres = CGSize(width: 1.92, height: 1.08)
        for scale: Float in [1, 2] {
            ImmersiveBitmapCaptions.attach(panel, to: picture, size: fit.size * scale, canvasMetres: metres)
            let width = min(3.84, 2.16 * aspect) * scale
            let height = width / aspect
            let corner = panel.convert(position: [-0.48, -0.216, 0], to: nil)
            #expect(abs(corner.x + width / 4) < 0.0001)
            #expect(abs(corner.y + height / 5) < 0.0001)
            #expect(abs(corner.z - fit.center.z - RoomScreenPicture.lift) < 0.0001)
            #expect(picture.children.count == 1)
        }
        ImmersiveBitmapCaptions.attach(nil, to: picture, size: fit.size, canvasMetres: metres)
        #expect(panel.parent == nil)
    }
}
#endif
