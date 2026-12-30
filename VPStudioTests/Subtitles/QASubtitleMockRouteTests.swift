import Foundation
import Testing
@testable import VPStudio

/// The QA subtitle route (batch 40a, acceptance row P13): a launch variable
/// points OpenSubtitles at a mock on this Mac. It is accepted only in a QA
/// launch kept on loopback and only for a loopback address; the mock's
/// answers then reach the catalog model through the real client. The
/// transport is a URLProtocol stand-in: no player and no real network.
@Suite("QA subtitle mock route")
struct QASubtitleMockRouteTests {
    private static let variable = "VPSTUDIO_QA_SUBTITLES_BASE_URL"
    private static let mockBase = "http://127.0.0.1:8765/api/v1"

    private func launch(_ value: String, loopbackOnly: String? = "1") -> QARuntimeOptions.EnvironmentSnapshot {
        var values = [Self.variable: value]
        if let loopbackOnly { values["VPSTUDIO_QA_LOOPBACK_ONLY"] = loopbackOnly }
        return .init(values)
    }

    @Test func theOverrideIsRefusedOutsideALoopbackOnlyQALaunch() {
        #expect(QALoopbackServiceOverride.evaluate(.subtitles, environment: .init([:])) == .absent)
        #expect(QALoopbackServiceOverride.evaluate(.subtitles, environment: launch(Self.mockBase, loopbackOnly: nil))
                == .refused(.notLoopbackOnlyLaunch))
        #expect(QALoopbackServiceOverride.evaluate(.subtitles, environment: launch(Self.mockBase, loopbackOnly: "0"))
                == .refused(.notLoopbackOnlyLaunch))
        // Simulator launches pass the variables with simctl's prefix.
        let simctl = QARuntimeOptions.EnvironmentSnapshot([
            "SIMCTL_CHILD_\(Self.variable)": Self.mockBase, "SIMCTL_CHILD_VPSTUDIO_QA_LOOPBACK_ONLY": "1",
        ])
        #expect(QALoopbackServiceOverride.evaluate(.subtitles, environment: simctl) == .accepted(URL(string: Self.mockBase)!))
    }

    @Test(arguments: [
        "https://api.opensubtitles.com/api/v1", "http://192.168.1.20:8765/api/v1", "http://10.0.0.2:8765/api/v1",
        "http://mac.local:8765/api/v1", "http://127.0.0.1.example.com/api/v1", "http://localhost.example.com/api/v1",
        "http://qa:secret@127.0.0.1:8765/api/v1", "http://127.0.0.1:8765/api/v1?route=x", "ftp://127.0.0.1/api/v1",
        "file:///tmp/api/v1", "127.0.0.1:8765", "not a url",
    ])
    func anAddressOffThisMacIsRefused(_ value: String) {
        #expect(QALoopbackServiceOverride.evaluate(.subtitles, environment: launch(value)) == .refused(.notLoopbackAddress))
    }

    @Test(arguments: ["http://127.0.0.1:8765/api/v1", "http://localhost:8765/api/v1", "http://[::1]:8765/api/v1",
                      "https://127.0.0.2/api/v1"])
    func aLoopbackAddressIsAccepted(_ value: String) {
        #expect(QALoopbackServiceOverride.evaluate(.subtitles, environment: launch(value)) == .accepted(URL(string: value)!))
    }

    @Test func aRefusalLogsOneLineThatNamesTheVariableButNotTheValue() {
        var lines: [String] = []
        let refused = QALoopbackServiceOverride.resolve(.subtitles, environment: launch("http://192.168.1.20:8765/api/v1")) {
            lines.append($0)
        }
        #expect(refused == nil)
        #expect(lines == ["VPSTUDIO_QA_OVERRIDE_REFUSED variable=\(Self.variable) reason=not-a-loopback-address"])

        lines = []
        let outsideQA = QALoopbackServiceOverride.resolve(.subtitles, environment: launch(Self.mockBase, loopbackOnly: nil)) {
            lines.append($0)
        }
        #expect(outsideQA == nil)
        #expect(lines == ["VPSTUDIO_QA_OVERRIDE_REFUSED variable=\(Self.variable) reason=not-a-loopback-only-qa-launch"])
        #expect(lines.allSatisfy { !$0.contains("127.0.0.1") && !$0.contains("192.168") })
    }

    @Test func theMocksTwoLanguagesAndItsSubRipFileReachTheCatalogModel() async throws {
        let base = try #require(QALoopbackServiceOverride.resolve(.subtitles, environment: launch(Self.mockBase)) { _ in })
        let log = RequestLog()
        let service = OpenSubtitlesService(apiKey: "qa-mock-key", session: mockSession(log: log), qaMockBaseURL: base)

        // The recipe seeds subtitle_language = "en,es"; the picker's
        // Preferred languages then asks for both.
        let languages = PlayerSubtitlePolicy.automaticCatalogLanguages(savedTrack: nil, configuredLanguageSetting: "en,es",
            systemPreferredLanguages: [], closedCaptioningEnabled: false)
        #expect(languages == ["en", "es"])
        let lookup = try #require(SubtitleCatalogLookup.resolve(imdbID: "tt0499549", tmdbID: nil, mediaTitle: "Harbor",
            fallbackQuery: "Harbor", episodeID: nil, catalogCoordinate: nil, requiresEpisode: false))
        let results = try await lookup.search(using: service, languages: languages)
        #expect(results.map(\.language) == ["en", "es"])
        #expect(results.map(\.fileId) == [1001, 1002])
        #expect(results.allSatisfy { $0.source == "OpenSubtitles" && $0.format == .srt })

        let content = try await service.downloadSubtitle(fileId: 1002, language: "es")
        let cues = SubtitleParser.parse(content: content, format: .srt)
        #expect(cues.map(\.text).first == "Subtítulo de prueba uno (Español)")
        #expect(cues.count == 3)

        let seen = log.entries
        #expect(seen.map(\.path) == ["/api/v1/subtitles", "/api/v1/download", "/files/1002.srt"])
        #expect(seen.allSatisfy { $0.host == "127.0.0.1" && $0.port == 8765 })
    }

    @Test func withoutTheOverrideTheSameLoopbackAnswersAreRefused() async {
        let service = OpenSubtitlesService(apiKey: "qa-mock-key", session: mockSession(log: RequestLog()), baseURL: Self.mockBase)
        await #expect(throws: SubtitleError.invalidDownloadURL) {
            _ = try await service.search(imdbId: "tt0499549", languages: ["en"])
        }
    }

    @Test func theOverrideAdmitsOnlyItsOwnOrigin() async throws {
        let base = try #require(QALoopbackServiceOverride.resolve(.subtitles, environment: launch(Self.mockBase)) { _ in })
        for link in ["http://127.0.0.1:8766/files/1002.srt", "http://localhost:8765/files/1002.srt",
                     "https://127.0.0.1:8765/files/1002.srt", "http://192.168.1.20:8765/files/1002.srt"] {
            let log = RequestLog()
            let service = OpenSubtitlesService(apiKey: "qa-mock-key", session: mockSession(log: log, downloadLink: link),
                                               qaMockBaseURL: base)
            await #expect(throws: SubtitleError.invalidDownloadURL, "admitted \(link)") {
                _ = try await service.downloadSubtitle(fileId: 1002, language: "es")
            }
            #expect(log.entries.map(\.path) == ["/api/v1/download"], "fetched a link off the mock's origin: \(link)")
        }
    }

    // MARK: - The mock's answers, as subtitles_mock.py gives them

    private final class RequestLog: @unchecked Sendable {
        struct Entry { let host: String?; let port: Int?; let path: String }
        private let lock = NSLock()
        private var stored: [Entry] = []
        var entries: [Entry] { lock.withLock { stored } }
        func append(_ url: URL?) {
            lock.withLock { stored.append(.init(host: url?.host(), port: url?.port, path: url?.path() ?? "")) }
        }
    }

    private func mockSession(log: RequestLog, downloadLink: String = "http://127.0.0.1:8765/files/1002.srt") -> URLSession {
        URLProtocolHarness.makeSession { request in
            log.append(request.url)
            guard let url = request.url else { throw URLError(.badURL) }
            let path = url.path()
            let body: Data
            if path.hasSuffix("/subtitles") {
                body = Data(Self.searchJSON.utf8)
            } else if path.hasSuffix("/download") {
                body = Data(#"{"link":"\#(downloadLink)","file_name":"1002.srt","remaining":99}"#.utf8)
            } else if path == "/files/1002.srt" {
                body = Data(Self.spanishSubRip.utf8)
            } else {
                return (HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
            }
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, body)
        }
    }

    private static let searchJSON = """
    {"total_count":2,"total_pages":1,"page":1,"data":[
     {"id":"9001","type":"subtitle","attributes":{"language":"en","release":"VPStudio.QA.Mock.2009.1080p.WEB-DL.x264",
      "ratings":8.0,"download_count":120,"hearing_impaired":false,
      "files":[{"file_id":1001,"file_name":"VPStudio.QA.Mock.2009.1080p.WEB-DL.x264.en.srt"}]}},
     {"id":"9002","type":"subtitle","attributes":{"language":"es","release":"VPStudio.QA.Mock.2009.1080p.WEB-DL.x264",
      "ratings":7.5,"download_count":80,"hearing_impaired":false,
      "files":[{"file_id":1002,"file_name":"VPStudio.QA.Mock.2009.1080p.WEB-DL.x264.es.srt"}]}}]}
    """

    private static let spanishSubRip = """
    1
    00:00:01,000 --> 00:00:04,000
    Subtítulo de prueba uno (Español)

    2
    00:00:05,000 --> 00:00:08,000
    Subtítulo de prueba dos (Español)

    3
    00:00:09,000 --> 00:00:30,000
    Subtítulo de prueba tres (Español)

    """
}
