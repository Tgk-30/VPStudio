import SwiftUI
import Testing
import UIKit
@testable import VPStudio

#if os(visionOS)
/// Detail-page playback controls while another video is open.
@MainActor
@Suite("Detail page with another video open", .serialized)
struct DetailNavigationBehaviourTests {
    /// While another video is playing, Play and a version's Play say so and
    /// start nothing: no link is resolved and the open player is kept.
    @Test func playingAnotherTitleWhileAVideoIsOpenOnlySaysSo() async throws {
        let database = try DatabaseManager(inMemoryNamed: "detail-active-session-\(UUID().uuidString)")
        try await database.migrate()
        let state = AppState(database: database, secretStore: TestSecretStore())
        // Only a session value: nothing is played.
        state.activePlayerSession = PlayerSessionRequest(stream: Fixtures.stream(), mediaTitle: "Already Playing",
                                                         mediaId: "tt-already-playing", episodeId: nil)
        let torrent = Fixtures.torrent(hash: "active-session-hash", title: "Active.Session.Movie.1080p", cached: true)
        let indexer = StubIndexerManager()
        await indexer.setSearchResults([torrent])
        let debrid = StubDebridManager()
        // Even if a guard regressed, no stream could open.
        await debrid.failResolution(with: URLError(.cannotConnectToHost))
        let viewModel = DetailViewModel(appState: state, indexerManager: indexer,
                                        debridManager: debrid, downloadManager: StubDownloadManager())
        let item = MediaItem(id: "tt7654325", type: .movie, title: "Second Movie")
        viewModel.mediaItem = item
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            DetailView(preview: MediaPreview(id: item.id, type: .movie, title: item.title),
                       initialViewModel: viewModel, disablesAutomaticLoading: true)
        }.environment(state), width: 1_100, height: 1_600)
        defer { host.close() }
        await viewModel.searchTorrents()
        let toast = DetailPresentationPolicy.activeSessionToastText
        func toastShown() -> Bool { (host.accessibleText() + host.presentedText()).contains(toast) }
        func waitFor(_ timeout: Duration, _ condition: () -> Bool) async throws -> Bool {
            let deadline = ContinuousClock.now + timeout
            while !condition() {
                guard ContinuousClock.now < deadline else { return false }
                try await Task.sleep(for: .milliseconds(50))
            }
            return true
        }

        var primary: NSObject?
        _ = try await waitFor(.seconds(3)) {
            primary = SwiftUIViewDiagnosticHost.elements(host.rootView).first { $0.accessibilityLabel == "Play" }
            return primary != nil
        }
        #expect(!toastShown(), "the toast showed before anything was played")
        #expect(primary?.accessibilityActivate() == true, "\(host.accessibleText())")
        #expect(try await waitFor(.seconds(2), toastShown), "\(host.accessibleText())")
        let afterPrimary = await debrid.lastResolvedHash
        #expect(afterPrimary == nil, "Play resolved a link while a video was open")
        // The toast goes away on its own (2.5 s); the version row must bring it back by itself.
        #expect(try await waitFor(.seconds(5)) { !toastShown() }, "the toast never went away")

        // The versions list opens in a sheet.
        #expect(host.activate("Sources"), "\(host.accessibleText())")
        var choseVersion = false
        for _ in 0..<20 where !choseVersion {
            try await Task.sleep(for: .milliseconds(150))
            choseVersion = host.activatePresented("Play")
        }
        #expect(choseVersion, "no version row: \(host.presentedText())")
        #expect(try await waitFor(.seconds(2), toastShown),
                "the version row didn't say a video is playing: \(host.accessibleText()) \(host.presentedText())")

        let resolved = await debrid.lastResolvedHash
        let session = state.activePlayerSession?.mediaId
        #expect(resolved == nil, "a link was resolved while a video was open")
        #expect(session == "tt-already-playing")
    }
}
#endif
