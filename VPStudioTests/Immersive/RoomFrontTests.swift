#if os(visionOS)
import AudioToolbox
import Foundation
import RealityKit
import simd
import Testing
@testable import VPStudio

/// F44: in a room the film is heard where it is seen. No player, no sound: the rooms' own placement steps, and the
/// stage a player would be told.
@Suite("A room's picture and its sound share one direction", .serialized)
@MainActor
struct RoomFrontTests {
    private final class Speaker: PlayerSoundStageTarget {
        var stage: PlayerSoundStage = .window
        func setSoundStage(_ stage: PlayerSoundStage) { self.stage = stage }
    }

    @MainActor private final class Room {
        let tracker = HeadTracker()
        let stage = RoomSwitchStage()
        let speaker = Speaker()
        let audio: SpatialAudioManager
        private let registry = PlayerSoundStageRegistry()

        init() {
            audio = SpatialAudioManager(soundStages: registry, configurePlayback: { _ in })
            registry.register(speaker)
            audio.setRoomScene("room")
            audio.enterImmersiveMode()
        }

        /// A tracked pose, as the poll loop hands it over. `turn` is to the right.
        func look(_ turn: Float, eye: SIMD3<Float> = [0, 1.6, 0]) {
            var pose = simd_float4x4(simd_quatf(angle: -turn * .pi / 180, axis: [0, 1, 0]))
            pose.columns.3 = SIMD4<Float>(eye, 1)
            tracker.receive(pose, request: tracker.entryRequest)
        }

        /// Degrees between picture and sound for a viewer who looks at the picture.
        func gap(_ picture: ModelEntity?) throws -> Float {
            stage.placeSound(audio, picture: picture, tracker: tracker)
            let experience = speaker.stage.experience
            // Straight ahead of a head that looks at the picture is the picture.
            if experience is FixedSpatialAudio { return 0 }
            let tracked = try #require(experience as? HeadTrackedSpatialAudio)
            try #require(tracked.anchoringStrategy == .front)
            return abs(try angle(picture))
        }

        func angle(_ picture: ModelEntity?) throws -> Float {
            if stage.projection.active { return RoomFront.angle(of: stage.projection.forward) }
            let eye = try #require(tracker.entryTransform).columns.3
            return RoomFront.angle(of: try #require(picture).position(relativeTo: nil) - SIMD3(eye.x, eye.y, eye.z))
        }
    }

    /// Turns of the head on entering, in degrees to the right.
    nonisolated static let turns: [Float] = [0, 5, -12, 20, -29, 31, -45, 90, -135, 180]

    private func expectOpensRightly(_ angle: Float, turn: Float, _ room: String) {
        let wanted: Float = abs(turn) <= 30 ? 0 : turn
        let off = abs((angle - wanted).remainder(dividingBy: 360))
        #expect(off < 0.5, "\(room), head turned \(turn): the picture stands at \(angle), wanted \(wanted)")
    }

    @Test(arguments: turns)
    func theCinemaIsHeardWhereItIsSeen(_ turn: Float) throws {
        let room = Room()
        room.look(turn, eye: [0.4, 1.5, -0.3])
        let settings = CinemaSettings(loadPersisted: false)
        let scene = CinemaSceneEntities()
        let screen = ModelEntity()
        scene.screenEntity = screen
        let size = AsterSeat.pictureSize(video: CGSize(width: settings.videoAspectRatio, height: 1))
        scene.updateScreenTransform(headTransform: room.tracker.entryTransform, settings: settings, screenSize: size, stage: room.stage)
        #expect(try room.gap(screen) < 3, "head turned \(turn): \(room.speaker.stage)")
        expectOpensRightly(try room.angle(screen), turn: turn, "VPStudio Cinema")
    }

    @Test(arguments: turns)
    func aPanoramaIsHeardWhereItIsSeen(_ turn: Float) throws {
        let room = Room()
        room.look(turn, eye: [-0.4, 1.2, 0.2])
        for preset in [ScreenSizePreset.personal, .cinema] {
            let screen = ModelEntity()
            screen.position = HDRISkyboxEnvironment.screenPlace(entry: room.tracker.entryTransform, distance: preset.distance).center
            #expect(try room.gap(screen) < 3, "head turned \(turn): \(room.speaker.stage)")
            expectOpensRightly(try room.angle(screen), turn: turn, "Panorama")
        }
    }

    /// 180 and 360 degree pictures open at the front as well.
    @Test(arguments: turns)
    func aPictureAroundTheViewerOpensTheSameWay(_ turn: Float) {
        let room = Room()
        room.look(turn)
        let projection = RoomProjection()
        projection.center(on: room.tracker.headTransform)
        expectOpensRightly(RoomFront.angle(of: projection.forward), turn: turn, "Picture around the viewer")
    }

    /// The rooms the app brings stand where their files put them: the screen straight ahead of the space's middle.
    @Test(arguments: ["ChristmasRoom", "GameRoom", "LakesideCabin", "SkyDome", "SkylineLoft", "SpaceDeck", "Void"])
    func everyRoomOfTheAppHasItsScreenAtTheFront(_ name: String) async throws {
        let url = try #require(EnvironmentURLPolicy.bundledResourceURL(relativePath: "\(name).usdz"))
        let model = try await Entity(contentsOf: url)
        let mesh = try #require(CustomEnvironmentEntityTraversal.findScreenEntity(in: model).entity)
        let picture = ModelEntity()
        picture.position = try #require(RoomBackdrop.face(mesh)).center
        for turn: Float in [0, -60] {
            let room = Room()
            room.look(turn)
            #expect(try room.gap(picture) < 3, "\(name), head turned \(turn)")
            #expect(room.speaker.stage == .room(sceneID: "room"), "\(name): the sound stays at the front")
        }
    }

    /// An imported room whose author hung the screen to the side.
    @Test func anImportedRoomWithItsScreenAsideIsHeardThereToo() throws {
        let room = Room()
        room.look(0)
        let picture = ModelEntity()
        picture.position = [-3, 1.6, -3.5]
        #expect(try room.gap(picture) < 3)
        #expect(room.speaker.stage == .ahead)
        // The next room has it in front again.
        picture.position = [0, 1.6, -4]
        #expect(try room.gap(picture) < 3)
        #expect(room.speaker.stage == .room(sceneID: "room"))
    }

    /// Entered turned away, then recentred with the crown: the room is laid out again, straight ahead.
    @Test func recentringBringsPictureAndSoundToTheFront() throws {
        let room = Room()
        room.tracker.start()
        defer { room.tracker.stop() }
        room.look(60)
        let screen = ModelEntity()
        func place() { screen.position = HDRISkyboxEnvironment.screenPlace(entry: room.tracker.entryTransform, distance: 4).center }
        place()
        #expect(try room.gap(screen) < 3)
        #expect(room.speaker.stage == .ahead)

        let before = room.tracker.entryTransform
        room.look(10)
        #expect(room.tracker.entryTransform == before, "looking around never moves the room")
        room.stage.recentre(room.tracker, docked: false)
        #expect(room.tracker.entryTransform == before, "the room stays until the new pose arrives")
        room.look(2)
        place()
        #expect(try room.gap(screen) < 3)
        expectOpensRightly(try room.angle(screen), turn: 2, "After the crown")
        #expect(room.speaker.stage == .room(sceneID: "room"))

        room.look(80)
        #expect(abs(try room.angle(screen)) < 0.5, "only a recentre or a new entry moves the room")
    }

    /// What a room does with a film docked in Apple's player: its own screen is hidden, the sound still goes to it.
    private func expectDockedFilmHeardWhereSeen(_ room: Room, wall: ModelEntity? = nil, wanted: Float, _ name: String) throws {
        let state = IsolatedAppState.make(), engine = VPPlayerEngine()
        state.isNativePlayerExpanded = true
        let hidden = ModelEntity()
        hidden.isEnabled = false
        #expect(!room.stage.project(engine.picturePresentation, screen: hidden, wall: wall, state: state,
                                    tracker: room.tracker, catcher: nil))
        let eye = try #require(room.tracker.entryTransform).columns.3
        let place = try #require(room.stage.dockedPlace(wall: wall))
        let angle = RoomFront.angle(of: place - SIMD3(eye.x, eye.y, eye.z))
        #expect(abs((angle - wanted).remainder(dividingBy: 360)) < 0.5, "\(name): the film stands at \(angle), wanted \(wanted)")
        #expect(state.spatialAudioManager.pictureIsAtTheFront == (abs(wanted) <= 10),
                "\(name): the film stands at \(angle), the sound \(state.spatialAudioManager.pictureIsAtTheFront ? "at the front" : "ahead")")
    }

    /// An ordinary film in Apple's player is docked before the room opens.
    @Test(arguments: [25, -25, 60, -60] as [Float])
    func aFilmDockedInTheCinemaIsHeardWhereItIsSeen(_ turn: Float) throws {
        let room = Room()
        room.look(turn, eye: [0.4, 1.5, -0.3])
        let settings = CinemaSettings(loadPersisted: false)
        let scene = CinemaSceneEntities()
        scene.screenEntity = ModelEntity()
        scene.holdPlacement(room.tracker)
        let size = AsterSeat.pictureSize(video: CGSize(width: settings.videoAspectRatio, height: 1))
        scene.updateScreenTransform(headTransform: scene.placement(for: room.tracker), settings: settings,
                                    screenSize: size, stage: room.stage)
        try expectDockedFilmHeardWhereSeen(room, wanted: abs(turn) <= 30 ? 0 : turn, "VPStudio Cinema, head turned \(turn)")
    }

    @Test(arguments: [25, -25, 60, -60] as [Float])
    func aFilmDockedInAPanoramaIsHeardWhereItIsSeen(_ turn: Float) throws {
        let room = Room()
        room.look(turn, eye: [-0.4, 1.2, 0.2])
        let place = HDRISkyboxEnvironment.screenPlace(entry: room.tracker.entryTransform, distance: ScreenSizePreset.cinema.distance)
        room.stage.authoredFace = .init(center: place.center, orientation: place.rotation, size: [8, 4.5])
        try expectDockedFilmHeardWhereSeen(room, wanted: abs(turn) <= 30 ? 0 : turn, "Panorama, head turned \(turn)")
    }

    /// A model room has no laid-out place: the film docks at the room's own wall.
    @Test func aFilmDockedInAModelRoomIsHeardAtItsWall() throws {
        let room = Room()
        room.look(60)
        let wall = ModelEntity(mesh: .generatePlane(width: 4, height: 2.25), materials: [])
        wall.position = [0, 1.6, -4]
        try expectDockedFilmHeardWhereSeen(room, wall: wall, wanted: 0, "Wall ahead")
        wall.position = [-4, 1.6, -4]
        try expectDockedFilmHeardWhereSeen(room, wall: wall, wanted: -45, "Wall aside")
    }

    /// The dock never moves under the system's player. The crown turns the space with film and sound in it.
    @Test func theCrownMovesNothingWhileApplesPlayerIsDocked() {
        let room = Room()
        room.tracker.start()
        defer { room.tracker.stop() }
        room.look(60)
        let before = room.tracker.entryTransform
        room.stage.recentre(room.tracker, docked: true)
        room.look(0)
        #expect(room.tracker.entryTransform == before, "the docked film was laid out again")
    }

    /// A model room or the cinema, chosen inside another room, was fitted to the film once: the crown moves neither.
    @Test func theCrownKeepsAFilmInTheRoomThatWasFittedToIt() async throws {
        let room = Room()
        room.tracker.start()
        defer { room.tracker.stop() }
        room.look(40)
        let before = try #require(room.tracker.entryTransform)
        let film = ModelEntity(mesh: .generatePlane(width: 6, height: 3.375), materials: [])
        let place = HDRISkyboxEnvironment.screenPlace(entry: before, distance: 7)
        film.position = place.center
        film.orientation = place.rotation

        let cabin = EnvironmentAsset(id: EnvironmentCatalogManager.bundledLakesideCabinID, name: "Lakeside Cabin",
                                     sourceType: .bundled, assetPath: EnvironmentCatalogManager.bundledLakesideCabinAssetPath)
        let state = IsolatedAppState.make()
        let (model, type) = try await RoomBackdrop.load(cabin, using: state.environmentCatalogManager, screen: film)
        #expect(type == .customEnvironment)
        let guest = GuestCinema(hall: try await AsterCinema.load(), eye: [0, 1.6, 0], picture: place.center, cue: .init())
        defer { guest.stop() }
        for (name, inside) in [("Lakeside Cabin", model), ("VPStudio Cinema", RoomBackdrop(root: guest.root, guest: guest))] {
            room.stage.install(inside)
            room.stage.recentre(room.tracker, docked: false)
            room.look(0)
            #expect(room.tracker.entryTransform == before, "\(name): the film moved and the room did not")
        }
        // Back in the room that was opened, the crown lays out again.
        room.stage.install(RoomBackdrop(root: Entity()))
        room.stage.recentre(room.tracker, docked: false)
        room.look(0)
        #expect(room.tracker.entryTransform != before)
    }

    /// The panorama's controls follow the picture when it is laid out again, and otherwise stay where they were put.
    @Test func thePanoramasControlsArePlacedAgainWithThePicture() {
        let room = Room(), state = HDRISkyboxRenderState()
        room.tracker.start()
        defer { room.tracker.stop() }
        func places(_ isShowing: Bool = true) -> Bool {
            state.placesControls(isShowing: isShowing, entry: room.tracker.entryTransform)
        }
        room.look(60)
        #expect(places(), "revealed")
        room.look(20)
        #expect(!places(), "turning the head moves nothing")
        room.stage.recentre(room.tracker, docked: false)
        #expect(!places(), "the picture has not moved yet")
        room.look(0)
        #expect(places(), "the picture moved to the front and the controls did not")
        #expect(!places())
        #expect(!places(false))
        #expect(places(), "revealed again")
    }

    /// A room left with its picture aside says nothing about the next one.
    @Test func leavingARoomForgetsWhereItsPictureStood() {
        let room = Room()
        room.audio.placeRoomPicture(angle: 60)
        #expect(room.speaker.stage == .ahead)
        room.audio.leaveRoom()
        #expect(room.speaker.stage == .window)
        room.audio.enterImmersiveMode()
        #expect(room.speaker.stage == .front)
    }
}
#endif
