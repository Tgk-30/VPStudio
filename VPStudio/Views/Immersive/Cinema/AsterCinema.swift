#if os(visionOS)
import CoreGraphics
import Foundation
import RealityKit
import UIKit
import simd
import os

/// A single fixed auditorium in meters. The saved preset selects a row, not
/// a size, tilt, or a movable window. Older custom layouts open at center.
struct AsterSeat: Equatable {
    static let rowCount = 5
    static let seatsPerRow = 9
    static let centerRow = 2
    static let pitch: Float = 1.6
    static let rise: Float = 0.34
    static let floorY: Float = -2.24
    static let screenCenter: SIMD3<Float> = [0, 2.8, -5.2]
    static let maximumWidth: CGFloat = 10.6
    static let maximumHeight: CGFloat = 7.2
    static let opening = CGSize(width: maximumWidth, height: maximumHeight)

    let preset: CinemaPreset
    let row: Int

    init(_ preset: CinemaPreset) {
        self.preset = preset == .custom ? .default : preset
        switch preset {
        case .imax: row = 0
        case .frontRow: row = 1
        case .default, .custom: row = Self.centerRow
        case .backRow: row = Self.rowCount - 1
        }
    }

    var eye: SIMD3<Float> { [0, Float(row) * Self.rise, Float(row) * Self.pitch] }
    var distance: Float { eye.z - Self.screenCenter.z }
    var detail: String {
        String(format: "Row %d · %.1f\u{202F}m", locale: .current, row + 1, distance)
    }

    // The middle module has a gap at the viewer. Swap the two complete
    // sections (including their baked contact shadows), not individual chairs.
    func tier(ofModule index: Int) -> Int {
        index == Self.centerRow ? row : (index == row ? Self.centerRow : index)
    }

    func position(ofModule index: Int) -> SIMD3<Float> {
        let tier = tier(ofModule: index)
        return [0, -1.36 + Float(tier) * Self.rise, Float(tier) * Self.pitch]
    }

    /// Fit *inside* the physical wall. There's no preset aspect, overscan or
    /// padded movie plane. A new presentation size changes only its edges.
    static func moviePicture(video: CGSize) -> CGSize? {
        let ratio = video.width / video.height
        guard video.width.isFinite, video.height.isFinite, video.width > 0, video.height > 0,
              Float(ratio).isNormal, Float(1 / ratio).isNormal else { return nil }
        if ratio * maximumHeight <= maximumWidth {
            return CGSize(width: maximumHeight * ratio, height: maximumHeight)
        }
        return CGSize(width: maximumWidth, height: maximumWidth / ratio)
    }

    static func pictureSize(video: CGSize, previous: CGSize = .zero) -> CGSize {
        // Until the first dimensions arrive only the physical opening is known.
        moviePicture(video: video) ?? (previous == .zero ? opening : previous)
    }
}

enum CinemaLightMode: String, CaseIterable {
    case automatic, softPause, dimmed, raised

    var title: String {
        switch self {
        case .automatic: "Auto"
        case .softPause: "Soft Pause"
        case .dimmed: "Dimmed"
        case .raised: "Up"
        }
    }

    var description: String {
        switch self {
        case .automatic: "Dim on play. Raise the lights on pause."
        case .softPause: "Dim on play. Brighten the aisles gently on pause."
        case .dimmed: "Keep the lights low, even on pause."
        case .raised: "Keep the lights up while watching."
        }
    }

    func dimLevel(requested: Bool, paused: Bool, ended: Bool, failed: Bool) -> Float {
        guard !ended, !failed, self != .raised else { return 0 }
        if requested || self == .dimmed { return 1 }
        // At this point on the staggered curve the aisles are mostly up,
        // while the screen wall is still about 80% of the way down.
        return self == .softPause && paused ? 0.55 : 0
    }
}

/// Use requested play, not frame delivery. Waiting for another segment
/// isn't a pause and must not bring the lights back up.
struct AsterLighting: Equatable {
    enum Circuit {
        case front, middle, back, module(Int)

        // All banks run off one reversible clock. Advance the front and
        // hold back the rear without changing either endpoint or the
        // preshow deadline. A moved seat inherits its physical row's light.
        func progress(_ dim: Float, seat: AsterSeat?) -> Float {
            let lead: Float
            switch self {
            case .front: lead = 1
            case .middle: return dim
            case .back: lead = -1
            case .module(let index):
                let tier = seat?.tier(ofModule: index) ?? index
                lead = 1 - Float(tier) / Float(AsterSeat.centerRow)
            }
            // Peak separation is about 20% of the fade. Ease off near
            // either end so the front ceiling never overtakes the screen
            // wall, and even the back row dims ahead of the steps.
            let span = dim * (1 - dim)
            return dim + lead * span * (0.25 + 0.64 * span)
        }
    }

    enum Zone: CaseIterable {
        case screenWall, ceiling, walls, recliners, aisles

        var nightLevel: Float {
            switch self {
            case .screenWall: 0.13
            case .ceiling: 0.22
            case .walls: 0.30
            case .recliners: 0.38
            case .aisles: 0.61
            }
        }

        // Take light off the picture wall first and leave the step lights
        // until last. Retracing one curve on Pause avoids a jump mid-fade.
        func dimmedFraction(_ progress: Float) -> Float {
            let offset = progress * (1 - progress)
            switch self {
            case .screenWall: return progress + offset
            case .ceiling: return progress + 0.5 * offset
            case .walls: return progress
            case .recliners: return progress - 0.5 * offset
            case .aisles: return progress * progress
            }
        }
    }

    let target: Float
    var lowered: Bool { target > 0 }
    let animate: Bool
    private let house: Float
    private let strength: Float

    var backdropDimAmount: Double { Double(target * strength) }

    static func dimAmount(_ value: Double) -> Double {
        value.isFinite ? min(1, max(0.1, value)) : 1
    }

    init(darkness: Double, ambient: Double, mode: CinemaLightMode, requested: Bool,
         ended: Bool, failed: Bool, reduceMotion: Bool, dimAmount: Double = 1, paused: Bool = false) {
        target = mode.dimLevel(requested: requested, paused: paused, ended: ended, failed: failed)
        animate = !reduceMotion
        strength = Float(Self.dimAmount(dimAmount))
        let dark = darkness.isFinite ? min(1, max(0, darkness)) : 0.8
        let fill = ambient.isFinite ? min(1, max(0, ambient)) : 0.1
        house = Float(min(1, 0.95 - 0.38 * dark + 0.4 * fill))
    }

    var duration: Double { target == 1 ? 1.65 : 0.85 }

    func level(from start: Float, elapsed: Double) -> Float {
        guard animate else { return target }
        let u = Float(min(1, max(0, elapsed / duration)))
        if u == 1 { return target }
        return start + (target - start) * u * u * (3 - 2 * u)
    }

    /// Warm house lights give way to blue cove spill. Keep the steps
    /// readable without leaving the wall behind the film illuminated.
    func tint(_ zone: Zone, at dim: Float) -> SIMD3<Float> {
        let warm = SIMD3<Float>(1, 0.97, 0.91)
        // Keep the amber row markers warm. The rest of the room picks up
        // the cooler colour of the coves as the overhead lighting subsides.
        let night = zone == .aisles ? warm : SIMD3<Float>(0.81, 0.90, 1)
        // Keep the fade clock independent of the slider. An edit during a
        // fade changes the mix immediately without restarting the animation.
        let mix = zone.dimmedFraction(dim) * strength
        return (warm * (1 - mix) + night * (mix * zone.nightLevel)) * house
    }
}

/// Project the system's low-frequency dock light onto the actual room, not
/// a second video plane. All dimensions are in metres, independent of seat.
struct AsterBounce: Equatable {
    let moment: SIMD2<Float>
    let variance: SIMD2<Float>
    let footprint: SIMD2<Float>
    let gain: Float

    init?(picture: CGSize) {
        guard picture.width > 0, picture.width <= AsterSeat.maximumWidth,
              picture.height > 0, picture.height <= AsterSeat.maximumHeight else { return nil }
        let width = Float(picture.width)
        let dock = max(width, Float(picture.height) * 2.4)
        guard dock >= 1 else { return nil }
        // Approximate the distance-weighted emitter UV in the shader instead
        // of baking a single set of UVs for one aspect and seating layout.
        // Ray points TO the screen. Shader Graph UVs run up from the bottom.
        moment = SIMD2(-0.5, -0.225) * dock
        variance = SIMD2(0.34, 0.064) * (dock * dock)
        // A narrow picture should light less of the room, even though its
        // enclosing dock is wider. Keep the far wall inside the EXR.
        footprint = SIMD2(-0.15, 0.19) / max(4.8, width)
        gain = 0.24 * (width / Float(AsterSeat.maximumWidth))
    }

    func material(_ template: ShaderGraphMaterial, screen: SIMD3<Float>,
                  texture: TextureResource) throws -> ShaderGraphMaterial {
        var result = template
        try result.setParameter(name: "Lightmap", value: .textureResource(texture))
        try result.setParameter(name: "Screen", value: .simd3Float(screen))
        try result.setParameter(name: "Moment", value: .simd2Float(moment))
        try result.setParameter(name: "Variance", value: .simd2Float(variance))
        try result.setParameter(name: "Footprint", value: .simd2Float(footprint))
        try result.setParameter(name: "Gain", value: .float(gain))
        return result
    }
}

/// Shared baked auditorium kit. It has no video, collision or input targets.
/// VPStudio owns exactly one movie and the reflective floor underneath it.
@MainActor
final class AsterCinema {
    enum LoadError: Error { case missingPackage, missingPart(String), missingLightmap(String) }

    let root: Entity
    private let tiers: [(Entity, Entity)]
    private struct Surface {
        let mesh: Entity
        let zone: AsterLighting.Zone
        let circuit: AsterLighting.Circuit
        let baked: UnlitMaterial
    }
    private let surfaces: [Surface]
    private let apron: Surface
    private var reflecting = false
    private var diffuse: ShaderGraphMaterial?
    private var projection: AsterBounce?
    private var seat: AsterSeat?
    private var lighting: AsterLighting?
    private var dim: Float = 0
    private var fade: Task<Void, Never>?

    var houseLightsSettled: Bool { lighting?.target == dim }

    static func load(in bundle: Bundle = .main) async throws -> AsterCinema {
        guard let url = bundle.url(forResource: "AsterCinema", withExtension: "usdz") else {
            throw LoadError.missingPackage
        }
        let entity = try await Entity(contentsOf: url)
        try Task.checkCancellation()
        return try AsterCinema(entity)
    }

    init(_ entity: Entity) throws {
        var textured: [Surface] = []
        func surface(_ name: String, _ zone: AsterLighting.Zone, _ circuit: AsterLighting.Circuit) throws -> Surface {
            guard let model = entity.findEntity(named: name) else { throw LoadError.missingPart(name) }
            let materials = model.components[ModelComponent.self]?.materials
            guard let material = materials?.first as? PhysicallyBasedMaterial,
                  let map = material.baseColor.texture else { throw LoadError.missingLightmap(name) }
            var baked = UnlitMaterial()
            baked.color = .init(texture: map)
            model.components[ModelComponent.self]?.materials = [baked]
            return Surface(mesh: model, zone: zone, circuit: circuit, baked: baked)
        }
        func part(_ name: String, _ zone: AsterLighting.Zone,
                  _ circuit: AsterLighting.Circuit = .middle) throws -> Entity {
            let part = try surface(name, zone, circuit)
            textured.append(part)
            return part.mesh
        }
        _ = try part("Proscenium", .screenWall)
        _ = try part("Wings", .screenWall)
        _ = try part("Rear", .walls, .back)
        let bays: [(String, AsterLighting.Circuit)] = [("Front", .front), ("Middle", .middle), ("Back", .back)]
        for (name, circuit) in bays {
            _ = try part("Vault" + name, .ceiling, circuit)
            _ = try part("Left" + name, .walls, circuit)
            _ = try part("Right" + name, .walls, circuit)
        }
        // Row markers and steps stay put. The carpet and contact shadows
        // beneath the chairs move and dim with the seating module.
        for name in ["Landings", "Aisles"] { _ = try part(name, .aisles) }
        tiers = try (0..<AsterSeat.rowCount).map {
            (try part("Row\($0)", .recliners, .module($0)), try part("Tread\($0)", .recliners, .module($0)))
        }
        apron = try surface("Apron", .walls, .front)
        surfaces = textured
        root = entity
    }

    @discardableResult
    func place(_ next: AsterSeat) -> Bool {
        guard seat != next else { return false }
        seat = next
        root.position = -next.eye
        for (i, tier) in tiers.enumerated() {
            let position = next.position(ofModule: i)
            tier.0.position = position
            tier.1.position = position
        }
        if projection != nil, diffuse != nil {
            refreshProjection()
        } else {
            applyLight(dim)
        }
        return true
    }

    func installDiffuse(_ template: ShaderGraphMaterial) {
        diffuse = template
        if projection != nil { refreshProjection() }
    }

    // The room and the system shader can finish loading in either order.
    // Until both are ready keep the textured floor, never a second plane.
    func reflectMovie(_ enabled: Bool, using template: ShaderGraphMaterial?) {
        let next = enabled && template != nil
        guard next != reflecting else { return }
        reflecting = next
        if next, var reflection = template, let map = apron.baked.color.texture {
            do {
                try reflection.setParameter(name: "Lightmap", value: .textureResource(map.resource))
                apron.mesh.components[ModelComponent.self]?.materials = [reflection]
            } catch {
                restoreApron()
            }
        } else {
            apron.mesh.components[ModelComponent.self]?.materials = [apron.baked]
        }
        lightApron()
    }

    private func restoreApron() {
        Logger(subsystem: "com.vpstudio", category: "AsterCinema").error("Floor reflection unavailable; keeping baked lighting")
        apron.mesh.components[ModelComponent.self]?.materials = [apron.baked]
    }

    private func lightApron() {
        guard let lighting else { return }
        do {
            try illuminate(apron, using: lighting)
        } catch {
            restoreApron()
            // The baked material has no shader parameters that can fail.
            try? illuminate(apron, using: lighting)
        }
    }

    @discardableResult
    func project(_ light: AsterBounce?) -> Bool {
        guard light != projection else { return false }
        projection = light
        refreshProjection()
        return true
    }

    private func refreshProjection() {
        guard let diffuse else { return }
        do {
            for surface in surfaces where surface.zone != .screenWall {
                let mesh = surface.mesh
                if let projection, let map = surface.baked.color.texture {
                    let center = mesh.convert(position: AsterSeat.screenCenter, from: root)
                    let material = try projection.material(diffuse, screen: center, texture: map.resource)
                    mesh.components[ModelComponent.self]?.materials = [material]
                } else {
                    mesh.components[ModelComponent.self]?.materials = [surface.baked]
                }
            }
            applyLight(dim)
        } catch {
            restoreBakedLighting()
        }
    }

    private func restoreBakedLighting() {
        Logger(subsystem: "com.vpstudio", category: "AsterCinema").error("Movie light unavailable; keeping baked lighting")
        diffuse = nil
        for surface in surfaces {
            surface.mesh.components[ModelComponent.self]?.materials = [surface.baked]
        }
        applyLight(dim)
    }

    func stopFade() {
        fade?.cancel()
        fade = nil
        lighting = nil
    }

    func illuminate(_ cue: AsterLighting) {
        guard lighting != cue else { return }
        let previous = lighting
        lighting = cue
        if previous?.target == cue.target, previous?.animate == cue.animate {
            applyLight(dim) // brightness slider, not a new transition
            return
        }
        fade?.cancel()
        fade = nil
        guard cue.animate, dim != cue.target else {
            applyLight(cue.target)
            return
        }
        let start = dim
        applyLight(start)
        let began = ProcessInfo.processInfo.systemUptime
        fade = Task { @MainActor [weak self] in
            while !Task.isCancelled, self != nil {
                do { try await Task.sleep(for: .milliseconds(33)) } catch { return }
                guard !Task.isCancelled else { return }
                let elapsed = ProcessInfo.processInfo.systemUptime - began
                self?.applyLight(cue.level(from: start, elapsed: elapsed))
                if elapsed >= cue.duration { return }
            }
        }
    }

    private func applyLight(_ level: Float) {
        guard let lighting else { return }
        dim = level
        lightApron()
        do {
            for surface in surfaces { try illuminate(surface, using: lighting) }
        } catch {
            restoreBakedLighting()
        }
    }

    private func illuminate(_ surface: Surface, using lighting: AsterLighting) throws {
        let rgb = lighting.tint(surface.zone, at: surface.circuit.progress(dim, seat: seat))
        let tint = UIColor(red: CGFloat(rgb.x), green: CGFloat(rgb.y), blue: CGFloat(rgb.z), alpha: 1)
        let mesh = surface.mesh
        let current = mesh.components[ModelComponent.self]?.materials.first
        if var material = current as? ShaderGraphMaterial {
            try material.setParameter(name: "HouseTint", value: .color(tint.cgColor))
            mesh.components[ModelComponent.self]?.materials = [material]
        } else if var material = current as? UnlitMaterial, material.color.tint != tint {
            material.color.tint = tint
            mesh.components[ModelComponent.self]?.materials = [material]
        }
    }
}

#endif
