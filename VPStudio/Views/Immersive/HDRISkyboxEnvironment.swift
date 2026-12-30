import Foundation

enum HDRISkyboxGroundPolicy {
    static let groundY: Float = 0
    static let ambientRimY: Float = 0.08
}

#if os(visionOS)
import SwiftUI
import RealityKit
import ImageIO
import os
#if canImport(UIKit)
import UIKit
#endif

private let logger = Logger(subsystem: "com.vpstudio", category: "HDRISkybox")

enum HDRISkyboxFailureCopy {
    static let missingEnvironmentFile = "The selected environment file is missing. Playing on a plain screen."
    static let decodeFailure = "This panorama could not be decoded. Playing on a plain screen."
    static let resourceFailure = "The environment failed to load. Playing on a plain screen."
}

enum HDRISkyboxImagePolicy {
    static let maximumDecodedByteCount = EnvironmentPanoramaResourcePolicy.maximumDecodedByteCount
    static let maximumIBLDimension = EnvironmentPanoramaResourcePolicy.maximumIBLDimension
    static let maximumIBLDecodedByteCount = EnvironmentPanoramaResourcePolicy.maximumIBLDecodedByteCount

    static func permitsSource(width: Int, height: Int, isHDR: Bool) -> Bool {
        EnvironmentImportValidationPolicy.hasUsablePanoramaDimensions(width: width, height: height)
            && EnvironmentPanoramaResourcePolicy.permitsPanoramaSource(
                width: width,
                height: height,
                isHDR: isHDR
            )
    }
}

/// A pair of decoded, budget-bounded panorama images (sky sphere + IBL source).
/// Internal (not `private`) so ``HDRIDecodedImageCache`` in its own file can
/// store/return it. `CGImage` is immutable and safe to read across threads.
struct HDRISkyboxDecodedImages {
    let sky: CGImage
    let imageBasedLighting: CGImage
    /// True for true-HDR panoramas (.hdr/.exr). Drives the sky texture's color
    /// semantic — `.hdrColor` for HDR, `.color` for SDR PNG/JPEG — so SDR
    /// panoramas are no longer decoded through the HDR tone path (Finding 3).
    let isHDR: Bool
}

enum HDRISkyboxTransitionPolicy {
    static let fadeStepCount = 8
    static let fadeDurationNanoseconds: UInt64 = 220_000_000

    static var fadeStepDelayNanoseconds: UInt64 {
        fadeDurationNanoseconds / UInt64(max(fadeStepCount, 1))
    }

    static func fadeProgress(step: Int) -> Float {
        guard fadeStepCount > 0 else { return 1 }
        let clamped = max(0, min(step, fadeStepCount))
        return Float(clamped) / Float(fadeStepCount)
    }
}

// MARK: - Screen Size Presets

/// Cinema screen size/distance presets. Cycle with `.immersiveControlCycleScreenSize`.
enum ScreenSizePreset: String, CaseIterable, Sendable {
    case personal = "Personal"
    case cinema   = "Cinema"
    case imax     = "IMAX"

    var width: Float {
        switch self {
        case .personal: 6
        case .cinema:   10
        case .imax:     16
        }
    }

    var height: Float {
        switch self {
        case .personal: 3.375
        case .cinema:   5.625
        case .imax:     9
        }
    }

    var distance: Float {
        switch self {
        case .personal: 10
        case .cinema:   20
        case .imax:     35
        }
    }

    /// A restore, live slider or tracking update is always immediate.
    /// Only a deliberate preset change can request an animated move.
    static func moveDuration(presetChanged: Bool, reduceMotion: Bool) -> TimeInterval? {
        presetChanged && !reduceMotion ? 0.4 : nil
    }

    /// The movie fitted inside this screen's 16:9 frame, as on a room's own
    /// screen (see `RoomScreenPicture`): 4:3 pillarboxes, scope letterboxes.
    func pictureSize(aspect: Float?) -> SIMD2<Float> {
        RoomScreenPicture.fitted(width: width, height: height, aspect: aspect)
    }

    var next: ScreenSizePreset {
        let all = Self.allCases
        guard let idx = all.firstIndex(of: self) else { return self }
        return all[(idx + 1) % all.count]
    }
}

// MARK: - View

final class HDRISkyboxRenderState {
    var cinemaScreen: ModelEntity?
    /// The screen mesh's current size, rebuilt only when the fit changes.
    var pictureSurface: RoomPictureSurface?
    var videoDock: Entity?
    var controlsAnchor: Entity?
    var tapCatcher: Entity?
    var subtitleEntity: Entity?
    /// The bar is placed once each time it is revealed (see `RoomControlsPlacement`).
    var placedControls = false
    private var controlsEntry: simd_float4x4?

    /// Whether the bar is placed now: when it is revealed, and while it shows when the picture is laid out anew
    /// (the first tracked pose, the crown). With VoiceOver or a paused film it never hides by itself.
    func placesControls(isShowing: Bool, entry: simd_float4x4?) -> Bool {
        guard isShowing else {
            placedControls = false
            return false
        }
        guard !placedControls || controlsEntry != entry else { return false }
        placedControls = true
        controlsEntry = entry
        return true
    }

    /// Cached collision shape for the tap catcher. Regenerated only when the
    /// driving screen dimensions change; per-update work is reposition-only.
    var tapCatcherShape: ShapeResource?
    var lastTapCatcherWidth: Float = 0
    var lastTapCatcherHeight: Float = 0
    var lastMaterialSourceID: ObjectIdentifier?
    var autoDismissTask: Task<Void, Never>?
    /// Accessibility activation of the tap catcher (journey J29).
    var tapCatcherActivation: EventSubscription?
    var hdriLoadTask: Task<HDRISkyboxDecodedImages?, Never>?
    var activeEnvironmentAssetID: String?
    var activeEnvironmentLoadID: UUID?
    var lastPlacement: Transform?

    func beginEnvironmentLoad(assetID: String) -> UUID {
        hdriLoadTask?.cancel()
        let loadID = UUID()
        activeEnvironmentAssetID = assetID
        activeEnvironmentLoadID = loadID
        hdriLoadTask = nil
        lastMaterialSourceID = nil
        return loadID
    }

    func setHDRILoadTask(_ task: Task<HDRISkyboxDecodedImages?, Never>, for loadID: UUID) {
        guard activeEnvironmentLoadID == loadID else {
            task.cancel()
            return
        }
        hdriLoadTask = task
    }

    func isCurrentEnvironmentLoad(_ loadID: UUID, assetID: String) -> Bool {
        activeEnvironmentLoadID == loadID && activeEnvironmentAssetID == assetID
    }

    func cancelEnvironmentLoad() {
        hdriLoadTask?.cancel()
        hdriLoadTask = nil
        activeEnvironmentAssetID = nil
        activeEnvironmentLoadID = nil
        lastMaterialSourceID = nil
    }

    func reset() {
        autoDismissTask?.cancel()
        hdriLoadTask?.cancel()
        autoDismissTask = nil
        hdriLoadTask = nil
        cinemaScreen = nil
        pictureSurface = nil
        videoDock = nil
        controlsAnchor = nil
        tapCatcher = nil
        tapCatcherShape = nil
        lastTapCatcherWidth = 0
        lastTapCatcherHeight = 0
        subtitleEntity = nil
        lastMaterialSourceID = nil
        activeEnvironmentAssetID = nil
        activeEnvironmentLoadID = nil
        lastPlacement = nil
    }
}

struct HDRISkyboxEnvironment: View {
    @Environment(AppState.self) private var appState
    @Environment(VPPlayerEngine.self) private var engine
    @Environment(\.physicalMetrics) private var physicalMetrics
    @State private var roomPanelSpace = RoomPanelSpace()
    /// The control panel's height in metres, to hang it by its top edge.
    @State private var roomControlsHeight: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var accessibilityVoiceOverEnabled
    @AppStorage(PlayerControlPreferences.storageKey) private var controlPreferencesData = Data()

    private var controlPreferences: PlayerControlPreferences { .decode(controlPreferencesData) }

    @State private var headTracker = HeadTracker()
    @State private var backdropStage = RoomSwitchStage()
    @State private var roomAudioSceneID: String?
    /// This room's appearance, so only it retires the space it opened.
    @State private var immersiveAppearance: UInt64?
    @State private var isShowingImmersiveControls = false
    @State private var controlsRevealedAt: TimeInterval = -.infinity
    /// True between `.immersiveControlScrubBegan` and `…ScrubEnded`, so the
    /// panel cannot auto-dismiss mid-drag.
    @State private var isScrubbingImmersiveControls = false
    @State private var renderState = HDRISkyboxRenderState()
    private var screenSizePreset: ScreenSizePreset { engine.picturePresentation.screen.value.preset }
    @State private var loadingState: LoadingState = .loading
    @State private var subtitleFontSize: Double = 24

    private enum LoadingState: Equatable {
        case loading
        case loaded
        case failed(String)
    }

    var body: some View {
        RealityView { content, attachments in
            let dock = ImmersiveVideoDock.make()
            content.add(dock)
            content.add(backdropStage.root)
            renderState.videoDock = dock
            // MARK: Placeholder sphere (dark gradient while HDRI loads)
            let placeholderMesh = MeshResource.generateSphere(radius: 999)
            var placeholderMat = UnlitMaterial()
            placeholderMat.color = .init(tint: .init(red: 0.02, green: 0.02, blue: 0.04, alpha: 1))
            let placeholder = ModelEntity(mesh: placeholderMesh, materials: [placeholderMat])
            placeholder.scale *= SIMD3<Float>(x: -1, y: 1, z: 1)
            // No OpacityComponent: this is an opaque closed sphere and visionOS 27
            // renders such a sphere transparent when it carries an
            // OpacityComponent. The load-in crossfade dissolves it via its own
            // material alpha instead — see `crossfadeSkybox` (Finding 4).
            placeholder.name = "hdri-placeholder"
            content.add(placeholder)

            // MARK: Cinema screen (default position, repositioned by head tracker)
            let preset = screenSizePreset
            let screenMesh = MeshResource.generatePlane(width: preset.width, height: preset.height)
            let screenMat = SimpleMaterial(color: .black, isMetallic: false)
            let screen = ModelEntity(mesh: screenMesh, materials: [screenMat])
            screen.name = "cinema-screen"
            screen.position = SIMD3<Float>(0, 1.6, -preset.distance)
            content.add(screen)
            renderState.cinemaScreen = screen

            // MARK: TapCatcher
            let tapCatcher = Entity()
            tapCatcher.name = "tap-catcher"
            tapCatcher.components.set(InputTargetComponent(allowedInputTypes: .indirect))
            // Pointer input alone publishes nothing to the accessibility tree,
            // leaving VoiceOver no way to summon the controls this entity toggles.
            ImmersiveTapCatcherAccessibility.apply(
                to: tapCatcher,
                isShowingControls: isShowingImmersiveControls
            )
            updateTapCatcher(tapCatcher, for: screen, width: preset.width, height: preset.height)
            content.add(tapCatcher)
            renderState.tapCatcher = tapCatcher
            renderState.tapCatcherActivation = content.subscribe(to: AccessibilityEvents.Activate.self, on: tapCatcher) { _ in
                ImmersiveTapCatcherAccessibility.activate()
            }

            // MARK: Controls anchor
            let anchor = Entity()
            anchor.name = "controls-anchor"
            content.add(anchor)
            renderState.controlsAnchor = anchor

            // MARK: Loading indicator attachment
            if let loadingPanel = attachments.entity(for: "loadingIndicator") {
                loadingPanel.position = SIMD3<Float>(0, 1.6, -4)
                content.add(loadingPanel)
            }

            // MARK: Subtitle attachment
            if let subtitlePanel = attachments.entity(for: "immersiveSubtitle") {
                subtitlePanel.position = SIMD3<Float>(
                    0,
                    screen.position.y - preset.subtitleVerticalOffset,
                    screen.position.z
                )
                content.add(subtitlePanel)
                renderState.subtitleEntity = subtitlePanel
            }

            // MARK: Async HDRI load
            guard let asset = appState.selectedEnvironmentAsset else {
                renderState.cancelEnvironmentLoad()
                logger.warning("No selectedEnvironmentAsset; using plain immersive screen")
                setLoadingState(.loaded)
                return
            }

            let environmentLoadID = renderState.beginEnvironmentLoad(assetID: asset.id)
            setLoadingState(.loading)

            let access = await appState.environmentCatalogManager.assetAccess(for: asset)
            guard let url = access.url else {
                guard renderState.isCurrentEnvironmentLoad(environmentLoadID, assetID: asset.id) else { return }
                setLoadingState(.failed(access == .temporarilyUnavailable
                    ? PlayerImmersiveTransitionPolicy.temporarilyUnavailableWhilePlaying
                    : HDRISkyboxFailureCopy.missingEnvironmentFile))
                return
            }

            // Fast path: reuse a previously decoded panorama keyed by asset id +
            // live file fingerprint (mtime/size). The cache is purely an accelerator
            // in front of the detached decode — every liveness/cancellation guard
            // below is preserved exactly, so failure/staleness semantics are
            // unchanged whether we hit or miss.
            let cacheKey = HDRIDecodedImageCache.makeKey(assetID: asset.id, url: url)
            let cacheGeneration = HDRIDecodedImageCache.shared.currentGeneration
            let decodedImages: HDRISkyboxDecodedImages
            if let cachedImages = HDRIDecodedImageCache.shared.entry(for: cacheKey) {
                // A superseded load must still bail before applying anything.
                guard renderState.isCurrentEnvironmentLoad(environmentLoadID, assetID: asset.id) else { return }
                decodedImages = cachedImages
            } else {
                // Route through the process-wide serial coordinator: rapid
                // environment switching no longer stacks concurrent 100+ MiB
                // decodes, and an identical in-flight decode is coalesced. The
                // wrapper Task remains the cancellable handle the render state
                // tracks; superseded results are dropped by the isCurrent guards.
                let hdriLoadTask = Task<HDRISkyboxDecodedImages?, Never>(priority: .userInitiated) {
                    await HDRIPanoramaDecodeCoordinator.shared.decodedImages(
                        for: cacheKey,
                        url: url
                    ) { url in
                        Self.loadHDRImages(from: url)
                    }
                }
                renderState.setHDRILoadTask(hdriLoadTask, for: environmentLoadID)

                guard let freshImages = await hdriLoadTask.value else {
                    guard renderState.isCurrentEnvironmentLoad(environmentLoadID, assetID: asset.id) else { return }
                    setLoadingState(.failed(HDRISkyboxFailureCopy.decodeFailure))
                    return
                }
                guard renderState.isCurrentEnvironmentLoad(environmentLoadID, assetID: asset.id) else { return }
                // Only cache a decode that belonged to the current live load, and
                // only if no cache invalidation (memory pressure / Reset All Data)
                // landed while the decode was in flight.
                HDRIDecodedImageCache.shared.store(
                    freshImages,
                    for: cacheKey,
                    startedAtGeneration: cacheGeneration
                )
                decodedImages = freshImages
            }

            do {
                let backdrop = try await Self.makeBackdrop(decodedImages, asset: asset)
                guard renderState.isCurrentEnvironmentLoad(environmentLoadID, assetID: asset.id) else { return }
                backdropStage.install(backdrop)
                await crossfadeSkybox(
                    skyEntity: backdrop.root,
                    placeholder: placeholder,
                    loadID: environmentLoadID,
                    assetID: asset.id
                )
                guard renderState.isCurrentEnvironmentLoad(environmentLoadID, assetID: asset.id) else { return }
                setLoadingState(.loaded)

            } catch {
                guard renderState.isCurrentEnvironmentLoad(environmentLoadID, assetID: asset.id) else { return }
                let reason = IndexerLogSanitizer.redactedErrorMessage(error)
                logger.error("HDRI environment resource creation failed: \(reason, privacy: .private)")
                setLoadingState(.failed(HDRISkyboxFailureCopy.resourceFailure))
            }

        } update: { content, attachments in
            backdropStage.attachPanel(attachments.entity(for: RoomSwitchPanel.id))
            if let dock = renderState.videoDock, let screen = renderState.cinemaScreen {
                // The dock keeps the screen's full frame; the mesh is the fitted picture.
                let frame = screenFrame(screenSizePreset)
                ImmersiveVideoDock.update(dock, screen: screen, width: frame.x, height: frame.y)
            }
            if let screen = renderState.cinemaScreen {
                fitPicture(on: screen, preset: screenSizePreset,
                           aspect: RoomScreenPicture.aspect(videoSize: engine.videoSize.width, engine.videoSize.height))
            }
            let native = appState.isNativePlayerExpanded
            renderState.controlsAnchor?.isEnabled = !native
            renderState.tapCatcher?.isEnabled = !native
            renderState.subtitleEntity?.isEnabled = !native
            // MARK: Cinema screen material (cached — only rebuild when source changes)
            if let screen = renderState.cinemaScreen {
                let currentSourceID: ObjectIdentifier? = {
                    if native { return nil }
                    if let r = appState.activeVideoRenderer { return ObjectIdentifier(r) }
                    if let p = appState.activeAVPlayer { return ObjectIdentifier(p) }
                    return nil
                }()

                if currentSourceID != renderState.lastMaterialSourceID {
                    if native {
                        screen.model?.materials = [SimpleMaterial(color: .black, isMetallic: false)]
                    } else if let renderer = appState.activeVideoRenderer {
                        screen.model?.materials = [VideoMaterial(videoRenderer: renderer)]
                        screen.isEnabled = true
                    } else if let player = appState.activeAVPlayer {
                        screen.model?.materials = [VideoMaterial(avPlayer: player)]
                        screen.isEnabled = true
                    } else {
                        // No system video source (compatibility engine plays in the
                        // flat window): hide the in-space screen rather than parking
                        // a black plane in front of the viewer.
                        screen.isEnabled = false
                    }
                    renderState.lastMaterialSourceID = currentSourceID
                }
            }

            if let screen = renderState.cinemaScreen {
                placeScreen(screen, preset: screenSizePreset)
            }

            let projecting = backdropStage.project(engine.picturePresentation, screen: renderState.cinemaScreen,
                state: appState, tracker: headTracker, catcher: renderState.tapCatcher)
            if !projecting, let tapCatcher = renderState.tapCatcher,
               let screen = renderState.cinemaScreen {
                tapCatcher.isEnabled = screen.isEnabled
                let preset = screenSizePreset
                let size = renderState.pictureSurface?.size ?? .zero
                updateTapCatcher(tapCatcher, for: screen, width: max(preset.width, size.x), height: max(preset.height, size.y))
            }
            if let tapCatcher = renderState.tapCatcher {
                ImmersiveTapCatcherAccessibility.apply(
                    to: tapCatcher,
                    isShowingControls: isShowingImmersiveControls
                )
            }

            if projecting {
                backdropStage.projection.attach(attachments.entity(for: ImmersiveBitmapCaptions.id),
                    canvasMetres: physicalMetrics.convert(ImmersiveBitmapCaptions.canvas, to: .meters))
            } else if let picture = renderState.cinemaScreen, let surface = renderState.pictureSurface {
                surface.attachCaptions(attachments.entity(for: ImmersiveBitmapCaptions.id), to: picture,
                    canvasMetres: physicalMetrics.convert(ImmersiveBitmapCaptions.canvas, to: .meters))
            }
            // MARK: Subtitle position tracking
            if let subEnt = attachments.entity(for: "immersiveSubtitle"),
               let screen = renderState.cinemaScreen {
                let point = physicalMetrics.convert(CGSize(width: 1, height: 1), to: .meters)
                if projecting {
                    backdropStage.projection.placeRibbon(subEnt, designWidth: screenSizePreset.subtitleMaxWidth,
                                                         metresPerPoint: point.width)
                } else if let surface = renderState.pictureSurface {
                    let scale = surface.ribbonScale(maxWidth: screenSizePreset.subtitleMaxWidth, metresPerPoint: point.width)
                    surface.placeRibbon(subEnt, on: screen, preferredScale: scale)
                }
                renderState.subtitleEntity = subEnt
            }

            if let screen = renderState.cinemaScreen {
                screen.isEnabled = !projecting && !native && (appState.activeAVPlayer != nil || appState.activeVideoRenderer != nil)
            }
            renderState.tapCatcher?.isEnabled = !native
            renderState.subtitleEntity?.isEnabled = !native

            // MARK: Controls placement
            // Placed in front of the seat each time the bar is revealed, then
            // left alone (see `RoomControlsPlacement`).
            if let anchor = renderState.controlsAnchor {
                let panel = attachments.entity(for: "playerControls")
                ImmersiveControlsAttachment.synchronize(panel, under: anchor)
                if let panel, panel.parent === anchor {
                    RoomControlsPlacement.hang(panel, height: Float(roomControlsHeight))
                }
                if renderState.placesControls(isShowing: isShowingImmersiveControls, entry: headTracker.entryTransform) {
                    let head = headTracker.headTransform
                    let picture = renderState.cinemaScreen.flatMap { $0.isEnabled ? $0.visualBounds(relativeTo: nil) : nil }
                    let pose = RoomControlsPlacement.pose(
                        eye: headTracker.isTracking ? SIMD3(head.columns.3.x, head.columns.3.y, head.columns.3.z) : nil,
                        headForward: ImmersiveControlsPolicy.safeHorizontalForward(from: head.columns.2),
                        screenCenter: picture?.center, screenBottomY: picture?.min.y)
                    anchor.position = pose.position
                    anchor.orientation = pose.orientation
                    anchor.scale = SIMD3(repeating: pose.scale)
                    roomPanelSpace.offer(RoomControlsPlacement.panelHeight(elevation: pose.elevation))
                }
            }

        } attachments: {
            Attachment(id: RoomSwitchPanel.id) { RoomSwitchPanel(presentation: backdropStage.presentation) }
            Attachment(id: "playerControls") {
                ImmersiveControlsAttachmentContent(isVisible: isShowingImmersiveControls && !appState.isNativePlayerExpanded,
                                                   allowsContextualControls: !appState.isNativePlayerExpanded,
                                                   usesWideCinemaDeck: true, space: roomPanelSpace)
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in
                        roomControlsHeight = physicalMetrics.convert(height, to: .meters)
                    }
            }

            Attachment(id: "loadingIndicator") {
                switch loadingState {
                case .loading:
                    loadingView
                case .failed(let message):
                    errorView(message: message)
                case .loaded:
                    EmptyView()
                }
            }

            Attachment(id: ImmersiveBitmapCaptions.id) {
                ImmersiveBitmapCaptions()
            }

            Attachment(id: "immersiveSubtitle") {
                ImmersiveScreenCaptions(baseFontSize: screenSizePreset.subtitleFontSize,
                    fallbackFontSize: subtitleFontSize, maxWidth: screenSizePreset.subtitleMaxWidth, anchorsBottom: true)
            }
        }
        .gesture(
            TapGesture()
                .targetedToAnyEntity()
                .onEnded { value in
                    guard ImmersiveControlsPolicy.shouldToggleControls(
                        hit: value.entity, catcher: renderState.tapCatcher,
                        visible: isShowingImmersiveControls, revealedAt: controlsRevealedAt
                    ) else { return }
                    NotificationCenter.default.post(name: .immersiveTapCatcherDidFire, object: nil)
                }
        )
        .modifier(RoomSwitchHost(stage: backdropStage, tracker: headTracker, screen: { renderState.cinemaScreen }))
        // A seat in the cinema moves the film, so the deck is put below it again.
        .onChange(of: backdropStage.presentation.guest?.face) { _, _ in renderState.placedControls = false }
        .preferredSurroundingsEffect(.systemDark)
        .onReceive(NotificationCenter.default.publisher(for: .immersiveTapCatcherDidFire)) { _ in
            if !isShowingImmersiveControls { controlsRevealedAt = ProcessInfo.processInfo.systemUptime }
            isShowingImmersiveControls.toggle()
            headTracker.isIdle = !isShowingImmersiveControls
            scheduleAutoDismiss()
        }
        .onReceive(NotificationCenter.default.publisher(for: .immersiveControlCycleScreenSize)) { _ in
            cycleScreenSize()
            scheduleAutoDismiss()
        }
        #if canImport(UIKit)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            // Decoded panoramas are the largest reclaimable buffers this view
            // holds; drop them under memory pressure. The current environment
            // simply re-decodes on next entry (cache miss).
            HDRIDecodedImageCache.shared.removeAll()
        }
        #endif
        .onChange(of: engine.isPlaying) { _, _ in
            // Paused: keep the panel; playing again: count down from now.
            scheduleAutoDismiss()
        }
        .onChange(of: accessibilityVoiceOverEnabled) { _, isRunning in
            // The auto-dismiss guards are only consulted when a timer is
            // *scheduled*. Turning VoiceOver on mid-session left an already-armed
            // timer running, so the panel still vanished ~10s later and took the
            // space's only interface with it. Re-scheduling cancels that task;
            // the VoiceOver guard then declines to re-arm.
            //
            // Turning it back OFF needs the mirror: without re-scheduling here,
            // no timer is ever armed again and the panel stays pinned open for
            // the rest of the session.
            if isRunning {
                isShowingImmersiveControls = true
                // The panel is head-anchored, so it must track at full rate while
                // visible; `onAppear` left this idle when controls started hidden.
                headTracker.isIdle = false
            }
            scheduleAutoDismiss()
        }
        .onChange(of: isShowingImmersiveControls) { _, isShowing in
            guard !isShowing else { return }
            // The controls panel owns the drag gesture. If the panel goes away
            // mid-scrub — a tap-catcher fire toggles it off, say — its gesture
            // never delivers `onEnded`, so `.immersiveControlScrubEnded` is never
            // posted and the bracket never closes. Left stuck, the scrub guard in
            // `scheduleAutoDismiss` would block auto-dismiss for the rest of the
            // session. Closing it here makes the panel's disappearance the
            // backstop, exactly as the windowed scrubber's `onDisappear` does.
            isScrubbingImmersiveControls = false
        }
        .onReceive(NotificationCenter.default.publisher(for: .immersiveControlScrubBegan)) { _ in
            isScrubbingImmersiveControls = true
            // Setting the flag alone was inert: the guard is only consulted when
            // a timer is *scheduled*, so a timer already armed before the drag
            // began kept running and still hid the panel mid-pinch. Re-scheduling
            // cancels that in-flight task, and the scrub guard then declines to
            // re-arm it until the bracket closes.
            scheduleAutoDismiss()
        }
        .onReceive(NotificationCenter.default.publisher(for: .immersiveControlScrubEnded)) { _ in
            isScrubbingImmersiveControls = false
            scheduleAutoDismiss()
        }
        .onImmersiveControlActivity {
            scheduleAutoDismiss()
        }
        .onChange(of: controlPreferencesData) { _, _ in
            scheduleAutoDismiss()
        }
        .task {
            roomAudioSceneID = await appState.spatialAudioManager.attachConnectedRoomScene()
        }
        .onAppear {
            immersiveAppearance = appState.immersiveSpaceDidAppear(.hdriSkybox)
            appState.spatialAudioManager.enterImmersiveMode()
            // Hidden means unreachable under VoiceOver — start the panel visible.
            if ImmersiveControlsPolicy.initialControlsVisibility(
                isVoiceOverRunning: accessibilityVoiceOverEnabled
            ) {
                isShowingImmersiveControls = true
            }
            // Controls start hidden, so begin in the idle (slow, ~500 ms) poll
            // cadence instead of publishing head transforms at 60 Hz. The tap
            // handler flips this to false while controls are visible.
            headTracker.isIdle = !isShowingImmersiveControls
            headTracker.start()
            Task { await loadSubtitleAppearance() }
        }
        .onDisappear {
            if let roomAudioSceneID { appState.spatialAudioManager.releaseRoomScene(roomAudioSceneID) }
            roomAudioSceneID = nil
            appState.retireImmersiveSpace(appearance: immersiveAppearance)
            immersiveAppearance = nil
            headTracker.stop()
            renderState.reset()
        }
    }

    /// The panorama's own screen, or the opening of the cinema shown in its place.
    private func screenFrame(_ preset: ScreenSizePreset) -> SIMD2<Float> {
        backdropStage.presentation.guest?.face.size ?? [preset.width, preset.height]
    }

    /// A VideoMaterial fills its whole plane, so the plane takes the movie's shape.
    private func fitPicture(on screen: ModelEntity, preset: ScreenSizePreset, aspect: Float?) {
        let surface = RoomPictureSurface(face: screenFrame(preset), aspect: aspect,
            picture: engine.picturePresentation, enabled: !appState.isNativePlayerExpanded,
            depth: backdropStage.presentation.guest?.seat.distance ?? preset.distance)
        if surface.needsNewMesh(after: renderState.pictureSurface) { screen.model?.mesh = surface.mesh() }
        renderState.pictureSurface = surface
    }

    // MARK: - Screen Size Cycling

    private func cycleScreenSize() {
        let newPreset = screenSizePreset.next
        let preferences = engine.picturePresentation.screen
        guard let room = preferences.room, room.kind == .open else { return }
        var change = preferences.value
        change.panoramaPreset = newPreset.rawValue
        preferences.apply(change, in: room)

        guard let screen = renderState.cinemaScreen else { return }

        // Regenerate mesh for new dimensions.
        fitPicture(on: screen, preset: newPreset,
                   aspect: RoomScreenPicture.aspect(videoSize: engine.videoSize.width, engine.videoSize.height))

        placeScreen(screen, preset: newPreset, presetChanged: true)
    }

    /// Where a panorama's own screen stands for the pose the room is laid out from.
    static func screenPlace(entry: simd_float4x4?, distance: Float) -> (center: SIMD3<Float>, rotation: simd_quatf) {
        let head = entry?.columns.3
        let eye = head.map { SIMD3($0.x, $0.y, $0.z) } ?? RoomControlsPlacement.fallbackEye
        let forward = entry.map { ImmersiveControlsPolicy.safeHorizontalForward(from: $0.columns.2) } ?? [0, 0, -1]
        let center = eye + forward * distance
        return (center, RoomControlsPlacement.facing(eye, from: center))
    }

    private func placeScreen(_ screen: ModelEntity, preset: ScreenSizePreset, presetChanged: Bool = false) {
        guard let surface = renderState.pictureSurface else { return }
        if let face = backdropStage.presentation.guest?.face {
            // The panorama's own face stays authored: the next room is still fitted to it.
            let target = Transform(scale: .one, rotation: surface.orientation(from: face.orientation),
                                   translation: face.center + face.orientation.act(surface.pose.offset))
            guard renderState.lastPlacement != target else { return }
            renderState.lastPlacement = target
            screen.transform = target
            return
        }
        let (center, rotation) = Self.screenPlace(entry: headTracker.entryTransform, distance: preset.distance)
        let target = Transform(scale: .one, rotation: surface.orientation(from: rotation),
                               translation: center + rotation.act(surface.pose.offset))
        guard renderState.lastPlacement != target else { return }
        renderState.lastPlacement = target
        backdropStage.authoredFace = .init(center: center, orientation: rotation, size: [preset.width, preset.height])
        if let duration = ScreenSizePreset.moveDuration(presetChanged: presetChanged, reduceMotion: accessibilityReduceMotion) {
            screen.move(to: target, relativeTo: nil, duration: duration)
        } else {
            screen.transform = target
        }
    }

    private func updateTapCatcher(_ tapCatcher: Entity, for screen: Entity, width: Float, height: Float) {
        // Regenerate the collision shape + component only when the driving
        // dimensions change (screen preset cycling). Every other update just
        // repositions the (transform-only) tap catcher — building a fresh
        // ShapeResource + CollisionComponent every frame was pure churn.
        if width != renderState.lastTapCatcherWidth
            || height != renderState.lastTapCatcherHeight
            || renderState.tapCatcherShape == nil {
            let tapShape = ShapeResource.generateBox(
                size: ImmersiveControlsPolicy.tapCatcherSize(screenWidth: width, screenHeight: height)
            )
            renderState.tapCatcherShape = tapShape
            renderState.lastTapCatcherWidth = width
            renderState.lastTapCatcherHeight = height
            tapCatcher.components.set(CollisionComponent(shapes: [tapShape], mode: .trigger, filter: .default))
        }
        let screenPosition = screen.position(relativeTo: nil)
        let screenOrientation = screen.orientation(relativeTo: nil)
        tapCatcher.position = ImmersiveControlsPolicy.tapCatcherPosition(
            forScreenPosition: screenPosition,
            screenOrientation: screenOrientation
        )
        tapCatcher.orientation = screenOrientation
    }

    // MARK: - Auto-Dismiss

    /// Schedules auto-hide of controls after the policy-defined interval.
    /// Any user interaction resets the timer.
    private func scheduleAutoDismiss() {
        renderState.autoDismissTask?.cancel()
        guard isShowingImmersiveControls else { return }
        guard let delay = controlPreferences.autoHideDelay else { return }
        // The panel is the only reachable interface in the space under VoiceOver;
        // timing it out would strand the user.
        guard ImmersiveControlsPolicy.shouldAutoDismissControls(
            isVoiceOverRunning: accessibilityVoiceOverEnabled,
            isChoosingTrack: engine.hasOpenImmersiveControlPanel,
            isPaused: !engine.isPlaying
        ) else { return }
        renderState.autoDismissTask = Task {
            try? await Task.sleep(
                for: ImmersiveControlsPolicy.autoDismissDelay(
                    isScrubbing: isScrubbingImmersiveControls,
                    normalDelay: delay
                )
            )
            guard !Task.isCancelled, !engine.hasOpenImmersiveControlPanel else { return }
            performOptionalAnimation(.easeInOut(duration: 0.25)) {
                isShowingImmersiveControls = false
            }
            headTracker.isIdle = true
        }
    }

    @MainActor
    private func setLoadingState(_ state: LoadingState) {
        guard loadingState != state else { return }
        loadingState = state
    }

    private func performOptionalAnimation(_ animation: Animation, updates: () -> Void) {
        if accessibilityReduceMotion {
            updates()
        } else {
            withAnimation(animation, updates)
        }
    }

    @MainActor
    private func loadSubtitleAppearance() async {
        let storedSize = try? await appState.settingsManager.playerSubtitleFontSize()
        guard !Task.isCancelled else { return }
        subtitleFontSize = SubtitleSettingsPolicy.resolvedSavedFontSize(storedSize)
    }

    // MARK: - Loading / Error Views

    @MainActor
    private func crossfadeSkybox(
        skyEntity: Entity,
        placeholder: ModelEntity,
        loadID: UUID,
        assetID: String
    ) async {
        // visionOS 27 renders an OpacityComponent-carrying opaque closed sphere
        // as transparent, so the previous two-sphere opacity crossfade (fading
        // the sky in while fading the placeholder out) doubled and flickered.
        // Keep the outer sky sphere fully opaque and dissolve only the inner
        // placeholder shell via its own material alpha, so at most one closed
        // sphere is ever transparent (Finding 4). `skyEntity` is intentionally
        // left untouched — it is already opaque and in place behind the shell.
        _ = skyEntity

        guard !accessibilityReduceMotion else {
            placeholder.removeFromParent()
            return
        }

        for step in 1...HDRISkyboxTransitionPolicy.fadeStepCount {
            guard renderState.isCurrentEnvironmentLoad(loadID, assetID: assetID) else { return }
            try? await Task.sleep(nanoseconds: HDRISkyboxTransitionPolicy.fadeStepDelayNanoseconds)
            guard !Task.isCancelled,
                  renderState.isCurrentEnvironmentLoad(loadID, assetID: assetID) else { return }

            let progress = HDRISkyboxTransitionPolicy.fadeProgress(step: step)
            applyPlaceholderOpacity(placeholder, max(0, 1 - progress))
        }

        placeholder.removeFromParent()
    }

    /// Dissolves the inner placeholder shell by baking the alpha into its own
    /// (untextured) material, avoiding an entity `OpacityComponent` that would
    /// render the opaque closed sphere transparent on visionOS 27 (Finding 4).
    private func applyPlaceholderOpacity(_ placeholder: ModelEntity, _ opacity: Float) {
        var material = UnlitMaterial()
        material.color = .init(tint: .init(red: 0.02, green: 0.02, blue: 0.04, alpha: CGFloat(opacity)))
        placeholder.model?.materials = [material]
    }

    private var loadingView: some View {
        VStack(spacing: 12) {
            ProgressView()
                .tint(.white)
            Text("Loading environment…")
                .font(.callout)
                .foregroundStyle(.white.opacity(0.7))
        }
        .padding(24)
        .glassBackgroundEffect()
    }

    private func errorView(message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.title2)
                .foregroundStyle(.yellow)
            Text("Environment Issue")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.white)
            Text(message)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.7))
                .multilineTextAlignment(.center)
            Button {
                NotificationCenter.default.post(name: .immersiveControlDismiss, object: nil)
            } label: {
                Text("Exit Environment")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: VPPillShape())
            }
            .buttonStyle(.plain)
            .hoverEffect(.highlight)
            .padding(.top, 4)
        }
        .padding(24)
        .frame(maxWidth: 320)
        .glassBackgroundEffect()
    }

    // MARK: - HDRI Image Loading

    static func makeBackdrop(_ decodedImages: HDRISkyboxDecodedImages, asset: EnvironmentAsset) async throws -> RoomBackdrop {
        let yawRadians = (asset.hdriYawOffset ?? 0) * (.pi / 180.0)

        let root = Entity()
        let floor = Entity()
        root.addChild(floor)
        // MARK: Sky sphere
        let skyMesh = MeshResource.generateSphere(radius: 1000)
        // Use the HDR color semantic only for genuine HDR panoramas.
        // SDR PNG/JPEG panoramas use `.color`, which stops them from
        // rendering too dark/washed through the HDR tone path (Finding 3).
        let texture = try await TextureResource(
            image: decodedImages.sky,
            options: .init(semantic: decodedImages.isHDR ? .hdrColor : .color)
        )
        try Task.checkCancellation()

        var skyMaterial = UnlitMaterial()
        skyMaterial.color = .init(texture: .init(texture))

        // The sky is the outer closed sphere and stays fully opaque: on
        // visionOS 27 an OpacityComponent would render it transparent.
        // The crossfade dissolves only the inner placeholder shell so at
        // most one closed sphere is ever transparent (Finding 4).
        let skyEntity = ModelEntity(mesh: skyMesh, materials: [skyMaterial])
        skyEntity.scale *= SIMD3<Float>(x: -1, y: 1, z: 1)
        if yawRadians != 0 {
            skyEntity.orientation = simd_quatf(angle: yawRadians, axis: [0, 1, 0])
        }
        skyEntity.name = "hdri-sky"
        root.addChild(skyEntity)

        // MARK: IBL
        // We render our own sky sphere above, so the IBL resource only
        // needs its lighting cubemaps — not a second full skybox. On the
        // visionOS 27 SDK, adopt the skybox-discarding options initializer
        // to drop that duplicate GPU allocation. The `#if compiler` gate
        // keeps the source compiling against the 26.x SDK (whose
        // EnvironmentResource has no `SkyboxMode` / options initializer),
        // and `#available` guards the 27-only symbol at runtime (Finding 3).
        let environmentResource: EnvironmentResource
        #if compiler(>=6.4)
        if #available(visionOS 27.0, *) {
            let options = EnvironmentResource.CreateOptions(skyboxMode: .discard)
            environmentResource = try await EnvironmentResource(
                equirectangular: decodedImages.imageBasedLighting,
                options: options
            )
        } else {
            environmentResource = try await EnvironmentResource(
                equirectangular: decodedImages.imageBasedLighting
            )
        }
        #else
        environmentResource = try await EnvironmentResource(
            equirectangular: decodedImages.imageBasedLighting
        )
        #endif
        try Task.checkCancellation()
        let iblEntity = Entity()
        iblEntity.name = "hdri-ibl"
        if yawRadians != 0 {
            iblEntity.orientation = simd_quatf(angle: yawRadians, axis: [0, 1, 0])
        }
        iblEntity.components.set(ImageBasedLightComponent(
            source: .single(environmentResource),
            intensityExponent: 1.0
        ))
        root.addChild(iblEntity)

        // MARK: Ground plane
        let groundMaterial = SimpleMaterial(
            color: .init(red: 0.02, green: 0.02, blue: 0.02, alpha: 0.3),
            roughness: 0.9,
            isMetallic: false
        )
        let ground = ModelEntity(
            mesh: .generatePlane(width: 20, depth: 20),
            materials: [groundMaterial]
        )
        ground.name = "hdri-ground"
        ground.components.set(ImageBasedLightReceiverComponent(imageBasedLight: iblEntity))
        floor.addChild(ground)

        // MARK: Ambient floor rim
        let rimMesh = MeshResource.generatePlane(width: 22, depth: 22)
        var rimMat = UnlitMaterial()
        rimMat.color = .init(tint: .init(red: 0.15, green: 0.12, blue: 0.08, alpha: 0.06))
        let rimEntity = ModelEntity(mesh: rimMesh, materials: [rimMat])
        rimEntity.name = "hdri-floor-rim"
        rimEntity.position.y = HDRISkyboxGroundPolicy.ambientRimY
        floor.addChild(rimEntity)

        return RoomBackdrop(root: root, sky: skyEntity, floor: floor)
    }

    nonisolated static func loadHDRImages(from url: URL) -> HDRISkyboxDecodedImages? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            logger.error("Could not create image source for \(url.lastPathComponent, privacy: .private)")
            return nil
        }

        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = Self.intImageProperty(properties[kCGImagePropertyPixelWidth]),
              let height = Self.intImageProperty(properties[kCGImagePropertyPixelHeight]),
              case .hdri(let isHDR) = EnvironmentImportValidationPolicy.classify(
                extension: url.pathExtension
              ),
              HDRISkyboxImagePolicy.permitsSource(width: width, height: height, isHDR: isHDR) else {
            logger.error("Refusing to decode an environment image outside the resource budget: \(url.lastPathComponent, privacy: .private)")
            return nil
        }

        let skyMaximumDimension = EnvironmentPanoramaResourcePolicy.maximumImmersiveDimension(
            isHDR: isHDR
        )
        guard let sky = createBoundedThumbnail(
            from: source,
            maximumDimension: skyMaximumDimension,
            maximumByteCount: HDRISkyboxImagePolicy.maximumDecodedByteCount,
            shouldAllowFloat: isHDR
        ) else {
            logger.error("Could not create a bounded sky image at \(url.lastPathComponent, privacy: .private)")
            return nil
        }
        guard !Task.isCancelled else { return nil }

        // Derive the IBL image by downscaling the already-decoded sky rather than
        // running a second ImageIO thumbnail pass over the source file. This
        // halves ImageIO work and removes the second (uncancellable) decode. If
        // the CGContext downscale can't be built (e.g. an unsupported float
        // format), fall back to the original source thumbnail so HDR lighting is
        // never regressed.
        let imageBasedLighting: CGImage
        if let derivedIBL = downscaledIBLImage(from: sky, isHDR: isHDR) {
            imageBasedLighting = derivedIBL
        } else if let fallbackIBL = createBoundedThumbnail(
            from: source,
            maximumDimension: HDRISkyboxImagePolicy.maximumIBLDimension,
            maximumByteCount: HDRISkyboxImagePolicy.maximumIBLDecodedByteCount,
            shouldAllowFloat: isHDR
        ) {
            imageBasedLighting = fallbackIBL
        } else {
            logger.error("Could not create a bounded lighting image at \(url.lastPathComponent, privacy: .private)")
            return nil
        }

        return HDRISkyboxDecodedImages(sky: sky, imageBasedLighting: imageBasedLighting, isHDR: isHDR)
    }

    /// Downscales the already-decoded sky `CGImage` into a bounded IBL source via
    /// a single `CGContext`, avoiding a second `CGImageSourceCreateThumbnailAtIndex`
    /// pass over the file. HDR panoramas render into an extended-range float
    /// context so highlight energy survives; SDR panoramas use an 8-bit sRGB
    /// context. Returns nil (so the caller can fall back) if the context can't be
    /// built or the result exceeds the IBL byte budget.
    nonisolated private static func downscaledIBLImage(from sky: CGImage, isHDR: Bool) -> CGImage? {
        guard !Task.isCancelled else { return nil }
        let maximumDimension = HDRISkyboxImagePolicy.maximumIBLDimension
        let sourceWidth = sky.width
        let sourceHeight = sky.height
        guard sourceWidth > 0, sourceHeight > 0, maximumDimension > 0 else { return nil }

        let largestSide = max(sourceWidth, sourceHeight)
        let scale = largestSide > maximumDimension
            ? Double(maximumDimension) / Double(largestSide)
            : 1.0
        let targetWidth = max(1, Int((Double(sourceWidth) * scale).rounded()))
        let targetHeight = max(1, Int((Double(sourceHeight) * scale).rounded()))

        let context: CGContext?
        if isHDR {
            let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB) ?? CGColorSpaceCreateDeviceRGB()
            let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
                | CGBitmapInfo.floatComponents.rawValue
                | CGBitmapInfo.byteOrder32Little.rawValue
            context = CGContext(
                data: nil,
                width: targetWidth,
                height: targetHeight,
                bitsPerComponent: 32,
                bytesPerRow: 0,
                space: space,
                bitmapInfo: bitmapInfo
            )
        } else {
            let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            context = CGContext(
                data: nil,
                width: targetWidth,
                height: targetHeight,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        }
        guard let context else { return nil }
        context.interpolationQuality = .high
        context.draw(sky, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
        guard let image = context.makeImage(),
              EnvironmentPanoramaResourcePolicy.permitsDecodedImage(
                width: image.width,
                height: image.height,
                bytesPerRow: image.bytesPerRow,
                maximumDimension: maximumDimension,
                maximumByteCount: HDRISkyboxImagePolicy.maximumIBLDecodedByteCount
              ) else {
            return nil
        }
        return image
    }

    nonisolated private static func createBoundedThumbnail(
        from source: CGImageSource,
        maximumDimension: Int,
        maximumByteCount: Int,
        shouldAllowFloat: Bool
    ) -> CGImage? {
        guard !Task.isCancelled else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
            kCGImageSourceShouldAllowFloat: shouldAllowFloat,
            kCGImageSourceThumbnailMaxPixelSize: maximumDimension,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              EnvironmentPanoramaResourcePolicy.permitsDecodedImage(
                width: image.width,
                height: image.height,
                bytesPerRow: image.bytesPerRow,
                maximumDimension: maximumDimension,
                maximumByteCount: maximumByteCount
              ) else {
            return nil
        }
        return image
    }

    nonisolated private static func intImageProperty(_ value: Any?) -> Int? {
        if let intValue = value as? Int {
            return intValue
        }
        if let number = value as? NSNumber {
            return number.intValue
        }
        return nil
    }
}
#endif
