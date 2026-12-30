#if os(visionOS)
import Foundation
import RealityKit
import simd
import Testing
@testable import VPStudio

@Suite("Immersive controls attachment")
@MainActor
struct ImmersiveControlsAttachmentTests {
    @Test func aPanelThatArrivesAfterTheAnchorMountsAndKeepsItsPosition() {
        let anchor = Entity()
        ImmersiveControlsAttachment.synchronize(nil, under: anchor)
        #expect(anchor.children.isEmpty)
        let panel = Entity()
        ImmersiveControlsAttachment.synchronize(panel, under: anchor)
        #expect(panel.parent === anchor && anchor.children.count == 1)
        let position = SIMD3<Float>(0.125, -0.19, -1.3)
        panel.position = position
        ImmersiveControlsAttachment.synchronize(panel, under: anchor)
        #expect(panel.position == position && anchor.children.count == 1)
    }

    @Test func aRecreatedPanelReplacesTheOldOneAndCanBeHidden() {
        let anchor = Entity()
        let first = Entity()
        let second = Entity()
        ImmersiveControlsAttachment.synchronize(first, under: anchor)
        ImmersiveControlsAttachment.synchronize(second, under: anchor)
        #expect(first.parent == nil)
        #expect(second.parent === anchor && anchor.children.count == 1)
        ImmersiveControlsAttachment.synchronize(nil, under: anchor)
        #expect(second.parent == nil && anchor.children.isEmpty)
    }

    @Test func nativeRoomControlsGrowAwayFromTheDockedPicture() throws {
        let eye: SIMD3<Float> = [0.65, 1.6, 0.4]
        let picture: SIMD3<Float> = [1.8, 1.7, -7.8]
        let orientation = simd_quatf(angle: 0.22, axis: [0, 1, 0])
            * simd_quatf(angle: -0.18, axis: [1, 0, 0])
        let size = CGSize(width: 5.7, height: 3.2)
        let launcher = BoundingBox(min: [-0.26, -0.03, 0], max: [0.26, 0.03, 0])
        let deck = BoundingBox(min: [-0.26, -0.12, 0], max: [0.26, 0.12, 0])
        let placements = try [launcher, deck].map {
            try #require(CinemaImmersivePlacementPolicy.nativeRoomControlsPlacement(
                eye: eye, screen: picture, orientation: orientation, screenSize: size, bounds: $0
            ))
        }
        let up = orientation.act([0, 1, 0])
        let launcherTop = placements[0].position + up * (launcher.max.y * placements[0].scale)
        let deckTop = placements[1].position + up * (deck.max.y * placements[1].scale)
        #expect(simd_distance(launcherTop, deckTop) < 0.0001)

        let pictureBottomRay = picture - up * (Float(size.height) / 2) - eye
        let normal = orientation.act([0, 0, 1])
        let fraction = simd_dot(deckTop - eye, normal) / simd_dot(pictureBottomRay, normal)
        #expect(fraction > 0 && fraction < 1)
        let displacement = deckTop - (eye + pictureBottomRay * fraction)
        #expect(abs(simd_dot(displacement, up) + 0.13) < 0.0001)
        #expect((0.69...1.19).contains(deck.extents.x * placements[1].scale))
    }

    @Test func unmeasuredNativeRoomControlsDoNotPublishAnInvalidTransform() {
        #expect(CinemaImmersivePlacementPolicy.nativeRoomControlsPlacement(
            eye: [0, 1.55, 0], screen: [0, 1.55, -5], orientation: simd_quatf(),
            screenSize: CGSize(width: 5, height: 3), bounds: BoundingBox(min: .zero, max: .zero)
        ) == nil)
    }

    /// A wide picture used to send the launcher and tall pages beside it, to the edge of the view.
    @Test(arguments: [Float(0.04), 0.17, 0.26])
    func aWidePictureKeepsTheLauncherAndTallPagesCentredBelowIt(halfHeight: Float) throws {
        let eye: SIMD3<Float> = [0, 1.6, 0]
        let screen: SIMD3<Float> = [0, 1.6, -4]
        let bounds = BoundingBox(min: [-0.26, -halfHeight, 0], max: [0.26, halfHeight, 0])
        let placement = try #require(CinemaImmersivePlacementPolicy.nativeRoomControlsPlacement(
            eye: eye, screen: screen, orientation: simd_quatf(angle: 0, axis: [1, 0, 0]),
            screenSize: CGSize(width: 6, height: 3.375), bounds: bounds
        ))
        let depth = eye.z - placement.position.z
        #expect(depth > 0 && abs(placement.position.x) < 0.0001)
        let top = (placement.position.y + bounds.max.y * placement.scale - eye.y) / depth
        let bottom = (placement.position.y + bounds.min.y * placement.scale - eye.y) / depth
        #expect(top < -(3.375 / 2) / 4)
        #expect(bottom >= -CinemaImmersivePlacementPolicy.panelMaximumDrop - 0.0001)
    }

    @Test(arguments: [Float(0.17), 0.26])
    func widestSeatFitsTheEntirePanelUnderThePicture(halfHeight: Float) throws {
        let eye: SIMD3<Float> = [0, 1.6, 0]
        let screen: SIMD3<Float> = [0, 2.7, -3.5]
        let orientation = simd_quatf(angle: atan2(1.1, 3.5) + 8 * .pi / 180, axis: [1, 0, 0])
        let size = CGSize(width: 10, height: 5.625)
        let bounds = BoundingBox(min: [-0.26, -halfHeight, 0], max: [0.26, halfHeight, 0])
        let placement = try #require(CinemaImmersivePlacementPolicy.nativeRoomControlsPlacement(
            eye: eye, screen: screen, orientation: orientation, screenSize: size, bounds: bounds
        ))
        let up = orientation.act([0, 1, 0])
        let right = orientation.act([1, 0, 0])
        let bottomOfPicture = screen - up * Float(size.height / 2) - eye
        let pictureBottomSlope = bottomOfPicture.y / -bottomOfPicture.z
        #expect(placement.scale.isFinite && placement.scale > 0)
        for x in [bounds.min.x, bounds.max.x] {
            for y in [bounds.min.y, bounds.max.y] {
                let corner = placement.position + (right * x + up * y) * placement.scale - eye
                #expect(corner.z < 0)
                let slope = corner.y / -corner.z
                #expect(slope < pictureBottomSlope)
                #expect(slope >= -CinemaImmersivePlacementPolicy.panelMaximumDrop - 0.0001)
            }
        }
    }

    @Test func nativeBoundsTakeTheNewLayoutSizeInsteadOfThePreviousMenu() {
        let measured = BoundingBox(min: [-0.25, -0.12, -0.01], max: [0.27, 0.12, 0.01])
        let changed = CinemaImmersivePlacementPolicy.nativeRoomControlsBounds(measured, layout: CGSize(width: 0.76, height: 0.46))
        #expect(abs(changed.extents.x - 0.76) < 0.0001)
        #expect(abs(changed.extents.y - 0.46) < 0.0001)
        #expect(simd_distance(changed.center, measured.center) < 0.0001)
        let unmeasured = CinemaImmersivePlacementPolicy.nativeRoomControlsBounds(measured, layout: .zero)
        #expect(unmeasured.min == measured.min && unmeasured.max == measured.max)
    }
}
#endif
