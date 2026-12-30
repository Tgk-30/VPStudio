import SwiftUI
import Testing
@testable import VPStudio

/// Artwork is fetched only for cards a viewer can actually see: cards near
/// the visible part of a rail, in rails that are themselves on screen, while
/// artwork isn't suspended (for example under the player).
@MainActor
@Suite("Artwork demand follows what is on screen", .serialized)
struct ArtworkDemandBehaviourTests {
    @MainActor final class Loads {
        var ids = Set<String>()
    }

    private struct Card: View {
        let id: String
        let loads: Loads
        var body: some View {
            Color.gray.frame(width: 200, height: 120)
                .artworkTask(id: id) { loads.ids.insert(id) }
        }
    }

    private func rail(_ prefix: String, count: Int, loads: Loads) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 10) {
                ForEach(0..<count, id: \.self) { index in
                    Card(id: "\(prefix)-\(index)", loads: loads).limitArtworkDemandToScrollViewport()
                }
            }
        }
        .frame(height: 140)
    }

    private func settle() async { try? await Task.sleep(for: .milliseconds(600)) }

    @Test func onlyCardsNearTheVisiblePartOfARailLoad() async {
        let loads = Loads()
        let host = SwiftUIViewDiagnosticHost.LiveHost(rail("row", count: 40, loads: loads), width: 900, height: 200)
        defer { host.close() }
        await settle()
        #expect(!loads.ids.isEmpty, "visible cards must load")
        #expect(loads.ids.count < 12, "only about a viewport of 40 cards should load, got \(loads.ids.count)")
        #expect(loads.ids.contains("row-0"))
        #expect(!loads.ids.contains("row-39"))
    }

    @Test func aRailOffThePageLoadsNothingEvenIfItsCardsAreInItsOwnViewport() async {
        let loads = Loads()
        let page = ScrollView(.vertical) {
            VStack(spacing: 0) {
                rail("top", count: 6, loads: loads)
                Color.clear.frame(height: 3_000)
                rail("far", count: 6, loads: loads)
            }
        }
        let host = SwiftUIViewDiagnosticHost.LiveHost(page, width: 900, height: 400)
        defer { host.close() }
        await settle()
        #expect(loads.ids.contains("top-0"))
        #expect(!loads.ids.contains { $0.hasPrefix("far-") }, "off-page rail loaded: \(loads.ids.sorted())")
    }

    @Test func suspendedArtworkWaitsAndLoadsWhenResumed() async {
        @MainActor final class Gate: ObservableObject { @Published var suspended = true }
        struct Screen: View {
            @ObservedObject var gate: Gate
            let loads: Loads
            var body: some View {
                Card(id: "covered", loads: loads).environment(\.artworkDemandSuspended, gate.suspended)
            }
        }
        let loads = Loads(), gate = Gate()
        let host = SwiftUIViewDiagnosticHost.LiveHost(Screen(gate: gate, loads: loads), width: 300, height: 200)
        defer { host.close() }
        await settle()
        #expect(loads.ids.isEmpty, "loaded while suspended")
        gate.suspended = false
        await settle()
        #expect(loads.ids == ["covered"])
    }

    @Test func aHiddenAncestorOverridesAVisibleChild() async {
        let loads = Loads()
        let view = Card(id: "hidden-child", loads: loads)
            .limitArtworkDemandToScrollViewport()
            .environment(\.artworkViewportVisible, false)
        let host = SwiftUIViewDiagnosticHost.LiveHost(ScrollView { view }, width: 400, height: 300)
        defer { host.close() }
        await settle()
        #expect(loads.ids.isEmpty, "a child inside a hidden ancestor loaded")
    }
}
