import SwiftUI

/// Walking the rail never selects a tab. Only Open commits a destination, using
/// the same guard and list routing as Quick Jump.
struct NavigationTour: Equatable {
    enum Stop: Equatable {
        case home, search, watchlist, settings

        init?(_ tab: SidebarTab) {
            switch tab {
            case .discover: self = .home
            case .search: self = .search
            case .library: self = .watchlist
            case .settings: self = .settings
            default: return nil
            }
        }

        var tab: SidebarTab {
            switch self {
            case .home: .discover
            case .search: .search
            case .watchlist: .library
            case .settings: .settings
            }
        }

        var explanation: String {
            switch self {
            case .home: "Pick up a movie or the latest episode in Continue Watching."
            case .search: "Add an episode to a title, like “Severance S2E4”, to find it in the guide."
            case .watchlist: "Watchlist keeps the titles you’ve saved for later. Find it in Library."
            case .settings: "Choose your player, captions and theme. Press and hold Settings to replay the tour."
            }
        }

        var destination: QuickJump {
            self == .watchlist ? .list(.watchlist) : .tab(tab)
        }
    }

    enum Action { case back, next, close, open }

    private let id = UUID()
    private let origin: QuickJumpOrigin
    let stops: [Stop]
    private(set) var index = 0
    var stop: Stop { stops[index] }
    var isLast: Bool { index == stops.count - 1 }

    init(origin: QuickJumpOrigin, preferences: VPNavigationPreferences) {
        self.origin = origin
        stops = Self.itinerary(preferences)
    }

    private static func itinerary(_ preferences: VPNavigationPreferences) -> [Stop] {
        // Settings is always present, even with every optional destination hidden.
        preferences.mainTabs.compactMap(Stop.init) + [.settings]
    }

    func isCurrent(_ current: QuickJumpOrigin?, preferences: VPNavigationPreferences) -> Bool {
        origin == current && stops == Self.itinerary(preferences)
    }

    @MainActor
    func applying(_ action: Action, current: QuickJumpOrigin?, state: AppState,
                  preferences: VPNavigationPreferences,
                  navigate: (SidebarTab, SettingsDestination?) -> Void) -> Self? {
        guard isCurrent(current, preferences: preferences) else { return nil }
        var next = self
        switch action {
        case .back: next.index = max(0, index - 1)
        case .next:
            guard !isLast else { return nil }
            next.index += 1
        case .close: return nil
        case .open:
            origin.perform(stop.destination, in: state, preferences: preferences, navigate: navigate)
            return nil
        }
        return next
    }
}

extension EnvironmentValues {
    @Entry var navigationTourTarget: SidebarTab? = nil
}

/// A non-interactive outline on the actual button, not another selected tab
/// or a copy of the dock inside the browser window.
struct NavigationSpotlight: ViewModifier {
    let tab: SidebarTab
    /// The tab tile's corner, so the outline follows the tile in every corner look.
    var radius: CGFloat?
    @Environment(\.navigationTourTarget) private var target

    func body(content: Content) -> some View {
        content.overlay {
            if target == tab {
                // A 2.5 pt line centred 1.5 pt inside the tile's edge.
                VPPillShape(radius: radius).inset(by: 0.25)
                    .strokeBorder(VPColor.textPrimary, lineWidth: 2.5)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

enum NavigationRailLayout {
    case fitting, pinned, shared

    init(content: CGFloat, viewport: CGFloat, widest: CGFloat) {
        if content <= viewport { self = .fitting }
        else if viewport >= widest { self = .pinned }
        else { self = .shared }
    }
}

/// The viewport may exclude pinned controls. Do not scroll a pinned target or
/// let a normal selection update fight the tour while it is in progress.
struct NavigationRailScroll<Content: View>: View {
    let axis: Axis
    let length: CGFloat
    let tabs: [SidebarTab]
    let selected: SidebarTab
    let contentLength: CGFloat
    @ViewBuilder var content: () -> Content
    @Environment(\.navigationTourTarget) private var target

    private struct Position: Equatable {
        let tab: SidebarTab?
        let tabs: [SidebarTab]
        let length: CGFloat
        let contentLength: CGFloat
    }

    var body: some View {
        let destination = target ?? selected
        let position = Position(tab: tabs.contains(destination) ? destination : nil,
                                tabs: tabs, length: length, contentLength: contentLength)
        ScrollViewReader { proxy in
            ScrollView(axis == .vertical ? .vertical : .horizontal) { content() }
                .scrollIndicators(.hidden)
                .frame(width: axis == .horizontal ? length : nil, height: axis == .vertical ? length : nil)
                .onChange(of: position, initial: true) { _, next in
                    if let tab = next.tab { proxy.scrollTo(tab, anchor: .center) }
                }
        }
    }
}

/// Keep the controls in one place near the active ornament. Only the outline
/// moves; following each stop should not require chasing the Next button.
struct NavigationTourCard: View {
    @Environment(\.vpLanguage) private var navText
    let tour: NavigationTour
    let act: (NavigationTour.Action) -> Void
    @AccessibilityFocusState private var reading: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.snug) {
            HStack(spacing: VPSpace.tight) {
                ViewThatFits(in: .horizontal) {
                    Label(navText.title(tour.stop.tab), systemImage: tour.stop.tab.icon)
                        .fixedSize(horizontal: true, vertical: true)
                    Text(navText.title(tour.stop.tab)).fixedSize(horizontal: false, vertical: true)
                }
                .font(.title2.bold())
                .foregroundStyle(VPColor.textPrimary)
                .accessibilityAddTraits(.isHeader)
                .accessibilityLabel("\(navText.title(tour.stop.tab)), \(navText.step) \(tour.index + 1) / \(tour.stops.count)")
                .accessibilityFocused($reading, equals: tour.index)
                Spacer(minLength: 0)
                Button(navText.close, systemImage: "xmark") { act(.close) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(VPButtonStyle(kind: .icon))
                    .keyboardShortcut(.cancelAction)
            }
            ViewThatFits(in: .vertical) {
                lesson.fixedSize(horizontal: false, vertical: true)
                ScrollView { lesson.padding(.bottom, VPSpace.tight) }
                    .scrollBounceBehavior(.basedOnSize)
                    .id(tour.index)
            }
            HStack(spacing: VPSpace.snug) {
                if tour.stops.count > 1 {
                    Button(navText.previous, systemImage: "chevron.backward") { act(.back) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(VPButtonStyle(kind: .icon))
                        .keyboardShortcut(navText.direction == .rightToLeft ? .rightArrow : .leftArrow, modifiers: [])
                        .disabled(tour.index == 0)
                        .opacity(tour.index == 0 ? 0 : 1)
                        .accessibilityHidden(tour.index == 0)
                }
                Spacer(minLength: 0)
                if tour.stops.count > 1 {
                    HStack(spacing: 6) {
                        ForEach(tour.stops.indices, id: \.self) { index in
                            Capsule()
                                .fill(VPColor.textPrimary.opacity(index == tour.index ? 1 : 0.32))
                                .frame(width: index == tour.index ? 22 : 7, height: 7)
                        }
                    }
                    .accessibilityHidden(true)
                    Spacer(minLength: 0)
                }
                Button { act(.next) } label: {
                    ViewThatFits(in: .horizontal) {
                        Text(tour.isLast ? navText.done : navText.next).fixedSize()
                        Image(systemName: tour.isLast ? "checkmark" : "chevron.forward")
                    }
                }
                .accessibilityLabel(tour.isLast ? navText.done : navText.next)
                .buttonStyle(VPButtonStyle(kind: .primary))
                .keyboardShortcut(navText.direction == .rightToLeft ? .leftArrow : .rightArrow, modifiers: [])
            }
        }
        .padding(VPSpace.roomy)
        .background(VPColor.abyss, in: RoundedRectangle(cornerRadius: VPRadius.surface))
        .overlay { RoundedRectangle(cornerRadius: VPRadius.surface).strokeBorder(VPColor.specularBright) }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { act(.close) }
        .onChange(of: tour.index, initial: true) { reading = tour.index }
    }

    private var lesson: some View {
        let stop = tour.stop
        return VStack(alignment: .leading, spacing: VPSpace.normal) {
            Text(navText.lesson(stop))
                .font(.body)
                .foregroundStyle(VPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Button { act(.open) } label: {
                HStack {
                    Text(navText.open(stop.destination.title(in: navText)))
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Image(systemName: "arrow.up.right").accessibilityHidden(true)
                }
            }
            .buttonStyle(VPButtonStyle(kind: .secondary))
        }
    }
}
