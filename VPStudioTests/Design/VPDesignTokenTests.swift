import Testing
import Foundation
import SwiftUI
@testable import VPStudio

@Suite("VPDesign tokens")
struct VPDesignTokenTests {

    // MARK: Contrast (the H2 adversarial concern — verified over the dark content-plane baseline)

    @Test func onGlassTextMeetsContrastOverContentPlane() {
        let bg = VPContrast.contentPlaneRGB
        let o = VPColor.onGlassTextOpacities
        let primary = VPContrast.whiteTextRatio(opacity: o.primary, overR: bg.r, overG: bg.g, overB: bg.b)
        let secondary = VPContrast.whiteTextRatio(opacity: o.secondary, overR: bg.r, overG: bg.g, overB: bg.b)
        let tertiary = VPContrast.whiteTextRatio(opacity: o.tertiary, overR: bg.r, overG: bg.g, overB: bg.b)

        #expect(primary >= 4.5)   // titles/body clear AA comfortably
        #expect(secondary >= 4.5) // secondary body still clears AA (was the failing 0.4–0.5 case)
        #expect(tertiary >= 4.5)  // all on-glass text tokens clear AA over the content plane
        #expect(primary > secondary)
        #expect(secondary > tertiary)
    }

    @Test func contrastRatioMathIsSane() {
        let whiteOnBlack = VPContrast.ratio(
            VPContrast.relativeLuminance(r: 1, g: 1, b: 1),
            VPContrast.relativeLuminance(r: 0, g: 0, b: 0)
        )
        #expect(whiteOnBlack > 20.9 && whiteOnBlack < 21.1) // canonical 21:1
    }

    // MARK: Tap targets (visionOS HIG)

    @Test func minTapTargetMeetsVisionOSMinimum() {
        #expect(VPSpace.minTapTarget >= 60)
    }

    // MARK: Scales

    @Test func spacingScaleIsStrictlyIncreasing() {
        let s = [VPSpace.micro, VPSpace.tight, VPSpace.snug, VPSpace.normal, VPSpace.roomy, VPSpace.section, VPSpace.hero]
        #expect(s == s.sorted())
        #expect(Set(s).count == s.count)
    }

    @Test func radiusScaleIsStrictlyIncreasing() {
        let r = [VPRadius.chip, VPRadius.control, VPRadius.card, VPRadius.surface, VPRadius.modal]
        #expect(r == r.sorted())
        #expect(Set(r).count == r.count)
    }

    // MARK: Elevation (3 tiers grade depth consistently)

    @Test func elevationTiersGradeDepthUpward() {
        #expect(VPElevation.rest.shadow.radius < VPElevation.raised.shadow.radius)
        #expect(VPElevation.raised.shadow.radius < VPElevation.hero.shadow.radius)
        #expect(VPElevation.rest.shadow.opacity < VPElevation.raised.shadow.opacity)
        #expect(VPElevation.raised.shadow.opacity < VPElevation.hero.shadow.opacity)
        #expect(VPElevation.rest.strokeWidth < VPElevation.raised.strokeWidth)
        #expect(VPElevation.raised.strokeWidth < VPElevation.hero.strokeWidth)
    }

    // MARK: Feature flag

    @Test func contentSurfacesDoNotStackWindowBlurAndHighContrastKeepsItsEdges() {
        #expect(!VPSurfacePolicy.usesMaterial(onVisionOS: true, elevation: .rest))
        #expect(!VPSurfacePolicy.usesMaterial(onVisionOS: true, elevation: .raised))
        #expect(VPSurfacePolicy.usesMaterial(onVisionOS: true, elevation: .hero))
        for elevation: VPElevation in [.rest, .raised, .hero] {
            #expect(VPSurfacePolicy.usesMaterial(onVisionOS: false, elevation: elevation))
            #expect(VPSurfacePolicy.edgeOpacity(contrast: .high, elevation: elevation) == VPInterfaceContrast.high.strokeOpacity)
            #expect(VPSurfacePolicy.edgeOpacity(contrast: .soft, elevation: elevation) < VPSurfacePolicy.edgeOpacity(contrast: .standard, elevation: elevation))
            #expect(VPSurfacePolicy.tintOpacity(glass: .light, elevation: elevation) < VPSurfacePolicy.tintOpacity(glass: .balanced, elevation: elevation))
        }
        #expect(VPInterfaceGlass.light.windowOpacity < VPInterfaceGlass.balanced.windowOpacity)
        #expect(VPInterfaceGlass.balanced.windowOpacity < VPInterfaceGlass.solid.windowOpacity)
        #expect(VPFont.sectionHeaderTracking == 0)
    }

    @Test func featureFlagKeyIsStable() {
        #expect(VPDesignFlags.useObsidianGlassKey == "useObsidianGlass")
    }

    // MARK: Corner preference on the system's own buttons

    /// The outline asked of the system for its `.bordered` buttons, compared by value: the shape's
    /// own `path(in:)` is only the outline once a button draws it (run 91 found every corner covered).
    /// This proves nothing on screen. The title bar ignores the request (candidate 91's frames), so
    /// the title page draws its own buttons: `DaybreakChromeTests.theBarButtonsAreDrawnInTheChosenCorners`.
    @Test func systemButtonsFollowTheCornerPreference() {
        #expect(VPInterfaceCorners.round.buttonBorder == .capsule, "Circular: the system's circle")
        #expect(VPInterfaceCorners.standard.buttonBorder == .roundedRectangle(radius: VPRadius.pill(44, corners: .standard)))
        #expect(VPInterfaceCorners.sharp.buttonBorder == .roundedRectangle(radius: VPRadius.pill(44, corners: .sharp)))
        #expect(VPInterfaceCorners.sharp.buttonBorder != VPInterfaceCorners.standard.buttonBorder)
        // Boxy is nearly square, the default is a squircle: rounded, but well short of the 22 pt of a circle.
        #expect(VPRadius.pill(44, corners: .sharp) <= 8)
        #expect(VPRadius.pill(44, corners: .standard) >= 10 && VPRadius.pill(44, corners: .standard) <= 16)
    }

    // MARK: Legacy accent aliases (token teardown invariant)

    @Test func legacyAccentAliasesMatchCanonicalTokens() {
        // GlassCard's legacy accent names now alias VPColor — this locks the byte-identity so a
        // later change to either side can't silently re-introduce a split-token divergence.
        #expect(Color.vpRed == VPColor.accent)
        #expect(Color.vpRedLight == VPColor.accentLight)
    }
}
