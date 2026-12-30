#if os(visionOS)
import SwiftUI
import RealityKit

/// The player is in a different scene. Route its two commands to the mounted
/// room, not a sheet in the non-interactive player window.
@MainActor
struct RoomSwitchHost: ViewModifier {
    static let request = Notification.Name("VPStudio.RoomBackdrop.Request")
    let stage: RoomSwitchStage
    let tracker: HeadTracker
    let screen: () -> ModelEntity?
    @Environment(AppState.self) private var state
    @Environment(VPPlayerEngine.self) private var engine

    private var room: RoomScreenPreferences.Room? {
        .init(type: state.activeEnvironment, assetID: state.selectedEnvironmentAsset?.id)
    }
    @Environment(\.accessibilityReduceMotion) private var systemReduced
    @Environment(CinemaSettings.self) private var cinema: CinemaSettings?

    private var reduced: Bool { VPAppearanceStore.shared.preferences.motion.reducesMotion(system: systemReduced) }

    /// The seat and lights the viewer has chosen for the VPStudio Cinema.
    private func cue(reduceMotion: Bool) -> GuestCinema.Cue? {
        guard let cinema else { return nil }
        return .init(seat: AsterSeat(cinema.activeSeatingPreset), lights: cinema.movieLighting(
            requested: engine.isPlaybackRequested, ended: engine.hasPlaybackEnded,
            failed: engine.playbackState == .failed, reduceMotion: reduceMotion, paused: engine.pausedInCinema))
    }

    /// A room chosen in the panel's picker (nil: VPStudio Cinema).
    static func requestChoice(_ room: EnvironmentAsset?, state: AppState) {
        var info: [String: Any] = [choiceKey: true]
        if let room { info["asset"] = room }
        NotificationCenter.default.post(name: request, object: state, userInfo: info)
    }
    static let choiceKey = "choice"

    func body(content: Content) -> some View {
        content.onReceive(NotificationCenter.default.publisher(for: Self.request)) { note in
            guard note.object as? AppState === state, let screen = screen(), stage.root.scene != nil,
                  state.isImmersiveSpaceOpen, !state.isNativePlayerExpanded else { return }
            let asset = note.userInfo?["asset"] as? EnvironmentAsset
            let chosen = asset != nil || note.userInfo?[Self.choiceKey] as? Bool == true
            // Asked for the picker: show it in place of the control panel below
            // the screen (journey J30), never as a panel in front of the picture.
            guard chosen else { engine.openImmersiveRoomPicker(); return }
            let eye = tracker.headTransform.columns.3
            stage.present(state: state, screen: screen, asset: asset, chosen: true,
                          eye: tracker.isTracking ? SIMD3(eye.x, eye.y, eye.z) : RoomControlsPlacement.fallbackEye,
                          reduced: reduced, cue: { cue(reduceMotion: $0) ?? .init() })
        }
        .onChange(of: stage.presentation.guest == nil ? nil : cue(reduceMotion: reduced)) { _, next in
            if let next { stage.follow(next) }
        }
        .onChange(of: room, initial: true) { _, next in
            engine.picturePresentation.screen.activate(next)
        }
        .onChange(of: state.activePlayerSession?.id) { _, _ in stage.cancelPendingChoice() }
        .onChange(of: state.isNativePlayerExpanded) { _, _ in stage.cancelPendingChoice() }
        // The space turns with the crown, the sound with it. A room laid out from the head's pose would keep its
        // old angle to both: lay it out again (see `RoomSwitchStage.recentre`).
        .onWorldRecenter { stage.recentre(tracker, docked: state.isNativePlayerExpanded) }
        .onChange(of: tracker.entryTransform) { _, entry in
            if let entry { stage.projection.turn(to: entry) }
        }
        .onDisappear { stage.reset() }
    }
}

/// Use a RealityView attachment, like the transport controls. A standalone
/// ViewAttachmentComponent rendered the picker but exposed no card actions
/// in the immersive scene's accessibility tree on the simulator.
struct RoomSwitchPanel: View {
    static let id = "room.switch"
    @MainActor @Observable final class Presentation {
        enum Content { case picker(RoomBackdropPicker), notice(RoomSwitchNotice) }
        var content: Content?
        /// The cinema on screen in another room's scene: the film stands where its seat puts it.
        var guest: GuestCinema?
    }
    let presentation: Presentation

    var body: some View {
        switch presentation.content {
        case .picker(let picker): picker
        case .notice(let notice): notice
        case nil: Color.clear.frame(width: 1, height: 1).allowsHitTesting(false)
        }
    }
}

@MainActor
final class RoomSwitchStage {
    let presentation = RoomSwitchPanel.Presentation()
    let root = Entity()
    let projection = RoomProjection()
    private let scenery = Entity()
    private weak var presentationOwner: PlayerPicturePresentation?

    /// Scenery can fade independently of the display. Keep the picker,
    /// transport and caption attachments out of that hierarchy.
    @discardableResult
    func project(_ picture: PlayerPicturePresentation, screen: ModelEntity?, wall: ModelEntity? = nil, state: AppState,
                 tracker: HeadTracker, catcher: Entity?) -> Bool {
        presentationOwner = picture
        let requested = state.isNativePlayerExpanded ? .flat : picture.format?.projection ?? .flat
        if requested != .flat, projection.root.parent == nil { root.addChild(projection.root) }
        let active = projection.update(requested, screen: screen,
            renderer: state.activeVideoRenderer.map(ObjectIdentifier.init), tracker: tracker, tapCatcher: catcher)
        scenery.isEnabled = !active
        if !active {
            let showsMovie = !state.isNativePlayerExpanded && state.activeVideoRenderer != nil
            clearPanoramaFloor(for: showsMovie ? screen : nil)
        }
        if state.isNativePlayerExpanded {
            placeSound(state.spatialAudioManager, picture: nil, docked: dockedPlace(wall: wall), tracker: tracker)
        } else if state.activeVideoRenderer != nil || state.activeAVPlayer != nil {
            placeSound(state.spatialAudioManager, picture: screen, tracker: tracker)
        }
        return active
    }

    /// Where Apple's player stands in this room. The room's own screen is hidden meanwhile and says nothing: the
    /// dock takes the place laid out for the film, or in a model room the wall made for it.
    func dockedPlace(wall: ModelEntity?) -> SIMD3<Float>? {
        presentation.guest?.face.center ?? authoredFace?.center ?? wall.flatMap { RoomBackdrop.face($0) }?.center
    }

    /// The viewer pressed the Digital Crown. The system turns the whole space, sound included, so nothing comes apart
    /// if the room keeps its place in it. It is laid out again, at the front, only where film and scenery move as one:
    /// - not while Apple's player is docked: moving its dock can overwrite the system's own orientation
    ///   (see `ImmersiveVideoDock.update`);
    /// - not in a model room or a cinema chosen inside another room: it was fitted to the film once;
    /// - not while a room is being changed: the next one is being fitted to the film's present place.
    func recentre(_ tracker: HeadTracker, docked: Bool) {
        guard !docked, policy.phase == .idle, current?.isFittedToTheFilm != true else {
            PlaybackTrace.emit("recentre: the room keeps its place, \(docked ? "docked player" : "room inside a room")")
            return
        }
        PlaybackTrace.emit("recentre: the room is laid out again")
        tracker.retakeEntry()
    }

    private var soundTrace = ""

    /// The film is heard where it is seen. After every step that can move the picture: entering, the first tracked
    /// pose, another room, a recentre.
    func placeSound(_ audio: SpatialAudioManager, picture: ModelEntity?, docked: SIMD3<Float>? = nil, tracker: HeadTracker) {
        let direction: SIMD3<Float>
        if projection.active {
            direction = projection.forward
        } else if let place = docked ?? picture.flatMap({ $0.isEnabled ? $0.position(relativeTo: nil) : nil }) {
            let eye = tracker.entryTransform.map { SIMD3($0.columns.3.x, $0.columns.3.y, $0.columns.3.z) }
                ?? RoomControlsPlacement.fallbackEye
            direction = place - eye
        } else {
            return
        }
        let angle = RoomFront.angle(of: direction)
        audio.placeRoomPicture(angle: angle)
        let head = tracker.initialHeadTransform.map { RoomFront.words(RoomFront.angle(ofHead: $0)) } ?? "not tracked"
        let text = "\(docked == nil ? "room" : "docked") picture \(RoomFront.words(angle)), head at entry \(head), sound \(audio.pictureIsAtTheFront ? "front" : "ahead")"
        guard text != soundTrace else { return }
        soundTrace = text
        PlaybackTrace.emit(text)
    }

    /// A panorama's ground and its raised rim can intersect the sightline
    /// to the bottom of a large or lowered screen. Bound the floor against
    /// the movie's own mesh, never against its changing caption children.
    func clearPanoramaFloor(for screen: ModelEntity?) {
        guard let floor = current?.floor else { return }
        var y = HDRISkyboxGroundPolicy.groundY
        if let screen {
            let bottom = screen.visualBounds(recursive: false, relativeTo: floor.parent).min.y
            if bottom.isFinite { y = min(y, bottom - HDRISkyboxGroundPolicy.ambientRimY - 0.02) }
        }
        if floor.position.y != y { floor.position.y = y }
    }

    private func mount(_ backdrop: RoomBackdrop) {
        if scenery.parent == nil { root.addChild(scenery) }
        scenery.addChild(backdrop.root)
    }
    private let panel = Entity()
    private var policy = RoomSwitchPolicy()
    private var operation: Task<Void, Never>?
    private var current: RoomBackdrop?
    private var originalCinema: RoomBackdrop?
    private var cue: (@MainActor (_ reduceMotion: Bool) -> GuestCinema.Cue)?

    /// A seat or light chosen while the cinema is a guest here. During a dip the walls belong to
    /// the dip; the last choice is applied when it ends.
    func follow(_ cue: GuestCinema.Cue) {
        guard policy.phase == .idle else { return }
        presentation.guest?.follow(cue)
    }

    // A curved, cropped or repositioned picture is not the wall opening.
    // Never align a new room to the previous room's personal adjustment.
    var authoredFace: RoomScreenPicture.Placement?

    private func reference(for screen: ModelEntity) -> ModelEntity {
        guard let face = authoredFace else { return screen }
        let reference = ModelEntity(mesh: .generatePlane(width: face.size.x, height: face.size.y), materials: [])
        reference.position = face.center
        reference.orientation = face.orientation
        return reference
    }

    func install(_ backdrop: RoomBackdrop, preserving screen: ModelEntity? = nil, cinema: Bool = false) {
        current = backdrop
        if cinema { originalCinema = backdrop }
        mount(backdrop)
        if let screen { root.addChild(screen, preservingWorldTransform: true) }
    }

    func reset() {
        operation?.cancel()
        operation = nil
        policy = RoomSwitchPolicy()
        closePanel()
        presentation.guest?.stop()
        presentation.guest = nil
        cue = nil
        current = nil
        originalCinema = nil
        authoredFace = nil
        soundTrace = ""
        projection.stop()
        presentationOwner = nil
        scenery.children.removeAll()
        scenery.isEnabled = true
        root.children.removeAll()
    }

    func cancelPendingChoice() {
        if case .loading(let id) = policy.phase {
            operation?.cancel()
            policy.finish(id)
        }
        closePanel()
    }

    func attachPanel(_ attachment: ViewAttachmentEntity?) {
        guard let attachment, attachment.parent !== panel else { return }
        panel.children.removeAll()
        panel.addChild(attachment)
    }

    private func showNotice(loading: Bool) {
        presentation.content = .notice(RoomSwitchNotice(loading: loading) { [weak self] in
            self?.cancelPendingChoice()
        })
        if panel.parent == nil { root.addChild(panel) }
    }

    private func closePanel() {
        panel.removeFromParent()
        presentation.content = nil
    }

    func present(state: AppState, screen: ModelEntity, asset: EnvironmentAsset?, chosen: Bool = false,
                 eye: SIMD3<Float>, reduced: Bool,
                 cue: @escaping @MainActor (_ reduceMotion: Bool) -> GuestCinema.Cue = { _ in .init() }) {
        guard !state.isResettingAllData, !state.isImmersiveTransitionInFlight,
              let session = state.activePlayerSession?.id else { return }
        switch policy.phase {
        case .fading, .saving: return
        case .loading, .idle: cancelPendingChoice()
        }
        self.cue = cue
        let revision = state.immersiveTransitionRevision
        let generation = state.dataMutationGeneration
        let valid: @MainActor @Sendable () -> Bool = {
            !Task.isCancelled && state.isImmersiveSpaceOpen && !state.isImmersiveTransitionInFlight
                && !state.isResettingAllData && !state.isNativePlayerExpanded
                && state.activePlayerSession?.id == session && state.immersiveTransitionRevision == revision
                && state.dataMutationGeneration == generation
        }
        let direction = projection.active ? projection.forward : screen.visualBounds(relativeTo: nil).center - eye
        guard simd_length(direction) > 0.05 else { return }
        panel.position = eye + simd_normalize(direction) * 1.15
        panel.orientation = RoomControlsPlacement.facing(eye, from: panel.position)
        let choose: (EnvironmentAsset?) -> Void = { [weak self] room in
            guard let self, valid() else { self?.closePanel(); return }
            self.change(to: room, state: state, screen: screen, eye: eye, reduced: reduced, valid: valid)
        }
        if asset != nil || chosen {
            choose(asset)
        } else {
            presentation.content = .picker(RoomBackdropPicker(state: state,
                choose: choose, close: { [weak self] in self?.closePanel() }))
            root.addChild(panel)
        }
    }

    private func change(to asset: EnvironmentAsset?, state: AppState, screen: ModelEntity, eye: SIMD3<Float>,
                        reduced: Bool, valid: @escaping @MainActor @Sendable () -> Bool) {
        closePanel()
        guard let id = policy.begin() else { return }
        operation?.cancel()
        panel.position += panel.orientation.act([0.56, 0.16, 0])
        operation = Task { @MainActor in
            var candidate: RoomBackdrop?
            let old = current
            var committed = false
            let notice = Task { @MainActor in
                do { try await Task.sleep(for: .milliseconds(420)) } catch { return }
                if valid(), policy.phase == .loading(id) { showNotice(loading: true) }
            }
            defer {
                notice.cancel()
                if policy.phase == .loading(id), !valid() { closePanel() }
                if !committed, let candidate {
                    candidate.root.removeFromParent()
                    candidate.guest?.stop()
                    presentation.guest = old?.guest
                    old?.display(1)
                }
                policy.finish(id)
            }
            do {
                PlaybackTrace.emit("room switch loading")
                let next: RoomBackdrop
                let type: EnvironmentType
                if let asset {
                    (next, type) = try await RoomBackdrop.load(asset, using: state.environmentCatalogManager, screen: reference(for: screen))
                } else {
                    type = .cinemaEnvironment
                    if let originalCinema {
                        next = originalCinema
                    } else {
                        let hall = try await AsterCinema.load()
                        guard let home = RoomBackdrop.face(reference(for: screen)) else { throw RoomBackdrop.LoadError.unavailable }
                        let guest = GuestCinema(hall: hall, eye: eye, picture: home.center, cue: cue?(true) ?? .init())
                        next = RoomBackdrop(root: guest.root, guest: guest)
                    }
                }
                guard valid(), root.scene != nil, screen.scene === root.scene, policy.ready(id) else { return }
                closePanel()
                candidate = next
                next.display(0)
                mount(next)
                PlaybackTrace.emit("room switch ready; fade began")
                let start = ProcessInfo.processInfo.systemUptime
                while true {
                    guard valid(), policy.phase == .fading(id) else { return }
                    let elapsed = ProcessInfo.processInfo.systemUptime - start
                    let levels = policy.levels(elapsed: elapsed, reduced: reduced)
                    old?.display(levels.old)
                    // The film changes place in the dark, between the two rooms.
                    if levels.old == 0, presentation.guest !== next.guest { presentation.guest = next.guest }
                    next.display(levels.new)
                    if levels.new == 1 { break }
                    try await Task.sleep(for: .milliseconds(16))
                }
                guard policy.save(id) else { return }
                if let asset {
                    guard await state.activateEnvironmentAsset(asset, canCommitSelection: valid) else {
                        throw RoomBackdrop.LoadError.unavailable
                    }
                }
                guard valid(), policy.phase == .saving(id) else { return }
                old?.root.removeFromParent()
                old?.guest?.stop()
                current = next
                if projection.active { presentationOwner?.format?.projectionChoice = .flat }
                state.activeEnvironment = type
                committed = true
                if let cue { next.guest?.follow(cue(reduced)) }
                PlaybackTrace.emit("room switch complete")
            } catch {
                guard valid() else { return }
                PlaybackTrace.emit("room switch failed; keeping previous room")
                showNotice(loading: false)
            }
        }
    }
}

struct RoomSwitchNotice: View {
    let loading: Bool
    let close: () -> Void

    var body: some View {
        HStack {
            if loading {
                ProgressView()
                Text("Opening room…")
                Button("Cancel", action: close).buttonStyle(VPBarButtonStyle(isText: true))
            } else {
                Text("Couldn’t open that room. Your current room is still here.")
                Button("OK", action: close).buttonStyle(VPBarButtonStyle(isText: true))
            }
        }
        .padding(20).frame(width: 460).glassBackgroundEffect()
    }
}

/// Read through the same catalog and use the same cards and active-status
/// rule as Viewing. The order here is the manager's order, not a second list.
struct RoomBackdropPicker: View {
    /// In the room's control panel: as wide as the deck, and short enough that
    /// from the seat its top stays below the picture (RoomControlsPlacement).
    static let inlineHeight: CGFloat = 300
    static let inlineWidth: CGFloat = 760
    /// Two columns, when three can't stay centred below the picture.
    static let inlineNarrowWidth: CGFloat = 520
    let state: AppState
    var height: CGFloat = 550
    var columns = 3
    let choose: (EnvironmentAsset?) -> Void
    let close: () -> Void
    @State private var rooms = EnvironmentSettingsCatalog()

    var body: some View {
        VStack(spacing: 16) {
            if height < 550 {
                // A page of the room's control panel, with the panel's own header.
                RoomPanelHeader(title: "Change Environment", backLabel: "Back to playback controls", onBack: close,
                                backIdentifier: "room.picker.cancel") { EmptyView() }
            } else {
                HStack {
                    Text("Change Environment").font(.title2.bold())
                    Spacer()
                    Button("Cancel", action: close)
                        .buttonStyle(VPButtonStyle(kind: .secondary))
                        .accessibilityIdentifier("room.picker.cancel")
                }
            }
            if rooms.status == .unavailable {
                Text("Rooms couldn’t be loaded. Try again.")
            } else if rooms.status == .checking {
                ProgressView()
            } else {
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: VPSpace.normal, alignment: .top), count: columns == 2 ? 2 : 3), spacing: 14) {
                        let cinema = state.activeEnvironment == .cinemaEnvironment
                        Button { if cinema { close() } else { choose(nil) } } label: {
                            PlayerViewingPlaceCard(title: "VPStudio Cinema", isCurrent: cinema) {
                                PlayerViewingPlacePicture(bundleImage: "AsterCinemaSeats.jpg", fallbackSymbol: "theatermasks")
                            }
                        }
                        .accessibilityIdentifier("room.picker.cinema")
                        ForEach(rooms.assets) { asset in card(asset) }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(height < 550 ? 20 : 28)
        .frame(width: height < 550 ? (columns == 2 ? Self.inlineNarrowWidth : Self.inlineWidth) : 780)
        // In the panel it takes less when Up Next stands with it.
        .frame(minHeight: height < 550 ? 200 : height, idealHeight: height, maxHeight: height)
        .glassBackgroundEffect()
        .task {
            let manager = state.environmentCatalogManager
            await rooms.refresh(read: { try await manager.fetchAssets() },
                ownsLoad: { !state.isResettingAllData && state.environmentCatalogManager === manager },
                reconcile: { _ in })
        }
    }

    private func card(_ asset: EnvironmentAsset) -> some View {
        let active = EnvironmentPreviewRowPolicy.assetStatus(assetID: asset.id,
            selectedAssetID: state.selectedEnvironmentAsset?.id, activeEnvironment: state.activeEnvironment,
            isImmersiveSpaceOpen: state.isImmersiveSpaceOpen) == .active
        return Button { if active { close() } else { choose(asset) } } label: {
            PlayerViewingPlaceCard(title: asset.name, isCurrent: active) {
                PlayerViewingRoomPicture(room: asset, managedDirectory: state.environmentCatalogManager.managedImportedAssetsDirectory)
            }
        }
        .accessibilityIdentifier("room.picker.\(asset.id)")
    }
}
#endif
