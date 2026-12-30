import Foundation
import Testing
@testable import VPStudio

@Suite("Detail Series Content Coverage")
struct DetailSeriesContentCoverageTests {
    @Test func sourcesFromTheEpisodeGuideKeepTheirOriginThroughTheManualLaunch() throws {
        let detail = try sourceContents(of: "VPStudio/Views/Windows/Detail/DetailView.swift")
        let layout = try sourceContents(of: "VPStudio/Views/Windows/Detail/SeriesDetailLayout.swift")
        #expect(layout.contains("onShowSourcesFromEpisodeGuide"))
        let manual = try #require(detail.range(of: "private func playTorrent("))
        let end = try #require(detail.range(of: "private func startStreamResolution(", range: manual.upperBound..<detail.endIndex))
        let handoff = detail[manual.lowerBound..<end.lowerBound]
        #expect(handoff.contains("returnsToEpisodeGuide: sourcePanel?.returnsToEpisodeGuide == true"))
        #expect(handoff.contains("sourcePanel?.owns(sourcePanelPresentation, selection: vm.primaryPlaybackIdentity)"))
    }

    @Test
    func primaryPlayPolicyCoversMovieSeriesAndBusyStates() {
        #expect(SeriesPrimaryPlayPolicy.noStreamsMessage == "Nothing is ready to play. Check Versions for other options.")
        #expect(SeriesPrimaryPlayPolicy.selectEpisodeLabel == "Select Episode")

        #expect(SeriesPrimaryPlayPolicy.isBusy(isLocalPlayLoading: true, isPlayerOpening: false, isLoadingSeasonEpisodes: false))
        #expect(SeriesPrimaryPlayPolicy.isBusy(isLocalPlayLoading: false, isPlayerOpening: true, isLoadingSeasonEpisodes: false))
        #expect(SeriesPrimaryPlayPolicy.isBusy(isLocalPlayLoading: false, isPlayerOpening: false, isLoadingSeasonEpisodes: true))
        #expect(SeriesPrimaryPlayPolicy.isBusy(isLocalPlayLoading: false, isPlayerOpening: false, isLoadingSeasonEpisodes: false) == false)

        #expect(SeriesPrimaryPlayPolicy.isEnabled(mediaType: .movie, hasSelectedEpisode: false, isBusy: false))
        #expect(SeriesPrimaryPlayPolicy.isEnabled(mediaType: .series, hasSelectedEpisode: true, isBusy: false))
        #expect(SeriesPrimaryPlayPolicy.isEnabled(mediaType: .series, hasSelectedEpisode: false, isBusy: false) == false)
        #expect(SeriesPrimaryPlayPolicy.isEnabled(mediaType: .movie, hasSelectedEpisode: true, isBusy: true) == false)

        #expect(SeriesPrimaryPlayPolicy.title(mediaType: .series, hasSelectedEpisode: false) == "Select Episode")
        #expect(SeriesPrimaryPlayPolicy.title(mediaType: .series, hasSelectedEpisode: true) == "Play")
        #expect(SeriesPrimaryPlayPolicy.title(mediaType: .movie, hasSelectedEpisode: false) == "Play")

        #expect(SeriesPrimaryPlayPolicy.accessibilityHint(mediaType: .series, hasSelectedEpisode: false) == "Moves to episode choices before loading streams.")
        #expect(SeriesPrimaryPlayPolicy.accessibilityHint(mediaType: .movie, hasSelectedEpisode: false) == "Opens an instant stream if one is available.")
    }

    @Test
    func detailScrollAndSeasonLoadingPoliciesCoverAllVisibleBranches() {
        #expect(SeriesDetailScrollPolicy.shouldShowTorrentsSection(
            mediaType: .series,
            hasSelectedEpisode: false,
            isLoadingTorrentSearch: true,
            didSearch: false,
            hasTorrentResults: false
        ))
        #expect(SeriesDetailScrollPolicy.shouldShowTorrentsSection(
            mediaType: .series,
            hasSelectedEpisode: false,
            isLoadingTorrentSearch: false,
            didSearch: true,
            hasTorrentResults: false
        ))
        #expect(SeriesDetailScrollPolicy.shouldShowTorrentsSection(
            mediaType: .movie,
            hasSelectedEpisode: false,
            isLoadingTorrentSearch: false,
            didSearch: false,
            hasTorrentResults: true
        ))
        #expect(SeriesDetailScrollPolicy.shouldShowTorrentsSection(
            mediaType: .movie,
            hasSelectedEpisode: true,
            isLoadingTorrentSearch: false,
            didSearch: false,
            hasTorrentResults: false
        ) == false)

        #expect(SeriesSeasonLoadingPresentationPolicy.shouldShowEpisodesSection(
            hasSeasons: true,
            episodeCount: 0,
            isLoadingSeasonEpisodes: true
        ))
        #expect(SeriesSeasonLoadingPresentationPolicy.shouldShowEpisodesSection(
            hasSeasons: true,
            episodeCount: 3,
            isLoadingSeasonEpisodes: false
        ))
        #expect(SeriesSeasonLoadingPresentationPolicy.shouldShowEpisodesSection(
            hasSeasons: false,
            episodeCount: 3,
            isLoadingSeasonEpisodes: true
        ) == false)
        #expect(SeriesSeasonLoadingPresentationPolicy.loadingTitle(for: 4) == "Loading Season 4\u{2026}")
        #expect(SeriesSeasonLoadingPresentationPolicy.loadingMessage(for: 4) == "Updating episode choices for Season 4 while keeping your place on the page.")
    }

    @Test
    func contentRootPoliciesCoverNavigationBadgesAndQuickStartPrompt() {
        #expect(NavigationChromePolicy.usesSidebar(for: .leftSidebar))
        #expect(NavigationChromePolicy.usesSidebar(for: .bottomTabBar) == false)
        #expect(NavigationChromePolicy.usesBottomTabBar(for: .bottomTabBar))
        #expect(NavigationChromePolicy.usesBottomTabBar(for: .leftSidebar) == false)

        #expect(BottomTabRoutingPolicy.action(for: .environments, opensEnvironmentPicker: true) == .openEnvironmentPicker)
        #expect(BottomTabRoutingPolicy.action(for: .environments, opensEnvironmentPicker: false) == .select(.environments))
        #expect(BottomTabRoutingPolicy.action(for: .library, opensEnvironmentPicker: true) == .select(.library))

        #expect(RootTabSelectionPolicy.navigationAction(currentTab: .search, selectedTab: .search) == .resetStack)
        #expect(RootTabSelectionPolicy.navigationAction(currentTab: .search, selectedTab: .library) == .clearPath)
        #expect(RootTabSelectionPolicy.shouldResetNavigationStack(currentTab: .settings, selectedTab: .settings))
        #expect(RootTabSelectionPolicy.shouldClearNavigationPath(currentTab: .settings, selectedTab: .downloads))

        #expect(QuickStartPromptPolicy.restoredTab(from: "Search") == .search)
        #expect(QuickStartPromptPolicy.restoredTab(from: SidebarTab.library.rawValue) == .library)
        #expect(QuickStartPromptPolicy.restoredTab(from: "missing") == nil)
        #expect(QuickStartPromptPolicy.shouldShowPrompt(
            setupRecommendationNeeded: true,
            promptDismissed: false,
            selectedTab: .discover
        ))
        #expect(QuickStartPromptPolicy.shouldShowPrompt(
            setupRecommendationNeeded: true,
            promptDismissed: false,
            selectedTab: .discover,
            promptSuppressed: true
        ) == false)
        #expect(QuickStartPromptPolicy.shouldShowPrompt(
            setupRecommendationNeeded: true,
            promptDismissed: false,
            selectedTab: .library
        ) == false)
    }

    @Test
    func detailTorrentsAndRatingSheetRetainBranchSpecificCopy() throws {
        let torrentsSource = try sourceContents(of: "VPStudio/Views/Windows/Detail/DetailTorrentsSection.swift")
        #expect(torrentsSource.contains("\"Episode Changed\""))
        #expect(torrentsSource.contains("\"Selected \\(selectedEpisode.displayTitle). Run a new search for this episode.\""))
        #expect(torrentsSource.contains("\"Select an Episode\""))
        #expect(torrentsSource.contains("\"Choose an episode, then use Play or Sources.\""))
        #expect(torrentsSource.contains("\"Use Play for an instant stream, or Sources to see your choices.\""))
        #expect(torrentsSource.contains("Label(\"Load \\(viewModel.nextTorrentBatchCount) More\", systemImage: \"plus.circle\")"))
        #expect(torrentsSource.contains("InlineLoadingStatusView("))

        let ratingSource = try sourceContents(of: "VPStudio/Views/Windows/Detail/DetailRatingSheet.swift")
        #expect(ratingSource.contains("if draft.scale == .likeDislike"))
        #expect(ratingSource.contains("} else if draft.scale == .oneToTen {"))
        #expect(ratingSource.contains("Slider("))
        #expect(ratingSource.contains("try await viewModel.commitRatingDraft(draft)"))
        #expect(ratingSource.contains("draft.remove()"))
        #expect(!ratingSource.contains("onEditingChanged:"))
        #expect(!ratingSource.contains("await viewModel.submitFeedback"))
        #expect(ratingSource.contains("requiresReload = true"))
    }

    @Test
    func seriesDetailCopyNowPromptsPlaybackOptionsWhenNoEpisodeSelected() throws {
        let detailSource = try sourceContents(of: "VPStudio/Views/Windows/Detail/SeriesDetailLayout.swift")
        #expect(detailSource.contains("if mediaType == .series, viewModel.selectedEpisode == nil {\n            episodeScrollRequest += 1"))
        #expect(detailSource.contains("Select an episode to load streams and update watched state.") == false)
    }

    @Test func episodeGuideSearchKeepsActionsOnTheChosenResult() throws {
        let layout = try sourceContents(of: "VPStudio/Views/Windows/Detail/SeriesDetailLayout.swift")
        let start = try #require(layout.range(of: "private func ownsEpisodeGuideAction("))
        let end = try #require(layout.range(of: "private var manualEpisodeEntry", range: start.upperBound..<layout.endIndex))
        let actions = layout[start.lowerBound..<end.lowerBound]
        #expect(actions.contains("viewModel.primaryPlaybackIdentity == identity"))
        #expect(actions.contains("isLoading: viewModel.isLoading(.seasonEpisodes)"))
        #expect(actions.contains("guide.displayedEpisode(matching: episode) == selected"))
        #expect(actions.contains("(onPlayFromEpisodeGuide ?? onPlayPrimary)()"))
        #expect(actions.contains("(onShowSourcesFromEpisodeGuide ?? showEpisodeSources)()"))
        #expect(!actions.contains("onPlayNext("))

        let guideStart = try #require(layout.range(of: "private func episodesSection("))
        let guideEnd = try #require(layout.range(of: "private func episodeCard(", range: guideStart.upperBound..<layout.endIndex))
        let guide = layout[guideStart.lowerBound..<guideEnd.lowerBound]
        let header = try #require(guide.range(of: "episodeGuideActions(selected,"))
        let rows = try #require(guide.range(of: "LazyVStack("))
        let rowAction = try #require(guide.range(of: "episodeGuideActions(episode,"))
        #expect(header.lowerBound < rows.lowerBound && rows.lowerBound < rowAction.lowerBound)
        #expect(guide.contains("guide.actionPlacement == .guideHeader"))
        #expect(guide.contains("guide.showsRowActions(for: episode, selected: selected,"))
        #expect(guide.contains("directlySelectedID: directlySelectedGuideRowID"))
    }

    @Test func guideReturnIsReadOnMountAndDoesNotOverrideNewScrollInput() throws {
        let detail = try sourceContents(of: "VPStudio/Views/Windows/Detail/DetailView.swift")
        let layout = try sourceContents(of: "VPStudio/Views/Windows/Detail/SeriesDetailLayout.swift")
        #expect(detail.contains("onPlayFromEpisodeGuide: { playPrimary(vm, returnsToEpisodeGuide: true) }"))
        #expect(detail.contains("showPlaybackSources(vm, search: true, returnsToEpisodeGuide: true)"))
        #expect(detail.contains("showPlaybackSources(vm, returnsToEpisodeGuide: returnsToEpisodeGuide)"))
        #expect(detail.contains("showPlaybackSources(viewModel, search: true, returnsToEpisodeGuide: offered.returnsToEpisodeGuide)"))
        #expect(detail.contains("guard !readEpisodeGuideReturnOnMount else { return }"))
        let start = try #require(layout.range(of: ".task(id: readyEpisodeGuideReturn)"))
        let end = try #require(layout.range(of: ".onScrollPhaseChange", range: start.upperBound..<layout.endIndex))
        let returnTask = layout[start.lowerBound..<end.lowerBound]
        #expect(returnTask.contains("consumeEpisodeGuideReturn?(id) == true"))
        #expect(returnTask.contains("!hasTakenScrollControl"))
        #expect(returnTask.contains("transaction.disablesAnimations = true"))
        #expect(returnTask.contains("scrollProxy.scrollTo(episodesSectionID, anchor: .top)"))
    }
}

private func sourceContents(of relativePath: String) throws -> String {
    let root = TestSourceTree.url(#filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    return try String(contentsOf: root.appendingPathComponent(relativePath), encoding: .utf8)
}
