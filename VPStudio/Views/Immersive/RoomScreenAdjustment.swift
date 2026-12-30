#if os(visionOS)
import Foundation
import Observation
import simd

/// A trim, not a second copy of the room's geometry. Percentages follow
/// the original face even after a backdrop switch scales a whole room.
struct RoomScreenAdjustment: Equatable, Codable, Sendable {
    var size: Float = 100
    var distance: Float = 0
    var height: Float = 0
    var tilt: Float = 0
    var curve: Float = 0
    var panoramaPreset: String?

    var preset: ScreenSizePreset {
        panoramaPreset.flatMap(ScreenSizePreset.init(rawValue:)) ?? .cinema
    }
    static let authored = Self()

    enum Kind: Sendable {
        case wall, cinema, open

        var size: ClosedRange<Float> { self == .open ? 50...160 : 60...100 }
        var distance: ClosedRange<Float> {
            switch self {
            case .wall: -5...0
            case .cinema: -12...0
            case .open: -35...50
            }
        }
        var height: ClosedRange<Float> { self == .open ? -35...60 : -20...20 }
        var tilt: ClosedRange<Float> {
            switch self {
            case .wall: -3...3
            case .cinema: -8...8
            case .open: -15...15
            }
        }
        var curve: ClosedRange<Float> { self == .wall ? 0...12 : 0...36 }
    }

    func limited(to kind: Kind) -> Self {
        func safe(_ value: Float, _ range: ClosedRange<Float>, fallback: Float = 0) -> Float {
            value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : fallback
        }
        return Self(size: safe(size, kind.size, fallback: 100), distance: safe(distance, kind.distance),
                    height: safe(height, kind.height), tilt: safe(tilt, kind.tilt), curve: safe(curve, kind.curve),
                    panoramaPreset: kind == .open && preset != .cinema ? preset.rawValue : nil)
    }

    struct Placement: Equatable {
        let size: SIMD2<Float>
        let offset: SIMD3<Float>
        let pitch: Float
        let sweep: Float
    }

    /// Positive Z comes towards the viewer. Keep the far edge forward of
    /// the wall when tilted, and reserve the curved tips' full vertical
    /// travel before moving a screen up or down within its opening.
    func placement(kind: Kind, face: SIMD2<Float>, picture: SIMD2<Float>, depth: Float) -> Placement {
        let trim = limited(to: kind)
        let sweep = trim.curve * .pi / 180
        let pitch = trim.tilt * .pi / 180
        var scale = trim.size / 100
        let half = picture.y / 2
        let edge = Self.sag(width: picture.x, sweep: sweep)
        let vertical = half * cos(pitch) + edge * abs(sin(pitch))
        if kind != .open, vertical > 0 { scale = min(scale, face.y / (2 * vertical)) }
        let maxY = max(0, face.y / 2 - vertical * scale)
        let requestedY = face.y * trim.height / 100
        let y = kind == .open ? requestedY : min(maxY, max(-maxY, requestedY))
        let requestedZ = -face.x * trim.distance / 100
        let z = kind == .open
            ? min(requestedZ, max(0, depth - max(1.5, picture.x * scale * 0.5)))
            : max(requestedZ, half * scale * abs(sin(pitch)))
        return Placement(size: picture * scale, offset: [0, y, z], pitch: pitch, sweep: sweep)
    }

    static func sag(width: Float, sweep: Float) -> Float {
        sweep > 0 ? width / sweep * (1 - cos(sweep / 2)) : 0
    }
}

/// Stored separately by room, never by subtitle, title or source URL.
@MainActor @Observable
final class RoomScreenPreferences {
    struct Room: Equatable {
        let id: String
        let kind: RoomScreenAdjustment.Kind

        init?(type: EnvironmentType?, assetID: String?) {
            switch type {
            case .cinemaEnvironment:
                id = "cinema"
                kind = .cinema
            case .hdriSkybox, .customEnvironment:
                guard let assetID, !assetID.isEmpty, assetID.utf8.count <= 256, !assetID.contains("://") else { return nil }
                id = "asset." + assetID
                kind = type == .hdriSkybox || assetID == EnvironmentCatalogManager.bundledVoidID ? .open : .wall
            case nil: return nil
            }
        }

        var key: String { "player.room.screen.v1." + id }
    }

    private let defaults: UserDefaults
    private(set) var room: Room?
    private(set) var value = RoomScreenAdjustment.authored

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func activate(_ next: Room?) {
        guard room != next else { return }
        room = next
        guard let next, let data = defaults.data(forKey: next.key),
              let saved = try? JSONDecoder().decode(RoomScreenAdjustment.self, from: data) else {
            value = .authored
            return
        }
        value = saved.limited(to: next.kind)
    }

    func apply(_ change: RoomScreenAdjustment, in owner: Room) {
        guard room == owner else { return }
        value = change.limited(to: owner.kind)
        if value == .authored { defaults.removeObject(forKey: owner.key) }
        else if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: owner.key) }
    }
}
#endif
