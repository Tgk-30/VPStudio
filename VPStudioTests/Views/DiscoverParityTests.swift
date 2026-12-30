import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@Suite("Discover parity and resume information")
struct DiscoverParityTests {
    @Test func featuredResumeUsesTheLatestMatchingEpisodeNotTheTitleText() throws {
        let featured = Fixtures.mediaPreview(id: "series-tmdb-8", type: .series, title: "Same Title", tmdbId: 8)
        var older = featured
        older.episodeId = "episode-omdb-tt1234567"
        older.seasonNumber = 1
        older.episodeNumber = 4
        var newer = older
        newer.id = "series-omdb-tt9786173"
        newer.episodeId = "episode-omdb-tt1234568"
        newer.seasonNumber = 2
        var lookalike = newer
        lookalike.id = "series-tmdb-9"
        lookalike.tmdbId = 9
        let rows = [older, lookalike, newer].enumerated().map { index, episode -> DiscoverContinueWatchingRow in
            var h = Fixtures.watchHistory(mediaId: episode.id, episodeId: episode.episodeId, progress: 18, duration: 60)
            h.watchedAt = Date(timeIntervalSince1970: Double([1, 3, 2][index]))
            return (h, episode)
        }
        let row = try #require(DiscoverFeaturedContinuationPolicy.row(for: featured, in: rows))
        #expect(row.preview.episodeId == newer.episodeId)
        let appearance = DiscoverFeaturedPlaybackPresentation(continuation: row)
        #expect(appearance.title == "Resume")
        #expect(appearance.context?.contains("S2 · E4") == true)
        #expect(appearance.context?.contains("Less than a minute left") == true)
        #expect(DiscoverFeaturedContinuationPolicy.row(for: featured, in: [rows[1]]) == nil)
        #expect(DiscoverFeaturedPlaybackPresentation(continuation: nil).continuationIdentity != appearance.continuationIdentity)
    }

    @Test func featuredNextRequiresADifferentVerifiedEpisode() throws {
        let featured = Fixtures.mediaPreview(id: "series-tmdb-8", type: .series, tmdbId: 8)
        var episode = featured
        episode.episodeId = "episode-omdb-tt1234568"
        episode.seasonNumber = 2
        episode.episodeNumber = 5
        var old = Fixtures.watchHistory(mediaId: featured.id, episodeId: "episode-omdb-tt1234567")
        old.isCompleted = true
        let accepted = try #require(DiscoverFeaturedContinuationPolicy.row(for: featured, in: [(old, episode)]))
        #expect(DiscoverFeaturedPlaybackPresentation(continuation: accepted).title == "Play Next")
        #expect(DiscoverFeaturedPlaybackPresentation(continuation: accepted).context == "S2 · E5")
        old.episodeId = episode.episodeId
        #expect(DiscoverFeaturedContinuationPolicy.row(for: featured, in: [(old, episode)]) == nil)
    }

    @Test func featuredLocalTapRejectsAReplacedPositionWithTheSameMinuteLabel() {
        let movie = Fixtures.mediaPreview(id: "movie-tmdb-72", title: "Harbor", tmdbId: 72)
        var saved = Fixtures.watchHistory(mediaId: movie.id, progress: 310, duration: 3600)
        let first = DiscoverFeaturedContinuationPolicy.presentation(for: movie, in: [(saved, movie)], server: nil)
        saved.progress += 1
        let second = DiscoverFeaturedContinuationPolicy.presentation(for: movie, in: [(saved, movie)], server: nil)
        #expect(first.title == "Resume" && first.context == second.context)
        #expect(first.continuationIdentity != second.continuationIdentity)
        #expect(first.progress == 310.0 / 3600 && first != second)
    }

    @Test func featuredLineupCapsUniqueIdentitiesNotReturnedRows() {
        var items = (0..<7).map { Fixtures.mediaPreview(id: "title-\($0)") }
        for index in items.indices { items[index].backdropPath = "/backdrop-\(index).jpg" }
        let lineup = DiscoverHeroPresentationPolicy.heroItems(
            featuredBackdrops: [items[0], items[0], items[1]] + items,
            trendingMovies: [], trendingShows: [], popularMovies: [], topRatedMovies: [], nowPlayingMovies: [])
        #expect(lineup.map(\.id) == items.prefix(5).map(\.id))
    }

    @Test func retainedHeroControlsKeepTheirLabelsAfterTheCatalogIsCleared() {
        var items = (0..<5).map { Fixtures.mediaPreview(id: "hero-\($0)", title: "Title \($0)") }
        let controls = DiscoverHeroPresentationPolicy.controlItems(for: items)
        items.removeAll()
        #expect(controls.count == 5)
        #expect(controls.map(\.accessibilityLabel) == (0..<5).map {
            "Show Title \($0), featured title \($0 + 1) of 5"
        })
        #expect(controls.allSatisfy { $0.selectionIndex(in: items) == nil })
        #expect(DiscoverHeroPresentationPolicy.controlItems(for: items).isEmpty)
    }

    @Test func retainedHeroControlSelectsItsIdentityAfterReordering() throws {
        let first = Fixtures.mediaPreview(id: "first", title: "First")
        let second = Fixtures.mediaPreview(id: "second", title: "Second")
        let control = try #require(DiscoverHeroPresentationPolicy.controlItems(for: [first, second]).last)
        #expect(control.index == 1)
        #expect(control.selectionIndex(in: [second, first]) == 0)
        #expect(control.selectionIndex(in: [second]) == 0)
        #expect(control.selectionIndex(in: [first]) == nil)
        #expect(control.accessibilityLabel == "Show Second, featured title 2 of 2")
    }

    @Test func refreshedHeroControlsUseTheNewTitleAndCount() throws {
        var preview = Fixtures.mediaPreview(id: "retained", title: "Original")
        let old = try #require(DiscoverHeroPresentationPolicy.controlItems(for: [preview]).first)
        preview.title = "Updated"
        let refreshed = try #require(DiscoverHeroPresentationPolicy.controlItems(for: [preview]).first)
        #expect(old.accessibilityLabel == "Show Original, featured title 1 of 1")
        #expect(refreshed.accessibilityLabel == "Show Updated, featured title 1 of 1")
        #expect(old.id == refreshed.id)
        #expect(old.selectionIndex(in: [preview]) == 0)
    }

    @Test func featuredLineupUsesActualMetadataAndOnlyValidPosterLocations() {
        let previews = [
            MediaPreview(id: "one", type: .movie, title: "Harbor", year: 2021, posterPath: "/harbor.jpg"),
            MediaPreview(id: "two", type: .series, title: "Mystery", posterPath: "https://unapproved.example/poster.jpg"),
        ]
        let rows = DiscoverHeroPresentationPolicy.controlItems(for: previews)
        #expect(rows.map(\.id) == ["one", "two"])
        #expect(rows.map(\.metadata) == ["Movie · 2021", previews[1].type.displayName])
        #expect(rows[0].posterURL == previews[0].posterURL)
        #expect(rows.map(\.backdropURL) == previews.map(\.backdropURL))
        #expect(rows[0].posterURL != nil && rows[1].posterURL == nil)
    }

    @Test func featuredChooserKeepsAnExactSelectionAndSwitchesToRowsForLargerText() {
        let previews = (0..<5).map { MediaPreview(id: "choice-\($0)", type: .movie, title: "Same name", year: 2020 + $0) }
        let choices = DiscoverHeroPresentationPolicy.controlItems(for: previews)
        #expect(DiscoverFeaturedLineupLayout.prefersGallery(textSize: .large))
        #expect(!DiscoverFeaturedLineupLayout.prefersGallery(textSize: .large, compactWindow: true))
        #expect(!DiscoverFeaturedLineupLayout.prefersGallery(textSize: .xxxLarge))
        #expect(!DiscoverFeaturedLineupLayout.prefersGallery(textSize: .accessibility5))
        #expect(DiscoverFeaturedLineupLayout.preferredWidth(count: 5, gallery: true) == 776)
        #expect(DiscoverFeaturedLineupLayout.preferredWidth(count: 2, gallery: true) < 560)
        #expect(DiscoverFeaturedLineupLayout.preferredWidth(count: 5, gallery: false) == 560)
        #expect(DiscoverFeaturedLineupLayout.listAnchor(selectedID: "choice-4", choices: choices) == "choice-4")
        #expect(DiscoverFeaturedLineupLayout.listAnchor(selectedID: "withdrawn", choices: choices) == nil)
    }

    @MainActor
    @Test func featuredGalleryRendersAllFiveCardsWithinItsWidth() throws {
        let choices = DiscoverHeroPresentationPolicy.controlItems(for: (0..<5).map {
            MediaPreview(id: "card-\($0)", type: .movie, title: "A long, distinct featured title \($0)", year: 2024)
        })
        let width = DiscoverFeaturedLineupLayout.preferredWidth(count: 5, gallery: true) - 2 * VPSpace.roomy
        let gallery = DiscoverFeaturedLineupGallery(choices: choices, selectedID: "card-4", onSelect: { _ in })
            .frame(width: width)
            .environment(\.dynamicTypeSize, .large)
        let actual = try #require(ImageRenderer(content: gallery).cgImage)
        #expect(actual.width == Int(width))
        #expect(actual.height > Int(DiscoverFeaturedLineupLayout.artworkWidth * 1.5))
    }

    @MainActor
    @Test func featuredLineupRowsCanGrowAtAccessibilitySizeWithoutWidening() throws {
        let titles = [
            MediaPreview(id: "one", type: .movie, title: "Across the Harbor at the End of the World and Back Before Dawn", year: 2026),
            MediaPreview(id: "two", type: .series, title: "Jade Signal: The Unknown Coast and Every Route Home", year: 2024),
        ]
        let rows = DiscoverFeaturedLineupRows(choices: DiscoverHeroPresentationPolicy.controlItems(for: titles),
                                             selectedID: "two", onSelect: { _ in })
            .frame(width: 512)
        let regular = try #require(ImageRenderer(content: rows.environment(\.dynamicTypeSize, .large)).cgImage)
        let largest = try #require(ImageRenderer(content: rows.environment(\.dynamicTypeSize, .accessibility5)).cgImage)
        #expect(regular.width == 512 && largest.width == 512)
        #expect(largest.height > regular.height)
    }

    @Test func savedEpisodeIdentityRemainsVisibleWithoutPreviewCoordinates() {
        var preview = Fixtures.mediaPreview(id: "series-omdb-tt11280740", type: .series)
        preview.episodeId = "series-omdb-tt11280740-s2e3"
        #expect(ContinueWatchingCardPolicy.detail(for: preview) == "S2 · E3")
        preview.seasonNumber = 0
        preview.episodeNumber = 4
        #expect(ContinueWatchingCardPolicy.detail(for: preview) == "S0 · E4")
        preview.seasonNumber = nil
        preview.episodeNumber = nil
        preview.episodeId = "tt2345678"
        #expect(ContinueWatchingCardPolicy.detail(for: preview) == "TV Show")
        preview.type = .movie
        preview.episodeId = "movie-s2e3"
        #expect(ContinueWatchingCardPolicy.detail(for: preview) == "Movie")
    }

    @Test func remainingTimeUsesTheActualCheckpoint() {
        let history = WatchHistory(id: "one", mediaId: "movie", title: "Movie", progress: 60, duration: 3720, watchedAt: .now, isCompleted: false)
        #expect(ContinueWatchingCardPolicy.remainingSeconds(for: history) == 3660)
        #expect(ContinueWatchingCardPolicy.progress(for: history) == 60.0 / 3720)
        #expect(ContinueWatchingCardPolicy.remainingLabel(seconds: 3660) == "1h 1m left")
        #expect(ContinueWatchingCardPolicy.remainingLabel(seconds: 3600) == "1h left")
        #expect(ContinueWatchingCardPolicy.remainingLabel(seconds: 90) == "2m left")
        #expect(ContinueWatchingCardPolicy.remainingLabel(seconds: 59) == "Less than a minute left")
        #expect(ContinueWatchingCardPolicy.remainingLabel(seconds: 0) == "Finished")
    }

    @Test func unknownOrCorruptDurationNeverInventsATimeRemaining() {
        for duration: Double in [0, -1, .nan, .infinity] {
            let history = WatchHistory(id: "one", mediaId: "movie", title: "Movie", progress: 60, duration: duration, watchedAt: .now, isCompleted: false)
            #expect(ContinueWatchingCardPolicy.remainingSeconds(for: history) == nil)
            #expect(ContinueWatchingCardPolicy.progress(for: history) == nil)
        }
        for value: Double? in [nil, -1, .nan, .infinity, Double.greatestFiniteMagnitude] {
            #expect(ContinueWatchingCardPolicy.remainingLabel(seconds: value) == nil)
        }
        var history = WatchHistory(id: "one", mediaId: "movie", title: "Movie", progress: 60, duration: 300, watchedAt: .now, isCompleted: false)
        history.progress = .nan
        #expect(ContinueWatchingCardPolicy.remainingSeconds(for: history) == nil)
        history.progress = 400
        #expect(ContinueWatchingCardPolicy.remainingSeconds(for: history) == 0)
    }

    @Test func heroLeavesRoomForResumeCardsAndAdaptsToTheWindow() {
        let resumed = DiscoverLayoutPolicy.heroHeight(viewportHeight: 800, hasContinueWatching: true, accessibilitySize: false)
        let newViewer = DiscoverLayoutPolicy.heroHeight(viewportHeight: 800, hasContinueWatching: false, accessibilitySize: false)
        #expect(abs(resumed - 400) < 0.001)
        #expect(abs(newViewer - 512) < 0.001)
        #expect(resumed < newViewer)
        // The resume rail (180pt cards plus header) still fits under the banner.
        #expect(resumed + 28 + 44 + MediaCardPresentation.continueWatching.height <= 800)
        #expect(DiscoverLayoutPolicy.heroHeight(viewportHeight: 600, hasContinueWatching: true, accessibilitySize: false) == 340)
        #expect(DiscoverLayoutPolicy.heroHeight(viewportHeight: 1800, hasContinueWatching: false, accessibilitySize: false) == 560)
        #expect(DiscoverLayoutPolicy.heroHeight(viewportHeight: 600, hasContinueWatching: true, accessibilitySize: true) == 560)
        for invalid: CGFloat in [0, -1, .nan, .infinity] {
            #expect(DiscoverLayoutPolicy.heroHeight(viewportHeight: invalid, hasContinueWatching: true, accessibilitySize: false) == 560)
        }
    }

    @MainActor
    @Test func artworkFreeResumeCardRemainsCompactAndKeepsItsWidthAtLargestText() throws {
        var item = Fixtures.mediaPreview(id: "series-omdb-tt11280740", type: .series,
                                        title: "A Long Walk Across the Harbor at Dawn")
        item.episodeId = "series-omdb-tt11280740-s2e3"
        item.episodeTitle = "The Signs We Left Behind at the Old Pier"
        let card = MediaCardView(item: item, progressPercent: 0.25,
                                 presentation: .continueWatching, remainingSeconds: 2_700)
        let normal = try #require(ImageRenderer(content: card.environment(\.dynamicTypeSize, .large)).cgImage)
        let large = try #require(ImageRenderer(content: card.environment(\.dynamicTypeSize, .accessibility5)).cgImage)
        #expect(normal.width == Int(MediaCardPresentation.continueWatching.width))
        #expect(large.width == normal.width)
        // With no artwork or frame, the card must not reserve a poster stage.
        #expect(normal.height > 0 && normal.height < Int(MediaCardPresentation.continueWatching.height))
        #expect(large.height > normal.height)
    }

    @Test func heroAutoplayHonorsPauseAndAccessibility() {
        #expect(DiscoverHeroRotationPolicy.shouldRotate(count: 5, autoplayEnabled: true, voiceOver: false, reduceMotion: false))
        #expect(!DiscoverHeroRotationPolicy.shouldRotate(count: 5, autoplayEnabled: false, voiceOver: false, reduceMotion: false))
        #expect(!DiscoverHeroRotationPolicy.shouldRotate(count: 5, autoplayEnabled: true, voiceOver: true, reduceMotion: false))
        #expect(!DiscoverHeroRotationPolicy.shouldRotate(count: 5, autoplayEnabled: true, voiceOver: false, reduceMotion: true))
        for count in [-1, 0, 1] {
            #expect(!DiscoverHeroRotationPolicy.shouldRotate(count: count, autoplayEnabled: true, voiceOver: false, reduceMotion: false))
        }
        #expect(DiscoverHeroRotationPolicy.nextIndex(current: 0, count: 5) == 1)
        #expect(DiscoverHeroRotationPolicy.nextIndex(current: 4, count: 5) == 0)
        #expect(DiscoverHeroRotationPolicy.nextIndex(current: Int.max, count: 5) == 0)
        #expect(DiscoverHeroRotationPolicy.nextIndex(current: 0, count: 0) == 0)
    }

}
