import AVFoundation
import Foundation
import Observation
import os

enum AppStateErrorPresentationPolicy {
    static func displayMessage(for error: Error) -> String {
        IndexerLogSanitizer.displayMessage(for: error)
    }
}

@Observable
@MainActor
final class AppState {
    nonisolated private static let logger = Logger(subsystem: "com.vpstudio", category: "app-state")
    nonisolated private static let secretStoreNamespaceKey = "app.secret_store_namespace"
    nonisolated private static let secretStoreBaseServiceName = "com.vpstudio.credentials"
    nonisolated private static let pendingSecretCleanupNamespacesKey = "app.pending_secret_cleanup_namespaces"
    nonisolated private static let pendingArtifactCleanupPathsKey = "app.pending_artifact_cleanup_paths"
    nonisolated private static let stagedArtifactFilenamePrefix = ".vpstudio-reset-staged-"
    nonisolated static let deferredResetCleanupMessage = "Your data was reset, but some retired local artifacts or credentials still need secure cleanup. VPStudio will retry automatically."
    nonisolated static let pendingRestoreMessage = "A change to a saved sign-in or key failed and isn’t completely undone yet. VPStudio still uses the earlier one and tries again each time it opens."
    nonisolated static let pendingRemovalMessage = "Something you removed isn’t completely deleted yet: a sign-in, a download’s saved link, or its file. VPStudio tries again each time it opens."
    private enum ResetAllDataError: LocalizedError {
        case fileCleanupFailed([String])
        case alreadyInProgress

        var errorDescription: String? {
            switch self {
            case .fileCleanupFailed(let failures):
                let details = failures.joined(separator: " | ")
                return "Reset stopped before clearing the database or credentials because local file cleanup failed: \(details). Retry after resolving the file access issue."
            case .alreadyInProgress:
                return "A data reset is already in progress."
            }
        }
    }

    private enum TraktDisconnectError: LocalizedError {
        case alreadyInProgress
        case resetInProgress

        var errorDescription: String? {
            switch self {
            case .alreadyInProgress:
                return "A Trakt disconnect is already in progress."
            case .resetInProgress:
                return "Trakt cannot be disconnected while all app data is being reset."
            }
        }
    }

    /// Asked for once the film is ready; opening when nothing has stopped it.
    enum PlayerRoomStep: Sendable { case asked, opening }
    enum PlayerEvent: Sendable, Equatable {
        case openingStarted, openingEnded, filmStopped(PlayerMidPlaybackRecovery.Response)
        /// A normal end, and whether a skip was still unconfirmed when it came.
        case filmEnded(skipUnconfirmed: Bool)
        /// A reconnect's first new picture is on screen; the film has not played on yet.
        case reconnectShowsPicture
    }

    struct TestHooks: Sendable {
        var databaseFactory: (@Sendable () throws -> DatabaseManager)?
        /// Where the viewer's database is looked for, so that a test can have it out of reach.
        var databasePath: String?
        var migrate: (@Sendable () async throws -> Void)?
        var initializeDebrid: (@Sendable () async throws -> Void)?
        var bootstrapEnvironments: (@Sendable () async throws -> Void)?
        var cleanupPersistentArtifacts: (@Sendable ([LocalModelDescriptor]) throws -> Void)?
        var fetchActiveEnvironment: (@Sendable () async throws -> EnvironmentAsset?)?
        var fetchDebridConfigs: (@Sendable () async throws -> [DebridConfig])?
        var availableDebridServices: (@Sendable () async -> [DebridServiceType])?
        var fetchMetadataApiKey: (@Sendable () async throws -> String?)?
        var initializeIndexers: (@Sendable () async throws -> Void)?
        var cleanupRetiredSecretNamespace: (@Sendable (Int) async throws -> Void)?
        var beforeFinalResumeCopyRead: (@Sendable () async -> Void)?
        var afterFinalResumeCheckpointRead: (@Sendable () async -> Void)?
        /// Holds an opening whose film already plays, before it waits for the
        /// proof that lets it report ready.
        var beforePlayerReportsReady: (@Sendable () async -> Void)?
        /// Holds an opening that has begun while the player still knows what the film before it had played.
        var beforePlayerClearsTheOldFilm: (@Sendable () async -> Void)?
        /// Holds a reconnect where a slow link renewal would.
        var beforePlayerReconnects: (@Sendable () async -> Void)?
        /// Holds the answer of the player's look-up of the next episode, so that a test can have
        /// the dock appear first.
        var beforeNextEpisodeAnswer: (@Sendable () async -> Void)?
        /// Holds a subtitle file the viewer chose, or saved with a download, before it is read.
        var beforeSubtitleFileRead: (@Sendable () async -> Void)?
        /// Holds a read of the privacy mode that has its answer and has not used it yet.
        var afterNetworkModeRead: (@Sendable () async -> Void)?
        /// Holds the automatic room request at each step; false ends it there.
        var playerRoomStep: (@Sendable (PlayerRoomStep) async -> Bool)?
        var playerEvent: (@Sendable (PlayerEvent) -> Void)?
        /// The page's phone remote, so that a test can be the phone.
        var playerPhoneRemote: (@MainActor @Sendable (PhoneRemoteHost) -> Void)?
        /// Why the wait before a room was asked for ended.
        var roomLightWait: (@Sendable (PlayerViewPolicy.LightWait) -> Void)?
        /// Every picture prepared for a room's screen (debug builds only).
        var roomPictures: (@Sendable (CVPixelBuffer) -> Void)?

        nonisolated init(
            databaseFactory: (@Sendable () throws -> DatabaseManager)? = nil,
            databasePath: String? = nil,
            migrate: (@Sendable () async throws -> Void)? = nil,
            initializeDebrid: (@Sendable () async throws -> Void)? = nil,
            bootstrapEnvironments: (@Sendable () async throws -> Void)? = nil,
            cleanupPersistentArtifacts: (@Sendable ([LocalModelDescriptor]) throws -> Void)? = nil,
            fetchActiveEnvironment: (@Sendable () async throws -> EnvironmentAsset?)? = nil,
            fetchDebridConfigs: (@Sendable () async throws -> [DebridConfig])? = nil,
            availableDebridServices: (@Sendable () async -> [DebridServiceType])? = nil,
            fetchMetadataApiKey: (@Sendable () async throws -> String?)? = nil,
            initializeIndexers: (@Sendable () async throws -> Void)? = nil,
            cleanupRetiredSecretNamespace: (@Sendable (Int) async throws -> Void)? = nil,
            beforeFinalResumeCopyRead: (@Sendable () async -> Void)? = nil,
            afterFinalResumeCheckpointRead: (@Sendable () async -> Void)? = nil,
            beforePlayerReportsReady: (@Sendable () async -> Void)? = nil,
            beforePlayerClearsTheOldFilm: (@Sendable () async -> Void)? = nil,
            beforePlayerReconnects: (@Sendable () async -> Void)? = nil,
            beforeNextEpisodeAnswer: (@Sendable () async -> Void)? = nil,
            beforeSubtitleFileRead: (@Sendable () async -> Void)? = nil,
            afterNetworkModeRead: (@Sendable () async -> Void)? = nil,
            playerRoomStep: (@Sendable (PlayerRoomStep) async -> Bool)? = nil,
            playerEvent: (@Sendable (PlayerEvent) -> Void)? = nil,
            playerPhoneRemote: (@MainActor @Sendable (PhoneRemoteHost) -> Void)? = nil,
            roomLightWait: (@Sendable (PlayerViewPolicy.LightWait) -> Void)? = nil,
            roomPictures: (@Sendable (CVPixelBuffer) -> Void)? = nil
        ) {
            self.databaseFactory = databaseFactory
            self.databasePath = databasePath
            self.migrate = migrate
            self.initializeDebrid = initializeDebrid
            self.bootstrapEnvironments = bootstrapEnvironments
            self.cleanupPersistentArtifacts = cleanupPersistentArtifacts
            self.fetchActiveEnvironment = fetchActiveEnvironment
            self.fetchDebridConfigs = fetchDebridConfigs
            self.availableDebridServices = availableDebridServices
            self.fetchMetadataApiKey = fetchMetadataApiKey
            self.initializeIndexers = initializeIndexers
            self.cleanupRetiredSecretNamespace = cleanupRetiredSecretNamespace
            self.beforeFinalResumeCopyRead = beforeFinalResumeCopyRead
            self.afterFinalResumeCheckpointRead = afterFinalResumeCheckpointRead
            self.beforePlayerReportsReady = beforePlayerReportsReady
            self.beforePlayerClearsTheOldFilm = beforePlayerClearsTheOldFilm
            self.beforePlayerReconnects = beforePlayerReconnects
            self.beforeNextEpisodeAnswer = beforeNextEpisodeAnswer
            self.beforeSubtitleFileRead = beforeSubtitleFileRead
            self.afterNetworkModeRead = afterNetworkModeRead
            self.playerRoomStep = playerRoomStep
            self.playerEvent = playerEvent
            self.playerPhoneRemote = playerPhoneRemote
            self.roomLightWait = roomLightWait
            self.roomPictures = roomPictures
        }
    }

    private struct QATraktRefreshFixture: Decodable {
        struct Media: Decodable {
            var id: String
            var type: MediaType
            var title: String
            var year: Int?
            var posterPath: String?
            var backdropPath: String?
            var overview: String?
            var genres: [String]?
            var imdbRating: Double?
            var runtime: Int?
            var status: String?
            var tmdbId: Int?
        }

        struct History: Decodable {
            var id: String
            var mediaId: String?
            var episodeId: String?
            var title: String
            var progress: Double
            var duration: Double
            var quality: String?
            var debridService: String?
            var streamURL: String?
            var watchedAt: Date
            var isCompleted: Bool
        }

        var media: Media
        var history: History
    }

    struct LocalAIProviderConfiguration: Equatable, Sendable {
        var isEnabled: Bool
        var selectedModelID: String?
        var resolvedModelID: String?

        var isUsable: Bool {
            isEnabled && resolvedModelID != nil
        }
    }

    // MARK: - Navigation
    var selectedTab: SidebarTab = QARuntimeOptions.initialTab ?? .discover {
        didSet { if selectedTab != oldValue { browserNavigationRevision &+= 1 } }
    }
    /// Set until Library has shown Sources.
    var wantsMediaSources = false
    func openMediaSources() {
        wantsMediaSources = true
        selectedTab = .library
    }
    /// What a film resumed from Sources needs once its player opens: the file's access and the server's reports.
    @ObservationIgnored private var resumedSource: SourcePlayback?
    let browsingExperience = BrowsingExperienceStore()
    let navigationLanguage = NavigationLanguageStore()
    var navigationLayout: NavigationLayout = .bottomTabBar
    var isShowingSetup: Bool = false
    var setupRecommendationNeeded: Bool = false
    var navigationResetID: UUID = UUID()
    var didRestoreLaunchNavigation = false
    let rootDownloadBadge = RootNavigationBadgeCount()
    let rootSettingsBadge = RootNavigationBadgeCount()
    var isBootstrapping: Bool = true
    var runtimeDiagnosticsEnabled: Bool = false
    /// True only when the viewer has set up an AI provider of their own. AI
    /// entry points (Analyze, Would I Like This?, Search recommendations)
    /// are offered only then. Updated by `configureAIProviders()`.
    private(set) var hasConfiguredAIProvider = false
    private(set) var isResettingAllData: Bool = false
    private(set) var isDisconnectingTrakt: Bool = false

    // MARK: - Per-tab detail navigation
    // These drive each tab's item-based `.navigationDestination`. They live on AppState
    // (which outlives the "main" WindowGroup) rather than in transient view-local @State so
    // the pushed detail survives the player's dismiss/re-open of the main window — otherwise
    // returning from the player rebuilds a fresh ContentView and the user loses their place.
    var relatedTitleNavigation = RelatedTitleNavigation()
    // Retire old SwiftUI writebacks without changing the retained title path.
    private(set) var browserNavigationRevision: UInt64 = 0
    /// The same for Home, whose page may stay mounted behind another tab (`BrowserHomeRetention`):
    /// a change of tab does not count here, Home being taken out of the window does.
    private(set) var homeNavigationRevision: UInt64 = 0
    func homeWasTakenAway() { homeNavigationRevision &+= 1 }
    private func retireBrowserWritebacks() {
        browserNavigationRevision &+= 1
        homeNavigationRevision &+= 1
    }
    private var episodeGuidePlaybackReturn: DetailEpisodeGuideReturn?
    private(set) var libraryDetailInitialAction: DetailInitialAction = .none
    var libraryDetailSelection: MediaPreview? {
        didSet {
            if libraryDetailSelection != oldValue || libraryDetailInitialAction != .none {
                libraryDetailInitialAction = .none
                relatedTitleNavigation.reset(.library)
            }
        }
    }

    func openLibraryEpisodeGuide(_ episode: LibraryPosterEpisode?, for title: MediaPreview) {
        guard !isResettingAllData, title.type == .series else { return }
        var destination = title
        if let episode {
            guard let exact = episode.destination(for: title) else { return }
            destination = exact
        }
        if libraryDetailSelection == destination, libraryDetailInitialAction == .none {
            relatedTitleNavigation.reset(.library)
        }
        libraryDetailSelection = destination
        libraryDetailInitialAction = .browseEpisodes
    }

    // The Library view is recreated after playback, but the viewer should
    // return to History instead of losing their place to the default Watchlist.
    var libraryActiveList: UserLibraryEntry.ListType?
    var libraryBrowseByList: [UserLibraryEntry.ListType: LibraryBrowseScope] = [:]
    var yawfHistoryProgressFeedback: YAWFHistoryProgressFeedback?
    private(set) var isSwitchingYAWFViewingProfile = false
    private struct YAWFProgressOwner: Hashable {
        let sessionID: UUID
        let episodeID: String?
    }
    @ObservationIgnored private var yawfHistoryProgressTasks: [YAWFProgressOwner: Task<Void, Never>] = [:]
    @ObservationIgnored private var yawfHistoryProgressTails: [UUID: (id: UUID, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var yawfHistoryFeedbackOwner: UUID?
    let libraryPosterViewport = LibraryPosterViewport()
    var calendarDetailSelection: MediaPreview? {
        didSet { if calendarDetailSelection != oldValue { relatedTitleNavigation.reset(.calendar) } }
    }
    private(set) var releaseCalendarViewModel = ReleaseCalendarViewModel()
    private(set) var releaseCalendarActivity = ReleaseCalendarActivityState()
    private(set) var discoverViewModel = QARuntimeOptions.seedDiscoverPreview
        ? DiscoverViewModel.seededPreview() : DiscoverViewModel()
    var discoverDetailRoute: DiscoverDetailRoute? {
        didSet { if discoverDetailRoute != oldValue { relatedTitleNavigation.reset(.discover) } }
    }
    var discoverCollectionSelection: DiscoverCatalogKind? {
        didSet {
            if discoverCollectionSelection != oldValue {
                relatedTitleNavigation.reset(.discover)
                relatedTitleNavigation.reset(.collection)
            }
        }
    }
    var discoverCollectionDetailRoute: DiscoverDetailRoute? {
        didSet { if discoverCollectionDetailRoute != oldValue { relatedTitleNavigation.reset(.collection) } }
    }
    private(set) var discoverCollectionViewModel = DiscoverCollectionViewModel()
    var searchDetailSelection: MediaPreview? {
        didSet {
            if searchDetailSelection == nil {
                searchDetailInitialAction = SearchDetailActionResetPolicy.resolvedAction(
                    forNewSelection: nil, intendedAction: searchDetailInitialAction
                )
            }
            if searchDetailSelection != oldValue {
                searchDetailPlaybackRequest = nil
                relatedTitleNavigation.reset(.search)
            }
        }
    }
    // The main window is dismissed for playback. Keep its paged search workspace
    // alive alongside the detail route instead of rebuilding page one on return.
    private(set) var searchViewModel = SearchViewModel()
    let openTitles = OpenTitles()
    let downloadsBrowseWorkspace = DownloadsBrowseWorkspace()
    let browserTasteRatings = BrowserTasteRatingStore()
    let featuredWatchlist = FeaturedWatchlistMemory()
    let environmentPlaybackPreference = EnvironmentPlaybackPreference()
    let playerDimPreference = PlayerDimPreference()
    var deviceCatalogPlaybackReturn: DeviceCatalogPlaybackReturn?
    /// Companion to `searchDetailSelection`: the action the pushed Search detail
    /// should attempt on open (e.g. `.playBestCached` for one-tap play from an
    /// AI Pick). Kept as a sibling property rather than folding into
    /// `searchDetailSelection`'s type so existing `MediaPreview?` call-sites and
    /// QA seeding stay unchanged. Reset whenever the selection clears.
    var searchDetailInitialAction: DetailInitialAction = .none {
        didSet {
            if searchDetailInitialAction == .none { searchDetailPlaybackRequest = nil }
        }
    }
    private(set) var searchDetailPlaybackRequest: DetailPlaybackLaunchRequest?

    func openSearchDetail(_ preview: MediaPreview, initialAction: DetailInitialAction) {
        if searchDetailSelection == preview { relatedTitleNavigation.reset(.search) }
        searchDetailInitialAction = initialAction
        searchDetailSelection = preview
        searchDetailPlaybackRequest = DetailPlaybackLaunchRequest(action: initialAction)
    }

    // MARK: - Warnings
    var environmentBootstrapWarning: String?
    var indexerReloadWarning: String?
    private(set) var resetCleanupWarning: String?
    /// One plain line while the saved privacy mode cannot be read.
    private(set) var networkModeNotice: String?
    /// The viewer's choice while it is being saved, also for a page opened meanwhile.
    private(set) var savingNetworkMode: NetworkMode?
    @ObservationIgnored private var networkModeRetry: Task<Void, Never>?
    @ObservationIgnored var networkModeRetryDelay = Duration.seconds(1)
    /// Counts the viewer's own choices, so that a read which began before one cannot undo it.
    @ObservationIgnored private var networkModeChoices = 0
    /// The viewer's database could not be opened and an empty one in memory stands in for it.
    @ObservationIgnored var databaseIsStandIn = false
    /// Set while the saved sign-ins and keys can't be read. Nothing is signed out and setup is not offered:
    /// they are still there. Try Again, or coming back to the app, reads them again.
    private(set) var secretStorageWarning: String?
    private(set) var isRetryingSecretStorage = false

    // MARK: - Immersive State
    var activeEnvironment: EnvironmentType?
    var isImmersiveSpaceOpen: Bool = false
    var selectedEnvironmentAsset: EnvironmentAsset?
    var isImmersiveTransitionInFlight: Bool = false
    @ObservationIgnored private(set) var immersiveTransitionRevision: UInt64 = 0
    var shouldRestoreImmersiveAfterSuspension: Bool = false
    /// What was immersively open when a suspension dismiss was staged, so the
    /// doff/don restore can reopen the Cinema Environment (which has no catalog
    /// asset to key off) instead of losing it or reopening a stale skydome.
    private(set) var suspendedImmersiveEnvironment: EnvironmentType?
    private var pendingImmersiveDismissReason: ImmersiveDismissReason = .userInitiated
    /// Why the current or most recent room is leaving (staged by the app; a
    /// system dismissal reads as the viewer's own).
    var immersiveDismissReason: ImmersiveDismissReason { pendingImmersiveDismissReason }
    /// The app asked for the current space to close (any reason).
    @ObservationIgnored private var hasStagedImmersiveDismiss = false
    /// The transition the last staged closing belongs to.
    @ObservationIgnored private var stagedDismissRevision: UInt64?
    /// The last space the system closed by itself: the Digital Crown, sleep,
    /// the app leaving the foreground. The app had staged no dismissal for it.
    @ObservationIgnored private(set) var systemDismissedImmersive: (environment: EnvironmentType, uptime: TimeInterval)?
    /// Bumped by each room that appears. A room retires the space only with
    /// its own appearance: a replaced room can disappear after its successor
    /// appeared.
    @ObservationIgnored private var immersiveAppearance: UInt64 = 0
    /// When the player's window last stopped being active (nil while it is),
    /// so a Crown exit isn't later mistaken for part of going to the background.
    @ObservationIgnored private var playerWindowInactiveSince: TimeInterval?

    // MARK: - Player Session
    var activePlayerSession: PlayerSessionRequest? {
        didSet { if activePlayerSession?.id != oldValue?.id { retireBrowserWritebacks() } }
    }
    var episodeSourceSelection: PlayerEpisodeSourceSelection?
    /// Set by the finished screen's More Like This; taken by the originating title page (journey J36).
    var pendingPlayerRelatedTitle: PlayerRelatedTitleRoute?
    /// More Like This for a film started from Home, which has no title page to bring it (AppState+HomeRelatedTitles).
    /// Here and not on the session: sessions compare equal by id, so a list added to a running one never reaches the player's view.
    var homeRelatedTitles: PlayerHomeRelatedTitles?
    // PlayerSessionRequest equality deliberately compares only its scene UUID.
    var playerSessionContentRevision: UInt64 = 0
    var fullscreenBySessionID: [UUID: Bool] = [:]
    private(set) var visibleMainWindowIDs: Set<UUID> = []
    private(set) var closingPlayerSessionIDs: Set<UUID> = []
    @ObservationIgnored private var didLaunchQASamplePlayer = false
    @ObservationIgnored private var didPerformQADownloadAction = false

    func claimQASamplePlayerLaunch() -> Bool {
        guard !didLaunchQASamplePlayer else { return false }
        didLaunchQASamplePlayer = true
        return true
    }

    func claimQADownloadAction() -> Bool {
        guard !didPerformQADownloadAction else { return false }
        didPerformQADownloadAction = true
        return true
    }

    var isMainWindowSuppressedForPlayer = false {
        didSet { if isMainWindowSuppressedForPlayer != oldValue { retireBrowserWritebacks() } }
    }
    var mainWindowSuppressedPlayerSessionID: UUID?
    var didMainWindowDisappearForPlayer = false
    var didMainWindowReappearForPlayer = false
    @ObservationIgnored private var retainedBrowserOrigin: (sessionID: UUID, windowID: UUID)?
    @ObservationIgnored private var retainedBrowserReactivation: (@MainActor () -> Void)?

    // Cross-scene bridge: PlayerView sets these; immersive space reads them.
    // Weak because PlayerView owns the strong references via @State.
    var isNativePlayerExpanded = false {
        didSet {
            #if os(visionOS)
            spatialAudioManager.setNativeExpanded(isNativePlayerExpanded)
            #endif
        }
    }
    weak var activeAVPlayer: AVPlayer?
    #if os(visionOS)
    weak var activeNativeCaptionPresentation: NativeApplePlayerPresentation?
    /// A room's own screen shows the movie: the player window, which keeps
    /// the playback session alive, shows nothing, not even its window bar.
    var hidesPlayerWindowForRoom = false
    #endif
    weak var activeVideoRenderer: AVSampleBufferVideoRenderer?

    let spatialAudioManager = SpatialAudioManager()

    // MARK: - Services (lazy-initialized)
    private var _database: DatabaseManager?
    private var _secretStore: (any SecretStore)?
    private var _settingsManager: SettingsManager?
    private var _debridManager: DebridManager?
    private var _indexerManager: IndexerManager?
    private var _yawfStreamClient: YAWFStreamClient?
    private var _downloadManager: DownloadManager?
    private var _environmentCatalogManager: EnvironmentCatalogManager?
    private var _scrobbleCoordinator: ScrobbleCoordinator?
    private var _traktSyncOrchestrator: TraktSyncOrchestrator?
    private var _aiAssistantManager: AIAssistantManager?
    private var _localCatalogStore: LocalModelCatalogStore?
    private var _localDownloadService: LocalDownloadService?
    private var _localInferenceEngine: LocalInferenceEngine?
    private var _libraryCSVImportService: LibraryCSVImportService?
    private var _networkMonitor: NetworkMonitor?
    private var backgroundTraktSyncTask: Task<Void, Never>?
    private var activeTraktSyncTask: Task<TraktSyncOrchestrator.SyncResult?, Never>?
    private var localMutationTraktSyncTask: Task<Void, Never>?
    private var identityFoldMaintenanceTask: Task<Void, Never>?
    @ObservationIgnored private var bootstrapTask: Task<Void, Never>?
    @ObservationIgnored private var bootstrappedGeneration: UInt64?
    private struct TraktSyncWorkSnapshot {
        let backgroundTask: Task<Void, Never>?
        let activeTask: Task<TraktSyncOrchestrator.SyncResult?, Never>?
        let mutationTask: Task<Void, Never>?
    }
    private var stateGeneration: UInt64 = 0
    private var traktSyncGeneration: UInt64 = 0
    private let traktSessionLifecycleGate = TraktSessionLifecycleGate()
    let dataMutationGate = DataMutationGate()
    @ObservationIgnored let playbackCheckpointQueue = PlaybackCheckpointQueue()
    private let dataMutationClock = DataMutationGenerationClock()

    var dataMutationGeneration: UInt64 { stateGeneration }

    func refreshBrowserTasteRatings(invalidatePending: Bool = false) {
        guard !Task.isCancelled, !isResettingAllData else { return }
        let database = database
        browserTasteRatings.request(invalidatePending: invalidatePending) {
            try await database.fetchBrowserTasteRatings()
        }
    }
    private let injectedSecretStore: (any SecretStore)?
    private let testHooks: TestHooks
    var beforeFinalResumeCopyRead: (@Sendable () async -> Void)? { testHooks.beforeFinalResumeCopyRead }
    var afterFinalResumeCheckpointRead: (@Sendable () async -> Void)? { testHooks.afterFinalResumeCheckpointRead }
    var beforePlayerReportsReady: (@Sendable () async -> Void)? { testHooks.beforePlayerReportsReady }
    var beforePlayerClearsTheOldFilm: (@Sendable () async -> Void)? { testHooks.beforePlayerClearsTheOldFilm }
    var beforePlayerReconnects: (@Sendable () async -> Void)? { testHooks.beforePlayerReconnects }
    var beforeNextEpisodeAnswer: (@Sendable () async -> Void)? { testHooks.beforeNextEpisodeAnswer }
    var beforeSubtitleFileRead: (@Sendable () async -> Void)? { testHooks.beforeSubtitleFileRead }
    var playerRoomStep: (@Sendable (PlayerRoomStep) async -> Bool)? { testHooks.playerRoomStep }
    var playerEvent: (@Sendable (PlayerEvent) -> Void)? { testHooks.playerEvent }
    var playerPhoneRemote: (@MainActor @Sendable (PhoneRemoteHost) -> Void)? { testHooks.playerPhoneRemote }
    var roomLightWait: (@Sendable (PlayerViewPolicy.LightWait) -> Void)? { testHooks.roomLightWait }
    var roomPictures: (@Sendable (CVPixelBuffer) -> Void)? { testHooks.roomPictures }

    init(
        database: DatabaseManager? = nil,
        secretStore: (any SecretStore)? = nil,
        settingsManager: SettingsManager? = nil,
        debridManager: DebridManager? = nil,
        indexerManager: IndexerManager? = nil,
        downloadManager: DownloadManager? = nil,
        environmentCatalogManager: EnvironmentCatalogManager? = nil,
        libraryCSVImportService: LibraryCSVImportService? = nil,
        testHooks: TestHooks = .init()
    ) {
        _database = database
        _secretStore = secretStore
        injectedSecretStore = secretStore
        _settingsManager = settingsManager
        _debridManager = debridManager
        _indexerManager = indexerManager
        _downloadManager = downloadManager
        _environmentCatalogManager = environmentCatalogManager
        _libraryCSVImportService = libraryCSVImportService
        self.testHooks = testHooks
    }

    var database: DatabaseManager {
        if let database = _database {
            return database
        }

        if let factory = testHooks.databaseFactory {
            do {
                let database = try factory()
                _database = database
                return database
            } catch {
                let message = AppStateErrorPresentationPolicy.displayMessage(for: error)
                Self.logger.error("Injected database factory failed: \(message, privacy: .private)")
            }
        }

        let (database, isStandIn) = Self.makeFallbackDatabase(at: testHooks.databasePath ?? Self.defaultDatabasePath())
        databaseIsStandIn = isStandIn
        _database = database
        return database
    }

    private static func makeFallbackDatabase(at path: String?) -> (DatabaseManager, isStandIn: Bool) {
        var failureMessages: [String] = []

        do {
            if let databasePath = path {
                if !Self.canWriteDatabase(at: databasePath) {
                    let readOnlyMessage = "Primary database path is not writable: \(databasePath)"
                    throw CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey: readOnlyMessage])
                }
            } else {
                let pathMessage = "Unable to resolve primary database path"
                throw CocoaError(.fileNoSuchFile, userInfo: [NSLocalizedDescriptionKey: pathMessage])
            }

            return (try DatabaseManager(path: nil), false)
        } catch {
            let message = "Primary database initialization failed: \(AppStateErrorPresentationPolicy.displayMessage(for: error))"
            failureMessages.append(message)
            Self.logger.fault("\(message, privacy: .private). Attempting in-memory fallback.")
            // In constrained environments (for example read-only home directories),
            // fallback to an in-memory database to keep core services functional.
            // The caller can still surface this as degraded persistence if needed.
            let inMemoryIdentifier = "vpstudio-fallback-\(UUID().uuidString)"
            do {
                return (try DatabaseManager(inMemoryNamed: inMemoryIdentifier), true)
            } catch {
                let inMemoryMessage = "In-memory database fallback failed: \(AppStateErrorPresentationPolicy.displayMessage(for: error))"
                failureMessages.append(inMemoryMessage)
                Self.logger.fault("Failed to initialize in-memory fallback: \(inMemoryMessage, privacy: .private)")
            }
        }

        let failureSummary = failureMessages.joined(separator: " | ")
        Self.logger.fault("All database initialization fallbacks failed. Database operations will remain unavailable. \(failureSummary, privacy: .private)")
        return (DatabaseManager.unavailable(message: "Unable to initialize any database storage. \(failureSummary)"), true)
    }

    private static func defaultDatabasePath() -> String? {
        guard let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }

        let databaseDir = appSupport.appendingPathComponent("VPStudio", isDirectory: true)
        return databaseDir.appendingPathComponent("vpstudio.sqlite").path
    }

    private static func canWriteDatabase(at databasePath: String) -> Bool {
        let url = URL(fileURLWithPath: databasePath)
        let directory = url.deletingLastPathComponent()

        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            return false
        }

        if FileManager.default.fileExists(atPath: databasePath) && !FileManager.default.isWritableFile(atPath: databasePath) {
            return false
        }

        let probePath = directory.appendingPathComponent(".vpstudio-db-probe-\(UUID().uuidString)")
        do {
            try Data().write(to: probePath)
            try FileManager.default.removeItem(at: probePath)
            return true
        } catch {
            return false
        }
    }

    nonisolated static func cleanupPersistentArtifacts(
        using fileManager: FileManager = .default,
        localModels: [LocalModelDescriptor] = [],
        appSupportDirectory: URL? = nil,
        cachesDirectory: URL? = nil
    ) throws {
        var transaction = ReversibleFileDeletionTransaction(
            targets: persistentArtifactTargets(
                using: fileManager,
                localModels: localModels,
                appSupportDirectory: appSupportDirectory,
                cachesDirectory: cachesDirectory
            ),
            fileManager: fileManager
        )
        try transaction.stage()
        let failures = transaction.commit()
        if !failures.isEmpty {
            throw ResetAllDataError.fileCleanupFailed(
                failures.map { "\($0.label): \(AppStateErrorPresentationPolicy.displayMessage(for: NSError(domain: NSCocoaErrorDomain, code: 0, userInfo: [NSLocalizedDescriptionKey: $0.message])))" }
            )
        }
    }

    nonisolated private static func persistentArtifactTargets(
        using fileManager: FileManager = .default,
        localModels: [LocalModelDescriptor] = [],
        appSupportDirectory: URL? = nil,
        cachesDirectory: URL? = nil
    ) -> [ReversibleFileDeletionTransaction.Target] {
        let resolvedAppSupport = appSupportDirectory ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        let resolvedCaches = cachesDirectory ?? fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first

        var targets: [ReversibleFileDeletionTransaction.Target] = []
        if let resolvedAppSupport {
            let vpStudioDir = resolvedAppSupport.appendingPathComponent("VPStudio", isDirectory: true)
            targets.append(.init(url: vpStudioDir.appendingPathComponent("Downloads", isDirectory: true), label: "Downloads"))
            targets.append(.init(url: vpStudioDir.appendingPathComponent("Environments", isDirectory: true), label: "Environments"))
            targets.append(.init(url: LocalDownloadService.modelsDirectoryURL(appSupportDirectory: resolvedAppSupport), label: "Models"))
        }
        if let resolvedCaches {
            targets.append(.init(url: resolvedCaches.appendingPathComponent("VPStudio", isDirectory: true), label: "VPStudio caches"))
        }

        let modelsDirectory = resolvedAppSupport.map {
            LocalDownloadService.modelsDirectoryURL(appSupportDirectory: $0).standardizedFileURL
        }
        let hubCacheRoot = LocalDownloadService.hubCacheRootDirectoryURL(cachesDirectory: resolvedCaches)?.standardizedFileURL
        var seenPaths = Set(targets.map { $0.url.path })

        var retainedRepositories = Set(localModels.map(\.huggingFaceRepo))
        retainedRepositories.formUnion(LocalCoreMLReleasePolicy.legacyModelIDs)
        for repository in retainedRepositories.sorted() {
            guard let repoCache = LocalDownloadService.hubCacheDirectoryURL(
                for: repository,
                cachesDirectory: resolvedCaches
            ) else { continue }
            let standardizedPath = repoCache.standardizedFileURL.path
            if seenPaths.insert(standardizedPath).inserted {
                targets.append(.init(url: repoCache, label: "Retained model cache"))
            }
        }

        for model in localModels {
            for path in [model.localPath, model.partialDownloadPath].compactMap({ $0 }) {
                let artifactURL = URL(fileURLWithPath: path).standardizedFileURL
                let isAppOwnedModelPath = modelsDirectory.map { isDescendant(artifactURL, of: $0) } ?? false
                let isHubCachePath = hubCacheRoot.map { isDescendant(artifactURL, of: $0) } ?? false
                guard isAppOwnedModelPath || isHubCachePath else { continue }

                let standardizedPath = artifactURL.path
                if seenPaths.insert(standardizedPath).inserted {
                    targets.append(.init(url: artifactURL, label: "Local model artifact (\(model.displayName))"))
                }
            }
        }
        return targets
    }

    nonisolated private static func isDescendant(_ candidate: URL, of directory: URL) -> Bool {
        let directoryPath = directory.standardizedFileURL.path
        let candidatePath = candidate.standardizedFileURL.path
        return candidatePath == directoryPath || candidatePath.hasPrefix(directoryPath + "/")
    }

    nonisolated static func currentSecretStoreNamespace(defaults: UserDefaults = .standard) -> Int {
        max(defaults.integer(forKey: secretStoreNamespaceKey), 0)
    }

    nonisolated static func secretStoreServiceName(namespace: Int) -> String {
        guard namespace > 0 else { return secretStoreBaseServiceName }
        return "\(secretStoreBaseServiceName).v\(namespace)"
    }

    nonisolated static func currentSecretStoreServiceName(defaults: UserDefaults = .standard) -> String {
        secretStoreServiceName(namespace: currentSecretStoreNamespace(defaults: defaults))
    }

    @discardableResult
    nonisolated static func advanceSecretStoreNamespace(defaults: UserDefaults = .standard) -> Int {
        let nextNamespace = currentSecretStoreNamespace(defaults: defaults) + 1
        defaults.set(nextNamespace, forKey: secretStoreNamespaceKey)
        return nextNamespace
    }

    nonisolated static func pendingSecretCleanupNamespaces(
        defaults: UserDefaults = .standard
    ) -> [Int] {
        let currentNamespace = currentSecretStoreNamespace(defaults: defaults)
        let rawValues = defaults.array(forKey: pendingSecretCleanupNamespacesKey) ?? []
        return Array(
            Set(
                rawValues.compactMap { value -> Int? in
                    guard let number = value as? NSNumber else { return nil }
                    let namespace = number.intValue
                    guard namespace >= 0, namespace < currentNamespace else { return nil }
                    return namespace
                }
            )
        )
        .sorted()
        .suffix(64)
        .map { $0 }
    }

    nonisolated static func setPendingSecretCleanupNamespaces(
        _ namespaces: [Int],
        defaults: UserDefaults = .standard
    ) {
        let currentNamespace = currentSecretStoreNamespace(defaults: defaults)
        let normalized = Array(Set(namespaces.filter { $0 >= 0 && $0 < currentNamespace }))
            .sorted()
            .suffix(64)
            .map { $0 }
        if normalized.isEmpty {
            defaults.removeObject(forKey: pendingSecretCleanupNamespacesKey)
        } else {
            defaults.set(normalized, forKey: pendingSecretCleanupNamespacesKey)
        }
    }

    nonisolated static func pendingArtifactCleanupPaths(
        defaults: UserDefaults = .standard,
        fileManager: FileManager = .default,
        appSupportDirectory: URL? = nil,
        cachesDirectory: URL? = nil
    ) -> [String] {
        let rawPaths = defaults.stringArray(forKey: pendingArtifactCleanupPathsKey) ?? []
        var seen = Set<String>()
        return rawPaths.compactMap { rawPath -> String? in
            let url = URL(fileURLWithPath: rawPath).standardizedFileURL
            guard seen.insert(url.path).inserted,
                  isApprovedStagedArtifactURL(
                    url,
                    using: fileManager,
                    appSupportDirectory: appSupportDirectory,
                    cachesDirectory: cachesDirectory
                  ) else {
                return nil
            }
            return url.path
        }
        .suffix(128)
        .map { $0 }
    }

    nonisolated static func setPendingArtifactCleanupPaths(
        _ paths: [String],
        defaults: UserDefaults = .standard,
        fileManager: FileManager = .default,
        appSupportDirectory: URL? = nil,
        cachesDirectory: URL? = nil
    ) {
        var seen = Set<String>()
        let normalized = paths.compactMap { rawPath -> String? in
            let url = URL(fileURLWithPath: rawPath).standardizedFileURL
            guard seen.insert(url.path).inserted,
                  isApprovedStagedArtifactURL(
                    url,
                    using: fileManager,
                    appSupportDirectory: appSupportDirectory,
                    cachesDirectory: cachesDirectory
                  ) else {
                return nil
            }
            return url.path
        }
        .suffix(128)
        .map { $0 }

        if normalized.isEmpty {
            defaults.removeObject(forKey: pendingArtifactCleanupPathsKey)
        } else {
            defaults.set(normalized, forKey: pendingArtifactCleanupPathsKey)
        }
    }

    nonisolated private static func isApprovedStagedArtifactURL(
        _ url: URL,
        using fileManager: FileManager,
        appSupportDirectory: URL?,
        cachesDirectory: URL?
    ) -> Bool {
        guard url.lastPathComponent.hasPrefix(stagedArtifactFilenamePrefix) else { return false }

        let resolvedAppSupport = appSupportDirectory
            ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        let resolvedCaches = cachesDirectory
            ?? fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first

        var approvedRoots: [URL] = []
        if let resolvedAppSupport {
            approvedRoots.append(resolvedAppSupport.appendingPathComponent("VPStudio", isDirectory: true))
        }
        if let resolvedCaches {
            // The top-level VPStudio cache directory is staged beside itself,
            // so its transaction path lives directly under Caches.
            approvedRoots.append(resolvedCaches)
            approvedRoots.append(resolvedCaches.appendingPathComponent("VPStudio", isDirectory: true))
            if let hubRoot = LocalDownloadService.hubCacheRootDirectoryURL(cachesDirectory: resolvedCaches) {
                approvedRoots.append(hubRoot)
            }
        }
        return approvedRoots.contains { isDescendant(url, of: $0) }
    }

    var secretStore: any SecretStore {
        if _secretStore == nil {
            if let injectedSecretStore {
                _secretStore = injectedSecretStore
            } else {
                _secretStore = KeychainSecretStore(serviceName: Self.currentSecretStoreServiceName())
            }
        }
        return _secretStore!
    }

    var settingsManager: SettingsManager {
        if _settingsManager == nil {
            _settingsManager = SettingsManager(
                database: database,
                secretStore: secretStore,
                mutationGate: dataMutationGate,
                mutationGeneration: stateGeneration
            )
        }
        return _settingsManager!
    }

    var debridManager: DebridManager {
        if _debridManager == nil {
            _debridManager = DebridManager(
                database: database,
                secretStore: secretStore,
                mutationGate: dataMutationGate,
                mutationGeneration: stateGeneration
            )
        }
        return _debridManager!
    }

    var indexerManager: IndexerManager {
        if _indexerManager == nil {
            _indexerManager = IndexerManager(
                database: database,
                secretStore: secretStore,
                mutationGate: dataMutationGate,
                mutationGeneration: stateGeneration
            )
        }
        return _indexerManager!
    }

    var yawfStreamClient: YAWFStreamClient {
        if _yawfStreamClient == nil {
            _yawfStreamClient = YAWFStreamClient(settingsManager: settingsManager)
        }
        return _yawfStreamClient!
    }

    func resolveStream(from context: StreamRecoveryContext) async throws -> StreamInfo {
        let stream: StreamInfo
        switch context.effectiveResolutionAuthority {
        case .localDebrid:
            stream = try await debridManager.resolveStream(from: context)
        case .yawfStream:
            stream = try await yawfStreamClient.resolveStream(from: context)
        }
        // Continue Watching and History resolve the saved file again: keep its 3D claim.
        return stream.keeping3DClaim(of: context)
    }

    func cleanupRemoteTransfer(from context: StreamRecoveryContext) async {
        guard context.effectiveResolutionAuthority == .localDebrid else { return }
        await debridManager.cleanupRemoteTransfer(from: context)
    }

    var downloadManager: DownloadManager {
        if _downloadManager == nil {
            #if DEBUG && targetEnvironment(simulator)
            if let controlled = DownloadTransferSimulatorQA.makeManager(database: database) {
                _downloadManager = controlled
                return controlled
            }
            #endif
            let debrid = debridManager
            let yawf = yawfStreamClient
            _downloadManager = DownloadManager(
                database: database,
                streamRefresher: { context in
                    switch context.effectiveResolutionAuthority {
                    case .localDebrid:
                        return try await debrid.resolveStream(from: context)
                    case .yawfStream:
                        return try await yawf.resolveStream(from: context)
                    }
                },
                remoteTransferCleaner: { context in
                    guard context.effectiveResolutionAuthority == .localDebrid else { return }
                    await debrid.cleanupRemoteTransfer(from: context)
                },
                secretStore: secretStore
            )
        }
        return _downloadManager!
    }

    var environmentCatalogManager: EnvironmentCatalogManager {
        if _environmentCatalogManager == nil {
            _environmentCatalogManager = EnvironmentCatalogManager(
                database: database,
                mutationGate: dataMutationGate,
                mutationGeneration: stateGeneration
            )
        }
        return _environmentCatalogManager!
    }

    var scrobbleCoordinator: ScrobbleCoordinator {
        if _scrobbleCoordinator == nil {
            _scrobbleCoordinator = ScrobbleCoordinator(
                settingsManager: settingsManager,
                secretStore: secretStore,
                authorizationGate: { [weak self] in
                    guard let self else { return false }
                    return !self.isResettingAllData && !self.isDisconnectingTrakt
                },
                lifecycleGate: traktSessionLifecycleGate
            )
        }
        return _scrobbleCoordinator!
    }

    /// Creates a configured `TraktSyncOrchestrator` by reading Trakt credentials
    /// from settings. Returns `nil` if credentials are missing.
    func makeTraktSyncOrchestrator() async -> TraktSyncOrchestrator? {
        guard !isResettingAllData, !isDisconnectingTrakt else { return nil }
        let generation = stateGeneration
        let credentialGeneration = traktSyncGeneration
        let settingsManager = self.settingsManager
        let userClientId = try? await settingsManager.getString(key: SettingsKeys.traktClientId)
        let userClientSecret = try? await settingsManager.getString(key: SettingsKeys.traktClientSecret)
        guard let creds = TraktDefaults.resolvedCredentials(
            userClientId: userClientId,
            userClientSecret: userClientSecret
        ) else { return nil }
        let clientId = creds.clientId
        let clientSecret = creds.clientSecret

        let service = TraktSyncService(
            clientId: clientId,
            clientSecret: clientSecret,
            onTokensRefreshed: { [settingsManager] access, refresh in
                let shouldPersistTokens = await MainActor.run { [weak self] in
                    guard let self else { return false }
                    return self.stateGeneration == generation
                        && self.traktSyncGeneration == credentialGeneration
                        && !self.isResettingAllData
                        && !self.isDisconnectingTrakt
                }
                guard shouldPersistTokens else { return }
                do {
                    try await settingsManager.setRefreshedTraktTokenPair(
                        accessToken: access,
                        replacementRefreshToken: refresh
                    )
                } catch {
                    let message = AppStateErrorPresentationPolicy.displayMessage(for: error)
                    Self.logger.error("Failed to persist refreshed Trakt tokens: \(message, privacy: .private)")
                }
            }
        )

        guard generation == stateGeneration,
              credentialGeneration == traktSyncGeneration,
              !isResettingAllData,
              !isDisconnectingTrakt else {
            return nil
        }

        if let tokenPair = try? await settingsManager.getTraktTokenPair(),
           let accessToken = tokenPair.accessToken,
           !accessToken.isEmpty {
            await service.setTokens(access: accessToken, refresh: tokenPair.refreshToken)
        }

        guard generation == stateGeneration,
              credentialGeneration == traktSyncGeneration,
              !isResettingAllData,
              !isDisconnectingTrakt else {
            await service.invalidateSession()
            return nil
        }

        return TraktSyncOrchestrator(
            traktService: service,
            database: database,
            settingsManager: settingsManager
        )
    }

    var libraryCSVImportService: LibraryCSVImportService {
        if _libraryCSVImportService == nil {
            let mutationClock = dataMutationClock
            _libraryCSVImportService = LibraryCSVImportService(
                database: database,
                mutationGeneration: { mutationClock.current() }
            )
        }
        return _libraryCSVImportService!
    }

    func makeLibraryListBackupService() -> LibraryListBackupService {
        let mutationClock = dataMutationClock
        return LibraryListBackupService(database: database, mutationGeneration: { mutationClock.current() })
    }

    var networkMonitor: NetworkMonitor {
        if _networkMonitor == nil {
            _networkMonitor = NetworkMonitor()
        }
        return _networkMonitor!
    }

    var aiAssistantManager: AIAssistantManager {
        if _aiAssistantManager == nil {
            _aiAssistantManager = AIAssistantManager(database: database)
        }
        return _aiAssistantManager!
    }

    var localCatalogStore: LocalModelCatalogStore {
        if _localCatalogStore == nil {
            _localCatalogStore = LocalModelCatalogStore(database: database)
        }
        return _localCatalogStore!
    }

    var localDownloadService: LocalDownloadService {
        if _localDownloadService == nil {
            _localDownloadService = LocalDownloadService(catalogStore: localCatalogStore)
        }
        return _localDownloadService!
    }

    var localInferenceEngine: LocalInferenceEngine {
        if _localInferenceEngine == nil {
            _localInferenceEngine = LocalInferenceEngine(catalogStore: localCatalogStore)
        }
        return _localInferenceEngine!
    }

    func createMetadataService(apiKey: String) -> any MetadataProvider {
        let configuration = MetadataProviderConfiguration(omdbApiKey: apiKey)
        return CachingMetadataProvider(
            wrapping: MetadataProviderFactory.make(configuration: configuration),
            configuration: configuration
        )
    }

    func createMetadataService(configuration: MetadataProviderConfiguration) -> any MetadataProvider {
        CachingMetadataProvider(
            wrapping: MetadataProviderFactory.make(configuration: configuration),
            configuration: configuration
        )
    }

    /// Discover, Explore and title details can use the connected catalog without
    /// copying server-side metadata keys into the app's settings or Keychain.
    func browserMetadataConfiguration() async throws -> MetadataProviderConfiguration {
        var configuration = try await settingsManager.getMetadataProviderConfiguration()
        // A connected YAWF server keeps precedence over a TMDB key saved on
        // this device, as before TMDB alone counted as a catalog; only a
        // local OMDb key has ever replaced the server's shared catalog.
        guard !configuration.hasOMDb,
              try await settingsManager.getBool(key: SettingsKeys.yawfStreamEnabled) else { return configuration }
        configuration.yawfCatalog = try await yawfStreamClient.catalogAccess()
        return configuration
    }

    func invalidateYAWFDiscovery() {
        guard discoverViewModel.isUsingYAWFCatalog || discoverCollectionViewModel.isUsingYAWFCatalog else { return }
        discoverViewModel.invalidateYAWFCatalog()
        discoverCollectionViewModel.invalidateYAWFCatalog()
        discoverDetailRoute = nil
        discoverCollectionDetailRoute = nil
        discoverCollectionSelection = nil
    }

    func switchYAWFViewingProfile(_ target: YAWFViewingProfiles.Profile, from snapshot: YAWFViewingProfiles,
                                  unlock: String?) async throws -> YAWFViewingProfiles {
        guard !isResettingAllData, activePlayerSession == nil else { throw YAWFViewingProfilesError.finishPlayback }
        guard !isSwitchingYAWFViewingProfile else { throw YAWFViewingProfilesError.switching }
        isSwitchingYAWFViewingProfile = true
        invalidateYAWFProfileViews()
        // A missing acknowledgment can still mean the server switched. Never
        // keep mounted history, reports, or catalog data from the old viewer.
        defer {
            isSwitchingYAWFViewingProfile = false
            invalidateYAWFProfileViews()
        }
        return try await yawfStreamClient.switchViewingProfile(target, from: snapshot, unlock: unlock)
    }

    private func invalidateYAWFProfileViews() {
        yawfHistoryProgressFeedback = nil
        invalidateYAWFDiscovery()
        NotificationCenter.default.post(name: .yawfCatalogConnectionDidChange, object: nil)
    }

    func releaseCalendarConfiguration() async throws -> MetadataProviderConfiguration {
        var configuration = try await settingsManager.getMetadataProviderConfiguration()
        guard !configuration.hasTMDb,
              try await settingsManager.getBool(key: SettingsKeys.yawfStreamEnabled) else { return configuration }
        configuration.yawfCatalog = try await yawfStreamClient.catalogAccess()
        return configuration
    }

    func loadReleaseCalendar(force: Bool = false, includeMovies: Bool = true) async {
        await releaseCalendarViewModel.load(database: database, settings: settingsManager, force: force,
            includeMovies: includeMovies, configurationLoader: { try await self.releaseCalendarConfiguration() })
    }

    // MARK: - Initialization

    func retryDeferredResetCleanup(
        defaults: UserDefaults = .standard,
        fileManager: FileManager = .default,
        appSupportDirectory: URL? = nil,
        cachesDirectory: URL? = nil
    ) async {

        var remainingArtifactPaths: [String] = []
        for path in Self.pendingArtifactCleanupPaths(
            defaults: defaults,
            fileManager: fileManager,
            appSupportDirectory: appSupportDirectory,
            cachesDirectory: cachesDirectory
        ) {
            guard fileManager.fileExists(atPath: path) else { continue }
            do {
                try fileManager.removeItem(at: URL(fileURLWithPath: path))
            } catch {
                remainingArtifactPaths.append(path)
            }
        }
        Self.setPendingArtifactCleanupPaths(
            remainingArtifactPaths,
            defaults: defaults,
            fileManager: fileManager,
            appSupportDirectory: appSupportDirectory,
            cachesDirectory: cachesDirectory
        )

        var remainingSecretNamespaces: [Int] = []
        for namespace in Self.pendingSecretCleanupNamespaces(defaults: defaults) {
            do {
                if let cleanupRetiredSecretNamespace = testHooks.cleanupRetiredSecretNamespace {
                    try await cleanupRetiredSecretNamespace(namespace)
                } else if injectedSecretStore == nil {
                    let retiredStore = KeychainSecretStore(
                        serviceName: Self.secretStoreServiceName(namespace: namespace)
                    )
                    try await retiredStore.deleteAllSecrets()
                } else {
                    // An injected store has no namespace-addressable factory.
                    // Preserve the marker for a production launch to retry.
                    remainingSecretNamespaces.append(namespace)
                }
            } catch {
                remainingSecretNamespaces.append(namespace)
            }
        }
        Self.setPendingSecretCleanupNamespaces(remainingSecretNamespaces, defaults: defaults)

        let hasDeferredCleanup = !remainingArtifactPaths.isEmpty || !remainingSecretNamespaces.isEmpty
        resetCleanupWarning = hasDeferredCleanup ? Self.deferredResetCleanupMessage : nil
        if hasDeferredCleanup {
            Self.logger.warning("Deferred reset cleanup remains pending and will be retried on the next launch.")
        }
    }

    /// The button on the Cleanup Pending card.
    func retryCleanup() async {
        await retryDeferredResetCleanup()
        await retryPendingRemovals()
    }

    /// Removed sources and downloads whose sign-in, link or file could not be deleted, and changes of a saved
    /// secret that are not undone yet.
    func retryPendingRemovals() async {
        let restores = try? await secretStore.finishInterruptedChanges()
        let secrets = try? await database.retrySecretRemovals(from: secretStore)
        let files = await downloadManager.retryFileRemovals()
        showPending(restores: restores, removals: files > 0 ? files : secrets)
    }

    /// For a page that opens: looks at the removals, and tries an unfinished restore once.
    func refreshPendingRemovals() async {
        let restores = try? await secretStore.finishInterruptedChanges()
        let secrets = try? await database.pendingSecretRemovals().count
        let files = try? await database.pendingFileRemovals().count
        showPending(restores: restores, removals: secrets.flatMap { count in files.map { count + $0 } })
    }

    /// nil when the keychain or the database did not say: then what was shown about them stays.
    private func showPending(restores: Int?, removals: Int?) {
        let shown = resetCleanupWarning
        guard shown == nil || shown == Self.pendingRestoreMessage || shown == Self.pendingRemovalMessage else { return }
        let waits = restores.map { $0 > 0 } ?? (shown == Self.pendingRestoreMessage)
        let remains = removals.map { $0 > 0 } ?? (shown == Self.pendingRemovalMessage)
        resetCleanupWarning = waits ? Self.pendingRestoreMessage : remains ? Self.pendingRemovalMessage : nil
    }

    var network: NetworkModeState { resetDependencies?.network ?? .shared }
    var networkMode: NetworkMode { network.mode }

    /// Reads the saved privacy mode into the process-wide network gate. What cannot be read changes nothing:
    /// the last known mode stays, or the strictest one if none is known, and the read is tried again.
    func refreshNetworkMode() async {
        let network = self.network, before = network.known, choices = networkModeChoices
        var saved: NetworkMode?
        do {
            let raw = try await settingsManager.getString(key: SettingsKeys.networkMode)
            // An empty stand-in database does not say that the viewer never chose.
            if raw != nil || !databaseIsStandIn { saved = NetworkMode.resolved(raw) }
        } catch {
            // The page that asked has closed.
            guard !Task.isCancelled else { return }
        }
        await testHooks.afterNetworkModeRead?()
        // The viewer chose while this read was under way.
        guard choices == networkModeChoices else { return }
        if let saved {
            network.mode = saved
            networkModeNotice = nil
        } else {
            networkModeNotice = Self.unreadNetworkModeLine(stays: network.known)
            retryNetworkMode()
        }
        // From "can't be read" to Offline the rules stay the same, but not what the pages say.
        if network.known != before { NotificationCenter.default.post(name: .networkModeDidChange, object: nil) }
    }

    nonisolated static func unreadNetworkModeLine(stays mode: NetworkMode?) -> String {
        mode.map { "VPStudio couldn’t read your privacy mode. It stays in \($0.title) and keeps trying." }
            ?? "VPStudio couldn’t read your privacy mode, so internet connections stay off. It keeps trying."
    }

    nonisolated static func nextNetworkModeDelay(after delay: Duration) -> Duration { min(delay * 2, .seconds(60)) }

    private func retryNetworkMode() {
        guard networkModeRetry == nil else { return }
        let first = networkModeRetryDelay
        networkModeRetry = Task { [weak self] in
            var delay = first
            while true {
                try? await Task.sleep(for: delay)
                guard let self else { return }
                if !self.isResettingAllData { await self.refreshNetworkMode() }
                if self.networkModeNotice == nil {
                    self.networkModeRetry = nil
                    return
                }
                delay = Self.nextNetworkModeDelay(after: delay)
            }
        }
    }

    /// The viewer's own choice. It is in force once it is saved.
    func chooseNetworkMode(_ mode: NetworkMode) async throws {
        savingNetworkMode = mode
        defer { savingNetworkMode = nil }
        try await settingsManager.setString(key: SettingsKeys.networkMode, value: mode.rawValue)
        networkModeChoices += 1
        network.mode = mode
        networkModeNotice = nil
        NotificationCenter.default.post(name: .networkModeDidChange, object: nil)
    }

    func bootstrap() async {
        guard !Task.isCancelled, !isResettingAllData, bootstrappedGeneration != stateGeneration else { return }
        if let bootstrapTask {
            await bootstrapTask.value
            return
        }

        // The Main window is transient on visionOS. Its cancellation must not
        // cancel startup for the whole app, and a new window can join the task.
        let generation = stateGeneration
        let task = Task { [weak self] in
            guard let self else { return }
            await self.performBootstrap(generation: generation)
        }
        bootstrapTask = task
        await task.value
    }

    /// Try Again on the card above the page, and every return to the app: the privacy mode and the saved sign-ins,
    /// whichever could not be read.
    func retryUnreadStorage() async {
        if networkModeNotice != nil { await refreshNetworkMode() }
        await retrySecretStorage()
    }

    /// The saved sign-ins, while they could not be read.
    func retrySecretStorage() async {
        guard secretStorageWarning != nil, !isRetryingSecretStorage else { return }
        isRetryingSecretStorage = true
        defer { isRetryingSecretStorage = false }
        await bootstrap()
        guard secretStorageWarning == nil else { return }
        // Pages that failed to read a key load again. Not settingsDidChange: it would replace text that
        // is typed on a settings page and not saved yet.
        NotificationCenter.default.post(name: .metadataApiKeyDidChange, object: nil)
        NotificationCenter.default.post(name: .indexersDidChange, object: nil)
    }

    private func performBootstrap(generation: UInt64) async {
        defer {
            bootstrapTask = nil
            isBootstrapping = false
        }
        #if DEBUG && targetEnvironment(simulator)
        if FunctionalSimulatorQA.verifiesDiscoverReturn {
            PlaybackTrace.emit("QA application bootstrap started")
        }
        #endif
        QAResponsivenessTrace.launchStep("bootstrap-start")
        await retryDeferredResetCleanup()
        QAResponsivenessTrace.launchStep("reset-cleanup")
        do {
            try Task.checkCancellation()
            // Initialize the database eagerly so any filesystem errors surface here
            // rather than crashing later from an unexpected code path.
            if _database == nil {
                _ = database
            }
            QAResponsivenessTrace.launchStep("database-open")

            if let migrate = testHooks.migrate {
                try await migrate()
            } else {
                try await database.migrate()
                QAResponsivenessTrace.launchStep("migrate")
                try Task.checkCancellation()
                // Housekeeping is not a setup prerequisite. Let the affected
                // history screen explain and retry an unavailable read.
                do {
                    _ = try await database.runRetentionSweepIfNeeded(playing: activePlayerSession?.mediaId)
                } catch {
                    try Task.checkCancellation()
                    let message = AppStateErrorPresentationPolicy.displayMessage(for: error)
                    Self.logger.warning("Watch history maintenance deferred: \(message, privacy: .private)")
                }
                QAResponsivenessTrace.launchStep("retention-sweep")
                try Task.checkCancellation()

                // Converge the historical tmdb-stub identity backlog off the
                // launch-critical path. Resumable, one stub per transaction, and
                // error-isolated so it can never block or fail bootstrap. The
                // handle is retained so Reset All Data can cancel it — an
                // unowned fold must not write log rows after the reset wipe.
                let identityFoldDatabase = database
                identityFoldMaintenanceTask?.cancel()
                identityFoldMaintenanceTask = Task.detached(priority: .utility) {
                    _ = try? await identityFoldDatabase.runIdentityFoldMaintenance()
                }
            }

            try Task.checkCancellation()
            // Apply the saved privacy mode before any service makes a request. A first launch has no
            // table to read it from until the migration above has run.
            await refreshNetworkMode()
            QAResponsivenessTrace.launchStep("network-mode")
#if DEBUG && targetEnvironment(simulator)
            try await FunctionalSimulatorQA.seed(database: database, settings: settingsManager)
#endif
            QAResponsivenessTrace.launchStep("qa-seed")
            var secretStorageFailed = false
            do {
                try await migratePersistedSecretsIfNeeded()
            } catch let error as SecretStoreError where error.isStorageFailure {
                secretStorageFailed = true
            } catch let error as IncompleteRollbackError where error.isStorageFailure {
                secretStorageFailed = true
            }
            QAResponsivenessTrace.launchStep("secrets")
            try Task.checkCancellation()

            if let initializeDebrid = testHooks.initializeDebrid {
                try await initializeDebrid()
            } else {
                try await debridManager.initialize()
            }
            try Task.checkCancellation()

            QAResponsivenessTrace.launchStep("debrid")
            // Start download-manager resume work early so persisted jobs can
            // rehydrate even if the user never opens the Downloads screen.
            _ = downloadManager
            await retryPendingRemovals()
            QAResponsivenessTrace.launchStep("downloads")

            // Environment bootstrap is non-fatal — the app works without environments
            do {
                if let bootstrapEnvironments = testHooks.bootstrapEnvironments {
                    try await bootstrapEnvironments()
                } else {
                    try await environmentCatalogManager.bootstrapCuratedAssets()
                }

                try Task.checkCancellation()
                let activeAsset: EnvironmentAsset?
                if let fetchActiveEnvironment = testHooks.fetchActiveEnvironment {
                    activeAsset = try await fetchActiveEnvironment()
                } else {
                    activeAsset = try await environmentCatalogManager.activeAsset()
                }
                try Task.checkCancellation()
                selectedEnvironmentAsset = activeAsset
            } catch {
                try Task.checkCancellation()
                environmentBootstrapWarning = AppStateErrorPresentationPolicy.displayMessage(for: error)
            }

            QAResponsivenessTrace.launchStep("rooms")
            let hasDebridConfig: Bool
            if let fetchDebridConfigs = testHooks.fetchDebridConfigs {
                hasDebridConfig = try await !fetchDebridConfigs().isEmpty
            } else {
                hasDebridConfig = try await !database.fetchDebridConfigs().isEmpty
            }

            let hasReadyDebridService: Bool
            if let availableDebridServices = testHooks.availableDebridServices {
                hasReadyDebridService = await !availableDebridServices().isEmpty
            } else {
                hasReadyDebridService = await !debridManager.availableServices().isEmpty
            }

            let hasMetadataApiKey: Bool
            if let fetchMetadataApiKey = testHooks.fetchMetadataApiKey {
                let metadataApiKey = try await fetchMetadataApiKey() ?? ""
                hasMetadataApiKey = !metadataApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            } else {
                do {
                    hasMetadataApiKey = try await settingsManager.hasMetadataProviderConfiguration()
                } catch {
                    hasMetadataApiKey = false
                    if (error as? SecretStoreError)?.isStorageFailure == true { secretStorageFailed = true }
                }
            }

            try Task.checkCancellation()
            QAResponsivenessTrace.launchStep("setup-state")
            secretStorageWarning = secretStorageFailed ? SecretStoreError.storageFailureMessage : nil
            // An account that can't be read is not a missing account.
            setupRecommendationNeeded = !secretStorageFailed
                && (!hasDebridConfig || !hasReadyDebridService || !hasMetadataApiKey)

            if LocalCoreMLReleasePolicy.isAvailable {
                await localCatalogStore.seedCatalog()
            }
            try await localCatalogStore.reconcileInterruptedDownloads()
            if LocalCoreMLReleasePolicy.isAvailable {
                await localInferenceEngine.startMonitoring()
            }
            try Task.checkCancellation()
            QAResponsivenessTrace.launchStep("local-models")
            await configureAIProviders()
            QAResponsivenessTrace.launchStep("ai-providers")
            try Task.checkCancellation()

            let diagnosticsEnabled = (try? await settingsManager.getBool(
                key: SettingsKeys.runtimeDiagnosticsEnabled,
                default: false
            )) ?? false

            // Auto-sync with Trakt on launch if credentials are available
            await cancelAndAwaitTraktSyncWork(invalidateGeneration: false)
            try Task.checkCancellation()
            QAResponsivenessTrace.launchStep("trakt")
            backgroundTraktSyncTask = Task { [weak self] in
                guard !Task.isCancelled, let self else { return }
                _ = await self.performTraktSyncAndRefreshLocalState(expectedGeneration: generation)
            }
            runtimeDiagnosticsEnabled = diagnosticsEnabled
            // Not finished while saved sign-ins are unread: the next bootstrap starts over.
            if !secretStorageFailed { bootstrappedGeneration = generation }
            RuntimeMemoryDiagnostics.capture(event: .appBootstrapCompleted, enabled: diagnosticsEnabled)
            QAResponsivenessTrace.launchStep("bootstrap-done")
        } catch {
            guard !Task.isCancelled else { return }
            let message = AppStateErrorPresentationPolicy.displayMessage(for: error)
            Self.logger.error("Bootstrap error: \(message, privacy: .private)")
            // The start may have failed before the mode was read. Say so, and keep trying.
            if network.known == nil { await refreshNetworkMode() }
            isShowingSetup = true
        }
    }

    @discardableResult
    func performTraktSyncAndRefreshLocalState(expectedGeneration: UInt64? = nil) async -> TraktSyncOrchestrator.SyncResult? {
        guard !Task.isCancelled, !isResettingAllData, !isDisconnectingTrakt else { return nil }
        if let activeTraktSyncTask {
            return await activeTraktSyncTask.value
        }

        let generation = expectedGeneration ?? stateGeneration
        let credentialGeneration = traktSyncGeneration
        guard generation == stateGeneration, credentialGeneration == traktSyncGeneration else { return nil }

        let task = Task { [weak self] in
            await self?.runTraktSyncAndRefreshLocalState(
                expectedGeneration: generation,
                expectedCredentialGeneration: credentialGeneration
            )
        }
        activeTraktSyncTask = task
        let result = await task.value
        activeTraktSyncTask = nil
        return result
    }

    func scheduleTraktSyncAfterLocalMutation(debounce: Duration = .seconds(2)) {
        guard !isResettingAllData, !isDisconnectingTrakt else { return }
        localMutationTraktSyncTask?.cancel()
        let generation = stateGeneration
        localMutationTraktSyncTask = Task { [weak self] in
            do {
                try await Task.sleep(for: debounce)
                guard !Task.isCancelled, let self else { return }
                _ = await self.performTraktSyncAndRefreshLocalState(expectedGeneration: generation)
            } catch is CancellationError {
                return
            } catch {
                return
            }
        }
    }

    private func runTraktSyncAndRefreshLocalState(
        expectedGeneration: UInt64,
        expectedCredentialGeneration: UInt64
    ) async -> TraktSyncOrchestrator.SyncResult? {
        guard expectedGeneration == stateGeneration,
              expectedCredentialGeneration == traktSyncGeneration,
              !isResettingAllData,
              !isDisconnectingTrakt else {
            return nil
        }
        guard let orchestrator = await makeTraktSyncOrchestrator() else { return nil }

        let result = await orchestrator.sync()
        guard !Task.isCancelled else { return nil }
        guard expectedGeneration == stateGeneration,
              expectedCredentialGeneration == traktSyncGeneration,
              !isResettingAllData,
              !isDisconnectingTrakt else {
            return nil
        }

        let removedHistoryEntryCount = (try? await database.runRetentionSweepIfNeeded(playing: activePlayerSession?.mediaId)) ?? 0
        guard !Task.isCancelled else { return nil }
        guard expectedGeneration == stateGeneration,
              expectedCredentialGeneration == traktSyncGeneration,
              !isResettingAllData,
              !isDisconnectingTrakt else {
            return nil
        }

        applyTraktSyncLocalRefresh(for: result, removedHistoryEntryCount: removedHistoryEntryCount)
        return result
    }

    private func cancelAndAwaitTraktSyncWork(invalidateGeneration: Bool) async {
        let snapshot = cancelTraktSyncWork(invalidateGeneration: invalidateGeneration)
        await drainAndClearTraktSyncWork(snapshot)
    }

    private func cancelTraktSyncWork(invalidateGeneration: Bool) -> TraktSyncWorkSnapshot {
        if invalidateGeneration {
            traktSyncGeneration &+= 1
        }
        let snapshot = TraktSyncWorkSnapshot(
            backgroundTask: backgroundTraktSyncTask,
            activeTask: activeTraktSyncTask,
            mutationTask: localMutationTraktSyncTask
        )

        snapshot.backgroundTask?.cancel()
        snapshot.activeTask?.cancel()
        snapshot.mutationTask?.cancel()
        return snapshot
    }

    private func drainAndClearTraktSyncWork(_ snapshot: TraktSyncWorkSnapshot) async {
        await snapshot.backgroundTask?.value
        _ = await snapshot.activeTask?.value
        await snapshot.mutationTask?.value

        backgroundTraktSyncTask = nil
        activeTraktSyncTask = nil
        localMutationTraktSyncTask = nil
    }

    func disconnectTrakt() async throws {
        guard !isResettingAllData else { throw TraktDisconnectError.resetInProgress }
        guard !isDisconnectingTrakt else { throw TraktDisconnectError.alreadyInProgress }
        isDisconnectingTrakt = true
        traktSessionLifecycleGate.closeAdmission()
        defer {
            _ = traktSessionLifecycleGate.openAdmission()
            isDisconnectingTrakt = false
        }

        // Invalidate the sync credential generation and request cancellation
        // synchronously, before the disconnect transaction's first suspension.
        let syncWork = cancelTraktSyncWork(invalidateGeneration: true)

        // Close player/scrobble admission before the first suspension in the
        // credential transaction. The coordinator also drains any token write
        // that was admitted before this boundary.
        if let coordinator = _scrobbleCoordinator {
            await coordinator.invalidateTraktSession()
        }
        await drainAndClearTraktSyncWork(syncWork)
        try await settingsManager.setTraktTokenPair(accessToken: nil, refreshToken: nil)

        // Include the owning state as the notification object so callers that
        // need transaction-scoped observation can distinguish this disconnect
        // from unrelated settings mutations happening elsewhere in the app.
        NotificationCenter.default.post(name: .settingsDidChange, object: self)
    }

    func migratePersistedSecretsIfNeeded() async throws {
        let debridConfigs = try await database.fetchAllDebridConfigs()
        if !debridConfigs.isEmpty {
            _ = try await debridManager.persistConfigurations(debridConfigs)
        }

        let indexerConfigs = try await database.fetchAllIndexerConfigs()
        if !indexerConfigs.isEmpty {
            _ = try await indexerManager.persistConfigurations(indexerConfigs)
        }
    }

    func runQATraktRefreshIfRequested() async {
        guard let fixturePath = QARuntimeOptions.traktRefreshFixturePath else { return }

        if let delaySeconds = QARuntimeOptions.traktRefreshDelaySeconds, delaySeconds > 0 {
            do {
                try await Task.sleep(nanoseconds: QARuntimeOptions.sleepNanoseconds(for: delaySeconds))
            } catch {
                return
            }
        }

        do {
            let fileURL = URL(fileURLWithPath: fixturePath)
            let data = try Data(contentsOf: fileURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let fixture = try decoder.decode(QATraktRefreshFixture.self, from: data)

            let mediaItem = MediaItem(
                id: fixture.media.id,
                type: fixture.media.type,
                title: fixture.media.title,
                year: fixture.media.year,
                posterPath: fixture.media.posterPath,
                backdropPath: fixture.media.backdropPath,
                overview: fixture.media.overview,
                genres: fixture.media.genres ?? [],
                imdbRating: fixture.media.imdbRating,
                runtime: fixture.media.runtime,
                status: fixture.media.status,
                tmdbId: fixture.media.tmdbId,
                lastFetched: Date()
            )
            try await database.saveMediaItem(mediaItem)

            let history = WatchHistory(
                id: fixture.history.id,
                mediaId: fixture.history.mediaId ?? fixture.media.id,
                episodeId: fixture.history.episodeId,
                title: fixture.history.title,
                progress: fixture.history.progress,
                duration: fixture.history.duration,
                quality: fixture.history.quality,
                debridService: fixture.history.debridService,
                streamURL: fixture.history.streamURL,
                watchedAt: fixture.history.watchedAt,
                isCompleted: fixture.history.isCompleted
            )
            try await database.saveWatchHistory(history)

            applyTraktSyncLocalRefresh(for: .init(localRefreshTargets: [.library]))
            Self.logger.notice("Applied QA Trakt refresh fixture from \(fixturePath, privacy: .private)")
        } catch {
            let message = AppStateErrorPresentationPolicy.displayMessage(for: error)
            Self.logger.error("Failed to apply QA Trakt refresh fixture \(fixturePath, privacy: .private): \(message, privacy: .private)")
        }
    }

    func applyTraktSyncLocalRefresh(
        for result: TraktSyncOrchestrator.SyncResult,
        removedHistoryEntryCount: Int = 0
    ) {
        // `libraryDidChange` is the existing invalidation bridge for local library,
        // watchlist, folder, and history-backed library surfaces.
        if result.localRefreshTargets.contains(.library) || removedHistoryEntryCount > 0 {
            NotificationCenter.default.post(name: .libraryDidChange, object: nil)
        }

        if result.localRefreshTargets.contains(.tasteProfile) {
            NotificationCenter.default.post(name: .tasteProfileDidChange, object: nil)
        }
    }

    nonisolated static func resolvedLocalModelID(
        preferredModelID: String?,
        downloadedModels: [LocalModelDescriptor]
    ) -> String? {
        guard !downloadedModels.isEmpty else { return nil }

        let normalizedPreferredModelID = preferredModelID?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let catalogDefaultModelID = AIModelCatalog.defaultModel(for: .local)?.id
        let bundledDefaultModelID = downloadedModels.first(where: \.isDefault)?.id
        let fallbackDownloadedModelID = downloadedModels.first?.id

        let candidateModelIDs = [
            normalizedPreferredModelID,
            catalogDefaultModelID,
            bundledDefaultModelID,
            fallbackDownloadedModelID,
        ]

        for candidateModelID in candidateModelIDs {
            guard let candidateModelID, !candidateModelID.isEmpty else { continue }
            if downloadedModels.contains(where: { $0.id == candidateModelID }) {
                return candidateModelID
            }
        }

        return nil
    }

    func localAIProviderConfiguration() async -> LocalAIProviderConfiguration {
        let isEnabled = (try? await settingsManager.getBool(key: SettingsKeys.localModelEnabled)) ?? false
        let selectedModelID = try? await settingsManager.getString(key: SettingsKeys.localModelPreset)
        guard LocalCoreMLReleasePolicy.isAvailable else {
            return LocalAIProviderConfiguration(
                isEnabled: false,
                selectedModelID: selectedModelID,
                resolvedModelID: nil
            )
        }
        let downloadedModels = (try? await localCatalogStore.downloadedModels()) ?? []
        let resolvedModelID = Self.resolvedLocalModelID(
            preferredModelID: selectedModelID,
            downloadedModels: downloadedModels
        )

        return LocalAIProviderConfiguration(
            isEnabled: isEnabled,
            selectedModelID: selectedModelID,
            resolvedModelID: resolvedModelID
        )
    }

    /// Loads saved API keys from settings and registers them with the AI assistant manager.
    /// Clears all providers first so stale registrations (e.g. Ollama) don't linger.
    func configureAIProviders() async {
        var unread: Set<AIProviderKind> = []
        /// A key that cannot be read is not an absent one.
        func savedKey(_ key: String, _ provider: AIProviderKind) async -> String {
            do {
                return try await settingsManager.getString(key: key) ?? ""
            } catch {
                if !Task.isCancelled { unread.insert(provider) }
                return ""
            }
        }
        let anthropicKey = await savedKey(SettingsKeys.anthropicApiKey, .anthropic)
        let openAIKey = await savedKey(SettingsKeys.openAIApiKey, .openAI)
        let geminiKey = await savedKey(SettingsKeys.geminiApiKey, .gemini)
        let openRouterKey = await savedKey(SettingsKeys.openRouterApiKey, .openRouter)
        let mistralKey = await savedKey(SettingsKeys.mistralApiKey, .mistral)
        let minimaxKey = await savedKey(SettingsKeys.minimaxApiKey, .minimax)
        let ollamaURL = (try? await settingsManager.getString(key: SettingsKeys.ollamaEndpoint)) ?? "http://localhost:11434"
        let anthropicModel = try? await settingsManager.getString(key: SettingsKeys.anthropicModelPreset)
        let openAIModel = try? await settingsManager.getString(key: SettingsKeys.openAIModelPreset)
        let geminiModel = try? await settingsManager.getString(key: SettingsKeys.geminiModelPreset)
        let openRouterModel = try? await settingsManager.getString(key: SettingsKeys.openRouterModelPreset)
        let mistralModel = try? await settingsManager.getString(key: SettingsKeys.mistralModelPreset)
        let minimaxModel = try? await settingsManager.getString(key: SettingsKeys.minimaxModelPreset)
        let ollamaModel = try? await settingsManager.getString(key: SettingsKeys.ollamaModelPreset)

        let manager = aiAssistantManager
        await manager.clearProviders(unread: unread) { [weak self] in
            guard let self, !self.isResettingAllData else { return }
            await self.configureAIProviders()
        }

        let configuredCloudProviders = AISettingsPolicy.enabledCloudProviders(
            candidates: [
                (.anthropic, anthropicKey),
                (.openAI, openAIKey),
                (.gemini, geminiKey),
                (.openRouter, openRouterKey),
                (.mistral, mistralKey),
                (.minimax, minimaxKey),
            ]
        )
        for provider in configuredCloudProviders {
            switch provider {
            case .anthropic:
                await manager.configure(provider: .anthropic, apiKey: anthropicKey, model: anthropicModel)
            case .openAI:
                await manager.configure(provider: .openAI, apiKey: openAIKey, model: openAIModel)
            case .gemini:
                await manager.configure(provider: .gemini, apiKey: geminiKey, model: geminiModel)
            case .openRouter:
                await manager.configure(provider: .openRouter, apiKey: openRouterKey, model: openRouterModel)
            case .mistral:
                await manager.configure(provider: .mistral, apiKey: mistralKey, model: mistralModel)
            case .minimax:
                await manager.configure(provider: .minimax, apiKey: minimaxKey, model: minimaxModel)
            case .ollama, .local:
                break
            }
        }
        // Only an endpoint the viewer saved: the field's localhost placeholder
        // is not a provider, and nothing answers there on Vision Pro.
        let savedOllamaEndpoint = try? await settingsManager.getString(key: SettingsKeys.ollamaEndpoint)
        if AIAvailabilityPolicy.isViewerConfiguredOllamaEndpoint(savedOllamaEndpoint) {
            await manager.configure(provider: .ollama, apiKey: "", baseURL: ollamaURL, model: ollamaModel)
        }

        // Register local on-device provider if enabled and a model is downloaded
        let localConfiguration = await localAIProviderConfiguration()
        if localConfiguration.isUsable, let localModelID = localConfiguration.resolvedModelID {
            let provider = LocalMLXProvider(
                inferenceEngine: localInferenceEngine,
                modelID: localModelID
            )
            await manager.registerProvider(kind: .local, provider: provider)
        }
        hasConfiguredAIProvider = await manager.hasConfiguredProvider
    }

    @discardableResult
    func activateEnvironmentAsset(_ asset: EnvironmentAsset,
                                  canCommitSelection: (@MainActor @Sendable () -> Bool)? = nil) async -> Bool {
        guard !Task.isCancelled, !isResettingAllData, canCommitSelection?() ?? true else { return false }
        let generation = dataMutationGeneration
        let manager = environmentCatalogManager
        guard (try? await manager.activateAsset(id: asset.id, canCommitSelection: canCommitSelection)) == true,
              !Task.isCancelled, generation == dataMutationGeneration, !isResettingAllData,
              let activeAsset = try? await manager.activeAsset(), activeAsset.id == asset.id,
              !Task.isCancelled, generation == dataMutationGeneration, !isResettingAllData,
              canCommitSelection?() ?? true else { return false }
        selectedEnvironmentAsset = activeAsset
        return true
    }

    @discardableResult
    func selectSuggestedEnvironmentAsset(_ asset: EnvironmentAsset) async -> Bool {
        await activateEnvironmentAsset(asset)
    }

    func reconcileEnvironmentSelection(withLoadedAssets assets: [EnvironmentAsset]) {
        let activeAsset = assets.first { $0.isActive }
        guard let selectedAssetID = selectedEnvironmentAsset?.id.trimmingCharacters(in: .whitespacesAndNewlines),
              !selectedAssetID.isEmpty else {
            selectedEnvironmentAsset = activeAsset
            return
        }

        if let reloadedSelection = assets.first(where: {
            $0.id.trimmingCharacters(in: .whitespacesAndNewlines) == selectedAssetID
        }) {
            selectedEnvironmentAsset = reloadedSelection
            return
        }

        selectedEnvironmentAsset = activeAsset
    }

    func removeImportedEnvironment(id: String) async throws {
        try Task.checkCancellation()
        guard !isResettingAllData else { throw DataMutationGateError.resetInProgress }
        let generation = dataMutationGeneration
        let removed = try await environmentCatalogManager.deleteAsset(id: id, importedOnly: true)
        guard removed, generation == dataMutationGeneration, !isResettingAllData else { return }
        if selectedEnvironmentAsset?.id == id { selectedEnvironmentAsset = nil }
    }

    func renameImportedEnvironment(id: String, expectedName: String, name: String) async throws {
        try Task.checkCancellation()
        guard !isResettingAllData else { throw DataMutationGateError.resetInProgress }
        let generation = dataMutationGeneration
        let renamed = try await environmentCatalogManager.renameImportedAsset(id: id, expectedName: expectedName, name: name)
        guard generation == dataMutationGeneration, !isResettingAllData else { return }
        if var selected = selectedEnvironmentAsset, selected.id == id, selected.name == expectedName {
            selected.name = renamed.name
            selectedEnvironmentAsset = selected
        }
    }

    @discardableResult
    func clearEnvironmentSelection() async -> Bool {
        guard !Task.isCancelled, !isResettingAllData else { return false }
        let generation = dataMutationGeneration
        do {
            try await environmentCatalogManager.clearActiveAsset()
        } catch {
            return false
        }
        guard generation == dataMutationGeneration, !isResettingAllData else { return false }
        selectedEnvironmentAsset = nil
        activeEnvironment = nil
        return true
    }

    func clearEnvironmentSelectionIfCurrent(assetID: String) async {
        let normalizedAssetID = assetID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedAssetID.isEmpty else { return }
        let normalizedSelectedAssetID = selectedEnvironmentAsset?.id.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalizedSelectedAssetID != normalizedAssetID {
            guard let activeAsset = try? await environmentCatalogManager.activeAsset(),
                  activeAsset.id.trimmingCharacters(in: .whitespacesAndNewlines) == normalizedAssetID else {
                return
            }
        }
        await clearEnvironmentSelection()
    }

    func beginImmersiveTransition() -> Bool {
        guard !isImmersiveTransitionInFlight else { return false }
        immersiveTransitionRevision &+= 1
        isImmersiveTransitionInFlight = true
        return true
    }

    /// A room the system calls open appears at once. One that has not after this long never will.
    static let roomAppearanceLimit: Duration = .seconds(20)

    /// `ifNoRoomComes` closes what the system holds open and tells the viewer. The transition is still in
    /// flight then, unless the film was closed meanwhile and nobody waits for the room any more.
    func performImmersiveOpen(
        appearsWithin limit: Duration = AppState.roomAppearanceLimit,
        _ operation: @MainActor () async -> ImmersiveOpenOutcome,
        ifNoRoomComes: (@MainActor () async -> Void)? = nil
    ) async -> ImmersiveOpenOutcome {
        guard !Task.isCancelled, !isResettingAllData else { return .abandoned }
        guard !isImmersiveSpaceOpen, beginImmersiveTransition() else { return .busy }
        let revision = immersiveTransitionRevision
        let generation = dataMutationGeneration
        let outcome = await operation()
        guard revision == immersiveTransitionRevision else { return .abandoned }
        // The request task can be cancelled while the system is answering.
        // Settle our own failed transition before deciding whether to publish
        // any feedback. A successful open is settled by the scene's onAppear.
        if outcome != .opened { cancelImmersiveTransition() } else if !isImmersiveSpaceOpen {
            giveUpOnRoom(opening: revision, after: limit, ifNoRoomComes)
        }
        guard !Task.isCancelled, !isResettingAllData, generation == dataMutationGeneration else { return .abandoned }
        return outcome
    }

    /// "Opened", and no room came: without this every room answers that a change is still running until the
    /// film is closed. A room that comes later than this still settles itself in its onAppear.
    private func giveUpOnRoom(opening revision: UInt64, after limit: Duration, _ close: (@MainActor () async -> Void)?) {
        let appearance = immersiveAppearance
        Task { [weak self] in
            // In steps: with the headset off the app does not run, and all that time counts as one step.
            for _ in 0..<20 { try? await Task.sleep(for: limit / 20) }
            guard let self, revision == immersiveTransitionRevision, appearance == immersiveAppearance else { return }
            PlaybackTrace.emit("immersive room never appeared")
            // The player gave the film the room's sound at "opened". A late room takes it again itself.
            spatialAudioManager.leaveRoom()
            // Only one room can be open: the next would be refused while the system holds this one.
            await close?()
            guard revision == immersiveTransitionRevision, !isImmersiveSpaceOpen else { return }
            cancelImmersiveTransition()
        }
    }

    func cancelImmersiveTransition() {
        isImmersiveTransitionInFlight = false
    }

    func stageImmersiveDismiss(reason: ImmersiveDismissReason) {
        pendingImmersiveDismissReason = reason
        hasStagedImmersiveDismiss = true
        stagedDismissRevision = immersiveTransitionRevision
        if reason == .suspension {
            shouldRestoreImmersiveAfterSuspension = isImmersiveSpaceOpen || isImmersiveTransitionInFlight
            suspendedImmersiveEnvironment = shouldRestoreImmersiveAfterSuspension ? activeEnvironment : nil
        } else {
            shouldRestoreImmersiveAfterSuspension = false
            suspendedImmersiveEnvironment = nil
        }
    }

    /// Returns this appearance, for `retireImmersiveSpace(appearance:)`.
    @discardableResult
    func immersiveSpaceDidAppear(_ environment: EnvironmentType) -> UInt64 {
        immersiveAppearance &+= 1
        isImmersiveSpaceOpen = true
        activeEnvironment = environment
        isImmersiveTransitionInFlight = false
        pendingImmersiveDismissReason = .userInitiated
        hasStagedImmersiveDismiss = false
        systemDismissedImmersive = nil
        shouldRestoreImmersiveAfterSuspension = false
        suspendedImmersiveEnvironment = nil
        return immersiveAppearance
    }

    /// A room's onDisappear: retires the space only if no newer room has
    /// appeared since this one did. Returns whether it did.
    @discardableResult
    func retireImmersiveSpace(appearance: UInt64?, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        guard let appearance, appearance == immersiveAppearance else { return false }
        // On a switch the app has settled this room already and is opening the next one, which has not
        // appeared yet: this late disappearance must not end that opening's transition.
        if isImmersiveSpaceOpen || !isImmersiveTransitionInFlight { immersiveSpaceDidDisappear(now: now) }
        return true
    }

    func immersiveSpaceDidDisappear(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        // A system dismissal can bypass the player's explicit Leave action.
        // The space's scene is gone with it.
        spatialAudioManager.leaveRoom()
        if isImmersiveSpaceOpen, let environment = activeEnvironment {
            let bySystem = RoomLifecyclePolicy.isSystemDismissal(appStagedDismiss: hasStagedImmersiveDismiss,
                                                                 transitionInFlight: isImmersiveTransitionInFlight)
            systemDismissedImmersive = bySystem ? (environment, now) : nil
        }
        hasStagedImmersiveDismiss = false
        isImmersiveSpaceOpen = false
        activeEnvironment = nil
        isImmersiveTransitionInFlight = false
        if pendingImmersiveDismissReason != .suspension {
            shouldRestoreImmersiveAfterSuspension = false
        }
    }

    /// The player's window became active or stopped being active.
    func notePlayerWindowActivity(isActive: Bool, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        if isActive {
            playerWindowInactiveSince = nil
        } else if playerWindowInactiveSince == nil {
            playerWindowInactiveSince = now
        }
    }

    /// The app went to the background just after the system closed its room
    /// (visionOS doesn't fix the order of the two). Restore that room on
    /// return, as a staged suspension would. A crown exit while the app stays
    /// in front is the viewer leaving, and is left alone, even if the app
    /// goes to the background a few seconds later.
    @discardableResult
    func adoptSystemDismissalAsSuspension(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        defer { systemDismissedImmersive = nil }
        notePlayerWindowActivity(isActive: false, now: now)
        guard !isImmersiveSpaceOpen, let record = systemDismissedImmersive,
              RoomLifecyclePolicy.adoptsSystemDismissal(dismissedAt: record.uptime,
                                                        windowLeftActiveAt: playerWindowInactiveSince ?? now,
                                                        now: now) else { return false }
        pendingImmersiveDismissReason = .suspension
        shouldRestoreImmersiveAfterSuspension = true
        suspendedImmersiveEnvironment = record.environment
        return true
    }

    func completeImmersiveDismissIfStillPending() {
        guard isImmersiveSpaceOpen || isImmersiveTransitionInFlight else { return }
        // The closed room settled itself, and another window has begun to open the next one meanwhile.
        if let staged = stagedDismissRevision, staged != immersiveTransitionRevision { return }
        immersiveSpaceDidDisappear()
    }

    func consumeSuspendedImmersiveRestoreRequest() -> Bool {
        guard shouldRestoreImmersiveAfterSuspension else {
            suspendedImmersiveEnvironment = nil
            return false
        }
        shouldRestoreImmersiveAfterSuspension = false
        suspendedImmersiveEnvironment = nil
        return true
    }

    /// Reset reaches outside the database. Keep its domain, deletion roots,
    /// notification delivery and caches together so a test can own all of them.
    struct ResetDependencies {
        var defaults: UserDefaults = .standard
        var domain = Bundle.main.bundleIdentifier
        var notifications: NotificationCenter = .default
        var network: NetworkModeState = .shared
        var responses: URLCache = .shared
        var artwork: SecureArtworkRequestPool = .shared
        var savedArtwork: SecureArtworkRequestPool = .savedPublicArtwork
        var disk: SecurePublicArtworkDiskCache = .shared
        #if os(visionOS)
        var panoramas: HDRIDecodedImageCache = .shared
        #endif
        var supportRoot: URL?
        var cacheRoot: URL?
        var namespaceStore: (any SecretStore)?
    }

    @ObservationIgnored var resetDependencies: ResetDependencies?

    func resetAllData() async throws {
        guard !isResettingAllData else {
            throw ResetAllDataError.alreadyInProgress
        }
        let reset = resetDependencies ?? ResetDependencies()
        isResettingAllData = true
        resumedSource = nil
        browsingExperience.invalidate()
        navigationLanguage.invalidate()
        rootDownloadBadge.reset()
        rootSettingsBadge.reset()
        browserTasteRatings.reset()
        featuredWatchlist.reset()
        environmentPlaybackPreference.invalidate()
        playerDimPreference.invalidate()
        yawfHistoryProgressTasks.values.forEach { $0.cancel() }
        yawfHistoryProgressTasks.removeAll()
        yawfHistoryProgressTails.removeAll()
        yawfHistoryFeedbackOwner = nil
        yawfHistoryProgressFeedback = nil
        let pendingBootstrap = bootstrapTask
        pendingBootstrap?.cancel()
        // Stop background identity-fold maintenance before the wipe. Cancellation
        // halts further folds at the next loop boundary; the wipe itself is race-
        // safe without awaiting because (a) GRDB serializes all writes on the
        // pool, and (b) every fold re-reads its canonical row inside its own
        // write transaction — so any fold that lands after the reset DELETE finds
        // no canonical, folds nothing, and writes no fold-log row. Not awaited so
        // reset stays fast (maintenance can hold the writer for a fold txn).
        identityFoldMaintenanceTask?.cancel()
        identityFoldMaintenanceTask = nil
        traktSessionLifecycleGate.closeAdmission()
        stateGeneration &+= 1
        dataMutationClock.advance(to: stateGeneration)
        let resetGeneration = stateGeneration
        // isResettingAllData closes new admission; cancel already-admitted
        // sync work before the reset transaction's first suspension.
        playbackCheckpointQueue.cancelAll()
        let syncWork = cancelTraktSyncWork(invalidateGeneration: true)

        // Close the durable commit gate before waiting on any network-backed
        // task. Old settings/import/player work is rejected immediately instead
        // of getting a window to write while Trakt or downloads drain.
        await dataMutationGate.beginReset(nextGeneration: resetGeneration)
        reset.notifications.post(name: .appWillResetAllData, object: nil)
        // Don't replace services or wipe the database while cancelled startup
        // is still unwinding a migration or local initialization step.
        await pendingBootstrap?.value

        // Player scrobble tasks are independent of the tracked sync tasks.
        // Invalidate and drain the existing session before player teardown so
        // no captured service can add history after the reset boundary.
        if let coordinator = _scrobbleCoordinator {
            await coordinator.invalidateTraktSession()
        }
        await drainAndClearTraktSyncWork(syncWork)

        // Close player state before the durable wipe. Player persistence observes
        // `isResettingAllData` and must not create a terminal history write while
        // its scene is being dismissed for reset.
        episodeSourceSelection = nil
        episodeGuidePlaybackReturn = nil
        activePlayerSession = nil
        activeAVPlayer = nil
        #if os(visionOS)
        activeNativeCaptionPresentation = nil
        #endif
        activeVideoRenderer = nil
        fullscreenBySessionID.removeAll()
        isNativePlayerExpanded = false
        spatialAudioManager.exitImmersiveMode()

        if let downloadManager = _downloadManager {
            await downloadManager.shutdownAndAwaitAllJobs()
            // A failed reset can lazily create a fresh manager and resume the
            // still-present queue; a shut-down actor must never remain cached.
            _downloadManager = nil
        }
        await _debridManager?.shutdown()
        await _indexerManager?.shutdown()
        await _aiAssistantManager?.shutdownAndAwaitPersistence()
        // Download shutdown must precede catalog shutdown because its terminal
        // cancellation path can still publish one final catalog status update.
        await _localDownloadService?.shutdownAndAwaitActiveDownload()
        await _localInferenceEngine?.shutdown()
        await _localCatalogStore?.shutdownAndAwaitWrites()
        let persistedLocalModels = (try? await database.fetchLocalModels()) ?? []

        let defaults = reset.defaults
        let pendingSecretNamespacesBeforeReset = Self.pendingSecretCleanupNamespaces(defaults: defaults)
        let pendingArtifactPathsBeforeReset = Self.pendingArtifactCleanupPaths(defaults: defaults)
        let namespaceRotation = injectedSecretStore == nil
            ? {
                let previousNamespace = Self.currentSecretStoreNamespace(defaults: defaults)
                return (previous: previousNamespace, next: previousNamespace + 1)
            }()
            : nil
        let activeSecretStore: any SecretStore = injectedSecretStore ?? reset.namespaceStore ?? secretStore
        let rotatesSecretNamespace = namespaceRotation != nil
        // The full-domain wipe below clears this key too; preserve the value that
        // must survive a reset — the rotated namespace when rotating, otherwise the
        // current one — so an injected-store reset doesn't silently drop it to 0.
        let preservedSecretStoreNamespace = namespaceRotation?.next
            ?? Self.currentSecretStoreNamespace(defaults: defaults)
        var artifactTransaction: ReversibleFileDeletionTransaction?

        // The artwork directory is part of the staged VPStudio cache root.
        // Do not recreate it while reset is committing or rolling back.
        let artworkReset = await reset.disk.beginDataReset()
        do {
            if let cleanupPersistentArtifacts = testHooks.cleanupPersistentArtifacts {
                try cleanupPersistentArtifacts(persistedLocalModels)
            } else {
                // Same-volume staging makes the filesystem side reversible until
                // the database transaction has committed.
                var transaction = ReversibleFileDeletionTransaction(
                    targets: Self.persistentArtifactTargets(localModels: persistedLocalModels,
                        appSupportDirectory: reset.supportRoot, cachesDirectory: reset.cacheRoot)
                )
                try transaction.stage()
                artifactTransaction = transaction
            }

            if let namespaceRotation {
                defaults.set(namespaceRotation.next, forKey: Self.secretStoreNamespaceKey)
                Self.setPendingSecretCleanupNamespaces(
                    pendingSecretNamespacesBeforeReset + [namespaceRotation.previous],
                    defaults: defaults
                )
                _secretStore = nil
            }

            if !rotatesSecretNamespace {
                try await activeSecretStore.deleteAllSecrets()
            }

            // Reset the database only after filesystem cleanup succeeds so
            // a cleanup failure cannot leave the app in a partially wiped state.
            try await database.resetAllData()

            let artifactCommitFailures: [ReversibleFileDeletionTransaction.CommitFailure]
            if var transaction = artifactTransaction {
                artifactCommitFailures = transaction.commit()
                artifactTransaction = transaction
            } else {
                artifactCommitFailures = []
            }

            // Clear persisted UI state so reset behaves like a true fresh install.
            reset.responses.removeAllCachedResponses()
            if let bundleIdentifier = reset.domain {
                defaults.removePersistentDomain(forName: bundleIdentifier)
            }
            defaults.set(preservedSecretStoreNamespace, forKey: Self.secretStoreNamespaceKey)
            defaults.set(false, forKey: "onboarding.soft_setup_dismissed")
            defaults.set("", forKey: "settings.last_destination")
            defaults.set("", forKey: "settings.search_query")
            Self.setPendingArtifactCleanupPaths(
                pendingArtifactPathsBeforeReset + artifactCommitFailures.map(\.stagedURL.path),
                defaults: defaults
            )

            var pendingSecretNamespaces = pendingSecretNamespacesBeforeReset
            if let namespaceRotation {
                pendingSecretNamespaces.append(namespaceRotation.previous)
            }
            Self.setPendingSecretCleanupNamespaces(pendingSecretNamespaces, defaults: defaults)

            // Clear in-memory state
            selectedTab = .discover
            navigationLayout = .bottomTabBar
            isShowingSetup = false
            setupRecommendationNeeded = true
            secretStorageWarning = nil
            navigationResetID = UUID()
        didRestoreLaunchNavigation = false
            libraryDetailSelection = nil
            libraryActiveList = nil
            libraryBrowseByList = [:]
            libraryPosterViewport.reset()
            calendarDetailSelection = nil
            releaseCalendarViewModel.cancel()
            releaseCalendarViewModel = ReleaseCalendarViewModel()
            releaseCalendarActivity = ReleaseCalendarActivityState()
            discoverViewModel.handleSensitiveDataReset()
            discoverViewModel = DiscoverViewModel()
            discoverDetailRoute = nil
            discoverCollectionSelection = nil
            discoverCollectionDetailRoute = nil
            discoverCollectionViewModel = DiscoverCollectionViewModel()
            searchDetailSelection = nil
            searchDetailInitialAction = .none
            openTitles.forget()
            deviceCatalogPlaybackReturn = nil
            searchViewModel.cancelInFlightWork()
            searchViewModel = SearchViewModel()
            downloadsBrowseWorkspace.reset()
            runtimeDiagnosticsEnabled = false
            selectedEnvironmentAsset = nil
            activeEnvironment = nil
            #if os(visionOS)
            // The environment_assets table is wiped by database.resetAllData();
            // drop any decoded panoramas keyed to the now-deleted assets.
            reset.panoramas.removeAll()
            #endif
            // Decoded artwork thumbnails are keyed by provider URL and can derive
            // from the just-wiped library; a privacy reset must not keep them.
            await reset.artwork.removeAll()
            await reset.savedArtwork.retireObsoleteRequests()
            isImmersiveSpaceOpen = false
            isImmersiveTransitionInFlight = false
            shouldRestoreImmersiveAfterSuspension = false
            clearMainWindowSuppressionForPlayer()
            environmentBootstrapWarning = nil
            indexerReloadWarning = nil

            // Drop cached service actors that can hold stale configuration/state after reset.
            _settingsManager = nil
            _debridManager = nil
            _indexerManager = nil
            _yawfStreamClient = nil
            _downloadManager = nil
            _environmentCatalogManager = nil
            _scrobbleCoordinator = nil
            _traktSyncOrchestrator = nil
            _aiAssistantManager = nil
            _localCatalogStore = nil
            _localDownloadService = nil
            _localInferenceEngine = nil
            _libraryCSVImportService = nil
            _networkMonitor = nil
            _secretStore = nil

            if rotatesSecretNamespace {
                do {
                    try await activeSecretStore.deleteAllSecrets()
                    if let previousNamespace = namespaceRotation?.previous {
                        pendingSecretNamespaces.removeAll { $0 == previousNamespace }
                        Self.setPendingSecretCleanupNamespaces(pendingSecretNamespaces, defaults: defaults)
                    }
                } catch {
                    let message = AppStateErrorPresentationPolicy.displayMessage(for: error)
                    Self.logger.error("Secret cleanup after namespace rotation failed: \(message, privacy: .private)")
                }
            }

            let remainingArtifactPaths = Self.pendingArtifactCleanupPaths(defaults: defaults)
            let remainingSecretNamespaces = Self.pendingSecretCleanupNamespaces(defaults: defaults)
            let hasDeferredCleanup = !remainingArtifactPaths.isEmpty || !remainingSecretNamespaces.isEmpty
            resetCleanupWarning = hasDeferredCleanup ? Self.deferredResetCleanupMessage : nil
            if !artifactCommitFailures.isEmpty {
                Self.logger.error("Reset committed, but one or more staged artifacts require deferred cleanup.")
            }

            // Re-arm monitoring on the fresh engine without depending on a
            // Main window remount to bootstrap the new data generation.
            if LocalCoreMLReleasePolicy.isAvailable {
                await localCatalogStore.seedCatalog()
                await localInferenceEngine.startMonitoring()
            }

            await reset.disk.finishDataReset(artworkReset)
            await dataMutationGate.finishReset()
            isResettingAllData = false
            _ = traktSessionLifecycleGate.openAdmission()
            // Removing the saved preference does not update the live network
            // gate. Publish only after commit, before Home observes the reset.
            networkModeChoices += 1
            reset.network.mode = .standard
            networkModeNotice = nil
            reset.notifications.post(name: .networkModeDidChange, object: nil)
            reset.notifications.post(name: .settingsDidChange, object: nil)
            reset.notifications.post(name: .appDidResetAllData, object: nil)
        } catch {
            var errorToThrow = error
            if var transaction = artifactTransaction {
                do {
                    try transaction.rollback()
                } catch {
                    errorToThrow = error
                }
                artifactTransaction = transaction
            }
            if let namespaceRotation {
                defaults.set(namespaceRotation.previous, forKey: Self.secretStoreNamespaceKey)
                Self.setPendingSecretCleanupNamespaces(
                    pendingSecretNamespacesBeforeReset,
                    defaults: defaults
                )
                _secretStore = nil
            }
            // The generation still advances on failure so work launched before
            // reset cannot commit afterward. Recreate every service that captured
            // the old generation; otherwise ordinary settings/import work would
            // remain permanently stale until the next app launch.
            _settingsManager = nil
            _debridManager = nil
            _indexerManager = nil
            _yawfStreamClient = nil
            _downloadManager = nil
            _environmentCatalogManager = nil
            _scrobbleCoordinator = nil
            _traktSyncOrchestrator = nil
            _aiAssistantManager = nil
            _localCatalogStore = nil
            _localDownloadService = nil
            _localInferenceEngine = nil
            _libraryCSVImportService = nil
            await reset.disk.finishDataReset(artworkReset)
            await dataMutationGate.finishReset()
            _ = try? await localCatalogStore.reconcileInterruptedDownloads()
            // Mirror the success path: a failed reset also needs monitoring
            // on the recreated engine before any future window remount.
            if LocalCoreMLReleasePolicy.isAvailable {
                await localInferenceEngine.startMonitoring()
            }
            isResettingAllData = false
            _ = traktSessionLifecycleGate.openAdmission()
            throw errorToThrow
        }
    }

    func reloadIndexers() async {
        do {
            if let initializeIndexers = testHooks.initializeIndexers {
                try await initializeIndexers()
            } else {
                try await indexerManager.initialize()
            }
            indexerReloadWarning = nil
            NotificationCenter.default.post(name: .indexersDidChange, object: nil)
        } catch {
            let message = AppStateErrorPresentationPolicy.displayMessage(for: error)
            indexerReloadWarning = message
            Self.logger.error("Indexer reload error: \(message, privacy: .private)")
        }
    }

    // MARK: - Player Lifecycle

    func terminateActivePlayerSession() {
        episodeGuidePlaybackReturn = nil
        releasePlayerResources(clearSession: true)
    }

    func confirmEmbeddedPlayback(
        _ stream: StreamInfo, ownsLaunch: () -> Bool = { true }
    ) async -> EmbeddedPlaybackAdmission {
        let generation = dataMutationGeneration
        func isCurrent() -> Bool {
            !Task.isCancelled && !isResettingAllData && generation == dataMutationGeneration && ownsLaunch()
        }
        #if os(visionOS)
        return await EmbeddedPlaybackAdmission.confirm(stream: stream, ownsLaunch: isCurrent) {
            PlayerPlaybackMode.resolved(try await self.settingsManager.getString(key: SettingsKeys.playerPlaybackMode))
        }
        #else
        return isCurrent() ? .allowed : .superseded
        #endif
    }

    func beginEmbeddedPlayerSession(_ request: PlayerSessionRequest,
                                    restoringDeviceCatalog bookmark: DeviceCatalogPlaybackBookmark? = nil) {
        isNativePlayerExpanded = false
        episodeSourceSelection = nil
        episodeGuidePlaybackReturn = nil
        deviceCatalogPlaybackReturn = bookmark.map { .init(bookmark: $0, sessionID: request.id) }
        #if os(visionOS)
        // Reclaim decoded HDRI panoramas (up to ~144 MiB per pair) before a new
        // stream spins up its decode pipeline. Purging here — rather than on
        // immersive-space disappearance — keeps the cache warm for same-session
        // environment toggling (its whole point) while still guaranteeing the
        // player never starts with stale panorama pairs narrowing its budget.
        HDRIDecodedImageCache.shared.removeAll()
        #endif
        activeAVPlayer = nil
        #if os(visionOS)
        activeNativeCaptionPresentation = nil
        #endif
        activeVideoRenderer = nil
        isImmersiveTransitionInFlight = false
        shouldRestoreImmersiveAfterSuspension = false
        clearMainWindowSuppressionForPlayer()
        activePlayerSession = request
        if let source = resumedSource, source.request.id == request.id { source.attach(to: self) }
        resumedSource = nil
    }

    func rememberEpisodeGuidePlaybackOrigin(_ origin: DetailBrowserOrigin, sessionID: UUID, mountID: UUID) {
        guard !isResettingAllData, activePlayerSession?.id == sessionID,
              activePlayerSession?.episodeId != nil,
              relatedTitleNavigation.isLeaf(in: origin.context, origin.entryID) else { return }
        episodeGuidePlaybackReturn = .init(sessionID: sessionID, origin: origin, departingMountID: mountID)
    }

    func episodeGuideReturnID(for origin: DetailBrowserOrigin, mountID: UUID) -> UUID? {
        guard !isResettingAllData, activePlayerSession == nil, !isPlayerSessionClosing(nil),
              let pending = episodeGuidePlaybackReturn, pending.isReady,
              pending.origin == origin, pending.departingMountID != mountID,
              relatedTitleNavigation.isLeaf(in: origin.context, origin.entryID) else { return nil }
        return pending.sessionID
    }

    func consumeEpisodeGuideReturn(_ id: UUID, for origin: DetailBrowserOrigin, mountID: UUID) -> Bool {
        guard episodeGuideReturnID(for: origin, mountID: mountID) == id else { return false }
        episodeGuidePlaybackReturn = nil
        return true
    }

    func claimRetainedBrowserOrigin(windowID: UUID, sessionID: UUID,
                                    reactivate: (@MainActor () -> Void)? = nil) -> Bool {
        guard !isResettingAllData, activePlayerSession?.id == sessionID, !isPlayerSessionClosing(sessionID),
              !isMainWindowSuppressedForPlayer, retainedBrowserOrigin == nil,
              visibleMainWindowIDs == [windowID] else { return false }
        retainedBrowserOrigin = (sessionID, windowID)
        retainedBrowserReactivation = reactivate
        beginMainWindowSuppressionForPlayer(sessionID: sessionID)
        return true
    }

    func retainsBrowserOrigin(for sessionID: UUID?) -> Bool {
        guard let sessionID else { return false }
        return retainedBrowserOrigin?.sessionID == sessionID && mainWindowSuppressedPlayerSessionID == sessionID
    }

    func browserReactivation(for sessionID: UUID?) -> (@MainActor () -> Void)? {
        retainsBrowserOrigin(for: sessionID) ? retainedBrowserReactivation : nil
    }

    @discardableResult
    func releaseRetainedBrowserOrigin(for sessionID: UUID?) -> Bool {
        guard retainsBrowserOrigin(for: sessionID) else { return false }
        if episodeGuidePlaybackReturn?.sessionID == sessionID { episodeGuidePlaybackReturn = nil }
        clearMainWindowSuppressionForPlayer(sessionID: sessionID)
        return true
    }

    func beginMainWindowSuppressionForPlayer(sessionID: UUID) {
        if mainWindowSuppressedPlayerSessionID != sessionID {
            didMainWindowDisappearForPlayer = false
            didMainWindowReappearForPlayer = false
        }
        mainWindowSuppressedPlayerSessionID = sessionID
        isMainWindowSuppressedForPlayer = true
    }

    func beginClosingPlayerSession(_ sessionID: UUID?) {
        if let sessionID { closingPlayerSessionIDs.insert(sessionID) }
    }

    func retainRenewedYAWFHistoryStream(_ renewed: StreamInfo, replacing stale: StreamInfo,
                                       sessionID: UUID, episodeID: String?) -> Bool {
        guard !isResettingAllData, !isPlayerSessionClosing(sessionID), let active = activePlayerSession,
              active.id == sessionID,
              let updated = active.adoptingRenewedHistoryStream(renewed, replacing: stale, episodeID: episodeID) else {
            return false
        }
        // It is the same playing session and episode; don't remount the player.
        activePlayerSession = updated
        return true
    }

    func saveClosingYAWFHistoryProgress(sessionID: UUID, sample: YAWFHistoryProgressSample) {
        guard !isResettingAllData, let active = activePlayerSession,
              active.id == sessionID, active.playbackScope == .serverHistory else { return }
        let checkpoint = active.serverProgressCheckpoint
        let firstPlay = active.serverFirstPlay(for: active.stream, episodeID: active.episodeId)
        guard checkpoint != nil || firstPlay != nil else { return }
        let owner = YAWFProgressOwner(sessionID: sessionID, episodeID: active.episodeId)
        guard yawfHistoryProgressTasks[owner] == nil else { return }
        let generation = dataMutationGeneration
        let feedbackOwner = UUID()
        yawfHistoryFeedbackOwner = feedbackOwner
        yawfHistoryProgressFeedback = .saving
        let predecessor = yawfHistoryProgressTails[sessionID]?.task
        // Preserve episode order in the server's recent history without
        // making the player or browser wait for the outgoing write.
        let task = Task { @MainActor [weak self] in
            await predecessor?.value
            guard let self else { return }
            defer {
                if self.dataMutationGeneration == generation {
                    self.yawfHistoryProgressTasks[owner] = nil
                    if self.yawfHistoryProgressTails[sessionID]?.id == feedbackOwner {
                        self.yawfHistoryProgressTails[sessionID] = nil
                    }
                }
            }
            guard !Task.isCancelled, self.dataMutationGeneration == generation else { return }
            let feedback: YAWFHistoryProgressFeedback
            do {
                if let checkpoint {
                    feedback = try await self.yawfStreamClient.saveHistoryProgress(sample, checkpoint: checkpoint)
                } else if let firstPlay {
                    feedback = try await self.yawfStreamClient.saveFirstHistoryProgress(sample, episode: firstPlay)
                } else { return }
            } catch {
                feedback = .unconfirmed
            }
            guard !Task.isCancelled, self.dataMutationGeneration == generation,
                  self.yawfHistoryFeedbackOwner == feedbackOwner,
                  self.yawfHistoryProgressFeedback != nil else { return }
            self.yawfHistoryProgressFeedback = feedback
        }
        yawfHistoryProgressTasks[owner] = task
        yawfHistoryProgressTails[sessionID] = (feedbackOwner, task)
    }

    func retainYAWFHistoryAdvance(_ advance: YAWFHistoryEpisodeAdvance, sessionID: UUID,
                                  outgoingProgress: YAWFHistoryProgressSample?) -> Bool {
        guard !isResettingAllData, !isSwitchingYAWFViewingProfile, !isPlayerSessionClosing(sessionID),
              let active = activePlayerSession, active.id == sessionID,
              let replacement = advance.replacing(active) else { return false }
        // Capture the outgoing revision before changing ownership. Neither
        // a late save nor a startup retry may transfer it to the next episode.
        if let outgoingProgress { saveClosingYAWFHistoryProgress(sessionID: sessionID, sample: outgoingProgress) }
        activePlayerSession = replacement
        playerSessionContentRevision &+= 1
        return true
    }

    /// Prepare only the local shelf, in parallel with player teardown. The
    /// browser can still open if the checkpoint or database read is slow.
    @discardableResult
    func preloadDiscoverHistoryForPlayerReturn(
        sessionID: UUID?, after checkpoint: Task<Void, Never>?
    ) -> Task<Void, Never>? {
        guard let sessionID, shouldPreloadDiscoverHistory(for: sessionID) else { return nil }
        let generation = stateGeneration
        return Task { [weak self] in
            await checkpoint?.value
            guard let self, !Task.isCancelled else { return }
            let stillOwnsHiddenBrowser: @MainActor () -> Bool = {
                self.stateGeneration == generation && self.shouldPreloadDiscoverHistory(for: sessionID)
            }
            guard stillOwnsHiddenBrowser() else { return }
            let discover = self.discoverViewModel
            await discover.preloadContinueWatchingForBrowserReturn(canPublish: stillOwnsHiddenBrowser)
            #if DEBUG && targetEnvironment(simulator)
            if FunctionalSimulatorQA.verifiesDiscoverReturn {
                PlaybackTrace.emit("QA Discover preloaded history count=\(discover.continueWatching.count) beforeBrowser=\(stillOwnsHiddenBrowser())")
            }
            #endif
        }
    }

    private func shouldPreloadDiscoverHistory(for sessionID: UUID) -> Bool {
        !isResettingAllData && selectedTab == .discover && discoverViewModel.hasCompletedInitialLoad
            && isMainWindowSuppressedForPlayer && !didMainWindowReappearForPlayer
            && mainWindowSuppressedPlayerSessionID == sessionID && isPlayerSessionClosing(sessionID)
    }

    func finishClosingPlayerSession(_ sessionID: UUID?) {
        guard let sessionID else { return }
        let wasClosing = closingPlayerSessionIDs.remove(sessionID) != nil
        releasePlayerResources(clearSession: true, sessionID: sessionID)
        if wasClosing, activePlayerSession == nil, !isResettingAllData,
           episodeGuidePlaybackReturn?.sessionID == sessionID {
            episodeGuidePlaybackReturn?.isReady = true
        }
    }

    func releaseClosingPlayerSessionIdentity(_ sessionID: UUID?) {
        guard let sessionID, closingPlayerSessionIDs.contains(sessionID),
              activePlayerSession?.id == sessionID else { return }
        activePlayerSession = nil
    }

    func isPlayerSessionClosing(_ sessionID: UUID?) -> Bool {
        if let sessionID { return closingPlayerSessionIDs.contains(sessionID) }
        return !closingPlayerSessionIDs.isEmpty && activePlayerSession == nil
    }

    func markMainWindowDidDisappearForPlayer(windowID: UUID? = nil) {
        if let windowID { visibleMainWindowIDs.remove(windowID) }
        guard isMainWindowSuppressedForPlayer else { return }
        didMainWindowDisappearForPlayer = true
        didMainWindowReappearForPlayer = false
    }

    func markMainWindowDidReappearForPlayer(windowID: UUID? = nil) {
        if let windowID { visibleMainWindowIDs.insert(windowID) }
        guard isMainWindowSuppressedForPlayer else { return }
        // The system can reactivate the original pushed-from browser while
        // the player's close task is finishing. This isn't a new Main window.
        if let windowID, retainedBrowserOrigin?.windowID == windowID { return }
        // Active suppression means the main window was already hidden behind the
        // dedicated player. If the main window becomes visible again before we
        // ever observed an explicit `onDisappear` (e.g. it is reconstructed fresh
        // while suppression is still in flight), treat suppression itself as the
        // disappearance so the reappearance still terminates the orphaned player.
        if !didMainWindowDisappearForPlayer {
            didMainWindowDisappearForPlayer = true
        }
        didMainWindowReappearForPlayer = true
    }

    func shouldTerminatePlayerForMainWindowActivation() -> Bool {
        isMainWindowSuppressedForPlayer
            && didMainWindowDisappearForPlayer
            && didMainWindowReappearForPlayer
    }

    func clearMainWindowSuppressionForPlayer(sessionID: UUID? = nil) {
        if let sessionID,
           let suppressedSessionID = mainWindowSuppressedPlayerSessionID,
           suppressedSessionID != sessionID {
            return
        }
        isMainWindowSuppressedForPlayer = false
        mainWindowSuppressedPlayerSessionID = nil
        didMainWindowDisappearForPlayer = false
        didMainWindowReappearForPlayer = false
        retainedBrowserOrigin = nil
        retainedBrowserReactivation = nil
    }

    func releasePlayerResources(clearSession: Bool = true, sessionID: UUID? = nil) {
        let currentSessionID = activePlayerSession?.id
        let targetSessionID = sessionID ?? currentSessionID
        let shouldClearSessionState = sessionID == nil || currentSessionID == nil || currentSessionID == targetSessionID

        if shouldClearSessionState {
            activeAVPlayer = nil
            #if os(visionOS)
            activeNativeCaptionPresentation = nil
            #endif
            activeVideoRenderer = nil
        }

        if clearSession,
           shouldClearSessionState {
            isNativePlayerExpanded = false
            spatialAudioManager.exitImmersiveMode()
            // Do NOT clear the immersive-transition flag while an immersive scene
            // is still open: a dismiss task is likely suspended inside
            // dismissImmersiveSpace(), and dropping the flag here re-opens the
            // door for a second overlapping dismiss transaction that races the
            // scene manager (silent scene termination). The in-flight dismiss
            // clears the flag itself via immersiveSpaceDidDisappear(). When no
            // immersive scene is open, the flag is already false, so this guard
            // is a no-op on the ordinary teardown path.
            if !isImmersiveSpaceOpen {
                isImmersiveTransitionInFlight = false
            }
            shouldRestoreImmersiveAfterSuspension = false
            pendingImmersiveDismissReason = .userInitiated
            if sessionID == nil {
                clearMainWindowSuppressionForPlayer()
            }
        }

        guard clearSession else { return }

        if let targetSessionID {
            fullscreenBySessionID.removeValue(forKey: targetSessionID)
        }
        if shouldClearSessionState {
            // Keep the opaque scene identity alive until native teardown ends.
            // Clearing it earlier mounts stale-session recovery, which can open
            // the browser while AVKit's windows are still closing.
            if let targetSessionID, closingPlayerSessionIDs.contains(targetSessionID) { return }
            activePlayerSession = nil
        }
    }

    /// Resume an already-downloaded copy first, then try the saved ready
    /// transfer. Neither branch is permitted to start a download.
    func resolveContinueWatchingSession(
        history: WatchHistory,
        preview: MediaPreview,
        requiresCurrentCheckpoint: Bool = false,
        requiresLatestSeriesCheckpoint: Bool = false,
        historyCommitFence: ResumeHistoryCommitFence? = nil,
        startsOver: Bool = false
    ) async throws -> PlayerSessionRequest? {
        let generation = dataMutationGeneration
        @MainActor func ownsResume() -> Bool {
            !Task.isCancelled && !isResettingAllData && dataMutationGeneration == generation
        }
        guard ownsResume() else { return nil }
        guard (preview.type == .movie) == (history.episodeId == nil),
              !requiresLatestSeriesCheckpoint || preview.type == .series else {
            throw ContinueWatchingResumeError.checkpointChanged
        }
        async let resolvedIdentity = resolvePlayerSessionIdentity(
            mediaId: history.mediaId,
            preview: preview
        )
        async let resolvedEpisode = try? database.cachedEpisodesForWatchHistory([history],
            includeCoordinateIDs: history.downloadedCopyFingerprint != nil)[history.id]
        let (identity, cachedEpisode) = await (resolvedIdentity, resolvedEpisode)
        func readCheckpoint() async throws -> WatchHistory? {
            do {
                if requiresLatestSeriesCheckpoint {
                    // A title-level result represents the latest episode, not
                    // any still-valid checkpoint for the episode it displayed.
                    try await playbackCheckpointQueue.settleSubmittedSeriesWrites(mediaID: preview.id, in: database)
                    return try await database.fetchSearchSeriesPlaybackCheckpoint(mediaID: preview.id)
                }
                return try await PlaybackResumeCheckpointLookup.history(in: database,
                    mediaID: history.mediaId, episodeID: history.episodeId, catalogEpisode: cachedEpisode,
                    afterSubmittedWrites: playbackCheckpointQueue)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw ContinueWatchingResumeError.historyUnavailable
            }
        }
        let latest = try await readCheckpoint()
        guard ownsResume() else { return nil }
        guard let latest, let resume = WatchProgressResumePolicy.resumeTime(for: latest) else {
            throw ContinueWatchingResumeError.checkpointChanged
        }
        func matchesCheckpoint(_ candidate: WatchHistory, _ expected: WatchHistory) -> Bool {
            // Artwork and display-title refreshes do not change a playback choice.
            candidate.id == expected.id && candidate.mediaId == expected.mediaId && candidate.episodeId == expected.episodeId
                && candidate.recoveryContextJSON == expected.recoveryContextJSON
                && candidate.downloadedCopyFingerprint == expected.downloadedCopyFingerprint
                && candidate.episodeInterval == expected.episodeInterval
                && WatchProgressResumePolicy.resumeTime(for: candidate) == WatchProgressResumePolicy.resumeTime(for: expected)
        }
        if (requiresCurrentCheckpoint || requiresLatestSeriesCheckpoint || startsOver), !matchesCheckpoint(latest, history) {
            throw ContinueWatchingResumeError.checkpointChanged
        }
        if startsOver, WatchProgressResumePolicy.savedSource(for: latest) == nil {
            throw ContinueWatchingResumeError.savedSourceUnavailable
        }
        if MediaSource.owns(mediaID: latest.mediaId) {
            return try await resumeFromSources(latest, at: resume, ownsResume: ownsResume) {
                do {
                    guard let historyCommitFence else { return try await readCheckpoint().map { matchesCheckpoint($0, latest) } ?? false }
                    return try await historyCommitFence.readForCommit(readCheckpoint).map { matchesCheckpoint($0, latest) } ?? false
                } catch ResumeHistoryCommitFence.Failure.changing {
                    throw ContinueWatchingResumeError.checkpointUnconfirmed
                }
            }
        }
        let fingerprint = latest.downloadedCopyFingerprint
        let savedContext = fingerprint == nil ? latest.savedPlaybackContext(type: preview.type,
            mediaIDs: [history.mediaId, latest.mediaId, preview.id, identity.mediaId], cachedEpisode: cachedEpisode) : nil
        if fingerprint == nil, savedContext == nil,
           latest.savedReadyTransfer != nil || latest.savedDirectPlaybackContext != nil {
            throw ContinueWatchingResumeError.savedSourceUnavailable
        }
        let localRequest = try await resolveDownloadedPlayback(mediaID: history.mediaId, type: preview.type,
            episodeID: history.episodeId, catalogEpisode: cachedEpisode, savedContext: savedContext,
            savedCopyFingerprint: fingerprint, savedHistory: latest)
        guard ownsResume() else { return nil }
        let resolvedStream: StreamInfo?
        var savedSourceError: ContinueWatchingResumeError?
        if let localRequest {
            guard let pinned = localRequest.stream.pinningSavedResumeFile() else {
                throw ContinueWatchingResumeError.savedDownloadUnavailable
            }
            resolvedStream = pinned
        } else if let savedContext {
            let query = PlaybackSourceQuery(imdbID: identity.imdbId, type: preview.type,
                season: savedContext.seasonNumber, episode: savedContext.episodeNumber,
                title: preview.title, year: preview.year, catalogOriginalTitle: preview.catalogOriginalTitle)
            do {
                resolvedStream = try await AutomaticPlaybackSourceBudget.resolveLink(
                    until: ContinuousClock.now + AutomaticPlaybackSourceBudget.readyLink
                ) {
                    try await self.resolveSavedHistoryStream(from: savedContext, directQuery: query)
                }
            } catch PlayerEpisodeContinuationError.readyLinkTimedOut {
                savedSourceError = .readyLinkTimedOut
                resolvedStream = nil
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                savedSourceError = .savedSourceUnavailable
                resolvedStream = nil
            }
        } else {
            resolvedStream = nil
        }
        guard ownsResume() else { return nil }
        let cachedMedia = resolvedStream == nil ? nil : try? await database.fetchMediaItemResolvingAliases(id: identity.mediaId)
        var playableStream: StreamInfo?
        var admissionFailure: ContinueWatchingResumeError?
        if let resolvedStream, PlayerStreamURLPolicy.isLaunchable(resolvedStream) {
            switch await confirmEmbeddedPlayback(resolvedStream, ownsLaunch: ownsResume) {
            case .allowed:
                playableStream = resolvedStream
            case .unsupported(let mode):
                admissionFailure = .playbackModeUnavailable(mode)
            case .sourceChanged:
                admissionFailure = localRequest == nil ? .downloadLibraryUnavailable : .savedDownloadUnavailable
            case .settingsUnavailable:
                admissionFailure = .playbackSettingsUnavailable
            case .offline:
                admissionFailure = .offline
            case .superseded:
                return nil
            }
        }
        guard ownsResume() else { return nil }
        if localRequest != nil, let stream = playableStream {
            // Recheck the exact file after admission. This lookup can suspend,
            // so it must also finish before the final checkpoint read.
            if let beforeFinalResumeCopyRead { await beforeFinalResumeCopyRead() }
            guard ownsResume() else { return nil }
            let refreshed = try await resolveDownloadedPlayback(mediaID: history.mediaId, type: preview.type,
                episodeID: history.episodeId, catalogEpisode: cachedEpisode, savedContext: savedContext,
                savedCopyFingerprint: fingerprint, savedHistory: latest)
            guard ownsResume() else { return nil }
            if refreshed?.stream != stream || refreshed?.stream.localCheckpointFingerprint != stream.localCheckpointFingerprint
                || !stream.savedResumeFileIsUnchanged {
                playableStream = nil
            }
        }
        func readFinalCheckpoint() async throws -> WatchHistory? {
            let checkpoint = try await readCheckpoint()
            if let afterRead = testHooks.afterFinalResumeCheckpointRead { await afterRead() }
            return checkpoint
        }
        let confirmed: WatchHistory?
        do {
            if let historyCommitFence {
                confirmed = try await historyCommitFence.readForCommit(readFinalCheckpoint)
            } else {
                confirmed = try await readFinalCheckpoint()
            }
        } catch ResumeHistoryCommitFence.Failure.changing {
            throw ContinueWatchingResumeError.checkpointUnconfirmed
        }
        guard ownsResume() else { return nil }
        guard let confirmed, matchesCheckpoint(confirmed, latest) else {
            throw ContinueWatchingResumeError.checkpointChanged
        }
        if let savedSourceError { throw savedSourceError }
        if let admissionFailure { throw admissionFailure }
        guard let stream = playableStream else {
            if localRequest != nil || fingerprint != nil { throw ContinueWatchingResumeError.savedDownloadUnavailable }
            if latest.savedReadyTransfer != nil || latest.savedDirectPlaybackContext != nil {
                throw ContinueWatchingResumeError.savedSourceUnavailable
            }
            return nil
        }
        if stream.streamURL.isFileURL {
            // SQLite's bookmark and the managed file can change independently.
            // Same path and byte count aren't proof of the admitted file.
            let file = URL(fileURLWithPath: stream.streamURL.path)
            guard DownloadPlaybackPolicy.isAvailable(file, expectedBytes: stream.sizeBytes),
                  stream.savedResumeFileIsUnchanged else {
                throw ContinueWatchingResumeError.savedDownloadUnavailable
            }
        }
        let coordinate = cachedEpisode.flatMap {
            EpisodePlaybackCoordinate(season: $0.seasonNumber, episode: $0.episodeNumber)
        } ?? history.episodeId.flatMap(EpisodePlaybackCoordinate.init(episodeID:))
            ?? savedContext.flatMap { context in
                guard let season = context.seasonNumber, let episode = context.episodeNumber else { return nil }
                return EpisodePlaybackCoordinate(season: season, episode: episode)
            }
        var request = PlayerSessionRequest(
            stream: stream,
            availableStreams: [stream],
            mediaTitle: preview.title,
            mediaId: identity.mediaId,
            imdbId: identity.imdbId,
            tmdbId: identity.tmdbId,
            posterPath: preview.posterPath ?? localRequest?.posterPath,
            backdropPath: preview.backdropPath,
            episodeId: history.episodeId,
            episodeDisplayTitle: cachedEpisode?.displayTitle
                ?? localRequest?.episodeDisplayTitle
                ?? PlayerEpisodeDisplayPolicy.label(season: coordinate?.season, episode: coordinate?.episode),
            pendingNextEpisodeLookup: coordinate,
            mediaDetails: PlayerMediaDetails(media: cachedMedia, preview: preview),
            episodeDetails: cachedEpisode.map(PlayerEpisodeDetails.init) ?? history.episodeId.flatMap { episodeID in
                coordinate.map { PlayerEpisodeDetails(Episode(id: episodeID, mediaId: identity.mediaId,
                    seasonNumber: $0.season, episodeNumber: $0.episode)) }
            },
            resumeOnOpen: true
        )
        request.initialContinueWatchingResume = startsOver ? nil : resume
        request.initialContinueWatchingRestart = startsOver
        return request
    }

    /// The very film this history belongs to, from its saved location. Never another copy.
    private func resumeFromSources(_ history: WatchHistory, at resume: TimeInterval,
                                   ownsResume: @MainActor () -> Bool,
                                   isUnchanged: @MainActor () async throws -> Bool) async throws -> PlayerSessionRequest? {
        resumedSource = nil
        let browser = SourceBrowser(store: MediaSourceStore(database: database, secrets: secretStore,
            gate: dataMutationGate, generation: dataMutationGeneration))
        let playback: SourcePlayback
        do {
            guard let opened = try await browser.reopen(mediaID: history.mediaId) else {
                throw ContinueWatchingResumeError.source(nil)
            }
            playback = opened
        } catch let error as ContinueWatchingResumeError {
            throw error
        } catch {
            try Task.checkCancellation()
            throw ContinueWatchingResumeError.source(.from(error))
        }
        guard ownsResume() else { return nil }
        switch await confirmEmbeddedPlayback(playback.request.stream, ownsLaunch: ownsResume) {
        case .allowed: break
        case .unsupported(let mode): throw ContinueWatchingResumeError.playbackModeUnavailable(mode)
        case .sourceChanged: throw ContinueWatchingResumeError.source(.changed)
        case .settingsUnavailable: throw ContinueWatchingResumeError.playbackSettingsUnavailable
        case .offline: throw ContinueWatchingResumeError.offline
        case .superseded: return nil
        }
        guard try await isUnchanged() else { throw ContinueWatchingResumeError.checkpointChanged }
        guard ownsResume() else { return nil }
        var resumed = playback
        resumed.request.initialDownloadedStart = .resume(resume)
        resumedSource = resumed
        return resumed.request
    }

    var managedDownloadsDirectory: URL {
        // Don't instantiate the manager here; init may resume queued network transfers.
        _downloadManager?.downloadsDirectory ?? DownloadPlaybackPolicy.downloadsDirectory()
    }

    func resolveDownloadedPlayback(mediaID: String, type: MediaType, episodeID: String?,
                                   catalogEpisode: Episode?, savedContext: StreamRecoveryContext?,
                                   savedCopyFingerprint: String? = nil,
                                   savedHistory: WatchHistory? = nil) async throws -> PlayerSessionRequest? {
        // A unique download for the episode does not prove that it is the
        // same cut as a saved direct link.
        guard savedContext?.directResumeDigest == nil else { return nil }
        let copy: DownloadTask?
        let shared: (copy: DownloadTask, coordinate: EpisodePlaybackCoordinate)?
        do {
            copy = try await database.localDownloadForResume(mediaID: mediaID, mediaType: type,
                episodeID: episodeID, cachedEpisode: catalogEpisode, directory: managedDownloadsDirectory,
                savedFileName: savedContext?.resolvedFileName, savedFileSize: savedContext?.resolvedFileSizeBytes,
                savedCopyFingerprint: savedCopyFingerprint,
                savedReleaseHash: savedContext.flatMap { DebridHashValidator.normalizedInfoHash($0.infoHash) })
            if copy == nil, type == .series, let episodeID,
               let bookmark = DownloadPlaybackPolicy.CombinedEpisodeResume(savedHistory, fingerprint: savedCopyFingerprint) {
                shared = try await database.combinedDownloadForResume(mediaID: mediaID, episodeID: episodeID,
                    catalogEpisode: catalogEpisode, directory: managedDownloadsDirectory, bookmark: bookmark)
            } else {
                shared = nil
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            // An unread download library is not evidence that no copy exists.
            throw ContinueWatchingResumeError.downloadLibraryUnavailable
        }
        try Task.checkCancellation()
        guard let copy = copy ?? shared?.copy, var request = DownloadPlaybackPolicy.sessionRequest(for: copy),
              PlayerStreamURLPolicy.isLaunchable(request.stream) else { return nil }
        if let (_, coordinate) = shared, let episodeID {
            // Keep the original managed-file identity, but never present the
            // episode that originally created its single download row.
            let verifiedDetails = catalogEpisode.flatMap { episode in
                episode.id == episodeID && episode.seasonNumber == coordinate.season
                    && episode.episodeNumber == coordinate.episode ? episode : nil
            }
            var target = verifiedDetails ?? Episode(id: episodeID, mediaId: mediaID,
                seasonNumber: coordinate.season, episodeNumber: coordinate.episode)
            target.id = episodeID
            request.episodeId = episodeID
            request.episodeDisplayTitle = target.displayTitle
            request.episodeDetails = PlayerEpisodeDetails(target)
            request.pendingNextEpisodeLookup = coordinate
        }
        return request
    }

    func resolveSavedHistoryStream(from context: StreamRecoveryContext, directQuery: PlaybackSourceQuery) async throws -> StreamInfo {
        // The caller already tried the managed file. Both remaining paths need an internet provider.
        guard networkMode != .offline else { throw NetworkModeBlockedError() }
        if context.directResumeDigest != nil {
            let indexers = indexerManager
            return try await PlayerDirectSourceResume.resolve(context, query: directQuery) { query, batches in
                try await indexers.searchSources(query, onBatch: batches)
            }
        }
        #if DEBUG && targetEnvironment(simulator)
        if FunctionalSimulatorQA.rejectsSavedSource(for: context) {
            PlaybackTrace.emit("QA saved source provider refusal")
            throw DebridReadyTransferReference.unavailable
        }
        if let fixture = FunctionalSimulatorQA.libraryHistoryStream(for: context) { return fixture }
        #endif
        return try await debridManager.resumeExistingStream(from: context)
    }

    private struct PlayerSessionIdentity: Sendable, Equatable {
        var mediaId: String
        var imdbId: String?
        var tmdbId: Int?
    }

    private func resolvePlayerSessionIdentity(
        mediaId: String,
        preview: MediaPreview
    ) async -> PlayerSessionIdentity {
        let fallback = PlayerSessionIdentity(
            mediaId: Self.playerSessionMediaID(
                mediaId: mediaId,
                mediaType: preview.type,
                previewId: preview.id,
                tmdbId: preview.tmdbId
            ),
            imdbId: Self.playerSessionIMDbID(mediaId: mediaId, previewId: preview.id),
            tmdbId: preview.tmdbId
        )
        let lookupIDs = Self.orderedNonEmptyIDs([mediaId, preview.id])
        guard !lookupIDs.isEmpty,
              let resolved = try? await database.fetchMediaItemsResolvingAliases(ids: lookupIDs) else {
            return fallback
        }

        for lookupID in lookupIDs {
            guard let item = resolved[lookupID] else { continue }
            return PlayerSessionIdentity(
                mediaId: Self.playerSessionMediaID(
                    mediaId: item.id,
                    mediaType: item.type,
                    previewId: preview.id,
                    tmdbId: item.tmdbId ?? preview.tmdbId
                ),
                imdbId: Self.playerSessionIMDbID(mediaId: item.id, previewId: preview.id)
                    ?? fallback.imdbId,
                tmdbId: item.tmdbId ?? preview.tmdbId
            )
        }
        return fallback
    }

    private static func orderedNonEmptyIDs(_ ids: [String?]) -> [String] {
        var seen = Set<String>()
        var ordered: [String] = []
        for id in ids {
            let trimmed = id?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
            ordered.append(trimmed)
        }
        return ordered
    }

    static func metadataEpisodeLookupID(
        mediaId: String,
        previewId: String?,
        mediaTitle: String? = nil,
        mediaYear: Int? = nil,
        tmdbId: Int?,
        allowsTMDbIdentifier: Bool = true
    ) -> String? {
        if let imdbID = IMDbIdentifierPolicy.appScopedID(in: mediaId)
            ?? IMDbIdentifierPolicy.appScopedID(in: previewId) {
            return imdbID
        }
        if allowsTMDbIdentifier, let tmdbId {
            return "tmdb-\(tmdbId)"
        }
        if let title = mediaTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !title.isEmpty {
            return metadataTitleLookupID(title: title, year: mediaYear)
        }
        if !allowsTMDbIdentifier,
           let providerCompatibleID = orderedNonEmptyIDs([mediaId, previewId]).first(where: {
               MetadataProviderIdentifierPolicy.tmdbID(from: $0) == nil
           }) {
            return providerCompatibleID
        }
        if !allowsTMDbIdentifier,
           MetadataProviderIdentifierPolicy.tmdbID(from: mediaId) != nil {
            return nil
        }
        return mediaId
    }

    private static func metadataTitleLookupID(title: String, year: Int?) -> String {
        OMDbTitleLookupPolicy.lookupID(title: title, year: year)
    }

    private static func playerSessionIMDbID(mediaId: String, previewId: String?) -> String? {
        IMDbIdentifierPolicy.appScopedID(in: mediaId) ?? IMDbIdentifierPolicy.appScopedID(in: previewId)
    }

    private static func playerSessionMediaID(
        mediaId: String,
        mediaType: MediaType,
        previewId: String?,
        tmdbId: Int?
    ) -> String {
        if let imdbID = playerSessionIMDbID(mediaId: mediaId, previewId: previewId) {
            return "\(mediaType.rawValue)-omdb-\(imdbID)"
        }
        if let tmdbID = MetadataProviderIdentifierPolicy.tmdbID(from: mediaId)
            ?? previewId.flatMap(MetadataProviderIdentifierPolicy.tmdbID(from:))
            ?? tmdbId {
            return "\(mediaType.rawValue)-tmdb-\(tmdbID)"
        }
        return mediaId
    }
}

// MARK: - Navigation

enum SidebarTab: String, CaseIterable, Identifiable {
    case discover = "Discover"
    case search = "Explore"
    case library = "Library"
    case calendar = "Calendar"
    case downloads = "Downloads"
    case environments = "Environments"
    case settings = "Settings"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .discover: return "house"
        case .search: return "magnifyingglass"
        case .library: return "books.vertical"
        case .calendar: return "calendar"
        case .downloads: return "arrow.down.circle"
        case .environments: return "mountain.2"
        case .settings: return "gearshape"
        }
    }

    /// Tabs shown in the main section of the sidebar (excludes settings which is pinned to bottom).
    static var mainTabs: [SidebarTab] {
        [.discover, .search, .library, .calendar, .downloads, .environments]
    }
}

// MARK: - Environment Types

enum EnvironmentType: String, CaseIterable, Identifiable {
    case hdriSkybox = "HDRI Skybox"
    case customEnvironment = "Custom Environment"
    case cinemaEnvironment = "Cinema Environment"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .hdriSkybox: return "pano"
        case .customEnvironment: return "cube.transparent"
        case .cinemaEnvironment: return "theatermasks"
        }
    }

    var immersiveSpaceId: String {
        switch self {
        case .hdriSkybox: return "hdriSkybox"
        case .customEnvironment: return "customEnvironment"
        case .cinemaEnvironment: return "cinemaEnvironment"
        }
    }

    var description: String {
        switch self {
        case .hdriSkybox: return "360-degree HDRI panoramic skybox"
        case .customEnvironment: return "User-imported 3D environment model"
        case .cinemaEnvironment: return "Configurable cinema screen with persistent seating and lighting controls"
        }
    }
}

enum NavigationLayout: String, CaseIterable, Sendable {
    case bottomTabBar = "bottom"
    case leftSidebar = "sidebar"

    var displayName: String {
        switch self {
        case .bottomTabBar: return "Bottom Tab Bar"
        case .leftSidebar: return "Left Sidebar"
        }
    }
}

enum ImmersiveDismissReason: Sendable, Equatable {
    case userInitiated
    case switchingEnvironment
    case suspension
    case memoryPressure
    case playerClosed
}
