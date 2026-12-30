import CoreGraphics
import Testing
@testable import VPStudio

/// A card already on screen when it appears gets artwork demand without a
/// scroll; one realized off screen does not load ahead. The mounted proof is
/// EpisodeRailStillRequestTests (rows inserted after the page is shown).
@Suite("Artwork viewport visibility")
struct ArtworkViewportVisibilityTests {
    private let card = CGSize(width: 220, height: 124)

    @Test func aCardInsideTheViewportIsVisibleAtOnce() {
        #expect(ArtworkViewportVisibility.isVisible(size: card, viewport: CGRect(x: -40, y: 0, width: 1_200, height: 300)))
    }

    @Test func aCardRealizedAheadOfTheViewportIsNot() {
        // Lazy realization one card past the trailing edge.
        #expect(!ArtworkViewportVisibility.isVisible(size: card, viewport: CGRect(x: -1_300, y: 0, width: 1_200, height: 300)))
        // Under the threshold: 5% of the card showing.
        #expect(!ArtworkViewportVisibility.isVisible(size: card, viewport: CGRect(x: 209, y: 0, width: 1_200, height: 300)))
        // Just over the threshold: about 11% showing.
        #expect(ArtworkViewportVisibility.isVisible(size: card, viewport: CGRect(x: 196, y: 0, width: 1_200, height: 300)))
    }

    @Test func aCardInItsRailButOffThePageIsNot() {
        let rail = CGRect(x: 0, y: 0, width: 900, height: 140)
        let pageFar = CGRect(x: 0, y: -3_000, width: 900, height: 400)
        #expect(!ArtworkViewportVisibility.isVisible(size: card, viewports: [rail, pageFar]))
        #expect(ArtworkViewportVisibility.isVisible(size: card, viewports: [rail, CGRect(x: 0, y: 0, width: 900, height: 400)]))
        #expect(ArtworkViewportVisibility.isVisible(size: card, viewports: [nil, rail]))
        #expect(!ArtworkViewportVisibility.isVisible(size: card, viewports: [nil, nil]))
    }

    @Test func theMeasureTreatsAMissingScrollViewAsNoConstraint() {
        let onScreen = ArtworkViewportVisibility.Measure(size: card, rail: CGRect(x: 0, y: 0, width: 900, height: 140),
                                                         page: nil)
        #expect(onScreen.isVisible && onScreen.page == nil && onScreen.rail == 1)
        let offPage = ArtworkViewportVisibility.Measure(size: card, rail: CGRect(x: 0, y: 0, width: 900, height: 140),
                                                        page: CGRect(x: 0, y: -3_000, width: 900, height: 400))
        #expect(!offPage.isVisible && offPage.page == 0)
        #expect(!ArtworkViewportVisibility.Measure(size: card, rail: nil, page: nil).isVisible)
    }

    /// Live geometry (candidate 39): an episode card at y = 623, 220 × 236,
    /// in a page whose vertical bound stops at y = 644 above the tab
    /// ornament's inset: 21 of 236 points (0.09) inside the bound, yet drawn.
    @Test func aCardRestingUnderTheBottomInsetIsVisible() {
        let card = CGSize(width: 220, height: 236)
        let page = CGRect(x: -24, y: -623, width: 1_280, height: 644)   // in the card's coordinates
        let rail = CGRect(x: -24, y: 0, width: 1_280, height: 236)
        #expect(ArtworkViewportVisibility.fraction(size: card, viewport: page)! < ArtworkViewportVisibility.threshold)
        #expect(ArtworkViewportVisibility.Measure(size: card, rail: rail, page: page).isVisible)
        // Three card heights below the bound is still not on screen.
        let farBelow = CGRect(x: -24, y: -1_400, width: 1_280, height: 644)
        #expect(!ArtworkViewportVisibility.Measure(size: card, rail: rail, page: farBelow).isVisible)
        // Two card widths past the rail's edge still waits.
        let pastRail = CGRect(x: -1_800, y: 0, width: 1_280, height: 236)
        #expect(!ArtworkViewportVisibility.Measure(size: card, rail: pastRail, page: nil).isVisible)
    }

    @Test func noViewportOrNoSizeIsNotVisible() {
        #expect(!ArtworkViewportVisibility.isVisible(size: card, viewport: nil))
        #expect(!ArtworkViewportVisibility.isVisible(size: .zero, viewport: CGRect(x: 0, y: 0, width: 100, height: 100)))
    }
}
