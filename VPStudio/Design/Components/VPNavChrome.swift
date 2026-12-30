import SwiftUI

// MARK: - Nav Chrome Foundations
//
// The single source of truth for the Obsidian-Glass navigation chrome: the bar *container*
// (the bottom tab bar and the sidebar rail), its specular edge, and the *selection* affordance
// for nav items (the tab tile).
//
// Geometry (owner, 2026-12-22): the app has three looks, boxy, in-between and circular, chosen
// by the corner preference, in-between by default. A tab's tile is a `VPPillShape` (a squircle
// by default) and the bar's corner is the tile's plus the gap between them, so the two are
// concentric in every look.
//
// These replace the hand-rolled chrome that was duplicated across `VPBottomTabBar`
// (ContentView.swift) and `VPSidebarView`:
//   • a bare `.regularMaterial` + a literal `white 0.30 → 0.08` specular stroke + a literal
//     double black shadow, and
//   • a solid `LinearGradient.vpAccent` selection fill (an opaque red slab).
//
// Per the app direction: BRAND RED is an ACCENT ONLY (selection / identity / live). Nav selection
// is a refined glass pill with a restrained accent tint and neutral specular hairline — never an
// opaque red fill or a perimeter glow.

// MARK: - Chrome Surface (the bar container)

/// Shape used to clip a chrome bar. The bottom tab bar is a `.capsule`; the sidebar pill is a
/// `.roundedRect` (continuous corners). One recipe, two silhouettes.
enum VPChromeShape {
    /// Fully rounded — the floating bottom tab bar.
    case capsule
    /// Continuous rounded-rectangle with the given corner radius: the navigation bar and rail,
    /// whose corner is concentric with their tiles.
    case roundedRect(cornerRadius: CGFloat)
    /// A small floating label or control that takes the corner look from its own thickness.
    case pill
}

/// Renders the canonical Obsidian-Glass *bar* container: the `.raised` system material + the
/// `VPColor.glassTintRaised` fill + the single specular stroke (`specularBright → specularDim`,
/// top-leading → bottom-trailing) + the `.raised` elevation shadow, clipped to the requested shape.
///
/// Mirrors `GlassSurfaceModifier` but pins the tier to `.raised` (nav is always the raised plane)
/// and supports a `Capsule` silhouette, which `glassSurface(_:cornerRadius:)` cannot express.
/// Honors Reduce Transparency by swapping the translucent material for a solid dark fill.
struct VPChromeSurfaceModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    let shape: VPChromeShape
    var glass: VPInterfaceGlass? = nil
    /// Strength of the top rim and bottom shade (`VPSpecularEdge`); 0 leaves the hairline only.
    var rim: Double = 1
    private let elevation: VPElevation = .raised

    func body(content: Content) -> some View {
        switch shape {
        case .capsule:
            decorate(content, shape: Capsule())
        case .roundedRect(let cornerRadius):
            decorate(content, shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        case .pill:
            decorate(content, shape: VPPillShape())
        }
    }

    @ViewBuilder
    private func decorate<S: InsettableShape>(_ content: Content, shape: S) -> some View {
        chromeBase(content, shape: shape)
            .overlay { VPSpecularEdge(shape: shape, elevation: elevation, rim: rim) }
            // Keep the chrome itself shape-bounded without clipping descendant rendering.
            // Sidebar labels intentionally float outside the rail, and visionOS focus/hover
            // effects extend beyond their controls. Clipping the whole subtree here made those
            // affordances disappear even though the material and stroke were correctly shaped.
            .shadow(
                color: .black.opacity(elevation.shadow.opacity),
                radius: elevation.shadow.radius,
                y: elevation.shadow.y
            )
    }

    /// The chrome-bar *base* surface (behind the content, in front of the drop shadow).
    ///
    /// On visionOS the nav bars are floating **ornaments** (see `ContentView`'s `.ornament`
    /// attachments), i.e. outer surfaces detached from the window plane. Per Apple, genuine
    /// translucent window glass on an outer surface can only come from `glassBackgroundEffect`;
    /// a `Material` fill there renders as a flat gray/black slab on visionOS 27. We therefore give
    /// the bar a real native-glass base and layer a *light* obsidian tint on top of it — preserving
    /// the dark Obsidian-Glass character while restoring the glass's translucency and depth (rather
    /// than occluding it as the old `.regularMaterial` + `black 0.36` recipe did).
    ///
    /// On macOS the bar is nested inside the window via `safeAreaInset` and `glassBackgroundEffect`
    /// is unavailable, so the canonical Material recipe is preserved unchanged. Reduce Transparency
    /// swaps either path for a solid dark fill (`VPColor.contentPlane`).
    @ViewBuilder
    private func chromeBase<S: InsettableShape>(_ content: Content, shape: S) -> some View {
        let resolvedGlass = glass ?? VPAppearanceStore.shared.preferences.glass
        let daylight = VPColor.usesDaybreak && colorScheme == .light
        #if os(visionOS)
        let solid = reduceTransparency || resolvedGlass == .solid
        let tint = VPColor.nativeGlassTint.opacity(daylight ? (resolvedGlass == .light ? 0.86 : 0.94)
            : (resolvedGlass == .light ? 0.12 : 0.24))
        content
            .background { shape.fill(solid ? VPColor.contentPlane : tint) }
            .glassBackgroundEffect(in: shape, displayMode: solid ? .never : .always)
        #else
        content.background {
            ZStack {
                if reduceTransparency || resolvedGlass == .solid {
                    shape.fill(VPColor.contentPlane)
                } else {
                    shape.fill(elevation.material)
                    shape.fill(VPColor.nativeGlassTint.opacity(daylight ? 0.94 : (resolvedGlass == .light ? 0.18 : 0.36)))
                    shape.fill(elevation.tint)
                }
            }
        }
        #endif
    }
}

extension View {
    /// Applies the canonical Obsidian-Glass chrome-bar container (`.raised` tier).
    ///
    /// Use `.capsule` for the floating bottom tab bar and `.roundedRect(cornerRadius:)` for the
    /// vertical sidebar pill. Replaces the hand-rolled `.regularMaterial` + literal white
    /// `0.30 → 0.08` stroke + literal double black shadows in both bars.
    func vpChromeSurface(_ shape: VPChromeShape = .roundedRect(cornerRadius: VPRadius.surface), glass: VPInterfaceGlass? = nil,
                         rim: Double = 1) -> some View {
        modifier(VPChromeSurfaceModifier(shape: shape, glass: glass, rim: rim))
    }
}

// MARK: - Specular Edge

/// The one specular treatment for a glass edge: the design system's hairline lit from the
/// top-leading light, a brighter rim along the top edge where that light lands, and a soft
/// shade along the bottom edge so the slab reads as having thickness.
///
/// Three strokes on one shape: no blur, no material, no shadow. `rim` scales the top rim and
/// the bottom shade (0 leaves the hairline only). The app's contrast preference and the
/// system's Increase Contrast both strengthen the hairline.
struct VPSpecularEdge<S: InsettableShape>: View {
    @Environment(\.colorSchemeContrast) private var systemContrast

    let shape: S
    var elevation: VPElevation = .raised
    var rim: Double = 1

    var body: some View {
        let increased = systemContrast == .increased
        ZStack {
            shape.strokeBorder(
                LinearGradient(
                    colors: [increased ? VPColor.neutral.opacity(0.70) : elevation.strokeBright,
                             increased ? VPColor.neutral.opacity(0.40) : elevation.strokeDim],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: elevation.strokeWidth
            )
            if rim > 0 {
                shape.strokeBorder(
                    LinearGradient(
                        stops: [.init(color: .white.opacity(0.34 * rim), location: 0),
                                .init(color: .white.opacity(0), location: 0.42)],
                        startPoint: .top, endPoint: .bottom
                    ),
                    lineWidth: elevation.strokeWidth
                )
                shape.strokeBorder(
                    LinearGradient(
                        stops: [.init(color: .black.opacity(0), location: 0.58),
                                .init(color: .black.opacity(0.28 * rim), location: 1)],
                        startPoint: .top, endPoint: .bottom
                    ),
                    lineWidth: elevation.strokeWidth
                )
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Nav Selection Foreground Tokens

/// The foreground (glyph + label) tints for nav items, exposed so the bottom bar and sidebar tint
/// identically. Selected reads at full white; unselected lifts to `textTertiary` (0.60) — the
/// contrast floor the direction mandates (replacing ad-hoc 0.50 / 0.55).
enum VPNavForeground {
    /// Glyph + label tint for the selected nav item.
    static var selected: Color { VPColor.neutral }
    /// Glyph + label tint for an unselected nav item (0.60 — the minimum contrast floor).
    static var unselected: Color { VPColor.usesDaybreak ? VPColor.textSecondary : .white.opacity(0.74) }

    /// Convenience selector.
    static func tint(isSelected: Bool) -> Color { isSelected ? selected : unselected }
}

/// Shared visual values for selected navigation and segmented-control pills. Keeping these in one
/// place prevents one control from drifting back toward the heavy red-outline treatment.
enum VPNavSelectionStyle {
    static let accentTintOpacity: Double = 0.10
    static let hairlineWidth: CGFloat = 0.75
    /// A chosen card's outline and tick (journey J48): the plum of the selected chips.
    static var cardOutline: Color { VPColor.accent.opacity(0.6) }
    static var tick: Color { VPColor.accent }
}

extension View {
    /// One look for a chosen card (journey J48): its own shape with the plum selection fill
    /// and outline; unchosen cards keep a quiet fill and hairline. Chips use `.selected`.
    func vpSelectableCard(selected: Bool, cornerRadius: CGFloat = VPRadius.control) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return background {
            if selected {
                VPNavSelectionBackground(isSelected: true, shape: shape)
            } else {
                shape.fill(VPColor.neutral.opacity(0.055))
            }
        }
        .overlay {
            shape.strokeBorder(selected ? VPNavSelectionStyle.cardOutline : VPColor.neutral.opacity(0.12),
                               lineWidth: selected ? 1.5 : 1)
                .allowsHitTesting(false)
        }
    }
}

// MARK: - Nav Selection Background

/// The canonical *selection* fill: a refined glass shape + a restrained inner accent tint + a
/// neutral specular hairline. Unselected renders clear.
///
/// This is the one selected look for chips, segmented controls and cards across the app, and
/// the base of the navigation bar's tab tile (`VPNavTabTile`, which adds the bar's own light
/// and mark). It REPLACES the solid `LinearGradient.vpAccent` pills/circles (the opaque red
/// slab). Drop it into a `.background { }` on the item content; size is inherited from that frame.
///
/// Honors Reduce Transparency (solid dark glass instead of a translucent fill).
struct VPNavSelectionBackground<S: InsettableShape>: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    let isSelected: Bool
    let shape: S

    /// Specular hairline weight: separates the glass without turning the perimeter into a brand
    /// outline (which read as red side brackets at compact tab sizes).
    var body: some View {
        if isSelected {
            ZStack {
                // Subtle glass fill (not an opaque slab) — keeps the substrate reading through.
                if reduceTransparency || VPAppearanceStore.shared.preferences.glass == .solid {
                    shape.fill(VPColor.contentPlane)
                } else {
                    shape.fill(VPColor.neutral.opacity(0.08))
                }
                // Restrained inner tint carries selection; the stronger white foreground does the
                // rest. The perimeter stays neutral so it cannot read as red brackets.
                shape.fill(VPColor.accent.opacity(VPNavSelectionStyle.accentTintOpacity))
                shape.strokeBorder(
                    LinearGradient(
                        colors: [VPColor.specularBright, VPColor.specularDim],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: VPNavSelectionStyle.hairlineWidth
                )
            }
        } else {
            shape.fill(.clear)
        }
    }
}

extension View {
    /// Applies the canonical nav-selection background for a `Capsule`-shaped item (bottom tab pill).
    func vpNavItemSelection(isSelected: Bool) -> some View {
        background { VPNavSelectionBackground(isSelected: isSelected, shape: Capsule()) }
    }

    /// Applies the canonical nav-selection background for an arbitrary item shape (e.g. a
    /// `Circle` for the sidebar icon, or a `RoundedRectangle`).
    func vpNavItemSelection<S: InsettableShape>(isSelected: Bool, shape: S) -> some View {
        background { VPNavSelectionBackground(isSelected: isSelected, shape: shape) }
    }
}

// MARK: - Nav Tab Tile (the bar's own selection)

/// Where a selected tab's accent mark sits: under the label in the bottom bar, on the leading
/// edge in the sidebar rail.
enum VPNavTabMarkEdge { case bottom, leading }

/// Numbers for the tab tile, in one place so the bar, the rail and their tests agree.
enum VPNavTabTileStyle {
    /// Length and thickness of the accent mark.
    static let markLength: CGFloat = 18
    static let markThickness: CGFloat = 3
    /// Distance from the tile's edge to the mark.
    static let markInset: CGFloat = 5
    /// The top-lit sheen over the selection fill.
    static let sheenOpacity: Double = 0.10
    /// The fill a pressed tab shows on top of its tile.
    static let pressedOpacity: Double = 0.14
    static let pressedScale: CGFloat = 0.96
    static let disabledOpacity: Double = 0.38
}

/// The navigation bar's selected tab: the app's selection fill in the tile's shape, lit from
/// above (a sheen and a specular rim along the top edge) and marked with a short accent bar,
/// so selection reads from shape and position as well as from colour.
///
/// The accent stays a mark, never a filled slab or a perimeter glow. Unselected renders nothing.
/// Honors Reduce Transparency (through `VPNavSelectionBackground`) and Increase Contrast.
struct VPNavTabTile<S: InsettableShape>: View {
    let isSelected: Bool
    let shape: S
    var mark: VPNavTabMarkEdge = .bottom
    /// 1 at the standard chrome size; the mark scales with the bar.
    var scale: CGFloat = 1

    var body: some View {
        if isSelected {
            ZStack {
                VPNavSelectionBackground(isSelected: true, shape: shape)
                shape.fill(
                    LinearGradient(
                        colors: [VPColor.neutral.opacity(VPNavTabTileStyle.sheenOpacity), VPColor.neutral.opacity(0)],
                        startPoint: .top, endPoint: .center
                    )
                )
                VPSpecularEdge(shape: shape, elevation: .rest, rim: 1.4)
            }
            .overlay(alignment: mark == .bottom ? .bottom : .leading) {
                let length = VPNavTabTileStyle.markLength * scale, thickness = VPNavTabTileStyle.markThickness * scale
                VPPillShape()
                    .fill(VPColor.accentLight)
                    .frame(width: mark == .bottom ? length : thickness, height: mark == .bottom ? thickness : length)
                    .padding(mark == .bottom ? .bottom : .leading, VPNavTabTileStyle.markInset * scale)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// Pressed and disabled looks for a navigation tab. The gaze highlight stays the system's hover
/// effect, shaped to the tile by the caller; this style never draws a hover of its own.
struct VPNavTabButtonStyle<S: Shape>: ButtonStyle {
    /// The tile's shape in the button's own bounds.
    let shape: S

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, shape: shape)
    }

    private struct Face: View {
        let configuration: Configuration
        let shape: S
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

        var body: some View {
            let still = VPAppearanceStore.shared.preferences.motion.reducesMotion(system: systemReduceMotion)
            configuration.label
                .overlay {
                    shape.fill(VPColor.neutral.opacity(configuration.isPressed ? VPNavTabTileStyle.pressedOpacity : 0))
                        .allowsHitTesting(false)
                }
                .scaleEffect(configuration.isPressed && !still ? VPNavTabTileStyle.pressedScale : 1)
                .opacity(isEnabled ? 1 : VPNavTabTileStyle.disabledOpacity)
                .animation(still ? nil : VPMotion.snappy, value: configuration.isPressed)
        }
    }
}

/// A shape drawn inside its bounds less a distance from each side. Left and right are physical
/// sides: a caller with a leading or trailing gap resolves it against the layout direction.
struct VPSideInsetShape<S: Shape>: Shape {
    let shape: S
    var left: CGFloat = 0
    var right: CGFloat = 0
    var top: CGFloat = 0
    var bottom: CGFloat = 0
    /// Left and right are meant as said: SwiftUI would otherwise mirror the shape right to left.
    var layoutDirectionBehavior: LayoutDirectionBehavior { .fixed }

    func path(in rect: CGRect) -> Path {
        let inner = CGRect(x: rect.minX + left, y: rect.minY + top,
                           width: max(0, rect.width - left - right), height: max(0, rect.height - top - bottom))
        return shape.path(in: inner)
    }
}
