#if os(visionOS)
import Foundation
import RealityKit
import simd
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

/// The room panels rule: every page of the room's control panel opens below the picture on the
/// deck's own line, grows down, never moves beside the picture, and starts with Back at the left.
@MainActor
@Suite("Room panels rule", .serialized, .timeLimit(.minutes(5)))
struct RoomPanelRuleTests {
    private typealias Policy = CinemaImmersivePlacementPolicy
    private static let point: Float = 0.56 / 760
    private static let formats: [Double] = [2.39, 1.85, 16.0 / 9, 1.43, 4.0 / 3, 9.0 / 16]

    private struct Shown { let left: Float; let right: Float; let top: Float; let bottom: Float; let depth: Float; let scale: Float }

    /// Slopes from the eyes for a panel `height` points tall in VPStudio Cinema.
    private func shown(_ preset: CinemaPreset, ratio: Double, height: CGFloat? = nil) throws
        -> (panel: Shown, limit: CGFloat, pictureBottom: Float) {
        let seat = AsterSeat(preset)
        let eye = SIMD3<Float>(0, 1.5, 0)
        let screen = eye + AsterSeat.screenCenter - seat.eye
        let picture = AsterSeat.pictureSize(video: CGSize(width: ratio, height: 1))
        let level = simd_quatf(angle: 0, axis: [0, 1, 0])
        let drop = Policy.panelMaximumDrop(for: seat)
        let width = Float(ImmersiveControlsAttachmentContent.width(wide: Policy.needsWideDeck(picture: picture, seat: seat))) * Self.point
        let limit = CGFloat(try #require(Policy.roomPanelHeight(eye: eye, screen: screen, orientation: level, screenSize: picture,
            width: width, metresPerPoint: Self.point, maximumDrop: drop)) / Self.point).rounded(.down)
        let half = Float(height ?? limit) * Self.point / 2
        let bounds = BoundingBox(min: [-width / 2, -half, 0], max: [width / 2, half, 0])
        let hung = try #require(Policy.nativeRoomControlsPlacement(eye: eye, screen: screen, orientation: level,
            screenSize: picture, bounds: bounds, metresPerPoint: Self.point, maximumDrop: drop))
        let safe = Policy.unobstructedControls(hung, seat: seat, eye: eye, forward: [0, 0, -1])
        let at = safe.position - eye
        let depth = -at.z
        return (Shown(left: (at.x - width / 2 * safe.scale) / depth, right: (at.x + width / 2 * safe.scale) / depth,
                      top: (at.y + half * safe.scale) / depth, bottom: (at.y - half * safe.scale) / depth,
                      depth: depth, scale: safe.scale), limit,
                (screen.y - Float(picture.height) / 2 - eye.y) / seat.distance)
    }

    private func degrees(_ slope: Float) -> Float { -atan(slope) * 180 / .pi }

    /// The deck (240 points), a middling page and the tallest page a room allows: one top line, one
    /// type size, centred, below the picture (subtitles are drawn on it), never lower than the limit, and
    /// clear of the floor of the viewer's row and of the seats in front.
    @Test(arguments: CinemaPreset.selectablePresets)
    func everyPageHangsFromTheDecksLineAtEverySeat(preset: CinemaPreset) throws {
        let seat = AsterSeat(preset)
        for ratio in Self.formats {
            let name = "row \(seat.row + 1), \(ratio)"
            let deck = try shown(preset, ratio: ratio, height: 240)
            let tallest = try shown(preset, ratio: ratio)
            #expect(tallest.limit >= 360, "\(name): the room leaves \(tallest.limit) points")
            for page in [deck, try shown(preset, ratio: ratio, height: min(320, tallest.limit)), tallest] {
                let panel = page.panel
                #expect(abs(panel.left + panel.right) < 0.0005, "\(name): off the centre line")
                #expect(abs(panel.top - deck.panel.top) < 0.0005, "\(name): the top line moved")
                #expect(abs(panel.scale - deck.panel.scale) < 0.0005, "\(name): the type changed size")
                #expect(panel.top < page.pictureBottom, "\(name): over the picture")
                #expect(panel.bottom >= -Policy.panelMaximumDrop(for: seat) - 0.002, "\(name): lowest row at \(degrees(panel.bottom)) degrees")
                #expect(panel.scale * Self.point / panel.depth >= Policy.panelPointSlope - 0.00001, "\(name): small type")
                // The floor of the viewer's row is 1.36 m below the eyes; the seats in front
                // start 1.04 m away.
                #expect(panel.bottom * panel.depth > -1.33, "\(name): into the floor")
                #expect(seat.row == 0 || panel.depth < 1.0, "\(name): into the seat in front")
            }
            print("ROOM_PANEL_ANGLES \(name): limit=\(Int(tallest.limit))pt top=\(degrees(tallest.panel.top)) centre=\(degrees((tallest.panel.top + tallest.panel.bottom) / 2)) lowest=\(degrees(tallest.panel.bottom)) depth=\(tallest.panel.depth)")
        }
    }

    /// The imported rooms: a page hangs from the deck's line too, with the cinema's type and the
    /// cinema's lowest row, except where the picture leaves less than the shortest page.
    @Test(arguments: [Float(-20), -26, -31, -36])
    func inOtherRoomsAPageGrowsDownFromTheDecksLine(elevation: Float) {
        let pose = elevation * .pi / 180
        let limit = RoomControlsPlacement.panelHeight(elevation: pose)
        let panel = Entity()
        func edges(_ points: CGFloat) -> (top: Float, bottom: Float) {
            let height = Float(points) * RoomControlsPlacement.metresPerPoint
            RoomControlsPlacement.hang(panel, height: height)
            func angle(_ y: Float) -> Float { pose + atan(y * RoomControlsPlacement.scale / RoomControlsPlacement.distance) }
            return (angle(panel.position.y + height / 2), angle(panel.position.y - height / 2))
        }
        let deck = edges(240), page = edges(limit)
        #expect(abs(deck.top - page.top) < 0.0005 && page.bottom < deck.bottom)
        // Below the picture: its bottom is at least the clearance above the pose.
        #expect(page.top < pose + RoomControlsPlacement.pictureClearance)
        if limit > RoomControlsPlacement.shortestPanel {
            #expect(page.bottom >= -atan(Policy.panelMaximumDrop) - 0.005)
        } else {
            // Below about -24 degrees the shortest page is worth more than the rule. How far past it
            // goes is fixed: 11.2 degrees under the bar, whatever the page holds.
            #expect(limit == RoomControlsPlacement.shortestPanel && elevation < -24)
            #expect(page.bottom >= pose - 11.2 * .pi / 180, "lowest row at \(page.bottom * 180 / .pi) degrees")
        }
        let point = RoomControlsPlacement.metresPerPoint * RoomControlsPlacement.scale / RoomControlsPlacement.distance
        #expect(abs(point - Policy.panelPointSlope) < 0.000001, "the type is another size than in the cinema")
        print("ROOM_PANEL_OTHER pose=\(elevation) limit=\(limit) top=\(page.top * 180 / .pi) lowest=\(page.bottom * 180 / .pi)")
    }

    /// Candidate 95: the room's Up Next card gave its two-line status the height of one line.
    @Test func aCardOverTheDeckKeepsItsMarginsWhenItsTextWraps() async throws {
        @MainActor final class Box { var text = CGRect.zero, card = CGRect.zero }
        let box = Box()
        let content = RoomPanelStack(pageLimit: nil) {
            Text("No playable cached source was found for this episode. Choose Sources to pick a stream, or retry.")
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { box.text = $0 }
                .padding(16)
                .frame(maxWidth: 440, alignment: .leading)
                .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { box.card = $0 }
            Color.clear.frame(width: 760, height: 100)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        let host = SwiftUIViewDiagnosticHost.LiveHost(content, width: 800, height: 600)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { box.text.height > 20 && box.card.height > 0 })
        host.rootView.layoutIfNeeded()
        #expect(abs(box.card.width - 440) < 0.5)
        #expect(abs(box.text.minY - box.card.minY - 16) < 0.5 && abs(box.card.maxY - box.text.maxY - 16) < 0.5,
                "text \(box.text) in card \(box.card)")
    }

    /// Candidate 95: "S01E05 - The Grim Barbarity ..." stood over "Season 1, Episode 5".
    @Test func theRoomsUpNextCardNamesTheEpisodeWithoutItsCode() async throws {
        let engine = VPPlayerEngine()
        engine.updateImmersiveNextEpisodePrompt(PlayerNextEpisodeActionState(sourceID: "one",
            episode: .init(episodeId: "two", seasonNumber: 2, episodeNumber: 1, title: "S02E01 - The Next Signal"),
            countdown: 6, isResolving: false, failureMessage: nil, canRetry: true, canChooseSources: false))
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            ImmersiveControlsAttachmentContent(isVisible: true, allowsContextualControls: true).environment(engine), width: 600, height: 900)
        defer { host.close() }
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains("The Next Signal") }, "\(host.accessibleText())")
        #expect(host.accessibleText().contains("Season 2, Episode 1") && !host.accessibleText().contains { $0.contains("S02E01") },
                "\(host.accessibleText())")
    }

    @Test func theSpaceIgnoresNonsenseAndOnlyChangesByWholePoints() {
        let space = RoomPanelSpace()
        #expect(space.height == .infinity)
        for bad in [CGFloat?.none, .nan, .infinity, 0, -4] { space.offer(bad) }
        #expect(space.height == .infinity)
        space.offer(441.9)
        #expect(space.height == 441)
        space.offer(441.2)
        #expect(space.height == 441)
    }

    enum Page: String, CaseIterable { case tools, subtitles, audio, speed, seats, lights }

    /// The real panel at the deck's width, in a room that leaves 444 points (less than any
    /// seat's 16:9 film does): each page stays inside that, and Back is the first control, left
    /// of the title, at a full target size.
    @Test(arguments: Page.allCases, [DynamicTypeSize.large, .accessibility5])
    func everyPageFitsTheRoomAndStartsWithBack(page: Page, size: DynamicTypeSize) async throws {
        let store = "room-panel-rule-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: store))
        defer { defaults.removePersistentDomain(forName: store) }
        let settings = CinemaSettings(defaults: defaults)
        let engine = VPPlayerEngine()
        engine.currentTitle = "Harbor Lights"
        engine.duration = 5_400
        @MainActor final class Box { var height: CGFloat = 0 }
        let box = Box()
        let room: CGFloat = 444
        let panel = ImmersivePlayerControlsView(showsScreenSizeControl: false, showsCinemaSeatControl: true, hideRoomControls: {})
            .environment(engine).environment(settings)
            .environment(\.roomPanelHeight, room)
            .environment(\.dynamicTypeSize, size)
            .frame(width: 520)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { box.height = $0 }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        let host = SwiftUIViewDiagnosticHost.LiveHost(panel, width: 600, height: 1_200)
        defer { host.close() }
        func buttons() -> [NSObject] {
            SwiftUIViewDiagnosticHost.elements(host.rootView).filter {
                $0.accessibilityTraits.contains(.button) && $0.accessibilityFrame.height > 0.5
            }
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { buttons().contains { $0.accessibilityLabel == "Room Tools" } },
                     "\(host.accessibleText())")
        let tracks = (1...12).map { index in
            ImmersiveTrackPicker.Choice("Track \(index)", detail: "Language \(index)", isSelected: index == 1) { true }
        }
        let title: String
        switch page {
        case .tools:
            title = "Room Tools"
            try #require(host.activate("Room Tools"))
        case .lights:
            title = "House Lights"
            let lights = try #require(buttons().first { ($0.accessibilityLabel ?? "").hasPrefix("House Lights") }, "\(host.accessibleText())")
            try #require(lights.accessibilityActivate())
        case .subtitles:
            title = "Subtitles"
            engine.immersiveTrackPicker.showSubtitles(choices: tracks, ownsInventory: { true }) { _ in true }
        case .audio:
            title = "Audio"
            engine.immersiveTrackPicker.show(.audio, choices: tracks, ownsInventory: { true })
        case .speed:
            title = ImmersiveTrackPicker.Kind.speed.title
            engine.immersiveTrackPicker.showSpeed(currentRate: 1, ownsInventory: { true }) { _ in }
        case .seats:
            title = ImmersiveTrackPicker.Kind.cinemaSeats.title
            engine.immersiveTrackPicker.showCinemaSeats(settings: settings, ownsInventory: { true })
        }
        func heading() -> NSObject? {
            SwiftUIViewDiagnosticHost.elements(host.rootView).first {
                $0.accessibilityLabel == title && $0.accessibilityTraits.contains(.header) && $0.accessibilityFrame.height > 0.5
            }
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { heading() != nil }, "\(host.accessibleText())")
        try await Task.sleep(for: .milliseconds(400))
        host.rootView.layoutIfNeeded()
        let back = try #require(buttons().first), name = try #require(heading())
        print("ROOM_PANEL_PAGE \(page) \(size) height=\(box.height) of \(room) back=\(back.accessibilityFrame) title=\(name.accessibilityFrame)")
        #expect(back.accessibilityLabel == "Back to playback controls", "the first control is \(back.accessibilityLabel ?? "nothing")")
        #expect(back.accessibilityFrame.maxX <= name.accessibilityFrame.minX + 0.5, "Back is not left of the title")
        #expect(back.accessibilityFrame.width >= 59.5 && back.accessibilityFrame.height >= 59.5)
        #expect(box.height <= room + 0.5 && box.height > 120, "the page is \(box.height) of \(room) points")
        let settled = box.height
        try await Task.sleep(for: .milliseconds(200))
        #expect(box.height == settled, "the page is still changing height")
    }

    enum Visitor: CaseIterable { case countdown, failure }

    /// Up Next arrives while a page is open, in the same 444 points: the page's top row does not
    /// move, everything together stays inside the room (so nothing is drawn smaller), Skip is not
    /// there, and Up Next can be answered.
    @Test(arguments: [DynamicTypeSize.large, .accessibility5], Visitor.allCases)
    func upNextTakesRowsFromAnOpenPageAndNeverMovesOrShrinksIt(size: DynamicTypeSize, visitor: Visitor) async throws {
        let engine = VPPlayerEngine()
        engine.currentTitle = "Harbor Lights"
        engine.loadChapters([.init(id: 1, title: "Main Titles", startTime: 0, endTime: 60)])
        engine.duration = 600
        engine.isImmersiveChapterSkipAvailable = true
        try #require(engine.activeSkipMarker != nil)
        @MainActor final class Box { var height: CGFloat = 0 }
        let box = Box(), space = RoomPanelSpace()
        space.offer(444)
        let content = ImmersiveControlsAttachmentContent(isVisible: true, roomControlsToggle: {}, allowsContextualControls: true, space: space)
            .environment(engine)
            .environment(\.dynamicTypeSize, size)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { box.height = $0 }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        let host = SwiftUIViewDiagnosticHost.LiveHost(content, width: 600, height: 1_200)
        defer { host.close() }
        func button(_ label: String) -> NSObject? {
            SwiftUIViewDiagnosticHost.elements(host.rootView).first {
                $0.accessibilityLabel == label && $0.accessibilityTraits.contains(.button) && $0.accessibilityFrame.height > 0.5
            }
        }
        let skip = try #require(engine.activeSkipMarker).kind.actionTitle
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { button(skip) != nil }, "\(host.accessibleText())")
        engine.immersiveTrackPicker.showSubtitles(choices: (1...12).map { index in
            ImmersiveTrackPicker.Choice("Track \(index)", detail: "Language \(index)", isSelected: index == 1) { true }
        }, ownsInventory: { true }) { _ in true }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { button("Back to playback controls") != nil }, "\(host.accessibleText())")
        try await Task.sleep(for: .milliseconds(400))
        host.rootView.layoutIfNeeded()
        let alone = box.height, before = try #require(button("Back to playback controls")).accessibilityFrame
        #expect(button(skip) == nil, "Skip stands with an open page")
        #expect(alone <= 444.5)

        engine.updateImmersiveNextEpisodePrompt(PlayerNextEpisodeActionState(sourceID: "one",
            episode: .init(episodeId: "two", seasonNumber: 2, episodeNumber: 1, title: "The Long Way Back to the Harbor"),
            countdown: visitor == .countdown ? 6 : nil, isResolving: false,
            failureMessage: visitor == .failure ? "No instant source was available for this episode." : nil,
            canRetry: true, canChooseSources: visitor == .failure))
        let answers = visitor == .countdown ? ["Play next episode now", "Keep watching this episode"]
            : ["Retry next episode", "Choose sources for next episode", "Keep watching this episode"]
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { answers.allSatisfy { button($0) != nil } }, "\(host.accessibleText())")
        try await Task.sleep(for: .milliseconds(400))
        host.rootView.layoutIfNeeded()
        let after = try #require(button("Back to playback controls")).accessibilityFrame
        print("ROOM_PANEL_UP_NEXT \(size) \(visitor) alone=\(alone) together=\(box.height) back=\(before) then \(after)")
        #expect(box.height <= 444.5, "the page and Up Next are \(box.height) of 444 points")
        #expect(abs(after.minY - before.minY) < 0.5 && abs(after.minX - before.minX) < 0.5 && after.size == before.size, "the page moved")
        for answer in answers {
            let frame = try #require(button(answer)).accessibilityFrame
            #expect(frame.width >= 59.5 && frame.height >= 59.5, "\(answer): \(frame)")
            #expect(frame.minY >= after.maxY, "\(answer) is not below the page's first row")
        }
        let height = box.height
        try await Task.sleep(for: .milliseconds(200))
        #expect(box.height == height, "still changing height")
    }
}
#endif
