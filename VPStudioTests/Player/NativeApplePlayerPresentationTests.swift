#if os(visionOS)
import Foundation
import AVKit
import SwiftUI
import RealityKit
import simd
import Testing
@testable import VPStudio

@Suite("Native Apple player handoff")
@MainActor
struct NativeApplePlayerPresentationTests {
    @Test func nativeCaptionOverlayRefreshesForCaptionSizeAndExperienceChanges() {
        let original = NativeAppleOverlayRefreshKey(subtitleFontSize: 24)
        #expect(original != .init(subtitleFontSize: 32))
        #expect(original != .init(subtitleFontSize: 24, isExpanded: true))
    }

    @Test func expandedAndTransitioningNativePlaybackOwnsItsGestures() {
        for usesNative in [false, true] {
            for expanded in [false, true] {
                for transitioning in [false, true] {
                    #expect(NativeApplePlayerPolicy.appOwnsSurfaceGestures(
                        usesNativeSurface: usesNative, isExpanded: expanded, isTransitioning: transitioning)
                        == (!usesNative || (!expanded && !transitioning)))
                }
            }
        }
    }

    @Test func gestureMaskKeepsAVKitSubviewsInteractiveWithoutRecreatingTheSurface() throws {
        let player = try source("PlayerView.swift")
        #expect(player.contains("NativeApplePlayerPolicy.appOwnsSurfaceGestures("))
        #expect(player.contains("isTransitioning: nativeApplePlayer.isTransitioning"))
        let start = try #require(player.range(of: "private struct PlayerSurfaceTapGestures: ViewModifier"))
        let end = try #require(player.range(of: "private struct PlayerSurfaceFeedbackOverlay", range: start.upperBound..<player.endIndex))
        let gestures = player[start.lowerBound..<end.lowerBound]
        #expect(gestures.components(separatedBy: "including: isEnabled ? .all : .subviews").count == 3)
        #expect(!gestures.contains("if isEnabled"))
    }

    @Test func nativePresentationRequiresAnActualCompatiblePlayer() {
        #expect(NativeApplePlayerPolicy.canPresent(activeEngine: .avPlayer, hasAVPlayer: true, requiresCustomStereoSurface: false))
        #expect(!NativeApplePlayerPolicy.canPresent(activeEngine: .ksPlayer, hasAVPlayer: true, requiresCustomStereoSurface: false))
        #expect(!NativeApplePlayerPolicy.canPresent(activeEngine: nil, hasAVPlayer: true, requiresCustomStereoSurface: false))
        #expect(!NativeApplePlayerPolicy.canPresent(activeEngine: .avPlayer, hasAVPlayer: false, requiresCustomStereoSurface: false))
        #expect(!NativeApplePlayerPolicy.canPresent(activeEngine: .avPlayer, hasAVPlayer: true, requiresCustomStereoSurface: true))
    }

    @Test func emptyPresentationCanBeResetRepeatedly() async {
        let presenter = NativeApplePlayerPresentation()
        presenter.reset()
        await presenter.waitForTeardown()
        #expect(await presenter.waitForTeardown(timeout: .zero))
        presenter.reset()
        #expect(!presenter.isPresented)
        #expect(!presenter.isTransitioning)
    }

    @Test func anUnavailableExpandedExperienceDoesNotDispatchAndCanRetry() async {
        var available = true
        var dispatched: [AVExperienceController.Experience] = []
        let transition: NativeApplePlayerPresentation.ExperienceTransition = { _, destination in
            dispatched.append(destination)
            return .completed
        }
        #if VPSTUDIO_NATIVE_AVAILABILITY_BASELINE
        let presenter = NativeApplePlayerPresentation(transitionExperience: transition)
        #else
        let presenter = NativeApplePlayerPresentation(expandedIsAvailable: { _ in available }, transitionExperience: transition)
        #endif
        let blank = AnyView(Color.clear)
        let player = AVPlayer()
        let controller = presenter.embeddedController(player: player, information: .init(title: "Still in the window"),
            overlay: blank, interactiveOverlay: false, subtitles: blank, tools: blank)
        let unavailable = await presenter.requestExpandedExperience(controller, canStart: {
            available = false
            return true
        })
        let callsAfterRefusal = dispatched.count
        let observed = [String(describing: unavailable), "framework calls: \(callsAfterRefusal)"]
        let expected = [String(describing: Optional(NativeApplePlayerPresentation.ExperienceResult.reversed(reason: .invalidExperience))),
            "framework calls: 0"]
        #expect(observed == expected)
        #expect(controller.player === player && controller.experienceController.experience == .embedded)
        available = true
        #expect(await presenter.requestExpandedExperience(controller) == .completed)
        #expect(dispatched.dropFirst(callsAfterRefusal).elementsEqual([.expanded]))
        presenter.reset()
    }

    @Test func aDirectRefusalSkipsStagingAndTheRetryBelongsToThisPlayerAndItem() async {
        var available = false
        var placed = false
        var availabilityReads = 0
        weak var observedPresenter: NativeApplePlayerPresentation?
        var dispatches: [AVExperienceController.Experience] = []
        var notices = 0
        var departures = 0
        let presenter = NativeApplePlayerPresentation(expandedIsAvailable: { _ in
            #expect(placed)
            availabilityReads += 1
            if availabilityReads == 1 { #expect(observedPresenter?.isTransitioning == false) }
            return available
        }, transitionExperience: { _, destination in
            dispatches.append(destination)
            return .reversed(reason: .transitionCancelled)
        })
        let blank = AnyView(EmptyView())
        let player = AVPlayer()
        observedPresenter = presenter
        let info = NativePlayerInformation(title: "Detached native fixture")
        let controller = presenter.embeddedController(player: player, information: info, preferredPlaybackRate: 0.75,
            overlay: blank, interactiveOverlay: false, subtitles: blank, tools: blank)
        player.defaultRate = 0.75
        func request() async -> Bool {
            await presenter.present(player: player, information: info, preferredPlaybackRate: 1.5,
                overlay: blank, interactiveOverlay: false,
                onExpansionUnavailable: { notices += 1 }, needsAppRoomExit: true,
                leaveAppSpaceAtCommit: { departures += 1; return true }, configurePlacement: { _ in placed = true })
        }

        #expect(await request() == false)
        #expect(availabilityReads == 1 && dispatches.isEmpty && notices == 1 && departures == 0)
        #expect(controller.player === player && !controller.showsPlaybackControls)
        #expect(player.defaultRate == 0.75 && player.currentItem == nil && player.rate == 0)
        #expect(!presenter.isPresented && !presenter.isTransitioning)
        #expect(presenter.hasConfirmedExpansionRefusal(for: player, scene: nil))
        #expect(!presenter.hasConfirmedExpansionRefusal(for: AVPlayer(), scene: nil))

        let unrelated = AVPlayerViewController()
        presenter.experienceController(unrelated.experienceController, didChangeAvailableExperiences: .only([.expanded]))
        #expect(presenter.hasConfirmedExpansionRefusal(for: player, scene: nil))
        presenter.experienceController(controller.experienceController, didChangeAvailableExperiences: .only([.embedded]))
        #expect(presenter.hasConfirmedExpansionRefusal(for: player, scene: nil))
        available = true
        presenter.experienceController(controller.experienceController, didChangeAvailableExperiences: .only([.expanded]))
        #expect(!presenter.hasConfirmedExpansionRefusal(for: player, scene: nil))
        #expect(await request() == false) // Injected framework cancellation, never a real transition.
        #expect(dispatches == [.expanded] && departures == 1 && notices == 1)
        #expect(player.rate == 0 && player.currentItem == nil)
        available = false
        #expect(await request() == false)
        #expect(presenter.hasConfirmedExpansionRefusal(for: player, scene: nil))
        player.replaceCurrentItem(with: AVPlayerItem(asset: AVMutableComposition()))
        #expect(!presenter.hasConfirmedExpansionRefusal(for: player, scene: nil))
        #expect(player.rate == 0 && dispatches == [.expanded])
        presenter.reset()
    }

    @Test func retirementDuringTheEarlyAvailabilityReadPublishesNothing() async {
        var ownsRequest = true
        var reads = 0
        var notices = 0
        let presenter = NativeApplePlayerPresentation(expandedIsAvailable: { _ in
            reads += 1
            ownsRequest = false
            return false
        }, transitionExperience: { _, _ in
            Issue.record("A retired direct request reached the transition")
            return .reversed(reason: .transitionCancelled)
        })
        let player = AVPlayer()
        let empty = AnyView(EmptyView())
        let info = NativePlayerInformation(title: "Detached native fixture")
        let controller = presenter.embeddedController(player: player, information: info, overlay: empty,
            interactiveOverlay: false, subtitles: empty, tools: empty)
        let opened = await presenter.present(player: player, information: info, preferredPlaybackRate: 1.5,
            overlay: empty, interactiveOverlay: false, canContinue: { ownsRequest },
            onExpansionUnavailable: { notices += 1 }, configurePlacement: { _ in })
        #expect(!opened && reads == 1 && notices == 0)
        #expect(!presenter.hasConfirmedExpansionRefusal(for: player, scene: nil))
        #expect(controller.player === player && player.rate == 0 && player.currentItem == nil)
        presenter.reset()
    }

    @Test func aLateRefusalAfterRoomDepartureStillDoesNotDispatch() async {
        var available = true
        var departures = 0
        var notices = 0
        let presenter = NativeApplePlayerPresentation(expandedIsAvailable: { _ in available }, transitionExperience: { _, _ in
            Issue.record("Expanded was dispatched after availability was withdrawn")
            return .reversed(reason: .invalidExperience)
        })
        let player = AVPlayer()
        let empty = AnyView(EmptyView())
        let info = NativePlayerInformation(title: "Detached native fixture")
        let controller = presenter.embeddedController(player: player, information: info, overlay: empty,
            interactiveOverlay: false, subtitles: empty, tools: empty)
        let opened = await presenter.present(player: player, information: info, preferredPlaybackRate: 1,
            overlay: empty, interactiveOverlay: false, onExpansionUnavailable: { notices += 1 },
            needsAppRoomExit: true, leaveAppSpaceAtCommit: {
                departures += 1
                available = false
                return true
            }, configurePlacement: { _ in })
        #expect(!opened && departures == 1 && notices == 1)
        #expect(presenter.hasConfirmedExpansionRefusal(for: player, scene: nil))
        #expect(!presenter.isTransitioning && !presenter.isPresented)
        #expect(controller.player === player && player.currentItem == nil && player.rate == 0)
        presenter.reset()
    }

    @Test(arguments: [false, true])
    func hostedCloseKeepsOnlyThePausedOldPlayerUntilCollapse(privacyReset: Bool) async throws {
        let (expansion, expand) = AsyncStream<Void>.makeStream()
        let (collapse, finishCollapse) = AsyncStream<Void>.makeStream()
        defer { expand.finish(); finishCollapse.finish() }
        var requests: [AVExperienceController.Experience] = []
        func waitForRequest(_ experience: AVExperienceController.Experience) async throws -> Bool {
            for _ in 0..<100 {
                if requests.contains(experience) { return true }
                try await Task.sleep(for: .milliseconds(10))
            }
            return requests.contains(experience)
        }
        let presenter = NativeApplePlayerPresentation { _, experience in
            requests.append(experience)
            if experience == .expanded { for await _ in expansion {} }
            else { for await _ in collapse {} }
            return .completed
        }
        let blank = AnyView(Color.clear)
        let oldPlayer = AVPlayer()
        let controller = presenter.embeddedController(player: oldPlayer, information: .init(title: "In window"),
            overlay: blank, interactiveOverlay: false, subtitles: blank, tools: blank)
        let opening = Task { await presenter.requestExpandedExperience(controller) }
        try #require(await waitForRequest(.expanded))
        presenter.reset(keepingPausedPlayerUntilCollapse: true)
        #expect(controller.player === oldPlayer)
        #expect(oldPlayer.rate == 0)
        if privacyReset {
            presenter.reset()
            #expect(controller.player == nil)
        }
        expand.finish()
        try #require(await waitForRequest(.embedded))
        #expect(!(await presenter.waitForTeardown(timeout: .zero)))
        if !privacyReset { #expect(controller.player === oldPlayer) }
        let replacement = AVPlayer()
        let replacementController = presenter.embeddedController(player: replacement, information: .init(title: "Next"),
            overlay: blank, interactiveOverlay: false, subtitles: blank, tools: blank)
        finishCollapse.finish()
        await presenter.waitForTeardown()
        #expect(await opening.value == nil)
        #expect(controller.player == nil)
        #expect(replacementController.player === replacement)
        presenter.reset()
    }

    @Test(arguments: [true, false])
    func closeJoinsAnExpansionThatStillReportsEmbedded(systemCompletes: Bool) async throws {
        let (allowExpand, expand) = AsyncStream<Void>.makeStream()
        let (allowReturn, collapse) = AsyncStream<Void>.makeStream()
        defer { expand.finish(); collapse.finish() }
        var requests: [AVExperienceController.Experience] = []
        func waitForRequests(_ count: Int) async throws -> Bool {
            for _ in 0..<100 {
                if requests.count >= count { return true }
                try await Task.sleep(for: .milliseconds(10))
            }
            return requests.count >= count
        }
        var teardownFinished = false
        let presenter = NativeApplePlayerPresentation { _, destination in
            requests.append(destination)
            switch destination {
            case .expanded:
                for await _ in allowExpand {}
                return systemCompletes ? .completed : .reversed(reason: .transitionCancelled)
            case .embedded:
                for await _ in allowReturn {}
                return .completed
            default:
                Issue.record("Unexpected AVKit destination")
                return .reversed(reason: .invalidExperience)
            }
        }
        let blank = AnyView(Color.clear)
        let oldPlayer = AVPlayer()
        let old = presenter.embeddedController(player: oldPlayer, information: .init(title: "Closing"),
            overlay: blank, interactiveOverlay: false, subtitles: blank, tools: blank)
        let opening = Task { await presenter.requestExpandedExperience(old) }
        try #require(await waitForRequests(1))
        #expect(old.experienceController.experience == .embedded)
        #expect(await presenter.requestExpandedExperience(old) == nil) // a second Expand cannot race

        opening.cancel()
        presenter.reset()
        presenter.reset()
        #expect(old.player == nil)
        #expect(old.experienceController.delegate == nil)
        let teardown = Task {
            await presenter.waitForTeardown()
            teardownFinished = true
        }
        try await Task.sleep(for: .milliseconds(30))
        #expect(!teardownFinished)
        #expect(requests == [.expanded])
        let started = ContinuousClock.now
        #expect(!(await presenter.waitForTeardown(timeout: .milliseconds(25))))
        #expect(started.duration(to: .now) >= .milliseconds(25))
        #expect(!teardownFinished)
        let cancelledWait = Task { await presenter.waitForTeardown(timeout: .seconds(4)) }
        cancelledWait.cancel()
        #expect(!(await cancelledWait.value))

        // A new embedded surface can bind while the old result is outstanding.
        // The late completion must never update or detach the new player.
        let newPlayer = AVPlayer()
        let replacement = presenter.embeddedController(player: newPlayer, information: .init(title: "Another"),
            overlay: blank, interactiveOverlay: false, subtitles: blank, tools: blank)
        #expect(replacement !== old)
        #expect(await presenter.requestExpandedExperience(replacement) == nil)
        expand.finish()
        if systemCompletes {
            try #require(await waitForRequests(2))
            #expect(!teardownFinished)
            #expect(!(await presenter.waitForTeardown(timeout: .zero)))
        }
        collapse.finish()
        await teardown.value
        #expect(await presenter.waitForTeardown(timeout: .zero))
        #expect(await opening.value == nil)
        #expect(teardownFinished)
        #expect(requests == (systemCompletes ? [.expanded, .embedded] : [.expanded]))
        #expect(replacement.player === newPlayer)
        #expect(newPlayer.rate == 0)
        #expect(!presenter.isPresented && !presenter.isTransitioning)
        presenter.reset()
    }

    @Test func nativeTeardownFinishesBeforeTheBrowserIsRestored() throws {
        let native = try source("NativeApplePlayerPresentation.swift")
        #expect(native.contains("await teardownTask?.value"))
        #expect(native.contains("let pending = teardownTask"))
        let player = try source("PlayerView.swift")
        let start = try #require(player.range(of: "private func scheduleImmersiveDismiss(reason:"))
        let end = try #require(player.range(of: "private func handleScenePhaseChange", range: start.upperBound..<player.endIndex))
        let dismiss = String(player[start.lowerBound..<end.lowerBound])
        let nativeWait = try #require(dismiss.range(of: "await nativeApplePlayer.waitForTeardown(timeout: NativeApplePlayerPresentation.teardownBudget)"))
        let sceneWait = try #require(dismiss.range(of: "await PlayerSceneTeardownWaiter.waitForDisconnection"))
        let windowClose = try #require(dismiss.range(of: "dismissDedicatedPlayerWindow()"))
        let restore = try #require(dismiss.range(of: "scheduleMainWindowRestoreIfNeeded()"))
        #expect(nativeWait.lowerBound < sceneWait.lowerBound)
        #expect(nativeWait.lowerBound < windowClose.lowerBound)
        let ownershipCheck = try #require(dismiss.range(of: "guard immersiveDismissGeneration == generation",
            range: nativeWait.upperBound..<windowClose.lowerBound))
        #expect(dismiss[ownershipCheck.upperBound..<windowClose.lowerBound].contains("if !nativeTornDown"))
        #expect(windowClose.lowerBound < sceneWait.lowerBound)
        #expect(player.contains("if appState.isPlayerSessionClosing(sessionID) { return }"))
        #expect(sceneWait.lowerBound < restore.lowerBound)
    }

    enum CancelCase: Sendable, CaseIterable, Equatable { case cancelledTask, obsoleteRequest, reversed, closesDuringReturn }

    @Test(arguments: CancelCase.allCases)
    func cancellingExpandKeepsTheSamePausedWindowUnlessItIsClosed(_ scenario: CancelCase) async throws {
        let (allowExpand, expand) = AsyncStream<Void>.makeStream()
        let (allowReturn, collapse) = AsyncStream<Void>.makeStream()
        defer { expand.finish(); collapse.finish() }
        var ownsRequest = true
        var requests: [AVExperienceController.Experience] = []
        func waitForRequests(_ count: Int) async throws -> Bool {
            for _ in 0..<100 {
                if requests.count >= count { return true }
                try await Task.sleep(for: .milliseconds(10))
            }
            return requests.count >= count
        }
        let presenter = NativeApplePlayerPresentation { _, destination in
            requests.append(destination)
            if destination == .expanded {
                for await _ in allowExpand {}
                return scenario == .reversed ? .reversed(reason: .transitionCancelled) : .completed
            }
            for await _ in allowReturn {}
            return .completed
        }
        let item = AVPlayerItem(asset: AVMutableComposition())
        let player = AVPlayer(playerItem: item)
        let blank = AnyView(Color.clear)
        let info = NativePlayerInformation(title: "Still watching")
        let controller = presenter.embeddedController(player: player, information: info, overlay: blank,
            interactiveOverlay: false, subtitles: blank, tools: blank)
        let presentation = Task {
            await presenter.present(player: player, information: info, preferredPlaybackRate: 1.5, overlay: blank,
                interactiveOverlay: false, canContinue: { ownsRequest }, configurePlacement: { _ in })
        }
        try #require(await waitForRequests(1))
        #expect(presenter.isTransitioning)
        if scenario == .cancelledTask { presentation.cancel() } else { ownsRequest = false }
        expand.finish()
        if scenario != .reversed {
            try #require(await waitForRequests(2))
            #expect(presenter.isTransitioning)
            if scenario == .closesDuringReturn {
                presenter.reset()
                #expect(controller.player == nil)
                #expect(!(await presenter.waitForTeardown(timeout: .zero)))
            }
        }
        collapse.finish()
        #expect(!(await presentation.value))
        #expect(await presenter.waitForTeardown(timeout: .seconds(1)))
        #expect(requests == (scenario == .reversed ? [.expanded] : [.expanded, .embedded]))
        #expect(!presenter.isPresented && !presenter.isTransitioning)
        if scenario == .closesDuringReturn {
            #expect(controller.player == nil)
        } else {
            #expect(controller.player === player)
            #expect(player.currentItem === item)
            #expect(player.rate == 0)
            #expect(player.defaultRate == 1.5)
            #expect(!controller.showsPlaybackControls)
        }
        presenter.reset()
    }

    /// Batch 45 (acceptance turn V, candidate 60): on Apple's player, opening
    /// VPStudio Cinema expands the player so the room can dock it. Leaving the
    /// room left that expansion up, so the dock rule saw "still away" and the
    /// window came back with no controls. Leaving the room now collapses an
    /// expansion made for it, and the collapse shows the dock.
    @Test func leavingAnAppRoomCollapsesTheExpansionMadeForItSoTheDockReturns() {
        func collapses(wasOpen: Bool = true, isOpen: Bool = false, expanded: Bool = true, forRoom: Bool = true,
                       reason: ImmersiveDismissReason = .userInitiated, closing: Bool = false) -> Bool {
            NativeApplePlayerPolicy.collapsesOnAppRoomExit(wasRoomOpen: wasOpen, isRoomOpen: isOpen, isExpanded: expanded,
                expandedForAppRoom: forRoom, dismissReason: reason, isClosing: closing)
        }
        // The failing case: the dock rule alone says no while Apple's player is up.
        #expect(!PlayerControlVisibilityPolicy.showsDockOnReturnToWindow(wasAway: true, isAway: true,
                                                                         isClosing: false, isLocked: false))
        #expect(collapses())
        #expect(collapses(reason: .memoryPressure))
        // Kept: going on to Apple's theater or another room, a player
        // expanded before the room, closing, suspension, or no room change.
        #expect(!collapses(reason: .switchingEnvironment))
        #expect(!collapses(reason: .suspension))
        #expect(!collapses(reason: .playerClosed))
        #expect(!collapses(forRoom: false))
        #expect(!collapses(closing: true))
        #expect(!collapses(expanded: false))
        #expect(!collapses(wasOpen: false))
        #expect(!collapses(isOpen: true))
    }

    @Test func nativeCollapseExitsOnlyAnOpenAppEnvironment() {
        #expect(NativeApplePlayerPolicy.shouldDismissAppEnvironmentOnCollapse(
            wasExpanded: true, isExpanded: false, isClosing: false,
            usesNativeSurface: true, isAppEnvironmentOpen: true))
        for variant in 0..<5 {
            #expect(!NativeApplePlayerPolicy.shouldDismissAppEnvironmentOnCollapse(
                wasExpanded: variant != 0, isExpanded: variant == 1,
                isClosing: variant == 2, usesNativeSurface: variant != 3,
                isAppEnvironmentOpen: variant != 4))
        }
    }

    @Test func nativeHandoffUsesSystemExperienceInsteadOfAnExtraPlayerOrWindowResize() throws {
        let source = try source("NativeApplePlayerPresentation.swift")
        #expect(source.contains("AVPlayerViewController()"))
        #expect(source.contains("controller.player = player"))
        #expect(source.contains("experience.configuration.expanded.fallbackPlacement = .over(scene: scene)"))
        #expect(source.contains("let result = await requestExpandedExperience(controller, canStart: canContinue)"))
        let availability = try #require(source.range(of: "guard isAvailable(experience) else {"))
        let transition = try #require(source.range(of: "return await transition(experience, .expanded)"))
        #expect(availability.lowerBound < transition.lowerBound)
        #expect(source.contains("transitionExperience: { await $0.transition(to: $1) }"))
        #expect(source.contains("await transition(controller.experienceController, .embedded)"))
        #expect(!source.contains("AVPlayer(url:"))
        #expect(!source.contains("requestGeometryUpdate"))
        #expect(source.contains("guard playerController === controller else { return false }"))
        #expect(source.contains("guard let playerController, playerController.experienceController === controller else { return }"))
        #expect(source.contains("TransportSnapshot(player: player, continueIfPlaying: admittedRequest == nil && bitmap == nil)"))
        #expect(source.contains("player.currentItem === snapshot.item"))
        #expect(source.contains("player.rate = snapshot.rate"))
        #expect(source.contains("systemTransitionTransport = (player, transport)"))
        #expect(source.contains("if !transport.keepsPlaying { player.pause() }"))
        #expect(source.contains("snapshot.needsPositionRecovery(actual: player.currentTime().seconds)"))
    }

    @Test func nativeCaptionsAndNextEpisodeRemainConnectedToTheActiveSession() throws {
        let native = try source("NativeApplePlayerPresentation.swift")
        let player = try source("PlayerView.swift")
        #expect(native.contains("engine.currentSubtitleText"))
        #expect(native.contains("engine.subtitlesEnabled"))
        #expect(native.contains("controller.contentOverlayView"))
        #expect(native.contains("UIHostingConfiguration { overlay }.margins(.all, 0).makeContentView()"))
        #expect(!native.contains("controller.addChild("))
        #expect(player.contains("nativeApplePlayer.updateOverlay(nativePlayerOverlay, interactive: false)"))
        #expect(player.contains("autoPlayNextPrompt(nextEpisode, placement: placement)"))
        let overlayStart = try #require(player.range(of: "private var nativePlayerOverlay: AnyView"))
        let overlayEnd = try #require(player.range(of: "private func syncNativeApplePlaybackRate", range: overlayStart.upperBound..<player.endIndex))
        let overlay = player[overlayStart.lowerBound..<overlayEnd.lowerBound]
        #expect(overlay.contains("NativeAppleSubtitleOverlay("))
        #expect(!overlay.contains("autoPlayNextOverlay"))
        #expect(!overlay.contains("autoPlayNextPrompt("))
        #expect(!overlay.contains("NativeAppleSkipActionUpdater("))
        #expect(player.contains(".onChange(of: nativeNextEpisodeAction, initial: true)"))
        #expect(player.contains("nativeApplePlayer.updateNextEpisodeAction(action,"))
        #expect(player.contains("onPlay: { playNextEpisodeNow() }, onCancel: { cancelAutoPlayNextCountdown() }"))
        #expect(native.contains("contextualActions.bind(to: playerController, isActive: isPresented && !isTransitioning)"))
        #expect(player.contains("nativeApplePlayer.replacePlayerIfPresented(player, information: nativePlayerInformation,"))
        #expect(player.contains("PlayerEpisodeDisplayPolicy.playbackTitle(seriesTitle: resolvedMediaTitle, episodeDisplayTitle: activeEpisodeDisplayTitle)"))
        #expect(native.contains("itemInformation.update(information, player: player)"))
        #expect(native.contains("player.defaultRate = PlayerViewStatePolicy.playbackStartRate(preferredPlaybackRate)"))
        #expect(player.contains("let rate = avPlayer.defaultRate"))
        #expect(player.contains("syncNativeApplePlaybackRate()"))
        let cleanupStart = try #require(player.range(of: "private func cleanupPlayback("))
        let cleanupEnd = try #require(player.range(of: "// MARK: - Scrobbling", range: cleanupStart.upperBound..<player.endIndex))
        let cleanup = String(player[cleanupStart.lowerBound..<cleanupEnd.lowerBound])
        #expect(cleanup.contains("if clearSession {"))
        #expect(cleanup.contains("appState.beginClosingPlayerSession(sessionID)"))
        #expect(cleanup.contains("nativeApplePlayer.reset()"))
        #expect(player.contains("nativeApplePlayer.detachPlayerForStreamTransition()"))
        #expect(player.contains("NativeApplePlayerPolicy.shouldDismissAppEnvironmentOnCollapse("))
    }

    @Test func embeddedControllerIsReusedAndNeverReplacesTheActiveAsset() {
        let presenter = NativeApplePlayerPresentation()
        let player = AVPlayer()
        let empty = AnyView(Color.clear)
        let first = presenter.embeddedController(player: player, information: .init(title: "Film"), preferredPlaybackRate: 1.5, overlay: empty,
                                                 interactiveOverlay: false, subtitles: empty, tools: empty)
        let second = presenter.embeddedController(player: player, information: .init(title: "Film"), overlay: empty,
                                                  interactiveOverlay: false, subtitles: empty, tools: empty)
        #expect(first === second)
        #expect(first.player === player)
        #expect(!first.showsPlaybackControls)
        #expect(player.defaultRate == 1.5)
        #expect(first.customInfoViewControllers.count == 2)
        #expect(!presenter.hasMountedPlayer(for: player))
        presenter.reset()
        #expect(first.player == nil)
        let staleUpdate = presenter.embeddedController(player: player, information: .init(title: "Closed"), overlay: empty,
            interactiveOverlay: false, subtitles: empty, tools: empty, existingController: first)
        #expect(staleUpdate === first)
        #expect(staleUpdate.player == nil)
        #expect(!presenter.isPresented)
    }

    @Test func confirmedMultiviewCanSwitchTo2DAndBackOnTheSamePausedPlayer() async throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let url = Bundle(for: DepthFixtureMarker.self).url(forResource: "SpatialFixtureMultiview", withExtension: "mov")
            ?? root.appendingPathComponent("VPStudioTests/Fixtures/NativeMedia/SpatialFixtureMultiview.mov")
        let asset = AVURLAsset(url: url)
        let format = try #require(await SpatialVideoTitleDetector.detectAssetFormat(from: asset))
        #expect(format == .multiviewHEVC)
        #expect(try await asset.loadTracks(withMediaType: .audio).isEmpty)

        let item = AVPlayerItem(asset: asset)
        let player = AVPlayer(playerItem: item)
        let presenter = NativeApplePlayerPresentation()
        defer { presenter.reset() }
        presenter.recordNativeVideoFormat(format, item: item, player: player)
        let controller = mount(presenter, player: player)
        let time = player.currentTime()
        #expect(presenter.videoDepthMode(for: player, item: item) == .automatic)
        #expect(!controller.requiresMonoscopicViewingMode)

        #expect(presenter.selectVideoDepth(.flat, for: player, item: item))
        #expect(controller.requiresMonoscopicViewingMode)
        presenter.recordNativeVideoFormat(format, item: item, player: player)
        #expect(mount(presenter, player: player) === controller)
        #expect(presenter.videoDepthMode(for: player, item: item) == .flat)
        #expect(controller.requiresMonoscopicViewingMode)
        #expect(presenter.selectVideoDepth(.automatic, for: player, item: item))
        #expect(!controller.requiresMonoscopicViewingMode)
        #expect(controller.player === player && player.currentItem === item)
        #expect(player.rate == 0 && player.defaultRate == 1.5 && player.currentTime() == time)
    }

    @Test func depthChoiceDoesNotFollowAReplacementOrAdmitPackedOrProjectedVideo() {
        let presenter = NativeApplePlayerPresentation()
        defer { presenter.reset() }
        let original = AVPlayerItem(asset: AVMutableComposition())
        let player = AVPlayer(playerItem: original)
        let controller = mount(presenter, player: player)
        for format: AssetSpatialVideoFormat in [.sideBySide, .overUnder, .projected(.equirectangular)] {
            presenter.recordNativeVideoFormat(format, item: original, player: player)
            #expect(presenter.videoDepthMode(for: player, item: original) == nil)
            #expect(!presenter.selectVideoDepth(.flat, for: player, item: original))
        }
        presenter.recordNativeVideoFormat(.multiviewHEVC, item: original, player: player)
        #expect(presenter.selectVideoDepth(.flat, for: player, item: original))
        presenter.detachPlayerForStreamTransition()
        #expect(!controller.requiresMonoscopicViewingMode)
        #expect(!presenter.selectVideoDepth(.automatic, for: player, item: original))

        let next = AVPlayerItem(asset: AVMutableComposition())
        let replacement = AVPlayer(playerItem: next)
        #expect(mount(presenter, player: replacement) === controller)
        #expect(!controller.requiresMonoscopicViewingMode)
        #expect(presenter.videoDepthMode(for: replacement, item: next) == nil)
        presenter.recordNativeVideoFormat(.multiviewHEVC, item: original, player: replacement)
        #expect(!presenter.selectVideoDepth(.flat, for: replacement, item: original))
        presenter.recordNativeVideoFormat(.multiviewHEVC, item: next, player: replacement)
        #expect(presenter.videoDepthMode(for: replacement, item: next) == .automatic)
    }

    private final class DepthFixtureMarker {}

    private func mount(_ presenter: NativeApplePlayerPresentation, player: AVPlayer) -> AVPlayerViewController {
        let empty = AnyView(Color.clear)
        return presenter.embeddedController(player: player, information: .init(title: "Stereo"), preferredPlaybackRate: 1.5,
            overlay: empty, interactiveOverlay: false, subtitles: empty, tools: empty)
    }

    @Test func expandedReplacementDoesNotRebindCurrentCaptionGraphOrReattachProgressiveItem() throws {
        let native = try source("NativeApplePlayerPresentation.swift")
        let start = try #require(native.range(of: "func replacePlayerIfPresented("))
        let end = try #require(native.range(of: "func detachPlayerForStreamTransition(", range: start.upperBound..<native.endIndex))
        let replacement = String(native[start.lowerBound..<end.lowerBound])
        let identity = try #require(replacement.range(of: "guard controller.player !== player else { return false }"))
        let clear = try #require(replacement.range(of: "captionSelectionGroup = nil"))
        let bind = try #require(replacement.range(of: "controller.player = player"))
        let deferOutputs = try #require(replacement.range(of: "deferredExpandedCaptionItem = isPresented ? player.currentItem : nil"))
        #expect(identity.lowerBound < clear.lowerBound && clear.lowerBound < bind.lowerBound)
        #expect(deferOutputs.lowerBound < bind.lowerBound)
        #expect(native.contains("let restoresWindowOutputs = defersWindowOutputs && !isPresented && !isTransitioning"))
        #expect(native.contains("preservesNativeCueUntilReady: restoresWindowOutputs"))

        let player = try source("PlayerView.swift")
        #expect(player.contains("&& (!nativeApplePlayer.isPresented || usesNativeHLSItem(player))"))
        #expect(player.contains("isHLS: usesNativeHLSItem(player)"))
    }

    @Test func expansionPreservesTheSelectedEnvironmentAndHasOnlyOneNativeSurface() throws {
        let player = try source("PlayerView.swift")
        let start = try #require(player.range(of: "private func openAppleEnvironmentFromSystemPicker("))
        let end = try #require(player.range(of: "private func clearEnvironmentSelection() async", range: start.upperBound..<player.endIndex))
        let expand = String(player[start.lowerBound..<end.lowerBound])
        #expect(!expand.contains("await clearEnvironmentSelection()"))
        #expect(expand.contains("preferenceIsCurrent() && trackSourceRevision == sourceRevision"))
        let spaceGuard = try #require(expand.range(of: "guard PlayerAppleTheaterPolicy.leavesAppSpaceBeforeSystemTheater("))
        let leave = try #require(expand.range(of: "dismissImmersiveIfNeeded(reason: .switchingEnvironment)"))
        #expect(spaceGuard.lowerBound < leave.lowerBound)
        if spaceGuard.upperBound < leave.lowerBound {
            #expect(expand[spaceGuard.upperBound..<leave.lowerBound].contains("isAppSpaceOpen: departure.isOpen) else { return true }"))
        }
        #expect(!expand.contains("expandAppleEnvironmentWindowIfAvailable"))
        #expect(expand.contains("nativeApplePlayer.present(player: avPlayer"))
        #expect(player.contains("NativeApplePlayerSurface("))
        #expect(player.contains(".accessibilityHidden(!usesNativePlayerSurface)"))
        let native = try source("NativeApplePlayerPresentation.swift")
        #expect(native.contains("UIViewControllerRepresentable"))
        #expect(native.contains("controller.customInfoViewControllers = [captions, playback]"))
        let geometryStart = try #require(player.range(of: "private func applyVisionOSWindowGeometry(cancelPendingTask:"))
        let geometryEnd = try #require(player.range(of: "private func appleEnvironmentFreeformGeometryPreferences()", range: geometryStart.upperBound..<player.endIndex))
        let geometry = String(player[geometryStart.lowerBound..<geometryEnd.lowerBound])
        let nativeGuard = try #require(geometry.range(of: "guard !nativeApplePlayer.isPresented, !nativeApplePlayer.isTransitioning else"))
        #expect(geometry.contains("resizablePlaybackHost == ObjectIdentifier(windowScene)"))
        #expect(geometry.contains("PlayerAspectRatioPolicy.fittedWindow("))
        let firstResize = try #require(geometry.range(of: "requestGeometryUpdate"))
        #expect(nativeGuard.lowerBound < firstResize.lowerBound)
    }

    @Test func dockingRegionEnclosesBothDimensionsAndKeepsWorldPlacement() throws {
        let root = Entity()
        root.position = [1, 0, 2]
        let screen = Entity()
        screen.position = [0, 2, -5]
        root.addChild(screen)
        let dock = ImmersiveVideoDock.make()
        #expect(dock.components[DockingRegionComponent.self] == nil)
        root.addChild(dock)
        ImmersiveVideoDock.update(dock, screen: screen, width: 6, height: 3.375)
        let component = try #require(dock.components[DockingRegionComponent.self])
        #expect(abs(component.width - 8.1) < 0.001)
        #expect(dock.position(relativeTo: nil) == screen.position(relativeTo: nil))
        screen.orientation = simd_quatf(angle: 0.3, axis: [0, 1, 0])
        ImmersiveVideoDock.update(dock, screen: screen, width: 10, height: 3)
        #expect(dock.components[DockingRegionComponent.self]?.width == 10)
        #expect(simd_length(dock.orientation(relativeTo: nil).vector - screen.orientation(relativeTo: nil).vector) < 0.001)
    }

    @Test func systemReflectionMaterialLoadsFromTheShippingResourceBundle() async throws {
        _ = try await ImmersiveVideoDock.reflectionMaterial()
    }

    @Test func stationaryTiltedDockDoesNotRepeatedlyRescaleNativeVideo() {
        let root = Entity()
        let screen = ModelEntity()
        root.addChild(screen)
        screen.look(at: [0, 1.55, 0], from: [0, 2.05, -8], relativeTo: nil, forward: .positiveZ)
        screen.orientation *= simd_quatf(angle: -3 * Float.pi / 180, axis: [1, 0, 0])
        screen.isEnabled = false
        let dock = ImmersiveVideoDock.make()
        root.addChild(dock)
        #expect(ImmersiveVideoDock.update(dock, screen: screen, width: 4.5, height: 2.53125))
        for _ in 0..<30 {
            #expect(!ImmersiveVideoDock.update(dock, screen: screen, width: 4.5, height: 2.53125))
        }
        // System placement can adjust the live dock. A normal render update
        // must not reassert the same app request and rescale the movie again.
        dock.scale = SIMD3<Float>(repeating: 0.5)
        #expect(!ImmersiveVideoDock.update(dock, screen: screen, width: 4.5, height: 2.53125))
        screen.position.x += 0.01
        #expect(ImmersiveVideoDock.update(dock, screen: screen, width: 4.5, height: 2.53125))
        #expect(!ImmersiveVideoDock.update(dock, screen: screen, width: 4.5, height: 2.53125))
    }

    @Test func reflectingFloorUsesTheSameWorldOriginAsTheScreen() {
        var pose = matrix_identity_float4x4
        pose.columns.3.y = 1.6
        #expect(abs(CinemaImmersivePlacementPolicy.floorHeight(headTransform: pose, seatOffsetY: 0) - 0.15) < 0.001)
        #expect(abs(CinemaImmersivePlacementPolicy.floorHeight(headTransform: nil, seatOffsetY: 0) - 0.1) < 0.001)
        #expect(abs(CinemaImmersivePlacementPolicy.floorHeight(headTransform: pose, seatOffsetY: 0.2) - 0.35) < 0.001)
    }

    @Test func cinemaDoesNotRepublishAnAlreadyAttachedDockingRoot() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let cinema = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Immersive/Cinema/CinemaImmersiveContent.swift"), encoding: .utf8)
        #expect(cinema.contains("!content.entities.contains(where: { $0 === root })"))
        #expect(!cinema.contains("if let root = scene.rootEntity, root.parent == nil"))
        #expect(cinema.contains("scene.holdPlacement(headTracker)"))
        #expect(cinema.contains("scene.updateRoomPlacement(headTransform: placementHeadTransform,"))
        // The room's layout from the head pose and the screen's world position, and the floor
        // sitting at the fixed offset below the eye, are behavioural in CinemaRoomSceneTests and
        // CinemaRoomLayoutTests. What the view publishes into the RealityView content and which
        // head pose it passes stay pinned (only a seam for the view's entity-tree builder could replace them).
    }

    private func source(_ file: String) throws -> String {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/\(file)"), encoding: .utf8)
    }
}
#endif
