import Testing
@testable import VPStudio

@Suite("Saved title scheduled episodes")
struct LibraryScheduledEpisodeTests {
    private let today = ReleaseCalendarDay(rawValue: "2026-11-19")!
    private let title = MediaPreview(id: "series-tmdb-42", type: .series, title: "Orbit", tmdbId: 42)

    @Test func picksNextCivilDayAndNumericEpisodeOrder() {
        let index = LibraryScheduledEpisodeIndex(releases: [
            release(on: 1, season: 2, episode: 1),
            release(on: 0, season: 1, episode: 10),
            release(on: -1, season: 1, episode: 8),
            release(on: 0, season: 1, episode: 9),
            release(on: 0, season: 0, episode: 1),
            ReleaseCalendarEntry(media: title, date: today)
        ], today: today)
        #expect(index.release(for: title)?.date == today)
        #expect(index.release(for: title)?.episode?.seasonNumber == 1)
        #expect(index.release(for: title)?.episode?.episodeNumber == 9)
    }

    @Test func knownSeriesAliasKeepsSavedTitleIdentityForExactEpisodeDetails() throws {
        let index = LibraryScheduledEpisodeIndex(releases: [release(on: 4, season: 2, episode: 6)], today: today)
        let alias = MediaPreview(id: "series-imdb-tt1234567", type: .series, title: "Orbit", tmdbId: 42)
        let entry = try #require(index.release(for: alias))
        let preview = LibraryScheduledEpisode(release: entry, today: today).detail(for: alias)
        #expect(preview.id == alias.id)
        #expect(preview.episodeId == "fixture-s2e6")
        #expect(preview.seasonNumber == 2)
        #expect(preview.episodeNumber == 6)
    }

    @Test func rejectsMovieIDOverlapUnverifiedAliasConflictingIDAndPastEpisode() {
        let index = LibraryScheduledEpisodeIndex(releases: [release(on: 1, season: 2, episode: 1)], today: today)
        #expect(index.release(for: MediaPreview(id: "movie-tmdb-42", type: .movie, title: "Orbit", tmdbId: 42)) == nil)
        #expect(index.release(for: MediaPreview(id: "series-unrelated", type: .series, title: "Orbit")) == nil)
        var conflict = title
        conflict.tmdbId = 43
        #expect(index.release(for: conflict) == nil)
        let expired = LibraryScheduledEpisodeIndex(releases: [release(on: -1, season: 1, episode: 8)], today: today)
        #expect(expired.release(for: title) == nil)
    }

    private func release(on offset: Int, season: Int, episode number: Int) -> ReleaseCalendarEntry {
        let day = today.adding(days: offset)!
        return ReleaseCalendarEntry(media: title, date: day,
            episode: Episode(id: "fixture-s\(season)e\(number)", mediaId: title.id, seasonNumber: season,
                             episodeNumber: number, airDate: day.rawValue))
    }
}
