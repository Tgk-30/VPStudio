import Foundation
import Testing
@testable import VPStudio

private final class CalendarURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var requests: [String: [URLRequest]] = [:]
    static func reset(_ id: String) { lock.lock(); defer { lock.unlock() }; requests[id] = [] }
    static func recorded(_ id: String) -> [URLRequest] { lock.lock(); defer { lock.unlock() }; return requests[id] ?? [] }
    static func remove(_ id: String) { lock.lock(); defer { lock.unlock() }; requests[id] = nil }
    override class func canInit(with request: URLRequest) -> Bool { request.value(forHTTPHeaderField: "X-Calendar-Test") != nil }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let id = request.value(forHTTPHeaderField: "X-Calendar-Test"), let url = request.url else { return }
        Self.lock.lock(); Self.requests[id, default: []].append(request); Self.lock.unlock()
        let body = #"{"page":1,"total_pages":1,"total_results":7,"results":[{"id":1,"title":"Exact date","release_date":"2026-10-23","vote_average":9.5},{"id":2,"title":"Missing date"},{"id":3,"title":"Year only","release_date":"2026"},{"id":4,"title":"Normalized invalid","release_date":"2026-02-30"},{"id":5,"title":"Wrong media type","media_type":"tv","release_date":"2026-10-23"},{"id":0,"title":"Invalid identity","release_date":"2026-10-23"},{"id":6,"title":"No inference","first_air_date":"2026-10-23"}]}"#
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Suite("TMDB exact release-date contract")
struct CalendarTMDBTests {
    @Test(arguments: CalendarMovieRelease.Source.allCases)
    func requestsRealCatalogDatesAndRejectsYearFallbacks(_ source: CalendarMovieRelease.Source) async throws {
        let id = UUID().uuidString
        CalendarURLProtocol.reset(id)
        defer { CalendarURLProtocol.remove(id) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CalendarURLProtocol.self]
        configuration.httpAdditionalHeaders = ["X-Calendar-Test": id]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let provider = TMDBService(apiKey: "calendar-fixture-not-a-credential", session: session)
        let result = try await provider.getCalendarMovieReleases(source: source)
        #expect(provider.supportsReleaseCalendar)
        #expect(result.count == 1)
        #expect(result.first?.media.id == "movie-tmdb-1")
        #expect(result.first?.media.imdbRating == nil)
        #expect(result.first?.date.rawValue == "2026-10-23")
        #expect(result.first?.source == source)
        let request = try #require(CalendarURLProtocol.recorded(id).first)
        #expect(request.url?.host == "api.themoviedb.org")
        #expect(request.url?.path == "/3/movie/\(source.rawValue)")
        let params = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems
        #expect(params?.first { $0.name == "page" }?.value == "1")
        #expect(params?.first { $0.name == "language" }?.value == "en-US")
    }
}
