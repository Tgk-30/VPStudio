import Foundation
import Testing
@testable import VPStudio

@Suite("Player View Runtime Policy Contracts - Error Presentation")
struct PlayerViewRuntimeErrorPresentationContractTests {
    @Test
    func runtimeErrorsUseSharedPlayerPresentationPolicy() throws {
        let source = try playerViewSource()

        #expect(source.contains("enum PlayerViewErrorPresentationPolicy"))
        #expect(source.contains("PlayerViewErrorPresentationPolicy.displayMessage(for: error)"))
        #expect(source.contains("errorDescription: error.localizedDescription") == false)
        #expect(source.contains("playbackError = error.localizedDescription") == false)
        #expect(source.contains("subtitleCatalogMessage = error.localizedDescription") == false)
    }
}

@Suite("Player View Runtime Policy Contracts - Autoplay")
struct PlayerViewRuntimeAutoplayPolicyContractTests {
    @Test
    func autoplayResolutionUsesStatePolicyForPreflightMessagesAndFinishOutcome() throws {
        let body = try functionBody(named: "autoPlayNextEpisodeIfPossible", in: playerViewSource())

        #expect(body.contains("switch PlayerViewStatePolicy.autoplayNextPreflight("))
        #expect(body.contains("isCancelled: Task.isCancelled"))
        #expect(body.contains("nextEpisode: queuedNextEpisode"))
        #expect(containsIgnoringWhitespace(
            body,
            """
            case .finishUnavailable:
                applyAutoPlayNextPromptState(
                    PlayerAutoplayNextPolicy.stateAfterFinishingResolution(
                        from: autoPlayNextPromptState,
                        outcome: .unavailable
                    )
                )
                autoPlayNextResolveTask = nil
                return
            case .proceed(let queuedEpisode):
                nextEpisode = queuedEpisode
                isShowingAutoPlayNextPrompt = true
                playbackMessage = PlayerViewStatePolicy.autoplayNextLoadingMessage(for: nextEpisode)
            """
        ))
        #expect(body.contains("PlayerViewStatePolicy.autoplayResolutionFinishOutcome("))
        #expect(body.contains("if autoPlayNextResolutionID == requestID"))
        #expect(body.contains("guard acceptsNextEpisodeResolution(requestID: requestID, sourceID: sourceID) else { return }"))
        #expect(body.contains("if isUserInitiated { return ownsTarget() }"))
        #expect(body.contains("confirmAutomaticAdvance(ownsPlayback: ownsAutomaticAdvance"))
        let authorityCheck = "guard await stillAllowsAdvance(), ownsTarget(), isUserInitiated || ownsAutomaticAdvance()"
        let firstCheck = try requiredRange(of: authorityCheck, in: body)
        let resolve = try requiredRange(of: "try await appState.continueQueuedPlayerEpisode(", in: body)
        let commit = try requiredRange(of: "try await adoptCheckedEpisodeTransition(nextEpisode,", in: body)
        #expect(firstCheck.lowerBound < resolve.lowerBound && resolve.upperBound < commit.lowerBound)
        if resolve.upperBound < commit.lowerBound {
            #expect(body[resolve.upperBound..<commit.lowerBound].contains(authorityCheck))
        }
        #expect(body[commit.upperBound...].contains("guard await stillAllowsAdvance() else { throw CancellationError() }"))
        let adoption = try section(from: "private func adoptCheckedEpisodeTransition(", to: "private func adoptEpisodeTransition(",
                                   in: playerViewSource())
        #expect(adoption.contains("guard ownsSelection(), adoptEpisodeTransition("))
        let recheck = try requiredRange(of: "try await confirmCommit()", in: adoption)
        let expanded = try requiredRange(of: "try adopt(prepared)", in: adoption)
        #expect(recheck.upperBound < expanded.lowerBound)
        #expect(adoption.contains("try adopt(nil)"))
        #expect(body.contains("hasQueuedNextEpisode: queuedNextEpisode != nil"))
        #expect(body.contains("PlayerViewStatePolicy.autoplayNextFailureCopy("))
        // Failures stay in the actionable Up Next card. A duplicate transient
        // toast covered that card on the native largest-text surface.
        #expect(body.contains("playbackMessage = failureCopy.status"))
        #expect(body.contains("autoPlayNextError = failureCopy.detail"))
        #expect(!body.contains("showTransientPlayerMessage("))
        #expect(!body.contains("guard let nextEpisode = queuedNextEpisode else { return }"))

        let preflightRange = try requiredRange(
            of: "switch PlayerViewStatePolicy.autoplayNextPreflight(",
            in: body
        )
        let loadingMessageRange = try requiredRange(
            of: "playbackMessage = PlayerViewStatePolicy.autoplayNextLoadingMessage(for: nextEpisode)",
            in: body
        )
        let deferRange = try requiredRange(of: "defer {", in: body)
        let finishOutcomeRange = try requiredRange(
            of: "PlayerViewStatePolicy.autoplayResolutionFinishOutcome(",
            in: body
        )
        let failureMessageRange = try requiredRange(
            of: "let failureCopy = PlayerViewStatePolicy.autoplayNextFailureCopy(",
            in: body
        )

        #expect(preflightRange.lowerBound < loadingMessageRange.lowerBound)
        #expect(loadingMessageRange.lowerBound < deferRange.lowerBound)
        #expect(deferRange.lowerBound < finishOutcomeRange.lowerBound)
        #expect(finishOutcomeRange.lowerBound < failureMessageRange.lowerBound)
    }
}

@Suite("Player View Runtime Policy Contracts - Audio")
struct PlayerViewRuntimeAudioPolicyContractTests {
    @Test
    func avPlayerPreparationGuardsDelayedTrackRefreshWithTheSharedAudioPolicy() throws {
        let source = try playerViewSource()
        let body = try section(
            from: "// Torrent/direct streams may not expose audio tracks immediately.",
            to: "await loadChapters(from: player)",
            in: source
        )

        #expect(body.contains("audioTrackRefreshTask?.cancel()"))
        #expect(body.contains("audioTrackRefreshTask = Task { @MainActor in"))
        #expect(body.contains("try? await Task.sleep(for: .milliseconds(2000))"))
        #expect(body.contains("Self.audioTrackRefreshShouldRun("))
        #expect(body.contains("requestedStreamID: streamID"))
        #expect(body.contains("currentStreamID: currentStream.id"))
        #expect(body.contains("await refreshAVMediaOptions(for: player)"))

        let sleepRange = try requiredRange(
            of: "try? await Task.sleep(for: .milliseconds(2000))",
            in: body
        )
        let guardRange = try requiredRange(of: "Self.audioTrackRefreshShouldRun(", in: body)
        let refreshRange = try requiredRange(of: "await refreshAVMediaOptions(for: player)", in: body)

        #expect(sleepRange.lowerBound < guardRange.lowerBound)
        #expect(guardRange.lowerBound < refreshRange.lowerBound)
    }

    @Test
    func ksTrackRefreshLoopUsesSharedDelaysAndCoordinatorGuardsBeforeRefreshingAudioAndSubtitles() throws {
        let body = try functionBody(named: "scheduleKSTrackRefresh", in: playerViewSource())

        #expect(body.contains("for delay in PlayerViewStatePolicy.scheduledKSTrackRefreshDelaysMilliseconds()"))
        #expect(body.contains("PlayerViewStatePolicy.shouldRunScheduledKSTrackRefresh("))
        #expect(body.contains("requestedStreamID: stream.id"))
        #expect(body.contains("currentStreamID: currentStream.id"))
        #expect(body.contains("hasCurrentCoordinator: playbackSession.map(isCurrentPlaybackSession) ?? false"))
        #expect(body.contains("refreshKSAudioTracks(from: coordinator)"))
        #expect(body.contains("refreshKSSubtitleTracks(from: coordinator)"))
        #expect(body.contains("subtitleTrackRefreshTask = nil"))

        let delayRange = try requiredRange(
            of: "PlayerViewStatePolicy.scheduledKSTrackRefreshDelaysMilliseconds()",
            in: body
        )
        let guardRange = try requiredRange(
            of: "PlayerViewStatePolicy.shouldRunScheduledKSTrackRefresh(",
            in: body
        )
        let audioRange = try requiredRange(of: "refreshKSAudioTracks(from: coordinator)", in: body)
        let subtitleRange = try requiredRange(of: "refreshKSSubtitleTracks(from: coordinator)", in: body)

        #expect(delayRange.lowerBound < guardRange.lowerBound)
        #expect(guardRange.lowerBound < audioRange.lowerBound)
        #expect(audioRange.lowerBound < subtitleRange.lowerBound)
    }
}

@Suite("Player View Runtime Policy Contracts - Subtitles")
struct PlayerViewRuntimeSubtitlePolicyContractTests {
    @Test func automaticSubtitleFailureCannotReplaceManualSearchFeedback() throws {
        let source = try playerViewSource()
        let automaticLoad = try functionBody(named: "performAutomaticSubtitleLoad", in: source)
        let pendingInstall = try functionBody(named: "installPendingAutomaticSubtitleIfCurrent", in: source)
        for body in [automaticLoad, pendingInstall] {
            #expect(body.contains("automaticSubtitleNotice ="))
            #expect(!body.contains("subtitleCatalogMessage ="))
        }

        let manualReset = try functionBody(named: "resetSubtitleCatalogForNewSearch", in: source)
        let automaticReset = try functionBody(named: "resetAutomaticSubtitleLoadState", in: source)
        #expect(!manualReset.contains("automaticSubtitleNotice"))
        #expect(automaticReset.contains("automaticSubtitleNotice = nil"))

        let window = try section(from: "private var subtitlePickerSheet:", to: "private var windowSubtitleCatalogPresentation:", in: source)
        let results = try functionBody(named: "windowSubtitleCatalogPage", in: source)
        let room = try functionBody(named: "immersiveSubtitleCatalogAccess", in: source)
        #expect(window.contains("PlayerAutomaticSubtitleNotice(message: automaticSubtitleNotice)"))
        #expect(!results.contains("automaticSubtitleNotice"))
        #expect(room.contains("message: ownsSearch() || ownsDownload() ? subtitleCatalogMessage : nil"))
        #expect(room.contains("automaticNotice: automaticSubtitleNotice"))
        let roomView = try contents(of: "VPStudio/Views/Immersive/ImmersiveSubtitleCatalogView.swift")
        #expect(roomView.contains("!snapshot.didSearch, let notice = snapshot.automaticNotice"))
    }

    @Test func automaticCatalogWorkDoesNotBlockEitherDecoderOrPublishDuringExpansion() throws {
        let source = try playerViewSource()
        let preparation = try functionBody(named: "preparePlayback", in: source)
        #expect(preparation.components(separatedBy: "scheduleAutomaticSubtitleLoad(for: stream)").count == 3)
        #expect(!preparation.contains("await scheduleAutomaticSubtitleLoad"))
        #expect(!preparation.contains("await performAutomaticSubtitleLoad"))
        let publish = try functionBody(named: "installOrDeferAutomaticSubtitle", in: source)
        let deferResult = try requiredRange(of: "pendingAutomaticSubtitle = .init(", in: publish)
        let install = try requiredRange(of: "try installDownloadedSubtitle(", in: publish)
        #expect(deferResult.lowerBound < install.lowerBound)
        #expect(publish.contains("guard windowedSubtitleControlsAvailable"))
        let restore = try functionBody(named: "installPendingAutomaticSubtitleIfCurrent", in: source)
        #expect(restore.contains("trackSourceRevision == pending.sourceRevision"))
        #expect(restore.contains("titlePlaybackPreferences.subtitle == pending.savedTrack"))
        #expect(restore.contains("!item.currentMediaSelection.mediaSelectionCriteriaCanBeAppliedAutomatically"))
        #expect(restore.contains("defer { discardPendingAutomaticSubtitle() }"))
        let reset = try functionBody(named: "resetAutomaticSubtitleLoadState", in: source)
        let manual = try functionBody(named: "cancelAutomaticSubtitleLoadForManualSelection", in: source)
        #expect(reset.contains("discardPendingAutomaticSubtitle()"))
        #expect(manual.contains("resetAutomaticSubtitleLoadState()"))
    }

    @Test func aSameLanguageEmbeddedOptionCannotCancelAnUnfinishedFileRestore() throws {
        let source = try playerViewSource()
        let restore = try functionBody(named: "restoreTitleSubtitlePreference", in: source)
        let off = try requiredRange(of: "if titlePlaybackPreferences.subtitlesOff == true", in: restore)
        let pin = try requiredRange(of: "titlePlaybackPreferences.subtitle?.catalogFingerprint != nil", in: restore)
        let wait = try requiredRange(of: "automaticSubtitleLoadCompletedStreamID != currentStream.id || pendingAutomaticSubtitle != nil", in: restore)
        let embedded = try requiredRange(of: "let candidates =", in: restore)
        #expect(off.upperBound < pin.lowerBound && pin.upperBound < wait.lowerBound && wait.upperBound < embedded.lowerBound)
        let automatic = try functionBody(named: "scheduleAutomaticSubtitleLoad", in: source)
        let completed = try requiredRange(of: "automaticSubtitleLoadCompletedStreamID = stream.id", in: automatic)
        let fallback = try requiredRange(of: "restoreTitleSubtitlePreference()", in: automatic)
        try #require(completed.upperBound < fallback.lowerBound)
        let checks = automatic[completed.upperBound..<fallback.lowerBound]
        #expect(checks.contains("pendingAutomaticSubtitle == nil, !engine.hasSelectedLoadedTextSubtitle"))
        #expect(checks.contains("currentStream.id == stream.id, subtitleSelectionMode == .automaticPreferred"))
        #expect(checks.contains("windowedSubtitleControlsAvailable"))
        let lookup = try functionBody(named: "performAutomaticSubtitleLoad", in: source)
        #expect(lookup.contains("subtitle: \\.subtitle, catalogKey: \\.playbackLibraryKey"))
    }

    @Test
    func automaticSubtitleLoaderRoutesThroughPreflightAndStaleMutationGuards() throws {
        let source = try playerViewSource()
        let wrapper = try functionBody(named: "scheduleAutomaticSubtitleLoad", in: source)
        let body = try functionBody(named: "performAutomaticSubtitleLoad", in: source)

        #expect(wrapper.contains("automaticSubtitleLoadCompletedStreamID != stream.id"))
        #expect(wrapper.contains("automaticSubtitleLoadStreamID != stream.id"))
        #expect(wrapper.contains("automaticSubtitleLoadTask = Task"))
        #expect(!source.contains("await automaticSubtitleLoadTask"))
        #expect(wrapper.contains("guard automaticSubtitleLoadMutationID == mutationID"))
        #expect(wrapper.contains("automaticSubtitleLoadMutationID = mutationID"))

        #expect(body.contains("let preflight = PlayerViewStatePolicy.autoSubtitlePreflight("))
        #expect(body.contains("guard case .download(let request) = preflight else { return }"))
        #expect(body.contains("let service = resolvedSubtitleService(apiKey: request.apiKey)"))
        #expect(body.contains("lookup.search(using: service, languages: request.languages)"))
        #expect(body.contains("let preferredLanguages = Self.automaticSubtitleLanguageCodes("))
        for provider in ["direct", "server"] {
            let install = try requiredRange(
                of: "installFirstAutomaticSubtitle(entries.map(PlayerSubtitleCatalogCandidate.\(provider)),", in: body
            )
            #expect(body[install.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
                .hasPrefix("languages: preferredLanguages, videoFileName: stream.fileName, episodeClock: episodeClock,"))
        }
        let automaticCommit = try functionBody(named: "installFirstAutomaticSubtitle", in: source)
        #expect(automaticCommit.contains("ExternalSubtitleDownloadTransaction.validateAndCommitFirstAutomatic"))
        #expect(automaticCommit.contains("prefersSDH: systemClosedCaptioningEnabled"))
        #expect(automaticCommit.contains("episodeClock: episodeClock"))
        #expect(automaticCommit.contains("preserving: downloadedSubtitleFileURL, isCurrent: isCurrent"))
        #expect(body.contains("lookup.downloadSavedMatch(using: service, savedTrack: savedTrack,"))
        #expect(body.contains("PlayerSubtitlePolicy.savedCatalogMatch(in: entries, savedTrack: savedTrack,"))
        #expect(body.contains("titlePlaybackPreferences.subtitlesOff != true && titlePlaybackPreferences.subtitle == savedTrack"))
        #expect(body.contains("isCurrent: ownsAutomaticChoice"))
        #expect(body.contains("languages: request.languages"))
        #expect(body.contains("Self.automaticSubtitleMutationShouldRun("))
        #expect(body.contains("requestedStreamID: stream.id"))
        #expect(body.contains("currentStreamID: currentStream.id"))
        #expect(body.contains("usesAutomaticSelection: subtitleSelectionMode == .automaticPreferred"))
        #expect(body.contains("PlayerSubtitleServicePolicy.automaticDownloadFailureMessage("))
        #expect(body.contains("ExternalSubtitleDownloadTransaction.validateAndCommit("))
        #expect(body.contains("try installOrDeferAutomaticSubtitle(prepared, file: file, key: catalogKey, stream: stream)"))
        #expect(automaticCommit.contains("try installOrDeferAutomaticSubtitle(prepared, file: file, key: key, stream: currentStream)"))
        #expect(!body.contains("clearKSSubtitleSelection()"))

        let preflightRange = try requiredRange(
            of: "let preflight = PlayerViewStatePolicy.autoSubtitlePreflight(",
            in: body
        )
        let serviceRange = try requiredRange(
            of: "let service = resolvedSubtitleService(apiKey: request.apiKey)",
            in: body
        )
        let initialMutationGuardRange = try requiredRange(
            of: "Self.automaticSubtitleMutationShouldRun(",
            in: body
        )
        let bodyAfterService = String(body[serviceRange.upperBound..<body.endIndex])
        let postServiceMutationGuardRange = try requiredRange(
            of: "guard ownsAutomaticChoice() else { return }",
            in: bodyAfterService
        )
        let postServiceFailureMessageRange = try requiredRange(
            of: "PlayerSubtitleServicePolicy.automaticDownloadFailureMessage(",
            in: bodyAfterService
        )

        #expect(initialMutationGuardRange.lowerBound < preflightRange.lowerBound)
        #expect(preflightRange.lowerBound < serviceRange.lowerBound)
        #expect(postServiceMutationGuardRange.lowerBound < postServiceFailureMessageRange.lowerBound)
    }

    @Test
    func subtitleCatalogRefreshSwitchesOverPreflightBeforeSearchingAndFilteringResults() throws {
        let body = try functionBody(named: "refreshSubtitleCatalog", in: playerViewSource())

        #expect(body.contains("Self.subtitleMutationShouldRun("))
        #expect(body.contains("requestedStreamID: requestedStreamID"))
        #expect(body.contains("currentStreamID: currentStream.id"))
        #expect(body.contains("requestedMutationID: mutationID"))
        #expect(body.contains("activeMutationID: subtitleCatalogMutationID"))
        #expect(body.contains("let preflight = PlayerViewStatePolicy.subtitleCatalogPreflight("))
        #expect(body.contains("case .missingAPIKey(let message):"))
        #expect(body.contains("case .emptyQuery(let message):"))
        #expect(body.contains("case .search(let lookupRequest):"))
        #expect(body.contains("subtitleCandidates = []"))
        #expect(body.contains("subtitleCatalogMessage = message"))
        #expect(body.contains("recordSubtitleRuntimeState()"))
        #expect(body.contains("let service = resolvedSubtitleService(apiKey: request.apiKey)"))
        #expect(body.contains("guard let baseLookup = subtitleCatalogLookup(for: stream)"))
        #expect(body.contains("baseLookup.replacingTitleQuery(manualTitle, for: provider)"))
        #expect(body.contains("lookup.search(using: service, languages: requestedLanguage.codes(preferred: request.languages))"))
        #expect(body.contains("requestedLanguage == subtitleCatalogLanguage"))
        #expect(body.contains("candidates = await PlayerSubtitleServicePolicy.rankManualCatalogPage(page, videoFileName: stream.fileName)"))
        #expect(body.contains("subtitleCatalogMessage = PlayerSubtitleServicePolicy.catalogResultMessage("))

        let initialGuardRange = try requiredRange(of: "Self.subtitleMutationShouldRun(", in: body)
        let loadingRange = try requiredRange(of: "isRefreshingSubtitleCatalog = true", in: body)
        let preflightRange = try requiredRange(
            of: "let preflight = PlayerViewStatePolicy.subtitleCatalogPreflight(",
            in: body
        )
        let switchRange = try requiredRange(of: "switch preflight {", in: body)
        let preSwitchBody = try section(
            from: "isRefreshingSubtitleCatalog = true",
            to: "switch preflight {",
            in: body
        )
        let serviceRange = try requiredRange(
            of: "let service = resolvedSubtitleService(apiKey: request.apiKey)",
            in: body
        )
        let filterRange = try requiredRange(
            of: "candidates = await PlayerSubtitleServicePolicy.rankManualCatalogPage(page, videoFileName: stream.fileName)",
            in: body
        )

        #expect(initialGuardRange.lowerBound < loadingRange.lowerBound)
        #expect(preflightRange.lowerBound < switchRange.lowerBound)
        #expect(preSwitchBody.contains("Self.subtitleMutationShouldRun("))
        #expect(switchRange.lowerBound < serviceRange.lowerBound)
        #expect(serviceRange.lowerBound < filterRange.lowerBound)
    }

    @Test
    func subtitleCatalogRefreshDoesNotClearLoadingOrPreflightStateForStaleStreams() throws {
        let body = try functionBody(named: "refreshSubtitleCatalog", in: playerViewSource())
        let deferBody = try section(
            from: "defer {",
            to: "let rawAPIKey",
            in: body
        )
        let preflightMutationBody = try section(
            from: "let request: PlayerViewStatePolicy.SubtitleLookupRequest",
            to: "let service = resolvedSubtitleService(apiKey: request.apiKey)",
            in: body
        )

        #expect(deferBody.contains("Self.subtitleMutationShouldRun("))
        #expect(deferBody.contains("isRefreshingSubtitleCatalog = false"))
        #expect(preflightMutationBody.contains("guard !Task.isCancelled"))
        #expect(preflightMutationBody.contains("Self.subtitleMutationShouldRun("))
        #expect(preflightMutationBody.contains("subtitleCandidates = []"))
        #expect(preflightMutationBody.contains("subtitleCatalogMessage = message"))

        let guardRange = try requiredRange(of: "Self.subtitleMutationShouldRun(", in: preflightMutationBody)
        let messageRange = try requiredRange(of: "subtitleCatalogMessage = message", in: preflightMutationBody)
        #expect(guardRange.lowerBound < messageRange.lowerBound)
    }

    @Test func serverSubtitleRankingKeepsTheAuthorizedEntriesAndCurrentSearchOwner() throws {
        let body = try functionBody(named: "refreshYAWFSubtitleCatalog", in: playerViewSource())
        let fetch = try requiredRange(of: "let matches = try await appState.yawfStreamClient.searchSubtitleCatalog", in: body)
        let rank = try requiredRange(of: "SubtitleReleaseNameMatch.prioritize(matches, for: stream.fileName, subtitle: \\.subtitle)", in: body)
        #expect(fetch.lowerBound < rank.lowerBound)
        #expect(body[fetch.lowerBound..<rank.lowerBound].contains("guard isCurrent() else { return }"))
        #expect(body[rank.lowerBound...].contains(".map(PlayerSubtitleCatalogCandidate.server)"))
    }

    @Test
    func subtitleDownloadHonorsPreflightCasesAndCleansLocalFilesOnStaleMutations() throws {
        let source = try playerViewSource()
        let body = try functionBody(named: "downloadAndSelectSubtitle", in: source)

        #expect(body.contains("let preflight = PlayerViewStatePolicy.subtitleDownloadPreflight("))
        #expect(body.contains("case .skip:"))
        #expect(body.contains("case .unsupported(let message):"))
        #expect(body.contains("case .missingAPIKey(let message):"))
        #expect(body.contains("case .download(let resolvedAPIKey, let resolvedFileID):"))
        #expect(body.contains("subtitleCatalogMessage = message"))
        #expect(body.contains("recordSubtitleRuntimeState()"))
        #expect(body.contains("let service = resolvedSubtitleService(apiKey: apiKey)"))
        #expect(body.contains("content = try await service.downloadSubtitle(fileId: fileID, language: subtitle.language)"))
        #expect(body.contains("content = try await appState.yawfStreamClient.fetchSubtitleCatalogEntry(serverEntry)"))
        #expect(body.contains("let localURL = try writeExternalSubtitle(content: content, source: subtitle)"))
        #expect(body.contains("Self.subtitleMutationShouldRun("))
        #expect(body.contains("ExternalSubtitleDownloadTransaction.validateAndCommit("))
        #expect(body.contains("activeMutationID: subtitleDownloadMutationID"))
        #expect(!body.contains("clearKSSubtitleSelection()"))
        #expect(!body.contains("removeItem"))

        let preflightRange = try requiredRange(
            of: "let preflight = PlayerViewStatePolicy.subtitleDownloadPreflight(",
            in: body
        )
        let serviceRange = try requiredRange(
            of: "let service = resolvedSubtitleService(apiKey: apiKey)",
            in: body
        )
        let writeRange = try requiredRange(
            of: "let localURL = try writeExternalSubtitle(content: content, source: subtitle)",
            in: body
        )
        let bodyAfterWrite = String(body[writeRange.upperBound..<body.endIndex])
        let mutationGuardRange = try requiredRange(of: "Self.subtitleMutationShouldRun(", in: bodyAfterWrite)
        let installRange = try requiredRange(
            of: "try installDownloadedSubtitle(prepared, file: file, key: catalogKey)",
            in: bodyAfterWrite
        )

        #expect(preflightRange.lowerBound < serviceRange.lowerBound)
        #expect(serviceRange.lowerBound < writeRange.lowerBound)
        #expect(mutationGuardRange.lowerBound < installRange.lowerBound)

        let install = try functionBody(named: "installDownloadedSubtitle", in: source)
        let admission = try requiredRange(of: "try engine.addPreparedExternalSubtitle(prepared, key: key)", in: install)
        let activateTrack = try requiredRange(of: "activateLoadedSubtitleTrack(trackID)", in: install)
        let priorFileRemoval = try requiredRange(of: "try? FileManager.default.removeItem(at: previousFile)", in: install)
        #expect(admission.lowerBound < activateTrack.lowerBound)
        #expect(activateTrack.lowerBound < priorFileRemoval.lowerBound)
    }

    @Test func allLoadedTextSelectionsReleaseThePreviousCaptionRenderer() throws {
        let source = try playerViewSource()
        let picker = try functionBody(named: "selectExternalSubtitle", in: source)
        let install = try functionBody(named: "installDownloadedSubtitle", in: source)
        #expect(picker.contains("activateLoadedSubtitleTrack(index)"))
        #expect(install.contains("activateLoadedSubtitleTrack(trackID)"))

        let activation = try functionBody(named: "activateLoadedSubtitleTrack", in: source)
        let bitmap = try requiredRange(of: "clearNativeBitmapSubtitle()", in: activation)
        let native = try requiredRange(of: "retainSubtitleChoiceDuringNativePausedSeek(nil, in: avSubtitleGroup)", in: activation)
        let compatibility = try requiredRange(of: "clearKSSubtitleSelection()", in: activation)
        let loaded = try requiredRange(of: "engine.selectSubtitleTrack(trackID)", in: activation)
        #expect(bitmap.lowerBound < loaded.lowerBound)
        #expect(native.lowerBound < loaded.lowerBound)
        #expect(compatibility.lowerBound < loaded.lowerBound)
        let clearBitmap = try functionBody(named: "clearNativeBitmapSubtitle", in: source)
        #expect(clearBitmap.contains("subtitleExpansionRecovery = nil"))
        #expect(clearBitmap.contains("nativeBitmapSubtitle.reset()"))
    }

    @Test func fileImportCancelIsScopedToTheDisplayedReadAndKeepsTheMenuOpen() throws {
        let source = try playerViewSource()
        let presentation = try section(from: "private var subtitleFileImportSection:", to: "private func presentSubtitleFileImporter()", in: source)
        #expect(presentation.contains("let readingRequest = subtitleFileImportTask != nil ? subtitleFileImportRequest : nil"))
        #expect(presentation.contains("cancelReading: readingRequest.map { request in { cancelSubtitleFileRead(request) } }"))

        let cancellation = try functionBody(named: "cancelSubtitleFileRead", in: source)
        let owner = try requiredRange(of: "guard subtitleFileImportRequest == request, subtitleFileImportTask != nil else { return }", in: cancellation)
        let cancel = try requiredRange(of: "retireSubtitleFileImport()", in: cancellation)
        #expect(owner.lowerBound < cancel.lowerBound)
        #expect(!cancellation.contains("closeSubtitlePicker"))
        #expect(!cancellation.contains("selectSubtitlesOff"))
        #expect(!cancellation.contains("cancelEmbeddedTextCopy"))
        let retire = try functionBody(named: "retireSubtitleFileImport", in: source)
        let release = try requiredRange(of: "subtitleFileImportRequest = nil", in: retire)
        let stop = try requiredRange(of: "subtitleFileImportTask?.cancel()", in: retire)
        #expect(release.lowerBound < stop.lowerBound)

        let section = try contents(of: "VPStudio/Views/Windows/Player/PlayerSubtitleFileImportSection.swift")
        #expect(section.contains("SubtitleCatalogPendingRow(operation: .fileImport, cancel: cancelReading)"))
    }

    @Test
    func replacingSubtitleWorkClearsThePreviousDownloadIndicatorBeforePreflight() throws {
        let source = try playerViewSource()
        let scheduler = try functionBody(named: "scheduleSubtitleDownload", in: source)
        let cancellation = try functionBody(named: "cancelSubtitleDownloadTask", in: source)
        let pending = try functionBody(named: "cancelPendingSubtitleDownload", in: source)
        let cancel = try requiredRange(of: "cancelSubtitleDownloadTask()", in: scheduler)
        let reuse = try requiredRange(of: "if serverEntry == nil, let loadedID, selectExternalSubtitle(index: loadedID)", in: scheduler)
        let limit = try requiredRange(of: "guard loadedID != nil || engine.hasSpaceForAnotherSourceSubtitle", in: scheduler)
        let newAttempt = try requiredRange(of: "subtitleDownloadMutationID = mutationID", in: scheduler)
        #expect(cancel.lowerBound < newAttempt.lowerBound)
        #expect(cancel.lowerBound < reuse.lowerBound && reuse.lowerBound < limit.lowerBound && limit.lowerBound < newAttempt.lowerBound)
        #expect(cancellation.contains("cancelPendingSubtitleDownload()"))
        #expect(pending.contains("subtitleDownloadMutationID = nil"))
        #expect(pending.contains("isDownloadingSubtitle = false"))
        let busy = try requiredRange(of: "isDownloadingSubtitle = true", in: scheduler)
        let task = try requiredRange(of: "subtitleDownloadTask = Task {", in: scheduler)
        #expect(newAttempt.lowerBound < busy.lowerBound)
        #expect(busy.lowerBound < task.lowerBound)
    }

    @Test
    func closingSubtitlesRetiresOutstandingWorkAtThePresentationBoundary() throws {
        let source = try playerViewSource()
        let binding = try section(from: "private var subtitlePickerPresentation:", to: "private func closeSubtitlePicker()", in: source)
        let close = try functionBody(named: "closeSubtitlePicker", in: source)
        let catalog = try functionBody(named: "cancelSubtitleCatalogRefresh", in: source)
        let download = try functionBody(named: "cancelSubtitleDownloadTask", in: source)
        let pending = try functionBody(named: "cancelPendingSubtitleDownload", in: source)
        let sheet = try section(from: "private var subtitlePickerSheet:", to: "private var windowSubtitleCatalogPresentation:", in: source)
        let findPage = try functionBody(named: "windowSubtitleCatalogPage", in: source)
        let manage = try section(from: "private var manageLoadedSubtitleTracks:", to: "private var audioPickerOptions:", in: source)
        let library = try section(from: "struct PlayerLoadedSubtitleLibraryView: View {", to: "struct PlayerLoadedSubtitleRemovalReview:",
                                  in: contents(of: "VPStudio/Views/Windows/Player/PlayerSubtitleFileImportSection.swift"))

        #expect(source.contains(".sheet(isPresented: subtitlePickerPresentation)"))
        #expect(binding.contains("else { closeSubtitlePicker() }"))
        #expect(sheet.contains("Button(action: closeSubtitlePicker)"))
        #expect(sheet.contains(#"Button("Done", action: closeSubtitlePicker)"#))
        #expect(findPage.contains(#"Button("Done", action: closeSubtitlePicker)"#))
        #expect(manage.contains("PlayerLoadedSubtitleLibraryView("))
        #expect(manage.contains("close: closeSubtitlePicker"))
        #expect(library.contains(#"Button("Close", action: close).accessibilityLabel("Close subtitle menu")"#))
        let hidden = try requiredRange(of: "isShowingSubtitlePicker = false", in: close)
        let retirePage = try requiredRange(of: "windowSubtitleCatalogRoute = nil", in: close)
        let stopSearch = try requiredRange(of: "cancelSubtitleCatalogRefresh()", in: close)
        let stopDownload = try requiredRange(of: "cancelSubtitleDownloadTask()", in: close)
        #expect(retirePage.lowerBound < stopSearch.lowerBound && retirePage.lowerBound < stopDownload.lowerBound)
        #expect(stopSearch.lowerBound < hidden.lowerBound && stopDownload.lowerBound < hidden.lowerBound)
        #expect(download.contains("cancelSubtitleFileImport()"))
        #expect(!close.contains("cancelAutomaticSubtitleLoad"))
        #expect(!close.contains("selectSubtitleTrack"))

        let catalogIdentity = try requiredRange(of: "subtitleCatalogMutationID = nil", in: catalog)
        let catalogCancel = try requiredRange(of: "subtitleCatalogTask?.cancel()", in: catalog)
        #expect(catalogIdentity.lowerBound < catalogCancel.lowerBound)
        let downloadIdentity = try requiredRange(of: "subtitleDownloadMutationID = nil", in: pending)
        let downloadCancel = try requiredRange(of: "subtitleDownloadTask?.cancel()", in: pending)
        #expect(downloadIdentity.lowerBound < downloadCancel.lowerBound)
        #expect(!pending.contains("subtitleCandidates ="))
        #expect(!pending.contains("cancelSubtitleFileImport"))
    }

    @Test
    func pendingSubtitleActionsOwnTheirVisibleRequestAndCannotCancelAReplacement() throws {
        let source = try playerViewSource()
        let page = try functionBody(named: "windowSubtitleCatalogPage", in: source)
        let search = try section(from: "SubtitleCatalogPendingRow(operation: .search)", to: "} else if subtitleCandidates.isEmpty", in: page)
        let download = try section(from: "SubtitleCatalogPendingRow(operation: .download)", to: "if !isRefreshingSubtitleCatalog, !subtitleCandidates.isEmpty", in: page)
        let selector = try functionBody(named: "scheduleSubtitleCatalogRefresh", in: source)
        let downloader = try functionBody(named: "scheduleSubtitleDownload", in: source)
        #expect(search.contains("guard ownsPage(), isRefreshingSubtitleCatalog, subtitleCatalogMutationID == requestID else { return }"))
        #expect(search.contains("cancelSubtitleCatalogRefresh()"))
        #expect(download.contains("guard ownsPage(), isDownloadingSubtitle, subtitleDownloadMutationID == requestID else { return }"))
        #expect(download.contains("cancelPendingSubtitleDownload()"))
        #expect(selector.contains("if subtitleCatalogMutationID == mutationID { subtitleCatalogTask = nil }"))
        #expect(downloader.contains("if subtitleDownloadMutationID == mutationID { subtitleDownloadTask = nil }"))
    }
}

@Suite("Player View Runtime Policy Contracts - Subtitle Timing")
struct PlayerViewSubtitleTimingContractTests {
    @Test func loadedTrackNudgesAreScopedAndOnlyAnExplicitActionPromotesTheDefault() throws {
        let source = try playerViewSource()
        let start = try #require(source.range(of: "private var subtitleSyncSection: some View"))
        let end = try #require(source.range(of: "private func refreshSubtitleTimingPresentation()", range: start.upperBound..<source.endIndex))
        let pane = String(source[start.lowerBound..<end.lowerBound])
        #expect(pane.contains("currentStream.id == streamID && trackSourceRevision == revision"))
        #expect(pane.contains("selection == engine.externalSubtitleTimingSelection"))
        let nudge = try section(from: "onChange: { milliseconds in", to: "onUseTitleDefault:", in: pane)
        #expect(nudge.contains("guard ownsTiming(), subtitleTitleDefaultSave.phase(for: selection) != .saving"))
        #expect(nudge.contains("engine.setExternalSubtitleTiming(milliseconds, for: selection)"))
        #expect(!nudge.contains("applySubtitleOffset"))
        let reset = try section(from: "onUseTitleDefault:", to: "onSaveTitleDefault:", in: pane)
        #expect(reset.contains("engine.setExternalSubtitleTiming(nil, for: selection)"))
        #expect(!reset.contains("applySubtitleOffset"))
        let save = try section(from: "onSaveTitleDefault:", to: "} else if engine.selectedSubtitleTrack < 0", in: pane)
        #expect(save.contains("guard ownsTiming() else { return }"))
        #expect(save.contains("saveExternalSubtitleTimingAsTitleDefault(for: selection)"))
        let promotion = try functionBody(named: "saveExternalSubtitleTimingAsTitleDefault", in: source)
        #expect(promotion.contains("guard !guestModeEnabled, let key = subtitleSyncTitleKey"))
        #expect(promotion.contains("!current.usesTitleDefault"))
        let pending = try section(from: "return subtitleTitleDefaultSave.start(", to: "applyConfirmed:", in: promotion)
        #expect(pending.contains("settings.savePlayerSubtitleTiming(milliseconds, forTitleKey: key, expectedAuthority: authority)"))
        #expect(!pending.contains("engine.setExternalSubtitleTiming"))
        #expect(!pending.contains("applyLiveSubtitleTiming"))
        let confirmed = try #require(promotion.range(of: "applyConfirmed:"))
        #expect(promotion[confirmed.upperBound...].contains("applyLiveSubtitleTiming(milliseconds)"))
        #expect(promotion[confirmed.upperBound...].contains("engine.setExternalSubtitleTiming(nil, for: selection)"))
        // The rule itself is run in PlayerPagePressTests; here only that the player asks it.
        #expect(pane.contains("PlayerPagePress.admitsDelay(madeFor: stream, now: currentStream.id)"))
        #expect(source.contains("PlayerPagePress.admitsTranslation(madeFor: key, now: selectedNativeEmbeddedSubtitle.map(nativeTextTranslationKey))"))
        #expect(source.contains("PlayerPagePress.showsFinishedCopy(of: key, now: selectedNativeEmbeddedSubtitle.map(nativeTextTranslationKey),"))
        #expect(source.contains("toolsAreOpen: isShowingSubtitlePicker && isShowingSubtitleTools,"))
        #expect(source.contains("isCovered: isShowingSubtitleTiming || isShowingSubtitleTranslation)"))
        let title = try functionBody(named: "applySubtitleOffset", in: source)
        #expect(title.contains("settings.savePlayerSubtitleTiming(clamped, forTitleKey: key)"))
    }
}

private func playerViewSource() throws -> String {
    try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
}

private func contents(of relativePath: String) throws -> String {
    let fileURL = workspaceRoot().appendingPathComponent(relativePath)
    return try String(contentsOf: fileURL, encoding: .utf8)
}

private func workspaceRoot() -> URL {
    TestSourceTree.url(#filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
}

private func functionBody(named functionName: String, in source: String) throws -> String {
    guard let signatureRange = source.range(of: "func \(functionName)(") else {
        throw NSError(
            domain: "PlayerRuntimePolicyContractTests",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "Missing function: \(functionName)"]
        )
    }

    guard let openingBrace = source.range(
        of: "{",
        range: signatureRange.upperBound..<source.endIndex
    )?.lowerBound else {
        throw NSError(
            domain: "PlayerRuntimePolicyContractTests",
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
        domain: "PlayerRuntimePolicyContractTests",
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
            domain: "PlayerRuntimePolicyContractTests",
            code: 4,
            userInfo: [NSLocalizedDescriptionKey: "Missing section terminator: \(endToken)"]
        )
    }
    return String(source[startRange.upperBound..<endRange.lowerBound])
}

private func requiredRange(of token: String, in source: String) throws -> Range<String.Index> {
    guard let range = source.range(of: token) else {
        throw NSError(
            domain: "PlayerRuntimePolicyContractTests",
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
    source.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
}
