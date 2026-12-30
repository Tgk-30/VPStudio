import Foundation
import Testing
@testable import VPStudio

@Suite("CustomEnvironmentScreenFallbackPolicy")
struct CustomEnvironmentScreenFallbackPolicyTests {
    @Test
    func productionTraversalLimitsBoundDepthNodeWorkAndBoundsEvaluation() {
        let limits = CustomEnvironmentTraversalLimits.production

        #expect(limits.maximumEntityCount == 4_096)
        #expect(limits.maximumDepth == 64)
        #expect(limits.maximumCandidateEvaluations == 256)
        #expect(limits.maximumCandidateEvaluations < limits.maximumEntityCount)
    }

    @Test
    func traversalLimitsFailClosedToAtLeastOneRootAndNoNegativeBudgets() {
        let limits = CustomEnvironmentTraversalLimits(
            maximumEntityCount: 0,
            maximumDepth: -1,
            maximumCandidateEvaluations: -1
        )

        #expect(limits.maximumEntityCount == 1)
        #expect(limits.maximumDepth == 0)
        #expect(limits.maximumCandidateEvaluations == 0)
    }

    @Test
    func discoveredScreenUsesEnvironmentScreenWithoutIssuePanel() {
        let decision = CustomEnvironmentScreenFallbackPolicy.decision(hasDiscoveredScreen: true)

        #expect(decision == .useDiscoveredScreen)
        #expect(!CustomEnvironmentScreenFallbackPolicy.showsEnvironmentIssue(for: decision))
    }

    @Test
    func missingScreenUsesFallbackScreenWithoutIssuePanel() {
        let decision = CustomEnvironmentScreenFallbackPolicy.decision(hasDiscoveredScreen: false)

        #expect(decision == .useFallbackScreenWithoutError)
        #expect(!CustomEnvironmentScreenFallbackPolicy.showsEnvironmentIssue(for: decision))
        #expect(CustomEnvironmentScreenFallbackPolicy.missingScreenLogSuffix == "using fallback video screen")
    }

    @Test
    func subtitleYUsesWorldBoundsBottomWithoutDoubleCountingScreenCenter() {
        let personalScreenHeight: Float = 3.375
        let screenBottom = CustomEnvironmentScreenFallbackPolicy.fallbackScreenBottomY(
            centerY: ImmersiveControlsPolicy.fallbackEyeHeight,
            height: personalScreenHeight
        )
        let subtitleY = CustomEnvironmentScreenFallbackPolicy.subtitleY(worldBoundsMinY: screenBottom)

        #expect(CustomEnvironmentScreenFallbackPolicy.subtitleBottomGap == 0.15)
        #expect(screenBottom == ImmersiveControlsPolicy.fallbackEyeHeight - (personalScreenHeight / 2))
        #expect(subtitleY == screenBottom - CustomEnvironmentScreenFallbackPolicy.subtitleBottomGap)
        #expect(subtitleY < screenBottom)
    }

    @Test
    func likelyScreenEntityNameMatchesCommonUsdNamingConventions() {
        let names = [
            "MovieScreen",
            "screen_mesh",
            "Screen001",
            "cinemaDisplay01",
            "VideoSurface",
            "wallTV01",
            "HDRScreenPlane"
        ]

        for name in names {
            #expect(CustomEnvironmentScreenFallbackPolicy.isLikelyScreenEntityName(name))
        }
    }

    @Test
    func likelyScreenEntityNameRejectsEmbeddedOrUnrelatedNames() {
        let names = [
            "windscreen",
            "screensaver",
            "preview",
            "floor",
            "window",
            "wallpaper"
        ]

        for name in names {
            #expect(!CustomEnvironmentScreenFallbackPolicy.isLikelyScreenEntityName(name))
        }
    }

    @Test
    func inheritedScreenCandidateRequiresAThinLandscapeSurface() {
        let cinemaPlane = CustomEnvironmentScreenFallbackPolicy.inheritedScreenCandidateScore(
            extents: SIMD3<Float>(6.0, 3.375, 0.02)
        )
        let decorativeCube = CustomEnvironmentScreenFallbackPolicy.inheritedScreenCandidateScore(
            extents: SIMD3<Float>(2, 2, 2)
        )
        let portraitPanel = CustomEnvironmentScreenFallbackPolicy.inheritedScreenCandidateScore(
            extents: SIMD3<Float>(1, 3, 0.02)
        )

        #expect(cinemaPlane != nil)
        #expect(decorativeCube == nil)
        #expect(portraitPanel == nil)
    }

    @Test
    func inheritedScreenCandidatePrefersTheLargerSixteenByNinePlane() {
        let display = CustomEnvironmentScreenFallbackPolicy.inheritedScreenCandidateScore(
            extents: SIMD3<Float>(8.0, 4.5, 0.02)
        )
        let smallFrameInsert = CustomEnvironmentScreenFallbackPolicy.inheritedScreenCandidateScore(
            extents: SIMD3<Float>(2.0, 1.0, 0.02)
        )

        #expect(display != nil)
        #expect(smallFrameInsert != nil)
        #expect(display! > smallFrameInsert!)
    }
}
