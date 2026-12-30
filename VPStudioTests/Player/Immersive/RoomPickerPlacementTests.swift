import Foundation
import RealityKit
import SwiftUI
import simd
import Testing
@testable import VPStudio

/// Journey J30 (candidate 63): Change Environment opened as a second panel
/// 1.15 m in front of the eyes, straight toward the picture. It now replaces
/// the room's control panel at the bar's pose (`RoomControlsPlacement.pose`),
/// at `RoomBackdropPicker.inlineHeight`. From the seat, its frame must not
/// overlap the picture's (owner item 6: nothing in front of the picture).
@MainActor
@Suite("Room picker sits below the picture")
struct RoomPickerPlacementTests {
    private struct Screen { let name: String; let distance: Float; let centerY: Float; let height: Float }

    /// A seated viewer and screens like the app's rooms: a far cinema screen,
    /// a lounge wall, a close TV and a screen hung low.
    private static let eye = SIMD3<Float>(0, 1.2, 0)
    private static let screens = [
        Screen(name: "cinema", distance: 10, centerY: 3.0, height: 4.0),
        Screen(name: "lounge wall", distance: 4, centerY: 1.6, height: 1.8),
        Screen(name: "close TV", distance: 2.5, centerY: 1.2, height: 0.9),
        Screen(name: "low screen", distance: 3, centerY: 0.5, height: 1.2),
    ]

    @Test func thePickersTopStaysBelowThePicturesBottomFromTheSeat() {
        let half = RoomControlsPlacement.halfAngularHeight(points: Float(RoomBackdropPicker.inlineHeight))
        for screen in Self.screens {
            let center = SIMD3<Float>(0, screen.centerY, -screen.distance)
            let bottom = screen.centerY - screen.height / 2
            let pose = RoomControlsPlacement.pose(eye: Self.eye, headForward: [0, 0, -1],
                                                  screenCenter: center, screenBottomY: bottom)
            let pictureBottom = atan2(bottom - Self.eye.y, screen.distance)
            let pickerTop = pose.elevation + half
            #expect(pickerTop < pictureBottom,
                    "\(screen.name): picker top \(pickerTop * 180 / .pi)° reaches the picture's bottom \(pictureBottom * 180 / .pi)°")
            // Below the screen and toward it, not between the eyes and the picture's centre.
            #expect(pose.position.y < bottom || pose.elevation < pictureBottom, "\(screen.name)")
        }
    }

    @Test func theInlinePickerIsNoTallerThanThePlacementAllows() {
        // The bar's clearance budgets 4° of half height; the picker may use
        // part of the 5° gap above it, never more than the whole gap.
        let half = RoomControlsPlacement.halfAngularHeight(points: Float(RoomBackdropPicker.inlineHeight))
        #expect(half < RoomControlsPlacement.pictureClearance)
        #expect(RoomBackdropPicker.inlineWidth <= 760, "as wide as the deck at most")
    }

    @Test func choosingARoomIsSentAsAChoiceNotAsAnotherPickerRequest() async {
        final class Seen: @unchecked Sendable { var info: [AnyHashable: Any]? }
        let seen = Seen()
        let state = IsolatedAppState.make()
        let observer = NotificationCenter.default.addObserver(forName: RoomSwitchHost.request, object: state,
                                                              queue: nil) { seen.info = $0.userInfo }
        defer { NotificationCenter.default.removeObserver(observer) }
        // nil is VPStudio Cinema: still a choice.
        RoomSwitchHost.requestChoice(nil, state: state)
        #expect(seen.info?[RoomSwitchHost.choiceKey] as? Bool == true)
        #expect(seen.info?["asset"] == nil)
    }

    // MARK: Batch 51 (acceptance Turn Y, largest text size, VPStudio Cinema)

    /// Change Environment stays centred below the picture at every text size, as every page of the
    /// room's panel now does (RoomPanelRuleTests).
    @Test func inTheCinemaThePickerStaysCentredBelowThePictureInsteadOfBesideIt() throws {
        let eye: SIMD3<Float> = [0, 1.6, 0]
        let screen: SIMD3<Float> = [0, 1.6, -4]
        let size = CGSize(width: 6, height: 3.375)
        let halfWidth: Float = 0.26
        let halfHeight = halfWidth * Float(RoomBackdropPicker.inlineHeight + 36) / Float(RoomBackdropPicker.inlineWidth + 56)
        let bounds = BoundingBox(min: [-halfWidth, -halfHeight, 0], max: [halfWidth, halfHeight, 0])
        let orientation = simd_quatf(angle: 0, axis: [1, 0, 0])

        let picker = try #require(CinemaImmersivePlacementPolicy.nativeRoomControlsPlacement(
            eye: eye, screen: screen, orientation: orientation, screenSize: size, bounds: bounds))
        #expect(abs(picker.position.x - screen.x) < 0.001, "centred under the picture, not moved sideways")
        let top = picker.position + SIMD3<Float>(0, 1, 0) * (bounds.max.y * picker.scale)
        let pictureBottom = atan2(screen.y - Float(size.height) / 2 - eye.y, eye.z - screen.z)
        #expect(atan2(top.y - eye.y, eye.z - top.z) < pictureBottom, "the picker's top stays below the picture")
        let depth = eye.z - picker.position.z
        let rightEdge = (picker.position.x + bounds.max.x * picker.scale) / depth
        #expect(rightEdge <= CinemaImmersivePlacementPolicy.nativeRoomControlsSideLimit + 0.0001, "inside the seat's view")
    }

    /// The panel is a fixed frame, so its size (and so its placement) is the
    /// same at the standard size and at accessibility5, in both layouts.
    @Test(arguments: [DynamicTypeSize.large, .accessibility5], [3, 2])
    func thePickersFrameDoesNotGrowWithTextSize(textSize: DynamicTypeSize, columns: Int) {
        let state = IsolatedAppState.make()
        let host = UIHostingController(rootView: RoomBackdropPicker(state: state, height: RoomBackdropPicker.inlineHeight,
            columns: columns, choose: { _ in }, close: {}).dynamicTypeSize(textSize))
        let fitted = host.sizeThatFits(in: CGSize(width: 2_000, height: 2_000))
        let width = columns == 2 ? RoomBackdropPicker.inlineNarrowWidth : RoomBackdropPicker.inlineWidth
        #expect(fitted == CGSize(width: width, height: RoomBackdropPicker.inlineHeight), "\(textSize) \(columns)")
    }

    @Test func aPickerThatWouldShrinkTooMuchNarrowsToTwoColumnsUntilItCloses() {
        typealias Placement = CinemaImmersivePlacementPolicy.NativeRoomControlsPlacement
        #expect(CinemaImmersivePlacementPolicy.roomPickerNeedsTwoColumns(Placement(position: .zero, scale: 0.5, naturalScale: 1)))
        #expect(!CinemaImmersivePlacementPolicy.roomPickerNeedsTwoColumns(Placement(position: .zero, scale: 0.9, naturalScale: 1)))
        #expect(!CinemaImmersivePlacementPolicy.roomPickerNeedsTwoColumns(Placement(position: .zero, scale: 0.5)))

        let engine = VPPlayerEngine()
        let id = engine.openImmersiveRoomPicker()
        #expect(engine.immersiveRoomPickerColumns == 3)
        engine.narrowImmersiveRoomPicker(UUID())
        #expect(engine.immersiveRoomPickerColumns == 3, "a stale picker can't narrow the open one")
        engine.narrowImmersiveRoomPicker(id)
        #expect(engine.immersiveRoomPickerColumns == 2)
        #expect(engine.closeImmersiveRoomPicker(id))
        _ = engine.openImmersiveRoomPicker()
        #expect(engine.immersiveRoomPickerColumns == 3, "a new picker starts at three columns")
        #expect(RoomBackdropPicker.inlineNarrowWidth < RoomBackdropPicker.inlineWidth)
    }

    @Test func thePickerHoldsTheRoomPanelOpenAndClosesOnce() {
        let engine = VPPlayerEngine()
        let id = engine.openImmersiveRoomPicker()
        #expect(engine.hasOpenImmersiveControlPanel, "the panel must not time out while choosing")
        #expect(engine.immersiveRoomToolsID == nil, "the picker replaces Room Tools")
        #expect(engine.closeImmersiveRoomPicker(id))
        #expect(!engine.closeImmersiveRoomPicker(id))
        #expect(!engine.hasOpenImmersiveControlPanel)
    }
}
