import Foundation
import Testing
@testable import VPStudio

@Suite("Foreground live checkpoints")
@MainActor
struct PlayerForegroundLiveCheckpointTests {
    @Test func aConfirmedDepartureRecoversEvenWhenNoHistoryCanBeRead() async {
        var applied: [TimeInterval] = []
        await PlayerForegroundResumeRecovery.restoreIfNeeded(ownsRequest: { true }, departureTime: 83.75,
            drainCheckpoint: {}, savedPosition: { nil }, currentPosition: { 0 }, apply: { applied.append($0) })
        #expect(applied == [83.75])
    }

    @Test func privateAndServerSessionsRecoverWithoutConsultingHistory() async {
        for (scope, isGuest) in [(PlaybackSessionScope.standard, true), (.serverHistory, false), (.cloudTransfer, false)] {
            var read = false
            var drained = false
            var target: TimeInterval?
            await PlayerForegroundResumeRecovery.restoreIfNeeded(ownsRequest: { true }, departureTime: 83.75,
                consultHistory: scope.tracksLocalViewing && !isGuest,
                drainCheckpoint: { drained = true }, savedPosition: { read = true; return 19 },
                currentPosition: { 0 }, apply: { target = $0 })
            #expect(!read && !drained && target == 83.75)
        }
    }

    @Test func recoveredClockNeverOvertakesANewerTransportActionOrRewindsHealthyPlayback() async {
        var current = true
        var applied: [TimeInterval] = []
        await PlayerForegroundResumeRecovery.restoreIfNeeded(ownsRequest: { current }, departureTime: 83.75,
            drainCheckpoint: {}, savedPosition: { current = false; return nil },
            currentPosition: { 0 }, apply: { applied.append($0) })
        for clock in [82.0, 84.0, Double.nan] {
            await PlayerForegroundResumeRecovery.restoreIfNeeded(ownsRequest: { true }, departureTime: 83.75,
                drainCheckpoint: {}, savedPosition: { nil }, currentPosition: { clock }, apply: { applied.append($0) })
        }
        #expect(applied.isEmpty)
    }

    @Test func existingHistoryStillCapsARewindAndCanSupplyTheVerifiedPositionAfterTheSave() async {
        var saved = 60.0
        var applied: [TimeInterval] = []
        await PlayerForegroundResumeRecovery.restoreIfNeeded(ownsRequest: { true }, departureTime: 83.75,
            drainCheckpoint: { saved = 81.25 }, savedPosition: { saved },
            currentPosition: { 0 }, apply: { applied.append($0) })
        await PlayerForegroundResumeRecovery.restoreIfNeeded(ownsRequest: { true }, departureTime: 2.25,
            drainCheckpoint: {}, savedPosition: { saved }, currentPosition: { 0 }, apply: { applied.append($0) })
        #expect(applied == [81.25, 2.25])
    }

    @Test func onlyTheSameEpisodeAndPreparationCanCarryTheDepartureAcrossAwayPhases() throws {
        typealias Recovery = PlayerForegroundResumeRecovery
        let initial = PlaybackCheckpointIdentity(streamID: "pack", episodeID: "S01E03", preparationID: UUID())
        let otherEpisode = PlaybackCheckpointIdentity(streamID: "pack", episodeID: "S01E04", preparationID: initial.preparationID)
        let otherPreparation = PlaybackCheckpointIdentity(streamID: "pack", episodeID: initial.episodeID, preparationID: UUID())
        let source = UUID(), position = UUID()
        let departure = try #require(Recovery.captureDeparture(previous: nil, wasActive: true, checkpoint: initial,
            source: source, positionRevision: position, time: 83.75))
        #expect(Recovery.captureDeparture(previous: departure, wasActive: false, checkpoint: initial,
            source: source, positionRevision: position, time: 0) == departure)
        #expect(Recovery.captureDeparture(previous: departure, wasActive: false, checkpoint: initial,
            source: source, positionRevision: position, time: 84.125)?.time == 84.125)
        let afterUserRewind = UUID()
        #expect(Recovery.captureDeparture(previous: departure, wasActive: false, checkpoint: initial,
            source: source, positionRevision: afterUserRewind, time: 2.25)?.time == 2.25)
        #expect(!departure.belongs(to: initial, source: source, positionRevision: afterUserRewind))
        for replacement in [otherEpisode, otherPreparation] {
            #expect(!departure.belongs(to: replacement, source: source, positionRevision: position))
            #expect(Recovery.captureDeparture(previous: departure, wasActive: false, checkpoint: replacement,
                source: source, positionRevision: position, time: 92) == nil)
        }
        #expect(Recovery.captureDeparture(previous: departure, wasActive: true, checkpoint: initial,
            source: source, positionRevision: position, time: .nan) == nil)
    }

    @Test func productionUsesTheOwnedClockAndSeparatesHistoryAuthorizationFromLiveResume() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let start = try #require(source.range(of: "private func handleScenePhaseChange("))
        let end = try #require(source.range(of: "private func handleMemoryPressureWarning(", range: start.upperBound..<source.endIndex))
        let phase = source[start.lowerBound..<end.lowerBound]
        #expect(phase.contains("guard !Task.isCancelled, scenePhase == phase else { return }"))
        #expect(phase.contains("let sample = stablePlaybackCheckpointTime"))
        #expect(phase.contains("suspensionPosition = foregroundDeparture?.time ?? sample"))
        #expect(phase.contains("persistCurrentWatchProgress(at: suspensionPosition)"))
        #expect(phase.contains("departure.belongs(to: checkpoint, source: sourceRevision, positionRevision: positionRevision)"))
        #expect(phase.contains("&& !hasUnsettledSeekForAutomaticNext"))
        #expect(phase.contains("consultHistory: scope.tracksLocalViewing && !wasGuest"))
        #expect(phase.contains("currentPosition: { stablePlaybackCheckpointTime }"))
    }

    @Test func anUnreadableClockCannotCarryProgressToADifferentSourceOrSeek() throws {
        typealias Recovery = PlayerForegroundResumeRecovery
        let chapter = PlaybackCheckpointIdentity(streamID: "pack", episodeID: "S01E03", preparationID: UUID())
        let source = UUID(), position = UUID()
        let departure = try #require(Recovery.captureDeparture(previous: nil, wasActive: true, checkpoint: chapter,
            source: source, positionRevision: position, time: 83.75))
        #expect(Recovery.captureDeparture(previous: departure, wasActive: false, checkpoint: chapter,
            source: source, positionRevision: position, time: .nan) == departure)
        #expect(Recovery.captureDeparture(previous: departure, wasActive: false, checkpoint: chapter,
            source: UUID(), positionRevision: position, time: .nan) == nil)
        #expect(Recovery.captureDeparture(previous: departure, wasActive: false, checkpoint: chapter,
            source: source, positionRevision: UUID(), time: .infinity) == nil)
    }
}
