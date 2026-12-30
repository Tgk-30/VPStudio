import Foundation

/// Only the starts immediately before and after a contact can win a snap.
/// Unordered callers can still supply the full list.
protocol PlayerScrubChapterLookup {
    func chapterCandidates(near time: TimeInterval) -> [PlayerScrubPolicy.ChapterBoundary]
}

extension Array: PlayerScrubChapterLookup where Element == PlayerScrubPolicy.ChapterBoundary {
    func chapterCandidates(near time: TimeInterval) -> [Element] { self }
}

/// Pure-value policy governing scrub/seek behavior in the progress bar.
///
/// All thresholds and formatting decisions are testable constants and
/// static functions — the SwiftUI views call these rather than embedding
/// magic numbers directly.
enum PlayerScrubPolicy {

    // MARK: - Chapter Snap

    /// How close (as a fraction of total duration) the scrub position must
    /// be to a chapter boundary before we show a snap indicator.
    static let chapterSnapThresholdFraction: Double = 0.008

    /// Minimum absolute distance in seconds for snap detection.
    /// Prevents false snaps on very long content.
    static let chapterSnapMinimumSeconds: TimeInterval = 2.0

    /// Maximum absolute distance in seconds for snap detection.
    /// Prevents false snaps on very short content.
    static let chapterSnapMaximumSeconds: TimeInterval = 12.0

    /// Returns the chapter boundary time the scrub position is near,
    /// or `nil` if it is not close enough to any.
    static func nearestChapterSnap(
        scrubTime: TimeInterval,
        chapters: some PlayerScrubChapterLookup,
        duration: TimeInterval
    ) -> TimeInterval? {
        guard duration.isFinite, duration > 0, scrubTime.isFinite else { return nil }
        let threshold = chapterSnapDistance(duration: duration)
        var bestMatch: (chapter: ChapterBoundary, distance: TimeInterval)?
        for chapter in chapters.chapterCandidates(near: scrubTime) where chapter.startTime > 0 && chapter.startTime < duration {
            let distance = abs(scrubTime - chapter.startTime)
            guard distance <= threshold else { continue }
            if let currentBest = bestMatch {
                guard distance < currentBest.distance
                    || (distance == currentBest.distance && chapter.startTime < currentBest.chapter.startTime) else {
                    continue
                }
            }
            if distance.isFinite {
                bestMatch = (chapter, distance)
            }
        }
        return bestMatch?.chapter.startTime
    }

    /// Computes the snap distance in seconds, clamped between the min/max.
    static func chapterSnapDistance(duration: TimeInterval) -> TimeInterval {
        guard duration > 0 else { return chapterSnapMinimumSeconds }
        let proportional = duration * chapterSnapThresholdFraction
        return max(chapterSnapMinimumSeconds, min(chapterSnapMaximumSeconds, proportional))
    }

    // MARK: - Fine vs Coarse Scrubbing

    /// Points-per-second drag velocity below which scrubbing is "fine".
    static let fineScrubVelocityThreshold: Double = 80.0

    /// In fine mode, the drag delta is scaled by this factor.
    static let fineScrubScale: Double = 0.25

    /// Determines the effective percent delta for a drag translation,
    /// taking drag velocity into account.
    ///
    /// - Parameters:
    ///   - translationX: Horizontal drag translation in points.
    ///   - velocityX: Horizontal drag velocity in points/second.
    ///   - barWidth: Width of the progress bar in points.
    /// - Returns: A percent delta (may be negative) to apply to the scrub position.
    static func scrubPercentDelta(
        translationX: Double,
        velocityX: Double,
        barWidth: Double
    ) -> Double {
        guard barWidth.isFinite, barWidth > 0,
              translationX.isFinite,
              velocityX.isFinite else {
            return 0
        }
        let rawDelta = translationX / barWidth
        if abs(velocityX) < fineScrubVelocityThreshold {
            return rawDelta * fineScrubScale
        }
        return rawDelta
    }

    // MARK: - Scrub Resolution

    /// The resolved outcome of a scrub position: the time to display and commit,
    /// plus the chapter boundary it snapped to, if any.
    struct ScrubResolution: Equatable, Sendable {
        let time: TimeInterval
        let snappedChapterTime: TimeInterval?

        var isSnapped: Bool { snappedChapterTime != nil }
    }

    /// Resolves an unsnapped `0...1` scrub fraction into the time to show and
    /// commit, snapping to a nearby chapter boundary when one is in range.
    ///
    /// The caller keeps the *unsnapped* fraction as its drag anchor, so snapping
    /// is magnetic rather than sticky — continuing the drag resumes from where
    /// the finger actually is instead of from the boundary.
    static func resolveScrub(
        percent: Double,
        chapters: some PlayerScrubChapterLookup,
        duration: TimeInterval
    ) -> ScrubResolution {
        guard percent.isFinite, duration.isFinite, duration > 0 else {
            return ScrubResolution(time: 0, snappedChapterTime: nil)
        }
        let fraction = max(0, min(1, percent))
        let rawTime = duration * fraction
        // An explicit edge gesture must be able to reach the very beginning
        // or end, even with a chapter marker close to that edge.
        guard fraction > 0, fraction < 1 else {
            return ScrubResolution(time: rawTime, snappedChapterTime: nil)
        }
        if let snap = nearestChapterSnap(
            scrubTime: rawTime,
            chapters: chapters,
            duration: duration
        ) {
            return ScrubResolution(time: snap, snappedChapterTime: snap)
        }
        return ScrubResolution(time: rawTime, snappedChapterTime: nil)
    }

    /// Advances an unsnapped scrub fraction by a single drag increment, applying
    /// the velocity-based fine-scrub scale.
    ///
    /// Increments are used rather than the gesture's cumulative translation:
    /// scaling the cumulative value would retroactively rescale the distance
    /// already travelled whenever drag speed crossed the fine/coarse threshold,
    /// making the knob jump mid-drag.
    static func advanceScrubPercent(
        current: Double,
        incrementX: Double,
        velocityX: Double,
        barWidth: Double,
        rate: Double = 1
    ) -> Double {
        guard current.isFinite else { return 0 }
        let delta = scrubPercentDelta(
            translationX: incrementX,
            velocityX: velocityX,
            barWidth: barWidth
        )
        // The slower of the two requests wins: a slow hand already asks for a quarter, and a
        // hand held away from the timeline asks for its band's rate.
        let fine = abs(velocityX) < fineScrubVelocityThreshold ? fineScrubScale : 1
        let scale = rate.isFinite && rate > 0 && rate < fine ? rate / fine : 1
        return max(0, min(1, current + delta * scale))
    }

    // MARK: - Eyes and pinch: relative drags, a rate by distance, taps

    /// How far the hand has moved up or down from where the pinch began, in points, and the
    /// share of its sideways travel that then moves the playhead. Moving the hand away from the
    /// timeline is the deliberate way to ask for precision: it needs no second control and the
    /// eyes can stay on the picture.
    static let scrubRateBands: [(distance: Double, rate: Double)] = [(60, 1), (140, 0.5), (220, 0.25)]
    /// The rate beyond the last band.
    static let finestScrubRate: Double = 0.1

    static func scrubRate(verticalOffset: Double) -> Double {
        guard verticalOffset.isFinite else { return 1 }
        let distance = abs(verticalOffset)
        return scrubRateBands.first { distance < $0.distance }?.rate ?? finestScrubRate
    }

    /// The words the time bubble shows while a slower rate is in force; nil at full rate.
    static func scrubRateCaption(_ rate: Double) -> String? {
        guard rate.isFinite, rate < 1 else { return nil }
        if rate >= 0.5 { return String(localized: "Half speed") }
        if rate >= 0.25 { return String(localized: "Quarter speed") }
        return String(localized: "Fine")
    }

    /// A pinch whose hand moved less than this on both axes never dragged: it is a tap.
    static let tapSlop: Double = 8

    /// Converts a resolved scrub time back into the fraction to commit, so a
    /// snapped seek lands on the chapter boundary rather than the raw finger
    /// position.
    static func commitPercent(for time: TimeInterval, duration: TimeInterval) -> Double {
        guard time.isFinite, duration.isFinite, duration > 0 else { return 0 }
        return max(0, min(1, time / duration))
    }

    // MARK: - One gesture, one source

    struct DragSession {
        let id = UUID()
        private let source: UUID
        private let startX: Double
        private var width: Double
        private var duration: TimeInterval
        private var percent: Double
        private var lastTranslationX = 0.0
        private var ended = false
        /// The drag began at the playhead, not at the contact point.
        private let relative: Bool
        /// The furthest the hand has been from where the pinch began, on either axis.
        private var travel = 0.0
        /// The rate asked for by the hand's distance from the timeline (1 at full rate).
        private(set) var rate = 1.0

        /// With `playhead` (elapsed seconds on this timeline) the session starts where playback
        /// is and the drag moves it from there: looking at one point of the timeline and
        /// pinching does not pull the playhead to that point. A pinch that never moves is a
        /// tap, and a tap still goes to the point that was looked at (see `finish`).
        /// Without `playhead` the session starts at the contact point.
        init?(source: UUID, startX: Double, width: Double, duration: TimeInterval, playhead: TimeInterval? = nil) {
            guard startX.isFinite, width.isFinite, width > 0, duration.isFinite, duration > 0 else { return nil }
            self.source = source
            self.startX = startX
            self.width = width
            self.duration = duration
            if let playhead, playhead.isFinite {
                relative = true
                percent = max(0, min(1, playhead / duration))
            } else {
                relative = false
                percent = max(0, min(1, startX / width))
            }
        }

        /// A relative drag that has not left its starting point yet.
        var isTap: Bool { relative && travel < tapSlop }

        func owns(source: UUID, startX: Double) -> Bool {
            !ended && self.source == source && self.startX == startX
        }

        func canDiscardAfterReset(_ resetID: UUID, source: UUID, contactActive: Bool) -> Bool {
            !ended && !contactActive && id == resetID && self.source == source
        }

        mutating func adoptTimeline(width: Double, duration: TimeInterval) -> Bool {
            guard !ended, width.isFinite, width > 0, duration.isFinite, duration > 0 else { return false }
            // Keep the selected timestamp, not its old fraction of the
            // movie. Only later drag increments use the new rail width.
            if duration != self.duration {
                let elapsed = percent * self.duration
                percent = min(elapsed, duration) / duration
            }
            self.width = width
            self.duration = duration
            return true
        }

        func resolution(chapters: some PlayerScrubChapterLookup) -> ScrubResolution {
            resolveScrub(percent: percent, chapters: chapters, duration: duration)
        }

        /// `offsetY` is how far the hand is above or below where the pinch began.
        mutating func preview(translationX: Double, velocityX: Double, chapters: some PlayerScrubChapterLookup,
                              offsetY: Double = 0) -> ScrubResolution? {
            guard !ended, translationX.isFinite, velocityX.isFinite else { return nil }
            let increment = translationX - lastTranslationX
            guard increment.isFinite else { return nil }
            lastTranslationX = translationX
            if offsetY.isFinite { travel = max(travel, abs(translationX), abs(offsetY)) }
            // The rate by distance belongs to a relative drag; a contact drag keeps its one rule.
            rate = relative ? scrubRate(verticalOffset: offsetY) : 1
            percent = advanceScrubPercent(current: percent, incrementX: increment, velocityX: velocityX,
                                          barWidth: width, rate: rate)
            return resolution(chapters: chapters)
        }

        mutating func finish(
            source: UUID, startX: Double, translationX: Double, velocityX: Double, chapters: some PlayerScrubChapterLookup,
            offsetY: Double = 0
        ) -> ScrubResolution? {
            guard owns(source: source, startX: startX) else { return nil }
            defer { ended = true }
            // The platform can deliver a later translation in onEnded than
            // in the last onChanged. Apply precisely that last increment.
            guard let dragged = preview(translationX: translationX, velocityX: velocityX, chapters: chapters,
                                        offsetY: offsetY) else { return nil }
            // A tap keeps its contact point: the point looked at, snapped like any other.
            guard isTap else { return dragged }
            return resolveScrub(percent: startX / width, chapters: chapters, duration: duration)
        }
    }

    // MARK: - Preview Label

    /// Format string for the floating scrub preview label.
    /// Delegates to the standard `formattedDuration` extension.
    static func previewLabel(for time: TimeInterval) -> String {
        time.formattedDuration
    }

    /// Returns the chapter title at the given time, if any.
    static func previewChapterTitle(
        at time: TimeInterval,
        chapters: some PlayerScrubChapterLookup
    ) -> String? {
        guard time.isFinite else { return nil }
        return chapters.chapterCandidates(near: time).lazy
            .filter { $0.startTime <= time }
            .max(by: { $0.startTime < $1.startTime })?
            .title
    }

    // MARK: - Supporting Types

    /// A lightweight chapter boundary for policy calculations, avoiding
    /// a hard dependency on VPPlayerEngine.ChapterInfo in this file.
    struct ChapterBoundary: Sendable {
        let startTime: TimeInterval
        let title: String
    }
}
