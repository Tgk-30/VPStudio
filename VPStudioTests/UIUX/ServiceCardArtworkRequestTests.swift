import CoreGraphics
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

/// Live finding (candidate 35): a service's universe and watch-order cards stay
/// plain gradients. Declared diagnostic: mounts a universe card the way the
/// service page does (a horizontal row, demand limited to the viewport) with an
/// injected artwork pool, and asks whether the card ever requests its backdrop.
private actor RequestLog {
    private(set) var paths: [String] = []
    func record(_ url: URL) { paths.append(url.path) }
}

@MainActor
@Suite("Service card asks for its artwork", .serialized)
struct ServiceCardArtworkRequestTests {
    @Test func aUniverseCardRequestsItsBackdrop() async throws {
        let backdrop = "/service-card-\(UUID().uuidString.lowercased()).jpg"
        let showcase = MediaPreview(id: "movie-tmdb-4250", type: .movie, title: "Showcase", year: 2024,
                                    backdropPath: backdrop, tmdbId: 4250)
        let universe = ServiceUniverse(id: "fixture-originals", name: "Fixture Originals", credit: "Produced by Fixture")
        let context = try #require(CGContext(data: nil, width: 64, height: 36, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let bitmap = try #require(context.makeImage())
        let log = RequestLog()
        // The view stamps requests with the shared cache's generation; a pool
        // on another cache would drop them as stale.
        let pool = SecureArtworkRequestPool(cache: .shared, load: { request in
            await log.record(request.url)
            return bitmap
        })
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            ScrollView(.horizontal) {
                LazyHStack {
                    UniverseCard(universe: universe, showcase: showcase, open: {})
                        .frame(width: 393)
                        .limitArtworkDemandToScrollViewport()
                }
            }
            .environment(\.secureArtworkRequestPool, pool),
            width: 1_200, height: 400)
        defer { host.close() }
        var asked = false
        for _ in 0..<50 where !asked {
            asked = await log.paths.contains { $0.hasSuffix(backdrop) }
            if !asked { try await Task.sleep(for: .milliseconds(100)) }
        }
        let paths = await log.paths
        #expect(asked, "requests: \(paths)")
    }
}
