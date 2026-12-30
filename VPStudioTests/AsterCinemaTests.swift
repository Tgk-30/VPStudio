#if os(visionOS)
import CoreGraphics
import Foundation
import RealityKit
import Testing
import simd
@testable import VPStudio

@Suite("Aster Cinema · fixed wall and content-sized picture")
@MainActor
struct AsterCinemaTests {
    @Test func theFadeCrossesTheRoomWithoutSeparateTimersOrAJumpOnReversal() {
        let down = AsterLighting(darkness: 0.8, ambient: 0.1, mode: .automatic, requested: true,
                                 ended: false, failed: false, reduceMotion: false)
        let up = AsterLighting(darkness: 0.8, ambient: 0.1, mode: .automatic, requested: false,
                               ended: false, failed: false, reduceMotion: false)
        let circuits: [AsterLighting.Circuit] = [.front, .middle, .back]
        var previous = [Float](repeating: 0, count: circuits.count)
        for frame in 0...80 {
            let dim = down.level(from: 0, elapsed: Double(frame) / 80 * down.duration)
            let reversed = up.level(from: dim, elapsed: 0)
            let values = circuits.map { $0.progress(dim, seat: nil) }
            #expect(values == circuits.map { $0.progress(reversed, seat: nil) })
            #expect(zip(previous, values).allSatisfy { $0 <= $1 })
            if frame == 0 || frame == 80 {
                #expect(values.allSatisfy { $0 == dim })
            } else {
                #expect(values[0] > values[1] && values[1] > values[2])
                let wall = AsterLighting.Zone.screenWall.dimmedFraction(dim)
                let aisle = AsterLighting.Zone.aisles.dimmedFraction(dim)
                #expect(AsterLighting.Zone.ceiling.dimmedFraction(values[0]) < wall)
                #expect(AsterLighting.Zone.recliners.dimmedFraction(values[2]) > aisle)
                for zone in [AsterLighting.Zone.walls, .ceiling] {
                    let levels = values.map { down.tint(zone, at: $0).x }
                    #expect(levels[0] < levels[1] && levels[1] < levels[2])
                }
            }
            previous = values
        }
    }

    @Test func seatsAndCarpetKeepTheLightOfTheirTierWhenTheEmptyModuleMoves() {
        for preset in CinemaPreset.selectablePresets {
            let seat = AsterSeat(preset)
            for dim: Float in [0, 0.12, 0.55, 0.93, 1] {
                let modules = (0..<AsterSeat.rowCount).sorted {
                    seat.position(ofModule: $0).z < seat.position(ofModule: $1).z
                }
                let levels = modules.map { AsterLighting.Circuit.module($0).progress(dim, seat: seat) }
                let reference = modules.indices.map { AsterLighting.Circuit.module($0).progress(dim, seat: nil) }
                #expect(levels == reference)
                #expect(levels == levels.sorted(by: >))
                #expect(levels.first == AsterLighting.Circuit.front.progress(dim, seat: nil))
                #expect(levels.last == AsterLighting.Circuit.back.progress(dim, seat: nil))
                if dim > 0 && dim < 1 { #expect(Set(levels).count == modules.count) }
            }
        }
    }

    @Test func houseLightsFollowIntentAndReverseWithoutAFlash() {
        func cue(_ requested: Bool, ended: Bool = false, failed: Bool = false,
                 enabled: Bool = true, reduceMotion: Bool = false) -> AsterLighting {
            AsterLighting(darkness: 0.8, ambient: 0.1, mode: enabled ? .automatic : .raised, requested: requested,
                          ended: ended, failed: failed, reduceMotion: reduceMotion)
        }
        let lower = cue(true)
        let raise = cue(false)
        #expect(lower.lowered)
        #expect(!raise.lowered && !cue(true, ended: true).lowered && !cue(true, failed: true).lowered)
        #expect(!cue(true, enabled: false).lowered)
        #expect(cue(true, reduceMotion: true).level(from: 0, elapsed: 0) == 1)
        #expect(cue(false, reduceMotion: true).level(from: 1, elapsed: 0) == 0)
        let half = lower.level(from: 0, elapsed: lower.duration / 2)
        #expect(half == 0.5)
        #expect(raise.level(from: half, elapsed: 0) == half)
        let interrupted = raise.level(from: half, elapsed: raise.duration / 2)
        #expect(interrupted == 0.25)
        #expect(lower.level(from: interrupted, elapsed: 0) == interrupted)
        #expect(lower.level(from: interrupted, elapsed: 20) == 1)
        #expect(raise.level(from: 1, elapsed: raise.duration) == 0)
    }

    @Test func aislesRemainVisibleWhileThePictureWallIsDarkest() {
        let cue = AsterLighting(darkness: 0.8, ambient: 0.1, mode: .automatic, requested: true,
                                ended: false, failed: false, reduceMotion: false)
        for zone in AsterLighting.Zone.allCases {
            var last = cue.tint(zone, at: 0)
            for frame in 1...60 {
                let dim = cue.level(from: 0, elapsed: Double(frame) / 60 * cue.duration)
                let color = cue.tint(zone, at: dim)
                for channel in 0...2 {
                    #expect(color[channel] > 0 && color[channel] <= last[channel])
                }
                last = color
            }
        }
        #expect(cue.tint(.aisles, at: 1).z > cue.tint(.recliners, at: 1).z)
        #expect(cue.tint(.recliners, at: 1).z > cue.tint(.screenWall, at: 1).z)
    }

    @Test func guideLightsRetainTheirWarmColorThroughAReversal() {
        for amount in [0.1, 0.55, 1] {
            let down = AsterLighting(darkness: 0.8, ambient: 0.1, mode: .automatic, requested: true,
                                     ended: false, failed: false, reduceMotion: false, dimAmount: amount)
            let up = AsterLighting(darkness: 0.8, ambient: 0.1, mode: .automatic, requested: false,
                                   ended: false, failed: false, reduceMotion: false, dimAmount: amount)
            let start = down.tint(.aisles, at: 0)
            for frame in 1...50 {
                let dim = down.level(from: 0, elapsed: down.duration * Double(frame) / 50)
                let guide = down.tint(.aisles, at: dim)
                let carpet = down.tint(.recliners, at: dim)
                #expect(guide.x > carpet.x && guide.y > carpet.y)
                #expect(abs(guide.x / guide.z - start.x / start.z) < 0.00001)
                #expect(up.tint(.aisles, at: up.level(from: dim, elapsed: 0)) == guide)
                #expect(up.tint(.aisles, at: up.level(from: dim, elapsed: up.duration)) == start)
            }
        }
    }

    @Test func presentationChangesNeverCropStretchOrSelectAPreset() {
        var last = AsterSeat.pictureSize(video: .zero)
        for ratio in [1.43, 1.9, 2.39, 4.0 / 3, 16.0 / 9, 1, 9.0 / 16, 2.76, 1.3327, 2.3919] {
            let size = AsterSeat.pictureSize(video: CGSize(width: 1080 * ratio, height: 1080), previous: last)
            #expect(size.width <= 10.6 && size.height <= 7.2)
            #expect(size.width == 10.6 || size.height == 7.2)
            #expect(abs(size.width / size.height - ratio) < 0.000001)
            #expect(size != last)
            for missing in [CGSize.zero, CGSize(width: -1, height: 1),
                            CGSize(width: CGFloat.nan, height: 9), CGSize(width: 1, height: CGFloat.infinity)] {
                #expect(AsterSeat.pictureSize(video: missing, previous: size) == size)
            }
            last = size
        }
    }

    @Test func everyTierHasExactlyOneGapAtTheEyeAndNoHeadrestInThePicture() {
        #expect(AsterSeat(.custom) == AsterSeat(.default))
        for preset in CinemaPreset.selectablePresets {
            let seat = AsterSeat(preset)
            let rows = (0..<5).map { seat.position(ofModule: $0) - seat.eye }
            #expect(simd_length(rows[2] - [0, -1.36, 0]) < 0.0001)
            #expect(Set(rows.map { $0.z }).count == 5)
            for row in rows where row.z < 0 {
                // Conservative top and far edge of the exported headrest.
                let bottom = AsterSeat.screenCenter.y - seat.eye.y - Float(AsterSeat.maximumHeight) / 2
                let sightLine = bottom * (0.56 - row.z) / (seat.distance - 0.012)
                #expect(sightLine > row.y + 1.23)
            }
        }
    }

    @Test func wallIsStationaryInRoomSpaceForEverySeat() throws {
        let domain = "AsterSeatFixture.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let settings = CinemaSettings(loadPersisted: false, defaults: defaults)
        for preset in CinemaPreset.selectablePresets {
            settings.applySeating(preset)
            let seat = AsterSeat(settings.activeSeatingPreset)
            #expect(seat.preset == preset)
            for yaw in [Float(0), 0.4, .pi / 2, -.pi / 2, .pi] {
                var pose = simd_float4x4(simd_quatf(angle: yaw, axis: [0, 1, 0]))
                pose.columns.3 = [2, 1.7, -9, 1]
                let placement = CinemaImmersivePlacementPolicy.screenPosition(settings: settings, headTransform: pose)
                let screen = Entity()
                screen.look(at: placement.lookAt, from: placement.position, relativeTo: nil, forward: .positiveZ)
                let room = CinemaImmersivePlacementPolicy.roomLayout(headTransform: pose, screenPosition: screen.position,
                    screenOrientation: screen.orientation, screenSize: .init(width: 10.6, height: 7.2), seatOffset: .zero)
                let local = room.orientation.inverse.act(screen.position - room.eye) + seat.eye
                #expect(simd_length(local - AsterSeat.screenCenter) < 0.0001)
                #expect(simd_length(screen.orientation.act([0, 1, 0]) - [0, 1, 0]) < 0.0001)
            }
        }
    }

    @Test func aFormatChangePreservesDockPoseAndDoesNotRepublishOnStableFrames() {
        let anchor = Entity()
        let dock = ImmersiveVideoDock.make()
        anchor.addChild(dock)
        let screen = Entity()
        screen.position = AsterSeat.screenCenter - AsterSeat(.default).eye
        for ratio in [2.76, 1.9, 9.0 / 16, 1.0, 2.39] {
            let size = AsterSeat.pictureSize(video: CGSize(width: ratio, height: 1))
            ImmersiveVideoDock.update(dock, screen: screen, width: Float(size.width),
                                      height: Float(size.height), placementAnchor: anchor)
            #expect(anchor.position == screen.position)
            let bounds = dock.components[DockingRegionComponent.self]?.width ?? 0
            #expect(bounds >= Float(size.width) && bounds + 0.001 >= Float(size.height) * 2.4)
            #expect(!ImmersiveVideoDock.update(dock, screen: screen, width: Float(size.width),
                                             height: Float(size.height), placementAnchor: anchor))
        }
    }

    @Test func loadingShellRetiresItsFloorWithoutHidingTheMovieOrBlackoutSphere() throws {
        let scene = CinemaSceneEntities()
        let shell = (0..<5).map { _ in ModelEntity() }
        scene.floorEntity = shell[0]
        scene.ceilingEntity = shell[1]
        scene.leftWallEntity = shell[2]
        scene.rightWallEntity = shell[3]
        scene.rearWallEntity = shell[4]
        let sphere = ModelEntity()
        let screen = ModelEntity()
        let controls = Entity()
        scene.screenEntity = screen
        scene.backdropEntity = sphere
        scene.controlsAnchor = controls
        let picture = AsterSeat.opening
        scene.applyPresentation(.appPicture, screenSize: picture)
        #expect(shell.allSatisfy { $0.isEnabled })
        scene.hideLoadingShell()
        #expect(screen.isEnabled && controls.isEnabled && sphere.isEnabled)
        for state in [CinemaPresentation.preview, .systemPicture, .appPicture] {
            scene.applyPresentation(state, screenSize: picture)
            #expect(shell.allSatisfy { !$0.isEnabled })
            #expect(sphere.isEnabled)
        }
    }

    @Test func theFaderOnlyMultipliesTheFloorLightmapNotTheSystemReflection() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
        let graph = try String(contentsOf: root.appendingPathComponent(
            "Packages/RealityKitContent/Sources/RealityKitContent/RealityKitContent.rkassets/CinemaReflection.usda"),
                               encoding: .utf8)
        let shader = graph.components(separatedBy: "def Shader ")
        func node(_ name: String) throws -> String {
            try #require(shader.first { $0.hasPrefix("\"\(name)\"") })
        }
        let house = try node("House")
        #expect(house.contains("ND_multiply_color3") && house.contains("/Baked.outputs:out>"))
        #expect(house.contains("/Material.inputs:HouseTint>"))
        #expect(graph.components(separatedBy: "/Material.inputs:HouseTint>").count == 2)
        let lit = try node("Lit")
        #expect(lit.contains("ND_add_color3") && lit.contains("/House.outputs:out>"))
        #expect(lit.contains("/ReflectionBlend.outputs:out>"))
        let surface = try node("Surface")
        #expect(surface.contains("/Lit.outputs:out>"))
        let specular = try node("ReflectionSpecular")
        #expect(specular.contains("ND_realitykit_light_spill_specular"))
    }

    @Test func changingReflectionsDoesNotRepositionTheDockedMovie() throws {
        let scene = CinemaSceneEntities()
        let anchor = Entity()
        let dock = ImmersiveVideoDock.make()
        anchor.addChild(dock)
        let screen = ModelEntity()
        screen.position = AsterSeat.screenCenter - AsterSeat(.backRow).eye
        scene.screenEntity = screen
        scene.videoDock = dock
        let picture = AsterSeat.pictureSize(video: CGSize(width: 1920, height: 1080))
        scene.applyPresentation(.systemPicture, screenSize: picture)
        let width = try #require(dock.components[DockingRegionComponent.self]?.width)
        // AVKit owns the published transform while docked.
        dock.position.y += 0.025
        let pose = dock.position(relativeTo: nil)
        for enabled in [false, true, true, false] {
            scene.applyPresentation(.systemPicture, screenSize: picture, reflections: enabled)
            #expect(dock.isEnabled && !screen.isEnabled)
            #expect(dock.position(relativeTo: nil) == pose)
            #expect(dock.components[DockingRegionComponent.self]?.width == width)
        }
        scene.applyPresentation(.preview, screenSize: picture)
        #expect(!dock.isEnabled && !screen.isEnabled)
    }

    @Test func deckIsClearOfThePictureAndOfTheSeatInFront() throws {
        let eye = SIMD3<Float>(1, 1.63, -3)
        let orientation = simd_quatf(angle: 0.76, axis: [0, 1, 0])
        let forward = orientation.act([0, 0, -1])
        for preset in CinemaPreset.selectablePresets {
            let seat = AsterSeat(preset)
            let center = orientation.act(AsterSeat.screenCenter - seat.eye) + eye
            for ratio in [1.43, 2.39, 0.5625, 1.7778] {
                let size = AsterSeat.pictureSize(video: .init(width: ratio, height: 1))
                for halfHeight in [Float(0.035), 0.16, 0.26] {
                    let bounds = BoundingBox(min: [-0.26, -halfHeight, 0], max: [0.26, halfHeight, 0])
                    let deck = try #require(CinemaImmersivePlacementPolicy.nativeRoomControlsPlacement(
                        eye: eye, screen: center, orientation: orientation, screenSize: size, bounds: bounds))
                    let safe = CinemaImmersivePlacementPolicy.unobstructedControls(
                        deck, seat: seat, eye: eye, forward: forward)
                    let position = orientation.inverse.act(safe.position - eye)
                    let depth = -position.z
                    #expect(depth > 0)
                    #expect(seat.row == 0 || depth < 1)
                    let projection = seat.distance / depth
                    let top = (position.y + halfHeight * safe.scale) * projection
                    let left = (position.x - 0.26 * safe.scale) * projection
                    #expect(top < center.y - eye.y - Float(size.height) / 2 || left > Float(size.width) / 2)
                    #expect(abs(deck.scale / simd_dot(deck.position - eye, forward) - safe.scale / depth) < 0.0001)
                }
            }
        }
    }

    @Test func onlyMediaOwnsTheSizeAndOnlyTheTheaterOwnsThePose() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
        let view = try String(contentsOf: root.appendingPathComponent(
            "VPStudio/Views/Immersive/Cinema/CinemaImmersiveContent.swift"), encoding: .utf8)
        // That the picture's size never places or turns the screen, the one-eye size of a frame-packed
        // picture, and what each presentation shows are behavioural in CinemaRoomSceneTests
        // (thePictureSizesTheScreenButNeverPlacesIt, thePresentationDecidesWhatTheRoomShows). How the
        // view derives the size (none in a preview, the last known one while the picture has no size)
        // and what it passes to the presentation step stay pinned, at today's text: the size now comes
        // from the picture surface and the presentation from updateNativeVideoPresentation.
        #expect(view.contains("if !isPreview, aspect == nil, let previous = scene.pictureSurface { return previous }"))
        #expect(view.contains("aspect: isPreview ? nil : aspect, picture: engine.picturePresentation,"))
        let wiring = view.filter { !$0.isWhitespace }
        #expect(wiring.contains("scene.updateNativeVideoPresentation(appState.cinemaPresentation,screenSize:validatedScreenSize,reflections:settings.movieReflections&&!dimFlashingLights,"))
        #expect(view.contains("if isPreview { return settings.previewLighting(reduceMotion: accessibilityReduceMotion) }"))
        #expect(view.contains("guard appState.cinemaPresentation == .appPicture else { return makeFallbackScreenMaterial() }"))
        #expect(view.contains("scene.auditorium?.place(seat)"))
        #expect(view.contains("scene.roomEntity === room"))
        #expect(view.contains("requested: engine.isPlaybackRequested"))
        #expect(view.contains("scene.auditorium?.illuminate(lights)"))
        #expect(view.contains("auditorium?.stopFade()"))
        let controls = try String(contentsOf: root.appendingPathComponent(
            "VPStudio/Views/Immersive/ImmersivePlayerControlsView.swift"), encoding: .utf8)
        #expect(!controls.contains("Moves the screen"))
        #expect(controls.contains("presentation.kind == .cinemaSeats ? engine.videoSize : .zero"))
        #expect(controls.contains("CinemaRoomSeatGrid(rows: presentation.rows"))
        #expect(view.contains("last.target == placement.lookAt, last.size == scene.lastScreenSize"))
        let player = try String(contentsOf: root.appendingPathComponent(
            "VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let seatSize = #".environment(\.cinemaSeatPreview, .init(videoSize: engine.videoSize))"#
        #expect(player.components(separatedBy: seatSize).count == 3)
        // A frame-packed 3D picture reports one eye's size (stereoShaped).
        #expect(player.contains("if let size = picture?.size(for: owner).map({ stereoShaped($0) ?? $0 }), engine.videoSize != size"))
        #expect(player.contains("observePlaybackPicture(displaySize, owner: player)"))
        #expect(player.contains("observePlaybackPicture(size, owner: item)"))
        for override in ["settings.screen", "settings.seatOffset", "settings.videoAspectRatio", "settings.viewingDepth",
                         "DragGesture(", "MagnifyGesture(", "RotateGesture(", "ManipulationComponent("] {
            #expect(!view.contains(override))
        }
    }
}
#endif
