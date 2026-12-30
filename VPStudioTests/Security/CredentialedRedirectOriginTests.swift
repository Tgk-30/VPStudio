import Foundation
import Synchronization
import Testing
@testable import VPStudio

/// A request that carries a key, a token or a password stays on the scheme,
/// host and port it was made for, at every redirect and at the final answer.
/// Every host is an address literal, so nothing is looked up, and every answer
/// comes from the recording double, so nothing is sent.
@Suite("Credentialed requests stay on their origin")
struct CredentialedRedirectOriginTests {
    private static let host = "93.184.216.34"
    private static let elsewhere = ["https://\(host):8443/api", "http://\(host)/api", "http://\(host):443/api",
                                    "https://93.184.216.35/api"]
    private static let sameOrigin = ["https://\(host)/moved", "https://\(host):443/api", "HTTPS://\(host)/api"]

    private static func indexerRequests() throws -> [URLRequest] {
        var header = URLRequest(url: try #require(URL(string: "https://\(host)/api?t=caps")))
        header.setValue("fixture", forHTTPHeaderField: "X-Api-Key")
        return [header, URLRequest(url: try #require(URL(string: "https://\(host)/api?t=caps&apikey=fixture")))]
    }

    private static func subtitleRequests() throws -> [URLRequest] {
        let url = try #require(URL(string: "https://\(host)/api/v1/login"))
        var key = URLRequest(url: url), token = URLRequest(url: url), body = URLRequest(url: url)
        key.setValue("fixture", forHTTPHeaderField: "Api-Key")
        token.setValue("Bearer fixture", forHTTPHeaderField: "Authorization")
        body.httpMethod = "POST"
        body.httpBody = Data(#"{"username":"viewer","password":"fixture"}"#.utf8)
        return [key, token, body]
    }

    @Test(arguments: elsewhere)
    func anIndexerKeyDoesNotFollowToAnotherOrigin(address: String) throws {
        let url = try #require(URL(string: address))
        for request in try Self.indexerRequests() {
            #expect(!IndexerRedirectPolicy.allowsRedirect(from: request, to: URLRequest(url: url)))
            #expect(!IndexerRedirectPolicy.permitsFinalResponse(for: request, responseURL: url))
        }
    }

    /// Two services on one machine are two origins, also on this device.
    @Test(arguments: ["http://localhost:8080/api", "https://localhost:9696/api"])
    func anIndexerKeyDoesNotFollowToAnotherLocalService(address: String) throws {
        var request = URLRequest(url: try #require(URL(string: "http://localhost:9696/api")))
        request.setValue("fixture", forHTTPHeaderField: "X-Api-Key")
        #expect(!IndexerRedirectPolicy.permitsFinalResponse(for: request, responseURL: URL(string: address)))
    }

    @Test(arguments: elsewhere)
    func aSubtitleSignInDoesNotFollowToAnotherOrigin(address: String) throws {
        let url = try #require(URL(string: address))
        for request in try Self.subtitleRequests() {
            #expect(!OpenSubtitlesRedirectPolicy.allowsRedirect(from: request, to: URLRequest(url: url)))
            #expect(!OpenSubtitlesRedirectPolicy.permitsFinalResponse(for: request, responseURL: url))
        }
    }

    /// The written-out default port and a moved path are still the same place.
    @Test(arguments: sameOrigin)
    func aCanonicalRedirectOnTheSameOriginStillWorks(address: String) throws {
        let url = try #require(URL(string: address))
        for request in try Self.indexerRequests() {
            #expect(IndexerRedirectPolicy.allowsRedirect(from: request, to: URLRequest(url: url)))
        }
        for request in try Self.subtitleRequests() {
            #expect(OpenSubtitlesRedirectPolicy.allowsRedirect(from: request, to: URLRequest(url: url)))
        }
    }

    /// Public catalogues and issued file links move between hosts. They carry
    /// nothing to protect and go on working, but never into a private network.
    @Test func aRequestWithoutACredentialMayMoveToAnotherPublicHost() throws {
        let request = URLRequest(url: try #require(URL(string: "https://\(Self.host)/file.srt")))
        let mirror = try #require(URL(string: "https://93.184.216.35:8443/file.srt"))
        let inside = try #require(URL(string: "https://192.168.1.1/file.srt"))
        #expect(IndexerRedirectPolicy.permitsFinalResponse(for: request, responseURL: mirror))
        #expect(OpenSubtitlesRedirectPolicy.permitsFinalResponse(for: request, responseURL: mirror))
        #expect(!IndexerRedirectPolicy.permitsFinalResponse(for: request, responseURL: inside))
        #expect(!OpenSubtitlesRedirectPolicy.permitsFinalResponse(for: request, responseURL: inside))
    }

    @Test func anIndexerAnswerFromAnotherPortIsNotRead() async throws {
        let other = try #require(URL(string: "https://\(Self.host):8443/api"))
        let session = URLProtocolHarness.makeSession { _ in
            (try #require(HTTPURLResponse(url: other, statusCode: 200, httpVersion: nil, headerFields: nil)), Data("<rss/>".utf8))
        }
        for request in try Self.indexerRequests() {
            await #expect(throws: IndexerRequestError.blockedRedirect(other)) {
                _ = try await IndexerRequestLimiter(minimumRequestInterval: 0.001, maximumAttempts: 1)
                    .data(for: request, session: session)
            }
        }
    }

    @Test func aSubtitleSignInAnswerFromAnotherPortIsNotRead() async throws {
        let other = try #require(URL(string: "https://\(Self.host):8443/api/v1/login"))
        let session = URLProtocolHarness.makeSession { _ in
            (try #require(HTTPURLResponse(url: other, statusCode: 200, httpVersion: nil, headerFields: nil)),
             Data(#"{"token":"from-elsewhere"}"#.utf8))
        }
        let service = OpenSubtitlesService(apiKey: "fixture", session: session, baseURL: "https://\(Self.host)/api/v1")
        await #expect(throws: (any Error).self) { _ = try await service.login(username: "viewer", password: "fixture") }
    }

    /// The service hands out a link on another host. The film's subtitle comes
    /// from there, and neither the key nor the token goes with the request.
    @Test func theFileComesFromTheDeliveryHostWithoutTheCredential() async throws {
        let seen = Mutex([URLRequest]())
        let mirror = try #require(URL(string: "https://93.184.216.36/file.srt"))
        let session = URLProtocolHarness.makeSession { request in
            seen.withLock { $0.append(request) }
            let url = try #require(request.url)
            let body = switch url.lastPathComponent {
            case "login": #"{"token":"fixture-token"}"#
            case "download": #"{"link":"https://93.184.216.35/file.srt"}"#
            default: "1\n00:00:01,000 --> 00:00:02,000\nHarbor\n"
            }
            let answers = url.host == "93.184.216.35" ? mirror : url
            return (try #require(HTTPURLResponse(url: answers, statusCode: 200, httpVersion: nil, headerFields: nil)), Data(body.utf8))
        }
        let service = OpenSubtitlesService(apiKey: "fixture", session: session, baseURL: "https://\(Self.host)/api/v1")
        _ = try await service.login(username: "viewer", password: "fixture")
        let text = try await service.downloadSubtitle(fileId: 1)
        #expect(text.contains("Harbor"))
        let requests = seen.withLock { $0 }
        try #require(requests.map { $0.url?.host } == [Self.host, Self.host, "93.184.216.35"])
        #expect(requests[1].value(forHTTPHeaderField: "Api-Key") == "fixture")
        #expect(requests[1].value(forHTTPHeaderField: "Authorization") == "Bearer fixture-token")
        for name in ["Api-Key", "Authorization", "Cookie"] {
            #expect(requests[2].value(forHTTPHeaderField: name) == nil, "\(name) went to the delivery host")
        }
    }
}
