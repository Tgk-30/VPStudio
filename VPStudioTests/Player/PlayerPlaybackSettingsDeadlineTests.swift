import Foundation
import Testing
#if os(visionOS)
import SwiftUI
import UIKit
#endif
@testable import VPStudio

@MainActor
@Suite("Playback settings read deadline")
struct PlayerPlaybackSettingsDeadlineTests {
    @Test func heldEngineReadReleasesStartupForRetryBeforeTheOldStoreReply() async {
        let store = HeldRead()
        var outcome: PlayerDirectStartupAdmission?
        let startup = Task { @MainActor in
            #if VPSTUDIO_ENGINE_READ_BASELINE
            outcome = await PlayerDirectStartupAdmission.confirm(ownsPreparation: { true },
                preferenceRevision: { 0 }) { await store.read(); return .ksPlayerDirect }
            #else
            outcome = await PlayerDirectStartupAdmission.confirm(ownsPreparation: { true },
                preferenceRevision: { 0 }, timeout: .milliseconds(180)) { await store.read(); return .ksPlayerDirect }
            #endif
        }
        await store.waitUntilHeld()
        let finishedWhileHeld = await waitUntil { outcome != nil }
        #expect(finishedWhileHeld)
        #if !VPSTUDIO_ENGINE_READ_BASELINE
        #expect(outcome == .settingsUnavailable)
        // Retry while the old settings read is still occupied. Its obsolete
        // Direct response cannot take precedence over the new Apple choice.
        let nextChoice = await PlayerDirectStartupAdmission.confirm(ownsPreparation: { true },
            preferenceRevision: { 1 }) { .apple }
        #expect(nextChoice == .openAVPlayer)
        #endif
        store.release()
        await startup.value
        await store.waitUntilReturned()
        #if !VPSTUDIO_ENGINE_READ_BASELINE
        #expect(outcome == .settingsUnavailable)
        #endif
    }

    #if !VPSTUDIO_ENGINE_READ_BASELINE
    @Test func repeatedPreferenceChangesShareOneDeadline() async throws {
        var revision: UInt64 = 0
        await #expect(throws: URLError(.timedOut)) {
            try await PlayerPlaybackEngineRoute.resolvePlaybackMode(retained: nil,
                preferenceRevision: { revision }, timeout: .milliseconds(360)) {
                try await Task.sleep(for: .milliseconds(60))
                revision += 1
                if revision == 12 {
                    Issue.record("A preference revision extended the total startup deadline")
                    return .apple
                }
                return .ksPlayerDirect
            }
        }
        #expect((1..<12).contains(revision))
    }

    @Test func cancellingAHeldEngineReadDoesNotSelectEitherEngine() async {
        let store = HeldRead()
        var outcome: PlayerDirectStartupAdmission?
        let request = Task { @MainActor in
            outcome = await PlayerDirectStartupAdmission.confirm(ownsPreparation: { true },
                preferenceRevision: { 0 }) { await store.read(); return .ksPlayerDirect }
        }
        await store.waitUntilHeld()
        request.cancel()
        let finishedWhileHeld = await waitUntil { outcome != nil }
        #expect(finishedWhileHeld && outcome == .obsolete)
        store.release()
        await request.value
        await store.waitUntilReturned()
        #expect(outcome == .obsolete)
    }

    @Test func savedChoiceSheetClearsCheckingAndAcceptsAnIndependentRetry() async throws {
        let store = HeldRead()
        defer { store.release() }
        let preference = PlayerPlaybackModePreference(readTimeout: .milliseconds(180))
        let load = Task { @MainActor in
            await preference.load { await store.read(); return PlayerPlaybackMode.ksPlayerDirect.rawValue }
        }
        await store.waitUntilHeld()
        #expect(preference.isLoading && preference.mode == nil)
        let finishedWhileHeld = await waitUntil { !preference.isLoading }
        #expect(finishedWhileHeld && preference.mode == nil && preference.errorMessage != nil)
        #expect(!preference.canRetryFailedPlayback)
        #if os(visionOS)
        try captureTimedOutChoice(preference)
        #endif
        await preference.refresh { PlayerPlaybackMode.apple.rawValue }
        #expect(!preference.isLoading && preference.mode == .apple && preference.canRetryFailedPlayback)
        store.release()
        await load.value
        await store.waitUntilReturned()
        #expect(preference.mode == .apple && preference.errorMessage == nil)
    }

    #if os(visionOS)
    private func captureTimedOutChoice(_ preference: PlayerPlaybackModePreference) throws {
        guard let folder = ProcessInfo.processInfo.environment["VPSTUDIO_ENGINE_READ_RENDER"] else { return }
        for (size, width, name) in [(DynamicTypeSize.large, 520.0, "standard"),
                                    (.accessibility5, 380.0, "largest")] {
            let renderer = ImageRenderer(content: PlayerPlaybackEngineSettingsContent(
                preference: preference, context: .viewing, activeEngine: .ksPlayer,
                onReload: { Issue.record("Rendering must not retry") },
                onSelect: { _ in Issue.record("Rendering must not select a player") })
                .padding(20).frame(width: width, alignment: .leading)
                .background(VPColor.abyss)
                .environment(\.colorScheme, .dark)
                .environment(\.dynamicTypeSize, size))
            renderer.scale = 2
            let image = try #require(renderer.uiImage)
            #expect(image.cgImage?.width == Int(width * 2))
            try #require(image.pngData()).write(to: URL(fileURLWithPath: folder)
                .appendingPathComponent("timeout-\(name).png"))
        }
    }
    #endif

    @Test func titleAdmissionDoesNotOpenWhileSettingsAreUnavailable() async {
        let store = HeldRead()
        let stream = Fixtures.stream(url: "https://93.184.216.34/media",
            codec: .h264, fileName: "fixture.mp4")
        var result: EmbeddedPlaybackAdmission?
        let check = Task { @MainActor in
            result = await EmbeddedPlaybackAdmission.confirm(stream: stream, ownsLaunch: { true },
                readTimeout: .milliseconds(180)) { await store.read(); return .apple }
        }
        await store.waitUntilHeld()
        let finishedWhileHeld = await waitUntil { result != nil }
        #expect(finishedWhileHeld && result == .settingsUnavailable)
        let retried = await EmbeddedPlaybackAdmission.confirm(stream: stream, ownsLaunch: { true }) { .apple }
        #expect(retried == .allowed)
        store.release()
        await check.value
        await store.waitUntilReturned()
        #expect(result == .settingsUnavailable)
    }
    #endif

    private func waitUntil(_ predicate: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .milliseconds(950)
        while !predicate(), ContinuousClock.now < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(10))
        }
        return predicate()
    }

    @MainActor
    private final class HeldRead {
        private var pending: CheckedContinuation<Void, Never>?
        private var entered: CheckedContinuation<Void, Never>?
        private var returned: CheckedContinuation<Void, Never>?
        private var hasReturned = false

        func read() async {
            await withCheckedContinuation {
                pending = $0
                entered?.resume()
                entered = nil
            }
            hasReturned = true
            returned?.resume()
            returned = nil
        }

        func waitUntilHeld() async {
            if pending == nil { await withCheckedContinuation { entered = $0 } }
        }

        func waitUntilReturned() async {
            if !hasReturned { await withCheckedContinuation { returned = $0 } }
        }

        func release() {
            pending?.resume()
            pending = nil
        }
    }
}
