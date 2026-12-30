import SwiftUI
import Testing
@testable import VPStudio

@Suite("Player Startup State Overlay View")
@MainActor
struct PlayerStartupStateOverlayViewTests {
    @Test(arguments: [false, true], [false, true])
    func verifiedFileFailurePromotesOnlyAnAvailableSourceAction(queued: Bool, canChoose: Bool) {
        let action = PlayerStartupStateOverlayPolicy.primaryRecovery(prefersAlternateSource: true,
            canRestart: false, hasNextStream: queued, canChooseSource: canChoose)
        #expect(action == (queued ? .nextSource : canChoose ? .chooseSource : .retry))
        #expect(PlayerStartupStateOverlayPolicy.primaryRecovery(prefersAlternateSource: false,
            canRestart: false, hasNextStream: queued, canChooseSource: canChoose) == .retry)
        #expect(PlayerStartupStateOverlayPolicy.primaryRecovery(prefersAlternateSource: true,
            canRestart: true, hasNextStream: queued, canChooseSource: canChoose)
            == (canChoose ? .chooseSource : queued ? .nextSource : .restart))
        #expect(PlayerStartupStateOverlayPolicy.primaryRecovery(prefersAlternateSource: false,
            canRestart: true, hasNextStream: queued, canChooseSource: canChoose) == .restart)
    }

    @Test(arguments: [false, true], [false, true])
    func rejectedEngineCannotOfferRetryOrRestartForTheSameCopy(queued: Bool, canChoose: Bool) {
        let expected: PlayerStartupStateOverlayPolicy.PrimaryRecovery = queued ? .nextSource : canChoose ? .chooseSource : .none
        for hasBookmark in [true, false] {
            let action = PlayerStartupStateOverlayPolicy.primaryRecovery(prefersAlternateSource: true,
                canRestart: hasBookmark, hasNextStream: queued, canChooseSource: canChoose, canRetry: false)
            #expect(action == expected)
        }
    }

    @Test func recoveryExplainsTheActualNextStepWithoutPromisingReadiness() {
        let reason = "Connection lost."
        let action: () -> Void = { Issue.record("Reading the failure must not dispatch actions") }
        func explanation(queued: Bool, chooser: Bool, format: Bool, details: Bool = true) -> String? {
            let view = PlayerStartupStateOverlayView(playbackState: .failed, title: "Unavailable",
                message: reason, hasPlayedOnce: false, hasNextStream: queued,
                nextVersionSummary: queued ? "1080p · 2 GB" : nil, onRetry: action, onTryNextStream: action,
                onShowDetails: details ? action : nil, onChooseSources: chooser ? action : nil,
                prefersAlternateSource: format)
            return view.recoveryExplanation
        }
        #expect(explanation(queued: true, chooser: true, format: true) == "Next version: 1080p · 2 GB")
        #expect(explanation(queued: false, chooser: true, format: true)?.contains("Choose a different version") == true)
        #expect(explanation(queued: false, chooser: false, format: true) == reason)
        #expect(explanation(queued: true, chooser: true, format: false) == reason)
        #expect(explanation(queued: true, chooser: true, format: true, details: false) == reason)
    }

    @Test func recoveryAlternativesPreserveRestartRetryAndRefusalRules() {
        let secondary = PlayerStartupStateOverlayPolicy.secondaryRecovery
        #expect(secondary(.nextSource, true, true, true) == .restart)
        #expect(secondary(.chooseSource, false, false, true) == .retry)
        #expect(secondary(.retry, false, true, true) == .nextSource)
        #expect(secondary(.retry, false, false, true) == .none)
        #expect(secondary(.restart, true, true, true) == .none)
        #expect(secondary(.nextSource, true, true, false) == .none)
        #expect(secondary(.chooseSource, true, false, false) == .none)
    }

    @Test(arguments: [PlayerPlaybackState.preparing, .buffering, .playing, .failed], [false, true])
    func oneStartupPresentationOwnsTheStatus(state: PlayerPlaybackState, hasPlayedOnce: Bool) {
        for requested in [false, true] {
            for preparingPausedSource in [false, true] {
                let loading = (state == .preparing || state == .buffering) && !hasPlayedOnce
                    && (requested || preparingPausedSource)
                #expect(PlayerStartupStateOverlayPolicy.isLoading(for: state, hasPlayedOnce: hasPlayedOnce,
                    isPlaybackRequested: requested, isPreparingPausedSource: preparingPausedSource) == loading)
                #expect(PlayerStartupStateOverlayPolicy.isVisible(for: state, hasPlayedOnce: hasPlayedOnce,
                    isPlaybackRequested: requested, isPreparingPausedSource: preparingPausedSource) == (state == .failed || loading))
            }
        }
    }

    @Test func openingUsesTheCurrentEpisodeAndNeverRepeatsItsNumber() throws {
        let episode = Episode(id: "opaque", mediaId: "series", seasonNumber: 2, episodeNumber: 3, title: "The Crossing")
        func identity(_ id: String?, _ name: String?) throws -> PlayerOpeningIdentity {
            try #require(PlayerOpeningIdentity(scope: .standard, mediaTitle: "  Harbor\nPassage  ", fileName: "file.mkv",
                episodeID: id, episodeTitle: name, details: PlayerEpisodeDetails(episode)))
        }
        let start = try identity(episode.id, episode.displayTitle)
        #expect(start.title == "Harbor Passage")
        #expect(start.number == "S2 E3")
        #expect(start.compactTitle == "S2 E3 · Harbor Passage")
        #expect(start.episode == "S2 E3  ·  The Crossing")
        #expect(try identity(episode.id, episode.title) == start)
        #expect(try identity("series-s02e04", episode.displayTitle).episode == "S2 E4")
        #expect(try identity("series-s02e04", "After Midnight").episode == "S2 E4  ·  After Midnight")
        #expect(try identity("series-s00e01", nil).episode == "S0 E1")
        #expect(try identity("other", nil).episode == nil)
        #expect(try identity(nil, episode.displayTitle).episode == nil)
        #expect(try identity(episode.id, "S02E03 - file.mkv").episode == "S2 E3")
    }

    @Test func openingDoesNotPromoteAFileOrPrivateTransferToATitle() {
        func identity(_ title: String?, _ scope: PlaybackSessionScope = .standard) -> PlayerOpeningIdentity? {
            PlayerOpeningIdentity(scope: scope, mediaTitle: title, fileName: "Release.mkv",
                                  episodeID: nil, episodeTitle: nil, details: nil)
        }
        for title: String? in [nil, " ", "N/A", " release.MKV ", "/Movies/Video", "file:media", "magnet:example",
                               "https://example.invalid/movie", String(repeating: "a", count: 2_049)] {
            #expect(identity(title) == nil)
        }
        #expect(identity("Transfer", .cloudTransfer) == nil)
        #expect(identity("Server", .serverHistory) == nil)
        #expect(identity("High Water", .downloadsOnly)?.title == "High Water")
    }

    @Test func startupPresentationDoesNotRotatePromotionalTipsOrDuplicateTheStageStatus() throws {
        let overlay = try sourceContents(of: "VPStudio/Views/Windows/Player/PlayerStartupStateOverlayView.swift")
        let player = try sourceContents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        #expect(!overlay.contains("PlayerLoadingTipRotator"))
        #expect(!overlay.contains("loadingTip"))
        #expect(!overlay.contains(".scale(0.92"))
        #expect(player.contains("!PlayerStartupStateOverlayPolicy.isVisible(for: playbackState, hasPlayedOnce: hasPlayedOnce, isPlaybackRequested: isPlaybackRequestedByUser, isPreparingPausedSource: isPreparingPausedSource)"))
    }

    @Test
    func failureOverlayPolicyKeepsCardCompactAndLegible() {
        #expect(PlayerStartupFailureOverlayPolicy.maxWidth == 420)
        #expect(PlayerStartupFailureOverlayPolicy.cornerRadius == VPRadius.card)
        #expect(PlayerStartupFailureOverlayPolicy.horizontalPadding == 24)
        #expect(PlayerStartupFailureOverlayPolicy.verticalPadding == 20)
        #expect(PlayerStartupFailureOverlayPolicy.messageLineLimit == 4)
        #expect(PlayerStartupFailureOverlayPolicy.closeTarget == VPSpace.minTapTarget)
        let background = 1 - PlayerStartupFailureOverlayPolicy.backgroundOpacity
        let text = 0.86 + (1 - 0.86) * background
        #expect((text + 0.05) / (background + 0.05) >= 4.5)
    }

    @Test
    func rendersFailureAndInitialLoadingBranchesWithoutInvokingActions() {
        var retryCount = 0
        var tryNextCount = 0

        let view = ZStack {
            Color.black
            VStack(spacing: 18) {
                PlayerStartupStateOverlayView(
                    playbackState: .failed,
                    title: "Playback Failed",
                    message: "The selected stream stopped responding.",
                    hasPlayedOnce: false,
                    hasNextStream: true,
                    onRetry: { retryCount += 1 },
                    onTryNextStream: { tryNextCount += 1 }
                )

                PlayerStartupStateOverlayView(
                    playbackState: .preparing,
                    title: "Preparing Playback",
                    message: "Opening stream...",
                    hasPlayedOnce: false,
                    hasNextStream: false,
                    onRetry: { retryCount += 1 },
                    onTryNextStream: { tryNextCount += 1 }
                )
            }
            .padding()
        }

        SwiftUIViewDiagnosticHost.render(view, width: 680, height: 560)

        #expect(retryCount == 0)
        #expect(tryNextCount == 0)
    }

    @Test
    func failureOverlayRendersLongCopyInNarrowPlayerSurface() {
        let view = ZStack {
            Color.black
            PlayerStartupStateOverlayView(
                playbackState: .failed,
                title: "Playback Failed While Opening Stream",
                message: String(
                    repeating: "The selected stream stopped responding before the player could recover. ",
                    count: 12
                ) + "Try the next available source.",
                hasPlayedOnce: false,
                hasNextStream: true,
                onRetry: {},
                onTryNextStream: {}
            )
            .padding()
        }

        SwiftUIViewDiagnosticHost.render(view, width: 360, height: 280)
    }

    @Test
    func explicitPauseDoesNotKeepInitialLoadingOverlayAlive() throws {
        #expect(!PlayerStartupStateOverlayPolicy.isVisible(for: .buffering, hasPlayedOnce: false, isPlaybackRequested: false))

        let view = PlayerStartupStateOverlayView(
            playbackState: .buffering,
            title: "Buffering",
            message: "Waiting for media...",
            hasPlayedOnce: false,
            isPlaybackRequested: false,
            hasNextStream: false,
            onRetry: {},
            onTryNextStream: {}
        )

        SwiftUIViewDiagnosticHost.render(view, width: 360, height: 220)
    }

    @Test func pausedOpeningRequiresALiveReplacementAndUsesTheSameStatusOwner() throws {
        let player = try sourceContents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        let start = try #require(player.range(of: "private var isPreparingPausedSource: Bool"))
        let end = try #require(player.range(of: "private var pausedSourceOpeningRetry: Bool", range: start.upperBound..<player.endIndex))
        let gate = player[start.upperBound..<end.lowerBound]
        #expect(gate.contains("!isPlaybackRequestedByUser && activePreparePlaybackID != nil"))
        #expect(gate.contains("pendingPausedSeekRecovery?.streamID == currentStream.id"))
        #expect(gate.contains("currentSourceOpeningHandoff?.requestsPlayback == false"))
        #expect(player.contains("if !showsPausedSeekStatus { let failureScope = startupFailureActionScope let alternative = startupResumeCheckpointUnavailable ? nil : nextWindowedRecoverySource PlayerStartupStateOverlayView("))
        #expect(player.contains("isPreparingPausedSource: isPreparingPausedSource, hasNextStream:"))
    }

    @Test
    func playingStateAfterFirstPlaybackRendersEmptyBranch() {
        let view = PlayerStartupStateOverlayView(
            playbackState: .playing,
            title: "Playing",
            message: "Ready",
            hasPlayedOnce: true,
            hasNextStream: true,
            onRetry: {},
            onTryNextStream: {}
        )

        SwiftUIViewDiagnosticHost.render(view, width: 320, height: 180)
    }

    @Test func fullMessageActionDoesNotInvokeRecoveryOrClose() {
        var details = 0, retries = 0, next = 0, closes = 0
        let view = PlayerStartupStateOverlayView(playbackState: .failed, title: "Playback failed",
            message: "A short preview", hasPlayedOnce: false, hasNextStream: true,
            onRetry: { retries += 1 }, onTryNextStream: { next += 1 }, onClose: { closes += 1 },
            onShowDetails: { details += 1 })
        SwiftUIViewDiagnosticHost.render(view, width: 360, height: 300)
        #expect(details == 0 && retries == 0 && next == 0 && closes == 0)
        view.onShowDetails?()
        #expect(details == 1 && retries == 0 && next == 0 && closes == 0)
    }

    @Test func findSourcesDoesNotRequireAQueuedStreamOrInvokeRetry() {
        var finds = 0, retries = 0, queued = 0
        let view = PlayerStartupStateOverlayView(playbackState: .failed, title: "Playback failed",
            message: "This source stopped responding.", hasPlayedOnce: true, hasNextStream: false,
            onRetry: { retries += 1 }, onTryNextStream: { queued += 1 }, onFindSources: { finds += 1 })
        SwiftUIViewDiagnosticHost.render(view, width: 360, height: 400)
        #expect(finds == 0 && retries == 0 && queued == 0)
        view.onFindSources?()
        #expect(finds == 1 && retries == 0 && queued == 0)
    }

    @Test func playbackSourcesAffordanceDoesNotRetryOrStartAnOnlineSearch() {
        var panels = 0, retries = 0, queued = 0, finds = 0, closes = 0
        let view = PlayerStartupStateOverlayView(playbackState: .failed, title: "Playback failed",
            message: "This source stopped responding.", hasPlayedOnce: true, hasNextStream: true,
            onRetry: { retries += 1 }, onTryNextStream: { queued += 1 }, onClose: { closes += 1 },
            onFindSources: { finds += 1 }, onChooseSources: { panels += 1 })
        SwiftUIViewDiagnosticHost.render(view, width: 420, height: 460)
        #expect(panels == 0 && retries == 0 && queued == 0 && finds == 0 && closes == 0)
        view.onChooseSources?()
        #expect(panels == 1 && retries == 0 && queued == 0 && finds == 0 && closes == 0)
    }

    @Test func findSourcesUsesTheFailedSessionAndWaitsBeforeStartingReplacement() throws {
        let player = try sourceContents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        let detail = try sourceContents(of: "VPStudio/Views/Windows/Detail/DetailView.swift")
        #expect(player.contains("onFindSources: startupResumeCheckpointUnavailable ? nil : findCurrentSourcesAction"))
        #expect(player.contains("currentStream.id == sourceID, activeEpisodeId == episodeID"))
        #expect(player.contains("appState.requestCurrentSourceRecovery(sessionID: sessionID, episodeID: episodeID)"))
        #expect(player.contains("persistCurrentWatchProgress(at: closingPosition) appState.attachCurrentSourceClosingCheckpoint(sessionID: sessionID, task: terminalProgressPersistTask)"))
        let gate = try #require(detail.range(of: "await appState.waitForCurrentSourceRecovery(selectionID: sourceRecovery.id)"))
        let open = try #require(detail.range(of: "appState.beginEmbeddedPlayerSession(request)",
                                             range: gate.upperBound..<detail.endIndex))
        #expect(gate.lowerBound < open.lowerBound)
        #expect(detail.contains("request.resumeOnOpen = resumesInVPStudio"))
        #expect(detail.contains("isExplicitResume: resumesInVPStudio"))
    }

    #if os(visionOS)
    @Test func failedEpisodeUsesTheCurrentSelectionNotTheLastOpeningSlate() throws {
        let action: () -> Void = { Issue.record("Rendering must not change the source") }
        let previous = try #require(PlayerOpeningIdentity(scope: .standard, mediaTitle: "Harbor Passage",
            fileName: "previous.mkv", episodeID: "series-s2e3", episodeTitle: nil, details: nil))
        let current = try #require(PlayerOpeningIdentity(scope: .standard, mediaTitle: "Harbor Passage",
            fileName: "current.mkv", episodeID: "series-s2e4", episodeTitle: nil, details: nil))
        var card = PlayerStartupStateOverlayView(playbackState: .failed, title: "Playback Failed",
            message: "The video stalled while buffering.", hasPlayedOnce: true, hasNextStream: true,
            onRetry: action, onTryNextStream: action, onClose: action, onShowDetails: action,
            onChooseSources: action, openingIdentity: previous, recoveryIdentity: current)
        func capture(_ name: String, _ size: DynamicTypeSize) throws -> Data {
            let view = card.frame(width: 640, height: 360).background(Color(white: 0.3))
                .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
            let bytes = try #require(ImageRenderer(content: view).uiImage?.pngData())
            if let output = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_OPENING_RENDER"] {
                try bytes.write(to: URL(fileURLWithPath: output).appendingPathComponent("episode-failure-\(name).png"))
            }
            return bytes
        }
        let reference = try capture("current", .large)
        card.openingIdentity = nil
        #expect(try capture("without-opening", .large) == reference)
        _ = try capture("largest", .accessibility5)
        card.recoveryIdentity = previous
        #expect(try capture("previous", .large) != reference)
    }

    @Test func preparationReportsTheOwnedEngineBeforeOpeningTheSource() throws {
        let player = try sourceContents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        let loop = try #require(player.range(of: "for kind in orderedEngines {"))
        let rest = player[loop.upperBound...]
        let owns = try #require(rest.range(of: "activePreparationID: activePreparePlaybackID"))
        let direct = try #require(rest.range(of: "case .ksPlayer: playbackMessage = PlayerViewStatePolicy.preparationAttemptMessage(for: .ksPlayer)"))
        let directOpen = try #require(rest.range(of: "let prepared = try await ksPlayerEngine.prepare("))
        let native = try #require(rest.range(of: "case .avPlayer: playbackMessage = PlayerViewStatePolicy.preparationAttemptMessage(for: .avPlayer)"))
        let nativeOpen = try #require(rest.range(of: "prepared = try await avPlayerEngine.prepare(stream: stream, remuxMatroska: remuxMatroska,"))
        #expect(owns.lowerBound < direct.lowerBound && direct.lowerBound < directOpen.lowerBound)
        #expect(owns.lowerBound < native.lowerBound && native.lowerBound < nativeOpen.lowerBound)
        let nativePreparation = rest[native.upperBound..<nativeOpen.lowerBound]
        #expect(nativePreparation.contains("if remuxMatroska && !stream.requiresVerifiedNative3D"))
        #expect(nativePreparation.contains("preparationAttemptMessage(for: .avPlayer, adaptingNativeStream: true)"))
        #expect(rest.contains("preparationResumeMessage(for: resumeTarget, using: .avPlayer)"))
        #expect(rest.contains("preparationResumeMessage(for: resumeTarget, using: .ksPlayer)"))
    }

    @Test func contextualOpeningKeepsResumeAndPauseIntentWithoutChangingRecoveryOrLaterBuffering() throws {
        let action: () -> Void = { Issue.record("Layout must not invoke player actions") }
        let item = try #require(PlayerOpeningIdentity(scope: .standard, mediaTitle: "Harbor Passage at Dawn",
            fileName: "show.mkv", episodeID: "series-s2e3", episodeTitle: "The Crossing", details: nil))
        let status = PlayerViewStatePolicy.preparationResumeMessage(for: 4_374, using: .avPlayer)
        let output = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_OPENING_RENDER"]
        func render(_ overlay: PlayerStartupStateOverlayView, name: String, width: CGFloat = 480,
                    height: CGFloat = 300, type: DynamicTypeSize = .accessibility5) throws -> Data {
            let content = overlay.frame(width: width, height: height)
                .background(Color(white: 0.65)).clipped()
                .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, type)
            let image = try #require(ImageRenderer(content: content).uiImage)
            #expect(image.size == CGSize(width: width, height: height))
            let bytes = try #require(image.pngData())
            if let output {
                try bytes.write(to: URL(fileURLWithPath: output).appendingPathComponent("identity-\(name).png"))
            }
            return bytes
        }

        let preparing = PlayerStartupStateOverlayView(playbackState: .preparing, title: "Opening video", message: status,
            hasPlayedOnce: false, hasNextStream: false, onRetry: action, onTryNextStream: action, onClose: action,
            openingIdentity: item)
        var paused = preparing
        paused.isPreparingPausedSource = true
        paused.isPlaybackRequested = false
        #expect(preparing.openingStatus == status)
        #expect(paused.openingStatus == "Opening while paused · \(status)")
        let opening = try render(preparing, name: "resume")
        #expect(try render(paused, name: "paused") != opening)
        _ = try render(preparing, name: "short", width: 416, height: 216)
        _ = try render(preparing, name: "regular", width: 640, height: 360, type: .large)
        for state in [PlayerPlaybackState.failed, .buffering, .playing] {
            var other = PlayerStartupStateOverlayView(playbackState: state, title: "Playback failed", message: nil,
                hasPlayedOnce: true, hasNextStream: false, onRetry: action, onTryNextStream: action, onClose: action)
            let ordinary = try render(other, name: "\(state)-without", width: 640, height: 360, type: .large)
            other.openingIdentity = item
            #expect(try render(other, name: "\(state)-with", width: 640, height: 360, type: .large) == ordinary)
        }
    }

    @Test func openingStatesKeepCancelAndEngineCopyInsideTheVideoSurface() throws {
        let action: () -> Void = { Issue.record("Rendering must not open or close a source") }
        let output = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_OPENING_RENDER"]
        let stages = [
            ("check", PlayerViewStatePolicy.preparationStartMessage()),
            ("position", PlayerResumePromptPolicy.checkingMessage),
            ("direct", PlayerViewStatePolicy.preparationAttemptMessage(for: .ksPlayer)),
            ("native", PlayerViewStatePolicy.preparationAttemptMessage(for: .avPlayer)),
            ("adapt", PlayerViewStatePolicy.preparationAttemptMessage(for: .avPlayer, adaptingNativeStream: true)),
            ("resume", PlayerViewStatePolicy.preparationResumeMessage(for: 4_374, using: .avPlayer)),
        ]
        let sizes: [(String, DynamicTypeSize, CGFloat)] = [
            ("standard", .large, 640), ("largest", .accessibility5, 640), ("short-largest", .accessibility5, 480),
        ]
        for (stage, message) in stages {
            for (label, size, width) in sizes {
                let overlay = PlayerStartupStateOverlayView(playbackState: .preparing,
                    title: "Opening video", message: message, hasPlayedOnce: false, hasNextStream: true,
                    onRetry: action, onTryNextStream: action, onClose: action)
                    .environment(\.dynamicTypeSize, size)
                    .environment(\.colorScheme, .dark)
                let measure = ImageRenderer(content: overlay)
                measure.proposedSize = .init(width: width, height: 360)
                let measuredSize = try #require(measure.uiImage?.size)
                #expect(measuredSize.width <= width)
                #expect(measuredSize.height <= 320)
                if let output {
                    let stageView = overlay.frame(width: width, height: 360)
                        .background(Color(red: 0.045, green: 0.065, blue: 0.08))
                        .clipped()
                    let renderer = ImageRenderer(content: stageView)
                    try #require(renderer.uiImage?.pngData()).write(to: URL(fileURLWithPath: output)
                        .appendingPathComponent("\(stage)-\(label).png"))
                }
            }
        }
    }

    @Test(arguments: [false, true], [false, true])
    func pausedOpeningFitsAndRemainsDistinctFromACancelledStart(largest: Bool, inProgress: Bool) throws {
        let width: CGFloat = largest ? 480 : 640
        let action: () -> Void = { Issue.record("A render must not start or close a source") }
        let overlay = PlayerStartupStateOverlayView(playbackState: .preparing, title: "Opening video",
            message: PlayerViewStatePolicy.preparationResumeMessage(for: 427, using: .avPlayer),
            hasPlayedOnce: false, isPlaybackRequested: false, isPreparingPausedSource: inProgress,
            hasNextStream: false, onRetry: action, onTryNextStream: action, onClose: action)
            .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
            .environment(\.colorScheme, .dark)
        let measure = ImageRenderer(content: overlay)
        measure.proposedSize = .init(width: width, height: nil)
        if inProgress {
            let size = try #require(measure.uiImage?.size)
            #expect(size.width <= width && size.height > 45 && size.height <= 260)
        }
        if let dir = ProcessInfo.processInfo.environment["VPSTUDIO_PAUSED_OPENING_RENDER"] {
            let state = inProgress ? "opening" : "cancelled"
            let size = largest ? "largest" : "standard"
            let image = ImageRenderer(content: overlay.frame(width: width, height: 320)
                .background(Color(red: 0.045, green: 0.065, blue: 0.08)))
            image.scale = 2
            try #require(image.uiImage?.pngData()).write(to: URL(fileURLWithPath: dir)
                .appendingPathComponent("paused-\(state)-\(size).png"))
        }
    }

    @Test(arguments: ["another-ready", "finder-only", "no-alternatives"], [false, true])
    func unsupportedEngineShowsASpecificChoiceAndStillFitsTheWindow(option: String, largest: Bool) throws {
        let issue = NativePlaybackStartupIssue.unsupportedRoute(.apple)
        let width: CGFloat = largest ? 480 : 640
        let height: CGFloat = 360
        let action: () -> Void = { Issue.record("Rendering must not start a source or change the default") }
        let view = PlayerStartupStateOverlayView(playbackState: .failed,
            title: "Can’t play this copy", message: issue.message, hasPlayedOnce: false,
            hasNextStream: option == "another-ready", onRetry: action, onTryNextStream: action,
            onClose: action, onShowDetails: action, onChooseSources: option == "no-alternatives" ? nil : action,
            detailsIncludePlaybackSettings: true, prefersAlternateSource: issue.prefersAlternateSource,
            refusedMode: issue.refusedRetryMode)
            .frame(width: width, height: height)
            .background(Color(red: 0.04, green: 0.055, blue: 0.08))
            .environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.uiImage)
        #expect(image.size == CGSize(width: width, height: height))
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_UNSUPPORTED_ROUTE_RENDER"] {
            let variant = largest ? "largest" : "standard"
            try #require(image.pngData()).write(to: URL(fileURLWithPath: output)
                .appendingPathComponent("\(option)-\(variant).png"))
        }
    }

    @Test func shortCopyRecoveryRendersChoicesAtStandardAndLargestText() throws {
        let mismatch = PlayerSourcePositionMismatch(requested: 4_374, duration: 3_992)
        let action: () -> Void = { Issue.record("Rendering recovery must not invoke an action") }
        let output = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_SOURCE_CHROME_OUTPUT"]
        let sizes: [(String, DynamicTypeSize, CGFloat, CGFloat)] = [
            ("standard", .large, 640, 360), ("largest", .accessibility5, 480, 360),
        ]
        for (label, size, width, height) in sizes {
            let view = PlayerStartupStateOverlayView(playbackState: .failed,
                title: mismatch.title, message: mismatch.errorDescription, hasPlayedOnce: false,
                hasNextStream: true, onRetry: action, onTryNextStream: action, onClose: action,
                onChooseSources: action, onPlayFromBeginning: action)
                .environment(\.dynamicTypeSize, size)
                .environment(\.colorScheme, .dark)
                .frame(width: width, height: height)
                .background(.black)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let image = try #require(renderer.uiImage)
            #expect(image.size == CGSize(width: width, height: height))
            if let output {
                try #require(image.pngData()).write(to: URL(fileURLWithPath: output)
                    .appendingPathComponent("short-copy-\(label).png"))
            }
        }
    }

    @Test func positionRetryDoesNotCarryAStaleSourceClockAndFitsAShortWindow() throws {
        let player = try sourceContents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        let retry = try #require(player.range(of: "private func retryPlayback("))
        let retryBody = player[retry.upperBound...]
        let lookup = try #require(retryBody.range(of: "if startupResumeCheckpointUnavailable ||"))
        let handoff = try #require(retryBody.range(of: "let handoff = PlayerSourceSwitchHandoff.retry("))
        try #require(lookup.upperBound < handoff.lowerBound)
        // A failed position read shows the retry message, and Try Again opens the same file once the
        // position can be read: behavioural in PlayerWindowBehaviourTests.anUnreadableSavedPositionStopsTheOpeningWithARetryAndNoEngine.
        // The transient "checking" message and the order of the lookup before the handoff stay pinned.
        #expect(player.contains("playbackMessage = PlayerResumePromptPolicy.checkingMessage"))

        let action: () -> Void = { Issue.record("A layout must not start another request") }
        for (label, size) in [("standard", DynamicTypeSize.large), ("largest", .accessibility5)] {
            let card = PlayerStartupStateOverlayView(playbackState: .failed,
                title: PlayerResumePromptPolicy.unavailableTitle, message: PlayerResumePromptPolicy.retryMessage,
                hasPlayedOnce: false, hasNextStream: false, onRetry: action, onTryNextStream: action, onClose: action)
                .environment(\.dynamicTypeSize, size)
                .environment(\.colorScheme, .dark)
            let renderer = ImageRenderer(content: card)
            renderer.proposedSize = .init(width: 480, height: 360)
            let image = try #require(renderer.uiImage)
            #expect(image.size.width <= 480 && image.size.height <= 360)
            #expect(image.size.height > VPSpace.minTapTarget)
            if let output = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_OPENING_RENDER"] {
                try #require(image.pngData()).write(to: URL(fileURLWithPath: output)
                    .appendingPathComponent("position-retry-\(label).png"))
            }
        }
    }

    @Test(arguments: [false, true])
    func confirmedBridgeRefusalRendersItsSourceActionsAtLargestText(hasNextStream: Bool) throws {
        let issue = NativeBridgePreparationIssue.unusableIndex
        let action: () -> Void = { Issue.record("Rendering recovery must not invoke an action") }
        let view = PlayerStartupStateOverlayView(playbackState: .failed,
            title: "Playback Failed", message: issue.message, hasPlayedOnce: false,
            hasNextStream: hasNextStream, onRetry: action, onTryNextStream: action,
            onClose: action, onShowDetails: action, onChooseSources: action,
            prefersAlternateSource: issue.prefersAlternateSource)
            .environment(\.dynamicTypeSize, .accessibility5)
        let renderer = ImageRenderer(content: view)
        renderer.proposedSize = .init(width: 640, height: 360)
        let size = try #require(renderer.uiImage?.size)
        #expect(size.width <= 640 && size.height <= 360)
    }

    @Test(arguments: [360.0, 400.0], [false, true])
    func largestTextRecoveryFitsARealShortPlayerWindow(height: Double, resumes: Bool) throws {
        let mismatch = PlayerSourcePositionMismatch(requested: 4_374, duration: 3_992)
        let action: () -> Void = { Issue.record("Rendering recovery must not invoke an action") }
        let view = PlayerStartupStateOverlayView(playbackState: .failed,
            title: resumes ? mismatch.title : "Playback failed",
            message: resumes ? mismatch.errorDescription : NativeStreamDeliveryIssue.unusableRanges.message,
            hasPlayedOnce: false, hasNextStream: !resumes,
            onRetry: action, onTryNextStream: action, onClose: action,
            onShowDetails: resumes ? nil : action, onFindSources: action,
            detailsIncludePlaybackSettings: !resumes, onPlayFromBeginning: resumes ? action : nil)
            .environment(\.dynamicTypeSize, .accessibility5)

        let renderer = ImageRenderer(content: view)
        renderer.proposedSize = .init(width: 640, height: height)
        let size = try #require(renderer.uiImage?.size)
        #expect(size.width >= PlayerStartupFailureOverlayPolicy.maxWidth)
        #expect(size.width <= 640)
        #expect(size.height <= height)
    }

    @Test(arguments: ["checking", "refused", "saved-position", "authored-episode", "retry"])
    func shortRecoveryFitsWithoutDispatchingAnyAction(state: String) throws {
        let action: () -> Void = { Issue.record("A detached recovery card must not invoke an action") }
        let checking = state == "checking"
        let refused = state == "refused"
        let authored = state == "authored-episode"
        let resumes = authored || state == "saved-position"
        let mismatch = PlayerSourcePositionMismatch(requested: 4_374, duration: 3_992,
            authoredEpisodeStart: authored ? 2_100 : nil)
        let refusal = NativePlaybackStartupIssue.unsupportedRoute(.apple)
        let overlay = PlayerStartupStateOverlayView(playbackState: .failed,
            title: resumes ? mismatch.title : refused ? "Can’t play this copy" : "Playback Failed",
            message: resumes ? mismatch.errorDescription
                : refused ? refusal.message : NativeStreamDeliveryIssue.unusableRanges.message,
            hasPlayedOnce: false, hasNextStream: true,
            onRetry: action, onTryNextStream: action, onClose: action, onShowDetails: resumes ? nil : action,
            onChooseSources: action, detailsIncludePlaybackSettings: refused,
            onPlayFromBeginning: resumes ? action : nil, startsAtAuthoredEpisode: authored,
            refusedMode: refused ? refusal.refusedRetryMode : nil, onCancelSourceCheck: checking ? action : nil)
            .environment(\.dynamicTypeSize, .accessibility5)
            .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: overlay)
        renderer.proposedSize = .init(width: 480, height: 270)
        let size = try #require(renderer.uiImage?.size)
        #expect(size.width <= 480 && size.height <= 270)
        #expect(size.height >= 2 * VPSpace.minTapTarget)
    }
    #endif

    @Test(arguments: [PlayerPlaybackState.preparing, .buffering, .failed])
    func closeCallbackIsRetainedWithoutInvokingRecoveryDuringRender(state: PlayerPlaybackState) {
        var closes = 0, retries = 0, next = 0
        let view = PlayerStartupStateOverlayView(playbackState: state, title: "Preparing video",
            message: "Waiting for the selected source.", hasPlayedOnce: false, hasNextStream: true,
            onRetry: { retries += 1 }, onTryNextStream: { next += 1 }, onClose: { closes += 1 })
        SwiftUIViewDiagnosticHost.render(view, width: 600, height: 500)
        #expect(closes == 0 && retries == 0 && next == 0)
        view.onClose?()
        #expect(closes == 1 && retries == 0 && next == 0)
    }

    /// Reads a source file with every run of whitespace collapsed to a single space.
    ///
    /// These assertions pin the *shape of a condition*, not its formatting. Reading the
    /// raw text made them fail the moment a gate was wrapped across lines — the logic was
    /// unchanged, only the line breaks moved. Normalizing keeps the check honest in both
    /// directions: a positive assertion still matches a rewrapped condition, and a negative
    /// one can no longer be evaded by inserting a newline.
    private func sourceContents(of relativePath: String) throws -> String {
        let root = repoRootURL()
        let raw = try String(contentsOf: root.appendingPathComponent(relativePath), encoding: .utf8)
        return raw.replacingOccurrences(
            of: "\\s+",
            with: " ",
            options: .regularExpression
        )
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
