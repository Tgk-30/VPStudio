#if os(visionOS)
import RealityKit
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

@Suite("Cinema · caption sightlines")
@MainActor
struct AsterCaptionLayoutTests {
    private typealias Placement = CinemaImmersivePlacementPolicy
    private let formats = [1.43, 1.90, 2.39, 16.0 / 9, 4.0 / 3, 9.0 / 16, 1.0, 2.76]

    /// The app's subtitle placement as the cinema does it, from the entry's eyes.
    private func ribbon(_ picture: CGSize, seat: AsterSeat, screen: Entity, unit: CGFloat, height: CGFloat) -> Entity {
        let surface = RoomPictureSurface(face: [Float(picture.width), Float(picture.height)], aspect: nil,
                                         picture: PlayerPicturePresentation(), enabled: false)
        let panel = Entity()
        surface.placeRibbon(panel, on: screen, preferredScale: AsterCaptionLayout(seat: seat, picture: picture)
            .scale(metresPerPoint: unit, ribbonHeight: height))
        return panel
    }

    /// U43: in rows 2, 3 and 5 the text floated 1.4 to 1.7 m from the eyes, before a picture 6.8 to 11.6 m away.
    @Test func subtitlesAreAtThePicturesOwnDistanceAndTheSameReadingSizeInEveryRow() {
        let eye = SIMD3<Float>(2, 1.59, -4)
        let room = Entity()
        room.position = eye
        let screen = Entity()
        room.addChild(screen)
        for preset in CinemaPreset.selectablePresets {
            let seat = AsterSeat(preset)
            screen.position = AsterSeat.screenCenter - seat.eye
            for ratio in formats {
                let picture = AsterSeat.pictureSize(video: .init(width: ratio, height: 1))
                for yaw in [Float(0), 0.78, -.pi / 2, .pi] {
                    room.orientation = simd_quatf(angle: yaw, axis: [0, 1, 0])
                    for unit in [CGFloat(0.00075), 0.001, 0.00132] {
                        let panel = ribbon(picture, seat: seat, screen: screen, unit: unit, height: 325)
                        let local = room.orientation.inverse.act(panel.position - eye)
                        #expect(-local.z <= seat.distance && -local.z > seat.distance - 0.01, "row \(seat.row + 1), \(ratio)")
                        #expect(abs(local.x) < 0.0001)
                        #expect(abs(local.y - (screen.position.y - Float(picture.height) * 0.44)) < 0.0001)
                        #expect(abs(panel.scale.y * Float(unit) * 60 / seat.distance - 1 / 35) < 0.00001)
                        #expect(panel.scale.x == panel.scale.y)
                        #expect(simd_length(panel.orientation.act([0, 0, 1]) - room.orientation.act([0, 0, 1])) < 0.0001)
                    }
                }
            }
        }
    }

    /// Nothing holds the text forward any more, so the line to its lower end must pass over every headrest,
    /// also for somebody who sits 10 cm lower than when the room opened.
    @Test func theLowestLineIsSeenOverEveryHeadrest() throws {
        let screen = Entity()
        var samples: [[String: Float]] = []
        for preset in CinemaPreset.selectablePresets {
            let seat = AsterSeat(preset)
            screen.position = AsterSeat.screenCenter - seat.eye
            for ratio in formats {
                let picture = AsterSeat.pictureSize(video: .init(width: ratio, height: 1))
                let panel = ribbon(picture, seat: seat, screen: screen, unit: 0.001, height: 336)
                let bottom = panel.position.y, depth = -panel.position.z
                // Full ribbon envelope for the separate OpenUSD mesh check.
                samples.append([
                    "row": Float(seat.row), "ratio": Float(ratio),
                    "pictureWidth": Float(picture.width), "pictureHeight": Float(picture.height),
                    "pictureDepth": -screen.position.z, "pictureCenter": screen.position.y,
                    "captionDepth": depth, "captionTop": bottom + panel.scale.y * 0.336, "captionBottom": bottom,
                    "captionWidth": Float(AsterCaptionLayout(seat: seat, picture: picture).maxWidth) * panel.scale.x * 0.001
                ])
                for lower in [Float(0), 0.10] {
                    for tier in 0..<AsterSeat.rowCount {
                        let row = seat.position(ofModule: tier) - seat.eye
                        guard row.z < 0, -row.z - 0.56 < depth else { continue }
                        let far = min(depth, 0.56 - row.z)
                        let line = (bottom + lower) * far / depth - lower
                        #expect(line > row.y + 1.23 + 0.035, "row \(seat.row + 1), \(ratio), eyes \(lower) m lower")
                    }
                }
            }
        }
        #expect(samples.count == 32)
        if let path = ProcessInfo.processInfo.environment["VPSTUDIO_CINEMA_CAPTION_OUT"] {
            try JSONEncoder().encode(samples).write(
                to: URL(fileURLWithPath: path).appendingPathComponent("sightlines.json"))
        }
    }

    /// U44: the deck was placed for the eyes of the moment the room opened, for the whole visit.
    @Test func theControlsUseTheEyesOfEachRevealAndStayWhileTheyShow() {
        let scene = CinemaSceneEntities()
        let entry = SIMD3<Float>(0, 1.6, 0), sat = SIMD3<Float>(0, 1.3, 0.1), leaning = SIMD3<Float>(0.2, 1.2, -0.2)
        #expect(scene.eyeForControls(isShowing: false, present: { sat }, entry: entry) == entry)
        #expect(scene.eyeForControls(isShowing: true, present: { sat }, entry: entry) == sat)
        #expect(scene.eyeForControls(isShowing: true, present: { leaning }, entry: entry) == sat, "they followed the head")
        #expect(scene.eyeForControls(isShowing: false, present: { leaning }, entry: entry) == sat, "they jumped while they faded")
        #expect(scene.eyeForControls(isShowing: true, present: { leaning }, entry: entry) == leaning)
        #expect(scene.eyeForControls(isShowing: false, present: { nil }, entry: entry) == leaning)
        #expect(scene.eyeForControls(isShowing: true, present: { nil }, entry: entry) == entry, "no tracking: the entry's eyes")
    }

    /// F03: the viewer had moved while the controls showed, then took another seat, and they covered the subtitles.
    @Test func anotherSeatReadsTheEyesAgainWhileTheControlsShow() {
        let scene = CinemaSceneEntities(), balanced = AsterSeat(.default), back = AsterSeat(.backRow)
        let entry = SIMD3<Float>(0, 1.6, 0), lower = SIMD3<Float>(0, 1.2, 0), later = SIMD3<Float>(0, 1.4, 0)
        #expect(scene.eyeForControls(isShowing: true, seat: balanced, present: { entry }, entry: entry) == entry)
        #expect(scene.eyeForControls(isShowing: true, seat: balanced, present: { lower }, entry: entry) == entry, "they followed the head")
        #expect(scene.eyeForControls(isShowing: true, seat: back, present: { lower }, entry: entry) == lower, "still the old eyes")
        #expect(scene.eyeForControls(isShowing: true, seat: back, present: { later }, entry: entry) == lower, "they followed the head")
        #expect(scene.eyeForControls(isShowing: false, seat: balanced, present: { later }, entry: entry) == lower, "they jumped while they faded")
    }

    /// With the eyes lower than on entry the deck still starts below the picture and below the last line of text.
    @Test func theDeckStaysBelowThePictureForLowerEyes() throws {
        let entry = SIMD3<Float>(0.3, 1.7, -2)
        for preset in CinemaPreset.selectablePresets {
            let seat = AsterSeat(preset)
            let center = entry + AsterSeat.screenCenter - seat.eye
            for ratio in formats {
                let picture = AsterSeat.pictureSize(video: .init(width: ratio, height: 1))
                for lower in [Float(0), 0.10, 0.30] {
                    let eye = entry - [0, lower, 0]
                    for h in [Float(0.03), 0.16, 0.3] {
                        let bounds = BoundingBox(min: [-0.26, -h, 0], max: [0.26, h, 0])
                        let deck = try #require(Placement.nativeRoomControlsPlacement(
                            eye: eye, screen: center, orientation: simd_quatf(angle: 0, axis: [0, 1, 0]),
                            screenSize: picture, bounds: bounds))
                        let safe = Placement.unobstructedControls(deck, seat: seat, eye: eye, forward: [0, 0, -1])
                        let local = safe.position - eye
                        let top = (local.y + h * safe.scale) * seat.distance / -local.z
                        #expect(top < center.y - eye.y - Float(picture.height) / 2,
                                "row \(seat.row + 1), \(ratio), eyes \(lower) m lower")
                    }
                }
            }
        }
    }

    /// The headrest ahead does not move away from somebody who leans towards it.
    @Test func leaningForwardKeepsTheDeckBeforeTheHeadrest() {
        let seat = AsterSeat(.default)
        let deck = Placement.NativeRoomControlsPlacement(position: [0, -0.8, -2.2], scale: 1)
        let still = Placement.unobstructedControls(deck, seat: seat, eye: .zero, forward: [0, 0, -1])
        let leaned = Placement.unobstructedControls(deck, seat: seat, eye: [0, 0, -0.3], forward: [0, 0, -1], leaned: 0.3)
        #expect(abs(still.position.z - leaned.position.z) < 0.0001)
        let back = Placement.unobstructedControls(deck, seat: seat, eye: .zero, forward: [0, 0, -1], leaned: -0.3)
        #expect(back.position == still.position)
    }

    @Test func forwardRowsUseTheShorterMenuWhenThereIsNoRoomAtTheSide() {
        let wide = AsterSeat.pictureSize(video: .init(width: 16, height: 9))
        let portrait = AsterSeat.pictureSize(video: .init(width: 9, height: 16))
        for preset in CinemaPreset.selectablePresets {
            let seat = AsterSeat(preset)
            #expect(Placement.needsWideDeck(picture: wide, seat: seat) == (seat.row < 2))
            #expect(!Placement.needsWideDeck(picture: portrait, seat: seat))
        }
    }

    /// The app's subtitles are drawn on the picture: the lowest line ends inside its lower edge at
    /// every seat, so the panel hangs from the picture itself.
    @Test func theAppsSubtitlesEndInsideThePictureAndThePanelStartsBelowIt() throws {
        let eye = SIMD3<Float>(0.3, 1.7, -2)
        let yaw = simd_quatf(angle: -0.72, axis: [0, 1, 0])
        let forward = yaw.act([0, 0, -1])
        for preset in CinemaPreset.selectablePresets {
            let seat = AsterSeat(preset)
            let center = eye + yaw.act(AsterSeat.screenCenter - seat.eye)
            for ratio in formats {
                let picture = AsterSeat.pictureSize(video: .init(width: ratio, height: 1))
                let surface = RoomPictureSurface(face: [Float(picture.width), Float(picture.height)], aspect: nil,
                                                 picture: PlayerPicturePresentation(), enabled: false)
                let screen = Entity(), ribbon = Entity()
                screen.position = center
                screen.orientation = yaw
                surface.placeRibbon(ribbon, on: screen)
                // The text's last line ends at the ribbon's origin (ImmersiveCaptionTopAnchor, anchorsBottom).
                let line = yaw.inverse.act(ribbon.position - eye)
                let textBottom = line.y / -line.z * seat.distance
                let pictureBottom = center.y - eye.y - Float(picture.height) / 2
                #expect(textBottom > pictureBottom, "row \(seat.row + 1), \(ratio): subtitles end below the picture")
                for h in [Float(0.03), 0.16, 0.3, 0.46] {
                    let bounds = BoundingBox(min: [-0.26, -h, 0], max: [0.26, h, 0])
                    let deck = try #require(Placement.nativeRoomControlsPlacement(
                        eye: eye, screen: center, orientation: yaw, screenSize: picture, bounds: bounds))
                    let safe = Placement.unobstructedControls(deck, seat: seat, eye: eye, forward: forward)
                    let local = yaw.inverse.act(safe.position - eye)
                    let projection = seat.distance / -local.z
                    let top = (local.y + h * safe.scale) * projection
                    #expect(safe.scale > 0 && projection > 0)
                    #expect(top < pictureBottom && top < textBottom)
                }
            }
        }
    }

    @Test func transitionsWithoutATapTargetRetainRoomAccess() {
        #expect(CinemaPresentation.preparing.needsRoomLauncher)
        #expect(CinemaPresentation.systemPicture.needsRoomLauncher)
        #expect(!CinemaPresentation.appPicture.needsRoomLauncher)
        #expect(!CinemaPresentation.preview.needsRoomLauncher)
    }

    @Test func actualRibbonKeepsTheSameRenderedLetterHeightAtBothEndsOfTheRoom() throws {
        let path = ProcessInfo.processInfo.environment["VPSTUDIO_CINEMA_CAPTION_OUT"]
        for scale in [0.5, 1.0, 2.0] {
            var heights: [Int] = []
            for preset in [CinemaPreset.imax, .backRow] {
                let seat = AsterSeat(preset)
                let picture = AsterSeat.pictureSize(video: .init(width: 16, height: 9))
                let layout = AsterCaptionLayout(seat: seat, picture: picture)
                let font = PlayerCaptionSizePolicy.immersiveFontSize(
                    fontSize: PlayerCaptionSizePolicy.fontSize(for: scale), base: ScreenSizePreset.cinema.subtitleFontSize)
                let ribbon = ImmersiveCaptionTopAnchor {
                    ImmersiveSubtitleRenderer(text: "Look up.\nThe sky is clearing.", fontSize: font, maxWidth: layout.maxWidth)
                }
                let renderer = ImageRenderer(content: ribbon.environment(\.colorScheme, .dark))
                let raw = try #require(renderer.cgImage)
                let height = CGFloat(raw.height) / 2
                let size = layout.scale(metresPerPoint: 0.001, ribbonHeight: height)
                // Same pixels per unit of visual angle, not the same pixels per world metre.
                renderer.scale = CGFloat(size * 0.001 * 1_050 / seat.distance)
                let projected = try #require(renderer.cgImage)
                heights.append(try inkHeight(in: projected))
                #expect(abs(renderer.scale - 0.5) < 0.001)
                if let path {
                    let file = "row-\(seat.row + 1)-\(Int(scale * 100)).png"
                    try #require(UIImage(cgImage: projected).pngData()).write(
                        to: URL(fileURLWithPath: path).appendingPathComponent(file))
                }
            }
            #expect(abs(heights[0] - heights[1]) <= 1)
        }
    }

    private func inkHeight(in image: CGImage) throws -> Int {
        let canvas = try #require(CGContext(data: nil, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        canvas.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let pixels = try #require(canvas.data).assumingMemoryBound(to: UInt8.self)
        let rows = (0..<image.height).filter { y in
            (0..<image.width).contains { x in pixels[(y * image.width + x) * 4] > 215 }
        }
        let first = try #require(rows.first)
        let last = try #require(rows.last)
        #expect(first >= image.height / 2 - 1)
        #expect(zip(rows, rows.dropFirst()).filter { $1 > $0 + 1 }.count == 1)
        return last - first + 1
    }
}
#endif
