import Foundation
import GRDB
import Testing
@testable import VPStudio

private let activityNow = ISO8601DateFormatter().date(from: "2026-11-17T18:00:00Z")!
private let activityZone = TimeZone(secondsFromGMT: 0)!
private func activityEntry(_ day: String, episode: Int = 1, mediaID: String = "series-tmdb-42", tmdbID: Int? = 42) -> ReleaseCalendarEntry {
    ReleaseCalendarEntry(media: MediaPreview(id: mediaID, type: .series, title: "Followed show", tmdbId: tmdbID),
        date: ReleaseCalendarDay(rawValue: day)!,
        episode: Episode(id: "episode-\(episode)", mediaId: mediaID, seasonNumber: 1, episodeNumber: episode))
}

@Suite("New episode indicator dates and identity")
struct ReleaseCalendarActivityPolicyTests {
    @Test func countsOnlyFollowedEpisodesAfterTheVisitAndThroughToday() {
        let entries = [activityEntry("2026-11-15"), activityEntry("2026-11-16", episode: 2),
            activityEntry("2026-11-17", episode: 3), activityEntry("2026-11-18", episode: 4)]
        let seen = ISO8601DateFormatter().date(from: "2026-11-16T12:00:00Z")!
        #expect(ReleaseCalendarActivityPolicy.newEpisodeCount(entries: entries, lastSeenAt: seen, now: activityNow, timeZone: activityZone) == 1)
    }

    @Test func moviePagesAndDuplicateProviderIdentitiesDoNotInflateTheBadge() {
        var movie = activityEntry("2026-11-17")
        movie.media.type = .movie
        movie.episode = nil
        let entries = [activityEntry("2026-11-17"), activityEntry("2026-11-17", mediaID: "tt-alias"), movie]
        #expect(ReleaseCalendarActivityPolicy.newEpisodeCount(entries: entries, lastSeenAt: activityNow.addingTimeInterval(-86_400), now: activityNow, timeZone: activityZone) == 1)
    }

    @Test func localAirDateIsNotComparedAtUTCMidnight() {
        let now = ISO8601DateFormatter().date(from: "2026-11-17T01:00:00Z")!
        let seen = now.addingTimeInterval(-12 * 3_600)
        let entries = [activityEntry("2026-11-17")]
        #expect(ReleaseCalendarActivityPolicy.newEpisodeCount(entries: entries, lastSeenAt: seen, now: now,
            timeZone: TimeZone(identifier: "America/Los_Angeles")!) == 0)
        #expect(ReleaseCalendarActivityPolicy.newEpisodeCount(entries: entries, lastSeenAt: seen, now: now,
            timeZone: TimeZone(identifier: "Asia/Tokyo")!) == 1)
    }

    @Test func skippedCivilDayIsNotNormalizedIntoAnotherReleaseDate() {
        let day = activityEntry("2011-12-30")
        let now = ISO8601DateFormatter().date(from: "2012-01-01T12:00:00Z")!
        #expect(ReleaseCalendarActivityPolicy.newEpisodeCount(entries: [day], lastSeenAt: now.addingTimeInterval(-5 * 86_400),
            now: now, timeZone: TimeZone(identifier: "Pacific/Apia")!) == 0)
    }

    @Test func missingInvalidAndFutureWatermarksCannotCreateABacklog() {
        for date in [nil, Date(timeIntervalSince1970: -1), Date(timeIntervalSince1970: .nan), activityNow.addingTimeInterval(1)] as [Date?] {
            #expect(ReleaseCalendarActivityPolicy.newEpisodeCount(entries: [activityEntry("2026-11-17")], lastSeenAt: date,
                now: activityNow, timeZone: activityZone) == 0)
        }
    }

    @Test(arguments: [nil, "", "nan", "inf", "-10", "0", "not-a-date"] as [String?])
    func storedWatermarkRejectsInvalidNumbers(raw: String?) { #expect(ReleaseCalendarActivityPolicy.timestamp(raw) == nil) }
}

@Suite("Persistent calendar visits", .timeLimit(.minutes(1)))
@MainActor
struct ReleaseCalendarActivityStateTests {
    private enum Failure: Error { case unavailable }

    private func resetFixture(_ sandbox: ResetSandbox) async throws -> AppState {
        let database = try DatabaseManager(inMemoryNamed: "calendar-reset-\(UUID())")
        try await database.migrate()
        let app = AppState(database: database, secretStore: TestSecretStore(),
                           testHooks: .init(cleanupPersistentArtifacts: { _ in }))
        app.resetDependencies = sandbox.dependencies
        return app
    }

    @Test func resetClearsTheBadgeAndTheNextVisitStartsWithoutABacklog() async throws {
        let sandbox = try ResetSandbox()
        defer { sandbox.close() }
        let app = try await resetFixture(sandbox)
        let old = app.releaseCalendarActivity
        let key = SettingsKeys.releaseCalendarLastSeenAt
        let settings = app.settingsManager
        await old.markSeen(now: activityNow.addingTimeInterval(-86_400)) {
            try await settings.setString(key: key, value: $0)
        }
        let entries = [activityEntry("2026-11-17")]
        old.update(entries: entries, blocked: false, now: activityNow, timeZone: activityZone)
        try #require(old.count == 1 && old.errorMessage == nil)
        let saved = try await settings.getString(key: key)
        try #require(ReleaseCalendarActivityPolicy.timestamp(saved) == old.lastSeenAt)

        try await app.resetAllData()
        let fresh = app.releaseCalendarActivity
        let next = app.settingsManager
        #expect(fresh !== old)
        #expect(fresh.count == 0 && fresh.lastSeenAt == nil)
        let cleared = try await next.getString(key: key)
        #expect(cleared == nil)
        fresh.update(entries: entries, blocked: false, now: activityNow, timeZone: activityZone)
        await fresh.load(now: activityNow, read: { try await next.getString(key: key) },
                         write: { try await next.setString(key: key, value: $0) })
        let initialized = try await next.getString(key: key)
        #expect(ReleaseCalendarActivityPolicy.timestamp(initialized) == activityNow)
        #expect(fresh.lastSeenAt == activityNow && fresh.count == 0 && fresh.errorMessage == nil)
    }

    @Test func aVisitReadCompletingAfterResetCannotRelightTheBadge() async throws {
        let sandbox = try ResetSandbox()
        defer { sandbox.close() }
        let app = try await resetFixture(sandbox)
        let old = app.releaseCalendarActivity
        old.update(entries: [activityEntry("2026-11-17")], blocked: false, now: activityNow, timeZone: activityZone)
        // Commit the reset between the old read starting and returning its timestamp.
        await old.load(now: activityNow, read: {
            try await app.resetAllData()
            return String(activityNow.addingTimeInterval(-86_400).timeIntervalSince1970)
        }, write: { _ in Issue.record("A saved visit must not need initialization") })
        try #require(old.count == 1 && old.errorMessage == nil)
        let live = app.releaseCalendarActivity
        #expect(live.count == 0 && live.lastSeenAt == nil && !live.isLoading)
    }

    @Test func firstUseInitializesNowInsteadOfShowingOldReleases() async {
        let state = ReleaseCalendarActivityState()
        var stored: String?
        state.update(entries: [activityEntry("2026-11-17")], blocked: false, now: activityNow, timeZone: activityZone)
        await state.load(now: activityNow, read: { nil }, write: { stored = $0 })
        #expect(state.lastSeenAt == activityNow && state.count == 0)
        #expect(ReleaseCalendarActivityPolicy.timestamp(stored) == activityNow)
    }

    @Test func loadingTheSavedVisitCountsActualNewDatesAndHidesFailedSchedules() async {
        let state = ReleaseCalendarActivityState()
        state.update(entries: [activityEntry("2026-11-17")], blocked: false, now: activityNow, timeZone: activityZone)
        await state.load(read: { String(activityNow.addingTimeInterval(-86_400).timeIntervalSince1970) }, write: { _ in Issue.record("Existing visit must not be rewritten") })
        #expect(state.count == 1)
        state.update(entries: [activityEntry("2026-11-17")], blocked: true, now: activityNow, timeZone: activityZone)
        #expect(state.count == 0)
    }

    @Test func readFailureDoesNotOverwriteTheStoredVisitAndRetryWorks() async {
        let state = ReleaseCalendarActivityState()
        var writes = 0
        await state.load(read: { throw Failure.unavailable }, write: { _ in writes += 1 })
        #expect(state.lastSeenAt == nil && state.errorMessage != nil && writes == 0)
        await state.load(now: activityNow, read: { nil }, write: { _ in writes += 1 })
        #expect(state.lastSeenAt == activityNow && writes == 1 && state.errorMessage == nil)
    }

    @Test func failedVisitSaveClearsTheSessionIndicatorAndExposesRetry() async {
        let state = ReleaseCalendarActivityState()
        await state.markSeen(now: activityNow) { _ in throw Failure.unavailable }
        #expect(state.count == 0 && state.lastSeenAt == activityNow && state.errorMessage != nil)
        var saved: String?
        await state.markSeen(now: activityNow) { saved = $0 }
        #expect(ReleaseCalendarActivityPolicy.timestamp(saved) == activityNow && state.errorMessage == nil)
    }

    @Test func aVisitInvalidatesAnOlderInFlightPreferenceRead() async {
        let state = ReleaseCalendarActivityState()
        let gate = Gate()
        let task = Task { await state.load(read: { await gate.wait(); return "10" }, write: { _ in Issue.record("Old read must not initialize") }) }
        await gate.entered()
        await state.markSeen(now: activityNow) { _ in }
        gate.release()
        await task.value
        #expect(state.lastSeenAt == activityNow && !state.isLoading)
    }

    @Test func rapidVisitsPersistInOrderWithoutAnOldFailureReplacingTheNewestSuccess() async {
        let state = ReleaseCalendarActivityState()
        let gate = Gate()
        var writes: [String] = []
        let first = Task { await state.markSeen(now: activityNow) { writes.append($0); await gate.wait(); throw Failure.unavailable } }
        await gate.entered()
        let later = activityNow.addingTimeInterval(5)
        let second = Task { await state.markSeen(now: later) { writes.append($0) } }
        await Task.yield()
        gate.release()
        await first.value
        await second.value
        #expect(writes == [String(activityNow.timeIntervalSince1970), String(later.timeIntervalSince1970)])
        #expect(state.lastSeenAt == later && state.errorMessage == nil)
    }

    @Test func aRealSQLiteRoundTripRestoresTheSerializedVisitInANewState() async throws {
        let database = try DatabaseQueue()
        try await database.write { try $0.execute(sql: "CREATE TABLE visit (value TEXT)") }
        let write: @MainActor (String) async throws -> Void = { value in
            try await database.write {
                try $0.execute(sql: "DELETE FROM visit")
                try $0.execute(sql: "INSERT INTO visit (value) VALUES (?)", arguments: [value])
            }
        }
        let first = ReleaseCalendarActivityState()
        await first.markSeen(now: activityNow, write: write)
        let restored = ReleaseCalendarActivityState()
        await restored.load(read: { try await database.read { try String.fetchOne($0, sql: "SELECT value FROM visit") } }, write: write)
        #expect(restored.lastSeenAt == activityNow && restored.errorMessage == nil)
    }

    @MainActor private final class Gate {
        private var continuation: CheckedContinuation<Void, Never>?
        private var observer: CheckedContinuation<Void, Never>?
        func wait() async { await withCheckedContinuation { continuation = $0; observer?.resume(); observer = nil } }
        func entered() async { if continuation == nil { await withCheckedContinuation { observer = $0 } } }
        func release() { continuation?.resume(); continuation = nil }
    }
}
