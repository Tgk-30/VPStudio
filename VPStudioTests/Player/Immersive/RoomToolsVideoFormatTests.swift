#if os(visionOS)
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

/// J52 (batch 51): in a room, Room Tools offers Video Format with the
/// window's own choices (`PlayerFormatChoice`) on the same picture
/// presentation, so a room choice and the window's row cannot disagree.
@MainActor
@Suite("Room Tools video format", .timeLimit(.minutes(3)))
struct RoomToolsVideoFormatTests {
    private let name = "Harbor.2009.3D.HSBS.1080p.BluRay.x264.mkv"

    @Test func theRoomPanelOffersVideoFormatAndChoosing2DMakesTheRoomScreenOnePicture() async throws {
        let app = IsolatedAppState.make()
        let domain = "room-video-format-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let session = VPPlaybackSession(muted: true)
        defer { session.shutdown() }
        let picture = PlayerPicturePresentation(defaults: defaults)
        picture.adopt(session, name: name)
        let detected = try #require(picture.format)
        #expect(detected.eyes == .sideBySide, "precondition: a side-by-side file")
        #expect(detected.packing(name: name)?.arrangement == .sideBySide)

        let panel = ImmersiveRoomToolsPanel(showsScreenSizeControl: false, showsCinemaSeatControl: false,
            rateLabel: "1×", picture: picture, onBack: {}, onSelect: { _ in }).environment(app)
        let host = SwiftUIViewDiagnosticHost.LiveHost(panel, width: 640, height: 900)
        defer { host.close() }

        let listed = await SwiftUIViewDiagnosticHost.waitUntil {
            host.accessibleText().contains("Video Format: Auto · 3D · Side by Side")
        }
        try #require(listed, "\(host.accessibleText())")
        try #require(host.activate("Video Format"))
        // Every choice is on the page at once: the last row is not under a fold.
        let opened = await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains("Not 3D") }
        try #require(opened, "\(host.accessibleText())")
        #expect(host.accessibleText().contains("Projection"), "the first group no longer repeats Video Format")

        // J53: 2D is one eye's picture, not the raw packed frame.
        try #require(host.activate("2D"))
        let twoD = await SwiftUIViewDiagnosticHost.waitUntil { picture.format?.eyes == .twoD }
        #expect(twoD)
        let single = try #require(picture.format?.packing(name: name))
        #expect(single.singleEye && single.arrangement == .sideBySide, "the left eye shown to both eyes")
        // The window's Viewing › Video Format row reads the same value.
        #expect(picture.format?.summary == "2D")

        try #require(host.activate("Not 3D"))
        let flat = await SwiftUIViewDiagnosticHost.waitUntil { picture.format?.eyes == .mono }
        #expect(flat)
        #expect(picture.format?.packing(name: name) == nil, "Not 3D draws the whole frame as it is")
        #expect(picture.format?.summary == "Not 3D")

        try #require(host.activate("Auto · Side by Side"))
        let restored = await SwiftUIViewDiagnosticHost.waitUntil { picture.format?.eyeChoice == nil }
        #expect(restored)
        #expect(picture.format?.packing(name: name)?.arrangement == .sideBySide, "back to two eyes")

        try #require(host.activate("Back to Room Tools"))
        let back = await SwiftUIViewDiagnosticHost.waitUntil {
            host.accessibleText().contains("Video Format: Auto · 3D · Side by Side")
        }
        #expect(back, "\(host.accessibleText())")
    }

    /// Candidate 81 showed three of the five sliders in a fixed 260 pt page. At the standard
    /// text size all five show; at the largest the page stops at what the room leaves and scrolls.
    /// The real panel, in a view as wide as the room's (640 pt), in a room that leaves 656 pt.
    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func theScreenPageIsAsTallAsItsFiveSlidersUpToTheRoomsLimit(size: DynamicTypeSize) async throws {
        let domain = "room-screen-page-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let picture = PlayerPicturePresentation(defaults: defaults)
        picture.screen.activate(try #require(RoomScreenPreferences.Room(type: .hdriSkybox, assetID: "sky")))
        let panel = ImmersiveRoomToolsPanel(showsScreenSizeControl: false, showsCinemaSeatControl: false,
            rateLabel: "1×", picture: picture, onBack: {}, onSelect: { _ in })
            .environment(IsolatedAppState.make()).environment(\.dynamicTypeSize, size)
            .environment(\.roomPanelHeight, 656)
        let host = SwiftUIViewDiagnosticHost.LiveHost(panel, width: 640, height: 900)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains("Screen") }, "\(host.accessibleText())")
        try #require(host.activate("Screen"))
        func frame(_ name: String) -> CGRect? {
            SwiftUIViewDiagnosticHost.elements(host.rootView).first { $0.accessibilityLabel == name }?.accessibilityFrame
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { frame("Size") != nil }, "\(host.accessibleText())")
        func page() -> CGFloat? {
            func scroll(_ view: UIView) -> UIScrollView? { view as? UIScrollView ?? view.subviews.lazy.compactMap(scroll).first }
            return scroll(host.rootView)?.bounds.height
        }
        try await Task.sleep(for: .milliseconds(300))
        let height = try #require(page()), top = try #require(frame("Size"))
        print("ROOM_SCREEN_PAGE \(size) height=\(height) size=\(top) curve=\(String(describing: frame("Curve")))")
        // 656 less the panel's padding (36), the header (at least 60) and the gap (12).
        #expect(height <= 548.5 && height > 260)
        if size == .large {
            let curve = try #require(frame("Curve"), "Curve is not on the page: \(host.accessibleText())")
            let bottom = host.rootView.accessibilityFrame.maxY
            #expect(curve.minY > top.minY && curve.maxY <= bottom, "Curve at \(curve) is outside the room's view")
        }
        #expect(page() == height, "the page is still changing height")
    }

    @Test func thereIsNoRowWithoutAVPStudioPlayerFormat() {
        #expect(!ImmersiveRoomToolsPanel.offersVideoFormat(nil, hasAppState: true))
        #expect(!ImmersiveRoomToolsPanel.offersVideoFormat(PlayerPicturePresentation(), hasAppState: true),
                "Apple's player leaves the format empty")
    }

    @Test func theSummaryNamesTheChoiceOrAuto() {
        var format = PlayerPictureFormat(name: name, container: nil, stereo: nil, baseView: false)
        #expect(format.summary == "Auto · 3D · Side by Side")
        format.eyeChoice = .twoD
        #expect(format.summary == "2D")
        format.eyeChoice = .mono
        #expect(format.summary == "Not 3D")
        let flat = PlayerPictureFormat(name: "Example.mkv", container: nil, stereo: nil, baseView: false)
        #expect(flat.summary == "Auto · 2D")
        format.eyeChoice = .overUnder
        format.projectionChoice = .half
        #expect(format.summary == "3D · Over Under · 180°")
        let base = PlayerPictureFormat(name: name, container: nil, stereo: nil, baseView: true)
        #expect(base.summary == "Auto · 2D")
    }
}
#endif
