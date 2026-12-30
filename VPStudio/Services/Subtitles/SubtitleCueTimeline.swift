import Foundation

/// A reusable point lookup for an external caption track. Subtrees are in
/// file order so overlapping text keeps that order, even after a backward seek
/// or in a file whose cues aren't sorted by timestamp.
struct SubtitleCueTimeline: Sendable {
    struct Frame: Sendable {
        let interval: Range<TimeInterval>
        let text: String?
        let formatted: NativeWindowCaptionContent?
    }

    private struct Bounds: Sendable {
        var earliestStart: TimeInterval = .infinity
        var latestEnd: TimeInterval = -.infinity
    }

    let cues: [SubtitleParser.SubtitleCue]
    let inputCueCount: Int
    let styles: [Int: NativeWindowCaptionContent.StyledCue]
    let usesScriptStyle: Bool
    let bitmapParts: [VPSubtitlePart]
    private let leafCount: Int
    private let bounds: [Bounds]
    private let transitions: [TimeInterval]

    init(cues: [SubtitleParser.SubtitleCue], styles: [Int: NativeWindowCaptionContent.StyledCue] = [:],
         usesScriptStyle: Bool = false, bitmapParts: [VPSubtitlePart] = []) {
        // A sidecar contains text or pictures. Do not manufacture text for
        // bitmap tracks: it would leak into transcript and translation.
        self.usesScriptStyle = usesScriptStyle
        self.bitmapParts = Array(bitmapParts.prefix(SubtitleParser.maximumCueCount))
        inputCueCount = cues.count + bitmapParts.count
        self.cues = cues.count <= SubtitleParser.maximumCueCount ? cues : Array(cues.prefix(SubtitleParser.maximumCueCount))
        var capacity = 1
        while capacity < self.cues.count + self.bitmapParts.count { capacity *= 2 }
        leafCount = capacity
        self.styles = styles

        var nodes = Array(repeating: Bounds(), count: 2 * capacity)
        var edges: [TimeInterval] = []
        edges.reserveCapacity(self.cues.count * 2)
        for (index, cue) in self.cues.enumerated() {
            guard cue.startTime.isFinite, cue.endTime > max(0, cue.startTime), !cue.text.isEmpty else { continue }
            let start = max(0, cue.startTime)
            nodes[capacity + index] = Bounds(earliestStart: start, latestEnd: cue.endTime)
            if start > 0 { edges.append(start) }
            if cue.endTime.isFinite { edges.append(cue.endTime) }
        }
        for (index, part) in self.bitmapParts.enumerated() {
            guard part.start.isFinite, part.start >= 0, part.end > part.start, part.image != nil else { continue }
            nodes[capacity + self.cues.count + index] = Bounds(earliestStart: part.start, latestEnd: part.end)
            if part.start > 0 { edges.append(part.start) }
            if part.end.isFinite { edges.append(part.end) }
        }
        for parent in (1..<capacity).reversed() {
            let left = nodes[2 * parent], right = nodes[2 * parent + 1]
            nodes[parent] = Bounds(earliestStart: min(left.earliestStart, right.earliestStart),
                                  latestEnd: max(left.latestEnd, right.latestEnd))
        }
        edges.sort()
        // Collapse equal start/end events into one half-open boundary.
        var uniqueCount = 0
        for index in edges.indices {
            let edge = edges[index]
            if uniqueCount == 0 || edges[uniqueCount - 1] != edge {
                edges[uniqueCount] = edge
                uniqueCount += 1
            }
        }
        edges.removeSubrange(uniqueCount..<edges.count)
        bounds = nodes
        transitions = edges
    }

    @concurrent
    static func prepare(_ cues: [SubtitleParser.SubtitleCue]) async throws -> Self {
        try Task.checkCancellation()
        let timeline = Self(cues: cues)
        try Task.checkCancellation()
        return timeline
    }

    func frame(at time: TimeInterval) -> Frame? {
        guard time.isFinite, time >= 0 else { return nil }
        var lower = 0, upper = transitions.count
        while lower < upper {
            let mid = lower + (upper - lower) / 2
            if transitions[mid] <= time { lower = mid + 1 }
            else { upper = mid }
        }
        let start = lower == 0 ? 0 : transitions[lower - 1]
        let end = lower == transitions.count ? .infinity : transitions[lower]
        if !bitmapParts.isEmpty {
            var active: [VPSubtitlePart] = []
            appendPictures(node: 1, time: time, to: &active)
            let content = active.isEmpty ? nil : NativeWindowCaptionContent(dialogue: [], positioned: [], bitmapParts: active)
            return Frame(interval: start..<end, text: nil, formatted: content)
        }
        var accumulator = SubtitleParser.ActiveTextAccumulator()
        var active: [SubtitleParser.SubtitleCue]? = styles.isEmpty ? nil : []
        _ = appendActiveText(node: 1, time: time, to: &accumulator, active: &active)
        let formatted: NativeWindowCaptionContent? = active.flatMap { cues in
            cues.contains { styles[$0.id] != nil }
                ? NativeWindowCaptionContent.active(at: time, in: cues, styles: styles).content : nil
        }
        return Frame(interval: start..<end, text: accumulator.result, formatted: formatted)
    }

    func formatting(for frame: Frame?, overrideScript: Bool) -> NativeWindowCaptionContent? {
        usesScriptStyle && overrideScript ? .plain(frame?.text) : frame?.formatted
    }

    private func appendPictures(node: Int, time: TimeInterval, to active: inout [VPSubtitlePart]) {
        guard active.count < SubtitleParser.maximumActiveCueCount,
              time >= bounds[node].earliestStart, time < bounds[node].latestEnd else { return }
        if node >= leafCount {
            let index = node - leafCount - cues.count
            if bitmapParts.indices.contains(index) { active.append(bitmapParts[index]) }
        } else {
            appendPictures(node: node * 2, time: time, to: &active)
            appendPictures(node: node * 2 + 1, time: time, to: &active)
        }
    }

    private func appendActiveText(node: Int, time: TimeInterval,
                                  to accumulator: inout SubtitleParser.ActiveTextAccumulator,
                                  active: inout [SubtitleParser.SubtitleCue]?) -> Bool {
        let nodeBounds = bounds[node]
        guard time >= nodeBounds.earliestStart, time < nodeBounds.latestEnd else { return true }
        if node >= leafCount {
            let cue = cues[node - leafCount]
            active?.append(cue)
            return accumulator.append(cue.text)
        }
        return appendActiveText(node: node * 2, time: time, to: &accumulator, active: &active)
            && appendActiveText(node: node * 2 + 1, time: time, to: &accumulator, active: &active)
    }
}
