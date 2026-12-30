import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// Imports media-time dialogue with portable emphasis. It never resolves
/// document resources or applies authored fonts, colors or positioning.
enum TTMLSubtitleParser {
    enum Failure: Error {
        case invalidDocument, unsupportedTiming, exceededLimits
    }

    private static let maximumTime: TimeInterval = 7 * 24 * 60 * 60
    private static let namespaces = ["http://www.w3.org/ns/ttml", "http://www.w3.org/2006/10/ttaf1"]
    private static let maximumInlineRuns = 256
    private static let maximumParagraphScalars = SubtitleParser.maximumCueTextCharacters * 4
    private static let maximumRenderedScalars = SubtitleParser.maximumInputBytes * 4
    private typealias Emphasis = NativeWindowCaptionContent.Emphasis
    private typealias StyledCue = NativeWindowCaptionContent.StyledCue

    /// Verify the namespaced root, not just a word or namespace URI in an
    /// XML comment. Bound the probe independently of the full import and
    /// stop before reading any cue content.
    static func hasRootSignature(in content: String) -> Bool {
        let prefix = String(decoding: content.utf8.prefix(16 * 1024), as: UTF8.self)
        let xml = decodedXML(prefix).trimmingCharacters(in: .whitespacesAndNewlines)
        guard xml.hasPrefix("<"), namespaces.contains(where: { xml.contains($0) }), !xml.contains("<!DOCTYPE") else { return false }
        let parser = makeXMLParser(xml)
        let signature = RootSignature()
        parser.delegate = signature
        _ = parser.parse()
        return signature.matches
    }

    static func parse(_ content: String,
                      onStyle: ((Int, NativeWindowCaptionContent.StyledCue) -> Void)? = nil) throws -> [SubtitleParser.SubtitleCue] {
        try Task.checkCancellation()
        guard content.utf8.count <= SubtitleParser.maximumInputBytes else { throw Failure.exceededLimits }
        let xml = decodedXML(content)
        guard !xml.contains("<!DOCTYPE") else { throw Failure.invalidDocument }
        let parser = makeXMLParser(xml)
        let reader = Reader(onStyle: onStyle)
        parser.delegate = reader
        let parsed = parser.parse()
        try Task.checkCancellation()
        if let failure = reader.failure { throw failure }
        guard parsed, reader.sawBody, reader.stack.isEmpty else { throw Failure.invalidDocument }
        return reader.cues
    }

    private static func decodedXML(_ content: String) -> String {
        // The shared file importer has decoded bytes to String already.
        // A pre-existing XML encoding declaration must not reinterpret UTF-8.
        var xml = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if xml.first == "\u{FEFF}" { xml.removeFirst() }
        if xml.hasPrefix("<?xml "), let end = xml.prefix(256).range(of: "?>") {
            xml.removeSubrange(..<end.upperBound)
        }
        return xml
    }

    private static func makeXMLParser(_ xml: String) -> XMLParser {
        let parser = XMLParser(data: Data(xml.utf8))
        parser.shouldProcessNamespaces = true
        parser.shouldReportNamespacePrefixes = true
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        return parser
    }

    private final class RootSignature: NSObject, XMLParserDelegate {
        var matches = false

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            matches = elementName == "tt" && namespaceURI.map { TTMLSubtitleParser.namespaces.contains($0) } == true
            parser.abortParsing()
        }
    }

    private struct Clock {
        let frames: Int
        let frameRate: Double
        let subframes: Int
        let tickRate: Double

        init(parameter: (String) -> String?) throws {
            guard parameter("timeBase").map({ $0 == "media" }) ?? true,
                  parameter("dropMode").map({ $0 == "nonDrop" }) ?? true else { throw Failure.unsupportedTiming }
            func positive(_ name: String, default fallback: Int, max: Int) throws -> Int {
                guard let raw = parameter(name) else { return fallback }
                guard let value = Self.integer(raw[...]), (1...max).contains(value) else { throw Failure.unsupportedTiming }
                return value
            }
            frames = try positive("frameRate", default: 30, max: 1_000)
            subframes = try positive("subFrameRate", default: 1, max: 1_000)
            if let multiplier = parameter("frameRateMultiplier") {
                let fields = multiplier.split(whereSeparator: \.isWhitespace)
                guard fields.count == 2, let numerator = Self.integer(fields[0]), let denominator = Self.integer(fields[1]),
                      numerator > 0, denominator > 0 else { throw Failure.unsupportedTiming }
                frameRate = Double(frames) * Double(numerator) / Double(denominator)
            } else {
                frameRate = Double(frames)
            }
            if parameter("tickRate") != nil {
                tickRate = try Double(positive("tickRate", default: 1, max: 10_000_000))
            } else {
                tickRate = parameter("frameRate") == nil ? 1 : frameRate * Double(subframes)
            }
            guard (0.01...10_000).contains(frameRate), tickRate.isFinite, tickRate > 0 else {
                throw Failure.unsupportedTiming
            }
        }

        func seconds(_ raw: String) throws -> TimeInterval {
            let raw = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard raw.utf8.count <= 64 else { throw Failure.unsupportedTiming }
            let parts = raw.split(separator: ":", omittingEmptySubsequences: false)
            let value: Double
            if parts.count == 3 || parts.count == 4 {
                guard parts[0].count >= 2, let hour = Self.integer(parts[0]), parts[1].count == 2,
                      let minute = Self.integer(parts[1]), minute < 60,
                      let second = Self.decimal(parts[2]), second < 60,
                      parts[2].split(separator: ".", omittingEmptySubsequences: false).first?.count == 2 else {
                    throw Failure.unsupportedTiming
                }
                let base = Double(hour) * 3_600 + Double(minute) * 60 + second
                if parts.count == 4 {
                    let field = parts[3].split(separator: ".", omittingEmptySubsequences: false)
                    guard parts[2].count == 2, (1...2).contains(field.count), field[0].count >= 2,
                          let whole = Self.integer(field[0]), whole < frames else { throw Failure.unsupportedTiming }
                    let fraction = field.count == 2 ? Self.integer(field[1]) : 0
                    guard let fraction, fraction < subframes else { throw Failure.unsupportedTiming }
                    value = base + (Double(whole) + Double(fraction) / Double(subframes)) / frameRate
                } else {
                    value = base
                }
            } else {
                let unit: String = raw.hasSuffix("ms") ? "ms" : raw.last.map(String.init) ?? ""
                guard let count = Self.decimal(raw.dropLast(unit.count)) else { throw Failure.unsupportedTiming }
                switch unit {
                case "h": value = count * 3_600
                case "m": value = count * 60
                case "s": value = count
                case "ms": value = count / 1_000
                case "f": value = count / frameRate
                case "t": value = count / tickRate
                default: throw Failure.unsupportedTiming
                }
            }
            guard (0...TTMLSubtitleParser.maximumTime).contains(value) else { throw Failure.unsupportedTiming }
            return value
        }

        private static func integer(_ raw: Substring) -> Int? {
            guard (1...9).contains(raw.utf8.count), raw.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
            return Int(raw)
        }

        private static func decimal(_ raw: Substring) -> Double? {
            let fields = raw.split(separator: ".", omittingEmptySubsequences: false)
            guard (1...2).contains(fields.count), fields.allSatisfy({ integer($0) != nil }) else { return nil }
            return Double(raw)
        }
    }

    private struct StylePatch {
        var bold: Bool?
        var italic: Bool?
        var underline: Bool?

        mutating func merge(_ later: Self) {
            bold = later.bold ?? bold
            italic = later.italic ?? italic
            underline = later.underline ?? underline
        }

        func applied(to inherited: Emphasis) -> Emphasis {
            var result = inherited
            for (flag, enabled) in [(Emphasis.bold, bold), (.italic, italic), (.underline, underline)] {
                if let enabled {
                    if enabled { result.insert(flag) }
                    else { result.remove(flag) }
                }
            }
            return result
        }
    }

    private struct Frame {
        enum Kind { case root, head, styling, ignored, body, div, paragraph, span, lineBreak }
        let kind: Kind
        let start: TimeInterval
        let endLimit: TimeInterval?
        let hasExplicitEnd: Bool
        let sequential: Bool
        let preserveSpace: Bool
        let owner: Int
        let firstRun: Int
        let hasSequentialParent: Bool
        let emphasis: Emphasis
        var hasInlineElements = false
        var lastEnd: TimeInterval?

        init(_ kind: Kind, start: TimeInterval = 0, endLimit: TimeInterval? = nil, hasExplicitEnd: Bool = false,
             sequential: Bool = false, preserveSpace: Bool = false, owner: Int = 0, firstRun: Int = 0,
             hasSequentialParent: Bool = false, emphasis: Emphasis = []) {
            self.kind = kind
            self.start = start
            self.endLimit = endLimit
            self.hasExplicitEnd = hasExplicitEnd
            self.sequential = sequential
            self.preserveSpace = preserveSpace
            self.owner = owner
            self.firstRun = firstRun
            self.hasSequentialParent = hasSequentialParent
            self.emphasis = emphasis
            lastEnd = start
        }

        var resolvedEnd: TimeInterval? {
            if hasExplicitEnd { return endLimit }
            // A text-only span has the implicit duration of an anonymous
            // span: zero in a sequence, unless it carries an authored end.
            let inferred = kind == .span && hasSequentialParent && !hasInlineElements ? start : lastEnd
            return inferred.map { end in endLimit.map { min(end, $0) } ?? end }
        }

        mutating func include(end: TimeInterval?) {
            guard let lastEnd, let end else { self.lastEnd = nil; return }
            self.lastEnd = max(lastEnd, end)
        }
    }

    private struct InlineRun {
        let owner: Int
        let start: TimeInterval
        var end: TimeInterval?
        let preserveSpace: Bool
        let isBreak: Bool
        let emphasis: Emphasis
        var text: String
        var scalarCount: Int
    }

    private final class Reader: NSObject, XMLParserDelegate {
        private struct StyleDefinition {
            let references: [String]
            let patch: StylePatch
        }
        private enum StyleResolution { case resolving, resolved(StylePatch?) }

        private let onStyle: ((Int, StyledCue) -> Void)?
        var cues: [SubtitleParser.SubtitleCue] = []
        var stack: [Frame] = []
        var sawBody = false
        var failure: Failure?
        private var namespace: String?
        private var mappings: [String: [String]] = [:]
        private var clock: Clock?
        private var elements = 0
        private var inlineRuns: [InlineRun] = []
        private var paragraphScalars = 0
        private var remainingRenderedScalars = maximumRenderedScalars
        private var definitions: [String: StyleDefinition] = [:]
        private var resolutions: [String: StyleResolution] = [:]

        init(onStyle: ((Int, StyledCue) -> Void)?) {
            self.onStyle = onStyle
        }

        func parser(_ parser: XMLParser, didStartMappingPrefix prefix: String, toURI namespaceURI: String) {
            mappings[prefix, default: []].append(namespaceURI)
        }

        func parser(_ parser: XMLParser, didEndMappingPrefix prefix: String) {
            _ = mappings[prefix]?.popLast()
            if mappings[prefix]?.isEmpty == true { mappings[prefix] = nil }
        }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String]) {
            perform(parser) {
                elements += 1
                guard elements <= 120_000, stack.count < 32, attributes.count <= 64 else { throw Failure.exceededLimits }
                guard let parent = stack.last else {
                    guard namespace == nil, name == "tt", let namespaceURI, namespaces.contains(namespaceURI) else {
                        throw Failure.invalidDocument
                    }
                    namespace = namespaceURI
                    clock = try Clock { self.attribute($0, in: namespaceURI + "#parameter", from: attributes) }
                    stack.append(.init(.root, preserveSpace: try preserve(attributes, inheriting: false)))
                    return
                }
                if namespaceURI == namespace, parent.kind == .root, name == "head", !sawBody, onStyle != nil {
                    stack.append(.init(.head))
                    return
                }
                if parent.kind == .head || parent.kind == .styling {
                    if namespaceURI == namespace, parent.kind == .head, name == "styling" {
                        stack.append(.init(.styling))
                        return
                    }
                    if namespaceURI == namespace, parent.kind == .styling, name == "style",
                       let id = attributes["xml:id"], !id.isEmpty, id.utf8.count <= 128,
                       definitions.count < 512, definitions[id] == nil {
                        definitions[id] = .init(references: references(attributes), patch: inlineStyle(attributes))
                    }
                    stack.append(.init(.ignored))
                    return
                }
                if parent.kind == .ignored || (namespaceURI == namespace && (name == "metadata" || (name == "head" && parent.kind == .root))) {
                    stack.append(.init(.ignored))
                    return
                }
                guard namespaceURI == namespace else { throw Failure.invalidDocument }
                let preserveSpace = try preserve(attributes, inheriting: parent.preserveSpace)
                let styled = (namespace ?? "") + "#styling"
                guard !attributes.keys.contains(where: { $0.split(separator: ":").last == "backgroundImage" }),
                      attribute("display", in: styled, from: attributes) != "none",
                      attribute("visibility", in: styled, from: attributes) != "hidden" else {
                    throw Failure.unsupportedTiming
                }
                switch (parent.kind, name) {
                case (.root, "body"):
                    guard !sawBody else { throw Failure.invalidDocument }
                    sawBody = true
                    try openTimed(.body, for: parent, attributes: attributes, preserveSpace: preserveSpace)
                case (.body, "div"), (.div, "div"):
                    try openTimed(.div, for: parent, attributes: attributes, preserveSpace: preserveSpace)
                case (.div, "p"):
                    inlineRuns.removeAll(keepingCapacity: true)
                    paragraphScalars = 0
                    try openTimed(.paragraph, for: parent, attributes: attributes, preserveSpace: preserveSpace)
                case (.paragraph, "span"), (.span, "span"):
                    guard attributes["condition"] == nil, attributes["animate"] == nil else {
                        throw Failure.unsupportedTiming
                    }
                    stack[stack.count - 1].hasInlineElements = true
                    try openTimed(.span, for: parent, attributes: attributes, preserveSpace: preserveSpace)
                case (.paragraph, "br"), (.span, "br"):
                    guard ["begin", "end", "dur", "timeContainer", "condition"].allSatisfy({ attributes[$0] == nil }) else {
                        throw Failure.unsupportedTiming
                    }
                    let index = stack.count - 1
                    stack[index].hasInlineElements = true
                    // Like anonymous text, an untimed break has no display
                    // interval in a sequence, but fills a parallel parent.
                    if !parent.sequential, parent.endLimit.map({ $0 > parent.start }) ?? true {
                        stack[index].include(end: parent.endLimit)
                        try appendRun("\n", within: parent, isBreak: true)
                    }
                    stack.append(.init(.lineBreak))
                default:
                    throw Failure.invalidDocument
                }
            }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            perform(parser) {
                guard let ended = stack.popLast() else { throw Failure.invalidDocument }
                if ended.kind == .span, let end = ended.resolvedEnd {
                    // Text and br belonging to an implicitly timed span must
                    // not outlive its resolved interval in the paragraph.
                    for index in ended.firstRun..<inlineRuns.count {
                        inlineRuns[index].end = min(inlineRuns[index].end ?? end, end)
                    }
                }
                if ended.kind == .paragraph { try emitParagraph(ended) }
                switch ended.kind {
                case .body, .div, .paragraph, .span:
                    guard let parent = stack.indices.last else { throw Failure.invalidDocument }
                    stack[parent].include(end: ended.resolvedEnd)
                default: break
                }
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            perform(parser) {
                guard let index = stack.indices.last else { return }
                let frame = stack[index]
                guard frame.kind != .ignored, frame.kind != .head, frame.kind != .styling else { return }
                guard frame.kind == .paragraph || frame.kind == .span else {
                    if !string.unicodeScalars.allSatisfy(Self.xmlWhitespace) { throw Failure.invalidDocument }
                    return
                }
                guard !frame.sequential else { return }
                guard frame.endLimit.map({ $0 > frame.start }) ?? true else { return }
                if Self.hasVisibleText(string) {
                    stack[index].include(end: frame.endLimit)
                }
                try appendRun(string, within: frame)
            }
        }

        func parser(_ parser: XMLParser, foundCDATA data: Data) {
            guard let string = String(data: data, encoding: .utf8) else { return stop(parser, .invalidDocument) }
            self.parser(parser, foundCharacters: string)
        }

        private func openTimed(_ kind: Frame.Kind, for parent: Frame, attributes: [String: String],
                               preserveSpace: Bool) throws {
            guard let clock, let base = parent.sequential ? parent.lastEnd : parent.start else {
                throw Failure.unsupportedTiming
            }
            let flow = attributes["timeContainer"] ?? "par"
            guard ["par", "seq"].contains(flow), attributes["repeatCount"] == nil,
                  attributes["repeatDur"] == nil else { throw Failure.unsupportedTiming }
            let start = base + (try attributes["begin"].map(clock.seconds) ?? 0)
            let authoredEnd = try attributes["end"].map { base + (try clock.seconds($0)) }
            let durationEnd = try attributes["dur"].map { start + (try clock.seconds($0)) }
            let end = [authoredEnd, durationEnd].compactMap { $0 }.min()
            guard start <= maximumTime, end.map({ $0 >= start && $0 <= maximumTime }) ?? true else {
                throw Failure.unsupportedTiming
            }
            let emphasis = onStyle == nil ? [] : emphasis(in: attributes, inherited: parent.emphasis)
            stack.append(.init(kind, start: start, endLimit: [end, parent.endLimit].compactMap { $0 }.min(),
                               hasExplicitEnd: end != nil, sequential: flow == "seq", preserveSpace: preserveSpace,
                               owner: elements, firstRun: inlineRuns.count, hasSequentialParent: parent.sequential,
                               emphasis: emphasis))
        }

        private func references(_ attributes: [String: String]) -> [String] {
            guard let value = attributes["style"], value.utf8.count <= 2_048 else { return [] }
            let ids = value.split(whereSeparator: \.isWhitespace)
            guard ids.count <= 16, ids.allSatisfy({ $0.utf8.count <= 128 }) else { return [] }
            return ids.map(String.init)
        }

        private func inlineStyle(_ attributes: [String: String]) -> StylePatch {
            let styling = (namespace ?? "") + "#styling"
            func property(_ name: String) -> String? { attribute(name, in: styling, from: attributes) }
            var patch = StylePatch()
            switch property("fontWeight") {
            case "bold": patch.bold = true
            case "normal": patch.bold = false
            default: break
            }
            switch property("fontStyle") {
            case "italic", "oblique": patch.italic = true
            case "normal": patch.italic = false
            default: break
            }
            if let decoration = property("textDecoration"), decoration.utf8.count <= 128 {
                for token in decoration.split(whereSeparator: \.isWhitespace) {
                    switch token {
                    case "underline": patch.underline = true
                    case "noUnderline", "none": patch.underline = false
                    default: break
                    }
                }
            }
            return patch
        }

        private func resolveStyle(_ id: String, depth: Int = 0) -> StylePatch? {
            if let resolution = resolutions[id] {
                if case let .resolved(patch) = resolution { return patch }
                return nil // Cyclic styling cannot poison otherwise readable dialogue.
            }
            guard depth < 32, let definition = definitions[id] else { return nil }
            resolutions[id] = .resolving
            var patch = StylePatch()
            for reference in definition.references {
                guard let inherited = resolveStyle(reference, depth: depth + 1) else {
                    resolutions[id] = .resolved(nil)
                    return nil
                }
                patch.merge(inherited)
            }
            patch.merge(definition.patch)
            resolutions[id] = .resolved(patch)
            return patch
        }

        private func emphasis(in attributes: [String: String], inherited: Emphasis) -> Emphasis {
            var patch = StylePatch()
            for id in references(attributes) {
                if let referenced = resolveStyle(id) { patch.merge(referenced) }
            }
            patch.merge(inlineStyle(attributes))
            return patch.applied(to: inherited)
        }

        private func appendRun(_ text: String, within frame: Frame, isBreak: Bool = false) throws {
            guard !text.isEmpty, frame.endLimit.map({ $0 > frame.start }) ?? true else { return }
            let length = text.unicodeScalars.count
            guard length <= maximumParagraphScalars - paragraphScalars else { throw Failure.exceededLimits }
            paragraphScalars += length
            // Consecutive XML callbacks can split one authored text node.
            // Don't merge across elements or an implicit end could trim its siblings.
            if !isBreak, let index = inlineRuns.indices.last,
               inlineRuns[index].owner == frame.owner, !inlineRuns[index].isBreak {
                inlineRuns[index].text += text
                inlineRuns[index].scalarCount += length
            } else {
                guard inlineRuns.count < maximumInlineRuns else { throw Failure.exceededLimits }
                inlineRuns.append(.init(owner: frame.owner, start: frame.start, end: frame.endLimit,
                                        preserveSpace: frame.preserveSpace, isBreak: isBreak, emphasis: frame.emphasis,
                                        text: text, scalarCount: length))
            }
        }

        private func emitParagraph(_ paragraph: Frame) throws {
            guard let end = paragraph.resolvedEnd else {
                guard !inlineRuns.contains(where: { Self.hasVisibleText($0.text) }) else { throw Failure.unsupportedTiming }
                return
            }
            guard paragraph.start < end else { return }
            var edges: Set<TimeInterval> = [paragraph.start, end]
            for run in inlineRuns {
                let finish = min(run.end ?? end, end)
                if run.start < finish {
                    edges.insert(run.start)
                    edges.insert(finish)
                }
            }
            let times = edges.sorted()
            let paragraphStartIndex = cues.count
            var previousStyle: StyledCue?
            for (start, finish) in zip(times, times.dropFirst()) {
                try Task.checkCancellation()
                let (dialogue, style) = try text(at: start)
                guard !dialogue.isEmpty else { continue }
                if let last = cues.indices.last, last >= paragraphStartIndex,
                   cues[last].endTime == start, cues[last].text == dialogue, previousStyle == style {
                    let previous = cues[last]
                    cues[last] = .init(id: previous.id, startTime: previous.startTime, endTime: finish, text: dialogue)
                } else {
                    guard cues.count < SubtitleParser.maximumCueCount else { throw Failure.exceededLimits }
                    cues.append(.init(id: cues.count + 1, startTime: start, endTime: finish, text: dialogue))
                    if let style { onStyle?(cues.count, style) }
                    previousStyle = style
                }
            }
        }

        private func text(at time: TimeInterval) throws -> (String, StyledCue?) {
            var result = ""
            var length = 0
            var pendingSpace: Emphasis?
            var styled: [(text: String, emphasis: Emphasis)] = []
            func append(_ scalar: Unicode.Scalar, emphasis: Emphasis) throws {
                guard length < SubtitleParser.maximumCueTextCharacters else { throw Failure.exceededLimits }
                result.unicodeScalars.append(scalar)
                length += 1
                guard onStyle != nil else { return }
                if let last = styled.indices.last, styled[last].emphasis == emphasis {
                    styled[last].text.unicodeScalars.append(scalar)
                } else {
                    styled.append((String(scalar), emphasis))
                }
            }
            for run in inlineRuns where run.start <= time && (run.end.map { time < $0 } ?? true) {
                guard run.scalarCount <= remainingRenderedScalars else { throw Failure.exceededLimits }
                remainingRenderedScalars -= run.scalarCount
                if run.isBreak {
                    pendingSpace = nil
                    try append("\n", emphasis: [])
                    continue
                }
                for scalar in run.text.unicodeScalars {
                    if !run.preserveSpace && Self.xmlWhitespace(scalar) {
                        if !result.isEmpty && result.unicodeScalars.last != "\n" && result.unicodeScalars.last != " " {
                            pendingSpace = pendingSpace ?? run.emphasis
                        } else {
                            pendingSpace = nil
                        }
                    } else {
                        if let pendingSpace { try append(" ", emphasis: pendingSpace) }
                        pendingSpace = nil
                        try append(scalar, emphasis: run.emphasis)
                    }
                }
            }
            let whitespace = CharacterSet.whitespacesAndNewlines
            let dialogue = result.trimmingCharacters(in: whitespace)
            guard styled.contains(where: { !$0.emphasis.isEmpty }),
                  let first = styled.firstIndex(where: { !$0.text.unicodeScalars.allSatisfy(whitespace.contains) }),
                  let last = styled.lastIndex(where: { !$0.text.unicodeScalars.allSatisfy(whitespace.contains) })
            else { return (dialogue, nil) }
            let runs: [NativeWindowCaptionContent.Run] = styled[first...last].enumerated().map { offset, run in
                let index = first + offset
                var scalars = run.text.unicodeScalars[...]
                if index == first { scalars = scalars.drop(while: whitespace.contains) }
                if index == last {
                    while let scalar = scalars.last, whitespace.contains(scalar) { scalars = scalars.dropLast() }
                }
                return .init(text: String(scalars), emphasis: run.emphasis)
            }
            return (dialogue, StyledCue(dialogueRuns: runs, visibleText: dialogue))
        }

        private func attribute(_ name: String, in namespace: String, from attributes: [String: String]) -> String? {
            for (key, value) in attributes {
                let fields = key.split(separator: ":", maxSplits: 1)
                if fields.count == 2, fields[1] == name, mappings[String(fields[0])]?.last == namespace { return value }
            }
            return nil
        }

        private func preserve(_ attributes: [String: String], inheriting inherited: Bool) throws -> Bool {
            switch attributes["xml:space"] {
            case nil: inherited
            case "default": false
            case "preserve": true
            default: throw Failure.invalidDocument
            }
        }

        private static func xmlWhitespace(_ scalar: Unicode.Scalar) -> Bool {
            scalar == " " || scalar == "\t" || scalar == "\n" || scalar == "\r"
        }

        private static func hasVisibleText(_ text: String) -> Bool {
            text.unicodeScalars.contains { !CharacterSet.whitespacesAndNewlines.contains($0) }
        }

        private func perform(_ parser: XMLParser, _ operation: () throws -> Void) {
            guard failure == nil, !Task.isCancelled else { parser.abortParsing(); return }
            do { try operation() }
            catch { stop(parser, error as? Failure ?? .invalidDocument) }
        }

        private func stop(_ parser: XMLParser, _ problem: Failure) {
            failure = problem
            parser.abortParsing()
        }
    }
}
