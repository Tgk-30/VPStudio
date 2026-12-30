import SwiftUI

// MARK: - Glass Surface

/// Restrained content surfaces over native window glass, with one edge and a small depth shadow.
///
/// Respects Reduce Transparency by swapping the translucent material for a solid fill.
struct GlassSurfaceModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    let elevation: VPElevation
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return content
            .background {
                ZStack {
                    if reduceTransparency || VPAppearanceStore.shared.preferences.glass == .solid {
                        shape.fill(VPColor.contentPlane)
                    } else {
                        #if os(visionOS)
                        if VPSurfacePolicy.usesMaterial(onVisionOS: true, elevation: elevation) {
                            shape.fill(elevation.material)
                        }
                        shape.fill(VPColor.nativeGlassTint.opacity(VPSurfacePolicy.tintOpacity(
                            glass: VPAppearanceStore.shared.preferences.glass, elevation: elevation
                        )))
                        #else
                        shape.fill(elevation.material)
                        shape.fill(elevation.tint)
                        #endif
                    }
                }
            }
            .overlay {
                shape.strokeBorder(
                    LinearGradient(
                        colors: [elevation.strokeBright, elevation.strokeDim],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: elevation.strokeWidth
                )
                .allowsHitTesting(false)
            }
            .clipShape(shape)
            .shadow(
                color: .black.opacity(elevation.shadow.opacity),
                radius: elevation.shadow.radius,
                y: elevation.shadow.y
            )
    }
}

extension View {
    /// Applies the canonical Obsidian-Glass surface for the given depth tier.
    func glassSurface(_ elevation: VPElevation = .raised, cornerRadius: CGFloat = VPRadius.card) -> some View {
        modifier(GlassSurfaceModifier(elevation: elevation, cornerRadius: cornerRadius))
    }
}

// MARK: - Interactive (hover / focus)

/// One hover model, not three. On visionOS we defer to the system `.hoverEffect(.lift)` (gaze-
/// driven) instead of stacking a custom scale + z-translation + spring that would fight the
/// system gesture driver. A subtle custom scale is used only where the system effect is absent.
/// Honors Reduce Motion.
struct VPInteractiveModifier: ViewModifier {
    #if os(visionOS)
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    private var reduceMotion: Bool { VPAppearanceStore.shared.preferences.motion.reducesMotion(system: systemReduceMotion) }
    #endif

    func body(content: Content) -> some View {
        #if os(visionOS)
        // Reduce Motion: use the static highlight instead of the animated lift.
        content.hoverEffect(reduceMotion ? .highlight : .lift)
        #else
        content.modifier(VPMacHoverModifier())
        #endif
    }
}

#if !os(visionOS)
private struct VPMacHoverModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    private var reduceMotion: Bool { VPAppearanceStore.shared.preferences.motion.reducesMotion(system: systemReduceMotion) }
    @State private var hovering = false
    func body(content: Content) -> some View {
        content
            .scaleEffect(hovering && !reduceMotion ? VPMotion.hoverLift : 1.0)
            .animation(VPMotion.snappy, value: hovering)
            .onHover { hovering = $0 }
    }
}
#endif

extension View {
    /// Standard interactive affordance (hover/focus lift) for tappable glass surfaces.
    func vpInteractive() -> some View { modifier(VPInteractiveModifier()) }
}

// MARK: - Background

/// App background: system material + broad neutral depth bands + a lifted "content plane"
/// vignette that keeps on-glass text legible without turning Apple Environment windows into a
/// fully opaque black slab. Replaces the legacy `VPMenuBackground` for migrated screens.
struct VPBackground: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(VPMenuBackgroundIntensityPolicy.appStorageKey)
    private var backgroundIntensity = VPMenuBackgroundIntensityPolicy.defaultValue

    /// When true, the full-window `.regularMaterial` layer is omitted on visionOS. The main
    /// content window already supplies native window glass (`ContentView` applies
    /// `glassBackgroundEffect`), so a second full-screen material stacked beneath it is redundant
    /// blur work — a top lag source when it also underlies a scrolling screen like Discover. The
    /// cheap obsidian color gradients are always kept, preserving the dark-glass look. macOS has no
    /// window glass, so this flag has no effect there.
    var suppressesMaterial: Bool = false

    private var omitsWindowMaterial: Bool {
        #if os(visionOS)
        suppressesMaterial
        #else
        false
        #endif
    }

    var body: some View {
        let airy = VPAppearanceStore.shared.preferences.glass == .light
        let daylight = VPColor.usesDaybreak && colorScheme == .light
        ZStack {
            if reduceTransparency || VPAppearanceStore.shared.preferences.glass == .solid {
                LinearGradient(
                    colors: [
                        VPColor.contentPlane, VPColor.abyss, VPColor.void,
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            } else {
                if !omitsWindowMaterial {
                    Rectangle().fill(.regularMaterial)
                }

                LinearGradient(
                    colors: [
                        VPColor.contentPlane.opacity(daylight ? 0.94 : airy ? 0.54 : 0.92),
                        VPColor.abyss.opacity(daylight ? 0.94 : airy ? 0.48 : 0.90),
                        VPColor.void.opacity(daylight ? 0.94 : airy ? 0.58 : 0.96),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                if VPAppearanceStore.shared.preferences.backdrop != .plain {
                    LinearGradient(
                        colors: [.clear, VPColor.accent.opacity(0.08), VPColor.abyss.opacity(0.15)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    )
                    .opacity(VPAppearanceStore.shared.preferences.backdrop.strength * VPMenuBackgroundIntensityPolicy.clamped(backgroundIntensity))
                }
            }
        }
        .ignoresSafeArea()
    }
}

/// The title page's background: Home's window background (B7, adopted
/// 2026-12-21). It fills the whole window, the bottom inset under the tab
/// ornament included (VPBackground ignores the safe area).
struct DetailPageBackground: View {
    var body: some View { VPBackground(suppressesMaterial: true) }
}

/// Browse by Service, service and franchise pages: the same background.
struct ServicePageBackground: View {
    var body: some View { VPBackground(suppressesMaterial: true) }
}

/// The title page's own surface: its background under everything, then the
/// bottom scrim's inset. One modifier so a test mounts the real chain.
struct DetailPageSurface: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background { DetailPageBackground() }
            .safeAreaInset(edge: .bottom) {
                VPBottomViewportScrim(height: SeriesDetailPresentationPolicy.bottomViewportInset)
            }
    }
}

/// Environment management uses the same depth and personalization as the rest of the browser.
struct VPEnvironmentBackdrop: View {
    var includesMaterial: Bool = true

    var body: some View {
        VPBackground(suppressesMaterial: !includesMaterial)
    }
}

struct VPEnvironmentListRowBackground: View {
    @Environment(\.accessibilityReduceTransparency) private var systemReduceTransparency
    /// Tests render both looks; the app always follows the system setting.
    var reduceTransparencyOverride: Bool?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: VPRadius.chip, style: .continuous)
        if reduceTransparencyOverride ?? systemReduceTransparency {
            shape
                .fill(VPColor.usesDaybreak ? VPColor.contentPlane : Color(red: 0.046, green: 0.052, blue: 0.060))
        } else {
            shape
                .fill(VPColor.nativeGlassTint.opacity(0.26))
                .overlay {
                    shape.strokeBorder(VPColor.neutral.opacity(0.18), lineWidth: 1)
                }
        }
    }
}
