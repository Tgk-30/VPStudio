import Foundation
import os
import Testing
@testable import VPStudio

@Suite("Episode file isolation for ready providers")
struct DebridEpisodeProviderIsolationTests {
    @Test func allDebridRanksStandaloneAndRejectsAContradictoryHint() async throws {
        try await verifyFileRanking(.allDebrid)
    }

    @Test func offcloudRanksStandaloneAndRejectsAContradictoryHint() async throws {
        try await verifyFileRanking(.offcloud)
    }

    @Test func debridLinkRanksStandaloneAndRejectsAContradictoryHint() async throws {
        try await verifyFileRanking(.debridLink)
    }

    @Test func allDebridScopesTwoEpisodesOfOneReadyTransfer() async throws {
        try await verifyScopedLinks(.allDebrid)
    }

    @Test func offcloudScopesTwoEpisodesOfOneReadyTransfer() async throws {
        try await verifyScopedLinks(.offcloud)
    }

    @Test func debridLinkScopesTwoEpisodesOfOneReadyTransfer() async throws {
        try await verifyScopedLinks(.debridLink)
    }

    private func verifyFileRanking(_ provider: Provider) async throws {
        let fixture = makeFixture(provider)
        defer { fixture.session.invalidateAndCancel() }
        let service = fixture.service

        func select(_ hint: String?, size: Int64? = nil) async throws -> String? {
            let selected = try await service.selectMatchingEpisodeFile(torrentId: "31",
                seasonNumber: 2, episodeNumber: 3, resolvedFileNameHint: hint, resolvedFileSizeHint: size)
            try #require(selected)
            return try await service.getStreamURL(torrentId: "31").fileName
        }

        let fresh = try await select(nil)
        let recovery = try await select("Fixture.S02E01E02E03.mkv", size: 900)
        let stale = try await select("Fixture.S02E01E04.mkv", size: 1500)
        #expect(fresh == "Fixture.S02E03.mkv")
        #expect(recovery == "Fixture.S02E01E02E03.mkv")
        #expect(stale == "Fixture.S02E03.mkv")
    }

    private func verifyScopedLinks(_ provider: Provider) async throws {
        let fixture = makeFixture(provider)
        defer { fixture.session.invalidateAndCancel() }
        // Stage an unrelated legacy file selection for the same transfer.
        try await fixture.service.selectFiles(torrentId: "31", fileIds: [2])
        let scoped = try #require(fixture.service as? any DebridScopedLinkProviding)
        async let episodeOne = scoped.getStreamURL(torrentId: "31",
            selection: .episode(season: 2, number: 1, fileNameHint: nil, fileSizeHint: nil))
        async let episodeThree = scoped.getStreamURL(torrentId: "31",
            selection: .episode(season: 2, number: 3, fileNameHint: nil, fileSizeHint: nil))
        let (one, three) = try await (episodeOne, episodeThree)
        #expect(one.streamURL.lastPathComponent == (provider == .offcloud ? "Fixture.S02E01.mkv" : "5.mkv"))
        #expect(three.streamURL.lastPathComponent == (provider == .offcloud ? "Fixture.S02E03.mkv" : "3.mkv"))
        #expect(one.fileName == "Fixture.S02E01.mkv")
        #expect(three.fileName == "Fixture.S02E03.mkv")

        let steps = fixture.steps.withLock { $0 }
        switch provider {
        case .allDebrid: #expect(steps.sorted() == ["listing", "listing", "unlock:3", "unlock:5"])
        case .offcloud: #expect(steps.sorted() == ["explore", "explore", "status", "status"])
        case .debridLink: #expect(steps == ["listing", "listing"])
        }
        let legacy = try await fixture.service.getStreamURL(torrentId: "31")
        #expect(legacy.fileName == "Fixture.S02E01-E03.mkv")

        await #expect(throws: DebridError.self) {
            // The single-file fallback must not turn an explicitly
            // contradictory episode into a usable source.
            _ = try await scoped.getStreamURL(torrentId: "none",
                selection: .episode(season: 2, number: 3,
                                    fileNameHint: "Fixture.S02E01E04.mkv", fileSizeHint: 1500))
        }
        #expect(!fixture.steps.withLock { $0 }.contains("unlock:4"))
    }

    private enum Provider { case allDebrid, offcloud, debridLink }

    private func makeFixture(_ provider: Provider)
        -> (service: any DebridServiceProtocol, session: URLSession, steps: OSAllocatedUnfairLock<[String]>) {
        let steps = OSAllocatedUnfairLock(initialState: [String]())
        let files = [("S02E01E02E03", 900), ("S02E01-E03", 1200), ("S02E03", 500),
                     ("S02E01E04", 1500), ("S02E01", 450)]
        let session = URLProtocolHarness.makeSession { request in
            let url = try #require(request.url)
            let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let isWrongSingle = url.lastPathComponent == "none" || query.contains { $0.value == "none" }
            let entries = files.enumerated().filter { !isWrongSingle || $0.offset == 3 }
            let body: String
            switch (provider, url.path) {
            case (.allDebrid, "/v4/magnet/status"):
                steps.withLock { $0.append("listing") }
                let links = entries.map { idx, file in
                    #"{"link":"https://alldebrid.example/\#(idx + 1).mkv","filename":"Fixture.\#(file.0).mkv","size":\#(file.1)}"#
                }.joined(separator: ",")
                body = #"{"status":"success","data":{"statusCode":4,"links":[\#(links)]}}"#
            case (.allDebrid, "/v4/link/unlock"):
                let restricted = try #require(query.first { $0.name == "link" }?.value)
                let file = try #require(URL(string: restricted)?.deletingPathExtension().lastPathComponent)
                steps.withLock { $0.append("unlock:\(file)") }
                body = #"{"status":"success","data":{"link":"https://8.8.8.8/\#(file).mkv"}}"#
            case (.offcloud, "/api/cloud/status"):
                steps.withLock { $0.append("status") }
                body = #"{"status":"downloaded"}"#
            case (.offcloud, "/api/cloud/explore/31"), (.offcloud, "/api/cloud/explore/none"):
                steps.withLock { $0.append("explore") }
                let links = entries.map { _, file in
                    #""https://8.8.8.8/Fixture.\#(file.0).mkv?size=\#(file.1)""#
                }.joined(separator: ",")
                body = "[\(links)]"
            case (.debridLink, "/api/v2/seedbox/list"):
                steps.withLock { $0.append("listing") }
                let files = entries.map { idx, file in
                    #"{"id":\#(idx + 1),"name":"Fixture.\#(file.0).mkv","size":\#(file.1),"downloadUrl":"https://8.8.8.8/\#(idx + 1).mkv"}"#
                }.joined(separator: ",")
                body = #"{"success":true,"value":[{"downloadPercent":100,"files":[\#(files)]}]}"#
            default:
                Issue.record("Unexpected provider episode-fixture request")
                throw URLError(.unsupportedURL)
            }
            return (response, Data(body.utf8))
        }
        let service: any DebridServiceProtocol
        switch provider {
        case .allDebrid: service = AllDebridService(apiToken: "fixture-token", session: session)
        case .offcloud: service = OffcloudService(apiToken: "fixture-token", session: session)
        case .debridLink: service = DebridLinkService(apiToken: "fixture-token", session: session)
        }
        return (service, session, steps)
    }
}
