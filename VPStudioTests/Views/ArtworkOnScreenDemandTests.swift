#if os(visionOS)
import Observation
import SwiftUI
import Testing
@testable import VPStudio

/// What a viewer sees of poster loading on a Home-shaped page: a card on
/// screen when it appears loads its picture without any scroll; a card in a
/// rail below the visible page does not; once the page scrolls that rail into
/// view, its on-screen cards do. Built from the production gate
/// (limitArtworkDemandToScrollViewport on each section and each card, and
/// artworkTask), nested the way Home nests them. Records task starts only.
@MainActor
@Suite("Poster artwork loads only on screen", .serialized)
struct ArtworkOnScreenDemandTests {
    @Observable @MainActor fileprivate final class Page {
        var target: String?
        private(set) var loaded: Set<String> = []
        func record(_ id: String) { loaded.insert(id) }
    }

    private struct Rail: View {
        let name: String
        let page: Page
        var body: some View {
            VStack(alignment: .leading, spacing: 8) {
                Text(name)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 12) {
                        ForEach(0..<20, id: \.self) { index in
                            let id = "\(name)-\(index)"
                            Color.gray.frame(width: 140, height: 210)
                                .artworkTask(id: id) { page.record(id) }
                                .limitArtworkDemandToScrollViewport()
                        }
                    }
                }
                .frame(height: 210)
            }
        }
    }

    private struct HomeShape: View {
        @Bindable var page: Page
        var body: some View {
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 24) {
                    ForEach(["top", "spacer-1", "spacer-2", "spacer-3", "spacer-4", "spacer-5", "below"], id: \.self) { name in
                        Group {
                            if name.hasPrefix("spacer") {
                                Color.clear.frame(height: 600)
                            } else {
                                Rail(name: name, page: page)
                            }
                        }
                        .limitArtworkDemandToScrollViewport()
                        .id(name)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollPosition(id: $page.target, anchor: .top)
        }
    }

    @Test func onScreenCardsLoadAtOnceAndARailBelowThePageWaitsForTheScroll() async throws {
        let page = Page()
        let host = SwiftUIViewDiagnosticHost.LiveHost(HomeShape(page: page), width: 640, height: 900)
        defer { host.close() }

        // On screen when it appears: loads with no scroll at all.
        let first = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(3)) { page.loaded.contains("top-0") }
        #expect(first, "the first on-screen card never loaded: \(page.loaded.sorted())")
        // Off the right edge of its own rail, and the whole rail below the page.
        #expect(!page.loaded.contains("top-19"), "\(page.loaded.sorted())")
        let early = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .milliseconds(500)) {
            page.loaded.contains { $0.hasPrefix("below-") }
        }
        #expect(!early, "a rail below the visible page loaded: \(page.loaded.sorted())")

        // Scroll the page to the lower rail: its on-screen cards now load.
        page.target = "below"
        let scrolled = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(3)) { page.loaded.contains("below-0") }
        #expect(scrolled, "the rail scrolled into view never loaded: \(page.loaded.sorted())")
        #expect(!page.loaded.contains("below-19"), "\(page.loaded.sorted())")
    }
}
#endif
