#if os(visionOS)
import RealityKit
import SwiftUI

/// A replacement for the screen material's flat geometry, mounted inside
/// the room stage. The playback session and its single mirror do not move.
@MainActor
final class RoomProjection {
    static let radius: Float = 12
    let root = Entity()
    let captions = Entity()
    private let dome = ModelEntity()
    private let surround = ModelEntity()
    private var mode: PictureProjection = .flat
    private var source: ObjectIdentifier?
    private var anchored = false
    private weak var catcher: Entity?
    private var originalCollision: CollisionComponent?
    var active: Bool { mode != .flat }
    var forward: SIMD3<Float> { root.orientation(relativeTo: nil).act([0, 0, -1]) }

    init() {
        root.name = "room-projection"
        root.addChild(dome)
        root.addChild(captions)
        root.addChild(surround)
        captions.position = [0, 0, -4]
        root.isEnabled = false
    }

    static func mesh(_ mode: PictureProjection) throws -> MeshResource {
        let rows = 72, columns = mode == .full ? 144 : 72
        var positions: [SIMD3<Float>] = [], coordinates: [SIMD2<Float>] = [], indices: [UInt32] = []
        positions.reserveCapacity((rows + 1) * (columns + 1))
        for row in 0...rows {
            for column in 0...columns {
                let point = SIMD2(Float(column) / Float(columns), Float(row) / Float(rows))
                positions.append(mode.direction(point) * radius)
                coordinates.append(mode.textureCoordinate(point))
                guard column < columns, row < rows else { continue }
                let i = UInt32(row * (columns + 1) + column), j = i + UInt32(columns + 1)
                if row > 0 { indices += [i, j, i + 1] }
                if row < rows - 1 { indices += [i + 1, j, j + 1] }
            }
        }
        var descriptor = MeshDescriptor(name: "surrounding-video")
        descriptor.positions = MeshBuffers.Positions(positions)
        descriptor.textureCoordinates = MeshBuffers.TextureCoordinates(coordinates)
        descriptor.primitives = .triangles(indices)
        return try MeshResource.generate(from: [descriptor])
    }

    /// Capture once (or once the first tracked pose becomes available).
    /// Looking around must not make the image follow the viewer.
    func center(on head: simd_float4x4?) {
        guard !anchored else { return }
        let entry = head.map(RoomFront.entry)
        let eye = head.map { SIMD3($0.columns.3.x, $0.columns.3.y, $0.columns.3.z) } ?? RoomControlsPlacement.fallbackEye
        let direction = entry.map { ImmersiveControlsPolicy.safeHorizontalForward(from: $0.columns.2) } ?? [0, 0, -1]
        root.setPosition(eye, relativeTo: nil)
        root.setOrientation(RoomControlsPlacement.facing(eye, from: eye + direction), relativeTo: nil)
        anchored = head != nil
    }

    /// After a recentre: the picture around the viewer opens at the new entry pose.
    func turn(to entry: simd_float4x4) {
        guard active else { return }
        anchored = false
        center(on: entry)
    }

    @discardableResult
    func update(_ next: PictureProjection, screen: ModelEntity?, renderer: ObjectIdentifier?,
                tracker: HeadTracker, tapCatcher: Entity?) -> Bool {
        guard next != .flat, let renderer, let screen, let material = screen.model?.materials.first as? VideoMaterial else {
            stop()
            return false
        }
        if mode != next {
            guard let mesh = try? Self.mesh(next) else { stop(); return false }
            dome.model = ModelComponent(mesh: mesh, materials: [material])
            if surround.model == nil {
                surround.model = ModelComponent(mesh: .generateSphere(radius: Self.radius + 1),
                    materials: [UnlitMaterial(color: .black)])
                surround.scale.x = -1
            }
            if mode == .flat { anchored = false }
            mode = next
        } else if source != renderer {
            dome.model?.materials = [material]
        }
        source = renderer
        root.isEnabled = true
        if !anchored { center(on: tracker.isTracking ? tracker.headTransform : nil) }
        screen.isEnabled = false
        if let tapCatcher {
            if catcher !== tapCatcher {
                restoreCatcher()
                catcher = tapCatcher
                originalCollision = tapCatcher.components[CollisionComponent.self]
                tapCatcher.components.set(enclosure)
            }
            tapCatcher.setPosition(root.position(relativeTo: nil), relativeTo: nil)
            tapCatcher.setOrientation(root.orientation(relativeTo: nil), relativeTo: nil)
        }
        return true
    }

    /// Six thin boxes, not one containing the eye: the existing indirect
    /// tap target remains reachable at the rear as well as straight ahead.
    private lazy var enclosure: CollisionComponent = {
        var panels: [ShapeResource] = []
        for axis in 0..<3 {
            var size = SIMD3<Float>(repeating: 12.1)
            size[axis] = 0.02
            let wall = ShapeResource.generateBox(size: size)
            var position = SIMD3<Float>.zero
            position[axis] = 6
            panels.append(wall.offsetBy(translation: position))
            panels.append(wall.offsetBy(translation: -position))
        }
        return CollisionComponent(shapes: panels, mode: .trigger, filter: .default)
    }()

    private func restoreCatcher() {
        if let originalCollision { catcher?.components.set(originalCollision) }
        else { catcher?.components.remove(CollisionComponent.self) }
        catcher = nil
        originalCollision = nil
    }

    func stop() {
        guard active else { return }
        restoreCatcher()
        root.isEnabled = false
        dome.model = nil
        source = nil
        anchored = false
        mode = .flat
    }

    func attach(_ bitmap: Entity?, canvasMetres: CGSize) {
        ImmersiveBitmapCaptions.attach(bitmap, to: captions, size: [2.8, 1.575], canvasMetres: canvasMetres)
        bitmap?.position = [0, 0, RoomScreenPicture.lift]
    }

    func placeRibbon(_ panel: Entity, designWidth: CGFloat, metresPerPoint: CGFloat) {
        let rotation = captions.orientation(relativeTo: nil)
        panel.position = captions.position(relativeTo: nil) + rotation.act([0, -0.7, RoomScreenPicture.lift])
        panel.orientation = rotation
        let design = designWidth * metresPerPoint
        let preferred = design.isNormal && design > 0 ? Float(2.24 / design) : 1
        let bounds = panel.visualBounds(relativeTo: panel).extents
        let width = bounds.x > 0 ? 2.65 / bounds.x : preferred
        let height = bounds.y > 0 ? 2.8 / bounds.y : preferred
        panel.scale = SIMD3(repeating: min(preferred, width, height))
    }
}
#endif
