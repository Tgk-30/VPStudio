import Foundation

/// Watchlist and Favourites state for posters, read together.
///
/// Every poster asks when it comes on screen, and a row or a page of them
/// arrives in the same main-actor turn. Each used to make its own snapshot
/// read: one hop to the database actor, one reader and one resume on the main
/// actor per poster. Here the posters that ask in the same turn share one
/// snapshot read, and all of them are answered together, so the grid is
/// invalidated once. The statements per poster are unchanged (the same alias
/// lookup and the same membership query), and so is what each poster is told.
@MainActor
final class PosterMembershipReads {
    typealias Membership = [UserLibraryEntry.ListType: Bool]
    private typealias Answer = Result<Membership, any Error>

    static let shared = PosterMembershipReads()

    private struct Batch {
        let database: DatabaseManager
        var waiting: [String: [CheckedContinuation<Answer, Never>]] = [:]
    }

    private var batches: [ObjectIdentifier: Batch] = [:]
    /// Snapshot reads made so far (tests).
    private(set) var readCount = 0

    func membership(for mediaID: String, in database: DatabaseManager) async throws -> Membership {
        let answer: Answer = await withCheckedContinuation { continuation in
            let key = ObjectIdentifier(database)
            if batches[key] == nil {
                batches[key] = Batch(database: database)
                Task { @MainActor in
                    // Posters that appear together have already queued their
                    // tasks; one more turn lets the stragglers ask too.
                    await Task.yield()
                    await self.read(key)
                }
            }
            batches[key]?.waiting[mediaID, default: []].append(continuation)
        }
        return try answer.get()
    }

    private func read(_ key: ObjectIdentifier) async {
        // Whoever asks from here on starts the next read.
        guard let batch = batches.removeValue(forKey: key) else { return }
        let ids = Array(batch.waiting.keys)
        readCount += 1
        var answers: [String: Answer]
        do {
            answers = try await batch.database.readSnapshot { db in
                var found: [String: Answer] = [:]
                // One title that cannot be read must not cost the others their menus.
                for id in ids { found[id] = Result { try DatabaseManager.posterMembership(in: db, mediaID: id) } }
                return found
            }
        } catch {
            answers = [:]
            for id in ids { answers[id] = .failure(error) }
        }
        for (id, continuations) in batch.waiting {
            let answer = answers[id] ?? .failure(CancellationError())
            for continuation in continuations { continuation.resume(returning: answer) }
        }
    }
}
