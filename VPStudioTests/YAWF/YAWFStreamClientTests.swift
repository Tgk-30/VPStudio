import Foundation
import Testing
@testable import VPStudio

@Suite(.serialized)
struct YAWFStreamClientTests {
    private final class RequestState: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [URLRequest] = []

        func append(_ request: URLRequest) {
            lock.lock()
            storage.append(request)
            lock.unlock()
        }

        var requests: [URLRequest] {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }
    }

    @Test("Server URL policy defaults to HTTPS and makes HTTP an explicit opt-in")
    func serverURLPolicy() throws {
        let https = try YAWFStreamURLPolicy.normalizedServerURL(
            " HTTPS://Stream.Example.com/root/ ",
            allowsInsecureHTTP: false
        )
        #expect(https.absoluteString == "https://stream.example.com/root")

        #expect(throws: YAWFStreamError.insecureHTTPRequiresOptIn) {
            try YAWFStreamURLPolicy.normalizedServerURL(
                "http://192.168.1.20:3000",
                allowsInsecureHTTP: false
            )
        }
        let localHTTP = try YAWFStreamURLPolicy.normalizedServerURL(
            "http://192.168.1.20:3000/",
            allowsInsecureHTTP: true
        )
        #expect(localHTTP.absoluteString == "http://192.168.1.20:3000")
        #expect(throws: YAWFStreamError.insecureHTTPLocalOnly) {
            try YAWFStreamURLPolicy.normalizedServerURL("http://stream.example.com", allowsInsecureHTTP: true)
        }
        #expect(try YAWFStreamURLPolicy.normalizedServerURL("http://müller.local", allowsInsecureHTTP: true).host
            == "xn--mller-kva.local")

        #expect(throws: YAWFStreamError.invalidServerURL) {
            try YAWFStreamURLPolicy.normalizedServerURL(
                "https://user:password@stream.example.com?token=secret",
                allowsInsecureHTTP: false
            )
        }
    }

    @Test("Login cookie and server search map to YAWF-owned cached results")
    func loginAndSearch() async throws {
        let state = RequestState()
        let hash = String(repeating: "a", count: 40)
        let session = URLProtocolHarness.makeSession { request in
            state.append(request)
            let url = try #require(request.url)
            let response: HTTPURLResponse
            let body: String
            switch url.path {
            case "/root/api/bootstrap":
                response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                body = #"{"setupRequired":false,"session":null,"csrfToken":null}"#
            case "/root/api/auth/login":
                response = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: ["Set-Cookie": "yawf_session=session-value; Path=/; HttpOnly; Secure"]
                )!
                body = #"{"csrfToken":"csrf-value"}"#
            case "/root/api/streams/tt1234567":
                response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                body = """
                {
                  "rows": [{
                    "result": {
                      "infoHash": "\(hash)",
                      "title": "Example.Movie.2026.2160p.WEB-DL.DV.x265.Atmos.mkv",
                      "sizeBytes": 4294967296,
                      "quality": "4K",
                      "codec": "H.265",
                      "audio": "Atmos",
                      "source": "WEB-DL",
                      "seeders": 42,
                      "leechers": 3,
                      "indexerName": "Built-in",
                      "magnetURI": "magnet:?xt=urn:btih:\(hash)"
                    },
                    "cachedOn": "torbox",
                    "cacheStatus": "cached"
                  }],
                  "hasIndexers": true,
                  "hasDebrid": true,
                  "activeIndexers": ["Built-in"],
                  "activeDebridServices": ["torbox"],
                  "readyPlaybackProviders": ["torbox"],
                  "indexerErrors": []
                }
                """
            default:
                Issue.record("Unexpected YAWF request: \(url.path)")
                response = HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!
                body = #"{"message":"Not found"}"#
            }
            return (response, Data(body.utf8))
        }
        let (settings, _) = try await configuredSettings()
        let client = YAWFStreamClient(settingsManager: settings, session: session)
        // The password goes out because the viewer signs in, never for a search.
        try await client.testConnection()

        let results = try await client.search(
            imdbID: "tt1234567",
            type: .movie,
            season: nil,
            episode: nil,
            title: "Example Movie",
            year: 2026
        )

        let result = try #require(results.first)
        #expect(result.infoHash == hash)
        #expect(result.indexerName == "YAWF · Built-in")
        #expect(result.resolutionAuthority == .yawfStream)
        #expect(result.cacheAvailability == .cached)
        #expect(result.cachedOnService == DebridServiceType.torBox.rawValue)
        #expect(result.quality == .uhd4k)
        #expect(result.hdr == .dolbyVision)

        let requests = state.requests
        let login = try #require(requests.first(where: { $0.url?.path == "/root/api/auth/login" }))
        let loginBody = try #require(requestBody(login))
        let loginJSON = try #require(JSONSerialization.jsonObject(with: loginBody) as? [String: Any])
        #expect(loginJSON["username"] as? String == "viewer")
        #expect(loginJSON["password"] as? String == "password")
        let search = try #require(requests.first(where: { $0.url?.path == "/root/api/streams/tt1234567" }))
        #expect(search.value(forHTTPHeaderField: "Cookie")?.contains("yawf_session=session-value") == true)
        let query = URLComponents(url: search.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(query.first(where: { $0.name == "title" })?.value == "Example Movie")
        #expect(query.first(where: { $0.name == "year" })?.value == "2026")
    }

    @Test("Resolve converts bearer authorization into a cookie-free same-origin capability")
    func resolveCapability() async throws {
        let state = RequestState()
        let hash = String(repeating: "b", count: 40)
        let token = String(repeating: "T", count: 43)
        let session = URLProtocolHarness.makeSession { request in
            state.append(request)
            let url = try #require(request.url)
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if url.path == "/root/api/bootstrap" {
                return (response, Data(#"{"setupRequired":false,"session":{"profileId":"profile"},"csrfToken":"csrf-value"}"#.utf8))
            }
            #expect(url.path == "/root/api/streams/resolve")
            return (response, Data("""
            {
              "stream": {
                "streamURL": "/root/api/stream/stream_abc123",
                "quality": "4K",
                "codec": "H.265",
                "audio": "DTS:X",
                "source": "BluRay",
                "sizeBytes": 8589934592,
                "fileName": "Show.S02E03.2160p.DV.HDR10Plus.HEVC.DTS-X.mkv",
                "debridService": "RD",
                "playbackAuthorization": "Bearer \(token)"
              },
              "session": {
                "id": "stream_abc123",
                "playbackUrl": "/root/api/stream/stream_abc123",
                "playbackAuthorization": "Bearer \(token)"
              }
            }
            """.utf8))
        }
        let (settings, _) = try await configuredSettings()
        let client = YAWFStreamClient(settingsManager: settings, session: session)

        let previous = try #require(StreamRecoveryContext(
            infoHash: hash, preferredService: .realDebrid, seasonNumber: 2, episodeNumber: 2,
            mediaID: "tt1234567", mediaType: .series, resolutionAuthority: .yawfStream
        ))
        let plan = PlayerAutoplayNextResolutionPolicy.resolutionPlan(
            autoPlayNextEnabled: false,
            nextEpisode: .init(episodeId: "s2e3", seasonNumber: 2, episodeNumber: 3, title: "Episode Three"),
            currentRecoveryContext: previous, isUserInitiated: true
        )
        guard case .resolve(let nextContext) = plan else {
            Issue.record("Expected a server-owned next episode")
            return
        }
        #expect(nextContext.effectiveResolutionAuthority == .yawfStream)
        let stream = try await client.resolveStream(from: nextContext)

        #expect(
            stream.streamURL.absoluteString
                == "https://stream.example.com/root/api/external-stream/stream_abc123/\(token)"
        )
        #expect(stream.requestHeaders == nil)
        #expect(stream.isTrustedConfiguredServerURL)
        #expect(stream.fileName.hasSuffix(".mkv"))
        #expect(stream.codec == .h265)
        #expect(stream.hdr == .dolbyVision)
        #expect(stream.recoveryContext?.effectiveResolutionAuthority == .yawfStream)
        #expect(stream.recoveryContext?.mediaID == "tt1234567")
        #expect(stream.recoveryContext?.mediaType == .series)

        let resolve = try #require(state.requests.first(where: { $0.url?.path == "/root/api/streams/resolve" }))
        #expect(resolve.value(forHTTPHeaderField: "x-csrf-token") == "csrf-value")
        #expect(resolve.value(forHTTPHeaderField: "Authorization") == nil)
        let body = try #require(requestBody(resolve))
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["infoHash"] as? String == hash)
        #expect(json["preferredService"] as? String == DebridServiceType.realDebrid.rawValue)
        #expect(json["mediaId"] as? String == "tt1234567")
        #expect(json["mediaType"] as? String == MediaType.series.rawValue)
        #expect(json["season"] as? Int == 2)
        #expect(json["episode"] as? Int == 3)
    }

    @Test("Resolve rejects capabilities that escape the configured server origin")
    func rejectsCrossOriginCapability() async throws {
        let hash = String(repeating: "c", count: 40)
        let token = String(repeating: "A", count: 43)
        let session = URLProtocolHarness.makeSession { request in
            let url = try #require(request.url)
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if url.path == "/root/api/bootstrap" {
                return (response, Data(#"{"session":{},"csrfToken":"csrf"}"#.utf8))
            }
            return (response, Data("""
            {"stream": {
              "streamURL": "https://attacker.example/api/stream/stream_bad",
              "fileName": "Movie.mkv",
              "debridService": "RD",
              "playbackAuthorization": "Bearer \(token)"
            }}
            """.utf8))
        }
        let (settings, _) = try await configuredSettings()
        let client = YAWFStreamClient(settingsManager: settings, session: session)

        await #expect(throws: YAWFStreamError.invalidStreamCapability) {
            _ = try await client.resolveStream(
                infoHash: hash,
                preferredService: nil,
                mediaID: "tt1234567",
                mediaType: .movie,
                seasonNumber: nil,
                episodeNumber: nil
            )
        }
    }

    @Test("Trusted configured server provenance permits private LAN playback only on the same origin")
    func privatePlaybackProvenance() throws {
        let privateURL = try #require(URL(string: "http://192.168.1.25:3000/api/external-stream/id/token"))
        let ordinary = StreamInfo(
            streamURL: privateURL,
            quality: .hd1080p,
            codec: .h264,
            audio: .aac,
            source: .webDL,
            hdr: .sdr,
            fileName: "movie.mp4",
            sizeBytes: nil,
            debridService: "YAWF"
        )
        let trusted = ordinary.markingTrustedConfiguredServerURL()

        #expect(!PlayerStreamURLPolicy.isPlayable(ordinary))
        #expect(PlayerStreamURLPolicy.isPlayable(trusted))
        #expect(PlayerStreamURLPolicy.permitsResolvedDestination(trusted))
        #expect(
            PlayerStreamURLPolicy.allowsRedirect(
                to: URLRequest(url: URL(string: "http://192.168.1.25:3000/next")!),
                trustedServerOrigin: privateURL
            )
        )
        #expect(
            !PlayerStreamURLPolicy.allowsRedirect(
                to: URLRequest(url: URL(string: "http://192.168.1.26:3000/next")!),
                trustedServerOrigin: privateURL
            )
        )
    }

    @Test("Legacy recovery and torrent JSON default to local debrid authority")
    func legacyAuthorityDefaults() throws {
        let hash = String(repeating: "d", count: 40)
        let context = try JSONDecoder().decode(
            StreamRecoveryContext.self,
            from: Data("""
            {"infoHash":"\(hash)","seasonNumber":1,"episodeNumber":2}
            """.utf8)
        )
        #expect(context.effectiveResolutionAuthority == .localDebrid)

        let torrent = try JSONDecoder().decode(
            TorrentResult.self,
            from: Data("""
            {
              "infoHash":"\(hash)","title":"Movie.1080p","sizeBytes":1,
              "seeders":1,"leechers":0,"quality":"1080p","codec":"H.264",
              "audio":"AAC","source":"WEB-DL","hdr":"SDR","indexerName":"Local",
              "isCached":false
            }
            """.utf8)
        )
        #expect(torrent.resolutionAuthority == .localDebrid)
    }

    @Test("Translation destination listing is local; caption POST is authenticated, bounded and non-cacheable")
    func subtitleTranslation() async throws {
        let state = RequestState()
        let session = URLProtocolHarness.makeSession { request in
            state.append(request)
            let url = try #require(request.url)
            let body = url.path.hasSuffix("bootstrap")
                ? #"{"session":{},"csrfToken":"csrf-caption"}"#
                : #"{"cues":[{"start":1.25,"end":5.75,"text":"Bonjour"}],"providerKind":"ollama"}"#
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                headerFields: ["Set-Cookie": "yawf_session=caption-session; Path=/; HttpOnly"])!, Data(body.utf8))
        }
        let (settings, _) = try await configuredSettings()
        let client = YAWFStreamClient(settingsManager: settings, session: session)
        let destination = try #require(try await client.subtitleTranslationDestination())
        #expect(destination.serverName == "stream.example.com")
        #expect(state.requests.isEmpty)
        let source = [SubtitleParser.SubtitleCue(id: 19, startTime: 1.25, endTime: 5.75, text: "Hello")]
        let result = try await client.translateSubtitleCues(source, language: .french, using: destination)
        #expect(result.first?.id == 19 && result.first?.text == "Bonjour")
        #expect(state.requests.count == 2)
        let post = try #require(state.requests.last)
        #expect(post.url?.path == "/root/api/subtitles/translate" && post.httpMethod == "POST")
        #expect(post.value(forHTTPHeaderField: "x-csrf-token") == "csrf-caption")
        #expect(post.value(forHTTPHeaderField: "Cookie") == "yawf_session=caption-session")
        #expect(post.value(forHTTPHeaderField: "Cache-Control") == "no-store")
        #expect(!post.httpShouldHandleCookies && post.timeoutInterval == 120)
        let postBody = try #require(requestBody(post))
        let json = try #require(try JSONSerialization.jsonObject(with: postBody) as? [String: Any])
        #expect(Set(json.keys) == ["cues", "targetLanguage"])
        #expect(json["targetLanguage"] as? String == "fr")
    }

    @Test(arguments: ["changedServer", "clearSession", "disabled"])
    func staleTranslationDestinationCannotSendText(_ change: String) async throws {
        let state = RequestState()
        let session = URLProtocolHarness.makeSession { request in
            state.append(request)
            throw URLError(.cannotConnectToHost)
        }
        let (settings, _) = try await configuredSettings()
        let client = YAWFStreamClient(settingsManager: settings, session: session)
        let choice = try #require(try await client.subtitleTranslationDestination())
        switch change {
        case "changedServer": try await settings.setString(key: SettingsKeys.yawfStreamBaseURL, value: "https://other.example.com")
        case "disabled": try await settings.setBool(key: SettingsKeys.yawfStreamEnabled, value: false)
        default: await client.clearSession()
        }
        await #expect(throws: (any Error).self) {
            try await client.translateSubtitleCues([.init(id: 0, startTime: 0, endTime: 5, text: "Hello")], language: .french, using: choice)
        }
        #expect(state.requests.isEmpty)
    }

    @Test(arguments: ["malformed", "retimed", "oversized", "rateLimit"])
    func translationNeverRetriesPartialInvalidOrBillableFailure(_ mode: String) async throws {
        let state = RequestState()
        let session = URLProtocolHarness.makeSession { request in
            state.append(request)
            let url = try #require(request.url)
            let isBootstrap = url.path.hasSuffix("bootstrap")
            let body: String
            if isBootstrap { body = #"{"session":{},"csrfToken":"csrf"}"# }
            else {
                switch mode {
                case "retimed": body = #"{"cues":[{"start":1,"end":5,"text":"Bonjour"}],"providerKind":"ollama"}"#
                case "oversized": body = String(repeating: "x", count: SubtitleTranslationPolicy.maximumReplyBytes + 1)
                default: body = #"{"message":"fixture failure"}"#
                }
            }
            return (HTTPURLResponse(url: url, statusCode: !isBootstrap && mode == "rateLimit" ? 429 : 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }
        let (settings, _) = try await configuredSettings()
        let client = YAWFStreamClient(settingsManager: settings, session: session)
        let choice = try #require(try await client.subtitleTranslationDestination())
        await #expect(throws: (any Error).self) {
            try await client.translateSubtitleCues([.init(id: 0, startTime: 0, endTime: 5, text: "Hello")], language: .french, using: choice)
        }
        #expect(state.requests.filter { $0.httpMethod == "POST" }.count == 1)
    }

    @Test("An expired translation session is not auto-retried; an explicit retry authenticates again")
    func subtitleTranslationExplicitRetryAfterUnauthorized() async throws {
        let state = RequestState()
        let session = URLProtocolHarness.makeSession { request in
            state.append(request)
            let url = try #require(request.url)
            let bootstrap = url.path.hasSuffix("bootstrap")
            let unauthorized = !bootstrap && state.requests.filter { $0.httpMethod == "POST" }.count == 1
            let body = bootstrap ? #"{"session":{},"csrfToken":"csrf"}"# : unauthorized ? #"{"message":"Session expired"}"#
                : #"{"cues":[{"start":0,"end":5,"text":"Bonjour"}],"providerKind":"fixture"}"#
            return (HTTPURLResponse(url: url, statusCode: unauthorized ? 401 : 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }
        let (settings, _) = try await configuredSettings()
        let client = YAWFStreamClient(settingsManager: settings, session: session)
        let choice = try #require(try await client.subtitleTranslationDestination())
        let cues = [SubtitleParser.SubtitleCue(id: 0, startTime: 0, endTime: 5, text: "Hi")]
        await #expect(throws: (any Error).self) { try await client.translateSubtitleCues(cues, language: .french, using: choice) }
        #expect(state.requests.filter { $0.httpMethod == "POST" }.count == 1)
        let result = try await client.translateSubtitleCues(cues, language: .french, using: choice)
        #expect(result.first?.text == "Bonjour")
        #expect(state.requests.filter { $0.url?.path.hasSuffix("bootstrap") == true }.count == 2)
        #expect(state.requests.filter { $0.httpMethod == "POST" }.count == 2)
    }

    private func configuredSettings() async throws -> (SettingsManager, TestSecretStore) {
        let database = try DatabaseManager(inMemoryNamed: "yawf-tests-\(UUID().uuidString)")
        try await database.migrate()
        let secretStore = TestSecretStore()
        let settings = SettingsManager(database: database, secretStore: secretStore)
        try await settings.setBool(key: SettingsKeys.yawfStreamEnabled, value: true)
        try await settings.setString(
            key: SettingsKeys.yawfStreamBaseURL,
            value: "https://stream.example.com/root"
        )
        try await settings.setString(key: SettingsKeys.yawfStreamUsername, value: "viewer")
        try await settings.setString(key: SettingsKeys.yawfStreamPassword, value: "password")
        return (settings, secretStore)
    }

    private func requestBody(_ request: URLRequest) -> Data? {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else {
            return nil
        }
        stream.open()
        defer { stream.close() }
        var body = Data()
        var buffer = [UInt8](repeating: 0, count: 1_024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            body.append(buffer, count: count)
        }
        return body
    }
}
