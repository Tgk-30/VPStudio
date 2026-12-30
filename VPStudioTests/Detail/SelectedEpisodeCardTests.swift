import SwiftUI
import Testing
import UIKit
@testable import VPStudio

#if os(visionOS)
/// Journey J49: a selected episode showed two Play buttons, one in the title heading and one in
/// the Episodes panel. The panel's selected-episode card (the component the series page builds
/// with `showsPlay: false`, mounted on its own here, not the whole series page) keeps the
/// episode's title and facts and Sources, without a second Play. A found episode's card, which
/// the heading does not play, keeps its Play.
@MainActor
@Suite("Selected episode card", .serialized)
struct SelectedEpisodeCardTests {
    private func mount(showsPlay: Bool, largest: Bool) -> SwiftUIViewDiagnosticHost.LiveHost {
        let episode = Episode(id: "j49", mediaId: "series", seasonNumber: 1, episodeNumber: 1, title: "Good News About Hell")
        return SwiftUIViewDiagnosticHost.LiveHost(
            DetailEpisodeGuideActions(episode: episode, resumeTime: nil, isWatched: false, isDownloaded: false,
                isOpening: false, showsEpisodeContext: true, accessibilityNamespace: "detail.episodes.selected",
                showsPlay: showsPlay, onPlay: {}, onSources: {})
                .frame(width: 1_100)
                .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large),
            width: 1_180, height: 700)
    }

    private func buttons(_ host: SwiftUIViewDiagnosticHost.LiveHost) -> [String] {
        SwiftUIViewDiagnosticHost.elements(host.rootView)
            .filter { $0.accessibilityTraits.contains(.button) }
            .compactMap(\.accessibilityLabel)
    }

    @Test(arguments: [false, true])
    func thePanelsSelectedEpisodeHasNoSecondPlay(largest: Bool) async throws {
        let host = mount(showsPlay: false, largest: largest)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(3)) { buttons(host).contains("Sources") },
                     "\(host.accessibleText())")
        let text = host.accessibleText()
        #expect(text.contains { $0.contains("Good News About Hell") && $0.contains("Episode 1") }, "\(text)")
        #expect(!buttons(host).contains { $0.hasPrefix("Play") || $0.hasPrefix("Resume") || $0.hasPrefix("Replay") },
                "a second Play: \(buttons(host))")
    }

    @Test func aFoundEpisodesCardKeepsItsPlay() async throws {
        let host = mount(showsPlay: true, largest: false)
        defer { host.close() }
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(3)) {
            buttons(host).contains { $0.hasPrefix("Play") }
        }, "\(buttons(host))")
    }
}
#endif
