import Foundation
import os
import Testing
@testable import VPStudio

@Suite("Initial ready AVI uses the exact provider file", .serialized)
@MainActor
struct InstantReadyAVIProofTests {
    enum Reply: String, Sendable {
        case exact, noSize, duplicateSlot, wrongHash, notPresent, ambiguousLinks, renamed
    }

    @Test(arguments: [DebridServiceType.torBox, .realDebrid], ["avi", "DiVX"])
    func instantResolveCanNominateAnUntaggedAVIForAVPlayerWithoutAnotherAPICall(_ provider: DebridServiceType, suffix: String) async throws {
        let (stream, calls) = try await resolve(provider, suffix: suffix, reply: .exact)
        #expect(stream.codec == .unknown && stream.streamURL.pathExtension.isEmpty)
        #expect(stream.fileName.hasSuffix(".\(suffix)") && stream.sizeBytes == 48_500)
        #expect(stream.issuedDebridFileLength == 48_500)
        #expect(NativeMediaVODSession.readyNativeRangeLength(stream) == (provider == .torBox ? 48_500 : nil))
        let selector = PlayerEngineSelector()
        #expect(selector.engineOrder(for: stream, playbackMode: .apple) == [.avPlayer])
        #expect(selector.engineOrder(for: stream, playbackMode: .ksPlayerDirect) == [.ksPlayer])
        #expect(selector.admitsAppleExpanded(stream))
        #expect(calls == expectedCalls(provider))
    }

    /// An ambiguous provider slot (two selected files with one id, or links that don't pair
    /// one-to-one with the selected files) is refused, not played as an unproven guess. The
    /// same rule for TorBox: DebridInstantResolutionTests.anUnlabeledSingleVideoStillPlaysWhileAnAmbiguousProviderFileIDDoesNot.
    @Test(arguments: [(DebridServiceType.torBox, Reply.duplicateSlot), (.realDebrid, .duplicateSlot), (.realDebrid, .ambiguousLinks)])
    func anAmbiguousProviderSlotIsRefusedRatherThanPlayed(_ example: (DebridServiceType, Reply)) async throws {
        let (provider, reply) = example
        await #expect(throws: DebridError.fileUnmatched, "\(provider) \(reply)") {
            _ = try await resolve(provider, suffix: "avi", reply: reply)
        }
    }

    @Test(arguments: [
        (DebridServiceType.torBox, Reply.noSize), (.torBox, .wrongHash), (.torBox, .notPresent),
        (.realDebrid, .noSize), (.realDebrid, .wrongHash), (.realDebrid, .renamed)
    ])
    func fallbackMetadataAndAmbiguousRepliesDoNotProveAnExactAVI(_ example: (DebridServiceType, Reply)) async throws {
        let (provider, reply) = example
        let (stream, calls) = try await resolve(provider, suffix: "avi", reply: reply)
        #expect(stream.issuedDebridFileLength == nil)
        #expect(!PlayerEngineSelector().admitsAppleExpanded(stream))
        #expect(NativeMediaVODSession.readyNativeRangeLength(stream) == nil)
        #expect(calls == expectedCalls(provider))
    }

    #if !VPSTUDIO_INSTANT_READY_AVI_BASELINE
    @Test func realDebridKeepsItsOrdinaryResolutionAndRejectsChangedSizeOnTheFirstActualRange() async throws {
        let (initial, _) = try await resolve(.realDebrid, suffix: "avi", reply: .exact)
        let borrowed = try #require(initial.recoveryContext?.borrowingReadyTransfer(mediaID: "movie-fixture", mediaType: .movie))
        let stream = initial.withRecoveryContext(borrowed)
        #expect(stream.issuedDebridFileLength == 48_500)
        #expect(NativeMediaVODSession.readyNativeRangeLength(stream) == nil)
        // This deliberately isn't a playable file. The size check rejects it
        // before a RIFF index, audio track or decoder can be opened.
        let bytes = Data("RIFF".utf8) + Data(repeating: 0xfe, count: 49_996)
        let origin = try NativeMediaRangeFixtureServer(media: bytes, avAssetContentType: "video/x-msvideo")
        defer { origin.stop() }
        let fixtureURL = try origin.start()
        let resolutions = OSAllocatedUnfairLock(initialState: 0)
        let engine = AVPlayerEngine(resolveStream: { input in
            #expect(input.issuedDebridFileLength == 48_500)
            resolutions.withLock { $0 += 1 }
            // A simulated validated destination change. Never grant LAN
            // trust to actual Real-Debrid URLs in this fixture or in the app.
            let redirected = input.withStreamURL(fixtureURL).markingTrustedConfiguredServerURL()
            #expect(redirected.issuedDebridFileLength == nil)
            return redirected
        })
        let bridge = PlayerEngineSelector().supportsNativeBridge(for: stream)
        try #require(bridge)
        await #expect(throws: NativeStreamDeliveryIssue.fileChanged) {
            let session = try await engine.prepare(stream: stream, remuxMatroska: bridge, sourceTime: 12)
            await AVPlayerEngine.discardPreparedSession(session)
        }
        #expect(resolutions.withLock { $0 } == 1)
        let requests = origin.receivedRequests.map { $0.lowercased() }
        #expect(requests.count == 1 && requests.first?.contains("range: bytes=0-32767\r\n") == true)
        #expect(requests.allSatisfy { !$0.contains("\r\nauthorization:") && !$0.contains("\r\ncookie:") })
    }
    #endif

    private func resolve(_ provider: DebridServiceType, suffix: String, reply: Reply) async throws -> (StreamInfo, [String]) {
        let hash = String(repeating: "b", count: 40)
        let reportedHash = reply == .wrongHash ? String(repeating: "c", count: 40) : hash
        let name = "Feature.1998.\(suffix)"
        let calls = OSAllocatedUnfairLock(initialState: [String]())
        let session = URLProtocolHarness.makeSession { request in
            let url = try #require(request.url)
            let path = url.path
            calls.withLock { $0.append(path) }
            let payload: String
            switch path {
            case "/v1/api/torrents/createtorrent":
                #expect(request.httpMethod == "POST")
                payload = #"{"success":true,"data":{"torrent_id":127}}"#
            case "/v1/api/torrents/mylist":
                let size = reply == .noSize ? "null" : "48500"
                let duplicate = reply == .duplicateSlot ? #",{"id":7,"name":"Wrong.avi","size":4}"# : ""
                payload = """
                    {"success":true,"data":{"id":127,"hash":"\(reportedHash)","download_finished":true,
                    "download_present":\(reply != .notPresent),"size":48500,
                    "files":[{"id":7,"name":"\(name)","size":\(size)}\(duplicate)]}}
                    """
            case "/v1/api/torrents/requestdl":
                #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains(.init(name: "file_id", value: "7")) == true)
                payload = #"{"success":true,"data":"https://1.1.1.1/opaque"}"#
            case "/rest/1.0/torrents/instantAvailability/\(hash)":
                payload = #"{"\#(hash)":[{}]}"#
            case "/rest/1.0/torrents/addMagnet":
                payload = #"{"id":"PACK-1"}"#
            case "/rest/1.0/torrents/selectFiles/PACK-1":
                payload = "{}"
            case "/rest/1.0/torrents/info/PACK-1":
                let duplicate = reply == .duplicateSlot ? #",{"id":9,"path":"Wrong.avi","bytes":4,"selected":1}"# : ""
                let extraLink = reply == .duplicateSlot || reply == .ambiguousLinks ? #","https://provider.example/extra""# : ""
                payload = """
                    {"id":"PACK-1","hash":"\(reportedHash)","status":"downloaded","files":[
                    {"id":9,"path":"/Pack/\(name)","bytes":48500,"selected":1}\(duplicate)],
                    "links":["https://provider.example/chosen"\(extraLink)]}
                    """
            case "/rest/1.0/unrestrict/link":
                let size = reply == .noSize ? "null" : "48500"
                let unlocked = reply == .renamed ? "Other.avi" : name
                payload = """
                    {"id":"ready","filename":"\(unlocked)","filesize":\(size),"download":"https://1.1.1.1/opaque"}
                    """
            default:
                Issue.record("Instant fixture made an unexpected provider request")
                throw DebridReadyTransferReference.unavailable
            }
            return (try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)),
                    Data(payload.utf8))
        }
        defer { session.invalidateAndCancel() }
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let manager = DebridManager(database: database, secretStore: TestSecretStore(), serviceFactory: { type, key in
            if type == .torBox { return TorBoxService(apiToken: key, session: session) }
            return RealDebridService(apiToken: key, session: session)
        })
        _ = try await manager.persistConfiguration(.init(id: "private-fixture", serviceType: provider, apiTokenRef: ""), token: "fixture")
        let stream = try await manager.resolveInstantStream(hash: hash, preferredService: provider,
            magnetURI: nil, seasonNumber: nil, episodeNumber: nil)
        return (stream, calls.withLock { $0 })
    }

    private func expectedCalls(_ provider: DebridServiceType) -> [String] {
        if provider == .torBox {
            return ["/v1/api/torrents/createtorrent", "/v1/api/torrents/mylist", "/v1/api/torrents/requestdl"]
        }
        return ["/rest/1.0/torrents/instantAvailability/\(String(repeating: "b", count: 40))", "/rest/1.0/torrents/addMagnet",
                "/rest/1.0/torrents/selectFiles/PACK-1", "/rest/1.0/torrents/info/PACK-1", "/rest/1.0/unrestrict/link"]
    }
}
