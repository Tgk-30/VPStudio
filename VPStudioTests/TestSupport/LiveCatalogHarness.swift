#if os(visionOS)
import Foundation
import Testing
@testable import VPStudio

/// One session answering both public APIs by host, shaped like their
/// documented replies. Unknown requests get each API's own "not found".
final class LiveCatalogHarness: @unchecked Sendable {
    private let lock = NSLock()
    private var paths: [String] = []
    private let tmdb: [String: Any]
    private let omdb: [String: Any]
    private let omdbSearch: [[String: String]]
    var reads: [String] { lock.withLock { paths } }

    /// `tmdb` keys are request paths (`/3/movie/1`); `omdb` keys are
    /// `i` values, with `/season/N` appended for a season request.
    init(tmdb: [String: Any] = [:], omdb: [String: Any] = [:], omdbSearch: [[String: String]] = []) {
        self.tmdb = tmdb
        self.omdb = omdb
        self.omdbSearch = omdbSearch
    }

    func session() -> URLSession { URLProtocolHarness.makeSession(handler: respond) }

    private func respond(_ request: URLRequest) throws -> (HTTPURLResponse, Data) {
        let url = try #require(request.url)
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func param(_ name: String) -> String? { query.first { $0.name == name }?.value }
        let payload: Any
        var status = 200
        if url.host == "api.themoviedb.org" {
            lock.withLock { paths.append(url.path) }
            if let body = tmdb[url.path] {
                payload = body
            } else {
                status = 404
                payload = ["success": false, "status_code": 34,
                           "status_message": "The resource you requested could not be found."]
            }
        } else {
            let key = (param("i") ?? param("s").map { "search:" + $0 } ?? param("t").map { "title:" + $0 } ?? "")
                + (param("Season").map { "/season/" + $0 } ?? "")
            lock.withLock { paths.append(key) }
            if param("s") != nil, !omdbSearch.isEmpty {
                payload = ["Search": omdbSearch, "totalResults": "\(omdbSearch.count)", "Response": "True"]
            } else if let body = omdb[key] {
                payload = body
            } else {
                payload = ["Response": "False", "Error": "Incorrect IMDb ID."]
            }
        }
        return (try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)),
                try JSONSerialization.data(withJSONObject: payload))
    }

    func omdbService() -> OMDbService { OMDbService(apiKey: "fixture", session: session()) }
    func tmdbService() -> TMDBService { TMDBService(apiKey: "fixture", session: session()) }
    func composite() -> CompositeMetadataProvider {
        CompositeMetadataProvider(omdbProvider: omdbService(), tmdbProvider: tmdbService())
    }
}
#endif
