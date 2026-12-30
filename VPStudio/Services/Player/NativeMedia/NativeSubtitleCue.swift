import Foundation
import Libavutil

/// Display text with the publisher's constrained emphasis markup and an exact
/// media clock. This is not an encoded-container codec declaration.
struct NativeSubtitleCue: Sendable {
    let trackIndex: Int32
    let start: Int64
    let duration: Int64
    let timeBase: NativeRemuxTimestampBootstrap.Rational
    let text: String
    let webVTT: NativeWebVTTCue?
    let webVTTClockOffsetMilliseconds: Int64
    var payloadByteCount: Int { webVTT?.byteCount ?? text.utf8.count }

    init(trackIndex: Int32, start: Int64, duration: Int64, timeBase: NativeRemuxTimestampBootstrap.Rational,
         text: String, webVTT: NativeWebVTTCue? = nil, webVTTClockOffsetMilliseconds: Int64 = 0) {
        self.trackIndex = trackIndex; self.start = start; self.duration = duration
        self.timeBase = timeBase; self.text = text; self.webVTT = webVTT
        self.webVTTClockOffsetMilliseconds = webVTTClockOffsetMilliseconds
    }
}

struct NativeSubtitleInterval: Sendable {
    let cues: [NativeSubtitleCue]
    let startMilliseconds: Int64
    let endMilliseconds: Int64
    let clockOffsetSeconds: TimeInterval

    /// HLS regular subtitles include their matching forced cues. Preserve
    /// the full authored bounds and one stable ID across segment boundaries.
    func addingForcedCues(from forced: Self) throws -> Self {
        guard forced.startMilliseconds == startMilliseconds, forced.endMilliseconds == endMilliseconds,
              forced.clockOffsetSeconds == clockOffsetSeconds else { throw NativeSubtitleWebVTT.Failure.invalidTiming }
        if forced.cues.isEmpty { return self }
        struct Content: Hashable {
            let start: Int64
            let end: Int64
            let text: String
            let settings: String?
            init(_ cue: NativeSubtitleCue) throws {
                let finish = cue.start.addingReportingOverflow(cue.duration)
                guard !finish.overflow, cue.timeBase.isPositive else { throw NativeSubtitleWebVTT.Failure.invalidTiming }
                let milliseconds = AVRational(num: 1, den: 1_000)
                start = av_rescale_q_rnd(cue.start, cue.timeBase.avValue, milliseconds, AV_ROUND_NEAR_INF)
                end = av_rescale_q_rnd(finish.partialValue, cue.timeBase.avValue, milliseconds, AV_ROUND_NEAR_INF)
                guard start != Int64.min, end > start else { throw NativeSubtitleWebVTT.Failure.invalidTiming }
                text = try NativeSubtitleWebVTT.renderedPayload(for: cue, startMilliseconds: start, endMilliseconds: end)
                settings = cue.webVTT?.settings
            }
        }
        // Compare at the published WebVTT precision, not at container ticks.
        // A loaded file and an authored track need not use the same time base.
        var result = try cues.map { cue in (key: try Content(cue), cue: cue) }
        var seen = Set(result.map(\.key))
        var byteCount = cues.reduce(0) { $0 + $1.payloadByteCount }
        for cue in forced.cues {
            let content = try Content(cue)
            guard seen.insert(content).inserted else { continue }
            guard result.count < 1_024, cue.payloadByteCount <= 512 * 1_024 - byteCount
            else { throw NativeSubtitleWebVTT.Failure.tooLarge }
            // Authored WebVTT identifiers are local to their original track.
            // Reissue the blended entry under the forced track's stable key.
            let webVTT = try cue.webVTT.map { try NativeWebVTTCue(identifier: nil, settings: $0.settings, text: $0.text) }
            result.append((content, .init(trackIndex: cue.trackIndex, start: cue.start, duration: cue.duration,
                timeBase: cue.timeBase, text: cue.text, webVTT: webVTT, webVTTClockOffsetMilliseconds: cue.webVTTClockOffsetMilliseconds)))
            byteCount += cue.payloadByteCount
        }
        // Stable order keeps an authored line ahead when two cues start together.
        result.sort { $0.key.start < $1.key.start }
        return Self(cues: result.map(\.cue), startMilliseconds: startMilliseconds, endMilliseconds: endMilliseconds,
                    clockOffsetSeconds: clockOffsetSeconds)
    }
}
