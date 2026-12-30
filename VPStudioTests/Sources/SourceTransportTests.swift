import Foundation
import Synchronization
import Testing
@testable import VPStudio

@Suite("WebDAV browsing and source ranges")
struct SourceTransportTests {
    private func client(_ handler: @escaping (URLRequest) throws -> (HTTPURLResponse, Data)) throws -> SourceHTTP {
        let session = URLProtocolHarness.makeSession(handler: handler)
        defer { session.invalidateAndCancel() }
        return try SourceHTTP(origin: SourceOrigin("https://127.0.0.1:9000/media"), configuration: session.configuration)
    }

    @Test func challengesAreNonPersistentAndBoundToOneOriginAndAttempt() throws {
        let origin = try SourceOrigin("https://127.0.0.1:9000/media")
        let account = SourceAccount(username: UUID().uuidString, password: UUID().uuidString)
        for method in [NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest] {
            func permitted(host: String = "127.0.0.1", port: Int = 9000, scheme: String = "https", failures: Int = 0) -> Bool {
                let space = URLProtectionSpace(host: host, port: port, protocol: scheme, realm: nil, authenticationMethod: method)
                let credential = origin.credential(for: space, failures: failures, account: account)
                return credential?.persistence == URLCredential.Persistence.none && credential?.user == account.username
            }
            #expect(permitted())
            #expect(!permitted(port: 9001))
            #expect(!permitted(host: "127.0.0.2"))
            #expect(!permitted(scheme: "http"))
            #expect(!permitted(failures: 1))
        }
    }

    @Test func depthOneUsesOnlySuccessfulChildrenAtTheConfiguredOrigin() async throws {
        let paths = ["/media/", "/media/Season/", "/media/A%20Film.mkv",
                     "https://127.0.0.1:9001/media/other.mp4", "http://127.0.0.1:9000/media/plain.mp4",
                     "https://127.0.0.2:9000/media/moved.mp4", "/media/child/extra.mkv",
                     "/media/bad%2Fchild.mp4", "/media/refused.mp4", "/media/A%20Film.mkv"]
        let rows = paths.map { path in
            """
            <d:response><d:href>\(path)</d:href><d:propstat><d:prop>
            <d:resourcetype>\(path.hasSuffix("/") ? "<d:collection/>" : "")</d:resourcetype>
            <d:getcontentlength>64</d:getcontentlength></d:prop>
            <d:status>HTTP/1.1 \(path.contains("refused") ? "403" : "200")</d:status></d:propstat></d:response>
            """
        }.joined()
        let http = try client { request in
            #expect(request.httpMethod == "PROPFIND")
            #expect(request.value(forHTTPHeaderField: "Depth") == "1")
            let url = try #require(request.url)
            #expect(url.hasDirectoryPath)
            let body = "<d:multistatus xmlns:d=\"DAV:\">\(rows)</d:multistatus>"
            return (try #require(HTTPURLResponse(url: url, statusCode: 207, httpVersion: nil, headerFields: nil)), Data(body.utf8))
        }
        let result = try await WebDAVSource(http: http).contents(path: "")
        #expect(result.map(\.name) == ["Season", "A Film.mkv"])
        #expect(result.first?.isFolder == true && result.last?.size == 64)
        let file = try http.origin.url("A Film.mkv")
        #expect(!PlayerStreamURLPolicy.isPlayable(file))
        #expect(throws: SourceIssue.address) { try http.origin.url("../outside") }
        #expect(throws: SourceIssue.address) { try http.origin.url("bad%2Fpath") }
        let online = try SourceOrigin("https://example.invalid")
        #expect(throws: SourceIssue.offline) { try online.checkMode(.offline) }
        try http.origin.checkMode(.offline)
        try online.checkMode(.fullLocal)
        try online.checkMode(.standard)
    }

    @Test func browseErrorsAreActionableAndNotRetried() async throws {
        for (status, expected) in [(401, SourceIssue.authentication), (404, .missing), (408, .slow),
                                   (503, .unavailable), (302, .invalidResponse)] {
            let calls = Mutex(0)
            let http = try client { request in
                calls.withLock { $0 += 1 }
                let url = try #require(request.url)
                return (try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)), Data())
            }
            await #expect(throws: expected) { try await WebDAVSource(http: http).contents(path: "") }
            #expect(calls.withLock { $0 } == 1)
        }
    }

    // Subtitles beside the film attach on open through the same bounded
    // client; another folder, another stem or an oversized file is never
    // requested, and a failing one is skipped while the film still opens.
    @Test @MainActor func siblingSubtitlesAttachFromTheFilmsOwnFolderOnly() async throws {
        let caption = Data("1\n00:00:01,000 --> 00:00:03,000\nWind\n".utf8)
        let length = 8 * 1024 * 1024
        let requested = Mutex<[String]>([])
        let http = try client { request in
            let url = try #require(request.url)
            requested.withLock { $0.append(url.path) }
            switch url.lastPathComponent {
            case "Film.mkv":
                let header = try #require(request.value(forHTTPHeaderField: "Range"))
                let bounds = header.dropFirst(6).split(separator: "-").compactMap { Int($0) }
                try #require(bounds.count == 2)
                let headers = ["Content-Range": "bytes \(bounds[0])-\(bounds[1])/\(length)", "ETag": "\"one\""]
                return (try #require(HTTPURLResponse(url: url, statusCode: 206, httpVersion: nil, headerFields: headers)),
                        Data(count: bounds[1] - bounds[0] + 1))
            case "Film.en.srt":
                return (try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)), caption)
            default:
                return (try #require(HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: nil)), Data())
            }
        }
        func row(_ id: String, size: Int) -> SourceItem {
            SourceItem(id: id, name: (id as NSString).lastPathComponent, isFolder: false, size: Int64(size))
        }
        let movie = row("Shows/Film.mkv", size: length)
        let siblings = [movie, row("Shows/Film.en.srt", size: caption.count), row("Shows/Film.fr.srt", size: caption.count),
                        row("Other/Film.de.srt", size: caption.count), row("Shows/Trailer.srt", size: caption.count),
                        row("Shows/Film.ja.srt", size: SourceSiblingSubtitles.maximumBytes + 1)]
        let input = try await WebDAVSource(http: http).open(movie, siblings: siblings)
        #expect(input.subtitles.map(\.subtitle.fileName) == ["Film.en.srt"])
        let captions = requested.withLock { $0 }.filter { !$0.hasSuffix(".mkv") }
        #expect(captions == ["/media/Shows/Film.en.srt", "/media/Shows/Film.fr.srt"])
        let engine = VPPlayerEngine()
        input.installSubtitles(in: engine)
        let attached = try #require(input.subtitles.first)
        let track = try #require(engine.loadedSubtitleTrackID(for: attached.localFileTrackKey))
        engine.currentTime = 2
        engine.selectSubtitleTrack(track)
        #expect(engine.currentSubtitleText == "Wind")
    }

    @Test func skipRequestsOnlyTheTargetRangeAndCapsReadAhead() async throws {
        let offsets = Mutex<[Int]>([])
        let length = 12 * 1024 * 1024
        let http = try client { request in
            let url = try #require(request.url)
            let header = try #require(request.value(forHTTPHeaderField: "Range"))
            let bounds = header.dropFirst(6).split(separator: "-").compactMap { Int($0) }
            try #require(bounds.count == 2)
            let (first, last) = (bounds[0], bounds[1])
            offsets.withLock { $0.append(first) }
            let headers = ["Content-Range": "bytes \(first)-\(last)/\(length)", "ETag": "\"one\""]
            let response = try #require(HTTPURLResponse(url: url, statusCode: 206, httpVersion: nil, headerFields: headers))
            return (response, Data(repeating: UInt8(first >> 20), count: last - first + 1))
        }
        let request = URLRequest(url: try http.origin.url("Film.mkv"))
        let input = try await SourceRangeInput.http(http, request: request, expectedSize: Int64(length))
        let stream = try input.stream(for: .init(id: "Film.mkv", name: "Film.mkv", isFolder: false))
        #expect(stream.requestHeaders == nil && !stream.isTrustedConfiguredServerURL)
        #expect(PlaybackSessionScope.downloadsOnly.admits(stream))
        let decoded = try JSONDecoder().decode(StreamInfo.self, from: JSONEncoder().encode(stream))
        #expect(decoded.sourceInput == nil && !PlayerStreamURLPolicy.isLaunchable(decoded))
        let values = try await Task.detached {
            let reader = try input.makeReader()
            var byte: UInt8 = 0
            _ = try reader.read(into: &byte, count: 1)
            let initial = byte
            _ = try reader.seek(to: 32_000, relativeTo: SEEK_SET)
            _ = try reader.read(into: &byte, count: 1)
            _ = try reader.seek(to: -2 * 1024 * 1024, relativeTo: SEEK_END)
            _ = try reader.read(into: &byte, count: 1)
            return [initial, byte]
        }.value
        #expect(values == [0, 10])
        #expect(offsets.withLock { $0 } == [0, 0, 10 * 1024 * 1024])
    }

    @Test func byteRangeRejectsChangedRepresentationsAndFullResponses() async throws {
        for status in [200, 206] {
            let http = try client { request in
                let url = try #require(request.url)
                let probe = request.value(forHTTPHeaderField: "If-Range") == nil
                let headers = ["Content-Range": "bytes 0-0/1", "ETag": probe ? "\"one\"" : "\"two\""]
                return (try #require(HTTPURLResponse(url: url, statusCode: probe ? 206 : status,
                                                     httpVersion: nil, headerFields: headers)), Data([1]))
            }
            let request = URLRequest(url: try http.origin.url("Film.mkv"))
            let input = try await SourceRangeInput.http(http, request: request, expectedSize: 1)
            let error = await Task.detached { () -> NativeSourceFailure? in
                do {
                    let reader = try input.makeReader()
                    var byte: UInt8 = 0
                    _ = try reader.read(into: &byte, count: 1)
                    return nil
                } catch { return error as? NativeSourceFailure }
            }.value
            #expect(error == (status == 200 ? .rangeUnsupported : .changed))
        }
    }

    @Test func cancellationInterruptsAnOutstandingRead() async throws {
        let entered = AsyncStream<Void>.makeStream()
        let input = try SourceRangeInput(length: 1) { _ in
            entered.continuation.yield()
            try await Task.sleep(for: .seconds(10))
            return Data([0])
        }
        let reader = try input.makeReader()
        let worker = Task.detached { () -> NativeSourceFailure? in
            var byte: UInt8 = 0
            do { _ = try reader.read(into: &byte, count: 1); return nil }
            catch { return error as? NativeSourceFailure }
        }
        for await _ in entered.stream { break }
        reader.cancel()
        reader.cancel()
        let failure = await worker.value
        #expect(failure == .cancelled)
    }

    @Test func changingNetworkModeAlsoStopsCachedReads() async throws {
        let allowed = Mutex(true)
        let fetches = Mutex(0)
        let input = try SourceRangeInput(length: 2, checkMode: {
            guard allowed.withLock({ $0 }) else { throw SourceIssue.offline }
        }) { _ in
            fetches.withLock { $0 += 1 }
            return Data([1, 2])
        }
        let result = try await Task.detached { () throws -> NativeSourceFailure? in
            let reader = try input.makeReader()
            var byte: UInt8 = 0
            _ = try reader.read(into: &byte, count: 1)
            allowed.withLock { $0 = false }
            do { _ = try reader.read(into: &byte, count: 1); return nil }
            catch { return error as? NativeSourceFailure }
        }.value
        #expect(result == .blocked)
        #expect(fetches.withLock { $0 } == 1)
    }
}
