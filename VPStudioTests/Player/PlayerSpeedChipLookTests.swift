import SwiftUI
import Testing
import UIKit
@testable import VPStudio

#if os(visionOS)
/// Candidate 69: the Speed panel's chosen chip was white-filled; by the J48 rule a chosen chip
/// is the plum selection. Renders the real tile beside the plum selection background and the
/// unchosen tile, and samples each inside its padding (clear of the text).
@MainActor
@Suite("Speed chip selection look")
struct PlayerSpeedChipLookTests {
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

    @Test func theChosenSpeedIsPlumNotWhite() throws {
        let plum = try pixel(VPNavSelectionBackground(isSelected: true, shape: RoundedRectangle(cornerRadius: 16))
            .frame(width: 68, height: 60), x: 8)
        let chosen = try pixel(PlayerSpeedTile(rate: 1, selected: true, estimate: nil).frame(width: 68, height: 60), x: 8)
        let other = try pixel(PlayerSpeedTile(rate: 1.5, selected: false, estimate: nil).frame(width: 68, height: 60), x: 8)
        print("SPEED_CHIP plum=\(plum) chosen=\(chosen) other=\(other)")
        #expect(abs(chosen.r - plum.r) <= 10 && abs(chosen.g - plum.g) <= 10 && abs(chosen.b - plum.b) <= 10,
                "chosen chip \(chosen) vs plum \(plum)")
        #expect(chosen.g < 200, "the chosen chip is still white: \(chosen)")
        #expect(chosen != other, "the chosen chip looks like an unchosen one: \(chosen)")
    }
}
#endif
