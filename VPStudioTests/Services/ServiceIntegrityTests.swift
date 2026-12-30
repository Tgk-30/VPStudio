import Foundation
import os
import Testing
@testable import VPStudio

@Suite("Service file and request integrity")
struct ServiceIntegrityTests {
    private static func stream() -> StreamInfo {
        StreamInfo(streamURL: URL(string: "https://8.8.8.8/movie")!, quality: .hd1080p, codec: .h264,
                   audio: .aac, source: .webDL, hdr: .sdr, fileName: "Movie.mkv", sizeBytes: 512,
                   debridService: DebridServiceType.torBox.rawValue,
                   recoveryContext: StreamRecoveryContext(infoHash: String(repeating: "a", count: 40),
                                                          preferredService: .torBox, torrentId: "42"))
    }

    private func database() async throws -> DatabaseManager {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        return database
    }

    private func finished(_ database: DatabaseManager, _ id: String) async throws -> DownloadTask {
        for _ in 0..<200 {
            if let row = try await database.fetchDownloadTask(id: id), row.status.isTerminal { return row }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw URLError(.timedOut)
    }

    private static func body(bytes: Int = 512) throws -> (URL, URLResponse) {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data(repeating: 1, count: bytes).write(to: temp)
        return (temp, HTTPURLResponse(url: stream().streamURL, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }

    @Test func previouslyTruncatedCopyIsNotPlayable() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("Movie.mkv")
        try Data(repeating: 1, count: 32).write(to: url)
        let task = DownloadTask(mediaId: "movie", fileName: url.lastPathComponent, status: .completed,
                                bytesWritten: 32, totalBytes: 32, destinationPath: url.path, expectedBytes: 50_000_000)
        #expect(DownloadPlaybackPolicy.validatedCopy(task, in: dir) == nil)
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    @Test func shortSuccessDoesNotReplaceKnownSize() async throws {
        let db = try await database()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let manager = DownloadManager(database: db, downloadsDirectory: dir, performer: { _, progress, _ in
            progress(32, 32, 32)
            return try Self.body(bytes: 32)
        }, resumePersistedDownloadsOnInit: false)
        var stream = Self.stream()
        stream.sizeBytes = 50_000_000
        let task = try await manager.enqueueDownload(stream: stream, mediaId: "movie", episodeId: nil)
        let row = try await finished(db, task.id)
        #expect(row.status == .failed)
        #expect(row.totalBytes == stream.sizeBytes)
        #expect(row.destinationPath == nil)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(stream.fileName).path))
        await manager.shutdownAndAwaitAllJobs()
    }

    @Test(arguments: [URLError.Code.timedOut, .networkConnectionLost, .cannotFindHost, .serverCertificateUntrusted])
    func networkFailureKeepsPartialTransfer(code: URLError.Code) async throws {
        let db = try await database()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let resume = Data([1, 2, 3])
        let attempts = OSAllocatedUnfairLock(initialState: [Bool]())
        let refreshes = OSAllocatedUnfairLock(initialState: 0)
        let manager = DownloadManager(database: db, downloadsDirectory: dir, performer: { request, _, _ in
            let count = attempts.withLock { $0.append(request.resumeData == resume); return $0.count }
            if count == 1 {
                throw URLError(code, userInfo: [NSURLSessionDownloadTaskResumeData: resume])
            }
            return try Self.body()
        }, streamRefresher: { _ in
            refreshes.withLock { $0 += 1 }
            return Self.stream()
        }, resumePersistedDownloadsOnInit: false)
        let task = try await manager.enqueueDownload(stream: Self.stream(), mediaId: "movie", episodeId: nil)
        let failed = try await finished(db, task.id)
        #expect(failed.status == .failed)
        #expect(failed.resumeData == nil)
        if failed.status == .failed {
            try await manager.retryDownload(id: task.id)
            let completed = try await finished(db, task.id)
            #expect(completed.status == .completed)
        }
        #expect(attempts.withLock { $0 } == [false, true])
        #expect(refreshes.withLock { $0 } == 0)
        await manager.shutdownAndAwaitAllJobs()
    }

    @Test(arguments: ["name", "size", "provider", "transfer", "403", "410", "451"])
    func renewalRequiresTheSameFile(scenario: String) async throws {
        let db = try await database()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        let renewals = OSAllocatedUnfairLock(initialState: [Bool]())
        let manager = DownloadManager(database: db, downloadsDirectory: dir, performer: { _, _, _ in
            let count = attempts.withLock { $0 += 1; return $0 }
            if count == 1 { throw DownloadTransferError.badHTTPStatus(Int(scenario) ?? 403) }
            return try Self.body()
        }, streamRefresher: { context in
            renewals.withLock { $0.append(context.reuseExistingTransferOnly == true) }
            var stream = Self.stream()
            stream.recoveryContext = context
            switch scenario {
            case "name": stream.fileName = "Sample.mkv"
            case "size": stream.sizeBytes = 1024
            case "provider": stream.debridService = DebridServiceType.realDebrid.rawValue
            case "transfer": stream.recoveryContext?.torrentId = "43"
            default: break
            }
            return stream
        }, resumePersistedDownloadsOnInit: false)
        let task = try await manager.enqueueDownload(stream: Self.stream(), mediaId: "movie", episodeId: nil)
        let row = try await finished(db, task.id)
        let matching = Int(scenario) != nil
        #expect(row.status == (matching ? .completed : .failed))
        #expect(attempts.withLock { $0 } == (matching ? 2 : 1))
        #expect(renewals.withLock { $0 } == [true])
        #expect(row.recoveryContext?.resolvedFileName == "Movie.mkv")
        #expect(row.recoveryContext?.torrentId == "42")
        await manager.shutdownAndAwaitAllJobs()
    }

    @Test func legacyProviderBodyIsNotDisplayed() async throws {
        let db = try await database()
        let task = DownloadTask(mediaId: "movie", fileName: "Movie.mkv", status: .failed,
                                errorMessage: "HTTP 502: gateway echoed https://example.invalid/private")
        try await db.saveDownloadTask(task)
        let manager = DownloadManager(database: db, resumePersistedDownloadsOnInit: false)
        let rows = try await manager.listDownloads()
        let message = try #require(rows.first?.errorMessage)
        #expect(message.contains("502"))
        #expect(!message.contains("gateway echoed"))
        await manager.shutdownAndAwaitAllJobs()
    }

    @Test func startupErrorDoesNotPersistProviderBody() async throws {
        let db = try await database()
        let stream = Self.stream()
        let context = try #require(stream.recoveryContext).enrichedForDownloadPersistence(
            fileName: stream.fileName, sizeBytes: stream.sizeBytes, debridService: stream.debridService)
        let task = DownloadTask(mediaId: "movie", streamURL: nil, fileName: stream.fileName, status: .queued,
                                recoveryContextJSON: try context.jsonString(), expectedBytes: stream.sizeBytes)
        try await db.saveDownloadTask(task)
        let error = DebridError.httpError(502, "gateway echoed https://example.invalid/private")
        let manager = DownloadManager(database: db, performer: { _, _, _ in
            Issue.record("A failed resolution must not reach the performer")
            throw URLError(.badURL)
        }, streamRefresher: { _ in throw error })
        let row = try await finished(db, task.id)
        let message = try #require(row.errorMessage)
        #expect(row.status == .failed)
        #expect(message.contains("502"))
        #expect(!message.contains("gateway echoed"))
        #expect(!message.contains("https://"))
        #expect(!error.localizedDescription.contains("gateway echoed"))
        await manager.shutdownAndAwaitAllJobs()
    }

    @Test(arguments: [false, true])
    func movieSelectionSkipsSamplesAndArchives(archiveOnly: Bool) async throws {
        let files = archiveOnly ? [("Archive.rar", 2000)] : [("Sample.mkv", 20), ("Archive.rar", 2000), ("Feature.MKV", 900)]
        let session = URLProtocolHarness.makeSession { request in
            let url = try #require(request.url)
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let entries = files.enumerated().map { index, file in
                #"{"id":\#(index + 1),"name":"\#(file.0)","filename":"\#(file.0)","size":\#(file.1),"link":"https://8.8.8.8/\#(file.0)","downloadUrl":"https://8.8.8.8/\#(file.0)"}"#
            }.joined(separator: ",")
            let body: String
            switch url.lastPathComponent {
            case "status" where url.path.contains("/magnet/"):
                body = #"{"status":"success","data":{"statusCode":4,"links":[\#(entries)]}}"#
            case "unlock":
                let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
                let link = try #require(items?.first { $0.name == "link" }?.value)
                body = #"{"status":"success","data":{"link":"\#(link)"}}"#
            case "status": body = #"{"status":"downloaded"}"#
            case "31":
                let links = files.map { file -> String in
                    var parts = URLComponents(string: "https://8.8.8.8/" + file.0)!
                    parts.queryItems = [URLQueryItem(name: "size", value: String(file.1))]
                    return "\"\(parts.string!)\""
                }
                body = "[\(links.joined(separator: ","))]"
            case "list": body = #"{"success":true,"value":[{"downloadPercent":100,"files":[\#(entries)]}]}"#
            case "mylist": body = #"{"success":true,"data":{"id":31,"download_finished":true,"files":[\#(entries)]}}"#
            case "requestdl":
                let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
                let id = try #require(items?.first { $0.name == "file_id" }?.value.flatMap(Int.init))
                try #require(id > 0 && id <= files.count)
                let file = files[id - 1]
                body = #"{"success":true,"data":"https://8.8.8.8/\#(file.0)"}"#
            default: throw URLError(.unsupportedURL)
            }
            return (response, Data(body.utf8))
        }
        defer { session.invalidateAndCancel() }
        let providers: [any DebridScopedLinkProviding] = [
            AllDebridService(apiToken: "fixture", session: session), DebridLinkService(apiToken: "fixture", session: session),
            OffcloudService(apiToken: "fixture", session: session), TorBoxService(apiToken: "fixture", session: session)
        ]
        for provider in providers {
            if archiveOnly {
                await #expect(throws: DebridError.self) {
                    _ = try await provider.getStreamURL(torrentId: "31", selection: .movie)
                }
            } else {
                let stream = try await provider.getStreamURL(torrentId: "31", selection: .movie)
                #expect(stream.fileName == "Feature.MKV")
                #expect(stream.streamURL.lastPathComponent == "Feature.MKV")
            }
        }
    }

    /// Offcloud lists links without sizes. With nothing to rank by, a file
    /// labelled as a sample or trailer must not win on listing order alone.
    @Test func aSampleListedFirstDoesNotPlayWhenSizesAreUnknown() {
        func pick(_ names: [String]) -> String? {
            DebridMovieFile.preferred(in: names, name: { $0 }, size: { _ in nil })
        }
        #expect(pick(["Movie.2019.1080p-Sample.mkv", "sample.mkv", "Movie.2019.1080p.mkv", "Trailer.mp4"]) == "Movie.2019.1080p.mkv")
        #expect(pick(["Movie.2019.1080p.mkv", "sample.mkv"]) == "Movie.2019.1080p.mkv")
        // Not a label: the word is part of another word.
        #expect(pick(["Resampled.Cut.mkv", "Other.mkv"]) == "Resampled.Cut.mkv")
        // Every file carries the label: listing order is all there is.
        #expect(pick(["The.Sample.2021.mkv", "sample.mkv"]) == "The.Sample.2021.mkv")
        // A known size still decides before any label.
        let sized: [(name: String, bytes: Int64)] = [("Movie.Sample.Edition.mkv", 900), ("Bonus.mkv", 20)]
        #expect(DebridMovieFile.preferred(in: sized, name: { $0.name }, size: { $0.bytes })?.name == "Movie.Sample.Edition.mkv")
    }

    @Test(arguments: [1, 2, 3])
    func realDebridRequiresAlignedSelectedFiles(linkCount: Int) async throws {
        let unlocks = OSAllocatedUnfairLock(initialState: 0)
        let session = URLProtocolHarness.makeSession { request in
            let url = try #require(request.url)
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let body: String
            if url.path.hasSuffix("/info/31") {
                let links = (1...linkCount).map { "\"https://8.8.8.8/\($0)\"" }.joined(separator: ",")
                body = """
                {"id":"31","status":"downloaded","files":[
                  {"id":1,"path":"Sample.mkv","bytes":20,"selected":1},
                  {"id":2,"path":"Feature.mkv","bytes":900,"selected":1}
                ],"links":[\(links)]}
                """
            } else {
                unlocks.withLock { $0 += 1 }
                body = #"{"id":"2","filename":"Feature.mkv","filesize":900,"download":"https://8.8.8.8/Feature.mkv"}"#
            }
            return (response, Data(body.utf8))
        }
        defer { session.invalidateAndCancel() }
        let service = RealDebridService(apiToken: "fixture", session: session)
        if linkCount == 2 {
            let stream = try await service.getStreamURL(torrentId: "31")
            #expect(stream.fileName == "Feature.mkv")
        } else {
            await #expect(throws: DebridError.self) { _ = try await service.getStreamURL(torrentId: "31") }
        }
        #expect(unlocks.withLock { $0 } == (linkCount == 2 ? 1 : 0))
    }

    @Test func subtitleSearchRejectsContradictoryRows() async throws {
        let session = URLProtocolHarness.makeSession { request in
            let url = try #require(request.url)
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let rows = [("en", 1, 4), ("en", 2, 5), ("fr", 1, 5), ("en", 1, 5)].enumerated().map { index, row in
                #"{"id":\#(index + 1),"attributes":{"language":"\#(row.0)","feature_details":{"season_number":\#(row.1),"episode_number":\#(row.2)},"files":[{"file_id":\#(index + 1),"file_name":"dialogue.srt"}]}}"#
            }
            return (response, Data("{\"data\":[\(rows.joined(separator: ","))]}".utf8))
        }
        defer { session.invalidateAndCancel() }
        let service = OpenSubtitlesService(apiKey: "fixture", session: session)
        let results = try await service.search(imdbId: "tt1234567", season: 1, episode: 5, languages: ["en"])
        #expect(results.compactMap(\.fileId) == [4])
    }

    @Test func torznabIMDbSearchRejectsOtherEpisodes() async throws {
        let session = URLProtocolHarness.makeSession { request in
            let url = try #require(request.url)
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            #expect(items?.first { $0.name == "t" }?.value == "tvsearch")
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let xml = """
            <rss><channel>
            <item><title>Show S01E01</title><guid>aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa</guid><size>1000</size></item>
            <item><title>Show S01E03</title><guid>bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb</guid><size>2000</size></item>
            </channel></rss>
            """
            return (response, Data(xml.utf8))
        }
        defer { session.invalidateAndCancel() }
        let indexer = TorznabIndexer(name: "Torznab", baseURL: "https://8.8.8.8", session: session)
        let results = try await indexer.search(imdbId: "tt1234567", type: .series, season: 1, episode: 3)
        #expect(results.map(\.title) == ["Show S01E03"])
    }
}
