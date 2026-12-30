import Foundation
import Testing
@testable import VPStudio

@Suite("Automatic next-episode authority")
@MainActor
struct PlayerAutomaticNextAuthorityTests {
    @Test func automaticAdvanceRequiresAnOwnedEndEvenInsideTheCountdownWindow() {
        let policy = PlayerAutoplayNextPolicy.self
        #expect(policy.isInCountdownWindow(currentTime: 110, duration: 120) == true)
        #expect(!policy.canAdvanceAutomatically(isEnded: false, isScrubbing: false))
        #expect(policy.canAdvanceAutomatically(isEnded: true, isScrubbing: false))
        #expect(!policy.canAdvanceAutomatically(isEnded: true, isScrubbing: true))
        #expect(policy.isInCountdownWindow(currentTime: .nan, duration: 120) == nil)
    }

    @Test func countdownWindowAndDisplayUseTimeAtTheSelectedSpeed() {
        let policy = PlayerAutoplayNextPolicy.self
        #expect(policy.isInCountdownWindow(currentTime: 110, duration: 120, rate: 0.5) == false)
        #expect(policy.isInCountdownWindow(currentTime: 115, duration: 120, rate: 0.5) == true)
        #expect(policy.isInCountdownWindow(currentTime: 100, duration: 120, rate: 2) == true)
        #expect(policy.isInCountdownWindow(currentTime: 120, duration: 120, rate: .nan) == nil)
        #expect(policy.isInCountdownWindow(currentTime: 120, duration: 120, rate: 0) == nil)

        var clock = policy.CountdownClock()
        clock.update(currentTime: 115, duration: 120, rate: 0.5, isEnded: false, elapsedAtEnd: .zero)
        #expect(clock.remainingSeconds == 10)
        // Wall time at the same frame is not ten seconds of content.
        clock.update(currentTime: 115, duration: 120, rate: 0.5, isEnded: false, elapsedAtEnd: .seconds(10))
        #expect(clock.remainingSeconds == 10)
        clock.update(currentTime: 117, duration: 120, rate: 0.5, isEnded: false, elapsedAtEnd: .zero)
        #expect(clock.remainingSeconds == 6)
        clock.update(currentTime: 117, duration: 120, rate: 2, isEnded: false, elapsedAtEnd: .zero)
        #expect(clock.remainingSeconds == 2)
    }

    @Test func displayedLastSecondDoesNotResolveBeforeCompletion() {
        var clock = PlayerAutoplayNextPolicy.CountdownClock()
        // A terminal clock value can arrive before native/KS completion.
        for time in [119.75, 120, 121] {
            clock.update(currentTime: time, duration: 120, rate: 1, isEnded: false, elapsedAtEnd: .seconds(20))
            #expect(clock.remainingSeconds == 1)
        }
        clock.update(currentTime: 120, duration: 120, rate: 1, isEnded: true, elapsedAtEnd: .zero)
        #expect(clock.remainingSeconds == 0)
    }

    @Test(arguments: [false, true])
    func closingToolsStillShowsLastSecondWhenEpisodeEnded(didSampleEndWhileHeld: Bool) {
        var clock = PlayerAutoplayNextPolicy.CountdownClock()
        func tick(position: Double = 120, ended: Bool = true, held: Bool = false, elapsed: Duration = .zero) {
            clock.update(currentTime: position, duration: 120, rate: 1,
                isEnded: ended, elapsedAtEnd: elapsed, isHeld: held)
        }
        tick(position: 119.25, ended: false)
        #expect(clock.remainingSeconds == 1)
        tick(position: 119.75, ended: false, held: true)
        if didSampleEndWhileHeld { tick(held: true, elapsed: .seconds(8)) }
        #expect(clock.remainingSeconds == 1)

        tick(elapsed: .seconds(8)) // No ended-screen debt from the hold.
        #expect(clock.remainingSeconds == 1)
        tick(elapsed: .milliseconds(600))
        #expect(clock.remainingSeconds == 1)
        tick(held: true, elapsed: .seconds(8))
        tick(elapsed: .seconds(8))
        tick(elapsed: .milliseconds(399))
        #expect(clock.remainingSeconds == 1) // The second hold didn't refill the timer.
        tick(elapsed: .milliseconds(1))
        #expect(clock.remainingSeconds == 0)
    }

    @Test func toolsClosedBeforeEpisodeEndDoNotDelayNormalAdvance() {
        var clock = PlayerAutoplayNextPolicy.CountdownClock()
        clock.update(currentTime: 119.25, duration: 120, rate: 1, isEnded: false, elapsedAtEnd: .zero)
        clock.update(currentTime: 119.5, duration: 120, rate: 1, isEnded: false, elapsedAtEnd: .zero, isHeld: true)
        clock.update(currentTime: 119.75, duration: 120, rate: 1, isEnded: false, elapsedAtEnd: .zero)
        #expect(clock.remainingSeconds == 1)
        clock.update(currentTime: 120, duration: 120, rate: 1, isEnded: true, elapsedAtEnd: .zero)
        #expect(clock.remainingSeconds == 0)
    }

    @Test func earlyEndAndLateSuccessorProvideASingleCancelableGracePeriod() {
        let policy = PlayerAutoplayNextPolicy.self
        #expect(policy.shouldStartCountdown(currentTime: 105, duration: 120, hasNextEpisode: true,
            hasStartedCountdown: false, wasCancelled: false, isResolving: false, isEnded: true))
        #expect(!policy.shouldStartCountdown(currentTime: 105, duration: 120, hasNextEpisode: true,
            hasStartedCountdown: false, wasCancelled: true, isResolving: false, isEnded: true))

        var clock = policy.CountdownClock()
        clock.update(currentTime: 105, duration: 120, rate: 1, isEnded: true, elapsedAtEnd: .zero)
        #expect(clock.remainingSeconds == 10)
        clock.update(currentTime: 105, duration: 120, rate: 1, isEnded: true, elapsedAtEnd: .milliseconds(250))
        #expect(clock.remainingSeconds == 10)
        clock.update(currentTime: 105, duration: 120, rate: 1, isEnded: true, elapsedAtEnd: .milliseconds(750))
        #expect(clock.remainingSeconds == 9)
        clock.update(currentTime: 105, duration: 120, rate: 1, isEnded: true, elapsedAtEnd: .zero)
        #expect(clock.remainingSeconds == 9)
        clock.update(currentTime: 105, duration: 120, rate: 1, isEnded: true, elapsedAtEnd: .seconds(9))
        #expect(clock.remainingSeconds == 0)
    }

    @Test func unresolvedSeekFreezesTheCountdownEvenWithAnEndReportOrResumedPlayIntent() {
        let policy = PlayerAutoplayNextPolicy.self
        for (playing, ended) in [(true, false), (false, true), (true, true)] {
            #expect(policy.shouldAdvanceCountdown(isPlaying: playing, isEnded: ended, isScrubbing: false))
            #expect(!policy.shouldAdvanceCountdown(isPlaying: playing, isEnded: ended, isScrubbing: false,
                isSeekUnsettled: true))
            #expect(!policy.canAdvanceAutomatically(isEnded: ended, isScrubbing: false, isSeekUnsettled: true))
        }
    }

    @Test(arguments: [false, true])
    func playerToolsHoldAutomaticNextEvenWhenTheCurrentEpisodeEnds(_ ended: Bool) {
        let isPlaying = !ended
        for showsTools in [true, false] {
            #expect(PlayerAutoplayNextPolicy.shouldAdvanceCountdown(isPlaying: isPlaying, isEnded: ended,
                isScrubbing: false, isPlayerInteractionActive: showsTools) == !showsTools)
            #expect(PlayerAutoplayNextPolicy.canAdvanceAutomatically(isEnded: ended, isScrubbing: false,
                isPlayerInteractionActive: showsTools) == (ended && !showsTools))
        }
    }

    @Test func openingToolsDuringConfirmationRefusesAutomaticPlaybackButLeavesExplicitPlay() async {
        var showsTools = false
        let (entered, signal) = AsyncStream<Void>.makeStream()
        let (held, release) = AsyncStream<Void>.makeStream()
        let advance = Task {
            await PlayerAutoplayNextPolicy.confirmAutomaticAdvance(ownsPlayback: {
                PlayerAutoplayNextPolicy.canAdvanceAutomatically(isEnded: true, isScrubbing: false,
                    isPlayerInteractionActive: showsTools)
            }, readPreference: {
                signal.finish()
                for await _ in held {}
                return true
            })
        }
        for await _ in entered {}
        showsTools = true
        release.finish()
        #expect(await advance.value == false)

        let resolving = PlayerAutoplayNextPolicy.stateAfterStartingResolution(from:
            PlayerAutoplayNextPolicy.stateAfterSchedulingCountdown(from: .idle(hasNextEpisode: true)))
        let manual = PlayerAutoplayNextPolicy.stateAfterWithholdingAutomaticAdvance(from: resolving)
        #expect(manual.isShowingAutoPlayNextPrompt && !manual.isResolvingAutoPlayNextEpisode)
        #expect(PlayerAutoplayNextPolicy.stateAfterPlayNow(from: manual).countdownRemaining == 0)
    }

    @Test func nextEpisodeStatusDistinguishesHeldCountdownFromManualPlayback() {
        let episode = PlayerSessionRequest.NextEpisodeCandidate(episodeId: "s2e4", seasonNumber: 2,
                                                                  episodeNumber: 4, title: "The return")
        var state = PlayerNextEpisodeActionState(sourceID: "playing", episode: episode, countdown: 7,
            isResolving: false, failureMessage: nil, canRetry: true, canChooseSources: false)
        #expect(state.status == "Playing in 7 seconds")
        state.isCountdownHeld = true
        #expect(state.status == "Auto-play paused")
        #expect(state.countdown == 7)
        state.isCountdownHeld = false
        #expect(state.status == "Playing in 7 seconds")
        state.countdown = nil
        state.isCountdownHeld = true
        #expect(state.status == PlayerAutoplayNextPolicy.manualPromptMessage)
    }

    @Test func pausedSeekKeepsPriorityUnlessTheViewerAlreadyChosePlayNext() {
        let automatic = UUID()
        let manual = UUID()
        for seekVisible in [false, true] {
            #expect(PlayerAutoplayNextPolicy.pausedSeekOwnsWindowedFeedback(isSeekVisible: seekVisible,
                nextRequestID: nil, automaticRequestID: nil) == seekVisible)
            #expect(PlayerAutoplayNextPolicy.pausedSeekOwnsWindowedFeedback(isSeekVisible: seekVisible,
                nextRequestID: automatic, automaticRequestID: automatic) == seekVisible)
            #expect(!PlayerAutoplayNextPolicy.pausedSeekOwnsWindowedFeedback(isSeekVisible: seekVisible,
                nextRequestID: manual, automaticRequestID: nil))
        }
    }

    @Test func staleOwnershipDuringPreferenceReadCannotAuthorizeAnAutomaticAdvance() async {
        var current = true
        let (entered, signal) = AsyncStream<Void>.makeStream()
        let (held, release) = AsyncStream<Void>.makeStream()
        let advance = Task {
            await PlayerAutoplayNextPolicy.confirmAutomaticAdvance(ownsPlayback: { current }, readPreference: {
                signal.finish()
                for await _ in held {}
                return true
            })
        }
        for await _ in entered {}
        current = false
        release.finish()
        #expect(await advance.value == false)
    }

    @Test func absenceOfConfirmationDoesNotStartAnEpisodeOrRemoveManualPlay() async {
        #expect(await PlayerAutoplayNextPolicy.confirmAutomaticAdvance(ownsPlayback: { true },
            readPreference: { throw CancellationError() }) == false)
        #expect(await PlayerAutoplayNextPolicy.confirmAutomaticAdvance(ownsPlayback: { true },
            readPreference: { false }) == false)
        #expect(await PlayerAutoplayNextPolicy.confirmAutomaticAdvance(ownsPlayback: { true },
            readPreference: { true }) == true)

        let resolving = PlayerAutoplayNextPolicy.stateAfterStartingResolution(from:
            PlayerAutoplayNextPolicy.stateAfterSchedulingCountdown(from: .idle(hasNextEpisode: true)))
        let manual = PlayerAutoplayNextPolicy.stateAfterWithholdingAutomaticAdvance(from: resolving)
        #expect(manual.isShowingAutoPlayNextPrompt && !manual.isResolvingAutoPlayNextEpisode)
        #expect(!PlayerAutoplayNextPolicy.shouldScheduleCountdown(state: manual))
        #expect(PlayerAutoplayNextPolicy.stateAfterPlayNow(from: manual).countdownRemaining == 0)
    }

    @Test func committedDataSaverBlocksNetworkAdvanceButDoesNotTurnOffAutoplayPreference() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: NoSecrets())
        #expect(try await settings.allowsAutomaticEpisodeAdvance(scope: .standard))
        #expect(try await settings.allowsAutomaticEpisodeAdvance(scope: .downloadsOnly))

        var options = SourceFilterOptions.default
        options.dataSaverEnabled = true
        try await settings.saveSourceFilterOptions(options)
        #expect(try await settings.getBool(key: SettingsKeys.autoPlayNext, default: true))
        #expect(!(try await settings.allowsAutomaticEpisodeAdvance(scope: .standard)))
        #expect(try await settings.allowsAutomaticEpisodeAdvance(scope: .downloadsOnly))
        #expect(!(await PlayerAutoplayNextPolicy.confirmAutomaticAdvance(ownsPlayback: { true },
            readPreference: { try await settings.allowsAutomaticEpisodeAdvance(scope: .standard) })))

        try await settings.setBool(key: SettingsKeys.autoPlayNext, value: false)
        #expect(!(try await settings.allowsAutomaticEpisodeAdvance(scope: .downloadsOnly)))
        options.dataSaverEnabled = false
        try await settings.saveSourceFilterOptions(options)
        #expect(!(try await settings.allowsAutomaticEpisodeAdvance(scope: .standard)))
        try await settings.setBool(key: SettingsKeys.autoPlayNext, value: true)
        #expect(try await settings.allowsAutomaticEpisodeAdvance(scope: .standard))
    }

    @Test func savedRestrictionsOnlyWithholdAutomaticWorkThatTheyCover() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: NoSecrets())
        let recorder = RestrictionRecorder()
        let observer = NotificationCenter.default.addObserver(forName: .automaticEpisodeAdvanceRestricted,
            object: nil, queue: nil) { note in
            guard (note.object as? SettingsManager) === settings,
                  let restriction = note.userInfo?["restriction"] as? AutomaticEpisodeAdvanceRestriction else { return }
            recorder.record(restriction)
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        let automaticID = UUID()
        var limits = SourceFilterOptions.default
        limits.dataSaverEnabled = true
        try await settings.saveSourceFilterOptions(limits)
        #expect(recorder.events == [.streaming])
        let restriction = try #require(recorder.events.first)
        let policy = PlayerAutoplayNextPolicy.self
        #expect(policy.shouldWithholdForRestriction(restriction, scope: .standard,
            countdownPending: true, activeRequestID: nil, automaticRequestID: nil))
        #expect(policy.shouldWithholdForRestriction(restriction, scope: .standard,
            countdownPending: false, activeRequestID: automaticID, automaticRequestID: automaticID))
        #expect(!policy.shouldWithholdForRestriction(restriction, scope: .standard,
            countdownPending: false, activeRequestID: UUID(), automaticRequestID: nil))
        #expect(!policy.shouldWithholdForRestriction(restriction, scope: .standard,
            countdownPending: false, activeRequestID: UUID(), automaticRequestID: automaticID))
        #expect(!policy.shouldWithholdForRestriction(restriction, scope: .downloadsOnly,
            countdownPending: true, activeRequestID: nil, automaticRequestID: nil))
        try await settings.setBool(key: SettingsKeys.autoPlayNext, value: false)
        #expect(recorder.events == [.streaming, .allPlayback])
        #expect(policy.shouldWithholdForRestriction(.allPlayback, scope: .downloadsOnly,
            countdownPending: true, activeRequestID: nil, automaticRequestID: nil))
        try await settings.setBool(key: SettingsKeys.autoPlayNext, value: true)
        #expect(recorder.events == [.streaming, .allPlayback])
    }

    @Test func productionPauseAndSeekRevokeTheRequestBeforeLeavingTheTransportHandler() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent(
            "VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let pause = try #require(source.range(of: "private func pausePlaybackFromUser()"))
        let resume = try #require(source.range(of: "private func resumePlaybackFromUser()", range: pause.upperBound..<source.endIndex))
        #expect(source[pause.upperBound..<resume.lowerBound].contains("offerManualNextAfterInterruptedAutomaticAdvance()"))

        let seek = try #require(source.range(of: "private func seek(to time: TimeInterval, showsNativeSeekFeedback:"))
        let target = try #require(source.range(of: "resetAutomaticNextAfterSeekingAway(currentTime: target,", range: seek.upperBound..<source.endIndex))
        let transport = try #require(source.range(of: "engine.currentTime = target", range: seek.upperBound..<source.endIndex))
        let revoke = try #require(source.range(of: "offerManualNextAfterInterruptedAutomaticAdvance()",
            range: target.upperBound..<transport.lowerBound))
        #expect(target.lowerBound < revoke.lowerBound && revoke.lowerBound < transport.lowerBound)

        let schedule = try #require(source.range(of: "private func scheduleAutoPlayNextCountdownIfNeeded()"))
        let manual = try #require(source.range(of: "private func playNextEpisodeNow()", range: schedule.upperBound..<source.endIndex))
        let countdown = source[schedule.upperBound..<manual.lowerBound]
        #expect(countdown.contains("allowsAutomaticEpisodeAdvance(") && countdown.contains(")) ?? false"))
        #expect(countdown.contains("let isHeld = isAutomaticNextCountdownHeld"))
        let sample = try #require(countdown.range(of: "elapsedAtEnd: elapsedAtEnd, isHeld: isHeld)"))
        let unheld = try #require(countdown.range(of: "if !isHeld {"))
        #expect(sample.lowerBound < unheld.lowerBound)
        #expect(source.contains("isSeekUnsettled: hasUnsettledSeekForAutomaticNext,"))
        #expect(source.contains("try await appState.settingsManager.allowsAutomaticEpisodeAdvance(scope: playbackScope)"))
        let notice = try #require(source.range(of: ".publisher(for: .automaticEpisodeAdvanceRestricted)"))
        let afterNotice = try #require(source.range(of: ".onChange(of: appState.activePlayerSession?.id)", range: notice.upperBound..<source.endIndex))
        #expect(source[notice.lowerBound..<afterNotice.lowerBound].contains("withholdNextEpisodeResolution()"))
    }

    @Test func productionRoutesToolsThroughBothCountdownAndFinalAutomaticAdmission() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent(
            "VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        #expect(source.contains(".onChange(of: holdsAutomaticNextForPlayerInteraction) { _, isHolding in"))
        #expect(source.contains("if isHolding { offerManualNextAfterInterruptedAutomaticAdvance() }"))
        #expect(source.contains("guard let requestID = autoPlayNextResolutionID, requestID == automaticNextEpisodeRequestID else { return }"))
        #expect(source.contains("!isAutomaticNextCountdownHeld ? started.duration(to: .now) : .zero"))
        #expect(source.contains("isPlayerInteractionActive: holdsAutomaticNextForPlayerInteraction)"))
        #expect(source.contains("if isUserInitiated { return ownsTarget() }"))
        let start = try #require(source.range(of: "private var holdsAutomaticNextForPlayerInteraction:"))
        let end = try #require(source.range(of: "private func loadInitialPlayerState()", range: start.upperBound..<source.endIndex))
        let controls = source[start.lowerBound..<end.lowerBound]
        #expect(controls.contains("isControlModalPresented || isControlSheetPresentationActive"))
        #expect(controls.contains("expandedEpisodeBrowser != nil || expandedSourcePanel != nil"))
        #expect(controls.contains("appState.isImmersiveSpaceOpen && (engine.immersiveTrackPicker.presentation != nil"))
        #expect(controls.contains("|| engine.immersiveScrubFeedback.hasContact(for: engine.immersiveTimelineRevision)"))
    }

    @Test func windowedNextPlacementsShareTheSeekPriorityAndKeepRetryOwned() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent(
            "VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        #expect(source.contains("guard !pausedSeekOwnsWindowedFeedback, isShowingAutoPlayNextPrompt,"))
        #expect(source.contains("if let nextEpisode = windowedNextEpisodeOffer, !windowedNextEpisodeUsesDock, !windowedNextEpisodePlacement.isDetached"))
        #expect(source.contains("if showsDetachedNextEpisodePrompt, let nextEpisode = windowedNextEpisodeOffer"))
        #expect(source.contains("if windowedNextEpisodeUsesDock, let next = windowedNextEpisodeOffer"))
        #expect(source.contains("guard pausedSeekOwnsWindowedFeedback, showsSharedPlayerChrome"))
        #expect(source.contains("nativePausedSeekID != nil || isAwaitingKSSeekClock"))
        let advance = try #require(source.range(of: "@MainActor func ownsAutomaticAdvance()"))
        let end = try #require(source.range(of: "defer {", range: advance.upperBound..<source.endIndex))
        #expect(source[advance.upperBound..<end.lowerBound].contains("isSeekUnsettled: hasUnsettledSeekForAutomaticNext"))
    }

    private struct NoSecrets: SecretStore {
        func setSecret(_ secret: String, for key: String) async throws { Issue.record("Unexpected secret write") }
        func getSecret(for key: String) async throws -> String? { Issue.record("Unexpected secret read"); return nil }
        func deleteSecret(for key: String) async throws { Issue.record("Unexpected secret delete") }
        func deleteAllSecrets() async throws { Issue.record("Unexpected secret delete") }
    }

    private final class RestrictionRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [AutomaticEpisodeAdvanceRestriction] = []
        var events: [AutomaticEpisodeAdvanceRestriction] { lock.withLock { storage } }
        func record(_ event: AutomaticEpisodeAdvanceRestriction) { lock.withLock { storage.append(event) } }
    }
}
