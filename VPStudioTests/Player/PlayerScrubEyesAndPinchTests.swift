import Foundation
import Testing
@testable import VPStudio

/// The scrubber for eyes and pinch (owner, 2026-12-22): a pinch on the timeline moves playback
/// from where it is, not from the point looked at; the hand's distance from the timeline
/// chooses a finer rate; a pinch that never moves is still a tap on the point looked at.
/// These are the gesture's numbers. How the pinch and the gaze feel is a headset check.
@Suite("Scrubber for eyes and pinch")
struct PlayerScrubEyesAndPinchTests {
    private let source = UUID()

    /// Times come from fractions of the film (0.2 + 0.1 is not exactly 0.3): compare to a microsecond.
    private func near(_ time: TimeInterval?, _ expected: TimeInterval) -> Bool {
        guard let time else { return false }
        return abs(time - expected) < 0.000_001
    }

    /// Looking at 75% of a 100-second film and pinching, with playback at 0:20.
    private func drag(startX: Double = 300, playhead: TimeInterval = 20) throws -> PlayerScrubPolicy.DragSession {
        try #require(PlayerScrubPolicy.DragSession(source: source, startX: startX, width: 400, duration: 100, playhead: playhead))
    }

    @Test func aDragStartsAtThePlayheadNotAtThePointLookedAt() throws {
        var session = try drag()
        let still = session.preview(translationX: 0, velocityX: 0, chapters: [])?.time
        #expect(near(still, 20), "the pinch itself moved the playhead to \(String(describing: still))")
        let forward = session.preview(translationX: 40, velocityX: 500, chapters: [])?.time
        #expect(near(forward, 30), "\(String(describing: forward))")
        let backward = session.preview(translationX: -40, velocityX: -500, chapters: [])?.time
        #expect(near(backward, 10), "\(String(describing: backward))")
        let end = session.finish(source: source, startX: 300, translationX: -40, velocityX: -500, chapters: [])
        #expect(near(end?.time, 10), "\(String(describing: end?.time))")
    }

    @Test func aDragStopsAtTheEndsOfTheFilm() throws {
        var forward = try drag(playhead: 95)
        #expect(near(forward.preview(translationX: 200, velocityX: 900, chapters: [])?.time, 100))
        var backward = try drag(playhead: 5)
        #expect(near(backward.preview(translationX: -200, velocityX: -900, chapters: [])?.time, 0))
        // A playhead the clock reports outside the film still gives a usable start.
        var past = try drag(playhead: 250)
        #expect(near(past.preview(translationX: 0, velocityX: 0, chapters: [])?.time, 100))
        var unknown = try #require(PlayerScrubPolicy.DragSession(source: source, startX: 300, width: 400, duration: 100, playhead: .nan))
        #expect(near(unknown.preview(translationX: 0, velocityX: 0, chapters: [])?.time, 75), "no playhead: the contact point")
    }

    @Test func aPinchThatNeverMovesIsATapOnThePointLookedAt() throws {
        var tap = try drag()
        #expect(tap.isTap)
        #expect(tap.preview(translationX: 1, velocityX: 4, chapters: [], offsetY: -2)?.time ?? 0 < 21)
        #expect(tap.isTap)
        let chapters = [PlayerScrubPolicy.ChapterBoundary(startTime: 76, title: "Arrival")]
        let end = tap.finish(source: source, startX: 300, translationX: 3, velocityX: 0, chapters: chapters, offsetY: 5)
        #expect(end?.time == 76 && end?.snappedChapterTime == 76, "a tap goes to the point looked at, snapped to the chapter beside it")

        var moved = try drag()
        _ = moved.preview(translationX: PlayerScrubPolicy.tapSlop, velocityX: 500, chapters: [])
        #expect(!moved.isTap)
        // Coming back to the start does not turn a drag into a tap.
        let back = moved.finish(source: source, startX: 300, translationX: 0, velocityX: -500, chapters: [])
        #expect(near(back?.time, 20), "\(String(describing: back?.time))")

        var lifted = try drag()
        _ = lifted.preview(translationX: 0, velocityX: 0, chapters: [], offsetY: 40)
        #expect(!lifted.isTap, "a hand that moved up or down has dragged")
    }

    @Test func theHandsDistanceFromTheTimelineChoosesTheRate() {
        let rates: [(Double, Double)] = [(0, 1), (59.9, 1), (60, 0.5), (-60, 0.5), (139.9, 0.5), (140, 0.25),
                                         (-219.9, 0.25), (220, 0.1), (900, 0.1)]
        for (offset, rate) in rates {
            #expect(PlayerScrubPolicy.scrubRate(verticalOffset: offset) == rate, "\(offset)")
        }
        #expect(PlayerScrubPolicy.scrubRate(verticalOffset: .nan) == 1)
        #expect(PlayerScrubPolicy.scrubRate(verticalOffset: .infinity) == 1)
        // Each band is slower than the one before it.
        let bands = PlayerScrubPolicy.scrubRateBands.map(\.rate) + [PlayerScrubPolicy.finestScrubRate]
        #expect(zip(bands, bands.dropFirst()).allSatisfy { $0 > $1 } && bands.first == 1)
    }

    @Test func aFasterHandAndAFartherHandCombineAsTheSlowerOfTheTwo() throws {
        // 40 pt of a 400 pt timeline is 10 s at full rate.
        var half = try drag()
        #expect(near(half.preview(translationX: 40, velocityX: 500, chapters: [], offsetY: 100)?.time, 25))
        #expect(half.rate == 0.5)
        var slow = try drag()
        let slowTime = try #require(slow.preview(translationX: 40, velocityX: 10, chapters: [], offsetY: 100)?.time)
        #expect(abs(slowTime - 22.5) < 0.0001, "a slow hand already asks for a quarter: \(slowTime)")
        var fine = try drag()
        let fineTime = try #require(fine.preview(translationX: 40, velocityX: 10, chapters: [], offsetY: 300)?.time)
        #expect(abs(fineTime - 21) < 0.0001, "\(fineTime)")
        #expect(fine.rate == PlayerScrubPolicy.finestScrubRate)
    }

    @Test func changingTheRateNeverRescalesTheDistanceAlreadyTravelled() throws {
        var session = try drag()
        #expect(near(session.preview(translationX: 40, velocityX: 500, chapters: [])?.time, 30))
        // The hand rises into the half band and travels another 40 pt.
        #expect(near(session.preview(translationX: 80, velocityX: 500, chapters: [], offsetY: 100)?.time, 35))
        // Back at the timeline, the next 40 pt count in full again.
        let end = session.finish(source: source, startX: 300, translationX: 120, velocityX: 500, chapters: [], offsetY: 0)
        #expect(near(end?.time, 45), "\(String(describing: end?.time))")
    }

    @Test func theBubbleNamesOnlyASlowerRate() {
        #expect(PlayerScrubPolicy.scrubRateCaption(1) == nil)
        #expect(PlayerScrubPolicy.scrubRateCaption(0.5) == "Half speed")
        #expect(PlayerScrubPolicy.scrubRateCaption(0.25) == "Quarter speed")
        #expect(PlayerScrubPolicy.scrubRateCaption(PlayerScrubPolicy.finestScrubRate) == "Fine")
        #expect(PlayerScrubPolicy.scrubRateCaption(.nan) == nil)
    }

    /// The contact session (no playhead) is what it was: one rate rule, no tap, no distance.
    @Test func aContactSessionKeepsItsOneRule() throws {
        var contact = try #require(PlayerScrubPolicy.DragSession(source: source, startX: 300, width: 400, duration: 100))
        #expect(!contact.isTap)
        #expect(near(contact.preview(translationX: 40, velocityX: 500, chapters: [], offsetY: 300)?.time, 85))
        #expect(contact.rate == 1)
        #expect(near(contact.finish(source: source, startX: 300, translationX: 40, velocityX: 500, chapters: [])?.time, 85))
    }

    @Test func aRateOfOneLeavesTheOldArithmeticAlone() {
        for (increment, velocity) in [(40.0, 500.0), (40, 10), (-12, -79.9), (3, 80)] {
            let old = PlayerScrubPolicy.advanceScrubPercent(current: 0.5, incrementX: increment, velocityX: velocity, barWidth: 400)
            let same = PlayerScrubPolicy.advanceScrubPercent(current: 0.5, incrementX: increment, velocityX: velocity, barWidth: 400, rate: 1)
            #expect(old == same)
            let invalid = PlayerScrubPolicy.advanceScrubPercent(current: 0.5, incrementX: increment, velocityX: velocity, barWidth: 400, rate: .nan)
            #expect(old == invalid, "an unusable rate must not move the playhead differently")
        }
    }
}
