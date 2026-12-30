#if os(visionOS)
import Foundation
import RealityKit
import simd
import Testing
@testable import VPStudio

/// The cinema room's three update steps, run on the scene's own entities
/// without an immersive space (batch 33 seam: CinemaSceneEntities'
/// updateScreenTransform, updateRoomPlacement and the stereo size policy).
@Suite("Cinema room scene")
@MainActor
struct CinemaRoomSceneTests {
    @MainActor private struct Fixture {
        let scene = CinemaSceneEntities()
        let root = Entity()
        let room = Entity()
        let screen = ModelEntity()
        let floor = ModelEntity()
        let docking = Entity()
        let dock = Entity()
        let stage = RoomSwitchStage()
    }

    /// The same parent/child arrangement the room view builds: the shell
    /// under the room, the screen and the docking region beside it.
    private func makeFixture() -> Fixture {
        let f = Fixture()
        f.root.addChild(f.room)
        f.room.addChild(f.floor)
        f.root.addChild(f.screen)
        f.root.addChild(f.docking)
        f.docking.addChild(f.dock)
        f.scene.rootEntity = f.root
        f.scene.roomEntity = f.room
        f.scene.screenEntity = f.screen
        f.scene.floorEntity = f.floor
        return f
    }

    private func pose(yaw: Float, eye: SIMD3<Float>) -> simd_float4x4 {
        var pose = simd_float4x4(simd_quatf(angle: yaw * .pi / 180, axis: [0, 1, 0]))
        pose.columns.3 = SIMD4<Float>(eye, 1)
        return pose
    }

    private func picture(_ settings: CinemaSettings) -> CGSize {
        AsterSeat.pictureSize(video: CGSize(width: settings.videoAspectRatio, height: 1))
    }

    private func world(_ entity: Entity) -> simd_float4x4 { entity.transformMatrix(relativeTo: nil) }

    private func same(_ a: simd_float4x4, _ b: simd_float4x4) -> Bool {
        (0..<4).allSatisfy { simd_length(a[$0] - b[$0]) < 0.0001 }
    }

    /// With CinemaRoomLayoutTests.appMovesOnlyTheRoomAndAppliesItsFirstLayoutBeforePublishingTheDock:
    /// placing the room moves the room and its shell and nothing else; a seat
    /// change places it again; a settled layout is not re-applied.
    @Test func placingTheRoomMovesOnlyTheRoomAndASettledLayoutIsNotReapplied() throws {
        let f = makeFixture()
        let head = pose(yaw: 90, eye: [5, 1.7, -3])
        let domain = "CinemaRoomScene.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let settings = CinemaSettings(videoAspectRatio: 2.39, loadPersisted: false, defaults: defaults)
        settings.apply(preset: .frontRow)
        let size = picture(settings)
        f.scene.updateScreenTransform(headTransform: head, settings: settings, screenSize: size, stage: f.stage)
        f.dock.orientation = simd_quatf(angle: 0.25, axis: [1, 0, 0])
        let screenBefore = world(f.screen), dockBefore = world(f.dock)

        f.scene.updateRoomPlacement(headTransform: head, screenSize: size, seat: AsterSeat(.frontRow))
        let expected = CinemaImmersivePlacementPolicy.roomLayout(headTransform: head,
            screenPosition: f.screen.position(relativeTo: nil), screenOrientation: f.screen.orientation(relativeTo: nil),
            screenSize: size, seatOffset: .zero)
        #expect(f.scene.lastRoomLayout == expected, "the first layout is applied")
        #expect(simd_length(f.room.position - expected.eye) < 0.0001)
        #expect(same(world(f.screen), screenBefore), "placing the room moved the screen")
        #expect(same(world(f.dock), dockBefore), "placing the room moved the docking region")

        // A settled layout is not applied again: nothing is rewritten.
        f.room.position = [99, 99, 99]
        f.scene.updateRoomPlacement(headTransform: head, screenSize: size, seat: AsterSeat(.frontRow))
        #expect(f.room.position == [99, 99, 99], "an unchanged layout was re-applied")

        // A seat change moves the screen with the theatre and places the room again.
        settings.apply(preset: .backRow)
        f.scene.updateScreenTransform(headTransform: head, settings: settings, screenSize: picture(settings), stage: f.stage)
        let movedScreen = world(f.screen), dockAfterSeat = world(f.dock)
        f.scene.updateRoomPlacement(headTransform: head, screenSize: picture(settings), seat: AsterSeat(.backRow))
        #expect(f.room.position != [99, 99, 99], "a new seat's layout was not applied")
        #expect(same(world(f.screen), movedScreen) && same(world(f.dock), dockAfterSeat))
    }

    /// With ImmersiveEnvironmentTests.cinemaImmersiveContentDoesNotOpenAsAHeadUnanchoredVoid:
    /// with a head pose the screen is placed where the theatre puts it for
    /// that pose and faces the viewer; without one it takes the fallback place
    /// and is not reported as anchored.
    @Test func theScreenOpensWhereTheTheatrePutsItForTheViewersHead() throws {
        let settings = CinemaSettings(screenWidth: 10, screenDistance: 15, screenHeight: 4,
            screenTilt: 0, seatOffset: .zero, videoAspectRatio: 16.0 / 9, loadPersisted: false)
        let size = picture(settings)
        for head in [pose(yaw: 0, eye: [0, 1.6, 0]), pose(yaw: 90, eye: [5, 1.7, -3])] {
            let f = makeFixture()
            f.scene.updateScreenTransform(headTransform: head, settings: settings, screenSize: size, stage: f.stage)
            let placement = CinemaImmersivePlacementPolicy.screenPosition(settings: settings, headTransform: head)
            let forward = f.screen.orientation(relativeTo: nil).act([0, 0, 1])
            let expected = placement.position + forward * CinemaImmersivePlacementPolicy.screenForwardOffset
            #expect(simd_length(f.screen.position(relativeTo: nil) - expected) < 0.001,
                    "screen at \(f.screen.position(relativeTo: nil)), expected \(expected)")
            let towardViewer = simd_normalize(placement.lookAt - placement.position)
            #expect(simd_dot(forward, towardViewer) > 0.99, "the screen does not face the viewer: \(forward)")
            #expect(f.scene.didAnchorScreenToHead)
            #expect(f.stage.authoredFace?.center == placement.position)
        }
        let unanchored = makeFixture()
        unanchored.scene.updateScreenTransform(headTransform: nil, settings: settings, screenSize: size, stage: unanchored.stage)
        let fallback = CinemaImmersivePlacementPolicy.screenPosition(settings: settings, headTransform: nil)
        #expect(!unanchored.scene.didAnchorScreenToHead)
        #expect(unanchored.stage.authoredFace?.center == fallback.position)
    }

    /// With AsterCinemaTests.onlyMediaOwnsTheSizeAndOnlyTheTheaterOwnsThePose (its presentation
    /// wiring): only an app picture shows the room's own screen; an app or system picture may dock;
    /// the controls are hidden only in a preview; a room projection hides the screen and its frame.
    @Test func thePresentationDecidesWhatTheRoomShows() {
        for presentation in [CinemaPresentation.preview, .preparing, .appPicture, .systemPicture] {
            let f = makeFixture()
            let backplate = ModelEntity(), frame = ModelEntity(), dock = Entity(), controls = Entity()
            f.scene.screenBackplateEntity = backplate
            f.scene.screenFrameEntities = [frame]
            f.scene.videoDock = dock
            f.scene.controlsAnchor = controls
            f.scene.updateNativeVideoPresentation(presentation, screenSize: CGSize(width: 8, height: 4.5),
                                                  reflections: false, projectionActive: false)
            let movie = presentation == .appPicture
            #expect(f.screen.isEnabled == movie && backplate.isEnabled == movie && frame.isEnabled == movie,
                    "\(presentation): screen \(f.screen.isEnabled)")
            #expect(dock.isEnabled == (movie || presentation == .systemPicture), "\(presentation): dock \(dock.isEnabled)")
            #expect(controls.isEnabled == (presentation != .preview), "\(presentation): controls \(controls.isEnabled)")
        }
        let f = makeFixture()
        let frame = ModelEntity()
        f.scene.screenFrameEntities = [frame]
        f.scene.updateNativeVideoPresentation(.appPicture, screenSize: CGSize(width: 8, height: 4.5),
                                              reflections: false, projectionActive: true)
        #expect(!f.screen.isEnabled && !frame.isEnabled, "a room projection left the screen showing")
    }

    /// With AsterCinemaTests.onlyMediaOwnsTheSizeAndOnlyTheTheaterOwnsThePose: the
    /// picture's size never moves or turns the screen (the theatre owns the pose),
    /// and a frame-packed picture is sized by one eye.
    @Test func thePictureSizesTheScreenButNeverPlacesIt() throws {
        let settings = CinemaSettings(videoAspectRatio: 16.0 / 9, loadPersisted: false)
        let head = pose(yaw: 30, eye: [1, 1.6, 2])
        let wide = makeFixture(), tall = makeFixture()
        wide.scene.updateScreenTransform(headTransform: head, settings: settings,
                                         screenSize: CGSize(width: 9, height: 3.8), stage: wide.stage)
        tall.scene.updateScreenTransform(headTransform: head, settings: settings,
                                         screenSize: CGSize(width: 4, height: 6), stage: tall.stage)
        #expect(same(world(wide.screen), world(tall.screen)), "the picture size changed the screen's pose")

        let full = StereoFramePacking(.sideBySide, isHalf: false)
        let half = StereoFramePacking(.sideBySide, isHalf: true)
        let overUnder = StereoFramePacking(.overUnder, isHalf: false)
        #expect(PlayerAspectRatioPolicy.stereoShaped(CGSize(width: 3840, height: 1080), packing: full) == CGSize(width: 1920, height: 1080))
        #expect(PlayerAspectRatioPolicy.stereoShaped(CGSize(width: 1920, height: 1080), packing: half) == CGSize(width: 1920, height: 1080))
        #expect(PlayerAspectRatioPolicy.stereoShaped(CGSize(width: 1920, height: 2160), packing: overUnder) == CGSize(width: 1920, height: 1080))
        #expect(PlayerAspectRatioPolicy.stereoShaped(CGSize(width: 1920, height: 800), packing: nil) == CGSize(width: 1920, height: 800))
        #expect(PlayerAspectRatioPolicy.stereoShaped(nil, packing: full) == nil)
        #expect(PlayerAspectRatioPolicy.stereoShaped(.zero, packing: full) == .zero)
    }
}
#endif
