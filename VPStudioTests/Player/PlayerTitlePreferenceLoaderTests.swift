import Foundation
import GRDB
import Synchronization
import Testing
@testable import VPStudio

@Suite("Saved playback choice read recovery", .serialized)
@MainActor
struct PlayerTitlePreferenceLoaderTests {
    typealias Loader = PlayerTitlePreferenceLoader

    @Test func missingDefaultsKeepExistingBehaviorAndUnauthorisedSpeedsAreIgnored() {
        let legacy = PlaybackStartDefaults.read([:])
        #expect(legacy.speed == 1 && legacy.rememberChoices && !legacy.subtitlesOff)
        for raw in ["0", "-1", "1.125", "3.01", "nan", "inf", "not a speed"] {
            #expect(PlaybackStartDefaults.read([SettingsKeys.defaultPlaybackSpeed: raw]).speed == 1)
        }
        let labels = PlayerControlPreferences.playbackSpeeds.map(PlaybackStartDefaults.speedLabel)
        #expect(Set(labels).count == PlayerControlPreferences.playbackSpeeds.count)
        #expect(PlaybackStartDefaults.speedLabel(1.25).replacingOccurrences(of: ",", with: ".") == "1.25×")
    }

    @Test(arguments: PlayerControlPreferences.playbackSpeeds)
    func defaultsAreSharedWithoutPinningFallbackSpeedOrOffToATitle(_ rate: Float) async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: NoSecrets())
        try await settings.setString(key: SettingsKeys.defaultPlaybackSpeed, value: String(rate))
        try await settings.setBool(key: SettingsKeys.startSubtitlesOff, value: true)
        let key = try #require(PlayerTitlePreferences.storageKey(mediaID: "movie", episodeID: nil))
        let first = try await Loader.Snapshot.read(key: key, settings: settings)
        let raw = first.choices(inheriting: .empty)
        let start = first.defaults.applying(to: raw)
        #expect(start.playbackRate == rate && start.subtitlesOff == true)
        #expect(raw == .empty && raw.forEpisodeContinuation == .empty)
        let audioOnly = PlayerTitlePreferences(audio: .init(name: "Italian", language: "it"))
        try await settings.savePlayerTitlePreferences(audioOnly, forKey: key)
        try await settings.setBool(key: SettingsKeys.startSubtitlesOff, value: false)
        try await settings.setString(key: SettingsKeys.defaultPlaybackSpeed, value: "0.75")
        let fresh = try await Loader.Snapshot.read(key: key, settings: settings)
        let next = fresh.defaults.applying(to: fresh.preferences)
        #expect(fresh.preferences == audioOnly)
        #expect(next.playbackRate == 0.75 && next.subtitlesOff == nil && next.audio == audioOnly.audio)
    }

    @Test func optingOutProtectsOldChoicesAndStillAcceptsLiveChanges() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: NoSecrets())
        let key = try #require(PlayerTitlePreferences.storageKey(mediaID: "series", episodeID: "s2e6"))
        let saved = PlayerTitlePreferences(playbackRate: 1.75, audio: .init(name: "English", language: "en"),
            subtitlesOff: false, subtitle: .init(name: "French", language: "fr"))
        try await settings.savePlayerTitlePreferences(saved, forKey: key)
        let original = try await database.getSetting(key: key)
        try await settings.setString(key: SettingsKeys.defaultPlaybackSpeed, value: "1.25")
        try await settings.setBool(key: SettingsKeys.startSubtitlesOff, value: true)
        try await settings.setBool(key: SettingsKeys.rememberTitleChoices, value: false)
        let opened = SettingsManager(database: database, secretStore: NoSecrets())
        let snapshot = try await Loader.Snapshot.read(key: key, settings: opened)
        #expect(!snapshot.defaults.rememberChoices && snapshot.preferences == .empty)
        #expect(try await database.playerTrackPreferenceSettings(titleKey: key)[key] == nil)
        let defaults = snapshot.defaults.applying(to: snapshot.choices(inheriting: saved))
        #expect(defaults == PlayerTitlePreferences(playbackRate: 1.25, subtitlesOff: true))
        let live = PlayerTitlePreferences(playbackRate: 2, subtitlesOff: false, subtitle: .init(name: "Italian", language: "it"))
        let chosen = snapshot.choices(inheriting: saved, live: live, preservesLive: true)
        #expect(snapshot.defaults.applying(to: chosen) == live)
        try await opened.savePlayerTitlePreferences(live, forKey: key)
        try await opened.savePlayerTitlePreferences(.empty, forKey: key)
        #expect(try await database.getSetting(key: key) == original)
        try await settings.setBool(key: SettingsKeys.rememberTitleChoices, value: true)
        let restored = try await Loader.Snapshot.read(key: key, settings: opened)
        #expect(restored.defaults.applying(to: restored.preferences) == saved)
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        let guest = try await Loader.Snapshot.read(key: key, settings: opened)
        #expect(guest.preferences == .empty && guest.defaults.applying(to: .empty) == defaults)
    }

    @Test func readyPlayerRetryUsesItsLifetimeNotTheAlreadyCompletedPreparation() {
        let object = NSObject(), preparation = UUID()
        let context = Loader.Context.player(ObjectIdentifier(object))
        #expect(!context.matches(preparationID: preparation, playerID: ObjectIdentifier(object)))
        #expect(context.matches(preparationID: nil, playerID: ObjectIdentifier(object)))
        #expect(!Loader.Context.preparation(preparation).matches(preparationID: nil, playerID: ObjectIdentifier(object)))
        #expect(Loader.Context.preparation(preparation).matches(preparationID: preparation, playerID: nil))
    }

    @Test func replacingClosingOrRepreparingAPlayerRejectsItsOldRetryContext() {
        let first = NSObject(), second = NSObject()
        let context = Loader.Context.player(ObjectIdentifier(first))
        #expect(!context.matches(preparationID: nil, playerID: ObjectIdentifier(second)))
        #expect(!context.matches(preparationID: nil, playerID: nil))
        #expect(!context.matches(preparationID: UUID(), playerID: ObjectIdentifier(first)))
    }

    private actor NoSecrets: SecretStore {
        func getSecret(for key: String) async throws -> String? { Issue.record("Choice recovery never reads credentials"); return nil }
        func setSecret(_ secret: String, for key: String) async throws { Issue.record("Choice recovery never writes credentials") }
        func deleteSecret(for key: String) async throws { Issue.record("Choice recovery never deletes credentials") }
        func deleteAllSecrets() async throws { Issue.record("Choice recovery never clears credentials") }
    }

    @Test func failedReadDoesNotBecomeEmptyOrPermitOverwritingUnreadSavedFields() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: NoSecrets())
        let key = try #require(PlayerTitlePreferences.storageKey(mediaID: "movie", episodeID: "episode"))
        let saved = PlayerTitlePreferences(playbackRate: 1.25, audio: .init(name: "French", language: "fr"),
            subtitlesOff: true, audioDelayMilliseconds: -200)
        try await settings.savePlayerTitlePreferences(saved, forKey: key)
        try await settings.setString(key: SettingsKeys.audioLanguage, value: "fr")
        let loader = Loader()
        let failed = await loader.load { throw CocoaError(.fileReadUnknown) }
        #expect(failed == nil && loader.phase == .failed)
        #expect(try await settings.playerTitlePreferences(forKey: key) == saved)

        let live = PlayerTitlePreferences(playbackRate: 1.75)
        let recovered = await loader.load { try await Loader.Snapshot.read(key: key, settings: settings) }
        let snapshot = try #require(recovered)
        #expect(loader.phase == .ready && snapshot.audioLanguage == "fr")
        let merged = Loader.resolved(saved: snapshot.preferences, inherited: .empty, live: live, preservesLive: true)
        #expect(merged.playbackRate == 1.75 && merged.audio == saved.audio)
        #expect(merged.subtitlesOff == true && merged.audioDelayMilliseconds == -200)
        try await settings.savePlayerTitlePreferences(merged, forKey: key)
        let reopened = SettingsManager(database: database, secretStore: NoSecrets())
        #expect(try await reopened.playerTitlePreferences(forKey: key) == merged)
    }

    @Test func actualUnavailableDatabaseFailsWithoutInventingAppDefaults() async throws {
        let settings = SettingsManager(database: .unavailable(message: "controlled unavailable fixture"), secretStore: NoSecrets())
        let key = try #require(PlayerTitlePreferences.storageKey(mediaID: "movie", episodeID: nil))
        let loader = Loader()
        let result = await loader.load { try await Loader.Snapshot.read(key: key, settings: settings) }
        #expect(result == nil && loader.phase == .failed)
    }

    @Test func startupReadsTheSavedChoicesAndBothLanguageDefaultsInOneStatement() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: NoSecrets())
        let key = try #require(PlayerTitlePreferences.storageKey(mediaID: "series-omdb-tt9914003", episodeID: "s2e4"))
        let saved = PlayerTitlePreferences(playbackRate: 1.25, audio: .init(name: "French", language: "fr"),
            subtitlesOff: true)
        try await settings.savePlayerTitlePreferences(saved, forKey: key)
        try await settings.setString(key: SettingsKeys.audioLanguage, value: "fr-CA")
        try await settings.setString(key: SettingsKeys.subtitleLanguage, value: "ja")
        let count = Mutex(0)
        try await database.readSnapshot { db in
            db.trace { event in
                let sql = event.description.uppercased()
                if sql.contains("SELECT"), sql.contains("FROM APP_SETTINGS") {
                    count.withLock { $0 += 1 }
                }
            }
        }
        let snapshot = try await Loader.Snapshot.read(key: key, settings: settings)
        try await database.readSnapshot { $0.trace() }
        #expect(snapshot.preferences == saved && snapshot.audioLanguage == "fr-CA" && snapshot.subtitleLanguage == "ja")
        #expect(count.withLock { $0 } == 1)

        try await settings.setString(key: SettingsKeys.guestModeEnabled, value: "TRUE")
        let guest = try await Loader.Snapshot.read(key: key, settings: settings)
        #expect(guest.preferences == .empty && guest.audioLanguage == "fr-CA" && guest.subtitleLanguage == "ja")
        #expect(try await database.getSetting(key: key) != nil)
        // Even an explicitly supplied key may not turn this reader into a
        // credential lookup.
        let invalid = try await Loader.Snapshot.read(key: SettingsKeys.omdbApiKey, settings: settings)
        #expect(invalid.preferences == .empty && invalid.audioLanguage == "fr-CA")
    }

    @Test func missingKeysAndGuestChoicesAreSuccessfulEmptyReadsNotFailures() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: NoSecrets())
        let key = try #require(PlayerTitlePreferences.storageKey(mediaID: "movie", episodeID: nil))
        try await settings.savePlayerTitlePreferences(.init(playbackRate: 2), forKey: key)
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        let loader = Loader()
        let guest = await loader.load { try await Loader.Snapshot.read(key: key, settings: settings) }
        #expect(guest?.preferences == .empty && loader.phase == .ready)
        let noIdentity = await loader.load { try await Loader.Snapshot.read(key: nil, settings: settings) }
        #expect(noIdentity?.preferences == .empty && loader.phase == .ready)
        #expect(try await database.getSetting(key: key) != nil)
    }

    @Test func laterReadFailureDoesNotPublishAPartialSuccessfulSnapshot() async throws {
        let loader = Loader()
        var readPreferences = false
        let result = await loader.load {
            readPreferences = true
            // Language/default reads belong to the same restoration transaction.
            throw CocoaError(.fileReadNoPermission)
        }
        #expect(readPreferences && result == nil && loader.phase == .failed)
    }

    @Test(arguments: [false, true])
    func aHeldReadCannotBlockStartupOrRecoveryAndItsLateReplyStaysRetired(isRetry: Bool) async throws {
        let loader = Loader(), held = UncooperativeChoiceRead()
        if isRetry { _ = await loader.load { throw CocoaError(.fileReadUnknown) } }
        var returned = false
        let task = Task { @MainActor in
            #if VPSTUDIO_CHOICE_DEADLINE_BASELINE
            let result = await loader.load { await held.wait(for: Self.snapshot(rate: 3)) }
            #else
            let result = await loader.load(timeout: .milliseconds(100)) { await held.wait(for: Self.snapshot(rate: 3)) }
            #endif
            returned = true
            return result
        }
        defer { held.release(); task.cancel() }
        try #require(try await eventually { held.isWaiting })
        #expect(loader.phase == (isRetry ? .retrying : .loading))
        let finishedWhileHeld = try await eventually { returned }
        #expect(finishedWhileHeld)
        guard finishedWhileHeld else {
            held.release()
            _ = await task.value
            return
        }
        #expect(held.isWaiting && loader.phase == .failed)
        #expect(await task.value == nil)
        let fresh = await loader.load { Self.snapshot(rate: 1.5) }
        #expect(fresh?.preferences.playbackRate == 1.5 && loader.phase == .ready)
        held.release()
        try #require(try await eventually { held.didReply })
        #expect(loader.phase == .ready)
    }

    #if !VPSTUDIO_CHOICE_DEADLINE_BASELINE
    @Test(arguments: ["replace", "close", "cancel"])
    func supersessionAndCancellationReturnWithoutJoiningTheReader(_ event: String) async throws {
        let loader = Loader(), held = UncooperativeChoiceRead()
        var returned = false
        let retired = Task { @MainActor in
            let result = await loader.load(timeout: .seconds(10)) { await held.wait(for: Self.snapshot(rate: 3)) }
            returned = true
            return result
        }
        defer { held.release(); retired.cancel() }
        try #require(try await eventually { held.isWaiting })
        switch event {
        case "replace":
            let replacement = await loader.load { Self.snapshot(rate: 2) }
            #expect(replacement?.preferences.playbackRate == 2)
        case "close":
            loader.invalidate()
        default:
            retired.cancel()
        }
        try #require(try await eventually { returned })
        let result = await retired.value
        #expect(held.isWaiting && result == nil)
        let expected: Loader.Phase = event == "replace" ? .ready : .idle
        #expect(loader.phase == expected)
        held.release()
        try #require(try await eventually { held.didReply })
        #expect(loader.phase == expected)
    }
    #endif

    private func eventually(_ flag: () -> Bool) async throws -> Bool {
        let end = ContinuousClock.now + .seconds(1)
        while !flag(), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(5)) }
        return flag()
    }

    @Test func retryRemainsVisibleAndBusyUntilItsActualReadFinishes() async throws {
        let loader = Loader(), gate = ChoiceReadGate()
        _ = await loader.load { throw CocoaError(.fileReadUnknown) }
        let task = Task { await loader.load { try await gate.wait(); return Self.snapshot(rate: 1.5) } }
        defer { gate.release() }
        try await gate.waitUntilStarted()
        #expect(loader.phase == .retrying)
        gate.release()
        let result = await task.value
        #expect(result?.preferences.playbackRate == 1.5 && loader.phase == .ready)
    }

    @Test func closeInvalidatesAnAlreadyIssuedReadWithoutPublishingItsResult() async throws {
        let loader = Loader(), gate = ChoiceReadGate()
        let task = Task { await loader.load { try await gate.wait(); return Self.snapshot(rate: 3) } }
        defer { gate.release() }
        try await gate.waitUntilStarted()
        loader.invalidate()
        gate.release()
        let result = await task.value
        #expect(result == nil && loader.phase == .idle)
    }

    @Test func oldReadFailureCannotReplaceANewEpisodesSuccessfulRead() async throws {
        let loader = Loader(), gate = ChoiceReadGate()
        let old = Task { await loader.load { try await gate.wait(); throw CocoaError(.fileReadUnknown) } }
        defer { gate.release() }
        try await gate.waitUntilStarted()
        let current = await loader.load { Self.snapshot(rate: 2) }
        gate.release()
        let rejected = await old.value
        #expect(rejected == nil && current?.preferences.playbackRate == 2 && loader.phase == .ready)
    }

    @Test func oldSuccessCannotEraseANewRequestsFailure() async throws {
        let loader = Loader(), gate = ChoiceReadGate()
        let old = Task { await loader.load { try await gate.wait(); return Self.snapshot(rate: 3) } }
        defer { gate.release() }
        try await gate.waitUntilStarted()
        let current = await loader.load { throw CocoaError(.fileReadUnknown) }
        gate.release()
        let rejected = await old.value
        #expect(rejected == nil && current == nil && loader.phase == .failed)
    }

    @Test func cancellationDoesNotMasqueradeAsAnEmptyChoiceOrAnErrorToRetry() async throws {
        let loader = Loader(), gate = ChoiceReadGate()
        let task = Task { await loader.load { try await gate.wait(); return Self.snapshot(rate: 2) } }
        defer { gate.release() }
        try await gate.waitUntilStarted()
        task.cancel()
        gate.release()
        let result = await task.value
        #expect(result == nil && loader.phase == .idle)
        let cancelled = await loader.load { throw CancellationError() }
        #expect(cancelled == nil && loader.phase == .idle)
    }

    @Test func pendingCurrentChoicesWinWithoutDiscardingSavedOrContinuedFields() {
        let saved = PlayerTitlePreferences(playbackRate: 1, audio: .init(name: "French", language: "fr"),
            subtitlesOff: false, subtitle: .init(name: "French", language: "fr"), audioDelayMilliseconds: 100)
        let inherited = PlayerTitlePreferences(playbackRate: 1.25, subtitlesOff: true)
        let live = PlayerTitlePreferences(playbackRate: 1.75)
        let result = Loader.resolved(saved: saved, inherited: inherited, live: live, preservesLive: true)
        #expect(result.playbackRate == 1.75 && result.audio == saved.audio)
        #expect(result.subtitlesOff == true && result.subtitle == nil && result.audioDelayMilliseconds == 100)
        #expect(Loader.resolved(saved: saved, inherited: .empty, live: live, preservesLive: false) == saved)
    }

    @Test func productionFailureGatesPersistenceAndRetryDoesNotPrepareSeekOrRestartPlayback() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let start = try #require(source.range(of: "private func loadTitlePlaybackPreferences(preparationID:"))
        let end = try #require(source.range(of: "private var showsTitlePreferenceRecovery", range: start.upperBound..<source.endIndex))
        let load = String(source[start.lowerBound..<end.lowerBound])
        let failed = try #require(load.range(of: "guard let snapshot else"))
        let ready = try #require(load.range(of: "hasLoadedTitlePreferences = true"))
        #expect(failed.lowerBound < ready.lowerBound)
        #expect(load.contains("if !retriesSameTitle {"))
        #expect(load.contains("preservesLive: changedDuringLoad || hasPendingLiveChoices"))
        #expect(!load.contains("try? await"))
        #expect(load.contains("#if DEBUG && targetEnvironment(simulator)"))
        #expect(load.contains("if FunctionalSimulatorQA.isEnabled,"))
        #expect(load.contains("!qaDidFailTitlePreferenceRead"))
        #expect(load.contains("titlePreferenceLoader.load(timeout: context.readBudget)"))
        let retryStart = try #require(source.range(of: "private func retryTitlePlaybackPreferences()"))
        let retryEnd = try #require(source.range(of: "private func persistTitlePlaybackPreferences()", range: retryStart.upperBound..<source.endIndex))
        let retry = String(source[retryStart.lowerBound..<retryEnd.lowerBound])
        for call in ["applyPlaybackRateToActiveEngine()", "restoreTitleAudioPreference()", "restoreTitleSubtitlePreference()",
                     "context.matches(preparationID: activePreparePlaybackID, playerID: titlePreferencePlayerID)"] {
            #expect(retry.contains(call))
        }
        for forbidden in ["preparePlayback(", "startPlaybackPreparation", "seek(to:", "replaceCurrentItem", "playImmediately", "pausePlayback"] {
            #expect(!retry.contains(forbidden))
        }
        #expect(source.contains("titlePreferenceLoader.invalidate()"))
        let automation = try #require(source.range(of: "private func runQAPlayerChromeScriptIfRequested()"))
        let panels = source[..<automation.lowerBound]
        #expect(panels.components(separatedBy: "if showsTitlePreferenceRecovery").count == 5)
        #expect(source.contains(".accessibilityIdentifier(\"player.choices.retryLoad\")"))
        #expect(source.contains(".disabled(titlePreferenceLoader.phase != .failed || pausedSeekFrameState != .idle"))
        #expect(retry.contains("pausedSeekFrameState == .idle"))
        #expect(source.contains("hasLoadedTitlePreferences, let key = loadedTitlePreferenceKey"))
    }

    private static func snapshot(rate: Float) -> Loader.Snapshot {
        .init(preferences: .init(playbackRate: rate), audioLanguage: "en", subtitleLanguage: "en")
    }
}

@MainActor private final class UncooperativeChoiceRead {
    private var waiting: CheckedContinuation<Void, Never>?
    private var released = false
    var isWaiting: Bool { waiting != nil }
    private(set) var didReply = false

    func wait(for snapshot: PlayerTitlePreferenceLoader.Snapshot) async -> PlayerTitlePreferenceLoader.Snapshot {
        if !released { await withCheckedContinuation { waiting = $0 } }
        didReply = true
        return snapshot
    }

    func release() {
        released = true
        waiting?.resume()
        waiting = nil
    }
}

@MainActor private final class ChoiceReadGate {
    private var started = false
    private var released = false
    func wait() async throws {
        started = true
        for _ in 0..<500 {
            if released { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw CocoaError(.userCancelled)
    }
    func waitUntilStarted() async throws {
        for _ in 0..<500 {
            if started { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw CocoaError(.userCancelled)
    }
    func release() { released = true }
}
