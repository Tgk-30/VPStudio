import CryptoKit
import Foundation
import Security

protocol SecretStore: Sendable {
    func setSecret(_ secret: String, for key: String) async throws
    func getSecret(for key: String) async throws -> String?
    func deleteSecret(for key: String) async throws
    func deleteAllSecrets() async throws

    /// Like `setSecret`, but the earlier value stays the one that `getSecret` answers, and can come back also after a
    /// relaunch, until the same change commits it. A later change of the key takes the place of one that is not accepted.
    func stageSecret(_ secret: String, for key: String, change: UUID) async throws
    func commitSecret(for key: String, change: UUID) async throws
    /// Puts `old` back, unless a later change has taken over the key.
    func undoSecret(_ old: String?, for key: String, change: UUID) async throws
    /// Puts back what an interrupted change left, and says how many keys still wait for that.
    func finishInterruptedChanges() async throws -> Int
}

/// A store without a second copy: a staged value is simply set, and the caller restores.
extension SecretStore {
    func stageSecret(_ secret: String, for key: String, change: UUID) async throws { try await setSecret(secret, for: key) }
    func commitSecret(for key: String, change: UUID) async throws {}
    func undoSecret(_ old: String?, for key: String, change: UUID) async throws {
        if let old { try await setSecret(old, for: key) } else { try await deleteSecret(for: key) }
    }
    func finishInterruptedChanges() async throws -> Int { 0 }
}

enum SecretStoreError: LocalizedError, Equatable {
    case unexpectedStatus(OSStatus, operation: String)
    case invalidSecretData
    /// The keychain accepted the value, but it could not be read back.
    case notStored
    /// A change failed and the earlier value could not be put back yet. It is still the one that is read.
    case restorePending
    /// Another change or a deletion of the same key came before this one was accepted.
    case superseded
    case incompleteDeletion(remaining: Int)

    /// The keychain did not do its work. Not the same as an item that is missing or damaged.
    var isStorageFailure: Bool { self != .invalidSecretData && self != .superseded }

    /// What a page shows for such a failure, whatever the operation and status were.
    static let storageFailureMessage = "VPStudio can’t use this device’s secure storage right now. Unlock Apple Vision Pro, then try again."

    static let restorePendingMessage = "The change wasn’t saved, and the earlier value couldn’t be put back yet. VPStudio still uses the earlier one and tries again each time it opens."

    var errorDescription: String? {
        switch self {
        case .restorePending:
            return Self.restorePendingMessage
        case .superseded:
            return "The change wasn’t saved because the same entry was changed again."
        case .unexpectedStatus(let status, let operation):
            return "Keychain \(operation) failed with status \(status)"
        case .invalidSecretData:
            return "Stored secret data is invalid"
        case .notStored:
            return "The keychain did not keep the value"
        case .incompleteDeletion(let remaining):
            return "\(remaining) saved credentials could not be deleted"
        }
    }

    var recoverySuggestion: String? {
        switch self {
        case .unexpectedStatus(let status, let operation):
            if status == errSecAuthFailed {
                return "authentication failed during \(operation). Check biometric settings or keychain access."
            }
            return "Keychain \(operation) failed. Check keychain access permissions and try again."
        case .invalidSecretData:
            return "Reset the stored credential and re-enter it."
        case .notStored, .restorePending, .superseded, .incompleteDeletion:
            return "Try again."
        }
    }
}

/// The Security calls the store makes, so that a test can stand in for a keychain that refuses.
struct SecretKeychain: Sendable {
    var add: @Sendable (CFDictionary) -> OSStatus
    var update: @Sendable (CFDictionary, CFDictionary) -> OSStatus
    var copy: @Sendable (CFDictionary) -> (status: OSStatus, result: CFTypeRef?)
    var delete: @Sendable (CFDictionary) -> OSStatus

    static let system = SecretKeychain(
        add: { SecItemAdd($0, nil) },
        update: { SecItemUpdate($0, $1) },
        copy: { query in
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query, &result)
            return (status, result)
        },
        delete: { SecItemDelete($0) }
    )
}

actor KeychainSecretStore: SecretStore {
    private let serviceName: String
    private let keychain: SecretKeychain

    /// The way back, kept as an item of its own from before a value is replaced until the change is accepted.
    /// While it exists the earlier value is the valid one, whatever the item itself holds. Deleting it is the
    /// one step that makes the new value valid.
    private struct Undo: Codable {
        /// nil: there was no value.
        let old: String?
        /// Recognizes the value of the change. Any other one was saved since, by a build without this item.
        let newDigest: String
    }
    private static let undoPrefix = "vpstudio.undo."
    /// Changes of this launch that wait for `commitSecret`, with the value that is valid until then. The item itself
    /// already holds the new one, so nobody may read it.
    private var staged: [String: (change: UUID, old: String?)] = [:]
    /// Keys known to have no undo item, so that a read asks for it once per launch.
    private var settled: Set<String> = []

    /// Nothing is asked of the keychain here, and there is no second store to fall back to. A keychain that is
    /// locked, busy or missing makes the one operation fail, and the next one asks again. (Until candidate 100 a
    /// failed start probe put every credential of the session in memory and reported it as saved.)
    init(serviceName: String = "com.vpstudio.credentials", keychain: SecretKeychain = .system) {
        self.serviceName = serviceName
        self.keychain = keychain
    }

    /// Returns only when the value can be read back. When it throws, the earlier value is still the valid one:
    /// it is back in place, or `restorePending` says that this is still to be done.
    func setSecret(_ secret: String, for key: String) async throws {
        try set(secret, for: key)
    }

    private func set(_ secret: String, for key: String) throws {
        let change = UUID()
        try stage(secret, for: key, change: change)
        do { try commit(key, change: change) } catch { throw undone(key, after: error) }
    }

    func stageSecret(_ secret: String, for key: String, change: UUID) async throws { try stage(secret, for: key, change: change) }

    func commitSecret(for key: String, change: UUID) async throws { try commit(key, change: change) }

    func undoSecret(_ old: String?, for key: String, change: UUID) async throws {
        guard let mine = staged[key] else { return try settle(key) }
        guard mine.change == change else { return }
        try settle(key)
        // A refused acceptance can have removed the undo item all the same.
        guard try readableSecret(for: key) != old else { return }
        if let old { try set(old, for: key) } else { try deleteItem(key) }
    }

    private func stage(_ secret: String, for key: String, change: UUID) throws {
        try settle(key)
        let old = try readableSecret(for: key)
        // The same value again needs no way back, but it is a change all the same.
        guard old != secret else {
            try put(secret, for: key)
            staged[key] = (change, old)
            return
        }

        settled.remove(key)
        do {
            let undo = Undo(old: old, newDigest: Self.digest(secret))
            try put(String(decoding: JSONEncoder().encode(undo), as: UTF8.self), for: Self.undoPrefix + key)
        } catch {
            // The value itself is untouched, so an undo item that stays changes nothing.
            try? deleteItem(Self.undoPrefix + key)
            throw error
        }
        staged[key] = (change, old)
        do { try put(secret, for: key) } catch { throw undone(key, after: error) }
    }

    private func commit(_ key: String, change: UUID) throws {
        guard staged[key]?.change == change else { throw SecretStoreError.superseded }
        // Settled: the same value again, without an undo item.
        if !settled.contains(key) { try deleteUndo(key) }
        staged[key] = nil
        settled.insert(key)
    }

    private func deleteUndo(_ key: String) throws {
        do {
            try deleteItem(Self.undoPrefix + key)
        } catch {
            // Refused, but gone all the same: then the change is accepted.
            guard try readSecret(for: Self.undoPrefix + key) == nil else { throw error }
        }
    }

    private func undone(_ key: String, after error: any Error) -> any Error {
        do { try settle(key) } catch { return SecretStoreError.restorePending }
        return error
    }

    /// Makes the earlier value of an unfinished change the stored one again. One attempt; the undo item stays until
    /// it has worked.
    private func settle(_ key: String) throws {
        staged[key] = nil
        guard !settled.contains(key) else { return }
        if let undo = try undo(for: key) {
            do {
                let isUnfinished: Bool
                do {
                    let now = try readSecret(for: key)
                    isUnfinished = now != undo.old && now.map(Self.digest) == undo.newDigest
                } catch SecretStoreError.invalidSecretData {
                    isUnfinished = true
                }
                if isUnfinished {
                    if let old = undo.old {
                        try put(old, for: key)
                    } else {
                        try deleteItem(key)
                        guard try readSecret(for: key) == nil else { throw SecretStoreError.notStored }
                    }
                }
                try deleteItem(Self.undoPrefix + key)
            } catch {
                throw SecretStoreError.restorePending
            }
        }
        settled.insert(key)
    }

    /// An item that holds no text is no value to go back to, and must not stop a new one.
    private func readableSecret(for key: String) throws -> String? {
        do { return try readSecret(for: key) } catch SecretStoreError.invalidSecretData { return nil }
    }

    private func undo(for key: String) throws -> Undo? {
        guard let stored = try readSecret(for: Self.undoPrefix + key) else { return nil }
        // A value is only replaced once its undo item was read back, so an unreadable one belongs to no change.
        return try? JSONDecoder().decode(Undo.self, from: Data(stored.utf8))
    }

    private static func digest(_ secret: String) -> String {
        SHA256.hash(data: Data(secret.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func finishInterruptedChanges() async throws -> Int {
        var waiting = 0
        for account in try accounts().compactMap({ $0 }) where account.hasPrefix(Self.undoPrefix) {
            let key = String(account.dropFirst(Self.undoPrefix.count))
            guard staged[key] == nil else { continue }
            settled.remove(key)
            do { try settle(key) } catch { waiting += 1 }
        }
        return waiting
    }

    /// Writes one item and reads it back.
    private func put(_ secret: String, for key: String) throws {
        let encoded = Data(secret.utf8)
        let query = lookupQuery(for: key)
        let update: [String: Any] = [
            kSecValueData as String: encoded,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]

        let updateStatus = keychain.update(query as CFDictionary, update as CFDictionary)
        if updateStatus == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            addQuery[kSecValueData as String] = encoded
            let addStatus = keychain.add(addQuery as CFDictionary)
            guard addStatus == errSecSuccess else {
                throw SecretStoreError.unexpectedStatus(addStatus, operation: "add")
            }
        } else if updateStatus != errSecSuccess {
            throw SecretStoreError.unexpectedStatus(updateStatus, operation: "update")
        }
        guard try readSecret(for: key) == secret else { throw SecretStoreError.notStored }
    }

    func getSecret(for key: String) async throws -> String? {
        if let change = staged[key] { return change.old }
        if !settled.contains(key) {
            do { try settle(key) } catch SecretStoreError.restorePending {
                // Not back in place yet, but known.
                if let undo = try undo(for: key) { return undo.old }
            }
        }
        return try readSecret(for: key)
    }

    private func readSecret(for key: String) throws -> String? {
        var query = lookupQuery(for: key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        let (status, result) = keychain.copy(query as CFDictionary)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else {
            throw SecretStoreError.unexpectedStatus(status, operation: "read")
        }
        guard let data = result as? Data, let secret = String(data: data, encoding: .utf8) else {
            throw SecretStoreError.invalidSecretData
        }
        return secret
    }

    func deleteSecret(for key: String) async throws {
        // An undo item left behind would bring the value back.
        try settle(key)
        try deleteItem(key)
    }

    private func deleteItem(_ key: String) throws {
        let status = keychain.delete(lookupQuery(for: key) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SecretStoreError.unexpectedStatus(status, operation: "delete")
        }
    }

    /// Tries every item and then says how many are still there, whatever the reason. The caller keeps its
    /// retry marker for them.
    func deleteAllSecrets() async throws {
        var remaining = 0
        let all = try accounts()
        // The undo items first: one that outlived its value would bring it back.
        for account in all.filter({ $0?.hasPrefix(Self.undoPrefix) == true }) + all.filter({ $0?.hasPrefix(Self.undoPrefix) != true }) {
            guard let account else {
                remaining += 1
                continue
            }
            do { try deleteItem(account) } catch { remaining += 1 }
        }
        staged = [:]
        settled = []
        guard remaining == 0 else { throw SecretStoreError.incompleteDeletion(remaining: remaining) }
    }

    /// The names of all items of this service; nil for one without a name.
    private func accounts() throws -> [String?] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecMatchLimit as String: kSecMatchLimitAll,
            kSecReturnAttributes as String: true,
        ]

        let (status, result) = keychain.copy(query as CFDictionary)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else {
            throw SecretStoreError.unexpectedStatus(status, operation: "list")
        }
        let items: [[String: Any]]
        if let itemArray = result as? [[String: Any]] {
            items = itemArray
        } else if let singleItem = result as? [String: Any] {
            items = [singleItem]
        } else {
            throw SecretStoreError.invalidSecretData
        }
        return items.map { $0[kSecAttrAccount as String] as? String }
    }

    private func lookupQuery(for key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: key,
        ]
    }
}

enum SecretReference {
    static let keychainPrefix = "keychain:"

    nonisolated static func encode(key: String) -> String {
        "\(keychainPrefix)\(key)"
    }

    nonisolated static func decode(_ storedValue: String) -> String? {
        guard storedValue.hasPrefix(keychainPrefix) else { return nil }
        return String(storedValue.dropFirst(keychainPrefix.count))
    }
}

enum SecretKey {
    nonisolated static func setting(_ key: String) -> String {
        "settings.\(key)"
    }

    nonisolated static func debridToken(service: DebridServiceType, configId: String? = nil) -> String {
        if let configId {
            return "debrid.\(service.rawValue).\(configId)"
        }
        return "debrid.\(service.rawValue)"
    }
}
