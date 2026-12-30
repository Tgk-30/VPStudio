import Foundation

/// WebM keeps the identifier and settings on two lines before the cue payload.
/// They are not subtitle text and must survive native HLS publication separately.
struct NativeWebVTTCue: Sendable, Equatable {
    enum Failure: Error, Equatable { case malformed, limitExceeded, invalidTiming }
    let identifier: String?
    let settings: String?
    let text: String
    var byteCount: Int { (identifier?.utf8.count ?? 0) + (settings?.utf8.count ?? 0) + text.utf8.count + 2 }

    init(block: Data) throws {
        guard block.count <= 32_768 else { throw Failure.limitExceeded }
        guard let source = String(data: block, encoding: .utf8) else { throw Failure.malformed }
        let normalized = Self.normalized(source)
        let fields = normalized.split(separator: "\n", maxSplits: 2, omittingEmptySubsequences: false)
        guard fields.count == 3 else { throw Failure.malformed }
        try self.init(identifier: String(fields[0]), settings: String(fields[1]), text: String(fields[2]))
    }

    /// Matroska stores cue text in the Block and the settings/identifier in
    /// BlockAdditional, in the reverse order to the legacy WebM mapping.
    init(matroskaText: String, addition: Data?) throws {
        guard let addition else {
            try self.init(identifier: nil, settings: nil, text: matroskaText)
            return
        }
        guard addition.count <= 16_384 else { throw Failure.limitExceeded }
        guard let source = String(data: addition, encoding: .utf8) else { throw Failure.malformed }
        let value = Self.normalized(source)
        guard !Self.hasControl(value) else { throw Failure.malformed }
        // Muxers may strip the final LF. Any remaining lines are comments,
        // not caption text or content to forward into the HLS document.
        let fields = value.split(separator: "\n", maxSplits: 2, omittingEmptySubsequences: false)
        guard fields.count >= 2 else { throw Failure.malformed }
        try self.init(identifier: String(fields[1]), settings: String(fields[0]), text: matroskaText)
    }

    /// FFmpeg exposes the first two WebM lines as packet side data instead.
    init(identifier: String?, settings: String?, text: String) throws {
        guard (identifier?.utf8.count ?? 0) <= 4_096, (settings?.utf8.count ?? 0) <= 4_096,
              text.utf8.count <= 32_768 else { throw Failure.limitExceeded }
        let id = identifier.flatMap { $0.isEmpty ? nil : $0 }
        let settings = settings.flatMap { $0.isEmpty ? nil : $0 }
        for value in [id, settings].compactMap({ $0 }) {
            guard !value.contains("\n"), !value.contains("\r"), !value.contains("-->"),
                  !Self.hasControl(value) else { throw Failure.malformed }
        }
        if let id {
            guard !["WEBVTT", "STYLE", "REGION", "NOTE"].contains(id),
                  !id.hasPrefix("NOTE "), !id.hasPrefix("NOTE\t") else { throw Failure.malformed }
        }
        let payload = Self.normalized(text)
        guard (id?.utf8.count ?? 0) + (settings?.utf8.count ?? 0) + payload.utf8.count + 2 <= 32_768 else { throw Failure.limitExceeded }
        guard !payload.isEmpty, !payload.hasPrefix("\n"), !payload.hasSuffix("\n"),
              !payload.contains("\n\n"), !payload.contains("-->"), !Self.hasControl(payload) else { throw Failure.malformed }
        self.identifier = id; self.settings = settings; self.text = payload
    }

    /// Preserve WebVTT tags, entities and positioning. Inline karaoke timestamps
    /// share the cue's original media epoch, so shift them with that same clock.
    func authoredText(offsetMilliseconds: Int64, startMilliseconds: Int64, endMilliseconds: Int64,
                      adjustment: NativeSubtitleWebVTT.Adjustment? = nil) throws -> String {
        guard offsetMilliseconds >= 0, startMilliseconds >= 0, endMilliseconds > startMilliseconds else { throw Failure.invalidTiming }
        let expression = try NSRegularExpression(pattern: #"<((?:[0-9]{2,}:)?[0-9]{2}:[0-9]{2}\.[0-9]{3})>"#)
        let source = text as NSString
        let matches = expression.matches(in: text, range: NSRange(location: 0, length: source.length))
        guard matches.count <= 1_024 else { throw Failure.limitExceeded }
        var result = "", cursor = 0, previous: Int64?
        for match in matches {
            let value = source.substring(with: match.range(at: 1))
            guard let raw = Self.timestampTagMilliseconds(value[...]) else { throw Failure.invalidTiming }
            let shifted = raw.addingReportingOverflow(offsetMilliseconds)
            guard !shifted.overflow, shifted.partialValue >= startMilliseconds,
                  shifted.partialValue < endMilliseconds,
                  previous.map({ shifted.partialValue > $0 }) ?? true else { throw Failure.invalidTiming }
            result += source.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            cursor = NSMaxRange(match.range); previous = shifted.partialValue
            let time = try adjustment?.displayTime(shifted.partialValue) ?? shifted.partialValue
            // Keep the words when an inline highlight lands outside the movie.
            if let adjustment, !adjustment.movie.contains(time) || !adjustment.movie.contains(shifted.partialValue) { continue }
            result += String(format: "<%02lld:%02lld:%02lld.%03lld>", time / 3_600_000, time / 60_000 % 60, time / 1_000 % 60, time % 1_000)
        }
        result += source.substring(from: cursor)
        return result
    }

    static func timestampTagMilliseconds(_ value: Substring) -> Int64? {
        guard value.utf8.count <= 24 else { return nil }
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count), let tail = parts.last else { return nil }
        func digits(_ field: Substring, count: Int? = nil) -> Int64? {
            guard !field.isEmpty, count == nil || field.utf8.count == count,
                  field.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
            return Int64(field)
        }
        let secondsFields = tail.split(separator: ".", omittingEmptySubsequences: false)
        guard secondsFields.count == 2, let minutes = digits(parts[parts.count - 2], count: 2), minutes < 60,
              let seconds = digits(secondsFields[0], count: 2), seconds < 60,
              let milliseconds = digits(secondsFields[1], count: 3) else { return nil }
        let hours: Int64
        if parts.count == 3 {
            guard parts[0].utf8.count >= 2, let value = digits(parts[0]),
                  value <= (Int64.max - 3_600_000) / 3_600_000 else { return nil }
            hours = value
        } else {
            hours = 0
        }
        return hours * 3_600_000 + minutes * 60_000 + seconds * 1_000 + milliseconds
    }

    private static func normalized(_ value: String) -> String {
        value.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }
    private static func hasControl(_ value: String) -> Bool {
        value.unicodeScalars.contains { $0.properties.generalCategory == .control && $0 != "\n" && $0 != "\t" }
    }
}

extension NativeWebVTTCue {
    typealias MatroskaHeader = PortableStyles

    /// Share the same bounded emphasis subset between CodecPrivate and
    /// imported WebVTT. Never forward stylesheet or region data to AVKit.
    struct PortableStyles: Sendable {
        static let maximumStyleBytes = 64 * 1_024
        private typealias Emphasis = NativeWindowCaptionContent.Emphasis

        private struct Style: Sendable {
            var enabled: Emphasis = []
            var disabled: Emphasis = []

            mutating func set(_ value: Bool, for emphasis: Emphasis) {
                if value {
                    enabled.insert(emphasis)
                    disabled.remove(emphasis)
                } else {
                    disabled.insert(emphasis)
                    enabled.remove(emphasis)
                }
            }

            func applying(to emphasis: Emphasis) -> Emphasis {
                emphasis.subtracting(disabled).union(enabled)
            }
        }

        private struct Rule: Sendable {
            let className: String?
            let style: Style
        }

        private let global: Emphasis
        private let classRules: [Rule]
        var hasEmphasis: Bool { !global.isEmpty || !classRules.isEmpty }

        init?(_ bytes: Data) {
            guard bytes.count <= Self.maximumStyleBytes, let source = String(data: bytes, encoding: .utf8) else { return nil }
            let normalized = NativeWebVTTCue.normalized(source)
            guard !NativeWebVTTCue.hasControl(normalized) else { return nil }
            let header = normalized.hasPrefix("\u{feff}") ? String(normalized.dropFirst()) : normalized
            let blocks = header.components(separatedBy: "\n\n")
            guard let first = blocks.first, !first.contains("-->") else { return nil }
            let signature = first.hasSuffix("\n") ? String(first.dropLast()) : first
            guard !signature.contains("\n"),
                  signature == "WEBVTT" || signature.hasPrefix("WEBVTT ") || signature.hasPrefix("WEBVTT\t") else { return nil }
            var styles: [String] = []
            for block in blocks.dropFirst() {
                let lines = block.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
                guard let rawHeading = lines.first else { continue }
                let heading = rawHeading.trimmingCharacters(in: .whitespaces)
                if heading.isEmpty || heading == "NOTE" || heading.hasPrefix("NOTE ") || heading.hasPrefix("NOTE\t") {
                    // A blank heading cannot make a later cue or timestamp map
                    // look like part of an otherwise valid header.
                    guard !heading.isEmpty || block.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                    continue
                }
                guard lines.count == 2, !block.contains("-->") else { return nil }
                if heading == "REGION" {
                    // Region layout/scroll is not portable. Leave the cue
                    // words available using their ordinary dialogue layout.
                    continue
                }
                guard heading == "STYLE" else { return nil }
                styles.append(String(lines[1]))
            }
            self.init(styleBlocks: styles)
        }

        init?(styleBlocks: [String]) {
            var rules: [Rule] = []
            var allowance = Self.maximumStyleBytes
            for block in styleBlocks {
                let bytes = block.utf8.count
                guard bytes <= allowance, !block.contains("-->"), !NativeWebVTTCue.hasControl(block),
                      let css = Self.styleRules(block), rules.count + css.count <= 128 else { return nil }
                allowance -= bytes
                rules += css
            }
            global = rules.filter { $0.className == nil }.reduce(Emphasis()) { $1.style.applying(to: $0) }
            classRules = rules.filter { $0.className != nil }
        }

        func applying(to cue: NativeWebVTTCue) -> NativeWebVTTCue {
            guard hasEmphasis else { return cue }
            let tags: [(Character, Emphasis)] = [("b", .bold), ("i", .italic), ("u", .underline)]
            struct Span {
                let name: String
                let css: Emphasis
                var authored: Emphasis
            }
            var stack: [Span] = []
            var output = ""
            var cursor = cue.text.startIndex
            var elements = 0

            func appendText(_ text: Substring) {
                let css = stack.last?.css ?? global
                let authored = stack.last?.authored ?? []
                let applied = tags.filter { css.subtracting(authored).contains($0.1) }
                for (tag, _) in applied { output += "<\(tag)>" }
                output += text
                for (tag, _) in applied.reversed() { output += "</\(tag)>" }
            }

            while cursor < cue.text.endIndex {
                if cue.text[cursor] != "<" {
                    let end = cue.text[cursor...].firstIndex(of: "<") ?? cue.text.endIndex
                    appendText(cue.text[cursor..<end])
                    cursor = end
                } else if let ruby = SubtitleParser.webVTTRubySpan(in: cue.text, at: cursor) {
                    // Rewrap the complete ruby node; do not inject tags
                    // inside its pronunciation or change its plain text.
                    appendText(cue.text[cursor..<ruby.end])
                    cursor = ruby.end
                } else {
                    let start = cue.text.index(after: cursor)
                    guard let end = cue.text[start...].prefix(SubtitleParser.maximumMarkupTagCharacters + 1)
                        .firstIndex(of: ">") else { return cue }
                    let tag = cue.text[start..<end]
                    if tag.hasPrefix("/") {
                        guard stack.popLast()?.name == String(tag.dropFirst()) else { return cue }
                    } else if NativeWebVTTCue.timestampTagMilliseconds(tag) == nil {
                        guard stack.count < 32 else { return cue }
                        let fields = tag.prefix { $0 != " " && $0 != "\t" }.split(separator: ".")
                        guard let name = fields.first else { return cue }
                        let markup = tags.first { tag == String($0.0) }?.1
                        guard markup != nil || SubtitleParser.webVTTContainerTag(tag) != nil
                                || SubtitleParser.webVTTVoiceTag(tag) != nil else { return cue }
                        let inherited = stack.last?.css ?? global
                        let classes = Set(fields.dropFirst().map(String.init))
                        let css = classRules.reduce(inherited) { emphasis, rule in
                            rule.className.map(classes.contains) == true ? rule.style.applying(to: emphasis) : emphasis
                        }
                        stack.append(Span(name: String(name), css: css,
                                          authored: (stack.last?.authored ?? []).union(markup ?? [])))
                    }
                    cursor = cue.text.index(after: end)
                    output += cue.text[cue.text.index(before: start)..<cursor]
                }
                elements += 1
                guard elements <= 1_024, output.utf8.count <= 32_768 else { return cue }
            }
            guard stack.isEmpty || (stack.count == 1 && stack[0].name == "v") else { return cue }
            return (try? NativeWebVTTCue(identifier: cue.identifier, settings: cue.settings, text: output)) ?? cue
        }

        private static func styleRules(_ css: String) -> [Rule]? {
            let stripped = Self.removingComments(css).trimmingCharacters(in: .whitespacesAndNewlines)
            if stripped.isEmpty { return [] }
            guard stripped.contains("{") && stripped.contains("}") || stripped.hasPrefix("@") && stripped.hasSuffix(";")
            else { return nil }
            // Only complete top-level rules can format a cue. A rule
            // inside an unsupported at-rule must not apply unconditionally.
            var pairs: [(Substring, Substring)] = []
            var declarationStart: String.Index?
            var ruleStart = stripped.startIndex
            var quote: Character?
            var depth = 0
            var escaped = false
            var nested = false
            for at in stripped.indices {
                let ch = stripped[at]
                if escaped { escaped = false; continue }
                if ch == "\\" { escaped = true; continue }
                if let active = quote {
                    if active == ch { quote = nil }
                    continue
                }
                if ch == "'" || ch == "\"" { quote = ch; continue }
                if ch == "{" {
                    if depth == 0 {
                        declarationStart = at
                        nested = false
                    } else { nested = true }
                    depth += 1
                } else if ch == "}", depth > 0 {
                    depth -= 1
                    if depth == 0 {
                        if let start = declarationStart, !nested {
                            pairs.append((stripped[ruleStart..<start], stripped[stripped.index(after: start)..<at]))
                            guard pairs.count <= 128 else { return nil }
                        }
                        ruleStart = stripped.index(after: at)
                    }
                } else if ch == ";", depth == 0 {
                    ruleStart = stripped.index(after: at)
                }
            }
            return pairs.compactMap { selectorText, declarations in
                let selector = selectorText.trimmingCharacters(in: .whitespacesAndNewlines)
                let name: String?
                if selector == "::cue" {
                    name = nil
                } else {
                    guard selector.hasPrefix("::cue(."), selector.hasSuffix(")") else { return nil }
                    let value = selector.dropFirst(7).dropLast()
                    guard (1...64).contains(value.utf8.count), value.utf8.allSatisfy({
                        (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
                    }) else { return nil }
                    name = String(value)
                }
                var style = Style()
                for declaration in Self.splitDeclarations(declarations) {
                    let pair = declaration.split(separator: ":", maxSplits: 1)
                    guard pair.count == 2 else { continue }
                    let key = pair[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    let value = pair[1].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    switch (key, value) {
                    case ("font-weight", "bold"), ("font-weight", "700"), ("font-weight", "800"), ("font-weight", "900"):
                        style.set(true, for: .bold)
                    case ("font-weight", "normal"), ("font-weight", "400"): style.set(false, for: .bold)
                    case ("font-style", "italic"), ("font-style", "oblique"): style.set(true, for: .italic)
                    case ("font-style", "normal"): style.set(false, for: .italic)
                    case ("text-decoration", "underline"): style.set(true, for: .underline)
                    case ("text-decoration", "none"): style.set(false, for: .underline)
                    default: break
                    }
                }
                return style.enabled.isEmpty && style.disabled.isEmpty ? nil : Rule(className: name, style: style)
            }
        }

        /// Scan once, treating a marker inside a quoted value as data. An
        /// unfinished comment consumes the rest of this optional stylesheet.
        private static func removingComments(_ css: String) -> String {
            let bytes = Array(css.utf8)
            var clean: [UInt8] = []
            clean.reserveCapacity(bytes.count)
            var at = 0
            var quote: UInt8?
            while at < bytes.count {
                let ch = bytes[at]
                if ch == 92 { // Escape.
                    clean.append(ch)
                    at += 1
                    if at < bytes.count { clean.append(bytes[at]); at += 1 }
                    continue
                }
                if let active = quote {
                    if active == ch { quote = nil }
                } else if ch == 34 || ch == 39 {
                    quote = ch
                } else if ch == 47, at + 1 < bytes.count, bytes[at + 1] == 42 {
                    clean.append(32)
                    at += 2
                    while at + 1 < bytes.count && !(bytes[at] == 42 && bytes[at + 1] == 47) { at += 1 }
                    guard at + 1 < bytes.count else { break }
                    at += 2
                    continue
                }
                clean.append(ch)
                at += 1
            }
            return String(decoding: clean, as: UTF8.self)
        }

        private static func splitDeclarations(_ css: Substring) -> [Substring] {
            var declarations: [Substring] = []
            var start = css.startIndex
            var quote: Character?
            var parentheses = 0
            var escaped = false
            for at in css.indices {
                let ch = css[at]
                if escaped { escaped = false; continue }
                if ch == "\\" { escaped = true; continue }
                if let active = quote {
                    if active == ch { quote = nil }
                    continue
                }
                if ch == "'" || ch == "\"" { quote = ch }
                else if ch == "(" { parentheses += 1 }
                else if ch == ")" { parentheses = max(0, parentheses - 1) }
                else if ch == ";", parentheses == 0 {
                    declarations.append(css[start..<at])
                    start = css.index(after: at)
                }
            }
            if quote == nil, parentheses == 0 { declarations.append(css[start...]) }
            return declarations
        }
    }
}
