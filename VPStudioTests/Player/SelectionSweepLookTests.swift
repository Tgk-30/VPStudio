import SwiftUI
import Testing
import UIKit
@testable import VPStudio

#if os(visionOS)
/// Batch 6 item 4 (J48 sweep): no chosen chip is white-filled. Renders the caption-size choice
/// style (player Subtitle tools and the room panel use the same rule) chosen and unchosen and
/// samples inside its padding, beside the plum selection background.
@MainActor
@Suite("Selection sweep look")
struct SelectionSweepLookTests {
    private func pixel(_ view: some View, x: Int) throws -> (r: Int, g: Int, b: Int) {
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, .dark)
            .background(Color(red: 0.07, green: 0.06, blue: 0.09)))
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try #require(CGContext(data: &data, width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let i = ((image.height / 2) * image.width + x) * 4
        return (Int(data[i]), Int(data[i + 1]), Int(data[i + 2]))
    }

    @Test func aChosenCaptionSizeIsPlumNotWhite() throws {
        let shape = RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous)
        let plum = try pixel(VPNavSelectionBackground(isSelected: true, shape: shape).frame(width: 120, height: 60), x: 8)
        let chosen = try pixel(Button("100%") {}.buttonStyle(CaptionChoiceStyle(selected: true)).frame(width: 120, height: 60), x: 8)
        print("SWEEP_CAPTION plum=\(plum) chosen=\(chosen)")
        #expect(abs(chosen.r - plum.r) <= 10 && abs(chosen.g - plum.g) <= 10 && abs(chosen.b - plum.b) <= 10,
                "chosen caption size \(chosen) vs plum \(plum)")
        #expect(chosen.g < 200, "the chosen caption size is still white: \(chosen)")
    }
}
#endif
