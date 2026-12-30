import Foundation
import Testing
@testable import VPStudio

@Suite("Detail Playback Selection Policy")
struct DetailPlaybackSelectionPolicyTests {
    @Test
    func bestCachedReturnsNilWhenNoResults() {
        #expect(DetailPlaybackSelectionPolicy.bestCachedResult(from: []) == nil)
    }

    @Test
    func bestCachedReturnsNilWhenNothingConfirmedCached() {
        // Highest-ranked source is present but its cache status is unknown, and
        // another is confirmed NOT cached — neither is eligible for one-tap play.
        var uncached = Fixtures.torrent(hash: "a", title: "Unknown 4K", quality: .uhd4k)
        uncached.cacheAvailability = .unknown
        var notCached = Fixtures.torrent(hash: "b", title: "Confirmed Uncached", quality: .uhd4k)
        notCached.cacheAvailability = .notCached

        #expect(DetailPlaybackSelectionPolicy.bestCachedResult(from: [uncached, notCached]) == nil)
    }

    @Test
    func bestCachedPrefersCachedEvenWhenLowerRankedThanUncached() {
        // A 4K uncached source outranks a 1080p cached one, but only the cached
        // source is eligible — never force-play the uncached higher-res result.
        var uncached4K = Fixtures.torrent(hash: "a", title: "4K Uncached", quality: .uhd4k)
        uncached4K.cacheAvailability = .unknown
        let cached1080 = Fixtures.torrent(hash: "b", title: "1080p Cached", quality: .hd1080p, cached: true)

        let best = DetailPlaybackSelectionPolicy.bestCachedResult(from: [uncached4K, cached1080])
        #expect(best?.infoHash == "b")
    }

    @Test
    func bestCachedPicksHighestRankedAmongCached() {
        // Among cached sources, the highest TorrentRanking score wins (4K > 1080p).
        let cached1080 = Fixtures.torrent(hash: "a", title: "1080p Cached", quality: .hd1080p, cached: true)
        let cached4K = Fixtures.torrent(hash: "b", title: "4K Cached", quality: .uhd4k, cached: true)
        let cached720 = Fixtures.torrent(hash: "c", title: "720p Cached", quality: .hd720p, cached: true)

        let best = DetailPlaybackSelectionPolicy.bestCachedResult(from: [cached1080, cached4K, cached720])
        #expect(best?.infoHash == "b")
    }

    @Test
    func bestCachedBreaksTiesBySeeders() {
        // Same quality/cached; the higher-seeded source wins the tiebreak.
        let lowSeed = Fixtures.torrent(hash: "a", title: "Low Seed", quality: .hd1080p, seeders: 5, cached: true)
        let highSeed = Fixtures.torrent(hash: "b", title: "High Seed", quality: .hd1080p, seeders: 400, cached: true)

        let best = DetailPlaybackSelectionPolicy.bestCachedResult(from: [lowSeed, highSeed])
        #expect(best?.infoHash == "b")
    }

    @Test
    func bestCachedIgnoresInputOrder() {
        // Selection is by rank, not list position, even if cached is presented last.
        var uncached = Fixtures.torrent(hash: "a", title: "Uncached", quality: .uhd4k)
        uncached.cacheAvailability = .unknown
        let cached = Fixtures.torrent(hash: "b", title: "Cached", quality: .hd720p, cached: true)

        #expect(DetailPlaybackSelectionPolicy.bestCachedResult(from: [uncached, cached])?.infoHash == "b")
        #expect(DetailPlaybackSelectionPolicy.bestCachedResult(from: [cached, uncached])?.infoHash == "b")
    }

    @Test func explicitQualityIsAPreferenceAmongReadySourcesNotACacheOverride() {
        let fourK = Fixtures.torrent(hash: "four-k", title: "4K", quality: .uhd4k, cached: true)
        let fullHD = Fixtures.torrent(hash: "full-hd", title: "1080p", quality: .hd1080p, cached: true)
        let waiting = Fixtures.torrent(hash: "waiting", title: "720p", quality: .hd720p)
        #expect(DetailPlaybackSelectionPolicy.bestCachedResult(from: [fourK, fullHD, waiting],
            preferredQuality: .hd1080p)?.infoHash == fullHD.infoHash)
        #expect(DetailPlaybackSelectionPolicy.bestCachedResult(from: [fourK, fullHD, waiting],
            preferredQuality: .hd720p)?.infoHash == fourK.infoHash)
    }

    @Test func directFallbackKeepsFormatPreferencesAndRejectsRawResolverLinks() {
        let preferred = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Preferred",
                                         quality: .hd1080p, codec: .h264, cached: true)
        var direct = preferred
        direct.infoHash = "direct-fixture"
        direct.cacheAvailability = .unknown
        direct.directStreamURL = "https://8.8.8.8/direct.mp4"
        func matches(_ row: TorrentResult) -> Bool {
            AutomaticPlaybackSourceBudget.canUseDirectFallback(row, whileWaitingFor: preferred)
        }

        #expect(matches(direct))
        for mismatched: (inout TorrentResult) -> Void in [
            { $0.quality = .hd720p }, { $0.quality = .unknown }, { $0.codec = .h265 },
            { $0.hdr = .dolbyVision }, { $0.audio = .atmos },
            { $0.directStreamURL = "https://torrentio.strem.fun/resolve/rd/missing-hash/movie.mp4" },
            { $0.directStreamURL = "http://127.0.0.1/movie.mp4" },
            { $0.directStreamURL = nil },
            { $0.resolutionAuthority = .yawfStream },
        ] {
            var row = direct
            mismatched(&row)
            #expect(!matches(row))
        }
    }

    @Test func broaderDirectFallbackStillRequiresKnownQualityAndAnActualDirectURL() {
        let preferred = Fixtures.torrent(hash: "preferred", title: "Preferred", quality: .uhd4k, cached: true)
        var alternate = Fixtures.torrent(hash: "different", title: "Different", quality: .hd1080p)
        alternate.directStreamURL = "https://8.8.8.8/ready.mp4"
        func admitted(_ row: TorrentResult) -> Bool {
            AutomaticPlaybackSourceBudget.canUseDirectFallback(row, whileWaitingFor: preferred, scope: .anyKnownFormat)
        }
        #expect(admitted(alternate))
        for excluded: (inout TorrentResult) -> Void in [
            { $0.quality = .unknown },
            { $0.directStreamURL = nil },
            { $0.directStreamURL = "https://torrentio.strem.fun/resolve/rd/missing-hash/movie.mp4" },
            { $0.directStreamURL = "http://127.0.0.1/movie.mp4" },
            { $0.resolutionAuthority = .yawfStream },
        ] {
            var row = alternate
            excluded(&row)
            #expect(!admitted(row))
        }
    }

    @MainActor @Test func instantPlayUsesDifferentReadyFormatBeforeThePreferredProviderTimesOut() async throws {
        let preferred = Fixtures.torrent(hash: "preferred", title: "Preferred", quality: .uhd4k, cached: true)
        var direct = Fixtures.torrent(hash: "ready", title: "Ready", quality: .hd1080p)
        direct.directStreamURL = "https://8.8.8.8/ready.mp4"
        let (held, release) = AsyncStream<Void>.makeStream()
        var result: String?
        var attempts: [String] = []
        var selectionStarted: ContinuousClock.Instant?
        var alternateStarted: ContinuousClock.Instant?
        let action = Task {
            let outcome = await DetailInstantPlayback.resolve(
                nextReady: { attempted in [preferred, direct].first { !attempted.contains(.init($0)) } },
                nextAlternate: { source, attempted, scope, _ in
                    guard !attempted.contains(.init(direct)),
                          AutomaticPlaybackSourceBudget.canUseDirectFallback(direct, whileWaitingFor: source, scope: scope)
                    else { return nil }
                    return direct
                },
                stillSelected: { true },
                resolveSource: { row, _ in
                    attempts.append(row.infoHash)
                    if row == preferred {
                        selectionStarted = .now
                        for await _ in held {}
                        return Fixtures.stream(fileName: "preferred.mp4")
                    }
                    alternateStarted = .now
                    return Fixtures.stream(fileName: "ready.mp4")
                })
            if case .instant(let stream, _) = outcome { result = stream.fileName }
        }
        defer { release.finish(); action.cancel() }
        let observationDeadline = ContinuousClock.now + .seconds(2.8)
        while result == nil, ContinuousClock.now < observationDeadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(result == "ready.mp4")
        #expect(attempts == [preferred.infoHash, direct.infoHash])
        if let selectionStarted, let alternateStarted {
            #expect(selectionStarted.duration(to: alternateStarted) >= .milliseconds(1_100))
        }
        release.finish()
        await action.value
    }

    @MainActor @Test func fastPreferredLinkCompletesWithoutLookingForADirectAlternate() async {
        let preferred = Fixtures.torrent(hash: "preferred", title: "Preferred", quality: .hd1080p, cached: true)
        let result = await DetailInstantPlayback.resolve(
            nextReady: { _ in preferred },
            nextAlternate: { _, _, _, _ in Issue.record("A quick preferred response began a direct lookup."); return nil },
            stillSelected: { true },
            resolveSource: { _, _ in Fixtures.stream(fileName: "preferred.mp4") })
        guard case .instant(let stream, _) = result else { Issue.record("The preferred link did not win."); return }
        #expect(stream.fileName == "preferred.mp4")
    }

    @MainActor @Test func rejectedDirectAlternateLeavesThePreferredLookupAlive() async {
        let preferred = Fixtures.torrent(hash: "preferred", title: "Preferred", quality: .hd1080p, cached: true)
        var direct = Fixtures.torrent(hash: "direct", title: "Direct", quality: .hd1080p)
        direct.directStreamURL = "https://8.8.8.8/direct.mp4"
        let (rejections, rejected) = AsyncStream<Void>.makeStream()
        var attempts: [String] = []
        let result = await DetailInstantPlayback.resolve(
            nextReady: { _ in preferred },
            nextAlternate: { _, _, _, _ in direct },
            stillSelected: { true },
            unavailablePlaybackMode: { $0.fileName == "unsupported.avi" ? .apple : nil },
            onUnsupportedReadyFile: { row, _, _ in
                #expect(row == direct)
                rejected.finish()
            },
            resolveSource: { row, ownsLink in
                attempts.append(row.infoHash)
                if row == direct { return Fixtures.stream(fileName: "unsupported.avi") }
                for await _ in rejections {}
                #expect(ownsLink())
                return Fixtures.stream(fileName: "preferred.mp4")
            })
        guard case .instant(let stream, _) = result else { Issue.record("The direct refusal stopped the preferred lookup."); return }
        #expect(stream.fileName == "preferred.mp4")
        #expect(attempts == [preferred.infoHash, direct.infoHash])
    }

    @MainActor @Test(arguments: [false, true])
    func anotherEquivalentDirectLinkCanWinAfterTheFirstDirectFailure(refusesResolvedFormat: Bool) async throws {
        let preferred = Fixtures.torrent(hash: "preferred", title: "Preferred", quality: .hd1080p, cached: true)
        func direct(_ id: String, quality: VideoQuality = .hd1080p) -> TorrentResult {
            var row = Fixtures.torrent(hash: id, title: id, quality: quality)
            row.directStreamURL = "https://8.8.8.8/\(id).mp4"
            return row
        }
        let dead = direct("expired-direct"), ready = direct("working-direct")
        let differentQuality = direct("different-quality", quality: .hd720p)
        let (held, release) = AsyncStream<Void>.makeStream()
        var attempts: [String] = []
        var refusals: [String] = []
        var accepted: String?
        let action = Task {
            let outcome = await DetailInstantPlayback.resolve(
                deadline: ContinuousClock.now + .seconds(5), perLinkBudget: .seconds(4),
                nextReady: { attempted in [preferred, dead, ready].first { !attempted.contains(.init($0)) } },
                nextAlternate: { original, attempted, scope, _ in
                    [differentQuality, dead, ready].first {
                        !attempted.contains(.init($0))
                            && AutomaticPlaybackSourceBudget.canUseDirectFallback($0, whileWaitingFor: original, scope: scope)
                    }
                },
                stillSelected: { true },
                unavailablePlaybackMode: { $0.fileName == "rejected.avi" ? .apple : nil },
                onUnsupportedReadyFile: { row, _, _ in refusals.append(row.infoHash) },
                resolveSource: { row, _ in
                    attempts.append(row.infoHash)
                    if row == preferred {
                        for await _ in held {}
                        return Fixtures.stream(fileName: "preferred-late.mp4")
                    }
                    if row == dead {
                        return refusesResolvedFormat ? Fixtures.stream(fileName: "rejected.avi") : nil
                    }
                    return Fixtures.stream(fileName: "\(row.infoHash).mp4")
                })
            if case .instant(let selected, _) = outcome { accepted = selected.fileName }
        }
        defer { release.finish(); action.cancel() }
        // Keep the preferred resolver held. A success after release or
        // after its own deadline would not be a latency improvement.
        let until = ContinuousClock.now + .seconds(2)
        while accepted == nil, ContinuousClock.now < until {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(accepted == "working-direct.mp4")
        #expect(attempts == [preferred.infoHash, dead.infoHash, ready.infoHash])
        #expect(refusals == (refusesResolvedFormat ? [dead.infoHash] : []))
        release.finish()
        await action.value
        #expect(accepted == "working-direct.mp4")
    }

    enum DirectHandoff: CaseIterable {
        case unavailablePreferred, unsupportedPreferred, rejectedDirect, selectionChanged
    }

    @MainActor @Test(arguments: DirectHandoff.allCases)
    func preferredFailureDoesNotDiscardAnInFlightDirectCopy(_ scenario: DirectHandoff) async throws {
        let preferred = Fixtures.torrent(hash: "preferred", title: "Preferred", quality: .hd1080p,
                                          codec: .h264, cached: true)
        var direct = Fixtures.torrent(hash: "direct", title: "Direct", quality: .hd1080p, codec: .h264)
        direct.directStreamURL = "https://8.8.8.8/direct.mp4"
        let backup = Fixtures.torrent(hash: "backup", title: "Another ready provider", cached: true)
        let (directStarted, started) = AsyncStream<Void>.makeStream()
        let (releaseDirect, release) = AsyncStream<Void>.makeStream()
        var ownsSelection = true
        var completed = false
        var candidatesRequested = 0
        var attempts: [String] = []
        var refused: [String] = []
        var directOwnedWhenReleased: Bool?
        let play = Task {
            let result = await DetailInstantPlayback.resolve(
                deadline: ContinuousClock.now + .seconds(5),
                nextReady: { attempted in
                    candidatesRequested += 1
                    return [preferred, backup, direct].first { !attempted.contains(.init($0)) }
                },
                nextAlternate: { _, _, _, _ in direct },
                stillSelected: { ownsSelection },
                unavailablePlaybackMode: ReadyPlaybackModePolicy(mode: .apple, allowsExternalPlayback: false).unavailableMode(for:),
                onUnsupportedReadyFile: { row, _, _ in refused.append(row.infoHash) },
                resolveSource: { row, ownsLink in
                    attempts.append(row.infoHash)
                    switch row.infoHash {
                    case preferred.infoHash:
                        for await _ in directStarted {}
                        return scenario == .unsupportedPreferred ? Fixtures.stream(fileName: "preferred.avi") : nil
                    case direct.infoHash:
                        started.finish()
                        for await _ in releaseDirect {}
                        directOwnedWhenReleased = ownsLink()
                        return scenario == .rejectedDirect
                            ? Fixtures.stream(fileName: "direct.avi")
                            : Fixtures.stream(url: "https://8.8.8.8/direct.mp4", fileName: "direct.mp4")
                    default:
                        return Fixtures.stream(fileName: "backup.mp4")
                    }
                })
            completed = true
            return result
        }
        defer {
            play.cancel()
            started.finish()
            release.finish()
        }
        // Wait at the handoff, with the fallback already past candidate
        // discovery but still waiting on its own readiness/filter check.
        for _ in 0..<140 where attempts.count < 2 && !completed {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(Array(attempts.prefix(2)) == [preferred.infoHash, direct.infoHash])
        try await Task.sleep(for: .milliseconds(160))
        #expect(!completed)
        #expect(candidatesRequested == 1)
        if scenario == .unsupportedPreferred { #expect(refused == [preferred.infoHash]) }
        if scenario == .selectionChanged { ownsSelection = false }
        release.finish()
        let result = await play.value
        if scenario == .selectionChanged {
            guard case .superseded = result else { Issue.record("An old selection opened playback."); return }
            #expect(directOwnedWhenReleased == false)
            #expect(attempts == [preferred.infoHash, direct.infoHash])
        } else {
            guard case .instant(let stream, _) = result else { Issue.record("The ready handoff didn't open playback."); return }
            #expect(directOwnedWhenReleased == true)
            if scenario == .rejectedDirect {
                #expect(stream.fileName == "backup.mp4")
                #expect(attempts == [preferred.infoHash, direct.infoHash, backup.infoHash])
                #expect(refused == [direct.infoHash])
            } else {
                #expect(stream.fileName == "direct.mp4")
                #expect(attempts == [preferred.infoHash, direct.infoHash])
            }
        }
    }

    @MainActor @Test func resolutionFallsThroughToAnotherReadyAuthorityWithoutRetryingTheSameHash() async {
        let hash = "1234567890abcdef1234567890abcdef12345678"
        let first = Fixtures.torrent(hash: hash, title: "Best result", quality: .hd1080p, seeders: 500, cached: true)
        let duplicate = Fixtures.torrent(hash: hash.uppercased(), title: "Duplicate", quality: .hd1080p, seeders: 400, cached: true)
        var hosted = duplicate
        hosted.resolutionAuthority = .yawfStream
        let waiting = Fixtures.torrent(hash: "waiting", title: "Not ready", quality: .hd1080p, seeders: 900)
        let ready = [first, duplicate, waiting, hosted]
        var attempts: [TorrentResult] = []
        let result = await DetailInstantPlayback.resolve(
            nextReady: { DetailPlaybackSelectionPolicy.bestCachedResult(from: ready, excluding: $0) },
            stillSelected: { true },
            resolveSource: { source, _ in
                attempts.append(source)
                return source.resolutionAuthority == .yawfStream
                    ? Fixtures.stream(url: "https://cdn.example.com/ready.mp4") : nil
            })
        guard case .instant(let stream, _) = result else { Issue.record("The ready fallback was skipped."); return }
        #expect(stream.streamURL.path == "/ready.mp4")
        #expect(attempts == [first, hosted])
    }

    @MainActor @Test func invalidReturnedURLDoesNotStopFallback() async {
        let sources = [Fixtures.torrent(hash: "first", title: "First", cached: true),
                       Fixtures.torrent(hash: "next", title: "Next", cached: true)]
        var attempts: [String] = []
        let result = await DetailInstantPlayback.resolve(
            nextReady: { tried in sources.first { !tried.contains(.init($0)) } },
            stillSelected: { true },
            resolveSource: { source, _ in
                attempts.append(source.infoHash)
                return Fixtures.stream(url: source.infoHash == "first" ? "ftp://example.com/bad.mp4" : "https://example.com/next.mp4")
            })
        guard case .instant(let stream, _) = result else { Issue.record("Invalid URL prevented fallback."); return }
        #expect(attempts == ["first", "next"])
        #expect(stream.streamURL.path == "/next.mp4")
    }

    @MainActor @Test func resolutionDoesNotDriftIntoDownloadsOrRetryIndefinitely() async {
        let ready = (1...4).map { Fixtures.torrent(hash: "ready-\($0)", title: "Ready \($0)", cached: true) }
        var notCached = Fixtures.torrent(hash: "unconfirmed", title: "Not ready")
        notCached.cacheAvailability = .notCached
        let sources = ready + [notCached]
        var attempts: [String] = []
        let result = await DetailInstantPlayback.resolve(
            nextReady: { tried in sources.first { !tried.contains(.init($0)) } },
            stillSelected: { true },
            resolveSource: { source, _ in attempts.append(source.infoHash); return nil })
        guard case .resolutionFailed = result else { Issue.record("Expected bounded resolution failure."); return }
        #expect(attempts == ["ready-1", "ready-2", "ready-3"])

        let empty = await DetailInstantPlayback.resolve(nextReady: { _ in notCached }, stillSelected: { true },
            resolveSource: { _, _ in Issue.record("No nonready source may be resolved automatically."); return nil })
        guard case .noInstantSource = empty else { Issue.record("No ready source was available."); return }
    }

    @MainActor @Test func lateSuccessAfterAnEpisodeChangeIsNeverAccepted() async {
        let first = Fixtures.torrent(hash: "first-episode", title: "First episode", cached: true)
        let next = Fixtures.torrent(hash: "next-fallback", title: "Next fallback", cached: true)
        var stillCurrent = true
        var attempts: [String] = []
        let result = await DetailInstantPlayback.resolve(
            nextReady: { $0.isEmpty ? first : next },
            stillSelected: { stillCurrent },
            resolveSource: { source, _ in
                attempts.append(source.infoHash)
                await Task.yield()
                stillCurrent = false
                return Fixtures.stream(url: "https://example.com/old-episode.mp4")
            })
        guard case .superseded = result else { Issue.record("A prior episode was accepted."); return }
        #expect(attempts == ["first-episode"])
    }

    @MainActor @Test func cancelOpeningRefusesALinkReturnedAfterTheViewerCancels() async throws {
        let ready = Fixtures.torrent(hash: "ready-episode", title: "Next episode", cached: true)
        let (heldLinks, entered) = AsyncStream<CheckedContinuation<Void, Never>>.makeStream()
        var resolverCalls = 0
        let attempt = Task {
            await DetailInstantPlayback.resolve(
                nextReady: { _ in ready },
                stillSelected: { true },
                resolveSource: { _, _ in
                    resolverCalls += 1
                    guard resolverCalls == 1 else { return nil }
                    await withCheckedContinuation { continuation in
                        entered.yield(continuation)
                        entered.finish()
                    }
                    return Fixtures.stream(url: "https://example.com/late-episode.mp4")
                })
        }
        var links = heldLinks.makeAsyncIterator()
        let link = try #require(await links.next())
        attempt.cancel()
        link.resume()
        guard case .superseded = await attempt.value else {
            Issue.record("Cancel accepted a late ready link."); return
        }
        #expect(resolverCalls == 1)
    }

    @MainActor @Test func nativePlaySkipsAnUnroutableReadyFileWithoutWaitingForTransfer() async {
        let first = Fixtures.torrent(hash: "high", title: "First", quality: .uhd4k, cached: true)
        let next = Fixtures.torrent(hash: "next", title: "Next", quality: .hd1080p, cached: true)
        let waiting = Fixtures.torrent(hash: "waiting", title: "Unconfirmed", quality: .uhd4k)
        let sources = [waiting, first, next]
        let native = ReadyPlaybackModePolicy(mode: .apple, allowsExternalPlayback: false)
        var attempts: [String] = []
        let result = await DetailInstantPlayback.resolve(
            nextReady: { tried in DetailPlaybackSelectionPolicy.bestCachedResult(from: sources, excluding: tried) },
            stillSelected: { true },
            unavailablePlaybackMode: native.unavailableMode(for:),
            resolveSource: { source, _ in
                attempts.append(source.infoHash)
                return Fixtures.stream(url: "https://cdn.example.com/opaque.mp4",
                    fileName: source.infoHash == first.infoHash ? "first.avi" : "next.mp4")
            })
        guard case .instant(let stream, _) = result else { Issue.record("Expected the next ready native source."); return }
        #expect(stream.fileName == "next.mp4")
        #expect(attempts == [first.infoHash, next.infoHash])
    }

    @MainActor @Test func noRoutableReadyFileKeepsTheSavedModeAndSkipsUnconfirmed() async {
        let first = Fixtures.torrent(hash: "ready", title: "Ready", cached: true)
        let waiting = Fixtures.torrent(hash: "waiting", title: "Unconfirmed")
        let native = ReadyPlaybackModePolicy(mode: .apple, allowsExternalPlayback: false)
        let result = await DetailInstantPlayback.resolve(
            nextReady: { tried in tried.isEmpty ? first : waiting },
            stillSelected: { true },
            unavailablePlaybackMode: native.unavailableMode(for:),
            resolveSource: { source, _ in
                #expect(source == first)
                return Fixtures.stream(fileName: "ready.avi")
            })
        guard case .noReadySourceForPlaybackMode(let mode) = result else {
            Issue.record("The automatic rejection needs its own saved-mode outcome.")
            return
        }
        #expect(mode == .apple)
    }

    @MainActor @Test func foregroundDeadlineGatesLateSearchResultsAndAllLinkAttempts() async {
        let first = Fixtures.torrent(hash: "first", title: "First", cached: true)
        let next = Fixtures.torrent(hash: "second", title: "Second", cached: true)
        var attempts: [String] = []
        let lateCandidate = await DetailInstantPlayback.resolve(
            deadline: ContinuousClock.now + .milliseconds(40),
            nextReady: { _ in
                try? await Task.sleep(for: .milliseconds(90))
                return first
            },
            stillSelected: { true },
            resolveSource: { row, _ in attempts.append(row.infoHash); return nil })
        guard case .noInstantSource = lateCandidate else {
            Issue.record("Search finished after the action expired."); return
        }
        #expect(attempts.isEmpty)

        let stalledLink = await DetailInstantPlayback.resolve(
            deadline: ContinuousClock.now + .milliseconds(180),
            perLinkBudget: .seconds(3),
            nextReady: { tried in tried.isEmpty ? first : next },
            stillSelected: { true },
            resolveSource: { row, ownsLink in
                attempts.append(row.infoHash)
                try? await Task.sleep(for: .seconds(4))
                #expect(!ownsLink())
                return Fixtures.stream(fileName: "expired.mp4")
            })
        guard case .readyLinkTimedOut = stalledLink else {
            Issue.record("An expired ready link should leave an actionable timeout."); return
        }
        #expect(attempts == ["first"])
    }

    @Test func bridgeAdmissionAndExplicitDirectAndExternalChoicesRemainDistinct() {
        let native = ReadyPlaybackModePolicy(mode: .apple, allowsExternalPlayback: false)
        let direct = ReadyPlaybackModePolicy(mode: .ksPlayerDirect, allowsExternalPlayback: false)
        let external = ReadyPlaybackModePolicy(mode: .apple, allowsExternalPlayback: true)
        let avi = Fixtures.stream(url: "https://cdn.example.com/extensionless", fileName: "movie.avi")
        let bridged = Fixtures.stream(url: "https://cdn.example.com/extensionless", codec: .h265,
                                      fileName: "movie.hevc.mkv")
        #expect(native.unavailableMode(for: avi) == .apple)
        #expect(native.unavailableMode(for: bridged) == nil)
        #expect(direct.unavailableMode(for: avi) == nil)
        #expect(external.unavailableMode(for: avi) == nil)
        #expect(external.unavailableMode(for: avi.withRequestHeaders(["Referer": "https://cdn.example.com/player"])) == .apple)
        #expect(external.unavailableMode(for: avi.markingTrustedConfiguredServerURL()) == .apple)
    }

    @MainActor @Test func aStalledEngineRecheckCannotKeepTheReadyLinkOpenOrPublishItsLateResult() async throws {
        let first = Fixtures.torrent(hash: "first", title: "First", cached: true)
        let next = Fixtures.torrent(hash: "next", title: "Next", cached: true)
        let (starts, started) = AsyncStream<Void>.makeStream()
        let (finishes, finished) = AsyncStream<Void>.makeStream()
        var pending: CheckedContinuation<Void, Never>?
        var checks = 0
        let play = Task {
            await DetailInstantPlayback.resolve(
                deadline: ContinuousClock.now + .seconds(3), perLinkBudget: .milliseconds(350),
                nextReady: { tried in [first, next].first { !tried.contains(.init($0)) } },
                stillSelected: { true },
                refreshPlaybackRoute: { ownsReply in
                    checks += 1
                    guard checks == 1 else { return }
                    await withCheckedContinuation { continuation in
                        pending = continuation
                        started.finish()
                    }
                    #expect(!ownsReply())
                    finished.finish()
                },
                unavailablePlaybackMode: { stream in
                    #expect(stream.fileName == "next.mp4")
                    return nil
                },
                resolveSource: { row, _ in Fixtures.stream(fileName: "\(row.infoHash).mp4") })
        }
        defer { pending?.resume(); play.cancel() }
        for await _ in starts {}
        try #require(pending != nil)
        let result = await play.value
        guard case .instant(let stream, _) = result else {
            Issue.record("The timely next ready copy should not wait on an old settings read.")
            return
        }
        #expect(checks == 2 && stream.fileName == "next.mp4")
        pending?.resume()
        pending = nil
        for await _ in finishes {}
    }

    @MainActor @Test func aFailedEngineRecheckReportsSettingsFailureRatherThanTryingUnconfirmedPlayback() async {
        let row = Fixtures.torrent(hash: "ready", title: "Ready", cached: true)
        var resolutions = 0
        let result = await DetailInstantPlayback.resolve(
            nextReady: { _ in row }, stillSelected: { true },
            refreshPlaybackRoute: { _ in throw URLError(.cannotLoadFromNetwork) },
            unavailablePlaybackMode: { _ in Issue.record("No preference was confirmed."); return nil },
            resolveSource: { _, _ in
                resolutions += 1
                return Fixtures.stream(fileName: "ready.mp4")
            })
        guard case .playbackSettingsUnavailable = result else {
            Issue.record("A settings read failure is not a failed file or a missing source.")
            return
        }
        #expect(resolutions == 1)
    }

    @Test func earlyModeCheckOnlyRefusesARealLocalDirectFileWithNoExternalRoute() {
        let native = ReadyPlaybackModePolicy(mode: .apple, allowsExternalPlayback: false)
        let external = ReadyPlaybackModePolicy(mode: .apple, allowsExternalPlayback: true)
        var row = TorrentResult.fromSearch(infoHash: "direct", title: "File 1080p",
            sizeBytes: 0, seeders: 0, leechers: 0, indexerName: "Fixture",
            directStreamURL: "https://cdn.example.com/file.avi")
        #expect(native.unavailableMode(forKnownDirect: row, filters: .default) == .apple)
        #expect(external.unavailableMode(forKnownDirect: row, filters: .default) == nil)
        row.directStreamRequestHeaders = ["Referer": "https://cdn.example.com/"]
        #expect(external.unavailableMode(forKnownDirect: row, filters: .default) == .apple)
        row.resolutionAuthority = .yawfStream
        #expect(native.unavailableMode(forKnownDirect: row, filters: .default) == nil)
        row.resolutionAuthority = .localDebrid
        row.infoHash = String(repeating: "a", count: 40)
        row.directStreamURL = "https://torrentio.strem.fun/resolve/rd/\(row.infoHash)/file.avi"
        #expect(row.requiresDebridResolution)
        #expect(native.unavailableMode(forKnownDirect: row, filters: .default) == nil)
    }
}
