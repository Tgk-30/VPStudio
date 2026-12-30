import SwiftUI
import Testing
@testable import VPStudio

/// The player's short messages: the box is as wide as its words, up to its limit (walk of candidate 97).
@MainActor
@Suite("Player short message")
struct PlayerShortMessageTests {
    /// The drawn box, read from its dark fill along the middle: where it begins, where the white words begin and end, where it ends.
    private func drawn(_ message: String) throws -> (box: ClosedRange<Int>, words: ClosedRange<Int>) {
        let renderer = ImageRenderer(content: PlayerTransientFeedbackBanner(message: message)
            .frame(width: 900, height: 200).background(Color(red: 1, green: 0, blue: 0)))
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try #require(CGContext(data: &data, width: image.width, height: image.height, bitsPerComponent: 8,
                                             bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        func column(_ x: Int, _ test: (Int, Int) -> Bool) -> Bool {
            (60..<140).contains { y in
                let at = (y * image.width + x) * 4
                return test(Int(data[at]), Int(data[at + 1]))
            }
        }
        let dark = (0..<image.width).filter { x in column(x) { red, green in red < 110 && green < 60 } }
        let white = (0..<image.width).filter { x in column(x) { _, green in green > 170 } }
        return (try #require(dark.first)...(try #require(dark.last)), try #require(white.first)...(try #require(white.last)))
    }

    @Test func aShortMessageHasTheSameRoomOnBothSides() throws {
        let (box, words) = try drawn(PlayerCinemaEnvironmentPolicy.roomRefusedAtEndMessage)
        let left = words.lowerBound - box.lowerBound, right = box.upperBound - words.upperBound
        print("SHORT_MESSAGE box=\(box) words=\(words) left=\(left) right=\(right)")
        #expect(abs(left - right) <= 4, "\(left) and \(right)")
        #expect(abs((box.lowerBound + box.upperBound) / 2 - 450) <= 2, "it stays in the middle: \(box)")
    }

    @Test func aLongMessageStillWrapsAtTheOldWidth() throws {
        let box = try drawn(String(repeating: "A long message for the viewer. ", count: 6)).box
        #expect(box.count <= 522 && box.count > 440, "\(box)")
    }
}
