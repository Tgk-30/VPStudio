import Foundation
import Testing
@testable import VPStudio

@Suite("Exact, non-mutating saved-source resume")
struct DebridReadyTransferTests {
    private static let hash = String(repeating: "a", count: 40)
    private static let episode = "Series.S02E04.h264.mkv"

    private func context(service: DebridServiceType, id: String, size: Int64? = 42) throws -> StreamRecoveryContext {
        try #require(StreamRecoveryContext(infoHash: Self.hash, seasonNumber: 2, episodeNumber: 4,
            mediaID: "series-omdb-tt11280740", mediaType: .series, torrentId: id,
            resolvedDebridService: service.rawValue, resolvedFileName: Self.episode,
            resolvedFileSizeBytes: size))
    }

    private final class Requests: @unchecked Sendable {
        private let lock = NSLock()
        private var requests: [String] = []
        func record(_ request: URLRequest) {
            lock.withLock { requests.append("\(request.httpMethod ?? "") \(request.url?.path ?? "")") }
        }
        var paths: [String] { lock.withLock { requests } }
    }

    private static func response(_ request: URLRequest, json: String) throws -> (HTTPURLResponse, Data) {
        let url = try #require(request.url)
        return (try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)),
            Data(json.utf8))
    }

    private static func postedBody(_ request: URLRequest) throws -> Data {
        if let data = request.httpBody { return data }
        let stream = try #require(request.httpBodyStream)
        stream.open()
        defer { stream.close() }
        var bytes = Data()
        var buffer = [UInt8](repeating: 0, count: 1_024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            try #require(count >= 0)
            if count == 0 { break }
            bytes.append(buffer, count: count)
        }
        return bytes
    }

    private func manager(using service: any DebridServiceProtocol) async throws -> DebridManager {
        let database = try DatabaseManager(inMemoryNamed: "resume-ready-\(UUID().uuidString)")
        try await database.migrate()
        let store = TestSecretStore()
        let key = SecretKey.debridToken(service: service.serviceType, configId: "resume")
        try await store.setSecret("test-placeholder", for: key)
        try await database.saveDebridConfig(DebridConfig(id: "resume", serviceType: service.serviceType,
            apiTokenRef: SecretReference.encode(key: key), isActive: true, priority: 0))
        return DebridManager(database: database, secretStore: store, serviceFactory: { _, _ in service })
    }

    @Test(arguments: [DebridServiceType.realDebrid, .torBox])
    @MainActor
    func automaticRecoveryRenewsExistingTransferWithoutMutation(provider: DebridServiceType) async throws {
        let calls = Requests()
        let session = URLProtocolHarness.makeSession { request in
            calls.record(request)
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/rest/1.0/torrents/info/TRANSFER-1"):
                return try Self.response(request, json: """
                    {"id":"TRANSFER-1","hash":"\(Self.hash)","status":"downloaded",
                      "files":[{"id":9,"path":"/Series.S02E05.h264.mkv","bytes":500,"selected":1},
                               {"id":11,"path":"/pack/\(Self.episode)","bytes":42,"selected":1}],
                      "links":["https://provider.example/other","https://provider.example/wanted"]}
                    """)
            case ("POST", "/rest/1.0/unrestrict/link"):
                var form = URLComponents()
                form.percentEncodedQuery = String(decoding: try Self.postedBody(request), as: UTF8.self)
                #expect(form.queryItems?.first(where: { $0.name == "link" })?.value == "https://provider.example/wanted")
                return try Self.response(request, json: """
                    {"id":"one","filename":"\(Self.episode)","filesize":42,"download":"https://1.1.1.1/renewed"}
                    """)
            case ("GET", "/v1/api/torrents/mylist"):
                return try Self.response(request, json: """
                    {"success":true,"data":{"id":321,"hash":"\(Self.hash)","download_finished":true,
                      "files":[{"id":0,"name":"Series.S02E05.h264.mkv","size":500},
                               {"id":7,"name":"\(Self.episode)","size":42}]}}
                    """)
            case ("GET", "/v1/api/torrents/requestdl"):
                let items = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems }
                #expect(items?.first(where: { $0.name == "torrent_id" })?.value == "321")
                #expect(items?.first(where: { $0.name == "file_id" })?.value == "7")
                return try Self.response(request, json: #"{"success":true,"data":"https://1.1.1.1/renewed"}"#)
            default:
                // Record a forbidden verb/path, but never forward it to the network.
                throw DebridReadyTransferReference.unavailable
            }
        }
        let torBox = provider == .torBox
        let service: any DebridServiceProtocol = torBox
            ? TorBoxService(apiToken: "test-placeholder", session: session)
            : RealDebridService(apiToken: "test-placeholder", session: session)
        let manager = try await manager(using: service)
        let context = try context(service: provider, id: torBox ? "321" : "TRANSFER-1")
        let stale = Fixtures.stream(url: "https://1.1.1.1/stale", fileName: Self.episode, sizeBytes: 42,
                                    debridService: provider.rawValue, recoveryContext: context)
        let error: PlayerEngineError = torBox ? .startupTimeout(.ksPlayer)
            : .initializationFailed(.avPlayer, "HTTP 403: expired link")
        let plan = try #require(PlayerStartupFailurePolicy.refreshPlan(after: error, stream: stale, priorRefreshAttempts: 0))
        let result = await PlayerStreamLinkRecovery.resolveWithinDeadline(plan, replacing: stale, budget: .seconds(3)) {
            try await manager.resolveStream(from: $0)
        }
        let expected = torBox ? ["GET /v1/api/torrents/mylist", "GET /v1/api/torrents/requestdl"]
            : ["GET /rest/1.0/torrents/info/TRANSFER-1", "POST /rest/1.0/unrestrict/link"]
        #expect(calls.paths == expected)
        guard case .refreshed(let renewed) = result else {
            Issue.record("The already-ready episode did not receive a new link")
            return
        }
        #expect(renewed.streamURL.absoluteString == "https://1.1.1.1/renewed")
        #expect(renewed.recoveryContext?.reuseExistingTransferOnly == true)
        #expect(renewed.recoveryContext?.torrentId == context.torrentId)
        #expect(renewed.recoveryContext?.episodeNumber == 4 && renewed.fileName == Self.episode)
        #expect(renewed.sizeBytes == stale.sizeBytes)
    }

    @Test func torBoxResumesSmallerEpisodeFromColdInventoryAndKeepsTransferOnRenewal() async throws {
        let calls = Requests()
        let session = URLProtocolHarness.makeSession { request in
            calls.record(request)
            let url = try #require(request.url)
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            switch url.path {
            case "/v1/api/torrents/mylist":
                #expect(query?.first(where: { $0.name == "id" })?.value == "321")
                return try Self.response(request, json: """
                    {"success":true,"data":{"id":321,"hash":"\(Self.hash.uppercased())","download_finished":true,
                      "files":[{"id":0,"name":"Series.S02E05.h264.mkv","size":500},
                               {"id":7,"name":"\(Self.episode)","size":42}]}}
                    """)
            case "/v1/api/torrents/requestdl":
                #expect(query?.first(where: { $0.name == "torrent_id" })?.value == "321")
                #expect(query?.first(where: { $0.name == "file_id" })?.value == "7")
                return try Self.response(request, json: #"{"success":true,"data":"https://cdn.example.com/opaque"}"#)
            default:
                Issue.record("Unexpected provider request: \(request.httpMethod ?? "") \(url.path)")
                throw DebridReadyTransferReference.unavailable
            }
        }
        let manager = try await manager(using: TorBoxService(apiToken: "test-placeholder", session: session))
        let legacy = try context(service: .torBox, id: "321")
        let fromDisk = try JSONDecoder().decode(StreamRecoveryContext.self, from: JSONEncoder().encode(legacy))
        #expect(fromDisk.reuseExistingTransferOnly == nil)
        let stream = try await manager.resumeExistingStream(from: fromDisk)
        #expect(stream.fileName == Self.episode && stream.sizeBytes == 42)
        #expect(stream.isTrustedDebridDirectURL)
        let borrowed = try #require(stream.recoveryContext)
        #expect(borrowed.reuseExistingTransferOnly == true && borrowed.torrentId == "321")
        let saved = try JSONDecoder().decode(StreamRecoveryContext.self, from: JSONEncoder().encode(borrowed))
        await manager.cleanupRemoteTransfer(from: saved)
        let renewed = try await manager.resolveStream(from: saved)
        #expect(renewed.recoveryContext == saved)
        let expected = ["GET /v1/api/torrents/mylist", "GET /v1/api/torrents/requestdl"]
        #expect(calls.paths == expected + expected)
    }

    enum TorBoxMismatch: CaseIterable, Sendable {
        case wrongTransfer, wrongHash, notReady, wrongSize, wrongEpisode, ambiguous, duplicateID
    }

    @Test(arguments: TorBoxMismatch.allCases)
    func torBoxRejectsNonmatchingOrIncompleteTransferWithoutMinting(failure: TorBoxMismatch) async throws {
        let calls = Requests()
        let session = URLProtocolHarness.makeSession { request in
            calls.record(request)
            let url = try #require(request.url)
            guard url.path == "/v1/api/torrents/mylist" else {
                Issue.record("An unverified file reached link minting")
                throw DebridReadyTransferReference.unavailable
            }
            let id = failure == .wrongTransfer ? 322 : 321
            let hash = failure == .wrongHash ? String(repeating: "b", count: 40) : Self.hash
            let file = #"{"id":0,"name":"\#(failure == .wrongEpisode ? "Series.S02E05.h264.mkv" : Self.episode)","size":\#(failure == .wrongSize ? 43 : 42)}"#
            let files = [file] + (failure == .ambiguous ? [file.replacingOccurrences(of: "\"id\":0", with: "\"id\":2")]
                : (failure == .duplicateID ? [#"{"id":0,"name":"Other.h264.mkv","size":98}"#] : []))
            return try Self.response(request, json: """
                {"success":true,"data":{"id":\(id),"hash":"\(hash)","download_finished":\(failure != .notReady),
                  "files":[\(files.joined(separator: ","))]}}
                """)
        }
        let manager = try await manager(using: TorBoxService(apiToken: "test-placeholder", session: session))
        await #expect(throws: DebridReadyTransferReference.unavailable) {
            try await manager.resumeExistingStream(from: context(service: .torBox, id: "321"))
        }
        #expect(calls.paths == ["GET /v1/api/torrents/mylist"])
    }

    @Test(arguments: [false, true])
    func realDebridConfirmsSelectedEpisodeAndRechecksTheUnlockedFile(returnsWrongFile: Bool) async throws {
        let calls = Requests()
        let session = URLProtocolHarness.makeSession { request in
            calls.record(request)
            let url = try #require(request.url)
            switch url.path {
            case "/rest/1.0/torrents/info/TRANSFER-1":
                return try Self.response(request, json: """
                    {"id":"TRANSFER-1","hash":"\(Self.hash)","status":"downloaded",
                    "files":[{"id":9,"path":"/Series.S02E05.h264.mkv","bytes":900,"selected":1},
                             {"id":11,"path":"/pack/\(Self.episode)","bytes":42,"selected":1}],
                    "links":["https://provider.example/other","https://provider.example/wanted"]}
                    """)
            case "/rest/1.0/unrestrict/link":
                let returnedName = returnsWrongFile ? "Series.S02E05.h264.mkv" : Self.episode
                return try Self.response(request, json: """
                    {"id":"one","filename":"\(returnedName)","filesize":42,"download":"https://cdn.example.com/opaque"}
                    """)
            default:
                Issue.record("Saved-source lookup must not mutate transfers")
                throw DebridReadyTransferReference.unavailable
            }
        }
        let manager = try await manager(using: RealDebridService(apiToken: "test-placeholder", session: session))
        let saved = try context(service: .realDebrid, id: "TRANSFER-1")
        if returnsWrongFile {
            await #expect(throws: DebridReadyTransferReference.unavailable) {
                try await manager.resumeExistingStream(from: saved)
            }
        } else {
            let result = try await manager.resumeExistingStream(from: saved)
            #expect(result.fileName == Self.episode)
            #expect(result.recoveryContext?.reuseExistingTransferOnly == true)
        }
        #expect(calls.paths == ["GET /rest/1.0/torrents/info/TRANSFER-1", "POST /rest/1.0/unrestrict/link"])
    }

    @Test func legacyOrUnknownAuthorityCannotTriggerProviderRequests() async throws {
        let calls = Requests()
        let session = URLProtocolHarness.makeSession { request in
            calls.record(request)
            throw DebridReadyTransferReference.unavailable
        }
        let manager = try await manager(using: RealDebridService(apiToken: "test-placeholder", session: session))
        let base = try context(service: .realDebrid, id: "TRANSFER-1")
        for invalid in ["../foreign", "with%2Fslash", "", String(repeating: "A", count: 129)] {
            var bad = base
            bad.torrentId = invalid
            await #expect(throws: DebridReadyTransferReference.unavailable) {
                try await manager.resumeExistingStream(from: bad)
            }
        }
        var ineligible = base
        ineligible.resolutionAuthority = .yawfStream
        await #expect(throws: DebridReadyTransferReference.unavailable) {
            try await manager.resumeExistingStream(from: ineligible)
        }
        ineligible = base
        ineligible.resolvedDebridService = nil
        ineligible.preferredService = .realDebrid
        await #expect(throws: DebridReadyTransferReference.unavailable) {
            try await manager.resumeExistingStream(from: ineligible)
        }
        let configuredElsewhere = try context(service: .torBox, id: "321")
        await #expect(throws: DebridReadyTransferReference.unavailable) {
            try await manager.resumeExistingStream(from: configuredElsewhere)
        }
        #expect(calls.paths.isEmpty)
    }
}
