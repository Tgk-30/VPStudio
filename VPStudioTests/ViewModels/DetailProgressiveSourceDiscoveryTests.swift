import Foundation
import GRDB
import Synchronization
import Testing
#if os(visionOS)
import SwiftUI
#endif
@testable import VPStudio

@Suite("Progressive source discovery buffer")
struct DetailSourceDiscoveryBufferTests {
    @Test func partialAndFinalRowsShareCanonicalCacheOutcomeWithoutCrossingAuthority() {
        let hash = String(repeating: "a", count: 40)
        let early = Fixtures.torrent(hash: hash.uppercased(), title: "Early copy")
        var server = early
        server.resolutionAuthority = .yawfStream
        let final = Fixtures.torrent(hash: hash, title: "Final copy")
        let next = Fixtures.torrent(hash: String(repeating: "b", count: 40), title: "Other copy")
        var state = DetailSourceDiscoveryBuffer()
        state.receive([early, server, final], filters: .default)
        #expect(state.nextCacheBatch(limit: 20) == [hash])
        state.applyCache([hash: (.cached(fileId: nil, fileName: nil, fileSize: nil), .torBox)])
        #expect(state.partialRows.map(\.cacheAvailability) == [.cached, .unknown, .cached])
        let published = state.finishSearch(with: [next, final, server], filters: .default)
        #expect(published.map(\.title) == ["Other copy", "Final copy", "Early copy"])
        #expect(published.map(\.cachedOnService) == [nil, DebridServiceType.torBox.rawValue, nil])
        #expect(state.partialRows.isEmpty)
        #expect(state.nextCacheBatch(limit: 20) == [next.infoHash])
        #expect(state.nextCacheBatch(limit: 20).isEmpty)
    }

    @Test func readySourcesAndConfirmedDownloadsDoNotNeedAnotherProbe() {
        let ready = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Ready", cached: true)
        var download = Fixtures.torrent(hash: String(repeating: "b", count: 40), title: "Download")
        download.cacheAvailability = .notCached
        var direct = Fixtures.torrent(hash: String(repeating: "c", count: 40), title: "Direct")
        direct.directStreamURL = "https://8.8.8.8/direct.mp4"
        var state = DetailSourceDiscoveryBuffer()
        state.receive([ready, download, direct], filters: .default)
        #expect(state.nextCacheBatch(limit: 20).isEmpty)
        #expect(state.partialRows.map(\.isInstantPlaybackCandidate) == [true, false, true])
    }

    @Test func withdrawnReadyClaimSurvivesOldBatchReplayAndFinalCatalogUntilRechecked() throws {
        let hash = String(repeating: "d", count: 40)
        let unchecked = Fixtures.torrent(hash: hash, title: "Local release")
        let hit: PlaybackSourceCacheResults = [hash: (.cached(fileId: nil, fileName: nil, fileSize: nil), .torBox)]
        var server = Fixtures.torrent(hash: hash, title: "Server release", cached: true)
        server.resolutionAuthority = .yawfStream
        server.cachedOnService = DebridServiceType.torBox.rawValue
        var state = DetailSourceDiscoveryBuffer()
        state.receive([unchecked, server], filters: .default)
        #expect(state.nextCacheBatch(limit: 20) == [hash])
        state.applyCache(hit)
        let ready = try #require(state.partialRows.first)
        let claim = try #require(PlaybackSourceReadyClaim(ready))

        state.withdrawReadyClaim(claim, localCacheKey: hash)
        #expect(state.applyCache(hit).results.isEmpty)
        #expect(state.partialRows.map(\.cacheAvailability) == [.unknown, .cached])
        #expect(state.unverifiedCacheKeys(in: [hash]) == [hash])
        state.completeCacheBatch([hash])
        // The completed indexer batch still contains the old ready row.
        #expect(state.finishSearch(with: [ready, server], filters: .default).map(\.cacheAvailability) == [.unknown, .cached])
        #expect(state.nextCacheBatch(limit: 20).isEmpty)

        for _ in 0..<2 {
            state.retryUnverifiedCacheKeys([hash])
            #expect(state.nextCacheBatch(limit: 20) == [hash])
            #expect(state.applyCache(hit).results.keys.contains(hash))
            state.completeCacheBatch([hash])
            #expect(state.finishSearch(with: [ready, server], filters: .default).map(\.cacheAvailability) == [.cached, .cached])
            state.withdrawReadyClaim(claim, localCacheKey: hash)
            #expect(state.finishSearch(with: [ready, server], filters: .default).map(\.cacheAvailability) == [.unknown, .cached])
        }
    }

    @Test(arguments: [true, false])
    func aReadinessRefusalOnlyRetiresChecksAlreadyIssued(issued: Bool) throws {
        let hash = String(repeating: "e", count: 40)
        let unchecked = Fixtures.torrent(hash: hash, title: "Unchecked")
        var indexed = Fixtures.torrent(hash: hash, title: "Indexer says ready", cached: true)
        indexed.cachedOnService = DebridServiceType.torBox.rawValue
        var server = indexed
        server.resolutionAuthority = .yawfStream
        let claim = try #require(PlaybackSourceReadyClaim(indexed))
        let hit: PlaybackSourceCacheResults = [hash: (.cached(fileId: nil, fileName: nil, fileSize: nil), .torBox)]
        var state = DetailSourceDiscoveryBuffer()
        state.receive([unchecked], filters: .default)
        if issued { #expect(state.nextCacheBatch(limit: 20) == [hash]) }
        state.receive([indexed, server], filters: .default)
        state.withdrawReadyClaim(claim, localCacheKey: hash)
        if !issued { #expect(state.nextCacheBatch(limit: 20) == [hash]) }

        #expect(state.applyCache(hit).results.isEmpty == issued)
        #expect(state.partialRows.map(\.cacheAvailability) ==
            (issued ? [.unknown, .unknown, .cached] : [.cached, .cached, .cached]))
        #expect(state.unverifiedCacheKeys(in: [hash]) == (issued ? [hash] : []))
        if issued {
            let alternate: PlaybackSourceCacheResults = [
                hash: (.cached(fileId: nil, fileName: nil, fileSize: nil), .realDebrid)
            ]
            #expect(state.applyCache(alternate).results[hash]?.1 == .realDebrid)
            #expect(state.applyCache(hit).results.isEmpty)
        }
        state.completeCacheBatch([hash])
        let final = state.finishSearch(with: [indexed, server], filters: .default)
        #expect(final.map(\.cachedOnService) ==
            [(issued ? DebridServiceType.realDebrid : .torBox).rawValue, DebridServiceType.torBox.rawValue])
    }

    @Test func missingOrUnknownReportsAreRetryableButCannotUndoAnEarlyCacheHit() {
        let hit = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Early hit")
        let missed = Fixtures.torrent(hash: String(repeating: "b", count: 40), title: "Missing report")
        var state = DetailSourceDiscoveryBuffer()
        state.receive([hit, missed], filters: .default)
        let batch = state.nextCacheBatch(limit: 20)
        state.applyCache([hit.infoHash: (.cached(fileId: nil, fileName: nil, fileSize: nil), .torBox)])
        state.applyCache([hit.infoHash: (.unknown, .realDebrid)])
        #expect(state.unverifiedCacheKeys(in: batch) == [missed.infoHash])
        #expect(state.finishSearch(with: [hit, missed], filters: .default).map(\.cacheAvailability) == [.cached, .unknown])
        state.retryUnverifiedCacheKeys(batch)
        #expect(state.nextCacheBatch(limit: 20) == [missed.infoHash])
        state.applyCache([missed.infoHash: (.notCached, .torBox)])
        #expect(state.unverifiedCacheKeys(in: batch).isEmpty)
    }

    @Test func provisionalReadyRowsKeepDeliveryOrderAndIgnoreNonPlayableCacheReplies() throws {
        let hash = String(repeating: "a", count: 40)
        let other = String(repeating: "b", count: 40)
        let early = Fixtures.torrent(hash: hash.uppercased(), title: "Early")
        let miss = Fixtures.torrent(hash: other, title: "Unconfirmed")
        var server = Fixtures.torrent(hash: hash, title: "Server")
        server.resolutionAuthority = .yawfStream
        var direct = Fixtures.torrent(hash: hash, title: "Direct")
        direct.directStreamURL = "https://8.8.8.8/direct.mp4"
        var state = DetailSourceDiscoveryBuffer()
        let initiallyReady = state.receive([early, miss, server], filters: .default)
        let foundDirect = state.receive([direct], filters: .default)
        #expect(!initiallyReady)
        #expect(foundDirect)
        #expect(state.readyRows.map(\.title) == ["Direct"])
        #expect(state.nextCacheBatch(limit: 20) == [hash, other])
        #expect(!state.applyCache([other: (.notCached, .torBox)]).hasNewReadyRows)
        let hit: PlaybackSourceCacheResults = [hash: (.cached(fileId: nil, fileName: nil, fileSize: nil), .torBox)]
        #expect(state.applyCache(hit).hasNewReadyRows)
        #expect(!state.applyCache(hit).hasNewReadyRows)
        #expect(state.readyRows.map(\.title) == ["Early", "Direct"])
        #expect(state.partialRows.map(\.cacheAvailability) == [.cached, .notCached, .unknown, .unknown])
        let claim = try #require(state.readyRows.first.flatMap(PlaybackSourceReadyClaim.init))
        state.withdrawReadyClaim(claim, localCacheKey: hash)
        #expect(state.readyRows.map(\.title) == ["Direct"])
        #expect(!state.applyCache(hit).hasNewReadyRows)
        let newProvider: PlaybackSourceCacheResults = [hash: (.cached(fileId: nil, fileName: nil, fileSize: nil), .realDebrid)]
        #expect(state.applyCache(newProvider).hasNewReadyRows)
        #expect(state.readyRows.map(\.title) == ["Early", "Direct"])
        let published = state.finishSearch(with: [miss, server, early, direct], filters: .default)
        #expect(state.readyRows.isEmpty)
        #expect(published.map(\.cacheAvailability) == [.notCached, .unknown, .cached, .unknown])
    }

    @MainActor @Test func finishedPickerReindexesReplacementsAndUpdatesOnlyMatchingLocalAliases() {
        let hash = String(repeating: "a", count: 40)
        let other = Fixtures.torrent(hash: String(repeating: "b", count: 40), title: "Other")
        let local = Fixtures.torrent(hash: hash, title: "Local")
        var alias = Fixtures.torrent(hash: hash.uppercased(), title: "Alias")
        alias.indexerName = "Other indexer"
        var server = local
        server.title = "Server"
        server.resolutionAuthority = .yawfStream
        let hit: PlaybackSourceCacheResults = [hash: (.cached(fileId: nil, fileName: nil, fileSize: nil), .torBox)]
        let state = TorrentSearchState()
        state.setSearchResults([local], initialBatchSize: 5)
        state.setSearchResults([other, server, alias, local], initialBatchSize: 5)
        state.updateCacheStatus(hit)
        let ready = state.allResultsSnapshot.filter(\.isInstantPlaybackCandidate)
        #expect(Set(ready.map(\.title)) == ["Alias", "Local"])
        #expect(ready.allSatisfy { $0.cachedOnService == DebridServiceType.torBox.rawValue })
        state.invalidateForEpisodeChange()
        state.results = [other]
        state.updateCacheStatus(hit)
        #expect(state.allResultsSnapshot == [other])
    }

    @Test func changingLimitsWithdrawsOnlyUnsentChecksAndKeepsExplicitRetries() {
        let inFlight = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "First 4K", quality: .uhd4k)
        let waiting = Fixtures.torrent(hash: String(repeating: "b", count: 40), title: "Second 4K", quality: .uhd4k)
        let retry = Fixtures.torrent(hash: String(repeating: "c", count: 40), title: "Retry 720p", quality: .hd720p)
        var state = DetailSourceDiscoveryBuffer()
        state.retryUnverifiedCacheKeys([retry.infoHash])
        state.receive([inFlight, waiting], filters: .default)
        #expect(state.nextCacheBatch(limit: 2) == [retry.infoHash, inFlight.infoHash])
        state.completeCacheBatch([retry.infoHash])
        state.updateEligibleSources([retry], excluding: [retry.infoHash])
        #expect(state.outstandingCacheKeys == [inFlight.infoHash])
        #expect(state.nextCacheBatch(limit: 20).isEmpty)
        state.updateEligibleSources([inFlight, waiting, retry], excluding: [retry.infoHash])
        #expect(state.nextCacheBatch(limit: 20) == [waiting.infoHash])
        state.completeCacheBatch([inFlight.infoHash, waiting.infoHash])

        state.retryUnverifiedCacheKeys([retry.infoHash])
        state.updateEligibleSources([retry], excluding: [retry.infoHash])
        #expect(state.nextCacheBatch(limit: 20) == [retry.infoHash])
    }

    @Test @MainActor func previewDeduplicatesCapsAndNeverOverwritesACompletedCatalog() {
        let hash = String(repeating: "a", count: 40)
        let ready = Fixtures.torrent(hash: hash, title: "First", cached: true)
        let duplicate = Fixtures.torrent(hash: hash.uppercased(), title: "Repeated", cached: true)
        let other = Fixtures.torrent(hash: String(repeating: "b", count: 40), title: "Second", cached: true)
        let overflow = Fixtures.torrent(hash: String(repeating: "c", count: 40), title: "Beyond the cap", cached: true)
        let state = TorrentSearchState()
        state.showReadySearchPreview([ready, duplicate], limit: 2)
        #expect(state.results.map(\.title) == ["First"])
        state.showReadySearchPreview([other, duplicate, ready, overflow], limit: 2)
        #expect(state.results.map(\.title) == ["First", "Second"])
        #expect(!state.didSearch)

        state.discardReadySearchPreview()
        #expect(state.results.isEmpty)

        state.setSearchResults([other], initialBatchSize: 10)
        state.markCompletedSearch(episodeId: "episode", contextKey: "context")
        state.showReadySearchPreview([ready], limit: 10)
        state.discardReadySearchPreview()
        #expect(state.results == [other])
        #expect(state.lastSearchEpisodeId == "episode")
    }
}

@Suite("Detail spends the first ready source", .serialized)
struct DetailProgressiveSourceDiscoveryTests {
    #if os(visionOS)
    @Test(arguments: [true, false]) @MainActor
    func anEpisodeKeepsBothUnissuedAlternatesUntilAUsableOpening(_ queued: Bool) async throws {
        let mediaID = "tt2345612"
        let episode = Episode(id: "episode-six", mediaId: mediaID, seasonNumber: 2, episodeNumber: 6)
        let next = PlayerSessionRequest.NextEpisodeCandidate(episode: episode)
        let rows = (1...3).map { i in
            var row = Fixtures.torrent(hash: String(format: "%040x", i), title: "Fixture S02E06 - \(i)", seeders: 50 - i)
            row.directStreamURL = "https://8.8.8.8/Fixture.S02E06.copy\(i).mp4"
            return row
        }
        let gate = DiscoveryHold()
        let first = DiscoveryIndexer(name: "Fast", rows: rows)
        let second = DiscoveryIndexer(name: "Slow", rows: [], gate: gate)
        defer { Task { await gate.release() } }
        let database = try DatabaseManager(inMemoryNamed: "next-copies-\(UUID().uuidString)")
        try await database.migrate()
        let secrets = TestSecretStore()
        let settings = SettingsManager(database: database, secretStore: secrets)
        try await settings.setString(key: SettingsKeys.playerPlaybackMode, value: PlayerPlaybackMode.apple.rawValue)
        let indexer = IndexerManager(database: database, secretStore: secrets, indexers: [first, second], hasInitialized: true)
        let app = AppState(database: database, secretStore: secrets, settingsManager: settings, indexerManager: indexer)
        let original = PlayerSessionRequest(stream: Fixtures.stream(fileName: "Fixture.S02E05.mp4"),
            mediaTitle: "Fixture", mediaId: mediaID, imdbId: mediaID, episodeId: "s2e5", nextEpisode: next)
        app.beginEmbeddedPlayerSession(original)
        let stream: StreamInfo
        let resume: PlayerEpisodeResumeHandoff?
        var choices: PlayerEpisodeOpeningChoices?
        if queued {
            (stream, resume) = try await app.continueQueuedPlayerEpisode(next: next, mediaId: mediaID,
                imdbId: mediaID, tmdbId: nil, title: "Fixture", scope: .standard, onOpeningChoices: { choices = $0 })
        } else {
            (stream, resume) = try await app.resolveCatalogPlayerEpisode(next: next, mediaId: mediaID,
                imdbId: mediaID, tmdbId: nil, title: "Fixture", shownHistory: nil, choice: .resume,
                scope: .standard, presentation: .windowed, onOpeningChoices: { choices = $0 })
        }
        #expect(resume == nil)
        #expect(await gate.entered)
        #expect(app.activePlayerSession?.episodeId == "s2e5")
        let retained = app.retainContinuedPlayerEpisode(sessionID: original.id, episode: next, stream: stream,
            resume: resume, openingChoices: choices)
        try #require(retained)
        let live = try #require(app.activePlayerSession)
        #expect(live.episodeId == episode.id && live.availableStreams.count == 1)
        #expect(live.stream.fileName.contains("S02E06"))
        #expect(await first.searchCount == 1)
        let reserve = try #require(live.openingReserve)
        try #require(reserve.remainingCount == 2)
        let encoded = try JSONEncoder().encode(live)
        let restored = try JSONDecoder().decode(PlayerSessionRequest.self, from: encoded)
        #expect(restored.openingReserve == nil && restored.availableStreams.isEmpty)
        let direct = DiscoveryDebrid(cached: "")
        let model = try await makeModel(local: [], debrid: direct, playbackMode: .apple)
        defer { model.cancelInFlightWork() }
        var current = stream
        var seen: Set<URL> = [current.streamURL]
        for remaining in [1, 0] {
            var failure = PlayerStartupRecoveryGate()
            let id = UUID()
            let scope = PlayerStartupRecoveryScope(sourceID: current.id, episodeID: episode.id, sourceRevision: UUID(),
                dataGeneration: app.dataMutationGeneration)
            let started = failure.beginOpening(id, in: scope, requested: true, hasProgress: false, position: 0)
            try #require(started)
            func owns() -> Bool {
                failure.owns(id, in: scope) && reserve.owns(current,
                    target: app.inSessionSourceTarget(sessionID: original.id, episodeID: episode.id),
                    generation: app.dataMutationGeneration)
            }
            try #require(owns())
            await reserve.recover(using: model, ownsOpening: owns) { choice in
                try await PlayerSourceChoicePolicy.confirmWindowedCommit(choice.stream, expectedMode: .apple, scope: .standard,
                    release: choice.release, ownsChoice: owns, read: { try await settings.windowedSourceCommitSettings(includingLimits: $0) })
                let plan = try #require(PlayerViewStatePolicy.streamTransitionPlan(from: current, to: choice.stream))
                current = plan.stream
                #expect(current.fileName.contains("S02E06"))
                failure.retire(id)
                seen.insert(current.streamURL)
            }
            #expect(failure.pending == nil && reserve.remainingCount == remaining)
        }
        #expect(seen == Set(rows.compactMap { $0.directStreamInfo?.streamURL }))
        #expect(await first.searchCount == 1)
        #expect(await second.searchCount == 1)
        #expect(await direct.resolved.isEmpty)
    }

    enum ReserveFallback: CaseIterable { case direct, directBeyondTwoClaims, progressiveMP4, cached }

    @Test(arguments: ReserveFallback.allCases)
    @MainActor func stalledReadyLinkCannotStrandTheOtherOpeningChoice(_ fallback: ReserveFallback) async throws {
        let progressive = fallback == .progressiveMP4
        let original: VideoCodec = progressive ? .h265 : .h264
        let first = Fixtures.stream(url: "https://8.8.8.8/first", codec: original, fileName: "Fixture.mkv")
        let target = try #require(PlayerInSessionSourceTarget(session: .init(stream: first,
            mediaTitle: "Fixture", mediaId: "movie-1"), episodeID: nil))
        let primary = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "First", codec: original, cached: true)
        let held = Fixtures.torrent(hash: String(repeating: "b", count: 40), title: "Slow", codec: original, cached: true)
        let cached = Fixtures.torrent(hash: String(repeating: "c", count: 40), title: "Cached", codec: original, cached: true)
        let direct = TorrentResult.fromSearch(infoHash: String(repeating: "d", count: 40),
            title: "Direct 1080p H.264 AAC WEB-DL", sizeBytes: 2_000, seeders: 10, leechers: 0,
            indexerName: "TestIndexer", directStreamURL: "https://8.8.8.8/opaque", directStreamFileName: "direct.mp4")
        #expect(direct.directStreamInfo?.fileName == "direct.mp4")
        let rows = switch fallback {
        case .direct: [held, direct]
        case .directBeyondTwoClaims, .progressiveMP4: [held, cached, direct]
        case .cached: [held, cached]
        }
        let reserve = try #require(PlayerOpeningReserve(target: target, generation: 0, primary: first,
            release: primary, rows: rows, search: TorrentSearchState()))
        let block = DiscoveryHold()
        let resolver = DiscoveryDebrid(cached: "", fileNames: progressive ? [cached.infoHash: "unusable.wmv"] : [:],
            linkGates: [held.infoHash: block])
        let (model, settings) = try await makeModelWithSettings(local: [], debrid: resolver, playbackMode: .apple)
        defer { model.cancelInFlightWork() }
        var accepted: [StreamInfo] = []
        let started = ContinuousClock.now
        await reserve.recover(using: model, ownsOpening: { reserve.owns(first, target: target, generation: 0) }) { choice in
            try await PlayerSourceChoicePolicy.confirmWindowedCommit(choice.stream, expectedMode: .apple,
                scope: .standard, release: choice.release, ownsChoice: { true },
                read: { try await settings.windowedSourceCommitSettings(includingLimits: $0) })
            accepted.append(choice.stream)
        }
        let elapsed = started.duration(to: .now)
        let heldAtCommit = await block.entered
        await block.release()
        let resolved = await resolver.resolved
        let cancelled = await eventually { await resolver.cancelledLookups == [held.infoHash] }
        print("QA_READY_RESCUE case=\(fallback) held=\(heldAtCommit) elapsed=\(elapsed) links=\(resolved.count) accepted=\(accepted.count) remaining=\(reserve.remainingCount) cancelled=\(cancelled)")
        #expect(heldAtCommit && cancelled)
        #expect(accepted.map(\.fileName) == [fallback == .cached ? "resolved.mp4" : "direct.mp4"])
        #expect(resolved == (fallback == .cached ? [held.infoHash, cached.infoHash] : [held.infoHash]))
        #expect(reserve.remainingCount == 0)
        #expect(await resolver.probes.isEmpty)
    }

    @Test(arguments: [false, true])
    @MainActor func quickReadyAnswerLeavesTheLastUnissuedChoiceForTheNextFailure(matching: Bool) async throws {
        let stream = Fixtures.stream(url: "https://8.8.8.8/first", fileName: "Fixture.S02E06.mkv")
        let session = PlayerSessionRequest(stream: stream, mediaTitle: "Fixture", mediaId: "series-1", episodeId: "s02e06")
        let target = try #require(PlayerInSessionSourceTarget(session: session, episodeID: session.episodeId))
        let primary = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "First S02E06", cached: true)
        let preferred = Fixtures.torrent(hash: String(repeating: "b", count: 40), title: "Second S02E06", cached: true)
        let other = Fixtures.torrent(hash: String(repeating: "c", count: 40), title: "Third S02E06", cached: true)
        var wrong = Fixtures.torrent(hash: String(repeating: "d", count: 40), title: "Direct S02E06")
        wrong.directStreamURL = "https://8.8.8.8/Wrong.S02E05.mp4"
        var direct = wrong
        direct.quality = matching ? .hd1080p : .hd720p
        direct.directStreamURL = "https://8.8.8.8/Direct.S02E06.mp4"
        let reserve = try #require(PlayerOpeningReserve(target: target, generation: 0, primary: stream, release: primary,
            rows: [preferred, other, wrong, direct], search: TorrentSearchState()))
        let resolver = DiscoveryDebrid(cached: "", fileNames: [preferred.infoHash: "Preferred.S02E06.mp4"])
        let model = try await makeModel(local: [], debrid: resolver, playbackMode: .apple)
        defer { model.cancelInFlightWork() }
        var accepted: [String] = []
        await reserve.recover(using: model, ownsOpening: { true }) { accepted.append($0.release.infoHash) }
        #expect(accepted == [preferred.infoHash])
        #expect(reserve.remainingCount == 1)
        #expect(await resolver.resolved == [preferred.infoHash])
        await reserve.recover(using: model, ownsOpening: { true }) { accepted.append($0.release.infoHash) }
        // The cached mock returns the same URL for both links. Verify the
        // request, not permission to open that same transport a second time.
        #expect(await resolver.resolved == (matching ? [preferred.infoHash] : [preferred.infoHash, other.infoHash]))
        #expect(accepted == (matching ? [preferred.infoHash, direct.infoHash] : [preferred.infoHash]))
        #expect(reserve.remainingCount == 0)
    }

    @Test(arguments: [false, true])
    @MainActor func progressiveReserveKeepsEpisodeAndQualityAndYieldsToAnExactMatch(exact: Bool) async throws {
        let stream = Fixtures.stream(url: "https://8.8.8.8/first", codec: .h265, fileName: "Series.S02E06.mkv")
        let session = PlayerSessionRequest(stream: stream, mediaTitle: "Series", mediaId: "series-1", episodeId: "s02e06")
        let target = try #require(PlayerInSessionSourceTarget(session: session, episodeID: session.episodeId))
        func cached(_ token: String) -> TorrentResult {
            Fixtures.torrent(hash: String(repeating: token, count: 40), title: "Series S02E06", codec: .h265, cached: true)
        }
        func direct(_ name: String) -> TorrentResult {
            var row = Fixtures.torrent(hash: "", title: "Series S02E06")
            row.directStreamURL = "https://8.8.8.8/\(name)"
            return row
        }
        let preferred = cached("b")
        var low = direct("Low.S02E06.mp4")
        low.quality = .hd720p
        var differentAudio = direct("Other.S02E06.mp4")
        differentAudio.audio = .eac3
        var rows = [preferred, cached("c"), low, differentAudio, direct("Series.S02E05.mp4"),
                    direct("Series.S02E06.mkv"), direct("Series.S02E06.SBS.mp4"),
                    direct("Series.S02E06.Hi10P.mp4"), direct("Alternate.S02E06.m4v")]
        if exact {
            var match = direct("Match.S02E06.mp4")
            match.codec = .h265
            rows.append(match)
        }
        let reserve = try #require(PlayerOpeningReserve(target: target, generation: 0, primary: stream,
            release: cached("a"), rows: rows, search: TorrentSearchState()))
        #expect(reserve.remainingCount == 2)
        let resolver = DiscoveryDebrid(cached: "", fileNames: [preferred.infoHash: "Preferred.S02E06.mp4"])
        let model = try await makeModel(local: [], debrid: resolver, playbackMode: .apple)
        defer { model.cancelInFlightWork() }
        var accepted: [StreamInfo] = []
        for _ in 0..<2 {
            let current = accepted.last ?? stream
            await reserve.recover(using: model, ownsOpening: { reserve.owns(current, target: target, generation: 0) }) {
                accepted.append($0.stream)
            }
        }
        #expect(accepted.map(\.fileName) == ["Preferred.S02E06.mp4", exact ? "Match.S02E06.mp4" : "Alternate.S02E06.m4v"])
        #expect(await resolver.resolved == [preferred.infoHash])
        #expect(reserve.remainingCount == 0)
    }

    @Test @MainActor func resumeOffersUnissuedVersionsOnlyAfterChoosingToLookAndNeverRestoresTheirLinks() async throws {
        let releases = (1...4).map { Fixtures.torrent(hash: String(format: "%040x", $0),
            title: "Fixture \($0)", seeders: 50 - $0, cached: true) }
        let catalog = DiscoveryIndexer(name: "First", rows: releases)
        let provider = DiscoveryDebrid(cached: "")
        let model = try await makeModel(local: [catalog], debrid: provider, playbackMode: .apple)
        defer { model.cancelInFlightWork() }
        let movie = try #require(model.primaryPlaybackIdentity?.mediaID)
        model.watchHistory = Fixtures.watchHistory(mediaId: movie, streamURL: nil, progress: 217.5)
        guard case let .instant(stream, release) = await model.resolvePrimaryPlaybackSource(isExplicitResume: true) else {
            Issue.record("No first ready release"); return
        }
        let preview = MediaPreview(id: movie, type: .movie, title: "Fixture")
        var session = model.makePlayerSessionRequest(stream: stream, preview: preview, resumeRelease: release)
        session.resumeOnOpen = true
        let versions = try #require(session.resumeVersions)
        let target = try #require(PlayerInSessionSourceTarget(session: session, episodeID: nil))
        #expect(session.openingReserve == nil && session.availableStreams.count == 1)
        #expect(model.makePlayerSessionRequest(stream: stream, preview: preview).resumeVersions == nil)
        #expect(model.makePlayerSessionRequest(stream: stream, preview: preview, availableStreams: [stream],
                                               resumeRelease: release).resumeVersions == nil)
        let encoded = try JSONEncoder().encode(session)
        let restored = try JSONDecoder().decode(PlayerSessionRequest.self, from: encoded)
        #expect(restored.resumeVersions == nil && restored.availableStreams.isEmpty)
        #expect(Set(try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any]).keys) == ["id"])

        let finder = try await makeModel(local: [catalog], debrid: provider, playbackMode: .apple)
        defer { finder.cancelInFlightWork() }
        let route = PlayerReadySourceFinderRoute(isExpanded: false, windowedMode: .apple)
        let access = PlayerReadySourceFinderAccess(target: target, ownsPage: { true },
            accept: { _, _, _, _, _ in Issue.record("Selection must be explicit") },
            resumeVersions: { versions.available(for: stream, target: target, generation: 0) })
        access.configure(finder)
        route.apply(to: finder.torrentSearch)
        let offered = await access.prepareResumeVersions(in: finder, route: route)
        let rows = target.readyRows(in: finder)
        #expect(offered == versions.id && rows.count == 2 && !finder.torrentSearch.didSearch)
        #expect(!rows.contains { $0.infoHash == release.infoHash })
        #expect(await catalog.searchCount == 1)
        #expect(await provider.resolved == [release.infoHash])
        let chosen = try #require(rows.last)
        guard case .ready = await target.resolve(chosen, in: finder, ownsPage: { access.ownsResumeVersions(offered) }) else {
            Issue.record("Could not request the chosen link"); return
        }
        #expect(await provider.resolved == [release.infoHash, chosen.infoHash])
        #expect(model.primaryPlaybackResumeTime == 217.5)
        await finder.searchTorrents()
        #expect(await catalog.searchCount == 2)
        #expect(finder.torrentSearch.didSearch && target.readyRows(in: finder).count == releases.count)
    }

    @Test @MainActor func resumeVersionOwnershipExpiresAndRejectsChangedFileEpisodeAndSettings() async throws {
        let stream = Fixtures.stream(url: "https://8.8.8.8/original", fileName: "Fixture.S02E06.mkv")
        let session = PlayerSessionRequest(stream: stream, mediaTitle: "Fixture", mediaId: "series-1", episodeId: "s02e06")
        let target = try #require(PlayerInSessionSourceTarget(session: session, episodeID: session.episodeId))
        let primary = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Fixture S02E06", cached: true)
        let candidate = Fixtures.torrent(hash: String(repeating: "b", count: 40), title: "Fixture S02E06 1080p", cached: true)
        let reserve = try #require(PlayerOpeningReserve(target: target, generation: 4, primary: stream,
            release: primary, rows: [candidate], search: TorrentSearchState()))
        let versions = PlayerResumeVersions(reserve)
        #expect(versions.available(for: stream, target: target, generation: 4) != nil)
        #expect(versions.available(for: stream, target: target, generation: 5) == nil)
        #expect(versions.available(for: stream, target: target, generation: 4, now: .now + .seconds(121)) == nil)
        let other = stream.withRequestHeaders(["Accept-Language": "fr"])
        #expect(versions.available(for: other, target: target, generation: 4) == nil)
        var next = session
        next.episodeId = "s02e07"
        let newTarget = try #require(PlayerInSessionSourceTarget(session: next, episodeID: next.episodeId))
        #expect(versions.available(for: stream, target: newTarget, generation: 4) == nil)
        #expect(!versions.matchesVideo(Fixtures.stream(fileName: "Show.S02E05.mp4"), target: target))
        #expect(!versions.matchesVideo(Fixtures.stream(fileName: "Show.S02E06-E07.mp4"), target: target))
        #expect(versions.matchesVideo(Fixtures.stream(fileName: "Show.S02E06.mp4"), target: target))

        let provider = DiscoveryDebrid(cached: "")
        let model = try await makeModel(local: [], debrid: provider, maximumQuality: .hd720p, playbackMode: .apple)
        defer { model.cancelInFlightWork() }
        let access = PlayerReadySourceFinderAccess(target: target, ownsPage: { true },
            accept: { _, _, _, _, _ in Issue.record("No matching choice") },
            resumeVersions: { versions.available(for: stream, target: target, generation: 4) })
        access.configure(model)
        for route in [PlayerReadySourceFinderRoute(isExpanded: false, windowedMode: .ksPlayerDirect),
                      .init(isExpanded: true, windowedMode: .apple), .init(isExpanded: false, windowedMode: .apple)] {
            route.apply(to: model.torrentSearch)
            let offered = await access.prepareResumeVersions(in: model, route: route)
            #expect(offered == nil && target.readyRows(in: model).isEmpty)
        }
        #expect(access.ownsResumeVersions(versions.id))
        versions.retire()
        #expect(!access.ownsResumeVersions(versions.id) && versions.rows.isEmpty)
        #expect(await provider.resolved.isEmpty)
    }

    @Test @MainActor func resumeVersionNoticeAndRealChoiceWrapAtLargestText() throws {
        let source = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Signal • Extended edition", cached: true)
        for size: DynamicTypeSize in [.large, .accessibility5] {
            let content = VStack(alignment: .leading, spacing: VPSpace.normal) {
                PlayerResumeVersionsNotice()
                PlayerReadySourceFinderRow(source: source, isOpening: false, isSelected: false, restriction: nil) {
                    Issue.record("Detached preview must not choose a version")
                }
            }
            .padding(24).frame(width: 640)
            .background(Color(red: 0.08, green: 0.12, blue: 0.19))
            .environment(\.dynamicTypeSize, size)
            .environment(\.colorScheme, .dark)
            let image = try #require(ImageRenderer(content: content).uiImage)
            #expect(image.size.width == 640 && image.size.height > 160)
            if let path = ProcessInfo.processInfo.environment["VPSTUDIO_RESUME_VERSIONS"] {
                let file = URL(fileURLWithPath: path).appendingPathComponent(size.isAccessibilitySize ? "large.png" : "normal.png")
                try #require(image.pngData()).write(to: file)
            }
        }
    }

    @Test @MainActor func automaticPlayKeepsTwoReadyChoicesWithoutIssuingMoreLinks() async throws {
        let rows = (1...4).map { i in Fixtures.torrent(hash: String(format: "%040x", i),
            title: "Fixture \(i)", seeders: 50 - i, cached: true) }
        let primary = DiscoveryDebrid(cached: "")
        let indexer = DiscoveryIndexer(name: "Fast", rows: rows)
        let model = try await makeModel(local: [indexer], debrid: primary, playbackMode: .apple)
        defer { model.cancelInFlightWork() }
        guard case let .instant(stream, release) = await model.resolvePrimaryPlaybackSource() else {
            Issue.record("No first ready link"); return
        }
        let preview = MediaPreview(id: "tt2345612", type: .movie, title: "Fixture")
        let session = model.makePlayerSessionRequest(stream: stream, preview: preview, automaticRelease: release)
        let reserve = try #require(session.openingReserve)
        let target = try #require(PlayerInSessionSourceTarget(session: session, episodeID: nil))
        #expect(session.availableStreams.count == 1 && reserve.remainingCount == 2)
        #expect(await primary.resolved == [release.infoHash])
        #expect(reserve.owns(stream, target: target, generation: 0))
        #expect(!reserve.owns(stream, target: target, generation: 1))
        var changed = stream
        changed.fileName = "A different release.mp4"
        #expect(!reserve.owns(changed, target: target, generation: 0))
        #expect(!reserve.owns(stream.withRequestHeaders(["Accept-Language": "fr"]), target: target, generation: 0))
        #expect(model.makePlayerSessionRequest(stream: stream, preview: preview).openingReserve == nil)
        #expect(model.makePlayerSessionRequest(stream: stream, preview: preview, availableStreams: [stream],
                                               automaticRelease: release).openingReserve == nil)
        let encoded = try JSONEncoder().encode(session)
        let restored = try JSONDecoder().decode(PlayerSessionRequest.self, from: encoded)
        #expect(restored.openingReserve == nil && restored.availableStreams.isEmpty)
        #expect(Set(try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any]).keys) == ["id"])

        // The first reserve lost its cache claim. The second resolves to
        // the original transport; neither may replace the failed source.
        let retry = DiscoveryDebrid(cached: "", refusesFirstReadyLink: true)
        let checking = try await makeModel(local: [indexer], debrid: retry)
        await reserve.recover(using: checking, ownsOpening: { true }) { _ in Issue.record("Retried the original URL") }
        let attempts = await retry.resolved
        #expect(Set(attempts).count == 2 && !attempts.contains(release.infoHash))
        #expect(await indexer.searchCount == 1)
        #expect(reserve.remainingCount == 0)
    }

    @Test @MainActor func refusedMovieOpensOnlyFreshReadyAlternatesAndNeverLoops() async throws {
        let stream = Fixtures.stream(url: "https://8.8.8.8/first", fileName: "Fixture.mkv")
        let target = try #require(PlayerInSessionSourceTarget(session: .init(stream: stream,
            mediaTitle: "Fixture", mediaId: "movie-1"), episodeID: nil))
        let release = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Fixture", cached: true)
        let unknown = Fixtures.torrent(hash: String(repeating: "b", count: 40), title: "Unknown")
        var transfer = unknown
        transfer.cacheAvailability = .notCached
        var direct = unknown
        direct.directStreamURL = "https://8.8.8.8/direct.mp4"
        let cached = Fixtures.torrent(hash: String(repeating: "c", count: 40), title: "Cached", cached: true)
        let reserve = try #require(PlayerOpeningReserve(target: target, generation: 4, primary: stream, release: release,
            rows: [release, unknown, transfer, direct, direct, cached], search: TorrentSearchState()))
        let lookup = DiscoveryDebrid(cached: "")
        let (model, settings) = try await makeModelWithSettings(local: [], debrid: lookup, playbackMode: .apple)
        var accepted: [StreamInfo] = []
        for _ in 0..<3 {
            let current = accepted.last ?? stream
            await reserve.recover(using: model, ownsOpening: { reserve.owns(current, target: target, generation: 4) }) { choice in
                try await PlayerSourceChoicePolicy.confirmWindowedCommit(choice.stream, expectedMode: .apple,
                    scope: .standard, release: choice.release, ownsChoice: { true },
                    read: { try await settings.windowedSourceCommitSettings(includingLimits: $0) })
                accepted.append(choice.stream)
            }
        }
        #expect(accepted.map(\.fileName) == ["direct.mp4", "resolved.mp4"])
        #expect(await lookup.resolved == [cached.infoHash])
        #expect(await lookup.probes.isEmpty)
        #expect(!reserve.owns(stream, target: target, generation: 4))
        let last = try #require(accepted.last)
        #expect(reserve.owns(last, target: target, generation: 4))
        reserve.retire()
        #expect(!reserve.owns(last, target: target, generation: 4))
    }

    @Test @MainActor func automaticEpisodeBackupRejectsWrongFileAndUsesOnlyTheRequestedEpisode() async throws {
        let stream = Fixtures.stream(url: "https://8.8.8.8/episode", fileName: "Fixture.S02E06.mkv")
        var session = PlayerSessionRequest(stream: stream, mediaTitle: "Fixture", mediaId: "series-1", episodeId: "s02e06")
        let target = try #require(PlayerInSessionSourceTarget(session: session, episodeID: session.episodeId))
        let release = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Fixture S02E06", cached: true)
        let pack = Fixtures.torrent(hash: String(repeating: "b", count: 40), title: "Fixture Season 2", cached: true)
        var other = pack
        other.directStreamURL = "https://8.8.8.8/Fixture.S02E05.mp4"
        var combined = pack
        combined.directStreamURL = "https://8.8.8.8/Fixture.S02E05-E06.mp4"
        var correct = pack
        correct.directStreamURL = "https://8.8.8.8/Fixture.S02E06.mp4"
        let reserve = try #require(PlayerOpeningReserve(target: target, generation: 4, primary: stream, release: release,
            rows: [other, combined, pack, correct], search: TorrentSearchState()))
        session.episodeId = "s02e07"
        let next = try #require(PlayerInSessionSourceTarget(session: session, episodeID: session.episodeId))
        #expect(!reserve.owns(stream, target: next, generation: 4))
        let resolver = DiscoveryDebrid(cached: "", fileNames: [pack.infoHash: "Fixture.S02E01.mp4"])
        let model = try await makeModel(local: [], debrid: resolver)
        var files: [String] = []
        await reserve.recover(using: model, ownsOpening: { true }) { files.append($0.stream.fileName) }
        #expect(files == ["Fixture.S02E06.mp4"])
        #expect(await resolver.resolved == [pack.infoHash])
        #expect(model.selectedEpisode?.id == "s02e06")
    }

    @Test @MainActor func automaticSourceCheckOwnsTheFailureUntilCancelledOrReplaced() throws {
        var gate = PlayerStartupRecoveryGate()
        let id = UUID()
        let failure = PlayerStartupRecoveryScope(sourceID: "first", episodeID: "s02e06",
            sourceRevision: UUID(), dataGeneration: 4)
        let next = PlayerStartupRecoveryScope(sourceID: "first", episodeID: "s02e07",
            sourceRevision: UUID(), dataGeneration: 4)
        let ineligible: [(Bool, Bool, TimeInterval?)] = [
            (false, false, 0), (true, true, 0), (true, false, 428), (true, false, nil)
        ]
        for (requested, progressed, position) in ineligible {
            let started = gate.beginOpening(id, in: failure, requested: requested, hasProgress: progressed, position: position)
            #expect(!started)
        }
        let started = gate.beginOpening(id, in: failure, requested: true, hasProgress: false, position: 0)
        #expect(started)
        #expect(gate.pending?.automaticOpening == true && gate.owns(id, in: failure))
        #expect(!gate.owns(id, in: next))
        let duplicate = gate.begin(UUID(), in: failure)
        #expect(!duplicate)
        gate.retire(id)
        #expect(!gate.owns(id, in: failure))
        let manual = gate.begin(UUID(), in: failure)
        #expect(manual)
        #expect(gate.pending?.automaticOpening == false)
    }

    @Test @MainActor func openingReserveRejectsLateReplyAfterCancelAndRechecksLimitsBeforeCommit() async throws {
        let stream = Fixtures.stream(url: "https://8.8.8.8/first", fileName: "Fixture.mkv")
        let target = try #require(PlayerInSessionSourceTarget(session: .init(stream: stream,
            mediaTitle: "Fixture", mediaId: "movie-1"), episodeID: nil))
        let release = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "First", cached: true)
        let backup = Fixtures.torrent(hash: String(repeating: "b", count: 40), title: "Second", cached: true)
        for cancel in [true, false] {
            let reserve = try #require(PlayerOpeningReserve(target: target, generation: 0, primary: stream,
                release: release, rows: [backup], search: TorrentSearchState()))
            let held = DiscoveryHold()
            let resolver = DiscoveryDebrid(cached: "", linkGates: [backup.infoHash: held])
            let (model, settings) = try await makeModelWithSettings(local: [], debrid: resolver, playbackMode: .apple)
            var gate = PlayerStartupRecoveryGate()
            let id = UUID()
            let failure = PlayerStartupRecoveryScope(sourceID: stream.id, episodeID: nil,
                sourceRevision: UUID(), dataGeneration: 0)
            let claimed = gate.beginOpening(id, in: failure, requested: true, hasProgress: false, position: 0)
            try #require(claimed)
            var committed = false
            let task = Task { @MainActor in
                await reserve.recover(using: model, ownsOpening: { gate.owns(id, in: failure) }) { choice in
                    try await PlayerSourceChoicePolicy.confirmWindowedCommit(choice.stream, expectedMode: .apple,
                        scope: .standard, release: choice.release, ownsChoice: { gate.owns(id, in: failure) },
                        read: { try await settings.windowedSourceCommitSettings(includingLimits: $0) })
                    committed = true
                }
            }
            try #require(await eventually { await held.entered })
            if cancel {
                gate.retire(id)
                task.cancel()
            } else {
                try await settings.setString(key: SettingsKeys.sourceFilterMaximumQuality, value: VideoQuality.hd720p.rawValue)
            }
            await held.release()
            await task.value
            #expect(!committed)
        }
    }
    #endif

    @Test func rankingReadsSavedLimitsAndPreferencesInOneQuery() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: TestSecretStore())
        var limits = SourceFilterOptions.default
        limits.preset = .custom
        limits.maximumQuality = .hd720p
        limits.maximumSizeGB = 4
        limits.instantStreamsOnly = true
        try await settings.saveSourceFilterOptions(limits)
        try await settings.setString(key: SettingsKeys.preferredQuality, value: VideoQuality.uhd4k.rawValue)
        try await settings.setString(key: SettingsKeys.preferCachedStreams, value: "0")
        try await settings.setString(key: SettingsKeys.preferAtmosAudio, value: "TRUE")
        try await settings.setString(key: SettingsKeys.preferredHDRFormat, value: HDRPreference.dolbyVision.rawValue)
        let count = Mutex(0)
        try await database.readSnapshot { db in
            db.trace { event in
                if event.description.uppercased().contains("SELECT"),
                   event.description.uppercased().contains("FROM APP_SETTINGS") {
                    count.withLock { $0 += 1 }
                }
            }
        }
        let choice = try await PlayerSourcePreferences.load(settings: settings)
        try await database.readSnapshot { $0.trace() }
        #expect(count.withLock { $0 } == 1)
        #expect(choice.filters == limits)
        #expect(choice.quality == .uhd4k && !choice.preferCached && choice.preferAtmos && choice.hdr == .dolbyVision)
        try await settings.setString(key: SettingsKeys.preferredQuality, value: "nonsense")
        try await settings.setString(key: SettingsKeys.preferredHDRFormat, value: "nonsense")
        try await settings.setString(key: SettingsKeys.preferCachedStreams, value: nil)
        try await settings.setString(key: SettingsKeys.preferAtmosAudio, value: nil)
        let defaults = try await PlayerSourcePreferences.load(settings: settings)
        #expect(defaults.quality == .hd1080p && defaults.hdr == .auto && defaults.preferCached && defaults.preferAtmos)
        #expect(defaults.filters == limits)
    }

    @Test func aFailedLimitSaveCannotBecomeAGreenRankingSnapshot() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let gate = DataMutationGate()
        let settings = SettingsManager(database: database, secretStore: TestSecretStore(),
            mutationGate: gate, mutationGeneration: 0)
        var old = SourceFilterOptions.default
        old.maximumQuality = .hd720p
        try await settings.saveSourceFilterOptions(old)
        try await settings.setString(key: SettingsKeys.preferredQuality, value: VideoQuality.hd1080p.rawValue)
        await gate.beginReset(nextGeneration: 1)
        await gate.finishReset()
        var refused = old
        refused.maximumQuality = .uhd4k
        await #expect(throws: DataMutationGateError.staleGeneration) { try await settings.saveSourceFilterOptions(refused) }
        await #expect(throws: DataMutationGateError.staleGeneration) { try await PlayerSourcePreferences.load(settings: settings) }
        let revision = try #require(await settings.failedSourceFilterSaveRevision())
        #expect(await settings.discardFailedSourceFilterSave(revision: revision))
        let committed = try await PlayerSourcePreferences.load(settings: settings)
        #expect(committed.filters == old && committed.quality == .hd1080p)
    }

    @Test @MainActor func instantPlayReturnsASettingsErrorBeforeABlockedRankingReadFinishes() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        let offlineIndex = DiscoveryHold()
        var row = Fixtures.torrent(hash: String(repeating: "c", count: 40), title: "Fixture.H264.mp4")
        row.directStreamURL = "https://8.8.8.8/fixture.mp4"
        let resolver = DiscoveryDebrid(cached: row.infoHash)
        let index = DiscoveryIndexer(name: "Held index", rows: [row], gate: offlineIndex)
        let (model, _) = try await makeModelWithSettings(local: [index], debrid: resolver, database: database)
        let entered = Mutex(false)
        let release = DispatchSemaphore(value: 0)
        try await database.readSnapshot { db in
            db.trace { event in
                let sql = event.expandedDescription
                guard sql.uppercased().contains("SELECT"), sql.contains(SettingsKeys.preferredQuality) else { return }
                let first = entered.withLock { flag in
                    let first = !flag
                    flag = true
                    return first
                }
                if first { _ = release.wait(timeout: .now() + 8) }
            }
        }
        var outcome: DetailPrimaryPlaybackSource?
        let play = Task { outcome = await model.resolvePrimaryPlaybackSource() }
        defer {
            release.signal()
            play.cancel()
            model.cancelInFlightWork()
            Task { await offlineIndex.release() }
        }
        try #require(await eventually { entered.withLock { $0 } })
        let returned = await eventually(iterations: 420) { outcome != nil }
        let stoppedForSettings: Bool
        if case .playbackSettingsUnavailable = outcome { stoppedForSettings = true }
        else { stoppedForSettings = false }
        #expect(returned && stoppedForSettings)
        #expect(await resolver.resolved.isEmpty)

        release.signal()
        await offlineIndex.release()
        await play.value
        try await database.readSnapshot { $0.trace() }
        guard case .instant(let stream, let release) = await model.resolvePrimaryPlaybackSource() else {
            Issue.record("After Settings answers, Retry should admit the ready copy.")
            return
        }
        #expect(stream.streamURL.absoluteString == row.directStreamURL)
        #expect(release.id == row.id)
        #expect(await resolver.resolved.isEmpty)
    }

    @Test(arguments: [true, false]) @MainActor
    func aStalledDownloadReadDoesNotBlockAReadyStreamOrPretendTheLibraryWasChecked(hasReady: Bool) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("held-copy-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // One held local-library reader must not hold the separate reader
        // that still needs to confirm source limits and the saved engine.
        let database = try DatabaseManager(path: folder.appendingPathComponent("library.sqlite").path)
        var ready = Fixtures.torrent(hash: String(repeating: "d", count: 40), title: "Fixture.H264.mp4", quality: .hd1080p)
        ready.directStreamURL = "https://8.8.8.8/fixture-ready.mp4"
        let resolver = DiscoveryDebrid(cached: ready.infoHash)
        let index = DiscoveryIndexer(name: "Exact fixture", rows: hasReady ? [ready] : [])
        let (model, _) = try await makeModelWithSettings(local: [index], debrid: resolver, database: database)
        let held = Mutex(false)
        let unblock = DispatchSemaphore(value: 0)
        try await database.readSnapshot { db in
            db.trace { event in
                let sql = event.expandedDescription.uppercased()
                guard sql.contains("SELECT"), sql.contains("FROM \"DOWNLOAD_TASKS\"") else { return }
                let first = held.withLock { read in
                    let first = !read
                    read = true
                    return first
                }
                if first { _ = unblock.wait(timeout: .now() + 8) }
            }
        }
        var outcome: DetailPrimaryPlaybackSource?
        let play = Task { outcome = await model.resolvePrimaryPlaybackSource() }
        defer {
            unblock.signal()
            play.cancel()
            model.cancelInFlightWork()
        }
        try #require(await eventually { held.withLock { $0 } })
        let finishedWhileHeld = await eventually(iterations: 330) { outcome != nil }
        let correct: Bool
        switch (hasReady, outcome) {
        case (true, .instant(let stream, let release)): correct = stream.streamURL.absoluteString == ready.directStreamURL && release.id == ready.id
        case (false, .downloadLibraryUnavailable): correct = true
        default: correct = false
        }
        #expect(finishedWhileHeld && correct)
        #expect(await resolver.resolved.isEmpty, "The held check must not authorize a transfer.")
        play.cancel()
        unblock.signal()
        await play.value
        try await database.readSnapshot { $0.trace() }
    }

    @Test(arguments: [false, true]) @MainActor
    func lateLimitsRejectTheExactResolvedChoiceWithoutRequerying(blocksRelease: Bool) async throws {
        let candidate = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Ready 720p",
                                         quality: .hd720p, seeders: 10, cached: true)
        let indexer = DiscoveryIndexer(name: "Fixture", rows: [candidate])
        let resolver = DiscoveryDebrid(cached: candidate.infoHash)
        let (model, settings) = try await makeModelWithSettings(local: [indexer], debrid: resolver, playbackMode: .apple)
        defer { model.cancelInFlightWork() }
        model.torrentSearch.beginPickerPresentation()
        guard case .instant(let file, let release) = await model.resolvePrimaryPlaybackSource() else {
            Issue.record("The initial settings must admit the ready choice.")
            return
        }
        #expect(release.infoHash == candidate.infoHash && file.quality == .hd1080p)
        try #require(await eventually { model.torrentSearch.didSearch })
        let options = try await settings.sourceFilterOptions()
        var updated = options
        if blocksRelease {
            updated.preset = .custom
            updated.minimumSeeders = 20
        }
        else { updated.dataSaverEnabled = true }
        try await settings.saveSourceFilterOptions(updated)
        #expect(SourceFilterPolicy.shouldKeep(release, options: updated) != blocksRelease)
        #expect(SourceFilterPolicy.shouldKeepResolved(file, options: updated) == blocksRelease)
        #expect(await model.confirmSourceLimitsForHandoff(release: release, stream: file, ownsLaunch: { true }) == .excluded)
        #expect(model.torrentSearch.sourceFilterOptions == updated)
        #expect(await indexer.searchCount == 1)
        #expect(await resolver.resolved == [candidate.infoHash])
        #expect(await model.confirmSourceLimitsForHandoff(release: release, stream: file, ownsLaunch: { false }) == .superseded)
        try await settings.saveSourceFilterOptions(options)
        #expect(await model.confirmSourceLimitsForHandoff(release: release, stream: file, ownsLaunch: { true }) == .allowed)
        #expect(await resolver.resolved == [candidate.infoHash])
    }

    @Test @MainActor
    func unreadableLimitsAtHandoffNeverApproveThePreviouslyResolvedFile() async throws {
        let database = try DatabaseManager(inMemoryNamed: "handoff-limits-\(UUID())")
        let candidate = Fixtures.torrent(hash: String(repeating: "b", count: 40), title: "Ready", cached: true)
        let indexer = DiscoveryIndexer(name: "Fixture", rows: [candidate])
        let resolver = DiscoveryDebrid(cached: candidate.infoHash)
        let (model, _) = try await makeModelWithSettings(local: [indexer], debrid: resolver, playbackMode: .apple, database: database)
        defer { model.cancelInFlightWork() }
        guard case .instant(let file, let release) = await model.resolvePrimaryPlaybackSource() else {
            Issue.record("The initial settings must admit the ready choice.")
            return
        }
        try #require(await eventually { model.torrentSearch.didSearch })
        try await database.writeInTransaction { db in try db.execute(sql: "DROP TABLE app_settings") }
        #expect(await model.confirmSourceLimitsForHandoff(release: release, stream: file, ownsLaunch: { true }) == .unavailable)
        #expect(model.sourceLimitsFailure != nil)
        #expect(await resolver.resolved == [candidate.infoHash])
        #expect(await indexer.searchCount == 1)
    }

    @Test(arguments: [true, false]) @MainActor
    func pendingPlayUsesNewSavedLimitsWhileAnIndexerIsStillHeld(alreadyReady: Bool) async throws {
        let candidate = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Instant 1080p",
                                         quality: .hd1080p, cached: alreadyReady)
        let arrived = DiscoveryIndexer(name: "Fast", rows: [candidate])
        let held = DiscoveryHold()
        let slow = DiscoveryIndexer(name: "Held", rows: [], gate: held)
        let resolver = DiscoveryDebrid(cached: candidate.infoHash)
        let (model, settings) = try await makeModelWithSettings(local: [arrived, slow], debrid: resolver, playbackMode: .apple)
        var limits = SourceFilterPreset.custom.defaultOptions
        limits.dataSaverEnabled = true
        try await settings.saveSourceFilterOptions(limits)
        model.torrentSearch.beginPickerPresentation()
        var outcome: DetailPrimaryPlaybackSource?
        let play = Task { outcome = await model.resolvePrimaryPlaybackSource() }
        defer {
            play.cancel()
            model.cancelInFlightWork()
            Task { await held.release() }
        }
        try #require(await eventually {
            let fastCalls = await arrived.searchCount
            let isHeld = await held.entered
            return fastCalls == 1 && isHeld && model.torrentSearch.sourceFilterOptions.dataSaverEnabled
        })
        #expect(outcome == nil)
        #expect(await resolver.probes.isEmpty)
        #expect(await resolver.resolved.isEmpty)

        limits.dataSaverEnabled = false
        try await settings.saveSourceFilterOptions(limits)
        let openedBeforeIndexerReleased = await eventually(iterations: 140) { outcome != nil }
        #expect(openedBeforeIndexerReleased, "Play must wake on updated saved limits, not wait for another indexer.")
        guard openedBeforeIndexerReleased else { return }
        if case .instant(let stream, _) = outcome {
            #expect(stream.fileName == "resolved.mp4")
        } else {
            Issue.record("Expected the now-admitted source, without waiting for a transfer.")
        }
        #expect(model.isLoading(.torrentSearch))
        #expect(model.torrentSearch.results.map(\.infoHash) == [candidate.infoHash])
        #expect(await resolver.resolved == [candidate.infoHash])
        #expect(await resolver.probes == (alreadyReady ? [] : [[candidate.infoHash]]))
        #expect(await arrived.searchCount == 1)
        #expect(await slow.searchCount == 1)
        await held.release()
        await play.value
        try #require(await eventually { model.torrentSearch.didSearch })
        #expect(model.torrentSearch.sourceFilterOptions == limits)
        #expect(model.torrentSearch.results.map(\.infoHash) == [candidate.infoHash])
    }

    @Test(arguments: [false, true], [false, true]) @MainActor
    func sourcePickerRecoversLimitsWithoutRequeryingDeliveredSources(retained: Bool, retrySaving: Bool) async throws {
        let database = try DatabaseManager(inMemoryNamed: "picker-limits-\(UUID())")
        let ready = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Ready 720p",
                                     quality: .hd720p, cached: true)
        let high = Fixtures.torrent(hash: String(repeating: "b", count: 40), title: "Ready 1080p",
                                    quality: .hd1080p, cached: true)
        let indexer = DiscoveryIndexer(name: "Fixture", rows: [ready, high])
        let debrid = DiscoveryDebrid(cached: ready.infoHash)
        let server = DiscoveryServer(rows: [])
        let (model, settings) = try await makeModelWithSettings(local: [indexer], debrid: debrid,
            server: server, database: database)
        defer { model.cancelInFlightWork() }
        var saved = SourceFilterPreset.custom.defaultOptions
        saved.dataSaverEnabled = true
        try await settings.saveSourceFilterOptions(saved)
        if retained {
            await model.prepareEpisodeSourceSelection()
            #expect(model.torrentSearch.results.map(\.id) == [ready.id])
            model.torrentSearch.setReleaseSearchText("Ready")
        }
        try await database.writeInTransaction { db in
            try db.execute(sql: """
                CREATE TRIGGER refuse_cap_change BEFORE INSERT ON app_settings
                WHEN new.key = '\(SettingsKeys.dataSaverEnabled)'
                BEGIN SELECT RAISE(ABORT, 'fixture rejected source limits'); END
                """)
        }
        var rejected = saved
        rejected.dataSaverEnabled = false
        await #expect(throws: (any Error).self) { try await settings.saveSourceFilterOptions(rejected) }
        await model.prepareEpisodeSourceSelection()
        #expect(model.sourceSearchFailure == nil && model.error == nil)
        #expect(await indexer.searchCount == (retained ? 1 : 0))
        #if !VPSTUDIO_SOURCE_PICKER_LIMITS_BASELINE
        let failure = try #require(model.sourceLimitsFailure)
        let revision = try #require(failure.failedSaveRevision)
        #expect(!failure.offers(.check) && failure.offers(.retrySaving) && failure.offers(.useSaved))
        await model.recoverSourceLimits(.init(failedSaveRevision: revision), action: .useSaved)
        await model.recoverSourceLimits(failure, action: .useSaved, ownsPage: { false })
        #expect(await settings.hasFailedSourceFilterSave())
        if retrySaving {
            await model.recoverSourceLimits(failure, action: .retrySaving)
            let stillBlocked = try #require(model.sourceLimitsFailure)
            #expect(stillBlocked.failedSaveRevision != revision && stillBlocked.offers(.retrySaving))
            #expect(await indexer.searchCount == (retained ? 1 : 0))
            try await database.writeInTransaction { try $0.execute(sql: "DROP TRIGGER refuse_cap_change") }
            // The previous button is stale even after the database recovers.
            await model.recoverSourceLimits(failure, action: .retrySaving)
            #expect(await settings.hasFailedSourceFilterSave())
            await model.recoverSourceLimits(stillBlocked, action: .retrySaving)
        } else {
            await model.recoverSourceLimits(failure, action: .useSaved)
        }
        #expect(model.sourceLimitsFailure == nil)
        #endif
        #expect((try? await settings.sourceFilterOptions()) == (retrySaving ? rejected : saved))
        let admitted: Set<TorrentResult.ID> = retrySaving ? [ready.id, high.id] : [ready.id]
        #expect(Set(model.torrentSearch.results.map(\.id)) == admitted)
        #expect(model.torrentSearch.releaseSearchText == (retained ? "Ready" : ""))
        #expect(await indexer.searchCount == 1)
        #expect(await debrid.resolved.isEmpty)
        #expect(await server.attempts == 0)
    }

    #if !VPSTUDIO_SOURCE_PICKER_LIMITS_BASELINE
    @Test @MainActor func aSourceLimitsReadErrorOffersOnlyALimitsCheck() async throws {
        let database = try DatabaseManager(inMemoryNamed: "picker-read-\(UUID())")
        let row = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Ready", cached: true)
        let indexer = DiscoveryIndexer(name: "Fixture", rows: [row])
        let debrid = DiscoveryDebrid(cached: row.infoHash)
        let (model, _) = try await makeModelWithSettings(local: [indexer], debrid: debrid, database: database)
        defer { model.cancelInFlightWork() }
        try await database.writeInTransaction { try $0.execute(sql: "ALTER TABLE app_settings RENAME TO fixture_saved_settings") }
        await model.prepareEpisodeSourceSelection()
        let failure = try #require(model.sourceLimitsFailure)
        #expect(failure.failedSaveRevision == nil)
        #expect(failure.offers(.check) && !failure.offers(.retrySaving) && !failure.offers(.useSaved))
        #expect(model.error == nil && model.sourceSearchFailure == nil)
        #expect(await indexer.searchCount == 0)
        try await database.writeInTransaction { try $0.execute(sql: "ALTER TABLE fixture_saved_settings RENAME TO app_settings") }
        await model.recoverSourceLimits(failure, action: .check)
        #expect(model.sourceLimitsFailure == nil && model.sourceSearchFailure == nil)
        #expect(model.torrentSearch.results.map(\.id) == [row.id])
        #expect(await indexer.searchCount == 1)
        #expect(await debrid.resolved.isEmpty)
    }
    #endif

    @Test(arguments: [false, true]) @MainActor
    func sourceWaitersCanLeaveWithoutWaitingForAProvider(cancelOnlyOneWaiter: Bool) async throws {
        var stale = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Earlier episode", cached: true)
        stale.resolutionAuthority = .yawfStream
        var fresh = Fixtures.torrent(hash: String(repeating: "b", count: 40), title: "New episode", cached: true)
        fresh.resolutionAuthority = .yawfStream
        let gate = DiscoveryHold()
        let server = DiscoveryServer(rows: [stale], firstSearchGate: gate, laterRows: [fresh])
        let model = try await makeModel(local: [], debrid: DiscoveryDebrid(cached: stale.infoHash), server: server)
        model.mediaItem = MediaItem(id: "tt2345612", type: .series, title: "Fixture")
        let firstEpisode = Episode(id: "first-episode", mediaId: "tt2345612", seasonNumber: 1, episodeNumber: 1)
        let nextEpisode = Episode(id: "next-episode", mediaId: "tt2345612", seasonNumber: 1, episodeNumber: 2)
        model.selectedEpisode = firstEpisode
        defer { model.cancelInFlightWork(); Task { await gate.release() } }

        var opened = false
        let first = Task {
            await model.searchTorrents()
            opened = true
        }
        guard await eventually({ await gate.entered }) else {
            Issue.record("The fixture did not start its held source search")
            await gate.release()
            await first.value
            return
        }
        var joined = false
        var joinStarted = false
        let second = Task {
            joinStarted = true
            await model.prepareEpisodeSourceSelection()
            joined = true
        }
        #expect(await eventually { joinStarted })
        #expect(!opened && !joined)
        #expect(await server.searches == 1)

        if cancelOnlyOneWaiter {
            first.cancel()
            #expect(await eventually { opened }, "A cancelled caller must be free to leave Sources")
            #expect(!joined && model.isLoading(.torrentSearch))
            #expect(await server.searches == 1)
        } else {
            model.selectEpisode(nextEpisode)
            #expect(await eventually { opened && joined }, "Changing episodes should release both old callers")
            #expect(!model.isLoading(.torrentSearch) && model.torrentSearch.results.isEmpty)
            await model.searchTorrents()
            #expect(model.torrentSearch.lastSearchEpisodeId == nextEpisode.id)
            #expect(model.torrentSearch.results.map(\.id) == [fresh.id])
        }

        // The provider deliberately ignores cancellation and returns the old
        // row only after the old request has retired or its other waiter stays.
        await gate.release()
        await first.value
        await second.value
        #expect(await eventually { await server.finishedFirstSearch })
        let expected = cancelOnlyOneWaiter ? stale : fresh
        #expect(model.torrentSearch.results.map(\.id) == [expected.id])
        #expect(await server.searches == (cancelOnlyOneWaiter ? 1 : 2))
        #expect(model.sourceSearchFailure == nil && !model.isLoading(.torrentSearch))
    }

    @Test @MainActor func filteredCopiesCannotDelayInstantPlayAndAreCheckedWhenAdmitted() async throws {
        let excluded = (1...20).map { index in
            Fixtures.torrent(hash: String(format: "%040x", index), title: "Fixture 2160p release \(index)",
                            quality: .uhd4k)
        }
        let ready = Fixtures.torrent(hash: String(repeating: "b", count: 40), title: "Fixture 720p",
                                    quality: .hd720p)
        let heldProbe = DiscoveryHold()
        let provider = DiscoveryDebrid(cached: ready.infoHash, gate: heldProbe, heldCacheHash: excluded[0].infoHash)
        let indexer = DiscoveryIndexer(name: "Fixture", rows: excluded + [ready])
        let model = try await makeModel(local: [indexer], debrid: provider, maximumQuality: .hd1080p)
        defer { model.cancelInFlightWork(); Task { await heldProbe.release() } }

        var outcome: DetailPrimaryPlaybackSource?
        let play = Task { outcome = await model.resolvePrimaryPlaybackSource() }
        let completedBeforeExcludedProbe = await eventually { outcome != nil }
        #expect(completedBeforeExcludedProbe)
        if completedBeforeExcludedProbe, case .instant(let stream, _) = outcome {
            #expect(stream.fileName == "resolved.mp4")
        } else {
            Issue.record("Play stayed behind cache checks for copies excluded by the saved limit.")
        }
        #expect(await provider.probes == [[ready.infoHash]])
        #expect(await provider.resolved == [ready.infoHash])
        #expect(await eventually { model.torrentSearch.didSearch })
        #expect(model.torrentSearch.filteredResultCount == excluded.count)

        if completedBeforeExcludedProbe {
            try await model.sourcePlaybackSettings.setString(key: SettingsKeys.sourceFilterMaximumQuality,
                                                             value: VideoQuality.uhd4k.rawValue)
            #expect(await model.refreshSourceFilters())
            #expect(await eventually { await heldProbe.entered })
            #expect(model.torrentSearch.filteredResultCount == 0)
            #expect(model.torrentSearch.allResultsSnapshot.count == excluded.count + 1)
            #expect(await indexer.searchCount == 1)
            let probes = await provider.probes
            #expect(probes.count == 2)
            #expect(Set(probes.dropFirst().flatMap { $0 }) == Set(excluded.map(\.infoHash)))
        }
        await heldProbe.release()
        await play.value
        #expect(await eventually { !model.isDiscoveringSources })
    }

    @Test @MainActor func reopeningRetainedSourcesRechecksInterruptedAvailabilityWithoutSearchingAgain() async throws {
        let row = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Fixture 720p",
                                   quality: .hd720p)
        let heldProbe = DiscoveryHold()
        let provider = DiscoveryDebrid(cached: row.infoHash, gate: heldProbe)
        let indexer = DiscoveryIndexer(name: "Fixture", rows: [row])
        let model = try await makeModel(local: [indexer], debrid: provider)
        defer { model.cancelInFlightWork(); Task { await heldProbe.release() } }

        await model.prepareEpisodeSourceSelection()
        #expect(await eventually { await heldProbe.entered })
        #expect(model.torrentSearch.didSearch)
        #expect(model.torrentSearch.allResultsSnapshot.first?.cacheAvailability == .unknown)
        model.cancelInFlightWork()
        await heldProbe.release()
        await model.prepareEpisodeSourceSelection()

        #expect(await eventually { model.torrentSearch.allResultsSnapshot.first?.cacheAvailability == .cached })
        #expect(await provider.probes == [[row.infoHash], [row.infoHash]])
        #expect(await indexer.searchCount == 1)
        #expect(await provider.resolved.isEmpty)
    }

    #if os(visionOS)
    @Test @MainActor func instantPlaySkipsKnownDirectRefusalsWithoutSpendingLinkAttempts() async throws {
        let blocked = (1...4).map { index in
            TorrentResult.fromSearch(infoHash: "direct-\(index)", title: "Fixture 1080p",
                sizeBytes: 0, seeders: 500, leechers: 0, indexerName: "Fixture",
                directStreamURL: "https://8.8.8.8/file-\(index).avi")
        }
        let ready = Fixtures.torrent(hash: String(repeating: "b", count: 40), title: "Fixture 720p",
            quality: .hd720p, cached: true)
        let provider = DiscoveryDebrid(cached: ready.infoHash)
        let hold = DiscoveryHold()
        let model = try await makeModel(local: [
            DiscoveryIndexer(name: "Ready index", rows: blocked + [ready]),
            DiscoveryIndexer(name: "Held index", rows: [], gate: hold),
        ], debrid: provider, playbackMode: .apple)
        defer { model.cancelInFlightWork(); Task { await hold.release() } }
        var completed: DetailPrimaryPlaybackSource?
        let play = Task { completed = await model.resolvePrimaryPlaybackSource() }
        #expect(await eventually { await hold.entered })
        #expect(await eventually { completed != nil })
        if case .instant(let stream, _) = completed {
            #expect(stream.fileName == "resolved.mp4")
        } else {
            Issue.record("Known incompatible direct URLs exhausted Play's link budget.")
        }
        #expect(await provider.resolved == [ready.infoHash])
        #expect(await provider.probes.isEmpty)
        await hold.release()
        await play.value
        #expect(await eventually { model.torrentSearch.didSearch })
        #expect(model.torrentSearch.allResultsSnapshot.count == blocked.count + 1)
    }
    #endif

    @Test @MainActor func secondReadyPageIsSelectableWhileTheOtherIndexerIsStillHeld() async throws {
        let early = (1...23).map { index in
            Fixtures.torrent(hash: String(format: "%040x", index), title: "Fixture \(index)",
                             quality: .hd720p, cached: true)
        }
        let late = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Ranked higher", cached: true)
        let gate = DiscoveryHold()
        let fast = DiscoveryIndexer(name: "Fast", rows: early)
        let slow = DiscoveryIndexer(name: "Slow", rows: [late], gate: gate)
        let resolver = DiscoveryDebrid(cached: "")
        let model = try await makeModel(local: [fast, slow], debrid: resolver, playbackMode: .apple)
        defer { model.cancelInFlightWork(); Task { await gate.release() } }
        model.torrentSearch.beginPickerPresentation()
        model.torrentSearch.setPickerPlaybackRoute(nil, context: .expandedEpisode)

        let search = Task { await model.prepareEpisodeSourceSelection() }
        #expect(await eventually { await gate.entered })
        try #require(await eventually { model.torrentSearch.results.count == 10 })
        let first = model.torrentSearch.results
        #expect(model.canLoadMoreTorrents)
        model.loadMoreTorrentResults()
        let shown = model.torrentSearch.results
        #expect(shown.count == 20 && shown.prefix(10).map(\.id) == first.map(\.id))
        #expect(model.isLoading(.torrentSearch) && !model.torrentSearch.didSearch)
        #expect(await resolver.resolved.isEmpty)
        if let selected = shown.dropFirst(10).first {
            let fresh = try #require(model.torrentSearch.currentReadySelection(matching: selected))
            let resolved = await model.resolveStream(torrent: fresh, intent: .readyOnly)
            #expect(resolved?.fileName == "resolved.mp4")
            #expect(await resolver.resolved == [selected.infoHash])
            #expect(model.isLoading(.torrentSearch))
        } else {
            Issue.record("No selectable second page before the held indexer finished")
        }

        await gate.release()
        await search.value
        #expect(model.torrentSearch.didSearch)
        #expect(model.torrentSearch.allResultsSnapshot.first?.id == late.id)
        #expect(model.torrentSearch.results.map(\.id) == shown.map(\.id))
        #expect(model.nextTorrentBatchCount == 4)
        model.loadMoreTorrentResults()
        #expect(Set(model.torrentSearch.results.map(\.id)) == Set((early + [late]).map(\.id)))
        #expect(!model.canLoadMoreTorrents)
        #expect(await fast.searchCount == 1)
        #expect(await slow.searchCount == 1)
    }

    @Test @MainActor func manualPickerShowsConfirmedRowsBeforeTheOtherIndexersFinish() async throws {
        var early = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Ready first")
        early.quality = .hd720p
        let unknown = Fixtures.torrent(hash: String(repeating: "b", count: 40), title: "Unconfirmed")
        var excluded = Fixtures.torrent(hash: String(repeating: "c", count: 40), title: "Over the saved limit", cached: true)
        excluded.quality = .uhd4k
        let late = Fixtures.torrent(hash: String(repeating: "d", count: 40), title: "Later", cached: true)
        let gate = DiscoveryHold()
        let debrid = DiscoveryDebrid(cached: early.infoHash)
        let model = try await makeModel(local: [
            DiscoveryIndexer(name: "Fast", rows: [early, unknown, excluded]),
            DiscoveryIndexer(name: "Slow", rows: [late], gate: gate),
        ], debrid: debrid, maximumQuality: .hd1080p)
        defer { model.cancelInFlightWork(); Task { await gate.release() } }

        let picker = Task { await model.prepareEpisodeSourceSelection() }
        #expect(await eventually { await gate.entered })
        #expect(await eventually { model.torrentSearch.results.map(\.infoHash) == [early.infoHash] })
        #expect(!model.torrentSearch.didSearch)
        #expect(model.isLoading(.torrentSearch))
        #expect(model.torrentSearch.pickerSummary.instant == 1)
        #expect(await debrid.resolved.isEmpty)
        if let visible = model.torrentSearch.results.first {
            let stream = await model.resolveStream(torrent: visible, intent: .readyOnly)
            #expect(stream?.fileName == "resolved.mp4")
            #expect(await debrid.resolved == [early.infoHash])
            #expect(model.isLoading(.torrentSearch))
        }

        await gate.release()
        await picker.value
        #expect(model.torrentSearch.didSearch)
        #expect(Set(model.torrentSearch.allResultsSnapshot.map(\.infoHash)) == Set([early.infoHash, late.infoHash, unknown.infoHash]))
        #expect(model.torrentSearch.pickerSummary.instant == 2)
        #expect(model.torrentSearch.allResultsSnapshot.first?.infoHash == late.infoHash)
        #expect(model.torrentSearch.results.prefix(2).map(\.infoHash) == [early.infoHash, late.infoHash])
    }

    /// A film whose own title says "3D": its flat copy streams in as a ready
    /// row while another indexer is still held. The 3D count must already set
    /// the title's words aside, rather than count the flat copy until the
    /// search finishes.
    @Test @MainActor func readyRowsStreamedBeforeTheSearchFinishesAreCountedAgainstItsTitle() async throws {
        let flat = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Step.Up.3D.2010.1080p.BluRay.x264")
        let stereo = Fixtures.torrent(hash: String(repeating: "d", count: 40), title: "Step.Up.3D.2010.3D.HSBS.1080p")
        let gate = DiscoveryHold()
        let debrid = DiscoveryDebrid(cached: flat.infoHash)
        let model = try await makeModel(local: [
            DiscoveryIndexer(name: "Fast", rows: [flat]),
            DiscoveryIndexer(name: "Slow", rows: [stereo], gate: gate),
        ], debrid: debrid)
        defer { model.cancelInFlightWork(); Task { await gate.release() } }
        model.mediaItem = MediaItem(id: "tt1193631", type: .movie, title: "Step Up 3D", year: 2010)

        let search = Task { await model.searchTorrents() }
        #expect(await eventually { await gate.entered })
        let streamed = await eventually { model.torrentSearch.results.map(\.infoHash) == [flat.infoHash] }
        try #require(streamed, "the ready flat copy did not stream in: \(model.torrentSearch.results.map(\.title))")
        #expect(!model.torrentSearch.didSearch, "the search finished before the streamed row was judged")
        #expect(model.torrentSearch.threeDTitle == "Step Up 3D")
        #expect(model.threeDVersionCount == 0, "the flat copy was counted as 3D while the search streamed in")

        await gate.release()
        await search.value
        #expect(model.torrentSearch.didSearch)
        #expect(model.threeDVersionCount == 1, "only the layout copy is 3D: \(model.torrentSearch.allResultsSnapshot.map(\.title))")
    }

    @Test @MainActor func refusedIndexerReadyLinkStaysUnconfirmedWhenEarlierCacheCheckFinishes() async throws {
        let hash = String(repeating: "e", count: 40)
        let unchecked = Fixtures.torrent(hash: hash, title: "Fixture 1080p", indexerName: "First")
        var indexed = Fixtures.torrent(hash: hash, title: "Fixture 1080p", seeders: 500,
                                       cached: true, indexerName: "Second")
        indexed.cachedOnService = DebridServiceType.torBox.rawValue
        let cacheGate = DiscoveryHold()
        let indexerGate = DiscoveryHold()
        let debrid = DiscoveryDebrid(cached: hash, gate: cacheGate, refusesFirstReadyLink: true)
        let first = DiscoveryIndexer(name: "First", rows: [unchecked])
        let second = DiscoveryIndexer(name: "Second", rows: [indexed], gate: indexerGate)
        let model = try await makeModel(local: [first, second], debrid: debrid)
        defer {
            model.cancelInFlightWork()
            Task { await indexerGate.release(); await cacheGate.release() }
        }
        let picker = Task { await model.prepareEpisodeSourceSelection() }
        model.torrentSearch.beginPickerPresentation()
        try #require(await eventually { await cacheGate.entered })
        #expect(model.torrentSearch.results.isEmpty)
        await indexerGate.release()
        await picker.value
        #expect(model.torrentSearch.didSearch && model.isCheckingSourceAvailability)
        let selected = try #require(model.torrentSearch.results.first)
        try #require(selected.cachedOnService == DebridServiceType.torBox.rawValue)
        #expect(await model.resolveStream(torrent: selected, intent: .readyOnly) == nil)
        #expect(model.torrentSearch.results.isEmpty)

        await cacheGate.release()
        try #require(await eventually { !model.isDiscoveringSources })
        #expect(model.torrentSearch.results.isEmpty)
        #expect(model.unconfirmedSourceAvailabilityCount == 1)
        model.torrentSearch.setPickerScope(readyOnly: false)
        let retained = try #require(model.torrentSearch.results.first)
        #expect(retained.id == selected.id)
        #expect(retained.cacheAvailability == .unknown)
        #expect(SourceRowPolicy.primaryPlayAction(for: retained) == .playIfReady)

        model.retrySourceAvailability()
        try #require(await eventually { !model.isCheckingSourceAvailability })
        model.torrentSearch.setPickerScope(readyOnly: true)
        let rechecked = try #require(model.torrentSearch.results.first)
        #expect(rechecked.id == selected.id)
        #expect(await model.resolveStream(torrent: rechecked, intent: .readyOnly)?.fileName == "resolved.mp4")
        #expect(await debrid.probes == [[hash], [hash]])
        #expect(await debrid.resolved == [hash, hash])
        #expect(await first.searchCount == 1)
        #expect(await second.searchCount == 1)
    }

    @Test @MainActor func earlyIndexerCacheHitResolvesWhileOtherIndexerIsHeldAndPickerJoinsTheSearch() async throws {
        let early = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Early cache hit")
        let late = Fixtures.torrent(hash: String(repeating: "b", count: 40), title: "Later", cached: true)
        let gate = DiscoveryHold()
        let localEarly = DiscoveryIndexer(name: "Early indexer", rows: [early])
        let localSlow = DiscoveryIndexer(name: "Held indexer", rows: [late], gate: gate)
        let debrid = DiscoveryDebrid(cached: early.infoHash)
        let model = try await makeModel(local: [localEarly, localSlow], debrid: debrid)
        defer { model.cancelInFlightWork(); Task { await gate.release() } }

        var outcome: DetailPrimaryPlaybackSource?
        let play = Task { outcome = await model.resolvePrimaryPlaybackSource() }
        #expect(await eventually { await gate.entered })
        let picker = Task { await model.prepareEpisodeSourceSelection() }
        #expect(await eventually { outcome != nil })
        #expect(!model.torrentSearch.didSearch)
        #expect(model.isLoading(.torrentSearch))
        let received = await debrid.resolved
        #expect(received == [early.infoHash])
        if case .instant(let stream, _) = outcome {
            #expect(stream.fileName == "resolved.mp4")
        } else {
            Issue.record("The confirmed source should reach the player handoff before the held search ends")
        }

        await gate.release()
        await picker.value
        await play.value
        #expect(model.torrentSearch.didSearch)
        #expect(Set(model.torrentSearch.allResultsSnapshot.map(\.infoHash)) == Set([early.infoHash, late.infoHash]))
        #expect(model.torrentSearch.pickerSummary.instant == 2)
        #expect(await debrid.probes == [[early.infoHash]])
        #expect(await localEarly.searchCount == 1)
        #expect(await localSlow.searchCount == 1)
    }

    @Test(arguments: [false, true])
    @MainActor func laterConfirmedAvailabilityReachesPlayAndSourcesBehindAHeldCacheBatch(keepSearching: Bool) async throws {
        let early = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "First release")
        let later = Fixtures.torrent(hash: String(repeating: "b", count: 40), title: "Later ready release")
        let firstProbe = DiscoveryHold(), laterIndexer = DiscoveryHold(), lastIndexer = DiscoveryHold()
        let debrid = DiscoveryDebrid(cached: later.infoHash, gate: firstProbe, heldCacheHash: early.infoHash)
        let first = DiscoveryIndexer(name: "First indexer", rows: [early])
        let second = DiscoveryIndexer(name: "Later indexer", rows: [later], gate: laterIndexer)
        let last = DiscoveryIndexer(name: "Last indexer", rows: [], gate: lastIndexer)
        let model = try await makeModel(local: keepSearching ? [first, second, last] : [first, second],
                                       debrid: debrid, playbackMode: .apple)
        model.torrentSearch.beginPickerPresentation()
        let modelPlay = Task { await model.resolvePrimaryPlaybackSource() }
        var returned: DetailPrimaryPlaybackSource?
        let observe = Task { returned = await modelPlay.value }
        defer {
            modelPlay.cancel()
            model.cancelInFlightWork()
            Task { await firstProbe.release(); await laterIndexer.release(); await lastIndexer.release() }
        }
        try #require(await eventually { await firstProbe.entered })
        await laterIndexer.release()
        if keepSearching {
            try #require(await eventually { await lastIndexer.entered })
        } else {
            try #require(await eventually { model.torrentSearch.didSearch })
        }
        try #require(await eventually { returned != nil })
        if case .instant(let stream, _) = returned {
            #expect(stream.fileName == "resolved.mp4")
        } else { Issue.record("The later ready source must reach Details Play while the first batch is held.") }
        #expect(model.torrentSearch.results.map(\.infoHash) == [later.infoHash])
        #expect(model.torrentSearch.results.first?.cachedOnService == DebridServiceType.torBox.rawValue)
        #expect(model.isCheckingSourceAvailability)
        #expect(model.torrentSearch.didSearch == !keepSearching)
        #expect(await debrid.probes == [[early.infoHash], [later.infoHash]])
        #expect(await debrid.resolved == [later.infoHash])

        await firstProbe.release()
        await lastIndexer.release()
        await observe.value
        #expect(await eventually { !model.isDiscoveringSources })
        #expect(model.torrentSearch.results.map(\.infoHash) == [later.infoHash])
        #expect(model.torrentSearch.pickerSummary.instant == 1)
        #expect(await first.searchCount == 1)
        #expect(await second.searchCount == 1)
    }

    @Test @MainActor func failedEarlyServerHitWaitsForAnotherReadySourceWithinTheSamePlay() async throws {
        let localReady = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Fallback", cached: true)
        var serverReady = Fixtures.torrent(hash: String(repeating: "b", count: 40), title: "Expired", cached: true)
        serverReady.resolutionAuthority = .yawfStream
        let gate = DiscoveryHold(), server = DiscoveryServer(rows: [serverReady])
        let debrid = DiscoveryDebrid(cached: localReady.infoHash)
        let model = try await makeModel(local: [DiscoveryIndexer(name: "Fallback indexer", rows: [localReady], gate: gate)],
                                        debrid: debrid, server: server)
        defer { model.cancelInFlightWork(); Task { await gate.release() } }

        var outcome: DetailPrimaryPlaybackSource?
        let play = Task { outcome = await model.resolvePrimaryPlaybackSource() }
        #expect(await eventually { await server.attempts == 1 })
        #expect(outcome == nil)
        await gate.release()
        await play.value
        #expect(await debrid.resolved == [localReady.infoHash])
        #expect(await debrid.probes.isEmpty)
        if case .instant = outcome {} else { Issue.record("Expected ready fallback after expired server hit") }
    }

    @Test @MainActor func aHeldReadyLinkDoesNotBlockAnotherReadyCopy() async throws {
        let first = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Preferred ready",
                                     quality: .hd1080p, seeders: 500, cached: true)
        let fallback = Fixtures.torrent(hash: String(repeating: "b", count: 40), title: "Other ready",
                                        quality: .hd720p, cached: true)
        var notReady = Fixtures.torrent(hash: String(repeating: "c", count: 40), title: "Would need a transfer",
                                        quality: .uhd4k)
        notReady.cacheAvailability = .notCached
        let gate = DiscoveryHold()
        let provider = DiscoveryDebrid(cached: first.infoHash,
            fileNames: [first.infoHash: "late-ok.mp4", fallback.infoHash: "ready-now.mp4"],
            linkGates: [first.infoHash: gate])
        let model = try await makeModel(local: [DiscoveryIndexer(name: "Ready copies", rows: [first, fallback, notReady])],
                                        debrid: provider, playbackMode: .apple)
        defer { model.cancelInFlightWork(); Task { await gate.release() } }

        var outcome: DetailPrimaryPlaybackSource?
        let play = Task { outcome = await model.resolvePrimaryPlaybackSource() }
        #expect(await eventually { await gate.entered })
        let reachedFallbackWhileFirstLinkWasHeld = await eventually(iterations: 600) { outcome != nil }
        #expect(reachedFallbackWhileFirstLinkWasHeld)
        let beforeRelease = await provider.resolved
        #expect(beforeRelease == [first.infoHash, fallback.infoHash])
        await gate.release()
        await play.value

        if case .instant(let stream, _) = outcome {
            #expect(stream.fileName == "ready-now.mp4")
        } else { Issue.record("Expected the usable ready copy to win.") }
        #expect(await provider.probes.isEmpty)
        #expect(model.streams.map(\.fileName) == ["ready-now.mp4"])
        #expect(await eventually { await provider.cancelledLookups == [first.infoHash] })
        #expect(!model.isLoading(.streamResolution))
    }

    @Test(arguments: [true, false]) @MainActor
    func lateDirectLinkStartsBeforeTheCachedLookupReturns(matchingFormat: Bool) async throws {
        let preferred = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Preferred 1080p",
                                         quality: .hd1080p, seeders: 500, cached: true)
        var direct = preferred
        direct.infoHash = "direct-fixture"
        direct.magnetURI = nil
        if !matchingFormat { direct.quality = .hd720p }
        direct.cacheAvailability = .unknown
        direct.directStreamURL = "https://8.8.8.8/already-open.mp4"
        let indexerGate = DiscoveryHold()
        let lookupGate = DiscoveryHold()
        let provider = DiscoveryDebrid(cached: preferred.infoHash, linkGates: [preferred.infoHash: lookupGate])
        let model = try await makeModel(local: [
            DiscoveryIndexer(name: "Confirmed", rows: [preferred]),
            DiscoveryIndexer(name: "Direct", rows: [direct], gate: indexerGate)
        ], debrid: provider, playbackMode: .apple)
        defer {
            model.cancelInFlightWork()
            Task { await indexerGate.release(); await lookupGate.release() }
        }

        var outcome: DetailPrimaryPlaybackSource?
        let play = Task { outcome = await model.resolvePrimaryPlaybackSource() }
        #expect(await eventually { await lookupGate.entered })
        await indexerGate.release()
        #expect(await eventually(iterations: matchingFormat ? 150 : 260) { outcome != nil })
        if case .instant(let stream, _) = outcome {
            #expect(stream.fileName == "already-open.mp4")
        } else {
            Issue.record("A known direct link still had to wait for the held cached resolver.")
        }
        await lookupGate.release()
        await play.value
        #expect(await provider.resolved == [preferred.infoHash])
        #expect(await provider.probes.isEmpty)
        #expect(await eventually { await provider.cancelledLookups == [preferred.infoHash] })
        #expect(model.streams.map(\.fileName) == ["already-open.mp4"])
    }

    enum CachedBackupScenario: CaseIterable {
        case available, noLongerCached, explicitResume, slowerFormat
    }

    @Test(arguments: CachedBackupScenario.allCases) @MainActor
    func automaticPlayUsesOnlyAnEquivalentConfirmedBackupOnItsOwnProvider(_ scenario: CachedBackupScenario) async throws {
        var preferred = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Preferred", quality: .hd1080p,
            codec: .h264, seeders: 500, cached: true)
        preferred.cachedOnService = DebridServiceType.realDebrid.rawValue
        var alternate = Fixtures.torrent(hash: String(repeating: "b", count: 40), title: "Other confirmed copy",
            quality: scenario == .slowerFormat ? .hd720p : .hd1080p, codec: .h264, cached: true)
        alternate.cachedOnService = DebridServiceType.torBox.rawValue
        let (manager, first, backup, linkGate) = try await makeDebrid(hit: preferred.infoHash,
            preferredFile: "Preferred.H264.mp4", alternateIsReady: scenario != .noLongerCached,
            holdAlternate: false, holdPreferredLink: true, alternateHit: alternate.infoHash)
        let batchGate = DiscoveryHold()
        let model = try await makeModel(local: [
            DiscoveryIndexer(name: "First", rows: [preferred]),
            DiscoveryIndexer(name: "Later", rows: [alternate], gate: batchGate)
        ], debrid: manager, playbackMode: .apple)
        defer {
            model.cancelInFlightWork()
            Task { await batchGate.release(); await linkGate.release() }
        }

        var outcome: DetailPrimaryPlaybackSource?
        let play = Task { outcome = await model.resolvePrimaryPlaybackSource(isExplicitResume: scenario == .explicitResume) }
        try #require(await eventually { await linkGate.entered })
        await batchGate.release()
        if scenario == .available {
            #expect(await eventually(iterations: 180) { outcome != nil }, "Do not wait for the held primary link deadline.")
            #expect(await backup.adds == [alternate.infoHash])
            #expect(await backup.linkRequests == 1)
        } else if scenario == .noLongerCached {
            #expect(await eventually(iterations: 180) { await backup.requests == [[alternate.infoHash]] })
            #expect(await backup.adds.isEmpty)
            #expect(await backup.linkRequests == 0)
            #expect(outcome == nil)
        } else {
            // Give even the broader direct-link grace a chance to expire.
            try await Task.sleep(for: .milliseconds(1_450))
            #expect(await backup.requests.isEmpty)
            #expect(outcome == nil)
        }
        #expect(await first.requests == [[preferred.infoHash]], "A refused backup cannot hop onto the held provider.")
        #expect(await first.adds == [preferred.infoHash])
        await linkGate.release()
        await play.value
        let expected = scenario == .available ? alternate : preferred
        if case .instant(let stream, let release) = outcome {
            #expect(release.infoHash == expected.infoHash)
            #expect(stream.debridService == expected.cachedOnService)
            #expect(stream.recoveryContext?.reuseExistingTransferOnly == true)
        } else {
            Issue.record("No admitted confirmed-ready copy was returned.")
        }
        #expect(await first.removedTransfers == 0)
        #expect(await backup.removedTransfers == 0)
        #expect(model.streams.count == 1)
    }

    @Test @MainActor func explicitResumeDoesNotRaceAMatchingDirectCopy() async throws {
        let preferred = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Preferred 1080p",
                                         quality: .hd1080p, seeders: 500, cached: true)
        var direct = Fixtures.torrent(hash: "direct-fixture", title: "Direct 1080p")
        direct.directStreamURL = "https://8.8.8.8/other-copy.mp4"
        let indexerGate = DiscoveryHold()
        let lookupGate = DiscoveryHold()
        let provider = DiscoveryDebrid(cached: preferred.infoHash, linkGates: [preferred.infoHash: lookupGate])
        let model = try await makeModel(local: [
            DiscoveryIndexer(name: "Confirmed", rows: [preferred]),
            DiscoveryIndexer(name: "Direct", rows: [direct], gate: indexerGate),
        ], debrid: provider, playbackMode: .apple)
        defer {
            model.cancelInFlightWork()
            Task { await indexerGate.release(); await lookupGate.release() }
        }

        var outcome: DetailPrimaryPlaybackSource?
        let resume = Task { outcome = await model.resolvePrimaryPlaybackSource(isExplicitResume: true) }
        #expect(await eventually { await lookupGate.entered })
        await indexerGate.release()
        #expect(await eventually { model.torrentSearch.allResultsSnapshot.contains { $0.infoHash == direct.infoHash } })
        try await Task.sleep(for: .milliseconds(750))
        #expect(outcome == nil)
        await lookupGate.release()
        await resume.value
        if case .instant(let stream, _) = outcome {
            #expect(stream.fileName == "resolved.mp4")
        } else { Issue.record("Resume did not preserve the current ready-source order.") }
        #expect(await provider.resolved == [preferred.infoHash])
        #expect(model.streams.map(\.fileName) == ["resolved.mp4"])
    }

    @Test @MainActor func detailUsesACacheHitWhileAnotherServiceIsStillChecking() async throws {
        let hit = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Confirmed copy")
        let miss = Fixtures.torrent(hash: String(repeating: "b", count: 40), title: "Unconfirmed copy")
        let (manager, first, fallback, gate) = try await makeDebrid(hit: hit.infoHash)
        let model = try await makeModel(local: [DiscoveryIndexer(name: "Catalog", rows: [hit, miss])],
                                        debrid: manager, playbackMode: .apple)
        defer { model.cancelInFlightWork(); Task { await gate.release() } }

        var outcome: DetailPrimaryPlaybackSource?
        let play = Task { outcome = await model.resolvePrimaryPlaybackSource() }
        #expect(await eventually { await gate.entered })
        #expect(await eventually { outcome != nil })
        if case .instant(let stream, _) = outcome {
            #expect(stream.fileName == "Fixture.S01E02.H264.mp4")
            #expect(stream.debridService == DebridServiceType.realDebrid.rawValue)
        } else { Issue.record("Play waited for a second service after a confirmed hit.") }
        #expect(await eventually { model.torrentSearch.didSearch })
        #expect(model.torrentSearch.pickerSummary.instant == 1)
        #expect(model.torrentSearch.allResultsSnapshot.first { $0.infoHash == miss.infoHash }?.cacheAvailability == .unknown)
        #expect(await first.adds == [hit.infoHash])
        #expect(await fallback.requests == [[miss.infoHash]])
        #expect(await fallback.adds.isEmpty)
        #expect(model.isDiscoveringSources)

        await gate.release()
        await play.value
        #expect(await eventually { !model.isDiscoveringSources })
        #expect(model.torrentSearch.allResultsSnapshot.first { $0.infoHash == miss.infoHash }?.cacheAvailability == .notCached)
        #expect(model.torrentSearch.pickerSummary.instant == 1)
    }

    @Test(arguments: [true, false])
    @MainActor func upNextUsesTheConfirmedProviderWithoutWaitingForAnUnrelatedMiss(progressive: Bool) async throws {
        let hit = Fixtures.torrent(hash: String(repeating: "c", count: 40), title: "Fixture.S01E02.H264.mp4")
        let miss = Fixtures.torrent(hash: String(repeating: "d", count: 40), title: "Fixture.S01E02.Other")
        let (manager, first, fallback, gate) = try await makeDebrid(hit: hit.infoHash)
        let next = PlayerSessionRequest.NextEpisodeCandidate(
            episode: Episode(id: "next", mediaId: "tt2345612", seasonNumber: 1, episodeNumber: 2)
        )
        let resolver = PlayerEpisodeSourceResolver(local: manager, server: DiscoveryServer(rows: []))
        let continuation = PlayerEpisodeContinuation(discover: { _, publish in
            await publish([hit, miss])
            return [hit, miss]
        }, discoverCache: { hashes, onCachedBatch in
            try await manager.checkCacheAcrossServices(hashes: hashes, onCachedBatch: progressive ? onCachedBatch : nil)
        }, resolveSource: { row, episode in
            // Hold link resolution until the second provider has started.
            // This proves the early result doesn't depend on its completion.
            for _ in 0..<200 {
                if await gate.entered { return try await resolver.resolve(row, episode: episode, mediaId: "tt2345612") }
                try await Task.sleep(for: .milliseconds(10))
            }
            throw URLError(.timedOut)
        })
        defer { Task { await gate.release() } }

        var opened: StreamInfo?
        let play = Task { opened = try await continuation.resolve(next: next, preferences: .init(), playbackMode: .apple) }
        #expect(await eventually { await gate.entered })
        if progressive {
            #expect(await eventually { opened != nil })
        } else {
            #expect(opened == nil)
            #expect(await first.adds.isEmpty)
        }
        #expect(await fallback.requests == [[miss.infoHash]])
        #expect(await fallback.adds.isEmpty)
        await gate.release()
        try await play.value
        #expect(opened?.fileName == "Fixture.S01E02.H264.mp4")
        #expect(opened?.debridService == DebridServiceType.realDebrid.rawValue)
        #expect(await first.adds == [hit.infoHash])
        #expect(await first.selectedEpisodes == [.init(season: 1, episode: 2)!])
    }

    @Test @MainActor func detailPlayCanLinkTheBackupBeforeThePreferredServiceReplies() async throws {
        let hit = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Fixture.H264.mp4")
        let (manager, first, backup, gate) = try await makeDebrid(hit: hit.infoHash, preferredIsHeld: true)
        let model = try await makeModel(local: [DiscoveryIndexer(name: "Catalog", rows: [hit])],
                                        debrid: manager, playbackMode: .apple)
        defer { model.cancelInFlightWork(); Task { await gate.release() } }

        var outcome: DetailPrimaryPlaybackSource?
        let play = Task { outcome = await model.resolvePrimaryPlaybackSource() }
        #expect(await eventually { await gate.entered })
        #expect(await eventually { outcome != nil })
        if case .instant(let stream, _) = outcome {
            #expect(stream.fileName == "Fixture.S01E02.H264.mp4")
            #expect(stream.debridService == DebridServiceType.torBox.rawValue)
        } else {
            Issue.record("Play could not link the backup's ready copy with the preferred cache query still held.")
        }
        #expect(await first.adds.isEmpty)
        #expect(await backup.adds == [hit.infoHash])
        #expect(model.torrentSearch.allResultsSnapshot.first?.cachedOnService == DebridServiceType.torBox.rawValue)

        await gate.release()
        await play.value
        #expect(await eventually { !model.isDiscoveringSources })
        #expect(model.streams.count == 1)
    }

    @Test @MainActor func cancellingAfterTheFirstHitDoesNotStartAnotherProvider() async throws {
        let hit = String(repeating: "a", count: 40), miss = String(repeating: "b", count: 40)
        let (manager, first, fallback, gate) = try await makeDebrid(hit: hit)
        let delivering = DiscoveryHold()
        let probe = Task {
            try await manager.checkCacheAcrossServices(hashes: [hit, miss], onCachedBatch: { results in
                #expect(Set(results.keys) == [hit])
                #expect(results[hit]?.1 == .realDebrid)
                await delivering.wait()
            })
        }
        #expect(await eventually { await delivering.entered })
        probe.cancel()
        await delivering.release()
        await gate.release()
        await #expect(throws: CancellationError.self) { try await probe.value }
        #expect(await first.requests.count == 1)
        #expect(await fallback.requests.isEmpty)
    }

    #if os(visionOS)
    enum FinderProviderScenario: CaseIterable, Sendable {
        case expandedPlayer, expandedCandidates, windowed, hideCombined, unavailableAlternate

        var isExpanded: Bool { self == .expandedPlayer || self == .unavailableAlternate }
        var checksAlternate: Bool { self != .windowed }
        var usesAlternate: Bool { checksAlternate && self != .unavailableAlternate }
    }

    @Test(arguments: FinderProviderScenario.allCases)
    @MainActor func finderResolvesTheReadyCopyThatFitsItsScope(scenario: FinderProviderScenario) async throws {
        let mediaID = "tt2345612"
        let row = Fixtures.torrent(hash: String(repeating: "f", count: 40), title: "Fixture.S01E02",
                                   cached: true)
        let firstFile = scenario == .hideCombined ? "Fixture.S01E02-E03.mp4" : "Fixture.S01E02.SBS.mp4"
        let (manager, preferred, alternate, _) = try await makeDebrid(hit: row.infoHash, preferredFile: firstFile,
            alternateIsReady: scenario != .unavailableAlternate, holdAlternate: false)
        let index = DiscoveryIndexer(name: "Fixture", rows: [row])
        let mode: PlayerPlaybackMode = scenario.isExpanded ? .ksPlayerDirect : .apple
        let model = try await makeModel(local: [index], debrid: manager, playbackMode: mode)
        defer { model.cancelInFlightWork() }
        let session = PlayerSessionRequest(stream: Fixtures.stream(fileName: "Current.mp4"), mediaTitle: "Fixture",
            mediaId: mediaID, imdbId: mediaID, tmdbId: nil, posterPath: nil, backdropPath: nil,
            episodeId: "s1e2")
        let target = try #require(PlayerInSessionSourceTarget(session: session, episodeID: "s1e2"))
        let route = PlayerReadySourceFinderRoute(isExpanded: scenario.isExpanded, windowedMode: mode,
            onlyExpandedCandidates: scenario == .expandedCandidates)
        target.configure(model)
        route.apply(to: model.torrentSearch)
        if scenario == .hideCombined {
            model.torrentSearch.setPickerFilters(.init(instantOnly: true, hidesCombinedFiles: true))
        }
        await model.prepareEpisodeSourceSelection()
        let candidate = try #require(target.readyRows(in: model).first)
        try #require(candidate.infoHash == row.infoHash)
        let result = await target.resolve(candidate, in: model, ownsPage: { true })
        if case .ready(let stream) = result {
            let expectedFile = scenario.usesAlternate ? "Fixture.S01E02.H264.mp4" : firstFile
            #expect(stream.fileName == expectedFile, "Finder should pick a ready copy that fits this scope when one is available.")
            #expect(stream.recoveryContext?.resolvedDebridServiceType == (scenario.usesAlternate ? .torBox : .realDebrid))
            #expect(stream.recoveryContext?.episodeNumber == 2)
            #expect(stream.recoveryContext?.reuseExistingTransferOnly == true)
            if scenario == .unavailableAlternate {
                #expect(!PlayerEngineSelector().admitsAppleExpanded(stream))
            } else if route.requiresAppleExpanded {
                #expect(PlayerEngineSelector().admitsAppleExpanded(stream))
            }
            if scenario == .hideCombined {
                #expect(!model.torrentSearch.rejectsCombinedReadyFile(stream, for: candidate))
            }
        } else { Issue.record("Expected a compatible candidate or the preferred provider's specific refusal.") }
        let coordinate = try #require(EpisodePlaybackCoordinate(season: 1, episode: 2))
        #expect(await preferred.selectedEpisodes == [coordinate])
        #expect(await preferred.linkRequests == 1)
        #expect(await alternate.requests == (scenario.checksAlternate ? [[row.infoHash]] : []))
        #expect(await alternate.adds == (scenario.usesAlternate ? [row.infoHash] : []))
        #expect(await alternate.selectedEpisodes == (scenario.usesAlternate ? [coordinate] : []))
        #expect(await alternate.linkRequests == (scenario.usesAlternate ? 1 : 0))
        #expect(await preferred.removedTransfers == 0)
        #expect(await alternate.removedTransfers == 0)
        #expect(await index.searchCount == 1)
        #expect(model.selectedEpisode?.id == session.episodeId)
    }

    enum NextProviderScenario: CaseIterable, Sendable {
        case windowedNative, windowedStereo, windowedDirect, expanded, expandedCacheMiss, expandedOverLimit

        var expanded: Bool {
            switch self {
            case .expanded, .expandedCacheMiss, .expandedOverLimit: true
            default: false
            }
        }

        var stereo: Bool { expanded || self == .windowedStereo }
        var mode: PlayerPlaybackMode { expanded || self == .windowedDirect ? .ksPlayerDirect : .apple }
        var alternate: Bool { self == .windowedNative || self == .expanded }
        var cannotPlay: Bool { self == .expandedCacheMiss || self == .expandedOverLimit }
    }

    @Test(arguments: NextProviderScenario.allCases)
    @MainActor func queuedEpisodeChecksTheSameReadyReleaseForItsPresentation(scenario: NextProviderScenario) async throws {
        let mediaID = "tt2345612"
        let row = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Fixture.S01E02",
                                   cached: true)
        let firstFile = scenario.stereo ? "Fixture.S01E02.SBS.mp4" : "Fixture.S01E02.avi"
        let (manager, preferred, alternate, _) = try await makeDebrid(hit: row.infoHash, preferredFile: firstFile,
            alternateIsReady: scenario != .expandedCacheMiss, holdAlternate: false,
            alternateQuality: scenario == .expandedOverLimit ? .uhd4k : .hd1080p)
        let database = try DatabaseManager(inMemoryNamed: "next-provider-\(UUID().uuidString)")
        try await database.migrate()
        let secrets = TestSecretStore()
        let settings = SettingsManager(database: database, secretStore: secrets)
        try await settings.setString(key: SettingsKeys.playerPlaybackMode, value: scenario.mode.rawValue)
        try await settings.setString(key: SettingsKeys.sourceFilterMaximumQuality, value: VideoQuality.hd1080p.rawValue)
        let index = DiscoveryIndexer(name: "Fixture", rows: [row])
        let indexer = IndexerManager(database: database, secretStore: secrets, indexers: [index], hasInitialized: true)
        let app = AppState(database: database, secretStore: secrets, settingsManager: settings,
                           debridManager: manager, indexerManager: indexer)
        let episode = Episode(id: "next", mediaId: mediaID, seasonNumber: 1, episodeNumber: 2)
        let presentation: PlayerEpisodeContinuationPresentation = scenario.expanded ? .appleExpanded(UUID()) : .windowed

        do {
            let handoff = try await app.continueQueuedPlayerEpisode(next: .init(episode: episode), mediaId: mediaID,
                imdbId: mediaID, tmdbId: nil, title: "Fixture", scope: .standard, presentation: presentation)
            #expect(!scenario.cannotPlay)
            let expectedFile = scenario.alternate ? "Fixture.S01E02.H264.mp4" : firstFile
            let expectedService: DebridServiceType = scenario.alternate ? .torBox : .realDebrid
            #expect(handoff.stream.fileName == expectedFile)
            #expect(handoff.stream.recoveryContext?.resolvedFileName == expectedFile)
            #expect(handoff.stream.recoveryContext?.resolvedDebridServiceType == expectedService)
            #expect(handoff.stream.recoveryContext?.reuseExistingTransferOnly == true)
            #expect(handoff.stream.recoveryContext?.mediaID == mediaID)
            #expect(handoff.stream.recoveryContext?.episodeNumber == 2)
            #expect(handoff.resume == nil)
        } catch {
            #expect(scenario.cannotPlay && (error as? PlayerEpisodeContinuationError) == .sourceUnavailableInExpandedView,
                    "Only a ready alternate within the Expanded and quality limits can supply this handoff.")
        }
        let coordinate = try #require(EpisodePlaybackCoordinate(season: 1, episode: 2))
        let checksAlternate = scenario.alternate || scenario.cannotPlay
        let linksAlternate = checksAlternate && scenario != .expandedCacheMiss
        #expect(await preferred.selectedEpisodes == [coordinate])
        #expect(await preferred.linkRequests == 1)
        #expect(await alternate.requests == (checksAlternate ? [[row.infoHash]] : []))
        #expect(await alternate.adds == (linksAlternate ? [row.infoHash] : []))
        #expect(await alternate.selectedEpisodes == (linksAlternate ? [coordinate] : []))
        #expect(await alternate.linkRequests == (linksAlternate ? 1 : 0))
        #expect(await preferred.removedTransfers == 0)
        #expect(await alternate.removedTransfers == 0)
        #expect(await index.searchCount == 1)
        #expect(try await settings.getString(key: SettingsKeys.playerPlaybackMode) == scenario.mode.rawValue)
        #expect(app.activePlayerSession == nil)
    }

    enum QueuedCachedBackup: CaseIterable {
        case ready, cacheMiss, incompatibleExpanded
    }

    @Test(arguments: QueuedCachedBackup.allCases)
    @MainActor func queuedEpisodeCanUseADistinctConfirmedProviderWhileItsPreferredLinkIsHeld(_ scenario: QueuedCachedBackup) async throws {
        let mediaID = "tt2345612"
        let episode = Episode(id: "next", mediaId: mediaID, seasonNumber: 1, episodeNumber: 2)
        var preferredRow = Fixtures.torrent(hash: String(repeating: "e", count: 40), title: "Fixture.S01E02.First.H264",
            codec: .h264, seeders: 500, cached: true)
        preferredRow.cachedOnService = DebridServiceType.realDebrid.rawValue
        var backupRow = Fixtures.torrent(hash: String(repeating: "f", count: 40), title: "Fixture.S01E02.Other.H264",
            codec: .h264, cached: true)
        backupRow.cachedOnService = DebridServiceType.torBox.rawValue
        let (manager, first, backup, linkGate) = try await makeDebrid(hit: preferredRow.infoHash,
            preferredFile: "Preferred.S01E02.H264.mp4", alternateIsReady: scenario != .cacheMiss,
            holdAlternate: false, holdPreferredLink: true, alternateHit: backupRow.infoHash,
            alternateFile: scenario == .incompatibleExpanded ? "Other.S01E02.SBS.mp4" : "Other.S01E02.H264.mp4")
        let batchGate = DiscoveryHold()
        let database = try DatabaseManager(inMemoryNamed: "next-backup-\(UUID().uuidString)")
        try await database.migrate()
        let secrets = TestSecretStore()
        let settings = SettingsManager(database: database, secretStore: secrets)
        try await settings.setString(key: SettingsKeys.playerPlaybackMode, value: PlayerPlaybackMode.apple.rawValue)
        let indexer = IndexerManager(database: database, secretStore: secrets, indexers: [
            DiscoveryIndexer(name: "First", rows: [preferredRow]),
            DiscoveryIndexer(name: "Later", rows: [backupRow], gate: batchGate)
        ], hasInitialized: true)
        let app = AppState(database: database, secretStore: secrets, settingsManager: settings,
            debridManager: manager, indexerManager: indexer)

        var opened: StreamInfo?
        let pending = Task {
            opened = try await app.continueQueuedPlayerEpisode(next: .init(episode: episode), mediaId: mediaID,
                imdbId: mediaID, tmdbId: nil, title: "Fixture", scope: .standard,
                presentation: .appleExpanded(UUID())).stream
        }
        defer {
            pending.cancel()
            Task { await batchGate.release(); await linkGate.release() }
        }
        try #require(await eventually { await linkGate.entered })
        await batchGate.release()
        if scenario == .ready {
            #expect(await eventually(iterations: 180) { opened?.fileName == "Other.S01E02.H264.mp4" })
        } else if scenario == .cacheMiss {
            #expect(await eventually(iterations: 180) { await backup.requests == [[backupRow.infoHash]] })
            #expect(opened == nil)
        } else {
            #expect(await eventually(iterations: 180) { await backup.linkRequests == 1 })
            #expect(opened == nil)
        }
        #expect(await first.requests == [[preferredRow.infoHash]])
        #expect(await backup.requests == [[backupRow.infoHash]])
        await linkGate.release()
        try await pending.value
        let expectedService: DebridServiceType = scenario == .ready ? .torBox : .realDebrid
        #expect(opened?.recoveryContext?.resolvedDebridServiceType == expectedService)
        #expect(opened?.recoveryContext?.reuseExistingTransferOnly == true)
        #expect(opened?.recoveryContext?.episodeNumber == 2)
        #expect(opened?.recoveryContext?.mediaID == mediaID)
        #expect(await backup.adds == (scenario == .cacheMiss ? [] : [backupRow.infoHash]))
        let coordinate = try #require(EpisodePlaybackCoordinate(season: 1, episode: 2))
        #expect(await backup.selectedEpisodes == (scenario == .cacheMiss ? [] : [coordinate]))
        #expect(await first.removedTransfers == 0)
        #expect(await backup.removedTransfers == 0)
        #expect(app.activePlayerSession == nil)
    }

    @Test(arguments: [false, true], [false, true])
    @MainActor func queuedEpisodeChecksLimitsSavedWhileTheReadyLinkWasHeld(expanded: Bool, hasAlternate: Bool) async throws {
        let mediaID = "tt2345612"
        let first = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Fixture.S01E02.First",
            quality: .hd720p, seeders: 400, cached: true)
        var alternateRow = Fixtures.torrent(hash: String(repeating: "b", count: 40), title: "Fixture.S01E02.Alternate",
            quality: .hd720p, seeders: 10, cached: true)
        alternateRow.cachedOnService = DebridServiceType.torBox.rawValue
        let (debrid, preferred, alternate, gate) = try await makeDebrid(hit: first.infoHash,
            preferredFile: "Fixture.S01E02.2160p.mp4", alternateIsReady: hasAlternate, holdAlternate: false,
            alternateQuality: .hd720p, preferredQuality: .uhd4k, preferredBytes: 9_000_000_000,
            holdPreferredLink: true, alternateHit: alternateRow.infoHash)
        let database = try DatabaseManager(inMemoryNamed: "next-live-limits-\(UUID().uuidString)")
        try await database.migrate()
        let secrets = TestSecretStore()
        let settings = SettingsManager(database: database, secretStore: secrets)
        let mode: PlayerPlaybackMode = expanded ? .ksPlayerDirect : .apple
        try await settings.setString(key: SettingsKeys.playerPlaybackMode, value: mode.rawValue)
        let index = DiscoveryIndexer(name: "Fixtures", rows: hasAlternate ? [first, alternateRow] : [first])
        let indexer = IndexerManager(database: database, secretStore: secrets, indexers: [index], hasInitialized: true)
        let app = AppState(database: database, secretStore: secrets, settingsManager: settings,
            debridManager: debrid, indexerManager: indexer)
        let episode = Episode(id: "next", mediaId: mediaID, seasonNumber: 1, episodeNumber: 2)
        let presentation: PlayerEpisodeContinuationPresentation = expanded ? .appleExpanded(UUID()) : .windowed
        let operation = Task {
            try await app.continueQueuedPlayerEpisode(next: .init(episode: episode), mediaId: mediaID, imdbId: mediaID,
                tmdbId: nil, title: "Fixture", scope: .standard, presentation: presentation)
        }
        defer { operation.cancel(); Task { await gate.release() } }
        try #require(await eventually { await gate.entered })
        var filters = SourceFilterOptions.default
        if expanded {
            filters.maximumQuality = .hd720p
        } else {
            filters.preset = .custom
            filters.maximumSizeGB = 1
        }
        try await settings.saveSourceFilterOptions(filters)
        #expect(try await SourceFilterOptions.load(settings: settings) == filters)
        await gate.release()

        do {
            let handoff = try await operation.value
            #expect(hasAlternate)
            #expect(handoff.stream.quality == .hd720p)
            #expect(handoff.stream.recoveryContext?.infoHash == alternateRow.infoHash)
            #expect(handoff.stream.recoveryContext?.episodeNumber == 2)
            #expect(handoff.stream.recoveryContext?.reuseExistingTransferOnly == true)
            #expect(handoff.stream.recoveryContext?.resolvedDebridServiceType == .torBox)
            #expect(handoff.resume == nil && PlayerEngineSelector().admitsAppleExpanded(handoff.stream))
        } catch {
            #expect(!hasAlternate)
            if case .excluded? = error as? SourceFilterError {} else { Issue.record(error) }
        }
        #expect(await preferred.linkRequests == 1)
        #expect(await preferred.adds == [first.infoHash])
        #expect(await alternate.adds == (hasAlternate ? [alternateRow.infoHash] : []))
        #expect(await alternate.linkRequests == (hasAlternate ? 1 : 0))
        #expect(await preferred.removedTransfers == 0)
        #expect(await alternate.removedTransfers == 0)
        #expect(await index.searchCount == 1)
        #expect(try await settings.getString(key: SettingsKeys.playerPlaybackMode) == mode.rawValue)
        #expect(app.activePlayerSession == nil)
    }

    @Test(arguments: [PlayerPlaybackMode.apple, .ksPlayerDirect])
    @MainActor func sameReadyReleaseUsesAnAlternateProviderOnlyWhenAVPlayerNeedsIt(mode: PlayerPlaybackMode) async throws {
        let row = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Fixture.S01E02",
                                   cached: true)
        let (manager, preferred, alternate, _) = try await makeDebrid(hit: row.infoHash,
            preferredFile: "Fixture.S01E02.avi", alternateIsReady: true, holdAlternate: false)
        let index = DiscoveryIndexer(name: "Fixture", rows: [row])
        let model = try await makeModel(local: [index], debrid: manager, playbackMode: mode)
        let episode = Episode(id: "selected", mediaId: "tt2345612", seasonNumber: 1, episodeNumber: 2)
        model.mediaItem = MediaItem(id: episode.mediaId, type: .series, title: "Fixture")
        model.selectedEpisode = episode
        defer { model.cancelInFlightWork() }

        let outcome = await model.resolvePrimaryPlaybackSource()
        let wantsNative = mode == .apple
        if case .instant(let stream, _) = outcome {
            #expect(stream.fileName == (wantsNative ? "Fixture.S01E02.H264.mp4" : "Fixture.S01E02.avi"))
            #expect(stream.recoveryContext?.preferredService == (wantsNative ? .torBox : .realDebrid))
            #expect(stream.recoveryContext?.reuseExistingTransferOnly == true)
            #expect(stream.recoveryContext?.episodeNumber == 2)
            #expect(model.streams.map(\.fileName) == [stream.fileName])
        } else { Issue.record("The selected release had a ready file for the confirmed engine.") }
        let coordinate = try #require(EpisodePlaybackCoordinate(season: 1, episode: 2))
        #expect(await preferred.selectedEpisodes == [coordinate])
        #expect(await preferred.linkRequests == 1)
        #expect(await alternate.requests == (wantsNative ? [[row.infoHash]] : []))
        #expect(await alternate.selectedEpisodes == (wantsNative ? [coordinate] : []))
        #expect(await alternate.linkRequests == (wantsNative ? 1 : 0))
        #expect(await preferred.removedTransfers == 0)
        #expect(await alternate.removedTransfers == 0)
        #expect(await index.searchCount == 1)
        #expect(model.selectedEpisode?.id == episode.id)
    }

    @Test(arguments: [false, true])
    @MainActor func alternateReadyProviderDoesNotAddACacheMissOrWaitForAnUnfinishedLink(cacheConfirmed: Bool) async throws {
        let row = Fixtures.torrent(hash: String(repeating: "b", count: 40), title: "Fixture", cached: true)
        let (manager, preferred, alternate, gate) = try await makeDebrid(hit: row.infoHash,
            preferredFile: "Fixture.avi", alternateIsReady: cacheConfirmed, alternateLinkReady: false)
        await gate.release()
        let model = try await makeModel(local: [DiscoveryIndexer(name: "Fixture", rows: [row])],
                                        debrid: manager, playbackMode: .apple)
        defer { model.cancelInFlightWork() }

        if case .noReadySourceForPlaybackMode(.apple) = await model.resolvePrimaryPlaybackSource() {} else {
            Issue.record("Keep the AVPlayer refusal when the alternate cannot deliver instantly.")
        }
        #expect(model.streams.isEmpty)
        #expect(await preferred.linkRequests == 1)
        #expect(await alternate.requests == [[row.infoHash]])
        #expect(await alternate.adds == (cacheConfirmed ? [row.infoHash] : []))
        #expect(await alternate.linkRequests == (cacheConfirmed ? 1 : 0))
        #expect(await preferred.removedTransfers == 0)
        #expect(await alternate.removedTransfers == 0)
    }

    @Test @MainActor func engineChangeWhileTheAlternateIsPendingRetainsTheNowPlayablePreferredFile() async throws {
        let row = Fixtures.torrent(hash: String(repeating: "c", count: 40), title: "Fixture", cached: true)
        let (manager, preferred, alternate, gate) = try await makeDebrid(hit: row.infoHash,
            preferredFile: "Fixture.avi", alternateIsReady: true, holdAlternate: true)
        let (model, settings) = try await makeModelWithSettings(local: [DiscoveryIndexer(name: "Fixture", rows: [row])],
                                                               debrid: manager, playbackMode: .apple)
        defer { model.cancelInFlightWork(); Task { await gate.release() } }
        let action = Task { await model.resolvePrimaryPlaybackSource() }
        let reachedAlternate = await eventually { await gate.entered }
        #expect(reachedAlternate)
        try await settings.setString(key: SettingsKeys.playerPlaybackMode, value: PlayerPlaybackMode.ksPlayerDirect.rawValue)
        await gate.release()
        if case .instant(let stream, _) = await action.value {
            #expect(stream.fileName == "Fixture.avi")
            #expect(stream.recoveryContext?.preferredService == .realDebrid)
        } else { Issue.record("A pending native preference must yield to the newly saved Direct route.") }
        #expect(model.streams.map(\.fileName) == ["Fixture.avi"])
        #expect(await preferred.removedTransfers == 0)
        #expect(await alternate.removedTransfers == 0)
    }

    @Test @MainActor func cancelledAlternateCannotAddOrReplaceTheSelectedSource() async throws {
        let row = Fixtures.torrent(hash: String(repeating: "d", count: 40), title: "Fixture", cached: true)
        let (manager, preferred, alternate, gate) = try await makeDebrid(hit: row.infoHash,
            preferredFile: "Fixture.avi", alternateIsReady: true, holdAlternate: true)
        let model = try await makeModel(local: [DiscoveryIndexer(name: "Fixture", rows: [row])],
                                        debrid: manager, playbackMode: .apple)
        defer { model.cancelInFlightWork(); Task { await gate.release() } }
        let action = Task { await model.resolvePrimaryPlaybackSource() }
        let reachedAlternate = await eventually { await gate.entered }
        #expect(reachedAlternate)
        action.cancel()
        if case .superseded = await action.value {} else { Issue.record("Retired ready lookup produced an outcome.") }
        await gate.release()
        #expect(await eventually { await alternate.completedChecks == 1 })
        #expect(await alternate.adds.isEmpty)
        #expect(await preferred.removedTransfers == 0)
        #expect(await alternate.removedTransfers == 0)
        #expect(model.streams.isEmpty)
    }

    @Test(arguments: [PlayerPlaybackMode.apple, .ksPlayerDirect])
    @MainActor func oneTapUsesTheResolvedFileAndConfirmedModeWhileAnIndexerIsStillHeld(mode: PlayerPlaybackMode) async throws {
        let first = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "First claimed MP4",
                                     quality: .hd1080p, seeders: 500, cached: true)
        let next = Fixtures.torrent(hash: String(repeating: "b", count: 40), title: "Second ready",
                                    quality: .hd720p, cached: true)
        var waiting = Fixtures.torrent(hash: String(repeating: "c", count: 40), title: "Not ready", quality: .uhd4k)
        waiting.cacheAvailability = .notCached
        let gate = DiscoveryHold()
        let debrid = DiscoveryDebrid(cached: first.infoHash, fileNames: [first.infoHash: "actual-file.avi"])
        let model = try await makeModel(local: [
            DiscoveryIndexer(name: "Ready", rows: [waiting, first, next]),
            DiscoveryIndexer(name: "Slow", rows: [], gate: gate),
        ], debrid: debrid, playbackMode: mode)
        defer { model.cancelInFlightWork(); Task { await gate.release() } }

        var outcome: DetailPrimaryPlaybackSource?
        let play = Task { outcome = await model.resolvePrimaryPlaybackSource() }
        #expect(await eventually { await gate.entered })
        #expect(await eventually { outcome != nil })
        #expect(model.isLoading(.torrentSearch))
        let shouldSkipFirst = mode == .apple
        if case .instant(let stream, _) = outcome {
            #expect(stream.fileName == (shouldSkipFirst ? "resolved.mp4" : "actual-file.avi"))
        } else {
            Issue.record("Expected one of the ready files without waiting for all indexers.")
        }
        let resolved = await debrid.resolved
        #expect(resolved == (shouldSkipFirst ? [first.infoHash, next.infoHash] : [first.infoHash]))
        await gate.release()
        await play.value
    }

    @Test @MainActor func retainedInstantPlaySkipsAFileAlreadyRejectedBySavedAVPlayer() async throws {
        var legacy = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Claimed MP4",
            quality: .hd1080p, seeders: 500, cached: true)
        legacy.cachedOnService = DebridServiceType.realDebrid.rawValue
        let native = Fixtures.torrent(hash: String(repeating: "b", count: 40), title: "Other ready source",
            quality: .hd720p, cached: true)
        let index = DiscoveryIndexer(name: "Retained", rows: [legacy, native])
        let resolver = DiscoveryDebrid(cached: legacy.infoHash, fileNames: [legacy.infoHash: "resolved.avi"])
        let model = try await makeModel(local: [index], debrid: resolver, playbackMode: .apple)
        defer { model.cancelInFlightWork() }

        let picker = model.torrentSearch
        picker.beginPickerPresentation()
        picker.setPickerPlaybackRoute(.init(mode: .apple, allowsExternalPlayback: false), context: .title)

        guard case .instant(let first, _) = await model.resolvePrimaryPlaybackSource(),
              first.fileName == "resolved.mp4" else { Issue.record("First Play did not fall through to native."); return }
        #expect(await eventually { picker.didSearch })
        #expect(picker.results.map(\.infoHash) == [native.infoHash])
        #expect(picker.matchingBlockedReadyCount == 1)
        #expect(Set(picker.allResultsSnapshot.map(\.infoHash)) == Set([legacy.infoHash, native.infoHash]))

        guard case .instant(let second, _) = await model.resolvePrimaryPlaybackSource(),
              second.fileName == first.fileName else { Issue.record("Second Play should reuse the ready catalog."); return }
        #expect(await resolver.resolved == [legacy.infoHash, native.infoHash, native.infoHash])
        #expect(await index.searchCount == 1)

        await model.searchTorrents() // Search Again rechecks the release.
        #expect(picker.pickerSummary.instant == 2)
        #expect(await index.searchCount == 2)
    }

    @Test(arguments: PlayerPlaybackMode.allCases)
    @MainActor func aReadyReplyUsesTheEngineSavedWhileItsLinkWasPending(finalMode: PlayerPlaybackMode) async throws {
        let first = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "First confirmed copy",
            quality: .hd1080p, seeders: 500, cached: true)
        let next = Fixtures.torrent(hash: String(repeating: "b", count: 40), title: "Other confirmed copy",
            quality: .hd720p, cached: true)
        let pendingLink = DiscoveryHold(), pendingIndex = DiscoveryHold()
        let index = DiscoveryIndexer(name: "Ready copies", rows: [first, next])
        let resolver = DiscoveryDebrid(cached: first.infoHash, fileNames: [first.infoHash: "actual.avi"],
                                      linkGates: [first.infoHash: pendingLink])
        let (model, settings) = try await makeModelWithSettings(local: [
            index, DiscoveryIndexer(name: "Still checking", rows: [], gate: pendingIndex)
        ], debrid: resolver, playbackMode: finalMode == .apple ? .ksPlayerDirect : .apple)
        defer {
            model.cancelInFlightWork()
            Task { await pendingLink.release(); await pendingIndex.release() }
        }
        var result: DetailPrimaryPlaybackSource?
        let play = Task { result = await model.resolvePrimaryPlaybackSource() }
        defer { play.cancel() }
        try #require(await eventually { await pendingLink.entered && !Task.isCancelled })
        try #require(await eventually { await pendingIndex.entered })
        try await settings.setString(key: SettingsKeys.playerPlaybackMode, value: finalMode.rawValue)
        await pendingLink.release()
        try #require(await eventually { result != nil })
        let wantsAVPlayer = finalMode == .apple
        guard case .instant(let stream, _) = result else {
            Issue.record("The saved engine can play one of the confirmed copies.")
            return
        }
        #expect(stream.fileName == (wantsAVPlayer ? "resolved.mp4" : "actual.avi"))
        #expect(await resolver.resolved == (wantsAVPlayer ? [first.infoHash, next.infoHash] : [first.infoHash]))
        #expect(await index.searchCount == 1)
        #expect(model.isLoading(.torrentSearch))
        #expect(try await settings.getString(key: SettingsKeys.playerPlaybackMode) == finalMode.rawValue)
    }

    @Test(arguments: [false, true])
    @MainActor func pendingInstantPlayReranksTheDeliveredDirectFileOnARouteSave(useExternalPlayer: Bool) async throws {
        let direct = TorrentResult.fromSearch(infoHash: "direct-fixture", title: "Fixture 1080p",
            sizeBytes: 0, seeders: 200, leechers: 0, indexerName: "Fixture",
            directStreamURL: "https://8.8.8.8/ready.avi")
        let heldIndex = DiscoveryHold()
        let index = DiscoveryIndexer(name: "Direct file", rows: [direct])
        let debrid = DiscoveryDebrid(cached: "")
        let (model, settings) = try await makeModelWithSettings(local: [
            index, DiscoveryIndexer(name: "Held index", rows: [], gate: heldIndex)
        ], debrid: debrid, playbackMode: .apple)
        defer {
            model.cancelInFlightWork()
            Task { await heldIndex.release() }
        }
        let stream = try #require(direct.directStreamInfo)
        let initial = ReadyPlaybackModePolicy(mode: .apple, allowsExternalPlayback: false)
        let admitted = ReadyPlaybackModePolicy(mode: useExternalPlayer ? .apple : .ksPlayerDirect,
                                               allowsExternalPlayback: useExternalPlayer)
        try #require(initial.unavailableMode(for: stream) == .apple)
        try #require(admitted.unavailableMode(for: stream) == nil)

        var outcome: DetailPrimaryPlaybackSource?
        let play = Task { outcome = await model.resolvePrimaryPlaybackSource() }
        defer { play.cancel() }
        try #require(await eventually { await heldIndex.entered })
        try #require(await eventually { model.torrentSearch.pickerSummary.instant == 1 })
        // Let Play consume the known direct batch before the save. Nothing
        // else is delivered until cleanup releases the second indexer.
        try await Task.sleep(for: .milliseconds(100))
        #expect(outcome == nil)
        if useExternalPlayer {
            try await settings.setString(key: SettingsKeys.externalPlayerApp, value: ExternalPlayerApp.vlc.rawValue)
        } else {
            try await settings.setString(key: SettingsKeys.playerPlaybackMode, value: PlayerPlaybackMode.ksPlayerDirect.rawValue)
        }
        try #require(await eventually(iterations: 100) { outcome != nil })
        guard case .instant(let selected, _) = outcome else {
            Issue.record("The ready direct file should open under the new route while indexing is still held.")
            return
        }
        #expect(selected.fileName == "ready.avi")
        #expect(await index.searchCount == 1)
        #expect(model.isLoading(.torrentSearch))
        #expect(await debrid.probes.isEmpty)
        #expect(await debrid.resolved.isEmpty)
    }
    #endif

    @Test @MainActor func changingEpisodeWhileCheckingRejectsAnOldCacheResultAndOldSearchCompletion() async throws {
        let old = Fixtures.torrent(hash: String(repeating: "d", count: 40), title: "Fixture.S01E01")
        let probeGate = DiscoveryHold(), searchGate = DiscoveryHold()
        let debrid = DiscoveryDebrid(cached: old.infoHash, gate: probeGate)
        let model = try await makeModel(local: [
            DiscoveryIndexer(name: "Early indexer", rows: [old]),
            DiscoveryIndexer(name: "Held indexer", rows: [old], gate: searchGate)
        ], debrid: debrid)
        model.mediaItem = MediaItem(id: "tt2345612", type: .series, title: "Fixture")
        model.selectEpisode(Episode(id: "first", mediaId: "tt2345612", seasonNumber: 1, episodeNumber: 1))
        defer { model.cancelInFlightWork(); Task { await probeGate.release(); await searchGate.release() } }

        let play = Task { await model.resolvePrimaryPlaybackSource() }
        #expect(await eventually { await probeGate.entered })
        #expect(model.torrentSearch.results.isEmpty)
        model.selectEpisode(Episode(id: "second", mediaId: "tt2345612", seasonNumber: 1, episodeNumber: 2))
        await probeGate.release()
        await searchGate.release()
        let outcome = await play.value
        if case .superseded = outcome {} else { Issue.record("Old episode reached the current Play intent") }
        #expect(await debrid.resolved.isEmpty)
        #expect(model.torrentSearch.allResultsSnapshot.isEmpty)
        #expect(model.torrentSearch.lastSearchEpisodeId == nil)
        #expect(!model.isDiscoveringSources)
        #expect(!model.isLoading(.torrentSearch))
    }

    @Test(arguments: [true, false]) @MainActor
    func instantLimitChecksNewlyEligibleRowsWithoutRestartingTheSearch(holdSearch: Bool) async throws {
        let copy = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Fixture.2160p", quality: .uhd4k)
        let index = DiscoveryIndexer(name: "First", rows: [copy])
        let waiting = DiscoveryHold()
        let second = DiscoveryIndexer(name: "Second", rows: [], gate: holdSearch ? waiting : nil)
        let checking = DiscoveryHold()
        let debrid = DiscoveryDebrid(cached: copy.infoHash, gate: checking)
        let (model, settings) = try await makeModelWithSettings(local: [index, second], debrid: debrid)
        defer { model.cancelInFlightWork(); Task { await checking.release(); await waiting.release() } }
        var limits = SourceFilterOptions.default
        limits.instantStreamsOnly = true
        limits.maximumQuality = .hd1080p
        try await settings.saveSourceFilterOptions(limits)
        let search = Task { await model.searchTorrents() }
        if holdSearch {
            try #require(await eventually { await waiting.entered })
            try #require(await eventually { await index.searchCount == 1 })
        } else {
            await search.value
            #expect(model.torrentSearch.filteredResultCount == 1)
            try captureInstantPicker(model, name: "filtered")
        }
        #expect(await debrid.probes.isEmpty)
        limits.maximumQuality = nil
        try await settings.saveSourceFilterOptions(limits)
        let refreshed = await model.refreshSourceFilters()
        #expect(refreshed)
        try #require(await eventually { await checking.entered })
        #expect(model.torrentSearch.allResultsSnapshot.isEmpty)
        if !holdSearch {
            #expect(model.sourcePickerAvailability.readiness == .checking)
            try captureInstantPicker(model, name: "checking")
        }
        await checking.release()
        try #require(await eventually { model.torrentSearch.pickerSummary.instant == 1 })
        #expect(model.isLoading(.torrentSearch) == holdSearch)
        await waiting.release()
        await search.value
        #expect(model.torrentSearch.results.map(\.infoHash) == [copy.infoHash])
        #expect(model.torrentSearch.filteredResultCount == 0)
        #expect(await index.searchCount == 1)
        #expect(await debrid.probes == [[copy.infoHash]])
        #expect(await debrid.resolved.isEmpty)
    }

    @Test @MainActor func instantLimitFailedCheckCanRetryWithAnEmptyPicker() async throws {
        let unknown = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Fixture.1080p")
        let index = DiscoveryIndexer(name: "First", rows: [unknown])
        let debrid = DiscoveryDebrid(cached: "")
        let (model, settings) = try await makeModelWithSettings(local: [index], debrid: debrid)
        defer { model.cancelInFlightWork() }
        model.torrentSearch.beginPickerPresentation()
        var limits = SourceFilterOptions.default
        limits.instantStreamsOnly = true
        try await settings.saveSourceFilterOptions(limits)
        await model.searchTorrents()
        try #require(await eventually { !model.isCheckingSourceAvailability })
        #expect(model.sourcePickerAvailability.readiness == .unconfirmed)
        #expect(model.unconfirmedSourceAvailabilityCount == 1)
        #expect(model.torrentSearch.pickerSummary.total == 0)
        #expect(model.torrentSearch.filteredResultCount == 1)
        try captureInstantPicker(model, name: "retry")
        limits.instantStreamsOnly = false
        try await settings.saveSourceFilterOptions(limits)
        _ = await model.refreshSourceFilters()
        // The global limit no longer excludes the row. The separate Ready
        // tab still applies until the viewer asks for All Versions.
        #expect(model.torrentSearch.allResultsSnapshot.map(\.infoHash) == [unknown.infoHash])
        #expect(model.torrentSearch.offersVersionScopeChoice)
        #expect(model.torrentSearch.pickerFilters.instantOnly && model.torrentSearch.results.isEmpty)
        try captureInstantPicker(model, name: "relaxed-ready")
        model.torrentSearch.setPickerScope(readyOnly: false)
        #expect(model.torrentSearch.results.map(\.infoHash) == [unknown.infoHash])
        try captureInstantPicker(model, name: "relaxed-all")
        limits.instantStreamsOnly = true
        try await settings.saveSourceFilterOptions(limits)
        _ = await model.refreshSourceFilters()
        #expect(model.torrentSearch.results.isEmpty && model.unconfirmedSourceAvailabilityCount == 1)
        #expect(await debrid.probes.count == 1)
        await debrid.confirmCache(unknown.infoHash)
        model.retrySourceAvailability()
        try #require(await eventually { !model.isCheckingSourceAvailability && model.torrentSearch.pickerSummary.instant == 1 })
        #expect(model.unconfirmedSourceAvailabilityCount == 0)
        #expect(model.torrentSearch.results.map(\.infoHash) == [unknown.infoHash])
        try captureInstantPicker(model, name: "confirmed")
        #expect(await debrid.probes == [[unknown.infoHash], [unknown.infoHash]])
        #expect(await index.searchCount == 1)
        #expect(await debrid.resolved.isEmpty)
    }

    @MainActor private func captureInstantPicker(_ model: DetailViewModel, name: String) throws {
        #if os(visionOS)
        guard let root = ProcessInfo.processInfo.environment["VPSTUDIO_INSTANT_PICKER_OUTPUT"] else { return }
        let context = SourcePickerPlaybackContext.expandedEpisode
        model.torrentSearch.setPickerPlaybackRoute(context.retainedReadyRoute, context: context)
        let section = DetailTorrentsSection(viewModel: model, mediaType: .movie, streamResultsAnchor: "quiet",
            isPlayerOpening: .constant(false), playerOpeningError: .constant(nil), showsSectionHeading: false,
            playbackContext: context, onPlayTorrent: { _, _ in Issue.record("Unexpected action") })
            .fixedSize(horizontal: false, vertical: true)
            .padding().frame(width: 490, alignment: .topLeading)
            .background(.black)
            .environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, .accessibility5)
        let image = try #require(ImageRenderer(content: section).uiImage)
        try #require(image.pngData()).write(to: URL(fileURLWithPath: root).appending(path: "\(name).png"))
        #endif
    }

    @MainActor private func makeModel(local: [any TorrentIndexer], debrid: any DetailDebridManaging,
                                      server: DiscoveryServer = DiscoveryServer(rows: []),
                                      maximumQuality: VideoQuality? = nil,
                                      playbackMode: PlayerPlaybackMode? = nil) async throws -> DetailViewModel {
        try await makeModelWithSettings(local: local, debrid: debrid, server: server,
            maximumQuality: maximumQuality, playbackMode: playbackMode).0
    }

    @MainActor private func makeModelWithSettings(local: [any TorrentIndexer], debrid: any DetailDebridManaging,
                                                  server: DiscoveryServer = DiscoveryServer(rows: []),
                                                  maximumQuality: VideoQuality? = nil,
                                                  playbackMode: PlayerPlaybackMode? = nil,
                                                  database fixtureDatabase: DatabaseManager? = nil)
        async throws -> (DetailViewModel, SettingsManager) {
        let database = try fixtureDatabase ?? DatabaseManager(inMemoryNamed: "progressive-sources-\(UUID().uuidString)")
        try await database.migrate()
        let keys = TestSecretStore()
        let indexer = IndexerManager(database: database, secretStore: keys, indexers: local, hasInitialized: true)
        let settings = SettingsManager(database: database, secretStore: keys)
        if let maximumQuality {
            try await settings.setString(key: SettingsKeys.sourceFilterMaximumQuality, value: maximumQuality.rawValue)
        }
        if let playbackMode {
            try await settings.setString(key: SettingsKeys.playerPlaybackMode, value: playbackMode.rawValue)
        }
        let app = AppState(database: database, secretStore: keys, settingsManager: settings)
        let model = DetailViewModel(appState: app, indexerManager: indexer, debridManager: debrid,
                                    yawfStreamProvider: server, downloadManager: StubDownloadManager())
        model.mediaItem = MediaItem(id: "tt2345612", type: .movie, title: "Fixture")
        return (model, settings)
    }

    private func makeDebrid(hit: String, preferredIsHeld: Bool = false,
                            preferredFile: String = "Fixture.S01E02.H264.mp4", alternateIsReady: Bool = false,
                            alternateLinkReady: Bool = true, holdAlternate: Bool = true,
                            alternateQuality: VideoQuality = .hd1080p, preferredQuality: VideoQuality = .hd1080p,
                            preferredBytes: Int64 = 1_000, holdPreferredLink: Bool = false,
                            alternateHit: String? = nil, alternateFile: String = "Fixture.S01E02.H264.mp4") async throws
        -> (DebridManager, DiscoveryCacheProvider, DiscoveryCacheProvider, DiscoveryHold) {
        let database = try DatabaseManager(inMemoryNamed: "progressive-cache-\(UUID().uuidString)")
        try await database.migrate()
        let secrets = TestSecretStore(), gate = DiscoveryHold()
        let first = DiscoveryCacheProvider(serviceType: .realDebrid, cached: preferredIsHeld ? nil : hit,
            gate: preferredIsHeld ? gate : nil, fileName: preferredFile, quality: preferredQuality,
            linkGate: holdPreferredLink ? gate : nil, bytes: preferredBytes)
        let fallback = DiscoveryCacheProvider(serviceType: .torBox, cached: preferredIsHeld || alternateIsReady ? alternateHit ?? hit : nil,
                                              gate: preferredIsHeld || !holdAlternate ? nil : gate,
                                              fileName: alternateFile, linkReady: alternateLinkReady, quality: alternateQuality)
        for (priority, service) in [DebridServiceType.realDebrid, .torBox].enumerated() {
            let id = "cache-fixture-\(service.rawValue)"
            let key = SecretKey.debridToken(service: service, configId: id)
            try await secrets.setSecret("fixture-only", for: key)
            try await database.saveDebridConfig(DebridConfig(id: id, serviceType: service,
                apiTokenRef: SecretReference.encode(key: key), isActive: true, priority: priority))
        }
        let manager = DebridManager(database: database, secretStore: secrets,
                                    serviceFactory: { service, _ in service == .realDebrid ? first : fallback })
        return (manager, first, fallback, gate)
    }

    @MainActor private func eventually(iterations: Int = 200, _ check: () async -> Bool) async -> Bool {
        for _ in 0..<iterations {
            if await check() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }
}

private actor DiscoveryHold {
    private(set) var entered = false
    private var released = false
    private var waiter: CheckedContinuation<Void, Never>?

    func wait() async {
        entered = true
        if !released { await withCheckedContinuation { waiter = $0 } }
    }

    func release() {
        released = true
        waiter?.resume()
        waiter = nil
    }
}

private actor DiscoveryCacheProvider: DebridServiceProtocol {
    let serviceType: DebridServiceType
    let cached: String?
    let gate: DiscoveryHold?
    let fileName: String
    let linkReady: Bool
    let quality: VideoQuality
    let linkGate: DiscoveryHold?
    let bytes: Int64
    private(set) var requests: [[String]] = []
    private(set) var adds: [String] = []
    private(set) var selectedEpisodes: [EpisodePlaybackCoordinate] = []
    private(set) var completedChecks = 0
    private(set) var linkRequests = 0
    private(set) var removedTransfers = 0

    init(serviceType: DebridServiceType, cached: String? = nil, gate: DiscoveryHold? = nil,
         fileName: String = "Fixture.S01E02.H264.mp4", linkReady: Bool = true, quality: VideoQuality = .hd1080p,
         linkGate: DiscoveryHold? = nil, bytes: Int64 = 1_000) {
        self.serviceType = serviceType
        self.cached = cached
        self.gate = gate
        self.fileName = fileName
        self.linkReady = linkReady
        self.quality = quality
        self.linkGate = linkGate
        self.bytes = bytes
    }

    func validateToken() async throws -> Bool { true }
    func getAccountInfo() async throws -> DebridAccountInfo {
        DebridAccountInfo(username: "fixture", email: nil, premiumExpiry: nil, isPremium: true)
    }

    func checkCache(hashes: [String]) async throws -> [String: CacheStatus] {
        requests.append(hashes)
        await gate?.wait()
        completedChecks += 1
        return Dictionary(uniqueKeysWithValues: hashes.map { hash in
            (hash, hash == cached ? .cached(fileId: nil, fileName: nil, fileSize: nil) : .notCached)
        })
    }

    func addMagnet(hash: String) async throws -> String {
        adds.append(hash)
        guard hash == cached else { throw DebridError.fileNotReady("Unconfirmed fixture source") }
        return serviceType == .torBox ? "601" : "ready-fixture"
    }

    func selectFiles(torrentId: String, fileIds: [Int]) async throws {}
    func selectMatchingEpisodeFile(torrentId: String, seasonNumber: Int, episodeNumber: Int,
                                   resolvedFileNameHint: String?, resolvedFileSizeHint: Int64?) async throws -> Bool {
        guard let coordinate = EpisodePlaybackCoordinate(season: seasonNumber, episode: episodeNumber) else { return false }
        selectedEpisodes.append(coordinate)
        return seasonNumber == 1 && episodeNumber == 2
    }

    func getStreamURL(torrentId: String) async throws -> StreamInfo {
        linkRequests += 1
        await linkGate?.wait()
        guard linkReady else { throw DebridError.fileNotReady("The fixture link is still processing.") }
        var stream = Fixtures.stream(url: "https://93.184.216.34/ready", quality: quality, fileName: fileName, sizeBytes: bytes)
        stream.debridService = serviceType.rawValue
        return stream
    }

    func unrestrict(link: String) async throws -> URL { throw URLError(.unsupportedURL) }
    func cleanupRemoteTransfer(torrentId: String) async throws { removedTransfers += 1 }
}

private actor DiscoveryIndexer: TorrentIndexer {
    nonisolated let name: String
    let rows: [TorrentResult]
    let gate: DiscoveryHold?
    private(set) var searchCount = 0

    init(name: String, rows: [TorrentResult], gate: DiscoveryHold? = nil) {
        self.name = name
        self.rows = rows
        self.gate = gate
    }

    func search(imdbId: String, type: MediaType, season: Int?, episode: Int?) async throws -> [TorrentResult] {
        searchCount += 1
        await gate?.wait()
        return rows
    }

    func searchByQuery(query: String, type: MediaType) async throws -> [TorrentResult] { [] }
}

private actor DiscoveryDebrid: DetailDebridManaging {
    private(set) var cached: String
    func confirmCache(_ hash: String) { cached = hash }
    let gate: DiscoveryHold?
    let heldCacheHash: String?
    let fileNames: [String: String]
    let linkGates: [String: DiscoveryHold]
    let refusesFirstReadyLink: Bool
    private(set) var probes: [[String]] = []
    private(set) var resolved: [String] = []
    private(set) var cancelledLookups: [String] = []

    init(cached: String, gate: DiscoveryHold? = nil, heldCacheHash: String? = nil, fileNames: [String: String] = [:],
         linkGates: [String: DiscoveryHold] = [:], refusesFirstReadyLink: Bool = false) {
        self.cached = cached
        self.gate = gate
        self.heldCacheHash = heldCacheHash
        self.fileNames = fileNames
        self.linkGates = linkGates
        self.refusesFirstReadyLink = refusesFirstReadyLink
    }

    func checkCacheAcrossServices(hashes: [String]) async throws -> [String: (CacheStatus, DebridServiceType)] {
        probes.append(hashes)
        if heldCacheHash.map(hashes.contains) ?? true { await gate?.wait() }
        return hashes.contains(cached) ? [cached: (.cached(fileId: nil, fileName: nil, fileSize: nil), .torBox)] : [:]
    }

    func resolveStream(hash: String, preferredService: DebridServiceType?, magnetURI: String?,
                       seasonNumber: Int?, episodeNumber: Int?) async throws -> StreamInfo {
        Issue.record("First-ready playback must not wait for transfer completion")
        throw DebridError.fileNotReady("The fixture only accepts ready playback.")
    }

    func resolveInstantStream(hash: String, preferredService: DebridServiceType?, magnetURI: String?,
                              seasonNumber: Int?, episodeNumber: Int?) async throws -> StreamInfo {
        resolved.append(hash)
        if refusesFirstReadyLink, resolved.count == 1 {
            throw DebridError.fileNotReady("Indexer readiness no longer resolves.")
        }
        await linkGates[hash]?.wait()
        if Task.isCancelled { cancelledLookups.append(hash) }
        return Fixtures.stream(url: "https://8.8.8.8/resolved.mp4", fileName: fileNames[hash] ?? "resolved.mp4")
    }

    func unrestrict(link: String, serviceType: DebridServiceType) async throws -> StreamInfo {
        throw URLError(.unsupportedURL)
    }
}

private actor DiscoveryServer: DetailYAWFStreamProviding {
    let rows: [TorrentResult]
    let firstSearchGate: DiscoveryHold?
    let laterRows: [TorrentResult]?
    private(set) var attempts = 0
    private(set) var searches = 0
    private(set) var finishedFirstSearch = false

    init(rows: [TorrentResult], firstSearchGate: DiscoveryHold? = nil, laterRows: [TorrentResult]? = nil) {
        self.rows = rows
        self.firstSearchGate = firstSearchGate
        self.laterRows = laterRows
    }

    func search(imdbID: String, type: MediaType, season: Int?, episode: Int?, title: String?, year: Int?) async throws -> [TorrentResult] {
        searches += 1
        if searches == 1 {
            await firstSearchGate?.wait()
            finishedFirstSearch = true
            return rows
        }
        return laterRows ?? rows
    }

    func resolveStream(infoHash: String, preferredService: DebridServiceType?, mediaID: String?, mediaType: MediaType?,
                       seasonNumber: Int?, episodeNumber: Int?) async throws -> StreamInfo {
        Issue.record("Automatic Play must not call the wait-capable server resolver")
        throw URLError(.resourceUnavailable)
    }

    func resolveReadyStream(infoHash: String, preferredService: DebridServiceType?, mediaID: String?, mediaType: MediaType?,
                            seasonNumber: Int?, episodeNumber: Int?) async throws -> StreamInfo {
        attempts += 1
        throw URLError(.resourceUnavailable)
    }
}
