#if os(visionOS)
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

/// U73 (frame timing-two-presses-std.jpg): on Subtitle Timing, Reset showed only its symbol, the grey line stood at 3.4 to 1
/// and the slider's track at 1.1 to 1.
@MainActor
@Suite("Looks of Subtitle Timing", .serialized, .timeLimit(.minutes(1)))
struct PlayerCaptionTimingLooksTests {
    /// Over a white picture, where the page behind is lightest, and in every theme. The page is the pixel in the corner.
    private func contrast(_ view: some View) throws -> Double {
        let renderer = ImageRenderer(content: view.padding(20).frame(width: 420)
            .modifier(PlayerSubtitleSheetPage.second).background(.white).environment(\.colorScheme, .dark))
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        let pixels = [UInt8](try TestBitmap.rgba(image))
        func light(_ at: Int) -> Double {
            VPContrast.relativeLuminance(r: Double(pixels[at]) / 255, g: Double(pixels[at + 1]) / 255, b: Double(pixels[at + 2]) / 255)
        }
        let page = light(0)
        return VPContrast.ratio(stride(from: 0, to: pixels.count, by: 4).map(light).max() ?? 0, page)
    }

    /// The page needs 4.5 to 1. This renderer draws the system's grey without its vibrancy, brighter than the page does: 5.9 to 1
    /// here, 3.4 there. So the limit here is 7; the line's own colour stands at 9.9.
    @Test func theLineBelowTheValueIsReadable() throws {
        for theme in VPInterfaceTheme.allCases {
            let ratio = try VPColor.$themeOverride.withValue(theme) {
                // Solid blocks: the colour itself, without the softened edges of letters.
                try contrast(PlayerCaptionTimingReading(value: " ", effect: String(repeating: "\u{2588}", count: 8)))
            }
            print("U73_LINE \(theme) \(ratio)")
            #expect(ratio >= 7, "\(theme): \(ratio) to 1")
        }
    }

    /// 3 to 1, as for every part a viewer has to find to use a control.
    @Test func theSlidersEdgeCanBeSeen() throws {
        let ratio = try contrast(PlayerSliderEdge())
        print("U73_EDGE \(ratio)")
        #expect(ratio >= 3, "\(ratio) to 1")
    }

    /// In a list, as on the page, and read from the plate's own width: by itself the button always had its word.
    @Test(arguments: [DynamicTypeSize.large, .accessibility3])
    func resetHasRoomForItsWord(_ size: DynamicTypeSize) async throws {
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            List { Section("Subtitle Timing") { PlayerCaptionTimingControl(milliseconds: -200) { _ in } } }
                .modifier(PlayerSubtitleSheetPage.timing)
        }.environment(\.dynamicTypeSize, size), width: 480, height: 700)
        defer { host.close() }
        func reset() -> NSObject? {
            SwiftUIViewDiagnosticHost.elements(host.rootView).first {
                $0.accessibilityLabel == "Reset" && $0.accessibilityTraits.contains(.button)
            }
        }
        let shown = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { (reset()?.accessibilityFrame.width ?? 0) > 0 }
        try #require(shown, "\(host.accessibleText())")
        let traits = UITraitCollection(preferredContentSizeCategory: size == .large ? .large : .accessibilityExtraLarge)
        let points = UIFont.preferredFont(forTextStyle: .callout, compatibleWith: traits).pointSize
        let word = ("Reset" as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: points, weight: .medium)]).width
        let width = try #require(reset()).accessibilityFrame.width
        print("U73_RESET \(size) width=\(width) word=\(word)")
        // Its margins (24), the word, and a symbol about as wide as a capital letter.
        #expect(width >= 24 + word + points * 0.7, "\(size): Reset is \(width) wide, its word alone \(word)")
    }
}
#endif
