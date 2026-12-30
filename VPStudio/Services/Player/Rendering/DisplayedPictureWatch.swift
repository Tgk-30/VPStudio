import CoreVideo
import os
import QuartzCore

/// Whether a new picture has reached the screen since the last look, for the check for a frozen picture, which looks
/// four times a second through the whole film.
///
/// Asking the renderer which picture is on screen can be a question to another process. While a film plays as it
/// should, the look may rest: the question goes to the queue that feeds the renderer, twice a second at most, and
/// the main thread only picks up the answer. In any doubt the look asks on the spot, as it always did.
///
/// Every question has a round. A jump, another file, another screen or a question on the spot begins a new round, and
/// an answer from an older round counts for nothing: a picture from before a jump must not pass for its result.
@MainActor
final class DisplayedPictureWatch {
    typealias Question = () -> CVPixelBuffer?
    /// Takes a question and asks it, away from the main thread.
    typealias Taker = @Sendable (Question) -> Void

    /// Between two questions while new pictures keep coming.
    nonisolated static let rest: TimeInterval = 0.5
    /// No news for this long ends the rest, well before the 1.5 s after which a film counts as frozen.
    nonisolated static let patience: TimeInterval = 1.2

    private struct State {
        var probe = DisplayedPictureProbe()
        var round: UInt64 = 0
        /// When a look last had a new picture. nil: in doubt.
        var newsAt: TimeInterval?
        var isAsking = false
        /// The film's time when the question was asked that found a new picture.
        var news: TimeInterval?
    }
    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    /// Drops every open question. A given picture is the one that no longer counts as new.
    func reset(to picture: CVPixelBuffer? = nil) {
        state.withLockUnchecked { state in
            let round = state.round &+ 1
            state = State()
            state.round = round
            state.probe.reset(to: picture)
        }
    }

    /// Another renderer shows the film, or a jump begins with no picture up: open questions belong to what was before.
    /// The last picture stays the one to beat.
    func dropQuestions() {
        state.withLockUnchecked { state in
            let probe = state.probe, round = state.round &+ 1
            state = State(probe: probe, round: round)
        }
    }

    /// The film's time at which a picture not seen before was on screen; nil when there is none, or none yet.
    /// - Parameter askAway: hands the taker its question on the renderer's own queue.
    func look(at filmTime: TimeInterval, mayRest: Bool, now: TimeInterval = CACurrentMediaTime(),
              ask: Question, askAway: (@escaping Taker) -> Void) -> TimeInterval? {
        enum Step { case news(TimeInterval), wait, askAway(UInt64), askHere }
        let step: Step = state.withLockUnchecked { state in
            guard mayRest, let newsAt = state.newsAt, now - newsAt < Self.patience else {
                state.round &+= 1
                state.isAsking = false
                state.news = nil
                return .askHere
            }
            if let news = state.news {
                state.news = nil
                state.newsAt = now
                return .news(news)
            }
            guard !state.isAsking, now - newsAt >= Self.rest else { return .wait }
            state.isAsking = true
            return .askAway(state.round)
        }
        switch step {
        case .news(let time): return time
        case .wait: return nil
        case .askHere:
            let picture = MainThreadWork.timed(.picture, ask)
            return state.withLockUnchecked { state in
                let isNew = state.probe.poll(picture)
                state.newsAt = isNew ? now : nil
                return isNew ? filmTime : nil
            }
        case .askAway(let round):
            let state = state
            askAway { ask in
                let picture = MainThreadWork.timedAway(ask)
                state.withLockUnchecked { state in
                    guard state.round == round else { return }
                    state.isAsking = false
                    if state.probe.poll(picture) { state.news = filmTime } else { state.newsAt = nil }
                }
            }
            return nil
        }
    }
}

/// Remembers that a file has had a picture up, so that the renderer is not asked again.
struct ShownPictureMemory {
    private var hasShown = false

    /// The renderer takes a closed file's picture away a moment after the close. While the next file opens, that old
    /// picture can still answer yes: such a yes is given but not kept.
    mutating func answer(isReady: Bool, ask: () -> Bool) -> Bool {
        if hasShown { return true }
        let isShown = ask()
        hasShown = isShown && isReady
        return isShown
    }
}
