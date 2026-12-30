import Foundation
import Testing
@testable import VPStudio

@Suite("Confirmed playback engine preference", .timeLimit(.minutes(1)))
@MainActor
struct PlayerPlaybackModePreferenceTests {
    private enum Failure: Error { case unavailable }

    @Test func startsWithoutAnUnverifiedAVPlayerCheckmark() {
        let preference = PlayerPlaybackModePreference()
        #expect(preference.mode == nil)
        #expect(!preference.isLoading && !preference.isSaving)
    }

    @Test(arguments: PlayerPlaybackMode.allCases)
    func loadsTheActualSavedChoice(mode: PlayerPlaybackMode) async {
        let preference = PlayerPlaybackModePreference()
        await preference.load { mode.rawValue }
        #expect(preference.mode == mode)
        #expect(preference.errorMessage == nil)
    }

    @Test func genuinelyMissingPreferenceUsesTheKSPlayerDefault() async {
        let preference = PlayerPlaybackModePreference()
        await preference.load { nil }
        #expect(preference.mode == .ksPlayerDirect)
    }

    @Test func failedReadDoesNotPretendAVPlayerWasSaved() async {
        let preference = PlayerPlaybackModePreference(initialMode: .ksPlayerDirect)
        await preference.load { throw Failure.unavailable }
        #expect(preference.mode == nil)
        #expect(preference.errorMessage != nil)
        await preference.load { "ksPlayerDirect" }
        #expect(preference.mode == .ksPlayerDirect)
        #expect(preference.errorMessage == nil)
    }

    @Test func failedSaveRetainsTheLastConfirmedChoiceAndCanRetry() async {
        let preference = PlayerPlaybackModePreference(initialMode: .ksPlayerDirect)
        await preference.select(.apple) { _ in throw Failure.unavailable }
        #expect(preference.mode == .ksPlayerDirect)
        #expect(!preference.isSaving)
        #expect(preference.errorMessage != nil)
        var stored = "ksPlayerDirect"
        await preference.select(.apple) { stored = $0.rawValue }
        #expect(stored == "apple" && preference.mode == .apple)
        #expect(preference.errorMessage == nil)
    }

    @Test func tappingTheAlreadyDisplayedChoiceStillPersistsIt() async {
        let preference = PlayerPlaybackModePreference(initialMode: .apple)
        var writes: [PlayerPlaybackMode] = []
        await preference.select(.apple) { writes.append($0) }
        #expect(writes == [.apple])
    }

    @Test func cannotSaveAnUnloadedOrFailedPreference() async {
        let preference = PlayerPlaybackModePreference()
        var writes = 0
        await preference.select(.apple) { _ in writes += 1 }
        #expect(writes == 0 && preference.mode == nil)
    }

    @Test func delayedSaveDoesNotPublishAVPlayerEarlyOrAcceptAStaleRead() async throws {
        let preference = PlayerPlaybackModePreference(initialMode: .ksPlayerDirect)
        let gate = Gate()
        let task = Task {
            await preference.select(.apple) { _ in await gate.wait() }
        }
        await gate.waitUntilEntered()
        #expect(preference.isSaving && preference.mode == .ksPlayerDirect)
        var reads = 0
        await preference.load { reads += 1; return "ksPlayerDirect" }
        var duplicateWrites = 0
        await preference.select(.ksPlayerDirect) { _ in duplicateWrites += 1 }
        #expect(reads == 0 && duplicateWrites == 0)
        gate.release()
        await task.value
        #expect(preference.mode == .apple && !preference.isSaving)
    }

    @Test func delayedLoadDoesNotAcceptSelectionOrDuplicateLoads() async {
        let preference = PlayerPlaybackModePreference()
        let gate = Gate()
        let task = Task {
            await preference.load { await gate.wait(); return "ksPlayerDirect" }
        }
        await gate.waitUntilEntered()
        #expect(preference.isLoading && preference.mode == nil)
        var writes = 0
        await preference.select(.apple) { _ in writes += 1 }
        var duplicateReads = 0
        await preference.load { duplicateReads += 1; return "apple" }
        #expect(writes == 0 && duplicateReads == 0)
        gate.release()
        await task.value
        #expect(preference.mode == .ksPlayerDirect && !preference.isLoading)
    }

    @Test func cancelledLoadDoesNotInventAChoice() async {
        let preference = PlayerPlaybackModePreference()
        let gate = Gate()
        let task = Task {
            await preference.load { await gate.wait(); return "apple" }
        }
        await gate.waitUntilEntered()
        task.cancel()
        gate.release()
        await task.value
        #expect(preference.mode == nil && !preference.isLoading)
    }

    @Test func confirmedSaveSurvivesScreenRecreation() async {
        var stored: String? = "ksPlayerDirect"
        let first = PlayerPlaybackModePreference()
        await first.load { stored }
        await first.select(.apple) { stored = $0.rawValue }
        let reopened = PlayerPlaybackModePreference()
        await reopened.load { stored }
        #expect(reopened.mode == .apple)
    }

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
