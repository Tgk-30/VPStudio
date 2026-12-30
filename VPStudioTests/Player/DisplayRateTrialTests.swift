#if os(visionOS)
import AVKit
import CoreMedia
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

/// The trial that asks the display to follow a film of 24 pictures a second.
/// Silent: every session is muted, and the films have no sound or one track of digital silence.
@MainActor
@Suite("Display rate trial", .serialized, .timeLimit(.minutes(2)))
struct DisplayRateTrialTests {
    /// A requester in a window, with a stand-in for the window's display.
    @MainActor private final class Rig {
        let window: UIWindow
        let view = DisplayRateRequestView()
        var asked: [Double?] = [], said: [String] = []

        init() throws {
            window = try DisplayRateTrialTests.window()
            view.ask = { [unowned self] _, wish, _ in asked.append(wish?.rate); return true }
            view.say = { [unowned self] in said.append($0) }
            window.addSubview(view)
        }
    }

    private nonisolated static let film = 24_000.0 / 1_001

    private static func window() throws -> UIWindow {
        let scene = VisibleTestWindow.scene
        return UIWindow(windowScene: try #require(scene))
    }

    private let first = UUID()

    private func format(_ type: CMMediaType = kCMMediaType_Video) throws -> CMFormatDescription {
        var made: CMFormatDescription?
        CMFormatDescriptionCreate(allocator: kCFAllocatorDefault, mediaType: type, mediaSubType: kCMVideoCodecType_HEVC,
                                  extensions: nil, formatDescriptionOut: &made)
        return try #require(made)
    }

    private func moment(_ rate: Double? = film) -> DisplayRateWish.Moment {
        .init(player: .ksPlayer, hasPicture: true, statedRate: rate, film: first)
    }

    @Test func offLooksAtNothing() {
        var looks = 0
        func look() -> DisplayRateWish.Moment { looks += 1; return moment() }
        #expect(DisplayRateWish.now(isOn: false, look()) == nil)
        #expect(looks == 0)
        #expect(DisplayRateWish.now(isOn: true, look()) != nil)
        #expect(looks == 1)
    }

    @Test func onlyFilmsOfTwentyFourPicturesAsk() {
        for stated in [Self.film, 23.976, 23.98] { #expect(DisplayRateWish.filmRate(stated) == Self.film, "\(stated)") }
        #expect(DisplayRateWish.filmRate(24) == 24)
        for stated in [nil, 0, .nan, .infinity, 12, 23.5, 23.99, 24.02, 25, 29.97, 30, 47.952, 48, 50, 59.94, 60] as [Double?] {
            #expect(DisplayRateWish.filmRate(stated) == nil, "\(String(describing: stated))")
            #expect(DisplayRateWish.now(isOn: true, moment(stated)) == nil)
        }
    }

    @Test func aFilmAsksOnceAndEveryWayOutTakesTheRequestBack() throws {
        let format = try format()
        let ways: [(String, (inout DisplayRateWish.Moment) -> Void)] = [
            ("the film ends or is closed", { $0.isOver = true }),
            ("the next film has no picture yet", { $0.hasPicture = false }),
            ("Apple's player", { $0.player = .avPlayer }),
            ("no player", { $0.player = nil }),
            ("the app is left", { $0.isAway = true }),
            ("the file is opened again", { $0.statedRate = nil }),
            ("the picture turns out to be 3D", { $0.stereoMode = .sideBySide }),
        ]
        for (name, change) in ways {
            let rig = try Rig()
            var now = moment()
            now.hasPicture = false
            rig.view.want(.now(isOn: true, now)) { format }
            #expect(rig.asked.isEmpty, "before the first picture")
            now.hasPicture = true
            for _ in 0..<3 { rig.view.want(.now(isOn: true, now)) { format } }
            #expect(rig.asked == [Self.film], "\(name)")
            change(&now)
            for _ in 0..<2 { rig.view.want(.now(isOn: true, now)) { format } }
            #expect(rig.asked == [Self.film, nil], "\(name)")
            #expect(rig.said == ["display request rate=23.976 matching=yes", "display request rate=none matching=yes"])
        }
    }

    @Test(arguments: [VPPlayerEngine.StereoMode.sideBySide, .overUnder, .mvHevc, .sphere180, .sphere360])
    func aFilmIn3DAsksNothing(mode: VPPlayerEngine.StereoMode) {
        var now = moment()
        #expect(DisplayRateWish.now(isOn: true, now) != nil)
        now.stereoMode = mode
        #expect(DisplayRateWish.now(isOn: true, now) == nil)
    }

    @Test func anotherFilmAtTheSameRateAsksAgain() throws {
        let format = try format(), rig = try Rig()
        rig.view.want(.init(rate: 24, film: first)) { format }
        rig.view.want(.init(rate: 24, film: UUID())) { format }
        #expect(rig.asked == [24, nil, 24])
    }

    @Test func leavingTheWindowTakesTheRequestBack() throws {
        let format = try format(), rig = try Rig()
        rig.view.want(.init(rate: 24, film: first)) { format }
        rig.view.removeFromSuperview()
        #expect(rig.asked == [24, nil])
        DisplayRateRequester.dismantleUIView(rig.view, coordinator: ())
        #expect(rig.asked == [24, nil], "nothing is left to take back")
        rig.window.addSubview(rig.view)
        #expect(rig.asked == [24, nil], "a closed player does not ask again")
    }

    @Test func aPictureOfAnotherKindOrNoneAsksNothing() throws {
        let other = try format(kCMMediaType_TaggedBufferGroup), rig = try Rig()
        rig.view.want(.init(rate: 24, film: first)) { other }
        rig.view.want(.init(rate: 24, film: first)) { nil }
        #expect(rig.asked.isEmpty)
        #expect(rig.said.isEmpty)
    }

    /// The system's own object, without the stand-in.
    @Test func theWindowsDisplayHoldsTheRequestAndLosesIt() throws {
        let format = try format()
        let window = try Self.window(), view = DisplayRateRequestView()
        view.say = { _ in }
        window.addSubview(view)
        #expect(window.avDisplayManager.preferredDisplayCriteria == nil)
        view.want(.init(rate: 24, film: first)) { format }
        #expect(window.avDisplayManager.preferredDisplayCriteria != nil)
        view.want(nil) { nil }
        #expect(window.avDisplayManager.preferredDisplayCriteria == nil)
    }

    private struct Page: View {
        let isOn: Bool, film: UUID, format: CMFormatDescription
        var body: some View {
            Color.clear.background {
                if isOn { DisplayRateRequester(wish: .init(rate: 24, film: film)) { format }.frame(width: 0, height: 0) }
            }
        }
    }

    @Test func turningTheTrialOffTakesTheRequestBack() throws {
        let format = try format(), window = try Self.window()
        let host = UIHostingController(rootView: Page(isOn: true, film: first, format: format))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        host.view.layoutIfNeeded()
        #expect(window.avDisplayManager.preferredDisplayCriteria != nil)
        host.rootView = Page(isOn: false, film: first, format: format)
        host.view.layoutIfNeeded()
        #expect(window.avDisplayManager.preferredDisplayCriteria == nil)
    }

    @Test func aRealFilmKeepsItsRequestThroughAPauseAJumpAndAChangeOfSound() async throws {
        let session = VPPlaybackSession(muted: true), rig = try Rig()
        defer { session.close() }
        func look() {
            rig.view.want(.now(isOn: true, .init(player: .ksPlayer, hasPicture: true, statedRate: session.statedPictureRate,
                                                 film: first))) { session.pictureFormat }
        }
        look()
        #expect(rig.asked.isEmpty, "nothing is open")
        session.prepare(.init(stream: .nativeLocal(try NativeEngineFixtures.url("NativeMediaTwoEpisodes.mkv")), autoplay: true))
        try #require(await NativeEngineFixtures.wait(10) { session.state == .playing && session.currentTime > 0.2 })
        look()
        #expect(rig.asked == [24])
        #expect(session.pictureFormat.map(CMFormatDescriptionGetMediaType) == kCMMediaType_Video)
        session.pause()
        try #require(await NativeEngineFixtures.wait(5) { session.state == .paused })
        look()
        session.play()
        var landed = false
        session.seek(to: 5) { _ in landed = true }
        look()
        #expect(session.pictureFormat != nil, "a jump keeps the format")
        try #require(await NativeEngineFixtures.wait(10) { landed })
        look()
        #expect(session.setAudioDelay(0.2))
        look()
        #expect(session.pictureFormat != nil, "read again for the sound, the film keeps its format")
        #expect(rig.asked == [24])
        session.close()
        #expect(session.pictureFormat == nil)
        look()
        #expect(rig.asked == [24, nil])
    }

    /// Real files, as they state it: the last from an MKV, whose times are rounded to a millisecond.
    @Test(arguments: [("NativeMediaMPEG4VisualSimple.mkv", nil), ("picture-times-23976.mp4", DisplayRateTrialTests.film),
                      ("picture-times-23976.mkv", DisplayRateTrialTests.film)]
        as [(String, Double?)])
    func aRealFileAsksForItsOwnRateOrNothing(name: String, rate: Double?) async throws {
        let session = VPPlaybackSession(muted: true)
        defer { session.close() }
        session.prepare(.init(stream: .nativeLocal(try NativeEngineFixtures.url(name)), autoplay: true))
        try #require(await NativeEngineFixtures.wait(10) { session.pictureFormat != nil })
        #expect(DisplayRateWish.now(isOn: true, moment(session.statedPictureRate))?.rate == rate,
                "\(String(describing: session.statedPictureRate))")
    }
}
#endif
