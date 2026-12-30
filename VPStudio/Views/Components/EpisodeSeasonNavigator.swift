import SwiftUI

struct EpisodeSeasonGuide: Equatable {
    enum Presentation: Equatable { case hidden, summary, adaptive, picker }

    static let maximumInlineChoices = 6
    let seasons: [Season]
    let selected: Season?

    init(seasons: [Season], selectedNumber: Int?) {
        var seen = Set<Int>()
        let available = seasons.filter {
            EpisodePlaybackCoordinate(season: $0.seasonNumber, episode: 1) != nil
                && seen.insert($0.seasonNumber).inserted
        }.sorted { $0.seasonNumber < $1.seasonNumber }
        self.seasons = available
        selected = available.first { $0.seasonNumber == selectedNumber }
    }

    func presentation(atAccessibilitySize: Bool) -> Presentation {
        guard !seasons.isEmpty else { return .hidden }
        if seasons.count == 1, selected != nil { return .summary }
        if atAccessibilitySize || seasons.count > Self.maximumInlineChoices || selected == nil { return .picker }
        return .adaptive
    }

    func allowsSelection(_ number: Int) -> Bool {
        selected?.seasonNumber != number && seasons.contains { $0.seasonNumber == number }
    }

    func matching(_ text: String) -> [Season] {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.widthInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        guard !query.isEmpty else { return seasons }
        // A number is a destination, not a substring of every later season.
        let number = query.hasPrefix("season") ? query.dropFirst(6) : query.dropFirst(query.hasPrefix("s") ? 1 : 0)
        let digits = number.trimmingCharacters(in: .whitespaces)
        if (1...3).contains(digits.utf8.count), digits.utf8.allSatisfy({ (48...57).contains($0) }),
           let season = Int(digits) {
            return seasons.filter { $0.seasonNumber == season }
        }

        // Search aliases only filter the rows already in this presentation.
        // A typed title can never create a new season or start a lookup.
        let key = TitleSearchQueryPolicy.titleKey(query)
        let candidates = TitleSearchQueryPolicy.candidates(for: query)
        let aliases = candidates.first.map(TitleSearchQueryPolicy.titleKey) == key
            ? Set(candidates.dropFirst().map(TitleSearchQueryPolicy.titleKey)) : []
        return seasons.filter { season in
            if Self.title(for: season.seasonNumber).localizedStandardContains(query)
                || season.name.localizedStandardContains(query) { return true }
            guard !key.isEmpty, let name = Self.alternateName(for: season) else { return false }
            let normalized = TitleSearchQueryPolicy.titleKey(name)
            if normalized.contains(key) || aliases.contains(normalized) { return true }
            guard key.count >= 3, let suffix = name.split(separator: ":").last else { return false }
            let words = TitleSearchQueryPolicy.presentationKey(String(suffix)).split(separator: " ")
            return String(words.compactMap(\.first)) == key
        }
    }

    func scrollTarget(for search: String) -> Int? {
        if search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return selected?.seasonNumber ?? seasons.first?.seasonNumber
        }
        return matching(search).first?.seasonNumber
    }

    static func title(for number: Int) -> String {
        number == 0 ? "Specials" : "Season \(number)"
    }

    static func alternateName(for season: Season) -> String? {
        let clean = season.name.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }.joined(separator: " ")
        // Server continuations append the same season label we already show.
        // Keep the complete catalog name searchable, including the suffix.
        let label = title(for: season.seasonNumber)
        let suffix = " · " + label
        let name = clean.hasSuffix(suffix) ? String(clean.dropLast(suffix.count)) : clean
        guard !name.isEmpty, name.caseInsensitiveCompare(label) != .orderedSame else { return nil }
        return String(name.prefix(96))
    }

    static func episodeCount(for season: Season) -> String? {
        guard season.episodeCount > 0 else { return nil }
        return season.episodeCount == 1 ? "1 episode" : "\(season.episodeCount) episodes"
    }
}

struct EpisodeSeasonPickerRequest: Identifiable {
    let id = UUID()
    let guide: EpisodeSeasonGuide

    func admits(_ number: Int, activeID: UUID?, current: EpisodeSeasonGuide, isDisabled: Bool) -> Bool {
        id == activeID && !isDisabled && guide == current && guide.allowsSelection(number)
    }
}

/// Keep the request until its dismissal completes. A season read can
/// replace the guide's rows and scroll target, so don't start it underneath
/// the outgoing picker or let a re-open claim the pending selection.
struct EpisodeSeasonPickerHandoff {
    private var request: EpisodeSeasonPickerRequest?
    private var pendingSeason: Int?
    private var isPresented = false

    var presented: EpisodeSeasonPickerRequest? { isPresented ? request : nil }
    var requestID: UUID? { request?.id }
    var isBusy: Bool { request != nil }

    mutating func present(_ guide: EpisodeSeasonGuide, isDisabled: Bool) {
        guard !isBusy, !isDisabled, !guide.seasons.isEmpty else { return }
        request = .init(guide: guide)
        isPresented = true
    }

    mutating func stage(_ number: Int, for id: UUID, current: EpisodeSeasonGuide, isDisabled: Bool) {
        guard let presented, presented.admits(number, activeID: id, current: current, isDisabled: isDisabled) else { return }
        pendingSeason = number
        isPresented = false
    }

    mutating func dismissWithoutChoice(_ id: UUID) {
        guard presented?.id == id else { return }
        invalidate()
    }

    mutating func invalidate() {
        isPresented = false
        pendingSeason = nil
    }

    mutating func finishDismissal(_ id: UUID, current: EpisodeSeasonGuide, isDisabled: Bool) -> Int? {
        guard !isPresented, let request, request.id == id else { return nil }
        defer {
            self.request = nil
            pendingSeason = nil
        }
        guard let pendingSeason,
              request.admits(pendingSeason, activeID: request.id, current: current, isDisabled: isDisabled) else { return nil }
        return pendingSeason
    }
}

/// Selection stays visible above the episodes, without a horizontally
/// scrolling season rail resetting to its first item on a new window.
struct EpisodeSeasonNavigator: View {
    let seasons: [Season]
    let selectedNumber: Int?
    var isDisabled = false
    let accessibilityID: String
    let onSelect: (Int) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var picker = EpisodeSeasonPickerHandoff()

    var body: some View {
        let guide = EpisodeSeasonGuide(seasons: seasons, selectedNumber: selectedNumber)
        let renderedID = picker.requestID
        Group {
            switch guide.presentation(atAccessibilitySize: typeSize.isAccessibilitySize) {
            case .hidden:
                EmptyView()
            case .summary:
                if let selected = guide.selected {
                    EpisodeSeasonMenuLabel(season: selected, showsIndicator: false)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier(accessibilityID)
                }
            case .adaptive:
                ViewThatFits(in: .horizontal) {
                    inlineChoices(guide).fixedSize(horizontal: true, vertical: false)
                    seasonPickerButton(guide)
                }
            case .picker:
                seasonPickerButton(guide)
            }
        }
        .disabled(isDisabled)
        .sheet(item: Binding(get: { picker.presented }, set: { value in
            if value == nil, let renderedID { picker.dismissWithoutChoice(renderedID) }
        }), onDismiss: {
            if let renderedID, let number = picker.finishDismissal(renderedID, current: guide, isDisabled: isDisabled) {
                select(number, in: guide)
            }
        }) { request in
            EpisodeSeasonPicker(guide: request.guide, accessibilityID: accessibilityID, onSelect: { number in
                picker.stage(number, for: request.id, current: guide, isDisabled: isDisabled)
            }, onClose: {
                picker.dismissWithoutChoice(request.id)
            })
        }
        .onChange(of: guide) { _, _ in picker.invalidate() }
        .onChange(of: isDisabled) { _, disabled in if disabled { picker.invalidate() } }
        .onDisappear { picker = .init() }
    }

    private func inlineChoices(_ guide: EpisodeSeasonGuide) -> some View {
        HStack(spacing: VPSpace.tight) {
            ForEach(guide.seasons, id: \.seasonNumber) { season in
                let selected = season.seasonNumber == guide.selected?.seasonNumber
                Button { select(season.seasonNumber, in: guide) } label: {
                    Text(EpisodeSeasonGuide.title(for: season.seasonNumber))
                        .font(.subheadline.weight(selected ? .semibold : .medium))
                        .foregroundStyle(selected ? VPColor.textPrimary : VPColor.textSecondary)
                        .padding(.horizontal, VPSpace.normal)
                        .frame(minWidth: VPSpace.minTapTarget, minHeight: VPSpace.minTapTarget)
                        // One selected-chip look across the app: the plum nav selection (journey J24).
                        .background {
                            if selected {
                                VPNavSelectionBackground(isSelected: true, shape: VPPillShape())
                            } else {
                                VPPillShape().fill(VPColor.glassTintRaised)
                                VPPillShape().strokeBorder(VPColor.specularDim).allowsHitTesting(false)
                            }
                        }
                        .contentShape(VPPillShape())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("\(accessibilityID).\(season.seasonNumber)")
                #if os(visionOS)
                .hoverEffect(.highlight)
                #endif
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Seasons")
        .accessibilityIdentifier(accessibilityID)
    }

    private func seasonPickerButton(_ guide: EpisodeSeasonGuide) -> some View {
        Button {
            picker.present(guide, isDisabled: isDisabled)
        } label: {
            EpisodeSeasonMenuLabel(season: guide.selected, showsIndicator: true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Season")
        .accessibilityValue(guide.selected.map { season in
            [EpisodeSeasonGuide.title(for: season.seasonNumber), EpisodeSeasonGuide.alternateName(for: season),
             EpisodeSeasonGuide.episodeCount(for: season)].compactMap { $0 }.joined(separator: ", ")
        } ?? "Not selected")
        .accessibilityHint("Choose a season.")
        .accessibilityIdentifier(accessibilityID)
        #if os(visionOS)
        .hoverEffect(.highlight)
        #endif
    }

    private func select(_ number: Int, in guide: EpisodeSeasonGuide) {
        guard !isDisabled, !picker.isBusy, guide.allowsSelection(number) else { return }
        onSelect(number)
    }
}

struct EpisodeSeasonPicker: View {
    let guide: EpisodeSeasonGuide
    let accessibilityID: String
    let onSelect: (Int) -> Void
    let onClose: () -> Void
    @State private var search = ""

    var body: some View {
        VStack(spacing: VPSpace.normal) {
            EpisodeSeasonPickerHeader(search: $search,
                showsSearch: guide.seasons.count > EpisodeSeasonGuide.maximumInlineChoices,
                accessibilityID: accessibilityID, onClose: onClose)
                .padding(.horizontal, VPSpace.roomy)
                .padding(.top, VPSpace.normal)
            ScrollViewReader { reader in
                ScrollView {
                    EpisodeSeasonPickerChoices(guide: guide, search: search, accessibilityID: accessibilityID, onSelect: onSelect)
                        .padding(.horizontal, VPSpace.roomy)
                        .padding(.bottom, VPSpace.roomy)
                }
                .onChange(of: search, initial: true) { _, value in
                    guard let target = guide.scrollTarget(for: value) else { return }
                    let browsing = value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    reader.scrollTo(target, anchor: browsing ? .center : .top)
                }
            }
        }
        .background { VPBackground(suppressesMaterial: true) }
        .accessibilityAction(.escape) { onClose() }
    }
}

struct EpisodeSeasonPickerHeader: View {
    @Binding var search: String
    let showsSearch: Bool
    let accessibilityID: String
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: VPSpace.snug) {
            HStack(spacing: VPSpace.snug) {
                Text("Seasons")
                    .font(VPFont.title1)
                    .foregroundStyle(VPColor.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button("Done", action: onClose)
                    .buttonStyle(VPButtonStyle(kind: .secondary))
                    .fixedSize()
                    .accessibilityLabel("Close season picker")
                    .accessibilityIdentifier("\(accessibilityID).done")
            }
            if showsSearch {
                HStack(spacing: VPSpace.tight) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(VPColor.textSecondary)
                        .accessibilityHidden(true)
                    TextField("Number or name", text: $search, prompt: .fieldPrompt("Number or name"))
                        .textFieldStyle(.plain)
                        .autocorrectionDisabled()
                        .accessibilityLabel("Search seasons")
                        .accessibilityIdentifier("\(accessibilityID).search")
                    if !search.isEmpty {
                        Button { search = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .frame(minWidth: VPSpace.minTapTarget, minHeight: VPSpace.minTapTarget)
                                .contentShape(VPPillShape())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear season search")
                        .accessibilityIdentifier("\(accessibilityID).clear")
                        #if os(visionOS)
                        .hoverEffect(.highlight)
                        #endif
                    }
                }
                .padding(.leading, VPSpace.normal)
                .padding(.trailing, search.isEmpty ? VPSpace.normal : 0)
                .frame(minHeight: VPSpace.minTapTarget)
                .background(VPColor.glassTintRaised, in: RoundedRectangle(cornerRadius: VPRadius.control))
            }
        }
    }
}

struct EpisodeSeasonPickerChoices: View {
    let guide: EpisodeSeasonGuide
    let search: String
    let accessibilityID: String
    let onSelect: (Int) -> Void

    var body: some View {
        let seasons = guide.matching(search)
        if seasons.isEmpty {
            Label("No matching seasons", systemImage: "magnifyingglass")
                .font(.headline)
                .foregroundStyle(VPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            LazyVStack(alignment: .leading, spacing: VPSpace.tight) {
                ForEach(seasons, id: \.seasonNumber) { season in
                    Group {
                        if guide.selected?.seasonNumber == season.seasonNumber {
                            EpisodeSeasonMenuLabel(season: season, showsIndicator: false, isCurrent: true, fillsWidth: true)
                                .accessibilityElement(children: .combine)
                                .accessibilityAddTraits(.isSelected)
                        } else {
                            Button { onSelect(season.seasonNumber) } label: {
                                EpisodeSeasonMenuLabel(season: season, showsIndicator: false, fillsWidth: true)
                            }
                            .buttonStyle(.plain)
                            #if os(visionOS)
                            .hoverEffect(.highlight)
                            #endif
                        }
                    }
                    .id(season.seasonNumber)
                    .accessibilityIdentifier("\(accessibilityID).\(season.seasonNumber)")
                }
            }
        }
    }
}

struct EpisodeSeasonMenuLabel: View {
    let season: Season?
    let showsIndicator: Bool
    var isCurrent = false
    var fillsWidth = false

    var body: some View {
        HStack(spacing: VPSpace.tight) {
            if !fillsWidth {
                Image(systemName: "rectangle.stack")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(VPColor.textSecondary)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: VPSpace.micro) {
                Text(season.map { EpisodeSeasonGuide.title(for: $0.seasonNumber) } ?? "Choose Season")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(VPColor.textPrimary)
                if let season {
                    let details = [EpisodeSeasonGuide.alternateName(for: season), EpisodeSeasonGuide.episodeCount(for: season)]
                        .compactMap { $0 }.joined(separator: " · ")
                    if !details.isEmpty {
                        Text(details).font(.caption).foregroundStyle(VPColor.textSecondary)
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            if fillsWidth { Spacer(minLength: 0) }
            if showsIndicator {
                Image(systemName: "chevron.forward")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(VPColor.textSecondary)
                    .accessibilityHidden(true)
            } else if isCurrent {
                Image(systemName: "checkmark")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(VPColor.textPrimary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, VPSpace.normal)
        .padding(.vertical, VPSpace.tight)
        .frame(minHeight: VPSpace.minTapTarget)
        .background(isCurrent ? VPColor.accent.opacity(0.20) : VPColor.glassTintRaised,
                    in: RoundedRectangle(cornerRadius: VPRadius.control))
        .overlay {
            RoundedRectangle(cornerRadius: VPRadius.control)
                .strokeBorder(isCurrent ? VPColor.accent.opacity(0.54) : VPColor.specularDim)
                .allowsHitTesting(false)
        }
        .contentShape(Rectangle())
    }
}
