import Foundation
import Network
import Testing
@testable import VPStudio

/// S6 of the review of candidate 100: what a download sends, seen by a server on this device. The cookie, the
/// credential and the names are made up here; nothing in the shared stores is read or listed.
@Suite("Download session isolation", .serialized)
struct DownloadSessionIsolationTests {
    private static let film = Data((0..<400_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })

    @Test func aFreshDownloadCarriesNoStoredCookieAndLeavesNone() async throws {
        let bench = try await Bench()
        defer { bench.close() }
        let shared = try bench.plantCookie()
        defer { HTTPCookieStorage.shared.deleteCookie(shared) }
        let task = try await bench.download("/film.mp4", viewer: "one")
        #expect(try await bench.finished(task) == .completed)
        let requests = bench.server.requests
        #expect(!requests.isEmpty && requests.allSatisfy { $0.isClean && $0.agent == "viewer-one" })
        let kept = HTTPCookieStorage.shared.cookies(for: bench.origin) ?? []
        for cookie in kept where cookie.name == "server" { HTTPCookieStorage.shared.deleteCookie(cookie) }
        #expect(!kept.contains { $0.name == "server" }, "the server's cookie was kept for later requests")
    }

    @Test func aRedirectDoesNotCollectTheFirstAnswersCookie() async throws {
        let bench = try await Bench()
        defer { bench.close() }
        let task = try await bench.download("/go", viewer: "one")
        #expect(try await bench.finished(task) == .completed)
        #expect(bench.server.requests.map(\.path) == ["/go", "/film.mp4"])
        #expect(bench.server.requests.allSatisfy { $0.isClean })
    }

    @Test func aResumedDownloadContinuesWithoutCookies() async throws {
        let bench = try await Bench(stallsFirstFilm: true)
        defer { bench.close() }
        let shared = try bench.plantCookie()
        defer { HTTPCookieStorage.shared.deleteCookie(shared) }
        let task = try await bench.download("/film.mp4", viewer: "one")
        try #require(await bench.server.waitUntilStalled())
        // Time for the first half to reach the session's own file.
        try await Task.sleep(for: .milliseconds(700))
        try await bench.manager.pauseDownload(id: task)
        #expect(try await bench.database.fetchDownloadTask(id: task)?.status == .paused)
        try await bench.manager.resumeDownload(id: task)
        #expect(try await bench.finished(task) == .completed)
        let last = try #require(bench.server.requests.last)
        #expect(last.range != nil, "the download started over instead of continuing")
        #expect(bench.server.requests.allSatisfy { $0.isClean })
        let path = try #require(try await bench.manager.playableDownload(id: task)?.destinationPath)
        #expect(try Data(contentsOf: URL(fileURLWithPath: path)) == Self.film)
    }

    /// Job 88, point 2: a download paused in the build before this one, whose session was a `.default` one.
    @Test func resumeDataOfTheEarlierBuildContinuesWhereItStopped() async throws {
        let bench = try await Bench(stallsFirstFilm: true)
        defer { bench.close() }
        let earlier = URLSessionConfiguration.default.gated(.streaming)
        earlier.urlCache = nil
        earlier.httpMaximumConnectionsPerHost = 4
        let session = URLSession(configuration: earlier)
        defer {
            session.invalidateAndCancel()
            for cookie in HTTPCookieStorage.shared.cookies(for: bench.origin) ?? [] where cookie.name == "server" {
                HTTPCookieStorage.shared.deleteCookie(cookie)
            }
        }
        var request = URLRequest(url: bench.origin.appendingPathComponent("film.mp4"))
        request.setValue("viewer-one", forHTTPHeaderField: "User-Agent")
        let transfer = session.downloadTask(with: request)
        transfer.resume()
        try #require(await bench.server.waitUntilStalled())
        // Time for the first half to reach the session's own file.
        try await Task.sleep(for: .milliseconds(700))
        let produced = await transfer.cancelByProducingResumeData()
        let saved = try #require(produced, "the earlier session made no resume data, so this run shows nothing")
        session.invalidateAndCancel()

        // The same film in the app, paused before its first byte, so that it has no resume data of its own.
        bench.server.holdNext()
        let task = try await bench.download("/film.mp4", viewer: "one")
        try #require(await bench.server.waitUntilStalled())
        try await bench.manager.pauseDownload(id: task)
        let paused = try await bench.database.fetchDownloadTask(id: task)
        var row = try #require(paused)
        try #require(row.status == .paused)
        row.resumeData = saved
        try await bench.database.saveDownloadTask(row)
        let earlierRequests = bench.server.requests.count

        try await bench.manager.resumeDownload(id: task)
        let status = try await bench.finished(task)
        let reason = try await bench.database.fetchDownloadTask(id: task)?.errorMessage ?? "none"
        #expect(status == .completed, "reason: \(reason)")
        let resumed = Array(bench.server.requests.dropFirst(earlierRequests))
        let first = try #require(resumed.first, "the server was not asked again")
        let start = first.range?.split(separator: "=").last?.split(separator: "-").first.flatMap { Int($0) } ?? 0
        #expect(start > 0, "the download started over: Range \(first.range ?? "none")")
        #expect(resumed.count == 1)
        #expect(resumed.allSatisfy { $0.isClean && $0.agent == "viewer-one" })
        let finished = try await bench.manager.playableDownload(id: task)?.destinationPath
        let path = try #require(finished)
        #expect(try Data(contentsOf: URL(fileURLWithPath: path)) == Self.film)
    }

    @Test func theNextAccountSendsNothingOfTheFirst() async throws {
        let bench = try await Bench()
        defer { bench.close() }
        for viewer in ["one", "two"] {
            let task = try await bench.download("/film.mp4", viewer: viewer)
            #expect(try await bench.finished(task) == .completed)
        }
        #expect(bench.server.requests.map(\.agent) == ["viewer-one", "viewer-two"])
        #expect(bench.server.requests.allSatisfy { $0.isClean })
    }

    @Test func aServersPasswordQuestionIsNotAnsweredFromTheSharedStore() async throws {
        let bench = try await Bench()
        defer { bench.close() }
        let space = URLProtectionSpace(host: "127.0.0.1", port: try #require(bench.origin.port), protocol: "http",
                                       realm: "films", authenticationMethod: NSURLAuthenticationMethodHTTPBasic)
        let credential = URLCredential(user: "synthetic", password: "synthetic", persistence: .forSession)
        URLCredentialStorage.shared.setDefaultCredential(credential, for: space)
        defer { URLCredentialStorage.shared.remove(credential, for: space) }
        let task = try await bench.download("/asks", viewer: "one")
        #expect(try await bench.finished(task) == .failed)
        #expect(!bench.server.requests.isEmpty)
        #expect(bench.server.requests.allSatisfy { $0.authorization == nil }, "a saved password was sent with a download")
    }

    private final class Bench {
        let server: Server
        let origin: URL
        let database: DatabaseManager
        let manager: DownloadManager
        private let folder: URL

        init(stallsFirstFilm: Bool = false) async throws {
            server = try Server(film: DownloadSessionIsolationTests.film, stallsFirstFilm: stallsFirstFilm)
            origin = try server.start()
            folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
            try await database.migrate()
            // The app's own transfer, not a stand-in.
            manager = DownloadManager(database: database, downloadsDirectory: folder, secretStore: TestSecretStore(),
                                      minimumFreeSpaceBufferBytes: 0, availableDiskSpace: { _ in 1_000_000_000 },
                                      resumePersistedDownloadsOnInit: false)
        }

        func close() {
            server.stop()
            try? FileManager.default.removeItem(at: folder)
        }

        func plantCookie() throws -> HTTPCookie {
            let cookie = try #require(HTTPCookie(properties: [.name: "planted", .value: "synthetic", .domain: "127.0.0.1", .path: "/"]))
            HTTPCookieStorage.shared.setCookie(cookie)
            return cookie
        }

        func download(_ path: String, viewer: String) async throws -> String {
            let address = try #require(URL(string: path, relativeTo: origin)?.absoluteURL)
            var stream = StreamInfo(streamURL: address, quality: .hd1080p, codec: .h264,
                                    audio: .aac, source: .webDL, hdr: .sdr, fileName: "film.mp4",
                                    sizeBytes: Int64(DownloadSessionIsolationTests.film.count), debridService: "direct")
            stream.isTrustedConfiguredServerURL = true
            stream.requestHeaders = ["User-Agent": "viewer-\(viewer)"]
            return try await manager.enqueueDownload(stream: stream, mediaId: UUID().uuidString, episodeId: nil).id
        }

        func finished(_ id: String) async throws -> DownloadStatus? {
            for _ in 0..<500 {
                let status = try await database.fetchDownloadTask(id: id)?.status
                if status == .completed || status == .failed || status == .cancelled { return status }
                try await Task.sleep(for: .milliseconds(20))
            }
            return try await database.fetchDownloadTask(id: id)?.status
        }
    }

    /// Loopback only. Every answer sets a cookie; "/go" redirects, "/asks" wants a password.
    private final class Server: @unchecked Sendable {
        struct Request: Sendable {
            let path: String, cookie: String?, authorization: String?, agent: String?, range: String?
            var isClean: Bool { cookie == nil && authorization == nil }
        }
        private let listener: NWListener
        private let queue = DispatchQueue(label: "VPStudioTests.download-isolation")
        private let lock = NSLock()
        private let film: Data
        private var stalls: Bool
        private var stalled = false
        private var holds = false
        private var received: [Request] = []
        private var connections: [NWConnection] = []
        var requests: [Request] { lock.withLock { received } }

        init(film: Data, stallsFirstFilm: Bool) throws {
            self.film = film
            stalls = stallsFirstFilm
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            listener = try NWListener(using: parameters)
        }

        func start() throws -> URL {
            let ready = DispatchSemaphore(value: 0)
            listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { return }
                self.lock.withLock { self.connections.append(connection) }
                connection.start(queue: self.queue)
                self.receive(connection, Data())
            }
            listener.start(queue: queue)
            guard ready.wait(timeout: .now() + 5) == .success, let port = listener.port else { throw URLError(.cannotConnectToHost) }
            return try #require(URL(string: "http://127.0.0.1:\(port.rawValue)/"))
        }

        func stop() {
            listener.cancel()
            lock.withLock { connections }.forEach { $0.cancel() }
        }

        /// The next request gets no answer at all.
        func holdNext() { lock.withLock { holds = true; stalled = false } }

        func waitUntilStalled() async -> Bool {
            for _ in 0..<250 {
                if lock.withLock({ stalled }) { return true }
                try? await Task.sleep(for: .milliseconds(20))
            }
            return false
        }

        private func receive(_ connection: NWConnection, _ head: Data) {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 8_192) { [weak self] data, _, _, error in
                guard let self, error == nil, let data, !data.isEmpty else { connection.cancel(); return }
                let bytes = head + data
                guard bytes.range(of: Data("\r\n\r\n".utf8)) != nil else { self.receive(connection, bytes); return }
                self.answer(String(decoding: bytes, as: UTF8.self), on: connection)
            }
        }

        private func answer(_ text: String, on connection: NWConnection) {
            let lines = text.components(separatedBy: "\r\n")
            func field(_ name: String) -> String? {
                lines.first { $0.lowercased().hasPrefix(name + ": ") }.map { String($0.dropFirst(name.count + 2)) }
            }
            let path = lines[0].split(separator: " ").dropFirst().first.map(String.init) ?? ""
            let request = Request(path: path, cookie: field("cookie"), authorization: field("authorization"),
                                  agent: field("user-agent"), range: field("range"))
            let held = lock.withLock { () -> Bool in
                received.append(request)
                defer { holds = false }
                if holds { stalled = true }
                return holds
            }
            if held { return }
            let common = "Set-Cookie: server=synthetic; Path=/\r\nConnection: close\r\n"
            switch path {
            case "/go":
                send("HTTP/1.1 302 Found\r\nLocation: /film.mp4\r\nContent-Length: 0\r\n" + common, Data(), on: connection)
            case "/asks" where request.authorization == nil:
                send("HTTP/1.1 401 Unauthorized\r\nWWW-Authenticate: Basic realm=\"films\"\r\nContent-Length: 0\r\n" + common,
                     Data(), on: connection)
            default:
                let start = request.range?.split(separator: "=").last?.split(separator: "-").first.flatMap { Int($0) } ?? 0
                guard start < film.count else { connection.cancel(); return }
                let body = film.subdata(in: start..<film.count)
                let status = request.range == nil ? "200 OK"
                    : "206 Partial Content\r\nContent-Range: bytes \(start)-\(film.count - 1)/\(film.count)"
                let head = "HTTP/1.1 \(status)\r\nContent-Length: \(body.count)\r\nContent-Type: video/mp4\r\n"
                    + "Accept-Ranges: bytes\r\nETag: \"film\"\r\nLast-Modified: Fri, 25 Dec 2026 00:00:00 GMT\r\n" + common
                let stalling = lock.withLock { defer { stalls = false }; return stalls }
                if stalling {
                    // Half the film, and then nothing until the viewer pauses.
                    connection.send(content: Data((head + "\r\n").utf8) + body.prefix(film.count / 2), completion: .contentProcessed { [weak self] _ in
                        guard let self else { return }
                        self.lock.withLock { self.stalled = true }
                    })
                } else {
                    send(head, body, on: connection)
                }
            }
        }

        private func send(_ head: String, _ body: Data, on connection: NWConnection) {
            connection.send(content: Data((head + "\r\n").utf8) + body, contentContext: .finalMessage, isComplete: true,
                            completion: .contentProcessed { _ in })
        }
    }
}
