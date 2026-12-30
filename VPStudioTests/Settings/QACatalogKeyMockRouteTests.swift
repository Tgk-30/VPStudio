import Foundation
import Testing
@testable import VPStudio

/// The QA catalogue key-check route (batch 40b, acceptance row S01): launch
/// variables point the Settings page's TMDB and OMDb key checks at a mock on
/// this Mac. They are accepted only in a QA launch kept on loopback and only
/// for a loopback address. The mock's answers then reach the page's
/// validation outcome through the real clients. The transport is a
/// URLProtocol stand-in that answers what catalog_keys_mock.py answers: no
/// real network.
@MainActor
@Suite("QA catalogue key mock route")
struct QACatalogKeyMockRouteTests {
    nonisolated private static let goodKey = "qa-good-key"
    private static let tmdbBase = "http://127.0.0.1:8766/3"
    private static let omdbBase = "http://127.0.0.1:8766/omdb/"

    private func launch(_ service: QALoopbackServiceOverride.Service, _ value: String,
                        loopbackOnly: Bool = true) -> QARuntimeOptions.EnvironmentSnapshot {
        var values = [service.variable: value]
        if loopbackOnly { values["VPSTUDIO_QA_LOOPBACK_ONLY"] = "1" }
        return .init(values)
    }

    @Test(arguments: [QALoopbackServiceOverride.Service.tmdbKeyCheck, .omdbKeyCheck])
    func theKeyCheckOverrideIsRefusedOutsideALoopbackOnlyQALaunch(_ service: QALoopbackServiceOverride.Service) {
        var lines: [String] = []
        let base = service == .tmdbKeyCheck ? Self.tmdbBase : Self.omdbBase
        #expect(QALoopbackServiceOverride.resolve(service, environment: launch(service, base, loopbackOnly: false)) {
            lines.append($0)
        } == nil)
        #expect(lines == ["VPSTUDIO_QA_OVERRIDE_REFUSED variable=\(service.variable) reason=not-a-loopback-only-qa-launch"])
        #expect(QALoopbackServiceOverride.evaluate(service, environment: .init([:])) == .absent)
    }

    @Test(arguments: [QALoopbackServiceOverride.Service.tmdbKeyCheck, .omdbKeyCheck])
    func aKeyCheckAddressOffThisMacIsRefused(_ service: QALoopbackServiceOverride.Service) {
        for value in ["https://api.themoviedb.org/3", "https://www.omdbapi.com/", "http://192.168.1.20:8766/3",
                      "http://127.0.0.1:8766/omdb/?apikey=qa-good-key"] {
            var lines: [String] = []
            #expect(QALoopbackServiceOverride.resolve(service, environment: launch(service, value)) { lines.append($0) } == nil,
                    "accepted \(value)")
            #expect(lines == ["VPSTUDIO_QA_OVERRIDE_REFUSED variable=\(service.variable) reason=not-a-loopback-address"])
            #expect(lines.allSatisfy { !$0.contains("qa-good-key") && !$0.contains("192.168") })
        }
    }

    @Test func theAcceptedKeyIsValidAndTheOtherIsNotWithTheTMDBFallbackWording() async throws {
        let outcome = try await validate(omdbKey: "qa-wrong-key", tmdbKey: Self.goodKey)
        #expect(outcome.validProviders == ["TMDB"])
        #expect(outcome.failedProviders.map(\.name) == ["OMDb"])
        let failure = try #require(outcome.failedProviders.first)
        #expect(failure.error == .network(.unauthorized))
        #expect(!MetadataSettingsPolicy.shouldSurfaceBlockingValidationError(validProviderCount: 1, failedProviderCount: 1))
        let notice = MetadataSettingsPolicy.partialValidationWarningMessage(validProviderNames: outcome.validProviders,
            failedProviderNames: outcome.failedProviders.map(\.name),
            failureDescription: MetadataSettingsPolicy.validationFailureDescription(for: failure.error))
        #expect(notice == "TMDB valid. OMDb failed validation. Unauthorized request. The valid provider will still be used.")
        #expect(!notice.contains(Self.goodKey) && !notice.contains("qa-wrong-key"))
    }

    @Test func bothAcceptedKeysAreValid() async throws {
        let outcome = try await validate(omdbKey: Self.goodKey, tmdbKey: Self.goodKey)
        #expect(outcome.validProviders == ["OMDb", "TMDB"])
        #expect(outcome.failedProviders.isEmpty)
        #expect(MetadataSettingsPolicy.validationSuccessMessage(providerNames: outcome.validProviders)
                == "OMDb + TMDB metadata is valid.")
    }

    @Test func aTMDBKeyAloneIsValidAndTheTMDBOnlyWordingApplies() async throws {
        let outcome = try await validate(omdbKey: nil, tmdbKey: Self.goodKey)
        #expect(outcome.validProviders == ["TMDB"])
        #expect(outcome.failedProviders.isEmpty)
        #expect(MetadataSettingsPolicy.validationSuccessMessage(providerNames: outcome.validProviders) == "TMDB metadata is valid.")
        #expect(MetadataSettingsPolicy.providerPrecedenceMessage(for: MetadataProviderConfiguration(tmdbApiKey: Self.goodKey))
                .hasPrefix("TMDB powers Home, Search, title pages"))
    }

    @Test func twoRefusedKeysBlockWithAnAuthorizationError() async throws {
        let outcome = try await validate(omdbKey: "qa-wrong-key", tmdbKey: "qa-other-wrong-key")
        #expect(outcome.validProviders.isEmpty)
        #expect(outcome.failedProviders.map(\.name) == ["OMDb", "TMDB"])
        #expect(outcome.failedProviders.allSatisfy { $0.error == .network(.unauthorized) })
        #expect(MetadataSettingsPolicy.shouldSurfaceBlockingValidationError(validProviderCount: 0, failedProviderCount: 2))
    }

    // MARK: - The runner with the real clients on the accepted mock

    private func validate(omdbKey: String?, tmdbKey: String?) async throws -> MetadataCredentialValidationOutcome {
        let tmdb = try #require(QALoopbackServiceOverride.resolve(.tmdbKeyCheck,
            environment: launch(.tmdbKeyCheck, Self.tmdbBase)) { _ in })
        let omdb = try #require(QALoopbackServiceOverride.resolve(.omdbKeyCheck,
            environment: launch(.omdbKeyCheck, Self.omdbBase)) { _ in })
        let log = RequestLog()
        let session = mockSession(log: log)
        let outcome = try #require(await MetadataCredentialValidationRunner.validate(
            configuration: MetadataProviderConfiguration(omdbApiKey: omdbKey, tmdbApiKey: tmdbKey),
            shouldContinue: { true },
            omdbProbe: { key, _ in
                _ = try await OMDbService(apiKey: key, session: session, qaMockBaseURL: omdb)
                    .getDetail(id: MetadataSettingsPolicy.validationProbeIMDbID, type: .movie)
            },
            tmdbProbe: { key, plan in
                _ = try await TMDBService(apiKey: key, plan: plan, session: session, qaMockBaseURL: tmdb)
                    .getDetail(id: MetadataSettingsPolicy.validationProbeIMDbID, type: .movie)
            }))
        #expect(log.entries.allSatisfy { $0.host == "127.0.0.1" && $0.port == 8766 }, "left the mock: \(log.entries)")
        #expect(!log.entries.isEmpty)
        return outcome
    }

    private final class RequestLog: @unchecked Sendable {
        struct Entry { let host: String?; let port: Int?; let path: String }
        private let lock = NSLock()
        private var stored: [Entry] = []
        var entries: [Entry] { lock.withLock { stored } }
        func append(_ url: URL?) {
            lock.withLock { stored.append(.init(host: url?.host(), port: url?.port, path: url?.path() ?? "")) }
        }
    }

    private nonisolated func mockSession(log: RequestLog) -> URLSession {
        URLProtocolHarness.makeSession { request in
            log.append(request.url)
            guard let url = request.url, let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
                throw URLError(.badURL)
            }
            func query(_ name: String) -> String? { components.queryItems?.first { $0.name == name }?.value }
            let bearer = request.value(forHTTPHeaderField: "Authorization").map { String($0.dropFirst("Bearer ".count)) }
            func answer(_ status: Int, _ json: String) -> (HTTPURLResponse, Data) {
                (HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!, Data(json.utf8))
            }
            let path = url.path()
            if path.hasPrefix("/3/") {
                guard (query("api_key") ?? bearer) == Self.goodKey else {
                    return answer(401, #"{"status_code":7,"status_message":"Invalid API key: You must be granted a valid key.","success":false}"#)
                }
                if path == "/3/find/tt0111161" {
                    return answer(200, #"{"movie_results":[{"id":278,"title":"The Shawshank Redemption","media_type":"movie","release_date":"1994-09-23"}],"tv_results":[]}"#)
                }
                if path == "/3/movie/278" {
                    return answer(200, #"{"id":278,"title":"The Shawshank Redemption","original_title":"The Shawshank Redemption","release_date":"1994-09-23","runtime":142,"genres":[{"id":18,"name":"Drama"}],"external_ids":{"imdb_id":"tt0111161"}}"#)
                }
            } else if path == "/omdb/" || path == "/omdb" {
                guard query("apikey") == Self.goodKey else {
                    return answer(401, #"{"Response":"False","Error":"Invalid API key!"}"#)
                }
                if query("i") == "tt0111161" {
                    return answer(200, #"{"Title":"The Shawshank Redemption","Year":"1994","Genre":"Drama","imdbRating":"9.3","imdbID":"tt0111161","Type":"movie","Response":"True"}"#)
                }
            }
            return answer(404, "{}")
        }
    }
}
