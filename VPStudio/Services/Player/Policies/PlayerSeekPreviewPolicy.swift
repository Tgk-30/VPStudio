import Foundation

/// Pure-value policy governing scrub-preview thumbnail generation.
///
/// The hard constraint this encodes is the same one `FrameCaptureService` and
/// `captureLastFrameIfDue` already enforce for Continue Watching: an
/// `AVAssetImageGenerator` builds its **own** asset reader, so on a remote or
/// debrid URL it opens a second HTTP range connection that competes with live
/// playback — and many debrid providers hand out a single-connection token.
/// Scrubbing generates far more requests than a once-per-28s Continue Watching
/// capture, so the risk is strictly higher here.
///
/// Only local files may open a second reader. A native remux can also use
/// video bytes already in its playback cache; a cache miss, or any other
/// remote stream, keeps the time + chapter chip without opening a connection.
enum PlayerSeekPreviewPolicy {

    // MARK: - Eligibility

    /// Whether opening a separate local thumbnail reader is permitted.
    ///
    /// - Local file: a second reader on local storage costs nothing a user can
    ///   perceive, unlike a network range request.
    /// - Mono only: a raw side-by-side or over-under frame renders squished, the
    ///   same reason `captureLastFrameIfDue` skips stereo content.
    /// - Known duration: without one there is no position to preview.
    static func isEligible(
        streamURL: URL,
        isMonoscopic: Bool,
        duration: TimeInterval
    ) -> Bool {
        streamURL.isFileURL && hasPreviewTimeline(isMonoscopic: isMonoscopic, duration: duration)
    }

    static func hasPreviewTimeline(isMonoscopic: Bool, duration: TimeInterval) -> Bool {
        isMonoscopic && duration.isFinite && duration > 0
    }

    static func localThumbnailContainer(for url: URL) -> NativeMediaInput.Container? {
        guard url.isFileURL else { return nil }
        if AVIContainerName.matches(extension: url.pathExtension) { return .avi }
        switch url.pathExtension.lowercased() {
        case "mkv", "webm": return .matroska
        default: return nil
        }
    }

    // MARK: - Bucketing

    /// Seconds of scrub travel that map to a single cached frame.
    ///
    /// Quantising means a slow drag reuses one generated frame instead of
    /// requesting a new one every tick, which is what keeps generation off the
    /// critical path of the gesture.
    static let bucketInterval: TimeInterval = 5

    /// Quantises a scrub time to its cache bucket.
    static func bucket(for time: TimeInterval, duration: TimeInterval) -> TimeInterval? {
        guard time.isFinite, duration.isFinite, duration > 0 else { return nil }
        let clamped = max(0, min(duration, time))
        return (clamped / bucketInterval).rounded(.down) * bucketInterval
    }

    /// Keep the bucket inside the requested fragment. A five-second local
    /// bucket can round into a different, possibly uncached GOP.
    static func fragmentBucket(for time: TimeInterval, in interval: Range<TimeInterval>) -> TimeInterval? {
        guard interval.contains(time) else { return nil }
        let step: TimeInterval = 0.5
        return min(time, interval.lowerBound + ((time - interval.lowerBound) / step).rounded(.down) * step)
    }

    /// How long the scrub position must settle before a frame is requested.
    /// A fast drag across the bar should not queue a generation per bucket it
    /// passes through — only the one it lands on.
    static let settleInterval: Duration = .milliseconds(120)

    /// Upper bound on cached frames. Generous enough that scrubbing back and
    /// forth over a scene is free, small enough to stay trivial in memory at
    /// preview resolution.
    static let maxCachedFrames = 24

    // MARK: - Generation

    /// Target width for a generated preview, in pixels. Small on purpose: the
    /// chip renders it at roughly a fifth of the window width, and a smaller
    /// decode is a faster decode.
    static let targetWidth = 320

    /// Seek tolerance for generation, in seconds. Loose enough that the
    /// generator can serve the nearest keyframe rather than decoding forward to
    /// an exact frame, which is the difference between an instant preview and a
    /// visible stall.
    static let seekToleranceSeconds: TimeInterval = 1.0

    /// Evicts the entries furthest from the current position once the cache
    /// exceeds `maxCachedFrames`.
    ///
    /// Distance-based rather than least-recently-used: while scrubbing, the
    /// frames worth keeping are the ones near where the user is now, not the
    /// ones they happened to pass through first.
    static func bucketsToEvict(
        cached: [TimeInterval],
        around currentBucket: TimeInterval,
        limit: Int = maxCachedFrames
    ) -> [TimeInterval] {
        guard cached.count > limit, limit >= 0 else { return [] }
        let sorted = cached.sorted { lhs, rhs in
            let lhsDistance = abs(lhs - currentBucket)
            let rhsDistance = abs(rhs - currentBucket)
            if lhsDistance == rhsDistance { return lhs < rhs }
            return lhsDistance < rhsDistance
        }
        return Array(sorted.dropFirst(limit))
    }
}
