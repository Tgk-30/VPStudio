import CoreGraphics
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

/// Acceptance on candidate 51 (Daybreak): the Featured banner's More Info and
/// Watchlist controls were white on near-white, and the title page's failure
/// card kept a black bar band above a light page. Rendered under Daybreak
/// through VPColor.themeOverride, a task-local: the shared appearance is never
/// changed, so render tests running in parallel are unaffected.
@MainActor
@Suite("Daybreak chrome", .serialized)
struct DaybreakChromeTests {
    private func inDaybreak<T>(_ body: () throws -> T) rethrows -> T {
        try VPColor.$themeOverride.withValue(.daybreak) { try body() }
    }

    private func render(_ view: some View, width: CGFloat, height: CGFloat, scheme: ColorScheme) throws -> CGImage {
        let renderer = ImageRenderer(content: view.frame(width: width, height: height).environment(\.colorScheme, scheme))
        renderer.scale = 1
        return try #require(renderer.cgImage)
    }

    private func pixels(_ image: CGImage) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = CGContext(data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8,
                                bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return bytes
    }

    private func luminance(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> Double {
        func linear(_ v: UInt8) -> Double { let c = Double(v) / 255; return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }

    /// WCAG contrast of a control's text colour against what is behind its
    /// text: the control's own fill over the Daybreak page, sampled from a
    /// render at `behind` (a point inside the control with no glyph), and
    /// un-premultiplied. (Candidate 53: scanning for the strongest pixel picked
    /// up the drop shadow and made every look pass.)
    private func textContrast(_ control: some View, scheme: ColorScheme, foreground: Color,
                              behind: CGPoint, over surface: Color? = nil) throws -> Double {
        let image = try render(HStack(spacing: 0) { control; Spacer(minLength: 0) }
                                .frame(maxHeight: .infinity)
                                .background {
                                    if let surface { surface } else { VPBackground(suppressesMaterial: true) }
                                },
                               width: 260, height: 90, scheme: .light)
        let data = pixels(image)
        let index = (Int(behind.y) * image.width + Int(behind.x)) * 4
        let alpha = max(Double(data[index + 3]) / 255, 0.001)
        func linear(_ value: Double) -> Double { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
        let back = (0..<3).map { linear(min(1, Double(data[index + $0]) / 255 / alpha)) }
        var environment = EnvironmentValues()
        environment.colorScheme = scheme
        let fore = foreground.resolve(in: environment)
        let opacity = Double(fore.opacity)
        let front = [Double(fore.linearRed), Double(fore.linearGreen), Double(fore.linearBlue)]
            .enumerated().map { $0.element * opacity + back[$0.offset] * (1 - opacity) }
        func luminance(_ c: [Double]) -> Double { 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2] }
        let l1 = luminance(front), l2 = luminance(back)
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    @Test func theOverrideIsTheTasksOwnAndLeavesTheSharedAppearanceAlone() async {
        let shared = VPAppearanceStore.shared.preferences
        let inside = VPColor.$themeOverride.withValue(.daybreak) { VPColor.usesDaybreak }
        #expect(inside)
        #expect(VPAppearanceStore.shared.preferences == shared, "the shared appearance is untouched")
        // Another task never sees this task's override.
        let elsewhere = await VPColor.$themeOverride.withValue(.daybreak) {
            await Task.detached { VPColor.themeOverride }.value
        }
        #expect(elsewhere == nil)
    }

    @Test func bannerControlsOnTheLightPageAreReadable() throws {
        try inDaybreak {
            let scheme = FeaturedBannerControlsPolicy.colorScheme(daybreak: true, sitsOnPage: true, current: .dark)
            #expect(scheme == .light)
            let moreInfo = Button {} label: { Label("More Info", systemImage: "info.circle") }
                .buttonStyle(VPButtonStyle(kind: .secondary))
            let watchlist = Button {} label: { Image(systemName: "checkmark") }
                .buttonStyle(VPButtonStyle(kind: .icon))
            // Behind the text: inside the button's fill, clear of the label.
            let fill = CGPoint(x: 6, y: 45), circleTop = CGPoint(x: 30, y: 20)
            let moreInfoContrast = try textContrast(moreInfo.environment(\.colorScheme, scheme), scheme: scheme,
                                                    foreground: VPColor.textPrimary, behind: fill)
            let watchlistContrast = try textContrast(watchlist.environment(\.colorScheme, scheme), scheme: scheme,
                                                     foreground: VPColor.textPrimary, behind: circleTop)
            // The candidate 51 look: the banner's dark scheme, white text on the light page.
            let oldContrast = try textContrast(moreInfo.environment(\.colorScheme, .dark), scheme: .dark,
                                               foreground: VPColor.textPrimary, behind: fill)
            #expect(moreInfoContrast >= 4.5, "More Info \(moreInfoContrast):1")
            #expect(watchlistContrast >= 3, "Watchlist \(watchlistContrast):1")
            #expect(oldContrast < 3, "white on the light page \(oldContrast):1")
            // The lineup capsule at the banner's foot, glass and solid chrome.
            let choices = DiscoverHeroPresentationPolicy.controlItems(for: (0..<4).map {
                MediaPreview(id: "daybreak-\($0)", type: .movie, title: "Title \($0)")
            })
            // Above the stacked card (largest text) the row form sits on the page.
            let row = DiscoverFeaturedTitleControls(choices: choices, selectedIndex: 1, autoplayEnabled: true,
                allowsRotationControl: true, onSelect: { _ in }, onShowLineup: {}, onToggleAutoplay: {}, overlaysBanner: false)
            let dots = DiscoverFeaturedTitleControls.glyphColor(overlaysBanner: false, chrome: .glass)
            #expect(dots == VPColor.textPrimary, "the row's dots take the palette's ink")
            let dotsContrast = try textContrast(row, scheme: .light, foreground: dots, behind: CGPoint(x: 2, y: 45))
            #expect(dotsContrast >= 3, "row dots \(dotsContrast):1")
            let whiteDots = try textContrast(row, scheme: .light, foreground: .white, behind: CGPoint(x: 2, y: 45))
            #expect(whiteDots < 3, "white dots on the light page \(whiteDots):1")
            for chrome in [FeaturedBannerChromeStyle.glass, .solid] {
                let capsule = DiscoverFeaturedTitleControls(choices: choices, selectedIndex: 1, autoplayEnabled: true,
                    allowsRotationControl: true, onSelect: { _ in }, onShowLineup: {}, onToggleAutoplay: {}, overlaysBanner: true)
                    .environment(\.featuredBannerChromeStyle, chrome)
                let capsuleContrast = try textContrast(capsule, scheme: .light, foreground: chrome.glyph,
                                                       behind: CGPoint(x: 4, y: 45))
                #expect(capsuleContrast >= 3, "\(chrome): \(capsuleContrast):1")
            }
            // Other palettes keep the banner's own (dark) scheme.
            #expect(FeaturedBannerControlsPolicy.colorScheme(daybreak: false, sitsOnPage: true, current: .dark) == .dark)
            // Off the page (artwork, stacked card) Daybreak keeps the dark scheme
            // even though the scheme around the banner is light.
            #expect(FeaturedBannerControlsPolicy.colorScheme(daybreak: true, sitsOnPage: false, current: .light) == .dark)
        }
    }

    /// Candidate 53, largest text size: the banner is the dark stacked card,
    /// and More Info and Watchlist came out navy on it. Measured against the
    /// real stacked banner's own surface, sampled from its render.
    @Test func onTheStackedCardTheControlsStayLight() throws {
        try inDaybreak {
            let item = MediaPreview(id: "movie-tmdb-5301", type: .movie, title: "Stacked Fixture", year: 2026, tmdbId: 5_301)
            let banner = FeaturedHeroView(item: item, stacksInformation: true, requestsEnabled: false,
                                          onPlay: {}, onShowInfo: {})
                .environment(\.dynamicTypeSize, .accessibility5)
            let renderer = ImageRenderer(content: banner.frame(width: 700).environment(\.colorScheme, .light))
            renderer.scale = 1
            let image = try #require(renderer.cgImage)
            let data = pixels(image)
            // The card's lower left, where its controls sit.
            let corner = ((image.height - 12) * image.width + 12) * 4
            let alpha = max(Double(data[corner + 3]) / 255, 0.001)
            let card = Color(red: Double(data[corner]) / 255 / alpha, green: Double(data[corner + 1]) / 255 / alpha,
                             blue: Double(data[corner + 2]) / 255 / alpha)
            let scheme = FeaturedBannerControlsPolicy.colorScheme(daybreak: true, sitsOnPage: false, current: .light)
            #expect(scheme == .dark)
            let moreInfo = Button {} label: { Label("More Info", systemImage: "info.circle") }
                .buttonStyle(VPButtonStyle(kind: .secondary))
            let watchlist = Button {} label: { Image(systemName: "checkmark") }
                .buttonStyle(VPButtonStyle(kind: .icon))
            let fill = CGPoint(x: 6, y: 45), circleTop = CGPoint(x: 30, y: 20)
            let moreInfoContrast = try textContrast(moreInfo.environment(\.colorScheme, scheme), scheme: scheme,
                                                    foreground: VPColor.textPrimary, behind: fill, over: card)
            let watchlistContrast = try textContrast(watchlist.environment(\.colorScheme, scheme), scheme: scheme,
                                                     foreground: VPColor.textPrimary, behind: circleTop, over: card)
            // The candidate 53 look on the card: the light scheme's navy.
            let navy = try textContrast(moreInfo.environment(\.colorScheme, .light), scheme: .light,
                                        foreground: VPColor.textPrimary, behind: fill, over: card)
            #expect(moreInfoContrast >= 4.5, "More Info on the card \(moreInfoContrast):1")
            #expect(watchlistContrast >= 3, "Watchlist on the card \(watchlistContrast):1")
            #expect(navy < 3, "navy on the dark card \(navy):1")
        }
    }

    /// Candidate 53, "This title couldn't open" in Daybreak: the bar title,
    /// Back and Share were white on the pale page. On a plain Daybreak page the
    /// title page draws Back and Share itself in the palette's text color and
    /// leaves the bar title to the page heading. Rendered over the page's top band.
    @Test func thePlainPagesBarItemsAreReadable() throws {
        try inDaybreak {
            #expect(DetailNavigationBackdropPolicy.drawsOwnBarItems(plainPage: true, daybreak: true))
            #expect(!DetailNavigationBackdropPolicy.drawsOwnBarItems(plainPage: false, daybreak: true))
            #expect(!DetailNavigationBackdropPolicy.drawsOwnBarItems(plainPage: true, daybreak: false))
            // The glyph circle is 44 pt inside a 60 pt target; sample inside it, above the glyph.
            let insideCircle = CGPoint(x: 30, y: 27)
            for symbol in ["chevron.left", "square.and.arrow.up"] {
                let contrast = try textContrast(DetailPlainBarGlyph(systemImage: symbol), scheme: .light,
                                                foreground: VPColor.textPrimary, behind: insideCircle)
                #expect(contrast >= 3, "\(symbol) \(contrast):1")
            }
            // The page heading carries the title: palette text on the page.
            let heading = try textContrast(VPPageHeading(title: "Eshref Tek"), scheme: .light,
                                           foreground: VPColor.textPrimary, behind: CGPoint(x: 255, y: 45))
            #expect(heading >= 4.5, "title \(heading):1")
            // White, what the system bar drew, fails on that band.
            let white = try textContrast(DetailPlainBarGlyph(systemImage: "chevron.left"), scheme: .light,
                                         foreground: .white, behind: insideCircle)
            #expect(white < 3, "white on the pale band \(white):1")
        }
    }

    /// Back and Share take the corner preference (candidate 91 drew a circle in all three looks:
    /// the system's bar ignores the border shape it is given). Read from the drawing itself: how
    /// far in from the corner of the 44 pt glyph the fill begins, on a plain page and on artwork.
    @Test(arguments: [false, true])
    func theBarButtonsAreDrawnInTheChosenCorners(onArtwork: Bool) throws {
        func fillBegins(_ corners: VPInterfaceCorners) throws -> CGFloat {
            let renderer = ImageRenderer(content: DetailPlainBarGlyph(systemImage: "chevron.left", onArtwork: onArtwork, corners: corners))
            renderer.scale = 4
            let image = try #require(renderer.cgImage)
            let data = pixels(image)
            let edge = (image.width - 44 * 4) / 2
            let solid = data[((image.height / 2) * image.width + edge + 16) * 4 + 3]
            try #require(solid > 8, "the glyph has a fill: \(solid)")
            let step = try #require((0..<88).first { data[((edge + $0) * image.width + edge + $0) * 4 + 3] >= solid / 2 })
            return CGFloat(step) / 4
        }
        let boxy = try fillBegins(.sharp), between = try fillBegins(.standard), circular = try fillBegins(.round)
        print("BAR_GLYPH_CORNERS artwork=\(onArtwork) boxy=\(boxy) between=\(between) circular=\(circular)")
        // A circular corner of radius r leaves about 0.29 r empty along each axis.
        #expect(boxy < 2.5)
        #expect(between > 2.5 && between < 5)
        #expect(circular > 5.5)
    }

    /// U47: Back and the last button of the bar were drawn 8 pt inside the page's margins, where the title and the poster
    /// stand: the drawing sat in the middle of its 60 pt target. Read from the drawing: its fill reaches the target's outer
    /// edge, the target keeps its size, and right to left the two change sides.
    @Test(arguments: [LayoutDirection.leftToRight, .rightToLeft])
    func theBarsEndButtonsReachThePagesMargin(direction: LayoutDirection) throws {
        func fill(_ side: HorizontalAlignment) throws -> (left: CGFloat, right: CGFloat, width: CGFloat) {
            let renderer = ImageRenderer(content: DetailPlainBarGlyph(systemImage: "chevron.left", corners: .standard, side: side)
                .environment(\.layoutDirection, direction))
            renderer.scale = 4
            let image = try #require(renderer.cgImage)
            let data = pixels(image), row = (image.height / 2) * image.width
            let drawn = (0..<image.width).filter { data[(row + $0) * 4 + 3] > 8 }
            let first = try #require(drawn.first), last = try #require(drawn.last)
            return (CGFloat(first) / 4, CGFloat(image.width - 1 - last) / 4, CGFloat(image.width) / 4)
        }
        let leading = try fill(.leading), trailing = try fill(.trailing), middle = try fill(.center)
        print("BAR_BUTTON_EDGES \(direction) leading=\(leading) trailing=\(trailing) middle=\(middle)")
        #expect([leading, trailing, middle].allSatisfy { $0.width == VPSpace.minTapTarget })
        #expect(direction == .leftToRight ? leading.left < 0.6 && trailing.right < 0.6 : leading.right < 0.6 && trailing.left < 0.6)
        #expect(abs(middle.left - VPBarButtonFace.overhang) < 0.6 && abs(middle.right - VPBarButtonFace.overhang) < 0.6)
    }

    /// The highlight under the eyes lies on the drawn face in both reading directions. Drawn the way SwiftUI
    /// draws any shape, which mirrors the app's own shapes right to left unless they say otherwise.
    @Test(arguments: [LayoutDirection.leftToRight, .rightToLeft], [HorizontalAlignment.leading, .center, .trailing])
    func theHighlightLiesOnTheDrawnFace(direction: LayoutDirection, side: HorizontalAlignment) throws {
        func edges(_ view: some View) throws -> [Int] {
            let renderer = ImageRenderer(content: view.environment(\.layoutDirection, direction))
            renderer.scale = 2
            let image = try #require(renderer.cgImage), data = pixels(image), row = (image.height / 2) * image.width
            let drawn = (0..<image.width).filter { data[(row + $0) * 4 + 3] > 8 }
            return [try #require(drawn.first), try #require(drawn.last), image.width]
        }
        let target = VPSpace.minTapTarget
        let face = try edges(DetailPlainBarGlyph(systemImage: "chevron.left", corners: .standard, side: side))
        let area = try edges(VPBarButtonHoverArea(shape: VPPillShape(corners: .standard), side: side, direction: direction)
            .fill(.black).frame(width: target, height: target))
        #expect(zip(face, area).allSatisfy { abs($0 - $1) <= 1 }, "\(face) against \(area)")
    }

    @Test func theFailurePageUsesThePageBackgroundToTheTop() throws {
        try inDaybreak {
            let page = DetailPlainPage {
                VStack(alignment: .leading, spacing: VPSpace.roomy) {
                    VPPageHeading(title: "Eshref Tek")
                    DetailLoadFailureCard(error: .network(.offline), onRetry: {})
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(VPSpace.roomy)
            }
            let rendered = pixels(try render(page, width: 1_280, height: 780, scheme: .light))
            let reference = pixels(try render(Color.clear.background { VPBackground(suppressesMaterial: true) },
                                              width: 1_280, height: 780, scheme: .light))
            // The top band, where the bar sits, and a column clear of the card.
            for y in [2, 20, 40, 700] {
                let i = (y * 1_280 + 1_270) * 4
                for channel in 0..<4 {
                    #expect(abs(Int(rendered[i + channel]) - Int(reference[i + channel])) <= 2,
                            "row \(y): page \(rendered[i..<i + 4].map { $0 }) vs background \(reference[i..<i + 4].map { $0 })")
                }
            }
            // No dark surface under the bar, and its buttons take the palette's text color.
            #expect(DetailNavigationBackdropPolicy.surface(headingIsVisible: false, plainPage: true) == .clear)
            #expect(DetailNavigationBackdropPolicy.barForeground(plainPage: true) == VPColor.textPrimary)
            #expect(DetailNavigationBackdropPolicy.barForeground(plainPage: false) == .white)
        }
    }
}
