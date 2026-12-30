import CoreGraphics
import RealityKit
import Testing
import UIKit
@testable import VPStudio

@MainActor
@Suite
struct BakedLightmapMaterialsTests {
    private func texture() throws -> TextureResource {
        let context = try #require(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(UIColor.orange.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        return try TextureResource(image: try #require(context.makeImage()), options: .init(semantic: .color))
    }

    @Test func aBlackSurfaceWithAnEmissiveLightmapIsShownUnlit() throws {
        var baked = PhysicallyBasedMaterial()
        baked.baseColor = .init(tint: .black)
        baked.emissiveColor = .init(color: .white, texture: .init(try texture()))
        let unlit = try #require(BakedLightmapMaterials.unlitReplacement(for: baked))
        #expect(unlit.color.texture != nil)
    }

    @Test func ordinaryLitMaterialsAreLeftAlone() throws {
        var painted = PhysicallyBasedMaterial()
        painted.baseColor = .init(tint: .gray)
        painted.emissiveColor = .init(color: .white, texture: .init(try texture()))
        #expect(BakedLightmapMaterials.unlitReplacement(for: painted) == nil)

        var textured = PhysicallyBasedMaterial()
        textured.baseColor = .init(tint: .black, texture: .init(try texture()))
        textured.emissiveColor = .init(color: .white, texture: .init(try texture()))
        #expect(BakedLightmapMaterials.unlitReplacement(for: textured) == nil)

        var plainBlack = PhysicallyBasedMaterial()
        plainBlack.baseColor = .init(tint: .black)
        #expect(BakedLightmapMaterials.unlitReplacement(for: plainBlack) == nil)
    }

    @Test func conversionWalksTheWholeHierarchy() throws {
        var baked = PhysicallyBasedMaterial()
        baked.baseColor = .init(tint: .black)
        baked.emissiveColor = .init(color: .white, texture: .init(try texture()))
        let root = Entity()
        let child = ModelEntity(mesh: .generatePlane(width: 1, height: 1), materials: [baked])
        let grandchild = ModelEntity(mesh: .generatePlane(width: 1, height: 1), materials: [baked])
        child.addChild(grandchild)
        root.addChild(child)
        BakedLightmapMaterials.showUnlit(in: root)
        #expect(child.model?.materials.first is UnlitMaterial)
        #expect(grandchild.model?.materials.first is UnlitMaterial)
    }

    @Test func theBundledLakesideCabinLoadsAsUnlitBakedSurfaces() async throws {
        let url = try #require(EnvironmentURLPolicy.bundledResourceURL(relativePath: "LakesideCabin.usdz"))
        let room = try await Entity(contentsOf: url)
        var kinds: [String] = []
        var pending: [Entity] = [room]
        while let entity = pending.popLast() {
            pending.append(contentsOf: entity.children)
            for material in entity.components[ModelComponent.self]?.materials ?? [] {
                kinds.append("\(entity.name):\(type(of: material))")
            }
        }
        print("CABIN_MATERIALS \(kinds)")
        let converted = BakedLightmapMaterials.showUnlit(in: room)
        // Floor, walls, ceiling, hearth, furnishings and the view outside.
        #expect(converted >= 6)
    }

    @Test func theBundledSkylineLoftLoadsAsUnlitBakedSurfacesWithAScreen() async throws {
        let url = try #require(EnvironmentURLPolicy.bundledResourceURL(relativePath: "SkylineLoft.usdz"))
        let room = try await Entity(contentsOf: url)
        var names: [String] = []
        var pending: [Entity] = [room]
        while let entity = pending.popLast() {
            pending.append(contentsOf: entity.children)
            names.append(entity.name)
        }
        #expect(names.contains { $0.hasPrefix("Screen") }, "the video surface is missing: \(names.prefix(20))")
        // Floor, walls, ceiling, furnishings and the city outside.
        #expect(BakedLightmapMaterials.showUnlit(in: room) >= 5)
    }

    /// Loads a bundled room and returns every entity name, the screen, and how many
    /// surfaces were converted to unlit.
    private func loadBundledRoom(_ file: String) async throws -> (names: [String], screen: ModelEntity?, unlit: Int) {
        let url = try #require(EnvironmentURLPolicy.bundledResourceURL(relativePath: file))
        let room = try await Entity(contentsOf: url)
        var names: [String] = []
        var pending: [Entity] = [room]
        while let entity = pending.popLast() {
            pending.append(contentsOf: entity.children)
            names.append(entity.name)
        }
        let screen = CustomEnvironmentEntityTraversal.findScreenEntity(in: room).entity
        return (names, screen, BakedLightmapMaterials.showUnlit(in: room))
    }

    @Test func theBundledGameRoomLoadsAsUnlitBakedSurfacesWithAScreen() async throws {
        let room = try await loadBundledRoom("GameRoom.usdz")
        #expect(room.screen != nil, "the video surface is missing: \(room.names.prefix(20))")
        // Floor, walls, ceiling and furnishings.
        #expect(room.unlit >= 4)
    }

    @Test func theBundledChristmasRoomLoadsUnlitWithAWidePicturePlane() async throws {
        let room = try await loadBundledRoom("ChristmasRoom.usdz")
        let screen = try #require(room.screen)
        let size = try #require(screen.model?.mesh.bounds.extents)
        #expect(size.x >= 3.5)
        #expect(size.y < 0.001)
        #expect(abs(size.z - size.x * 9 / 16) < 0.001)
        #expect(room.unlit >= 4)
    }

    @Test func theBundledVoidIsTheScreenOverADarkFloorInsideABlackSurround() async throws {
        let room = try await loadBundledRoom("Void.usdz")
        #expect(room.screen != nil, "the video surface is missing: \(room.names.prefix(20))")
        #expect(room.names.contains { $0.hasPrefix("Surround") })
        // The floor, the bezel and the black surround.
        #expect(room.unlit >= 3)
    }

    @Test func theBundledSpaceDeckShowsItsSkyUnlitAroundADeckWithAScreen() async throws {
        let room = try await loadBundledRoom("SpaceDeck.usdz")
        #expect(room.screen != nil, "the video surface is missing: \(room.names.prefix(20))")
        #expect(room.names.contains { $0.hasPrefix("Sky") })
        // Floor, structure, furnishings and the painted sky.
        #expect(room.unlit >= 4)
    }

    // MARK: Sightlines (owner: "nothing blocks the screen")

    /// One triangle of a room's geometry, in room space.
    private struct Triangle { let name: String; let a, b, c: SIMD3<Float> }

    /// Every triangle in the room except the screen's own, with each model's full transform.
    private func occluders(in room: Entity, screen: Entity) -> [Triangle] {
        var result: [Triangle] = []
        var pending: [Entity] = [room]
        while let entity = pending.popLast() {
            pending.append(contentsOf: entity.children)
            guard entity !== screen, let mesh = entity.components[ModelComponent.self]?.mesh else { continue }
            let world = entity.transformMatrix(relativeTo: nil)
            for instance in mesh.contents.instances {
                guard let model = mesh.contents.models[instance.model] else { continue }
                let transform = world * instance.transform
                func place(_ p: SIMD3<Float>) -> SIMD3<Float> {
                    let v = transform * SIMD4<Float>(p, 1)
                    return SIMD3(v.x, v.y, v.z)
                }
                for part in model.parts {
                    let points = part.positions.elements.map(place)
                    let indices = part.triangleIndices?.elements ?? []
                    var i = 0
                    while i + 2 < indices.count {
                        result.append(Triangle(name: entity.name, a: points[Int(indices[i])],
                                               b: points[Int(indices[i + 1])], c: points[Int(indices[i + 2])]))
                        i += 3
                    }
                }
            }
        }
        return result
    }

    /// Möller–Trumbore: the distance along `direction` (unit) where the ray meets the triangle.
    private func distance(from origin: SIMD3<Float>, along direction: SIMD3<Float>, to t: Triangle) -> Float? {
        let e1 = t.b - t.a, e2 = t.c - t.a
        let p = simd_cross(direction, e2)
        let det = simd_dot(e1, p)
        guard abs(det) > 1e-9 else { return nil }
        let s = origin - t.a
        let u = simd_dot(s, p) / det
        guard u >= 0, u <= 1 else { return nil }
        let q = simd_cross(s, e1)
        let v = simd_dot(direction, q) / det
        guard v >= 0, u + v <= 1 else { return nil }
        return simd_dot(e2, q) / det
    }

    /// Owner items 6 and feedback 4: from the seat (the origin every bundled room is authored
    /// around, eyes at 1.15 m and 1.3 m), nothing in the room stands between the viewer and any
    /// part of the screen: 25 points across the picture, each sightline tested against every
    /// triangle of every other model. The Lakeside Cabin's screen is also at least 3.5 m wide.
    /// An offline check of the same files (U20/sightlines.py) found no blocked sightline today;
    /// moving the eye behind the cabin's back wall blocks 28 of 50.
    @Test(arguments: ["LakesideCabin.usdz", "SkylineLoft.usdz", "GameRoom.usdz", "ChristmasRoom.usdz",
                      "Void.usdz", "SpaceDeck.usdz", "SkyDome.usdz"])
    func nothingInTheRoomBlocksTheScreenFromTheSeat(_ file: String) async throws {
        let url = try #require(EnvironmentURLPolicy.bundledResourceURL(relativePath: file))
        let room = try await Entity(contentsOf: url)
        let screen = try #require(CustomEnvironmentEntityTraversal.findScreenEntity(in: room).entity, "\(file): no screen")
        let mesh = try #require(screen.components[ModelComponent.self]?.mesh)
        let world = screen.transformMatrix(relativeTo: nil)
        var corners: [SIMD3<Float>] = []
        for instance in mesh.contents.instances {
            guard let model = mesh.contents.models[instance.model] else { continue }
            for part in model.parts {
                corners += part.positions.elements.map { p in
                    let v = world * instance.transform * SIMD4<Float>(p, 1)
                    return SIMD3(v.x, v.y, v.z)
                }
            }
        }
        try #require(!corners.isEmpty)
        let low = corners.reduce(corners[0]) { simd_min($0, $1) }, high = corners.reduce(corners[0]) { simd_max($0, $1) }
        // A flat picture facing the seat: wide, tall, and no depth.
        try #require(high.z - low.z < 0.01 && high.x - low.x > 2 && high.y - low.y > 1, "\(file): screen box \(low) to \(high)")
        if file == "LakesideCabin.usdz" {
            #expect(high.x - low.x >= 3.5, "the cabin's screen is \(high.x - low.x) m wide")
        }
        let others = occluders(in: room, screen: screen)
        try #require(others.count > 10, "\(file): no room geometry was read")
        var blocked: [String] = []
        for eye in [SIMD3<Float>(0, 1.15, 0), SIMD3<Float>(0, 1.3, 0)] {
            for fx: Float in [0.05, 0.25, 0.5, 0.75, 0.95] {
                for fy: Float in [0.05, 0.25, 0.5, 0.75, 0.95] {
                    let target = SIMD3<Float>(low.x + (high.x - low.x) * fx, low.y + (high.y - low.y) * fy, (low.z + high.z) / 2)
                    let length = simd_length(target - eye)
                    let direction = (target - eye) / length
                    let lower = simd_min(eye, target), upper = simd_max(eye, target)
                    for triangle in others {
                        let tLow = simd_min(triangle.a, simd_min(triangle.b, triangle.c))
                        let tHigh = simd_max(triangle.a, simd_max(triangle.b, triangle.c))
                        if any(tHigh .< lower) || any(tLow .> upper) { continue }
                        // Leave the seat itself and the screen's own surface out.
                        if let t = distance(from: eye, along: direction, to: triangle), t > 0.3, t < length - 0.03 {
                            blocked.append("\(triangle.name) at \(t) m toward (\(fx), \(fy)) from eye height \(eye.y)")
                            break
                        }
                    }
                }
            }
        }
        #expect(blocked.isEmpty, "\(file): \(blocked.count) of 50 sightlines blocked: \(blocked.prefix(6))")
    }

    @Test func theBundledSkyDomeIsADuskTerraceWithAScreen() async throws {
        let room = try await loadBundledRoom("SkyDome.usdz")
        #expect(room.screen != nil, "the video surface is missing: \(room.names.prefix(20))")
        #expect(room.names.contains { $0.hasPrefix("Sky") })
        // Floor, parapet, furnishings and the painted sky.
        #expect(room.unlit >= 4)
    }
}
