#if os(visionOS)
import Foundation
import RealityKit
import simd
import Testing
@testable import VPStudio

@Suite("Cinema room follows the screen's seating frame")
@MainActor
struct CinemaRoomLayoutTests {
    @Test(arguments: [Float(0), 45, 90, 180, -90])
    func portraitScreenAndEyeShareTheSameReflectingRoom(yaw: Float) {
        let pose = headPose(yaw: yaw, eye: [5, 1.7, -3])
        let settings = CinemaSettings(screenWidth: 10, screenDistance: 15, screenHeight: 4,
            screenTilt: 15, seatOffset: [2, 0.5, -2], videoAspectRatio: 9.0 / 16, loadPersisted: false)
        let screen = makeScreen(settings: settings, pose: pose)
        let room = layout(settings: settings, pose: pose, screen: screen)
        #expect(room.eye == [5, 1.7, -3])
        let forward = SIMD3<Float>(-sin(yaw * .pi / 180), 0, -cos(yaw * .pi / 180))
        #expect(simd_length(room.orientation.act([0, 0, -1]) - forward) < 0.0001)
        #expect(room.size.z >= CinemaImmersivePlacementPolicy.floorDepth)
        assertContainsSightLines(room: room, screen: screen, screenSize: picture(settings))
    }

    @Test func legacyLowPictureCannotIntersectTheReflectingFloorWithoutTracking() {
        let settings = CinemaSettings(screenWidth: 8, screenDistance: 5, screenHeight: -2,
            screenTilt: -15, seatOffset: [-2, -1, 1], loadPersisted: false)
        let screen = makeScreen(settings: settings, pose: nil)
        let room = layout(settings: settings, pose: nil, screen: screen)
        #expect(abs(room.eye.y - CinemaImmersivePlacementPolicy.fallbackEyeHeight) < 0.0001)
        let bottom = screen.position.y - Float(picture(settings).height) / 2
        #expect(bottom > room.eye.y + AsterSeat.floorY - AsterSeat(settings.activeSeatingPreset).eye.y)
        assertContainsSightLines(room: room, screen: screen, screenSize: picture(settings))
    }

    @Test func changedSeatChangesRoomWithoutReplacingTheDockAndStableTicksDoNotRepublishIt() throws {
        let pose = headPose(yaw: 90, eye: [5, 1.7, -3])
        let domain = "CinemaRoomSeatFixture.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let front = CinemaSettings(videoAspectRatio: 2.39, loadPersisted: false, defaults: defaults)
        front.apply(preset: .frontRow)
        let root = Entity()
        let anchor = Entity()
        let dock = ImmersiveVideoDock.make()
        root.addChild(anchor)
        anchor.addChild(dock)
        let screen = makeScreen(settings: front, pose: pose)
        root.addChild(screen)
        let frontLayout = layout(settings: front, pose: pose, screen: screen)
        #expect(ImmersiveVideoDock.update(dock, screen: screen, width: Float(picture(front).width),
                                         height: Float(picture(front).height), placementAnchor: anchor))
        // Model the system assigning a local orientation after initial docking.
        dock.orientation = simd_quatf(angle: 0.25, axis: [1, 0, 0])
        let frameworkOrientation = dock.orientation

        let picker = ImmersiveTrackPicker()
        picker.showCinemaSeats(settings: front, ownsInventory: { true })
        let seats = try #require(picker.presentation)
        let backSeat = try #require(seats.rows.first { $0.name == "Back Row" })
        #expect(picker.select(backSeat.id, in: seats.id))
        let back = front
        #expect(back.activeSeatingPreset == .backRow)
        #expect(back.immersionStyle == .full && back.videoAspectRatio == 2.39)
        let newScreen = makeScreen(settings: back, pose: pose)
        screen.transform = newScreen.transform
        let backLayout = layout(settings: back, pose: pose, screen: screen)
        #expect(backLayout.eye == frontLayout.eye && backLayout.forward == frontLayout.forward)
        #expect(backLayout.lower.z < frontLayout.lower.z)
        #expect(abs(backLayout.lower.y - CinemaImmersivePlacementPolicy.floorYOffset) < 0.0001)
        assertContainsSightLines(room: backLayout, screen: screen, screenSize: picture(back))
        #expect(ImmersiveVideoDock.update(dock, screen: screen, width: Float(picture(back).width),
                                         height: Float(picture(back).height), placementAnchor: anchor))
        #expect(dock.parent === anchor && anchor.parent === root)
        #expect(dock.orientation == frameworkOrientation)
        #expect(simd_length(anchor.position(relativeTo: nil) - screen.position(relativeTo: nil)) < 0.0001)
        for _ in 0..<24 {
            #expect(layout(settings: back, pose: pose, screen: screen) == backLayout)
            #expect(!ImmersiveVideoDock.update(dock, screen: screen, width: Float(picture(back).width),
                                              height: Float(picture(back).height), placementAnchor: anchor))
        }
    }

    @Test func appMovesOnlyTheRoomAndAppliesItsFirstLayoutBeforePublishingTheDock() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent(
            "VPStudio/Views/Immersive/Cinema/CinemaImmersiveContent.swift"), encoding: .utf8)
        // That placing the room moves only the room, and that a settled layout is not re-applied,
        // is behavioural in CinemaRoomSceneTests.placingTheRoomMovesOnlyTheRoomAndASettledLayoutIsNotReapplied.
        // How the view builds its entity tree and when it publishes it happen inside RealityView's
        // make closure; only a seam for the view's entity-tree builder could replace these lines.
        // The room now hangs under the room-switch stage (RoomBackdrop) instead of directly under root.
        #expect(source.contains("root.addChild(backdropStage.root)")
            && source.contains("backdropStage.install(RoomBackdrop(root: room), cinema: true)")
            && source.contains("room.addChild(floorEntity)"))
        #expect(source.contains("root.addChild(screenEntity)") && source.contains("root.addChild(dockingPlacement)"))
        #expect(source.contains("dockingPlacement.addChild(dock)"))
        #expect(!source.contains("room.addChild(dock)") && !source.contains("room.addChild(screenEntity)"))
        let publish = try #require(source.range(of: "// Publish a fully placed docking region"))
        let add = try #require(source.range(of: "content.add(root)", range: publish.upperBound..<source.endIndex))
        #expect(source[publish.upperBound..<add.lowerBound].contains("updateScreenTransform()\n            updateRoomPlacement()\n            updateNativeVideoPresentation()"))
    }

    private func headPose(yaw: Float, eye: SIMD3<Float>) -> simd_float4x4 {
        var pose = simd_float4x4(simd_quatf(angle: yaw * .pi / 180, axis: [0, 1, 0]))
        pose.columns.3 = SIMD4<Float>(eye, 1)
        return pose
    }

    private func picture(_ settings: CinemaSettings) -> CGSize {
        AsterSeat.pictureSize(video: CGSize(width: settings.videoAspectRatio, height: 1))
    }

    private func makeScreen(settings: CinemaSettings, pose: simd_float4x4?) -> Entity {
        let screen = Entity()
        let p = CinemaImmersivePlacementPolicy.screenPosition(settings: settings, headTransform: pose)
        screen.look(at: p.lookAt, from: p.position, relativeTo: nil, forward: .positiveZ)
        screen.position += screen.orientation.act([0, 0, CinemaImmersivePlacementPolicy.screenForwardOffset])
        return screen
    }

    private func layout(settings: CinemaSettings, pose: simd_float4x4?, screen: Entity)
        -> CinemaImmersivePlacementPolicy.RoomLayout {
        CinemaImmersivePlacementPolicy.roomLayout(headTransform: pose, screenPosition: screen.position,
            screenOrientation: screen.orientation, screenSize: picture(settings), seatOffset: .zero)
    }

    private func assertContainsSightLines(room: CinemaImmersivePlacementPolicy.RoomLayout,
                                         screen: Entity, screenSize: CGSize) {
        // Transform the actual screen corners independently into room space.
        // If both the origin and every corner are inside the convex room, the
        // sides, floor and ceiling cannot cut across a sight line to the image.
        let toLocal = room.orientation.inverse
        for x in [-Float(screenSize.width) / 2, Float(screenSize.width) / 2] {
            for y in [-Float(screenSize.height) / 2, Float(screenSize.height) / 2] {
                let corner = toLocal.act(screen.position + screen.orientation.act([x, y, 0]) - room.eye)
                for axis in 0..<3 {
                    #expect(room.lower[axis] + 0.2 < min(0, corner[axis]))
                    #expect(room.upper[axis] - 0.2 > max(0, corner[axis]))
                }
            }
        }
    }
}
#endif
