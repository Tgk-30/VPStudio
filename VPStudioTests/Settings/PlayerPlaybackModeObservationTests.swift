import SwiftUI
import Foundation
import Testing
@testable import VPStudio

@Suite("Playback engine screens follow persisted changes", .timeLimit(.minutes(1)))
@MainActor
struct PlayerPlaybackModeObservationTests {

    @Test func aPlaybackModeChangeIsAnnouncedOnlyAfterItIsSaved() async throws {
        let database = try DatabaseManager(inMemoryNamed: "mode-announce-\(UUID().uuidString)")
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: TestSecretStore())
        let other = SettingsManager(database: database, secretStore: TestSecretStore())
        let count = AnnouncementCount()
        let token = NotificationCenter.default.addObserver(forName: .playerPlaybackModeDidChange, object: settings,
                                                           queue: nil) { _ in count.add() }
        defer { NotificationCenter.default.removeObserver(token) }

        try await settings.setValue(PlayerPlaybackMode.ksPlayerDirect.rawValue, forKey: SettingsKeys.playerPlaybackMode)
        #expect(count.value == 1)
        try await other.setValue(PlayerPlaybackMode.apple.rawValue, forKey: SettingsKeys.playerPlaybackMode)
        try await settings.setValue("x", forKey: SettingsKeys.preferAtmosAudio)
        #expect(count.value == 1, "Another store's change and unrelated keys aren't this store's mode change")

        try await database.writeInTransaction { db in try db.execute(sql: "DROP TABLE app_settings") }
        await #expect(throws: (any Error).self) {
            try await settings.setValue(PlayerPlaybackMode.apple.rawValue, forKey: SettingsKeys.playerPlaybackMode)
        }
        #expect(count.value == 1, "A failed save must not tell screens the engine changed")
    }

    @Test func theEngineScreenFollowsAChangeSavedElsewhere() async throws {
        let database = try DatabaseManager(inMemoryNamed: "mode-follow-\(UUID().uuidString)")
        try await database.migrate()
        try await database.setSetting(key: SettingsKeys.playerPlaybackMode, value: PlayerPlaybackMode.ksPlayerDirect.rawValue)
        let state = AppState(database: database, secretStore: TestSecretStore())
        state.isBootstrapping = false
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack { PlayerSettingsView() }.environment(state), height: 4_000)
        defer { host.close() }
        try? await Task.sleep(for: .milliseconds(900))
        let saved = "Default"
        #expect(host.accessibleText().contains("VPStudio Player: \(saved)"), "\(host.accessibleText())")

        try await state.settingsManager.setValue(PlayerPlaybackMode.apple.rawValue, forKey: SettingsKeys.playerPlaybackMode)
        try? await Task.sleep(for: .milliseconds(900))
        let text = host.accessibleText()
        #expect(text.contains("Apple's player: \(saved)"), "\(text)")
        #expect(!text.contains("VPStudio Player: \(saved)"), "\(text)")
    }


    @Test func refreshedScreenDoesNotKeepAnotherScreensOldCheckmark() async {
        var stored: String? = "apple"
        let settings = PlayerPlaybackModePreference()
        let viewing = PlayerPlaybackModePreference()
        await settings.load { stored }
        await viewing.load { stored }
        await viewing.select(.ksPlayerDirect) { stored = $0.rawValue }
        settings.invalidate()
        #expect(settings.mode == nil)
        await settings.refresh { stored }
        #expect(settings.mode == .ksPlayerDirect && viewing.mode == .ksPlayerDirect)
        await settings.select(.apple) { stored = $0.rawValue }
        viewing.invalidate()
        await viewing.refresh { stored }
        #expect(settings.mode == .apple && viewing.mode == .apple)
    }

    @Test func invalidatedReadCannotPublishAnOldCheckmarkWhileReplacementReadWaits() async {
        let preference = PlayerPlaybackModePreference(initialMode: .apple)
        let oldRead = Gate(), freshRead = Gate()
        let initial = Task {
            await preference.load { await oldRead.wait(); return "apple" }
        }
        await oldRead.waitUntilEntered()
        preference.invalidate()
        await preference.refresh { await freshRead.wait(); return "ksPlayerDirect" }
        #expect(preference.mode == nil && preference.isLoading)
        oldRead.release()
        await freshRead.waitUntilEntered()
        #expect(preference.mode == nil && preference.isLoading)
        freshRead.release()
        await initial.value
        #expect(preference.mode == .ksPlayerDirect && !preference.isLoading)
    }

    @Test func successfulOldWriteCannotOverwriteANewerStoreChoice() async {
        let preference = PlayerPlaybackModePreference(initialMode: .apple)
        let write = Gate()
        var stored: String? = "apple"
        let save = Task {
            await preference.select(.ksPlayerDirect) { choice in
                stored = choice.rawValue
                await write.wait()
            }
        }
        await write.waitUntilEntered()
        stored = "apple"
        preference.invalidate()
        var reads = 0
        await preference.refresh { reads += 1; return stored }
        #expect(preference.mode == nil && reads == 0 && preference.isSaving)
        write.release()
        await save.value
        #expect(preference.mode == .apple && reads == 1 && !preference.isSaving)
    }

    @Test func multipleChangesCoalesceBehindAnInFlightRead() async {
        let preference = PlayerPlaybackModePreference(initialMode: .apple)
        let gate = Gate()
        let load = Task { await preference.load { await gate.wait(); return "apple" } }
        await gate.waitUntilEntered()
        var obsoleteReads = 0, latestReads = 0
        await preference.refresh { obsoleteReads += 1; return "apple" }
        await preference.refresh { latestReads += 1; return "ksPlayerDirect" }
        gate.release()
        await load.value
        #expect(obsoleteReads == 0 && latestReads == 1)
        #expect(preference.mode == .ksPlayerDirect && !preference.isLoading)
    }

    @Test func invalidatedReadFailureDoesNotReplaceTheNewChoiceWithAnError() async {
        let preference = PlayerPlaybackModePreference(initialMode: .apple)
        let gate = Gate()
        let load = Task {
            await preference.load { await gate.wait(); throw Failure.unavailable }
        }
        await gate.waitUntilEntered()
        await preference.refresh { "ksPlayerDirect" }
        gate.release()
        await load.value
        #expect(preference.mode == .ksPlayerDirect && preference.errorMessage == nil)
    }

    @Test func failedFreshReadStaysUnconfirmedAndCanRetry() async {
        let preference = PlayerPlaybackModePreference(initialMode: .apple)
        await preference.refresh { throw Failure.unavailable }
        #expect(preference.mode == nil && preference.errorMessage != nil)
        await preference.refresh { "ksPlayerDirect" }
        #expect(preference.mode == .ksPlayerDirect && preference.errorMessage == nil)
    }

    @Test func cancelledFreshReadDoesNotInventAChoiceAndCanRetry() async {
        let preference = PlayerPlaybackModePreference(initialMode: .apple)
        let gate = Gate()
        let load = Task { await preference.refresh { await gate.wait(); return "apple" } }
        await gate.waitUntilEntered()
        load.cancel()
        gate.release()
        await load.value
        #expect(preference.mode == nil && !preference.isLoading)
        await preference.refresh { "ksPlayerDirect" }
        #expect(preference.mode == .ksPlayerDirect)
    }

    @Test(arguments: [false, true])
    func cancelledNavigationReadDoesNotDiscardTheLatestSavedEngine(startsWithRefresh: Bool) async {
        let preference = PlayerPlaybackModePreference(initialMode: .ksPlayerDirect)
        let old = Gate()
        let initial = Task {
            if startsWithRefresh {
                await preference.refresh { await old.wait(); return "ksPlayerDirect" }
            } else {
                await preference.load { await old.wait(); return "ksPlayerDirect" }
            }
        }
        await old.waitUntilEntered()
        var supersededReads = 0, latestReads = 0
        await preference.refresh { supersededReads += 1; return "ksPlayerDirect" }
        await preference.refresh { latestReads += 1; return "apple" }
        #expect(preference.mode == nil && preference.isLoading && !preference.canRetryFailedPlayback)
        initial.cancel()
        old.release()
        await initial.value
        #expect(supersededReads == 0 && latestReads == 1)
        #expect(preference.mode == .apple && preference.canRetryFailedPlayback)
        #expect(!preference.isLoading && preference.errorMessage == nil)
    }

    @Test func cancelledSaveDoesNotStrandAConfirmedStoreChange() async {
        let preference = PlayerPlaybackModePreference(initialMode: .apple)
        let oldSave = Gate()
        let saving = Task {
            await preference.select(.ksPlayerDirect) { _ in
                await oldSave.wait()
                try Task.checkCancellation()
            }
        }
        await oldSave.waitUntilEntered()
        var reads = 0
        await preference.refresh { reads += 1; return "apple" }
        #expect(reads == 0 && preference.isSaving && preference.mode == nil)
        saving.cancel()
        oldSave.release()
        await saving.value
        #expect(reads == 1 && preference.mode == .apple)
        #expect(!preference.isSaving && preference.canRetryFailedPlayback && preference.errorMessage == nil)
    }

    @Test func alreadyCancelledRefreshCannotDisplaceAnAdmittedRead() async {
        let preference = PlayerPlaybackModePreference(initialMode: .ksPlayerDirect)
        let active = Gate(), retiring = Gate()
        let initial = Task { await preference.load { await active.wait(); return "ksPlayerDirect" } }
        await active.waitUntilEntered()
        var latestReads = 0, obsoleteReads = 0
        await preference.refresh { latestReads += 1; return "apple" }
        let obsolete = Task {
            await retiring.wait()
            await preference.refresh { obsoleteReads += 1; return "ksPlayerDirect" }
        }
        await retiring.waitUntilEntered()
        obsolete.cancel()
        retiring.release()
        await obsolete.value
        active.release()
        await initial.value
        #expect(latestReads == 1 && obsoleteReads == 0)
        #expect(preference.mode == .apple && preference.canRetryFailedPlayback)
    }

    private enum Failure: Error { case unavailable }

    @MainActor
    private final class Gate {
        private var continuation: CheckedContinuation<Void, Never>?
        private var observer: CheckedContinuation<Void, Never>?
        func wait() async {
            await withCheckedContinuation {
                continuation = $0
                observer?.resume()
                observer = nil
            }
        }
        func waitUntilEntered() async {
            if continuation == nil { await withCheckedContinuation { observer = $0 } }
        }
        func release() { continuation?.resume(); continuation = nil }
    }

}

private final class AnnouncementCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func add() { lock.withLock { count += 1 } }
}
