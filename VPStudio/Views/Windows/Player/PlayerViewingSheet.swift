#if os(visionOS)
import ImageIO
import SwiftUI

struct PlayerVideoDepthChoice {
    let mode: NativeVideoDepthMode
    let select: (NativeVideoDepthMode) -> Void
}

struct PlayerVideoDepthOptions: View {
    let choice: PlayerVideoDepthChoice

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            VPSectionHeader(title: "Video Depth", systemImage: "view.3d")
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: VPSpace.tight) {
                option("3D", mode: .automatic).fixedSize(horizontal: true, vertical: false)
                option("2D", mode: .flat).fixedSize(horizontal: true, vertical: false)
            }
        }
    }

    private func option(_ title: String, mode: NativeVideoDepthMode) -> some View {
        let isCurrent = choice.mode == mode
        return Button {
            choice.select(mode)
        } label: {
            Label(title, systemImage: isCurrent ? "checkmark.circle.fill" : "circle")
                .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(VPButtonStyle(kind: isCurrent ? .selected : .secondary))
        .accessibilityAddTraits(isCurrent ? [.isSelected] : [])
        .accessibilityIdentifier(mode == .flat ? "player.videoDepth.flat" : "player.videoDepth.automatic")
    }
}

struct PlayerViewingSheet<PlaybackSources: View, ImportedEnvironments: View>: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState
    let readiness: PlayerAppleTheaterPolicy.ExpansionReadiness
    var systemRefusedExpansion = false
    let activeEngine: PlayerEngineKind?
    let isPreparing: Bool
    let sourceAdmitsAVPlayer: Bool
    let canQueueNativeExpansion: Bool
    let pendingExpansion: PlayerAppleTheaterPolicy.PendingViewingExpansion?
    let canOpenCinema: Bool
    /// Why no room can be chosen now; nil when one can.
    var roomsWait: String? = nil
    let isCinemaSelected: Bool
    let isMovieWindowSelected: Bool
    let videoDepth: PlayerVideoDepthChoice?
    var frameSession: VPPlaybackSession? = nil
    var picture: PlayerPicturePresentation? = nil
    var isPlayingBaseView = false
    var swapEyes: Binding<Bool>? = nil
    let onAppleTheater: () -> Void
    let onCancelExpansion: (UUID) -> Void
    let onRestartInAVPlayer: () -> Void
    let onCinema: () -> Void
    let onWindow: () -> Void
    /// Opens a room from its card. Nil keeps rooms behind More Rooms only.
    var onRoom: ((EnvironmentAsset) -> Void)? = nil
    @ViewBuilder let playbackSources: (Bool) -> PlaybackSources
    let expansionSearch: PlayerAppleTheaterPolicy.ExpansionSearch?
    @ViewBuilder let expansionFinder: (PlayerAppleTheaterPolicy.ExpansionSearch) -> PlaybackSources
    @ViewBuilder let importedEnvironments: () -> ImportedEnvironments
    @State private var path: [Destination] = []
    @State private var rooms = EnvironmentSettingsCatalog()
    @State private var playbackModePreference = PlayerPlaybackModePreference()
    @State private var playbackModeReadID = UUID()

    private var offer: PlayerAppleTheaterPolicy.ViewingOffer {
        PlayerAppleTheaterPolicy.viewingOffer(readiness: readiness, activeEngine: activeEngine, savedMode: playbackModePreference.mode,
            isPreparing: isPreparing, sourceAdmitsAVPlayer: sourceAdmitsAVPlayer, canQueueNative: canQueueNativeExpansion,
            pendingExpansion: pendingExpansion, systemRefusedExpansion: systemRefusedExpansion,
            expansionSearch: expansionSearch)
    }

    private enum Destination: Hashable {
        case sources(onlyExpandedCandidates: Bool), settings
        case findForExpansion(PlayerAppleTheaterPolicy.ExpansionSearch)
    }

    /// The room on show right now, by the room picker's own rule: the
    /// mounted selection while a room (not the Cinema) is open.
    private var currentRoomID: String? {
        guard let selected = appState.selectedEnvironmentAsset?.id,
              case .active = EnvironmentPreviewRowPolicy.assetStatus(assetID: selected, selectedAssetID: selected,
                  activeEnvironment: appState.activeEnvironment, isImmersiveSpaceOpen: appState.isImmersiveSpaceOpen)
        else { return nil }
        return selected
    }

    private func loadRooms() async {
        guard onRoom != nil else { return }
        let manager = appState.environmentCatalogManager
        let generation = appState.dataMutationGeneration
        await rooms.refresh(read: { try await manager.fetchAssets() }, ownsLoad: {
            !appState.isResettingAllData && generation == appState.dataMutationGeneration
        }, reconcile: { latest in appState.reconcileEnvironmentSelection(withLoadedAssets: latest) })
    }

    private var defaultFeedback: PlayerViewingEngineReadout.DefaultFeedback {
        if playbackModePreference.errorMessage != nil { return .unavailable(retry: reloadPlaybackMode) }
        return playbackModePreference.mode == nil ? .checking : .none
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                PlayerViewingContent(offer: offer, canOpenCinema: canOpenCinema, roomsWait: roomsWait, isCinemaSelected: isCinemaSelected,
                    isMovieWindowSelected: isMovieWindowSelected, videoDepth: videoDepth, frameSession: frameSession,
                    picture: picture, isPlayingBaseView: isPlayingBaseView,
                    swapEyes: swapEyes, baseViewReason: frameSession?.baseViewReason, defaultFeedback: defaultFeedback,
                    rooms: onRoom == nil ? [] : rooms.assets, currentRoomID: currentRoomID,
                    managedRoomsDirectory: appState.environmentCatalogManager.managedImportedAssetsDirectory,
                    onPrimary: performPrimary, onSources: { showSources() },
                    onCinema: onCinema, onWindow: onWindow, onRoom: { asset in onRoom?(asset) }) {
                        NavigationLink(value: Destination.settings) { Label("Default Player", systemImage: "slider.horizontal.3") }
                    } importedEnvironmentAction: {
                        NavigationLink { importedEnvironments() } label: {
                            PlayerViewingPlaceCard(title: "More Rooms", isCurrent: false, note: roomsWait) {
                                PlayerViewingPlaceSymbol(systemImage: "square.grid.2x2")
                            }
                        }
                        .disabled(roomsWait != nil)
                        .accessibilityIdentifier("player.viewing.rooms")
                    }
                    .padding(VPSpace.normal)
                    .frame(maxWidth: 650)
                    .frame(maxWidth: .infinity)
            }
            .modifier(VPScrollLowerFade())
            .background(.black.opacity(0.88))
            .navigationTitle("Viewing")
            .navigationDestination(for: Destination.self) { destination in
                switch destination {
                case .sources(let onlyExpandedCandidates): playbackSources(onlyExpandedCandidates)
                case .findForExpansion(let request):
                    if offer.acceptsPrimary(.findForExpansion(request)) {
                        expansionFinder(request)
                    } else {
                        VPStateCard(systemImage: "arrow.uturn.backward", title: "Playback options changed",
                            message: "Return to Viewing to see the options for this video.",
                            actionTitle: "Back to Viewing", action: { path.removeAll() })
                    }
                case .settings:
                    PlayerPlaybackEngineInlineSettings(settings: appState.settingsManager, context: .viewing,
                        activeEngine: activeEngine)
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                        .buttonStyle(VPBarButtonStyle(isText: true))
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button("Playback Sources", systemImage: "film.stack") { showSources() }
                            .accessibilityIdentifier("player.viewing.more.sources")
                        Button("Default Player", systemImage: "slider.horizontal.3") { path.append(.settings) }
                            .accessibilityIdentifier("player.viewing.more.settings")
                    } label: {
                        Label("More", systemImage: "ellipsis")
                    }
                    .menuStyle(.button)
                    .buttonStyle(VPBarButtonStyle())
                    .accessibilityIdentifier("player.viewing.more")
                }
            }
        }
        .preferredColorScheme(.dark)
        .frame(idealWidth: 600, idealHeight: 700)
        // The saved default belongs to the sheet, not an individual page.
        .task(id: playbackModeReadID) { await refreshPlaybackMode() }
        .task { await loadRooms() }
        // Imports and deletions in More Rooms show up on the cards too.
        .onReceive(NotificationCenter.default.publisher(for: .environmentsDidChange)) { _ in
            Task { await loadRooms() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .playerPlaybackModeDidChange)) { notification in
            guard (notification.object as? SettingsManager) === appState.settingsManager else { return }
            reloadPlaybackMode()
        }
        .task {
            #if DEBUG && targetEnvironment(simulator)
            guard FunctionalSimulatorQA.isEnabled else { return }
            if QARuntimeOptions.playerAutoOpenMenu == "viewingSources" {
                showSources()
            }
            #endif
        }
        #if DEBUG && targetEnvironment(simulator)
        .task(id: videoDepth != nil) {
            guard FunctionalSimulatorQA.isEnabled,
                  Bundle.main.bundleIdentifier?.hasPrefix("com.tgk30.VPStudio.QuietStereoQA.") == true,
                  ProcessInfo.processInfo.environment["VPSTUDIO_QA_PLAYER_VIDEO_DEPTH"] == "1",
                  let videoDepth else { return }
            do {
                try await Task.sleep(for: .seconds(7))
                videoDepth.select(.flat)
                try await Task.sleep(for: .seconds(7))
                videoDepth.select(.automatic)
            } catch { return }
        }
        .task(id: isMovieWindowSelected) {
            guard FunctionalSimulatorQA.isEnabled, QARuntimeOptions.playerAutoOpenMenu == "viewingWindow",
                  !isMovieWindowSelected else { return }
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            guard !Task.isCancelled, !isMovieWindowSelected else { return }
            PlaybackTrace.emit("QA selecting Movie Window from Viewing")
            onWindow()
        }
        #endif
    }

    private func showSources(onlyExpandedCandidates: Bool = false) {
        guard offer.accepts(onlyExpandedCandidates ? .sourcesForExpansion : .sources) else { return }
        path.append(.sources(onlyExpandedCandidates: onlyExpandedCandidates))
    }

    private func performPrimary(_ action: PlayerAppleTheaterPolicy.ViewingOffer.Action) {
        // A new source or confirmed setting may replace the visible offer.
        guard offer.acceptsPrimary(action) else { return }
        switch action {
        case .expand, .expandWhenReady, .retryExpansion: onAppleTheater()
        case .cancelExpansion(let requestID, _): onCancelExpansion(requestID)
        case .openingExpansion: break
        case .returnToTimeline: dismiss()
        case .restartInAVPlayer: onRestartInAVPlayer()
        case .chooseDefaultPlayer: path.append(.settings)
        case .findForExpansion(let request): path.append(.findForExpansion(request))
        case .sourcesForExpansion: showSources(onlyExpandedCandidates: true)
        case .sources: showSources()
        }
    }

    private func refreshPlaybackMode() async {
        await playbackModePreference.refresh {
            try await appState.settingsManager.getString(key: SettingsKeys.playerPlaybackMode)
        }
    }

    private func reloadPlaybackMode() {
        playbackModePreference.invalidate()
        playbackModeReadID = UUID()
    }
}

struct PlayerViewingContent<SettingsAction: View, ImportedEnvironmentAction: View>: View {
    typealias Offer = PlayerAppleTheaterPolicy.ViewingOffer

    let offer: Offer
    let canOpenCinema: Bool
    var roomsWait: String? = nil
    let isCinemaSelected: Bool
    let isMovieWindowSelected: Bool
    var videoDepth: PlayerVideoDepthChoice? = nil
    var frameSession: VPPlaybackSession? = nil
    var picture: PlayerPicturePresentation? = nil
    var isPlayingBaseView = false
    var swapEyes: Binding<Bool>? = nil
    var baseViewReason: NativeMVCFallback? = nil
    var defaultFeedback: PlayerViewingEngineReadout.DefaultFeedback = .none
    /// Rooms shown as their own cards, each with its preview.
    var rooms: [EnvironmentAsset] = []
    var currentRoomID: String? = nil
    var managedRoomsDirectory: URL? = nil
    let onPrimary: (Offer.Action) -> Void
    let onSources: () -> Void
    let onCinema: () -> Void
    let onWindow: () -> Void
    var onRoom: (EnvironmentAsset) -> Void = { _ in }
    @ViewBuilder let settingsAction: () -> SettingsAction
    @ViewBuilder let importedEnvironmentAction: () -> ImportedEnvironmentAction

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.normal) {
            if isPlayingBaseView {
                VStack(alignment: .leading, spacing: VPSpace.tight) {
                    VPSectionHeader(title: "Video Format", systemImage: "pano")
                    PlayerBaseViewNotice(isPlayingBaseView: true, reason: baseViewReason)
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: VPSpace.normal, alignment: .top)], spacing: VPSpace.normal) {
                windowCard
                // A settings link is not a place to watch: it sits with the rows below (journey J34).
                if !choosesDefaultPlayer { expandedCard }
                cinemaCard
                ForEach(rooms) { roomCard($0) }
                importedEnvironmentAction()
            }
            .buttonStyle(.plain)
            // Recovery needs a sentence; a ready Expand doesn't.
            if !offer.isOpeningExpansion, offer.action != .expand, offer.action != .expandWhenReady {
                Text(offer.explanation)
                    .font(.caption)
                    .foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if offer.offersExpansionVersions {
                PlayerViewingEngineReadout(route: offer.route, defaultFeedback: defaultFeedback)
            }
            if choosesDefaultPlayer {
                Button { onPrimary(offer.action) } label: {
                    PlayerToolsMenuRow(icon: "slider.horizontal.3",
                        title: "\(PlayerAppleTheaterPolicy.experienceTitle): \(offer.action.title)", opensPage: true)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(offer.action.accessibilityID)
                .accessibilityHint(primaryHint)
            }
            if !isPlayingBaseView, let videoDepth {
                PlayerVideoDepthOptions(choice: videoDepth)
                    .disabled(offer.isOpeningExpansion)
            }
            if let picture {
                PlayerViewingPictureOptions(picture: picture, frameSession: frameSession,
                    isPlayingBaseView: isPlayingBaseView, swapEyes: swapEyes, isOpeningExpansion: offer.isOpeningExpansion)
                    .disabled(offer.isOpeningExpansion)
            }
            if let frameSession, !isPlayingBaseView {
                PlayerFrameEffectsChoice(session: frameSession)
                    .id(ObjectIdentifier(frameSession))
                    .disabled(offer.isOpeningExpansion)
            }
        }
    }

    private var windowCard: some View {
        // The current place stays fully legible; choosing it again does nothing.
        Button { if !isMovieWindowSelected { onWindow() } } label: {
            PlayerViewingPlaceCard(title: EnvironmentPreviewRowPolicy.movieWindowTitle, isCurrent: isMovieWindowSelected) {
                PlayerViewingPlaceSymbol(systemImage: "rectangle")
            }
        }
        .disabled(offer.isOpeningExpansion)
        .accessibilityIdentifier("player.viewing.window")
    }

    private var expandedCard: some View {
        let ready = offer.action == .expand
        return Button { onPrimary(offer.action) } label: {
            PlayerViewingPlaceCard(title: PlayerAppleTheaterPolicy.experienceTitle, isCurrent: false,
                                   note: ready ? nil : offer.action.title, isWorking: offer.isOpeningExpansion) {
                PlayerViewingPlaceSymbol(systemImage: offer.action.icon)
            }
        }
        .disabled(offer.isOpeningExpansion)
        .accessibilityLabel(offer.action == .sourcesForExpansion ? "Sources for Expanded View"
            : offer.action.title == PlayerAppleTheaterPolicy.experienceTitle ? offer.action.title
            : "\(PlayerAppleTheaterPolicy.experienceTitle): \(offer.action.title)")
        .accessibilityIdentifier(offer.action.accessibilityID)
        .accessibilityHint(offer.offersNativeExpansion ? PlayerAppleTheaterPolicy.expandPickerHint : primaryHint)
    }

    private var cinemaCard: some View {
        Button { if !isCinemaSelected { onCinema() } } label: {
            PlayerViewingPlaceCard(title: "VPStudio Cinema", isCurrent: isCinemaSelected,
                                   note: isCinemaSelected ? nil : roomsWait ?? (canOpenCinema ? nil : "Needs a playable source")) {
                PlayerViewingPlacePicture(bundleImage: "AsterCinemaSeats.jpg", fallbackSymbol: "theatermasks")
            }
        }
        .disabled(((!canOpenCinema || roomsWait != nil) && !isCinemaSelected) || offer.isOpeningExpansion)
        .accessibilityIdentifier("player.viewing.cinema")
    }

    private func roomCard(_ room: EnvironmentAsset) -> some View {
        let isCurrent = room.id == currentRoomID
        return Button { if !isCurrent { onRoom(room) } } label: {
            PlayerViewingPlaceCard(title: room.name, isCurrent: isCurrent, note: isCurrent ? nil : roomsWait) {
                PlayerViewingRoomPicture(room: room, managedDirectory: managedRoomsDirectory)
            }
        }
        .disabled((roomsWait != nil && !isCurrent) || offer.isOpeningExpansion)
        .accessibilityIdentifier("player.viewing.room.\(room.id)")
    }

    private var choosesDefaultPlayer: Bool { offer.action == .chooseDefaultPlayer }

    private var cancelsExpansion: Bool { if case .cancelExpansion = offer.action { true } else { false } }

    private var primaryHint: String {
        switch offer.action {
        case .expand, .retryExpansion: offer.explanation
        case .cancelExpansion: "Cancels the pending view change without stopping your video."
        case .restartInAVPlayer: "Keeps your position and pause state. Does not expand the video or change your saved engine."
        case .chooseDefaultPlayer: "Opens the player choices without changing this video or your saved default."
        case .findForExpansion: "Searches for ready versions that may support Expanded View. You choose whether to switch."
        case .sourcesForExpansion: "Shows possible versions for Expanded View without changing this video."
        case .returnToTimeline: "Returns to the movie to review its current position."
        case .expandWhenReady, .openingExpansion, .sources: ""
        }
    }

}

private struct PlayerViewingPictureOptions: View {
    let picture: PlayerPicturePresentation
    let frameSession: VPPlaybackSession?
    let isPlayingBaseView: Bool
    let swapEyes: Binding<Bool>?
    let isOpeningExpansion: Bool

    var body: some View {
        let direct = frameSession != nil && picture.formatOwner === frameSession && picture.format != nil
        if !isPlayingBaseView && (direct || (frameSession == nil && swapEyes != nil)) {
            NavigationLink {
                ScrollView {
                    if let session = frameSession, picture.formatOwner === session, session.isPlayingBaseView {
                        PlayerBaseViewNotice(isPlayingBaseView: true, reason: session.baseViewReason).padding(24)
                    } else if let session = frameSession, picture.formatOwner === session {
                        PlayerFormatChoice(picture: picture, swapEyes: swapEyes)
                            .id(ObjectIdentifier(session))
                            .padding(24)
                    } else if frameSession == nil, let swapEyes {
                        PlayerSwapEyesControl(swapped: swapEyes).padding(24)
                    } else {
                        Text("Return to Viewing for this video’s format.").padding(24)
                    }
                }
                .background(.black.opacity(0.88))
            } label: {
                PlayerToolsMenuRow(icon: "pano", title: "Video Format", value: picture.format?.summary, opensPage: true)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("player.viewing.format")
        }

        NavigationLink {
            ScrollView {
                PlayerPictureAdjustmentControls(session: frameSession)
                    .id(frameSession.map(ObjectIdentifier.init))
                    .disabled(isOpeningExpansion)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(24)
            }
            .background(.black.opacity(0.88))
        } label: {
            PlayerToolsMenuRow(icon: "slider.horizontal.3", title: "Picture Adjustments", opensPage: true)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("player.viewing.adjustments")
    }
}

struct PlayerViewingEngineReadout: View {
    enum DefaultFeedback {
        case none
        case checking
        case unavailable(retry: () -> Void)
    }

    let route: PlayerAppleTheaterPolicy.ViewingOffer.EngineRoute
    var defaultFeedback: DefaultFeedback = .none
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let layout = textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: VPSpace.tight))
            : AnyLayout(HStackLayout(alignment: .top, spacing: VPSpace.normal))
        layout {
            field("This video", route.activeTitle, id: "player.viewing.activeEngine")
            savedDefault
        }
        .padding(VPSpace.tight)
        .background(VPColor.neutral.opacity(0.07), in: RoundedRectangle(cornerRadius: VPRadius.control))
    }

    @ViewBuilder private var savedDefault: some View {
        switch defaultFeedback {
        case .none:
            field("Saved default", route.defaultTitle, id: "player.viewing.savedEngine")
        case .checking:
            field("Saved default", "Checking…", id: "player.viewing.savedEngine")
        case .unavailable(let retry):
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                field("Saved default", "Couldn’t load", id: "player.viewing.savedEngine")
                Button(action: retry) {
                    Label("Retry", systemImage: "arrow.clockwise")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .buttonStyle(VPButtonStyle(kind: .tertiary))
                .accessibilityLabel("Retry reading the saved default player")
                .accessibilityHint("Does not change the current video or your default player.")
                .accessibilityIdentifier("player.viewing.retrySavedDefault")
            }
        }
    }

    private func field(_ label: String, _ value: String, id: String) -> some View {
        let name = Text(label).font(.caption).foregroundStyle(VPColor.textSecondary)
        let detail = Text(value).font(.subheadline.weight(.semibold))
        return ViewThatFits(in: .horizontal) {
            if textSize.isAccessibilitySize {
                HStack(alignment: .firstTextBaseline, spacing: VPSpace.tight) {
                    name
                    detail
                }
                .fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: VPSpace.micro) {
                name
                detail
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(id)
    }
}

struct PlayerViewingRoomRow: View {
    @Environment(\.dynamicTypeSize) private var textSize
    let title: String
    let detail: String
    let icon: String
    var isCurrent = false
    var canSelect = true

    var body: some View {
        HStack(alignment: .center, spacing: VPSpace.snug) {
            Image(systemName: icon)
                .font(.system(size: textSize.isAccessibilitySize ? 23 : 20))
                .frame(width: 36)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: VPSpace.micro) {
                Text(title).font(.headline)
                Text(detail).font(.caption).foregroundStyle(VPColor.textSecondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: isCurrent ? "checkmark.circle.fill" : (canSelect ? "chevron.right" : "lock"))
                .font(.system(size: textSize.isAccessibilitySize ? 18 : 14, weight: .semibold))
                .foregroundStyle(isCurrent ? VPColor.accentLight : VPColor.textSecondary)
                .accessibilityHidden(true)
        }
        .padding(VPSpace.tight)
        .frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget, alignment: .leading)
        .glassSurface(.rest, cornerRadius: VPRadius.control)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}
#endif

/// A place to watch: a picture, a name, and a ring when it's the current one.
struct PlayerViewingPlaceCard<Artwork: View>: View {
    let title: String
    let isCurrent: Bool
    var note: String? = nil
    var isWorking = false
    @ViewBuilder let artwork: () -> Artwork
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            ZStack {
                artwork()
                if isWorking { ProgressView().controlSize(.small) }
            }
            .frame(maxWidth: .infinity)
            .aspectRatio(16 / 9, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous)
                    // The current place keeps its card with the plum outline (J48), not a white one.
                    .strokeBorder(isCurrent ? VPNavSelectionStyle.cardOutline : Color.white.opacity(0.1), lineWidth: isCurrent ? 3 : 1)
            }
            // The room picker's own mark for the current place (journey J34).
            .overlay(alignment: .topLeading) {
                if isCurrent, let chip = EnvironmentPreviewCardStatus.current.chip {
                    EnvironmentStatusChip(title: chip.title, systemImage: chip.systemImage, tint: chip.tint)
                        .padding(8)
                        .accessibilityHidden(true)
                }
            }
            Text(title).font(VPFont.bodyEmphasis).lineLimit(textSize.isAccessibilitySize ? 3 : 1)
            if let note {
                Text(note).font(.caption).foregroundStyle(VPColor.textSecondary).lineLimit(2)
            }
        }
        .contentShape(Rectangle())
        .hoverEffect(.highlight)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isCurrent ? [.isSelected, .isButton] : .isButton)
    }
}

struct PlayerViewingPlaceSymbol: View {
    let systemImage: String

    var body: some View {
        LinearGradient(colors: [Color(white: 0.2), Color(white: 0.08)], startPoint: .top, endPoint: .bottom)
            .overlay { Image(systemName: systemImage).font(.system(size: 34, weight: .light)).foregroundStyle(.white.opacity(0.85)) }
            .accessibilityHidden(true)
    }
}

/// A bundled room photo, with a symbol if the image is missing.
/// A room's own preview: bundled rooms ship a JPEG; imported rooms use the
/// thumbnail or panorama saved with them. Decoded small, off the main thread.
struct PlayerViewingRoomPicture: View {
    let room: EnvironmentAsset
    /// Imported rooms' pictures are only read from inside this folder, the
    /// same rule as the room picker's cards.
    var managedDirectory: URL? = nil
    @State private var image: CGImage?

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
            } else {
                PlayerViewingPlaceSymbol(systemImage: room.sourceType == .imported ? "cube.transparent" : "pano")
            }
        }
        .accessibilityHidden(true)
        .task(id: room.id) { image = await Self.preview(for: room, managedDirectory: managedDirectory) }
    }

    static func previewURLs(for room: EnvironmentAsset, managedDirectory: URL? = nil) -> [URL] {
        EnvironmentPreviewRowPolicy.thumbnailSourcePaths(for: room).compactMap { path in
            if path.hasPrefix("bundle://") {
                return EnvironmentURLPolicy.bundledResourceURL(relativePath: String(path.dropFirst("bundle://".count)))
            }
            guard let url = EnvironmentURLPolicy.absoluteFileURL(fromStoredPath: path)?.standardizedFileURL else { return nil }
            if let managedDirectory, !EnvironmentURLPolicy.fileURL(url, isInside: managedDirectory) { return nil }
            return url
        }
    }

    /// The room picker's bounded decoder: sources over the preview budget
    /// (large HDR panoramas) are refused, never decoded in full, and the work
    /// stops when the card goes away.
    static func preview(for room: EnvironmentAsset, managedDirectory: URL? = nil, maxPixels: Int = 640) async -> CGImage? {
        let urls = previewURLs(for: room, managedDirectory: managedDirectory)
        let decode = Task.detached(priority: .utility) { () -> CGImage? in
            for url in urls {
                guard !Task.isCancelled, EnvironmentPreviewRowPolicy.isReadableThumbnailFile(url) else { continue }
                if let image = EnvironmentPreviewCard.loadHDRThumbnail(from: url, maxDimension: maxPixels) { return image }
            }
            return nil
        }
        return await withTaskCancellationHandler { await decode.value } onCancel: { decode.cancel() }
    }
}

struct PlayerViewingPlacePicture: View {
    let bundleImage: String
    let fallbackSymbol: String

    /// A bundled picture never changes. It used to be opened and decoded again
    /// on every body pass, on the main thread, while a film was playing.
    @MainActor private static let pictures = NSCache<NSString, UIImage>()

    @MainActor static func picture(_ bundleImage: String) -> UIImage? {
        if let known = pictures.object(forKey: bundleImage as NSString) { return known }
        guard let url = EnvironmentURLPolicy.bundledResourceURL(relativePath: bundleImage),
              let image = UIImage(contentsOfFile: url.path) else { return nil }
        pictures.setObject(image, forKey: bundleImage as NSString)
        return image
    }

    var body: some View {
        if let image = Self.picture(bundleImage) {
            Image(uiImage: image).resizable().scaledToFill().accessibilityHidden(true)
        } else {
            PlayerViewingPlaceSymbol(systemImage: fallbackSymbol)
        }
    }
}
