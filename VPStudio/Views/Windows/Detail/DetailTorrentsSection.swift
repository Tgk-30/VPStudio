import SwiftUI

private struct VersionScrollTarget: PreferenceKey {
    static let defaultValue: TorrentResult.ID? = nil
    static func reduce(value: inout TorrentResult.ID?, nextValue: () -> TorrentResult.ID?) {
        value = nextValue() ?? value
    }
}

struct DetailSourcesPanel<Content: View>: View {
    let title: String
    var episodeTitle: String? = nil
    var versions: TorrentSearchState?
    let isSearching: Bool
    let isPlayerOpening: Bool
    var canRefresh = true
    var openingAction: SourceRowPolicy.PlayAction? = nil
    var onCancelOpening: (() -> Void)? = nil
    let onRefresh: () -> Void
    let onClose: () -> Void
    @ViewBuilder let content: () -> Content
    @State private var position = ScrollPosition(idType: TorrentResult.ID.self)
    @State private var pastHeading = false
    @State private var browsing = false
    @State private var isVisible = false

    private func showFilters() {
        browsing = false
        versions?.takeVersionScrollControl()
        versions?.rememberVersionRow(nil)
        position.scrollTo(edge: .top)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: VPSpace.normal) {
                    Text(episodeTitle.map { "\(title) · \($0)" } ?? title)
                        .font(episodeTitle == nil ? VPFont.title2 : VPFont.bodyEmphasis)
                        .foregroundStyle(VPColor.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    content()
                }
                .frame(maxWidth: 760, alignment: .leading)
                .padding(VPSpace.roomy)
                .frame(maxWidth: .infinity)
            }
            .scrollPosition($position, anchor: .top)
            .onAppear { isVisible = true }
            .onDisappear {
                isVisible = false
                browsing = false
            }
            .onScrollGeometryChange(for: Bool.self) {
                $0.contentOffset.y + $0.contentInsets.top > 180
            } action: { _, away in
                pastHeading = away
                if !away && browsing { versions?.rememberVersionRow(nil) }
            }
            .onScrollPhaseChange { _, phase in
                guard isVisible else { return }
                if phase == .interacting || phase == .decelerating {
                    browsing = true
                    versions?.takeVersionScrollControl()
                } else if phase == .idle {
                    if browsing && !pastHeading { versions?.rememberVersionRow(nil) }
                    browsing = false
                }
            }
            .onScrollTargetVisibilityChange(idType: TorrentResult.ID.self, threshold: 0.3) { visible in
                guard isVisible, browsing, pastHeading, let versions, !visible.isEmpty else { return }
                let ids = Set(visible)
                if let leading = versions.detailPickerRows.first(where: { ids.contains($0.id) }) {
                    versions.rememberVersionRow(leading.id)
                }
            }
            .onPreferenceChange(VersionScrollTarget.self) { target in
                guard let target, let versions, !browsing, !isPlayerOpening,
                      versions.versionScrollRequest == target.hashValue else { return }
                versions.finishVersionScroll()
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) { position.scrollTo(id: target, anchor: .top) }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let onCancelOpening {
                    DetailSourceOpeningBar(action: openingAction, onCancel: onCancelOpening)
                }
            }
            .navigationTitle("Sources")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done", action: onClose)
                        .buttonStyle(VPBarButtonStyle(isText: true))
                        .accessibilityIdentifier("detail.sources.done")
                        .accessibilityHint(isPlayerOpening ? "Stops opening playback and returns to the title." : "Returns to the title.")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Search Again") {
                        showFilters()
                        onRefresh()
                    }
                    .buttonStyle(VPBarButtonStyle(isText: true))
                    .disabled(isSearching || isPlayerOpening || !canRefresh)
                    .accessibilityIdentifier("detail.sources.refresh")
                }
                if pastHeading, versions != nil {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Back to Filters", systemImage: "line.3.horizontal.decrease", action: showFilters)
                            .buttonStyle(VPBarButtonStyle())
                            .disabled(isPlayerOpening)
                            .accessibilityIdentifier("detail.sources.back-to-filters")
                            .accessibilityHint("Returns to the top without clearing filters or searching again.")
                    }
                }
            }
        }
        .frame(minWidth: 700, idealWidth: 760, minHeight: 600, idealHeight: 660)
        .presentationSizing(.fitted)
        .interactiveDismissDisabled(isPlayerOpening)
    }
}

struct DetailSourceOpeningBar: View {
    let action: SourceRowPolicy.PlayAction?
    let onCancel: () -> Void

    var body: some View {
        FlowLayout(spacing: VPSpace.normal, wrapsWideItems: true) {
            InlineLoadingStatusView(title: action?.progressTitle ?? "Opening playback…")
            Button("Cancel Opening", systemImage: "xmark", action: onCancel)
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .accessibilityIdentifier("detail.sources.cancel-opening")
                .accessibilityHint("Stops opening playback and keeps your source choices.")
            if action == .waitAndPlay {
                Text("A transfer already sent to your provider may continue.")
                    .font(VPFont.caption)
                    .foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(VPSpace.normal)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial)
        .overlay(alignment: .top) {
            Divider().accessibilityHidden(true).allowsHitTesting(false)
        }
    }
}

struct DetailSavedResumeRecoveryCard: View {
    let failure: SavedResumeSourceFailure
    let position: TimeInterval
    let isOpening: Bool
    var settings: SettingsManager?
    let onRetry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            VStack(alignment: .leading, spacing: VPSpace.micro) {
                Text(failure.title)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Label("Position saved at \(position.formattedDuration)", systemImage: "clock")
                    .font(.subheadline.weight(.semibold))
                Text("Retry the saved version, or choose another below. A different version may start from the beginning.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            FlowLayout(spacing: VPSpace.tight) {
                Button("Retry Resume", systemImage: "arrow.clockwise", action: onRetry)
                    .buttonStyle(VPButtonStyle(kind: .primary))
                    .accessibilityIdentifier("detail.sources.retry-resume")
                #if os(visionOS)
                if failure.offersEngineSettings, let settings {
                    NavigationLink {
                        PlayerPlaybackEngineInlineSettings(settings: settings, context: .savedResume)
                    } label: {
                        Label("Playback Engine", systemImage: "gearshape")
                    }
                    .buttonStyle(VPButtonStyle(kind: .secondary))
                }
                #endif
            }
            .disabled(isOpening)
        }
        .padding(VPSpace.normal)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(.rest)
    }
}

struct DetailSourceShelfPlan {
    let lead: TorrentResult?
    let otherRows: ArraySlice<TorrentResult>

    init(rows: [TorrentResult], allowsLead: Bool, isRestricted: (TorrentResult) -> Bool) {
        // Use the existing visible order. A higher-ranked result that is
        // confirmed later must not replace an already visible Play action.
        if allowsLead, let first = rows.first, first.isInstantPlaybackCandidate,
           SourceRowPolicy.primaryPlayAction(for: first) == .play, !isRestricted(first) {
            lead = first
            otherRows = rows.dropFirst()
        } else {
            lead = nil
            otherRows = rows[...]
        }
    }
}

struct DetailTorrentsSection: View {
    let viewModel: DetailViewModel
    let mediaType: MediaType
    let streamResultsAnchor: String
    @Binding var isPlayerOpening: Bool
    @Binding var playerOpeningError: String?
    /// Which row triggered play. Unscoped progress/errors belong to the section, not every row.
    var openingTorrentID: TorrentResult.ID?
    var openingTorrentAction: SourceRowPolicy.PlayAction?
    var sourceScrollRequest = 0
    var isSourceRecovery = false
    var showsUnscopedErrorWhenEmpty = false
    var showsSectionHeading = true
    var showsSelectedEpisode = true
    var usesSourcePanelNavigation = false
    var playbackContext: SourcePickerPlaybackContext = .title
    let onPlayTorrent: (TorrentResult, SourceRowPolicy.PlayAction) -> Void

    @State private var playbackRoute = SourcePickerRoutePreference()
    @State private var routeReadRevision: UInt64 = 0
    @State private var showsPlaybackEngineSettings = false
    @State private var showsReleaseFinder = false
    @State private var versionVisit = UUID()

    private struct RouteReadKey: Hashable {
        let settings: ObjectIdentifier
        let context: SourcePickerPlaybackContext
        let revision: UInt64
    }

    private struct PickerRoute: Equatable {
        let context: SourcePickerPlaybackContext
        let value: ReadyPlaybackModePolicy?
    }

    var body: some View {
        let settings = viewModel.sourcePlaybackSettings
        let context = resolvedPlaybackContext
        let checkingPlaybackOptions = isCheckingPlaybackOptions(context)
        VStack(alignment: .leading, spacing: 12) {
            let isSearching = viewModel.isLoading(.torrentSearch)
            let limitsFailure = viewModel.sourceLimitsFailure
            let searchFailure = isSearching || limitsFailure != nil ? nil : viewModel.sourceSearchFailure
            let hasReadySources = limitsFailure == nil && !checkingPlaybackOptions && viewModel.torrentSearch.pickerSummary.instant > 0
            let (readiness, unconfirmedCount) = viewModel.sourcePickerAvailability
            let instantLimit = viewModel.torrentSearch.sourceFilterOptions.instantStreamsOnly
            let canIncludeOthers = viewModel.torrentSearch.hasOtherVersions
            let showingOthers = viewModel.torrentSearch.includesOtherVersions
            let explainingChecks = viewModel.torrentSearch.showingFailedChecks
            let limitsBelowResults = instantLimit && viewModel.torrentSearch.pickerSummary.total == 0
            let offersScopeChoice = viewModel.torrentSearch.offersVersionScopeChoice
            let readyOnly = !offersScopeChoice || (canIncludeOthers && !showingOthers) || viewModel.torrentSearch.pickerFilters.instantOnly
            let releaseFinderIsOpen = showsReleaseFinder || !viewModel.torrentSearch.releaseSearchText.isEmpty
            let isFindingRelease = viewModel.torrentSearch.isFindingRelease
            let versions = viewModel.torrentSearch.detailPickerRows
            let shelf = DetailSourceShelfPlan(rows: versions,
                allowsLead: readyOnly && hasReadySources && canOfferReadyLead(context),
                isRestricted: { playbackRestriction(for: $0) != nil })
            let cacheRecovery = checkingPlaybackOptions ? nil : SourceCacheRecoveryPresentation(
                unconfirmedCount: unconfirmedCount, isSearching: isSearching,
                hasSearchFailure: searchFailure != nil || limitsFailure != nil, isChecking: viewModel.isCheckingSourceAvailability)
            if showsSectionHeading {
                DetailSourcePickerHeading(isSearching: isSearching, hasReadySources: hasReadySources)
            }

            ThreeDVersionToggle(isOn: viewModel.watchesIn3D, count: viewModel.threeDVersionCount,
                                isSearching: isSearching) { viewModel.setWatchesIn3D($0) }
                .disabled(isPlayerOpening)

            if showsSelectedEpisode, mediaType == .series, let selectedEpisode = viewModel.selectedEpisode {
                Label("Selected episode: \(selectedEpisode.displayTitle)", systemImage: "rectangle.stack")
                    .font(VPFont.label)
                    .foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !showsSectionHeading, isSearching, !hasReadySources {
                InlineLoadingStatusView(title: "Looking for versions…")
            }

            if offersScopeChoice && (canIncludeOthers || viewModel.torrentSearch.pickerSummary.total > 0 || isSearching) {
                SourcePickerScopeControl(readyOnly: readyOnly, instantLimit: instantLimit, allowsOtherVersions: canIncludeOthers,
                    selectScope: chooseScope)
                    .disabled(isPlayerOpening)
                if explainingChecks, let cacheRecovery {
                    SourceCacheCheckNotice(presentation: cacheRecovery, showingUnchecked: true,
                        onRetry: viewModel.retrySourceAvailability)
                        .disabled(isPlayerOpening)
                } else if showingOthers {
                    Text("Showing all versions for this search only. Your other limits still apply.")
                        .font(VPFont.caption)
                        .foregroundStyle(VPColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if !versions.contains(where: { $0.id == openingTorrentID }) {
                if isPlayerOpening {
                    InlineLoadingStatusView(title: openingTorrentAction?.progressTitle ?? "Opening stream…")
                } else if let playerOpeningError, searchFailure == nil,
                          showsUnscopedErrorWhenEmpty || viewModel.torrentSearch.pickerSummary.total > 0 {
                    Label(playerOpeningError, systemImage: "exclamationmark.circle")
                        .font(VPFont.caption)
                        .foregroundStyle(VPColor.warning)
                }
            }

            if let limitsFailure {
                SourcePickerLimitsRecoveryCard(failure: limitsFailure, isDisabled: isSearching || isPlayerOpening) { action in
                    await viewModel.recoverSourceLimits(limitsFailure, action: action)
                }
            } else if let searchFailure {
                DetailSourceSearchFailureCard(error: searchFailure, isRetryDisabled: isPlayerOpening) {
                    playerOpeningError = nil
                    Task { await viewModel.searchTorrents() }
                }
            }

            if !releaseFinderIsOpen, let lead = shelf.lead {
                sourceRow(lead, style: .leadingReady, context: context)
            }

            if !limitsBelowResults { sourceLimitsSummary }

            if viewModel.torrentSearch.pickerSummary.total > 0 ||
                (instantLimit && viewModel.torrentSearch.hasRetainedResults && viewModel.torrentSearch.pickerFilters.hasFormatFilters) {
                #if os(visionOS)
                if !context.retainsAVPlayer {
                    if playbackRoute.readFailed {
                        Button("Retry Playback Engine Check", systemImage: "arrow.clockwise", action: reloadPlaybackRoute)
                            .buttonStyle(VPButtonStyle(kind: .tertiary))
                            .accessibilityHint("The current engine couldn't be checked.")
                    } else if let mode = routeForPicker(context).value?.mode {
                        Text("Built-in player: \(mode.title)")
                            .font(VPFont.caption)
                            .foregroundStyle(VPColor.textSecondary)
                    }
                }
                #endif
                if checkingPlaybackOptions {
                    InlineLoadingStatusView(title: "Checking playback options…")
                } else if !explainingChecks || viewModel.torrentSearch.pickerSummary.total > 1 ||
                            viewModel.torrentSearch.pickerFilters.hasPickerRefinements || isFindingRelease {
                    SourcePickerControls(
                        summary: viewModel.torrentSearch.pickerSummary,
                        matchingCount: viewModel.torrentSearch.matchingResultCount,
                        readiness: readiness,
                        isFindingRelease: isFindingRelease,
                        filters: Binding(
                            get: { viewModel.torrentSearch.pickerFilters },
                            set: { viewModel.torrentSearch.setPickerFilters($0) }
                        )
                    )
                    .disabled(isPlayerOpening)
                }
            }

            if !checkingPlaybackOptions && (viewModel.torrentSearch.pickerSummary.total > 1 || releaseFinderIsOpen) {
                SourceReleaseFinder(isOpen: releaseFinderIsOpen, text: Binding(
                    get: { viewModel.torrentSearch.releaseSearchText },
                    set: { viewModel.torrentSearch.setReleaseSearchText($0) }
                ), onOpen: { showsReleaseFinder = true }, onClose: {
                    viewModel.torrentSearch.setReleaseSearchText("")
                    showsReleaseFinder = false
                })
                .disabled(isPlayerOpening)
            }

            if releaseFinderIsOpen, let lead = shelf.lead {
                sourceRow(lead, style: .leadingReady, context: context)
            }

            let explainsEmptyList = instantLimit && readiness == .unconfirmed && cacheRecovery != nil
            if !checkingPlaybackOptions && versions.isEmpty && !isSearching && searchFailure == nil && limitsFailure == nil && !explainsEmptyList {
                if viewModel.requiresFreshEpisodeSearch, let selectedEpisode = viewModel.selectedEpisode {
                    ContentUnavailableView(
                        "Episode Changed",
                        systemImage: "arrow.triangle.2.circlepath",
                        description: Text("Selected \(selectedEpisode.displayTitle). Run a new search for this episode.")
                    )
                } else if instantLimit && readiness == .checking {
                    InlineLoadingStatusView(title: "Checking for instant streams…")
                } else if viewModel.torrentSearch.pickerSummary.total > 0,
                          viewModel.torrentSearch.matchingResultCount == 0 {
                    if readiness != .unconfirmed || !viewModel.torrentSearch.pickerFilters.instantOnly {
                        SourcePickerNoMatches(filters: viewModel.torrentSearch.pickerFilters, readiness: readiness,
                            blockedByPlayer: viewModel.torrentSearch.matchingBlockedReadyCount > 0,
                            isFindingRelease: isFindingRelease,
                            onShowAll: offersScopeChoice ? { chooseScope(false) } : nil,
                            onOpenPlaybackEngine: playbackEngineAction(for: context))
                            .disabled(isPlayerOpening)
                    }
                } else if instantLimit && viewModel.torrentSearch.didSearch && viewModel.torrentSearch.filteredResultCount > 0 {
                    InstantStreamLimitsMessage(canIncludeOthers: canIncludeOthers)
                } else if viewModel.torrentSearch.didSearch, viewModel.torrentSearch.filteredResultCount > 0 {
                    ContentUnavailableView(
                        "No Versions Match Filters",
                        systemImage: "line.3.horizontal.decrease.circle",
                        description: Text("Versions were found but hidden by your source limits. Adjust Playback Settings above, then return to use these results without searching again.")
                    )
                } else if viewModel.torrentSearch.didSearch {
                    ContentUnavailableView(
                        "No Versions Found",
                        systemImage: "magnifyingglass",
                        description: Text(isSourceRecovery || mediaType == .movie
                            ? "Search again to check for more releases."
                            : "Try a different episode, season, or search again.")
                    )
                } else if mediaType == .series, viewModel.selectedEpisode == nil {
                    ContentUnavailableView(
                        "Select an Episode",
                        systemImage: "rectangle.stack.badge.play",
                        description: Text("Choose an episode, then use Play or Sources.")
                    )
                } else {
                    ContentUnavailableView(
                        "Sources Not Searched",
                        systemImage: "magnifyingglass",
                        description: Text(isSourceRecovery ? "Use Search Again to check available versions." :
                            "Use Play for an instant stream, or Sources to see your choices.")
                    )
                }
            } else if !checkingPlaybackOptions && !versions.isEmpty {
                if shelf.lead != nil, !shelf.otherRows.isEmpty {
                    Text("Other versions")
                        .font(VPFont.sectionHeader)
                        .foregroundStyle(VPColor.textPrimary)
                        .accessibilityAddTraits(.isHeader)
                }
                LazyVStack(spacing: 8) {
                    ForEach(shelf.otherRows) { torrent in
                        sourceRow(torrent, style: .standard, context: context)
                    }
                }
                .scrollTargetLayout(isEnabled: usesSourcePanelNavigation)
                .preference(key: VersionScrollTarget.self, value: usesSourcePanelNavigation
                    && limitsFailure == nil && searchFailure == nil && playerOpeningError == nil
                    ? viewModel.torrentSearch.versionScrollTarget(in: shelf.otherRows) : nil)

                if viewModel.canLoadMoreTorrents, versions.count == viewModel.torrentSearch.results.count {
                    let shownCount = viewModel.torrentSearch.results.count
                    let totalCount = shownCount + viewModel.remainingTorrentCount
                    let preview = viewModel.torrentSearch.pickerSummary.hasMorePreviewMatches

                    HStack(spacing: 12) {
                        if !preview {
                            Text("Showing \(shownCount) of \(totalCount) versions")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        Button {
                            viewModel.loadMoreTorrentResults()
                        } label: {
                            if preview {
                                Label("Show More", systemImage: "plus.circle")
                            } else {
                                Label("Load \(viewModel.nextTorrentBatchCount) More", systemImage: "plus.circle")
                            }
                        }
                        .buttonStyle(VPButtonStyle(kind: .secondary))
                        .disabled(isPlayerOpening)
                        .accessibilityHint("Shows more versions for the current search.")
                    }
                }
            }

            // Finishing discovery must not remove a row above a Play target.
            if !showsSectionHeading, isSearching, hasReadySources {
                InlineLoadingStatusView(title: "Looking for more versions…")
            }

            if let cacheRecovery, !explainingChecks {
                SourceCacheCheckNotice(presentation: cacheRecovery, onRetry: viewModel.retrySourceAvailability,
                    onShowOtherSources: !instantLimit && readyOnly && shelf.lead == nil && shelf.otherRows.isEmpty
                        ? { chooseScope(false) } : nil)
                    .disabled(isPlayerOpening)
            }
            if limitsBelowResults && !canIncludeOthers { sourceLimitsSummary }

            // While a version is opening its row owns the outcome. The model
            // publishes a failed lookup before the row replaces it with a plain
            // sentence; shown here in that gap it quotes the provider's request.
            if !isPlayerOpening, let error = viewModel.error, searchFailure == nil, !alreadyShowsOpeningError(error) {
                AppErrorInlineView(error: error)
            }

            if viewModel.isLoading(.downloadQueue) || (viewModel.isLoading(.streamResolution) && !isPlayerOpening) {
                InlineLoadingStatusView(
                    title: viewModel.loadingPhase == .downloadQueue ? "Queueing download..." : "Resolving stream..."
                )
            }
        }
        #if os(visionOS)
        .task(id: RouteReadKey(settings: ObjectIdentifier(settings), context: context, revision: routeReadRevision)) {
            await playbackRoute.refresh(context: context) { key in
                try await settings.getString(key: key)
            }
        }
        .onChange(of: routeForPicker(context), initial: true) { _, route in
            viewModel.torrentSearch.setPickerPlaybackRoute(route.value, context: route.context)
        }
        .onReceive(NotificationCenter.default.publisher(for: .sourcePickerRouteDidChange)) { notification in
            guard !context.retainsAVPlayer, (notification.object as? SettingsManager) === settings else { return }
            reloadPlaybackRoute()
        }
        .modifier(DetailSourceEngineSettingsPresentation(settings: settings,
            isPresented: $showsPlaybackEngineSettings, inSourcePanel: usesSourcePanelNavigation))
        #endif
        .onAppear { viewModel.torrentSearch.beginPickerPresentation() }
        .onDisappear { viewModel.torrentSearch.endVersionVisit(owner: versionVisit) }
        .onChange(of: viewModel.primaryPlaybackIdentity) { _, _ in showsReleaseFinder = false }
        .onChange(of: viewModel.canReviewFailedAvailability && !isPlayerOpening, initial: true) { _, canReview in
            guard canReview else { return }
            viewModel.torrentSearch.beginPickerPresentation()
            viewModel.reviewFailedAvailability(owner: versionVisit)
        }
        .task(id: sourceScrollRequest) { await viewModel.refreshSourceFilters() }
        .id(streamResultsAnchor)
    }

    private func chooseScope(_ readyOnly: Bool) {
        guard !isPlayerOpening else { return }
        viewModel.torrentSearch.chooseVersionScope(readyOnly: readyOnly, owner: versionVisit)
    }

    @ViewBuilder private var sourceLimitsSummary: some View {
        let search = viewModel.torrentSearch
        if search.didSearch, search.filteredResultCount > 0 {
            Text("\(search.filteredResultCount) hidden by filters: \(search.activeFilterDescriptions.joined(separator: " • "))")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            NavigationLink("Edit Source Limits") { PlayerSettingsView(sourceLimitsOnly: true) }
                .buttonStyle(.bordered)
        }
    }

    private func alreadyShowsOpeningError(_ error: AppError) -> Bool {
        guard let openingTorrentID, !isPlayerOpening, let playerOpeningError,
              playerOpeningError == error.errorDescription || playerOpeningError == error.localizedDescription else { return false }
        let search = viewModel.torrentSearch
        if let row = search.detailPickerRows.first(where: { $0.id == openingTorrentID }) {
            return playbackRestriction(for: row) == nil && !isCheckingPlaybackOptions(resolvedPlaybackContext)
        }
        return showsUnscopedErrorWhenEmpty || search.pickerSummary.total > 0
    }

    func alternative(for torrent: TorrentResult, context: SourcePickerPlaybackContext) -> TorrentResultRow.Alternative? {
        guard !isPlayerOpening, playerOpeningError != nil, openingTorrentID == torrent.id,
              openingTorrentAction?.intent == .readyOnly,
              let choice = viewModel.readyAlternative(after: torrent.id, context: context) else { return nil }
        return .init(version: choice.version) {
            guard !isPlayerOpening, playerOpeningError != nil, context == resolvedPlaybackContext,
                  !isCheckingPlaybackOptions(context), let row = choice.current(),
                  playbackRestriction(for: row) == nil else { return }
            onPlayTorrent(row, .play)
        }
    }

    private func sourceRow(_ torrent: TorrentResult, style: TorrentResultRow.Style,
                           context: SourcePickerPlaybackContext) -> some View {
        let download = viewModel.downloadIntent(for: torrent)
        func canSelect() -> Bool {
            let search = viewModel.torrentSearch
            return viewModel.sourceLimitsFailure == nil && (!search.sourceFilterOptions.instantStreamsOnly
                || torrent.isInstantPlaybackCandidate || search.manualChoice(for: torrent) != nil)
        }
        return TorrentResultRow(
            torrent: torrent, isPlayerOpening: $isPlayerOpening, playerOpeningError: $playerOpeningError,
            isActivePlay: openingTorrentID == torrent.id,
            openingAction: openingTorrentID == torrent.id ? openingTorrentAction : nil,
            playbackRestriction: playbackRestriction(for: torrent),
            onPlay: { action in
                guard canSelect(), playbackRestriction(for: torrent) == nil else { return }
                onPlayTorrent(torrent, action)
            },
            onDownload: download.map { intent in
                {
                    guard canSelect() else { return }
                    Task { await viewModel.queueDownload(intent) }
                }
            },
            downloadState: viewModel.downloadState(for: torrent),
            downloadRetryRefusal: viewModel.downloadRetryRefusal(for: torrent),
            onOpenPlaybackEngine: playbackEngineAction(for: context), style: style,
            versionList: usesSourcePanelNavigation ? viewModel.torrentSearch : nil,
            alternative: alternative(for: torrent, context: context),
            offersRetry: !viewModel.hasNoFileForSelectedEpisode(torrent),
            allowsWaitRecovery: !viewModel.torrentSearch.sourceFilterOptions.instantStreamsOnly
                && !viewModel.hasNoFileForSelectedEpisode(torrent)
                && !viewModel.torrentSearch.pickerFilters.instantOnly
        )
        .disabled(viewModel.sourceLimitsFailure != nil)
    }

    #if os(visionOS)
    private struct DetailSourceEngineSettingsPresentation: ViewModifier {
        let settings: SettingsManager
        @Binding var isPresented: Bool
        let inSourcePanel: Bool

        func body(content: Content) -> some View {
            if inSourcePanel {
                content.navigationDestination(isPresented: $isPresented) {
                    PlayerPlaybackEngineInlineSettings(settings: settings, context: .sources)
                        .navigationBarBackButtonHidden()
                }
            } else {
                content.sheet(isPresented: $isPresented) {
                    NavigationStack {
                        PlayerPlaybackEngineInlineSettings(settings: settings, context: .sources)
                    }
                    .frame(minWidth: 420, idealWidth: 580, minHeight: 420, idealHeight: 620)
                    .presentationSizing(.fitted)
                }
            }
        }
    }
    #endif

    private func reloadPlaybackRoute() {
        playbackRoute.invalidate()
        routeReadRevision &+= 1
    }

    private func playbackEngineAction(for context: SourcePickerPlaybackContext) -> (() -> Void)? {
        #if os(visionOS)
        guard context.canOpenPlaybackSettings else { return nil }
        return {
            guard !isPlayerOpening, resolvedPlaybackContext == context else { return }
            showsPlaybackEngineSettings = true
        }
        #else
        return nil
        #endif
    }

    private var resolvedPlaybackContext: SourcePickerPlaybackContext {
        playbackContext == .title && viewModel.primaryPlaybackResumeTime != nil ? .recovery : playbackContext
    }

    private func routeForPicker(_ context: SourcePickerPlaybackContext) -> PickerRoute {
        if let retained = context.retainedReadyRoute {
            return PickerRoute(context: context, value: retained)
        }
        return PickerRoute(context: context, value: playbackRoute.context == context ? playbackRoute.route : nil)
    }

    private func isCheckingPlaybackOptions(_ context: SourcePickerPlaybackContext) -> Bool {
        #if os(visionOS)
        let route = routeForPicker(context)
        let failed = playbackRoute.context == context && playbackRoute.readFailed
        // Avoid flashing old counts (and briefly offering a mismatched Play)
        // while a new saved mode is being read or applied to the picker.
        let hasSources = viewModel.torrentSearch.pickerSummary.total > 0
        return hasSources && ((route.value == nil && !failed)
            || !viewModel.torrentSearch.hasPickerPlaybackRoute(route.value, context: context))
        #else
        return false
        #endif
    }

    private func canOfferReadyLead(_ context: SourcePickerPlaybackContext) -> Bool {
        #if os(visionOS)
        routeForPicker(context).value != nil
        #else
        true
        #endif
    }

    private func playbackRestriction(for torrent: TorrentResult) -> SourceRowPolicy.PlaybackRestriction? {
        #if os(visionOS)
        let route = routeForPicker(resolvedPlaybackContext)
        return viewModel.torrentSearch.playbackRestriction(for: torrent, route: route.value, context: route.context)
        #else
        nil
        #endif
    }
}

struct SourceCacheCheckNotice: View {
    let presentation: SourceCacheRecoveryPresentation
    var showsDebridSettings = true
    var showingUnchecked = false
    let onRetry: () -> Void
    var onShowOtherSources: (() -> Void)? = nil

    var body: some View {
        VPCard {
            VStack(alignment: .leading, spacing: VPSpace.snug) {
                Label("Couldn’t confirm availability", systemImage: "questionmark.circle")
                    .font(VPFont.rowTitle)
                    .foregroundStyle(VPColor.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Text(showingUnchecked
                    ? "Showing unchecked versions for this search only. Retrying won’t start a download."
                    : presentation.unconfirmedCount == 1
                    ? "One matching release couldn’t be checked. Retry without restarting the search or downloading."
                    : "\(presentation.unconfirmedCount) matching releases couldn’t be checked. Retry without restarting the search or downloading.")
                    .font(VPFont.body)
                    .foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                FlowLayout(spacing: VPSpace.tight, wrapsWideItems: true) {
                    Button(action: onRetry) {
                        retryLabel
                    }
                        .buttonStyle(VPButtonStyle(kind: .secondary))
                    .disabled(presentation.isChecking)
                        .accessibilityIdentifier("source.cache-check.retry")
                        .accessibilityHint("Checks the existing versions without searching again or starting a transfer.")
                    if let onShowOtherSources {
                        Button("Show All Versions", systemImage: "line.3.horizontal.decrease", action: onShowOtherSources)
                            .buttonStyle(VPButtonStyle(kind: .tertiary))
                            .accessibilityIdentifier("source.cache-check.show-other")
                            .accessibilityHint("Shows other versions while keeping your format filters.")
                    }
                    if showsDebridSettings {
                        NavigationLink {
                            DebridSettingsView()
                        } label: {
                            Label("Debrid Settings", systemImage: "gearshape")
                        }
                        .buttonStyle(VPButtonStyle(kind: .tertiary))
                        .accessibilityIdentifier("source.cache-check.settings")
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var retryLabel: some View {
        ZStack(alignment: .leading) {
            Label("Retry Availability", systemImage: "arrow.clockwise")
                .fixedSize(horizontal: false, vertical: true)
                .opacity(presentation.isChecking ? 0 : 1)
                .accessibilityHidden(presentation.isChecking)
            if presentation.isChecking { Label("Checking…", systemImage: "arrow.clockwise") }
        }
    }
}

struct InstantStreamLimitsMessage: View {
    var canIncludeOthers = false

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            Label("No instant streams match", systemImage: "bolt.slash")
                .font(VPFont.rowTitle)
                .accessibilityAddTraits(.isHeader)
            Text(canIncludeOthers
                ? "Choose All Versions to see other copies for this search without changing your settings."
                : "Check your source limits below or try another search.")
                .font(VPFont.body)
                .foregroundStyle(VPColor.textSecondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

struct SourcePickerScopeControl: View {
    let readyOnly: Bool
    var instantLimit = false
    var allowsOtherVersions = false
    let selectScope: (Bool) -> Void

    var body: some View {
        FlowLayout(spacing: VPSpace.tight) {
            scope("Ready to Play", systemImage: "bolt.fill", isReady: true)
            scope("All Versions", systemImage: "list.bullet", isReady: false)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Version availability")
    }

    private func scope(_ title: String, systemImage: String, isReady: Bool) -> some View {
        let selected = readyOnly == isReady
        return Button { selectScope(isReady) } label: {
            Label(title, systemImage: selected ? "checkmark.circle.fill" : systemImage)
                .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(VPButtonStyle(kind: selected ? .secondary : .tertiary))
        .overlay {
            if selected {
                RoundedRectangle(cornerRadius: VPRadius.control)
                    .strokeBorder(VPColor.textPrimary.opacity(0.6), lineWidth: 1.5)
                    .allowsHitTesting(false)
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(isReady ? "Shows versions with a confirmed ready link." :
            allowsOtherVersions ? "Includes unchecked versions and possible downloads for this search only." :
            instantLimit ? "Includes instant streams that may require a different player." : "Includes releases that may need a transfer.")
        .accessibilityIdentifier(isReady ? "source.filter-ready" : "source.filter-all")
    }
}

struct SourcePickerLimitsRecoveryCard: View {
    let failure: DetailViewModel.SourceLimitsFailure
    var isDisabled = false
    let recover: (DetailViewModel.SourceLimitsFailure.Action) async -> Void
    @State private var pending: DetailViewModel.SourceLimitsFailure.Action?

    var body: some View {
        VPCard {
            VStack(alignment: .leading, spacing: VPSpace.snug) {
                if failure.failedSaveRevision != nil {
                    PlayerSourceLimitsSaveRecovery(onRetry: { pending = .retrySaving }, onUseSaved: { pending = .useSaved })
                        .disabled(isDisabled || pending != nil)
                } else {
                    Label("Couldn’t check source limits", systemImage: "exclamationmark.circle")
                        .font(VPFont.rowTitle)
                        .accessibilityAddTraits(.isHeader)
                    Text("Your saved limits are still in place. Check them again to choose a version.")
                        .font(VPFont.body)
                        .foregroundStyle(VPColor.textSecondary)
                    Button("Retry Limits Check", systemImage: "arrow.clockwise") { pending = .check }
                        .buttonStyle(VPButtonStyle(kind: .secondary))
                        .disabled(isDisabled || pending != nil)
                }
                if pending != nil {
                    InlineLoadingStatusView(title: "Checking source limits…")
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: pending) {
            guard let pending else { return }
            await recover(pending)
            self.pending = nil
        }
        .accessibilityIdentifier("source.limits.recovery")
    }
}

struct DetailSourceSearchFailureCard: View {
    let error: AppError
    let isRetryDisabled: Bool
    let onRetry: () -> Void

    var body: some View {
        VPCard {
            VStack(alignment: .leading, spacing: VPSpace.snug) {
                Label(heading, systemImage: "exclamationmark.circle")
                    .font(VPFont.rowTitle)
                    .foregroundStyle(VPColor.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Text(message)
                    .font(VPFont.body)
                    .foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Search Again", systemImage: "arrow.clockwise", action: onRetry)
                    .buttonStyle(VPButtonStyle(kind: .secondary))
                    .disabled(isRetryDisabled)
                    .accessibilityIdentifier("detail.sources.retry")
                DisclosureGroup {
                    AppErrorInlineView(error: error)
                        .fixedSize(horizontal: false, vertical: true)
                } label: {
                    Text("Error Details").frame(minHeight: VPSpace.minTapTarget)
                }
                .font(VPFont.caption)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var heading: String {
        if case .indexer(.incompleteSearch) = error { return "Search Incomplete" }
        return "Couldn’t Search Sources"
    }

    private var message: String {
        switch error {
        case .indexer(.incompleteSearch):
            return "No matches came back from the sources that responded. Search again to check for more."
        case .indexer(.allIndexersFailed):
            return "None of your search sources finished. Try again or review them in Settings › Indexers."
        default:
            return "The search didn’t finish. Try again without leaving this title."
        }
    }
}

struct DetailSourcePickerHeading: View {
    let isSearching: Bool
    let hasReadySources: Bool

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: VPSpace.tight) {
                title.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: VPSpace.tight)
                status.fixedSize(horizontal: true, vertical: false)
            }
            HStack(spacing: VPSpace.tight) {
                title
                Spacer(minLength: VPSpace.tight)
                status.labelStyle(.iconOnly)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var title: some View {
        Text("Versions")
            .font(.headline)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private var status: some View {
        if isSearching {
            Label(hasReadySources ? "Looking for more…" : "Searching…", systemImage: "magnifyingglass")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }
}

struct SourcePickerCounts: View {
    let total: Int
    let matchingCount: Int
    let isFiltered: Bool
    let readiness: SourcePickerReadiness

    private var allVersionsReady: Bool {
        guard case .ready(let count, _) = readiness else { return false }
        return count == total && matchingCount == total
    }

    private var sourceCount: String {
        let count = isFiltered && matchingCount != total ? "\(matchingCount) of \(total)" : "\(total)"
        return count + (total == 1 ? " version" : " versions")
    }

    var body: some View {
        FlowLayout(spacing: VPSpace.tight) {
            switch readiness {
            case .checking:
                Label("Checking availability…", systemImage: "arrow.clockwise")
                    .foregroundStyle(VPColor.textSecondary)
            case .ready(let count, let checking):
                Label(count == 1 ? "1 ready version" : "\(count) ready versions", systemImage: "bolt.fill")
                    .foregroundStyle(VPColor.success)
                if checking {
                    Text("Checking more versions…").foregroundStyle(VPColor.textSecondary)
                }
            case .unconfirmed:
                Label("No confirmed ready versions", systemImage: "questionmark.circle")
                    .foregroundStyle(VPColor.textSecondary)
            case .none:
                Label("No ready versions", systemImage: "bolt.slash")
                    .foregroundStyle(VPColor.textSecondary)
            }
            if !allVersionsReady {
                Text(sourceCount).foregroundStyle(VPColor.textSecondary)
            }
        }
        .font(VPFont.captionEmph)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("source.filter-counts")
    }
}

struct SourcePickerControls: View {
    let summary: SourcePickerSummary
    let matchingCount: Int
    let readiness: SourcePickerReadiness
    var isFindingRelease = false
    var showsReadyLinkCountOnly = false
    @Binding var filters: SourcePickerFilters

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.snug) {
            if showsReadyLinkCountOnly {
                let isRefined = filters.hasPickerRefinements || isFindingRelease
                let count = summary.hasMorePreviewMatches ? "\(matchingCount)+"
                    : isRefined ? "\(matchingCount) of \(summary.instant)" : "\(matchingCount)"
                let singular = summary.instant == 1 && !summary.hasMorePreviewMatches
                Text(count + (singular ? " ready version" : " ready versions"))
                    .font(VPFont.captionEmph)
                    .foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("source.filter-ready-count")
            } else if summary.hasMorePreviewMatches {
                Label(filters.instantOnly ? "\(matchingCount)+ ready versions" : "\(matchingCount)+ versions",
                      systemImage: filters.instantOnly ? "bolt.fill" : "list.bullet")
                    .font(VPFont.captionEmph)
                    .foregroundStyle(filters.instantOnly ? VPColor.success : VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(filters.instantOnly ? "More than \(matchingCount) ready versions" : "More than \(matchingCount) versions")
                    .accessibilityIdentifier("source.filter-counts")
            } else {
                SourcePickerCounts(total: summary.total, matchingCount: matchingCount,
                    isFiltered: filters.isActive || isFindingRelease, readiness: readiness)
            }
            FlowLayout(spacing: VPSpace.tight) { filterControls }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, VPSpace.tight)
    }

    @ViewBuilder
    private var filterControls: some View {
        let qualities = summary.resolutionOptions(for: filters)
        let codecs = summary.codecOptions(for: filters)
        if qualities.count > 1 || filters.quality != nil {
            Menu {
                Picker("Resolution", selection: $filters.quality) {
                    Text("Any Resolution").tag(Optional<VideoQuality>.none)
                    if let selected = filters.quality, !qualities.contains(selected) {
                        Text("\(qualityTitle(selected)) (not found)").tag(Optional(selected))
                    }
                    ForEach(qualities, id: \.self) { quality in
                        Text(qualityTitle(quality)).tag(Optional(quality))
                    }
                }
            } label: {
                filterLabel(filters.quality.map(qualityTitle) ?? "Resolution", isSelected: filters.quality != nil)
            }
            .buttonStyle(VPButtonStyle(kind: filters.quality == nil ? .tertiary : .secondary))
            .accessibilityLabel("Resolution")
            .accessibilityValue(filters.quality.map(qualityTitle) ?? "Any")
            .accessibilityIdentifier("source.filter-resolution")
        }

        if codecs.count > 1 || filters.codec != nil {
            Menu {
                Picker("Video Codec", selection: $filters.codec) {
                    Text("Any Codec").tag(Optional<VideoCodec>.none)
                    if let selected = filters.codec, !codecs.contains(selected) {
                        Text("\(codecTitle(selected)) (not found)").tag(Optional(selected))
                    }
                    ForEach(codecs, id: \.self) { codec in
                        Text(codecTitle(codec)).tag(Optional(codec))
                    }
                }
            } label: {
                filterLabel(filters.codec.map(codecTitle) ?? "Codec", isSelected: filters.codec != nil)
            }
            .buttonStyle(VPButtonStyle(kind: filters.codec == nil ? .tertiary : .secondary))
            .accessibilityLabel("Video codec")
            .accessibilityValue(filters.codec.map(codecTitle) ?? "Any")
            .accessibilityIdentifier("source.filter-codec")
        }

        if filters.hasFormatFilters {
            Button {
                var cleared = filters
                cleared.quality = nil
                cleared.codec = nil
                filters = cleared
            } label: {
                Label("Clear Formats", systemImage: "xmark")
            }
            .buttonStyle(VPButtonStyle(kind: .tertiary))
            .accessibilityLabel("Clear source format filters")
            .accessibilityIdentifier("source.filter-clear")
        }
    }

    private func filterLabel(_ title: String, isSelected: Bool) -> some View {
        HStack(spacing: VPSpace.tight) {
            if isSelected {
                Image(systemName: "checkmark.circle.fill").accessibilityHidden(true)
            }
            Text(title)
            Image(systemName: "chevron.down")
                .font(.caption)
                .accessibilityHidden(true)
        }
    }

    private func qualityTitle(_ quality: VideoQuality) -> String {
        quality == .unknown ? "Unknown Resolution" : quality.rawValue
    }

    private func codecTitle(_ codec: VideoCodec) -> String {
        codec == .unknown ? "Unknown Codec" : codec.rawValue
    }
}

struct SourceReleaseFinder: View {
    static let fieldLabel = "Find a version by name"
    let isOpen: Bool
    @Binding var text: String
    let onOpen: () -> Void
    let onClose: () -> Void

    var body: some View {
        if isOpen {
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                Label("Find a Version", systemImage: "magnifyingglass")
                    .font(VPFont.rowTitle)
                    .accessibilityAddTraits(.isHeader)
                TextField("Version name", text: $text, prompt: Text("e.g. WEB-DL or Dual Audio"))
                    .textFieldStyle(.plain)
                    .padding(.horizontal, VPSpace.normal)
                    .frame(minHeight: VPSpace.minTapTarget)
                    .background(VPColor.contentPlane, in: RoundedRectangle(cornerRadius: VPRadius.control))
                    .accessibilityIdentifier("source.find.input")
                    // A spoken name, not just the placeholder (batch 7).
                    .accessibilityLabel(SourceReleaseFinder.fieldLabel)
                    .accessibilityHint("Filters the versions already listed for this video.")
                FlowLayout(spacing: VPSpace.tight) {
                    if !text.isEmpty {
                        Button("Clear Name", systemImage: "xmark.circle") { text = "" }
                            .buttonStyle(VPButtonStyle(kind: .tertiary))
                            .accessibilityIdentifier("source.find.clear")
                    }
                    Button("Close Find", action: onClose)
                        .buttonStyle(VPButtonStyle(kind: .tertiary))
                        .accessibilityIdentifier("source.find.close")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Button("Find Version", systemImage: "magnifyingglass", action: onOpen)
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .accessibilityIdentifier("source.find.open")
        }
    }
}

struct SourcePickerNoMatches: View {
    let filters: SourcePickerFilters
    let readiness: SourcePickerReadiness
    var blockedByPlayer = false
    var isFindingRelease = false
    var onShowAll: (() -> Void)? = nil
    var onOpenPlaybackEngine: (() -> Void)? = nil

    var body: some View {
        if filters.instantOnly && readiness == .checking {
            Text("Ready versions will appear here as soon as they’re confirmed.")
                .font(VPFont.body)
                .foregroundStyle(VPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        } else if filters.instantOnly && blockedByPlayer {
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                Label("No Ready Versions for This Player", systemImage: "bolt.slash")
                    .font(VPFont.rowTitle)
                    .accessibilityAddTraits(.isHeader)
                Text("The matching links can’t open in the current player.")
                    .font(VPFont.caption)
                    .foregroundStyle(VPColor.textSecondary)
                FlowLayout(spacing: VPSpace.tight) {
                    if let onShowAll {
                        Button("Show All Versions", action: onShowAll)
                            .buttonStyle(VPButtonStyle(kind: .secondary))
                    }
                    if let onOpenPlaybackEngine {
                        SourcePickerPlaybackEngineButton(isFromReadyScope: true, action: onOpenPlaybackEngine)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, VPSpace.tight)
            .fixedSize(horizontal: false, vertical: true)
        } else if isFindingRelease {
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                Text("No Matching Releases")
                    .font(VPFont.rowTitle)
                    .accessibilityAddTraits(.isHeader)
                Text(filters.instantOnly && onShowAll != nil ? "Try another name, or look in All Versions."
                     : "Try another name or change the format filters above.")
                    .font(VPFont.caption)
                    .foregroundStyle(VPColor.textSecondary)
                if filters.instantOnly, let onShowAll {
                    Button("Show All Versions", action: onShowAll)
                        .buttonStyle(VPButtonStyle(kind: .secondary))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
        } else if filters.instantOnly && !filters.hasFormatFilters {
            ContentUnavailableView {
                Label("No Ready Versions Yet", systemImage: "bolt.slash")
            } description: {
                Text("No direct link or cached copy is confirmed. You can browse every release without starting a transfer.")
            } actions: {
                if let onShowAll {
                    Button("Show All Versions", action: onShowAll)
                        .buttonStyle(VPButtonStyle(kind: .secondary))
                }
            }
        } else {
            ContentUnavailableView(
                "No Matching Versions",
                systemImage: "line.3.horizontal.decrease.circle",
                description: Text("Change or clear the filters above to see more versions. Your Playback Settings still apply.")
            )
        }
    }
}

private struct SourcePickerPlaybackEngineButton: View {
    var isFromReadyScope = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("Playback Engine").fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(VPButtonStyle(kind: .secondary))
        .accessibilityHint("Opens the built-in engine choices without starting playback.")
        .accessibilityIdentifier("source.playback-settings")
        #if DEBUG && targetEnvironment(simulator) && os(visionOS)
        .task {
            guard FunctionalSimulatorQA.verifiesDetailPickerEngineShortcut else { return }
            let scope = isFromReadyScope ? "ready" : "all"
            guard await PlayerEngineRecoverySimulatorQA.wait(until: {
                FunctionalSimulatorQA.hasDetailEngineShortcutMarker("from-" + scope)
                    && !FunctionalSimulatorQA.hasDetailEngineShortcutMarker("done-" + scope)
            }) else { return }
            action()
            PlaybackTrace.emit("QA source engine shortcut action \(scope)")
        }
        #endif
    }
}

enum VersionHeading {
    /// Let filename-style titles wrap between words without dropping edition,
    /// language or group information. Details always shows the original name.
    static func compact(_ name: String) -> String {
        guard name.utf8.count <= 1_024, name.contains(".") || name.contains("_"),
              !name.contains(where: \.isWhitespace), !name.contains("://"),
              VideoQuality.parse(from: name) != .unknown else { return name }
        let parts = name.split { $0 == "." || $0 == "_" }
        guard parts.count >= 4 else { return name }
        var result = String(parts[0])
        for (previous, part) in zip(parts, parts.dropFirst()) {
            let keepsDot = (part.count == 1 && part.first?.isNumber == true && previous.last?.isNumber == true)
                || ((previous == "H" || previous == "h") && (part.hasPrefix("264") || part.hasPrefix("265")))
            result += keepsDot ? "." : " "
            result += part
        }
        return result
    }
}

struct TorrentResultRow: View {
    enum Style { case standard, leadingReady }

    struct Alternative {
        let version: TorrentResult
        let select: () -> Void
    }

    let torrent: TorrentResult
    @Binding var isPlayerOpening: Bool
    @Binding var playerOpeningError: String?
    /// Other rows remain visible while this row resolves.
    var isActivePlay: Bool = true
    var openingAction: SourceRowPolicy.PlayAction?
    var playbackRestriction: SourceRowPolicy.PlaybackRestriction?
    let onPlay: (SourceRowPolicy.PlayAction) -> Void
    let onDownload: (() -> Void)?
    var downloadState: DownloadButtonState = .idle
    /// A failed download Retry can't help (`DownloadRetryPolicy`): its reason.
    /// The row then offers no Retry, as the Downloads page doesn't.
    var downloadRetryRefusal: String? = nil
    var onOpenPlaybackEngine: (() -> Void)? = nil
    var style: Style = .standard
    var readySwitchAction = false
    var versionList: TorrentSearchState?
    var alternative: Alternative?
    /// False when retrying this version can't help (no file for the episode).
    var offersRetry = true
    var allowsWaitRecovery = false

    @Environment(\.dynamicTypeSize) private var textSize
    @State private var localDetails = false

    private var showsFileDetails: Bool {
        versionList?.showsVersionDetails(for: torrent.id) ?? localDetails
    }

    var body: some View {
        let source = SourceRowPolicy.descriptor(for: torrent)
        let primary = SourceRowPolicy.primaryPlayAction(for: torrent)
        VStack(alignment: .leading, spacing: VPSpace.snug) {
            VPDeferredSection { AnyView(self.summary(source, primary: primary)) }

            if showsPlaybackFeedback && !isLeadingReady {
                playbackFeedback(openingAction ?? primary)
            }

            if showsFileDetails {
                Divider()
                if groupsDownloadWithDetails && !textSize.isAccessibilitySize {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .center, spacing: VPSpace.normal) {
                            fileDetails(source)
                                .frame(minWidth: 310, idealWidth: 310, maxWidth: .infinity, alignment: .leading)
                            downloadControl(prominent: true)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        stackedFileDetails(source)
                    }
                } else {
                    stackedFileDetails(source)
                }
            }
        }
        .padding(.horizontal, isLeadingReady ? VPSpace.roomy : VPSpace.normal)
        .padding(.vertical, isLeadingReady ? VPSpace.normal : VPSpace.snug)
        // Let the edition wrap before a stack of adjacent cards can
        // compress every title down to a single truncated line.
        .fixedSize(horizontal: false, vertical: textSize.isAccessibilitySize)
        .frame(maxWidth: isLeadingReady || textSize.isAccessibilitySize ? .infinity : nil, alignment: .leading)
        .glassSurface(.rest)
        .overlay {
            if isLeadingReady {
                RoundedRectangle(cornerRadius: VPRadius.card)
                    .strokeBorder((showsFailure ? VPColor.warning : VPColor.success).opacity(0.34))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            } else if showsFileDetails {
                RoundedRectangle(cornerRadius: VPRadius.card)
                    .strokeBorder(VPColor.accentLight.opacity(0.5))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    @ViewBuilder
    private func summary(_ source: SourceRowPolicy.Descriptor, primary: SourceRowPolicy.PlayAction) -> some View {
        if isLeadingReady {
            readyLead(source)
        } else if textSize.isAccessibilitySize {
            stackedOverview(source, primary: primary)
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: VPSpace.normal) {
                    // Fit the action column against a readable text
                    // column, not the unwrapped length of a file name.
                    overview(source)
                        .frame(minWidth: 238, idealWidth: 238, maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: VPSpace.tight) { actions(primary) }
                        .fixedSize(horizontal: true, vertical: false)
                }
                stackedOverview(source, primary: primary)
            }
        }
    }

    private var isLeadingReady: Bool {
        style == .leadingReady && playbackRestriction == nil && torrent.isInstantPlaybackCandidate
            && SourceRowPolicy.primaryPlayAction(for: torrent) == .play
    }

    private var showsFailure: Bool {
        showsPlaybackFeedback && !isPlayerOpening && playerOpeningError != nil
    }

    private func readyLead(_ source: SourceRowPolicy.Descriptor) -> some View {
        VStack(alignment: .leading, spacing: VPSpace.snug) {
            Group {
                if showsFailure {
                    Label("Couldn’t open this version", systemImage: "exclamationmark.circle")
                        .foregroundStyle(VPColor.warning)
                } else if showsPlaybackFeedback {
                    Label("Selected version", systemImage: "checkmark.circle")
                        .foregroundStyle(VPColor.textSecondary)
                } else {
                    Label(source.cacheBadge == .direct ? "Ready now · Direct" : "Ready now · Cached", systemImage: "bolt.fill")
                        .foregroundStyle(VPColor.success)
                }
            }
            .font(VPFont.captionEmph)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("source.ready-lead")
            if textSize.isAccessibilitySize || showsPlaybackFeedback {
                leadSummary(source)
                VStack(alignment: .leading, spacing: VPSpace.tight) { actions(.play) }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: VPSpace.normal) {
                        leadSummary(source).frame(minWidth: 238, idealWidth: 238, maxWidth: .infinity, alignment: .leading)
                        HStack(spacing: VPSpace.tight) { actions(.play) }
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    VStack(alignment: .leading, spacing: VPSpace.snug) {
                        leadSummary(source)
                        FlowLayout(spacing: VPSpace.tight) { actions(.play, labelOptions: true) }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func versionTitle(accessibilityLines: Int = 4) -> some View {
        if showsFileDetails {
            Text(torrent.title)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Text(VersionHeading.compact(torrent.title))
                .lineLimit(textSize.isAccessibilitySize ? accessibilityLines : 2)
                .truncationMode(.middle)
        }
    }

    private func leadSummary(_ source: SourceRowPolicy.Descriptor) -> some View {
        VStack(alignment: .leading, spacing: VPSpace.micro) {
            versionTitle()
                .font(VPFont.title2)
                .foregroundStyle(VPColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            let facts = leadFacts(source)
            if !facts.isEmpty {
                Text(facts)
                    .font(VPFont.body)
                    .foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func leadFacts(_ source: SourceRowPolicy.Descriptor) -> String {
        var facts: [String] = []
        if let tags = PlayerSourceFormat.label(quality: torrent.quality, hdr: torrent.hdr,
                                               audio: torrent.audio, codec: .unknown) {
            facts.append(tags)
        }
        if torrent.sizeBytes > 0 { facts.append(sizeLabel(source)) }
        let provider = source.providerLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        if !provider.isEmpty { facts.append(provider) }
        return facts.joined(separator: " · ")
    }

    private func stackedOverview(_ source: SourceRowPolicy.Descriptor, primary: SourceRowPolicy.PlayAction) -> some View {
        let prioritizesPlay = textSize.isAccessibilitySize && primary == .play && playbackRestriction == nil
        return VStack(alignment: .leading, spacing: VPSpace.normal) {
            overview(source, showsProvider: !prioritizesPlay)
            if textSize.isAccessibilitySize {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: VPSpace.tight) { actions(primary) }
                        .fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: VPSpace.tight) { actions(primary) }
                }
            } else {
                FlowLayout(spacing: VPSpace.tight) { actions(primary, labelOptions: true) }
            }
            if prioritizesPlay && !isReadyChoice { providerDetails(source) }
        }
    }

    private var showsPlaybackFeedback: Bool {
        isActivePlay && (isPlayerOpening || (playbackRestriction == nil && playerOpeningError != nil))
    }

    private func overview(_ source: SourceRowPolicy.Descriptor, showsProvider: Bool = true) -> some View {
        let badge = source.cacheBadge
        return VStack(alignment: .leading, spacing: VPSpace.tight) {
            if let playbackRestriction {
                Label(playbackRestriction.title, systemImage: "exclamationmark.triangle")
                    .font(VPFont.captionEmph)
                    .foregroundStyle(VPColor.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .combine)
            }
            if isReadyChoice {
                versionTitle()
                    .font(VPFont.rowTitle)
                    .foregroundStyle(VPColor.textPrimary)
                let facts = leadFacts(source)
                if !facts.isEmpty {
                    Text(facts)
                        .font(VPFont.caption)
                        .foregroundStyle(VPColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                FlowLayout(spacing: VPSpace.tight) {
                    if playbackRestriction == nil {
                        VPBadge(text: badge.label ?? "Availability unconfirmed",
                                systemImage: badge.symbol ?? "questionmark.circle",
                                tint: accent(for: badge))
                    }
                    if let tags = PlayerSourceFormat.label(quality: torrent.quality, hdr: torrent.hdr,
                                                           audio: .unknown, codec: torrent.codec) {
                        Text(tags)
                            .font(VPFont.caption)
                            .foregroundStyle(VPColor.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                versionTitle(accessibilityLines: 3)
                    .font(VPFont.rowTitle)
                    .foregroundStyle(VPColor.textPrimary)

                if showsProvider { providerDetails(source) }
            }

            if let playbackRestriction {
                Text(playbackRestriction.detail)
                    .font(VPFont.caption)
                    .foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if badge == .none {
                Text(torrent.resolutionAuthority == .localDebrid
                     ? "Check for a ready copy, or choose a transfer."
                     : "Your server hasn’t confirmed a ready copy. Waiting can start a transfer.")
                    .font(VPFont.caption)
                    .foregroundStyle(VPColor.textSecondary)
            }
        }
    }

    private func sizeLabel(_ source: SourceRowPolicy.Descriptor) -> String {
        guard torrent.sizeBytes > 0 else { return "Size unknown" }
        return torrent.sizeBytes < 1_048_576 ? "<1 MB" : source.sizeString
    }

    private func providerDetails(_ source: SourceRowPolicy.Descriptor) -> some View {
        Text("\(source.providerLabel) · \(sizeLabel(source))")
            .font(VPFont.caption)
            .foregroundStyle(VPColor.textSecondary)
    }

    private func fileFacts(_ source: SourceRowPolicy.Descriptor) -> String {
        var facts: [String] = []
        if isReadyChoice, torrent.codec != .unknown { facts.append(torrent.codec.rawValue) }
        if !isReadyChoice, torrent.audio != .unknown { facts.append("Audio tag: \(PlayerSourceFormat.audioName(torrent.audio))") }
        if torrent.source != .unknown { facts.append(torrent.source.rawValue) }
        if let group = source.releaseGroup { facts.append("Group: \(group)") }
        if let seeders = source.seedersString { facts.append("Seeders: \(seeders)") }
        if !torrent.indexerName.isEmpty { facts.append("Listed by \(torrent.indexerName)") }
        return facts.isEmpty ? "No technical details were provided." : facts.joined(separator: " · ")
    }

    private func fileDetails(_ source: SourceRowPolicy.Descriptor) -> some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            Text("File details")
                .font(VPFont.captionEmph)
                .accessibilityAddTraits(.isHeader)
            Text(fileFacts(source))
                .foregroundStyle(VPColor.textSecondary)
        }
        .font(VPFont.caption)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func stackedFileDetails(_ source: SourceRowPolicy.Descriptor) -> some View {
        VStack(alignment: .leading, spacing: VPSpace.snug) {
            fileDetails(source)
            if groupsDownloadWithDetails {
                downloadControl(prominent: true)
            }
        }
    }

    @ViewBuilder
    private func actions(_ primary: SourceRowPolicy.PlayAction, labelOptions: Bool = false) -> some View {
        if showsPlaybackFeedback && isLeadingReady {
            playbackFeedback(openingAction ?? primary)
        } else if !showsPlaybackFeedback {
            if let playbackRestriction {
                if playbackRestriction.showsSettings, let onOpenPlaybackEngine {
                    SourcePickerPlaybackEngineButton(action: onOpenPlaybackEngine)
                        .disabled(isPlayerOpening)
                }
                downloadControl(prominent: false)
            } else {
                playableActions(primary)
            }
        }
        if !isLeadingReady || !showsFailure { fileDetailsButton(labelOptions: labelOptions) }
    }

    private var groupsDownloadWithDetails: Bool {
        isReadyChoice && onDownload != nil && downloadState == .idle && (!showsPlaybackFeedback || showsFailure)
    }

    private var isReadyChoice: Bool {
        playbackRestriction == nil && !readySwitchAction && SourceRowPolicy.primaryPlayAction(for: torrent) == .play
    }

    private func fileDetailsButton(labelOptions: Bool) -> some View {
        let grouped = groupsDownloadWithDetails
        let showsLabel = textSize.isAccessibilitySize || (labelOptions && grouped)
        let title = showsFileDetails ? "Hide details" : (grouped ? "Version options" : "File details")
        let symbol = showsFileDetails ? "chevron.up" : (grouped ? "ellipsis" : "info.circle")
        return Button {
            if let versionList {
                versionList.toggleVersionDetails(for: torrent.id)
            } else {
                localDetails.toggle()
            }
        } label: {
            if showsLabel {
                Label(title, systemImage: symbol)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Image(systemName: symbol).font(.title3)
            }
        }
        .buttonStyle(VPButtonStyle(kind: showsLabel ? .tertiary : .icon))
        .help(grouped && !showsFileDetails ? "File details and download" : title)
        .accessibilityLabel(title)
        .accessibilityValue("\(showsFileDetails ? "Shown" : "Hidden"), \(sourceAccessibilityValue)")
        .accessibilityHint(grouped ? "Shows or hides file details and Download." : "Shows or hides file details.")
        .accessibilityIdentifier("source.file-details")
    }

    @ViewBuilder
    private func playableActions(_ primary: SourceRowPolicy.PlayAction) -> some View {
        switch primary {
        case .play:
            playbackButton(primary).buttonStyle(VPButtonStyle(kind: isLeadingReady ? .primary : .secondary))
            if !groupsDownloadWithDetails {
                downloadControl(prominent: false)
            }
        case .playIfReady:
            playbackButton(primary).buttonStyle(VPButtonStyle(kind: .secondary))
            if canOfferTransfer {
                Menu {
                    playbackButton(.waitAndPlay)
                    if let onDownload, downloadState != .completed, !refusesRetry {
                        downloadButton(downloadState == .failed ? "Retry Download" : "Download", action: onDownload)
                    }
                } label: {
                    Label("Transfer", systemImage: "arrow.down.circle")
                }
                .buttonStyle(VPButtonStyle(kind: .tertiary))
                .disabled(isPlayerOpening)
                .accessibilityValue(sourceAccessibilityValue)
                .accessibilityHint("Options that can start a transfer for this version.")
                .accessibilityIdentifier("source.transfer-options")
            }
            if downloadState != .idle && (downloadState != .failed || refusesRetry) {
                downloadControl(prominent: false)
            }
        case .waitAndPlay:
            if canOfferTransfer {
                playbackButton(primary).buttonStyle(VPButtonStyle(kind: .secondary))
            }
            downloadControl(prominent: false)
        }
    }

    private var refusesRetry: Bool { downloadState == .failed && downloadRetryRefusal != nil }

    private var canOfferTransfer: Bool {
        !readySwitchAction && (downloadState == .idle || downloadState == .failed || downloadState == .completed)
    }

    private func playbackButton(_ action: SourceRowPolicy.PlayAction) -> some View {
        let switchesVersion = readySwitchAction && action == .play
        let title = switchesVersion ? "Switch to Version" : action.title
        return Button { onPlay(action) } label: {
            Label(title, systemImage: switchesVersion ? "arrow.left.arrow.right" : action.symbol)
        }
        .disabled(isPlayerOpening)
        .accessibilityLabel(title)
        .accessibilityValue(sourceAccessibilityValue)
        .accessibilityHint(switchesVersion ? "Replaces the video using the current playhead." : action.hint)
        .accessibilityIdentifier(action == .waitAndPlay && SourceRowPolicy.primaryPlayAction(for: torrent) != .waitAndPlay
                                 ? "source.wait-play" : "source.play")
    }

    @ViewBuilder
    private func playbackFeedback(_ action: SourceRowPolicy.PlayAction) -> some View {
        if let error = playerOpeningError, !isPlayerOpening {
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                Text(error)
                    .font(VPFont.caption)
                    .foregroundStyle(isLeadingReady ? VPColor.textSecondary : VPColor.warning)
                    .fixedSize(horizontal: false, vertical: true)
                if let alternative {
                    alternativeButton(alternative)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: VPSpace.tight) { recoveryActions(action) }
                        .fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: VPSpace.tight) { recoveryActions(action) }
                }
            }
        } else {
            InlineLoadingStatusView(title: action.progressTitle)
                .padding(.vertical, VPSpace.tight)
                .accessibilityIdentifier("source.opening")
        }
    }

    private func alternativeButton(_ alternative: Alternative) -> some View {
        let row = alternative.version
        let name = VersionHeading.compact(row.title)
        let provider = SourceRowPolicy.providerLabel(for: row)
        let details = [row.quality == .unknown ? "" : row.quality.rawValue, provider]
            .filter { !$0.isEmpty }.joined(separator: " · ")
        return Button(action: alternative.select) {
            HStack(spacing: VPSpace.normal) {
                Image(systemName: "play.fill")
                VStack(alignment: .leading, spacing: VPSpace.micro) {
                    Text("Play Another Version").font(VPFont.bodyEmphasis)
                    ViewThatFits(in: .horizontal) {
                        Text([name, details].filter { !$0.isEmpty }.joined(separator: " · "))
                            .fixedSize(horizontal: true, vertical: true)
                        VStack(alignment: .leading, spacing: VPSpace.micro) {
                            Text(name)
                                .lineLimit(textSize.isAccessibilitySize ? 4 : 2)
                                .truncationMode(.middle)
                            if !details.isEmpty { Text(details) }
                        }
                    }
                    .font(VPFont.caption)
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, VPSpace.snug)
        }
        .buttonStyle(VPButtonStyle(kind: .primary))
        .compositingGroup()
        .accessibilityLabel("Play Another Version")
        .accessibilityValue([row.title, details].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityHint("Tries this ready version without starting a transfer.")
        .accessibilityIdentifier("source.play-alternative")
    }

    @ViewBuilder
    private func recoveryActions(_ action: SourceRowPolicy.PlayAction) -> some View {
        if offersRetry {
            Button {
                playerOpeningError = nil
                onPlay(action)
            } label: {
                Label(alternative == nil ? action.retryTitle : "Retry Original", systemImage: "arrow.clockwise")
            }
            .buttonStyle(VPButtonStyle(kind: .secondary))
            .accessibilityValue(sourceAccessibilityValue)
            .accessibilityHint(action.hint)
            .accessibilityIdentifier("source.retry-play")
        }
        if allowsWaitRecovery && action.intent == .readyOnly && torrent.requiresDebridResolution && canOfferTransfer {
            playbackButton(.waitAndPlay).buttonStyle(VPButtonStyle(kind: .tertiary))
        }
        if isLeadingReady { fileDetailsButton(labelOptions: false) }
    }

    @ViewBuilder
    private func downloadControl(prominent: Bool) -> some View {
        switch downloadState {
        case .failed where downloadRetryRefusal != nil:
            VStack(alignment: .leading, spacing: 2) {
                downloadStatus("Download failed", symbol: "exclamationmark.circle")
                Text([downloadRetryRefusal, DownloadRetryPolicy.cannotRetryVersionNote].compactMap { $0 }.joined(separator: " "))
                    .font(VPFont.caption)
                    .foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("source.download.cannotRetry")
        case .idle, .failed:
            if let onDownload {
                let label = downloadState == .failed ? "Retry Download" : "Download"
                downloadButton(label, action: onDownload)
                    .buttonStyle(VPButtonStyle(kind: prominent ? .secondary : .tertiary))
            }
        case .resolving:
            InlineLoadingStatusView(title: "Preparing download…")
        case .downloading:
            downloadStatus("Downloading", symbol: "arrow.down.circle.fill")
        case .paused:
            downloadStatus("Paused in Downloads", symbol: "pause.circle")
        case .completed:
            downloadStatus("Saved in Downloads", symbol: "checkmark.circle")
        }
    }

    private func downloadButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(label, systemImage: "arrow.down.circle")
        }
        .disabled(isPlayerOpening)
        .accessibilityLabel(label)
        .accessibilityValue(sourceAccessibilityValue)
        .accessibilityHint("Queues this version for offline playback.")
        .accessibilityIdentifier("source.download")
    }

    private var sourceAccessibilityValue: String { SourceRowPolicy.accessibilityDescription(for: torrent) }

    private func downloadStatus(_ title: String, symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .font(VPFont.captionEmph)
            .foregroundStyle(VPColor.textSecondary)
    }

    private func accent(for badge: SourceRowPolicy.CacheBadge) -> Color {
        switch badge.tint {
        case .green: return VPColor.success
        case .orange: return VPColor.warning
        case nil: return VPColor.textSecondary
        }
    }
}

/// Shows only 3D versions of this title (searching for more), so Play and the
/// list pick a 3D one. Applies to this title page only.
struct ThreeDVersionToggle: View {
    let isOn: Bool
    let count: Int
    let isSearching: Bool
    let onChange: (Bool) -> Void

    var body: some View {
        Toggle(isOn: Binding(get: { isOn }, set: onChange)) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Watch in 3D").font(VPFont.bodyEmphasis)
                    Text(detail).font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } icon: {
                Image(systemName: "view.3d")
            }
            .frame(minHeight: VPSpace.minTapTarget)
        }
        .accessibilityIdentifier("detail.versions.threeD")
    }

    var detail: String {
        let versions = "\(count) 3D version\(count == 1 ? "" : "s")"
        if isOn, isSearching { return "Searching for 3D versions…" }
        if isOn { return count == 0 ? "No 3D versions found for this title." : "\(versions). Play picks the best one." }
        return count > 0 ? "\(versions) found." : "Find and play a 3D version."
    }
}
