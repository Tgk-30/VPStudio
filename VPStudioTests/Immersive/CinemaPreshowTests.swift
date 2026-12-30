#if os(visionOS)
import Foundation
import Testing
@testable import VPStudio

@Suite("Cinema preshow", .serialized)
@MainActor
struct CinemaPreshowTests {
    private let source = NSObject()
    private let item = NSObject()

    private func ticket() -> CinemaPreshow.Ticket {
        .init(request: UUID(), player: ObjectIdentifier(source), item: ObjectIdentifier(item))
    }

    @Test func onlyAnExplicitCurrentCinemaChoiceCanSpendTheOpeningEarly() throws {
        for noteFirst in [true, false] {
            var intent = PlayerEnvironmentAutoOpenIntent()
            if noteFirst { intent.noteCinemaChoice(4) }
            #expect(intent.consumePreparedCinema(revision: 4) == nil)
            intent.queue()
            if !noteFirst {
                #expect(intent.consumePreparedCinema(revision: 4) == nil)
                intent.noteCinemaChoice(4)
            }
            #expect(intent.consumePreparedCinema(revision: 5) == nil)
            let request = intent.consumePreparedCinema(revision: 4)
            let issued = try #require(request)
            #expect(!intent.didReachStartupSuccess)
            #expect(intent.isCurrent(issued))
            let expanded = intent.beginPresentation(for: issued, kind: .nativeTheater)
            let opened = intent.beginPresentation(for: issued, kind: .appSpace)
            #expect(expanded && opened)
            intent.settled()
            intent.queue()
            intent.startupSucceeded()
            #expect(intent.consumeReadyRequestID() == nil)
            #expect(intent.consumePreparedCinema(revision: 4) == nil)
        }
    }

    @Test func explicitActionsAndLateReadsNeverStealPlay() {
        var intent = PlayerEnvironmentAutoOpenIntent()
        intent.queue()
        intent.noteCinemaChoice(1)
        intent.supersede()
        #expect(intent.consumePreparedCinema(revision: 1) == nil)
        var late = PlayerEnvironmentAutoOpenIntent()
        late.queue()
        late.startupSucceeded()
        late.noteCinemaChoice(2)
        #expect(!late.canPrepareCinema(revision: 2))
        #expect(late.consumeReadyRequestID() != nil)
    }

    @Test func preShowWaitsForTheMountedRoomAndItsLastLightUpdate() async {
        let gate = CinemaPreshow()
        let owner = ticket()
        gate.begin(owner)
        #expect(gate.ticket(for: nil) == nil)
        #expect(gate.ticket(for: ObjectIdentifier(item)) == nil)
        #expect(gate.ticket(for: ObjectIdentifier(source)) == owner)
        var samples = 0
        let result = await gate.waitForLights(owner) {
            samples += 1
            if samples == 2 { gate.didLoad(owner) { samples >= 4 } }
            return true
        }
        #expect(samples == 4)
        #expect(result == .settled)
        gate.finish(owner)
        #expect(gate.current == nil)
    }

    /// U61: the trace tells a hall that came late from a fade that ran long.
    @Test func theTraceSaysWhenTheHallCame() {
        let gate = CinemaPreshow()
        let retired = ticket(), owner = ticket(), start = ContinuousClock.now
        gate.begin(retired)
        gate.didLoad(retired) { true }
        gate.begin(owner)
        #expect(gate.hallReport(since: start) == "the hall had not come")
        gate.didLoad(retired) { true }
        #expect(gate.hallReport(since: start) == "the hall had not come")
        gate.didLoad(owner) { false }
        #expect(gate.hallReport(since: start - .seconds(1)).hasSuffix(" ms into the wait"))
        #expect(gate.hallReport(since: start + .seconds(60)).hasSuffix(" ms before the wait"))
    }

    @Test func priorRoomCannotReleaseOrCancelNewCueEvenWithReusedSource() async {
        let gate = CinemaPreshow()
        let retired = ticket(), next = ticket()
        gate.begin(retired)
        gate.didLoad(retired) { true }
        gate.begin(next)
        gate.finish(retired)
        gate.roomUnavailable(retired)
        gate.didLoad(retired) { true }
        #expect(await gate.waitForLights(retired, maximum: .zero) { true } == .interrupted)
        #expect(await gate.waitForLights(next, maximum: .zero) { true } == .expired)
        gate.didLoad(next) { true }
        #expect(await gate.waitForLights(next, maximum: .zero) { true } == .settled)
    }

    @Test func cancellationSpaceFailureAndMissingRoomAreBounded() async {
        let gate = CinemaPreshow()
        let owner = ticket()
        gate.begin(owner)
        #expect(await gate.waitForLights(owner, maximum: .milliseconds(1)) { true } == .expired)
        gate.didLoad(owner) { false }
        #expect(await gate.waitForLights(owner) { false } == .interrupted)
        let waiting = Task { @MainActor in await gate.waitForLights(owner) { true } }
        waiting.cancel()
        #expect(await waiting.value == .interrupted)
        gate.roomUnavailable(owner)
        #expect(await gate.waitForLights(owner) { true } == .unavailable)
    }

    @Test func lightLeavesTheScreenFirstAndComesBackUpTheAislesFirst() {
        let zones: [AsterLighting.Zone] = [.screenWall, .ceiling, .walls, .recliners, .aisles]
        let fractions = zones.map { $0.dimmedFraction(0.5) }
        #expect(fractions == [0.75, 0.625, 0.5, 0.375, 0.25])
        for zone in zones {
            var previous: Float = 0
            for i in 0...100 {
                let next = zone.dimmedFraction(Float(i) / 100)
                #expect(next >= previous && next <= 1)
                previous = next
            }
            #expect(previous == 1)
        }
    }

    @Test func reversingTheFadeDoesNotFlashAnySurface() {
        func light(_ requested: Bool) -> AsterLighting {
            .init(darkness: 0.8, ambient: 0.1, mode: .automatic, requested: requested,
                  ended: false, failed: false, reduceMotion: false)
        }
        let down = light(true), up = light(false)
        for tick in 0...99 {
            let before = down.level(from: 0, elapsed: Double(tick) / 60)
            let after = up.level(from: before, elapsed: 0)
            for zone in AsterLighting.Zone.allCases {
                #expect(down.tint(zone, at: before) == up.tint(zone, at: after))
            }
        }
    }
}
#endif
