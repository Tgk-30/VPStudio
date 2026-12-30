import Foundation
import os

/// New secrets together with the rows that point to them. Until `commit()` every earlier value can come back, also
/// after a relaunch: a replaced one through the store's own undo item, a first one through a removal note that is
/// written before the secret and only counts while no row uses it.
actor SecretChange: SecretStore {
    private let database: DatabaseManager
    private let store: any SecretStore
    private let id = UUID()
    /// Waits for `commit()`.
    private var replaced: [(key: String, old: String?)] = []
    /// Accepted by the store, while a later one of the same change may still fail.
    private var accepted: [(key: String, old: String?)] = []
    private var added: [String] = []
    /// What this change has set. Only the change itself reads it before `commit()`.
    private var own: [String: String] = [:]

    init(database: DatabaseManager, store: any SecretStore) {
        self.database = database
        self.store = store
    }

    func setSecret(_ secret: String, for key: String) async throws {
        if added.contains(key) {
            try await store.setSecret(secret, for: key)
        } else if await isInUse(key) {
            // Also when the item is missing: the row would give the new value to a reader at once.
            let old = try await store.getSecret(for: key)
            if !replaced.contains(where: { $0.key == key }) { replaced.append((key: key, old: old)) }
            try await store.stageSecret(secret, for: key, change: id)
        } else {
            // A value that no row uses is not the valid one: the row may still hold the key as text, or point to an
            // older name. It must not come back in place of what the row holds.
            database.secretsBeingAdded.withLock { _ = $0.insert(key) }
            added.append(key)
            try await database.addPendingRemoval(secret: key)
            try await store.setSecret(secret, for: key)
        }
        own[key] = secret
    }

    /// A row that can't be read may use it: then the earlier value is kept as the way back.
    private func isInUse(_ key: String) async -> Bool { (try? await database.usesSecret(key)) ?? true }

    func getSecret(for key: String) async throws -> String? {
        if let value = own[key] { return value }
        return try await store.getSecret(for: key)
    }
    func deleteSecret(for key: String) async throws { try await store.deleteSecret(for: key) }
    func deleteAllSecrets() async throws { try await store.deleteAllSecrets() }

    /// Once the rows are saved.
    func commit() async throws {
        while let change = replaced.first {
            try await store.commitSecret(for: change.key, change: id)
            accepted.append(replaced.removeFirst())
        }
        accepted = []
        // A note that stays is harmless: a row uses the secret.
        for key in added { try? await database.clearPendingRemoval(secret: key) }
        release()
    }

    /// Tries everything, then throws if an earlier value is not back.
    func undo() async throws {
        var failure: (any Error)?
        for change in accepted {
            do {
                // Changed again since: that one is valid.
                guard try await store.getSecret(for: change.key) == own[change.key] else { continue }
                if let old = change.old { try await store.setSecret(old, for: change.key) }
                else { try await store.deleteSecret(for: change.key) }
            } catch { failure = error }
        }
        accepted = []
        for change in replaced {
            do { try await store.undoSecret(change.old, for: change.key, change: id) } catch { failure = error }
        }
        replaced = []
        own = [:]
        for key in added {
            do {
                try await store.deleteSecret(for: key)
                try? await database.clearPendingRemoval(secret: key)
            } catch { failure = error }
        }
        release()
        if let failure { throw failure }
    }

    private func release() {
        let keys = added
        added = []
        database.secretsBeingAdded.withLock { $0.subtract(keys) }
    }
}
