import Foundation

/// Windowed captions can use the exact WebVTT authored for AVKit without
/// depending on delivery of every legible-output callback during reparenting.
struct NativeAuthoredCaptionCache: Sendable {
    struct Presentation: Sendable {
        let text: String?
        let content: NativeWindowCaptionContent?
        let track: Int32
        let sequence: Int

        var estimatedBytes: Int {
            let textBytes = (text?.utf8.count ?? 0) * 4
            guard let content else { return 192 + textBytes }
            let dialogueBytes = content.dialogue.reduce(0) { $0 + $1.estimatedBytes }
            let positionedBytes = content.positioned.reduce(0) { size, sign in
                size + 64 + sign.runs.reduce(0) { $0 + $1.estimatedBytes }
            }
            return 192 + textBytes + dialogueBytes + positionedBytes
        }
    }

    struct Entry: Sendable {
        let track: Int32
        let sequence: Int
        let sourceInterval: Range<TimeInterval>
        let clockOffset: TimeInterval
        let cues: [SubtitleParser.SubtitleCue]
        let styles: [Int: NativeWindowCaptionContent.StyledCue]
        let cost: Int

        init?(webVTT: Data, track: Int32, sequence: Int, sourceInterval: Range<TimeInterval>, clockOffset: TimeInterval,
              preservesStyling: Bool = false) {
            guard track >= 0, sequence >= 0, webVTT.count <= 512 * 1_024,
                  sourceInterval.lowerBound.isFinite, sourceInterval.lowerBound >= 0,
                  sourceInterval.upperBound.isFinite, sourceInterval.upperBound > sourceInterval.lowerBound,
                  clockOffset.isFinite, clockOffset >= 0,
                  let content = String(data: webVTT, encoding: .utf8),
                  content.hasPrefix("WEBVTT\n") || content.hasPrefix("WEBVTT\r\n") else { return nil }
            var styles: [Int: NativeWindowCaptionContent.StyledCue] = [:], styleCost = 0
            let cues = SubtitleParser.parseVTT(content, onRawCue: preservesStyling ? { cue, payload, settings in
                let allowance = 128 * 1_024 - styleCost
                guard allowance > 0, let style = NativeWindowCaptionContent.StyledCue(payload: payload,
                    settings: settings, visibleText: cue.text, isWebVTT: true) else { return }
                let cost = style.estimatedBytes
                guard cost <= allowance else { return }
                styles[cue.id] = style
                styleCost += cost
            } : nil)
            guard cues.count <= 1_024,
                  cues.count == content.components(separatedBy: .newlines).filter({ $0.contains("-->") }).count else { return nil }
            self.track = track
            self.sequence = sequence
            self.sourceInterval = sourceInterval
            self.clockOffset = clockOffset
            self.cues = cues
            let plainCost = 256 + cues.reduce(0) { $0 + 96 + $1.text.utf8.count * 4 }
            if plainCost + styleCost <= 1_024 * 1_024 {
                self.styles = styles
                cost = plainCost + styleCost
            } else {
                self.styles = [:]
                cost = plainCost
            }
        }
    }

    private struct LastPresentation: Sendable {
        let sourceInterval: Range<TimeInterval>
        let clockOffset: TimeInterval
        let authoredInterval: Range<TimeInterval>
        let value: Presentation
        let cost: Int

        func matches(track: Int32, sourceTime: TimeInterval) -> Bool {
            value.track == track && sourceInterval.contains(sourceTime)
                && authoredInterval.contains(sourceTime + clockOffset)
        }
    }

    private let maximumEntries: Int
    private let maximumBytes: Int
    private var entries: [Entry] = []
    private var entryBytes = 0
    private var lastPresentation: LastPresentation?
    private var recentSample: (track: Int32, time: TimeInterval)?
    var retainedBytes: Int { entryBytes + (lastPresentation?.cost ?? 0) }
    var count: Int { entries.count }

    init(maximumEntries: Int = 128, maximumBytes: Int = 1_024 * 1_024) {
        precondition((1...128).contains(maximumEntries) && (1...1_024 * 1_024).contains(maximumBytes))
        self.maximumEntries = maximumEntries
        self.maximumBytes = maximumBytes
    }

    @discardableResult
    mutating func retain(_ entry: Entry) -> Bool {
        // Replacement or overlap can change which rendition owns the time.
        lastPresentation = nil
        if let previous = entries.firstIndex(where: { $0.track == entry.track && $0.sequence == entry.sequence }) {
            entryBytes -= entries.remove(at: previous).cost
        }
        guard entry.cost <= maximumBytes else { return false }
        while entries.count >= maximumEntries || entryBytes + entry.cost > maximumBytes {
            entryBytes -= entries.removeFirst().cost
        }
        entries.append(entry)
        entryBytes += entry.cost
        return true
    }

    mutating func presentation(track: Int32, at sourceTime: TimeInterval) -> Presentation? {
        guard sourceTime.isFinite, sourceTime >= 0 else { return nil }
        let previousSample = recentSample
        recentSample = (track, sourceTime)
        if let lastPresentation, lastPresentation.matches(track: track, sourceTime: sourceTime) {
            return lastPresentation.value
        }
        var matching: Int?
        for index in entries.indices where entries[index].track == track && entries[index].sourceInterval.contains(sourceTime) {
            guard matching == nil else { return nil }
            matching = index
        }
        guard let matching else { return nil }
        let entry = entries[matching]
        // The catalog supplies the actual rounded media-epoch offset used to
        // author this very response. Do not infer it from a missing callback.
        let time = sourceTime + entry.clockOffset
        guard time.isFinite else { return nil }
        let resolved: (text: String?, content: NativeWindowCaptionContent?)
        if entry.styles.isEmpty {
            let text = SubtitleParser.activeText(at: time, in: entry.cues)
            resolved = (text, .plain(text))
        } else {
            resolved = NativeWindowCaptionContent.active(at: time, in: entry.cues, styles: entry.styles)
        }
        let value = Presentation(text: resolved.text, content: resolved.content, track: entry.track, sequence: entry.sequence)
        // A one-off seek query doesn't need a reusable presentation. Wait
        // for nearby samples before calculating cue bounds and charging bytes.
        guard let previousSample, previousSample.track == track, abs(sourceTime - previousSample.time) <= 0.25 else {
            return value
        }
        let cost = value.estimatedBytes
        if cost <= min(64 * 1_024, maximumBytes - entryBytes) {
            // Repeated picture updates between actual cue changes don't need
            // to rescan windows or rebuild text runs under the session lock.
            // Compare in the authored clock; subtracting its offset from the
            // endpoints can move a half-open boundary by floating-point ulps.
            var lower: TimeInterval = 0, upper: TimeInterval = .infinity
            for cue in entry.cues where !cue.text.isEmpty && cue.endTime > cue.startTime {
                if time < cue.startTime {
                    upper = min(upper, cue.startTime)
                } else if time < cue.endTime {
                    lower = max(lower, cue.startTime)
                    upper = min(upper, cue.endTime)
                } else {
                    lower = max(lower, cue.endTime)
                }
            }
            lastPresentation = LastPresentation(sourceInterval: entry.sourceInterval, clockOffset: entry.clockOffset,
                                                authoredInterval: lower..<upper, value: value, cost: cost)
        }
        return value
    }

    func contains(track: Int32, sequence: Int) -> Bool {
        entries.contains { $0.track == track && $0.sequence == sequence }
    }

    mutating func removeAll() {
        entries.removeAll()
        entryBytes = 0
        lastPresentation = nil
        recentSample = nil
    }
}
