#if os(visionOS)
import Observation
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

/// With a leading banner, Home's top controls (Movies, TV Shows) sit where a
/// fresh open puts them: after a pushed title page is popped, and after Home
/// is removed and shown again. A stub TMDB catalog, a fixture session for the
/// services shelf and any pushed title page, and no artwork demand: nothing
/// leaves the process.
@MainActor
@Suite("Home top controls after Back", .serialized)
struct HomeTopControlsPositionTests {
    @Observable @MainActor fileprivate final class Presence { var shown = true }

    private struct Shell: View {
        let presence: Presence
        let model: DiscoverViewModel
        var body: some View {
            if presence.shown {
                NavigationStack { DiscoverView(viewModel: model) }
            } else {
                Text("Home removed")
            }
        }
    }

    private static func row(_ id: Int, _ title: String, movie: Bool = true) -> [String: Any] {
        movie ? ["id": id, "media_type": "movie", "title": title, "original_title": title, "release_date": "2024-02-27",
                 "poster_path": "/p\(id).jpg", "backdrop_path": "/b\(id).jpg", "vote_average": 8.1, "vote_count": 900]
            : ["id": id, "media_type": "tv", "name": title, "original_name": title, "first_air_date": "2021-03-02",
               "poster_path": "/p\(id).jpg", "backdrop_path": "/b\(id).jpg", "vote_average": 8.0, "vote_count": 700]
    }

    private static func harness() -> LiveCatalogHarness {
        func page(_ rows: [[String: Any]]) -> [String: Any] {
            ["page": 1, "total_pages": 1, "total_results": rows.count, "results": rows]
        }
        let movies = (0..<6).map { row(910_100 + $0, "Harbor Film \($0)") }
        let shows = (0..<6).map { row(920_100 + $0, "Harbor Show \($0)", movie: false) }
        var tmdb: [String: Any] = [
            "/3/trending/movie/week": page(movies), "/3/trending/movie/day": page(movies),
            "/3/trending/tv/week": page(shows), "/3/trending/tv/day": page(shows),
            "/3/trending/all/week": page(movies + shows),
            "/3/movie/popular": page(movies), "/3/movie/top_rated": page(movies),
            "/3/movie/now_playing": page(movies), "/3/movie/upcoming": page(movies),
            "/3/tv/popular": page(shows), "/3/tv/top_rated": page(shows)
        ]
        for (index, movie) in movies.enumerated() {
            let id = 910_100 + index
            tmdb["/3/movie/\(id)"] = movie.merging([
                "runtime": 120, "overview": "A harbor story.", "genres": [["id": 18, "name": "Drama"]],
                "external_ids": ["imdb_id": NSNull()], "credits": ["cast": []],
                "images": ["logos": [], "backdrops": [], "posters": []], "release_dates": ["results": []]
            ]) { _, new in new }
        }
        return LiveCatalogHarness(tmdb: tmdb)
    }

    private func moviesControl(_ host: SwiftUIViewDiagnosticHost.LiveHost) -> NSObject? {
        SwiftUIViewDiagnosticHost.elements(host.rootView).first {
            $0.accessibilityLabel == "Movies" && $0.accessibilityTraits.contains(.button)
        }
    }

    @Test func theTopControlsReturnToTheFreshOpenPositionAfterBackAndAfterReshowing() async throws {
        let harness = Self.harness()
        let session = harness.session()
        let state = IsolatedAppState.make()
        try await state.settingsManager.setString(key: SettingsKeys.tmdbApiKey, value: "fixture-tmdb")
        state.selectedTab = .discover
        let service = harness.tmdbService()
        let model = DiscoverViewModel(database: state.database,
                                      metadataConfigurationServiceFactory: { _ in service },
                                      metadataSession: session)
        let presence = Presence()
        let host = SwiftUIViewDiagnosticHost.LiveHost(Shell(presence: presence, model: model)
            .environment(state).environment(\.metadataSession, session)
            .environment(\.artworkDemandSuspended, true), width: 1_280, height: 900)
        defer { host.close() }

        // Fresh open, with the banner leading.
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(6)) {
            moviesControl(host) != nil && host.accessibleText().contains { $0.hasPrefix("More Info") }
                && !model.featuredBackdrops.isEmpty
        }, "Home did not open with a banner: \(host.accessibleText()) reads: \(harness.reads)")
        let fresh = await settledFrame(host)
        try #require(fresh != .null)

        // Push a title page, then Back.
        let featured = try #require(model.featuredBackdrops.first)
        state.discoverDetailRoute = DiscoverDetailRoute(preview: featured, initialAction: .none)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { moviesControl(host) == nil },
                     "the title page never covered Home")
        state.discoverDetailRoute = nil
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { moviesControl(host) != nil })
        let afterBack = await settledFrame(host)
        #expect(abs(afterBack.minY - fresh.minY) <= 1 && abs(afterBack.minX - fresh.minX) <= 1,
                "after Back: \(afterBack) vs fresh \(fresh)")

        // Remove Home and show it again.
        presence.shown = false
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { moviesControl(host) == nil })
        presence.shown = true
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { moviesControl(host) != nil })
        let reshown = await settledFrame(host)
        #expect(abs(reshown.minY - fresh.minY) <= 1 && abs(reshown.minX - fresh.minX) <= 1,
                "after reshowing: \(reshown) vs fresh \(fresh)")
        #expect(!harness.reads.isEmpty, "the stub catalog was never asked")
    }

    /// The control's frame once it has stopped moving (a return can animate).
    private func settledFrame(_ host: SwiftUIViewDiagnosticHost.LiveHost) async -> CGRect {
        var last = moviesControl(host)?.accessibilityFrame ?? .null
        _ = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(2)) {
            let now = moviesControl(host)?.accessibilityFrame ?? .null
            defer { last = now }
            return now == last && now != .null
        }
        return last
    }
}
#endif
