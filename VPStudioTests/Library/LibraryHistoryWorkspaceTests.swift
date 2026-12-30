import Foundation
import Testing
@testable import VPStudio

@Suite("Episode-aware Library History", .serialized)
struct LibraryHistoryWorkspaceTests {
    @MainActor
    @Test func viewportRemembersFirstRenderedRowWithoutTrustingCallbackOrder() {
        let viewport = LibraryHistoryViewport()
        let unfinished = history("playing", media: "in-progress", episode: "s2e4", progress: 70, time: 1)
        var watched = history("watched", media: "watched", episode: "s1e6", progress: 600, time: 2)
        watched.isCompleted = true
        let rows = LibraryHistoryPolicy.rows(from: [unfinished, watched], metadata: [:])
        let presentation = LibraryHistoryPresentation(rows: rows)
        let lead = rows[1].id
        let second = rows[0].id
        let stale = LibraryHistoryPolicy.Identity(mediaID: "old-query", episode: .movie)
        let query = LibraryTextFilter.Query("Hárbor")
        let owner = UUID()
        let request = LibraryHistoryViewport.Request(query: query, anchor: nil, presentation: presentation)
        viewport.attach(owner: owner, request: request)
        viewport.remember([stale, second, lead], presentation: presentation, request: request, owner: owner)
        #expect(viewport.row(for: .init("harbor")) == lead)
        #expect(viewport.row(for: .init("summit")) == nil)
        viewport.remember([], presentation: presentation, request: request, owner: owner)
        #expect(viewport.row(for: query) == lead)
        viewport.remember([second], presentation: presentation, request: request, owner: owner)
        #expect(viewport.row(for: query) == second)
        viewport.reset()
        #expect(viewport.row(for: query) == nil)
    }

    @MainActor
    @Test func earlyVisibleRowsAndATapCannotReplaceTheReturnBookmark() throws {
        let fixture = try returnViewportFixture()
        let viewport = fixture.viewport
        let request = fixture.request
        let owner = fixture.owner
        viewport.remember([fixture.first], presentation: fixture.presentation, request: request, owner: owner)
        #expect(viewport.row(for: request.query) == nil)

        viewport.phaseChanged(to: .tracking, request: request, owner: owner)
        viewport.markLayoutReady(request: request, owner: owner)
        #expect(viewport.takeScrollTarget(request: request, owner: owner, targetExists: true) == nil)
        viewport.remember([fixture.first], presentation: fixture.presentation, request: request, owner: owner)
        #expect(viewport.row(for: request.query) == nil)

        viewport.phaseChanged(to: .idle, request: request, owner: owner)
        #expect(viewport.takeScrollTarget(request: request, owner: owner, targetExists: true) == fixture.anchor)
        viewport.remember([fixture.first], presentation: fixture.presentation, request: request, owner: owner)
        #expect(viewport.row(for: request.query) == nil)
        viewport.remember([fixture.first, fixture.anchor], presentation: fixture.presentation, request: request, owner: owner)
        #expect(viewport.row(for: request.query) == fixture.anchor)
        #expect(viewport.takeScrollTarget(request: request, owner: owner, targetExists: true) == nil)
    }

    @MainActor
    @Test func aDragRetiresTheReturnAndAcceptsTheNewVisibleRow() throws {
        let fixture = try returnViewportFixture()
        let viewport = fixture.viewport
        let request = fixture.request
        let owner = fixture.owner
        viewport.phaseChanged(to: .tracking, request: request, owner: owner)
        viewport.phaseChanged(to: .interacting, request: request, owner: owner)
        viewport.markLayoutReady(request: request, owner: owner)
        viewport.remember([fixture.first], presentation: fixture.presentation, request: request, owner: owner)
        viewport.phaseChanged(to: .decelerating, request: request, owner: owner)
        viewport.phaseChanged(to: .idle, request: request, owner: owner)
        #expect(viewport.takeScrollTarget(request: request, owner: owner, targetExists: true) == nil)
        #expect(viewport.row(for: request.query) == fixture.first)
    }

    @MainActor
    @Test func oldOwnersAndSupersededQueriesCannotJumpOrWriteToHistory() throws {
        let fixture = try returnViewportFixture()
        let viewport = fixture.viewport
        let nextOwner = UUID()
        let request = fixture.request
        viewport.attach(owner: nextOwner, request: request)
        viewport.detach(owner: fixture.owner)
        viewport.markLayoutReady(request: request, owner: fixture.owner)
        #expect(viewport.takeScrollTarget(request: request, owner: fixture.owner, targetExists: true) == nil)
        viewport.remember([fixture.first], presentation: fixture.presentation, request: request, owner: fixture.owner)
        #expect(viewport.row(for: request.query) == nil)

        let next = LibraryHistoryViewport.Request(query: .init("summit"), anchor: fixture.anchor, presentation: fixture.presentation)
        viewport.update(request: next, owner: nextOwner)
        viewport.markLayoutReady(request: request, owner: nextOwner)
        #expect(viewport.takeScrollTarget(request: next, owner: nextOwner, targetExists: true) == nil)
        viewport.phaseChanged(to: .interacting, request: request, owner: nextOwner)
        viewport.markLayoutReady(request: next, owner: nextOwner)
        #expect(viewport.takeScrollTarget(request: next, owner: nextOwner, targetExists: true) == fixture.anchor)
        viewport.remember([fixture.anchor], presentation: fixture.presentation, request: next, owner: nextOwner)
        viewport.detach(owner: nextOwner)
        viewport.remember([fixture.first], presentation: fixture.presentation, request: next, owner: nextOwner)
        #expect(viewport.row(for: next.query) == fixture.anchor)
        #expect(viewport.row(for: request.query) == nil)
    }

    @MainActor
    @Test func alreadyVisibleAndRemovedTargetsDoNotRequireAnotherScrollCallback() throws {
        let fixture = try returnViewportFixture()
        let viewport = fixture.viewport
        let owner = fixture.owner
        let request = fixture.request
        viewport.remember([fixture.first, fixture.anchor], presentation: fixture.presentation, request: request, owner: owner)
        viewport.markLayoutReady(request: request, owner: owner)
        #expect(viewport.takeScrollTarget(request: request, owner: owner, targetExists: true) == fixture.anchor)
        #expect(viewport.row(for: request.query) == fixture.anchor)
        viewport.remember([fixture.first], presentation: fixture.presentation, request: request, owner: owner)
        #expect(viewport.row(for: request.query) == fixture.first)

        viewport.attach(owner: owner, request: request)
        viewport.markLayoutReady(request: request, owner: owner)
        #expect(viewport.takeScrollTarget(request: request, owner: owner, targetExists: false) == nil)
        viewport.remember([fixture.first], presentation: fixture.presentation, request: request, owner: owner)
        #expect(viewport.row(for: request.query) == fixture.first)
        #expect(viewport.takeScrollTarget(request: request, owner: owner, targetExists: true) == nil)
    }

    @MainActor
    @Test func delayedVisibilityFromBeforeRefreshCannotReplaceCurrentHistoryBookmark() throws {
        let fixture = try returnViewportFixture()
        let viewport = fixture.viewport
        let query = fixture.request.query
        let owner = fixture.owner
        let before = fixture.presentation
        // The same episode identities can move after a new checkpoint.
        let after = LibraryHistoryPresentation(rows: Array(before.rows.reversed()))
        let old = LibraryHistoryViewport.Request(query: query, anchor: nil, presentation: before)
        let updated = LibraryHistoryViewport.Request(query: query, anchor: nil, presentation: after)
        viewport.attach(owner: owner, request: old)
        let visible = [fixture.first, fixture.anchor]
        viewport.remember(visible, presentation: before, request: old, owner: owner)
        #expect(viewport.row(for: query) == fixture.first)

        viewport.update(request: updated, owner: owner)
        viewport.remember(visible, presentation: after, request: updated, owner: owner)
        #expect(viewport.row(for: query) == fixture.anchor)
        viewport.remember(visible, presentation: before, request: old, owner: owner)
        #expect(viewport.row(for: query) == fixture.anchor)
    }

    @MainActor
    @Test func retiredLayoutCannotReleaseOrCancelThePendingReturn() throws {
        let fixture = try returnViewportFixture()
        let viewport = fixture.viewport
        let old = fixture.request
        let owner = fixture.owner
        let fresh = LibraryHistoryPresentation(rows: fixture.presentation.rows)
        let updated = LibraryHistoryViewport.Request(query: old.query, anchor: old.anchor, presentation: fresh)
        viewport.update(request: updated, owner: owner)

        viewport.markLayoutReady(request: old, owner: owner)
        #expect(viewport.takeScrollTarget(request: updated, owner: owner, targetExists: true) == nil)
        viewport.phaseChanged(to: .interacting, request: old, owner: owner)
        viewport.markLayoutReady(request: updated, owner: owner)
        #expect(viewport.takeScrollTarget(request: updated, owner: owner, targetExists: true) == fixture.anchor)
        viewport.remember([fixture.anchor], presentation: fresh, request: updated, owner: owner)
        #expect(viewport.row(for: updated.query) == fixture.anchor)
    }

    @MainActor
    @Test func pageAppendRetiresCallbacksWithoutReplayingASettledReturn() throws {
        let fixture = try returnViewportFixture()
        let viewport = fixture.viewport
        let old = fixture.request
        let owner = fixture.owner
        viewport.markLayoutReady(request: old, owner: owner)
        #expect(viewport.takeScrollTarget(request: old, owner: owner, targetExists: true) == fixture.anchor)
        viewport.remember([fixture.anchor], presentation: fixture.presentation, request: old, owner: owner)
        var page = fixture.presentation
        let older = LibraryHistoryPolicy.row(
            for: history("older", media: "older", episode: "s2e4", progress: 72, time: 0),
            metadata: [:], cachedEpisodes: [:])
        page.append(older)
        let updated = LibraryHistoryViewport.Request(query: old.query, anchor: old.anchor, presentation: page)
        viewport.update(request: updated, owner: owner)
        viewport.remember([fixture.first], presentation: fixture.presentation, request: old, owner: owner)
        #expect(viewport.row(for: old.query) == fixture.anchor)
        viewport.markLayoutReady(request: updated, owner: owner)
        #expect(viewport.takeScrollTarget(request: updated, owner: owner, targetExists: true) == nil)
        viewport.remember([older.id], presentation: page, request: updated, owner: owner)
        #expect(viewport.row(for: old.query) == older.id)
    }

    @MainActor
    @Test(arguments: [false, true])
    func hostedPlaybackReturnUsesTheLastRealHistoryRow(alreadyVisible: Bool) throws {
        let fixture = try returnViewportFixture()
        let viewport = fixture.viewport
        let request = LibraryHistoryViewport.Request(query: fixture.request.query, anchor: nil, presentation: fixture.presentation)
        #if VPSTUDIO_HISTORY_RETURN_BASELINE
        // In the previous workspace a cover didn't retire the viewport.
        // The final event from that same mounted surface was still accepted.
        viewport.attach(owner: fixture.owner, request: request)
        viewport.remember([fixture.anchor], presentation: fixture.presentation, request: request, owner: fixture.owner)
        viewport.remember([fixture.first], presentation: fixture.presentation, request: request, owner: fixture.owner)
        #expect(viewport.row(for: request.query) == fixture.anchor)
        #else
        let session = LibraryHistoryScrollSession()
        let input = LibraryHistoryScrollSession.Ownership.Input(viewport: ObjectIdentifier(viewport),
            layout: .init(request: request, textSize: .large))
        let playing = try #require(session.attach(input, viewport: viewport, replacing: nil))
        session.remember([fixture.anchor], in: fixture.presentation, lease: playing)
        #expect(viewport.row(for: request.query) == fixture.anchor)
        #expect(session.detach(playing, preservingForPlayback: true))
        session.remember([fixture.first], in: fixture.presentation, lease: playing)
        #expect(viewport.row(for: request.query) == fixture.anchor)

        let returned = try #require(session.attach(input, viewport: viewport, replacing: nil))
        #expect(returned.owner != playing.owner)
        #expect(!session.detach(playing, preservingForPlayback: true))
        session.markLayoutReady(lease: playing)
        session.phaseChanged(.interacting, lease: playing)
        session.remember([fixture.first], in: fixture.presentation, lease: playing)
        #expect(session.takeRestore(in: fixture.presentation, lease: returned) == nil)
        session.remember(alreadyVisible ? [fixture.first, fixture.anchor] : [fixture.first],
                         in: fixture.presentation, lease: returned)
        session.markLayoutReady(lease: returned)
        let target = session.takeRestore(in: fixture.presentation, lease: returned)
        #expect(target == (alreadyVisible ? nil : fixture.anchor))
        if !alreadyVisible {
            session.remember([fixture.first], in: fixture.presentation, lease: returned)
            #expect(viewport.row(for: request.query) == fixture.anchor)
            session.remember([fixture.anchor], in: fixture.presentation, lease: returned)
        }
        #expect(viewport.row(for: request.query) == fixture.anchor)
        #expect(session.takeRestore(in: fixture.presentation, lease: returned) == nil)
        session.phaseChanged(.interacting, lease: returned)
        session.remember([fixture.first], in: fixture.presentation, lease: returned)
        #expect(viewport.row(for: request.query) == fixture.first)
        #endif
    }

    #if !VPSTUDIO_HISTORY_RETURN_BASELINE
    @MainActor
    @Test func repeatedHistoryLayoutCannotReuseAnOldLeaseOrStealTheActiveViewport() throws {
        let fixture = try returnViewportFixture()
        let viewport = fixture.viewport
        let request = fixture.request
        let session = LibraryHistoryScrollSession()
        let standard = LibraryHistoryScrollSession.Ownership.Input(viewport: ObjectIdentifier(viewport),
            layout: .init(request: request, textSize: .large))
        let large = LibraryHistoryScrollSession.Ownership.Input(viewport: ObjectIdentifier(viewport),
            layout: .init(request: request, textSize: .accessibility5))
        let first = try #require(session.attach(standard, viewport: viewport, replacing: nil))
        let expanded = try #require(session.attach(large, viewport: viewport, replacing: first))
        let latest = try #require(session.attach(standard, viewport: viewport, replacing: expanded))
        #expect(latest.owner != first.owner)
        session.phaseChanged(.interacting, lease: first)
        session.markLayoutReady(lease: first)
        #expect(session.takeRestore(in: fixture.presentation, lease: latest) == nil)
        session.markLayoutReady(lease: latest)
        #expect(session.takeRestore(in: fixture.presentation, lease: latest) == fixture.anchor)
        session.remember([fixture.anchor], in: fixture.presentation, lease: latest)
        let replacement = LibraryHistoryScrollSession()
        let active = try #require(replacement.attach(standard, viewport: viewport, replacing: nil))
        #expect(session.attach(large, viewport: viewport, replacing: latest) == nil)
        #expect(session.detach(latest, preservingForPlayback: true))
        #expect(viewport.owns(owner: active.owner))
    }

    @MainActor
    @Test func aNewHistorySearchDoesNotRestoreTheCoveredQueryBookmark() throws {
        let fixture = try returnViewportFixture()
        let viewport = fixture.viewport
        let session = LibraryHistoryScrollSession()
        let request = LibraryHistoryViewport.Request(query: fixture.request.query, anchor: nil, presentation: fixture.presentation)
        let next = LibraryHistoryViewport.Request(query: .init("Different query"), anchor: nil, presentation: fixture.presentation)
        func input(_ request: LibraryHistoryViewport.Request) -> LibraryHistoryScrollSession.Ownership.Input {
            .init(viewport: ObjectIdentifier(viewport), layout: .init(request: request, textSize: .large))
        }
        let first = try #require(session.attach(input(request), viewport: viewport, replacing: nil))
        session.remember([fixture.anchor], in: fixture.presentation, lease: first)
        #expect(session.detach(first, preservingForPlayback: true))
        let second = try #require(session.attach(input(next), viewport: viewport, replacing: nil))
        session.markLayoutReady(lease: second)
        #expect(session.takeRestore(in: fixture.presentation, lease: second) == nil)
        session.remember([fixture.first], in: fixture.presentation, lease: second)
        #expect(viewport.row(for: next.query) == fixture.first)
    }
    #endif

    @MainActor
    private func returnViewportFixture() throws -> (
        viewport: LibraryHistoryViewport, request: LibraryHistoryViewport.Request, owner: UUID,
        presentation: LibraryHistoryPresentation, first: LibraryHistoryPolicy.Identity, anchor: LibraryHistoryPolicy.Identity
    ) {
        let newest = history("new", media: "new", episode: "s2e5", progress: 73, time: 9)
        let remembered = history("old", media: "old", episode: "s2e4", progress: 73, time: 1)
        let rows = LibraryHistoryPolicy.rows(from: [remembered, newest], metadata: [:])
        let presentation = LibraryHistoryPresentation(rows: rows)
        let first = try #require(rows.first?.id)
        let anchor = try #require(rows.last?.id)
        let viewport = LibraryHistoryViewport()
        let request = LibraryHistoryViewport.Request(query: .init("harbor"), anchor: anchor, presentation: presentation)
        let owner = UUID()
        viewport.attach(owner: owner, request: request)
        return (viewport, request, owner, presentation, first, anchor)
    }

    @Test func deepSectionsMatchLegacyOrderAndHeldSnapshotsSurviveAppendAndHydration() throws {
        let count = 4_800
        let rows = (0..<count).map { index -> LibraryHistoryPolicy.Row in
            var value = history("row-\(index)", media: "series-\(index)", episode: "s2e4",
                                progress: index.isMultiple(of: 3) ? 600 : 70, time: Double(count - index))
            value.isCompleted = index.isMultiple(of: 3)
            return LibraryHistoryPolicy.row(for: value, metadata: [:], cachedEpisodes: [:])
        }
        var presentation = LibraryHistoryPresentation(rows: rows)
        #expect(presentation.rows.map(\.id) == rows.map(\.id))
        #expect(presentation.unfinished.map(\.id) == rows.filter { $0.resume != nil }.map(\.id))
        #expect(presentation.recent.map(\.id) == rows.filter { $0.resume == nil }.map(\.id))
        #expect(presentation.firstVisible([rows[0].id, rows[8].id, rows[1].id, rows[2].id]) == rows[1].id)
        let prior = presentation.unfinished
        let beforeHydration = presentation.viewportRevision
        let lead = try #require(prior.first)
        let replacement = MediaItem(id: lead.id.mediaID, type: .series, title: "Hydrated title", posterPath: "/poster.jpg")
        presentation.updateMetadata(for: lead.history.mediaId, with: replacement)
        #expect(presentation.viewportRevision == beforeHydration)
        let older = LibraryHistoryPolicy.row(
            for: history("older", media: "older", episode: "s2e4", progress: 71, time: 0),
            metadata: [:], cachedEpisodes: [:])
        presentation.append(older)
        #expect(presentation.unfinished.first?.id == lead.id)
        #expect(presentation.unfinished.first?.preview.title == "Hydrated title")
        #expect(presentation.unfinished.last?.id == older.id)
        #expect(prior.first?.preview.title == lead.preview.title && presentation.unfinished.count == prior.count + 1)
        presentation.updateMetadata(for: lead.history.mediaId,
            with: MediaItem(id: "different-alias", type: .series, title: "Different identity"))
        #expect(presentation.unfinished.first?.id == lead.id)
        #expect(presentation.firstVisible([older.id, lead.id]) == lead.id)
    }

    @Test func latestPerEpisodeCollapsesOnlyProvenAliases() {
        let media = MediaItem(id: "series-main", type: .series, title: "Show")
        let old = history("old", media: "alias", episode: "s02e04", progress: 15, time: 1)
        let other = history("other", media: "alias", episode: "s02e03", progress: 240, time: 2)
        let fresh = history("fresh", media: "series-main", episode: "series-main-s2e4", progress: 70, time: 3)
        let opaqueA = history("opaque-a", media: "series-main", episode: "episode-a", progress: 70, time: 4)
        let opaqueB = history("opaque-b", media: "series-main", episode: "episode-b", progress: 70, time: 5)
        let rows = LibraryHistoryPolicy.rows(from: [old, other, fresh, opaqueA, opaqueB],
            metadata: ["alias": media, "series-main": media])
        #expect(rows.map(\.history.id) == ["opaque-b", "opaque-a", "fresh", "other"])
        #expect(rows[2].preview.episodeNumber == 4 && rows[2].resume == 70)
        #expect(rows[3].preview.episodeNumber == 3 && rows[3].resume == 240)
    }

    @Test func contextMustMatchThisEpisodeAndTitleBeforeStoredSourceCanResume() throws {
        var record = history("one", media: "series-main", episode: "series-main-s2e4", progress: 70, time: 2)
        for (season, episode, title, allowed) in [
            (2, 4, "series-main", true), (2, 5, "series-main", false), (1, 4, "series-main", false), (2, 4, "other", false)
        ] {
            let context = try #require(StreamRecoveryContext(infoHash: "fixture", seasonNumber: season,
                episodeNumber: episode, mediaID: title, mediaType: .series))
            record.recoveryContextJSON = String(decoding: try JSONEncoder().encode(context), as: UTF8.self)
            let row = try #require(LibraryHistoryPolicy.rows(from: [record], metadata: [:]).first)
            #expect(context.matchesSavedPlayback(row.history, type: row.preview.type,
                mediaIDs: [row.history.mediaId, row.preview.id], cachedEpisode: row.cachedEpisode) == allowed)
        }
    }

    @Test func completedAndUnknownDurationDoNotInventAResumeOrProgressPercentage() throws {
        var finished = history("finished", episode: "s2e4", progress: 1, time: 1)
        finished.isCompleted = true
        let unknown = WatchHistory(id: "unknown", mediaId: "series-main", episodeId: "s2e3",
            title: "Title", progress: 40, duration: 0, watchedAt: Date(timeIntervalSince1970: 2), isCompleted: false)
        let rows = LibraryHistoryPolicy.rows(from: [finished, unknown], metadata: [:])
        #expect(rows[0].status == "Resume from 0:40")
        #expect(rows[0].progress == nil && rows[0].resume == 40)
        #expect(rows[1].status == "Watched" && rows[1].resume == nil)
    }

    @Test func opaqueIMDbEpisodeUsesOnlyItsOwnSeriesCatalogRow() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let episodeID = "episode-omdb-tt7778889"
        let seriesID = "series-omdb-tt11280740"
        var valid = history("valid", media: seriesID, episode: episodeID, progress: 42, time: 2)
        let wrongSeries = history("wrong", media: "series-omdb-tt9998887", episode: episodeID, progress: 42, time: 3)
        let context = try #require(StreamRecoveryContext(infoHash: "fixture", seasonNumber: 2, episodeNumber: 4,
            mediaID: seriesID, mediaType: .series))
        valid.recoveryContextJSON = String(decoding: try JSONEncoder().encode(context), as: UTF8.self)
        try await db.saveEpisodes([Episode(id: episodeID, mediaId: seriesID, seasonNumber: 2, episodeNumber: 4,
            title: "Fourth episode")])
        let verified = try await db.cachedEpisodesForWatchHistory([valid, wrongSeries])
        #expect(verified.keys.sorted() == ["valid"])
        let rows = LibraryHistoryPolicy.rows(from: [valid, wrongSeries], metadata: [:], cachedEpisodes: verified)
        #expect(rows[0].preview.episodeNumber == nil)
        #expect(rows[1].preview.seasonNumber == 2 && rows[1].preview.episodeNumber == 4)
        #expect(context.matchesSavedPlayback(rows[1].history, type: .series, mediaIDs: [seriesID],
            cachedEpisode: rows[1].cachedEpisode))
    }

    @Test func historyReadsVerifiedCoordinateArtworkWithoutBorrowingAnotherSeriesStill() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let series = "series-omdb-tt11280740"
        let otherSeries = "series-omdb-tt9998887"
        let episodeID = "\(series)-s2e4"
        let conflictingID = "\(series)-s2e5"
        try await db.saveMediaItem(MediaItem(id: series, type: .series, title: "Harbor Hour",
            posterPath: "/harbor-poster.jpg", backdropPath: "/harbor-backdrop.jpg"))
        try await db.saveMediaItem(MediaItem(id: otherSeries, type: .series, title: "Unrelated Series",
            posterPath: "/unrelated-poster.jpg"))
        try await db.saveEpisodes([
            Episode(id: episodeID, mediaId: series, seasonNumber: 2, episodeNumber: 4,
                title: "  Crossing the Breakwater  ", stillPath: "/exact-still.jpg"),
            Episode(id: conflictingID, mediaId: series, seasonNumber: 1, episodeNumber: 5,
                title: "Wrong season", stillPath: "/wrong-still.jpg")
        ])
        try await db.saveWatchHistory(history("exact", media: series, episode: episodeID, progress: 42, time: 3))
        try await db.saveWatchHistory(history("other", media: otherSeries, episode: episodeID, progress: 60, time: 2))
        try await db.saveWatchHistory(history("conflict", media: series, episode: conflictingID, progress: 63, time: 1))

        let page = try await LibraryHistoryPage().appending(matching: .init("")) {
            try await db.fetchLibraryHistoryBatch(after: $0)
        }
        #expect(page.rows.map(\.history.id) == ["exact", "other", "conflict"])
        let first = try #require(page.rows.first)
        #expect(first.resume == 42)
        #expect(first.detail == "S2 · E4 · Crossing the Breakwater")
        #expect(first.artworkPlan.landscapeURLs.map(\.lastPathComponent) == ["exact-still.jpg", "harbor-backdrop.jpg"])
        #expect(first.artworkPlan.posterURL?.lastPathComponent == "harbor-poster.jpg")
        let other = try #require(page.rows.first { $0.history.id == "other" })
        #expect(other.cachedEpisode == nil && other.artworkPlan.landscapeURLs.isEmpty)
        #expect(other.artworkPlan.posterURL?.lastPathComponent == "unrelated-poster.jpg")
        let conflict = try #require(page.rows.first { $0.history.id == "conflict" })
        #expect(conflict.cachedEpisode == nil)
        #expect(conflict.artworkPlan.landscapeURLs.map(\.lastPathComponent) == ["harbor-backdrop.jpg"])
    }

    @Test func confirmationRejectsChangedSnapshotAndCannotRemoveSiblingEpisodes() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let first = history("one", episode: "s2e4", progress: 60, time: 1)
        let sibling = history("two", episode: "s2e5", progress: 60, time: 1)
        try await database.saveWatchHistory(first)
        try await database.saveWatchHistory(sibling)
        let snapshot = try #require(try await database.fetchWatchHistory().first(where: { $0.id == "one" }))
        var changed = first
        changed.progress = 85
        changed.watchedAt = Date(timeIntervalSince1970: 4)
        try await database.saveWatchHistory(changed)
        #expect(try await database.removeWatchHistorySnapshot(snapshot) == false)
        let current = try #require(try await database.fetchWatchHistory().first(where: { $0.id == "one" }))
        #expect(try await database.removeWatchHistorySnapshot(current))
        #expect(try await database.fetchWatchHistory().map(\.id) == ["two"])
    }

    private func history(_ id: String, media: String = "series-main", episode: String, progress: Double, time: Double) -> WatchHistory {
        WatchHistory(id: id, mediaId: media, episodeId: episode, title: "Title", progress: progress,
            duration: 600, watchedAt: Date(timeIntervalSince1970: time), isCompleted: false)
    }
}
