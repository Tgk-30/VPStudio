#if os(visionOS)
import SwiftUI
import Testing
@testable import VPStudio

@MainActor @Suite("Home shelf realization")
struct HomeShelfRealizationTests {
    @Test func returningHomeBuildsTheVisibleShelvesAndRestoresADistantBookmark() async {
        let shelves: [DiscoverHomeSection] = [.featured] + (1...20).map { .catalog("row-\($0)") }
        let target = shelves[17]
        let viewport = DiscoverHomeViewport()
        var mounted: Set<DiscoverHomeSection> = []
        var visible: Set<DiscoverHomeSection> = []
        func showHome() -> SwiftUIViewDiagnosticHost.LiveHost {
            SwiftUIViewDiagnosticHost.LiveHost(
                ScrollView {
                    DiscoverHomeColumn {
                        Color.clear.frame(height: 0).padding(.bottom, -28).id(DiscoverHomeSection.heading)
                        DiscoverHomeShelfStack(sections: shelves) { section in
                            Color.gray.frame(height: section == .featured ? 380 : 320)
                                .onAppear { mounted.insert(section) }
                                .onScrollVisibilityChange(threshold: 0.3) { shown in
                                    if shown { visible.insert(section) } else { visible.remove(section) }
                                }
                        }
                    }
                }
                .modifier(DiscoverHomeViewportRetention(viewport: viewport, sections: [.heading] + shelves,
                                                        disabled: false)),
                width: 800, height: 700)
        }
        let initial = showHome()
        let appeared = await SwiftUIViewDiagnosticHost.waitUntil { visible.contains(.featured) }
        #expect(appeared)
        #expect(!mounted.contains(target))
        initial.close()
        visible.removeAll()
        viewport.remember(target, in: [.heading] + shelves)
        let returned = showHome()
        defer { returned.close() }
        let restored = await SwiftUIViewDiagnosticHost.waitUntil { visible.contains(target) }
        #expect(restored)
    }
}
#endif
