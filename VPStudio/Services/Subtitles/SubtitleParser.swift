import Foundation

/// Parses subtitle files into timed cue arrays for rendering
struct SubtitleParser {
    static let maximumInputBytes = 5 * 1024 * 1024
    static let maximumCueCount = 10_000
    static let maximumCueTextCharacters = 4_000
    static let maximumActiveCueCount = 64
    static let maximumActiveTextCharacters = 8_192
    private static let maximumParsedLineCount = 120_000
    private static let maximumLinesPerCue = 64
    static let maximumMarkupTagCharacters = 256
    static let maximumSubRipInlineTagCharacters = 16
    private static let maximumTimestampSeconds: TimeInterval = 7 * 24 * 60 * 60

    struct SubtitleCue: Sendable, Identifiable {
        let id: Int
        let startTime: TimeInterval
        let endTime: TimeInterval
        let text: String
    }

    // MARK: - Parse by Format

    static func parse(content: String, format: SubtitleFormat) -> [SubtitleCue] {
        switch format {
        case .timedSidecar: return parseTimedSidecar(content)
        case .bitmapSidecar: return []
        case .srt, .unknown: return parseSRT(content) // best-effort fallback for unknown
        case .vtt: return parseVTT(content)
        case .ass, .ssa: return parseASS(content)
        case .ttml: return (try? TTMLSubtitleParser.parse(content)) ?? []
        }
    }

    /// Caption intervals include their start, but not their end.
    static func activeCue(at time: TimeInterval, in cues: [SubtitleCue]) -> SubtitleCue? {
        guard time.isFinite, time >= 0 else { return nil }
        return cues.prefix(maximumCueCount).first { isActive($0, at: time) }
    }

    /// Preserve simultaneous dialogue without allowing a malformed file to flood the overlay.
    static func activeText(at time: TimeInterval, in cues: [SubtitleCue]) -> String? {
        guard time.isFinite, time >= 0 else { return nil }
        var accumulator = ActiveTextAccumulator()
        for cue in cues.prefix(maximumCueCount) where isActive(cue, at: time) {
            if !accumulator.append(cue.text) { break }
        }
        return accumulator.result
    }

    struct ActiveTextAccumulator {
        private var text = ""
        private var characterCount = 0
        private var cueCount = 0

        var result: String? { text.isEmpty ? nil : text }

        /// Returns whether more lines can contribute to this display frame.
        mutating func append(_ cueText: String) -> Bool {
            let separatorCount = cueCount > 0 ? 1 : 0
            let remaining = SubtitleParser.maximumActiveTextCharacters - characterCount - separatorCount
            guard remaining > 0 else { return false }
            let part = String(cueText.prefix(min(SubtitleParser.maximumCueTextCharacters, remaining)))
            guard !part.isEmpty else { return true }
            if separatorCount > 0 { text.append("\n") }
            text.append(part)
            characterCount += separatorCount + part.count
            cueCount += 1
            return cueCount < SubtitleParser.maximumActiveCueCount && characterCount < SubtitleParser.maximumActiveTextCharacters
        }
    }

    private static func isActive(_ cue: SubtitleCue, at time: TimeInterval) -> Bool {
        cue.startTime.isFinite && cue.startTime <= time && time < cue.endTime
    }

    // MARK: - SRT Parser

    static func parseSRT(_ content: String, usesOrdinalIDs: Bool = false,
                         onRawCue: ((SubtitleCue, _ payload: String) -> Void)? = nil) -> [SubtitleCue] {
        guard let onRawCue else { return parseSubRip(content, usesOrdinalIDs: usesOrdinalIDs) }
        return parseSubRip(content, usesOrdinalIDs: usesOrdinalIDs) { cue, payload, _ in onRawCue(cue, payload) }
    }

    static func parseSubRip(_ content: String, usesOrdinalIDs: Bool,
                            onCue: ((SubtitleCue, _ payload: String, _ alignment: Int?) -> Void)? = nil) -> [SubtitleCue] {
        guard let normalizedContent = boundedNormalizedContent(content) else { return [] }
        var cues: [SubtitleCue] = []
        var block: [String] = []
        var didOverflowBlock = false

        func cueNumber(_ line: String) -> Int? {
            guard (1...20).contains(line.utf8.count) else { return nil }
            return Int(line)
        }

        func parseBlock(_ lines: [String]) {
            guard cues.count < maximumCueCount, let first = lines.first else { return }
            let header = first.trimmingCharacters(in: .whitespacesAndNewlines)
            let authoredNumber = cueNumber(header)
            let timingIndex = authoredNumber == nil ? 0 : 1
            guard lines.indices.contains(timingIndex),
                  let (start, end) = parseSRTTimingLine(lines[timingIndex].trimmingCharacters(in: .whitespacesAndNewlines))
            else { return }
            let (orderedStart, orderedEnd) = orderedTimes(start: start, end: end)

            let (body, alignment) = subRipAlignment(lines.dropFirst(timingIndex + 1).joined(separator: "\n"))
            let payload = normalizedSubRipMarkup(body)
            let text = plainTextFromCuePayload(payload, preservesSubRipLineBreaks: true)
            // Loaded styles need a unique identity even if an authored SRT
            // repeats its counter. Text-only callers can retain file numbers.
            let id = usesOrdinalIDs ? cues.count + 1 : authoredNumber ?? cues.count + 1
            let cue = SubtitleCue(id: id, startTime: orderedStart,
                                  endTime: orderedEnd, text: boundedCueText(text))
            cues.append(cue)
            onCue?(cue, payload, alignment)
        }

        func finishBlock() {
            if !didOverflowBlock { parseBlock(block) }
            block.removeAll(keepingCapacity: true)
            didOverflowBlock = false
        }

        let lines = normalizedContent.components(separatedBy: "\n").prefix(maximumParsedLineCount)
        func startsUnnumberedCue(_ header: String, at index: Int) -> Bool {
            guard header.contains("-->"), index + 1 < lines.endIndex,
                  let (start, end) = parseUnnumberedSRTBoundary(header), start < end,
                  let first = block.first else { return false }
            let timingIndex = cueNumber(first.trimmingCharacters(in: .whitespaces)) == nil ? 0 : 1
            guard block.count > timingIndex + 1,
                  let previous = parseSRTTimingLine(block[timingIndex].trimmingCharacters(in: .whitespaces)),
                  start >= max(previous.0, previous.1) else { return false }
            let next = lines[index + 1].trimmingCharacters(in: .whitespaces)
            // Don't turn a last line or two stacked timecodes into an empty
            // recovered cue. Numbered cues already have an explicit marker.
            guard !next.isEmpty, parseSRTTimingLine(next) == nil else { return false }
            if cueNumber(next) != nil, index + 2 < lines.endIndex,
               parseSRTTimingLine(lines[index + 2].trimmingCharacters(in: .whitespaces)) != nil {
                return false
            }
            return true
        }

        for index in lines.indices {
            guard cues.count < maximumCueCount else { break }
            let line = lines[index]
            let header = line.trimmingCharacters(in: .whitespaces)
            if header.isEmpty {
                finishBlock()
            } else {
                // A counter followed by valid timing identifies a new cue.
                // Without a counter, recover only a full, forward time range
                // followed by dialogue; preserve loose or earlier examples.
                let startsNumberedCue = cueNumber(header) != nil && index + 1 < lines.endIndex
                    && parseSRTTimingLine(lines[index + 1].trimmingCharacters(in: .whitespaces)) != nil
                if !block.isEmpty, startsNumberedCue || startsUnnumberedCue(header, at: index) {
                    finishBlock()
                    guard cues.count < maximumCueCount else { break }
                }
                if block.count < maximumLinesPerCue {
                    block.append(line)
                } else {
                    didOverflowBlock = true
                }
            }
        }
        finishBlock()

        return cues
    }

    /// Accept one isolated, leading ASS-style keypad tag, a SubRip export
    /// convention. No inline, repeated or compound overrides control layout.
    static func subRipAlignment(_ source: String) -> (String, Int?) {
        func horizontalSpace(_ character: Character) -> Bool { character == " " || character == "\t" }
        let candidate = source.drop(while: horizontalSpace)
        guard candidate.hasPrefix(#"{\an"#) else { return (source, nil) }
        let prefix = Array(candidate.utf8.prefix(6))
        guard prefix.count == 6, (49...57).contains(prefix[4]), prefix[5] == 125 else { return (source, nil) }
        let body = String(decoding: candidate.utf8.dropFirst(6), as: UTF8.self)
        guard !body.drop(while: horizontalSpace).hasPrefix(#"{\"#) else { return (source, nil) }
        return (body, Int(prefix[4] - 48))
    }

    // MARK: - VTT Parser

    static func parseVTT(_ content: String,
                         onLeadingStyles: ((NativeWebVTTCue.PortableStyles) -> Void)? = nil,
                         onRawCue: ((SubtitleCue, _ payload: String, _ settings: String) -> Void)? = nil) -> [SubtitleCue] {
        guard let normalizedContent = boundedNormalizedContent(content) else { return [] }
        var cues: [SubtitleCue] = []
        var block: [Substring] = []
        var didOverflowBlock = false
        var collectsStyles = false
        var leadingStyles: [String] = []
        var styleBytesRemaining = NativeWebVTTCue.PortableStyles.maximumStyleBytes
        func isHorizontalSpace(_ character: Character) -> Bool { character == " " || character == "\t" }

        func parseBlock() {
            guard block.count >= 2, cues.count < maximumCueCount else { return }
            let first = block[0].trimmingCharacters(in: .whitespaces)
            let marker = first.split(whereSeparator: isHorizontalSpace).first
            guard marker != "NOTE", first != "REGION" else { return }
            if first == "STYLE" {
                guard collectsStyles else { return }
                // Count line separators as well; never collect a second
                // full copy of an oversized or ambiguous preamble.
                let bytes = block.dropFirst().reduce(0) { $0 + $1.utf8.count + 1 }
                guard !didOverflowBlock, bytes <= styleBytesRemaining else {
                    collectsStyles = false
                    leadingStyles.removeAll()
                    return
                }
                leadingStyles.append(block.dropFirst().joined(separator: "\n"))
                styleBytesRemaining -= bytes
                return
            }

            // A cue has at most one identifier line. Don't search arbitrary
            // comment/metadata payloads for something that looks like timing.
            let timeLineIdx = first.contains("-->") ? 0 : 1
            if collectsStyles, block[timeLineIdx].contains("-->") {
                // Even a malformed first cue ends the preamble. A late
                // STYLE block must not recolor any later cue.
                collectsStyles = false
                if !leadingStyles.isEmpty, let styles = NativeWebVTTCue.PortableStyles(styleBlocks: leadingStyles), styles.hasEmphasis {
                    onLeadingStyles?(styles)
                }
                leadingStyles.removeAll()
            }
            guard !didOverflowBlock else { return }
            let timeParts = block[timeLineIdx].components(separatedBy: "-->")
            guard timeParts.count == 2, block.count > timeLineIdx + 1,
                  let start = parseVTTTime(timeParts[0].trimmingCharacters(in: .whitespaces)) else { return }
            let endAndSettings = timeParts[1].split(whereSeparator: isHorizontalSpace)
            guard let endField = endAndSettings.first, let end = parseVTTTime(String(endField)) else { return }
            let (orderedStart, orderedEnd) = orderedTimes(start: start, end: end)

            let payload = block[(timeLineIdx + 1)...].joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let cue = SubtitleCue(id: cues.count + 1, startTime: orderedStart, endTime: orderedEnd,
                                  text: boundedCueText(stripVTTMarkup(from: payload)))
            cues.append(cue)
            onRawCue?(cue, payload, endAndSettings.dropFirst().joined(separator: " "))
        }

        let lines = normalizedContent.split(separator: "\n", omittingEmptySubsequences: false)
        for (index, line) in lines.prefix(maximumParsedLineCount).enumerated() {
            if index == 0, line.split(whereSeparator: isHorizontalSpace).first == "WEBVTT" {
                collectsStyles = onLeadingStyles != nil
                continue
            }
            let blankStyleLine = collectsStyles && !line.isEmpty
                && block.first?.trimmingCharacters(in: .whitespaces) == "STYLE"
            if line.allSatisfy(isHorizontalSpace) && !blankStyleLine {
                parseBlock()
                if cues.count >= maximumCueCount { break }
                block.removeAll(keepingCapacity: true)
                didOverflowBlock = false
            } else if block.count < maximumLinesPerCue + 2 {
                block.append(line)
            } else {
                didOverflowBlock = true
            }
        }
        parseBlock()
        return cues
    }

    // MARK: - ASS/SSA Parser

    static func parseASS(_ content: String,
                         onRawCue: ((SubtitleCue, _ payload: String, _ settings: String) -> Void)? = nil) -> [SubtitleCue] {
        guard let content = boundedNormalizedContent(content) else { return [] }
        let header = NativeASSDialogue.Header(scriptPrefixOf: content)
        var cues: [SubtitleCue] = []
        // Headerless legacy snippets still use the historical ten fields.
        // A declared layout, even a malformed one, must never be reinterpreted
        // as that default: the time or payload columns can be different.
        var readsEvents = true
        var layout: ASSEventLayout? = .legacy
        let lines = content.split(separator: "\n", omittingEmptySubsequences: false)

        for raw in lines.prefix(maximumParsedLineCount) {
            guard cues.count < maximumCueCount else { break }
            let line = raw.drop(while: { $0 == " " || $0 == "\t" })
            if line.first == "[" {
                readsEvents = line.trimmingCharacters(in: .whitespaces).lowercased() == "[events]"
                layout = .legacy
                continue
            }
            guard readsEvents, let separator = line.prefix(12).firstIndex(of: ":") else { continue }
            let label = line[..<separator].trimmingCharacters(in: .whitespaces).lowercased()
            let payload = line[line.index(after: separator)...].drop(while: { $0 == " " || $0 == "\t" })
            if label == "format" {
                layout = ASSEventLayout(columns: payload)
                continue
            }
            guard label == "dialogue", let layout, payload.utf8.count <= 36_864 else { continue }
            let fields = payload.split(separator: ",", maxSplits: layout.fieldCount - 1, omittingEmptySubsequences: false)
            guard fields.count == layout.fieldCount,
                  let start = parseASSTime(fields[layout.start].trimmingCharacters(in: .whitespaces)),
                  let end = parseASSTime(fields[layout.end].trimmingCharacters(in: .whitespaces)) else { continue }

            let (orderedStart, orderedEnd) = orderedTimes(start: start, end: end)
            let adapted: NativeWebVTTCue?
            do {
                adapted = try NativeASSDialogue.fileDialogue(fields[layout.fieldCount - 1],
                    styleName: layout.style.map { fields[$0] } ?? "", header: header)
            } catch { continue }
            let text = adapted.map { plainTextFromCuePayload($0.text) } ?? ""
            let cue = SubtitleCue(id: cues.count + 1, startTime: orderedStart, endTime: orderedEnd, text: boundedCueText(text))
            cues.append(cue)
            if let adapted { onRawCue?(cue, adapted.text, adapted.settings ?? "") }
        }

        return cues.sorted { $0.startTime < $1.startTime }
    }

    private struct ASSEventLayout {
        let start: Int
        let end: Int
        let style: Int?
        let fieldCount: Int
        static let legacy = Self(start: 1, end: 2, style: 3, fieldCount: 10)

        private init(start: Int, end: Int, style: Int?, fieldCount: Int) {
            self.start = start; self.end = end; self.style = style; self.fieldCount = fieldCount
        }

        init?(columns: Substring) {
            guard columns.utf8.count <= 1_024 else { return nil }
            let names = columns.split(separator: ",", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            // The last field owns all remaining commas as authored text.
            guard (3...32).contains(names.count), names.last == "text", !names.contains(""),
                  Set(names).count == names.count, let start = names.firstIndex(of: "start"),
                  let end = names.firstIndex(of: "end") else { return nil }
            self.init(start: start, end: end, style: names.firstIndex(of: "style"), fieldCount: names.count)
        }
    }

    // MARK: - Time Parsing

    /// Sniff only the first cue and prefer the distinctive comma timestamps.
    /// A later dialogue line or a headerless VTT file is not a signature.
    static func hasSubRipSignature(in prefix: String) -> Bool {
        let lines = prefix.split(whereSeparator: \.isNewline).lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.prefix(2)
        let firstLines = Array(lines)
        guard let first = firstLines.first else { return false }
        let isCounter = (1...20).contains(first.utf8.count) && first.utf8.allSatisfy { (48...57).contains($0) }
        guard !isCounter || firstLines.count > 1 else { return false }
        let timing = isCounter ? firstLines[1] : first
        guard timing.utf8.count <= 256 else { return false }
        let sides = timing.components(separatedBy: "-->")
        guard sides.count == 2, sides.allSatisfy({ $0.contains(",") }),
              let (start, end) = parseUnnumberedSRTBoundary(timing) else { return false }
        return end > start
    }

    private static func parseSRTTimingLine(_ line: String) -> (TimeInterval, TimeInterval)? {
        guard line.utf8.count <= 256 else { return nil }
        func isSpace(_ character: Character) -> Bool { character == " " || character == "\t" }
        let parts = line.components(separatedBy: "-->")
        guard parts.count == 2,
              let start = parseSRTTime(parts[0].trimmingCharacters(in: .whitespaces)) else { return nil }
        let endAndPosition = parts[1].split(whereSeparator: isSpace)
        guard let stamp = endAndPosition.first, let end = parseSRTTime(String(stamp)) else { return nil }
        let position = endAndPosition.dropFirst()
        if !position.isEmpty {
            // Legacy SubRip can append rectangle coordinates. Accept their
            // bounded syntax, but leave placement to the viewer's renderer.
            let keys = ["X1:", "X2:", "Y1:", "Y2:"]
            guard position.count == keys.count, zip(position, keys).allSatisfy({ field, key in
                field.hasPrefix(key) && Int32(field.dropFirst(key.count)) != nil
            }) else { return nil }
        }
        return (start, end)
    }

    /// Recovery only: demand full SubRip timecodes before splitting text.
    /// An explicitly separated cue can still use the legacy loose syntax.
    private static func parseUnnumberedSRTBoundary(_ line: String) -> (TimeInterval, TimeInterval)? {
        guard let interval = parseSRTTimingLine(line) else { return nil }
        let sides = line.components(separatedBy: "-->")
        guard sides.count == 2,
              let last = sides[1].split(whereSeparator: { $0 == " " || $0 == "\t" }).first else { return nil }
        func fullStamp(_ stamp: Substring) -> Bool {
            let fields = stamp.split(separator: ":", omittingEmptySubsequences: false)
            guard fields.count == 3 else { return false }
            let seconds = fields[2].split(omittingEmptySubsequences: false) { $0 == "," || $0 == "." }
            guard seconds.count == 2, (2...3).contains(fields[0].utf8.count),
                  fields[1].utf8.count == 2, seconds[0].utf8.count == 2, seconds[1].utf8.count == 3
            else { return false }
            func digits(_ field: Substring) -> Bool { field.utf8.allSatisfy { (48...57).contains($0) } }
            return digits(fields[0]) && digits(seconds[1])
                && (Int(fields[1]).map { digits(fields[1]) && $0 < 60 } ?? false)
                && (Int(seconds[0]).map { digits(seconds[0]) && $0 < 60 } ?? false)
        }
        guard fullStamp(Substring(sides[0].trimmingCharacters(in: .whitespaces))), fullStamp(last) else { return nil }
        return interval
    }

    private static func parseSRTTime(_ str: String) -> TimeInterval? {
        // 00:01:23,456
        let clean = str.replacingOccurrences(of: ",", with: ".")
        return parseColonTime(clean)
    }

    private static func parseVTTTime(_ str: String) -> TimeInterval? {
        // 00:01:23.456 or 01:23.456
        parseColonTime(str)
    }

    private static func parseASSTime(_ str: String) -> TimeInterval? {
        // 0:01:23.45
        parseColonTime(str)
    }

    private static func parseColonTime(_ str: String) -> TimeInterval? {
        guard str.count <= 48 else { return nil }
        let parts = str.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2 || parts.count == 3 else { return nil }
        guard parts.allSatisfy({ !$0.hasPrefix("-") }) else { return nil }

        if parts.count == 3 {
            guard let h = Double(parts[0]),
                  let m = Double(parts[1]),
                  let s = Double(parts[2]),
                  h >= 0,
                  m >= 0,
                  s >= 0 else { return nil }
            let value = h * 3600 + m * 60 + s
            return value.isFinite && value <= maximumTimestampSeconds ? value : nil
        } else {
            guard let m = Double(parts[0]),
                  let s = Double(parts[1]),
                  m >= 0,
                  s >= 0 else { return nil }
            let value = m * 60 + s
            return value.isFinite && value <= maximumTimestampSeconds ? value : nil
        }
    }

    private static func orderedTimes(start: TimeInterval, end: TimeInterval) -> (TimeInterval, TimeInterval) {
        guard end < start else { return (start, end) }
        return (end, start)
    }

    private static func stripVTTMarkup(from text: String) -> String {
        let visible = stripDelimitedMarkup(from: webVTTWithoutRubyReadings(text),
                                           open: "<", close: ">", preservesVTTVoice: true)
        return decodeVTTEntities(visible)
    }

    static func webVTTAlignmentText(from payload: String) -> String {
        // A displayed speaker label is synthesized by this app. Neither it
        // nor a ruby reading establishes the direction of the authored cue.
        decodeVTTEntities(stripDelimitedMarkup(from: webVTTWithoutRubyReadings(payload), open: "<", close: ">"))
    }

    struct WebVTTRubySpan {
        struct Pair {
            let base: Substring
            let reading: Substring
        }
        let pairs: [Pair]
        let end: String.Index
    }

    /// A bounded ruby span with plain base/reading groups. Recognize the
    /// optional last rt end tag, but never remove text from an unclosed span
    /// or a standalone rt tag. Entities are decoded by the caller once.
    static func webVTTRubySpan(in payload: String, at start: String.Index) -> WebVTTRubySpan? {
        guard payload[start...].hasPrefix("<ruby") else { return nil }
        let region = payload[start...].prefix(1_024)
        func tag(at index: String.Index) -> (name: Substring, end: String.Index)? {
            guard index < region.endIndex, region[index] == "<" else { return nil }
            let next = region.index(after: index)
            guard let end = region[next...].prefix(maximumMarkupTagCharacters + 1).firstIndex(of: ">") else { return nil }
            return (region[next..<end], region.index(after: end))
        }
        func opens(_ token: Substring, _ name: String) -> Bool {
            guard let fields = webVTTSpanFields(token) else { return false }
            return fields.name == name && fields.annotation.isEmpty
        }
        func usable(_ text: Substring) -> Bool {
            !text.isEmpty && text.count <= 128 && !text.allSatisfy(\.isWhitespace)
                && !text.unicodeScalars.contains { $0.properties.generalCategory == .control }
        }
        guard let opening = tag(at: start), opens(opening.name, "ruby") else { return nil }
        var cursor = opening.end
        var pairs: [WebVTTRubySpan.Pair] = []
        while pairs.count < 16 {
            guard let next = region[cursor...].firstIndex(of: "<"),
                  let annotation = tag(at: next) else { return nil }
            let base = region[cursor..<next]
            if annotation.name == "/ruby", !pairs.isEmpty, base.allSatisfy(\.isWhitespace) {
                return .init(pairs: pairs, end: annotation.end)
            }
            guard usable(base), opens(annotation.name, "rt"),
                  let boundary = region[annotation.end...].firstIndex(of: "<"),
                  let ending = tag(at: boundary) else { return nil }
            let reading = region[annotation.end..<boundary]
            guard usable(reading), ending.name == "/rt" || ending.name == "/ruby" else { return nil }
            pairs.append(.init(base: base, reading: reading))
            if ending.name == "/ruby" { return .init(pairs: pairs, end: ending.end) }
            cursor = ending.end
        }
        if let close = region[cursor...].firstIndex(where: { !$0.isWhitespace }),
           let ending = tag(at: close), ending.name == "/ruby" {
            return .init(pairs: pairs, end: ending.end)
        }
        return nil
    }

    private static func webVTTWithoutRubyReadings(_ text: String) -> String {
        guard text.contains("<ruby") else { return text }
        var output = "", cursor = text.startIndex
        while let start = text.range(of: "<ruby", range: cursor..<text.endIndex)?.lowerBound {
            output += text[cursor..<start]
            if let ruby = webVTTRubySpan(in: text, at: start) {
                for pair in ruby.pairs { output += pair.base }
                cursor = ruby.end
            } else {
                // Leave malformed/unsupported markup for the usual plain
                // recovery rather than dropping its possibly spoken words.
                output += "<ruby"
                cursor = text.index(start, offsetBy: 5)
            }
        }
        output += text[cursor...]
        return output
    }

    enum WebVTTVoiceTag {
        case start(speaker: String?)
        case end
    }

    static func webVTTVoiceTag(_ tag: Substring) -> WebVTTVoiceTag? {
        if tag == "/v" { return .end }
        guard tag.first == "v", let fields = webVTTSpanFields(tag), fields.name == "v" else { return nil }
        return .start(speaker: fields.annotation.isEmpty ? nil : fields.annotation)
    }

    enum WebVTTContainer: Equatable, Sendable {
        case classes, language
    }

    enum WebVTTContainerTag {
        case start(WebVTTContainer)
        case end(WebVTTContainer)
    }

    static func webVTTContainerTag(_ tag: Substring) -> WebVTTContainerTag? {
        if tag == "/c" { return .end(.classes) }
        if tag == "/lang" { return .end(.language) }
        guard tag.first == "c" || tag.first == "l", let fields = webVTTSpanFields(tag) else { return nil }
        if fields.name == "c", fields.annotation.isEmpty { return .start(.classes) }
        guard fields.name == "lang" else { return nil }
        // Recognize the bounded language marker without using it to change
        // the track's language, the viewer's typography or any account setting.
        let parts = fields.annotation.utf8.split(separator: 45, omittingEmptySubsequences: false)
        func isLetter(_ byte: UInt8) -> Bool { (65...90).contains(byte) || (97...122).contains(byte) }
        guard let primary = parts.first, primary.allSatisfy(isLetter),
              parts.allSatisfy({ (1...8).contains($0.count) &&
                  $0.allSatisfy { isLetter($0) || (48...57).contains($0) } }) else { return nil }
        return .start(.language)
    }

    private static func webVTTSpanFields(_ tag: Substring) -> (name: Substring, annotation: String)? {
        let nameEnd = tag.firstIndex(where: { $0 == " " || $0 == "\t" }) ?? tag.endIndex
        let classes = tag[..<nameEnd].split(separator: ".", omittingEmptySubsequences: false)
        guard let name = classes.first, classes.dropFirst().allSatisfy({ name in
            !name.isEmpty && !name.contains(where: { $0.isWhitespace || "<>&".contains($0) })
        }) else { return nil }
        let annotation = tag[nameEnd...].trimmingCharacters(in: .whitespaces)
        guard !annotation.contains(where: \.isNewline) else { return nil }
        return (name, annotation)
    }

    static func webVTTSpeakerPrefix(_ name: String, after character: Character?) -> String {
        let separator = character.map { $0.isWhitespace ? "" : "\n" } ?? ""
        return separator + name + ": "
    }

    static func isSubRipLineBreakTag(_ tag: Substring) -> Bool {
        guard tag.utf8.count <= maximumSubRipInlineTagCharacters, tag.prefix(2).lowercased() == "br" else {
            return false
        }
        let ending = tag.dropFirst(2).drop(while: { $0 == " " || $0 == "\t" })
        return ending.isEmpty || ending == "/"
    }

    /// SubRip uses a small set of HTML-like styling tags, but writers also use
    /// angle brackets for dialogue. Escape other open brackets before the plain
    /// and styled paths see the payload. Do not decode already escaped text here.
    static func normalizedSubRipMarkup(_ source: String) -> String {
        guard source.contains("<") else { return source }
        var result = ""
        result.reserveCapacity(source.utf8.count)
        var cursor = source.startIndex
        while cursor < source.endIndex {
            let start = source[cursor...].firstIndex(of: "<") ?? source.endIndex
            result.append(contentsOf: source[cursor..<start])
            guard start < source.endIndex else { break }
            let body = source.index(after: start)
            cursor = body
            // A second '<' starts a new candidate; a later legitimate tag
            // must not swallow the preceding literal comparison or line.
            if let end = source[body...].prefix(maximumMarkupTagCharacters + 1)
                .firstIndex(where: { $0 == ">" || $0 == "<" || $0.isNewline }), source[end] == ">" {
                let tag = source[body..<end]
                let key = tag.lowercased()
                let name = key.split(maxSplits: 1, whereSeparator: { $0 == " " || $0 == "\t" }).first
                switch key {
                case "b", "/b", "i", "/i", "u", "/u":
                    result += "<\(key)>"
                case _ where isSubRipLineBreakTag(tag):
                    result += "<br>"
                case "/font", "s", "/s":
                    break
                case _ where name == "font" || name == "br":
                    // Keep dialogue, not arbitrary font/line-break attributes.
                    break
                default:
                    result += "&lt;"
                    continue
                }
                cursor = source.index(after: end)
            } else {
                result += "&lt;"
            }
        }
        return result
    }

    static func plainTextFromCuePayload(_ payload: String, preservesSubRipLineBreaks: Bool = false) -> String {
        return decodeVTTEntities(stripDelimitedMarkup(from: payload, open: "<", close: ">",
                                                         preservesSubRipLineBreaks: preservesSubRipLineBreaks))
    }

    static func decodeVTTEntities(_ visible: String) -> String {
        guard visible.contains("&") else { return visible }
        // Decode once, after removing actual tags. An authored literal
        // &amp;lt; stays &lt; rather than turning into a second-level escape.
        var result = "", index = visible.startIndex
        while index < visible.endIndex {
            if visible[index] == "&", let end = visible[index...].prefix(6).firstIndex(of: ";") {
                let character: Character?
                switch visible[index...end] {
                case "&amp;": character = "&"
                case "&lt;": character = "<"
                case "&gt;": character = ">"
                case "&nbsp;": character = "\u{00a0}"
                case "&lrm;": character = "\u{200e}"
                case "&rlm;": character = "\u{200f}"
                default: character = nil
                }
                if let character {
                    result.append(character)
                    index = visible.index(after: end)
                    continue
                }
            }
            result.append(visible[index])
            visible.formIndex(after: &index)
        }
        return result
    }

    private static func stripDelimitedMarkup(
        from text: String,
        open: Character,
        close: Character,
        preservesVTTVoice: Bool = false,
        preservesSubRipLineBreaks: Bool = false
    ) -> String {
        var result = ""
        result.reserveCapacity(min(text.utf8.count, maximumCueTextCharacters))
        var resultCount = 0
        var tag = ""
        var tagCount = 0
        var isInsideTag = false

        func appendVisible<S: StringProtocol>(_ value: S) {
            guard resultCount < maximumCueTextCharacters else { return }
            let addition = value.prefix(maximumCueTextCharacters - resultCount)
            result.append(contentsOf: addition)
            resultCount += addition.count
        }

        for character in text {
            guard resultCount < maximumCueTextCharacters else { break }
            if !isInsideTag {
                if character == open {
                    isInsideTag = true
                    tag.removeAll(keepingCapacity: true)
                    tagCount = 0
                } else {
                    appendVisible(String(character))
                }
                continue
            }

            if character == close {
                if preservesVTTVoice, case .start(let speaker?) = webVTTVoiceTag(tag[...]) {
                    appendVisible(webVTTSpeakerPrefix(speaker, after: result.last))
                } else if preservesSubRipLineBreaks, isSubRipLineBreakTag(tag[...]) {
                    appendVisible("\n")
                }
                isInsideTag = false
            } else if tagCount < maximumMarkupTagCharacters {
                tag.append(character)
                tagCount += 1
            } else {
                appendVisible(String(open))
                appendVisible(tag)
                appendVisible(String(character))
                isInsideTag = false
            }
        }

        if isInsideTag {
            appendVisible(String(open))
            appendVisible(tag)
        }
        return result
    }

    private static func normalizeNewlines(_ value: String) -> String {
        // Treat only a leading marker as a file signature. An interior
        // scalar may be dialogue and must not invalidate the first header.
        value
            .trimmingPrefixBOM()
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    private static func boundedNormalizedContent(_ value: String) -> String? {
        guard value.utf8.count <= maximumInputBytes else { return nil }
        return normalizeNewlines(value)
    }

    private static func boundedCueText(_ value: String) -> String {
        return String(value.prefix(maximumCueTextCharacters))
    }
}

extension SubtitleParser {
    /// SUB and TXT are ambiguous extensions. Only a timed grammar is
    /// accepted; an arbitrary text document is not a subtitle track.
    static func parseTimedSidecar(_ content: String, frameRate: Double? = nil) -> [SubtitleCue] {
        guard let body = boundedNormalizedContent(content) else { return [] }
        let prefix = body.prefix(16_384).lowercased()
        if hasSubRipSignature(in: prefix) { return [] }
        if prefix.contains("<sami") || prefix.contains("<sync ") { return parseSAMI(body) }
        let lines = body.split(separator: "\n", omittingEmptySubsequences: false).prefix(maximumParsedLineCount)
        var result: [SubtitleCue] = []
        var pending: (start: Double, text: String)?
        // Same default as FFmpeg's MicroDVD demuxer; prefer the file's
        // explicit rate, then the movie rate when available.
        var fps = frameRate.flatMap { (1...240).contains($0) ? $0 : nil } ?? 23.976
        func add(_ start: Double, _ end: Double, _ text: String) {
            guard result.count < maximumCueCount, start >= 0, end > start, end <= maximumTimestampSeconds else { return }
            let plain = plainTextFromCuePayload(text, preservesSubRipLineBreaks: true).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !plain.isEmpty else { return }
            result.append(.init(id: result.count + 1, startTime: start, endTime: end, text: boundedCueText(plain)))
        }
        func finish(at next: Double?) {
            if let pending { add(pending.start, next ?? pending.start + 5, pending.text) }
            pending = nil
        }
        func text(_ body: Substring, microDVD: Bool) -> String {
            body.split(separator: "|").prefix(maximumLinesPerCue).map { line in
                var line = line
                if microDVD {
                    while line.first == "{", let close = line.prefix(maximumMarkupTagCharacters).firstIndex(of: "}"),
                          line[..<close].contains(":") {
                        line = line[line.index(after: close)...]
                    }
                } else if line.first == "/" { line = line.dropFirst() }
                return String(line)
            }.joined(separator: "\n")
        }
        var index = 0
        while index < lines.endIndex, result.count < maximumCueCount {
            let raw = lines[index]
            index += 1
            guard raw.utf8.count <= 32_768 else { continue }
            let line = raw.trimmingCharacters(in: .whitespaces)
            let microDVD = line.first == "{"
            if microDVD || line.first == "[" {
                let close: Character = microDVD ? "}" : "]"
                guard let first = line.prefix(50).firstIndex(of: close) else { continue }
                let key = line[line.index(after: line.startIndex)..<first]
                let rest = line[line.index(after: first)...]
                // SubViewer 1 and bracketed TXT use the following timestamp
                // as the end of the line, including a blank clearing marker.
                if !microDVD, key.contains(":"), let start = parseColonTime(String(key)) {
                    finish(at: start)
                    if !rest.isEmpty {
                        pending = (start, text(rest, microDVD: false))
                    } else if index < lines.endIndex, !lines[index].isEmpty, !lines[index].hasPrefix("[") {
                        pending = (start, text(lines[index].prefix(maximumCueTextCharacters), microDVD: false))
                        index += 1
                    }
                    continue
                }
                guard let start = Int(key), start >= 0, rest.first == line.first,
                      let second = rest.prefix(24).firstIndex(of: close) else { continue }
                let endToken = rest[rest.index(after: rest.startIndex)..<second]
                let payload = rest[rest.index(after: second)...]
                if microDVD, result.isEmpty, start <= 1, let rate = Double(payload), (3...240).contains(rate) {
                    fps = rate
                    continue
                }
                let scale = microDVD ? fps : 10
                let from = Double(start) / scale
                finish(at: from)
                let visible = text(payload, microDVD: microDVD)
                if endToken.isEmpty { pending = (from, visible) }
                else if let end = Int(endToken) { add(from, Double(end) / scale, visible) }
            } else if line.first?.isNumber == true {
                let times = line.split(separator: ",", maxSplits: 1)
                if times.count == 2, let start = parseColonTime(String(times[0])), let end = parseColonTime(String(times[1])) {
                    var payload: [String] = []
                    while index < lines.endIndex, !lines[index].isEmpty, payload.count < maximumLinesPerCue {
                        payload.append(String(lines[index].prefix(maximumCueTextCharacters)))
                        index += 1
                    }
                    add(start, end, payload.joined(separator: "\n").replacingOccurrences(of: "[br]", with: "\n", options: .caseInsensitive))
                    continue
                }
                // TMPlayer / VPlayer: hh:mm:ss:dialogue (or '=' separator).
                let fields = line.split(maxSplits: 3, omittingEmptySubsequences: false, whereSeparator: { $0 == ":" || $0 == "=" })
                guard fields.count == 4, let start = parseColonTime(fields.prefix(3).joined(separator: ":")) else { continue }
                finish(at: start)
                pending = (start, text(fields[3], microDVD: false))
            }
        }
        finish(at: nil)
        return result
    }

    private static func parseSAMI(_ body: String) -> [SubtitleCue] {
        // Parse only SYNC boundaries and text. Never load markup resources.
        guard let marker = try? NSRegularExpression(pattern: #"(?i)<sync\b[^>]{0,256}?\bstart\s*=\s*["']?(\d{1,12})["']?[^>]{0,256}>"#) else { return [] }
        let source = body as NSString
        var result: [SubtitleCue] = []
        var pending: (start: Double, offset: Int)?
        func finish(_ end: Double?, before limit: Int) {
            guard let pending, limit >= pending.offset, result.count < maximumCueCount else { return }
            let until = end ?? pending.start + 5
            guard until > pending.start, until <= maximumTimestampSeconds else { return }
            let raw = source.substring(with: NSRange(location: pending.offset, length: min(32_768, limit - pending.offset)))
            let plain = plainTextFromCuePayload(raw, preservesSubRipLineBreaks: true)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !plain.isEmpty {
                result.append(.init(id: result.count + 1, startTime: pending.start, endTime: until, text: boundedCueText(plain)))
            }
        }
        marker.enumerateMatches(in: body, range: NSRange(location: 0, length: source.length)) { match, _, stop in
            guard let match, let ms = Double(source.substring(with: match.range(at: 1))) else { return }
            finish(ms / 1_000, before: match.range.location)
            pending = (ms / 1_000, NSMaxRange(match.range))
            if result.count >= maximumCueCount { stop.pointee = true }
        }
        finish(nil, before: source.length)
        return result
    }
}

private extension String {
    func trimmingPrefixBOM() -> String {
        guard let first = unicodeScalars.first, first == UnicodeScalar(0xFEFF) else { return self }
        return String(dropFirst())
    }
}
