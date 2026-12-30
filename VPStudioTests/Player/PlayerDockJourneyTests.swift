import SwiftUI
import Testing
import UIKit
@testable import VPStudio

#if os(visionOS)
/// Journey J28 and J31: "Expand…" was cut off in the dock and, while a video opened,
/// floated over the artwork three quarters across; the volume control at 100 % was a
/// blank pill with no knob or level.
@MainActor
@Suite("Player dock journey", .serialized)
struct PlayerDockJourneyTests {
    /// Every English caption the dock face can draw fits its 54 pt line at the standard size
    /// (the face allows a 0.75 minimum scale).
    @Test func noDockCaptionIsCutOffAtTheStandardSize() {
        let font = UIFont.systemFont(ofSize: UIFont.preferredFont(forTextStyle: .caption2,
            compatibleWith: UITraitCollection(preferredContentSizeCategory: .large)).pointSize, weight: .semibold)
        typealias Control = PlayerAppleTheaterPolicy.PrimaryControl
        var captions = [Control.expand, .viewingOptions, .cancelExpansion, .opening, .unavailable].map(\.dockTitle)
        captions += PlayerControlPreferences.DockShortcut.allCases.map { $0 == .viewing ? "Viewing" : $0.title }
        captions += ["Tools", "Resize", "Fit", "Subtitles", "Speed", "Mute", "Unmute", "Replay", "Next", "Resume", "Versions"]
        for caption in captions {
            let width = (caption as NSString).size(withAttributes: [.font: font]).width
            #expect(width * 0.75 <= 54, "\(caption) needs \(width) pt")
        }
        #expect(Control.viewingOptions.dockTitle == "Expand" && Control.viewingOptions.title == "Expand view options")
    }

    /// While a video opens, Expand sits in the window's top-right corner at the close button's inset.
    @Test func expandSitsInTheTopRightCornerWhileOpening() async throws {
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            Color.black.frame(width: 1_280, height: 720).overlay {
                Button("Expand view options") {}
                    .frame(width: 60, height: 60)
                    .modifier(PlayerOpeningCornerPlacement())
            }, width: 1_280, height: 720)
        defer { host.close() }
        let root = host.rootView
        let origin = root.accessibilityFrame.origin
        let frame = try #require(SwiftUIViewDiagnosticHost.elements(root).first { $0.accessibilityLabel == "Expand view options" })
            .accessibilityFrame.offsetBy(dx: -origin.x, dy: -origin.y)
        #expect(abs(frame.maxX - (1_280 - PlayerOpeningCorner.trailingInset)) <= 1, "\(frame)")
        #expect(abs(frame.minY - PlayerOpeningCorner.edgeInset) <= 1, "\(frame)")
    }

    private func pixel(_ image: CGImage, x: Int) throws -> Int {
        var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try #require(CGContext(data: &data, width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Int(data[((image.height / 2) * image.width + x) * 4])
    }

    /// The volume shows its level: a filled part up to a white knob, the rest of the track dimmer.
    @Test func theVolumeShowsItsLevel() async throws {
        func render(_ level: CGFloat) throws -> CGImage {
            let renderer = ImageRenderer(content: PlayerDockVolumeTrack(level: level, width: 120)
                .frame(width: 120, height: 20).background(Color.black))
            renderer.scale = 1
            return try #require(renderer.cgImage)
        }
        let full = try render(1), half = try render(0.5)
        #expect(try pixel(full, x: 113) > 220, "no knob at the end at full volume")
        #expect(try pixel(full, x: 40) > 120, "no filled part at full volume")
        let knobAtHalf = Int((120 - PlayerDockVolumeTrack.knobDiameter) * 0.5 + PlayerDockVolumeTrack.knobDiameter / 2)
        #expect(try pixel(half, x: knobAtHalf) > 220, "no knob in the middle at half volume")
        let empty = try pixel(half, x: 110), filled = try pixel(half, x: 20)
        #expect(empty < filled - 40, "filled and empty parts look the same: \(filled) vs \(empty)")

        var volume: Float = 1
        let host = SwiftUIViewDiagnosticHost.LiveHost(PlayerDockVolumeSlider(
            volume: Binding(get: { volume }, set: { volume = $0 }), sourceRevision: UUID(), onEditingChanged: { _, _ in }),
            width: 200, height: 60)
        defer { host.close() }
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains("Volume: 100%") }, "\(host.accessibleText())")
    }
}
#endif
