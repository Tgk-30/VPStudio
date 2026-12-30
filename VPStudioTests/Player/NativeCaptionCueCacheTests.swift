#if os(visionOS)
import CoreMedia
import Testing
@testable import VPStudio

@Suite("Native caption recovery uses actual cue intervals")
@MainActor
struct NativeCaptionCueCacheTests {
    private func time(_ value: Double) -> CMTime { CMTime(seconds: value, preferredTimescale: 60_000) }

    @Test(arguments: [false, true])
    func pairsEitherCallbackOrderAtTheNormalizedItemTime(timingFirst: Bool) {
        var cache = NativeCaptionCueCache()
        if timingFirst { cache.receive(duration: time(10), at: time(50)) }
        cache.receive(text: "English cue 6", at: time(50))
        if !timingFirst { cache.receive(duration: time(10), at: time(50)) }
        #expect(cache.text(at: time(59.555)) == "English cue 6")
        #expect(cache.text(at: time(49.999)) == nil)
        #expect(cache.text(at: time(60)) == nil)
        #expect(cache.count == 1)
    }

    @Test func doesNotGuessAnEndFromTextOrFromTheFollowingCue() {
        var cache = NativeCaptionCueCache()
        cache.receive(text: "Previous", at: time(50))
        cache.receive(text: "Next", at: time(60))
        #expect(cache.text(at: time(59.555)) == nil)
        cache.receive(duration: time(10), at: time(60))
        #expect(cache.text(at: time(59.555)) == nil)
        #expect(cache.text(at: time(60)) == "Next")
    }

    @Test func rationallyEqualTimesPairWithoutFloatingPointOrSamplePTSOffsets() {
        var cache = NativeCaptionCueCache()
        cache.receive(text: "Cue", at: CMTime(value: 50, timescale: 1))
        cache.receive(duration: CMTime(value: 900_000, timescale: 90_000), at: CMTime(value: 4_500_000, timescale: 90_000))
        #expect(cache.text(at: time(50)) == "Cue")
        #expect(cache.text(at: time(59.999)) == "Cue")
        #expect(cache.text(at: time(60)) == nil)
    }

    @Test func unrelatedCallbackTimesNeverPair() {
        var cache = NativeCaptionCueCache()
        cache.receive(text: "Cue", at: time(50))
        cache.receive(duration: time(10), at: time(50.083))
        #expect(cache.count == 0)
    }

    @Test func flushDropsUnpairedDataButKeepsProvedIntervalsForBackwardSeek() {
        var cache = NativeCaptionCueCache()
        cache.receive(text: "Cue 6", at: time(50))
        cache.receive(duration: time(10), at: time(50))
        cache.receive(text: "Unpaired", at: time(60))
        cache.flushPending()
        cache.receive(duration: time(10), at: time(60))
        #expect(cache.text(at: time(59.555)) == "Cue 6")
        #expect(cache.text(at: time(60)) == nil)
        cache = NativeCaptionCueCache()
        #expect(cache.text(at: time(59.555)) == nil)
    }

    @Test func invalidDurationsAndTimesNeverBecomeVisible() {
        for invalid in [CMTime.invalid, .indefinite, .positiveInfinity, .negativeInfinity, time(-1), CMTime(value: 1, timescale: 1, flags: .valid, epoch: 1)] {
            var cache = NativeCaptionCueCache()
            cache.receive(text: "Cue", at: time(50))
            cache.receive(duration: invalid, at: time(50))
            cache.receive(duration: time(10), at: invalid)
            cache.receive(text: "Invalid", at: invalid)
            #expect(cache.count == 0)
            #expect(cache.text(at: invalid) == nil)
        }
        var cache = NativeCaptionCueCache()
        cache.receive(text: "Cue", at: time(50))
        cache.receive(duration: .zero, at: time(50))
        #expect(cache.count == 0)
    }

    @Test func duplicateCuesAreIdempotentButOverlappingOrContradictoryCuesDisableRecovery() {
        var cache = NativeCaptionCueCache()
        for _ in 0..<3 {
            cache.receive(text: "Cue", at: time(50))
            cache.receive(duration: time(10), at: time(50))
        }
        #expect(cache.count == 1 && !cache.isAmbiguous)
        cache.receive(text: "Different", at: time(55))
        cache.receive(duration: time(10), at: time(55))
        #expect(cache.isAmbiguous && cache.count == 0 && cache.retainedBytes == 0)
        cache.receive(text: "Later", at: time(70))
        cache.receive(duration: time(10), at: time(70))
        #expect(cache.text(at: time(75)) == nil)
    }

    @Test func clippedRedeliveryWithTheSameActualEndDoesNotInvalidateTheKnownCue() {
        var cache = NativeCaptionCueCache()
        let end = time(40)
        cache.receive(text: "Cue 8", at: time(35))
        cache.receive(duration: time(5), at: time(35))
        let clipped = CMTime(value: 35_048_793_654, timescale: 1_000_000_000)
        cache.receive(text: "Cue 8", at: clipped)
        cache.receive(duration: CMTimeSubtract(end, clipped), at: clipped)
        #expect(!cache.isAmbiguous && cache.count == 1)
        #expect(cache.text(at: time(35)) == "Cue 8" && cache.text(at: time(39.99)) == "Cue 8")
        #expect(cache.text(at: end) == nil)
    }

    @Test func anEarlierActualRedeliveryMayExpandOnlyTheProvedPartOfTheSameCue() {
        var cache = NativeCaptionCueCache()
        cache.receive(text: "Cue", at: time(37))
        cache.receive(duration: time(3), at: time(37))
        #expect(cache.text(at: time(36)) == nil)
        cache.receive(text: "Cue", at: time(35))
        cache.receive(duration: time(5), at: time(35))
        #expect(!cache.isAmbiguous && cache.count == 1)
        #expect(cache.text(at: time(35)) == "Cue" && cache.text(at: time(40)) == nil)
    }

    @Test func sameWordsWaitingForTheirOwnTimingCannotExtendAKnownCueEnd() {
        var cache = NativeCaptionCueCache()
        cache.receive(text: "Cue", at: time(35))
        cache.receive(text: "Cue", at: time(35.25))
        cache.receive(duration: time(5), at: time(35))
        #expect(!cache.isAmbiguous && cache.text(at: time(39.9)) == "Cue")
        cache.receive(duration: time(4.75), at: time(35.25))
        #expect(!cache.isAmbiguous && cache.count == 1 && cache.text(at: time(40)) == nil)
        cache.receive(text: "Cue", at: time(36))
        cache.receive(duration: time(5), at: time(36))
        #expect(cache.isAmbiguous && cache.text(at: time(40.5)) == nil)
    }

    @Test func aSingleRedeliveryCannotMergeMultipleAuthoredIntervalsEvenWithIdenticalWords() {
        var cache = NativeCaptionCueCache()
        for start in [35.0, 40.0] {
            cache.receive(text: "Cue", at: time(start))
            cache.receive(duration: time(5), at: time(start))
        }
        cache.receive(text: "Cue", at: time(37))
        cache.receive(duration: time(8), at: time(37))
        #expect(cache.isAmbiguous && cache.text(at: time(39)) == nil)
    }

    @Test func boundsCueCountAndUTF8BytesIndependently() {
        var cache = NativeCaptionCueCache()
        for index in 0..<100 {
            cache.receive(text: "Cue \(index)", at: time(Double(index)))
            cache.receive(duration: time(1), at: time(Double(index)))
        }
        #expect(cache.count == 64 && cache.text(at: .zero) == nil)
        #expect(cache.text(at: time(99.5)) == "Cue 99")
        cache = NativeCaptionCueCache()
        let text = String(repeating: "😀", count: 8_192)
        for index in 0..<100 {
            cache.receive(text: text, at: time(Double(index)))
            cache.receive(duration: time(1), at: time(Double(index)))
        }
        #expect(cache.count == 8 && cache.retainedBytes == 262_144)
        cache.receive(text: text + "x", at: time(101))
        cache.receive(duration: time(1), at: time(101))
        #expect(cache.count == 8)
    }

    @Test func pendingCallbacksAreBoundedAndCannotBridgeAnOldUnpairedCue() {
        var cache = NativeCaptionCueCache()
        for index in 0..<100 { cache.receive(text: "Cue \(index)", at: time(Double(index))) }
        cache.receive(duration: time(1), at: .zero)
        #expect(cache.count == 0)
        cache.receive(duration: time(1), at: time(99))
        #expect(cache.text(at: time(99.5)) == "Cue 99")
    }

    @Test(arguments: [50.0, 55.0])
    func newActualTextImmediatelyInvalidatesConflictingRecoveryBeforeItsTimingArrives(start: Double) {
        var cache = NativeCaptionCueCache()
        cache.receive(text: "Old", at: time(50))
        cache.receive(duration: time(10), at: time(50))
        cache.receive(text: "New combined active cue", at: time(start))
        #expect(cache.isAmbiguous && cache.text(at: time(56)) == nil)
        cache.receive(duration: time(10), at: time(start))
        #expect(cache.text(at: time(56)) == nil)
    }

    @Test func explicitClearCannotResurrectAnEarlierCueWithContradictoryBounds() {
        var cache = NativeCaptionCueCache()
        cache.receive(text: "Old", at: time(50))
        cache.receive(duration: time(10), at: time(50))
        cache.receiveClear(at: time(55))
        #expect(cache.isAmbiguous && cache.text(at: time(56)) == nil)
    }

    @Test func clearingAtTheActualEndDoesNotInvalidatePriorConfirmedIntervals() {
        var cache = NativeCaptionCueCache()
        cache.receive(text: "Cue", at: time(50))
        cache.receive(duration: time(10), at: time(50))
        cache.receiveClear(at: time(60))
        #expect(!cache.isAmbiguous && cache.text(at: time(59.555)) == "Cue")
        #expect(cache.text(at: time(60)) == nil)
    }

    @Test(arguments: [[0, 1, 2, 3], [0, 2, 1, 3], [0, 2, 3, 1], [2, 0, 1, 3], [2, 0, 3, 1], [2, 3, 0, 1]], [55.0, 60.0])
    func orderedTextAndTimingOutputsCannotResurrectOldTextWhileEitherOutputIsDelayed(order: [Int], secondStart: Double) {
        var cache = NativeCaptionCueCache()
        var newTextSeen = false
        for event in order {
            switch event {
            case 0: cache.receive(text: "Old", at: time(50))
            case 1:
                newTextSeen = true
                cache.receive(text: "New", at: time(secondStart))
            case 2: cache.receive(duration: time(10), at: time(50))
            default: cache.receive(duration: time(10), at: time(secondStart))
            }
            if newTextSeen, secondStart == 55 { #expect(cache.text(at: time(56)) != "Old") }
        }
        if secondStart == 55 {
            #expect(cache.isAmbiguous && cache.text(at: time(56)) == nil)
        } else {
            #expect(!cache.isAmbiguous && cache.text(at: time(56)) == "Old")
            #expect(cache.text(at: time(65)) == "New")
        }
    }
}
#endif
