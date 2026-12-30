import SwiftUI
import Testing
@testable import VPStudio

@Suite("Detail Hero Artwork Sources")
struct DetailHeroArtworkSourcesTests {
    private func card(id: String = "movie-omdb-tt1234567", type: MediaType = .movie) -> MediaPreview {
        MediaPreview(id: id, type: type, title: "Same Title", year: 2024,
                     posterPath: "/browse-poster.jpg", backdropPath: "/browse-backdrop.jpg")
    }

    @Test
    func missingOrRejectedDetailArtworkKeepsTheMatchingCard() {
        let preview = card()
        let detail = MediaItem(id: "tt1234567", type: .movie, title: preview.title,
                               posterPath: "https://unapproved.example/poster.jpg")
        let sources = DetailHeroArtworkSources(detail: detail, preview: preview)
        #expect(sources.backdrop.preferred == nil)
        #expect(sources.backdrop.alternate == preview.backdropURL)
        #expect(sources.poster.preferred == nil)
        #expect(sources.poster.alternate == preview.posterURL)
        #expect(sources.poster.mayRequestAlternate(after: .empty))
        let unresolved = DetailHeroArtworkSources(detail: nil, preview: preview)
        #expect(unresolved.backdrop.alternate == preview.backdropURL)
    }

    @Test
    func viableDetailArtworkWinsAndColdAlternatesWaitForFailure() {
        let preview = card()
        let detail = MediaItem(id: preview.id, type: .movie, title: preview.title,
                               posterPath: "/detail-poster.jpg", backdropPath: preview.backdropPath)
        let sources = DetailHeroArtworkSources(detail: detail, preview: preview)
        #expect(sources.backdrop.preferred == detail.backdropURL)
        #expect(sources.backdrop.alternate == nil)
        #expect(sources.poster.preferred == detail.posterURL)
        #expect(sources.poster.alternate == preview.posterURL)
        #expect(!sources.poster.mayRequestAlternate(after: .empty))
        #expect(!sources.poster.mayRequestAlternate(after: .success(Image(systemName: "photo"))))
        #expect(sources.poster.mayRequestAlternate(after: .failure(URLError(.fileDoesNotExist))))
        #expect(!sources.backdrop.mayRequestAlternate(after: .failure(URLError(.fileDoesNotExist))))
    }

    @Test
    func tmdbAliasCanRetainArtworkButConflictingIMDbOrMediaTypeCannot() {
        var preview = card()
        preview.tmdbId = 52
        let alias = MediaItem(id: "movie-tmdb-52", type: .movie, title: preview.title)
        #expect(DetailHeroArtworkSources(detail: alias, preview: preview).poster.alternate == preview.posterURL)
        let differentTitle = MediaItem(id: "tt7654321", type: .movie, title: preview.title, year: 2024, tmdbId: 52)
        let differentKind = MediaItem(id: preview.id, type: .series, title: preview.title, year: 2024, tmdbId: 52)
        for mismatch in [differentTitle, differentKind] {
            let sources = DetailHeroArtworkSources(detail: mismatch, preview: preview)
            #expect(sources.poster.alternate == nil)
            #expect(sources.backdrop.alternate == nil)
        }
    }

    @Test
    func episodeStillAndUnapprovedPathsDoNotBecomeTitleArtwork() {
        var preview = card(id: "series-tmdb-52", type: .series)
        preview.episodeId = "episode-tmdb-384"
        preview.episodeStillPath = "/episode-still.jpg"
        preview.backdropPath = nil
        preview.posterPath = "file:///private/portrait.jpg"
        let detail = MediaItem(id: preview.id, type: preview.type, title: preview.title)
        let sources = DetailHeroArtworkSources(detail: detail, preview: preview)
        #expect(sources.backdrop.alternate == nil)
        #expect(sources.poster.alternate == nil)
    }

    @Test
    func cacheRetainsOnlyMissingArtworkAndNeverRewritesTheIdentity() {
        let preview = card()
        let detail = MediaItem(id: "tt1234567", type: .movie, title: "New Catalog Title",
                               backdropPath: "/new-banner.jpg", overview: "New synopsis")
        var expected = detail
        expected.posterPath = preview.posterPath
        #expect(DetailMediaIdentityPolicy.cacheItemRetainingPreviewArtwork(detail, preview: preview) == expected)

        let mismatch = card(id: "tt7654321")
        #expect(DetailMediaIdentityPolicy.cacheItemRetainingPreviewArtwork(detail, preview: mismatch) == detail)
        var unsafe = preview
        unsafe.posterPath = "https://unapproved.example/poster.jpg"
        #expect(DetailMediaIdentityPolicy.cacheItemRetainingPreviewArtwork(detail, preview: unsafe) == detail)
    }
}

// MARK: - DetailInitialAction Tests

@Suite("DetailInitialAction Tests")
struct DetailInitialActionTests {
    @Test("rawValue for none")
    func noneRawValue() {
        #expect(DetailInitialAction.none.rawValue == "none")
    }

    @Test("rawValue for resumePlayback")
    func resumePlaybackRawValue() {
        #expect(DetailInitialAction.resumePlayback.rawValue == "resumePlayback")
    }

    @Test("rawValue for playBestCached")
    func playBestCachedRawValue() {
        #expect(DetailInitialAction.playBestCached.rawValue == "playBestCached")
    }

    @Test("cases are hashable")
    func casesAreHashable() {
        let _ = DetailInitialAction.none.hashValue
        let _ = DetailInitialAction.resumePlayback.hashValue
        let _ = DetailInitialAction.playBestCached.hashValue
    }
}

// MARK: - DetailAutoSearchPolicy Tests

@Suite("DetailAutoSearchPolicy Tests")
struct DetailAutoSearchPolicyTestsViewsDetailviewpolicytests {
    @Test("returns false when no media item")
    func returnsFalseWhenNoMediaItem() {
        #expect(DetailAutoSearchPolicy.shouldAutoSearch(
            previewType: .movie,
            hasMediaItem: false,
            hasSelectedEpisode: false,
            hasExplicitEpisodeContext: false
        ) == false)
    }

    @Test("returns true for movie with media item")
    func returnsTrueForMovieWithMediaItem() {
        #expect(DetailAutoSearchPolicy.shouldAutoSearch(
            previewType: .movie,
            hasMediaItem: true,
            hasSelectedEpisode: false,
            hasExplicitEpisodeContext: false
        ) == true)
    }

    @Test("returns false for series regardless of episode context")
    func returnsFalseForSeries() {
        #expect(DetailAutoSearchPolicy.shouldAutoSearch(
            previewType: .series,
            hasMediaItem: true,
            hasSelectedEpisode: true,
            hasExplicitEpisodeContext: true
        ) == false)
    }
}

// MARK: - DetailInitialRenderPolicy Tests

@Suite("DetailInitialRenderPolicy Tests")
struct DetailInitialRenderPolicyTests {
    @Test("returns true when has viewModel and not preparing")
    func returnsTrueWhenReady() {
        #expect(DetailInitialRenderPolicy.shouldShowContent(
            hasViewModel: true,
            isPreparingInitialPresentation: false
        ) == true)
    }

    @Test("returns false when no viewModel")
    func returnsFalseWhenNoViewModel() {
        #expect(DetailInitialRenderPolicy.shouldShowContent(
            hasViewModel: false,
            isPreparingInitialPresentation: false
        ) == false)
    }

    @Test("returns false when preparing")
    func returnsFalseWhenPreparing() {
        #expect(DetailInitialRenderPolicy.shouldShowContent(
            hasViewModel: true,
            isPreparingInitialPresentation: true
        ) == false)
    }
}

// MARK: - DetailRefreshLoadingPresentationPolicy Tests

@Suite("DetailRefreshLoadingPresentationPolicy Tests")
struct DetailRefreshLoadingPresentationPolicyTests {
    @Test("refreshTitle is set correctly")
    func refreshTitleIsSet() {
        #expect(DetailRefreshLoadingPresentationPolicy.refreshTitle == "Refreshing Details")
    }

    @Test("shouldShowBlockingOverlay returns true when loading detail without media")
    func shouldShowBlockingOverlay() {
        #expect(DetailRefreshLoadingPresentationPolicy.shouldShowBlockingOverlay(
            isLoadingDetail: true,
            isLoadingSeasonEpisodes: false,
            hasMediaItem: false
        ) == true)
    }

    @Test("shouldShowBlockingOverlay returns false when has media")
    func shouldShowBlockingOverlayReturnsFalse() {
        #expect(DetailRefreshLoadingPresentationPolicy.shouldShowBlockingOverlay(
            isLoadingDetail: true,
            isLoadingSeasonEpisodes: false,
            hasMediaItem: true
        ) == false)
    }

    @Test("shouldShowRefreshIndicator returns true when loading with media")
    func shouldShowRefreshIndicator() {
        #expect(DetailRefreshLoadingPresentationPolicy.shouldShowRefreshIndicator(
            isLoadingDetail: true,
            isLoadingSeasonEpisodes: false,
            hasMediaItem: true
        ) == true)
    }

    @Test("shouldShowRefreshIndicator returns false when loading season episodes")
    func shouldShowRefreshIndicatorReturnsFalseWhenLoadingEpisodes() {
        #expect(DetailRefreshLoadingPresentationPolicy.shouldShowRefreshIndicator(
            isLoadingDetail: true,
            isLoadingSeasonEpisodes: true,
            hasMediaItem: true
        ) == false)
    }
}

// MARK: - DetailPresentationPolicy Tests

@Suite("DetailPresentationPolicy Tests")
struct DetailPresentationPolicyTests {
    @Test("activeSessionToastText is set correctly")
    func activeSessionToastTextIsSet() {
        #expect(DetailPresentationPolicy.activeSessionToastText == "A video is already playing")
    }

    @Test("yearText returns string for valid year")
    func yearTextReturnsString() {
        #expect(DetailPresentationPolicy.yearText(2024) == "2024")
    }

    @Test("yearText returns nil for nil year")
    func yearTextReturnsNil() {
        #expect(DetailPresentationPolicy.yearText(nil) == nil)
    }

    @Test("imdbRatingText returns formatted string for valid rating")
    func imdbRatingTextReturnsFormatted() {
        #expect(DetailPresentationPolicy.imdbRatingText(8.5) == "8.5")
    }

    @Test("imdbRatingText returns nil for zero rating")
    func imdbRatingTextReturnsNilForZero() {
        #expect(DetailPresentationPolicy.imdbRatingText(0) == nil)
    }

    @Test("imdbRatingText returns nil for negative rating")
    func imdbRatingTextReturnsNilForNegative() {
        #expect(DetailPresentationPolicy.imdbRatingText(-1) == nil)
    }

    @Test("runtimeText returns string for valid runtime")
    func runtimeTextReturnsString() {
        #expect(DetailPresentationPolicy.runtimeText("120 min") == "120 min")
    }

    @Test("runtimeText returns nil for nil runtime")
    func runtimeTextReturnsNil() {
        #expect(DetailPresentationPolicy.runtimeText(nil) == nil)
    }

    @Test("runtimeText returns nil for empty runtime")
    func runtimeTextReturnsNilForEmpty() {
        #expect(DetailPresentationPolicy.runtimeText("") == nil)
    }

    @Test("feedbackDraftValue returns clamped value")
    func feedbackDraftValueClamps() {
        #expect(DetailPresentationPolicy.feedbackDraftValue(currentValue: 15, scaleMode: .oneToTen) == 10)
    }

    @Test("feedbackDraftValue returns max when nil")
    func feedbackDraftValueReturnsMax() {
        #expect(DetailPresentationPolicy.feedbackDraftValue(currentValue: nil, scaleMode: .oneToTen) == 10)
    }

    @Test("shareItem returns IMDb link for IMDb IDs")
    func shareItemReturnsIMDBLink() {
        let result = DetailPresentationPolicy.shareItem(
            previewID: "tt1234567",
            previewTitle: "Test Movie",
            previewType: .movie,
            previewTMDBID: nil,
            mediaTitle: nil,
            mediaTMDBID: nil
        )
        #expect(result.contains("imdb.com"))
    }

    @Test("shareItem returns title only for legacy TMDB IDs")
    func shareItemReturnsTitleOnlyForLegacyTMDBID() {
        let result = DetailPresentationPolicy.shareItem(
            previewID: "custom-id",
            previewTitle: "Test Movie",
            previewType: .movie,
            previewTMDBID: 123,
            mediaTitle: nil,
            mediaTMDBID: nil
        )
        #expect(result == "Test Movie")
    }

    @Test("shareItem falls back to title when no links available")
    func shareItemFallsBackToTitle() {
        let result = DetailPresentationPolicy.shareItem(
            previewID: "custom-id",
            previewTitle: "Test Movie",
            previewType: .movie,
            previewTMDBID: nil,
            mediaTitle: nil,
            mediaTMDBID: nil
        )
        #expect(result == "Test Movie")
    }

    @Test("shareItem uses mediaTitle when available")
    func shareItemUsesMediaTitle() {
        let result = DetailPresentationPolicy.shareItem(
            previewID: "tt1234567",
            previewTitle: "Preview",
            previewType: .movie,
            previewTMDBID: nil,
            mediaTitle: "Media Title",
            mediaTMDBID: nil
        )
        #expect(result.contains("Media Title"))
    }
}

// MARK: - SeriesDetailPresentationPolicy Tests

@Suite("SeriesDetailPresentationPolicy Tests")
struct SeriesDetailLayoutSpacingPolicyTests {
    @Test("first viewport spacing keeps overview and lower actions from crowding")
    func firstViewportSpacingKeepsOverviewAndLowerActionsFromCrowding() {
        #expect(SeriesDetailPresentationPolicy.heroHeight == 244)
        #expect(SeriesDetailPresentationPolicy.overviewMaxWidth == 760)
        #expect(SeriesDetailPresentationPolicy.overviewLineLimit == 3)
        #expect(SeriesDetailPresentationPolicy.bottomContentPadding == VPSpace.roomy)
        #expect(SeriesDetailPresentationPolicy.bottomViewportInset == 128)
        // Spacing rhythm is now snapped to the shared 8pt grid (normal ≥ snug ≥ tight) instead of
        // the former non-grid 18/14/12 values. Pinned to the tokens so a token retune stays honest.
        #expect(SeriesDetailPresentationPolicy.contentSpacing == VPSpace.normal)
        #expect(SeriesDetailPresentationPolicy.contentTopPadding == VPSpace.normal)
        #expect(SeriesDetailPresentationPolicy.episodesSectionSpacing == VPSpace.snug)
        #expect(SeriesDetailPresentationPolicy.episodesSectionTopPadding == VPSpace.tight)
        #expect(SeriesDetailPresentationPolicy.contentSpacing >= SeriesDetailPresentationPolicy.episodesSectionSpacing)
        #expect(SeriesDetailPresentationPolicy.episodesSectionSpacing >= SeriesDetailPresentationPolicy.episodesSectionTopPadding)
        #expect(SeriesDetailPresentationPolicy.episodeCardWidth == 220)
        #expect(SeriesDetailPresentationPolicy.episodeCardHeight == 124)
        #expect(SeriesDetailPresentationPolicy.postEpisodeExtrasTopPadding == VPSpace.roomy)
    }


}

// MARK: - SeriesRateControlPolicy Tests

@Suite("SeriesRateControlPolicy Tests")
struct SeriesRateControlPolicyTests {
    @Test("visibleLabel reads 'Rate' when there is no current rating")
    func visibleLabelUnratedShowsRate() {
        #expect(SeriesRateControlPolicy.visibleLabel(currentFeedbackSummary: nil) == "Rate")
    }

    @Test("visibleLabel treats an empty summary as unrated")
    func visibleLabelEmptySummaryShowsRate() {
        #expect(SeriesRateControlPolicy.visibleLabel(currentFeedbackSummary: "") == "Rate")
    }

    @Test("visibleLabel surfaces the existing score so the control reads as editable")
    func visibleLabelRatedShowsScore() {
        // Mirrors FeedbackScaleMode.format output across scale modes.
        #expect(SeriesRateControlPolicy.visibleLabel(currentFeedbackSummary: "8/10") == "8/10")
        #expect(SeriesRateControlPolicy.visibleLabel(currentFeedbackSummary: "87/100") == "87/100")
        #expect(SeriesRateControlPolicy.visibleLabel(currentFeedbackSummary: "Liked") == "Liked")
        #expect(SeriesRateControlPolicy.visibleLabel(currentFeedbackSummary: "Disliked") == "Disliked")
    }

    @Test("glyphName is a hollow star until a rating exists, then fills")
    func glyphNameTracksRatingPresence() {
        #expect(SeriesRateControlPolicy.glyphName(hasRating: false) == "star")
        #expect(SeriesRateControlPolicy.glyphName(hasRating: true) == "star.fill")
    }
}
