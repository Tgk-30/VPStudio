import Foundation

enum PlayerCinemaEnvironmentPolicy {
    static let menuDismissalDelay: Duration = .milliseconds(180)
    static let unavailableMessage = "Cinema Environment opens once the video has started."
    static let cinemaClosedOnFailoverMessage = "Cinema Environment closed — this stream switched engines. Open it again from Environments."

    #if os(visionOS)
    /// A stereo mesh is in front of the window plane. Keep UI and captions
    /// just 2 mm closer than that mesh, including when displaying one flat eye.
    @MainActor
    static func windowOverlayDepthMeters(hasStereoSurface: Bool) -> CGFloat {
        hasStereoSurface ? CGFloat(StereoVideoSurface.depthOffset) + 0.002 : 0
    }
    #endif

    /// AVPlayer feeds the screen directly; KSPlayer's presented frames are
    /// mirrored onto it by `KSCinemaFrameBridge`.
    static func canOpen(activeEngine: PlayerEngineKind?, hasAVPlayer: Bool) -> Bool {
        switch activeEngine {
        case .avPlayer: hasAVPlayer
        case .ksPlayer: true
        case nil: false
        }
    }

    enum Opening: Equatable {
        case ready(nativePresentation: UUID?), busy, abandoned
    }

    /// AVKit readiness is not permission to open a different player's room.
    /// Pin the presentation before waiting for the previous room to disappear.
    @MainActor
    static func prepareOpening(requiresNative: Bool, ownsPlayer: () -> Bool, nativePresentation: () -> UUID?,
                               expand: () async -> Void, leaveRoom: () async -> Bool) async -> Opening {
        guard !Task.isCancelled, ownsPlayer() else { return .abandoned }
        if requiresNative, nativePresentation() == nil { await expand() }
        guard !Task.isCancelled, ownsPlayer() else { return .abandoned }
        let presentation = requiresNative ? nativePresentation() : nil
        guard !requiresNative || presentation != nil else { return .abandoned }
        let left = await leaveRoom()
        guard !Task.isCancelled, ownsPlayer(), !requiresNative || nativePresentation() == presentation else { return .abandoned }
        return left ? .ready(nativePresentation: presentation) : .busy
    }

    /// The player window steps aside while a room's own screen shows the movie
    /// (paused counts as playing here), and returns for failures and restarts.
    /// - Parameter roomShowsPicture: a custom room or skybox has the picture on
    ///   its screen (VPStudio Cinema always does once it's open).
    static func shouldSuppressWindowedPresentation(
        activeEnvironment: EnvironmentType?,
        isImmersiveSpaceOpen: Bool,
        activeEngine: PlayerEngineKind?,
        hasAVPlayer: Bool,
        playbackState: PlayerPlaybackState,
        roomShowsPicture: Bool = false,
        isNativeExpanded: Bool = false
    ) -> Bool {
        guard isImmersiveSpaceOpen, canOpen(activeEngine: activeEngine, hasAVPlayer: hasAVPlayer),
              playbackState == .playing || playbackState == .buffering else { return false }
        switch activeEnvironment {
        case .cinemaEnvironment: return true
        case .customEnvironment, .hdriSkybox:
            // AVKit docks its own screen instead of feeding the app's mesh.
            return roomShowsPicture || (activeEngine == .avPlayer && isNativeExpanded)
        case nil: return false
        }
    }

    /// The player window keeps the playback session, so it stays open while a
    /// room shows the movie; with its picture gone its window bar and close
    /// control would be all that is left. Never disable a replacement session,
    /// a resetting browser, or a player returning to its finished card.
    static func hidesWindowChrome(suppressesWindow: Bool, isClosing: Bool, ownsSession: Bool = true,
                                  isResetting: Bool = false, isLeavingAtEnd: Bool = false) -> Bool {
        suppressesWindow && !isClosing && ownsSession && !isResetting && !isLeavingAtEnd
    }

    /// A title that ends inside a room with nothing to play next leaves the
    /// room, so the window comes back with its finished card (as Apple TV and
    /// Disney+ do); the hidden window's card was otherwise unreachable.
    /// Up Next keeps the viewer in the room.
    static func leavesRoomAtEnd(hasEnded: Bool, hasPlayedOnce: Bool, roomShowsMovie: Bool,
                                offersNext: Bool, isClosing: Bool) -> Bool {
        hasEnded && hasPlayedOnce && roomShowsMovie && !offersNext && !isClosing
    }

    /// The dock's own words for a control that has nothing to act on after the end.
    static let roomsWaitAtEnd = "Not available after the end"
    static let roomRefusedAtEndMessage = "This video has ended. Replay it, then choose a room."

    /// The window's full subtitle list, left open while a room comes by itself, closes when the room is
    /// there: the room has its own list, which offers no search or translation until this one is gone.
    /// Work the viewer started in the list is not cut off: a download, a file being read, a copy of the
    /// text or a translation ends first, and its subtitle goes on in the room.
    static func closesSubtitleList(isOpen: Bool, roomCameOverIt: Bool, isRoomThere: Bool, isWorking: Bool) -> Bool {
        isOpen && roomCameOverIt && isRoomThere && !isWorking
    }

    /// What the room's Subtitles says once about the list it closed; nil when nothing was lost.
    static func closedSubtitleListNote(isChoosingFile: Bool, message: String?, hasUnfinishedSearch: Bool) -> String? {
        if isChoosingFile { return "The room opened before you chose a subtitle file. Add it in the movie window." }
        if let message { return message }
        return hasUnfinishedSearch ? "The room opened before your subtitle search was done. Find Subtitles starts a new one." : nil
    }

    /// While the list waits for that work, the room's Subtitles has no search or translation, and says why.
    static func subtitleListWorkingNote(isTranslating: Bool) -> String {
        "A subtitle is still on its way. Search and translation return when it is here."
            + (isTranslating ? " Choosing another subtitle or Off stops the translation." : "")
    }

    /// Up Next counts from the moment its countdown is asked for: the prompt
    /// itself appears only once the saved autoplay setting has been read.
    static func offersNextAtEnd(isShowingPrompt: Bool, isResolving: Bool, didRequestNext: Bool,
                                didCancelNext: Bool, isPreparingPrompt: Bool) -> Bool {
        isShowingPrompt || isResolving || (didRequestNext && !didCancelNext && isPreparingPrompt)
    }

    /// Long enough for the Up Next offer to appear after the last frame.
    static let roomEndExitDelay: Duration = .seconds(2)

    static func iconName(forAssetPath assetPath: String) -> String {
        let ext = URL(fileURLWithPath: assetPath).pathExtension.lowercased()
        // hdr/exr + equirectangular png/jpg are all skyboxes (match the broadened import).
        return ["hdr", "exr", "png", "jpg", "jpeg"].contains(ext) ? "pano" : "cube.transparent"
    }
}

enum PlayerAppleEnvironmentExpansionPolicy {
    static let observedSizeTolerance: CGFloat = 48
    /// Geometry negotiation can take several seconds on a busy device. Keep the
    /// control pending long enough for a valid OS transition instead of showing
    /// a false failure after the previous three-second polling window.
    static let observationAttempts = 160
    static let observationInterval: Duration = .milliseconds(50)

    static func canExpand(usesAppleEnvironmentMode: Bool, hasPlayerWindowScene: Bool) -> Bool {
        usesAppleEnvironmentMode && hasPlayerWindowScene
    }

    static func usesExpandedChrome(
        usesAppleEnvironmentMode: Bool,
        didExpandWindow: Bool,
        hasPlayerWindowScene: Bool
    ) -> Bool {
        didExpandWindow && canExpand(
            usesAppleEnvironmentMode: usesAppleEnvironmentMode,
            hasPlayerWindowScene: hasPlayerWindowScene
        )
    }

    static func hasReachedExpandedSize(
        observedSize: CGSize,
        targetSize: CGSize
    ) -> Bool {
        guard observedSize.width.isFinite, observedSize.height.isFinite,
              targetSize.width.isFinite, targetSize.height.isFinite,
              observedSize.width > 0, observedSize.height > 0,
              targetSize.width > 0, targetSize.height > 0 else {
            return false
        }
        return observedSize.width >= targetSize.width - observedSizeTolerance
            && observedSize.height >= targetSize.height - observedSizeTolerance
    }
}

/// Where the translation page of the movie window's subtitle list stands, and in which opening of the film. A reconnect
/// opens the film again: the work of the opening before ends there without a word, and no longer counts as running.
struct PlayerWindowTranslation {
    private var phase = PlayerSubtitleTranslationModel.Phase.idle
    private var opening: UUID?

    mutating func report(_ phase: PlayerSubtitleTranslationModel.Phase, from opening: UUID) {
        self.phase = phase
        self.opening = opening
    }

    func phase(in opening: UUID) -> PlayerSubtitleTranslationModel.Phase { self.opening == opening ? phase : .idle }
}
