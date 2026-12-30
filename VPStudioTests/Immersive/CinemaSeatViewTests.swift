#if os(visionOS)
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

@Suite("Cinema · Compare views before moving")
@MainActor
struct CinemaSeatViewTests {
    private func artwork() throws -> Bundle {
        guard let path = ProcessInfo.processInfo.environment["VPSTUDIO_CINEMA_PREVIEW_BUNDLE"] else { return .main }
        return try #require(Bundle(path: path))
    }

    @Test func stillsAreDistinctAndTheOpeningMatchesEachCamera() throws {
        let preview = CinemaSeatPreview(bundle: try artwork())
        #expect(!preview.hasMovie)
        // Top left and bottom right, normalized by Blender's actual sensor.
        let references: [[CGFloat]] = [[0.2406242, 0.1431669, 0.9065377, 0.8568330],
                                        [0.2740846, 0.2016349, 0.7984434, 0.7983654],
                                        [0.3029035, 0.2469797, 0.7348368, 0.7530208],
                                        [0.3465716, 0.3095201, 0.6644577, 0.6904800]]
        var files = Set<Data>()
        var previous: CGFloat = 1
        for (index, preset) in CinemaPreset.selectablePresets.enumerated() {
            let seat = AsterSeat(preset)
            let file = try #require(preview.bundle.url(forResource: "AsterSeat\(seat.row)", withExtension: "jpg"))
            files.insert(try Data(contentsOf: file))
            let image = try #require(preview.image(for: seat)?.cgImage)
            #expect(image.width == 640 && image.height == 360)
            let points = preview.corners(from: seat)
            let actual = [points[0].x, points[0].y, points[2].x, points[2].y]
            for (expected, value) in zip(references[index], actual) { #expect(abs(expected - value) < 0.00001) }
            let width = points[2].x - points[3].x
            #expect(width < previous)
            previous = width
        }
        #expect(files.count == 4)
    }

    @Test func outlineFollowsPictureInsteadOfTheArtworkRatio() {
        let wide = CinemaSeatPreview(videoSize: CGSize(width: 2390, height: 1000))
        let tall = CinemaSeatPreview(videoSize: CGSize(width: 720, height: 1280))
        #expect(wide.hasMovie && tall.hasMovie)
        #expect(wide.picture.width == AsterSeat.maximumWidth)
        #expect(tall.picture.height == AsterSeat.maximumHeight)
        for preset in CinemaPreset.selectablePresets {
            let seat = AsterSeat(preset)
            let opening = CinemaSeatPreview().corners(from: seat)
            let landscape = wide.corners(from: seat)
            let portrait = tall.corners(from: seat)
            #expect(landscape[0].y > opening[0].y && landscape[2].y < opening[2].y)
            #expect(portrait[0].y == opening[0].y && portrait[2].y == opening[2].y)
            #expect(portrait[0].x > opening[0].x && portrait[2].x < opening[2].x)
            #expect(wide.angleDescription(from: seat) != tall.angleDescription(from: seat))
            for invalid in [CGFloat.zero, -1, .infinity, .nan] {
                let preview = CinemaSeatPreview(videoSize: CGSize(width: invalid, height: 1080))
                #expect(!preview.hasMovie)
                #expect(preview.corners(from: seat) == opening)
            }
        }
    }

    @Test func seatAndWallUseTheSameValidDimensionsAndIgnoreStaleSettings() {
        let open = CinemaSeatPreview()
        #expect(open.picture == AsterSeat.opening && !open.hasMovie)
        for ratio in [0.5625, 1, 1.43, 4.0 / 3, 16.0 / 9, 1.9, 2.39, 3.55] {
            let video = CGSize(width: ratio, height: 1)
            let preview = CinemaSeatPreview(videoSize: video)
            #expect(preview.hasMovie)
            #expect(preview.picture == AsterSeat.pictureSize(video: video))
            #expect(AsterSeat.pictureSize(video: .zero, previous: preview.picture) == preview.picture)
        }
        for preset in CinemaPreset.selectablePresets {
            #expect(AsterSeat(preset).detail.hasSuffix("\u{202F}m"))
        }
    }

    @Test func compareAllCornersToTheAuthoringCamera() throws {
        struct Sample: Decodable {
            let row: Int
            let ratio: CGFloat
            let corners: [[CGFloat]]
        }
        guard let path = ProcessInfo.processInfo.environment["VPSTUDIO_CINEMA_CAMERA_REFERENCE"] else { return }
        let samples = try JSONDecoder().decode([Sample].self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        #expect(samples.count == 36)
        for preset in CinemaPreset.selectablePresets {
            let seat = AsterSeat(preset)
            let frames = samples.filter { $0.row == seat.row }
            #expect(Set(frames.map(\.ratio)).count == 9)
            for frame in frames {
                let preview = CinemaSeatPreview(videoSize: CGSize(width: frame.ratio, height: 1))
                let points = preview.corners(from: seat)
                try #require(points.count == 4 && frame.corners.count == 4)
                for (p, reference) in zip(points, frame.corners) {
                    #expect(abs(p.x - reference[0]) * 640 < 0.01)
                    #expect(abs(p.y - reference[1]) * 360 < 0.01)
                }
            }
        }
    }

    @Test func compareWithoutMovingThenChooseWithTheCurrentMenuOnly() throws {
        let domain = "SeatView.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let settings = CinemaSettings(videoAspectRatio: 1.43, loadPersisted: false, defaults: defaults)
        let picker = ImmersiveTrackPicker()
        var visits = [ImmersiveTrackPicker.Presentation]()
        for _ in 0..<2 {
            picker.showCinemaSeats(settings: settings, ownsInventory: { true })
            let menu = try #require(picker.presentation)
            #expect(menu.rows.compactMap(\.cinemaSeat) == CinemaPreset.selectablePresets)
            #expect(menu.rows.filter(\.isSelected).compactMap(\.cinemaSeat) == [.default])
            visits.append(menu)
        }
        #expect(!picker.select(visits[0].rows[0].id, in: visits[1].id))
        #expect(defaults.persistentDomain(forName: domain) == nil)
        #expect(picker.select(visits[1].rows[0].id, in: visits[1].id))
        #expect(CinemaSettings(defaults: defaults).activeSeatingPreset == .imax)
        #expect(settings.videoAspectRatio == 1.43)
    }

    @Test func realSeatChoicesAtBothRoomWidthsAndTextSizes() throws {
        guard let path = ProcessInfo.processInfo.environment["VPSTUDIO_CINEMA_SEATING_OUTPUT"] else { return }
        let domain = "RoomSeatRender.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let settings = CinemaSettings(loadPersisted: false, defaults: defaults)
        let picker = ImmersiveTrackPicker()
        picker.showCinemaSeats(settings: settings, ownsInventory: { true })
        let menu = try #require(picker.presentation)
        let bundle = try artwork()
        for width in [520, 760] {
            for size in [DynamicTypeSize.large, .accessibility5] {
                for (label, ratio) in [("scope", 2.39), ("tall", 0.5625)] {
                    let preview = CinemaSeatPreview(videoSize: CGSize(width: ratio, height: 1), bundle: bundle)
                    let view = CinemaRoomSeatGrid(rows: menu.rows, wide: width == 760, onSelect: { _ in
                        Issue.record("Rendering cannot change seats")
                    })
                    .padding(.horizontal, 28).padding(.vertical, 16)
                    .frame(width: CGFloat(width)).background(VPColor.abyss)
                    .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, size)
                    .environment(\.cinemaSeatPreview, preview)
                    let renderer = ImageRenderer(content: view)
                    renderer.scale = 2
                    let image = try #require(renderer.cgImage)
                    #expect(image.width == 2 * width)
                    let data = try #require(UIImage(cgImage: image).pngData())
                    let suffix = size.isAccessibilitySize ? "largest" : "regular"
                    let url = URL(fileURLWithPath: path).appending(path: "\(label)-\(width)-\(suffix).png")
                    try data.write(to: url)
                }
            }
        }
        #expect(defaults.persistentDomain(forName: domain) == nil)
    }

    @Test func settingsSummaryShowsEachSavedSeatWithTheSameRoomStatus() throws {
        guard let path = ProcessInfo.processInfo.environment["VPSTUDIO_CINEMA_SEATING_OUTPUT"] else { return }
        let domain = "SeatSummary.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let settings = CinemaSettings(loadPersisted: false, defaults: defaults)
        let bundle = try artwork()
        for preset in CinemaPreset.selectablePresets {
            settings.applySeating(preset)
            let reopened = CinemaSettings(defaults: defaults)
            #expect(reopened.activeSeatingPreset == preset)
            let row = CinemaSetupRow(settings: reopened, status: .active, artworkBundle: bundle)
                .padding(16).frame(width: 760).background(VPColor.abyss)
                .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, .large)
            let renderer = ImageRenderer(content: row)
            renderer.scale = 2
            let image = try #require(renderer.cgImage)
            let data = try #require(UIImage(cgImage: image).pngData())
            let url = URL(fileURLWithPath: path).appending(path: "summary-\(AsterSeat(preset).row).png")
            try data.write(to: url)
        }
    }
}
#endif
