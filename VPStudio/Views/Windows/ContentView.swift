import Combine
import SwiftUI
#if os(visionOS)
import UniformTypeIdentifiers
#endif
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

enum NavigationChromePolicy {
    static func usesSidebar(for layout: NavigationLayout) -> Bool {
        layout == .leftSidebar
    }

    static func usesBottomTabBar(for layout: NavigationLayout) -> Bool {
        layout == .bottomTabBar
    }
}

enum BottomTabOrnamentPolicy {
    static let visionRegularChromeScale: CGFloat = 1.0
    static let visionCompactChromeScale: CGFloat = 0.98

    // The dock hangs ENTIRELY below the window edge (vertical .top alignment —
    // no tuck-over) with a transparent detach gap. It has no lift of its own:
    // the system already draws an ornament in front of the window, and a dock 12 or
    // more points further forward covered the lower items of a poster's context menu. On visionOS 27 the alignment
    // must be an explicit Alignment3D (depth .back = the dock body extends
    // forward of the window plane); a bare 2D `.top` leaves depth ambiguous.
    static let visionDetachGap: CGFloat = 10
}

enum BottomTabItemLayoutPolicy {
    @MainActor
    static func width(title: String?, textSize: CGFloat, minimumWidth: CGFloat, chromeScale: CGFloat) -> CGFloat {
        guard let title else { return minimumWidth }
        #if canImport(UIKit)
        let font = UIFont.systemFont(ofSize: textSize, weight: .medium)
        #else
        let font = NSFont.systemFont(ofSize: textSize, weight: .medium)
        #endif
        let labelWidth = (title as NSString).size(withAttributes: [.font: font]).width
        // Preserve breathing room inside the selection pill and its outer inset.
        return max(minimumWidth, ceil(labelWidth) + 28 * chromeScale)
    }

    static func contentWidth(itemWidths: [CGFloat], spacing: CGFloat) -> CGFloat {
        itemWidths.reduce(0, +) + CGFloat(max(0, itemWidths.count - 1)) * spacing
    }

    static func viewportWidth(contentWidth: CGFloat, availableWidth: CGFloat, pinnedWidth: CGFloat,
                              horizontalPadding: CGFloat, containerInset: CGFloat,
                              spacing: CGFloat, separatorPadding: CGFloat) -> CGFloat {
        let chromeWidth = pinnedWidth + 2 * (horizontalPadding + containerInset + spacing + separatorPadding) + 1
        return max(0, min(contentWidth, availableWidth - chromeWidth - 24))
    }
}

enum BottomTabAction: Equatable {
    case select(SidebarTab)
    case openEnvironmentPicker
}

enum BottomTabRoutingPolicy {
    static func action(for tab: SidebarTab, opensEnvironmentPicker: Bool) -> BottomTabAction {
        if tab == .environments, opensEnvironmentPicker {
            return .openEnvironmentPicker
        }
        return .select(tab)
    }
}

enum RootTabSelectionPolicy {
    enum NavigationAction: Equatable {
        case clearPath
        case resetStack
    }

    static func navigationAction(currentTab: SidebarTab, selectedTab: SidebarTab) -> NavigationAction {
        currentTab == selectedTab ? .resetStack : .clearPath
    }

    /// Re-selecting Home also leaves a service, franchise or guide page.
    /// `back()` closes an open story first, so allow one step beyond the path.
    @MainActor static func returnHome(_ browser: ServiceBrowser?) {
        guard let browser else { return }
        for _ in 0...browser.path.count where !browser.path.isEmpty || browser.storyID != nil {
            browser.back()
        }
    }

    static func shouldResetNavigationStack(currentTab: SidebarTab, selectedTab: SidebarTab) -> Bool {
        navigationAction(currentTab: currentTab, selectedTab: selectedTab) == .resetStack
    }

    static func shouldClearNavigationPath(currentTab: SidebarTab, selectedTab: SidebarTab) -> Bool {
        navigationAction(currentTab: currentTab, selectedTab: selectedTab) == .clearPath
    }
}

/// A tab change must replace the NavigationStack host itself. Reusing one host
/// lets tab-scoped modifiers such as Settings' search field survive while the
/// content has already switched back to Discover, producing a hybrid screen
/// after scene restoration. Same-tab reselection keeps the identity stable.
/// A pushed title page also outlives its root, so a shared host left it on
/// screen while the tab bar had already moved on.
struct RootNavigationContentIdentity: Hashable {
    let tab: SidebarTab
    let resetID: UUID
}

struct BrowserOfflineNoticeContext {
    let isStarting: Bool
    let isResetting: Bool
    let hasModalSetup: Bool
    let hasPlayer: Bool

    var showsNotice: Bool { !isStarting && !isResetting && !hasModalSetup && !hasPlayer }

    @MainActor
    @discardableResult
    func watchDownloads(noticeID: UUID, monitor: NetworkMonitor, workspace: DownloadsBrowseWorkspace,
                        selectDownloads: () -> Void) -> Bool {
        guard showsNotice, monitor.dismissOfflineNotice(noticeID) else { return false }
        workspace.selectedTab = .watch
        selectDownloads()
        return true
    }
}

struct BrowserOfflineNotice: View {
    let showsWatchAction: Bool
    let onWatch: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: VPSpace.normal) {
                message.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: VPSpace.tight)
                if showsWatchAction { watchButton }
                closeButton
            }
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                HStack(alignment: .top, spacing: VPSpace.tight) {
                    message
                    Spacer(minLength: 0)
                    closeButton
                }
                if showsWatchAction { watchButton }
            }
        }
        .padding(.horizontal, VPSpace.normal)
        .padding(.vertical, VPSpace.tight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(VPColor.contentPlane, in: RoundedRectangle(cornerRadius: VPRadius.card))
        .glassStroke(cornerRadius: VPRadius.card)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("browser.offlineNotice")
    }

    private var message: some View {
        VStack(alignment: .leading, spacing: VPSpace.micro) {
            Label("You’re offline", systemImage: "wifi.slash")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text("You can still watch videos saved on this device.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var watchButton: some View {
        Button(action: onWatch) {
            Label("Watch Downloads", systemImage: "play.rectangle")
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: VPSpace.minTapTarget)
        }
        .buttonStyle(VPButtonStyle(kind: .primary))
        .accessibilityHint("Opens the Watch tab without starting playback.")
        .accessibilityIdentifier("browser.offlineNotice.watch")
    }

    private var closeButton: some View {
        Button("Dismiss offline notice", systemImage: "xmark", action: onDismiss)
            .labelStyle(.iconOnly)
            .buttonStyle(VPButtonStyle(kind: .icon))
            .accessibilityIdentifier("browser.offlineNotice.dismiss")
    }
}

enum RootNavigationBadgePolicy {
    static func activeDownloadCount(from tasks: [DownloadTask]) -> Int {
        tasks.filter { !$0.status.isTerminal }.count
    }

    static func settingsWarningCount(from snapshot: SettingsStatusSnapshot,
                                     experience: BrowsingExperience = .advanced) -> Int {
        SettingsServiceReview(snapshot: snapshot, experience: experience).warnings.count
    }

    @MainActor
    static func readSettingsWarningCount(in state: AppState) async throws -> Int {
        let mode = state.browsingExperience.source.mode
        let snapshot = try await SettingsStatusReader.read(in: state, experience: mode, includingDetails: false)
        guard state.browsingExperience.source.mode == mode else { throw CancellationError() }
        return settingsWarningCount(from: snapshot, experience: mode)
    }
}

enum QuickStartPromptPolicy {
    static let skipSetupDestination: SidebarTab = .library
    static let skipSetupTitle = "Browse Library"
    static let bodyCopy = "Skip setup for now and browse Library, or run setup to unlock Home, Search, and streaming features."

    static func restoredTab(from rawValue: String) -> SidebarTab? {
        SidebarTab(rawValue: rawValue) ?? (rawValue == "Search" ? .search : nil)
    }

    static func shouldShowPrompt(
        setupRecommendationNeeded: Bool,
        promptDismissed: Bool,
        selectedTab: SidebarTab,
        promptSuppressed: Bool = false,
        visualSetupSurfaceAvailable: Bool = false
    ) -> Bool {
        setupRecommendationNeeded
            && !promptDismissed
            && !promptSuppressed
            && !visualSetupSurfaceAvailable
            && selectedTab == .discover
    }
}

enum RootLaunchOverlayPolicy {
    static func shouldMountBrowser(isBootstrapping: Bool, disablesAutomaticTasks: Bool) -> Bool {
        !isBootstrapping || disablesAutomaticTasks
    }

    static func shouldShowLaunchOverlay(
        isBootstrapping: Bool,
        qaTestScreenRawValue: String?
    ) -> Bool {
        isBootstrapping && TestScreenLaunchPolicy.screen(for: qaTestScreenRawValue) == nil
    }
}

#if os(macOS)
private struct QATestScreenPresentationModifier: ViewModifier {
    @Binding var screen: TestScreen?
    let appState: AppState

    func body(content: Content) -> some View {
        content
            .sheet(item: $screen) { screen in
                TestScreenSheet(screen: screen)
                    .environment(appState)
                    .frame(minWidth: 900, minHeight: 600)
        }
    }
}
#elseif os(visionOS)
private struct QATestScreenPresentationModifier: ViewModifier {
    @Binding var screen: TestScreen?
    let appState: AppState

    func body(content: Content) -> some View {
        content
            .fullScreenCover(item: $screen) { screen in
                TestScreenSheet(screen: screen)
                    .environment(appState)
                    .presentationBackground(.clear)
                    .persistentSystemOverlays(.hidden)
            }
    }
}
#else
#error("QATestScreenPresentationModifier supports macOS and visionOS only.")
#endif

#if os(macOS) || os(visionOS)
private struct MainWindowPlayerTerminationModifier: ViewModifier {
    let scenePhase: ScenePhase
    let markVisible: () -> Void
    let markHidden: () -> Void
    let terminate: () -> Void

    func body(content: Content) -> some View {
        content
            .onAppear {
                markVisible()
                terminate()
            }
            .onDisappear(perform: markHidden)
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active else { return }
                terminate()
            }
    }
}
#endif

// MARK: - Main Window Surface

/// The main content window's obsidian tint.
///
/// On visionOS this is a *light* dark tint layered over the native window glass (installed
/// separately by `MainWindowGlassSurface`). It replaces the old heavy `Color.black.opacity(0.6)`,
/// which — stacked on visionOS 27 — dominated the glass and flattened the window into an opaque
/// slab. A lighter tint keeps the Obsidian-Glass darkness while letting the glass's translucency
/// and environmental depth read through. macOS has no passthrough/window glass, so the original
/// darkening is preserved verbatim. Reduce Transparency uses a solid dark fill.
struct MainWindowSurfaceTint: ViewModifier {
    let reduceTransparency: Bool
    var glass: VPInterfaceGlass = .balanced
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let daylight = VPColor.usesDaybreak && colorScheme == .light
        let solid = reduceTransparency || glass == .solid
        #if os(visionOS)
        // Keep the navigation subtree mounted when translucency changes.
        let opacity = solid ? 1 : daylight ? (glass == .light ? 0.86 : 0.94) : glass.windowOpacity
        content.background(VPColor.void.opacity(opacity))
        #else
        content.background(daylight ? VPColor.void.opacity(solid ? 1 : 0.94) : Color.black.opacity(0.6))
        #endif
    }
}

#if os(visionOS)
/// Gives the main content window a genuine native-glass base. On visionOS window glass can only be
/// produced by `glassBackgroundEffect` — a Material fill renders as a flat gray/black slab on
/// visionOS 27. Under Reduce Transparency the glass is omitted so the solid-dark path (opaque tint
/// from `MainWindowSurfaceTint` plus each screen's `VPBackground` solid fill) stands on its own.
struct MainWindowGlassSurface: ViewModifier {
    let reduceTransparency: Bool
    var glass: VPInterfaceGlass = .balanced

    /// The system's window corner radius. The main window is `.plain` (no
    /// system plate), so the browser clips itself to the window's shape.
    static let cornerRadius: CGFloat = 46

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        content
            .clipShape(shape)
            .glassBackgroundEffect(in: shape, displayMode: reduceTransparency || glass == .solid ? .never : .always)
    }
}
#endif

// MARK: - ContentView

struct ContentView: View {
    /// Smaller than this, a page loses its bar or its last rows.
    static let minimumSize = CGSize(width: 900, height: 600)

    @Environment(AppState.self) private var appState
    @State private var mainWindowID = UUID()
    @Environment(\.scenePhase) private var scenePhase
    #if os(visionOS)
    @Environment(\.pushWindow) private var pushWindow
    @Environment(\.openWindow) private var openWindow
    @Environment(\.startBrowserHostedPlayback) private var startBrowserHostedPlayback
    @State private var browserWindowScene: UIWindowScene?
    @State private var playerPush = BrowserPlayerPush()
    private let isCoveredByHostedPlayer: Bool
    #endif
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var navigationTextSize
    private var effectiveNavigationLayout: NavigationLayout {
        VPNavigationStore.shared.preferences.labels.effectiveLayout(
            appState.navigationLayout, accessibility: navigationTextSize.isAccessibilitySize)
    }

    /// Asked of the store: the language's direction is set further out in this view's own body, so it is not in its environment.
    private var readsRightToLeft: Bool {
        appState.navigationLanguage.display(for: appState.browsingExperience.source.languageViewer)
            .language.resolved().direction == .rightToLeft
    }

    private var motion: TabTransitionPolicy {
        .init(reduceMotion: VPAppearanceStore.shared.preferences.motion.reducesMotion(system: reduceMotion))
    }
    @AppStorage("onboarding.soft_setup_dismissed") private var softSetupPromptDismissed = false

    #if os(visionOS)
    // Fully-below dock alignment. On the visionOS 27 SDK the ornament's
    // contentAlignment is an Alignment3D whose depth axis must be explicit;
    // older SDKs take the 2D Alignment, where `.top` is unambiguous.
    #if compiler(>=6.4)
    static var bottomDockContentAlignment: Alignment3D {
        Alignment3D(horizontal: .center, vertical: .top, depth: .back)
    }
    #else
    static var bottomDockContentAlignment: Alignment { .top }
    #endif

    // The side bar's anchor follows the reading direction to the right-hand edge, its alignment does not (walk of 97, U69):
    // the bar's inner edge has to be named for each direction, or an Arabic bar covers the page. The system itself sees an
    // English app. Look at this again on the day Arabic is added to the app bundle's own languages.
    #if compiler(>=6.4)
    static func sidebarContentAlignment(rightToLeft: Bool) -> Alignment3D { rightToLeft ? .leading : .trailing }
    #else
    static func sidebarContentAlignment(rightToLeft: Bool) -> Alignment { rightToLeft ? .leading : .trailing }
    #endif
    #endif

    #if os(macOS) || os(visionOS)
    @Environment(\.dismissWindow) private var dismissWindow
    #endif

    @State private var discoverViewModelOverride: DiscoverViewModel?
    private var discoverViewModel: DiscoverViewModel { discoverViewModelOverride ?? appState.discoverViewModel }
    @State private var isShowingQuickStartPrompt = false
    @State private var rootNavigationPath = NavigationPath()
    /// Which page is on screen, for what this window draws over it. Read it only through
    /// `BrowserShownTabReader`: a read in this view would work out the whole window once more
    /// in the turn the page changes.
    @State private var shownTab = BrowserShownTab()
    @State private var quickSetting: QuickJumpSettingsTarget?
    @State private var libraryJumpID = UUID()
    @State private var navigationAvailableSize = CGSize(width: 1100, height: 800)
    @State private var isRestoringLaunchNavigation = false
    @State private var qaPresentedTestScreen: TestScreen?
    #if os(macOS) || os(visionOS)
    /// Last player session we observed as active. Retained so the main-window
    /// reappearance fallback can issue a precise value-keyed `dismissWindow` even
    /// if `appState.activePlayerSession` was already niled by the time the main
    /// window comes back (e.g. `closePlayer` cleared the session before the
    /// dismiss landed). Without this, the player window could survive as a dead
    /// window on KSPlayer-path streams.
    @State private var pendingPlayerWindowDismiss: PlayerSessionRequest?
    #endif
    private let disablesAutomaticTasks: Bool
    private let initialActiveDownloadCount: Int
    private let initialSettingsWarningCount: Int

    private var activeDownloadCount: Int {
        disablesAutomaticTasks ? initialActiveDownloadCount : appState.rootDownloadBadge.value
    }

    private var settingsWarningCount: Int {
        disablesAutomaticTasks ? initialSettingsWarningCount : appState.rootSettingsBadge.value
    }

    private var offlineNoticeContext: BrowserOfflineNoticeContext {
        var hasPlayer = appState.activePlayerSession != nil || appState.isMainWindowSuppressedForPlayer
        #if os(visionOS)
        hasPlayer = hasPlayer || isCoveredByHostedPlayer
        #endif
        return .init(isStarting: appState.isBootstrapping || isRestoringLaunchNavigation,
            isResetting: appState.isResettingAllData,
            hasModalSetup: appState.isShowingSetup || isShowingQuickStartPrompt
                || qaPresentedTestScreen != nil || appState.presentableEpisodeSourceSelection != nil,
            hasPlayer: hasPlayer)
    }

    private var unreadStorageNotice: some View {
        SecretStorageNotice(message: appState.secretStorageWarning, privacyMode: appState.networkModeNotice,
                            isRetrying: appState.isRetryingSecretStorage, isActive: scenePhase == .active) {
            Task { await appState.retryUnreadStorage() }
        }
        .padding(.horizontal, VPSpace.normal)
        .padding(.vertical, VPSpace.tight)
    }

    @ViewBuilder private var offlineNotice: some View {
        if offlineNoticeContext.showsNotice, let id = appState.networkMonitor.offlineNoticeID {
            BrowserShownTabReader(shown: shownTab) { tab in
                BrowserOfflineNotice(
                    showsWatchAction: tab != .downloads || appState.downloadsBrowseWorkspace.selectedTab != .watch,
                    onWatch: {
                        guard scenePhase == .active else { return }
                        offlineNoticeContext.watchDownloads(noticeID: id, monitor: appState.networkMonitor,
                            workspace: appState.downloadsBrowseWorkspace) {
                            selectRootTab(.downloads, state: appState)
                        }
                    }, onDismiss: {
                        guard scenePhase == .active, offlineNoticeContext.showsNotice else { return }
                        appState.networkMonitor.dismissOfflineNotice(id)
                    }
                )
            }
            .padding(.horizontal, VPSpace.normal)
            .padding(.vertical, VPSpace.tight)
        }
    }

    #if os(visionOS)
    private var canWarmNativePlayback: Bool {
        !disablesAutomaticTasks && scenePhase == .active && !isCoveredByHostedPlayer
            && !appState.isBootstrapping && !appState.isResettingAllData && appState.activePlayerSession == nil
    }
    #endif

    private var traktMutationNotifications: AnyPublisher<Notification, Never> {
        Publishers.Merge3(
            NotificationCenter.default.publisher(for: .libraryDidChange),
            NotificationCenter.default.publisher(for: .tasteProfileDidChange),
            NotificationCenter.default.publisher(for: .watchHistoryDidChange)
        )
        .eraseToAnyPublisher()
    }

    private var settingsBadgeNotifications: AnyPublisher<Notification, Never> {
        Publishers.MergeMany([
            NotificationCenter.default.publisher(for: .metadataApiKeyDidChange),
            NotificationCenter.default.publisher(for: .indexersDidChange),
            NotificationCenter.default.publisher(for: .localModelsDidChange),
            NotificationCenter.default.publisher(for: .settingsDidChange),
        ])
        .eraseToAnyPublisher()
    }

    @MainActor
    init(
        initialDiscoverViewModel: DiscoverViewModel? = nil,
        initialIsShowingQuickStartPrompt: Bool = false,
        initialActiveDownloadCount: Int = 0,
        initialSettingsWarningCount: Int = 0,
        disablesAutomaticTasks: Bool = false,
        isCoveredByHostedPlayer: Bool = false
    ) {
        _discoverViewModelOverride = State(initialValue: initialDiscoverViewModel)
        _isShowingQuickStartPrompt = State(initialValue: initialIsShowingQuickStartPrompt)
        self.initialActiveDownloadCount = initialActiveDownloadCount
        self.initialSettingsWarningCount = initialSettingsWarningCount
        self.disablesAutomaticTasks = disablesAutomaticTasks
        #if os(visionOS)
        self.isCoveredByHostedPlayer = isCoveredByHostedPlayer
        #endif
    }

    /// The prompt belongs to Home. Asked again when another page is on screen.
    private func refreshQuickStartPrompt(on tab: SidebarTab) {
        guard !disablesAutomaticTasks, !appState.isBootstrapping,
              appState.setupRecommendationNeeded, !softSetupPromptDismissed else { return }
        isShowingQuickStartPrompt = QuickStartPromptPolicy.shouldShowPrompt(
            setupRecommendationNeeded: appState.setupRecommendationNeeded,
            promptDismissed: softSetupPromptDismissed,
            selectedTab: tab,
            promptSuppressed: QARuntimeOptions.suppressQuickStartPrompt,
            visualSetupSurfaceAvailable: true
        )
    }

    private var episodeSourceSelectionBinding: Binding<PlayerEpisodeSourceSelection?> {
        let id = appState.episodeSourceSelection?.id
        return Binding(
            get: { appState.presentableEpisodeSourceSelection },
            set: { if $0 == nil { appState.dismissEpisodeSourceSelection(id: id) } }
        )
    }

    #if os(visionOS)
    /// The one kept object, told what a push does as of this run of the body. The closure names what
    /// it takes and never the whole view, which would keep the object, and the window's state, alive.
    private func currentPlayerPush() -> BrowserPlayerPush {
        #if DEBUG
        let playerPush = QARuntimeOptions.renewsPlayerPush ? BrowserPlayerPush() : playerPush
        #endif
        playerPush.update { [appState, scenePhase, startBrowserHostedPlayback, mainWindowID, openWindow, pushWindow,
                             scene = $browserWindowScene] request in
            let origin = scene.wrappedValue?.session
            let inside = startBrowserHostedPlayback.map { start in { @MainActor request in start(request, mainWindowID) } }
            return BrowserPlayerPush.open(request, hasWindow: origin != nil, phase: scenePhase, inside: inside) { request in
                guard let origin else { return false }
                guard appState.claimRetainedBrowserOrigin(windowID: mainWindowID, sessionID: request.id, reactivate: {
                    [weak appState] in
                    let activation = UISceneSessionActivationRequest(session: origin)
                    UIApplication.shared.activateSceneSession(for: activation) { _ in
                        Task { @MainActor [weak appState] in
                            // Only recover Main if no newer launch owns the app.
                            guard let appState,
                                  appState.activePlayerSession == nil || appState.activePlayerSession?.id == request.id
                            else { return }
                            PlaybackTrace.emit("retained browser activation failed; restoring main")
                            openWindow(id: "main")
                        }
                    }
                    PlaybackTrace.emit("retained browser activation requested")
                }) else { return false }
                PlaybackTrace.emit("player window retained browser origin")
                pushWindow(id: "player", value: request)
                return true
            }
        }
        return playerPush
    }
    #endif

    @ViewBuilder
    private var browserSurface: some View {
        @Bindable var state = appState

        ZStack {
            // A cover hides pixels, not the tasks underneath it. Keep the
            // browser unmounted while startup is preparing its data.
            if RootLaunchOverlayPolicy.shouldMountBrowser(
                isBootstrapping: appState.isBootstrapping,
                disablesAutomaticTasks: disablesAutomaticTasks
            ) {
                // Home keeps a host of its own while another tab is in front; every
                // other tab is rebuilt in the shared host (BrowserHomeRetention).
                BrowserTabHosts(rootPath: $rootNavigationPath, homeModel: discoverViewModel, onShown: { shownTab.tab = $0 },
                                home: contentView(for: .discover), other: { contentView(for: $0) })
                    .transition(.identity)
            }

            ColdStartMark().zIndex(100)
        }
        // Animate the selected control, not two complete grids and their images.
        .animation(nil, value: state.selectedTab)
        .safeAreaInset(edge: .top) {
            if appState.secretStorageWarning != nil || appState.networkModeNotice != nil, offlineNoticeContext.showsNotice {
                unreadStorageNotice
            } else {
                offlineNotice
            }
        }
        .modifier(MainWindowSurfaceTint(reduceTransparency: reduceTransparency, glass: VPAppearanceStore.shared.preferences.glass))
        .sheet(isPresented: $state.isShowingSetup) {
            SetupWizardView()
                .modifier(VPCinematicAppearanceModifier())
        }
        .sheet(item: episodeSourceSelectionBinding) { selection in
            EpisodeSourceSelectionSheet(selection: selection, appState: appState)
        }
        // QA visual screens render full-window where the API is available; macOS
        // package builds use a sheet because fullScreenCover(item:) is unavailable.
        .modifier(QATestScreenPresentationModifier(
            screen: $qaPresentedTestScreen,
            appState: appState
        ))
        .overlay(alignment: .top) {
            BrowserShownTabReader(shown: shownTab) { tab in
                if isShowingQuickStartPrompt, tab == .discover {
                    QuickStartPromptView(
                        onExploreNow: {
                            softSetupPromptDismissed = true
                            isShowingQuickStartPrompt = false
                            selectRootTab(QuickStartPromptPolicy.skipSetupDestination, state: state)
                        },
                        onRunSetup: {
                            softSetupPromptDismissed = true
                            isShowingQuickStartPrompt = false
                            appState.isShowingSetup = true
                        },
                        onDismiss: {
                            softSetupPromptDismissed = true
                            isShowingQuickStartPrompt = false
                        }
                    )
                    .padding(.top, 16)
                    .padding(.horizontal, 20)
                    .transition(motion.pageTransition)
                    .zIndex(90)
                }
            }
        }
        .frame(minWidth: Self.minimumSize.width, minHeight: Self.minimumSize.height)
        .animation(motion.animation, value: isShowingQuickStartPrompt)
    }

    var body: some View {
        @Bindable var state = appState
        #if DEBUG
        let _ = QARuntimeOptions.printsRedrawCauses ? Self._printChanges() : ()
        #endif

        VPDeferredSection { AnyView(self.browserSurface) }
        #if os(macOS) || os(visionOS)
        .onChange(of: appState.activePlayerSession) { _, session in
            // Remember the active session while it exists so the reappearance
            // fallback can still target it for dismissal after it's cleared.
            if let session {
                pendingPlayerWindowDismiss = session
            }
        }
        .modifier(MainWindowPlayerTerminationModifier(
            scenePhase: scenePhase,
            markVisible: { appState.markMainWindowDidReappearForPlayer(windowID: mainWindowID) },
            markHidden: { appState.markMainWindowDidDisappearForPlayer(windowID: mainWindowID) },
            terminate: { terminatePlayerIfMainWindowOpened() }
        ))
        #endif
        .task {
            guard !disablesAutomaticTasks else { return }
            #if os(visionOS)
            // visionOS persists and auto-restores the player WindowGroup scene
            // (keyed by PlayerSessionRequest) on cold launch, reopening a stale
            // player window from a previous session even though nothing is
            // playing. Dismiss it once at bootstrap when there is no in-session
            // player; a legitimately-open player sets activePlayerSession first.
            if appState.activePlayerSession == nil {
                dismissWindow(id: "player")
            }
            #endif
            presentQATestScreenIfRequested()
            discoverViewModel.configure(database: appState.database)
            await appState.bootstrap()
            guard !Task.isCancelled, !appState.isResettingAllData else { return }
            await restoreLaunchNavigationState()
            refreshRootBadgeCounts()
            await appState.runQATraktRefreshIfRequested()
            guard !Task.isCancelled, !appState.isResettingAllData else { return }
            presentQATestScreenIfRequested()
            if QuickStartPromptPolicy.shouldShowPrompt(
                setupRecommendationNeeded: appState.setupRecommendationNeeded,
                promptDismissed: softSetupPromptDismissed,
                selectedTab: state.selectedTab,
                promptSuppressed: QARuntimeOptions.suppressQuickStartPrompt,
                visualSetupSurfaceAvailable: true
            ) {
                isShowingQuickStartPrompt = true
            }
        }
        #if os(visionOS)
        .task(id: canWarmNativePlayback) {
            guard canWarmNativePlayback else { return }
            do {
                let mode = try await appState.settingsManager.getString(key: SettingsKeys.playerPlaybackMode)
                guard !Task.isCancelled, canWarmNativePlayback else { return }
                AVPlayerItemPreparation.warmUpForBrowsing(playbackMode: PlayerPlaybackMode.resolved(mode))
            } catch {
                // Optional warm-up must not infer a setting from a failed read.
            }
        }
        #endif
        .background {
            BrowserShownTabReader(shown: shownTab) { tab in
                Color.clear.accessibilityHidden(true).task(id: tab) { refreshQuickStartPrompt(on: tab) }
            }
        }
        .onChange(of: state.isShowingSetup) { _, isShowingSetup in
            if isShowingSetup {
                softSetupPromptDismissed = true
                isShowingQuickStartPrompt = false
            } else {
                refreshSettingsBadgeCount()
            }
        }
        .onChange(of: state.browsingExperience.source.mode) { _, _ in
            guard !disablesAutomaticTasks else { return }
            state.rootSettingsBadge.reset()
            refreshSettingsBadgeCount()
        }
        .onChange(of: state.selectedTab) { previous, next in
            guard !isRestoringLaunchNavigation else { return }
            if previous == .settings || next == .settings { refreshSettingsBadgeCount() }
            if !rootNavigationPath.isEmpty,
               RootTabSelectionPolicy.shouldClearNavigationPath(currentTab: previous, selectedTab: next) {
                rootNavigationPath = NavigationPath()
            }
            if let quickSetting {
                self.quickSetting = nil
                if next == .settings { quickSetting.push(into: &rootNavigationPath) }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .downloadsDidChange)) { _ in
            refreshDownloadBadgeCount()
        }
        .onReceive(traktMutationNotifications) { _ in
            guard !disablesAutomaticTasks else { return }
            appState.scheduleTraktSyncAfterLocalMutation()
        }
        .onReceive(settingsBadgeNotifications) { _ in
            refreshSettingsBadgeCount()
        }
        .onReceive(NotificationCenter.default.publisher(for: .appDidResetAllData)) { _ in
            // AppState also resets the production workspace while Main is unmounted.
            discoverViewModelOverride?.handleSensitiveDataReset()
        }
        .onChange(of: appState.isResettingAllData) { _, resetting in
            if !resetting { refreshRootBadgeCounts() }
        }
        .modifier(ReleaseCalendarActivityModifier(disablesAutomaticTasks: disablesAutomaticTasks))
        .onGeometryChange(for: CGSize.self) { $0.size } action: { navigationAvailableSize = $0 }
        #if os(visionOS)
        .background(PlayerWindowSceneAccessor(windowScene: $browserWindowScene).frame(width: 0, height: 0))
        .environment(\.pushPlayerFromBrowser, currentPlayerPush())
        // Give the outer content window a genuine native-glass base. On visionOS 27 window glass
        // can only come from `glassBackgroundEffect`; the app's own opaque fills (previously a
        // heavy `black 0.6`) dominated whatever glass the window had and produced a flat slab.
        // The lighter obsidian tint from `MainWindowSurfaceTint` now rides on top of this glass.
        .modifier(MainWindowGlassSurface(reduceTransparency: reduceTransparency, glass: VPAppearanceStore.shared.preferences.glass))
        #endif
        #if os(visionOS)
        // The dock hangs ENTIRELY below the window (vertical .top: the ornament's
        // top edge meets the .scene(.bottom) anchor, so there is no tuck-over),
        // with a transparent detach gap and no further lift, so that a context
        // menu reaching below the window stays in front of it. On visionOS 27 contentAlignment is Alignment3D and
        // the depth axis MUST be explicit (.back keeps the dock body forward of the
        // window plane); a bare 2D `.top` leaves depth ambiguous there. The
        // ornament is gated with the `visibility:` argument (evaluated outside the
        // content closure) rather than an empty closure for the inactive layout.
        .ornament(
            visibility: !isCoveredByHostedPlayer && effectiveNavigationLayout == .bottomTabBar ? .visible : .hidden,
            attachmentAnchor: .scene(.bottom),
            contentAlignment: Self.bottomDockContentAlignment
        ) {
            VPBottomTabBar(
                selectedTab: $state.selectedTab,
                opensEnvironmentPicker: false,
                onOpenEnvironmentPicker: {},
                onTabSelection: { tab in handleTabSelection(tab, state: state) },
                activeDownloadCount: activeDownloadCount,
                settingsWarningCount: settingsWarningCount,
                calendarNewEpisodeCount: appState.releaseCalendarActivity.count,
                availableSize: navigationAvailableSize
            )
            .modifier(NavigationLanguageDirection())
            .environment(appState)
            .padding(.top, BottomTabOrnamentPolicy.visionDetachGap)
        }
        .ornament(
            visibility: !isCoveredByHostedPlayer && effectiveNavigationLayout == .leftSidebar ? .visible : .hidden,
            attachmentAnchor: .scene(.leading),
            contentAlignment: Self.sidebarContentAlignment(rightToLeft: readsRightToLeft)
        ) {
            VPSidebarView(
                selectedTab: $state.selectedTab,
                opensEnvironmentPicker: false,
                onOpenEnvironmentPicker: {},
                onTabSelection: { tab in handleTabSelection(tab, state: state) },
                activeDownloadCount: activeDownloadCount,
                settingsWarningCount: settingsWarningCount,
                calendarNewEpisodeCount: appState.releaseCalendarActivity.count,
                availableSize: navigationAvailableSize
            )
            .modifier(NavigationLanguageDirection())
            .environment(appState)
        }
        #else
        .safeAreaInset(edge: .bottom) {
            if effectiveNavigationLayout == .bottomTabBar {
                VPBottomTabBar(
                    selectedTab: $state.selectedTab,
                    opensEnvironmentPicker: false,
                    onOpenEnvironmentPicker: {},
                    onTabSelection: { tab in handleTabSelection(tab, state: state) },
                    activeDownloadCount: activeDownloadCount,
                    settingsWarningCount: settingsWarningCount,
                    calendarNewEpisodeCount: appState.releaseCalendarActivity.count,
                    availableSize: navigationAvailableSize
                )
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .padding(.bottom, 10)
            }
        }
        .safeAreaInset(edge: .leading) {
            if effectiveNavigationLayout == .leftSidebar {
                VPSidebarView(
                    selectedTab: $state.selectedTab,
                    opensEnvironmentPicker: false,
                    onOpenEnvironmentPicker: {},
                    onTabSelection: { tab in handleTabSelection(tab, state: state) },
                    activeDownloadCount: activeDownloadCount,
                    settingsWarningCount: settingsWarningCount,
                    calendarNewEpisodeCount: appState.releaseCalendarActivity.count,
                    availableSize: navigationAvailableSize
                )
                .padding(.vertical, 12)
                .padding(.leading, 10)
            }
        }
        #endif
        .modifier(QuickJumpHost(browserReady: offlineNoticeContext.showsNotice, layout: effectiveNavigationLayout) { tab, setting in
            let sameTab = tab == state.selectedTab
            selectRootTab(tab, state: state)
            // A direct list jump must also leave a nested server list. Rebuild
            // only on an explicit jump inside Library, never on a normal tab tap.
            if sameTab, tab == .library { libraryJumpID = UUID() }
            if let setting {
                if sameTab { setting.push(into: &rootNavigationPath) }
                else { quickSetting = setting }
            }
        })
        .modifier(BrowsingExperienceHost(disablesAutomaticTasks: disablesAutomaticTasks))
        .modifier(VPBrowserAppearanceModifier())
    }

    #if os(macOS) || os(visionOS)
    private func terminatePlayerIfMainWindowOpened() {
        guard appState.shouldTerminatePlayerForMainWindowActivation() else { return }

        // Prefer the live session, then fall back to the retained pending-dismiss
        // target so the value-keyed dismiss can still match the window even if
        // `activePlayerSession` was niled before the main window reappeared
        // (which would otherwise leave a dead player window open on the
        // KSPlayer-path streams).
        if let activeSession = appState.activePlayerSession ?? pendingPlayerWindowDismiss {
            dismissWindow(id: "player", value: activeSession)
        }
        dismissWindow(id: "player")
        appState.terminateActivePlayerSession()
        pendingPlayerWindowDismiss = nil
    }
    #endif

    private func handleTabSelection(_ tab: SidebarTab, state: AppState) {
        selectRootTab(tab, state: state)
    }

    private func selectRootTab(_ tab: SidebarTab, state: AppState) {
        let navigationAction = RootTabSelectionPolicy.navigationAction(
            currentTab: state.selectedTab,
            selectedTab: tab
        )

        withTransaction(motion.selectionTransaction) {
            if !rootNavigationPath.isEmpty { rootNavigationPath = NavigationPath() }
            state.selectedTab = tab

            if navigationAction == .resetStack {
                // Same-tab reselect = pop to root. Clear the active tab's item-driven detail
                // selection so an open DetailView dismisses. (This previously regenerated
                // navigationResetID, which tore down and rebuilt the entire tab subtree — a
                // blank/reload flash — and, now that detail state lives in AppState, would just
                // re-push the same detail instead of popping it. navigationResetID is now
                // reserved for hard resets via AppState.resetAllData.)
                clearActiveTabDetailSelection(tab, state: state)
            }
        }

        if !appState.isResettingAllData {
            let settingsManager = appState.settingsManager
            Task {
                try? await settingsManager.setValue(
                    tab.rawValue,
                    forKey: SettingsKeys.lastSelectedTab
                )
            }
        }
        RuntimeMemoryDiagnostics.capture(
            event: .tabSelectionChanged,
            enabled: appState.runtimeDiagnosticsEnabled,
            context: tab.rawValue
        )
    }

    /// Clears the given tab's hoisted detail selection so a same-tab reselect pops to root.
    private func clearActiveTabDetailSelection(_ tab: SidebarTab, state: AppState) {
        switch tab {
        case .library: state.libraryDetailSelection = nil
        case .calendar: state.calendarDetailSelection = nil
        case .discover:
            state.discoverDetailRoute = nil
            state.discoverCollectionDetailRoute = nil
            state.discoverCollectionSelection = nil
            RootTabSelectionPolicy.returnHome(state.discoverViewModel.serviceBrowser)
        case .search:
            state.searchDetailSelection = nil
            state.searchDetailInitialAction = .none
        case .downloads, .environments, .settings: break
        }
    }

    private func presentQATestScreenIfRequested() {
        guard appState.episodeSourceSelection == nil else { return }
        guard let screen = TestScreenLaunchPolicy.screen(for: QARuntimeOptions.testScreenRawValue) else { return }

        if !softSetupPromptDismissed {
            softSetupPromptDismissed = true
        }
        if isShowingQuickStartPrompt {
            isShowingQuickStartPrompt = false
        }
        if appState.isShowingSetup {
            appState.isShowingSetup = false
        }
        if qaPresentedTestScreen != screen {
            qaPresentedTestScreen = screen
        }
    }

    private func restoreLaunchNavigationState() async {
        // A browser window is recreated after playback. Startup choices belong to the app
        // lifetime, not that window: never replace the user's active workspace on return.
        guard !appState.didRestoreLaunchNavigation else { return }
        do {
            let savedTabValue = try await appState.settingsManager.getString(key: SettingsKeys.lastSelectedTab)
            let savedLayoutValue = try await appState.settingsManager.getString(key: SettingsKeys.navigationLayout)
            try Task.checkCancellation()
            guard !appState.didRestoreLaunchNavigation else { return }
            let savedTab = savedTabValue.flatMap { QuickStartPromptPolicy.restoredTab(from: $0) }
            let launchTab = QARuntimeOptions.selectedTab ?? appState.browsingExperience.source.mode.navigation(VPNavigationStore.shared.preferences).startupTab(lastSelected: savedTab)
            let launchLayout = QARuntimeOptions.navigationLayout ?? savedLayoutValue.flatMap(NavigationLayout.init(rawValue:))
            let changed = appState.selectedTab != launchTab || launchLayout.map { $0 != appState.navigationLayout } == true
            isRestoringLaunchNavigation = changed
            appState.didRestoreLaunchNavigation = true
            appState.selectedTab = launchTab
            if let launchLayout { appState.navigationLayout = launchLayout }
            if changed {
                await Task.yield()
                await Task.yield()
                isRestoringLaunchNavigation = false
            }
        } catch {
            // A failed/cancelled database read is not a successful empty setting.
            // Leave the live workspace and the retry gate untouched.
        }
    }

    private func refreshRootBadgeCounts() {
        refreshDownloadBadgeCount()
        refreshSettingsBadgeCount()
    }

    private func refreshDownloadBadgeCount() {
        guard !disablesAutomaticTasks, !appState.isResettingAllData else { return }
        let database = appState.database
        appState.rootDownloadBadge.request { try await database.activeDownloadCount() }
    }

    private func refreshSettingsBadgeCount() {
        guard !disablesAutomaticTasks, !appState.isResettingAllData else { return }
        let state = appState
        state.rootSettingsBadge.request { try await RootNavigationBadgePolicy.readSettingsWarningCount(in: state) }
    }

    @ViewBuilder
    private func contentView(for tab: SidebarTab) -> some View {
        switch tab {
        case .discover:
            DiscoverView(
                viewModel: discoverViewModel,
                suppressSetupSurface: isShowingQuickStartPrompt
            )
        case .search:
            SearchView(initialViewModel: appState.searchViewModel)
        case .library:
            // Mount the user's list immediately. Waiting for Library's task to
            // restore it first paints Watchlist and then replaces the grid.
            LibraryView(initialSelectedList: appState.libraryActiveList ?? QARuntimeOptions.libraryList ?? .watchlist)
                .id(libraryJumpID)
        case .calendar:
            ReleaseCalendarView()
        case .downloads:
            DownloadsView()
        case .environments:
            EnvironmentsTabView()
        case .settings:
            #if DEBUG && targetEnvironment(simulator)
            if FunctionalSimulatorQA.verifiesCloudPlaybackReturn, let account = FunctionalSimulatorQA.cloudPlaybackAccount {
                DebridCloudTransfersView(account: account)
            } else {
                SettingsView()
            }
            #else
            SettingsView()
            #endif
        }
    }

}

private struct QuickStartPromptView: View {
    let onExploreNow: () -> Void
    let onRunSetup: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "sparkles")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.vpRed)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Quick Start")
                        .font(.headline)
                    Text(QuickStartPromptPolicy.bodyCopy)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.76))
                }
                Spacer(minLength: 0)
                Button(action: onDismiss) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title2)
                        .foregroundStyle(.white.opacity(0.72))
                        .accessibilityLabel("Dismiss quick start")
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 10) {
                Button(action: onExploreNow) {
                    Label(QuickStartPromptPolicy.skipSetupTitle, systemImage: "books.vertical.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)

                Button(action: onRunSetup) {
                    Label("Run Setup", systemImage: "slider.horizontal.3")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
        }
        .foregroundStyle(.white)
        .padding(16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.12),
                            Color.vpRed.opacity(0.08),
                            Color.black.opacity(0.14),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
        }
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.30),
                            Color.vpRed.opacity(0.18),
                            Color.white.opacity(0.08),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
        }
        .glassShadow()
        .frame(maxWidth: 760)
    }

}

// MARK: - Bottom Tab Bar

struct VPBottomTabBar: View {
    @Environment(QuickJumpRequest.self) private var quickJump: QuickJumpRequest?
    @Binding var selectedTab: SidebarTab
    let opensEnvironmentPicker: Bool
    let onOpenEnvironmentPicker: () -> Void
    let onTabSelection: (SidebarTab) -> Void

    /// Counts driving badge visibility — wired by parent or defaults to 0.
    var activeDownloadCount: Int = 0
    var settingsWarningCount: Int = 0
    var calendarNewEpisodeCount: Int = 0
    var availableSize = CGSize(width: 1100, height: 800)
    var navigationStore: VPNavigationStore = .shared
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var motion: TabTransitionPolicy {
        .init(reduceMotion: VPAppearanceStore.shared.preferences.motion.reducesMotion(system: reduceMotion))
    }
    @ScaledMetric(relativeTo: .caption) private var labelScale = 1.0
    @State private var hoveredTab: SidebarTab?
    @Environment(\.browsingExperience) private var experience
    @Environment(\.vpLanguage) private var navText
    private var preferences: VPNavigationPreferences { experience.navigation(navigationStore.preferences) }
    private var showsLabels: Bool { preferences.labels.showsLabels(sidebar: false, accessibility: dynamicTypeSize.isAccessibilitySize) }

    #if os(visionOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    /// Vision Pro compact layouts need a slightly larger hit target than legacy baseline,
    /// while regular layouts keep the current 25% upscale from production.
    private var chromeScale: CGFloat {
        if QARuntimeOptions.forceCompactNavScale {
            return BottomTabOrnamentPolicy.visionCompactChromeScale
        }

        if horizontalSizeClass == .compact || verticalSizeClass == .compact {
            return BottomTabOrnamentPolicy.visionCompactChromeScale
        }
        return BottomTabOrnamentPolicy.visionRegularChromeScale
    }
    #else
    private var chromeScale: CGFloat { 1 }
    #endif

    @Environment(\.layoutDirection) private var layoutDirection

    /// Half the visible gap between neighbouring tiles. The targets themselves touch, so no
    /// point between two tabs is dead to a pinch; only the drawn tiles stand apart.
    private var tileGap: CGFloat { 2 * chromeScale }
    /// Room for the hairline that sets Settings apart. It is part of the Settings target.
    private var separatorGutter: CGFloat { 9 * chromeScale }
    private var iconLabelSpacing: CGFloat { 4 * chromeScale }
    private func tabWidth(for tab: SidebarTab) -> CGFloat {
        BottomTabItemLayoutPolicy.width(
            title: showsLabels ? navText.title(tab) : nil,
            textSize: textSize,
            minimumWidth: max(VPSpace.minTapTarget, (showsLabels ? 72 * min(labelScale, 2.2) : (tab == .calendar ? 70 : 60)) * chromeScale),
            chromeScale: chromeScale
        )
    }
    /// A tab is as tall as its glyph, its one line of label and the tile's own padding, and
    /// never under the 60 pt target.
    private var tabHeight: CGFloat {
        guard showsLabels else { return max(VPSpace.minTapTarget, 60 * chromeScale) }
        let content = iconSize * 1.2 + iconLabelSpacing + textSize * 1.25 + 20 * chromeScale
        return max(VPSpace.minTapTarget, max(64 * chromeScale, content).rounded(.up))
    }
    private var separatorHeight: CGFloat { 28 * chromeScale }
    private var iconSize: CGFloat { 20 * chromeScale * (showsLabels ? min(labelScale, 1.5) : 1) }
    private var textSize: CGFloat { 12 * chromeScale * labelScale }
    private var badgeSize: CGFloat { 10 * chromeScale }
    /// The room a marker has between its glyph's trailing edge and the tile's, less 2 pt.
    private func badgeReach(for tab: SidebarTab) -> CGFloat {
        max(0, (tabWidth(for: tab) - 2 * tileGap - iconSize * 1.2) / 2 - 2)
    }
    /// The gap between a tile and the bar's edge, the same on every side.
    private var containerInset: CGFloat { 6 * chromeScale }
    /// The tile's corner for the current look, and the bar's: the tile's plus the gap (concentric).
    private var tileRadius: CGFloat { VPRadius.pill(tabHeight) }
    private var barRadius: CGFloat { VPRadius.outer(tileRadius, gap: containerInset) }
    var body: some View {
        let tabs = preferences.bottomTabs
        let widths = tabs.map { tabWidth(for: $0) }
        let contentWidth = BottomTabItemLayoutPolicy.contentWidth(itemWidths: widths, spacing: 0)
        let gutter = tabs.isEmpty ? 0 : separatorGutter
        let pinned = tabWidth(for: .settings) + gutter
        // A tile already stands `tileGap` inside its target, so the bar adds the rest.
        let sideInset = containerInset - tileGap
        let viewport = BottomTabItemLayoutPolicy.viewportWidth(
            contentWidth: contentWidth, availableWidth: availableSize.width, pinnedWidth: pinned,
            horizontalPadding: 0, containerInset: sideInset,
            spacing: 0, separatorPadding: 0
        )
        let layout = NavigationRailLayout(content: contentWidth, viewport: viewport, widest: widths.max() ?? 0)
        HStack(spacing: 0) {
            if layout == .shared {
                let available = availableSize.width - 2 * sideInset - 24
                NavigationRailScroll(axis: .horizontal, length: max(VPSpace.minTapTarget, available),
                                     tabs: tabs + [.settings], selected: selectedTab,
                                     contentLength: contentWidth + pinned) {
                    HStack(spacing: 0) {
                        mainButtons
                        settingsButton(gutter: gutter)
                    }
                }
                .frame(height: tabHeight)
            } else {
                if !tabs.isEmpty {
                    if layout == .fitting {
                        mainButtons
                    } else {
                        NavigationRailScroll(axis: .horizontal, length: viewport, tabs: tabs, selected: selectedTab,
                                             contentLength: contentWidth) { mainButtons }
                            .frame(height: tabHeight)
                    }
                }
                settingsButton(gutter: gutter)
            }
        }
        .padding(.vertical, containerInset)
        .padding(.horizontal, sideInset)
        .vpChromeSurface(.roundedRect(cornerRadius: barRadius), glass: preferences.surface.glass)
    }

    private func settingsButton(gutter: CGFloat) -> some View {
        tabButton(tab: .settings, isSelected: selectedTab == .settings, leadingGutter: gutter) {
            onTabSelection(.settings)
        }
        .modifier(QuickJumpMenu())
        .id(SidebarTab.settings)
    }

    private var mainButtons: some View {
        HStack(spacing: 0) {
            ForEach(preferences.bottomTabs, id: \.self) { tab in
                tabButton(tab: tab, isSelected: selectedTab == tab) {
                    switch BottomTabRoutingPolicy.action(
                        for: tab,
                        opensEnvironmentPicker: opensEnvironmentPicker
                    ) {
                    case .openEnvironmentPicker:
                        onOpenEnvironmentPicker()
                    case .select(let selected):
                        onTabSelection(selected)
                    }
                }
                .id(tab)
            }
        }
    }

    private func tabButton(tab: SidebarTab, isSelected: Bool, leadingGutter: CGFloat = 0,
                           action: @escaping () -> Void) -> some View {
        let tile = VPPillShape(radius: tileRadius)
        // The tile's place inside the whole target, for the gaze highlight and the pressed
        // look. The gutter is on the leading side, which is the right in a right-to-left bar.
        let rightToLeft = layoutDirection == .rightToLeft
        let tileInTarget = VPSideInsetShape(shape: tile, left: tileGap + (rightToLeft ? 0 : leadingGutter),
                                            right: tileGap + (rightToLeft ? leadingGutter : 0))
        return Button {
            if quickJump?.handles(tab) != true { action() }
        } label: {
            VStack(spacing: iconLabelSpacing) {
                Image(systemName: tab.icon)
                    .font(.system(size: iconSize, weight: isSelected ? .semibold : .medium))
                    .frame(height: iconSize * 1.2)
                    // The marker hangs on the glyph's corner, so the glyph stays centred.
                    .tabBadgeOnGlyphCorner(reach: badgeReach(for: tab)) {
                        if TabBadgePolicy.shouldShowBadge(
                            for: tab,
                            activeDownloadCount: activeDownloadCount,
                            settingsWarningCount: settingsWarningCount,
                            calendarNewEpisodeCount: calendarNewEpisodeCount
                        ) {
                            TabBadgeMarker(tab: tab, calendarNewEpisodeCount: calendarNewEpisodeCount, dotSize: badgeSize)
                                .dynamicTypeSize(...(showsLabels ? DynamicTypeSize.xxxLarge : .large))
                        }
                    }

                if showsLabels {
                    Text(navText.title(tab))
                        .font(.system(size: textSize, weight: isSelected ? .semibold : .medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .foregroundStyle(VPNavForeground.tint(isSelected: isSelected))
            .frame(width: tabWidth(for: tab) - 2 * tileGap, height: tabHeight)
            #if os(macOS)
            .background {
                if !isSelected, hoveredTab == tab {
                    tile.fill(Color.white.opacity(0.12))
                }
            }
            #endif
            .background { VPNavTabTile(isSelected: isSelected, shape: tile, scale: chromeScale) }
            .modifier(NavigationSpotlight(tab: tab, radius: tileRadius))
            .padding(.horizontal, tileGap)
            .padding(.leading, leadingGutter)
            .background(alignment: .leading) {
                if leadingGutter > 0 {
                    Rectangle()
                        .fill(VPColor.neutral.opacity(0.16))
                        .frame(width: 1, height: separatorHeight)
                        .padding(.leading, (leadingGutter - 1) / 2)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(.interaction, Rectangle())
        }
        .buttonStyle(VPNavTabButtonStyle(shape: tileInTarget))
        .accessibilityLabel(TabBarAccessibilityPolicy.accessibilityLabel(for: tab, language: navText))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityHint(TabBarAccessibilityPolicy.accessibilityHint(for: tab, language: navText))
        .accessibilityValue(TabBadgePolicy.accessibilityValue(for: tab, calendarNewEpisodeCount: calendarNewEpisodeCount,
            activeDownloadCount: activeDownloadCount, settingsWarningCount: settingsWarningCount, language: navText))
        #if os(visionOS)
        // The system's own gaze highlight, drawn in the tile's shape. A lift effect scales
        // and tilts the selected tile, which makes the active tab look swollen and can push
        // its halo into the ornament edge; highlight keeps depth feedback without changing
        // the dock geometry.
        .contentShape(.hoverEffect, tileInTarget)
        .hoverEffect(.highlight)
        #else
        .onHover { isHovered in
            withAnimation(motion.animation) {
                hoveredTab = isHovered ? tab : nil
            }
        }
        #endif
        // The mark answers the press, so it lands in one frame: a fade would stall at its first,
        // empty frame while the page that follows is being built on the same thread.
        .animation(nil, value: selectedTab)
    }
}

#if os(visionOS)
// MARK: - Environments Tab

enum EnvironmentsTabPresentationPolicy {
    static let contentMaxWidth: CGFloat = 1_440
}

enum EnvironmentBrowserRoomAction: Equatable {
    case exitRoom, useMovieWindow

    init?(isOpen: Bool, hasSelection: Bool) {
        if isOpen { self = .exitRoom }
        else if hasSelection { self = .useMovieWindow }
        else { return nil }
    }

    var title: String { self == .exitRoom ? "Exit Environment" : "Use Movie Window" }
    var symbol: String { self == .exitRoom ? "xmark.circle" : "visionpro" }
}

enum EnvironmentBrowserFileImport {
    static var contentTypes: [UTType] {
        contentTypes { UTType(filenameExtension: $0) }
    }

    static func contentTypes(lookup: (String) -> UTType?) -> [UTType] {
        let extensions = EnvironmentImportValidationPolicy.supportedExtensionOrder
        let resolved = extensions.compactMap(lookup)
        // A missing system type must not hide a supported file. The catalog
        // still validates the chosen extension and contents before saving.
        guard resolved.count == extensions.count else { return [.data] }
        var seen = Set<UTType>()
        return resolved.filter { seen.insert($0).inserted }
    }

    static func run(_ result: Result<[URL], Error>, using catalog: EnvironmentCatalogManager,
                    beforeCommit: EnvironmentBrowserImport.CommitCheck? = nil) async throws -> EnvironmentAsset? {
        try Task.checkCancellation()
        let urls: [URL]
        do { urls = try result.get() }
        catch let error as CocoaError where error.code == .userCancelled { return nil }
        guard let url = urls.first else { return nil }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try await catalog.importEnvironment(from: url, beforeCommit: beforeCommit)
    }
}

struct EnvironmentBrowserHeader: View {
    let importState: EnvironmentBrowserImport.State
    let canImport: Bool
    let onCancelImport: (UUID) -> Void
    let onImport: () -> Void

    var body: some View {
        EnvironmentBrowserActionLayout {
            // The window already says "Environments"; no second page heading
            // before Your Rooms (E3), just what the page is for.
            Text("Preview VPStudio Cinema and saved rooms, or bring your own.")
                .font(.body)
                .foregroundStyle(VPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        } action: {
            if importState != .idle {
                VStack(alignment: .leading, spacing: VPSpace.tight) {
                    Label(importState.cancellableID != nil ? "Preparing Environment…" : "Adding Environment…",
                          systemImage: "tray.and.arrow.down")
                        .font(VPFont.label)
                        .foregroundStyle(VPColor.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("environment-browser-import-progress")

                    if let id = importState.cancellableID {
                        Button("Cancel Import", systemImage: "xmark", action: { onCancelImport(id) })
                            .buttonStyle(VPButtonStyle(kind: .secondary))
                            .accessibilityIdentifier("environment-browser-import-cancel")
                    }
                }
                .padding(.horizontal, VPSpace.roomy)
                .padding(.vertical, VPSpace.tight)
                .frame(minHeight: VPSpace.minTapTarget)
                .background(VPColor.contentPlane, in: RoundedRectangle(cornerRadius: 16))
            } else {
                Button(action: onImport) {
                    Label("Import Environment", systemImage: "plus")
                }
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .disabled(!canImport)
                .accessibilityIdentifier("environment-browser-import")
            }
        }
    }
}

struct EnvironmentBrowserRoomStatus: View {
    let title: String
    let description: String
    let icon: String
    let isOpen: Bool
    let action: EnvironmentBrowserRoomAction?
    let onAction: (EnvironmentBrowserRoomAction) -> Void

    var body: some View {
        EnvironmentBrowserActionLayout {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: icon)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(isOpen ? VPColor.success : VPColor.info)
                    .frame(width: 42, height: 42)
                    .background(VPColor.contentPlane.opacity(0.56), in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(VPColor.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(description)
                        .font(.subheadline)
                        .foregroundStyle(VPColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } action: {
            if let action {
                Button { onAction(action) } label: { Label(action.title, systemImage: action.symbol) }
                    .buttonStyle(VPButtonStyle(kind: .secondary))
                    .accessibilityIdentifier("environment-browser-room-action")
            }
        }
        .padding(16)
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(.regularMaterial)
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(VPColor.contentPlane.opacity(EnvironmentPreviewLayoutPolicy.roomLegibilityPanelOpacity))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(.white.opacity(EnvironmentPreviewLayoutPolicy.roomLegibilityStrokeOpacity), lineWidth: 1)
        }
    }
}

struct EnvironmentBrowserActionLayout<Copy: View, Action: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ViewBuilder let content: () -> Copy
    @ViewBuilder let action: () -> Action

    var body: some View {
        ViewThatFits(in: .horizontal) {
            if !dynamicTypeSize.isAccessibilitySize {
                HStack(spacing: 20) {
                    content()
                        .frame(maxWidth: .infinity, alignment: .leading)
                    action().fixedSize(horizontal: true, vertical: false)
                }
            }
            VStack(alignment: .leading, spacing: 12) {
                content()
                action()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct EnvironmentBrowserPresetRow: View {
    let preset: CuratedEnvironmentPreset
    let isInstalled: Bool
    let isPreviewing: Bool
    let download: EnvironmentBrowserPresetDownloads.RowState
    let allowsActions: Bool
    let onAdd: () -> Void
    let onCancel: () -> Void
    let onPreview: () -> Void

    var body: some View {
        EnvironmentBrowserActionLayout {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: EnvironmentPreviewRowPolicy.providerIconName(for: preset.provider))
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(VPColor.textSecondary)
                    .frame(width: 38, height: 38)
                    .background(VPColor.contentPlane.opacity(0.56), in: Circle())
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    Text(preset.name)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(VPColor.textPrimary)
                    Text(preset.description)
                        .font(.subheadline)
                        .foregroundStyle(VPColor.textSecondary)
                    Text("\(preset.provider.displayName) • \(preset.licenseName)")
                        .font(.caption)
                        .foregroundStyle(VPColor.textSecondary)
                    if isInstalled {
                        Label("Added to Your Rooms", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(VPColor.success)
                    } else if download == .downloading {
                        Label("Adding…", systemImage: "arrow.down.circle")
                            .foregroundStyle(VPColor.textSecondary)
                    } else if case .failed(let message) = download {
                        Label(message, systemImage: "exclamationmark.circle")
                            .foregroundStyle(VPColor.warning)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        } action: {
            if isInstalled {
                Button(action: onPreview) {
                    Label(isPreviewing ? "Exit" : "Preview", systemImage: isPreviewing ? "xmark.circle" : "eye")
                }
                .buttonStyle(VPButtonStyle(kind: isPreviewing ? .secondary : .primary))
                .disabled(!allowsActions)
                .accessibilityLabel(isPreviewing ? "Exit \(preset.name)" : "Preview \(preset.name)")
            } else {
                switch download {
                case .downloading:
                    Button("Cancel", action: onCancel)
                        .buttonStyle(VPButtonStyle(kind: .secondary))
                        .accessibilityLabel("Cancel adding \(preset.name)")
                case .failed:
                    Button(action: onAdd) { Label("Retry", systemImage: "arrow.clockwise") }
                        .buttonStyle(VPButtonStyle(kind: .secondary))
                        .disabled(!allowsActions)
                        .accessibilityLabel("Retry adding \(preset.name)")
                case .available, .waiting:
                    Button(action: onAdd) { Label("Add", systemImage: "arrow.down.circle") }
                        .buttonStyle(VPButtonStyle(kind: .secondary))
                        .disabled(!allowsActions || download == .waiting)
                        .accessibilityLabel("Add \(preset.name)")
                        .accessibilityHint(download == .waiting ? "Another room is being added." : "Downloads to Your Rooms.")
                }
            }
        }
        .padding(16)
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(.regularMaterial)
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(VPColor.contentPlane.opacity(EnvironmentPreviewLayoutPolicy.roomLegibilityRowOpacity))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(.white.opacity(EnvironmentPreviewLayoutPolicy.roomLegibilityStrokeOpacity), lineWidth: 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct EnvironmentsTabView: View {
    @Environment(\.vpLanguage) private var navText
    @Environment(AppState.self) private var appState
    @Environment(CinemaSettings.self) private var cinemaSettings: CinemaSettings?
    @ImmersiveSpaceOpener private var openImmersiveSpace
    @ImmersiveSpaceDismisser private var dismissImmersiveSpace
    @State private var environments: [EnvironmentAsset] = []
    @State private var isLoading = true
    @State private var catalogHasLoaded = false
    @State private var environmentLoadTask: Task<Void, Never>?
    @State private var environmentOperationTask: Task<Void, Never>?
    @State private var presetDownloads = EnvironmentBrowserPresetDownloads()
    @State private var environmentError: String?
    @State private var environmentLoadError: String?
    @State private var showsFileImporter = false
    @State private var environmentImport = EnvironmentBrowserImport()
    @State private var importedEnvironmentName: String?
    private let disablesAutomaticTasks: Bool
    private let onlinePresets = EnvironmentCatalogManager.onlinePresets

    init(
        initialEnvironments: [EnvironmentAsset] = [],
        initialIsLoading: Bool = true,
        disablesAutomaticTasks: Bool = false
    ) {
        _environments = State(initialValue: initialEnvironments)
        _isLoading = State(initialValue: initialIsLoading)
        _catalogHasLoaded = State(initialValue: !initialIsLoading)
        self.disablesAutomaticTasks = disablesAutomaticTasks
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            VPEnvironmentBackdrop()
                .ignoresSafeArea()

            Color.black.opacity(EnvironmentPreviewLayoutPolicy.roomLegibilityBackdropOpacity)
                .ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    EnvironmentBrowserHeader(importState: environmentImport.state,
                        canImport: !appState.isResettingAllData, onCancelImport: { environmentImport.cancel(id: $0) }) {
                        guard environmentImport.state == .idle, !appState.isResettingAllData else { return }
                        showsFileImporter = true
                    }
                    // Keep Exit/Use Movie Window first. General instructions
                    // can follow the rooms when there's no action to take.
                    if roomAction != nil { environmentStatusPanel }
                    if appState.isImmersiveSpaceOpen, appState.activeEnvironment == .cinemaEnvironment,
                       appState.cinemaPresentation == .preview, let cinemaSettings {
                        CinemaPreviewControls(settings: cinemaSettings)
                            .disabled(appState.isResettingAllData)
                    }

                    if let importedEnvironmentName {
                        Label("Added \(importedEnvironmentName)", systemImage: "checkmark.circle.fill")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(VPColor.success)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("environment-browser-import-success")
                    }

                    if isLoading {
                        LoadingOverlay(
                            title: "Loading Environments",
                            message: "Fetching available environments\u{2026}"
                        )
                        .frame(maxWidth: .infinity)
                        .padding(.top, 60)
                    } else {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Your Rooms")
                                .font(.title2.weight(.semibold))
                                .accessibilityAddTraits(.isHeader)
                            environmentGrid
                        }
                        if roomAction == nil { environmentStatusPanel }
                        onlinePresetsSection
                    }
                }
                .frame(maxWidth: EnvironmentsTabPresentationPolicy.contentMaxWidth, alignment: .leading)
                .padding(.horizontal, VPSpace.roomy)
                .padding(.top, 22)
                .padding(.bottom, EnvironmentPreviewLayoutPolicy.bottomContentPadding)
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if let message = environmentError ?? environmentLoadError {
                    environmentErrorBanner(message)
                        .frame(maxWidth: EnvironmentsTabPresentationPolicy.contentMaxWidth)
                        .padding(.horizontal, VPSpace.roomy)
                        .padding(.vertical, 8)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .modifier(VPNavigationTitleModifier(title: navText.title(.environments)))
        .fileImporter(isPresented: $showsFileImporter,
                      allowedContentTypes: EnvironmentBrowserFileImport.contentTypes,
                      allowsMultipleSelection: false, onCompletion: startEnvironmentImport)
        .task {
            guard !disablesAutomaticTasks else { return }
            await coalescedLoadEnvironments()
            #if DEBUG && targetEnvironment(simulator)
            await exerciseEnvironmentReadRecovery()
            #endif
        }
        .onReceive(NotificationCenter.default.publisher(for: .environmentsDidChange)) { _ in
            guard !disablesAutomaticTasks else { return }
            scheduleEnvironmentLoad()
        }
        .onReceive(NotificationCenter.default.publisher(for: .appWillResetAllData)) { _ in
            environmentLoadTask?.cancel()
            environmentLoadTask = nil
            environmentOperationTask?.cancel()
            environmentOperationTask = nil
            cancelEnvironmentImport()
            presetDownloads.reset()
            environments.removeAll()
            catalogHasLoaded = false
            isLoading = true
            environmentError = nil
            environmentLoadError = nil
        }
        .onDisappear {
            environmentLoadTask?.cancel()
            environmentLoadTask = nil
            environmentOperationTask?.cancel()
            environmentOperationTask = nil
            cancelEnvironmentImport()
            presetDownloads.reset()
        }
    }

    @MainActor
    private func startEnvironmentImport(_ result: Result<[URL], Error>) {
        guard environmentImport.state == .idle, !appState.isResettingAllData else { return }
        let manager = appState.environmentCatalogManager
        environmentError = nil
        importedEnvironmentName = nil
        environmentImport.start(importAsset: { check in
            try await EnvironmentBrowserFileImport.run(result, using: manager, beforeCommit: check)
        }, onImported: { imported in
            guard !appState.isResettingAllData else { return }
            if !environments.contains(where: { $0.id == imported.id }) { environments.append(imported) }
            importedEnvironmentName = imported.name
            isLoading = false
            scheduleEnvironmentLoad()
        }, onFailure: { error in
            guard !appState.isResettingAllData else { return }
            environmentError = EnvironmentErrorPresentationPolicy.displayMessage(for: error)
        })
    }

    private func cancelEnvironmentImport() {
        showsFileImporter = false
        environmentImport.reset()
        importedEnvironmentName = nil
    }

    private var roomAction: EnvironmentBrowserRoomAction? {
        .init(isOpen: appState.isImmersiveSpaceOpen, hasSelection: effectiveSelectedEnvironmentAssetID != nil)
    }

    private func performRoomAction(_ action: EnvironmentBrowserRoomAction) {
        guard roomAction == action else { return }
        scheduleEnvironmentOperation { manager in
            guard roomAction == action else { return }
            switch action {
            case .exitRoom:
                // Exiting a preview is not a request to clear the saved room.
                guard await exitEnvironment() else {
                    environmentError = PlayerImmersiveTransitionPolicy.transitionBusyMessage
                    return
                }
            case .useMovieWindow:
                await clearEnvironmentSelection(using: manager)
            }
        }
    }

    private var environmentGrid: some View {
        let selectedAssetID = effectiveSelectedEnvironmentAssetID
        return LazyVGrid(
            columns: EnvironmentPreviewLayoutPolicy.fillingColumns(),
            spacing: EnvironmentPreviewLayoutPolicy.gridSpacing
        ) {
            NoEnvironmentPreviewCard(
                status: EnvironmentPreviewRowPolicy.standardRoomStatus(
                    selectedAssetID: selectedAssetID,
                    activeEnvironment: appState.activeEnvironment,
                    isImmersiveSpaceOpen: appState.isImmersiveSpaceOpen
                ),
                onSelect: {
                    scheduleEnvironmentOperation { manager in
                        await clearEnvironmentSelection(using: manager)
                    }
                }
            )

            CinemaEnvironmentPreviewCard(
                status: EnvironmentPreviewRowPolicy.cinemaStatus(
                    activeEnvironment: appState.activeEnvironment,
                    isImmersiveSpaceOpen: appState.isImmersiveSpaceOpen
                ),
                onSelect: {
                    scheduleEnvironmentOperation { manager in
                        await selectCinemaEnvironment(using: manager)
                    }
                }
            )

            ForEach(environments) { asset in
                EnvironmentPreviewCard(
                    asset: asset,
                    status: EnvironmentPreviewRowPolicy.assetStatus(
                        assetID: asset.id,
                        selectedAssetID: selectedAssetID,
                        activeEnvironment: appState.activeEnvironment,
                        isImmersiveSpaceOpen: appState.isImmersiveSpaceOpen
                    ),
                    managedImportedAssetDirectory: appState.environmentCatalogManager.managedImportedAssetsDirectory,
                    onSelect: {
                        scheduleEnvironmentOperation { manager in
                            await selectEnvironment(asset, using: manager)
                        }
                    }
                )
            }
        }
        .environment(\.environmentCardsFillColumns, true)
    }

    private var environmentStatusPanel: some View {
        EnvironmentBrowserRoomStatus(title: environmentStatusTitle, description: environmentStatusDescription,
            icon: environmentStatusIconName, isOpen: appState.isImmersiveSpaceOpen,
            action: roomAction, onAction: performRoomAction)
    }

    @ViewBuilder
    private var onlinePresetsSection: some View {
        if !onlinePresets.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("More Environments")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(VPColor.textPrimary)
                    Text("Download a room, then preview it here or choose it from Your Rooms. Adding a room doesn’t change what’s open.")
                        .font(.subheadline)
                        .foregroundStyle(VPColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                ForEach(onlinePresets) { preset in
                    onlinePresetRow(preset)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func onlinePresetRow(_ preset: CuratedEnvironmentPreset) -> some View {
        let installedAsset = installedPresetAsset(preset)
        return EnvironmentBrowserPresetRow(
            preset: preset, isInstalled: installedAsset != nil,
            isPreviewing: installedAsset.map { previewStatus(for: $0) == .active } ?? false,
            download: presetDownloads.state(for: preset.id),
            allowsActions: !appState.isResettingAllData,
            onAdd: { startPresetDownload(preset) },
            onCancel: { presetDownloads.cancel(presetID: preset.id) },
            onPreview: {
                guard let installedAsset = installedPresetAsset(preset) else { return }
                scheduleEnvironmentOperation { manager in
                    await selectEnvironment(installedAsset, using: manager)
                }
            })
    }

    private func previewStatus(for asset: EnvironmentAsset) -> EnvironmentPreviewCardStatus {
        EnvironmentPreviewRowPolicy.assetStatus(
            assetID: asset.id,
            selectedAssetID: effectiveSelectedEnvironmentAssetID,
            activeEnvironment: appState.activeEnvironment,
            isImmersiveSpaceOpen: appState.isImmersiveSpaceOpen
        )
    }

    private func environmentErrorBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(VPColor.warning)
            Text(message)
                .font(.caption)
                .foregroundStyle(VPColor.textSecondary)
                .lineLimit(3)
            Spacer(minLength: 12)
            Button("Dismiss") {
                environmentError = nil
                environmentLoadError = nil
            }
                .font(.caption)
        }
        .padding(12)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(.thinMaterial)
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(VPColor.contentPlane.opacity(EnvironmentPreviewLayoutPolicy.roomLegibilityRowOpacity))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(.white.opacity(EnvironmentPreviewLayoutPolicy.roomLegibilityStrokeOpacity), lineWidth: 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var environmentStatusTitle: String {
        if appState.isImmersiveSpaceOpen {
            if appState.activeEnvironment == .cinemaEnvironment {
                return "VPStudio Cinema is active"
            }
            if let selected = effectiveSelectedEnvironmentAsset {
                return "\(selected.name) is active"
            }
            return "Environment is active"
        }

        if let selected = effectiveSelectedEnvironmentAsset {
            return "\(selected.name) is selected"
        }

        return EnvironmentPreviewRowPolicy.appleEnvironmentSelectedTitle
    }

    private var environmentStatusDescription: String {
        if appState.isImmersiveSpaceOpen {
            if appState.activeEnvironment == .cinemaEnvironment, appState.cinemaPresentation == .preview {
                return "Look around the theater. Your seat is saved for the next movie."
            }
            return "Exit this environment to return to the app window."
        }

        if effectiveSelectedEnvironmentAssetID != nil {
            return "This is your saved app environment. Select its card to preview it."
        }

        return EnvironmentPreviewRowPolicy.appleEnvironmentSelectedBody
    }

    private var environmentStatusIconName: String {
        if appState.activeEnvironment == .cinemaEnvironment {
            return "theatermasks"
        }
        if effectiveSelectedEnvironmentAssetID != nil {
            return "mountain.2"
        }
        return "visionpro"
    }

    private var effectiveSelectedEnvironmentAssetID: String? {
        EnvironmentPreviewRowPolicy.effectiveSelectedAssetID(
            appStateSelectedID: appState.selectedEnvironmentAsset?.id,
            assets: environments
        )
    }

    private var effectiveSelectedEnvironmentAsset: EnvironmentAsset? {
        EnvironmentPreviewRowPolicy.effectiveSelectedAsset(
            appStateSelectedAsset: appState.selectedEnvironmentAsset,
            assets: environments
        )
    }

    @MainActor
    private func scheduleEnvironmentLoad() {
        guard !appState.isResettingAllData else { return }
        let manager = appState.environmentCatalogManager
        environmentLoadTask?.cancel()
        environmentLoadTask = Task { await loadEnvironments(using: manager) }
    }

    @MainActor
    private func coalescedLoadEnvironments() async {
        scheduleEnvironmentLoad()
        await environmentLoadTask?.value
    }

    @MainActor
    private func loadEnvironments(using manager: EnvironmentCatalogManager) async {
        guard !Task.isCancelled, !appState.isResettingAllData else { return }
        // Keep the confirmed gallery mounted while notifications refresh it.
        isLoading = !catalogHasLoaded && environments.isEmpty && environmentLoadError == nil
        do {
            let latestEnvironments = try await manager.fetchAssets()
            guard !Task.isCancelled, !appState.isResettingAllData else { return }
            environments = latestEnvironments
            catalogHasLoaded = true
            appState.reconcileEnvironmentSelection(withLoadedAssets: latestEnvironments)
            environmentLoadError = nil
            isLoading = false
        } catch {
            guard !Task.isCancelled, !appState.isResettingAllData else { return }
            environmentLoadError = EnvironmentErrorPresentationPolicy.displayMessage(for: error)
            isLoading = false
        }
    }

    private func installedPresetAsset(_ preset: CuratedEnvironmentPreset) -> EnvironmentAsset? {
        environments.first { environment in
            environment.sourceType == .imported
                && environment.name == preset.name
                && environment.sourceAttributionURL == preset.sourceAttributionURL
        }
    }

    @MainActor
    private func startPresetDownload(_ preset: CuratedEnvironmentPreset) {
        guard installedPresetAsset(preset) == nil else { return }
        let manager = appState.environmentCatalogManager
        presetDownloads.start(presetID: preset.id, canInstall: {
            manager === appState.environmentCatalogManager && !appState.isResettingAllData
        }, install: {
            _ = try await manager.importCuratedPreset(preset)
        }, errorMessage: {
            EnvironmentErrorPresentationPolicy.displayMessage(for: $0)
        }, onInstalled: {
            // Read the committed catalog rather than reinserting a model
            // returned by a download after a remove or reset.
            await coalescedLoadEnvironments()
        })
    }

    private func selectEnvironment(
        _ asset: EnvironmentAsset,
        using manager: EnvironmentCatalogManager
    ) async {
        if previewStatus(for: asset) == .active {
            guard await exitEnvironment() else {
                environmentError = PlayerImmersiveTransitionPolicy.transitionBusyMessage
                return
            }
            return
        }
        guard !Task.isCancelled, !appState.isResettingAllData else { return }
        environmentError = nil
        guard await ensureEnvironmentAssetExists(asset, using: manager) else { return }
        if appState.isImmersiveSpaceOpen {
            guard appState.beginImmersiveTransition() else {
                environmentError = PlayerImmersiveTransitionPolicy.transitionBusyMessage
                return
            }
            appState.stageImmersiveDismiss(reason: .switchingEnvironment)
            await dismissImmersiveSpace()
            appState.completeImmersiveDismissIfStillPending()
            guard !Task.isCancelled, !appState.isResettingAllData else { return }
        }
        let spaceID = await manager.immersiveSpaceID(for: asset)
        let outcome = await appState.performImmersiveOpen {
            guard await activateEnvironmentAsset(asset, using: manager) else {
                let access = await manager.assetAccess(for: asset)
                if access == .missing { await coalescedLoadEnvironments() }
                if !Task.isCancelled, !appState.isResettingAllData {
                    environmentError = PlayerImmersiveTransitionPolicy.activationFailureMessage(access, assetName: asset.name)
                }
                return .abandoned
            }
            guard !Task.isCancelled, !appState.isResettingAllData else { return .abandoned }
            return ImmersiveOpenOutcome(await openImmersiveSpace(id: spaceID))
        } ifNoRoomComes: {
            await closeRoomThatNeverCame(named: asset.name)
        }
        switch outcome {
        case .busy:
            environmentError = PlayerImmersiveTransitionPolicy.transitionBusyMessage
        case .systemFailure:
            environmentError = PlayerImmersiveTransitionPolicy.openFailedMessage(assetName: asset.name)
        case .opened, .userCancelled, .abandoned:
            break
        }
    }

    private func ensureEnvironmentAssetExists(
        _ asset: EnvironmentAsset,
        using manager: EnvironmentCatalogManager
    ) async -> Bool {
        let access = await manager.assetAccess(for: asset)
        guard !Task.isCancelled, !appState.isResettingAllData else { return false }
        guard let message = PlayerImmersiveTransitionPolicy.assetAccessMessage(access, assetName: asset.name) else {
            return true
        }
        if access == .missing { await coalescedLoadEnvironments() }
        guard !Task.isCancelled, !appState.isResettingAllData else { return false }
        environmentError = message
        return false
    }

    #if DEBUG && targetEnvironment(simulator)
    @MainActor
    private func exerciseEnvironmentReadRecovery() async {
        guard let assetID = FunctionalSimulatorQA.environmentReadRecoveryAssetID else { return }
        for _ in 0..<100 {
            guard !Task.isCancelled, !appState.isResettingAllData else { return }
            if let asset = environments.first(where: { $0.id == assetID && $0.sourceType == .imported }),
               appState.selectedEnvironmentAsset?.id == assetID,
               !appState.isImmersiveSpaceOpen,
               FunctionalSimulatorQA.claimEnvironmentReadRecovery() {
                let manager = appState.environmentCatalogManager
                await selectEnvironment(asset, using: manager)
                await coalescedLoadEnvironments()
                guard !Task.isCancelled,
                      environmentError == PlayerImmersiveTransitionPolicy.assetAccessMessage(.temporarilyUnavailable, assetName: asset.name),
                      appState.selectedEnvironmentAsset?.id == assetID,
                      !appState.isImmersiveSpaceOpen else { return }
                PlaybackTrace.emit("QA-ENV temporary read refusal retained selection")
                try? await Task.sleep(for: .seconds(14))
                guard !Task.isCancelled, !appState.isResettingAllData else { return }
                FunctionalSimulatorQA.restoreEnvironmentReads()
                await selectEnvironment(asset, using: manager)
                guard !Task.isCancelled, environmentError == nil,
                      appState.selectedEnvironmentAsset?.id == assetID, appState.isImmersiveSpaceOpen else { return }
                PlaybackTrace.emit("QA-ENV retried same import")
                try? await Task.sleep(for: .seconds(16))
                guard !Task.isCancelled, !appState.isResettingAllData else { return }
                if await exitEnvironment(), !appState.isImmersiveSpaceOpen, appState.selectedEnvironmentAsset?.id == assetID {
                    PlaybackTrace.emit("QA-ENV exited preview with saved selection")
                }
                return
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }
    #endif

    private func selectCinemaEnvironment(using _: EnvironmentCatalogManager) async {
        if appState.activeEnvironment == .cinemaEnvironment, appState.isImmersiveSpaceOpen {
            guard await exitEnvironment() else {
                environmentError = PlayerImmersiveTransitionPolicy.transitionBusyMessage
                return
            }
            return
        }
        if appState.isImmersiveSpaceOpen {
            guard appState.beginImmersiveTransition() else {
                environmentError = PlayerImmersiveTransitionPolicy.transitionBusyMessage
                return
            }
            appState.stageImmersiveDismiss(reason: .switchingEnvironment)
            await dismissImmersiveSpace()
            appState.completeImmersiveDismissIfStillPending()
            guard !Task.isCancelled, !appState.isResettingAllData else { return }
        }
        let outcome = await appState.performImmersiveOpen {
            ImmersiveOpenOutcome(await openImmersiveSpace(id: EnvironmentType.cinemaEnvironment.immersiveSpaceId))
        } ifNoRoomComes: {
            await closeRoomThatNeverCame(named: "Cinema")
        }
        switch outcome {
        case .busy:
            environmentError = PlayerImmersiveTransitionPolicy.transitionBusyMessage
        case .systemFailure:
            environmentError = PlayerImmersiveTransitionPolicy.openFailedMessage(assetName: "Cinema")
        case .opened, .userCancelled, .abandoned:
            break
        }
    }

    private func closeRoomThatNeverCame(named name: String) async {
        // Settled like every other closing: a room that appears while this runs is closed with it.
        let isAwaited = appState.isImmersiveTransitionInFlight
        appState.stageImmersiveDismiss(reason: .userInitiated)
        await dismissImmersiveSpace()
        appState.completeImmersiveDismissIfStillPending()
        guard isAwaited else { return }
        environmentError = PlayerImmersiveTransitionPolicy.openFailedMessage(assetName: name)
    }

    @discardableResult
    private func exitEnvironment() async -> Bool {
        guard appState.isImmersiveSpaceOpen else { return true }
        guard appState.beginImmersiveTransition() else { return false }
        appState.stageImmersiveDismiss(reason: .userInitiated)
        await dismissImmersiveSpace()
        appState.completeImmersiveDismissIfStillPending()
        guard !Task.isCancelled, !appState.isResettingAllData else { return false }
        return true
    }

    private func clearEnvironmentSelection(using manager: EnvironmentCatalogManager) async {
        if appState.isImmersiveSpaceOpen {
            guard await exitEnvironment() else {
                environmentError = PlayerImmersiveTransitionPolicy.transitionBusyMessage
                return
            }
        }
        do {
            try await manager.clearActiveAsset()
        } catch {
            guard !Task.isCancelled, !appState.isResettingAllData else { return }
            environmentError = EnvironmentErrorPresentationPolicy.displayMessage(for: error)
            return
        }
        guard !Task.isCancelled, !appState.isResettingAllData else { return }
        appState.selectedEnvironmentAsset = nil
        appState.activeEnvironment = nil
        await coalescedLoadEnvironments()
    }

    private func activateEnvironmentAsset(
        _ asset: EnvironmentAsset,
        using manager: EnvironmentCatalogManager
    ) async -> Bool {
        guard manager === appState.environmentCatalogManager else { return false }
        return await appState.activateEnvironmentAsset(asset)
    }

    private func scheduleEnvironmentOperation(
        _ operation: @escaping @MainActor (EnvironmentCatalogManager) async -> Void
    ) {
        guard !appState.isResettingAllData else { return }
        environmentError = nil
        let manager = appState.environmentCatalogManager
        environmentOperationTask?.cancel()
        environmentOperationTask = Task { @MainActor in
            guard !Task.isCancelled else { return }
            await operation(manager)
        }
    }
}
#else
struct EnvironmentsTabView: View {
    @Environment(\.vpLanguage) private var navText
    var body: some View {
        ContentUnavailableView(
            "Environments",
            systemImage: "mountain.2",
            description: Text("Environments are available on Vision Pro.")
        )
    }
}
#endif
