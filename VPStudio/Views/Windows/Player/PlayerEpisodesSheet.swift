import SwiftUI

struct PlayerExpandedEpisodeButton: View {
    let episodeTitle: String?
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Browse Episodes", systemImage: "rectangle.stack")
                        .font(.body.weight(.semibold)).foregroundStyle(.primary)
                    if let episodeTitle = PlayerEpisodeDisplayPolicy.normalized(episodeTitle) {
                        Text(episodeTitle).font(.callout).foregroundStyle(VPColor.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").foregroundStyle(VPColor.textSecondary)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        #if os(visionOS)
        .hoverEffect(.highlight)
        #endif
        .accessibilityIdentifier("player.expanded.episodes")
        .accessibilityHint("Choose an episode without returning to the movie window")
    }
}

struct PlayerExpandedEpisodeNotice: View {
    var body: some View {
        Label {
            Text("New episodes open in Apple's player to stay in Apple Expanded View.")
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .accessibilityHidden(true)
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Keep the context with the rows, not above the scrolling region. This
/// applies to both a short immersive guide and large accessibility text.
struct PlayerEpisodeGuideContext: View {
    let displaysExpandedNotice: Bool
    let isDownloadsOnly: Bool
    let versionTitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            if let versionTitle {
                Text(versionTitle).font(.headline).accessibilityAddTraits(.isHeader)
                Text("Pick the downloaded version you want to watch next.")
                    .font(.callout).foregroundStyle(.secondary)
            } else if isDownloadsOnly {
                PlayerDownloadsOnlyNotice()
            }
            if displaysExpandedNotice { PlayerExpandedEpisodeNotice() }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct PlayerEpisodeWorkspaceControl: View {
    let workspace: PlayerEpisodeWorkspace
    let prefersCompact: Bool
    let onSelect: (PlayerEpisodeWorkspace) -> Void

    var body: some View {
        if prefersCompact {
            compactSwitch
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: VPSpace.tight) {
                    ForEach(PlayerEpisodeWorkspace.allCases) { option in
                        Button { onSelect(option) } label: {
                            Label(option.rawValue, systemImage: symbol(option))
                                .frame(minHeight: VPSpace.minTapTarget)
                        }
                        .buttonStyle(VPButtonStyle(kind: workspace == option ? .selected : .secondary))
                        .accessibilityAddTraits(workspace == option ? .isSelected : [])
                        .accessibilityIdentifier(identifier(option))
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
                compactSwitch
            }
        }
    }

    private var compactSwitch: some View {
        let target: PlayerEpisodeWorkspace = workspace == .catalog ? .downloads : .catalog
        return Button { onSelect(target) } label: {
            Label(target == .downloads ? "Show Downloads" : "Show All Episodes", systemImage: symbol(target))
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: VPSpace.minTapTarget)
        }
        .buttonStyle(VPButtonStyle(kind: .secondary))
        .accessibilityValue("Showing \(workspace.rawValue)")
        .accessibilityIdentifier(identifier(target))
    }

    private func symbol(_ option: PlayerEpisodeWorkspace) -> String {
        option == .catalog ? "rectangle.stack" : "arrow.down.circle"
    }

    private func identifier(_ option: PlayerEpisodeWorkspace) -> String {
        option == .catalog ? "player.episodes.catalog" : "player.episodes.saved"
    }
}

struct PlayerEpisodeWatchFilterButton: View {
    let isHidingWatched: Bool
    let onToggle: () -> Void
    var accessibilityID = "player.episodes.watchedFilter"
    var hideHint = "Keeps the current episode and episodes in progress."

    var body: some View {
        Button(action: onToggle) {
            Label(isHidingWatched ? "Show Watched" : "Hide Watched",
                  systemImage: isHidingWatched ? "eye" : "eye.slash")
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: VPSpace.minTapTarget)
        }
        .buttonStyle(VPButtonStyle(kind: isHidingWatched ? .selected : .secondary))
        .accessibilityValue(isHidingWatched ? "Watched hidden" : "All episodes shown")
        .accessibilityHint(isHidingWatched
            ? "Shows completed episodes in this season."
            : hideHint)
        .accessibilityIdentifier(accessibilityID)
    }
}

struct PlayerEpisodeWatchFilterEmpty: View {
    let isFinding: Bool
    let onShowWatched: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: VPSpace.normal) {
                message.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 0)
                action.fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                message
                action
            }
        }
        .padding(VPSpace.normal)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(.rest, cornerRadius: VPRadius.control)
        .accessibilityIdentifier("player.episodes.watchedFilter.empty")
    }

    private var message: some View {
        Label(isFinding ? "Watched matches hidden" : "Watched episodes hidden", systemImage: "checkmark.circle")
            .font(.headline)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    private var action: some View {
        PlayerEpisodeWatchFilterButton(isHidingWatched: true, onToggle: onShowWatched)
    }
}

struct PlayerEpisodesSheet: View {
    private struct CatalogTaskID: Equatable {
        let showsCatalog: Bool
        let includesProgress: Bool
    }

    private enum CatalogFailure {
        case opening(PlayerEpisodeCatalogSelection, String)
        case changedPosition(Episode)
    }

    let title: String
    let currentEpisodeTitle: String?
    let appState: AppState
    let mediaID: String
    let imdbID: String?
    let tmdbID: Int?
    let seriesBackdropURL: URL?
    var seriesPosterURL: URL? = nil
    let includesProgress: Bool
    let isPlaying: (Episode) -> Bool
    let onSelect: (Episode, PlayerResumeChoice, PlayerEpisodeSelectionSource) async throws -> Void
    @State var model: PlayerEpisodeBrowserModel
    @State var workspace: PlayerEpisodeWorkspace
    var allowsOnlineCatalog = true
    var isRoom = false
    var episodePresentation: PlayerEpisodeContinuationPresentation = .windowed
    var downloadVersionTarget: PlayerSessionRequest.NextEpisodeCandidate?
    var nextGuideCandidate: PlayerSessionRequest.NextEpisodeCandidate?
    var onDone: (() -> Void)?
    var playingSource = PlayerSavedEpisodeSource.unverified
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var catalogScroll = PlayerEpisodeCatalogScroll()
    @State private var catalogWorkspaceViewport = PlayerEpisodeWorkspaceViewport()
    @State private var showsFinder = false
    @State private var findText = ""
    @State private var otherSeasonSearch: EpisodeOtherSeasonSearch?
    @State private var hidingWatchedSeason: Int?
    @State private var seasonTask: Task<Void, Never>?
    @State private var progressRetryID: UUID?
    @State private var selectionTask: Task<Void, Never>?
    @State private var selectionID: UUID?
    @State private var resolvingEpisode: Episode?
    @State private var selectionFailure: CatalogFailure?
    @State private var sourceEpisode: Episode?
    @State private var sourceChoice = PlayerResumeChoice.resume
    @State private var sourceRequiresSavedPosition = false
    @State private var showsSources = false

    private var fitsHost: Bool { isRoom || onDone != nil }
    private var showsSavedEpisodes: Bool { downloadVersionTarget != nil || workspace == .downloads || !allowsOnlineCatalog }
    private var controlsScrollWithList: Bool { fitsHost || dynamicTypeSize.isAccessibilitySize }
    private var isHidingWatched: Bool {
        includesProgress && model.canFilterWatchedEpisodes && model.selectedSeason != nil
            && hidingWatchedSeason == model.selectedSeason
    }
    private var canUseCatalogPlayback: Bool {
        includesProgress == model.includesProgress && model.canChooseCatalogPlayback
    }
    private var offersStartFromBeginning: Bool {
        includesProgress && includesProgress == model.includesProgress
            && model.canStartCatalogPlayback && !canUseCatalogPlayback
    }

    private func catalogChoice(for history: WatchHistory?) -> PlayerResumeChoice {
        offersStartFromBeginning ? .startOver : PlayerEpisodeBrowserModel.playbackChoice(history)
    }

    private func catalogHistory(for episode: Episode) -> WatchHistory? {
        guard includesProgress, model.includesProgress else { return nil }
        return model.watchStates[episode.id]
    }

    private var openingShortcutEpisode: Episode? {
        guard !showsSavedEpisodes, catalogScroll.mayOfferOpeningShortcut else { return nil }
        return model.openingShortcutEpisode(for: catalogScroll.position,
            controlsScrollWithList: controlsScrollWithList, isFinding: showsFinder)
    }

    private var nextSeasonGuideTarget: PlayerEpisodeNextSeasonTarget? {
        guard !showsSavedEpisodes, !showsFinder else { return nil }
        return model.nextSeasonTarget(for: nextGuideCandidate)
    }

    private var missingNextSeasonTarget: PlayerEpisodeNextSeasonTarget? {
        guard !showsSavedEpisodes, !showsFinder,
              case .nextSeason(let target) = catalogScroll.position,
              model.phase == .loaded, model.selectedSeason == target.coordinate.season,
              !model.conflictingEpisodeNumbers.contains(target.coordinate.episode),
              model.episodeID(for: target) == nil else { return nil }
        return target
    }

    private var missingPreviousTarget: PlayerEpisodePreviousTarget? {
        guard !showsSavedEpisodes, !showsFinder,
              case .previous(let target) = catalogScroll.position, model.previousEpisodeTarget == target,
              model.selectedSeason == target.season, model.conflictingEpisodeNumbers.isEmpty,
              model.previousEpisode(for: target) == nil else { return nil }
        return target
    }

    private var missingFoundEpisode: EpisodeOtherSeasonSearch.Target? {
        guard !showsSavedEpisodes, !showsFinder,
              case .foundEpisode(let target) = catalogScroll.position,
              model.phase == .loaded, model.selectedSeason == target.coordinate.season,
              model.episodeFoundInOtherSeason(target) == nil else { return nil }
        return target
    }

    private var pendingCatalogScroll: PlayerEpisodeCatalogScroll.Command? {
        catalogScroll.pendingCommand(in: model, controlsScrollWithList: controlsScrollWithList, isFinding: showsFinder)
    }

    private var catalogWorkspaceScope: PlayerEpisodeWorkspaceViewport.Scope? {
        guard !showsSavedEpisodes, !appState.isResettingAllData, !appState.isSwitchingYAWFViewingProfile,
              model.phase == .loaded, let season = model.selectedSeason else { return nil }
        return .init(mediaID: mediaID, season: season, query: PlayerEpisodeFindQuery(showsFinder ? findText : ""),
                     showsFinder: showsFinder, hidesWatched: isHidingWatched, includesProgress: includesProgress,
                     dataGeneration: appState.dataMutationGeneration)
    }

    private var inlinePositionRecoveryID: UUID? {
        guard controlsScrollWithList, case .changedPosition = selectionFailure else { return nil }
        return selectionID
    }

    private var savedGuideContext: PlayerEpisodeGuideContext? {
        guard downloadVersionTarget != nil || !allowsOnlineCatalog || episodePresentation.retainsAVPlayer else { return nil }
        return .init(displaysExpandedNotice: episodePresentation.retainsAVPlayer,
                     isDownloadsOnly: !allowsOnlineCatalog, versionTitle: downloadVersionTarget?.title)
    }

    private var guideNavigationTitle: String {
        if downloadVersionTarget != nil { return "Choose Version" }
        return showsSavedEpisodes ? "On This Device" : "Episodes"
    }

    var body: some View {
        let progressRetry = progressRetryID
        return NavigationStack {
            VStack(spacing: 0) {
                if downloadVersionTarget == nil && allowsOnlineCatalog {
                    PlayerEpisodeWorkspaceControl(workspace: workspace, prefersCompact: controlsScrollWithList,
                        onSelect: selectWorkspace)
                        .padding(.horizontal, 22).padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Divider()
                }
                if showsSavedEpisodes {
                    PlayerSavedEpisodesView(appState: appState, mediaID: mediaID,
                        includesProgress: includesProgress, isPlaying: isPlaying, playingSource: playingSource,
                        playingCoordinate: model.playingEpisodeCoordinate,
                        playingEpisodeID: model.playingEpisodeIdentity, verifiedNext: nextGuideCandidate,
                        allowsOnlineCatalog: allowsOnlineCatalog,
                        episodePresentation: episodePresentation,
                        coordinate: downloadVersionTarget?.downloadCoordinate, guideContext: savedGuideContext) { episode, choice, playback in
                            guard showsSavedEpisodes,
                                  playback.stream.streamURL.isFileURL,
                                  !Task.isCancelled else { throw CancellationError() }
                            if let target = downloadVersionTarget {
                                guard target.downloadCoordinate == EpisodePlaybackCoordinate(
                                    season: episode.seasonNumber, episode: episode.episodeNumber
                                ) else { throw CancellationError() }
                            }
                            try await onSelect(episode, choice, .download(playback))
                        }
                } else {
                    catalogBrowser
                }
            }
            .navigationTitle(guideNavigationTitle)
            #if !os(macOS)
            .toolbar(isRoom ? .hidden : .automatic, for: .navigationBar)
            #endif
            .toolbar {
                if !isRoom {
                    ToolbarItem(placement: .cancellationAction) {
                        VPDismissButton(onDone == nil ? "Done" : "Back to Tools") { dismiss in
                            if let onDone { onDone() } else { dismiss() }
                        }.buttonStyle(VPBarButtonStyle(isText: true))
                        .accessibilityIdentifier("player.episodes.done")
                    }
                }
            }
            .navigationDestination(isPresented: $showsSources) {
                if allowsOnlineCatalog, let episode = sourceEpisode {
                    PlayerEpisodeSourcesView(episode: episode, title: title, mediaID: mediaID, imdbID: imdbID,
                        tmdbID: tmdbID, appState: appState, choice: sourceChoice,
                        playsInAppleExpandedView: episodePresentation.retainsAVPlayer, onSelect: onSelect,
                        includesProgress: includesProgress, requiresSavedPosition: sourceRequiresSavedPosition)
                        .id(episode.id)
                        #if !os(macOS)
                        .toolbar(.visible, for: .navigationBar)
                        #endif
                }
            }
        }
        .frame(minWidth: fitsHost ? 0 : 600, idealWidth: fitsHost ? nil : 700,
               minHeight: fitsHost ? 0 : 520, idealHeight: fitsHost ? nil : 650, maxHeight: isRoom ? 380 : nil)
        .onChange(of: includesProgress) { _, value in
            hidingWatchedSeason = nil
            otherSeasonSearch = nil
            progressRetryID = nil
            model.setIncludesProgress(value)
            cancelSelection()
            selectionFailure = nil
            showsSources = false; sourceEpisode = nil
            sourceRequiresSavedPosition = false
            catalogWorkspaceViewport.retire()
        }
        .onChange(of: findText) { _, text in
            if otherSeasonSearch?.query != PlayerEpisodeFindQuery(text) { otherSeasonSearch = nil }
            catalogWorkspaceViewport.cancelReturn()
        }
        .task(id: CatalogTaskID(showsCatalog: !showsSavedEpisodes, includesProgress: includesProgress)) {
            guard !Task.isCancelled else { return }
            model.setIncludesProgress(includesProgress)
            if showsSavedEpisodes {
                // An opaque playing ID can use cached metadata without
                // opening the online season guide.
                if downloadVersionTarget == nil { model.identifyPlayingEpisodeIfNeeded() }
                return
            }
            await model.resumeCatalog()
        }
        .task(id: progressRetry) {
            guard let progressRetry, progressRetry == progressRetryID else { return }
            defer { if progressRetryID == progressRetry { progressRetryID = nil } }
            guard !Task.isCancelled, includesProgress, !showsSavedEpisodes else { return }
            await model.retryHistory()
        }
        #if DEBUG && targetEnvironment(simulator)
        .task(id: model.historyAvailability) { await runQAPickerChoiceIfRequested() }
        #endif
        .onDisappear {
            otherSeasonSearch = nil
            catalogWorkspaceViewport.retire()
            seasonTask?.cancel(); progressRetryID = nil; cancelSelection()
            if model.suspendCatalog() { catalogScroll.takeControl() }
        }
    }

    private var catalogBrowser: some View {
        let find = PlayerEpisodeFindQuery(showsFinder ? findText : "")
        let matches = model.catalogMatches(find, hidingWatched: isHidingWatched)
        let suggestedSeason = model.seasonSuggestedByFinder(find)
        let otherSeasons = otherSeasonSearchInput(for: find)
        let activeOtherSearch = otherSeasons.flatMap(matchingOtherSeasonSearch)
        let scrollsWithControls = controlsScrollWithList
        let command = pendingCatalogScroll
        let workspaceScope = catalogWorkspaceScope
        let workspaceVisit = catalogWorkspaceViewport.visit
        let workspaceReturn = catalogWorkspaceViewport.pendingReturn(scope: workspaceScope, rows: matches.episodes,
            navigationPending: catalogScroll.hasPendingNavigation)
        let inlineRecoveryID = inlinePositionRecoveryID
        return VStack(spacing: 0) {
            if !scrollsWithControls {
                header(find: find, matches: matches, suggestedSeason: suggestedSeason)
                Divider()
            }
            if !scrollsWithControls { catalogStatus }
            ScrollViewReader { reader in
                ScrollView {
                    Color.clear.frame(height: 0).id(PlayerEpisodeCatalogScroll.Anchor.start).accessibilityHidden(true)
                    if inlineRecoveryID != nil {
                        selectionFeedback
                            .padding(.horizontal, 22).padding(.vertical, 10)
                            .id(PlayerEpisodeCatalogScroll.Anchor.positionRecovery)
                    }
                    if episodePresentation.retainsAVPlayer {
                        PlayerExpandedEpisodeNotice().padding(.horizontal, 22).padding(.vertical, 10)
                    }
                    if scrollsWithControls {
                        catalogStatus
                        if let episode = openingShortcutEpisode {
                            let history = catalogHistory(for: episode)
                            let choice = catalogChoice(for: history)
                            PlayerEpisodeOpeningShortcut(episode: episode, history: history,
                                isPlaybackReady: canUseCatalogPlayback, offersStartFromBeginning: offersStartFromBeginning) {
                                activateOpeningShortcut(episode, choice: choice, shownHistory: history)
                            }
                            .disabled(resolvingEpisode != nil)
                            .padding(.horizontal, 22)
                        }
                        header(find: find, matches: matches, suggestedSeason: suggestedSeason)
                        Divider()
                    }
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if let otherSeasons { otherSeasonFinder(otherSeasons, search: activeOtherSearch) }
                        episodeList(matches, find: find, suggestsOtherSeason: suggestedSeason != nil,
                            canSearchOtherSeasons: otherSeasons != nil)
                    }
                    .scrollTargetLayout()
                    .padding(.horizontal, 22).padding(.bottom, 20)
                }
                .onScrollTargetVisibilityChange(idType: PlayerEpisodeCatalogScroll.Anchor.self, threshold: 0.12) { visible in
                    guard let workspaceScope, workspaceScope == catalogWorkspaceScope else { return }
                    catalogWorkspaceViewport.observeVisible(visible, rows: matches.episodes,
                        scope: workspaceScope, visit: workspaceVisit)
                }
                .onScrollGeometryChange(for: Bool?.self) { geometry in
                    let offset = geometry.contentOffset.y + geometry.contentInsets.top
                    guard geometry.containerSize.height > 0, offset.isFinite else { return nil }
                    return offset <= 1
                } action: { _, atTop in
                    guard let workspaceScope, workspaceScope == catalogWorkspaceScope else { return }
                    catalogWorkspaceViewport.observeTop(atTop, scope: workspaceScope, visit: workspaceVisit)
                }
                .onScrollPhaseChange { _, phase in
                    guard catalogWorkspaceViewport.owns(workspaceVisit), workspaceScope == catalogWorkspaceScope,
                          !showsSavedEpisodes else { return }
                    if phase == .tracking || phase == .interacting { takeCatalogScrollControl() }
                }
                .task(id: workspaceReturn) {
                    guard let workspaceReturn, let workspaceScope else { return }
                    await Task.yield()
                    guard !Task.isCancelled, inlinePositionRecoveryID == nil, workspaceScope == catalogWorkspaceScope else { return }
                    let rows = model.catalogMatches(workspaceScope.query, hidingWatched: workspaceScope.hidesWatched).episodes
                    guard catalogWorkspaceViewport.takeReturn(workspaceReturn, scope: workspaceScope, rows: rows,
                        navigationPending: catalogScroll.hasPendingNavigation) else { return }
                    var transaction = Transaction(animation: nil)
                    transaction.disablesAnimations = true
                    withTransaction(transaction) { reader.scrollTo(workspaceReturn.anchor, anchor: .top) }
                }
                .task(id: inlineRecoveryID) {
                    guard let inlineRecoveryID else { return }
                    await Task.yield()
                    guard !Task.isCancelled, inlinePositionRecoveryID == inlineRecoveryID else { return }
                    var transaction = Transaction(animation: nil)
                    transaction.disablesAnimations = true
                    withTransaction(transaction) { reader.scrollTo(PlayerEpisodeCatalogScroll.Anchor.positionRecovery, anchor: .top) }
                }
                .task(id: command) {
                    guard let command else { return }
                    await Task.yield()
                    guard !Task.isCancelled, pendingCatalogScroll == command, catalogScroll.consume(command) else { return }
                    if let anchor = command.anchor {
                        var transaction = Transaction(animation: nil)
                        transaction.disablesAnimations = true
                        withTransaction(transaction) { reader.scrollTo(anchor, anchor: .top) }
                    }
                    #if DEBUG && targetEnvironment(simulator)
                    if FunctionalSimulatorQA.isEnabled, QARuntimeOptions.playerAutoOpenMenu == "episodes" {
                        let targetID: String? = if case .episode(let id)? = command.anchor { id } else { nil }
                        let target = model.episodes.first(where: { $0.id == targetID })?.episodeNumber
                        PlaybackTrace.emit("QA episode browser positioned season=\(model.selectedSeason ?? -1) episode=\(model.playingEpisode?.episodeNumber ?? -1) rows=\(model.episodes.count) target=\(target ?? -1) shortcut=\(openingShortcutEpisode?.episodeNumber ?? -1)")
                    }
                    #endif
                }
            }
            if inlineRecoveryID == nil, resolvingEpisode != nil || selectionFailure != nil {
                Divider()
                selectionFeedback
                    .padding(.horizontal, 22)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        // The browse action must not restart if its result row scrolls away.
        .task(id: activeOtherSearch?.batch?.id) {
            guard let search = activeOtherSearch, let batch = search.batch else { return }
            let outcome = await model.searchOtherSeasons(search, batch: batch) {
                resolvingEpisode == nil && matchingOtherSeasonSearch(search)?.batch == batch
            }
            guard !Task.isCancelled, var current = matchingOtherSeasonSearch(search), current.batch == batch else { return }
            current.finish(batch, with: outcome)
            otherSeasonSearch = current
        }
    }

    @ViewBuilder private var catalogStatus: some View {
        if includesProgress, model.phase == .loaded, model.historyAvailability != .confirmed {
            PlayerEpisodeProgressNotice(availability: model.seasonRefresh == .checking ? .checking : model.historyAvailability,
                offersStartFromBeginning: offersStartFromBeginning, onRetry: retryProgress)
                .padding(.horizontal, 22)
                .padding(.vertical, 8)
        } else if model.phase == .loaded, model.isCheckingPlayingEpisode, !model.episodes.isEmpty {
            PlayerEpisodeIdentityNotice()
                .padding(.horizontal, 22)
                .padding(.vertical, 8)
        }
    }

    private func selectWorkspace(_ option: PlayerEpisodeWorkspace) {
        guard allowsOnlineCatalog, option != workspace else { return }
        let scope = catalogWorkspaceScope
        let rows = scope.map { model.catalogMatches($0.query, hidingWatched: $0.hidesWatched).episodes } ?? []
        catalogWorkspaceViewport.switchWorkspace(toCatalog: option == .catalog, scope: scope, rows: rows,
            navigationPending: catalogScroll.hasPendingNavigation)
        // Downloads is a separate workspace. Keep the episode search and
        // watched filter ready for the return to this season.
        seasonTask?.cancel()
        progressRetryID = nil
        otherSeasonSearch = nil
        cancelSelection()
        if model.suspendCatalog() { catalogScroll.takeControl() }
        selectionFailure = nil
        workspace = option
    }

    private func header(find: PlayerEpisodeFindQuery, matches: PlayerEpisodeBrowserModel.CatalogMatches,
                        suggestedSeason: Season?) -> some View {
        let matchCount = matches.episodes.count
        let showsWatchFilter = !matches.hasOnlyHiddenWatchedMatches
        return VStack(alignment: .leading, spacing: 12) {
            PlayerEpisodeGuideHeading(title: title, playing: model.playingLabel(fallbackTitle: currentEpisodeTitle),
                goToPlaying: model.jumpToPlayingSeason.map { season in { jumpToPlaying(season) } })
            if let target = missingFoundEpisode {
                PlayerEpisodeCatalogFailureNotice(season: nil,
                    message: "Season \(target.coordinate.season), Episode \(target.coordinate.episode) no longer matches the listed episode. Nothing started playing.",
                    heading: "Episode Not Found") {
                    guard missingFoundEpisode == target, resolvingEpisode == nil else { return }
                    reload()
                }
                .disabled(resolvingEpisode != nil || model.seasonRefresh == .checking)
            } else if let target = missingPreviousTarget {
                PlayerEpisodePreviousRecovery(season: model.selectedCatalogSeason?.name ?? "Season \(target.season)",
                    refresh: model.seasonRefresh, requiresSeasonReview: model.requiresSeasonIndexReview(for: target)) {
                    guard missingPreviousTarget == target, resolvingEpisode == nil else { return }
                    if model.requiresSeasonIndexReview(for: target) {
                        seasonTask?.cancel()
                        seasonTask = Task {
                            catalogScroll.navigate(to: .previous(target), season: target.season)
                            await model.load()
                        }
                    } else {
                        reload()
                    }
                }
                .disabled(resolvingEpisode != nil)
            } else if let target = nextSeasonGuideTarget {
                PlayerEpisodeNextSeasonCard(target: target) {
                    guard nextSeasonGuideTarget == target, resolvingEpisode == nil else { return }
                    selectSeason(target.coordinate.season, position: .nextSeason(target))
                }
                .disabled(resolvingEpisode != nil)
            } else if let target = missingNextSeasonTarget {
                PlayerEpisodeNextSeasonRefreshNotice(label: target.shortLabel, refresh: model.seasonRefresh) {
                    guard missingNextSeasonTarget == target, resolvingEpisode == nil else { return }
                    reload()
                }
                .disabled(resolvingEpisode != nil)
            }
            EpisodeSeasonNavigator(seasons: model.seasons, selectedNumber: model.selectedSeason,
                accessibilityID: "player.episodes.season", onSelect: { selectSeason($0) })
            if showsFinder {
                PlayerEpisodeFinder(text: $findText, seasonLabel: seasonLabel,
                    matchCount: model.phase == .loaded && find.isActive && matchCount > 0 ? matchCount : nil,
                    suggestedSeason: suggestedSeason, onShowSeason: selectSeasonFromFinder, onClose: closeFinder)
                    .disabled(resolvingEpisode != nil)
                    .id(PlayerEpisodeCatalogScroll.Anchor.finder)
                if showsWatchFilter { watchFilterButton }
            } else if model.canFindEpisodes {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: VPSpace.tight) {
                        previousEpisodeButton
                        openFinderButton
                        if showsWatchFilter { watchFilterButton }
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: VPSpace.tight) {
                        previousEpisodeButton
                        openFinderButton
                        if showsWatchFilter { watchFilterButton }
                    }
                }
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var openFinderButton: some View {
        Button {
            takeCatalogScrollControl()
            showsFinder = true
        } label: {
            Label("Find Episode", systemImage: "magnifyingglass")
                .frame(minHeight: VPSpace.minTapTarget)
        }
        .buttonStyle(.bordered)
        .disabled(resolvingEpisode != nil)
        .accessibilityIdentifier("player.episodes.find.open")
    }

    @ViewBuilder private var watchFilterButton: some View {
        if includesProgress, model.includesProgress, model.phase == .loaded, !model.episodes.isEmpty {
            PlayerEpisodeWatchFilterButton(isHidingWatched: isHidingWatched) {
                if isHidingWatched {
                    revealWatched()
                } else if model.canFilterWatchedEpisodes {
                    takeCatalogScrollControl()
                    hidingWatchedSeason = model.selectedSeason
                }
            }
            .disabled(resolvingEpisode != nil || !model.canFilterWatchedEpisodes)
        }
    }

    private func revealWatched() {
        takeCatalogScrollControl()
        hidingWatchedSeason = nil
    }

    private var seasonLabel: String {
        model.selectedCatalogSeason?.name ?? "Season"
    }

    private func closeFinder() {
        showsFinder = false
        findText = ""
        otherSeasonSearch = nil
        catalogWorkspaceViewport.cancelReturn()
    }

    private func selectSeasonFromFinder(_ season: Int) {
        guard showsFinder, resolvingEpisode == nil,
              model.seasonSuggestedByFinder(PlayerEpisodeFindQuery(findText))?.seasonNumber == season else { return }
        selectSeason(season, preservingFind: true)
    }

    private func otherSeasonSearchInput(for query: PlayerEpisodeFindQuery) -> EpisodeOtherSeasonSearch? {
        guard case .title(let words) = query, !words.isEmpty,
              showsFinder, !showsSavedEpisodes, !showsSources, allowsOnlineCatalog,
              !appState.isResettingAllData, !appState.isSwitchingYAWFViewingProfile else { return nil }
        return .init(scope: model.otherSeasonSearchScope(dataGeneration: appState.dataMutationGeneration), query: query)
    }

    private func matchingOtherSeasonSearch(_ candidate: EpisodeOtherSeasonSearch) -> EpisodeOtherSeasonSearch? {
        guard let current = otherSeasonSearch, current.scope == candidate.scope, current.query == candidate.query,
              let available = otherSeasonSearchInput(for: PlayerEpisodeFindQuery(findText)),
              available.scope == current.scope, available.query == current.query else { return nil }
        return current
    }

    private func beginOtherSeasonSearch(_ candidate: EpisodeOtherSeasonSearch, retrying: Bool = false) {
        guard resolvingEpisode == nil, let available = otherSeasonSearchInput(for: PlayerEpisodeFindQuery(findText)),
              available.scope == candidate.scope, available.query == candidate.query else { return }
        var search = matchingOtherSeasonSearch(candidate) ?? candidate
        search.beginBatch(retrying: retrying)
        otherSeasonSearch = search
    }

    private func otherSeasonFinder(_ candidate: EpisodeOtherSeasonSearch, search: EpisodeOtherSeasonSearch?) -> some View {
        EpisodeOtherSeasonFinder(search: search, onSearch: { beginOtherSeasonSearch(candidate) },
            onRetry: { beginOtherSeasonSearch(candidate, retrying: true) },
            onCancel: {
                guard let search, let batch = search.batch, var current = matchingOtherSeasonSearch(search),
                      current.batch == batch else { return }
                current.finish(batch, with: .abandoned)
                otherSeasonSearch = current
            }, onOpen: { selection in
                guard resolvingEpisode == nil, let search, matchingOtherSeasonSearch(search) == search else { return }
                switch selection {
                case .episode(let target):
                    guard search.contains(target) else { return }
                    selectSeason(target.coordinate.season, position: .foundEpisode(target))
                case .season(let season):
                    guard search.matches.contains(where: { $0.id == season }) else { return }
                    selectSeason(season, preservingFind: true)
                }
            }, accessibilityID: "player.episodes.find.otherSeasons")
            .disabled(resolvingEpisode != nil)
    }

    private func takeCatalogScrollControl() {
        catalogWorkspaceViewport.cancelReturn()
        let keepsShortcut = openingShortcutEpisode != nil
        catalogScroll.takeControl(keepingOpeningShortcut: keepsShortcut)
    }

    @ViewBuilder private var previousEpisodeButton: some View {
        if let target = model.previousEpisodeTarget {
            PlayerEpisodePreviousButton {
                guard !showsSavedEpisodes, resolvingEpisode == nil, model.previousEpisodeTarget == target,
                      model.seasonRefresh != .checking else { return }
                // The viewer is explicitly revisiting an earlier episode;
                // a watched filter must not hide the target card.
                hidingWatchedSeason = nil
                closeFinder()
                let position = PlayerEpisodeBrowserModel.CatalogPosition.previous(target)
                if model.selectedSeason == target.season {
                    catalogScroll.navigate(to: position, season: target.season)
                } else {
                    selectSeason(target.season, position: position)
                }
            }
            .disabled(resolvingEpisode != nil || model.seasonRefresh == .checking)
        }
    }

    @ViewBuilder
    private var selectionFeedback: some View {
        if case .changedPosition(let episode) = selectionFailure {
            let updated = resolvingEpisode == nil && canUseCatalogPlayback ? model.reviewedSelection(for: episode) : nil
            PlayerEpisodePositionChangedNotice(episodeLabel: episode.shortLabel, actionTitle: updated?.actionTitle) {
                if let updated { select(updated) }
            }
        } else if case .opening(let failed, let message) = selectionFailure {
            PlayerEpisodeSelectionFailureView(message: message, episodeLabel: failed.episode.shortLabel,
                onRetry: { select(failed) }, onChooseSources: {
                    openSources(failed.episode, choice: failed.choice, shownHistory: failed.shownHistory)
                })
        } else if let resolvingEpisode {
            VStack(alignment: .leading, spacing: 8) {
                ProgressView("Opening \(resolvingEpisode.shortLabel)…")
                Button("Cancel Search") { cancelSelection() }
            }
        }
    }

    @ViewBuilder
    private func episodeList(_ matches: PlayerEpisodeBrowserModel.CatalogMatches,
                             find: PlayerEpisodeFindQuery, suggestsOtherSeason: Bool, canSearchOtherSeasons: Bool) -> some View {
        switch model.phase {
        case .loading:
            if model.isCheckingPlayingEpisode, model.selectedSeason == nil, !model.seasons.isEmpty {
                PlayerEpisodeIdentityNotice()
                    .padding(.vertical, 12)
            } else {
                ProgressView("Loading episodes…").padding(.vertical, 12)
            }
        case .failed(let message):
            PlayerEpisodeCatalogFailureNotice(season: model.selectedCatalogSeason?.name,
                message: message, onRetry: reload)
        case .loaded:
            if !model.conflictingEpisodeNumbers.isEmpty {
                PlayerEpisodeCatalogConflictNotice(numbers: model.conflictingEpisodeNumbers,
                    refresh: model.seasonRefresh, onRefresh: reload)
                    .disabled(resolvingEpisode != nil)
            }
            if matches.hasOnlyHiddenWatchedMatches {
                PlayerEpisodeWatchFilterEmpty(isFinding: find.isActive, onShowWatched: revealWatched)
                    .disabled(resolvingEpisode != nil)
            } else if matches.episodes.isEmpty, find.isActive {
                ContentUnavailableView(suggestsOtherSeason ? "Search Another Season"
                    : canSearchOtherSeasons ? "No Matches in This Season" : "No Matching Episodes",
                    systemImage: "magnifyingglass",
                    description: Text(suggestsOtherSeason ? "Choose the suggested season above to check its guide."
                        : canSearchOtherSeasons ? "Search other seasons or try a different title."
                        : "Try a different episode number or title, or clear your search."))
                    .accessibilityIdentifier("player.episodes.find.empty")
            } else if model.episodes.isEmpty {
                if model.conflictingEpisodeNumbers.isEmpty {
                    ContentUnavailableView("No Episodes Available", systemImage: "rectangle.stack",
                        description: Text("No episode information is available for this season."))
                    if missingNextSeasonTarget == nil, missingPreviousTarget == nil, missingFoundEpisode == nil {
                        Button("Refresh Episodes") { reload() }
                    }
                }
            } else {
                let playingID = model.playingEpisode?.id
                ForEach(matches.episodes) { episode in
                    episodeRow(episode, current: episode.id == playingID)
                        .id(PlayerEpisodeCatalogScroll.Anchor.episode(episode.id))
                }
            }
        }
    }

    private func episodeRow(_ episode: Episode, current: Bool) -> some View {
        let history = catalogHistory(for: episode)
        let choice = catalogChoice(for: history)
        return PlayerEpisodeCatalogCard(episode: episode, history: history, current: current,
            seriesBackdropURL: seriesBackdropURL, seriesPosterURL: seriesPosterURL,
            isOpeningEpisode: resolvingEpisode != nil,
            isPlaybackReady: canUseCatalogPlayback,
            offersStartFromBeginning: offersStartFromBeginning,
            onPlay: { select(.init(episode: episode, choice: choice, shownHistory: history)) },
            onRestart: { select(.init(episode: episode, choice: .startOver, shownHistory: history)) },
            onSources: { openSources(episode, choice: PlayerEpisodeBrowserModel.playbackChoice(history), shownHistory: history) })
    }

    private func reload() {
        guard model.phase != .loading, model.seasonRefresh != .checking else { return }
        progressRetryID = nil
        seasonTask?.cancel()
        seasonTask = Task {
            if case .previous(let target) = catalogScroll.position, model.previousEpisodeTarget == target,
               model.selectedSeason == target.season, model.previousEpisode(for: target) == nil {
                catalogScroll.navigate(to: .previous(target), season: target.season)
            }
            if let target = missingFoundEpisode {
                catalogScroll.navigate(to: .foundEpisode(target), season: target.coordinate.season)
            }
            await model.retryEpisodes()
        }
    }

    private func jumpToPlaying(_ season: Int) {
        guard model.jumpToPlayingSeason == season else { return }
        closeFinder()
        let position = PlayerEpisodeBrowserModel.CatalogPosition.playing(season: season, requestID: UUID())
        if model.selectedSeason == season {
            catalogScroll.navigate(to: position, season: season)
        } else {
            selectSeason(season, position: position)
        }
    }

    private func retryProgress() {
        guard progressRetryID == nil, includesProgress, !showsSavedEpisodes, model.historyAvailability == .unavailable,
              model.seasonRefresh != .checking else { return }
        progressRetryID = UUID()
    }

    private func selectSeason(_ season: Int, preservingFind: Bool = false,
                              position: PlayerEpisodeBrowserModel.CatalogPosition = .seasonBeginning) {
        catalogWorkspaceViewport.cancelReturn()
        otherSeasonSearch = nil
        if model.selectedSeason != season { hidingWatchedSeason = nil }
        if case .nextSeason = position { hidingWatchedSeason = nil }
        if !preservingFind { closeFinder() }
        catalogScroll.navigate(to: position, season: season, preservingFind: preservingFind)
        cancelSelection(); selectionFailure = nil
        progressRetryID = nil
        seasonTask?.cancel()
        seasonTask = Task { await model.selectSeason(season) }
    }

    private func cancelSelection() {
        selectionID = nil; selectionTask?.cancel(); selectionTask = nil; resolvingEpisode = nil
    }

    private func activateOpeningShortcut(_ episode: Episode, choice: PlayerResumeChoice, shownHistory: WatchHistory?) {
        guard openingShortcutEpisode?.id == episode.id else { return }
        select(.init(episode: episode, choice: choice, shownHistory: shownHistory))
    }

    #if DEBUG && targetEnvironment(simulator)
    private func runQAPickerChoiceIfRequested() async {
        guard FunctionalSimulatorQA.isEnabled, QARuntimeOptions.playerAutoOpenMenu == "episodes", workspace == .catalog,
              canUseCatalogPlayback,
              let action = ProcessInfo.processInfo.environment["VPSTUDIO_QA_PLAYER_EPISODE_PICKER_ACTION"],
              ["resume", "restart", "sources"].contains(action),
              let number = Int(ProcessInfo.processInfo.environment["VPSTUDIO_QA_PLAYER_EPISODE_PICKER_TARGET"] ?? "") else { return }
        do { try await Task.sleep(for: .seconds(7)) } catch { return }
        guard !Task.isCancelled, workspace == .catalog,
              let episode = model.episodes.first(where: { $0.episodeNumber == number }),
              PlayerEpisodeBrowserModel.offersRestart(catalogHistory(for: episode)) else { return }
        PlaybackTrace.emit("QA episode picker requested \(action) \(episode.shortLabel)")
        if action == "sources", FunctionalSimulatorQA.verifiesEpisodeSourceCancellation
            || FunctionalSimulatorQA.verifiesEpisodeSourceAdmission {
            openSources(episode, choice: .resume, shownHistory: catalogHistory(for: episode))
        } else if action == "resume", openingShortcutEpisode?.id == episode.id {
            PlaybackTrace.emit("QA episode picker used opening shortcut \(episode.shortLabel)")
            activateOpeningShortcut(episode, choice: .resume, shownHistory: catalogHistory(for: episode))
        } else if action != "sources" {
            select(.init(episode: episode, choice: action == "restart" ? .startOver : .resume,
                         shownHistory: catalogHistory(for: episode)))
        }
    }
    #endif

    private func select(_ selection: PlayerEpisodeCatalogSelection) {
        // Honor the action the viewer actually saw. A late progress update
        // cannot reinterpret Start from Beginning as Resume, or vice versa.
        let episode = selection.episode, choice = selection.choice
        guard !showsSavedEpisodes, resolvingEpisode == nil, includesProgress == model.includesProgress,
              model.canChooseCatalogEpisode(episode, choice: choice) else { return }
        takeCatalogScrollControl()
        cancelSelection()
        let id = UUID(); selectionID = id
        selectionFailure = nil; resolvingEpisode = episode
        selectionTask = Task { @MainActor in
            defer { if selectionID == id { resolvingEpisode = nil; selectionTask = nil } }
            do { try await onSelect(episode, choice, .catalog(shownHistory: selection.shownHistory)) }
            catch is CancellationError { }
            catch ContinueWatchingResumeError.checkpointChanged {
                guard selectionID == id, !Task.isCancelled else { return }
                selectionFailure = .changedPosition(episode)
                await model.refreshHistory()
            }
            catch {
                guard selectionID == id, !Task.isCancelled else { return }
                selectionFailure = .opening(selection, PlayerViewStatePolicy.userVisibleErrorDescription(error.localizedDescription))
            }
        }
    }

    private func openSources(_ episode: Episode, choice: PlayerResumeChoice, shownHistory: WatchHistory?) {
        guard canUseCatalogPlayback, model.canChooseCatalogEpisode(episode) else { return }
        cancelSelection()
        selectionFailure = nil
        sourceEpisode = episode; sourceChoice = choice
        sourceRequiresSavedPosition = PlayerEpisodeBrowserModel.offersRestart(shownHistory)
        showsSources = true
    }
}

struct PlayerEpisodeGuideHeading: View {
    let title: String
    let playing: String?
    let goToPlaying: (() -> Void)?
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let layout = textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: VPSpace.tight))
            : AnyLayout(HStackLayout(alignment: .center, spacing: VPSpace.normal))
        layout {
            VStack(alignment: .leading, spacing: VPSpace.micro) {
                Text(title)
                    .font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                if let playing {
                    Label("Playing \(playing)", systemImage: "play.fill")
                        .font(.callout)
                        .foregroundStyle(VPColor.textSecondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            if let goToPlaying {
                Button(action: goToPlaying) {
                    Label("Go to Playing", systemImage: "location")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .accessibilityIdentifier("player.episodes.goToPlaying")
            }
        }
    }
}

struct PlayerEpisodeCatalogFailureNotice: View {
    let season: String?
    let message: String
    var heading: String?
    let onRetry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            Label(heading ?? season.map { "Couldn’t load \($0)" } ?? "Couldn’t load episodes",
                systemImage: "exclamationmark.circle")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(VPColor.textSecondary)
            Button(action: onRetry) { Label("Retry", systemImage: "arrow.clockwise") }
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .accessibilityLabel(season.map { "Retry \($0)" } ?? "Retry Episodes")
                .accessibilityIdentifier("player.episodes.retry")
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(VPSpace.normal)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(.rest, cornerRadius: VPRadius.control)
    }
}

struct PlayerEpisodeCatalogConflictNotice: View {
    let numbers: [Int]
    let refresh: PlayerEpisodeBrowserModel.SeasonRefresh
    let onRefresh: () -> Void

    private var affectedEpisodes: String {
        let labels = numbers.prefix(3).map(String.init).joined(separator: ", ")
        if numbers.count == 1 { return "Episode \(labels) isn’t listed while its details disagree." }
        if numbers.count > 3 { return "Episodes \(labels) and \(numbers.count - 3) more aren’t listed." }
        return "Episodes \(labels) aren’t listed while their details disagree."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            Label("Some episode details couldn’t be verified", systemImage: "exclamationmark.circle")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text(affectedEpisodes)
                .font(.callout)
                .foregroundStyle(VPColor.textSecondary)
            if case .failed(let message) = refresh {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(VPColor.textSecondary)
            }
            if refresh == .checking {
                InlineLoadingStatusView(title: "Checking episodes…")
            } else {
                Button(action: onRefresh) {
                    Label("Refresh Episodes", systemImage: "arrow.clockwise")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .accessibilityHint("Checks the guide without changing what’s playing.")
                .accessibilityIdentifier("player.episodes.refreshConflicts")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(VPSpace.normal)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(.rest, cornerRadius: VPRadius.control)
        .accessibilityIdentifier("player.episodes.conflicts")
    }
}

struct PlayerEpisodePreviousButton: View {
    var isSaved = false
    let onReveal: () -> Void

    var body: some View {
        Button(action: onReveal) {
            Label(isSaved ? "Previous Saved Episode" : "Previous Episode", systemImage: "chevron.left")
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: VPSpace.minTapTarget)
        }
        .buttonStyle(VPButtonStyle(kind: .secondary))
        .accessibilityHint(isSaved
            ? "Shows the previous episode’s downloads and clears any search. Playback won’t change."
            : "Reveals the episode in the guide without changing playback.")
        .accessibilityIdentifier(isSaved ? "player.episodes.saved.previous" : "player.episodes.previous")
    }
}

struct PlayerEpisodePreviousRecovery: View {
    let season: String
    let refresh: PlayerEpisodeBrowserModel.SeasonRefresh
    var requiresSeasonReview = false
    let onRefresh: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            Label("Previous episode couldn’t be verified", systemImage: "info.circle")
                .font(.callout.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text(requiresSeasonReview
                ? "The guide lists different episode totals. Check the season list again."
                : "Check \(season) again. What’s playing won’t change.")
                .font(.callout)
                .foregroundStyle(VPColor.textSecondary)
            if case .failed(let message) = refresh {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(VPColor.textSecondary)
            }
            if refresh == .checking {
                InlineLoadingStatusView(title: "Checking episodes…")
            } else {
                Button(action: onRefresh) {
                    Label(requiresSeasonReview ? "Check Season List" : "Refresh Episodes", systemImage: "arrow.clockwise")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .accessibilityIdentifier("player.episodes.retryPrevious")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("player.episodes.previousUnavailable")
    }
}

struct PlayerEpisodeNextSeasonRefreshNotice: View {
    let label: String
    let refresh: PlayerEpisodeBrowserModel.SeasonRefresh
    let onCheck: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            Label("The guide doesn’t show \(label) yet.", systemImage: "info.circle")
                .font(.callout.weight(.semibold))
            if case .failed(let message) = refresh {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(VPColor.textSecondary)
            }
            if refresh == .checking {
                InlineLoadingStatusView(title: "Checking this season…")
            } else {
                Button(action: onCheck) {
                    Label("Check Season Again", systemImage: "arrow.clockwise")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .accessibilityHint("Checks this season’s episode guide without changing playback.")
                .accessibilityIdentifier("player.episodes.recheckNextSeason")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct PlayerEpisodeIdentityNotice: View {
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: VPSpace.tight) {
            ProgressView().controlSize(.small).accessibilityHidden(true)
            Text("Checking which episode is playing…")
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("player.episodes.identity.checking")
    }
}

struct PlayerEpisodeProgressNotice: View {
    let availability: PlayerEpisodeBrowserModel.HistoryAvailability
    var offersStartFromBeginning = false
    let onRetry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            switch availability {
            case .checking:
                Label("Checking saved positions…", systemImage: "clock")
            case .unavailable:
                Label(offersStartFromBeginning
                    ? "Couldn’t check saved positions. Retry to resume, or start from the beginning."
                    : "Couldn’t check saved positions. Retry to play or choose sources.", systemImage: "exclamationmark.circle")
                Button("Retry Progress", systemImage: "arrow.clockwise", action: onRetry)
                    .buttonStyle(VPButtonStyle(kind: .secondary))
                    .accessibilityIdentifier("player.episodes.retryProgress")
            case .confirmed:
                EmptyView()
            }
        }
        .font(.callout)
        .foregroundStyle(VPColor.textSecondary)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct PlayerEpisodePositionChangedNotice: View {
    let episodeLabel: String
    let actionTitle: String?
    let onChooseUpdated: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            Label("Saved position changed", systemImage: "clock.arrow.circlepath")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text("\(episodeLabel) · Your current video is still open.")
                .font(.callout)
                .foregroundStyle(VPColor.textSecondary)
            if let actionTitle {
                Button(action: onChooseUpdated) {
                    Label(actionTitle, systemImage: "play.fill")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .buttonStyle(VPButtonStyle(kind: .primary))
                .accessibilityLabel("\(actionTitle), \(episodeLabel)")
                .accessibilityIdentifier("player.episodes.updatedPosition")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct PlayerEpisodeSelectionFailureView: View {
    let message: String
    let episodeLabel: String?
    var onRetry: (() -> Void)?
    var onChooseSources: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text(episodeLabel.map { "Couldn’t open \($0)" } ?? "Saved position changed")
                    .font(.headline)
                Text(message).font(.callout).foregroundStyle(VPColor.textSecondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            if let episodeLabel, let onRetry, let onChooseSources {
                FlowLayout(spacing: 8) {
                    Button("Retry \(episodeLabel)", systemImage: "arrow.clockwise", action: onRetry)
                        .buttonStyle(VPButtonStyle(kind: .primary))
                    Button("Choose Sources", action: onChooseSources)
                        .buttonStyle(VPButtonStyle(kind: .secondary))
                        .accessibilityIdentifier("player.episodes.sources")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A single next action before the scrolling guide controls, so even a
/// short player tool or an accessibility layout doesn't hide playback.
struct PlayerEpisodeOpeningShortcut: View {
    let episode: Episode
    let history: WatchHistory?
    var isPlaybackReady = true
    var offersStartFromBeginning = false
    let onPlay: () -> Void

    private var title: String {
        PlayerMetadataTextPolicy.text(episode.title, limit: 180) ?? "Episode \(episode.episodeNumber)"
    }

    private var action: String {
        if offersStartFromBeginning { return "Start from Beginning" }
        if !isPlaybackReady { return "Saved position not checked" }
        if PlayerEpisodeBrowserModel.offersRestart(history),
           let position = PlayerEpisodeBrowserModel.status(history) { return position }
        return PlayerEpisodeBrowserModel.primaryAction(history)
    }

    var body: some View {
        Button(action: onPlay) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Up Next · \(episode.shortLabel)").font(.caption.weight(.semibold))
                Text(title).font(.headline)
                Label(action, systemImage: "play.fill").font(.callout.weight(.semibold))
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, VPSpace.tight)
        }
        .buttonStyle(VPButtonStyle(kind: .primary))
        .disabled(!isPlaybackReady && !offersStartFromBeginning)
        .accessibilityLabel("\(action), \(episode.shortLabel), \(title)")
        .accessibilityHint("Opens the next episode in the player.")
        .accessibilityIdentifier("player.episodes.upNext")
    }
}

/// A readable episode card at both full window and compact player-tool widths.
/// Artwork and actions have independent space; controls never share the
/// thumbnail's narrow text column.
struct PlayerEpisodeCatalogCard: View {
    let episode: Episode
    let history: WatchHistory?
    let current: Bool
    let seriesBackdropURL: URL?
    var seriesPosterURL: URL? = nil
    var isOpeningEpisode = false
    var isPlaybackReady = true
    var offersStartFromBeginning = false
    let onPlay: () -> Void
    let onRestart: () -> Void
    let onSources: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var showsSynopsis = false

    private var showsArtwork: Bool {
        !dynamicTypeSize.isAccessibilitySize && (episode.stillURL != nil || seriesBackdropURL != nil || seriesPosterURL != nil)
    }

    private var progress: Double? {
        guard !current, let history, !history.isCompleted,
              history.progressPercent.isFinite, history.progressPercent > 0 else { return nil }
        return min(1, history.progressPercent)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: VPRadius.card)
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            HStack(alignment: .center, spacing: VPSpace.normal) {
                identity
                if showsArtwork { artwork }
            }
            if !showsArtwork, let progress {
                progressStrip(progress)
                    .frame(maxWidth: 152)
            }
            if !current { actions }
            if let overview = PlayerMetadataTextPolicy.text(episode.overview, limit: 420) {
                PlayerEpisodeSynopsis(text: overview, episodeLabel: episode.shortLabel, isExpanded: $showsSynopsis)
            }
        }
        .padding(VPSpace.normal)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            shape.fill(VPColor.contentPlane)
            shape.fill(VPColor.neutral.opacity(current ? 0.105 : 0.055))
            if current { shape.fill(VPColor.accent.opacity(0.07)) }
        }
        .overlay {
            shape.strokeBorder(current ? VPColor.accent.opacity(0.58) : VPColor.specularDim)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("player.episodes.card.\(episode.seasonNumber).\(episode.episodeNumber)")
    }

    private var identity: some View {
        VStack(alignment: .leading, spacing: 4) {
            let runtime = PlayerMetadataTextPolicy.runtime(episode.runtime)
            Text([episode.shortLabel, runtime.map(PlayerMetadataTextPolicy.runtimeLabel)]
                .compactMap { $0 }.joined(separator: "  ·  "))
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(VPColor.textSecondary)
            Text(PlayerMetadataTextPolicy.text(episode.title, limit: 180) ?? "Episode \(episode.episodeNumber)")
                .font(.title3.weight(.semibold))
                .foregroundStyle(VPColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if current {
                Label("Now Playing", systemImage: "play.fill")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(VPColor.accentLight)
            } else if let status = PlayerEpisodeBrowserModel.status(history, lastChecked: offersStartFromBeginning && !isPlaybackReady) {
                Text(status)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var artwork: some View {
        EpisodeLandscapeArtwork(episodeStillURL: episode.stillURL, seriesBackdropURL: seriesBackdropURL,
                                seriesPosterURL: seriesPosterURL) {
            VPColor.abyss.overlay {
                Image(systemName: "film").foregroundStyle(VPColor.textTertiary)
            }
        }
        .frame(width: 144, height: 81)
        .overlay(alignment: .bottom) {
            if let progress {
                progressStrip(progress).padding(6)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: VPRadius.chip))
    }

    private func progressStrip(_ progress: Double) -> some View {
        GeometryReader { geometry in
            Capsule().fill(.black.opacity(0.68))
                .overlay(alignment: .leading) {
                    Capsule().fill(VPColor.accentLight).frame(width: geometry.size.width * progress)
                }
        }
        .frame(height: 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Episode progress")
        .accessibilityValue(Text(progress, format: .percent.precision(.fractionLength(0))))
    }

    private var actions: some View {
        Group {
            if offersStartFromBeginning && !isPlaybackReady {
                primaryAction
            } else if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: VPSpace.tight) {
                    primaryAction
                    FlowLayout(spacing: VPSpace.tight) { secondaryActions }
                }
            } else {
                FlowLayout(spacing: VPSpace.tight) {
                    primaryAction
                    secondaryActions
                }
            }
        }
        .disabled(isOpeningEpisode || (!isPlaybackReady && !offersStartFromBeginning))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var primaryAction: some View {
        let action = offersStartFromBeginning && !isPlaybackReady
            ? "Start from Beginning" : PlayerEpisodeBrowserModel.primaryAction(history)
        return Button(action: onPlay) {
            Label(action, systemImage: "play.fill").fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(VPButtonStyle(kind: .primary))
        .accessibilityLabel("\(action) \(episode.shortLabel)")
        .accessibilityIdentifier("player.episodes.\(episode.seasonNumber).\(episode.episodeNumber)")
    }

    @ViewBuilder
    private var secondaryActions: some View {
        if PlayerEpisodeBrowserModel.offersRestart(history) {
            Button("Restart", action: onRestart)
                .buttonStyle(VPButtonStyle(kind: .tertiary))
                .accessibilityLabel("Play \(episode.shortLabel) from the beginning")
                .accessibilityIdentifier("player.episodes.restart.\(episode.seasonNumber).\(episode.episodeNumber)")
        }

        Button("Sources", action: onSources)
            .buttonStyle(VPButtonStyle(kind: .tertiary))
            .accessibilityLabel("Choose sources for \(episode.shortLabel)")
            .accessibilityIdentifier("player.episodes.actions.\(episode.seasonNumber).\(episode.episodeNumber)")
    }
}

struct PlayerEpisodeSynopsis: View {
    let text: String
    let episodeLabel: String
    @Binding var isExpanded: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.micro) {
            Button { isExpanded.toggle() } label: {
                Label(isExpanded ? "Hide Synopsis" : "Show Synopsis",
                      systemImage: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: VPSpace.minTapTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            #if os(visionOS)
            .hoverEffect(.highlight)
            #endif
            .accessibilityLabel("\(isExpanded ? "Hide" : "Show") synopsis for \(episodeLabel)")
            .accessibilityIdentifier("player.episodes.synopsis.\(episodeLabel)")
            if isExpanded {
                Text(text)
                    .font(.callout)
                    .foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct PlayerEpisodeSourcesView: View {
    /// The provider's own sentence when it is one, never its request: a
    /// description quoting a URL becomes the plain sentence, as on the title page.
    static func openingFailureMessage(providerDescription: String?) -> String {
        let fallback = "This source could not be opened. Try another source."
        guard let description = providerDescription?.trimmingCharacters(in: .whitespacesAndNewlines),
              !description.isEmpty, !description.contains("://") else { return fallback }
        return description
    }

    let episode: Episode
    let title: String
    let mediaID: String
    let imdbID: String?
    let tmdbID: Int?
    let appState: AppState
    let choice: PlayerResumeChoice
    let playsInAppleExpandedView: Bool
    let onSelect: (Episode, PlayerResumeChoice, PlayerEpisodeSelectionSource) async throws -> Void
    var includesProgress = true
    var requiresSavedPosition = false
    var onClose: (() -> Void)? = nil
    var closeAccessibilityLabel: String? = nil
    var ownsPage: () -> Bool = { true }
    @State private var model: DetailViewModel?
    @State private var playTask: Task<Void, Never>?
    @State private var playRequestID: UUID?
    @State private var isOpening = false
    @State private var openingID: TorrentResult.ID?
    @State private var openingAction: SourceRowPolicy.PlayAction?
    @State private var openingError: String?
    @State private var admissionError: PlayerEpisodeContinuationError?
    @State private var startsFromBeginning = false

    var body: some View {
        Group {
            if let model {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        PlayerEpisodeSourceHeading(episodeTitle: episode.displayTitle, isExpanded: playsInAppleExpandedView,
                            isNextRecovery: onClose != nil)
                        if includesProgress {
                            PlayerEpisodeSourceStartOptions(startsFromBeginning: $startsFromBeginning,
                                requiresSavedPosition: requiresSavedPosition)
                                .disabled(isOpening)
                        }
                        DetailTorrentsSection(viewModel: model, mediaType: .series, streamResultsAnchor: "episode-sources",
                            isPlayerOpening: $isOpening, playerOpeningError: $openingError, openingTorrentID: openingID,
                            openingTorrentAction: openingAction, showsSectionHeading: false, showsSelectedEpisode: false,
                            playbackContext: playsInAppleExpandedView ? .expandedEpisode : .playerEpisode,
                            onPlayTorrent: play)
                    }.padding(24)
                }
                .task { if ownsPage() { _ = await model.refreshSourceFilters() } }
            } else { ProgressView("Loading sources…") }
        }
        .safeAreaInset(edge: .top, spacing: 0) { admissionNotice }
        .navigationTitle(isOpening ? "Opening" : "Sources")
        #if !os(macOS)
        .navigationBarBackButtonHidden()
        #endif
        .modifier(VPBackGesture { leave($0) })
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                VPDismissButton(isOpening ? "Cancel Opening" : "Back", action: leave).buttonStyle(VPBarButtonStyle(isText: true))
                .accessibilityLabel(isOpening ? "Cancel Opening"
                    : closeAccessibilityLabel ?? (onClose == nil ? "Back to Episodes" : "Back to Tools"))
                .accessibilityIdentifier(isOpening ? "player.episodes.sources.cancelOpening" : "player.episodes.sources.close")
                .modifier(VPBackShortcut { leave($0) })
            }
            ToolbarItem(placement: .primaryAction) {
                if let model, !isOpening, model.sourceSearchFailure == nil {
                    Button("Search Again") {
                        guard ownsPage(), !isOpening else { return }
                        admissionError = nil
                        Task { if ownsPage() { await model.searchTorrents() } }
                    }.buttonStyle(VPBarButtonStyle(isText: true))
                    .disabled(isOpening || model.isLoading(.torrentSearch))
                }
            }
        }
        .task {
            guard model == nil, ownsPage(), !Task.isCancelled else { return }
            startsFromBeginning = choice == .startOver
            let vm: DetailViewModel
            #if DEBUG && targetEnvironment(simulator)
            vm = FunctionalSimulatorQA.episodeSourceSelectionModel(appState: appState) ?? DetailViewModel(appState: appState)
            #else
            vm = DetailViewModel(appState: appState)
            #endif
            vm.setPreviewContext(MediaPreview(id: imdbID ?? mediaID, type: .series, title: title, tmdbId: tmdbID,
                episodeId: episode.id, seasonNumber: episode.seasonNumber, episodeNumber: episode.episodeNumber))
            vm.mediaItem = MediaItem(id: mediaID, type: .series, title: title, tmdbId: tmdbID)
            vm.selectedSeason = episode.seasonNumber; vm.episodes = [episode]; vm.selectedEpisode = episode
            if onClose != nil { vm.torrentSearch.setPickerScope(readyOnly: true) }
            model = vm
            await vm.prepareEpisodeSourceSelection()
            #if DEBUG && targetEnvironment(simulator)
            if FunctionalSimulatorQA.verifiesEpisodeSourceCancellation {
                await exerciseCancellation(vm)
            } else if FunctionalSimulatorQA.verifiesEpisodeSourceAdmission {
                await exerciseRouteAdmission(vm)
            }
            #endif
        }
        .onChange(of: startsFromBeginning) { _, newValue in
            if newValue, admissionError?.offersManualRestart == true { admissionError = nil }
        }
        .onDisappear { cancelOpening(); model?.cancelInFlightWork() }
    }

    @ViewBuilder private var admissionNotice: some View {
        if let admissionError {
            let restart: (() -> Void)? = admissionError.offersManualRestart ? { useBeginningAfterResumeRefusal() } : nil
            PlayerEpisodeSourceAdmissionNotice(error: admissionError, onUseBeginning: restart,
                onDismiss: { self.admissionError = nil })
                .padding(.horizontal, 24)
                .padding(.vertical, 8)
        }
    }

    private func useBeginningAfterResumeRefusal() {
        guard ownsPage(), !isOpening, admissionError?.offersManualRestart == true else { return }
        startsFromBeginning = true
        admissionError = nil
    }

    /// Back from the sources of an episode: the button, VoiceOver's escape and Command-[.
    private func leave(_ dismiss: DismissAction) {
        if isOpening { cancelOpening() }
        else if let onClose { onClose() }
        else { dismiss() }
    }

    private func cancelOpening() {
        playRequestID = nil
        playTask?.cancel()
        playTask = nil
        isOpening = false
        openingID = nil
        openingAction = nil
        openingError = nil
        admissionError = nil
    }

    private func play(_ torrent: TorrentResult, action: SourceRowPolicy.PlayAction) {
        guard let model, !isOpening, ownsPage() else { return }
        let request = UUID()
        let usesSavedPosition = !startsFromBeginning && (includesProgress || requiresSavedPosition)
        let requestedStart: PlayerResumeChoice = usesSavedPosition ? .resume : .startOver
        let choice = model.torrentSearch.manualChoice(for: torrent)
        let reportUnsupportedReadyFile = action.intent == .readyOnly
            ? model.resolvedReadyFileRejectionHandler(for: torrent, requiresAppleExpanded: playsInAppleExpandedView) : nil
        playRequestID = request
        isOpening = true; openingID = torrent.id; openingAction = action; openingError = nil
        admissionError = nil
        playTask = Task { @MainActor in
            defer {
                if playRequestID == request {
                    playRequestID = nil; isOpening = false; playTask = nil
                }
            }
            func ownsOpening() -> Bool { !Task.isCancelled && playRequestID == request && ownsPage() }
            guard ownsOpening() else { return }
            let source = await model.resolveManualPlaybackSource(torrent: torrent, intent: action.intent, choice: choice,
                preferringReadyFile: requestedStart == .startOver ? model.torrentSearch.readyFilePreference() : nil)
            guard ownsOpening() else { return }
            switch source {
            case .ready(let stream):
                do { try await onSelect(episode, requestedStart, .stream(stream, requiresSavedPosition: requiresSavedPosition)) }
                catch is CancellationError { }
                catch let error as PlayerEpisodeContinuationError where error.isManualSourceAdmissionFailure {
                    guard ownsOpening() else { return }
                    // A resolved but incompatible file is not a link failure.
                    // Leave the alternatives available without offering a
                    // transfer retry for a file the selected player refused.
                    if let mode = error.resolvedFileRejectionMode {
                        reportUnsupportedReadyFile?(stream, mode)
                    }
                    openingID = nil
                    openingAction = nil
                    admissionError = error
                }
                catch { if ownsOpening() { openingError = PlayerViewStatePolicy.userVisibleErrorDescription(error.localizedDescription) } }
            case .readyLinkTimedOut:
                openingError = PlayerEpisodeContinuationError.readyLinkTimedOut.errorDescription
            case .failed:
                openingError = Self.openingFailureMessage(providerDescription: model.error?.errorDescription)
                // This row now shows the outcome; leave nothing behind that
                // another surface could show with the provider's request in it.
                model.error = nil
            case .superseded:
                return
            }
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    private func waitForQASourceMarker(_ marker: String) async -> Bool {
        let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("QA", isDirectory: true)
        let deadline = ContinuousClock.now + .seconds(18)
        while !Task.isCancelled, ownsPage(), ContinuousClock.now < deadline {
            if FileManager.default.fileExists(atPath: directory.appendingPathComponent(marker).path) { return true }
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return false }
        }
        return false
    }

    private func exerciseCancellation(_ model: DetailViewModel) async {
        guard let row = model.torrentSearch.results.first(where: { SourceRowPolicy.primaryPlayAction(for: $0) == .play }) else { return }
        PlaybackTrace.emit("QA in-player episode source ready \(episode.shortLabel)")
        guard await waitForQASourceMarker("open-episode-source") else { return }
        play(row, action: .play)
        guard await waitForQASourceMarker("cancel-episode-source"), isOpening else { return }
        cancelOpening()
        PlaybackTrace.emit("QA in-player source cancelled without dismissing")
        guard await waitForQASourceMarker("retry-episode-source"), !isOpening else { return }
        startsFromBeginning = true
        play(row, action: .play)
    }

    private func exerciseRouteAdmission(_ model: DetailViewModel) async {
        func row(_ title: String) -> TorrentResult? {
            model.torrentSearch.results.first { $0.title == title && SourceRowPolicy.primaryPlayAction(for: $0) == .play }
        }
        guard let first = row("First edition"), let alternate = row("Alternate edition") else { return }
        PlaybackTrace.emit("QA in-player episode source ready \(episode.shortLabel)")
        guard await waitForQASourceMarker("open-episode-source") else { return }
        play(first, action: .play)
        if ProcessInfo.processInfo.environment["VPSTUDIO_QA_REVIEW_REJECTED_EPISODE_SOURCE"] == "1" {
            let state = model.torrentSearch
            guard await waitForQASourceMarker("review-all-episode-sources"), !isOpening, admissionError != nil,
                  state.pickerFilters.instantOnly, state.matchingBlockedReadyCount == 1, state.results.map(\.id) == [alternate.id]
            else { return }
            state.setPickerScope(readyOnly: false)
            guard state.results.contains(where: { $0.id == first.id }), state.matchingInstantCount == 1 else { return }
            PlaybackTrace.emit("QA episode Sources All includes one blocked resolved file")
            guard await waitForQASourceMarker("restore-ready-episode-sources"), !isOpening else { return }
            state.setPickerScope(readyOnly: true)
            guard state.results.map(\.id) == [alternate.id] else { return }
            PlaybackTrace.emit("QA episode Sources Ready retains only the alternate")
        }
        guard await waitForQASourceMarker("retry-episode-source"), !isOpening, admissionError != nil else { return }
        startsFromBeginning = true
        play(alternate, action: .play)
    }
    #endif
}

struct PlayerEpisodeSourceAdmissionNotice: View {
    let error: PlayerEpisodeContinuationError
    let onUseBeginning: (() -> Void)?
    let onDismiss: () -> Void
    @Environment(\.dynamicTypeSize) private var textSize

    private var message: String {
        switch error {
        case .resumeNeedsMatchingVersion: "Choose the saved version to resume."
        case .resumePositionUnavailable: "Your saved position is no longer available."
        case .sourceUnavailableInExpandedView: "This version can’t play in Expanded. Choose another."
        default: error.localizedDescription
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            if textSize.isAccessibilitySize {
                // Keep the failure visible without budgeting a separate
                // full-height row for the dismiss target.
                HStack(alignment: .top, spacing: VPSpace.tight) {
                    warningLabel.frame(maxWidth: .infinity, alignment: .leading)
                    dismissButton
                }
                useBeginningButton
            } else {
                warningLabel
                FlowLayout(spacing: VPSpace.tight, wrapsWideItems: true) {
                    useBeginningButton
                    dismissButton
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(VPColor.warning.opacity(0.12), in: RoundedRectangle(cornerRadius: VPRadius.chip, style: .continuous))
        .accessibilityIdentifier("player.episodes.sources.admissionError")
    }

    private var warningLabel: some View {
        Label(message, systemImage: "exclamationmark.circle")
            .font(.callout)
            .foregroundStyle(VPColor.warning)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var useBeginningButton: some View {
        if error.offersManualRestart, let onUseBeginning {
            Button(action: onUseBeginning) {
                Label("Start from Beginning", systemImage: "backward.end")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(VPButtonStyle(kind: .secondary))
            .accessibilityHint("Sets the start position for the next source you choose. Does not start playback.")
            .accessibilityIdentifier("player.episodes.sources.admission.useBeginning")
        }
    }

    private var dismissButton: some View {
        Button(action: onDismiss) { Image(systemName: "xmark") }
            .buttonStyle(VPButtonStyle(kind: .icon))
            .accessibilityLabel("Dismiss source message")
            .accessibilityIdentifier("player.episodes.sources.admission.dismiss")
    }
}

struct PlayerEpisodeSourceStartOptions: View {
    @Binding var startsFromBeginning: Bool
    var requiresSavedPosition = false
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            Text("Start Position").font(.headline).accessibilityAddTraits(.isHeader)
            if textSize.isAccessibilitySize {
                Text(intentSummary)
                    .font(.callout)
                    .foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("player.episodes.sources.currentStart")
                if startsFromBeginning {
                    option(resumeTitle, systemImage: "clock.arrow.circlepath", beginning: false)
                } else {
                    option("Start from Beginning", systemImage: "backward.end", beginning: true)
                }
            } else {
                FlowLayout(spacing: VPSpace.tight) {
                    option(resumeTitle, systemImage: "clock.arrow.circlepath", beginning: false)
                    option("Start from Beginning", systemImage: "backward.end", beginning: true)
                }
                Text(guidance)
                    .font(.callout)
                    .foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var resumeTitle: String {
        requiresSavedPosition ? "Use Saved Position" : "Resume if Available"
    }

    private var intentSummary: String {
        if startsFromBeginning { return "Beginning, without using your saved time." }
        if requiresSavedPosition { return "Saved position only. Requires the matching version." }
        return "Saved position if available; otherwise the beginning."
    }

    private var guidance: String {
        if startsFromBeginning { return "Play this version without using your saved time." }
        if requiresSavedPosition { return "Resume on the matching version. If the saved time is unavailable, playback won’t start." }
        return "Resume on the matching version if there’s a saved time. Otherwise start at the beginning."
    }

    private func option(_ title: String, systemImage: String, beginning: Bool) -> some View {
        let selected = startsFromBeginning == beginning
        return Button {
            startsFromBeginning = beginning
        } label: {
            Label(title, systemImage: selected ? "checkmark.circle.fill" : systemImage)
                .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(VPButtonStyle(kind: selected ? .selected : .secondary))
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityHint("Changes the start position for the next source. Does not start playback.")
        .accessibilityIdentifier(beginning ? "player.episodes.sources.startOver" : "player.episodes.sources.resume")
    }
}

struct PlayerEpisodeSourceHeading: View {
    let episodeTitle: String
    let isExpanded: Bool
    var isNextRecovery = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(episodeTitle)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                .fixedSize(horizontal: false, vertical: true)
            if isExpanded { PlayerExpandedEpisodeNotice() }
            if isNextRecovery {
                Text("Your current episode stays open until you play a source.")
                    .font(.callout)
                    .foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
