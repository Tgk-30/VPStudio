import CoreFoundation
import Foundation

/// Decoding must precede cue parsing: a wrong single-byte codec can preserve
/// every timestamp and still destroy all the dialogue.
enum SubtitleTextDecoding {
    static func decode(_ data: Data, language: String? = nil) -> String? {
        guard data.count <= SubtitleParser.maximumInputBytes else { return nil }
        func text(_ encoding: String.Encoding) -> String? {
            guard let decoded = String(data: data, encoding: encoding),
                  isPlausibleText(decoded) else { return nil }
            return stripLeadingBOM(decoded)
        }

        // Match UTF-32 first: its little-endian signature starts with the
        // entire UTF-16 signature. A malformed declared encoding must not
        // reach the language or Western single-byte fallback.
        if data.starts(with: [0xFF, 0xFE, 0, 0]) || data.starts(with: [0, 0, 0xFE, 0xFF]) {
            return data.count.isMultiple(of: 4) ? text(.utf32) : nil
        }
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { return text(.utf8) }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) { return text(.utf16) }
        if isPlausibleByteText(data) {
            if let unicode = text(.utf8) { return unicode }
            if let encoding = language.flatMap(legacyEncoding), let legacy = text(encoding) { return legacy }
            return text(.windowsCP1252) ?? text(.isoLatin1)
        }

        // Don't mistake arbitrary even-length input for UTF-16. Without a
        // BOM require a decoded timed-text marker in the candidate byte order.
        guard data.count.isMultiple(of: 2), data.contains(0) else { return nil }
        for encoding in [String.Encoding.utf16LittleEndian, .utf16BigEndian] {
            if let content = text(encoding),
               content.contains("-->") ||
               content.range(of: #"(?im)^[ \t]*Dialogue[ \t]*:"#, options: .regularExpression) != nil ||
               TTMLSubtitleParser.hasRootSignature(in: content) {
                return content
            }
        }
        return nil
    }

    static func stripLeadingBOM(_ text: String) -> String {
        guard text.unicodeScalars.first == "\u{FEFF}" else { return text }
        return String(text.unicodeScalars.dropFirst())
    }

    private static func legacyEncoding(for language: String) -> String.Encoding? {
        let tag = SubtitleFileLanguage.language(language).code(for: "").lowercased()
        let parts = tag.split(separator: "-")
        guard let base = parts.first else { return nil }
        let code: CFIndex
        switch base {
        case "ja": code = CFStringEncodings.dosJapanese.rawValue
        case "ko": code = CFStringEncodings.dosKorean.rawValue
        case "zh":
            // An explicit script wins over a regional default. A bare “zh”
            // is not sufficient to choose between incompatible legacy bytes.
            let tail = parts.dropFirst()
            if tail.contains("hans") || (!tail.contains("hant") && (tail.contains("cn") || tail.contains("sg"))) {
                code = 0x0632 // kCFStringEncodingGB_18030_2000 (GBK/GB2312 included).
            } else if tail.contains("hant") || tail.contains("tw") || tail.contains("hk") || tail.contains("mo") {
                code = CFStringEncodings.big5.rawValue
            } else { return nil }
        case "ru", "uk", "be", "bg", "mk": code = CFStringEncodings.windowsCyrillic.rawValue
        case "pl", "cs", "sk", "hu", "hr", "sl", "ro": code = CFStringEncodings.windowsLatin2.rawValue
        case "el": code = CFStringEncodings.windowsGreek.rawValue
        case "tr": code = CFStringEncodings.windowsLatin5.rawValue
        case "he": code = CFStringEncodings.windowsHebrew.rawValue
        case "ar": code = CFStringEncodings.windowsArabic.rawValue
        case "vi": code = CFStringEncodings.windowsVietnamese.rawValue
        case "th": code = CFStringEncodings.dosThai.rawValue
        default: return nil
        }
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(code)))
    }

    static func isPlausibleByteText(_ data: Data) -> Bool {
        guard !data.isEmpty else { return true }
        guard data.count <= SubtitleParser.maximumInputBytes else { return false }
        var controls = 0
        for byte in data {
            if byte == 0 { return false }
            if byte < 0x20, byte != 0x09, byte != 0x0A, byte != 0x0D { controls += 1 }
        }
        return Double(controls) / Double(data.count) < 0.05
    }

    static func isPlausibleText(_ content: String) -> Bool {
        guard !content.isEmpty else { return true }
        guard content.utf8.count <= SubtitleParser.maximumInputBytes else { return false }
        var controls = 0
        var count = 0
        for scalar in content.unicodeScalars {
            count += 1
            if CharacterSet.controlCharacters.contains(scalar), scalar != "\t", scalar != "\n", scalar != "\r" {
                controls += 1
            }
        }
        return count == 0 || Double(controls) / Double(count) < 0.05
    }
}
