import Foundation
import RealityKit
import simd

/// Where an imported room's playback bar appears when the viewer taps the
/// movie: in front of the seat at a comfortable reach, toward the screen and
/// just below the bottom of the picture as seen from the eyes, tilted to face
/// them. It is placed once per reveal and then stays put, so it never swims
/// after the head.
///
/// Rooms put their screens metres away, sometimes above furniture. A bar
/// below a far screen is tiny and can sink into a stage or a couch, while a
/// bar this close to the viewer sits in the empty space every room keeps in
/// front of the seat.
enum RoomControlsPlacement {
    /// Distance from the eyes.
    static let distance: Float = 0.95
    /// Elevation of the bar's centre when the picture leaves room above it.
    static let preferredElevation: Float = -20 * .pi / 180
    /// The lowest the bar's centre may hang; a picture reaching below this is overlapped.
    static let lowestElevation: Float = -40 * .pi / 180
    /// Angular gap between the bottom of the picture and the top of the bar,
    /// plus half the bar's own angular height.
    static let pictureClearance: Float = (5 + 4) * .pi / 180
    /// The lowest a row of any room's panel may be, as a slope from the eyes: 35 degrees below eye
    /// level, about as far down as the eyes turn without the head. A page that needs more scrolls.
    static let panelMaximumDrop: Float = 0.70
    /// What one point of a room's panel subtends, as a slope, at VPStudio Cinema's default seat:
    /// a 60 point target is 2.5 degrees. The rule is never smaller type than that, in any room.
    static let panelPointSlope: Float = 0.00074
    /// Metres per point of the 760-point deck before `scale` (0.56 m across).
    static let metresPerPoint: Float = 0.56 / 760
    /// Draws the panel at `panelPointSlope`. It was a fifth smaller here than in the cinema, which
    /// left a 60 point target at 2.1 degrees.
    static let scale: Float = panelPointSlope * distance / metresPerPoint

    /// Half a panel's angular height at the bar's distance, for a panel
    /// `points` tall shown at the bar's pose (`scale` applied).
    static func halfAngularHeight(points: Float) -> Float {
        atan((points * metresPerPoint * scale / 2) / distance)
    }

    /// Half the deck's height above the pose, in the panel's own metres: the line every panel hangs from.
    static let topLine: Float = distance * tan(4 * .pi / 180) / scale
    /// Rooms whose picture hangs so low that the deck itself is near the limit still leave a page
    /// this tall. Only there, with the bar below about -24 degrees, does a page reach below 35
    /// degrees, by at most 11.2 degrees under the bar: it must not cover the picture and it must
    /// stay usable. Longer pages, the screen's among them, scroll in every imported room.
    static let shortestPanel: CGFloat = 360

    /// Hangs the panel from the deck's top line, so a page taller than the deck grows down from it
    /// and never up over the picture. An attachment is centred on its entity.
    @MainActor
    static func hang(_ panel: Entity, height: Float) {
        guard height.isFinite, height > 0 else { return }
        let position = SIMD3<Float>(0, topLine - height / 2, 0)
        if panel.position != position { panel.position = position }
    }

    /// The tallest a panel may be, in points, for its lowest row to stay above `panelMaximumDrop`.
    /// The panel faces the eyes at the pose, so its rows are measured from there.
    static func panelHeight(elevation: Float) -> CGFloat {
        let below = distance * tan(max(0, elevation + atan(panelMaximumDrop))) / scale
        return max(shortestPanel, CGFloat((topLine + below) / metresPerPoint).rounded(.down))
    }

    /// Without head tracking (the simulator), assume a standing viewer here.
    static let fallbackEye = SIMD3<Float>(0, 1.6, 0)

    struct Pose: Equatable {
        let position: SIMD3<Float>
        let orientation: simd_quatf
        let scale: Float
        /// The bar centre's angle below (negative) the horizon, in radians.
        let elevation: Float
    }

    /// - Parameters:
    ///   - eye: the head position, or nil without tracking.
    ///   - headForward: the head's horizontal forward direction.
    ///   - screenCenter: the room screen's centre, when the room has one.
    ///   - screenBottomY: the height of the screen's lower edge.
    static func pose(eye: SIMD3<Float>?, headForward: SIMD3<Float>,
                     screenCenter: SIMD3<Float>? = nil, screenBottomY: Float? = nil) -> Pose {
        let eye = eye.flatMap { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite ? $0 : nil } ?? fallbackEye
        // Toward the screen when there is one, so a glance down from the movie
        // finds the bar; otherwise wherever the viewer faces.
        let flatToScreen = screenCenter.map { SIMD3<Float>($0.x - eye.x, 0, $0.z - eye.z) }
        let forward = flatToScreen.flatMap(horizontal) ?? horizontal(headForward) ?? SIMD3<Float>(0, 0, -1)
        var elevation = preferredElevation
        if let flatToScreen, let bottom = screenBottomY, bottom.isFinite {
            let reach = simd_length(flatToScreen)
            if reach > 0.05 {
                let bottomElevation = atan2(bottom - eye.y, reach)
                elevation = max(lowestElevation, min(preferredElevation, bottomElevation - pictureClearance))
            }
        }
        let direction = forward * cos(elevation) + SIMD3<Float>(0, 1, 0) * sin(elevation)
        let position = eye + direction * distance
        return Pose(position: position, orientation: facing(eye, from: position), scale: scale, elevation: elevation)
    }

    /// An attachment shows its +Z face: point it from `position` at `eye`,
    /// keeping the bar's rows level.
    static func facing(_ eye: SIMD3<Float>, from position: SIMD3<Float>) -> simd_quatf {
        let toEye = eye - position
        guard simd_length_squared(toEye) > 1e-8 else { return simd_quatf(ix: 0, iy: 0, iz: 0, r: 1) }
        let back = simd_normalize(toEye)
        var right = simd_cross(SIMD3<Float>(0, 1, 0), back)
        guard simd_length_squared(right) > 1e-8 else { return simd_quatf(ix: 0, iy: 0, iz: 0, r: 1) }
        right = simd_normalize(right)
        let up = simd_cross(back, right)
        return simd_quatf(simd_float3x3(columns: (right, up, back)))
    }

    private static func horizontal(_ vector: SIMD3<Float>) -> SIMD3<Float>? {
        let flat = SIMD3<Float>(vector.x, 0, vector.z)
        let length = simd_length(flat)
        guard length.isFinite, length > 0.05 else { return nil }
        return flat / length
    }
}
