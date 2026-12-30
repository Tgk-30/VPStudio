import Foundation
import Testing
@testable import VPStudio

/// Tab badge counts (Downloads, Settings): overlapping refreshes run one at a
/// time, a stale read never publishes over a newer request, a failed read
/// keeps the last good count, and Reset All Data clears it.
@MainActor
@Suite("Root navigation badge count")
struct RootNavigationBadgeCountTests {
    @Test func theLatestRequestWinsAndOnlyOneReadRunsAtATime() async {
        let badge = RootNavigationBadgeCount()
        var running = 0, peak = 0, reads = 0
        func slowRead(_ value: Int) -> @MainActor () async throws -> Int {
            {
                running += 1; peak = max(peak, running); reads += 1
                try? await Task.sleep(for: .milliseconds(60))
                running -= 1
                return value
            }
        }
        badge.request(slowRead(1))
        badge.request(slowRead(2))
        let last = badge.request(slowRead(3))
        await last.value
        #expect(badge.value == 3)
        #expect(peak == 1, "reads overlapped")
        #expect(reads <= 2, "superseded requests should collapse, got \(reads) reads")
    }

    @Test func aFailedReadKeepsTheLastGoodCount() async {
        struct Failure: Error {}
        let badge = RootNavigationBadgeCount()
        await badge.request { 4 }.value
        await badge.request { throw Failure() }.value
        #expect(badge.value == 4)
    }

    @Test func resetClearsTheCountAndStopsAPendingRead() async {
        let badge = RootNavigationBadgeCount()
        await badge.request { 5 }.value
        let pending = badge.request {
            try? await Task.sleep(for: .milliseconds(80))
            return 9
        }
        badge.reset()
        await pending.value
        try? await Task.sleep(for: .milliseconds(100))
        #expect(badge.value == 0)
        await badge.request { 2 }.value
        #expect(badge.value == 2, "a new request works after reset")
    }

    @Test func badgesShowOnlyForActionableCounts() {
        #expect(TabBadgePolicy.shouldShowBadge(for: .downloads, activeDownloadCount: 1, settingsWarningCount: 0))
        #expect(!TabBadgePolicy.shouldShowBadge(for: .downloads, activeDownloadCount: 0, settingsWarningCount: 3))
        #expect(TabBadgePolicy.shouldShowBadge(for: .settings, activeDownloadCount: 0, settingsWarningCount: 1))
        #expect(TabBadgePolicy.shouldShowBadge(for: .calendar, activeDownloadCount: 0, settingsWarningCount: 0, calendarNewEpisodeCount: 2))
    }
}
