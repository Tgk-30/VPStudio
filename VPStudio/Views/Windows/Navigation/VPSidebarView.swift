import SwiftUI

// MARK: - Sidebar Layout Policy

enum SidebarLayoutPolicy {
    /// Width of the icon-only sidebar pill.
    static let collapsedWidth: CGFloat = 52
    /// Legacy baseline retained for compatibility; label rails adapt to text size.
    static let expandedWidth: CGFloat = 160
    /// The rail's corner in the in-between look, before `chromeScale`. The rail draws
    /// `railCornerRadius`, which gives this number for that look (to within a tenth of a point).
    static let cornerRadius: CGFloat = 26
    /// Half the visible gap between neighbouring tiles. A tile stands this far inside its
    /// target on every side, so the targets themselves touch.
    static let tileGap: CGFloat = 2
    /// A tile's side inside the 60 pt target.
    static var tileSide: CGFloat { iconFrame - 2 * tileGap }
    /// Icon frame size for each sidebar button. Pinned to the minimum tap target (60) so each
    /// nav item meets the mandated primary-control hit area before `chromeScale` is applied.
    static let iconFrame: CGFloat = VPSpace.minTapTarget
    /// Horizontal breathing room around the 60pt target. The rendered rail must include the
    /// target plus this chrome inset so selected circles do not visually overflow the bar.
    static let railChromeInset: CGFloat = 9
    /// Gap between the main rail and the Environments mini rail. Kept tight so the standalone
    /// picker control reads as part of the same navigation cluster instead of a detached orb.
    static let environmentButtonSpacing: CGFloat = 5

    /// The tabs shown in the main sidebar group (excludes environments, which is separate).
    static var sidebarMainTabs: [SidebarTab] {
        VPNavigationPreferences.mainKeys.compactMap(SidebarTab.navigationTab)
    }

    static func mainViewportHeight(tabCount: Int, rowHeight: CGFloat, spacing: CGFloat, availableHeight: CGFloat, hasEnvironments: Bool, chromeScale: CGFloat) -> CGFloat {
        let contentHeight = CGFloat(max(0, tabCount)) * rowHeight + CGFloat(max(0, tabCount - 1)) * spacing
        let pinnedHeight = rowHeight * (hasEnvironments ? 2 : 1) + 110 * chromeScale
        return max(0, min(contentHeight, availableHeight - pinnedHeight))
    }

    /// Labelled rows fit when every row, the separator and the rail's insets fit the height.
    static func labelledRowsFit(rows: Int, rowHeight: CGFloat, spacing: CGFloat, chromeScale: CGFloat,
                                availableHeight: CGFloat) -> Bool {
        guard availableHeight.isFinite, availableHeight > 0 else { return true }
        let height = CGFloat(rows) * max(rowHeight, iconFrame * chromeScale) + CGFloat(max(0, rows - 1)) * spacing
        return height + 110 * chromeScale <= availableHeight
    }

    static func resolvedRailWidth(chromeScale: CGFloat) -> CGFloat {
        max(collapsedWidth, iconFrame + railChromeInset * 2) * chromeScale
    }

    /// The tile's corner for a corner look: boxy, a squircle or a circle.
    static func tileCornerRadius(corners: VPInterfaceCorners, chromeScale: CGFloat) -> CGFloat {
        VPRadius.pill(tileSide, corners: corners) * chromeScale
    }

    /// The rail's corner: the tile's plus the gap between tile and rail, so the two are
    /// concentric in every look (a half circle around a circular tile in the circular look).
    static func railCornerRadius(corners: VPInterfaceCorners, chromeScale: CGFloat) -> CGFloat {
        VPRadius.outer(VPRadius.pill(tileSide, corners: corners), gap: railChromeInset + tileGap) * chromeScale
    }
}

// MARK: - Sidebar View

struct VPSidebarView: View {
    @Environment(QuickJumpRequest.self) private var quickJump: QuickJumpRequest?
    @Binding var selectedTab: SidebarTab
    let opensEnvironmentPicker: Bool
    let onOpenEnvironmentPicker: () -> Void
    let onTabSelection: (SidebarTab) -> Void
    var activeDownloadCount: Int = 0
    var settingsWarningCount: Int = 0
    var calendarNewEpisodeCount: Int = 0
    var availableSize = CGSize(width: 1100, height: 800)
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var motion: TabTransitionPolicy { .init(reduceMotion: reduceMotion) }
    @ScaledMetric(relativeTo: .body) private var labelScale = 1.0
    var navigationStore: VPNavigationStore = .shared
    @Environment(\.browsingExperience) private var experience
    @Environment(\.vpLanguage) private var navText
    private var preferences: VPNavigationPreferences { experience.navigation(navigationStore.preferences) }
    @Environment(\.navigationTourTarget) private var tourTarget
    /// Labels show when asked for and every tab still fits with them; otherwise icons
    /// (each still names itself on hover), so every tab stays in view (acceptance Turn X).
    private var showsLabels: Bool {
        guard preferences.labels.showsLabels(sidebar: true, accessibility: dynamicTypeSize.isAccessibilitySize) else { return false }
        let rows = preferences.mainTabs.count + 1 + (hasEnvironmentPill ? 1 : 0)
        return SidebarLayoutPolicy.labelledRowsFit(rows: rows, rowHeight: 48 * labelScale * chromeScale,
            spacing: 0, chromeScale: chromeScale, availableHeight: availableSize.height)
    }

    /// The tab whose name label is currently revealed (on hover / gaze). Keeps the rail compact by
    /// default — the label floats to the right of the hovered icon without reflowing the pill.
    @State private var hoveredTab: SidebarTab?

    #if os(visionOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    /// Vision Pro compact layouts need slightly larger controls, while regular layouts keep the prior
    /// 25% growth pass from the current lane pass.
    private var chromeScale: CGFloat {
        if QARuntimeOptions.forceCompactNavScale {
            return 1.1
        }

        if horizontalSizeClass == .compact || verticalSizeClass == .compact {
            return 1.1
        }
        return 1.25
    }
    #else
    private var chromeScale: CGFloat { 1 }
    #endif

    private var railWidth: CGFloat { showsLabels ? min(360, 220 * labelScale) * chromeScale : SidebarLayoutPolicy.resolvedRailWidth(chromeScale: chromeScale) }
    private var corners: VPInterfaceCorners { VPAppearanceStore.shared.preferences.corners }
    private var cornerRadius: CGFloat { SidebarLayoutPolicy.railCornerRadius(corners: corners, chromeScale: chromeScale) }
    private var tileRadius: CGFloat { SidebarLayoutPolicy.tileCornerRadius(corners: corners, chromeScale: chromeScale) }
    /// A row's whole target. Rows touch; the drawn tile stands `tileGap` inside it.
    private var iconFrame: CGFloat { max(SidebarLayoutPolicy.iconFrame, showsLabels ? 48 * labelScale : 0) * chromeScale }
    private var tileGap: CGFloat { SidebarLayoutPolicy.tileGap * chromeScale }
    /// The rail's padding around the targets: with `tileGap` it is the one gap between a tile
    /// and the rail's edge on every side.
    private var railGap: CGFloat { SidebarLayoutPolicy.railChromeInset * chromeScale }
    private var separatorWidth: CGFloat { 24 * chromeScale }
    /// Room for the hairline that sets Settings apart. It is part of the Settings target.
    private var separatorGutter: CGFloat { 9 * chromeScale }
    private var iconSize: CGFloat { 20 * chromeScale * (showsLabels ? min(labelScale, 1.5) : 1) }
    private var badgeSize: CGFloat { 8 * chromeScale }
    private var environmentIconSize: CGFloat { 18 * chromeScale }
    private var environmentButtonSpacing: CGFloat { SidebarLayoutPolicy.environmentButtonSpacing * chromeScale }
    /// Gap between an icon and its hover-revealed name label.
    private var hoverLabelGap: CGFloat { VPSpace.tight * chromeScale }
    /// Inset inside the floating hover-label capsule.
    private var hoverLabelPaddingH: CGFloat { VPSpace.snug * chromeScale }
    private var hoverLabelPaddingV: CGFloat { VPSpace.micro * chromeScale }

    private var viewportHeight: CGFloat {
        SidebarLayoutPolicy.mainViewportHeight(
            tabCount: preferences.mainTabs.count, rowHeight: iconFrame,
            spacing: 0, availableHeight: availableSize.height,
            hasEnvironments: hasEnvironmentPill, chromeScale: chromeScale
        )
    }

    private var hasEnvironmentPill: Bool {
        #if os(visionOS)
        preferences.isVisible(.environments)
        #else
        false
        #endif
    }

    var body: some View {
        let length = CGFloat(preferences.mainTabs.count) * iconFrame
        let layout = NavigationRailLayout(content: length, viewport: viewportHeight, widest: iconFrame)
        VStack(spacing: environmentButtonSpacing) {
            mainSidebarPill(layout: layout, length: length)
            #if os(visionOS)
            if layout != .shared && hasEnvironmentPill { environmentSidebarPill }
            #endif
        }
        .fixedSize(horizontal: true, vertical: true)
        .overlayPreferenceValue(SidebarHoverBoundsKey.self) { anchors in
            GeometryReader { proxy in
                if tourTarget == nil, let tab = hoveredTab, let anchor = anchors[tab] {
                    let bounds = proxy[anchor]
                    // Beside the tile, clear of the rail's own edge.
                    hoverLabel(for: tab)
                        .frame(height: bounds.height)
                        .offset(x: bounds.maxX + tileGap + railGap + hoverLabelGap / 2, y: bounds.minY)
                }
            }
            .allowsHitTesting(false)
        }
    }

    // MARK: - Main Sidebar Pill

    private func mainSidebarPill(layout: NavigationRailLayout, length: CGFloat) -> some View {
        let tabs = preferences.mainTabs
        let gutter = tabs.isEmpty ? 0 : separatorGutter
        return VStack(spacing: 0) {
            if layout == .shared {
                // With very large labels, pinning both controls can otherwise
                // leave less than one complete row (even zero) for all titles.
                let all = tabs + [.settings] + (hasEnvironmentPill ? [.environments] : [])
                NavigationRailScroll(axis: .vertical, length: max(iconFrame, availableSize.height - 46 * chromeScale),
                                     tabs: all, selected: selectedTab, contentLength: CGFloat(all.count) * iconFrame + gutter) {
                    VStack(spacing: 0) {
                        sidebarButtons
                        settingsButton(gutter: gutter)
                        #if os(visionOS)
                        if hasEnvironmentPill { environmentButton.id(SidebarTab.environments) }
                        #endif
                    }
                }
            } else {
                if !tabs.isEmpty {
                    if layout == .fitting {
                        sidebarButtons
                    } else {
                        NavigationRailScroll(axis: .vertical, length: viewportHeight, tabs: tabs, selected: selectedTab,
                                             contentLength: length) { sidebarButtons }
                    }
                }
                settingsButton(gutter: gutter)
            }
        }
        .padding(railGap)
        .frame(width: railWidth)
        .vpChromeSurface(.roundedRect(cornerRadius: cornerRadius), glass: preferences.surface.glass)
    }

    private var sidebarButtons: some View {
        VStack(spacing: 0) {
            ForEach(preferences.mainTabs, id: \.self) { tab in
                sidebarIconButton(tab: tab, isSelected: selectedTab == tab) {
                    switch BottomTabRoutingPolicy.action(for: tab, opensEnvironmentPicker: opensEnvironmentPicker) {
                    case .openEnvironmentPicker: onOpenEnvironmentPicker()
                    case .select(let selected): onTabSelection(selected)
                    }
                }
                .id(tab)
            }
        }
    }

    private func settingsButton(gutter: CGFloat) -> some View {
        sidebarIconButton(tab: .settings, isSelected: selectedTab == .settings, topGutter: gutter) {
            onTabSelection(.settings)
        }
        .modifier(QuickJumpMenu())
        .fixedSize(horizontal: false, vertical: true)
        .layoutPriority(1)
        .id(SidebarTab.settings)
    }

    // MARK: - Icon Button

    private func sidebarIconButton(tab: SidebarTab, isSelected: Bool, topGutter: CGFloat = 0,
                                   action: @escaping () -> Void) -> some View {
        let tile = VPPillShape(radius: tileRadius)
        // The tile's place inside the whole target, for the gaze highlight and the pressed look.
        let tileInTarget = VPSideInsetShape(shape: tile, left: tileGap, right: tileGap,
                                            top: tileGap + topGutter, bottom: tileGap)
        let showsBadge = TabBadgePolicy.shouldShowBadge(for: tab, activeDownloadCount: activeDownloadCount,
            settingsWarningCount: settingsWarningCount, calendarNewEpisodeCount: calendarNewEpisodeCount)
        let marker = TabBadgeMarker(tab: tab, calendarNewEpisodeCount: calendarNewEpisodeCount, dotSize: badgeSize)
            .dynamicTypeSize(...(showsLabels ? DynamicTypeSize.xxxLarge : .large))
        return Button {
            if quickJump?.handles(tab) != true { action() }
        } label: {
            HStack(spacing: showsLabels ? 8 : 0) {
                Image(systemName: tab.icon)
                    .font(.system(size: iconSize, weight: isSelected ? .semibold : .medium))
                    // Icons only: the marker hangs on the glyph's corner, so the glyph stays centred.
                    .tabBadgeOnGlyphCorner(reach: max(0, (iconFrame - 2 * tileGap - iconSize * 1.2) / 2 - 2)) {
                        if showsBadge, !showsLabels { marker }
                    }
                if showsLabels {
                    Text(navText.title(tab)).font(.body).lineLimit(2)
                    Spacer(minLength: 4)
                    if showsBadge { marker }
                }
            }
            .padding(.horizontal, showsLabels ? 14 : 0)
            .foregroundStyle(VPNavForeground.tint(isSelected: isSelected))
            .frame(width: (showsLabels ? railWidth - 2 * railGap : iconFrame) - 2 * tileGap, height: iconFrame - 2 * tileGap)
            .background { VPNavTabTile(isSelected: isSelected, shape: tile, mark: .leading, scale: chromeScale) }
            .modifier(NavigationSpotlight(tab: tab, radius: tileRadius))
            .anchorPreference(key: SidebarHoverBoundsKey.self, value: .bounds) { [tab: $0] }
            .padding(tileGap)
            .padding(.top, topGutter)
            .background(alignment: .top) {
                if topGutter > 0 {
                    Rectangle()
                        .fill(VPColor.neutral.opacity(0.16))
                        .frame(width: separatorWidth, height: 1)
                        .padding(.top, (topGutter - 1) / 2)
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
        // The mark answers the press, so it lands in one frame: a fade would stall at its first,
        // empty frame while the page that follows is being built on the same thread.
        .animation(nil, value: selectedTab)
        .onHover { isHovered in
            withAnimation(motion.animation) {
                hoveredTab = isHovered ? tab : (hoveredTab == tab ? nil : hoveredTab)
            }
        }
        #if os(visionOS)
        // The system's own gaze highlight, drawn in the tile's shape.
        .contentShape(.hoverEffect, tileInTarget)
        .hoverEffect(.highlight)
        #endif
    }

    // MARK: - Hover-Reveal Label

    /// A compact name label that fades in to the right of an icon on hover / gaze. Anchored to the
    /// icon's leading edge and pushed fully outside the rail so the resting pill stays icon-only.
    @ViewBuilder
    private func hoverLabel(for tab: SidebarTab) -> some View {
        if preferences.labels == .auto && !showsLabels && hoveredTab == tab {
            Text(navText.title(tab))
                .font(VPFont.label)
                .foregroundStyle(VPColor.textPrimary)
                .lineLimit(1)
                .padding(.horizontal, hoverLabelPaddingH)
                .padding(.vertical, hoverLabelPaddingV)
                .vpChromeSurface(.pill)
                .fixedSize()
                .allowsHitTesting(false)
                .transition(motion.pageTransition)
                .accessibilityHidden(true)
                .zIndex(1)
        }
    }

    // MARK: - Environments Button (separate circle, visionOS only)

    #if os(visionOS)
    private var environmentSidebarPill: some View {
        environmentButton
            .padding(railGap)
            .frame(width: railWidth)
            .vpChromeSurface(.roundedRect(cornerRadius: cornerRadius), glass: preferences.surface.glass)
    }

    private var environmentButton: some View {
        sidebarIconButton(tab: .environments, isSelected: selectedTab == .environments) {
            switch BottomTabRoutingPolicy.action(for: .environments, opensEnvironmentPicker: opensEnvironmentPicker) {
            case .openEnvironmentPicker: onOpenEnvironmentPicker()
            case .select(let tab): onTabSelection(tab)
            }
        }
    }
    #endif
}


/// Floating names live outside the clipped scroll viewport; scrolling rows must never
/// render over the pinned Settings button or the separate environment control.
private struct SidebarHoverBoundsKey: PreferenceKey {
    static var defaultValue: [SidebarTab: Anchor<CGRect>] { [:] }
    static func reduce(value: inout [SidebarTab: Anchor<CGRect>], nextValue: () -> [SidebarTab: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, next in next })
    }
}
