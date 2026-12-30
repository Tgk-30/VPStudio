import Testing
@testable import VPStudio

/// B9: the top edge fades only once a page has scrolled, so a banner or heading
/// resting at the top is never faded.
@Suite("Top scroll edge fade")
struct TopScrollEdgeFadeTests {
    @Test func fadesOnlyAfterScrollingPastTheRestingPosition() {
        #expect(!VPTopScrollEdgeFade.fades(offsetY: 0, topInset: 0))
        // At rest under a top inset the offset is minus the inset.
        #expect(!VPTopScrollEdgeFade.fades(offsetY: -44, topInset: 44))
        #expect(!VPTopScrollEdgeFade.fades(offsetY: 0.5, topInset: 0), "a sub-point nudge is not a scroll")
        #expect(VPTopScrollEdgeFade.fades(offsetY: 24, topInset: 0))
        #expect(VPTopScrollEdgeFade.fades(offsetY: -20, topInset: 44))
        #expect(VPTopScrollEdgeFade.height <= 32, "a fade, not a band that hides the first heading")
        // At rest the edge draws nothing at all (no mask, no layer).
        #expect(VPTopScrollEdgeFade.edgeOpacity(isScrolled: false) == 0)
        #expect(VPTopScrollEdgeFade.edgeOpacity(isScrolled: true) > 0)
    }
}
