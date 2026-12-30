#if os(visionOS)
import RealityKit
import RealityKitContent
import simd

/// A separate entity keeps the dock alive when the app's fallback video mesh is hidden.
@MainActor
enum ImmersiveVideoDock {
    final class DockEntity: Entity {
        var requestedTransform: simd_float4x4?
        var requestedWidth: Float?

        required init() { super.init() }
    }

    static func make() -> Entity {
        let entity = DockEntity()
        entity.name = "vpstudio-system-video-dock"
        return entity
    }

    /// A screen mesh's picture face in its own units. Blender exports a plane
    /// lying in its local XZ plane (y extent 0), the app's planes use XY: the
    /// width is local x and the height is the larger of the other two extents.
    nonisolated static func screenFace(extents: SIMD3<Float>) -> SIMD2<Float> {
        SIMD2(extents.x, max(extents.y, extents.z))
    }

    /// The system docks video in a 2.4:1 region, fitted to its width. Choose
    /// the width so a picture of `aspect` fits inside `width`×`height`: 16:9 on
    /// a 16:9 screen fills it, wider films letterbox inside it. Without a known
    /// aspect the region encloses both dimensions (the screen's height is kept).
    nonisolated static func regionWidth(width: Float, height: Float, aspect: Float?) -> Float {
        guard let aspect, aspect.isFinite, aspect > 0, width > 0, height > 0 else { return max(width, height * 2.4) }
        return aspect <= 2.4 ? 2.4 * min(height, width / aspect) : min(width, height * aspect)
    }

    @discardableResult
    static func update(_ dock: Entity, screen: Entity, width: Float, height: Float,
                       placementAnchor: Entity? = nil, aspect: Float? = nil) -> Bool {
        guard let dock = dock as? DockEntity else { return false }
        let transform = screen.transformMatrix(relativeTo: nil)
        // Compare app requests, not the live entity transform that the system
        // may adjust while docking. Reasserting it fights AVKit's placement.
        let moved = dock.requestedTransform.map { !approximatelyEqual($0, transform) } ?? true
        if moved {
            // Moving the published region itself can overwrite AVKit's local
            // orientation while video is docked. Cinema owns the parent pose.
            (placementAnchor ?? dock).setTransformMatrix(transform, relativeTo: nil)
            dock.requestedTransform = transform
        }
        // The system's region is always 2.4:1. Enclose both dimensions, so a 16:9
        // movie retains the configured screen height instead of unexpectedly shrinking.
        let regionWidth = regionWidth(width: width, height: height, aspect: aspect)
        // Never register the default one-metre region before its real geometry,
        // or replace an unchanged component on every RealityView update.
        let resized = dock.requestedWidth != regionWidth
        if resized {
            var component = dock.components[DockingRegionComponent.self] ?? DockingRegionComponent()
            component.width = regionWidth
            dock.components.set(component)
            dock.requestedWidth = regionWidth
            PlaybackTrace.emit("native video dock width=\(regionWidth) position=\(dock.position(relativeTo: nil))")
        }
        return moved || resized
    }

    private static func approximatelyEqual(_ lhs: simd_float4x4, _ rhs: simd_float4x4) -> Bool {
        // Matrix decomposition introduces tiny scale/rotation differences. An
        // exact comparison republishes a stationary dock every frame, causing
        // AVKit to repeatedly rescale its already-docked video.
        for column in 0..<4 {
            if simd_length_squared(lhs[column] - rhs[column]) > 0.00000001 { return false }
        }
        return true
    }

    static func reflectionMaterial() async throws -> ShaderGraphMaterial {
        try await ShaderGraphMaterial(named: "/CinemaReflection/Material", from: "CinemaReflection", in: realityKitContentBundle)
    }
}
#endif
