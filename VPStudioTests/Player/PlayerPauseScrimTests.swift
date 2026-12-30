import SwiftUI
import Testing
import UIKit
@testable import VPStudio

#if os(visionOS)
/// The pause screen's text sits where the picture's top-to-bottom dim is weakest. Over a bright
/// frame it needs its own backing (owner, 2026-12-22: "we could use scrim in a few areas").
/// The real screen is rendered over a white picture and measured where the synopsis ends.
@MainActor
@Suite("Pause screen scrim")
struct PlayerPauseScrimTests {
    private func luminance(_ image: UIImage, in rect: CGRect) throws -> Double {
        let cg = try #require(image.cgImage)
        let scale = CGFloat(cg.width) / image.size.width
        let crop = try #require(cg.cropping(to: CGRect(x: rect.minX * scale, y: rect.minY * scale,
                                                       width: rect.width * scale, height: rect.height * scale)))
        var pixels = [UInt8](repeating: 0, count: crop.width * crop.height * 4)
        let context = try #require(CGContext(data: &pixels, width: crop.width, height: crop.height, bitsPerComponent: 8,
            bytesPerRow: crop.width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
        var sum = 0.0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            sum += 0.2126 * Double(pixels[index]) + 0.7152 * Double(pixels[index + 1]) + 0.0722 * Double(pixels[index + 2])
        }
        return sum / Double(pixels.count / 4) / 255
    }

    /// WCAG contrast of white text at the synopsis's 84% over a grey backdrop of this value.
    private func synopsisContrast(over backdrop: Double) -> Double {
        func linear(_ c: Double) -> Double { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        let text = 0.84 + 0.16 * backdrop
        return (linear(text) + 0.05) / (linear(backdrop) + 0.05)
    }

    @Test func theTextBlockKeepsItsContrastOverAWhitePictureAndTheFarSideStaysOpen() async throws {
        // A short title and nothing else, so the measured strips hold no text.
        let content = PlayerPauseScreenContent(title: "X", coordinate: nil, episodeTitle: nil, details: nil, episode: nil,
                                               elapsed: 60, duration: 600)
        let size = CGSize(width: 1_280, height: 533)
        let reveal = PlayerPauseScreenReveal()
        await reveal.settle(interacting: false, delay: .zero)
        let view = ZStack {
            Color.white
            PlayerPauseScreen(content: content, topInset: 0, bottomInset: 150, motionAnimationsEnabled: false, reveal: reveal) {
                Issue.record("Rendering must not resume")
            }
        }
        .frame(width: size.width, height: size.height)
        .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, .large)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        let image = try #require(renderer.uiImage)
        // Half way down, where the synopsis's last words would be (it is 620 pt wide from x 44).
        let band = CGRect(x: 600, y: 200, width: 60, height: 60)
        let far = CGRect(x: 1_160, y: 200, width: 100, height: 60)
        let underText = try luminance(image, in: band), open = try luminance(image, in: far)
        let ratio = synopsisContrast(over: underText)
        print("PAUSE_SCRIM under text=\(underText) contrast=\(ratio) far side=\(open)")
        #expect(ratio >= 4.5, "white synopsis text over a white picture reaches only \(ratio):1 where the synopsis ends")
        #expect(open > underText + 0.10, "the scrim reaches the far side of the picture: \(open) against \(underText)")
    }

    @Test func theScrimIsStrongestAtTheLeadingEdgeAndEndsBeforeTheFarThird() {
        for increased in [false, true] {
            let stops = PlayerPauseScreenPolicy.textScrimStops(increasedContrast: increased)
            #expect(stops.first?.location == 0 && (stops.last?.opacity ?? 1) == 0)
            #expect((stops.last?.location ?? 1) < 0.8, "the last third of the picture must stay as it was")
            #expect(zip(stops, stops.dropFirst()).allSatisfy { $0.opacity >= $1.opacity && $0.location < $1.location })
        }
        let normal = PlayerPauseScreenPolicy.textScrimStops(increasedContrast: false)
        let increased = PlayerPauseScreenPolicy.textScrimStops(increasedContrast: true)
        #expect((increased.first?.opacity ?? 0) > (normal.first?.opacity ?? 1))
        #expect(PlayerPauseScreenPolicy.reducedTransparencyDim > (increased.first?.opacity ?? 1))
    }
}
#endif
