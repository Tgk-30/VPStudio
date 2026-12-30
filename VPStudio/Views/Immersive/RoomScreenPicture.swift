import simd

/// Where a room's movie picture goes on the room's own `Screen` mesh, when the
/// app (not AVKit's docking) draws it: aspect-fitted inside the mesh's face,
/// upright and facing the seat, a few millimetres in front of the mesh, which
/// stays behind it as the black letterbox.
///
/// `VideoMaterial` stretched the video over whatever UVs and plane the room's
/// author exported; computing a fresh plane from the mesh's face keeps every
/// room (Blender's XZ planes, the app's XY planes, any scale) the same.
enum RoomScreenPicture {
    /// Clearance in front of the screen mesh, against z-fighting.
    static let lift: Float = 0.004

    struct Placement: Equatable {
        let center: SIMD3<Float>
        let orientation: simd_quatf
        let size: SIMD2<Float>
    }

    /// - Parameters:
    ///   - center: the face's centre in world space.
    ///   - halfWidth: world vector from the centre to the face's local +x edge.
    ///   - halfHeight: world vector from the centre to the face's other edge.
    ///   - eye: where the viewer sits, to pick the front of the face.
    ///   - aspect: the picture's width / height (one eye for frame-packed 3D),
    ///     or nil to fill the face.
    static func placement(center: SIMD3<Float>, halfWidth: SIMD3<Float>, halfHeight: SIMD3<Float>,
                          eye: SIMD3<Float>, aspect: Float?) -> Placement? {
        let width = 2 * simd_length(halfWidth), height = 2 * simd_length(halfHeight)
        guard width.isFinite, height.isFinite, width > 0.01, height > 0.01 else { return nil }
        var up = halfHeight / (height / 2)
        if up.y < 0 { up = -up }
        var right = halfWidth / (width / 2)
        var normal = simd_cross(right, up)
        guard simd_length_squared(normal) > 1e-6 else { return nil }
        normal = simd_normalize(normal)
        // Seen from the seat, +x must run to the viewer's right.
        if simd_dot(eye - center, normal) < 0 {
            right = -right
            normal = -normal
        }
        let size = fitted(width: width, height: height, aspect: aspect)
        let orientation = simd_quatf(simd_float3x3(columns: (right, up, normal)))
        return Placement(center: center + normal * lift, orientation: orientation, size: size)
    }

    /// The largest picture of `aspect` inside a face, or the face for nil.
    static func fitted(width: Float, height: Float, aspect: Float?) -> SIMD2<Float> {
        guard let aspect, aspect.isFinite, aspect > 0, height > 0 else { return SIMD2(width, height) }
        return aspect > width / height ? SIMD2(width, width / aspect) : SIMD2(height * aspect, height)
    }

    /// The picture's aspect from a decoded video size, or nil while unknown.
    static func aspect(videoSize width: Double, _ height: Double) -> Float? {
        guard width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
        return Float(width / height)
    }
}
