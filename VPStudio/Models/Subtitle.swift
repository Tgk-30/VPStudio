import Foundation

struct Subtitle: Codable, Sendable, Identifiable, Equatable {
    var id: String
    var language: String
    var fileName: String
    var url: String
    var format: SubtitleFormat
    var fileId: Int?
    var rating: Double?
    var downloadCount: Int?
    var isHearingImpaired: Bool?
    var source: String?
    var releaseName: String? = nil

    var downloadURL: URL? {
        guard let parsed = URL(string: url),
              let scheme = parsed.scheme?.lowercased(),
              ["http", "https", "file"].contains(scheme) else {
            return nil
        }
        return parsed
    }

    var displayName: String {
        var name = language.uppercased()
        if let hi = isHearingImpaired, hi { name += " (HI)" }
        return name
    }

    var resolvedFormat: SubtitleFormat {
        format.isSupportedSubtitle ? format : SubtitleFormat.parse(from: fileName)
    }

    var isSupportedSubtitle: Bool { resolvedFormat.isSupportedSubtitle }
}

enum SubtitleFormat: String, Codable, Sendable {
    case srt
    case vtt
    case ass
    case ssa
    case ttml
    case timedSidecar
    case bitmapSidecar
    case unknown

    static let supportedFilenameExtensions = ["srt", "vtt", "webvtt", "ass", "ssa", "ttml", "dfxp"]

    // Only explicit local selection admits ambiguous extensions; providers
    // and automatic downloads retain the existing format allow-list.
    static let localFilenameExtensions = supportedFilenameExtensions
        + ["sub", "txt", "mpl", "mpl2", "smi", "sami", "sup", "idx"]

    static func localFormat(for filename: String, data: Data) -> Self {
        let ext = (filename as NSString).pathExtension.lowercased()
        switch ext {
        case "sup": return .bitmapSidecar
        case "sub" where data.starts(with: [0, 0, 1, 0xBA]): return .bitmapSidecar
        case "sub", "txt", "mpl", "mpl2", "smi", "sami": return .timedSidecar
        default: return parse(from: filename)
        }
    }

    static func parse(from filename: String) -> SubtitleFormat {
        let ext = (filename as NSString).pathExtension.lowercased()
        switch ext {
        case "srt": return .srt
        case "vtt", "webvtt": return .vtt
        case "ass": return .ass
        case "ssa": return .ssa
        case "ttml", "dfxp": return .ttml
        default: return .unknown
        }
    }

    var isSupportedSubtitle: Bool {
        self != .unknown
    }

    /// Trust a recognizable subtitle header over a conflicting label, but
    /// only after the source has been admitted as a supported subtitle type.
    /// The selected parser still determines whether the file has usable cues.
    func confirmedByDecodedContent(_ content: String) -> Self {
        guard isSupportedSubtitle else { return self }
        let bytes = content.utf8
        let header = bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? bytes.dropFirst(3) : bytes[...]
        if header.starts(with: "WEBVTT".utf8), let separator = header.dropFirst(6).first,
           [9, 10, 13, 32].contains(separator) { return .vtt }
        let prefix = String(decoding: header.prefix(16 * 1024), as: UTF8.self)
        if let script = Self.scriptSignature(in: prefix) { return script }
        if TTMLSubtitleParser.hasRootSignature(in: prefix) { return .ttml }
        if self != .srt, SubtitleParser.hasSubRipSignature(in: prefix) { return .srt }
        return self
    }

    private static func scriptSignature(in prefix: String) -> Self? {
        let lines = prefix.split(whereSeparator: \.isNewline).prefix(256)
        guard let first = lines.first, first.trimmingCharacters(in: .whitespaces).lowercased() == "[script info]"
        else { return nil }
        for line in lines.dropFirst() {
            let field = line.trimmingCharacters(in: .whitespaces)
            if field.hasPrefix("[") { break }
            let parts = field.split(separator: ":", maxSplits: 1)
            guard parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces).lowercased() == "scripttype" else { continue }
            switch parts[1].trimmingCharacters(in: .whitespaces).lowercased() {
            case "v4.00": return .ssa
            case "v4.00+", "v4.00++": return .ass
            default: return nil
            }
        }
        return nil
    }

    /// File extension used when writing a subtitle to disk.
    var fileExtension: String {
        switch self {
        case .srt: return "srt"
        case .vtt: return "vtt"
        case .ass: return "ass"
        case .ssa: return "ssa"
        case .ttml: return "ttml"
        case .timedSidecar: return "sub"
        case .bitmapSidecar: return "sup"
        case .unknown: return "srt"
        }
    }
}
