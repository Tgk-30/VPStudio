import Combine
import CoreGraphics
import Foundation
import Observation
import SwiftUI
import simd

extension Notification.Name {
    static let immersiveControlClosePlayer = Notification.Name("VPStudio.ImmersiveControl.ClosePlayer")
}

/// Pure-logic policy constants and helpers for immersive cinema controls positioning.
///
/// Extracted from `HDRISkyboxEnvironment` so that smoothing, offsets, and timing
/// values are testable without RealityKit or ARKit dependencies.
enum ImmersiveControlsPolicy {
    static func shouldToggleControls(hit: AnyObject, catcher: AnyObject?, visible: Bool,
                                     revealedAt: TimeInterval, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        // A follow-up pinch just outside the newly revealed deck should
        // not immediately close it. Explicit Hide remains independent.
        guard let catcher, hit === catcher else { return false }
        return !visible || now - revealedAt >= 0.4
    }

    /// Notifications emitted by controls that should keep the immersive
    /// transport panel visible. Tap-catcher and screen-size notifications stay
    /// view-specific because those handlers also perform environment actions.
    static let autoDismissResetNotifications: [Notification.Name] = [
        .immersiveControlTogglePlayPause,
        .immersiveControlSeekBack,
        .immersiveControlSeekForward,
        .immersiveControlSeekToTime,
        .immersiveControlPreviousChapter,
        .immersiveControlNextChapter,
        .immersiveControlSkipChapter,
        .immersiveControlNextEpisode,
        .immersiveControlEpisodeLink,
        .immersiveControlCycleRate,
        .immersiveControlChooseSpeed,
        .immersiveControlShowAbout,
        .immersiveControlBrowseEpisodes,
        .immersiveControlChooseSource,
        .immersiveControlSelectSource,
        .immersiveControlExpandPlayer,
        .immersiveControlDismiss,
        .immersiveControlClosePlayer,
        .immersiveControlChooseCinemaSeat,
        .immersiveControlToggleSubtitles,
        .immersiveControlToggleAudio,
        .immersiveControlChangeOutput,
        .immersiveControlRequestEnvironmentSwitch,
        .immersiveControlRecoverSource
    ]

    /// EMA blending factor for controls anchor tracking. Higher values make the
    /// controls panel respond faster to head movement but may appear jittery;
    /// lower values feel smoother but introduce latency.
    ///
    /// Previous hardcoded value was 0.08, which felt laggy. 0.18 gives a good
    /// balance between responsiveness and smoothness.
    static let controlsAnchorSmoothing: Float = 0.18

    /// How far in front of the user the controls panel is positioned (meters).
    static let controlsForwardOffset: Float = 1.5
    static let controlsForwardOffsetScreenDistanceRatio: Float = 0.10
    static let maximumScaledControlsForwardOffset: Float = 3.2

    static let tapCatcherScreenMargin: Float = 1.2
    static let tapCatcherDepth: Float = 0.08
    static let tapCatcherBehindScreenOffset: Float = 0.12

    /// Vertical offset from the user's eye line for the controls panel (meters).
    /// Negative = below eye level.
    static let controlsVerticalOffset: Float = -0.15

    /// Duration before immersive controls automatically hide after the last
    /// user interaction.
    static let autoDismissInterval: Duration = .seconds(10)

    // MARK: - VoiceOver Reachability
    //
    // Every immersive environment hides its controls by default and reveals them
    // only when a RealityKit tap-catcher entity is tapped. That entity carried no
    // `AccessibilityComponent`, so VoiceOver had nothing to focus and no way to
    // activate it — and the panel auto-dismissed 10s after any reveal. The net
    // effect was that an immersive space, which is the *only* interface once
    // entered, was completely unreachable with VoiceOver on.
    //
    // Two independent guarantees fix that: the panel starts visible, and it never
    // auto-dismisses. The tap catcher is additionally made an accessibility
    // element so it can still be found and toggled deliberately.

    /// Whether the immersive controls panel should already be on screen when the
    /// space opens.
    static func initialControlsVisibility(isVoiceOverRunning: Bool) -> Bool {
        isVoiceOverRunning
    }

    /// Whether the controls panel may auto-dismiss at all.
    ///
    /// Only VoiceOver blocks outright, and that is safe because VoiceOver state is
    /// observable — the environments re-evaluate on change in both directions.
    /// A paused film keeps the panel up until the viewer plays or dismisses
    /// it (journey J29): a timed hide over a frozen picture leaves no sign of
    /// what to do next. Playing again re-arms the timer.
    static func shouldAutoDismissControls(isVoiceOverRunning: Bool, isChoosingTrack: Bool = false,
                                          isPaused: Bool = false) -> Bool {
        !isVoiceOverRunning && !isChoosingTrack && !isPaused
    }

    /// Upper bound on how long a scrub may hold the panel open.
    ///
    /// A gesture cancelled by the system — a hand leaving the tracking volume —
    /// never delivers `onEnded`, so nothing posts `…ScrubEnded`.
    static let scrubHoldInterval: Duration = .seconds(30)

    /// How long to wait before dismissing, given whether a scrub is in flight.
    ///
    /// Scrubbing *extends* the delay rather than blocking dismissal. Blocking was
    /// circular: the guard suppressed dismissal, and the only thing that cleared
    /// the guard was the panel being hidden — which the guard itself prevented. A
    /// system-cancelled drag therefore latched auto-dismiss off for the session.
    /// An extended delay is long enough that no real drag is interrupted, and it
    /// still closes on its own if the gesture never ends.
    static func autoDismissDelay(isScrubbing: Bool, normalDelay: Duration = autoDismissInterval) -> Duration {
        isScrubbing ? max(scrubHoldInterval, normalDelay) : normalDelay
    }

    /// Accessibility label for the tap-catcher entity that toggles the panel.
    static let tapCatcherAccessibilityLabel = "Playback controls"

    /// Accessibility value describing what activating the tap catcher will do.
    static func tapCatcherAccessibilityValue(isShowingControls: Bool) -> String {
        isShowingControls ? "Controls shown" : "Controls hidden"
    }

    /// Controls position used when head tracking is unavailable (e.g. Simulator).
    /// Centered at roughly eye-height and forward of origin.
    static let fallbackControlsPosition = SIMD3<Float>(0, 1.3, -1.5)

    /// Default screen height when no head tracking data is available (meters).
    /// Approximates seated eye level for Apple Vision Pro.
    static let fallbackEyeHeight: Float = 1.6

    /// Tappable height of the scrub bar. The visible track is only a few points
    /// tall, but gaze+pinch on visionOS needs the same forgiving target as the
    /// circular controls around it.
    static let scrubberHitTargetHeight: CGFloat = 60

    /// Standard diameter for the circular transport / secondary control buttons.
    /// visionOS gaze targeting is least precise of any Apple input model, so the
    /// tappable surface is kept well above the 44pt minimum.
    static let controlButtonDiameter: CGFloat = 60
    /// The hidden-controls launcher is peripheral: dim until looked at, and
    /// dropped below the deck line so it sits under the picture, not in it.
    static let idleLauncherOpacity: Double = 0.45
    static let idleLauncherDrop: CGFloat = 72

    /// Short crossfade for play/pause glyph changes such as entering buffering.
    /// Kept below the chrome hide/show timing so it reads as feedback, not a new
    /// panel motion.
    static let bufferingIndicatorTransitionDuration: Double = 0.16

    /// Applies exponential moving average smoothing between the current position
    /// and a target position using ``controlsAnchorSmoothing`` as the blend factor.
    ///
    /// When `current == target` the result equals both (no drift).
    static func smoothedPosition(current: SIMD3<Float>, target: SIMD3<Float>) -> SIMD3<Float> {
        let t = controlsAnchorSmoothing
        return current + (target - current) * t
    }

    static func controlsForwardOffset(forScreenDistance distance: Float) -> Float {
        guard distance.isFinite, distance > 0 else { return controlsForwardOffset }
        let scaled = distance * controlsForwardOffsetScreenDistanceRatio
        return max(controlsForwardOffset, min(maximumScaledControlsForwardOffset, scaled))
    }

    static func tapCatcherSize(screenWidth: Float, screenHeight: Float) -> SIMD3<Float> {
        let width = max(1, screenWidth + tapCatcherScreenMargin * 2)
        let height = max(1, screenHeight + tapCatcherScreenMargin * 2)
        return SIMD3<Float>(width, height, tapCatcherDepth)
    }

    static func tapCatcherPosition(forScreenPosition screenPosition: SIMD3<Float>) -> SIMD3<Float> {
        tapCatcherPosition(
            forScreenPosition: screenPosition,
            screenOrientation: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
        )
    }

    static func tapCatcherPosition(
        forScreenPosition screenPosition: SIMD3<Float>,
        screenOrientation: simd_quatf
    ) -> SIMD3<Float> {
        let screenForward = screenOrientation.act(SIMD3<Float>(0, 0, 1))
        return screenPosition - screenForward * tapCatcherBehindScreenOffset
    }

    /// Converts a head-transform forward column into a stable horizontal
    /// direction for positioning immersive screens and floating controls.
    static func safeHorizontalForward(from column: SIMD4<Float>) -> SIMD3<Float> {
        let candidate = SIMD3<Float>(-column.x, 0, -column.z)
        let lengthSquared = candidate.x * candidate.x + candidate.y * candidate.y + candidate.z * candidate.z
        guard lengthSquared > .leastNonzeroMagnitude else {
            return SIMD3<Float>(0, 0, -1)
        }
        return candidate / sqrt(lengthSquared)
    }

    static func seekableDuration(_ duration: TimeInterval, state: PlayerPlaybackState, hasError: Bool) -> TimeInterval {
        guard !hasError, state == .playing || state == .buffering,
              PlayerTimelineReadout.hasUsableDuration(duration) else { return 0 }
        return duration
    }
}

struct ImmersiveEpisodeClockScope: Equatable {
    let sourceRevision: UUID
    let interval: Range<TimeInterval>?
}

/// Commit an exact source time and the clock the viewer used, not a
/// percentage that might be interpreted in a replacement episode's timeline.
struct ImmersiveTimelineSeek: Equatable, Sendable {
    let sourceRevision: UUID
    let time: TimeInterval
    var episodeInterval: Range<TimeInterval>? = nil

    func resolvedTime(sourceRevision: UUID, seekableDuration: TimeInterval,
                      episodeInterval activeInterval: Range<TimeInterval>? = nil) -> TimeInterval? {
        guard self.sourceRevision == sourceRevision, time.isFinite,
              episodeInterval == activeInterval,
              PlayerTimelineReadout.hasUsableDuration(seekableDuration) else { return nil }
        if let activeInterval {
            let clock = PlayerEpisodeTimeline(sourceDuration: seekableDuration, sourceTime: time, episodeInterval: activeInterval)
            guard clock.episodeInterval == activeInterval else { return nil }
            return min(time, clock.seekTarget(at: clock.duration))
        }
        return min(max(0, time), seekableDuration)
    }
}

typealias ImmersiveChapterSkipRequest = PlayerChapterSkipRequest

#if os(visionOS)
/// One room contact owns the readout. A released or replaced contact cannot
/// publish a late thumbnail, even if it visited the same time as a new drag.
@Observable
@MainActor
final class ImmersiveScrubFeedback {
    struct Contact: Equatable {
        let sourceRevision: UUID
        let episodeInterval: Range<TimeInterval>?
        let id = UUID()
    }

    struct Presentation {
        let contact: Contact
        let time: TimeInterval
        var image: CGImage?

        var elapsed: TimeInterval { time - (contact.episodeInterval?.lowerBound ?? 0) }
    }

    private var latest: Presentation?
    private var contact: Contact?
    @ObservationIgnored private var input: PlayerSeekPreviewInput?
    @ObservationIgnored private var bucket: TimeInterval?
    @ObservationIgnored private var duration: TimeInterval = 0
    @ObservationIgnored private var task: Task<Void, Never>?

    func hasContact(for sourceRevision: UUID) -> Bool {
        contact?.sourceRevision == sourceRevision
    }

    func presentation(for sourceRevision: UUID, episodeInterval: Range<TimeInterval>? = nil) -> Presentation? {
        guard let latest, latest.contact.sourceRevision == sourceRevision,
              latest.contact.episodeInterval == episodeInterval else { return nil }
        return latest
    }

    func begin(sourceRevision: UUID, episodeInterval: Range<TimeInterval>? = nil) -> Contact {
        reset()
        let contact = Contact(sourceRevision: sourceRevision, episodeInterval: episodeInterval)
        self.contact = contact
        return contact
    }

    func connect(_ input: PlayerSeekPreviewInput, to contact: Contact) {
        guard self.contact == contact, self.input == nil else { return }
        self.input = input
        if let time = latest?.time { move(to: time, duration: duration, contact: contact) }
    }

    func move(to time: TimeInterval, duration: TimeInterval, contact: Contact) {
        let request = ImmersiveTimelineSeek(sourceRevision: contact.sourceRevision, time: time, episodeInterval: contact.episodeInterval)
        guard self.contact == contact,
              let time = request.resolvedTime(sourceRevision: contact.sourceRevision, seekableDuration: duration,
                  episodeInterval: contact.episodeInterval) else { return }
        self.duration = duration
        let nextBucket = input?.bucket(at: time, duration: duration, episodeInterval: contact.episodeInterval)
        let sameBucket = nextBucket == bucket
        latest = Presentation(contact: contact, time: time, image: sameBucket ? latest?.image : nil)
        guard !sameBucket else { return }
        task?.cancel()
        bucket = nextBucket
        guard let input, let nextBucket else { return }
        task = Task { [weak self] in
            guard let image = await input.image(at: nextBucket), !Task.isCancelled,
                  let self, self.contact == contact, self.bucket == nextBucket else { return }
            self.latest?.image = image
        }
    }

    func end(_ contact: Contact) {
        guard self.contact == contact else { return }
        reset()
    }

    func reset() {
        task?.cancel()
        task = nil
        latest = nil
        contact = nil
        input = nil
        bucket = nil
        duration = 0
    }
}

struct ImmersivePlayerOutputRequest {
    enum Change {
        case toggleMute
        case volume(Float)
    }

    let source: UUID
    let menuID: UUID?
    let change: Change

    @MainActor
    func preference(from current: PlayerOutputPreference, source activeSource: UUID,
                    picker: ImmersiveTrackPicker) -> PlayerOutputPreference? {
        guard source == activeSource, picker.ownsOutputControls(menuID: menuID) else { return nil }
        switch change {
        case .toggleMute: return current.togglingMute()
        case let .volume(value): return value.isFinite ? current.settingVolume(value) : nil
        }
    }

    @MainActor
    func post() {
        NotificationCenter.default.post(name: .immersiveControlChangeOutput, object: self)
    }
}

struct ImmersiveNextEpisodePrompt: Equatable {
    enum Action: Equatable, Sendable {
        case play, retry, cancel
        case recover(PlayerNextEpisodeRecoveryAction)
    }

    struct Request: Sendable {
        let promptID: UUID
        let action: Action
    }

    let id: UUID
    let sourceRevision: UUID
    let state: PlayerNextEpisodeActionState

    init(state: PlayerNextEpisodeActionState, sourceRevision: UUID, previous: Self?) {
        self.state = state
        self.sourceRevision = sourceRevision
        if let previous, previous.owns(state, sourceRevision: sourceRevision) {
            id = previous.id
        } else {
            id = UUID()
        }
    }

    func request(_ action: Action) -> Request {
        Request(promptID: id, action: action)
    }

    func acceptedAction(_ request: Request, current: PlayerNextEpisodeActionState,
                        sourceRevision: UUID) -> Action? {
        guard request.promptID == id, owns(current, sourceRevision: sourceRevision) else { return nil }
        switch request.action {
        case .cancel:
            return .cancel
        case .play:
            return !current.isResolving && current.failureMessage == nil ? .play : nil
        case .retry:
            return !current.isResolving && current.failureMessage != nil && current.canRetry ? .retry : nil
        case .recover(let action):
            return !current.isResolving && current.recoveryAction == action ? .recover(action) : nil
        }
    }

    private func owns(_ current: PlayerNextEpisodeActionState, sourceRevision: UUID) -> Bool {
        self.sourceRevision == sourceRevision && state.sourceID == current.sourceID && state.episode == current.episode
    }
}

/// Keep the contextual observers out of the large PlayerView modifier chain.
struct ImmersiveContextualControlHandlers: ViewModifier {
    let skipAvailable: Bool
    let nextEpisode: PlayerNextEpisodeActionState?
    let episodeLinks: ImmersiveEpisodeLinks.Context?
    let publishEpisodeLinks: (ImmersiveEpisodeLinks.Context?) -> Void
    let onEpisodeLink: (ImmersiveEpisodeLinks.Request) -> Void
    let episodeClock: ImmersiveEpisodeClockScope
    let publishSkipAvailability: (Bool) -> Void
    let publishNextEpisode: (PlayerNextEpisodeActionState?) -> Void
    let publishEpisodeClock: (ImmersiveEpisodeClockScope) -> Void
    let onSkip: (ImmersiveChapterSkipRequest) -> Void
    let onNextEpisode: (ImmersiveNextEpisodePrompt.Request) -> Void
    let onChooseSource: () -> Void
    let onSelectSource: (ImmersiveSourceSelectionRequest) -> Void
    let onScrubContact: (ImmersiveScrubFeedback.Contact) -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: skipAvailable, initial: true) { _, value in publishSkipAvailability(value) }
            .onChange(of: nextEpisode, initial: true) { _, value in publishNextEpisode(value) }
            .onChange(of: episodeLinks, initial: true) { _, value in publishEpisodeLinks(value) }
            .onChange(of: episodeClock, initial: true) { _, value in publishEpisodeClock(value) }
            .onReceive(NotificationCenter.default.publisher(for: .immersiveControlSkipChapter)) { notification in
                guard let request = notification.object as? ImmersiveChapterSkipRequest else { return }
                onSkip(request)
            }
            .onReceive(NotificationCenter.default.publisher(for: .immersiveControlNextEpisode)) { notification in
                guard let request = notification.object as? ImmersiveNextEpisodePrompt.Request else { return }
                onNextEpisode(request)
            }
            .onReceive(NotificationCenter.default.publisher(for: .immersiveControlEpisodeLink)) { notification in
                guard let request = notification.object as? ImmersiveEpisodeLinks.Request else { return }
                onEpisodeLink(request)
            }
            .onReceive(NotificationCenter.default.publisher(for: .immersiveControlChooseSource)) { _ in onChooseSource() }
            .onReceive(NotificationCenter.default.publisher(for: .immersiveControlSelectSource)) { notification in
                guard let request = notification.object as? ImmersiveSourceSelectionRequest else { return }
                onSelectSource(request)
            }
            .onReceive(NotificationCenter.default.publisher(for: .immersiveControlScrubBegan)) { notification in
                guard let contact = notification.object as? ImmersiveScrubFeedback.Contact else { return }
                onScrubContact(contact)
            }
    }
}

struct ImmersiveSourceSelectionRequest {
    let menuID: UUID
    let row: PlayerSourceChoicePolicy.Row
}
#endif

/// Collapses the shared notification observers into one modifier. Keeping this
/// outside the already-complex RealityView builders also prevents Swift's type
/// checker from timing out as new transport controls are added.
private struct ImmersiveControlActivityModifier: ViewModifier {
    let action: () -> Void
    #if os(visionOS)
    @Environment(VPPlayerEngine.self) private var engine
    #endif

    func body(content: Content) -> some View {
        let publisher = Publishers.MergeMany(
            ImmersiveControlsPolicy.autoDismissResetNotifications.map {
                NotificationCenter.default.publisher(for: $0)
            }
        )
        content.onReceive(publisher) { _ in
            action()
        }
        #if os(visionOS)
        .onChange(of: engine.immersiveTrackPicker.presentation?.id) { _, _ in
            action()
        }
        .onChange(of: engine.immersiveRoomToolsID) { _, _ in
            action()
        }
        #endif
    }
}

extension View {
    func onImmersiveControlActivity(perform action: @escaping () -> Void) -> some View {
        modifier(ImmersiveControlActivityModifier(action: action))
    }
}
