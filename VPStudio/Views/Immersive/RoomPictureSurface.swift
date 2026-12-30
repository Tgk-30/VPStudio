#if os(visionOS)
import CoreGraphics
import RealityKit

/// The material is already per-eye: a UV rectangle here is a crop within
/// *each* view, never a second split of the packed source.
struct RoomPictureSurface: Equatable {
    let pose: RoomScreenAdjustment.Placement
    var size: SIMD2<Float> { pose.size }
    var edgeDepth: Float { RoomScreenAdjustment.sag(width: size.x, sweep: pose.sweep) }
    var captionSize: SIMD2<Float> { [2 * position([1, 0]).x, size.y] }
    let source: CGRect

    @MainActor
    init(face: SIMD2<Float>, aspect: Float?, picture: PlayerPicturePresentation, enabled: Bool = true,
         depth: Float = 4) {
        let fitted: SIMD2<Float>
        // Stage validates in points. A small imported screen can be <1 m.
        let points = CGSize(width: CGFloat(face.x) * 100, height: CGFloat(face.y) * 100)
        let stage = PlayerPictureFraming.Stage(points, ratio: aspect.map { CGFloat($0) })
        picture.roomStage = enabled ? stage : nil
        if enabled, let stage, picture.framing != .fit {
            let mapping = picture.framing.mapping(in: stage)
            fitted = [Float(mapping.visible.width / 100), Float(mapping.visible.height / 100)]
            source = mapping.source
        } else {
            fitted = RoomScreenPicture.fitted(width: face.x, height: face.y, aspect: aspect)
            source = CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        let settings = picture.screen
        let trim = enabled ? settings.value : .authored
        pose = trim.placement(kind: settings.room?.kind ?? .wall, face: face, picture: fitted, depth: depth)
    }

    /// A revolved strip of constant arc length. The centre stays on the
    /// original plane, with both edges curving towards the viewer.
    func position(_ point: SIMD2<Float>) -> SIMD3<Float> {
        let x = point.x - 0.5, y = (0.5 - point.y) * size.y
        guard pose.sweep > 0 else { return [x * size.x, y, 0] }
        let radius = size.x / pose.sweep, angle = x * pose.sweep
        return [sin(angle) * radius, y, (1 - cos(angle)) * radius]
    }

    func orientation(from initial: simd_quatf) -> simd_quatf {
        initial * simd_quatf(angle: pose.pitch, axis: [1, 0, 0])
    }

    func needsNewMesh(after previous: Self?) -> Bool {
        previous?.size != size || previous?.source != source || previous?.pose.sweep != pose.sweep
    }

    /// Mesh UVs have v=0 at the bottom. Picture and caption coordinates
    /// have y=0 at the top.
    func textureCoordinate(_ point: SIMD2<Float>) -> SIMD2<Float> {
        [Float(source.minX) + point.x * Float(source.width),
         1 - Float(source.minY) - point.y * Float(source.height)]
    }

    @MainActor
    func mesh() -> MeshResource {
        if pose.sweep > 0 || source != CGRect(x: 0, y: 0, width: 1, height: 1) {
            let count = pose.sweep > 0 ? 48 : 1
            var vertices: [SIMD3<Float>] = [], coordinates: [SIMD2<Float>] = [], indices: [UInt32] = []
            for column in 0...count {
                let x = Float(column) / Float(count)
                for y: Float in [0, 1] {
                    vertices.append(position([x, y]))
                    coordinates.append(textureCoordinate([x, y]))
                }
                if column < count {
                    let i = UInt32(column * 2)
                    indices.append(contentsOf: [i, i + 1, i + 2, i + 2, i + 1, i + 3])
                }
            }
            var plane = MeshDescriptor(name: "picture-aperture")
            plane.positions = MeshBuffers.Positions(vertices)
            plane.textureCoordinates = MeshBuffers.TextureCoordinates(coordinates)
            plane.primitives = .triangles(indices)
            if let mesh = try? MeshResource.generate(from: [plane]) { return mesh }
        }
        return MeshResource.generatePlane(width: size.x, height: size.y)
    }

    /// Keep the whole display set (including authored signs) on the chord
    /// in front of the closest curved edge. A tangent plane cuts the tips off.
    @MainActor
    func attachCaptions(_ panel: Entity?, to picture: Entity, canvasMetres: CGSize) {
        ImmersiveBitmapCaptions.attach(panel, to: picture, size: captionSize, canvasMetres: canvasMetres)
        if let panel, panel.parent === picture { panel.position.z = edgeDepth + RoomScreenPicture.lift }
    }

    /// A SwiftUI point on an attachment is not one design point on
    /// the distant screen. Map the *maximum* line width, not the length
    /// of this cue, so the font size stays constant as dialogue changes.
    func ribbonScale(maxWidth: CGFloat, metresPerPoint: CGFloat) -> Float {
        let width = maxWidth * metresPerPoint
        guard width.isNormal, width > 0 else { return 1 }
        return captionSize.x * Float(ScreenSizePreset.subtitleWidthFraction / width)
    }

    /// The bottom-anchored text ribbon grows up from just inside the
    /// picture. Use attachment-local bounds so an old scale cannot feed
    /// back into the next layout when the cue changes.
    @MainActor
    func placeRibbon(_ panel: Entity, on screen: Entity, preferredScale: Float = 1) {
        let rotation = screen.orientation(relativeTo: nil)
        let offset = SIMD3<Float>(0, -size.y * 0.44, edgeDepth + RoomScreenPicture.lift)
        panel.position = screen.position(relativeTo: nil) + rotation.act(offset)
        panel.orientation = rotation
        let bounds = panel.visualBounds(relativeTo: panel).extents
        let width = bounds.x > 0 ? captionSize.x * 0.94 / bounds.x : preferredScale
        let height = bounds.y > 0 ? size.y * 1.76 / bounds.y : preferredScale
        panel.scale = SIMD3(repeating: min(preferredScale, width, height))
    }
}
#endif
