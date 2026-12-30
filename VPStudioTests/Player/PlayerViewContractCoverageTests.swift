import Foundation
import Testing
@testable import VPStudio

@Suite("Player View Contract Coverage - Runtime Wrappers")
struct PlayerViewRuntimeWrapperCoverageTests {
    @Test
    func qaPlayerChromeScriptRunsWhenSeededPlaybackTasksAreDisabled() throws {
        let source = try playerViewSource()
        let onAppearStart = try requiredRange(
            of: ".onAppear {\n            syncSharedPlaybackControlState()",
            in: source
        )
        let onAppearAndLater = String(source[onAppearStart.lowerBound...])
        let onAppearBody = try section(
            from: ".onAppear {",
            to: ".onDisappear {",
            in: onAppearAndLater
        )

        let chromeScriptRange = try requiredRange(
            of: "runQAPlayerChromeScriptIfRequested()",
            in: onAppearBody
        )
        let automaticTaskGuardRange = try requiredRange(
            of: "guard !disablesAutomaticTasks else { return }",
            in: onAppearBody
        )

        #expect(chromeScriptRange.lowerBound < automaticTaskGuardRange.lowerBound)
    }

    @Test
    func playerStageFallbackKeepsStableGradientBehindAsyncArtwork() throws {
        let source = try playerViewSource()
        let fallbackBody = try section(
            from: "private var playerStageFallback: some View {",
            to: "private func playerStageBundledArtwork(",
            in: source
        )
        let gradientRange = try requiredRange(of: "playerStageGradient", in: fallbackBody)
        let artworkRange = try requiredRange(of: "PlayerStageCatalogArtwork(", in: fallbackBody)
        let statusRange = try requiredRange(of: "PlayerStartupStateOverlayPolicy.isVisible", in: fallbackBody)
        #expect(gradientRange.lowerBound < artworkRange.lowerBound && artworkRange.lowerBound < statusRange.lowerBound)
        #expect(fallbackBody.contains("playerStageBundledArtwork(name: resolvedLandscapeFallbackArtworkAssetName)"))
        #expect(fallbackBody.contains("episode: activeEpisodeDetails, episodeID: activeEpisodeId"))
        #expect(fallbackBody.contains("requestsEnabled: !disablesAutomaticTasks"))
        #expect(fallbackBody.contains(".foregroundStyle(.white.opacity(0.76))"))
        #expect(fallbackBody.contains("PlayerCinematicChromePolicy.resolvedStageStatusBadgeBackgroundOpacity"))

        let catalogArtwork = try contents(of: "VPStudio/Views/Windows/Player/PlayerStageCatalogArtwork.swift")
        #expect(catalogArtwork.contains("EpisodeLandscapeArtwork(sources: sources"))
        #expect(catalogArtwork.contains("resolvedBackdropFallbackOverlayOpacity"))
        #expect(catalogArtwork.contains("Color.clear"))
        #expect(catalogArtwork.contains(".allowsHitTesting(false)"))

        let bundledBody = try section(
            from: "private func playerStageBundledArtwork(name: String) -> some View {",
            to: "private var playerStageGradient",
            in: source
        )
        #expect(bundledBody.contains("PlayerArtworkPresentationPolicy.resolvedBundledFallbackSaturation"))
        #expect(bundledBody.contains("PlayerArtworkPresentationPolicy.resolvedBundledFallbackBlurRadius"))
        #expect(bundledBody.contains("PlayerArtworkPresentationPolicy.resolvedBundledFallbackOverlayOpacity"))
        #expect(bundledBody.contains("playerStageAppleEnvironmentFallbackVignette"))
        #expect(bundledBody.contains("usesAppleEnvironmentMode: usesAppleEnvironmentChromeLayout"))

        let appleVignetteBody = try section(
            from: "private var playerStageAppleEnvironmentFallbackVignette: some View {",
            to: "private var playerStageGradient",
            in: source
        )
        #expect(appleVignetteBody.contains("PlayerArtworkPresentationPolicy.resolvedBundledFallbackVignetteOpacity"))
        #expect(appleVignetteBody.contains("LinearGradient"))
        #expect(!appleVignetteBody.contains("RadialGradient"))
    }

    @Test
    func seededPlayerPreviewFeedsBundledArtworkIntoRealPlayerSurface() throws {
        let seedSource = try contents(of: "VPStudio/Core/Support/PlayerPreviewSeed.swift")
        let testModeSource = try contents(of: "VPStudio/Views/Windows/Settings/Destinations/TestModeView.swift")

        #expect(seedSource.contains("static var sessionRequest: PlayerSessionRequest"))
        #expect(seedSource.contains("static let fallbackArtworkAssetName = \"genre-art-scifi\""))
        #expect(seedSource.contains("imdbId: imdbID"))
        #expect(testModeSource.contains("var request = PlayerPreviewSeed.sessionRequest"))
        #expect(testModeSource.contains("let sessionRequest = previewSession"))
        #expect(testModeSource.contains("sessionRequest: sessionRequest"))
        #expect(testModeSource.contains("imdbId: sessionRequest.imdbId"))
        #expect(testModeSource.contains("fallbackArtworkAssetName: PlayerPreviewSeed.fallbackArtworkAssetName"))
        #expect(testModeSource.contains("initialIsPlayerSurfaceReadyForDisplay: true"))
        #expect(testModeSource.contains("initialEnvironmentAssets: QARuntimeOptions.playerAppleEnvironmentMode"))
        #expect(testModeSource.contains("? EnvironmentVisualQASeed.inactiveAssets"))
        #expect(testModeSource.contains(": EnvironmentVisualQASeed.assets"))
        #expect(testModeSource.contains("static var inactiveAssets: [EnvironmentAsset]"))
        #expect(testModeSource.contains("await appState.clearEnvironmentSelection()"))
        #expect(testModeSource.contains("appState.isImmersiveSpaceOpen = false"))
        #expect(testModeSource.contains("appState.selectedEnvironmentAsset = activeAsset"))
        #expect(testModeSource.contains("case .environmentPicker, .player:"))
    }

    @Test
    func playerSurfaceKeepsRebufferingFeedbackOutsideTheAccessibilityHiddenSurface() throws {
        let source = try playerViewSource()
        // Moved off `playerSurface` and onto `playerCore`. `playerVisualStage`
        // marks the surface `accessibilityHidden(true)`, so while the feedback
        // lived there its `accessibilityLabel` — the only announcement that
        // playback has stalled to rebuffer — could never be read aloud. Both are
        // the same full-window ZStack, so nothing moves visually.
        let coreBody = try section(
            from: "private var playerCore: some View {",
            to: "private var playerBaseBackdrop: some View {",
            in: source
        )
        let surfaceBody = try section(
            from: "private var playerSurface: some View {",
            to: "private var playerSurfaceTapGestures: PlayerSurfaceTapGestures {",
            in: source
        )

        #expect(coreBody.contains("playerSurfaceFeedbackOverlay"))
        #expect(!surfaceBody.contains("playerSurfaceFeedbackOverlay"))
        let compatibilityBody = try section(
            from: "if !usesNativePlayerSurface {\n                compatibilityCaptionOverlay",
            to: "if showsSharedPlayerChrome {",
            in: coreBody
        )
        let sharedChromeBody = try section(
            from: "if showsSharedPlayerChrome {",
            to: "startupStateOverlay",
            in: coreBody
        )
        #expect(!compatibilityBody.contains("playerSurfaceFeedbackOverlay"))
        #expect(sharedChromeBody.contains("playerSurfaceFeedbackOverlay"))
        #expect(coreBody.components(separatedBy: "playerSurfaceFeedbackOverlay").count == 2)
        #expect(PlayerChromeLayoutPolicy.showsAppChrome(usesNativeSurface: true, isNativeExpanded: false))
        #expect(PlayerChromeLayoutPolicy.showsAppChrome(usesNativeSurface: false, isNativeExpanded: false))
        #expect(!PlayerChromeLayoutPolicy.showsAppChrome(usesNativeSurface: true, isNativeExpanded: true))
        // The buffering feedback moved into the dedicated `PlayerSurfaceFeedbackOverlay`
        // child (sole reader of the hot buffer state), so the substance is pinned
        // on that struct now; the parent property just forwards into it.
        let feedbackBody = try section(
            from: "private struct PlayerSurfaceFeedbackOverlay: View {",
            to: "// MARK: - Autoplay Control Notification Handlers",
            in: source
        )

        #expect(surfaceBody.contains("playerSurfaceContent"))
        #expect(feedbackBody.contains("PlayerBufferingPolicy.surfaceFeedbackText"))
        #expect(feedbackBody.contains("bufferedSecondsAhead: engine.bufferedSecondsAhead"))
        #expect(!feedbackBody.contains("bufferedPercent"))
        #expect(feedbackBody.contains("InlineLoadingStatusView(title: text, usesVideoContrast: true)"))
        #expect(feedbackBody.contains(".accessibilityElement(children: .ignore)"))
        #expect(feedbackBody.contains(".accessibilityLabel(text)"))
        let statusLabel = try requiredRange(of: ".accessibilityLabel(text)", in: feedbackBody)
        let fullSurfaceFrame = try requiredRange(of: ".frame(maxWidth: .infinity", in: feedbackBody)
        #expect(statusLabel.lowerBound < fullSurfaceFrame.lowerBound)
        #expect(feedbackBody.contains(".environment(\\.colorScheme, .dark)"))
        #expect(feedbackBody.contains(".allowsHitTesting(false)"))
    }

    @Test
    func transportDeckKeepsReadableDarkGlassOverBrightVideo() throws {
        let source = try playerViewSource()
        let transport = try section(from: "private var transportBar: some View {",
                                    to: "private var transportCardMinWidth: CGFloat {", in: source)
        let widthPolicy = try section(from: "private var deckWidth: CGFloat {",
                                      to: "private var transportBar: some View {", in: source)
        let deck = try contents(of: "VPStudio/Views/Windows/Player/PlayerTransportDeck.swift")
        #expect(transport.contains("PlayerTransportDeck("))
        #expect(widthPolicy.contains("PlayerChromeLayoutPolicy.deckWidth"))
        #expect(widthPolicy.contains("containerWidth: measuredChromeContainerSize.width"))
        #expect(widthPolicy.contains("compactPreference: transportPresentationLayout == .compact"))
        #expect(transport.contains(".frame(maxWidth: deckWidth)"))
        #expect(deck.contains(".fill(.regularMaterial)"))
        #expect(deck.contains(".fill(.black.opacity(floatsAgainstEnvironment ? 0.92 : 0.66))"))
        #expect(deck.contains(".strokeBorder(.white.opacity(0.14)"))
        #expect(deck.contains("case .comfortable: AnyLayout(PlayerComfortableTransportLayout())"))
        #expect(deck.contains("case .compact: AnyLayout(PlayerCompactTransportLayout(allowsOneRow: !typeSize.isAccessibilitySize))"))
        #expect(deck.components(separatedBy: "dockLayout {").count == 2)
        #expect(deck.contains("leading.frame(width: PlayerChromeLayoutPolicy.inlineVolumeWidth"))
        #expect(transport.contains("leading: plan.volume == .tools ? nil : AnyView(playerVolumeControls(plan.volume))"))
    }

    @Test
    func topBarButtonsUseRaisedObsidianGlassOverBrightPassthrough() throws {
        let source = try playerViewSource()
        let buttonBody = try section(
            from: "private func topBarUtilityButton(",
            to: "// MARK: - Info Pills Row",
            in: source
        )

        #expect(buttonBody.contains(".background {\n                topBarUtilityButtonBackground(isActive: isActive)\n            }"))
        #expect(buttonBody.contains("private func topBarUtilityButtonBackground(isActive: Bool) -> some View"))
        #expect(buttonBody.contains("if isActive"))
        #expect(buttonBody.contains("VPColor.info.opacity(PlayerCinematicVisualPolicy.activeControlBorderOpacity)"))
        #expect(!buttonBody.contains("VPColor.accent.opacity(0.90)"))
        #expect(!buttonBody.contains("isShowingAudioPicker || availableAudioTrackCount > 1"))
        #expect(buttonBody.contains("Circle().fill(VPElevation.raised.material)"))
        #expect(buttonBody.contains("Circle().fill(Color.black.opacity(PlayerCinematicChromePolicy.topBarButtonObsidianScrimOpacity))"))
        #expect(buttonBody.contains("Circle().fill(VPColor.glassTintRaised)"))
        #expect(buttonBody.contains("Circle().fill(.ultraThinMaterial)"))
        #expect(!buttonBody.contains("Circle().fill(isActive ? VPColor.accent.opacity(0.30) : VPColor.glassTintRaised)"))
        #expect(!buttonBody.contains("Circle().fill(isActive ? AnyShapeStyle(.tint.opacity(0.34)) : AnyShapeStyle(.ultraThinMaterial))"))
    }

    @Test
    func compactPlayerControlsKeepFullHitTargetsWithoutGeometryLift() throws {
        let source = try playerViewSource()
        let titleBody = try section(
            from: "private var titleBar: some View {",
            to: "private var aspectRatioMenuItems: some View {",
            in: source
        )
        let topButtonBody = try section(
            from: "private func topBarUtilityButton(",
            to: "private func topBarUtilityButtonBackground(isActive: Bool) -> some View",
            in: source
        )
        let secondaryButtonBody = try section(
            from: "private func transportIconButton(",
            to: "// MARK: - Capability Warnings & Errors",
            in: source
        )

        #expect(topButtonBody.contains("width: resolvedTopBarButtonSize"))
        #expect(topButtonBody.contains("width: resolvedTopBarButtonHitTargetSize"))
        #expect(topButtonBody.contains(".contentShape(Circle())"))
        #expect(secondaryButtonBody.contains("width: resolvedSecondaryTransportButtonSize"))
        #expect(secondaryButtonBody.contains("width: resolvedSecondaryTransportButtonHitTargetSize"))
        #expect(secondaryButtonBody.contains(".contentShape(Circle())"))
        #expect(titleBody.contains(".hoverEffect(.highlight)"))
        #expect(!titleBody.contains(".hoverEffect(.lift)"))
        #expect(secondaryButtonBody.contains(".hoverEffect(.highlight)"))
        #expect(!secondaryButtonBody.contains(".hoverEffect(.lift)"))
    }

    @Test
    func playerChromeTextUsesReadableVisionScale() throws {
        let source = try playerViewSource()
        let titleBody = try section(
            from: "private var titleMetadataBlock: some View {",
            to: "private var titleMetadataItems: [String]",
            in: source
        )
        let infoPillsBody = try section(
            from: "private var infoPillsRow: some View {",
            to: "// MARK: - Transport Bar",
            in: source
        )
        // The optional chapter label was extracted into its own child (perf
        // isolation of the hot playback clock); its caption-scale font is pinned
        // on that struct now, while the title block forwards into it.
        let chapterLabelBody = try section(
            from: "private struct PlayerChapterTitleLabel: View {",
            to: "private struct PlayerSurfaceFeedbackOverlay: View {",
            in: source
        )

        #expect(titleBody.contains(".font(.title2.weight(.semibold))"))
        #expect(titleBody.contains("PlayerChapterTitleLabel(engine: engine, episodeInterval: episodeTransportInterval)"))
        #expect(chapterLabelBody.contains("PlayerChapterRail(chapters: engine.chapters, clock: clock).title(atSourceTime: engine.currentTime)"))
        // The chapter label reads at caption scale — readable on Vision Pro, but
        // not the too-small caption2 the readability guard forbids.
        #expect(chapterLabelBody.contains(".font(.caption.weight(.medium))"))
        #expect(!chapterLabelBody.contains(".font(.caption2.weight(.medium))"))
        #expect(infoPillsBody.contains(".font(.callout.weight(.semibold))"))
        #expect(infoPillsBody.contains("PlayerCinematicChromePolicy.quickActionPillMinHeight"))
        #expect(!infoPillsBody.contains(".font(.footnote.weight(.semibold))"))
        #expect(!infoPillsBody.contains(".font(.caption2.weight(.semibold))"))
    }

    @Test
    func playerFallbackWaitsForDetectedVideoFrameAndDoesNotDuplicateFailureMessaging() throws {
        let source = try playerViewSource()
        let fallbackBody = try section(
            from: "private var playerStageFallback: some View {",
            to: "private func playerStageBundledArtwork(",
            in: source
        )
        let ksRatioBody = try functionBody(
            named: "captureKSVideoRatioAndApplyGeometry",
            in: source
        )
        let fallbackPolicyBody = try functionBody(named: "shouldElevatePlayerStageFallback", in: try contents(of: "VPStudio/Views/Windows/Player/PlayerViewStatePolicy.swift"))

        #expect(source.contains("hasDetectedVideoFrame: hasProvenVideoFrameForStage"))
        #expect(source.contains("private var hasProvenVideoFrameForStage: Bool"))
        #expect(source.contains("PlayerViewStatePolicy.hasProvenVideoFrame("))
        #expect(source.contains("isAVPlayerSurfaceReadyForDisplay: isAVPlayerSurfaceReadyForDisplay"))
        // Whether a picture has been decoded is kept as its own flag, so the
        // per-frame timestamp doesn't redraw the player (PlayerDecodedFrameStamp;
        // behaviour in PlayerControlsIdleClockTests).
        #expect(source.contains("hasDecodedVideoFrame: hasDecodedVideoFrame"))
        #expect(source.contains("hasDetectedVideoRatio: detectedVideoRatio != nil"))
        #expect(source.contains("hasExhaustedVideoFrameDetection: didExhaustAVVideoRatioDetection || didExhaustKSVideoRatioRetry"))
        #expect(source.contains("hasRenderablePlayerSurface: hasRenderablePlayerSurface"))
        #expect(source.contains("private var hasRenderablePlayerSurface: Bool"))
        #expect(source.contains("didExhaustAVVideoRatioDetection = true"))
        #expect(source.contains("didExhaustKSVideoRatioRetry = true"))
        #expect(source.contains(".padding(.horizontal, PlayerCinematicChromePolicy.topBarHorizontalPadding)"))
        #expect(source.contains(".frame(maxWidth: resolvedTopBarMaxWidth)"))
        #expect(source.contains("PlayerCinematicChromePolicy.resolvedTopBarMaxWidth("))
        #expect(ksRatioBody.contains("#else"))
        #expect(ksRatioBody.contains("didExhaustKSVideoRatioRetry = true"))
        #expect(fallbackPolicyBody.contains("hasExhaustedVideoFrameDetection && playbackState == .playing"))
        #expect(fallbackBody.contains("isElevatedFallback: shouldElevatePlayerStageFallback"))
        #expect(fallbackBody.contains("isElevatedStageFallback: shouldElevatePlayerStageFallback"))
        #expect(fallbackBody.contains("PlayerArtworkPresentationPolicy.stageStatusBadgeIconName"))
        #expect(!fallbackBody.contains("exclamationmark.triangle.fill"))
    }

    @Test
    func subtitleOverlayUsesDockAwareBottomPadding() throws {
        let source = try playerViewSource()
        let subtitleBody = try section(
            from: "CompatibilityLoadedSubtitleOverlay(",
            to: "private var autoPlayNextOverlay: some View {",
            in: source
        )

        #expect(subtitleBody.contains("fillsVideoSurface: currentVideoGravity == .resizeAspectFill"))
        #expect(subtitleBody.contains("onChangeFontSize: applySubtitleFontSize, onTap: toggleControlsVisibility"))
        #expect(source.contains("private var isTransportDockVisible: Bool"))
        #expect(source.contains("PlayerViewStatePolicy.subtitleBottomPadding("))
        #expect(source.contains("subtitleFontSize: subtitleFontSize"))
    }

    @Test
    func autoplayPromptUsesCaptionSafeTopPlacementWithTheMeasuredDock() throws {
        let source = try playerViewSource()
        let promptBody = try section(
            from: "private var autoPlayNextOverlay: some View {",
            to: "private func autoPlayNextPrompt(",
            in: source
        )

        #expect(promptBody.contains(".padding(.top, placement.topInset)"))
        #expect(promptBody.contains("alignment: .topTrailing"))
        #expect(promptBody.contains("!windowedNextEpisodePlacement.isDetached"))
        #expect(promptBody.contains(".zIndex(PlayerCinematicChromePolicy.autoPlayPromptZIndex)"))
        #expect(!promptBody.contains(".padding(.bottom, 150)"))
        #expect(promptBody.contains("PlayerAutoPlayNextPromptStylePolicy.placement("))
        #expect(promptBody.contains("titleChromeHeight: measuredTopChromeHeight"))
        #expect(promptBody.contains("deckHeight: measuredTransportDeckHeight"))
        #expect(promptBody.contains("captionBottomInset: max(reservedDock, subtitleBottomPadding)"))
        #expect(promptBody.contains("subtitleFontSize: subtitleFontSize"))
    }

    @Test func pictureFirstRoutesUpNextToOneOwnedOrnament() throws {
        let source = try playerViewSource()
        let choices = try section(from: "private var autoPlayNextOverlay: some View {",
                                  to: "private var isTransportDockVisible:", in: source)
        #expect(choices.contains("!windowedNextEpisodeUsesDock, !windowedNextEpisodePlacement.isDetached"))
        #expect(choices.contains("windowedNextEpisodeOffer != nil && !windowedNextEpisodeUsesDock && windowedNextEpisodePlacement.isDetached"))
        #expect(choices.contains("scrubSourceRevision == revision"))
        #expect(choices.contains("windowedNextEpisodeUsesDock == isInTransportDock"))
        let dock = try section(from: "private var transportBar: some View {",
                               to: "private var playerTimeline:", in: source)
        #expect(dock.contains("if windowedNextEpisodeUsesDock, let next = windowedNextEpisodeOffer"))
        #expect(dock.contains("nowPlaying: header"))
        #expect(source.contains("showsDock: (showsTransportDeck || windowedNextEpisodeUsesDock)"))
        #expect(source.contains("if transportDockPlan.showsNextInRow, !windowedNextEpisodeUsesDock, let next = queuedNextEpisode"))
    }

    @Test
    func subtitleMutationOnlyRunsForTheActiveStream() {
        #expect(PlayerView.subtitleMutationShouldRun(requestedStreamID: "stream-1", currentStreamID: "stream-1"))
        #expect(!PlayerView.subtitleMutationShouldRun(requestedStreamID: "stream-1", currentStreamID: "stream-2"))
        #expect(!PlayerView.subtitleMutationShouldRun(requestedStreamID: "stream-1", currentStreamID: nil))

        let mutationID = UUID()
        #expect(
            PlayerView.subtitleMutationShouldRun(
                requestedStreamID: "stream-1",
                currentStreamID: "stream-1",
                requestedMutationID: mutationID,
                activeMutationID: mutationID
            )
        )
        #expect(
            !PlayerView.subtitleMutationShouldRun(
                requestedStreamID: "stream-1",
                currentStreamID: "stream-1",
                requestedMutationID: mutationID,
                activeMutationID: nil
            )
        )
        #expect(
            !PlayerView.subtitleMutationShouldRun(
                requestedStreamID: "stream-1",
                currentStreamID: "stream-2",
                requestedMutationID: mutationID,
                activeMutationID: mutationID
            )
        )

        #expect(
            PlayerView.automaticSubtitleMutationShouldRun(
                requestedStreamID: "stream-1",
                currentStreamID: "stream-1",
                requestedMutationID: mutationID,
                activeMutationID: mutationID,
                usesAutomaticSelection: true
            )
        )
        #expect(
            !PlayerView.automaticSubtitleMutationShouldRun(
                requestedStreamID: "stream-1",
                currentStreamID: "stream-1",
                requestedMutationID: mutationID,
                activeMutationID: mutationID,
                usesAutomaticSelection: false
            )
        )
    }

    @Test
    func viewLevelRefreshAndPreparationGuardsMatchUnderlyingPolicies() {
        let preparationID = UUID()

        #expect(PlayerView.audioTrackRefreshShouldRun(requestedStreamID: "stream-1", currentStreamID: "stream-1"))
        #expect(!PlayerView.audioTrackRefreshShouldRun(requestedStreamID: "stream-1", currentStreamID: "stream-9"))

        #expect(PlayerView.preparePlaybackShouldRun(
            requestedPreparationID: preparationID,
            activePreparationID: preparationID
        ))
        #expect(!PlayerView.preparePlaybackShouldRun(
            requestedPreparationID: preparationID,
            activePreparationID: UUID()
        ))
    }

    @Test
    func avMediaOptionRefreshForControlMenusIsTrackedAndStreamGuarded() throws {
        let source = try playerViewSource()
        let body = try functionBody(named: "refreshCurrentMediaTrackOptions", in: source)

        #expect(source.contains("@State private var avMediaOptionRefreshTask: Task<Void, Never>?"))
        #expect(body.contains("let streamID = currentStream.id"))
        #expect(body.contains("avMediaOptionRefreshTask?.cancel()"))
        #expect(body.contains("avMediaOptionRefreshTask = Task { @MainActor in"))
        #expect(body.contains("guard !Task.isCancelled,"))
        #expect(body.contains("Self.audioTrackRefreshShouldRun("))
        #expect(body.contains("requestedStreamID: streamID"))
        #expect(body.contains("currentStreamID: currentStream.id"))
        let stream = try requiredRange(of: "currentStreamID: currentStream.id", in: body)
        let refresh = try requiredRange(of: "await refreshAVMediaOptions(for: avPlayer, readsNewLanguageDefaults: true)", in: body)
        #expect(stream.upperBound < refresh.lowerBound)
        let reader = try functionBody(named: "refreshAVMediaOptions", in: source)
        let beforePublish = try section(from: "if readsNewLanguageDefaults,", to: "nativeTrackInventory.publish(read, player: player)", in: reader)
        let settings = try requiredRange(of: "await PlayerTitlePreferenceLoader.Snapshot.read(key: nil, settings: appState.settingsManager)", in: beforePublish)
        #expect(beforePublish[settings.upperBound...].contains("guard ownsRead() else { return }"))
        #expect(!body.contains("Task { await refreshAVMediaOptions(for: avPlayer) }"))
    }

    @Test
    func avMediaOptionRefreshPublishesBothCurrentItemGroupsAfterAwaitingMetadata() throws {
        let body = try functionBody(named: "refreshAVMediaOptions", in: try playerViewSource())

        #expect(body.contains("guard !Task.isCancelled, isCurrentAVPlayer(player) else { return }"))
        #expect(body.contains("nativeTrackInventory.owns(read, player: player)"))
        let audioLoad = try requiredRange(of: "await item.asset.loadMediaSelectionGroup(for: .audible)", in: body)
        let subtitleLoad = try requiredRange(of: "await item.asset.loadMediaSelectionGroup(for: .legible)", in: body)
        let boundedSubtitleRead = try requiredRange(of: "let subtitles = await boundedAVTrackOptions", in: body)
        let publish = try requiredRange(of: "guard nativeTrackInventory.publish(read, player: player)", in: body)
        #expect(audioLoad.lowerBound < subtitleLoad.lowerBound)
        #expect(subtitleLoad.lowerBound < boundedSubtitleRead.lowerBound)
        #expect(boundedSubtitleRead.lowerBound < publish.lowerBound)
        #expect(body[boundedSubtitleRead.upperBound..<publish.lowerBound].contains("guard ownsRead() else { return }"))
        let beforePublish = body[..<publish.lowerBound]
        #expect(!beforePublish.contains("selectedAVAudioID = audioSelection.id"))
        #expect(!beforePublish.contains("engine.subtitlesEnabled = true"))
        let supplementalRead = try requiredRange(of: "if avAudioAvailability == .notSelectable", in: body)
        let transaction = body[publish.upperBound..<supplementalRead.lowerBound]
        #expect(!transaction.contains("await "))
        #expect(transaction.contains("selectedAVAudioID = audioSelection.id"))
        #expect(transaction.contains("selectedAVSubtitleID = subtitleSelection.id"))
        #expect(transaction.contains("let usesLanguageFallback = subtitleSelectionMode == .automaticPreferred"))
        #expect(transaction.contains("allowsPreferredAutoSelection: usesLanguageFallback"))
        let supplemental = body[supplementalRead.lowerBound...]
        #expect(supplemental.contains("await asset.loadTracks(withMediaType: .audio), ownsRead()"))
    }
}

@Suite("Player View Contract Coverage - Auto-Play Next")
struct PlayerViewAutoplayContractCoverageTests {
    @Test func aWindowedUpNextSourceFailureDoesNotClosePlayback() throws {
        let view = try playerViewSource()
        let choose = try functionBody(named: "chooseNextEpisodeSources", in: view)
        #expect(choose.contains("isWindowedNextSourceRecoverySurface"))
        #expect(choose.contains("presentEpisodeBrowser(sourceRecoveryTarget: next)"))
        #expect(!choose.contains("requestEpisodeSourceSelection("))
        #expect(!choose.contains("closePlayer("))
        let show = try functionBody(named: "presentEpisodeBrowser", in: view)
        #expect(show.contains("if sourceRecoveryTarget == nil { cancelAutoPlayNextCountdown() }"))
        let page = try functionBody(named: "windowedNextSourceRecoverySheet", in: view)
        #expect(page.contains("PlayerEpisodeSourcesView("))
        #expect(page.contains("playsInAppleExpandedView: false"))
        #expect(page.contains("choice: includesProgress ? .resume : .startOver"))
        #expect(page.contains("ownsPage: { ownsWindowedNextSourceRecovery(recovery) }"))
        #expect(!page.contains("closePlayer("))
        let own = try functionBody(named: "ownsWindowedNextSourceRecovery", in: view)
        #expect(own.contains("episodeBrowserRecovery == recovery"))
        #expect(own.contains("queuedNextEpisode == recovery.target"))
        #expect(own.contains("trackSourceRevision == recovery.sourceRevision"))
        #expect(own.contains("guestModeEnabled == recovery.isGuest"))
    }

    @Test func nativeUpNextRecoveryReturnsToTheSamePlayerWindow() throws {
        let view = try playerViewSource()
        let recover = try functionBody(named: "recoverNextEpisode", in: view)
        #expect(recover.contains("returnToWindowForNextEpisode(next, isCurrentAction: { nextEpisodeRecoveryAction == action }"))
        let transition = try functionBody(named: "returnToWindowForNextEpisode", in: view)
        #expect(transition.contains("PlayerNextEpisodeWindowRecovery.perform(ownsRequest: ownsRequest"))
        #expect(transition.contains("collapse: { await nativeApplePlayer.dismiss() }"))
        #expect(transition.contains("await immersiveDismissTask?.value"))
        #expect(transition.contains("isWindowed: { isWindowedNextSourceRecoverySurface }, open: openInWindow"))
        #expect(transition.contains("trackSourceRevision == revision"))
        #expect(transition.contains("activeEpisodeId == episodeID && playbackScope == scope"))
        #expect(transition.contains("appState.dataMutationGeneration == generation && guestModeEnabled == guest"))
        #expect(transition.contains("queuedNextEpisode == next && isCurrentAction()"))
        #expect(transition.contains("nativeApplePlayer.expandedCaptionPresentationID == presentationID"))
        #expect(!recover.contains("closePlayer("))
        #expect(!recover.contains("requestEpisodeSourceSelection("))
        #expect(!transition.contains("closePlayer("))
        #expect(!transition.contains("requestEpisodeSourceSelection("))
        let contextual = try contents(of: "VPStudio/Views/Windows/Player/NativeAppleContextualActions.swift")
        #expect(contextual.contains("action(recovery.returnToWindowTitle"))
    }

    @Test func contextualDownloadedVersionsUseTheOwnedReturnWithoutSelectingAFile() throws {
        let view = try playerViewSource()
        #expect(view.contains("onChooseDownloadVersion: { chooseNextDownloadVersionFromExpanded($0) }"))
        let choose = try functionBody(named: "chooseNextDownloadVersionFromExpanded", in: view)
        #expect(choose.contains("expandedEpisodeBrowserContext != nil"))
        #expect(choose.contains("nativeNextEpisodeAction?.downloadVersionChoice == next"))
        #expect(choose.contains("returnToWindowForNextEpisode(next, isCurrentAction:"))
        #expect(choose.contains("presentEpisodeBrowser(downloadVersionTarget: next)"))
        #expect(!choose.contains("playNextEpisodeNow()"))
        #expect(!choose.contains("closePlayer("))
    }

    @Test func choosingBeginningFromAResumeErrorDoesNotOpenAVersion() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerEpisodesSheet.swift")
        let chooser = try section(from: "struct PlayerEpisodeSourcesView: View {",
            to: "struct PlayerEpisodeSourceStartOptions: View {", in: source)
        #expect(chooser.contains("PlayerEpisodeSourceAdmissionNotice(error: admissionError"))
        #expect(chooser.contains("admissionError.offersManualRestart ? { useBeginningAfterResumeRefusal() } : nil"))
        let choice = try functionBody(named: "useBeginningAfterResumeRefusal", in: chooser)
        #expect(choice.contains("ownsPage(), !isOpening"))
        #expect(choice.contains("admissionError?.offersManualRestart == true"))
        #expect(choice.contains("startsFromBeginning = true"))
        #expect(choice.contains("admissionError = nil"))
        #expect(!choice.contains("play("))
        #expect(!choice.contains("onSelect("))
    }

    @Test func expandedNextSourceRecoveryRespectsTheSuccessorsSavedPosition() throws {
        let view = try playerViewSource()
        let browser = try functionBody(named: "expandedEpisodeBrowserView", in: view)
        let chooser = try requiredRange(of: "PlayerEpisodeSourcesView(", in: browser)
        let chooserArguments = browser[chooser.upperBound...].prefix(while: { $0 != "}" })
        #expect(browser[..<chooser.lowerBound].contains("let includesProgress = playbackScope.tracksLocalViewing && !guestModeEnabled"))
        #expect(chooserArguments.contains("choice: includesProgress ? .resume : .startOver"))
        #expect(chooserArguments.contains("includesProgress: includesProgress"))
        #expect(chooserArguments.contains("playsInAppleExpandedView: true"))
    }

    @Test func aManualSourceChecksResumeBeforeRetiringTheCurrentEpisode() throws {
        let view = try playerViewSource()
        let select = try functionBody(named: "playBrowserEpisode", in: view)
        let manual = try requiredRange(of: "try await presentation.admitManualSource(", in: select)
        let adoption = try requiredRange(of: "adoptCheckedEpisodeTransition(target,", in: select)
        let checks = select[manual.upperBound..<adoption.lowerBound]
        #expect(checks.contains("resume = try await appState.confirmManualEpisodeResume("))
        #expect(checks.contains("requiresSavedPosition: requiresSavedPosition"))
        #expect(checks.contains("let startChoice: PlayerResumeChoice = resume == nil ? .startOver : choice"))
        #expect(checks.contains("guard ownsSelection() else { throw CancellationError() }"))
    }

    @Test
    func autoplayCountdownTaskPresentsPromptBeforeResolvingNextEpisode() throws {
        let source = try playerViewSource()
        let body = try functionBody(named: "scheduleAutoPlayNextCountdownIfNeeded", in: source)

        #expect(containsIgnoringWhitespace(
            body,
            """
            let state = autoPlayNextPromptState
            guard PlayerAutoplayNextPolicy.shouldScheduleCountdown(state: state) else { return }
            automaticNextPromptWasScheduled = true
            applyAutoPlayNextPromptState(PlayerAutoplayNextPolicy.stateAfterSchedulingCountdown(from: state))
            autoPlayNextCountdownTask?.cancel()
            autoPlayNextCountdownTask = Task { @MainActor in
            """
        ))
        #expect(body.contains("settingsManager.allowsAutomaticEpisodeAdvance("))
        #expect(body.contains("scope: playbackScope"))
        #expect(body.contains("PlayerAutoplayNextPolicy.stateAfterCountdownUnavailable(from: autoPlayNextPromptState)"))
        #expect(body.contains("PlayerAutoplayNextPolicy.stateAfterPresentingCountdown(from: autoPlayNextPromptState)"))
        #expect(body.contains("var clock = PlayerAutoplayNextPolicy.CountdownClock()"))
        #expect(body.contains("let isHeld = isAutomaticNextCountdownHeld"))
        #expect(body.contains("clock.update(currentTime: engine.currentTime,"))
        #expect(body.contains("duration: installedEpisodeInterval?.upperBound ?? engine.duration,"))
        #expect(body.contains("rate: engine.playbackRate, isEnded: isEnded, elapsedAtEnd: elapsedAtEnd"))
        #expect(body.contains("completion == engine.playbackCompletionRevision && position == foregroundPositionRevision"))
        #expect(body.contains("autoPlayNextCountdownRemaining = clock.remainingSeconds"))
        #expect(body.contains("if clock.remainingSeconds == 0 {\n                        autoPlayNextCountdownTask = nil\n                        startAutoPlayNextResolution(isUserInitiated: false)"))
        #expect(body.contains("autoPlayNextCountdownEnabled = autoPlayNext && !queuedNextEpisode.needsDownloadChoice"))
        #expect(body.contains("guard autoPlayNextCountdownEnabled else {"))
        let start = try functionBody(named: "startAutoPlayNextResolution", in: source)
        #expect(start.contains("guard queuedNextEpisode?.needsDownloadChoice != true else { return }"))
        let choose = try functionBody(named: "presentNextDownloadedVersions", in: source)
        #expect(choose.contains("queuedNextEpisode == next"))
        #expect(choose.contains("presentExpandedEpisodeBrowser(.downloadVersions(next))"))
        #expect(choose.contains("presentRoomEpisodeBrowser(downloadVersionTarget: next"))
        #expect(choose.contains("presentEpisodeBrowser(downloadVersionTarget: next)"))
    }

    @Test
    func autoplayResolutionSearchesFreshSourcesAndRetainsSuccessorState() throws {
        let source = try playerViewSource()
        let body = try functionBody(named: "autoPlayNextEpisodeIfPossible", in: source)
        let adoption = try functionBody(named: "adoptEpisodeTransition", in: source)

        #expect(body.contains("let (stream, resume) = try await appState.continueQueuedPlayerEpisode("))
        #expect(body.contains("onOpeningChoices: { openingChoices = $0 }"))
        #expect(body.contains("openingChoices: openingChoices,"))
        let checkpoint = try functionBody(named: "persistCurrentWatchProgress", in: source)
        #expect(checkpoint.contains("if let next, hasPlayedOnce, !isScrubbing, !hasUnsettledSeekForAutomaticNext {"))
        #expect(checkpoint.contains("PlayerWatchProgressPolicy.recordAdvance(&snapshot, from: activeChapterEpisodeCoordinate,"))
        #expect(checkpoint.contains("inCredits: engine.isInAuthoredCredits(at: snapshot.progress)"))
        #expect(!checkpoint.contains("engine.activeSkipMarker?.kind"))
        #expect(adoption.contains("resetSubtitleStateForStreamTransition(retainingLoadedTracks: false,"))
        #expect(adoption.contains("activeEpisodeId = episode.episodeId"))
        #expect(!adoption.contains("activeMediaTitle = episode.title"))
        #expect(body.contains("guard acceptsNextEpisodeResolution(requestID: requestID, sourceID: sourceID) else { return }"))
        #expect(body.contains("guard PlayerStreamURLPolicy.isLaunchable(stream) else {"))
        #expect(body.contains("adoptCheckedEpisodeTransition(nextEpisode, stream: stream,"))
        #expect(body.contains("resumeChoice: resume == nil ? .startOver : .resume, resume: resume,"))
        #expect(body.contains("presentation: presentation, verifiesLocalResume: true, ownsSelection:"))
        #expect(body.contains("guard await stillAllowsAdvance() else { throw CancellationError() }"))
        #expect(body.contains("presentation.owns(episodeContinuationPresentation)"))
        #expect(adoption.contains("startPlaybackPreparation(for: stream, keepsExpandedAVPlayer: presentation.retainsAVPlayer,"))
        #expect(adoption.contains("queuedNextEpisode = nil"))
        #expect(adoption.contains("pendingNextEpisodeLookup = serverAdvance == nil\n            ? EpisodePlaybackCoordinate"))
        #expect(adoption.contains("streamQueue = [stream]"))
        #expect(adoption.contains("currentStream = stream"))

        let resolveRange = try requiredRange(
            of: "let (stream, resume) = try await appState.continueQueuedPlayerEpisode(",
            in: body
        )
        let adoptionRange = try requiredRange(of: "adoptCheckedEpisodeTransition(nextEpisode", in: body)
        let watchProgressRange = try requiredRange(of: "persistCurrentWatchProgress(advancingTo: episode)", in: adoption)
        let episodeChangeRange = try requiredRange(of: "activeEpisodeId = episode.episodeId", in: adoption)
        let subtitleResetRange = try requiredRange(of: "resetSubtitleStateForStreamTransition(retainingLoadedTracks: false,", in: adoption)
        let queueClearRange = try requiredRange(of: "queuedNextEpisode = nil", in: adoption)
        let currentStreamRange = try requiredRange(of: "currentStream = stream", in: adoption)

        #expect(resolveRange.lowerBound < adoptionRange.lowerBound)
        #expect(watchProgressRange.lowerBound < episodeChangeRange.lowerBound)
        #expect(watchProgressRange.lowerBound < subtitleResetRange.lowerBound)
        #expect(subtitleResetRange.lowerBound < queueClearRange.lowerBound)
        #expect(queueClearRange.lowerBound < currentStreamRange.lowerBound)
    }

    @Test
    func pendingCatalogResultsMustMatchTheLiveEpisodeAndNeverReopenPlayback() throws {
        let source = try playerViewSource()
        let body = try functionBody(named: "loadFollowingEpisode", in: source)
        #expect(source.contains(".task(id: nextEpisodeLookupKey)"))
        #expect(body.contains("try await appState.successorForPlayingEpisode"))
        #expect(body.contains("!Task.isCancelled, acceptsPlayerLifecycleCallbacks, nextEpisodeLookupKey == key"))
        #expect(body.contains("retainPlayerEpisodeSuccessor(sessionID: sessionID, episodeID: key.episodeID"))
        #expect(body.contains("queuedNextEpisode = next"))
        #expect(body.contains("engine.hasPlaybackEnded"))
        #expect(!body.contains("startPlaybackPreparation"))
        #expect(!body.contains("continuePlayerEpisode"))
    }

    @Test
    func episodeBrowsingDoesNotCommitUntilAnOwnedUncancelledSourceIsAccepted() throws {
        let source = try playerViewSource()
        let present = try functionBody(named: "presentEpisodeBrowser", in: source)
        let window = try functionBody(named: "playSelectedEpisode", in: source)
        let room = try functionBody(named: "presentRoomEpisodeBrowser", in: source)
        let select = try functionBody(named: "playBrowserEpisode", in: source)
        let adoption = try functionBody(named: "adoptEpisodeTransition", in: source)
        #expect(present.contains("cancelAutoPlayNextCountdown()"))
        #expect(present.contains("episodeBrowserOwnerSourceID = currentStream.id"))
        #expect(!present.contains("currentStream ="))
        #expect(!present.contains("recordViewingPosition"))
        #expect(select.contains("try Task.checkCancellation()"))
        #expect(select.contains("episodeSelectionID == id && ownsBrowser() && acceptsPlayerLifecycleCallbacks"))
        #expect(select.contains("presentation.owns(episodeContinuationPresentation)"))
        #expect(window.contains("episodeBrowserOwnerSourceID == currentStream.id"))
        #expect(window.contains("activeEpisodeId == initialEpisode && episodeBrowserModel === model"))
        #expect(room.contains("activeEpisodeId == episodeID && !isShowingEpisodeBrowser"))
        #expect(room.contains("guestModeEnabled == initialGuestMode && playbackScope == scope"))
        #expect(room.contains("engine.immersiveTrackPicker.ownsEpisodeBrowser(accessID)"))
        #expect(room.contains("try await playBrowserEpisode("))
        let cancellation = try requiredRange(of: "try Task.checkCancellation()", in: select)
        let validation = try requiredRange(of: "guard playbackScope.admits(stream), PlayerStreamURLPolicy.isLaunchable(stream)", in: select)
        let manual = try requiredRange(of: "try await presentation.admitManualSource(stream, ownsSelection: ownsSelection)", in: select)
        let native = try requiredRange(of: "try presentation.validateSource(stream)", in: select)
        let commit = try requiredRange(of: "adoptCheckedEpisodeTransition(target, stream: stream, resumeChoice: startChoice, resume: resume,", in: select)
        #expect(cancellation.lowerBound < validation.lowerBound && validation.lowerBound < native.lowerBound)
        #expect(native.lowerBound < commit.lowerBound)
        #expect(validation.lowerBound < manual.lowerBound && manual.lowerBound < commit.lowerBound)
        #expect(select[manual.upperBound..<commit.lowerBound].contains("await appState.confirmEmbeddedPlayback(stream, ownsLaunch: ownsSelection)"))
        #expect(select[manual.upperBound..<commit.lowerBound].contains("guard ownsSelection() else { throw CancellationError() }"))
        #expect(containsIgnoringWhitespace(adoption, "retainContinuedPlayerEpisode(sessionID: sessionID, episode: episode, stream: stream, resume: resume, openingChoices: openingChoices)"))
        let catalog = try requiredRange(of: "case .catalog(let shownHistory):", in: select)
        #expect(!select[..<catalog.lowerBound].contains("onOpeningChoices:"))
        #expect(select[catalog.upperBound..<commit.lowerBound].contains("onOpeningChoices: { openingChoices = $0 }"))
        #expect(select[commit.upperBound...].contains("openingChoices: openingChoices,"))
        #expect(select.contains("(stream, resume) = try await appState.resolveCatalogPlayerEpisode("))
        #expect(select.contains("includesProgress == model.includesProgress"))
        #expect(select.contains("case .catalog(let shownHistory):"))
        #expect(select.contains("shownHistory: includesProgress ? shownHistory : nil"))
        #expect(!select.contains("model.watchStates[episode.id]"))
        #expect(select.contains("choice: includesProgress ? choice : .startOver"))
        #expect(select.contains("let startChoice: PlayerResumeChoice = resume == nil ? .startOver : choice"))
        #expect(select.contains("case .download(let playback):"))
        #expect(select.contains("let handoff = playback.resume"))
        #expect(select.contains("handoff.position(for: stream, episodeID: target.episodeId) != nil"))
        #expect(select.contains("resume = handoff"))
        #expect(select.contains("verifiesLocalResume: choice == .resume"))
        #expect(adoption.contains("continuedEpisodeResume = resume"))
        let initialResume = try functionBody(named: "resolveInitialResumeTarget", in: source)
        let admittedResume = try requiredRange(of: "continuedEpisodeResume?.position(for: currentStream, episodeID: activeEpisodeId)", in: initialResume)
        let historyFallback = try requiredRange(of: "await loadResumeHistory()", in: initialResume)
        #expect(admittedResume.lowerBound < historyFallback.lowerBound)
        #expect(adoption.contains("titlePlaybackChoices.forEpisodeContinuation"))
        #expect(adoption.contains("= resumeChoice"))
        let sheetPath = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("VPStudio/Views/Windows/Player/PlayerEpisodesSheet.swift")
        let sheet = try String(contentsOf: sheetPath, encoding: .utf8)
        let catalogSelection = try functionBody(named: "select", in: sheet)
        #expect(catalogSelection.contains("catch ContinueWatchingResumeError.checkpointChanged"))
        #expect(catalogSelection.contains("await model.refreshHistory()"))
        #expect(!catalogSelection.contains("await model.selectSeason"))
        #expect(sheet.contains("try await onSelect(episode, choice, .download(playback))"))
        let downloads = try String(contentsOf: sheetPath.deletingLastPathComponent()
            .appendingPathComponent("PlayerSavedEpisodesView.swift"), encoding: .utf8)
        #expect(downloads.contains("let playback = try await appState.openPlayerSavedEpisode(file"))
        #expect(downloads.contains("try await onSelect(file.episode, choice, playback)"))
        #expect(sheet.contains("DetailTorrentsSection(viewModel: model"))
        let resolveRow = try requiredRange(of: "await model.resolveManualPlaybackSource(torrent: torrent, intent: action.intent,", in: sheet)
        let rowResolution = String(sheet[resolveRow.upperBound...])
        let rowCancellation = try requiredRange(of: "guard ownsOpening() else { return }", in: rowResolution)
        let rowCommit = try requiredRange(
            of: "try await onSelect(episode, requestedStart, .stream(stream, requiresSavedPosition: requiresSavedPosition))",
            in: rowResolution)
        #expect(rowCancellation.lowerBound < rowCommit.lowerBound)
        let readyPreference = try requiredRange(
            of: "preferringReadyFile: requestedStart == .startOver ? model.torrentSearch.readyFilePreference() : nil",
            in: rowResolution)
        #expect(readyPreference.lowerBound < rowCancellation.lowerBound)
        #expect(rowResolution.contains("openingError = PlayerEpisodeContinuationError.readyLinkTimedOut.errorDescription"))
        let capturedStart = try requiredRange(of: "let requestedStart: PlayerResumeChoice = usesSavedPosition ? .resume : .startOver", in: sheet)
        #expect(capturedStart.lowerBound < resolveRow.lowerBound)
        #expect(sheet.contains("!Task.isCancelled && playRequestID == request && ownsPage()"))
        #expect(sheet.contains("if playRequestID == request {"))
        #expect(sheet.contains("if isOpening { cancelOpening() }"))
        #expect(sheet.contains("EpisodeSeasonNavigator(seasons: model.seasons, selectedNumber: model.selectedSeason,"))
        #expect(sheet.contains("Button(\"Sources\", action: onSources)"))
        #expect(sheet.contains("onSources: { openSources(episode, choice: PlayerEpisodeBrowserModel.playbackChoice(history), shownHistory: history) }"))
        let openEpisodeSources = try functionBody(named: "openSources", in: sheet)
        #expect(openEpisodeSources.contains("guard canUseCatalogPlayback, model.canChooseCatalogEpisode(episode)"))
        let setEpisode = try requiredRange(of: "sourceEpisode = episode; sourceChoice = choice", in: openEpisodeSources)
        let captureResume = try requiredRange(
            of: "sourceRequiresSavedPosition = PlayerEpisodeBrowserModel.offersRestart(shownHistory)", in: openEpisodeSources)
        let presentSources = try requiredRange(of: "showsSources = true", in: openEpisodeSources)
        #expect(setEpisode.lowerBound < captureResume.lowerBound && captureResume.lowerBound < presentSources.lowerBound)
        #expect(!sheet.contains("Menu {") && !sheet.contains("Picker(\"Season\""))
        #expect(sheet.contains("selectionTask?.cancel()"))
        #expect(sheet.contains("cancelOpening(); model?.cancelInFlightWork()"))
        #expect(sheet.contains("playRequestID = nil\n        playTask?.cancel()"))
        #expect(!sheet.contains("selectEpisode(episode)"))
    }

    @Test func expandedEpisodePreflightUsesDestinationClockAndChecksTheBookmarkBeforeAdopting() throws {
        let source = try playerViewSource()
        let server = try functionBody(named: "acceptServerNext", in: source)
        let checked = try functionBody(named: "adoptCheckedEpisodeTransition", in: source)
        let adoption = try functionBody(named: "adoptEpisodeTransition", in: source)
        #expect(server.contains("try await adoptCheckedEpisodeTransition(.init(episode: next.episode)"))
        #expect(server.contains("serverAdvance: advance"))
        let stage = try requiredRange(of: "prepareExpandedCandidate(stream, at: start ?? 0, episodeID: episode.episodeId,", in: checked)
        #expect(checked.contains("episodeCoordinate: coordinate)"))
        let serverBookmark = try requiredRange(of: "try await appState.yawfStreamClient.confirmServerPlayingAdvance(serverAdvance)", in: checked)
        let localBookmark = try requiredRange(of: "latest?.position(for: stream, episodeID: episode.episodeId) == localPosition", in: checked)
        let commit = try requiredRange(of: "try adopt(prepared)", in: checked)
        #expect(stage.lowerBound < serverBookmark.lowerBound && serverBookmark.lowerBound < commit.lowerBound)
        #expect(stage.lowerBound < localBookmark.lowerBound && localBookmark.lowerBound < commit.lowerBound)
        #expect(checked.contains("let start = serverPosition ?? localPosition"))
        let landing = try requiredRange(of: "validateExpandedEpisodeLanding(prepared)", in: checked)
        #expect(localBookmark.lowerBound < landing.lowerBound && landing.lowerBound < commit.lowerBound)
        #expect(!checked.contains("sourceSwitchHandoff"))
        #expect(adoption.contains("preservesOutgoingNativeSelection: stagedExpandedCandidate != nil"))
        #expect(adoption.contains("stagedExpandedCandidate: stagedExpandedCandidate"))
    }

    @Test func expandedEpisodeSeekUsesTheReadyCandidateAndItsExistingDeadlineWithoutStartingTransport() throws {
        let player = try playerViewSource()
        let prepare = try functionBody(named: "prepareExpandedCandidate", in: player)
        #expect(prepare.contains("checkExpandedCandidate(prepared, stream: stream, resumeAt: position)"))
        #expect(prepare.contains("await AVPlayerEngine.discardPreparedSession(prepared)"))
        #expect(prepare.contains("episodeStart: authoredStart"))
        let engine = try contents(of: "VPStudio/Services/Player/Engines/AVPlayerEngine.swift")
        let check = try functionBody(named: "checkExpandedCandidate", in: engine)
        let ready = try requiredRange(of: "player.currentItem === item, item.status == .readyToPlay", in: check)
        let zero = try requiredRange(of: "guard let position, position != 0 else { return landing }", in: check)
        let seek = try requiredRange(of: "AVPlayerSeekRequest(player: player, to: position)", in: check)
        #expect(ready.lowerBound < zero.lowerBound && zero.lowerBound < seek.lowerBound)
        #expect(check.contains("await seek.wait(until: deadline)"))
        #expect(check.contains("guard player.currentItem === item else { return nil }"))
        #expect(!check.contains("player.play("))
        let validate = try functionBody(named: "validateExpandedEpisodeLanding", in: engine)
        #expect(validate.contains("prepared.avPlayer?.currentItem === landing.item"))
        #expect(validate.contains("pausedLandingAt: landing.position"))
        let pausedClock = try functionBody(named: "expandedPausedClock", in: engine)
        #expect(pausedClock.contains("player.rate == 0, player.timeControlStatus == .paused"))
    }

    @Test func bothExpandedVersionPickersProveThePausedLandingBeforeSwitching() throws {
        let source = try playerViewSource()
        for (entry, name) in [("selectExpandedSource", "live"), ("acceptInSessionReadySource", "stream")] {
            let choice = try functionBody(named: entry, in: source)
            let capture = try requiredRange(of: "SourceStart(sourceSwitchHandoff(to: \(name).id))", in: choice)
            let prepare = try requiredRange(of: "prepareExpandedCandidate(\(name), at: start.pausedPosition)", in: choice)
            let validate = try requiredRange(of: "validateExpandedCandidateCommit(\(name == "live" ? "destination" : "stream"), prepared: prepared, start: start, position: position)", in: choice)
            let commit = try requiredRange(of: name == "live" ? "switchToStream(destination" : "try accept(prepared, ownsCommit: ownsChoice)", in: choice)
            if name == "stream" {
                let accept = try functionBody(named: "accept", in: choice)
                let owner = try requiredRange(of: "guard !Task.isCancelled, ownsCommit() else { throw CancellationError() }", in: accept)
                let change = try requiredRange(of: "switchToStream(stream, keepsExpandedAVPlayer: isExpanded", in: accept)
                #expect(owner.lowerBound < change.lowerBound)
                #expect(accept.contains("stagedExpandedCandidate: prepared"))
            }
            #expect(capture.lowerBound < prepare.lowerBound && prepare.lowerBound < validate.lowerBound)
            #expect(validate.lowerBound < commit.lowerBound)
            #expect(choice.contains("discard: AVPlayerEngine.discardPreparedSession"))
        }
        let validate = try functionBody(named: "validateExpandedCandidateCommit", in: source)
        let current = try requiredRange(of: "let handoff = sourceSwitchHandoff(to: stream.id)", in: validate)
        let proof = try requiredRange(of: "try position.validate(current: expandedSourcePosition)", in: validate)
        let compare = try requiredRange(of: "try start.validate(current: handoff)", in: validate)
        let check = try requiredRange(of: "validateExpandedStart(prepared, position: handoff?.position, pausedLandingAt: start.pausedPosition)", in: validate)
        #expect(current.lowerBound < proof.lowerBound && proof.lowerBound < compare.lowerBound && compare.lowerBound < check.lowerBound)
        let prepare = try functionBody(named: "prepareExpandedCandidate", in: source)
        #expect(prepare.contains("sourceTime: position ?? sourceSwitchHandoff(to: stream.id)?.position ?? 0"))
        let engine = try contents(of: "VPStudio/Services/Player/Engines/AVPlayerEngine.swift")
        let landing = try functionBody(named: "validateExpandedStart", in: engine)
        #expect(landing.contains("validateResumeLanding(at: pausedLandingAt, pausedTime: expandedPausedClock(for: player))"))
    }
}

@Suite("Player View Contract Coverage - Track Menus")
struct PlayerViewTrackMenuContractCoverageTests {
    @Test
    func lockActionRemainsAvailableInPlaybackOptions() throws {
        let source = try playerViewSource()
        let options = try section(
            from: "Section(\"Player\") {",
            to: "// Stream quality picker",
            in: source
        )
        #expect(options.contains("lockPlaybackControls()"))
        #expect(options.contains("Label(\"Lock Controls\", systemImage: \"lock\")"))
        #expect(options.contains(".disabled(!canLockControls)"))
    }

    @Test
    func hideTransitionUsesFadeOutDuration() throws {
        let body = try functionBody(named: "toggleControlsVisibility", in: try playerViewSource())

        #expect(body.contains("performOptionalAnimation(.easeInOut(duration: PlayerControlVisibilityPolicy.fadeOutDuration))"))
        #expect(body.contains("isShowingControls = false"))
        #expect(body.contains("isShowingControls = true"))
    }

    @Test
    func controlsLockHelperActuallyCancelsOrSchedulesAutoHide() throws {
        let source = try playerViewSource()
        let body = try functionBody(named: "lockPlaybackControls", in: source)

        #expect(body.contains("guard !isControlsLocked, canLockControls else { return }"))
        #expect(body.contains("controlsHideTask?.cancel()"))
        #expect(body.contains("controlsHideTask = nil"))
        #expect(body.contains("isControlsLocked = true"))
        #expect(body.contains("isShowingControls = false"))
        let unlock = try functionBody(named: "unlockControlsIfNeeded", in: source)
        #expect(unlock.contains("isControlsLocked = false"))
        #expect(unlock.contains("isShowingControls = true"))
        #expect(unlock.contains("scheduleControlsHide()"))
    }

    @Test
    func controlSheetsHideConflictingPlayerChromeAndRestoreItAfterDismissal() throws {
        let source = try playerViewSource()
        let prepareBody = try functionBody(named: "prepareForControlSheetPresentation", in: source)
        let visibilityBody = try functionBody(named: "handleControlModalVisibilityChange", in: source)

        #expect(source.contains("@State private var isControlSheetPresentationActive = false"))
        #expect(source.contains("@State private var restoresControlsAfterControlSheet = false"))
        #expect(prepareBody.contains("restoresControlsAfterControlSheet = isShowingControls"))
        #expect(prepareBody.contains("isShowingControls = false"))
        #expect(visibilityBody.contains("guard !isControlSheetPresented else { return }"))
        #expect(visibilityBody.contains("isShowingControls = true"))
        #expect(visibilityBody.contains("scheduleControlsHide()"))
    }

    @Test
    func closePlayerDismissesPresentedControlModalBeforePlaybackTeardown() throws {
        let source = try playerViewSource()
        let closeBody = try functionBody(named: "closePlayer", in: source)
        let dismissBody = try functionBody(named: "dismissPresentedControlModalForCloseRequest", in: source)

        let modalDismissRange = try requiredRange(of: "dismissPresentedControlModalForCloseRequest(", in: closeBody)
        let closeGuardRange = try requiredRange(of: "guard !didInitiateClose else", in: closeBody)
        #expect(modalDismissRange.lowerBound < closeGuardRange.lowerBound)
        #expect(containsIgnoringWhitespace(
            closeBody,
            """
            dismissPresentedControlModalForCloseRequest(
                requiresImmediatePlayerClose: requiresImmediateClose
            )
            """
        ))
        #expect(dismissBody.contains("PlayerViewPolicy.closeRequestAction("))
        #expect(dismissBody.contains("guard action == .dismissControlModal else { return false }"))
        #expect(dismissBody.contains("closeSubtitlePicker()"))
        #expect(dismissBody.contains("isShowingAudioPicker = false"))
        #expect(dismissBody.contains("isShowingEnvironmentPicker = false"))
        #expect(dismissBody.contains("isShowingCinemaSettings = false"))
        #expect(dismissBody.contains("environmentMenuActionTask?.cancel()"))
        #expect(dismissBody.contains("environmentMenuActionID = nil"))
        #expect(dismissBody.contains("return true"))

        let resetBody = try functionBody(named: "resetTransientPlayerUIForClose", in: source)
        #expect(resetBody.contains("closeSubtitlePicker()"))
        #expect(resetBody.contains("isShowingAudioPicker = false"))
        #expect(resetBody.contains("isShowingEnvironmentPicker = false"))
        #expect(resetBody.contains("isShowingCinemaSettings = false"))
        #expect(resetBody.contains("isShowingAutoPlayNextPrompt = false"))
        #expect(resetBody.contains("transientPlayerMessageTask?.cancel()"))
        #expect(resetBody.contains("transientPlayerMessage = nil"))
        #expect(resetBody.contains("cancelDeferredEnvironmentMenuAction()"))
    }

    @Test
    func closePlayerInExpandedToolsIsExplicitEvenWhenAWindowedControlIsPending() throws {
        let source = try playerViewSource()
        let tools = try section(
            from: "private var nativePlayerTools: some View {",
            to: "private var nativeOverlayRefreshKey:",
            in: source
        )
        #expect(containsIgnoringWhitespace(tools, "}, closePlayer: { closePlayer(requiresImmediateClose: true) })"))
        let content = try String(contentsOf: TestSourceTree.url(#filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("VPStudio/Views/Windows/Player/PlayerExpandedToolsContent.swift"), encoding: .utf8)
        #expect(content.contains("Button(role: .destructive, action: closePlayer)"))
        #expect(content.contains("Label(\"Close Player\", systemImage: \"xmark\")"))
    }

    @Test
    func expandedEpisodeBrowserOnlyCommitsWithinItsNativePresentation() throws {
        let source = try playerViewSource()
        let tools = try section(from: "private var nativePlayerTools: some View {",
            to: "private var nativeOverlayRefreshKey:", in: source)
        #expect(tools.contains("PlayerExpandedEpisodeButton(episodeTitle: nil, onOpen: { presentExpandedEpisodeBrowser() })"))
        #expect(tools.contains("PlayerExpandedToolsContent(information: currentPlaybackInformation"))
        #expect(tools.contains("try await playBrowserEpisode("))
        #expect(tools.contains("ownsBrowser: { ownsExpandedEpisodeBrowser(browser.id) }"))
        #expect(tools.contains("let close = { retireExpandedEpisodeBrowser(browser.id) }"))
        #expect(tools.contains("onDone: close"))
        #expect(tools.contains(".onDisappear { retireExpandedEpisodeBrowser(browser.id) }"))
        #expect(tools.contains("nativeApplePlayer.isPresented, !nativeApplePlayer.isTransitioning"))
        #expect(tools.contains("presentationID: nativeApplePlayer.expandedCaptionPresentationID"))
        #expect(tools.contains("sourceRevision: trackSourceRevision, episodeID: activeEpisodeId, scope: playbackScope, isGuest: guestModeEnabled"))
        #expect(tools.contains("browser.context == expandedEpisodeBrowserContext"))
        #expect(tools.contains("browser.model.cancel()"))
        let reset = try functionBody(named: "resetTransientPlayerUIForClose", in: source)
        #expect(reset.contains("retireExpandedEpisodeBrowser()"))
    }

    @Test
    func expandedToolsRecoverNextInsideTheOwnedPlayerInsteadOfClosingIt() throws {
        let source = try playerViewSource()
        let menu = try section(from: "private var nativePlayerToolsMenu:", to: "private var expandedSourceContext:", in: source)
        #expect(menu.contains("context == expandedEpisodeBrowserContext, queuedNextEpisode == nextEpisode"))
        #expect(menu.contains("presentExpandedEpisodeBrowser(.init(recovery: recovery, next: nextEpisode))"))
        #expect(!menu.contains("recoverNextEpisode(recovery)"))
        let page = try functionBody(named: "expandedEpisodeBrowserView", in: source)
        #expect(page.contains("browser.route.sourceEpisode(mediaID: mediaID)"))
        #expect(page.contains("choice: includesProgress ? .resume : .startOver"))
        #expect(page.contains("playsInAppleExpandedView: true"))
        #expect(page.contains("ownsPage: { ownsExpandedEpisodeBrowser(browser.id) }"))
        #expect(page.contains("workspace: browser.route.workspace(for: currentStream)"))
        let open = try functionBody(named: "presentExpandedEpisodeBrowser", in: source)
        #expect(open.contains("if route == .episodes || route.downloadVersionTarget != nil { cancelAutoPlayNextCountdown() }"))
        #expect(!open.contains("closePlayer("))
        #expect(!open.contains("requestEpisodeSourceSelection("))
        let owner = try functionBody(named: "ownsExpandedEpisodeBrowser", in: source)
        #expect(owner.contains("browser.route.owns(next: queuedNextEpisode, scope: playbackScope)"))
    }

    @Test
    func bothChapterMenusUseTheOwnedJumpInsteadOfChangingTransportIntent() throws {
        let source = try playerViewSource()
        let window = try functionBody(named: "playbackChapterOptions", in: source)
        let expanded = try section(from: "private var nativePlayerToolsMenu:", to: "private var expandedSourceContext:", in: source)
        let handler = try functionBody(named: "jumpToChapter", in: source)
        #expect(window.contains("PlayerChapterBrowserRows(engine: engine, scope: context.scope,"))
        #expect(window.contains("isCurrent: chapterJumpContext(expanded: false) == context"))
        #expect(window.contains("jumpToChapter($0, context: context)"))
        #expect(expanded.contains("chapterJumpContext(expanded: true)"))
        #expect(expanded.contains("PlayerChapterBrowserRows(engine: engine, scope: context.scope,"))
        #expect(expanded.contains("isCurrent: chapterJumpContext(expanded: true) == context"))
        #expect(expanded.contains("jumpToChapter($0, context: context)"))
        #expect(expanded.contains("player.expanded.chapters"))
        #expect(handler.contains("context.target(for: chapter"))
        #expect(handler.contains("seek(to: time)"))
        #expect(!handler.contains("play("))
    }

    @Test
    func closeControlMenuCancelsDeferredEnvironmentActionsBeforeHidingChrome() throws {
        let source = try playerViewSource()
        let closeBody = try functionBody(named: "closeOpenControlMenu", in: source)
        let cancelBody = try functionBody(named: "cancelDeferredEnvironmentMenuAction", in: source)

        let cancelRange = try requiredRange(of: "cancelDeferredEnvironmentMenuAction()", in: closeBody)
        let actionRange = try requiredRange(of: "PlayerViewPolicy.closeControlMenuAction(", in: closeBody)
        #expect(cancelRange.lowerBound < actionRange.lowerBound)
        #expect(cancelBody.contains("environmentMenuActionTask?.cancel()"))
        #expect(cancelBody.contains("environmentMenuActionTask = nil"))
        #expect(cancelBody.contains("environmentMenuActionID = nil"))
    }

    @Test
    func playerCloseControlExposesCancelShortcutThroughClosePolicy() throws {
        let source = try playerViewSource()
        let titleBarBody = try section(
            from: "private var titleBar: some View {",
            to: "private var titleMetadataBlock: some View {",
            in: source
        )

        let closeActionRange = try requiredRange(of: "closePlayer()", in: titleBarBody)
        let shortcutRange = try requiredRange(of: ".keyboardShortcut(.cancelAction)", in: titleBarBody)
        #expect(closeActionRange.lowerBound < shortcutRange.lowerBound)
    }

    @Test
    func subtitlePickerSeparatesLocalTrackRefreshFromFindingSubtitles() throws {
        let body = try subtitlePickerBody()
        let refresh = try section(from: "ToolbarItem(placement: .primaryAction)",
            to: ".keptDestination(isPresented: $isShowingSubtitleTiming)", in: body)
        #expect(refresh.contains("action: refreshCurrentMediaTrackOptions"))
        #expect(refresh.contains("Refresh Source Tracks"))
        #expect(!refresh.contains("scheduleSubtitleCatalogRefresh"))
        #expect(body.contains(".keptDestination(isPresented: windowSubtitleCatalogPresentation)"))

        let entry = try requiredRange(of: "PlayerFindSubtitlesEntry(", in: body)
        let tracks = try requiredRange(of: "ForEach(videoTracks)", in: body)
        #expect(tracks.lowerBound < entry.lowerBound)
        #expect(body.contains(#"Section("From This Video")"#))
        #expect(body.contains(#"Section("Loaded Text Subtitles")"#))
        #expect(body.contains("PlayerSubtitleSelectionSummary(selection: subtitleSelectionPresentation"))
        #expect(body.contains("captionAppearanceShortcut"))
    }

    @Test
    func selectedSubtitleAndAudioRowsExposeCheckmarksAndAccessibilitySelectionTraits() throws {
        let source = try playerViewSource()
        let subtitleBody = try subtitlePickerBody()
        let audioBody = try section(
            from: "private var audioPickerSheet: some View {",
            to: "private var playPausePresentation: PlayerControlPresentation {",
            in: source
        )
        let audioOptions = try section(
            from: "private var audioPickerOptions: [PlayerAudioTrackMenu.Option] {",
            to: "private var audioPickerSheet: some View {",
            in: source
        )
        let audioMenu = try contents(of: "VPStudio/Views/Windows/Player/PlayerSubtitleTrackFilter.swift")
        let rowBody = try section(
            from: "struct PlayerSubtitleTrackRow: View {", to: "struct PlayerAudioTrackRow: View {",
            in: try contents(of: "VPStudio/Views/Windows/Player/PlayerTransportDeck.swift")
        )

        #expect(subtitleBody.contains("selectSubtitlesOff(dismissPicker: false)"))
        #expect(
            subtitleBody.components(separatedBy: ".accessibilityAddTraits(isSelected ? .isSelected : [])").count - 1 == 3
        )
        #expect(audioBody.contains("PlayerAudioTrackMenu(query: $audioTrackQuery, options: options)"))
        #expect(audioOptions.contains("PlayerTrackPresentationPolicy.isDirectTrackSelected("))
        #expect(audioOptions.contains("PlayerTrackPresentationPolicy.isEngineTrackSelected("))
        #expect(audioMenu.contains("PlayerAudioTrackRow(track: option.track, isSelected: option.isSelected)"))
        #expect(audioMenu.contains(".accessibilityAddTraits(option.isSelected ? .isSelected : [])"))
        #expect(rowBody.contains("if isSelected"))
        #expect(subtitleBody.contains("PlayerSubtitleTrackRow(track: preference, isSelected: selected"))
        #expect(subtitleBody.contains("PlayerSubtitleTrackRow(track: track.subtitlePreference, isSelected: isSelected)"))
        #expect(rowBody.contains("language: track.preferredLanguageIdentifier"))
        // One chosen mark for every list (PlayerChosenTick), hidden from VoiceOver: the row's
        // selected trait says it.
        #expect(rowBody.contains("if isSelected { PlayerChosenTick() }"))
        #expect(rowBody.contains(".foregroundStyle(VPColor.textPrimary)"))
        let deck = try contents(of: "VPStudio/Views/Windows/Player/PlayerTransportDeck.swift")
        let tick = try section(from: "struct PlayerChosenTick: View {", to: "\n}\n", in: deck)
        #expect(tick.contains("Image(systemName: \"checkmark\")") && tick.contains(".accessibilityHidden(true)"))
        #expect(!subtitleBody.contains("? .blue : .primary"))
        #expect(!audioBody.contains("? .blue : .primary"))
    }

    @Test
    func choosingSubtitleTracksComesBeforeEditingToolsAndKeepsTheMenuOpen() throws {
        let body = try subtitlePickerBody()
        let tools = try requiredRange(of: "private var subtitleToolsPage: some View", in: body)
        let root = String(body[..<tools.lowerBound])
        let summary = try requiredRange(of: "PlayerSubtitleSelectionSummary(selection: subtitleSelectionPresentation", in: root)
        let copy = try requiredRange(of: "embeddedTextCopyActions", in: body)
        let timing = try requiredRange(of: "if canAdjustSubtitleSync { subtitleTimingShortcut }", in: body)
        let appearance = try requiredRange(of: "captionAppearanceShortcut", in: body)
        let options = try requiredRange(of: "ForEach(videoTracks)", in: root)
        let close = try requiredRange(of: "Button(action: closeSubtitlePicker)", in: root)
        #expect(summary.lowerBound < options.lowerBound)
        #expect(tools.lowerBound < timing.lowerBound && timing.lowerBound < appearance.lowerBound)
        #expect(appearance.lowerBound < copy.lowerBound)
        #expect(options.lowerBound < close.lowerBound)
        #expect(root.contains("Button(\"Subtitle Tools\", systemImage:"))
        #expect(root.contains(".keptDestination(isPresented: $isShowingSubtitleTools) { subtitleToolsPage }"))
        #expect(!root.contains("captionAppearanceShortcut") && !root.contains("embeddedTextCopyActions"))
        #expect(body.contains("Button(\"Done\", action: closeSubtitlePicker)"))
        #expect(!root[options.lowerBound..<close.lowerBound].contains("closeSubtitlePicker()"))
        #expect(body.contains(".keptDestination(isPresented: $isShowingSubtitleTiming)"))
    }

    @Test
    func subtitleCatalogRefreshUsesTrackedCancelableTaskScheduler() throws {
        let source = try playerViewSource()
        let schedulerBody = try functionBody(named: "scheduleSubtitleCatalogRefresh", in: source)

        #expect(schedulerBody.contains("subtitleCatalogTask?.cancel()"))
        #expect(schedulerBody.contains("subtitleCatalogTask = nil"))
        #expect(schedulerBody.contains("subtitleCatalogTask = Task {"))
        #expect(schedulerBody.contains("await refreshSubtitleCatalog("))
        #expect(schedulerBody.contains("requestedStreamID: stream.id"))
        #expect(schedulerBody.contains("mutationID: mutationID"))
        #expect(schedulerBody.contains("manualTitle: manualTitle"))
        #expect(schedulerBody.contains("let mutationID = UUID()"))
        #expect(schedulerBody.contains("subtitleCatalogMutationID = mutationID"))

        let page = try functionBody(named: "windowSubtitleCatalogPage", in: source)
        #expect(page.contains("scheduleSubtitleCatalogRefresh(for: stream, manualTitle: windowSubtitleCatalogTitleDraft, canPublish: ownsPage)"))
        #expect(!page.contains("await refreshSubtitleCatalog("))
    }

    @Test
    func subtitleCatalogRefreshGuardIncludesMutationID() throws {
        let source = try playerViewSource()
        let body = try functionBody(named: "refreshSubtitleCatalog", in: source)

        #expect(body.contains("requestedStreamID: requestedStreamID"))
        #expect(body.contains("requestedMutationID: mutationID"))
        #expect(body.contains("activeMutationID: subtitleCatalogMutationID"))
        #expect(body.contains("if Self.subtitleMutationShouldRun("))
        #expect(body.contains("requestedMutationID: mutationID"))
    }

    @Test
    func subtitleDownloadFlowTracksMutationsWithRequestScopedIDs() throws {
        let source = try playerViewSource()
        let schedulerBody = try functionBody(named: "scheduleSubtitleDownload", in: source)

        #expect(schedulerBody.contains("let mutationID = UUID()"))
        #expect(schedulerBody.contains("subtitleDownloadMutationID = mutationID"))
        #expect(schedulerBody.contains("await downloadAndSelectSubtitle("))

        let body = try functionBody(named: "downloadAndSelectSubtitle", in: source)
        #expect(body.contains("requestedMutationID: mutationID"))
        #expect(body.contains("activeMutationID: subtitleDownloadMutationID"))
        #expect(body.contains("guard !Task.isCancelled, Self.subtitleMutationShouldRun("))
    }

    @Test
    func loadedTracksStayInThePickerAndCatalogResultsRequireTheirOwnPage() throws {
        let body = try subtitlePickerBody()
        let page = try functionBody(named: "windowSubtitleCatalogPage", in: try playerViewSource())

        #expect(body.contains("selectExternalSubtitle(index: track.id)"))
        #expect(page.contains("scheduleSubtitleDownload(subtitle, streamID: stream.id, canPublish: ownsPage)"))
        #expect(page.contains("serverEntry: entry, canPublish: ownsPage"))
        #expect(page.contains("guard ownsPage(), !isDownloadingSubtitle, visibleCatalogID == subtitleCatalogMutationID"))
        #expect(page.contains("SubtitleCatalogPendingRow(operation: .download)"))
        #expect(page.contains("SubtitleCatalogPendingRow(operation: .search)"))
        #expect(page.contains("Text(subtitleCatalogMessage ?? \"No subtitle results found for this stream.\")"))

        let picker = try section(from: "let loadedTracks =", to: "private var subtitleToolsPage:", in: body)
        #expect(picker.contains("engine.subtitleTracks.filter { filter.matches($0.subtitlePreference) }"))
        let downloadedTrackRange = try requiredRange(of: "ForEach(loadedTracks)", in: picker)
        let revision = try requiredRange(of: "revision == engine.subtitleTranslationRevision", in: picker)
        let find = try requiredRange(of: "PlayerFindSubtitlesEntry(", in: picker)
        let destination = try requiredRange(of: "windowSubtitleCatalogPage(route)", in: picker)
        let refreshRange = try requiredRange(of: "if isRefreshingSubtitleCatalog, let requestID = subtitleCatalogMutationID {", in: page)
        let emptyStateRange = try requiredRange(
            of: "} else if subtitleCandidates.isEmpty {",
            in: page
        )
        let candidateRange = try requiredRange(of: "WindowSubtitleCatalogResults(candidates: subtitleCandidates", in: page)
        #expect(page.contains(".id(subtitleCatalogMutationID)"))
        let results = try contents(of: "VPStudio/Views/Windows/Player/SubtitleCatalogSearchHeader.swift")
        #expect(results.contains("ForEach(results.rows) { candidate in row(candidate) }"))
        #expect(page.contains("case .server(let entry):"))

        #expect(downloadedTrackRange.lowerBound < revision.lowerBound)
        #expect(revision.lowerBound < find.lowerBound && find.lowerBound < destination.lowerBound)
        #expect(refreshRange.lowerBound < emptyStateRange.lowerBound)
        #expect(emptyStateRange.lowerBound < candidateRange.lowerBound)
    }
}

@Suite("Player View Contract Coverage - Cleanup and Performance")
struct PlayerViewCleanupAndPerformanceContractCoverageTests {
    @Test
    func subtitleResetClearsSelectionsTransientStateAndDownloadedFiles() throws {
        let source = try playerViewSource()
        let body = try functionBody(named: "clearTransientSubtitleState", in: source)

        #expect(containsIgnoringWhitespace(
            body,
            """
            if clearCurrentItemSelection, let avSubtitleGroup {
                avPlayer?.currentItem?.select(nil, in: avSubtitleGroup)
            }
            subtitleCandidates = []
            subtitleCatalogMessage = nil
            subtitleCatalogLanguage = .preferred
            didSearchSubtitleCatalog = false
            isRefreshingSubtitleCatalog = false
            isDownloadingSubtitle = false
            subtitleCatalogMutationID = nil
            subtitleDownloadMutationID = nil
            selectedAVSubtitleID = nil
            clearKSSubtitleSelection()
            engine.loadExternalSubtitles([])
            engine.clearSubtitleSelection()
            """
        ))
        #expect(body.contains("guard removeDownloadedFile, let subtitleFileURL = downloadedSubtitleFileURL else { return }"))
        #expect(body.contains("try? FileManager.default.removeItem(at: subtitleFileURL)"))
        #expect(body.contains("downloadedSubtitleFileURL = nil"))
    }

    @Test
    func streamPropChangesResyncInternalCurrentStreamAndRestartPlayback() throws {
        let source = try playerViewSource()
        #expect(source.contains(".onChange(of: stream)"))
        #expect(source.contains("syncCurrentStreamIfNeeded(stream)"))

        let syncBody = try functionBody(named: "syncCurrentStreamIfNeeded", in: source)
        #expect(syncBody.contains("guard stream != currentStream else { return }"))
        #expect(syncBody.contains("let retainsLoadedTracks = activeEpisodeId == episodeId"))
        #expect(syncBody.contains("&& PlayerStreamLinkRecovery.retainsLoadedSubtitles(replacing: currentStream, with: stream)"))
        #expect(syncBody.contains("persistCurrentWatchProgress()"))
        #expect(syncBody.contains("resetSubtitleStateForStreamTransition(retainingLoadedTracks: retainsLoadedTracks)"))
        #expect(syncBody.contains("resetAutoPlayNextStateForStreamTransition()"))
        #expect(syncBody.contains("streamQueue = PlayerSessionRouting.sessionStreams(primary: stream, available: availableStreams).filter(playbackScope.admits)"))
        #expect(syncBody.contains("queuedNextEpisode = nextEpisode.flatMap { playbackScope.admits($0) ? $0 : nil }"))
        #expect(syncBody.contains("startPlaybackPreparation(for: stream)"))
        #expect(syncBody.contains("guard !disablesAutomaticTasks else { return }"))
    }

    @Test
    func verifiedManualAndRefreshedLinksRetireWorkWithoutClearingLoadedTracks() throws {
        let source = try playerViewSource()
        for (name, candidate) in [("switchToStream", "plan.stream"), ("adoptRefreshedStream", "refreshedStream")] {
            let transition = try functionBody(named: name, in: source)
            let retain = try requiredRange(
                of: "PlayerStreamLinkRecovery.retainsLoadedSubtitles(replacing: currentStream, with: \(candidate))",
                in: transition)
            let replacement = try requiredRange(of: "currentStream = \(candidate)", in: transition)
            #expect(retain.lowerBound < replacement.lowerBound)
            #expect(transition.contains("resetSubtitleStateForStreamTransition(retainingLoadedTracks:"))
        }
        let reset = try functionBody(named: "resetSubtitleStateForStreamTransition", in: source)
        let retained = try requiredRange(of: "if retainingLoadedTracks {", in: reset)
        let discarded = try requiredRange(of: "subtitleSelectionMode = .automaticPreferred", in: reset)
        let retainedPath = reset[retained.upperBound..<discarded.lowerBound]
        #expect(retainedPath.contains("engine.invalidatePendingSubtitleMutations()"))
        #expect(retainedPath.contains("subtitleDownloadMutationID = nil"))
        #expect(retainedPath.contains("return"))
        #expect(!retainedPath.contains("clearTransientSubtitleState"))
    }

    @Test
    func subtitleStreamTransitionResetCancelsOutstandingWorkBeforeClearingState() throws {
        let source = try playerViewSource()
        let body = try functionBody(named: "resetSubtitleStateForStreamTransition", in: source)

        #expect(body.contains("subtitleSelectionMode = .automaticPreferred"))
        #expect(body.contains("resetSharedEngineState: canMutateSharedPlayerState"))

        let catalogCancelRange = try requiredRange(of: "subtitleCatalogTask?.cancel()", in: body)
        let downloadCancelRange = try requiredRange(of: "subtitleDownloadTask?.cancel()", in: body)
        let refreshCancelRange = try requiredRange(of: "subtitleTrackRefreshTask?.cancel()", in: body)
        let clearRange = try requiredRange(
            of: "clearTransientSubtitleState(removeDownloadedFile: true, clearCurrentItemSelection: !preservesOutgoingNativeSelection,",
            in: body
        )

        #expect(catalogCancelRange.lowerBound < clearRange.lowerBound)
        #expect(downloadCancelRange.lowerBound < clearRange.lowerBound)
        #expect(refreshCancelRange.lowerBound < clearRange.lowerBound)
    }

    @Test
    func retainedExpandedSourceDoesNotClearCaptionsOnTheOutgoingItem() throws {
        let source = try playerViewSource()
        let switchSource = try functionBody(named: "switchToStream", in: source)
        let expandedSource = try functionBody(named: "selectExpandedSource", in: source)
        #expect(source.contains("preservesOutgoingNativeSelection: Bool = false"))
        #expect(switchSource.contains("preservesOutgoingNativeSelection: keepsExpandedAVPlayer"))
        #expect(expandedSource.contains("switchToStream(destination, keepsExpandedAVPlayer: true, checkedDuration: duration,"))
        #expect(expandedSource.contains("stagedExpandedCandidate: prepared"))
    }

    @Test
    func pausedRetainedProgressiveSourceUsesItsAcknowledgedLandingInsteadOfPreroll() throws {
        let source = try playerViewSource()
        let handoff = try functionBody(named: "retainedProgressiveHandoff", in: source)
        #expect(handoff.contains("nativeApplePlayer.isPresented, !nativeApplePlayer.isTransitioning"))
        #expect(handoff.contains("!nativeApplePlayer.routesLoadedTextNatively, !usesNativeHLSItem(player)"))
        #expect(handoff.contains("handoff.matches(streamID: streamID, episodeID: activeEpisodeId)"))
        let prepare = try functionBody(named: "preparePlayback", in: source)
        let issueSeek = try requiredRange(of: "let initialResumeSeek = ordinaryResumeTarget.map", in: prepare)
        let ack = try requiredRange(of: "await initialResumeSeek.wait(until: readinessDeadline)", in: prepare)
        let start = try requiredRange(of: "if !holdsPausedLanding && !holdsForCinema { startAVPlayerPlayback(player) }", in: prepare)
        #expect(issueSeek.lowerBound < ack.lowerBound && ack.lowerBound < start.lowerBound)
        let ready = try requiredRange(of: "try await AVPlayerEngine.waitUntilReady(", in: prepare)
        let stage = try requiredRange(of: "await stageCinemaBeforePlay(player, preparationID: preparationID)", in: prepare)
        let play = try requiredRange(of: "if !holdsPausedLanding { startAVPlayerPlayback(player) }", in: prepare)
        #expect(start.lowerBound < ready.lowerBound && ready.lowerBound < stage.lowerBound)
        #expect(stage.lowerBound < play.lowerBound)
        let restorePlay = try requiredRange(of: "if isPlaybackRequestedByUser { startAVPlayerPlayback(player) }", in: prepare)
        #expect(play.lowerBound < restorePlay.lowerBound)
        #expect(prepare.components(separatedBy: "startAVPlayerPlayback(player)").count == 4)
        #expect(prepare.contains("if !holdsPausedLanding || !AVPlayerSeekRequest.acceptsLanding("))
        let restore = try functionBody(named: "restoreRetainedLandingCaptionIfNeeded", in: source)
        #expect(restore.contains("player.currentItem === choice.item, titlePreferenceRevision == choice.preferenceRevision"))
        #expect(restore.contains("nativeApplePlayer.expandedCaptionPresentationID == choice.presentationID"))
        #expect(restore.contains("guard automatic, differs else"))
    }

    @MainActor @Test
    func exactDownloadedEpisodeOpensAtItsOwnPositionBeforePlay() async throws {
        let file = try NativeEngineFixtures.url("NativeMediaCombinedEpisodeChapters.mkv")
        let task = DownloadTask(mediaId: "series", episodeId: "s2e1", fileName: "Fixture.S02E01E04.H264.mkv",
            status: .completed, destinationPath: file.path, mediaType: "series", seasonNumber: 2, episodeNumber: 1)
        let stream = try #require(DownloadPlaybackPolicy.sessionRequest(for: task)?.stream)
        let coordinate = try #require(EpisodePlaybackCoordinate(season: 2, episode: 4))
        let verified = try await PlayerDownloadedEpisodeChapter.verify(task, stream: stream,
            episodeID: "s2e4", coordinate: coordinate)
        let chapter = try #require(verified)
        #expect(throws: DownloadWatchPlaybackError.self) { try chapter.position(in: stream, resuming: 0) }
        #expect(throws: DownloadWatchPlaybackError.self) { try chapter.position(in: stream, resuming: 3) }
        for resume in [nil, 8.0] as [TimeInterval?] {
            let position = try chapter.position(in: stream, resuming: resume)
            let expected = resume ?? 6.125
            var request = VPPlaybackSession.Request(stream: stream)
            KSPlayerEngine.configureInitialPosition(request: &request, resumeTarget: position)
            let opened = try await VPSessionFixture.openPaused(request)
            defer { opened.close() }
            let player = opened.session
            try #require(!player.hasStartedPlaying && !player.isPlaying && player.audioTracks.isEmpty)
            #expect(player.hasDisplayedPicture && player.currentTime == expected)
            #expect(chapter.acceptsLanding(in: stream, requested: expected, actual: player.currentTime, completed: true))
            player.play()
            #expect(await NativeEngineFixtures.wait(5) { player.isPlaying && player.currentTime > expected })
        }
    }

    @MainActor @Test
    func sessionTicksThrottleTheVisibleClockAndCaptionsWhileMenusAreOpen() {
        var progress = PlayerSessionProgress()
        let engine = VPPlayerEngine()
        engine.duration = 60
        engine.currentSubtitleText = "Previous cue"
        let session = VPPlaybackSession(muted: true)
        defer { session.shutdown() }
        var processed = 0
        session.onTimeChanged = { time, duration in
            guard progress.acceptsTick(atEnd: false) else { return }
            processed += 1
            PlayerSessionProgress.publishTime(time, to: engine)
            PlayerSessionProgress.publishDuration(duration, to: engine)
        }
        for tick in 1...5 { session.onTimeChanged?(Double(tick) / 20, 61) }
        #expect(processed == 2 && engine.currentTime == 0 && engine.duration == 60)
        #expect(engine.currentSubtitleText == "Previous cue")
        session.onTimeChanged?(0.30, 61.01)
        #expect(processed == 3 && engine.currentTime == 0.30 && engine.duration == 61.01)
        #expect(engine.currentSubtitleText == nil)
        let lastTick = progress.acceptsTick(atEnd: true)
        #expect(lastTick)
        PlayerSessionProgress.publishTime(0.05, to: engine)
        #expect(engine.currentTime == 0.05)
    }

    @Test
    func exactDownloadSeeksBeforeStartingAndCannotFallBackToFileZero() throws {
        let prepare = try functionBody(named: "preparePlayback", in: playerViewSource())
        let validate = try requiredRange(of: "exactChapterTarget = try downloadedChapter?.position(in: stream, resuming: resumeTarget)", in: prepare)
        let ks = try requiredRange(of: "let initialKSPosition = exactChapterTarget ?? resumeTarget", in: prepare)
        let configure = try requiredRange(of: "configureInitialPosition(request: &request, resumeTarget: initialKSPosition,", in: prepare)
        let open = try requiredRange(of: "coordinator.prepare(request)", in: prepare)
        let play = try requiredRange(of: "startKSPlayerPlayback(coordinator)", in: prepare)
        #expect(validate.lowerBound < ks.lowerBound && ks.lowerBound < configure.lowerBound)
        #expect(configure.lowerBound < open.lowerBound && open.lowerBound < play.lowerBound)
        #expect(prepare[configure.lowerBound..<open.lowerBound].contains("request.autoplay = false"))
        let beforePlay = prepare[open.lowerBound..<play.lowerBound]
        #expect(beforePlay.contains("downloadedChapter?.stillDescribes(stream) != false"))
        #expect(beforePlay.contains("KSPlayerEngine.initialPositionMismatch(in: coordinator)"))
        let buffer = try requiredRange(of: "sourceTime: exactChapterTarget ??", in: prepare)
        let selected = try requiredRange(of: "let ordinaryResumeTarget = downloadedChapter == nil ? resumeTarget : nil", in: prepare)
        let exactSeek = try requiredRange(of: "let outcome = await episodeLanding.wait(until: readinessDeadline)", in: prepare)
        let start = try requiredRange(of: "if !holdsPausedLanding && !holdsForCinema { startAVPlayerPlayback(player) }", in: prepare)
        #expect(buffer.lowerBound < selected.lowerBound && selected.lowerBound < exactSeek.lowerBound && exactSeek.lowerBound < start.lowerBound)
        let admission = prepare[exactSeek.lowerBound..<start.lowerBound]
        #expect(admission.contains("player.currentItem === landingItem"))
        #expect(admission.contains("downloadedChapter.acceptsLanding(in: stream, requested: authoredStart"))
        #expect(admission.contains("throw DownloadWatchPlaybackError.episodeChapterUnavailable"))
    }

    @Test
    func savedNativeSubtitleRoleDoesNotCompeteWithTheLanguageFallback() throws {
        let source = try playerViewSource()
        let match = try functionBody(named: "savedNativeSubtitleIndex", in: source)
        #expect(match.contains("titlePlaybackPreferences.subtitlesOff != true"))
        #expect(match.contains("PlayerNativeSubtitlePolicy.matchingIndex(for: saved"))
        let refresh = try functionBody(named: "refreshAVMediaOptions", in: source)
        #expect(refresh.contains("savedNativeSubtitleIndex(in: subtitles) == nil"))
        #expect(refresh.contains("allowsPreferredAutoSelection: usesLanguageFallback"))
        let capture = try functionBody(named: "captureRetainedLandingCaption", in: source)
        let select = try requiredRange(of: "item.select(option, in: group)", in: capture)
        let guards = capture[..<select.lowerBound]
        #expect(guards.contains("if selection.mediaSelectionCriteriaCanBeAppliedAutomatically(to: group)"))
        #expect(guards.contains("savedNativeSubtitleIndex(in: avSubtitleOptions)"))
        #expect(guards.contains("nativeTrackInventory.ownsPublishedOptions(item: item, read: track.inventoryRead)"))
        #expect(capture.contains("guard let current = selection.selectedMediaOption(in: group)"))
    }

    @Test
    func sessionProgressAppliesTheThrottleBeforeAdvancingAutoplay() throws {
        let body = try section(from: "coordinator.onTimeChanged =", to: "coordinator.onFinish =",
                               in: playerViewSource())
        let gate = try requiredRange(of: "guard progress.acceptsTick(", in: body)
        let time = try requiredRange(of: "PlayerSessionProgress.publishTime(newTime, to: engine)", in: body)
        let duration = try requiredRange(of: "PlayerSessionProgress.publishDuration(newDuration, to: engine)", in: body)
        let autoplay = try requiredRange(of: "handlePlaybackProgressForAutoplay(currentTime: newTime, duration: newDuration)",
                                         in: body)
        #expect(gate.lowerBound < time.lowerBound && time.lowerBound < duration.lowerBound)
        #expect(duration.lowerBound < autoplay.lowerBound)
    }

    @Test
    func delayedEnvironmentMenuActionsAreTrackedAndCanceledOnTeardown() throws {
        let source = try playerViewSource()

        #expect(source.contains("@State private var environmentMenuActionTask: Task<Void, Never>?"))
        #expect(source.contains("@State private var environmentMenuActionID: UUID?"))

        for functionName in [
            "openCinemaEnvironmentAfterMenuDismissal",
            "openEnvironmentAfterMenuDismissal",
            "openAppleEnvironmentAfterMenuDismissal",
            "showEnvironmentPickerAfterMenuDismissal",
            "showCinemaSettingsAfterMenuDismissal",
            "dismissEnvironmentAfterMenuDismissal",
            "clearEnvironmentSelectionAfterMenuDismissal"
        ] {
            let body = try functionBody(named: functionName, in: source)

            #expect(body.contains("scheduleDeferredEnvironmentMenuAction"))
            #expect(!body.contains("environmentMenuActionTask = Task { @MainActor in"))
        }

        let schedulerBody = try functionBody(named: "scheduleDeferredEnvironmentMenuAction", in: source)
        #expect(schedulerBody.contains("dismissControlModalsForDeferredEnvironmentAction()"))
        #expect(source.contains("private func scheduleDeferredEnvironmentMenuAction(actionID: UUID = UUID(),"))
        let subtitleReturn = try functionBody(named: "returnToWindowForSubtitles", in: source)
        #expect(subtitleReturn.contains("expandedSubtitleReturnID = actionID"))
        #expect(subtitleReturn.contains("scheduleDeferredEnvironmentMenuAction(actionID: actionID)"))
        let cancel = try functionBody(named: "cancelDeferredEnvironmentMenuAction", in: source)
        #expect(cancel.contains("environmentMenuActionTask?.cancel()"))
        #expect(cancel.contains("environmentMenuActionTask = nil"))
        #expect(cancel.contains("environmentMenuActionID = nil"))
        #expect(cancel.contains("nativeExpansionRequest = nil"))
        #expect(schedulerBody.contains("environmentMenuActionID = actionID"))
        #expect(schedulerBody.contains("environmentMenuActionTask = Task { @MainActor in"))
        #expect(schedulerBody.contains("defer {"))
        #expect(schedulerBody.contains("if environmentMenuActionID == actionID"))
        #expect(schedulerBody.contains("environmentMenuActionTask = nil"))
        #expect(schedulerBody.contains("environmentMenuActionID = nil"))
        #expect(schedulerBody.contains("await waitForMenuDismissal()"))
        #expect(schedulerBody.contains("guard !Task.isCancelled, acceptsPlayerLifecycleCallbacks else { return }"))
        #expect(schedulerBody.contains("await operation()"))

        let cancelRange = try requiredRange(of: "cancelDeferredEnvironmentMenuAction()", in: schedulerBody)
        let tokenRange = try requiredRange(of: "environmentMenuActionID = actionID", in: schedulerBody)
        let taskRange = try requiredRange(of: "environmentMenuActionTask = Task { @MainActor in", in: schedulerBody)
        let deferRange = try requiredRange(of: "defer {", in: schedulerBody)
        let waitRange = try requiredRange(of: "await waitForMenuDismissal()", in: schedulerBody)
        let operationRange = try requiredRange(of: "await operation()", in: schedulerBody)

        #expect(cancelRange.lowerBound < tokenRange.lowerBound)
        #expect(tokenRange.lowerBound < taskRange.lowerBound)
        #expect(taskRange.lowerBound < deferRange.lowerBound)
        #expect(deferRange.lowerBound < waitRange.lowerBound)
        #expect(waitRange.lowerBound < operationRange.lowerBound)

        let closeCleanupBody = try functionBody(named: "cancelVisionLifecycleTasksOnClose", in: source)
        #expect(closeCleanupBody.contains("environmentMenuActionTask?.cancel()"))
        #expect(closeCleanupBody.contains("environmentMenuActionTask = nil"))
        #expect(closeCleanupBody.contains("environmentMenuActionID = nil"))

        let disappearBody = try section(
            from: ".onDisappear {",
            to: ".onReceive(NotificationCenter.default.publisher(for: .environmentsDidChange))",
            in: source
        )
        #expect(disappearBody.contains("environmentMenuActionTask?.cancel()"))
        #expect(disappearBody.contains("environmentMenuActionTask = nil"))
        #expect(disappearBody.contains("environmentMenuActionID = nil"))
    }

    @Test
    func alreadyOpenEnvironmentActionsShowTransientFeedbackBeforeReturning() throws {
        let source = try playerViewSource()
        let environmentBody = try section(
            from: "private func openEnvironment(_ asset: EnvironmentAsset,",
            to: "private func environmentAssetIcon(_ asset: EnvironmentAsset) -> String {",
            in: source
        )
        let cinemaBody = try functionBody(named: "openCinemaEnvironment", in: source)

        let environmentAlreadyOpenBlock = try section(
            from: "if plan == .alreadyOpen {",
            to: "await PlayerImmersiveTransitionPolicy.openImportedRoom(ownsRequest: ownsRequest,",
            in: environmentBody
        )
        #expect(environmentAlreadyOpenBlock.contains(
            "showTransientPlayerMessage(PlayerImmersiveTransitionPolicy.environmentAlreadyOpenMessage(assetName: asset.name))"
        ))
        let environmentMessageRange = try requiredRange(
            of: "showTransientPlayerMessage(PlayerImmersiveTransitionPolicy.environmentAlreadyOpenMessage(assetName: asset.name))",
            in: environmentAlreadyOpenBlock
        )
        let environmentReturnRange = try requiredRange(of: "return", in: environmentAlreadyOpenBlock)
        #expect(environmentMessageRange.lowerBound < environmentReturnRange.lowerBound)

        let activationGuardRange = try requiredRange(
            of: "if await appState.activateEnvironmentAsset(asset, canCommitSelection: canCommit) { return true }",
            in: environmentBody
        )
        let openCustomRange = try requiredRange(
            of: "await openImmersiveSpaceIfPossible(for: asset, preferenceIsCurrent: ownsRequest)",
            in: environmentBody
        )
        #expect(activationGuardRange.lowerBound < openCustomRange.lowerBound)
        #expect(environmentBody.contains("await loadEnvironmentAssets()"))
        #expect(environmentBody.contains(
            "showTransientPlayerMessage(PlayerImmersiveTransitionPolicy.activationFailureMessage(access, assetName: asset.name))"
        ))

        let cinemaAlreadyOpenBlock = try section(
            from: "case .alreadyOpen:",
            to: "case .open:",
            in: cinemaBody
        )
        #expect(cinemaAlreadyOpenBlock.contains(
            "showTransientPlayerMessage(PlayerImmersiveTransitionPolicy.cinemaAlreadyOpenMessage)"
        ))
        let cinemaMessageRange = try requiredRange(
            of: "showTransientPlayerMessage(PlayerImmersiveTransitionPolicy.cinemaAlreadyOpenMessage)",
            in: cinemaAlreadyOpenBlock
        )
        let cinemaReturnRange = try requiredRange(of: "return", in: cinemaAlreadyOpenBlock)
        #expect(cinemaMessageRange.lowerBound < cinemaReturnRange.lowerBound)
    }

    @Test
    func resumedPlaybackRearmsVisibleControlsWithoutRevealingHiddenChrome() throws {
        let source = try playerViewSource()
        let observer = try section(from: ".onChange(of: isCurrentlyPlaying)", to: ".task {", in: source)
        #expect(observer.contains("restoreControlsForNonInteractivePlaybackIfNeeded()"))
        let clock = try functionBody(named: "syncKSPlaybackClockSnapshot", in: source)
        #expect(clock.contains("syncKSPlaybackActivity(from: layer)"))
        let restore = try functionBody(named: "restoreControlsForNonInteractivePlaybackIfNeeded", in: source)
        let playingAgain = try section(from: ") else {", to: "controlsHideTask?.cancel()", in: restore)
        #expect(playingAgain.contains("if isShowingControls {"))
        #expect(playingAgain.contains("scheduleControlsHide()"))
        #expect(!playingAgain.contains("isShowingControls = true"))
    }

    @Test
    func playbackInterruptionsRestoreControlsAndClearPendingAutoHide() throws {
        let source = try playerViewSource()

        #expect(source.contains(".onChange(of: playbackState)"))
        #expect(source.contains(".onChange(of: isCurrentlyPlaying)"))

        let toggleBody = try functionBody(named: "toggleControlsVisibility", in: source)
        #expect(toggleBody.contains("playbackState: playbackState"))
        #expect(toggleBody.contains("isPlaying: isCurrentlyPlaying"))
        #expect(toggleBody.contains("case .keepVisibleAndCancelScheduledHide:"))
        #expect(toggleBody.contains("restoreControlsForNonInteractivePlaybackIfNeeded()"))

        let restoreBody = try functionBody(named: "restoreControlsForNonInteractivePlaybackIfNeeded", in: source)
        #expect(restoreBody.contains("PlayerViewStatePolicy.shouldAutoHideControls"))
        #expect(restoreBody.contains("controlsHideTask?.cancel()"))
        #expect(restoreBody.contains("controlsHideTask = nil"))
        #expect(restoreBody.contains("isShowingControls = true"))

        let scheduleBody = try functionBody(named: "scheduleControlsHide", in: source)
        #expect(scheduleBody.contains("controlsHideTask = nil"))
        #expect(scheduleBody.contains("return"))
    }

    @Test
    func voiceOverRecoversTheDockWithoutAnEngineEventOrASecondOverlay() throws {
        let source = try playerViewSource()
        #expect(source.contains(".onChange(of: accessibilityVoiceOverEnabled)"))
        let change = try functionBody(named: "reconcileControlsAfterVoiceOverChange", in: source)
        #expect(change.contains("showsSharedPlayerChrome"))
        #expect(change.contains("controlsHideTask?.cancel()"))
        #expect(change.contains("guard needsVisibleControlsForVoiceOver else { return }"))
        #expect(change.contains("isShowingControls = true"))
        let restore = try functionBody(named: "restoreControlsForNonInteractivePlaybackIfNeeded", in: source)
        #expect(restore.contains("!isWindowedChromeCovered"))
        let afterSheet = try functionBody(named: "handleControlModalVisibilityChange", in: source)
        #expect(afterSheet.contains("hadVisibleControls || needsVisibleControlsForVoiceOver"))
        let schedule = try functionBody(named: "scheduleControlsHide", in: source)
        let gate = try requiredRange(of: "guard acceptsPlayerLifecycleCallbacks, !accessibilityVoiceOverEnabled", in: schedule)
        let start = try requiredRange(of: "controlsHideTask = Task {", in: schedule)
        let delay = try requiredRange(of: "await Task.sleep(for: delay)", in: schedule)
        let policy = try requiredRange(of: "PlayerViewStatePolicy.shouldAutoHideControls(", in: schedule)
        let recheck = try requiredRange(of: "isVoiceOverRunning: accessibilityVoiceOverEnabled", in: schedule)
        #expect(gate.lowerBound < start.lowerBound && start.lowerBound < delay.lowerBound)
        #expect(delay.lowerBound < policy.lowerBound && policy.lowerBound < recheck.lowerBound)
        let toggle = try functionBody(named: "toggleControlsVisibility", in: source)
        #expect(toggle.contains("isVoiceOverRunning: accessibilityVoiceOverEnabled"))
    }

    @Test
    func avPlayerPeriodicObservationLetsWaitingStatusOverridePositiveRate() throws {
        let source = try playerViewSource()
        let observationBody = try functionBody(named: "refreshAVPlayerPlaybackObservation", in: source)

        let nowPlayingRange = try requiredRange(
            of: "let transportIsPlaying = PlayerViewStatePolicy.avPlayerObservedIsPlaying(",
            in: observationBody
        )
        let engineUpdateRange = try requiredRange(
            of: "if engine.isPlaying != nowPlaying { engine.isPlaying = nowPlaying }",
            in: observationBody
        )
        let stateRange = try requiredRange(
            of: "let flagObservedPlaybackState = PlayerViewStatePolicy.avPlayerObservedPlaybackState(",
            in: observationBody
        )

        #expect(nowPlayingRange.lowerBound < engineUpdateRange.lowerBound)
        #expect(engineUpdateRange.lowerBound < stateRange.lowerBound)
        #expect(observationBody.contains("let observedTimeControlStatus = player.timeControlStatus"))
        #expect(observationBody.contains("isTimeControlPlaying: timeControlStatus == .playing"))
        #expect(observationBody.contains("isWaitingToPlayAtSpecifiedRate: timeControlStatus == .waitingToPlayAtSpecifiedRate"))
        #expect(observationBody.contains("let currentRate = player.rate"))
        #expect(observationBody.contains(") || decodedVideo == .stalled"))
        #expect(observationBody.contains("let nowPlaying = transportIsPlaying && !nowBuffering"))
        #expect(observationBody.contains("transportCanPresent: timeControlStatus == .playing && nowPlaying && isPlaybackRequestedByUser && !isScrubbing"))
        #expect(!observationBody.contains("player.timeControlStatus == .playing || player.rate > 0"))
    }

    @Test
    func autoSuggestedEnvironmentMustPersistBeforeOpeningImmersiveSpaceWithoutNeutralFallback() throws {
        let source = try playerViewSource()
        let autoOpenBody = try functionBody(named: "autoOpenEnvironmentIfNeeded", in: source)

        let resolveRange = try requiredRange(of: "await PlayerEnvironmentAutoOpenPolicy.destinationForAutoOpen(", in: autoOpenBody)
        let openRange = try requiredRange(of: "await openImmersiveSpaceIfPossible(for: asset, automaticRequestID: requestID,", in: autoOpenBody)
        let dimRange = try requiredRange(of: "await loadDimPassthroughPreference()", in: autoOpenBody)
        #expect(autoOpenBody.contains("selectSuggestedAsset: { await appState.selectSuggestedEnvironmentAsset($0) }"))
        #expect(resolveRange.lowerBound < dimRange.lowerBound)
        #expect(dimRange.lowerBound < openRange.lowerBound)
        let policySource = try contents(of: "VPStudio/Views/Windows/Player/PlayerViewStatePolicy.swift")
        let resolveBody = try functionBody(named: "destinationForAutoOpen", in: policySource)
        #expect(resolveBody.contains("guard await selectSuggestedAsset(match) else { return nil }"))
        #expect(!resolveBody.contains("defaultEnvironmentAssetForAutoOpen"))
        #expect(!resolveBody.contains("GenreEnvironmentSuggestionPolicy.neutralDefault.matchKey"))

        let settingsSource = try contents(of: "VPStudio/Views/Windows/Settings/Destinations/EnvironmentSettingsView.swift")
        #expect(settingsSource.contains("EnvironmentPlaybackStartPanel("))
        #expect(settingsSource.contains("Suggestions are paused because you cleared the room."))
        #expect(autoOpenBody.contains("await preference.automaticOpenRevision()"))
        #expect(autoOpenBody.contains("preference.revision == revision"))
        #expect(!settingsSource.contains("falling back to the neutral environment"))
    }

    @Test
    func explicitEnvironmentRequestsInvalidateAndJoinAutomaticOpening() throws {
        let source = try playerViewSource()
        let schedule = try functionBody(named: "scheduleDeferredEnvironmentMenuAction", in: source)
        let supersede = try requiredRange(of: "supersedeAutomaticEnvironmentOpen()", in: schedule)
        let dismiss = try requiredRange(of: "dismissControlModalsForDeferredEnvironmentAction()", in: schedule)
        let ownsRequest = try requiredRange(of: "acceptsPlayerLifecycleCallbacks, ownsAction() else { return }", in: schedule)
        let join = try requiredRange(of: "await finishAutomaticEnvironmentOpenBeforeExplicitRequest()", in: schedule)
        let operation = try requiredRange(of: "await operation()", in: schedule)
        #expect(supersede.lowerBound < dismiss.lowerBound)
        #expect(ownsRequest.lowerBound < join.lowerBound)
        #expect(join.lowerBound < operation.lowerBound)
        let imported = try functionBody(named: "openEnvironmentAfterMenuDismissal", in: source)
        #expect(imported.contains("scheduleDeferredEnvironmentMenuAction(actionID: requestID, ownsAction:"))
        #expect(imported.contains("currentImportedRoomSource == source && canMutateSharedPlayerState"))
        for name in ["openAppleEnvironmentFromSystemPicker", "openCinemaEnvironment",
                     "clearEnvironmentSelection", "openImmersiveSpaceIfPossible"] {
            let body = try functionBody(named: name, in: source)
            #expect(body.contains("await finishAutomaticEnvironmentOpenBeforeExplicitRequest()"))
        }
        let automatic = try functionBody(named: "autoOpenEnvironmentIfNeeded", in: source)
        #expect(automatic.contains("acceptsEnvironmentOpen(automaticRequestID: requestID)"))
        #expect(automatic.contains("&& !nativeApplePlayer.isPresented"))
        #expect(automatic.contains("guard canContinue() else { return }"))
        #expect(automatic.contains("preferenceIsCurrent: { preference.revision == revision }"))
        #expect(automatic.contains("await openCinemaEnvironment(automaticRequestID: requestID,"))
        #expect(automatic.contains("currentStream.id == streamID && trackSourceRevision == sourceRevision"))
        let cinema = try functionBody(named: "openCinemaEnvironment", in: source)
        #expect(cinema.contains("if automaticRequestID == nil { await finishAutomaticEnvironmentOpenBeforeExplicitRequest() }"))
        #expect(cinema.contains("openAppleEnvironmentFromSystemPicker(automaticRequestID: automaticRequestID,"))
        #expect(cinema.contains("preferenceIsCurrent: preferenceIsCurrent"))
        #expect(cinema.contains("if automaticRequestID != nil { return !appState.isImmersiveSpaceOpen }"))
        let claim = try requiredRange(of: "beginPresentation(for: automaticRequestID, kind: .appSpace)", in: cinema)
        let cinemaScene = try requiredRange(of: "openImmersiveSpace(id: EnvironmentType.cinemaEnvironment.immersiveSpaceId)", in: cinema)
        #expect(claim.lowerBound < cinemaScene.lowerBound)
        let custom = try functionBody(named: "openImmersiveSpaceIfPossible", in: source)
        #expect(custom.contains("openAppleEnvironmentFromSystemPicker(automaticRequestID: automaticRequestID,"))
        #expect(custom.contains("preferenceIsCurrent: preferenceIsCurrent"))
        #expect(custom.contains("guard preferenceIsCurrent() else { return .abandoned }"))
        #expect(custom.contains("beginPresentation(for: automaticRequestID, kind: .appSpace)"))
        let theater = try functionBody(named: "openAppleEnvironmentFromSystemPicker", in: source)
        #expect(theater.contains("beginPresentation(for: automaticRequestID, kind: .nativeTheater)"))
        let lookup = try requiredRange(of: "await appState.environmentCatalogManager.immersiveSpaceID(for: asset)", in: custom)
        let transition = try requiredRange(of: "appState.performImmersiveOpen", in: custom)
        #expect(lookup.lowerBound < transition.lowerBound)
        let supersession = try functionBody(named: "supersedeAutomaticEnvironmentOpen", in: source)
        #expect(supersession.contains("PlayerEnvironmentAutoOpenPolicy.shouldCancelAutomaticTask("))
        #expect(supersession.contains("isClosing: cancelsIssuedPresentation"))
        let finish = try functionBody(named: "finishAutomaticEnvironmentOpenBeforeExplicitRequest", in: source)
        #expect(finish.contains("environmentAutoOpenIntent.hasIssuedPresentation ? environmentAutoOpenTask : nil"))
        let close = try functionBody(named: "closePlayer", in: source)
        #expect(close.contains("|| environmentAutoOpenIntent.hasIssuedPresentation"))
        #expect(close.contains("supersedeAutomaticEnvironmentOpen(cancelsIssuedPresentation: true)"))
        let teardown = try functionBody(named: "scheduleImmersiveDismiss", in: source)
        #expect(teardown.contains("environmentAutoOpenIntent.isOpeningAppSpace ? environmentAutoOpenTask : nil"))
        let settle = try requiredRange(of: "await PlayerEnvironmentAutoOpenPolicy.finishAutomaticOpenBeforeExplicitRequest(pendingAutomaticOpen)", in: teardown)
        let dismissSpace = try requiredRange(of: "await dismissImmersiveIfNeeded(reason: reason)", in: teardown)
        #expect(settle.lowerBound < dismissSpace.lowerBound)
        let read = try functionBody(named: "readEnvironmentAutoOpenPreference", in: source)
        #expect(read.contains("try await appState.settingsManager.environmentPlaybackDefaults()"))
        #expect(read.contains("#if DEBUG && targetEnvironment(simulator)"))
        #expect(read.contains("FunctionalSimulatorQA.isEnabled"))
        #expect(read.contains("delay.isFinite, delay > 0, delay <= 20"))
    }

    @Test
    func appleEnvironmentModeUsesSystemWindowExpansionInsteadOfForcedRatio() throws {
        let source = try playerViewSource()
        let gravityBody = try section(
            from: "private var currentVideoGravity: AVLayerVideoGravity {",
            to: "private var shouldElevatePlayerStageFallback: Bool {",
            in: source
        )
        let geometryBody = try functionBody(named: "applyVisionOSWindowGeometry", in: source)

        #expect(source.contains("private var usesAppleEnvironmentMode: Bool"))
        #expect(source.contains("PlayerEnvironmentMenuPolicy.usesAppleEnvironmentMode("))
        #expect(source.contains("private var showsAppleEnvironmentExpandAction: Bool"))
        #expect(source.contains("PlayerEnvironmentMenuPolicy.showsAppleEnvironmentExpandAction("))
        #expect(source.contains("@State private var didApplyInitialDimDefault = false"))
        #expect(source.contains("@State private var didExpandAppleEnvironmentWindow = false"))
        #expect(source.contains("@State private var playerSceneActivationTask: Task<Void, Never>?"))
        #expect(source.contains("applyInitialDimDefaultIfNeeded()"))
        #expect(source.contains("private func applyInitialDimDefaultIfNeeded()"))
        #expect(source.contains("PlayerViewPolicy.defaultDimPassthrough("))
        let initialLoadBody = try functionBody(named: "loadInitialPlayerState", in: source)
        let loadAssetsRange = try requiredRange(of: "await loadEnvironmentAssets()", in: initialLoadBody)
        let initialDimRange = try requiredRange(of: "applyInitialDimDefaultIfNeeded()", in: initialLoadBody)
        let privacyRange = try requiredRange(of: "await loadPrivacyPreferences()", in: initialLoadBody)
        // Auto-open is DEFERRED (queued before the first suspension point, run
        // only after engine startup success) — loadInitialPlayerState must queue
        // the intent up front and run the deferred opener, never call
        // autoOpenEnvironmentIfNeeded directly (pre-startup opens silently fail).
        let queueIntentRange = try requiredRange(of: "environmentAutoOpenIntent.queue()", in: initialLoadBody)
        let autoOpenRange = try requiredRange(of: "await runDeferredEnvironmentAutoOpenIfNeeded()", in: initialLoadBody)
        let loadDimRange = try requiredRange(of: "await loadDimPassthroughPreference()", in: initialLoadBody)
        #expect(!initialLoadBody.contains("await autoOpenEnvironmentIfNeeded("))
        #expect(queueIntentRange.lowerBound < loadAssetsRange.lowerBound)
        #expect(loadAssetsRange.lowerBound < initialDimRange.lowerBound)
        #expect(initialDimRange.lowerBound < privacyRange.lowerBound)
        #expect(loadAssetsRange.lowerBound < autoOpenRange.lowerBound)
        #expect(autoOpenRange.lowerBound < loadDimRange.lowerBound)
        // The player's own onAppear/onDisappear pair sits just before this receiver; the pause
        // screen and the dock menus declare theirs earlier in the file.
        let receiver = try #require(source.range(of: ".onReceive(NotificationCenter.default.publisher(for: .environmentsDidChange))"))
        let mainDisappear = try #require(source.range(of: ".onDisappear {", options: .backwards,
                                                      range: source.startIndex..<receiver.lowerBound))
        let mainAppear = try #require(source.range(of: ".onAppear {", options: .backwards,
                                                   range: source.startIndex..<mainDisappear.lowerBound))
        let onAppearBody = String(source[mainAppear.upperBound..<mainDisappear.lowerBound])
        #expect(!onAppearBody.contains("applyInitialDimDefaultIfNeeded()"))
        #expect(onAppearBody.contains("startPlayerSceneActivation()"))
        let activationBody = try functionBody(named: "startPlayerSceneActivation", in: source)
        let activationYieldRange = try requiredRange(of: "await Task.yield()", in: activationBody)
        let activationSuppressRange = try requiredRange(of: "scheduleMainWindowSuppressionIfNeeded()", in: activationBody)
        let activationGeometryRange = try requiredRange(of: "scheduleVisionOSWindowGeometryUpdate()", in: activationBody)
        #expect(activationYieldRange.lowerBound < activationSuppressRange.lowerBound)
        #expect(activationSuppressRange.lowerBound < activationGeometryRange.lowerBound)
        let scheduledGeometryBody = try functionBody(named: "scheduleVisionOSWindowGeometryUpdate", in: source)
        #expect(source.contains(".onChange(of: playerWindowScene) { _, _ in\n            expandPendingAppleEnvironmentWindowIfAvailable()\n            scheduleVisionOSWindowGeometryUpdate()\n        }"))
        #expect(scheduledGeometryBody.contains("await Task.yield()"))
        #expect(scheduledGeometryBody.contains("guard playerWindowScene.map({ ObjectIdentifier($0) }) == trackedSceneID else { return }"))
        #expect(scheduledGeometryBody.contains("applyVisionOSWindowGeometry(cancelPendingTask: false)"))
        #expect(source.contains("private func applyVisionOSWindowGeometry(cancelPendingTask: Bool = true)"))
        #expect(geometryBody.contains("if cancelPendingTask"))
        #expect(gravityBody.contains("if usesAppleEnvironmentChromeLayout"))
        #expect(gravityBody.contains("return .resizeAspect"))
        #expect(geometryBody.contains("if usesAppleEnvironmentChromeLayout"))
        #expect(geometryBody.contains("windowScene.requestGeometryUpdate(appleEnvironmentFreeformGeometryPreferences())"))
        #expect(geometryBody.contains("if !aspectRatioSelection.locksWindowRatio"))
        #expect(source.contains("private var playerBaseBackdrop: some View"))
        #expect(source.contains("private var playerSurfaceBackdrop: some View"))
        #expect(source.contains("if usesAppleEnvironmentChromeLayout || usesNativePlayerSurface {\n            Color.clear"))
        #expect(source.contains("allowsTransparentBackground: usesAppleEnvironmentChromeLayout"))
        #expect(source.contains(".immersiveEnvironmentPicker {\n            playerSystemEnvironmentPickerEntries\n        }"))
        let systemPickerBody = try section(
            from: "private var playerSystemEnvironmentPickerEntries: some View {",
            to: "private var playerSurfaceFeedbackOverlay",
            in: source
        )
        #expect(systemPickerBody.contains("openCinemaEnvironmentAfterMenuDismissal()"))
        #expect(!systemPickerBody.contains("await openAppleEnvironmentFromSystemPicker()"))
        let appleEnvironmentPickerBody = try functionBody(named: "openAppleEnvironmentFromSystemPicker", in: source)
        #expect(!appleEnvironmentPickerBody.contains("await clearEnvironmentSelection()"))
        #expect(appleEnvironmentPickerBody.contains("guard PlayerAppleTheaterPolicy.leavesAppSpaceBeforeSystemTheater("))
        #expect(appleEnvironmentPickerBody.contains("isAppSpaceOpen: departure.isOpen) else { return true }"))
        #expect(appleEnvironmentPickerBody.contains("leaveAppSpaceAtCommit:"))
        let spacePreflight = try requiredRange(of: "PlayerAppleTheaterPreflight.prepare(isCurrent: ownsTarget", in: appleEnvironmentPickerBody)
        let presentation = try requiredRange(of: "nativeApplePlayer.present(player: avPlayer", in: appleEnvironmentPickerBody)
        #expect(spacePreflight.lowerBound < presentation.lowerBound)
        #expect(appleEnvironmentPickerBody.contains("dismissImmersiveIfNeeded(reason: .switchingEnvironment)"))
        #expect(appleEnvironmentPickerBody.contains("nativeApplePlayer.present(player: avPlayer"))
        #expect(!appleEnvironmentPickerBody.contains("expandAppleEnvironmentWindowIfAvailable(allowPending: true)"))
        #expect(!appleEnvironmentPickerBody.contains("pendingAppleTheaterHandoff = PlayerAppleTheaterHandoff("))
        #expect(!appleEnvironmentPickerBody.contains("startPlaybackPreparation("))
        #expect(!appleEnvironmentPickerBody.contains("switchToStream("))
        let appleEnvironmentMenuBody = try functionBody(named: "openAppleEnvironmentAfterMenuDismissal", in: source)
        #expect(appleEnvironmentMenuBody.contains("await openAppleEnvironmentFromSystemPicker()"))
        let appleEnvironmentExpandBody = try functionBody(named: "expandAppleEnvironmentWindowIfAvailable", in: source)
        #expect(appleEnvironmentExpandBody.contains("guard canExpandAppleEnvironmentWindow else"))
        #expect(appleEnvironmentExpandBody.contains("pendingAppleEnvironmentWindowExpansion = true"))
        #expect(appleEnvironmentExpandBody.contains("PlayerEnvironmentMenuPolicy.appleEnvironmentPendingBenefit"))
        #expect(appleEnvironmentExpandBody.contains("PlayerEnvironmentMenuPolicy.appleEnvironmentFallbackBenefit"))
        #expect(appleEnvironmentExpandBody.contains("expandAppleEnvironmentWindow()"))
        let controlsExpandBody = try functionBody(named: "expandAppleEnvironmentFromControls", in: source)
        #expect(controlsExpandBody.contains("openAppleEnvironmentAfterMenuDismissal()"))
        #expect(!controlsExpandBody.contains("expandAppleEnvironmentWindowIfAvailable"))
        let pendingExpandBody = try functionBody(named: "expandPendingAppleEnvironmentWindowIfAvailable", in: source)
        #expect(pendingExpandBody.contains("pendingAppleEnvironmentWindowExpansion"))
        #expect(pendingExpandBody.contains("usesAppleEnvironmentMode"))
        #expect(pendingExpandBody.contains("canExpandAppleEnvironmentWindow"))
        #expect(pendingExpandBody.contains("expandAppleEnvironmentWindow()"))
        #expect(source.contains("private func applyVisionOSEnvironmentPresentationMode()"))
        #expect(source.contains(".persistentSystemOverlays(suppressesWindowedPlayerPresentation ? .hidden : persistentSystemOverlayVisibility)"))
        #expect(source.contains("private var persistentSystemOverlayVisibility: Visibility"))
        #expect(source.contains("usesAppleEnvironmentMode ? .automatic : (isShowingControls ? .automatic : .hidden)"))
        #expect(source.contains("private var usesAppleEnvironmentChromeLayout: Bool"))
        #expect(source.contains("PlayerAppleEnvironmentExpansionPolicy.usesExpandedChrome("))
        #expect(source.contains("usesAppleEnvironmentMode: usesAppleEnvironmentMode"))
        #expect(source.contains("didExpandWindow: didExpandAppleEnvironmentWindow"))
        #expect(source.contains("hasPlayerWindowScene: playerWindowScene != nil"))
        #expect(source.contains("private var canExpandAppleEnvironmentWindow: Bool"))
        #expect(source.contains("PlayerAppleEnvironmentExpansionPolicy.canExpand("))
        #expect(!source.contains("Expansion availability matches cinema availability"))
        let menuSource = try String(contentsOf: TestSourceTree.url(#filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("VPStudio/Views/Windows/Player/PlayerEnvironmentMenu.swift"), encoding: .utf8)
        #expect(menuSource.contains("PlayerEnvironmentAppleExpandRow("))
        #expect(menuSource.contains("isExpanded: isAppleEnvironmentExpanded"))
        #expect(menuSource.contains("performMenuAction(onExpandAppleEnvironment)"))
        #expect(source.contains("PlayerEnvironmentMenuPolicy.showsAppleEnvironmentExpandAction("))
        #expect(source.contains("PlayerCinematicChromePolicy.closeMenuTitle"))
        #expect(source.contains("PlayerCinematicChromePolicy.closeMenuIconName"))
        let quickActions = try section(
            from: "if controlPreferences.showsEnvironmentShortcut {",
            to: "if controlPreferences.showsDimShortcut {",
            in: source
        )
        #expect(quickActions.contains("clearEnvironmentSelectionAfterMenuDismissal()"))
        #expect(!quickActions.contains("onExpandAppleEnvironment:"))
        #expect(!quickActions.contains("expandAppleEnvironmentFromControls()"))
        #expect(!quickActions.contains("openAppleEnvironmentAfterMenuDismissal()"))
        #expect(quickActions.contains("dismissEnvironmentQuickMenu()"))
        #expect(quickActions.contains("isPresented: $isShowingEnvironmentQuickMenu"))
        #expect(!source.contains(".disabled(!canExpandAppleEnvironmentWindow)"))
        #expect(source.contains("private func applyAppleEnvironmentExpandedWindowGeometry()"))
        #expect(source.contains("private func requestAppleEnvironmentExpandedWindowGeometry(on windowScene: UIWindowScene)"))
        #expect(source.contains("visionGeometryTask = nil\n            return\n        }\n\n        requestAppleEnvironmentExpandedWindowGeometry(on: windowScene)"))
        #expect(source.contains("PlayerCinematicChromePolicy.appleEnvironmentExpandedWindowSize"))
        #expect(source.contains("PlayerAppleEnvironmentExpansionPolicy.hasReachedExpandedSize("))
        #expect(source.contains("for _ in 0..<PlayerAppleEnvironmentExpansionPolicy.observationAttempts"))
        #expect(source.contains("Task.sleep(for: PlayerAppleEnvironmentExpansionPolicy.observationInterval)"))
        #expect(source.contains("completeAppleEnvironmentExpansionIfReached(observedSize:"))
        #expect(source.contains("failAppleEnvironmentExpansion(error:"))
        #expect(source.contains("appleEnvironmentFreeformGeometryPreferences()"))
        let directExpansionBody = try functionBody(named: "expandAppleEnvironmentWindow", in: source)
        let cancelNormalGeometryRange = try requiredRange(of: "visionGeometryTask?.cancel()", in: directExpansionBody)
        let markPendingRange = try requiredRange(of: "pendingAppleEnvironmentWindowExpansion = true", in: directExpansionBody)
        let fixedExpansionRange = try requiredRange(of: "applyAppleEnvironmentExpandedWindowGeometry()", in: directExpansionBody)
        #expect(cancelNormalGeometryRange.lowerBound < markPendingRange.lowerBound)
        #expect(markPendingRange.lowerBound < fixedExpansionRange.lowerBound)
        let pendingGeometryGuard = try requiredRange(of: "if pendingAppleEnvironmentWindowExpansion", in: geometryBody)
        let normalFreeformRequest = try requiredRange(
            of: "windowScene.requestGeometryUpdate(appleEnvironmentFreeformGeometryPreferences())",
            in: geometryBody
        )
        #expect(pendingGeometryGuard.lowerBound < normalFreeformRequest.lowerBound)
        #expect(geometryBody.contains("visionGeometryTask?.cancel()"))
        #expect(geometryBody.contains("return"))
        let expansionFailureBody = try functionBody(named: "failAppleEnvironmentExpansion", in: source)
        #expect(expansionFailureBody.contains("requestGeometryUpdate(appleEnvironmentFreeformGeometryPreferences())"))
        let preparePlaybackBody = try functionBody(named: "preparePlayback", in: source)
        let activePlayerRange = try requiredRange(of: "appState.activeAVPlayer = player", in: preparePlaybackBody)
        let pendingExpandRange = try requiredRange(of: "expandPendingAppleEnvironmentWindowIfAvailable()", in: preparePlaybackBody)
        let presentationRange = try requiredRange(of: "applyVisionOSEnvironmentPresentationMode()", in: preparePlaybackBody)
        #expect(activePlayerRange.lowerBound < pendingExpandRange.lowerBound)
        #expect(pendingExpandRange.lowerBound < presentationRange.lowerBound)
        #expect(source.contains(".onChange(of: playerWindowScene) { _, _ in\n            expandPendingAppleEnvironmentWindowIfAvailable()"))
        let playerCoreBody = try section(
            from: "private var playerCore: some View {",
            to: "private var persistentSystemOverlayVisibility: Visibility {",
            in: source
        )
        let visualStageRange = try requiredRange(of: "playerVisualStage", in: playerCoreBody)
        let surfaceTreatmentRange = try requiredRange(of: "appleEnvironmentSurfaceTreatment", in: playerCoreBody)
        let subtitleOverlayRange = try requiredRange(of: "compatibilityCaptionOverlay", in: playerCoreBody)
        let controlsOverlayRange = try requiredRange(of: "controlsOverlay", in: playerCoreBody)
        #expect(visualStageRange.lowerBound < surfaceTreatmentRange.lowerBound)
        #expect(surfaceTreatmentRange.lowerBound < subtitleOverlayRange.lowerBound)
        #expect(surfaceTreatmentRange.lowerBound < controlsOverlayRange.lowerBound)
        #expect(!playerCoreBody.contains(".overlay {\n            appleEnvironmentSurfaceTreatment\n        }"))
        let visualStageBody = try section(
            from: "private var playerVisualStage: some View {",
            to: "private var playerSurfaceBackdrop: some View {",
            in: source
        )
        #expect(visualStageBody.contains("AnyView(playerSurface)"))
        #expect(visualStageBody.contains("ZStack"))
        #expect(visualStageBody.components(separatedBy: "AnyView(playerSurface)").count - 1 == 1)
        #expect(!visualStageBody.contains(".opacity(0.001)"))
        let playerSurfaceContentBody = try section(
            from: "private var playerSurfaceContent: some View {",
            to: "#endif\n\n    @ViewBuilder\n    private var playerSystemEnvironmentPickerEntries",
            in: source
        )
        #expect(!playerSurfaceContentBody.contains(".immersiveEnvironmentPicker"))
        #expect(source.contains("private var appleEnvironmentSurfaceTreatment: some View"))
        #expect(source.contains("if usesAppleEnvironmentChromeLayout"))
        #expect(source.contains("PlayerCinematicChromePolicy.appleEnvironmentSurfaceRimOpacity"))
        #expect(!source.contains("appleEnvironmentSurfaceTopSheen"))
        #expect(!source.contains("appleEnvironmentSurfaceSideReflection"))
        #expect(!source.contains("appleEnvironmentSurfaceLowerReflection"))
        #expect(!source.contains("appleEnvironmentSurfaceLowerShade"))
        #expect(source.contains("private var controlsDockBottomPadding: CGFloat {\n        dockPosition.bottomPadding"))
        #expect(source.contains("(isScrubbing ? scrubDockPosition : nil) ?? controlPreferences.position"))
        #expect(source.contains("PlayerCinematicChromePolicy.resolvedTransportCardMaxWidth("))
        #expect(source.contains(".onChange(of: appState.isImmersiveSpaceOpen)"))
        #expect(source.contains(".onChange(of: appState.activeEnvironment)"))
        #expect(source.contains(".onChange(of: appState.selectedEnvironmentAsset?.id)"))
        #expect(source.contains("applyVisionOSEnvironmentPresentationMode()"))
        #expect(source.contains("Free Resize"))
    }

    @Test
    func appleEnvironmentExpansionStateIsExplicitAndResetsOnEnvironmentSwitches() throws {
        let source = try playerViewSource()
        let expandBody = try functionBody(named: "expandAppleEnvironmentWindow", in: source)
        let resetBody = try functionBody(named: "resetAppleEnvironmentExpansionState", in: source)
        let closeBody = try functionBody(named: "closePlayer", in: source)
        let clearBody = try functionBody(named: "clearEnvironmentSelection", in: source)
        let openEnvironmentBody = try functionBody(named: "openEnvironment", in: source)
        let openCinemaBody = try functionBody(named: "openCinemaEnvironment", in: source)
        let closeStaleBody = try functionBody(named: "closeStalePlayerSceneForActiveSessionChange", in: source)

        #expect(!expandBody.contains("didExpandAppleEnvironmentWindow = true"))
        #expect(expandBody.contains("pendingAppleEnvironmentWindowExpansion = true"))
        let freeformRange = try requiredRange(of: "aspectRatioSelection = .freeform", in: expandBody)
        let presentationRange = try requiredRange(of: "applyAspectRatioPresentationMode()", in: expandBody)
        let geometryRange = try requiredRange(of: "applyAppleEnvironmentExpandedWindowGeometry()", in: expandBody)
        #expect(freeformRange.lowerBound < presentationRange.lowerBound)
        #expect(presentationRange.lowerBound < geometryRange.lowerBound)

        let completionBody = try functionBody(named: "completeAppleEnvironmentExpansionIfReached", in: source)
        let observedRange = try requiredRange(of: "PlayerAppleEnvironmentExpansionPolicy.hasReachedExpandedSize", in: completionBody)
        let acceptedRange = try requiredRange(of: "didExpandAppleEnvironmentWindow = true", in: completionBody)
        let relaxRange = try requiredRange(of: "appleEnvironmentFreeformGeometryPreferences()", in: completionBody)
        #expect(observedRange.lowerBound < acceptedRange.lowerBound)
        #expect(acceptedRange.lowerBound < relaxRange.lowerBound)

        #expect(resetBody.contains("pendingAppleEnvironmentWindowExpansion = false"))
        #expect(resetBody.contains("didExpandAppleEnvironmentWindow = false"))
        #expect(closeBody.contains("resetAppleEnvironmentExpansionState()"))
        #expect(closeStaleBody.contains("resetAppleEnvironmentExpansionState()"))
        #expect(clearBody.contains("resetAppleEnvironmentExpansionState()"))
        #expect(openEnvironmentBody.contains("resetAppleEnvironmentExpansionState()"))
        #expect(openCinemaBody.contains("resetAppleEnvironmentExpansionState()"))
    }

    @Test
    func customEnvironmentOpenFailureSettlesWithoutClearingPersistedSelection() throws {
        let body = try functionBody(named: "openImmersiveSpaceIfPossible", in: try playerViewSource())
        #expect(body.contains("await appState.performImmersiveOpen"))
        #expect(!body.contains("clearEnvironmentSelection"))
        let failure = try section(from: "case .systemFailure:", to: "case .userCancelled, .abandoned:", in: body)
        #expect(failure.contains("showTransientPlayerMessage(PlayerImmersiveTransitionPolicy.openFailedMessage(assetName: asset.name))"))
        #expect(containsIgnoringWhitespace(body, "case .userCancelled, .abandoned: break"))
        let state = try contents(of: "VPStudio/App/AppState.swift")
        let transaction = try functionBody(named: "performImmersiveOpen", in: state)
        let settle = try requiredRange(of: "if outcome != .opened { cancelImmersiveTransition() }", in: transaction)
        let publish = try requiredRange(of: "generation == dataMutationGeneration", in: transaction)
        #expect(settle.lowerBound < publish.lowerBound)
    }

    @Test
    func unavailableEnvironmentPreflightNeverDeletesOrDeselectsAnImport() throws {
        let body = try functionBody(named: "ensureEnvironmentAssetCanOpen", in: try playerViewSource())

        #expect(body.contains("assetAccess(for: asset)"))
        #expect(body.contains("PlayerImmersiveTransitionPolicy.assetAccessMessage(access, assetName: asset.name)"))
        #expect(body.contains("if access == .missing { await loadEnvironmentAssets() }"))
        #expect(!body.contains("deleteAsset("))
        #expect(!body.contains("clearEnvironmentSelection"))
        #expect(!body.contains("selectedEnvironmentAsset = nil"))
    }

    @Test
    func successfulEnvironmentCatalogLoadReconcilesStaleSelectedAsset() throws {
        let body = try functionBody(named: "loadEnvironmentAssets", in: try playerViewSource())

        #expect(body.contains("assets = try await appState.environmentCatalogManager.fetchAssets()"))
        #expect(body.contains("environmentAssets = []"))
        #expect(body.contains("appState.reconcileEnvironmentSelection(withLoadedAssets: assets)"))
        #expect(!body.contains("(try? await appState.environmentCatalogManager.fetchAssets()) ?? []"))

        let fetchRange = try requiredRange(
            of: "assets = try await appState.environmentCatalogManager.fetchAssets()",
            in: body
        )
        let loadedRange = try requiredRange(of: "environmentAssets = assets", in: body)
        let reconcileRange = try requiredRange(
            of: "appState.reconcileEnvironmentSelection(withLoadedAssets: assets)",
            in: body
        )
        let failureRange = try requiredRange(of: "environmentAssets = []", in: body)
        #expect(fetchRange.lowerBound < loadedRange.lowerBound)
        #expect(loadedRange.lowerBound < reconcileRange.lowerBound)
        #expect(failureRange.lowerBound < reconcileRange.lowerBound)
    }

    @Test
    func immersiveDismissActionsAreTrackedAndCanceledOnTeardown() throws {
        let source = try playerViewSource()

        #expect(source.contains("@State private var immersiveDismissTask: Task<Void, Never>?"))
        let dismissHandler = try section(
            from: "onDismiss: {",
            to: "))\n        #endif",
            in: source
        )
        #expect(dismissHandler.contains("recordImmersiveControlEvent(.dismiss)"))
        #expect(dismissHandler.contains("scheduleImmersiveDismiss(reason: .userInitiated)"))
        let recordRange = try requiredRange(of: "recordImmersiveControlEvent(.dismiss)", in: dismissHandler)
        let scheduleRange = try requiredRange(
            of: "scheduleImmersiveDismiss(reason: .userInitiated)",
            in: dismissHandler
        )
        #expect(recordRange.lowerBound < scheduleRange.lowerBound)
        #expect(!source.contains("onDismiss: { Task { await dismissImmersiveIfNeeded(reason: .userInitiated) } }"))

        let scheduleBody = try functionBody(named: "scheduleImmersiveDismiss", in: source)
        #expect(scheduleBody.contains("immersiveDismissTask?.cancel()"))
        #expect(scheduleBody.contains("immersiveDismissTask = Task { @MainActor in"))
        #expect(scheduleBody.contains("guard !Task.isCancelled else { return }"))
        #expect(scheduleBody.contains("await dismissImmersiveIfNeeded(reason: reason)"))
        // A started dismiss is joined, not cancel-and-recreated (double-dismiss fix).
        #expect(scheduleBody.contains("PlayerImmersiveTransitionPolicy.dismissSpawnDecision("))
        #expect(scheduleBody.contains("== .joinExisting"))
        #expect(scheduleBody.contains("immersiveDismissStarted = true"))
        #expect(scheduleBody.contains("if restoresMainWindow || immersiveDismissWantsMainWindowRestore"))
        #expect(!scheduleBody.contains("didDismiss"))
        let sceneSnapshot = try requiredRange(of: "PlayerSceneTeardownWaiter.BrowserReturnSnapshot(hasRetainedOrigin: hasRetainedOrigin)", in: scheduleBody)
        let launchDismiss = try requiredRange(of: "immersiveDismissTask = Task { @MainActor in", in: scheduleBody)
        let waitForMedia = try requiredRange(of: "await nativeMediaTeardownTask?.value", in: scheduleBody)
        let admission = try requiredRange(of: "browserReturnScenes.requiresWait(restoreRequested: restoresMainWindow || immersiveDismissWantsMainWindowRestore)", in: scheduleBody)
        let disconnection = try requiredRange(of: "await PlayerSceneTeardownWaiter.waitForDisconnection", in: scheduleBody)
        let restore = try requiredRange(of: "scheduleMainWindowRestoreIfNeeded()", in: scheduleBody)
        #expect(sceneSnapshot.lowerBound < launchDismiss.lowerBound)
        #expect(waitForMedia.lowerBound < admission.lowerBound)
        #expect(admission.lowerBound < disconnection.lowerBound && disconnection.lowerBound < restore.lowerBound)
        #expect(scheduleBody.contains("browserReturnScenes.sceneIDs.contains($0.session.persistentIdentifier)"))
        #expect(scheduleBody.contains("scheduleMainWindowRestoreIfNeeded()"))

        let closePlayerBody = try functionBody(named: "closePlayer", in: source)
        #expect(closePlayerBody.contains("cancelVisionLifecycleTasksOnClose()"))
        #expect(closePlayerBody.contains("scheduleImmersiveDismiss(reason: .playerClosed, restoresMainWindow: true)"))
        #expect(!closePlayerBody.contains("Task {\n            await dismissImmersiveIfNeeded(reason: .playerClosed)"))

        let closeCleanupBody = try functionBody(named: "cancelVisionLifecycleTasksOnClose", in: source)
        #expect(closeCleanupBody.contains("immersiveDismissTask?.cancel()"))
        #expect(closeCleanupBody.contains("immersiveDismissTask = nil"))

        let disappearBody = try section(
            from: ".onDisappear {",
            to: ".onReceive(NotificationCenter.default.publisher(for: .environmentsDidChange))",
            in: source
        )
        #expect(disappearBody.contains("immersiveDismissTask?.cancel()"))
        #expect(disappearBody.contains("immersiveDismissTask = nil"))
        #expect(disappearBody.contains("scheduleImmersiveDismiss(reason: .playerClosed, restoresMainWindow: true)"))
    }
}

private func playerViewSource() throws -> String {
    try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
}

private func subtitlePickerBody() throws -> String {
    try section(
        from: "private var subtitlePickerSheet: some View {",
        to: "private var audioPickerSheet: some View {",
        in: try playerViewSource()
    )
}

private func functionBody(named functionName: String, in source: String) throws -> String {
    guard let signatureRange = source.range(of: "func \(functionName)(") else {
        throw NSError(
            domain: "PlayerViewContractCoverageTests",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "Missing function: \(functionName)"]
        )
    }

    // Skip the entire parameter list; a default closure can contain braces
    // before the function body (and a closure type has its own parentheses).
    var parameterDepth = 1
    var endOfParameters = signatureRange.upperBound
    while endOfParameters < source.endIndex, parameterDepth > 0 {
        if source[endOfParameters] == "(" { parameterDepth += 1 }
        if source[endOfParameters] == ")" { parameterDepth -= 1 }
        endOfParameters = source.index(after: endOfParameters)
    }

    guard parameterDepth == 0, let openingBrace = source.range(
        of: "{",
        range: endOfParameters..<source.endIndex
    )?.lowerBound else {
        throw NSError(
            domain: "PlayerViewContractCoverageTests",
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
        domain: "PlayerViewContractCoverageTests",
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
            domain: "PlayerViewContractCoverageTests",
            code: 4,
            userInfo: [NSLocalizedDescriptionKey: "Missing section terminator: \(endToken)"]
        )
    }
    return String(source[startRange.upperBound..<endRange.lowerBound])
}

private func requiredRange(of token: String, in source: String) throws -> Range<String.Index> {
    guard let range = source.range(of: token) else {
        throw NSError(
            domain: "PlayerViewContractCoverageTests",
            code: 5,
            userInfo: [NSLocalizedDescriptionKey: "Missing token: \(token)"]
        )
    }
    return range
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
