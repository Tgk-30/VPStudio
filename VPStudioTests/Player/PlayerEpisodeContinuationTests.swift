import Foundation
import Testing
@testable import VPStudio

private actor EpisodeContinuationRecorder {
    var searches = 0
    var resolutions: [String] = []
    var cacheBatches: [[String]] = []
    var cancellations: Set<String> = []
    func search() { searches += 1 }
    func resolved(_ hash: String) { resolutions.append(hash) }
    func checked(_ hashes: [String]) { cacheBatches.append(hashes) }
    func cancelled(_ job: String) { cancellations.insert(job) }
}

private actor EpisodeContinuationGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var released = false
    var hasReleased: Bool { released }
    var entered = false
    func wait() async {
        entered = true
        if !released { await withCheckedContinuation { continuation = $0 } }
    }
    func release() { released = true; continuation?.resume(); continuation = nil }
}

@Suite("Episode continuation catalog")
struct PlayerEpisodeCatalogTests {
    private func episode(_ season: Int, _ number: Int) -> Episode {
        Episode(id: "show-s\(season)e\(number)", mediaId: "show", seasonNumber: season, episodeNumber: number)
    }

    @Test func repeatedAndColdCrossSeasonSuccessorsUseActualCatalog() async throws {
        let catalog = PlayerEpisodeCatalog(episodes: { season in
            [episode(season, 2), episode(season, 1)]
        }, seasons: {
            [Season(id: 2, seasonNumber: 2, name: "S2", episodeCount: 2),
             Season(id: 1, seasonNumber: 1, name: "S1", episodeCount: 2)]
        })
        let second = try #require(try await catalog.successor(season: 1, episode: 1))
        #expect(second.episodeId == "show-s1e2")
        let boundary = try #require(try await catalog.successor(season: second.seasonNumber, episode: second.episodeNumber))
        #expect(boundary.episodeId == "show-s2e1")
        #expect(try await catalog.successor(season: 2, episode: 1)?.episodeNumber == 2)
        #expect(try await catalog.successor(season: 2, episode: 2) == nil)
    }

    @Test func missingCurrentWrongSeasonAndSpecialsNeverInventSuccessors() async throws {
        let catalog = PlayerEpisodeCatalog(episodes: { _ in [episode(9, 1), episode(1, 0), episode(1, 2)] },
            seasons: { Issue.record("Missing current episode must not cross seasons"); return [] })
        #expect(try await catalog.successor(season: 1, episode: 1) == nil)
        #expect(try await catalog.successor(season: 0, episode: 1) == nil)
        #expect(try await catalog.successor(season: 1, episode: 0) == nil)
    }

    @Test func metadataFailurePropagatesInsteadOfBecomingSeriesFinale() async {
        let catalog = PlayerEpisodeCatalog(episodes: { _ in throw URLError(.timedOut) }, seasons: { [] })
        await #expect(throws: URLError.self) { try await catalog.successor(season: 1, episode: 2) }
    }

    @Test func missingSeasonAndOverflowNeverSkipToAnUnrelatedSeason() async throws {
        let catalog = PlayerEpisodeCatalog(episodes: { season in [episode(season, 1)] }, seasons: {
            [Season(id: 3, seasonNumber: 3, name: "S3", episodeCount: 5)]
        })
        #expect(try await catalog.successor(season: 1, episode: 1) == nil)
        #expect(try await catalog.successor(season: Int.max, episode: 1) == nil)
    }

    @Test func missingImmediateEpisodeAndConflictingRowsDoNotAutoplayAnything() async throws {
        let later = episode(1, 3)
        let first = episode(1, 1)
        var wrongEncodedNumber = episode(1, 2)
        wrongEncodedNumber.id = "show-s1e8"
        let inconsistent = wrongEncodedNumber
        var duplicate = episode(1, 2)
        duplicate.id = "other-s1e2"
        let duplicated = duplicate
        for rows in [[later, first], [first, inconsistent], [first, episode(1, 2), duplicated]] {
            let catalog = PlayerEpisodeCatalog(episodes: { _ in rows }, seasons: {
                Issue.record("An unverified same-season result must not probe a later season")
                return []
            })
            #expect(try await catalog.successor(season: 1, episode: 1) == nil)
        }
    }

    @Test func unknownCountsCanCrossTheFinaleButMustFindTheNextPremiere() async throws {
        let first = episode(1, 1)
        let final = episode(1, 2)
        let opener = episode(2, 1)
        let later = episode(2, 2)
        let seasons = [
            Season(id: 1, seasonNumber: 1, name: "S1", episodeCount: 0),
            Season(id: 2, seasonNumber: 2, name: "S2", episodeCount: 0)
        ]
        func catalog(current: [Episode], upcoming: [Episode], counts: [Season]) -> PlayerEpisodeCatalog {
            PlayerEpisodeCatalog(episodes: { $0 == 1 ? current : upcoming }, seasons: { counts })
        }
        #expect(try await catalog(current: [final, first], upcoming: [later, opener], counts: seasons)
            .successor(season: 1, episode: 2)?.episodeId == opener.id)
        #expect(try await catalog(current: [first, final], upcoming: [later], counts: seasons)
            .successor(season: 1, episode: 2) == nil)
        #expect(try await catalog(current: [final], upcoming: [opener], counts: seasons)
            .successor(season: 1, episode: 2) == nil)
        var listed = seasons
        listed[0].episodeCount = 6
        #expect(try await catalog(current: [first, final], upcoming: [opener], counts: listed)
            .successor(season: 1, episode: 2) == nil)
    }

    @Test func continuationCanUseVerifiedAliasesButNeverAnotherShowsOpener() async throws {
        let one = episode(1, 1)
        var exact = episode(2, 1)
        exact.mediaId = "series-tmdb-501"
        let alias = exact
        var other = episode(2, 1)
        other.id = "other-s2e1"
        other.mediaId = "series-tmdb-777"
        let foreign = other
        let seasons = [
            Season(id: 1, seasonNumber: 1, name: "S1", episodeCount: 1),
            Season(id: 2, seasonNumber: 2, name: "S2", episodeCount: 3)
        ]
        let catalog = PlayerEpisodeCatalog(episodes: { $0 == 1 ? [one] : [foreign, alias] },
            seasons: { seasons }, seriesAliases: [one.mediaId, alias.mediaId])
        #expect(try await catalog.successor(season: 1, episode: 1)?.episodeId == alias.id)
        let unsafe = PlayerEpisodeCatalog(episodes: { $0 == 1 ? [one] : [foreign] }, seasons: { seasons })
        #expect(try await unsafe.successor(season: 1, episode: 1) == nil)
    }
}

@Suite("Episode continuation source transaction")
struct PlayerEpisodeContinuationTests {
    @Test func expandedUpNextSkipsCustomStereoBeforeTakingOverThePlayer() async throws {
        let recorder = EpisodeContinuationRecorder()
        let blocked = (1...64).map { index in
            TorrentResult.fromSearch(infoHash: "direct-\(index)", title: "Series.S01E02.2160p",
                sizeBytes: 0, seeders: 500, leechers: 0, indexerName: "Fixture",
                directStreamURL: "https://8.8.8.8/episode-\(index).SBS.mp4")
        }
        let unresolved = source(hash, quality: .uhd4k)
        let bridge = TorrentResult.fromSearch(infoHash: "bridge", title: "Series.S01E02.720p.HEVC",
            sizeBytes: 0, seeders: 0, leechers: 0, indexerName: "Fixture",
            directStreamURL: "https://8.8.8.8/episode.mkv")
        var resolver = service(recorder, sources: blocked + [unresolved, bridge])
        resolver.resolveSource = { row, episode in
            #expect(episode == next)
            await recorder.resolved(row.infoHash)
            if row.infoHash == hash {
                return Fixtures.stream(url: "https://8.8.8.8/opaque", fileName: "Episode.OU.mp4")
            }
            return try #require(row.directStreamInfo)
        }
        let result = try await resolver.resolve(next: next, preferences: .init(), playbackMode: .apple,
            requiresAppleExpanded: true)
        #expect(result.fileName == "episode.mkv")
        #expect(PlayerEngineSelector().supportsNativeBridge(for: result))
        #expect(await recorder.resolutions == [unresolved.infoHash, bridge.infoHash])
        #expect(await recorder.cacheBatches.isEmpty)

        let blockedOnly = service(recorder, sources: blocked)
        await #expect(throws: PlayerEpisodeContinuationError.sourceUnavailableInExpandedView) {
            try await blockedOnly.resolve(next: next, preferences: .init(), playbackMode: .apple,
                requiresAppleExpanded: true)
        }
        #expect(await recorder.resolutions == [unresolved.infoHash, bridge.infoHash])
    }

    @Test(arguments: [PlayerPlaybackMode.apple, .ksPlayerDirect])
    func upNextDoesNotCrowdOutAnAppleBridgeWithKnownDirectRefusals(mode: PlayerPlaybackMode) async throws {
        let recorder = EpisodeContinuationRecorder()
        let blocked = (1...64).map { index in
            TorrentResult.fromSearch(infoHash: "direct-\(index)", title: "Series.S01E02.1080p",
                sizeBytes: 0, seeders: 500, leechers: 0, indexerName: "Fixture",
                directStreamURL: "https://8.8.8.8/episode-\(index).avi")
        }
        let admitted = TorrentResult.fromSearch(infoHash: "bridge", title: "Series.S01E02.720p.HEVC",
            sizeBytes: 0, seeders: 0, leechers: 0, indexerName: "Fixture",
            directStreamURL: "https://8.8.8.8/episode.mkv")
        var resolver = service(recorder, sources: blocked + [admitted])
        resolver.resolveSource = { row, episode in
            #expect(episode == next)
            await recorder.resolved(row.infoHash)
            return try #require(row.directStreamInfo)
        }
        let result = try await resolver.resolve(next: next, preferences: .init(), playbackMode: mode)
        if mode == .apple {
            #expect(result.fileName == "episode.mkv")
            #expect(PlayerEngineSelector().supportsNativeBridge(for: result))
            #expect(await recorder.resolutions == [admitted.infoHash])
        } else {
            #expect(result.fileName == "episode-1.avi")
            #expect(await recorder.resolutions == [blocked[0].infoHash])
        }
        #expect(await recorder.cacheBatches.isEmpty)
    }

    @Test func knownDirectRefusalsStillExplainThePlaybackModeAndKeepServerResolution() async throws {
        let recorder = EpisodeContinuationRecorder()
        let blocked = TorrentResult.fromSearch(infoHash: "direct", title: "Series.S01E02.1080p",
            sizeBytes: 0, seeders: 1, leechers: 0, indexerName: "Fixture",
            directStreamURL: "https://8.8.8.8/direct.avi")
        let localOnly = service(recorder, sources: [blocked])
        await #expect(throws: PlayerEpisodeContinuationError.noReadySourceForPlaybackMode(.apple)) {
            try await localOnly.resolve(next: next, preferences: .init(), playbackMode: .apple)
        }
        #expect(await recorder.resolutions.isEmpty)

        var server = blocked
        server.infoHash = hash
        server.resolutionAuthority = .yawfStream
        let mixed = service(recorder, sources: [blocked, server])
        #expect(try await mixed.resolve(next: next, preferences: .init(), playbackMode: .apple).fileName == "next.mp4")
        #expect(await recorder.resolutions == [hash])
        #expect(await recorder.cacheBatches.isEmpty)
    }

    @Test func dataSaverRejectsLargeSearchRowsAndRevalidatesResolvedMetadata() async throws {
        let recorder = EpisodeContinuationRecorder()
        var large = source(hash, quality: .hd720p); large.sizeBytes = 6 * 1_073_741_824
        let low = source(String(repeating: "b", count: 40), quality: .hd720p)
        var resolver = service(recorder, sources: [large, low])
        var preferences = PlayerSourcePreferences()
        preferences.filters.dataSaverEnabled = true
        resolver.resolveSource = { source, _ in
            await recorder.resolved(source.infoHash)
            return stream(quality: .uhd4k)
        }
        await #expect(throws: PlayerEpisodeContinuationError.self) { try await resolver.resolve(next: next, preferences: preferences) }
        #expect(await recorder.resolutions == [low.infoHash])
        resolver.resolveSource = { source, _ in stream(quality: source.quality) }
        #expect(try await resolver.resolve(next: next, preferences: preferences).quality == .hd720p)
    }
    @Test func connectionFailureCopyIsActionableWithoutTransportDiagnostics() {
        let message = PlayerAutoplayNextResolutionPolicy.failureDescription(for: URLError(.cannotConnectToHost))
        #expect(message == "The source could not be reached. Check your connection, then retry.")
        #expect(!message.contains("-1004"))
        #expect(!message.contains("REDACTED"))
        #expect(PlayerAutoplayNextResolutionPolicy.failureDescription(for: PlayerEpisodeContinuationError.noInstantSource)
            .contains("No playable cached source"))
    }

    private let next = PlayerSessionRequest.NextEpisodeCandidate(episodeId: "s1e2", seasonNumber: 1, episodeNumber: 2, title: "Episode 2")
    private let following = PlayerSessionRequest.NextEpisodeCandidate(episodeId: "s1e3", seasonNumber: 1, episodeNumber: 3, title: "Episode 3")
    private let hash = String(repeating: "a", count: 40)

    private func source(_ hash: String, cached: Bool = true, quality: VideoQuality = .hd1080p) -> TorrentResult {
        Fixtures.torrent(hash: hash, title: "Series.S01E02", quality: quality, cached: cached)
    }
    private func stream(_ name: String = "next.mp4", quality: VideoQuality = .hd1080p) -> StreamInfo {
        Fixtures.stream(url: "https://8.8.8.8/\(name)", quality: quality, fileName: name)
    }
    private func service(_ recorder: EpisodeContinuationRecorder, sources: [TorrentResult]) -> PlayerEpisodeContinuation {
        PlayerEpisodeContinuation(
            search: { episode in
                #expect(episode == next); await recorder.search(); return sources
            },
            checkCache: { hashes in await recorder.checked(hashes); return [:] },
            resolveSource: { source, episode in
                #expect(episode == next); await recorder.resolved(source.infoHash); return stream()
            }
        )
    }

    #if os(visionOS)
    @Test(arguments: [PlayerPlaybackMode.apple, .ksPlayerDirect], [false, true])
    @MainActor func openingRecoverySharesTheOriginalAttemptBudget(_ mode: PlayerPlaybackMode, expanded: Bool) async throws {
        let rows = (1...4).map { i in
            var row = source(String(format: "%040x", i), cached: false)
            row.directStreamURL = "https://8.8.8.8/Series.S01E02.copy\(i).mp4"
            return row
        }
        let recorder = EpisodeContinuationRecorder()
        var resolver = service(recorder, sources: rows)
        resolver.resolveSource = { candidate, _ in
            await recorder.resolved(candidate.infoHash)
            if await recorder.resolutions.count == 1 { throw PlayerEpisodeContinuationError.invalidSource }
            return try #require(candidate.directStreamInfo)
        }
        let selection = try await resolver.resolveSelection(next: next, preferences: .init(), playbackMode: mode,
            requiresAppleExpanded: expanded, keepAlternatives: true)
        let attempts = await recorder.resolutions
        #expect(attempts.count == 2 && attempts.last == selection.release.infoHash)
        #expect(selection.remainingAttempts == 1)
        guard mode == .apple && !expanded else {
            #expect(selection.unissued.isEmpty)
            return
        }
        #expect(selection.unissued.count == 2)
        #expect(selection.unissued.allSatisfy { !attempts.contains($0.infoHash) })
        let app = AppState(testHooks: .init())
        let original = PlayerSessionRequest(stream: stream("previous.mp4"), mediaTitle: "Series",
            mediaId: "tt2345612", imdbId: "tt2345612", episodeId: "s1e1")
        app.beginEmbeddedPlayerSession(original)
        let choices = PlayerEpisodeOpeningChoices(sessionID: original.id, generation: app.dataMutationGeneration,
            episode: next, selection: selection, filters: .default)
        let retained = app.retainContinuedPlayerEpisode(sessionID: original.id, episode: next,
            stream: selection.stream, openingChoices: choices)
        try #require(retained)
        let live = try #require(app.activePlayerSession)
        let reserve = try #require(app.openingReserve(for: original.id, episodeID: next.episodeId))
        #expect(reserve.remainingCount == 1)
        #expect(app.openingReserve(for: original.id, episodeID: original.episodeId) == nil)
        #expect(app.openingReserve(for: UUID(), episodeID: next.episodeId) == nil)
        #expect(choices.reserve(for: live, generation: app.dataMutationGeneration &+ 1) == nil)
        var redirected = live
        redirected.stream = stream("other.mp4")
        #expect(choices.reserve(for: redirected, generation: app.dataMutationGeneration) == nil)
        let resume = PlayerEpisodeResumeHandoff(episodeID: next.episodeId, stream: selection.stream, time: 40)
        let resumed = app.retainContinuedPlayerEpisode(sessionID: original.id, episode: next,
            stream: selection.stream, resume: resume, openingChoices: choices)
        #expect(resumed && app.activePlayerSession?.resumeOnOpen == true)
        #expect(reserve.remainingCount == 0 && app.activePlayerSession?.openingReserve == nil)
    }
    #endif

    @Test func missingPackFallsBackToFreshEpisodeSearchWithoutAFutureCatalogDependency() async throws {
        let recorder = EpisodeContinuationRecorder()
        let result = try await service(recorder, sources: [source(hash)]).resolve(next: next, preferences: .init())
        #expect(result.fileName == "next.mp4")
        #expect(await recorder.searches == 1)
    }

    @Test func duplicateSearchRowsDoNotRetryTheSameSource() async throws {
        let recorder = EpisodeContinuationRecorder()
        var resolver = service(recorder, sources: [source(hash), source(hash), source(hash)])
        resolver.resolveSource = { source, _ in await recorder.resolved(source.infoHash); throw URLError(.cannotConnectToHost) }
        await #expect(throws: URLError.self) { try await resolver.resolve(next: next, preferences: .init()) }
        #expect(await recorder.resolutions == [hash])
    }

    @Test func savedQualityAndFiltersSelectOnlyAllowedInstantSources() async throws {
        let recorder = EpisodeContinuationRecorder()
        let small = source(String(repeating: "b", count: 40), quality: .hd720p)
        var large = source(hash, quality: .uhd4k); large.sizeBytes = 20_000_000_000
        var camera = source(String(repeating: "c", count: 40)); camera.source = .cam
        var resolver = service(recorder, sources: [large, camera, small])
        resolver.resolveSource = { source, _ in await recorder.resolved(source.infoHash); return stream(quality: source.quality) }
        var preferences = PlayerSourcePreferences(quality: .hd720p)
        preferences.filters.maximumSizeGB = 2
        _ = try await resolver.resolve(next: next, preferences: preferences)
        #expect(await recorder.resolutions == [small.infoHash])
    }

    @Test func preferredReadyResolutionBeatsHigherReadyResolutionWithoutCheckingUnknownRows() async throws {
        let recorder = EpisodeContinuationRecorder()
        let higher = source(hash, quality: .uhd4k)
        let preferred = source(String(repeating: "b", count: 40), quality: .hd720p)
        let unknown = source(String(repeating: "c", count: 40), cached: false, quality: .hd720p)
        var resolver = service(recorder, sources: [higher, unknown, preferred])
        resolver.resolveSource = { source, _ in
            await recorder.resolved(source.infoHash)
            return stream(quality: source.quality)
        }
        let selected = try await resolver.resolve(next: next, preferences: .init(quality: .hd720p))
        #expect(selected.quality == .hd720p)
        #expect(await recorder.resolutions == [preferred.infoHash])
        #expect(await recorder.cacheBatches.isEmpty)
    }

    @Test func failedPreferredSourceTriesOtherReadyResolutionsBeforeProbing() async throws {
        let recorder = EpisodeContinuationRecorder()
        let preferred = source(hash, quality: .hd720p)
        let higher = source(String(repeating: "b", count: 40), quality: .uhd4k)
        let unknown = source(String(repeating: "c", count: 40), cached: false, quality: .hd720p)
        var resolver = service(recorder, sources: [unknown, higher, preferred])
        resolver.resolveSource = { source, _ in
            await recorder.resolved(source.infoHash)
            if source.infoHash == preferred.infoHash { throw URLError(.resourceUnavailable) }
            return stream(quality: source.quality)
        }
        let selected = try await resolver.resolve(next: next, preferences: .init(quality: .hd720p))
        #expect(selected.quality == .uhd4k)
        #expect(await recorder.resolutions == [preferred.infoHash, higher.infoHash])
        #expect(await recorder.cacheBatches.isEmpty)
    }

    @Test @MainActor func upNextOpensTheReadyFallbackBeforeAHeldPreferredLinkReturns() async throws {
        let recorder = EpisodeContinuationRecorder(), held = EpisodeContinuationGate()
        let preferred = source(hash)
        let backup = source(String(repeating: "b", count: 40), quality: .hd720p)
        var uncached = source(String(repeating: "c", count: 40), cached: false, quality: .uhd4k)
        uncached.cacheAvailability = .notCached
        let rows = [preferred, backup, uncached]
        let resolver = PlayerEpisodeContinuation(
            search: { _ in rows },
            checkCache: { hashes in await recorder.checked(hashes); return [:] },
            resolveSource: { row, episode in
                #expect(episode == next)
                await recorder.resolved(row.infoHash)
                if row.infoHash == preferred.infoHash {
                    await held.wait()
                    if Task.isCancelled { await recorder.cancelled("preferred-link") }
                    return stream("late.mp4")
                }
                return stream("fallback.mp4", quality: .hd720p)
            })
        var accepted: StreamInfo?
        let play = Task { accepted = try await resolver.resolve(next: next, preferences: .init(), playbackMode: .apple) }
        #expect(await waitUntil { await held.entered })
        #expect(await waitUntil(iterations: 600) { accepted?.fileName == "fallback.mp4" })
        #expect(await recorder.resolutions == [preferred.infoHash, backup.infoHash])
        await held.release()
        try await play.value
        #expect(accepted?.fileName == "fallback.mp4")
        #expect(await waitUntil { await recorder.cancellations.contains("preferred-link") })
        #expect(await recorder.cacheBatches.isEmpty)
    }

    @Test(arguments: [false, true])
    @MainActor func upNextChecksLaterCacheCandidatesWhileThePreferredLinkIsHeld(preferredSucceeds: Bool) async throws {
        let recorder = EpisodeContinuationRecorder()
        let preferredLink = EpisodeContinuationGate(), publishLater = EpisodeContinuationGate()
        let preferred = source(hash)
        let backup = source(String(repeating: "b", count: 40), cached: false, quality: .hd720p)
        var unconfirmed = source(String(repeating: "c", count: 40), cached: false)
        unconfirmed.cacheAvailability = .notCached
        var server = source(String(repeating: "d", count: 40), cached: false)
        server.resolutionAuthority = .yawfStream
        let later = [unconfirmed, server, backup]
        let resolver = PlayerEpisodeContinuation(discover: { episode, publish in
            #expect(episode == next)
            await publish([preferred])
            await publishLater.wait()
            await publish(later)
            return [preferred] + later
        }, checkCache: { hashes in
            await recorder.checked(hashes)
            return [backup.infoHash: (.cached(fileId: nil, fileName: nil, fileSize: nil), .torBox)]
        }, resolveSource: { row, episode in
            #expect(episode == next)
            await recorder.resolved(row.infoHash)
            if row.infoHash == preferred.infoHash {
                await preferredLink.wait()
                if preferredSucceeds { return stream("preferred.mp4") }
                throw URLError(.cannotConnectToHost)
            }
            #expect(row.infoHash == backup.infoHash && row.cachedOnService == DebridServiceType.torBox.rawValue)
            return stream("cached-backup.mp4", quality: .hd720p)
        })
        let pending = Task { try await resolver.resolve(next: next, preferences: .init(), playbackMode: .apple) }
        defer {
            pending.cancel()
            Task { await preferredLink.release(); await publishLater.release() }
        }
        try #require(await waitUntil { await preferredLink.entered })
        await publishLater.release()
        #expect(await waitUntil(iterations: 200) { await recorder.cacheBatches == [[backup.infoHash]] })
        #expect(await recorder.resolutions == [preferred.infoHash])
        await preferredLink.release()
        let selected = try await pending.value
        #expect(selected.fileName == (preferredSucceeds ? "preferred.mp4" : "cached-backup.mp4"))
        #expect(await recorder.resolutions == (preferredSucceeds ? [preferred.infoHash] : [preferred.infoHash, backup.infoHash]))
        #expect(await recorder.cacheBatches == [[backup.infoHash]])
    }

    @Test @MainActor func aSuccessfulPreferredLinkRetiresAnInFlightBackupCacheCheck() async throws {
        let recorder = EpisodeContinuationRecorder()
        let preferredLink = EpisodeContinuationGate(), cache = EpisodeContinuationGate()
        let preferred = source(hash)
        let backup = source(String(repeating: "b", count: 40), cached: false)
        let resolver = PlayerEpisodeContinuation(search: { _ in [preferred, backup] }, checkCache: { hashes in
            await recorder.checked(hashes)
            await withTaskCancellationHandler { await cache.wait() } onCancel: {
                Task { await recorder.cancelled("backup-cache") }
            }
            return [backup.infoHash: (.cached(fileId: nil, fileName: nil, fileSize: nil), .torBox)]
        }, resolveSource: { row, _ in
            await recorder.resolved(row.infoHash)
            if row.infoHash == preferred.infoHash { await preferredLink.wait() }
            return stream()
        })
        let pending = Task { try await resolver.resolve(next: next, preferences: .init(), playbackMode: .apple) }
        defer {
            pending.cancel()
            Task { await preferredLink.release(); await cache.release() }
        }
        try #require(await waitUntil { await preferredLink.entered })
        try #require(await waitUntil(iterations: 200) { await cache.entered })
        await preferredLink.release()
        #expect(try await pending.value.fileName == "next.mp4")
        #expect(await waitUntil { await recorder.cancellations.contains("backup-cache") })
        #expect(!(await cache.hasReleased))
        await cache.release()
        #expect(await recorder.resolutions == [preferred.infoHash])
        #expect(await recorder.cacheBatches == [[backup.infoHash]])
    }

    @Test @MainActor func equivalentDirectSourceFromALaterBatchBypassesAHeldReadyLink() async throws {
        let recorder = EpisodeContinuationRecorder()
        let heldLink = EpisodeContinuationGate(), foundAlternate = EpisodeContinuationGate()
        let heldSearch = EpisodeContinuationGate()
        let preferred = source(hash)
        var direct = preferred
        direct.infoHash = "verified-direct-fixture"
        direct.cacheAvailability = .unknown
        direct.directStreamURL = "https://8.8.8.8/alternate.mp4"
        let alternate = direct
        let resolver = PlayerEpisodeContinuation(
            discover: { _, publish in
                await publish([preferred])
                await foundAlternate.wait()
                await publish([alternate])
                await heldSearch.wait()
                return [preferred, alternate]
            }, checkCache: { hashes in await recorder.checked(hashes); return [:] },
            resolveSource: { row, episode in
                #expect(episode == next)
                await recorder.resolved(row.infoHash)
                if row.infoHash == preferred.infoHash {
                    await withTaskCancellationHandler { await heldLink.wait() } onCancel: {
                        Task { await recorder.cancelled("preferred-link") }
                    }
                    return stream("late.mp4")
                }
                return stream("direct.mp4")
            })
        var accepted: StreamInfo?
        let play = Task {
            accepted = try await resolver.resolve(next: next, preferences: .init(), playbackMode: .apple)
        }
        #expect(await waitUntil { await heldLink.entered })
        await foundAlternate.release()
        #expect(await waitUntil(iterations: 180) { accepted?.fileName == "direct.mp4" })
        #expect(await recorder.resolutions == [preferred.infoHash, alternate.infoHash])
        await heldLink.release()
        await heldSearch.release()
        try await play.value
        #expect(accepted?.fileName == "direct.mp4")
        #expect(await waitUntil { await recorder.cancellations.contains("preferred-link") })
        #expect(await recorder.cacheBatches.isEmpty)
    }

    @Test(arguments: [false, true]) @MainActor
    func differentDirectFormatDoesNotWaitForProviderTimeoutAndStillObeysSavedLimits(restricted: Bool) async throws {
        let recorder = EpisodeContinuationRecorder()
        let heldLink = EpisodeContinuationGate(), foundAlternate = EpisodeContinuationGate()
        let heldSearch = EpisodeContinuationGate()
        let preferred = source(hash, quality: .uhd4k)
        var direct = source("alternate", cached: false, quality: .hd1080p)
        direct.directStreamURL = "https://8.8.8.8/alternate.mp4"
        let alternate = direct
        let resolver = PlayerEpisodeContinuation(
            discover: { _, publish in
                await publish([preferred])
                await foundAlternate.wait()
                await publish([alternate])
                await heldSearch.wait()
                return [preferred, alternate]
            },
            checkCache: { hashes in await recorder.checked(hashes); return [:] },
            resolveSource: { row, episode in
                #expect(episode == next)
                await recorder.resolved(row.infoHash)
                if row == preferred {
                    await heldLink.wait()
                    return stream("preferred.mp4", quality: .uhd4k)
                }
                return stream("alternate.mp4", quality: .hd1080p)
            })
        var preferences = PlayerSourcePreferences(quality: .uhd4k)
        if restricted { preferences.filters.minimumQuality = .uhd4k }
        var accepted: StreamInfo?
        let play = Task {
            accepted = try await resolver.resolve(next: next, preferences: preferences, playbackMode: .apple)
        }
        #expect(await waitUntil { await heldLink.entered })
        await foundAlternate.release()
        let usedAlternate = await waitUntil(iterations: restricted ? 180 : 260) { accepted?.fileName == "alternate.mp4" }
        #expect(usedAlternate == !restricted)
        #expect(await recorder.resolutions == (restricted ? [preferred.infoHash] : [preferred.infoHash, alternate.infoHash]))
        await heldLink.release()
        await heldSearch.release()
        try await play.value
        #expect(accepted?.fileName == (restricted ? "preferred.mp4" : "alternate.mp4"))
        #expect(await recorder.cacheBatches.isEmpty)
    }

    @Test @MainActor func nextEpisodeAcceptsALaterDirectBatchAfterTheFirstDirectLinkFails() async throws {
        let recorder = EpisodeContinuationRecorder()
        let heldLink = EpisodeContinuationGate(), firstRefused = EpisodeContinuationGate()
        let heldSearch = EpisodeContinuationGate()
        let preferred = source(hash)
        func direct(_ id: String, quality: VideoQuality = .hd1080p) -> TorrentResult {
            var row = source(id, cached: false, quality: quality)
            row.cacheAvailability = .unknown
            row.directStreamURL = "https://8.8.8.8/\(id).mp4"
            return row
        }
        let first = direct("expired-direct"), second = direct("working-direct")
        let other = direct("wrong-quality", quality: .hd720p)
        let resolver = PlayerEpisodeContinuation(
            discover: { _, publish in
                await publish([preferred, first])
                await firstRefused.wait()
                await publish([other, second])
                await heldSearch.wait()
                return [preferred, first, other, second]
            },
            checkCache: { hashes in await recorder.checked(hashes); return [:] },
            resolveSource: { row, episode in
                #expect(episode == next)
                await recorder.resolved(row.infoHash)
                if row == preferred {
                    await heldLink.wait()
                    return stream("preferred-late.mp4")
                }
                if row.infoHash == first.infoHash {
                    await firstRefused.release()
                    throw URLError(.resourceUnavailable)
                }
                return stream("\(row.infoHash).mp4", quality: row.quality)
            })
        var accepted: String?
        let action = Task {
            accepted = try await resolver.resolve(next: next, preferences: .init(), playbackMode: .apple).fileName
        }
        defer {
            action.cancel()
            Task { await heldLink.release(); await firstRefused.release(); await heldSearch.release() }
        }
        try #require(await waitUntil { await heldLink.entered })
        #expect(await waitUntil(iterations: 190) { accepted == "working-direct.mp4" })
        #expect(await recorder.resolutions == [preferred.infoHash, first.infoHash, second.infoHash])
        #expect(await recorder.cacheBatches.isEmpty)
        await heldLink.release()
        await heldSearch.release()
        try await action.value
        #expect(accepted == "working-direct.mp4")
    }

    @Test @MainActor func cancellingAnIndexerDoesNotCancelAnAlreadyResolvingSource() async throws {
        let heldLink = EpisodeContinuationGate(), retireSearch = EpisodeContinuationGate()
        let preferred = source(hash)
        let continuation = PlayerEpisodeContinuation(discover: { _, publish in
            await publish([preferred])
            await retireSearch.wait()
            throw CancellationError()
        }, checkCache: { _ in [:] }, resolveSource: { _, _ in
            await heldLink.wait()
            return stream("preferred.mp4")
        })
        let play = Task {
            try await continuation.resolve(next: next, preferences: .init(), playbackMode: .apple)
        }
        #expect(await waitUntil { await heldLink.entered })
        await retireSearch.release()
        try? await Task.sleep(for: .milliseconds(120))
        await heldLink.release()
        #expect(try await play.value.fileName == "preferred.mp4")
    }

    @Test @MainActor func aProviderCancelledReadyLinkDoesNotRetireTheInFlightNativeDirectCopy() async throws {
        let recorder = EpisodeContinuationRecorder()
        let preferred = Fixtures.torrent(hash: hash, title: "Series.S01E02.1080p.HEVC",
            codec: .h265, cached: true)
        let direct: TorrentResult = {
            var row = preferred
            row.infoHash = "direct-next-episode"
            row.cacheAvailability = .unknown
            row.directStreamURL = "https://8.8.8.8/direct.mkv"
            return row
        }()
        let preferredStarted = EpisodeContinuationGate(), directStarted = EpisodeContinuationGate()
        let preferredStopped = EpisodeContinuationGate(), releaseDirect = EpisodeContinuationGate()
        let continuation = PlayerEpisodeContinuation(discover: { _, publish in
                await publish([preferred])
                await preferredStarted.wait()
                await publish([direct])
                return [preferred, direct]
            },
            checkCache: { hashes in await recorder.checked(hashes); return [:] },
            resolveSource: { row, episode in
                #expect(episode == next)
                await recorder.resolved(row.infoHash)
                if row.infoHash == preferred.infoHash {
                    await preferredStarted.release()
                    await directStarted.wait()
                    await preferredStopped.release()
                    throw CancellationError()
                }
                await directStarted.release()
                await releaseDirect.wait()
                return Fixtures.stream(url: "https://8.8.8.8/direct.mkv",
                    codec: .h265, fileName: "Series.S01E02.1080p.HEVC.mkv")
            })
        var outcome: Result<StreamInfo, Error>?
        let play = Task {
            do { outcome = .success(try await continuation.resolve(next: next, preferences: .init(),
                playbackMode: .apple, requiresAppleExpanded: true)) }
            catch { outcome = .failure(error) }
        }
        defer {
            play.cancel()
            Task { await preferredStarted.release(); await directStarted.release(); await releaseDirect.release() }
        }
        try #require(await waitUntil { await preferredStopped.hasReleased })
        // The direct operation is not allowed to win before the preferred
        // provider's cancellation has reached the foreground request.
        #expect(!(await waitUntil(iterations: 15) { outcome != nil }))
        await releaseDirect.release()
        await play.value
        let chosen = try #require(outcome).get()
        #expect(chosen.fileName == "Series.S01E02.1080p.HEVC.mkv")
        #expect(PlayerEngineSelector().supportsNativeBridge(for: chosen))
        #expect(await recorder.resolutions == [preferred.infoHash, direct.infoHash])
        #expect(await recorder.cacheBatches.isEmpty)
    }

    @Test(arguments: [false, true])
    @MainActor func interruptedDiscoveryAndCacheDoNotCancelEachOthersReadyResult(cacheStopsFirst: Bool) async throws {
        let recorder = EpisodeContinuationRecorder(), probeStarted = EpisodeContinuationGate()
        let probeCanReturn = EpisodeContinuationGate(), searchCanReturn = EpisodeContinuationGate()
        let unresolved = source(hash, cached: false)
        let alternate = source(String(repeating: "b", count: 40))
        let continuation = PlayerEpisodeContinuation(discover: { _, publish in
            await publish([unresolved])
            await searchCanReturn.wait()
            if !cacheStopsFirst { throw CancellationError() }
            await publish([alternate])
            return [unresolved, alternate]
        }, checkCache: { hashes in
            await recorder.checked(hashes)
            await probeStarted.release()
            await probeCanReturn.wait()
            if cacheStopsFirst { throw CancellationError() }
            return [unresolved.infoHash: (.cached(fileId: nil, fileName: nil, fileSize: nil), .realDebrid)]
        }, resolveSource: { row, episode in
            #expect(episode == next)
            await recorder.resolved(row.infoHash)
            return stream("proven-ready.mp4")
        })
        var outcome: Result<StreamInfo, Error>?
        let play = Task {
            do { outcome = .success(try await continuation.resolve(next: next, preferences: .init(), playbackMode: .apple)) }
            catch { outcome = .failure(error) }
        }
        defer {
            play.cancel()
            Task { await searchCanReturn.release(); await probeCanReturn.release() }
        }
        try #require(await waitUntil { await probeStarted.hasReleased })
        if cacheStopsFirst { await probeCanReturn.release() }
        else { await searchCanReturn.release() }
        #expect(!(await waitUntil(iterations: 15) { outcome != nil }))
        await searchCanReturn.release()
        await probeCanReturn.release()
        await play.value
        #expect(try #require(outcome).get().fileName == "proven-ready.mp4")
        #expect(await recorder.resolutions == [cacheStopsFirst ? alternate.infoHash : unresolved.infoHash])
        #expect(await recorder.cacheBatches == [[unresolved.infoHash]])
    }

    @Test(arguments: [false, true])
    func aStoppedProviderWithNoReadyAlternativeOffersRetryInsteadOfSilentCancellation(urlSession: Bool) async {
        let preferred = source(hash)
        let continuation = PlayerEpisodeContinuation(search: { _ in [preferred] },
            checkCache: { _ in [:] }, resolveSource: { _, _ in
                if urlSession { throw URLError(.cancelled) }
                throw CancellationError()
            })
        do {
            _ = try await continuation.resolve(next: next, preferences: .init(), playbackMode: .apple)
            Issue.record("An interrupted provider did not return a ready link.")
        } catch {
            #expect(error is PlayerEpisodeContinuationError)
            #expect(PlayerAutoplayNextResolutionPolicy.failureDescription(for: error)
                == "A source provider stopped before finishing. Retry or choose Sources. No download was started.")
        }
    }

    @Test(arguments: [false, true])
    @MainActor func discoveryDeadlineReleasesAHeldSearchOrCacheBatch(holdCache: Bool) async throws {
        let recorder = EpisodeContinuationRecorder(), held = EpisodeContinuationGate()
        let unresolved = source(hash, cached: false)
        let notReady = [unresolved]
        let resolver = PlayerEpisodeContinuation(
            search: { _ in
                if !holdCache {
                    await held.wait()
                    if Task.isCancelled { await recorder.cancelled("search") }
                }
                return notReady
            },
            checkCache: { hashes in
                await recorder.checked(hashes)
                await held.wait()
                if Task.isCancelled { await recorder.cancelled("cache") }
                return [unresolved.infoHash: (.cached(fileId: nil, fileName: nil, fileSize: nil), .torBox)]
            },
            resolveSource: { row, _ in await recorder.resolved(row.infoHash); return stream("must-not-open.mp4") })
        var failure: PlayerEpisodeContinuationError?
        let play = Task {
            do {
                _ = try await resolver.resolve(next: next, preferences: .init(), deadline: .now + .milliseconds(400))
                Issue.record("An expired search returned a playable source.")
            } catch let error as PlayerEpisodeContinuationError { failure = error }
            catch { Issue.record("Unexpected result: \(error)") }
        }
        #expect(await waitUntil { await held.entered })
        #expect(await waitUntil { failure == .sourceSearchTimedOut })
        await held.release()
        await play.value
        #expect(await waitUntil { await recorder.cancellations.contains(holdCache ? "cache" : "search") })
        #expect(await recorder.resolutions.isEmpty)
        #expect(await recorder.cacheBatches == (holdCache ? [[hash]] : []))
    }

    @Test @MainActor func totalDeadlineDoesNotStartAnotherLookupAfterALateReadyLink() async {
        let recorder = EpisodeContinuationRecorder(), held = EpisodeContinuationGate()
        let first = source(hash)
        let alternate = source(String(repeating: "b", count: 40), quality: .hd720p)
        let resolver = PlayerEpisodeContinuation(
            search: { _ in [first, alternate] },
            checkCache: { hashes in await recorder.checked(hashes); return [:] },
            resolveSource: { row, _ in
                await recorder.resolved(row.infoHash)
                if row.infoHash == first.infoHash {
                    await held.wait()
                    if Task.isCancelled { await recorder.cancelled("ready") }
                }
                return stream("late-ready.mp4")
            })
        var failure: PlayerEpisodeContinuationError?
        let play = Task {
            do {
                _ = try await resolver.resolve(next: next, preferences: .init(),
                    deadline: .now + .milliseconds(400), perLinkBudget: .seconds(3))
                Issue.record("An expired link reached playback.")
            } catch let error as PlayerEpisodeContinuationError { failure = error }
            catch { Issue.record("Unexpected result: \(error)") }
        }
        #expect(await waitUntil { await held.entered })
        #expect(await waitUntil { failure == .readyLinkTimedOut })
        #expect(await recorder.resolutions == [first.infoHash])
        await held.release()
        await play.value
        #expect(await waitUntil { await recorder.cancellations.contains("ready") })
        #expect(await recorder.cacheBatches.isEmpty)
    }

    @Test @MainActor func cancellingUpNextReleasesTheWaitWithoutAcceptingOrRetryingTheHeldLink() async {
        let recorder = EpisodeContinuationRecorder(), held = EpisodeContinuationGate()
        let first = source(hash)
        let alternate = source(String(repeating: "b", count: 40), quality: .hd720p)
        let resolver = PlayerEpisodeContinuation(
            search: { _ in [first, alternate] },
            checkCache: { _ in [:] },
            resolveSource: { row, _ in
                await recorder.resolved(row.infoHash)
                if row.infoHash == first.infoHash {
                    await held.wait()
                    if Task.isCancelled { await recorder.cancelled("ready") }
                }
                return stream()
            })
        var wasCancelled = false
        let play = Task {
            do {
                _ = try await resolver.resolve(next: next, preferences: .init())
                Issue.record("Cancelled Up Next returned a stream.")
            } catch is CancellationError { wasCancelled = true }
            catch { Issue.record("Expected cancellation, got \(error)") }
        }
        #expect(await waitUntil { await held.entered })
        play.cancel()
        #expect(await waitUntil { wasCancelled })
        await held.release()
        await play.value
        #expect(await waitUntil { await recorder.cancellations.contains("ready") })
        #expect(await recorder.resolutions == [first.infoHash])
    }

    @Test @MainActor func nativeNextSkipsIncompatibleResolvedFileAndDoesNotWaitForTheLastIndexer() async throws {
        let recorder = EpisodeContinuationRecorder()
        let secondBatch = EpisodeContinuationGate(), slowIndexer = EpisodeContinuationGate()
        var advertisedMP4 = source(hash)
        advertisedMP4.title = "Series.S01E02.1080p.H264.mp4"
        let first = advertisedMP4
        let backup = source(String(repeating: "b", count: 40), quality: .hd720p)
        let resolver = PlayerEpisodeContinuation(discover: { episode, publish in
            #expect(episode == next)
            await publish([first])
            await secondBatch.wait()
            await publish([backup])
            await withTaskCancellationHandler {
                await slowIndexer.wait()
            } onCancel: {
                Task { await recorder.cancelled("search") }
            }
            return [first, backup]
        }, checkCache: { hashes in
            await recorder.checked(hashes)
            return [:]
        }, resolveSource: { source, episode in
            #expect(episode == next)
            await recorder.resolved(source.infoHash)
            return Fixtures.stream(url: "https://8.8.8.8/opaque-resource",
                fileName: source.infoHash == first.infoHash ? "Series.S01E02.XviD.avi" : "Series.S01E02.H264.mp4")
        })
        var accepted: StreamInfo?
        let play = Task { accepted = try await resolver.resolve(next: next, preferences: .init(), playbackMode: .apple) }
        #expect(await waitUntil { await recorder.resolutions == [first.infoHash] })
        #expect(accepted == nil)
        await secondBatch.release()
        #expect(await waitUntil { accepted?.fileName == "Series.S01E02.H264.mp4" })
        #expect(await waitUntil { await recorder.cancellations.contains("search") })
        await slowIndexer.release()
        try await play.value
        #expect(await recorder.resolutions == [first.infoHash, backup.infoHash])
        #expect(await recorder.cacheBatches.isEmpty)
    }

    @Test(arguments: [PlayerPlaybackMode.apple, .ksPlayerDirect])
    func directModeKeepsTheFirstReadyFileAndAppleAdmitsTheBridge(mode: PlayerPlaybackMode) async throws {
        let recorder = EpisodeContinuationRecorder()
        let backup = source(String(repeating: "b", count: 40), quality: .hd720p)
        var resolver = service(recorder, sources: [source(hash), backup])
        resolver.resolveSource = { candidate, _ in
            await recorder.resolved(candidate.infoHash)
            var resolved = Fixtures.stream(url: "https://8.8.8.8/opaque-resource",
                fileName: candidate.infoHash == hash ? "Series.S01E02.avi" : "Series.S01E02.HEVC.mkv")
            resolved.codec = candidate.infoHash == hash ? .unknown : .h265
            return resolved
        }
        let result = try await resolver.resolve(next: next, preferences: .init(), playbackMode: mode)
        #expect(result.fileName == (mode == .apple ? "Series.S01E02.HEVC.mkv" : "Series.S01E02.avi"))
        #expect(await recorder.resolutions == (mode == .apple ? [hash, backup.infoHash] : [hash]))
        #expect(await recorder.cacheBatches.isEmpty)
    }

    @Test func missingNativeRouteKeepsTheThreeAttemptLimitAndNamesTheRecovery() async {
        let recorder = EpisodeContinuationRecorder()
        let ranked = [source(hash), source(String(repeating: "b", count: 40), quality: .uhd4k),
            source(String(repeating: "c", count: 40), quality: .hd720p)]
        let fourth = source(String(repeating: "d", count: 40), quality: .sd480p)
        let unknown = source(String(repeating: "e", count: 40), cached: false)
        var resolver = service(recorder, sources: [fourth, unknown] + ranked)
        resolver.resolveSource = { source, _ in
            await recorder.resolved(source.infoHash)
            if source.infoHash == ranked[1].infoHash { throw URLError(.timedOut) }
            return stream(source.infoHash == fourth.infoHash ? "ready.mp4" : "unsupported.avi")
        }
        let expected = PlayerEpisodeContinuationError.noReadySourceForPlaybackMode(.apple)
        await #expect(throws: expected) {
            try await resolver.resolve(next: next, preferences: .init(), playbackMode: .apple)
        }
        #expect(Set(await recorder.resolutions) == Set(ranked.map(\.infoHash)))
        #expect(await recorder.resolutions.count == 3)
        #expect(await recorder.cacheBatches.isEmpty)
        #expect(expected.localizedDescription.contains("Apple's player"))
        #expect(expected.localizedDescription.contains("Choose Sources"))
    }

    @Test func manualAvailabilitySettingCannotCrowdReadySourcesOutOfAutomaticPlayback() async throws {
        let recorder = EpisodeContinuationRecorder()
        let ready = source(hash, quality: .hd720p)
        let unknown = (1...65).map { source(String(format: "%040x", $0), cached: false, quality: .uhd4k) }
        let resolver = service(recorder, sources: unknown + [ready])
        _ = try await resolver.resolve(next: next, preferences: .init(quality: .uhd4k, preferCached: false))
        #expect(await recorder.resolutions == [ready.infoHash])
        #expect(await recorder.cacheBatches.isEmpty)
    }

    @Test func firstProbeIncludesPreferredResolutionWhenNoSourceIsReady() async throws {
        let recorder = EpisodeContinuationRecorder()
        let preferred = source(hash, cached: false, quality: .hd720p)
        let unknown = (1...65).map { source(String(format: "%040x", $0), cached: false, quality: .uhd4k) }
        var resolver = service(recorder, sources: unknown + [preferred])
        resolver.discoverCache = { hashes, _ in
            await recorder.checked(hashes)
            guard hashes.contains(preferred.infoHash) else { return [:] }
            return [preferred.infoHash: (.cached(fileId: nil, fileName: nil, fileSize: nil), .torBox)]
        }
        _ = try await resolver.resolve(next: next, preferences: .init(quality: .hd720p))
        #expect(await recorder.cacheBatches.count == 1)
        #expect(await recorder.cacheBatches.first?.first == preferred.infoHash)
        #expect(await recorder.resolutions == [preferred.infoHash])
    }

    @Test func preferredResolutionDoesNotOverrideMaximumQuality() async throws {
        let recorder = EpisodeContinuationRecorder()
        let preferred = source(hash, quality: .uhd4k)
        let lower = source(String(repeating: "b", count: 40), quality: .hd720p)
        var resolver = service(recorder, sources: [preferred, lower])
        resolver.resolveSource = { source, _ in
            await recorder.resolved(source.infoHash)
            return stream(quality: source.quality)
        }
        var preferences = PlayerSourcePreferences(quality: .uhd4k)
        preferences.filters.maximumQuality = .hd720p
        let selected = try await resolver.resolve(next: next, preferences: preferences)
        #expect(selected.quality == .hd720p)
        #expect(await recorder.resolutions == [lower.infoHash])
    }

    @Test func uncachedAndUnknownNeverStartDownloads() async {
        let recorder = EpisodeContinuationRecorder()
        let unknown = source(hash, cached: false)
        let resolver = service(recorder, sources: [unknown])
        await #expect(throws: PlayerEpisodeContinuationError.self) {
            try await resolver.resolve(next: next, preferences: .init())
        }
        #expect(await recorder.resolutions.isEmpty)
    }

    @Test func aValidatedDirectStreamIsInstantButAnUncachedAddonResolverIsNot() async throws {
        let recorder = EpisodeContinuationRecorder()
        var direct = source("direct", cached: false)
        direct.directStreamURL = "https://8.8.8.8/video.mp4"
        var addon = source(hash, cached: false)
        addon.indexerName = "Stremio Torrentio"
        addon.directStreamURL = "https://torrentio.strem.fun/resolve/stream"
        #expect(addon.prefersDebridResolutionOverDirectURL)
        _ = try await service(recorder, sources: [addon, direct]).resolve(next: next, preferences: .init())
        #expect(await recorder.resolutions == ["direct"])
        #expect(await recorder.cacheBatches.isEmpty)
    }

    @Test func firstConfirmedCacheBatchCanContinueWithoutTheRestOfTheLookups() async throws {
        let recorder = EpisodeContinuationRecorder()
        let sources = (1...41).map { source(String(format: "%040x", $0), cached: false) }
        var resolver = service(recorder, sources: sources)
        resolver.discoverCache = { hashes, _ in
            await recorder.checked(hashes)
            let target = try #require(hashes.first)
            return [target: (.cached(fileId: nil, fileName: nil, fileSize: nil), .torBox)]
        }
        _ = try await resolver.resolve(next: next, preferences: .init())
        let batches = await recorder.cacheBatches
        #expect(batches.count == 1)
        #expect(batches.first?.count == 20)
        #expect(await recorder.resolutions.first == batches.first?.first)
    }

    @Test func failedConfirmedSourceFallsThroughToANewCacheHitOnce() async throws {
        let recorder = EpisodeContinuationRecorder()
        let backup = String(repeating: "b", count: 40)
        var resolver = service(recorder, sources: [source(hash), source(backup, cached: false)])
        resolver.discoverCache = { hashes, _ in
            await recorder.checked(hashes)
            #expect(await recorder.resolutions == [hash])
            return [backup: (.cached(fileId: nil, fileName: nil, fileSize: nil), .torBox)]
        }
        resolver.resolveSource = { source, _ in
            await recorder.resolved(source.infoHash)
            if source.infoHash == hash { throw URLError(.cannotConnectToHost) }
            #expect(source.cachedOnService == DebridServiceType.torBox.rawValue)
            return stream()
        }
        _ = try await resolver.resolve(next: next, preferences: .init())
        #expect(await recorder.cacheBatches == [[backup]])
        #expect(await recorder.resolutions == [hash, backup])
    }

    @Test func localCacheEnrichmentDoesNotReassignServerAuthority() async throws {
        let recorder = EpisodeContinuationRecorder()
        let local = source(hash, cached: false)
        var server = source(String(repeating: "b", count: 40), cached: false); server.resolutionAuthority = .yawfStream
        var resolver = service(recorder, sources: [server, local])
        resolver.discoverCache = { hashes, _ in
            await recorder.checked(hashes)
            return [hash: (.cached(fileId: nil, fileName: nil, fileSize: nil), .realDebrid)]
        }
        _ = try await resolver.resolve(next: next, preferences: .init())
        #expect(await recorder.cacheBatches == [[hash]])
        #expect(await recorder.resolutions == [hash])
    }

    @Test func cacheEnrichmentAndResolutionUseTheSameCanonicalHash() async throws {
        let recorder = EpisodeContinuationRecorder()
        var resolver = service(recorder, sources: [source(" \n" + hash.uppercased() + "\t", cached: false)])
        resolver.discoverCache = { hashes, _ in
            await recorder.checked(hashes)
            return [hash: (.cached(fileId: nil, fileName: nil, fileSize: nil), .realDebrid)]
        }
        _ = try await resolver.resolve(next: next, preferences: .init())
        #expect(await recorder.cacheBatches == [[hash]])
        #expect(await recorder.resolutions == [hash])
    }

    @Test func equivalentProviderHashSpellingsOnlyResolveOnce() async {
        let recorder = EpisodeContinuationRecorder()
        var resolver = service(recorder, sources: [source(hash), source(hash.uppercased()), source(" " + hash + "\n")])
        resolver.resolveSource = { source, _ in
            await recorder.resolved(source.infoHash)
            throw URLError(.cannotConnectToHost)
        }
        await #expect(throws: URLError.self) { try await resolver.resolve(next: next, preferences: .init()) }
        #expect(await recorder.resolutions == [hash])
    }

    @Test func invalidResolvedSourceFallsThroughWithoutChangingDestinationPolicy() async throws {
        let recorder = EpisodeContinuationRecorder()
        let secondHash = String(repeating: "b", count: 40)
        var resolver = service(recorder, sources: [source(hash), source(secondHash)])
        resolver.resolveSource = { source, _ in
            await recorder.resolved(source.infoHash)
            let count = await recorder.resolutions.count
            return count == 1 ? Fixtures.stream(url: "http://127.0.0.1/forbidden") : stream()
        }
        let result = try await resolver.resolve(next: next, preferences: .init())
        #expect(result.fileName == "next.mp4")
        #expect(await recorder.resolutions.count == 2)
    }

    @Test func lateBackendResultAfterCancellationCannotCommit() async throws {
        let recorder = EpisodeContinuationRecorder(), gate = EpisodeContinuationGate()
        var resolver = service(recorder, sources: [source(hash)])
        resolver.resolveSource = { _, _ in await gate.wait(); return stream() }
        let transaction = resolver
        let task = Task { try await transaction.resolve(next: next, preferences: .init()) }
        for _ in 0..<100 where !(await gate.entered) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await gate.entered)
        task.cancel(); await gate.release()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test @MainActor func progressiveCacheHitReturnsAndCancelsSearchBeforeSlowIndexerReleases() async throws {
        let recorder = EpisodeContinuationRecorder(), heldSearch = EpisodeContinuationGate()
        let early = source(hash, cached: false)
        let continuation = PlayerEpisodeContinuation(discover: { episode, publish in
            #expect(episode == next)
            await publish([early])
            await withTaskCancellationHandler {
                await heldSearch.wait()
            } onCancel: {
                Task { await recorder.cancelled("search") }
            }
            return [early]
        }, checkCache: { hashes in
            await recorder.checked(hashes)
            return [early.infoHash: (.cached(fileId: nil, fileName: nil, fileSize: nil), .torBox)]
        }, resolveSource: { found, episode in
            #expect(episode == next)
            #expect(found.cachedOnService == DebridServiceType.torBox.rawValue)
            await recorder.resolved(found.infoHash)
            return stream()
        })
        var accepted: StreamInfo?
        let play = Task { accepted = try await continuation.resolve(next: next, preferences: .init()) }
        #expect(await waitUntil { await heldSearch.entered })
        #expect(await waitUntil { accepted != nil })
        #expect(await waitUntil { await recorder.cancellations.contains("search") })
        #expect(await recorder.resolutions == [early.infoHash])
        await heldSearch.release()
        try await play.value
        #expect(await recorder.cacheBatches == [[early.infoHash]])
    }

    @Test @MainActor func newReadyServerResultBypassesHeldProbeAndCancelsItsWork() async throws {
        let recorder = EpisodeContinuationRecorder(), heldProbe = EpisodeContinuationGate()
        let serverBatch = EpisodeContinuationGate(), heldSearch = EpisodeContinuationGate()
        let local = source(hash, cached: false)
        var ready = source(hash, cached: true)
        ready.resolutionAuthority = .yawfStream
        let remote = ready
        let continuation = PlayerEpisodeContinuation(discover: { _, publish in
            await publish([local])
            await serverBatch.wait()
            await publish([remote])
            await heldSearch.wait()
            return [local, remote]
        }, checkCache: { hashes in
            await recorder.checked(hashes)
            await withTaskCancellationHandler {
                await heldProbe.wait()
            } onCancel: {
                Task { await recorder.cancelled("probe") }
            }
            return [local.infoHash: (.cached(fileId: nil, fileName: nil, fileSize: nil), .realDebrid)]
        }, resolveSource: { found, _ in
            #expect(found.resolutionAuthority == .yawfStream)
            #expect(found.cachedOnService == remote.cachedOnService)
            await recorder.resolved(found.resolutionAuthority.rawValue)
            return stream("server.mp4")
        })
        var accepted: StreamInfo?
        let play = Task { accepted = try await continuation.resolve(next: next, preferences: .init()) }
        #expect(await waitUntil { await heldProbe.entered })
        await serverBatch.release()
        #expect(await waitUntil { accepted?.fileName == "server.mp4" })
        #expect(await waitUntil { await recorder.cancellations.contains("probe") })
        await heldProbe.release()
        await heldSearch.release()
        try await play.value
        #expect(await recorder.resolutions == [StreamResolutionAuthority.yawfStream.rawValue])
    }

    @Test(arguments: [false, true])
    @MainActor func laterCacheHitDoesNotWaitForAnUnrelatedHeldBatch(progressive: Bool) async throws {
        let recorder = EpisodeContinuationRecorder()
        let heldProbe = EpisodeContinuationGate(), heldSearch = EpisodeContinuationGate()
        let publishLater = EpisodeContinuationGate(), finishLaterProbe = EpisodeContinuationGate()
        let early = source(hash, cached: false)
        let later = source(String(repeating: "b", count: 40), cached: false)
        let continuation = PlayerEpisodeContinuation(discover: { _, publish in
            await publish([early])
            await publishLater.wait()
            await publish([later])
            await heldSearch.wait()
            return [early, later]
        }, discoverCache: { hashes, publish in
            await recorder.checked(hashes)
            if hashes == [early.infoHash] {
                await withTaskCancellationHandler {
                    await heldProbe.wait()
                } onCancel: {
                    Task { await recorder.cancelled("first-cache-batch") }
                }
                return [early.infoHash: (.cached(fileId: nil, fileName: nil, fileSize: nil), .realDebrid)]
            }
            #expect(hashes == [later.infoHash])
            let hit: PlaybackSourceCacheResults = [
                later.infoHash: (.cached(fileId: nil, fileName: nil, fileSize: nil), .torBox)
            ]
            if progressive {
                await publish(hit)
                await finishLaterProbe.wait()
            }
            return hit
        }, resolveSource: { row, episode in
            #expect(episode == next)
            #expect(row.cachedOnService == DebridServiceType.torBox.rawValue)
            await recorder.resolved(row.infoHash)
            return stream("later-cache-hit.mp4")
        })
        var accepted: StreamInfo?
        let play = Task {
            accepted = try await continuation.resolve(next: next, preferences: .init(), playbackMode: .apple,
                requiresAppleExpanded: true, deadline: .now + .seconds(5))
        }
        defer {
            play.cancel()
            Task {
                await publishLater.release()
                await heldProbe.release()
                await heldSearch.release()
                await finishLaterProbe.release()
            }
        }
        try #require(await waitUntil { await heldProbe.entered })
        await publishLater.release()
        try #require(await waitUntil(iterations: 190) { accepted?.fileName == "later-cache-hit.mp4" })
        #expect(await !heldProbe.hasReleased)
        #expect(await !heldSearch.hasReleased)
        #expect(await !finishLaterProbe.hasReleased)
        #expect(await recorder.cacheBatches == [[early.infoHash], [later.infoHash]])
        #expect(await waitUntil { await recorder.cancellations.contains("first-cache-batch") })
        await heldProbe.release()
        await heldSearch.release()
        await finishLaterProbe.release()
        try await play.value
        #expect(await recorder.resolutions == [later.infoHash])
    }

    @Test func progressiveBatchesShareCanonicalAttemptIdentityAndOneAttemptBudget() async {
        let recorder = EpisodeContinuationRecorder()
        let expired = source(hash)
        var duplicate = source(hash.uppercased())
        duplicate.indexerName = "Different indexer"
        let other = ["b", "c", "d"].map { source(String(repeating: $0, count: 40)) }
        let second = [duplicate] + other
        let continuation = PlayerEpisodeContinuation(discover: { _, publish in
            await publish([expired])
            await publish(second)
            return [expired] + second
        }, checkCache: { hashes in
            await recorder.checked(hashes)
            return [:]
        }, resolveSource: { source, _ in
            await recorder.resolved(source.infoHash)
            throw URLError(.resourceUnavailable)
        })
        await #expect(throws: URLError.self) { try await continuation.resolve(next: next, preferences: .init()) }
        #expect(await recorder.resolutions == [hash, other[0].infoHash, other[1].infoHash])
        #expect(await recorder.cacheBatches.isEmpty)
    }

    @Test @MainActor func cacheHedgeKeepsTwoActiveBatchesAndOneHashBudget() async throws {
        let recorder = EpisodeContinuationRecorder()
        let first = EpisodeContinuationGate(), second = EpisodeContinuationGate()
        let rows = (1...60).map { source(String(format: "%040x", $0), cached: false) }
        let chosenHash = rows[40].infoHash
        let continuation = PlayerEpisodeContinuation(search: { _ in rows }, checkCache: { hashes in
            await recorder.checked(hashes)
            if hashes.contains(rows[0].infoHash) {
                await first.wait()
                return [:]
            }
            if hashes.contains(rows[20].infoHash) {
                await second.wait()
                return [:]
            }
            #expect(await second.hasReleased)
            #expect(hashes.contains(chosenHash))
            return [chosenHash: (.cached(fileId: nil, fileName: nil, fileSize: nil), .torBox)]
        }, resolveSource: { row, _ in
            await recorder.resolved(row.infoHash)
            return stream("third-batch.mp4")
        })
        let play = Task {
            try await continuation.resolve(next: next, preferences: .init(), deadline: .now + .seconds(6))
        }
        defer { play.cancel(); Task { await first.release(); await second.release() } }
        try #require(await waitUntil(iterations: 190) { await first.entered })
        try #require(await waitUntil(iterations: 190) { await second.entered })
        #expect(!(await waitUntil(iterations: 80) { await recorder.cacheBatches.count > 2 }))
        #expect(await recorder.resolutions.isEmpty)
        await second.release()
        #expect(try await play.value.fileName == "third-batch.mp4")
        #expect(await !first.hasReleased)
        let batches = await recorder.cacheBatches
        #expect(batches.map(\.count) == [20, 20, 20])
        #expect(Set(batches.flatMap { $0 }).count == 60)
        #expect(await recorder.resolutions == [chosenHash])
    }

    @Test func progressiveCatalogKeepsASingleSixtyHashProbeBudget() async {
        let recorder = EpisodeContinuationRecorder()
        let rows = (1...95).map { source(String(format: "%040x", $0), cached: false) }
        let continuation = PlayerEpisodeContinuation(discover: { _, publish in
            await publish(Array(rows.prefix(40)))
            await publish(Array(rows.suffix(55)))
            return rows
        }, checkCache: { hashes in
            await recorder.checked(hashes)
            return [:]
        }, resolveSource: { _, _ in
            Issue.record("An unverified candidate cannot be resolved")
            return stream()
        })
        await #expect(throws: PlayerEpisodeContinuationError.self) {
            try await continuation.resolve(next: next, preferences: .init())
        }
        let batches = await recorder.cacheBatches
        #expect(batches.map(\.count) == [20, 20, 20])
        #expect(Set(batches.flatMap { $0 }).count == 60)
    }

    @Test @MainActor func cancellingDiscoveryReturnsBeforeQuietBackendAndRejectsItsLateBatch() async throws {
        let recorder = EpisodeContinuationRecorder(), gate = EpisodeContinuationGate()
        let row = source(hash)
        let continuation = PlayerEpisodeContinuation(discover: { _, publish in
            await withTaskCancellationHandler {
                await gate.wait()
            } onCancel: {
                Task { await recorder.cancelled("search") }
            }
            await publish([row])
            return [row]
        }, checkCache: { hashes in
            await recorder.checked(hashes)
            return [:]
        }, resolveSource: { source, _ in
            await recorder.resolved(source.infoHash)
            return stream()
        })
        var cancelled = false
        let play = Task {
            do { _ = try await continuation.resolve(next: next, preferences: .init()) }
            catch is CancellationError { cancelled = true }
        }
        #expect(await waitUntil { await gate.entered })
        play.cancel()
        #expect(await waitUntil { cancelled })
        #expect(await waitUntil { await recorder.cancellations.contains("search") })
        await gate.release()
        try await play.value
        #expect(await recorder.resolutions.isEmpty)
        #expect(await recorder.cacheBatches.isEmpty)
    }

    @MainActor private func waitUntil(iterations: Int = 120, _ predicate: () async -> Bool) async -> Bool {
        for _ in 0..<iterations {
            if await predicate() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    @Test @MainActor func sceneRetainsNewEpisodeButRejectsClosingAndDifferentSessions() {
        let app = AppState()
        let original = PlayerSessionRequest(stream: stream("old.mp4"), mediaTitle: "Series title", mediaId: "tt123", episodeId: "s1e1")
        app.activePlayerSession = original
        let revision = app.playerSessionContentRevision
        let continuedStream = stream()
        let coordinate = EpisodePlaybackCoordinate(season: 1, episode: 2)!
        #expect(app.retainContinuedPlayerEpisode(sessionID: UUID(), episode: next, stream: continuedStream) == false)
        #expect(app.retainContinuedPlayerEpisode(sessionID: original.id, episode: next, stream: continuedStream))
        #expect(app.activePlayerSession?.id == original.id)
        #expect(app.activePlayerSession?.mediaTitle == "Series title")
        #expect(app.activePlayerSession?.episodeId == next.episodeId)
        #expect(app.activePlayerSession?.episodeDisplayTitle == next.title)
        #expect(app.activePlayerSession?.nextEpisode == nil)
        #expect(app.activePlayerSession?.pendingNextEpisodeLookup == coordinate)
        #expect(!app.retainPlayerEpisodeSuccessor(sessionID: original.id, episodeID: original.episodeId!,
            requested: coordinate, successor: following))
        #expect(!app.retainPlayerEpisodeSuccessor(sessionID: UUID(), episodeID: next.episodeId,
            requested: coordinate, successor: following))
        #expect(app.retainPlayerEpisodeSuccessor(sessionID: original.id, episodeID: next.episodeId,
            requested: coordinate, successor: following))
        #expect(app.activePlayerSession?.nextEpisode == following && app.activePlayerSession?.pendingNextEpisodeLookup == nil)
        #expect(app.playerSessionContentRevision == revision + 1)
        #expect(app.retainContinuedPlayerEpisode(sessionID: original.id, episode: following, stream: continuedStream))
        #expect(!app.retainPlayerEpisodeSuccessor(sessionID: original.id, episodeID: next.episodeId,
            requested: coordinate, successor: following))
        app.beginClosingPlayerSession(original.id)
        #expect(!app.retainPlayerEpisodeSuccessor(sessionID: original.id, episodeID: following.episodeId,
            requested: EpisodePlaybackCoordinate(season: 1, episode: 3)!, successor: nil))
        #expect(!app.retainContinuedPlayerEpisode(sessionID: original.id, episode: next, stream: continuedStream))
    }
}
