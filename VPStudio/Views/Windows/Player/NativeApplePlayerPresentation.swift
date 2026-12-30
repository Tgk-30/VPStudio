#if os(visionOS)
import AVKit
import Combine
import Observation
import SwiftUI
import os

struct NativeAppleOverlayRefreshKey: Equatable {
    var subtitleFontSize: Double
    var isExpanded = false
    var textAppearance = SubtitleTextAppearance.default
}

enum NativeVideoDepthMode: Equatable, Sendable {
    case automatic
    case flat
}

enum NativeAppleEpisodeRestart: Equatable {
    struct Chapter: Equatable {
        let episodeID: String
        let chapter: VPPlayerEngine.ChapterInfo
        let context: PlayerChapterJumpContext
    }

    case systemDefault
    case unavailable
    case verified(Chapter)
}

/// AVKit's default Info action restarts the entire asset. For a combined
/// episode source, replace it with an action owned by the exact chapter.
@MainActor
final class NativeAppleEpisodeRestartAction {
    private weak var controller: AVPlayerViewController?
    private weak var item: AVPlayerItem?
    private var selection = NativeAppleEpisodeRestart.systemDefault
    private var revision = UUID()
    private var restart: ((NativeAppleEpisodeRestart.Chapter) -> Void)?

    func update(_ desired: NativeAppleEpisodeRestart, for controller: AVPlayerViewController,
                onRestart: @escaping (NativeAppleEpisodeRestart.Chapter) -> Void) {
        if self.controller !== controller {
            reset()
            self.controller = controller
        }
        let item = controller.player?.currentItem
        let desired = item == nil && desired != .systemDefault ? .unavailable : desired
        restart = desired == .systemDefault ? nil : onRestart
        guard selection != desired || self.item !== item else { return }
        let hadOverride = selection != .systemDefault
        selection = desired
        self.item = item
        let token = UUID()
        revision = token
        switch desired {
        case .systemDefault:
            if hadOverride { controller.infoViewActions = nil }
        case .unavailable:
            controller.infoViewActions = []
        case .verified(let chapter):
            controller.infoViewActions = [UIAction(title: "Restart Episode", image: UIImage(systemName: "backward.end"),
                identifier: UIAction.Identifier("vpstudio-restart-episode")) { [weak self] _ in
                guard let self, revision == token, let item = self.item,
                      self.controller?.player?.currentItem === item else { return }
                restart?(chapter)
            }]
        }
    }

    func reset() {
        revision = UUID()
        if selection != .systemDefault { controller?.infoViewActions = nil }
        selection = .systemDefault
        restart = nil
        controller = nil
        item = nil
    }
}

/// Apple owns the expanded surface only for formats the active AVPlayer can render natively.
/// Compatibility and synthetic stereo rendering must retain the app's custom surface.
enum NativeApplePlayerPolicy {
    static func appOwnsSurfaceGestures(usesNativeSurface: Bool, isExpanded: Bool, isTransitioning: Bool) -> Bool {
        !usesNativeSurface || (!isExpanded && !isTransitioning)
    }

    static func canPresent(activeEngine: PlayerEngineKind?, hasAVPlayer: Bool, requiresCustomStereoSurface: Bool) -> Bool {
        activeEngine == .avPlayer && hasAVPlayer && !requiresCustomStereoSurface
    }

    /// Apple's player expanded only so an app room could dock it. When the
    /// viewer leaves that room for the window, the expansion goes too: the
    /// window comes back with its own controls, as after leaving Expanded
    /// View. Moving to Apple's theater or another room keeps it.
    static func collapsesOnAppRoomExit(wasRoomOpen: Bool, isRoomOpen: Bool, isExpanded: Bool,
                                       expandedForAppRoom: Bool, dismissReason: ImmersiveDismissReason,
                                       isClosing: Bool) -> Bool {
        wasRoomOpen && !isRoomOpen && isExpanded && expandedForAppRoom && !isClosing
            && (dismissReason == .userInitiated || dismissReason == .memoryPressure)
    }

    static func shouldDismissAppEnvironmentOnCollapse(wasExpanded: Bool, isExpanded: Bool,
                                                      isClosing: Bool, usesNativeSurface: Bool,
                                                      isAppEnvironmentOpen: Bool) -> Bool {
        wasExpanded && !isExpanded && !isClosing && usesNativeSurface && isAppEnvironmentOpen
    }
}

@MainActor @Observable
final class NativeApplePlayerPresentation: AVExperienceController.Delegate {
    typealias ExperienceResult = AVExperienceController.TransitionContext.TransitionResult
    typealias ExperienceTransition = @MainActor (AVExperienceController, AVExperienceController.Experience) async -> ExperienceResult
    typealias ExpansionAvailability = @MainActor (AVExperienceController) -> Bool
    static let teardownBudget: Duration = .seconds(4)

    private(set) var isPresented = false {
        didSet {
            if isPresented, !oldValue { expandedCaptionPresentationID = UUID() }
        }
    }
    private(set) var isTransitioning = false
    private(set) var expandedCaptionPresentationID = UUID()
    private(set) var routesLoadedTextNatively = false
    private(set) var expandedBitmapTrackName: String?
    private(set) var loadedTextSwapTime: TimeInterval?
    private var expandedCaptionSelectionVersion: UInt = 0
    @ObservationIgnored private var loadedText: LoadedTextSession?
    @ObservationIgnored private var bitmapRequest: BitmapRequest?
    @ObservationIgnored private var playingLoadedCaptionEntry: (menu: UUID, time: TimeInterval, deadline: ContinuousClock.Instant)?
    @ObservationIgnored private var loadedTextInitialPausedTime: TimeInterval?
    @ObservationIgnored private var observedLoadedTextOption: AVMediaSelectionOption?
    @ObservationIgnored private var loadedTextOriginalAutomaticSelection: Bool?
    private var captionSurfaceIsExpanded = false
    var showsEmbeddedCaptions: Bool {
        NativeEmbeddedCaptionPolicy.showsEmbeddedCaptions(isExpanded: captionSurfaceIsExpanded)
    }
    private(set) var embeddedCaptionText: String?
    private var embeddedCaptionRevision: UInt = 0
    private(set) var supportsIndexedSubtitleTiming = false
    private(set) var indexedSubtitleTimingLoadState = IndexedSubtitleTimingLoadState.idle
    @ObservationIgnored private var indexedTimingMilliseconds = 0
    @ObservationIgnored private weak var indexedCaptionItem: AVPlayerItem?
    @ObservationIgnored private var indexedCaptionOption: AVMediaSelectionOption?
    @ObservationIgnored private var indexedCaptionTrack: Int32?
    @ObservationIgnored private var indexedCaptionDemand: NativeMediaVODSession.CaptionWindow?
    @ObservationIgnored private var indexedCaptionTask: Task<Void, Never>?
    @ObservationIgnored private var indexedCaptionRequestID: UUID?
    @ObservationIgnored private var loadedWindowCaptionLanguage: String?
    @ObservationIgnored private weak var loadedForcedCaptionItem: NativeMediaVODPlayerItem?
    @ObservationIgnored private var loadedForcedCaptionTrack: Int32?
    @ObservationIgnored private weak var windowedCaptionHoldItem: AVPlayerItem?
    @ObservationIgnored private weak var pausedTransportRefreshItem: AVPlayerItem?
    @ObservationIgnored private var pausedBindingRefreshID: UUID?
    @ObservationIgnored private var playerController: AVPlayerViewController?
    @ObservationIgnored private weak var nativeDepthSource: AVPlayerItem?
    private var nativeDepthMode: NativeVideoDepthMode?
    @ObservationIgnored private weak var deferredExpandedCaptionItem: AVPlayerItem?
    @ObservationIgnored private var subtitleToolsController: UIHostingController<AnyView>?
    @ObservationIgnored private var playbackToolsController: UIHostingController<AnyView>?
    @ObservationIgnored private var overlayView: (UIView & UIContentView)?
    @ObservationIgnored private var systemTransitionTransport: (player: AVPlayer, snapshot: TransportSnapshot)?
    @ObservationIgnored private var systemTransitionLoadedSelection: LoadedTextSelection?
    @ObservationIgnored private var transportRestoreID: UUID?
    @ObservationIgnored private var teardownTask: Task<Void, Never>?
    @ObservationIgnored private var pausedControllerAwaitingCollapse: AVPlayerViewController?
    @ObservationIgnored private var teardownID: UUID?
    @ObservationIgnored private var expansionTask: Task<ExperienceResult?, Never>?
    @ObservationIgnored private var returnTask: Task<ExperienceResult, Never>?
    @ObservationIgnored private var collapseTask: Task<Void, Never>?
    @ObservationIgnored private let expandedIsAvailable: ExpansionAvailability
    @ObservationIgnored private let transitionExperience: ExperienceTransition
    private var expansionRefusal: ExpansionRefusal?

    private final class ExpansionRefusal {
        weak var controller: AVPlayerViewController?
        weak var player: AVPlayer?
        weak var item: AVPlayerItem?
        weak var scene: UIWindowScene?
        let hadItem: Bool
        let hadScene: Bool

        init(controller: AVPlayerViewController, player: AVPlayer, scene: UIWindowScene?) {
            self.controller = controller
            self.player = player
            item = player.currentItem
            self.scene = scene
            hadItem = player.currentItem != nil
            hadScene = scene != nil
        }

        func matches(controller: AVPlayerViewController, player: AVPlayer, scene: UIWindowScene?) -> Bool {
            self.controller === controller && self.player === player
                && hadItem == (player.currentItem != nil) && item === player.currentItem
                && hadScene == (scene != nil) && self.scene === scene
        }
    }

    @ObservationIgnored private var captionRelay: NativeEmbeddedCaptionRelay?
    @ObservationIgnored private var captionSourceObservation: AnyCancellable?
    #if DEBUG && targetEnvironment(simulator)
    @ObservationIgnored private var qaLastAuthoredCaptionState: String?
    @ObservationIgnored private var qaAuthoredCaptionTraceCount = 0
    #endif
    @ObservationIgnored private weak var pendingCaptionRenderingResetItem: AVPlayerItem?
    @ObservationIgnored private weak var pendingExpandedCaptionRefreshItem: AVPlayerItem?
    @ObservationIgnored private weak var pendingReturnedAuthoredCaptionItem: NativeMediaVODPlayerItem?
    @ObservationIgnored private weak var pausedAuthoredCaptionReturnItem: NativeMediaVODPlayerItem?
    @ObservationIgnored private var captionSelectionGroup: AVMediaSelectionGroup?
    @ObservationIgnored private weak var captionSelectionItem: AVPlayerItem?
    @ObservationIgnored private weak var captionAppearanceItem: AVPlayerItem?
    @ObservationIgnored private var originalCaptionRules: [AVTextStyleRule]?
    @ObservationIgnored private var appliedCaptionFontSize: Double?
    @ObservationIgnored private var appliedCaptionTextAppearance: SubtitleTextAppearance?
    @ObservationIgnored private var appliedNativeCaptionMask: Bool?
    @ObservationIgnored private var captionTextAppearance = SubtitleTextAppearance.default
    @ObservationIgnored private var captionFontSize = SubtitleSettingsPolicy.defaultFontSize
    @ObservationIgnored private let contextualActions = NativeAppleContextualActions()
    @ObservationIgnored private let episodeRestartAction = NativeAppleEpisodeRestartAction()
    @ObservationIgnored private let itemInformation = NativePlayerItemInformation { url in
        let generation = SecureArtworkMemoryCache.shared.generation
        let request = SecureArtworkRequestPool.Request(url: url, maximumPixelSize: NativePlayerArtworkPolicy.maximumPixelSize)
        let image = try await SecureArtworkRequestPool.shared.image(for: request, generation: generation)
        let jpeg = await Task.detached(priority: .utility) { NativePlayerArtworkPolicy.jpeg(from: image) }.value
        try Task.checkCancellation()
        guard SecureArtworkMemoryCache.shared.generation == generation, let jpeg else {
            throw SecureArtworkLoadingError.invalidImage
        }
        return jpeg
    }

    convenience init() {
        self.init(expandedIsAvailable: { $0.availableExperiences.contains(.expanded) },
                  transitionExperience: { await $0.transition(to: $1) })
    }

    convenience init(transitionExperience: @escaping ExperienceTransition) {
        self.init(expandedIsAvailable: { _ in true }, transitionExperience: transitionExperience)
    }

    init(expandedIsAvailable: @escaping ExpansionAvailability,
         transitionExperience: @escaping ExperienceTransition) {
        self.expandedIsAvailable = expandedIsAvailable
        self.transitionExperience = transitionExperience
    }

    /// This controller lives in the SwiftUI hierarchy, underneath immersiveEnvironmentPicker.
    /// An off-screen controller can expand, but cannot inherit the app's environment entries.
    func embeddedController(player: AVPlayer, information: NativePlayerInformation, preferredPlaybackRate: Float = 1, overlay: AnyView,
                            interactiveOverlay: Bool, subtitles: AnyView, tools: AnyView,
                            subtitleGroup: AVMediaSelectionGroup? = nil, indexedTimingMilliseconds: Int = 0,
                            loadedSubtitleLanguage: String? = nil,
                            episodeRestart: NativeAppleEpisodeRestart = .systemDefault,
                            onEpisodeRestart: @escaping (NativeAppleEpisodeRestart.Chapter) -> Void = { _ in },
                            existingController: AVPlayerViewController? = nil) -> AVPlayerViewController {
        // SwiftUI can deliver one final representable update after reset(). It
        // must not recreate a controller or retain the just-closed movie again.
        if let existingController, playerController !== existingController { return existingController }
        let controller: AVPlayerViewController
        if let existing = playerController {
            controller = existing
        } else {
            controller = AVPlayerViewController()
            PlaybackTrace.emit("native Apple player embedded controller created")
            controller.showsPlaybackControls = false
            controller.experienceController.allowedExperiences = .only([.embedded, .expanded])
            // Keep Expand in the system's window/portal experience even when the
            // movie itself carries an immersive projection.
            controller.experienceController.configuration.expanded.automaticTransitionToImmersive = .none
            controller.experienceController.delegate = self
            playerController = controller
            controller.loadViewIfNeeded()
            controller.view.backgroundColor = .clear
            if let container = controller.contentOverlayView {
                // AVKit reparents this view; do not manually parent a UIHostingController here.
                let host = UIHostingConfiguration { overlay }.margins(.all, 0).makeContentView()
                host.backgroundColor = .clear
                host.translatesAutoresizingMaskIntoConstraints = false
                container.addSubview(host)
                NSLayoutConstraint.activate([
                    host.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                    host.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                    host.topAnchor.constraint(equalTo: container.topAnchor),
                    host.bottomAnchor.constraint(equalTo: container.bottomAnchor)
                ])
                overlayView = host
            }
            let captions = UIHostingController(rootView: subtitles)
            captions.title = "Subtitles"
            captions.preferredContentSize = CGSize(width: 560, height: 480)
            let playback = UIHostingController(rootView: tools)
            playback.title = "VPStudio"
            playback.preferredContentSize = CGSize(width: 560, height: 480)
            subtitleToolsController = captions
            playbackToolsController = playback
            controller.customInfoViewControllers = [captions, playback]
        }
        bindPlayerIfNeeded(player, to: controller, preferredPlaybackRate: preferredPlaybackRate)
        applyVideoDepth(to: controller)
        episodeRestartAction.update(episodeRestart, for: controller, onRestart: onEpisodeRestart)
        itemInformation.update(information, player: player)
        captionSelectionGroup = usesAlternateItem(player.currentItem) ? nil : subtitleGroup
        captionSelectionItem = player.currentItem
        configureEmbeddedCaptions(for: player.currentItem)
        updateWindowedLoadedSubtitleLanguage(loadedSubtitleLanguage)
        updateIndexedSubtitleTiming(indexedTimingMilliseconds, for: player)
        controller.showsPlaybackControls = isPresented || (isTransitioning && pausedBindingRefreshID == nil)
        refreshContextualActions()
        updateOverlay(overlay, interactive: interactiveOverlay)
        subtitleToolsController?.rootView = subtitles
        playbackToolsController?.rootView = tools
        return controller
    }

    func refreshEmbeddedCaptions(for item: AVPlayerItem) {
        if QARuntimeOptions.isEnabled {
            PlaybackTrace.emit("QA native caption refresh request expanded=\(isPresented) transitioning=\(isTransitioning) currentItem=\(playerController?.player?.currentItem === item) relayItem=\(captionRelay?.item === item)")
        }
        guard !isPresented, !isTransitioning, playerController?.player?.currentItem === item,
              captionRelay?.item === item else { return }
        captionRelay?.refreshCurrentCaption(preservingConfirmedCue: true)
        advanceIndexedCaptionDemand(for: item)
    }

    func refreshCaptionsAfterRenderingReset(for item: AVPlayerItem) {
        guard playerController?.player?.currentItem === item,
              captionRelay?.item === item else { return }
        if QARuntimeOptions.isEnabled {
            PlaybackTrace.emit("QA native caption rendering reset requested transitioning=\(isTransitioning) expanded=\(isPresented)")
        }
        pendingCaptionRenderingResetItem = item
        refreshPendingCaptionOutputs()
        advanceIndexedCaptionDemand(for: item)
    }

    private func refreshPendingCaptionOutputs() {
        guard !isTransitioning, !isPresented, let item = pendingCaptionRenderingResetItem else { return }
        pendingCaptionRenderingResetItem = nil
        guard playerController?.player?.currentItem === item, captionRelay?.item === item else { return }
        // Reattaching the same HLS item refreshes its picture graph. Renew its
        // app outputs only after AVKit releases native caption ownership.
        captionRelay?.refreshCurrentCaption()
    }

    private func refreshExpandedCaptionIfNeeded() {
        guard let item = pendingExpandedCaptionRefreshItem else { return }
        guard let player = playerController?.player, player.currentItem === item,
              let captionRelay, captionRelay.item === item else {
            pendingExpandedCaptionRefreshItem = nil
            return
        }
        guard NativeEmbeddedCaptionPolicy.canRefreshExpandedCaption(isExpanded: isPresented,
            isTransitioning: isTransitioning, isPlaying: player.timeControlStatus == .playing,
            playbackRate: player.rate) else { return }
        // Reparenting can lose an already-active native cue. Refresh the exact
        // current selection once, after real playback resumes, never while paused.
        pendingExpandedCaptionRefreshItem = nil
        let refreshed = captionRelay.refreshNativePresentation()
        if !refreshed, player.currentItem === item { pendingExpandedCaptionRefreshItem = item }
        if QARuntimeOptions.isEnabled { PlaybackTrace.emit("QA native expanded caption refreshed=\(refreshed) rate=\(player.rate) control=\(player.timeControlStatus.rawValue)") }
    }

    private func renewReturnedAuthoredCaptionIfNeeded(for player: AVPlayer) {
        guard let item = pendingReturnedAuthoredCaptionItem else { return }
        guard let controller = playerController, controller.player === player, player.currentItem === item,
              let captionRelay, captionRelay.item === item else {
            pendingReturnedAuthoredCaptionItem = nil
            return
        }
        guard NativeEmbeddedCaptionPolicy.canRenewReturnedAuthoredCaption(
            isEmbedded: controller.experienceController.experience == .embedded,
            isTransitioning: isTransitioning || isPresented,
            isPlaying: player.timeControlStatus == .playing, playbackRate: player.rate) else { return }
        pendingReturnedAuthoredCaptionItem = nil
        guard captionSelectionItem === item, let group = captionSelectionGroup,
              item.currentMediaSelection.selectedMediaOption(in: group) != nil else { return }
        // Reselecting on the old output does not always retire the expanded
        // plate. Warm fresh legible outputs without rebuilding a held graph.
        captionRelay.refreshCurrentCaption()
        if QARuntimeOptions.isEnabled { PlaybackTrace.emit("QA native embedded legible outputs renewed after return") }
    }

    func captionContentForImmersiveScreen(player: AVPlayer, at time: Double) -> NativeWindowCaptionContent? {
        guard !isPresented, !isTransitioning, showsEmbeddedCaptions,
              playerController?.player === player else { return nil }
        return captionContent(at: time)
    }

    func captionContent(at time: Double) -> NativeWindowCaptionContent? {
        // Observe cue updates as well as the existing player clock, so cached
        // real intervals expire without a second timer or a playback restart.
        _ = embeddedCaptionText
        _ = embeddedCaptionRevision
        guard let captionRelay, let item = playerController?.player?.currentItem,
              captionRelay.item === item,
              let clock = NativeEmbeddedCaptionPolicy.captionTime(itemTime: item.currentTime(), fallback: time) else { return nil }
        if indexedTimingTrack(for: item) != nil { return indexedSubtitleContent(at: time) }
        if showsEmbeddedCaptions, !isTransitioning, usesAuthoredCaptions, let native = item as? NativeMediaVODPlayerItem,
           captionSelectionItem === item, let group = captionSelectionGroup {
            guard let selected = item.currentMediaSelection.selectedMediaOption(in: group) else { return nil }
            if let track = native.authoredCaptionTrack(for: selected),
               let presentation = native.nativeMediaSession.captionPresentation(track: track, at: clock.seconds) {
                #if DEBUG && targetEnvironment(simulator)
                if FunctionalSimulatorQA.isEnabled, qaAuthoredCaptionTraceCount < 128,
                   ProcessInfo.processInfo.environment["VPSTUDIO_QA_AUTHORED_CAPTION_TRACE"] == "1" {
                    let state = "\(presentation.track):\(presentation.sequence):\(presentation.text != nil)"
                    if qaLastAuthoredCaptionState != state {
                        qaLastAuthoredCaptionState = state
                        qaAuthoredCaptionTraceCount += 1
                        PlaybackTrace.emit("QA authored native captions track=\(presentation.track) sequence=\(presentation.sequence) time=\(clock.seconds) hasText=\(presentation.text != nil)")
                    }
                }
                #endif
                return presentation.content
            }
        }
        if isTransitioning, showsEmbeddedCaptions {
            return .plain(captionRelay.confirmedText(at: clock))
        }
        return .plain(captionRelay.text(at: clock))
    }

    func updateIndexedSubtitleTiming(_ milliseconds: Int, for player: AVPlayer) {
        guard playerController?.player === player else { return }
        let savedOffset = PlayerSubtitleSyncPolicy.clamped(milliseconds)
        let item = player.currentItem as? NativeMediaVODPlayerItem
        let option = usesAuthoredCaptions && captionSelectionItem === item
            ? captionSelectionGroup.flatMap { item?.currentMediaSelection.selectedMediaOption(in: $0) } : nil
        let selectionChanged = indexedCaptionItem !== item || indexedCaptionOption != option
        if selectionChanged || indexedTimingMilliseconds != savedOffset {
            cancelIndexedCaptionDemand()
            indexedTimingMilliseconds = savedOffset
            if selectionChanged {
                indexedCaptionItem = item
                indexedCaptionOption = option
                indexedCaptionTrack = option.flatMap { item?.authoredCaptionTrack(for: $0) }
                supportsIndexedSubtitleTiming = indexedCaptionTrack != nil
            }
            configureCaptionSize(for: player.currentItem)
            embeddedCaptionRevision &+= 1
            if savedOffset == 0 { refreshExpandedCaptionIfNeeded() }
        }
        if let item { advanceIndexedCaptionDemand(for: item) }
    }

    func expansionTiming(for item: AVPlayerItem, milliseconds: Int) -> NativeIndexedSubtitleTiming? {
        guard milliseconds != 0, usesAuthoredCaptions, let native = item as? NativeMediaVODPlayerItem,
              captionSelectionItem === native, let group = captionSelectionGroup,
              let option = native.currentMediaSelection.selectedMediaOption(in: group) else { return nil }
        return NativeIndexedSubtitleTiming(track: native.authoredCaptionTrack(for: option), milliseconds: milliseconds)
    }

    private func indexedTimingTrack(for item: AVPlayerItem) -> Int32? {
        // AVKit owns the expanded caption surface. The public content
        // overlay does not present these app-rendered cues in that experience.
        guard indexedTimingMilliseconds != 0 else { return nil }
        return selectedIndexedTrack(for: item)
    }

    private func selectedIndexedTrack(for item: AVPlayerItem) -> Int32? {
        guard showsEmbeddedCaptions, indexedCaptionItem === item,
              let group = captionSelectionGroup, let option = indexedCaptionOption,
              item.currentMediaSelection.selectedMediaOption(in: group) == option else { return nil }
        return indexedCaptionTrack
    }

    private func indexedSubtitleContent(at time: TimeInterval) -> NativeWindowCaptionContent? {
        _ = embeddedCaptionRevision
        guard let item = playerController?.player?.currentItem as? NativeMediaVODPlayerItem,
              let track = indexedTimingTrack(for: item),
              let clock = NativeEmbeddedCaptionPolicy.captionTime(itemTime: item.currentTime(), fallback: time),
              let lookup = PlayerSubtitleSyncPolicy.indexedCaptionTime(sourceTime: clock.seconds,
                                                                      milliseconds: indexedTimingMilliseconds) else { return nil }
        // An unloaded window is not permission to show an unshifted cue.
        return item.nativeMediaSession.captionPresentation(track: track, at: lookup)?.content
    }

    private func updateWindowedLoadedSubtitleLanguage(_ language: String?) {
        guard loadedWindowCaptionLanguage != language else { return }
        loadedWindowCaptionLanguage = language
        loadedForcedCaptionItem = nil
        loadedForcedCaptionTrack = nil
        cancelIndexedCaptionDemand()
        if let item = playerController?.player?.currentItem { advanceIndexedCaptionDemand(for: item) }
        embeddedCaptionRevision &+= 1
    }

    func loadedForcedCaptionContent(language: String?, at time: TimeInterval, player: AVPlayer) -> NativeWindowCaptionContent? {
        _ = embeddedCaptionRevision
        guard showsEmbeddedCaptions, !isPresented, !isTransitioning, language != nil,
              language == loadedWindowCaptionLanguage,
              playerController?.player === player,
              let item = loadedForcedCaptionItem, player.currentItem === item,
              let track = loadedForcedCaptionTrack,
              let clock = NativeEmbeddedCaptionPolicy.captionTime(itemTime: item.currentTime(), fallback: time)
        else { return nil }
        return item.nativeMediaSession.captionPresentation(track: track, at: clock.seconds)?.content
    }

    private func demandedCaption(for item: NativeMediaVODPlayerItem, player: AVPlayer)
        -> (window: NativeMediaVODSession.CaptionWindow, usesTimingOverride: Bool)? {
        guard showsEmbeddedCaptions, !isPresented, !isTransitioning else { return nil }
        let track: Int32
        let milliseconds: Int
        if usesAuthoredCaptions, let language = loadedWindowCaptionLanguage {
            if loadedForcedCaptionItem !== item {
                loadedForcedCaptionItem = item
                loadedForcedCaptionTrack = item.nativeMediaSession.forcedCaptionTrack(forLoadedLanguage: language)
                embeddedCaptionRevision &+= 1
            }
            guard let forced = loadedForcedCaptionTrack else { return nil }
            track = forced
            milliseconds = 0
        } else {
            // At ordinary timing AVKit drives a selected embedded track
            // while playing. A held frame may never trigger an AVKit read.
            guard indexedTimingMilliseconds != 0
                || (windowedCaptionHoldItem === item && player.rate == 0 && player.timeControlStatus == .paused),
                  let selected = selectedIndexedTrack(for: item) else { return nil }
            track = selected
            milliseconds = indexedTimingMilliseconds
        }
        guard let lookup = PlayerSubtitleSyncPolicy.indexedCaptionTime(sourceTime: item.currentTime().seconds,
                                                                      milliseconds: milliseconds),
              let window = item.nativeMediaSession.captionWindow(track: track, at: lookup) else { return nil }
        return (window, milliseconds != 0)
    }

    func updateWindowedCaptionHold(for player: AVPlayer, isHolding: Bool) {
        guard playerController?.player === player else { return }
        if isHolding, let item = player.currentItem {
            windowedCaptionHoldItem = item
            advanceIndexedCaptionDemand(for: item)
        } else if windowedCaptionHoldItem != nil {
            windowedCaptionHoldItem = nil
            if indexedTimingMilliseconds == 0 { cancelIndexedCaptionDemand() }
        }
        if !isHolding, !isPresented, !isTransitioning, player.timeControlStatus == .playing, player.rate > 0 {
            pausedTransportRefreshItem = nil
            renewReturnedAuthoredCaptionIfNeeded(for: player)
            if captionRelay?.item === player.currentItem {
                captionRelay?.refreshDeferredCaptionOutputsDuringPlayback()
            }
        }
    }

    func advanceIndexedCaptionDemand(for item: AVPlayerItem) {
        guard let player = playerController?.player, player.currentItem === item,
              let item = item as? NativeMediaVODPlayerItem else { return }
        guard let demand = demandedCaption(for: item, player: player) else {
            if indexedCaptionDemand != nil { cancelIndexedCaptionDemand() }
            return
        }
        let window = demand.window
        let source = item.nativeMediaSession
        if source.hasCaptionWindow(window) {
            if indexedCaptionDemand != nil { cancelIndexedCaptionDemand() }
            return
        }
        guard indexedCaptionDemand != window else { return }
        cancelIndexedCaptionDemand()
        indexedCaptionDemand = window
        #if DEBUG && targetEnvironment(simulator)
        if FunctionalSimulatorQA.isEnabled, QARuntimeOptions.playerAutoOpenMenu == "indexedTiming" {
            PlaybackTrace.emit("QA indexed timing demand track=\(window.track) sequence=\(window.sequence)")
        }
        #endif
        let requestID = UUID()
        indexedCaptionRequestID = requestID
        if demand.usesTimingOverride { indexedSubtitleTimingLoadState = .loading }
        indexedCaptionTask = Task { @MainActor [weak self, weak item, weak player] in
            let loaded: Bool
            do { loaded = try await source.loadCaptionWindow(window) }
            catch NativeMediaVODSession.Failure.busy {
                do {
                    try await Task.sleep(for: .milliseconds(250))
                    loaded = try await source.loadCaptionWindow(window)
                } catch { loaded = false }
            } catch { loaded = false }
            guard !Task.isCancelled, let self, let item, let player, indexedCaptionRequestID == requestID,
                  playerController?.player === player, player.currentItem === item else { return }
            guard demandedCaption(for: item, player: player)?.window == window else {
                cancelIndexedCaptionDemand()
                return
            }
            indexedCaptionTask = nil
            indexedCaptionRequestID = nil
            if loaded { indexedCaptionDemand = nil }
            indexedSubtitleTimingLoadState = demand.usesTimingOverride && !loaded ? .failed(requestID) : .idle
            embeddedCaptionRevision &+= 1
        }
    }

    /// Retry only the failed interval belonging to this control, not a new
    /// track or subtitle window that arrived while the control was visible.
    @discardableResult
    func retryIndexedSubtitleTiming(_ failureID: UUID, for player: AVPlayer) -> Bool {
        guard indexedSubtitleTimingLoadState == .failed(failureID),
              playerController?.player === player, let item = player.currentItem as? NativeMediaVODPlayerItem,
              let demand = demandedCaption(for: item, player: player), demand.usesTimingOverride,
              demand.window == indexedCaptionDemand else { return false }
        cancelIndexedCaptionDemand()
        advanceIndexedCaptionDemand(for: item)
        embeddedCaptionRevision &+= 1
        return true
    }

    private func cancelIndexedCaptionDemand() {
        indexedCaptionTask?.cancel()
        indexedCaptionTask = nil
        indexedCaptionRequestID = nil
        indexedCaptionDemand = nil
        if indexedSubtitleTimingLoadState != .idle { indexedSubtitleTimingLoadState = .idle }
    }

    private func resetIndexedSubtitleTiming() {
        cancelIndexedCaptionDemand()
        windowedCaptionHoldItem = nil
        indexedCaptionItem = nil
        indexedCaptionOption = nil
        indexedCaptionTrack = nil
        indexedTimingMilliseconds = 0
        if supportsIndexedSubtitleTiming { supportsIndexedSubtitleTiming = false }
    }

    private var usesAuthoredCaptions: Bool {
        #if DEBUG && targetEnvironment(simulator)
        if FunctionalSimulatorQA.isEnabled,
           ProcessInfo.processInfo.environment["VPSTUDIO_QA_DISABLE_AUTHORED_CAPTION_SOURCE"] == "1" { return false }
        #endif
        return true
    }

    func hasMountedPlayer(for player: AVPlayer) -> Bool {
        guard let controller = playerController, controller.player === player,
              controller.isViewLoaded, player.currentItem?.status == .readyToPlay else { return false }
        // AVKit's XR surface is not an AVPlayerLayer: isReadyForDisplay is unavailable,
        // and videoBounds/view.window can remain empty during native scene reparenting.
        // AVKit owns first-frame presentation; never apply the custom layer's 3-second
        // no-frame fallback to this controller. Decoder probes remain opportunistic.
        return true
    }

    func hasConfirmedExpansionRefusal(for player: AVPlayer, scene: UIWindowScene?) -> Bool {
        guard let playerController, playerController.player === player, !isPresented,
              let expansionRefusal else { return false }
        return expansionRefusal.matches(controller: playerController, player: player, scene: scene)
    }

    func recordNativeVideoFormat(_ format: AssetSpatialVideoFormat, item: AVPlayerItem, player: AVPlayer) {
        guard format == .multiviewHEVC, player.currentItem === item, nativeDepthSource !== item else { return }
        nativeDepthSource = item
        nativeDepthMode = .automatic
        if let controller = playerController, controller.player === player { applyVideoDepth(to: controller) }
    }

    func videoDepthMode(for player: AVPlayer, item: AVPlayerItem) -> NativeVideoDepthMode? {
        let mode = nativeDepthMode
        guard playerController?.player === player, player.currentItem === item, let source = nativeDepthSource,
              item === source || (loadedText?.item === item && loadedText?.request.original === source) else { return nil }
        return mode
    }

    @discardableResult
    func selectVideoDepth(_ mode: NativeVideoDepthMode, for player: AVPlayer, item: AVPlayerItem) -> Bool {
        guard !isTransitioning, let controller = playerController, videoDepthMode(for: player, item: item) != nil else { return false }
        nativeDepthMode = mode
        applyVideoDepth(to: controller)
        PlaybackTrace.emit("native video depth flat=\(controller.requiresMonoscopicViewingMode) time=\(player.currentTime().seconds) rate=\(player.rate)")
        return true
    }

    private func applyVideoDepth(to controller: AVPlayerViewController) {
        let flat: Bool
        if let player = controller.player, let item = player.currentItem {
            flat = videoDepthMode(for: player, item: item) == .flat
        } else {
            flat = false
        }
        if controller.requiresMonoscopicViewingMode != flat {
            controller.requiresMonoscopicViewingMode = flat
        }
    }

    private func clearVideoDepth() {
        nativeDepthSource = nil
        nativeDepthMode = nil
    }

    struct LoadedTextRequest {
        let rendition: NativeLoadedSubtitleRendition
        let original: AVPlayerItem
        let ownsPlayer: @MainActor () -> Bool
        let ownsSelection: @MainActor () -> Bool
        let selectSubtitleInWindow: @MainActor (AVMediaSelectionOption?) -> Void
        let selectLoadedInWindow: @MainActor (Int) -> Void
        let selectAudioInWindow: @MainActor (AVMediaSelectionOption) -> Void
        var indexedTiming: NativeIndexedSubtitleTiming? = nil

        @MainActor func matchesIndexedSelection() -> Bool {
            guard let indexedTiming else { return true }
            guard let native = original as? NativeMediaVODPlayerItem, let mapping = rendition.embedded,
                  let chosen = mapping.alternateSelection(in: native),
                  let source = mapping.original(for: chosen) else { return false }
            return native.authoredCaptionTrack(for: source) == indexedTiming.track
        }
    }

    struct BitmapRequest {
        let rendition: NativeBitmapExpandedRendition
        let original: NativeMediaVODPlayerItem
        let name: String
        let ownsPlayer: @MainActor () -> Bool
        let ownsSelection: @MainActor () -> Bool
        let selectAudioInWindow: @MainActor (AVMediaSelectionOption) -> Void
        let didFailReturn: @MainActor () -> Void
    }

    private func usesAlternateItem(_ item: AVPlayerItem?) -> Bool {
        guard let item else { return false }
        return loadedText?.item === item || bitmapRequest?.rendition.item === item
    }

    private enum LoadedTextSelection {
        case off
        case selected(AVMediaSelectionOption)
    }

    struct LoadedTextChoice {
        let item: AVPlayerItem
        let group: AVMediaSelectionGroup
        let option: AVMediaSelectionOption?

        @MainActor func reselect() -> AVPlayerSeekRequest.CaptionSelectionUpdate {
            .init(item: item) { $0.select(option, in: group) }
        }
    }

    struct DirectCaptionHandoff {
        let item: AVPlayerItem
        let group: AVMediaSelectionGroup
        let option: AVMediaSelectionOption?

        @MainActor init?(item: AVPlayerItem, group: AVMediaSelectionGroup, playingEntry: Bool = false) {
            let selection = item.currentMediaSelection
            guard !selection.mediaSelectionCriteriaCanBeAppliedAutomatically(to: group) else { return nil }
            let option = selection.selectedMediaOption(in: group)
            guard option != nil || group.allowsEmptySelection else { return nil }
            // AVKit can replace explicit dialogue with its automatic forced-only
            // companion during a playing handoff. Do not pin Off or forced tracks.
            if playingEntry {
                guard let option, !option.hasMediaCharacteristic(.containsOnlyForcedSubtitles) else { return nil }
            }
            self.item = item
            self.group = group
            self.option = option
        }

        @discardableResult
        @MainActor func restore(in player: AVPlayer, ownsSelectionChange: Bool = false) -> Bool {
            guard player.currentItem === item else { return false }
            let selection = item.currentMediaSelection
            let automatic = selection.mediaSelectionCriteriaCanBeAppliedAutomatically(to: group)
            // An owned reset can acknowledge its own Off as explicit. After
            // AVKit exposes its controls, let newer explicit choices win.
            guard automatic || (ownsSelectionChange && selection.selectedMediaOption(in: group) != option)
            else { return false }
            item.select(option, in: group)
            return true
        }
    }

    private func directCaptionHandoff(for player: AVPlayer, playingEntry: Bool = false) -> DirectCaptionHandoff? {
        guard !routesLoadedTextNatively, let item = player.currentItem, captionSelectionItem === item,
              let group = captionSelectionGroup else { return nil }
        return .init(item: item, group: group, playingEntry: playingEntry)
    }

    func captureCaptionForPausedRendererReset(for player: AVPlayer) -> DirectCaptionHandoff? {
        guard !isPresented, !isTransitioning, playerController?.player === player,
              player.rate == 0 else { return nil }
        return directCaptionHandoff(for: player)
    }

    private struct LoadedTextSession {
        let menuID = UUID()
        let request: LoadedTextRequest
        let item: AVPlayerItem
        let initialOption: AVMediaSelectionOption?
        let originalSubtitleGroup: AVMediaSelectionGroup?
        let originalCaption: DirectCaptionHandoff?
        let originalLegibleCriteria: AVPlayerMediaSelectionCriteria?
    }

    private var expandedCaptionSession: LoadedTextSession? {
        guard isPresented, !isTransitioning, let loadedText,
              playerController?.player?.currentItem === loadedText.item,
              loadedText.request.ownsPlayer() else { return nil }
        return loadedText
    }

    func expandedCaptionMenu(loadedNames: [Int: String]) -> NativeExpandedCaptionMenu? {
        _ = expandedCaptionSelectionVersion
        guard let session = expandedCaptionSession else { return nil }
        let rendition = session.request.rendition
        return NativeExpandedCaptionMenu.snapshot(item: session.item, group: rendition.group, sessionID: session.menuID) { option in
            let loaded = rendition.loadedID(for: option)
            let original = rendition.embedded?.original(for: option)
            let origin = loaded != nil ? "Loaded text" : (original != nil ? "Embedded" : "Native track")
            return (loaded.flatMap { loadedNames[$0] } ?? original?.displayName ?? option.displayName, origin)
        }
    }

    func directExpandedCaptionMenu(item: AVPlayerItem, group: AVMediaSelectionGroup,
                                   labels: [(option: AVMediaSelectionOption, title: String)]) -> NativeExpandedCaptionMenu? {
        _ = expandedCaptionSelectionVersion
        guard isPresented, !isTransitioning, !routesLoadedTextNatively,
              playerController?.player?.currentItem === item else { return nil }
        return NativeExpandedCaptionMenu.snapshot(item: item, group: group, sessionID: expandedCaptionPresentationID,
            includes: { option in labels.contains { $0.option == option } }) { option in
            (labels.first { $0.option == option }?.title ?? option.displayName, "Source track")
        }
    }

    func expandedCaptionStyle(for item: AVPlayerItem, directGroup: AVMediaSelectionGroup?,
                              directInventoryReady: Bool) -> NativeExpandedCaptionStyle {
        _ = expandedCaptionSelectionVersion
        guard isPresented, !isTransitioning, expandedBitmapTrackName == nil,
              playerController?.player?.currentItem === item else { return .init(availability: .notReady) }
        let rendition = expandedCaptionSession?.request.rendition
        let group = routesLoadedTextNatively ? rendition?.group : (directInventoryReady ? directGroup : nil)
        guard let group else {
            return .init(availability: !routesLoadedTextNatively && directInventoryReady ? .selectTrack : .notReady)
        }
        guard let option = item.currentMediaSelection.selectedMediaOption(in: group) else {
            return .init(availability: group.allowsEmptySelection ? .selectTrack : .notReady)
        }
        guard let index = group.options.firstIndex(of: option) else { return .init(availability: .notReady) }
        let authoredWebVTT: Bool
        if let native = item as? NativeMediaVODPlayerItem {
            authoredWebVTT = rendition?.loadedID(for: option) != nil || native.authoredCaptionTrack(for: option) != nil
        } else {
            // A loaded file composition can be tx3g; "Loaded" is not format evidence.
            authoredWebVTT = false
        }
        let availability = NativeExpandedCaptionStyle.Availability.selected(
            subtypes: option.mediaSubTypes.map(\.uint32Value), authoredWebVTT: authoredWebVTT)
        guard availability == .webVTT else { return .init(availability: availability) }
        return .init(availability: availability, target: .init(presentationID: expandedCaptionPresentationID,
            item: ObjectIdentifier(item), selectionRevision: expandedCaptionSelectionVersion, optionIndex: index))
    }

    func noteDirectExpandedCaptionSelectionChange(for item: AVPlayerItem) {
        guard isPresented, !isTransitioning, !routesLoadedTextNatively,
              playerController?.player?.currentItem === item else { return }
        expandedCaptionSelectionVersion &+= 1
    }

    @discardableResult
    func selectExpandedCaption(_ choice: NativeExpandedCaptionMenu.Choice, menuID: UUID) -> Bool {
        guard let session = expandedCaptionSession else { return false }
        // The normal media-selection observer handles the existing paused
        // HLS refresh. Do not start playback or swap the item from this menu.
        let result = NativeExpandedCaptionMenu.apply(choice, menuID: menuID, activeMenuID: session.menuID,
            item: session.item, group: session.request.rendition.group)
        if result != .rejected { playingLoadedCaptionEntry = nil }
        if result == .changed { expandedCaptionSelectionVersion &+= 1 }
        return result != .rejected
    }

    #if DEBUG && targetEnvironment(simulator)
    func qaDispatchContextualAction(_ identifier: String) -> Bool {
        guard isPresented, !isTransitioning, let controller = playerController,
              controller.experienceController.experience == .expanded,
              let action = controller.contextualActions.first(where: { $0.identifier.rawValue == identifier }),
              !action.attributes.contains(.disabled) else { return false }
        // Send the action that AVKit is actually holding. A direct call to the
        // SwiftUI handler would miss stale/absent native action bindings.
        UIControl().sendAction(action)
        return true
    }

    func qaDispatchEpisodeRestart() -> Bool {
        guard isPresented, !isTransitioning, let controller = playerController,
              controller.experienceController.experience == .expanded,
              let action = controller.infoViewActions.first(where: { $0.identifier.rawValue == "vpstudio-restart-episode" })
        else { return false }
        UIControl().sendAction(action)
        return true
    }

    func qaSelectLoadedTextOption(trackID: Int?) -> Bool {
        guard let loadedText = expandedCaptionSession else { return false }
        let rendition = loadedText.request.rendition
        guard let trackID else { return selectExpandedCaption(.off, menuID: loadedText.menuID) }
        guard let index = rendition.group.options.firstIndex(where: { rendition.loadedID(for: $0) == trackID }) else { return false }
        return selectExpandedCaption(.option(index), menuID: loadedText.menuID)
    }
    #endif

    func present(player: AVPlayer, scene: UIWindowScene, information: NativePlayerInformation, preferredPlaybackRate: Float,
                 overlay: AnyView, interactiveOverlay: Bool, loadedText request: LoadedTextRequest? = nil,
                 bitmap: BitmapRequest? = nil,
                 canContinue: @escaping @MainActor () -> Bool = { true }, ownsCaptionSelection: () -> Bool = { true },
                 onExpansionUnavailable: () -> Void = {},
                 needsAppRoomExit: Bool = false,
                 leaveAppSpaceAtCommit: (() async -> Bool)? = nil) async -> Bool {
        await present(player: player, information: information, preferredPlaybackRate: preferredPlaybackRate,
                      overlay: overlay, interactiveOverlay: interactiveOverlay, loadedText: request, bitmap: bitmap,
                      canContinue: canContinue, ownsCaptionSelection: ownsCaptionSelection, onExpansionUnavailable: onExpansionUnavailable,
                      needsAppRoomExit: needsAppRoomExit, leaveAppSpaceAtCommit: leaveAppSpaceAtCommit,
                      availabilityScene: scene) { experience in
            experience.configuration.expanded.fallbackPlacement = .over(scene: scene)
        }
    }

    func present(player: AVPlayer, information: NativePlayerInformation, preferredPlaybackRate: Float,
                 overlay: AnyView, interactiveOverlay: Bool, loadedText request: LoadedTextRequest? = nil,
                 bitmap: BitmapRequest? = nil,
                 canContinue: @escaping @MainActor () -> Bool = { true }, ownsCaptionSelection: () -> Bool = { true },
                 onExpansionUnavailable: () -> Void = {},
                 needsAppRoomExit: Bool = false,
                 leaveAppSpaceAtCommit: (() async -> Bool)? = nil,
                 availabilityScene: UIWindowScene? = nil,
                 configurePlacement: (AVExperienceController) -> Void) async -> Bool {
        let targetItem = player.currentItem
        guard await waitForTeardown(timeout: Self.teardownBudget) else { return false }
        guard !Task.isCancelled, canContinue(), !isTransitioning, let controller = playerController,
              controller.player === player, player.currentItem === targetItem else { return false }
        if isPresented { return true }
        let experience = controller.experienceController
        func reportUnavailable(remember: Bool = true) {
            guard !Task.isCancelled, playerController === controller, controller.player === player,
                  player.currentItem === targetItem, experience.experience == .embedded else { return }
            expansionRefusal = remember
                ? ExpansionRefusal(controller: controller, player: player, scene: availabilityScene) : nil
            onExpansionUnavailable()
        }
        if request == nil, bitmap == nil {
            // This attempt is keeping the same item. A documented refusal
            // on the configured scene should never pause, seek or move it.
            // Alternate caption items keep their own post-staging check.
            guard !Task.isCancelled else { return false }
            configurePlacement(experience)
            let isAvailable = expandedIsAvailable(experience)
            guard !Task.isCancelled, canContinue(), !Task.isCancelled, playerController === controller,
                  controller.player === player, player.currentItem === targetItem,
                  experience.experience == .embedded, !isTransitioning else { return false }
            guard isAvailable else {
                reportUnavailable()
                return false
            }
            if hasConfirmedExpansionRefusal(for: player, scene: availabilityScene) { expansionRefusal = nil }
        }
        func canAttachLoadedText(_ request: LoadedTextRequest, at time: CMTime) -> Bool {
            request.ownsPlayer() && request.ownsSelection() && request.matchesIndexedSelection()
                && request.original === player.currentItem && time.isNumeric
                && (request.rendition.preferredLoadedOption != nil
                    || (request.rendition.embedded?.canCopySelection(from: request.original) ?? true))
                && (request.rendition.audio?.canCopySelection(from: request.original) ?? true)
        }
        let requiresLoadedCaption = request?.rendition.preferredLoadedOption != nil || request?.indexedTiming != nil
        let admittedRequest = request.flatMap { canAttachLoadedText($0, at: player.currentTime()) ? $0 : nil }
        // A selected external caption can't use the window overlay in
        // Apple's expanded experience. Don't move the picture without it.
        guard !requiresLoadedCaption || admittedRequest != nil else { return false }
        if let bitmap {
            guard request == nil, bitmap.original === targetItem, bitmap.ownsPlayer(),
                  bitmap.ownsSelection(), player.currentTime().isNumeric else { return false }
        }
        // AVKit can move the existing playing item without rewinding it.
        // Hold the old transport only when preparing a replacement or paused picture.
        var transport = TransportSnapshot(player: player, continueIfPlaying: admittedRequest == nil && bitmap == nil)
        let directCaption = directCaptionHandoff(for: player, playingEntry: transport.rate != 0)
        #if DEBUG && targetEnvironment(simulator)
        if QARuntimeOptions.isEnabled, let item = player.currentItem, let group = captionSelectionGroup, let choice = item.currentMediaSelection.selectedMediaOption(in: group) {
            PlaybackTrace.emit("QA native legible selection entry index=\(group.options.firstIndex(of: choice) ?? -1) options=\(group.options.count) forced=\(choice.hasMediaCharacteristic(.containsOnlyForcedSubtitles)) automatic=\(item.currentMediaSelection.mediaSelectionCriteriaCanBeAppliedAutomatically(to: group))")
        }
        #endif
        if !transport.keepsPlaying { player.pause() }
        isTransitioning = true
        if transport.rate == 0, pausedTransportRefreshItem != nil {
            _ = await refreshPausedTransportBinding(player: player, canContinue: canContinue,
                                                    ownsCaptionSelection: ownsCaptionSelection)
            guard playerController === controller else { return false }
            guard !Task.isCancelled, canContinue(), controller.player === player, player.currentItem === transport.item else {
                isTransitioning = false
                updateCaptionOwnership()
                return false
            }
        }
        if let bitmap {
            let item = bitmap.rendition.item
            if !bitmap.ownsSelection()
                || bitmap.rendition.audio?.copyToAlternate(from: bitmap.original, to: item) == false {
                if bitmap.ownsPlayer(), player.currentItem === bitmap.original { player.rate = transport.rate }
                isTransitioning = false
                updateCaptionOwnership()
                return false
            }
            bitmapRequest = bitmap
            expandedBitmapTrackName = bitmap.name
            let positioned = await positionLoadedTextItem(item, player: player, controller: controller,
                                                          time: transport.time, ownsPlayer: bitmap.ownsPlayer)
            guard playerController === controller, controller.player === player, bitmap.ownsPlayer() else { return false }
            if !positioned || Task.isCancelled || !canContinue() || !bitmap.ownsSelection()
                || bitmap.rendition.audio?.copyToAlternate(from: bitmap.original, to: item) == false {
                let held = transport
                await Task { @MainActor in
                    await restoreBitmapWindow(held, player: player, controller: controller, transferAudio: false)
                }.value
                guard playerController === controller else { return false }
                isTransitioning = false
                updateCaptionOwnership()
                return false
            }
        } else if let request = admittedRequest, canAttachLoadedText(request, at: transport.time),
           request.rendition.audio?.copyToAlternate(from: request.original, to: request.rendition.item) ?? true {
            let item = request.rendition.item
            let initialOption = request.rendition.preferredLoadedOption ?? request.rendition.embedded?.alternateSelection(in: request.original)
            let session = LoadedTextSession(request: request, item: item, initialOption: initialOption, originalSubtitleGroup: captionSelectionGroup,
                originalCaption: directCaptionHandoff(for: player),
                originalLegibleCriteria: player.mediaSelectionCriteria(forMediaCharacteristic: .legible))
            let preselectWhilePaused = item is NativeMediaVODPlayerItem && transport.rate == 0
            loadedText = session
            routesLoadedTextNatively = true
            if preselectWhilePaused {
                // A paused HLS decoder may never request a caption that only
                // becomes selected after its seek and scene move. Establish
                // the legible choice before mounting the alternate item.
                AVPlayerSeekRequest.alignPausedCaptionPreference(in: player,
                    language: initialOption?.extendedLanguageTag)
                item.select(initialOption, in: request.rendition.group)
            }
            let positioned = await positionLoadedTextItem(item, player: player, controller: controller,
                                                         time: transport.time, ownsPlayer: request.ownsPlayer)
            guard playerController === controller, request.ownsPlayer() else { return false }
            let canSelect = request.indexedTiming == nil || initialOption.map {
                PlayerNativeTrackInventory.selectableOptions(for: item, group: request.rendition.group).contains($0)
            } == true
            if !positioned || !canSelect || Task.isCancelled || !canContinue() || !request.ownsSelection() {
                // Recovery is still necessary if the caller cancelled after
                // replacement. Close/source changes invalidate ownership.
                let held = transport
                let restored = await Task { @MainActor in
                    await restoreLoadedTextOriginal(player: player, controller: controller, at: held.time)
                }.value
                guard request.ownsPlayer(), playerController === controller, controller.player === player else { return false }
                if restored { player.rate = held.rate }
                // An optional track menu must not strand this movie. Only
                // offer the original once its exact position is recovered;
                // a selected import or a retired request still stops here.
                guard !positioned, !requiresLoadedCaption, restored,
                      !Task.isCancelled, canContinue(), request.ownsSelection(), ownsCaptionSelection(),
                      player.currentItem === held.item, loadedText == nil else {
                    isTransitioning = false
                    updateCaptionOwnership()
                    return false
                }
                transport = TransportSnapshot(item: held.item, time: held.time, rate: held.rate,
                    playingSince: held.rate > 0 ? ProcessInfo.processInfo.systemUptime : nil)
                PlaybackTrace.emit("native Apple player moving original after optional subtitle item failed")
            } else if preselectWhilePaused {
                loadedTextInitialPausedTime = player.currentTime().seconds
                if item.currentMediaSelection.selectedMediaOption(in: request.rendition.group) != initialOption {
                    item.select(initialOption, in: request.rendition.group)
                }
            } else {
                // A playing cue selected on both sides of the move can double.
                item.select(nil, in: request.rendition.group)
            }
        } else if requiresLoadedCaption {
            // A paused renderer refresh can retire the selection after the
            // initial check. Keep the same item, clock and transport intent.
            if !transport.keepsPlaying { player.rate = transport.rate }
            isTransitioning = false
            updateCaptionOwnership()
            return false
        }
        let transitionTransport = TransportSnapshot(item: player.currentItem, time: transport.time, rate: transport.rate)
        configurePlacement(experience)
        if let leaveAppSpaceAtCommit {
            var availabilityRefused = false
            let admitted = await PlayerAppleTheaterPreflight.admitExpandedTransition(isCurrent: {
                playerController === controller && controller.player === player && isTransitioning
                    && experience.experience == .embedded
                    && player.currentItem === transitionTransport.item && canContinue()
            }, canLeaveForExpansion: {
                // The fallback scene is configured. Don’t dismiss a VPStudio
                // room just to see whether the system might allow Expanded.
                guard !needsAppRoomExit || expandedIsAvailable(experience) else {
                    availabilityRefused = true
                    return false
                }
                return true
            }, leaveAppSpace: leaveAppSpaceAtCommit)
            guard playerController === controller, controller.player === player else { return false }
            if !admitted {
                if player.currentItem === transitionTransport.item, controller.experienceController.experience == .embedded {
                    // Caption staging may already have replaced the item.
                    // Undo only this failed attempt, even after cancellation.
                    let original = transport
                    await Task { @MainActor in
                        await recoverCancelledExpansion(result: .reversed(reason: .transitionCancelled),
                            player: player, controller: controller, original: original, expanded: transitionTransport)
                    }.value
                } else if isTransitioning {
                    isTransitioning = false
                    isPresented = controller.experienceController.experience == .expanded
                    controller.showsPlaybackControls = isPresented
                    updateCaptionSurface(for: controller)
                    refreshContextualActions()
                    updateCaptionOwnership()
                }
                if availabilityRefused, canContinue() { reportUnavailable(remember: !expandedIsAvailable(experience)) }
                return false
            }
        }
        player.defaultRate = PlayerViewStatePolicy.playbackStartRate(preferredPlaybackRate)
        controller.showsPlaybackControls = true
        captionRelay?.renderInApp(false)
        configureCaptionSize(for: player.currentItem)
        refreshContextualActions()
        itemInformation.update(information, player: player)
        updateOverlay(overlay, interactive: interactiveOverlay)
        let result = await requestExpandedExperience(controller, canStart: canContinue) ?? .reversed(reason: .transitionCancelled)
        guard playerController === controller else { return false }
        if Task.isCancelled || !canContinue() {
            await Task { @MainActor in
                await recoverCancelledExpansion(result: result, player: player, controller: controller,
                                                original: transport, expanded: transitionTransport)
            }.value
            return false
        }
        updateCaptionSurface(for: controller)
        if let loadedText {
            if experience.experience == .expanded, player.currentItem === loadedText.item {
                restoreInitialExpandedCaption(loadedText)
                if loadedText.request.indexedTiming != nil, observedLoadedTextOption != loadedText.initialOption {
                    await recoverCancelledExpansion(result: result, player: player, controller: controller,
                                                    original: transport, expanded: transitionTransport)
                    return false
                }
            } else {
                await restoreLoadedTextOriginal(player: player, controller: controller, at: transport.time)
            }
        }
        if bitmapRequest != nil, experience.experience != .expanded {
            await restoreBitmapWindow(transport, player: player, controller: controller, transferAudio: false)
        }
        let restored = player.currentItem === transport.item ? transport : transitionTransport
        if bitmap == nil || experience.experience == .expanded {
            await restoreTransport(restored, player: player, controller: controller)
        }
        guard playerController === controller else { return false }
        if !Task.isCancelled, canContinue(), restored.rate == 0, let loadedText {
            await refreshPausedEntryCaption(loadedText, player: player, controller: controller, at: restored.time,
                                            ownsExpansion: canContinue)
        }
        guard playerController === controller else { return false }
        if Task.isCancelled || !canContinue() {
            await Task { @MainActor in
                await recoverCancelledExpansion(result: result, player: player, controller: controller,
                                                original: transport, expanded: transitionTransport)
            }.value
            return false
        }
        if loadedText == nil, controller.player === player, ownsCaptionSelection(),
           experience.experience == .expanded, directCaption?.restore(in: player) == true {
            PlaybackTrace.emit("native Apple player restored explicit entry caption selection")
        }
        isTransitioning = false
        isPresented = experience.experience == .expanded
        if result == .completed, isPresented, restored.rate > 0, let session = expandedCaptionSession,
           session.item.asset is AVComposition, session.initialOption != nil {
            let clock = player.currentTime().seconds
            if clock.isFinite {
                playingLoadedCaptionEntry = (session.menuID, clock, .now.advanced(by: .seconds(2)))
            }
        }
        controller.showsPlaybackControls = isPresented
        refreshContextualActions()
        updateCaptionOwnership()
        PlaybackTrace.emit("native Apple player expansion result=\(String(describing: result)) expanded=\(isPresented)")
        if isPresented {
            expansionRefusal = nil
        } else if result == .reversed(reason: .invalidExperience) {
            // Report the refusal, but keep no retry status if availability
            // already recovered while the windowing system was settling.
            reportUnavailable(remember: !expandedIsAvailable(experience))
        }
        return result == .completed && isPresented
    }

    private func recoverCancelledExpansion(result: ExperienceResult, player: AVPlayer, controller: AVPlayerViewController,
                                           original: TransportSnapshot, expanded: TransportSnapshot) async {
        func ownsController() -> Bool {
            playerController === controller && controller.player === player
        }
        guard ownsController() else { return }
        let experience = controller.experienceController
        if result == .completed || experience.experience != .embedded {
            _ = await requestEmbeddedExperience(controller)
        }
        guard ownsController() else { return }
        updateCaptionSurface(for: controller)
        if let loadedText, player.currentItem === loadedText.item {
            if experience.experience == .embedded {
                await restoreLoadedTextOriginal(player: player, controller: controller, at: original.time)
            } else {
                restoreInitialExpandedCaption(loadedText)
            }
        }
        if bitmapRequest != nil, experience.experience == .embedded {
            await restoreBitmapWindow(original, player: player, controller: controller, transferAudio: false)
            guard ownsController() else { return }
            isTransitioning = false
            isPresented = false
            controller.showsPlaybackControls = false
            refreshContextualActions()
            updateCaptionOwnership()
            return
        }
        guard ownsController() else { return }
        let snapshot = player.currentItem === original.item ? original : expanded
        await restoreTransport(snapshot, player: player, controller: controller)
        guard ownsController() else { return }
        isTransitioning = false
        isPresented = experience.experience == .expanded
        controller.showsPlaybackControls = isPresented
        refreshContextualActions()
        updateCaptionOwnership()
    }

    private func restoreInitialExpandedCaption(_ session: LoadedTextSession) {
        let group = session.request.rendition.group
        if session.item.currentMediaSelection.selectedMediaOption(in: group) != session.initialOption {
            session.item.select(session.initialOption, in: group)
        }
        observedLoadedTextOption = session.item.currentMediaSelection.selectedMediaOption(in: group)
        PlaybackTrace.emit("native loaded text selected in Expanded")
    }

    func refreshPlayingLoadedCaptionEntryIfNeeded(for player: AVPlayer) {
        guard let entry = playingLoadedCaptionEntry else { return }
        guard ContinuousClock.now < entry.deadline, playerController?.player === player,
              let session = expandedCaptionSession, session.menuID == entry.menu,
              session.request.ownsSelection(), let option = session.initialOption,
              player.rate.isFinite, player.rate > 0 else {
            playingLoadedCaptionEntry = nil
            return
        }
        let selection = session.item.currentMediaSelection
        let group = session.request.rendition.group
        guard group.allowsEmptySelection, selection.selectedMediaOption(in: group) == option,
              !selection.mediaSelectionCriteriaCanBeAppliedAutomatically(to: group) else {
            playingLoadedCaptionEntry = nil
            return
        }
        guard player.timeControlStatus == .playing,
              player.currentTime().seconds - entry.time >= 0.10 else { return }
        // The first native cue can be lost while AVKit moves to Expanded.
        // Re-announce the exact explicit choice once the same item advances;
        // do not seek, swap the item, or start playback to recover a cue.
        playingLoadedCaptionEntry = nil
        session.item.select(nil, in: group)
        session.item.select(option, in: group)
        PlaybackTrace.emit("native composed caption refreshed after playing entry")
    }

    private func refreshPausedEntryCaption(_ session: LoadedTextSession, player: AVPlayer,
                                           controller: AVPlayerViewController, at expectedTime: CMTime,
                                           ownsExpansion: @escaping @MainActor () -> Bool) async {
        @MainActor func ownsPausedEntry() -> Bool {
            !Task.isCancelled && ownsExpansion() && playerController === controller && controller.player === player
                && controller.experienceController.experience == .expanded && isTransitioning
                && loadedText?.menuID == session.menuID && player.currentItem === session.item
                && session.request.ownsPlayer() && session.request.ownsSelection() && player.rate == 0
        }
        let group = session.request.rendition.group
        let clock = player.currentTime()
        guard ownsPausedEntry(), session.item is NativeMediaVODPlayerItem,
              session.item.status == .readyToPlay, let initialOption = session.initialOption,
              session.item.currentMediaSelection.selectedMediaOption(in: group) == initialOption,
              AVPlayerSeekRequest.acceptsLanding(actual: clock.seconds, target: expectedTime.seconds) else { return }
        // A selected cue may stay blank after AVKit moves its paused surface.
        // Refresh the same item at the held clock, without Play or reselection
        // by language. Off and playing entries do not rebuild the renderer.
        preserveExplicitLoadedTextSelectionDuringRefresh(player)
        let choice = LoadedTextChoice(item: session.item, group: group, option: initialOption).reselect()
        let request = AVPlayerSeekRequest(player: player, at: clock, refreshesPausedRendering: true,
                                          detachedCaptionChoice: choice, ownsPausedRendererRefresh: ownsPausedEntry)
        let outcome = await request.wait(timeout: .seconds(2), isCurrent: { @MainActor in ownsPausedEntry() })
        guard !Task.isCancelled, ownsPausedEntry() else { return }
        if outcome == .completed { loadedTextInitialPausedTime = player.currentTime().seconds }
        PlaybackTrace.emit("native paused entry caption refresh outcome=\(outcome.rawValue)")
    }

    func requestExpandedExperience(_ controller: AVPlayerViewController,
                                   canStart: @escaping @MainActor () -> Bool = { true }) async -> ExperienceResult? {
        guard !Task.isCancelled, teardownTask == nil, playerController === controller,
              let player = controller.player, expansionTask == nil else { return nil }
        let item = player.currentItem
        let transition = transitionExperience
        let isAvailable = expandedIsAvailable
        let mayDispatch = OSAllocatedUnfairLock(initialState: true)
        return await withTaskCancellationHandler {
            let request = Task { @MainActor [weak self] () -> ExperienceResult? in
                guard self?.playerController === controller, canStart(),
                      self?.playerController === controller, self?.teardownTask == nil,
                      controller.player === player, player.currentItem === item,
                      mayDispatch.withLock({ allowed in
                          let admitted = allowed
                          allowed = false
                          return admitted
                      }) else { return nil }
                let experience = controller.experienceController
                // The framework can remove Expanded while an app-owned room
                // is closing. Check the configured, current controller at dispatch.
                guard isAvailable(experience) else {
                    PlaybackTrace.emit("native Apple player skipped expansion; experience unavailable")
                    return .reversed(reason: .invalidExperience)
                }
                return await transition(experience, .expanded)
            }
            // After dispatch, keep owning the AVKit request until its real
            // completion. Cancellation only closes the gate before dispatch;
            // it cannot be used as proof that an issued transition stopped.
            expansionTask = request
            let result = await request.value
            guard playerController === controller else { return nil }
            expansionTask = nil
            return result
        } onCancel: {
            mayDispatch.withLock { $0 = false }
        }
    }

    func updateSkipAction(_ marker: PlayerSkipMarkerPolicy.Marker?, onSkip: @escaping (PlayerSkipMarkerPolicy.Marker) -> Void) {
        contextualActions.updateSkip(marker, onSkip: onSkip)
    }

    func updateNextEpisodeAction(_ state: PlayerNextEpisodeActionState?, onPlay: @escaping () -> Void,
                                 onCancel: @escaping () -> Void, onChooseSources: @escaping () -> Void,
                                 onBrowseDownloads: @escaping () -> Void,
                                 onChooseDownloadVersion: @escaping (PlayerSessionRequest.NextEpisodeCandidate) -> Void) {
        contextualActions.updateNext(state, onPlay: onPlay, onCancel: onCancel,
            onChooseSources: onChooseSources, onBrowseDownloads: onBrowseDownloads,
            onChooseDownloadVersion: onChooseDownloadVersion)
    }

    private func refreshContextualActions() {
        guard let playerController else { return }
        contextualActions.bind(to: playerController, isActive: isPresented && !isTransitioning)
    }

    func updateOverlay(_ content: AnyView, interactive: Bool) {
        overlayView?.configuration = UIHostingConfiguration { content }.margins(.all, 0)
        overlayView?.isUserInteractionEnabled = interactive
    }

    func replacePlayerIfPresented(_ player: AVPlayer, information: NativePlayerInformation, preferredPlaybackRate: Float) {
        guard isPresented, let controller = playerController else { return }
        if bindPlayerIfNeeded(player, to: controller, preferredPlaybackRate: preferredPlaybackRate) {
            configureEmbeddedCaptions(for: player.currentItem)
        }
        itemInformation.update(information, player: player)
        refreshContextualActions()
    }

    @discardableResult
    private func bindPlayerIfNeeded(_ player: AVPlayer, to controller: AVPlayerViewController,
                                    preferredPlaybackRate: Float) -> Bool {
        // The representable can bind the replacement before this onChange
        // arrives. Do not rebind the same player or erase its ready subtitle
        // group: that needlessly rebuilds AVKit's active legible graph.
        guard controller.player !== player else { return false }
        pausedTransportRefreshItem = nil
        pausedBindingRefreshID = nil
        clearLoadedTextSession()
        clearBitmapSession()
        transportRestoreID = nil
        captionSelectionGroup = nil
        captionSelectionItem = nil
        // The new graph starts directly in Expanded. Do not install the
        // embedded window's legible outputs into AVKit's active renderer.
        deferredExpandedCaptionItem = isPresented ? player.currentItem : nil
        player.defaultRate = PlayerViewStatePolicy.playbackStartRate(preferredPlaybackRate)
        // Reuse the controller, but don't carry the prior title's 2D choice.
        if nativeDepthSource !== player.currentItem { clearVideoDepth() }
        if controller.requiresMonoscopicViewingMode { controller.requiresMonoscopicViewingMode = false }
        // Attach AVKit with the destination's style in place. Applying the
        // windowed WebVTT mask after binding lets AVKit start with the default
        // caption backdrop, even though the app is about to render that cue.
        configureCaptionSize(for: player.currentItem)
        controller.player = player
        applyVideoDepth(to: controller)
        return true
    }

    /// Retry / next-episode preparation retains the native experience, but must release its old item.
    func detachPlayerForStreamTransition() {
        pausedTransportRefreshItem = nil
        pausedBindingRefreshID = nil
        deferredExpandedCaptionItem = nil
        clearVideoDepth()
        clearLoadedTextSession()
        clearBitmapSession()
        itemInformation.reset()
        transportRestoreID = nil
        contextualActions.reset()
        episodeRestartAction.reset()
        pendingCaptionRenderingResetItem = nil
        pendingExpandedCaptionRefreshItem = nil
        pendingReturnedAuthoredCaptionItem = nil
        pausedAuthoredCaptionReturnItem = nil
        resetIndexedSubtitleTiming()
        captionRelay?.detach()
        captionRelay = nil
        captionSourceObservation = nil
        captionSelectionGroup = nil
        captionSelectionItem = nil
        playerController?.player = nil
        if let controller = playerController { applyVideoDepth(to: controller) }
    }

    func dismiss() async {
        if let collapseTask { return await collapseTask.value }
        guard !isTransitioning, let controller = playerController else { return }
        let player = controller.player
        let transport = player.map { TransportSnapshot(player: $0, continueIfPlaying: loadedText == nil && bitmapRequest == nil) }
        if transport?.keepsPlaying != true { player?.pause() }
        let loadedSelection = clearLoadedTextSelectionForCollapse()
        isTransitioning = true
        configureCaptionSize(for: player?.currentItem)
        refreshContextualActions()
        // Coalesce the entire return, not just AVKit's scene request. The
        // first caller owns the transport and subtitle choices until the
        // original item is positioned and the window is usable again.
        let collapse = Task { @MainActor [weak self] in
            guard let self, self.playerController === controller else { return }
            defer { if self.playerController === controller { self.collapseTask = nil } }
            await self.finishAppCollapse(controller: controller, player: player, transport: transport,
                                         loadedSelection: loadedSelection)
        }
        collapseTask = collapse
        await collapse.value
    }

    private func finishAppCollapse(controller: AVPlayerViewController, player: AVPlayer?,
                                   transport: TransportSnapshot?, loadedSelection: LoadedTextSelection?) async {
        let result = await requestEmbeddedExperience(controller)
        guard playerController === controller else { return }
        updateCaptionSurface(for: controller)
        if let player, let transport {
            await finishCollapseTransport(transport, player: player, controller: controller, loadedSelection: loadedSelection)
        }
        await finishReturnPresentation(controller: controller, player: player, transport: transport)
        guard playerController === controller else { return }
        PlaybackTrace.emit("native Apple player return result=\(String(describing: result)) expanded=\(isPresented)")
    }

    private func finishReturnPresentation(controller: AVPlayerViewController, player: AVPlayer?,
                                          transport: TransportSnapshot?) async {
        guard playerController === controller else { return }
        isPresented = controller.experienceController.experience == .expanded
        let returnedItem = pausedAuthoredCaptionReturnItem
        pausedAuthoredCaptionReturnItem = nil
        if !isPresented, controller.experienceController.experience == .embedded,
           let player, let item = returnedItem, transport?.item === item, transport?.rate == 0,
           controller.player === player, player.currentItem === item,
           player.rate == 0, player.timeControlStatus == .paused, item.status == .readyToPlay,
           usesAuthoredCaptions, let captionRelay, captionRelay.item === item,
           captionSelectionItem === item, let group = captionSelectionGroup,
           item.currentMediaSelection.selectedMediaOption(in: group) != nil {
            // The expanded view can retain an empty caption plate even after
            // its text output is suppressed. Reattach only the presentation;
            // keep the paused item, authored captions, and media clock.
            captionRelay.renderInApp(true)
            pausedTransportRefreshItem = item
            let before = player.currentTime()
            let rebound = await refreshPausedTransportBinding(player: player, canContinue: {
                self.isTransitioning && controller.experienceController.experience == .embedded
            }, ownsCaptionSelection: {
                self.captionSelectionItem === item && self.captionSelectionGroup === group
            }, completesEmbeddedReturn: true)
            if QARuntimeOptions.isEnabled {
                let sameItem = playerController === controller && controller.player === player && player.currentItem === item
                let sameFrameClock = NativeEmbeddedCaptionPolicy.isSamePausedBindingTime(player.currentTime(), as: before)
                PlaybackTrace.emit("QA paused return controller rebind done=\(rebound) sameItem=\(sameItem) atHeldTime=\(sameFrameClock) rate=\(player.rate)")
            }
        }
        guard playerController === controller else { return }
        isTransitioning = false
        isPresented = controller.experienceController.experience == .expanded
        controller.showsPlaybackControls = isPresented
        refreshContextualActions()
        updateCaptionOwnership()
    }

    private func requestEmbeddedExperience(_ controller: AVPlayerViewController) async -> ExperienceResult {
        if let returnTask { return await returnTask.value }
        let transition = transitionExperience
        let request = Task { @MainActor in await transition(controller.experienceController, .embedded) }
        returnTask = request
        let result = await request.value
        if playerController === controller { returnTask = nil }
        return result
    }

    struct TransportSnapshot {
        let item: AVPlayerItem?
        let time: CMTime
        let rate: Float
        private let playingSince: TimeInterval?

        var keepsPlaying: Bool { playingSince != nil }

        init(player: AVPlayer, continueIfPlaying: Bool = false) {
            let item = player.currentItem
            let time = player.currentTime()
            let rate = player.rate
            let continues = continueIfPlaying && item?.status == .readyToPlay
                && time.seconds.isFinite && time.seconds >= 0 && rate.isFinite && rate > 0
                && player.timeControlStatus == .playing
            self.init(item: item, time: time, rate: rate,
                      playingSince: continues ? ProcessInfo.processInfo.systemUptime : nil)
        }

        init(item: AVPlayerItem?, time: CMTime, rate: Float, playingSince: TimeInterval? = nil) {
            self.item = item
            self.time = time
            self.rate = rate
            self.playingSince = playingSince
        }

        func needsPositionRecovery(actual: TimeInterval, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
            let start = time.seconds
            guard start.isFinite, start >= 0 else { return false }
            guard actual.isFinite, actual >= 0 else { return true }
            guard let playingSince else { return abs(actual - start) > 0.15 }
            // A same-item transition may stall, but healthy time is monotonic
            // and cannot advance much faster than the intended playback rate.
            let possibleAdvance = max(0, now - playingSince) * Double(rate)
            return actual < start - 0.15 || actual > start + possibleAdvance + 0.35
        }
    }

    private func positionLoadedTextItem(_ item: AVPlayerItem, player: AVPlayer, controller: AVPlayerViewController,
                                        time: CMTime, ownsPlayer: @escaping @MainActor () -> Bool) async -> Bool {
        guard ownsPlayer(), playerController === controller, controller.player === player else { return false }
        loadedTextSwapTime = time.seconds
        defer { if playerController === controller { loadedTextSwapTime = nil } }
        captionSelectionGroup = nil
        captionSelectionItem = nil
        configureEmbeddedCaptions(for: nil)
        // The alternate contains the same source clock and video, not a new
        // episode. Keep its forward endpoint in sync before the swap starts.
        item.forwardPlaybackEndTime = player.currentItem?.forwardPlaybackEndTime ?? .invalid
        player.replaceCurrentItem(with: item)
        let timeout: Duration = item is NativeMediaVODPlayerItem ? .seconds(8) : .seconds(4)
        @MainActor func ownsItem() -> Bool {
            playerController === controller && controller.player === player
                && player.currentItem === item && ownsPlayer()
        }
        guard await recoverTransitionClock(time, on: player, timeout: timeout, waitingFor: item,
                                           isCurrent: { @MainActor in ownsItem() }),
              ownsItem(), item.status == .readyToPlay else {
            if ownsItem() { item.cancelPendingSeeks() }
            return false
        }
        return true
    }

    private func clearLoadedTextSelectionForCollapse() -> LoadedTextSelection? {
        guard let loadedText, playerController?.player?.currentItem === loadedText.item else { return nil }
        let group = loadedText.request.rendition.group
        let selection = loadedText.item.currentMediaSelection.selectedMediaOption(in: group)
        loadedText.item.select(nil, in: group)
        return selection.map(LoadedTextSelection.selected) ?? .off
    }

    private func finishCollapseTransport(_ transport: TransportSnapshot, player: AVPlayer, controller: AVPlayerViewController,
                                          loadedSelection: LoadedTextSelection?) async {
        if let bitmapRequest, player.currentItem === bitmapRequest.rendition.item,
           controller.experienceController.experience == .embedded {
            await restoreBitmapWindow(transport, player: player, controller: controller, transferAudio: true)
            return
        }
        if let loadedSelection, let loadedText, player.currentItem === loadedText.item {
            let rendition = loadedText.request.rendition
            if controller.experienceController.experience == .expanded {
                if case .selected(let option) = loadedSelection {
                    loadedText.item.select(option, in: rendition.group)
                }
            } else {
                let audioOption = rendition.audio.flatMap { audio in
                    loadedText.item.currentMediaSelection.selectedMediaOption(in: audio.alternateGroup)
                        .flatMap(audio.original(for:))
                }
                await restoreLoadedTextOriginal(player: player, controller: controller, at: transport.time)
                guard loadedText.request.ownsPlayer(), playerController === controller else { return }
                if let audioOption, let sourceGroup = rendition.audio?.originalGroup,
                   loadedText.request.original.currentMediaSelection.selectedMediaOption(in: sourceGroup) != audioOption {
                    loadedText.request.selectAudioInWindow(audioOption)
                }
                switch loadedSelection {
                case .off:
                    if loadedText.initialOption != nil { loadedText.request.selectSubtitleInWindow(nil) }
                case .selected(let option):
                    if let id = rendition.loadedID(for: option), option != loadedText.initialOption {
                        loadedText.request.selectLoadedInWindow(id)
                    } else if let source = rendition.embedded?.original(for: option), option != loadedText.initialOption {
                        loadedText.request.selectSubtitleInWindow(source)
                    }
                }
                let restored = TransportSnapshot(item: loadedText.request.original, time: transport.time, rate: transport.rate)
                await restoreTransport(restored, player: player, controller: controller)
                return
            }
        }
        await restoreTransport(transport, player: player, controller: controller)
    }

    private func restoreBitmapWindow(_ transport: TransportSnapshot, player: AVPlayer, controller: AVPlayerViewController,
                                     transferAudio: Bool) async {
        guard let request = bitmapRequest, player.currentItem === request.rendition.item, request.ownsPlayer() else { return }
        let original = request.original
        let mappedChoice = transferAudio ? request.rendition.audio.flatMap { audio in
            request.rendition.item.currentMediaSelection.selectedMediaOption(in: audio.alternateGroup)
                .flatMap(audio.original(for:))
        } : nil
        let positioned = await positionLoadedTextItem(original, player: player, controller: controller,
                                                      time: transport.time, ownsPlayer: request.ownsPlayer)
        guard playerController === controller, controller.player === player, player.currentItem === original,
              bitmapRequest?.rendition.item === request.rendition.item, request.ownsPlayer() else { return }
        clearBitmapSession()
        if let mappedChoice { request.selectAudioInWindow(mappedChoice) }
        configureEmbeddedCaptions(for: original)
        if positioned {
            let restored = TransportSnapshot(item: original, time: transport.time, rate: transport.rate)
            await restoreTransport(restored, player: player, controller: controller)
        } else {
            request.didFailReturn()
        }
        PlaybackTrace.emit("native bitmap rendition restored original positioned=\(positioned) time=\(player.currentTime().seconds) rate=\(player.rate)")
    }

    private func clearBitmapSession() {
        bitmapRequest = nil
        expandedBitmapTrackName = nil
    }

    @discardableResult
    private func restoreLoadedTextOriginal(player: AVPlayer, controller: AVPlayerViewController, at time: CMTime) async -> Bool {
        guard let loadedText, player.currentItem === loadedText.item, loadedText.request.ownsPlayer() else { return false }
        let original = loadedText.request.original
        restoreLoadedTextAutomaticSelection()
        if loadedText.item is NativeMediaVODPlayerItem {
            player.setMediaSelectionCriteria(loadedText.originalLegibleCriteria, forMediaCharacteristic: .legible)
        }
        let positioned = await positionLoadedTextItem(original, player: player, controller: controller,
                                                     time: time, ownsPlayer: loadedText.request.ownsPlayer)
        guard loadedText.request.ownsPlayer(), playerController === controller,
              controller.player === player, player.currentItem === original,
              self.loadedText?.menuID == loadedText.menuID else { return false }
        // Reattaching the original HLS item can replace its manual choice
        // with automatic Off. Restore the exact original option (or explicit
        // Off), not the alternate's language criteria or a retired choice.
        if loadedText.request.ownsSelection() {
            loadedText.originalCaption?.restore(in: player, ownsSelectionChange: true)
        }
        captionSelectionGroup = loadedText.originalSubtitleGroup
        captionSelectionItem = original
        clearLoadedTextSession()
        configureEmbeddedCaptions(for: original)
        PlaybackTrace.emit("native loaded text restored window positioned=\(positioned) time=\(player.currentTime().seconds)")
        return positioned
    }

    private func clearLoadedTextSession() {
        restoreLoadedTextAutomaticSelection()
        loadedText = nil
        playingLoadedCaptionEntry = nil
        loadedTextInitialPausedTime = nil
        observedLoadedTextOption = nil
        routesLoadedTextNatively = false
        loadedTextSwapTime = nil
    }

    private func restoreLoadedTextAutomaticSelection() {
        if let previous = loadedTextOriginalAutomaticSelection {
            playerController?.player?.appliesMediaSelectionCriteriaAutomatically = previous
            loadedTextOriginalAutomaticSelection = nil
        }
    }

    func preserveExplicitLoadedTextSelectionDuringRefresh(_ player: AVPlayer) {
        guard playerController?.player === player, let item = loadedText?.item,
              player.currentItem === item, item is NativeMediaVODPlayerItem else { return }
        if loadedTextOriginalAutomaticSelection == nil {
            loadedTextOriginalAutomaticSelection = player.appliesMediaSelectionCriteriaAutomatically
            // A loaded track is a manual choice, sometimes with the same
            // language as another entry. Reattaching a ready HLS item with
            // automatic selection enabled can silently pick Off instead.
            player.appliesMediaSelectionCriteriaAutomatically = false
        }
    }

    func detachedExpandedCaptionChoiceForSeek(in player: AVPlayer) -> AVPlayerSeekRequest.CaptionSelectionUpdate? {
        guard let session = expandedCaptionSession, playerController?.player === player,
              session.item is NativeMediaVODPlayerItem, session.item.status == .readyToPlay,
              player.rate == 0 else { return nil }
        let group = session.request.rendition.group
        let selection = session.item.currentMediaSelection
        guard !selection.mediaSelectionCriteriaCanBeAppliedAutomatically(to: group),
              let option = selection.selectedMediaOption(in: group) else { return nil }
        // The loaded copy and an authored track can have the same language.
        // A paused Skip/scrub must reattach the specific current option.
        preserveExplicitLoadedTextSelectionDuringRefresh(player)
        return LoadedTextChoice(item: session.item, group: group, option: option).reselect()
    }

    func loadedTextGroup(for item: AVPlayerItem?) -> AVMediaSelectionGroup? {
        guard let loadedText, loadedText.item === item else { return nil }
        return loadedText.request.rendition.group
    }

    func changedExpandedHLSSubtitle(for item: AVPlayerItem) -> LoadedTextChoice? {
        guard let loadedText = expandedCaptionSession, loadedText.item === item else { return nil }
        let group = loadedText.request.rendition.group
        let option = item.currentMediaSelection.selectedMediaOption(in: group)
        // The notification also covers audio and internal selection refreshes.
        guard option != observedLoadedTextOption else { return nil }
        observedLoadedTextOption = option
        playingLoadedCaptionEntry = nil
        expandedCaptionSelectionVersion &+= 1
        guard item is NativeMediaVODPlayerItem else { return nil }
        return .init(item: item, group: group, option: option)
    }

    func isLoadedTextSetupTimeJump(in player: AVPlayer) -> Bool {
        guard let loadedText, loadedText.item === player.currentItem, let time = loadedTextInitialPausedTime else { return false }
        let match = AVPlayerSeekRequest.acceptsLanding(actual: player.currentTime().seconds, target: time)
        if !match { loadedTextInitialPausedTime = nil }
        return match
    }

    func recordPausedRendererReset(for player: AVPlayer, restoring caption: DirectCaptionHandoff? = nil) {
        guard !isPresented, !isTransitioning, playerController?.player === player,
              player.rate == 0, player.timeControlStatus == .paused else { return }
        if caption?.restore(in: player, ownsSelectionChange: true) == true {
            PlaybackTrace.emit("native Apple player restored explicit caption after paused renderer reset")
        }
        pausedTransportRefreshItem = player.currentItem
    }

    @discardableResult
    func refreshPausedTransportBinding(player: AVPlayer, canContinue: () -> Bool = { true },
                                       ownsCaptionSelection: () -> Bool = { true },
                                       completesEmbeddedReturn: Bool = false) async -> Bool {
        guard !Task.isCancelled, canContinue(), !isPresented, pausedBindingRefreshID == nil, let controller = playerController,
              controller.player === player, let item = player.currentItem, pausedTransportRefreshItem === item,
              player.rate == 0, player.timeControlStatus == .paused else { return false }
        // A paused renderer reset can leave AVKit retaining its earlier Play
        // intent. Only rebind for that same item. Rebinding an ordinary paused
        // player can asynchronously clear its selected captions.
        pausedTransportRefreshItem = nil
        let refreshID = UUID()
        pausedBindingRefreshID = refreshID
        defer { if pausedBindingRefreshID == refreshID { pausedBindingRefreshID = nil } }
        let caption = directCaptionHandoff(for: player)
        let heldTime = player.currentTime()
        controller.showsPlaybackControls = false
        controller.player = nil
        player.pause()
        controller.player = player
        PlaybackTrace.emit("native Apple player paused binding refreshed")
        guard let caption else { return true }
        @MainActor func ownsHeldBinding() -> Bool {
            let currentTime = player.currentTime()
            let atHeldTime = completesEmbeddedReturn
                ? NativeEmbeddedCaptionPolicy.isSamePausedBindingTime(currentTime, as: heldTime)
                : currentTime == heldTime
            return !Task.isCancelled && canContinue() && ownsCaptionSelection() && pausedBindingRefreshID == refreshID
                && !isPresented && !controller.showsPlaybackControls
                && playerController === controller && controller.player === player && player.currentItem === item
                && player.rate == 0 && player.timeControlStatus == .paused && atHeldTime
        }
        // AVKit can acknowledge the reset on a later turn than the setter.
        // Restore once on observed drift, before allowing native controls.
        // Ordinary expanded playback never waits here.
        let deadline = ContinuousClock.now + .milliseconds(150)
        while ownsHeldBinding(), item.currentMediaSelection.selectedMediaOption(in: caption.group) == caption.option {
            let remaining = ContinuousClock.now.duration(to: deadline)
            guard remaining > .zero else { break }
            do { try await Task.sleep(for: min(.milliseconds(10), remaining)) }
            catch { return true }
        }
        if ownsHeldBinding(),
           !completesEmbeddedReturn || item.currentMediaSelection.selectedMediaOption(in: caption.group) != caption.option,
           caption.restore(in: player, ownsSelectionChange: true) {
            PlaybackTrace.emit("native Apple player restored explicit paused rebind caption selection")
        }
        return true
    }

    private func recoverTransitionClock(_ time: CMTime, on player: AVPlayer, timeout: Duration,
                                        waitingFor item: AVPlayerItem? = nil,
                                        isCurrent: @escaping @MainActor @Sendable () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + max(.zero, timeout)
        for attempt in 0..<2 {
            guard !Task.isCancelled, isCurrent(), ContinuousClock.now < deadline else { return false }
            if let item, item.status == .failed || item.error != nil { return false }
            let primesItem = attempt == 0 && item?.status == .unknown
            let request = AVPlayerSeekRequest(player: player, at: time, refreshesPausedRendering: false)
            let outcome = await request.wait(until: deadline, isCurrent: isCurrent)
            guard !Task.isCancelled, isCurrent() else { return false }
            guard outcome == .completed || (primesItem && outcome == .interrupted) else {
                PlaybackTrace.emit("native Apple player transport recovery outcome=\(outcome.rawValue)")
                return false
            }
            if let item {
                // The initial seek can be needed to start loading a paused
                // alternate. Its early acknowledgement is not readiness, and
                // the playlist's startup seek can interrupt that first seek.
                while item.status != .readyToPlay {
                    let remaining = ContinuousClock.now.duration(to: deadline)
                    guard !Task.isCancelled, isCurrent(), item.status != .failed, item.error == nil,
                          remaining > .zero else { return false }
                    do { try await Task.sleep(for: min(.milliseconds(20), remaining)) }
                    catch { return false }
                }
            }
            guard !Task.isCancelled, isCurrent() else { return false }
            if outcome == .completed,
               AVPlayerSeekRequest.acceptsLanding(actual: player.currentTime().seconds, target: time.seconds) {
                return true
            }
            // A completed zero-tolerance seek can still report a stale item
            // clock during a renderer move. Retry once within the original
            // wait budget; never resume from an unverified position.
        }
        PlaybackTrace.emit("native Apple player transport recovery landing mismatch")
        return false
    }

    func restoreTransport(_ snapshot: TransportSnapshot, player: AVPlayer, controller: AVPlayerViewController,
                          seekTimeout: Duration = .seconds(35)) async {
        guard !Task.isCancelled, playerController === controller,
              controller.player === player, player.currentItem === snapshot.item else { return }
        let requestID = UUID()
        transportRestoreID = requestID
        defer { if transportRestoreID == requestID { transportRestoreID = nil } }
        @MainActor func ownsRestore() -> Bool {
            transportRestoreID == requestID && playerController === controller
                && controller.player === player && player.currentItem === snapshot.item
        }
        if snapshot.needsPositionRecovery(actual: player.currentTime().seconds) {
            if player.rate != 0 { player.rate = 0 }
            guard await recoverTransitionClock(snapshot.time, on: player, timeout: seekTimeout,
                                               isCurrent: { @MainActor in ownsRestore() }) else { return }
        }
        guard !Task.isCancelled, ownsRestore() else { return }
        if snapshot.keepsPlaying, player.rate == 0,
           let end = snapshot.item?.duration.seconds, end.isFinite, end > 0,
           player.currentTime().seconds >= end - 0.04 {
            // The item can now finish during AVKit's move. Don't revive it.
            return
        }
        if player.rate != snapshot.rate { player.rate = snapshot.rate }
    }

    func reset() {
        reset(keepingPausedPlayerUntilCollapse: false)
    }

    func reset(keepingPausedPlayerUntilCollapse: Bool) {
        expansionRefusal = nil
        pausedTransportRefreshItem = nil
        pausedBindingRefreshID = nil
        deferredExpandedCaptionItem = nil
        clearVideoDepth()
        if !keepingPausedPlayerUntilCollapse {
            pausedControllerAwaitingCollapse?.player = nil
            pausedControllerAwaitingCollapse = nil
        }
        clearLoadedTextSession()
        clearBitmapSession()
        itemInformation.reset()
        transportRestoreID = nil
        contextualActions.reset()
        episodeRestartAction.reset()
        pendingCaptionRenderingResetItem = nil
        pendingExpandedCaptionRefreshItem = nil
        pendingReturnedAuthoredCaptionItem = nil
        pausedAuthoredCaptionReturnItem = nil
        resetIndexedSubtitleTiming()
        loadedWindowCaptionLanguage = nil
        loadedForcedCaptionItem = nil
        loadedForcedCaptionTrack = nil
        captionSourceObservation = nil
        configureCaptionSize(for: nil)
        captionRelay?.detach()
        captionRelay = nil
        captionSelectionGroup = nil
        captionSelectionItem = nil
        embeddedCaptionText = nil
        let previous = playerController
        let pendingExpansion = expansionTask
        let pendingReturn = returnTask
        let needsExperienceTeardown = previous.map {
            pendingExpansion != nil || pendingReturn != nil || $0.experienceController.experience != .embedded
        } ?? false
        let defersPlayerRelease = keepingPausedPlayerUntilCollapse && needsExperienceTeardown
        expansionTask = nil
        returnTask = nil
        collapseTask = nil
        playerController = nil
        overlayView = nil
        subtitleToolsController = nil
        playbackToolsController = nil
        systemTransitionTransport = nil
        systemTransitionLoadedSelection = nil
        isPresented = false
        isTransitioning = false
        captionSurfaceIsExpanded = false
        if defersPlayerRelease {
            previous?.player?.pause()
            pausedControllerAwaitingCollapse = previous
        } else {
            previous?.player = nil
        }
        previous?.experienceController.delegate = nil
        if let previous, needsExperienceTeardown {
            let pending = teardownTask
            let id = UUID()
            teardownID = id
            let transition = transitionExperience
            teardownTask = Task { @MainActor [weak self] in
                defer {
                    if defersPlayerRelease {
                        previous.player = nil
                        if self?.pausedControllerAwaitingCollapse === previous {
                            self?.pausedControllerAwaitingCollapse = nil
                        }
                    }
                    if let self, teardownID == id {
                        teardownID = nil
                        teardownTask = nil
                    }
                }
                await pending?.value
                // The system can still report Embedded while Expand is in
                // flight. Join that exact request before deciding how to
                // leave its retired scene.
                let result = await pendingExpansion?.value
                let returned = await pendingReturn?.value
                let experience = previous.experienceController
                if returned != .completed && (result == .completed || experience.experience != .embedded) {
                    _ = await transition(experience, .embedded)
                }
            }
        }
    }

    func waitForTeardown() async {
        await teardownTask?.value
    }

    /// Let the window close even when a system callback is missing. Timing
    /// out never abandons the retired controller or starts a competing Expand.
    func waitForTeardown(timeout: Duration) async -> Bool {
        let deadline = ContinuousClock.now + max(.zero, timeout)
        while teardownTask != nil {
            guard !Task.isCancelled else { return false }
            let remaining = ContinuousClock.now.duration(to: deadline)
            guard remaining > .zero else { return false }
            do { try await Task.sleep(for: min(.milliseconds(50), remaining)) }
            catch { return false }
        }
        return !Task.isCancelled
    }

    func experienceController(_ controller: AVExperienceController, prepareForTransitionUsing context: AVExperienceController.TransitionContext) async {
        guard let playerController, playerController.experienceController === controller else { return }
        // The system's own collapse button bypasses dismiss(). Preserve transport
        // for that path too, without double-capturing app-initiated transitions.
        if !isTransitioning, let player = playerController.player {
            let transport = TransportSnapshot(player: player, continueIfPlaying: loadedText == nil && bitmapRequest == nil)
            systemTransitionTransport = (player, transport)
            if !transport.keepsPlaying { player.pause() }
            if context.toExperience == .embedded { systemTransitionLoadedSelection = clearLoadedTextSelectionForCollapse() }
            isTransitioning = true
            refreshContextualActions()
        }
        if context.toExperience == .expanded {
            playerController.showsPlaybackControls = true
            captionRelay?.renderInApp(false)
            isPresented = true
        }
        updateCaptionOwnership()
    }

    func experienceController(_ controller: AVExperienceController, didChangeTransitionContext context: AVExperienceController.TransitionContext) {
        guard let playerController, playerController.experienceController === controller else { return }
        if case .finished = context.status {
            updateCaptionSurface(for: playerController)
            if let transport = systemTransitionTransport {
                systemTransitionTransport = nil
                let loadedSelection = systemTransitionLoadedSelection
                systemTransitionLoadedSelection = nil
                Task { @MainActor in
                    await finishCollapseTransport(transport.snapshot, player: transport.player,
                                                  controller: playerController, loadedSelection: loadedSelection)
                    await finishReturnPresentation(controller: playerController, player: transport.player,
                                                   transport: transport.snapshot)
                }
            } else if !isTransitioning {
                isPresented = controller.experience == .expanded
                playerController.showsPlaybackControls = isPresented
                refreshContextualActions()
                updateCaptionOwnership()
            }
        }
    }

    func experienceController(_ controller: AVExperienceController, didChangeAvailableExperiences availableExperiences: AVExperienceController.Experiences) {
        guard expansionRefusal != nil, playerController?.experienceController === controller,
              availableExperiences.contains(.expanded) else { return }
        expansionRefusal = nil
    }

    private func updateCaptionSurface(for controller: AVPlayerViewController) {
        guard playerController === controller else { return }
        // isPresented includes a preparing expanded intent. Caption visibility
        // instead follows the experience after its visual transition finishes.
        let expanded = controller.experienceController.experience == .expanded
        if expanded, !captionSurfaceIsExpanded {
            pendingExpandedCaptionRefreshItem = controller.player?.currentItem
            pendingReturnedAuthoredCaptionItem = nil
            pausedAuthoredCaptionReturnItem = nil
            cancelIndexedCaptionDemand()
        }
        if captionSurfaceIsExpanded, controller.experienceController.experience == .embedded,
           let item = controller.player?.currentItem as? NativeMediaVODPlayerItem, !usesAlternateItem(item) {
            pendingReturnedAuthoredCaptionItem = item
            pausedAuthoredCaptionReturnItem = item
        }
        if !expanded { pendingExpandedCaptionRefreshItem = nil }
        captionSurfaceIsExpanded = expanded
        configureCaptionSize(for: controller.player?.currentItem)
    }

    private func configureEmbeddedCaptions(for item: AVPlayerItem?) {
        configureCaptionSize(for: item)
        // The synthetic selection is only for the native Expanded surface;
        // never publish it as another app track or run a competing cue relay.
        let defersWindowOutputs = item != nil && item === deferredExpandedCaptionItem
        let restoresWindowOutputs = defersWindowOutputs && !isPresented && !isTransitioning
        if restoresWindowOutputs { deferredExpandedCaptionItem = nil }
        let item = usesAlternateItem(item) || (defersWindowOutputs && !restoresWindowOutputs) ? nil : item
        if captionRelay?.item !== item {
            #if DEBUG && targetEnvironment(simulator)
            qaLastAuthoredCaptionState = nil
            qaAuthoredCaptionTraceCount = 0
            #endif
            captionSourceObservation = nil
            captionRelay?.detach()
            captionRelay = nil
            if let item {
                captionRelay = NativeEmbeddedCaptionRelay(item: item, preservesNativeCueUntilReady: restoresWindowOutputs,
                    clearsInitialWindowedFallback: item is NativeMediaVODPlayerItem,
                    selection: { [weak self, weak item] in
                    guard let self, let item, self.playerController?.player?.currentItem === item,
                          self.captionSelectionItem === item, let group = self.captionSelectionGroup,
                          let selected = item.currentMediaSelection.selectedMediaOption(in: group) else { return nil }
                    return AnyHashable(selected)
                }, clearNativeCaption: { [weak self, weak item] in
                    guard let self, let item, let player = self.playerController?.player, player.currentItem === item,
                          self.captionSelectionItem === item,
                          let group = self.captionSelectionGroup else { return false }
                    guard let selected = item.currentMediaSelection.selectedMediaOption(in: group) else { return true }
                    // Keep the selected language and transport unchanged. Clearing
                    // and restoring synchronously flushes AVKit's retained cue.
                    let automatic = item.currentMediaSelection.mediaSelectionCriteriaCanBeAppliedAutomatically(to: group)
                    #if DEBUG && targetEnvironment(simulator)
                    if QARuntimeOptions.isEnabled, let item = player.currentItem, let group = self.captionSelectionGroup, let choice = item.currentMediaSelection.selectedMediaOption(in: group) {
                        PlaybackTrace.emit("QA native legible selection refresh index=\(group.options.firstIndex(of: choice) ?? -1) options=\(group.options.count) forced=\(choice.hasMediaCharacteristic(.containsOnlyForcedSubtitles)) automatic=\(item.currentMediaSelection.mediaSelectionCriteriaCanBeAppliedAutomatically(to: group))")
                    }
                    #endif
                    let cleared = NativeEmbeddedCaptionPolicy.clearRetainedNativeCue(preservingMediaSelection: self.preservesNativeCaptionSelection(for: item),
                        isPlaying: player.timeControlStatus == .playing, playbackRate: player.rate,
                        isAutomatic: automatic,
                        clear: { item.select(nil, in: group) },
                        restoreExplicit: { item.select(selected, in: group) },
                        restoreAutomatic: { item.selectMediaOptionAutomatically(in: group) })
                    if QARuntimeOptions.isEnabled { PlaybackTrace.emit("QA native caption ownership retained cue cleared=\(cleared) automatic=\(automatic) rate=\(player.rate) control=\(player.timeControlStatus.rawValue)") }
                    // A resumed player can still be waiting when collapse ends.
                    // Keep native output flowing until its next real cue/update
                    // can finish the clear; do not freeze the old native plate.
                    return !NativeEmbeddedCaptionPolicy.shouldRetryRetainedCueClear(didClear: cleared, playbackRate: player.rate)
                }, shouldDeferNativeCaptionClear: { [weak self, weak item] in
                    guard let self, let item, let player = self.playerController?.player, player.currentItem === item,
                          self.captionSelectionItem === item, let group = self.captionSelectionGroup,
                          item.currentMediaSelection.selectedMediaOption(in: group) != nil else { return false }
                    return NativeEmbeddedCaptionPolicy.shouldDeferRetainedCueClear(
                        preservingMediaSelection: self.preservesNativeCaptionSelection(for: item), playbackRate: player.rate)
                }, shouldDeferCaptionOutputRefresh: { [weak self, weak item] in
                    guard let self, let item, let player = self.playerController?.player,
                          player.currentItem === item, item is NativeMediaVODPlayerItem,
                          self.usesAuthoredCaptions else { return false }
                    return self.isPresented || self.isTransitioning
                        || player.timeControlStatus != .playing || player.rate == 0
                }, onPresentationChange: { [weak self] in
                    self?.embeddedCaptionRevision &+= 1
                }) { [weak self] text in
                    self?.embeddedCaptionText = text
                }
                if let native = item as? NativeMediaVODPlayerItem {
                    captionSourceObservation = native.nativeMediaSession.captionUpdates.sink { [weak self, weak item] _ in
                        Task { @MainActor [weak self, weak item] in
                            guard let self, let item, let player = playerController?.player,
                                  player.currentItem === item, player.timeControlStatus == .paused,
                                  !isPresented, !isTransitioning, !item.isPlaybackBufferEmpty else { return }
                            // Playing already has the shared media clock. Only
                            // wake a stable paused window for newly loaded cues;
                            // never invalidate AVKit's mounting/docking work.
                            embeddedCaptionRevision &+= 1
                        }
                    }
                }
            }
        }
        updateCaptionOwnership()
    }

    func updateSubtitleFontSize(_ fontSize: Double) {
        captionFontSize = SubtitleSettingsPolicy.clampedFontSize(fontSize)
        configureCaptionSize(for: playerController?.player?.currentItem)
    }

    func updateSubtitleTextAppearance(_ appearance: SubtitleTextAppearance) {
        captionTextAppearance = appearance
        configureCaptionSize(for: playerController?.player?.currentItem)
    }

    private func configureCaptionSize(for item: AVPlayerItem?) {
        if captionAppearanceItem !== item {
            captionAppearanceItem?.textStyleRules = NativeEmbeddedCaptionPolicy.restoredStyleRules(originalCaptionRules)
            captionAppearanceItem = item
            originalCaptionRules = item?.textStyleRules
            appliedCaptionFontSize = nil
            appliedCaptionTextAppearance = nil
            appliedNativeCaptionMask = nil
        }
        guard let item else { return }
        let mask = preservesNativeCaptionSelection(for: item)
            && showsEmbeddedCaptions
        guard appliedCaptionFontSize != captionFontSize || appliedCaptionTextAppearance != captionTextAppearance
                || appliedNativeCaptionMask != mask else { return }
        var rules = NativeEmbeddedCaptionPolicy.restoredStyleRules(originalCaptionRules)
        if captionTextAppearance.requiresNativeStyleRule(fontSize: captionFontSize),
           let rule = NativeEmbeddedCaptionPolicy.styleRule(fontSize: captionFontSize, appearance: captionTextAppearance) { rules.append(rule) }
        if mask, let rule = NativeEmbeddedCaptionPolicy.nativeWebVTTMaskRule() { rules.append(rule) }
        item.textStyleRules = rules
        appliedCaptionFontSize = captionFontSize
        appliedCaptionTextAppearance = captionTextAppearance
        appliedNativeCaptionMask = mask
    }

    private func updateCaptionOwnership() {
        if !isPresented, !isTransitioning, let item = deferredExpandedCaptionItem,
           playerController?.player?.currentItem === item {
            configureEmbeddedCaptions(for: item)
            return
        }
        configureCaptionSize(for: playerController?.player?.currentItem)
        if let player = playerController?.player { renewReturnedAuthoredCaptionIfNeeded(for: player) }
        captionRelay?.renderInApp(NativeEmbeddedCaptionPolicy.appRendersCaptions(isExpanded: isPresented, isTransitioning: isTransitioning))
        refreshPendingCaptionOutputs()
        refreshExpandedCaptionIfNeeded()
        if let item = playerController?.player?.currentItem { advanceIndexedCaptionDemand(for: item) }
    }

    private func preservesNativeCaptionSelection(for item: AVPlayerItem) -> Bool {
        // Only actual WebVTT samples (or our authored VOD item) establish that
        // AVTextStyleRule can mask a retained cue. Unknown/bitmap formats keep
        // the existing fallback instead of hiding their native rendering.
        if loadedText?.item === item { return false }
        return item is NativeMediaVODPlayerItem
            || (captionRelay?.item === item && captionRelay?.hasConfirmedNativeWebVTT == true)
    }

}

struct NativeApplePlayerSurface: UIViewControllerRepresentable {
    let presentation: NativeApplePlayerPresentation
    let player: AVPlayer
    let information: NativePlayerInformation
    let preferredPlaybackRate: Float
    let overlay: AnyView
    let interactiveOverlay: Bool
    let subtitles: AnyView
    let tools: AnyView
    let subtitleGroup: AVMediaSelectionGroup?
    var indexedTimingMilliseconds = 0
    var loadedSubtitleLanguage: String?
    var episodeRestart: NativeAppleEpisodeRestart = .systemDefault
    var onEpisodeRestart: (NativeAppleEpisodeRestart.Chapter) -> Void = { _ in }

    /// Batch 48: carries a mounted teardown test's recorder (nil in the app).
    @MainActor final class Coordinator {
        #if DEBUG
        var teardownRecorder: PlayerTeardownRecorder?
        #endif
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        #if DEBUG
        context.coordinator.teardownRecorder = context.environment.playerTeardownRecorder
        #endif
        return presentation.embeddedController(player: player, information: information, preferredPlaybackRate: preferredPlaybackRate, overlay: overlay,
                                        interactiveOverlay: interactiveOverlay, subtitles: subtitles, tools: tools, subtitleGroup: subtitleGroup,
                                        indexedTimingMilliseconds: indexedTimingMilliseconds,
                                        loadedSubtitleLanguage: loadedSubtitleLanguage,
                                        episodeRestart: episodeRestart, onEpisodeRestart: onEpisodeRestart)
    }

    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: Coordinator) {
        #if DEBUG
        coordinator.teardownRecorder?.recordDismantle("NativeApplePlayerSurface")
        #endif
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        _ = presentation.embeddedController(player: player, information: information, preferredPlaybackRate: preferredPlaybackRate, overlay: overlay,
                                            interactiveOverlay: interactiveOverlay, subtitles: subtitles, tools: tools,
                                            subtitleGroup: subtitleGroup,
                                            indexedTimingMilliseconds: indexedTimingMilliseconds,
                                            loadedSubtitleLanguage: loadedSubtitleLanguage,
                                            episodeRestart: episodeRestart, onEpisodeRestart: onEpisodeRestart,
                                            existingController: controller)
    }
}

/// Only this tiny subtree reads the hot clock; the controller is updated when a segment changes.
struct NativeAppleSkipActionUpdater: View {
    let presentation: NativeApplePlayerPresentation
    let engine: VPPlayerEngine
    let isEnabled: Bool
    let onSkip: (PlayerSkipMarkerPolicy.Marker) -> Void

    private var activeMarker: PlayerSkipMarkerPolicy.Marker? {
        guard isEnabled else { return nil }
        return engine.activeSkipMarker
    }

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .onChange(of: activeMarker, initial: true) { _, marker in
                presentation.updateSkipAction(marker, onSkip: onSkip)
            }
    }
}

/// External subtitles keep observing the same playback clock in Apple's expanded player.
/// Embedded captions remain owned by AVKit and are not duplicated here.
struct NativeAppleSubtitleOverlay: View {
    let presentation: NativeApplePlayerPresentation
    let engine: VPPlayerEngine
    let fontSize: Double
    var appearance = SubtitleTextAppearance.default

    var body: some View {
        VStack {
            Spacer()
            if presentation.isPresented, !presentation.routesLoadedTextNatively,
               let text = engine.currentSubtitleText, engine.subtitlesEnabled, !engine.hasPlaybackEnded {
                NativeWindowCaptionLayer.dialogueText(text, formatting: engine.currentSubtitleFormatting,
                    fontSize: fontSize)
                    .foregroundStyle(appearance.textColor)
                    .multilineTextAlignment(.center)
                    .padding(12)
                    .background(appearance.backgroundColor, in: RoundedRectangle(cornerRadius: VPRadius.caption, style: .continuous))
                    .padding(.horizontal, 40)
                    .padding(.bottom, 90)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
    }
}
#endif
