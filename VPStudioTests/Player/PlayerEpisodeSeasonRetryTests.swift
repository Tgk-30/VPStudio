import Foundation
import Testing
@testable import VPStudio

@MainActor
@Suite("Player episode guide retries the selected season")
struct PlayerEpisodeSeasonRetryTests {
    @Test func anEpisodeRequestCanRecoverEvenIfTheSeasonIndexWouldFail() async throws {
        let provider = Provider()
        let resumed = episode(3)
        let checkpoint = WatchHistory(id: "resume-guide-fixture", mediaId: resumed.mediaId,
            episodeId: resumed.id, title: "Guide fixture", progress: 87, duration: 240,
            watchedAt: .now, isCompleted: false)
        let model = PlayerEpisodeBrowserModel(preferredSeason: 2, currentEpisodeID: "guide-s2e1",
            makeCatalog: { await provider.makeCatalog() }, loadHistory: { episodes in
                episodes.contains(resumed) ? [resumed.id: checkpoint] : [:]
            })
        await model.load()
        #expect(model.playingSeason == 2 && model.selectedSeason == 2)
        await model.selectSeason(3)
        guard case .failed = model.phase else { Issue.record("Expected the requested season to fail"); return }
        #expect(model.selectedCatalogSeason?.name == "Season 3")

        await model.retryEpisodes()

        #expect(await provider.catalogReads == 2)
        #expect(await provider.seasonIndexReads == 1)
        #expect(await provider.episodeReads == [.init(connection: 1, season: 2),
            .init(connection: 1, season: 3), .init(connection: 2, season: 3)])
        #expect(model.phase == .loaded && model.episodes == [resumed])
        #expect(model.selectedSeason == 3 && model.playingSeason == 2)
        #expect(model.watchStates[resumed.id] == checkpoint)
        #expect(model.canChooseCatalogEpisode(resumed))
    }

    @Test func aFailedSeasonIndexStillRetriesTheWholeGuide() async {
        let provider = Provider(failsFirstIndex: true)
        let model = PlayerEpisodeBrowserModel(preferredSeason: 3,
            makeCatalog: { await provider.makeCatalog() }, loadHistory: { _ in [:] })
        await model.load()
        guard case .failed = model.phase else { Issue.record("Expected a season-index failure"); return }
        #expect(model.selectedCatalogSeason == nil)

        await model.retryEpisodes()

        #expect(await provider.seasonIndexReads == 2)
        #expect(await provider.episodeReads == [.init(connection: 2, season: 3)])
        #expect(model.phase == .loaded && model.episodes == [episode(3)])
    }

    @Test func aNewSeasonChoiceRetiresARetryHeldDuringProviderRefresh() async throws {
        let provider = Provider(holdsRetry: true)
        let model = PlayerEpisodeBrowserModel(preferredSeason: 2,
            makeCatalog: { await provider.makeCatalog() }, loadHistory: { _ in [:] })
        await model.load()
        await model.selectSeason(3)
        let retry = Task { await model.retryEpisodes() }
        let deadline = ContinuousClock.now + .seconds(2)
        while !(await provider.retryIsHeld), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        let held = await provider.retryIsHeld
        if held { await model.selectSeason(2) }
        await provider.releaseRetry()
        await retry.value

        #expect(held)
        #expect(model.phase == .loaded && model.selectedSeason == 2)
        #expect(model.episodes == [episode(2)])
        #expect(await provider.episodeReads == [.init(connection: 1, season: 2),
            .init(connection: 1, season: 3), .init(connection: 1, season: 2)])
    }

    @Test func theFailureNoticeRetriesTheVisibleSeasonRatherThanReloadingTheIndex() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let path = root.appending(path: "VPStudio/Views/Windows/Player/PlayerEpisodesSheet.swift")
        let source = try String(contentsOf: path, encoding: .utf8)
        #expect(source.contains("PlayerEpisodeCatalogFailureNotice(season: model.selectedCatalogSeason?.name"))
        let start = try #require(source.range(of: "private func reload()"))
        let end = try #require(source[start.upperBound...].range(of: "private func retryProgress()"))
        let retry = source[start.upperBound..<end.lowerBound]
        #expect(retry.contains("await model.retryEpisodes()"))
        #expect(!retry.contains("await model.load()"))
        #expect(retry.contains("guard model.phase != .loading, model.seasonRefresh != .checking else { return }"))
        #expect(source.contains("else if let target = missingNextSeasonTarget"))
        #expect(source.contains("guard missingNextSeasonTarget == target, resolvingEpisode == nil else { return }"))
    }

    @Test func retryChecksFreshRowsAfterAMissingOpenerWithoutDroppingTheVisibleSeason() async throws {
        let provider = PartialSeason()
        let resume = WatchHistory(id: "opener-position", mediaId: "guide-fixture", episodeId: "guide-s3e1",
            title: "Opener", progress: 73.25, duration: 240, watchedAt: .now, isCompleted: false)
        let later = WatchHistory(id: "later-position", mediaId: "guide-fixture", episodeId: "guide-s3e2",
            title: "Later", progress: 44, duration: 240, watchedAt: .now, isCompleted: false)
        let model = PlayerEpisodeBrowserModel(preferredSeason: 2, currentEpisodeID: "guide-s2e1",
            makeCatalog: { await provider.makeCatalog() }, loadHistory: { rows in
                let ids = Set(rows.map(\.id))
                return [resume, later].reduce(into: [:]) { result, history in
                    if let id = history.episodeId, ids.contains(id) { result[id] = history }
                }
            })
        await model.load()
        let opener = try #require(model.nextSeasonTarget(for: .init(episode: episode(3))))
        await model.selectSeason(3)
        #expect(model.episodeID(for: opener) == nil)
        #expect(model.episodes.map(\.id) == ["guide-s3e2"])

        let firstCheck = Task { await model.retryEpisodes() }
        let deadline = ContinuousClock.now + .seconds(2)
        while !(await provider.isHeld), ContinuousClock.now < deadline { await Task.yield() }
        #expect(await provider.isHeld)
        #expect(model.phase == .loaded && model.episodes.map(\.id) == ["guide-s3e2"])
        #expect(model.watchStates["guide-s3e2"] == later)
        #expect(model.seasonRefresh == .checking)
        await provider.release()
        await firstCheck.value
        #expect(model.phase == .loaded && model.episodes.map(\.id) == ["guide-s3e2"])
        #expect(model.seasonRefresh == .failed("The episode guide took too long to respond. Try again."))
        #expect(model.watchStates["guide-s3e2"] == later)

        await model.retryEpisodes()

        #expect(model.episodeID(for: opener) == "guide-s3e1")
        #expect(model.selectedSeason == 3 && model.playingSeason == 2)
        #expect(model.watchStates["guide-s3e1"] == resume && model.watchStates["guide-s3e2"] == later)
        #expect(model.seasonRefresh == .idle)
        #expect(await provider.indexReads == 1)
        #expect(await provider.reads == [.init(season: 2, refresh: nil), .init(season: 3, refresh: nil),
            .init(season: 3, refresh: 3), .init(season: 3, refresh: 3)])
    }

    @Test func aFailedSeasonCheckCompletesProgressForTheRetainedRows() async throws {
        let provider = PartialSeason()
        let checkpoint = WatchHistory(id: "held-position", mediaId: "guide-fixture", episodeId: "guide-s3e2",
            title: "Later", progress: 44, duration: 240, watchedAt: .now, isCompleted: false)
        let history = HeldHistory(checkpoint: checkpoint)
        let model = PlayerEpisodeBrowserModel(preferredSeason: 2, currentEpisodeID: "guide-s2e1",
            makeCatalog: { await provider.makeCatalog() }, loadHistory: { await history.watchStates($0) })
        await model.load()
        let select = Task { await model.selectSeason(3) }
        let historyDeadline = ContinuousClock.now + .seconds(2)
        while !(await history.isHeld), ContinuousClock.now < historyDeadline { await Task.yield() }
        #expect(await history.isHeld)
        #expect(model.phase == .loaded && model.historyAvailability == .checking)
        let retry = Task { await model.retryEpisodes() }
        let retryDeadline = ContinuousClock.now + .seconds(2)
        while !(await provider.isHeld), ContinuousClock.now < retryDeadline { await Task.yield() }
        #expect(await provider.isHeld)
        await provider.release()
        await retry.value
        await history.release()
        await select.value

        #expect(model.seasonRefresh != .idle)
        #expect(model.phase == .loaded && model.historyAvailability == .confirmed)
        #expect(model.watchStates["guide-s3e2"] == checkpoint)
        #expect(await history.reads == 2)
    }

    @Test(arguments: [false, true], [false, true])
    func guestChangesKeepTheSeasonRefreshAndOnlyCheckProgressForItsFinalRows(returnsToProfile: Bool, fails: Bool) async throws {
        let provider = PartialSeason(firstRefreshFails: fails)
        defer { Task { await provider.release() } }
        let opener = "guide-s3e1", later = "guide-s3e2"
        var historyReads: [[String]] = []
        let model = PlayerEpisodeBrowserModel(preferredSeason: 2, currentEpisodeID: "guide-s2e1",
            makeCatalog: { await provider.makeCatalog() }, loadHistory: { rows in
                guard rows.first?.seasonNumber == 3 else { return [:] }
                let IDs = rows.map(\.id)
                historyReads.append(IDs)
                let seconds = historyReads.count == 1 ? 72.0 : 97.0
                return Dictionary(uniqueKeysWithValues: rows.map { row in
                    (row.id, WatchHistory(id: "position-\(row.id)", mediaId: row.mediaId,
                        episodeId: row.id, title: row.title ?? "Guide fixture", progress: seconds,
                        duration: 240, watchedAt: .now, isCompleted: false))
                })
            })
        await model.load()
        await model.selectSeason(3)
        #expect(model.watchStates[later]?.progress == 72)
        let retry = Task { await model.retryEpisodes() }
        let deadline = ContinuousClock.now + .seconds(2)
        while !(await provider.isHeld), ContinuousClock.now < deadline { await Task.yield() }
        #expect(await provider.isHeld)

        model.setIncludesProgress(false)
        await model.resumeCatalog()
        #expect(!model.includesProgress && model.watchStates.isEmpty)
        #expect(model.seasonRefresh == .checking && model.selectedSeason == 3)
        #expect(model.historyAvailability == .confirmed)
        if returnsToProfile {
            model.setIncludesProgress(true)
            await model.resumeCatalog()
            #expect(model.historyAvailability == .checking && model.watchStates.isEmpty)
            #expect(model.seasonRefresh == .checking)
            if let visible = model.episodes.first {
                #expect(!model.canChooseCatalogEpisode(visible))
                #expect(model.canChooseCatalogEpisode(visible, choice: .startOver))
            }
        }
        #expect(historyReads == [[later]])
        await provider.release()
        await retry.value

        let expected = fails ? [later] : [opener, later]
        #expect(model.phase == .loaded && model.selectedSeason == 3 && model.playingSeason == 2)
        #expect(model.episodes.map(\.id) == expected)
        if fails {
            #expect(model.seasonRefresh == .failed("The episode guide took too long to respond. Try again."))
        } else {
            #expect(model.seasonRefresh == .idle)
        }
        #expect(model.historyAvailability == .confirmed)
        if returnsToProfile {
            #expect(historyReads == [[later], expected])
            #expect(Set(model.watchStates.keys) == Set(expected) && model.watchStates[later]?.progress == 97)
        } else {
            #expect(historyReads == [[later]] && model.watchStates.isEmpty)
        }
        #expect(await provider.indexReads == 1)
        #expect(await provider.reads == [.init(season: 2, refresh: nil), .init(season: 3, refresh: nil),
            .init(season: 3, refresh: 3)])
    }

    @Test func progressRetryDoesNotCancelTheCatalogTask() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        var path = root.appending(path: "VPStudio/Views/Windows/Player/PlayerEpisodesSheet.swift")
        #if VPSTUDIO_EPISODE_PROGRESS_OWNERSHIP_BASELINE
        if let baseline = ProcessInfo.processInfo.environment["VPSTUDIO_EPISODE_PROGRESS_BASELINE_SOURCE"] {
            path = URL(fileURLWithPath: baseline)
        }
        #endif
        let source = try String(contentsOf: path, encoding: .utf8)
        let start = try #require(source.range(of: "private func retryProgress()"))
        let end = try #require(source[start.upperBound...].range(of: "private func selectSeason("))
        let retry = source[start.upperBound..<end.lowerBound]
        #expect(!retry.contains("seasonTask"))
        #expect(retry.contains("progressRetryID = UUID()"))
        #expect(retry.contains("model.seasonRefresh != .checking"))
        #expect(source.contains(".task(id: progressRetry)"))
        #expect(source.contains("availability: model.seasonRefresh == .checking ? .checking : model.historyAvailability"))
    }

    private nonisolated func episode(_ season: Int) -> Episode {
        Episode(id: "guide-s\(season)e1", mediaId: "guide-fixture", seasonNumber: season,
            episodeNumber: 1, title: "Episode One")
    }

    private actor PartialSeason {
        struct Read: Equatable { let season: Int; let refresh: Int? }
        let firstRefreshFails: Bool
        private(set) var reads: [Read] = []
        private(set) var indexReads = 0
        private var gate: CheckedContinuation<Void, Never>?
        private var released = false
        var isHeld: Bool { gate != nil }

        init(firstRefreshFails: Bool = true) { self.firstRefreshFails = firstRefreshFails }

        func makeCatalog() -> PlayerEpisodeCatalog {
            .init(episodes: { try await self.episodes($0) }, seasons: { await self.seasons() })
        }

        func release() {
            released = true
            gate?.resume()
            gate = nil
        }

        private func seasons() -> [Season] {
            indexReads += 1
            return [Season(id: 2, seasonNumber: 2, name: "Season 2", episodeCount: 1),
                    Season(id: 3, seasonNumber: 3, name: "Season 3", episodeCount: 2)]
        }

        private func episodes(_ season: Int) async throws -> [Episode] {
            let refresh = EpisodeCatalogReadPolicy.freshSeason
            reads.append(.init(season: season, refresh: refresh))
            func row(_ number: Int) -> Episode {
                Episode(id: "guide-s\(season)e\(number)", mediaId: "guide-fixture", seasonNumber: season,
                    episodeNumber: number, title: number == 1 ? "Episode One" : "Episode Two")
            }
            guard season == 3 else { return [row(1)] }
            let firstRetry = reads.count == 3
            if firstRetry, !released { await withCheckedContinuation { gate = $0 } }
            guard refresh == season else { return [row(2)] }
            if firstRetry, firstRefreshFails { throw URLError(.timedOut) }
            return [row(1), row(2)]
        }
    }

    private actor HeldHistory {
        let checkpoint: WatchHistory
        private(set) var reads = 0
        private var gate: CheckedContinuation<Void, Never>?
        private var released = false
        var isHeld: Bool { gate != nil }

        init(checkpoint: WatchHistory) { self.checkpoint = checkpoint }

        func watchStates(_ rows: [Episode]) async -> [String: WatchHistory] {
            guard let id = checkpoint.episodeId, rows.contains(where: { $0.id == id }) else { return [:] }
            reads += 1
            if reads == 1, !released { await withCheckedContinuation { gate = $0 } }
            return [id: checkpoint]
        }

        func release() {
            released = true
            gate?.resume()
            gate = nil
        }
    }

    private actor Provider {
        struct Read: Equatable {
            let connection: Int
            let season: Int
        }

        let failsFirstIndex: Bool
        let holdsRetry: Bool
        private(set) var catalogReads = 0
        private(set) var seasonIndexReads = 0
        private(set) var episodeReads: [Read] = []
        private var retryGate: CheckedContinuation<Void, Never>?
        private var retryReleased = false

        init(failsFirstIndex: Bool = false, holdsRetry: Bool = false) {
            self.failsFirstIndex = failsFirstIndex
            self.holdsRetry = holdsRetry
        }

        func makeCatalog() async -> PlayerEpisodeCatalog {
            catalogReads += 1
            let connection = catalogReads
            if connection == 2, holdsRetry, !retryReleased {
                await withCheckedContinuation { retryGate = $0 }
            }
            return PlayerEpisodeCatalog(episodes: { try await self.episodes(connection, $0) },
                seasons: { try await self.seasons(connection) })
        }

        var retryIsHeld: Bool { retryGate != nil }

        func releaseRetry() {
            retryReleased = true
            retryGate?.resume()
            retryGate = nil
        }

        private func seasons(_ connection: Int) throws -> [Season] {
            seasonIndexReads += 1
            guard (connection == 1) != failsFirstIndex else { throw URLError(.cannotConnectToHost) }
            return [2, 3].map { Season(id: $0, seasonNumber: $0, name: "Season \($0)", episodeCount: 1) }
        }

        private func episodes(_ connection: Int, _ season: Int) throws -> [Episode] {
            episodeReads.append(.init(connection: connection, season: season))
            if connection == 1, season == 3 { throw URLError(.timedOut) }
            return [Episode(id: "guide-s\(season)e1", mediaId: "guide-fixture", seasonNumber: season,
                episodeNumber: 1, title: "Episode One")]
        }
    }
}
