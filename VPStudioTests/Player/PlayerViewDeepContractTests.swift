import Foundation
import Testing
@testable import VPStudio

@Suite("Player View Deep Contracts - Policies")
struct PlayerViewDeepPolicyTests {
    @Test
    func playbackStateTitlesAreStable() {
        #expect(PlayerViewPolicy.playbackStateTitle(for: .preparing) == "Preparing Playback")
        #expect(PlayerViewPolicy.playbackStateTitle(for: .buffering) == "Buffering")
        #expect(PlayerViewPolicy.playbackStateTitle(for: .playing) == "Playing")
        #expect(PlayerViewPolicy.playbackStateTitle(for: .failed) == "Playback Failed")
    }

    @Test
    func lifecyclePolicyMatchesPlatformExpectations() {
        #if os(macOS) || os(visionOS)
        #expect(PlayerLifecyclePolicy.closesDedicatedPlayerWindowOnBack)
        #else
        #expect(!PlayerLifecyclePolicy.closesDedicatedPlayerWindowOnBack)
        #endif
        #expect(PlayerLifecyclePolicy.dismissesCurrentPresentationOnBack)
    }

    @Test
    func transportControlsEnvironmentPlacementDefaultsToLeftNav() {
        #expect(!PlayerTransportControlsPolicy.showsRightTransportEnvironmentControl(placement: .leftNavigation))
        #expect(PlayerTransportControlsPolicy.showsRightTransportEnvironmentControl(placement: .rightTransportControls))
    }

    @Test
    func clampedSeekTargetNeverEscapesDuration() {
        #expect(PlayerViewPolicy.clampedSeekTarget(time: -10, duration: 100) == 0)
        #expect(PlayerViewPolicy.clampedSeekTarget(time: 999, duration: 100) == 100)
        #expect(PlayerViewPolicy.clampedSeekTarget(time: 50, duration: 100) == 50)

        #expect(PlayerViewPolicy.clampedSeekTarget(percent: -1, duration: 100) == 0)
        #expect(PlayerViewPolicy.clampedSeekTarget(percent: 2, duration: 100) == 100)
        #expect(PlayerViewPolicy.clampedSeekTarget(percent: 0.25, duration: 80) == 20)

        #expect(PlayerViewPolicy.clampedSeekTarget(currentTime: 50, offset: -999, duration: 100) == 0)
        #expect(PlayerViewPolicy.clampedSeekTarget(currentTime: 50, offset: 999, duration: 100) == 100)
    }

    @Test
    func scrobbleProgressPercentClampsAndRejectsInvalidInputs() {
        #expect(PlayerViewPolicy.scrobbleProgressPercent(currentTime: 0, duration: 0) == 0)
        #expect(PlayerViewPolicy.scrobbleProgressPercent(currentTime: .nan, duration: 100) == 0)
        #expect(PlayerViewPolicy.scrobbleProgressPercent(currentTime: 25, duration: 100) == 25)
        #expect(PlayerViewPolicy.scrobbleProgressPercent(currentTime: -5, duration: 100) == 0)
        #expect(PlayerViewPolicy.scrobbleProgressPercent(currentTime: 200, duration: 100) == 100)
    }

    @Test
    func scrobbleSyncIDPrefersExplicitOMDbIdentityAndAllowsTMDbFallback() {
        #expect(PlayerViewPolicy.scrobbleSyncID(
            mediaId: "movie-tmdb-438631",
            imdbId: "https://www.imdb.com/title/TT1160419/",
            tmdbId: nil
        ) == "tt1160419")
        #expect(PlayerViewPolicy.scrobbleSyncID(mediaId: "movie-imdb-tt2543164", imdbId: nil, tmdbId: nil) == "tt2543164")
        #expect(PlayerViewPolicy.scrobbleSyncID(mediaId: "movie-omdb-TT1160419", imdbId: nil, tmdbId: nil) == "tt1160419")
        #expect(PlayerViewPolicy.scrobbleSyncID(mediaId: "series-omdb-TT0944947", imdbId: nil, tmdbId: nil) == "tt0944947")
        #expect(PlayerViewPolicy.scrobbleSyncID(mediaId: "movie-tmdb-438631", imdbId: nil, tmdbId: nil) == "movie-tmdb-438631")
        #expect(PlayerViewPolicy.scrobbleSyncID(mediaId: "series-tmdb-438631", imdbId: nil, tmdbId: nil) == "series-tmdb-438631")
        #expect(PlayerViewPolicy.scrobbleSyncID(mediaId: "movie-tmdb-0", imdbId: nil, tmdbId: nil) == nil)
        #expect(PlayerViewPolicy.scrobbleSyncID(mediaId: "legacy-local-id", imdbId: nil, tmdbId: 438_631) == "tmdb-438631")
    }

    @Test
    func bufferedPercentRejectsInvalidRanges() {
        #expect(PlayerViewPolicy.bufferedPercent(
            loadedRangeStart: 0,
            loadedRangeDuration: 1,
            itemDuration: 0
        ) == nil)

        #expect(PlayerViewPolicy.bufferedPercent(
            loadedRangeStart: .infinity,
            loadedRangeDuration: 1,
            itemDuration: 10
        ) == nil)

        #expect(PlayerViewPolicy.bufferedPercent(
            loadedRangeStart: 0,
            loadedRangeDuration: 5,
            itemDuration: 10
        ) == 0.5)
    }

    @Test
    func subtitleFontSizeIsClampedToAReadableRange() {
        #expect(PlayerViewPolicy.resolvedSubtitleFontSize(storedSize: nil) == 24)
        #expect(PlayerViewPolicy.resolvedSubtitleFontSize(storedSize: .nan) == 24)
        #expect(PlayerViewPolicy.resolvedSubtitleFontSize(storedSize: 1) == 12)
        #expect(PlayerViewPolicy.resolvedSubtitleFontSize(storedSize: 999) == 48)
        #expect(PlayerViewPolicy.resolvedSubtitleFontSize(storedSize: 22) == 22)
    }

    @Test
    func controlModalPresentedIsTrueIfAnyControlSheetIsUp() {
        #expect(PlayerViewPolicy.isControlModalPresented(
            isShowingSubtitlePicker: false,
            isShowingAudioPicker: false,
            isShowingEnvironmentPicker: false,
            isShowingCinemaSettings: false
        ) == false)

        #expect(PlayerViewPolicy.isControlModalPresented(
            isShowingSubtitlePicker: true,
            isShowingAudioPicker: false,
            isShowingEnvironmentPicker: false,
            isShowingCinemaSettings: false
        ))

        #expect(PlayerViewPolicy.isControlModalPresented(
            isShowingSubtitlePicker: false,
            isShowingAudioPicker: true,
            isShowingEnvironmentPicker: false,
            isShowingCinemaSettings: false
        ))
    }
}

@Suite("Player View Deep Contracts - Autoplay Policy")
struct PlayerViewDeepAutoplayPolicyTests {
    @Test
    func countdownStartsOnlyNearEndAndOnlyOnce() {
        #expect(!PlayerAutoplayNextPolicy.shouldStartCountdown(
            currentTime: 0,
            duration: 100,
            hasNextEpisode: true,
            hasStartedCountdown: false,
            wasCancelled: false,
            isResolving: false
        ))

        #expect(PlayerAutoplayNextPolicy.shouldStartCountdown(
            currentTime: 95,
            duration: 100,
            hasNextEpisode: true,
            hasStartedCountdown: false,
            wasCancelled: false,
            isResolving: false
        ))

        #expect(!PlayerAutoplayNextPolicy.shouldStartCountdown(
            currentTime: 95,
            duration: 100,
            hasNextEpisode: true,
            hasStartedCountdown: true,
            wasCancelled: false,
            isResolving: false
        ))

        #expect(!PlayerAutoplayNextPolicy.shouldStartCountdown(
            currentTime: 95,
            duration: 100,
            hasNextEpisode: true,
            hasStartedCountdown: false,
            wasCancelled: true,
            isResolving: false
        ))
    }

    @Test
    func countdownProgressIsClampedToBounds() {
        #expect(PlayerAutoplayNextPolicy.countdownProgress(remainingSeconds: -10) == 0)
        #expect(PlayerAutoplayNextPolicy.countdownProgress(remainingSeconds: PlayerAutoplayNextPolicy.countdownDurationSeconds) == 1)
        #expect(PlayerAutoplayNextPolicy.countdownProgress(remainingSeconds: 0) == 0)
    }

    @Test
    func promptStateTransitionsArePredictable() {
        var state = PlayerAutoplayNextPolicy.PromptState.idle(hasNextEpisode: true)
        #expect(PlayerAutoplayNextPolicy.shouldScheduleCountdown(state: state))

        state = PlayerAutoplayNextPolicy.stateAfterSchedulingCountdown(from: state)
        #expect(state.didRequestAutoplayNext)

        state = PlayerAutoplayNextPolicy.stateAfterPresentingCountdown(from: state)
        #expect(state.isShowingAutoPlayNextPrompt)
        #expect(state.countdownRemaining == PlayerAutoplayNextPolicy.countdownDurationSeconds)

        state = PlayerAutoplayNextPolicy.stateAfterStartingResolution(from: state)
        #expect(state.isResolvingAutoPlayNextEpisode)
        #expect(state.isShowingAutoPlayNextPrompt)

        state = PlayerAutoplayNextPolicy.stateAfterFinishingResolution(from: state, outcome: .succeeded)
        #expect(!state.hasNextEpisode)
        #expect(!state.isShowingAutoPlayNextPrompt)
        #expect(!state.isResolvingAutoPlayNextEpisode)
        #expect(state.countdownRemaining == PlayerAutoplayNextPolicy.countdownDurationSeconds)
    }
}

@Suite("Player View Deep Contracts - Menus and Sheets (Source)")
struct PlayerViewDeepMenuAndSheetContractTests {
    @Test
    func optionsRoutesToFocusedPagesWithoutBuryingThePlayerBehindCaptionControls() throws {
        let source = try playerViewSource()
        let menuBody = try section(
            from: "private var playbackOptionsMenu: some View {",
            to: "private var playbackPictureOptions: some View {", in: source
        )
        let picture = try section(
            from: "private var playbackPictureOptions: some View {",
            to: "private var playbackControlOptions: some View {", in: source
        )
        let streams = try section(
            from: "private var playbackSourceOptions: some View {",
            to: "private var currentPlaybackInformation: PlayerMediaInformation {", in: source
        )
        let info = try section(
            from: "private var playbackInformationOptions: some View {",
            to: "private func playbackOptionsPage<PageContent: View>(", in: source
        )
        let page = try section(
            from: "private func playbackOptionsPage<PageContent: View>(",
            to: "private var aspectRatioMenuItems: some View {", in: source
        )
        let aspectBody = try section(
            from: "private var aspectRatioMenuItems: some View {",
            to: "private var titleMetadataBlock: some View {", in: source
        )
        for destination in ["playbackPictureOptions", "playbackControlOptions", "playbackSourceOptions",
                            "playbackChapterOptions", "playbackInformationOptions"] {
            #expect(menuBody.contains(destination))
        }
        #expect(menuBody.contains("NavigationLink {"))
        #expect(menuBody.contains("playbackOptionsPage(\"Text Caption Style\")"))
        #expect(menuBody.contains("captionAppearanceShortcut"))
        #expect(menuBody.contains("if canAdjustSubtitleSync {"))
        #expect(menuBody.contains("playbackOptionsPage(\"Subtitle Timing\") { subtitleSyncSection }"))
        #expect(!menuBody.contains("ForEach(streamQueue"))
        #expect(!menuBody.contains("ForEach(engine.chapters"))
        #expect(!menuBody.contains("dismissPlaybackOptionsPopover()"))
        #expect(PlayerToolsMenuPlan(available: []).tools.contains(.customize))
        let toolSelection = try functionBody(named: "selectQuickPlayerTool", in: source)
        #expect(toolSelection.contains("case .customize: presentPlayerCustomization()"))
        #expect(menuBody.contains("presentKeyboardHelpAfterMenuDismissal()"))
        let index = try #require(menuBody.range(of: "private var playbackToolsSettingsIndex: some View"))
        let root = menuBody[..<index.lowerBound]
        // Tools is sized by the room above the dock (PlayerDockMenuCanvas) since candidate 69.
        #expect(root.contains("PlayerDockMenuCanvas(container: measuredChromeContainerSize"))
        #expect(root.contains("presentationMinHeight: toolsCanvas.minHeight"))
        #expect(root.contains("presentationMaxHeight: toolsCanvas.maxHeight"))
        #expect(root.contains("AnyView(playbackToolsSettingsIndex)"))
        #expect(!root.contains("canAdjustSubtitleSync"))
        #expect(!root.contains("captionAppearanceControls"))
        #expect(!root.contains("subtitleSyncSection"))
        #expect(menuBody[index.lowerBound...].contains("Section(\"Picture & Captions\")"))
        // That the page is a scrolling list is checked on a mounted one (PlayerDockFaceTests).
        #expect(page.contains(".navigationTitle(title)"))
        #expect(page.contains(".navigationBarTitleDisplayMode(.inline)"))
        #expect(page.contains("ToolbarItem(placement: .primaryAction)"))
        #expect(!page.contains("ToolbarItem(placement: .cancellationAction)"))
        #expect(page.contains("dismissPlaybackOptionsPopover()"))
        #expect(page.contains("PlayerCinematicChromePolicy.closeMenuTitle"))
        #expect(info.contains("PlayerMediaInformationView(information: currentPlaybackInformation)"))
        let snapshot = try section(from: "private var currentPlaybackInformation: PlayerMediaInformation {",
            to: "private var playbackInformationOptions: some View {", in: source)
        #expect(snapshot.contains("title: resolvedMediaTitle, episodeID: activeEpisodeId"))
        #expect(snapshot.contains("details: sessionRequest?.mediaDetails, episode: activeEpisodeDetails"))
        #expect(snapshot.contains("player: activeEngine?.displayName, warnings: capabilityWarnings, notice: notice"))
        #expect(menuBody.contains("mediaDetails?.navigationTitle"))
        #expect(streams.contains("Section(\"Stream\")"))
        #expect(streams.contains("streamQueue.filter { playbackScope.admits($0) }"))
        #expect(streams.contains("ForEach(scopedPlaybackSources, id: \\.id) { stream in"))
        #expect(streams.contains("playerSourceChoiceList(fromViewing: fromViewing,"))
        let choiceList = try functionBody(named: "playerSourceChoiceList", in: source)
        #expect(choiceList.contains("scope: playbackScope"))
        #expect(choiceList.contains("await confirmWindowedSource(request, ownsRequest: ownsRequest,"))
        #expect(choiceList.contains("onlyExpandedCandidates: onlyExpandedCandidates, failureOwner: failureOwner)"))
        #expect(choiceList.contains("acceptWindowedSource(stream, request: request, confirmedMode: mode, checkedDuration: duration,"))
        let accept = try functionBody(named: "acceptWindowedSource", in: source)
        let ownership = try requiredRange(of: "guard ownsWindowedSource(request.context, failureOwner: failureOwner)", in: accept)
        let commit = try requiredRange(of: "switchToStream(live, confirmedPlaybackMode: confirmedMode, checkedDuration: checkedDuration,", in: accept)
        #expect(ownership.lowerBound < commit.lowerBound)
        let keepRange = try requiredRange(of: "keepControlsVisibleForMenuAction()", in: streams)
        let switchRange = try requiredRange(of: "switchToStream(stream)", in: streams)
        #expect(keepRange.lowerBound < switchRange.lowerBound)
        #expect(picture.contains("Section(\"Window Shape\")"))
        #expect(picture.contains("if nativeApplePlayer.isPresented || nativeApplePlayer.isTransitioning || usesAppleEnvironmentChromeLayout"))
        #expect(picture.contains("aspectRatioMenuItems"))
        #expect(picture.contains("Drag a window corner to resize."))
        #expect(!picture.contains("Resize Movie Window"))
        #expect(!picture.contains("expandAppleEnvironmentFromControls()"))
        #expect(!picture.contains("openAppleEnvironmentAfterMenuDismissal()"))
        #expect(picture.contains("showEnvironmentPickerAfterMenuDismissal()"))
        #expect(picture.contains("aspectRatioMenuItems"))
        #expect(aspectBody.contains("Label(\"Free Resize\", systemImage: PlayerControlPreferences.DockShortcut.window.symbol)"))
        #expect(!aspectBody.contains("arrow.up.left.and.arrow.down.right"))
        #expect(aspectBody.contains("ForEach(AspectRatioSelection.allCases.filter { $0 != .freeform }, id: \\.id) { selection in"))
    }

    @Test
    func playbackVolumeHasAVisibleLabelAndLivePercentageBeyondTheSliderAccessibilityLabel() throws {
        let source = try playerViewSource()
        let controls = try section(from: "private var playbackControlOptions: some View {",
                                   to: "private var playbackToolsSpeedPicker: some View {", in: source)
        let deck = try contents(of: "VPStudio/Views/Windows/Player/PlayerTransportDeck.swift")
        let volume = try section(from: "struct PlayerToolsVolumeControl: View {",
                                 to: "struct PlayerTimelineReadout {", in: deck)
        #expect(controls.contains("PlayerToolsVolumeControl(volume: playbackVolumeBinding, onToggleMute: togglePlayerMute)"))
        #expect(source.contains("Binding(get: { engine.volume }, set: setPlayerVolume)"))
        #expect(volume.contains("Label(\"Volume\", systemImage: \"speaker.wave.2\")"))
        #expect(volume.contains("Text(Double(volume), format: .percent.precision(.fractionLength(0)))"))
        #expect(volume.contains("Slider(value: $volume, in: 0...1)"))
        #expect(volume.contains(".labelsHidden()"))
        #expect(volume.contains(".accessibilityValue(Text(Double(volume), format: .percent.precision(.fractionLength(0))))"))
    }

    @Test
    func captionEditsKeepTheEditorMountedWithoutExposingChromeBehindSheets() throws {
        let source = try playerViewSource()
        let size = try section(from: "private func applySubtitleFontSize(",
                               to: "private var captionAppearanceControls:", in: source)
        let appearance = try section(from: "private func applySubtitleTextAppearance(",
                                     to: "private func retrySubtitleTextAppearance()", in: source)
        for handler in [size, appearance] {
            #expect(handler.contains("keepControlsVisibleForOngoingEdit()"))
            #expect(!handler.contains("keepControlsVisibleForMenuAction()"))
            #expect(handler.contains("guard !guestModeEnabled, !appState.isResettingAllData else { return }"))
        }
        let edit = try section(from: "private func keepControlsVisibleForOngoingEdit()",
                               to: "private func keepControlsVisibleForMenuAction()", in: source)
        #expect(edit.contains("controlsHideTask?.cancel()"))
        #expect(edit.contains("guard !isControlSheetPresentationActive else { return }"))
        #expect(edit.contains("prepareForControlModalPresentation()"))
        #expect(edit.contains("scheduleControlsHide()"))
        #expect(!edit.contains("isShowingPlaybackOptionsPopover = false"))
        #expect(!edit.contains("isShowingPlaybackSpeedPopover = false"))
    }

    @Test
    func playbackOptionsKeepsViewingActionsAvailableWhenShortcutsAreHidden() throws {
        let source = try playerViewSource()
        let body = try section(
            from: "Section(\"Surroundings\") {",
            to: "#endif",
            in: source
        )

        #expect(body.contains("showEnvironmentPickerAfterMenuDismissal()"))
        #expect(body.contains("showCinemaSettingsAfterMenuDismissal()"))
        #expect(body.contains("toggleDimSurroundings()"))
        #expect(body.contains(".disabled(!canChangeDimSurroundings)"))
        #expect(source.contains("setDimSurroundings(!surroundingsAreDimmed)"))
        #expect(source.contains("set: setDimSurroundings"))
        #expect(!source.contains("setBool(key: SettingsKeys.playerDimPassthrough"))
        #expect(!body.contains("controlPreferences.showsEnvironmentShortcut"))
        #expect(!body.contains("controlPreferences.showsDimShortcut"))
        #expect(!body.contains("Button(role: .destructive)"))
    }

    @Test
    func transportChapterControlsLeaveNoHiddenLayoutSlots() throws {
        let source = try playerViewSource()
        let rowBody = try section(
            from: "private var transportControlsRow: some View {",
            to: "private var transportControlSpacing: CGFloat {",
            in: source
        )
        #expect(!rowBody.contains("if hasChapters"))
        #expect(!rowBody.contains("previousChapterSymbolName"))
        #expect(!rowBody.contains("nextChapterSymbolName"))
        #expect(rowBody.contains("controlPreferences.backSymbol"))
        #expect(rowBody.contains("controlPreferences.forwardSymbol"))
        let options = try section(from: "private var playbackOptionsMenu: some View {",
                                  to: "private var playbackToolsSettingsIndex: some View {", in: source)
        #expect(options.contains("if let context = chapterJumpContext(expanded: false)"))
        #expect(options.contains("playbackChapterOptions(context)"))
        let context = try functionBody(named: "chapterJumpContext", in: source)
        #expect(context.contains("!engine.chapters.isEmpty else { return nil }"))
        let picker = try functionBody(named: "playbackChapterOptions", in: source)
        #expect(picker.contains("PlayerChapterBrowserRows(engine: engine, scope: context.scope,"))
        #expect(picker.contains("isCurrent: chapterJumpContext(expanded: false) == context) { _ = jumpToChapter($0, context: context) }"))
        let deck = try contents(of: "VPStudio/Views/Windows/Player/PlayerTransportDeck.swift")
        let rows = try section(from: "struct PlayerChapterBrowserRows: View {",
                               to: "struct PlayerChapterOptionLabel: View {", in: deck)
        #expect(rows.contains("engine.chapters.filter { scope.canBrowse($0.startTime, duration: duration) }"))
        #expect(deck.contains("duration.isFinite && time < duration && contains(time)"))
        #expect(rows.contains("ForEach(visibleChapters)"))
        #expect(rows.contains("onSelect(chapter)"))
        let jump = try functionBody(named: "jumpToChapter", in: source)
        let validate = try requiredRange(of: "guard let time = context.target(for: chapter, current: chapterJumpContext(", in: jump)
        let seek = try requiredRange(of: "seek(to: time)", in: jump)
        #expect(validate.lowerBound < seek.lowerBound)
        #expect(!rowBody.contains("opacity(isVisible"))
        #expect(!rowBody.contains("isVisible: hasChapters"))
    }

    @Test
    func subtitleCatalogBackRetiresRequestsAndAnExplicitSearchOwnsTheLookup() throws {
        let source = try playerViewSource()
        let body = try subtitlePickerBody(in: source)
        let open = try functionBody(named: "openWindowSubtitleCatalog", in: source)
        let close = try functionBody(named: "closeWindowSubtitleCatalog", in: source)
        let page = try functionBody(named: "windowSubtitleCatalogPage", in: source)
        #expect(!open.contains("scheduleSubtitleCatalogRefresh"))
        #expect(page.contains("SubtitleCatalogSearchHeader("))
        #expect(page.contains("scheduleSubtitleCatalogRefresh(for: stream, manualTitle: windowSubtitleCatalogTitleDraft, canPublish: ownsPage)"))
        #expect(page.contains("windowSubtitleCatalogTitleDraft = draft\n                resetSubtitleCatalogForNewSearch()"))
        #expect(page.contains("canPublish: ownsPage"))
        #expect(!page.contains(".task"))
        #expect(close.contains("cancelSubtitleCatalogRefresh()"))
        #expect(close.contains("cancelPendingSubtitleDownload()"))
        #expect(close.contains("windowSubtitleCatalogTitleDraft = nil"))
        #expect(body.contains("else { closeWindowSubtitleCatalog() }"))
    }

    @Test
    func audioPickerEmptyStateAndRefreshContractsExist() throws {
        let source = try playerViewSource()
        let body = try audioPickerBody(in: source)

        #expect(body.contains(".navigationTitle(\"Audio\")"))
        #expect(body.contains("PlayerAudioTrackMenu(query: $audioTrackQuery, options: options)"))
        let options = try section(from: "private var audioPickerOptions:", to: "private var audioPickerSheet:", in: source)
        #expect(options.contains(".native(track.id), track: track.audioPreference, isSelected: isSelected"))
        #expect(options.contains(".compatibility(track.id), track: track.audioPreference, isSelected: isSelected"))
        let filters = try contents(of: "VPStudio/Views/Windows/Player/PlayerSubtitleTrackFilter.swift")
        let menu = try #require(filters.range(of: "struct PlayerAudioTrackMenu: View"))
        let rows = filters[menu.upperBound...]
        #expect(rows.contains("Section(\"Audio Tracks\")"))
        #expect(rows.contains("ForEach(results.matchingIndices.map { options[$0] }, content: row)"))
        #expect(rows.contains("PlayerAudioTrackRow(track: option.track, isSelected: option.isSelected)"))
        #expect(body.contains("Label(availability.emptyMessage, systemImage: \"speaker.slash\")"))
        #expect(body.contains("Text(availability.emptyMessage)"))
        #expect(body.contains("if availability != .videoOnly {"))
        #expect(body.contains("Label(\"Refresh Track List\", systemImage: \"arrow.clockwise\")"))
        #expect(body.contains(".accessibilityLabel(\"Refresh audio tracks\")"))
        #expect(body.contains(".disabled(!canRefreshTrackList)"))
    }
}

@Suite("Player View Deep Contracts - Teardown and Throttling (Source)")
struct PlayerViewDeepTeardownAndThrottlingContractTests {
    @Test
    func onDisappearCancelsWorkAndPerformsCleanupInOrder() throws {
        let source = try playerViewSource()
        // The player's own onDisappear is the last one before this receiver; menus declared
        // earlier in the file have their own.
        let receiver = try requiredRange(of: ".onReceive(NotificationCenter.default.publisher(for: .environmentsDidChange))", in: source)
        let disappear = try #require(source.range(of: ".onDisappear {", options: .backwards,
                                                  range: source.startIndex..<receiver.lowerBound))
        let body = String(source[disappear.upperBound..<receiver.lowerBound])

        #expect(body.contains("stopProgressPersistence()"))
        #expect(body.contains("scrobbleStop(at: closingPosition)"))
        #expect(body.contains("persistCurrentWatchProgress(at: closingPosition)"))
        #expect(body.contains("resetSharedEngineState: !didCloseStalePlayerScene"))
        #expect(body.contains("controlsHideTask?.cancel()"))
        #expect(body.contains("FileManager.default.removeItem(at: subtitleFileURL)"))
        #expect(body.contains("downloadedSubtitleFileURL = nil"))

        let stopRange = try requiredRange(of: "stopProgressPersistence()", in: body)
        let sample = try requiredRange(of: "let closingPosition = stablePlaybackCheckpointTime", in: body)
        let scrobbleRange = try requiredRange(of: "scrobbleStop(at: closingPosition)", in: body)
        let cleanupRange = try requiredRange(
            of: "resetSharedEngineState: !didCloseStalePlayerScene",
            in: body
        )
        let controlsRange = try requiredRange(of: "controlsHideTask?.cancel()", in: body)
        #expect(stopRange.lowerBound < sample.lowerBound && sample.lowerBound < scrobbleRange.lowerBound)
        #expect(scrobbleRange.lowerBound < cleanupRange.lowerBound)
        #expect(cleanupRange.lowerBound < controlsRange.lowerBound)
    }

    @Test
    func closePlayerCancelsTasksBeforeDismissalAndWindowRestoration() throws {
        let source = try playerViewSource()
        let body = try functionBody(named: "closePlayer", in: source)

        #expect(body.contains("didInitiateClose = true"))
        #expect(body.contains("persistCurrentWatchProgress(at: closingPosition)"))
        #expect(body.contains("cleanupPlayback(clearSession: true)"))
        #expect(body.contains("dismissDedicatedPlayerWindow()"))
        #expect(!body.contains("scheduleMainWindowRestoreIfNeeded()"))

        let persistRange = try requiredRange(of: "persistCurrentWatchProgress(at: closingPosition)", in: body)
        let cleanupRange = try requiredRange(of: "cleanupPlayback(clearSession: true)", in: body)
        let bodyAfterCleanup = String(body[cleanupRange.upperBound..<body.endIndex])
        #expect(persistRange.lowerBound < cleanupRange.lowerBound)
        #expect(bodyAfterCleanup.contains("dismissDedicatedPlayerWindow()"))
    }

    @Test
    func closePausesBothTransportsAfterSamplingAndBeforeHandingOffTheScene() throws {
        let source = try playerViewSource()
        let body = try functionBody(named: "closePlayer", in: source)
        let modalDismissal = try requiredRange(of: "dismissPresentedControlModalForCloseRequest(", in: body)
        let sample = try requiredRange(of: "let closingPosition = stablePlaybackCheckpointTime", in: body)
        let closing = try requiredRange(of: "didInitiateClose = true", in: body)
        let avPause = try requiredRange(of: "avPlayer?.pause()", in: body)
        let ksLayer = try requiredRange(of: "if let layer = playbackSession", in: body)
        let ksPause = try requiredRange(of: "layer.pause()", in: body)
        let save = try requiredRange(of: "persistCurrentWatchProgress(at: closingPosition)", in: body)
        let dismiss = try requiredRange(of: "scheduleImmersiveDismiss(", in: body)
        #expect(modalDismissal.lowerBound < sample.lowerBound && sample.lowerBound < closing.lowerBound)
        #expect(closing.lowerBound < avPause.lowerBound && avPause.lowerBound < save.lowerBound)
        #expect(closing.lowerBound < ksLayer.lowerBound && ksLayer.lowerBound < ksPause.lowerBound)
        #expect(ksPause.lowerBound < save.lowerBound && save.lowerBound < dismiss.lowerBound)
    }

    @Test
    func closeRecordsTheOwnedPlaybackClockBeforeTheHookOrNativeResetCanClearIt() throws {
        let source = try playerViewSource()
        let body = try functionBody(named: "closePlayer", in: source)
        let sample = try requiredRange(of: "let closingPosition = stablePlaybackCheckpointTime", in: body)
        let start = try requiredRange(of: "didInitiateClose = true", in: body)
        let recovery = try requiredRange(of: "pendingPausedSeekRecovery = nil", in: body)
        #expect(sample.lowerBound < start.lowerBound && start.lowerBound < recovery.lowerBound)
        #expect(body.components(separatedBy: "stablePlaybackCheckpointTime").count == 2)
        let callback = try requiredRange(of: "onCloseRequested?()", in: body)
        let reset = try requiredRange(of: "resetTransientPlayerUIForClose(", in: body)
        for operation in ["scrobbleStop(at: closingPosition)", "saveClosingYAWFHistoryProgress(",
                          "persistCurrentWatchProgress(at: closingPosition)"] {
            let capture = try requiredRange(of: operation, in: body)
            #expect(start.lowerBound < capture.lowerBound)
            #expect(capture.lowerBound < callback.lowerBound)
            #expect(capture.lowerBound < reset.lowerBound)
        }
        #expect(body.contains("let sample = serverProgressSample(at: closingPosition)"))
        #expect(body.contains("saveClosingYAWFHistoryProgress(sessionID: sessionID, sample: sample)"))
        let serverSample = try functionBody(named: "serverProgressSample", in: source)
        #expect(serverSample.contains("guard playbackCheckpointIdentity != nil, let request = liveServerHistoryRequest"))
        #expect(serverSample.contains("currentEpisodeChapterBounds?.contains(position) != false"))
        #expect(serverSample.contains("return bookmark.serverSample(startingAt: start)"))
        let snapshot = try functionBody(named: "makeWatchProgressSnapshot", in: source)
        #expect(snapshot.contains("guard playbackCheckpointIdentity != nil else { return nil }"))
        #expect(snapshot.contains("return bookmark.localSnapshot("))
        let stop = try functionBody(named: "scrobbleStop", in: source)
        #expect(stop.contains("enqueueScrobbleOperation"))
        let scrobblePrivacy = try functionBody(named: "enqueueScrobbleOperation", in: source)
        #expect(scrobblePrivacy.contains("await readPlaybackTrackingAuthority() == authority"))
        let clock = try requiredRange(of: "private var stablePlaybackCheckpointTime:", in: source)
        let end = try requiredRange(of: "private var yawfProgressDescription:", in: source)
        let stable = source[clock.lowerBound..<end.lowerBound]
        #expect(stable.contains("nativeApplePlayer.loadedTextSwapTime"))
        #expect(stable.contains("!nativeApplePlayer.isTransitioning, pendingAppleTheaterHandoff == nil"))
        #expect(stable.contains("activePreparePlaybackID == nil, pendingPausedSeekRecovery == nil"))
        #expect(stable.contains("return ownedSourceContinuationPosition ?? engine.currentTime"))
    }

    @Test
    func dedicatedPlayerWindowDismissalTargetsValueBackedWindowBeforeFallback() throws {
        let source = try playerViewSource()
        let body = try functionBody(named: "dismissDedicatedPlayerWindow", in: source)

        #expect(body.contains("if let sessionRequest"))
        #expect(body.contains("dismissWindow(id: \"player\", value: sessionRequest)"))
        #expect(body.contains("dismissWindow(id: \"player\")"))

        let valueDismissalRange = try requiredRange(
            of: "dismissWindow(id: \"player\", value: sessionRequest)",
            in: body
        )
        let fallbackDismissalRange = try requiredRange(
            of: "dismissWindow(id: \"player\")",
            in: body
        )
        #expect(valueDismissalRange.lowerBound < fallbackDismissalRange.lowerBound)
    }

    @Test
    func cleanupPlaybackReleasesObserversAndResetsSessionState() throws {
        let source = try playerViewSource()
        let body = try functionBody(named: "cleanupPlayback", in: source)
        let observerHelperBody = try functionBody(named: "removeAVTimeObserverIfNeeded", in: source)

        #expect(body.contains("resetAutoPlayNextStateForStreamTransition()"))
        #expect(body.contains("removeAVTimeObserverIfNeeded()"))
        #expect(body.contains("cancelAVPlayerStatusObservationIfNeeded()"))
        #expect(observerHelperBody.contains("guard let token = timeObserverToken else { return }"))
        #expect(observerHelperBody.contains("avTimeObserverHooks.removeTimeObserver(player, token)"))
        #expect(observerHelperBody.contains("player.removeTimeObserver(token)"))
        #expect(observerHelperBody.contains("timeObserverToken = nil"))
        #expect(observerHelperBody.contains("timeObserverPlayer = nil"))
        let statusObservationHelperBody = try functionBody(named: "cancelAVPlayerStatusObservationIfNeeded", in: source)
        #expect(statusObservationHelperBody.contains("avPlayerStatusObservationTask?.cancel()"))
        #expect(statusObservationHelperBody.contains("avPlayerStatusObservationTask = nil"))
        #expect(body.contains("appState.releasePlayerResources(clearSession: clearSession, sessionID: sessionID)"))
        #expect(body.contains("engine.resetSessionState(loadedSubtitleOwner: clearSession ? nil : loadedSubtitleOwner)"))

        let resetAutoplayRange = try requiredRange(of: "resetAutoPlayNextStateForStreamTransition()", in: body)
        let removeObserverRange = try requiredRange(of: "removeAVTimeObserverIfNeeded()", in: body)
        let cancelStatusRange = try requiredRange(of: "cancelAVPlayerStatusObservationIfNeeded()", in: body)
        let releaseRange = try requiredRange(of: "appState.releasePlayerResources(clearSession: clearSession, sessionID: sessionID)", in: body)
        #expect(resetAutoplayRange.lowerBound < removeObserverRange.lowerBound)
        #expect(removeObserverRange.lowerBound < cancelStatusRange.lowerBound)
        #expect(cancelStatusRange.lowerBound < releaseRange.lowerBound)
    }

    @Test
    func avPlayerPeriodicObserverThrottlesObservableWritesToPreventStutter() throws {
        let source = try playerViewSource()
        let body = try functionBody(named: "startObservingAVPlayer", in: source)
        let observationBody = try functionBody(named: "refreshAVPlayerPlaybackObservation", in: source)

        #expect(body.contains("player.addPeriodicTimeObserver"))
        #expect(body.contains("let previousTime = engine.currentTime"))
        #expect(body.contains("let didAdvancePlaybackTime = newTime > previousTime"))
        #expect(body.contains("&& abs(previousTime - newTime) >= Self.avPlayerPeriodicObserverIntervalSeconds"))
        #expect(body.contains("if abs(newTime - previousTime) >= Self.avPlayerPeriodicObserverIntervalSeconds {"))
        #expect(body.contains("PlayerViewPolicy.subtitleTextRefreshShouldRun("))
        #expect(body.contains("didAdvancePlaybackTime: didAdvancePlaybackTime"))
        #expect(body.contains("currentTime: newTime"))
        #expect(observationBody.contains("PlayerViewPolicy.observedBufferedPercent("))
        #expect(observationBody.contains("PlayerViewPolicy.observedBufferedSecondsAhead("))
        #expect(observationBody.contains("PlayerViewPolicy.shouldUpdateBufferedPercent("))
        #expect(observationBody.contains("PlayerViewStatePolicy.avPlayerPlaybackStateAfterProgressTick("))
        #expect(body.contains("handlePlaybackProgressForAutoplay(currentTime: newTime, duration: engine.duration)"))
        #expect(body.contains("refreshAVPlayerPlaybackObservation("))
        #expect(observationBody.components(separatedBy: "item.presentationSize").count == 2)
        #expect(observationBody.contains("let size = item.presentationSize"))
        #expect(observationBody.contains("if observePlaybackPicture(size, owner: item),"))
        #expect(observationBody.contains("AVPlayerEngine.bufferUpgrade(for: size, isLocal: currentStream.streamURL.isFileURL"))
        #expect(observationBody.contains("item.preferredForwardBufferDuration = target"))
        #expect(observationBody.contains("PlayerAspectRatioPolicy.presentationChange(stereoShaped(size), previous: detectedVideoRatio)"))
        #expect(observationBody.contains("else if detectedVideoRatio == nil, item.status == .readyToPlay"))
        #expect(observationBody.contains("scheduleAVVideoRatioDetection(from: item.asset, player: player)"))
        #expect(!observationBody.contains("await detectVideoRatio("))
        #expect(body.contains("scheduleAVHDRMetadataExtraction(from: asset, player: player)"))
        #expect(!body.contains("Task { await detectVideoRatio(from: asset, player: player) }"))

        let timeThrottleRange = try requiredRange(
            of: "let didAdvancePlaybackTime = newTime > previousTime",
            in: body
        )
        let subtitleGateRange = try requiredRange(of: "PlayerViewPolicy.subtitleTextRefreshShouldRun(", in: body)
        let progressRange = try requiredRange(
            of: "handlePlaybackProgressForAutoplay(currentTime: newTime, duration: engine.duration)",
            in: body
        )
        let refreshObservationRange = try requiredRange(
            of: "didAdvancePlaybackTime: didAdvancePlaybackTime",
            in: body
        )
        let observedBufferRange = try requiredRange(of: "PlayerViewPolicy.observedBufferedPercent(", in: observationBody)
        let bufferedGateRange = try requiredRange(of: "PlayerViewPolicy.shouldUpdateBufferedPercent(", in: observationBody)
        #expect(timeThrottleRange.lowerBound < subtitleGateRange.lowerBound)
        #expect(subtitleGateRange.lowerBound < progressRange.lowerBound)
        #expect(progressRange.lowerBound < refreshObservationRange.lowerBound)
        #expect(observedBufferRange.lowerBound < bufferedGateRange.lowerBound)
    }

    @Test
    func avPlayerStatusObserverPollsBufferingStateBetweenPeriodicTicks() throws {
        let source = try playerViewSource()
        let startBody = try functionBody(named: "startObservingAVPlayer", in: source)
        let statusBody = try functionBody(named: "startAVPlayerStatusObservation", in: source)
        let observationBody = try functionBody(named: "refreshAVPlayerPlaybackObservation", in: source)

        #expect(source.contains("@State private var avPlayerStatusObservationTask: Task<Void, Never>?"))
        #expect(source.contains("static let avPlayerStatusObserverIntervalMilliseconds"))
        #expect(startBody.contains("cancelAVPlayerStatusObservationIfNeeded()"))
        #expect(startBody.contains("startAVPlayerStatusObservation(player)"))
        #expect(statusBody.contains("avPlayerStatusObservationTask = Task { @MainActor in"))
        #expect(statusBody.contains("acceptsPlayerLifecycleCallbacks"))
        #expect(statusBody.contains("isCurrentAVPlayer(player)"))
        #expect(statusBody.contains("refreshAVPlayerPlaybackObservation(player)"))
        #expect(statusBody.contains("Task.sleep(for: .milliseconds(Self.avPlayerStatusObserverIntervalMilliseconds))"))
        #expect(observationBody.contains("let observedTimeControlStatus = player.timeControlStatus"))
        #expect(observationBody.contains("let timeControlStatus = observedTimeControlStatus"))
        #expect(observationBody.contains("isWaitingToPlayAtSpecifiedRate: timeControlStatus == .waitingToPlayAtSpecifiedRate"))
        #expect(observationBody.contains("player.currentItem?.isPlaybackBufferEmpty"))
        #expect(observationBody.contains("player.currentItem?.isPlaybackLikelyToKeepUp"))
        #expect(observationBody.contains("PlayerViewStatePolicy.avPlayerObservedPlaybackState("))
    }

    @Test
    func acceptedEpisodeStartOverWinsBeforeTheResumePromptThresholdCheck() throws {
        let source = try playerViewSource()
        let resume = try functionBody(named: "resolveInitialResumeTarget", in: source)
        let choice = try requiredRange(of: "if let existingChoice = resumeChoicesByDecisionKey[decisionKey]", in: resume)
        let applyChoice = try requiredRange(of: "PlayerResumePromptPolicy.resolvedTarget(resumeTarget: target, choice: existingChoice)", in: resume)
        let prompt = try requiredRange(of: "guard let prompt = PlayerResumePromptPolicy.prompt(", in: resume)
        #expect(choice.lowerBound < applyChoice.lowerBound)
        #expect(applyChoice.lowerBound < prompt.lowerBound)
    }

    @Test
    func initialCheckpointReadFailureStopsBeforeAnyEngineOrAudioStartup() throws {
        let source = try playerViewSource()
        let load = try functionBody(named: "loadResumeHistory", in: source)
        let prepare = try functionBody(named: "preparePlayback", in: source)
        // That an unreadable saved position surfaces as its own failure with a retry, and starts no
        // engine, is behavioural in PlayerWindowBehaviourTests.anUnreadableSavedPositionStopsTheOpeningWithARetryAndNoEngine.
        // The audio session's place in that order isn't observable from a test; it stays pinned.
        _ = load
        let read = try requiredRange(of: "try await resolveInitialResumeTarget(preparationID: preparationID)", in: prepare)
        let failure = try requiredRange(of: "showResumeCheckpointReadFailure()", in: prepare)
        let audio = try requiredRange(of: "await AudioSessionConfigurator.activatePlaybackForStartup(", in: prepare)
        #expect(read.lowerBound < failure.lowerBound && failure.lowerBound < audio.lowerBound)
        #expect(prepare[failure.upperBound..<audio.lowerBound].contains("return"))
    }

    @Test
    func initialResumePromptAndAnswerAreOwnedByTheActivePreparation() throws {
        let source = try playerViewSource()
        let resolve = try functionBody(named: "resolveInitialResumeTarget", in: source)
        let history = try requiredRange(of: "let history = try await loadResumeHistory()", in: resolve)
        let afterRead = String(resolve[history.upperBound...])
        let afterHistory = try requiredRange(of: "guard ownsPreparation()", in: afterRead)
        let ask = try requiredRange(of: "await resumePromptCoordinator.ask(", in: afterRead)
        #expect(afterHistory.lowerBound < ask.lowerBound)
        #expect(afterRead[ask.upperBound...].contains("guard ownsPreparation(), resumePromptCoordinator.pending == nil"))
        #expect(!resolve.contains("Task.sleep"))

        let start = try functionBody(named: "startPlaybackPreparation", in: source)
        let retire = try requiredRange(of: "resumePromptCoordinator.retire()", in: start)
        let launch = try requiredRange(of: "preparePlaybackTask = Task", in: start)
        #expect(retire.lowerBound < launch.lowerBound)
        let overlay = try requiredRange(of: "private var resumeChoiceOverlay: some View", in: source)
        let end = try requiredRange(of: "private var compatibilityCaptionOverlay: some View", in: source)
        let actions = String(source[overlay.upperBound..<end.lowerBound])
        let verifyClose = try requiredRange(of: "resumePromptCoordinator.pending?.id == pendingResumePrompt.id,", in: actions)
        let close = try requiredRange(of: "closePlayer(requiresImmediateClose: true)", in: actions)
        let choose = try requiredRange(of: "resumePromptCoordinator.choose(choice, requestID: pendingResumePrompt.id,", in: actions)
        let accept = try requiredRange(of: "resumeChoicesByDecisionKey[pendingResumePrompt.prompt.decisionKey] = choice", in: actions)
        #expect(verifyClose.lowerBound < close.lowerBound)
        #expect(choose.lowerBound < accept.lowerBound)
    }

    @Test
    func currentEpisodeContextFollowsAcceptedContinuationAndNativePresentation() throws {
        let source = try playerViewSource()
        #expect(source.contains("_activeEpisodeDisplayTitle = State(initialValue: sessionRequest?.episodeDisplayTitle)"))
        let admission = try section(from: "let (stream, resume) = try await appState.continueQueuedPlayerEpisode(",
                                    to: "QA next episode accepted", in: source)
        let validate = try requiredRange(of: "try presentation.validateSource(stream)", in: admission)
        let adopt = try requiredRange(of: "adoptCheckedEpisodeTransition(nextEpisode, stream: stream,", in: admission)
        #expect(validate.lowerBound < adopt.lowerBound)
        #expect(admission[adopt.upperBound...].contains("resumeChoice: resume == nil ? .startOver : .resume, resume: resume,"))
        #expect(admission[adopt.upperBound...].contains("presentation: presentation, verifiesLocalResume: true"))
        // The signature has a default closure. Inspect the actual nested commit, not its empty default.
        let checkedTransition = try section(from: "func adoptCheckedEpisodeTransition(",
                                            to: "func adoptEpisodeTransition(", in: source)
        let checked = try functionBody(named: "adopt", in: checkedTransition)
        #expect(checked.contains("guard ownsSelection(), adoptEpisodeTransition("))
        #expect(checked.contains("openingChoices: presentation == .windowed ? openingChoices : nil"))
        let recover = try functionBody(named: "tryOpeningReserve", in: source)
        let started = try functionBody(named: "markPlaybackStartedAfterProgressIfNeeded", in: source)
        #expect(recover.contains("appState.openingReserve(for: sessionID, episodeID: activeEpisodeId)"))
        #expect(started.contains("appState.openingReserve(for: sessionID, episodeID: activeEpisodeId)?.retire()"))
        let transition = try functionBody(named: "adoptEpisodeTransition", in: source)
        #expect(transition.contains("activeEpisodeDisplayTitle = PlayerEpisodeDisplayPolicy.normalized(episode.title)"))
        #expect(transition.contains("startPlaybackPreparation(for: stream, keepsExpandedAVPlayer: presentation.retainsAVPlayer,"))
        #expect(transition.contains("confirmedPlaybackMode: confirmedPlaybackMode,"))
        #expect(transition.contains("stagedExpandedCandidate: stagedExpandedCandidate)"))
        #expect(source.contains("activeEpisodeDisplayTitle = sessionRequest?.episodeDisplayTitle"))
        #expect(source.contains(".accessibilityIdentifier(\"player.currentEpisode\")"))
        #expect(source.contains(".lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)"))
        #expect(source.contains("engine.currentTitle = resolvedPlaybackTitle"))
        #expect(source.contains("nativeApplePlayer.replacePlayerIfPresented(player, information: nativePlayerInformation"))
        #expect(source.contains("presentation: nativeApplePlayer, player: avPlayer, information: nativePlayerInformation"))
    }

    @Test
    func decodedUserSeeksCancelTheStaleStartupWatchdogBeforePublishingTheNewClock() throws {
        let source = try playerViewSource()
        let seek = try functionBody(named: "seek", in: source)
        let reanchor = try requiredRange(of: "PlayerViewStatePolicy.startupBaselineForUserSeek(target: target, hasPlayedOnce: hasPlayedOnce)", in: seek)
        let cancel = try requiredRange(of: "postStartProgressWatchdogTask?.cancel()", in: seek)
        let baseline = try requiredRange(of: "startupPlaybackBaselineTime = baseline", in: seek)
        let clock = try requiredRange(of: "engine.currentTime = target", in: seek)
        #expect(reanchor.lowerBound < cancel.lowerBound)
        #expect(cancel.lowerBound < baseline.lowerBound)
        #expect(baseline.lowerBound < clock.lowerBound)
        #expect(seek.contains("postStartProgressWatchdogTask = nil"))
        let pendingRecovery = try requiredRange(of: "retryPausedSeek(to: target, resumeWhenReady: isPlaybackRequestedByUser)", in: seek)
        #expect(pendingRecovery.lowerBound < reanchor.lowerBound)
    }

    @Test
    func postStartProgressWatchdogRefreshesThenTriesAlternateEngineBeforeFailure() throws {
        let source = try playerViewSource()
        let prepareBody = try functionBody(named: "preparePlayback", in: source)
        let cleanupBody = try functionBody(named: "cleanupPlayback", in: source)
        let ksCallbacksBody = try functionBody(named: "configureKSCallbacks", in: source)
        let avObserverBody = try functionBody(named: "startObservingAVPlayer", in: source)
        let avObservationBody = try functionBody(named: "refreshAVPlayerPlaybackObservation", in: source)
        let toggleBody = try functionBody(named: "togglePlayPause", in: source)
        let pauseBody = try functionBody(named: "pausePlaybackFromUser", in: source)
        let resumeBody = try functionBody(named: "resumePlaybackFromUser", in: source)
        let markStartedBody = try functionBody(named: "markPlaybackStartedAfterProgressIfNeeded", in: source)
        let playbackStateObserverBody = try section(
            from: ".onChange(of: playbackState)",
            to: ".onChange(of: isCurrentlyPlaying)",
            in: source
        )
        let watchdogBody = try section(
            from: "private func schedulePostStartProgressWatchdog(",
            to: "private func cancelPostStartProgressWatchdogIfNeeded(",
            in: source
        )

        #expect(source.contains("@State private var postStartProgressWatchdogTask: Task<Void, Never>?"))
        #expect(source.contains("@State private var startupPlaybackBaselineTime: TimeInterval = 0"))
        #expect(watchdogBody.contains("Task.sleep(for: .seconds(PlayerViewStatePolicy.postStartProgressTimeoutSeconds))"))
        #expect(watchdogBody.contains("activeEngine == kind"))
        #expect(watchdogBody.contains("currentStream.id == streamID"))
        #expect(watchdogBody.contains("PlayerViewStatePolicy.shouldFailPostStartNoProgress("))
        #expect(watchdogBody.contains("isPlaybackRequested: isPlaybackRequestedByUser"))
        #expect(!watchdogBody.contains("isPlaying: engine.isPlaying"))
        #expect(watchdogBody.contains("startupBaselineTime: startupPlaybackBaselineTime"))
        #expect(watchdogBody.contains("let staleStream = currentStream"))
        #expect(watchdogBody.contains("cleanupPlayback(clearSession: false, resetPlaybackIntent: false, keepingPicture: true)"))
        #expect(watchdogBody.contains("refreshedStreamLinkWithinRecoveryDeadline("))
        #expect(watchdogBody.contains("after: PlayerEngineError.startupTimeout(kind)"))
        #expect(watchdogBody.contains("for: staleStream"))
        #expect(watchdogBody.contains("adoptRefreshedStream(refreshedStream, replacing: staleStream, resumeTarget: resumeTarget,"))
        #expect(watchdogBody.contains("retainedMode: retainedPlaybackMode, prefersNativeMatroska: prefersNativeMatroska"))
        #expect(watchdogBody.contains("PlayerWatchdogEngineFailoverPolicy.shouldAttemptAlternateEngine("))
        #expect(watchdogBody.contains("excludedEngine: kind"))
        #expect(watchdogBody.contains("postStartEngineFailoverAttempts += 1"))
        #expect(watchdogBody.contains("PlayerViewStatePolicy.noProgressFailureMessage(for: staleStream)"))
        let staleStreamRange = try requiredRange(of: "let staleStream = currentStream", in: watchdogBody)
        let cleanupRange = try requiredRange(of: "cleanupPlayback(clearSession: false, resetPlaybackIntent: false, keepingPicture: true)", in: watchdogBody)
        let refreshRange = try requiredRange(of: "refreshedStreamLinkWithinRecoveryDeadline(", in: watchdogBody)
        let alternateRange = try requiredRange(
            of: "PlayerWatchdogEngineFailoverPolicy.shouldAttemptAlternateEngine(",
            in: watchdogBody
        )
        let failureRange = try requiredRange(
            of: "PlayerViewStatePolicy.noProgressFailureMessage(for: staleStream)",
            in: watchdogBody
        )
        #expect(staleStreamRange.lowerBound < cleanupRange.lowerBound)
        #expect(cleanupRange.lowerBound < refreshRange.lowerBound)
        #expect(refreshRange.lowerBound < alternateRange.lowerBound)
        #expect(alternateRange.lowerBound < failureRange.lowerBound)
        #expect(prepareBody.contains("schedulePostStartProgressWatchdog(for: .ksPlayer, streamID: stream.id)"))
        #expect(prepareBody.contains("schedulePostStartProgressWatchdog(for: .avPlayer, streamID: stream.id)"))
        #expect(ksCallbacksBody.contains("cancelPostStartProgressWatchdogIfNeeded(currentTime: newTime)"))
        #expect(avObserverBody.contains("cancelPostStartProgressWatchdogIfNeeded(currentTime: newTime)"))
        #expect(ksCallbacksBody.contains("markPlaybackStartedAfterProgressIfNeeded(currentTime: newTime)"))
        #expect(avObserverBody.contains("markPlaybackStartedAfterProgressIfNeeded(currentTime: newTime)"))
        #expect(markStartedBody.contains("PlayerViewStatePolicy.hasAdvancedPostStartProgress("))
        #expect(markStartedBody.contains("baselineTime: startupPlaybackBaselineTime"))
        #expect(markStartedBody.contains("hasPlayedOnce = true"))
        #expect(markStartedBody.contains("scrobbleStart()"))
        #expect(!playbackStateObserverBody.contains("hasPlayedOnce = true"))
        #expect(!playbackStateObserverBody.contains("scrobbleStart()"))
        #expect(prepareBody.contains("exactChapterTarget = try downloadedChapter?.position(in: stream, resuming: resumeTarget)"))
        #expect(prepareBody.contains("startupPlaybackBaselineTime = (exactChapterTarget ?? resumeTarget).map { max(0, $0) } ?? 0"))
        #expect(prepareBody.contains("coordinator.prepare(request)"))
        #expect(prepareBody.contains("startKSPlayerPlayback(coordinator)"))
        #expect(prepareBody.contains("startupBaselineTime: startupPlaybackBaselineTime"))
        #expect(prepareBody.contains("PlayerViewStatePolicy.acceptedStartupPlaybackState("))
        #expect(prepareBody.contains("PlayerViewStatePolicy.postStartProgressPendingMessage(for: .ksPlayer)"))
        #expect(prepareBody.contains("PlayerViewStatePolicy.postStartProgressPendingMessage(for: .avPlayer)"))
        #expect(avObserverBody.contains("currentTime: newTime"))
        #expect(avObservationBody.contains("let effectiveBuffering = observedPlaybackState == .buffering && (nowBuffering || !hasPlayedOnce)"))
        let ksCancelRange = try requiredRange(
            of: "cancelPostStartProgressWatchdogIfNeeded(currentTime: newTime)",
            in: ksCallbacksBody
        )
        let ksMarkRange = try requiredRange(
            of: "markPlaybackStartedAfterProgressIfNeeded(currentTime: newTime)",
            in: ksCallbacksBody
        )
        let avCancelRange = try requiredRange(
            of: "cancelPostStartProgressWatchdogIfNeeded(currentTime: newTime)",
            in: avObserverBody
        )
        let avMarkRange = try requiredRange(
            of: "markPlaybackStartedAfterProgressIfNeeded(currentTime: newTime)",
            in: avObserverBody
        )
        #expect(ksCancelRange.lowerBound < ksMarkRange.lowerBound)
        #expect(avCancelRange.lowerBound < avMarkRange.lowerBound)
        let ksLayerWaitRange = try requiredRange(of: "coordinator.prepare(request)", in: prepareBody)
        let ksStartRange = try requiredRange(of: "startKSPlayerPlayback(coordinator)", in: prepareBody)
        let ksReadyRange = try requiredRange(of: "KSPlayerEngine.waitUntilReady(", in: prepareBody)
        #expect(ksLayerWaitRange.lowerBound < ksStartRange.lowerBound)
        #expect(ksStartRange.lowerBound < ksReadyRange.lowerBound)
        #expect(toggleBody.contains("let action = playPauseControlState.action"))
        #expect(toggleBody.contains("pausePlaybackFromUser()"))
        #expect(toggleBody.contains("playLoadedVideo()"))
        #expect(try functionBody(named: "playLoadedVideo", in: source).contains("resumePlaybackFromUser()"))
        #expect(pauseBody.contains("postStartProgressWatchdogTask?.cancel()"))
        #expect(pauseBody.contains("postStartProgressWatchdogTask = nil"))
        #expect(resumeBody.contains("schedulePostStartProgressWatchdog(for: .ksPlayer, streamID: currentStream.id)"))
        #expect(resumeBody.contains("schedulePostStartProgressWatchdog(for: .avPlayer, streamID: currentStream.id)"))
        #expect(cleanupBody.contains("postStartProgressWatchdogTask?.cancel()"))
        #expect(cleanupBody.contains("postStartProgressWatchdogTask = nil"))
        #expect(cleanupBody.contains("startupPlaybackBaselineTime = 0"))
    }

    @MainActor @Test
    func ksPlayerClockObservationKeepsUIProgressInSyncWhenDelegateTicksAreLate() async throws {
        // No time callback: the observer must be able to publish the session's
        // own clock without waiting for the next callback admission.
        let stream = StreamInfo.nativeLocal(try NativeEngineFixtures.url("NativeMediaCombinedEpisodeChapters.mkv"))
        let session = VPPlaybackSession(muted: true)
        defer { session.shutdown() }
        session.prepare(.init(stream: stream, autoplay: true))
        try #require(await NativeEngineFixtures.wait(10) { session.isPlaying && session.currentTime >= 0.5 })
        try #require(session.onTimeChanged == nil && session.audioTracks.isEmpty)
        let engine = VPPlayerEngine()
        let sample = try #require(PlayerViewPolicy.acceptedKSPlaybackTime(
            session.currentTime, duration: session.duration, isSeeking: false))
        PlayerSessionProgress.publishTime(sample, to: engine)
        PlayerSessionProgress.publishDuration(session.duration, to: engine)
        #expect(engine.currentTime == sample && engine.duration == session.duration)
        session.pause()

        let source = try playerViewSource()
        let prepareBody = try functionBody(named: "preparePlayback", in: source)
        let cleanupBody = try functionBody(named: "cleanupPlayback", in: source)
        let observerBody = try functionBody(named: "startKSPlaybackClockObservation", in: source)
        let snapshotBody = try functionBody(named: "syncKSPlaybackClockSnapshot", in: source)
        let bufferingBody = try functionBody(named: "syncKSBufferingSnapshot", in: source)
        let callbacksBody = try functionBody(named: "configureKSCallbacks", in: source)

        #expect(source.contains("@State private var ksPlaybackClockObservationTask: Task<Void, Never>?"))
        #expect(source.contains("@State private var ksPlaybackClockObservationID: UUID?"))
        #expect(prepareBody.contains("startKSPlaybackClockObservation(for: coordinator, streamID: stream.id)"))
        #expect(prepareBody.contains("syncKSPlaybackClockSnapshot(from: coordinator)"))
        #expect(observerBody.contains("syncKSPlaybackClockSnapshot(from: coordinator)"))
        #expect(observerBody.contains("Task.sleep(for: .milliseconds(250))"))
        #expect(observerBody.contains("currentStream.id == streamID"))
        #expect(observerBody.contains("isCurrentPlaybackSession(coordinator)"))
        #expect(snapshotBody.contains("layer.currentTime"))
        #expect(snapshotBody.contains("PlayerSessionProgress.publishTime(newTime, to: engine)"))
        #expect(snapshotBody.contains("PlayerSessionProgress.publishDuration(layer.duration, to: engine)"))
        #expect(snapshotBody.contains("markPlaybackStartedAfterProgressIfNeeded(currentTime: newTime)"))
        #expect(snapshotBody.contains("PlayerViewStatePolicy.ksPlayerPlaybackStateAfterProgressTick("))
        #expect(bufferingBody.contains("layer.bufferedTime"))
        #expect(bufferingBody.contains("layer.isReadyToPlay && [.playing, .paused, .ended].contains(layer.state)"))
        #expect(bufferingBody.contains("engine.bufferedPercent = observedBufferedPercent"))
        #expect(callbacksBody.contains("coordinator.onBufferChanged = { [weak coordinator] _ in"))
        #expect(callbacksBody.contains("syncKSBufferingSnapshot(from: playerLayer)"))
        #expect(callbacksBody.contains("syncKSBufferingSnapshot(from: coordinator)"))
        #expect(cleanupBody.contains("ksPlaybackClockObservationTask?.cancel()"))
        #expect(cleanupBody.contains("ksPlaybackClockObservationTask = nil"))
        #expect(cleanupBody.contains("ksPlaybackClockObservationID = nil"))

        let startRange = try requiredRange(
            of: "startKSPlaybackClockObservation(for: coordinator, streamID: stream.id)",
            in: prepareBody
        )
        let readyRange = try requiredRange(of: "KSPlayerEngine.waitUntilReady(", in: prepareBody)
        let syncRange = try requiredRange(of: "syncKSPlaybackClockSnapshot(from: coordinator)", in: prepareBody)
        #expect(startRange.lowerBound < readyRange.lowerBound)
        #expect(readyRange.upperBound < syncRange.lowerBound)
    }

    @Test
    func preparePlaybackRefreshesRecoverableStartupTimeoutsAfterEngineExhaustion() throws {
        let source = try playerViewSource()
        let prepareBody = try functionBody(named: "preparePlayback", in: source)
        let exhaustionRefreshBody = try functionBody(
            named: "refreshedStreamLinkAfterEngineExhaustionIfNeeded",
            in: source
        )

        #expect(prepareBody.contains("var engineErrors: [Error] = []"))
        #expect(prepareBody.contains("startupError = NativeStreamDeliveryIssue.linkUnavailable"))
        #expect(prepareBody.contains("startupError = error"))
        #expect(prepareBody.contains("engineErrors.append(startupError)"))
        #expect(prepareBody.contains("refreshedStreamLinkAfterEngineExhaustionIfNeeded("))
        #expect(prepareBody.contains("after: engineErrors"))
        #expect(prepareBody.contains("adoptRefreshedStream(refreshedStream, replacing: stream,"))
        #expect(prepareBody.contains("PlaybackTrace.emit(\"all engines exhausted; refreshing stream before surfacing failure\")"))
        #expect(prepareBody.contains("retainedMode: playbackEngineRoute?.playbackMode"))
        let adoption = try functionBody(named: "adoptRefreshedStream", in: source)
        #expect(adoption.contains("startPlaybackPreparation(for: refreshedStream, recoveryContext: PlayerPlaybackRecoveryContext("))
        #expect(adoption.contains("startsPaused: !isPlaybackRequestedByUser"))

        let exhaustionRange = try requiredRange(
            of: "refreshedStreamLinkAfterEngineExhaustionIfNeeded(",
            in: prepareBody
        )
        let failureRange = try #require(
            prepareBody.range(
                of: "playbackState = .failed",
                range: exhaustionRange.upperBound..<prepareBody.endIndex
            )
        )
        #expect(exhaustionRange.lowerBound < failureRange.lowerBound)

        #expect(exhaustionRefreshBody.contains("afterEngineExhaustion: errors"))
        #expect(exhaustionRefreshBody.contains("resolvePlaybackRefresh(refreshPlan, replacing: stream)"))
        #expect(exhaustionRefreshBody.contains("claimStreamLinkRefresh(for: stream, plan:"))
        let claim = try functionBody(named: "claimStreamLinkRefresh", in: source)
        #expect(claim.contains("startupRefreshAttempts[attemptKey] = priorRefreshAttempts + 1"))
        let resolution = try functionBody(named: "resolvePlaybackRefresh", in: source)
        #expect(resolution.contains("PlayerStreamLinkRecovery.resolveWithinDeadline("))
        #expect(resolution.contains("renewReadyPlaybackLink(from: stream.streamURL, context: context)"))
        #expect(resolution.contains("appState.debridManager.resumeExistingStream(from: context)"))
        #expect(!resolution.contains("appState.resolveStream("))
        let unavailable = try section(from: "if NativeStreamDeliveryIssue.from(startupError) == .linkUnavailable",
                                      to: "}", in: prepareBody)
        #expect(unavailable.contains("playbackScope == .serverHistory && PlayerStartupFailurePolicy.mayRenewHistoryPlaybackLink(after: startupError)"))
        #expect(unavailable.contains("break"))
    }

    @Test
    func recoveryCannotFallThroughAfterSessionOrPreparationRetirement() throws {
        let source = try playerViewSource()
        let start = try functionBody(named: "startPlaybackPreparation", in: source)
        let cleanup = try functionBody(named: "cleanupPlayback", in: source)
        #expect(start.contains("cancelWatchdogLinkRefresh()"))
        #expect(cleanup.contains("cancelWatchdogLinkRefresh()"))
        let refresh = try functionBody(named: "refreshedStreamLinkWithinRecoveryDeadline", in: source)
        let wait = try requiredRange(of: "await refreshTask.value", in: refresh)
        let ownership = try requiredRange(of: "guard watchdogLinkRefresh?.id == id else { return .cancelled }", in: refresh)
        #expect(wait.upperBound < ownership.lowerBound)

        let prepare = try functionBody(named: "preparePlayback", in: source)
        for call in ["refreshedStreamLinkIfNeeded(", "refreshedStreamLinkAfterEngineExhaustionIfNeeded("] {
            let entry = try requiredRange(of: call, in: prepare)
            let continuation = String(prepare[entry.upperBound...])
            let nextSwitch = try requiredRange(of: "switch refresh {", in: continuation)
            #expect(continuation[..<nextSwitch.lowerBound].contains("activePreparationID: activePreparePlaybackID"))
            #expect(continuation[..<nextSwitch.lowerBound].contains("!Task.isCancelled"))
        }
    }

    @Test
    func renewalAndRetryUseOwnedPositionNotResetDecoderTime() throws {
        let source = try playerViewSource()
        let prepare = try functionBody(named: "preparePlayback", in: source)
        let starts = prepare.components(separatedBy: "adoptRefreshedStream(refreshedStream, replacing: stream,")
        try #require(starts.count == 3)
        for adoption in starts.dropFirst() {
            #expect(adoption.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("resumeTarget: resumeTarget ?? 0,"))
        }
        for watchdog in ["schedulePostStartProgressWatchdog", "updateMidPlaybackRebufferWatchdog"] {
            let body = try functionBody(named: watchdog, in: source)
            let detach = try requiredRange(of: "cleanupPlayback(clearSession: false, resetPlaybackIntent: false, keepingPicture: true)", in: body)
            let retained = try requiredRange(of: "resolvedPreparationStartPosition = resumeTarget", in: body)
            let refresh = try requiredRange(of: "refreshedStreamLinkWithinRecoveryDeadline(", in: body)
            #expect(detach.upperBound < retained.lowerBound && retained.upperBound < refresh.lowerBound)
        }
        let clock = try section(from: "private var ownedSourceContinuationPosition: TimeInterval? {",
                                to: "private var sourcePositionRestartAction:", in: source)
        #expect(clock.contains("guard avPlayer != nil || playbackSession != nil else { return nil }"))
        let retry = try functionBody(named: "retryPlayback", in: source)
        let rearm = try requiredRange(of: "startupRefreshAttempts.removeValue(forKey: PlayerStreamLinkRecovery.attemptTrackingKey(for: currentStream))", in: retry)
        let carry = try requiredRange(of: "let handoff = PlayerSourceSwitchHandoff.retry(", in: retry)
        let resume = try requiredRange(of: "startPlaybackPreparation(for: currentStream, sourceHandoff: handoff,", in: retry)
        #expect(rearm.lowerBound < carry.lowerBound && carry.lowerBound < resume.lowerBound)
        #expect(retry.contains("position: sourceContinuationPosition, pending: currentSourceOpeningHandoff"))
        #expect(!retry.contains("setPlaybackRequestedByUser(true)"))
    }

    @Test
    func midPlaybackRebufferWatchdogRefreshesThenTriesAlternateEngineBeforeFailing() throws {
        let source = try playerViewSource()
        let cleanupBody = try functionBody(named: "cleanupPlayback", in: source)
        let ksCallbacksBody = try functionBody(named: "configureKSCallbacks", in: source)
        let avObservationBody = try functionBody(named: "refreshAVPlayerPlaybackObservation", in: source)
        let watchdogBody = try section(
            from: "private func updateMidPlaybackRebufferWatchdog(",
            to: "private func cancelMidPlaybackRebufferWatchdog(",
            in: source
        )

        #expect(source.contains("@State private var midPlaybackRebufferWatchdogTask: Task<Void, Never>?"))
        #expect(watchdogBody.contains("PlayerViewStatePolicy.shouldMonitorMidPlaybackRebuffer("))
        #expect(watchdogBody.contains("guard midPlaybackRebufferWatchdogTask == nil else { return }"))
        #expect(watchdogBody.contains("Task.sleep(for: .seconds(PlayerViewStatePolicy.midPlaybackRebufferTimeoutSeconds))"))
        #expect(watchdogBody.contains("midPlaybackRebufferWatchdogTask = nil"))
        #expect(watchdogBody.contains("activeEngine == kind"))
        #expect(watchdogBody.contains("currentStream.id == streamID"))
        #expect(watchdogBody.contains("PlayerViewStatePolicy.shouldFailMidPlaybackRebuffer("))
        #expect(watchdogBody.contains("let staleStream = currentStream"))
        #expect(watchdogBody.contains("cleanupPlayback(clearSession: false, resetPlaybackIntent: false, keepingPicture: true)"))
        #expect(watchdogBody.contains("refreshedStreamLinkWithinRecoveryDeadline("))
        #expect(watchdogBody.contains("for: staleStream"))
        #expect(watchdogBody.contains("adoptRefreshedStream(refreshedStream, replacing: staleStream, resumeTarget: resumeTarget,"))
        #expect(watchdogBody.contains("retainedMode: retainedPlaybackMode, prefersNativeMatroska: prefersNativeMatroska"))
        #expect(watchdogBody.contains("PlayerWatchdogEngineFailoverPolicy.shouldAttemptAlternateEngine("))
        #expect(watchdogBody.contains("excludedEngine: kind"))
        #expect(watchdogBody.contains("midPlaybackEngineFailoverAttempts += 1"))
        #expect(watchdogBody.contains("PlayerViewStatePolicy.midPlaybackRebufferFailureMessage(for: staleStream)"))
        let staleStreamRange = try requiredRange(of: "let staleStream = currentStream", in: watchdogBody)
        let cleanupRange = try requiredRange(of: "cleanupPlayback(clearSession: false, resetPlaybackIntent: false, keepingPicture: true)", in: watchdogBody)
        let refreshRange = try requiredRange(of: "refreshedStreamLinkWithinRecoveryDeadline(", in: watchdogBody)
        let failureMessageRange = try requiredRange(
            of: "PlayerViewStatePolicy.midPlaybackRebufferFailureMessage(for: staleStream)",
            in: watchdogBody
        )
        let alternateRange = try requiredRange(
            of: "PlayerWatchdogEngineFailoverPolicy.shouldAttemptAlternateEngine(",
            in: watchdogBody
        )
        #expect(staleStreamRange.lowerBound < cleanupRange.lowerBound)
        #expect(cleanupRange.lowerBound < refreshRange.lowerBound)
        #expect(refreshRange.lowerBound < alternateRange.lowerBound)
        #expect(alternateRange.lowerBound < failureMessageRange.lowerBound)
        #expect(refreshRange.lowerBound < failureMessageRange.lowerBound)
        #expect(ksCallbacksBody.contains("updateMidPlaybackRebufferWatchdog(for: .ksPlayer, streamID: currentStream.id)"))
        #expect(avObservationBody.contains("updateMidPlaybackRebufferWatchdog(for: .avPlayer, streamID: currentStream.id)"))
        #expect(cleanupBody.contains("cancelMidPlaybackRebufferWatchdog()"))
    }

    @Test
    func avMetadataExtractionTasksAreSingleFlightAndCanceledOnCleanup() throws {
        let source = try playerViewSource()

        #expect(source.contains("@State private var videoRatioDetectionTask: Task<Void, Never>?"))
        #expect(source.contains("@State private var hdrMetadataExtractionTask: Task<Void, Never>?"))
        #expect(source.contains("@State private var didAttemptVideoRatioDetection = false"))
        #expect(source.contains("@State private var didExhaustAVVideoRatioDetection = false"))
        #expect(source.contains("@State private var didAttemptHDRMetadataExtraction = false"))

        let ratioBody = try functionBody(named: "scheduleAVVideoRatioDetection", in: source)
        #expect(ratioBody.contains("!didAttemptVideoRatioDetection"))
        #expect(ratioBody.contains("videoRatioDetectionTask == nil"))
        #expect(ratioBody.contains("didAttemptVideoRatioDetection = true"))
        #expect(ratioBody.contains("didExhaustAVVideoRatioDetection = false"))
        #expect(ratioBody.contains("videoRatioDetectionTask = Task { @MainActor in"))
        #expect(ratioBody.contains("await detectVideoRatio(from: asset, player: player)"))
        #expect(ratioBody.contains("didExhaustAVVideoRatioDetection = true"))

        let hdrBody = try functionBody(named: "scheduleAVHDRMetadataExtraction", in: source)
        #expect(hdrBody.contains("!didAttemptHDRMetadataExtraction"))
        #expect(hdrBody.contains("hdrMetadataExtractionTask == nil"))
        #expect(hdrBody.contains("didAttemptHDRMetadataExtraction = true"))
        #expect(hdrBody.contains("hdrMetadataExtractionTask = Task { @MainActor in"))
        #expect(hdrBody.contains("let metadata = await HDRMetadataExtractor.extract(from: asset)"))

        let cleanupBody = try functionBody(named: "cleanupPlayback", in: source)
        #expect(cleanupBody.contains("videoRatioDetectionTask?.cancel()"))
        #expect(cleanupBody.contains("videoRatioDetectionTask = nil"))
        #expect(cleanupBody.contains("hdrMetadataExtractionTask?.cancel()"))
        #expect(cleanupBody.contains("hdrMetadataExtractionTask = nil"))
        #expect(cleanupBody.contains("didAttemptVideoRatioDetection = false"))
        #expect(cleanupBody.contains("didExhaustAVVideoRatioDetection = false"))
        #expect(cleanupBody.contains("didAttemptHDRMetadataExtraction = false"))
    }
}

private func playerViewSource() throws -> String {
    try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
}

private func subtitlePickerBody(in source: String) throws -> String {
    try section(
        from: "private var subtitlePickerSheet: some View {",
        to: "private var audioPickerSheet: some View {",
        in: source
    )
}

private func audioPickerBody(in source: String) throws -> String {
    try section(
        from: "private var audioPickerSheet: some View {",
        to: "private var playPausePresentation",
        in: source
    )
}

private func functionBody(named functionName: String, in source: String) throws -> String {
    guard let signatureRange = source.range(of: "func \(functionName)(") else {
        throw NSError(
            domain: "PlayerViewDeepContractTests",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "Missing function: \(functionName)"]
        )
    }

    guard let openingBrace = source.range(
        of: "{",
        range: signatureRange.upperBound..<source.endIndex
    )?.lowerBound else {
        throw NSError(
            domain: "PlayerViewDeepContractTests",
            code: 2,
            userInfo: [NSLocalizedDescriptionKey: "Missing opening brace for function: \(functionName)"]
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
        domain: "PlayerViewDeepContractTests",
        code: 3,
        userInfo: [NSLocalizedDescriptionKey: "Missing closing brace for function: \(functionName)"]
    )
}

private func section(from startToken: String, to endToken: String, in source: String) throws -> String {
    let startRange = try requiredRange(of: startToken, in: source)
    guard let endRange = source.range(
        of: endToken,
        range: startRange.upperBound..<source.endIndex
    ) else {
        throw NSError(
            domain: "PlayerViewDeepContractTests",
            code: 4,
            userInfo: [NSLocalizedDescriptionKey: "Missing section terminator: \(endToken)"]
        )
    }
    return String(source[startRange.upperBound..<endRange.lowerBound])
}

private func requiredRange(of token: String, in source: String) throws -> Range<String.Index> {
    guard let range = source.range(of: token) else {
        throw NSError(
            domain: "PlayerViewDeepContractTests",
            code: 5,
            userInfo: [NSLocalizedDescriptionKey: "Missing token: \(token)"]
        )
    }
    return range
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
