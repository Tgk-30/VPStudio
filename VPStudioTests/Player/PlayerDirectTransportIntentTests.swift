import Foundation
import Testing
@testable import VPStudio

@MainActor
@Suite("Current Play and Replay intent while reading the saved engine")
struct PlayerDirectTransportIntentTests {
    private enum Failure: Error { case unavailable }

    @Test(arguments: [false, true])
    func aRetiredDirectTransportCommandCannotReuseOrRetryItsSettingsRead(firstReadFails: Bool) async throws {
        let (reading, didStart) = AsyncStream<Void>.makeStream()
        let (held, release) = AsyncStream<Void>.makeStream()
        defer { didStart.finish(); release.finish() }
        var position = UUID()
        let requestPosition = position
        var savedRevision: UInt64 = 0
        var reads = 0
        @MainActor func read() async throws -> PlayerPlaybackMode {
            reads += 1
            guard reads == 1 else { return .apple }
            didStart.yield()
            var iterator = held.makeAsyncIterator()
            _ = await iterator.next()
            if firstReadFails { throw Failure.unavailable }
            return .ksPlayerDirect
        }
        let request = Task { @MainActor in
            #if VPSTUDIO_DIRECT_INTENT_BASELINE
            try await PlayerPlaybackEngineRoute.resolvePlaybackMode(
                retained: nil, preferenceRevision: { savedRevision }, read: read)
            #else
            try await PlayerPlaybackEngineRoute.resolvePlaybackMode(retained: nil, preferenceRevision: { savedRevision },
                ownsRequest: { position == requestPosition }, read: read)
            #endif
        }
        var notification = reading.makeAsyncIterator()
        _ = await notification.next()
        // A scrub can leave Play visible with the same source and paused state
        // while replacing the position. The preference can change meanwhile.
        position = UUID()
        savedRevision += 1
        release.finish()
        switch await request.result {
        case .success(let mode): Issue.record("Retired transport request selected \(mode)")
        case .failure(let error): #expect(error is CancellationError)
        }
        #expect(position != requestPosition)
        #expect(reads == 1)
    }

    #if !VPSTUDIO_DIRECT_INTENT_BASELINE
    @Test func aCurrentDirectTransportCommandUsesTheLatestConfirmedSetting() async throws {
        var revision: UInt64 = 0
        var reads = 0
        let mode = try await PlayerPlaybackEngineRoute.resolvePlaybackMode(
            retained: nil, preferenceRevision: { revision }, ownsRequest: { true }) {
            reads += 1
            if reads == 1 {
                revision += 1
                return .ksPlayerDirect
            }
            return .apple
        }
        #expect(reads == 2 && mode == .apple)
    }

    @Test(arguments: [nil as PlayerPlaybackMode?, .apple])
    func aCommandThatAlreadyLostOwnershipDoesNotReadOrCommit(retained: PlayerPlaybackMode?) async {
        await #expect(throws: CancellationError.self) {
            try await PlayerPlaybackEngineRoute.resolvePlaybackMode(retained: retained, ownsRequest: { false }) {
                Issue.record("A retired request touched Settings")
                return .ksPlayerDirect
            }
        }
    }

    @Test(arguments: PlayerPlaybackMode.allCases)
    func finalStartupReadsThePersistedEngineEvenWithoutANotification(mode: PlayerPlaybackMode) async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: TestSecretStore())
        try await settings.setString(key: SettingsKeys.playerPlaybackMode, value: PlayerPlaybackMode.ksPlayerDirect.rawValue)
        var reads = 0
        func read() async throws -> PlayerPlaybackMode {
            reads += 1
            return PlayerPlaybackMode.resolved(try await settings.getString(key: SettingsKeys.playerPlaybackMode))
        }
        let mounting = await PlayerDirectStartupAdmission.confirm(ownsPreparation: { true },
            preferenceRevision: { 0 }, readMode: read)
        #expect(mounting == .startDirect)
        // The notification is deliberately not subscribed to. Model a save
        // after Direct was allowed to mount but before transport can start.
        try await settings.setString(key: SettingsKeys.playerPlaybackMode, value: mode.rawValue)
        let starting = await PlayerDirectStartupAdmission.confirm(ownsPreparation: { true },
            preferenceRevision: { 0 }, readMode: read)
        #expect(starting == (mode == .apple ? .openAVPlayer : .startDirect))
        #expect(reads == 2)
    }

    @Test(arguments: [true, false])
    func finalDirectReadRejectsRetiredPreparationAndRetriesALateSave(replaceSource: Bool) async {
        let (reading, didStart) = AsyncStream<Void>.makeStream()
        let (held, release) = AsyncStream<Void>.makeStream()
        defer { didStart.finish(); release.finish() }
        var owns = true
        var revision: UInt64 = 0
        var reads = 0
        let checking = Task { @MainActor in
            await PlayerDirectStartupAdmission.confirm(ownsPreparation: { owns }, preferenceRevision: { revision }) {
                reads += 1
                guard reads == 1 else { return .apple }
                didStart.yield()
                var iterator = held.makeAsyncIterator()
                _ = await iterator.next()
                return .ksPlayerDirect
            }
        }
        var event = reading.makeAsyncIterator()
        _ = await event.next()
        owns = !replaceSource
        revision += 1
        release.finish()
        #expect(await checking.value == (replaceSource ? .obsolete : .openAVPlayer))
        #expect(reads == (replaceSource ? 1 : 2))
    }

    @Test func unreadableFinalSettingsDoNotSelectEitherEngine() async {
        let result = await PlayerDirectStartupAdmission.confirm(ownsPreparation: { true }, preferenceRevision: { 0 }) {
            throw Failure.unavailable
        }
        #expect(result == .settingsUnavailable)
    }
    #endif
}
