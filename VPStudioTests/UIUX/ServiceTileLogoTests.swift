import Foundation
import SwiftUI
import Testing
#if os(visionOS)
import UIKit
#endif
@testable import VPStudio

/// Service tiles: the logo alone (no repeated name), the plain service's mark
/// rather than a plan tier's, and compact tiles at accessibility sizes.
@Suite("Service tile logos", .serialized)
@MainActor
struct ServiceTileLogoTests {
    @Test func thePlainListingsMarkBeatsAPlanTiersMark() throws {
        let rows = [
            StreamingService.Provider(providerId: 2303, providerName: "Paramount Plus Premium", displayPriority: 3,
                                      logoPath: "/premium-mark.jpg"),
            StreamingService.Provider(providerId: 531, providerName: "Paramount Plus", displayPriority: 9,
                                      logoPath: "/plain-mark.jpg"),
            StreamingService.Provider(providerId: 2616, providerName: "Paramount Plus Essential", displayPriority: 1,
                                      logoPath: "/essential-mark.jpg"),
        ]
        let services = try StreamingService.directory(movies: rows, series: [])
        let paramount = try #require(services.first { $0.id == "Paramount+" })
        #expect(services.count == 1)
        #expect(paramount.logoPath == "/plain-mark.jpg")
        #expect(paramount.movies == [531, 2303, 2616], "Every tier still counts toward the listing.")

        // With only tiers listed, a tier's mark is still better than none.
        let tiersOnly = try StreamingService.directory(movies: [rows[0], rows[2]], series: [])
        #expect(tiersOnly.first?.logoPath == "/essential-mark.jpg")
    }

    #if os(visionOS)
    private func render(_ view: some View, width: CGFloat, size: DynamicTypeSize) throws -> CGImage {
        let content = view.frame(width: width).background(VPColor.abyss)
            .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 1
        return try #require(renderer.cgImage)
    }

    @Test func aLoadedLogoTileDoesNotGrowWithTheNameAtAccessibilitySizes() throws {
        let logo = try #require(URL(string: "https://image.tmdb.org/t/p/w300/qa-service-tile-logo-only.jpg"))
        let size = CGSize(width: 300, height: 300)
        let swatch = try #require(UIGraphicsImageRenderer(size: size, format: {
            let format = UIGraphicsImageRendererFormat(); format.scale = 1; return format
        }()).image { context in
            UIColor.magenta.setFill(); context.fill(CGRect(origin: .zero, size: size))
        }.cgImage)
        SecureArtworkMemoryCache.shared.store(swatch, for: logo, maximumPixelSize: 300)

        let name = "Netflix Standard with Ads and Extra Member"
        let large = try render(ServiceTile(title: name, logo: logo) {}, width: 260, size: .large)
        let ax5 = try render(ServiceTile(title: name, logo: logo) {}, width: 260, size: .accessibility5)
        #expect(large.height == 132, "No name line under the logo: \(large.height)")
        #expect(ax5.height == 132, "A long name no longer stretches the tile at AX5: \(ax5.height)")
        // Without a logo the name is the tile, and it still wraps to be read.
        let plain = try render(ServiceTile(title: name) {}, width: 260, size: .accessibility5)
        #expect(plain.height > 132)
        #expect(ServiceTile.accessibilityColumns.count == 2)
    }
    #endif
}
