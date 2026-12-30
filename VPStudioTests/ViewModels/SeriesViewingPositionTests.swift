import Foundation
import Testing
@testable import VPStudio

@Suite("Series Viewing Position")
struct SeriesViewingPositionTests {
    private let earlier = Date(timeIntervalSince1970: 100)
    private let later = Date(timeIntervalSince1970: 200)

    @Test func aSeasonOnlySelectionDoesNotInventAnEpisode() {
        let position = SeriesViewingPosition(seasonNumber: 2, updatedAt: earlier)
        #expect(position.isValid)
        #expect(position.episode(in: [Episode(id: "s2e1", mediaId: "show", seasonNumber: 2, episodeNumber: 1)]) == nil)
    }

    @Test func staleHistoryCannotReplaceANewerManualSelection() {
        let saved = SeriesViewingPosition(seasonNumber: 4, episodeNumber: 7, updatedAt: later)
        let history = makeHistory(episodeID: "show-s1e2", date: earlier)
        #expect(SeriesViewingPosition.latest(saved: saved, history: history) == saved)
    }

    @Test func continuedPlaybackAdvancesTheRestoredSelection() {
        let saved = SeriesViewingPosition(seasonNumber: 1, episodeNumber: 9, updatedAt: earlier)
        let result = SeriesViewingPosition.latest(saved: saved, history: makeHistory(episodeID: "show-s2e1", date: later))
        #expect(result?.seasonNumber == 2)
        #expect(result?.episodeNumber == 1)
    }

    @Test func opaqueEpisodeIdentifiersRetainTheirSavedCoordinates() {
        let saved = SeriesViewingPosition(seasonNumber: 3, episodeNumber: 8, episodeID: "opaque", updatedAt: earlier)
        let result = SeriesViewingPosition.latest(saved: saved, history: makeHistory(episodeID: "opaque", date: later))
        #expect(result?.seasonNumber == 3)
        #expect(result?.episodeNumber == 8)
        #expect(result?.updatedAt == later)
    }

    @Test func recoveryCoordinatesWorkWithoutParsingAnOpaqueID() throws {
        let context = try #require(StreamRecoveryContext(infoHash: String(repeating: "a", count: 40), seasonNumber: 3, episodeNumber: 8))
        var history = makeHistory(episodeID: "opaque", date: later)
        history.recoveryContextJSON = String(decoding: try JSONEncoder().encode(context), as: UTF8.self)
        #expect(SeriesViewingPosition.latest(saved: nil, history: history)?.seasonNumber == 3)
        #expect(SeriesViewingPosition.latest(saved: nil, history: history)?.episodeNumber == 8)
    }

    @Test func matchingAnEpisodeNumberNeverCrossesSeasons() {
        let position = SeriesViewingPosition(seasonNumber: 2, episodeNumber: 4, episodeID: "old-provider-id", updatedAt: earlier)
        let wrong = Episode(id: "new-provider-id", mediaId: "show", seasonNumber: 1, episodeNumber: 4)
        #expect(position.episode(in: [wrong]) == nil)
        let correct = Episode(id: "new-provider-id", mediaId: "show", seasonNumber: 2, episodeNumber: 4)
        #expect(position.episode(in: [wrong, correct]) == correct)
    }

    @Test func savedPositionRejectsMovedIDsAndAmbiguousNumbers() {
        let saved = SeriesViewingPosition(seasonNumber: 2, episodeNumber: 4, episodeID: "opaque", updatedAt: earlier)
        let moved = Episode(id: "opaque", mediaId: "show", seasonNumber: 2, episodeNumber: 7)
        let renamed = Episode(id: "new-id", mediaId: "show", seasonNumber: 2, episodeNumber: 4)
        let duplicateNumber = Episode(id: "other-id", mediaId: "show", seasonNumber: 2, episodeNumber: 4)
        let exact = Episode(id: "opaque", mediaId: "show", seasonNumber: 2, episodeNumber: 4)
        #expect(saved.episode(in: [moved, renamed]) == nil)
        #expect(saved.episode(in: [renamed, duplicateNumber]) == nil)
        #expect(saved.episode(in: [exact, moved]) == nil)
        #expect(saved.episode(in: [renamed]) == renamed)
        #expect(saved.episode(in: [exact, duplicateNumber]) == exact)
    }

    @Test func legacyEpisodeLabelsCanRecoverButCannotContradictAnExplicitCard() {
        let row = Episode(id: "episode-omdb-tt9281001", mediaId: "show", seasonNumber: 2, episodeNumber: 4)
        var card = MediaPreview(id: "show", type: .series, title: "Night Shift", episodeId: "s2e4",
                                seasonNumber: 2, episodeNumber: 4)
        let legacy = DetailEpisodeSelectionTarget(preview: card, cachedEpisode: nil)
        #expect(legacy.episode(in: [row], season: 2) == row)
        var duplicate = row
        duplicate.id = "other-id"
        #expect(legacy.episode(in: [row, duplicate], season: 2) == nil)
        card.episodeNumber = 7
        let conflict = DetailEpisodeSelectionTarget(preview: card, cachedEpisode: nil)
        let otherNumber = Episode(id: "episode-omdb-tt9281009", mediaId: "show", seasonNumber: 2, episodeNumber: 7)
        #expect(conflict.episode(in: [row, otherNumber], season: 2) == nil)
    }

    @Test(arguments: [-1, 10_000]) func invalidSeasonsAreRejected(_ season: Int) {
        #expect(!SeriesViewingPosition(seasonNumber: season, updatedAt: earlier).isValid)
    }

    @Test func slowOlderSavesCannotOverwriteANewerChoice() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let newer = SeriesViewingPosition(seasonNumber: 3, episodeNumber: 2, updatedAt: later)
        try await db.saveSeriesViewingPosition(newer, mediaId: "series-omdb-tt1234567")
        try await db.saveSeriesViewingPosition(.init(seasonNumber: 1, updatedAt: earlier), mediaId: "series-omdb-tt1234567")
        #expect(try await db.fetchSeriesViewingPosition(mediaId: "series-omdb-tt1234567") == newer)
        #expect(try await db.fetchWatchHistory(mediaId: "series-omdb-tt1234567") == nil)
        #expect(try await db.fetchSeriesViewingPosition(mediaId: "series-omdb-tt7654321") == nil)
    }

    @Test func malformedSavedSelectionIsIgnoredWithoutDiscardingOtherSettings() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        try await db.setSetting(key: "series.viewingPosition.v1.series-omdb-tt1234567", value: "broken")
        try await db.setSetting(key: "unrelated", value: "preserve")
        #expect(try await db.fetchSeriesViewingPosition(mediaId: "series-omdb-tt1234567") == nil)
        #expect(try await db.getSetting(key: "unrelated") == "preserve")
    }

    @Test(arguments: ["1", "true", "TRUE"])
    func guestBrowsingDoesNotCreateOrChangeSavedPositions(_ enabled: String) async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let previous = SeriesViewingPosition(seasonNumber: 1, episodeNumber: 2, updatedAt: earlier)
        try await db.saveSeriesViewingPosition(previous, mediaId: "series-omdb-tt1234567")
        try await db.setSetting(key: SettingsKeys.guestModeEnabled, value: enabled)
        let next = SeriesViewingPosition(seasonNumber: 2, episodeNumber: 1, updatedAt: later)
        try await db.saveSeriesViewingPosition(next, mediaId: "series-omdb-tt1234567")
        try await db.saveSeriesViewingPosition(next, mediaId: "series-omdb-tt7654321")
        #expect(try await db.fetchSeriesViewingPosition(mediaId: "series-omdb-tt1234567") == previous)
        #expect(try await db.fetchSeriesViewingPosition(mediaId: "series-omdb-tt7654321") == nil)
    }

    @Test func positionsSurviveReopeningTheActualDatabaseFile() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("position.sqlite").path
        let position = SeriesViewingPosition(seasonNumber: 0, episodeNumber: 2, episodeID: "special", updatedAt: earlier)
        let first = try DatabaseManager(path: path)
        try await first.migrate()
        try await first.saveSeriesViewingPosition(position, mediaId: "series-omdb-tt1234567")
        let reopened = try DatabaseManager(path: path)
        #expect(try await reopened.fetchSeriesViewingPosition(mediaId: "series-omdb-tt1234567") == position)
    }

    @Test func browsingAnotherSeasonDoesNotEraseTheLastEpisodeAndOlderWritesCannotReplaceIt() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let series = "series-omdb-tt1234567"
        let first = SeriesViewingPosition(seasonNumber: 1, episodeNumber: 3, episodeID: "first", updatedAt: earlier)
        let fourth = SeriesViewingPosition(seasonNumber: 4, episodeNumber: 3, episodeID: "fourth", updatedAt: later)
        try await db.saveSeriesViewingPosition(first, mediaId: series)
        try await db.saveSeriesViewingPosition(fourth, mediaId: series)
        let navigation = SeriesViewingPosition(seasonNumber: 1, updatedAt: later.addingTimeInterval(1))
        try await db.saveSeriesViewingPosition(navigation, mediaId: series)
        try await db.saveSeriesViewingPosition(.init(seasonNumber: 1, episodeNumber: 12, updatedAt: earlier),
                                               mediaId: series)
        #expect(try await db.fetchSeriesViewingPosition(mediaId: series) == navigation)
        #expect(try await db.fetchSeriesEpisodeSelection(mediaId: series, season: 1) == first)
        #expect(try await db.fetchSeriesEpisodeSelection(mediaId: series, season: 4) == fourth)
        #expect(try await db.fetchSeriesEpisodeSelection(mediaId: series, season: 2) == nil)
        #expect(try await db.fetchSeriesEpisodeSelection(mediaId: "movie-omdb-tt1234567", season: 4) == nil)
        #expect(try await db.fetchSeriesEpisodeSelection(mediaId: "series-omdb-tt7654321", season: 4) == nil)
        #expect(try await db.fetchWatchHistory().isEmpty)
    }

    @Test func delayedEpisodeChoicesKeepTheirOwnSeasonWithoutMovingTheOverallBookmark() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("late-season-choices.sqlite").path
        let db = try DatabaseManager(path: path)
        try await db.migrate()
        let series = "series-omdb-tt1234567"
        let current = SeriesViewingPosition(seasonNumber: 2, updatedAt: later)
        let first = SeriesViewingPosition(seasonNumber: 1, episodeNumber: 3, episodeID: "older-pick", updatedAt: earlier)
        let newerFirst = SeriesViewingPosition(seasonNumber: 1, episodeNumber: 4, episodeID: "newer-pick",
                                               updatedAt: earlier.addingTimeInterval(1))
        try await db.saveSeriesViewingPosition(current, mediaId: series)
        try await db.saveSeriesViewingPosition(first, mediaId: "tt1234567")
        #expect(try await db.fetchSeriesEpisodeSelection(mediaId: series, season: 1) == first)
        try await db.saveSeriesViewingPosition(newerFirst, mediaId: series)
        try await db.saveSeriesViewingPosition(first, mediaId: series)

        let reopened = try DatabaseManager(path: path)
        #expect(try await reopened.fetchSeriesViewingPosition(mediaId: series) == current)
        #expect(try await reopened.fetchSeriesEpisodeSelection(mediaId: series, season: 1) == newerFirst)
        #expect(try await reopened.fetchSeriesEpisodeSelection(mediaId: series, season: 2) == nil)
        #expect(try await reopened.fetchWatchHistory().isEmpty)
    }

    @Test func delayedChoiceCannotCreateAnOlderSeasonBookmarkBesideANewerLegacyChoice() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let series = "series-omdb-tt1234567"
        let current = SeriesViewingPosition(seasonNumber: 2, episodeNumber: 5, episodeID: "legacy-choice", updatedAt: later)
        let payload = String(decoding: try JSONEncoder().encode(current), as: UTF8.self)
        try await db.setSetting(key: "series.viewingPosition.v1.\(series)", value: payload)
        try await db.saveSeriesViewingPosition(.init(seasonNumber: 2, episodeNumber: 3, updatedAt: earlier), mediaId: series)
        #expect(try await db.fetchSeriesEpisodeSelection(mediaId: series, season: 2) == current)
        #expect(try await db.getSetting(key: "series.episodeSelectionBySeason.v1.\(series).2") == nil)
    }

    @Test func seasonBookmarkDoesNotConsumeGuestOrMalformedChoices() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let series = "series-omdb-tt1234567"
        let saved = SeriesViewingPosition(seasonNumber: 4, episodeNumber: 3, episodeID: "saved", updatedAt: earlier)
        try await db.saveSeriesViewingPosition(saved, mediaId: series)
        try await db.setSetting(key: SettingsKeys.guestModeEnabled, value: "1")
        try await db.saveSeriesViewingPosition(.init(seasonNumber: 4, episodeNumber: 7, updatedAt: later), mediaId: series)
        try await db.setSetting(key: "series.episodeSelectionBySeason.v1.\(series).2", value: "not a record")
        #expect(try await db.fetchSeriesEpisodeSelection(mediaId: series, season: 4) == saved)
        #expect(try await db.fetchSeriesEpisodeSelection(mediaId: series, season: 2) == nil)
        #expect(try await db.fetchSeriesEpisodeSelection(mediaId: series, season: -1) == nil)
    }

    private func makeHistory(episodeID: String, date: Date) -> WatchHistory {
        WatchHistory(id: UUID().uuidString, mediaId: "show", episodeId: episodeID, title: "Show",
                     progress: 30, duration: 300, watchedAt: date, isCompleted: false)
    }
}
