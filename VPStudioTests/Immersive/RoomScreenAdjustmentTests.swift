#if os(visionOS)
import RealityKit
import SwiftUI
import Testing
@testable import VPStudio

@MainActor @Suite("Movable room screens")
struct RoomScreenAdjustmentTests {
    typealias Trim = RoomScreenAdjustment
    typealias Room = RoomScreenPreferences.Room

    @Test func everyWallCornerAndCurvedEdgeStaysInsideTheOpening() {
        let face = SIMD2<Float>(4, 2.25)
        for kind in [Trim.Kind.wall, .cinema] {
            for scale: Float in [60, 88, 100, 160] {
                for pitch: Float in [-15, 0, 15] {
                    for y: Float in [-60, 0, 60] {
                        for distance: Float in [-100, 0, 100] {
                            let trim = Trim(size: scale, distance: distance, height: y, tilt: pitch, curve: 45)
                            let p = trim.placement(kind: kind, face: face, picture: face, depth: 4)
                            #expect(p.size.x <= face.x)
                            #expect(p.sweep <= kind.curve.upperBound * .pi / 180)
                            let edge = Trim.sag(width: p.size.x, sweep: p.sweep)
                            let rotation = simd_quatf(angle: p.pitch, axis: [1, 0, 0])
                            for height in [-p.size.y / 2, p.size.y / 2] {
                                for z: Float in [0, edge] {
                                    let point = p.offset + rotation.act([0, height, z])
                                    #expect(point.z >= -0.0001)
                                    #expect(abs(point.y) <= face.y / 2 + 0.0001)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    @Test func openRoomsCanMovePastTheOriginalFaceButNotThroughTheViewer() throws {
        let void = try #require(Room(type: .customEnvironment, assetID: EnvironmentCatalogManager.bundledVoidID))
        let sky = try #require(Room(type: .hdriSkybox, assetID: "panorama"))
        let cabin = try #require(Room(type: .customEnvironment, assetID: "cabin"))
        let cinema = try #require(Room(type: .cinemaEnvironment, assetID: nil))
        #expect(void.kind == .open && sky.kind == .open)
        #expect(cabin.kind == .wall && cinema.kind == .cinema)
        let face = SIMD2<Float>(6, 3.375)
        let trim = Trim(size: 130, distance: -100, height: 20, tilt: 10, curve: 32)
        let pose = trim.placement(kind: .open, face: face, picture: face, depth: 4)
        #expect(pose.size.x > face.x && pose.offset.y > 0)
        #expect(4 - pose.offset.z >= 0.5 * pose.size.x)
        let invalid = Trim(size: .nan, distance: .infinity, height: -.infinity, tilt: .nan, curve: .nan)
        #expect(invalid.limited(to: .wall) == .authored)
        let reset = Trim.authored.placement(kind: .open, face: face, picture: face, depth: 4)
        #expect(reset.size == face && reset.offset == .zero && reset.pitch == 0 && reset.sweep == 0)
    }

    @Test func curvedMeshKeepsTheCutAndPlacesBothCaptionLayersAheadOfItsTips() throws {
        let suite = "RoomScreenAdjustmentTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let picture = PlayerPicturePresentation(defaults: defaults)
        let room = try #require(Room(type: .hdriSkybox, assetID: "sky"))
        picture.screen.activate(room)
        picture.choose(PlayerPictureFraming(.classic))
        let flat = RoomPictureSurface(face: [8, 4.5], aspect: 2, picture: picture)
        picture.screen.apply(.init(curve: 36, panoramaPreset: ScreenSizePreset.personal.rawValue), in: room)
        let curved = RoomPictureSurface(face: [8, 4.5], aspect: 2, picture: picture)
        #expect(curved.needsNewMesh(after: flat))
        #expect(curved.position([0.5, 0.5]) == .zero)
        #expect(curved.captionSize.x < flat.size.x)
        let left = curved.position([0, 0]), right = curved.position([1, 0])
        #expect(left.x == -right.x && left.z == right.z && left.z > 0)
        for x: Float in [0, 0.25, 0.5, 0.75, 1] {
            #expect(flat.textureCoordinate([x, 0.3]) == curved.textureCoordinate([x, 0.3]))
        }
        let screen = ModelEntity(mesh: curved.mesh(), materials: [])
        let bitmap = Entity(), ribbon = Entity()
        curved.attachCaptions(bitmap, to: screen, canvasMetres: CGSize(width: 1, height: 1))
        curved.placeRibbon(ribbon, on: screen)
        #expect(bitmap.parent === screen && bitmap.position.z > left.z)
        #expect(ribbon.position.z > left.z && ribbon.position.y > -curved.size.y / 2)
        #expect(abs((screen.model?.mesh.bounds.extents.z ?? 0) - curved.edgeDepth) < 0.0001)
        let restored = RoomScreenPreferences(defaults: defaults)
        restored.activate(room)
        #expect(restored.value.preset == .personal)
        restored.apply(.authored, in: room)
        #expect(restored.value.preset == .cinema)
    }

    @Test func textUsesTheDesignWidthAndLiesInThePicturesPlane() {
        let surface = RoomPictureSurface(face: [10, 5.625], aspect: nil, picture: PlayerPicturePresentation())
        let scale = surface.ribbonScale(maxWidth: 2_000, metresPerPoint: 0.001)
        #expect(abs(scale - 4) < 0.001)
        #expect(surface.ribbonScale(maxWidth: 2_000, metresPerPoint: 0) == 1)
        let screen = Entity(), panel = Entity()
        screen.position = [0, 1.5, -8]
        surface.placeRibbon(panel, on: screen, preferredScale: scale)
        #expect(panel.position.z > -8 && panel.position.z < -7.99)
        #expect(abs(panel.position.y - (1.5 - 5.625 * 0.44)) < 0.0001)
        #expect(panel.scale.x == scale)
    }

    @Test func roomChangesRejectOldControlsAndResetOnlyTheSelectedRoom() throws {
        let suite = "RoomScreenAdjustmentTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = RoomScreenPreferences(defaults: defaults)
        let a = try #require(Room(type: .customEnvironment, assetID: "a"))
        let b = try #require(Room(type: .customEnvironment, assetID: "b"))
        settings.activate(a)
        settings.apply(.init(size: 75, curve: 8), in: a)
        settings.activate(b)
        settings.apply(.init(size: 65), in: a)
        #expect(settings.value == .authored)
        settings.apply(.init(size: 72), in: b)
        let again = RoomScreenPreferences(defaults: defaults)
        again.activate(a)
        #expect(again.value == Trim(size: 75, curve: 8))
        again.apply(.authored, in: a)
        #expect(defaults.data(forKey: a.key) == nil)
        again.activate(b)
        #expect(again.value.size == 72)
        #expect(MemoryLayout<RoomScreenControls.Body>.stride <= 8_192)
    }
}
#endif
