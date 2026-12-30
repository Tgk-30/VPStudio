import Foundation
import os
import Testing
@testable import VPStudio

@Suite("PlaybackStreamURLResolver")
struct PlaybackStreamURLResolverTests {
    @Test func redirectPolicyRejectsPrivateDestinations() throws {
        let publicRequest = URLRequest(url: try #require(URL(string: "https://93.184.216.34/movie.mp4")))
        let privateRequest = URLRequest(url: try #require(URL(string: "http://127.0.0.1:8080/movie.mp4")))
        let unresolvedRequest = URLRequest(url: try #require(URL(string: "https://unresolved-playback.invalid/movie.mp4")))

        #expect(PlayerStreamURLPolicy.allowsRedirect(to: publicRequest))
        #expect(PlayerStreamURLPolicy.allowsRedirect(to: privateRequest) == false)
        #expect(PlayerStreamURLPolicy.allowsRedirect(to: unresolvedRequest) == false)
    }

    @Test @MainActor func readyHostChecksDoNotOccupyThePlayerExecutor() async throws {
        let observations = OSAllocatedUnfairLock(initialState: [Bool]())
        let stream = Fixtures.stream(url: "https://store-078.wnam.tb-cdn.io/dld/fixture.mp4",
            fileName: "fixture.mp4", debridService: DebridServiceType.torBox.rawValue)
        let configuration = makeHarnessConfiguration { _ in
            Issue.record("A validated direct CDN link must not send a preflight")
            throw URLError(.unsupportedURL)
        }
        let resolved = try await PlaybackStreamURLResolver.resolve(stream, configuration: configuration) { host in
            observations.withLock { $0.append(Thread.isMainThread) }
            return Self.cdnFixtureAddresses(host)
        }
        #expect(resolved.streamURL == stream.streamURL)
        #expect(observations.withLock { $0 } == [false], "The synchronous host check must leave the UI thread")
    }

    @Test @MainActor func cancellingWhileCheckingTheHostCannotReturnAReadyLink() async {
        let (events, entered) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let releaseLookup = DispatchSemaphore(value: 0)
        let stream = Fixtures.stream(url: "https://store-078.wnam.tb-cdn.io/dld/fixture.mp4",
            fileName: "fixture.mp4", debridService: DebridServiceType.torBox.rawValue)
        let work = Task {
            defer { entered.finish() }
            let configuration = makeHarnessConfiguration { _ in
                Issue.record("A cancelled direct CDN link must not send a request")
                throw URLError(.unsupportedURL)
            }
            return try await PlaybackStreamURLResolver.resolve(stream, configuration: configuration) { host in
                entered.yield(true)
                if releaseLookup.wait(timeout: .now() + .seconds(3)) == .timedOut {
                    Issue.record("The player actor could not cancel while the lookup was held")
                }
                return Self.cdnFixtureAddresses(host)
            }
        }
        var event = events.makeAsyncIterator()
        #expect(await event.next() == true)
        work.cancel()
        releaseLookup.signal()
        await #expect(throws: CancellationError.self) { try await work.value }
    }

    @Test(arguments: [nil, [], ["93.184.216.34", "::1"], ["not-an-address.example"]] as [[String]?])
    func anUnverifiedAddressListCannotBypassTheReadyLinkCheck(addresses: [String]?) async {
        let stream = Fixtures.stream(url: "https://store-078.wnam.tb-cdn.io/dld/fixture.mp4",
            fileName: "fixture.mp4", debridService: DebridServiceType.torBox.rawValue)
        let configuration = makeHarnessConfiguration { _ in
            Issue.record("A rejected direct CDN link must not send a request")
            throw URLError(.unsupportedURL)
        }
        await #expect(throws: PlayerEngineError.self) {
            try await PlaybackStreamURLResolver.resolve(stream, configuration: configuration) { _ in addresses }
        }
    }

    @Test func addressChecksStillApplyToTheFinalNamedTransferDestination() async throws {
        let stream = Fixtures.stream(url: "https://93.184.216.34/movie.mp4", fileName: "movie.mp4")
        let redirected = try #require(URL(string: "https://transfer-fixture.invalid/movie.mp4"))
        let configuration = makeHarnessConfiguration { _ in
            let response = try httpResponse(url: redirected, statusCode: 206)
            return (response, Data("x".utf8))
        }
        await #expect(throws: PlaybackStreamURLResolverError.blockedFinalURL(redirected)) {
            try await PlaybackStreamURLResolver.resolve(stream, configuration: configuration) { host in
                host == "93.184.216.34" ? [host] : ["93.184.216.34", "127.0.0.1"]
            }
        }
    }

    @Test func resolveSendsTinyRangeProbeAndPreservesAllowedHeaders() async throws {
        var stream = Fixtures.stream(
            url: "https://93.184.216.34/movie.mp4",
            fileName: "movie.mp4"
        ).withRequestHeaders([
            "Accept": "video/*",
            "Accept-Language": "en-US",
            "User-Agent": "Stremio",
            "Referer": "https://app.strem.io/",
        ])
        stream.requestHeaders = stream.requestHeaders?.merging([
            "Authorization": "Bearer secret",
            "Cookie": "session=secret",
            "Host": "evil.example",
            "Origin": "http://127.0.0.1/private",
            "Range": "bytes=0-999999",
            "X-Api-Key": "secret",
        ], uniquingKeysWith: { _, new in new })

        let configuration = makeHarnessConfiguration { request in
            #expect(request.value(forHTTPHeaderField: "Range") == "bytes=0-511")
            #expect(request.value(forHTTPHeaderField: "Accept") == "video/*")
            #expect(request.value(forHTTPHeaderField: "Accept-Language") == "en-US")
            #expect(request.value(forHTTPHeaderField: "User-Agent") == "Stremio")
            #expect(request.value(forHTTPHeaderField: "Referer") == "https://app.strem.io/")
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
            #expect(request.value(forHTTPHeaderField: "Host") == nil)
            #expect(request.value(forHTTPHeaderField: "Origin") == nil)
            #expect(request.value(forHTTPHeaderField: "X-Api-Key") == nil)
            let response = try httpResponse(url: try #require(request.url), statusCode: 206)
            return (response, Data("x".utf8))
        }

        let resolved = try await PlaybackStreamURLResolver.resolve(stream, configuration: configuration)

        #expect(resolved.streamURL == stream.streamURL)
        #expect(resolved.requestHeaders == stream.requestHeaders)
    }

    @Test func resolveRejectsPrivateFinalResponseURL() async throws {
        let stream = Fixtures.stream(
            url: "https://93.184.216.34/movie.mp4",
            fileName: "movie.mp4"
        )
        let blockedURL = try #require(URL(string: "http://127.0.0.1:8080/movie.mp4"))
        let configuration = makeHarnessConfiguration { _ in
            let response = try httpResponse(url: blockedURL, statusCode: 200)
            return (response, Data())
        }

        await #expect(throws: PlaybackStreamURLResolverError.blockedFinalURL(blockedURL)) {
            try await PlaybackStreamURLResolver.resolve(stream, configuration: configuration)
        }
    }

    @Test func blockedURLDescriptionsRedactSensitiveValues() throws {
        let blockedURL = try #require(URL(string: "http://user:pass@127.0.0.1:8080/movie.mp4?access_token=secret-token&quality=1080p"))
        let redirectDescription = PlaybackStreamURLResolverError.blockedRedirect(blockedURL).errorDescription ?? ""
        let finalDescription = PlaybackStreamURLResolverError.blockedFinalURL(blockedURL).errorDescription ?? ""

        for description in [redirectDescription, finalDescription] {
            #expect(description.contains("127.0.0.1"))
            #expect(description.contains("quality=1080p"))
            #expect(description.contains("access_token=REDACTED"))
            #expect(description.contains("user:pass") == false)
            #expect(description.contains("secret-token") == false)
        }
    }

    @Test func resolveFallsBackToOriginalPublicStreamWhenProbeStatusFails() async throws {
        let stream = Fixtures.stream(
            url: "https://93.184.216.34/movie.mp4",
            fileName: "movie.mp4"
        )
        let configuration = makeHarnessConfiguration { request in
            let response = try httpResponse(url: try #require(request.url), statusCode: 403)
            return (response, Data())
        }

        let resolved = try await PlaybackStreamURLResolver.resolve(stream, configuration: configuration)

        #expect(resolved.streamURL == stream.streamURL)
        #expect(resolved.requestHeaders == stream.requestHeaders)
    }

    @Test func resolveRejectsNoContentInsteadOfLaunchingAnEmptyEndpoint() async throws {
        let stream = Fixtures.stream(
            url: "https://93.184.216.34/movie.mp4",
            fileName: "movie.mp4"
        )
        let configuration = makeHarnessConfiguration { request in
            let response = try httpResponse(url: try #require(request.url), statusCode: 204)
            return (response, Data())
        }

        await #expect(throws: PlaybackStreamURLResolverError.badHTTPStatus(204)) {
            try await PlaybackStreamURLResolver.resolve(stream, configuration: configuration)
        }
    }

    @Test func resolveRejectsHTMLAndJSONResponses() async throws {
        let stream = Fixtures.stream(
            url: "https://93.184.216.34/movie.mp4",
            fileName: "movie.mp4"
        )
        let htmlConfiguration = makeHarnessConfiguration { request in
            let response = try httpResponse(
                url: try #require(request.url),
                statusCode: 200,
                headerFields: ["Content-Type": "text/html; charset=utf-8"]
            )
            return (response, Data("<!doctype html><title>Denied</title>".utf8))
        }
        await #expect(throws: PlaybackStreamURLResolverError.nonMediaContentType("text/html")) {
            try await PlaybackStreamURLResolver.resolve(stream, configuration: htmlConfiguration)
        }

        let jsonConfiguration = makeHarnessConfiguration { request in
            let response = try httpResponse(url: try #require(request.url), statusCode: 200)
            return (response, Data("{\"error\":\"expired\"}".utf8))
        }
        await #expect(throws: PlaybackStreamURLResolverError.nonMediaPayload) {
            try await PlaybackStreamURLResolver.resolve(stream, configuration: jsonConfiguration)
        }
    }

    @Test func resolveAcceptsOnlySignedMediaPrefixesForAmbiguousTextPlainResponses() async throws {
        let stream = Fixtures.stream(
            url: "https://93.184.216.34/master.m3u8",
            fileName: "master.m3u8"
        )
        let playlistConfiguration = makeHarnessConfiguration { request in
            #expect(request.value(forHTTPHeaderField: "Range") == "bytes=0-511")
            let response = try httpResponse(
                url: try #require(request.url),
                statusCode: 206,
                headerFields: ["Content-Type": "text/plain; charset=utf-8"]
            )
            return (response, Data("#EXTM3U\n#EXT-X-VERSION:7\n".utf8))
        }
        let resolved = try await PlaybackStreamURLResolver.resolve(
            stream,
            configuration: playlistConfiguration
        )
        #expect(resolved.streamURL == stream.streamURL)

        let arbitraryTextConfiguration = makeHarnessConfiguration { request in
            let response = try httpResponse(
                url: try #require(request.url),
                statusCode: 206,
                headerFields: ["Content-Type": "text/plain"]
            )
            return (response, Data("temporary upstream error".utf8))
        }
        await #expect(throws: PlaybackStreamURLResolverError.nonMediaPayload) {
            try await PlaybackStreamURLResolver.resolve(
                stream,
                configuration: arbitraryTextConfiguration
            )
        }
    }

    @Test func resolutionSessionProbesOnceAndPreservesEachStreamsMediaHints() async throws {
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func increment() { lock.withLock { value += 1 } }
            func snapshot() -> Int { lock.withLock { value } }
        }

        let counter = Counter()
        let configuration = makeHarnessConfiguration { request in
            counter.increment()
            let response = try httpResponse(
                url: try #require(request.url),
                statusCode: 206,
                headerFields: ["Content-Type": "video/mp4"]
            )
            return (response, Data([0x00]))
        }
        let session = PlaybackStreamResolutionSession(timeToLive: 30)
        let first = Fixtures.stream(
            url: "https://93.184.216.34/playback-token",
            codec: .h264,
            fileName: "First.Hint.mp4"
        )
        var second = first
        second.fileName = "Second.Hint.webm"
        second.codec = .av1

        let firstResolved = try await PlaybackStreamURLResolver.resolve(
            first,
            configuration: configuration,
            resolutionSession: session
        )
        let secondResolved = try await PlaybackStreamURLResolver.resolve(
            second,
            configuration: configuration,
            resolutionSession: session
        )

        #expect(counter.snapshot() == 1)
        #expect(firstResolved.fileName == "First.Hint.mp4")
        #expect(firstResolved.codec == .h264)
        #expect(secondResolved.fileName == "Second.Hint.webm")
        #expect(secondResolved.codec == .av1)
    }

    @Test func resolutionSessionEvictsOldEntriesAtItsCapacityLimit() async throws {
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func increment() { lock.withLock { value += 1 } }
            func snapshot() -> Int { lock.withLock { value } }
        }

        let counter = Counter()
        let configuration = makeHarnessConfiguration { request in
            counter.increment()
            let response = try httpResponse(
                url: try #require(request.url),
                statusCode: 206,
                headerFields: ["Content-Type": "video/mp4"]
            )
            return (response, Data([0x00]))
        }
        let session = PlaybackStreamResolutionSession(timeToLive: 30, maximumEntries: 1)
        let first = Fixtures.stream(url: "https://93.184.216.34/first.mp4", fileName: "first.mp4")
        let second = Fixtures.stream(url: "https://93.184.216.34/second.mp4", fileName: "second.mp4")

        _ = try await PlaybackStreamURLResolver.resolve(
            first,
            configuration: configuration,
            resolutionSession: session
        )
        _ = try await PlaybackStreamURLResolver.resolve(
            second,
            configuration: configuration,
            resolutionSession: session
        )
        _ = try await PlaybackStreamURLResolver.resolve(
            first,
            configuration: configuration,
            resolutionSession: session
        )

        #expect(counter.snapshot() == 3)
    }

    @Test func resolvePropagatesCancellationAndCancelsTheProbeTask() async throws {
        HangingPlaybackURLProtocol.reset()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HangingPlaybackURLProtocol.self]
        let stream = Fixtures.stream(
            url: "https://93.184.216.34/movie.mp4",
            fileName: "movie.mp4"
        )

        let task = Task {
            try await PlaybackStreamURLResolver.resolve(stream, configuration: configuration)
        }
        for _ in 0..<100 where HangingPlaybackURLProtocol.startCount == 0 {
            try await Task.sleep(for: .milliseconds(2))
        }
        task.cancel()

        await #expect(throws: CancellationError.self) {
            try await task.value
        }
        for _ in 0..<100 where HangingPlaybackURLProtocol.stopCount == 0 {
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(HangingPlaybackURLProtocol.stopCount > 0)
    }

    @Test func payloadPolicyAllowsBinaryMediaButRejectsTextErrorShapes() {
        #expect(PlaybackProbeResponsePolicy.isNonMediaPayload(Data([0x1A, 0x45, 0xDF, 0xA3])) == false)
        #expect(PlaybackProbeResponsePolicy.isNonMediaPayload(Data("  <html>".utf8)))
        #expect(PlaybackProbeResponsePolicy.isNonMediaPayload(Data(" [1,2,3]".utf8)))
        #expect(PlaybackProbeResponsePolicy.isNonMediaPayload(Data("Access denied".utf8)))
        #expect(PlaybackProbeResponsePolicy.isNonMediaPayload(Data([0xEF, 0xBB, 0xBF]) + Data(" <html>".utf8)))
        #expect(PlaybackProbeResponsePolicy.hasSufficientMediaEvidence(
            Data("A".utf8),
            statusCode: 200,
            hasExplicitMediaType: false
        ) == false)
        #expect(PlaybackProbeResponsePolicy.hasSufficientMediaEvidence(
            Data("Access denied".utf8),
            statusCode: 206,
            hasExplicitMediaType: false
        ) == false)
        #expect(PlaybackProbeResponsePolicy.hasSufficientMediaEvidence(
            Data(" \n\t".utf8),
            statusCode: 206,
            hasExplicitMediaType: true,
            isComplete: true
        ) == false)
        #expect(PlaybackProbeResponsePolicy.hasSufficientMediaEvidence(
            Data("#EXTM3U\n".utf8),
            statusCode: 200,
            hasExplicitMediaType: false
        ))
        #expect(PlaybackProbeResponsePolicy.hasSufficientMediaEvidence(
            Data("x".utf8),
            statusCode: 200,
            hasExplicitMediaType: true
        ) == false)
        #expect(PlaybackProbeResponsePolicy.hasSufficientMediaEvidence(
            Data("x".utf8),
            statusCode: 200,
            hasExplicitMediaType: true,
            isComplete: true
        ))
        #expect(PlaybackProbeResponsePolicy.rejectedContentType("video/mp4") == nil)
        #expect(PlaybackProbeResponsePolicy.rejectedContentType("text/plain; charset=utf-8") == nil)
        #expect(PlaybackProbeResponsePolicy.requiresRecognizedMediaPrefix("text/plain; charset=utf-8"))
        #expect(PlaybackProbeResponsePolicy.rejectedContentType("application/json; charset=utf-8") == "application/json")
    }

    @Test func resolveSkipsNetworkProbeForTorBoxStreams() async throws {
        let stream = Fixtures.stream(
            url: "https://store-078.wnam.tb-cdn.io/dld/movie-token?token=secret",
            fileName: "movie.mp4",
            debridService: DebridServiceType.torBox.rawValue
        ).withRequestHeaders([
            "Accept": "video/*,*/*;q=0.8",
            "User-Agent": "VPStudio/1.0",
        ])
        let configuration = makeHarnessConfiguration { request in
            Issue.record("TorBox playback resolution must not open a Range preflight for \(request.url?.host ?? "unknown host").")
            let response = try httpResponse(url: try #require(request.url), statusCode: 206)
            return (response, Data("x".utf8))
        }

        let resolved = try await PlaybackStreamURLResolver.resolve(stream, configuration: configuration,
            lookup: Self.cdnFixtureAddresses)

        #expect(resolved.streamURL == stream.streamURL)
        #expect(resolved.requestHeaders == stream.requestHeaders)
    }

    @Test func resolveSkipsNetworkProbeForKnownTorBoxHostsEvenWhenLabelIsLegacy() async throws {
        let stream = Fixtures.stream(
            url: "https://store-078.wnam.tb-cdn.io/dld/movie-token?token=secret",
            fileName: "movie.mp4",
            debridService: " Tor Box "
        )
        let configuration = makeHarnessConfiguration { request in
            Issue.record("Known TorBox playback hosts must not open a Range preflight for \(request.url?.host ?? "unknown host").")
            let response = try httpResponse(url: try #require(request.url), statusCode: 206)
            return (response, Data("x".utf8))
        }

        let resolved = try await PlaybackStreamURLResolver.resolve(stream, configuration: configuration,
            lookup: Self.cdnFixtureAddresses)

        #expect(resolved.streamURL == stream.streamURL)
    }

    @Test func knownTorBoxHostWithUnrecognizedLabelUsesNetworkProbe() async throws {
        final class ProbeCounter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0

            func increment() {
                lock.lock()
                value += 1
                lock.unlock()
            }

            func snapshot() -> Int {
                lock.lock()
                defer { lock.unlock() }
                return value
            }
        }

        let probeCounter = ProbeCounter()
        let stream = Fixtures.stream(
            url: "https://store-078.wnam.tb-cdn.io/dld/movie-token?token=secret",
            fileName: "movie.mp4",
            debridService: "Stremio Torrentio"
        )
        let configuration = makeHarnessConfiguration { request in
            probeCounter.increment()
            #expect(request.value(forHTTPHeaderField: "Range") == "bytes=0-511")
            let response = try httpResponse(url: try #require(request.url), statusCode: 206)
            return (response, Data("x".utf8))
        }

        let resolved = try await PlaybackStreamURLResolver.resolve(stream, configuration: configuration,
            lookup: Self.cdnFixtureAddresses)

        #expect(resolved.streamURL == stream.streamURL)
        #expect(probeCounter.snapshot() == 1)
    }

    @Test func torBoxOddPathUsesNetworkProbeAndKeepsRedirectSafety() async throws {
        final class ProbeCounter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0

            func increment() {
                lock.lock()
                value += 1
                lock.unlock()
            }

            func snapshot() -> Int {
                lock.lock()
                defer { lock.unlock() }
                return value
            }
        }

        let probeCounter = ProbeCounter()
        let stream = Fixtures.stream(
            url: "https://store-078.wnam.tb-cdn.io/redirect/movie-token?token=secret",
            fileName: "movie.mp4",
            debridService: DebridServiceType.torBox.rawValue
        )
        let configuration = makeHarnessConfiguration { request in
            probeCounter.increment()
            #expect(request.value(forHTTPHeaderField: "Range") == "bytes=0-511")
            let response = try httpResponse(url: try #require(request.url), statusCode: 206)
            return (response, Data("x".utf8))
        }

        let resolved = try await PlaybackStreamURLResolver.resolve(stream, configuration: configuration,
            lookup: Self.cdnFixtureAddresses)

        #expect(resolved.streamURL == stream.streamURL)
        #expect(probeCounter.snapshot() == 1)
    }

    @Test func torBoxLabelOnNonProviderHostDoesNotBypassNetworkProbe() async throws {
        final class ProbeCounter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0

            func increment() {
                lock.lock()
                value += 1
                lock.unlock()
            }

            func snapshot() -> Int {
                lock.lock()
                defer { lock.unlock() }
                return value
            }
        }

        let probeCounter = ProbeCounter()
        let stream = Fixtures.stream(
            url: "https://93.184.216.34/movie-token?token=secret",
            fileName: "movie.mp4",
            debridService: DebridServiceType.torBox.rawValue
        )
        let configuration = makeHarnessConfiguration { request in
            probeCounter.increment()
            #expect(request.value(forHTTPHeaderField: "Range") == "bytes=0-511")
            let response = try httpResponse(url: try #require(request.url), statusCode: 206)
            return (response, Data("x".utf8))
        }

        let resolved = try await PlaybackStreamURLResolver.resolve(stream, configuration: configuration)

        #expect(resolved.streamURL == stream.streamURL)
        #expect(probeCounter.snapshot() == 1)
    }

    @Test func legacyTorBoxLabelOnNonProviderHostDoesNotBypassNetworkProbe() async throws {
        final class ProbeCounter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0

            func increment() {
                lock.lock()
                value += 1
                lock.unlock()
            }

            func snapshot() -> Int {
                lock.lock()
                defer { lock.unlock() }
                return value
            }
        }

        let probeCounter = ProbeCounter()
        let stream = Fixtures.stream(
            url: "https://93.184.216.34/movie-token?token=secret",
            fileName: "movie.mp4",
            debridService: "TOR_BOX"
        )
        let configuration = makeHarnessConfiguration { request in
            probeCounter.increment()
            #expect(request.value(forHTTPHeaderField: "Range") == "bytes=0-511")
            let response = try httpResponse(url: try #require(request.url), statusCode: 206)
            return (response, Data("x".utf8))
        }

        let resolved = try await PlaybackStreamURLResolver.resolve(stream, configuration: configuration)

        #expect(resolved.streamURL == stream.streamURL)
        #expect(probeCounter.snapshot() == 1)
    }

    @Test func resolveSkipsNetworkProbeForTorBoxMintedProvenanceOnNovelHost() async throws {
        // FIX (finding 9): a URL minted by TorBoxService carries trusted provenance,
        // so the preflight bypass no longer depends on a CDN host allowlist. The
        // SAME public host that `torBoxLabelOnNonProviderHostDoesNotBypassNetworkProbe`
        // probes (no provenance) must now skip the extra Range preflight once it
        // carries mint provenance — while the synchronous SSRF host check in
        // resolveUncached still runs (this host passes it), so validation for
        // arbitrary URLs is not weakened.
        let stream = Fixtures.stream(
            url: "https://93.184.216.34/dld/movie-token?token=secret",
            fileName: "movie.mp4",
            debridService: DebridServiceType.torBox.rawValue
        ).markingTrustedDebridDirectURL()
        let configuration = makeHarnessConfiguration { request in
            Issue.record("A TorBox-minted stream must not open a Range preflight for \(request.url?.host ?? "unknown host").")
            let response = try httpResponse(url: try #require(request.url), statusCode: 206)
            return (response, Data("x".utf8))
        }

        let resolved = try await PlaybackStreamURLResolver.resolve(stream, configuration: configuration)

        #expect(resolved.streamURL == stream.streamURL)
    }

    @Test func torBoxProvenanceBypassRequiresTorBoxServiceLabel() {
        // Provenance alone must not bypass for a non-TorBox label: the bypass is
        // gated on the TorBox service identifier, so arbitrary URLs never benefit.
        let nonTorBox = Fixtures.stream(
            url: "https://store-999.eeur.new-tb-host.example/dld/movie-token?token=secret",
            fileName: "movie.mp4",
            debridService: "Stremio Torrentio"
        ).markingTrustedDebridDirectURL()
        #expect(TorBoxPlaybackPolicy.canBypassNetworkPreflight(nonTorBox) == false)

        let torBox = Fixtures.stream(
            url: "https://store-999.eeur.new-tb-host.example/dld/movie-token?token=secret",
            fileName: "movie.mp4",
            debridService: DebridServiceType.torBox.rawValue
        ).markingTrustedDebridDirectURL()
        #expect(TorBoxPlaybackPolicy.canBypassNetworkPreflight(torBox))

        // Same TorBox-labeled novel host WITHOUT provenance still refuses the
        // bypass (falls back to the host-shape allowlist, which this host fails).
        let torBoxNoProvenance = Fixtures.stream(
            url: "https://store-999.eeur.new-tb-host.example/dld/movie-token?token=secret",
            fileName: "movie.mp4",
            debridService: DebridServiceType.torBox.rawValue
        )
        #expect(TorBoxPlaybackPolicy.canBypassNetworkPreflight(torBoxNoProvenance) == false)
    }

    @Test func torBoxPlaybackURLClassifierOnlyAllowsKnownProviderHosts() throws {
        let allowed = [
            "https://store-078.wnam.tb-cdn.io/dld/movie-token?token=secret",
            "https://cdn.torbox.app/dl/movie.mkv",
            "https://torbox.cloud/token/file.mkv",
            "https://edge.torbox.cloud/token/file.mkv",
        ]
        for rawURL in allowed {
            #expect(PlaybackStreamURLResolver.isTorBoxPlaybackURL(try #require(URL(string: rawURL))))
        }

        let blocked = [
            "http://store-078.wnam.tb-cdn.io/dld/movie-token",
            "https://tb-cdn.io.evil.example/dld/movie-token",
            "https://cdn.torbox.app.evil.example/dl/movie.mkv",
            "https://93.184.216.34/movie-token?token=secret",
        ]
        for rawURL in blocked {
            #expect(PlaybackStreamURLResolver.isTorBoxPlaybackURL(try #require(URL(string: rawURL))) == false)
        }
    }

    private static func cdnFixtureAddresses(_ host: String) -> [String]? {
        host == "store-078.wnam.tb-cdn.io" ? ["93.184.216.34"] : nil
    }

    private func makeHarnessConfiguration(
        handler: @escaping (URLRequest) throws -> (HTTPURLResponse, Data)
    ) -> URLSessionConfiguration {
        let handlerID = URLProtocolHarness.register(handler)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [URLProtocolHarness.self]
        configuration.httpAdditionalHeaders = [URLProtocolHarness.handlerHeader: handlerID]
        return configuration
    }

    private func httpResponse(
        url: URL,
        statusCode: Int,
        headerFields: [String: String]? = nil
    ) throws -> HTTPURLResponse {
        try #require(HTTPURLResponse(
            url: url,
            statusCode: statusCode,
            httpVersion: nil,
            headerFields: headerFields
        ))
    }
}

private final class HangingPlaybackURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var starts = 0
    nonisolated(unsafe) private static var stops = 0

    static var startCount: Int { lock.withLock { starts } }
    static var stopCount: Int { lock.withLock { stops } }

    static func reset() {
        lock.withLock {
            starts = 0
            stops = 0
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.withLock { Self.starts += 1 }
    }

    override func stopLoading() {
        Self.lock.withLock { Self.stops += 1 }
    }
}
