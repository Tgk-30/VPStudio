#if os(visionOS)
import CoreMedia
import Foundation

/// Only retain captions whose real sample duration was paired with their text.
/// Delegate item time is normalized; the sample PTS can have a different origin.
struct NativeCaptionCueCache {
    private struct Text {
        let start: CMTime
        let value: String
    }
    private struct Timing {
        let start: CMTime
        let duration: CMTime
    }
    private struct Cue {
        let start: CMTime
        let end: CMTime
        let text: String
    }

    private var pendingText: [Text] = []
    private var pendingTiming: [Timing] = []
    private var cues: [Cue] = []
    private(set) var isAmbiguous = false
    private(set) var retainedBytes = 0
    private(set) var revision: UInt = 0
    var count: Int { cues.count }
    #if DEBUG && targetEnvironment(simulator)
    var qaPendingTextCount: Int { pendingText.count }
    var qaPendingTimingCount: Int { pendingTiming.count }
    #endif

    mutating func receive(text: String, at start: CMTime) {
        guard !isAmbiguous, Self.valid(start), !text.isEmpty, text.utf8.count <= 32_768 else { return }
        for cue in cues where CMTimeCompare(start, cue.start) >= 0 && CMTimeCompare(start, cue.end) < 0 {
            guard text == cue.text else {
                disableRecovery()
                return
            }
        }
        if let index = pendingTiming.firstIndex(where: { CMTimeCompare($0.start, start) == 0 }) {
            let timing = pendingTiming.remove(at: index)
            confirm(text: text, start: start, duration: timing.duration)
        } else {
            pendingText.append(Text(start: start, value: text))
            while pendingText.count > 16 || pendingText.reduce(0, { $0 + $1.value.utf8.count }) > 65_536 {
                pendingText.removeFirst()
            }
        }
    }

    mutating func receive(duration: CMTime, at start: CMTime) {
        guard !isAmbiguous, Self.valid(start), Self.valid(duration), CMTimeCompare(duration, .zero) > 0 else { return }
        if let index = pendingText.firstIndex(where: { CMTimeCompare($0.start, start) == 0 }) {
            let text = pendingText.remove(at: index)
            confirm(text: text.value, start: start, duration: duration)
        } else {
            pendingTiming.append(Timing(start: start, duration: duration))
            if pendingTiming.count > 16 { pendingTiming.removeFirst() }
        }
    }

    mutating func flushPending() {
        pendingText.removeAll()
        pendingTiming.removeAll()
    }

    mutating func receiveClear(at time: CMTime) {
        guard Self.valid(time) else { return }
        flushPending()
        if cues.contains(where: { CMTimeCompare(time, $0.start) >= 0 && CMTimeCompare(time, $0.end) < 0 }) {
            disableRecovery()
        }
    }

    func text(at time: CMTime) -> String? {
        guard Self.valid(time) else { return nil }
        return cues.first { CMTimeCompare(time, $0.start) >= 0 && CMTimeCompare(time, $0.end) < 0 }?.text
    }

    func hasConfirmedCue(at start: CMTime) -> Bool {
        cues.contains { CMTimeCompare($0.start, start) == 0 }
    }

    private mutating func confirm(text: String, start: CMTime, duration: CMTime) {
        let end = CMTimeAdd(start, duration)
        guard Self.valid(end), CMTimeCompare(end, start) > 0 else { return }
        // Text can lead its separate timing output. Do not confirm an older
        // interval over newer actual text still waiting for its own duration.
        if pendingText.contains(where: {
            CMTimeCompare($0.start, start) >= 0 && CMTimeCompare($0.start, end) < 0
                && $0.value != text
        }) {
            disableRecovery()
            return
        }
        let overlapping = cues.indices.filter { CMTimeCompare(start, cues[$0].end) < 0 && CMTimeCompare(end, cues[$0].start) > 0 }
        if let index = overlapping.first {
            let cue = cues[index]
            // Native output can replay only the remaining part of this cue.
            // Both real intervals must prove the same end and text; never
            // merge conflicting words, different ends or multiple samples.
            if overlapping.count == 1, CMTimeCompare(end, cue.end) == 0, cue.text == text {
                if CMTimeCompare(start, cue.start) < 0 {
                    cues[index] = Cue(start: start, end: end, text: text)
                    revision &+= 1
                }
                return
            }
            // Multiple overlapping native samples cannot safely be inferred from
            // a combined attributed-string callback. Do not recover that text.
            disableRecovery()
            return
        }
        cues.append(Cue(start: start, end: end, text: text))
        revision &+= 1
        retainedBytes += text.utf8.count
        while cues.count > 64 || retainedBytes > 262_144 {
            retainedBytes -= cues.removeFirst().text.utf8.count
        }
    }

    private mutating func disableRecovery() {
        guard !isAmbiguous else { return }
        isAmbiguous = true
        revision &+= 1
        cues.removeAll()
        retainedBytes = 0
        flushPending()
    }

    private static func valid(_ time: CMTime) -> Bool {
        time.isNumeric && time.epoch == 0 && time.seconds.isFinite && CMTimeCompare(time, .zero) >= 0
    }
}
#endif
