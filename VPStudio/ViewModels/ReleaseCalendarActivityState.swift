import Foundation
import Observation

@MainActor @Observable
final class ReleaseCalendarActivityState {
    private(set) var lastSeenAt: Date?
    private(set) var count = 0
    private(set) var isLoading = false
    private(set) var errorMessage: String?
    @ObservationIgnored private var loadID: UUID?
    @ObservationIgnored private var writeID: UUID?
    @ObservationIgnored private var writeTask: Task<Void, Error>?
    @ObservationIgnored private var entries: [ReleaseCalendarEntry] = []
    @ObservationIgnored private var scheduleBlocked = false
    @ObservationIgnored private var observedNow = Date()
    @ObservationIgnored private var observedTimeZone = TimeZone.current

    func update(entries: [ReleaseCalendarEntry], blocked: Bool, now: Date = Date(), timeZone: TimeZone = .current) {
        self.entries = entries
        scheduleBlocked = blocked
        observedNow = now
        observedTimeZone = timeZone
        recount()
    }

    func cancelLoading() {
        loadID = nil
        isLoading = false
    }

    func load(now: Date = Date(), read: () async throws -> String?, write: @escaping @MainActor (String) async throws -> Void) async {
        guard lastSeenAt == nil, !isLoading, !Task.isCancelled else { return }
        let id = UUID()
        loadID = id
        isLoading = true
        defer { if loadID == id { isLoading = false; loadID = nil } }
        do {
            let raw = try await read()
            guard loadID == id, !Task.isCancelled else { return }
            if let date = ReleaseCalendarActivityPolicy.timestamp(raw) {
                lastSeenAt = date
                errorMessage = nil
                recount()
            } else {
                await markSeen(now: now, write: write)
            }
        } catch {
            guard loadID == id, !Task.isCancelled else { return }
            errorMessage = "Couldn’t load your calendar visit. Retry to restore new-episode indicators."
            count = 0
        }
    }

    func markSeen(now: Date = Date(), write: @escaping @MainActor (String) async throws -> Void) async {
        guard now.timeIntervalSince1970.isFinite, now.timeIntervalSince1970 > 0, !Task.isCancelled else { return }
        cancelLoading()
        lastSeenAt = now
        observedNow = now
        count = 0
        errorMessage = nil
        let id = UUID()
        writeID = id
        let previous = writeTask
        let task = Task {
            _ = try? await previous?.value
            try await write(String(now.timeIntervalSince1970))
        }
        writeTask = task
        do {
            try await task.value
            if writeID == id { writeTask = nil }
        } catch {
            guard writeID == id else { return }
            writeTask = nil
            errorMessage = "Your calendar visit couldn’t be saved. The badge is cleared for this session; Retry will save it."
        }
    }

    private func recount() {
        count = scheduleBlocked ? 0 : ReleaseCalendarActivityPolicy.newEpisodeCount(
            entries: entries, lastSeenAt: lastSeenAt, now: observedNow, timeZone: observedTimeZone)
    }
}
