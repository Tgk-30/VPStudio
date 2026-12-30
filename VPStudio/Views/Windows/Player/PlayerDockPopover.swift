import SwiftUI

/// The player dock's own coordinate space. A dock menu opens above the dock's top
/// edge (its scrubber row), never over the dock (acceptance on candidate 66, J43–J44).
enum PlayerDockSpace {
    static let name = "player.dock"
    /// Gap between the dock's top edge and the panel's arrow.
    static let gap: CGFloat = 8

    /// The anchor that puts a popover's arrow `gap` points above the dock's top, at the
    /// source's horizontal position. `sourceFrame` is the source in the dock's space.
    static func placement(_ base: VPPopoverPlacement, sourceFrame: CGRect) -> VPPopoverPlacement {
        guard sourceFrame.height > 0, sourceFrame.minY.isFinite, sourceFrame.minY >= 0 else { return base }
        let y = -(sourceFrame.minY + gap) / sourceFrame.height
        return VPPopoverPlacement(anchor: .point(UnitPoint(x: base.unitX, y: y)), arrowEdge: .bottom, unitX: base.unitX)
    }
}

extension EnvironmentValues {
    /// True inside the dock, where `PlayerDockSpace.name` names the dock's frame.
    @Entry var isInPlayerDock = false
    /// True for the dock drawn over the picture inside the player window: its menus are
    /// panels the app draws in the window (`playerDockPanelLayer()`), not system popovers.
    /// A popover from the dock was sized by the system in both directions and cut the
    /// Tools columns (acceptance on candidate 68). The detached ornament dock keeps popovers.
    @Entry var playerDockPanelsInWindow = false
    /// True in the detached dock below the picture (an ornament). Its menu buttons set the same
    /// state as before but present nothing: the window draws their panels from a relay of the
    /// same menus along its bottom edge (`PlayerDockRelayGeometry`, candidate 68 decision).
    @Entry var playerDockPanelsRelayed = false
    /// Names a dock menu ("tools", "speed", "subtitles", "details") in both the detached dock
    /// and the window's relay, so the relay can sit at the dock button's x.
    @Entry var playerDockRelayKey: String? = nil
    @Entry var playerDockRelayGeometry: PlayerDockRelayGeometry? = nil
    /// True inside a dock panel drawn in the window (set by the panel layer).
    @Entry var isPlayerDockPanel = false
    /// The tallest the open panel may be (set by the panel layer: dock top − gap − caption band).
    @Entry var playerDockPanelMaxHeight: CGFloat? = nil
    /// Tools rows drop to 52 pt and the panel's padding tightens when the full height still
    /// can't hold every row at the standard size (batch 7).
    @Entry var playerToolsCompact = false
    /// A stacked panel's upper and lower margins are halved, because that alone makes it fit.
    @Entry var playerPanelTightMargins = false
}

/// Where the detached dock's menu buttons sit, as an offset of each button's centre from the
/// dock's centre. The ornament is centred under the window, so the window maps a button to
/// x = window width / 2 + offset.
@MainActor @Observable
final class PlayerDockRelayGeometry {
    var centreOffsets: [String: CGFloat] = [:]

    func windowX(for key: String, windowWidth: CGFloat) -> CGFloat {
        windowWidth / 2 + (centreOffsets[key] ?? 0)
    }
}

extension View {
    /// Marks this view as the dock: its frame is the space dock menus anchor against.
    func playerDockSpace() -> some View {
        coordinateSpace(.named(PlayerDockSpace.name)).environment(\.isInPlayerDock, true)
            .transformAnchorPreference(key: PlayerDockPanelKey.self, value: .bounds) { state, anchor in
                state.dock = anchor
            }
    }

    /// Draws the open dock menu, if any, as a panel inside this view (the player window's
    /// controls layer), above the dock's top edge at its button's horizontal position.
    /// `captionBand`: the room kept free at the window's top for the subtitle line. No panel's
    /// frame may reach into it; a panel gets the height that is left and scrolls inside it
    /// (batch 7: enforced here, where panels are placed, not by each menu).
    func playerDockPanelLayer(gap: CGFloat = PlayerDockSpace.gap, captionBand: CGFloat = 0) -> some View {
        overlayPreferenceValue(PlayerDockPanelKey.self) { state in
            PlayerDockPanelLayer(state: state, gap: gap, captionBand: captionBand)
        }
    }

    /// The dock's own surface (PlayerTransportDeck): a dock panel is the same layer.
    /// `systemGlass`: the panel is a NavigationStack, which draws its own glass on visionOS with
    /// a larger corner than this surface. Nothing of ours is drawn behind that glass, or the
    /// dark fill shows as black slivers between the two corners (candidate 76, journey J79).
    @ViewBuilder
    func playerDockPanelSurface(systemGlass: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: PlayerDockPanelPlacement.cornerRadius, style: .continuous)
        if systemGlass {
            // The clip still rounds a page's own dark fill (the subtitle pages). The glass draws a light
            // rim at its own larger corner, which stood inside the panel's corner as a second outline
            // (candidate 93): the page's colour covers it, and the panel gets the dock's rim.
            // The cover goes into the one layer and the clip stands directly on it. With the cover between them
            // the system-drawn parts were not cut, and the panel had square corners (candidate 95). With the
            // cover after the clip the shadow fell on the page too: its white text measured 200 for 255.
            self.overlay {
                    PlayerPanelCorners().fill(PlayerPanelSurface.fill, style: FillStyle(eoFill: true))
                        .environment(\.colorScheme, .dark)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
                .compositingGroup()
                .clipShape(shape)
                .overlay { shape.strokeBorder(.white.opacity(0.14), lineWidth: 0.8).allowsHitTesting(false).accessibilityHidden(true) }
                .shadow(color: .black.opacity(0.26), radius: 20, y: 8)
        } else {
            self
                // One layer first, so the clip also takes the system-drawn parts and no square
                // corner shows outside the surface (candidate 75).
                .compositingGroup()
                .clipShape(shape)
                .background {
                    shape.fill(.regularMaterial)
                        .overlay { shape.fill(.black.opacity(0.66)) }
                        .overlay {
                            shape.fill(LinearGradient(colors: [Color(red: 0.12, green: 0.15, blue: 0.21).opacity(0.48),
                                                               Color(red: 0.025, green: 0.04, blue: 0.07).opacity(0.5)],
                                                      startPoint: .top, endPoint: .bottom))
                        }
                }
                .overlay { shape.strokeBorder(.white.opacity(0.14), lineWidth: 0.8) }
                .shadow(color: .black.opacity(0.26), radius: 20, y: 8)
        }
    }
}

/// The one surface of every page a player panel shows. Subtitles and Playback Sources were solid
/// while Speed, Tools, Chapters, Picture, About, Jump to Time and Repeat & Step were the system's
/// glass, which took the film's colours behind their titles (baseline frames, candidate 81).
/// A page fills itself in front of that glass, as Playback Sources always has.
enum PlayerPanelSurface {
    static var fill: Color { VPColor.abyss }
    /// A group of rows on that fill. The system's own row fill is darker than its glass and
    /// disappears on a solid page, and the groups with it (the Audio sheet).
    static var row: Color { VPColor.glassTintRest }
}

/// The panel's four corners and a narrow edge between them: where the system's glass, which a page in a
/// NavigationStack cannot turn off, draws its rim. Filled, not traced, so it need not know the system's
/// corner: on visionOS 27.2 that is 46 pt, and any corner up to 48 is covered. A larger one, or glass that
/// draws over the app, would show it again. What stands in a corner of the panel keeps clear of the cover
/// with `side(_:)`: a squarer button or row has more of itself out in the corner.
/// It ends at the panel's own corner itself, whatever cuts the panel afterwards.
struct PlayerPanelCorners: Shape {
    var panelCorner: CGFloat = PlayerDockPanelPlacement.cornerRadius
    static let edge: CGFloat = 2.5
    static let corner: CGFloat = 46

    /// The margin beside a panel's title row, its Close button and its rows, by the corner look. At 16 pt
    /// the cover cut 3.8 pt off a boxy Close and 1.5 off the default one.
    static func side(_ corners: VPInterfaceCorners = VPAppearanceStore.shared.preferences.corners) -> CGFloat {
        switch corners {
        case .sharp: 24
        case .standard: 20
        case .round: 16
        }
    }

    /// What the wider margins of the squarer looks add to a panel's width. The panel grows, not the content
    /// shrinks: the nine speeds need all of their 660 pt to stand in one row. At most 16 pt, so the
    /// widest panel leaves 24 pt of the window's width instead of 40.
    static func growth(_ corners: VPInterfaceCorners = VPAppearanceStore.shared.preferences.corners) -> CGFloat {
        2 * (side(corners) - side(.round))
    }

    func path(in rect: CGRect) -> Path {
        var path = RoundedRectangle(cornerRadius: panelCorner, style: .continuous).path(in: rect)
        path.addPath(RoundedRectangle(cornerRadius: Self.corner, style: .continuous).path(in: rect.insetBy(dx: Self.edge, dy: Self.edge)))
        return path
    }
}

extension View {
    /// Draws the panel surface behind this page, title bar included. Dark in every theme: the
    /// panel belongs to the dock and the film, and Daybreak's colours are light in a light window.
    /// Full white is the first line. The system draws `.secondary` at about half of the first line's
    /// white, which reads 4.9 to 1 on a row and 5.2 on the page; from its own softer white it read 3.9
    /// and 4.1. `.tertiary` comes out at 2.2 and is not for words or symbols here.
    func playerPanelPage() -> some View {
        foregroundStyle(.white)
            .background { PlayerPanelSurface.fill.ignoresSafeArea() }
            .environment(\.colorScheme, .dark)
    }
}

/// A list on the panel surface, its groups told apart by `PlayerPanelSurface.row`.
struct PlayerPanelList<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        List { content.listRowBackground(PlayerPanelSurface.row) }
            .scrollContentBackground(.hidden)
    }
}

/// An open dock menu, reported up to the window's panel layer.
struct PlayerDockPanelEntry {
    let id: UUID
    /// The menu's button.
    let source: Anchor<CGRect>
    /// Where along the panel's width the button sits: 0.5 centred, 1 at the trailing end.
    let unitX: CGFloat
    let content: AnyView
    /// The content is a NavigationStack: visionOS draws its glass, so the layer adds no fill.
    var systemGlass = false
    /// Closed, and out of sight, but not taken down yet (`PlayerDockClosingPanel`).
    var isClosing = false
    let dismiss: () -> Void
}

struct PlayerDockPanelState {
    var dock: Anchor<CGRect>?
    var panels: [PlayerDockPanelEntry] = []
    /// The newest open one; a closing one only while none is open.
    var top: PlayerDockPanelEntry? { panels.last { !$0.isClosing } ?? panels.last }
}

/// How long a button stays after a press that takes it away. SwiftUI's release feedback still reads the button's
/// place; when that was gone, the app crashed (F54).
enum PlayerPressRelease {
    static let time = Duration.milliseconds(120)

    /// Does what a button does by which that button itself goes, once its press is over.
    @MainActor static func then(_ action: @escaping @MainActor () -> Void) {
        Task { @MainActor in
            try? await Task.sleep(for: time)
            action()
        }
    }
}

/// What a panel last showed, for the moment after it closes: the row that closed it is still being released.
@MainActor private final class PlayerDockClosingPanel {
    var content: AnyView?
}

struct PlayerDockPanelKey: PreferenceKey {
    static var defaultValue: PlayerDockPanelState { PlayerDockPanelState() }
    static func reduce(value: inout PlayerDockPanelState, nextValue: () -> PlayerDockPanelState) {
        let next = nextValue()
        if value.dock == nil { value.dock = next.dock }
        value.panels += next.panels
    }
}

/// Where a dock panel goes in the window: its bottom `gap` above the dock's top edge, at the
/// button's horizontal position, kept `margin` inside the window's sides.
enum PlayerDockPanelPlacement {
    static let margin: CGFloat = 16
    /// The corner of the dock and of every panel it opens; a menu's own stack is cut to the same
    /// shape. It follows the corner preference and wraps the dock's tool groups concentrically.
    static var cornerRadius: CGFloat { VPRadius.surface }
    /// The fill behind a NavigationStack panel's system glass. The glass is cut to the system's own
    /// corner (about 36 pt in visionOS 27) whatever the corner preference says. Now that a page is
    /// one solid colour, the same colour behind the glass, at the panel's corner, completes the
    /// panel's shape; while the glass showed through, that fill was a black sliver (candidate 79).
    static var glassBackingRadius: CGFloat { cornerRadius }
    /// VoiceOver's name for the open panel; also how tests find its frame.
    static let accessibilityLabel = "Player menu"

    static func leading(sourceMidX: CGFloat, unitX: CGFloat, panelWidth: CGFloat, windowWidth: CGFloat) -> CGFloat {
        let preferred = sourceMidX - panelWidth * min(max(unitX, 0), 1)
        let highest = max(margin, windowWidth - margin - panelWidth)
        return min(max(preferred, margin), highest)
    }

    static func bottomInset(dockTop: CGFloat, windowHeight: CGFloat, gap: CGFloat) -> CGFloat {
        max(0, windowHeight - dockTop + gap)
    }

    /// The tallest a panel may be: from `gap` above the dock up to 8 pt below the caption band
    /// (or the window's top margin when no subtitle can show).
    static func maxHeight(dockTop: CGFloat, gap: CGFloat, captionBand: CGFloat) -> CGFloat {
        max(0, dockTop - gap - max(captionBand, 0) - 8)
    }
}

/// Sizes a panel to its own ideal height, or to `maxHeight` when its content is taller (then
/// it scrolls inside). Unlike `.frame(maxHeight:)`, it never grows past the content.
struct PlayerDockPanelFit: Layout {
    let maxHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let ideal = child.sizeThatFits(.unspecified)
        guard ideal.height > maxHeight else { return ideal }
        return child.sizeThatFits(ProposedViewSize(width: ideal.width, height: maxHeight))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
    }
}

/// One panel at a time, the newest. Opening one closes the others; tapping the picture
/// outside the panel closes it. The dock below stays usable.
private struct PlayerDockPanelLayer: View {
    let state: PlayerDockPanelState
    let gap: CGFloat
    var captionBand: CGFloat = 0

    var body: some View {
        GeometryReader { proxy in
            if let panel = state.top, let dockAnchor = state.dock {
                let dock = proxy[dockAnchor]
                let source = proxy[panel.source]
                let size = proxy.size
                ZStack(alignment: .bottomLeading) {
                    Color.black.opacity(0.001)
                        .frame(width: size.width, height: max(0, dock.minY))
                        .frame(maxHeight: .infinity, alignment: .top)
                        .contentShape(Rectangle())
                        .onTapGesture { panel.dismiss() }
                        .allowsHitTesting(!panel.isClosing)
                        .accessibilityHidden(true)
                    let cap = PlayerDockPanelPlacement.maxHeight(dockTop: dock.minY, gap: gap, captionBand: captionBand)
                    // Each panel is its own size, at most `cap`: no container taller than the panel
                    // (batch 8: a flexible maxHeight frame grew to the cap, so Speed after Tools sat in
                    // a dark box as tall as Tools over the subtitle line).
                    PlayerDockPanelFit(maxHeight: cap) {
                        panel.content
                            .environment(\.isPlayerDockPanel, true)
                            .environment(\.playerDockPanelMaxHeight, cap)
                    }
                        .playerDockPanelSurface(systemGlass: panel.systemGlass)
                        .background {
                            Color.clear.accessibilityElement()
                                .accessibilityLabel(PlayerDockPanelPlacement.accessibilityLabel)
                        }
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("player.dock.panel")
                        .alignmentGuide(.leading) { d in
                            -PlayerDockPanelPlacement.leading(sourceMidX: source.midX, unitX: panel.unitX,
                                                              panelWidth: d.width, windowWidth: size.width)
                        }
                        .alignmentGuide(.bottom) { d in
                            d.height + PlayerDockPanelPlacement.bottomInset(dockTop: dock.minY,
                                                                             windowHeight: size.height, gap: gap)
                        }
                        .opacity(panel.isClosing ? 0 : 1)
                        .allowsHitTesting(!panel.isClosing)
                        .accessibilityHidden(panel.isClosing)
                        .id(panel.id)
                }
                .frame(width: size.width, height: size.height, alignment: .bottomLeading)
            }
        }
        .onChange(of: state.panels.filter { !$0.isClosing }.map(\.id)) { old, new in
            // A newly opened menu closes the one that was open.
            guard let opened = new.last(where: { !old.contains($0) }) else { return }
            for panel in state.panels where panel.id != opened { panel.dismiss() }
        }
    }
}

private struct PlayerDockAnchoredPopover<Item: Identifiable, Panel: View>: ViewModifier {
    @Binding var item: Item?
    let placement: VPPopoverPlacement?
    var systemGlass = false
    let panel: (Item) -> Panel
    @Environment(\.isInPlayerDock) private var inDock
    @Environment(\.playerDockPanelsInWindow) private var panelsInWindow
    @Environment(\.playerDockPanelsRelayed) private var panelsRelayed
    @Environment(\.playerDockRelayKey) private var relayKey
    @Environment(\.playerDockRelayGeometry) private var relayGeometry
    @State private var frameInDock: CGRect = .zero
    @State private var panelID = UUID()
    @State private var closing = PlayerDockClosingPanel()
    /// Open, or closed so recently that the panel is still there.
    @State private var isMounted = false

    func body(content: Content) -> some View {
        if inDock && panelsRelayed, let relayKey, let relayGeometry {
            // The detached dock: the window's relay of this menu draws the panel. Report
            // where this button sits so the relay (and so the panel) lines up under it.
            content.onGeometryChange(for: CGFloat?.self) { proxy in
                guard let dock = proxy.bounds(of: .named(PlayerDockSpace.name)), dock.width > 0 else { return nil }
                return proxy.frame(in: .named(PlayerDockSpace.name)).midX - dock.width / 2
            } action: { offset in
                if let offset { relayGeometry.centreOffsets[relayKey] = offset }
            }
        } else if inDock && panelsInWindow {
            // Drawn by the window's panel layer: a size the app controls, above the dock.
            let open = item
            let build = panel
            let close = $item
            let id = panelID
            let unitX = placement?.unitX ?? 0.5
            let glass = systemGlass
            let shown = open.map { AnyView(build($0)) }
            let _ = shown.map { closing.content = $0 }
            let last = isMounted ? closing.content : nil
            content.transformAnchorPreference(key: PlayerDockPanelKey.self, value: .bounds) { state, anchor in
                guard let panel = shown ?? last else { return }
                state.panels.append(PlayerDockPanelEntry(id: id, source: anchor, unitX: unitX, content: panel,
                    systemGlass: glass, isClosing: shown == nil, dismiss: { close.wrappedValue = nil }))
            }
            .task(id: open == nil) {
                guard open == nil else { return isMounted = true }
                try? await Task.sleep(for: PlayerPressRelease.time)
                guard !Task.isCancelled else { return }
                isMounted = false
                closing.content = nil
            }
        } else {
            let resolved = placement.map { inDock ? PlayerDockSpace.placement($0, sourceFrame: frameInDock) : $0 }
            content
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(PlayerDockSpace.name)) } action: { frameInDock = $0 }
                .vpPopover(item: $item, placement: resolved, content: panel)
        }
    }
}

private enum PlayerDockActivePopover: Identifiable {
    case active
    var id: Self { self }
}

extension View {
    func playerDockPopover<Item: Identifiable, Panel: View>(item: Binding<Item?>, placement: VPPopoverPlacement?,
        @ViewBuilder content: @escaping (Item) -> Panel) -> some View {
        modifier(PlayerDockAnchoredPopover(item: item, placement: placement, panel: content))
    }

    func playerDockPopover<Panel: View>(isPresented: Binding<Bool>, placement: VPPopoverPlacement?,
        systemGlass: Bool = false, @ViewBuilder content: @escaping () -> Panel) -> some View {
        let item = Binding<PlayerDockActivePopover?>(
            get: { isPresented.wrappedValue ? .active : nil },
            set: { isPresented.wrappedValue = $0 != nil }
        )
        return modifier(PlayerDockAnchoredPopover(item: item, placement: placement, systemGlass: systemGlass,
                                                  panel: { _ in content() }))
    }
}
