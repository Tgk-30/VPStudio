#if os(visionOS)
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

@MainActor
@Suite("Picture First interaction geometry")
struct PlayerDetachedDockGeometryTests {
    @Test func tallOrAbsentDetailsCannotMoveTheControlsOrCoverTheSeekTarget() throws {
        for style in PlayerControlPreferences.Layout.allCases {
            for width in [CGFloat(840), 440] {
                for size in [DynamicTypeSize.large, .accessibility5] {
                    let key = "\(style.rawValue)-\(Int(width))-\(size)"
                    var original: Markers?
                    for height in [0, 60, 132] {
                        let image = try render(style, width: width, text: size, details: CGFloat(height))
                        let marks = try markers(in: image)
                        let target = marks.rail.inset(by: UIEdgeInsets(top: -PlayerChromeLayoutPolicy.timelineHitInsetTop,
                            left: 0, bottom: -PlayerChromeLayoutPolicy.timelineHitInsetBottom, right: 0))
                        if let path = ProcessInfo.processInfo.environment["VPSTUDIO_DOCK_OUT"] {
                            let file = URL(fileURLWithPath: path).appendingPathComponent("\(key)-\(height).png")
                            try #require(UIImage(cgImage: image).pngData()).write(to: file)
                            print("dock", key, height, "rail target", target, "play", marks.play, "details", marks.details)
                        }
                        #expect(target.height >= VPSpace.minTapTarget && target.minY >= 0)
                        #expect(!target.intersects(marks.play))
                        if height > 0 {
                            #expect(marks.details.height == CGFloat(height))
                            #expect(!target.intersects(marks.details))
                            #expect(marks.details.minY >= marks.play.maxY)
                        }
                        if let original {
                            #expect(original.rail == marks.rail)
                            #expect(original.play == marks.play)
                        } else {
                            original = marks
                        }
                    }
                }
            }
        }
    }

    // Use the real timeline, transport layout and ornament inset. Mark only
    // the drawn rail slot, the central target and the changing context row.
    private func render(_ layout: PlayerControlPreferences.Layout, width: CGFloat, text: DynamicTypeSize,
                        details: CGFloat) throws -> CGImage {
        let plan = PlayerChromeLayoutPolicy.DockPlan(showsNextInRow: false, showsSpeedInRow: false,
                                                     showsInlineVolume: false, layout: layout)
        let tap = VPSpace.minTapTarget
        let timeline = PlayerTimelineStrip(readout: .init(displayTime: 240, duration: 5400)) {
            Color(red: 1, green: 0, blue: 0).frame(height: PlayerCinematicChromePolicy.progressHitHeight)
        }
        let transport = HStack(spacing: PlayerChromeLayoutPolicy.transportButtonSpacing) {
            Color.clear.frame(width: tap, height: tap)
            Color(red: 0, green: 1, blue: 0).frame(width: tap, height: tap)
            Color.clear.frame(width: tap, height: tap)
        }
        let context = Color(red: 0, green: 0, blue: 1).frame(height: details)
        let deck = PlayerTransportDeck(plan: plan, timeline: AnyView(timeline), transport: AnyView(transport),
            toolbar: AnyView(Color.clear.frame(width: plan.primaryWidth, height: tap)),
            floatsAgainstEnvironment: true, nowPlaying: details == 0 ? nil : AnyView(context))
        let component = PlayerDetachedTransportContent(width: width, transport: AnyView(deck), chapter: nil,
            motionAnimationsEnabled: false, onSkip: { _ in Issue.record("Unexpected action") })
            .environment(\.dynamicTypeSize, text).environment(\.colorScheme, .dark)
        return try #require(ImageRenderer(content: component).cgImage)
    }

    private struct Markers {
        var rail = CGRect.null
        var play = CGRect.null
        var details = CGRect.null
    }

    private func markers(in image: CGImage) throws -> Markers {
        let context = try #require(CGContext(data: nil, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        var result = Markers()
        for y in 0..<image.height {
            for x in 0..<image.width {
                let i = (y * image.width + x) * 4
                let r = bytes[i], g = bytes[i + 1], b = bytes[i + 2]
                let pixel = CGRect(x: x, y: y, width: 1, height: 1)
                if r > 180 && g < 80 && b < 80 { result.rail = result.rail.union(pixel) }
                if g > 180 && r < 80 && b < 80 { result.play = result.play.union(pixel) }
                if b > 180 && r < 80 && g < 80 { result.details = result.details.union(pixel) }
            }
        }
        try #require(!result.rail.isNull && !result.play.isNull)
        return result
    }
}
#endif
