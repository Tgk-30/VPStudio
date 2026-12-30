import ImageIO
import SwiftUI
import Testing
@testable import VPStudio

@Suite("Viewing options reflect the active player", .serialized)
@MainActor
struct PlayerViewingOptionsTests {
    private typealias Policy = PlayerAppleTheaterPolicy

    @Test func expandedViewWaitsForTheOwnedSeekAndDoesNotMoveAnUnconfirmedFrame() async throws {
        #if VPSTUDIO_NATIVE_EXPANSION_POSITION_BASELINE
        let readiness = Policy.expansionReadiness(activeEngine: .avPlayer, isPreparing: false, hasNativePlayer: true,
            hasDecodedStartup: true, hasMountedPlayer: true, hasWindow: true, requiresCustomStereo: false, hasFailed: false)
        #expect(readiness.isWaiting, "A mounted, decoded player is not ready to move while its seek is still pending.")
        #else
        let owner = PlaybackCheckpointIdentity(streamID: "movie", episodeID: nil, preparationID: UUID())
        let differentOwner = PlaybackCheckpointIdentity(streamID: "movie", episodeID: nil, preparationID: UUID())
        var checkpoint = PlayerSeekCheckpoint()
        let started = checkpoint.begin(owner: owner, from: 26, to: 61)
        let seek = try #require(started)
        func position() -> Policy.NativePositionReadiness {
            Policy.nativePositionReadiness(isMoving: false, needsConfirmation: checkpoint.needsPositionConfirmation(for: owner),
                hasHeldSeek: checkpoint.heldPosition(for: owner) != nil)
        }
        func readiness(engine: PlayerEngineKind = .avPlayer) -> Policy.ExpansionReadiness {
            Policy.expansionReadiness(activeEngine: engine, isPreparing: false, hasNativePlayer: true,
                hasDecodedStartup: true, hasMountedPlayer: true, hasWindow: true, requiresCustomStereo: false, hasFailed: false,
                position: position())
        }
        #expect(readiness() == .waitingForSeek && readiness(engine: .ksPlayer) == .compatibility)
        #expect(offer(readiness(), engine: .avPlayer).action == .expandWhenReady)
        let id = UUID()
        let queued = Policy.PendingViewingExpansion(id: id, destination: .expanded, isOpening: false, waitingForSeek: true)
        let pending = Policy.viewingOffer(readiness: readiness(), activeEngine: .avPlayer, savedMode: .apple,
            isPreparing: false, sourceAdmitsAVPlayer: true, pendingExpansion: queued)
        #expect(pending.action == .cancelExpansion(id, .expanded) && pending.status == queued.status)
        #expect(pending.status.contains("reach your position"))
        var polls = 0
        let leftWaiting = await PlayerAppleTheaterStartupWaiter.waitUntilReady(maximumPollCount: 5, isCurrent: { true },
            isReady: { !readiness().isWaiting }, sleep: {
                polls += 1
                if polls == 1 {
                    checkpoint.resolve(seek, owner: differentOwner, acknowledgedPosition: 61, tolerance: 0.05)
                } else if polls == 2 {
                    checkpoint.resolve(seek, owner: owner, acknowledgedPosition: 59, tolerance: 0.05)
                }
            })
        #expect(leftWaiting && polls == 2 && readiness() == .positionUnconfirmed)
        #expect(!readiness().canRequestExpansion(confirmedNativeRoute: true))
        let blocked = offer(readiness(), engine: .avPlayer, mode: .apple)
        #expect(blocked.action == .returnToTimeline && !blocked.accepts(.expand) && blocked.accepts(.returnToTimeline))
        checkpoint.confirmResumedPicture(owner: differentOwner)
        #expect(readiness() == .positionUnconfirmed)
        checkpoint.confirmResumedPicture(owner: owner)
        #expect(readiness() == .ready)
        let retry = checkpoint.begin(owner: owner, from: 59, to: 61)
        let exact = try #require(retry)
        checkpoint.resolve(exact, owner: owner, acknowledgedPosition: 61, tolerance: 0.05)
        #expect(readiness() == .ready)
        #endif
    }

    #if !VPSTUDIO_NATIVE_EXPANSION_POSITION_BASELINE
    @Test func aNewTimelineActionRetiresAlreadyStartedCaptionPreparation() async {
        let requested = UUID()
        var current = requested
        var reportedError = false
        let prepared = await PlayerAppleTheaterPreflight.prepare(isCurrent: {
            Policy.canStageAtPosition(.settled, requestedRevision: requested, currentRevision: current)
        }, prepareCaptions: {
            current = UUID()
            // Even an already-acknowledged replacement is not the request
            // that prepared these captions while opening Expanded.
            return "prepared cue"
        }, requiresLoadedCaption: true, onCaptionUnavailable: { reportedError = true })
        #expect(prepared == nil && !reportedError)
        #expect(!Policy.canStageAtPosition(.seeking, requestedRevision: current, currentRevision: current))
        #expect(!Policy.canStageAtPosition(.unconfirmed, requestedRevision: current, currentRevision: current))
        #expect(Policy.canStageAtPosition(.settled, requestedRevision: current, currentRevision: current))
    }
    #endif

    @Test func theSavedEngineAloneDoesNotPromiseThisPreparationCanExpand() {
        let dock = Policy.primaryControl(readiness: .waitingForPlayer, canQueueNative: false,
            pending: false, transitioning: false)
        let sheet = offer(.waitingForPlayer, mode: .apple)
        #expect(dock == .viewingOptions)
        #expect(!sheet.accepts(.expandWhenReady))
        #expect(!sheet.offersNativeExpansion)
    }

    @Test func theExpandTargetKeepsTheFullscreenGlyphWhenItNeedsToExplainOptions() {
        let native = Policy.primaryControl(readiness: .ready, canQueueNative: true, pending: false, transitioning: false)
        let compatibility = Policy.primaryControl(readiness: .compatibility, canQueueNative: false,
            pending: false, transitioning: false)
        #expect(compatibility == .viewingOptions)
        #expect(compatibility.symbol == native.symbol)
    }

    @Test func admittedAVPlayerCanQueueAndPromoteWithoutAnEngineHandoff() {
        let waiting = offer(.waitingForPlayer, engine: .avPlayer)
        let attaching = offer(.waitingForWindow, engine: .avPlayer)
        let ready = offer(.ready, engine: .avPlayer, mode: .ksPlayerDirect)
        #expect(waiting.action == .expandWhenReady && attaching.action == .expandWhenReady)
        #expect(waiting.status == "Preparing video")
        #expect(attaching.status == "Waiting for the player window")
        #expect(ready.action.title == "Expand Video" && waiting.action.title == "Expand When Ready")
        #expect(ready.accepts(.expandWhenReady) && waiting.accepts(.expand))
        #expect(!ready.accepts(.restartInAVPlayer))
        #expect(ready.offersNativeExpansion)
    }

    @Test func unknownOrIncompatiblePreparationsDoNotPromiseExpansion() {
        for mode: PlayerPlaybackMode? in [nil, .ksPlayerDirect] {
            #expect(offer(.waitingForPlayer, mode: mode).action == .sources)
        }
        #expect(offer(.waitingForPlayer, mode: .apple, admits: false).action == .sources)
        #expect(offer(.waitingForPlayer, mode: .apple).action == .sources)
        for readiness: Policy.ExpansionReadiness in [.customStereo, .unavailable] {
            let result = offer(readiness, engine: .avPlayer, mode: .apple)
            #expect(result.action == .sourcesForExpansion && !result.offersNativeExpansion)
            #expect(!result.accepts(.expandWhenReady) && !result.accepts(.restartInAVPlayer))
            #expect(result.accepts(.sourcesForExpansion) && result.accepts(.sources))
        }
    }

    @Test func onlyTheNativeHeadOfThisPreparationCanWaitForExpansion() {
        let apple = PlayerPlaybackEngineRoute(streamID: "movie", playbackMode: .apple, orderedEngines: [.avPlayer])
        let direct = PlayerPlaybackEngineRoute(streamID: "movie", playbackMode: .ksPlayerDirect, orderedEngines: [.ksPlayer])
        let unavailable = PlayerPlaybackEngineRoute(streamID: "movie", playbackMode: .apple, orderedEngines: [])
        let fallback = PlayerPlaybackEngineRoute(streamID: "movie", playbackMode: nil, orderedEngines: [.ksPlayer, .avPlayer])
        for (engine, route, source, expected) in [
            (nil as PlayerEngineKind?, nil as PlayerPlaybackEngineRoute?, "movie", false),
            (nil, apple, "different-movie", false),
            (nil, apple, "movie", true),
            (nil, direct, "movie", false),
            (nil, unavailable, "movie", false),
            (nil, fallback, "movie", false),
            (.ksPlayer, apple, "movie", false),
            (.avPlayer, direct, "movie", true)
        ] {
            let canQueue = Policy.confirmsNativeStartup(activeEngine: engine, route: route, streamID: source)
            #expect(canQueue == expected)
            #expect(Policy.ExpansionReadiness.waitingForPlayer.canRequestExpansion(confirmedNativeRoute: canQueue) == expected)
            let dock = Policy.primaryControl(readiness: .waitingForPlayer, canQueueNative: canQueue,
                pending: false, transitioning: false)
            let sheet = offer(.waitingForPlayer, engine: engine, mode: .ksPlayerDirect, route: route, source: source)
            #expect(dock == (expected ? .expand : .viewingOptions))
            #expect(sheet.action == (expected ? .expandWhenReady : .sources))
        }
    }

    @Test func productionExpansionRechecksTheSameRouteAfterDeferringTheTap() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let player = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let sheet = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerViewingSheet.swift"), encoding: .utf8)
        #expect(player.contains("canQueueNativeExpansion: canQueueNativeExpansion,"))
        #expect(player.contains("canQueueNative: canQueueNativeExpansion,"))
        let opener = try #require(player.range(of: "private func openAppleEnvironmentFromSystemPicker("))
        let waits = try #require(player.range(of: "waitForNativeExpansionIfNeeded(", range: opener.upperBound..<player.endIndex))
        #expect(player[opener.upperBound..<waits.lowerBound].contains(
            "guard readiness.canRequestExpansion(confirmedNativeRoute: canQueueNativeExpansion) else"))
        #expect(sheet.contains("canQueueNative: canQueueNativeExpansion"))
    }

    @Test func reopeningViewingShowsThePendingRequestInsteadOfAnotherExpand() {
        let opening: Policy.ViewingOffer
        #if VPSTUDIO_VIEWING_PENDING_BASELINE
        opening = Policy.viewingOffer(readiness: .waitingForPlayer, activeEngine: .avPlayer,
            savedMode: .apple, isPreparing: true, sourceAdmitsAVPlayer: true, canQueueNative: true)
        #else
        opening = Policy.viewingOffer(readiness: .waitingForPlayer, activeEngine: .avPlayer,
            savedMode: .apple, isPreparing: true, sourceAdmitsAVPlayer: true, canQueueNative: true,
            pendingExpansion: .init(id: UUID(), destination: .expanded, isOpening: false))
        #endif
        #expect(opening.action.title == "Cancel Expansion")
        #expect(!opening.accepts(.expandWhenReady))
    }

    #if !VPSTUDIO_VIEWING_PENDING_BASELINE
    @Test func pendingCancellationBelongsToOneRequestAndStopsAtHandoff() {
        let id = UUID()
        let next = UUID()
        for destination: PlayerSubtitleExpansionRecovery.Destination in [.expanded, .cinema] {
            let other: PlayerSubtitleExpansionRecovery.Destination = destination == .expanded ? .cinema : .expanded
            let queued = Policy.PendingViewingExpansion(id: id, destination: destination, isOpening: false)
            let opening = Policy.PendingViewingExpansion(id: id, destination: destination, isOpening: true)
            let replacement = Policy.PendingViewingExpansion(id: next, destination: destination, isOpening: false)
            let cancel = Policy.ViewingOffer.Action.cancelExpansion(id, destination)
            #expect(queued.canCancel(id) && !queued.canCancel(next))
            #expect(!opening.canCancel(id) && !replacement.canCancel(id))
            for saved: PlayerPlaybackMode? in [nil, .apple, .ksPlayerDirect] {
                func viewing(_ request: Policy.PendingViewingExpansion?) -> Policy.ViewingOffer {
                    Policy.viewingOffer(readiness: .ready, activeEngine: .avPlayer, savedMode: saved,
                        isPreparing: false, sourceAdmitsAVPlayer: true, pendingExpansion: request)
                }
                let waiting = viewing(queued)
                #expect(waiting.action == cancel && waiting.accepts(cancel) && !waiting.isOpeningExpansion)
                #expect(waiting.status == destination.pendingMessage(isOpening: false))
                #expect(!waiting.accepts(.cancelExpansion(next, destination)))
                #expect(!waiting.accepts(.cancelExpansion(id, other)))
                #expect(!waiting.accepts(.expand) && !waiting.accepts(.restartInAVPlayer))
                #expect(!viewing(replacement).accepts(cancel))
                let inFlight = viewing(opening)
                #expect(inFlight.isOpeningExpansion && inFlight.action == .openingExpansion(destination))
                #expect(!inFlight.accepts(inFlight.action) && !inFlight.accepts(cancel) && !inFlight.accepts(.expand))
                let idle = viewing(nil)
                #expect(idle.action == .expand && !idle.accepts(cancel))
                #expect([waiting, inFlight, idle].allSatisfy { $0.route.active == .avPlayer && $0.route.savedDefault == saved })
            }
        }
    }

    #endif

    @Test func currentKSPlayerCanSuggestASeparateRestartOnlyForConfirmedEligibleAVPlayer() {
        let direct = offer(.compatibility, engine: .ksPlayer, mode: .ksPlayerDirect)
        #expect(direct.action == .chooseDefaultPlayer && direct.status == "Playing in a window")
        #expect(direct.route.activeTitle == "VPStudio Player" && direct.route.defaultTitle == "VPStudio Player")
        #expect(direct.explanation.contains("can’t expand"))
        let unsupported = offer(.compatibility, engine: .ksPlayer, mode: .apple, admits: false)
        #expect(unsupported.action == .sourcesForExpansion && unsupported.explanation.contains("Apple's player is already selected"))
        #expect(offer(.compatibility, engine: .ksPlayer, mode: .apple, preparing: true).action == .sources)
        let restart = offer(.compatibility, engine: .ksPlayer, mode: .apple)
        #expect(restart.action.title == "Restart in Apple's player" && restart.accepts(.restartInAVPlayer))
        #expect(!restart.accepts(.expand) && !restart.offersNativeExpansion)
    }

    @Test func viewingKeepsTheSavedPlayerSeparateFromTheMovieAction() {
        let direct = offer(.compatibility, engine: .ksPlayer, mode: .ksPlayerDirect)
        #expect(direct.route.matchingPlayerTitle == "VPStudio Player")
        #expect(direct.acceptsPrimary(.chooseDefaultPlayer) && !direct.acceptsPrimary(.expand))
        #expect(direct.accepts(.sources) && !direct.acceptsPrimary(.sources))
        for mode: PlayerPlaybackMode? in [nil, .apple, .ksPlayerDirect] {
            let native = offer(.ready, engine: .avPlayer, mode: mode)
            #expect(native.route.matchingPlayerTitle == (mode == .apple ? "Apple's player" : nil))
            #expect(native.acceptsPrimary(.expand) && native.acceptsPrimary(.expandWhenReady))
            #expect(!native.acceptsPrimary(.chooseDefaultPlayer))
            #expect(offer(.waitingForPlayer, mode: mode).route.matchingPlayerTitle == nil)
            for preparing in [true, false] {
                for eligible in [true, false] {
                    let current = offer(.compatibility, engine: .ksPlayer, mode: mode, preparing: preparing, admits: eligible)
                    #expect(current.acceptsPrimary(.chooseDefaultPlayer) == (mode == .ksPlayerDirect && !preparing && eligible))
                    #expect(current.acceptsPrimary(.restartInAVPlayer) == (mode == .apple && !preparing && eligible))
                    #expect(current.acceptsPrimary(.sourcesForExpansion) == (mode == .apple && !preparing && !eligible))
                    #expect(current.acceptsPrimary(.sources) == (mode == nil || preparing || (mode == .ksPlayerDirect && !eligible)))
                    #expect(!current.acceptsPrimary(.expand))
                }
            }
        }
    }

    @Test func openingTheaterClosesSourceNavigationUntilHandoffFinishes() {
        for destination: PlayerSubtitleExpansionRecovery.Destination in [.expanded, .cinema] {
            let opening = Policy.viewingOffer(readiness: .ready, activeEngine: .avPlayer, savedMode: .apple,
                isPreparing: false, sourceAdmitsAVPlayer: true,
                pendingExpansion: .init(id: UUID(), destination: destination, isOpening: true))
            #expect(!opening.accepts(.sources) && !opening.acceptsPrimary(.sources))
            #expect(!opening.acceptsPrimary(.sourcesForExpansion) && !opening.acceptsPrimary(.chooseDefaultPlayer))
        }
        #expect(offer(.ready, engine: .avPlayer, mode: .apple).accepts(.sources))
    }

    @Test func onlyAConfirmedAVPlayerDefaultCanOpenTheExpansionSourceShortcut() {
        let unavailable = offer(.compatibility, engine: .ksPlayer, mode: .apple, admits: false)
        #expect(unavailable.action.title == "Expanded Sources")
        #expect(unavailable.accepts(.sourcesForExpansion) && unavailable.accepts(.sources))
        #expect(!unavailable.offersNativeExpansion && !unavailable.accepts(.expand))
        for mode: PlayerPlaybackMode? in [nil, .ksPlayerDirect] {
            let other = offer(.compatibility, engine: .ksPlayer, mode: mode, admits: false)
            #expect(other.action == .sources)
            #expect(!other.accepts(.sourcesForExpansion))
        }
        #expect(!offer(.compatibility, engine: .ksPlayer, mode: .apple, preparing: true, admits: false)
            .accepts(.sourcesForExpansion))
    }

    @Test func systemPickerGuidanceFollowsTheExpandedStateAndTheSimulator() {
        #expect(Policy.pickerHint(isExpanded: false, isSimulator: false).hasPrefix("After expanding"))
        let expanded = Policy.pickerHint(isExpanded: true, isSimulator: false)
        #expect(!expanded.contains("After expanding"))
        #expect(expanded.contains("available Apple Environment"))
        for expanded in [false, true] {
            let hint = Policy.pickerHint(isExpanded: expanded, isSimulator: true)
            #expect(hint.contains("built-in Environments aren’t supported in Simulator"))
            #expect(!hint.contains("mountain menu"))
        }
    }

    #if !VPSTUDIO_NATIVE_AVAILABILITY_BASELINE
    @Test func systemExpansionRefusalKeepsTheCurrentVideoInsteadOfOfferingAPlayerSwitch() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let folder = root.appendingPathComponent("VPStudio/Views/Windows/Player")
        let native = try String(contentsOf: folder.appendingPathComponent("NativeApplePlayerPresentation.swift"), encoding: .utf8)
        #expect(native.contains("$0.availableExperiences.contains(.expanded)"))
        let direct = try #require(native.range(of: "if request == nil, bitmap == nil {"))
        let availability = try #require(native.range(of: "let isAvailable = expandedIsAvailable(experience)",
            range: direct.upperBound..<native.endIndex))
        let staging = try #require(native.range(of: "var transport = TransportSnapshot(player: player",
            range: direct.upperBound..<native.endIndex))
        #expect(availability.lowerBound < staging.lowerBound)
        #expect(native.contains("reportUnavailable(remember: !expandedIsAvailable(experience))"))
        let view = try String(contentsOf: folder.appendingPathComponent("PlayerView.swift"), encoding: .utf8)
        #expect(view.contains("hasConfirmedExpansionRefusal(for: avPlayer, scene: playerWindowScene)"))
        #expect(view.contains("onExpansionUnavailable: { systemExpansionUnavailable = true }"))
        #expect(view.contains("else if systemExpansionUnavailable {\n                PlayerAppleTheaterPolicy.systemExpansionUnavailable"))
        #expect(Policy.systemExpansionUnavailable.contains("Keep watching here") && !Policy.systemExpansionUnavailable.contains("Settings"))
    }
    #endif

    @Test func aConfirmedSystemRefusalOnlyOffersRetryForTheReadyNativeVideo() {
        func current(_ readiness: Policy.ExpansionReadiness, refusal: Bool,
                     pending: Policy.PendingViewingExpansion? = nil) -> Policy.ViewingOffer {
            Policy.viewingOffer(readiness: readiness, activeEngine: readiness == .compatibility ? .ksPlayer : .avPlayer,
                savedMode: .apple, isPreparing: false, sourceAdmitsAVPlayer: readiness != .compatibility,
                pendingExpansion: pending, systemRefusedExpansion: refusal)
        }
        let retry = current(.ready, refusal: true)
        #expect(retry.action == .retryExpansion && retry.accepts(.retryExpansion))
        #expect(!retry.accepts(.restartInAVPlayer) && !retry.accepts(.sourcesForExpansion))
        #expect(!retry.accepts(.expand) && !retry.offersNativeExpansion)
        #expect(current(.ready, refusal: false).action == .expand)
        #expect(!current(.ready, refusal: false).accepts(.retryExpansion))
        #expect(current(.positionUnconfirmed, refusal: true).action == .returnToTimeline)
        #expect(current(.compatibility, refusal: true).action == .sourcesForExpansion)
        let id = UUID()
        let pending = Policy.PendingViewingExpansion(id: id, destination: .expanded, isOpening: false)
        #expect(current(.ready, refusal: true, pending: pending).action == .cancelExpansion(id, .expanded))
        #expect(Policy.viewingShortcutDetail(readiness: .ready, canQueueNative: true, systemRefusedExpansion: true)
            == retry.status)
    }

    #if os(visionOS)
    @Test(arguments: [false, true])
    func theRetryExpandActionFitsAtRegularAndLargestText(largest: Bool) throws {
        let offer = Policy.viewingOffer(readiness: .ready, activeEngine: .avPlayer, savedMode: .apple,
            isPreparing: false, sourceAdmitsAVPlayer: true, systemRefusedExpansion: true)
        func doNotActivate() { Issue.record("Rendering invoked a viewer action") }
        let view = PlayerViewingContent(offer: offer,
            canOpenCinema: PlayerCinemaEnvironmentPolicy.canOpen(activeEngine: .avPlayer, hasAVPlayer: true), isCinemaSelected: false,
            isMovieWindowSelected: true, onPrimary: { _ in doNotActivate() }, onSources: doNotActivate,
            onCinema: doNotActivate, onWindow: doNotActivate,
            settingsAction: { EmptyView() }, importedEnvironmentAction: { EmptyView() })
        let width = largest ? 384 : 528
        let renderer = ImageRenderer(content: view.frame(width: CGFloat(width), alignment: .leading)
            .background(VPColor.abyss).environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large))
        let image = try #require(renderer.cgImage)
        #expect(image.width == width && image.height > 250 && offer.action.title == "Retry Expand")
        if let root = ProcessInfo.processInfo.environment["VPSTUDIO_DIRECT_EXPAND_RETRY_RENDER"] {
            let url = URL(fileURLWithPath: root, isDirectory: true)
                .appendingPathComponent(largest ? "retry-expand-largest.png" : "retry-expand-standard.png")
            let png = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
            CGImageDestinationAddImage(png, image, nil)
            try #require(CGImageDestinationFinalize(png))
        }
    }
    #endif

    @Test func expandedToolsAreWiredToTheActivePlayer() throws {
        let repository = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let views = repository.appendingPathComponent("VPStudio/Views/Windows/Player")
        let source = ProcessInfo.processInfo.environment["VPSTUDIO_EXPANDED_TOOLS_BASELINE_DIR"].map {
            URL(fileURLWithPath: $0).appendingPathComponent("PlayerView.swift")
        } ?? views.appendingPathComponent("PlayerView.swift")
        let player = try String(contentsOf: source, encoding: .utf8)
        let start = try #require(player.range(of: "private var nativePlayerToolsMenu:"))
        let end = try #require(player.range(of: "private var expandedSourceContext:", range: start.upperBound..<player.endIndex))
        let tools = player[start.upperBound..<end.lowerBound]
        try #require(tools.contains("PlayerExpandedToolsContent(information: currentPlaybackInformation"))
        #expect(tools.contains("onOpen: presentExpandedSources"))
        #expect(tools.contains("PlayerExpandedEpisodeButton(episodeTitle: nil, onOpen: { presentExpandedEpisodeBrowser() })"))
        #expect(tools.contains("presentServerNext(context, showsGuideFirst: true)"))
        #expect(tools.contains("CinemaSettingsPanel(settings: cinemaSettings)"))
        #expect(tools.contains("set: setDimSurroundings"))
        #expect(!tools.contains("openAppleEnvironmentFromSystemPicker") && !tools.contains("startPlaybackPreparation"))
    }

    #if !VPSTUDIO_EXPANDED_TOOLS_BASELINE
    @Test(arguments: [DynamicTypeSize.large, .accessibility5], [false, true])
    func expandedToolsRenderMovieAndSeriesWithoutOpeningTransport(size: DynamicTypeSize, isSeries: Bool) throws {
        let title = isSeries ? "The Last Observatory" : "Night Shift"
        let preview = MediaPreview(id: "fixture", type: isSeries ? .series : .movie, title: title)
        let information = PlayerMediaInformation(title: title, episodeID: isSeries ? "s2e4" : nil,
            episodeTitle: isSeries ? "S2 E4 · The Night the Stars Went Quiet" : nil,
            details: .init(media: nil, preview: preview), episode: nil, posterURL: nil, quality: nil, player: "AVPlayer",
            warnings: [], notice: .downloadsOnly)
        var sources = 0
        func doNotActivate() { Issue.record("Detached render activated a live tool.") }
        let surface = PlayerExpandedToolsContent(information: information, next: {
            if isSeries {
                PlayerExpandedToolsGroup(title: "Up Next") {
                    Text("S2 E5 · The Crossing").font(.headline)
                    Button("Play Next", action: doNotActivate)
                        .buttonStyle(VPButtonStyle(kind: .primary))
                }
            }
        }, watching: {
            if isSeries { PlayerExpandedEpisodeButton(episodeTitle: nil, onOpen: doNotActivate) }
            PlayerExpandedSourceButton(sourceName: isSeries ? "The Last Observatory.S02E04.mp4" : "Night Shift – Director’s Cut.mp4",
                onOpen: { sources += 1 })
            Button(action: doNotActivate) {
                PlayerToolRow(icon: "info.circle", title: information.navigationTitle, detail: nil)
            }
            .buttonStyle(.plain)
        }, viewing: {
            PlayerVideoDepthOptions(choice: .init(mode: .automatic, select: { _ in doNotActivate() }))
            Toggle("Dim Surroundings", isOn: .constant(false))
                .toggleStyle(DetachedExpandedToolsToggle())
        }, cinema: {
            Button(action: doNotActivate) {
                PlayerToolRow(icon: "slider.horizontal.3", title: "Cinema Settings", detail: nil)
            }
            .buttonStyle(.plain)
        }, closePlayer: doNotActivate)
        let width = size.isAccessibilitySize ? 392 : 528
        let renderer = ImageRenderer(content: surface.frame(width: CGFloat(width), alignment: .leading)
            .background(VPColor.abyss).environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, size))
        let image = try #require(renderer.cgImage)
        #expect(image.width == width && image.height > 300)
        #expect(sources == 0)
        #if os(visionOS)
        let host = SwiftUIViewDiagnosticHost.LiveHost(surface.environment(\.dynamicTypeSize, size),
                                                       width: CGFloat(width), height: 3_000)
        defer { host.close() }
        let text = host.accessibleText()
        let groups = try ["Apple Expanded View", "Playback", "Playback Sources", "Apple Environments",
                          PlayerAppleTheaterPolicy.expandedPickerHint, "VPStudio Cinema", "Choose a seat and adjust the lights.",
                          "Cinema Settings"].map { label in
            try #require(text.firstIndex { $0 == label || $0.hasPrefix(label + ":") || $0.hasPrefix(label + ",")
                || $0.hasPrefix(label + " ") || $0.hasPrefix(label + "\n") }, "\(label) missing in \(text)")
        }
        #expect(groups == groups.sorted() && Set(groups).count == groups.count, "\(text)")
        #expect(text[groups[0]].contains(title))
        #expect(text.filter { $0.contains("Choose a seat and adjust the lights.") }.count == 1)
        #expect(host.activate("Playback Sources"))
        #expect(sources == 1)
        #endif
        if let root = ProcessInfo.processInfo.environment["VPSTUDIO_EXPANDED_TOOLS_RENDER"] {
            let file = "\(isSeries ? "series" : "movie")-\(size.isAccessibilitySize ? "largest" : "standard").png"
            let path = URL(fileURLWithPath: root, isDirectory: true).appendingPathComponent(file)
            let png = try #require(CGImageDestinationCreateWithURL(path as CFURL, "public.png" as CFString, 1, nil))
            CGImageDestinationAddImage(png, image, nil)
            try #require(CGImageDestinationFinalize(png))
        }
    }

    private struct DetachedExpandedToolsToggle: ToggleStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack {
                configuration.label
                Spacer(minLength: VPSpace.tight)
                Text(configuration.isOn ? "On" : "Off").foregroundStyle(.secondary)
            }
        }
    }
    #endif


    @Test func confirmedDefaultReadBelongsToTheSheetAndNotItsNavigationPath() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let sheet = try String(contentsOf: root.appendingPathComponent(
            "VPStudio/Views/Windows/Player/PlayerViewingSheet.swift"), encoding: .utf8)
        #expect(!sheet.contains(".task(id: path)"))
        let stack = try #require(sheet.range(of: ".frame(idealWidth: 600, idealHeight: 700)"))
        let read = try #require(sheet.range(of: ".task(id: playbackModeReadID) { await refreshPlaybackMode() }"))
        #expect(stack.lowerBound < read.lowerBound)
        #expect(sheet.contains(".unavailable(retry: reloadPlaybackMode)"))
        #expect(sheet.contains("playbackModePreference.invalidate()\n        playbackModeReadID = UUID()"))
        #expect(sheet.contains("Button(action: retry)"))
    }

    @Test func theReadoutNeverSubstitutesSavedPreferenceForTheActiveEngine() {
        let blocked = offer(.compatibility, engine: .ksPlayer, mode: .apple, admits: false)
        #expect(blocked.route.activeTitle == "VPStudio Player" && blocked.route.defaultTitle == "Apple's player")
        #expect(blocked.action == .sourcesForExpansion)
        let opening = offer(.waitingForPlayer, mode: .apple)
        #expect(opening.route.activeTitle == "Not active yet" && opening.route.defaultTitle == "Apple's player")
        #expect(opening.action == .sources)
        let ready = offer(.ready, engine: .avPlayer, mode: .ksPlayerDirect)
        #expect(ready.route.activeTitle == "Apple's player" && ready.route.defaultTitle == "VPStudio Player")
        #expect(ready.action == .expand)
        let unread = offer(.compatibility, engine: .ksPlayer)
        #expect(unread.route.activeTitle == "VPStudio Player" && unread.route.defaultTitle == "Not confirmed")
        #expect(unread.action == .sources)
    }

    #if os(visionOS)
    #if !VPSTUDIO_NATIVE_EXPANSION_POSITION_BASELINE
    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func rendersQueuedSeekAndUnconfirmedTimelineRecovery(size: DynamicTypeSize) throws {
        let root = ProcessInfo.processInfo.environment["VPSTUDIO_QA_NATIVE_EXPANSION_POSITION_OUTPUT"]
        let width: CGFloat = size.isAccessibilitySize ? 480 : 600
        let suffix = size.isAccessibilitySize ? "largest" : "standard"
        let id = UUID()
        let pending = Policy.viewingOffer(readiness: .waitingForSeek, activeEngine: .avPlayer, savedMode: .apple,
            isPreparing: false, sourceAdmitsAVPlayer: true,
            pendingExpansion: .init(id: id, destination: .expanded, isOpening: false, waitingForSeek: true))
        try render(pending, width: width, size: size, cinema: .available, root: root, name: "position-waiting-\(suffix)")
        try render(offer(.positionUnconfirmed, engine: .avPlayer, mode: .apple), width: width, size: size,
                   cinema: .available, root: root, name: "position-recovery-\(suffix)")
    }
    #endif
    #if !VPSTUDIO_VIEWING_PENDING_BASELINE
    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func rendersPendingExpandedAndCinemaRequestsWithoutTransport(size: DynamicTypeSize) throws {
        let root = ProcessInfo.processInfo.environment["VPSTUDIO_QA_VIEWING_OPTIONS_OUTPUT"]
        let width: CGFloat = size.isAccessibilitySize ? 480 : 600
        let suffix = size.isAccessibilitySize ? "largest" : "standard"
        for (destination, name) in [(PlayerSubtitleExpansionRecovery.Destination.expanded, "expanded"), (.cinema, "cinema")] {
            let id = UUID()
            for isOpening in [false, true] {
                let offer = Policy.viewingOffer(readiness: .ready, activeEngine: .avPlayer, savedMode: .apple,
                    isPreparing: false, sourceAdmitsAVPlayer: true,
                    pendingExpansion: .init(id: id, destination: destination, isOpening: isOpening))
                let state = isOpening ? "opening" : "pending"
                try render(offer, width: width, size: size, cinema: .available,
                           root: root, name: "viewing-\(state)-\(name)-\(suffix)")
            }
        }
    }
    #endif

    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func savedDefaultReadFailureAndRetryKeepTheActiveEngine(size: DynamicTypeSize) async throws {
        struct ReadFailure: Error {}
        let store = PlayerPlaybackModePreference()
        let root = ProcessInfo.processInfo.environment["VPSTUDIO_QA_VIEWING_OPTIONS_OUTPUT"]
        let suffix = size.isAccessibilitySize ? "largest" : "standard"
        let width: CGFloat = size.isAccessibilitySize ? 480 : 600
        let checking = offer(.ready, engine: .avPlayer, mode: store.mode)
        #expect(checking.action == .expand)
        try render(checking, width: width, size: size, cinema: .available, feedback: .checking,
                   root: root, name: "viewing-read-checking-\(suffix)")

        await store.refresh { throw ReadFailure() }
        #expect(store.mode == nil && store.errorMessage != nil)
        let failed = offer(.compatibility, engine: .ksPlayer, mode: store.mode)
        #expect(failed.route.activeTitle == "VPStudio Player" && failed.action == .sources)
        let readyDespiteFailure = offer(.ready, engine: .avPlayer, mode: store.mode)
        #expect(readyDespiteFailure.action == .expand)
        var retries = 0
        let retry: () -> Void = { retries += 1 }
        try render(failed, width: width, size: size, cinema: .unavailable, feedback: .unavailable(retry: retry),
                   root: root, name: "viewing-read-failed-\(suffix)")
        #expect(retries == 0)

        await store.refresh { "apple" }
        let recovered = offer(.compatibility, engine: .ksPlayer, mode: store.mode)
        #expect(store.errorMessage == nil && recovered.route.savedDefault == .apple)
        #expect(recovered.route.activeTitle == "VPStudio Player" && recovered.action == .restartInAVPlayer)
        try render(recovered, width: width, size: size, cinema: .unavailable,
                   root: root, name: "viewing-read-restored-\(suffix)")
    }

    @Test func aMovieInKSPlayerDoesNotPromptReselectingAnAlreadySavedAVPlayer() {
        let context = PlayerPlaybackEngineSettingsContext.viewing
        let mismatch = context.explanation(activeEngine: .ksPlayer, savedMode: .apple)
        #expect(mismatch.contains("already your default") && mismatch.contains("back to Viewing"))
        #expect(!mismatch.contains("Changing to"))
        #expect(!context.allowsReselectingSavedMode(afterSaveError: false))
        #expect(context.allowsReselectingSavedMode(afterSaveError: true))
        #expect(PlayerPlaybackEngineSettingsContext.failedVideo.allowsReselectingSavedMode(afterSaveError: false))
        let direct = context.explanation(activeEngine: .ksPlayer, savedMode: .ksPlayerDirect)
        #expect(direct.contains("Changing to Apple's player") && direct.contains("if the source is supported"))
    }

    @Test func rendersReadyQueuedDirectAndRestartOptionsWithoutPlayback() throws {
        let root = ProcessInfo.processInfo.environment["VPSTUDIO_QA_VIEWING_OPTIONS_OUTPUT"]
        try render(offer(.ready, engine: .avPlayer), width: 664, size: .large,
                   cinema: .available, root: root, name: "01-viewing-ready")
        try render(offer(.waitingForPlayer, engine: .avPlayer), width: 612, size: .large,
                   cinema: .available, root: root, name: "02-viewing-queue")
        try render(offer(.compatibility, engine: .ksPlayer, mode: .ksPlayerDirect), width: 452, size: .accessibility5,
                   cinema: .unavailable, root: root, name: "03-viewing-direct-largest")
        try render(offer(.compatibility, engine: .ksPlayer, mode: .apple), width: 612, size: .large,
                   cinema: .unavailable, root: root, name: "04-viewing-restart")
        try render(offer(.ready, engine: .avPlayer), width: 452, size: .accessibility5,
                   cinema: .selected, root: root, name: "05-viewing-cinema-largest")
        try render(offer(.ready, engine: .avPlayer), width: 664, size: .large,
                   cinema: .available, depth: .automatic, root: root, name: "06-viewing-stereo-auto")
        try render(offer(.ready, engine: .avPlayer), width: 452, size: .accessibility5,
                   cinema: .available, depth: .flat, root: root, name: "07-viewing-2d-largest")
        try render(offer(.compatibility, engine: .ksPlayer, mode: .ksPlayerDirect), width: 664, size: .large,
                   cinema: .available, baseOnly: true, root: root, name: "viewing-base-view")
        try render(offer(.compatibility, engine: .ksPlayer, mode: .ksPlayerDirect), width: 452, size: .accessibility5,
                   cinema: .available, baseOnly: true, root: root, name: "viewing-base-view-largest")
        try render(offer(.waitingForPlayer, mode: .apple), width: 452, size: .accessibility5,
                   cinema: .unavailable, root: root, name: "08-viewing-unconfirmed-largest")
        let apple = PlayerPlaybackEngineRoute(streamID: "movie", playbackMode: .apple, orderedEngines: [.avPlayer])
        try render(offer(.waitingForPlayer, mode: nil, route: apple), width: 452, size: .accessibility5,
                   cinema: .unavailable, root: root, name: "09-viewing-confirmed-largest")
        try render(offer(.compatibility, engine: .ksPlayer, mode: .apple, admits: false), width: 452, size: .accessibility5,
                   cinema: .unavailable, root: root, name: "10-viewing-unsupported-largest")
        try render(offer(.ready, engine: .avPlayer, mode: .ksPlayerDirect), width: 612, size: .large,
                   cinema: .available, root: root, name: "11-viewing-native-with-direct-default")
    }

    @Test func expandedSearchNeverReplacesAnAvailableQueueOrCrossesEpisodes() throws {
        let stream = try viewingStream()
        let other = stream.withStreamURL(try #require(URL(string: "https://1.1.1.1/other")))
        let episode = "series-s2e6"
        let session = PlayerSessionRequest(stream: stream, mediaTitle: "Series", mediaId: "omdb:series:tt1234567",
                                           imdbId: "tt1234567", episodeId: episode)
        let target = try #require(PlayerInSessionSourceTarget(session: session, episodeID: episode))
        let revision = UUID()
        func search(_ queue: [StreamInfo], _ scope: PlaybackSessionScope = .standard,
                    source: UUID? = nil, generation: UInt64 = 1, episodeID: String = "series-s2e6") -> Policy.ExpansionSearch? {
            .init(target: target, context: .init(sourceID: stream.id, sourceRevision: source ?? revision,
                  episodeID: episodeID, scope: scope), queue: queue, generation: generation)
        }
        let request = try #require(search([stream]))
        #expect(search([stream, stream]) == request)
        #expect(search([stream, other]) == nil)
        #expect(search([stream], episodeID: "series-s2e7") == nil)
        for scope in [PlaybackSessionScope.downloadsOnly, .serverHistory, .cloudTransfer] {
            #expect(search([stream], scope) == nil)
        }
        func action(_ current: Policy.ExpansionSearch?, mode: PlayerPlaybackMode? = .apple,
                    preparing: Bool = false, admits: Bool = false) -> Policy.ViewingOffer {
            Policy.viewingOffer(readiness: .compatibility, activeEngine: .ksPlayer, savedMode: mode,
                isPreparing: preparing, sourceAdmitsAVPlayer: admits, expansionSearch: current)
        }
        let direct = action(request)
        #expect(direct.action == .findForExpansion(request) && direct.acceptsPrimary(direct.action))
        #expect(direct.offersExpansionVersions && !direct.offersNativeExpansion)
        #expect(direct.accepts(.sources) && !direct.acceptsPrimary(.sourcesForExpansion))
        #expect(action(nil).action == .sourcesForExpansion && !action(nil).acceptsPrimary(direct.action))
        #expect(!action(search([], generation: 2)).acceptsPrimary(direct.action))
        #expect(!action(search([], source: UUID())).acceptsPrimary(direct.action))
        #expect(!action(request, mode: .ksPlayerDirect).acceptsPrimary(direct.action))
        #expect(!action(request, mode: nil).acceptsPrimary(direct.action))
        #expect(!action(request, preparing: true).acceptsPrimary(direct.action))
        #expect(action(request, admits: true).action == .restartInAVPlayer)
        let native = Policy.viewingOffer(readiness: .ready, activeEngine: .avPlayer, savedMode: .apple,
            isPreparing: false, sourceAdmitsAVPlayer: true, expansionSearch: request)
        #expect(native.action == .expand && !native.acceptsPrimary(direct.action))
    }

    private func viewingStream() throws -> StreamInfo {
        StreamInfo(streamURL: try #require(URL(string: "https://1.1.1.1/opaque")),
            quality: .hd1080p, codec: .h264, audio: .aac, source: .webDL, hdr: .sdr,
            fileName: "Movie.mpg", sizeBytes: nil, debridService: "fixture")
    }

    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func aRecoveryNoteDoesNotMoveThePictureInTheNextColumn(size: DynamicTypeSize) async throws {
        let restart = offer(.compatibility, engine: .ksPlayer, mode: .apple, admits: true)
        let grid = PlayerViewingContent(offer: restart, canOpenCinema: false, isCinemaSelected: false,
            isMovieWindowSelected: true, onPrimary: { _ in }, onSources: {}, onCinema: {}, onWindow: {}) {
                EmptyView()
            } importedEnvironmentAction: { EmptyView() }
            .frame(width: 548)
            .environment(\.dynamicTypeSize, size)
        let host = SwiftUIViewDiagnosticHost.LiveHost(grid, width: 548, height: 1_200)
        defer { host.close() }
        let loaded = await SwiftUIViewDiagnosticHost.waitUntil {
            host.accessibleText().contains { $0.contains(restart.action.title) }
        }
        try #require(loaded)
        let cards = SwiftUIViewDiagnosticHost.elements(host.rootView)
        let window = try #require(cards.first { $0.accessibilityLabel == EnvironmentPreviewRowPolicy.movieWindowTitle })
        let expanded = try #require(cards.first { $0.accessibilityLabel?.contains(restart.action.title) == true })
        let left = window.accessibilityFrame
        let right = expanded.accessibilityFrame
        #expect(left.width > 0 && left.maxX <= right.minX)
        #expect(right.height > left.height)
        #expect(abs(left.minY - right.minY) <= 1)
    }

    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func inRoomPickerAlignsCardsAndCancelClosesWithoutChangingRooms(size: DynamicTypeSize) async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let cabin = EnvironmentAsset(id: EnvironmentCatalogManager.bundledLakesideCabinID, name: "Lakeside Cabin",
            sourceType: .bundled, assetPath: EnvironmentCatalogManager.bundledLakesideCabinAssetPath,
            previewImagePath: EnvironmentCatalogManager.bundledLakesideCabinPreviewPath)
        try await database.saveEnvironmentAsset(cabin)
        let app = AppState(database: database, secretStore: TestSecretStore())
        var closed = 0
        let picker = RoomBackdropPicker(state: app, choose: { _ in Issue.record("Unexpected room change") },
            close: { closed += 1 })
            .environment(\.dynamicTypeSize, size)
        let host = SwiftUIViewDiagnosticHost.LiveHost(picker, width: 780, height: 550)
        defer { host.close() }
        let ready = await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains("Lakeside Cabin") }
        try #require(ready, "\(host.accessibleText())")
        let nodes = SwiftUIViewDiagnosticHost.elements(host.rootView)
        func frame(_ name: String) throws -> CGRect {
            try #require(nodes.first { $0.accessibilityLabel == name }?.accessibilityFrame)
        }
        let cancel = try frame("Cancel")
        let first = try frame("VPStudio Cinema")
        let second = try frame("Lakeside Cabin")
        #expect(cancel.height >= 60 && cancel.width >= 60)
        #expect(first.maxX < second.minX && abs(first.minY - second.minY) <= 1)
        try #require(host.activate("Cancel"))
        #expect(closed == 1)
    }

    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func baseFallbackAppearsOncePerTitleAndLeadsViewing(size: DynamicTypeSize) async throws {
        let title = PlayerTitleStereo.Title(media: "series", episode: "S1E1")
        let next = PlayerTitleStereo.Title(media: "series", episode: "S1E2")
        var state = PlayerTitleStereo()
        #expect(state.firstNotice(nil, for: title) == nil)
        let reason = NativeMVCFallback.tooSlow
        let first = state.firstNotice(reason, for: title)
        let message = try #require(first)
        #expect(message == reason.explanation)
        #expect(state.firstNotice(reason, for: title) == nil)
        #expect(state.firstNotice(.incomplete, for: title) == nil)
        #expect(state.firstNotice(.incomplete, for: next) == NativeMVCFallback.incomplete.explanation)

        let banner = PlayerTransientFeedbackBanner(message: message)
            .frame(width: 460).environment(\.dynamicTypeSize, size)
        let toast = SwiftUIViewDiagnosticHost.LiveHost(banner, width: 460, height: 320)
        defer { toast.close() }
        let announced = await SwiftUIViewDiagnosticHost.waitUntil { toast.accessibleText().contains(message) }
        try #require(announced, "\(toast.accessibleText())")
        let direct = offer(.compatibility, engine: .ksPlayer, mode: .ksPlayerDirect)
        let content = PlayerViewingContent(offer: direct, canOpenCinema: false, isCinemaSelected: false,
            isMovieWindowSelected: true, isPlayingBaseView: true, baseViewReason: reason,
            onPrimary: { _ in }, onSources: {}, onCinema: {}, onWindow: {}) {
                EmptyView()
            } importedEnvironmentAction: { EmptyView() }
            .environment(\.dynamicTypeSize, size)
        let host = SwiftUIViewDiagnosticHost.LiveHost(ScrollView { content }, width: 460, height: 540)
        defer { host.close() }
        let ready = await SwiftUIViewDiagnosticHost.waitUntil {
            host.accessibleText().contains { $0.contains(message) }
        }
        try #require(ready, "\(host.accessibleText())")
        let nodes = SwiftUIViewDiagnosticHost.elements(host.rootView)
        let notice = try #require(nodes.first { $0.accessibilityLabel?.contains(message) == true }?.accessibilityFrame)
        let window = try #require(nodes.first { $0.accessibilityLabel == EnvironmentPreviewRowPolicy.movieWindowTitle }?.accessibilityFrame)
        #expect(notice.height > 0 && notice.maxY <= window.minY)
        #expect(notice.maxY <= 540)
        #expect(!host.accessibleText().contains { $0.hasPrefix("Swap Eyes") })
        if let root = ProcessInfo.processInfo.environment["VPSTUDIO_QA_VIEWING_OPTIONS_OUTPUT"] {
            let image = try #require(ImageRenderer(content: banner).uiImage)
            let file = URL(fileURLWithPath: root).appendingPathComponent("base-toast-\(size).png")
            try #require(image.pngData()).write(to: file)
            try render(direct, width: 460, size: size, cinema: .unavailable, baseOnly: true,
                       reason: reason, root: root, name: "base-reason-\(size)")
        }
    }

    @MainActor @Observable
    fileprivate final class SwapState {
        var stereo = PlayerTitleStereo()
    }

    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func swapEyesReversesTheEffectiveOrderForOnlyThisTitle(size: DynamicTypeSize) async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let app = AppState(database: database, secretStore: TestSecretStore())
        let session = VPPlaybackSession(muted: true)
        defer { session.shutdown() }
        let picture = PlayerPicturePresentation()
        let name = "Film.Half-SBS.mkv"
        picture.adopt(session, name: name)
        picture.format = PlayerPictureFormat(name: name, container: nil,
            stereo: .init(packing: .sideBySide, rightEyeFirst: true, fullResolutionPerEye: true), baseView: false)
        let title = PlayerTitleStereo.Title(media: "series", episode: "first")
        let next = PlayerTitleStereo.Title(media: "series", episode: "second")
        let model = SwapState()
        let binding = Binding(get: { model.stereo.isSwapped(for: title) },
                              set: { model.stereo.setSwapped($0, for: title) })
        let content = PlayerFormatChoice(picture: picture, swapEyes: binding).environment(app)
            .environment(\.dynamicTypeSize, size)
        let host = SwiftUIViewDiagnosticHost.LiveHost(ScrollView { content }, width: 510, height: 760)
        defer { host.close() }
        let ready = await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains("Swap Eyes: Off") }
        try #require(ready, "\(host.accessibleText())")
        let frame = try #require(SwiftUIViewDiagnosticHost.elements(host.rootView).first {
            $0.accessibilityLabel == "Swap Eyes"
        }?.accessibilityFrame)
        #expect(frame.height >= 60 && frame.width >= 60)
        let authored = try #require(picture.format?.packing(name: name))
        #expect(authored == StereoFramePacking(.sideBySide, isHalf: false, rightEyeFirst: true))
        try #require(host.activate("Swap Eyes"))
        let changed = await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains("Swap Eyes: On") }
        try #require(changed, "\(host.accessibleText())")
        #expect(model.stereo.ordered(authored, for: title) == StereoFramePacking(.sideBySide, isHalf: false))
        #expect(model.stereo.ordered(authored, for: next) == authored)
        #expect(model.stereo.rightFirst(false, for: title))
        #expect(!model.stereo.rightFirst(true, for: title))
        #expect(!model.stereo.rightFirst(false, for: next))
        #expect(model.stereo.ordered(.init(.overUnder, isHalf: true), for: title)
                == StereoFramePacking(.overUnder, isHalf: true, rightEyeFirst: true))
        #expect(model.stereo.ordered(nil, for: title) == nil)
        try #require(host.activate("Swap Eyes"))
        #expect(model.stereo.ordered(authored, for: title) == authored)
        picture.format?.eyeChoice = .mono
        let hidden = await SwiftUIViewDiagnosticHost.waitUntil { !host.accessibleText().contains { $0.hasPrefix("Swap Eyes") } }
        #expect(hidden)
    }

    @Test func fullEyeMetadataOverridesOnlyMatchingFilenamePacking() {
        let title = "Film.3D.Half-SBS.mkv"
        let full = NativeStereoLayout(packing: .sideBySide, rightEyeFirst: true, fullResolutionPerEye: true)
        let original = NativeStereoLayout(packing: .sideBySide)
        let matched = PlayerView.windowPacking(mode: .sideBySide, title: title, isPlayingBaseView: false, layout: full)
        #expect(matched == StereoFramePacking(.sideBySide, isHalf: false, rightEyeFirst: true))
        #expect(PlayerView.windowPacking(mode: .sideBySide, title: title,
            isPlayingBaseView: true, layout: full) == nil)
        #expect(PlayerView.windowPacking(mode: .sideBySide, title: title,
            isPlayingBaseView: false, layout: original)?.isHalf == true)
        #expect(PlayerView.windowPacking(mode: .overUnder, title: "Film.Half-OU.mkv",
            isPlayingBaseView: false, layout: full) == StereoFramePacking(.overUnder, isHalf: true))
    }

    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func theBasePictureKeepsBothHalvesAndOffersNoDepthChoice(size: DynamicTypeSize) async throws {
        let picture = CGSize(width: 1_920, height: 1_080)
        let direct = offer(.compatibility, engine: .ksPlayer, mode: .ksPlayerDirect)
        for baseOnly in [false, true] {
            let packing = PlayerView.windowPacking(mode: .sideBySide, title: "Film.3D.Full-SBS.mkv",
                isPlayingBaseView: baseOnly, layout: nil)
            #expect((packing == nil) == baseOnly)
            let expected = baseOnly ? picture : CGSize(width: 960, height: 1_080)
            #expect(PlayerView.stereoShaped(picture, packing: packing) == expected)
            // Even a stale choice must not be mounted when disc metadata arrives.
            let content = PlayerViewingContent(offer: direct, canOpenCinema: false, isCinemaSelected: false,
                isMovieWindowSelected: true,
                videoDepth: .init(mode: .automatic, select: { _ in Issue.record("Unexpected depth change") }),
                isPlayingBaseView: baseOnly, onPrimary: { _ in }, onSources: {}, onCinema: {}, onWindow: {}) {
                    EmptyView()
                } importedEnvironmentAction: { EmptyView() }
                .environment(\.dynamicTypeSize, size)
            let host = SwiftUIViewDiagnosticHost.LiveHost(content, width: 600, height: 2_000)
            let settled = await SwiftUIViewDiagnosticHost.waitUntil {
                host.accessibleText().contains { $0.hasPrefix("Playing in 2D") || $0 == "Video Depth" }
            }
            let text = host.accessibleText()
            host.close()
            try #require(settled, "\(text)")
            #expect(text.contains { $0.hasPrefix("Playing in 2D") } == baseOnly)
            #expect(text.contains("3D") == !baseOnly)
            #expect(text.contains("2D") == !baseOnly)
        }
    }

    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func ownedVideoFormatAndPictureAdjustmentsAreSeparateTargets(size: DynamicTypeSize) async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let app = AppState(database: database, secretStore: TestSecretStore())
        let session = VPPlaybackSession(muted: true)
        defer { session.shutdown() }
        let picture = PlayerPicturePresentation()
        picture.adopt(session, name: "Example.mkv")
        let content = NavigationStack {
            PlayerViewingContent(offer: offer(.compatibility, engine: .ksPlayer, mode: .ksPlayerDirect),
                canOpenCinema: false, isCinemaSelected: false, isMovieWindowSelected: true,
                frameSession: session, picture: picture, onPrimary: { _ in }, onSources: {}, onCinema: {}, onWindow: {}) {
                    EmptyView()
                } importedEnvironmentAction: { EmptyView() }
        }
        .environment(app)
        .environment(\.dynamicTypeSize, size)
        let host = SwiftUIViewDiagnosticHost.LiveHost(content, width: 560, height: 1_800)
        defer { host.close() }
        let ready = await SwiftUIViewDiagnosticHost.waitUntil {
            // J52: the row names the current format, as Room Tools does.
            host.accessibleText().contains("Video Format: Auto · 2D") && host.accessibleText().contains("Picture Adjustments")
        }
        try #require(ready, "\(host.accessibleText())")
        let links = SwiftUIViewDiagnosticHost.elements(host.rootView)
        let format = try #require(links.first { $0.accessibilityLabel == "Video Format" }?.accessibilityFrame)
        let adjustments = try #require(links.first { $0.accessibilityLabel == "Picture Adjustments" }?.accessibilityFrame)
        #expect(format.height >= 60 && adjustments.height >= 60 && format.maxY + 7 <= adjustments.minY)
        try #require(host.activate("Video Format"))
        let choices = await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains("180°") }
        try #require(choices, "\(host.accessibleText())")
        try #require(host.activate("180°"))
        let action = await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains("Watch in 180°") }
        try #require(action)
        #expect(picture.format?.projection == .half && picture.openSurroundings == nil)
        let enter = try #require(SwiftUIViewDiagnosticHost.elements(host.rootView).first {
            $0.accessibilityLabel == "Watch in 180°"
        })
        #expect(enter.accessibilityFrame.height >= 60)
        picture.clearFormat()
        let retired = await SwiftUIViewDiagnosticHost.waitUntil { !host.accessibleText().contains("Watch in 180°") }
        #expect(retired && picture.openSurroundings == nil)
    }

    @Test func roomsAreCardsWithTheirPicturesAndTheOneOnShowIsMarked() async throws {
        let cabin = EnvironmentAsset(id: EnvironmentCatalogManager.bundledLakesideCabinID, name: "Lakeside Cabin",
            sourceType: .bundled, assetPath: EnvironmentCatalogManager.bundledLakesideCabinAssetPath,
            previewImagePath: EnvironmentCatalogManager.bundledLakesideCabinPreviewPath)
        let loft = EnvironmentAsset(id: "loft", name: "Skyline Loft", sourceType: .bundled, assetPath: "bundle://SkylineLoft.usdz",
            previewImagePath: "bundle://SkylineLoftPreview.jpg")
        var opened: [String] = []
        let ready = offer(.ready, engine: .avPlayer, mode: .apple, admits: true)
        let grid = PlayerViewingContent(offer: ready, canOpenCinema: true, isCinemaSelected: false, isMovieWindowSelected: false,
            rooms: [cabin, loft], currentRoomID: loft.id, onPrimary: { _ in }, onSources: {}, onCinema: {}, onWindow: {},
            onRoom: { opened.append($0.id) }) { EmptyView() } importedEnvironmentAction: { EmptyView() }
            .frame(width: 640)
        let text = SwiftUIViewDiagnosticHost.accessibleText(grid, height: 1_400)
        #expect(text.contains { $0.contains("Lakeside Cabin") } && text.contains { $0.contains("Skyline Loft") }, "\(text)")
        #expect(opened.isEmpty)
        // A bundled room's own preview resolves to a real, decodable picture.
        let urls = PlayerViewingRoomPicture.previewURLs(for: cabin)
        #expect(urls.contains { FileManager.default.fileExists(atPath: $0.path) }, "\(urls)")
        let picture = await PlayerViewingRoomPicture.preview(for: cabin, maxPixels: 320)
        #expect((picture?.width ?? 0) > 0 && (picture?.width ?? 0) <= 320)
        // An imported room's picture is read only from inside the managed folder.
        let managed = FileManager.default.temporaryDirectory.appendingPathComponent("rooms-\(UUID().uuidString)", isDirectory: true)
        let outside = EnvironmentAsset(id: "outside", name: "Elsewhere", sourceType: .imported, assetPath: "/private/etc/room.usdz",
            previewImagePath: "/private/etc/hosts")
        #expect(PlayerViewingRoomPicture.previewURLs(for: outside, managedDirectory: managed).isEmpty)
        let inside = EnvironmentAsset(id: "inside", name: "Mine", sourceType: .imported,
            assetPath: managed.appendingPathComponent("room.usdz").path,
            previewImagePath: managed.appendingPathComponent("preview.jpg").path)
        #expect(PlayerViewingRoomPicture.previewURLs(for: inside, managedDirectory: managed)
            .contains { $0.lastPathComponent == "preview.jpg" })
    }

    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func viewingIsAPictureGridOfPlacesEvenOnNarrowWindows(size: DynamicTypeSize) throws {
        func content(_ offer: Policy.ViewingOffer, cinema: CinemaFixture) -> some View {
            PlayerViewingContent(offer: offer, canOpenCinema: cinema != .unavailable, isCinemaSelected: cinema == .selected,
                isMovieWindowSelected: cinema != .selected, onPrimary: { _ in }, onSources: {}, onCinema: {}, onWindow: {}) {
                    EmptyView()
                } importedEnvironmentAction: {
                    PlayerViewingPlaceCard(title: "More Rooms", isCurrent: false) { PlayerViewingPlaceSymbol(systemImage: "pano") }
                }
                .frame(width: 384).environment(\.dynamicTypeSize, size)
        }
        let ready = offer(.ready, engine: .avPlayer, mode: .apple, admits: true)
        #expect(ready.action == .expand)
        let text = SwiftUIViewDiagnosticHost.accessibleText(content(ready, cinema: .available), height: 1_600)
        for place in [EnvironmentPreviewRowPolicy.movieWindowTitle, "VPStudio Cinema", "More Rooms"] {
            #expect(text.contains { $0.contains(place) }, "\(place) missing: \(text)")
        }
        #expect(text.contains { $0.contains(ready.action.title) }, "\(text)")
        // A ready Expand needs no sentence; recovery states keep one, on the card and below the grid.
        #expect(!text.contains(ready.explanation), "\(text)")
        let restart = offer(.compatibility, engine: .ksPlayer, mode: .apple, admits: true)
        #expect(restart.action == .restartInAVPlayer)
        let recovering = SwiftUIViewDiagnosticHost.accessibleText(content(restart, cinema: .unavailable), height: 1_600)
        #expect(recovering.contains { $0.contains(restart.action.title) }, "\(recovering)")
        #expect(recovering.contains(restart.explanation), "\(recovering)")
    }


    /// The only full-width light surface in this dark fixture is the
    /// primary action. Check the actual icon and text, not just its frame.
    private func primaryLabelInset(in image: CGImage) throws -> Int {
        let width = image.width
        let context = try #require(CGContext(data: nil, width: width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: image.height))
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        let edge = Int(2 * VPSpace.normal + VPSpace.roomy)
        let button = (0..<image.height).filter { y in
            pixels[y * width + edge] > 200 && pixels[y * width + width - edge] > 200
        }
        let top = try #require(button.first)
        let bottom = try #require(button.last)
        let ink = (top...bottom).filter { y in
            (edge..<(width - edge)).contains { x in pixels[y * width + x] < 100 }
        }
        let first = try #require(ink.first)
        let last = try #require(ink.last)
        return min(first - top, bottom - last)
    }

    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func simulatorEnvironmentGuidanceFitsTheViewerControls(size: DynamicTypeSize) throws {
        let root = ProcessInfo.processInfo.environment["VPSTUDIO_EXPAND_AVAILABILITY_RENDER_OUTPUT"]
        let suffix = size.isAccessibilitySize ? "largest" : "regular"
        try render(offer(.ready, engine: .avPlayer, mode: .apple), width: size.isAccessibilitySize ? 452 : 612, size: size,
                   cinema: .available, root: root, name: "availability-viewing-\(suffix)")
    }

    private enum CinemaFixture { case available, unavailable, selected }

    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func dedicatedDefaultPlayerChooserFitsAndDoesNotOfferRetryVideo(size: DynamicTypeSize) throws {
        let width = size.isAccessibilitySize ? 452 : 612
        let preference = PlayerPlaybackModePreference(initialMode: .apple)
        var selections = 0
        let view = PlayerPlaybackEngineSettingsContent(preference: preference, context: .viewing, activeEngine: .ksPlayer,
            onReload: {}, onSelect: { _ in selections += 1 })
            .padding(VPSpace.normal)
            .frame(width: CGFloat(width), alignment: .leading)
            .background(VPColor.abyss)
            .environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, size)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let result = try #require(renderer.cgImage)
        #expect(result.width == width * 2 && selections == 0)
        if let root = ProcessInfo.processInfo.environment["VPSTUDIO_QA_VIEWING_OPTIONS_OUTPUT"] {
            let name = size.isAccessibilitySize ? "default-chooser-largest.png" : "default-chooser-standard.png"
            let path = URL(fileURLWithPath: root, isDirectory: true).appendingPathComponent(name)
            let png = try #require(CGImageDestinationCreateWithURL(path as CFURL, "public.png" as CFString, 1, nil))
            CGImageDestinationAddImage(png, result, nil)
            try #require(CGImageDestinationFinalize(png))
        }
    }

    @discardableResult
    private func render(_ offer: Policy.ViewingOffer, width: CGFloat, size: DynamicTypeSize,
                        cinema: CinemaFixture, depth: NativeVideoDepthMode? = nil, baseOnly: Bool = false,
                        reason: NativeMVCFallback? = nil,
                        feedback: PlayerViewingEngineReadout.DefaultFeedback = .none, root: String?, name: String) throws -> CGImage {
        func unexpectedAction() { Issue.record("Rendering activated a Viewing control.") }
        let surface = PlayerViewingContent(offer: offer, canOpenCinema: cinema != .unavailable,
            isCinemaSelected: cinema == .selected, isMovieWindowSelected: cinema != .selected,
            videoDepth: depth.map { mode in PlayerVideoDepthChoice(mode: mode, select: { _ in unexpectedAction() }) },
            isPlayingBaseView: baseOnly, baseViewReason: reason, defaultFeedback: feedback, onPrimary: { _ in unexpectedAction() }, onSources: unexpectedAction,
            onCinema: unexpectedAction, onWindow: unexpectedAction) {
                Button("Default Player", systemImage: "slider.horizontal.3", action: unexpectedAction)
            } importedEnvironmentAction: {
                Button(action: unexpectedAction) {
                    PlayerViewingPlaceCard(title: "More Rooms", isCurrent: false) { PlayerViewingPlaceSymbol(systemImage: "pano") }
                }
            }
            .padding(VPSpace.normal)
            .frame(width: width, alignment: .leading)
            .background(VPColor.abyss)
            .environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, size)
        let renderer = ImageRenderer(content: surface)
        renderer.scale = 1
        let result = try #require(renderer.cgImage)
        #expect(result.width == Int(width) && result.height > 280)
        print("VIEWING_OPTIONS_RENDER \(name) dimensions=\(result.width)x\(result.height)")
        if let root {
            let path = URL(fileURLWithPath: root, isDirectory: true).appendingPathComponent(name + ".png")
            let png = try #require(CGImageDestinationCreateWithURL(path as CFURL, "public.png" as CFString, 1, nil))
            CGImageDestinationAddImage(png, result, nil)
            try #require(CGImageDestinationFinalize(png))
        }
        return result
    }
    #endif

    private func offer(_ readiness: Policy.ExpansionReadiness, engine: PlayerEngineKind? = nil,
                       mode: PlayerPlaybackMode? = nil, preparing: Bool = false, admits: Bool = true,
                       route: PlayerPlaybackEngineRoute? = nil, source: String = "movie") -> Policy.ViewingOffer {
        Policy.viewingOffer(readiness: readiness, activeEngine: engine, savedMode: mode,
            isPreparing: preparing, sourceAdmitsAVPlayer: admits,
            canQueueNative: Policy.confirmsNativeStartup(activeEngine: engine, route: route, streamID: source))
    }
}
