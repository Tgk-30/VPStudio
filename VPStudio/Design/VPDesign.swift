import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

// MARK: - Feature Flag

/// Gate for the "Obsidian Glass" design system. Migrated screens branch on this so the
/// revamp can roll out screen-by-screen with a safe fallback to the legacy UI.
///
/// Defaults to `true` (show the new design). Flip to `false` to fall back to the legacy
/// presentation on migrated screens.
///
/// For reactive use inside a `View`, read it via `@AppStorage(VPDesignFlags.useObsidianGlassKey)`
/// so SwiftUI re-evaluates when it changes — the static accessor below is for non-reactive checks.
enum VPDesignFlags {
    static let useObsidianGlassKey = "useObsidianGlass"

    static var useObsidianGlass: Bool {
        UserDefaults.standard.object(forKey: useObsidianGlassKey) as? Bool ?? true
    }
}

// MARK: - Color Tokens

/// The "Obsidian Glass" palette: glossy-black substrate, frosted glass tints layered ON system
/// materials (never replacing them), a single specular gloss, and a restrained red accent used
/// as a glow. On-glass text tokens are tuned for ≥4.5:1 contrast over the lifted content plane.
enum VPColor {
    private struct Palette {
        let void: Color
        let abyss: Color
        let contentPlane: Color
    }
    private static let studio = Palette(void: Color(red: 0.020, green: 0.024, blue: 0.039), abyss: Color(red: 0.035, green: 0.043, blue: 0.067), contentPlane: Color(red: 0.060, green: 0.070, blue: 0.105))
    private static let midnight = Palette(void: Color(red: 0.015, green: 0.033, blue: 0.055), abyss: Color(red: 0.026, green: 0.053, blue: 0.080), contentPlane: Color(red: 0.045, green: 0.080, blue: 0.115))
    private static let aurora = Palette(
        void: Color(red: 13.0 / 255, green: 15.0 / 255, blue: 26.0 / 255),
        abyss: Color(red: 15.0 / 255, green: 18.0 / 255, blue: 31.0 / 255),
        contentPlane: Color(red: 23.0 / 255, green: 23.0 / 255, blue: 41.0 / 255)
    )
    private static let warm = Palette(void: Color(red: 0.045, green: 0.022, blue: 0.035), abyss: Color(red: 0.070, green: 0.033, blue: 0.050), contentPlane: Color(red: 0.105, green: 0.060, blue: 0.080))
    private static let daybreakLight = Palette(
        void: Color(red: 0.914, green: 0.933, blue: 0.976),
        abyss: Color(red: 0.876, green: 0.905, blue: 0.961),
        contentPlane: Color(red: 0.973, green: 0.978, blue: 0.996)
    )
    private static let daybreak = Palette(
        void: adaptive(dark: studio.void, light: daybreakLight.void),
        abyss: adaptive(dark: studio.abyss, light: daybreakLight.abyss),
        contentPlane: adaptive(dark: studio.contentPlane, light: daybreakLight.contentPlane)
    )
    /// A test renders another palette without changing the shared appearance:
    /// task-local, so only that test's task sees it and parallel renders don't.
    /// Nil in the app, which always uses the shared store.
    @TaskLocal static var themeOverride: VPInterfaceTheme?
    private static var currentTheme: VPInterfaceTheme { themeOverride ?? VPAppearanceStore.shared.preferences.theme }

    private static var palette: Palette { palette(for: currentTheme) }
    private static func palette(for theme: VPInterfaceTheme) -> Palette {
        switch theme {
        case .studio: studio
        case .midnight: midnight
        case .aurora: aurora
        case .warm: warm
        case .daybreak: daybreak
        }
    }

    static var usesDaybreak: Bool { currentTheme == .daybreak }

    /// Resolve in the receiving surface, not the preference store. A cinema
    /// overlay can keep its dark colors while the nearby browser is light.
    private static func adaptive(dark: Color, light: Color) -> Color {
        #if canImport(UIKit)
        let dark = UIColor(dark), light = UIColor(light)
        return Color(uiColor: UIColor { $0.userInterfaceStyle == .light ? light : dark })
        #elseif canImport(AppKit)
        let dark = NSColor(dark), light = NSColor(light)
        return Color(nsColor: NSColor(name: nil) {
            $0.bestMatch(from: [.aqua, .darkAqua]) == .aqua ? light : dark
        })
        #else
        return dark
        #endif
    }

    private static let ink = Color(red: 0.085, green: 0.116, blue: 0.187)
    private static let daySecondary = Color(red: 0.240, green: 0.286, blue: 0.391)
    private static let dayTertiary = Color(red: 0.316, green: 0.353, blue: 0.440)
    private static let dayDisabled = Color(red: 0.51, green: 0.55, blue: 0.63)
    private static let dayPrimaryText = adaptive(dark: .white.opacity(0.96), light: ink)
    private static let daySecondaryText = adaptive(dark: .white.opacity(0.76), light: daySecondary)
    private static let dayTertiaryText = adaptive(dark: .white.opacity(0.60), light: dayTertiary)
    private static let dayDisabledText = adaptive(dark: .white.opacity(0.34), light: dayDisabled)
    private static let dayNeutral = adaptive(dark: .white, light: ink)
    private static let dayGlass = adaptive(dark: .black, light: Color(red: 0.973, green: 0.978, blue: 0.996))
    private static let dayOnPrimary = adaptive(dark: studio.void, light: .white)
    private static let daySuccess = adaptive(dark: darkSuccess, light: Color(red: 0.05, green: 0.36, blue: 0.20))
    private static let dayWarning = adaptive(dark: darkWarning, light: Color(red: 0.48, green: 0.27, blue: 0.02))
    private static let dayDanger = adaptive(dark: darkDanger, light: Color(red: 0.65, green: 0.12, blue: 0.22))
    private static let dayInfo = adaptive(dark: darkInfo, light: Color(red: 0.07, green: 0.34, blue: 0.62))

    private static func darkAccentPair(_ choice: VPInterfaceAccent) -> (Color, Color) {
        switch choice {
        case .theme, .rose: return (Color(red: 1, green: 0.16, blue: 0.33), Color(red: 1, green: 0.35, blue: 0.35))
        case .violet: return (Color(red: 0.68, green: 0.50, blue: 1), Color(red: 0.83, green: 0.68, blue: 1))
        case .cyan: return (Color(red: 0.25, green: 0.82, blue: 1), Color(red: 0.55, green: 0.92, blue: 1))
        case .green: return (Color(red: 0.32, green: 0.87, blue: 0.60), Color(red: 0.60, green: 0.96, blue: 0.76))
        case .amber: return (Color(red: 1, green: 0.70, blue: 0.25), Color(red: 1, green: 0.85, blue: 0.52))
        }
    }

    private static let lightAccentPairs: [VPInterfaceAccent: (Color, Color)] = [
        .violet: (Color(red: 0.30, green: 0.22, blue: 0.66), Color(red: 0.40, green: 0.29, blue: 0.73)),
        .cyan: (Color(red: 0.02, green: 0.33, blue: 0.48), Color(red: 0.04, green: 0.39, blue: 0.54)),
        .rose: (Color(red: 0.61, green: 0.14, blue: 0.32), Color(red: 0.67, green: 0.21, blue: 0.36)),
        .green: (Color(red: 0.06, green: 0.35, blue: 0.24), Color(red: 0.10, green: 0.40, blue: 0.28)),
        .amber: (Color(red: 0.47, green: 0.27, blue: 0.04), Color(red: 0.53, green: 0.32, blue: 0.05)),
    ]
    private static let dayAccentPairs: [VPInterfaceAccent: (Color, Color)] = Dictionary(
        uniqueKeysWithValues: lightAccentPairs.map { choice, light in
            let dark = darkAccentPair(choice)
            return (choice, (adaptive(dark: dark.0, light: light.0), adaptive(dark: dark.1, light: light.1)))
        }
    )
    private static let dayOnAccent = adaptive(dark: textOnDarkAccent, light: .white)

    private static func accentChoice(for p: VPAppearancePreferences) -> VPInterfaceAccent {
        guard p.accent == .theme else { return p.accent }
        switch p.theme {
        case .daybreak, .aurora: return .violet
        case .midnight: return .cyan
        case .studio, .warm: return .rose
        }
    }

    private static var accentPair: (Color, Color) {
        let p = VPAppearanceStore.shared.preferences
        let choice = accentChoice(for: p)
        if p.theme == .daybreak, let adapted = dayAccentPairs[choice] {
            return adapted
        }
        return darkAccentPair(choice)
    }

    /// The gallery samples a candidate preset without changing the shared
    /// store. Daybreak previews its light browser, even in a dark window.
    static func appearanceSample(for preferences: VPAppearancePreferences)
        -> (canvas: Color, panel: Color, accent: Color, ink: Color) {
        let isLight = preferences.theme == .daybreak
        let references = isLight ? daybreakLight : palette(for: preferences.theme)
        let choice = accentChoice(for: preferences)
        return (references.void, references.contentPlane,
                (isLight ? lightAccentPairs[choice]?.0 : nil) ?? darkAccentPair(choice).0,
                isLight ? ink : .white.opacity(0.85))
    }

    // Glossy-black bases (the world behind glass)
    static var void: Color { palette.void }
    static var abyss: Color { palette.abyss }
    /// Slightly lifted region painted behind content so dark-on-glass text keeps contrast even
    /// when the visionOS passthrough behind the window is bright.
    static var contentPlane: Color { palette.contentPlane }
    #if os(visionOS)
    /// The native detail bar uses light glyphs even over Daybreak content.
    static var detailNavigationPlane: Color { usesDaybreak ? studio.contentPlane : contentPlane }
    #endif

    // Glass tints — layered as a fill ON a system material, never as the whole background.
    // NOTE (bright-room contrast): over a very bright visionOS passthrough, the `.rest` tier is
    // the thinnest material, so `textTertiary` on a bare `.rest` surface should be validated
    // on-device. The rest tint is kept a touch higher for a minimum opacity floor.
    static var glassTintRest: Color   { neutral.opacity(0.08) }
    static var glassTintRaised: Color { neutral.opacity(0.11) }
    static var glassTintHero: Color   { neutral.opacity(0.14) }
    static var nativeGlassTint: Color { usesDaybreak ? dayGlass : .black }
    static var neutral: Color { usesDaybreak ? dayNeutral : .white }
    static var primaryActionFill: Color { neutral }
    /// Bright status colors disappear on the light look's panels.
    static func status(_ bright: Color, light: Color) -> Color { usesDaybreak ? light : bright }
    static var textOnPrimaryAction: Color { usesDaybreak ? dayOnPrimary : void }

    // The single specular gloss (top-leading bright → bottom-trailing dim, one light source).
    static var specularBright: Color { neutral.opacity(VPAppearanceStore.shared.preferences.contrast.strokeOpacity) }
    static var specularDim: Color { neutral.opacity(0.06) }

    // Accent (VP red — a glow, used sparingly: selection, primary CTA, live progress).
    static var accent: Color { accentPair.0 }
    static var accentLight: Color { accentPair.1 }
    static var accentGlow: Color { accent.opacity(0.45) }
    /// Canonical accent gradient (the single source of truth the legacy `LinearGradient.vpAccent`
    /// now aliases to).
    static var accentGradient: LinearGradient { LinearGradient(
        colors: [accent, accentLight],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    ) }

    // Ambient backdrop orbs (blurred, behind glass).
    static let orbBlue   = Color(red: 0.08, green: 0.42, blue: 0.94)
    static let orbPurple = Color(red: 0.72, green: 0.24, blue: 0.96)
    static let orbRed    = Color(red: 0.96, green: 0.18, blue: 0.36)

    // Semantic state colors (tuned for dark glass).
    private static let darkSuccess = Color(red: 0.30, green: 0.86, blue: 0.55)
    private static let darkWarning = Color(red: 1.00, green: 0.68, blue: 0.22)
    private static let darkDanger  = Color(red: 1.00, green: 0.40, blue: 0.42)
    private static let darkInfo    = Color(red: 0.45, green: 0.72, blue: 1.00)
    static var success: Color { usesDaybreak ? daySuccess : darkSuccess }
    static var warning: Color { usesDaybreak ? dayWarning : darkWarning }
    static var danger: Color { usesDaybreak ? dayDanger : darkDanger }
    static var info: Color { usesDaybreak ? dayInfo : darkInfo }
    static var live: Color { accent }

    // On-glass text (contrast verified over `contentPlane` — see VPContrast + tests).
    static var textPrimary: Color   { usesDaybreak ? dayPrimaryText : .white.opacity(0.96) }
    static var textSecondary: Color { usesDaybreak ? daySecondaryText : .white.opacity(0.76) }
    static var textTertiary: Color  { usesDaybreak ? dayTertiaryText : .white.opacity(0.60) }
    static var textDisabled: Color  { usesDaybreak ? dayDisabledText : .white.opacity(0.34) }
    private static let textOnDarkAccent = Color(red: 0.020, green: 0.024, blue: 0.039)
    static var textOnAccent: Color { usesDaybreak ? dayOnAccent : textOnDarkAccent }

    /// Raw white-opacity values for the on-glass text tokens, exposed for contrast tests.
    static let onGlassTextOpacities: (primary: Double, secondary: Double, tertiary: Double) =
        (0.96, 0.76, 0.60)
}

/// The words an empty field shows on the browser's pages. The system's placeholder grey is made for its
/// own glass; on the app's pages it was 1.5 to 1 in the light theme and 2.3 to 1 in the dark one.
extension Text {
    static func fieldPrompt(_ words: LocalizedStringKey) -> Text { Text(words).foregroundStyle(VPColor.textSecondary) }
    @_disfavoredOverload
    static func fieldPrompt(_ words: String) -> Text { Text(words).foregroundStyle(VPColor.textSecondary) }
}

// MARK: - Typography Tokens

/// Semantic type scale. Built on SwiftUI text styles so it scales with Dynamic Type (visionOS
/// users adjust system text size); weights/designs are overridden per role. This fixes the
/// "hard-coded point sizes" accessibility gap.
enum VPFont {
    static let displayHero   = Font.system(.largeTitle, design: .default).weight(.bold)
    static let title1        = Font.system(.title, design: .default).weight(.bold)
    static let title2        = Font.system(.title2, design: .default).weight(.semibold)
    static let sectionHeader = Font.system(.headline, design: .default).weight(.semibold)
    static let rowTitle      = Font.system(.headline, design: .default)
    static let body          = Font.system(.body, design: .default)
    static let bodyEmphasis  = Font.system(.body, design: .default).weight(.medium)
    static let label         = Font.system(.subheadline, design: .default).weight(.medium)
    static let caption       = Font.system(.footnote, design: .default)
    static let captionEmph   = Font.system(.footnote, design: .default).weight(.semibold)
    static let micro         = Font.system(.caption2, design: .default).weight(.medium)

    /// Tracking for uppercase section headers.
    static let sectionHeaderTracking: CGFloat = 0
}

private struct VPScaledFont: ViewModifier {
    @ScaledMetric private var size: CGFloat
    let weight: Font.Weight
    let design: Font.Design

    init(size: CGFloat, weight: Font.Weight, design: Font.Design, style: Font.TextStyle) {
        _size = ScaledMetric(wrappedValue: size, relativeTo: style)
        self.weight = weight
        self.design = design
    }

    func body(content: Content) -> some View { content.font(.system(size: size, weight: weight, design: design)) }
}

extension View {
    /// A size of our own that still grows with the viewer's text. `.font(.system(size:))` stays as it is at every setting.
    /// Large words grow gently, like the system's Large Title.
    func vpScaledFont(_ size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default,
                      relativeTo style: Font.TextStyle = .largeTitle) -> some View {
        modifier(VPScaledFont(size: size, weight: weight, design: design, style: style))
    }
}

// MARK: - Spacing & Radius Tokens

/// 8pt baseline grid.
enum VPSpace {
    static let micro: CGFloat   = 4
    static let tight: CGFloat   = 8
    static let snug: CGFloat    = 12
    static let normal: CGFloat  = 16
    static let roomy: CGFloat   = 24
    static let section: CGFloat = 32
    static let hero: CGFloat    = 48

    /// Apple's minimum comfortable interactive target on visionOS.
    static let minTapTarget: CGFloat = 60
}

enum VPRadius {
    /// Small marks inside a row or card: thumbnails, skeleton lines, key caps.
    static var tag: CGFloat { VPAppearanceStore.shared.preferences.corners.radius(8) }
    static var chip: CGFloat { VPAppearanceStore.shared.preferences.corners.radius(12) }
    static var control: CGFloat { VPAppearanceStore.shared.preferences.corners.radius(16) }
    /// The plate behind a subtitle line, in the window and in the rooms.
    static var caption: CGFloat { VPAppearanceStore.shared.preferences.corners.radius(10) }
    static var card: CGFloat { VPAppearanceStore.shared.preferences.corners.radius(22) }
    static var surface: CGFloat { VPAppearanceStore.shared.preferences.corners.radius(28) }
    static var modal: CGFloat { VPAppearanceStore.shared.preferences.corners.radius(34) }

    /// The corner of a pill-like control (button, chip, tab tile) from its own thickness, so
    /// every such control keeps one proportion: boxy, a squircle (the default) or a capsule.
    /// At the usual sizes the default equals the tokens: 60 pt gives `control`, 45 pt `chip`.
    /// Past `pillThicknessLimit` the corner stops growing: a tall, multi-line button at the
    /// largest text sizes stays a rounded rectangle and does not cut into its first line.
    static func pill(_ thickness: CGFloat,
                     corners: VPInterfaceCorners = VPAppearanceStore.shared.preferences.corners) -> CGFloat {
        guard thickness.isFinite, thickness > 0 else { return 0 }
        return min(thickness, pillThicknessLimit) * corners.pillFraction
    }
    static let pillThicknessLimit: CGFloat = 72

    /// Concentric corners. A surface that wraps a shape takes the shape's radius plus the gap
    /// between them; a shape set inside a surface takes the surface's radius minus the gap.
    /// Two nested corners never share one number.
    static func outer(_ inner: CGFloat, gap: CGFloat) -> CGFloat { max(0, inner + max(0, gap)) }
    static func inner(_ outer: CGFloat, gap: CGFloat) -> CGFloat { max(0, outer - max(0, gap)) }
}

extension VPInterfaceCorners {
    /// A pill-like control's corner as a fraction of its thickness. One half is a capsule.
    var pillFraction: CGFloat {
        switch self {
        case .sharp: 0.12
        case .standard: 4.0 / 15.0
        case .round: 0.5
        }
    }

    /// The outline of the system's own bordered buttons, bar buttons (Back, Share) included.
    /// The system asks for one fixed corner, not a proportion: a bar button is 44 pt, so this
    /// is the corner `VPPillShape` gives a 44 pt control. Circular leaves it to the system.
    var buttonBorder: ButtonBorderShape {
        self == .round ? .capsule : .roundedRectangle(radius: VPRadius.pill(44, corners: self))
    }
}

/// The one silhouette for pill-like chrome and controls: the navigation bar's tiles, buttons,
/// chips. It follows the corner preference (boxy, in-between or circular; in-between is a
/// squircle, circular a capsule) and always uses continuous corners.
///
/// Create it inside a view's body: the default reads the preference there, so a change redraws.
/// Pass `radius` for a corner that must be concentric with another shape (`VPRadius.inner`).
struct VPPillShape: InsettableShape {
    var corners: VPInterfaceCorners
    var radius: CGFloat?
    private var inset: CGFloat = 0

    init(corners: VPInterfaceCorners = VPAppearanceStore.shared.preferences.corners, radius: CGFloat? = nil) {
        self.corners = corners
        self.radius = radius
    }

    /// The corner this shape draws in a rectangle of the given size.
    func cornerRadius(in size: CGSize) -> CGFloat {
        let side = min(size.width, size.height) - 2 * inset
        guard side.isFinite, side > 0 else { return 0 }
        let wanted = radius.map { $0 - inset } ?? VPRadius.pill(side, corners: corners)
        return min(side / 2, max(0, wanted))
    }

    func path(in rect: CGRect) -> Path {
        let corner = cornerRadius(in: rect.size)
        let rect = rect.insetBy(dx: inset, dy: inset)
        guard rect.width > 0, rect.height > 0 else { return Path() }
        if corner >= min(rect.width, rect.height) / 2 - 0.01 {
            return Capsule(style: .continuous).path(in: rect)
        }
        return Path(roundedRect: rect, cornerRadius: corner, style: .continuous)
    }

    func inset(by amount: CGFloat) -> VPPillShape {
        var shape = self
        shape.inset += amount
        return shape
    }
}

// MARK: - Elevation Tokens (3 perceptual tiers)

/// Three perceptual depth tiers (collapsed from an over-fit five). Nearer / more important =
/// thicker, more opaque material + brighter specular + deeper shadow. Premium feel comes from
/// the *contrast between* tiers, not their count.
enum VPElevation {
    case rest   // rows, chips, badges — on a surface
    case raised // cards, nav, sheets
    case hero   // hovered, modal, the most prominent surface

    /// System material providing blur/vibrancy. Nearer tier = MORE opaque (thicker).
    var material: Material {
        if VPAppearanceStore.shared.preferences.glass == .light {
            switch self { case .rest: return .ultraThinMaterial; case .raised: return .thinMaterial; case .hero: return .regularMaterial }
        }
        switch self {
        case .rest:   return .ultraThinMaterial
        case .raised: return .regularMaterial
        case .hero:   return .thickMaterial
        }
    }

    /// Dark/glass tint layered on top of the material for the glossy-black look.
    var tint: Color {
        switch self {
        case .rest:   return VPColor.glassTintRest
        case .raised: return VPColor.glassTintRaised
        case .hero:   return VPColor.glassTintHero
        }
    }

    var strokeBright: Color {
        VPColor.neutral.opacity(VPSurfacePolicy.edgeOpacity(contrast: VPAppearanceStore.shared.preferences.contrast, elevation: self))
    }
    var strokeDim: Color { VPColor.specularDim }

    var strokeWidth: CGFloat {
        switch self {
        case .rest:   return 0.75
        case .raised: return 1.0
        case .hero:   return 1.25
        }
    }

    /// (color opacity, radius, y-offset) for the drop shadow. Deeper tier = larger spread.
    var shadow: (opacity: Double, radius: CGFloat, y: CGFloat) {
        switch self {
        case .rest:   return (0.08, 6, 2)
        case .raised: return (0.14, 12, 5)
        case .hero:   return (0.22, 20, 9)
        }
    }
}

/// Content surfaces sit inside native window glass. Only the foremost tier needs another blur.
enum VPSurfacePolicy {
    static func usesMaterial(onVisionOS: Bool, elevation: VPElevation) -> Bool {
        if !onVisionOS { return true }
        switch elevation { case .rest, .raised: return false; case .hero: return true }
    }

    static func edgeOpacity(contrast: VPInterfaceContrast, elevation: VPElevation) -> Double {
        if contrast == .high { return contrast.strokeOpacity }
        let base: Double
        switch elevation { case .rest: base = 0.10; case .raised: base = 0.16; case .hero: base = 0.22 }
        return contrast == .soft ? base * 0.65 : base
    }

    static func tintOpacity(glass: VPInterfaceGlass, elevation: VPElevation) -> Double {
        let base: Double
        switch elevation { case .rest: base = 0.10; case .raised: base = 0.18; case .hero: base = 0.24 }
        return glass == .light ? base * 0.55 : base
    }
}

// MARK: - Motion Tokens

/// One spring family. Things settle; they don't bounce.
enum VPMotion {
    static let snappy = Animation.spring(response: 0.30, dampingFraction: 0.82)
    static let smooth = Animation.spring(response: 0.45, dampingFraction: 0.85)
    static let calm   = Animation.spring(response: 0.60, dampingFraction: 0.90)

    /// How far an interactive surface lifts toward the viewer on hover.
    static let hoverLift: CGFloat = 1.04
}

// MARK: - Contrast Utility (for tokens + tests)

/// WCAG relative-luminance contrast, used to validate on-glass text tokens against the lifted
/// content plane (the dark-theme baseline). Pure, testable.
enum VPContrast {
    /// sRGB relative luminance of an (r,g,b) in 0...1.
    static func relativeLuminance(r: Double, g: Double, b: Double) -> Double {
        func lin(_ c: Double) -> Double { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    }

    static func ratio(_ l1: Double, _ l2: Double) -> Double {
        let hi = max(l1, l2), lo = min(l1, l2)
        return (hi + 0.05) / (lo + 0.05)
    }

    /// Contrast of white text at the given opacity composited over an opaque background color.
    /// (White over dark → the higher the opacity, the brighter the composite.)
    static func whiteTextRatio(opacity: Double, overR: Double, overG: Double, overB: Double) -> Double {
        let fr = opacity * 1.0 + (1 - opacity) * overR
        let fg = opacity * 1.0 + (1 - opacity) * overG
        let fb = opacity * 1.0 + (1 - opacity) * overB
        let fgLum = relativeLuminance(r: fr, g: fg, b: fb)
        let bgLum = relativeLuminance(r: overR, g: overG, b: overB)
        return ratio(fgLum, bgLum)
    }

    /// The content-plane baseline used as the worst-case dark background for on-glass text.
    static let contentPlaneRGB: (r: Double, g: Double, b: Double) = (0.060, 0.070, 0.105)
}
