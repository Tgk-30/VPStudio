import Foundation
import ICU

/// Portable text formatting for adapted ASS/SSA and loaded SRT/WebVTT. The
/// engine's cue clock and each presentation surface retain ownership.
struct NativeWindowCaptionContent: Equatable, Sendable {
    struct Emphasis: OptionSet, Equatable, Sendable {
        let rawValue: UInt8
        static let bold = Self(rawValue: 1)
        static let italic = Self(rawValue: 2)
        static let underline = Self(rawValue: 4)
    }

    struct Run: Equatable, Sendable {
        let text: String
        var emphasis: Emphasis = []
        var rubyReading: String? = nil

        var estimatedBytes: Int { 64 + (text.utf8.count + (rubyReading?.utf8.count ?? 0)) * 4 }
    }

    enum Edge: Equatable, Sendable {
        case first, center, last
        var fraction: Double { self == .first ? 0 : self == .last ? 1 : 0.5 }
    }

    struct Placement: Equatable, Sendable {
        let x: Double
        let y: Double
        let horizontal: Edge
        let vertical: Edge
        let width: Double?
        let textAlignment: Edge
        let authoredAlignment: String

        /// Keep horizontal percentage boxes the window can place safely.
        /// Unsupported line-number, vertical or region positioning leaves
        /// the cue readable in the ordinary dialogue lane.
        private struct Settings {
            let x: Substring
            let y: Substring
            let positionEdge: Substring
            let lineEdge: Substring
            let alignment: Substring
            let textAlignment: Edge
            let width: Substring?

            var cueSettings: String {
                let boxWidth = width.map { " size:\($0)" } ?? ""
                return "line:\(y),\(lineEdge) position:\(x),\(positionEdge)\(boxWidth) align:\(alignment)"
            }
        }

        static func sidecarSettings(_ raw: String, webVTTPayload: String? = nil) -> String? {
            parse(raw, webVTTPayload: webVTTPayload)?.cueSettings
        }

        private static func parse(_ raw: String, webVTTPayload: String?) -> Settings? {
            guard raw.utf8.count <= 160 else { return nil }
            var fields: [Substring: Substring] = [:]
            for field in raw.split(whereSeparator: \.isWhitespace) {
                let pair = field.split(separator: ":", omittingEmptySubsequences: false)
                guard pair.count == 2, ["line", "position", "size", "align"].contains(pair[0]),
                      fields.updateValue(pair[1], forKey: pair[0]) == nil else { return nil }
            }
            func axis(_ token: Substring) -> (percent: Substring, edge: Substring?)? {
                let pair = token.split(separator: ",", omittingEmptySubsequences: false)
                guard (1...2).contains(pair.count), let percentage = pair.first, Self.percentage(percentage) != nil else { return nil }
                return (percentage, pair.count == 2 ? pair[1] : nil)
            }
            guard let rawLine = fields["line"], let line = axis(rawLine) else { return nil }
            let lineEdge = line.edge ?? "start"
            guard ["start", "center", "end"].contains(lineEdge) else { return nil }
            let position = fields["position"].flatMap(axis)
            guard fields["position"] == nil || position != nil else { return nil }
            let alignment = fields["align"] ?? "center"
            let horizontal: Substring, defaultPosition: Substring
            let textAlignment: Edge
            switch alignment {
            case "left": (horizontal, defaultPosition, textAlignment) = ("line-left", "0%", .first)
            case "center": (horizontal, defaultPosition, textAlignment) = ("center", "50%", .center)
            case "right": (horizontal, defaultPosition, textAlignment) = ("line-right", "100%", .last)
            case "start", "end":
                let rightToLeft = webVTTPayload.map(firstStrongDirectionIsRTL) ?? false
                let rightAligned = alignment == "start" ? rightToLeft : !rightToLeft
                // A logical alignment never changes the default position
                // percentage. It changes only the edge when not specified.
                (horizontal, defaultPosition, textAlignment) =
                    (rightAligned ? "line-right" : "line-left", "50%", rightAligned ? .last : .first)
            default: return nil
            }
            let positionEdge = position?.edge ?? horizontal
            guard ["line-left", "center", "line-right"].contains(positionEdge) else { return nil }
            if let width = fields["size"], !(percentage(width).map { $0 > 0 } ?? false) { return nil }
            return Settings(x: position?.percent ?? defaultPosition, y: line.percent,
                positionEdge: positionEdge, lineEdge: lineEdge, alignment: alignment,
                textAlignment: textAlignment, width: fields["size"])
        }

        private static func firstStrongDirectionIsRTL(_ payload: String) -> Bool {
            guard payload.utf8.count <= 32_768 else { return false }
            let text = SubtitleParser.webVTTAlignmentText(from: payload)
            var isolates = 0
            for scalar in text.unicodeScalars {
                switch u_charDirection(Int32(scalar.value)) {
                case U_LEFT_TO_RIGHT_ISOLATE, U_RIGHT_TO_LEFT_ISOLATE, U_FIRST_STRONG_ISOLATE: isolates += 1
                case U_POP_DIRECTIONAL_ISOLATE: isolates = max(0, isolates - 1)
                case U_LEFT_TO_RIGHT where isolates == 0: return false
                case U_RIGHT_TO_LEFT, U_RIGHT_TO_LEFT_ARABIC:
                    if isolates == 0 { return true }
                default: break
                }
            }
            return false
        }

        private static func percentage(_ token: Substring) -> Double? {
            guard token.hasSuffix("%") else { return nil }
            let digits = token.dropLast()
            let parts = digits.split(separator: ".", omittingEmptySubsequences: false)
            guard (1...2).contains(parts.count), parts.allSatisfy({
                !$0.isEmpty && $0.utf8.count <= 5 && $0.utf8.allSatisfy { (48...57).contains($0) }
            }), let value = Double(digits), (0...100).contains(value) else { return nil }
            return value / 100
        }

        var webVTTSettings: String {
            func percent(_ value: Double) -> String {
                String(format: "%.5f%%", locale: Locale(identifier: "en_US_POSIX"), value * 100)
            }
            let line = vertical == .first ? "start" : vertical == .last ? "end" : "center"
            let anchor = horizontal == .first ? "line-left" : horizontal == .last ? "line-right" : "center"
            let boxWidth = width.map { " size:\(percent($0))" } ?? ""
            return "line:\(percent(y)),\(line) position:\(percent(x)),\(anchor)\(boxWidth) align:\(authoredAlignment)"
        }

        init?(settings: String, webVTTPayload: String? = nil) {
            guard let parsed = Self.parse(settings, webVTTPayload: webVTTPayload),
                  let x = Self.percentage(parsed.x), let y = Self.percentage(parsed.y) else { return nil }
            horizontal = parsed.positionEdge == "line-left" ? .first : parsed.positionEdge == "line-right" ? .last : .center
            vertical = parsed.lineEdge == "start" ? .first : parsed.lineEdge == "end" ? .last : .center
            textAlignment = parsed.textAlignment
            authoredAlignment = String(parsed.alignment)
            width = parsed.width.flatMap(Self.percentage)
            self.x = x; self.y = y
        }
    }

    struct StyledCue: Equatable, Sendable {
        let runs: [Run]
        let placement: Placement?
        var estimatedBytes: Int { 96 + runs.reduce(0) { $0 + $1.estimatedBytes } }

        init?(dialogueRuns: [Run], visibleText: String) {
            guard dialogueRuns.contains(where: { !$0.emphasis.isEmpty }),
                  dialogueRuns.map(\.text).joined() == visibleText else { return nil }
            runs = dialogueRuns
            placement = nil
        }

        init?(payload: String, settings: String, visibleText: String, isSubRip: Bool = false,
              isWebVTT: Bool = false) {
            guard !visibleText.isEmpty, payload.utf8.count <= 32_768 else { return nil }
            let placement = Placement(settings: settings, webVTTPayload: isWebVTT ? payload : nil)
            guard placement != nil || payload.contains("<") else { return nil }
            guard let runs = Self.parseRuns(payload, isSubRip: isSubRip, isWebVTT: isWebVTT),
                  runs.map(\.text).joined() == visibleText else {
                // Literal/plain fallback even when unsupported markup arrives.
                return nil
            }
            self.runs = runs
            self.placement = placement
        }

        private enum Span: Equatable {
            case emphasis(Emphasis)
            case voice
            case container(SubtitleParser.WebVTTContainer)
        }

        private static func parseRuns(_ payload: String, isSubRip: Bool, isWebVTT: Bool) -> [Run]? {
            var styles: [Character: Emphasis] = ["b": .bold, "i": .italic, "u": .underline]
            if isSubRip {
                styles["B"] = .bold
                styles["I"] = .italic
                styles["U"] = .underline
            }
            var active: Emphasis = [], stack: [Span] = [], runs: [Run] = []
            func append(_ text: String, reading: String? = nil) -> Bool {
                if let last = runs.last, last.emphasis == active, last.rubyReading == nil, reading == nil {
                    runs[runs.count - 1] = Run(text: last.text + text, emphasis: active)
                } else {
                    guard runs.count < 128 else { return false }
                    runs.append(Run(text: text, emphasis: active, rubyReading: reading))
                }
                return true
            }
            var cursor = payload.startIndex
            let maximumTagLength = isWebVTT ? SubtitleParser.maximumMarkupTagCharacters
                : isSubRip ? SubtitleParser.maximumSubRipInlineTagCharacters : 2
            while cursor < payload.endIndex {
                if payload[cursor] == "<" {
                    if isWebVTT, let ruby = SubtitleParser.webVTTRubySpan(in: payload, at: cursor) {
                        for pair in ruby.pairs {
                            guard append(SubtitleParser.decodeVTTEntities(String(pair.base)),
                                         reading: SubtitleParser.decodeVTTEntities(String(pair.reading))) else { return nil }
                        }
                        cursor = ruby.end
                        continue
                    }
                    let start = payload.index(after: cursor)
                    guard let end = payload[start...].prefix(maximumTagLength + 1).firstIndex(of: ">") else { return nil }
                    let tag = payload[start..<end]
                    if isSubRip, SubtitleParser.isSubRipLineBreakTag(tag) {
                        guard append("\n") else { return nil }
                    } else if isWebVTT, NativeWebVTTCue.timestampTagMilliseconds(tag) != nil {
                        // Windowed text shows the whole cue. Preserve its
                        // static styling and placement; HLS owns karaoke time.
                    } else if isWebVTT, let voice = SubtitleParser.webVTTVoiceTag(tag) {
                        switch voice {
                        case .start(let speaker):
                            guard !stack.contains(.voice) else { return nil }
                            stack.append(.voice)
                            if let speaker {
                                let prefix = SubtitleParser.webVTTSpeakerPrefix(speaker, after: runs.last?.text.last)
                                guard append(SubtitleParser.decodeVTTEntities(prefix)) else { return nil }
                            }
                        case .end:
                            guard stack.popLast() == .voice else { return nil }
                        }
                    } else if isWebVTT, let marker = SubtitleParser.webVTTContainerTag(tag) {
                        // These spans group text; they don't authorize
                        // arbitrary sidecar CSS or change caption preferences.
                        switch marker {
                        case .start(let container):
                            guard stack.count < 32 else { return nil }
                            stack.append(.container(container))
                        case .end(let container):
                            guard stack.popLast() == .container(container) else { return nil }
                        }
                    } else if tag.count == 2, tag.first == "/", let name = tag.last, let style = styles[name] {
                        guard stack.popLast() == .emphasis(style) else { return nil }
                        active.remove(style)
                    } else {
                        guard tag.count == 1, let name = tag.first, let style = styles[name],
                              !active.contains(style) else { return nil }
                        active.insert(style); stack.append(.emphasis(style))
                    }
                    cursor = payload.index(after: end)
                } else {
                    let end = payload[cursor...].firstIndex(of: "<") ?? payload.endIndex
                    let text = SubtitleParser.decodeVTTEntities(String(payload[cursor..<end]))
                    guard append(text) else { return nil }
                    cursor = end
                }
            }
            // WebVTT permits the lone voice to extend through the end of a cue.
            return stack.isEmpty || stack == [.voice] ? runs : nil
        }
    }

    struct PositionedCue: Equatable, Sendable {
        var runs: [Run]
        let placement: Placement
    }

    let dialogue: [Run]
    let positioned: [PositionedCue]
    var bitmapParts: [VPSubtitlePart] = []

    var stackedRuns: [Run] {
        (positioned.map(\.runs) + [dialogue]).filter { !$0.isEmpty }.reduce(into: []) { combined, runs in
            if !combined.isEmpty { combined.append(.init(text: "\n")) }
            combined += runs
        }
    }

    static func plain(_ text: String?) -> Self? {
        guard let text, !text.isEmpty else { return nil }
        return Self(dialogue: [Run(text: text)], positioned: [])
    }

    static func selected(loadedTextSelected: Bool, externalText: String?, externalFormatting: Self? = nil,
                         loadedForcedSigns: @autoclosure () -> Self? = nil,
                         native: @autoclosure () -> Self?) -> Self? {
        // Never substitute the last embedded dialogue during a gap. Authored
        // signs from a separately qualified, same-language forced track can
        // appear on their own, at the movie's clock rather than the file's.
        guard loadedTextSelected else { return native() }
        let loaded = externalText.flatMap { $0.isEmpty ? nil : (externalFormatting ?? .plain($0)) }
        guard let signs = loadedForcedSigns() else { return loaded }
        guard let loaded else { return signs }
        return loaded.addingForcedSigns(signs)
    }

    private func addingForcedSigns(_ signs: Self) -> Self {
        func lines(_ runs: [Run]) -> [[Run]] {
            var result: [[Run]] = [[]]
            for run in runs {
                for (index, part) in run.text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                    if index > 0 { result.append([]) }
                    if !part.isEmpty {
                        result[result.count - 1].append(.init(text: String(part), emphasis: run.emphasis,
                                                            rubyReading: run.rubyReading))
                    }
                }
            }
            return result.filter { !$0.isEmpty }
        }
        func key(_ line: [Run]) -> String {
            line.map(\.text).joined().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }

        var dialogue = self.dialogue, positioned = self.positioned
        let existing = [dialogue] + positioned.map(\.runs)
        var seen = Set(existing.flatMap(lines).map(key))
        var remaining = SubtitleParser.maximumActiveTextCharacters
            - existing.flatMap { $0 }.reduce(0) { $0 + $1.text.count }
        func append(_ incoming: [Run], to output: inout [Run]) {
            for line in lines(incoming) {
                let textKey = key(line)
                let cost = line.reduce(output.isEmpty ? 0 : 1) { $0 + $1.text.count }
                guard !textKey.isEmpty, cost <= remaining, seen.insert(textKey).inserted else { continue }
                if !output.isEmpty { output.append(.init(text: "\n")) }
                output += line
                remaining -= cost
            }
        }

        append(signs.dialogue, to: &dialogue)
        for sign in signs.positioned {
            if let shared = positioned.firstIndex(where: { $0.placement == sign.placement }) {
                append(sign.runs, to: &positioned[shared].runs)
            } else if positioned.count < 4 {
                var runs: [Run] = []
                append(sign.runs, to: &runs)
                if !runs.isEmpty { positioned.append(.init(runs: runs, placement: sign.placement)) }
            } else {
                append(sign.runs, to: &dialogue)
            }
        }
        return .init(dialogue: dialogue, positioned: positioned)
    }

    /// Match the plain-caption budget. Signs sharing an authored anchor
    /// stack as separate lines at that anchor instead of painting over
    /// each other. Other signs stay independent; extras use the dialogue lane.
    static func active(at time: TimeInterval, in cues: [SubtitleParser.SubtitleCue],
                       styles: [Int: StyledCue]) -> (text: String?, content: Self?) {
        var text = "", dialogue: [Run] = [], positioned: [PositionedCue] = []
        var remaining = SubtitleParser.maximumActiveTextCharacters
        var count = 0
        var retainedRuns = 0
        for cue in cues where cue.startTime <= time && time < cue.endTime {
            let separator = count == 0 ? "" : "\n"
            guard count < SubtitleParser.maximumActiveCueCount, remaining > separator.count else { break }
            let visible = String(cue.text.prefix(remaining - separator.count))
            guard !visible.isEmpty else { continue }
            let style = visible == cue.text ? styles[cue.id] : nil
            let runs = style.flatMap { retainedRuns + $0.runs.count <= 256 ? $0.runs : nil } ?? [Run(text: visible)]
            let placement = style?.placement
            let sharedAnchor = placement.flatMap { anchor in
                positioned.firstIndex { $0.placement == anchor }
            }
            if let sharedAnchor {
                positioned[sharedAnchor].runs.append(Run(text: "\n"))
                positioned[sharedAnchor].runs.append(contentsOf: runs)
            } else if let placement, positioned.count < 4 {
                positioned.append(PositionedCue(runs: runs, placement: placement))
            } else {
                if !dialogue.isEmpty { dialogue.append(Run(text: "\n")) }
                dialogue.append(contentsOf: runs)
            }
            text += separator + visible
            remaining -= separator.count + visible.count
            retainedRuns += runs.count
            count += 1
        }
        return count == 0 ? (nil, nil) : (text, Self(dialogue: dialogue, positioned: positioned))
    }
}
