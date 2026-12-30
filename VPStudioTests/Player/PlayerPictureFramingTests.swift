import SwiftUI
import Testing
@testable import VPStudio

@Suite("Window picture framing")
struct PlayerPictureFramingTests {
    private typealias Stage = PlayerPictureFraming.Stage
    private typealias Action = PlayerPictureFraming.Action

    @Test func automaticIsIdentityAndWaitsForAKnownShape() throws {
        let size = CGSize(width: 640, height: 360)
        for ratio in [CGFloat?.none, .nan, .infinity, -1, 0, 30] {
            #expect(Stage(size, ratio: ratio) == nil)
        }
        #expect(Stage(.zero, ratio: 1) == nil)
        #expect(Stage(.init(width: CGFloat.infinity, height: 10), ratio: 2) == nil)
        let bounds = try #require(Stage(size, ratio: 2.4))
        #expect(PlayerPictureFraming.fit.transform(in: bounds).isIdentity)
        #expect(PlayerPictureFraming.fit.applying(.smaller, in: bounds) == .fit)
        #expect(PlayerPictureFraming.fit.applying(.down, in: bounds) == .fit)
    }

    @Test func fillTracksFreeResizeWithoutStretchingAndManualStepsKeepTheirValue() throws {
        let small = try #require(Stage(.init(width: 640, height: 360), ratio: 2.4))
        let wide = try #require(Stage(.init(width: 900, height: 360), ratio: 2.4))
        let filled = PlayerPictureFraming.fit.applying(.fill, in: small)
        #expect(abs(filled.scale(in: small) - 1.35) < 0.0001)
        #expect(abs(filled.scale(in: wide) - 900 / 864) < 0.0001)
        #expect(filled.applying(.larger, in: small).scale(in: wide) == 1.4)
        #expect(filled.applying(.smaller, in: small).scale(in: wide) == 1.3)
        #expect(filled.applying(.larger, in: wide).scale(in: small) == 1.05)
        #expect(filled.applying(.smaller, in: wide) == .fit)
        #expect(filled.applying(.up, in: small) == filled)
        #expect(filled.applying(.left, in: wide) == filled)
    }

    @Test func panCannotExposeNewBarsOnEitherAxisOrAfterResize() throws {
        for ratio: CGFloat in [0.55, 1, 4/3, 16/9, 2.4] {
            let a = try #require(Stage(.init(width: 640, height: 360), ratio: ratio))
            let b = try #require(Stage(.init(width: 713, height: 512), ratio: ratio))
            for step in [1, 17, 30, 36] {
                var picture = PlayerPictureFraming.fit
                for _ in 0..<step { picture = picture.applying(.larger, in: a) }
                #expect(picture.scale(in: a) == CGFloat(100 + min(step, 30) * 5) / 100)
                for action in [Action.left, .up, .right, .down] {
                    for _ in 0..<101 { picture = picture.applying(action, in: a) }
                    #expect(picture == picture.applying(action, in: a))
                    for stage in [a, b] {
                        let transform = picture.transform(in: stage)
                        #expect(transform.a == transform.d && transform.b == 0 && transform.c == 0)
                        let width = min(stage.size.width, stage.size.height * stage.ratio)
                        let height = width / stage.ratio
                        let fitted = CGRect(x: (stage.size.width - width) / 2, y: (stage.size.height - height) / 2,
                                            width: width, height: height)
                        let moved = fitted.applying(transform).insetBy(dx: -0.001, dy: -0.001)
                        #expect(moved.contains(fitted))
                    }
                }
                for _ in 0..<30 { picture = picture.applying(.smaller, in: a) }
                #expect(picture == .fit)
            }
        }
    }

    @Test func episodeChangesRevokeRepeatedNudgesAndOnlySameFileRenewalsKeepTheCrop() throws {
        var session = PlayerWindowPicture()
        let stage = try #require(Stage(CGSize(width: 640, height: 360), ratio: 2.4))
        session.begin()
        let old = try #require(session.editor)
        session.adjust(.fill, in: stage, editor: old)
        let initial = session.framing
        #expect(initial != .fit)
        session.replaceSource(sameFile: true)
        #expect(session.editor == nil && session.framing == initial)
        session.begin()
        let next = try #require(session.editor)
        session.adjust(.fit, in: stage, editor: old)
        #expect(session.framing == initial)
        session.adjust(.right, in: stage, editor: next)
        #expect(session.framing != initial)
        session.finish()
        session.replaceSource()
        session.begin()
        session.adjust(.larger, in: stage, editor: next)
        #expect(session.editor != nil && session.framing == .fit)
    }

    @Test func captionCanvasTracksTheVisiblePictureAndLeavesRoomForTheEditor() throws {
        let size = CGSize(width: 640, height: 480)
        let stage = try #require(Stage(size, ratio: 2))
        let framing = PlayerPictureFraming.fit.applying(.fill, in: stage).applying(.right, in: stage)
        let canvas = try #require(NativeWindowCaptionGeometry.Canvas(stage: size, videoAspectRatio: 2,
            topInset: 70, bottomInset: 90, pictureFraming: framing))
        #expect(abs(canvas.picture.minX + 153.6) < 0.0001)
        #expect(canvas.picture.size == CGSize(width: 960, height: 480))
        #expect(canvas.visiblePicture == CGRect(origin: .zero, size: size))
        #expect(canvas.usable.minY >= 70 && canvas.usable.maxY <= 390)
        let tiles = [CGRect(x: 5, y: 367, width: 152, height: 24), CGRect(x: 157, y: 367, width: 100, height: 24)]
        let moved = BitmapCaptionPlacement.reframed(tiles, stage: size, videoAspectRatio: 2, framing: framing)
        let visible = BitmapCaptionPlacement.clearOfWindowControls(moved, stage: size, topInset: 70, bottomInset: 90)
        #expect(visible[0].minX == 0 && visible[0].maxX == visible[1].minX)
        #expect(visible[0].maxY == 390 && visible[1].maxY == 390)
        #expect(visible.map(\.size) == tiles.map(\.size))
        #expect(BitmapCaptionPlacement.reframed(tiles, stage: size, videoAspectRatio: 2, framing: .fit) == tiles)
    }

    #if os(visionOS)
    @MainActor @Test func syntheticPictureChangesWithoutScalingTheDockOrDialogue() throws {
        let caption = try #require(NativeWindowCaptionContent.plain("Wait for the light."))
        for (key, width, height, type) in [("regular", 640, 360, DynamicTypeSize.large),
                                         ("narrow", 480, 360, .accessibility5), ("wide", 880, 480, .accessibility5)] {
            let size = CGSize(width: width, height: height)
            let stage = try #require(Stage(size, ratio: 2.4))
            let fill = PlayerPictureFraming.fit.applying(.fill, in: stage)
            let panned = (0..<20).reduce(fill.applying(.larger, in: stage)) { result, _ in
                result.applying(.right, in: stage)
            }
            var barHeight: CGFloat?
            for (style, framing) in [("fit", PlayerPictureFraming.fit), ("fill", fill), ("pan", panned)] {
                let editor = PlayerPictureControls(framing: framing, stage: stage, onAdjust: { _ in }, onDone: {})
                    .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, type)
                let bar = ImageRenderer(content: editor.frame(width: size.width - 40))
                let barImage = try #require(bar.uiImage)
                #expect(barImage.size.width == size.width - 40)
                #expect(barImage.size.height <= 132)
                if let barHeight { #expect(barHeight == barImage.size.height) }
                barHeight = barImage.size.height
                let inset = barImage.size.height + 28
                let view = ZStack(alignment: .bottom) {
                    Color.black
                    ZStack {
                        LinearGradient(colors: [.indigo, .teal, .orange], startPoint: .leading, endPoint: .trailing)
                            .frame(height: size.width / stage.ratio)
                        Circle().fill(.white).frame(width: 14, height: 14)
                            .offset(y: -size.height / 8)
                    }
                    .frame(width: size.width, height: size.height)
                    .modifier(PlayerPictureTransform(framing: framing, ratio: stage.ratio)).clipped()
                    NativeWindowCaptionLayer(content: caption, fontSize: 25, appearance: .default, topInset: 12,
                        bottomInset: inset, videoAspectRatio: stage.ratio, pictureFraming: framing)
                    editor.padding(.horizontal, 20).padding(.bottom, 16)
                }
                .frame(width: size.width, height: size.height)
                .environment(\.colorScheme, .dark)
                let image = try #require(ImageRenderer(content: view).uiImage)
                #expect(image.size == size)
                let pixels = try #require(image.cgImage)
                // The wide 880-point sample reaches 135%: only 154 points of
                // travel remain before its left edge would expose the backdrop.
                let requestedTravel = min(size.width * 0.2, key == "wide" ? 154 : size.width)
                let expectedX = size.width / 2 + (style == "pan" ? requestedTravel : 0)
                try checkPixels(pixels, fitted: style == "fit", expectedX: expectedX,
                    captionBottom: height - Int(inset))
                if let path = ProcessInfo.processInfo.environment["VPSTUDIO_PICTURE_RENDER"] {
                    let url = URL(fileURLWithPath: path).appendingPathComponent("\(key)-\(style).png")
                    try #require(image.pngData()).write(to: url)
                }
            }
        }
    }
    // Sample the actual render, not the requested transform: a missing or
    // clipped GeometryEffect would still return the correct proposed size.
    private func checkPixels(_ image: CGImage, fitted: Bool, expectedX: CGFloat, captionBottom: Int) throws {
        let width = image.width
        let context = try #require(CGContext(data: nil, width: width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: image.height))
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        let stride = context.bytesPerRow
        let center = width / 2
        let top = pixels[4 * stride + center]
        #expect(fitted ? top < 5 : top > 60)
        let marker = (0..<(image.height * 2 / 5)).flatMap { y in
            (0..<width).filter { pixels[y * stride + $0] > 248 }
        }
        let left = try #require(marker.min())
        let right = try #require(marker.max())
        #expect(abs(CGFloat(left + right + 1) / 2 - expectedX) <= 1)
        // The synthetic text capsule is dark over a bright horizontal gradient.
        // Its baseline stays above the editor even with the two-row controls.
        let darkRows = (captionBottom - 60 ..< captionBottom + 10).filter { y in
            (center - 90 ..< center + 90).filter { pixels[y * stride + $0] < 100 }.count > 60
        }
        let first = try #require(darkRows.first)
        let last = try #require(darkRows.last)
        #expect(last < captionBottom && last - first >= 40)
        #expect(captionBottom - last <= 2)
    }
    #endif
}
