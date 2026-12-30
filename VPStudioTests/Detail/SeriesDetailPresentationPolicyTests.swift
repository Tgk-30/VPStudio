import Foundation
import Testing
@testable import VPStudio

// MARK: - SeriesPrimaryPlayPolicy

@Suite("SeriesPrimaryPlayPolicy")
struct SeriesPrimaryPlayPolicyTests {

    // MARK: isBusy

    @Test func isBusyReturnsFalseWhenAllFlagsAreFalse() {
        #expect(
            SeriesPrimaryPlayPolicy.isBusy(
                isLocalPlayLoading: false,
                isPlayerOpening: false,
                isLoadingSeasonEpisodes: false
            ) == false
        )
    }

    @Test func isBusyReturnsTrueWhenLocalPlayLoading() {
        #expect(
            SeriesPrimaryPlayPolicy.isBusy(
                isLocalPlayLoading: true,
                isPlayerOpening: false,
                isLoadingSeasonEpisodes: false
            ) == true
        )
    }

    @Test func isBusyReturnsTrueWhenPlayerOpening() {
        #expect(
            SeriesPrimaryPlayPolicy.isBusy(
                isLocalPlayLoading: false,
                isPlayerOpening: true,
                isLoadingSeasonEpisodes: false
            ) == true
        )
    }

    @Test func isBusyReturnsTrueWhenLoadingSeasonEpisodes() {
        #expect(
            SeriesPrimaryPlayPolicy.isBusy(
                isLocalPlayLoading: false,
                isPlayerOpening: false,
                isLoadingSeasonEpisodes: true
            ) == true
        )
    }

    @Test func isBusyReturnsTrueWhenAllFlagsAreTrue() {
        #expect(
            SeriesPrimaryPlayPolicy.isBusy(
                isLocalPlayLoading: true,
                isPlayerOpening: true,
                isLoadingSeasonEpisodes: true
            ) == true
        )
    }

    // MARK: isEnabled

    @Test(arguments: [
        (MediaType.movie, false, false, true),
        (MediaType.movie, true,  false, true),
        (MediaType.series, false, false, false),
        (MediaType.series, true,  false, true),
        (MediaType.movie, false, true,  false),
        (MediaType.movie, true,  true,  false),
        (MediaType.series, false, true,  false),
        (MediaType.series, true,  true,  false),
    ] as [(MediaType, Bool, Bool, Bool)])
    func isEnabledPermutations(mediaType: MediaType, hasSelectedEpisode: Bool, isBusy: Bool, expected: Bool) {
        let result = SeriesPrimaryPlayPolicy.isEnabled(
            mediaType: mediaType,
            hasSelectedEpisode: hasSelectedEpisode,
            isBusy: isBusy
        )
        #expect(result == expected)
    }

    // MARK: title

    @Test func titleIsPlayForMovieWithoutSelection() {
        #expect(SeriesPrimaryPlayPolicy.title(mediaType: .movie, hasSelectedEpisode: false) == "Play")
    }

    @Test func titleIsPlayForMovieWithSelection() {
        #expect(SeriesPrimaryPlayPolicy.title(mediaType: .movie, hasSelectedEpisode: true) == "Play")
    }

    @Test func titleIsSelectEpisodeForSeriesWithoutSelection() {
        #expect(
            SeriesPrimaryPlayPolicy.title(mediaType: .series, hasSelectedEpisode: false)
            == SeriesPrimaryPlayPolicy.selectEpisodeLabel
        )
    }

    @Test func titleIsPlayForSeriesWithSelection() {
        #expect(SeriesPrimaryPlayPolicy.title(mediaType: .series, hasSelectedEpisode: true) == "Play")
    }

    @Test(arguments: [MediaType.movie, .series])
    func eligibleSavedProgressOffersResume(mediaType: MediaType) {
        #expect(SeriesPrimaryPlayPolicy.title(mediaType: mediaType, hasSelectedEpisode: true, hasResumePoint: true) == "Resume")
        #expect(SeriesPrimaryPlayPolicy.accessibilityHint(mediaType: mediaType, hasSelectedEpisode: true, hasResumePoint: true)
            == "Resumes from your saved position using an instant stream.")
    }

    /// Batch 50: after Close on a finished film the main button offers to play
    /// it again; a saved position still resumes.
    @Test(arguments: [MediaType.movie, .series])
    func aWatchedTitleWithoutASavedPositionOffersPlayAgain(mediaType: MediaType) {
        #expect(SeriesPrimaryPlayPolicy.title(mediaType: mediaType, hasSelectedEpisode: true, isWatched: true) == "Play Again")
        #expect(SeriesPrimaryPlayPolicy.accessibilityHint(mediaType: mediaType, hasSelectedEpisode: true, isWatched: true)
            == "Plays it again from the beginning using an instant stream.")
        #expect(SeriesPrimaryPlayPolicy.accessibilityHint(mediaType: mediaType, hasSelectedEpisode: true,
            hasDownloadedCopy: true, isWatched: true) == "Plays the downloaded file again from the beginning.")
        #expect(SeriesPrimaryPlayPolicy.title(mediaType: mediaType, hasSelectedEpisode: true,
            hasResumePoint: true, isWatched: true) == "Resume")
        #expect(SeriesPrimaryPlayPolicy.title(mediaType: mediaType, hasSelectedEpisode: true, isWatched: false) == "Play")
    }

    @Test func aWatchedSeriesStillAsksForAnEpisodeFirst() {
        #expect(SeriesPrimaryPlayPolicy.title(mediaType: .series, hasSelectedEpisode: false, isWatched: true) == "Select Episode")
    }

    @Test func savedProgressDoesNotBypassSelectingASeriesEpisode() {
        #expect(SeriesPrimaryPlayPolicy.title(mediaType: .series, hasSelectedEpisode: false, hasResumePoint: true) == "Select Episode")
        #expect(SeriesPrimaryPlayPolicy.accessibilityHint(mediaType: .series, hasSelectedEpisode: false, hasResumePoint: true)
            == "Moves to episode choices before loading streams.")
    }

    // MARK: accessibilityHint

    @Test func accessibilityHintForMovieWithoutSelection() {
        #expect(
            SeriesPrimaryPlayPolicy.accessibilityHint(mediaType: .movie, hasSelectedEpisode: false)
            == "Opens an instant stream if one is available."
        )
    }

    @Test func accessibilityHintForMovieWithSelection() {
        #expect(
            SeriesPrimaryPlayPolicy.accessibilityHint(mediaType: .movie, hasSelectedEpisode: true)
            == "Opens an instant stream if one is available."
        )
    }

    @Test func accessibilityHintForSeriesWithoutSelection() {
        #expect(
            SeriesPrimaryPlayPolicy.accessibilityHint(mediaType: .series, hasSelectedEpisode: false)
            == "Moves to episode choices before loading streams."
        )
    }

    @Test func accessibilityHintForSeriesWithSelection() {
        #expect(
            SeriesPrimaryPlayPolicy.accessibilityHint(mediaType: .series, hasSelectedEpisode: true)
            == "Opens an instant stream if one is available."
        )
    }
}

// MARK: - SeriesDetailPresentationPolicy

@Suite("SeriesDetailPresentationPolicy")
struct SeriesDetailPresentationPolicyTests {
    @Test func theWordsNameTheHistoryOnlyWhenAYAWFServerMayKnowMore() {
        let title = SeriesDetailPresentationPolicy.watchStatusTitle
        #expect(title(.notWatched, true) == "Not in this device’s history")
        #expect(title(.notWatched, false) == "Not watched")
        for state in [DetailWatchStatusState.watched, .inProgress, .selectionRequired] {
            #expect(title(state, true) == state.label)
        }
        for language in [NavigationLanguage.portuguese, .french, .spanish, .german, .italian, .arabic] {
            let words = PlayerDockText.text(title(.notWatched, true), language)
            #expect(words != "Not in this device’s history")
            #expect(words != PlayerDockText.text("Not watched", language))
        }
    }

    @Test func episodeBrowserNamesSeasonsAndSpecials() {
        #expect(SeriesDetailPresentationPolicy.seasonPickerLabel(0) == "Specials")
        #expect(SeriesDetailPresentationPolicy.seasonPickerLabel(2) == "Season 2")
    }

    @Test func remainingTimeRequiresARealResumableCheckpoint() {
        let history = WatchHistory(id: "saved", mediaId: "series", episodeId: "s2e4", title: "Episode",
                                   progress: 120, duration: 600, watchedAt: Date(), isCompleted: false)
        #expect(SeriesDetailPresentationPolicy.remainingEpisodeTime(history: history, resume: 120) == "8m left")
        #expect(SeriesDetailPresentationPolicy.remainingEpisodeTime(history: history, resume: nil) == nil)
        #expect(SeriesDetailPresentationPolicy.remainingEpisodeTime(history: history, resume: 601) == nil)
        #expect(SeriesDetailPresentationPolicy.remainingEpisodeTime(history: history, resume: .infinity) == nil)
    }

    // MARK: seasonCountText

    @Test func seasonCountTextReturnsNilForZero() {
        #expect(SeriesDetailPresentationPolicy.seasonCountText(0) == nil)
    }

    @Test func seasonCountTextSingular() {
        #expect(SeriesDetailPresentationPolicy.seasonCountText(1) == "1 Season")
    }

    @Test func seasonCountTextPlural() {
        #expect(SeriesDetailPresentationPolicy.seasonCountText(3) == "3 Seasons")
    }

    // MARK: runtimeText

    @Test func runtimeTextReturnsNilForNil() {
        #expect(SeriesDetailPresentationPolicy.runtimeText(minutes: nil) == nil)
    }

    @Test func runtimeTextReturnsNilForZero() {
        #expect(SeriesDetailPresentationPolicy.runtimeText(minutes: 0) == nil)
    }

    /// The rule since 2026-12-20 (SeriesDetailPresentationPolicy.runtimeText, "One runtime
    /// format everywhere, as on the Home banner"): hours and minutes from an hour up, else minutes.
    @Test func runtimeTextUsesTheHomeBannerFormat() {
        #expect(SeriesDetailPresentationPolicy.runtimeText(minutes: 90) == "1h 30m")
        #expect(SeriesDetailPresentationPolicy.runtimeText(minutes: 151) == "2h 31m")
        #expect(SeriesDetailPresentationPolicy.runtimeText(minutes: 42) == "42m")
    }

    // MARK: imdbRatingText

    @Test func imdbRatingTextReturnsNilForNil() {
        #expect(SeriesDetailPresentationPolicy.imdbRatingText(nil) == nil)
    }

    @Test func imdbRatingTextReturnsNilForZero() {
        #expect(SeriesDetailPresentationPolicy.imdbRatingText(0.0) == nil)
    }

    @Test func imdbRatingTextReturnsNilForNonFiniteOrOutOfRangeValues() {
        #expect(SeriesDetailPresentationPolicy.imdbRatingText(.nan) == nil)
        #expect(SeriesDetailPresentationPolicy.imdbRatingText(.infinity) == nil)
        #expect(SeriesDetailPresentationPolicy.imdbRatingText(10.1) == nil)
    }

    @Test func imdbRatingTextFormatsPositiveValue() {
        #expect(SeriesDetailPresentationPolicy.imdbRatingText(8.5) == "8.5 IMDb")
    }

    // MARK: episodeContextText

    @Test func episodeContextTextFormatsCorrectly() {
        #expect(SeriesDetailPresentationPolicy.episodeContextText(season: 2, episodeNumber: 5) == "S2:E5")
    }

    // MARK: episodeRuntimeText

    @Test func episodeRuntimeTextReturnsNilForNil() {
        #expect(SeriesDetailPresentationPolicy.episodeRuntimeText(minutes: nil) == nil)
    }

    @Test func episodeRuntimeTextReturnsNilForZero() {
        #expect(SeriesDetailPresentationPolicy.episodeRuntimeText(minutes: 0) == nil)
    }

    @Test func episodeRuntimeTextReturnsFormattedMinutes() {
        #expect(SeriesDetailPresentationPolicy.episodeRuntimeText(minutes: 42) == "• 42m")
    }

    // MARK: episodeTitle

    @Test func episodeTitleFallsBackToEpisodeNumberWhenNil() {
        #expect(SeriesDetailPresentationPolicy.episodeTitle(nil, episodeNumber: 3) == "Episode 3")
    }

    @Test func episodeTitleFallsBackToEpisodeNumberWhenEmpty() {
        #expect(SeriesDetailPresentationPolicy.episodeTitle("", episodeNumber: 3) == "Episode 3")
    }

    @Test func episodeTitleReturnsProvidedTitle() {
        #expect(SeriesDetailPresentationPolicy.episodeTitle("Pilot", episodeNumber: 1) == "Pilot")
    }

    // MARK: episodeAccessibilityLabel

    @Test func episodeAccessibilityLabelWithTitle() {
        #expect(
            SeriesDetailPresentationPolicy.episodeAccessibilityLabel(episodeNumber: 2, title: "The Storm")
            == "Episode 2, The Storm"
        )
    }

    @Test func episodeAccessibilityLabelWithoutTitle() {
        #expect(
            SeriesDetailPresentationPolicy.episodeAccessibilityLabel(episodeNumber: 2, title: nil)
            == "Episode 2"
        )
    }

    // MARK: episodeAccessibilityValue

    @Test func episodeAccessibilityValueWatchedAndSelected() {
        #expect(
            SeriesDetailPresentationPolicy.episodeAccessibilityValue(state: .watched, isSelected: true)
            == "Watched, selected"
        )
    }

    @Test func episodeAccessibilityValueWatchedNotSelected() {
        #expect(
            SeriesDetailPresentationPolicy.episodeAccessibilityValue(state: .watched, isSelected: false)
            == "Watched"
        )
    }

    @Test func episodeAccessibilityValueNotWatchedSelected() {
        #expect(
            SeriesDetailPresentationPolicy.episodeAccessibilityValue(state: .notWatched, isSelected: true)
            == "Not watched, selected"
        )
    }

    @Test func episodeAccessibilityValueNotWatchedNotSelected() {
        #expect(
            SeriesDetailPresentationPolicy.episodeAccessibilityValue(state: .notWatched, isSelected: false)
            == "Not watched"
        )
    }

    @Test func episodeShelfShowsTheActualResumableCheckpointEvenForARewatch() {
        let history = WatchHistory(id: "resume", mediaId: "series", episodeId: "s2e4", title: "Episode 4",
                                   progress: 600, duration: 1_800, watchedAt: Date(), isCompleted: false)
        let row = SeriesDetailPresentationPolicy.episodePlayback(history: history, isWatched: true)
        #expect(row.state == .inProgress)
        #expect(row.progress == 1.0 / 3)
        #expect(row.resume == 600)
        #expect(row.remaining == "20m left")
        #expect(SeriesDetailPresentationPolicy.episodeAccessibilityValue(state: row.state, isSelected: true,
            remaining: row.remaining) == "In Progress, 20m left, selected")
    }

    @Test(arguments: [0.0, 14.99, 1_700.0, .infinity, .nan])
    func episodeShelfDoesNotAdvertiseUnusableProgress(position: TimeInterval) {
        let history = WatchHistory(id: "no-resume", mediaId: "series", title: "Episode",
            progress: position, duration: 1_800, watchedAt: Date(), isCompleted: false)
        let row = SeriesDetailPresentationPolicy.episodePlayback(history: history, isWatched: false)
        #expect(row.state == .notWatched)
        #expect(row.resume == nil && row.progress == nil && row.remaining == nil)
    }

    @Test func episodeShelfKeepsUnknownDurationHonestAndCompletionWins() {
        var history = WatchHistory(id: "unknown", mediaId: "series", title: "Episode",
            progress: 24, duration: 0, watchedAt: Date(), isCompleted: false)
        let active = SeriesDetailPresentationPolicy.episodePlayback(history: history, isWatched: false)
        #expect(active.resume == 24 && active.progress == nil && active.remaining == nil)
        history.isCompleted = true
        let complete = SeriesDetailPresentationPolicy.episodePlayback(history: history, isWatched: false)
        #expect(complete.state == .watched && complete.resume == nil)
    }

    @Test func episodeGuideUsesOneTimingSourcePerPlaybackState() {
        var history = WatchHistory(id: "shorter-cut", mediaId: "series", episodeId: "s2e1", title: "Episode 1",
            progress: 95.25, duration: 1_800, watchedAt: Date(), isCompleted: false)
        let known = SeriesDetailPresentationPolicy.episodePlayback(history: history, isWatched: true)
        #expect(known.timingText(catalogRuntime: 45) == "29m left")
        #expect(known.timingText(catalogRuntime: nil) == "29m left")
        history.duration = 0
        let unknown = SeriesDetailPresentationPolicy.episodePlayback(history: history, isWatched: false)
        #expect(unknown.timingText(catalogRuntime: 45) == "Resume from 1:35")
        #expect(unknown.progress == nil)
        let unwatched = SeriesDetailPresentationPolicy.episodePlayback(history: nil, isWatched: false)
        // Catalog runtimes use the Home banner format (runtimeTextUsesTheHomeBannerFormat).
        #expect(unwatched.timingText(catalogRuntime: 45) == "45m")
        #expect(unwatched.timingText(catalogRuntime: 0) == nil)
        history.isCompleted = true
        let completed = SeriesDetailPresentationPolicy.episodePlayback(history: history, isWatched: true)
        #expect(completed.timingText(catalogRuntime: 45) == "45m")
    }

    // MARK: episodeWatchLabel

    @Test func episodeWatchLabelWatched() {
        #expect(SeriesDetailPresentationPolicy.episodePlayback(history: nil, isWatched: true).state.label == "Watched")
    }

    @Test func episodeWatchLabelNotWatched() {
        #expect(SeriesDetailPresentationPolicy.episodePlayback(history: nil, isWatched: false).state.label == "Not watched")
    }

    // MARK: episodeWatchActionTitle

    @Test func episodeWatchActionTitleMarkUnwatched() {
        #expect(
            SeriesDetailPresentationPolicy.episodeWatchActionTitle(isWatched: true)
            == "Mark Episode as Unwatched"
        )
    }

    @Test func episodeWatchActionTitleMarkWatched() {
        #expect(
            SeriesDetailPresentationPolicy.episodeWatchActionTitle(isWatched: false)
            == "Mark Episode as Watched"
        )
    }

    // MARK: watchStatusIcon

    @Test func watchStatusIconForWatched() {
        #expect(SeriesDetailPresentationPolicy.watchStatusIcon(for: .watched) == "checkmark.circle.fill")
    }

    @Test func watchStatusIconForInProgress() {
        #expect(SeriesDetailPresentationPolicy.watchStatusIcon(for: .inProgress) == "play.circle.fill")
    }

    @Test func watchStatusIconForNotWatched() {
        #expect(SeriesDetailPresentationPolicy.watchStatusIcon(for: .notWatched) == "circle")
    }

    @Test func watchStatusIconForSelectionRequired() {
        #expect(
            SeriesDetailPresentationPolicy.watchStatusIcon(for: .selectionRequired)
            == "rectangle.and.hand.point.up.left.fill"
        )
    }

    // MARK: selectedEpisodeWatchState

    @Test func selectedEpisodeWatchStateRequiresSelection() {
        #expect(
            SeriesDetailPresentationPolicy.selectedEpisodeWatchState(
                hasSelectedEpisode: false,
                isSelectedEpisodeCompleted: false
            ) == .selectionRequired
        )
    }

    @Test func selectedEpisodeWatchStateWatched() {
        #expect(
            SeriesDetailPresentationPolicy.selectedEpisodeWatchState(
                hasSelectedEpisode: true,
                isSelectedEpisodeCompleted: true
            ) == .watched
        )
    }

    @Test func selectedEpisodeWatchStateNotWatched() {
        #expect(
            SeriesDetailPresentationPolicy.selectedEpisodeWatchState(
                hasSelectedEpisode: true,
                isSelectedEpisodeCompleted: false
            ) == .notWatched
        )
    }

    @Test func selectedEpisodeWatchStateCompletedFlagIgnoredWhenNoSelection() {
        #expect(
            SeriesDetailPresentationPolicy.selectedEpisodeWatchState(
                hasSelectedEpisode: false,
                isSelectedEpisodeCompleted: true
            ) == .selectionRequired
        )
    }

    // MARK: seriesWatchProgressLabel

    @Test func seriesWatchProgressLabelZeroTotalEdgeCase() {
        #expect(
            SeriesDetailPresentationPolicy.seriesWatchProgressLabel(
                watchedCount: 0,
                seasonEpisodeCounts: []
            ) == "Series Actions"
        )
    }

    @Test func seriesWatchProgressLabelSomeWatched() {
        #expect(
            SeriesDetailPresentationPolicy.seriesWatchProgressLabel(
                watchedCount: 3,
                seasonEpisodeCounts: [5, 5]
            ) == "3/10 watched"
        )
    }

    @Test func seriesWatchProgressLabelAllWatched() {
        #expect(
            SeriesDetailPresentationPolicy.seriesWatchProgressLabel(
                watchedCount: 10,
                seasonEpisodeCounts: [5, 5]
            ) == "10/10 watched"
        )
    }

    @Test func seriesWatchProgressLabelWatchedCountExceedsComputedTotal() {
        // watchedCount is used as the total when it exceeds the sum of seasonEpisodeCounts
        #expect(
            SeriesDetailPresentationPolicy.seriesWatchProgressLabel(
                watchedCount: 12,
                seasonEpisodeCounts: [5, 5]
            ) == "12/12 watched"
        )
    }
}
