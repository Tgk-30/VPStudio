import Foundation

/// One representation may belong to a CDN capability with one active body.
/// Interactive requests take priority over queued speculative work; neither
/// waiting nor cancellation holds the gate's condition across network IO.
final class NativeMediaRequestGate: @unchecked Sendable {
    enum Failure: Error, Equatable { case timedOut }
    enum Priority: Sendable { case demand, lookahead }
    private struct Waiter { let id: UUID; let priority: @Sendable () -> Priority }
    struct Snapshot: Sendable {
        let active: Bool
        let waiting: Int
    }

    private let condition = NSCondition()
    private var active = false
    private var waiters: [Waiter] = []

    var snapshot: Snapshot {
        condition.lock(); defer { condition.unlock() }
        return Snapshot(active: active, waiting: waiters.count)
    }

    func withPermit<T>(priority: Priority = .demand, timeout: TimeInterval,
                       checkCancellation: () throws -> Void, _ operation: () throws -> T) throws -> T {
        try withPermit(priorityProvider: { priority }, timeout: timeout, checkCancellation: checkCancellation, operation)
    }

    /// A lookahead generation can become the player's current request while
    /// queued. Re-evaluate its token instead of freezing its old priority.
    func withPermit<T>(priorityProvider: @escaping @Sendable () -> Priority, timeout: TimeInterval,
                       checkCancellation: () throws -> Void, _ operation: () throws -> T) throws -> T {
        precondition(timeout.isFinite && timeout > 0 && timeout <= 30)
        let id = UUID(), deadline = ProcessInfo.processInfo.systemUptime + timeout
        condition.lock()
        waiters.append(Waiter(id: id, priority: priorityProvider))
        do {
            while true {
                try checkCancellation()
                let first = waiters.first(where: { $0.priority() == .demand }) ?? waiters.first
                if !active, first?.id == id {
                    waiters.removeAll { $0.id == id }; active = true
                    break
                }
                guard ProcessInfo.processInfo.systemUptime < deadline else { throw Failure.timedOut }
                _ = condition.wait(until: Date(timeIntervalSinceNow: 0.02))
            }
        } catch {
            waiters.removeAll { $0.id == id }
            condition.broadcast(); condition.unlock()
            throw error
        }
        condition.unlock()
        defer {
            condition.lock(); active = false
            condition.broadcast(); condition.unlock()
        }
        try checkCancellation()
        return try operation()
    }
}
