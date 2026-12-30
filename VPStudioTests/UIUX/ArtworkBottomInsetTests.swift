import SwiftUI
import Testing
@testable import VPStudio

/// Live geometry (candidate 39): the page draws under a bottom inset (the tab
/// ornament), and the episode rail rests with most of each card inside that
/// inset. The scroll view's vertical bound stops above the inset, so the cards
/// measured 0.09 in the page and never loaded. Mounted here: a bottom inset,
/// a rail resting under it, rows inserted after the page settles, no scroll.
@MainActor
@Suite("Artwork under a bottom inset", .serialized)
struct ArtworkBottomInsetTests {
    @MainActor final class Loads { var ids = Set<String>() }
    @MainActor @Observable final class Rows { var shown = false }

    private struct Card: View {
        let id: String
        let loads: Loads
        var body: some View {
            Color.gray.frame(width: 220, height: 236)
                .artworkTask(id: id) { loads.ids.insert(id) }
        }
    }

    private struct Page: View {
        let rows: Rows
        let loads: Loads
        var body: some View {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    Color.black.frame(height: 623)
                    ScrollView(.horizontal) {
                        HStack(spacing: 12) {
                            if rows.shown {
                                ForEach(0..<8, id: \.self) { index in
                                    Card(id: "episode-\(index)", loads: loads).limitArtworkDemandToScrollViewport()
                                }
                            }
                        }
                    }
                    .frame(height: 236)
                    Color.black.frame(height: 600)
                }
            }
            // The page draws under this inset, as under the tab ornament.
            .safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: 136) }
        }
    }

    @Test func aRailRestingUnderTheBottomInsetLoadsWithoutAScroll() async throws {
        let loads = Loads(), rows = Rows()
        let host = SwiftUIViewDiagnosticHost.LiveHost(Page(rows: rows, loads: loads), width: 1_280, height: 780)
        defer { host.close() }
        try await Task.sleep(for: .milliseconds(800))
        rows.shown = true
        var loaded = false
        for _ in 0..<30 where !loaded {
            loaded = loads.ids.contains("episode-0")
            if !loaded { try await Task.sleep(for: .milliseconds(100)) }
        }
        #expect(loaded, "loaded: \(loads.ids.sorted())")
        // Cards well past the rail's trailing edge still wait.
        #expect(!loads.ids.contains("episode-7"), "loaded: \(loads.ids.sorted())")
    }
}
