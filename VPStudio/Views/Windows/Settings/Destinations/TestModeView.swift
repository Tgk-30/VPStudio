import SwiftUI

// MARK: - Test Mode View

/// A visual QA launcher that displays every major VPStudio screen with
/// injected mock data, requiring no API keys or real credentials.
struct TestModeView: View {
    @Environment(AppState.self) private var appState
    @State private var selectedScreen: TestScreen?

    private let columns = [
        GridItem(.adaptive(minimum: 160, maximum: 200), spacing: VPSpace.normal)
    ]

    var body: some View {
        VPPageShell(title: "Test Mode", suppressesBackgroundMaterial: true) {
            VPCard {
                VStack(alignment: .leading, spacing: VPSpace.roomy) {
                    headerSection
                    screensGrid
                }
            }
        }
        .navigationTitle("")
        .sheet(item: $selectedScreen) { screen in
            TestScreenSheet(screen: screen)
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            HStack(spacing: VPSpace.tight) {
                Image(systemName: "flame.fill")
                    .foregroundStyle(.orange)
                Text("Visual QA")
                    .font(.headline)
                Spacer()
                Text("No API keys required")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, VPSpace.tight + 2)
                    .padding(.vertical, VPSpace.micro)
                    .background(.orange.opacity(0.15), in: VPPillShape())
            }

            Text("Tap any screen to launch a live test version with realistic mock data. Use this to verify UI/UX without credentials or network access.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Screens Grid

    private var screensGrid: some View {
        LazyVGrid(columns: columns, spacing: VPSpace.normal) {
            ForEach(TestScreen.allCases) { screen in
                TestScreenTile(screen: screen) {
                    selectedScreen = screen
                }
            }
        }
    }
}

// MARK: - Screen Tile

private struct TestScreenTile: View {
    let screen: TestScreen
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            VStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: VPRadius.chip, style: .continuous)
                        .fill(screen.color.opacity(0.15))
                        .frame(height: 80)

                    Image(systemName: screen.icon)
                        .font(.system(size: 28))
                        .foregroundStyle(screen.color)
                }

                VStack(spacing: 2) {
                    Text(screen.title)
                        .font(.caption)
                        .fontWeight(.semibold)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)

                    Text(screen.subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(VPSpace.snug)
            .frame(maxWidth: .infinity)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: VPRadius.chip))
            .overlay {
                RoundedRectangle(cornerRadius: VPRadius.chip)
                    .strokeBorder(.white.opacity(0.1), lineWidth: 0.5)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(screen.title), \(screen.subtitle)")
        .accessibilityHint("Opens the \(screen.title) preview screen.")
        #if os(visionOS)
        .hoverEffect(.lift)
        #endif
    }
}

// MARK: - Test Screen Definitions

enum TestScreen: String, CaseIterable, Identifiable, Sendable {
    case discover
    case search
    case searchResults
    case detailMovie
    case detailSeries
    case library
    case downloads
    case downloadsAttention
    case environmentsTab
    case environmentPicker
    case environmentSettings
    case player
    case settings
    case appearanceSettings
    case metadataSettings
    case setupPreferences

    var id: String { rawValue }

    var title: String {
        switch self {
        case .discover: return "Discover"
        case .search: return "Search"
        case .searchResults: return "Search + Results"
        case .detailMovie: return "Movie Detail"
        case .detailSeries: return "Series Detail"
        case .library: return "Library"
        case .downloads: return "Downloads"
        case .downloadsAttention: return "Downloads — Needs Attention"
        case .environmentsTab: return "Environments Tab"
        case .environmentPicker: return "Environment Picker"
        case .environmentSettings: return "Environment Settings"
        case .player: return "Player"
        case .settings: return "Settings"
        case .appearanceSettings: return "Appearance"
        case .metadataSettings: return "Metadata Settings"
        case .setupPreferences: return "Setup Preferences"
        }
    }

    var subtitle: String {
        switch self {
        case .discover: return "Hero + sections"
        case .search: return "Empty search"
        case .searchResults: return "Filters + results"
        case .detailMovie: return "Stream list"
        case .detailSeries: return "Episodes grid"
        case .library: return "Populated library"
        case .downloads: return "Active downloads"
        case .downloadsAttention: return "Failed + completed"
        case .environmentsTab: return "Cards + clear state"
        case .environmentPicker: return "Sheet + imports"
        case .environmentSettings: return "Presets + playback"
        case .player: return "Controls + overlays"
        case .settings: return "All categories"
        case .appearanceSettings: return "Presets, style and layout"
        case .metadataSettings: return "Provider plans"
        case .setupPreferences: return "Wizard source filters"
        }
    }

    var icon: String {
        switch self {
        case .discover: return "sparkles.tv"
        case .search: return "magnifyingglass"
        case .searchResults: return "line.3.horizontal.decrease.circle"
        case .detailMovie: return "film"
        case .detailSeries: return "film.stack"
        case .library: return "books.vertical"
        case .downloads: return "arrow.down.circle"
        case .downloadsAttention: return "exclamationmark.arrow.trianglehead.2.clockwise.rotate.90"
        case .environmentsTab: return "mountain.2"
        case .environmentPicker: return "rectangle.grid.2x2"
        case .environmentSettings: return "pano"
        case .player: return "play.circle"
        case .settings: return "gearshape"
        case .appearanceSettings: return "paintpalette"
        case .metadataSettings: return "film"
        case .setupPreferences: return "wand.and.stars"
        }
    }

    var color: Color {
        switch self {
        case .discover: return .purple
        case .search: return .blue
        case .searchResults: return .cyan
        case .detailMovie: return .orange
        case .detailSeries: return .pink
        case .library: return .green
        case .downloads: return .mint
        case .downloadsAttention: return .orange
        case .environmentsTab: return .teal
        case .environmentPicker: return .cyan
        case .environmentSettings: return .mint
        case .player: return .red
        case .settings: return .gray
        case .appearanceSettings: return .pink
        case .metadataSettings: return .green
        case .setupPreferences: return .indigo
        }
    }
}

enum TestScreenLaunchPolicy {
    static func screen(for rawValue: String?) -> TestScreen? {
        guard let normalizedValue = rawValue.map(normalized), !normalizedValue.isEmpty else {
            return nil
        }

        return TestScreen.allCases.first { screen in
            normalized(screen.rawValue) == normalizedValue
                || normalized(screen.title) == normalizedValue
        }
    }

    private static func normalized(_ value: String) -> String {
        value
            .lowercased()
            .filter { $0.isLetter || $0.isNumber }
    }
}

// MARK: - Test Screen Sheet

struct TestScreenSheet: View {
    let screen: TestScreen

    var body: some View {
        if screen.usesNativeNavigationContainer {
            screenContent
        } else {
            NavigationStack {
                screenContent
                    .navigationTitle(screen.title)
                    #if !os(macOS)
                    .navigationBarTitleDisplayMode(.inline)
                    #endif
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            VPDismissButton("Close").buttonStyle(VPBarButtonStyle(isText: true))
                        }
                    }
            }
        }
    }

    private var screenContent: some View {
        content(for: screen)
    }

    @ViewBuilder
    private func content(for screen: TestScreen) -> some View {
        switch screen {
        case .discover:
            SeededDiscoverPreview()
        case .search:
            SeededSearchPreview(showsResults: false)
        case .searchResults:
            SeededSearchPreview(showsResults: true)
        case .detailMovie:
            SeededDetailPreview(mediaType: .movie)
        case .detailSeries:
            SeededDetailPreview(mediaType: .series)
        case .library:
            SeededLibraryPreview()
        case .downloads:
            SeededDownloadsPreview()
        case .downloadsAttention:
            SeededDownloadsPreview(groups: DownloadsPreviewSeed.terminalGroups)
        case .environmentsTab:
            SeededEnvironmentsTabPreview()
        case .environmentPicker:
            SeededEnvironmentPickerPreview()
        case .environmentSettings:
            SeededEnvironmentSettingsPreview()
        case .player:
            SeededPlayerPreview()
        case .settings:
            #if DEBUG && targetEnvironment(simulator)
            if Bundle.main.bundleIdentifier?.hasPrefix("com.tgk30.VPStudio.QuietExploreQA.") == true,
               ProcessInfo.processInfo.environment["VPSTUDIO_QA_SERVER_ACCOUNTS"] == "1" {
                YAWFServerAccountsView()
            } else if FunctionalSimulatorQA.isEnabled,
               ProcessInfo.processInfo.environment["VPSTUDIO_QA_SERVER_OVERVIEW"] == "1" {
                YAWFServerOverviewView()
            } else {
                SeededSettingsPreview()
            }
            #else
            SeededSettingsPreview()
            #endif
        case .appearanceSettings:
            AppearanceSettingsView()
        case .metadataSettings:
            MetadataSettingsView(
                initialOMDbApiKey: "preview-omdb-key",
                initialTMDbApiKey: "preview-tmdb-token",
                initialOMDbPlan: .paid,
                initialTMDbPlan: .paid,
                initialIsSaved: true,
                disablesAutomaticTasks: true
            )
        case .setupPreferences:
            SetupWizardView(
                initialStep: 3,
                initialOMDbApiKey: "preview-omdb-key",
                initialSelectedQuality: .uhd4k,
                initialSelectedSubtitleLanguage: .english,
                initialSourceFilterPreset: .cinema,
                initialGuestModeEnabled: true
            )
        }
    }
}

private extension TestScreen {
    var usesNativeNavigationContainer: Bool {
        switch self {
        case .environmentPicker, .player:
            return true
        default:
            return false
        }
    }
}

private enum EnvironmentVisualQASeed {
    static let assets = [
        EnvironmentAsset(
            id: "qa-starlight-cinema",
            name: "Starlight Cinema",
            sourceType: .bundled,
            assetPath: "bundle://starlight-cinema.reality",
            licenseName: "Built-in",
            environmentTag: "cinema",
            isActive: true
        ),
        EnvironmentAsset(
            id: "qa-aurora-terrace",
            name: "Aurora Terrace",
            sourceType: .imported,
            assetPath: "/Users/Shared/VPStudio/AuroraTerrace.usdz",
            sourceAttributionURL: "https://example.com/aurora-terrace",
            environmentTag: "sci-fi"
        ),
    ]

    static var activeAsset: EnvironmentAsset? {
        assets.first { $0.isActive }
    }

    static var inactiveAssets: [EnvironmentAsset] {
        assets.map { asset in
            var inactiveAsset = asset
            inactiveAsset.isActive = false
            return inactiveAsset
        }
    }
}

// MARK: - Discover (real surface, seeded)

/// Renders the **production** `DiscoverView` populated with seeded metadata artwork so the actual
/// hero carousel, rows, and tiles can be visually QA'd without API keys. `AppState` is inherited
/// from the surrounding app environment.
private struct SeededDiscoverPreview: View {
    @State private var viewModel = DiscoverViewModel.seededPreview()

    var body: some View {
        DiscoverView(viewModel: viewModel)
    }
}

// MARK: - Detail (real surface, seeded)

/// Renders the **production** `DetailView` (→ `SeriesDetailLayout`) populated with seeded content so
/// the actual hero, metadata, genre chips, season picker, and stream sections can be visually QA'd
/// without API keys or network calls. `AppState` is inherited from the surrounding app environment;
/// `disablesAutomaticLoading` keeps the seeded view model from being overwritten by metadata refresh.
private struct SeededDetailPreview: View {
    @Environment(AppState.self) private var appState
    @Environment(\.openWindow) private var openWindow
    let mediaType: MediaType
    @State private var viewModel: DetailViewModel?
    @State private var didOpenQASamplePlayer = false
    @State private var appleEnvironmentClearTask: Task<Void, Never>?

    var body: some View {
        Group {
            if let viewModel {
                DetailView(
                    preview: DetailPreviewSeed.preview(for: mediaType),
                    initialViewModel: viewModel,
                    disablesAutomaticLoading: true
                )
            } else {
                Color.clear
            }
        }
        .task {
            if viewModel == nil {
                viewModel = DetailPreviewSeed.seededViewModel(appState: appState, type: mediaType)
            }
            if let viewModel {
                openQASamplePlayerIfRequested(viewModel)
            }
        }
    }

    @MainActor
    private func openQASamplePlayerIfRequested(_ viewModel: DetailViewModel) {
        guard QARuntimeOptions.autoPlaySample, !didOpenQASamplePlayer else { return }
        let preview = DetailPreviewSeed.preview(for: mediaType)
        if let episode = DetailQAActionsPolicy.episodeToSelect(
            previewType: preview.type,
            selectedEpisode: QARuntimeOptions.selectedEpisode,
            episodes: viewModel.episodes
        ) {
            viewModel.selectEpisode(episode)
        }
        guard let sampleStreams = DetailQASamplePolicy.makeSampleStreams(
            sampleURLs: QARuntimeOptions.sampleURLs,
            mediaTitle: viewModel.mediaItem?.title ?? preview.title,
            previewType: preview.type,
            selectedEpisode: viewModel.selectedEpisode,
            fileNameOverride: QARuntimeOptions.sampleFileName,
            videoProfileOverride: QARuntimeOptions.sampleVideoProfile
        ),
            let sampleStream = sampleStreams.first
        else { return }

        let request = viewModel.makePlayerSessionRequest(
            stream: sampleStream,
            preview: preview,
            availableStreams: sampleStreams
        )

        didOpenQASamplePlayer = true
        // Restoring the browser creates a fresh preview view. Do not mistake it
        // for another request to autoplay and immediately reopen the player.
        guard appState.claimQASamplePlayerLaunch() else { return }
        if QARuntimeOptions.playerAppleEnvironmentMode {
            appleEnvironmentClearTask?.cancel()
            appleEnvironmentClearTask = Task { @MainActor in
                await appState.clearEnvironmentSelection()
                appState.isImmersiveSpaceOpen = false
                appState.beginEmbeddedPlayerSession(request)
                openWindow(id: "player", value: request)
            }
            return
        }

        appState.beginEmbeddedPlayerSession(request)
        openWindow(id: "player", value: request)
    }
}

// MARK: - Search (real surface, seeded)

/// Renders the **production** `SearchView` seeded for visual QA. `showsResults == false` shows the
/// idle Explore grid (genres + recent searches); `true` shows a populated results grid with an
/// active query and media-type filter. `disablesAutomaticTasks` keeps the seeded view model from
/// being cleared by the metadata configuration pass that runs without an API key.
private struct SeededSearchPreview: View {
    let showsResults: Bool
    @State private var viewModel: SearchViewModel?

    var body: some View {
        Group {
            if let viewModel {
                SearchView(
                    initialViewModel: viewModel,
                    initialSearchDraft: showsResults ? SearchPreviewSeed.resultsQuery : "",
                    disablesAutomaticTasks: true
                )
            } else {
                Color.clear
            }
        }
        .task {
            if viewModel == nil {
                viewModel = SearchViewModel.seededPreview(showsResults: showsResults)
            }
        }
    }
}

// MARK: - Library (real surface, seeded)

/// Renders the **production** `LibraryView` seeded with a populated watchlist so the real grid,
/// folder chips, and `MediaCardView` tiles can be visually QA'd without credentials or database
/// access. `disablesAutomaticTasks` skips the reload that would otherwise replace seeded content.
private struct SeededLibraryPreview: View {
    var body: some View {
        LibraryView(
            initialSelectedList: LibraryPreviewSeed.listType,
            initialEntries: LibraryPreviewSeed.entries,
            initialFolders: LibraryPreviewSeed.folders,
            initialMediaItems: LibraryPreviewSeed.mediaItems,
            initialIsLoadingSelection: false,
            disablesAutomaticTasks: true
        )
    }
}

// MARK: - Downloads (real surface, seeded)

/// Renders the **production** `DownloadsView` with a seeded view model so the real group cards,
/// progress bars, recovery states, and status chips can be visually QA'd.
/// `disablesAutomaticTasks` skips the manager refresh that would clear the seeded groups.
private struct SeededDownloadsPreview: View {
    @Environment(AppState.self) private var appState
    @State private var viewModel: DownloadsViewModel?
    let groups: [DownloadMediaGroup]

    init(groups: [DownloadMediaGroup] = DownloadsPreviewSeed.groups) {
        self.groups = groups
    }

    var body: some View {
        Group {
            if let viewModel {
                DownloadsView(
                    viewModel: viewModel,
                    storageSnapshot: DownloadsStorageSnapshot(
                        totalBytes: Int64(256) * 1_024 * 1_024 * 1_024,
                        availableBytes: Int64(192) * 1_024 * 1_024 * 1_024
                    ),
                    disablesAutomaticTasks: true
                )
            } else {
                Color.clear
            }
        }
        .task {
            if viewModel == nil {
                let model = DownloadsViewModel(appState: appState)
                model.groups = groups
                model.tasks = groups.flatMap(\.tasks)
                model.isLoading = false
                viewModel = model
            }
        }
    }
}

// MARK: - Environments (real surfaces, seeded)

/// Renders the production Environments tab with a small deterministic asset list so the
/// Apple Environment clear state and environment cards can be visually QA'd without imports.
private struct SeededEnvironmentsTabPreview: View {
    var body: some View {
        #if os(visionOS)
        EnvironmentsTabView(
            initialEnvironments: EnvironmentVisualQASeed.assets,
            initialIsLoading: false,
            disablesAutomaticTasks: true
        )
        #else
        EnvironmentsTabView()
        #endif
    }
}

/// Renders the production environment picker sheet with seeded imported/bundled cards.
private struct SeededEnvironmentPickerPreview: View {
    var body: some View {
        #if os(visionOS)
        EnvironmentPickerSheet(
            onSelect: { _ in },
            onDismiss: {},
            onSelectCinema: {},
            onClear: {},
            initialEnvironments: EnvironmentVisualQASeed.assets,
            disablesAutomaticTasks: true
        )
        #else
        ContentUnavailableView(
            "Environment Picker",
            systemImage: "mountain.2",
            description: Text("Environment picker is available on Vision Pro.")
        )
        #endif
    }
}

/// Renders the production Environment Settings destination with deterministic assets.
private struct SeededEnvironmentSettingsPreview: View {
    var body: some View {
        EnvironmentSettingsView(
            initialAssets: EnvironmentVisualQASeed.assets,
            disablesAutomaticTasks: true
        )
    }
}

// MARK: - Settings (real surface)

/// Renders the **production** `SettingsView` root. Its category list comes from the static
/// `SettingsNavigationCatalog`, so no seeding is needed; `disablesAutomaticTasks` skips the
/// per-destination status refresh that would otherwise hit the database / network.
private struct SeededSettingsPreview: View {
    var body: some View {
        SettingsView(disablesAutomaticTasks: true)
    }
}

// MARK: - Player (real surface, seeded)

/// Renders the **production** `PlayerView` chrome seeded for visual QA. `disablesAutomaticTasks`
/// skips `preparePlayback`, so no `AVPlayer` is created and no stream/network is touched — the
/// playback surface shows bundled 16:9 preview artwork while the real transport dock, top bar,
/// info pills, scrubber, time labels, and chapter markers render from a pre-seeded `VPPlayerEngine` injected
/// through the environment (the same way the live "player" window provides its `sharedEngine`).
/// `initialPlaybackState: .playing` suppresses the startup/"Playback Failed" overlay. The seed is
/// built in `.task` because `VPPlayerEngine` is `@MainActor` and can't initialize a `@State` default
/// from the view's nonisolated `init`. See `PlayerPreviewSeed`.
private struct SeededPlayerPreview: View {
    @Environment(AppState.self) private var appState
    @State private var engine: VPPlayerEngine?
    #if os(visionOS)
    @State private var cinemaSettings = CinemaSettings()
    #endif
    @State private var appleEnvironmentClearTask: Task<Void, Never>?

    private var previewSession: PlayerSessionRequest {
        var request = PlayerPreviewSeed.sessionRequest
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.environment["VPSTUDIO_QA_PLAYER_PREVIEW_SCOPE"] == "downloadsOnly" {
            request.playbackScope = .downloadsOnly
        }
        if let nextMode = ProcessInfo.processInfo.environment["VPSTUDIO_QA_PLAYER_PREVIEW_NEXT"],
           ["play", "choose"].contains(nextMode) {
            request.mediaTitle = "Night Crossing"
            request.mediaId = "series-qa-night-crossing"
            request.episodeId = "series-qa-night-crossing-s2e3"
            request.episodeDisplayTitle = "The Lantern"
            var next = PlayerSessionRequest.NextEpisodeCandidate(episodeId: "series-qa-night-crossing-s2e4",
                seasonNumber: 2, episodeNumber: 4, title: "A New Shore")
            if nextMode == "choose" {
                request.playbackScope = .downloadsOnly
                next.requiresDownloadChoice = true
            }
            request.nextEpisode = next
        }
        #endif
        return request
    }

    var body: some View {
        Group {
            if let engine {
                let sessionRequest = previewSession
                PlayerView(
                    stream: PlayerPreviewSeed.stream,
                    mediaTitle: sessionRequest.mediaTitle,
                    mediaId: sessionRequest.episodeId == nil ? nil : sessionRequest.mediaId,
                    imdbId: sessionRequest.imdbId,
                    episodeId: sessionRequest.episodeId,
                    nextEpisode: sessionRequest.nextEpisode,
                    sessionRequest: sessionRequest,
                    fallbackArtworkAssetName: PlayerPreviewSeed.fallbackArtworkAssetName,
                    initialPlaybackState: PlayerPreviewSeed.qaInitialPlaybackState,
                    initialActiveEngine: PlayerPreviewSeed.activeEngine,
                    initialIsPlayerSurfaceReadyForDisplay: true,
                    // The seed stream is 4K/HDR/Atmos, which really does produce
                    // three capability warnings. The fixture previously left this
                    // empty, so the warnings overlay was invisible to QA and its
                    // unbounded stacking went unnoticed.
                    initialCapabilityWarnings: PlayerCapabilityEvaluator.warnings(
                        for: PlayerPreviewSeed.stream
                    ),
                    initialEnvironmentAssets: QARuntimeOptions.playerAppleEnvironmentMode
                        ? EnvironmentVisualQASeed.inactiveAssets
                        : EnvironmentVisualQASeed.assets,
                    disablesAutomaticTasks: true
                )
                .environment(engine)
                #if os(visionOS)
                .environment(cinemaSettings)
                #endif
            } else {
                Color.black
            }
        }
        .task {
            if QARuntimeOptions.playerAppleEnvironmentMode {
                appleEnvironmentClearTask?.cancel()
                appleEnvironmentClearTask = Task { @MainActor in
                    await appState.clearEnvironmentSelection()
                }
            } else if appState.selectedEnvironmentAsset == nil,
               let activeAsset = EnvironmentVisualQASeed.activeAsset {
                appState.selectedEnvironmentAsset = activeAsset
            }
            if engine == nil {
                engine = PlayerPreviewSeed.makeSeededEngine()
            }
        }
    }
}
