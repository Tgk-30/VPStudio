import Foundation
import Testing
#if os(visionOS)
import SwiftUI
#endif
@testable import VPStudio

@Suite("Native expansion preflight")
struct PlayerExpansionPreflightTests {
    @Test func inRoomExpandRevealsTheExistingPresentationInsteadOfRequestingAnother() {
        typealias Policy = PlayerAppleTheaterPolicy
        #expect(Policy.expansionFromAppRoom(isAppSpaceOpen: true, isTransitioning: false,
            isNativeExpanded: true, hasCurrentNativeSurface: true) == .revealExpandedPlayer)
        #expect(Policy.expansionFromAppRoom(isAppSpaceOpen: true, isTransitioning: false,
            isNativeExpanded: false, hasCurrentNativeSurface: true) == .requestExpansion)
        #expect(Policy.expansionFromAppRoom(isAppSpaceOpen: false, isTransitioning: false,
            isNativeExpanded: true, hasCurrentNativeSurface: true) == .ignore)
        #expect(Policy.expansionFromAppRoom(isAppSpaceOpen: true, isTransitioning: true,
            isNativeExpanded: true, hasCurrentNativeSurface: true) == .ignore)
        #expect(Policy.expansionFromAppRoom(isAppSpaceOpen: true, isTransitioning: false,
            isNativeExpanded: true, hasCurrentNativeSurface: false) == .ignore)
    }

    @Test func immersiveExpandUsesTheRoomExitWithoutChangingPlayback() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"),
                                encoding: .utf8)
        let start = try #require(source.range(of: "private func expandFromImmersiveControls("))
        let end = try #require(source.range(of: "private func reconcileSavedPlaybackMode()", range: start.upperBound..<source.endIndex))
        let handoff = source[start.lowerBound..<end.lowerBound]
        let receiver = try #require(source.range(of: ".publisher(for: .immersiveControlExpandPlayer)"))
        #expect(source[receiver.upperBound...].prefix(260).contains("expandFromImmersiveControls(request)"))
        #expect(handoff.contains("immersiveExpansionControl?.request == request"))
        #expect(handoff.contains("if case .cancel(let id) = request.action"))
        #expect(handoff.contains("cancelViewingExpansion(id)"))
        #expect(handoff.contains("trackSourceRevision == sourceRevision"))
        #expect(handoff.contains("appState.selectedEnvironmentAsset?.id == assetID"))
        #expect(handoff.contains("appState.immersiveTransitionRevision == request.context.roomRevision"))
        #expect(handoff.contains("await openCinemaEnvironment(recovery: recovery, roomContext: request.context,"))
        #expect(handoff.contains("await openAppleEnvironmentFromSystemPicker(bitmapApproval: recovery.flatMap"))
        #expect(handoff.contains("ownsAppRoomBeforeLeaving: ownsRoom)"))
        #expect(handoff.contains("ownsRequest() && isCurrentAVPlayer(player)"))
        let reveal = try #require(handoff.range(of: "case .revealExpandedPlayer:"))
        let roomExit = handoff[reveal.upperBound...]
        #expect(roomExit.contains("await dismissImmersiveIfNeeded(reason: .switchingEnvironment)"))
        #expect(roomExit.contains("nativeApplePlayer.expandedCaptionPresentationID == presentationID"))
        #expect(roomExit.contains("departure.acceptedDeparture(current: current,"))
        #expect(!roomExit.contains("nativeApplePlayer.present(") && !roomExit.contains("openAppleEnvironmentFromSystemPicker("))
        #expect(!roomExit.contains("startPlaybackPreparation(") && !roomExit.contains("clearEnvironmentSelection("))
    }

    @MainActor
    @Test func anUnavailableNativeExpansionDoesNotLeaveTheCurrentRoom() async {
        var available = false
        var departures = 0
        func attempt() async -> Bool {
            #if VPSTUDIO_PREEXIT_AVAILABILITY_BASELINE
            await PlayerAppleTheaterPreflight.admitExpandedTransition(isCurrent: { true }, leaveAppSpace: {
                departures += 1
                return true
            })
            #else
            await PlayerAppleTheaterPreflight.admitExpandedTransition(isCurrent: { true },
                canLeaveForExpansion: { available }, leaveAppSpace: {
                    departures += 1
                    return true
                })
            #endif
        }
        let openedWhileUnavailable = await attempt()
        let attemptedDepartures = departures
        #expect(!openedWhileUnavailable && attemptedDepartures == 0)
        available = true
        #expect(await attempt())
        #expect(departures == attemptedDepartures + 1)
    }

    #if !VPSTUDIO_PREEXIT_AVAILABILITY_BASELINE
    @MainActor
    @Test func anAvailabilityReadCannotAuthorizeDepartingARetiredRoom() async {
        let captured = UUID()
        var room = captured
        var snapshots = 0
        var departures = 0
        let admitted = await PlayerAppleTheaterPreflight.admitExpandedTransition(isCurrent: { room == captured },
            canLeaveForExpansion: {
                snapshots += 1
                room = UUID()
                return true
            }, leaveAppSpace: { departures += 1; return true })
        #expect(!admitted && snapshots == 1 && departures == 0)
        let retired = await PlayerAppleTheaterPreflight.admitExpandedTransition(isCurrent: { room == captured },
            canLeaveForExpansion: { snapshots += 1; return true }, leaveAppSpace: { departures += 1; return true })
        #expect(!retired && snapshots == 1 && departures == 0)
    }

    @Test func stagedAvailabilityUsesTheConfiguredFallbackBeforeRoomExitAndRetainsFinalDispatchGuard() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let folder = root.appendingPathComponent("VPStudio/Views/Windows/Player")
        let presenter = try String(contentsOf: folder.appendingPathComponent("NativeApplePlayerPresentation.swift"), encoding: .utf8)
        let staged = try #require(presenter.range(of: "let transitionTransport = TransportSnapshot("))
        let placement = try #require(presenter.range(of: "configurePlacement(experience)", range: staged.upperBound..<presenter.endIndex))
        let permitted = try #require(presenter.range(of: "guard !needsAppRoomExit || expandedIsAvailable(experience) else {",
            range: placement.upperBound..<presenter.endIndex))
        let exit = try #require(presenter.range(of: "}, leaveAppSpace: leaveAppSpaceAtCommit)", range: permitted.upperBound..<presenter.endIndex))
        let dispatch = try #require(presenter.range(of: "let result = await requestExpandedExperience(", range: exit.upperBound..<presenter.endIndex))
        #expect(presenter[exit.upperBound..<dispatch.lowerBound].contains("await recoverCancelledExpansion("))
        #expect(presenter[exit.upperBound..<dispatch.lowerBound].contains("reportUnavailable(remember: !expandedIsAvailable(experience))"))
        #expect(presenter.contains("guard isAvailable(experience) else {"))
        let view = try String(contentsOf: folder.appendingPathComponent("PlayerView.swift"), encoding: .utf8)
        #expect(view.contains("needsAppRoomExit: departure.isOpen"))
        #expect(view.contains("else if systemExpansionUnavailable, appState.isImmersiveSpaceOpen"))
    }

    #if os(visionOS)
    @MainActor
    @Test(arguments: [false, true])
    func roomAvailabilityRefusalRendersWithoutDispatchingAnAction(largest: Bool) throws {
        let context = ImmersiveExpansionControl.Context(sourceRevision: UUID(), room: .cinemaEnvironment, assetID: nil, roomRevision: 7)
        var actions = 0
        let control = ImmersiveExpansionControl(context: context, action: .expand,
            feedback: PlayerAppleTheaterPolicy.systemExpansionUnavailableInRoom)
        let width: CGFloat = largest ? 360 : 520
        let view = ImmersiveExpansionStatus(control: control) { _ in actions += 1 }
            .frame(width: width, alignment: .leading)
            .background(VPColor.abyss)
            .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
            .environment(\.colorScheme, .dark)
        let picture = try #require(ImageRenderer(content: view).uiImage)
        #expect(picture.size.width == width && picture.size.height > 65 && actions == 0)
        if let path = ProcessInfo.processInfo.environment["VPSTUDIO_ROOM_EXIT_AVAILABILITY_RENDER"] {
            try #require(picture.pngData()).write(to: URL(fileURLWithPath: path)
                .appendingPathComponent(largest ? "room-availability-largest.png" : "room-availability-regular.png"))
        }
    }
    #endif
    #endif

    #if os(visionOS)
    @Test func expansionFeedbackKeepsItsTextAndCannotFollowAReplacedRoomOrSource() throws {
        typealias Control = ImmersiveExpansionControl
        let source = UUID()
        let room = Control.Context(sourceRevision: source, room: .customEnvironment, assetID: "cinema-a", roomRevision: 7)
        let unrelatedSources = Control.Context(sourceRevision: UUID(), room: room.room, assetID: room.assetID, roomRevision: 7)
        let reopened = Control.Context(sourceRevision: source, room: room.room, assetID: room.assetID, roomRevision: 9)
        let otherRoom = Control.Context(sourceRevision: source, room: room.room, assetID: "cinema-b", roomRevision: 7)
        let text = PlayerAppleTheaterPolicy.systemExpansionUnavailableInRoom
        let delivery = try #require(Control.FeedbackDelivery(text: text, requestedRoom: room, currentRoom: room))
        guard case .room(let feedback) = delivery else { Issue.record("Expected feedback in the room, not in the movie window"); return }
        #expect(feedback.message(in: room) == text)
        for obsoleteRoom in [unrelatedSources, reopened, otherRoom] {
            #expect(feedback.message(in: obsoleteRoom) == nil)
            #expect(Control.FeedbackDelivery(text: text, requestedRoom: room, currentRoom: obsoleteRoom) == nil)
        }
        #expect(Control.FeedbackDelivery(text: text, requestedRoom: room, currentRoom: nil) == nil)
        #expect(Control.FeedbackDelivery(text: text, requestedRoom: nil, currentRoom: room) == nil)
        #expect(Control.FeedbackDelivery(text: text, requestedRoom: nil, currentRoom: nil) == .window)
    }

    @Test func productionRoutesReadinessAndRefusalToOwnedFeedbackWithoutSharingTheWindowToast() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let player = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"),
            encoding: .utf8)
        let control = try #require(player.range(of: "private var immersiveExpansionControl:"))
        let roomAction = try #require(player.range(of: "private func expandFromImmersiveControls(", range: control.upperBound..<player.endIndex))
        let routing = player[control.lowerBound..<roomAction.lowerBound]
        #expect(routing.contains("feedback: roomExpansionFeedback?.message(in: context)"))
        #expect(!routing.contains("? transientPlayerMessage"))
        #expect(routing.contains("requestedRoom: room, currentRoom: immersiveExpansionContext"))
        #expect(routing.contains("case .room(let feedback):"))
        #expect(routing.contains("roomExpansionFeedback == feedback"))
        #expect(routing.contains("case .window:\n            showTransientPlayerMessage"))

        let open = try #require(player.range(of: "private func openAppleEnvironmentFromSystemPicker("))
        let end = try #require(player.range(of: "private var currentSubtitleExpansionRecovery:", range: open.upperBound..<player.endIndex))
        let attempt = player[open.lowerBound..<end.lowerBound]
        #expect(attempt.contains("let feedbackRoom = roomContext ?? immersiveExpansionContext"))
        #expect(attempt.contains("guard feedbackRoom == immersiveExpansionContext else { return }"))
        #expect(attempt.contains("room: roomHandoff.hasLeftRoom ? nil : feedbackRoom"))
        #expect(attempt.contains("if !opened, isCurrent(), ownsRoom(), !nativeApplePlayer.isPresented"))
        #expect(attempt.contains("reportFeedback(message, windowDuration: systemExpansionUnavailable"))
        #expect(!attempt.contains("showTransientPlayerMessage("))
    }

    @Test func roomSubtitleRecoveryCannotApproveAnotherTrackItemOrRoom() {
        typealias Control = ImmersiveExpansionControl
        let item = NSObject(), alternateItem = NSObject()
        let itemID = ObjectIdentifier(item)
        let context = Control.Context(sourceRevision: UUID(), room: .cinemaEnvironment, assetID: nil, roomRevision: 4)
        let requirement = PlayerSubtitleExpansionRecovery(reason: .bitmapRenditionAvailable,
            sourceRevision: context.sourceRevision, itemID: itemID, subtitleRevision: 11, bitmapTrackIndex: 7)
        let offered = Control.SubtitleRecovery(context: context, id: UUID(), requirement: requirement)
        let ready = offered.request(.primary)
        #expect(offered.accepts(ready))
        #expect(offered.accepts(offered.request(.subtitles)))
        #expect(offered.accepts(offered.request(.dismiss)))
        #expect(!Control.SubtitleRecovery(context: context, id: UUID(), requirement: requirement).accepts(ready))
        #expect(offered.stillApplies(context: context, itemID: itemID, subtitleRevision: 11, selectedTrackIndex: 7))
        #expect(!offered.stillApplies(context: context, itemID: itemID, subtitleRevision: 11, selectedTrackIndex: 8))
        #expect(!offered.stillApplies(context: context, itemID: itemID, subtitleRevision: 11, selectedTrackIndex: nil))
        #expect(!offered.stillApplies(context: context, itemID: itemID, subtitleRevision: 12, selectedTrackIndex: 7))
        #expect(!offered.stillApplies(context: context, itemID: ObjectIdentifier(alternateItem),
                                      subtitleRevision: 11, selectedTrackIndex: 7))
        let differentRoom = Control.Context(sourceRevision: context.sourceRevision, room: .customEnvironment, assetID: "room-b", roomRevision: 4)
        #expect(!offered.stillApplies(context: differentRoom, itemID: itemID, subtitleRevision: 11, selectedTrackIndex: 7))
        let reopened = Control.Context(sourceRevision: context.sourceRevision, room: context.room, assetID: context.assetID,
                                       roomRevision: context.roomRevision + 2)
        #expect(!offered.stillApplies(context: reopened, itemID: itemID, subtitleRevision: 11, selectedTrackIndex: 7))
        #expect(Control.Request(context: context, action: .expand) != Control.Request(context: reopened, action: .expand))
        #expect(Control.Request(context: context, action: .revealExpanded)
             != Control.Request(context: reopened, action: .revealExpanded))
        let differentSource = Control.Context(sourceRevision: UUID(), room: context.room, assetID: context.assetID, roomRevision: context.roomRevision)
        #expect(!offered.stillApplies(context: differentSource, itemID: itemID, subtitleRevision: 11, selectedTrackIndex: 7))
        for reason: PlayerSubtitleExpansionRecovery.Reason in [.bitmapRenditionFailed, .timedOut, .unavailable] {
            let other = PlayerSubtitleExpansionRecovery(reason: reason, sourceRevision: context.sourceRevision,
                itemID: itemID, subtitleRevision: 11, bitmapTrackIndex: 7)
            let choice = Control.SubtitleRecovery(context: context, id: UUID(), requirement: other)
            #expect(!choice.accepts(choice.request(.subtitles)))
            #expect(!other.approvesBitmap(for: .expanded, sourceRevision: context.sourceRevision, itemID: itemID,
                                          subtitleRevision: 11, selectedTrackIndex: 7))
        }
    }

    @Test func roomSubtitleApprovalRechecksTheOriginalItemAfterTheMenuAndReadinessWait() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let player = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"),
                                encoding: .utf8)
        let receiver = try #require(player.range(of: "private func performImmersiveSubtitleExpansionRecovery("))
        let roomHandoff = try #require(player.range(of: "private func expandFromImmersiveControls(", range: receiver.upperBound..<player.endIndex))
        let handling = player[receiver.lowerBound..<roomHandoff.lowerBound]
        #expect(handling.contains("recovery.accepts(request)"))
        #expect(handling.contains("presentImmersiveTrackPicker(.subtitles)"))
        #expect(handling.contains("expandFromImmersiveControls(expansion, recovery: recovery.requirement)"))
        let open = try #require(player.range(of: "private func openAppleEnvironmentFromSystemPicker("))
        let wait = try #require(player.range(of: "await waitForNativeExpansionIfNeeded(", range: open.upperBound..<player.endIndex))
        let check = try #require(player.range(of: "bitmapApproval.approvesBitmap(", range: wait.upperBound..<player.endIndex))
        let prepare = try #require(player.range(of: "await prepareBitmapForExpanded(", range: check.upperBound..<player.endIndex))
        #expect(player[check.upperBound..<prepare.lowerBound].contains("selectedTrackIndex: bitmap?.index"))
        #expect(player[check.upperBound..<prepare.lowerBound].contains("return"))
    }

    @Test func cinemaSubtitleApprovalIsNotAPlainExpandAndOnlyAnExplicitApprovalSurvivesTimeout() {
        let item = NSObject(), source = UUID()
        let itemID = ObjectIdentifier(item)
        typealias Recovery = PlayerSubtitleExpansionRecovery
        let consent = Recovery(reason: .bitmapRenditionAvailable, sourceRevision: source, itemID: itemID,
            subtitleRevision: 3, bitmapTrackIndex: 7, destination: .cinema)
        let retry = Recovery(reason: .timedOut, sourceRevision: source, itemID: itemID,
            subtitleRevision: 3, bitmapTrackIndex: 7, destination: .cinema, retainsBitmapApprovalAfterTimeout: true)
        let beforeConsent = Recovery(reason: .timedOut, sourceRevision: source, itemID: itemID,
            subtitleRevision: 3, bitmapTrackIndex: 7, destination: .cinema)
        #expect(consent.destination.actionTitle(for: consent.reason) == "Open Cinema with Subtitle")
        #expect(consent.destination.pendingMessage(isOpening: false) == "Preparing Cinema…")
        #expect(consent.destination.pendingMessage(isOpening: true) == "Opening Cinema…")
        #expect(retry.destination.actionTitle(for: retry.reason) == "Try Cinema Again")
        #expect(!beforeConsent.carriesBitmapApproval)
        for choice in [consent, retry] {
            #expect(choice.approvesBitmap(for: .cinema, sourceRevision: source, itemID: itemID, subtitleRevision: 3, selectedTrackIndex: 7))
            #expect(!choice.approvesBitmap(for: .expanded, sourceRevision: source, itemID: itemID, subtitleRevision: 3, selectedTrackIndex: 7))
            #expect(!choice.approvesBitmap(for: .cinema, sourceRevision: source, itemID: itemID, subtitleRevision: 3, selectedTrackIndex: 8))
            #expect(!choice.approvesBitmap(for: .cinema, sourceRevision: source, itemID: itemID, subtitleRevision: 4, selectedTrackIndex: 7))
        }
    }

    @MainActor
    @Test func cinemaWaitsForNativeOnlyWhenItNeedsItAndDoesNotLeaveForSubtitleRefusal() async {
        let expanded = UUID()
        var presentation: UUID?, expansions = 0, departures = 0
        func prepare(requiresNative: Bool, allowsExpansion: Bool, letsDismiss: Bool) async -> PlayerCinemaEnvironmentPolicy.Opening {
            await PlayerCinemaEnvironmentPolicy.prepareOpening(requiresNative: requiresNative, ownsPlayer: { true },
                nativePresentation: { presentation }, expand: {
                    expansions += 1
                    if allowsExpansion { presentation = expanded }
                }, leaveRoom: { departures += 1; return letsDismiss })
        }
        #expect(await prepare(requiresNative: true, allowsExpansion: false, letsDismiss: true) == .abandoned)
        #expect(expansions == 1 && departures == 0)
        #expect(await prepare(requiresNative: true, allowsExpansion: true, letsDismiss: true) == .ready(nativePresentation: expanded))
        #expect(expansions == 2 && departures == 1)
        #expect(await prepare(requiresNative: true, allowsExpansion: false, letsDismiss: false) == .busy)
        #expect(expansions == 2 && departures == 2)
        presentation = nil
        #expect(await prepare(requiresNative: false, allowsExpansion: false, letsDismiss: true) == .ready(nativePresentation: nil))
        #expect(expansions == 2 && departures == 3)
    }

    enum CinemaOpeningChange: Sendable { case source, collapsed, replacedPresentation, cancelled, unchanged }

    @MainActor
    @Test(arguments: [CinemaOpeningChange.source, .collapsed, .replacedPresentation, .cancelled, .unchanged])
    func cinemaRechecksOwnershipThroughThePreviousRoomDismissal(change: CinemaOpeningChange) async {
        let original = UUID()
        var sourceIsCurrent = true, presentation: UUID? = original
        let (entered, started) = AsyncStream<Void>.makeStream()
        let (released, release) = AsyncStream<Void>.makeStream()
        let opening = Task {
            await PlayerCinemaEnvironmentPolicy.prepareOpening(requiresNative: true, ownsPlayer: { sourceIsCurrent },
                nativePresentation: { presentation }, expand: { Issue.record("Started a second native player") }, leaveRoom: {
                    started.finish()
                    for await _ in released {}
                    return true
                })
        }
        for await _ in entered {}
        switch change {
        case .source: sourceIsCurrent = false
        case .collapsed: presentation = nil
        case .replacedPresentation: presentation = UUID()
        case .cancelled: opening.cancel()
        case .unchanged: break
        }
        release.finish()
        #expect(await opening.value == (change == .unchanged ? .ready(nativePresentation: original) : .abandoned))
    }

    @MainActor
    @Test(arguments: [false, true])
    func cinemaSubtitleActionsRenderWithoutCallingTheGenericExpandAction(largest: Bool) throws {
        var posts = 0
        let width: CGFloat = largest ? 390 : 520
        let panel = VStack(alignment: .leading, spacing: 20) {
            ForEach(Array([PlayerSubtitleExpansionRecovery.Reason.bitmapRenditionAvailable,
                           .timedOut, .bitmapRenditionFailed].enumerated()), id: \.offset) { _, reason in
                PlayerSubtitleExpansionRecoveryBanner(reason: reason, onAction: { posts += 1 },
                    onDismiss: { posts += 1 }, onSubtitles: reason == .bitmapRenditionAvailable ? { posts += 1 } : nil,
                    destination: .cinema)
            }
        }
        .frame(width: width)
        .background(.black)
        .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
        .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: panel)
        renderer.scale = 2
        let image = try #require(renderer.uiImage)
        #expect(image.size.width == width && image.size.height > 250 && posts == 0)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_PROGRESSIVE_OUTPUT"] {
            try #require(image.pngData()).write(to: URL(fileURLWithPath: output)
                .appendingPathComponent(largest ? "cinema-subtitle-largest.png" : "cinema-subtitle-standard.png"))
        }
    }

    @Test func resumedCinemaPreflightKeepsTheDestinationThroughTheAVKitTransition() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let player = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"),
                                encoding: .utf8)
        let recovery = try #require(player.range(of: "private func performSubtitleExpansionRecovery("))
        let bitmap = try #require(player.range(of: "private func prepareBitmapForExpanded(", range: recovery.upperBound..<player.endIndex))
        let windowAction = player[recovery.upperBound..<bitmap.lowerBound]
        #expect(windowAction.contains("if recovery.destination == .cinema"))
        #expect(windowAction.contains("await openCinemaEnvironment(recovery: recovery)"))
        let cinema = try #require(player.range(of: "private func openCinemaEnvironment("))
        let mount = try #require(player.range(of: "await appState.performImmersiveOpen", range: cinema.upperBound..<player.endIndex))
        let preflight = player[cinema.upperBound..<mount.lowerBound]
        #expect(preflight.contains("recovery.destination == .cinema, recovery.matches("))
        #expect(preflight.contains("nativeApplePlayer.expandedCaptionPresentationID"))
        #expect(preflight.contains("PlayerCinemaEnvironmentPolicy.prepareOpening"))
        #expect(preflight.contains("destination: .cinema, roomContext: departureRoom"))
        #expect(preflight.contains("guard ownsPlayer(), expectedPresentation.map({ nativePresentation() == $0 }) != false"))
    }

    @MainActor
    @Test(arguments: [false, true])
    func roomSubtitleRecoveryRendersOnlyActionsAvailableForTheActualReason(largest: Bool) throws {
        let engine = VPPlayerEngine()
        let item = NSObject()
        let context = ImmersiveExpansionControl.Context(sourceRevision: UUID(), room: .cinemaEnvironment, assetID: nil, roomRevision: 4)
        var posted = 0
        let width: CGFloat = largest ? 390 : 520
        let panel = VStack(alignment: .leading, spacing: 20) {
            ForEach(Array([PlayerSubtitleExpansionRecovery.Reason.bitmapRenditionAvailable,
                           .timedOut, .bitmapRenditionFailed].enumerated()), id: \.offset) { _, reason in
                let requirement = PlayerSubtitleExpansionRecovery(reason: reason, sourceRevision: context.sourceRevision,
                    itemID: ObjectIdentifier(item), subtitleRevision: 3, bitmapTrackIndex: 7)
                ImmersiveSubtitleExpansionRecovery(recovery: .init(context: context, id: UUID(), requirement: requirement)) { _ in
                    posted += 1
                }
            }
        }
        .frame(width: width)
        .background(.black)
        .environment(engine)
        .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
        .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: panel)
        renderer.scale = 2
        let image = try #require(renderer.uiImage)
        #expect(image.size.width == width && image.size.height > 250 && posted == 0)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_PROGRESSIVE_OUTPUT"] {
            try #require(image.pngData()).write(to: URL(fileURLWithPath: output)
                .appendingPathComponent(largest ? "room-subtitle-recovery-largest.png" : "room-subtitle-recovery-standard.png"))
        }
    }

    @Test func roomExpansionOnlyOffersRealActionsAndStopsAdvertisingCancelAtCommit() {
        typealias Control = ImmersiveExpansionControl
        let first = UUID()
        let context = Control.Context(sourceRevision: UUID(), room: .cinemaEnvironment, assetID: nil, roomRevision: 4)
        func offer(_ readiness: PlayerAppleTheaterPolicy.ExpansionReadiness, native: Bool = false,
                   pendingID: UUID? = nil, opening: Bool = false, expanded: Bool = false,
                   mounted: Bool = false) -> Control {
            Control(context: context, action: Control.action(readiness: readiness, canQueueNative: native,
                pendingID: pendingID, isTransitioning: opening, isExpanded: expanded, hasNativeSurface: mounted,
                pendingIsOpening: opening),
                feedback: nil)
        }
        #expect(offer(.compatibility).action == .windowOnly)
        #expect(offer(.customStereo).request == nil)
        #expect(offer(.waitingForPlayer).action == .waiting)
        #expect(offer(.waitingForPlayer, native: true).request?.action == .expand)
        #expect(offer(.waitingForWindow).request?.action == .expand)
        #expect(offer(.ready).request?.action == .expand)
        #expect(offer(.ready, expanded: true, mounted: true).request?.action == .revealExpanded)
        #expect(offer(.ready, expanded: true).request == nil)
        let cancel = offer(.waitingForPlayer, pendingID: first)
        #expect(cancel.request?.action == .cancel(first))
        #expect(cancel.status == PlayerAppleTheaterPolicy.pendingExpansionMessage)
        #expect(cancel.request != offer(.ready, pendingID: UUID()).request)
        let otherRoom = Control.Context(sourceRevision: context.sourceRevision, room: .hdriSkybox, assetID: "lake", roomRevision: 4)
        #expect(cancel.request != Control(context: otherRoom, action: .cancel(first), feedback: nil).request)
        #expect(offer(.ready, pendingID: first, opening: true).action == .opening)
        #expect(offer(.ready, pendingID: first, opening: true).request == nil)
        #expect(offer(.ready, pendingID: first, opening: true).status == "Opening expanded view…")
        #expect(offer(.ready, opening: true).status == nil)
    }

    @MainActor
    @Test func roomExpansionCancelRemainsMountedWithItsTransportHidden() throws {
        let engine = VPPlayerEngine()
        let context = ImmersiveExpansionControl.Context(sourceRevision: UUID(), room: .cinemaEnvironment, assetID: nil, roomRevision: 4)
        engine.immersiveExpansionControl = .init(context: context, action: .cancel(UUID()), feedback: nil)
        let attachment = ImmersiveControlsAttachmentContent(isVisible: false)
            .environment(engine)
            .environment(\.dynamicTypeSize, .accessibility5)
            .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: attachment)
        renderer.scale = 2
        let pending = try #require(renderer.uiImage)
        #expect(pending.size.height > 50)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_PROGRESSIVE_OUTPUT"] {
            try #require(pending.pngData()).write(to: URL(fileURLWithPath: output)
                .appendingPathComponent("in-room-expansion-hidden-transport.png"))
        }

        engine.invalidateImmersiveTimeline()
        #expect(engine.immersiveExpansionControl == nil)
        let reset = try #require(ImageRenderer(content: attachment).uiImage)
        #expect(reset.size.height < pending.size.height)
    }

    @MainActor
    @Test(arguments: [false, true])
    func roomExpansionStatusRendersProgressCancelAndFailureWithoutStartingPlayback(largest: Bool) throws {
        let context = ImmersiveExpansionControl.Context(sourceRevision: UUID(), room: .cinemaEnvironment, assetID: nil, roomRevision: 4)
        var cancelCount = 0
        func status(_ action: ImmersiveExpansionControl.Action, _ feedback: String? = nil) -> some View {
            ImmersiveExpansionStatus(control: .init(context: context, action: action, feedback: feedback)) { _ in
                cancelCount += 1
            }
        }
        let width: CGFloat = largest ? 360 : 520
        let panel = VStack(alignment: .leading, spacing: 16) {
            status(.cancel(UUID()))
            status(.opening)
            status(.expand, PlayerAppleTheaterPolicy.requiredCaptionUnavailableMessage)
        }
        .padding(16)
        .frame(width: width, alignment: .leading)
        .background(.black)
        .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
        .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: panel)
        renderer.scale = 2
        let image = try #require(renderer.uiImage)
        #expect(image.size.width == width && image.size.height > 150 && cancelCount == 0)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_PROGRESSIVE_OUTPUT"] {
            try #require(image.pngData()).write(to: URL(fileURLWithPath: output)
                .appendingPathComponent(largest ? "in-room-expansion-largest.png" : "in-room-expansion-standard.png"))
        }
    }
    #endif

    @MainActor
    @Test func inRoomExpandSkipsAStaleRoomAndAllowsAnExplicitRetryAfterBusy() async {
        var leaves = 0
        func reveal(isCurrent: Bool = true, isRoomOpen: Bool = true, letsDismiss: Bool) async -> PlayerAppleTheaterPreflight.AppRoomExit {
            await PlayerAppleTheaterPreflight.leaveRoomAboveExpandedPlayer(isCurrent: { isCurrent },
                isExpectedRoomOpen: { isRoomOpen }, leaveRoom: { leaves += 1; return letsDismiss })
        }
        #expect(await reveal(isCurrent: false, letsDismiss: true) == .abandoned)
        #expect(await reveal(isRoomOpen: false, letsDismiss: true) == .abandoned)
        #expect(leaves == 0)
        #expect(await reveal(letsDismiss: false) == .busy)
        #expect(await reveal(letsDismiss: true) == .dismissed)
        #expect(leaves == 2)
    }

    @MainActor
    @Test(arguments: [false, true])
    func inRoomExitCompletionCannotAffectAClosedOrReplacedPlayer(cancel: Bool) async {
        let original = UUID()
        var owner = original
        let (started, start) = AsyncStream<Void>.makeStream()
        let (released, release) = AsyncStream<Void>.makeStream()
        let task = Task {
            await PlayerAppleTheaterPreflight.leaveRoomAboveExpandedPlayer(isCurrent: { owner == original },
                isExpectedRoomOpen: { true }, leaveRoom: {
                    start.finish()
                    for await _ in released {}
                    return true
                })
        }
        for await _ in started {}
        if cancel { task.cancel() } else { owner = UUID() }
        release.finish()
        #expect(await task.value == .abandoned)
    }

    @Test func expandKeepsOneCancelableRequestThroughCaptionPreparation() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let player = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let start = try #require(player.range(of: "private func openAppleEnvironmentFromSystemPicker("))
        let end = try #require(player.range(of: "private func prepareLoadedTextForExpanded(", range: start.upperBound..<player.endIndex))
        let transaction = player[start.lowerBound..<end.lowerBound]
        let claim = try #require(transaction.range(of: "nativeExpansionRequest = .init(id: requestID"))
        let captions = try #require(transaction.range(of: "await prepareLoadedTextForExpanded"))
        let commit = try #require(transaction.range(of: "nativeApplePlayer.present("))
        #expect(claim.lowerBound < captions.lowerBound && captions.lowerBound < commit.lowerBound)
        #expect(!transaction[captions.upperBound..<commit.lowerBound].contains("nativeExpansionRequest = nil"))
        #expect(transaction.contains("if pendingNativeExpansionRequestID == requestID { nativeExpansionRequest = nil }"))
        let canContinue = try #require(transaction.range(of: "canContinue: {", range: commit.upperBound..<transaction.endIndex))
        let remainsCurrent = transaction[canContinue.upperBound...].prefix(405)
        #expect(remainsCurrent.contains("isCurrent() && ownsRoom() && isCurrentAVPlayer(avPlayer) && ownsBitmapSelection()"))
        #expect(remainsCurrent.contains("&& ownsLoadedSubtitleSelection()"))
        let leave = try #require(transaction.range(of: "leaveAppSpaceAtCommit: {", range: canContinue.upperBound..<transaction.endIndex))
        #expect(!transaction[captions.upperBound..<commit.lowerBound].contains("dismissImmersiveIfNeeded"))
        let actualCommit = try #require(transaction.range(of: "nativeExpansionRequest?.beginCommit(for: requestID) == true",
                                                          range: leave.upperBound..<transaction.endIndex))
        let leavesRoom = try #require(transaction.range(of: "await dismissImmersiveIfNeeded",
                                                        range: leave.upperBound..<transaction.endIndex))
        #expect(actualCommit.lowerBound < leavesRoom.lowerBound)
        #expect(transaction[leave.upperBound..<actualCommit.lowerBound].contains("guard ownsRoom(),"))
        #expect(transaction[leave.upperBound...].contains("roomHandoff.acceptDeparture(current: appleTheaterAppRoom,"))
        #expect(transaction.contains("playerWindowScene === scene"))
        #expect(transaction.contains("trackSourceRevision == sourceRevision"))
        #expect(transaction.contains("isCurrent: { isCurrent() && ownsRoom() }"))
        #expect(transaction.contains("isCurrent() && ownsRoom() && ownsPosition() && isCurrentAVPlayer(avPlayer) && playerWindowScene === scene"))
        #expect(transaction.contains("if !opened, isCurrent(), ownsRoom(), !nativeApplePlayer.isPresented"))
        #expect(transaction[captions.upperBound..<commit.lowerBound].contains("ownsTarget()"))
        #expect(!transaction.contains("startPlaybackPreparation("))
        let deferred = try #require(player.range(of: "private func openAppleEnvironmentAfterMenuDismissal("))
        let call = try #require(player.range(of: "await openAppleEnvironmentFromSystemPicker()", range: deferred.upperBound..<start.lowerBound))
        #expect(player[deferred.lowerBound..<call.lowerBound].contains("currentStream.id == streamID, trackSourceRevision == sourceRevision"))

        let native = try String(contentsOf: root.appendingPathComponent(
            "VPStudio/Views/Windows/Player/NativeApplePlayerPresentation.swift"), encoding: .utf8)
        let placement = try #require(native.range(of: "let positioned = await positionLoadedTextItem(item, player: player, controller: controller,"))
        let stage = try #require(native.range(of: "let transitionTransport = TransportSnapshot", range: placement.upperBound..<native.endIndex))
        let guardStage = try #require(native.range(of: "PlayerAppleTheaterPreflight.admitExpandedTransition(",
                                                  range: stage.upperBound..<native.endIndex))
        let transition = try #require(native.range(of: "await requestExpandedExperience(controller, canStart: canContinue)",
                                                   range: guardStage.upperBound..<native.endIndex))
        let fence = native[guardStage.lowerBound..<transition.lowerBound]
        #expect(fence.contains("player.currentItem === transitionTransport.item && canContinue()"))
        #expect(fence.contains("experience.experience == .embedded"))
        #expect(fence.contains("if !admitted {") && fence.contains("await recoverCancelledExpansion("))
        let dismiss = try #require(player.range(of: "private func dismissImmersiveIfNeeded("))
        let effect = try #require(player.range(of: "await dismissImmersiveSpace()", range: dismiss.upperBound..<player.endIndex))
        let completion = try #require(player.range(of: "appState.completeImmersiveDismissIfStillPending()",
                                                    range: effect.upperBound..<player.endIndex))
        #expect(player[effect.upperBound..<completion.lowerBound].contains("guard appState.immersiveTransitionRevision == departureRevision"))
    }

    @Test func nativeCommitOnlyLeavesTheCapturedAppRoom() {
        typealias Snapshot = PlayerAppleTheaterPreflight.AppRoomSnapshot
        let room = Snapshot(isOpen: true, room: .hdriSkybox, assetID: "glacier", revision: 4)
        let sameAfterReopen = Snapshot(isOpen: true, room: .hdriSkybox, assetID: "glacier", revision: 6)
        let replaced = Snapshot(isOpen: true, room: .hdriSkybox, assetID: "forest", revision: 4)
        let left = Snapshot(isOpen: false, room: nil, assetID: "glacier", revision: 5)
        let later = Snapshot(isOpen: false, room: nil, assetID: "glacier", revision: 7)
        #expect(room.canLeave(current: room, isTransitioning: false))
        #expect(!room.canLeave(current: room, isTransitioning: true))
        #expect(!room.canLeave(current: sameAfterReopen, isTransitioning: false))
        #expect(!room.canLeave(current: replaced, isTransitioning: false))
        #expect(!room.canLeave(current: left, isTransitioning: false))
        #expect(room.acceptedDeparture(current: left, isTransitioning: false))
        #expect(!room.acceptedDeparture(current: left, isTransitioning: true))
        #expect(!room.acceptedDeparture(current: later, isTransitioning: false))
        #expect(!room.acceptedDeparture(current: sameAfterReopen, isTransitioning: false))
        #expect(left.canLeave(current: left, isTransitioning: false))
        #expect(!PlayerAppleTheaterPolicy.leavesAppSpaceBeforeSystemTheater(isAppSpaceOpen: left.isOpen))
        #expect(!left.canLeave(current: sameAfterReopen, isTransitioning: false))
    }

    @Test func handoffAcceptsOnlyItsOwnDepartureAndRejectsANewRoomDuringAVKitMove() {
        typealias Snapshot = PlayerAppleTheaterPreflight.AppRoomSnapshot
        let original = Snapshot(isOpen: true, room: .hdriSkybox, assetID: "glacier", revision: 4)
        let departing = Snapshot(isOpen: true, room: .hdriSkybox, assetID: "glacier", revision: 5)
        let left = Snapshot(isOpen: false, room: nil, assetID: "glacier", revision: 5)
        let replacedSelection = Snapshot(isOpen: false, room: nil, assetID: "forest", revision: 5)
        let sameNameReopened = Snapshot(isOpen: true, room: .hdriSkybox, assetID: "glacier", revision: 6)
        let failedReopen = Snapshot(isOpen: false, room: nil, assetID: "glacier", revision: 6)
        var handoff = PlayerAppleTheaterPreflight.AppRoomHandoff(departure: original)
        func accept(_ room: Snapshot, isTransitioning: Bool = false) -> Bool {
            handoff.acceptDeparture(current: room, isTransitioning: isTransitioning)
        }
        #expect(handoff.ownsRoom(current: original, isTransitioning: false))
        #expect(!handoff.ownsRoom(current: departing, isTransitioning: true))
        #expect(!handoff.ownsRoom(current: left, isTransitioning: false))
        #expect(!accept(left, isTransitioning: true))
        #expect(!accept(replacedSelection))
        #expect(!accept(sameNameReopened))
        #expect(accept(left))
        #expect(handoff.ownsRoom(current: left, isTransitioning: false))
        #expect(!accept(left))
        #expect(!handoff.ownsRoom(current: sameNameReopened, isTransitioning: false))
        #expect(!handoff.ownsRoom(current: failedReopen, isTransitioning: false))
        #expect(!handoff.ownsRoom(current: replacedSelection, isTransitioning: false))

        var windowHandoff = PlayerAppleTheaterPreflight.AppRoomHandoff(departure: left)
        #expect(windowHandoff.ownsRoom(current: left, isTransitioning: false))
        let acceptedFromWindow = windowHandoff.acceptDeparture(current: left, isTransitioning: false)
        #expect(!acceptedFromWindow)
        #expect(!windowHandoff.ownsRoom(current: sameNameReopened, isTransitioning: false))
    }

    @MainActor
    @Test func reopeningTheSameRoomRetiresPendingCaptionPreparationWithoutLeavingIt() async {
        typealias Snapshot = PlayerAppleTheaterPreflight.AppRoomSnapshot
        let original = Snapshot(isOpen: true, room: .cinemaEnvironment, assetID: nil, revision: 4)
        let reopened = Snapshot(isOpen: true, room: .cinemaEnvironment, assetID: nil, revision: 6)
        let handoff = PlayerAppleTheaterPreflight.AppRoomHandoff(departure: original)
        var room = original
        var completions = 0
        let (started, start) = AsyncStream<Void>.makeStream()
        let (released, release) = AsyncStream<Void>.makeStream()
        let pending = Task { @MainActor in
            await PlayerAppleTheaterPreflight.prepare(isCurrent: {
                handoff.ownsRoom(current: room, isTransitioning: false)
            }, prepareCaptions: { () async -> String? in
                start.yield(())
                for await _ in released { break }
                // Even a worker that returns a result after cancellation must not reopen or dismiss anything.
                return "old caption"
            }, requiresLoadedCaption: true, onCaptionTimeout: {
                completions += 1
            }, onCaptionUnavailable: {
                completions += 1
            }, leaveAppSpace: {
                completions += 1
                return true
            })
        }
        for await _ in started { break }
        room = reopened
        let abandoned = await pending.value
        release.finish()
        #expect(abandoned == nil)
        #expect(completions == 0)
        #expect(PlayerAppleTheaterPreflight.AppRoomHandoff(departure: reopened).ownsRoom(current: room, isTransitioning: false))
    }

    enum CommitEvent: String, CaseIterable, Sendable { case ready, staleBeforeRoomExit, cancelledDuringRoomExit, changedDuringRoomExit, busy }

    @MainActor
    @Test(arguments: CommitEvent.allCases)
    func nativeCommitRechecksTheStagedItemAcrossRoomExit(_ event: CommitEvent) async throws {
        var events: [String] = []
        var stagedItemIsCurrent = event != .staleBeforeRoomExit
        let prepared = await PlayerAppleTheaterPreflight.prepare(isCurrent: { true },
            prepareCaptions: { events.append("captions"); return "ready" })
        try #require(prepared?.caption == "ready")
        #expect(events == ["captions"])
        let admitted = await Task { @MainActor in
            await PlayerAppleTheaterPreflight.admitExpandedTransition(isCurrent: { stagedItemIsCurrent },
                leaveAppSpace: {
                    events.append("leave")
                    await Task.yield()
                    if event == .cancelledDuringRoomExit { withUnsafeCurrentTask { $0?.cancel() } }
                    if event == .changedDuringRoomExit { stagedItemIsCurrent = false }
                    return event != .busy
                })
        }.value
        #expect(admitted == (event == .ready))
        #expect(events == (event == .staleBeforeRoomExit ? ["captions"] : ["captions", "leave"]))
    }

    enum InvalidatedStage: Sendable { case captions, leavingEnvironment }

    @MainActor
    @Test(arguments: [InvalidatedStage.captions, .leavingEnvironment])
    func staleTargetCannotPassEitherSuspendedStep(_ stage: InvalidatedStage) async {
        let original = UUID()
        var owner = original
        var didTryLeaving = false
        let (entered, announce) = AsyncStream<Void>.makeStream()
        let (released, release) = AsyncStream<Void>.makeStream()
        func hold() async {
            announce.finish()
            for await _ in released {}
        }
        let operation = Task { @MainActor in
            await PlayerAppleTheaterPreflight.prepare(isCurrent: { owner == original },
                prepareCaptions: {
                    if stage == .captions { await hold() }
                    return "prepared cue"
                },
                leaveAppSpace: {
                    didTryLeaving = true
                    if stage == .leavingEnvironment { await hold() }
                    return true
                })
        }
        for await _ in entered {}
        owner = UUID()
        release.finish()
        #expect(await operation.value == nil)
        #expect(didTryLeaving == (stage == .leavingEnvironment))
    }

    @MainActor
    @Test func cancellationBeforePreparationDoesNotTouchCaptionsOrSpace() async {
        var operations = 0
        let prepared = await PlayerAppleTheaterPreflight.prepare(isCurrent: { false },
            prepareCaptions: { operations += 1; return "cue" },
            leaveAppSpace: { operations += 1; return true })
        #expect(prepared == nil && operations == 0)
    }

    @MainActor
    @Test func taskCancellationStopsPreflightEvenIfItsOwnerHasNotChanged() async {
        var touchedSpace = false
        let (entered, announce) = AsyncStream<Void>.makeStream()
        let (released, release) = AsyncStream<Void>.makeStream()
        let task = Task { @MainActor in
            await PlayerAppleTheaterPreflight.prepare(isCurrent: { true }, prepareCaptions: {
                announce.finish()
                for await _ in released {}
                return "cue"
            }, leaveAppSpace: {
                touchedSpace = true
                return true
            })
        }
        for await _ in entered {}
        task.cancel()
        release.finish()
        #expect(await task.value == nil)
        #expect(!touchedSpace)
    }

    @MainActor
    @Test func preparedAndAbsentCaptionsCanBothProceedButFailedEnvironmentCannot() async {
        for caption in ["cue", nil] {
            let prepared = await PlayerAppleTheaterPreflight.prepare(isCurrent: { true },
                prepareCaptions: { caption }, leaveAppSpace: { true })
            #expect(prepared != nil && prepared?.caption == caption)
        }
        let refused = await PlayerAppleTheaterPreflight.prepare(isCurrent: { true },
            prepareCaptions: { "cue" }, leaveAppSpace: { false })
        #expect(refused == nil)
    }
}
