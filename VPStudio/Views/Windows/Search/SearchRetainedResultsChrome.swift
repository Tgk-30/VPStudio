import SwiftUI

struct SearchContentTypePicker: View {
    let selectedType: MediaType?
    let isBrowsing: Bool
    let onSelect: (MediaType?) -> Void

    private var displayedType: MediaType? { isBrowsing ? (selectedType ?? .movie) : selectedType }
    private let choices: [(title: String, type: MediaType?, id: String)] = [
        ("All", nil, "all"), ("Movies", .movie, "movies"), ("TV Shows", .series, "tv")
    ]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            segments
            wrappedChoices
        }
        .frame(maxWidth: 400)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Content type")
    }

    private var segments: some View {
        HStack(spacing: 0) {
            ForEach(visibleChoices, id: \.id) { option in
                button(option.title, type: option.type, id: option.id)
            }
        }
        .padding(2)
        .background {
            VPPillShape()
                .fill(Color.white.opacity(0.06))
                .overlay {
                    VPPillShape().fill(
                        LinearGradient(colors: [.white.opacity(0.06), .clear], startPoint: .top, endPoint: .bottom)
                    )
                }
                .overlay {
                    VPPillShape().stroke(.white.opacity(0.09), lineWidth: 0.75)
                }
        }
        .shadow(color: .black.opacity(0.16), radius: 6, y: 3)
    }

    private var visibleChoices: [(title: String, type: MediaType?, id: String)] {
        isBrowsing ? choices.filter { $0.type != nil } : choices
    }

    private var wrappedChoices: some View {
        FlowLayout(spacing: VPSpace.tight, wrapsWideItems: true) {
            ForEach(visibleChoices, id: \.id) { option in
                button(option.title, type: option.type, id: option.id, isSegment: false)
            }
        }
    }

    private func select(_ type: MediaType?) {
        if displayedType != type { onSelect(type) }
    }

    private func button(_ title: String, type: MediaType?, id: String, isSegment: Bool = true) -> some View {
        let isSelected = displayedType == type
        return Button { select(type) } label: {
            Text(title)
                .font(.subheadline.weight(.semibold))
                // The enclosing fit check needs the complete label's width.
                .fixedSize(horizontal: isSegment, vertical: !isSegment)
                .foregroundStyle(isSelected ? VPColor.textPrimary : VPColor.textSecondary)
                .padding(.horizontal, VPSpace.normal)
                .frame(minWidth: VPSpace.minTapTarget, maxWidth: isSegment ? .infinity : nil, minHeight: VPSpace.minTapTarget)
                .contentShape(VPPillShape())
                .background {
                    if isSelected {
                        VPNavSelectionBackground(isSelected: true, shape: VPPillShape())
                    } else if !isSegment {
                        VPPillShape().fill(VPColor.neutral.opacity(0.08))
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("search.type.\(id)")
        #if os(visionOS)
        .hoverEffect(.highlight)
        #endif
    }
}

struct SearchActiveFilterChip: View {
    let title: String
    let symbol: String?
    let tint: Color
    var isActionable = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: VPSpace.micro) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(.caption.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(VPColor.textPrimary)
        .padding(.horizontal, VPSpace.tight)
        .padding(.vertical, VPSpace.micro)
        .background(tint, in: RoundedRectangle(cornerRadius: VPRadius.control))
        .frame(minHeight: isActionable ? VPSpace.minTapTarget : nil)
        .contentShape(Rectangle())
    }
}

struct SearchRefinementStrip<Tools: View>: View {
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var showsRefinements = false
    let refinements: [SearchActiveRefinement]
    let onRemove: (SearchActiveRefinement) -> Void
    let onClear: () -> Void
    @ViewBuilder var tools: () -> Tools

    var body: some View {
        Group {
            if refinements.isEmpty {
                tools()
            } else if textSize.isAccessibilitySize {
                compactButton
            } else {
                ViewThatFits(in: .horizontal) {
                    chips.fixedSize(horizontal: true, vertical: false)
                    compactButton
                }
            }
        }
        // Neither narrow windows nor larger text can grow this pinned strip
        // into a second results viewport.
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: refinements.isEmpty) { _, empty in
            if empty { showsRefinements = false }
        }
    }

    private var chips: some View {
        SearchRefinementChips(refinements: refinements, onRemove: onRemove, onClear: onClear, tools: tools)
    }

    private var compactButton: some View {
        Button {
            showsRefinements = true
        } label: {
            Label(refinements.count == 1 ? "1 active filter" : "\(refinements.count) active filters", systemImage: "line.3.horizontal.decrease.circle")
                .font(.subheadline.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, VPSpace.normal)
                .frame(minHeight: VPSpace.minTapTarget)
                .background(.primary.opacity(0.08), in: .rect(cornerRadius: VPRadius.control))
                .contentShape(.rect(cornerRadius: VPRadius.control))
        }
        .buttonStyle(.plain)
        .vpInteractive()
        .accessibilityHint("Show and remove individual filters.")
        .accessibilityIdentifier("search.activeFilters")
        .vpPopover(isPresented: $showsRefinements) {
            ScrollView {
                chips.padding(VPSpace.normal)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(idealWidth: 400, maxWidth: 460, maxHeight: 380)
        }
    }
}

struct SearchRefinementChips<Tools: View>: View {
    let refinements: [SearchActiveRefinement]
    let onRemove: (SearchActiveRefinement) -> Void
    let onClear: () -> Void
    @ViewBuilder var tools: () -> Tools

    var body: some View {
        FlowLayout(spacing: VPSpace.tight, wrapsWideItems: true) {
            ForEach(refinements) { refinement in
                Button {
                    onRemove(refinement)
                } label: {
                    HStack(spacing: VPSpace.tight) {
                        Image(systemName: refinement.symbol)
                            .foregroundStyle(VPColor.textSecondary)
                            .accessibilityHidden(true)
                        Text(refinement.label)
                            .fixedSize(horizontal: false, vertical: true)
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.bold))
                            .accessibilityHidden(true)
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(VPColor.textPrimary)
                    .padding(.horizontal, VPSpace.normal)
                    .padding(.vertical, VPSpace.tight)
                    .frame(minHeight: VPSpace.minTapTarget)
                    .background(.primary.opacity(0.08), in: .rect(cornerRadius: VPRadius.control))
                    .contentShape(.rect(cornerRadius: VPRadius.control))
                }
                .buttonStyle(.plain)
                .vpInteractive()
                .accessibilityLabel(refinement.removalLabel)
                .accessibilityIdentifier("search.removeFilter.\(refinement.id)")
            }
            tools()
            if !refinements.isEmpty {
                SearchClearFiltersButton(onClear: onClear)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Active refinements")
    }
}

extension SearchActiveRefinement {
    var label: String {
        switch self {
        case .genre(let genre): "Genre: \(genre.name)"
        case .sort(let sort): "Sort: \(sort.displayName)"
        case .titleLanguage(let languages): "Titles: \(SearchLanguageOption.summaryName(for: languages))"
        case .originalLanguage(let code):
            "Original: \(DiscoverCollectionFilterDraft.languages.first { $0.code == code }?.title ?? code)"
        case .year(let year): "Year: \(year)"
        case .yearRange(let range): range.displayName
        case .rating(let rating): "Rating \(rating.formatted(.number.precision(.fractionLength(0...1))))+"
        }
    }

    var removalLabel: String {
        switch self {
        case .sort: "Restore default sort order"
        case .titleLanguage: "Restore default title language"
        default: "Remove filter, \(label)"
        }
    }

    var symbol: String {
        switch self {
        case .genre: "square.grid.2x2"
        case .sort: "arrow.up.arrow.down"
        case .titleLanguage: "globe"
        case .originalLanguage: "character.bubble"
        case .year, .yearRange: "calendar"
        case .rating: "star"
        }
    }
}

struct SearchReleaseGenreNotice: View {
    let genre: String
    let feed: String
    let type: MediaType
    let onRemoveGenre: () -> Void

    private var scope: String { type == .series ? "TV shows" : "movies" }

    var body: some View {
        ContentUnavailableView {
            Label("Genre unavailable", systemImage: "line.3.horizontal.decrease.circle")
        } description: {
            Text("This catalog doesn’t offer \(genre) for \(scope) in \(feed). Remove the genre to see more titles.")
                .fixedSize(horizontal: false, vertical: true)
        } actions: {
            Button("Remove Genre Filter", systemImage: "xmark.circle", action: onRemoveGenre)
                .buttonStyle(VPButtonStyle(kind: .primary))
                .accessibilityHint("Keeps your other filters.")
                .accessibilityIdentifier("search.releaseGenre.removeFilter")
        }
        .frame(maxWidth: 680)
        .padding(.horizontal, VPSpace.normal)
    }
}

/// Status changes should not move the title block or resize the results viewport.
struct SearchRetainedResultsHeader: View {
    let title: String
    let subtitle: String?
    let isRefreshing: Bool
    var refreshTitle = SearchLoadingPresentationPolicy.refreshTitle
    var reservesGuideAction = false
    var guideShortcut: SearchViewModel.LateGuideShortcut? = nil
    var openGuide: () -> Void = {}
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.micro) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            if subtitle != nil || guideShortcut != nil {
                ZStack(alignment: .leading) {
                    if let subtitle {
                        // At large text this can wrap beyond one tap target.
                        // Keep its height when a late result replaces it.
                        Text(subtitle)
                            .font(.subheadline)
                            .foregroundStyle(VPColor.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .opacity(guideShortcut == nil ? 1 : 0)
                            .accessibilityHidden(guideShortcut != nil)
                            .allowsHitTesting(false)
                    }
                    if let guideShortcut {
                        Button(action: openGuide) {
                            Label(guideShortcut.label, systemImage: "list.bullet.rectangle")
                                .font(.subheadline.weight(.semibold))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .buttonStyle(VPButtonStyle(kind: .secondary))
                        .accessibilityHint("Opens the episode guide for \(guideShortcut.title).")
                        .accessibilityIdentifier("search.results.openExactGuide")
                    }
                }
                .frame(minHeight: reservesGuideAction ? VPSpace.minTapTarget : nil, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
        .padding(.trailing, 40)
        .overlay(alignment: .trailing) {
            if isRefreshing {
                Group {
                    if VPAppearanceStore.shared.preferences.motion.reducesMotion(system: reduceMotion) {
                        Image(systemName: "arrow.clockwise")
                            .foregroundStyle(VPColor.textSecondary)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                .frame(width: 32, height: 24)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(refreshTitle)
                .accessibilityIdentifier("search.results.refresh")
                .allowsHitTesting(false)
            }
        }
        .padding(.horizontal, VPSpace.roomy)
        .padding(.top, VPSpace.tight)
        .padding(.bottom, VPSpace.snug)
    }
}

/// Retained-result failures reuse the existing viewport inset. Pagination
/// failures still belong by the page footer, not in this notice.
struct SearchRetainedResultsInset: View {
    let error: AppError?
    var coverageIssue: MetadataTitleSearchCoverageIssue? = nil
    var catalogChanged = false
    var spellingSuggestion: String? = nil
    let onRetry: () -> Void
    let onOpenSettings: () -> Void
    var onSearchSuggestion: ((String) -> Void)? = nil
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VPBottomViewportScrim(height: SearchResultsPresentationPolicy.bottomViewportInset)
            // At large accessibility sizes the notice can grow upward
            // without clipping the Retry button or moving the scroll anchor.
            .overlay(alignment: dynamicTypeSize.isAccessibilitySize ? .bottom : .top) {
                notice
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 24)
                    .padding(dynamicTypeSize.isAccessibilitySize ? .bottom : .top, 8)
            }
    }

    @ViewBuilder private var notice: some View {
        if let error, catalogChanged, dynamicTypeSize.isAccessibilitySize {
            compactCatalogNotice(error)
        } else if let error {
            retryNotice(error)
        } else if let coverageIssue {
            retryNotice(coverageIssue.error, coverageMessage: coverageIssue.message)
        } else if let spellingSuggestion, let onSearchSuggestion {
            SearchSpellingSuggestionButton(suggestion: spellingSuggestion) {
                onSearchSuggestion(spellingSuggestion)
            }
        }
    }

    private func compactCatalogNotice(_ error: AppError) -> some View {
        // Keep the large-text recovery inside the existing bottom inset
        // instead of covering titles with a multiline error panel.
        let needsSettings = error.requiresMetadataSetupAction
        return VStack(alignment: .leading, spacing: 4) {
            Text("Previous results")
                .font(.caption.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
            recoveryButton(needsSettings: needsSettings)
                .accessibilityHint(error.errorDescription ?? "Refresh to search the new catalog.")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: VPRadius.card))
        .accessibilityIdentifier("search.results.retainedError")
    }

    private func retryNotice(_ error: AppError, coverageMessage: String? = nil) -> some View {
        let isPartial = coverageMessage != nil
        let needsSettings = error.requiresMetadataSetupAction || (isPartial && error == .network(.unauthorized))
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                message(error, coverageMessage: coverageMessage)
                    .fixedSize(horizontal: true, vertical: false)
                recoveryButton(needsSettings: needsSettings)
            }
            VStack(alignment: .leading, spacing: 8) {
                message(error, coverageMessage: coverageMessage)
                recoveryButton(needsSettings: needsSettings)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: VPRadius.card))
        .accessibilityIdentifier(isPartial ? "search.results.partial" : "search.results.retainedError")
    }

    private func message(_ error: AppError, coverageMessage: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(catalogChanged ? "Catalog changed"
                : (coverageMessage == nil ? "Couldn’t refresh results" : "Some results may be missing"))
                .font(.subheadline.weight(.semibold))
            Text(coverageMessage ?? error.errorDescription ?? "The search service didn’t respond.")
                .font(.caption)
                .foregroundStyle(VPColor.textSecondary)
                .lineLimit(coverageMessage == nil && !catalogChanged ? 2 : nil)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func recoveryButton(needsSettings: Bool) -> some View {
        return Button(needsSettings ? "Open Settings" : (catalogChanged ? "Refresh Results" : "Retry Search"),
            action: needsSettings ? onOpenSettings : onRetry)
            .buttonStyle(.bordered)
            .accessibilityIdentifier(needsSettings ? "search.results.configureRefresh" : "search.results.retryRefresh")
    }
}

struct SearchSpellingSuggestionButton: View {
    let suggestion: String
    let onSearch: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Button(action: onSearch) {
            if dynamicTypeSize.isAccessibilitySize {
                let intent = TitleSearchQueryPolicy.intent(for: suggestion)
                let qualifiers = [intent.year.map(String.init), intent.guideLabel]
                    .compactMap { $0 }.joined(separator: " · ")
                VStack(alignment: .leading, spacing: VPSpace.micro) {
                    // Keep the corrected end of a long title, the release
                    // year and the requested season or episode separate and readable.
                    Text(intent.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(qualifiers.isEmpty ? "Try corrected spelling" : "Try · \(qualifiers)")
                        .font(.caption)
                        .foregroundStyle(VPColor.textSecondary)
                        .lineLimit(intent.requestedSeason == nil ? 1 : 2)
                }
            } else {
                Label {
                    Text("Try “\(suggestion)”")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .multilineTextAlignment(.leading)
                } icon: {
                    Image(systemName: "magnifyingglass")
                }
            }
        }
        .buttonStyle(VPButtonStyle(kind: .secondary))
        .frame(maxWidth: 620)
        .accessibilityLabel("Search for \(suggestion)")
        .accessibilityHint("Searches for this title and keeps your filters.")
        .accessibilityIdentifier("search.results.trySpelling")
    }
}
