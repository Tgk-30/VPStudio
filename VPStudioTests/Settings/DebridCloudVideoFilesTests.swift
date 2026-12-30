import Foundation
import os
import Testing
@testable import VPStudio

@Suite("Exact playback from finished cloud transfers", .serialized)
@MainActor
struct DebridCloudVideoFilesTests {
    @Test func torBoxBrowsesThenPreparesOnlyTheChosenFileOnTheChosenAccount() async throws {
        let calls = OSAllocatedUnfairLock(initialState: [String]())
        let session = URLProtocolHarness.makeSession { request in
            let url = try #require(request.url)
            let path = url.path
            calls.withLock { $0.append(path) }
            #expect(url.host == "api.torbox.app" && request.httpMethod == "GET")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer chosen-fixture")
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            switch path {
            case "/v1/api/torrents/mylist":
                #expect(query.contains(.init(name: "id", value: "127")))
                #expect(query.contains(.init(name: "files", value: "true")))
                #expect(query.contains(.init(name: "bypass_cache", value: "true")))
                return try cloudFileResponse(request, """
                    {"success":true,"data":{"id":127,"hash":"\(cloudFileHash.uppercased())","download_finished":true,
                    "download_present":true,"files":[{"id":0,"name":"pack/First.mov","size":617},
                    {"id":7,"name":"pack/Second.h264.mkv","size":400},{"id":8,"name":"Readme.txt","size":5}]}}
                    """)
            case "/v1/api/torrents/requestdl":
                #expect(query.contains(.init(name: "torrent_id", value: "127")))
                #expect(query.contains(.init(name: "file_id", value: "7")))
                return try cloudFileResponse(request, #"{"success":true,"data":"https://cdn.example.com/opaque"}"#)
            default:
                Issue.record("Unexpected provider path")
                throw DebridCloudTransferError.fileUnavailable
            }
        }
        defer { session.invalidateAndCancel() }
        let fixture = try await makeBrowser(service: .torBox, id: "127", session: session)
        let savedConfigs = try await fixture.db.fetchAllDebridConfigs()
        let files = try await fixture.manager.cloudVideoFiles(for: fixture.browser)
        #expect(files.map(\.id) == [0, 7])
        #expect(files.map(\.name) == ["First.mov", "Second.h264.mkv"])
        #expect(files.map(\.folder) == ["pack", "pack"])
        #expect(calls.withLock { $0 } == ["/v1/api/torrents/mylist"])

        let file = try #require(files.last)
        let request = try await fixture.manager.cloudPlaybackRequest(for: file, in: fixture.browser)
        #expect(request.mediaTitle == "Second.h264.mkv")
        #expect(request.stream.fileName == "pack/Second.h264.mkv" && request.stream.sizeBytes == 400)
        #expect(request.stream.issuedDebridFileLength == 400)
        #expect(TorBoxPlaybackPolicy.canBypassNetworkPreflight(request.stream))
        #expect(request.playbackScope == .cloudTransfer && request.playbackScope.admits(request.stream))
        #expect(!request.playbackScope.tracksLocalViewing && !request.playbackScope.allowsOnlineFeatures)
        #expect(request.stream.recoveryContext == nil && request.availableStreams.isEmpty)
        let archived = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
        #expect(Set(archived.keys) == ["id"])
        #expect(calls.withLock { $0 } == ["/v1/api/torrents/mylist", "/v1/api/torrents/mylist", "/v1/api/torrents/requestdl"])
        #expect(try await fixture.db.fetchAllDebridConfigs() == savedConfigs)

        _ = try await fixture.manager.persistConfiguration(fixture.config, token: "rotated-fixture")
        await #expect(throws: DebridCloudTransferError.changedAccount) {
            try await fixture.manager.cloudPlaybackRequest(for: file, in: fixture.browser)
        }
        #expect(calls.withLock { $0.count } == 3)
    }

    enum ChangedTransfer: CaseIterable, Sendable { case removed, replaced, renumbered }

    @Test(arguments: [DebridServiceType.torBox, .realDebrid], ["AVI", "DiVX"])
    func verifiedUntaggedAVIIsEligibleForAVPlayerWithoutChangingEnginePreference(_ service: DebridServiceType, suffix: String) async throws {
        let name = "Unlabeled.\(suffix)"
        let calls = OSAllocatedUnfairLock(initialState: [String]())
        let session = URLProtocolHarness.makeSession { request in
            let path = try #require(request.url?.path)
            calls.withLock { $0.append(path) }
            switch path {
            case "/v1/api/torrents/mylist":
                return try cloudFileResponse(request, """
                    {"success":true,"data":{"id":127,"hash":"\(cloudFileHash)","download_finished":true,
                    "download_present":true,"files":[{"id":7,"name":"pack/\(name)","size":812144}]}}
                    """)
            case "/v1/api/torrents/requestdl":
                #expect(URLComponents(url: try #require(request.url), resolvingAgainstBaseURL: false)?
                    .queryItems?.contains(.init(name: "file_id", value: "7")) == true)
                return try cloudFileResponse(request, #"{"success":true,"data":"https://cdn.example.com/opaque"}"#)
            case "/rest/1.0/torrents/info/FILE-PACK":
                return try cloudFileResponse(request, """
                    {"id":"FILE-PACK","hash":"\(cloudFileHash)","status":"downloaded","files":[
                    {"id":7,"path":"/pack/\(name)","bytes":812144,"selected":1}],
                    "links":["https://provider.example/exact"]}
                    """)
            case "/rest/1.0/unrestrict/link":
                #expect(cloudFormBody(request) == "link=https%3A%2F%2Fprovider.example%2Fexact")
                return try cloudFileResponse(request, """
                    {"id":"one","filename":"\(name)","filesize":812144,"download":"https://cdn.example.com/opaque"}
                    """)
            default:
                Issue.record("An exact playback request must not manage or create transfers")
                throw DebridCloudTransferError.fileUnavailable
            }
        }
        defer { session.invalidateAndCancel() }
        let fixture = try await makeBrowser(service: service, id: service == .torBox ? "127" : "FILE-PACK", session: session)
        let files = try await fixture.manager.cloudVideoFiles(for: fixture.browser)
        let file = try #require(files.first)
        let request = try await fixture.manager.cloudPlaybackRequest(for: file, in: fixture.browser)
        let stream = request.stream
        let expectedStreamName = service == .torBox ? "pack/\(name)" : name
        #expect(file.name == name && stream.fileName == expectedStreamName)
        #expect(stream.streamURL.pathExtension.isEmpty && stream.codec == .unknown)
        #expect(request.playbackScope == .cloudTransfer && stream.recoveryContext == nil)
        var noReadyProof = Fixtures.stream(url: stream.streamURL.absoluteString, codec: .unknown,
            fileName: stream.fileName, sizeBytes: stream.sizeBytes, debridService: service.rawValue)
        noReadyProof.isTrustedDebridDirectURL = true
        let selector = PlayerEngineSelector()
        #expect(selector.engineOrder(for: noReadyProof, playbackMode: .apple).isEmpty)
        #expect(selector.engineOrder(for: stream, playbackMode: .apple) == [.avPlayer])
        #expect(selector.admitsAppleExpanded(stream))
        #expect(selector.engineOrder(for: stream, playbackMode: .ksPlayerDirect) == [.ksPlayer])
        #expect(NativeMediaVODSession.readyNativeRangeLength(stream) == 812144)
        var changedURL = stream; changedURL.streamURL = stream.streamURL.appendingPathComponent("replacement")
        let changedHeaders = stream.withRequestHeaders(["User-Agent": "Different fixture"])
        var changedName = stream; changedName.fileName = "Other.\(suffix)"
        var changedSize = stream; changedSize.sizeBytes = 812145
        let restored = try JSONDecoder().decode(StreamInfo.self, from: JSONEncoder().encode(stream))
        for different in [changedURL, changedHeaders, changedName, changedSize, restored] {
            #expect(NativeMediaVODSession.readyNativeRangeLength(different) == nil)
            #expect(selector.engineOrder(for: different, playbackMode: .apple).isEmpty)
        }
        #expect(calls.withLock { $0 } == (service == .torBox
            ? ["/v1/api/torrents/mylist", "/v1/api/torrents/mylist", "/v1/api/torrents/requestdl"]
            : ["/rest/1.0/torrents/info/FILE-PACK", "/rest/1.0/torrents/info/FILE-PACK", "/rest/1.0/unrestrict/link"]))
    }

    @Test(arguments: ChangedTransfer.allCases)
    func torBoxDoesNotMintWhenThePreviouslyBrowsedFileIsNoLongerReady(_ change: ChangedTransfer) async throws {
        let checks = OSAllocatedUnfairLock(initialState: 0)
        let session = URLProtocolHarness.makeSession { request in
            guard request.url?.path == "/v1/api/torrents/mylist" else {
                Issue.record("A changed transfer reached minting")
                throw DebridCloudTransferError.fileUnavailable
            }
            let fresh = checks.withLock { n in n += 1; return n == 1 }
            let fileID = !fresh && change == .renumbered ? 8 : 7
            let hash = !fresh && change == .replaced ? String(repeating: "b", count: 40) : cloudFileHash
            return try cloudFileResponse(request, """
                {"success":true,"data":{"id":127,"hash":"\(hash)","download_finished":true,
                "download_present":\(fresh || change != .removed),"files":[{"id":\(fileID),"name":"Exact.mp4","size":40}]}}
                """)
        }
        defer { session.invalidateAndCancel() }
        let fixture = try await makeBrowser(service: .torBox, id: "127", session: session)
        let files = try await fixture.manager.cloudVideoFiles(for: fixture.browser)
        let file = try #require(files.first)
        await #expect(throws: DebridReadyTransferReference.unavailable) {
            try await fixture.manager.cloudPlaybackRequest(for: file, in: fixture.browser)
        }
        #expect(checks.withLock { $0 } == 2)
    }

    enum RealDebridReply: CaseIterable, Sendable { case exact, wrongName, wrongSize, missingSize, unpairedLinks }

    @Test(arguments: RealDebridReply.allCases)
    func realDebridRechecksTheActualUnlockAndNeverPicksAnotherLink(_ reply: RealDebridReply) async throws {
        let calls = OSAllocatedUnfairLock(initialState: [String]())
        let session = URLProtocolHarness.makeSession { request in
            let url = try #require(request.url)
            let method = try #require(request.httpMethod)
            calls.withLock { $0.append(method + " " + url.path) }
            #expect(url.host == "api.real-debrid.com")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer chosen-fixture")
            switch url.path {
            case "/rest/1.0/torrents/info/FILE-PACK":
                let links = reply == .unpairedLinks ? #""https://provider.example/wrong""#
                    : #""https://provider.example/sample","https://provider.example/first","https://provider.example/exact""#
                return try cloudFileResponse(request, """
                    {"id":"FILE-PACK","hash":"\(cloudFileHash)","status":"downloaded","files":[
                    {"id":1,"path":"/Sample.txt","bytes":20,"selected":1},
                    {"id":2,"path":"/Unselected.mp4","bytes":40,"selected":0},
                    {"id":5,"path":"/Season 1/First.mp4","bytes":400,"selected":1},
                    {"id":9,"path":"/Season 1/Second.mp4","bytes":600,"selected":1}],"links":[\(links)]}
                    """)
            case "/rest/1.0/unrestrict/link":
                let body = try #require(cloudFormBody(request))
                #expect(body == "link=https%3A%2F%2Fprovider.example%2Fexact")
                let name = reply == .wrongName ? "First.mp4" : "Second.mp4"
                let size = reply == .missingSize ? "null" : (reply == .wrongSize ? "599" : "600")
                return try cloudFileResponse(request, """
                    {"id":"one","filename":"\(name)","filesize":\(size),"download":"https://cdn.example.com/opaque"}
                    """)
            default:
                Issue.record("Unexpected provider path")
                throw DebridCloudTransferError.fileUnavailable
            }
        }
        defer { session.invalidateAndCancel() }
        let fixture = try await makeBrowser(service: .realDebrid, id: "FILE-PACK", session: session)
        let files = try await fixture.manager.cloudVideoFiles(for: fixture.browser)
        let read = "GET /rest/1.0/torrents/info/FILE-PACK"
        #expect(calls.withLock { $0 } == [read])
        if reply == .unpairedLinks {
            #expect(files.isEmpty)
            return
        }
        #expect(files.map(\.name) == ["First.mp4", "Second.mp4"])
        #expect(files.map(\.folder) == ["Season 1", "Season 1"])
        let file = try #require(files.last)
        if reply == .exact {
            let request = try await fixture.manager.cloudPlaybackRequest(for: file, in: fixture.browser)
            #expect(request.stream.fileName == "Second.mp4" && request.stream.sizeBytes == 600)
            #expect(request.stream.issuedDebridFileLength == 600)
            #expect(request.playbackScope.admits(request.stream))
        } else {
            await #expect(throws: DebridReadyTransferReference.unavailable) {
                try await fixture.manager.cloudPlaybackRequest(for: file, in: fixture.browser)
            }
        }
        #expect(calls.withLock { $0 } == [read, read, "POST /rest/1.0/unrestrict/link"])
    }

    @Test func duplicateIDsAndAmbiguousNamesAreExcludedEvenWhenOneRowHasNoLink() {
        let files: [DebridCloudVideoFile.Candidate] = [
            .init(id: 1, path: "one/Exact.mp4", matchName: "Exact.mp4", size: 100),
            .init(id: 2, path: "two/Exact.mp4", matchName: "Exact.mp4", size: 100, hasIndividualLink: false),
            .init(id: 3, path: "Other.mp4", matchName: "Other.mp4", size: 100),
            .init(id: 3, path: "Notes.txt", matchName: "Notes.txt", size: 5),
            .init(id: 4, path: "three/Exact.mp4", matchName: "Exact.mp4", size: nil),
            .init(id: 5, path: "four/Exact.mp4", matchName: "Exact.mp4", size: 300)
        ]
        let choices = DebridCloudVideoFile.choices(in: files, service: .realDebrid, torrentID: "PACK", hash: cloudFileHash)
        #expect(choices.map(\.id) == [5])
        #expect(choices.first?.reference.fileID == 5)
    }

    private func makeBrowser(service: DebridServiceType, id: String, session: URLSession) async throws
        -> (manager: DebridManager, db: DatabaseManager, config: DebridConfig, browser: DebridCloudFileBrowser) {
        let database = try DatabaseManager(inMemoryNamed: "cloud-files-\(UUID())")
        try await database.migrate()
        let manager = DebridManager(database: database, secretStore: TestSecretStore(), serviceFactory: { type, token in
            if type == .realDebrid { return RealDebridService(apiToken: token, session: session) }
            return TorBoxService(apiToken: token, session: session)
        })
        let config = try await manager.persistConfiguration(.init(id: "chosen", serviceType: service, apiTokenRef: ""),
            token: "chosen-fixture")
        _ = try await manager.persistConfiguration(.init(id: "other", serviceType: service, apiTokenRef: ""),
            token: "other-fixture")
        let account = try #require(DebridCloudTransferAccount(config: config))
        let connection = try await manager.cloudTransferConnection(for: account)
        let transfer = try DebridCloudTransfer(id: id, title: "Fixture pack", sizeBytes: nil,
            status: .finished, fraction: 1, hash: cloudFileHash)
        return (manager, database, config, .init(transfer: transfer, identity: connection.identity))
    }
}

private let cloudFileHash = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

private func cloudFormBody(_ request: URLRequest) -> String? {
    if let data = request.httpBody { return String(data: data, encoding: .utf8) }
    guard let stream = request.httpBodyStream else { return nil }
    stream.open()
    defer { stream.close() }
    var buffer = [UInt8](repeating: 0, count: 256)
    var data = Data()
    while stream.hasBytesAvailable {
        let count = stream.read(&buffer, maxLength: buffer.count)
        guard count >= 0 else { return nil }
        guard count != 0 else { break }
        data.append(contentsOf: buffer.prefix(count))
    }
    return String(data: data, encoding: .utf8)
}

private func cloudFileResponse(_ request: URLRequest, _ json: String) throws -> (HTTPURLResponse, Data) {
    let url = try #require(request.url)
    return (try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)), Data(json.utf8))
}
