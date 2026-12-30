import Foundation
import os
import Testing
@testable import VPStudio

@Suite("Debrid ready versus wait resolution")
struct DebridInstantResolutionTests {
    private let hash = "0123456789abcdef0123456789abcdef01234567"

    @Test func anExpiredOrUnknownCacheCannotAttachOnEitherProvider() async throws {
        let expired = InstantProbeService(.realDebrid, cache: .notCached)
        let unknown = InstantProbeService(.allDebrid, cache: .unknown)
        let manager = try await manager(with: [expired, unknown])
        await #expect(throws: DebridError.fileNotReady("This provider did not confirm a ready copy.")) {
            _ = try await manager.resolveInstantStream(hash: hash, preferredService: .realDebrid,
                magnetURI: nil, seasonNumber: nil, episodeNumber: nil)
        }
        #expect(await expired.calls == [.cache([hash])])
        #expect(await unknown.calls == [.cache([hash])])
    }

    @Test func fallbackMustConfirmItsOwnCacheAndSelectTheRequestedEpisode() async throws {
        let expired = InstantProbeService(.realDebrid, cache: .notCached)
        let ready = InstantProbeService(.allDebrid, cache: .cached(fileId: nil, fileName: nil, fileSize: nil))
        let manager = try await manager(with: [expired, ready])
        let stream = try await manager.resolveInstantStream(hash: hash.uppercased(), preferredService: .realDebrid,
            magnetURI: nil, seasonNumber: 2, episodeNumber: 3)
        #expect(stream.recoveryContext?.resolvedDebridService == DebridServiceType.allDebrid.rawValue)
        #expect(await expired.calls == [.cache([hash])])
        #expect(await ready.calls == [.cache([hash]), .add(hash), .episode(2, 3), .link])
    }

    @Test func instantHandoffDoesNotPollOrRemoveAnUnownedTransferButExplicitWaitCanPoll() async throws {
        let cache = CacheStatus.cached(fileId: nil, fileName: nil, fileSize: nil)
        let pending = InstantProbeService(.realDebrid, cache: cache, unavailableReads: 1)
        let instant = try await manager(with: [pending])
        await #expect(throws: DebridError.fileNotReady("Still downloading.")) {
            _ = try await instant.resolveInstantStream(hash: hash, preferredService: .realDebrid,
                magnetURI: nil, seasonNumber: nil, episodeNumber: nil)
        }
        #expect(await pending.calls == [.cache([hash]), .add(hash), .select, .link])

        let requestedWait = InstantProbeService(.realDebrid, cache: .notCached, unavailableReads: 1)
        let wait = try await manager(with: [requestedWait])
        _ = try await wait.resolveStream(hash: hash, preferredService: .realDebrid)
        #expect(await requestedWait.calls == [.add(hash), .select, .link, .link])
    }

    @Test func torBoxCacheMissOnlyUsesTheAtomicWireRequestAndNeverRetriesAsAnOrdinaryAdd() async throws {
        let requests = OSAllocatedUnfairLock(initialState: [String]())
        let session = URLProtocolHarness.makeSession { request in
            let url = try #require(request.url)
            requests.withLock { $0.append(url.path) }
            #expect(url.path.hasSuffix("/torrents/createtorrent"))
            #expect(request.httpMethod == "POST")
            let body = try #require(Self.multipartBody(from: request))
            #expect(body.contains("name=\"add_only_if_cached\"\r\n\r\ntrue\r\n"))
            let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (response, Data(#"{"success":false,"data":null}"#.utf8))
        }
        defer { session.invalidateAndCancel() }
        let service = TorBoxService(apiToken: "fixture-token", session: session)
        let manager = try await manager(with: [service])
        await #expect(throws: DebridError.fileNotReady("This TorBox source is no longer ready to play.")) {
            _ = try await manager.resolveInstantStream(hash: hash, preferredService: .torBox,
                magnetURI: nil, seasonNumber: 2, episodeNumber: 3)
        }
        #expect(requests.withLock { $0 } == ["/v1/api/torrents/createtorrent"])
    }

    @Test func explicitTorBoxAddOmitsTheCachedOnlyFlag() async throws {
        let session = URLProtocolHarness.makeSession { request in
            let url = try #require(request.url)
            let body = try #require(Self.multipartBody(from: request))
            #expect(body.contains("name=\"magnet\""))
            #expect(!body.contains("add_only_if_cached"))
            let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (response, Data(#"{"success":true,"data":{"torrent_id":31}}"#.utf8))
        }
        defer { session.invalidateAndCancel() }
        let service = TorBoxService(apiToken: "fixture-token", session: session)
        #expect(try await service.addMagnet(hash: hash) == "31")
    }

    @Test func twoReadyRequestsForTheSamePackCarryTheirOwnEpisodeAndUseOneListingEach() async throws {
        let fixture = torBoxFixture(listings: [pack])
        defer { fixture.session.invalidateAndCancel() }
        let service = TorBoxService(apiToken: "fixture-token", session: fixture.session)
        let manager = try await manager(with: [service])
        try await service.selectFiles(torrentId: "31", fileIds: [99])

        async let one = manager.resolveInstantStream(hash: hash, preferredService: .torBox,
            magnetURI: nil, seasonNumber: 2, episodeNumber: 1)
        async let two = manager.resolveInstantStream(hash: hash, preferredService: .torBox,
            magnetURI: nil, seasonNumber: 2, episodeNumber: 2)
        let (first, second) = try await (one, two)
        #expect(first.streamURL.lastPathComponent == "1.mp4")
        #expect(first.fileName == "Fixture.S02E01.mkv")
        #expect(first.recoveryContext?.episodeNumber == 1)
        #expect(second.streamURL.lastPathComponent == "2.mp4")
        #expect(second.fileName == "Fixture.S02E02.mkv")
        #expect(second.recoveryContext?.episodeNumber == 2)
        #expect(fixture.steps.withLock { $0.sorted() } == ["add", "add", "link:1", "link:2", "listing", "listing"])
    }

    @Test func legacySharedSelectionReproducesTheFileOverwrite() async throws {
        let episodes = #"{"id":31,"download_finished":true,"files":[{"id":1,"name":"Fixture.S02E01.mkv","size":300},{"id":2,"name":"Fixture.S02E02.mkv","size":350}]}"#
        let fixture = torBoxFixture(listings: [episodes])
        defer { fixture.session.invalidateAndCancel() }
        let service = TorBoxService(apiToken: "fixture-token", session: fixture.session)
        // This is the old API's legal interleaving: one episode has selected
        // its file while a second playback request stages another selection.
        #expect(try await service.selectMatchingEpisodeFile(torrentId: "31", seasonNumber: 2, episodeNumber: 1))
        #expect(try await service.selectMatchingEpisodeFile(torrentId: "31", seasonNumber: 2, episodeNumber: 2))
        let firstCallersLink = try await service.getStreamURL(torrentId: "31")
        #expect(firstCallersLink.fileName == "Fixture.S02E02.mkv")
        #expect(firstCallersLink.streamURL.lastPathComponent == "2.mp4")
        #expect(fixture.steps.withLock { $0 } == ["listing", "listing", "listing", "link:2"])
    }

    @Test func wrongSingleEpisodeIsRejectedEvenWithAStaleNameHint() async throws {
        let wrong = #"{"id":31,"download_finished":true,"files":[{"id":4,"name":"Fixture.S02E04.mkv","size":500}]}"#
        let fixture = torBoxFixture(listings: [wrong])
        defer { fixture.session.invalidateAndCancel() }
        let service = TorBoxService(apiToken: "fixture-token", session: fixture.session)
        await #expect(throws: DebridError.networkError("Could not identify the requested episode in this TorBox source.")) {
            _ = try await service.getStreamURL(torrentId: "31",
                selection: .episode(season: 2, number: 3, fileNameHint: "Fixture.S02E04.mkv", fileSizeHint: 500))
        }
        #expect(fixture.steps.withLock { $0 } == ["listing"])
    }

    @Test func readyTorBoxPackOnlyLinksTheFileThatActuallyListsTheRequestedEpisode() async throws {
        let files = #"{"id":31,"download_finished":true,"files":[{"id":1,"name":"Fixture.S02E01E04.mkv","size":900},{"id":3,"name":"Fixture.S02E01E02E03.mkv","size":500}]}"#
        let fixture = torBoxFixture(listings: [files])
        defer { fixture.session.invalidateAndCancel() }
        let service = TorBoxService(apiToken: "fixture-token", session: fixture.session)
        let exact = try await service.getStreamURL(torrentId: "31",
            selection: .episode(season: 2, number: 3, fileNameHint: "Fixture.S02E01E04.mkv", fileSizeHint: 900))
        #expect(exact.fileName == "Fixture.S02E01E02E03.mkv")
        #expect(exact.streamURL.lastPathComponent == "3.mp4")
        #expect(fixture.steps.withLock { $0 } == ["listing", "link:3"])
    }

    @Test func readyTorBoxPackPrefersStandaloneButPreservesTheExactRecoveryFile() async throws {
        let files = #"{"id":31,"download_finished":true,"files":[{"id":1,"name":"Fixture.S02E01E02E03.mkv","size":900},{"id":2,"name":"Fixture.S02E01-E03.mkv","size":1200},{"id":3,"name":"Fixture.S02E03.mkv","size":500},{"id":4,"name":"Fixture.S02E01E04.mkv","size":1500}]}"#
        let fixture = torBoxFixture(listings: [files])
        defer { fixture.session.invalidateAndCancel() }
        let service = TorBoxService(apiToken: "fixture-token", session: fixture.session)
        let manager = try await manager(with: [service])

        let fresh = try await manager.resolveInstantStream(hash: hash, preferredService: .torBox, magnetURI: nil,
            seasonNumber: 2, episodeNumber: 3)
        #expect(fresh.fileName == "Fixture.S02E03.mkv")
        #expect(fresh.streamURL.lastPathComponent == "3.mp4")

        let recovered = try await service.getStreamURL(torrentId: "31",
            selection: .episode(season: 2, number: 3, fileNameHint: "Fixture.S02E01E02E03.mkv", fileSizeHint: 900))
        #expect(recovered.fileName == "Fixture.S02E01E02E03.mkv")

        let stale = try await service.getStreamURL(torrentId: "31",
            selection: .episode(season: 2, number: 3, fileNameHint: "Fixture.S02E01E04.mkv", fileSizeHint: 1500))
        #expect(stale.fileName == "Fixture.S02E03.mkv")
        #expect(fixture.steps.withLock { $0 } == ["add", "listing", "link:3", "listing", "link:1", "listing", "link:3"])
    }

    @Test func scopedWaitPollsUntilFileMetadataExistsThenLinksOnlyTheRequestedEpisode() async throws {
        let notReady = #"{"id":31,"download_finished":false,"files":null}"#
        let fixture = torBoxFixture(listings: [notReady, pack])
        defer { fixture.session.invalidateAndCancel() }
        let service = TorBoxService(apiToken: "fixture-token", session: fixture.session)
        let manager = try await manager(with: [service])
        let result = try await manager.resolveStream(hash: hash, preferredService: .torBox, seasonNumber: 2, episodeNumber: 2)
        #expect(result.fileName == "Fixture.S02E02.mkv")
        #expect(fixture.steps.withLock { $0 } == ["add", "listing", "listing", "link:2"])
    }

    @Test func anUnlabeledSingleVideoStillPlaysWhileAnAmbiguousProviderFileIDDoesNot() async throws {
        let single = #"{"id":31,"download_finished":true,"files":[{"id":8,"name":"Unlabeled Anime 082.webm","size":500}]}"#
        let duplicateID = #"{"id":31,"download_finished":true,"files":[{"id":1,"name":"Fixture.S02E01.mkv","size":500},{"id":1,"name":"Fixture.S02E05.mkv","size":700}]}"#
        let fixture = torBoxFixture(listings: [single, duplicateID])
        defer { fixture.session.invalidateAndCancel() }
        let service = TorBoxService(apiToken: "fixture-token", session: fixture.session)
        let selection = DebridLinkFileSelection.episode(season: 2, number: 1, fileNameHint: nil, fileSizeHint: nil)
        let result = try await service.getStreamURL(torrentId: "31", selection: selection)
        #expect(result.fileName == "Unlabeled Anime 082.webm")
        // S02E01 is listed, but its id is shared with S02E05: no one file.
        await #expect(throws: DebridError.fileUnmatched) {
            _ = try await service.getStreamURL(torrentId: "31", selection: selection)
        }
        #expect(fixture.steps.withLock { $0 } == ["listing", "link:8", "listing"])
    }

    private var pack: String {
        #"{"id":31,"download_finished":true,"files":[{"id":1,"name":"Fixture.S02E01.mkv","size":300},{"id":2,"name":"Fixture.S02E02.mkv","size":350},{"id":99,"name":"Fixture.S02E01.srt","size":1000}]}"#
    }

    private func torBoxFixture(listings: [String]) -> (session: URLSession, steps: OSAllocatedUnfairLock<[String]>) {
        let steps = OSAllocatedUnfairLock(initialState: [String]())
        let session = URLProtocolHarness.makeSession { request in
            let url = try #require(request.url)
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let body: String
            switch url.lastPathComponent {
            case "createtorrent":
                steps.withLock { $0.append("add") }
                body = #"{"success":true,"data":{"torrent_id":31}}"#
            case "mylist":
                #expect(query.first(where: { $0.name == "id" })?.value == "31")
                let offset = steps.withLock { events in
                    let position = events.filter { $0 == "listing" }.count
                    events.append("listing")
                    return position
                }
                body = "{\"success\":true,\"data\":\(listings[min(offset, listings.count - 1)])}"
            case "requestdl":
                let file = try #require(query.first(where: { $0.name == "file_id" })?.value)
                steps.withLock { $0.append("link:\(file)") }
                body = "{\"success\":true,\"data\":\"https://8.8.8.8/\(file).mp4\"}"
            default:
                steps.withLock { $0.append(url.lastPathComponent) }
                Issue.record("Unexpected TorBox request in controlled episode fixture")
                throw URLError(.unsupportedURL)
            }
            let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (response, Data(body.utf8))
        }
        return (session, steps)
    }

    private static func multipartBody(from request: URLRequest) -> String? {
        if let body = request.httpBody { return String(data: body, encoding: .utf8) }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var part = [UInt8](repeating: 0, count: 1024)
        var bytes = Data()
        while stream.hasBytesAvailable {
            let count = stream.read(&part, maxLength: part.count)
            guard count > 0 else { break }
            bytes.append(contentsOf: part.prefix(count))
        }
        return String(data: bytes, encoding: .utf8)
    }

    private func manager(with services: [any DebridServiceProtocol]) async throws -> DebridManager {
        let database = try DatabaseManager(inMemoryNamed: "instant-link-\(UUID().uuidString)")
        try await database.migrate()
        let store = TestSecretStore()
        let map = Dictionary(uniqueKeysWithValues: services.map { ($0.serviceType, $0) })
        for (priority, service) in services.enumerated() {
            let type = service.serviceType
            let id = "instant-\(type.rawValue)"
            let key = SecretKey.debridToken(service: type, configId: id)
            try await store.setSecret("fixture-token", for: key)
            try await database.saveDebridConfig(DebridConfig(id: id, serviceType: type,
                apiTokenRef: SecretReference.encode(key: key), isActive: true, priority: priority))
        }
        let manager = DebridManager(database: database, secretStore: store, serviceFactory: { type, _ in
            guard let service = map[type] else { preconditionFailure("Unexpected provider in fixture") }
            return service
        }, resolveStreamMaxAttempts: 2, resolveStreamInitialDelayNanoseconds: 0, resolveStreamMaxDelayNanoseconds: 0)
        try await manager.initialize()
        return manager
    }
}

private actor InstantProbeService: DebridServiceProtocol {
    enum Call: Sendable, Equatable {
        case cache([String]), add(String), select, episode(Int, Int), link, delete
    }

    nonisolated let serviceType: DebridServiceType
    private let cache: CacheStatus
    private var unavailableReads: Int
    private(set) var calls: [Call] = []

    init(_ type: DebridServiceType, cache: CacheStatus, unavailableReads: Int = 0) {
        self.serviceType = type
        self.cache = cache
        self.unavailableReads = unavailableReads
    }

    func validateToken() async throws -> Bool { true }
    func getAccountInfo() async throws -> DebridAccountInfo {
        DebridAccountInfo(username: "fixture", email: nil, premiumExpiry: nil, isPremium: true)
    }
    func checkCache(hashes: [String]) async throws -> [String: CacheStatus] {
        calls.append(.cache(hashes))
        return Dictionary(uniqueKeysWithValues: hashes.map { ($0, cache) })
    }
    func addMagnet(hash: String) async throws -> String {
        calls.append(.add(hash))
        return "fixture-transfer"
    }
    func selectFiles(torrentId: String, fileIds: [Int]) async throws { calls.append(.select) }
    func selectMatchingEpisodeFile(torrentId: String, seasonNumber: Int, episodeNumber: Int,
                                   resolvedFileNameHint: String?, resolvedFileSizeHint: Int64?) async throws -> Bool {
        calls.append(.episode(seasonNumber, episodeNumber))
        return true
    }
    func cleanupRemoteTransfer(torrentId: String) async throws { calls.append(.delete) }
    func getStreamURL(torrentId: String) async throws -> StreamInfo {
        calls.append(.link)
        if unavailableReads > 0 {
            unavailableReads -= 1
            throw DebridError.fileNotReady("Still downloading.")
        }
        return Fixtures.stream(url: "https://8.8.8.8/fixture.mp4", fileName: "Fixture.S02E03.mp4")
    }
    func unrestrict(link: String) async throws -> URL { throw URLError(.unsupportedURL) }
}
