#if os(visionOS)
import Foundation

/// A single automatic Cinema opening can use a prepared, stationary picture.
/// This is not evidence of decoded playback for manual Expand or the watchdog.
@MainActor
final class CinemaPreshow {
    struct Ticket: Equatable {
        let request: UUID
        let player: ObjectIdentifier
        let item: ObjectIdentifier
    }

    enum Outcome: String { case settled, unavailable, expired, interrupted }

    private(set) var current: Ticket?
    private var settled: (() -> Bool)?
    private var unavailable = false
    private var loadedAt: ContinuousClock.Instant?

    func begin(_ ticket: Ticket) {
        current = ticket
        settled = nil
        unavailable = false
        loadedAt = nil
    }

    func finish(_ ticket: Ticket) {
        guard current == ticket else { return }
        current = nil
        settled = nil
    }

    func ticket(for player: ObjectIdentifier?) -> Ticket? {
        guard let current, current.player == player else { return nil }
        return current
    }

    func didLoad(_ ticket: Ticket, lightsSettled: @escaping () -> Bool) {
        guard current == ticket else { return }
        settled = lightsSettled
        loadedAt = .now
    }

    /// For the trace: a wait that ran out lost its time to the hall or to the fade (U61).
    func hallReport(since waitBegan: ContinuousClock.Instant) -> String {
        guard let loadedAt else { return "the hall had not come" }
        let into = Int((waitBegan.duration(to: loadedAt) / .milliseconds(1)).rounded())
        return into <= 0 ? "the hall came \(-into) ms before the wait" : "the hall came \(into) ms into the wait"
    }

    func roomUnavailable(_ ticket: Ticket) {
        guard current == ticket else { return }
        unavailable = true
    }

    // Only after the OS actually opens our room. A missing package, a
    // disappearing room or a lost load callback must never strand Play.
    func waitForLights(_ ticket: Ticket,
                       maximum: Duration = .milliseconds(2750),
                       ownsRequest: () -> Bool) async -> Outcome {
        let deadline = ContinuousClock.now + maximum
        while !Task.isCancelled, current == ticket, ownsRequest() {
            if unavailable { return .unavailable }
            if settled?() == true { return .settled }
            let remaining = ContinuousClock.now.duration(to: deadline)
            guard remaining > .zero else { return .expired }
            do { try await Task.sleep(for: min(.milliseconds(20), remaining)) }
            catch { return .interrupted }
        }
        return .interrupted
    }
}
#endif
