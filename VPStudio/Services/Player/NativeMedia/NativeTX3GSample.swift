import CoreMedia
import Foundation

/// Decodes a real length-prefixed timed-text sample, keeping modifier data
/// separate from display text. Unsupported presentation is never stripped.
struct NativeTX3GSample {
    enum Failure: Error, Equatable { case malformed, limitExceeded, unsupportedPresentation }
    enum Encoding { case utf8, utf16 }
    struct Style: Equatable {
        let start: Int
        let end: Int
        let fontID: UInt16
        let flags: UInt8
        let fontSize: UInt8
        let color: UInt32
    }
    struct Modifier {
        let type: UInt32
        let data: Data
    }
    let text: String
    let encoding: Encoding
    let styles: [Style]
    let modifiers: [Modifier]

    /// Only a fully forced subtitle track maps directly to FORCED=YES.
    /// A mixed track needs two timed renditions, not a track-wide flag.
    static func isEntireTrackForced(_ format: CMFormatDescription) throws -> Bool {
        var flags: CMTextDisplayFlags = 0
        guard CMFormatDescriptionGetMediaSubType(format) == kCMTextFormatType_3GText,
              CMTextFormatDescriptionGetDisplayFlags(format, displayFlagsOut: &flags) == noErr
        else { throw Failure.unsupportedPresentation }
        if flags & kCMTextDisplayFlag_allSubtitlesForced != 0 {
            guard flags & kCMTextDisplayFlag_forcedSubtitlesPresent != 0 else { throw Failure.unsupportedPresentation }
            return true
        }
        guard flags & kCMTextDisplayFlag_forcedSubtitlesPresent == 0 else { throw Failure.unsupportedPresentation }
        return false
    }

    init(data: Data) throws {
        guard data.count >= 2 else { throw Failure.malformed }
        guard data.count <= 32_768 else { throw Failure.limitExceeded }
        let bytes = [UInt8](data)
        func u16(_ offset: Int) -> UInt16 { UInt16(bytes[offset]) << 8 | UInt16(bytes[offset + 1]) }
        func u32(_ offset: Int) -> UInt32 {
            UInt32(bytes[offset]) << 24 | UInt32(bytes[offset + 1]) << 16 | UInt32(bytes[offset + 2]) << 8 | UInt32(bytes[offset + 3])
        }
        let count = Int(u16(0))
        guard count <= bytes.count - 2 else { throw Failure.malformed }
        let raw = Array(bytes[2..<(2 + count)])
        if raw.starts(with: [0xfe, 0xff]) || raw.starts(with: [0xff, 0xfe]) {
            guard raw.count % 2 == 0 else { throw Failure.malformed }
            let bigEndian = raw[0] == 0xfe
            var scalars = String.UnicodeScalarView(), index = 2
            func unit(_ at: Int) -> UInt16 {
                bigEndian ? UInt16(raw[at]) << 8 | UInt16(raw[at + 1]) : UInt16(raw[at + 1]) << 8 | UInt16(raw[at])
            }
            while index < raw.count {
                let first = unit(index)
                index += 2
                let value: UInt32
                if (0xd800...0xdbff).contains(first) {
                    guard index < raw.count else { throw Failure.malformed }
                    let second = unit(index)
                    guard (0xdc00...0xdfff).contains(second) else { throw Failure.malformed }
                    index += 2
                    value = 0x10000 + (UInt32(first) - 0xd800) * 0x400 + UInt32(second) - 0xdc00
                } else {
                    guard !(0xdc00...0xdfff).contains(first) else { throw Failure.malformed }
                    value = UInt32(first)
                }
                guard let scalar = Unicode.Scalar(value) else { throw Failure.malformed }
                scalars.append(scalar)
            }
            text = String(scalars)
            encoding = .utf16
        } else {
            let contents = raw.starts(with: [0xef, 0xbb, 0xbf]) ? Array(raw.dropFirst(3)) : raw
            guard let value = String(bytes: contents, encoding: .utf8) else { throw Failure.malformed }
            text = value
            encoding = .utf8
        }
        guard !text.unicodeScalars.contains(where: { $0.properties.generalCategory == .control && $0 != "\n" && $0 != "\r" && $0 != "\t" }) else { throw Failure.malformed }
        let scalarCount = text.unicodeScalars.count
        var position = 2 + count, styles: [Style] = [], modifiers: [Modifier] = []
        var sawStyles = false, boxes = 0
        while position < bytes.count {
            guard bytes.count - position >= 8 else { throw Failure.malformed }
            boxes += 1
            guard boxes <= 64 else { throw Failure.limitExceeded }
            let size = Int(u32(position)), type = u32(position + 4)
            guard size >= 8, size <= bytes.count - position else { throw Failure.malformed }
            if type == 0x7374796c { // styl
                guard !sawStyles, size >= 10 else { throw Failure.malformed }
                sawStyles = true
                let entries = Int(u16(position + 8))
                guard entries <= 1_024 else { throw Failure.limitExceeded }
                guard size == 10 + entries * 12 else { throw Failure.malformed }
                for index in 0..<entries {
                    let at = position + 10 + index * 12
                    let start = Int(u16(at)), end = Int(u16(at + 2))
                    guard start <= end, styles.last.map({ start >= $0.end }) ?? true else { throw Failure.malformed }
                    if encoding == .utf8, end > scalarCount { throw Failure.malformed }
                    styles.append(Style(start: start, end: end, fontID: u16(at + 4), flags: bytes[at + 6],
                                        fontSize: bytes[at + 7], color: u32(at + 8)))
                }
            } else {
                modifiers.append(Modifier(type: type, data: Data(bytes[(position + 8)..<(position + size)])))
            }
            position += size
        }
        self.styles = styles
        self.modifiers = modifiers
    }

    /// Adopt native caption defaults, retaining explicit b/i/u overrides.
    /// Other authored presentation requires a richer renderer, not text loss.
    func nativeMarkup(defaultStyle: Style, trackIsForced: Bool = false) throws -> String? {
        let redundantForceMarker = trackIsForced && modifiers.count == 1
            && modifiers.first?.type == 0x66726364 && modifiers.first?.data.isEmpty == true // frcd
        guard modifiers.isEmpty || redundantForceMarker, defaultStyle.flags & ~7 == 0,
              defaultStyle.color == 0xffffffff else { throw Failure.unsupportedPresentation }
        guard encoding == .utf8 || styles.isEmpty else { throw Failure.unsupportedPresentation }
        for style in styles where style.start < style.end {
            guard style.flags & ~7 == 0, style.fontID == defaultStyle.fontID,
                  style.fontSize == defaultStyle.fontSize, style.color == defaultStyle.color else { throw Failure.unsupportedPresentation }
        }
        if text.isEmpty { return nil }
        let scalars = Array(text.unicodeScalars)
        var output = "", active: UInt8 = 0, run = 0
        let tags: [(UInt8, String)] = [(1, "b"), (2, "i"), (4, "u")]
        for position in 0...scalars.count {
            while run < styles.count && styles[run].end <= position { run += 1 }
            let desired: UInt8 = position == scalars.count ? 0
                : run < styles.count && styles[run].start <= position ? styles[run].flags : defaultStyle.flags
            if desired != active {
                for (flag, tag) in tags.reversed() where active & flag != 0 { output += "</\(tag)>" }
                for (flag, tag) in tags where desired & flag != 0 { output += "<\(tag)>" }
                active = desired
            }
            if position == scalars.count { break }
            let scalar = scalars[position]
            switch scalar {
            case "&": output += "&amp;"
            case "<": output += "&lt;"
            case ">": output += "&gt;"
            case "\r": output += "\n"
            case "\n" where position > 0 && scalars[position - 1] == "\r": break
            default: output.unicodeScalars.append(scalar)
            }
            guard output.utf8.count <= 32_768 else { throw Failure.limitExceeded }
        }
        guard output.utf8.count <= 32_768 else { throw Failure.limitExceeded }
        return output
    }
}
