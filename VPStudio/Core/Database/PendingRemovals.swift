import Foundation
import GRDB
import os

/// A change failed and the earlier state could not be put back either. Never shown as the plain first error.
struct IncompleteRollbackError: LocalizedError {
    var message = "The change wasn’t saved, and the earlier value couldn’t be put back. Check this entry and save it again."
    /// The keychain refused, in the change or in putting it back. The launch then says so instead of opening setup.
    var isStorageFailure = false
    var errorDescription: String? { message }
}

/// The steps that put an earlier state back. Every step is tried; `error(after:)` says whether they all worked.
struct Rollback: Sendable {
    private var failed = false
    private var storageFailed = false
    private var restorePending = false

    mutating func step(_ work: @Sendable () async throws -> Void) async {
        do { try await work() } catch {
            failed = true
            if Self.isStorageFailure(error) { storageFailed = true }
            if error as? SecretStoreError == .restorePending { restorePending = true }
        }
    }

    func error(after cause: any Error) -> any Error {
        guard failed else { return cause }
        var error = IncompleteRollbackError(isStorageFailure: storageFailed || Self.isStorageFailure(cause))
        if restorePending || cause as? SecretStoreError == .restorePending { error.message = SecretStoreError.restorePendingMessage }
        return error
    }

    private static func isStorageFailure(_ error: any Error) -> Bool {
        (error as? SecretStoreError)?.isStorageFailure == true
    }
}

/// What is to be deleted although its owner's row is gone, or is going. The note is written with that row's change,
/// so a refused deletion, or the end of the app in between, is made up for later. A note holds a keychain key or a
/// file name of this app, never a value.
enum PendingRemovals {
    static let secretPrefix = "pending_removal.secret."
    static let filePrefix = "pending_removal.file."

    static func add(secret key: String, in db: Database) throws { try add(secretPrefix + key, value: "1", in: db) }

    fileprivate static func add(_ key: String, value: String, in db: Database) throws {
        try db.execute(sql: "INSERT OR REPLACE INTO app_settings (key, value) VALUES (?, ?)", arguments: [key, value])
    }
}

extension DatabaseManager {
    func addPendingRemoval(secret key: String) async throws {
        try await writeInTransaction { db in try PendingRemovals.add(secret: key, in: db) }
    }

    /// `owner` is the download whose file was set aside. While its row exists the file is put back, not deleted.
    func addPendingRemoval(file name: String, owner: String) async throws {
        try await writeInTransaction { db in try PendingRemovals.add(PendingRemovals.filePrefix + name, value: owner, in: db) }
    }

    func clearPendingRemoval(secret key: String) async throws {
        try await setSetting(key: PendingRemovals.secretPrefix + key, value: nil)
    }

    func clearPendingRemoval(file name: String) async throws {
        try await setSetting(key: PendingRemovals.filePrefix + name, value: nil)
    }

    func hasPendingRemoval(secret key: String) async throws -> Bool {
        try await getSetting(key: PendingRemovals.secretPrefix + key) != nil
    }

    func pendingSecretRemovals() async throws -> [String] {
        let being = secretsBeingAdded.withLock { $0 }
        return try await pendingRemovals(PendingRemovals.secretPrefix).map { $0.name }.filter { !being.contains($0) }
    }

    /// A row that names the secret uses it, whatever a note says. A setting names only the secret of its own key, so
    /// no other setting is read: one that can't be read must not stop this one.
    func usesSecret(_ key: String) async throws -> Bool {
        let reference = SecretReference.encode(key: key), prefix = SecretKey.setting("")
        let ownRow = key.hasPrefix(prefix) ? String(key.dropFirst(prefix.count)) : nil
        return try await readSnapshot { db in
            try Bool.fetchOne(db, sql: """
                SELECT EXISTS (SELECT 1 FROM app_settings WHERE key = ? AND value = ?)
                    OR EXISTS (SELECT 1 FROM debrid_configs WHERE apiTokenRef = ?)
                    OR EXISTS (SELECT 1 FROM indexer_configs WHERE apiKey = ?)
                """, arguments: [ownRow, reference, reference, reference]) ?? false
        }
    }

    func pendingFileRemovals() async throws -> [(name: String, value: String)] {
        try await pendingRemovals(PendingRemovals.filePrefix)
    }

    private func pendingRemovals(_ prefix: String) async throws -> [(name: String, value: String)] {
        try await readSnapshot { db in
            try Row.fetchAll(db, sql: "SELECT key, value FROM app_settings WHERE substr(key, 1, ?) = ? ORDER BY key",
                             arguments: [prefix.count, prefix]).map { row -> (name: String, value: String) in
                let key: String = row["key"]
                let value: String = row["value"]
                return (name: String(key.dropFirst(prefix.count)), value: value)
            }
        }
    }

    /// The row and the note for its secret in one transaction.
    func deleteDownloadTask(id: String, leavingSecret key: String?) async throws {
        try await writeInTransaction { db in
            if let key { try PendingRemovals.add(secret: key, in: db) }
            _ = try DownloadTask.deleteOne(db, key: id)
        }
    }

    /// Deletes a secret whose note is written. True when it is gone; otherwise the note stays.
    @discardableResult
    func finishRemoval(ofSecret key: String, from secrets: any SecretStore) async -> Bool {
        do {
            try await secrets.deleteSecret(for: key)
            try await clearPendingRemoval(secret: key)
            return true
        } catch {
            return false
        }
    }

    /// Tries every noted secret again and says how many are left.
    func retrySecretRemovals(from secrets: any SecretStore) async throws -> Int {
        var left = 0
        for key in try await pendingSecretRemovals() {
            // Its owner may have saved a new value since the list was read.
            guard try await hasPendingRemoval(secret: key), !secretsBeingAdded.withLock({ $0.contains(key) }) else { continue }
            guard let isUsed = try? await usesSecret(key) else {
                // Not known: it stays, with its note, and does not hold up the others.
                left += 1
                continue
            }
            if isUsed {
                try? await clearPendingRemoval(secret: key)
                continue
            }
            if await !finishRemoval(ofSecret: key, from: secrets) { left += 1 }
        }
        return left
    }
}
