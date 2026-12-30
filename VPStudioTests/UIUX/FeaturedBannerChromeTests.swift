import CoreGraphics
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

/// H3: the two controls on the Featured artwork (Home's actions top-right, the
/// lineup capsule at the foot) stay glass, and take the app's opaque content
/// plane when Appearance ▸ Glass is Solid or Reduce Transparency is on. Both rendered
/// from the same build. Set VPSTUDIO_H3_BANNER_OUTPUT to an existing
/// directory to export h3-glass.png / h3-solid.png (and -ax5 variants).
/// Home's actions are its own chips (`FeaturedBannerChip`) and chrome; the lineup
/// capsule is the real DiscoverFeaturedTitleControls.
@MainActor
@Suite("Featured banner chrome", .serialized)
struct FeaturedBannerChromeTests {
    private struct Banner: View {
        let style: FeaturedBannerChromeStyle
        let controls: DiscoverFeaturedTitleControls

        var body: some View {
            ZStack {
                // Bright, busy artwork: the hard case for anything laid over it.
                LinearGradient(colors: [Color(red: 0.98, green: 0.78, blue: 0.42), Color(red: 0.36, green: 0.62, blue: 0.92),
                                        Color(red: 0.92, green: 0.40, blue: 0.36)], startPoint: .topLeading, endPoint: .bottomTrailing)
                LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .center, endPoint: .bottom)
            }
            .frame(width: 1_280, height: 560)
            .overlay(alignment: .topTrailing) {
                HStack(spacing: 8) {
                    FeaturedBannerChip { Text("Movies") }
                    FeaturedBannerChip { Text("TV Shows") }
                    FeaturedBannerChip(isSymbol: true) { Image(systemName: "slider.horizontal.3") }.featuredBannerSymbolTarget()
                }
                .foregroundStyle(VPColor.textPrimary)
                .featuredBannerBar()
                .padding(.top, 18).padding(.trailing, 40)
            }
            .overlay(alignment: .bottomTrailing) { controls.padding(24) }
            .environment(\.featuredBannerChromeStyle, style)
        }
    }

    private func controls() -> DiscoverFeaturedTitleControls {
        let choices = DiscoverHeroPresentationPolicy.controlItems(for: (0..<6).map {
            MediaPreview(id: "h3-\($0)", type: .movie, title: "Title \($0)")
        })
        return DiscoverFeaturedTitleControls(choices: choices, selectedIndex: 1, autoplayEnabled: true,
            allowsRotationControl: true, onSelect: { _ in }, onShowLineup: {}, onToggleAutoplay: {}, overlaysBanner: true)
    }

    private func render(_ view: some View, size: DynamicTypeSize = .large) throws -> CGImage {
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, size))
        renderer.scale = 1
        return try #require(renderer.cgImage)
    }


    /// Home's chips take the corner preference, and keep the 60 pt target in each look. Read from the
    /// drawing: how far in along the diagonal of the 44 pt chip its fill begins.
    @Test func theActionsAreDrawnInTheChosenCorners() throws {
        func fillBegins(_ corners: VPInterfaceCorners) throws -> CGFloat {
            let renderer = ImageRenderer(content: FeaturedBannerChip(isSymbol: true, corners: corners) { Color.clear.frame(width: 10, height: 10) }
                .environment(\.colorScheme, .dark))
            renderer.scale = 4
            let image = try #require(renderer.cgImage)
            #expect(image.width == 240 && image.height == 240, "\(image.width) by \(image.height)")
            var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
            let context = try #require(CGContext(data: &data, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            let edge = (image.width - 44 * 4) / 2
            let solid = data[((image.height / 2) * image.width + edge + 16) * 4 + 3]
            try #require(solid > 8, "the chip has a fill: \(solid)")
            return CGFloat(try #require((0..<88).first { data[((edge + $0) * image.width + edge + $0) * 4 + 3] >= solid / 2 })) / 4
        }
        let boxy = try fillBegins(.sharp), between = try fillBegins(.standard), circular = try fillBegins(.round)
        print("BANNER_CHIP_CORNERS boxy=\(boxy) between=\(between) circular=\(circular)")
        #expect(boxy < 2.5 && between > 2.5 && between < 5 && circular > 5.5)
    }

    /// The bar's chips stand equally far from its four edges, a symbol's as well as a word's, and equally
    /// far from each other. Candidate 93 had 6 pt before Movies and 14 after the last chip.
    @Test func theChipsStandEvenlyInTheirBar() throws {
        let bar = HStack(spacing: 8) {
            FeaturedBannerChip { Color.clear.frame(width: 60, height: 10) }
            FeaturedBannerChip { Color.clear.frame(width: 60, height: 10) }
            FeaturedBannerChip(isSymbol: true) { Color.clear.frame(width: 10, height: 10) }.featuredBannerSymbolTarget()
        }
        .featuredBannerBar()
        .environment(\.featuredBannerChromeStyle, .solid)
        let image = try render(bar)
        // Two words of 100 pt, one symbol of 44, two gaps of 8 and 14 at each end; 44 and 14 twice in height.
        #expect(image.width == 288 && image.height == 72, "\(image.width) by \(image.height)")
        let plane = pixel(image, x: 6, y: image.height / 2)
        func isChip(_ x: Int, _ y: Int) -> Bool { luminance(pixel(image, x: x, y: y)) > luminance(plane) + 0.002 }
        let across = (0..<image.width).filter { isChip($0, image.height / 2) }
        let gaps = zip(across, across.dropFirst()).filter { $1 - $0 > 1 }.map { $1 - $0 - 1 }
        #expect(across.first == 14 && across.last == image.width - 15, "\(across.first ?? -1) to \(across.last ?? -1)")
        #expect(gaps == [8, 8], "\(gaps)")
        let down = (0..<image.height).filter { isChip(image.width - 14 - 22, $0) }
        #expect(down.first == 14 && down.last == image.height - 15, "\(down.first ?? -1) to \(down.last ?? -1)")
    }

    @Test func followsTheAppearanceGlassSetting() {
        for glass in [VPInterfaceGlass.light, .balanced] {
            #expect(FeaturedBannerChromeStyle.resolved(glass: glass, reduceTransparency: false) == .glass, "\(glass)")
            #expect(FeaturedBannerChromeStyle.resolved(glass: glass, reduceTransparency: true) == .solid, "\(glass)")
        }
        #expect(FeaturedBannerChromeStyle.resolved(glass: .solid, reduceTransparency: false) == .solid)
        #expect(FeaturedBannerChromeStyle.resolved(glass: .solid, reduceTransparency: true) == .solid)
    }

    private func pixel(_ image: CGImage, x: Int, y: Int) -> (r: Double, g: Double, b: Double) {
        var bytes = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
        return (Double(bytes[0]) / 255, Double(bytes[1]) / 255, Double(bytes[2]) / 255)
    }

    /// WCAG relative luminance of a gamma-encoded sRGB triple.
    private func luminance(_ c: (r: Double, g: Double, b: Double)) -> Double {
        func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(c.r) + 0.7152 * linear(c.g) + 0.0722 * linear(c.b)
    }

    private func components(_ color: Color) -> (r: Double, g: Double, b: Double) {
        let resolved = color.resolve(in: EnvironmentValues())
        return (Double(resolved.red), Double(resolved.green), Double(resolved.blue))
    }

    @Test func solidChromeIsOpaqueAndReadableAtBothSizes() throws {
        // Same gaze targets in both styles: the capsule is never shorter than 60 pt.
        for style in [FeaturedBannerChromeStyle.glass, .solid] {
            let capsule = try render(controls().environment(\.featuredBannerChromeStyle, style))
            #expect(CGFloat(capsule.height) == VPSpace.minTapTarget, "\(style): \(capsule.height)")
            #expect(CGFloat(capsule.width) <= DiscoverFeaturedTitleControls.overlayWidth(count: 6, allowsRotationControl: true) + 1)
        }
        let plane = components(VPColor.contentPlane)
        for size in [DynamicTypeSize.large, .accessibility5] {
            let banner = try render(Banner(style: .solid, controls: controls()), size: size)
            // Inside the actions' capsule, beside the Customize circle: the plane, not the art behind it.
            let inside = pixel(banner, x: 1_280 - 40 - 4, y: 18 + 36)
            for (a, b) in [(inside.r, plane.r), (inside.g, plane.g), (inside.b, plane.b)] {
                #expect(abs(a - b) < 0.04, "\(size): capsule \(inside) vs content plane \(plane)")
            }
        }
        // Text and glyphs use the palette's primary text color on that plane.
        #expect(FeaturedBannerChromeStyle.solid.glyph == VPColor.textPrimary)
        let text = luminance(components(VPColor.textPrimary)), fill = luminance(plane)
        let contrast = (max(text, fill) + 0.05) / (min(text, fill) + 0.05)
        #expect(contrast >= 4.5, "text on the solid capsule: \(contrast):1")

        if let folder = ProcessInfo.processInfo.environment["VPSTUDIO_H3_BANNER_OUTPUT"] {
            for (name, style, size) in [("h3-glass", FeaturedBannerChromeStyle.glass, DynamicTypeSize.large),
                                        ("h3-solid", .solid, .large),
                                        ("h3-glass-ax5", .glass, .accessibility5),
                                        ("h3-solid-ax5", .solid, .accessibility5)] {
                let image = try render(Banner(style: style, controls: controls()), size: size)
                let data = try #require(UIImage(cgImage: image).pngData())
                try data.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
            }
        }
    }
}
