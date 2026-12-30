import Foundation
import Testing
#if os(visionOS)
import RealityKit
#endif
@testable import VPStudio

@Suite("Player tap admission")
@MainActor
struct PlayerTapAdmissionTests {
    #if os(visionOS)
    @Test func onlyTheCurrentCatcherCanToggleAfterTheRevealSettles() {
        let catcher = Entity()
        let controls = Entity()
        controls.name = catcher.name
        func admits(_ entity: Entity, _ current: Entity?, visible: Bool = true, now: Double = 101) -> Bool {
            ImmersiveControlsPolicy.shouldToggleControls(hit: entity, catcher: current, visible: visible,
                                                         revealedAt: 100, now: now)
        }
        #expect(!admits(controls, catcher))
        #expect(!admits(controls, catcher, visible: false))
        #expect(!admits(catcher, nil))
        #expect(!admits(catcher, catcher, now: 100.2))
        #expect(admits(catcher, catcher, visible: false, now: 100.2))
        #expect(admits(catcher, catcher))
    }
    #endif

    @Test func repeatedPlayDoesNotReplaceTheReadButAPresentedPauseWins() {
        for state: PlayerPlayPauseControlState in [.paused, .ended] {
            let source = UUID(), position = UUID()
            let pending = PlayerPendingPlay(action: state.action, position: position, source: source)
            #expect(pending.presentation(for: state).action == .pause)
            #expect(!pending.accepts(state.action))
            #expect(pending.owns(position: position, source: source))
            #expect(pending.accepts(.pause))
            #expect(!pending.owns(position: UUID(), source: source))
            #expect(!pending.owns(position: position, source: UUID()))
            #expect(pending.presentation(for: .failed) == .failed)
        }
    }

    @Test(arguments: [PlayerPlayPauseControlAction.play, .pause])
    func savedModeReadOnlyLosesOwnershipToALaterPause(second: PlayerPlayPauseControlAction) async throws {
        let source = UUID()
        var position = UUID()
        let request = PlayerPendingPlay(action: .play, position: position, source: source)
        var reads = 0
        do {
            let mode = try await PlayerPlaybackEngineRoute.resolvePlaybackMode(retained: nil,
                ownsRequest: { request.owns(position: position, source: source) }) {
                reads += 1
                await Task.yield()
                if request.accepts(second) { position = UUID() }
                return .ksPlayerDirect
            }
            #expect(second == .play && mode == .ksPlayerDirect)
        } catch is CancellationError {
            #expect(second == .pause)
        }
        #expect(reads == 1)
    }

    @Test func hidingChromeKeepsOnlyTheEligibleDockMounted() {
        for locked in [false, true] {
            for closing in [false, true] {
                for ready in [false, true] {
                    #expect(PlayerChromeLayoutPolicy.mountsDock(visible: false, ready: ready, locked: locked,
                        closing: closing) == (ready && !locked && !closing))
                }
            }
        }
    }

    @Test func seekAvailabilityOnlyChangesAtCaseBoundaries() {
        let ticks: [PlayerRelativeSeekDecision] = [.unavailable, .atBeginning, .seek(10), .seek(11),
            .seek(12), .atEnd, .atEnd, .seek(12), .unavailable]
        let changes = zip(ticks, ticks.dropFirst()).filter { $0.availability != $1.availability }
        #expect(changes.count == 5)
        #expect(ticks[2].target != ticks[3].target)
    }

    @Test func scrubTargetDoesNotExtendTowardPlay() {
        #expect(PlayerChromeLayoutPolicy.timelineHitInsetBottom == 0)
        #expect(PlayerCinematicChromePolicy.progressHitHeight + PlayerChromeLayoutPolicy.timelineHitInsetTop >= VPSpace.minTapTarget)
    }
}
