import Foundation
import SwiftUI
#if os(macOS)
import AppKit
#endif
import Testing
@testable import VPStudio

@Suite("Calendar indicator navigation and lifecycle wiring")
struct CalendarActivityNavigationTests {
    @Test func calendarBadgeHasItsOwnCountAndDoesNotAffectOtherTabs() {
        #expect(TabBadgePolicy.shouldShowBadge(for: .calendar, activeDownloadCount: 0, settingsWarningCount: 0, calendarNewEpisodeCount: 2))
        #expect(!TabBadgePolicy.shouldShowBadge(for: .calendar, activeDownloadCount: 10, settingsWarningCount: 10))
        #expect(!TabBadgePolicy.shouldShowBadge(for: .calendar, activeDownloadCount: 0, settingsWarningCount: 0, calendarNewEpisodeCount: -1))
        #expect(!TabBadgePolicy.shouldShowBadge(for: .library, activeDownloadCount: 0, settingsWarningCount: 0, calendarNewEpisodeCount: 10))
    }

    @Test func visibleCountsStayBoundedButAccessibilityRetainsTheRealCount() {
        #expect(TabBadgePolicy.countLabel(100) == "99+")
        #expect(TabBadgePolicy.countLabel(1) == "1")
        #expect(TabBadgePolicy.accessibilityValue(for: .calendar, calendarNewEpisodeCount: 1) == "1 new episode")
        #expect(TabBadgePolicy.accessibilityValue(for: .calendar, calendarNewEpisodeCount: 100) == "100 new episodes")
        #expect(TabBadgePolicy.accessibilityValue(for: .calendar, calendarNewEpisodeCount: 0).isEmpty)
    }

    @Test func contentViewPassesTheLiveCountToBothNavigationLayouts() throws {
        // What each layout reads to VoiceOver is behavioural now: TabBadgeAccessibilityTests. This keeps the
        // ContentView wiring until a hosted ContentView test exists.
        let content = try read("VPStudio/Views/Windows/ContentView.swift")
        #expect(content.components(separatedBy: "calendarNewEpisodeCount: appState.releaseCalendarActivity.count").count == 5)
    }

    @Test func backgroundPollingStaysLazyAboutMoviePages() throws {
        // Foreground-only work, the start-up and player gates and the first delay are behavioural now:
        // CalendarBackgroundWorkTests. The poll interval and movie-page laziness still need a calendar
        // view model that accepts a fake provider.
        let source = try read("VPStudio/Views/Windows/Calendar/ReleaseCalendarActivityModifier.swift")
        #expect(source.contains("Task.sleep(for: .seconds(60))"))
        #expect(source.contains("includeMovies: false"))
        #expect(source.contains("!appState.closingPlayerSessionIDs.isEmpty"))
    }

    @Test func resetReplacesTheActivityState() throws {
        // Saving a real visit, and the Retry after a failed save, are behavioural now: CalendarVisitBehaviourTests.
        let state = try read("VPStudio/App/AppState.swift")
        #expect(state.components(separatedBy: "releaseCalendarActivity = ReleaseCalendarActivityState()").count == 3)
    }

    @Test func mountedScheduleUsesTheSharedDay() throws {
        // Details not counting as a visit is behavioural now: CalendarVisitBehaviourTests.showingATitlesDetailsIsNotAVisit.
        let calendar = try read("VPStudio/Views/Windows/Calendar/ReleaseCalendarView.swift")
        let modifier = try read("VPStudio/Views/Windows/Calendar/ReleaseCalendarActivityModifier.swift")
        #expect(calendar.contains("ScheduleRequest(isVisible: isCalendarVisible, day: model.today)"))
        #expect(calendar.contains("model.selectToday()"))
        #expect(calendar.contains("isToday: day == model.today"))
        #expect(!calendar.contains("up to 30 followed series"))
        #expect(modifier.contains(".NSCalendarDayChanged") && modifier.contains(".NSSystemTimeZoneDidChange"))
        #expect(modifier.contains("guard !refreshCalendarClock() else { return }"))
        #expect(modifier.contains("refreshLocalDay(now: now, timeZone: timeZone)"))
        #expect(modifier.contains("updateIndicator(now: now, timeZone: timeZone)"))
    }

    @Test func calendarGridUsesTheSameDayLookupAsTheSelectedPanel() throws {
        let source = try ProcessInfo.processInfo.environment["VPSTUDIO_CALENDAR_GRID_BASELINE"].map {
            try String(contentsOfFile: $0, encoding: .utf8)
        } ?? read("VPStudio/Views/Windows/Calendar/ReleaseCalendarView.swift")
        #expect(source.contains("ReleaseCalendarDayTile(day: day, entries: index.entries(on: day, kind: kind)"))
        #expect(source.contains("model.dayIndex.entries(on: model.selectedDay, kind: releaseKind)"))
        #expect(!source.contains("model.snapshot.entries.filter"))
    }

    #if os(macOS)
    @MainActor @Test func compactCountDoesNotEllipsizeWhenTheIconProposesANarrowOverlay() throws {
        let marker = TabBadgeMarker(tab: .calendar, calendarNewEpisodeCount: 100, dotSize: 7)
        let ideal = ImageRenderer(content: marker)
        let narrow = ImageRenderer(content: marker)
        narrow.proposedSize = ProposedViewSize(width: 18, height: 18)
        let idealImage = try #require(ideal.nsImage)
        let narrowImage = try #require(narrow.nsImage)
        #expect(idealImage.size.width > 18)
        #expect(abs(idealImage.size.width - narrowImage.size.width) < 0.01)
    }
    #endif

    private func read(_ path: String) throws -> String {
        let root = TestSourceTree.url(#filePath).resolvingSymlinksInPath()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }
}
