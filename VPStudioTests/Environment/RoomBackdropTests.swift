#if os(visionOS)
import RealityKit
import UIKit
import Testing
@testable import VPStudio

@MainActor
@Suite("Room backdrop isolation")
struct RoomBackdropTests {
    @Test func aNestedScreenKeepsItsWorldPoseAndDoesNotInheritTheFade() {
        let stage = RoomSwitchStage()
        let old = RoomBackdrop(root: Entity())
        old.root.position = [1, 2, -4]
        old.root.scale = .init(repeating: 2)
        let screen = ModelEntity()
        screen.position = [-0.5, 0, 0]
        old.root.addChild(screen)
        stage.install(old, preserving: screen)
        old.display(0.35)
        #expect(old.root.components[OpacityComponent.self]?.opacity == 0.35)
        #expect(screen.parent === stage.root)
        #expect(screen.position(relativeTo: nil) == [0, 2, -4])
        #expect(stage.root.components[OpacityComponent.self] == nil)
        old.display(0)
        #expect(!old.root.isEnabled)
        #expect(screen.isEnabled)
        old.display(1)
        #expect(old.root.isEnabled)
        #expect(old.root.components[OpacityComponent.self] == nil)
    }

    @Test func aBakedWallDarkensWithoutCompositingOverCaptions() throws {
        let room = RoomBackdrop(root: Entity())
        var original = UnlitMaterial()
        original.color.tint = .init(red: 0.7, green: 0.5, blue: 0.3, alpha: 1)
        let wall = ModelEntity(mesh: .generateBox(size: 2), materials: [original])
        room.root.addChild(wall)
        room.display(0.4)
        let dim = try #require(wall.model?.materials.first as? UnlitMaterial)
        #expect(room.root.components[OpacityComponent.self] == nil)
        #expect(dim.color.tint.cgColor.alpha == 1)
        #expect(dim.color.tint != original.color.tint)
        room.display(1)
        let restored = try #require(wall.model?.materials.first as? UnlitMaterial)
        #expect(restored.color.tint == original.color.tint)
    }

    @Test func aPanoramaDimsWithoutMakingAClosedSphereTransparent() throws {
        let sky = ModelEntity(mesh: .generateSphere(radius: 10), materials: [UnlitMaterial()])
        let backdrop = RoomBackdrop(root: Entity(), sky: sky, floor: Entity())
        backdrop.root.addChild(sky)
        backdrop.display(0.4)
        #expect(backdrop.root.components[OpacityComponent.self] == nil)
        #expect(sky.components[OpacityComponent.self] == nil)
        #expect(backdrop.floor?.components[OpacityComponent.self]?.opacity == 0.4)
        let material = try #require(sky.model?.materials.first as? UnlitMaterial)
        #expect(material.color.tint.cgColor.alpha == 1)
    }

    @Test func differentAuthoredScreenSizesMoveOnlyTheReplacement() throws {
        let incoming = Entity()
        let mesh = ModelEntity(mesh: .generatePlane(width: 2, height: 1))
        mesh.position = [0, 1.5, -3]
        incoming.addChild(mesh)
        let screen = ModelEntity(mesh: .generatePlane(width: 4, height: 2))
        screen.position = [0, 1.6, -4]
        let from = try #require(RoomBackdrop.face(mesh))
        let to = try #require(RoomBackdrop.face(screen))
        try RoomBackdrop.align(incoming, from: from, to: to)
        let aligned = try #require(RoomBackdrop.face(mesh))
        #expect(screen.position == [0, 1.6, -4])
        #expect(aligned.size == to.size)
        #expect(abs(aligned.center.y - to.center.y) < 0.001)
        #expect(aligned.center.z < to.center.z)
    }
}
#endif
