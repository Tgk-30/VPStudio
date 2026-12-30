import CoreGraphics
import SwiftUI
import Testing
@testable import VPStudio

@MainActor
@Suite("Poster Caption Placement")
struct PosterCaptionPlacementTests {
    @Test func accessibilityPosterPaintsTheCaptionInItsFirstVisibleSegment() throws {
        let first = try pixels(.accessibility5, height: 150)
        let other = try pixels(.accessibility5, height: 150, title: "Harbor Station")
        #expect(differences(first, other) > 100, "The title must paint within the visible part of the card")
    }

    @Test func standardPosterKeepsTheCaptionBelowIntactArtwork() throws {
        let top = try pixels(.large, height: 150)
        let otherTop = try pixels(.large, height: 150, title: "Harbor Station")
        #expect(differences(top, otherTop) == 0)
        let full = try pixels(.large, height: 550)
        let otherFull = try pixels(.large, height: 550, title: "Harbor Station")
        #expect(differences(full, otherFull) > 100)
    }

    @Test func rankPaintsOnArtworkWithoutChangingTheAccessibilityCaption() throws {
        let caption = try pixels(.accessibility5, height: 54)
        let other = try pixels(.accessibility5, height: 54, title: "Harbor Station")
        let ranked = try pixels(.accessibility5, height: 54, rank: 1)
        #expect(differences(caption, other) > 100)
        #expect(differences(caption, ranked) == 0)
        let standard = try pixels(.large, height: 100)
        let standardRanked = try pixels(.large, height: 100, rank: 1)
        #expect(differences(standard, standardRanked) > 50)
    }

    // The fallback print has bright stars and a sun. Holding its ID fixed
    // while changing just the title separates actual text from the artwork.
    private func differences(_ lhs: [UInt32], _ rhs: [UInt32]) -> Int {
        #expect(lhs.count == rhs.count)
        return zip(lhs, rhs).count { $0.0 != $0.1 }
    }

    private func pixels(_ textSize: DynamicTypeSize, height visibleHeight: CGFloat,
                        title: String = "Moon Atlas", rank: Int? = nil) throws -> [UInt32] {
        let item = MediaPreview(id: "poster-qa", type: .movie, title: title, year: 2024,
                                posterPath: nil, backdropPath: nil, imdbRating: nil, tmdbId: nil)
        let view = MediaCardView(item: item, posterWidth: 240, posterRank: rank)
            .environment(\.dynamicTypeSize, textSize)
            .environment(\.colorScheme, .dark)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: 244, height: visibleHeight, alignment: .topLeading)
            .clipped()
            .background(.black)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        let strideInBytes = image.width * 4
        let context = try #require(CGContext(data: nil, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: strideInBytes, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt32.self)
        return Array(UnsafeBufferPointer(start: pixels, count: image.width * image.height))
    }
}
