import Foundation
import Testing
@testable import VPStudio

/// The QA cloud library (batch 40c, acceptance rows S03 and S10): the debrid
/// fixture with three cloud items, one a folder, a transfer that becomes
/// ready over page reads, removal, imports and a cached-hash answer. It is
/// refused outside a QA launch kept on loopback. Its answers reach the
/// Debrid Cloud page's model through the real DebridManager. No player and
/// no network; the playback request only names the fixture's local file.
@MainActor
@Suite("QA cloud library fixture", .serialized)
struct QACloudLibraryFixtureTests {
    private let hash = String(repeating: "3d", count: 20)

    private func fixture() throws -> QADebridFixture {
        let file = try NativeEngineFixtures.url("Harbor.2009.3D.1080p.BluRay.x264.mp4")
        return QADebridFixture(hash: hash, serviceType: .realDebrid, streamURLs: [file],
                               fileName: "Harbor.2009.3D.1080p.BluRay.x264.mp4")
    }

    private func manager(_ factory: @escaping DebridServiceFactory) async throws -> (DebridManager, DebridCloudTransferAccount) {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let manager = DebridManager(database: database, secretStore: TestSecretStore(), serviceFactory: factory)
        _ = try await manager.persistConfiguration(.init(id: "qa-cloud", serviceType: .realDebrid, apiTokenRef: ""),
                                                   token: "qa-fixture-token")
        let config = try #require(try await database.fetchAllDebridConfigs().first { $0.id == "qa-cloud" })
        return (manager, try #require(DebridCloudTransferAccount(config: config)))
    }

    /// A manager whose fixture service has its own, fresh library.
    private func libraryManager() async throws -> (DebridManager, DebridCloudTransferAccount) {
        let fixture = try fixture()
        let state = QACloudLibraryState()
        return try await manager { _, _ in QACloudLibraryService(fixture: fixture, state: state) }
    }

    private func load(_ model: DebridCloudTransfersModel, _ manager: DebridManager,
                      _ account: DebridCloudTransferAccount) async {
        await model.load(fromStart: true) { try await manager.cloudTransferConnection(for: account) }
    }

    @Test func theLibraryIsRefusedOutsideALoopbackOnlyQALaunch() {
        var lines: [String] = []
        let variable = QACloudLibrary.variable
        #expect(!QACloudLibrary.resolve(environment: .init([variable: "1"])) { lines.append($0) })
        #expect(!QACloudLibrary.resolve(environment: .init([variable: "1", "VPSTUDIO_QA_LOOPBACK_ONLY": "0"])) {
            lines.append($0)
        })
        #expect(lines == Array(repeating: "VPSTUDIO_QA_OVERRIDE_REFUSED variable=\(variable) reason=not-a-loopback-only-qa-launch",
                               count: 2))
        lines = []
        #expect(!QACloudLibrary.resolve(environment: .init([:])) { lines.append($0) })
        #expect(!QACloudLibrary.resolve(environment: .init([variable: "0", "VPSTUDIO_QA_LOOPBACK_ONLY": "1"])) {
            lines.append($0)
        })
        #expect(lines.isEmpty)
        #expect(QACloudLibrary.resolve(environment: .init([variable: "1", "VPSTUDIO_QA_LOOPBACK_ONLY": "1"])) {
            lines.append($0)
        })
        #expect(lines == ["VPSTUDIO_QA_OVERRIDE_ACCEPTED variable=\(variable)"])
    }

    @Test func onlyAnAcceptedLaunchGivesTheFixtureACloudLibrary() async throws {
        let fixture = try fixture()
        DebridManager.setQAFixtureProvider { fixture }
        defer { DebridManager.resetQAFixtureProvider(); QACloudLibrary.setOverride(nil) }

        QACloudLibrary.setOverride(false)
        #expect(DebridManager.liveServiceFactory(type: .realDebrid, token: "qa") is QADebridService)
        let (plain, account) = try await manager(DebridManager.liveServiceFactory)
        await #expect(throws: DebridCloudTransferError.disconnected) {
            _ = try await plain.cloudTransferConnection(for: account)
        }

        QACloudLibrary.setOverride(true)
        let service = DebridManager.liveServiceFactory(type: .realDebrid, token: "qa")
        #expect(service is QACloudLibraryService)
        // The fixture's own file stays admitted for ordinary playback.
        #expect(DebridManager.admitsQAFixtureLink(fixture.streamURLs[0], from: service, qaEnabled: true))
        #expect(!DebridManager.admitsQAFixtureLink(URL(fileURLWithPath: "/tmp/other.mp4"), from: service, qaEnabled: true))
        #expect(!DebridManager.admitsQAFixtureLink(fixture.streamURLs[0], from: service, qaEnabled: false))
        // Other services are untouched.
        #expect(!(DebridManager.liveServiceFactory(type: .allDebrid, token: "qa") is QACloudLibraryService))
    }

    @Test func thePageShowsThreeItemsAndTheQueuedOneBecomesReady() async throws {
        let (manager, account) = try await libraryManager()
        let model = DebridCloudTransfersModel()

        await load(model, manager, account)
        #expect(model.rows.map(\.title) == ["Harbor (2009)", "Harbor Shorts", "Lighthouse (2011)"])
        #expect(model.rows.map(\.status) == [.finished, .finished, .queued])
        #expect(model.supportsRemoval)
        #expect(model.message == nil)

        await load(model, manager, account)
        #expect(model.rows.last?.status == .queued)
        await load(model, manager, account)
        #expect(model.rows.last?.status == .downloading)
        #expect(model.rows.last?.progress == 0.5)
        #expect(model.rows.last?.canBrowseVideoFiles == false)
        await load(model, manager, account)
        #expect(model.rows.last?.status == .finished)
        #expect(model.rows.last?.canBrowseVideoFiles == true)
    }

    @Test func theFolderListsTwoFilesAndOneOpensTheFixtureFile() async throws {
        let (manager, account) = try await libraryManager()
        let connection = try await manager.cloudTransferConnection(for: account)
        let page = try await connection.provider.cloudTransfers(offset: 0)
        let folder = try #require(page.transfers.first { $0.title == "Harbor Shorts" })
        let browser = DebridCloudFileBrowser(transfer: folder, identity: connection.identity)

        let files = try await manager.cloudVideoFiles(for: browser)
        #expect(files.map(\.name) == ["Northern Cut.mp4", "Southern Cut.mp4"])
        #expect(files.allSatisfy { $0.folder == "Harbor Shorts" })

        let request = try await manager.cloudPlaybackRequest(for: try #require(files.first), in: browser)
        #expect(request.stream.streamURL == (try fixture()).streamURLs[0])
        #expect(request.stream.fileName == "Northern Cut.mp4")
        #expect(request.playbackScope == .cloudTransfer)

        // A transfer that isn't ready has no files to open yet.
        let queued = try #require(page.transfers.first { $0.title == "Lighthouse (2011)" })
        await #expect(throws: DebridCloudTransferError.transferChanged) {
            _ = try await manager.cloudVideoFiles(for: DebridCloudFileBrowser(transfer: queued, identity: connection.identity))
        }
    }

    @Test func libraryHashesAnswerCachedAndOthersDoNot() async throws {
        let (manager, account) = try await libraryManager()
        let provider = try await manager.cloudTransferConnection(for: account).provider
        let other = String(repeating: "7c", count: 20)
        let answer = try await provider.checkCache(hashes: [hash, QACloudLibraryState.folderHash,
                                                            QACloudLibraryState.queuedHash, other])
        for cached in [hash, QACloudLibraryState.folderHash, QACloudLibraryState.queuedHash] {
            guard case .cached? = answer[cached] else { Issue.record("\(cached) is not cached: \(String(describing: answer[cached]))"); continue }
        }
        guard case .notCached? = answer[other] else { Issue.record("an unknown hash was cached"); return }
    }

    @Test func removalAndImportChangeTheNextPage() async throws {
        let (manager, account) = try await libraryManager()
        let model = DebridCloudTransfersModel()
        await load(model, manager, account)
        let connection = try await manager.cloudTransferConnection(for: account)
        let harbor = try #require(model.rows.first { $0.title == "Harbor (2009)" })

        try await manager.removeCloudTransfer(DebridCloudRemovalRequest(transfer: harbor, identity: connection.identity))
        await load(model, manager, account)
        #expect(model.rows.map(\.title) == ["Harbor Shorts", "Lighthouse (2011)"])

        let adding = try #require(connection.provider as? any DebridCloudTransferAdding)
        let imported = try #require(DebridHashList.Entry(hash: String(repeating: "8d", count: 20), name: "Imported Film"))
        try await adding.addCloudTransfer(imported)
        let duplicate = try #require(DebridHashList.Entry(hash: QACloudLibraryState.folderHash, name: "Harbor Shorts"))
        await #expect(throws: DebridError.self) { try await adding.addCloudTransfer(duplicate) }

        await load(model, manager, account)
        #expect(model.rows.map(\.title) == ["Harbor Shorts", "Lighthouse (2011)", "Imported Film"])
        #expect(model.rows.last?.status == .queued)
    }
}
