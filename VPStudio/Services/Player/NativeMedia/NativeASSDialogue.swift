import Foundation

/// Adapt bounded ASS/SSA dialogue to portable WebVTT. Matroska owns timing;
/// the script header supplies style defaults and the positioning canvas only.
enum NativeASSDialogue {
    enum Failure: Error, Equatable { case malformed, limitExceeded }

    fileprivate struct Emphasis: OptionSet, Sendable {
        let rawValue: UInt8
        static let bold = Self(rawValue: 1), italic = Self(rawValue: 2), underline = Self(rawValue: 4)
        private static let tags: [(Self, String)] = [(.bold, "b"), (.italic, "i"), (.underline, "u")]
        var open: String { Self.tags.filter { contains($0.0) }.map { "<\($0.1)>" }.joined() }
        var close: String { Self.tags.reversed().filter { contains($0.0) }.map { "</\($0.1)>" }.joined() }
    }

    fileprivate struct Anchor: Equatable, Sendable {
        let column: Int
        let row: Int
        static let bottomCenter = Self(column: 1, row: 0)

        init(column: Int, row: Int) { self.column = column; self.row = row }

        init?(_ value: Int, legacy: Bool) {
            if legacy {
                let column = (value & 3) - 1
                guard [1, 2, 3, 5, 6, 7, 9, 10, 11].contains(value) else { return nil }
                self.init(column: column, row: value < 4 ? 0 : value < 8 ? 2 : 1)
            } else {
                guard (1...9).contains(value) else { return nil }
                self.init(column: (value - 1) % 3, row: (value - 1) / 3)
            }
        }

        func settings(position: (x: Double, y: Double)?) -> String? {
            // Default dialogue stays in the viewer's ordinary caption area.
            guard position != nil || self != .bottomCenter else { return nil }
            let x = position?.x ?? [0.05, 0.50, 0.95][column]
            let y = position?.y ?? [0.95, 0.50, 0.05][row]
            let horizontal = ["line-left", "center", "line-right"][column]
            let vertical = ["end", "center", "start"][row]
            let align = ["left", "center", "right"][column]
            return "line:\(Self.percent(y)),\(vertical) position:\(Self.percent(x)),\(horizontal) align:\(align)"
        }

        private static func percent(_ fraction: Double) -> String {
            let hundredths = Int((fraction * 10_000).rounded())
            let digits = hundredths % 100
            return "\(hundredths / 100)" + (digits == 0 ? "%" : ".\(digits < 10 ? "0" : "")\(digits)%")
        }
    }

    static func staticAlignmentSettings(_ alignment: Int) -> String? {
        Anchor(alignment, legacy: false)?.settings(position: nil)
    }

    fileprivate struct Style: Sendable {
        var emphasis: Emphasis = []
        var anchor: Anchor = .bottomCenter
    }

    struct Header: Sendable {
        private static let maximumHeaderBytes = 128 * 1_024
        fileprivate var styles: [String: Style] = [:]
        fileprivate var width: Int?
        fileprivate var height: Int?
        fileprivate var wrapStyle: Int?
        fileprivate var hasScriptInfo = false

        init(codecPrivate: Data = Data()) {
            let text = codecPrivate.count <= Self.maximumHeaderBytes ? String(data: codecPrivate, encoding: .utf8) : nil
            self.init(text: text ?? "")
        }

        init(scriptPrefixOf script: String) {
            self.init(text: String(decoding: script.utf8.prefix(Self.maximumHeaderBytes), as: UTF8.self))
        }

        private init(text: String) {
            var section = "", columns: [String] = [], duplicateNames = Set<String>()
            for line in text.split(whereSeparator: \.isNewline) {
                guard line.utf8.count <= 4_096 else { continue }
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("[") {
                    section = trimmed.lowercased()
                    if section == "[script info]" { hasScriptInfo = true }
                    columns = []
                    continue
                }
                guard let colon = trimmed.firstIndex(of: ":") else { continue }
                let key = trimmed[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let payload = trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if section == "[script info]" {
                    guard let value = Int(payload) else { continue }
                    if key == "wrapstyle", (0...3).contains(value) { wrapStyle = value }
                    if (1...32_768).contains(value) {
                        if key == "playresx" { width = value }
                        if key == "playresy" { height = value }
                    }
                }
                guard section == "[v4+ styles]" || section == "[v4 styles]" else { continue }
                let values = payload.split(separator: ",", omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                if key == "format" {
                    let keys = values.map { $0.lowercased() }
                    columns = keys.count <= 32 && Set(keys).count == keys.count ? keys : []
                } else if key == "style", columns.count == values.count, styles.count < 128 {
                    let fields = Dictionary(uniqueKeysWithValues: zip(columns, values))
                    guard let raw = fields["name"], !raw.isEmpty, raw.utf8.count <= 256 else { continue }
                    // Legacy SSA permits a leading asterisk in style references.
                    let name = Self.styleName(raw)
                    guard !duplicateNames.contains(name) else { continue }
                    if styles[name] != nil {
                        duplicateNames.insert(name)
                        styles.removeValue(forKey: name)
                        continue
                    }
                    var style = Style()
                    for (key, emphasis) in [("bold", Emphasis.bold), ("italic", .italic), ("underline", .underline)] {
                        if let field = fields[key], let value = Int(field), value != 0 { style.emphasis.insert(emphasis) }
                    }
                    if let field = fields["alignment"], let value = Int(field),
                       let anchor = Anchor(value, legacy: section == "[v4 styles]") {
                        style.anchor = anchor
                    }
                    styles[name] = style
                }
            }
        }

        fileprivate static func styleName(_ name: String) -> String {
            name.hasPrefix("*") ? String(name.dropFirst()) : name
        }

        fileprivate func normalizedPosition(_ tag: Substring) -> (x: Double, y: Double)? {
            guard let width, let height, tag.hasPrefix("pos("), tag.hasSuffix(")") else { return nil }
            let fields = tag.dropFirst(4).dropLast().split(separator: ",", omittingEmptySubsequences: false)
            guard fields.count == 2, let x = Double(fields[0].trimmingCharacters(in: .whitespaces)),
                  let y = Double(fields[1].trimmingCharacters(in: .whitespaces)),
                  x.isFinite, y.isFinite, (0...Double(width)).contains(x), (0...Double(height)).contains(y) else { return nil }
            return (x / Double(width), y / Double(height))
        }
    }

    static func cue(packet: String, header: Header = Header()) throws -> NativeWebVTTCue? {
        guard packet.utf8.count <= 32_768 else { throw Failure.limitExceeded }
        let fields = packet.split(separator: ",", maxSplits: 8, omittingEmptySubsequences: false)
        guard fields.count == 9, UInt32(fields[0]) != nil, !hasControl(packet.unicodeScalars) else { throw Failure.malformed }
        return try adapt(fields[8], styleName: fields[2], header: header, isSidecar: false)
    }

    /// File events have their own timestamp and field order, but use the same
    /// bounded dialogue adapter as embedded packets.
    static func fileDialogue(_ text: Substring, styleName: Substring, header: Header) throws -> NativeWebVTTCue? {
        guard text.utf8.count <= 32_768 else { throw Failure.limitExceeded }
        guard !hasControl(text.unicodeScalars) else { throw Failure.malformed }
        return try adapt(text, styleName: styleName, header: header, isSidecar: true)
    }

    private static func hasControl(_ scalars: some Sequence<Unicode.Scalar>) -> Bool {
        scalars.contains { $0.properties.generalCategory == .control && $0 != "\n" && $0 != "\r" && $0 != "\t" }
    }

    private static func adapt(_ payload: Substring, styleName: Substring, header: Header,
                              isSidecar: Bool) throws -> NativeWebVTTCue? {
        let name = Header.styleName(styleName.trimmingCharacters(in: .whitespaces))
        let style = header.styles[name] ?? header.styles["Default"] ?? Style()
        // A complete script follows its wrap mode (default 0). Keep the
        // earlier file behavior only for imported snippets without a header.
        let defaultSoftBreaks = header.wrapStyle.map { $0 == 2 } ?? (isSidecar && !header.hasScriptInfo)
        var keepsSoftBreaks = defaultSoftBreaks
        var emphasis = style.emphasis, inherited = style.emphasis, opened: Emphasis = []
        var anchorOverride: Anchor?, position: (x: Double, y: Double)?
        var drawing = false, seenMovement = false
        var styledLines: [String] = [], plainLines: [String] = []
        var styled = "", plain = "", hasText = false

        func append(_ scalar: Unicode.Scalar) {
            if opened != emphasis {
                styled += opened.close + emphasis.open
                opened = emphasis
            }
            if !CharacterSet.whitespaces.contains(scalar) { hasText = true }
            switch scalar {
            case "&": styled += "&amp;"; plain += "&amp;"
            case "<": styled += "&lt;"; plain += "&lt;"
            case ">": styled += "&gt;"; plain += "&gt;"
            default: styled.unicodeScalars.append(scalar); plain.unicodeScalars.append(scalar)
            }
        }
        func finishLine() {
            if hasText {
                styledLines.append(styled + opened.close)
                plainLines.append(plain)
            }
            styled = ""; plain = ""; hasText = false; opened = []
        }
        func apply(_ raw: Substring) throws {
            let tag = raw.trimmingCharacters(in: .whitespaces)[...]
            if tag.hasPrefix("pos(") {
                if !seenMovement, position == nil { position = header.normalizedPosition(tag) }
            } else if tag.hasPrefix("move(") {
                // Do not approximate an authored animation with a static position.
                seenMovement = true; position = nil
            } else if anchorOverride == nil, tag.hasPrefix("an"), let value = Int(tag.dropFirst(2)) {
                anchorOverride = Anchor(value, legacy: false)
            } else if anchorOverride == nil, tag.hasPrefix("a"), let value = Int(tag.dropFirst()) {
                anchorOverride = Anchor(value, legacy: true)
            } else if tag.hasPrefix("r") {
                let name = Header.styleName(tag.dropFirst().trimmingCharacters(in: .whitespaces))
                inherited = header.styles[name]?.emphasis ?? style.emphasis
                emphasis = inherited
            } else if tag.hasPrefix("q") {
                let argument = tag.dropFirst().trimmingCharacters(in: .whitespaces)
                if argument.isEmpty { keepsSoftBreaks = defaultSoftBreaks }
                else if let mode = Int(argument) { keepsSoftBreaks = (0...3).contains(mode) ? mode == 2 : defaultSoftBreaks }
            } else if tag.hasPrefix("p") {
                let argument = tag.dropFirst().trimmingCharacters(in: .whitespaces)
                guard let first = argument.unicodeScalars.first,
                      ("0"..."9").contains(first) || first == "-" || first == "+" else { return }
                guard let mode = Int(argument), (0...1_024).contains(mode) else { throw Failure.malformed }
                drawing = mode > 0
            } else if let first = tag.first, let item = ["b": Emphasis.bold, "i": .italic, "u": .underline][String(first)] {
                let amount = tag.dropFirst().trimmingCharacters(in: .whitespaces)
                let enabled: Bool
                if amount.isEmpty { enabled = inherited.contains(item) }
                else if let value = Int(amount), [-1, 0, 1].contains(value) { enabled = value != 0 }
                else if item == .bold, let weight = Int(amount), (100...900).contains(weight) { enabled = weight >= 600 }
                else { return }
                if enabled { emphasis.insert(item) } else { emphasis.remove(item) }
            }
        }

        let text = payload.unicodeScalars
        var index = text.startIndex
        while index < text.endIndex {
            let scalar = text[index]
            text.formIndex(after: &index)
            // Consume escaped braces atomically. They aren't override
            // delimiters, even when they occur inside ignored drawing data.
            if scalar == "\\", index < text.endIndex, text[index] == "{" || text[index] == "}" {
                if !drawing { append(text[index]) }
                text.formIndex(after: &index)
                continue
            }
            if scalar == "{" {
                guard let end = text[index...].firstIndex(of: "}") else { throw Failure.malformed }
                try visitOverrides(text[index..<end], apply: apply)
                index = text.index(after: end)
                continue
            }
            guard !drawing else { continue }
            if scalar == "\\", index < text.endIndex {
                switch text[index] {
                case "N": finishLine()
                case "n":
                    if keepsSoftBreaks { finishLine() } else { append(" ") }
                case "h": append("\u{00a0}")
                default: append(scalar); continue
                }
                text.formIndex(after: &index)
            } else if scalar == "\r" || scalar == "\n" {
                finishLine()
            } else {
                append(scalar)
            }
        }
        finishLine()
        guard !styledLines.isEmpty else { return nil }
        // Imported dialogue leaves the viewer's caption lane only for a
        // validated static position on the script's authored canvas.
        let settings = isSidecar && position == nil ? nil : (anchorOverride ?? style.anchor).settings(position: position)
        do {
            return try NativeWebVTTCue(identifier: nil, settings: settings, text: styledLines.joined(separator: "\n"))
        } catch NativeWebVTTCue.Failure.limitExceeded {
            // Repeated line breaks can magnify emphasis markup. Keep the same
            // readable dialogue rather than losing a previously valid track.
            return try NativeWebVTTCue(identifier: nil, settings: settings, text: plainLines.joined(separator: "\n"))
        }
    }

    /// Transforms can contain nested override tags. They are not applied as
    /// immediate changes, including a drawing-mode change within a transform.
    private static func visitOverrides(_ overrides: String.UnicodeScalarView.SubSequence,
                                       apply: (Substring) throws -> Void) rethrows {
        var depth = 0, start: String.Index?
        for index in overrides.indices {
            switch overrides[index] {
            case "(": depth += 1
            case ")": depth = max(0, depth - 1)
            case "\\" where depth == 0:
                if let start { try apply(String(overrides[start..<index])[...]) }
                start = overrides.index(after: index)
            default: break
            }
        }
        if let start { try apply(String(overrides[start...])[...]) }
    }
}
