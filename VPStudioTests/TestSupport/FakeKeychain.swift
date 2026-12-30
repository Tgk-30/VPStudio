import Foundation
import Security
@testable import VPStudio

/// A keychain in memory that can be locked, lose what it accepts, or keep single items. Two stores with the same
/// one see the same items, as two launches of the app do.
final class FakeKeychain: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: [String: Data]] = [:]
    private var refusal: OSStatus?
    private var losesWrites = false
    private var undeletable: [String: OSStatus] = [:]

    /// Every call answers with this status until it is nil again.
    func refuse(_ status: OSStatus?) { lock.withLock { refusal = status } }
    func loseWrites(_ loses: Bool) { lock.withLock { losesWrites = loses } }
    func keep(_ account: String, status: OSStatus?) { lock.withLock { undeletable[account] = status } }
    func put(_ value: String, account: String, service: String) {
        lock.withLock { items[service, default: [:]][account] = Data(value.utf8) }
    }
    func values(service: String) -> [String: String] {
        lock.withLock { (items[service] ?? [:]).mapValues { String(decoding: $0, as: UTF8.self) } }
    }

    var calls: SecretKeychain {
        SecretKeychain(
            add: { self.add($0) },
            update: { self.update($0, $1) },
            copy: { self.copy($0) },
            delete: { self.delete($0) }
        )
    }

    private struct Query {
        let service: String, account: String?, data: Data?, all: Bool
        init(_ query: CFDictionary) {
            let fields = query as NSDictionary
            service = fields[kSecAttrService as String] as? String ?? ""
            account = fields[kSecAttrAccount as String] as? String
            data = fields[kSecValueData as String] as? Data
            all = (fields[kSecMatchLimit as String] as? String) == (kSecMatchLimitAll as String)
        }
    }

    private func add(_ raw: CFDictionary) -> OSStatus {
        let query = Query(raw)
        return lock.withLock { () -> OSStatus in
            if let refusal { return refusal }
            guard let account = query.account else { return errSecParam }
            guard items[query.service]?[account] == nil else { return errSecDuplicateItem }
            if !losesWrites { items[query.service, default: [:]][account] = query.data }
            return errSecSuccess
        }
    }

    private func update(_ raw: CFDictionary, _ change: CFDictionary) -> OSStatus {
        let query = Query(raw), data = Query(change).data
        return lock.withLock { () -> OSStatus in
            if let refusal { return refusal }
            guard let account = query.account, items[query.service]?[account] != nil else { return errSecItemNotFound }
            if !losesWrites { items[query.service]?[account] = data }
            return errSecSuccess
        }
    }

    private func copy(_ raw: CFDictionary) -> (status: OSStatus, result: CFTypeRef?) {
        let query = Query(raw)
        return lock.withLock { () -> (status: OSStatus, result: CFTypeRef?) in
            if let refusal { return (refusal, nil) }
            if query.all {
                let found = (items[query.service] ?? [:]).keys.sorted().map { [kSecAttrAccount as String: $0] }
                if found.isEmpty { return (errSecItemNotFound, nil) }
                return (errSecSuccess, found as CFArray)
            }
            guard let account = query.account, let data = items[query.service]?[account] else {
                return (errSecItemNotFound, nil)
            }
            return (errSecSuccess, data as CFData)
        }
    }

    private func delete(_ raw: CFDictionary) -> OSStatus {
        let query = Query(raw)
        return lock.withLock { () -> OSStatus in
            if let refusal { return refusal }
            guard let account = query.account, items[query.service]?[account] != nil else { return errSecItemNotFound }
            if let status = undeletable[account] { return status }
            items[query.service]?[account] = nil
            return errSecSuccess
        }
    }
}
