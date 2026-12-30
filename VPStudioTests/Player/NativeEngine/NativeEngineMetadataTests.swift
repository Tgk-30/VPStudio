import CoreGraphics
import Testing
@testable import VPStudio

@Suite("Native container metadata and picture subtitles", .serialized)
@MainActor
struct NativeEngineMetadataTests {
    @Test(arguments: ["NativeSeek.mono.SBS.mkv", "NativeSeek.unknown.SBS.mkv", "NativeSeekPacked.mkv"])
    func anExplicitLayoutOutranksTheFileName(_ title: String) async throws {
        let url = try NativeEngineFixtures.url(title)
        let opened = try await VPSessionFixture.openPaused(.init(stream: .nativeLocal(url)))
        defer { opened.close() }
        let hint = SpatialVideoTitleDetector.stereoMode(fromTitle: title)
        let declaration = opened.session.containerStereo
        let mode = declaration?.mode ?? hint
        let packing = StereoFramePacking(mode: mode, title: title)
        switch title {
        case "NativeSeek.mono.SBS.mkv":
            #expect(hint == .sideBySide && declaration?.packing == .mono)
            #expect(mode == .mono && packing == nil)
        case "NativeSeek.unknown.SBS.mkv":
            #expect(declaration == nil && packing?.arrangement == .sideBySide)
        default:
            #expect(hint == .mono && declaration?.packing == .sideBySide)
            #expect(packing?.arrangement == .sideBySide)
        }
    }

    @Test func aPictureSetStaysTogetherAcrossClearsAndSeekPreroll() throws {
        let source = NativeEngineSubtitleTrack(index: 1, codec: "hdmv_pgs_subtitle", language: nil,
                                               title: nil, isBitmap: true, isDefault: true, isForced: false)
        let track = NativeSubtitleTrack(source)
        let model = VPSubtitleModel()
        model.setTracks([track])
        model.select(track)
        let context = try #require(CGContext(data: nil, width: 4, height: 2, bitsPerComponent: 8,
                                            bytesPerRow: 16, space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try #require(context.makeImage())
        func add(_ time: Double, _ y: CGFloat) {
            source.add(.init(start: time, end: .infinity, text: nil, image: image,
                             frame: CGRect(x: 3, y: y, width: 4, height: 2), canvas: CGSize(width: 40, height: 20)))
        }
        func regions(at time: Double) -> [CGFloat] {
            model.update(at: time)
            return model.parts.map { $0.origin.y }.sorted()
        }

        add(10, 1); add(10, 16)
        #expect(regions(at: 11) == [1, 16])
        source.clear(at: 12)
        #expect(regions(at: 12).isEmpty)
        add(10, 16); add(10, 1)
        #expect(source.count == 2)
        #expect(regions(at: 11) == [1, 16])
        #expect(regions(at: 13).isEmpty)

        add(20, 2); add(20, 15)
        add(22, 9)
        #expect(regions(at: 21) == [2, 15])
        #expect(regions(at: 22) == [9])
        add(20, 2); add(20, 15)
        #expect(regions(at: 23) == [9])
    }
}
