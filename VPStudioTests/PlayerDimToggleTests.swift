import Foundation
import GRDB
import Testing
@testable import VPStudio

@Suite("Player Dim Passthrough Toggle")
@MainActor
struct PlayerDimToggleTests {
    @Test func lateStartupReadCannotReplaceANewerCommittedDimChoice() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: TestSecretStore())
        try await settings.setBool(key: SettingsKeys.playerDimPassthrough, value: false)
        let preference = PlayerDimPreference()
        let hold = DimGate()
        let load = Task {
            await preference.refresh {
                let old = try await settings.getString(key: SettingsKeys.playerDimPassthrough)
                await hold.wait()
                return old
            }
        }
        defer { hold.release(); load.cancel() }
        try await awaitEntry(hold)
        let save = try #require(preference.choose(true) { try await settings.savePlayerDimForOwner($0) })
        #expect(await save.value == .saved)
        hold.release()
        await load.value
        #expect(preference.storedValue == "1" && preference.phase == .idle)
        #expect(try await settings.getString(key: SettingsKeys.playerDimPassthrough) == "1")
    }

    @Test func pendingWriteIsSharedWithoutChangingTheDisplayedDimState() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: TestSecretStore())
        try await settings.setBool(key: SettingsKeys.playerDimPassthrough, value: true)
        let preference = PlayerDimPreference()
        await preference.refresh { try await settings.getString(key: SettingsKeys.playerDimPassthrough) }
        let hold = DimGate()
        let save = try #require(preference.choose(false) { value in
            await hold.wait()
            return try await settings.savePlayerDimForOwner(value)
        })
        defer { hold.release() }
        try await awaitEntry(hold)
        #expect(preference.isSaving && preference.storedValue == "1")
        #expect(preference.feedback(isGuest: false) == "Saving surroundings…")
        #expect(preference.choose(true) { _ in Issue.record("A second surface started another save"); return false } == nil)
        hold.release()
        #expect(await save.value == .saved)
        #expect(preference.phase == .idle && preference.storedValue == "0")
        #expect(try await settings.getString(key: SettingsKeys.playerDimPassthrough) == "0")
    }

    @Test func guestModeAtTheCommitBoundaryCannotReplaceTheOwnersChoice() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: TestSecretStore())
        try await settings.setBool(key: SettingsKeys.playerDimPassthrough, value: true)
        let preference = PlayerDimPreference()
        await preference.refresh { try await settings.getString(key: SettingsKeys.playerDimPassthrough) }
        let hold = DimGate()
        let save = try #require(preference.choose(false) { value in
            await hold.wait()
            return try await settings.savePlayerDimForOwner(value)
        })
        defer { hold.release() }
        try await awaitEntry(hold)
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        hold.release()
        #expect(await save.value == .guest)
        #expect(preference.storedValue == "1" && preference.phase == .idle)
        #expect(try await settings.getBool(key: SettingsKeys.playerDimPassthrough))
        #expect(preference.feedback(isGuest: true)?.contains("this playback only") == true)
    }

    @Test func realSQLiteFailureKeepsThePreviousValueAndRetryCommits() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("dim.sqlite").path
        let database = try DatabaseManager(path: path)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: TestSecretStore())
        try await settings.setBool(key: SettingsKeys.playerDimPassthrough, value: false)
        let queue = try DatabaseQueue(path: path)
        try await queue.write { db in
            try db.execute(sql: """
                CREATE TRIGGER reject_dim BEFORE INSERT ON app_settings
                WHEN NEW.key = 'player_dim_passthrough'
                BEGIN SELECT RAISE(ABORT, 'fixture dim rejection'); END
                """)
        }
        let preference = PlayerDimPreference()
        await preference.refresh { try await settings.getString(key: SettingsKeys.playerDimPassthrough) }
        let failure = try #require(preference.choose(true) { try await settings.savePlayerDimForOwner($0) })
        #expect(await failure.value == .failed)
        #expect(preference.phase == .saveFailed && preference.storedValue == "0")
        #expect(preference.feedback(isGuest: false)?.contains("Try again") == true)
        #expect(try await settings.getString(key: SettingsKeys.playerDimPassthrough) == "0")
        try await queue.write { try $0.execute(sql: "DROP TRIGGER reject_dim") }
        let retry = try #require(preference.choose(true) { try await settings.savePlayerDimForOwner($0) })
        #expect(await retry.value == .saved)
        #expect(preference.phase == .idle && preference.storedValue == "1")
        #expect(try await settings.getString(key: SettingsKeys.playerDimPassthrough) == "1")
    }

    @Test func resetRetiresAQueuedDimWriteBeforeItCanReachStorage() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        try await database.setSetting(key: SettingsKeys.playerDimPassthrough, value: "0")
        let mutationGate = DataMutationGate()
        let settings = SettingsManager(database: database, secretStore: TestSecretStore(),
            mutationGate: mutationGate, mutationGeneration: 0)
        let preference = PlayerDimPreference()
        await preference.refresh { try await settings.getString(key: SettingsKeys.playerDimPassthrough) }
        let hold = DimGate()
        let save = try #require(preference.choose(true) { value in
            await hold.wait()
            return try await settings.savePlayerDimForOwner(value)
        })
        defer { hold.release() }
        try await awaitEntry(hold)
        preference.invalidate()
        await mutationGate.beginReset(nextGeneration: 1)
        hold.release()
        #expect(await save.value == .retired)
        #expect(preference.phase == .idle && preference.storedValue == nil)
        #expect(try await database.getSetting(key: SettingsKeys.playerDimPassthrough) == "0")
        await mutationGate.finishReset()
    }

    @Test func cancelledReplyAfterCommitDoesNotLeaveDimControlsSavingForever() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: TestSecretStore())
        let preference = PlayerDimPreference()
        let hold = DimGate()
        let save = try #require(preference.choose(true) { value in
            let committed = try await settings.savePlayerDimForOwner(value)
            await hold.wait()
            return committed
        })
        defer { hold.release() }
        try await awaitEntry(hold)
        #expect(try await settings.getBool(key: SettingsKeys.playerDimPassthrough))
        #expect(preference.isSaving)
        save.cancel()
        hold.release()
        #expect(await save.value == .saved)
        #expect(preference.phase == .idle && preference.storedValue == "1")
    }

    private func awaitEntry(_ gate: DimGate) async throws {
        for _ in 0..<200 where !gate.entered { try await Task.sleep(for: .milliseconds(5)) }
        try #require(gate.entered)
    }

    private final class DimGate {
        private var hold: CheckedContinuation<Void, Never>?
        var entered: Bool { hold != nil }
        func wait() async { await withCheckedContinuation { hold = $0 } }
        func release() { hold?.resume(); hold = nil }
    }

    // MARK: - Helpers

    private func makeDatabase(named fileName: String) async throws -> (DatabaseManager, URL) {
        let rootDir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        let database = try DatabaseManager(inMemoryNamed: "\(fileName)-\(UUID().uuidString)")
        try await database.migrate()
        return (database, rootDir)
    }

    // MARK: - VPPlayerEngine Default

    @Test("isDimEnabled defaults to true")
    func defaultDimEnabledIsTrue() {
        let engine = VPPlayerEngine()
        #expect(engine.isDimEnabled == true)
    }

    // MARK: - Toggle State

    @Test("toggling isDimEnabled flips value")
    func toggleDimEnabled() {
        let engine = VPPlayerEngine()
        #expect(engine.isDimEnabled == true)

        engine.isDimEnabled = false
        #expect(engine.isDimEnabled == false)

        engine.isDimEnabled = true
        #expect(engine.isDimEnabled == true)
    }

    @Test("isDimEnabled can be explicitly set to false")
    func setDimEnabledFalse() {
        let engine = VPPlayerEngine()
        engine.isDimEnabled = false
        #expect(engine.isDimEnabled == false)
    }

    // MARK: - SettingsKeys

    @Test("playerDimPassthrough key has expected value")
    func settingsKeyValue() {
        #expect(SettingsKeys.playerDimPassthrough == "player_dim_passthrough")
    }

    // MARK: - Settings Persistence

    @Test("dim preference persists true through SettingsManager")
    func persistDimTrue() async throws {
        let (db, rootDir) = try await makeDatabase(named: "dim-true.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }
        let settings = SettingsManager(database: db, secretStore: TestSecretStore())

        try await settings.setBool(key: SettingsKeys.playerDimPassthrough, value: true)
        let loaded = try await settings.getBool(key: SettingsKeys.playerDimPassthrough, default: false)
        #expect(loaded == true)
    }

    @Test("dim preference persists false through SettingsManager")
    func persistDimFalse() async throws {
        let (db, rootDir) = try await makeDatabase(named: "dim-false.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }
        let settings = SettingsManager(database: db, secretStore: TestSecretStore())

        try await settings.setBool(key: SettingsKeys.playerDimPassthrough, value: false)
        let loaded = try await settings.getBool(key: SettingsKeys.playerDimPassthrough, default: true)
        #expect(loaded == false)
    }

    @Test("dim preference defaults to true when not set")
    func defaultFromSettingsIsTrue() async throws {
        let (db, rootDir) = try await makeDatabase(named: "dim-default.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }
        let settings = SettingsManager(database: db, secretStore: TestSecretStore())

        let loaded = try await settings.getBool(key: SettingsKeys.playerDimPassthrough, default: true)
        #expect(loaded == true)
    }

    @Test("dim preference round-trip: set true, read, set false, read")
    func roundTripPersistence() async throws {
        let (db, rootDir) = try await makeDatabase(named: "dim-roundtrip.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }
        let settings = SettingsManager(database: db, secretStore: TestSecretStore())

        // Initially unset, default is true
        var loaded = try await settings.getBool(key: SettingsKeys.playerDimPassthrough, default: true)
        #expect(loaded == true)

        // Set to false
        try await settings.setBool(key: SettingsKeys.playerDimPassthrough, value: false)
        loaded = try await settings.getBool(key: SettingsKeys.playerDimPassthrough, default: true)
        #expect(loaded == false)

        // Set back to true
        try await settings.setBool(key: SettingsKeys.playerDimPassthrough, value: true)
        loaded = try await settings.getBool(key: SettingsKeys.playerDimPassthrough, default: true)
        #expect(loaded == true)
    }

    @Test("engine state matches loaded preference value")
    func engineStateMatchesPreference() async throws {
        let (db, rootDir) = try await makeDatabase(named: "dim-engine-match.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }
        let settings = SettingsManager(database: db, secretStore: TestSecretStore())

        // Simulate saving "off"
        try await settings.setBool(key: SettingsKeys.playerDimPassthrough, value: false)
        let loaded = try await settings.getBool(key: SettingsKeys.playerDimPassthrough, default: true)

        // Simulate the load pattern used by PlayerView
        let engine = VPPlayerEngine()
        engine.isDimEnabled = loaded
        #expect(engine.isDimEnabled == false)
    }
}
