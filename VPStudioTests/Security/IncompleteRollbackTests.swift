import Foundation
import GRDB
import Testing
@testable import VPStudio

/// S5 of the review of candidate 100: a change that fails leaves the earlier state, or says that it could not.
/// Synthetic values, a database in memory and a stand-in keychain.
@Suite("Incomplete rollback", .serialized)
struct IncompleteRollbackTests {
    private let key = SettingsKeys.tmdbApiKey
    private var secretKey: String { SecretKey.setting(key) }

    /// A database that refuses every change to one table, as a full or damaged disk would.
    static func database(refusing action: String? = nil, on table: String = "app_settings") async throws -> DatabaseManager {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        if let action { try await refuse(action, on: table, in: database) }
        return database
    }

    static func refuse(_ action: String, on table: String, in database: DatabaseManager) async throws {
        try await database.writeInTransaction { db in
            try db.execute(sql: "CREATE TRIGGER refuse_\(action) BEFORE \(action) ON \(table) BEGIN SELECT RAISE(ABORT, 'synthetic'); END")
        }
    }

    static func allow(_ action: String, in database: DatabaseManager) async throws {
        try await database.writeInTransaction { db in try db.execute(sql: "DROP TRIGGER refuse_\(action)") }
    }

    private func failure(_ work: () async throws -> Void) async -> (any Error)? {
        do { try await work(); return nil } catch { return error }
    }

    @Test func aSecretThatCannotBeReadFirstIsNotOverwrittenOrDeleted() async throws {
        let database = try await Self.database()
        try await database.setSetting(key: key, value: SecretReference.encode(key: secretKey))
        let store = SelectiveSecretStore([secretKey: "earlier"])
        await store.refuse([.read])
        let settings = SettingsManager(database: database, secretStore: store)
        let error = await failure { try await settings.setString(key: key, value: "typed") }
        #expect(error is SecretStoreError)
        #expect(await store.values == [secretKey: "earlier"])
    }

    /// The row still holds the key as text, so the item under its name is not the valid one.
    @Test func aRefusedRowLeavesTheEarlierSecret() async throws {
        let database = try await Self.database()
        try await database.setSetting(key: key, value: "earlier")
        try await Self.refuse("INSERT", on: "app_settings WHEN NEW.key = '\(key)'", in: database)
        let store = SelectiveSecretStore([secretKey: "unused"])
        let settings = SettingsManager(database: database, secretStore: store)
        let error = await failure { try await settings.setString(key: key, value: "typed") }
        #expect(error is DatabaseError)
        #expect(try await database.getSetting(key: key) == "earlier")
        #expect(try await settings.getString(key: key) == "earlier")
        #expect(await store.values.isEmpty)
    }

    @Test func aSecretThatCannotBePutBackIsSaid() async throws {
        let database = try await Self.database()
        try await Self.refuse("INSERT", on: "app_settings WHEN NEW.key = '\(key)'", in: database)
        let store = SelectiveSecretStore()
        await store.refuse([.delete])
        let settings = SettingsManager(database: database, secretStore: store)
        let failed = await failure { try await settings.setString(key: key, value: "typed") }
        let error = try #require(failed)
        #expect(error.localizedDescription.contains("couldn’t be put back"), "the failed recovery was not reported: \(error)")
    }

    @Test func aRowThatCannotBePutBackIsSaid() async throws {
        let database = try await Self.database()
        try await database.setSetting(key: key, value: SecretReference.encode(key: secretKey))
        try await Self.refuse("INSERT", on: "app_settings", in: database)
        let store = SelectiveSecretStore([secretKey: "earlier"])
        await store.refuse([.delete])
        let settings = SettingsManager(database: database, secretStore: store)
        let failed = await failure { try await settings.setString(key: key, value: nil) }
        let error = try #require(failed)
        #expect(error.localizedDescription.contains("couldn’t be put back"))
        #expect(await store.values == [secretKey: "earlier"])
    }

    @Test(arguments: [false, true])
    func anAccountThatCannotBePutBackIsSaid(recovers: Bool) async throws {
        let database = try await Self.database()
        let account = DebridConfig(id: "account", serviceType: .torBox, apiTokenRef: SecretReference.encode(
            key: SecretKey.debridToken(service: .torBox, configId: "account")))
        try await database.saveDebridConfig(account)
        let store = SelectiveSecretStore([account.secretKey: "earlier"])
        try await Self.refuse("INSERT", on: "debrid_configs", in: database)
        try await Self.refuse("UPDATE", on: "debrid_configs", in: database)
        if !recovers { await store.refuseWriting("earlier") }
        let manager = DebridManager(database: database, secretStore: store)
        var edited = account
        edited.apiTokenRef = "typed"
        let input = edited
        let failed = await failure { _ = try await manager.persistConfigurations([input]) }
        let error = try #require(failed)
        #expect(error.localizedDescription.contains("couldn’t be put back") == !recovers, "\(error)")
        #expect(await store.values[account.secretKey] == (recovers ? "earlier" : "typed"))
    }

    @Test func aSourceWhoseRowStaysKeepsItsAccount() async throws {
        let database = try await Self.database()
        let store = SelectiveSecretStore()
        let sources = MediaSourceStore(database: database, secrets: store)
        let source = MediaSource(id: UUID().uuidString, kind: .webDAV, name: "Home", address: "https://127.0.0.1/library",
                                 bookmark: nil, requiresAccount: true)
        try await sources.add(source, account: SourceAccount(username: "synthetic", password: "synthetic"))
        try await Self.refuse("DELETE", on: "media_sources", in: database)
        let failed = await failure { try await sources.forget(source) }
        #expect(failed != nil)
        #expect(try await sources.all() == [source])
        let account = try? await sources.account(for: source)
        #expect(account?.password == "synthetic", "the saved source lost its sign-in")
        try await Self.allow("DELETE", in: database)
        try await sources.forget(source)
        #expect(try await sources.all().isEmpty)
        #expect(await store.values.isEmpty)
    }

    /// Saved headers and resume data, read back on the next launch while the keychain refuses for a moment.
    @Test func aResumeStateThatCannotBeReadIsNotReplaced() async throws {
        let database = try await Self.database()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let task = DownloadTask(id: "waiting", mediaId: "tt1", streamURL: nil, fileName: "film.mp4", status: .queued, expectedBytes: 8)
        try await database.saveDownloadTask(task)
        let saved = #"{"urlString":"https://8.8.8.8/film.mp4","resumeDataBase64":"c3ludGhldGlj","requestHeaders":{"User-Agent":"viewer"}}"#
        let store = SelectiveSecretStore(["downloads.transport.waiting": saved])
        await store.refuse([.read])
        let manager = DownloadManager(database: database, downloadsDirectory: folder, performer: { _, _, _ in throw URLError(.timedOut) },
                                      secretStore: store, minimumFreeSpaceBufferBytes: 0, availableDiskSpace: { _ in 1_000_000 })
        for _ in 0..<250 {
            if try await database.fetchDownloadTask(id: "waiting")?.status == .failed { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(try await database.fetchDownloadTask(id: "waiting")?.status == .failed)
        await store.refuse([])
        #expect(await store.values["downloads.transport.waiting"] == saved, "the saved headers and resume data were replaced")
        await manager.shutdownAndAwaitAllJobs()
    }
}

/// Refuses chosen operations on chosen keys.
actor SelectiveSecretStore: SecretStore {
    enum Operation: Hashable, Sendable { case read, write, delete }
    private(set) var values: [String: String]
    private var refused: Set<Operation> = []
    private var refusesWritesOf: String?

    init(_ values: [String: String] = [:]) { self.values = values }

    func refuse(_ operations: Set<Operation>) { refused = operations }
    /// Accepts any value but this one: the change goes in, putting the earlier value back does not.
    func refuseWriting(_ value: String?) { refusesWritesOf = value }

    func setSecret(_ secret: String, for key: String) async throws {
        if refused.contains(.write) || secret == refusesWritesOf { throw SecretStoreError.unexpectedStatus(-25308, operation: "add") }
        values[key] = secret
    }
    func getSecret(for key: String) async throws -> String? {
        if refused.contains(.read) { throw SecretStoreError.unexpectedStatus(-25308, operation: "read") }
        return values[key]
    }
    func deleteSecret(for key: String) async throws {
        if refused.contains(.delete) { throw SecretStoreError.unexpectedStatus(-25308, operation: "delete") }
        values[key] = nil
    }
    func deleteAllSecrets() async throws { values = [:] }
}
