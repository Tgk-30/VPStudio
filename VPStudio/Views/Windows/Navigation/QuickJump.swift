import SwiftUI

enum QuickJump: Hashable {
    case tab(SidebarTab)
    case list(UserLibraryEntry.ListType)
    case catalog(String)
    case setting(SettingsDestination)
    case playback(PlaybackSettingsRoute)
    case theme(VPInterfaceTheme)
    case setup
    case welcome
    case tour
    case shortcuts

    var title: String {
        switch self {
        case .tab(let tab): tab.navigationTitle
        case .list(let list): list.displayName
        case .catalog(let text): "Search for “\(text)”"
        case .setting(let destination): destination.title
        case .playback(let route): route.title
        case .theme(let theme): theme.title
        case .setup: "Run Guided Setup"
        case .welcome: "Getting Started"
        case .tour: "Navigation Tour"
        case .shortcuts: "Keyboard Shortcuts"
        }
    }

    func title(in language: NavigationLanguage) -> String {
        switch self {
        case .tab(let tab): language.title(tab)
        case .list(let list): language.list(list)
        case .catalog(let text): language.search(text)
        case .tour: language.tour
        default: title
        }
    }

    func section(in language: NavigationLanguage) -> String {
        switch self {
        case .tab: language.goTo
        case .list: language.title(.library)
        case .setting, .playback: language.title(.settings)
        case .catalog: language.movies
        case .theme: section
        default: language.help
        }
    }

    var symbol: String {
        switch self {
        case .tab(let tab): tab.icon
        case .list(.watchlist): "bookmark"
        case .list(.favorites): "heart"
        case .list(.history): "clock.arrow.circlepath"
        case .catalog: "magnifyingglass"
        case .setting(let destination): destination.icon
        case .playback(let route): route.symbol
        case .theme: "paintpalette"
        case .setup: "wand.and.stars"
        case .welcome: "book"
        case .tour: "location.viewfinder"
        case .shortcuts: "keyboard"
        }
    }

    var section: String {
        switch self {
        case .tab: "Go to"
        case .list: "Library"
        case .catalog: "Movies & TV"
        case .setting, .playback: "Settings"
        case .theme: "Theme"
        case .setup, .welcome, .tour, .shortcuts: "Help"
        }
    }

    private var keywords: String {
        switch self {
        case .tab(.discover): "discover"
        case .tab(.search): "explore"
        case .tab(.downloads): "offline saved"
        case .tab(.calendar): "releases schedule"
        case .tab(.settings): "simple advanced experience mode"
        case .list(.favorites): "favourites"
        case .list(.history): "recent watched continue watching"
        case .setting(.player): "player video avplayer ksplayer"
        case .setting(.subtitles): "captions"
        case .theme(.warm): "appearance sunset"
        case .theme: "appearance"
        case .setup: "wizard onboarding configure get started"
        case .welcome: "welcome tour guide walkthrough help onboarding"
        case .tour: "highlight tabs spotlight walkthrough sidebar dock"
        case .shortcuts: "hotkeys keys"
        default: ""
        }
    }

    private func matches(_ text: String, language: NavigationLanguage) -> Bool {
        if self == .tab(.settings), language.matchesLanguage(text) { return true }
        let haystack = "\(section) \(title) \(keywords) \(section(in: language)) \(title(in: language))"
        return text.split(whereSeparator: \.isWhitespace).allSatisfy { word in
            if haystack.localizedStandardContains(String(word)) { return true }
            if case .setting(let destination) = self { return destination.matches(word.lowercased()) }
            return false
        }
    }

    static func results(_ query: String, preferences saved: VPNavigationPreferences, canSaveTheme: Bool,
                        experience: BrowsingExperience = .advanced, language: NavigationLanguage = .english,
                        offersSimklCleanup: Bool = false) -> [Self] {
        let preferences = experience.navigation(saved)
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var items: [Self] = []
        for tab in preferences.bottomTabs + [.settings] {
            items.append(.tab(tab))
            if tab == .library { items += UserLibraryEntry.ListType.libraryTopTabs.map(Self.list) }
        }
        items += [.tour, .welcome, .shortcuts, .setup]
        if canSaveTheme { items += VPInterfaceTheme.allCases.map(Self.theme) }
        items += SettingsNavigationCatalog.destinations(includingDebugOnly: false)
            .filter { $0 != .resetData && ($0 != .simkl || offersSimklCleanup) && experience.allows($0) }
            .map(Self.setting)
        guard !text.isEmpty else { return items }

        var matches = items.filter { $0.matches(text, language: language) }
        if let route = PlaybackSettingsRoute.match(text), experience.allows(.player) {
            matches.removeAll { $0 == .setting(.player) }
            // Resolve the whole phrase even on the default page. "Subtitles"
            // alone belongs to Languages; "Show Subtitles" is a Watching toggle.
            let firstSetting = matches.firstIndex {
                if case .setting = $0 { return true }
                return false
            }
            let command: Self = route == .page(.watching) ? .setting(.player) : .playback(route)
            matches.insert(command, at: firstSetting ?? matches.endIndex)
        }
        // A title can also be a command ("Home"). Never make the viewer
        // change the spelling of a title to reach the catalog.
        return (preferences.isVisible(.search) ? [.catalog(text)] : []) + matches
    }

    static func move(_ selection: Self?, by step: Int, in rows: [Self]) -> Self? {
        guard !rows.isEmpty else { return nil }
        let index = selection.flatMap { rows.firstIndex(of: $0) } ?? 0
        return rows[(index + step % rows.count + rows.count) % rows.count]
    }

    func applyTheme(to appearance: VPAppearanceStore) -> Bool {
        guard case .theme(let theme) = self else { return false }
        return appearance.update { $0.theme = theme }
    }
}

/// Keep a command local to the presentation that offered it. A delayed
/// sheet dismissal must not switch tabs after reset, launch or a profile change.
struct QuickJumpOrigin: Equatable {
    private let revision: UInt64
    private let generation: UInt64
    private let reset: UUID

    @MainActor
    init?(_ state: AppState) {
        guard !state.isBootstrapping, !state.isResettingAllData, !state.isShowingSetup,
              !state.isSwitchingYAWFViewingProfile, state.activePlayerSession == nil,
              !state.isPlayerSessionClosing(nil), !state.isMainWindowSuppressedForPlayer,
              state.presentableEpisodeSourceSelection == nil else { return nil }
        revision = state.browserNavigationRevision
        generation = state.dataMutationGeneration
        reset = state.navigationResetID
    }

    @MainActor
    @discardableResult
    func perform(_ command: QuickJump, in state: AppState, preferences saved: VPNavigationPreferences,
                 experience: BrowsingExperience = .advanced, offersSimklCleanup: Bool = false,
                 openPlayback: ((PlaybackSettingsRoute) -> Void)? = nil,
                 navigate: (SidebarTab, SettingsDestination?) -> Void) -> Bool {
        guard self == QuickJumpOrigin(state) else { return false }
        let preferences = experience.navigation(saved)
        switch command {
        case .tab(let tab):
            guard preferences.isVisible(tab) else { return false }
            navigate(tab, nil)
        case .list(let list):
            guard preferences.isVisible(.library) else { return false }
            state.libraryDetailSelection = nil
            state.libraryActiveList = list
            navigate(.library, nil)
        case .catalog(let text):
            guard preferences.isVisible(.search), state.searchViewModel.prepareQuickJump(text) else { return false }
            state.searchDetailSelection = nil
            navigate(.search, nil)
        case .playback(let route):
            guard experience.allows(.player), let openPlayback else { return false }
            openPlayback(route)
        case .setting(let destination):
            guard destination != .resetData, destination != .simkl || offersSimklCleanup, experience.allows(destination),
                  SettingsNavigationCatalog.destinations(includingDebugOnly: false).contains(destination) else { return false }
            navigate(.settings, destination)
        case .setup:
            state.isShowingSetup = true
        case .theme, .welcome, .shortcuts, .tour:
            return false // Handled by the presenting browser.
        }
        return true
    }
}

// Keep one trigger per browser. A closure in the root environment would
// invalidate both navigation ornaments on unrelated browser updates.
@MainActor @Observable
final class QuickJumpRequest {
    enum Intent: Equatable {
        case quickJump, startTour, openStop(NavigationTour)
    }

    private(set) var id = UUID()
    private(set) var intent = Intent.quickJump
    var tour: NavigationTour?
    // The Settings root owns this decision. Don't look up accounts in
    // navigation, or show a cleanup action before its status is known.
    var offersSimklCleanup = false

    private func send(_ intent: Intent) {
        self.intent = intent
        id = UUID()
    }

    func open() { send(.quickJump) }
    func startTour() { send(.startTour) }

    /// Pressing the outlined control does the same thing as Open in the
    /// card. An unrelated tab dismisses the tour and keeps its usual action.
    func handles(_ tab: SidebarTab) -> Bool {
        guard let tour else { return false }
        guard tour.stop.tab == tab else {
            self.tour = nil
            return false
        }
        send(.openStop(tour))
        return true
    }
}

struct QuickJumpMenu: ViewModifier {
    @Environment(\.vpLanguage) private var navText
    @Environment(QuickJumpRequest.self) private var request: QuickJumpRequest?

    func body(content: Content) -> some View {
        if let request {
            content
                .contextMenu {
                    Button(navText.quickJump, systemImage: "command", action: request.open)
                    Button(navText.tour, systemImage: QuickJump.tour.symbol, action: request.startTour)
                }
                .accessibilityAction(named: Text(navText.quickJump)) { request.open() }
                .accessibilityAction(named: Text(navText.tour)) { request.startTour() }
        } else {
            content
        }
    }
}

enum QuickJumpSettingsTarget {
    case destination(SettingsDestination)
    case playback(PlaybackSettingsRoute)

    func push(into path: inout NavigationPath) {
        switch self {
        case .destination(let destination): path.append(destination)
        case .playback(let route): path.append(route)
        }
    }
}

struct QuickJumpHost: ViewModifier {
    @Environment(\.browsingExperience) private var experience
    let browserReady: Bool
    let layout: NavigationLayout
    let navigate: (SidebarTab, QuickJumpSettingsTarget?) -> Void
    @Environment(AppState.self) private var state
    @Environment(\.scenePhase) private var phase
    @State private var request = QuickJumpRequest()
    @State private var presented = false
    @State private var origin: QuickJumpOrigin?
    @State private var pending: QuickJump?
    @State private var tour: NavigationTour?

    private var current: QuickJumpOrigin? {
        browserReady && phase == .active ? QuickJumpOrigin(state) : nil
    }

    private func open() {
        guard let current, origin == nil else { return }
        request.tour = nil
        origin = current
        presented = true
    }

    private func finish() {
        defer { pending = nil; origin = nil }
        guard let origin, origin == current, let pending else { return }
        if pending == .tour {
            request.tour = NavigationTour(origin: origin, preferences: experience.navigation(VPNavigationStore.shared.preferences))
        } else {
            origin.perform(pending, in: state, preferences: VPNavigationStore.shared.preferences,
                           experience: experience, offersSimklCleanup: request.offersSimklCleanup,
                           openPlayback: { navigate(.settings, .playback($0)) },
                           navigate: navigateToTab)
        }
    }

    private func navigateToTab(_ tab: SidebarTab, _ destination: SettingsDestination?) {
        navigate(tab, destination.map(QuickJumpSettingsTarget.destination))
    }

    private func handle(_ action: NavigationTour.Action, in tour: NavigationTour) {
        guard request.tour == tour else { return }
        request.tour = tour.applying(action, current: current, state: state,
                                     preferences: experience.navigation(VPNavigationStore.shared.preferences), navigate: navigateToTab)
    }

    func body(content: Content) -> some View {
        let preferences = experience.navigation(VPNavigationStore.shared.preferences)
        let active = request.tour.flatMap { $0.isCurrent(current, preferences: preferences) ? $0 : nil }
        content
            .environment(request)
            .environment(\.navigationTourTarget, active?.stop.tab)
            .overlay {
                if active != nil {
                    Color.black.opacity(0.32)
                        .onTapGesture { request.tour = nil }
                        .accessibilityHidden(true)
                }
            }
            .overlay(alignment: layout == .leftSidebar ? .leading : .bottom) {
                if let active {
                    NavigationTourCard(tour: active) { handle($0, in: active) }
                        .frame(maxWidth: 462)
                        .padding(VPSpace.normal)
                        .shadow(color: .black.opacity(0.32), radius: 16, y: 6)
                }
            }
            .onChange(of: request.id) { _, _ in
                switch request.intent {
                case .quickJump: open()
                case .startTour:
                    if let current, origin == nil {
                        request.tour = NavigationTour(origin: current, preferences: preferences)
                    }
                case .openStop(let tour):
                    handle(.open, in: tour)
                }
            }
            .onChange(of: active) { _, next in
                if next == nil { request.tour = nil }
            }
            .background {
                if current != nil, origin == nil {
                    QuickJumpKeys(action: open)
                }
            }
            .sheet(isPresented: $presented, onDismiss: finish) {
                QuickJumpSheet(offersSimklCleanup: request.offersSimklCleanup) { command in
                    guard presented, let origin, origin == current else { return false }
                    if case .theme = command {
                        guard command.applyTheme(to: .shared) else { return false }
                    } else {
                        pending = command
                    }
                    presented = false
                    return true
                }
                // Sheet glass takes the color of what is behind it, so keep light text on it.
                .modifier(VPCinematicAppearanceModifier())
                .modifier(VPBrowserAppearanceModifier())
            }
            .onChange(of: current) { _, next in
                if let origin, origin != next {
                    pending = nil
                    presented = false
                }
            }
    }
}

private struct QuickJumpKeys: View {
    @Environment(\.vpLanguage) private var navText
    let action: () -> Void

    var body: some View {
        // Register shortcuts in the owning window, not in the player or an
        // auto-hidden ornament. Settings also exposes a visible button.
        ZStack {
            Button(navText.quickJump, action: action).keyboardShortcut("k", modifiers: .command)
            Button(navText.quickJump, action: action).keyboardShortcut("k", modifiers: .control)
        }
        .frame(width: 0, height: 0).clipped().allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct QuickJumpSheet: View {
    @Environment(\.vpLanguage) private var navText
    var offersSimklCleanup = false
    let activate: (QuickJump) -> Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.browsingExperience) private var experience
    @FocusState private var focused: Bool
    @State private var query = ""
    @State private var selected: QuickJump?
    @State private var help: QuickJump?
    @State private var failed = false
    @AppStorage(PlayerControlPreferences.storageKey) private var controls = Data()

    private var rows: [QuickJump] {
        QuickJump.results(query, preferences: VPNavigationStore.shared.preferences, canSaveTheme: VPAppearanceStore.shared.canSave,
                          experience: experience, language: navText, offersSimklCleanup: offersSimklCleanup)
    }

    /// The highlighted row.
    private func active(in rows: [QuickJump]) -> QuickJump? {
        selected.flatMap { rows.contains($0) ? $0 : nil } ?? rows.first
    }

    private func choose(_ command: QuickJump) {
        if command == .shortcuts || command == .welcome {
            focused = false
            help = command
        } else if !activate(command) {
            failed = true
        }
    }

    var body: some View {
        let appearance = VPAppearanceStore.shared
        let rows = self.rows
        let active = self.active(in: rows)
        NavigationStack {
            VStack(spacing: VPSpace.tight) {
                if help == .welcome {
                    QuickJumpWelcome(choose: choose, done: { dismiss() })
                } else if help == .shortcuts {
                    ScrollView {
                        QuickJumpGuide(configuration: PlayerControlPreferences.decode(controls).keyboardConfiguration)
                            .padding(VPSpace.normal)
                    }
                } else {
                    TextField(navText.quickPrompt, text: $query)
                        .textFieldStyle(.roundedBorder)
                        .disableAutomaticTextEntryAdjustments()
                        .accessibilityLabel(navText.quickJump)
                        .accessibilityHint("Use the arrow keys to choose a result and Return to open it.")
                        .focused($focused)
                        .onChange(of: query) { _, _ in selected = nil }
                        // Asked again here: the field keeps the action it was given before the arrows moved the highlight.
                        .onSubmit { if let row = self.active(in: self.rows) { choose(row) } }
                        .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { key in
                            guard key.modifiers.intersection([.command, .option, .control, .shift]).isEmpty else { return .ignored }
                            selected = QuickJump.move(self.active(in: self.rows), by: key.key == .upArrow ? -1 : 1, in: self.rows)
                            return .handled
                        }
                        .padding(.horizontal, VPSpace.normal)
                    ScrollViewReader { proxy in
                        ScrollView {
                            QuickJumpRows(rows: rows, active: active, appearance: appearance.preferences, choose: choose)
                                .padding(VPSpace.normal)
                        }
                        .onChange(of: active) { _, next in
                            if let next { proxy.scrollTo(next) }
                        }
                    }
                }
            }
            .navigationTitle(help?.title(in: navText) ?? navText.quickJump)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    VPDismissButton(help == nil ? navText.cancel : navText.back) { dismiss in
                        if help != nil { help = nil; focused = true } else { dismiss() }
                    }.buttonStyle(VPBarButtonStyle(isText: true))
                    .keyboardShortcut(.cancelAction)
                }
                if help == nil {
                    ToolbarItemGroup(placement: .primaryAction) {
                        Button("Getting Started", systemImage: "questionmark.circle") { choose(.welcome) }.buttonStyle(VPBarButtonStyle()).foregroundStyle(.white)
                            .labelStyle(.iconOnly)
                        Button("Keyboard Shortcuts", systemImage: "keyboard") { choose(.shortcuts) }.buttonStyle(VPBarButtonStyle()).foregroundStyle(.white)
                            .labelStyle(.iconOnly)
                    }
                }
            }
        }
        .frame(idealWidth: 620, idealHeight: 600)
        .background { QuickJumpKeys { dismiss() } }
        .onAppear { focused = true }
        .alert("Couldn’t Apply This Change", isPresented: $failed) {
            Button("OK", role: .cancel) {}
        }
    }
}

struct QuickJumpRows: View {
    @Environment(\.vpLanguage) private var navText
    let rows: [QuickJump]
    let active: QuickJump?
    let appearance: VPAppearancePreferences
    let choose: (QuickJump) -> Void
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        VStack(spacing: VPSpace.micro) {
            if rows.isEmpty {
                Text("No matching actions. Search is hidden in Navigation settings.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding()
            }
            ForEach(rows, id: \.self) { row in
                let currentTheme = row == .theme(appearance.theme)
                let selected = active == row
                Button { choose(row) } label: {
                    HStack(spacing: VPSpace.normal) {
                        icon(for: row).accessibilityHidden(true)
                        let flow = textSize.isAccessibilitySize
                            ? AnyLayout(VStackLayout(alignment: .leading, spacing: VPSpace.micro))
                            : AnyLayout(HStackLayout(spacing: VPSpace.snug))
                        flow {
                            Text(row.title(in: navText))
                                .font(.body.weight(.medium))
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            switch row {
                            case .tab, .catalog:
                                EmptyView()
                            default:
                                Text(currentTheme ? "Current theme" : row.section(in: navText))
                                    .font(.callout).foregroundStyle(.primary.opacity(0.78))
                                    .fixedSize(horizontal: !textSize.isAccessibilitySize, vertical: true)
                            }
                        }
                        if currentTheme || selected {
                            Image(systemName: currentTheme ? "checkmark" : "return")
                                .font(.callout.weight(.semibold)).accessibilityHidden(true)
                        }
                    }
                    .padding(.horizontal, VPSpace.normal)
                    .padding(.vertical, VPSpace.snug)
                    .frame(minHeight: VPSpace.minTapTarget)
                    .background(.primary.opacity(selected ? 0.12 : 0), in: RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(row.section(in: navText)), \(row.title(in: navText))")
                .accessibilityValue(currentTheme ? "Current theme" : "")
                .accessibilityAddTraits(selected ? .isSelected : [])
                #if os(visionOS)
                .hoverEffect(.highlight)
                #endif
            }
        }
    }

    @ViewBuilder
    private func icon(for row: QuickJump) -> some View {
        if case .theme(let theme) = row {
            swatch(theme)
        } else {
            Image(systemName: row.symbol).frame(minWidth: 26)
        }
    }

    private func swatch(_ theme: VPInterfaceTheme) -> some View {
        var sample = appearance
        sample.theme = theme
        let palette = VPColor.appearanceSample(for: sample)
        return RoundedRectangle(cornerRadius: VPRadius.tag, style: .continuous)
            .fill(LinearGradient(colors: [palette.canvas, palette.panel], startPoint: .top, endPoint: .bottom))
            .overlay(alignment: .bottomLeading) {
                Capsule().fill(palette.accent).frame(width: 18, height: 5).padding(6)
            }
            .overlay { RoundedRectangle(cornerRadius: VPRadius.tag, style: .continuous).strokeBorder(.primary.opacity(0.28)) }
            .frame(width: 36, height: 30)
    }
}

struct QuickJumpGuide: View {
    let configuration: PlayerKeyboardConfiguration

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.normal) {
            Label("Browser", systemImage: "command").font(.headline).accessibilityAddTraits(.isHeader)
            Text("Command-K or Control-K opens and closes Quick Jump. You can also press and hold Settings.")
            Text("Use the up and down arrows to choose a result, Return to open it, and Escape to go back.")
            Text("In Navigation Tour, use the left and right arrows to move between tabs. Escape ends the tour.")
            PlayerKeyboardGuideContent(configuration: configuration)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
