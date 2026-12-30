import Foundation
import Testing
@testable import VPStudio

/// The QA debrid fixture may hand the player its own launch-configured file,
/// and nothing else: a DEBUG QA launch, the fixture service, that exact link.
/// Every other link still passes the remote stream-URL boundary.
@Suite("QA debrid fixture link", .serialized)
struct QADebridFixtureLinkTests {
    private let hash = String(repeating: "3d", count: 20)

    private func fixture() throws -> QADebridFixture {
        let file = try NativeEngineFixtures.url("Harbor.2009.3D.1080p.BluRay.x264.mp4")
        return QADebridFixture(hash: hash, serviceType: .realDebrid, streamURLs: [file],
                               fileName: "Harbor.2009.3D.1080p.BluRay.x264.mp4")
    }

    /// Another service that returns the very same file link.
    private actor OtherService: DebridServiceProtocol {
        nonisolated let serviceType = DebridServiceType.realDebrid
        let hash: String
        let link: URL
        init(hash: String, link: URL) { self.hash = hash; self.link = link }
        func validateToken() async throws -> Bool { true }
        func getAccountInfo() async throws -> DebridAccountInfo {
            DebridAccountInfo(username: "other", email: nil, premiumExpiry: nil, isPremium: true)
        }
        func checkCache(hashes: [String]) async throws -> [String: CacheStatus] {
            Dictionary(uniqueKeysWithValues: hashes.map { ($0, $0 == hash ? .cached(fileId: nil, fileName: nil, fileSize: nil) : .notCached) })
        }
        func addMagnet(hash: String) async throws -> String { "other-1" }
        func selectFiles(torrentId: String, fileIds: [Int]) async throws {}
        func getStreamURL(torrentId: String) async throws -> StreamInfo {
            StreamInfo(streamURL: link, quality: .hd1080p, codec: .h264, audio: .aac, source: .bluRay, hdr: .sdr,
                       fileName: "Harbor.2009.3D.1080p.BluRay.x264.mp4", sizeBytes: nil,
                       debridService: serviceType.rawValue)
        }
        func unrestrict(link: String) async throws -> URL { self.link }
    }

    private func manager(_ service: any DebridServiceProtocol) async throws -> DebridManager {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let manager = DebridManager(database: database, secretStore: TestSecretStore(), serviceFactory: { _, _ in service })
        _ = try await manager.persistConfiguration(.init(id: "qa-fixture", serviceType: .realDebrid, apiTokenRef: ""),
                                                   token: "fixture")
        return manager
    }

    private func resolve(_ manager: DebridManager) async throws -> StreamInfo {
        try await manager.resolveInstantStream(hash: hash, preferredService: .realDebrid, magnetURI: nil,
                                               seasonNumber: nil, episodeNumber: nil)
    }

    @Test func onlyTheFixturesOwnLinkFromTheFixtureServiceInAQALaunchIsAdmitted() throws {
        let fixture = try fixture()
        let service = QADebridService(fixture: fixture)
        let own = try #require(fixture.streamURLs.first)
        #expect(DebridManager.admitsQAFixtureLink(own, from: service, qaEnabled: true))
        let others = ["file:///tmp/Other.3D.mp4", "http://127.0.0.1:9117/Harbor.mp4", "http://localhost/Harbor.mp4",
                      "http://192.168.1.20/Harbor.mp4", "https://10.0.0.2/Harbor.mp4"].compactMap(URL.init(string:))
        for url in others {
            #expect(!DebridManager.admitsQAFixtureLink(url, from: service, qaEnabled: true), "\(url)")
        }
        #expect(!DebridManager.admitsQAFixtureLink(own, from: OtherService(hash: hash, link: own), qaEnabled: true))
        #expect(!DebridManager.admitsQAFixtureLink(own, from: service, qaEnabled: false))
    }

    @Test func theFixtureFileResolvesToAStreamInAQALaunch() async throws {
        let fixture = try fixture()
        DebridManager.setQAModeOverride(true)
        defer { DebridManager.setQAModeOverride(nil) }
        let stream = try await resolve(try await manager(QADebridService(fixture: fixture)))
        #expect(stream.streamURL == fixture.streamURLs.first)
        #expect(stream.fileName == "Harbor.2009.3D.1080p.BluRay.x264.mp4")
    }

    @Test func theSameFileFromAnotherServiceOrOutsideAQALaunchIsRefused() async throws {
        let fixture = try fixture()
        let own = try #require(fixture.streamURLs.first)
        DebridManager.setQAModeOverride(true)
        defer { DebridManager.setQAModeOverride(nil) }
        await #expect(throws: (any Error).self, "another service's file link was admitted") {
            _ = try await resolve(try await manager(OtherService(hash: hash, link: own)))
        }
        DebridManager.setQAModeOverride(false)
        await #expect(throws: (any Error).self, "the fixture link was admitted outside a QA launch") {
            _ = try await resolve(try await manager(QADebridService(fixture: fixture)))
        }
    }

    // MARK: Several hashes (batch 49 item 4): a session can walk a series.

    private let secondHash = String(repeating: "e2", count: 20)
    private let unlistedHash = String(repeating: "9f", count: 20)

    private func seriesFixture() throws -> QADebridFixture {
        let first = try NativeEngineFixtures.url("Harbor.2009.3D.1080p.BluRay.x264.mp4")
        let second = try NativeEngineFixtures.url("ForegroundResumeSilent.mp4")
        return QADebridFixture(hash: hash, serviceType: .realDebrid, streamURLs: [first, second],
                               fileName: "Harbor.Show.S01E01.1080p.WEB.x264.mp4",
                               moreFiles: [.init(hash: secondHash, streamURL: second,
                                                 fileName: "Harbor.Show.S01E02.1080p.WEB.x264.mp4")])
    }

    @Test func theLaunchListsGiveEachFurtherHashItsOwnLinkAndName() throws {
        let third = String(repeating: "c3", count: 20)
        let fixture = try #require(QARuntimeOptions.debridFixture(from: .init([
            "VPSTUDIO_QA_DEBRID_FIXTURE_HASH": hash.uppercased(),
            "VPSTUDIO_QA_DEBRID_FIXTURE_HASHES": "\(secondHash.uppercased()), not-a-hash, \(third), \(secondHash), \(hash)",
            "VPSTUDIO_QA_DEBRID_FIXTURE_URLS": "https://media.example/one.mkv,https://media.example/two.mkv",
            "VPSTUDIO_QA_DEBRID_FIXTURE_FILE_NAME": "Show.S01E01.mkv",
            "VPSTUDIO_QA_DEBRID_FIXTURE_FILE_NAMES": "Show.S01E02.mkv,,",
        ])))
        #expect(fixture.hash == hash && fixture.fileName == "Show.S01E01.mkv")
        #expect(fixture.streamURLs.map(\.absoluteString) == ["https://media.example/one.mkv", "https://media.example/two.mkv"])
        // The second listed hash takes the second link; the last link repeats;
        // a missing name falls back to FILE_NAME; bad and repeated hashes are skipped.
        #expect(fixture.moreFiles == [
            .init(hash: secondHash, streamURL: try #require(URL(string: "https://media.example/two.mkv")), fileName: "Show.S01E02.mkv"),
            .init(hash: third, streamURL: try #require(URL(string: "https://media.example/two.mkv")), fileName: "Show.S01E01.mkv"),
        ])
        let single = try #require(QARuntimeOptions.debridFixture(from: .init([
            "VPSTUDIO_QA_DEBRID_FIXTURE_HASH": hash,
            "VPSTUDIO_QA_DEBRID_FIXTURE_URLS": "https://media.example/one.mkv",
        ])))
        #expect(single.moreFiles.isEmpty)
    }

    @Test func twoHashesResolveToTheirOwnNamesAndLinks() async throws {
        let fixture = try seriesFixture()
        DebridManager.setQAModeOverride(true)
        defer { DebridManager.setQAModeOverride(nil) }
        let manager = try await manager(QADebridService(fixture: fixture))
        for (hash, episode, index) in [(hash, 1, 0), (secondHash, 2, 1)] {
            let stream = try await manager.resolveInstantStream(hash: hash, preferredService: .realDebrid, magnetURI: nil,
                                                                seasonNumber: 1, episodeNumber: episode)
            #expect(stream.streamURL == fixture.streamURLs[index], "episode \(episode)")
            #expect(stream.fileName == "Harbor.Show.S01E0\(episode).1080p.WEB.x264.mp4")
        }

        // A second resolve of the first hash (a resume, a retry) keeps its own
        // file: the further hashes' links are not rotated into it.
        let again = try await manager.resolveInstantStream(hash: hash, preferredService: .realDebrid, magnetURI: nil,
                                                           seasonNumber: 1, episodeNumber: 1)
        #expect(again.streamURL == fixture.streamURLs[0])

        // Resume reopens each hash's own transfer.
        let service = QADebridService(fixture: fixture)
        let firstTransfer = try await service.addMagnet(hash: hash)
        for _ in 0..<3 {
            #expect(try await service.getStreamURL(torrentId: firstTransfer).streamURL == fixture.streamURLs[0])
        }
        let reference = try #require(DebridReadyTransferReference(service: .realDebrid, torrentID: "qa-\(secondHash)",
            hash: secondHash, fileName: "Harbor.Show.S01E02.1080p.WEB.x264.mp4", sizeBytes: nil))
        let reopened = try await service.getReadyStream(for: reference)
        #expect(reopened.streamURL == fixture.streamURLs[1])
        #expect(reopened.fileName == "Harbor.Show.S01E02.1080p.WEB.x264.mp4")
        #expect(service.ownsFixtureTransfer("qa-\(secondHash)") && !service.ownsFixtureTransfer("qa-\(unlistedHash)"))
        let crossed = try #require(DebridReadyTransferReference(service: .realDebrid, torrentID: "qa-\(hash)",
            hash: secondHash, fileName: "Harbor.Show.S01E02.1080p.WEB.x264.mp4", sizeBytes: nil))
        await #expect(throws: (any Error).self, "one hash reopened another hash's transfer") {
            _ = try await service.getReadyStream(for: crossed)
        }
    }

    /// Batch 50 (B): an episode goes through the app's own selection. Each
    /// hash's single file is chosen only for the episode its name claims.
    @Test func eachHashResolvesOnlyTheEpisodeItsFileNames() async throws {
        let episode1 = String(repeating: "e1", count: 20)
        let episode2 = String(repeating: "e2", count: 20)
        let file = try NativeEngineFixtures.url("ForegroundResumeSilent.mp4")
        let fixture = QADebridFixture(hash: String(repeating: "5a", count: 20), serviceType: .realDebrid,
            streamURLs: [file], fileName: "Feature.1080p.BluRay.x264.DTS-QA.mkv",
            moreFiles: [.init(hash: episode1, streamURL: file, fileName: "Severance.S01E01.1080p.WEB-DL.DDP5.1.H.264-QA.mkv"),
                        .init(hash: episode2, streamURL: file, fileName: "Severance.S01E02.1080p.WEB-DL.DDP5.1.H.264-QA.mkv")])
        DebridManager.setQAModeOverride(true)
        defer { DebridManager.setQAModeOverride(nil) }
        let manager = try await manager(QADebridService(fixture: fixture))
        func resolve(_ hash: String, _ episode: Int) async throws -> StreamInfo {
            try await manager.resolveInstantStream(hash: hash, preferredService: .realDebrid, magnetURI: nil,
                                                   seasonNumber: 1, episodeNumber: episode)
        }

        #expect(try await resolve(episode1, 1).fileName == "Severance.S01E01.1080p.WEB-DL.DDP5.1.H.264-QA.mkv")
        await #expect(throws: (any Error).self, "episode 1's file was accepted as episode 2") {
            _ = try await resolve(episode1, 2)
        }
        #expect(try await resolve(episode2, 2).fileName == "Severance.S01E02.1080p.WEB-DL.DDP5.1.H.264-QA.mkv")
        // The film's file claims no episode, so it is never chosen as one.
        await #expect(throws: (any Error).self, "an unlabelled file was accepted as an episode") {
            _ = try await resolve(fixture.hash, 1)
        }
    }

    /// Turn AA: Settings' token check, the Cloud page's account rows and the
    /// setup wizard reached api.real-debrid.com while the fixture stood in.
    @Test func settingsAndTheWizardUseTheFixtureForTheServiceItStandsIn() async throws {
        let fixture = try fixture()
        DebridManager.setQAFixtureProvider { fixture }
        defer { DebridManager.resetQAFixtureProvider() }
        let standIn = DebridSettingsPolicy.makeDebridService(type: .realDebrid, token: "ignored")
        #expect(standIn is QADebridService)
        #expect(try await standIn.validateToken())
        #expect(try await standIn.getAccountInfo().username == "qa-fixture")
        #expect(DebridSettingsPolicy.makeDebridService(type: .allDebrid, token: "t") is AllDebridService,
                "other services are untouched")
        DebridManager.setQAFixtureProvider { nil }
        #expect(DebridSettingsPolicy.makeDebridService(type: .realDebrid, token: "t") is RealDebridService)
    }

    @Test func anUnlistedHashIsStillNotCached() async throws {
        let service = QADebridService(fixture: try seriesFixture())
        let status = try await service.checkCache(hashes: [unlistedHash, secondHash])
        #expect(status[unlistedHash] == .notCached)
        #expect(status[secondHash] == .cached(fileId: nil, fileName: "Harbor.Show.S01E02.1080p.WEB.x264.mp4", fileSize: nil))
        await #expect(throws: (any Error).self, "an unlisted hash was added") {
            _ = try await service.addMagnet(hash: unlistedHash)
        }
    }

    @Test func aLinkNotInTheListIsStillRefused() throws {
        let fixture = try seriesFixture()
        let service = QADebridService(fixture: fixture)
        for own in fixture.streamURLs {
            #expect(DebridManager.admitsQAFixtureLink(own, from: service, qaEnabled: true), "\(own)")
        }
        let notListed = try NativeEngineFixtures.url("NativeAudioFLAC.mkv")
        #expect(!DebridManager.admitsQAFixtureLink(notListed, from: service, qaEnabled: true))
        #expect(!DebridManager.admitsQAFixtureLink(fixture.streamURLs[1], from: service, qaEnabled: false))
    }
}
