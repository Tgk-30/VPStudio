import SwiftUI

/// Filters tracks already in the player, not an online catalog.
struct PlayerTrackFilter {
    static let minimumTrackCount = 6
    static let maximumQueryScalars = 96

    private typealias Track = PlayerTitlePreferences.Track
    private let terms: [String]
    private let qualifiedLanguages: [Track]
    private let locale: Locale

    init(_ query: String, locale: Locale = .current) {
        self.locale = locale
        let bounded = Self.boundedQuery(query).folding(options: .widthInsensitive, locale: nil)
        var words: [String] = []
        var languages: [Track] = []
        for token in bounded.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "-" && $0 != "_" }) {
            if let language = Self.qualifiedLanguage(String(token)) { languages.append(language) }
            else { words += Self.words(String(token), locale: locale) }
        }
        terms = words
        qualifiedLanguages = languages
    }

    var isActive: Bool { !terms.isEmpty || !qualifiedLanguages.isEmpty }

    static func boundedQuery(_ query: String) -> String {
        String(String.UnicodeScalarView(query.unicodeScalars.prefix(maximumQueryScalars)))
    }

    func matches(name: String, language: String?, role: PlayerTitlePreferences.Track.Role?) -> Bool {
        matches(Track(name: name, language: language, declaredRole: role))
    }

    func matches(_ track: PlayerTitlePreferences.Track) -> Bool {
        guard isActive else { return true }
        guard qualifiedLanguages.allSatisfy({ $0.automaticLanguageRank(for: track).map { $0 < 2 } == true })
        else { return false }
        guard !terms.isEmpty else { return true }
        let baseLanguage = track.language.flatMap { locale.localizedString(forLanguageCode: $0) }
        let variant = PlayerTrackNamePolicy.qualifiedLanguageLabel(track.preferredLanguageIdentifier, locale: locale)
        let roleTerms: String? = switch track.role {
        case .forced: "forced"
        case .sdh: "sdh cc closed captions accessibility hearing impaired"
        case .commentary: "commentary"
        case .audioDescription: "audio description described descriptive video ad dvs accessibility"
        case .enhancedDialogue: "enhanced dialogue speech intelligibility"
        case .auxiliary: "auxiliary alternate"
        default: nil
        }
        let inventory = [track.name, track.preferredLanguageIdentifier, baseLanguage, variant, roleTerms]
            .compactMap { $0 }.joined(separator: " ")
        let index = Self.words(inventory, locale: locale)
        return terms.enumerated().allSatisfy { offset, term in
            if let count = track.sourceChannelCount {
                // "1 channel" must not match sixteen channels or a
                // six-channel track named "Edition 1".
                if offset + 1 < terms.count, ["channel", "channels", "ch"].contains(terms[offset + 1]),
                   let number = Int(term) { return number == count }
                if term.hasSuffix("ch"), let number = Int(term.dropLast(2)) { return number == count }
                if offset > 0, ["channel", "channels", "ch"].contains(term),
                   let number = Int(terms[offset - 1]) { return number == count }
                if term == String(count) || (count > 2 && term == "multichannel") { return true }
            }
            return index.contains { $0.hasPrefix(term) }
        }
    }

    private static func words(_ value: String, locale: Locale) -> [String] {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: locale)
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    private static let knownLanguages = Set(Locale.LanguageCode.isoLanguageCodes.map {
        $0.identifier(.alpha2) ?? $0.identifier
    })

    private static func qualifiedLanguage(_ token: String) -> Track? {
        guard token.contains("-") || token.contains("_") else { return nil }
        let value = Track(name: "", language: token)
        guard let base = value.language, knownLanguages.contains(base), let tag = value.languageTag else { return nil }
        // Keep an explicit script/region together. Splitting "pt-PT" into two
        // copies of "pt" accidentally matches any Portuguese track. Ordinary
        // hyphenated filenames are still searched as words.
        let parts = tag.split(separator: "-").dropFirst()
        guard parts.count <= 2, parts.allSatisfy({ part in
            switch part.count {
            case 2: Locale.Region(String(part)).isISORegion
            case 3: part.utf8.allSatisfy { (48...57).contains($0) }
            case 4: Locale.Script(String(part)).isISOScript
            default: false
            }
        }) else { return nil }
        return value
    }
}

/// Keeps the playing track visible without counting it as a search result.
struct PlayerAudioTrackMenuProjection {
    let showsFilter: Bool
    let matchingIndices: [Int]
    let pinnedCurrentIndex: Int?

    init(
        tracks: [PlayerTitlePreferences.Track],
        selectedIndex: Int?,
        query: String,
        locale: Locale = .current
    ) {
        let filter = PlayerTrackFilter(query, locale: locale)
        showsFilter = tracks.count >= PlayerTrackFilter.minimumTrackCount || !query.isEmpty
        matchingIndices = tracks.indices.filter { filter.matches(tracks[$0]) }
        if let selectedIndex, tracks.indices.contains(selectedIndex), !matchingIndices.contains(selectedIndex) {
            pinnedCurrentIndex = selectedIndex
        } else {
            pinnedCurrentIndex = nil
        }
    }
}

enum PlayerTrackSearchKind: String {
    case subtitles
    case audio

    var filterHint: LocalizedStringKey {
        switch self {
        case .subtitles: "Filters only the subtitle tracks already in this player."
        case .audio: "Filters only the audio tracks already in this player."
        }
    }

    var noMatches: LocalizedStringKey {
        switch self {
        case .subtitles: "No tracks match. Try a language, name, or caption type."
        case .audio: "No tracks match. Try a language, name, or audio type."
        }
    }
}

struct PlayerTrackSearchFeedback: View {
    let kind: PlayerTrackSearchKind
    let matchingCount: Int
    let trackCount: Int

    var body: some View {
        if matchingCount == 0 {
            Text(kind.noMatches)
                .font(.callout).foregroundStyle(.secondary)
                .accessibilityIdentifier("player.\(kind.rawValue).noTrackMatches")
        } else {
            Text("\(matchingCount) of \(trackCount) tracks")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct PlayerTrackSearch: View {
    @Environment(\.dynamicTypeSize) private var textSize
    @Binding var query: String
    let matchingCount: Int
    let trackCount: Int
    var kind: PlayerTrackSearchKind = .subtitles

    var body: some View {
        let layout = textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 8))
        return VStack(alignment: .leading, spacing: 6) {
            layout { field; clearButton }
            if PlayerTrackFilter(query).isActive {
                PlayerTrackSearchFeedback(kind: kind, matchingCount: matchingCount, trackCount: trackCount)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var field: some View {
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal.decrease")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Filter tracks", text: $query)
                .textFieldStyle(.plain)
                .accessibilityHint(Text(kind.filterHint))
                .accessibilityIdentifier("player.\(kind.rawValue).filter")
        }
        .padding(.horizontal, 12)
        .frame(minHeight: VPSpace.minTapTarget)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: VPRadius.chip, style: .continuous))
    }

    @ViewBuilder private var clearButton: some View {
        if !query.isEmpty {
            Button(action: { query = "" }) {
                Text("Clear")
                    .frame(minWidth: VPSpace.minTapTarget, minHeight: VPSpace.minTapTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.bordered)
            .fixedSize()
            .accessibilityLabel("Clear track filter")
            .accessibilityIdentifier("player.\(kind.rawValue).clearFilter")
        }
    }
}

struct PlayerAudioTrackMenu: View {
    struct Option: Identifiable {
        enum ID: Hashable {
            case native(String)
            case compatibility(Int)
        }

        let id: ID
        let track: PlayerTitlePreferences.Track
        let isSelected: Bool
        let select: @MainActor () -> Void
    }

    @Binding var query: String
    let options: [Option]

    var body: some View {
        let results = PlayerAudioTrackMenuProjection(
            tracks: options.map(\.track),
            selectedIndex: options.firstIndex(where: \.isSelected),
            query: query
        )
        if results.showsFilter {
            Section {
                PlayerTrackSearch(
                    query: Binding(get: { query }, set: { query = PlayerTrackFilter.boundedQuery($0) }),
                    matchingCount: results.matchingIndices.count,
                    trackCount: options.count,
                    kind: .audio
                )
            }
        }
        if let index = results.pinnedCurrentIndex {
            Section("Current Track") { row(options[index]) }
        }
        if !results.matchingIndices.isEmpty {
            Section("Audio Tracks") {
                ForEach(results.matchingIndices.map { options[$0] }, content: row)
            }
        }
    }

    private func row(_ option: Option) -> some View {
        Button(action: option.select) {
            PlayerAudioTrackRow(track: option.track, isSelected: option.isSelected)
        }
        .accessibilityAddTraits(option.isSelected ? .isSelected : [])
    }
}
