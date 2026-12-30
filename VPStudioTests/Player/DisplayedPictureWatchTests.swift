import CoreVideo
import Foundation
import os
import Testing
@testable import VPStudio

/// The check for a frozen picture asks which picture is on screen all through a film. While the film plays well it must
/// not ask on the main thread, and an answer must never pass off an old picture as a new one.
@Suite("Displayed picture watch")
@MainActor
struct DisplayedPictureWatchTests {
    /// A screen without a renderer: hands out what it is told to, and writes down who asked.
    private final class Screen: @unchecked Sendable {
        private struct State { var picture: CVPixelBuffer?; var main = 0, away = 0 }
        private let state = OSAllocatedUnfairLock(uncheckedState: State())
        /// Closed: a question away from the main thread waits here with its answer already in hand.
        let gate = DispatchSemaphore(value: 1)
        let answered = DispatchSemaphore(value: 0)

        func show(_ picture: CVPixelBuffer?) { state.withLockUnchecked { $0.picture = picture } }
        var asked: (main: Int, away: Int) { state.withLockUnchecked { ($0.main, $0.away) } }

        /// The renderer's own queue.
        private let queue = DispatchQueue(label: "test.screen")
        func askAway(_ take: @escaping DisplayedPictureWatch.Taker) { queue.async { [self] in take(question) } }
        /// Lets every question that is under way finish.
        func drain() { queue.sync {} }

        func question() -> CVPixelBuffer? {
            let isMain = Thread.isMainThread
            let picture = state.withLockUnchecked { state -> CVPixelBuffer? in
                if isMain { state.main += 1 } else { state.away += 1 }
                return state.picture
            }
            if !isMain { answered.signal(); gate.wait(); gate.signal() }
            return picture
        }
    }

    private static func picture() -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 16, 16, kCVPixelFormatType_32BGRA,
            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
        return buffer!
    }

    @Test func aFilmThatPlaysWellIsNotAskedAboutOnTheMainThread() {
        let watch = DisplayedPictureWatch(), screen = Screen()
        var now = 50.0, news = 0, longestSilence = 0, silence = 0
        for look in 0..<80 {   // 20 s of a look every quarter second
            screen.show(Self.picture())
            let seen = watch.look(at: Double(look) / 4, mayRest: look > 0, now: now, ask: screen.question, askAway: screen.askAway)
            screen.drain()
            if seen == nil { silence += 1 } else { news += 1; silence = 0 }
            longestSilence = max(longestSilence, silence)
            now += 0.25
        }
        #expect(screen.asked.main == 1, "only the first look asks on the spot: \(screen.asked.main)")
        #expect((20...30).contains(screen.asked.away), "less than twice a second: \(screen.asked.away) in 20 s")
        #expect(news >= 20 && longestSilence <= 3, "a playing film must keep counting as playing: \(news), \(longestSilence)")
    }

    @Test func aFrozenPictureIsAskedAboutOnTheSpotAgain() {
        let watch = DisplayedPictureWatch(), screen = Screen()
        screen.show(Self.picture())
        #expect(watch.look(at: 0, mayRest: true, now: 10, ask: screen.question, askAway: screen.askAway) == 0)
        var lastNews = 10.0
        for look in 1...12 {
            let now = 10 + Double(look) / 4
            if watch.look(at: now, mayRest: true, now: now, ask: screen.question, askAway: screen.askAway) != nil { lastNews = now }
            screen.drain()
        }
        #expect(lastNews == 10, "one picture must not be new twice")
        #expect(screen.asked.main == 11, "in doubt every look asks for itself: \(screen.asked.main)")
        screen.show(Self.picture())
        #expect(watch.look(at: 14, mayRest: true, now: 14, ask: screen.question, askAway: screen.askAway) == 14, "and sees the next picture at once")
    }

    /// The renderer does not answer at all: the look must not go on resting.
    @Test func aSilentRendererEndsTheRest() throws {
        let watch = DisplayedPictureWatch(), screen = Screen()
        screen.show(Self.picture())
        _ = watch.look(at: 0, mayRest: true, now: 10, ask: screen.question, askAway: screen.askAway)
        screen.gate.wait()
        var isOpen = false
        defer { if !isOpen { screen.gate.signal() } }
        #expect(watch.look(at: 0.5, mayRest: true, now: 10.5, ask: screen.question, askAway: screen.askAway) == nil)
        try #require(screen.answered.wait(timeout: .now() + 5) == .success, "nobody asked away from the main thread")
        #expect(watch.look(at: 1, mayRest: true, now: 11, ask: screen.question, askAway: screen.askAway) == nil)
        #expect(screen.asked.main == 1 && screen.asked.away == 1, "one question at a time")
        screen.show(Self.picture())
        #expect(watch.look(at: 1.25, mayRest: true, now: 11.25, ask: screen.question, askAway: screen.askAway) == 1.25)
        #expect(screen.asked.main == 2)
        screen.gate.signal(); isOpen = true
        screen.drain()
        #expect(screen.asked.away == 1, "a second question was waiting behind the first")
        // The late answer holds an older picture than the one just seen. It must not come out as news.
        #expect(watch.look(at: 1.5, mayRest: true, now: 11.5, ask: screen.question, askAway: screen.askAway) == nil)
    }

    /// A jump begins while a question is under way. Its answer shows the film from before the jump.
    @Test(arguments: ["jump", "file", "screen"]) func anAnswerFromBeforeAChangeCountsForNothing(change: String) throws {
        let watch = DisplayedPictureWatch(), screen = Screen()
        let before = Self.picture()
        screen.show(before)
        _ = watch.look(at: 0, mayRest: true, now: 10, ask: screen.question, askAway: screen.askAway)
        screen.show(Self.picture())
        screen.gate.wait()
        var isOpen = false
        defer { if !isOpen { screen.gate.signal() } }
        #expect(watch.look(at: 0.5, mayRest: true, now: 10.5, ask: screen.question, askAway: screen.askAway) == nil)
        try #require(screen.answered.wait(timeout: .now() + 5) == .success, "nobody asked away from the main thread")
        switch change {
        case "jump": watch.reset(to: before)
        case "file": watch.reset()
        default: watch.dropQuestions()
        }
        screen.gate.signal(); isOpen = true
        screen.drain()
        // Had the answer counted, this same picture would now be an old one: the next look would miss it.
        #expect(watch.look(at: 90, mayRest: true, now: 10.75, ask: screen.question, askAway: screen.askAway) == 90, "the late answer was taken in")
        #expect(screen.asked.main == 2, "after a change the look asks on the spot")
    }

    @Test func newsCarriesTheFilmsTimeOfTheQuestion() {
        let watch = DisplayedPictureWatch(), screen = Screen()
        screen.show(Self.picture())
        _ = watch.look(at: 0, mayRest: true, now: 10, ask: screen.question, askAway: screen.askAway)
        screen.show(Self.picture())
        _ = watch.look(at: 0.5, mayRest: true, now: 10.5, ask: screen.question, askAway: screen.askAway)
        screen.drain()
        #expect(watch.look(at: 0.75, mayRest: true, now: 10.75, ask: screen.question, askAway: screen.askAway) == 0.5)
    }

    /// Opening, a held place after a jump, "buffering": whoever may not rest gets an answer in the same call.
    @Test func whoeverMayNotRestIsAnsweredAtOnce() {
        let watch = DisplayedPictureWatch(), screen = Screen()
        for look in 0..<6 {
            screen.show(Self.picture())
            #expect(watch.look(at: Double(look), mayRest: false, now: 10 + Double(look) / 100, ask: screen.question, askAway: screen.askAway) == Double(look))
        }
        #expect(screen.asked.main == 6 && screen.asked.away == 0)
    }

    /// The player asks four times a second whether there has been a picture at all.
    @Test func aPictureOnceSeenIsNotAskedForAgain() {
        var memory = ShownPictureMemory(), asked = 0
        let first = memory.answer(isReady: true) { asked += 1; return false }
        let later = (0..<40).map { _ in memory.answer(isReady: true) { asked += 1; return true } }
        #expect(!first && later.allSatisfy(\.self))
        #expect(asked == 2, "\(asked) questions")
    }

    /// The same film is opened again in place and the old picture is still up for a moment. Its yes must not last for the
    /// whole opening: the player would stop showing the place the film opens at.
    @Test func theLastFilesPictureIsNotRememberedWhileTheNextOneOpens() {
        var memory = ShownPictureMemory()
        // The old picture, then none, then the film's own, which stays remembered.
        let answers = [(false, true), (false, false), (true, true), (true, false)].map { step in
            memory.answer(isReady: step.0) { step.1 }
        }
        #expect(answers == [true, false, true, true])
    }
}
