#if os(visionOS)
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

@MainActor
@Suite("Jump to Time", .timeLimit(.minutes(3)))
struct PlayerTimeJumpTests {
    private let owner = PlaybackCheckpointIdentity(streamID: "copy-a", episodeID: "S2E6", preparationID: UUID())
    private let revision = UUID()
    private let clock = PlayerEpisodeTimeline(sourceDuration: 7200, sourceTime: 2460.5, episodeInterval: 2400..<3600)

    private func entered(_ digits: String) -> PlayerTimeEntry {
        var entry = PlayerTimeEntry()
        for number in digits.compactMap(\.wholeNumberValue) { entry.append(number) }
        return entry
    }

    @Test func deletingReversesTheLastDigitAndNeverSeeksOnEmptyInput() {
        var entry = PlayerTimeEntry()
        entry.delete()
        entry.append(-1)
        entry.append(10)
        #expect(entry.digits.isEmpty && entry.elapsed == nil)
        entry.append(0)
        #expect(entry.label == "0:00" && entry.elapsed == 0)
        entry.delete()
        #expect(entry.elapsed == nil)
        entry = entered("1234567")
        #expect(entry.label == "12:34:56" && entry.elapsed == 45_296)
        entry.delete()
        #expect(entry.label == "1:23:45" && entry.elapsed == 5025)
        #expect(entered("0007").elapsed == 7)
        #expect(entered("0007").label == "00:07")
        #expect(entered("010203").label == "01:02:03")
        #expect(entered("6000").elapsed == nil && entered("60").elapsed == nil)
        #expect(entered("15959").elapsed == 7199)
    }

    @Test func onlyAnExplicitValidTimeInTheOriginalEpisodeCanBeCommitted() {
        let visit = PlayerTimeJumpVisit(sourceRevision: revision, owner: owner, timeline: clock, fromTools: true)
        func target(_ digits: String) -> TimeInterval? {
            visit.target(entered(digits), current: visit, revision: revision, owner: owner, clock: clock)
        }
        #expect(target("") == nil)
        #expect(target("0") == 2400)
        #expect(target("123") == 2483)
        #expect(target("1959") == 3599)
        for value in ["1960", "2000", "2001", "10000", "999999"] {
            #expect(target(value) == nil)
        }
        let file = PlayerEpisodeTimeline(sourceDuration: 7200, sourceTime: 120, episodeInterval: nil)
        let movie = PlayerTimeJumpVisit(sourceRevision: revision, owner: owner, timeline: file, fromTools: false)
        #expect(movie.target(entered("12345"), current: movie, revision: revision, owner: owner, clock: file) == 5025)
        let shorter = PlayerEpisodeTimeline(sourceDuration: 70, sourceTime: 30, episodeInterval: nil)
        #expect(movie.target(entered("123"), current: movie, revision: revision, owner: owner, clock: shorter) == nil)
    }

    @Test func reopeningOrCrossingAnEpisodeBoundaryInvalidatesThePreviousConfirmation() {
        func open() -> PlayerTimeJumpVisit {
            .init(sourceRevision: revision, owner: owner, timeline: clock, fromTools: false)
        }
        let visit = open()
        let value = entered("124")
        #expect(visit.target(value, current: open(), revision: revision, owner: owner, clock: clock) == nil)
        #expect(visit.target(value, current: nil, revision: revision, owner: owner, clock: clock) == nil)
        #expect(visit.target(value, current: visit, revision: UUID(), owner: owner, clock: clock) == nil)
        let next = PlaybackCheckpointIdentity(streamID: "copy-a", episodeID: "S2E7", preparationID: owner.preparationID)
        let other = PlaybackCheckpointIdentity(streamID: "copy-b", episodeID: owner.episodeID, preparationID: owner.preparationID)
        let retry = PlaybackCheckpointIdentity(streamID: "copy-a", episodeID: owner.episodeID, preparationID: UUID())
        for changed in [next, other, retry, nil] {
            #expect(visit.target(value, current: visit, revision: revision, owner: changed, clock: clock) == nil)
        }
        let outside = PlayerEpisodeTimeline(sourceDuration: 7200, sourceTime: 3700, episodeInterval: 2400..<3600)
        #expect(visit.target(value, current: visit, revision: revision, owner: owner, clock: outside) == nil)
    }

    @Test func largeJumpOffersReturnToThePointOfConfirmation() throws {
        let departure = try #require(PlayerScrubDeparture(owner: owner, sourceTime: 2460.5, clock: clock))
        let visit = PlayerTimeJumpVisit(sourceRevision: revision, owner: owner, timeline: clock, fromTools: false)
        let time = try #require(visit.target(entered("1123"), current: visit, revision: revision, owner: owner, clock: clock))
        let undo = try #require(PlayerScrubReturn(from: departure, to: time, owner: owner, clock: clock))
        #expect(undo.target(ifCurrent: undo, owner: owner, clock: clock, position: time) == 2460.5)
        #expect(undo.target(ifCurrent: undo, owner: owner, clock: clock, position: time + 30) == nil)
    }

    @MainActor private final class Probe {
        var entry = PlayerTimeEntry()
        var submitted: [PlayerTimeEntry] = []
        var actions: [() -> Void] = []
    }

    private struct Capture: PrimitiveButtonStyle {
        let probe: Probe
        @Environment(\.isEnabled) private var enabled

        func makeBody(configuration: Configuration) -> some View {
            let active = enabled
            probe.actions.append { if active { configuration.trigger() } }
            // ImageRenderer can bypass makeBody for a bare Configuration.Label.
            return configuration.label.padding(1)
        }
    }

    @Test func onlyTheConfirmationButtonSubmitsTheEditedTime() throws {
        let probe = Probe()
        func activate(_ index: Int) throws {
            probe.actions.removeAll()
            let pad = PlayerTimeJumpPad(duration: 1200, entry: Binding(
                get: { probe.entry }, set: { probe.entry = $0 }
            )) { probe.submitted.append($0) }
                .buttonStyle(Capture(probe: probe))
                .frame(width: 360)
            let renderer = ImageRenderer(content: pad)
            let image = try #require(renderer.uiImage)
            try #require(image.size.height > 300)
            defer { probe.actions.removeAll() }
            try #require(probe.actions.count == 13)
            // Confirmation, 1–9, Clear, 0 and Delete, in pad order.
            withExtendedLifetime(renderer) { probe.actions[index]() }
        }
        try activate(0)
        try activate(6)
        try activate(11)
        #expect(probe.entry.digits == "60")
        try activate(0)
        try activate(10)
        #expect(probe.entry.digits.isEmpty)
        for key in [2, 11, 11, 11, 0, 10, 1, 2, 9, 12, 3] { try activate(key) }
        #expect(probe.entry.label == "1:23")
        #expect(probe.submitted.isEmpty)
        try activate(0)
        #expect(probe.submitted == [entered("123")])
        for key in [10, 11, 0] { try activate(key) }
        #expect(probe.submitted.map(\.elapsed) == [83, 0])
    }

    @Test func keypadKeepsTheSameTargetsWhileEnteringAndCorrectingTime() throws {
        for (width, size) in [(CGFloat(248), DynamicTypeSize.large), (360, .large),
                              (310, .xxxLarge), (248, .accessibility5), (440, .accessibility5)] {
            var heights = Set<CGFloat>()
            for (name, digits) in [("empty", ""), ("start", "0"), ("minutes", "1234"), ("hours", "12345"),
                                   ("invalid", "1264"), ("bad-minutes", "6000"),
                                   ("outside", "20000"), ("six", "995959")] {
                let pad = PlayerTimeJumpPad(duration: 6600, entry: .constant(entered(digits))) { _ in
                    Issue.record("Rendering must not submit a time")
                }
                .buttonStyle(.plain)
                .frame(width: width).padding(16)
                .background(Color(white: 0.08))
                .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, size)
                let image = try #require(ImageRenderer(content: pad).uiImage)
                if let dir = ProcessInfo.processInfo.environment["VPSTUDIO_DOCK_OUT"] {
                    let file = URL(fileURLWithPath: dir).appendingPathComponent("\(name)-\(Int(width))-\(size).png")
                    try #require(image.pngData()).write(to: file)
                }
                heights.insert(image.size.height)
                #expect(image.size.width == width + 32)
            }
            #expect(heights.count == 1, "At \(width) and \(size) the keypad moved: \(heights)")
        }
    }

    // MARK: The page, mounted

    private static let padNames = (1...9).map(String.init) + ["0", "Clear time", "Delete last digit", "Jump to 0:00"]

    private func keys(_ host: SwiftUIViewDiagnosticHost.LiveHost) -> [(name: String, frame: CGRect)] {
        let origin = host.rootView.accessibilityFrame.origin
        let elements = SwiftUIViewDiagnosticHost.elements(host.rootView)
        return Self.padNames.compactMap { name in
            elements.first { $0.accessibilityLabel == name && $0.accessibilityTraits.contains(.button) }
                .map { (name, $0.accessibilityFrame.offsetBy(dx: -origin.x, dy: -origin.y)) }
        }
    }

    private func page() -> PlayerTimeJumpPage {
        PlayerTimeJumpPage(visit: .init(sourceRevision: revision, owner: owner,
            timeline: PlayerEpisodeTimeline(sourceDuration: 7200, sourceTime: 60, episodeInterval: nil), fromTools: true),
            onJump: { _ in true }, onBack: {}, onClose: {})
    }

    /// With the dock over the picture the panel leaves the pad about 200 pt. The tall pad was
    /// cut there after its second row, at every text size (candidate 81, gallery frames
    /// player-film-over-std-tools-jump-to-time and -ax5-): every key has to show, whole.
    @Test func everyKeyShowsInAShallowPanel() async throws {
        for size in [DynamicTypeSize.large, .accessibility5] {
            let panel = CGSize(width: 1_040, height: 200)
            let host = SwiftUIViewDiagnosticHost.LiveHost(page().environment(\.dynamicTypeSize, size),
                                                          width: panel.width, height: panel.height)
            defer { host.close() }
            try #require(await SwiftUIViewDiagnosticHost.waitUntil { keys(host).count == Self.padNames.count },
                         "\(size): found \(keys(host).map(\.name)); shown: \(host.accessibleText())")
            let found = keys(host)
            print("JUMP_PAD shallow \(size) \(found.map { "\($0.name) \($0.frame)" })")
            for key in found {
                #expect(key.frame.minX >= -0.5 && key.frame.maxX <= panel.width + 0.5
                        && key.frame.minY >= -0.5 && key.frame.maxY <= panel.height + 0.5,
                        "\(size): \(key.name) at \(key.frame) is cut by the \(panel) panel")
                #expect(key.frame.width >= VPSpace.minTapTarget - 0.5 && key.frame.height >= VPSpace.minTapTarget - 0.5,
                        "\(size): \(key.name) is \(key.frame.size)")
            }
            // Two rows of six, the digits running on from 9 to 0.
            let digits = found.prefix(10)
            #expect(Set(digits.map { ($0.frame.minY * 2).rounded() }).count == 2, "\(size): the digits are not in two rows")
            let nine = try #require(found.first { $0.name == "9" }), zero = try #require(found.first { $0.name == "0" })
            #expect(abs(nine.frame.minY - zero.frame.minY) <= 0.5 && zero.frame.minX >= nine.frame.maxX)
        }
    }

    /// Where the tall pad fits, it is the pad: four rows of three under the time.
    @Test func aRoomyPanelKeepsTheTallPad() async throws {
        let panel = CGSize(width: 1_040, height: 380)
        let host = SwiftUIViewDiagnosticHost.LiveHost(page().environment(\.dynamicTypeSize, .large),
                                                      width: panel.width, height: panel.height)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { keys(host).count == Self.padNames.count },
                     "found \(keys(host).map(\.name)); shown: \(host.accessibleText())")
        let found = keys(host)
        print("JUMP_PAD roomy \(found.map { "\($0.name) \($0.frame)" })")
        #expect(Set(found.prefix(10).map { ($0.frame.minY * 2).rounded() }).count == 4, "the digits are not in four rows")
        for key in found {
            #expect(key.frame.minY >= -0.5 && key.frame.maxY <= panel.height + 0.5, "\(key.name) at \(key.frame) is cut")
        }
        let jump = try #require(found.last), one = try #require(found.first)
        #expect(jump.frame.maxY <= one.frame.minY, "Jump is not above the keys")
    }

    /// A panel too small for either pad scrolls the tall one: its first keys show, whole.
    @Test func aSmallPanelScrollsTheTallPad() async throws {
        let panel = CGSize(width: 320, height: 200)
        let host = SwiftUIViewDiagnosticHost.LiveHost(page().environment(\.dynamicTypeSize, .large),
                                                      width: panel.width, height: panel.height)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { keys(host).contains { $0.name == "3" } },
                     "found \(keys(host).map(\.name)); shown: \(host.accessibleText())")
        let found = keys(host)
        print("JUMP_PAD small \(found.map { "\($0.name) \($0.frame)" })")
        let one = try #require(found.first { $0.name == "1" }), three = try #require(found.first { $0.name == "3" })
        #expect(abs(one.frame.minY - three.frame.minY) <= 0.5 && one.frame.minX >= -0.5 && three.frame.maxX <= panel.width + 0.5,
                "the first row is not three keys across the panel: \(one.frame) \(three.frame)")
        #expect(one.frame.width >= VPSpace.minTapTarget - 0.5 && one.frame.maxY <= panel.height + 0.5)
    }

    /// The dock panel's height is worked out before the page exists (`PlayerTimeJumpPlan`), so
    /// the sums have to match the pad as drawn, at every text size.
    @Test func thePlannedPadIsTheDrawnPad() throws {
        func drawn(_ arrangement: PlayerTimeJumpPad.Arrangement, _ size: DynamicTypeSize, width: CGFloat?) throws -> CGSize {
            let pad = PlayerTimeJumpPad(duration: 7200, entry: .constant(entered("123")), arrangement: arrangement) { _ in }
                .buttonStyle(.plain).fixedSize(horizontal: width == nil, vertical: true)
                .padding(.horizontal, PlayerTimeJumpPad.pagePadding.width)
                .padding(.vertical, PlayerTimeJumpPad.pagePadding.height)
                .frame(width: width).environment(\.dynamicTypeSize, size)
            return try #require(ImageRenderer(content: pad).uiImage).size
        }
        for size in DynamicTypeSize.allCases {
            for arrangement in [PlayerTimeJumpPad.Arrangement.tall, .wide] {
                let height = try drawn(arrangement, size, width: 1_024).height
                let planned = PlayerTimeJumpPad.pageHeight(arrangement, textSize: size)
                #expect(planned >= height - 0.5 && planned - height <= 3, "\(arrangement) at \(size): planned \(planned), drawn \(height)")
            }
            let narrowest = try drawn(.wide, size, width: nil).width
            print("JUMP_PLAN \(size) tall=\(PlayerTimeJumpPad.pageHeight(.tall, textSize: size)) wide=\(PlayerTimeJumpPad.pageHeight(.wide, textSize: size)) narrowest wide=\(narrowest)")
            #expect(narrowest <= PlayerTimeJumpPad.wideMinWidth(textSize: size), "the wide pad needs \(narrowest) pt at \(size)")
        }
    }

    /// The caps the default player window gives (candidates 81 and 88): 437 pt with the dock
    /// below the picture, 307 and 297 with it over the picture.
    @Test func theJumpPanelIsAsTallAsItsPadAndNeverPastItsCap() {
        func plan(_ size: DynamicTypeSize, _ cap: CGFloat, width: CGFloat = 1_024) -> PlayerTimeJumpPlan {
            PlayerTimeJumpPlan(textSize: size, panelWidth: width, maxHeight: cap)
        }
        #expect(plan(.large, 437).arrangement == .tall && plan(.large, 437).panelHeight == 437)
        for shallow in [plan(.large, 307), plan(.accessibility5, 297), plan(.accessibility5, 437)] {
            #expect(shallow.arrangement == .wide && shallow.panelHeight == 242, "\(shallow)")
        }
        // Room to spare: the pad's own height, not the room's.
        #expect(plan(.large, 900).panelHeight == 444)
        // Too narrow for two rows of six, or too shallow for any pad: all the room, scrolling.
        #expect(plan(.large, 307, width: 420) == plan(.large, 307, width: 300))
        #expect(plan(.large, 307, width: 420).arrangement == .tall && plan(.large, 307, width: 420).panelHeight == 307)
        #expect(plan(.accessibility5, 160).panelHeight == 160)
        for size in DynamicTypeSize.allCases {
            for cap in stride(from: CGFloat(0), through: 900, by: 50) { #expect(plan(size, cap).panelHeight <= cap) }
        }
    }

    @Test func jumpIsOptInAndCannotDisplaceTheNextEpisode() {
        var preferences = PlayerControlPreferences.standard
        var choices = PlayerChromeLayoutPolicy.DockAvailability(episodes: false, audio: false, window: nil)
        func plan(_ width: CGFloat) -> PlayerChromeLayoutPolicy.DockPlan {
            PlayerChromeLayoutPolicy.dockPlan(width: width, hasEpisodes: true, preferences: preferences, shortcuts: choices)
        }
        choices.timeJumpAvailable = true
        #expect(!plan(840).shortcuts.contains(.jump))
        preferences.toggleDockShortcut(.jump)
        #expect(PlayerControlPreferences.decode(preferences.encoded).dockPins == [.jump])
        #expect(plan(532).shortcuts == [.jump] && plan(532).showsNextInRow)
        #expect(plan(531.5).shortcuts.isEmpty && plan(531.5).showsNextInRow)
        choices.timeJumpAvailable = false
        #expect(plan(840).shortcuts.isEmpty)
    }
}
#endif
