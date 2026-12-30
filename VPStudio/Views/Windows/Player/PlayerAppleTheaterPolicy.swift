import Foundation

enum PlayerLoadedCaptionExpansionPolicy {
    static let changedMessage = "Subtitles changed while opening Expanded View. Try Expand again."

    /// Only a selected loaded caption needs a prepared rendition. A change
    /// to the optional subtitle menu need not stop the original video moving.
    static func stillOwns<Selection: Equatable>(_ selected: Selection?, current: Selection?,
                                                preparedSelectionIsCurrent: () -> Bool) -> Bool {
        guard selected == current else { return false }
        return selected == nil || preparedSelectionIsCurrent()
    }
}

enum PlayerAppleTheaterPolicy {
    static var experienceTitle: String { experienceTitle(isSimulator: isSimulatorBuild) }
    static var instructions: String { instructions(isSimulator: isSimulatorBuild) }
    static var expandPickerHint: String { pickerHint(isExpanded: false, isSimulator: isSimulatorBuild) }
    static var expandedPickerHint: String { pickerHint(isExpanded: true, isSimulator: isSimulatorBuild) }
    static let compatibilityExplanation = "VPStudio Player can’t expand. You can keep watching in this window."
    static let unsupportedNativeRestart = "Apple's player is already selected, but it can’t open this source. Keep watching here or choose another source to expand."
    static let pendingExpansionMessage = "Preparing expanded view…"
    static let systemExpansionUnavailable = "Apple Expanded View isn’t available right now. Keep watching here and try Expand again later."
    static let systemExpansionUnavailableInRoom = "Apple Expanded View isn’t available from this room right now. Keep watching here, or use Exit Room and try Expand again."
    static let positionChangedDuringPreparation = "Your playback position changed. Try Expand again when you’re ready."
    static let captionPreparationTimeoutMessage = "Subtitle preparation timed out. Your movie stays here. Try Expand again."
    static let requiredCaptionUnavailableMessage = "This subtitle isn’t available in expanded view. It’s still on here. To expand, choose a built-in subtitle or turn subtitles off."

    private static var isSimulatorBuild: Bool {
        #if targetEnvironment(simulator)
        true
        #else
        false
        #endif
    }

    static func experienceTitle(isSimulator: Bool) -> String {
        isSimulator ? "Expanded Player" : "Apple Theater"
    }

    static func instructions(isSimulator: Bool) -> String {
        if isSimulator {
            return "You can expand video in Simulator. " + pickerHint(isExpanded: true, isSimulator: true)
        }
        return "Expand the video. " + pickerHint(isExpanded: true, isSimulator: false)
            + " Choosing it there docks the movie. Turning the Digital Crown alone only changes your surroundings."
    }

    static func pickerHint(isExpanded: Bool, isSimulator: Bool) -> String {
        if isSimulator {
            return "Apple’s built-in Environments aren’t supported in Simulator."
        }
        return isExpanded
            ? "Use the mountain button in Apple’s player to choose an available Apple Environment, such as Mount Hood."
            : "After expanding, use Apple’s mountain menu to choose an available environment."
    }

    static func viewingExplanation(nativePlayback: Bool, activeEngine: PlayerEngineKind?,
                                   savedMode: PlayerPlaybackMode?, isPreparing: Bool,
                                   sourceAdmitsAVPlayer: Bool) -> String? {
        if nativePlayback { return nil }
        if activeEngine == .ksPlayer {
            if savedMode == .apple {
                guard sourceAdmitsAVPlayer else { return unsupportedNativeRestart }
                if isPreparing { return "This video is preparing. You can check its playback engine again once it’s ready." }
                return "Apple's player is already selected, but this movie is still using VPStudio Player. Restart in Apple's player below to keep your position and enable expanded playback."
            }
            if savedMode == .ksPlayerDirect { return compatibilityExplanation }
            return ExpansionReadiness.compatibility.message
        }
        if isPreparing {
            return "Your movie is preparing. Expanded playback becomes available when Apple's player is ready."
        }
        return "Apple's player isn’t ready for expanded playback. You can choose another source without changing your playback setting."
    }

    static func canRestartInAVPlayer(activeEngine: PlayerEngineKind?, savedMode: PlayerPlaybackMode?,
                                    isPreparing: Bool, sourceAdmitsAVPlayer: Bool) -> Bool {
        activeEngine == .ksPlayer && savedMode == .apple && !isPreparing && sourceAdmitsAVPlayer
    }

    /// The Tools row opens Viewing, not an engine switch or a system environment.
    static func viewingShortcutDetail(readiness: ExpansionReadiness, canQueueNative: Bool,
                                      systemRefusedExpansion: Bool = false) -> String? {
        switch readiness {
        case .ready: systemRefusedExpansion ? "Apple Expanded View unavailable" : "Expanded playback available"
        case .waitingForWindow: "Expansion available when ready"
        case .waitingForPlayer: canQueueNative ? "Expansion available when ready" : nil
        case .waitingForSeek: "Expansion available after this seek"
        case .positionUnconfirmed: "Confirm your position before expanding"
        case .compatibility: "Window playback"
        case .customStereo: "Windowed 3D"
        case .sourceFailed: "Try another source"
        case .unavailable: nil
        }
    }

    struct PendingViewingExpansion: Equatable {
        let id: UUID
        let destination: PlayerSubtitleExpansionRecovery.Destination
        let isOpening: Bool
        var waitingForSeek = false

        var status: String {
            waitingForSeek && !isOpening ? "Waiting for the video to reach your position…" : destination.pendingMessage(isOpening: isOpening)
        }

        var cancelRequestID: UUID? { isOpening ? nil : id }

        func canCancel(_ requestID: UUID) -> Bool { cancelRequestID == requestID }
    }

    /// AVKit's transition flag includes item, caption and frame staging.
    /// User-facing cancellation closes only at this request's actual commit.
    struct ExpansionRequest {
        let id: UUID
        let destination: PlayerSubtitleExpansionRecovery.Destination
        private var isCommitting = false

        init(id: UUID, destination: PlayerSubtitleExpansionRecovery.Destination) {
            self.id = id
            self.destination = destination
        }

        mutating func beginCommit(for requestID: UUID) -> Bool {
            guard id == requestID, !isCommitting else { return false }
            isCommitting = true
            return true
        }

        func presentation(waitingForSeek: Bool) -> PendingViewingExpansion {
            .init(id: id, destination: destination, isOpening: isCommitting, waitingForSeek: waitingForSeek)
        }
    }

    /// Only the explicit Find action authorizes discovery. A queue tap or
    /// a request from another episode must never turn into a new search.
    struct ExpansionSearch: Hashable {
        let sessionID: UUID
        let sourceRevision: UUID
        let episodeID: String?
        let generation: UInt64

        init?(target: PlayerInSessionSourceTarget?, context: PlayerSourceChoicePolicy.WindowedContext,
              queue: [StreamInfo], generation: UInt64) {
            guard let target, context.scope.allowsOnlineFeatures, target.preview.episodeId == context.episodeID,
                  !queue.contains(where: { $0.id != context.sourceID && context.scope.admits($0) }) else { return nil }
            sessionID = target.sessionID
            sourceRevision = context.sourceRevision
            episodeID = context.episodeID
            self.generation = generation
        }
    }

    struct ViewingOffer: Equatable {
        struct EngineRoute: Equatable {
            let active: PlayerEngineKind?
            let savedDefault: PlayerPlaybackMode?

            var activeTitle: String { active?.displayName ?? "Not active yet" }
            var defaultTitle: String { savedDefault?.title ?? "Not confirmed" }

            var matchingPlayerTitle: String? {
                switch (active, savedDefault) {
                case (.avPlayer, .apple), (.ksPlayer, .ksPlayerDirect): defaultTitle
                default: nil
                }
            }
        }

        enum Action: Equatable {
            case expand, expandWhenReady, retryExpansion, returnToTimeline, restartInAVPlayer, sourcesForExpansion, sources
            case findForExpansion(ExpansionSearch)
            case chooseDefaultPlayer
            case cancelExpansion(UUID, PlayerSubtitleExpansionRecovery.Destination)
            case openingExpansion(PlayerSubtitleExpansionRecovery.Destination)

            var title: String {
                switch self {
                case .expand: "Expand Video"
                case .expandWhenReady: "Expand When Ready"
                case .retryExpansion: "Retry Expand"
                case .returnToTimeline: "Back to Timeline"
                case .cancelExpansion(_, let destination): destination == .cinema ? "Cancel Cinema" : "Cancel Expansion"
                case .openingExpansion(let destination): destination.pendingMessage(isOpening: true)
                case .restartInAVPlayer: "Restart in Apple's player"
                case .chooseDefaultPlayer: "Choose Default Player"
                case .findForExpansion: "Find Versions to Expand"
                case .sourcesForExpansion: "Expanded Sources"
                case .sources: "Playback Sources"
                }
            }

            var icon: String {
                switch self {
                case .expand, .expandWhenReady, .retryExpansion: "arrow.up.left.and.arrow.down.right"
                case .cancelExpansion: "xmark.circle"
                case .openingExpansion: "arrow.up.left.and.arrow.down.right"
                case .returnToTimeline: "timeline.selection"
                case .restartInAVPlayer: "arrow.clockwise"
                case .chooseDefaultPlayer: "slider.horizontal.3"
                case .findForExpansion: "magnifyingglass"
                case .sourcesForExpansion, .sources: "film.stack"
                }
            }

            var accessibilityID: String {
                switch self {
                case .expand, .expandWhenReady: "player.viewing.expand"
                case .retryExpansion: "player.viewing.retryExpansion"
                case .cancelExpansion: "player.viewing.cancelExpansion"
                case .openingExpansion: "player.viewing.openingExpansion"
                case .returnToTimeline: "player.viewing.returnToTimeline"
                case .restartInAVPlayer: "player.viewing.restartAVPlayer"
                case .chooseDefaultPlayer: "player.viewing.settings"
                case .findForExpansion: "player.viewing.findForExpansion"
                case .sourcesForExpansion: "player.viewing.expandedSources"
                case .sources: "player.viewing.sources"
                }
            }
        }

        let action: Action
        let status: String
        let explanation: String
        let route: EngineRoute
        var offersNativeExpansion: Bool { action == .expand || action == .expandWhenReady }
        var offersExpansionVersions: Bool {
            switch action {
            case .findForExpansion, .sourcesForExpansion: true
            default: false
            }
        }
        var isOpeningExpansion: Bool { if case .openingExpansion = action { true } else { false } }

        func acceptsPrimary(_ request: Action) -> Bool {
            // All Sources is also a secondary tool. A stale primary button
            // must not open it after a saved-player read changes the offer.
            if request == .sources { return action == .sources }
            return accepts(request)
        }

        func accepts(_ request: Action) -> Bool {
            switch request {
            case .expand, .expandWhenReady: offersNativeExpansion
            case .retryExpansion: action == .retryExpansion
            case .cancelExpansion: action == request
            case .openingExpansion: false
            case .returnToTimeline: action == request
            case .restartInAVPlayer: action == .restartInAVPlayer
            case .chooseDefaultPlayer: action == .chooseDefaultPlayer
            case .findForExpansion: action == request && route.savedDefault == .apple
            case .sourcesForExpansion: action == .sourcesForExpansion && route.savedDefault == .apple
            case .sources: !isOpeningExpansion
            }
        }
    }

    static func viewingOffer(readiness: ExpansionReadiness, activeEngine: PlayerEngineKind?,
                             savedMode: PlayerPlaybackMode?, isPreparing: Bool,
                             sourceAdmitsAVPlayer: Bool, canQueueNative: Bool = false,
                             pendingExpansion: PendingViewingExpansion? = nil,
                             systemRefusedExpansion: Bool = false, expansionSearch: ExpansionSearch? = nil) -> ViewingOffer {
        let route = ViewingOffer.EngineRoute(active: activeEngine, savedDefault: savedMode)
        func offer(_ action: ViewingOffer.Action, _ status: String, _ explanation: String) -> ViewingOffer {
            .init(action: action, status: status, explanation: explanation, route: route)
        }
        if let pendingExpansion {
            let destination = pendingExpansion.destination
            if pendingExpansion.isOpening {
                return offer(.openingExpansion(destination), "Changing views", "Wait for the player to finish opening the new view.")
            }
            return offer(.cancelExpansion(pendingExpansion.id, destination), pendingExpansion.status,
                         "You can cancel without stopping the video or changing your default player.")
        }
        let alternative = savedMode == .apple && !isPreparing
            ? ViewingOffer.Action.sourcesForExpansion : .sources
        switch readiness {
        case .ready:
            if systemRefusedExpansion {
                return offer(.retryExpansion, "Apple Expanded View unavailable",
                    "Apple’s player couldn’t expand this video here. Retry without changing your source or default player.")
            }
            return offer(.expand, "Ready to expand", "Expand this movie without changing your source or playback engine.")
        case .waitingForWindow:
            return offer(.expandWhenReady, "Waiting for the player window",
                         "You can request expansion now. It starts once the native player window is ready.")
        case .waitingForSeek:
            return offer(.expandWhenReady, "Moving to your position",
                         "Expand after the current seek finishes, without changing your source or playback engine.")
        case .positionUnconfirmed:
            return offer(.returnToTimeline, "Playback position not confirmed",
                         "Retry the seek or choose a new point on the timeline before expanding.")
        case .waitingForPlayer:
            let canQueue = readiness.canRequestExpansion(confirmedNativeRoute: canQueueNative)
            return offer(canQueue ? .expandWhenReady : .sources, "Preparing video", canQueue
                            ? "You can request expansion now. It starts once Apple's player is ready."
                            : "Expanded playback requires Apple's player. Check again after this source opens.")
        case .compatibility:
            if canRestartInAVPlayer(activeEngine: activeEngine, savedMode: savedMode,
                                    isPreparing: isPreparing, sourceAdmitsAVPlayer: sourceAdmitsAVPlayer) {
                return offer(.restartInAVPlayer, "Playing in a window",
                             "Restart at your current position. You can expand once Apple's player is ready.")
            }
            if activeEngine == .ksPlayer, savedMode == .ksPlayerDirect, !isPreparing, sourceAdmitsAVPlayer {
                return offer(.chooseDefaultPlayer, "Playing in a window",
                             "VPStudio Player can’t expand. Apple's player supports Expanded View on compatible sources.")
            }
            if activeEngine == .ksPlayer, savedMode == .apple, !isPreparing, !sourceAdmitsAVPlayer, let expansionSearch {
                return offer(.findForExpansion(expansionSearch), "Window only",
                             "Look for another version of this video. Nothing switches until you choose one.")
            }
            return offer(alternative, "Playing in a window",
                         viewingExplanation(nativePlayback: false, activeEngine: activeEngine,
                             savedMode: savedMode, isPreparing: isPreparing, sourceAdmitsAVPlayer: sourceAdmitsAVPlayer)
                            ?? compatibilityExplanation)
        case .customStereo:
            return offer(alternative, "Custom 3D view",
                         "This 3D view stays in the movie window. Choose a source Apple's player can present to expand.")
        case .sourceFailed:
            return offer(savedMode == .apple ? .sourcesForExpansion : .sources, "This source isn’t playable",
                         savedMode == .ksPlayerDirect
                            ? "Choose another source to watch in a window with VPStudio Player."
                            : "Choose another source without changing your default player.")
        case .unavailable:
            return offer(alternative, "Expansion unavailable",
                         "Start a source in Apple's player before expanding. You can choose another source without changing your playback setting.")
        }
    }

    enum ExpansionReadiness: Equatable {
        case ready, waitingForPlayer, waitingForWindow, waitingForSeek, positionUnconfirmed, compatibility, customStereo, sourceFailed, unavailable

        var isWaiting: Bool { self == .waitingForPlayer || self == .waitingForWindow || self == .waitingForSeek }

        func canRequestExpansion(confirmedNativeRoute: Bool) -> Bool {
            switch self {
            case .ready, .waitingForWindow, .waitingForSeek: true
            case .waitingForPlayer: confirmedNativeRoute
            case .positionUnconfirmed, .compatibility, .customStereo, .sourceFailed, .unavailable: false
            }
        }

        var message: String? {
            switch self {
            case .ready: nil
            case .waitingForPlayer: "Your movie is still preparing. You can try Expand again when playback starts."
            case .waitingForWindow: "Apple Theater needs an active player window. Try Expand again."
            case .waitingForSeek: "The video hasn’t reached your position yet. Try Expand again after the seek."
            case .positionUnconfirmed: "The seek didn’t confirm a position. Retry it or use the timeline before expanding."
            case .compatibility: "This movie is using VPStudio Player. Expanded playback requires Apple's player."
            case .customStereo: "Apple Theater isn’t available with this 3D view. You can keep watching in this window."
            case .sourceFailed: "This source couldn’t play. Open Viewing to choose another version."
            case .unavailable: "Start playback before opening Apple Theater."
            }
        }
    }

    enum NativePositionReadiness: Equatable { case settled, seeking, unconfirmed }

    static func nativePositionReadiness(isMoving: Bool, needsConfirmation: Bool, hasHeldSeek: Bool) -> NativePositionReadiness {
        if isMoving { return .seeking }
        if needsConfirmation { return .unconfirmed }
        return hasHeldSeek ? .seeking : .settled
    }

    static func canStageAtPosition(_ position: NativePositionReadiness, requestedRevision: UUID,
                                   currentRevision: UUID) -> Bool {
        position == .settled && requestedRevision == currentRevision
    }

    enum PrimaryControl: Equatable {
        case expand, cancelExpansion, opening, viewingOptions, unavailable

        var isEnabled: Bool { self != .unavailable && self != .opening }

        var title: String {
            switch self {
            case .expand, .unavailable: "Expand view"
            case .cancelExpansion: "Cancel expansion"
            case .opening: "Changing view"
            case .viewingOptions: "Expand view options"
            }
        }

        var symbol: String {
            switch self {
            case .expand, .opening, .viewingOptions, .unavailable: "arrow.up.left.and.arrow.down.right"
            case .cancelExpansion: "xmark.circle"
            }
        }

        var accessibilityHint: String {
            switch self {
            case .expand: "Expands this movie in Apple’s player without switching engines."
            case .cancelExpansion: "Cancels expansion without stopping your movie."
            case .opening: "The player is opening the new view."
            case .viewingOptions: "Shows the viewing options for this source without changing playback."
            case .unavailable: "Expansion isn’t available right now."
            }
        }
    }

    static func primaryControl(readiness: ExpansionReadiness, canQueueNative: Bool,
                               pending: Bool, transitioning: Bool, pendingIsOpening: Bool = false) -> PrimaryControl {
        if pending { return pendingIsOpening ? .opening : .cancelExpansion }
        guard !transitioning else { return .unavailable }
        if readiness.canRequestExpansion(confirmedNativeRoute: canQueueNative) { return .expand }
        return readiness == .unavailable ? .unavailable : .viewingOptions
    }

    static func confirmsNativeStartup(activeEngine: PlayerEngineKind?, route: PlayerPlaybackEngineRoute?,
                                      streamID: String) -> Bool {
        if let activeEngine { return activeEngine == .avPlayer }
        // The first engine in the owned preparation is the one our pending
        // request will wait for. A saved mode or a fallback isn't an admission.
        return route?.engineOrder(for: streamID).first == .avPlayer
    }

    @MainActor
    static func expansionMessage(for readiness: ExpansionReadiness,
                                 sourceAdmitsAVPlayer: Bool,
                                 readSavedMode: () async throws -> PlayerPlaybackMode,
                                 isCurrent: () -> Bool) async -> String? {
        guard !Task.isCancelled, isCurrent() else { return nil }
        guard readiness == .compatibility else { return readiness.message }
        // The active movie may predate a Settings change. Read the confirmed
        // choice instead of telling an AVPlayer viewer to select it again.
        let savedMode = try? await readSavedMode()
        guard !Task.isCancelled, isCurrent() else { return nil }
        switch savedMode {
        case .apple:
            guard sourceAdmitsAVPlayer else { return unsupportedNativeRestart }
            return "Apple's player is already selected. Open Viewing and use Restart in Apple's player to apply it to this movie and keep your position."
        case .ksPlayerDirect:
            return compatibilityExplanation
        case nil:
            return readiness.message
        }
    }

    static func expansionReadiness(activeEngine: PlayerEngineKind?, isPreparing: Bool, hasNativePlayer: Bool,
                                   hasDecodedStartup: Bool, hasMountedPlayer: Bool, hasWindow: Bool,
                                   requiresCustomStereo: Bool, hasFailed: Bool,
                                   canChooseFailureSource: Bool = false,
                                   position: NativePositionReadiness = .settled) -> ExpansionReadiness {
        if hasFailed { return canChooseFailureSource ? .sourceFailed : .unavailable }
        if requiresCustomStereo { return .customStereo }
        if activeEngine == .ksPlayer { return .compatibility }
        if activeEngine == .avPlayer, hasNativePlayer {
            if !hasDecodedStartup || !hasMountedPlayer { return .waitingForPlayer }
            guard hasWindow else { return .waitingForWindow }
            switch position {
            case .settled: return .ready
            case .seeking: return .waitingForSeek
            case .unconfirmed: return .positionUnconfirmed
            }
        }
        return isPreparing ? .waitingForPlayer : .unavailable
    }

    static func acceptsPendingExpansion(requestIsCurrent: Bool, acceptsLifecycle: Bool,
                                         requestedStreamID: String, currentStreamID: String,
                                         requestedPreparationID: UUID?, activePreparationID: UUID?) -> Bool {
        requestIsCurrent && acceptsLifecycle && requestedStreamID == currentStreamID
            && (activePreparationID == requestedPreparationID || activePreparationID == nil)
    }

    static func nativeAlternative(to current: StreamInfo, in streams: [StreamInfo]) -> StreamInfo? {
        streams.first { candidate in
            guard candidate.id != current.id, PlayerStreamURLPolicy.isLaunchable(candidate) else { return false }
            let ext = (candidate.fileName as NSString).pathExtension.lowercased()
            guard ["mp4", "m4v", "mov", "m3u8"].contains(ext) else { return false }
            return [.h264, .h265].contains(candidate.codec)
        }
    }

    static func shouldRestartSilentPreroll(requestsPlayback: Bool, transportPaused: Bool,
                                          itemReady: Bool, decodedStartup: Bool) -> Bool {
        !requestsPlayback && transportPaused && itemReady && !decodedStartup
    }

    static func leavesAppSpaceBeforeSystemTheater(isAppSpaceOpen: Bool) -> Bool {
        isAppSpaceOpen
    }

    enum AppRoomExpansion: Equatable {
        case ignore, requestExpansion, revealExpandedPlayer
    }

    static func expansionFromAppRoom(isAppSpaceOpen: Bool, isTransitioning: Bool,
                                     isNativeExpanded: Bool, hasCurrentNativeSurface: Bool) -> AppRoomExpansion {
        guard isAppSpaceOpen, !isTransitioning else { return .ignore }
        if !isNativeExpanded { return .requestExpansion }
        return hasCurrentNativeSurface ? .revealExpandedPlayer : .ignore
    }
}

#if os(visionOS)
struct ImmersiveExpansionControl: Equatable {
    struct Context: Equatable {
        let sourceRevision: UUID
        let room: EnvironmentType?
        let assetID: String?
        let roomRevision: UInt64
    }

    enum Action: Equatable {
        case expand, revealExpanded, cancel(UUID), opening, waiting, windowOnly
    }

    struct Request: Equatable {
        let context: Context
        let action: Action
    }

    struct Feedback: Equatable {
        let context: Context
        let text: String

        func message(in current: Context) -> String? {
            context == current ? text : nil
        }
    }

    enum FeedbackDelivery: Equatable {
        case room(Feedback)
        case window

        init?(text: String, requestedRoom: Context?, currentRoom: Context?) {
            guard requestedRoom == currentRoom else { return nil }
            self = requestedRoom.map { .room(.init(context: $0, text: text)) } ?? .window
        }
    }

    struct SubtitleRecovery: Equatable {
        enum Action { case primary, subtitles, dismiss }
        struct Request: Equatable {
            let context: Context
            let recoveryID: UUID
            let action: Action
        }

        let context: Context
        let id: UUID
        let requirement: PlayerSubtitleExpansionRecovery

        var reason: PlayerSubtitleExpansionRecovery.Reason { requirement.reason }

        func request(_ action: Action) -> Request {
            .init(context: context, recoveryID: id, action: action)
        }

        func accepts(_ request: Request) -> Bool {
            self.request(request.action) == request
                && (request.action != .subtitles || reason.action == .expandWithBitmap)
        }

        func stillApplies(context: Context, itemID: ObjectIdentifier?, subtitleRevision: UInt64,
                          selectedTrackIndex: Int32?) -> Bool {
            guard self.context == context else { return false }
            if requirement.carriesBitmapApproval {
                return requirement.approvesBitmap(for: requirement.destination, sourceRevision: context.sourceRevision, itemID: itemID,
                    subtitleRevision: subtitleRevision, selectedTrackIndex: selectedTrackIndex)
            }
            return requirement.matches(sourceRevision: context.sourceRevision, itemID: itemID,
                                       subtitleRevision: subtitleRevision)
        }
    }

    let context: Context
    let action: Action
    let feedback: String?
    var subtitleRecovery: SubtitleRecovery? = nil
    var destination: PlayerSubtitleExpansionRecovery.Destination = .expanded
    var pendingStatus: String? = nil

    var request: Request? {
        switch action {
        case .expand, .revealExpanded, .cancel: .init(context: context, action: action)
        case .opening, .waiting, .windowOnly: nil
        }
    }

    var status: String? {
        switch action {
        case .cancel: pendingStatus ?? destination.pendingMessage(isOpening: false)
        case .opening: pendingStatus ?? destination.pendingMessage(isOpening: true)
        default: feedback
        }
    }

    var buttonTitle: String {
        switch action {
        case .expand, .opening: "Expand Player"
        case .revealExpanded: "Show Expanded Player"
        case .cancel: "Cancel Expansion"
        case .waiting: "Expansion isn’t ready"
        case .windowOnly: "This source can’t expand"
        }
    }

    var buttonHint: String {
        switch action {
        case .expand: "Opens Apple’s expanded player without switching engines."
        case .revealExpanded: "Returns to the expanded player that is already open."
        case .cancel: "Stops opening expanded view without stopping playback."
        case .opening: "The player is changing views."
        case .waiting: "Wait for a source in Apple's player to be ready."
        case .windowOnly: "Return to the movie window to choose a source that supports expansion."
        }
    }

    static func action(readiness: PlayerAppleTheaterPolicy.ExpansionReadiness,
                       canQueueNative: Bool, pendingID: UUID?,
                       isTransitioning: Bool, isExpanded: Bool, hasNativeSurface: Bool,
                       pendingIsOpening: Bool = false) -> Action {
        if let pendingID { return pendingIsOpening ? .opening : .cancel(pendingID) }
        if isTransitioning { return .waiting }
        if isExpanded { return hasNativeSurface ? .revealExpanded : .waiting }
        if readiness.canRequestExpansion(confirmedNativeRoute: canQueueNative) { return .expand }
        return readiness == .compatibility || readiness == .customStereo || readiness == .sourceFailed ? .windowOnly : .waiting
    }
}
#endif

struct PlayerSubtitleExpansionRecovery: Equatable {
    enum Action { case openSubtitles, retry, expandWithBitmap }

    enum Destination: Equatable {
        case expanded, cinema

        func pendingMessage(isOpening: Bool) -> String {
            switch (self, isOpening) {
            case (.cinema, true): "Opening Cinema…"
            case (.cinema, false): "Preparing Cinema…"
            case (.expanded, true): "Opening expanded view…"
            case (.expanded, false): PlayerAppleTheaterPolicy.pendingExpansionMessage
            }
        }

        func title(for reason: Reason) -> String {
            guard self == .cinema else { return reason.title }
            return switch reason {
            case .bitmapRenditionAvailable: "Keep image subtitles in Cinema?"
            case .bitmapRenditionFailed: "Couldn’t open Cinema with this subtitle"
            case .unavailable, .bitmapInVideoWindow: "This subtitle can’t open in Cinema"
            case .timedOut, .timingUnavailable: reason.title
            }
        }

        func detail(for reason: Reason) -> String {
            guard self == .cinema else { return reason.detail }
            return switch reason {
            case .unavailable, .bitmapInVideoWindow:
                "Keep watching here, or choose a text subtitle or Off to open Cinema."
            default: reason.detail
            }
        }

        func actionTitle(for reason: Reason) -> String {
            guard self == .cinema else { return reason.actionTitle }
            return switch reason.action {
            case .expandWithBitmap: "Open Cinema with Subtitle"
            case .retry: "Try Cinema Again"
            case .openSubtitles: reason.actionTitle
            }
        }
    }

    enum Reason: Equatable {
        case unavailable, bitmapInVideoWindow, bitmapRenditionAvailable, bitmapRenditionFailed, timedOut, timingUnavailable

        var action: Action {
            switch self {
            case .timedOut: .retry
            case .bitmapRenditionAvailable: .expandWithBitmap
            default: .openSubtitles
            }
        }
        var title: String {
            switch self {
            case .timedOut: "Subtitles took too long"
            case .timingUnavailable: "Couldn’t keep your subtitle timing"
            case .bitmapRenditionAvailable: "Keep image subtitles in Expanded?"
            case .bitmapRenditionFailed: "Couldn’t expand with this subtitle"
            default: "This subtitle can’t expand"
            }
        }
        var detail: String {
            switch self {
            case .unavailable: "Keep watching here, or choose a built-in subtitle or Off before expanding."
            case .bitmapInVideoWindow: "This image subtitle stays in the video window. Choose a text subtitle or Off to expand."
            case .bitmapRenditionAvailable: "VPStudio re-encodes the video as it plays, with this subtitle in the picture. Return to the window to change it. The original video isn’t changed."
            case .bitmapRenditionFailed: "Your video and subtitle haven’t changed. Keep watching here or choose a different subtitle."
            case .timedOut: "Your video and subtitle haven’t changed."
            case .timingUnavailable: "Keep watching here, or reset Subtitle Timing before trying again."
            }
        }
        var actionTitle: String {
            switch action {
            case .retry: "Try Expand Again"
            case .expandWithBitmap: "Expand with Subtitle"
            case .openSubtitles: "Subtitles"
            }
        }
    }

    let reason: Reason
    let sourceRevision: UUID
    let itemID: ObjectIdentifier
    let subtitleRevision: UInt64
    var bitmapTrackIndex: Int32? = nil
    var destination: Destination = .expanded
    var retainsBitmapApprovalAfterTimeout = false

    var carriesBitmapApproval: Bool {
        reason == .bitmapRenditionAvailable || (reason == .timedOut && retainsBitmapApprovalAfterTimeout)
    }

    func matches(sourceRevision: UUID, itemID: ObjectIdentifier?, subtitleRevision: UInt64) -> Bool {
        self.sourceRevision == sourceRevision && self.itemID == itemID && self.subtitleRevision == subtitleRevision
    }

    func approvesBitmap(for destination: Destination, sourceRevision: UUID, itemID: ObjectIdentifier?, subtitleRevision: UInt64,
                        selectedTrackIndex: Int32?) -> Bool {
        self.destination == destination && carriesBitmapApproval && bitmapTrackIndex != nil && bitmapTrackIndex == selectedTrackIndex
            && matches(sourceRevision: sourceRevision, itemID: itemID, subtitleRevision: subtitleRevision)
    }
}

@MainActor
enum PlayerAppleTheaterPreflight {
    enum AppRoomExit: Equatable { case abandoned, busy, dismissed }
    static let captionPreparationBudget: Duration = .seconds(4)

    struct AppRoomSnapshot: Equatable {
        let isOpen: Bool
        let room: EnvironmentType?
        let assetID: String?
        let revision: UInt64

        func canLeave(current: Self, isTransitioning: Bool) -> Bool {
            self == current && !isTransitioning
        }

        func acceptedDeparture(current: Self, isTransitioning: Bool) -> Bool {
            !current.isOpen && current.room == nil && current.assetID == assetID
                && !isTransitioning && current.revision == (isOpen ? revision &+ 1 : revision)
        }
    }

    struct AppRoomHandoff {
        let departure: AppRoomSnapshot
        private(set) var hasLeftRoom = false

        init(departure: AppRoomSnapshot) {
            self.departure = departure
        }

        func ownsRoom(current: AppRoomSnapshot, isTransitioning: Bool) -> Bool {
            if hasLeftRoom {
                return departure.acceptedDeparture(current: current, isTransitioning: isTransitioning)
            }
            return departure.canLeave(current: current, isTransitioning: isTransitioning)
        }

        mutating func acceptDeparture(current: AppRoomSnapshot, isTransitioning: Bool) -> Bool {
            guard departure.isOpen, !hasLeftRoom,
                  departure.acceptedDeparture(current: current, isTransitioning: isTransitioning) else { return false }
            hasLeftRoom = true
            return true
        }
    }

    struct Prepared<Caption> {
        let caption: Caption?
    }

    private enum CaptionWait: Equatable, Sendable { case prepared, timedOut, abandoned }

    static func prepare<Caption>(isCurrent: @escaping @MainActor () -> Bool,
                                 prepareCaptions: @escaping @MainActor () async -> Caption?,
                                 captionBudget: Duration = captionPreparationBudget,
                                 requiresLoadedCaption: Bool = false,
                                 onCaptionTimeout: () -> Void = {},
                                 onCaptionUnavailable: () -> Void = {},
                                 leaveAppSpace: (() async -> Bool)? = nil) async -> Prepared<Caption>? {
        guard !Task.isCancelled, isCurrent() else { return nil }
        let deadline = ContinuousClock.now + max(.zero, captionBudget)
        let (signals, signal) = AsyncStream<CaptionWait>.makeStream(bufferingPolicy: .bufferingOldest(1))
        var caption: Caption?
        let worker = Task { @MainActor in
            guard !Task.isCancelled, isCurrent() else { signal.yield(.abandoned); return }
            guard ContinuousClock.now < deadline else { signal.yield(.timedOut); return }
            let value = await prepareCaptions()
            guard !Task.isCancelled, isCurrent() else { signal.yield(.abandoned); return }
            guard ContinuousClock.now < deadline else { signal.yield(.timedOut); return }
            caption = value
            signal.yield(.prepared)
        }
        let watcher = Task { @MainActor in
            while !Task.isCancelled {
                guard isCurrent() else { signal.yield(.abandoned); return }
                let remaining = ContinuousClock.now.duration(to: deadline)
                guard remaining > .zero else { signal.yield(.timedOut); return }
                do { try await Task.sleep(for: min(.milliseconds(50), remaining)) }
                catch { return }
            }
        }
        var waiting = signals.makeAsyncIterator()
        let outcome = await waiting.next()
        // AVFoundation can ignore task cancellation during an asset load.
        // Retire the foreground request without awaiting that old worker.
        signal.finish()
        worker.cancel()
        watcher.cancel()

        guard !Task.isCancelled, isCurrent() else { return nil }
        let preparedCaption: Caption?
        switch outcome {
        case .prepared:
            if requiresLoadedCaption, caption == nil {
                onCaptionUnavailable()
                return nil
            }
            preparedCaption = caption
        case .timedOut:
            if requiresLoadedCaption {
                onCaptionTimeout()
                return nil
            }
            // Keep the original item and its native tracks if only the
            // unselected imports are slow. Never install their late result.
            preparedCaption = nil
        case .abandoned, nil:
            return nil
        }
        // A required-caption failure, cancellation or retired request cannot
        // dismiss the current environment or present a different player.
        guard !Task.isCancelled, isCurrent() else { return nil }
        if let leaveAppSpace, !(await admitExpandedTransition(isCurrent: isCurrent, leaveAppSpace: leaveAppSpace)) {
            return nil
        }
        return Prepared(caption: preparedCaption)
    }

    /// A loaded-caption rendition can still fail while staging its position.
    /// Do not call the app-room exit until the presenter has accepted that
    /// exact item, and recheck its ownership after the scene operation.
    static func admitExpandedTransition(isCurrent: () -> Bool, canLeaveForExpansion: () -> Bool = { true },
                                       leaveAppSpace: () async -> Bool) async -> Bool {
        guard !Task.isCancelled, isCurrent(), canLeaveForExpansion(),
              !Task.isCancelled, isCurrent(), await leaveAppSpace() else { return false }
        return !Task.isCancelled && isCurrent()
    }

    /// AVKit can already own the expanded experience underneath a VPStudio
    /// room. Remove only our room; do not re-present or replace that player.
    static func leaveRoomAboveExpandedPlayer(isCurrent: () -> Bool, isExpectedRoomOpen: () -> Bool,
                                             leaveRoom: () async -> Bool) async -> AppRoomExit {
        guard !Task.isCancelled, isCurrent(), isExpectedRoomOpen() else { return .abandoned }
        let dismissed = await leaveRoom()
        guard !Task.isCancelled, isCurrent() else { return .abandoned }
        return dismissed ? .dismissed : .busy
    }
}

struct PlayerAppleTheaterHandoff: Sendable, Equatable {
    let streamID: String
    let resumeTarget: TimeInterval
    let requestsPlayback: Bool

    init(streamID: String, resumeTarget: TimeInterval, requestsPlayback: Bool) {
        self.streamID = streamID
        self.resumeTarget = resumeTarget.isFinite ? max(0, resumeTarget) : 0
        self.requestsPlayback = requestsPlayback
    }
}

@MainActor
enum PlayerAppleTheaterStartupWaiter {
    static func waitUntilReady(maximumPollCount: Int = 240, isCurrent: () -> Bool, isReady: () -> Bool,
                               sleep: () async throws -> Void = { try await Task.sleep(for: .milliseconds(50)) }) async -> Bool {
        for _ in 0..<max(0, maximumPollCount) {
            guard !Task.isCancelled, isCurrent() else { return false }
            if isReady() { return true }
            do { try await sleep() } catch { return false }
        }
        return !Task.isCancelled && isCurrent() && isReady()
    }
}
