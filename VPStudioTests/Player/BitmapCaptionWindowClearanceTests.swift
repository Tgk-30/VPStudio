import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@Suite("Image subtitle clearance in the player window")
struct BitmapCaptionWindowClearanceTests {
    private let stage = CGSize(width: 640, height: 360)
    private let dialogue = [
        CGRect(x: 160, y: 296, width: 110, height: 30),
        CGRect(x: 296, y: 308, width: 104, height: 24)
    ]

    @Test func theDockMovesTheWholeImageCueWithoutReflowingItsParts() {
        let frames = BitmapCaptionPlacement.clearOfWindowControls(dialogue, stage: stage, topInset: 54, bottomInset: 108)
        #expect(frames == dialogue.map { $0.offsetBy(dx: 0, dy: -80) })
        #expect(frames.last?.maxY == 252)
    }

    @Test func hiddenOrDetachedControlsAndAlreadyClearCaptionsPreserveOriginalGeometry() {
        #expect(BitmapCaptionPlacement.clearOfWindowControls(dialogue, stage: stage, topInset: 0, bottomInset: 0) == dialogue)
        let sign = [CGRect(x: 80, y: 110, width: 170, height: 42)]
        #expect(BitmapCaptionPlacement.clearOfWindowControls(sign, stage: stage, topInset: 54, bottomInset: 108) == sign)
        let cropped = [CGRect(x: -255, y: 295, width: 130, height: 30)]
        #expect(BitmapCaptionPlacement.clearOfWindowControls(cropped, stage: stage, topInset: 54, bottomInset: 108) == cropped)
    }

    @Test func aDisplaySetThatSpansBothControlsFitsUniformlyBetweenThem() throws {
        let parts = [CGRect(x: 120, y: 30, width: 100, height: 40),
                     CGRect(x: 220, y: 270, width: 140, height: 40)]
        let framed = BitmapCaptionPlacement.clearOfWindowControls(parts, stage: stage, topInset: 80, bottomInset: 140)
        let top = try #require(framed.first)
        let bottom = try #require(framed.last)
        #expect(top == CGRect(x: 180, y: 80, width: 50, height: 20))
        #expect(bottom == CGRect(x: 230, y: 200, width: 70, height: 20))
        #expect(BitmapCaptionPlacement.clearOfWindowControls(parts, stage: stage, topInset: 300, bottomInset: 80) == parts)
    }

    @Test func bothWindowedEnginesUseControlClearanceWithoutChangingAppleExpanded() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        func read(_ name: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/\(name).swift"), encoding: .utf8)
        }
        let player = try read("PlayerView")
        #expect(player.contains("bitmapBottomControlInset: bitmapCaptionBottomControlInset"))
        #expect(player.contains("topControlInset: sharedCaptionTopInset, bottomControlInset: bitmapCaptionBottomControlInset"))
        #expect(player.contains("showsTransportOverPicture ? sharedCaptionBottomInset : 0"))
        let native = try read("NativeBitmapSubtitlePresentation")
        let compatibility = try read("KSEmbeddedSubtitleOverlay")
        #expect(native.contains("BitmapCaptionOverlay(regions: display.regions.map"))
        #expect(compatibility.contains("bottomControlInset: bitmapBottomControlInset, fallbackBottomInset: bottomInset"))
        #expect(!(try read("NativeApplePlayerPresentation")).contains("BitmapCaptionOverlay("))
    }

    #if os(visionOS)
    @MainActor
    @Test func bitmapDialogueRendersWithBothTheDockAndThePicture() throws {
        let regionSizes = [CGSize(width: 110, height: 30), CGSize(width: 104, height: 24)]
        let origins = [CGPoint(x: 160, y: 296), CGPoint(x: 296, y: 308)]
        let images = try [
            marker(size: regionSizes[0], red: 0, green: 1, blue: 0),
            marker(size: regionSizes[1], red: 0, green: 1, blue: 1)
        ]
        for dockVisible in [false, true] {
            let picture = ZStack {
                Color.black
                renderBitmaps(images: images, sizes: regionSizes, origins: origins, dockVisible: dockVisible)
                if dockVisible {
                    VStack(spacing: 0) {
                        Rectangle().fill(Color(red: 0.24, green: 0.12, blue: 0.28)).frame(height: 54)
                            .overlay(alignment: .leading) { Text("Now Playing").padding(.leading, 22) }
                        Spacer(minLength: 0)
                        Rectangle().fill(Color(red: 0.28, green: 0.10, blue: 0.22)).frame(height: 108)
                            .overlay { Label("Player Controls", systemImage: "play.fill") }
                    }
                    .foregroundStyle(.white)
                }
            }
            .frame(width: stage.width, height: stage.height)
            .environment(\.colorScheme, .dark)
            let raster = ImageRenderer(content: picture)
            raster.scale = 1
            let snapshot = try #require(raster.uiImage)
            let pixels = try #require(snapshot.cgImage)
            #expect(pixels.width == Int(stage.width) && pixels.height == Int(stage.height))
            if let output = ProcessInfo.processInfo.environment["VPSTUDIO_BITMAP_WINDOW_RENDER"] {
                let file = dockVisible ? "controls-visible.png" : "picture-first.png"
                try #require(snapshot.pngData()).write(to: URL(fileURLWithPath: output).appendingPathComponent(file))
            }
        }
    }

    private func renderBitmaps(images: [CGImage], sizes: [CGSize], origins: [CGPoint], dockVisible: Bool) -> some View {
        BitmapCaptionOverlay(regions: images.indices.map { index in
            .init(image: Image(decorative: images[index], scale: 1), size: sizes[index],
                  origin: origins[index], canvas: stage)
        }, videoAspectRatio: 16.0 / 9, fillsVideoSurface: false,
        topControlInset: dockVisible ? 54 : 0, bottomControlInset: dockVisible ? 108 : 0)
    }

    private func marker(size: CGSize, red: CGFloat, green: CGFloat, blue: CGFloat) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: Int(size.width), height: Int(size.height),
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: red, green: green, blue: blue, alpha: 1)
        context.fill(CGRect(origin: .zero, size: size))
        return try #require(context.makeImage())
    }
    #endif
}
