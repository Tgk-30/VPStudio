import Foundation
import Testing
@testable import VPStudio

/// A Stremio add-on lists titles; a release word such as "3D" means nothing
/// to it, so a tagged query (the 3D toggle's extra search) makes no request.
@Suite("Stremio ignores a tagged query", .serialized)
struct StremioTaggedQueryTests {
    private final class Requests: @unchecked Sendable {
        private let lock = NSLock()
        private var paths: [String] = []
        func add(_ path: String) { lock.lock(); paths.append(path); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return paths }
    }

    @Test func aTaggedQueryMakesNoRequestWhileThePlainOneDoes() async throws {
        let requests = Requests()
        let session = URLProtocolHarness.makeSession { request in
            let url = try #require(request.url)
            requests.add(url.path)
            let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (response, Data(#"{"streams":[]}"#.utf8))
        }
        let indexer = StremioIndexer(name: "Stremio", baseURL: "https://addon.example", endpointPath: "/manifest.json",
                                     session: session)
        let movie = PlaybackSourceQuery(imdbID: "tt0499549", type: .movie, season: nil, episode: nil, title: "Harbor", year: 2009)
        let tagged = ThreeDReleaseSearchPolicy.query(for: movie)
        #expect(tagged.searchTag != nil)

        let none = try await indexer.sources(for: tagged)
        #expect(none.isEmpty)
        #expect(requests.all.isEmpty, "a tagged query was sent: \(requests.all)")

        // The same indexer and transport do answer the plain query.
        _ = try await indexer.sources(for: movie)
        #expect(!requests.all.isEmpty, "the stub saw no request for the plain query either")
    }
}
