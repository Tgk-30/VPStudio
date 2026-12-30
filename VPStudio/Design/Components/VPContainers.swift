import SwiftUI

// MARK: - Page Shell

/// Screen scaffold: a large title cluster + scrolling content over `VPBackground`. Standardizes
/// top-of-screen rhythm and the visionOS-generous spacing.
struct VPPageShell<Content: View>: View {
    let title: String
    var subtitle: String? = nil
    var bottomContentPadding: CGFloat = VPSpace.section
    var bottomViewportInset: CGFloat = 0
    var bottomViewportScrimMaxOpacity: Double = 0.42
    /// Forwarded to `VPBackground`. Set true when the shell is hosted inside the main content
    /// window, whose native window glass already supplies the material — see `VPBackground`.
    var suppressesBackgroundMaterial: Bool = false
    /// The result of an action on this page, scrolled into view when it appears (batch 6: at
    /// the largest size a result could land below the fold with no sign).
    var reveal: VPPageReveal? = nil
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: VPSpace.section) {
                    // Empty when the native navigation bar already names the page.
                    if !title.isEmpty || subtitle != nil { VPPageHeading(title: title, subtitle: subtitle) }
                    content()
                }
                .padding(.horizontal, VPSpace.roomy)
                .padding(.top, VPSpace.roomy)
                .padding(.bottom, bottomContentPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: reveal) { _, reveal in
                guard let reveal else { return }
                withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(reveal.id, anchor: .center) }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if bottomViewportInset > 0 {
                VPBottomViewportScrim(
                    height: bottomViewportInset,
                    maxOpacity: bottomViewportScrimMaxOpacity
                )
            }
        }
        .vpTopScrollEdgeFade()
        .background { VPBackground(suppressesMaterial: suppressesBackgroundMaterial) }
    }
}

/// One rule for every page: when an action's result appears on the page, scroll it into view.
/// Mark the result with `.id(reveal.id)`; a new token reveals the same result again.
struct VPPageReveal: Hashable {
    let id: String
    var token = UUID()
}

/// visionOS has no scroll edge effect: content met the window's rounded top
/// edge as a hard cut through headings. Once a page is scrolled, a short
/// gradient of the content plane softens the top `height` points. It is an
/// overlay, not a mask, so the scroll view is never re-composited (the headset
/// lagged once already); at rest nothing is drawn.
struct VPTopScrollEdgeFade: ViewModifier {
    static let height: CGFloat = 28
    /// The band over the bar's own height. Back stands on it, so it hides what passes below (U77).
    static let barOpacity = 0.94
    private struct Edge: Equatable {
        var isScrolled = false
        /// The height of the bar the page scrolls under; none on Home, which has no bar.
        var bar: CGFloat = 0
    }
    var coversBar = true
    @State private var edge = Edge()

    /// Scrolled past the resting position (insets included), not just nudged.
    static func fades(offsetY: CGFloat, topInset: CGFloat) -> Bool { offsetY + topInset > 1 }
    /// The edge's strongest opacity; zero (and no view) at rest.
    static func edgeOpacity(isScrolled: Bool) -> Double { isScrolled ? 0.85 : 0 }

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Edge.self) {
                Edge(isScrolled: Self.fades(offsetY: $0.contentOffset.y, topInset: $0.contentInsets.top),
                     bar: coversBar ? $0.contentInsets.top.rounded() : 0)
            } action: { _, now in
                edge = now
            }
            .overlay(alignment: .top) {
                if edge.isScrolled {
                    VStack(spacing: 0) {
                        VPColor.contentPlane.opacity(Self.barOpacity).frame(height: edge.bar)
                        LinearGradient(colors: [VPColor.contentPlane.opacity(edge.bar > 0 ? Self.barOpacity : Self.edgeOpacity(isScrolled: true)),
                                                .clear], startPoint: .top, endPoint: .bottom)
                            .frame(height: Self.height)
                    }
                    .offset(y: -edge.bar)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
    }
}

extension View {
    /// Apply to a vertical ScrollView. A page that draws its own bar surface leaves the bar out.
    func vpTopScrollEdgeFade(coversBar: Bool = true) -> some View { modifier(VPTopScrollEdgeFade(coversBar: coversBar)) }
}

struct VPPageHeading: View {
    let title: String
    var subtitle: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.snug) {
            Text(title)
                .font(VPFont.title1)
                .foregroundStyle(VPColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(VPFont.caption)
                    .foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct VPBottomViewportScrim: View {
    let height: CGFloat
    var maxOpacity: Double = 0.42

    var body: some View {
        LinearGradient(
            stops: [
                .init(color: VPColor.void.opacity(0), location: 0.0),
                .init(color: VPColor.void.opacity(maxOpacity * 0.19), location: 0.40),
                .init(color: VPColor.void.opacity(maxOpacity * 0.52), location: 0.76),
                .init(color: VPColor.void.opacity(maxOpacity), location: 1.0),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(height: height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Card

/// A glass container at a chosen depth tier.
struct VPCard<Content: View>: View {
    var elevation: VPElevation = .raised
    var cornerRadius: CGFloat = VPRadius.card
    var padding: CGFloat = VPSpace.roomy
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(padding)
            .glassSurface(elevation, cornerRadius: cornerRadius)
    }
}

// MARK: - Section Header

/// Sentence-case section label. Icons support hierarchy without adding another glass tile.
struct VPSectionHeader: View {
    let title: String
    var systemImage: String? = nil

    var body: some View {
        HStack(spacing: VPSpace.snug) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(VPColor.accent)
                    .frame(width: 24, height: 24)
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(VPFont.sectionHeader)
                .tracking(VPFont.sectionHeaderTracking)
                .foregroundStyle(VPColor.textPrimary)
            Spacer(minLength: 0)
        }
        .accessibilityAddTraits(.isHeader)
    }
}

/// The trailing "See All ›" beside a row's heading: quiet text with a full
/// gaze target, not a button tile. `title` changes for a toggle ("Show Less").
struct VPSeeAllLink: View {
    var title = "See All"
    var showsChevron = true
    let accessibilityLabel: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: VPSpace.micro) {
                Text(title)
                if showsChevron {
                    Image(systemName: "chevron.forward").font(.caption.weight(.bold)).accessibilityHidden(true)
                }
            }
            .font(VPFont.label)
            .foregroundStyle(VPColor.textSecondary)
            .padding(.horizontal, VPSpace.snug)
            .frame(minHeight: VPSpace.minTapTarget)
            .contentShape(VPPillShape())
        }
        .buttonStyle(.plain)
        #if os(visionOS)
        .hoverEffect(.highlight)
        #endif
        .accessibilityLabel(accessibilityLabel)
    }
}

/// Quiet section marker shared by Downloads and Settings.
struct VPSectionBadge: View {
    let systemImage: String
    /// The column the glyph sits in, and where in it. A heading above a card of plain
    /// content hangs the glyph at the card's edge; one above a card of rows centres it in
    /// the rows' icon column.
    var width: CGFloat = 24
    var alignment: Alignment = .center

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(VPColor.textSecondary)
            .frame(width: width, height: 28, alignment: alignment)
            .accessibilityHidden(true)
    }
}

// MARK: - Row

/// Where a row puts its icon and its text. Content that sits beside rows (a card's own
/// heading, a line under a row) uses these, so icons share one column and text another.
enum VPRowMetrics {
    static let horizontalPadding: CGFloat = VPSpace.normal
    static let iconSide: CGFloat = 40
    static let iconSpacing: CGFloat = VPSpace.normal
    static let iconPointSize: CGFloat = 17
    /// From the row's leading edge to its title.
    static var textLeading: CGFloat { horizontalPadding + iconSide + iconSpacing }
}

/// A 60pt list/destination row with optional leading icon chip and trailing accessory.
struct VPRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let title: String
    var subtitle: String?
    var systemImage: String?
    var iconTint: Color
    var trailing: AnyView?

    init(
        _ title: String,
        subtitle: String? = nil,
        systemImage: String? = nil,
        iconTint: Color = VPColor.accent,
        @ViewBuilder trailing: () -> some View
    ) {
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.iconTint = iconTint
        self.trailing = AnyView(trailing())
    }

    init(
        _ title: String,
        subtitle: String? = nil,
        systemImage: String? = nil,
        iconTint: Color = VPColor.accent
    ) {
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.iconTint = iconTint
        self.trailing = nil
    }

    var body: some View {
        HStack(spacing: VPRowMetrics.iconSpacing) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: VPRowMetrics.iconPointSize, weight: .semibold))
                    .foregroundStyle(iconTint)
                    .frame(width: VPRowMetrics.iconSide, height: VPRowMetrics.iconSide)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(VPFont.rowTitle)
                    .foregroundStyle(VPColor.textPrimary)
                if let subtitle {
                    Text(subtitle)
                        .font(VPFont.caption)
                        .foregroundStyle(VPColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if dynamicTypeSize.isAccessibilitySize, let trailing { trailing }
            }
            Spacer(minLength: VPSpace.snug)
            if !dynamicTypeSize.isAccessibilitySize, let trailing { trailing }
        }
        .padding(.horizontal, VPRowMetrics.horizontalPadding)
        .padding(.vertical, VPSpace.snug)
        .frame(minHeight: VPSpace.minTapTarget)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Settings Section (obsidian card group)

/// A titled card group for Settings destination screens: a quiet section icon + sentence-case
/// header above a `VPCard` of rows, mirroring the Settings root's section idiom so destination
/// screens share the obsidian shell. `footnote` renders muted helper text below the card (the
/// obsidian equivalent of a `Form` section footer).
///
/// Additive helper — introduced for the Settings destination shell unification; existing
/// `VPCard` / `VPPageShell` callers are unaffected.
struct VPSettingsSection<Content: View>: View {
    let title: String
    var systemImage: String
    var footnote: String? = nil
    var contentSpacing: CGFloat = VPSpace.normal
    var cardPadding: CGFloat = VPSpace.roomy
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.snug) {
            // The heading's text starts where the card's content starts; its glyph starts at
            // the card's edge. (They used to sit 12 pt to the right of both.)
            HStack(spacing: 0) {
                VPSectionBadge(systemImage: systemImage, width: max(cardPadding, 30), alignment: .leading)
                VPSectionHeader(title: title)
            }
            VPCard(padding: cardPadding) {
                VStack(alignment: .leading, spacing: contentSpacing) {
                    content()
                }
            }
            if let footnote {
                Text(footnote)
                    .font(VPFont.caption)
                    .foregroundStyle(VPColor.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, VPSpace.micro)
            }
        }
    }
}

/// One field of a settings form with its name above it. A placeholder is gone as soon as something is typed; this name
/// stays, and VoiceOver reads it with the value. Give the control an empty placeholder: an empty field reads its placeholder
/// as its value, and the name would be heard twice.
struct VPSettingsField<Control: View>: View {
    let title: LocalizedStringKey
    var hint: LocalizedStringKey?
    let control: Control

    init(_ title: LocalizedStringKey, hint: LocalizedStringKey? = nil, @ViewBuilder control: () -> Control) {
        self.title = title
        self.hint = hint
        self.control = control()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            Text(title).font(VPFont.rowTitle).fixedSize(horizontal: false, vertical: true).accessibilityHidden(true)
            control.accessibilityLabel(Text(title))
            if let hint {
                Text(hint).font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

extension View {
    /// Wraps a bare text/secure field (or a field + paste-button row) in a rest-tier glass surface
    /// so it stays legible on the content plane once lifted out of a `Form` row. Used by the
    /// Settings destination shell conversions.
    func vpSettingsFieldSurface(minHeight: CGFloat = 46) -> some View {
        self
            .padding(.horizontal, VPSpace.snug)
            .frame(minHeight: minHeight)
            .glassSurface(.rest, cornerRadius: VPRadius.control)
    }

    /// Hairline divider used between stacked rows inside a settings `VPCard`.
    func vpSettingsRowDivider(leadingInset: CGFloat = 0) -> some View {
        overlay(alignment: .bottom) {
            Divider()
                .overlay(VPColor.specularDim)
                .padding(.leading, leadingInset)
        }
    }
}

// MARK: - State Card

/// Unified empty / error / loading surface so off-states share the premium aesthetic instead of
/// looking like a different screen.
struct VPStateCard: View {
    let systemImage: String
    let title: String
    var message: String?
    var tint: Color = VPColor.textSecondary
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: VPSpace.normal) {
            // The words read as one element. The button stays its own element: folded into
            // the same one it had no name of its own to find or press (chain 77/78, the
            // Calendar's "Connect Catalog").
            VStack(spacing: VPSpace.normal) {
                Image(systemName: systemImage)
                    .font(.system(size: 44, weight: .light))
                    .foregroundStyle(tint)
                Text(title)
                    .font(VPFont.title2)
                    .foregroundStyle(VPColor.textPrimary)
                    .multilineTextAlignment(.center)
                if let message {
                    Text(message)
                        .font(VPFont.body)
                        .foregroundStyle(VPColor.textSecondary)
                        .multilineTextAlignment(.center)
                }
            }
            .accessibilityElement(children: .combine)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(VPButtonStyle(kind: .primary))
                    .padding(.top, VPSpace.tight)
            }
        }
        .padding(VPSpace.section)
        .frame(maxWidth: 520)
        .glassSurface(.rest, cornerRadius: VPRadius.surface)
    }
}
