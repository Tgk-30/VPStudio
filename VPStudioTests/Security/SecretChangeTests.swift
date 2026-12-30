import Foundation
import os
import Security
import Testing
@testable import VPStudio

/// Blocker 2 of the review of candidate 101: a change that failed, or whose end is unknown, leaves the earlier
/// reference and value, also for the next launch. The app's own settings and accounts on its own keychain store;
/// only the keychain calls are a stand-in. Synthetic values.
@Suite("Secret change", .serialized)
struct SecretChangeTests {
    private static let setting = SettingsKeys.tmdbApiKey
    private static let item = SecretKey.setting(setting)
    private static let service = "secret-change-test"

    /// The keychain of one device. A new store on it is a new launch.
    private final class Keychain: Sendable {
        enum Call: Sendable { case add, update, copy, delete }
        enum Answer: Sendable { case normal, refused, doneButRefused }
        struct Step: Sendable { let number: Int; let call: Call; let account: String?; let changed: Set<String> }
        private struct State {
            var number = 0
            /// Accounts whose item was added or updated since the rule was set.
            var changed: Set<String> = []
            var rule: (@Sendable (Step) -> Answer)?
        }
        let items = FakeKeychain()
        private let state = OSAllocatedUnfairLock(initialState: State())

        func answer(_ rule: (@Sendable (Step) -> Answer)?) { state.withLock { $0 = State(rule: rule) } }
        var steps: Int { state.withLock { $0.number } }
        var kept: [String: String] { items.values(service: SecretChangeTests.service) }
        func put(_ value: String, _ account: String) { items.put(value, account: account, service: SecretChangeTests.service) }

        private func run(_ call: Call, _ query: CFDictionary, _ work: () -> OSStatus) -> OSStatus {
            let account = (query as NSDictionary)[kSecAttrAccount as String] as? String
            let answer = state.withLock { state -> Answer in
                state.number += 1
                return state.rule?(Step(number: state.number, call: call, account: account, changed: state.changed)) ?? .normal
            }
            if answer == .refused { return errSecInteractionNotAllowed }
            let status = work()
            if status == errSecSuccess, call == .add || call == .update, let account { state.withLock { _ = $0.changed.insert(account) } }
            return answer == .doneButRefused ? errSecInteractionNotAllowed : status
        }

        func launch() -> KeychainSecretStore {
            let calls = items.calls
            return KeychainSecretStore(serviceName: SecretChangeTests.service, keychain: SecretKeychain(
                add: { query in self.run(.add, query) { calls.add(query) } },
                update: { query, change in self.run(.update, query) { calls.update(query, change) } },
                copy: { query in
                    var found: CFTypeRef?
                    let status = self.run(.copy, query) {
                        let answer = calls.copy(query)
                        found = answer.result
                        return answer.status
                    }
                    return (status, status == errSecSuccess ? found : nil)
                },
                delete: { query in self.run(.delete, query) { calls.delete(query) } }))
        }
    }

    /// Saved as an earlier launch, or build 99, saved it.
    private func device(_ old: String?) async throws -> (DatabaseManager, Keychain) {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString), keychain = Keychain()
        try await database.migrate()
        if let old {
            keychain.put(old, Self.item)
            try await database.setSetting(key: Self.setting, value: SecretReference.encode(key: Self.item))
        }
        return (database, keychain)
    }

    private func settings(_ database: DatabaseManager, _ keychain: Keychain) -> SettingsManager {
        SettingsManager(database: database, secretStore: keychain.launch())
    }

    private func failure(_ work: () async throws -> Void) async -> (any Error)? {
        do { try await work(); return nil } catch { return error }
    }

    @MainActor
    private func launch(_ database: DatabaseManager, _ keychain: Keychain) -> AppState {
        IsolatedAppState.make(database: database, secretStore: keychain.launch())
    }

    /// The new value goes in; only the reading that checks it is refused.
    @Test func anUpdateWhoseCheckFailsLeavesTheEarlierKey() async throws {
        let (database, keychain) = try await device("old")
        let refusedOnce = OSAllocatedUnfairLock(initialState: false)
        keychain.answer { step in
            guard step.call == .copy, step.account == Self.item, step.changed.contains(Self.item) else { return .normal }
            return refusedOnce.withLock { done in defer { done = true }; return done ? .normal : .refused }
        }
        let error = await failure { try await settings(database, keychain).setString(key: Self.setting, value: "new") }
        #expect(error is SecretStoreError)
        #expect(refusedOnce.withLock { $0 }, "the case itself did not happen")
        keychain.answer(nil)
        #expect(try await settings(database, keychain).getString(key: Self.setting) == "old")
        #expect(try await database.getSetting(key: Self.setting) == SecretReference.encode(key: Self.item))
        #expect(keychain.kept == [Self.item: "old"])
    }

    /// From the check on the keychain refuses everything. The next launch can read but not write, the one after both.
    @MainActor
    @Test func aRestoreThatFailsIsSaidAndMadeUpForLater() async throws {
        let (database, keychain) = try await device("old")
        keychain.answer { $0.changed.contains(Self.item) ? .refused : .normal }
        let failed = await failure { try await settings(database, keychain).setString(key: Self.setting, value: "new") }
        let error = try #require(failed)
        #expect(IndexerLogSanitizer.displayMessage(for: error).contains("couldn’t be put back"), "\(error)")

        keychain.answer { $0.call == .copy ? .normal : .refused }
        #expect(try await settings(database, keychain).getString(key: Self.setting) == "old")
        let state = launch(database, keychain)
        await state.retryPendingRemovals()
        #expect(state.resetCleanupWarning != nil, "nothing says that the change is not undone")
        #expect(try await state.settingsManager.getString(key: Self.setting) == "old")

        keychain.answer(nil)
        await state.retryPendingRemovals()
        #expect(state.resetCleanupWarning == nil)
        #expect(keychain.kept == [Self.item: "old"])
        #expect(try await settings(database, keychain).getString(key: Self.setting) == "old")
    }

    @MainActor
    @Test(arguments: [false, true])
    func aFirstKeyThatFailsLeavesNothingBehind(refusesForGood: Bool) async throws {
        let (database, keychain) = try await device(nil)
        let refusedOnce = OSAllocatedUnfairLock(initialState: false)
        keychain.answer { step in
            guard step.changed.contains(Self.item) else { return .normal }
            return refusedOnce.withLock { done in defer { done = true }; return done && !refusesForGood ? .normal : .refused }
        }
        let error = await failure { try await settings(database, keychain).setString(key: Self.setting, value: "new") }
        #expect(error != nil)
        keychain.answer(nil)
        #expect(try await settings(database, keychain).getString(key: Self.setting) == nil)
        #expect(try await database.getSetting(key: Self.setting) == nil)
        if !refusesForGood { #expect(keychain.kept.isEmpty) }
        let state = launch(database, keychain)
        await state.retryPendingRemovals()
        #expect(keychain.kept.isEmpty)
        #expect(state.resetCleanupWarning == nil)
    }

    /// The secret is in, its row is refused, and so is the deletion.
    @MainActor
    @Test func aFirstKeyWithoutItsRowGoesOnTheNextLaunch() async throws {
        let (database, keychain) = try await device(nil)
        try await database.writeInTransaction { db in
            try db.execute(sql: "CREATE TRIGGER refuse_row BEFORE INSERT ON app_settings WHEN NEW.key = '\(Self.setting)' BEGIN SELECT RAISE(ABORT, 'synthetic'); END")
        }
        keychain.answer { $0.call == .delete && $0.account == Self.item ? .refused : .normal }
        let error = await failure { try await settings(database, keychain).setString(key: Self.setting, value: "new") }
        #expect(error is IncompleteRollbackError)
        let state = launch(database, keychain)
        await state.retryPendingRemovals()
        #expect(state.resetCleanupWarning != nil)
        keychain.answer(nil)
        await state.retryPendingRemovals()
        #expect(keychain.kept.isEmpty)
        #expect(state.resetCleanupWarning == nil)
    }

    /// The app ended after the row was saved and before the note was cleared.
    @Test func aNoteNeverDeletesASecretThatARowUses() async throws {
        let (database, keychain) = try await device("saved")
        try await database.addPendingRemoval(secret: Self.item)
        #expect(try await database.retrySecretRemovals(from: keychain.launch()) == 0)
        #expect(try await settings(database, keychain).getString(key: Self.setting) == "saved")
        #expect(try await database.pendingSecretRemovals().isEmpty)
    }

    /// Every keychain call of a save in turn: refused, done but reported as refused, and the app's last one.
    @MainActor
    @Test(arguments: ["old", nil] as [String?])
    func noSingleStepOfASaveCanLoseTheEarlierKey(old: String?) async throws {
        enum Fault: CaseIterable { case refusedOnce, doneButRefusedOnce, endsThere }
        for fault in Fault.allCases {
            for number in 1...60 {
                let (database, keychain) = try await device(old)
                keychain.answer { step in
                    switch fault {
                    case .refusedOnce: step.number == number ? .refused : .normal
                    case .doneButRefusedOnce: step.number == number ? .doneButRefused : .normal
                    case .endsThere: step.number >= number ? .refused : .normal
                    }
                }
                let error = await failure { try await settings(database, keychain).setString(key: Self.setting, value: "new") }
                let reached = keychain.steps >= number
                keychain.answer(nil)
                let expected = error == nil ? "new" : old
                let what: Comment = "\(fault) at call \(number), save \(error == nil ? "succeeded" : "failed")"
                #expect(try await settings(database, keychain).getString(key: Self.setting) == expected, what)
                let state = launch(database, keychain)
                await state.retryPendingRemovals()
                #expect(keychain.kept == (expected.map { [Self.item: $0] } ?? [:]), what)
                #expect(state.resetCleanupWarning == nil, what)
                if !reached { break }
            }
        }
    }

    /// The row still holds the valid key as text, and an older value lies in the keychain under its name. Reading the
    /// setting moves the key; wherever the app or the keychain stops, the key stays the one of the row.
    @MainActor
    @Test func aMoveOfAPlainKeyNeverBringsBackAnOlderOne() async throws {
        for endsThere in [false, true] {
            for number in 1...60 {
                let (database, keychain) = try await device(nil)
                keychain.put("older", Self.item)
                try await database.setSetting(key: Self.setting, value: "valid")
                keychain.answer { step in (endsThere ? step.number >= number : step.number == number) ? .refused : .normal }
                _ = try? await settings(database, keychain).getString(key: Self.setting)
                let reached = keychain.steps >= number
                keychain.answer(nil)
                let what: Comment = "stops at call \(number), for good: \(endsThere)"
                let state = launch(database, keychain)
                await state.retryPendingRemovals()
                #expect(try await state.settingsManager.getString(key: Self.setting) == "valid", what)
                #expect(try await settings(database, keychain).getString(key: Self.setting) == "valid", what)
                if !reached { break }
            }
        }
    }

    /// The account still points to the shared name; an older token lies under its own.
    @MainActor
    @Test func anAccountOnTheSharedNameNeverGetsAnOlderToken() async throws {
        for endsThere in [false, true] {
            for number in 1...60 {
                let (database, keychain) = try await device(nil)
                let shared = SecretKey.debridToken(service: .torBox)
                let account = DebridConfig(id: "account", serviceType: .torBox, apiTokenRef: SecretReference.encode(key: shared))
                keychain.put("valid", shared)
                keychain.put("older", account.secretKey)
                try await database.saveDebridConfig(account)
                keychain.answer { step in (endsThere ? step.number >= number : step.number == number) ? .refused : .normal }
                _ = try? await DebridManager(database: database, secretStore: keychain.launch()).persistConfigurations([account])
                let reached = keychain.steps >= number
                keychain.answer(nil)
                await launch(database, keychain).retryPendingRemovals()
                let what: Comment = "stops at call \(number), for good: \(endsThere)"
                let saved = try #require(try await database.fetchAllDebridConfigs().first, what)
                #expect(try await DebridManager(database: database, secretStore: keychain.launch()).token(for: saved) == "valid", what)
                if !reached { break }
            }
        }
    }

    /// The old value is back and its undo item is gone, but the deletion was reported as refused.
    @Test func aReadAfterAnUncertainRestoreStillFindsTheEarlierKey() async throws {
        let (database, keychain) = try await device("old")
        keychain.answer { $0.changed.contains(Self.item) ? .refused : .normal }
        _ = await failure { try await settings(database, keychain).setString(key: Self.setting, value: "new") }
        keychain.answer { $0.call == .delete ? .doneButRefused : .normal }
        let store = keychain.launch()
        #expect(try await store.getSecret(for: Self.item) == "old")
        #expect(try await store.getSecret(for: Self.item) == "old")
    }

    /// While the earlier key still waits to be put back, the item itself is damaged.
    @Test func aDamagedItemDoesNotCostTheEarlierKey() async throws {
        let (database, keychain) = try await device("old")
        keychain.answer { $0.changed.contains(Self.item) ? .refused : .normal }
        _ = await failure { try await settings(database, keychain).setString(key: Self.setting, value: "new") }
        keychain.answer(nil)
        let damage = keychain.items.calls.update([
            kSecClass: kSecClassGenericPassword, kSecAttrService: Self.service, kSecAttrAccount: Self.item,
        ] as CFDictionary, [kSecValueData: Data([0xFF, 0xFE])] as CFDictionary)
        try #require(damage == errSecSuccess)
        #expect(try await settings(database, keychain).getString(key: Self.setting) == "old")
        #expect(keychain.kept == [Self.item: "old"])
    }

    /// Neither another setting that can't be read nor the key's own row stops a new key.
    @Test(arguments: [SettingsKeys.omdbProviderPlan, SettingsKeys.tmdbApiKey], ["old", nil] as [String?])
    func aRowThatCannotBeReadDoesNotStopANewKey(unread: String, old: String?) async throws {
        let (database, keychain) = try await device(old)
        try await database.setSetting(key: SettingsKeys.omdbProviderPlan, value: "paid")
        try await database.writeInTransaction { try $0.execute(sql: UnreadableSetting.away(unread)) }
        try await settings(database, keychain).setString(key: Self.setting, value: "new")
        try await database.writeInTransaction { try $0.execute(sql: UnreadableSetting.back) }
        #expect(try await settings(database, keychain).getString(key: Self.setting) == "new")
        #expect(try await database.getSetting(key: SettingsKeys.omdbProviderPlan) == "paid")
    }

    /// A noted secret whose own row can't be read stays, is counted, and does not hold up the next one.
    @MainActor
    @Test func aCleanupThatCannotTellKeepsTheSecretAndGoesOn() async throws {
        let (database, keychain) = try await device("saved"), later = SecretKey.setting("zz_removed")
        keychain.put("removed", later)
        for key in [Self.item, later] { try await database.addPendingRemoval(secret: key) }
        try await database.writeInTransaction { try $0.execute(sql: UnreadableSetting.away(Self.setting)) }
        let state = launch(database, keychain)
        await state.retryPendingRemovals()
        #expect(keychain.kept == [Self.item: "saved"])
        #expect(state.resetCleanupWarning == AppState.pendingRemovalMessage)
        try await database.writeInTransaction { try $0.execute(sql: UnreadableSetting.back) }
        await state.retryPendingRemovals()
        #expect(keychain.kept == [Self.item: "saved"])
        #expect(state.resetCleanupWarning == nil)
    }

    /// The untouched case, and what build 99 reads: the same row and the same item, nothing else.
    @MainActor
    @Test(arguments: ["old", nil] as [String?])
    func anOrdinarySaveIsStoredAsBuild99Reads(old: String?) async throws {
        let (database, keychain) = try await device(old)
        try await settings(database, keychain).setString(key: Self.setting, value: "new")
        #expect(try await database.getSetting(key: Self.setting) == SecretReference.encode(key: Self.item))
        #expect(keychain.kept == [Self.item: "new"])
        #expect(try await database.pendingSecretRemovals().isEmpty)
        let state = launch(database, keychain)
        await state.retryPendingRemovals()
        #expect(state.resetCleanupWarning == nil)
        #expect(try await state.settingsManager.getString(key: Self.setting) == "new")
    }

    /// One item with a fixed name and no row at all.
    @Test func aTraktSessionWhoseCheckFailsStaysTheEarlierOne() async throws {
        let (database, keychain) = try await device(nil), item = TraktTokenPairStoragePolicy.secretKey
        try await settings(database, keychain).setTraktTokenPair(accessToken: "old", refreshToken: "old refresh")
        keychain.answer { $0.changed.contains(item) ? .refused : .normal }
        let error = await failure { try await settings(database, keychain).setTraktTokenPair(accessToken: "new", refreshToken: "new refresh") }
        #expect(error != nil)
        keychain.answer(nil)
        let pair = try await settings(database, keychain).getTraktTokenPair()
        #expect(pair.accessToken == "old" && pair.refreshToken == "old refresh")
        #expect(keychain.kept.count == 1)
    }

    /// The token is in, then the account's row is refused, and the keychain refuses to put the token back.
    @Test func aDebridAccountWhoseRowIsRefusedKeepsItsToken() async throws {
        let (database, keychain) = try await device(nil)
        let account = DebridConfig(id: "account", serviceType: .torBox, apiTokenRef: SecretReference.encode(
            key: SecretKey.debridToken(service: .torBox, configId: "account")))
        let item = account.secretKey
        keychain.put("old", item)
        try await database.saveDebridConfig(account)
        for action in ["INSERT", "UPDATE"] { try await IncompleteRollbackTests.refuse(action, on: "debrid_configs", in: database) }
        keychain.answer { $0.call != .copy && $0.changed.contains(item) ? .refused : .normal }
        var edited = account
        edited.apiTokenRef = "new"
        let input = edited
        let error = await failure {
            _ = try await DebridManager(database: database, secretStore: keychain.launch()).persistConfigurations([input])
        }
        #expect(error is IncompleteRollbackError)
        keychain.answer(nil)
        #expect(try await DebridManager(database: database, secretStore: keychain.launch()).token(for: account) == "old")
        #expect(keychain.kept == [item: "old"])
    }

    // MARK: - Others while a change waits to be accepted

    /// The real store, stopped before the step that accepts a change.
    private actor HeldStore: SecretStore {
        private let store: KeychainSecretStore
        private var holds = true
        private var waiting: CheckedContinuation<Void, Never>?
        var isHolding: Bool { waiting != nil }
        init(_ store: KeychainSecretStore) { self.store = store }

        func release() {
            waiting?.resume()
            waiting = nil
        }
        func commitSecret(for key: String, change: UUID) async throws {
            if holds {
                holds = false
                await withCheckedContinuation { waiting = $0 }
            }
            try await store.commitSecret(for: key, change: change)
        }
        func stageSecret(_ secret: String, for key: String, change: UUID) async throws { try await store.stageSecret(secret, for: key, change: change) }
        func undoSecret(_ old: String?, for key: String, change: UUID) async throws { try await store.undoSecret(old, for: key, change: change) }
        func setSecret(_ secret: String, for key: String) async throws { try await store.setSecret(secret, for: key) }
        func getSecret(for key: String) async throws -> String? { try await store.getSecret(for: key) }
        func deleteSecret(for key: String) async throws { try await store.deleteSecret(for: key) }
        func deleteAllSecrets() async throws { try await store.deleteAllSecrets() }
        func finishInterruptedChanges() async throws -> Int { try await store.finishInterruptedChanges() }
    }

    private func hold(_ store: HeldStore) async throws {
        let end = ContinuousClock.now + .seconds(15)
        while !(await store.isHolding) {
            try #require(ContinuousClock.now < end, "the save never came to its last step")
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    /// "new" is in the keychain and checked, but the save can still fail. Nobody else may use it before.
    @Test(arguments: ["old", nil] as [String?], [false, true])
    func aReaderGetsTheEarlierKeyUntilTheNewOneIsAccepted(old: String?, refused: Bool) async throws {
        let (database, keychain) = try await device(old), other = SecretKey.setting(SettingsKeys.omdbApiKey)
        // Without the item the row is there all the same.
        try await database.setSetting(key: Self.setting, value: SecretReference.encode(key: Self.item))
        keychain.put("other", other)
        try await database.setSetting(key: SettingsKeys.omdbApiKey, value: SecretReference.encode(key: other))
        let store = HeldStore(keychain.launch()), manager = SettingsManager(database: database, secretStore: store)
        let save = Task { try await manager.setString(key: Self.setting, value: "new") }
        try await hold(store)
        #expect(keychain.kept[Self.item] == "new", "the case itself did not happen")
        #expect(try await manager.getString(key: Self.setting) == old)
        #expect(try await store.getSecret(for: Self.item) == old)
        #expect(try await manager.getString(key: SettingsKeys.omdbApiKey) == "other")
        if refused {
            let once = OSAllocatedUnfairLock(initialState: false)
            keychain.answer { step in
                guard step.call == .delete, step.account != Self.item else { return .normal }
                return once.withLock { done in defer { done = true }; return done ? .normal : .refused }
            }
        }
        await store.release()
        let result = await save.result
        let expected = refused ? old : "new"
        if refused { #expect(throws: SecretStoreError.self) { try result.get() } } else { try result.get() }
        #expect(try await manager.getString(key: Self.setting) == expected)
        keychain.answer(nil)
        #expect(try await settings(database, keychain).getString(key: Self.setting) == expected)
        #expect(keychain.kept == [other: "other"].merging(expected.map { [Self.item: $0] } ?? [:]) { $1 })
    }

    /// The first save must neither accept nor undo what the second one saved.
    @Test func ofTwoSavesOfOneKeyTheLaterOneStays() async throws {
        let (database, keychain) = try await device("old")
        let store = HeldStore(keychain.launch()), manager = SettingsManager(database: database, secretStore: store)
        let first = Task { try await manager.setString(key: Self.setting, value: "first") }
        try await hold(store)
        try await manager.setString(key: Self.setting, value: "second")
        #expect(try await manager.getString(key: Self.setting) == "second")
        await store.release()
        let result = await first.result
        #expect(throws: SecretStoreError.superseded) { try result.get() }
        #expect(try await manager.getString(key: Self.setting) == "second")
        #expect(try await settings(database, keychain).getString(key: Self.setting) == "second")
        #expect(keychain.kept == [Self.item: "second"])
    }

    @Test func aKeyRemovedDuringASaveStaysRemoved() async throws {
        let (database, keychain) = try await device("old")
        let store = HeldStore(keychain.launch()), manager = SettingsManager(database: database, secretStore: store)
        let save = Task { try await manager.setString(key: Self.setting, value: "new") }
        try await hold(store)
        try await manager.setString(key: Self.setting, value: nil)
        await store.release()
        let result = await save.result
        #expect(throws: SecretStoreError.superseded) { try result.get() }
        #expect(try await settings(database, keychain).getString(key: Self.setting) == nil)
        #expect(keychain.kept.isEmpty)
    }

    /// A cleanup in the middle of a save leaves it alone.
    @MainActor
    @Test func aCleanupDuringASaveChangesNothing() async throws {
        let (database, keychain) = try await device("old")
        let store = HeldStore(keychain.launch()), manager = SettingsManager(database: database, secretStore: store)
        let save = Task { try await manager.setString(key: Self.setting, value: "new") }
        try await hold(store)
        #expect(try await store.finishInterruptedChanges() == 0)
        #expect(try await database.retrySecretRemovals(from: store) == 0)
        #expect(try await manager.getString(key: Self.setting) == "old")
        await store.release()
        try await save.value
        #expect(try await settings(database, keychain).getString(key: Self.setting) == "new")
    }

    /// Two accounts in one save; accepting the second is refused after the first was accepted.
    @Test func anAcceptedTokenGoesBackWhenTheNextOneOfTheSaveIsRefused() async throws {
        let (database, keychain) = try await device(nil)
        var accounts: [DebridConfig] = []
        for id in ["a", "b"] {
            let account = DebridConfig(id: id, serviceType: .torBox, apiTokenRef: SecretReference.encode(
                key: SecretKey.debridToken(service: .torBox, configId: id)))
            keychain.put("old \(id)", account.secretKey)
            try await database.saveDebridConfig(account)
            accounts.append(account)
        }
        let edited = accounts.map { account in
            var copy = account
            copy.apiTokenRef = "new \(account.id)"
            return copy
        }
        let last = accounts[1].secretKey, once = OSAllocatedUnfairLock(initialState: false)
        keychain.answer { step in
            guard step.call == .delete, let account = step.account, account != last, account.hasSuffix(last) else { return .normal }
            return once.withLock { done in defer { done = true }; return done ? .normal : .refused }
        }
        let error = await failure {
            _ = try await DebridManager(database: database, secretStore: keychain.launch()).persistConfigurations(edited)
        }
        #expect(error != nil)
        #expect(once.withLock { $0 }, "the case itself did not happen")
        keychain.answer(nil)
        #expect(keychain.kept == [accounts[0].secretKey: "old a", accounts[1].secretKey: "old b"])
        #expect(try await database.fetchAllDebridConfigs().count == 2)
    }
}
