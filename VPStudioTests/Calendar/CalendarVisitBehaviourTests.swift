import GRDB
import SwiftUI
import Testing
@testable import VPStudio

#if os(visionOS)
/// Opening Calendar is what clears its new-episode indicator: the visit is
/// saved through settings. A Calendar retained behind another tab, or showing
/// a title's details, is not a visit. A failed save says so and offers Retry.
@MainActor
@Suite("Calendar visits", .serialized)
struct CalendarVisitBehaviourTests {
    /// Hosts the calendar. With `until`, polls until it holds (up to 3 s);
    /// without, waits a fixed 900 ms, for checks that something did NOT happen.
    private func calendar(tab: SidebarTab = .calendar, details: MediaPreview? = nil, breakSettings: Bool = false,
                          until ready: ((AppState) -> Bool)? = nil)
        async throws -> (SwiftUIViewDiagnosticHost.LiveHost, AppState, DatabaseManager) {
        let database = try DatabaseManager(inMemoryNamed: "calendar-visit-\(UUID().uuidString)")
        try await database.migrate()
        let state = AppState(database: database, secretStore: TestSecretStore())
        state.isBootstrapping = false
        state.selectedTab = tab
        state.calendarDetailSelection = details
        if breakSettings {
            try await database.writeInTransaction { db in try db.execute(sql: "DROP TABLE app_settings") }
        }
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack { ReleaseCalendarView() }
            .environment(state).environment(\.scenePhase, .active), width: 1_200, height: 1_000)
        if let ready {
            let deadline = ContinuousClock.now + .seconds(3)
            while !ready(state), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(25)) }
        } else {
            try await Task.sleep(for: .milliseconds(900))
        }
        return (host, state, database)
    }

    /// Plain values for expectations, so a failure doesn't print the app state.
    private func visit(_ state: AppState, _ database: DatabaseManager) async throws -> (shown: Date?, saved: String?) {
        let shown = state.releaseCalendarActivity.lastSeenAt
        let saved = try await database.getSetting(key: SettingsKeys.releaseCalendarLastSeenAt)
        return (shown, saved)
    }

    private func savedVisit(_ database: DatabaseManager) async throws -> String? {
        let deadline = ContinuousClock.now + .seconds(3)
        var saved = try await database.getSetting(key: SettingsKeys.releaseCalendarLastSeenAt)
        while saved == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
            saved = try await database.getSetting(key: SettingsKeys.releaseCalendarLastSeenAt)
        }
        return saved
    }

    @Test func openingCalendarSavesTheVisit() async throws {
        let opened = Date()
        let (host, state, database) = try await calendar(until: { $0.releaseCalendarActivity.lastSeenAt != nil })
        defer { host.close() }
        let saved = try await savedVisit(database)
        let finished = Date()
        let shown = try #require(state.releaseCalendarActivity.lastSeenAt)
        let value = try #require(saved)
        // The visit is now, and what was saved is that same moment.
        #expect(shown >= opened.addingTimeInterval(-1) && shown <= finished.addingTimeInterval(1), "\(shown)")
        let savedSeconds = try #require(Double(value), "saved visit isn't a timestamp: \(value)")
        #expect(abs(savedSeconds - shown.timeIntervalSince1970) < 0.001, "\(value) vs \(shown)")
    }

    @Test func aCalendarBehindAnotherTabIsNotAVisit() async throws {
        let (host, state, database) = try await calendar(tab: .discover)
        defer { host.close() }
        let recorded = try await visit(state, database)
        #expect(recorded.shown == nil)
        #expect(recorded.saved == nil)
    }

    @Test func showingATitlesDetailsIsNotAVisit() async throws {
        let (host, state, database) = try await calendar(details: MediaPreview(id: "tt-calendar-detail", type: .series,
                                                                                title: "Calendar Detail"))
        defer { host.close() }
        let recorded = try await visit(state, database)
        #expect(recorded.shown == nil)
        #expect(recorded.saved == nil)
    }

    @Test func aVisitThatCannotBeSavedSaysSoAndOffersRetry() async throws {
        let (host, state, database) = try await calendar(breakSettings: true,
                                                         until: { $0.releaseCalendarActivity.errorMessage != nil })
        defer { host.close() }
        let shownError = state.releaseCalendarActivity.errorMessage
        let message = try #require(shownError)
        await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains { $0.contains(message) } }
        let text = host.accessibleText()
        #expect(text.contains { $0.contains(message) }, "\(text)")
        #expect(text.contains { $0.hasPrefix("Retry") }, "\(text)")

        // Once settings can be written again, Retry saves the visit and the message goes.
        try await database.writeInTransaction { db in
            try db.execute(sql: "CREATE TABLE app_settings (key TEXT PRIMARY KEY NOT NULL, value TEXT)")
        }
        #expect(host.activate("Retry"), "\(host.accessibleText())")
        let saved = try await savedVisit(database)
        #expect(saved.flatMap(Double.init) != nil, "Retry didn't save the visit: \(String(describing: saved))")
        let deadline = ContinuousClock.now + .seconds(3)
        while host.accessibleText().contains(where: { $0.contains(message) }), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        let cleared = state.releaseCalendarActivity.errorMessage
        #expect(cleared == nil)
        #expect(!host.accessibleText().contains { $0.contains(message) }, "\(host.accessibleText())")
    }
}
#endif
