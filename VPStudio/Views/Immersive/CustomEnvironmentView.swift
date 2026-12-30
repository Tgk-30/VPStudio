#if os(visionOS)
import os
import Foundation
import SwiftUI
import RealityKit

private let logger = Logger(subsystem: "com.vpstudio.app", category: "CustomEnvironment")

enum CustomEnvironmentFailureCopy {
    static let missingEnvironmentFile = "The selected environment file is missing. Playing on a plain screen."
    static let resourceFailure = "The environment failed to load. Playing on a plain screen."
}

private final class CustomEnvironmentRenderState {
    var cinemaScreen: ModelEntity?
    /// The movie, aspect-fitted on the screen's face (see `RoomScreenPicture`).
    var picture: ModelEntity?
    var pictureSurface: RoomPictureSurface?
    var videoDock: Entity?
    var controlsAnchor: Entity?
    var tapCatcher: Entity?
    var lastMaterialSourceID: ObjectIdentifier?
    var lastTapCatcherSize: SIMD3<Float>?
    /// The bar is placed once each time it is revealed (see `RoomControlsPlacement`).
    var placedControls = false
    var subtitleEntity: Entity?
    var autoDismissTask: Task<Void, Never>?
    /// Accessibility activation of the tap catcher (journey J29).
    var tapCatcherActivation: EventSubscription?
    var activeEnvironmentAssetID: String?
    var activeEnvironmentLoadID: UUID?

    func beginEnvironmentLoad(assetID: String) -> UUID {
        let loadID = UUID()
        activeEnvironmentAssetID = assetID
        activeEnvironmentLoadID = loadID
        cinemaScreen = nil
        subtitleEntity = nil
        lastMaterialSourceID = nil
        dropPicture()
        return loadID
    }

    func isCurrentEnvironmentLoad(_ loadID: UUID, assetID: String) -> Bool {
        activeEnvironmentLoadID == loadID && activeEnvironmentAssetID == assetID
    }

    func cancelEnvironmentLoad() {
        activeEnvironmentAssetID = nil
        activeEnvironmentLoadID = nil
        cinemaScreen = nil
        subtitleEntity = nil
        lastMaterialSourceID = nil
        dropPicture()
    }

    func dropPicture() {
        picture?.removeFromParent()
        picture = nil
        pictureSurface = nil
    }

    func reset() {
        autoDismissTask?.cancel()
        autoDismissTask = nil
        cinemaScreen = nil
        dropPicture()
        videoDock = nil
        controlsAnchor = nil
        tapCatcher = nil
        subtitleEntity = nil
        lastMaterialSourceID = nil
        activeEnvironmentAssetID = nil
        activeEnvironmentLoadID = nil
    }
}

struct CustomEnvironmentView: View {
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
    @State private var isShowingImmersiveControls = false
    @State private var controlsRevealedAt: TimeInterval = -.infinity
    /// True between `.immersiveControlScrubBegan` and `…ScrubEnded`, so the
    /// panel cannot auto-dismiss mid-drag.
    @State private var isScrubbingImmersiveControls = false
    @State private var renderState = CustomEnvironmentRenderState()
    @State private var loadingState: LoadingState = .loading
    @State private var subtitleFontSize: Double = 24
    @State private var roomAudioSceneID: String?
    /// This room's appearance, so only it retires the space it opened.
    @State private var immersiveAppearance: UInt64?

    enum LoadingState: Equatable {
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
            setLoadingState(.loading)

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
            updateTapCatcher(
                tapCatcher,
                screenPosition: SIMD3<Float>(0, ImmersiveControlsPolicy.fallbackEyeHeight, -4),
                screenOrientation: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1),
                width: ScreenSizePreset.personal.width,
                height: ScreenSizePreset.personal.height
            )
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

            if let loadingPanel = attachments.entity(for: "loadingIndicator") {
                loadingPanel.position = SIMD3<Float>(0, 1.6, -4)
                content.add(loadingPanel)
            }

            guard let selected = appState.selectedEnvironmentAsset else {
                renderState.cancelEnvironmentLoad()
                logger.warning("No selectedEnvironmentAsset — space opened prematurely?")
                let fallbackScreen = makeFallbackScreen()
                content.add(fallbackScreen)
                renderState.cinemaScreen = fallbackScreen
                attachSubtitlePanelIfNeeded(from: attachments, to: &content)
                setLoadingState(.loaded)
                return
            }
            let environmentLoadID = renderState.beginEnvironmentLoad(assetID: selected.id)
            setLoadingState(.loading)

            let access = await appState.environmentCatalogManager.assetAccess(for: selected)
            guard let url = access.url else {
                guard renderState.isCurrentEnvironmentLoad(environmentLoadID, assetID: selected.id) else { return }
                logger.warning("Environment file could not be read; keeping the plain screen.")
                let fallbackScreen = makeFallbackScreen()
                content.add(fallbackScreen)
                renderState.cinemaScreen = fallbackScreen
                attachSubtitlePanelIfNeeded(from: attachments, to: &content)
                setLoadingState(.failed(access == .temporarilyUnavailable
                    ? PlayerImmersiveTransitionPolicy.temporarilyUnavailableWhilePlaying
                    : CustomEnvironmentFailureCopy.missingEnvironmentFile))
                return
            }
            guard renderState.isCurrentEnvironmentLoad(environmentLoadID, assetID: selected.id) else { return }

            do {
                let entity = try await Entity(contentsOf: url)
                guard renderState.isCurrentEnvironmentLoad(environmentLoadID, assetID: selected.id) else { return }
                BakedLightmapMaterials.showUnlit(in: entity)
                let discoveredScreen = findScreenEntity(in: entity)
                let scenery = Entity()
                scenery.addChild(entity)
                backdropStage.install(RoomBackdrop(root: scenery), preserving: discoveredScreen)
                let screenDecision = CustomEnvironmentScreenFallbackPolicy.decision(
                    hasDiscoveredScreen: discoveredScreen != nil
                )
                switch screenDecision {
                case .useDiscoveredScreen:
                    guard let screen = discoveredScreen else {
                        assertionFailure("Custom environment screen fallback policy returned discovered without a screen")
                        let fallbackScreen = makeFallbackScreen()
                        content.add(fallbackScreen)
                        renderState.cinemaScreen = fallbackScreen
                        setLoadingState(.loaded)
                        return
                    }
                    renderState.cinemaScreen = screen
                    setLoadingState(.loaded)
                case .useFallbackScreenWithoutError:
                    let fallbackScreen = makeFallbackScreen()
                    content.add(fallbackScreen)
                    renderState.cinemaScreen = fallbackScreen
                    logger.warning("No screen mesh found in custom environment '\(selected.name, privacy: .private)'; \(CustomEnvironmentScreenFallbackPolicy.missingScreenLogSuffix, privacy: .public)")
                    setLoadingState(.loaded)
                }
            } catch {
                guard renderState.isCurrentEnvironmentLoad(environmentLoadID, assetID: selected.id) else { return }
                let reason = IndexerLogSanitizer.redactedErrorMessage(error)
                logger.error("Entity(contentsOf:) failed — \(reason, privacy: .private)")
                let fallbackScreen = makeFallbackScreen()
                content.add(fallbackScreen)
                renderState.cinemaScreen = fallbackScreen
                setLoadingState(.failed(CustomEnvironmentFailureCopy.resourceFailure))
            }

            // MARK: Subtitle attachment
            attachSubtitlePanelIfNeeded(from: attachments, to: &content)

        } update: { content, attachments in
            backdropStage.attachPanel(attachments.entity(for: RoomSwitchPanel.id))
            let pictureAspect = RoomScreenPicture.aspect(videoSize: engine.videoSize.width, engine.videoSize.height)
            let guest = backdropStage.presentation.guest
            if let dock = renderState.videoDock, let screen = guest?.screen ?? renderState.cinemaScreen {
                let face = ImmersiveVideoDock.screenFace(extents: screen.model?.mesh.bounds.extents ?? SIMD3<Float>(6, 3.375, 0))
                ImmersiveVideoDock.update(dock, screen: screen, width: face.x, height: face.y, aspect: pictureAspect)
            }
            let native = appState.isNativePlayerExpanded
            renderState.controlsAnchor?.isEnabled = !native
            renderState.tapCatcher?.isEnabled = !native
            renderState.subtitleEntity?.isEnabled = !native
            // MARK: Cinema screen material (cached)
            if let screen = renderState.cinemaScreen {
                let currentSourceID: ObjectIdentifier? = {
                    if native { return nil }
                    if let r = appState.activeVideoRenderer { return ObjectIdentifier(r) }
                    if let p = appState.activeAVPlayer { return ObjectIdentifier(p) }
                    return nil
                }()

                if currentSourceID != renderState.lastMaterialSourceID {
                    // The room's own mesh is the black backing; the movie goes on
                    // a fitted plane in front of it (stretching it over the
                    // exported mesh left it squeezed or short of the frame).
                    let picture = renderState.picture ?? {
                        // Sized on the first fit below; the material is kept then.
                        let entity = ModelEntity(mesh: .generatePlane(width: 1, height: 1), materials: [])
                        entity.name = "room-picture"
                        content.add(entity)
                        renderState.picture = entity
                        return entity
                    }()
                    if native {
                        screen.model?.materials = [SimpleMaterial(color: .black, isMetallic: false)]
                        picture.isEnabled = false
                    } else if let renderer = appState.activeVideoRenderer {
                        screen.model?.materials = [UnlitMaterial(color: .black)]
                        picture.model?.materials = [VideoMaterial(videoRenderer: renderer)]
                        screen.isEnabled = true
                    } else if let player = appState.activeAVPlayer {
                        screen.model?.materials = [UnlitMaterial(color: .black)]
                        picture.model?.materials = [VideoMaterial(avPlayer: player)]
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
                let showing = !native && (appState.activeAVPlayer != nil || appState.activeVideoRenderer != nil)
                screen.isEnabled = showing && guest == nil && engine.picturePresentation.screen.room?.kind != .open
                updatePicture(on: guest?.screen ?? screen, aspect: pictureAspect, showing: showing)
            }
            let projecting = backdropStage.project(engine.picturePresentation, screen: renderState.picture,
                wall: renderState.cinemaScreen, state: appState, tracker: headTracker, catcher: renderState.tapCatcher)
            if projecting { renderState.cinemaScreen?.isEnabled = false }
            if let tapCatcher = renderState.tapCatcher,
               let screen = renderState.picture, screen.isEnabled {
                let bounds = screen.visualBounds(relativeTo: nil)
                let screenPosition = screen.position(relativeTo: nil)
                updateTapCatcher(
                    tapCatcher,
                    screenPosition: screenPosition,
                    screenOrientation: screen.orientation(relativeTo: nil),
                    width: max(ScreenSizePreset.personal.width, bounds.extents.x),
                    height: max(ScreenSizePreset.personal.height, bounds.extents.y)
                )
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
            } else if let picture = renderState.picture, let surface = renderState.pictureSurface {
                surface.attachCaptions(attachments.entity(for: ImmersiveBitmapCaptions.id), to: picture,
                    canvasMetres: physicalMetrics.convert(ImmersiveBitmapCaptions.canvas, to: .meters))
            }
            if let subEnt = attachments.entity(for: "immersiveSubtitle") {
                attachOrUpdateSubtitlePanel(subEnt, to: &content)
            }
            renderState.tapCatcher?.isEnabled = !native
            renderState.subtitleEntity?.isEnabled = !native

            // MARK: Controls placement
            // Placed in front of the seat each time the bar is revealed, then
            // left alone: a head-following panel swam in front of the movie.
            if let anchor = renderState.controlsAnchor {
                let panel = attachments.entity(for: "playerControls")
                ImmersiveControlsAttachment.synchronize(panel, under: anchor)
                if let panel, panel.parent === anchor {
                    RoomControlsPlacement.hang(panel, height: Float(roomControlsHeight))
                }
                if isShowingImmersiveControls, !renderState.placedControls {
                    let head = headTracker.headTransform
                    let picture = renderState.picture.flatMap { $0.isEnabled ? $0.visualBounds(relativeTo: nil) : nil }
                    let pose = RoomControlsPlacement.pose(
                        eye: headTracker.isTracking ? SIMD3(head.columns.3.x, head.columns.3.y, head.columns.3.z) : nil,
                        headForward: ImmersiveControlsPolicy.safeHorizontalForward(from: head.columns.2),
                        screenCenter: picture?.center, screenBottomY: picture?.min.y)
                    anchor.position = pose.position
                    anchor.orientation = pose.orientation
                    anchor.scale = SIMD3(repeating: pose.scale)
                    roomPanelSpace.offer(RoomControlsPlacement.panelHeight(elevation: pose.elevation))
                    renderState.placedControls = true
                    #if DEBUG && targetEnvironment(simulator)
                    logger.info("QA room controls placed x=\(pose.position.x) y=\(pose.position.y) z=\(pose.position.z)")
                    #endif
                } else if !isShowingImmersiveControls {
                    renderState.placedControls = false
                }
            }

        } attachments: {
            Attachment(id: RoomSwitchPanel.id) { RoomSwitchPanel(presentation: backdropStage.presentation) }
            Attachment(id: "playerControls") {
                ImmersiveControlsAttachmentContent(isVisible: isShowingImmersiveControls && !appState.isNativePlayerExpanded,
                                                   showsScreenSizeControl: false,
                                                   allowsContextualControls: !appState.isNativePlayerExpanded,
                                                   usesWideCinemaDeck: true, space: roomPanelSpace)
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in
                        roomControlsHeight = physicalMetrics.convert(height, to: .meters)
                    }
            }

            Attachment(id: ImmersiveBitmapCaptions.id) {
                ImmersiveBitmapCaptions()
            }

            Attachment(id: "immersiveSubtitle") {
                ImmersiveScreenCaptions(baseFontSize: ScreenSizePreset.cinema.subtitleFontSize,
                    fallbackFontSize: subtitleFontSize, maxWidth: ScreenSizePreset.cinema.subtitleMaxWidth,
                    anchorsBottom: true)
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
            // Custom USDZ environments have a fixed screen mesh — screen cycling is
            // a no-op, but we still reset the auto-dismiss timer for consistency.
            scheduleAutoDismiss()
        }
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
            immersiveAppearance = appState.immersiveSpaceDidAppear(.customEnvironment)
            // A room opened from the browser never passed through the
            // player's open path; its movie's sound belongs to the room too.
            appState.spatialAudioManager.enterImmersiveMode()
            // Hidden means unreachable under VoiceOver — start the panel visible.
            if ImmersiveControlsPolicy.initialControlsVisibility(
                isVoiceOverRunning: accessibilityVoiceOverEnabled
            ) {
                isShowingImmersiveControls = true
            }
            // Controls start hidden, so begin in the idle (slow, ~500 ms) poll
            // cadence rather than publishing head transforms at 60 Hz. The tap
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

    /// Schedules auto-hide of controls after 10 seconds (OpenImmersive pattern).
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

    private func attachSubtitlePanelIfNeeded(
        from attachments: RealityViewAttachments,
        to content: inout RealityViewContent
    ) {
        guard let subtitlePanel = attachments.entity(for: "immersiveSubtitle") else {
            return
        }
        attachOrUpdateSubtitlePanel(subtitlePanel, to: &content)
    }

    private func attachOrUpdateSubtitlePanel(
        _ subtitlePanel: Entity,
        to content: inout RealityViewContent
    ) {
        if backdropStage.projection.active {
            let point = physicalMetrics.convert(CGSize(width: 1, height: 1), to: .meters)
            backdropStage.projection.placeRibbon(subtitlePanel, designWidth: ScreenSizePreset.cinema.subtitleMaxWidth,
                                                 metresPerPoint: point.width)
        } else if let picture = renderState.picture, let surface = renderState.pictureSurface {
            if appState.activeVideoRenderer != nil || appState.activeAVPlayer != nil {
                let point = physicalMetrics.convert(CGSize(width: 1, height: 1), to: .meters)
                let scale = surface.ribbonScale(maxWidth: ScreenSizePreset.cinema.subtitleMaxWidth, metresPerPoint: point.width)
                surface.placeRibbon(subtitlePanel, on: picture, preferredScale: scale)
            } else {
                Self.placeSubtitlePanel(subtitlePanel, on: picture, height: surface.size.y)
            }
        }
        if subtitlePanel.parent == nil {
            content.add(subtitlePanel)
        }
        renderState.subtitleEntity = subtitlePanel
    }

    /// Use the fitted, viewer-facing plane. The authored mesh can be scaled,
    /// tilted or in XZ (Lakeside Cabin), where local Y isn't up at all.
    static func placeSubtitlePanel(_ panel: Entity, on picture: Entity, height: Float) {
        let orientation = picture.orientation(relativeTo: nil)
        let up = orientation.act(SIMD3<Float>(0, 1, 0))
        // Long captions grow upward across the bottom of the movie. Keep
        // those glyphs just in front of the video rather than coplanar.
        let normal = orientation.act(SIMD3<Float>(0, 0, 1))
        panel.position = picture.position(relativeTo: nil)
            - up * (height / 2 + CustomEnvironmentScreenFallbackPolicy.subtitleBottomGap)
            + normal * RoomScreenPicture.lift
        panel.orientation = orientation
    }

    /// Scan the USDZ hierarchy to find the mesh intended to be the movie screen.
    /// The shared traversal is iterative and bounded because imported RealityKit
    /// graphs are untrusted even after native parsing succeeds.
    private func findScreenEntity(in root: Entity) -> ModelEntity? {
        let result = CustomEnvironmentEntityTraversal.findScreenEntity(in: root)
        switch result.termination {
        case .completed:
            if let entity = result.entity {
                logger.info("Anchored video to bounded USDZ mesh '\(entity.name, privacy: .private)'")
            }
            return result.entity
        case .budgetExceeded:
            logger.error("Custom environment hierarchy exceeded the safe traversal budget")
            return nil
        case .cancelled:
            logger.info("Custom environment hierarchy traversal was cancelled")
            return nil
        }
    }

    private func makeFallbackScreen() -> ModelEntity {
        let mesh = MeshResource.generatePlane(
            width: ScreenSizePreset.personal.width,
            height: ScreenSizePreset.personal.height
        )
        let material = SimpleMaterial(color: .black, isMetallic: false)
        let screen = ModelEntity(mesh: mesh, materials: [material])
        screen.name = "custom-fallback-screen"
        screen.position = SIMD3<Float>(0, ImmersiveControlsPolicy.fallbackEyeHeight, -4)
        return screen
    }

    /// Keeps the movie plane fitted to the screen's face and the picture's
    /// aspect. The mesh is rebuilt only when the fitted size changes.
    private func updatePicture(on screen: ModelEntity, aspect: Float?, showing: Bool) {
        guard let picture = renderState.picture else { return }
        picture.isEnabled = showing
        guard showing, let bounds = screen.model?.mesh.bounds else { return }
        let face = ImmersiveVideoDock.screenFace(extents: bounds.extents)
        let heightAxis: SIMD3<Float> = bounds.extents.y >= bounds.extents.z ? [0, 1, 0] : [0, 0, 1]
        let center = screen.convert(position: bounds.center, to: nil)
        let head = headTracker.headTransform.columns.3
        let eye = headTracker.isTracking ? SIMD3(head.x, head.y, head.z) : RoomControlsPlacement.fallbackEye
        guard let placement = RoomScreenPicture.placement(
            center: center,
            halfWidth: screen.convert(position: bounds.center + [face.x / 2, 0, 0], to: nil) - center,
            halfHeight: screen.convert(position: bounds.center + heightAxis * (face.y / 2), to: nil) - center,
            eye: eye, aspect: nil) else { return }
        let eyeAtEntry = headTracker.initialHeadTransform?.columns.3
        let origin = eyeAtEntry.map { SIMD3($0.x, $0.y, $0.z) } ?? RoomControlsPlacement.fallbackEye
        let surface = RoomPictureSurface(face: placement.size, aspect: aspect, picture: engine.picturePresentation,
            depth: simd_distance(origin, placement.center))
        if surface.needsNewMesh(after: renderState.pictureSurface) { picture.model?.mesh = surface.mesh() }
        renderState.pictureSurface = surface
        picture.setPosition(placement.center + placement.orientation.act(surface.pose.offset), relativeTo: nil)
        picture.setOrientation(surface.orientation(from: placement.orientation), relativeTo: nil)
    }

    private func updateTapCatcher(
        _ tapCatcher: Entity,
        screenPosition: SIMD3<Float>,
        screenOrientation: simd_quatf,
        width: Float,
        height: Float
    ) {
        // This runs from the RealityView update closure at head-tracking rate
        // (~60 Hz); re-cooking the collision box every tick is pure main-thread
        // waste. Only regenerate when the screen size actually changes.
        let size = ImmersiveControlsPolicy.tapCatcherSize(screenWidth: width, screenHeight: height)
        if renderState.lastTapCatcherSize != size {
            let tapShape = ShapeResource.generateBox(size: size)
            tapCatcher.components.set(CollisionComponent(shapes: [tapShape], mode: .trigger, filter: .default))
            renderState.lastTapCatcherSize = size
        }
        tapCatcher.position = ImmersiveControlsPolicy.tapCatcherPosition(
            forScreenPosition: screenPosition,
            screenOrientation: screenOrientation
        )
        tapCatcher.orientation = screenOrientation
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
        }
        .padding(24)
        .frame(maxWidth: 320)
        .glassBackgroundEffect()
    }
}
#endif

/// Light-baked rooms (such as the bundled Lakeside Cabin) store their final
/// pixels as an emissive texture over a black base colour. RealityKit would
/// light and tone-map those surfaces again, which makes the room much darker
/// than it was baked. Show such materials unlit, as Aster Cinema does.
enum BakedLightmapMaterials {
    @MainActor @discardableResult
    static func showUnlit(in root: Entity) -> Int {
        var converted = 0
        var pending: [Entity] = [root]
        while let entity = pending.popLast() {
            pending.append(contentsOf: entity.children)
            guard var model = entity.components[ModelComponent.self] else { continue }
            var changed = false
            model.materials = model.materials.map { material in
                guard let unlit = unlitReplacement(for: material) else { return material }
                changed = true
                converted += 1
                return unlit
            }
            if changed { entity.components.set(model) }
        }
        return converted
    }

    static func unlitReplacement(for material: any RealityKit.Material) -> UnlitMaterial? {
        guard let pbr = material as? PhysicallyBasedMaterial,
              let lightmap = pbr.emissiveColor.texture,
              pbr.baseColor.texture == nil,
              isBlack(pbr.baseColor.tint) else { return nil }
        var unlit = UnlitMaterial()
        unlit.color = .init(texture: lightmap)
        return unlit
    }

    private static func isBlack(_ color: UIColor) -> Bool {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        guard color.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return false }
        return max(red, green, blue) < 0.02
    }
}
