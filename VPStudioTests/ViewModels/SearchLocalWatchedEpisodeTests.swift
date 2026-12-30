import Foundation
import Testing
#if os(visionOS)
import SwiftUI
import UIKit
#endif
@testable import VPStudio

@Suite("Continue a locally watched series from Search")
@MainActor
struct SearchLocalWatchedEpisodeTests {
    private let query = "bleach thousand year blood wars"
    private let title = MediaPreview(id: "series-omdb-tt14986406", type: .series,
        title: "Bleach: Thousand-Year Blood War", year: 2022)
    private let watchedAt = Date(timeIntervalSince1970: 1_770_000_000)

    @Test func finishedEpisodeRetainsItsDetailsAndOffersOnlyTheExactAiredSuccessor() async throws {
        let database = try await completedSeries()
        // The existing Resume route properly rejects a completed episode.
        #expect(try await SearchSpotlightResume.load(spotlight: title, query: query, database: database) == nil)
        let watched = try #require(try await SearchSpotlightWatchedEpisode.load(
            spotlight: title, query: query, database: database))
        #expect(watched.label == "S2 · E5 · The Last Stand")
        #expect(watched.destination.episodeId == "omdb-tt2901115")
        #expect(watched.destination.episodeStillPath == "/chapter-five.jpg")
        let next = episode(2, 6, title: "Before the Dawn")
        let guide = Guide(episodes: [2: [episode(2, 5), next]])
        let model = SearchViewModel(metadataService: guide)
        let following = try #require(try await model.loadSpotlightSuccessor(watched, stillOwnsRead: { true }))
        let destination = watched.nextDestination(following)
        #expect(destination.id == title.id)
        #expect(destination.episodeId == next.id && destination.seasonNumber == 2 && destination.episodeNumber == 6)
        #expect(destination.episodeTitle == "Before the Dawn")
        #expect(await guide.requests == [.episodes(title.id, 2)])
        #expect(try await watched.isCurrent(query: query, database: database))
        #expect(try await database.fetchDownloadTasks().isEmpty)
    }

    @Test func finaleUsesTheNextSeasonsOpenerOnlyWithACompleteGuide() async throws {
        let database = try await completedSeries()
        let watched = try #require(try await SearchSpotlightWatchedEpisode.load(
            spotlight: title, query: query, database: database))
        let next = episode(3, 1)
        let guide = Guide(episodes: [2: [episode(2, 5)], 3: [next]], seasons: [
            season(2, count: 5), season(3, count: 8)
        ])
        #expect(try await watched.next(using: guide, stillOwnsRead: { true }) == next)
        #expect(await guide.requests == [.episodes(title.id, 2), .seasons(title.id), .episodes(title.id, 3)])
        let incomplete = Guide(episodes: [2: [episode(2, 5)], 3: [next]], seasons: [
            season(2, count: 6), season(3, count: 8)
        ])
        #expect(try await watched.next(using: incomplete, stillOwnsRead: { true }) == nil)
        #expect(await incomplete.requests == [.episodes(title.id, 2), .seasons(title.id)])
    }

    @Test func alreadyVerifiedAiredPremiereOpensWithoutAnotherGuideCallOrDownload() async throws {
        let premiere = episode(3, 1, title: "The Opening", airDate: "2024-05-03")
        let database = try await completedSeries(next: premiere)
        let persisted = try #require(try await database.fetchDownloadedPlayNextTarget(mediaID: title.id))
        #expect(persisted.episode.id == premiere.id)
        let watched = try #require(try await SearchSpotlightWatchedEpisode.load(
            spotlight: title, query: query, database: database))
        let guide = Guide(episodes: [:])
        let model = SearchViewModel(metadataService: guide)
        let next = try #require(try await model.loadSpotlightSuccessor(watched, stillOwnsRead: { true }))
        #expect(next.id == premiere.id && next.airDate == premiere.airDate && next.title == premiere.title)
        #expect(next == watched.airedSavedSuccessor())
        #expect(try await watched.next(using: nil, stillOwnsRead: { true }) == next)
        #expect(try await watched.canOfferNext(next, query: query, database: database))
        #expect(await guide.requests.isEmpty)
        #expect(try await database.fetchDownloadTasks().isEmpty)
        print("QA_SAVED_SEARCH_AIRING saved=S3E1 guideRequests=\(await guide.requests.count)")

        // First opening the exact successor below the resume threshold
        // retains the Play Next handoff, just as Home and Downloads do.
        try await database.saveWatchHistory(history(premiere, progress: 0.25, offset: 2, completed: false),
            catalogEpisode: premiere)
        #expect(try await SearchSpotlightResume.load(spotlight: title, query: query, database: database) == nil)
        #expect(try await watched.canOfferNext(next, query: query, database: database))

        // A later watch of that episode wins even though the original
        // button still carries a valid coordinate and saved preview.
        try await database.saveWatchHistory(history(premiere, progress: 86, offset: 5, completed: false),
            catalogEpisode: premiere)
        #expect(try await watched.canOfferNext(next, query: query, database: database) == false)
        #expect(try await SearchSpotlightWatchedEpisode.load(spotlight: title, query: query, database: database) == nil)
    }

    @Test func aManualMarkAdvancesOnlyWithTheSharedVerifiedSuccessorAndAiringEvidence() async throws {
        let next = episode(2, 6, title: "Before the Dawn")
        let noGuide = try await completedSeries(progress: 1)
        #expect(try await SearchSpotlightWatchedEpisode.load(spotlight: title, query: query, database: noGuide) == nil)
        let saved = try await completedSeries(progress: 1, next: next)
        let watched = try #require(try await SearchSpotlightWatchedEpisode.load(
            spotlight: title, query: query, database: saved))
        #expect(watched.history.progress == 1)
        #expect(watched.airedSavedSuccessor()?.id == next.id)
        let unknown = try await completedSeries(progress: 1, next: episode(2, 6, airDate: nil))
        let pending = try #require(try await SearchSpotlightWatchedEpisode.load(
            spotlight: title, query: query, database: unknown))
        #expect(pending.airedSavedSuccessor() == nil)
        #expect(try await pending.next(using: nil, stillOwnsRead: { true }) == nil)
        let future = try await completedSeries(next: episode(2, 6, airDate: "2099-01-01"))
        let upcoming = try #require(try await SearchSpotlightWatchedEpisode.load(
            spotlight: title, query: query, database: future))
        #expect(upcoming.airedSavedSuccessor() == nil)
    }

    @Test func freshGuideCannotResurrectAnAlreadyWatchedNextEpisode() async throws {
        let next = episode(2, 6, title: "Before the Dawn")
        let database = try await completedSeries(next: next)
        let initial = try #require(try await SearchSpotlightWatchedEpisode.load(
            spotlight: title, query: query, database: database))
        // Prior playback of E6 must block Up Next even if E5 is still
        // the latest completed episode and the provider confirms E6.
        try await database.saveWatchHistory(history(next, progress: 1_371, offset: -140, completed: true),
            catalogEpisode: next)
        #expect(try await initial.canOfferNext(next, query: query, database: database) == false)
        let refreshed = try #require(try await SearchSpotlightWatchedEpisode.load(
            spotlight: title, query: query, database: database))
        #expect(refreshed.destination.episodeId == episode(2, 5).id)
        #expect(refreshed.airedSavedSuccessor() == nil)
        let guide = Guide(episodes: [2: [episode(2, 5), next]])
        let candidate = try #require(try await refreshed.next(using: guide, stillOwnsRead: { true }))
        #expect(candidate.id == next.id)
        #expect(try await refreshed.canOfferNext(candidate, query: query, database: database) == false)
    }

    @Test func wrongGappedConflictingAndUnairedRowsNeverBecomeNext() async throws {
        let database = try await completedSeries()
        let watched = try #require(try await SearchSpotlightWatchedEpisode.load(
            spotlight: title, query: query, database: database))
        let today = try #require(ReleaseCalendarDay(rawValue: "2026-11-29"))
        let current = episode(2, 5)
        let next = episode(2, 6)
        var wrongSeries = next
        wrongSeries.mediaId = "series-omdb-tt7777777"
        var wrongOpaqueID = current
        wrongOpaqueID.id = "omdb-tt7777777"
        var ambiguous = next
        ambiguous.id = "omdb-tt7777778"
        for rows in [
            [current, wrongSeries], [wrongOpaqueID, next], [current, next, ambiguous],
            [current, episode(2, 7)], [current, episode(2, 6, airDate: "2026-11-30")],
            [current, episode(2, 6, airDate: nil)]
        ] {
            let service = Guide(episodes: [2: rows])
            #expect(try await watched.next(using: service, today: today, stillOwnsRead: { true }) == nil)
        }
    }

    @Test func exactPlainResultUsesRealPlaybackNotAMarkerAndNeverReplacesAnExplicitEpisode() async throws {
        let database = try await completedSeries()
        let marker = history(episode(3, 8), progress: 1, offset: 1, completed: true)
        try await database.saveWatchHistory(marker)
        let watched = try #require(try await SearchSpotlightWatchedEpisode.load(
            spotlight: title, query: query, database: database))
        #expect(watched.destination.episodeId == episode(2, 5).id)
        for differentQuery in ["bleach", "bleach tybw (2004)", "bleach tybw S2E5", "bleach tybw S3E8"] {
            #expect(try await SearchSpotlightWatchedEpisode.load(spotlight: title,
                query: differentQuery, database: database) == nil)
        }
        // A completion is immutable. A newer real checkpoint in a
        // different episode, not a mutation of the marker, takes over.
        let ongoing = episode(3, 9)
        try await database.saveWatchHistory(history(ongoing, progress: 73, offset: 2, completed: false),
            catalogEpisode: ongoing)
        let resume = try #require(try await SearchSpotlightResume.load(spotlight: title, query: query, database: database))
        #expect(resume.position == 73 && resume.destination.episodeId == ongoing.id)
        #expect(try await watched.isCurrent(query: query, database: database) == false)
        #expect(try await SearchSpotlightWatchedEpisode.load(spotlight: title, query: query, database: database) == nil)
    }

    @Test func aGuestCycleRejectsAReplyAndRetiresItsPreviouslyVerifiedAction() async throws {
        let database = try await completedSeries()
        let watched = try #require(try await SearchSpotlightWatchedEpisode.load(
            spotlight: title, query: query, database: database))
        let settings = SettingsManager(database: database, secretStore: TestSecretStore())
        let service = Guide(episodes: [2: [episode(2, 5), episode(2, 6)]], holdFirst: true)
        let lookup = Task {
            try await watched.next(using: service, stillOwnsRead: {
                try await database.playbackTrackingAuthority() == watched.authority
            })
        }
        for _ in 0..<150 where await service.requests.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await service.requests == [.episodes(title.id, 2)])
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        #expect(try await SearchSpotlightWatchedEpisode.load(spotlight: title, query: query, database: database) == nil)
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: false)
        await service.release()
        await #expect(throws: CancellationError.self) { try await lookup.value }
        #expect(try await watched.isCurrent(query: query, database: database) == false)
    }

    @Test func watchedActionsRecheckTheCheckpointAndNeverAutoplay() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let search = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Search/SearchView.swift"),
            encoding: .utf8)
        let start = try #require(search.range(of: "private func openSpotlightWatched("))
        let end = try #require(search.range(of: "private func openSpotlightResume(", range: start.upperBound..<search.endIndex))
        let action = search[start.lowerBound..<end.lowerBound]
        #expect(action.contains("selection.watched.canOfferNext("))
        #expect(action.contains("selection.watched.isCurrent("))
        #expect(action.contains("selection.scope == visibleSpotlightWatched?.scope"))
        #expect(action.contains("selection.next == visibleSpotlightWatched?.next"))
        #expect(action.contains("openDetail(for: destination, action: selectsNext ? .chooseSources : .none)"))
        #expect(!action.contains("playBestCached") && !action.contains("beginEmbeddedPlayerSession"))
    }

    @Test func returningToSearchKeepsTheWatchedCardButOnlyTheCurrentReadCanOpenIt() async throws {
        let next = episode(3, 1, title: "The Opening")
        let database = try await completedSeries(next: next)
        let watched = try #require(try await SearchSpotlightWatchedEpisode.load(
            spotlight: title, query: query, database: database))
        let target = SearchSpotlightResumeWorkspace.Target(resultID: title.id, query: query,
            searchGeneration: 12, dataGeneration: 0)
        var workspace = SearchSpotlightResumeWorkspace()
        let initial = workspace.request(for: target)
        let retired = SearchSpotlightResumeWorkspace.WatchedSelection(scope: initial,
            watched: watched, next: watched.airedSavedSuccessor())
        workspace.completeWatched(retired, request: initial, current: initial)
        #expect(workspace.watchedPresentation(for: target, request: initial)?.verifiedSelection == retired)

        workspace.invalidate(keepingCard: true)
        let returned = workspace.request(for: target)
        #expect(workspace.watchedPresentation(for: target, request: nil)?.status == .checking)
        #expect(workspace.watchedPresentation(for: target, request: returned)?.selection == retired)
        #expect(workspace.watchedPresentation(for: target, request: returned)?.verifiedSelection == nil)
        workspace.completeWatched(retired, request: initial, current: returned)
        workspace.completeWatched(retired, request: returned, current: returned)
        #expect(workspace.watchedPresentation(for: target, request: returned)?.status == .checking)

        workspace.fail(returned, current: returned)
        #expect(workspace.watchedPresentation(for: target, request: returned)?.status == .unavailable)
        #expect(workspace.watchedPresentation(for: target, request: returned)?.verifiedSelection == nil)
        workspace.invalidate(keepingCard: true)
        let retry = workspace.request(for: target)

        // The episode opened since the original lookup. A fresh checkpoint
        // replaces Next directly; there must never be two actionable cards.
        try await database.saveWatchHistory(history(next, progress: 86, offset: 1, completed: false),
            catalogEpisode: next)
        let resume = try #require(try await SearchSpotlightResume.load(
            spotlight: title, query: query, database: database))
        #expect(resume.destination.episodeId == next.id && resume.position == 86)
        workspace.complete(resume, request: retry, current: retry)
        #expect(workspace.watchedPresentation(for: target, request: retry) == nil)
        #expect(workspace.presentation(for: target, request: retry)?.verifiedSelection == resume)

        let differentQuery = SearchSpotlightResumeWorkspace.Target(resultID: title.id,
            query: "bleach tybw s03e01", searchGeneration: 13, dataGeneration: 0)
        #expect(workspace.presentation(for: differentQuery, request: nil) == nil)
        workspace.invalidate(keepingCard: false)
        workspace.completeWatched(retired, request: initial, current: workspace.request(for: target))
        #expect(workspace.watchedPresentation(for: target, request: nil) == nil)
    }

    #if os(visionOS)
    @Test(arguments: [false, true], [false, true])
    func returningCardHoldsTheRealGridOrigin(largest: Bool, hasNext: Bool) async throws {
        let next = hasNext ? episode(3, 1, title: "The Opening") : nil
        let database = try await completedSeries(next: next)
        let watched = try #require(try await SearchSpotlightWatchedEpisode.load(
            spotlight: title, query: query, database: database))
        let width: CGFloat = largest ? 400 : 660
        func render(_ status: SearchSpotlightResumeReadStatus?, name: String, opening: Bool = false) throws -> Int {
            let row = status.map {
                SearchLocalWatchedEpisodeRow(watched: watched, next: next, isOpening: opening,
                    openLastEpisode: { Issue.record("Render must not open Last Episode") },
                    openNextEpisode: { Issue.record("Render must not open Next Episode") },
                    readStatus: $0, retryRead: { Issue.record("Render must not invoke Retry") })
            }
            let content = SearchResultStage(spotlight: title, hasOtherResults: true,
                onSpotlightSelect: { _ in }, localWatched: row) {
                    Color(red: 1, green: 0, blue: 1).frame(height: 40)
                }
                .frame(width: width).padding(12)
                .background(VPColor.abyss)
                .environment(\.colorScheme, .dark)
                .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
            let renderer = ImageRenderer(content: content)
            let image = try #require(renderer.cgImage)
            if let folder = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_SEARCH_LOCAL_EPISODE_OUTPUT"] {
                let file = "slot-\(name)-\(hasNext ? "next" : "last")-\(largest ? "ax5" : "std").png"
                try #require(renderer.uiImage?.pngData()).write(to: URL(fileURLWithPath: folder).appendingPathComponent(file))
            }
            return image.height
        }
        let removed = try render(nil, name: "removed")
        let ready = try render(.ready, name: "ready")
        let checking = try render(.checking, name: "checking")
        let unavailable = try render(.unavailable, name: "unavailable")
        let opening = try render(.ready, name: "opening", opening: true)
        // The final marker and padding have fixed height: full image heights
        // differ exactly as the first grid row's y position does.
        #expect(ready > removed + 40)
        #expect(checking == ready && unavailable == ready && opening == ready)
        print("QA_WATCHED_GRID largest=\(largest) next=\(hasNext) removed=\(removed) ready=\(ready) checking=\(checking) unavailable=\(unavailable) opening=\(opening)")
    }

    @Test(arguments: [false, true])
    func stageRendersTheLastAndNextEpisodesAtBothTextSizes(largest: Bool) async throws {
        let premiere = episode(3, 1, title: "The Opening", airDate: "2024-05-03")
        let width: CGFloat = largest ? 400 : 850
        for (name, saved) in [("last", nil as Episode?), ("next", premiere)] {
            let database = try await completedSeries(next: saved)
            let watched = try #require(try await SearchSpotlightWatchedEpisode.load(
                spotlight: title, query: query, database: database))
            let following = try await watched.next(using: nil, stillOwnsRead: { true })
            #expect(following?.id == saved?.id)
            let row = SearchLocalWatchedEpisodeRow(watched: watched, next: following,
                isOpening: false, openLastEpisode: {}, openNextEpisode: {})
            let view = SearchResultStage(spotlight: title, hasOtherResults: false,
                onSpotlightSelect: { _ in Issue.record("Rendering must not open Details") },
                localWatched: row) { EmptyView() }
                .frame(width: width).padding(12)
                .background(VPColor.abyss)
                .environment(\.colorScheme, .dark)
                .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            let image = try #require(renderer.cgImage)
            #expect(image.width == Int(width) + 24 && image.height > 80)
            if let folder = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_SEARCH_LOCAL_EPISODE_OUTPUT"] {
                let file = "\(name)-\(largest ? "largest" : "standard").png"
                try #require(renderer.uiImage?.pngData()).write(to: URL(fileURLWithPath: folder).appendingPathComponent(file))
            }
        }
    }
    #endif

    private func completedSeries(progress: Double = 1_371, next: Episode? = nil) async throws -> DatabaseManager {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        try await database.saveMediaItem(.init(id: title.id, type: .series, title: title.title, year: title.year))
        var last = episode(2, 5, title: "The Last Stand")
        last.stillPath = "/chapter-five.jpg"
        try await database.saveEpisodes([last] + (next.map { [$0] } ?? []))
        try await database.saveWatchHistory(history(last, progress: progress, offset: 0, completed: true),
            catalogEpisode: last, nextEpisode: next.map { .init(episode: $0) })
        return database
    }

    private func episode(_ season: Int, _ number: Int, title name: String? = nil, airDate: String? = "2024-01-01") -> Episode {
        .init(id: "omdb-tt29011\(season - 1)\(number)", mediaId: title.id, seasonNumber: season,
              episodeNumber: number, title: name, airDate: airDate)
    }

    private func history(_ episode: Episode, progress: Double, offset: TimeInterval, completed: Bool) -> WatchHistory {
        .init(id: episode.id, mediaId: title.id, episodeId: episode.id, title: title.title, progress: progress,
              duration: 1_380, watchedAt: watchedAt.addingTimeInterval(offset), isCompleted: completed)
    }

    private func season(_ number: Int, count: Int) -> Season {
        .init(id: number, seasonNumber: number, name: "Season \(number)", episodeCount: count)
    }

    private actor Guide: MetadataProvider {
        enum Request: Equatable { case episodes(String, Int), seasons(String) }
        let episodes: [Int: [Episode]]
        let seasons: [Season]
        private var hold: Bool
        private var held: CheckedContinuation<Void, Never>?
        private(set) var requests: [Request] = []

        init(episodes: [Int: [Episode]], seasons: [Season] = [], holdFirst: Bool = false) {
            self.episodes = episodes
            self.seasons = seasons
            self.hold = holdFirst
        }

        func release() { hold = false; held?.resume(); held = nil }
        func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] {
            requests.append(.episodes(id, season))
            if hold { await withCheckedContinuation { held = $0 } }
            return episodes[season] ?? []
        }
        func getSeasons(id: String, type: MediaType) async throws -> [Season] { requests.append(.seasons(id)); return seasons }
        func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult { throw CancellationError() }
        func getDetail(id: String, type: MediaType) async throws -> MediaItem { throw CancellationError() }
        func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult { throw CancellationError() }
        func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult { throw CancellationError() }
        func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult { throw CancellationError() }
        func getGenres(type: MediaType) async throws -> [Genre] { throw CancellationError() }
        func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds { throw CancellationError() }
    }
}
