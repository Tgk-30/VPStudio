import SwiftUI
import Testing
import UIKit
@testable import VPStudio

#if os(visionOS)
/// Journey J34: on the Viewing sheet "Expanded Player: Choose Default Player" sat among the
/// places to watch, and the current place had its own mark, unlike the room picker's.
@MainActor
@Suite("Player Viewing journey", .serialized)
struct PlayerViewingJourneyTests {
    private typealias Policy = PlayerAppleTheaterPolicy

    @Test func choosingTheDefaultPlayerIsARowBelowThePlaces() async throws {
        let direct = Policy.viewingOffer(readiness: .compatibility, activeEngine: .ksPlayer, savedMode: .ksPlayerDirect,
            isPreparing: false, sourceAdmitsAVPlayer: true,
            canQueueNative: Policy.confirmsNativeStartup(activeEngine: .ksPlayer, route: nil, streamID: "movie"))
        try #require(direct.action == .chooseDefaultPlayer)
        var opened: [Policy.ViewingOffer.Action] = []
        let content = PlayerViewingContent(offer: direct, canOpenCinema: true, isCinemaSelected: false, isMovieWindowSelected: true,
            onPrimary: { opened.append($0) }, onSources: {}, onCinema: {}, onWindow: {}) {
                EmptyView()
            } importedEnvironmentAction: {
                PlayerViewingPlaceCard(title: "More Rooms", isCurrent: false) { PlayerViewingPlaceSymbol(systemImage: "pano") }
            }
        let host = SwiftUIViewDiagnosticHost.LiveHost(ScrollView { content.padding(16) }.environment(\.colorScheme, .dark),
                                                      width: 650, height: 1_100)
        defer { host.close() }
        let root = host.rootView
        func frames() -> [(label: String, frame: CGRect)] {
            let origin = root.accessibilityFrame.origin
            return SwiftUIViewDiagnosticHost.elements(root).map {
                ($0.accessibilityLabel ?? "", $0.accessibilityFrame.offsetBy(dx: -origin.x, dy: -origin.y))
            }
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { frames().contains { $0.label.contains("More Rooms") } })
        let all = frames()
        print("JOURNEY_VIEWING \(all.map { "\($0.label)@\(Int($0.frame.minY))" })")
        let row = try #require(all.first { $0.label.contains("Choose Default Player") }, "\(all.map(\.label))")
        let places = all.filter { element in ["Movie Window", "VPStudio Cinema", "More Rooms"].contains { element.label.contains($0) } }
        try #require(places.count == 3, "\(all.map(\.label))")
        for place in places {
            #expect(row.frame.minY > place.frame.maxY, "the default player link sits among the places: \(row.frame) vs \(place)")
        }
        #expect(!all.contains { $0.label.hasPrefix("Expanded Player") && $0.frame.height > 120 }, "still a place card")
        // The current place says so, as the room picker does.
        let window = try #require(places.first { $0.label.contains("Movie Window") })
        #expect(SwiftUIViewDiagnosticHost.elements(root).contains {
            ($0.accessibilityLabel ?? "").contains("Movie Window") && $0.accessibilityTraits.contains(.selected)
        }, "Movie Window is not marked current: \(window)")
        try #require(host.activate("\(Policy.experienceTitle): \(direct.action.title)"))
        #expect(opened == [.chooseDefaultPlayer])
    }

    /// J35: with no OpenSubtitles key, Find Subtitles says so on opening and Search is off.
    @Test func onlineSubtitleSearchSaysItNeedsAKeyOnOpening() async throws {
        func header(_ state: AppState) -> SwiftUIViewDiagnosticHost.LiveHost {
            SwiftUIViewDiagnosticHost.LiveHost(SubtitleCatalogSearchHeader(language: .constant(.preferred),
                scope: "Fixture Film", unavailableMessage: "Unavailable", provider: .openSubtitles,
                isSearching: false, isDownloading: false, search: {}).environment(state).padding(20), width: 640, height: 300)
        }
        func search(_ host: SwiftUIViewDiagnosticHost.LiveHost) -> NSObject? {
            SwiftUIViewDiagnosticHost.elements(host.rootView).first { $0.accessibilityLabel == "Search" }
        }
        let none = header(IsolatedAppState.make())
        defer { none.close() }
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(3)) {
            none.accessibleText().contains(SubtitleCatalogSearchHeader.missingKeyMessage)
        }, "\(none.accessibleText())")
        #expect(search(none)?.accessibilityTraits.contains(.notEnabled) == true, "Search is live with no key")

        let keyed = IsolatedAppState.make()
        try await keyed.settingsManager.setString(key: SettingsKeys.openSubtitlesApiKey, value: "fixture-not-a-key")
        let ready = header(keyed)
        defer { ready.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(3)) { search(ready) != nil })
        try await Task.sleep(for: .milliseconds(400))
        #expect(!ready.accessibleText().contains(SubtitleCatalogSearchHeader.missingKeyMessage), "\(ready.accessibleText())")
        #expect(search(ready)?.accessibilityTraits.contains(.notEnabled) == false)
    }

    /// J32: the dock names the subtitle language as the picker's track does ("Français"),
    /// and the pause screen's Resume is the app's white primary button, not coral.
    @Test func theDockSubtitleNameAndThePauseScreenResume() async throws {
        let locale = Locale(identifier: "en_US")
        let french = PlayerSubtitleSelectionPresentation.semanticTrack(.init(name: "Français", language: "fra"), .embedded)
        #expect(french.dockCaption(locale: locale) == "Français")
        let english = PlayerSubtitleSelectionPresentation.semanticTrack(.init(name: "Signs & Songs", language: "eng"), .loaded)
        #expect(english.dockCaption(locale: locale) == "English")

        let reveal = PlayerPauseScreenReveal()
        await reveal.settle(interacting: false, delay: .zero)
        let content = PlayerPauseScreenContent(title: "Fixture Film", coordinate: nil, episodeTitle: nil,
            details: nil, episode: nil, elapsed: 600, duration: 6_000)
        let renderer = ImageRenderer(content: ZStack {
            Color.black
            PlayerPauseScreen(content: content, topInset: 0, bottomInset: 120, isInteracting: false,
                motionAnimationsEnabled: false, reveal: reveal) {}
        }.frame(width: 960, height: 540).environment(\.colorScheme, .dark))
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try #require(CGContext(data: &data, width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        var coral = 0, white = 0
        for i in stride(from: 0, to: data.count, by: 4) {
            let (r, g, b) = (Int(data[i]), Int(data[i + 1]), Int(data[i + 2]))
            if r > 190 && g < 130 && b < 130 { coral += 1 }
            if r > 225 && g > 225 && b > 225 { white += 1 }
        }
        #expect(coral < 50, "the pause screen still draws a coral button: \(coral) px")
        #expect(white > 2_000, "no white primary Resume: \(white) px")
    }

    @Test func theCurrentPlaceUsesTheRoomPickersMark() throws {
        func render(_ current: Bool) throws -> UIImage {
            try #require(ImageRenderer(content: PlayerViewingPlaceCard(title: "Movie Window", isCurrent: current) {
                PlayerViewingPlaceSymbol(systemImage: "rectangle")
            }.frame(width: 260).environment(\.colorScheme, .dark)).uiImage)
        }
        let chip = try #require(EnvironmentPreviewCardStatus.current.chip)
        #expect(chip.title == "Current" && chip.systemImage == "checkmark.circle.fill")
        #expect(try render(true).pngData() != render(false).pngData(), "the current place looks like any other")
    }
}
#endif
