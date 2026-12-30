import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@Suite("Discover featured stage")
struct DiscoverFeaturedStageLayoutTests {
    @Test func movingArtworkHasNoCopyOrActionTargetUntilSelectionSettles() {
        #expect(DiscoverFeaturedStage.controlsTarget(selectedID: "a", gestureMoved: false) == "a")
        #expect(DiscoverFeaturedStage.controlsTarget(selectedID: "a", gestureMoved: true) == nil)
        #expect(DiscoverFeaturedStage.controlsTarget(selectedID: "b", gestureMoved: true) == nil)
        #expect(DiscoverFeaturedStage.controlsTarget(selectedID: "b", gestureMoved: false) == "b")
    }

    @Test func artFreeLineupUsesCompactHeightButMixedLineupDoesNotReflow() {
        let missing = MediaPreview(id: "one", type: .movie, title: "Winter Signal")
        let rejected = MediaPreview(id: "two", type: .series, title: "Unknown", posterPath: "https://unapproved.example/poster.jpg")
        let supplied = MediaPreview(id: "three", type: .movie, title: "Harbor", backdropPath: "/valid-still.jpg")
        #expect(DiscoverFeaturedStageLayout.stageHeight(preferred: 504, lineup: [missing, rejected]) == 278)
        #expect(DiscoverFeaturedStageLayout.stageHeight(preferred: 250, lineup: [missing]) == 250)
        #expect(DiscoverFeaturedStageLayout.stageHeight(preferred: 490, lineup: [missing, supplied]) == 490)
        #expect(DiscoverFeaturedStageLayout.stageHeight(preferred: 490, lineup: []) == 490)
    }
    @Test func wideRegularLayoutKeepsTheBannerButNarrowAndLargerTextCanGrow() {
        #expect(!DiscoverFeaturedStageLayout.stacksInformation(viewportIsNarrow: false, textSize: .large, heroHeight: 280))
        #expect(DiscoverFeaturedStageLayout.stacksInformation(viewportIsNarrow: true, textSize: .large, heroHeight: 504))
        #expect(DiscoverFeaturedStageLayout.stacksInformation(viewportIsNarrow: false, textSize: .xLarge, heroHeight: 280))
        #expect(!DiscoverFeaturedStageLayout.stacksInformation(viewportIsNarrow: false, textSize: .xLarge, heroHeight: 504))
        #expect(DiscoverFeaturedStageLayout.stacksInformation(viewportIsNarrow: false, textSize: .xxLarge, heroHeight: 504))
        #expect(DiscoverFeaturedStageLayout.stacksInformation(viewportIsNarrow: false, textSize: .accessibility5, heroHeight: 504))
    }

    @Test func posterFitsItsPortraitSlotWithVerticalSafetyMargin() {
        #expect(DiscoverFeaturedStageLayout.posterWidth(in: CGSize(width: 1_040, height: 400), stacked: false) == 188)
        let compact = DiscoverFeaturedStageLayout.posterWidth(in: CGSize(width: 400, height: 148), stacked: true)
        #expect(compact == 80)
        #expect(compact * 1.5 + 28 == 148)
        #expect(DiscoverFeaturedStageLayout.posterWidth(in: .zero, stacked: false) == 0)
    }

    @Test @MainActor func readableBannerFitsWideArtworkAndStacksBelowLongCopyInNarrowSpace() throws {
        let preview = MediaPreview(id: "long", type: .series,
            title: "The Last Evening at the Old Observatory", backdropPath: "/fixture.jpg")
        func size(width: CGFloat, for item: MediaPreview) throws -> CGSize {
            let card = FeaturedHeroView(item: item, stacksInformation: true, onPlay: {}, onShowInfo: {})
                .environment(\.dynamicTypeSize, .accessibility5)
                // The fixture art loads from a local pool, never the image CDN.
                .environment(\.secureArtworkRequestPool, NoNetworkHarness.artworkPool())
                .frame(width: width)
            let image = try #require(ImageRenderer(content: card).cgImage)
            return CGSize(width: image.width, height: image.height)
        }

        let wide = try size(width: 1_100, for: preview)
        let narrow = try size(width: 520, for: preview)
        var missing = preview
        missing.backdropPath = nil
        let withoutArtwork = try size(width: 520, for: missing)
        #expect(wide.width == 1_100)
        #expect(narrow.width == 520)
        #expect(narrow.height > wide.height)
        // A title with no eligible art has no empty artwork bay.
        #expect(narrow.height - withoutArtwork.height >= 210)
    }

    @Test @MainActor func bannersRunEdgeToEdgeButStackedCardsKeepTheirCorners() throws {
        let item = MediaPreview(id: "wide", type: .movie, title: "Harbor Lights")
        func cornerAlpha(edgeToEdge: Bool, stacked: Bool) throws -> UInt8 {
            let banner = FeaturedHeroView(item: item, height: 300, stacksInformation: stacked, requestsEnabled: false,
                                          edgeToEdge: edgeToEdge, onPlay: {}, onShowInfo: {})
                .frame(width: 900)
            let renderer = ImageRenderer(content: banner)
            renderer.scale = 1
            let image = try #require(renderer.cgImage)
            // Draw into a known RGBA layout and read the top-left pixel.
            var pixel = [UInt8](repeating: 0, count: 4)
            let context = try #require(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: -CGFloat(image.height - 1), width: CGFloat(image.width), height: CGFloat(image.height)))
            return pixel[3]
        }
        #expect(try cornerAlpha(edgeToEdge: true, stacked: false) == 255)
        #expect(try cornerAlpha(edgeToEdge: false, stacked: false) == 0)
        // A stacked banner sits inside the page margin as a card even when asked to span.
        #expect(try cornerAlpha(edgeToEdge: true, stacked: true) == 0)
    }
}
