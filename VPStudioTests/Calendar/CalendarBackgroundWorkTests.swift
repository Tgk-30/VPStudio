import Observation
import SwiftUI
import Testing
@testable import VPStudio

#if os(visionOS)
/// The browser's new-episode indicator is fed by background Calendar work.
/// That work runs only while the app is in the foreground and has finished
/// starting up, and the schedule lookup waits a few seconds so the first
/// browsing requests go first. Hosts the real modifier with a test AppState
/// that has no metadata keys, so a schedule lookup is observable (it marks
/// the calendar unsupported) without any network request.
@MainActor
@Suite("Calendar background work", .serialized)
struct CalendarBackgroundWorkTests {
    @Observable final class Conditions {
        var phase: ScenePhase
        init(_ phase: ScenePhase) { self.phase = phase }
    }

    private struct Probe: View {
        let conditions: Conditions
        var body: some View {
            Color.clear.frame(width: 20, height: 20)
                .modifier(ReleaseCalendarActivityModifier(disablesAutomaticTasks: false))
                .environment(\.scenePhase, conditions.phase)
                .environment(\.browsingExperience, .advanced)
        }
    }

    private func start(_ phase: ScenePhase, bootstrapping: Bool = false)
        async throws -> (AppState, Conditions, SwiftUIViewDiagnosticHost.LiveHost) {
        let database = try DatabaseManager(inMemoryNamed: "calendar-background-\(UUID().uuidString)")
        try await database.migrate()
        let state = AppState(database: database, secretStore: TestSecretStore())
        state.isBootstrapping = bootstrapping
        let conditions = Conditions(phase)
        let host = SwiftUIViewDiagnosticHost.LiveHost(Probe(conditions: conditions).environment(state), width: 200, height: 200)
        return (state, conditions, host)
    }

    /// The calendar visit was read (and, with nothing saved, recorded).
    /// Checks return plain values so a failure doesn't print the app state.
    private func visitLoaded(_ state: AppState) -> () -> Bool { { state.releaseCalendarActivity.lastSeenAt != nil } }
    /// A schedule lookup ran: with no metadata keys it reports Calendar as unsupported.
    private func scheduleLoaded(_ state: AppState) -> () -> Bool { { !state.releaseCalendarViewModel.isSupported } }

    @Test func nothingRunsWhileTheAppIsInTheBackground() async throws {
        let (state, _, host) = try await start(.background)
        defer { host.close() }
        let visit = visitLoaded(state), schedule = scheduleLoaded(state)
        try await Task.sleep(for: .seconds(4))
        #expect(!visit())
        #expect(!schedule())
        let loading = state.releaseCalendarActivity.isLoading
        #expect(!loading)
    }

    @Test func inTheForegroundTheVisitLoadsAtOnceAndTheScheduleAfterADelay() async throws {
        let (state, _, host) = try await start(.active)
        defer { host.close() }
        let visit = visitLoaded(state), schedule = scheduleLoaded(state)
        try await Task.sleep(for: .milliseconds(1_000))
        #expect(visit())
        #expect(!schedule(), "the schedule lookup did not wait for browsing to settle")
        try await waitUntil(timeout: .seconds(6)) { schedule() }
        #expect(schedule())
    }

    @Test func goingToTheBackgroundDuringTheDelayStopsTheScheduleLookup() async throws {
        let (state, conditions, host) = try await start(.active)
        defer { host.close() }
        let visit = visitLoaded(state), schedule = scheduleLoaded(state)
        try await Task.sleep(for: .milliseconds(1_000))
        #expect(visit())
        conditions.phase = .background
        try await Task.sleep(for: .seconds(4))
        #expect(!schedule())
    }

    @Test func nothingRunsUntilStartupFinishes() async throws {
        let (state, _, host) = try await start(.active, bootstrapping: true)
        defer { host.close() }
        let visit = visitLoaded(state)
        try await Task.sleep(for: .seconds(1))
        #expect(!visit())
        state.isBootstrapping = false
        try await waitUntil(timeout: .seconds(3)) { visit() }
        #expect(visit())
    }

    @Test func nothingRunsWhileAPlayerIsOpen() async throws {
        let database = try DatabaseManager(inMemoryNamed: "calendar-background-\(UUID().uuidString)")
        try await database.migrate()
        let state = AppState(database: database, secretStore: TestSecretStore())
        state.isBootstrapping = false
        // A session request is only a value here; nothing is played.
        state.activePlayerSession = PlayerSessionRequest(stream: Fixtures.stream(), mediaTitle: "Open Player",
                                                         mediaId: "tt-open-player", episodeId: nil)
        let host = SwiftUIViewDiagnosticHost.LiveHost(Probe(conditions: Conditions(.active)).environment(state),
                                                      width: 200, height: 200)
        defer { host.close() }
        let visit = visitLoaded(state)
        try await Task.sleep(for: .seconds(1))
        #expect(!visit())
        state.activePlayerSession = nil
        try await waitUntil(timeout: .seconds(3)) { visit() }
        #expect(visit())
    }

    private func waitUntil(timeout: Duration, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(100)) }
    }
}
#endif
