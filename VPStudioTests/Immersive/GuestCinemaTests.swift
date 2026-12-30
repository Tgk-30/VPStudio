#if os(visionOS)
import Foundation
import RealityKit
import simd
import SwiftUI
import Testing
@testable import VPStudio

// House Lights and Cinema Seats act on the VPStudio Cinema, so a room's controls offer them
// exactly while it is on screen, whichever room the film was opened in (U21). The scene that
// opened keeps running when the room changes; these tests drive that change through the app's
// own request, in a window. The immersive space itself, its dock and the headset are not here.

@MainActor
@Suite("The cinema's controls follow the cinema", .serialized, .timeLimit(.minutes(5)))
struct GuestCinemaTests {
    /// The deck with the stage behind it, as every room scene holds them.
    private struct Room: View {
        let stage: RoomSwitchStage
        let screen: ModelEntity
        let tracker: HeadTracker
        let cyclesScreenSize: Bool

        var body: some View {
            ZStack {
                RealityView { content in
                    content.add(stage.root)
                    content.add(screen)
                }
                .modifier(RoomSwitchHost(stage: stage, tracker: tracker, screen: { screen }))
                ImmersiveControlsAttachmentContent(isVisible: true, showsScreenSizeControl: cyclesScreenSize, usesWideCinemaDeck: true)
            }
        }
    }

    @MainActor private final class Mounted {
        let state = IsolatedAppState.make()
        let engine = VPPlayerEngine()
        let settings: CinemaSettings
        let stage = RoomSwitchStage()
        let screen: ModelEntity
        let host: SwiftUIViewDiagnosticHost.LiveHost
        private let defaults: UserDefaults
        private let suite = "VPStudio.GuestCinemaTests.\(UUID())"

        init(in room: EnvironmentType, cyclesScreenSize: Bool = false) throws {
            defaults = try #require(UserDefaults(suiteName: suite))
            settings = CinemaSettings(loadPersisted: false, defaults: defaults)
            screen = ModelEntity(mesh: .generatePlane(width: 6, height: 3.4), materials: [UnlitMaterial(color: .blue)])
            screen.position = [0, 1.9, -7]
            state.activePlayerSession = PlayerSessionRequest(stream: Fixtures.stream(), mediaTitle: "Test", mediaId: "tt123")
            state.isImmersiveSpaceOpen = true
            state.activeEnvironment = room
            host = SwiftUIViewDiagnosticHost.LiveHost(
                Room(stage: stage, screen: screen, tracker: HeadTracker(), cyclesScreenSize: cyclesScreenSize)
                    .environment(state).environment(engine).environment(settings),
                width: 900, height: 900)
        }

        var offersLights: Bool { has("House Lights") }
        func has(_ label: String) -> Bool {
            SwiftUIViewDiagnosticHost.elements(host.rootView).contains {
                ($0.accessibilityLabel ?? "").hasPrefix(label) && $0.accessibilityTraits.contains(.button)
            }
        }
        func offersSeats() async -> Bool { await offers("Cinema Seats") }
        /// Whether Room Tools lists this row now. Leaves the deck as it was.
        func offers(_ row: String) async -> Bool {
            guard host.activate("Room Tools"), await until(5, { self.has("Change Environment") }) else {
                Issue.record("Room Tools did not open: \(host.accessibleText())")
                return false
            }
            let offered = has(row)
            if let id = engine.immersiveRoomToolsID { engine.closeImmersiveRoomTools(id) }
            _ = await until { !self.has("Change Environment") }
            return offered
        }
        func until(_ seconds: Int = 5, _ condition: () -> Bool) async -> Bool {
            await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(seconds), condition)
        }
        func close() {
            host.close()
            stage.reset()
            defaults.removePersistentDomain(forName: suite)
        }
    }

    /// Both directions, on the deck alone: the room on screen decides, not the scene that holds the deck.
    @Test(arguments: [EnvironmentType.hdriSkybox, .customEnvironment])
    func theDeckOffersLightsAndSeatsOnlyWhileTheCinemaIsOnScreen(room: EnvironmentType) async throws {
        let mounted = try Mounted(in: room)
        defer { mounted.close() }
        try #require(await mounted.until { mounted.has("Room Tools") }, "\(mounted.host.accessibleText())")
        #expect(!mounted.offersLights)
        #expect(await mounted.offersSeats() == false)

        mounted.state.activeEnvironment = .cinemaEnvironment
        #expect(await mounted.until { mounted.offersLights }, "no House Lights in the cinema")
        #expect(await mounted.offersSeats(), "no Cinema Seats in the cinema")

        mounted.state.activeEnvironment = room
        #expect(await mounted.until { !mounted.offersLights }, "House Lights stayed in a room without them")
        #expect(await mounted.offersSeats() == false)
    }

    /// A panorama's scene cycles its screen presets. It keeps running when the cinema or a room
    /// with a wall is shown in it, where the control would do nothing: not offered there.
    @Test func cycleScreenSizeIsOfferedOnlyWhileAPanoramaIsOnScreen() async throws {
        let mounted = try Mounted(in: .hdriSkybox, cyclesScreenSize: true)
        defer { mounted.close() }
        let screen = mounted.engine.picturePresentation.screen
        try #require(await mounted.until { mounted.has("Room Tools") }, "\(mounted.host.accessibleText())")
        screen.activate(.init(type: .hdriSkybox, assetID: "test-panorama"))
        #expect(await mounted.offers("Cycle Screen Size"), "a panorama lost its size control")
        screen.activate(.init(type: .cinemaEnvironment, assetID: nil))
        #expect(await mounted.offers("Cycle Screen Size") == false, "offered in the cinema, where it does nothing")
        screen.activate(.init(type: .customEnvironment, assetID: "test-room"))
        #expect(await mounted.offers("Cycle Screen Size") == false, "offered in a room with a fixed wall")
    }

    /// The whole change, there and back. The stage never touches the film's own entity, its material
    /// or its place in the tree, and the session stays the same; the seat acts on the hall.
    @Test func changingIntoTheCinemaAndOutAgainKeepsTheFilmAndMovesTheSeat() async throws {
        let mounted = try Mounted(in: .hdriSkybox)
        defer { mounted.close() }
        let stage = mounted.stage, state = mounted.state
        try #require(await mounted.until { stage.root.scene != nil && mounted.screen.scene != nil },
                     "this host gives RealityKit no scene, so the change can't be run here")
        let home = mounted.screen.transform, parent = mounted.screen.parent
        let session = state.activePlayerSession?.id

        RoomSwitchHost.requestChoice(nil, state: state)
        try #require(await mounted.until(60) { state.activeEnvironment == .cinemaEnvironment }, "the cinema did not open")
        let guest = try #require(stage.presentation.guest)
        #expect(await mounted.until { mounted.offersLights })
        #expect(guest.seat == AsterSeat(mounted.settings.activeSeatingPreset))

        let before = guest.face
        mounted.settings.apply(preset: .backRow)
        #expect(await mounted.until { guest.seat == AsterSeat(.backRow) }, "the seat did not follow the choice")
        #expect(guest.face.center.z < before.center.z - 1, "the film is not farther from the back row")
        #expect(simd_distance(guest.screen.position, guest.face.center) < 0.0001)

        // A room of the app's own, already on this device.
        try await state.environmentCatalogManager.bootstrapCuratedAssets()
        let rooms = try await state.environmentCatalogManager.fetchAssets()
        let void = try #require(rooms.first { $0.id == EnvironmentCatalogManager.bundledVoidID })
        RoomSwitchHost.requestChoice(void, state: state)
        try #require(await mounted.until(60) { state.activeEnvironment != .cinemaEnvironment }, "the room did not open")
        #expect(stage.presentation.guest == nil)
        #expect(await mounted.until { !mounted.offersLights })

        #expect(mounted.screen.transform == home && mounted.screen.parent === parent)
        #expect(mounted.screen.model?.materials.first is UnlitMaterial)
        #expect(state.activePlayerSession?.id == session && state.isImmersiveSpaceOpen)
    }

    /// The film stands where the cinema's own scene puts it, for every seat.
    @Test(arguments: [CinemaPreset.imax, .frontRow, .default, .backRow])
    func theGuestCinemaSeatsTheViewerAsTheCinemaDoes(preset: CinemaPreset) async throws {
        let hall = try await AsterCinema.load()
        let eye = SIMD3<Float>(0.4, 1.5, 0.2)
        var cue = GuestCinema.Cue()
        cue.seat = AsterSeat(preset)
        let guest = GuestCinema(hall: hall, eye: eye, picture: [0.4, 2.2, -8], cue: cue)
        defer { guest.stop() }
        let domain = "VPStudio.GuestCinemaTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let settings = CinemaSettings(loadPersisted: false, defaults: defaults)
        settings.apply(preset: preset)
        var head = matrix_identity_float4x4
        head.columns.3 = SIMD4(eye, 1)
        let own = CinemaImmersivePlacementPolicy.screenPosition(settings: settings, headTransform: head)
        #expect(simd_distance(guest.face.center, own.position) < 0.02, "\(guest.face.center) \(own.position)")
        // The hall's opening is just behind the film, not in front of it or beside it.
        let opening = hall.root.convert(position: AsterSeat.screenCenter, to: nil)
        #expect(simd_distance(opening, own.position) < 0.02, "\(opening) \(own.position)")
        #expect(opening.z < guest.face.center.z)
    }

    /// House lights changed between two dips are not undone by the next dip.
    @Test func aDipReturnsToTheLightsThatWereOn() throws {
        let wall = ModelEntity(mesh: .generateBox(size: 1), materials: [UnlitMaterial(color: .white)])
        let room = RoomBackdrop(root: Entity())
        room.root.addChild(wall)
        room.display(0.5)
        room.display(1)
        var dimmed = UnlitMaterial()
        dimmed.color.tint = .init(red: 0.2, green: 0.2, blue: 0.4, alpha: 1)
        wall.model?.materials = [dimmed]
        room.display(0.5)
        room.display(1)
        let restored = try #require(wall.model?.materials.first as? UnlitMaterial)
        #expect(restored.color.tint == dimmed.color.tint)
    }
}
#endif
