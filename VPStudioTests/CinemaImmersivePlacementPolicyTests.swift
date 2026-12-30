import Foundation
import Testing
import simd
@testable import VPStudio

#if os(visionOS)
// MARK: - Constants

@Suite("CinemaImmersivePlacementPolicy — Constants")
struct CinemaImmersivePlacementPolicyConstantsTestsCinemaimmersiveplacementpolicytests {

    @Test("fallbackEyeHeight is plausible for seated VR")
    func fallbackEyeHeightPlausible() {
        let h = CinemaImmersivePlacementPolicy.fallbackEyeHeight
        #expect(h >= 1.0)
        #expect(h <= 2.0)
        #expect(h == 1.55)
    }

    @Test("backdropRadius is positive")
    func backdropRadiusPositive() {
        #expect(CinemaImmersivePlacementPolicy.backdropRadius > 0)
        #expect(CinemaImmersivePlacementPolicy.backdropRadius == 26)
    }

    @Test("floorWidth is positive")
    func floorWidthPositive() {
        #expect(CinemaImmersivePlacementPolicy.floorWidth > 0)
        #expect(CinemaImmersivePlacementPolicy.floorWidth == 18)
    }

    @Test("floorDepth is positive")
    func floorDepthPositive() {
        #expect(CinemaImmersivePlacementPolicy.floorDepth > 0)
        #expect(CinemaImmersivePlacementPolicy.floorDepth == 18)
    }

    @Test("wallWidth is positive")
    func wallWidthPositive() {
        #expect(CinemaImmersivePlacementPolicy.wallWidth > 0)
        #expect(CinemaImmersivePlacementPolicy.wallWidth == 18)
    }

    @Test("wallHeight is positive")
    func wallHeightPositive() {
        #expect(CinemaImmersivePlacementPolicy.wallHeight > 0)
        #expect(CinemaImmersivePlacementPolicy.wallHeight == 7)
    }

    @Test("ceilingHeight is positive")
    func ceilingHeightPositive() {
        #expect(CinemaImmersivePlacementPolicy.ceilingHeight > 0)
        #expect(CinemaImmersivePlacementPolicy.ceilingHeight == 4.4)
    }

    @Test("sideWallDepth is positive")
    func sideWallDepthPositive() {
        #expect(CinemaImmersivePlacementPolicy.sideWallDepth > 0)
        #expect(CinemaImmersivePlacementPolicy.sideWallDepth == 18)
    }

    @Test("sideWallThickness is positive and thin")
    func sideWallThicknessPositive() {
        let t = CinemaImmersivePlacementPolicy.sideWallThickness
        #expect(t > 0)
        #expect(t < 1.0)
        #expect(t == 0.04)
    }

    @Test("floorYOffset is negative (below origin)")
    func floorYOffsetBelowOrigin() {
        #expect(CinemaImmersivePlacementPolicy.floorYOffset < 0)
        #expect(CinemaImmersivePlacementPolicy.floorYOffset == -1.45)
    }

    @Test("rearWallZOffset is negative (behind origin)")
    func rearWallZOffsetBehindOrigin() {
        #expect(CinemaImmersivePlacementPolicy.rearWallZOffset < 0)
        #expect(CinemaImmersivePlacementPolicy.rearWallZOffset == -8.5)
    }

    @Test("sideWallXOffset is positive")
    func sideWallXOffsetPositive() {
        #expect(CinemaImmersivePlacementPolicy.sideWallXOffset > 0)
        #expect(CinemaImmersivePlacementPolicy.sideWallXOffset == 9)
    }

    @Test("frameThickness is positive and small")
    func frameThicknessPositive() {
        let t = CinemaImmersivePlacementPolicy.frameThickness
        #expect(t > 0)
        #expect(t < 1.0)
        #expect(t == 0.08)
    }

    @Test("frameDepth is positive and small")
    func frameDepthPositive() {
        let d = CinemaImmersivePlacementPolicy.frameDepth
        #expect(d > 0)
        #expect(d < 1.0)
        #expect(d == 0.06)
    }

    @Test("screenBackplatePadding is positive and small")
    func screenBackplatePaddingPositive() {
        let p = CinemaImmersivePlacementPolicy.screenBackplatePadding
        #expect(p > 0)
        #expect(p < 1.0)
        #expect(p == 0.18)
    }

    @Test("screenForwardOffset is positive and small")
    func screenForwardOffsetPositive() {
        let o = CinemaImmersivePlacementPolicy.screenForwardOffset
        #expect(o > 0)
        #expect(o < 1.0)
        #expect(o == 0.012)
    }

    @Test("seatingRows is positive")
    func seatingRowsPositive() {
        #expect(CinemaImmersivePlacementPolicy.seatingRows > 0)
        #expect(CinemaImmersivePlacementPolicy.seatingRows == 5)
    }

    @Test("seatsPerRow is positive")
    func seatsPerRowPositive() {
        #expect(CinemaImmersivePlacementPolicy.seatsPerRow > 0)
        #expect(CinemaImmersivePlacementPolicy.seatsPerRow == 9)
    }
}

// MARK: - safeHorizontalForward

@Suite("CinemaImmersivePlacementPolicy — safeHorizontalForward")
struct CinemaImmersivePlacementPolicySafeHorizontalForwardTestsCinemaimmersiveplacementpolicytests {

    @Test("Standard forward column returns normalized forward")
    func standardForwardColumn() {
        // Identity matrix column 2: looking down +Z in local space,
        // which means world forward is -Z
        let column = SIMD4<Float>(0, 0, 1, 0)
        let result = CinemaImmersivePlacementPolicy.safeHorizontalForward(from: column)
        #expect(result.x.isApproximatelyEqual(to: 0, tolerance: 1e-6))
        #expect(result.y == 0)
        #expect(result.z.isApproximatelyEqual(to: -1, tolerance: 1e-6))
    }

    @Test("Looking backward column returns +Z")
    func lookingBackwardColumn() {
        let column = SIMD4<Float>(0, 0, -1, 0)
        let result = CinemaImmersivePlacementPolicy.safeHorizontalForward(from: column)
        #expect(result.x.isApproximatelyEqual(to: 0, tolerance: 1e-6))
        #expect(result.y == 0)
        #expect(result.z.isApproximatelyEqual(to: 1, tolerance: 1e-6))
    }

    @Test("Looking right column returns +X")
    func lookingRightColumn() {
        let column = SIMD4<Float>(-1, 0, 0, 0)
        let result = CinemaImmersivePlacementPolicy.safeHorizontalForward(from: column)
        #expect(result.x.isApproximatelyEqual(to: 1, tolerance: 1e-6))
        #expect(result.y == 0)
        #expect(result.z.isApproximatelyEqual(to: 0, tolerance: 1e-6))
    }

    @Test("Looking left column returns -X")
    func lookingLeftColumn() {
        let column = SIMD4<Float>(1, 0, 0, 0)
        let result = CinemaImmersivePlacementPolicy.safeHorizontalForward(from: column)
        #expect(result.x.isApproximatelyEqual(to: -1, tolerance: 1e-6))
        #expect(result.y == 0)
        #expect(result.z.isApproximatelyEqual(to: 0, tolerance: 1e-6))
    }

    @Test("Diagonal forward-right is normalized")
    func diagonalForwardRight() {
        let column = SIMD4<Float>(-1, 0, 1, 0)
        let result = CinemaImmersivePlacementPolicy.safeHorizontalForward(from: column)
        let expectedLength = sqrt(result.x * result.x + result.z * result.z)
        #expect(expectedLength.isApproximatelyEqual(to: 1, tolerance: 1e-5))
        #expect(result.x > 0)
        #expect(result.z < 0)
        #expect(result.y == 0)
    }

    @Test("Zero column returns fallback (0, 0, -1)")
    func zeroColumnReturnsFallback() {
        let column = SIMD4<Float>(0, 0, 0, 0)
        let result = CinemaImmersivePlacementPolicy.safeHorizontalForward(from: column)
        #expect(result == SIMD3<Float>(0, 0, -1))
    }

    @Test("Near-zero column returns fallback")
    func nearZeroColumnReturnsFallback() {
        let tiny = Float.leastNonzeroMagnitude / 2
        let column = SIMD4<Float>(tiny, 0, tiny, 0)
        let result = CinemaImmersivePlacementPolicy.safeHorizontalForward(from: column)
        #expect(result == SIMD3<Float>(0, 0, -1))
    }

    @Test("Y component is ignored")
    func yComponentIgnored() {
        let column = SIMD4<Float>(0, 100, 1, 0)
        let result = CinemaImmersivePlacementPolicy.safeHorizontalForward(from: column)
        #expect(result.y == 0)
        #expect(result.z < 0)
    }

    @Test("W component is ignored")
    func wComponentIgnored() {
        let column = SIMD4<Float>(0, 0, 1, 999)
        let result = CinemaImmersivePlacementPolicy.safeHorizontalForward(from: column)
        #expect(result.z.isApproximatelyEqual(to: -1, tolerance: 1e-6))
    }

    @Test("Negative column values are handled correctly")
    func negativeColumnValues() {
        let column = SIMD4<Float>(-3, 0, -4, 0)
        let result = CinemaImmersivePlacementPolicy.safeHorizontalForward(from: column)
        // candidate = (3, 0, 4), length = 5
        #expect(result.x.isApproximatelyEqual(to: 3.0 / 5.0, tolerance: 1e-5))
        #expect(result.y == 0)
        #expect(result.z.isApproximatelyEqual(to: 4.0 / 5.0, tolerance: 1e-5))
    }
}

// MARK: - screenPosition

@Suite("CinemaImmersivePlacementPolicy — screenPosition")
struct CinemaImmersivePlacementPolicyScreenPositionTests {

    @MainActor
    @Test("Old width, depth, tilt and eye offsets cannot move the screen")
    func ignoresManualGeometry() {
        for offset in [SIMD3<Double>(1, 0.2, 0.5), [0, 0, -1], [-2, 2, 10], [0.5, -0.1, -10]] {
            let settings = CinemaSettings(screenWidth: 9, screenDistance: 0.25, screenHeight: 4,
                screenTilt: 15, seatOffset: offset, loadPersisted: false)
            for head in [nil, matrix_identity_float4x4] {
                let result = CinemaImmersivePlacementPolicy.screenPosition(settings: settings, headTransform: head)
                let eyeY: Float = head == nil ? 1.55 : 0
                #expect(simd_length(result.position - [0, eyeY + 2.12, -8.4]) < 0.0001)
                #expect(simd_length(result.lookAt - [0, eyeY + 2.12, 0]) < 0.0001)
            }
        }
    }

    @MainActor
    @Test("The upright wall uses opening yaw, not head pitch or a tilt preference")
    func translatedAndRotatedHead() {
        let settings = CinemaSettings(loadPersisted: false)
        for pitch in [Float(-0.7), 0, 0.3] {
            for yaw in [Float(0), .pi / 2, -.pi / 2, .pi] {
                let turn = simd_quatf(angle: yaw, axis: [0, 1, 0])
                var head = simd_float4x4(turn * simd_quatf(angle: pitch, axis: [1, 0, 0]))
                head.columns.3 = [2, 1.7, -3, 1]
                let result = CinemaImmersivePlacementPolicy.screenPosition(settings: settings, headTransform: head)
                let target = SIMD3<Float>(2, 3.82, -3)
                #expect(simd_length(result.lookAt - target) < 0.0001)
                #expect(simd_length(result.position - (target + turn.act([0, 0, -8.4]))) < 0.0001)
                #expect(CinemaImmersivePlacementPolicy.eyePosition(head) == [2, 1.7, -3])
            }
        }
    }
}

// MARK: - shouldShowBackdrop

@Suite("CinemaImmersivePlacementPolicy — shouldShowBackdrop")
struct CinemaImmersivePlacementPolicyShouldShowBackdropTestsCinemaimmersiveplacementpolicytests {

    // visionOS 27: only Full immersion encloses the viewer, so only Full shows
    // the opaque backdrop sphere. Mixed keeps the physical room and Progressive
    // is a portal — neither draws the enclosing backdrop.
    @Test("Returns false for mixed style regardless of darkness")
    func mixedStyleAboveThreshold() {
        #expect(CinemaImmersivePlacementPolicy.shouldShowBackdrop(immersionStyleRaw: "mixed", environmentDarkness: 0.06) == false)
        #expect(CinemaImmersivePlacementPolicy.shouldShowBackdrop(immersionStyleRaw: "mixed", environmentDarkness: 0.5) == false)
        #expect(CinemaImmersivePlacementPolicy.shouldShowBackdrop(immersionStyleRaw: "mixed", environmentDarkness: 1.0) == false)
    }

    @Test("Returns true for full style with darkness above threshold")
    func fullStyleAboveThreshold() {
        #expect(CinemaImmersivePlacementPolicy.shouldShowBackdrop(immersionStyleRaw: "full", environmentDarkness: 0.06) == true)
        #expect(CinemaImmersivePlacementPolicy.shouldShowBackdrop(immersionStyleRaw: "full", environmentDarkness: 0.5) == true)
        #expect(CinemaImmersivePlacementPolicy.shouldShowBackdrop(immersionStyleRaw: "full", environmentDarkness: 1.0) == true)
    }

    @Test("Returns false for progressive style regardless of darkness")
    func progressiveStyleAboveThreshold() {
        #expect(CinemaImmersivePlacementPolicy.shouldShowBackdrop(immersionStyleRaw: "progressive", environmentDarkness: 0.06) == false)
        #expect(CinemaImmersivePlacementPolicy.shouldShowBackdrop(immersionStyleRaw: "progressive", environmentDarkness: 0.5) == false)
        #expect(CinemaImmersivePlacementPolicy.shouldShowBackdrop(immersionStyleRaw: "progressive", environmentDarkness: 1.0) == false)
    }

    @Test("Returns false when darkness is at or below 0.05")
    func darknessAtOrBelowThreshold() {
        #expect(CinemaImmersivePlacementPolicy.shouldShowBackdrop(immersionStyleRaw: "mixed", environmentDarkness: 0.05) == false)
        #expect(CinemaImmersivePlacementPolicy.shouldShowBackdrop(immersionStyleRaw: "full", environmentDarkness: 0.05) == false)
        #expect(CinemaImmersivePlacementPolicy.shouldShowBackdrop(immersionStyleRaw: "progressive", environmentDarkness: 0.05) == false)
        #expect(CinemaImmersivePlacementPolicy.shouldShowBackdrop(immersionStyleRaw: "mixed", environmentDarkness: 0.0) == false)
        #expect(CinemaImmersivePlacementPolicy.shouldShowBackdrop(immersionStyleRaw: "full", environmentDarkness: -0.1) == false)
    }

    @Test("Returns false for invalid immersion style regardless of darkness")
    func invalidStyle() {
        #expect(CinemaImmersivePlacementPolicy.shouldShowBackdrop(immersionStyleRaw: "invalid", environmentDarkness: 0.5) == false)
        #expect(CinemaImmersivePlacementPolicy.shouldShowBackdrop(immersionStyleRaw: "", environmentDarkness: 1.0) == false)
        #expect(CinemaImmersivePlacementPolicy.shouldShowBackdrop(immersionStyleRaw: "half", environmentDarkness: 0.5) == false)
    }

    @Test("Returns false for invalid style even with darkness below threshold")
    func invalidStyleBelowThreshold() {
        #expect(CinemaImmersivePlacementPolicy.shouldShowBackdrop(immersionStyleRaw: "invalid", environmentDarkness: 0.01) == false)
    }
}

// MARK: - backdropOpacity

@Suite("CinemaImmersivePlacementPolicy — backdropOpacity")
struct CinemaImmersivePlacementPolicyBackdropOpacityTestsCinemaimmersiveplacementpolicytests {

    @Test("Clamps values below 0.18 to 0.18")
    func clampsBelowMinimum() {
        #expect(CinemaImmersivePlacementPolicy.backdropOpacity(for: 0.0) == 0.18)
        #expect(CinemaImmersivePlacementPolicy.backdropOpacity(for: 0.05) == 0.18)
        #expect(CinemaImmersivePlacementPolicy.backdropOpacity(for: 0.17) == 0.18)
        #expect(CinemaImmersivePlacementPolicy.backdropOpacity(for: 0.18) == 0.18)
        #expect(CinemaImmersivePlacementPolicy.backdropOpacity(for: -1.0) == 0.18)
    }

    @Test("Passes through values between 0.18 and 1.0")
    func passesThroughMidRange() {
        #expect(CinemaImmersivePlacementPolicy.backdropOpacity(for: 0.25).isApproximatelyEqual(to: 0.25, tolerance: 1e-6))
        #expect(CinemaImmersivePlacementPolicy.backdropOpacity(for: 0.5).isApproximatelyEqual(to: 0.5, tolerance: 1e-6))
        #expect(CinemaImmersivePlacementPolicy.backdropOpacity(for: 0.75).isApproximatelyEqual(to: 0.75, tolerance: 1e-6))
        #expect(CinemaImmersivePlacementPolicy.backdropOpacity(for: 1.0).isApproximatelyEqual(to: 1.0, tolerance: 1e-6))
    }

    @Test("Clamps values above 1.0 to 1.0")
    func clampsAboveMaximum() {
        #expect(CinemaImmersivePlacementPolicy.backdropOpacity(for: 1.1) == 1.0)
        #expect(CinemaImmersivePlacementPolicy.backdropOpacity(for: 2.0) == 1.0)
        #expect(CinemaImmersivePlacementPolicy.backdropOpacity(for: 100.0) == 1.0)
    }
}

// MARK: - Helpers

extension Float {
    func isApproximatelyEqual(to other: Float, tolerance: Float) -> Bool {
        abs(self - other) <= tolerance
    }
}
#endif
