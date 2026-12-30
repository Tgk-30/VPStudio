import Foundation

struct SubtitleTextAppearance: Equatable, Sendable {
    static let `default` = SubtitleTextAppearance()
    static let presets: [(name: String, hex: String)] = [
        ("White", "#ffffff"), ("Yellow", "#ffe066"), ("Cyan", "#9be7ff"), ("Mint", "#9bffb0"),
    ]
    static let backgroundPresets = [0.0, 0.35, 0.65, 0.95]
    private(set) var textColorHex: String
    private(set) var backgroundOpacity: Double

    init(textColorHex: String = "#ffffff", backgroundOpacity: Double = 0.8) {
        let color = textColorHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.textColorHex = color.count == 7 && color.first == "#"
            && color.dropFirst().allSatisfy({ $0.isASCII && $0.isHexDigit }) ? color : "#ffffff"
        self.backgroundOpacity = backgroundOpacity.isFinite
            ? (max(0, min(0.95, backgroundOpacity)) * 100).rounded() / 100 : 0.8
    }

    init(storage: [String: String]) {
        self.init(textColorHex: storage[SettingsKeys.subtitleTextColor] ?? "#ffffff",
                  backgroundOpacity: storage[SettingsKeys.subtitleBackgroundOpacity].flatMap(Double.init) ?? 0.8)
    }

    var storageValues: [String: String] {
        [SettingsKeys.subtitleTextColor: textColorHex,
         SettingsKeys.subtitleBackgroundOpacity: String(backgroundOpacity)]
    }

    var colorName: String { Self.presets.first { $0.hex == textColorHex }?.name ?? "Custom" }
    var backgroundLabel: String { "\(Int((backgroundOpacity * 100).rounded()))%" }
    var summary: String { "\(colorName) · \(backgroundLabel) background" }
    var rgb: (red: Double, green: Double, blue: Double) {
        let value = UInt32(textColorHex.dropFirst(), radix: 16) ?? 0xffffff
        return (Double((value >> 16) & 255) / 255, Double((value >> 8) & 255) / 255, Double(value & 255) / 255)
    }

    enum Channel: String, CaseIterable {
        case red = "Red", green = "Green", blue = "Blue"
    }

    func intensity(_ channel: Channel) -> Double {
        let component = switch channel {
        case .red: rgb.red
        case .green: rgb.green
        case .blue: rgb.blue
        }
        return (component * 255).rounded()
    }

    func adjusting(_ channel: Channel, to value: Double) -> Self {
        guard value.isFinite else { return self }
        let bytes = Channel.allCases.map { $0 == channel ? min(255, max(0, value)).rounded() : intensity($0) }
        let hex = "#" + bytes.map { String(format: "%02x", Int($0)) }.joined()
        return Self(textColorHex: hex, backgroundOpacity: backgroundOpacity)
    }

    func requiresNativeStyleRule(fontSize: Double) -> Bool {
        self != .default || abs(SubtitleSettingsPolicy.clampedFontSize(fontSize) - SubtitleSettingsPolicy.defaultFontSize) > 0.001
    }
}

enum CaptionAppearanceStorageState: Equatable {
    case loading, ready, loadFailed, saveFailed
    var permitsEditing: Bool { self == .ready || self == .saveFailed }
}

enum SubtitleSettingsPolicy {
    static let defaultLanguage = "en"
    static let defaultAutoSearch = true
    static let defaultFontSize: Double = 24
    static let minFontSize: Double = 12
    static let maxFontSize: Double = 48
    static let defaultOffsetMilliseconds = 0
    static let minOffsetMilliseconds = -10_000
    static let maxOffsetMilliseconds = 10_000

    static func resolvedLanguage(_ storedValue: String?) -> String {
        let trimmed = storedValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? defaultLanguage : trimmed
    }

    static func resolvedAutoSearch(_ storedValue: Bool?) -> Bool {
        storedValue ?? defaultAutoSearch
    }

    static func resolvedFontSize(_ storedValue: String?) -> Double {
        guard let storedValue,
              let parsed = Double(storedValue.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return defaultFontSize
        }

        return clampedFontSize(parsed)
    }

    static func resolvedSavedFontSize(_ storedValue: Double?) -> Double {
        clampedFontSize(storedValue ?? defaultFontSize)
    }

    static func clampedFontSize(_ size: Double) -> Double {
        guard size.isFinite else { return defaultFontSize }
        return max(minFontSize, min(maxFontSize, size))
    }

    static func resolvedOffsetMilliseconds(_ storedValue: String?) -> Int {
        guard let storedValue,
              let parsed = Int(storedValue.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return defaultOffsetMilliseconds
        }

        return max(minOffsetMilliseconds, min(maxOffsetMilliseconds, parsed))
    }

    static func formattedOffset(_ milliseconds: Int) -> String {
        guard milliseconds != 0 else { return "In Sync" }
        let seconds = Double(abs(milliseconds)) / 1_000
        // Direction comes from the shared policy. This screen used to render a
        // positive offset as "late" while the in-player control rendered the same
        // stored number as "showing earlier" — one of the two had to be wrong,
        // and the engine's `time + offset` arithmetic says a positive value shows
        // subtitles earlier. Both screens now read one source of truth.
        let suffix = PlayerSubtitleSyncPolicy.directionWord(forMilliseconds: milliseconds)
        return String(format: "%.1fs %@", seconds, suffix)
    }
}

enum PlaybackLanguageKind: String, Identifiable {
    case subtitles, audio

    var id: String { rawValue }
    var title: String { self == .subtitles ? "Subtitle Languages" : "Audio Language" }
    var settingsKey: String { self == .subtitles ? SettingsKeys.subtitleLanguage : SettingsKeys.audioLanguage }
    var icon: String { self == .subtitles ? "captions.bubble" : "waveform" }
}

struct PlaybackLanguageDraft: Equatable {
    struct Choice: Identifiable {
        let id: String
        let name: String

        func matches(_ query: String) -> Bool {
            query.isEmpty || name.localizedStandardContains(query) || id.localizedStandardContains(query)
        }
    }

    let kind: PlaybackLanguageKind
    private(set) var codes: [String]

    init(kind: PlaybackLanguageKind, saved: String) {
        self.kind = kind
        codes = PlayerSubtitlePolicy.preferredLanguageCodes(from: saved)
    }

    var serialized: String? {
        codes.isEmpty ? nil : (kind == .audio ? codes[0] : codes.joined(separator: ", "))
    }

    var canSave: Bool { kind == .subtitles || !codes.isEmpty }

    mutating func followDeviceLanguages() {
        guard kind == .subtitles else { return }
        codes = []
    }

    mutating func select(_ code: String) {
        if kind == .audio { codes = [code] }
        else if !codes.contains(code) { codes.append(code) }
    }

    mutating func remove(_ code: String) {
        guard kind == .subtitles, codes.count > 1 else { return }
        codes.removeAll { $0 == code }
    }

    mutating func moveToFirst(_ code: String) {
        guard kind == .subtitles, let index = codes.firstIndex(of: code), index > 0 else { return }
        codes.remove(at: index)
        codes.insert(code, at: 0)
    }

    static func name(for code: String, locale: Locale) -> String {
        locale.localizedString(forIdentifier: code) ?? locale.localizedString(forLanguageCode: code) ?? code
    }

    static func choices(in locale: Locale, keeping codes: [String]) -> [Choice] {
        let isoCodes = Locale.LanguageCode.isoLanguageCodes.compactMap { $0.identifier(.alpha2) }
        let regionalCodes = Locale.availableIdentifiers.filter { $0.contains("_") || $0.contains("-") }
        // These distinctions also appear in subtitle files with no OS locale.
        let scripts = ["zh-Hans", "zh-Hant", "sr-Cyrl", "sr-Latn"]
        let available = PlayerSubtitlePolicy.preferredLanguageCodes(
            from: (codes + isoCodes + regionalCodes + scripts).joined(separator: ","))
        return available.map { Choice(id: $0, name: name(for: $0, locale: locale)) }.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }
}
