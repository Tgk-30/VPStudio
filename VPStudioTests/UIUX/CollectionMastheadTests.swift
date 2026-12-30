import SwiftUI
import Testing
@testable import VPStudio

/// A collection page names itself once, in the bar. The masthead card shows
/// only when it adds where the titles come from.
@MainActor
@Suite("Collection masthead")
struct CollectionMastheadTests {
    @Test func anOrdinaryHomeCollectionHasNoSecondTitleCard() {
        #expect(!DiscoverCollectionMasthead.addsInformation(context: .collection, usesYAWF: false))
        #expect(DiscoverCollectionMasthead.addsInformation(context: .collection, usesYAWF: true))
        #expect(DiscoverCollectionMasthead.addsInformation(context: .snapshot, usesYAWF: false))
        #expect(DiscoverCollectionMasthead.addsInformation(context: .filtered, usesYAWF: false))
    }

    @Test func theMastheadNeverRepeatsTheCollectionTitle() {
        let text = SwiftUIViewDiagnosticHost.accessibleText(
            DiscoverCollectionMasthead(title: "Trending TV Shows", symbol: "tv", context: .snapshot, usesYAWF: false),
            width: 900, height: 300)
        #expect(!text.contains("Trending TV Shows"), "\(text)")
        #expect(text.contains { $0.contains("A curated selection") }, "\(text)")
    }
}
