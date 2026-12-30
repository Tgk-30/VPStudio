import Foundation
import os

#if DEBUG
/// QA only (batch 40c, acceptance rows S03 and S10): a small cloud library
/// behind the QA debrid fixture, so the Debrid Cloud page, its file lists,
/// removal and the transfer lists (share and import) can be pressed without
/// an account. Nothing leaves the app.
///
/// On when `VPSTUDIO_QA_DEBRID_CLOUD_LIBRARY=1` in a DEBUG QA launch kept on
/// loopback (`VPSTUDIO_QA_LOOPBACK_ONLY=1`) that also configures the fixture
/// (`VPSTUDIO_QA_DEBRID_FIXTURE_*`, Real-Debrid or TorBox). Otherwise it is
/// refused with one `VPSTUDIO_QA_OVERRIDE_REFUSED` line on standard error.
/// None of this is compiled into release.
enum QACloudLibrary {
    static let variable = "VPSTUDIO_QA_DEBRID_CLOUD_LIBRARY"

    enum Outcome: Equatable, Sendable {
        case absent, on
        case refused(QALoopbackServiceOverride.Refusal)
    }

    static func evaluate(environment: QARuntimeOptions.EnvironmentSnapshot) -> Outcome {
        guard environment.value(variable) == "1" else { return .absent }
        guard environment.isQAEnabled, environment.value("VPSTUDIO_QA_LOOPBACK_ONLY") == "1" else {
            return .refused(.notLoopbackOnlyLaunch)
        }
        return .on
    }

    /// Whether `environment` turns the library on; one line goes to `log`.
    static func resolve(environment: QARuntimeOptions.EnvironmentSnapshot, log: (String) -> Void) -> Bool {
        switch evaluate(environment: environment) {
        case .absent:
            return false
        case .on:
            log("VPSTUDIO_QA_OVERRIDE_ACCEPTED variable=\(variable)")
            return true
        case .refused(let refusal):
            log("VPSTUDIO_QA_OVERRIDE_REFUSED variable=\(variable) reason=\(refusal.rawValue)")
            return false
        }
    }

    private static let launchValue: Bool = resolve(environment: QARuntimeOptions.environment) {
        FileHandle.standardError.write(Data(($0 + "\n").utf8))
    }
    private static let override = OSAllocatedUnfairLock<Bool?>(initialState: nil)

    /// Tests stand in for a launch; nil restores the launch environment's answer.
    static func setOverride(_ value: Bool?) { override.withLock { $0 = value } }

    static var isOn: Bool { override.withLock { $0 } ?? launchValue }
}

/// The library's contents for this process. Every connection the Settings
/// pages make builds a new service, so the library lives here, not in it.
actor QACloudLibraryState {
    static let shared = QACloudLibraryState()

    struct File: Sendable { let id: Int; let path: String }

    struct Item: Sendable {
        let id: String
        let title: String
        let hash: String
        let sizeBytes: Int64?
        let files: [File]
        /// Page reads left before the transfer is ready: 2 reads as Queued,
        /// then 1 as Downloading at half, then Finished. Nil: ready.
        var readsUntilReady: Int?
    }

    /// Hashes for the folder and the queued transfer. The single-file item
    /// uses the fixture's own hash, so the fixture's playback answers it.
    static let folderHash = String(repeating: "5a", count: 20)
    static let queuedHash = String(repeating: "6b", count: 20)

    private var items: [Item]?
    private var addedCount = 0

    func reset() {
        items = nil
        addedCount = 0
    }

    private func library(fixtureHash: String) -> [Item] {
        if let items { return items }
        let initial = [
            Item(id: "qa-cloud-harbor", title: "Harbor (2009)", hash: fixtureHash, sizeBytes: 1_200_000_000,
                 files: [File(id: 1, path: "Harbor.2009.1080p.WEB-DL.x264.mp4")], readsUntilReady: nil),
            Item(id: "qa-cloud-shorts", title: "Harbor Shorts", hash: Self.folderHash, sizeBytes: 640_000_000,
                 files: [File(id: 41, path: "Harbor Shorts/Northern Cut.mp4"),
                         File(id: 73, path: "Harbor Shorts/Southern Cut.mp4")], readsUntilReady: nil),
            Item(id: "qa-cloud-lighthouse", title: "Lighthouse (2011)", hash: Self.queuedHash, sizeBytes: 900_000_000,
                 files: [File(id: 5, path: "Lighthouse.2011.720p.WEB-DL.x264.mp4")], readsUntilReady: 3),
        ]
        items = initial
        return initial
    }

    /// One page read: the transfers as they are now, then one step closer to
    /// ready for anything still queued or downloading.
    func readPage(fixtureHash: String) throws -> [DebridCloudTransfer] {
        var current = library(fixtureHash: fixtureHash)
        let page = try current.map(Self.transfer)
        for index in current.indices {
            if let left = current[index].readsUntilReady {
                current[index].readsUntilReady = left > 1 ? left - 1 : nil
            }
        }
        items = current
        return page
    }

    func item(id: String, fixtureHash: String) -> Item? {
        library(fixtureHash: fixtureHash).first { $0.id == id }
    }

    func items(fixtureHash: String) -> [Item] { library(fixtureHash: fixtureHash) }

    func remove(id: String, fixtureHash: String) -> Bool {
        let current = library(fixtureHash: fixtureHash)
        guard current.contains(where: { $0.id == id }) else { return false }
        items = current.filter { $0.id != id }
        return true
    }

    /// An import adds a queued transfer with one video file. A hash already in
    /// the library is declined, as providers do.
    func add(hash: String, name: String?, fixtureHash: String) -> Bool {
        let current = library(fixtureHash: fixtureHash)
        guard !current.contains(where: { $0.hash == hash }) else { return false }
        addedCount += 1
        let title = name ?? "Imported transfer \(addedCount)"
        items = current + [Item(id: "qa-cloud-added-\(addedCount)", title: title, hash: hash, sizeBytes: nil,
                                files: [File(id: 1, path: "Imported.\(addedCount).mp4")], readsUntilReady: 3)]
        return true
    }

    static func transfer(_ item: Item) throws -> DebridCloudTransfer {
        let status: DebridCloudTransfer.Status
        let fraction: Double?
        switch item.readsUntilReady {
        case nil: (status, fraction) = (.finished, 1)
        case 1?: (status, fraction) = (.downloading, 0.5)
        default: (status, fraction) = (.queued, nil)
        }
        return try DebridCloudTransfer(id: item.id, title: item.title, sizeBytes: item.sizeBytes,
                                       status: status, fraction: fraction, hash: item.hash)
    }
}

/// The QA fixture service with the cloud library. Streaming, cache checks
/// and adds by magnet behave as `QADebridService`, except that the cache
/// check also answers "cached" for every hash in the library.
struct QACloudLibraryService: DebridCloudTransferRemoving, DebridCloudTransferAdding {
    let fixture: QADebridFixture
    private let streaming: QADebridService
    private let state: QACloudLibraryState

    init(fixture: QADebridFixture, state: QACloudLibraryState = .shared) {
        self.fixture = fixture
        self.streaming = QADebridService(fixture: fixture)
        self.state = state
    }

    var serviceType: DebridServiceType { fixture.serviceType }

    /// As `QADebridService.ownsFixtureLink`: only the fixture's own links.
    func ownsFixtureLink(_ url: URL) -> Bool { streaming.ownsFixtureLink(url) }

    func validateToken() async throws -> Bool { true }
    func getAccountInfo() async throws -> DebridAccountInfo {
        DebridAccountInfo(username: "qa-cloud-library", email: nil, premiumExpiry: nil, isPremium: true)
    }

    func checkCache(hashes: [String]) async throws -> [String: CacheStatus] {
        var result = try await streaming.checkCache(hashes: hashes)
        let library = Set(await state.items(fixtureHash: fixture.hash).map(\.hash))
        for hash in hashes {
            guard let normalized = DebridHashValidator.normalizedInfoHash(hash), library.contains(normalized) else { continue }
            result[normalized] = .cached(fileId: nil, fileName: nil, fileSize: nil)
        }
        return result
    }

    func addMagnet(hash: String) async throws -> String { try await streaming.addMagnet(hash: hash) }
    func selectFiles(torrentId: String, fileIds: [Int]) async throws {
        try await streaming.selectFiles(torrentId: torrentId, fileIds: fileIds)
    }
    func selectMatchingEpisodeFile(torrentId: String, seasonNumber: Int, episodeNumber: Int,
                                   resolvedFileNameHint: String?, resolvedFileSizeHint: Int64?) async throws -> Bool {
        try await streaming.selectMatchingEpisodeFile(torrentId: torrentId, seasonNumber: seasonNumber,
            episodeNumber: episodeNumber, resolvedFileNameHint: resolvedFileNameHint,
            resolvedFileSizeHint: resolvedFileSizeHint)
    }
    func getStreamURL(torrentId: String) async throws -> StreamInfo { try await streaming.getStreamURL(torrentId: torrentId) }
    func unrestrict(link: String) async throws -> URL { try await streaming.unrestrict(link: link) }

    func cloudTransfers(offset: Int) async throws -> DebridCloudTransferPage {
        guard offset == 0 else { throw DebridCloudTransferError.invalidPage }
        return try DebridCloudTransferPage(transfers: await state.readPage(fixtureHash: fixture.hash), offset: offset)
    }

    func cloudVideoFiles(in transfer: DebridCloudTransfer) async throws -> [DebridCloudVideoFile] {
        guard transfer.canBrowseVideoFiles, let item = await state.item(id: transfer.id, fixtureHash: fixture.hash),
              item.hash == transfer.hash, item.readsUntilReady == nil else {
            throw DebridCloudTransferError.transferChanged
        }
        return Self.choices(for: item, service: serviceType)
    }

    func getReadyStream(for reference: DebridReadyTransferReference) async throws -> StreamInfo {
        // Resuming the fixture's own transfer (not a library item): as QADebridService.
        if streaming.ownsFixtureTransfer(reference.torrentID) { return try await streaming.getReadyStream(for: reference) }
        guard reference.service == serviceType, !fixture.streamURLs.isEmpty,
              let item = await state.item(id: reference.torrentID, fixtureHash: fixture.hash), item.readsUntilReady == nil,
              let index = Self.choices(for: item, service: serviceType).firstIndex(where: { $0.reference == reference })
        else { throw DebridCloudTransferError.fileUnavailable }
        let file = Self.choices(for: item, service: serviceType)[index]
        return StreamInfo(streamURL: fixture.streamURLs[index % fixture.streamURLs.count], quality: .hd1080p, codec: .h264,
                          audio: .unknown, source: .unknown, hdr: .sdr, fileName: file.name, sizeBytes: nil,
                          debridService: serviceType.rawValue)
    }

    func removeCloudTransfer(_ transfer: DebridCloudTransfer, beforeRemoval: @Sendable () async throws -> Void) async throws {
        guard let item = await state.item(id: transfer.id, fixtureHash: fixture.hash), item.hash == transfer.hash else {
            throw DebridCloudTransferError.transferChanged
        }
        try await beforeRemoval()
        guard await state.remove(id: transfer.id, fixtureHash: fixture.hash) else {
            throw DebridCloudTransferError.removalUnconfirmed
        }
    }

    func addCloudTransfer(_ entry: DebridHashList.Entry) async throws {
        guard await state.add(hash: entry.id, name: entry.name, fixtureHash: fixture.hash) else {
            throw DebridError.httpError(400, "This transfer is already in the cloud.")
        }
    }

    private static func choices(for item: QACloudLibraryState.Item, service: DebridServiceType) -> [DebridCloudVideoFile] {
        DebridCloudVideoFile.choices(in: item.files.map {
            .init(id: $0.id, path: $0.path, matchName: ($0.path as NSString).lastPathComponent, size: nil)
        }, service: service, torrentID: item.id, hash: item.hash)
    }
}
#endif
