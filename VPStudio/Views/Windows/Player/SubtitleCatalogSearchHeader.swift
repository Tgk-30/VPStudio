import SwiftUI

struct PlayerWindowSubtitleCatalogRoute: Equatable {
    let id = UUID()
    let streamID: String
    let sourceRevision: UUID

    func owns(_ current: Self?, streamID: String, sourceRevision: UUID, pickerIsShowing: Bool, allowsOnline: Bool) -> Bool {
        self == current && self.streamID == streamID && self.sourceRevision == sourceRevision && pickerIsShowing && allowsOnline
    }
}

struct PlayerFindSubtitlesEntry: View {
    let provider: SubtitleCatalogProvider
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(alignment: .center, spacing: VPSpace.normal) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(VPColor.info)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: VPSpace.micro) {
                    Text("Find Subtitles").font(.headline)
                    Text("Search \(provider.label)").font(.caption).foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: VPSpace.tight)
                Image(systemName: "chevron.forward")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens Search without changing the selected subtitle.")
        .accessibilityIdentifier("player.subtitles.find")
    }
}

struct PlayerAutomaticSubtitleNotice: View {
    let message: String

    var body: some View {
        Label {
            Text(message)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "info.circle").accessibilityHidden(true)
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .accessibilityIdentifier("player.subtitles.automaticNotice")
    }
}

struct SubtitleCatalogSearchHeader: View {
    @Binding var language: SubtitleCatalogLanguage
    let scope: String?
    let unavailableMessage: String
    var provider: SubtitleCatalogProvider = .openSubtitles
    let isSearching: Bool
    let isDownloading: Bool
    var titleDraft: Binding<String>? = nil
    let search: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(AppState.self) private var appState: AppState?
    /// nil until read. OpenSubtitles needs a key; say so on opening, not after Search (journey J35).
    @State private var hasOpenSubtitlesKey: Bool?

    static let missingKeyMessage = "Online subtitle search needs an OpenSubtitles API key. Add one in Settings → Subtitles."

    private var needsKey: Bool { provider == .openSubtitles && hasOpenSubtitlesKey == false }

    private func readKey() async {
        guard provider == .openSubtitles, let settings = appState?.settingsManager else { return }
        let raw = try? await settings.getString(key: SettingsKeys.openSubtitlesApiKey)
        guard !Task.isCancelled else { return }
        hasOpenSubtitlesKey = PlayerSubtitleServicePolicy.normalizedAPIKey(raw ?? nil) != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.snug) {
            Label(scope ?? unavailableMessage, systemImage: scope == nil ? "info.circle" : "captions.bubble")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if scope != nil {
                if let titleDraft { manualTitleField(titleDraft) }
                controls
                if needsKey {
                    Label(Self.missingKeyMessage, systemImage: "key")
                        .font(.callout)
                        .foregroundStyle(VPColor.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("player.subtitles.catalog.needsKey")
                } else {
                    Text(titleDraft == nil
                        ? "Searches \(provider.label). This language choice doesn’t change your saved preferences."
                        : "Searches \(provider.label). Changes apply only to subtitle search.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.vertical, VPSpace.micro)
        .task(id: provider == .openSubtitles) { await readKey() }
        .onReceive(NotificationCenter.default.publisher(for: .openSubtitlesDidChange)) { _ in
            Task { await readKey() }
        }
    }

    private var canSearch: Bool {
        guard !isSearching, !isDownloading, !needsKey else { return false }
        return titleDraft.map { SubtitleCatalogLookup.normalizedManualTitle($0.wrappedValue) != nil } ?? true
    }

    private func manualTitleField(_ draft: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: VPSpace.micro) {
            Text("Search title").font(.headline)
            TextField("Enter a title", text: draft)
                .textFieldStyle(.roundedBorder)
                .frame(minHeight: VPSpace.minTapTarget)
                .submitLabel(.search)
                .onSubmit { if canSearch { search() } }
                .disabled(isDownloading)
                .accessibilityLabel("Search title")
                .accessibilityIdentifier("player.subtitles.catalog.title")
            if !draft.wrappedValue.isEmpty, SubtitleCatalogLookup.normalizedManualTitle(draft.wrappedValue) == nil {
                Text("Enter a movie or series title, not a link or path.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var controls: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: VPSpace.tight))
            : AnyLayout(HStackLayout(spacing: VPSpace.normal))
        return layout {
            Menu {
                languageChoice(.preferred)
                ForEach(SubtitleCatalogLanguage.Group.allCases) { group in
                    Menu(group.label) {
                        ForEach(group.choices) { choice in languageChoice(choice) }
                    }
                }
            } label: {
                HStack(spacing: VPSpace.tight) {
                    Label(language.label, systemImage: "globe")
                        .fixedSize(horizontal: false, vertical: true)
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .accessibilityHidden(true)
                }
                .font(VPFont.label)
                .padding(.horizontal, VPSpace.normal)
                .frame(minWidth: VPSpace.minTapTarget, minHeight: VPSpace.minTapTarget)
                .glassSurface(.rest, cornerRadius: VPRadius.control)
            }
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .vpInteractive()
            .accessibilityLabel("Search language")
            .accessibilityValue(language.label)
            .accessibilityIdentifier("player.subtitles.catalog.language")
            .disabled(isDownloading)

            Button(action: search) {
                Label("Search", systemImage: "magnifyingglass")
            }
            .buttonStyle(VPButtonStyle(kind: .secondary))
            .disabled(!canSearch)
            .accessibilityIdentifier("player.subtitles.catalog.search")
        }
    }

    private func languageChoice(_ choice: SubtitleCatalogLanguage) -> some View {
        Button { language = choice } label: {
            if language == choice { Label(choice.label, systemImage: "checkmark") }
            else { Text(choice.label) }
        }
        .accessibilityAddTraits(language == choice ? .isSelected : [])
        .accessibilityIdentifier("player.subtitles.catalog.language.\(choice.id)")
    }
}

enum SubtitleCatalogFilter: String, CaseIterable {
    case all, dialogue, captions, forced, other

    init(role: PlayerTitlePreferences.Track.Role) {
        switch role {
        case .main: self = .dialogue
        case .sdh: self = .captions
        case .forced: self = .forced
        case .commentary, .audioDescription, .enhancedDialogue, .auxiliary: self = .other
        }
    }

    var label: String {
        switch self {
        case .all: "All"
        case .dialogue: "Dialogue"
        case .captions: "CC / SDH"
        case .forced: "Forced"
        case .other: "Other"
        }
    }
}

/// Keep the catalog's ranking and original download identities. Filtering
/// never changes the search language, the selected track, or the request.
struct SubtitleCatalogResults<Row> {
    let rows: [Row]
    let selection: SubtitleCatalogFilter
    let counts: [SubtitleCatalogFilter: Int]

    init(_ source: [Row], filter: SubtitleCatalogFilter, role: (Row) -> PlayerTitlePreferences.Track.Role) {
        var counts: [SubtitleCatalogFilter: Int] = [:]
        var matches: [Row] = []
        for row in source {
            let kind = SubtitleCatalogFilter(role: role(row))
            counts[kind, default: 0] += 1
            if kind == filter { matches.append(row) }
        }
        selection = counts.count > 1 && !matches.isEmpty ? filter : .all
        rows = selection == .all ? source : matches
        if counts.count > 1 { counts[.all] = source.count }
        self.counts = counts.count > 1 ? counts : [:]
    }
}

struct SubtitleCatalogFilterBar<Row>: View {
    let results: SubtitleCatalogResults<Row>
    let select: (SubtitleCatalogFilter) -> Void

    var body: some View {
        if !results.counts.isEmpty {
            FlowLayout(spacing: VPSpace.tight, wrapsWideItems: true) {
                ForEach(SubtitleCatalogFilter.allCases, id: \.self) { filter in
                    if let count = results.counts[filter] {
                        let selected = results.selection == filter
                        Button {
                            if !selected { select(filter) }
                        } label: {
                            HStack(spacing: 6) {
                                if selected { PlayerChosenTick() }
                                Text("\(filter.label)  \(count)")
                            }
                                .font(.callout.weight(.semibold).monospacedDigit())
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, VPSpace.normal)
                                .padding(.vertical, VPSpace.tight)
                                .frame(minWidth: VPSpace.minTapTarget, minHeight: VPSpace.minTapTarget)
                                .foregroundStyle(Color.white)
                                // The chosen filter is the plum selection (J48), not a white fill.
                                .background {
                                    if selected { VPNavSelectionBackground(isSelected: true, shape: VPPillShape()) }
                                    else { VPPillShape().fill(Color.white.opacity(0.12)) }
                                }
                                .contentShape(VPPillShape())
                        }
                        .buttonStyle(.plain)
                        .vpInteractive()
                        .accessibilityLabel(filter == .captions ? "Closed captions and SDH" : filter.label)
                        .accessibilityValue(count == 1 ? "1 result" : "\(count) results")
                        .accessibilityHint("Filters these results without searching again.")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("player.subtitles.catalog.filter.\(filter.rawValue)")
                    }
                }
            }
        }
    }
}

struct WindowSubtitleCatalogResults<Content: View>: View {
    @State private var filter: SubtitleCatalogFilter = .all
    let candidates: [PlayerSubtitleCatalogCandidate]
    let isDownloading: Bool
    @ViewBuilder let row: (PlayerSubtitleCatalogCandidate) -> Content

    var body: some View {
        let results = SubtitleCatalogResults(candidates, filter: filter) {
            PlayerSubtitlePolicy.catalogTrackPreference(for: $0.subtitle).role
        }
        SubtitleCatalogFilterBar(results: results) { filter = $0 }
            .disabled(isDownloading)
        ForEach(results.rows) { candidate in row(candidate) }
    }
}

struct PlayerSubtitleCatalogResultPresentation {
    let name: String
    let details: [String]
    let role: PlayerTitlePreferences.Track.Role

    /// Break dotted releases between words rather than splitting the last
    /// letter of ".srt" onto another line. Keep the spoken filename intact.
    var wrappingName: String {
        guard let lastDot = name.lastIndex(of: ".") else { return name }
        return name[..<lastDot].replacingOccurrences(of: ".", with: ".\u{200B}") + name[lastDot...]
    }

    init(_ subtitle: Subtitle, matchesVideoReleaseName: Bool = false, isLastChoice: Bool = false) {
        let preference = PlayerSubtitlePolicy.catalogTrackPreference(for: subtitle)
        role = preference.role
        name = preference.name.isEmpty ? "Subtitle file" : preference.name
        let language = PlayerTrackNamePolicy.qualifiedLanguageLabel(preference.preferredLanguageIdentifier)
            ?? preference.language.flatMap { Locale.current.localizedString(forLanguageCode: $0) }
        let roleLabel = role == .main ? "Dialogue subtitles"
            : PlayerTrackNamePolicy.subtitleRoleLabel(role, unlessNamedIn: "")
        details = [isLastChoice ? "Last chosen" : nil, language, roleLabel, matchesVideoReleaseName ? "Matching release name" : nil]
            .compactMap { $0 }
    }
}

struct PlayerSubtitleCatalogResultRow: View {
    let subtitle: Subtitle
    let isLoaded: Bool
    var matchesVideoReleaseName = false
    var isLastChoice = false

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let presentation = PlayerSubtitleCatalogResultPresentation(subtitle)
        VStack(alignment: .leading, spacing: VPSpace.micro) {
            Text(verbatim: presentation.wrappingName)
                .accessibilityLabel(Text(verbatim: presentation.name))
                .font(VPFont.bodyEmphasis)
                .lineLimit(3)
                .truncationMode(.middle)
                .fixedSize(horizontal: false, vertical: true)
            if !presentation.details.isEmpty {
                Text(presentation.details.joined(separator: " · "))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if matchesVideoReleaseName {
                Label("Matching release name", systemImage: "checkmark.seal")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(VPColor.info)
                    .fixedSize(horizontal: false, vertical: true)
            }
            metadata
        }
        .frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var metadata: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: VPSpace.micro))
            : AnyLayout(FlowLayout(spacing: VPSpace.tight))
        return layout {
            if isLastChoice {
                Label("Last chosen", systemImage: "clock.arrow.circlepath")
                    .fontWeight(.semibold)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let rating = subtitle.rating {
                Label("\(rating, specifier: "%.1f")", systemImage: "star.fill")
                    .accessibilityLabel(Text("Rating \(rating, specifier: "%.1f")"))
            }
            if let downloads = subtitle.downloadCount {
                Label("\(downloads)", systemImage: "arrow.down")
                    .accessibilityLabel("\(downloads) downloads")
            }
            Label(isLoaded ? "Use loaded track" : "Download", systemImage: isLoaded ? "checkmark.circle" : "arrow.down.circle")
                .foregroundStyle(VPColor.info)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

struct SubtitleCatalogPendingRow: View {
    enum Operation {
        case search
        case download
        case fileImport

        var status: LocalizedStringKey {
            switch self {
            case .search: "Searching subtitles…"
            case .download: "Downloading subtitle…"
            case .fileImport: "Reading subtitle file…"
            }
        }

        var cancelTitle: LocalizedStringKey {
            switch self {
            case .search: "Cancel Search"
            case .download: "Cancel Download"
            case .fileImport: "Cancel Import"
            }
        }

        var symbol: String {
            switch self {
            case .search: "magnifyingglass"
            case .download: "arrow.down.circle"
            case .fileImport: "doc.text.magnifyingglass"
            }
        }

        var cancelID: String {
            switch self {
            case .search: "player.subtitles.cancel-search"
            case .download: "player.subtitles.cancel-download"
            case .fileImport: "player.subtitles.cancel-import"
            }
        }
    }

    let operation: Operation
    let cancel: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: VPSpace.tight))
            : AnyLayout(HStackLayout(spacing: VPSpace.normal))
        layout {
            Label(operation.status, systemImage: operation.symbol)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: cancel) {
                Text(operation.cancelTitle).fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(VPButtonStyle(kind: .tertiary))
            .accessibilityIdentifier(operation.cancelID)
        }
        .padding(.vertical, VPSpace.micro)
    }
}
