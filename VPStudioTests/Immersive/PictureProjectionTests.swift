#if os(visionOS)
import Libavutil
import Libavcodec
import Libavformat
import RealityKit
import SwiftUI
import Testing
@testable import VPStudio

@MainActor @Suite("Video as surroundings")
struct PictureProjectionTests {
    @Test func panoramaRimCannotCoverTheMovieAndIgnoresAttachedCaptions() {
        let stage = RoomSwitchStage(), root = Entity(), floor = Entity()
        root.addChild(floor)
        stage.install(RoomBackdrop(root: root, floor: floor))
        let screen = ModelEntity(mesh: .generatePlane(width: 13.2, height: 7.425), materials: [])
        stage.root.addChild(screen)
        screen.position = [0, 2.44, -17.8]
        screen.orientation = simd_quatf(angle: -.pi / 18, axis: [1, 0, 0])
        let caption = ModelEntity(mesh: .generateBox(size: 1), materials: [])
        screen.addChild(caption)
        caption.position.y = -10
        stage.clearPanoramaFloor(for: screen)
        let bottom = screen.convert(position: [0, -7.425 / 2, 0], to: root).y
        #expect(floor.position.y + HDRISkyboxGroundPolicy.ambientRimY < bottom)
        #expect(floor.position.y > bottom - 0.2)
        screen.position.y = 5
        stage.clearPanoramaFloor(for: screen)
        #expect(floor.position.y == HDRISkyboxGroundPolicy.groundY)
        screen.position.y = 0
        stage.clearPanoramaFloor(for: screen)
        stage.clearPanoramaFloor(for: nil)
        #expect(floor.position.y == HDRISkyboxGroundPolicy.groundY)
    }

    @Test func onlyARequestedPresetChangeMayAnimateAndReduceMotionVetoesIt() {
        for reduced in [true, false] {
            #expect(ScreenSizePreset.moveDuration(presetChanged: false, reduceMotion: reduced) == nil)
        }
        #expect(ScreenSizePreset.moveDuration(presetChanged: true, reduceMotion: true) == nil)
        #expect(ScreenSizePreset.moveDuration(presetChanged: true, reduceMotion: false) == 0.4)
    }

    @Test func meridiansPolesSeamAndFisheyeCircle() {
        for mode in [PictureProjection.half, .full, .fisheye] {
            #expect(simd_distance(mode.direction([0.5, 0.5]), [0, 0, -1]) < 0.0001)
            #expect(simd_distance(mode.direction([0.5, 0]), [0, 1, 0]) < 0.0001)
            #expect(simd_distance(mode.direction([0.5, 1]), [0, -1, 0]) < 0.0001)
            let quarter: Float = mode == .full ? 0.25 : 0.5
            #expect(simd_distance(mode.direction([0.5 - quarter, 0.5]), [-1, 0, 0]) < 0.0001)
            #expect(simd_distance(mode.direction([0.5 + quarter, 0.5]), [1, 0, 0]) < 0.0001)
            #expect(mode.textureCoordinate([0.5, 0.5]) == [0.5, 0.5])
        }
        let globe = PictureProjection.full
        #expect(simd_distance(globe.direction([0, 0.5]), globe.direction([1, 0.5])) < 0.0001)
        #expect(globe.textureCoordinate([0, 0.5]).x == 0 && globe.textureCoordinate([1, 0.5]).x == 1)
        #expect(globe.textureCoordinate([0.5, 0]).y == 1)
        let lens = PictureProjection.fisheye
        for v: Float in [0, 0.25, 0.5, 0.75, 1] {
            let rim = lens.textureCoordinate([0, v])
            #expect(abs(simd_distance(rim, [0.5, 0.5]) - 0.5) < 0.0001)
        }
    }

    @Test func selectedStreamSideDataRequiresTheWholeMapping() throws {
        let context = try #require(avformat_alloc_context())
        defer { avformat_free_context(context) }
        let stream = try #require(avformat_new_stream(context, nil))
        #expect(PictureProjection.container(stream) == nil)
        let size = MemoryLayout<AVSphericalMapping>.size
        let parameters = try #require(stream.pointee.codecpar)
        let entry = av_packet_side_data_new(&parameters.pointee.coded_side_data,
            &parameters.pointee.nb_coded_side_data, AV_PKT_DATA_SPHERICAL, size, 0)
        let side = try #require(entry)
        var mapping = AVSphericalMapping()
        mapping.projection = AV_SPHERICAL_EQUIRECTANGULAR
        side.pointee.data.withMemoryRebound(to: AVSphericalMapping.self, capacity: 1) { $0.pointee = mapping }
        #expect(PictureProjection.container(stream) == .full)
        side.pointee.size = size - 1
        #expect(PictureProjection.container(stream) == nil)
    }

    @Test func surroundingsKeepTheEntryYawAndAStableCaptionPlane() throws {
        let scene = RoomProjection()
        scene.center(on: nil)
        var head = simd_float4x4(simd_quatf(angle: -.pi / 2, axis: [0, 1, 0]))
        head.columns.3 = [1, 1.5, 2, 1]
        scene.center(on: head)
        scene.center(on: matrix_identity_float4x4)
        #expect(simd_distance(scene.forward, [1, 0, 0]) < 0.0001)
        #expect(simd_distance(scene.captions.position(relativeTo: nil), [5, 1.5, 2]) < 0.0001)
        for mode in [PictureProjection.half, .full, .fisheye] {
            let bounds = try RoomProjection.mesh(mode).bounds
            #expect(abs(bounds.min.z + RoomProjection.radius) < 0.005)
            let rear: Float = mode == .full ? RoomProjection.radius : 0
            #expect(abs(bounds.max.z - rear) < 0.005)
        }
    }

    @Test func sphericalSideDataIsIndependentOfPackingAndOverridesTheName() {
        var info = AVSphericalMapping()
        info.projection = AV_SPHERICAL_EQUIRECTANGULAR
        #expect(PictureProjection.declared(info) == .full)
        info.projection = AV_SPHERICAL_EQUIRECTANGULAR_TILE
        info.bound_left = 1 << 30
        info.bound_right = 1 << 30
        #expect(PictureProjection.declared(info) == .half)
        info.bound_top = 1 << 28
        #expect(PictureProjection.declared(info) == nil)
        info.projection = AV_SPHERICAL_CUBEMAP
        #expect(PictureProjection.declared(info) == nil)
        let name = "Demo.VR180.SBS.mkv"
        var format = PlayerPictureFormat(name: name, container: .full,
            stereo: .init(packing: .overUnder, rightEyeFirst: true), baseView: false)
        #expect(format.projection == .full && format.eyes == .overUnder)
        #expect(format.packing(name: name)?.rightEyeFirst == true)
        format.projectionChoice = .flat
        format.eyeChoice = .sideBySide
        #expect(format.projection == .flat && format.packing(name: name)?.arrangement == .sideBySide)
        #expect(format.packing(name: name)?.rightEyeFirst == false)
        format.eyeChoice = .mono
        #expect(format.packing(name: name) == nil)
        format.eyeChoice = nil
        #expect(format.eyes == .overUnder)
    }

    @Test func ordinaryNumbersAreFlatAndOnlyFusedTagsAutomaticallySelectADome() {
        func read(_ name: String, container: PictureProjection? = nil) -> PlayerPictureFormat {
            .init(name: name, container: container, stereo: nil, baseView: false)
        }
        for name in ["360 (2011) 1080p", "180 Days S01E01", "Movie 360p", "Movie.360.p.mkv", "Movie.360p.1800kbps.mkv"] {
            let format = read(name)
            #expect(format.projection == .flat && format.suggestion == nil)
        }
        for (name, expected) in [("Demo_180_Fisheye_SBS.mp4", PictureProjection.fisheye),
                                 ("Movie VR 180", .half), ("Demo.360.TB.mkv", .full)] {
            var format = read(name)
            #expect(format.projection == .flat && format.suggestion == expected)
            format.projectionChoice = format.suggestion
            #expect(format.projection == expected)
            format.projectionChoice = .flat
            #expect(format.projection == .flat)
            let declared = read(name, container: .full)
            #expect(declared.projection == .full && declared.suggestion == nil)
        }
        #expect(read("Demo.VR180.SBS").projection == .half)
        #expect(read("Demo.360OU").projection == .full)
    }

    @Test func swappedHemisphereKeepsFullDecodedEyesDespiteAHalfWidthFilename() throws {
        let name = "Concert.VR180.HSBS.mkv"
        let format = PlayerPictureFormat(name: name, container: .half,
            stereo: .init(packing: .sideBySide, rightEyeFirst: true, fullResolutionPerEye: true), baseView: false)
        let title = PlayerTitleStereo.Title(media: "concert", episode: nil)
        var order = PlayerTitleStereo()
        let original = try #require(format.packing(name: name, frame: CGSize(width: 2048, height: 1024)))
        try #require(original.rightEyeFirst)
        order.setSwapped(true, for: title)
        let result = try #require(order.ordered(original, for: title))
        #expect(!result.rightEyeFirst && result.arrangement == .sideBySide)
        #expect(result.eyeDisplaySize(width: 2048, height: 1024) == CGSize(width: 1024, height: 1024))
    }

    @Test func correctingAPanoramaLayoutDoesNotCarryTheWrongAxisInversion() throws {
        let name = "Festival.VR360.mkv"
        var format = PlayerPictureFormat(name: name, container: .full,
            stereo: .init(packing: .overUnder, rightEyeFirst: true), baseView: false)
        let title = PlayerTitleStereo.Title(media: "festival", episode: "one")
        var order = PlayerTitleStereo()
        order.setSwapped(true, for: title)
        func selected() -> StereoFramePacking? { order.ordered(format.packing(name: name), for: title) }
        let vertical = try #require(selected())
        #expect(vertical.arrangement == .overUnder && !vertical.rightEyeFirst)
        format.eyeChoice = .sideBySide
        let horizontal = try #require(selected())
        #expect(horizontal.arrangement == .sideBySide && horizontal.rightEyeFirst)
        format.eyeChoice = .mono
        #expect(selected() == nil)
        format.eyeChoice = nil
        #expect(selected() == vertical && format.projection == .full)
    }

    @Test func reopeningViewingPreservesOverridesButAnotherPlayerDetectsItsOwnLayout() throws {
        let domain = "projection-owner-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let picture = PlayerPicturePresentation(defaults: defaults)
        let first = VPPlaybackSession(muted: true), second = VPPlaybackSession(muted: true)
        defer { first.shutdown(); second.shutdown() }
        picture.adopt(first, name: "Beach.mkv")
        picture.format?.projectionChoice = .fisheye
        picture.format?.eyeChoice = .overUnder
        picture.adopt(first, name: "Beach.mkv")
        #expect(picture.format?.projection == .fisheye && picture.format?.eyes == .overUnder)
        picture.adopt(second, name: "Hill.VR360.SBS.mkv")
        let next = try #require(picture.format)
        #expect(picture.formatOwner === second)
        #expect(next.projection == .full && next.eyes == .sideBySide)
        #expect(next.projectionChoice == nil && next.eyeChoice == nil)
    }

    @Test func aPackedHemisphereHasASquareWindowPreviewPerEye() throws {
        let name = "Grid.VR180.SBS.mkv"
        var format = PlayerPictureFormat(name: name, container: .half, stereo: nil, baseView: false)
        let full = try #require(format.packing(name: name, frame: .init(width: 1920, height: 960)))
        #expect(full.eyeDisplaySize(width: 1920, height: 960) == .init(width: 960, height: 960))
        let squeezed = try #require(format.packing(name: name, frame: .init(width: 960, height: 960)))
        #expect(squeezed.eyeDisplaySize(width: 960, height: 960) == .init(width: 960, height: 960))
        format.eyeChoice = .overUnder
        let vertical = try #require(format.packing(name: name, frame: .init(width: 960, height: 1920)))
        #expect(vertical.eyeDisplaySize(width: 960, height: 1920) == .init(width: 960, height: 960))
    }

    @Test func eachProjectionUsesTheTaggedEyeExactlyOnceAndTwoDimensionalBasesNeverSplit() {
        for mode in [PictureProjection.half, .full, .fisheye] {
            for name in ["Demo.VR180.SBS.mkv", "Demo.VR360.TB.mkv", "Demo.360.mkv"] {
                var format = PlayerPictureFormat(name: name, container: mode, stereo: nil, baseView: false)
                let center = mode.textureCoordinate([0.5, 0.5])
                let packing = format.packing(name: name)
                if name.contains("SBS") { #expect(packing?.arrangement == .sideBySide) }
                else if name.contains("TB") { #expect(packing?.arrangement == .overUnder) }
                else { #expect(packing == nil) }
                #expect(center == [0.5, 0.5])
                format = PlayerPictureFormat(name: name, container: mode, stereo: .init(packing: .sideBySide), baseView: true)
                for eye in PlayerPictureFormat.Eyes.allCases {
                    format.eyeChoice = eye
                    #expect(format.eyes == .mono && format.packing(name: name) == nil)
                }
            }
        }
        #expect(MemoryLayout<PlayerFormatChoice.Body>.stride <= 8_192)
    }
}
#endif
