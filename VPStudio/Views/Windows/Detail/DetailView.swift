import Combine
import SwiftUI

enum DetailInitialAction: String, Hashable, Sendable {
    case none
    case browseEpisodes
    case chooseSources
    case resumePlayback
    /// One-tap play: use a playable local copy or a confirmed ready stream.
    /// If neither can start, offer sources without starting a transfer.
    case playBestCached
}

#if DEBUG && targetEnvironment(simulator)
extension FunctionalSimulatorQA {
    static func checksFeaturedDownload(_ preview: MediaPreview, sampleAutoplay: Bool,
                                       environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        environment["VPSTUDIO_QA_FUNCTIONAL_FIXTURE"] == "1"
            && environment["VPSTUDIO_QA_FEATURED_DOWNLOAD"] == "1"
            && !sampleAutoplay && preview.type == .movie
            && FunctionalQAMetadataProvider.catalog.contains { $0.type == .movie && $0.id == preview.id }
    }
}
#endif

enum DetailCatalogSetupPolicy {
    /// A title that could not load because no catalog is set up shows the
    /// setup card in the page; the same error never also raises an alert.
    @MainActor static func showsSetupCard(_ vm: DetailViewModel) -> Bool {
        vm.mediaItem == nil && vm.error?.requiresMetadataSetupAction == true
    }

    /// Any other failure before the title loaded shows one card with Try
    /// Again in the page, not an alert over a page that can never finish.
    @MainActor static func showsFailureCard(_ vm: DetailViewModel) -> Bool {
        vm.mediaItem == nil && vm.error != nil && vm.error?.requiresMetadataSetupAction != true
    }

    @MainActor static func replacesAlert(_ vm: DetailViewModel) -> Bool {
        showsSetupCard(vm) || showsFailureCard(vm)
    }
}

enum DetailAutoSearchPolicy {
    static func shouldAutoSearch(
        previewType: MediaType,
        hasMediaItem: Bool,
        hasSelectedEpisode: Bool,
        hasExplicitEpisodeContext: Bool
    ) -> Bool {
        guard hasMediaItem else { return false }
        if previewType == .movie {
            return true
        }

        // Series detail can hydrate a lot of late-arriving content on first open
        // (episode context, stream results, cache enrichment). Requiring an
        // explicit follow-up action keeps the initial scroll container stable.
        let _ = hasSelectedEpisode
        let _ = hasExplicitEpisodeContext
        return false
    }
}

enum DetailInitialRenderPolicy {
    static func shouldShowContent(
        hasViewModel: Bool,
        isPreparingInitialPresentation: Bool,
        hasResolvedPrimaryMedia: Bool = false,
        belongsToCurrentRoute: Bool = true
    ) -> Bool {
        belongsToCurrentRoute && hasViewModel && (!isPreparingInitialPresentation || hasResolvedPrimaryMedia)
    }
}

enum DetailInitialActionPolicy {
    enum ResumePlaybackOutcome: Equatable {
        case ignore
        case deferUntilMediaLoads
        case missingEpisode
        case activeSession
        case searchAndPlay
        /// Play a local copy or a ready stream, otherwise offer sources.
        case searchAndPlayBestCached
    }

    /// Both `.resumePlayback` and `.playBestCached` are "play on open" actions
    /// that share the same gating (defer until media loads, surface an active
    /// session, require a selected episode for series). They differ only in
    /// which source is chosen at the final play step.
    static func isPlayOnOpen(_ action: DetailInitialAction) -> Bool {
        action == .resumePlayback || action == .playBestCached
    }

    static func mayDefaultToFirstEpisode(_ action: DetailInitialAction, preview: MediaPreview) -> Bool {
        action == .playBestCached && preview.type == .series
            && preview.episodeId == nil && preview.episodeNumber == nil
    }

    static func episodeGuideOpeningPreview(_ preview: MediaPreview, action: DetailInitialAction,
                                           returningFromPlayback: Bool, restoringBrowse: Bool = false) -> MediaPreview {
        guard action == .browseEpisodes, preview.type == .series,
              returningFromPlayback || restoringBrowse else { return preview }
        // Let the normal bookmark/history comparison decide the latest position.
        var series = preview
        series.episodeId = nil
        series.seasonNumber = nil
        series.requestsExactGuideSeason = false
        series.episodeNumber = nil
        series.episodeTitle = nil
        series.episodeStillPath = nil
        return series
    }

    static func shouldDeferUntilMediaLoads(
        action: DetailInitialAction,
        hasMediaItem: Bool
    ) -> Bool {
        isPlayOnOpen(action) && !hasMediaItem
    }

    static func shouldAttemptResumePlayback(
        action: DetailInitialAction,
        hasMediaItem: Bool
    ) -> Bool {
        isPlayOnOpen(action) && hasMediaItem
    }

    static func resumePlaybackOutcome(
        action: DetailInitialAction,
        hasMediaItem: Bool,
        previewType: MediaType,
        hasSelectedEpisode: Bool,
        hasActivePlayerSession: Bool
    ) -> ResumePlaybackOutcome {
        if shouldDeferUntilMediaLoads(action: action, hasMediaItem: hasMediaItem) {
            return .deferUntilMediaLoads
        }

        guard shouldAttemptResumePlayback(action: action, hasMediaItem: hasMediaItem) else {
            return .ignore
        }

        if hasActivePlayerSession {
            return .activeSession
        }

        if previewType == .series, !hasSelectedEpisode {
            return .missingEpisode
        }

        return action == .playBestCached ? .searchAndPlayBestCached : .searchAndPlay
    }
}

enum DetailInitialActionHandlingPolicy {
    enum Handling: Equatable {
        case deferUntilMediaLoads
        case ignore
        case showMissingEpisodeError
        case showActiveSessionToast
        case beginPlayback
        /// Search sources then play the best confirmed-cached result; best-effort
        /// (land on Detail when none is cached).
        case beginBestCachedPlayback
    }

    static func handling(for outcome: DetailInitialActionPolicy.ResumePlaybackOutcome) -> Handling {
        switch outcome {
        case .deferUntilMediaLoads:
            return .deferUntilMediaLoads
        case .ignore:
            return .ignore
        case .missingEpisode:
            return .showMissingEpisodeError
        case .activeSession:
            return .showActiveSessionToast
        case .searchAndPlay:
            return .beginPlayback
        case .searchAndPlayBestCached:
            return .beginBestCachedPlayback
        }
    }
}

enum DetailRefreshLoadingPresentationPolicy {
    static let refreshTitle = "Refreshing Details"

    static func shouldShowBlockingOverlay(
        isLoadingDetail: Bool,
        isLoadingSeasonEpisodes: Bool,
        hasMediaItem: Bool
    ) -> Bool {
        let _ = isLoadingSeasonEpisodes
        return isLoadingDetail && !hasMediaItem
    }

    static func shouldShowRefreshIndicator(
        isLoadingDetail: Bool,
        isLoadingSeasonEpisodes: Bool,
        hasMediaItem: Bool
    ) -> Bool {
        isLoadingDetail && hasMediaItem && !isLoadingSeasonEpisodes
    }

    static func blockingOverlayTitle(isLoadingSeasonEpisodes: Bool) -> String {
        isLoadingSeasonEpisodes ? "Loading Episodes" : "Loading Details"
    }
}

enum DetailPresentationPolicy {
    static let activeSessionToastText = "A video is already playing"

    static func yearText(_ year: Int?) -> String? {
        year.map(String.init)
    }

    static func imdbRatingText(_ rating: Double?) -> String? {
        let text = MediaRatingPolicy.displayText(rating)
        return text.isEmpty ? nil : text
    }

    static func runtimeText(_ runtimeString: String?) -> String? {
        guard let runtimeString, !runtimeString.isEmpty else { return nil }
        return runtimeString
    }

    static func feedbackDraftValue(currentValue: Double?, scaleMode: FeedbackScaleMode) -> Double {
        if let currentValue {
            return scaleMode.clamp(currentValue)
        }
        return scaleMode.maximumValue
    }

    static func shareItem(
        previewID: String,
        previewTitle: String,
        previewType: MediaType,
        previewTMDBID: Int?,
        mediaTitle: String?,
        mediaID: String? = nil,
        mediaTMDBID: Int?
    ) -> String {
        let baseTitle = mediaTitle ?? previewTitle
        if let imdbID = mediaID.flatMap(imdbID(from:)) ?? imdbID(from: previewID) {
            return "\(baseTitle)\nhttps://www.imdb.com/title/\(imdbID)/"
        }
        return baseTitle
    }

    private static func imdbID(from id: String) -> String? {
        IMDbIdentifierPolicy.appScopedID(in: id)
    }
}

enum DetailPlaybackCopyPolicy {
    enum PlaybackAction: Equatable {
        case playTorrent
        case resumePlayback
    }

    static let missingEpisodeMessage = "Pick an episode to continue watching."

    static func noReadySourceMessage(for mode: PlayerPlaybackMode) -> String {
        "Couldn’t find a ready source for \(mode.title). Check Versions for other options. Your playback setting hasn’t changed."
    }

    static func unsupportedDownloadMessage(for mode: PlayerPlaybackMode) -> String {
        "\(mode.title) can’t open this download, and no other ready source could start. Your file is still in Downloads."
    }

    static func noStreamsMessage(for action: PlaybackAction) -> String {
        switch action {
        case .playTorrent:
            return "Could not open stream. Please try another result."
        case .resumePlayback:
            return "No streams are available to resume right now."
        }
    }

    /// The provider's own sentence when it is one ("TorBox isn't set up"),
    /// never its request: a description quoting a URL becomes the plain
    /// message, even with the token already redacted.
    static func versionFailureMessage(providerDescription: String?, for action: PlaybackAction) -> String {
        guard let description = providerDescription?.trimmingCharacters(in: .whitespacesAndNewlines),
              !description.isEmpty, !description.contains("://") else {
            return streamResolutionFailedMessage(for: action)
        }
        return description
    }

    static func streamResolutionFailedMessage(for action: PlaybackAction) -> String {
        switch action {
        case .playTorrent:
            return "Could not open stream. Please try another result."
        case .resumePlayback:
            return "Could not resume playback right now."
        }
    }

    static let readyLinkTimedOutMessage = "A ready link didn’t open in time. Try another ready source or search again. No download was started."
}

#if DEBUG && targetEnvironment(simulator)
/// The Featured-download QA gate. It uses its own read's answer: the page's
/// badge read can start after it and discard its badge update, which left
/// the gate reading a still-false badge and skipping the play intent.
enum DetailFeaturedDownloadGate {
    @MainActor static func admitted(_ vm: DetailViewModel) async -> Bool {
        await vm.refreshDownloadedPrimaryCopy()
    }
}
#endif

enum DetailQASamplePolicy {
    struct DownloadArguments: Equatable, Sendable {
        let mediaId: String
        let episodeId: String?
        let mediaTitle: String
        let mediaType: String
        let posterPath: String?
        let seasonNumber: Int?
        let episodeNumber: Int?
        let episodeTitle: String?
    }

    static func previewTaskIdentity(
        preview: MediaPreview,
        initialAction: DetailInitialAction
    ) -> String {
        ([
            preview.type.rawValue,
            preview.id,
            preview.tmdbId.map(String.init) ?? "none",
            preview.episodeId ?? "none",
            preview.seasonNumber.map(String.init) ?? "none",
            preview.episodeNumber.map(String.init) ?? "none",
            initialAction.rawValue
        ] + (preview.requestsExactGuideSeason ? ["exact-season"] : [])).joined(separator: "-")
    }

    static func sampleFileName(
        mediaTitle: String,
        previewType: MediaType,
        selectedEpisode: Episode?
    ) -> String {
        if previewType == .series, let selectedEpisode {
            return "\(mediaTitle)-S\(String(format: "%02d", selectedEpisode.seasonNumber))E\(String(format: "%02d", selectedEpisode.episodeNumber)).mp4"
        }
        return "\(mediaTitle).mp4"
    }

    static func makeSampleStreams(
        sampleURLs: [URL],
        mediaTitle: String,
        previewType: MediaType,
        selectedEpisode: Episode?,
        fileNameOverride: String? = nil,
        videoProfileOverride: String? = nil
    ) -> [StreamInfo]? {
        guard !sampleURLs.isEmpty else { return nil }
        let fileName = sampleFileName(
            mediaTitle: mediaTitle,
            previewType: previewType,
            selectedEpisode: selectedEpisode
        )

        return sampleURLs.map { sampleURL in
            // Engine routing keys off `fileName` only (delivery URLs are opaque),
            // so QA sample streams must be able to mirror a real release name:
            // an explicit override wins (mirrors debrid metadata for extensionless
            // CDN URLs), then the URL's own name (the documented `*.x265.mkv`
            // KSPlayer-forcing trick), then the synthetic title name.
            let urlName = sampleURL.lastPathComponent
            let effectiveFileName = fileNameOverride
                ?? (urlName.contains(".") ? urlName : fileName)
            let profile = videoProfileOverride?.lowercased()
            let is4KHDR = ["hdr10_4k", "hlg_4k", "av1_hdr10_4k", "av1_hlg_4k"].contains(profile ?? "")
            let isAV1 = ["av1", "av1_sdr10", "av1_hdr10", "av1_hlg", "av1_hdr10_4k", "av1_hlg_4k"].contains(profile ?? "")
            let isXviD = profile == "xvid"
            let isPQ = ["hdr10_4k", "av1_hdr10", "av1_hdr10_4k"].contains(profile ?? "")
            let isHLG = ["hlg_4k", "av1_hlg", "av1_hlg_4k"].contains(profile ?? "")
            let stream = StreamInfo(
                streamURL: sampleURL,
                quality: is4KHDR ? .uhd4k : .hd720p,
                codec: isXviD ? .xvid : (isAV1 ? .av1 : (is4KHDR ? .h265 : .h264)),
                audio: isXviD ? .unknown : .aac,
                source: .webDL,
                hdr: isPQ ? .hdr10 : (isHLG ? .hlg : .sdr),
                fileName: effectiveFileName,
                sizeBytes: nil,
                debridService: "qa-sample"
            )
            #if DEBUG && targetEnvironment(simulator)
            return FunctionalSimulatorQA.localHTTPPlaybackFixture(stream)
            #else
            return stream
            #endif
        }
    }

    static func downloadArguments(
        mediaItem: MediaItem?,
        preview: MediaPreview? = nil,
        previewType: MediaType,
        selectedEpisode: Episode?
    ) -> DownloadArguments? {
        guard let mediaItem else { return nil }
        let isSeries = previewType == .series
        return DownloadArguments(
            mediaId: DetailMediaIdentityPolicy.canonicalMediaID(mediaItem: mediaItem, preview: preview) ?? mediaItem.id,
            episodeId: isSeries ? selectedEpisode?.id : nil,
            mediaTitle: mediaItem.title,
            mediaType: mediaItem.type.rawValue,
            posterPath: mediaItem.posterPath,
            seasonNumber: isSeries ? selectedEpisode?.seasonNumber : nil,
            episodeNumber: isSeries ? selectedEpisode?.episodeNumber : nil,
            episodeTitle: isSeries ? selectedEpisode?.title : nil
        )
    }
}

enum DetailQAActionsPolicy {
    enum LibraryMutation: Equatable {
        case addWatchlist
        case addFavorites
        case removeWatchlist
        case removeFavorites
    }

    static func shouldRun(
        isQAEnabled: Bool,
        didRunQAActions: Bool,
        hasMediaItem: Bool
    ) -> Bool {
        isQAEnabled && !didRunQAActions && hasMediaItem
    }

    static func seasonToLoad(
        previewType: MediaType,
        selectedSeason: Int?,
        currentSeason: Int
    ) -> Int? {
        guard previewType == .series else { return nil }
        guard let selectedSeason, selectedSeason != currentSeason else { return nil }
        return selectedSeason
    }

    static func selectedEpisodeNumber(
        previewType: MediaType,
        selectedEpisode: Int?
    ) -> Int? {
        guard previewType == .series else { return nil }
        return selectedEpisode
    }

    static func episodeToSelect(
        previewType: MediaType,
        selectedEpisode: Int?,
        episodes: [Episode]
    ) -> Episode? {
        guard let episodeNumber = selectedEpisodeNumber(
            previewType: previewType,
            selectedEpisode: selectedEpisode
        ) else {
            return nil
        }
        return episodes.first(where: { $0.episodeNumber == episodeNumber })
    }

    static func libraryMutations(
        autoAddWatchlist: Bool,
        autoAddFavorites: Bool,
        autoRemoveWatchlist: Bool,
        autoRemoveFavorites: Bool,
        isInWatchlist: Bool,
        isInFavorites: Bool
    ) -> [LibraryMutation] {
        var mutations: [LibraryMutation] = []

        if autoAddWatchlist, !isInWatchlist {
            mutations.append(.addWatchlist)
        }
        if autoAddFavorites, !isInFavorites {
            mutations.append(.addFavorites)
        }
        if autoRemoveWatchlist, isInWatchlist {
            mutations.append(.removeWatchlist)
        }
        if autoRemoveFavorites, isInFavorites {
            mutations.append(.removeFavorites)
        }

        return mutations
    }
}

enum DetailPlayerHandoffPolicy {
    struct SessionIdentity: Equatable {
        let id: UUID
        let mediaID: String

        init(_ request: PlayerSessionRequest) {
            id = request.id
            mediaID = request.mediaId
        }
    }

    enum Route: Equatable {
        case showActiveSessionToast
        case launchedExternally
        case openInternalPlayerWindow
    }

    static func route(
        hasActivePlayerSession: Bool,
        didLaunchPreferredExternalPlayer: Bool
    ) -> Route {
        if hasActivePlayerSession {
            return .showActiveSessionToast
        }
        if didLaunchPreferredExternalPlayer {
            return .launchedExternally
        }
        return .openInternalPlayerWindow
    }
}

/// The panel's origin belongs to this presentation and exact selected
/// episode, not to whichever panel happens to be open at handoff.
struct DetailSourcePanelPresentation: Equatable {
    let id = UUID()
    let identity: DetailPrimaryPlaybackIdentity
    let returnsToEpisodeGuide: Bool

    init(identity: DetailPrimaryPlaybackIdentity, returnsToEpisodeGuide: Bool) {
        self.identity = identity
        self.returnsToEpisodeGuide = returnsToEpisodeGuide && identity.type == .series && identity.episodeID != nil
    }

    func owns(_ current: Self?, selection: DetailPrimaryPlaybackIdentity?) -> Bool {
        current?.id == id && selection == identity
    }
}

struct DetailView: View {
    let preview: MediaPreview
    let initialAction: DetailInitialAction
    private let sourceRecovery: PlayerEpisodeSourceSelection?
    private let initialPlaybackRequest: DetailPlaybackLaunchRequest?
    private let ownsPlaybackRequest: @MainActor (DetailPlaybackLaunchRequest) -> Bool
    var onSelectRelatedTitle: (MediaPreview) -> Void = { _ in }
    private let showsRelatedTitles: Bool
    private let prefersReleaseScheduleCatalog: Bool
    private let browserOrigin: DetailBrowserOrigin?
    private let onBack: (() -> Void)?
    @Environment(AppState.self) private var appState
    @Environment(\.vpLanguage) private var language
    @Environment(\.metadataSession) private var metadataSession
    private var presentPlayerWindow = PlayerWindowPresentation()
    @Environment(\.openURL) private var openURL
    @State private var viewModel: DetailViewModel?
    @State private var isShowingMetadataSettings = false
    @State private var heroPresence = DetailHeroPresence()
    @State private var navigationBarHeight: CGFloat = 0
    @State private var modelRouteID: String?
    @State private var mountID = UUID()
    @State private var readEpisodeGuideReturnOnMount = false
    @State private var mountedEpisodeGuideReturnID: UUID?
    @State private var metadataConfiguration = MetadataProviderConfiguration()
    @State private var isShowingRatingSheet = false
    @State private var serverWatchlistEnabled = false
    @State private var serverWatchlistSettingsID = UUID()
    @State private var serverPlace = DetailServerPlace()
    @State private var serverPlaceVisit = UUID()
    /// A test's stand-in for the server.
    var readServerPlace: (@Sendable (MediaPreview) async throws -> YAWFDetailResumeRead?)?
    @State private var serverWatchlistSelection: MediaPreview?
    @State private var serverRequestSelection: MediaPreview?
    @State private var serverLibrarySelection: MediaPreview?
    @State private var serverResumePresentation: ServerResumePresentation?
    @State private var metadataReloadTask: Task<Void, Never>?
    @State private var libraryReloadTask: Task<Void, Never>?
    @State private var historyReloadTask: Task<Void, Never>?
    @State private var playbackReturnTask: Task<Void, Never>?
    @State private var feedbackReloadTask: Task<Void, Never>?
    @State private var downloadsReloadTask: Task<Void, Never>?
    @State private var downloadPlaybackModeRevision: UInt64 = 0
    @State private var torrentAutoSearchTask: Task<Void, Never>?
    @State private var streamResolutionTask: Task<Void, Never>?
    @State private var streamResolutionID: UUID?
    @State private var resumeHistoryCommitFence: ResumeHistoryCommitFence?
    @State private var showActiveSessionToast = false
    @State private var activeSessionToastTask: Task<Void, Never>?
    @State private var didRunQAActions = false
    /// True from the moment a play button is clicked until the player window has taken over.
    /// Used to disable all play buttons and prevent double-taps during player launch.
    @State private var isPlayerOpening = false
    /// Error message to show when player fails to open.
    @State private var playerOpeningError: String?
    @State private var savedResumeRecovery: SavedResumeRecovery?
    @State private var discoverPlayNextStatus: ContinueWatchingShelfFeedback?
    @State private var isNextEpisodePreparationError = false
    @State private var offeredSourcesAfterPlaybackRejection: DetailSourcePanelPresentation?
    /// Identifies which torrent row triggered the in-progress (or failed) play, so the inline
    /// "Opening player…"/error feedback is scoped to that one row instead of broadcasting to
    /// every row. `nil` for non-row plays (Play, Resume) whose feedback lives on the primary
    /// button / screen alert rather than a row.
    @State private var openingTorrentID: TorrentResult.ID?
    @State private var openingTorrentAction: SourceRowPolicy.PlayAction?
    @State private var isPreparingInitialPresentation = true
    @State private var hasHandledInitialAction = false
    @State private var reopensEpisodeGuideAfterPlayback = false
    @State private var sourceScrollRequest = 0
    @State private var primaryFailureScrollRequest = 0
    @State private var sourcePanelPresentation: DetailSourcePanelPresentation?
    private var sourcePanelIdentity: DetailPrimaryPlaybackIdentity? { sourcePanelPresentation?.identity }
    private let streamResultsAnchor = "detail-stream-results-anchor"
    private let disablesAutomaticLoading: Bool

    private struct SavedResumeRecovery {
        let identity: DetailPrimaryPlaybackIdentity
        let failure: SavedResumeSourceFailure
        let position: TimeInterval
    }

    init(
        preview: MediaPreview,
        initialAction: DetailInitialAction = .none,
        sourceRecovery: PlayerEpisodeSourceSelection? = nil,
        initialPlaybackRequest: DetailPlaybackLaunchRequest? = nil,
        ownsPlaybackRequest: @escaping @MainActor (DetailPlaybackLaunchRequest) -> Bool = { _ in false },
        onSelectRelatedTitle: @escaping (MediaPreview) -> Void = { _ in },
        showsRelatedTitles: Bool = true,
        prefersReleaseScheduleCatalog: Bool = false,
        browserOrigin: DetailBrowserOrigin? = nil,
        onBack: (() -> Void)? = nil,
        initialViewModel: DetailViewModel? = nil,
        initialOMDbApiKey: String = "",
        initialIsShowingRatingSheet: Bool = false,
        initialShowActiveSessionToast: Bool = false,
        initialIsPlayerOpening: Bool = false,
        initialPlayerOpeningError: String? = nil,
        initialIsPreparingInitialPresentation: Bool? = nil,
        disablesAutomaticLoading: Bool = false
    ) {
        self.preview = preview
        self.initialAction = initialAction
        self.sourceRecovery = sourceRecovery
        self.initialPlaybackRequest = initialPlaybackRequest
        self.ownsPlaybackRequest = ownsPlaybackRequest
        self.onSelectRelatedTitle = onSelectRelatedTitle
        self.showsRelatedTitles = showsRelatedTitles
        self.prefersReleaseScheduleCatalog = prefersReleaseScheduleCatalog
        self.browserOrigin = browserOrigin
        self.onBack = onBack
        self.disablesAutomaticLoading = disablesAutomaticLoading
        _viewModel = State(initialValue: initialViewModel)
        _metadataConfiguration = State(initialValue: MetadataProviderConfiguration(omdbApiKey: initialOMDbApiKey))
        _isShowingRatingSheet = State(initialValue: initialIsShowingRatingSheet)
        _showActiveSessionToast = State(initialValue: initialShowActiveSessionToast)
        _isPlayerOpening = State(initialValue: initialIsPlayerOpening)
        _playerOpeningError = State(initialValue: initialPlayerOpeningError)
        _isPreparingInitialPresentation = State(
            initialValue: initialIsPreparingInitialPresentation ?? (initialViewModel == nil)
        )
    }

    private var drawsOwnBarItems: Bool {
        DetailNavigationBackdropPolicy.drawsOwnBarItems(plainPage: showsPlainPage, daybreak: VPColor.usesDaybreak)
    }

    private func performDetailBack(_ dismiss: DismissAction) {
        if initialAction == .chooseSources { dismiss(); return }
        #if DEBUG && targetEnvironment(simulator)
        FunctionalSimulatorQA.recordDetailBack()
        #endif
        if let onBack { onBack() } else { dismiss() }
    }

    /// The setup or failure card: no artwork under the bar.
    private var showsPlainPage: Bool {
        guard sourceRecovery == nil, let viewModel else { return false }
        return DetailCatalogSetupPolicy.showsSetupCard(viewModel) || DetailCatalogSetupPolicy.showsFailureCard(viewModel)
    }

    private var shouldShowDetailContent: Bool {
        return DetailInitialRenderPolicy.shouldShowContent(
            hasViewModel: viewModel != nil,
            isPreparingInitialPresentation: isPreparingInitialPresentation,
            hasResolvedPrimaryMedia: isPreparingInitialPresentation && canPresentEarly,
            belongsToCurrentRoute: modelRouteID == nil || modelRouteID == previewTaskIdentity
        )
    }

    private var canPresentEarly: Bool {
        guard let vm = viewModel, let item = vm.mediaItem,
              DetailMediaIdentityPolicy.isSameCatalogTitle(item, as: preview) else { return false }
        // A series name alone isn't a usable guide. Keep the same heading
        // and status until we have rows, a selection or a recovery action.
        if initialAction == .browseEpisodes, vm.isLoading(.detail), vm.seasons.isEmpty,
           vm.selectedEpisode == nil, vm.unavailableEpisodeTarget == nil,
           vm.savedEpisodeGuideIssue == nil, !vm.seriesOpeningReadFailed { return false }
        return true
    }

    private var detailWithLifecycle: some View {
        let content = Group {
            if let vm = viewModel, shouldShowDetailContent {
                detailContent(vm)
                    .transition(.identity)
            } else {
                DetailOpeningView(preview: preview, action: sourceRecovery == nil ? initialAction : .chooseSources)
                    .transition(.identity)
            }
        }
        .environment(\.detailHeroBarHeight, navigationBarHeight)
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { height in
            navigationBarHeight = height
        }
        .onPreferenceChange(DetailHeroPresence.Key.self) { [$heroPresence] in $heroPresence.wrappedValue = $0 }
        .navigationTitle(sourceRecovery != nil ? "Sources" : initialAction == .browseEpisodes ? "Episodes" : preview.title)
        .toolbar {
            #if os(macOS)
            ToolbarItem(placement: .navigation) { detailBackButton }
            #else
            // On artwork or the dark bar, white; on a plain page, the palette's text color.
            ToolbarItem(placement: .topBarLeading) {
                detailBackButton
            }
            if heroPresence.showsTitle || drawsOwnBarItems {
                // The same name is in large type directly below. The native
                // title returns as soon as that heading scrolls away.
                ToolbarItem(placement: .principal) { Color.clear.frame(width: 1, height: 1).accessibilityHidden(true) }
            }
            #endif
            ToolbarItemGroup(placement: .primaryAction) {
                Group {
                    if sourceRecovery == nil, let vm = viewModel, shouldShowDetailContent {
                        // First: its words arrive late, and the bar is held at its right edge. Last, it would push the others aside.
                        serverTitleActions
                        ShareLink(item: detailShareItem(vm)) { barLabel("Share title", "square.and.arrow.up", side: .trailing) }
                            .modifier(DetailBarButton(label: PlayerDockText.text("Share title", language)))
                            .accessibilityHint("Opens the share sheet for this title.")
                        if appState.hasConfiguredAIProvider {
                            Button { Task { await vm.fetchAIAnalysis() } } label: { barLabel("Analyze with AI", "brain", side: .trailing) }
                                .modifier(DetailBarButton(label: PlayerDockText.text("Analyze with AI", language)))
                                .accessibilityHint("Requests an AI summary for this title.")
                        }
                    }
                }
                .foregroundStyle(DetailNavigationBackdropPolicy.barForeground(plainPage: showsPlainPage))
            }
        }
        #if !os(macOS)
        .navigationBarBackButtonHidden()
        .modifier(VPBackGesture(action: performDetailBack))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        #endif
        #if os(visionOS)
        .modifier(DetailNavigationBackdrop(surface: DetailNavigationBackdropPolicy.surface(
            headingIsVisible: heroPresence.showsTitle, plainPage: showsPlainPage)))
        #endif
        // A primary playback error belongs here even when an earlier Sources
        // search left rows in memory. Only a row-owned error can render inline.
        .alert(
            "Can’t Play",
            isPresented: Binding(
                get: {
                    sourcePanelIdentity == nil && playerOpeningError != nil
                        && (openingTorrentID == nil || isNextEpisodePreparationError
                            || (viewModel?.torrentSearch.pickerSummary.total ?? 0) == 0)
                },
                set: { presented in if !presented { clearPlayerOpeningError() } }
            ),
            presenting: playerOpeningError
        ) { _ in
            if let offered = offeredSourcesAfterPlaybackRejection, let viewModel,
               offered.identity == viewModel.primaryPlaybackIdentity {
                Button("Find Other Sources") {
                    guard offered.owns(offeredSourcesAfterPlaybackRejection, selection: viewModel.primaryPlaybackIdentity) else { return }
                    clearPlayerOpeningError()
                    showPlaybackSources(viewModel, search: true, returnsToEpisodeGuide: offered.returnsToEpisodeGuide)
                }
            }
            Button("OK", role: .cancel) { clearPlayerOpeningError() }
        } message: { message in
            Text(message)
        }
        .onAppear(perform: captureEpisodeGuideReturnForMount)
        .task(id: previewTaskIdentity) {
            guard !disablesAutomaticLoading, !Task.isCancelled else { return }
            // SwiftUI can reuse this view for a different episode or title.
            // Drop the old controls before awaiting the new configuration.
            if let modelRouteID, modelRouteID != previewTaskIdentity {
                cancelDetailWork()
                viewModel = nil
            }
            modelRouteID = previewTaskIdentity
            isPreparingInitialPresentation = true
            didRunQAActions = false
            hasHandledInitialAction = false
            discoverPlayNextStatus = nil
            torrentAutoSearchTask?.cancel()
            torrentAutoSearchTask = nil
            await reloadDetailForLatestMetadataKey()
            guard !Task.isCancelled else { return }
            isPreparingInitialPresentation = false
            #if DEBUG && targetEnvironment(simulator)
            if let vm = viewModel { await exerciseSavedListRefreshWhileBrowsing(vm) }
            #endif
        }
        .task(id: serverWatchlistSettingsID) {
            let id = serverWatchlistSettingsID
            // Also read on a page opened to choose a version: its words beside Play need it (the server's own actions stay off there).
            guard !disablesAutomaticLoading, sourceRecovery == nil,
                  !appState.isResettingAllData, !appState.isSwitchingYAWFViewingProfile else { return }
            let enabled = (try? await appState.settingsManager.getBool(key: SettingsKeys.yawfStreamEnabled)) == true
            guard !Task.isCancelled, id == serverWatchlistSettingsID,
                  !appState.isResettingAllData, !appState.isSwitchingYAWFViewingProfile else { return }
            serverWatchlistEnabled = enabled
        }
        .task(id: serverPlaceQuestion) {
            guard let title = serverWatchlistTitle else { return }
            let client = appState.yawfStreamClient, standIn = readServerPlace
            await serverPlace.ask(serverPlaceQuestion) {
                if let standIn { return try await standIn(title) }
                return try await DetailServerPlace.read(title, over: client.sessionInUse())
            }
        }
        #if DEBUG && targetEnvironment(simulator)
        .task(id: previewTaskIdentity) { await exerciseFeaturedPlaybackCancellation() }
        #endif

        return content.onDisappear { cancelDetailWork() }
        .onReceive(NotificationCenter.default.publisher(for: .appWillResetAllData)) { _ in
            sourcePanelPresentation = nil
            invalidateServerWatchlistSelection()
            viewModel?.cancelInFlightWork()
            metadataReloadTask?.cancel()
            metadataReloadTask = nil
            libraryReloadTask?.cancel()
            libraryReloadTask = nil
            historyReloadTask?.cancel()
            historyReloadTask = nil
            playbackReturnTask?.cancel()
            playbackReturnTask = nil
            feedbackReloadTask?.cancel()
            feedbackReloadTask = nil
            downloadsReloadTask?.cancel()
            downloadsReloadTask = nil
            torrentAutoSearchTask?.cancel()
            torrentAutoSearchTask = nil
            cancelStreamResolutionAndResetPlayerOpeningState()
        }
        .onReceive(NotificationCenter.default.publisher(for: .metadataApiKeyDidChange)) { _ in
            // Hosted test pages load nothing on their own; a key saved by another hosted
            // suite must not reload this one either (the notification is process-wide).
            guard !disablesAutomaticLoading else { return }
            metadataReloadTask?.cancel()
            metadataReloadTask = Task { await reloadDetailForLatestMetadataKey() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .yawfCatalogConnectionDidChange)) { _ in
            sourcePanelPresentation = nil
            invalidateServerWatchlistSelection()
            torrentAutoSearchTask?.cancel()
            torrentAutoSearchTask = nil
            cancelStreamResolutionAndResetPlayerOpeningState()
            viewModel?.invalidateSourceChoices()
            guard metadataConfiguration.yawfCatalog != nil else { return }
            viewModel?.cancelInFlightWork()
            viewModel = nil
            metadataReloadTask?.cancel()
            metadataReloadTask = Task { await reloadDetailForLatestMetadataKey() }
        }
        .onChange(of: appState.isResettingAllData) { _, _ in invalidateServerWatchlistSelection() }
        .onChange(of: appState.pendingPlayerRelatedTitle?.id) { _, _ in takePlayerRelatedTitle() }
        .onChange(of: appState.isSwitchingYAWFViewingProfile) { _, _ in invalidateServerWatchlistSelection() }
        .onChange(of: previewTaskIdentity) { _, _ in
            closePlaybackSources()
            offeredSourcesAfterPlaybackRejection = nil
            serverWatchlistSelection = nil
            serverResumePresentation = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: .recentSearchPrivacyDidChange)) { notification in
            guard (notification.object as? SettingsManager) === appState.settingsManager else { return }
            serverResumePresentation = nil
            // The place on the button was read for the viewer before Guest Mode.
            serverPlaceVisit = UUID()
            closePlaybackSources()
            viewModel?.torrentSearch.clearVersionPosition()
        }
    }

    private var detailWithLibraryUpdates: some View {
        detailWithLifecycle
        .onReceive(NotificationCenter.default.publisher(for: .libraryDidChange)) { (_: Notification) in
            guard let vm = viewModel else { return }
            libraryReloadTask?.cancel()
            // Library refresh can also carry synced watch progress; it must not
            // take over the episode the viewer is browsing.
            libraryReloadTask = Task { await vm.reloadLibraryState() }
        }
        .onChange(of: appState.activePlayerSession.map(DetailPlayerHandoffPolicy.SessionIdentity.init)) { previous, current in
            if current != nil {
                serverWatchlistSelection = nil
                serverResumePresentation = nil
                // The film can move the place, so it is asked for again once the film has closed.
                serverPlaceVisit = UUID()
            }
            playbackReturnTask?.cancel()
            playbackReturnTask = nil
            guard let vm = viewModel else { return }
            if current != nil {
                vm.cancelSeriesPositionRecovery()
                return
            }
            guard let previous else { return }
            if initialAction == .browseEpisodes, vm.primaryPlaybackIdentity?.mediaID == previous.mediaID {
                reopensEpisodeGuideAfterPlayback = true
            }
            playbackReturnTask = Task { await vm.restoreSeriesPositionAfterPlayback(for: previous.mediaID) }
        }
        .onBrowserWatchHistoryChange {
            resumeHistoryCommitFence?.recordHistoryChange()
            guard let vm = viewModel else { return }
            // Let Resume validate the displayed row against SQLite. Replacing
            // its selection first would silently discard the failure message.
            let opening: Task<Void, Never>? = resumeHistoryCommitFence == nil ? nil : streamResolutionTask
            historyReloadTask?.cancel()
            historyReloadTask = Task {
                await opening?.value
                guard !Task.isCancelled else { return }
                await vm.reloadWatchHistoryState()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .tasteProfileDidChange)) { _ in
            guard let vm = viewModel else { return }
            feedbackReloadTask?.cancel()
            feedbackReloadTask = Task { await vm.reloadFeedbackState() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .downloadsDidChange)) { _ in
            guard let vm = viewModel else { return }
            downloadsReloadTask?.cancel()
            downloadsReloadTask = Task {
                await vm.refreshDownloadStates()
                guard !Task.isCancelled else { return }
                await vm.refreshDownloadedPrimaryCopy()
            }
        }
    }

    #if DEBUG
    /// Tests only: how often each title's page worked out its body, by catalog ID.
    @MainActor static var bodyEvaluations: [String: Int] = [:]
    /// Tests only: the titles each page worked out its body for, by the page's `mountID`. A page that turned into another title has two.
    @MainActor static var titlesByPage: [UUID: Set<String>] = [:]
    #endif

    var body: some View {
        #if DEBUG
        let _ = Self.bodyEvaluations[preview.id, default: 0] &+= 1
        let _ = Self.titlesByPage[mountID, default: []].insert(preview.id)
        let _ = QARuntimeOptions.printsRedrawCauses ? Self._printChanges() : ()
        #endif
        detailWithLibraryUpdates
        .sheet(isPresented: $isShowingRatingSheet) {
            if let vm = viewModel {
                DetailRatingSheet(
                    viewModel: vm,
                    isShowing: $isShowingRatingSheet
                )
            }
        }
        .sheet(item: $serverWatchlistSelection) { title in
            DetailYAWFWatchlistSheet(selected: title)
        }
        .sheet(item: $serverLibrarySelection) { title in
            DetailYAWFLibrarySheet(selected: title)
        }
        .sheet(item: $serverRequestSelection) { title in
            DetailYAWFRequestSheet(selected: title)
        }
        .sheet(item: $serverResumePresentation) { presentation in
            DetailYAWFResumeSheet(title: presentation.title, ownsSelection: {
                serverResumePresentation?.id == presentation.id && serverWatchlistTitle == presentation.title
            })
        }
        .sheet(isPresented: Binding(
            get: { sourcePanelIdentity != nil },
            set: { if !$0 { closePlaybackSources() } }
        )) {
            if let vm = viewModel, let panel = sourcePanelPresentation,
               panel.identity == vm.primaryPlaybackIdentity {
                playbackSourcesPanel(vm, panel: panel)
                    .id(panel.id)
            }
        }
        .onChange(of: viewModel?.primaryPlaybackIdentity) { _, current in
            if let sourcePanelIdentity, sourcePanelIdentity != current {
                closePlaybackSources()
            }
        }
    }

    private struct ServerResumePresentation: Identifiable {
        let id = UUID()
        let title: MediaPreview
    }

    private var serverPlaceQuestion: DetailServerPlace.Question? {
        serverWatchlistTitle.map { .init(titleID: $0.id, settingsID: serverWatchlistSettingsID, visit: serverPlaceVisit) }
    }

    @ViewBuilder private func serverActionsLabel(_ words: String?) -> some View {
        #if os(macOS)
        barLabel(words ?? "YAWF Stream", "person.crop.circle", side: .trailing)
        #else
        if let words { DetailServerPlaceLabel(words: words, onArtwork: !showsPlainPage) }
        else { barLabel("YAWF Stream", "person.crop.circle", side: .trailing) }
        #endif
    }

    @ViewBuilder private var serverTitleActions: some View {
        if let title = serverWatchlistTitle {
            let words = serverPlace.place(for: serverPlaceQuestion)?.words(language)
            Menu {
                Button("Resume from YAWF", systemImage: "play.circle") {
                    guard serverWatchlistTitle == title else { return }
                    serverResumePresentation = .init(title: title)
                }
                .accessibilityIdentifier("detail.yawfResume.open")
                .accessibilityHint("Checks the last saved position on your server profile.")
                Button("YAWF Watchlist", systemImage: "bookmark.circle") { serverWatchlistSelection = title }
                    .accessibilityIdentifier("detail.yawfWatchlist.open")
                    .accessibilityHint("Checks this title on your server profile. Separate from the on-device Watchlist.")
                Button("Save to YAWF Library", systemImage: "folder.badge.plus") { serverLibrarySelection = title }
                    .accessibilityIdentifier("detail.yawfLibrary.open")
                    .accessibilityHint("Saves this title into a folder on your server profile. Separate from the on-device Library.")
                Button("Request This Title", systemImage: "tray.and.arrow.up") { serverRequestSelection = title }
                    .accessibilityIdentifier("detail.yawfRequest.open")
                    .accessibilityHint("Asks your server's owners and admins to add this title for the household.")
            } label: {
                serverActionsLabel(words)
            }
            // A menu takes the button style beside it only as a button menu.
            .menuStyle(.button)
            .modifier(DetailBarButton(label: words.map { "YAWF Stream, \($0)" } ?? "YAWF Stream"))
            .accessibilityIdentifier("detail.yawfActions")
        }
    }

    private var serverWatchlistTitle: MediaPreview? {
        guard serverWatchlistEnabled, initialAction != .chooseSources, !isPlayerOpening,
              appState.activePlayerSession == nil, !appState.isResettingAllData, !appState.isSwitchingYAWFViewingProfile,
              let item = viewModel?.mediaItem else { return nil }
        // A series can be open at an episode; the server Watchlist saves the title.
        let title = MediaPreview(id: item.id, type: item.type, title: item.title, year: item.year, tmdbId: item.tmdbId)
        return YAWFWatchlist.catalogID(title) == nil ? nil : title
    }

    private func invalidateServerWatchlistSelection() {
        serverWatchlistSelection = nil
        serverRequestSelection = nil
        serverLibrarySelection = nil
        serverResumePresentation = nil
        serverWatchlistEnabled = false
        serverWatchlistSettingsID = UUID()
    }

    @MainActor
    private func captureEpisodeGuideReturnForMount() {
        // A retained or parallel window already has its own scroll
        // position. Only a newly mounted Detail reads the fallback.
        guard !readEpisodeGuideReturnOnMount else { return }
        readEpisodeGuideReturnOnMount = true
        mountedEpisodeGuideReturnID = browserOrigin.flatMap {
            appState.episodeGuideReturnID(for: $0, mountID: mountID)
        }
        reopensEpisodeGuideAfterPlayback = initialAction == .browseEpisodes && mountedEpisodeGuideReturnID != nil
    }

    private func cancelDetailWork() {
        sourcePanelPresentation = nil
        serverWatchlistSelection = nil
        serverRequestSelection = nil
        serverLibrarySelection = nil
        serverResumePresentation = nil
        viewModel?.cancelInFlightWork()
        metadataReloadTask?.cancel()
        metadataReloadTask = nil
        libraryReloadTask?.cancel()
        libraryReloadTask = nil
        historyReloadTask?.cancel()
        historyReloadTask = nil
        playbackReturnTask?.cancel()
        playbackReturnTask = nil
        feedbackReloadTask?.cancel()
        feedbackReloadTask = nil
        downloadsReloadTask?.cancel()
        downloadsReloadTask = nil
        torrentAutoSearchTask?.cancel()
        torrentAutoSearchTask = nil
        cancelStreamResolutionAndResetPlayerOpeningState()
        activeSessionToastTask?.cancel()
        activeSessionToastTask = nil
    }

    private func retryDetailLoad(_ vm: DetailViewModel) {
        Task {
            if metadataConfiguration.yawfCatalog != nil { await reloadDetailForLatestMetadataKey() }
            else { await vm.retryLastFailedOperation(configuration: metadataConfiguration) }
        }
    }

    private func reloadDetailForLatestMetadataKey() async {
        torrentAutoSearchTask?.cancel()
        torrentAutoSearchTask = nil

        let configuration = (try? await loadDetailConfiguration()) ?? MetadataProviderConfiguration()
        guard !Task.isCancelled else { return }
        metadataConfiguration = configuration

        let vm: DetailViewModel
        if let existingViewModel = viewModel {
            vm = existingViewModel
        } else {
            #if DEBUG && targetEnvironment(simulator)
            let created = FunctionalSimulatorQA.detailEpisodeWorkspaceModel(appState: appState)
                ?? DetailViewModel(appState: appState, metadataSession: metadataSession)
            #else
            let created = DetailViewModel(appState: appState, metadataSession: metadataSession)
            #endif
            viewModel = created
            vm = created
        }

        if initialAction == .browseEpisodes { captureEpisodeGuideReturnForMount() }
        await vm.loadBrowserDetail(preview: preview, action: initialAction, origin: browserOrigin,
            returningFromPlayback: reopensEpisodeGuideAfterPlayback, configuration: configuration)
        guard !Task.isCancelled else { return }
        guard !vm.seriesOpeningReadFailed else {
            // Retry restores the details, not an earlier autoplay intent.
            if DetailInitialActionPolicy.isPlayOnOpen(initialAction) { hasHandledInitialAction = true }
            return
        }

        // Auto-search streams once metadata loads for movies only, but do not
        // keep first content render blocked behind indexer/network work.
        let shouldAutoSearchTorrents = configuration.isConfigured && initialAction == .none
            && !QARuntimeOptions.holdsTitlePageActions
            && DetailAutoSearchPolicy.shouldAutoSearch(
            previewType: preview.type,
            hasMediaItem: vm.mediaItem != nil,
            hasSelectedEpisode: vm.selectedEpisode != nil,
            hasExplicitEpisodeContext: preview.episodeId != nil || preview.episodeNumber != nil
        )

        #if DEBUG && targetEnvironment(simulator)
        var verifiesFeaturedPlay = FunctionalSimulatorQA.verifiesFeaturedReadyFallback
            && initialAction == .playBestCached && initialPlaybackRequest?.discoverPlayNext != nil
        if initialAction == .playBestCached, initialPlaybackRequest != nil,
           FunctionalSimulatorQA.checksFeaturedDownload(preview, sampleAutoplay: QARuntimeOptions.autoPlaySample) {
            let admitted = await DetailFeaturedDownloadGate.admitted(vm)
            guard !Task.isCancelled else { return }
            verifiesFeaturedPlay = admitted
        }
        #else
        let verifiesFeaturedPlay = false
        #endif
        if !QARuntimeOptions.holdsTitlePageActions || initialAction == .chooseSources || verifiesFeaturedPlay {
            await runInitialActionIfNeeded(vm)
        }

        if initialAction != .chooseSources { await runQAActionsIfNeeded(vm) }

        if shouldAutoSearchTorrents {
            scheduleAutoTorrentSearch(vm)
        }
    }

    private func loadDetailConfiguration() async throws -> MetadataProviderConfiguration {
        if prefersReleaseScheduleCatalog {
            let schedule = try await appState.releaseCalendarConfiguration()
            if schedule.yawfCatalog != nil { return schedule }
        }
        return try await appState.browserMetadataConfiguration()
    }

    /// A finished-screen poster from a player this page started: open it through the
    /// page's own More Like This route (journey J36).
    private func takePlayerRelatedTitle() {
        guard let route = appState.pendingPlayerRelatedTitle, route.originTitleID == preview.id else { return }
        appState.pendingPlayerRelatedTitle = nil
        onSelectRelatedTitle(route.title)
    }

    // Keep navigation outside the scroll content and its loading/refresh overlays.
    private var detailBackButton: some View {
        let cancels = initialAction == .chooseSources
        return VPDismissButton(action: performDetailBack) { barLabel(cancels ? "Cancel" : "Back", cancels ? "xmark" : "chevron.backward", side: .leading) }
            .modifier(VPBackShortcut(action: performDetailBack))
            .modifier(DetailBarButton(label: PlayerDockText.text(cancels ? "Cancel" : "Back", language)))
            .accessibilityHint(cancels ? "Returns to browsing without starting playback." : "Returns to the previous screen.")
            .accessibilityIdentifier(cancels ? "detail.sources.cancel" : "detail.back")
    }

    /// `side`: Back at the leading edge, every button on the right at the trailing one, so that the last
    /// lines up with the page's margin and the gaps between them stay equal.
    @ViewBuilder private func barLabel(_ title: String, _ symbol: String, side: HorizontalAlignment) -> some View {
        #if os(macOS)
        Label(PlayerDockText.text(title, language), systemImage: symbol)
        #else
        DetailPlainBarGlyph(systemImage: symbol, onArtwork: !showsPlainPage, side: side)
        #endif
    }

    /// Every button of the title page's bar: our own outline, so the corner preference holds.
    private struct DetailBarButton: ViewModifier {
        let label: String
        func body(content: Content) -> some View {
            #if os(macOS)
            content
            #else
            content.buttonStyle(.plain).hoverEffect(.highlight).accessibilityLabel(label)
            #endif
        }
    }

    @ViewBuilder
    private func detailContent(_ vm: DetailViewModel) -> some View {
        Group {
            if let sourceRecovery {
                sourceRecoveryContent(vm, selection: sourceRecovery)
            } else if DetailCatalogSetupPolicy.showsSetupCard(vm) {
                // No catalog: one setup card, not an alert over an empty page.
                DetailPlainPage {
                    VStack(alignment: .leading, spacing: VPSpace.roomy) {
                        VPPageHeading(title: preview.title)
                        MetadataSetupCard(purpose: .details, onOpenSettings: { isShowingMetadataSettings = true },
                                          onRetry: { Task { await reloadDetailForLatestMetadataKey() } })
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(VPSpace.roomy)
                }
                .sheet(isPresented: $isShowingMetadataSettings, onDismiss: {
                    Task { await reloadDetailForLatestMetadataKey() }
                }) {
                    MetadataSettingsSheet(doneAccessibilityID: "detail.metadataSettings.done",
                                          onDone: { isShowingMetadataSettings = false })
                }
            } else if DetailCatalogSetupPolicy.showsFailureCard(vm), let failure = vm.error {
                DetailPlainPage {
                    VStack(alignment: .leading, spacing: VPSpace.roomy) {
                        VPPageHeading(title: preview.title)
                        DetailLoadFailureCard(error: failure, onRetry: { retryDetailLoad(vm) })
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(VPSpace.roomy)
                }
            } else {
                SeriesDetailLayout(
                    viewModel: vm,
                    artworkPreview: preview,
                    title: preview.title,
                    metadataConfiguration: metadataConfiguration,
                    mediaType: preview.type,
                    streamResultsAnchor: streamResultsAnchor,
                    isPlayerOpening: $isPlayerOpening,
                    playerOpeningError: $playerOpeningError,
                    openingTorrentID: openingTorrentID,
                    openingTorrentAction: openingTorrentAction,
                    onPlayPrimary: { playPrimary(vm, returnsToEpisodeGuide: initialAction == .browseEpisodes) },
                    onPlayNext: { playPrimary(vm, next: $0, returnsToEpisodeGuide: initialAction == .browseEpisodes) },
                    onCancelOpening: primaryPlaybackCancellation,
                    onShowSources: initialAction == .chooseSources ? nil : {
                        clearPlayerOpeningError()
                        showPlaybackSources(vm, search: true, returnsToEpisodeGuide: initialAction == .browseEpisodes)
                    },
                    onPlayTorrent: { torrent, action in playTorrent(torrent, action: action, vm: vm) },
                    onShowRatingSheet: { isShowingRatingSheet = true },
                    onSelectRelatedTitle: onSelectRelatedTitle,
                    showsRelatedTitles: showsRelatedTitles,
                    sourceScrollRequest: sourceScrollRequest + primaryFailureScrollRequest,
                    opensEpisodeGuide: initialAction == .browseEpisodes,
                    onPlayFromEpisodeGuide: { playPrimary(vm, returnsToEpisodeGuide: true) },
                    onShowSourcesFromEpisodeGuide: initialAction == .chooseSources ? nil : {
                        clearPlayerOpeningError()
                        showPlaybackSources(vm, search: true, returnsToEpisodeGuide: true)
                    },
                    episodeGuideReturnID: mountedEpisodeGuideReturnID,
                    consumeEpisodeGuideReturn: { id in
                        guard let browserOrigin else { return false }
                        let consumed = appState.consumeEpisodeGuideReturn(id, for: browserOrigin, mountID: mountID)
                        mountedEpisodeGuideReturnID = nil
                        return consumed
                    },
                    onRefreshSavedEpisodeGuide: {
                        metadataReloadTask?.cancel()
                        metadataReloadTask = Task { await vm.refreshSavedEpisodeGuide() }
                    },
                    usesYAWF: serverWatchlistEnabled
                )
            }
        }
        // Force a fresh detail scroll container per preview so a newly opened
        // show does not inherit the prior title's vertical offset.
        .id(previewTaskIdentity)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if sourceRecovery == nil, initialAction == .chooseSources, openingTorrentID != nil,
               let cancel = sourceOpeningCancellation(vm) {
                DetailSourceOpeningBar(action: openingTorrentAction, onCancel: cancel)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if vm.mediaItem?.type == .movie, let recovery = vm.movieSavedPositionRecovery {
                MovieSavedPositionNotice(state: recovery) {
                    guard vm.movieSavedPositionRecovery == .retryAvailable else { return }
                    historyReloadTask?.cancel()
                    historyReloadTask = Task {
                        await vm.retryMovieSavedPosition()
                        if initialAction == .chooseSources, vm.movieSavedPositionRecovery == nil,
                           viewModel === vm, !Task.isCancelled {
                            await runInitialActionIfNeeded(vm)
                        }
                    }
                }
                .padding(.horizontal, VPSpace.roomy)
            } else if vm.seriesOpeningReadFailed {
                SeriesReturnRecoveryNotice(isRetrying: vm.isLoading(.detail)) { retrySeriesOpeningCheckpoint(vm) }
                    .padding(.horizontal, VPSpace.roomy)
            } else if let recovery = vm.seriesReturnRecovery {
                SeriesReturnRecoveryNotice(isRetrying: recovery != .retryAvailable, showsRetry: recovery != .checking,
                                           canChooseEpisode: !vm.episodes.isEmpty) {
                    guard vm.seriesReturnRecovery == .retryAvailable else { return }
                    playbackReturnTask?.cancel()
                    playbackReturnTask = Task { await vm.retrySeriesPositionAfterPlayback() }
                }
                .padding(.horizontal, VPSpace.roomy)
            }
            if let discoverPlayNextStatus {
                ContinueWatchingShelfStatus(feedback: discoverPlayNextStatus, isUpdating: false, onUndo: { _ in },
                                            onDismiss: { self.discoverPlayNextStatus = nil })
                    .padding(.horizontal, VPSpace.roomy)
            }
        }
        #if DEBUG && targetEnvironment(simulator)
        .task { await exerciseSeriesOpeningReadRecovery(vm) }
        #endif
        .task(id: DownloadedPrimaryRefresh(identity: vm.primaryPlaybackIdentity, modeRevision: downloadPlaybackModeRevision)) {
            guard !disablesAutomaticLoading, sourceRecovery == nil else { return }
            await vm.refreshDownloadedPrimaryCopy()
        }
        .onReceive(NotificationCenter.default.publisher(for: .playerPlaybackModeDidChange)) { notification in
            guard (notification.object as? SettingsManager) === appState.settingsManager else { return }
            downloadPlaybackModeRevision &+= 1
        }
        .overlay {
            if DetailRefreshLoadingPresentationPolicy.shouldShowBlockingOverlay(
                isLoadingDetail: vm.isLoading(.detail),
                isLoadingSeasonEpisodes: vm.isLoading(.seasonEpisodes),
                hasMediaItem: vm.mediaItem != nil
            ) {
                LoadingOverlay(
                    title: DetailRefreshLoadingPresentationPolicy.blockingOverlayTitle(
                        isLoadingSeasonEpisodes: vm.isLoading(.seasonEpisodes)
                    ),
                    message: "Fetching metadata and availability."
                )
            } else {
                EmptyView()
            }
        }
        .overlay(alignment: .top) {
            if !vm.seriesOpeningReadFailed && vm.movieSavedPositionRecovery == nil
                && DetailRefreshLoadingPresentationPolicy.shouldShowRefreshIndicator(
                isLoadingDetail: vm.isLoading(.detail),
                isLoadingSeasonEpisodes: vm.isLoading(.seasonEpisodes),
                hasMediaItem: vm.mediaItem != nil
            ) {
                InlineLoadingStatusView(title: DetailRefreshLoadingPresentationPolicy.refreshTitle)
                    .padding(.top, 16)
                    .transition(.move(edge: .top).combined(with: .opacity))
            } else {
                EmptyView()
            }
        }
        .environment(\.vpOffersAIRequests, appState.hasConfiguredAIProvider)
        .appErrorAlert(
            vm.errorTitle,
            error: Binding(
                // While a version is opening, its row owns the outcome. The
                // model publishes a failed lookup before the row has replaced
                // it with a plain sentence, and an alert shown in that gap
                // quotes the provider's request.
                get: { isPlayerOpening || DetailCatalogSetupPolicy.replacesAlert(vm) ? nil : vm.error },
                set: { vm.error = $0 }
            ),
            onRetry: { retryDetailLoad(vm) }
        )
        .overlay(alignment: .top) {
            if showActiveSessionToast {
                HStack(spacing: 8) {
                    Image(systemName: "play.circle.fill")
                        .font(.caption.weight(.semibold))
                    Text(DetailPresentationPolicy.activeSessionToastText)
                        .font(.caption.weight(.semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.ultraThinMaterial, in: VPPillShape())
                .overlay {
                    VPPillShape()
                        .strokeBorder(.white.opacity(0.22), lineWidth: 0.5)
                }
                .shadow(color: .black.opacity(0.2), radius: 8, y: 2)
                .padding(.top, 16)
                .transition(.move(edge: .top).combined(with: .opacity))
            } else {
                EmptyView()
            }
        }
        .animation(.easeInOut(duration: 0.25), value: showActiveSessionToast)
    }

    private func sourceRecoveryContent(_ vm: DetailViewModel, selection: PlayerEpisodeSourceSelection) -> some View {
        let matches = !vm.seriesOpeningReadFailed && vm.movieSavedPositionRecovery == nil
            && selection.matchesCurrentVideo(item: vm.mediaItem, episode: vm.selectedEpisode)
        let episodeLabel = matches ? vm.selectedEpisode?.shortLabel : nil
        return ScrollView {
            VStack(alignment: .leading, spacing: VPSpace.section) {
                CurrentSourceRecoveryHeading(title: selection.preview.title,
                    episode: episodeLabel ?? selection.preview.episodeTitle,
                    hasVisibleSources: matches && !vm.torrentSearch.results.isEmpty)
                if matches {
                    DetailTorrentsSection(viewModel: vm, mediaType: preview.type, streamResultsAnchor: streamResultsAnchor,
                        isPlayerOpening: $isPlayerOpening, playerOpeningError: $playerOpeningError,
                        openingTorrentID: openingTorrentID, openingTorrentAction: openingTorrentAction,
                        isSourceRecovery: true, playbackContext: .recovery,
                        onPlayTorrent: { torrent, action in playTorrent(torrent, action: action, vm: vm) })
                    if vm.sourceSearchFailure == nil {
                        Button("Search Again", systemImage: "arrow.clockwise") {
                            clearPlayerOpeningError()
                            Task { await vm.searchTorrents() }
                        }
                        .buttonStyle(VPButtonStyle(kind: .secondary))
                        .disabled(isPlayerOpening || vm.isLoading(.torrentSearch))
                    }
                } else if !vm.seriesOpeningReadFailed && vm.movieSavedPositionRecovery == nil {
                    ContentUnavailableView {
                        Label("Couldn't Confirm This Video", systemImage: "film")
                    } description: {
                        Text("VPStudio couldn't verify the exact movie or episode. No other video will be opened.")
                    } actions: {
                        Button("Try Again") {
                            metadataReloadTask?.cancel()
                            metadataReloadTask = Task {
                                hasHandledInitialAction = false
                                await reloadDetailForLatestMetadataKey()
                            }
                        }
                        .disabled(vm.isLoading(.detail))
                    }
                }
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding(VPSpace.roomy)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if matches, let cancel = sourceOpeningCancellation(vm) {
                DetailSourceOpeningBar(action: openingTorrentAction, onCancel: cancel)
            }
        }
    }

    private func retrySeriesOpeningCheckpoint(_ vm: DetailViewModel) {
        guard vm.seriesOpeningReadFailed, !vm.isLoading(.detail) else { return }
        metadataReloadTask?.cancel()
        metadataReloadTask = Task {
            await vm.retrySeriesOpeningCheckpoint()
            if initialAction == .chooseSources, !vm.seriesOpeningReadFailed, !Task.isCancelled {
                await runInitialActionIfNeeded(vm)
            }
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    private func exerciseSeriesOpeningReadRecovery(_ vm: DetailViewModel) async {
        guard FunctionalSimulatorQA.isEnabled, preview.type == .series,
              Bundle.main.bundleIdentifier?.hasPrefix("com.tgk30.VPStudio.QuietExploreQA.") == true,
              ProcessInfo.processInfo.environment["VPSTUDIO_QA_SERIES_OPENING_READ_RECOVERY"] == "1" else { return }
        let marker = URL.documentsDirectory.appending(path: "QA", directoryHint: .isDirectory)
            .appendingPathComponent("retry-series-opening-checkpoint")
        var reportedFailure = false
        let deadline = ContinuousClock.now + .seconds(50)
        while !Task.isCancelled, ContinuousClock.now < deadline {
            if vm.seriesOpeningReadFailed {
                if !reportedFailure {
                    reportedFailure = true
                    PlaybackTrace.emit("QA series opening checkpoint unavailable")
                }
                if FileManager.default.fileExists(atPath: marker.path) {
                    PlaybackTrace.emit("QA series opening checkpoint retry action")
                    retrySeriesOpeningCheckpoint(vm)
                    return
                }
            }
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
        }
    }
    #endif

    private func playbackSourcesPanel(_ vm: DetailViewModel, panel: DetailSourcePanelPresentation) -> some View {
        DetailSourcesPanel(title: preview.title, episodeTitle: preview.type == .series ? vm.selectedEpisode?.displayTitle : nil,
                           versions: vm.torrentSearch,
                           isSearching: vm.isLoading(.torrentSearch),
                           isPlayerOpening: isPlayerOpening, canRefresh: vm.sourceLimitsFailure == nil,
                           openingAction: openingTorrentAction, onCancelOpening: sourceOpeningCancellation(vm, panel: panel),
                           onRefresh: {
            guard vm.sourceLimitsFailure == nil, panel.owns(sourcePanelPresentation, selection: vm.primaryPlaybackIdentity) else { return }
            clearPlayerOpeningError(keepingSavedResume: true)
            Task {
                guard panel.owns(sourcePanelPresentation, selection: vm.primaryPlaybackIdentity) else { return }
                await vm.searchTorrents()
            }
        }, onClose: { closePlaybackSources(expectedID: panel.id) }) {
            if let recovery = savedResumeRecovery, recovery.identity == vm.primaryPlaybackIdentity {
                DetailSavedResumeRecoveryCard(failure: recovery.failure, position: recovery.position,
                    isOpening: isPlayerOpening, settings: appState.settingsManager, onRetry: {
                        guard vm.primaryPlaybackIdentity == recovery.identity else { return }
                        playPrimary(vm, returnsToEpisodeGuide: panel.returnsToEpisodeGuide, sourcePanel: panel)
                    })
            }
            DetailTorrentsSection(viewModel: vm, mediaType: preview.type, streamResultsAnchor: streamResultsAnchor,
                isPlayerOpening: $isPlayerOpening, playerOpeningError: $playerOpeningError,
                openingTorrentID: openingTorrentID, openingTorrentAction: openingTorrentAction,
                showsUnscopedErrorWhenEmpty: true,
                showsSectionHeading: false,
                showsSelectedEpisode: false,
                usesSourcePanelNavigation: true,
                onPlayTorrent: { torrent, action in playTorrent(torrent, action: action, vm: vm, sourcePanel: panel) })
        }
        .task(id: panel.id) {
            guard panel.owns(sourcePanelPresentation, selection: vm.primaryPlaybackIdentity), savedResumeRecovery == nil,
                  playerOpeningError == nil, !isPlayerOpening else { return }
            await vm.bindVersionList(panel, origin: browserOrigin)
        }
        #if DEBUG && targetEnvironment(simulator)
        .task {
            if FunctionalSimulatorQA.verifiesDetailPickerRouteChanges {
                await exerciseSourcePickerRoutes(vm)
                return
            }
            if FunctionalSimulatorQA.verifiesDetailSourceScopes {
                await exerciseSourceScopes(vm)
                return
            }
            let environment = ProcessInfo.processInfo.environment
            let playsReady = environment["VPSTUDIO_QA_DETAIL_SOURCE_PANEL_PLAY"] == "1"
            guard FunctionalSimulatorQA.isEnabled,
                  playsReady || environment["VPSTUDIO_QA_DETAIL_SOURCE_PANEL_CLOSE"] == "1",
                  FunctionalSimulatorQA.claimSeriesDetailAction(playsReady ? "play-source-panel" : "close-source-panel") else { return }
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            guard !Task.isCancelled, panel.owns(sourcePanelPresentation, selection: vm.primaryPlaybackIdentity) else { return }
            if playsReady {
                guard let ready = vm.torrentSearch.results.first(where: { SourceRowPolicy.primaryPlayAction(for: $0) == .play })
                else { return }
                PlaybackTrace.emit("QA detail source panel ready play")
                playTorrent(ready, action: .play, vm: vm, sourcePanel: panel)
            } else {
                PlaybackTrace.emit("QA detail source panel closed")
                closePlaybackSources(expectedID: panel.id)
            }
        }
        #endif
    }

    #if DEBUG && targetEnvironment(simulator)
    private func exerciseSourcePickerRoutes(_ vm: DetailViewModel) async {
        guard let panel = sourcePanelPresentation,
              FunctionalSimulatorQA.claimSeriesDetailAction("source-scopes") else { return }
        let markers = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("QA", isDirectory: true)
        let picker = vm.torrentSearch
        func wait(_ condition: () -> Bool) async -> Bool {
            let deadline = ContinuousClock.now + .seconds(24)
            while !Task.isCancelled, panel.owns(sourcePanelPresentation, selection: vm.primaryPlaybackIdentity),
                  ContinuousClock.now < deadline {
                if condition() { return true }
                do { try await Task.sleep(for: .milliseconds(75)) } catch { return false }
            }
            return false
        }
        func marker(_ name: String) async -> Bool {
            await wait { FileManager.default.fileExists(atPath: markers.appendingPathComponent(name).path) }
        }
        guard await wait({ picker.didSearch && !vm.isLoading(.torrentSearch) && picker.pickerFilters.instantOnly
            && picker.pickerSummary.total == 2 && picker.matchingBlockedReadyCount == 1
            && picker.results.map(\.title) == ["Native MP4"] }) else { return }
        PlaybackTrace.emit("QA picker route AVPlayer ready native only")
        guard await marker("route-show-all") else { return }
        picker.setPickerScope(readyOnly: false)
        guard picker.results.count == 2 && picker.matchingInstantCount == 1 else { return }
        PlaybackTrace.emit("QA picker route AVPlayer all includes legacy")
        guard await marker("route-ready-4k") else { return }
        picker.setPickerFilters(.init(instantOnly: false, quality: .uhd4k))
        picker.setPickerScope(readyOnly: true)
        guard picker.results.isEmpty && picker.matchingBlockedReadyCount == 1 else { return }
        PlaybackTrace.emit("QA picker route AVPlayer 4K blocked")
        if FunctionalSimulatorQA.verifiesDetailPickerEngineShortcut {
            guard await wait({ picker.results.map(\.title) == ["Legacy AVI"] && picker.matchingBlockedReadyCount == 0
                    && picker.pickerFilters.quality == .uhd4k && picker.pickerFilters.instantOnly }) else { return }
            PlaybackTrace.emit("QA picker route Direct 4K ready")
            guard await marker("route-done") else { return }
            closePlaybackSources(expectedID: panel.id)
            PlaybackTrace.emit("QA picker route Done without playback")
            return
        }
        guard await marker("route-save-direct") else { return }
        let settings = vm.sourcePlaybackSettings
        let preference = PlayerPlaybackModePreference()
        await preference.reload(from: settings)
        guard preference.mode == .apple, !Task.isCancelled else { return }
        await preference.save(.ksPlayerDirect, in: settings)
        guard preference.mode == .ksPlayerDirect,
              await wait({ picker.results.map(\.title) == ["Legacy AVI"] && picker.matchingBlockedReadyCount == 0
                && picker.pickerFilters.quality == .uhd4k && picker.pickerFilters.instantOnly }) else { return }
        PlaybackTrace.emit("QA picker route Direct 4K ready")
        guard await marker("route-save-apple") else { return }
        await preference.save(.apple, in: settings)
        guard preference.mode == .apple,
              await wait({ picker.results.isEmpty && picker.matchingBlockedReadyCount == 1
                && picker.pickerFilters.quality == .uhd4k && picker.pickerFilters.instantOnly }) else { return }
        PlaybackTrace.emit("QA picker route restored AVPlayer 4K blocked")
        guard await marker("route-done") else { return }
        closePlaybackSources(expectedID: panel.id)
        PlaybackTrace.emit("QA picker route Done without playback")
    }

    private func exerciseSourceScopes(_ vm: DetailViewModel) async {
        guard let panel = sourcePanelPresentation,
              FunctionalSimulatorQA.claimSeriesDetailAction("source-scopes") else { return }
        let markerDirectory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("QA", isDirectory: true)
        func wait(_ condition: () -> Bool) async -> Bool {
            let deadline = ContinuousClock.now + .seconds(25)
            while !Task.isCancelled, panel.owns(sourcePanelPresentation, selection: vm.primaryPlaybackIdentity),
                  ContinuousClock.now < deadline {
                if condition() { return true }
                do { try await Task.sleep(for: .milliseconds(80)) } catch { return false }
            }
            return false
        }
        func marker(_ name: String) -> Bool {
            FileManager.default.fileExists(atPath: markerDirectory.appendingPathComponent(name).path)
        }

        let picker = vm.torrentSearch
        guard await wait({ picker.didSearch && picker.pickerSummary.total >= 2 && !vm.isLoading(.torrentSearch) }),
              picker.pickerFilters.instantOnly,
              picker.results.allSatisfy(\.isInstantPlaybackCandidate) else { return }
        PlaybackTrace.emit("QA source scopes ready default rows=\(picker.results.count) total=\(picker.pickerSummary.total)")
        guard await wait({ marker("show-all-sources") }) else { return }
        picker.setPickerScope(readyOnly: false)
        guard picker.results.contains(where: { SourceRowPolicy.primaryPlayAction(for: $0) == .waitAndPlay }) else { return }
        PlaybackTrace.emit("QA source scopes explicit all rows=\(picker.results.count)")
        guard await wait({ marker("show-ready-sources") }) else { return }
        picker.setPickerScope(readyOnly: true)
        guard picker.results.allSatisfy(\.isInstantPlaybackCandidate) else { return }
        PlaybackTrace.emit("QA source scopes returned to ready rows=\(picker.results.count)")
        if let ready = picker.results.first(where: { SourceRowPolicy.primaryPlayAction(for: $0) == .play }) {
            guard await wait({ marker("play-ready-source") }) else { return }
            playTorrent(ready, action: .play, vm: vm, sourcePanel: panel)
        } else {
            guard await wait({ marker("done-with-sources") }) else { return }
            closePlaybackSources(expectedID: panel.id)
            PlaybackTrace.emit("QA source scopes Done without playback")
        }
    }
    #endif

    private func showPlaybackSources(_ vm: DetailViewModel, search: Bool = false, returnsToEpisodeGuide: Bool = false) {
        guard let identity = vm.primaryPlaybackIdentity else { return }
        vm.torrentSearch.beginPickerPresentation()
        if search { vm.showSourceChoices() }
        if initialAction == .chooseSources {
            primaryFailureScrollRequest += 1
        } else {
            let panel = DetailSourcePanelPresentation(identity: identity, returnsToEpisodeGuide: returnsToEpisodeGuide)
            if sourcePanelIdentity != identity || sourcePanelPresentation?.returnsToEpisodeGuide != panel.returnsToEpisodeGuide {
                sourcePanelPresentation = panel
            }
        }
    }

    private func closePlaybackSources(expectedID: UUID? = nil) {
        guard let panel = sourcePanelPresentation, expectedID == nil || panel.id == expectedID else { return }
        viewModel?.torrentSearch.onVersionEdit = nil
        sourcePanelPresentation = nil
        cancelStreamResolutionAndResetPlayerOpeningState()
    }

    private func detailShareItem(_ vm: DetailViewModel) -> String {
        DetailPresentationPolicy.shareItem(
            previewID: preview.id,
            previewTitle: preview.title,
            previewType: preview.type,
            previewTMDBID: preview.tmdbId,
            mediaTitle: vm.mediaItem?.title,
            mediaID: vm.mediaItem?.id,
            mediaTMDBID: vm.mediaItem?.tmdbId
        )
    }

    private func playPrimary(_ vm: DetailViewModel, next: DetailNextPlaybackAction? = nil, returnsToEpisodeGuide: Bool = false,
                             sourcePanel: DetailSourcePanelPresentation? = nil) {
        guard appState.activePlayerSession == nil else {
            showActiveSessionToast(for: appState.activePlayerSession)
            return
        }
        guard !isPlayerOpening, let origin = vm.primaryPlaybackIdentity,
              sourcePanel?.owns(sourcePanelPresentation, selection: origin) ?? true,
              next.map({ $0.origin == origin }) ?? true else { return }
        let generation = appState.dataMutationGeneration
        clearPlayerOpeningError()
        openingTorrentID = nil
        openingTorrentAction = nil
        torrentAutoSearchTask?.cancel()
        torrentAutoSearchTask = nil
        startStreamResolution {
            let identity: DetailPrimaryPlaybackIdentity
            if let next {
                do {
                    guard let prepared = try await vm.prepareNextEpisodeForPlayback(next) else { return }
                    identity = prepared
                } catch {
                    guard !Task.isCancelled, appState.dataMutationGeneration == generation,
                          vm.nextPlaybackAction == next else { return }
                    isNextEpisodePreparationError = true
                    playerOpeningError = "Couldn't open the next episode. Try again."
                    return
                }
            } else {
                identity = origin
            }
            @MainActor func ownsSelection() -> Bool {
                !Task.isCancelled && vm.primaryPlaybackIdentity == identity && appState.dataMutationGeneration == generation
                    && (sourcePanel?.owns(sourcePanelPresentation, selection: identity) ?? true)
            }
            guard ownsSelection() else { return }
            let position = vm.primaryPlaybackResumeTime
            let resume = vm.primaryPlaybackResumeTime != nil
            let fence = resume ? beginSavedResumeConfirmation() : nil
            let source = await vm.resolvePrimaryPlaybackSource(isExplicitResume: resume, historyCommitFence: fence)
            guard ownsSelection() else { return }
            switch source {
            case .downloaded(let stream):
                await openPlayer(for: stream, availableStreams: [stream], vm: vm,
                                 isExplicitResume: resume, confirmedResumePosition: position, historyCommitFence: fence,
                                 returnsToEpisodeGuide: returnsToEpisodeGuide, canOpen: ownsSelection)
            case .instant(let stream, let release):
                await openPlayer(for: stream, vm: vm, selectedRelease: release, automaticPlay: !resume, isExplicitResume: resume,
                                 confirmedResumePosition: position, historyCommitFence: fence,
                                 returnsToEpisodeGuide: returnsToEpisodeGuide, canOpen: ownsSelection)
            case .savedResume(let stream, let position):
                await openPlayer(for: stream, availableStreams: [stream], vm: vm,
                                 isExplicitResume: true, confirmedResumePosition: position,
                                 historyCommitFence: fence,
                                 returnsToEpisodeGuide: returnsToEpisodeGuide, canOpen: ownsSelection)
            case .savedResumeFailed(let failure):
                showSavedResumeFailure(failure, vm: vm, returnsToEpisodeGuide: returnsToEpisodeGuide)
            case .noInstantSource:
                playerOpeningError = noInstantSourceMessage(vm)
                showPlaybackSources(vm, returnsToEpisodeGuide: returnsToEpisodeGuide)
            case .noReadySourceForPlaybackMode(let mode):
                playerOpeningError = DetailPlaybackCopyPolicy.noReadySourceMessage(for: mode)
                showPlaybackSources(vm, returnsToEpisodeGuide: returnsToEpisodeGuide)
            case .noPlayableDownloadOrReadySource(let mode):
                playerOpeningError = DetailPlaybackCopyPolicy.unsupportedDownloadMessage(for: mode)
                showPlaybackSources(vm, returnsToEpisodeGuide: returnsToEpisodeGuide)
            case .savedDownloadUnavailable(let mode):
                showUnavailableResumeDownload(vm, mode: mode, returnsToEpisodeGuide: returnsToEpisodeGuide)
            case .downloadLibraryUnavailable:
                playerOpeningError = ContinueWatchingResumeError.downloadLibraryUnavailable.errorDescription
            case .playbackSettingsUnavailable:
                playerOpeningError = EmbeddedPlaybackAdmission.settingsUnavailable.message
            case .readyLinkTimedOut:
                showReadyLinkTimeout(vm, returnsToEpisodeGuide: returnsToEpisodeGuide)
            case .resolutionFailed:
                playerOpeningError = DetailPlaybackCopyPolicy.streamResolutionFailedMessage(for: .playTorrent)
                showPlaybackSources(vm, returnsToEpisodeGuide: returnsToEpisodeGuide)
            case .superseded:
                break
            }
        }
    }

    private func playTorrent(_ torrent: TorrentResult, action: SourceRowPolicy.PlayAction, vm: DetailViewModel,
                             sourcePanel: DetailSourcePanelPresentation? = nil) {
        guard appState.activePlayerSession == nil else {
            showActiveSessionToast(for: appState.activePlayerSession)
            return
        }
        guard !isPlayerOpening, let identity = vm.primaryPlaybackIdentity,
              sourcePanel?.owns(sourcePanelPresentation, selection: vm.primaryPlaybackIdentity) ?? true else { return }
        let generation = appState.dataMutationGeneration

        // Immediately disable all play buttons and clear any previous error. Scope the inline
        // feedback to this specific row so only it shows the spinner / error.
        clearPlayerOpeningError(keepingSavedResume: true)
        openingTorrentID = torrent.id
        openingTorrentAction = action
        let choice = vm.torrentSearch.manualChoice(for: torrent)
        let reportUnsupportedReadyFile = action.intent == .readyOnly ? vm.resolvedReadyFileRejectionHandler(for: torrent) : nil

        startStreamResolution {
            @MainActor func ownsSelection() -> Bool {
                !Task.isCancelled && vm.primaryPlaybackIdentity == identity && appState.dataMutationGeneration == generation
                    && (sourcePanel?.owns(sourcePanelPresentation, selection: vm.primaryPlaybackIdentity) ?? true)
            }
            guard ownsSelection() else { return }
            let source = await vm.resolveManualPlaybackSource(torrent: torrent, intent: action.intent, choice: choice,
                preferringReadyFile: sourceRecovery == nil && vm.primaryPlaybackResumeTime == nil
                    ? vm.torrentSearch.readyFilePreference() : nil)
            guard ownsSelection() else { return }
            switch source {
            case .ready(let stream):
                await openPlayer(for: stream, vm: vm, selectedRelease: torrent, choice: choice,
                                 returnsToEpisodeGuide: sourcePanel?.returnsToEpisodeGuide == true,
                                 onRejected: reportUnsupportedReadyFile, canOpen: ownsSelection)
            case .readyLinkTimedOut:
                playerOpeningError = PlayerEpisodeContinuationError.readyLinkTimedOut.errorDescription
            case .failed:
                // Stream resolution returned nil — show error in this row (openingTorrentID
                // stays set so the failed row keeps its error + Try Again).
                playerOpeningError = DetailPlaybackCopyPolicy.versionFailureMessage(
                    providerDescription: vm.error?.errorDescription, for: .playTorrent)
                // The row shows the failure with Try Again; the page's error
                // alert would repeat it on top, quoting the provider's request.
                vm.error = nil
            case .superseded:
                break
            }
        }
    }

    @discardableResult
    private func startStreamResolution(_ operation: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        streamResolutionTask?.cancel()
        resumeHistoryCommitFence = nil
        let id = UUID()
        streamResolutionID = id
        isPlayerOpening = true
        let task = Task { @MainActor in
            defer {
                // A cancelled lookup may finish after a new Play tap.
                if streamResolutionID == id {
                    resumeHistoryCommitFence = nil
                    streamResolutionID = nil
                    streamResolutionTask = nil
                    isPlayerOpening = false
                }
            }
            guard !Task.isCancelled else { return }
            await operation()
        }
        streamResolutionTask = task
        return task
    }

    private func beginSavedResumeConfirmation() -> ResumeHistoryCommitFence {
        let fence = ResumeHistoryCommitFence()
        resumeHistoryCommitFence = fence
        return fence
    }

    private func cancelPrimaryPlayback() {
        guard streamResolutionID != nil, isPlayerOpening, openingTorrentID == nil else { return }
        cancelStreamResolutionAndResetPlayerOpeningState()
    }

    private var primaryPlaybackCancellation: (() -> Void)? {
        guard streamResolutionID != nil, openingTorrentID == nil else { return nil }
        return { cancelPrimaryPlayback() }
    }

    private func sourceOpeningCancellation(_ vm: DetailViewModel, panel: DetailSourcePanelPresentation? = nil) -> (() -> Void)? {
        guard isPlayerOpening, let id = streamResolutionID, let selection = vm.primaryPlaybackIdentity else { return nil }
        return {
            guard isPlayerOpening, streamResolutionID == id, viewModel === vm, vm.primaryPlaybackIdentity == selection,
                  panel?.owns(sourcePanelPresentation, selection: selection) ?? (sourcePanelPresentation == nil) else { return }
            cancelStreamResolutionAndResetPlayerOpeningState(keepingSavedResume: true)
        }
    }

    private func cancelStreamResolutionAndResetPlayerOpeningState(keepingSavedResume: Bool = false) {
        let cancelsManualSource = streamResolutionID != nil && openingTorrentID != nil
        resumeHistoryCommitFence = nil
        streamResolutionID = nil
        streamResolutionTask?.cancel()
        streamResolutionTask = nil
        if cancelsManualSource { viewModel?.cancelManualSourceResolution() }
        isPlayerOpening = false
        clearPlayerOpeningError(keepingSavedResume: keepingSavedResume)
        openingTorrentID = nil
        openingTorrentAction = nil
    }

    private func clearPlayerOpeningError(keepingSavedResume: Bool = false) {
        playerOpeningError = nil
        if !keepingSavedResume { savedResumeRecovery = nil }
        isNextEpisodePreparationError = false
        offeredSourcesAfterPlaybackRejection = nil
    }

    #if DEBUG && targetEnvironment(simulator)
    private func exerciseFeaturedPlaybackCancellation() async {
        guard FunctionalSimulatorQA.verifiesFeaturedCancellation,
              let selection = initialPlaybackRequest?.discoverPlayNext,
              FunctionalSimulatorQA.claimSeriesDetailAction("featured-cancel-open") else { return }
        let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("QA", isDirectory: true)
        func waitForMarker(_ name: String) async -> Bool {
            let url = directory.appendingPathComponent(name, isDirectory: false)
            let deadline = ContinuousClock.now + .seconds(45)
            while !Task.isCancelled, ContinuousClock.now < deadline {
                if FileManager.default.fileExists(atPath: url.path) { return true }
                do { try await Task.sleep(for: .milliseconds(70)) } catch { return false }
            }
            return false
        }
        guard await waitForMarker("featured-cancel"), !Task.isCancelled, canContinueInitialPlayback(),
              let vm = viewModel, let episode = vm.selectedEpisode,
              isPlayerOpening, openingTorrentID == nil else { return }
        cancelPrimaryPlayback()
        PlaybackTrace.emit("QA Featured opening cancelled season=\(episode.seasonNumber) episode=\(episode.episodeNumber)")
        guard await waitForMarker("featured-retry"), !Task.isCancelled, !isPlayerOpening,
              appState.activePlayerSession == nil, vm.selectedEpisode?.id == episode.id,
              await confirmDiscoverPlayNext(selection, vm: vm, ownsRequest: canContinueInitialPlayback) else { return }
        PlaybackTrace.emit("QA Featured opening retried season=\(episode.seasonNumber) episode=\(episode.episodeNumber)")
        playPrimary(vm)
    }
    #endif
}

private extension DetailView {
    struct DownloadedPrimaryRefresh: Equatable {
        let identity: DetailPrimaryPlaybackIdentity?
        let modeRevision: UInt64
    }

    var previewTaskIdentity: String {
        let identity = DetailQASamplePolicy.previewTaskIdentity(
            preview: preview,
            initialAction: initialAction
        )
        return initialPlaybackRequest.map { "\(identity)-\($0.id.uuidString)" } ?? identity
    }

    @MainActor
    func canContinueInitialPlayback() -> Bool {
        guard !Task.isCancelled, let initialPlaybackRequest else { return false }
        return ownsPlaybackRequest(initialPlaybackRequest)
    }

    @MainActor
    func runInitialActionIfNeeded(_ vm: DetailViewModel) async {
        guard !hasHandledInitialAction, !Task.isCancelled else { return }
        if initialAction == .chooseSources {
            guard vm.mediaItem != nil else { return }
            if let sourceRecovery {
                guard vm.primaryPlaybackIdentity != nil else { return }
                hasHandledInitialAction = true
                guard sourceRecovery.matchesCurrentVideo(item: vm.mediaItem, episode: vm.selectedEpisode) else { return }
                vm.showSourceChoices()
                return
            }
            switch vm.openInitialSourceChoices(for: preview) {
            case .deferred:
                return
            case .unavailable:
                hasHandledInitialAction = true
                playerOpeningError = preview.type == .movie
                    ? "Couldn’t open sources for this movie. Reopen it from Search and try again."
                    : "This episode is unavailable. Select another episode or try again."
            case .openedMovie:
                hasHandledInitialAction = true
                sourceScrollRequest += 1
            case .openedEpisode(let coordinate):
                hasHandledInitialAction = true
                sourceScrollRequest += 1
                if QARuntimeOptions.isEnabled {
                    PlaybackTrace.emit("QA episode sources opened season=\(coordinate.season) episode=\(coordinate.episode)")
                }
            }
            return
        }
        if DetailInitialActionPolicy.isPlayOnOpen(initialAction) {
            // Wait for hydrated metadata before spending the tap. The browser
            // owns the claim across scene rebuilds and metadata reloads.
            guard vm.mediaItem != nil else { return }
            hasHandledInitialAction = true
            guard let initialPlaybackRequest,
                  initialPlaybackRequest.claim(isCurrent: { ownsPlaybackRequest(initialPlaybackRequest) }) else { return }
            // Retrying a saved position restores the controls, not this
            // earlier one-tap opening request.
            guard vm.movieSavedPositionRecovery == nil else { return }
        }
        // Only a new series can default to the first episode. A failed exact
        // restoration must leave the episode choice to the viewer.
        if DetailInitialActionPolicy.mayDefaultToFirstEpisode(initialAction, preview: preview),
           let defaultEpisode = vm.firstEpisodeForUnstartedSeries {
            vm.selectEpisodeFromVisibleGuide(defaultEpisode)
        }
        let outcome = DetailInitialActionPolicy.resumePlaybackOutcome(
            action: initialAction,
            hasMediaItem: vm.mediaItem != nil,
            previewType: preview.type,
            hasSelectedEpisode: vm.selectedEpisode != nil,
            hasActivePlayerSession: appState.activePlayerSession != nil
        )
        let handling = DetailInitialActionHandlingPolicy.handling(for: outcome)

        guard handling != .deferUntilMediaLoads else {
            return
        }
        hasHandledInitialAction = true

        switch handling {
        case .deferUntilMediaLoads, .ignore:
            return
        case .showMissingEpisodeError:
            playerOpeningError = DetailPlaybackCopyPolicy.missingEpisodeMessage
            return
        case .showActiveSessionToast:
            showActiveSessionToast(for: appState.activePlayerSession)
            return
        case .beginPlayback:
            await runInitialStreamResolution(vm, isResume: true)
        case .beginBestCachedPlayback:
            await runInitialStreamResolution(vm, isResume: false)
        }
    }

    @MainActor
    private func runInitialStreamResolution(_ vm: DetailViewModel, isResume: Bool) async {
        guard canContinueInitialPlayback(), !isPlayerOpening else { return }
        clearPlayerOpeningError()
        openingTorrentID = nil
        openingTorrentAction = nil
        let task = startStreamResolution {
            if isResume {
                await beginInitialPlayback(vm)
            } else {
                await beginBestCachedPlayback(vm)
            }
        }
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Resume through an instant source, or leave the source choice to the user.
    @MainActor
    private func beginInitialPlayback(_ vm: DetailViewModel) async {
        guard canContinueInitialPlayback(), let identity = vm.primaryPlaybackIdentity else { return }
        func ownsResume() -> Bool { canContinueInitialPlayback() && vm.primaryPlaybackIdentity == identity }
        let position = vm.primaryPlaybackResumeTime
        let fence = beginSavedResumeConfirmation()
        let source = await vm.resolvePrimaryPlaybackSource(isExplicitResume: true, historyCommitFence: fence)
        guard ownsResume() else { return }
        switch source {
        case .downloaded(let stream):
            await openPlayer(for: stream, availableStreams: [stream], vm: vm,
                             isExplicitResume: true, confirmedResumePosition: position,
                             historyCommitFence: fence, canOpen: ownsResume)
        case .instant(let stream, let release):
            await openPlayer(for: stream, vm: vm, selectedRelease: release, isExplicitResume: true,
                             confirmedResumePosition: position, historyCommitFence: fence, canOpen: ownsResume)
        case .savedResume(let stream, let position):
            await openPlayer(for: stream, availableStreams: [stream], vm: vm,
                             isExplicitResume: true, confirmedResumePosition: position,
                             historyCommitFence: fence, canOpen: ownsResume)
        case .savedResumeFailed(let failure):
            showSavedResumeFailure(failure, vm: vm)
        case .noInstantSource:
            playerOpeningError = noInstantSourceMessage(vm)
            showPlaybackSources(vm)
        case .noReadySourceForPlaybackMode(let mode):
            playerOpeningError = DetailPlaybackCopyPolicy.noReadySourceMessage(for: mode)
            showPlaybackSources(vm)
        case .noPlayableDownloadOrReadySource(let mode):
            playerOpeningError = DetailPlaybackCopyPolicy.unsupportedDownloadMessage(for: mode)
            showPlaybackSources(vm)
        case .savedDownloadUnavailable(let mode):
            showUnavailableResumeDownload(vm, mode: mode)
        case .downloadLibraryUnavailable:
            playerOpeningError = ContinueWatchingResumeError.downloadLibraryUnavailable.errorDescription
        case .playbackSettingsUnavailable:
            playerOpeningError = EmbeddedPlaybackAdmission.settingsUnavailable.message
        case .readyLinkTimedOut:
            showReadyLinkTimeout(vm)
        case .resolutionFailed:
            playerOpeningError = DetailPlaybackCopyPolicy.streamResolutionFailedMessage(for: .resumePlayback)
            showPlaybackSources(vm)
        case .superseded:
            break
        }
    }

    private func noInstantSourceMessage(_ vm: DetailViewModel) -> String {
        if vm.isDiscoveringSources { return "Still checking for ready streams." }
        if vm.sourceSearchFailure != nil { return "The source search didn’t finish. Use Search Again to retry." }
        if vm.torrentSearch.hasOtherVersions {
            return vm.torrentSearch.includesOtherVersions
                ? "No ready stream found. Choose a version below to check it."
                : "No ready stream found. Choose All Versions to see other copies for this search."
        }
        if vm.torrentSearch.sourceFilterOptions.instantStreamsOnly && vm.torrentSearch.filteredResultCount > 0 {
            return vm.unconfirmedSourceAvailabilityCount > 0
                ? "Some streams couldn’t be checked. Retry the availability check below."
                : "No instant stream matched. Review your source limits below."
        }
        if vm.torrentSearch.pickerSummary.total == 0 {
            return "No ready stream found. Use Search Again to refresh sources."
        }
        return "No ready stream found. Check a source below or use Search Again."
    }

    private func showReadyLinkTimeout(_ vm: DetailViewModel, returnsToEpisodeGuide: Bool = false) {
        playerOpeningError = DetailPlaybackCopyPolicy.readyLinkTimedOutMessage
        showPlaybackSources(vm, returnsToEpisodeGuide: returnsToEpisodeGuide)
    }

    private func showUnavailableResumeDownload(_ vm: DetailViewModel, mode: PlayerPlaybackMode?, returnsToEpisodeGuide: Bool = false) {
        playerOpeningError = mode.map { "\($0.title) can’t open the original download. Change the player in Settings to resume it, or choose another source to start over." }
            ?? "The original download isn’t available. Choose another source to start over."
        showPlaybackSources(vm, returnsToEpisodeGuide: returnsToEpisodeGuide)
    }

    private func showSavedResumeFailure(_ failure: ContinueWatchingResumeError, vm: DetailViewModel, returnsToEpisodeGuide: Bool = false) {
        playerOpeningError = failure.errorDescription
        if failure == .checkpointChanged || failure == .checkpointUnconfirmed {
            historyReloadTask?.cancel()
            historyReloadTask = Task { await vm.reloadWatchHistoryState() }
        } else if failure != .downloadLibraryUnavailable, failure != .playbackSettingsUnavailable,
                  let sourceFailure = failure.sourceFailure {
            if initialAction != .chooseSources, let identity = vm.primaryPlaybackIdentity,
               let position = vm.primaryPlaybackResumeTime {
                savedResumeRecovery = .init(identity: identity, failure: sourceFailure, position: position)
                playerOpeningError = nil
            }
            showPlaybackSources(vm, search: true, returnsToEpisodeGuide: returnsToEpisodeGuide)
        }
    }

    /// One-tap play uses the bounded ready-only resolver. Any transfer must be
    /// an explicit follow-up choice in Playback Sources, not a fallback here.
    @MainActor
    private func beginBestCachedPlayback(_ vm: DetailViewModel) async {
        guard canContinueInitialPlayback() else { return }
        let playNext = initialPlaybackRequest?.discoverPlayNext
        if let playNext,
           !(await confirmDiscoverPlayNext(playNext, vm: vm, ownsRequest: canContinueInitialPlayback)) { return }
        let source = await vm.resolvePrimaryPlaybackSource()
        guard canContinueInitialPlayback() else { return }
        switch source {
        case .downloaded(let stream):
            await openPlayer(for: stream, availableStreams: [stream], vm: vm,
                             discoverPlayNext: playNext, canOpen: canContinueInitialPlayback)
            return
        case .instant(let stream, let release):
            await openPlayer(for: stream, vm: vm, selectedRelease: release, automaticPlay: true,
                             discoverPlayNext: playNext, canOpen: canContinueInitialPlayback)
            return
        case .superseded:
            return
        default:
            break
        }

        // The ready check can outlive the continuation that opened this page.
        // Don't offer sources for a Play Next recommendation that has changed.
        if let playNext,
           !(await confirmDiscoverPlayNext(playNext, vm: vm, ownsRequest: canContinueInitialPlayback)) { return }
        switch source {
        case .noInstantSource:
            playerOpeningError = noInstantSourceMessage(vm)
            showPlaybackSources(vm)
        case .noReadySourceForPlaybackMode(let mode):
            playerOpeningError = DetailPlaybackCopyPolicy.noReadySourceMessage(for: mode)
            showPlaybackSources(vm)
        case .noPlayableDownloadOrReadySource(let mode):
            playerOpeningError = DetailPlaybackCopyPolicy.unsupportedDownloadMessage(for: mode)
            showPlaybackSources(vm)
        case .savedDownloadUnavailable(let mode):
            showUnavailableResumeDownload(vm, mode: mode)
        case .downloadLibraryUnavailable:
            playerOpeningError = ContinueWatchingResumeError.downloadLibraryUnavailable.errorDescription
        case .playbackSettingsUnavailable:
            playerOpeningError = EmbeddedPlaybackAdmission.settingsUnavailable.message
        case .readyLinkTimedOut:
            showReadyLinkTimeout(vm)
        case .resolutionFailed:
            playerOpeningError = "Couldn’t start playback. Choose a source below or use Search Again. No download was started."
            showPlaybackSources(vm)
        case .downloaded, .instant, .savedResume, .savedResumeFailed, .superseded:
            break
        }
    }

    @MainActor
    private func confirmDiscoverPlayNext(
        _ selection: DiscoverPlayNextSelection, vm: DetailViewModel, ownsRequest: @MainActor () -> Bool
    ) async -> Bool {
        guard !Task.isCancelled, ownsRequest(), !appState.isResettingAllData,
              let selected = vm.selectedEpisode else { return false }
        let generation = appState.dataMutationGeneration
        let current: Bool
        do {
            current = try await appState.database.isCurrentDiscoverPlayNext(selection, selectedEpisode: selected)
        } catch is CancellationError {
            return false
        } catch {
            guard !Task.isCancelled, ownsRequest(), appState.dataMutationGeneration == generation,
                  vm.selectedEpisode?.id == selected.id else { return false }
            discoverPlayNextStatus = .playNextUnavailable
            return false
        }
        guard !Task.isCancelled, ownsRequest(), appState.dataMutationGeneration == generation,
              vm.selectedEpisode?.id == selected.id, vm.selectedEpisode?.seasonNumber == selected.seasonNumber,
              vm.selectedEpisode?.episodeNumber == selected.episodeNumber else { return false }
        if !current {
            discoverPlayNextStatus = .playNextChanged
            await appState.discoverViewModel.loadContinueWatching {
                appState.dataMutationGeneration == generation && !appState.isResettingAllData
            }
        }
        return current
    }

    @MainActor
    func runQAActionsIfNeeded(_ vm: DetailViewModel) async {
        guard DetailQAActionsPolicy.shouldRun(
            isQAEnabled: QARuntimeOptions.isEnabled,
            didRunQAActions: didRunQAActions,
            hasMediaItem: vm.mediaItem != nil
        ) else { return }
        didRunQAActions = true

        if let season = DetailQAActionsPolicy.seasonToLoad(
            previewType: preview.type,
            selectedSeason: QARuntimeOptions.selectedSeason,
            currentSeason: vm.selectedSeason
        ) {
            await vm.loadSeason(season, configuration: metadataConfiguration)
        }

        if let episode = DetailQAActionsPolicy.episodeToSelect(
            previewType: preview.type,
            selectedEpisode: QARuntimeOptions.selectedEpisode,
            episodes: vm.episodes
        ) {
            vm.selectEpisode(episode)
            await vm.searchTorrents()
        }

        for mutation in DetailQAActionsPolicy.libraryMutations(
            autoAddWatchlist: QARuntimeOptions.autoAddWatchlist,
            autoAddFavorites: QARuntimeOptions.autoAddFavorites,
            autoRemoveWatchlist: QARuntimeOptions.autoRemoveWatchlist,
            autoRemoveFavorites: QARuntimeOptions.autoRemoveFavorites,
            isInWatchlist: vm.isInWatchlist,
            isInFavorites: vm.isInFavorites
        ) {
            let intent = switch mutation {
            case .addWatchlist:
                vm.libraryMembershipIntent(for: .watchlist, included: true)
            case .addFavorites:
                vm.libraryMembershipIntent(for: .favorites, included: true)
            case .removeWatchlist:
                vm.libraryMembershipIntent(for: .watchlist, included: false)
            case .removeFavorites:
                vm.libraryMembershipIntent(for: .favorites, included: false)
            }
            await vm.applyLibraryMembership(intent)
        }

        if let syntheticTorrent = QARuntimeOptions.syntheticTorrent {
            vm.torrents = [syntheticTorrent]
            vm.didSearch = true

            if QARuntimeOptions.autoPlaySyntheticTorrent,
               let stream = await vm.resolveStream(torrent: syntheticTorrent) {
                await openPlayer(for: stream, vm: vm)
            }
            return
        }

        guard let sampleStreams = makeQASampleStreams(using: vm),
              let sampleStream = sampleStreams.first else { return }

        if QARuntimeOptions.autoQueueSampleDownload {
            await queueQASampleDownload(sampleStream, vm: vm)
        }

        #if DEBUG && targetEnvironment(simulator)
        if FunctionalSimulatorQA.verifiesCastPlaybackReturn, preview.id != FunctionalSimulatorQA.castPlaybackTitleID { return }
        #endif

        if QARuntimeOptions.autoPlaySample, appState.claimQASamplePlayerLaunch() {
            await openPlayer(for: sampleStream, availableStreams: sampleStreams, vm: vm)
        }
    }

    func makeQASampleStreams(using vm: DetailViewModel) -> [StreamInfo]? {
        DetailQASamplePolicy.makeSampleStreams(
            sampleURLs: QARuntimeOptions.sampleURLs,
            mediaTitle: vm.mediaItem?.title ?? preview.title,
            previewType: preview.type,
            selectedEpisode: vm.selectedEpisode,
            fileNameOverride: QARuntimeOptions.sampleFileName,
            videoProfileOverride: QARuntimeOptions.sampleVideoProfile
        )
    }

    #if DEBUG && targetEnvironment(simulator)
    @MainActor
    private func exerciseSavedListRefreshWhileBrowsing(_ vm: DetailViewModel) async {
        let mediaID = "series-omdb-tt11280740"
        guard FunctionalSimulatorQA.isEnabled,
              ProcessInfo.processInfo.environment["VPSTUDIO_QA_DETAIL_LIBRARY_REFRESH"] == "1",
              vm.mediaItem?.id == mediaID, let browsing = vm.selectedEpisode,
              browsing.id == "\(mediaID)-s2e14", !vm.isInFavorites,
              FunctionalSimulatorQA.claimSeriesDetailAction("library-refresh") else { return }
        PlaybackTrace.emit("QA-DETAIL library refresh fixture before: S2E14")
        do {
            try await Task.sleep(for: .seconds(7))
            let newest = Date()
            let other = Episode(id: "\(mediaID)-s1e2", mediaId: mediaID, seasonNumber: 1, episodeNumber: 2)
            let database = appState.database
            func save(_ episode: Episode, id: String, time: Double, date: Date) async throws {
                try await database.saveWatchHistory(WatchHistory(id: id, mediaId: mediaID, episodeId: episode.id,
                    title: "Severance", progress: time, duration: 120, watchedAt: date, isCompleted: false), catalogEpisode: episode)
            }
            try await save(browsing, id: "qa-detail-current", time: 35, date: newest.addingTimeInterval(-2))
            try await save(other, id: "qa-detail-other", time: 70, date: newest)
            // This issues the real saved-list notification. Its refresh must update
            // badges and progress without selecting the more recent watched episode.
            await vm.applyLibraryMembership(vm.libraryMembershipIntent(for: .favorites, included: true))
            for _ in 0..<60 {
                if vm.isInFavorites, vm.mediaLibrary.watchHistory?.episodeId == other.id, vm.primaryPlaybackResumeTime == 35 { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            guard !Task.isCancelled, vm.isInFavorites, vm.mediaLibrary.watchHistory?.episodeId == other.id,
                  vm.selectedEpisode?.id == browsing.id, vm.primaryPlaybackResumeTime == 35 else { return }
            PlaybackTrace.emit("QA-DETAIL library refresh retained S2E14 at 35")
            try await Task.sleep(for: .seconds(6))
            try await save(browsing, id: "qa-detail-current", time: 39, date: newest.addingTimeInterval(-1))
            NotificationCenter.default.post(name: .watchHistoryDidChange, object: nil)
            for _ in 0..<60 {
                if vm.primaryPlaybackResumeTime == 39 { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            guard !Task.isCancelled, vm.selectedEpisode?.id == browsing.id, vm.primaryPlaybackResumeTime == 39 else { return }
            PlaybackTrace.emit("QA-DETAIL history refresh retained S2E14 at 39")
            try await Task.sleep(for: .seconds(6))
            if let samples = makeQASampleStreams(using: vm), let sample = samples.first,
               appState.claimQASamplePlayerLaunch() {
                await openPlayer(for: sample, availableStreams: samples, vm: vm, isExplicitResume: true)
            }
        } catch is CancellationError {
            return
        } catch {
            PlaybackTrace.emit("QA-DETAIL library refresh fixture failed")
        }
    }
    #endif

    @MainActor
    func queueQASampleDownload(_ stream: StreamInfo, vm: DetailViewModel) async {
        guard let arguments = DetailQASamplePolicy.downloadArguments(
            mediaItem: vm.mediaItem,
            preview: preview,
            previewType: preview.type,
            selectedEpisode: vm.selectedEpisode
        ) else { return }
        _ = try? await appState.downloadManager.enqueueDownload(
            stream: stream,
            mediaId: arguments.mediaId,
            episodeId: arguments.episodeId,
            mediaTitle: arguments.mediaTitle,
            mediaType: arguments.mediaType,
            posterPath: arguments.posterPath,
            seasonNumber: arguments.seasonNumber,
            episodeNumber: arguments.episodeNumber,
            episodeTitle: arguments.episodeTitle
        )
        NotificationCenter.default.post(name: .downloadsDidChange, object: nil)
    }

    @MainActor
    func openPlayer(
        for stream: StreamInfo,
        availableStreams: [StreamInfo]? = nil,
        vm: DetailViewModel,
        selectedRelease: TorrentResult? = nil,
        choice: TorrentSearchState.ManualVersionChoice? = nil,
        automaticPlay: Bool = false,
        isExplicitResume: Bool = false,
        confirmedResumePosition: TimeInterval? = nil,
        historyCommitFence: ResumeHistoryCommitFence? = nil,
        discoverPlayNext: DiscoverPlayNextSelection? = nil,
        returnsToEpisodeGuide: Bool = false,
        onRejected: (@MainActor (StreamInfo, PlayerPlaybackMode) -> Void)? = nil,
        canOpen: @MainActor () -> Bool = { true }
    ) async {
        guard !Task.isCancelled, canOpen(), vm.movieSavedPositionRecovery == nil else { return }
        guard DetailPlayerHandoffPolicy.route(
            hasActivePlayerSession: appState.activePlayerSession != nil,
            didLaunchPreferredExternalPlayer: false
        ) != .showActiveSessionToast else {
            showActiveSessionToast(for: appState.activePlayerSession)
            return
        }

        let generation = appState.dataMutationGeneration
        let mediaAtSelection = vm.mediaItem?.id
        let episodeAtSelection = vm.selectedEpisode?.id
        @MainActor func ownsRequest() -> Bool {
            let ownsRecovery = sourceRecovery.map {
                appState.presentableEpisodeSourceSelection?.id == $0.id
                    && $0.matchesCurrentVideo(item: vm.mediaItem, episode: vm.selectedEpisode)
            } ?? true
            return canOpen() && vm.movieSavedPositionRecovery == nil
                && vm.mediaItem?.id == mediaAtSelection && vm.selectedEpisode?.id == episodeAtSelection
                && appState.dataMutationGeneration == generation && ownsRecovery
        }
        if let sourceRecovery {
            guard sourceRecovery.matchesCurrentVideo(item: vm.mediaItem, episode: vm.selectedEpisode),
                  await appState.waitForCurrentSourceRecovery(selectionID: sourceRecovery.id),
                  !Task.isCancelled, ownsRequest() else { return }
        }

        var request = vm.makePlayerSessionRequest(
            stream: stream,
            preview: preview,
            availableStreams: availableStreams,
            automaticRelease: automaticPlay && !isExplicitResume && sourceRecovery == nil ? selectedRelease : nil,
            resumeRelease: isExplicitResume && sourceRecovery == nil && choice == nil ? selectedRelease : nil
        )
        let resumesInVPStudio = isExplicitResume || sourceRecovery != nil
        request.resumeOnOpen = resumesInVPStudio
        // The finished screen offers this page's own More Like This (journey J36).
        request.moreLikeThis = PlayerMoreLikeThis(originTitleID: preview.id, titles: vm.relatedTitles)
        if isExplicitResume { request.initialContinueWatchingResume = confirmedResumePosition }
        if sourceRecovery != nil, request.episodeId != episodeAtSelection {
            playerOpeningError = "This source doesn't match the episode you were watching."
            return
        }
        if discoverPlayNext != nil, request.episodeId != episodeAtSelection || request.episodeId == nil {
            discoverPlayNextStatus = .init(title: "This source doesn’t match the next episode",
                                          detail: "Nothing started. Choose another source for this episode.")
            return
        }
        guard PlayerStreamURLPolicy.isLaunchable(request.stream) else {
            await MainActor.run {
                playerOpeningError = DetailPlaybackCopyPolicy.streamResolutionFailedMessage(for: .playTorrent)
            }
            return
        }
        let discoverFence = discoverPlayNext.map { _ in beginSavedResumeConfirmation() }
        defer {
            if let discoverFence, resumeHistoryCommitFence === discoverFence { resumeHistoryCommitFence = nil }
        }
        @MainActor func confirmDiscoverSuccessorForHandoff() async -> Bool {
            guard let discoverPlayNext, let discoverFence else { return true }
            do {
                return try await discoverFence.readForCommit {
                    await confirmDiscoverPlayNext(discoverPlayNext, vm: vm, ownsRequest: ownsRequest)
                }
            } catch is CancellationError {
                return false
            } catch {
                if ownsRequest() { discoverPlayNextStatus = .playNextUnavailable }
                return false
            }
        }
        @MainActor func hasCurrentDiscoverSuccessor() -> Bool {
            guard discoverFence?.isConfirmed == false else { return true }
            // A history update that arrives during the final source-limits
            // check retires the successor too. Do not launch either stale proof.
            discoverPlayNextStatus = .playNextUnavailable
            return false
        }
        @MainActor func confirmSourceLimitsForLaunch() async -> Bool {
            // Only newly resolved releases are subject to this check. An
            // exact saved source or managed download isn't a search result.
            guard let selectedRelease else { return true }
            func ownsHandoff() -> Bool { ownsRequest() && appState.activePlayerSession == nil }
            let admission = await vm.confirmSourceLimitsForHandoff(release: selectedRelease,
                stream: request.stream, choice: automaticPlay ? nil : choice, ownsLaunch: ownsHandoff)
            guard !Task.isCancelled, ownsHandoff() else { return false }
            if let message = admission.message {
                playerOpeningError = message
                showPlaybackSources(vm, returnsToEpisodeGuide: returnsToEpisodeGuide)
            }
            return admission == .allowed
        }
        var rejectedPlayNext = false
        var rejectedExternalSourceLimits = false
        let didLaunchPreferredExternalPlayer = await PreferredExternalPlaybackHandoff.attempt(
            stream: request.stream,
            isExplicitResume: resumesInVPStudio,
            ownsLaunch: { ownsRequest() && appState.activePlayerSession == nil },
            loadPreference: { await ExternalPlayerSettings.loadPreference(from: appState.settingsManager) },
            hasSavedPosition: {
                let episode = request.episodeId.flatMap {
                    request.episodeDetails?.matching($0)?.catalogEpisode(mediaID: request.mediaId)
                }
                let history = try await PlaybackResumeCheckpointLookup.history(
                    in: appState.database, mediaID: request.mediaId, episodeID: request.episodeId, catalogEpisode: episode,
                    afterSubmittedWrites: appState.playbackCheckpointQueue)
                return WatchProgressResumePolicy.resumeTime(for: history) != nil
            },
            prepareURL: ExternalPlayerRouting.prepareLaunchURL,
            openURL: { url in
                guard await confirmDiscoverSuccessorForHandoff() else {
                    rejectedPlayNext = true
                    return false
                }
                guard !Task.isCancelled, ownsRequest(), appState.activePlayerSession == nil else { return false }
                guard await confirmSourceLimitsForLaunch() else {
                    rejectedExternalSourceLimits = true
                    return false
                }
                guard !Task.isCancelled, ownsRequest(), appState.activePlayerSession == nil,
                      hasCurrentDiscoverSuccessor() else {
                    rejectedPlayNext = true
                    return false
                }
                return await withCheckedContinuation { continuation in
                    openURL(url) { continuation.resume(returning: $0) }
                }
            }
        )
        guard !rejectedPlayNext, !rejectedExternalSourceLimits, !Task.isCancelled, ownsRequest() else { return }
        let route = DetailPlayerHandoffPolicy.route(
            hasActivePlayerSession: appState.activePlayerSession != nil,
            didLaunchPreferredExternalPlayer: didLaunchPreferredExternalPlayer
        )
        if route == .showActiveSessionToast {
            showActiveSessionToast(for: appState.activePlayerSession)
            return
        }
        if route == .launchedExternally {
            sourcePanelPresentation = nil
            return
        }

        let admission = await appState.confirmEmbeddedPlayback(request.stream, ownsLaunch: ownsRequest)
        guard !Task.isCancelled, ownsRequest(), admission != .superseded else { return }
        guard appState.activePlayerSession == nil else {
            showActiveSessionToast(for: appState.activePlayerSession)
            return
        }
        guard admission == .allowed else {
            playerOpeningError = admission.message
            if case .unsupported(let mode) = admission {
                onRejected?(request.stream, mode)
                offeredSourcesAfterPlaybackRejection = vm.primaryPlaybackIdentity.map {
                    DetailSourcePanelPresentation(identity: $0, returnsToEpisodeGuide: returnsToEpisodeGuide)
                }
                if openingTorrentID == nil, vm.torrentSearch.pickerSummary.total > 0 {
                    showPlaybackSources(vm, returnsToEpisodeGuide: returnsToEpisodeGuide)
                }
                PlaybackTrace.emit("detail embedded playback rejected mode=\(mode.rawValue)")
            }
            return
        }
        guard await confirmDiscoverSuccessorForHandoff() else { return }
        guard await confirmSourceLimitsForLaunch() else { return }
        guard !Task.isCancelled, ownsRequest(), appState.activePlayerSession == nil, hasCurrentDiscoverSuccessor() else { return }
        // The embedded-engine check can suspend after the saved file and
        // position were confirmed. Never hand off an old confirmation.
        if let historyCommitFence, !historyCommitFence.isConfirmed {
            showSavedResumeFailure(.checkpointUnconfirmed, vm: vm, returnsToEpisodeGuide: returnsToEpisodeGuide)
            return
        }
        sourcePanelPresentation = nil
        appState.beginEmbeddedPlayerSession(request)
        if returnsToEpisodeGuide, let browserOrigin {
            appState.rememberEpisodeGuidePlaybackOrigin(browserOrigin, sessionID: request.id, mountID: mountID)
        }
        presentPlayerWindow(request)
    }

    func showActiveSessionToast(for session: PlayerSessionRequest?) {
        activeSessionToastTask?.cancel()
        showActiveSessionToast = true
        activeSessionToastTask = Task {
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            showActiveSessionToast = false
        }
    }

    func scheduleAutoTorrentSearch(_ vm: DetailViewModel) {
        torrentAutoSearchTask?.cancel()
        torrentAutoSearchTask = Task {
            await Task.yield()
            guard !Task.isCancelled else { return }
            guard await vm.shouldAutoSearchPlaybackSources(), !Task.isCancelled else { return }
            await vm.searchTorrents()
        }
    }
}

/// A title page with only a card (setup or failure): the page's own background
/// under the whole window, bar included, in every palette (Daybreak showed a
/// black band above a light page).
struct DetailPlainPage<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView { content() }
            .background { DetailPageBackground() }
    }
}
