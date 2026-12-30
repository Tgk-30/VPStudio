import Foundation
import Testing
@testable import VPStudio

/// Batch 51 (lead's walk on 68): Up Next with the viewer's hands off. The
/// timeline below steps a 60-second episode at 250 ms, the player's own tick,
/// through the production policy (window, schedule, present, CountdownClock,
/// final admission) with the setting read from a real settings store. It is
/// not a mounted PlayerView: it checks the rules the view applies, in order.
@MainActor
@Suite("Up Next, hands off")
struct UpNextHandsOffTests {
    private typealias Policy = PlayerAutoplayNextPolicy
    private let duration: TimeInterval = 60
    private let next = PlayerSessionRequest.NextEpisodeCandidate(episodeId: "show-s1e2", seasonNumber: 1,
                                                                episodeNumber: 2, title: "The Second Hour")

    private struct Outcome {
        var cardAt: TimeInterval?
        var countdownEnabled = false
        var startedAt: TimeInterval?
        var state = Policy.PromptState.idle(hasNextEpisode: true)
    }

    private func settings(autoPlayNext: Bool) async throws -> SettingsManager {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: TestSecretStore())
        try await settings.setBool(key: SettingsKeys.autoPlayNext, value: autoPlayNext)
        return settings
    }

    private func watchToTheEnd(_ settings: SettingsManager) async -> Outcome {
        var outcome = Outcome()
        var clock = Policy.CountdownClock()
        var elapsedAtEnd = Duration.zero
        var tick = duration - 15
        while tick <= duration + 15 {
            let ended = tick >= duration
            let position = min(tick, duration)
            if outcome.cardAt == nil,
               Policy.shouldStartCountdown(currentTime: position, duration: duration, hasNextEpisode: true,
                   hasStartedCountdown: false, wasCancelled: false, isResolving: false, isEnded: ended),
               Policy.shouldScheduleCountdown(state: outcome.state) {
                outcome.state = Policy.stateAfterSchedulingCountdown(from: outcome.state)
                outcome.countdownEnabled = (try? await settings.allowsAutomaticEpisodeAdvance(scope: .standard)) ?? false
                outcome.state = Policy.stateAfterPresentingCountdown(from: outcome.state)
                outcome.cardAt = position
            }
            if outcome.cardAt != nil, outcome.countdownEnabled, outcome.startedAt == nil {
                clock.update(currentTime: position, duration: duration, rate: 1, isEnded: ended, elapsedAtEnd: elapsedAtEnd)
                if clock.remainingSeconds == 0,
                   await Policy.confirmAutomaticAdvance(ownsPlayback: { true }, readPreference: {
                       try await settings.allowsAutomaticEpisodeAdvance(scope: .standard) }) {
                    outcome.startedAt = tick
                }
            }
            elapsedAtEnd = ended ? .milliseconds(250) : .zero
            tick += 0.25
        }
        return outcome
    }

    private func card(_ outcome: Outcome, countdown: Int) -> PlayerNextEpisodeActionState {
        PlayerNextEpisodeActionState(sourceID: "episode-one", episode: next,
            countdown: outcome.countdownEnabled ? countdown : nil, isResolving: false, failureMessage: nil,
            canRetry: true, canChooseSources: false)
    }

    @Test func theCardAppearsTenSecondsBeforeTheEndWithTheNextEpisodesTitleAndStartsItAtTheEnd() async throws {
        let outcome = await watchToTheEnd(try await settings(autoPlayNext: true))
        #expect(outcome.cardAt == duration - 10)
        #expect(outcome.state.isShowingAutoPlayNextPrompt)
        #expect(PlayerAutoPlayNextPromptStylePolicy.headline(for: next) == "The Second Hour")
        #expect(card(outcome, countdown: 10).status == "Playing in 10 seconds")
        let started = try #require(outcome.startedAt, "nothing started the next episode with hands off")
        #expect(started >= duration && started <= duration + 0.5, "started at \(started)")
    }

    @Test func playNextEpisodeNowStartsItAtOnce() async throws {
        let outcome = await watchToTheEnd(try await settings(autoPlayNext: true))
        let engine = VPPlayerEngine()
        let shown = card(outcome, countdown: 9)
        engine.updateImmersiveNextEpisodePrompt(shown)
        let prompt = try #require(engine.immersiveNextEpisodePrompt)
        #expect(prompt.acceptedAction(prompt.request(.play), current: shown,
                                      sourceRevision: engine.immersiveTimelineRevision) == .play)
        let now = Policy.stateAfterPlayNow(from: Policy.stateAfterPresentingCountdown(from: .idle(hasNextEpisode: true)))
        #expect(now.countdownRemaining == 0 && now.didRequestAutoplayNext, "Play Now doesn't wait for the countdown")
    }

    @Test func withAutoPlayOffTheCardOffersTheButtonAndNeverStartsByItself() async throws {
        let outcome = await watchToTheEnd(try await settings(autoPlayNext: false))
        #expect(outcome.cardAt == duration - 10, "the card still appears")
        #expect(!outcome.countdownEnabled)
        #expect(outcome.startedAt == nil, "it started by itself with Auto-Play Next Episode off")
        #expect(outcome.state.isShowingAutoPlayNextPrompt, "the card stays after the end")
        let shown = card(outcome, countdown: 10)
        #expect(shown.countdown == nil && shown.status == Policy.manualPromptMessage)
        let engine = VPPlayerEngine()
        engine.updateImmersiveNextEpisodePrompt(shown)
        let prompt = try #require(engine.immersiveNextEpisodePrompt)
        #expect(prompt.acceptedAction(prompt.request(.play), current: shown,
                                      sourceRevision: engine.immersiveTimelineRevision) == .play)
    }
}
