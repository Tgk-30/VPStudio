import Foundation
import simd

/// Which way a room opens, and with it where the film's sound belongs.
///
/// visionOS puts a player's sound in a room at one of two places: at the front of the immersive space, where it stays
/// while the head turns, or straight ahead of the head, wherever that looks. There is no public way to name any other
/// direction. A picture hung where the viewer happened to look on entering was therefore heard beside itself, by as
/// much as the head was turned (owner on the headset, 2026-12-25: "from the right").
///
/// So a room opens at the front of the space when that is a small turn away. For a viewer turned further it opens
/// where they look, and the sound goes straight ahead of them.
enum RoomFront {
    /// Degrees. A picture this far to the side is still in view on entering.
    static let comfortableTurn: Float = 30
    /// Degrees. Up to here a picture counts as standing at the front (a seat a little beside the middle of the space).
    static let sharedDirection: Float = 10

    /// Degrees between the front of the space and a direction, seen from above: to the right is positive.
    static func angle(of direction: SIMD3<Float>) -> Float {
        guard direction.x != 0 || direction.z != 0 else { return 0 }
        return atan2(direction.x, -direction.z) * 180 / .pi
    }

    static func angle(ofHead pose: simd_float4x4) -> Float {
        angle(of: [-pose.columns.2.x, 0, -pose.columns.2.z])
    }

    /// The pose a room is laid out from: the eye where it is, turned to the front of the space if that is near.
    static func entry(_ head: simd_float4x4) -> simd_float4x4 {
        guard abs(angle(ofHead: head)) <= comfortableTurn else { return head }
        var pose = matrix_identity_float4x4
        pose.columns.3 = head.columns.3
        return pose
    }

    static func isAtTheFront(angle: Float) -> Bool { abs(angle) <= sharedDirection }

    /// For the trace: "12 degrees left".
    static func words(_ angle: Float) -> String {
        let degrees = Int(angle.rounded())
        return degrees == 0 ? "straight ahead" : "\(abs(degrees)) degrees \(degrees < 0 ? "left" : "right")"
    }
}
