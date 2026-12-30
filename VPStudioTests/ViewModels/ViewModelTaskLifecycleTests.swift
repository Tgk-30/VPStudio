import Foundation
import SwiftUI
import UIKit
import Testing
@testable import VPStudio

@Suite("ViewModel Task Lifecycle")
struct ViewModelTaskLifecycleTests {
    @Test
    func detailViewCancelsItsOwnReloadTasksOnDisappear() throws {
        // The view model's work stopping on disappear is behavioural now:
        // DetailLifecycleBehaviorTests.leavingTheDetailPageStopsItsSourceSearch.
        let source = try contents(of: "VPStudio/Views/Windows/Detail/DetailView.swift")
        #expect(source.contains("metadataReloadTask?.cancel()"))
        #expect(source.contains("libraryReloadTask?.cancel()"))
        #expect(source.contains("feedbackReloadTask?.cancel()"))
        #expect(source.contains("streamResolutionTask?.cancel()"))
    }

    @Test
    func detailViewCoalescesNotificationDrivenReloadTasks() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Detail/DetailView.swift")
        #expect(source.contains("metadataReloadTask?.cancel()"))
        #expect(source.contains("metadataReloadTask = Task { await reloadDetailForLatestMetadataKey() }"))
        for (handler, task, reload) in [
            (".onReceive(NotificationCenter.default.publisher(for: .libraryDidChange))", "libraryReloadTask", "reloadLibraryState"),
            (".onBrowserWatchHistoryChange", "historyReloadTask", "reloadWatchHistoryState"),
        ] {
            let body = try functionBody(containing: handler, in: source)
            let cancel = try requiredRange(of: "\(task)?.cancel()", in: body)
            let replacement = try requiredRange(of: "\(task) = Task {", in: body)
            #expect(cancel.lowerBound < replacement.lowerBound)
            #expect(body.contains("await vm.\(reload)()"))
            #expect(!body.contains("restoreSeriesPositionAfterPlayback"))
            #expect(!body.contains("playbackReturnTask"))
        }
        let returned = try functionBody(containing: ".onChange(of: appState.activePlayerSession.map", in: source)
        let retire = try requiredRange(of: "playbackReturnTask?.cancel()", in: returned)
        let model = try requiredRange(of: "guard let vm = viewModel else { return }", in: returned)
        let afterModel = String(returned[model.upperBound...])
        let opened = try functionBody(containing: "if current != nil", in: afterModel)
        let previous = try requiredRange(of: "guard let previous else { return }", in: returned)
        let restore = try requiredRange(of: "await vm.restoreSeriesPositionAfterPlayback(for: previous.mediaID)", in: returned)
        #expect(containsIgnoringWhitespace(opened, "vm.cancelSeriesPositionRecovery() return"))
        #expect(retire.lowerBound < model.lowerBound && model.lowerBound < previous.lowerBound
                && previous.lowerBound < restore.lowerBound)
        #expect(source.contains("feedbackReloadTask?.cancel()"))
        #expect(source.contains("feedbackReloadTask = Task { await vm.reloadFeedbackState() }"))
    }

    @Test
    func detailViewCoalescesStreamResolutionWorkPerSelection() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Detail/DetailView.swift")
        #expect(source.contains("@State private var streamResolutionTask: Task<Void, Never>?"))
        let start = try functionBody(containing: "private func startStreamResolution", in: source)
        let cancel = try requiredRange(of: "streamResolutionTask?.cancel()", in: start)
        let launch = try requiredRange(of: "let task = Task", in: start)
        #expect(cancel.lowerBound < launch.lowerBound)
        #expect(start.contains("streamResolutionTask = task"))
        #expect(start.contains("if streamResolutionID == id"))
        #expect(start.contains("guard !Task.isCancelled else { return }"))

        let onOpen = try functionBody(containing: "private func runInitialStreamResolution", in: source)
        #expect(onOpen.contains("let task = startStreamResolution"))
        #expect(onOpen.contains("await withTaskCancellationHandler"))
        #expect(onOpen.contains("task.cancel()"))
    }

    @Test
    func detailViewDropsCancelledResolutionResultsAndResetsOpeningStateOnExit() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Detail/DetailView.swift")
        let playBody = try functionBody(containing: "private func playTorrent", in: source)
        let resolveRange = try requiredRange(of: "let source = await vm.resolveManualPlaybackSource", in: playBody)
        #expect(playBody[..<resolveRange.lowerBound].contains("!Task.isCancelled && vm.primaryPlaybackIdentity == identity"))
        let postResolveBody = String(playBody[resolveRange.upperBound...])
        let cancellationRange = try requiredRange(
            of: "guard ownsSelection() else { return }",
            in: postResolveBody
        )
        let failureRange = try requiredRange(
            // The failure copy now goes through versionFailureMessage (plain sentence, never a request URL).
            of: "DetailPlaybackCopyPolicy.versionFailureMessage",
            in: postResolveBody
        )
        #expect(cancellationRange.lowerBound < failureRange.lowerBound)

        #expect(source.contains("cancelStreamResolutionAndResetPlayerOpeningState()"))
        let resetBody = try functionBody(
            containing: "private func cancelStreamResolutionAndResetPlayerOpeningState",
            in: source
        )
        let retireAttempt = try requiredRange(of: "streamResolutionID = nil", in: resetBody)
        let cancelAttempt = try requiredRange(of: "streamResolutionTask?.cancel()", in: resetBody)
        #expect(retireAttempt.lowerBound < cancelAttempt.lowerBound)
        #expect(resetBody.contains("streamResolutionTask = nil"))
        #expect(resetBody.contains("isPlayerOpening = false"))
        #expect(resetBody.contains("clearPlayerOpeningError("))
        let errorReset = try functionBody(containing: "private func clearPlayerOpeningError(", in: source)
        #expect(errorReset.contains("playerOpeningError = nil"))
        #expect(errorReset.contains("if !keepingSavedResume { savedResumeRecovery = nil }"))
        #expect(errorReset.contains("isNextEpisodePreparationError = false"))
        #expect(errorReset.contains("offeredSourcesAfterPlaybackRejection = nil"))
        #expect(resetBody.contains("openingTorrentID = nil"))
        #expect(resetBody.contains("openingTorrentAction = nil"))
    }

    @Test
    func detailViewKeysInitialTaskToPreviewIdentity() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Detail/DetailView.swift")
        #expect(source.contains(".task(id: previewTaskIdentity)"))
        #expect(source.contains("var previewTaskIdentity: String"))
        #expect(source.contains("preview.type.rawValue"))
        #expect(source.contains("preview.id"))
        #expect(source.contains("preview.tmdbId.map(String.init)"))
        #expect(source.contains("preview.episodeId"))
        #expect(source.contains("preview.seasonNumber.map(String.init)"))
        #expect(source.contains("preview.episodeNumber.map(String.init)"))
    }

    @Test
    func detailViewWiresBatchedTorrentRowsAndLoadMoreControl() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Detail/DetailTorrentsSection.swift")
        #expect(source.contains("DetailSourceShelfPlan(rows: versions,"))
        let otherRows = try functionBody(containing: "ForEach(shelf.otherRows)", in: source)
        #expect(otherRows.contains("sourceRow(torrent, style: .standard, context: context)"))
        #expect(source.contains("sourceRow(lead, style: .leadingReady, context: context)"))
        let more = try functionBody(containing: "if viewModel.canLoadMoreTorrents", in: source)
        #expect(more.contains("let shownCount = viewModel.torrentSearch.results.count"))
        #expect(more.contains("let totalCount = shownCount + viewModel.remainingTorrentCount"))
        #expect(more.contains("viewModel.loadMoreTorrentResults()"))
        #expect(more.contains("viewModel.nextTorrentBatchCount"))
        #expect(more.contains(".disabled(isPlayerOpening)"))
    }

    @Test
    func detailEpisodeSelectionDoesNotStartAnUnrequestedSourceSearch() throws {
        let layout = try contents(of: "VPStudio/Views/Windows/Detail/SeriesDetailLayout.swift")
        let rail = try functionBody(containing: "private func episodesSection(_ guide:", in: layout)
        let card = try functionBody(containing: "private func episodeCard(", in: layout)
        let sources = try functionBody(containing: "private func showEpisodeSources()", in: layout)
        #expect(containsIgnoringWhitespace(rail, "ForEach(guide.episodes) { episode in"))
        #expect(card.contains("viewModel.selectEpisodeFromVisibleGuide(episode)"))
        #expect(!card.contains("searchTorrents") && !card.contains("showSourceChoices"))
        let search = try requiredRange(of: "viewModel.showSourceChoices()", in: sources)
        let reveal = try requiredRange(of: "manualSourceScrollRequest += 1", in: sources)
        #expect(search.lowerBound < reveal.lowerBound)
        #expect(!sources.contains("await"))
    }

    @Test
    func detailViewKeysRenderedLayoutToPreviewIdentityAndAvoidsForcedResultScroll() throws {
        let detailSource = try contents(of: "VPStudio/Views/Windows/Detail/DetailView.swift")
        let layoutSource = try contents(of: "VPStudio/Views/Windows/Detail/SeriesDetailLayout.swift")

        let detailContentBody = try functionBody(containing: "func detailContent(", in: detailSource)
        #expect(detailContentBody.contains(".id(previewTaskIdentity)"))
        #expect(layoutSource.contains("ScrollView {"))
        // A user-initiated jump to the episode picker (episodeScrollRequest) is
        // allowed. Explicit Up Next -> Sources navigation also focuses results,
        // but ordinary loading must never request that focus. A separate,
        // nonanimated horizontal rail restore may reveal the saved episode.
        let totalScrollTo = layoutSource.components(separatedBy: ".scrollTo(").count - 1
        let episodeScrollTo = layoutSource.components(separatedBy: ".scrollTo(episodesSectionID").count - 1
        let sourceScrollTo = layoutSource.components(separatedBy: ".scrollTo(streamResultsAnchor").count - 1
        let episodesBody = try functionBody(containing: "private func episodesSection(_ guide:", in: layoutSource)
        let railSource = try contents(of: "VPStudio/Views/Windows/Detail/DetailEpisodeGuideTools.swift")
        let restoration = try functionBody(containing: "private func restore(from layout:", in: railSource)
        #expect(episodesBody.contains(".modifier(DetailEpisodeRailTracking("))
        #expect(episodesBody.contains("episodes: guide.episodes"))
        #expect(episodesBody.contains("savedEpisode: viewModel.episodeRailRestorationID"))
        #expect(restoration.contains("viewport.restore(savedEpisode: savedEpisode, visit: visit, layout: layout)"))
        #expect(restoration.contains("position.scrollTo(id: episode, anchor: .center)"))
        #expect(restoration.contains("position.scrollTo(id: episode, anchor: .leading)"))
        #expect(restoration.contains("transaction.disablesAnimations = true"))
        #expect(!restoration.contains("withAnimation"))
        #expect(sourceScrollTo == 1)
        #expect(totalScrollTo == episodeScrollTo + sourceScrollTo)
        #expect(layoutSource.contains("var sourceScrollRequest = 0"))
        #expect(layoutSource.contains("guard sourceScrollRequest + manualSourceScrollRequest > 0, shouldShowTorrentsSection else { return }"))
        let layoutBody = try functionBody(containing: "private var episodeBrowser:", in: layoutSource)
        #expect(layoutBody.contains("EpisodeSeasonNavigator(seasons: viewModel.seasons, selectedNumber: viewModel.selectedSeason"))
        #expect(layoutBody.contains("isDisabled: !canBrowseEpisodeSeasons"))
        #expect(layoutBody.contains("onSelect: { openSeason($0) }"))
        #expect(layoutBody.contains("episodesSection(guide)"))
        let cardBody = try functionBody(containing: "private func episodeCard(episode:", in: layoutSource)
        #expect(cardBody.contains("viewModel.selectEpisodeFromVisibleGuide(episode)"))
        #expect(cardBody.contains("episodeGuide.displayedEpisode(matching: episode)"))
        #expect(!cardBody.contains("searchTorrents()"))
        let primaryBody = try functionBody(containing: "private func activatePrimaryPlayback(next:", in: layoutSource)
        #expect(primaryBody.contains("onPlayPrimary()"))
        #expect(primaryBody.contains("onPlayNext(next)"))
        #expect(!primaryBody.contains("torrentSearch.results.first"))
        let primaryHandoff = try functionBody(containing: "private func playPrimary(", in: detailSource)
        let checkpoint = try requiredRange(of: "await vm.prepareNextEpisodeForPlayback(next)", in: primaryHandoff)
        let resume = try requiredRange(of: "let resume = vm.primaryPlaybackResumeTime != nil", in: primaryHandoff)
        let fence = try requiredRange(of: "let fence = resume ? beginSavedResumeConfirmation() : nil", in: primaryHandoff)
        let resolve = try requiredRange(of: "await vm.resolvePrimaryPlaybackSource(isExplicitResume: resume, historyCommitFence: fence)", in: primaryHandoff)
        #expect(checkpoint.lowerBound < resume.lowerBound && resume.lowerBound < fence.lowerBound && fence.lowerBound < resolve.lowerBound)
        #expect(primaryHandoff[..<resolve.lowerBound].contains("guard ownsSelection() else { return }"))
        #expect(primaryHandoff[resolve.upperBound...].hasPrefix("\n            guard ownsSelection() else { return }"))
        let actionBody = try functionBody(containing: "func runInitialActionIfNeeded(", in: detailSource)
        let sourceAction = try requiredRange(of: "if initialAction == .chooseSources {", in: actionBody)
        let sourceFocus = try requiredRange(of: "sourceScrollRequest += 1", in: actionBody)
        #expect(sourceAction.lowerBound < sourceFocus.lowerBound)
        #expect(detailSource.components(separatedBy: "sourceScrollRequest += 1").count - 1 == 2)
    }

    @Test
    func searchViewCoalescesMetadataReloadTask() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Search/SearchView.swift")
        #expect(source.contains("metadataReloadTask?.cancel()"))
        #expect(source.contains("refreshMetadataConfiguration(forceReload: true)"))
        let refresh = try functionBody(containing: "private func refreshMetadataConfiguration(", in: source)
        let cancel = try requiredRange(of: "metadataReloadTask?.cancel()", in: refresh)
        let launch = try requiredRange(of: "await reloadMetadataConfigurationAndSearch(forceReload: forceReload, retryingFailure: retryingFailure)", in: refresh)
        #expect(cancel.lowerBound < launch.lowerBound)
        #expect(source.contains("await viewModel.restoreAfterNavigation(configurationLoader:"))
    }

    @Test
    func searchViewReusesSessionRatingBadgesAcrossPlaybackReturn() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Search/SearchView.swift")
        #expect(source.contains("appState.browserTasteRatings.ratings"))
        #expect(source.contains("appState.refreshBrowserTasteRatings()"))
        #expect(source.contains("appState.refreshBrowserTasteRatings(invalidatePending: true)"))
        #expect(!source.contains("private var userRatingsReloadTask"))
        #expect(!source.contains("TasteRatingLookupPolicy.lookup(from:"))
    }

    @Test
    func libraryViewReusesSessionRatingBadgesAcrossPlaybackReturn() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Library/LibraryView.swift")
        #expect(source.contains("appState.browserTasteRatings.ratings"))
        #expect(source.contains("appState.refreshBrowserTasteRatings()"))
        #expect(source.contains("appState.refreshBrowserTasteRatings(invalidatePending: true)"))
        #expect(!source.contains("private var userRatingsReloadTask"))
        #expect(!source.contains("TasteRatingLookupPolicy.lookup(from:"))
    }

    @Test
    func contentViewTerminatesDedicatedPlayerWhenMainWindowAppears() throws {
        let source = try contents(of: "VPStudio/Views/Windows/ContentView.swift")
        #expect(!source.contains("NotificationCenter.default.post(name: .mainWindowDidActivate, object: nil)"))
        #expect(source.contains("terminatePlayerIfMainWindowOpened()"))
        #expect(source.contains("markVisible: { appState.markMainWindowDidReappearForPlayer(windowID: mainWindowID) }"))
        #expect(source.contains("markHidden: { appState.markMainWindowDidDisappearForPlayer(windowID: mainWindowID) }"))
        #expect(source.contains("markVisible()"))
        #expect(source.contains("terminate()"))
        #expect(source.contains(".onDisappear(perform: markHidden)"))
        #expect(source.contains(".onChange(of: scenePhase)"))
        #expect(source.contains("guard phase == .active else { return }"))

        let body = try functionBody(containing: "private func terminatePlayerIfMainWindowOpened()", in: source)
        #expect(body.contains("guard appState.shouldTerminatePlayerForMainWindowActivation() else { return }"))

        #expect(body.contains("if let activeSession = appState.activePlayerSession"))
        #expect(body.contains("dismissWindow(id: \"player\", value: activeSession)"))
        #expect(body.contains("dismissWindow(id: \"player\")"))

        let valueDismissRange = try requiredRange(of: "dismissWindow(id: \"player\", value: activeSession)", in: body)
        let fallbackDismissRange = try requiredRange(of: "dismissWindow(id: \"player\")", in: body)
        let terminateRange = try requiredRange(of: "appState.terminateActivePlayerSession()", in: body)
        #expect(valueDismissRange.lowerBound < fallbackDismissRange.lowerBound)
        #expect(fallbackDismissRange.lowerBound < terminateRange.lowerBound)
    }

    @Test
    func discoverContinueWatchingClearsResumeStateBeforePlayerOpenHandoff() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Discover/DiscoverView.swift")
        let body = try functionBody(containing: "private func handleContinueWatchingTap", in: source)

        #expect(!body.contains("defer { resumingItemID = nil }"))
        #expect(body.contains("let resumeItemID = preview.continueWatchingRowID"))
        #expect(body.contains("let attemptID = UUID()"))
        #expect(source.contains("guard continueWatchingResumeAttemptID == attemptID"))
        #expect(body.contains("clearContinueWatchingResumeState(for: attemptID)"))
        #expect(source.contains("continueWatchingResumeTask?.cancel()"))
        #expect(source.contains("continueWatchingResumeTask = nil"))

        let resolvedRange = try requiredRange(of: "try await appState.resolveContinueWatchingSession", in: body)
        let afterResolve = String(body[resolvedRange.upperBound...])
        let clearRange = try requiredRange(of: "clearContinueWatchingResumeState(for: attemptID)", in: afterResolve)
        let activeSessionRange = try requiredRange(of: "appState.beginEmbeddedPlayerSession(request)", in: afterResolve)
        let openWindowRange = try requiredRange(of: "presentPlayerWindow(request)", in: afterResolve)
        #expect(clearRange.lowerBound < activeSessionRange.lowerBound)
        #expect(clearRange.lowerBound < openWindowRange.lowerBound)
    }

    @Test
    func discoverContinueWatchingKeepsResumeClaimAndRevalidatesPlayerAfterResolvingSource() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Discover/DiscoverView.swift")
        let body = try functionBody(containing: "private func handleContinueWatchingTap", in: source)

        #expect(!body.contains("ExternalPlayerSettings"))
        #expect(!body.contains("openURL("))
        let requestRange = try requiredRange(of: "try await appState.resolveContinueWatchingSession", in: body)
        let afterResolve = String(body[requestRange.upperBound...])
        let owns = try functionBody(containing: "func ownsAttempt() -> Bool", in: body)
        #expect(owns.contains("!Task.isCancelled && continueWatchingResumeAttemptID == attemptID"))
        #expect(owns.contains("appState.selectedTab == .discover"))
        #expect(owns.contains("appState.discoverDetailRoute == nil && appState.discoverCollectionSelection == nil"))
        #expect(owns.contains("appState.dataMutationGeneration == generation && !appState.isResettingAllData"))
        let recoveryGuard = try requiredRange(of: "guard ownsAttempt() else { return }", in: afterResolve)
        let clear = try requiredRange(of: "clearContinueWatchingResumeState(for: attemptID)", in: afterResolve)
        #expect(recoveryGuard.lowerBound < clear.lowerBound)
        let failedSource = try functionBody(containing: "if let failure = error.sourceFailure", in: afterResolve)
        #expect(failedSource.contains("publishRecovery(failure)"))
        #expect(failedSource.contains("return"))
        let activeSessionRange = try requiredRange(
            of: "case .success(.some(let request)) where appState.activePlayerSession == nil:",
            in: afterResolve
        )
        let embeddedHandoffRange = try requiredRange(
            of: "appState.beginEmbeddedPlayerSession(request)",
            in: afterResolve
        )
        #expect(activeSessionRange.lowerBound < embeddedHandoffRange.lowerBound)
    }

    @Test
    func savedResumeCancelStaysOutsideDisabledCardsAndRetiresOnlyItsOwnAttempt() throws {
        let discover = try contents(of: "VPStudio/Views/Windows/Discover/DiscoverView.swift")
        let library = try contents(of: "VPStudio/Views/Windows/Library/LibraryView.swift")
        let pending = try contents(of: "VPStudio/Views/Windows/Discover/ContinueWatchingShelfControls.swift")
        let pendingButton = try functionBody(containing: "private var cancelButton", in: pending)
        #expect(pendingButton.contains("Button(isStartingOver ? \"Cancel Start Over\" : \"Cancel Resume\", systemImage: \"xmark\", action: onCancel)"))
        #expect(pendingButton.contains(".accessibilityIdentifier(\"saved-resume.cancel\")"))
        #expect(discover.contains("onCancelResume: (continueWatchingOrigin == .continueWatching ? pendingAttempt : nil).map { attemptID in"))
        let shelfHeader = try functionBody(containing: "private var headerAction", in: discover)
        #expect(shelfHeader.contains("SavedResumePendingControls(isStartingOver: isStartingOver, onCancel: onCancelResume)"))
        #expect(!shelfHeader.contains(".disabled("))
        #expect(discover.contains("rowHeader\n            shelfScroll"))
        #expect(discover.contains("if showCards || pendingAttempt != nil {"))
        let discoverCancel = try functionBody(containing: "private func cancelContinueWatchingResume(", in: discover)
        let discoverOwner = try requiredRange(of: "expectedAttemptID == nil || expectedAttemptID == attemptID", in: discoverCancel)
        let discoverTask = try requiredRange(of: "continueWatchingResumeTask?.cancel()", in: discoverCancel)
        #expect(discoverOwner.lowerBound < discoverTask.lowerBound)

        let surface = try requiredRange(of: "private var librarySurface: some View {", in: library)
        let afterSurface = String(library[surface.lowerBound...])
        let header = try requiredRange(of: "SavedResumePendingControls { cancelHistoryResume(token: token) }", in: afterSurface)
        let rows = try requiredRange(of: "LibraryHistoryWorkspace(presentation:", in: afterSurface)
        #expect(header.lowerBound < rows.lowerBound)
        let libraryCancel = try functionBody(containing: "private func cancelHistoryResume(", in: library)
        let libraryOwner = try requiredRange(of: "guard token == nil || historyResumeToken == token else { return }", in: libraryCancel)
        let libraryTask = try requiredRange(of: "historyResumeTask?.cancel()", in: libraryCancel)
        #expect(libraryOwner.lowerBound < libraryTask.lowerBound)

        let resume = try functionBody(containing: "private func resumeHistory(", in: library)
        #expect(resume.contains("let query = historyQuery"))
        #expect(resume.contains("&& historyQuery == query"))
    }

    @Test
    func detailViewUsesCentralEmbeddedPlayerHandoffBeforeOpeningPlayerWindow() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Detail/DetailView.swift")
        let start = try requiredRange(of: "let admission = await appState.confirmEmbeddedPlayback(", in: source)
        let end = try #require(source.range(of: "    func showActiveSessionToast(", range: start.upperBound..<source.endIndex))
        let body = String(source[start.lowerBound..<end.lowerBound])

        let ownership = try requiredRange(of: "guard !Task.isCancelled, ownsRequest(), appState.activePlayerSession == nil, hasCurrentDiscoverSuccessor() else { return }", in: body)
        let handoffRange = try requiredRange(of: "appState.beginEmbeddedPlayerSession(request)", in: body)
        let openWindowRange = try requiredRange(of: "presentPlayerWindow(request)", in: body)
        #expect(ownership.lowerBound < handoffRange.lowerBound)
        #expect(handoffRange.lowerBound < openWindowRange.lowerBound)
    }

    @Test
    func detailSourceRowChecksTheOriginalEpisodeBeforeResolvingAndAtTheHandoff() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Detail/DetailView.swift")
        let body = try functionBody(containing: "private func playTorrent(", in: source)
        let capture = try requiredRange(of: "let identity = vm.primaryPlaybackIdentity", in: body)
        let task = try requiredRange(of: "startStreamResolution {", in: body)
        let resolve = try requiredRange(of: "await vm.resolveManualPlaybackSource(torrent: torrent, intent: action.intent,", in: body)
        let handoff = try requiredRange(
            of: "await openPlayer(for: stream, vm: vm, selectedRelease: torrent, choice: choice,",
            in: body
        )
        #expect(capture.lowerBound < task.lowerBound)
        try #require(task.upperBound < resolve.lowerBound && resolve.upperBound < handoff.lowerBound)
        #expect(body[task.upperBound..<resolve.lowerBound].contains("guard ownsSelection() else { return }"))
        #expect(body[task.upperBound..<resolve.lowerBound].contains("vm.primaryPlaybackIdentity == identity"))
        #expect(body[resolve.upperBound..<handoff.lowerBound].contains("guard ownsSelection() else { return }"))
        #expect(body[resolve.upperBound..<handoff.lowerBound].contains("vm.torrentSearch.readyFilePreference()"))
        #expect(body[task.upperBound..<resolve.lowerBound].contains("sourcePanel?.owns(sourcePanelPresentation, selection: vm.primaryPlaybackIdentity)"))
        #expect(body[handoff.upperBound...].contains("onRejected: reportUnsupportedReadyFile, canOpen: ownsSelection"))
        #expect(body.contains("playerOpeningError = PlayerEpisodeContinuationError.readyLinkTimedOut.errorDescription"))
    }

    @Test
    func quickStartPromptRoutesSkipSetupToLibraryAndOnlyShowsOnDiscover() throws {
        let source = try contents(of: "VPStudio/Views/Windows/ContentView.swift")
        #expect(source.contains("Label(QuickStartPromptPolicy.skipSetupTitle, systemImage: \"books.vertical.fill\")"))
        #expect(source.contains("QuickStartPromptPolicy.skipSetupDestination"))
        #expect(source.contains("selectRootTab(QuickStartPromptPolicy.skipSetupDestination, state: state)"))
        #expect(source.contains("appState.isShowingSetup = true"))
        #expect(source.contains("if isShowingQuickStartPrompt, tab == .discover"))
    }

    /// A page pushed on one tab must not follow a change of tab made directly (a
    /// shelf's See All, Quick Jump), which never passes through the tab bar's own
    /// handler. Mounted, on the real main window view: this used to be a check of
    /// ContentView's source text.
    /// Time limit: it took 7.6 s in run 88; the limit is generous because the Mac is often at a load of 300.
    @MainActor @Test(.timeLimit(.minutes(3)))
    func aPagePushedOnOneTabDoesNotFollowADirectChangeOfTab() async throws {
        let state = IsolatedAppState.make()
        state.selectedTab = .settings
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            ContentView(disablesAutomaticTasks: true).environment(state), width: 1_280, height: 800)
        defer { host.close() }
        /// The longest navigation stack in the window: 1 is a tab's root, 2 a pushed page.
        func deepestStack() -> Int {
            var deepest = 0
            func walk(_ controller: UIViewController) {
                if let navigation = controller as? UINavigationController {
                    deepest = max(deepest, navigation.viewControllers.count)
                }
                controller.children.forEach(walk)
            }
            if let root = host.rootView.window?.rootViewController { walk(root) }
            return deepest
        }
        func showsSettingsRoot() -> Bool { host.accessibleText().contains { $0.hasPrefix("Appearance") } }

        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { showsSettingsRoot() },
                     "Settings never showed: \(host.accessibleText())")
        try #require(deepestStack() == 1, "Settings did not start at its root: \(deepestStack())")
        try #require(host.activate("Appearance"))
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { deepestStack() == 2 },
                     "the Appearance page was not pushed")

        state.selectedTab = .library
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { deepestStack() == 1 },
                     "a Settings page followed the viewer to Library")
        try await Task.sleep(for: .milliseconds(400))
        #expect(deepestStack() == 1)
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { !showsSettingsRoot() }, "Settings is still on screen: \(host.accessibleText())")

        state.selectedTab = .settings
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { showsSettingsRoot() })
        #expect(deepestStack() == 1, "Settings came back on its pushed page")
    }

    @Test
    func notificationsReadTheRetainedRootBadgesAndResetRetiresBothReads() throws {
        let source = try contents(of: "VPStudio/Views/Windows/ContentView.swift")
        let app = try contents(of: "VPStudio/App/AppState.swift")
        let downloads = try functionBody(containing: ".onReceive(NotificationCenter.default.publisher(for: .downloadsDidChange))", in: source)
        let settings = try functionBody(containing: ".onReceive(settingsBadgeNotifications)", in: source)
        #expect(downloads.contains("refreshDownloadBadgeCount()"))
        #expect(settings.contains("refreshSettingsBadgeCount()"))
        for badge in ["Download", "Settings"] {
            let refresh = try functionBody(containing: "private func refresh\(badge)BadgeCount()", in: source)
            #expect(refresh.contains("guard !disablesAutomaticTasks, !appState.isResettingAllData else { return }"))
            #expect(refresh.contains("root\(badge)Badge.request"))
            #expect(source.contains("appState.root\(badge)Badge.value"))
            #expect(app.contains("let root\(badge)Badge = RootNavigationBadgeCount()"))
            let reset = try functionBody(containing: "func resetAllData()", in: app)
            #expect(reset.contains("root\(badge)Badge.reset()"))
        }
        #expect(source.contains("if !resetting { refreshRootBadgeCounts() }"))
    }

    @Test
    func detailViewSupportsResumePlaybackInitialIntent() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Detail/DetailView.swift")
        #expect(source.contains("enum DetailInitialAction"))
        #expect(source.contains("let initialAction: DetailInitialAction"))
        #expect(source.contains("func runInitialActionIfNeeded(_ vm: DetailViewModel) async"))
        #expect(source.contains("enum ResumePlaybackOutcome"))
        #expect(source.contains("case deferUntilMediaLoads"))
        #expect(source.contains("DetailInitialActionPolicy.resumePlaybackOutcome"))
        #expect(source.contains("case .searchAndPlay"))
        #expect(source.contains("await vm.searchTorrents()"))
        #expect(source.contains("await openPlayer(for: stream, vm: vm)"))
    }

    @Test
    func contentViewConfiguresDiscoverViewModelWithTheSharedDatabase() throws {
        let source = try contents(of: "VPStudio/Views/Windows/ContentView.swift")
        #expect(source.contains("discoverViewModel.configure(database: appState.database)"))
    }

    @Test
    func playerViewHandlesDedicatedPlayerDismissalFromThePlayerLifecycle() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        #expect(source.contains("dismissWindow(id: \"player\")"))
        #expect(source.contains("PlayerLifecyclePolicy.closesDedicatedPlayerWindowOnBack"))
        #expect(source.contains("PlayerLifecyclePolicy.dismissesCurrentPresentationOnBack"))
    }

    @Test
    func downloadsViewCoalescesNotificationReloadsAndCancelsOnDisappear() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Downloads/DownloadsView.swift")
        #expect(source.contains("@State private var downloadRefresh = DownloadRefreshCoordinator()"))
        #expect(source.contains(".onDisappear"))
        #expect(source.contains("downloadRefresh.cancel()"))
        #expect(source.contains("downloadRefresh.request {"))
        #expect(source.contains(".onReceive(NotificationCenter.default.publisher(for: .downloadsDidChange))"))
        #expect(source.contains(".refreshable { await reloadDownloads(vm).value }"))
        #expect(source.contains("await vm.load()"))
        #expect(source.contains("await performQADownloadActionIfNeeded(vm)"))
    }

    @Test
    func downloadPlaybackOwnsEveryAdmissionAndCanBeCancelledOutsideLazyRows() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Downloads/DownloadsView.swift")
        let pending = try #require(source.range(of: "if let attempt = playbackPreparation.active"))
        let workspace = try #require(source.range(of: "private func downloadWorkspace("))
        #expect(pending.lowerBound < workspace.lowerBound)
        #expect(source.contains("playbackPreparation.cancel(id: attempt.id)"))
        #expect(source.contains("downloadRefresh.cancel()\n            playbackPreparation.cancel()"))
        #expect(source.contains("playbackPreparation.cancel()\n        workspace.selectedTab = tab"))
        #expect(source.contains("playbackPreparation.cancel()\n            watchSnapshot = .init()"))
        #expect(source.contains("playbackPreparation.cancelIfStale(dataGeneration: generation)"))

        let check = try #require(source.range(of: "private func playDownload("))
        let commit = try #require(source.range(of: "private func openPreparedDownload("))
        let body = String(source[check.upperBound..<commit.lowerBound])
        #expect(body.contains("playbackPreparation.owns(attempt, dataGeneration: appState.dataMutationGeneration)"))
        #expect(body.contains("action: action, ownsSelection: ownsLaunch"))
        #expect(body.contains("DownloadWatchCatalog.isSameCopy(task, item.task)"))
        #expect(body.contains("let checked = try await appState.prepareDownloadWatchNext(item, ownsSelection: ownsLaunch, historyCommitFence: fence)\n            guard ownsLaunch()"))
        #expect(source.contains("watchHistoryRevision &+= 1\n            watchPlaybackFence?.recordHistoryChange()"))
        #expect(body.components(separatedBy: "try requireCurrentWatchPosition()").count == 3)
        #expect(body.contains("try openPreparedDownload(native3D.map { try $0.apply(to: request) } ?? request)"))
        #expect(body.contains("try openPreparedDownload(native3D.map { try $0.apply(to: checked) } ?? checked)"))
        #expect(!body.contains("appState.playerSessionForDownloadedNext(item)"))
        #expect(!body.contains("openWindow("))
        #expect(source[commit.upperBound...].contains("!appState.isPlayerSessionClosing(nil)"))

        let continuation = try contents(of: "VPStudio/App/AppState+EpisodeContinuation.swift")
        let nextStart = try requiredRange(of: "func playerSessionForDownloadedNext(", in: continuation)
        let prepareStart = try requiredRange(of: "func prepareDownloadWatchNext(", in: continuation)
        let next = String(continuation[nextStart.lowerBound..<prepareStart.lowerBound])
        let admission = try requiredRange(of: "guard await admit(request.stream)", in: next)
        #expect(next[..<admission.lowerBound].contains("current.copy == item.task"))
        #expect(next[admission.upperBound...].contains("database.fetchDownloadedPlayNextSelection"))
        #expect(next[admission.upperBound...].contains("final.copy == current.copy"))
        let preparation = try functionBody(containing: "func prepareDownloadWatchNext(", in: continuation)
        #expect(preparation.contains("confirmEmbeddedPlayback(stream, ownsLaunch: ownsAttempt)"))
        #expect(preparation.contains("try validateOwnership()\n        guard admission != .superseded"))
        #expect(preparation.contains("throw DownloadWatchPlaybackError.route(admission)"))
    }

    @Test
    func imdbImportPreviewStagingDoesNotAutoImport() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Settings/Destinations/IMDbImportSettingsView.swift")
        #expect(source.contains(".fileImporter("))
        #expect(source.contains("selectedFileURL = url"))
        #expect(source.contains("previewDetected = true"))
        #expect(source.contains("isShowingPreview = false"))
    }

    @Test
    func seriesDetailEpisodeCardsUseSemanticButtonsAndAccessibility() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Detail/SeriesDetailLayout.swift")
        let card = try functionBody(containing: "private func episodeCard(", in: source)
        let select = try functionBody(containing: "return Button", in: card)
        let visible = try requiredRange(of: "guard episodeGuide.displayedEpisode(matching: episode) != nil", in: select)
        let selection = try requiredRange(of: "viewModel.selectEpisodeFromVisibleGuide(episode)", in: select)
        #expect(visible.lowerBound < selection.lowerBound)
        #expect(card.contains(".contextMenu {"))
        #expect(card.contains(".accessibilityLabel(SeriesDetailPresentationPolicy.episodeAccessibilityLabel("))
        #expect(card.contains(".accessibilityAddTraits(isSelected ? .isSelected : [])"))
        #expect(card.contains("state: playback.state"))
        #expect(source.contains("episodeCard(episode: episode, asListRow: true)"))
        #expect(source.contains("episodeCard(episode: episode, railArtwork: artwork)"))
        #expect(card.contains("Press and hold for watched options."))
    }

    @Test
    func detailHeroArtworkPolicyDistinguishesDecodedBackdropsAndPortraits() {
        #expect(DetailHeroArtworkPresentationPolicy.posterCardWidth == 96)
        #expect(DetailHeroArtworkPresentationPolicy.posterCardHeight == 144)
        #expect(
            DetailHeroArtworkPresentationPolicy.posterCardWidth
                / DetailHeroArtworkPresentationPolicy.posterCardHeight
                == DetailHeroArtworkPresentationPolicy.posterCardAspectRatio
        )
        #expect(DetailHeroArtworkPresentationPolicy.posterCardCornerRadius == VPAppearanceStore.shared.preferences.corners.radius(14))

        typealias Policy = DetailHeroArtworkPresentationPolicy
        #expect(Policy.heroArtworkKind(hasDecodedBackdrop: true, hasDecodedPoster: true) == .backdrop)
        #expect(Policy.heroArtworkKind(hasDecodedBackdrop: true, hasDecodedPoster: false) == .backdrop)
        #expect(Policy.heroArtworkKind(hasDecodedBackdrop: false, hasDecodedPoster: true) == .posterOnly)
        #expect(Policy.heroArtworkKind(hasDecodedBackdrop: false, hasDecodedPoster: false) == .none)
    }

    @Test
    func seriesDetailHeroOnlyCropsBackdropAndKeepsPortraitSeparate() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Detail/SeriesDetailLayout.swift")
        let header = try functionBody(containing: "private var detailHeader: some View", in: source)
        let backdrop = try functionBody(containing: "private func detailHeroBanner", in: source)
        let poster = try functionBody(containing: "private func detailHeroPosterCard", in: source)
        let heading = try functionBody(containing: "private func detailHeading", in: source)
        #expect(source.contains("DetailHeroHeader(artwork: .init(detail: viewModel.mediaItem, preview: artworkPreview),"))
        #expect(header.contains(".onGeometryChange(for: Bool.self)"))
        #expect(!header.contains("GeometryReader"))
        #expect(header.contains("DetailHeroArtworkImage(role: artwork.backdrop, prefersLandscape: true)"))
        #expect(header.contains("DetailHeroArtworkImage(role: artwork.poster,"))
        #expect(header.contains("detailHeader(backdrop: backdrop, poster: poster?.image)"))
        #expect(source.contains("DetailDecodedArtwork(preferred, pixels: preferredPixels)"))
        #expect(source.contains("content(art ?? fallback)"))
        #expect(source.contains("let backdrop = candidate?.isPortraitOrSquare == true ? nil : candidate?.image"))
        #expect(backdrop.contains("backdrop.resizable().aspectRatio(contentMode: .fill)"))
        #expect(poster.contains(".aspectRatio(contentMode: .fit)"))
        #expect(poster.contains("DetailHeroArtworkPresentationPolicy.posterCardWidth"))
        #expect(heading.contains(".accessibilityAddTraits(.isHeader)"))
        #expect(!heading.contains(".lineLimit"))
        #expect(!heading.contains(".minimumScaleFactor"))
    }

    @Test
    func environmentPreviewCardCancelsThumbnailDecodingWork() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Discover/EnvironmentPreviewRow.swift")
        #expect(source.contains("@State private var thumbnailLoadTask: Task<Void, Never>?"))
        #expect(source.contains("thumbnailLoadTask?.cancel()"))
        #expect(source.contains("withTaskCancellationHandler"))
        #expect(source.contains("decodeTask.cancel()"))
        #expect(source.contains(".onDisappear"))
    }

    private func functionBody(containing signatureToken: String, in source: String) throws -> String {
        guard let signatureRange = source.range(of: signatureToken) else {
            throw NSError(
                domain: "ViewModelTaskLifecycleTests",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Missing signature token: \(signatureToken)"]
            )
        }

        guard let openingBrace = source.range(
            of: "{",
            range: signatureRange.upperBound..<source.endIndex
        )?.lowerBound else {
            throw NSError(
                domain: "ViewModelTaskLifecycleTests",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Missing opening brace for signature token: \(signatureToken)"]
            )
        }

        var depth = 0
        var cursor = openingBrace
        while cursor < source.endIndex {
            let character = source[cursor]
            if character == "{" {
                depth += 1
            } else if character == "}" {
                depth -= 1
                if depth == 0 {
                    let bodyStart = source.index(after: openingBrace)
                    return String(source[bodyStart..<cursor])
                }
            }
            cursor = source.index(after: cursor)
        }

        throw NSError(
            domain: "ViewModelTaskLifecycleTests",
            code: 3,
            userInfo: [NSLocalizedDescriptionKey: "Missing closing brace for signature token: \(signatureToken)"]
        )
    }

    private func requiredRange(of token: String, in source: String) throws -> Range<String.Index> {
        guard let range = source.range(of: token) else {
            throw NSError(
                domain: "ViewModelTaskLifecycleTests",
                code: 4,
                userInfo: [NSLocalizedDescriptionKey: "Missing token: \(token)"]
            )
        }
        return range
    }

    private func firstCapture(in source: String, pattern: String) throws -> String {
        let regex = try NSRegularExpression(pattern: pattern)
        let nsSource = source as NSString
        let fullRange = NSRange(location: 0, length: nsSource.length)

        guard let match = regex.firstMatch(in: source, range: fullRange), match.numberOfRanges > 1 else {
            throw NSError(
                domain: "ViewModelTaskLifecycleTests",
                code: 5,
                userInfo: [NSLocalizedDescriptionKey: "Missing regex capture for pattern: \(pattern)"]
            )
        }

        let captureRange = match.range(at: 1)
        guard captureRange.location != NSNotFound else {
            throw NSError(
                domain: "ViewModelTaskLifecycleTests",
                code: 6,
                userInfo: [NSLocalizedDescriptionKey: "Missing capture group 1 for pattern: \(pattern)"]
            )
        }
        return nsSource.substring(with: captureRange)
    }

    private func containsIgnoringWhitespace(_ source: String, _ snippet: String) -> Bool {
        normalizedWhitespace(source).contains(normalizedWhitespace(snippet))
    }

    private func normalizedWhitespace(_ source: String) -> String {
        source
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func contents(of relativePath: String) throws -> String {
        let absolutePath = repoRootURL().appendingPathComponent(relativePath).path
        return try String(contentsOfFile: absolutePath, encoding: .utf8)
    }

    private func repoRootURL() -> URL {
        var url = TestSourceTree.url(#filePath).deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: url.appendingPathComponent("Package.swift").path) {
            let parent = url.deletingLastPathComponent()
            if parent.path == url.path { break }
            url = parent
        }
        return url
    }
}
