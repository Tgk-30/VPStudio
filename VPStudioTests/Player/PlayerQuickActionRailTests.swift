import Foundation
import Testing
@testable import VPStudio

/// The quick-action rail shows a trailing "more" cue only when items are
/// actually hidden off its end, and its pills stay easy to hit.
@Suite("Player quick-action rail")
struct PlayerQuickActionRailTests {
    @Test func theOverflowCueAppearsOnlyWhenItemsAreHidden() {
        #expect(!PlayerInfoPillScrollCuePolicy.showsTrailingCue(contentWidth: .nan, viewportWidth: 700, visibleTrailingEdge: 0))
        #expect(!PlayerInfoPillScrollCuePolicy.showsTrailingCue(contentWidth: 700, viewportWidth: 700, visibleTrailingEdge: 700))
        #expect(PlayerInfoPillScrollCuePolicy.showsTrailingCue(contentWidth: 760, viewportWidth: 700, visibleTrailingEdge: 700))
        #expect(!PlayerInfoPillScrollCuePolicy.showsTrailingCue(contentWidth: 760, viewportWidth: 700, visibleTrailingEdge: 760))
    }

    @Test func pillsMeetTheMinimumTapTarget() {
        #expect(PlayerCinematicChromePolicy.quickActionPillMinHeight == 42)
        #expect(PlayerCinematicChromePolicy.quickActionPillInteractionMinHeight >= VPSpace.minTapTarget)
    }
}
