import SwiftUI
import UIKit

/// Whether Home stays mounted, out of sight, while another tab is in front.
///
/// A tab change replaces the browser's navigation host (`RootNavigationContentIdentity`),
/// so returning to Home rebuilt Home's whole view tree every time: about 400 ms with
/// the main thread held throughout (optimised build, simulator, 2026-12-23). Home alone
/// is kept, in a host of its own beside the shared one, and only while it sits idle at
/// its root. Every other tab is hosted and rebuilt exactly as before.
struct BrowserHomeRetention: Equatable {
    enum Host: Equatable {
        /// Home is not mounted; the next visit builds it.
        case absent
        /// Home is the selected tab.
        case inFront
        /// Home is mounted but takes no part: not drawn, pressed, focused, read out or fed artwork.
        case hidden
    }

    /// A hidden Home is let go after this long. It holds its whole tree (about 500 views
    /// and 1,200 layers on 2026-12-23: 47 to 79 MiB more on other tabs), which is worth
    /// paying while the viewer is likely to come straight back and not after that.
    static let hiddenLimit: Duration = .seconds(QARuntimeOptions.keptHomeSeconds ?? 300)

    /// False restores a rebuild on every return (`VPSTUDIO_QA_KEEP_HOME=0`, Debug builds only).
    var isEnabled: Bool
    /// The Home host has stayed mounted since Home was last in front.
    private(set) var isMounted = false

    init(isEnabled: Bool = QARuntimeOptions.keepsHomeMounted) {
        self.isEnabled = isEnabled
    }

    /// What the browser shows for Home. This is read in a view body, so it depends only
    /// on state that is already true when the selected tab changes: tabs are also changed
    /// directly (a shelf's See All, Quick Jump), with nothing running first.
    func host(selected: SidebarTab, homeIsAtRoot: Bool, isResetting: Bool) -> Host {
        if selected == .discover { return .inFront }
        return isEnabled && isMounted && homeIsAtRoot && !isResetting ? .hidden : .absent
    }

    /// Record what was shown. A Home that went absent stays absent until it is in
    /// front again, even if the reason (a route set from elsewhere, a reset) has passed.
    mutating func shown(_ host: Host) {
        isMounted = host != .absent
    }

    /// Let go of a hidden Home: memory pressure, five minutes out of sight, a film or a
    /// room starting, the window being resized, or the viewer having left while Home
    /// had something presented. A Home in front is left alone.
    mutating func release(selected: SidebarTab) {
        if selected != .discover { isMounted = false }
    }

    /// Home shows nothing but its own first page: no title page, collection, service
    /// page or watch-order story. Anything else is torn down on leaving, as before, so
    /// no pushed page goes on working out of sight.
    @MainActor
    static func homeIsAtRoot(_ state: AppState, model: DiscoverViewModel) -> Bool {
        guard state.discoverDetailRoute == nil, state.discoverCollectionDetailRoute == nil,
              state.discoverCollectionSelection == nil else { return false }
        guard let browser = model.serviceBrowser else { return true }
        return browser.screen == .home && browser.storyID == nil
    }

    /// A film is open or an immersive room is open or opening: memory matters now, and
    /// nobody is one press from Home.
    @MainActor
    static func memoryMatters(_ state: AppState) -> Bool {
        state.activePlayerSession != nil || state.isImmersiveSpaceOpen || state.isImmersiveTransitionInFlight
    }

    /// A sheet, dialog or menu is up in the window. Home's own presentations are private
    /// to its views; the window knows about all of them.
    @MainActor
    static func isPresenting(in scene: UIWindowScene?) -> Bool {
        scene?.windows.contains { $0.rootViewController?.presentedViewController != nil } ?? false
    }
}

private enum BrowserHomeIsInFrontKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// False inside a Home that is mounted but hidden behind another tab. A hidden
    /// Home gets no disappear and no new mount from SwiftUI, so Home reads this to
    /// do what it does on leaving and on returning.
    var browserHomeIsInFront: Bool {
        get { self[BrowserHomeIsInFrontKey.self] }
        set { self[BrowserHomeIsInFrontKey.self] = newValue }
    }
}

private enum BrowserPageIsShownKey: EnvironmentKey {
    static let defaultValue: Bool? = nil
}

extension EnvironmentValues {
    /// Whether this page is the one on screen, told by the browser's page host. Nil outside
    /// the host. For one turn after a press this is still true while `AppState.selectedTab`
    /// is already the next tab (`BrowserPageFollow`).
    var browserPageIsShown: Bool? {
        get { self[BrowserPageIsShownKey.self] }
        set { self[BrowserPageIsShownKey.self] = newValue }
    }
}

extension AppState {
    /// For everything a page DRAWS from being in front: it stays true until the page leaves
    /// the screen, so a press that takes a page away never changes how it looks first.
    /// What a page OPENS or navigates to asks `selectedTab`, which changes with the press.
    func isShown(_ tab: SidebarTab, page isShown: Bool?) -> Bool {
        isShown ?? (selectedTab == tab)
    }
}

/// Which tab's page is on screen: one turn behind a press, nil while no page is.
/// An object of its own, so writing it works out only the views that read it.
@MainActor @Observable
final class BrowserShownTab {
    var tab: SidebarTab?
}

/// What the main window draws over the page, by the page that is on screen.
struct BrowserShownTabReader<Content: View>: View {
    @Environment(AppState.self) private var appState
    let shown: BrowserShownTab
    @ViewBuilder let content: (SidebarTab) -> Content

    var body: some View { content(shown.tab ?? appState.selectedTab) }
}

/// The three values a hidden Home is told through its whole tree. Named so a measurement
/// can leave them out one by one (`VPSTUDIO_QA_KEEP_HOME_PLAIN`, Debug builds only).
enum BrowserHiddenHostSignal: String, CaseIterable, Sendable {
    /// `browserHomeIsInFront` and `browserPageIsShown`: Home's own leave and return work.
    case front
    /// `artworkDemandSuspended`: no artwork requests from a hidden Home.
    case artwork
    /// `disabled`: out of the focus order, no keys, controller presses or shortcuts.
    case disabled
}

/// A press is answered before the page it asks for is built. The tab bar reads the pressed
/// tab (`AppState.selectedTab`) and marks it at once; the page follows one turn later, so
/// the mark is on screen while the main thread is busy with the page. Until 2026-12-23
/// both came in one frame, and a press showed nothing for as long as the page took.
enum BrowserPageFollow {
    /// Runs `change` in the main queue's next turn, after everything the press has changed
    /// so far has been laid out and handed to the screen. The flush is what keeps the two
    /// apart: without it the page's work could still be folded into the frame with the mark.
    @MainActor static func afterTheMark(_ change: @escaping @MainActor () -> Void) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                CATransaction.flush()
                change()
            }
        }
    }

    /// The page to show: the one on screen until the change above has run. A reset of all
    /// data does not wait, or the page it replaces would be built once more, empty.
    static func page(shown: RootNavigationContentIdentity?, pressed: RootNavigationContentIdentity,
                     followsPress: Bool) -> RootNavigationContentIdentity {
        guard followsPress, let shown, shown.resetID == pressed.resetID else { return pressed }
        return shown
    }
}

/// What the browser last showed. A plain box: writing it never evaluates a view.
@MainActor
private final class BrowserShownPage {
    var page: RootNavigationContentIdentity?
    var path = NavigationPath()
}

/// The browser's tab content: Home in its own host, any other tab in the shared one.
///
/// Two hosts and never one shared between tabs: a shared host let one tab's search
/// field and pushed pages outlive it (see `RootNavigationContentIdentity`).
struct BrowserTabHosts<Home: View, Other: View>: View {
    @Environment(AppState.self) private var appState
    @Binding var rootPath: NavigationPath
    let homeModel: DiscoverViewModel
    /// Home's root, and the root of any other tab. Asked for by tab, because the page on
    /// screen is one turn behind the pressed tab (`BrowserPageFollow`).
    let home: Home
    let other: (SidebarTab) -> Other

    @State private var retention: BrowserHomeRetention
    private let hiddenLimit: Duration
    private let hiddenLeavesOut: Set<BrowserHiddenHostSignal>
    private let followsPress: Bool
    private let follow: @MainActor (@escaping @MainActor () -> Void) -> Void
    /// Told which tab's page is on screen, and nil when the browser itself leaves. For what the
    /// main window draws over the page.
    private let onShown: @MainActor (SidebarTab?) -> Void
    @State private var last = BrowserShownPage()
    /// Counts the pages that followed a press; `last` holds which page it is.
    @State private var followed = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Home pushes by item, never onto a path; this keeps its host apart from `rootPath`.
    @State private var homePath = NavigationPath()
    @State private var windowScene: UIWindowScene?
    @State private var lastSize: CGSize?

    init(rootPath: Binding<NavigationPath>, homeModel: DiscoverViewModel,
         retention: BrowserHomeRetention = BrowserHomeRetention(),
         hiddenLimit: Duration = BrowserHomeRetention.hiddenLimit,
         hiddenLeavesOut: Set<BrowserHiddenHostSignal> = QARuntimeOptions.hiddenHomeLeavesOut,
         followsPress: Bool = QARuntimeOptions.pageFollowsPress,
         follow: @escaping @MainActor (@escaping @MainActor () -> Void) -> Void = BrowserPageFollow.afterTheMark,
         onShown: @escaping @MainActor (SidebarTab?) -> Void = { _ in },
         home: Home, @ViewBuilder other: @escaping (SidebarTab) -> Other) {
        self.followsPress = followsPress
        self.follow = follow
        self.onShown = onShown
        self.hiddenLimit = hiddenLimit
        self.hiddenLeavesOut = hiddenLeavesOut
        _rootPath = rootPath
        self.homeModel = homeModel
        self.home = home
        self.other = other
        _retention = State(initialValue: retention)
    }

    var body: some View {
        let _ = followed
        let pressed = RootNavigationContentIdentity(tab: appState.selectedTab, resetID: appState.navigationResetID)
        let page = BrowserPageFollow.page(shown: last.page, pressed: pressed, followsPress: followsPress)
        // The turn between a press and its page. Nothing on screen may change in it: a route
        // or a settings page set together with the tab belongs to the page that is coming.
        let isBetween = page != pressed
        let selected = page.tab
        let host = retention.host(selected: selected,
                                  homeIsAtRoot: isBetween || BrowserHomeRetention.homeIsAtRoot(appState, model: homeModel),
                                  isResetting: appState.isResettingAllData)
        ZStack {
            if host != .absent {
                NavigationStack(path: $homePath) { home }
                    .id(RootNavigationContentIdentity(tab: .discover, resetID: page.resetID))
                    .modifier(BrowserHiddenHost(isHidden: host == .hidden, leavesOut: hiddenLeavesOut))
                    .transition(.identity)
            }
            if selected != .discover {
                NavigationStack(path: isBetween ? .constant(last.path) : $rootPath) { other(selected) }
                    .environment(\.browserPageIsShown, true)
                    .id(page)
                    // A tab arrives and leaves whole; nothing here fades, so no frame shows the bare window.
                    .transition(.identity)
            }
        }
        .background(PlayerWindowSceneAccessor(windowScene: $windowScene).frame(width: 0, height: 0))
        .onChange(of: host, initial: true) { _, now in
            retention.shown(now)
            // A Back that the page now gone still sends must not close a title the next Home shows.
            if now == .absent { appState.homeWasTakenAway() }
        }
        .onChange(of: isBetween ? last.path : rootPath, initial: true) { _, path in
            last.path = path
        }
        .onChange(of: pressed, initial: true) { _, now in
            // Already on screen: the first page, a reset, or a press taken back within the turn.
            guard page != now else { last.page = now; return }
            follow { showPressedPage() }
        }
        .onAppear { onShown(selected) }
        .onDisappear {
            onShown(nil)
            // The whole browser went with its window, Home too, and `host` did not change.
            appState.homeWasTakenAway()
        }
        .onChange(of: selected) { previous, next in
            onShown(next)
            // Home is already hidden and inert here. If it left something presented,
            // drop it: the sheet goes with its owner, and the next visit builds a
            // Home with nothing presented.
            if previous == .discover, next != .discover, BrowserHomeRetention.isPresenting(in: windowScene) {
                retention.release(selected: next)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            letGoOfHiddenHome()
        }
        // Out of sight for the whole limit: let it go. The count starts when Home is hidden,
        // runs on while the viewer moves between other tabs, and starts again after a return.
        .task(id: host) {
            guard host == .hidden else { return }
            do { try await Task.sleep(for: hiddenLimit) } catch { return }
            letGoOfHiddenHome()
        }
        // The window is being resized: a hidden Home would be laid out again at every new
        // size (measured 2026-12-23: the main thread held 0.4 to 1.0 s per resize with a
        // hidden Home, not at all without one). Let it go at the first change of size.
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            if let lastSize, lastSize != size { letGoOfHiddenHome() }
            lastSize = size
        }
        // A film or a room starting while Home is hidden: let it go. One that was already
        // running when the viewer left Home does not, or Home would never be kept in a room.
        .onChange(of: BrowserHomeRetention.memoryMatters(appState)) { _, matters in
            if matters { letGoOfHiddenHome() }
        }
    }

    /// Shows the tab that is selected now, which after several quick presses is the last one:
    /// the pages in between are never built.
    private func showPressedPage() {
        let pressed = RootNavigationContentIdentity(tab: appState.selectedTab, resetID: appState.navigationResetID)
        guard last.page != pressed else { return }
        last.page = pressed
        let motion = TabTransitionPolicy(reduceMotion:
            VPAppearanceStore.shared.preferences.motion.reducesMotion(system: reduceMotion))
        // The press's own transaction, so the page arrives exactly as it did together with it.
        withTransaction(motion.selectionTransaction) { followed &+= 1 }
    }

    /// Not a Home that is on screen, nor one the viewer has just pressed for.
    private func letGoOfHiddenHome() {
        guard last.page?.tab != .discover else { return }
        retention.release(selected: appState.selectedTab)
    }
}

/// Everything that takes a mounted view out of play, without changing its identity.
private struct BrowserHiddenHost: ViewModifier {
    let isHidden: Bool
    /// Empty except in a measurement. It never changes while the app runs, so the
    /// branches it picks below never change a view's identity.
    let leavesOut: Set<BrowserHiddenHostSignal>

    func body(content: Content) -> some View {
        content
            .told(!leavesOut.contains(.front)) {
                $0.environment(\.browserHomeIsInFront, !isHidden).environment(\.browserPageIsShown, !isHidden)
            }
            // The player's cover already sets this; never clear it from here.
            .told(!leavesOut.contains(.artwork)) {
                $0.transformEnvironment(\.artworkDemandSuspended) { $0 = $0 || isHidden }
            }
            // Disabled controls leave the focus order and take no key, controller or shortcut.
            .told(!leavesOut.contains(.disabled)) { $0.disabled(isHidden) }
            .opacity(isHidden ? 0 : 1)
            .allowsHitTesting(!isHidden)
            .accessibilityHidden(isHidden)
            // Hiding and showing are never animated, whatever transaction the tab
            // change arrived in: the first frame after the press shows Home whole.
            // A fade would show the bare window, because the other tab leaves at once.
            .animation(nil, value: isHidden)
    }
}

private extension View {
    /// Applies one value, or leaves the modifier out altogether: writing an unchanged
    /// value into the environment could itself reach the tree.
    @ViewBuilder func told(_ sent: Bool, _ tell: (Self) -> some View) -> some View {
        if sent { tell(self) } else { self }
    }
}
