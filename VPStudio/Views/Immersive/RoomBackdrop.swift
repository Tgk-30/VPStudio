#if os(visionOS)
import RealityKit
import UIKit
import Foundation
import Observation
import simd

/// Scenery only. Neither the video screen nor its dock, captions, or controls
/// ever belong to a fading entity.
@MainActor
final class RoomBackdrop {
    let root: Entity
    private let sky: ModelEntity?
    let floor: Entity?
    /// The VPStudio Cinema shown inside another room's scene.
    let guest: GuestCinema?
    private let fitted: Bool
    /// Brought into another room and laid out once around the film's place: film and scenery only move together.
    var isFittedToTheFilm: Bool { fitted || guest != nil }

    init(root: Entity, sky: ModelEntity? = nil, floor: Entity? = nil, guest: GuestCinema? = nil, fitted: Bool = false) {
        self.root = root
        self.fitted = fitted
        self.sky = sky
        self.floor = floor
        self.guest = guest
    }

    // Translucent walls can composite over a SwiftUI caption even when
    // physically behind it. Keep baked rooms opaque, as we do the sky.
    // Captured for one dip, after the original screen has left this hierarchy,
    // and let go at full brightness: house lights can change the walls between two dips.
    private var dimmedFrom: [(Entity, [UnlitMaterial])]?

    private func bakedSurfaces() -> [(Entity, [UnlitMaterial])] {
        if let dimmedFrom { return dimmedFrom }
        let surfaces = currentSurfaces()
        dimmedFrom = surfaces
        return surfaces
    }

    private func currentSurfaces() -> [(Entity, [UnlitMaterial])] {
        var pending = [root]
        var surfaces: [(Entity, [UnlitMaterial])] = []
        while let entity = pending.popLast() {
            pending.append(contentsOf: entity.children)
            guard let model = entity.components[ModelComponent.self] else { continue }
            guard let materials = model.materials as? [UnlitMaterial], surfaces.count < 128 else { return [] }
            surfaces.append((entity, materials))
        }
        return surfaces
    }

    private func dimBakedRoom(_ level: Float) {
        for (entity, originals) in bakedSurfaces() {
            guard var model = entity.components[ModelComponent.self] else { continue }
            model.materials = originals.map { original in
                guard level < 1 else { return original }
                var material = original
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                guard original.color.tint.getRed(&r, green: &g, blue: &b, alpha: &a) else { return original }
                let gain = CGFloat(level)
                material.color.tint = UIColor(red: r * gain, green: g * gain, blue: b * gain, alpha: a)
                return material
            }
            entity.components.set(model)
        }
    }

    func display(_ level: Float) {
        root.isEnabled = level > 0
        guard level > 0 else { return }
        if sky == nil, !bakedSurfaces().isEmpty {
            dimBakedRoom(level)
            if level >= 1 { dimmedFrom = nil }
            return
        }
        // On visionOS 27 an opacity component on a closed panorama can
        // make the entire sky transparent. Modulate its opaque tint instead.
        if let sky, var material = sky.model?.materials.first as? UnlitMaterial {
            material.color.tint = .init(white: CGFloat(level), alpha: 1)
            sky.model?.materials = [material]
        }
        guard let surface = sky == nil ? root : floor else { return }
        if level == 1 { surface.components.remove(OpacityComponent.self) }
        else { surface.components.set(OpacityComponent(opacity: level)) }
    }

    enum LoadError: Error { case unavailable }

    static func load(_ asset: EnvironmentAsset, using manager: EnvironmentCatalogManager,
                     screen: ModelEntity) async throws -> (RoomBackdrop, EnvironmentType) {
        guard let url = await manager.assetAccess(for: asset).url else { throw LoadError.unavailable }
        try Task.checkCancellation()
        if await manager.immersiveSpaceID(for: asset) == EnvironmentType.hdriSkybox.immersiveSpaceId {
            let key = HDRIDecodedImageCache.makeKey(assetID: asset.id, url: url)
            let generation = HDRIDecodedImageCache.shared.currentGeneration
            let images: HDRISkyboxDecodedImages
            if let cached = HDRIDecodedImageCache.shared.entry(for: key) {
                images = cached
            } else {
                guard let fresh = await HDRIPanoramaDecodeCoordinator.shared.decodedImages(for: key, url: url,
                    decode: { HDRISkyboxEnvironment.loadHDRImages(from: $0) }) else { throw LoadError.unavailable }
                try Task.checkCancellation()
                HDRIDecodedImageCache.shared.store(fresh, for: key, startedAtGeneration: generation)
                images = fresh
            }
            return (try await HDRISkyboxEnvironment.makeBackdrop(images, asset: asset), .hdriSkybox)
        }
        let model = try await Entity(contentsOf: url)
        try Task.checkCancellation()
        let result = CustomEnvironmentEntityTraversal.findScreenEntity(in: model)
        guard result.termination == .completed else { throw LoadError.unavailable }
        BakedLightmapMaterials.showUnlit(in: model)
        let wrapper = Entity()
        wrapper.addChild(model)
        if let mesh = result.entity {
            guard let origin = face(mesh), let target = face(screen) else { throw LoadError.unavailable }
            try align(wrapper, from: origin, to: target)
            // The original screen supplies the backing. Never composite two
            // coplanar surfaces or move the movie to the imported mesh.
            mesh.model = nil
        }
        return (RoomBackdrop(root: wrapper, fitted: true), .customEnvironment)
    }

    static func face(_ mesh: ModelEntity) -> RoomScreenPicture.Placement? {
        guard let bounds = mesh.model?.mesh.bounds else { return nil }
        let size = ImmersiveVideoDock.screenFace(extents: bounds.extents)
        let up: SIMD3<Float> = bounds.extents.y >= bounds.extents.z ? [0, 1, 0] : [0, 0, 1]
        let center = mesh.convert(position: bounds.center, to: nil)
        return RoomScreenPicture.placement(center: center,
            halfWidth: mesh.convert(position: bounds.center + [size.x / 2, 0, 0], to: nil) - center,
            halfHeight: mesh.convert(position: bounds.center + up * (size.y / 2), to: nil) - center,
            eye: RoomControlsPlacement.fallbackEye, aspect: nil)
    }

    /// Fit the room to the existing movie, never the reverse.
    static func align(_ room: Entity, from source: RoomScreenPicture.Placement,
                      to target: RoomScreenPicture.Placement) throws {
        let scale = max(target.size.x / source.size.x, target.size.y / source.size.y)
        guard scale.isFinite, scale > 0 else { throw LoadError.unavailable }
        let rotation = target.orientation * source.orientation.inverse
        room.scale = .init(repeating: scale)
        room.orientation = rotation
        room.position = target.center - rotation.act(source.center * scale)
            - target.orientation.act([0, 0, 0.012])
    }
}

/// The VPStudio Cinema, reached from another room. The scene that opened keeps its film, dock,
/// captions and controls; this brings the hall, the seat and the house lights, laid out around
/// the viewer as the cinema's own scene does it: the film's place comes from the seat.
@MainActor @Observable
final class GuestCinema {
    struct Cue: Equatable {
        var seat = AsterSeat(.default)
        /// The cinema before its settings are known.
        var lights = AsterLighting(darkness: 0.8, ambient: 0.1, mode: .dimmed,
                                   requested: true, ended: false, failed: false, reduceMotion: true)
    }

    @ObservationIgnored let root = Entity()
    /// The hall's screen opening, for the parts that measure a room's screen mesh. It draws nothing.
    @ObservationIgnored let screen = ModelEntity(
        mesh: .generatePlane(width: Float(AsterSeat.maximumWidth), height: Float(AsterSeat.maximumHeight)), materials: [])
    @ObservationIgnored private let hall: AsterCinema
    @ObservationIgnored private let eye: SIMD3<Float>
    @ObservationIgnored private let forward: SIMD3<Float>
    private(set) var seat: AsterSeat

    /// - Parameter picture: where the film is now; the hall opens in that direction.
    init(hall: AsterCinema, eye: SIMD3<Float>, picture: SIMD3<Float>, cue: Cue) {
        self.hall = hall
        self.eye = eye
        let away = SIMD3<Float>(picture.x - eye.x, 0, picture.z - eye.z)
        forward = simd_length(away) > 0.05 ? simd_normalize(away) : [0, 0, -1]
        seat = cue.seat
        root.position = eye
        root.addChild(hall.root)
        root.orientation = face.orientation
        follow(cue)
    }

    /// The screen opening from this seat.
    var face: RoomScreenPicture.Placement {
        let up = SIMD3<Float>(0, 1, 0)
        return .init(center: eye + up * (AsterSeat.screenCenter.y - seat.eye.y)
                        + forward * (seat.distance - CinemaImmersivePlacementPolicy.screenForwardOffset),
                     orientation: simd_quatf(simd_float3x3(columns: (simd_cross(forward, up), up, -forward))),
                     size: [Float(AsterSeat.maximumWidth), Float(AsterSeat.maximumHeight)])
    }

    func follow(_ cue: Cue) {
        if seat != cue.seat { seat = cue.seat }
        hall.place(cue.seat)
        hall.illuminate(cue.lights)
        screen.position = face.center
        screen.orientation = face.orientation
    }

    func stop() { hall.stopFade() }
}
#endif
