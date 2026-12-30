import Foundation

/// Counts current decoded pictures plus submitted pictures across one owner's
/// encoders. Decoder/framework internal allocations are not an RSS estimate.
final class NativeVideoFrameBudget: @unchecked Sendable {
    enum Failure: Error, Equatable { case invalidReservation, exhausted, cancelled }
    struct Snapshot: Sendable {
        let reservedBytes: Int
        let peakBytes: Int
        let waiting: Int
    }

    final class Lease: @unchecked Sendable {
        private let budget: NativeVideoFrameBudget
        private let frameBytes: Int
        private let lock = NSLock()
        private var held = 1
        private var finished = false

        fileprivate init(budget: NativeVideoFrameBudget, frameBytes: Int) {
            self.budget = budget; self.frameBytes = frameBytes
        }

        func submitPicture(isCancelled: () -> Bool, whileWaiting: () throws -> Void = {}) throws {
            guard !lock.withLock({ finished }) else { throw Failure.cancelled }
            try budget.reserve(frameBytes, isCancelled: isCancelled, whileWaiting: whileWaiting)
            let accepted = lock.withLock {
                guard !finished else { return false }
                held += 1
                return true
            }
            if !accepted { budget.release(frameBytes); throw Failure.cancelled }
        }

        func completePicture() throws {
            let accepted = lock.withLock {
                guard !finished, held > 1 else { return false }
                held -= 1
                return true
            }
            guard accepted else { throw Failure.invalidReservation }
            budget.release(frameBytes)
        }

        func finish() {
            let count = lock.withLock {
                guard !finished else { return 0 }
                finished = true
                let count = held; held = 0
                return count
            }
            budget.release(count * frameBytes)
        }

        deinit { finish() }
    }

    let maximumBytes: Int
    private let waitTimeout: TimeInterval
    private let condition = NSCondition()
    private var reserved = 0
    private var peak = 0
    private var waiting = 0

    init(maximumBytes: Int = 256 * 1_024 * 1_024, waitTimeout: TimeInterval = 3) {
        precondition(maximumBytes > 0 && maximumBytes <= 256 * 1_024 * 1_024)
        precondition(waitTimeout.isFinite && waitTimeout > 0 && waitTimeout <= 3)
        self.maximumBytes = maximumBytes; self.waitTimeout = waitTimeout
    }

    var snapshot: Snapshot {
        condition.lock(); defer { condition.unlock() }
        return Snapshot(reservedBytes: reserved, peakBytes: peak, waiting: waiting)
    }

    func lease(frameBytes: Int, isCancelled: () -> Bool) throws -> Lease {
        try reserve(frameBytes, isCancelled: isCancelled)
        return Lease(budget: self, frameBytes: frameBytes)
    }

    private func reserve(_ bytes: Int, isCancelled: () -> Bool, whileWaiting: () throws -> Void = {}) throws {
        guard bytes > 0, bytes <= maximumBytes else { throw Failure.invalidReservation }
        let deadline = ProcessInfo.processInfo.systemUptime + waitTimeout
        condition.lock(); defer { condition.unlock() }
        waiting += 1; defer { waiting -= 1 }
        while true {
            if isCancelled() { throw Failure.cancelled }
            if bytes <= maximumBytes - reserved {
                reserved += bytes; peak = max(peak, reserved)
                return
            }
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw Failure.exhausted }
            // A ready encoder packet releases a reservation. Never prevent its
            // owning worker from draining that packet while waiting for space.
            condition.unlock()
            do { try whileWaiting() }
            catch { condition.lock(); throw error }
            condition.lock()
            if bytes <= maximumBytes - reserved { continue }
            _ = condition.wait(until: Date(timeIntervalSinceNow: 0.02))
        }
    }

    private func release(_ bytes: Int) {
        condition.lock(); defer { condition.unlock() }
        precondition(bytes >= 0 && bytes <= reserved)
        reserved -= bytes
        condition.broadcast()
    }
}
