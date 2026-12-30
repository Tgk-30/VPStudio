import Foundation
import Testing
@testable import VPStudio

private actor DownloadSecuritySecretStore: SecretStore {
    private var values: [String: String] = [:]

    func setSecret(_ secret: String, for key: String) async throws { values[key] = secret }
    func getSecret(for key: String) async throws -> String? { values[key] }
    func deleteSecret(for key: String) async throws { values[key] = nil }
    func deleteAllSecrets() async throws { values.removeAll() }
    func value(for key: String) -> String? { values[key] }
}

private final class ImportGenerationSequence: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [UInt64]

    init(_ values: [UInt64]) { self.values = values }

    func next() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        guard values.count > 1 else { return values.first ?? 0 }
        return values.removeFirst()
    }
}

@Suite("Download/import/media security", .serialized)
struct DownloadImportMediaSecurityTests {
    @Test func directTransportStateUsesSecretStoreAndSQLiteIsRedacted() async throws {
        let (database, directory) = try await makeDatabase()
        defer { try? FileManager.default.removeItem(at: directory) }
        let secretStore = DownloadSecuritySecretStore()
        let manager = DownloadManager(
            database: database,
            downloadsDirectory: directory.appendingPathComponent("Downloads", isDirectory: true),
            performer: { _, _, _ in
                try await Task.sleep(for: .seconds(30))
                throw CancellationError()
            },
            secretStore: secretStore,
            resumePersistedDownloadsOnInit: false
        )
        let stream = StreamInfo(
            streamURL: URL(string: "https://93.184.216.34/signed/movie.mp4?token=secret")!,
            quality: .hd1080p,
            codec: .h264,
            audio: .aac,
            source: .webDL,
            hdr: .sdr,
            fileName: "movie.mp4",
            sizeBytes: 1_024,
            debridService: "direct"
        )

        let task = try await manager.enqueueDownload(stream: stream, mediaId: "movie-1", episodeId: nil)
        let stored = try #require(try await database.fetchDownloadTask(id: task.id))
        #expect(stored.persistedStreamURL == nil)
        #expect(stored.resumeData == nil)
        let secret = try #require(await secretStore.value(for: "downloads.transport.\(task.id)"))
        #expect(secret.contains("token=secret"))
        await manager.shutdownAndAwaitAllJobs()
    }

    @Test func unknownDownloadIsRejectedWhenActualFileCrossesHardCeiling() async throws {
        let (database, directory) = try await makeDatabase()
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = DownloadManager(
            database: database,
            downloadsDirectory: directory.appendingPathComponent("Downloads", isDirectory: true),
            performer: { _, progress, _ in
                let temporary = directory.appendingPathComponent(UUID().uuidString)
                try Data(repeating: 0x41, count: 11).write(to: temporary)
                progress(11, 11, NSURLSessionTransferSizeUnknown)
                let url = URL(string: "https://93.184.216.34/movie.mp4")!
                return (temporary, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            },
            minimumFreeSpaceBufferBytes: 0,
            maximumTransferBytes: 10,
            availableDiskSpace: { _ in 1_000_000 },
            resumePersistedDownloadsOnInit: false
        )
        let stream = StreamInfo(
            streamURL: URL(string: "https://93.184.216.34/movie.mp4")!,
            quality: .unknown,
            codec: .unknown,
            audio: .unknown,
            source: .unknown,
            hdr: .sdr,
            fileName: "movie.mp4",
            sizeBytes: nil,
            debridService: "direct"
        )

        let task = try await manager.enqueueDownload(stream: stream, mediaId: "movie-2", episodeId: nil)
        let failed = try await waitForDownload(id: task.id, status: .failed, database: database)
        #expect(failed.errorMessage?.contains("safe limit") == true)
        #expect(failed.destinationPath == nil)
        await manager.shutdownAndAwaitAllJobs()
    }

    @Test func maximumDeclaredSizeFailsWithoutIntegerOverflow() async throws {
        let (database, directory) = try await makeDatabase()
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = DownloadManager(
            database: database,
            downloadsDirectory: directory,
            performer: { _, _, _ in throw CancellationError() },
            resumePersistedDownloadsOnInit: false
        )
        let stream = StreamInfo(
            streamURL: URL(string: "https://93.184.216.34/movie.mp4")!,
            quality: .unknown,
            codec: .unknown,
            audio: .unknown,
            source: .unknown,
            hdr: .sdr,
            fileName: "movie.mp4",
            sizeBytes: Int64.max,
            debridService: "direct"
        )

        await #expect(throws: DownloadTransferError.self) {
            _ = try await manager.enqueueDownload(stream: stream, mediaId: "movie-3", episodeId: nil)
        }
    }

    @Test func downloadMediaAllowlistRejectsExecutableAndKeepsNormalVideoTypes() {
        #expect(DownloadedMediaTypePolicy.allows(fileName: "feature.MKV"))
        #expect(DownloadedMediaTypePolicy.allows(fileName: "feature.mp4"))
        #expect(!DownloadedMediaTypePolicy.allows(fileName: "installer.pkg"))
        #expect(!DownloadedMediaTypePolicy.allows(fileName: "launch.command"))
        #expect(!DownloadedMediaTypePolicy.allows(fileName: "shortcut.webloc"))
    }

    @Test func extremeEpisodeCoordinatesNeverTrapSortKey() {
        let positive = DownloadTask(
            mediaId: "series-1",
            fileName: "episode.mp4",
            seasonNumber: Int.max,
            episodeNumber: Int.max
        )
        let negative = DownloadTask(
            mediaId: "series-1",
            fileName: "episode.mp4",
            seasonNumber: Int.min,
            episodeNumber: Int.min
        )
        #expect(positive.episodeSortKey == Int.max)
        #expect(negative.episodeSortKey == Int.min)
    }

    @Test func nanRatingIsIgnoredWithoutCrashingLegitimateRowImport() async throws {
        let (database, directory) = try await makeDatabase()
        defer { try? FileManager.default.removeItem(at: directory) }
        let csvURL = directory.appendingPathComponent("nan.csv")
        try "Const,Your Rating,Title,Title Type\ntt0133093,nan,The Matrix,movie\n"
            .write(to: csvURL, atomically: true, encoding: .utf8)

        let summary = try await LibraryCSVImportService(database: database).importCSV(from: csvURL)
        #expect(summary.rowsImported == 1)
        #expect(summary.ratingsImported == 0)
        #expect(try await database.fetchTasteEvents(eventType: .rated, limit: 10).isEmpty)
    }

    @Test func oversizedFieldIsRejectedBeforeObjectAmplification() async throws {
        let (database, directory) = try await makeDatabase()
        defer { try? FileManager.default.removeItem(at: directory) }
        let csvURL = directory.appendingPathComponent("wide.csv")
        let oversizedTitle = String(repeating: "A", count: LibraryCSVImportService.maximumFieldCharacters + 1)
        try "Const,Title\ntt0133093,\(oversizedTitle)\n"
            .write(to: csvURL, atomically: true, encoding: .utf8)

        await #expect(throws: LibraryCSVImportError.resourceLimitExceeded) {
            _ = try await LibraryCSVImportService(database: database).importCSV(from: csvURL)
        }
    }

    @Test func mutationGenerationRejectsStaleImportBeforeTransaction() async throws {
        let (database, directory) = try await makeDatabase()
        defer { try? FileManager.default.removeItem(at: directory) }
        let csvURL = directory.appendingPathComponent("stale.csv")
        try "Const,Title\ntt0133093,The Matrix\n"
            .write(to: csvURL, atomically: true, encoding: .utf8)
        let sequence = ImportGenerationSequence([7, 8])
        let service = LibraryCSVImportService(database: database, mutationGeneration: { sequence.next() })

        await #expect(throws: LibraryCSVImportError.staleImport) {
            _ = try await service.importCSV(from: csvURL)
        }
        #expect(try await database.fetchLibraryEntries(listType: .watchlist).isEmpty)
    }

    @Test func formulaNeutralizationCoversControlAndFullWidthPrefixes() {
        #expect(LibraryCSVExportService.neutralizeSpreadsheetFormula(in: "=1+1") == "'=1+1")
        #expect(LibraryCSVExportService.neutralizeSpreadsheetFormula(in: "\r=1+1") == "'\r=1+1")
        #expect(LibraryCSVExportService.neutralizeSpreadsheetFormula(in: "  \u{FF1D}1+1") == "'  \u{FF1D}1+1")
        #expect(LibraryCSVExportService.neutralizeSpreadsheetFormula(in: "A normal title") == "A normal title")
    }

    @Test func hostileTextParsersStayBoundedAndPreserveLegitimateControls() {
        let bracketFlood = "Movie.2026.1080p-GROUP" + String(repeating: "[x]", count: 2_000)
        #expect(ReleaseNameParser.releaseGroup(from: bracketFlood) == "GROUP")
        let oversizedBracketFlood = "Movie.2026.1080p-GROUP" + String(repeating: "[x]", count: 20_000)
        #expect(ReleaseNameParser.releaseGroup(from: oversizedBracketFlood) == nil)

        let malformedVTT = "WEBVTT\n\n00:00:01.000 --> 00:00:02.000\n" + String(repeating: "<", count: 100_000)
        let cues = SubtitleParser.parseVTT(malformedVTT)
        #expect(cues.count == 1)
        #expect(cues[0].text.count <= SubtitleParser.maximumCueTextCharacters)

        let normalASS = "Dialogue: 0,0:00:01.00,0:00:02.00,Default,,0,0,0,,{\\i1}Hello{\\i0}"
        #expect(SubtitleParser.parseASS(normalASS).first?.text == "Hello")
    }

    @Test func identityPoliciesRejectTitleOnlyAliasGrafting() {
        let hydrated = MediaItem(id: "movie-omdb-tt0087182", type: .movie, title: "Dune", year: 1984)
        let preview = MediaPreview(
            id: "movie-tmdb-438631",
            type: .movie,
            title: "Dune",
            year: 2021,
            tmdbId: 438631
        )
        #expect(DetailMediaIdentityPolicy.mediaItemPreservingLegacyAliases(hydrated, preview: preview).tmdbId == nil)

        let requested = MediaItem(id: "movie-tmdb-438631", type: .movie, title: "Dune", year: 2021, tmdbId: 438631)
        #expect(!LibraryMetadataHydrationPolicy.identitiesAreCompatible(
            hydrated: hydrated,
            requestedItem: requested,
            knownTMDBID: 438631
        ))
    }

    @Test func detailTimeoutReturnsWithoutAwaitingTheStalledOperation() async {
        let stalled = Task<Void, Never> {
            try? await Task.sleep(for: .seconds(30))
        }
        defer { stalled.cancel() }
        let clock = ContinuousClock()
        let startedAt = clock.now

        let outcome = await DetailTaskTimeoutPolicy.wait(for: stalled, timeout: .milliseconds(10))

        #expect(outcome == .timedOut)
        #expect(startedAt.duration(to: clock.now) < .seconds(1))
    }

    @Test func folderRenderingPolicyDeduplicatesAndBoundsRemotePopulation() {
        let folders = (0..<400).map { index in
            LibraryFolder(
                id: index < 2 ? "duplicate" : "folder-\(index)",
                name: "Folder \(index)",
                parentId: nil,
                listType: .watchlist,
                folderKind: .manual,
                isSystem: false,
                sortOrder: index,
                createdAt: Date(),
                updatedAt: Date()
            )
        }
        let bounded = LibraryFolderSelectionPolicy.boundedUniqueFolders(folders)
        #expect(bounded.count == LibraryFolderSelectionPolicy.maximumVisibleFolderCount)
        #expect(Set(bounded.map(\.id)).count == bounded.count)
    }

    private func makeDatabase() async throws -> (DatabaseManager, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("vpstudio-security-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        return (database, directory)
    }

    private func waitForDownload(
        id: String,
        status: DownloadStatus,
        database: DatabaseManager
    ) async throws -> DownloadTask {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while ContinuousClock.now < deadline {
            if let task = try await database.fetchDownloadTask(id: id), task.status == status {
                return task
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw CancellationError()
    }
}
