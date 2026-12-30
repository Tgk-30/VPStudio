import Observation
import SwiftUI
import Testing
@testable import VPStudio

/// Live finding (candidate 38): on a title page the episode rail's rows arrive
/// after the page has finished laying out; nothing moves afterwards, so the
/// gated cards never reported and never loaded until a scroll. This mounts that
/// sequence: a settled page, a fixed-height rail whose rows are inserted later,
/// no scroll and no other layout change, then asks whether the cards load.
@MainActor
@Suite("Artwork demand on a settled page", .serialized)
struct ArtworkSettledPageTests {
    @MainActor final class Loads { var ids = Set<String>() }
    @MainActor @Observable final class Rows { var shown = false }

    private struct Card: View {
        let id: String
        let loads: Loads
        var body: some View {
            Color.gray.frame(width: 200, height: 120)
                .artworkTask(id: id) { loads.ids.insert(id) }
        }
    }

    private struct Page: View {
        let rows: Rows
        let loads: Loads
        var body: some View {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 20) {
                    Color.black.frame(height: 300)
                    ScrollView(.horizontal) {
                        HStack(spacing: 10) {
                            if rows.shown {
                                ForEach(0..<5, id: \.self) { index in
                                    Card(id: "row-\(index)", loads: loads).limitArtworkDemandToScrollViewport()
                                }
                            }
                        }
                    }
                    // Fixed height: inserting rows changes nothing outside the rail.
                    .frame(height: 140)
                    Color.black.frame(height: 200)
                }
            }
        }
    }

    @Test func rowsInsertedIntoASettledPageLoadWithoutAScroll() async throws {
        let loads = Loads(), rows = Rows()
        let host = SwiftUIViewDiagnosticHost.LiveHost(Page(rows: rows, loads: loads), width: 900, height: 720)
        defer { host.close() }
        try await Task.sleep(for: .milliseconds(800))   // the page settles with an empty rail
        rows.shown = true
        var loaded = false
        for _ in 0..<30 where !loaded {
            loaded = loads.ids.contains("row-0")
            if !loaded { try await Task.sleep(for: .milliseconds(100)) }
        }
        #expect(loaded, "loaded: \(loads.ids.sorted())")
    }
}
