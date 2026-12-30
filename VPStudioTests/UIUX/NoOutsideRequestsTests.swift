import CoreGraphics
import Foundation
import SwiftUI
import Testing
import UIKit
import os
@testable import VPStudio

/// A URL protocol transport for mounted screens: every request is answered
/// here with an empty JSON body and its host and path recorded (never a query).
final class NoNetworkHarness: URLProtocol {
    private static let log = OSAllocatedUnfairLock(initialState: [(host: String, path: String)]())

    static var count: Int { log.withLock { $0.count } }
    static func requests(since start: Int) -> [(host: String, path: String)] {
        log.withLock { Array($0.dropFirst(start)) }
    }

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [NoNetworkHarness.self]
        return URLSession(configuration: configuration)
    }

    /// Artwork for mounted screens: a blank local image, never the image CDN.
    static func artworkPool() -> SecureArtworkRequestPool {
        SecureArtworkRequestPool(cache: .shared, load: { _ in
            let context = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            guard let image = context?.makeImage() else { throw URLError(.cannotDecodeContentData) }
            return image
        })
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url ?? URL(fileURLWithPath: "/")
        Self.log.withLock { $0.append((url.host() ?? "", url.path())) }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let body = url.path().contains("/trending")
            ? #"{"page":1,"total_pages":1,"total_results":1,"results":[{"id":9601,"media_type":"movie","title":"Fixture One","release_date":"2026-01-01","poster_path":"/no-outside-poster.jpg","backdrop_path":"/no-outside-backdrop.jpg","vote_average":7.0}]}"#
            : #"{"results":[],"page":1,"total_pages":0,"total_results":0}"#
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Standing rule: no test contacts a live provider. The test process refuses
/// any request on the app's gated sessions that has no injected transport.
@MainActor
@Suite("No outside requests in tests", .serialized)
struct NoOutsideRequestsTests {
    @Test func aGatedSessionWithoutATransportIsRefusedBeforeSending() async throws {
        // Which launch variable armed it (the shared run's bridge sets VP_BUNDLE).
        print("VPSTUDIO_TEST_NETWORK_GUARD armed via=\(TestNetworkGuard.armedVia ?? "nothing")")
        #expect(TestNetworkGuard.armedVia != nil, "No test-runner variable in this process's environment.")
        #expect(TestNetworkGuard.isArmed, "The test process arms the guard on its own.")
        let before = TestNetworkGuard.refusedHosts.count
        let session = URLSession(configuration: URLSessionConfiguration.ephemeral.gated(.metadata))
        defer { session.invalidateAndCancel() }
        // A documentation address (TEST-NET-3): unreachable even if the guard failed.
        let url = try #require(URL(string: "https://203.0.113.9/no-outside-requests"))
        do {
            _ = try await session.data(from: url)
            Issue.record("The guard should have refused the request")
        } catch let error as URLError {
            #expect(error.code == .notConnectedToInternet)
        }
        #expect(Array(TestNetworkGuard.refusedHosts.dropFirst(before)) == ["203.0.113.9"])

        // An injected transport is a harness: the request reaches it, not the guard.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [NoNetworkHarness.self]
        let harnessed = URLSession(configuration: configuration.gated(.metadata))
        defer { harnessed.invalidateAndCancel() }
        let start = NoNetworkHarness.count
        _ = try await harnessed.data(from: url)
        #expect(NoNetworkHarness.requests(since: start).map(\.host) == ["203.0.113.9"])
        #expect(TestNetworkGuard.refusedHosts.count == before + 1)
    }

    /// A title page built on an injected catalog never builds its own cast client.
    @Test func castComesFromThePagesCatalogNeverFromTheSavedKey() async throws {
        let database = try DatabaseManager(inMemoryNamed: "people-\(UUID().uuidString)")
        try await database.migrate()
        let state = AppState(database: database, secretStore: TestSecretStore())
        let tmdb = MetadataProviderConfiguration(tmdbApiKey: "fixture-not-a-key")
        // An injected detail-only stub has no people support: no cast, no client.
        let injected = DetailViewModel(appState: state, metadataConfigurationProviderFactory: { _ in
            UnconfiguredDetailMetadataProvider()
        })
        #expect(injected.peopleCatalog(for: tmdb) == nil)
        // The app's own page keeps a TMDB people catalog.
        let standard = DetailViewModel(appState: state, metadataSession: NoNetworkHarness.session())
        #expect(standard.peopleCatalog(for: tmdb)?.supportsTitlePeople == true)
    }

    /// The page asks for its people catalog on every redraw. The same settings get the
    /// same catalog; a changed key gets a new one, and so does going back to the old key.
    @Test func thePagesPeopleCatalogIsBuiltOncePerConfiguration() async throws {
        let database = try DatabaseManager(inMemoryNamed: "people-kept-\(UUID().uuidString)")
        try await database.migrate()
        let state = AppState(database: database, secretStore: TestSecretStore())
        let built = OSAllocatedUnfairLock(initialState: [String]())
        let page = DetailViewModel(appState: state, metadataConfigurationProviderFactory: { configuration in
            built.withLock { $0.append(configuration.tmdbApiKey ?? "none") }
            return UnconfiguredDetailMetadataProvider()
        })
        let first = MetadataProviderConfiguration(tmdbApiKey: "fixture-one")
        let second = MetadataProviderConfiguration(tmdbApiKey: "fixture-two")
        let start = built.withLock { $0.count }
        for _ in 0..<5 { _ = page.peopleCatalog(for: first) }
        #expect(built.withLock { Array($0.dropFirst(start)) } == ["fixture-one"])
        for _ in 0..<5 { _ = page.peopleCatalog(for: second) }
        #expect(built.withLock { Array($0.dropFirst(start)) } == ["fixture-one", "fixture-two"])
        _ = page.peopleCatalog(for: first)
        #expect(built.withLock { $0.count } == start + 3)
    }

    private func image() throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: 64, height: 36, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.3, blue: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 36))
        return try #require(context.makeImage())
    }

    @Test func homeWithASavedKeyAndAPushedTitlePageSendNothingOutside() async throws {
        let refusedBefore = TestNetworkGuard.refusedHosts.count
        let start = NoNetworkHarness.count
        let database = try DatabaseManager(inMemoryNamed: "no-outside-\(UUID().uuidString)")
        try await database.migrate()
        let state = AppState(database: database, secretStore: TestSecretStore())
        try await state.settingsManager.setString(key: SettingsKeys.tmdbApiKey, value: "fixture-not-a-key")
        let session = NoNetworkHarness.session()
        // The default catalog wiring, not a stub, so the real providers run.
        let model = DiscoverViewModel(metadataSession: session)
        let bitmap = try image()
        final class Seen: @unchecked Sendable {
            private let lock = NSLock(); private var urls: [URL] = []
            func add(_ url: URL) { lock.withLock { urls.append(url) } }
            var count: Int { lock.withLock { urls.count } }
        }
        let artwork = Seen()
        let pool = SecureArtworkRequestPool(cache: .shared, load: { request in artwork.add(request.url); return bitmap })
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            NavigationStack { DiscoverView(viewModel: model) }
                .environment(state)
                .environment(\.metadataSession, session)
                .environment(\.secureArtworkRequestPool, pool),
            width: 1_280, height: 720)
        defer { host.close() }

        func paths() -> [String] {
            NoNetworkHarness.requests(since: start).filter { $0.host == "api.themoviedb.org" }.map(\.path)
        }
        // Home's catalog reaches the harness.
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(8)) {
            paths().contains { $0.contains("/trending") }
        }, "harness saw: \(paths())")
        // The services shelf only loads once it is on screen in an active scene,
        // which this host doesn't give it (candidate 42), so load it directly:
        // its own TMDB client must also be on the harness.
        let browser = try #require(model.serviceBrowser, "a TMDB key gives Home a services shelf")
        await browser.load(.services)
        #expect(paths().contains { $0.contains("/watch/providers") }, "harness saw: \(paths())")

        state.discoverDetailRoute = DiscoverDetailRoute(
            preview: MediaPreview(id: "movie-tmdb-9603", type: .movie, title: "Fixture Title", year: 2026,
                                  posterPath: nil, backdropPath: nil, tmdbId: 9_603),
            initialAction: .none)
        // The pushed title page asks the harness for its detail.
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(8)) {
            paths().contains { $0.contains("/movie/9603") }
        }, "harness saw: \(paths())")
        try await Task.sleep(for: .seconds(1))

        let refused = Array(TestNetworkGuard.refusedHosts.dropFirst(refusedBefore))
        #expect(refused.isEmpty, "requests that would have left the test process: \(refused)")
        #expect(!refused.contains("api.themoviedb.org") && !refused.contains("image.tmdb.org"))
        // Artwork was asked for, and only through the injected pool.
        #expect(artwork.count > 0, "the fixture's poster or backdrop was never requested")
    }
}
