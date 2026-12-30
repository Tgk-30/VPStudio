import Foundation

/// Generic watch-history notifications don't identify which bookmark changed.
/// Keep an explicit Resume alive and verify its own checkpoint at commit.
@MainActor
final class ResumeHistoryCommitFence {
    enum Failure: Error { case changing }

    private var revision: UInt64 = 0
    private var confirmedRevision: UInt64?

    var isConfirmed: Bool { confirmedRevision == revision }
    var hasUnconfirmedChanges: Bool { revision != 0 && !isConfirmed }

    func recordHistoryChange() { revision &+= 1 }

    func requireConfirmationForHandoff() throws {
        guard isConfirmed else { throw ContinueWatchingResumeError.checkpointUnconfirmed }
    }

    func readForCommit<Value: Sendable>(_ read: @MainActor () async throws -> Value) async throws -> Value {
        confirmedRevision = nil
        // Retry only SQLite validation, never the source resolution. A burst
        // of updates must not trap Resume in a perpetual opening state.
        for _ in 0..<3 {
            try Task.checkCancellation()
            let readingRevision = revision
            let value = try await read()
            try Task.checkCancellation()
            guard readingRevision == revision else { continue }
            confirmedRevision = readingRevision
            return value
        }
        throw Failure.changing
    }
}
