import SwiftUI
import UIKit
import Testing
@testable import VPStudio

@Suite("Up Next window return")
@MainActor
struct PlayerNextEpisodeWindowRecoveryTests {
    enum Interruption: String, CaseIterable, Sendable {
        case none, roomOnly, busy, didNotCollapse, roomStayedOpen, noWindow
        case staleOnArrival, staleAfterCollapse, staleAfterRoom
    }

    @Test(arguments: Interruption.allCases)
    func opensOnlyTheOwnedWindowAfterCollapseAndRoomDismissal(interruption: Interruption) async {
        var ownsRequest = interruption != .staleOnArrival
        var expanded = interruption != .roomOnly
        var actions: [String] = []
        let result = await PlayerNextEpisodeWindowRecovery.perform(ownsRequest: { ownsRequest },
            isNativeExpanded: { expanded }, canCollapse: { interruption != .busy }, collapse: {
                actions.append("collapse")
                await Task.yield()
                expanded = interruption == .didNotCollapse
                if interruption == .staleAfterCollapse { ownsRequest = false }
            }, finishRoomDismissal: {
                actions.append("room")
                await Task.yield()
                if interruption == .staleAfterRoom { ownsRequest = false }
                return interruption != .roomStayedOpen
            }, isWindowed: { interruption != .noWindow }, open: { actions.append("open") })

        let expected: (PlayerNextEpisodeWindowRecovery.Outcome, [String]) = switch interruption {
        case .none: (.opened, ["collapse", "room", "open"])
        case .roomOnly: (.opened, ["room", "open"])
        case .busy: (.failed, [])
        case .didNotCollapse: (.failed, ["collapse"])
        case .roomStayedOpen, .noWindow: (.failed, ["collapse", "room"])
        case .staleOnArrival: (.superseded, [])
        case .staleAfterCollapse: (.superseded, ["collapse"])
        case .staleAfterRoom: (.superseded, ["collapse", "room"])
        }
        #expect(result == expected.0)
        #expect(actions == expected.1)
    }

    @Test func cancelledReturnCannotOpenThePickerEvenIfItStillOwnsTheSource() async {
        let returnTask = Task { @MainActor in
            await PlayerNextEpisodeWindowRecovery.perform(ownsRequest: { true },
                isNativeExpanded: { false }, canCollapse: { true }, collapse: { Issue.record("Unexpected collapse") },
                finishRoomDismissal: { Issue.record("Unexpected room exit"); return true },
                isWindowed: { true }, open: { Issue.record("Opened after cancellation") })
        }
        returnTask.cancel()
        let result = await returnTask.value
        #expect(result == .superseded)
    }
}

#if os(visionOS)
@Suite("Immersive Up Next")
@MainActor
struct ImmersiveUpNextTests {
    private func sample(source: String = "episode-one", successor: String = "episode-two") -> PlayerNextEpisodeActionState {
        PlayerNextEpisodeActionState(sourceID: source,
            episode: .init(episodeId: successor, seasonNumber: 2, episodeNumber: 1, title: "The Next Signal"),
            countdown: 6, isResolving: false, failureMessage: nil, canRetry: true, canChooseSources: false)
    }

    @Test func playSurvivesCountdownTicksAndCancelSurvivesLookup() throws {
        let engine = VPPlayerEngine()
        var state = sample()
        engine.updateImmersiveNextEpisodePrompt(state)
        let initial = try #require(engine.immersiveNextEpisodePrompt)
        state.countdown = 5
        engine.updateImmersiveNextEpisodePrompt(state)
        let ticked = try #require(engine.immersiveNextEpisodePrompt)
        #expect(ticked.id == initial.id)
        #expect(ticked.acceptedAction(initial.request(.play), current: state,
                                      sourceRevision: engine.immersiveTimelineRevision) == .play)
        state.isResolving = true
        #expect(ticked.acceptedAction(initial.request(.play), current: state,
                                      sourceRevision: engine.immersiveTimelineRevision) == nil)
        #expect(ticked.acceptedAction(initial.request(.cancel), current: state,
                                      sourceRevision: engine.immersiveTimelineRevision) == .cancel)
    }

    @Test func failureAllowsOnlyItsCurrentRecoveryAndRetry() throws {
        let engine = VPPlayerEngine()
        var state = sample()
        state.failureMessage = "No instant source was available."
        state.canChooseSources = true
        engine.updateImmersiveNextEpisodePrompt(state)
        let prompt = try #require(engine.immersiveNextEpisodePrompt)
        func accepted(_ action: ImmersiveNextEpisodePrompt.Action) -> ImmersiveNextEpisodePrompt.Action? {
            prompt.acceptedAction(prompt.request(action), current: state, sourceRevision: engine.immersiveTimelineRevision)
        }
        #expect(accepted(.play) == nil)
        #expect(accepted(.retry) == .retry)
        #expect(accepted(.recover(.sources)) == .recover(.sources))
        #expect(accepted(.recover(.downloads)) == nil)
        state.canChooseSources = false
        state.canBrowseDownloads = true
        state.canRetry = false
        #expect(accepted(.retry) == nil)
        #expect(accepted(.recover(.sources)) == nil)
        #expect(accepted(.recover(.downloads)) == .recover(.downloads))
        state.isResolving = true
        #expect(accepted(.recover(.downloads)) == nil)
        #expect(accepted(.cancel) == .cancel)
    }

    @Test func oldButtonsCannotActOnReopenedPromptOrReplacementSource() throws {
        let engine = VPPlayerEngine()
        let state = sample()
        engine.updateImmersiveNextEpisodePrompt(state)
        let first = try #require(engine.immersiveNextEpisodePrompt)
        let cancel = first.request(.cancel)
        for replacement in [sample(source: "alternate"), sample(successor: "episode-three")] {
            #expect(first.acceptedAction(cancel, current: replacement,
                                         sourceRevision: engine.immersiveTimelineRevision) == nil)
        }
        engine.updateImmersiveNextEpisodePrompt(nil)
        engine.updateImmersiveNextEpisodePrompt(state)
        let reopened = try #require(engine.immersiveNextEpisodePrompt)
        #expect(reopened.id != first.id)
        #expect(reopened.acceptedAction(cancel, current: state,
                                        sourceRevision: engine.immersiveTimelineRevision) == nil)
        engine.invalidateImmersiveTimeline()
        #expect(engine.immersiveNextEpisodePrompt == nil)
        #expect(reopened.acceptedAction(reopened.request(.cancel), current: state,
                                        sourceRevision: engine.immersiveTimelineRevision) == nil)
    }

    @Test func roomControlIsOutsideTransportVisibilityAndUsesExistingHandlers() throws {
        let root = TestSourceTree.url(#filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        func source(_ path: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent("VPStudio/Views/" + path), encoding: .utf8)
        }
        let controls = try source("Immersive/ImmersivePlayerControlsView.swift")
        let declaration = try #require(controls.range(of: "private struct ImmersiveContextualControls"))
        let card = try #require(controls.range(of: "private struct ImmersiveNextEpisodeCard"))
        let context = String(controls[declaration.lowerBound..<card.lowerBound])
        #expect(context.contains("if let prompt = engine.immersiveNextEpisodePrompt"))
        #expect(!context.contains("isVisible"))
        #expect(context.contains("post(name: .immersiveControlNextEpisode, object: request)"))
        let player = try source("Windows/Player/PlayerView.swift")
        #expect(player.contains(".modifier(immersiveContextualControlHandlers)"))
        let observers = try source("Immersive/ImmersiveControlsPolicy.swift")
        #expect(observers.contains("publisher(for: .immersiveControlNextEpisode)"))
        #expect(player.contains("onNextEpisode: performImmersiveNextEpisodeAction"))
        let start = try #require(player.range(of: "private var immersiveNextEpisodeState:"))
        let end = try #require(player.range(of: "private var nativePlayerOverlay:"))
        let handler = String(player[start.lowerBound..<end.lowerBound])
        for boundary in ["canMutateSharedPlayerState", "isImmersiveSpaceOpen", "isResettingAllData",
                         "isImmersiveTransitionInFlight", "!appState.isNativePlayerExpanded",
                         "acceptedAction(", "playNextEpisodeNow()", "cancelAutoPlayNextCountdown()",
                         "recoverNextEpisode(recovery)"] {
            #expect(handler.contains(boundary), "Missing room Up Next boundary: \(boundary)")
        }
    }
}
#endif

@Suite("Player Auto-Play Next Prompt View")
@MainActor
struct PlayerAutoPlayNextPromptViewTests {
    #if os(visionOS)
    /// UI drivers find the dock's buttons by identifier. The dock's own
    /// identifier must not replace theirs.
    @Test func theDockedPromptKeepsItsButtonsOwnIdentifiers() async throws {
        let episode = PlayerSessionRequest.NextEpisodeCandidate(episodeId: "s3e12", seasonNumber: 3,
            episodeNumber: 12, title: "The Last Signal")
        let prompt = PlayerAutoPlayNextPromptView(nextEpisode: episode, remainingSeconds: 7, isResolving: false,
            onPlayNow: {}, onCancel: {}, presentedWidth: 640, isInTransportDock: true)
            .frame(width: 640)
        let host = SwiftUIViewDiagnosticHost.LiveHost(prompt, width: 640, height: 300)
        defer { host.close() }
        func identifier(of label: String) -> String? {
            guard let element = SwiftUIViewDiagnosticHost.elements(host.rootView).first(where: { $0.accessibilityLabel == label })
            else { return nil }
            if let identified = element as? UIAccessibilityIdentification { return identified.accessibilityIdentifier }
            guard element.responds(to: NSSelectorFromString("accessibilityIdentifier")) else { return nil }
            return element.value(forKey: "accessibilityIdentifier") as? String
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { identifier(of: "Keep watching this episode") != nil },
                     "\(host.accessibleText())")
        #expect(identifier(of: "Play Next") == "player.nextEpisode.play")
        #expect(identifier(of: "Keep watching this episode") == "player.nextEpisode.cancel")
    }
    #endif

    @Test func pictureFirstUpNextUsesTheExistingDockOnlyOnEligibleWindows() {
        for hasOffer in [false, true] {
            for supports in [false, true] {
                #expect(PlayerAutoPlayNextPromptStylePolicy.usesPictureFirstDock(
                    position: .belowPicture, hasOffer: hasOffer, supportsWindowOrnaments: supports) == (hasOffer && supports))
                #expect(!PlayerAutoPlayNextPromptStylePolicy.usesPictureFirstDock(
                    position: .bottom, hasOffer: hasOffer, supportsWindowOrnaments: supports))
            }
        }
        #expect(PlayerAutoPlayNextPromptStylePolicy.usesHorizontalDock(width: 680, accessibility: false, hasFailure: false))
        #expect(!PlayerAutoPlayNextPromptStylePolicy.usesHorizontalDock(width: 580, accessibility: false, hasFailure: false))
        #expect(!PlayerAutoPlayNextPromptStylePolicy.usesHorizontalDock(width: 680, accessibility: true, hasFailure: false))
        #expect(!PlayerAutoPlayNextPromptStylePolicy.usesHorizontalDock(width: 680, accessibility: false, hasFailure: true))
        #expect(!PlayerAutoPlayNextPromptStylePolicy.usesHorizontalDock(width: .infinity, accessibility: false, hasFailure: false))
    }

    @Test func headlineRemovesOnlyTheVerifiedEpisodePrefix() {
        let episode = Episode(id: "show-s2e4", mediaId: "show", seasonNumber: 2, episodeNumber: 4, title: "A New Signal")
        var next = PlayerSessionRequest.NextEpisodeCandidate(episode: episode)
        #expect(PlayerAutoPlayNextPromptStylePolicy.headline(for: next) == "A New Signal")
        next.title = "S02E04"
        #expect(PlayerAutoPlayNextPromptStylePolicy.headline(for: next) == "Episode 4")
        next.title = "S01E04 - The Previous Call"
        #expect(PlayerAutoPlayNextPromptStylePolicy.headline(for: next) == next.title)
    }

    @Test func artworkUsesTheExactEpisodeAndIsAbsentWithoutPermissionOrRoom() throws {
        let episode = Episode(id: "show-s2e4", mediaId: "show", seasonNumber: 2, episodeNumber: 4,
            title: "A New Signal", stillPath: "/episode.jpg")
        var next = PlayerSessionRequest.NextEpisodeCandidate(episode: episode)
        let backdrop = "/series.jpg"
        let expected = MediaArtworkURLPolicy.url(for: backdrop, legacyTMDBSizePath: "w500")
        let online = try #require(PlayerAutoPlayNextPromptStylePolicy.artworkSources(
            for: next, scope: .standard, backdropPath: backdrop))
        #expect(online.still == episode.stillURL && online.backdrop == expected)
        for scope in [PlaybackSessionScope.downloadsOnly, .cloudTransfer, .serverHistory] {
            #expect(PlayerAutoPlayNextPromptStylePolicy.artworkSources(
                for: next, scope: scope, backdropPath: backdrop, posterPath: "/series-cover.jpg") == nil)
        }
        next.seasonNumber = 3
        let mismatch = try #require(PlayerAutoPlayNextPromptStylePolicy.artworkSources(
            for: next, scope: .standard, backdropPath: backdrop))
        #expect(mismatch.still == nil && mismatch.backdrop == expected)
        #expect(PlayerAutoPlayNextPromptStylePolicy.artworkSources(for: next, scope: .standard,
            backdropPath: "http://127.0.0.1/ineligible") == nil)
        let poster = try #require(PlayerAutoPlayNextPromptStylePolicy.artworkSources(
            for: next, scope: .standard, backdropPath: nil, posterPath: "/series-cover.jpg"))
        #expect(poster.still == nil && poster.backdrop == nil)
        #expect(poster.poster == MediaArtworkURLPolicy.url(for: "/series-cover.jpg", legacyTMDBSizePath: "w500"))
        #expect(PlayerAutoPlayNextPromptStylePolicy.artworkSources(for: next, scope: .standard,
            backdropPath: nil, posterPath: "file:///private-cover.jpg") == nil)
        #expect(PlayerAutoPlayNextPromptStylePolicy.showsArtwork(width: 440, height: 246, accessibility: false))
        #expect(!PlayerAutoPlayNextPromptStylePolicy.showsArtwork(width: 304, height: 246, accessibility: false))
        #expect(!PlayerAutoPlayNextPromptStylePolicy.showsArtwork(width: 440, height: 154, accessibility: false))
        #expect(!PlayerAutoPlayNextPromptStylePolicy.showsArtwork(width: 592, height: 280, accessibility: true))
    }

    @Test
    func cardKeepsSpatialTargetsAndRespectsReduceMotion() {
        #expect(PlayerAutoPlayNextPromptStylePolicy.promptMaxWidth == 440)
        #expect(PlayerAutoPlayNextPromptStylePolicy.accessibilityMaxWidth > PlayerAutoPlayNextPromptStylePolicy.promptMaxWidth)
        #expect(PlayerAutoPlayNextPromptStylePolicy.actionHeight == VPSpace.minTapTarget)
        #expect(PlayerAutoPlayNextPromptStylePolicy.resolvingStateAnimationDuration <= 0.2)
        #expect(PlayerAutoPlayNextPromptStylePolicy.resolvingStateAnimation(reduceMotion: false) != nil)
        #expect(PlayerAutoPlayNextPromptStylePolicy.resolvingStateAnimation(reduceMotion: true) == nil)
    }

    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func loadingCardKeepsItsIntrinsicHeightWhenTheAvailableSpaceGrows(text: DynamicTypeSize) throws {
        let episode = PlayerSessionRequest.NextEpisodeCandidate(
            episodeId: "next", seasonNumber: 2, episodeNumber: 4, title: "The Next Signal"
        )
        let width: CGFloat = text.isAccessibilitySize ? 592 : 440
        func height(allowance: CGFloat) throws -> Int {
            let view = PlayerAutoPlayNextPromptView(nextEpisode: episode, remainingSeconds: 0,
                isResolving: true, maximumHeight: allowance, onPlayNow: {}, onCancel: {},
                presentedWidth: width)
                .frame(width: width)
                .environment(\.dynamicTypeSize, text)
            let renderer = ImageRenderer(content: view)
            renderer.proposedSize = ProposedViewSize(width: width, height: 620)
            return try #require(renderer.cgImage).height
        }

        let shortOffer = try height(allowance: 290)
        let tallOffer = try height(allowance: 440)
        #expect(shortOffer == tallOffer)
        #expect(tallOffer >= Int(PlayerAutoPlayNextPromptStylePolicy.actionHeight))
        #expect(tallOffer < 290)
    }

    @Test
    func promptRendersCountdownAndResolvingStatesWithoutTriggeringActions() {
        let nextEpisode = PlayerSessionRequest.NextEpisodeCandidate(
            episodeId: "next-episode",
            seasonNumber: 2,
            episodeNumber: 4,
            title: "The Next Signal"
        )
        var playNowCount = 0
        var cancelCount = 0

        let view = VStack(spacing: 12) {
            PlayerAutoPlayNextPromptView(
                nextEpisode: nextEpisode,
                remainingSeconds: 8,
                isResolving: false,
                onPlayNow: { playNowCount += 1 },
                onCancel: { cancelCount += 1 }
            )

            PlayerAutoPlayNextPromptView(
                nextEpisode: nextEpisode,
                remainingSeconds: 0,
                isResolving: true,
                onPlayNow: { playNowCount += 1 },
                onCancel: { cancelCount += 1 }
            )
        }
        .padding()
        .background(Color.black)

        SwiftUIViewDiagnosticHost.render(view, width: 520, height: 300)

        #expect(playNowCount == 0)
        #expect(cancelCount == 0)
    }

    @Test
    func promptRendersLongEpisodeTitleInNarrowSurface() {
        let nextEpisode = PlayerSessionRequest.NextEpisodeCandidate(
            episodeId: "next-episode-long-title",
            seasonNumber: 3,
            episodeNumber: 12,
            title: "A Very Long Finale Title With Multiple Clauses And A Year In Parentheses (2026)"
        )

        let view = PlayerAutoPlayNextPromptView(
            nextEpisode: nextEpisode,
            remainingSeconds: 4,
            isResolving: false,
            onPlayNow: {},
            onCancel: {}
        )
        .padding()
        .background(Color.black)

        SwiftUIViewDiagnosticHost.render(view, width: 420, height: 190)
    }

    @Test
    func countdownRingRendersNumericAndResolvingBranches() {
        let view = HStack(spacing: 16) {
            PlayerAutoPlayCountdownRing(
                progress: PlayerAutoplayNextPolicy.countdownProgress(remainingSeconds: 10),
                remainingSeconds: 10,
                isResolving: false
            )

            PlayerAutoPlayCountdownRing(
                progress: PlayerAutoplayNextPolicy.countdownProgress(remainingSeconds: 0),
                remainingSeconds: 0,
                isResolving: true
            )
        }
        .padding()
        .background(Color.black)

        SwiftUIViewDiagnosticHost.render(view, width: 180, height: 110)
    }

    @Test
    func promptKeepsCancelAvailableWhileLoadingAndOffersDetailsForTruncatedCopy() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerAutoPlayNextPromptView.swift")

        #expect(source.contains("@Environment(\\.accessibilityReduceMotion)"))
        #expect(source.contains("minHeight: PlayerAutoPlayNextPromptStylePolicy.actionHeight"))
        #expect(source.contains(".transition(.opacity)"))
        #expect(source.contains("resolvingStateAnimation(reduceMotion: reduceMotion)"))
        let cancelStart = try #require(source.range(of: "Button(action: onCancel)"))
        let cancelEnd = try #require(source.range(of: ".accessibilityIdentifier(\"player.nextEpisode.cancel\")"))
        #expect(!source[cancelStart.lowerBound..<cancelEnd.upperBound].contains(".disabled(isResolving)"))
        #expect(source.contains("!isResolving && (failureMessage == nil || canRetry)"))
        #expect(source.contains("!isResolving && failureMessage != nil"))
        #expect(source.contains(".sheet(isPresented: $showsDetails, onDismiss: completeDetailsAction) { detailsSheet }"))
        #expect(source.contains("if showsRecoveryAction, recoveryAction == recovery { onRecover?(recovery) }"))
        #expect(source.contains("player.nextEpisode.error"))
    }

    @Test func manualAndFailedNextEpisodeStatesRenderWithoutTriggeringActions() {
        let episode = PlayerSessionRequest.NextEpisodeCandidate(
            episodeId: "s1e2", seasonNumber: 1, episodeNumber: 2, title: "The Next Episode"
        )
        var actions = 0
        for failure in [nil, "The source is unavailable. Try again or keep watching."] as [String?] {
            for canRetry in [false, true] {
                let view = PlayerAutoPlayNextPromptView(
                    nextEpisode: episode, remainingSeconds: 10, isResolving: false,
                    countdownEnabled: false, failureMessage: failure, canRetry: canRetry,
                    onPlayNow: { actions += 1 }, onCancel: { actions += 1 }
                )
                SwiftUIViewDiagnosticHost.render(view, width: 440, height: 380)
            }
        }
        #expect(actions == 0)
    }

    @Test func windowedPromptReservesTheMeasuredTitleAndCaptionRegions() throws {
        let roomy = PlayerAutoPlayNextPromptStylePolicy.placement(container: .init(width: 960, height: 720),
            titleChromeHeight: 124, captionBottomInset: 210, subtitleFontSize: 32, accessibility: false, canDetach: true)
        #expect(roomy.topInset == 132 && roomy.maximumHeight == 314 && !roomy.isDetached)
        let tight = PlayerAutoPlayNextPromptStylePolicy.placement(container: .init(width: 640, height: 360),
            titleChromeHeight: 180, captionBottomInset: 188, subtitleFontSize: 32, accessibility: true, canDetach: true)
        #expect(tight.isDetached && tight.maximumHeight >= 224 && tight.maximumWidth == 592)
        let hidden = PlayerAutoPlayNextPromptStylePolicy.placement(container: .init(width: 640, height: 360),
            titleChromeHeight: nil, captionBottomInset: 24, subtitleFontSize: 24, accessibility: true, canDetach: true)
        #expect(hidden.topInset == 16 && !hidden.isDetached)
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerAutoPlayNextPromptView.swift")
        #expect(source.contains("ViewThatFits(in: .vertical)"))
        #expect(source.contains("actions.layoutPriority(1)"))
        let player = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        #expect(player.contains("titleChromeHeight: measuredTopChromeHeight"))
        #expect(player.contains("controlsVisible: dockPosition != .belowPicture"))
        #expect(player.contains("captionBottomInset: max(reservedDock, subtitleBottomPadding)"))
        #expect(player.contains("autoPlayNextPrompt(nextEpisode, placement: placement)"))
        #expect(player.contains(".padding(.top, placement.topInset)"))
        #expect(player.contains("attachmentAnchor: .scene(.topTrailing)"))
        #expect(player.contains("""
        currentStream.id == sourceID && scrubSourceRevision == revision
                        && windowedNextEpisodeOffer == nextEpisode && windowedNextEpisodeUsesDock == isInTransportDock
        """))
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
