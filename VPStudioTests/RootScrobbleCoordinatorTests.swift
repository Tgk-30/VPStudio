import Foundation
import Testing
@testable import VPStudio

// MARK: - URL Protocol Stub

private enum ScrobbleStubError: Error {
    case missingHandler
}

private struct SecretBearingScrobbleError: LocalizedError {
    var errorDescription: String? {
        "POST https://api.trakt.tv/oauth/token?client_secret=trakt-client-secret-value&access_token=trakt-access-token-value failed Authorization: Bearer traktBearerTokenValue1234567890 omdbApiKey=omdb-secret-value"
    }
}

private final class ScrobbleURLProtocolStub: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var requestHandlers: [String: (URLRequest) throws -> (HTTPURLResponse, Data)] = [:]
    static let lock = NSLock()
    static let handlerHeader = "X-VPStudio-Scrobble-Stub"

    fileprivate static func register(_ handler: @escaping (URLRequest) throws -> (HTTPURLResponse, Data)) -> String {
        let id = UUID().uuidString
        lock.lock()
        requestHandlers[id] = handler
        lock.unlock()
        return id
    }

    fileprivate static func handler(for id: String) -> ((URLRequest) throws -> (HTTPURLResponse, Data))? {
        lock.lock()
        let handler = requestHandlers[id]
        lock.unlock()
        return handler
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.value(forHTTPHeaderField: handlerHeader) != nil
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handlerID = request.value(forHTTPHeaderField: Self.handlerHeader),
              let handler = Self.handler(for: handlerID) else {
            client?.urlProtocol(self, didFailWithError: ScrobbleStubError.missingHandler)
            return
        }
        var sanitizedRequest = request
        sanitizedRequest.setValue(nil, forHTTPHeaderField: Self.handlerHeader)
        let requestForHandler = Self.materializeBodyIfNeeded(from: sanitizedRequest)
        do {
            let (response, data) = try handler(requestForHandler)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}

    private static func materializeBodyIfNeeded(from request: URLRequest) -> URLRequest {
        guard request.httpBody == nil, let bodyStream = request.httpBodyStream else {
            return request
        }
        var copy = request
        copy.httpBody = readAllBytes(from: bodyStream)
        return copy
    }

    private static func readAllBytes(from stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var output = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read <= 0 { break }
            output.append(buffer, count: read)
        }
        return output
    }
}

private func makeScrobbleStubSession(
    handler: @escaping (URLRequest) throws -> (HTTPURLResponse, Data)
) -> URLSession {
    let handlerID = ScrobbleURLProtocolStub.register(handler)
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [ScrobbleURLProtocolStub.self]
    config.httpAdditionalHeaders = [ScrobbleURLProtocolStub.handlerHeader: handlerID]
    return URLSession(configuration: config)
}

// MARK: - Request Tracker

/// Thread-safe collector for captured API paths.
private final class RequestTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var _paths: [String] = []
    private var _bodies: [[String: Any]] = []

    func record(_ path: String) {
        lock.lock()
        _paths.append(path)
        lock.unlock()
    }

    func record(_ request: URLRequest) {
        let path = request.url?.path ?? ""
        let body: [String: Any]
        if let data = request.httpBody,
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            body = object
        } else {
            body = [:]
        }

        lock.lock()
        _paths.append(path)
        _bodies.append(body)
        lock.unlock()
    }

    var paths: [String] {
        lock.lock()
        let copy = _paths
        lock.unlock()
        return copy
    }

    var bodies: [[String: Any]] {
        lock.lock()
        let copy = _bodies
        lock.unlock()
        return copy
    }

    func contains(_ substring: String) -> Bool {
        paths.contains { $0.contains(substring) }
    }
}

private final class CompletionFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = false

    func mark() {
        lock.lock()
        storage = true
        lock.unlock()
    }

    var value: Bool {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

private actor RefreshWriteBarrierSecretStore: SecretStore {
    private var values: [String: String] = [:]
    private var barrierArmed = false
    private var refreshedWriteEntered = false
    private var entryWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseContinuation: CheckedContinuation<Void, Never>?

    func setSecret(_ secret: String, for key: String) async throws {
        if barrierArmed,
           key == TraktTokenPairStoragePolicy.secretKey,
           secret.contains("refreshed-access") {
            refreshedWriteEntered = true
            let waiters = entryWaiters
            entryWaiters.removeAll(keepingCapacity: false)
            for waiter in waiters { waiter.resume() }
            await withCheckedContinuation { continuation in
                releaseContinuation = continuation
            }
        }
        values[key] = secret
    }

    func getSecret(for key: String) async throws -> String? {
        values[key]
    }

    func deleteSecret(for key: String) async throws {
        values.removeValue(forKey: key)
    }

    func deleteAllSecrets() async throws {
        values.removeAll()
    }

    func arm() {
        barrierArmed = true
    }

    func waitForRefreshedAccessWrite() async {
        guard !refreshedWriteEntered else { return }
        await withCheckedContinuation { continuation in
            entryWaiters.append(continuation)
        }
    }

    func releaseRefreshedAccessWrite() {
        releaseContinuation?.resume()
        releaseContinuation = nil
    }
}

// MARK: - Test Helpers

/// Creates a fresh SettingsManager backed by an isolated in-memory SQLite database.
private func makeSettingsManager() async throws -> (SettingsManager, TestSecretStore) {
    let database = try DatabaseManager(inMemoryNamed: "root-scrobble-test-\(UUID().uuidString)")
    try await database.migrate()
    let secretStore = TestSecretStore()
    let manager = SettingsManager(database: database, secretStore: secretStore)
    return (manager, secretStore)
}

/// Configures SettingsManager with full Trakt credentials and scrobble enabled.
private func enableTraktScrobble(settings: SettingsManager) async throws {
    try await settings.setBool(key: SettingsKeys.traktAutoScrobble, value: true)
    try await settings.setString(key: SettingsKeys.traktClientId, value: "test-client-id")
    try await settings.setString(key: SettingsKeys.traktClientSecret, value: "test-client-secret")
    try await settings.setTraktTokenPair(
        accessToken: "test-access-token",
        refreshToken: "test-refresh-token"
    )
}

/// Configures SettingsManager with Trakt credentials but scrobble disabled.
private func disableTraktScrobble(settings: SettingsManager) async throws {
    try await settings.setBool(key: SettingsKeys.traktAutoScrobble, value: false)
    try await settings.setString(key: SettingsKeys.traktClientId, value: "test-client-id")
    try await settings.setString(key: SettingsKeys.traktClientSecret, value: "test-client-secret")
    try await settings.setTraktTokenPair(
        accessToken: "test-access-token",
        refreshToken: "test-refresh-token"
    )
}

/// Returns a stub URLSession that records request paths and returns scrobble-shaped JSON.
private func makeTrackingSession(tracker: RequestTracker) -> URLSession {
    makeScrobbleStubSession { request in
        let path = request.url?.path ?? ""
        tracker.record(request)
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: 200,
            httpVersion: nil,
            headerFields: nil
        )!
        // Return a valid ScrobbleResponse or TraktSyncResponse depending on path
        let body: String
        if path.contains("/sync/history") {
            body = #"{"added":{"movies":1,"shows":0,"episodes":0}}"#
        } else {
            body = #"{"id":1,"action":"scrobble"}"#
        }
        return (response, Data(body.utf8))
    }
}

// MARK: - Tests

@Suite("Trakt session lifecycle gate")
struct TraktSessionLifecycleGateTests {
    @Test("close rejects new mutations, drains admitted work, and can reopen afterward")
    func closeDrainAndReopenContract() async throws {
        let gate = TraktSessionLifecycleGate()
        let admittedPermit = try #require(gate.acquirePermit())

        gate.closeAdmission()
        #expect(gate.acquirePermit() == nil)

        let drainFinished = CompletionFlag()
        let drain = Task {
            await gate.waitForDrain()
            drainFinished.mark()
        }
        for _ in 0..<20 { await Task.yield() }
        #expect(!drainFinished.value)

        admittedPermit.release()
        await drain.value
        #expect(drainFinished.value)
        #expect(gate.openAdmission())

        let legitimatePermit = try #require(gate.acquirePermit())
        legitimatePermit.release()
    }
}

@Suite("ScrobbleCoordinator - Disabled / No Credentials", .serialized)
struct ScrobbleCoordinatorDisabledTests {

    @Test("startPlayback does nothing when traktAutoScrobble is disabled")
    func startPlaybackNoOpWhenDisabled() async throws {
        let (settings, secretStore) = try await makeSettingsManager()
        try await disableTraktScrobble(settings: settings)

        let tracker = RequestTracker()
        // The coordinator creates TraktSyncService internally, but since scrobble is
        // disabled it should bail before constructing the service (no HTTP calls).
        let coordinator = ScrobbleCoordinator(settingsManager: settings, secretStore: secretStore,
                                              session: makeTrackingSession(tracker: RequestTracker()))
        await coordinator.startPlayback(mediaId: "tt1234567", mediaType: .movie, progress: 0)

        #expect(tracker.paths.isEmpty, "No HTTP requests should be made when scrobble is disabled")
    }

    @Test("startPlayback does nothing when traktAutoScrobble is enabled but no credentials")
    func startPlaybackNoOpWithoutCredentials() async throws {
        let (settings, secretStore) = try await makeSettingsManager()
        // Enable scrobble but provide no client ID / secret / access token
        try await settings.setBool(key: SettingsKeys.traktAutoScrobble, value: true)

        let tracker = RequestTracker()
        let coordinator = ScrobbleCoordinator(settingsManager: settings, secretStore: secretStore,
                                              session: makeTrackingSession(tracker: RequestTracker()))
        await coordinator.startPlayback(mediaId: "tt1234567", mediaType: .movie, progress: 0)

        #expect(tracker.paths.isEmpty, "No HTTP requests should be made without Trakt credentials")
    }

    @Test("startPlayback does nothing when client ID exists but access token is missing")
    func startPlaybackNoOpWithoutAccessToken() async throws {
        let (settings, secretStore) = try await makeSettingsManager()
        try await settings.setBool(key: SettingsKeys.traktAutoScrobble, value: true)
        try await settings.setString(key: SettingsKeys.traktClientId, value: "client-id")
        try await settings.setString(key: SettingsKeys.traktClientSecret, value: "client-secret")
        // No access token set

        let tracker = RequestTracker()
        let coordinator = ScrobbleCoordinator(settingsManager: settings, secretStore: secretStore,
                                              session: makeTrackingSession(tracker: RequestTracker()))
        await coordinator.startPlayback(mediaId: "tt1234567", mediaType: .movie, progress: 0)

        #expect(tracker.paths.isEmpty, "No HTTP requests when access token is missing")
    }

    @Test("pausePlayback is no-op when no active scrobble session")
    func pausePlaybackNoOpWithoutSession() async throws {
        let (settings, secretStore) = try await makeSettingsManager()
        try await enableTraktScrobble(settings: settings)

        let tracker = RequestTracker()
        let coordinator = ScrobbleCoordinator(settingsManager: settings, secretStore: secretStore,
                                              session: makeTrackingSession(tracker: tracker))
        // Call pause without ever calling startPlayback
        await coordinator.pausePlayback(progress: 50)
        #expect(tracker.paths.isEmpty)
    }

    @Test("resumePlayback is no-op when no active scrobble session")
    func resumePlaybackNoOpWithoutSession() async throws {
        let (settings, secretStore) = try await makeSettingsManager()
        try await enableTraktScrobble(settings: settings)

        let tracker = RequestTracker()
        let coordinator = ScrobbleCoordinator(settingsManager: settings, secretStore: secretStore,
                                              session: makeTrackingSession(tracker: tracker))
        // Call resume without ever calling startPlayback
        await coordinator.resumePlayback(progress: 50)
        #expect(tracker.paths.isEmpty)
    }

    @Test("stopPlayback is no-op when no active scrobble session")
    func stopPlaybackNoOpWithoutSession() async throws {
        let (settings, secretStore) = try await makeSettingsManager()
        try await enableTraktScrobble(settings: settings)

        let tracker = RequestTracker()
        let coordinator = ScrobbleCoordinator(settingsManager: settings, secretStore: secretStore,
                                              session: makeTrackingSession(tracker: tracker))
        // Call stop without ever calling startPlayback
        await coordinator.stopPlayback(progress: 95)
        #expect(tracker.paths.isEmpty)
    }
}

@Suite("ScrobbleCoordinator - Active Scrobbling", .serialized)
struct ScrobbleCoordinatorActiveTests {

    @Test("startPlayback sends scrobble/start when enabled with full credentials")
    func startPlaybackScrobblesWhenEnabled() async throws {
        let (settings, secretStore) = try await makeSettingsManager()
        try await enableTraktScrobble(settings: settings)

        let tracker = RequestTracker()
        let session = makeTrackingSession(tracker: tracker)
        let coordinator = ScrobbleCoordinator(
            settingsManager: settings,
            secretStore: secretStore,
            session: session
        )
        await coordinator.startPlayback(mediaId: "tt1234567", mediaType: .movie, progress: 5.0)
        #expect(tracker.contains("/scrobble/start"))
    }

    @Test("TMDb-only playback sends remote scrobble and history")
    func tmdbOnlyPlaybackSendsRemoteScrobbleAndHistory() async throws {
        let (settings, secretStore) = try await makeSettingsManager()
        try await enableTraktScrobble(settings: settings)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: true)

        let tracker = RequestTracker()
        let session = makeTrackingSession(tracker: tracker)
        let coordinator = ScrobbleCoordinator(
            settingsManager: settings,
            secretStore: secretStore,
            session: session
        )

        await coordinator.startPlayback(mediaId: "tmdb-12345", mediaType: .movie, progress: 20)
        await coordinator.pausePlayback(progress: 40)
        await coordinator.resumePlayback(progress: 50)
        await coordinator.stopPlayback(progress: 95)

        #expect(tracker.paths == [
            "/scrobble/start",
            "/scrobble/pause",
            "/scrobble/start",
            "/scrobble/stop",
            "/sync/history",
        ])
        let firstMovie = tracker.bodies.first?["movie"] as? [String: Any]
        let firstIDs = firstMovie?["ids"] as? [String: Any]
        #expect(firstIDs?["tmdb"] as? Int == 12_345)
        #expect(firstIDs?["imdb"] == nil)
        #expect(await coordinator.lastErrorMessage == nil)
    }

    @Test("typed TMDb movie and series scrobbles do not collide")
    func typedTMDbMovieAndSeriesScrobblesDoNotCollide() async throws {
        let (settings, secretStore) = try await makeSettingsManager()
        try await enableTraktScrobble(settings: settings)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)

        let tracker = RequestTracker()
        let session = makeTrackingSession(tracker: tracker)
        let coordinator = ScrobbleCoordinator(
            settingsManager: settings,
            secretStore: secretStore,
            session: session
        )

        await coordinator.startPlayback(mediaId: "movie-tmdb-12345", mediaType: .movie, progress: 10)
        await coordinator.startPlayback(mediaId: "series-tmdb-12345", mediaType: .series, progress: 20)

        #expect(tracker.paths == [
            "/scrobble/start",
            "/scrobble/stop",
            "/scrobble/start",
        ])
        let firstMovie = tracker.bodies.first?["movie"] as? [String: Any]
        let firstMovieIDs = firstMovie?["ids"] as? [String: Any]
        let stoppedMovie = tracker.bodies.dropFirst().first?["movie"] as? [String: Any]
        let stoppedMovieIDs = stoppedMovie?["ids"] as? [String: Any]
        let startedShow = tracker.bodies.last?["show"] as? [String: Any]
        let startedShowIDs = startedShow?["ids"] as? [String: Any]

        #expect(firstMovieIDs?["tmdb"] as? Int == 12_345)
        #expect(stoppedMovieIDs?["tmdb"] as? Int == 12_345)
        #expect(startedShowIDs?["tmdb"] as? Int == 12_345)
        #expect(await coordinator.lastErrorMessage == nil)
    }

    @Test("OMDb-prefixed playback sends IMDb scrobble and history IDs")
    func omdbPrefixedPlaybackSendsIMDbScrobbleAndHistoryIDs() async throws {
        let (settings, secretStore) = try await makeSettingsManager()
        try await enableTraktScrobble(settings: settings)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: true)

        let tracker = RequestTracker()
        let session = makeTrackingSession(tracker: tracker)
        let coordinator = ScrobbleCoordinator(
            settingsManager: settings,
            secretStore: secretStore,
            session: session
        )

        await coordinator.startPlayback(mediaId: "movie-omdb-TT1160419", mediaType: .movie, progress: 20)
        await coordinator.pausePlayback(progress: 40)
        await coordinator.resumePlayback(progress: 50)
        await coordinator.stopPlayback(progress: 95)

        #expect(tracker.paths == [
            "/scrobble/start",
            "/scrobble/pause",
            "/scrobble/start",
            "/scrobble/stop",
            "/sync/history",
        ])
        let firstMovie = tracker.bodies.first?["movie"] as? [String: Any]
        let firstIDs = firstMovie?["ids"] as? [String: Any]
        #expect(firstIDs?["imdb"] as? String == "tt1160419")
        #expect(firstIDs?["tmdb"] == nil)
        #expect(await coordinator.lastErrorMessage == nil)
    }

    @Test("active session sends pause resume and stop scrobbles with normalized progress")
    func activeSessionSendsPauseResumeAndStop() async throws {
        let (settings, secretStore) = try await makeSettingsManager()
        try await enableTraktScrobble(settings: settings)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: true)

        let tracker = RequestTracker()
        let session = makeTrackingSession(tracker: tracker)
        let coordinator = ScrobbleCoordinator(
            settingsManager: settings,
            secretStore: secretStore,
            session: session
        )

        await coordinator.startPlayback(mediaId: "tt1234567", mediaType: .movie, progress: 25)
        await coordinator.pausePlayback(progress: 25.0)
        await coordinator.resumePlayback(progress: 150.0)
        await coordinator.stopPlayback(progress: 80)

        #expect(tracker.paths == [
            "/scrobble/start",
            "/scrobble/pause",
            "/scrobble/start",
            "/scrobble/stop",
        ])
        let progressValues = tracker.bodies.compactMap { $0["progress"] as? Double }
        #expect(progressValues == [25.0, 25.0, 100.0, 80.0])
    }

    @Test("overlapping starts keep later playback identity authoritative")
    func overlappingStartsDoNotPublishStaleIdentity() async throws {
        let (settings, secretStore) = try await makeSettingsManager()
        try await enableTraktScrobble(settings: settings)

        let firstStartEntered = DispatchSemaphore(value: 0)
        let releaseFirstStart = DispatchSemaphore(value: 0)
        let tracker = RequestTracker()
        let session = makeScrobbleStubSession { request in
            tracker.record(request)
            let body = request.httpBody
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let movie = body?["movie"] as? [String: Any]
            let ids = movie?["ids"] as? [String: Any]
            if request.url?.path.hasSuffix("/scrobble/start") == true,
               ids?["imdb"] as? String == "tt1111111" {
                firstStartEntered.signal()
                _ = releaseFirstStart.wait(timeout: .now() + 5)
            }
            let response = HTTPURLResponse(
                url: try #require(request.url),
                statusCode: 200,
                httpVersion: nil,
                headerFields: nil
            )!
            return (response, Data(#"{"id":1,"action":"scrobble"}"#.utf8))
        }
        let coordinator = ScrobbleCoordinator(
            settingsManager: settings,
            secretStore: secretStore,
            session: session
        )

        let first = Task {
            await coordinator.startPlayback(
                mediaId: "tt1111111",
                mediaType: .movie,
                progress: 5
            )
        }
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                _ = firstStartEntered.wait(timeout: .now() + 5)
                continuation.resume()
            }
        }

        let second = Task {
            await coordinator.startPlayback(
                mediaId: "tt2222222",
                mediaType: .movie,
                progress: 10
            )
        }
        // Give the replacement call time to advance the coordinator generation while the
        // original request is still suspended in URL loading.
        try await Task.sleep(for: .milliseconds(50))
        releaseFirstStart.signal()
        await first.value
        await second.value
        await coordinator.pausePlayback(progress: 20)

        let pauseIndex = try #require(tracker.paths.lastIndex(of: "/scrobble/pause"))
        let pausedMovie = tracker.bodies[pauseIndex]["movie"] as? [String: Any]
        let pausedIDs = pausedMovie?["ids"] as? [String: Any]
        #expect(pausedIDs?["imdb"] as? String == "tt2222222")
        #expect(await coordinator.lastErrorMessage == nil)
    }

    @Test("stop scrobble failures are recorded without blocking reset")
    func stopScrobbleErrorIsRecorded() async throws {
        let (settings, secretStore) = try await makeSettingsManager()
        try await enableTraktScrobble(settings: settings)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)

        let session = makeScrobbleStubSession { request in
            let url = request.url!
            let statusCode = url.path.contains("/scrobble/stop") ? 500 : 200
            let response = HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"id":1,"action":"scrobble"}"#.utf8))
        }
        let coordinator = ScrobbleCoordinator(
            settingsManager: settings,
            secretStore: secretStore,
            session: session
        )

        await coordinator.startPlayback(mediaId: "tt1234567", mediaType: .movie, progress: 0)
        await coordinator.stopPlayback(progress: 50)

        #expect(await coordinator.lastErrorMessage?.contains("stop scrobble failed") == true)

        await coordinator.pausePlayback(progress: 60)
        #expect(await coordinator.lastErrorMessage?.contains("stop scrobble failed") == true)
    }

    @Test("pausePlayback only works after startPlayback has been called")
    func pauseRequiresActiveSession() async throws {
        let (settings, secretStore) = try await makeSettingsManager()
        try await enableTraktScrobble(settings: settings)

        let tracker = RequestTracker()
        let coordinator = ScrobbleCoordinator(settingsManager: settings, secretStore: secretStore,
                                              session: makeTrackingSession(tracker: tracker))

        // Pause without start -- should be a silent no-op (guarded by isScrobbling)
        await coordinator.pausePlayback(progress: 30.0)

        #expect(tracker.paths.isEmpty)

        // Now start a session
        await coordinator.startPlayback(mediaId: "tt9999999", mediaType: .series, progress: 0)

        // Pause after start -- should proceed (isScrobbling is true)
        await coordinator.pausePlayback(progress: 30.0)
        #expect(tracker.paths == ["/scrobble/start", "/scrobble/pause"])
        #expect(tracker.bodies.last?["progress"] as? Double == 30)
    }

    @Test("resumePlayback only works after startPlayback has been called")
    func resumeRequiresActiveSession() async throws {
        let (settings, secretStore) = try await makeSettingsManager()
        try await enableTraktScrobble(settings: settings)

        let tracker = RequestTracker()
        let coordinator = ScrobbleCoordinator(settingsManager: settings, secretStore: secretStore,
                                              session: makeTrackingSession(tracker: tracker))

        // Resume without start -- should be a silent no-op
        await coordinator.resumePlayback(progress: 50.0)

        #expect(tracker.paths.isEmpty)

        // Now start a session
        await coordinator.startPlayback(mediaId: "tt5555555", mediaType: .movie, progress: 0)

        // Resume after start -- should proceed
        await coordinator.resumePlayback(progress: 50.0)
        #expect(tracker.paths == ["/scrobble/start", "/scrobble/start"])
        #expect(tracker.bodies.last?["progress"] as? Double == 50)
    }

    @Test("stopPlayback resets internal state so subsequent calls are no-ops")
    func stopResetsState() async throws {
        let (settings, secretStore) = try await makeSettingsManager()
        try await enableTraktScrobble(settings: settings)

        let tracker = RequestTracker()
        let coordinator = ScrobbleCoordinator(settingsManager: settings, secretStore: secretStore,
                                              session: makeTrackingSession(tracker: tracker))

        // Start a scrobble session
        await coordinator.startPlayback(mediaId: "tt1111111", mediaType: .movie, progress: 0)

        // Stop the session
        await coordinator.stopPlayback(progress: 50.0)

        // After stop, pause/resume/stop should all be no-ops
        await coordinator.pausePlayback(progress: 60.0)
        await coordinator.resumePlayback(progress: 60.0)
        await coordinator.stopPlayback(progress: 70.0)
        #expect(tracker.paths == ["/scrobble/start", "/scrobble/stop"])
    }

    @Test("multiple startPlayback calls overwrite active media")
    func startPlaybackOverwritesActiveMedia() async throws {
        let (settings, secretStore) = try await makeSettingsManager()
        try await enableTraktScrobble(settings: settings)

        let tracker = RequestTracker()
        let coordinator = ScrobbleCoordinator(settingsManager: settings, secretStore: secretStore,
                                              session: makeTrackingSession(tracker: tracker))

        // Start with one media item
        await coordinator.startPlayback(mediaId: "tt1111111", mediaType: .movie, progress: 0)

        // Start with a different media item (overwrites)
        await coordinator.startPlayback(mediaId: "tt2222222", mediaType: .series, progress: 0)

        // Stop should work for the second item
        await coordinator.stopPlayback(progress: 50.0)
        #expect(tracker.paths == ["/scrobble/start", "/scrobble/start", "/scrobble/stop"])
        let stopped = tracker.bodies.last?["show"] as? [String: Any]
        let ids = stopped?["ids"] as? [String: Any]
        #expect(ids?["imdb"] as? String == "tt2222222")
    }

    @Test(arguments: [0.85, 1.0, 80.0, 85.0])
    func playerPercentIsPreservedThroughClose(close: Double) async throws {
        let (settings, store) = try await makeSettingsManager()
        try await enableTraktScrobble(settings: settings)
        let tracker = RequestTracker()
        let coordinator = ScrobbleCoordinator(settingsManager: settings, secretStore: store,
                                              session: makeTrackingSession(tracker: tracker))
        let start = PlayerViewPolicy.scrobbleProgressPercent(currentTime: 5, duration: 2_000)
        await coordinator.startPlayback(mediaId: "tt1234567", mediaType: .movie, progress: start)
        await coordinator.pausePlayback(progress: 0.5)
        await coordinator.resumePlayback(progress: 0.75)
        await coordinator.stopPlayback(progress: close)

        let actions = ["/scrobble/start", "/scrobble/pause", "/scrobble/start", "/scrobble/stop"]
        #expect(tracker.paths == actions + (close > 80 ? ["/sync/history"] : []))
        let bodies = tracker.bodies
        #expect(bodies.compactMap { $0["progress"] as? Double } == [0.25, 0.5, 0.75, close])
        for body in bodies.prefix(4) {
            let movie = body["movie"] as? [String: Any]
            #expect(movie?["ids"] as? [String: String] == ["imdb": "tt1234567"])
        }
        if close > 80 {
            let movies = bodies.last?["movies"] as? [[String: Any]]
            #expect(movies?.first?["ids"] as? [String: String] == ["imdb": "tt1234567"])
        }
    }

    @Test func episodeReplacementUsesLastReportedPositionAndExactOutgoingIdentity() async throws {
        let (settings, store) = try await makeSettingsManager()
        try await enableTraktScrobble(settings: settings)
        let tracker = RequestTracker()
        let coordinator = ScrobbleCoordinator(settingsManager: settings, secretStore: store,
                                              session: makeTrackingSession(tracker: tracker))
        let show = "tt1234567"
        await coordinator.startPlayback(mediaId: show, mediaType: .series, progress: 40, episodeId: "s01e01")
        await coordinator.startPlayback(mediaId: show, mediaType: .series, progress: 2, episodeId: "s01e02")
        await coordinator.pausePlayback(progress: 44)
        await coordinator.resumePlayback(progress: 91)
        await coordinator.startPlayback(mediaId: show, mediaType: .series, progress: 3, episodeId: "s01e03")
        await coordinator.pausePlayback(progress: 33)
        await coordinator.startPlayback(mediaId: "local", mediaType: .series, progress: 1)
        #expect(tracker.paths == [
            "/scrobble/start", "/scrobble/stop", "/scrobble/start", "/scrobble/pause",
            "/scrobble/start", "/scrobble/stop", "/sync/history", "/scrobble/start",
            "/scrobble/pause", "/scrobble/stop",
        ])
        let bodies = tracker.bodies.filter { $0["progress"] != nil }
        #expect(bodies.compactMap { $0["progress"] as? Double } == [40, 40, 2, 44, 91, 91, 3, 33, 33])
        for (body, number) in zip(bodies, [1, 1, 2, 2, 2, 2, 3, 3, 3]) {
            let series = body["show"] as? [String: Any]
            #expect(series?["ids"] as? [String: String] == ["imdb": show])
            #expect(body["episode"] as? [String: Int] == ["season": 1, "number": number])
        }
        let shows = tracker.bodies.first { $0["shows"] != nil }?["shows"] as? [[String: Any]]
        #expect(shows?.first?["ids"] as? [String: String] == ["imdb": show])
        let seasons = shows?.first?["seasons"] as? [[String: Any]]
        #expect(seasons?.first?["number"] as? Int == 1)
        let episodes = seasons?.first?["episodes"] as? [[String: Any]]
        #expect(episodes?.first?["number"] as? Int == 2)
    }

    @Test func replacementWithoutAPositiveSampleDoesNotResetRemoteProgress() async throws {
        let (settings, store) = try await makeSettingsManager()
        try await enableTraktScrobble(settings: settings)
        let tracker = RequestTracker()
        let coordinator = ScrobbleCoordinator(settingsManager: settings, secretStore: store,
                                              session: makeTrackingSession(tracker: tracker))
        await coordinator.startPlayback(mediaId: "tt1234567", mediaType: .series, progress: 0, episodeId: "s01e01")
        await coordinator.startPlayback(mediaId: "tt1234567", mediaType: .series, progress: 2, episodeId: "s01e02")
        #expect(tracker.paths == ["/scrobble/start", "/scrobble/start"])
        #expect(tracker.bodies.compactMap { $0["progress"] as? Double } == [0, 2])
    }

    @Test func explicitEpisodeStopPreventsDuplicateFallback() async throws {
        let (settings, store) = try await makeSettingsManager()
        try await enableTraktScrobble(settings: settings)
        let tracker = RequestTracker()
        let coordinator = ScrobbleCoordinator(settingsManager: settings, secretStore: store,
                                              session: makeTrackingSession(tracker: tracker))
        await coordinator.startPlayback(mediaId: "tt1234567", mediaType: .series, progress: 0.5, episodeId: "s01e01")
        await coordinator.stopPlayback(progress: 92)
        await coordinator.startPlayback(mediaId: "tt1234567", mediaType: .series, progress: 1, episodeId: "s01e02")
        #expect(tracker.paths == ["/scrobble/start", "/scrobble/stop", "/sync/history", "/scrobble/start"])
        #expect(tracker.bodies.compactMap { $0["progress"] as? Double } == [0.5, 92, 1])
        let episodes = tracker.bodies.compactMap { $0["episode"] as? [String: Int] }
        #expect(episodes.compactMap { $0["number"] } == [1, 1, 2])
    }

    @Test("negative progress values normalize to zero before scrobbling")
    func negativeProgressNormalizesToZeroInScrobbleRequests() async throws {
        let (settings, secretStore) = try await makeSettingsManager()
        try await enableTraktScrobble(settings: settings)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)

        let tracker = RequestTracker()
        let session = makeTrackingSession(tracker: tracker)
        let coordinator = ScrobbleCoordinator(
            settingsManager: settings,
            secretStore: secretStore,
            session: session
        )

        await coordinator.startPlayback(mediaId: "tt91000001", mediaType: .movie, progress: -0.25)
        await coordinator.pausePlayback(progress: -12)
        await coordinator.resumePlayback(progress: -1)
        await coordinator.stopPlayback(progress: -5)

        #expect(tracker.paths == [
            "/scrobble/start",
            "/scrobble/pause",
            "/scrobble/start",
            "/scrobble/stop",
        ])
        #expect(tracker.bodies.compactMap { $0["progress"] as? Double } == [0, 0, 0, 0])
    }
}

@Suite("ScrobbleCoordinator - History Integration", .serialized)
struct ScrobbleCoordinatorHistoryTests {

    @Test("stopPlayback attempts addToHistory when progress > 80 and history sync enabled")
    func stopAddsToHistoryAbove80() async throws {
        let (settings, secretStore) = try await makeSettingsManager()
        try await enableTraktScrobble(settings: settings)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: true)

        let tracker = RequestTracker()
        let coordinator = ScrobbleCoordinator(settingsManager: settings, secretStore: secretStore,
                                              session: makeTrackingSession(tracker: tracker))

        // Start a scrobble session
        await coordinator.startPlayback(mediaId: "tt1234567", mediaType: .movie, progress: 0)

        // Stop with progress > 80 -- should attempt addToHistory
        await coordinator.stopPlayback(progress: 95.0)
        #expect(tracker.paths == ["/scrobble/start", "/scrobble/stop", "/sync/history"])
    }

    @Test("stopPlayback does NOT attempt addToHistory when progress <= 80")
    func stopSkipsHistoryBelow80() async throws {
        let (settings, secretStore) = try await makeSettingsManager()
        try await enableTraktScrobble(settings: settings)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: true)

        let tracker = RequestTracker()
        let coordinator = ScrobbleCoordinator(settingsManager: settings, secretStore: secretStore,
                                              session: makeTrackingSession(tracker: tracker))

        // Start a scrobble session
        await coordinator.startPlayback(mediaId: "tt1234567", mediaType: .movie, progress: 0)

        // Stop with progress <= 80 -- should NOT attempt addToHistory
        await coordinator.stopPlayback(progress: 50.0)
        #expect(tracker.paths == ["/scrobble/start", "/scrobble/stop"])
    }

    @Test("stopPlayback does NOT attempt addToHistory when progress is exactly 80")
    func stopSkipsHistoryAtExactly80() async throws {
        let (settings, secretStore) = try await makeSettingsManager()
        try await enableTraktScrobble(settings: settings)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: true)

        let tracker = RequestTracker()
        let coordinator = ScrobbleCoordinator(settingsManager: settings, secretStore: secretStore,
                                              session: makeTrackingSession(tracker: tracker))
        await coordinator.startPlayback(mediaId: "tt1234567", mediaType: .movie, progress: 0)

        // Exactly 80 should NOT trigger history (the check is > 80, not >=)
        await coordinator.stopPlayback(progress: 80.0)
        #expect(tracker.paths == ["/scrobble/start", "/scrobble/stop"])
    }

    @Test("stopPlayback skips addToHistory when traktSyncHistory is disabled")
    func stopSkipsHistoryWhenDisabled() async throws {
        let (settings, secretStore) = try await makeSettingsManager()
        try await enableTraktScrobble(settings: settings)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: false)

        let tracker = RequestTracker()
        let coordinator = ScrobbleCoordinator(settingsManager: settings, secretStore: secretStore,
                                              session: makeTrackingSession(tracker: tracker))
        await coordinator.startPlayback(mediaId: "tt1234567", mediaType: .movie, progress: 0)

        // Even with progress > 80, history sync disabled means no addToHistory call
        await coordinator.stopPlayback(progress: 99.0)
        #expect(tracker.paths == ["/scrobble/start", "/scrobble/stop"])
    }

    @Test("stopPlayback with progress 100 triggers addToHistory for completed playback")
    func stopAt100TriggersHistory() async throws {
        let (settings, secretStore) = try await makeSettingsManager()
        try await enableTraktScrobble(settings: settings)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: true)

        let tracker = RequestTracker()
        let coordinator = ScrobbleCoordinator(settingsManager: settings, secretStore: secretStore,
                                              session: makeTrackingSession(tracker: tracker))
        await coordinator.startPlayback(mediaId: "tt7777777", mediaType: .series, progress: 0)

        // 100% completion should definitely trigger history
        await coordinator.stopPlayback(progress: 100.0)
        #expect(tracker.paths == ["/scrobble/start", "/scrobble/stop", "/sync/history"])
    }

    @Test("stopPlayback treats 85 percent as past the history threshold")
    func percentProgressTriggersHistoryWhenPastThreshold() async throws {
        let (settings, secretStore) = try await makeSettingsManager()
        try await enableTraktScrobble(settings: settings)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: true)

        let tracker = RequestTracker()
        let session = makeTrackingSession(tracker: tracker)
        let coordinator = ScrobbleCoordinator(
            settingsManager: settings,
            secretStore: secretStore,
            session: session
        )

        await coordinator.startPlayback(mediaId: "tt91000002", mediaType: .movie, progress: 0)
        await coordinator.stopPlayback(progress: 85)

        #expect(tracker.contains("/sync/history"))
    }

    @Test("history sync defaults enabled when the setting is absent")
    func stopUsesDefaultEnabledHistorySettingWhenMissing() async throws {
        let (settings, secretStore) = try await makeSettingsManager()
        try await enableTraktScrobble(settings: settings)

        let tracker = RequestTracker()
        let session = makeTrackingSession(tracker: tracker)
        let coordinator = ScrobbleCoordinator(
            settingsManager: settings,
            secretStore: secretStore,
            session: session
        )

        await coordinator.startPlayback(mediaId: "tt91000003", mediaType: .movie, progress: 0)
        await coordinator.stopPlayback(progress: 85)

        #expect(tracker.contains("/sync/history"))
    }
}

@Suite("ScrobbleCoordinator - Settings Gate Logic", .serialized)
struct ScrobbleCoordinatorSettingsGateTests {

    @Test("coordinator respects traktAutoScrobble=false even with all credentials present")
    func scrobbleDisabledBlocksAllActions() async throws {
        let (settings, secretStore) = try await makeSettingsManager()
        try await disableTraktScrobble(settings: settings)

        let tracker = RequestTracker()
        let coordinator = ScrobbleCoordinator(settingsManager: settings, secretStore: secretStore,
                                              session: makeTrackingSession(tracker: tracker))
        await coordinator.startPlayback(mediaId: "tt1234567", mediaType: .movie, progress: 0)

        // Scrobbling is off, but the independent history setting still defaults to on.
        await coordinator.pausePlayback(progress: 25.0)
        await coordinator.resumePlayback(progress: 25.0)
        await coordinator.stopPlayback(progress: 90.0)
        #expect(tracker.paths == ["/sync/history"])
    }

    @Test("coordinator requires non-empty client ID")
    func emptyClientIdBlocksScrobble() async throws {
        let (settings, secretStore) = try await makeSettingsManager()
        try await settings.setBool(key: SettingsKeys.traktAutoScrobble, value: true)
        try await settings.setString(key: SettingsKeys.traktClientId, value: "")
        try await settings.setString(key: SettingsKeys.traktClientSecret, value: "secret")
        try await settings.setString(key: SettingsKeys.traktAccessToken, value: "token")

        let tracker = RequestTracker()
        let coordinator = ScrobbleCoordinator(settingsManager: settings, secretStore: secretStore,
                                              session: makeTrackingSession(tracker: tracker))
        await coordinator.startPlayback(mediaId: "tt1234567", mediaType: .movie, progress: 0)

        // isScrobbling should remain false due to empty client ID
        await coordinator.pausePlayback(progress: 30.0)
        #expect(tracker.paths.isEmpty)
    }

    @Test("coordinator requires non-empty client secret")
    func emptyClientSecretBlocksScrobble() async throws {
        let (settings, secretStore) = try await makeSettingsManager()
        try await settings.setBool(key: SettingsKeys.traktAutoScrobble, value: true)
        try await settings.setString(key: SettingsKeys.traktClientId, value: "client-id")
        try await settings.setString(key: SettingsKeys.traktClientSecret, value: "")
        try await settings.setString(key: SettingsKeys.traktAccessToken, value: "token")

        let tracker = RequestTracker()
        let coordinator = ScrobbleCoordinator(settingsManager: settings, secretStore: secretStore,
                                              session: makeTrackingSession(tracker: tracker))
        await coordinator.startPlayback(mediaId: "tt1234567", mediaType: .movie, progress: 0)
        await coordinator.pausePlayback(progress: 30.0)
        #expect(tracker.paths.isEmpty)
    }

    @Test("coordinator requires non-empty access token")
    func emptyAccessTokenBlocksScrobble() async throws {
        let (settings, secretStore) = try await makeSettingsManager()
        try await settings.setBool(key: SettingsKeys.traktAutoScrobble, value: true)
        try await settings.setString(key: SettingsKeys.traktClientId, value: "client-id")
        try await settings.setString(key: SettingsKeys.traktClientSecret, value: "secret")
        try await settings.setString(key: SettingsKeys.traktAccessToken, value: "")

        let tracker = RequestTracker()
        let coordinator = ScrobbleCoordinator(settingsManager: settings, secretStore: secretStore,
                                              session: makeTrackingSession(tracker: tracker))
        await coordinator.startPlayback(mediaId: "tt1234567", mediaType: .movie, progress: 0)
        await coordinator.pausePlayback(progress: 30.0)
        #expect(tracker.paths.isEmpty)
    }

    @Test("coordinator revalidates persisted tokens before using a cached Trakt service")
    func tokenRemovalBlocksCachedScrobbleSession() async throws {
        let (settings, secretStore) = try await makeSettingsManager()
        try await enableTraktScrobble(settings: settings)

        let tracker = RequestTracker()
        let session = makeTrackingSession(tracker: tracker)
        let coordinator = ScrobbleCoordinator(
            settingsManager: settings,
            secretStore: secretStore,
            session: session
        )

        await coordinator.startPlayback(mediaId: "tt1234567", mediaType: .movie, progress: 0)
        #expect(tracker.paths.filter { $0.contains("/scrobble/start") }.count == 1)

        try await settings.setString(key: SettingsKeys.traktAccessToken, value: nil)
        try await settings.setString(key: SettingsKeys.traktRefreshToken, value: nil)

        await coordinator.stopPlayback(progress: 45.0)

        #expect(tracker.paths.filter { $0.contains("/scrobble/stop") }.isEmpty)
    }

    @Test("invalidateTraktSession clears cached playback state and stops follow-up scrobbles")
    func invalidateTraktSessionClearsCachedState() async throws {
        let (settings, secretStore) = try await makeSettingsManager()
        try await enableTraktScrobble(settings: settings)

        let tracker = RequestTracker()
        let session = makeTrackingSession(tracker: tracker)
        let coordinator = ScrobbleCoordinator(
            settingsManager: settings,
            secretStore: secretStore,
            session: session
        )

        await coordinator.startPlayback(mediaId: "tt1234567", mediaType: .movie, progress: 0)
        #expect(tracker.contains("/scrobble/start"))

        await coordinator.invalidateTraktSession()
        await coordinator.stopPlayback(progress: 95.0)

        #expect(tracker.paths.filter { $0.contains("/scrobble/stop") }.isEmpty)
        #expect(await coordinator.lastErrorMessage == nil)
    }

    @Test("coordinator works with movie and series media types")
    func bothMediaTypesWork() async throws {
        let (settings, secretStore) = try await makeSettingsManager()
        try await enableTraktScrobble(settings: settings)

        let tracker = RequestTracker()
        let coordinator = ScrobbleCoordinator(settingsManager: settings, secretStore: secretStore,
                                              session: makeTrackingSession(tracker: tracker))

        // Movie
        await coordinator.startPlayback(mediaId: "tt1234567", mediaType: .movie, progress: 0)
        await coordinator.stopPlayback(progress: 50.0)

        // Series
        await coordinator.startPlayback(mediaId: "tt9876543", mediaType: .series, progress: 0)
        await coordinator.stopPlayback(progress: 50.0)
        #expect(tracker.paths == ["/scrobble/start", "/scrobble/stop", "/scrobble/start", "/scrobble/stop"])
        let movie = tracker.bodies.first?["movie"] as? [String: Any]
        let show = tracker.bodies.last?["show"] as? [String: Any]
        let movieIDs = movie?["ids"] as? [String: Any]
        let showIDs = show?["ids"] as? [String: Any]
        #expect(movieIDs?["imdb"] as? String == "tt1234567")
        #expect(showIDs?["imdb"] as? String == "tt9876543")
    }
}

@Suite("ScrobbleCoordinator - Error Resilience", .serialized)
struct ScrobbleCoordinatorErrorResilienceTests {

    @Test("ordinary token refresh persists both credentials when session remains authorized")
    func ordinaryRefreshPersistsCredentials() async throws {
        let (settings, secretStore) = try await makeSettingsManager()
        try await enableTraktScrobble(settings: settings)

        let session = makeScrobbleStubSession { request in
            let url = try #require(request.url)
            if url.path.hasSuffix("/oauth/token") {
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: nil
                )!
                return (
                    response,
                    Data(#"{"access_token":"refreshed-access","refresh_token":"refreshed-refresh"}"#.utf8)
                )
            }

            let authorization = request.value(forHTTPHeaderField: "Authorization")
            let status = authorization == "Bearer test-access-token" ? 401 : 200
            let response = HTTPURLResponse(
                url: url,
                statusCode: status,
                httpVersion: nil,
                headerFields: nil
            )!
            return (response, Data(#"{"id":1,"action":"start"}"#.utf8))
        }
        let coordinator = ScrobbleCoordinator(
            settingsManager: settings,
            secretStore: secretStore,
            session: session
        )

        await coordinator.startPlayback(
            mediaId: "movie-omdb-tt1160419",
            mediaType: .movie,
            progress: 5
        )

        #expect(try await settings.getString(key: SettingsKeys.traktAccessToken) == "refreshed-access")
        #expect(try await settings.getString(key: SettingsKeys.traktRefreshToken) == "refreshed-refresh")
    }

    @Test("disconnect invalidates an in-flight token refresh callback")
    func disconnectRejectsStaleRefreshPersistence() async throws {
        let (settings, secretStore) = try await makeSettingsManager()
        try await enableTraktScrobble(settings: settings)

        let refreshEntered = DispatchSemaphore(value: 0)
        let releaseRefresh = DispatchSemaphore(value: 0)
        let session = makeScrobbleStubSession { request in
            let url = try #require(request.url)
            if url.path.hasSuffix("/oauth/token") {
                refreshEntered.signal()
                _ = releaseRefresh.wait(timeout: .now() + 5)
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: nil
                )!
                return (
                    response,
                    Data(#"{"access_token":"refreshed-access","refresh_token":"refreshed-refresh"}"#.utf8)
                )
            }

            let authorization = request.value(forHTTPHeaderField: "Authorization")
            let status = authorization == "Bearer test-access-token" ? 401 : 200
            let response = HTTPURLResponse(
                url: url,
                statusCode: status,
                httpVersion: nil,
                headerFields: nil
            )!
            return (response, Data(#"{"id":1,"action":"start"}"#.utf8))
        }
        let lifecycleGate = TraktSessionLifecycleGate()
        let coordinator = ScrobbleCoordinator(
            settingsManager: settings,
            secretStore: secretStore,
            session: session,
            lifecycleGate: lifecycleGate
        )

        let playback = Task {
            await coordinator.startPlayback(
                mediaId: "movie-omdb-tt1160419",
                mediaType: .movie,
                progress: 5
            )
        }
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                _ = refreshEntered.wait(timeout: .now() + 5)
                continuation.resume()
            }
        }

        lifecycleGate.closeAdmission()
        let invalidation = Task {
            await coordinator.invalidateTraktSession()
        }
        releaseRefresh.signal()
        await invalidation.value
        try await settings.setString(key: SettingsKeys.traktAccessToken, value: nil)
        try await settings.setString(key: SettingsKeys.traktRefreshToken, value: nil)
        await playback.value

        #expect(try await settings.getString(key: SettingsKeys.traktAccessToken) == nil)
        #expect(try await settings.getString(key: SettingsKeys.traktRefreshToken) == nil)
    }

    @Test("session invalidation drains a refresh callback already inside credential persistence")
    func invalidationDrainsRefreshCallbackAlreadyPersistingCredentials() async throws {
        let database = try DatabaseManager(
            inMemoryNamed: "scrobble-refresh-persistence-race-\(UUID().uuidString)"
        )
        try await database.migrate()
        let secretStore = RefreshWriteBarrierSecretStore()
        let settings = SettingsManager(database: database, secretStore: secretStore)
        try await enableTraktScrobble(settings: settings)
        await secretStore.arm()

        let session = makeScrobbleStubSession { request in
            let url = try #require(request.url)
            if url.path.hasSuffix("/oauth/token") {
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: nil
                )!
                return (
                    response,
                    Data(#"{"access_token":"refreshed-access","refresh_token":"refreshed-refresh"}"#.utf8)
                )
            }

            let authorization = request.value(forHTTPHeaderField: "Authorization")
            let status = authorization == "Bearer test-access-token" ? 401 : 200
            let response = HTTPURLResponse(
                url: url,
                statusCode: status,
                httpVersion: nil,
                headerFields: nil
            )!
            return (response, Data(#"{"id":1,"action":"start"}"#.utf8))
        }
        let lifecycleGate = TraktSessionLifecycleGate()
        let coordinator = ScrobbleCoordinator(
            settingsManager: settings,
            secretStore: secretStore,
            session: session,
            lifecycleGate: lifecycleGate
        )

        let playback = Task {
            await coordinator.startPlayback(
                mediaId: "movie-omdb-tt1160419",
                mediaType: .movie,
                progress: 5
            )
        }
        await secretStore.waitForRefreshedAccessWrite()

        lifecycleGate.closeAdmission()
        let invalidationStarted = CompletionFlag()
        let invalidationFinished = CompletionFlag()
        let invalidation = Task {
            invalidationStarted.mark()
            await coordinator.invalidateTraktSession()
            invalidationFinished.mark()
        }
        while !invalidationStarted.value {
            await Task.yield()
        }
        for _ in 0..<20 {
            await Task.yield()
        }
        #expect(!invalidationFinished.value)

        await secretStore.releaseRefreshedAccessWrite()
        await invalidation.value

        // AppState deletes persisted credentials only after invalidation drains
        // admitted callback writes, so the deletion is the final mutation.
        try await settings.setString(key: SettingsKeys.traktAccessToken, value: nil)
        try await settings.setString(key: SettingsKeys.traktRefreshToken, value: nil)
        await playback.value

        #expect(invalidationFinished.value)
        #expect(try await settings.getString(key: SettingsKeys.traktAccessToken) == nil)
        #expect(try await settings.getString(key: SettingsKeys.traktRefreshToken) == nil)
    }

    @Test("disconnect during stop scrobble prevents a follow-up history mutation")
    func disconnectDuringStopPreventsFollowUpHistoryMutation() async throws {
        let (settings, secretStore) = try await makeSettingsManager()
        try await enableTraktScrobble(settings: settings)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: true)

        let stopEntered = DispatchSemaphore(value: 0)
        let releaseStop = DispatchSemaphore(value: 0)
        let tracker = RequestTracker()
        let session = makeScrobbleStubSession { request in
            let url = try #require(request.url)
            tracker.record(request)
            if url.path.hasSuffix("/scrobble/stop") {
                stopEntered.signal()
                _ = releaseStop.wait(timeout: .now() + 5)
            }

            let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: nil,
                headerFields: nil
            )!
            let body = url.path.hasSuffix("/sync/history")
                ? #"{"added":{"movies":1,"shows":0,"episodes":0}}"#
                : #"{"id":1,"action":"scrobble"}"#
            return (response, Data(body.utf8))
        }
        let lifecycleGate = TraktSessionLifecycleGate()
        let coordinator = ScrobbleCoordinator(
            settingsManager: settings,
            secretStore: secretStore,
            session: session,
            lifecycleGate: lifecycleGate
        )

        await coordinator.startPlayback(
            mediaId: "movie-omdb-tt1160419",
            mediaType: .movie,
            progress: 5
        )
        let stopTask = Task {
            await coordinator.stopPlayback(progress: 95)
        }
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                _ = stopEntered.wait(timeout: .now() + 5)
                continuation.resume()
            }
        }

        lifecycleGate.closeAdmission()
        let invalidation = Task {
            await coordinator.invalidateTraktSession()
        }
        releaseStop.signal()
        await invalidation.value
        await stopTask.value

        #expect(tracker.contains("/scrobble/stop"))
        #expect(!tracker.contains("/sync/history"))
        let tokens = await coordinator.lastErrorMessage
        #expect(tokens == nil)
    }

    @Test("recorded scrobble errors redact URLs and provider credentials")
    func recordedScrobbleErrorsRedactSensitiveValues() {
        let message = ScrobbleCoordinator.sanitizedErrorMessage(
            operation: "Trakt start scrobble failed",
            error: SecretBearingScrobbleError()
        )

        #expect(message.contains("Trakt start scrobble failed"))
        // Batch 53c: hidden values are left out of shown text, not shown as "REDACTED".
        #expect(!message.contains("REDACTED"))
        #expect(!message.contains("trakt-client-secret-value"))
        #expect(!message.contains("trakt-access-token-value"))
        #expect(!message.contains("traktBearerTokenValue1234567890"))
        #expect(!message.contains("omdb-secret-value"))
    }

    @Test("scrobble errors are non-fatal and do not propagate")
    func scrobbleErrorsSwallowed() async throws {
        let (settings, secretStore) = try await makeSettingsManager()
        try await enableTraktScrobble(settings: settings)

        let session = makeScrobbleStubSession { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: nil)!
            return (response, Data())
        }

        let coordinator = ScrobbleCoordinator(
            settingsManager: settings,
            secretStore: secretStore,
            session: session
        )
        await coordinator.startPlayback(mediaId: "tt1234567", mediaType: .movie, progress: 0)
        let lastError = await coordinator.lastErrorMessage
        #expect(lastError?.contains("start scrobble failed") == true)

        // Even if startScrobble fails, subsequent calls should not crash
        await coordinator.pausePlayback(progress: 25.0)
        await coordinator.resumePlayback(progress: 50.0)
        await coordinator.stopPlayback(progress: 75.0)
    }

    @Test("history sync errors are recorded when stopPlayback adds to history")
    func historySyncErrorsAreRecorded() async throws {
        let (settings, secretStore) = try await makeSettingsManager()
        try await enableTraktScrobble(settings: settings)

        let session = makeScrobbleStubSession { request in
            let url = request.url!
            let path = url.path
            let statusCode: Int = path.contains("/sync/history") ? 500 : 200
            let response = HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: nil, headerFields: nil)!
            let body: String
            if path.contains("/sync/history") {
                body = "{}"
            } else {
                body = #"{"id":1,"action":"scrobble"}"#
            }
            return (response, Data(body.utf8))
        }

        let coordinator = ScrobbleCoordinator(
            settingsManager: settings,
            secretStore: secretStore,
            session: session
        )

        await coordinator.startPlayback(mediaId: "tt1234567", mediaType: .movie, progress: 0)
        await coordinator.stopPlayback(progress: 95.0)

        let lastError = await coordinator.lastErrorMessage
        #expect(lastError?.contains("history sync failed") == true)
    }

    @Test("pause and resume scrobble failures are recorded after successful start")
    func pauseAndResumeErrorsAreRecorded() async throws {
        let (settings, secretStore) = try await makeSettingsManager()
        try await enableTraktScrobble(settings: settings)

        let session = makeScrobbleStubSession { request in
            let path = request.url!.path
            let body = request.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let statusCode = path.contains("/scrobble/pause")
                || (path.contains("/scrobble/start") && body.contains(#""progress":50"#))
                ? 500
                : 200
            let response = HTTPURLResponse(url: request.url!, statusCode: statusCode, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"id":1,"action":"scrobble"}"#.utf8))
        }
        let coordinator = ScrobbleCoordinator(
            settingsManager: settings,
            secretStore: secretStore,
            session: session
        )

        await coordinator.startPlayback(mediaId: "tt1234567", mediaType: .movie, progress: 10)
        await coordinator.pausePlayback(progress: 25)
        #expect(await coordinator.lastErrorMessage?.contains("pause scrobble failed") == true)

        await coordinator.resumePlayback(progress: 50)
        #expect(await coordinator.lastErrorMessage?.contains("resume scrobble failed") == true)
    }

    @Test("history sync still runs when start scrobble failed but playback meaningfully completed")
    func historySyncStillRunsAfterStartFailure() async throws {
        let (settings, secretStore) = try await makeSettingsManager()
        try await enableTraktScrobble(settings: settings)
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: true)

        let tracker = RequestTracker()
        let session = makeScrobbleStubSession { request in
            let url = request.url!
            let path = url.path
            tracker.record(path)
            let statusCode = path.contains("/scrobble/start") ? 500 : 200
            let response = HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: nil, headerFields: nil)!
            let body = path.contains("/sync/history")
                ? #"{"added":{"movies":1,"shows":0,"episodes":0}}"#
                : #"{"id":1,"action":"scrobble"}"#
            return (response, Data(body.utf8))
        }

        let coordinator = ScrobbleCoordinator(
            settingsManager: settings,
            secretStore: secretStore,
            session: session
        )

        await coordinator.startPlayback(mediaId: "tt91000004", mediaType: .movie, progress: 0)
        await coordinator.stopPlayback(progress: 95)

        #expect(tracker.contains("/sync/history"))
    }

    @Test("coordinator can be reused after stopPlayback")
    func coordinatorReusableAfterStop() async throws {
        let (settings, secretStore) = try await makeSettingsManager()
        try await enableTraktScrobble(settings: settings)

        let tracker = RequestTracker()
        let coordinator = ScrobbleCoordinator(settingsManager: settings, secretStore: secretStore,
                                              session: makeTrackingSession(tracker: tracker))

        // First session
        await coordinator.startPlayback(mediaId: "tt1111111", mediaType: .movie, progress: 0)
        await coordinator.stopPlayback(progress: 40.0)

        // Second session -- coordinator should work again
        await coordinator.startPlayback(mediaId: "tt2222222", mediaType: .series, progress: 0)
        await coordinator.pausePlayback(progress: 30.0)
        await coordinator.resumePlayback(progress: 30.0)
        await coordinator.stopPlayback(progress: 85.0)
        #expect(tracker.paths == [
            "/scrobble/start", "/scrobble/stop",
            "/scrobble/start", "/scrobble/pause", "/scrobble/start", "/scrobble/stop",
            "/sync/history"
        ])
        let progress = tracker.bodies.compactMap { $0["progress"] as? Double }
        #expect(progress == [0, 40, 0, 30, 30, 85])
    }
}
