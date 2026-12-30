#if os(visionOS)
import SwiftUI

/// Lay out the real deck before the first tap so the attachment already
/// has its final bounds. Contextual actions remain separately reachable.
struct ImmersiveControlsAttachmentContent: View {
    @Environment(VPPlayerEngine.self) private var engine
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion
    let isVisible: Bool
    /// The scene can cycle the panorama's screen presets. It does so only while a panorama is
    /// on screen (`offersScreenSizeControl`).
    var showsScreenSizeControl = true
    var roomControlsToggle: (() -> Void)? = nil
    var allowsContextualControls = false
    var usesWideCinemaDeck = false
    /// What the room leaves below its picture; nil outside a room.
    var space: RoomPanelSpace? = nil

    @Environment(AppState.self) private var appState: AppState?

    /// House Lights and Cinema Seats act on the VPStudio Cinema, so they follow the room on
    /// screen. The scene that holds this deck is the one that opened first, whatever it shows now.
    private var isInCinema: Bool { appState?.activeEnvironment == .cinemaEnvironment }
    /// The same rule for Cycle Screen Size, which a panorama's scene ignores in any other room.
    private var offersScreenSizeControl: Bool {
        showsScreenSizeControl && engine.picturePresentation.screen.room?.kind == .open
    }
    private var deckWidth: CGFloat { Self.width(wide: usesWideCinemaDeck) }

    static func width(wide: Bool) -> CGFloat { wide ? 760 : 520 }

    var body: some View {
        if let recovery = engine.immersiveStartupRecovery {
            ImmersiveStartupRecoveryCard(recovery: recovery) { request in
                NotificationCenter.default.post(name: .immersiveControlRecoverSource, object: request)
            }
            .frame(width: deckWidth)
        } else if allowsContextualControls {
            ImmersiveContextualControls(room: space?.height ?? .infinity) { controls }
        } else {
            RoomPanelStack(pageLimit: engine.hasOpenImmersiveControlPanel ? space?.height ?? .infinity : nil) { controls }
        }
    }

    /// Two parts of one `RoomPanelStack`; the deck is the last.
    @ViewBuilder private var controls: some View {
        ImmersiveExpansionStatusReader()
            .frame(maxWidth: deckWidth)
        deck
    }

    private var deck: some View {
        ZStack(alignment: .topLeading) {
            ImmersivePlayerControlsView(
                showsScreenSizeControl: offersScreenSizeControl,
                showsCinemaSeatControl: isInCinema,
                hideRoomControls: roomControlsToggle,
                usesWideCinemaDeck: usesWideCinemaDeck
            )
            .environment(\.roomPanelHeight, space?.height ?? .infinity)
            .frame(width: deckWidth)
            .playerTransportVisibility(isVisible)
            if !isVisible, let roomControlsToggle {
                // During playback the launcher stays out of the line of sight:
                // a small, dim icon at the far lower-left of the deck area that
                // brightens when looked at.
                Button(action: roomControlsToggle) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: ImmersiveControlsPolicy.controlButtonDiameter,
                               height: ImmersiveControlsPolicy.controlButtonDiameter)
                        .glassBackgroundEffect(in: VPPillShape())
                        .contentShape(VPPillShape())
                }
                .buttonStyle(PlayerTransportPressStyle())
                .hoverEffect(.highlight)
                .opacity(ImmersiveControlsPolicy.idleLauncherOpacity)
                .accessibilityLabel("Room Controls")
                .accessibilityHint("Shows playback and environment controls below the movie")
                .frame(width: deckWidth, alignment: .leading)
                .padding(.top, ImmersiveControlsPolicy.idleLauncherDrop)
                .transition(accessibilityReduceMotion ? .identity : .opacity)
            }
        }
    }
}

struct ImmersiveStartupRecoveryCard: View {
    let recovery: ImmersiveStartupRecovery
    let submit: (ImmersiveStartupRecovery.Request) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                if recovery.checkingID != nil {
                    VPQuietLoadingRing(diameter: 20)
                }
                Text(recovery.checkingID == nil ? recovery.title : "Checking next source…")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(recovery.checkingID == nil ? recovery.message : "Your saved position stays unchanged.")
                .font(.callout)
                .foregroundStyle(.white.opacity(0.86))
                .fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { actions }.fixedSize()
                VStack(alignment: .leading, spacing: 6) { actions }
            }
        }
        .foregroundStyle(.white)
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.black.opacity(0.90), in: RoundedRectangle(cornerRadius: VPRadius.card, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("player.immersive.source-recovery")
    }

    @ViewBuilder
    private var actions: some View {
        if let id = recovery.checkingID {
            action("Cancel Check", icon: "xmark", .cancelCheck(id))
        } else {
            if recovery.canCheckNextSource {
                action("Next Source", icon: "forward.end.fill", .nextSource)
            }
            if recovery.canRetry {
                action("Retry", icon: "arrow.clockwise", .retry)
            }
        }
        action("Exit Room", icon: "arrow.uturn.backward", .exitRoom)
    }

    private func action(_ title: String, icon: String, _ intent: ImmersiveStartupRecovery.Action) -> some View {
        Button {
            submit(recovery.request(intent))
        } label: {
            Label(title, systemImage: icon)
                .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(VPButtonStyle(kind: .secondary))
    }
}

private struct ImmersiveExpansionStatusReader: View {
    @Environment(VPPlayerEngine.self) private var engine

    var body: some View {
        if let control = engine.immersiveExpansionControl {
            if let recovery = control.subtitleRecovery {
                ImmersiveSubtitleExpansionRecovery(recovery: recovery) { request in
                    NotificationCenter.default.post(name: .immersiveControlExpandPlayer, object: request)
                }
            } else if control.status != nil {
                ImmersiveExpansionStatus(control: control) { request in
                    NotificationCenter.default.post(name: .immersiveControlExpandPlayer, object: request)
                }
            }
        }
    }
}

struct ImmersiveSubtitleExpansionRecovery: View {
    let recovery: ImmersiveExpansionControl.SubtitleRecovery
    let submit: (ImmersiveExpansionControl.SubtitleRecovery.Request) -> Void

    var body: some View {
        PlayerSubtitleExpansionRecoveryBanner(
            reason: recovery.reason,
            onAction: { submit(recovery.request(.primary)) },
            onDismiss: { submit(recovery.request(.dismiss)) },
            onSubtitles: recovery.reason.action == .expandWithBitmap ? { submit(recovery.request(.subtitles)) } : nil,
            destination: recovery.requirement.destination
        )
    }
}

/// Pending expansion remains cancelable even when the transport auto-hides.
struct ImmersiveExpansionStatus: View {
    let control: ImmersiveExpansionControl
    let onCancel: (ImmersiveExpansionControl.Request) -> Void

    var body: some View {
        if let status = control.status {
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                Label(status, systemImage: "arrow.up.left.and.arrow.down.right")
                    .font(.callout.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                if case .cancel = control.action, let request = control.request {
                    Button("Cancel Expansion", systemImage: "xmark") { onCancel(request) }
                        .buttonStyle(VPButtonStyle(kind: .secondary))
                        .accessibilityHint(control.buttonHint)
                        .accessibilityIdentifier("player.immersive.cancel-expansion")
                }
            }
            .foregroundStyle(.white)
            .padding(16)
            .background(.black.opacity(0.9), in: RoundedRectangle(cornerRadius: VPRadius.card, style: .continuous))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("player.immersive.expansion-status")
        }
    }
}

/// Keep the playback-clock read out of the RealityView and the transport deck.
private struct ImmersiveContextualControls<Controls: View>: View {
    @Environment(VPPlayerEngine.self) private var engine
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion
    /// What the room leaves below its picture.
    let room: CGFloat
    @ViewBuilder let controls: () -> Controls

    private var marker: PlayerSkipMarkerPolicy.Marker? {
        // An open page is not the moment to skip, and it needs the height.
        guard engine.isImmersiveChapterSkipAvailable, !engine.hasOpenImmersiveControlPanel else {
            return nil
        }
        return engine.activeSkipMarker
    }

    var body: some View {
        let marker = marker
        let hasPage = engine.hasOpenImmersiveControlPanel
        RoomPanelStack(pageLimit: hasPage ? room : nil) {
            if let prompt = engine.immersiveNextEpisodePrompt {
                ImmersiveNextEpisodeCard(prompt: prompt, isWithPage: hasPage) { request in
                    NotificationCenter.default.post(name: .immersiveControlNextEpisode, object: request)
                }
            }
            if let marker {
                let request = ImmersiveChapterSkipRequest(
                    sourceRevision: engine.immersiveTimelineRevision, marker: marker
                )
                Button {
                    NotificationCenter.default.post(name: .immersiveControlSkipChapter, object: request)
                } label: {
                    Label(marker.kind.actionTitle, systemImage: "forward.end.fill")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(VPColor.void)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)
                        .frame(minHeight: ImmersiveControlsPolicy.controlButtonDiameter)
                        .background(.white, in: VPPillShape())
                        .contentShape(VPPillShape())
                }
                .buttonStyle(PlayerTransportPressStyle())
                .hoverEffect(.lift)
                .accessibilityHint(marker.kind.accessibilityHint)
                .accessibilityIdentifier("player.immersive.skip-marker")
                .transition(accessibilityReduceMotion ? .identity : .opacity)
            }
            controls()
        }
        .animation(accessibilityReduceMotion ? nil : .easeInOut(duration: 0.18), value: marker)
    }
}

/// This stays visible independently of the transport, including during source
/// lookup. A resolving episode must still have a way to stop it.
private struct ImmersiveNextEpisodeCard: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let prompt: ImmersiveNextEpisodePrompt
    /// One row as wide as an open page, so the page keeps most of its height.
    let isWithPage: Bool
    let submit: (ImmersiveNextEpisodePrompt.Request) -> Void

    private var state: PlayerNextEpisodeActionState { prompt.state }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: VPRadius.card, style: .continuous) }

    var body: some View {
        Group {
            if isWithPage { strip } else { card }
        }
        .foregroundStyle(.white)
        .background(.black.opacity(0.88), in: shape)
        .overlay { shape.strokeBorder(.white.opacity(0.20), lineWidth: 1).allowsHitTesting(false) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("player.immersive.next-episode")
    }

    /// The buttons keep their words where they fit beside the title.
    private var strip: some View {
        ViewThatFits(in: .horizontal) {
            if !dynamicTypeSize.isAccessibilitySize { stripRow(symbolsOnly: false) }
            stripRow(symbolsOnly: true)
        }
        .padding(.leading, 20)
        .padding(.trailing, VPSpace.snug)
        .padding(.vertical, VPSpace.tight)
    }

    private func stripRow(symbolsOnly: Bool) -> some View {
        HStack(spacing: VPSpace.tight) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Up Next: \(state.episodeTitle)")
                    .font(dynamicTypeSize.isAccessibilitySize ? .caption.weight(.semibold) : .callout.weight(.semibold))
                    .lineLimit(1)
                Text(state.status)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.86))
                    .lineLimit(2)
            }
            .frame(minWidth: 0, idealWidth: 180, maxWidth: .infinity, alignment: .leading)
            actions(symbolsOnly: symbolsOnly)
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Up Next")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white.opacity(0.78))
            Text(PlayerAutoPlayNextPromptStylePolicy.headline(for: state.episode))
                .font(.headline.weight(.semibold))
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            Text("Season \(state.episode.seasonNumber), Episode \(state.episode.episodeNumber)")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.86))
            Text(state.status)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.86))
                .fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { actions() }
                    .fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 6) { actions() }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.top, 2)
        }
        .padding(16)
        .frame(maxWidth: dynamicTypeSize.isAccessibilitySize ? 520 : 440, alignment: .leading)
    }

    @ViewBuilder
    private func actions(symbolsOnly: Bool = false) -> some View {
        if !state.isResolving {
            if state.failureMessage == nil {
                if state.episode.needsDownloadChoice {
                    action(state.episode.nextActionTitle, "Choose a downloaded version for the next episode", .play,
                           symbol: symbolsOnly ? "play.fill" : nil, primary: true)
                } else {
                    action("Play Now", "Play next episode now", .play, symbol: symbolsOnly ? "play.fill" : nil, primary: true)
                }
            } else if state.canRetry {
                action("Retry", "Retry next episode", .retry, symbol: symbolsOnly ? "arrow.clockwise" : nil, primary: true)
            }
            if let recovery = state.recoveryAction {
                action(recovery.title, recovery.accessibilityTitle, .recover(recovery), symbol: symbolsOnly ? recovery.symbol : nil)
            }
        }
        if state.isResolving {
            action("Cancel Loading", "Cancel loading next episode", .cancel, symbol: symbolsOnly ? "xmark" : nil)
        } else {
            action("Keep Watching", "Keep watching this episode", .cancel, symbol: symbolsOnly ? "xmark" : nil)
        }
    }

    private func action(_ title: String, _ accessibilityLabel: String, _ request: ImmersiveNextEpisodePrompt.Action,
                        symbol: String? = nil, primary: Bool = false) -> some View {
        Button {
            submit(prompt.request(request))
        } label: {
            Group {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 22, weight: .semibold))
                } else {
                    Text(title).font(.caption.weight(.semibold)).multilineTextAlignment(.center)
                }
            }
                .foregroundStyle(primary ? VPColor.void : .white)
                .padding(.horizontal, symbol == nil ? 16 : 0)
                .padding(.vertical, 8)
                .frame(minWidth: ImmersiveControlsPolicy.controlButtonDiameter,
                       minHeight: ImmersiveControlsPolicy.controlButtonDiameter)
                .background(primary ? .white : .white.opacity(0.13), in: VPPillShape())
                .contentShape(VPPillShape())
        }
        .buttonStyle(PlayerTransportPressStyle())
        .hoverEffect(.highlight)
        .accessibilityLabel(accessibilityLabel)
    }
}

// Resolve each panel after the parent getter returns. Flattening every
// transport layout into the Back destination risks a 1 MiB stack overflow.
private struct ImmersiveControlSection: View {
    let content: @MainActor () -> AnyView

    var body: some View { content() }
}

/// Floating transport controls displayed inside immersive cinema environments.
///
/// Communicates with `PlayerView` via `NotificationCenter` messages and reads
/// the shared `VPPlayerEngine`. When AVKit owns the picture, it keeps its own
/// system controls; the app deck is available separately.
struct ImmersivePlayerControlsView: View {
    @Environment(VPPlayerEngine.self) private var engine
    @Environment(CinemaSettings.self) private var cinemaSettings: CinemaSettings?
    @Environment(AppState.self) private var appState: AppState?
    @AppStorage(PlayerControlPreferences.storageKey) private var controlPreferencesData = Data()
    @State private var roomToolsID: UUID?
    @State private var pendingPlay: PlayerPendingPlay?
    @State private var lightsPanelID: UUID?
    @Environment(\.isEnabled) private var isEnabled

    private var controlPreferences: PlayerControlPreferences { .decode(controlPreferencesData) }
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion
    let showsScreenSizeControl: Bool
    let showsCinemaSeatControl: Bool
    let hideRoomControls: (() -> Void)?
    let usesWideCinemaDeck: Bool

    init(showsScreenSizeControl: Bool = true, showsCinemaSeatControl: Bool = false,
         hideRoomControls: (() -> Void)? = nil, usesWideCinemaDeck: Bool = false) {
        self.showsScreenSizeControl = showsScreenSizeControl
        self.showsCinemaSeatControl = showsCinemaSeatControl
        self.hideRoomControls = hideRoomControls
        self.usesWideCinemaDeck = usesWideCinemaDeck
    }

    private var playPauseControlState: PlayerPlayPauseControlState {
        let state = PlayerPlayPauseControlState.from(
            playbackState: engine.error == nil ? engine.playbackState : .failed,
            isPlaybackRequested: engine.isPlaybackRequested,
            isCurrentlyPlaying: engine.isPlaying,
            hasPlaybackEnded: engine.hasPlaybackEnded
        )
        return pendingPlay?.presentation(for: state) ?? state
    }

    private var playPausePresentation: PlayerControlPresentation {
        PlayerControlPresentationMapper.playPause(for: playPauseControlState)
    }

    var body: some View {
        Group {
            if let presentation = engine.immersiveTrackPicker.presentation {
                ImmersiveControlSection { AnyView(self.trackPanel(presentation)) }
                    .environment(\.cinemaSeatPreview, .init(videoSize: presentation.kind == .cinemaSeats ? engine.videoSize : .zero))
                    .id(presentation.id)
                    .onChange(of: isEnabled) { _, enabled in
                        if !enabled { engine.immersiveTrackPicker.dismiss(presentation.id) }
                    }
                    .onDisappear { engine.immersiveTrackPicker.dismiss(presentation.id) }
            } else if let id = lightsPanelID, engine.immersiveRoomToolsID == id,
                      showsCinemaSeatControl, let cinemaSettings {
                CinemaLightPanel(settings: cinemaSettings,
                    canEdit: { engine.immersiveRoomToolsID == id },
                    onBack: { engine.closeImmersiveRoomTools(id) })
                    .id(id)
                    .onChange(of: isEnabled) { _, enabled in
                        if !enabled { engine.closeImmersiveRoomTools(id) }
                    }
                    .onDisappear { engine.closeImmersiveRoomTools(id) }
            } else if let id = engine.immersiveRoomPickerID, let appState {
                // Change Environment replaces this panel below the screen, as
                // Room Tools does; nothing stands in front of the picture.
                RoomBackdropPicker(state: appState, height: RoomBackdropPicker.inlineHeight,
                                   columns: engine.immersiveRoomPickerColumns, choose: { room in
                    guard engine.closeImmersiveRoomPicker(id) else { return }
                    RoomSwitchHost.requestChoice(room, state: appState)
                }, close: { engine.closeImmersiveRoomPicker(id) })
                    .id(id)
                    .onChange(of: isEnabled) { _, enabled in
                        if !enabled { engine.closeImmersiveRoomPicker(id) }
                    }
            } else if let id = roomToolsID, engine.immersiveRoomToolsID == id {
                ImmersiveRoomToolsPanel(showsScreenSizeControl: showsScreenSizeControl,
                    showsCinemaSeatControl: showsCinemaSeatControl, rateLabel: ImmersiveTrackPicker.speedLabel(engine.playbackRate),
                    picture: engine.picturePresentation,
                    onBack: { engine.closeImmersiveRoomTools(id) }, onSelect: { action in
                        guard engine.closeImmersiveRoomTools(id) else { return }
                        NotificationCenter.default.post(name: action.notification, object: nil)
                    })
                    .id(id)
                    .onChange(of: isEnabled) { _, enabled in
                        if !enabled { engine.closeImmersiveRoomTools(id) }
                    }
                    .onDisappear { engine.closeImmersiveRoomTools(id) }
            } else {
                ImmersiveControlSection { AnyView(self.transportPanel) }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: PlayerPendingPlay.changed, object: engine)) { note in
            pendingPlay = note.userInfo?["request"] as? PlayerPendingPlay
        }
        .padding(.horizontal, 28)
        .padding(.top, RoomPanelSpace.topPadding)
        .padding(.bottom, RoomPanelSpace.bottomPadding)
        // One system glass platter, as the visionOS player's controls use.
        .glassBackgroundEffect(in: RoundedRectangle(cornerRadius: VPRadius.modal, style: .continuous))
    }

    private func trackPanel(_ presentation: ImmersiveTrackPicker.Presentation) -> some View {
        ImmersiveTrackPickerPanel(presentation: presentation, onBack: {
            guard engine.immersiveTrackPicker.presentation?.id == presentation.id else { return }
            if let pageID = presentation.readySourceFinderID {
                engine.immersiveTrackPicker.returnFromReadySourceFinder(pageID, in: presentation.id)
                return
            }
            engine.immersiveTrackPicker.dismiss(presentation.id)
            if presentation.kind.returnsToSubtitles {
                NotificationCenter.default.post(name: .immersiveControlToggleSubtitles, object: nil)
            }
        }, onSelect: { row in
            engine.immersiveTrackPicker.select(row, in: presentation.id)
        }, onRefresh: {
            guard engine.immersiveTrackPicker.presentation?.id == presentation.id else { return }
            NotificationCenter.default.post(name: presentation.kind.notification, object: nil)
        }, onOpenCaptionAppearance: {
            engine.immersiveTrackPicker.openCaptionAppearance(from: presentation.id)
        }, onCaptionEdit: { edit in
            engine.immersiveTrackPicker.editCaptionAppearance(edit, in: presentation.id)
        }, captionAppearanceContext: engine.immersiveTrackPicker.captionAppearanceContext(in: presentation.id),
            captionTiming: engine.immersiveTrackPicker.captionTiming(in: presentation.id), onOpenCaptionTiming: {
            engine.immersiveTrackPicker.openCaptionTiming(from: presentation.id)
        }, onCaptionTimingEdit: { edit in
            engine.immersiveTrackPicker.editCaptionTiming(edit, in: presentation.id)
        }, subtitleCatalog: engine.immersiveTrackPicker.subtitleCatalog(in: presentation.id), onOpenSubtitleCatalog: {
            engine.immersiveTrackPicker.openSubtitleCatalog(from: presentation.id)
        }, onSubtitleCatalogAction: { action in
            engine.immersiveTrackPicker.submitSubtitleCatalog(action, in: presentation.id)
        }, translation: translateSubtitles(in: presentation.id), onOpenSubtitleTranslation: {
            engine.immersiveTrackPicker.openSubtitleTranslation(from: presentation.id)
        }, information: engine.immersiveTrackPicker.about(in: presentation.id),
            episodes: roomEpisodeBrowser(in: presentation.id), onBrowseEpisodes: {
                guard presentation.offersEpisodeBrowser,
                      engine.immersiveTrackPicker.about(in: presentation.id) != nil else { return }
                NotificationCenter.default.post(name: .immersiveControlBrowseEpisodes, object: nil)
            }, sources: roomSourceChoices(in: presentation), onBrowseSources: {
                guard presentation.offersSourceChoices,
                      engine.immersiveTrackPicker.about(in: presentation.id) != nil else { return }
                NotificationCenter.default.post(name: .immersiveControlChooseSource, object: nil)
            }, usesWideCinemaDeck: usesWideCinemaDeck,
            audioOutput: presentation.kind == .audio && !presentation.needsRefresh
                ? ImmersivePlayerAudioOutput(engine: engine, source: engine.immersiveTimelineRevision,
                    menuID: presentation.id) : nil)
    }

    private func roomSourceChoices(in menu: ImmersiveTrackPicker.Presentation) -> PlayerSourceChoiceList? {
        let picker = engine.immersiveTrackPicker
        guard let access = picker.sources(in: menu.id) else { return nil }
        let finder: PlayerSourceChoiceList.RoomFinder?
        if let pageID = menu.readySourceFinderID {
            guard let search = picker.readySourceFinder(pageID, in: menu.id) else { return nil }
            finder = .init(id: pageID, access: search, onDone: { [weak picker] in
                picker?.finishReadySourceFinder(pageID, in: menu.id)
            })
        } else {
            finder = nil
        }
        let findMore: PlayerSourceChoiceList.FindSources? = access.makeReadySearch == nil ? nil : { refinements in
            picker.openReadySourceFinder(in: menu.id, refinements: refinements)
        }
        var cancelCheck: (() -> Void)?
        var failure: PlayerSourceCheckInset.Failure?
        switch menu.sourceSelection {
        case .checking(let id):
            cancelCheck = { engine.immersiveTrackPicker.cancelSourceSelection(id, in: menu.id) }
        case .failed(let message):
            failure = .init(message: message, dismiss: { [weak picker] in
                picker?.dismissSourceSelectionError(message, in: menu.id)
            })
        case .idle: break
        }
        return PlayerSourceChoiceList(current: access.current, streams: access.streams, scope: access.scope,
            currentSourceFailed: access.currentSourceFailed, action: .select { row in
                NotificationCenter.default.post(name: .immersiveControlSelectSource,
                    object: ImmersiveSourceSelectionRequest(menuID: menu.id, row: row))
            }, onFindMore: findMore, isRoom: true, selectionFailure: failure, onCancelCheck: cancelCheck, roomFinder: finder)
    }

    private func translateSubtitles(in menuID: UUID) -> PlayerSubtitleTranslationView? {
        guard let access = engine.immersiveTrackPicker.subtitleTranslation(in: menuID) else { return nil }
        return PlayerSubtitleTranslationView(engine: engine, ai: access.ai, server: access.server, select: access.select,
            isImmersive: true, canPublish: { [weak engine] in
                engine?.immersiveTrackPicker.subtitleTranslation(in: menuID) != nil
            })
    }

    private func roomEpisodeBrowser(in menuID: UUID) -> PlayerEpisodesSheet? {
        guard let access = engine.immersiveTrackPicker.episodes(in: menuID) else { return nil }
        return PlayerEpisodesSheet(title: access.title, currentEpisodeTitle: access.episodeTitle,
            appState: access.appState, mediaID: access.mediaID, imdbID: access.imdbID, tmdbID: access.tmdbID,
            seriesBackdropURL: access.backdropURL, seriesPosterURL: access.posterURL, includesProgress: access.includesProgress,
            isPlaying: access.model.isPlaying, onSelect: access.onSelect, model: access.model,
            workspace: access.workspace, allowsOnlineCatalog: access.allowsOnlineCatalog, isRoom: true,
            downloadVersionTarget: access.downloadVersionTarget, nextGuideCandidate: access.nextGuideCandidate,
            playingSource: access.playingSource)
    }

    private var transportPanel: some View {
        let source = engine.immersiveTimelineRevision
        return VStack(spacing: VPSpace.tight) {
            HStack(spacing: VPSpace.tight) {
                controlButton(icon: "chevron.left", size: .headline) {
                    NotificationCenter.default.post(name: .immersiveControlClosePlayer, object: source)
                }
                .foregroundStyle(.white)
                .accessibilityLabel("Close player")
                .accessibilityHint("Returns to the title without losing your position.")
                .accessibilityIdentifier("player.room.close")
                ImmersiveMediaHeader(engine: engine, showsLabels: controlPreferences.prefersDockLabels)
                if showsCinemaSeatControl, let cinemaSettings {
                    let mode = cinemaSettings.lightMode
                    let level = mode.dimLevel(requested: engine.isPlaybackRequested, paused: engine.pausedInCinema,
                                              ended: engine.hasPlaybackEnded, failed: engine.playbackState == .failed)
                    CinemaLightsButton(mode: mode, lowered: level > 0, partiallyRaised: level > 0 && level < 1) {
                        lightsPanelID = engine.openImmersiveRoomTools(source: source)
                    }
                }
                if let hideRoomControls {
                    controlButton(icon: "chevron.down", size: .callout, action: hideRoomControls)
                        .accessibilityLabel("Hide Room Controls")
                }
            }
            ImmersivePlayerTimeline(engine: engine, motionAnimationsEnabled: !accessibilityReduceMotion,
                                    seekInterval: controlPreferences.skipBackwardSeconds,
                                    forwardSeekInterval: controlPreferences.skipForwardSeconds,
                                    timelineClock: controlPreferences.timelineClock)
            // Like the system player: one row, transport in the middle, tracks
            // on the left and room actions on the right. Narrow decks and large
            // text keep the two-row layout.
            ViewThatFits(in: .horizontal) {
                ImmersiveControlSection { AnyView(self.singleControlRow) }
                VStack(spacing: VPSpace.tight) {
                    ImmersiveControlSection { AnyView(self.transportRow) }
                    ImmersiveControlSection { AnyView(self.secondaryControlsRow) }
                }
            }
            if engine.immersiveExpansionControl?.action == .windowOnly {
                Text("To expand, choose another source.")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: - Transport Row

    /// Mute lives in Audio here (with the volume); the two-row deck keeps it.
    private var singleControlRow: some View {
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                trackControl(
                    .subtitles, icon: engine.subtitlesEnabled ? "captions.bubble.fill" : "captions.bubble",
                    highlighted: engine.subtitlesEnabled, showsTitle: false,
                    notification: .immersiveControlToggleSubtitles
                )
                .modifier(RoomSubtitlesWait(reason: engine.subtitlesWait, status: engine.subtitleStatusTitle))
                trackControl(.audio, icon: "waveform", highlighted: engine.volume <= 0, showsTitle: false,
                             notification: .immersiveControlToggleAudio)
            }
            // About 690 of the wide deck's 704 points; larger text falls back.
            Spacer(minLength: 8)
            ImmersiveControlSection { AnyView(self.transportRow(spacing: 6)) }
            Spacer(minLength: 8)
            roomNavigation(showsTitles: false)
        }
        .foregroundStyle(.white)
        .fixedSize(horizontal: true, vertical: false)
    }

    private var transportRow: some View { transportRow(spacing: 24) }

    private func transportRow(spacing: CGFloat) -> some View {
        HStack(spacing: spacing) {
            chapterControl(
                icon: "backward.end.fill",
                label: "Previous chapter",
                notification: .immersiveControlPreviousChapter
            )

            // Seek back
            controlButton(icon: controlPreferences.backSymbol, size: .body, inTransport: true) {
                NotificationCenter.default.post(name: .immersiveControlSeekBack, object: nil)
            }
            .accessibilityLabel("Rewind \(controlPreferences.skipBackwardSeconds) seconds")
            .modifier(PlayerRelativeSeekAvailability {
                engine.relativeSeekDecision(in: engine.immersiveEpisodeTimeline,
                    offset: -TimeInterval(controlPreferences.skipBackwardSeconds), state: engine.playbackState)
            })
            .accessibilityIdentifier("player.room.skipBackward")

            playPauseButton

            // Seek forward
            controlButton(icon: controlPreferences.forwardSymbol, size: .body, inTransport: true) {
                NotificationCenter.default.post(name: .immersiveControlSeekForward, object: nil)
            }
            .accessibilityLabel("Fast forward \(controlPreferences.skipForwardSeconds) seconds")
            .modifier(PlayerRelativeSeekAvailability {
                engine.relativeSeekDecision(in: engine.immersiveEpisodeTimeline,
                    offset: TimeInterval(controlPreferences.skipForwardSeconds), state: engine.playbackState)
            })
            .accessibilityIdentifier("player.room.skipForward")

            chapterControl(
                icon: "forward.end.fill",
                label: "Next chapter",
                notification: .immersiveControlNextChapter
            )
        }
        .foregroundStyle(.white)
    }

    /// Chapter prev/next button that always occupies its slot so the transport
    /// row never reflows when chapter metadata loads mid-session (which could
    /// shift a seek button under the user's gaze and cause an accidental tap).
    private func chapterControl(
        icon: String,
        label: String,
        notification: Notification.Name
    ) -> some View {
        let hasChapters = !engine.chapters.isEmpty
        return controlButton(icon: icon, size: .caption, inTransport: true) {
            NotificationCenter.default.post(name: notification, object: nil)
        }
        .disabled(engine.isReconnecting)
        .accessibilityLabel(label)
        .accessibilityValue(engine.isReconnecting ? PlayerReconnect.reason : "")
        // Dimmed like the skip buttons beside it.
        .opacity(!hasChapters ? 0 : engine.isReconnecting ? 0.45 : 1)
        .animation(accessibilityReduceMotion ? nil : .easeInOut(duration: 0.18), value: hasChapters)
        .allowsHitTesting(hasChapters)
        .accessibilityHidden(!hasChapters)
    }

    /// Prominent center play/pause control. Shows a spinner while buffering so a
    /// frozen frame in a dark immersive space never looks like an unresponsive tap.
    private var playPauseButton: some View {
        let renderedAction = playPauseControlState.action
        return Button {
            NotificationCenter.default.post(name: .immersiveControlTogglePlayPause, object: renderedAction)
        } label: {
            ZStack {
                Circle()
                    .fill(.white.opacity(0.16))
                    .frame(width: 64, height: 64)
                if playPauseControlState.showsPendingPlaybackProgress {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .tint(.white)
                        .scaleEffect(1.45)
                        .transition(bufferingTransition)
                    Image(systemName: playPausePresentation.symbolName)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .transition(bufferingTransition)
                } else {
                    Image(systemName: playPausePresentation.symbolName)
                        .font(.title.weight(.semibold))
                        .foregroundStyle(.white)
                        .transition(accessibilityReduceMotion ? .identity : .opacity)
                }
            }
            .animation(
                accessibilityReduceMotion ? nil : .easeInOut(duration: ImmersiveControlsPolicy.bufferingIndicatorTransitionDuration),
                value: playPauseControlState
            )
        }
        .buttonStyle(PlayerTransportPressStyle())
        .hoverEffect(.highlight)
        .accessibilityLabel(playPausePresentation.label)
        .accessibilityValue(playPausePresentation.accessibilityValue)
        .accessibilityHint(
            // The failed case previously fell through to "toggle playback"
            // while the button was actually offering Retry.
            playPauseControlState == .failed
                ? "Playback failed. Double-tap to retry."
                : (playPauseControlState.showsPendingPlaybackProgress
                    ? "Playback is loading. Double-tap to pause the request."
                    : "Double-tap to toggle playback.")
        )
    }

    private var bufferingTransition: AnyTransition {
        accessibilityReduceMotion ? .identity : .opacity.combined(with: .scale(scale: 0.92))
    }

    // MARK: - Secondary Controls

    private var secondaryControlsRow: some View {
        ViewThatFits(in: .horizontal) {
            roomToolbar(showsTrackTitles: true, showsNavigationTitles: true)
                .fixedSize(horizontal: true, vertical: false)
            roomToolbar(showsTrackTitles: false, showsNavigationTitles: true)
                .fixedSize(horizontal: true, vertical: false)
            roomToolbar(showsTrackTitles: false, showsNavigationTitles: false)
                .fixedSize(horizontal: true, vertical: false)
            VStack(spacing: 6) {
                trackControls(showsTitles: false)
                roomNavigation(showsTitles: false)
            }
        }
        .foregroundStyle(.white)
    }

    private func roomToolbar(showsTrackTitles: Bool, showsNavigationTitles: Bool) -> some View {
        ImmersiveControlSection {
            AnyView(HStack(spacing: 6) {
                self.trackControls(showsTitles: showsTrackTitles)
                self.roomNavigation(showsTitles: showsNavigationTitles)
            })
        }
    }

    private func trackControls(showsTitles: Bool) -> some View {
        HStack(spacing: 6) {
            trackControl(
                .subtitles, icon: engine.subtitlesEnabled ? "captions.bubble.fill" : "captions.bubble",
                highlighted: engine.subtitlesEnabled, showsTitle: showsTitles,
                notification: .immersiveControlToggleSubtitles
            )
            .modifier(RoomSubtitlesWait(reason: engine.subtitlesWait, status: engine.subtitleStatusTitle))
            trackControl(.audio, icon: "waveform", highlighted: false, showsTitle: showsTitles,
                         notification: .immersiveControlToggleAudio)
            muteControl(showsTitle: showsTitles)
        }
    }

    private func muteControl(showsTitle: Bool) -> some View {
        let source = engine.immersiveTimelineRevision
        let muted = engine.volume <= 0
        return roomTool(muted ? "Unmute" : "Mute", reservesTitle: "Unmute",
                        icon: muted ? "speaker.slash.fill" : "speaker.wave.2.fill", highlighted: muted,
                        showsTitle: showsTitle) {
            ImmersivePlayerOutputRequest(source: source, menuID: nil, change: .toggleMute).post()
        }
        .accessibilityHint("Changes this player’s sound without leaving the room")
        .accessibilityIdentifier("player.immersive.mute")
    }

    private func roomNavigation(showsTitles: Bool) -> some View {
        let source = engine.immersiveTimelineRevision
        return HStack(spacing: 6) {
            roomTool("Tools", icon: "ellipsis", highlighted: false, showsTitle: showsTitles) {
                roomToolsID = engine.openImmersiveRoomTools(source: source)
            }
            .accessibilityLabel("Room Tools")
            .accessibilityHint("Opens video details, speed, and room options")
            .accessibilityIdentifier("player.immersive.tools")
            if let control = engine.immersiveExpansionControl {
                let request = control.request
                let canExpand = control.action == .expand || control.action == .revealExpanded
                controlButton(icon: "arrow.up.left.and.arrow.down.right", size: .callout) {
                    guard canExpand, let request else { return }
                    NotificationCenter.default.post(name: .immersiveControlExpandPlayer, object: request)
                }
                .disabled(!canExpand)
                .opacity(canExpand ? 1 : 0.5)
                .accessibilityLabel(control.buttonTitle)
                .accessibilityHint(control.buttonHint)
                .accessibilityHidden(control.status != nil && !canExpand)
                .accessibilityIdentifier("player.immersive.expand")
            }

            exitImmersiveButton(showsTitle: showsTitles)
        }
    }

    private func exitImmersiveButton(showsTitle: Bool) -> some View {
        Button {
            NotificationCenter.default.post(name: .immersiveControlDismiss, object: nil)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "xmark")
                if showsTitle { Text("Exit") }
            }
            .font(.system(.callout, design: .default).weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, showsTitle ? 16 : 0)
            .frame(minWidth: ImmersiveControlsPolicy.controlButtonDiameter,
                   minHeight: ImmersiveControlsPolicy.controlButtonDiameter)
            .background(.white.opacity(0.08), in: VPPillShape())
            .contentShape(VPPillShape())
        }
        .buttonStyle(PlayerTransportPressStyle())
        .hoverEffect(.highlight)
        .accessibilityLabel("Exit immersive space")
        .accessibilityHint("Closes the cinema environment and returns to the window")
    }

    private func trackControl(
        _ kind: ImmersiveTrackPicker.Kind,
        icon: String,
        highlighted: Bool,
        showsTitle: Bool,
        notification: Notification.Name
    ) -> some View {
        roomTool(kind.title, icon: icon, highlighted: highlighted, showsTitle: showsTitle) {
            NotificationCenter.default.post(name: notification, object: nil)
        }
        .accessibilityHint(kind == .audio
            ? "Choose audio tracks or change playback volume without leaving the room"
            : "Choose a track here without leaving the environment")
    }

    private func roomTool(_ title: String, reservesTitle: String? = nil, icon: String,
                          highlighted: Bool, showsTitle: Bool, action: @escaping () -> Void) -> some View {
        let diameter = ImmersiveControlsPolicy.controlButtonDiameter
        return Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.callout).accessibilityHidden(true)
                if showsTitle {
                    ZStack {
                        if let reservesTitle { Text(reservesTitle).hidden() }
                        Text(title)
                    }
                    .font(.caption2.weight(.semibold))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(minWidth: diameter, minHeight: diameter)
            .background(.white.opacity(highlighted ? 0.22 : 0.08), in: RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
        }
        .buttonStyle(PlayerTransportPressStyle())
        .hoverEffect(.highlight)
        .accessibilityLabel(title)
    }

    // MARK: - Helpers

    private func controlButton(
        icon: String,
        size: Font.TextStyle,
        inTransport: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        let diameter = ImmersiveControlsPolicy.controlButtonDiameter
        // The skip and chapter buttons stay round beside the round Play button, as in the
        // window's dock; every other control takes the app's one silhouette.
        let shape = inTransport ? AnyShape(Circle()) : AnyShape(VPPillShape())
        return Button(action: action) {
            Image(systemName: icon)
                .font(.system(size, design: .default))
                .frame(width: diameter, height: diameter)
                // A faint at-rest surface so the control reads as tappable at
                // distance, brightening under the system hover highlight.
                .background(.white.opacity(0.08), in: shape)
                .contentShape(shape)
        }
        .buttonStyle(PlayerTransportPressStyle())
        .hoverEffect(.highlight)
    }
}

struct ImmersiveRoomToolsPanel: View {
    enum Action: CaseIterable {
        case about, speed, screenSize, cinemaSeats, environment

        var title: LocalizedStringKey {
            switch self {
            case .about: "About This Video"
            case .speed: "Playback Speed"
            case .screenSize: "Cycle Screen Size"
            case .cinemaSeats: "Cinema Seats"
            case .environment: "Change Environment"
            }
        }

        var icon: String {
            switch self {
            case .about: "info.circle"
            case .speed: "speedometer"
            case .screenSize: "tv"
            case .cinemaSeats: "sofa"
            case .environment: "mountain.2"
            }
        }

        var notification: Notification.Name {
            switch self {
            case .about: .immersiveControlShowAbout
            case .speed: .immersiveControlChooseSpeed
            case .screenSize: .immersiveControlCycleScreenSize
            case .cinemaSeats: .immersiveControlChooseCinemaSeat
            case .environment: .immersiveControlRequestEnvironmentSwitch
            }
        }

        static func available(screenSize: Bool, cinemaSeats: Bool) -> [Self] {
            allCases.filter { action in
                switch action {
                case .screenSize: screenSize
                case .cinemaSeats: cinemaSeats
                default: true
                }
            }
        }
    }

    let showsScreenSizeControl: Bool
    let showsCinemaSeatControl: Bool
    let rateLabel: String
    var picture: PlayerPicturePresentation? = nil
    let onBack: () -> Void
    let onSelect: (Action) -> Void
    @State private var editingRoom: RoomScreenPreferences.Room?
    /// The Video Format page, the window's own choices (J52).
    @State private var showsVideoFormat = false
    @Environment(AppState.self) private var appState: AppState?

    /// A row only while VPStudio Player owns a picture format (never for
    /// Apple's player) and the choices can be shown.
    static func offersVideoFormat(_ picture: PlayerPicturePresentation?, hasAppState: Bool) -> Bool {
        hasAppState && picture?.format != nil && picture?.formatOwner != nil
    }

    var body: some View {
        Group {
            if isEditingScreen, let picture, let room = picture.screen.room {
                RoomPanelPage(title: "Screen", backLabel: "Back to Room Tools", onBack: back) {
                    RoomScreenReset(picture: picture, room: room)
                } content: {
                    RoomScreenControls(picture: picture)
                        .padding(.horizontal, 12)
                } footer: { EmptyView() }
            } else if isShowingVideoFormat, let picture {
                RoomPanelPage(title: "Video Format", backLabel: "Back to Room Tools", onBack: back) { EmptyView() } content: {
                    PlayerFormatChoice(picture: picture)
                        .padding(.horizontal, 12)
                } footer: { EmptyView() }
            } else {
                RoomPanelPage(title: "Room Tools", backLabel: "Back to playback controls", onBack: back) {
                    if let room = picture?.screen.room { screenButton(room) }
                } content: {
                    VStack(alignment: .leading, spacing: 10) { tools }
                } footer: { EmptyView() }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("player.immersive.room-tools-panel")
    }

    private func screenButton(_ room: RoomScreenPreferences.Room) -> some View {
        Button {
            guard picture?.screen.room == room else { return }
            editingRoom = room
        } label: {
            Label("Screen", systemImage: "rectangle.inset.filled")
                .font(.callout.weight(.semibold))
                .padding(.horizontal, 14)
                .frame(minHeight: ImmersiveControlsPolicy.controlButtonDiameter)
                .background(.white.opacity(0.09), in: VPPillShape())
                .contentShape(VPPillShape())
        }
        .buttonStyle(PlayerTransportPressStyle())
        .hoverEffect(.highlight)
        .accessibilityIdentifier("room.tools.screen")
    }

    @ViewBuilder private var tools: some View {
        ForEach(Action.available(screenSize: showsScreenSizeControl, cinemaSeats: showsCinemaSeatControl), id: \.self) { action in
            toolRow(action)
            if action == .speed, Self.offersVideoFormat(picture, hasAppState: appState != nil),
               let summary = picture?.format?.summary {
                videoFormatRow(summary)
            }
        }
    }

    private var isEditingScreen: Bool {
        editingRoom != nil && editingRoom == picture?.screen.room
    }

    private var isShowingVideoFormat: Bool {
        showsVideoFormat && Self.offersVideoFormat(picture, hasAppState: appState != nil)
    }

    private func back() {
        if isEditingScreen { editingRoom = nil } else if isShowingVideoFormat { showsVideoFormat = false } else { onBack() }
    }

    private func videoFormatRow(_ summary: String) -> some View {
        Button { showsVideoFormat = true } label: {
            HStack(spacing: 12) {
                Image(systemName: "pano")
                    .font(.system(size: 20, weight: .semibold))
                    .frame(width: 32)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Video Format").font(.callout.weight(.semibold))
                    Text(summary)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.8))
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.75))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(minHeight: ImmersiveControlsPolicy.controlButtonDiameter)
            .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
        }
        .buttonStyle(PlayerTransportPressStyle())
        .hoverEffect(.highlight)
        .accessibilityLabel("Video Format")
        .accessibilityValue(summary)
        .accessibilityIdentifier("room.tools.videoFormat")
    }

    private func toolRow(_ action: Action) -> some View {
        Button {
            onSelect(action)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: action.icon)
                    .font(.system(size: 20, weight: .semibold))
                    .frame(width: 32)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(action.title).font(.callout.weight(.semibold))
                    if action == .speed {
                        Text(rateLabel)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.8))
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if action != .screenSize {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.75))
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(minHeight: ImmersiveControlsPolicy.controlButtonDiameter)
            .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
        }
        .buttonStyle(PlayerTransportPressStyle())
        .hoverEffect(.highlight)
    }
}

struct ImmersiveMediaHeader: View {
    let engine: VPPlayerEngine
    var showsLabels = true

    var body: some View {
        let preview = engine.immersiveScrubFeedback.presentation(for: engine.immersiveTimelineRevision,
            episodeInterval: engine.immersiveEpisodeTimeline.episodeInterval)
        let scrubbing = engine.immersiveScrubFeedback.hasContact(for: engine.immersiveTimelineRevision)
        header
            .frame(minHeight: 48)
            .opacity(preview == nil ? 1 : 0)
            .allowsHitTesting(!scrubbing)
            .accessibilityHidden(scrubbing)
            .overlay(alignment: .leading) {
                if let preview { scrubReadout(preview) }
            }
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    @ViewBuilder private var header: some View {
        if let links = engine.immersiveEpisodeLinks {
            ImmersiveEpisodeHeader(links: links, chapter: chapterRail.title(atSourceTime: engine.currentTime),
                                   showsLabels: showsLabels) { request in
                NotificationCenter.default.post(name: .immersiveControlEpisodeLink, object: request)
            }
            .buttonStyle(PlayerTransportPressStyle())
        } else {
            title
        }
    }

    private var chapterRail: PlayerChapterRail {
        PlayerChapterRail(chapters: engine.chapters, clock: engine.immersiveEpisodeTimeline)
    }

    private var title: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title = engine.currentTitle {
                Text(title)
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .minimumScaleFactor(0.78)
            }
            if let chapter = chapterRail.title(atSourceTime: engine.currentTime) {
                Text(chapter)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .minimumScaleFactor(0.82)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Use the existing header bounds. An overflowing card can be clipped
    /// by a RealityKit attachment; reserving extra height can move the
    /// entire dock including the rail currently under the user's pinch.
    private func scrubReadout(_ preview: ImmersiveScrubFeedback.Presentation) -> some View {
        GeometryReader { geometry in
            HStack(spacing: 12) {
                if let picture = preview.image, geometry.size.width >= 184 {
                    let height = min(48, geometry.size.height)
                    SecureArtworkImagePolicy.image(from: picture)
                        .resizable()
                        .scaledToFit()
                        .frame(width: height * 16 / 9, height: height)
                        .clipShape(.rect(cornerRadius: VPRadius.tag, style: .continuous))
                }
                ViewThatFits(in: .vertical) {
                    VStack(alignment: .leading, spacing: 2) {
                        scrubClock(preview.elapsed)
                        if let chapter = chapterRail.title(atSourceTime: preview.time) {
                            Text(chapter)
                                .font(.subheadline)
                                .foregroundStyle(.white.opacity(0.72))
                                .lineLimit(1)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    scrubClock(preview.elapsed)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: .infinity, alignment: .center)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true) // The real timeline announces the time and chapter.
    }

    private func scrubClock(_ time: TimeInterval) -> some View {
        Text(PlayerScrubPolicy.previewLabel(for: time))
            .font(.headline.monospacedDigit())
            .foregroundStyle(.white)
            .lineLimit(1)
    }
}

/// Keep clock ticks and drag previews out of the enclosing transport panel.
struct ImmersivePlayerTimeline: View {
    let engine: VPPlayerEngine
    let motionAnimationsEnabled: Bool
    let seekInterval: Int
    let forwardSeekInterval: Int
    var timelineClock: PlayerControlPreferences.TimelineClock = .remaining

    var body: some View {
        let source = engine.immersiveTimelineRevision
        ImmersiveTimelineSource(engine: engine, source: source, motionAnimationsEnabled: motionAnimationsEnabled,
                                seekInterval: seekInterval, forwardSeekInterval: forwardSeekInterval, timelineClock: timelineClock)
            .id(source)
    }
}

private struct ImmersiveTimelineSource: View {
    let engine: VPPlayerEngine
    let source: UUID
    let motionAnimationsEnabled: Bool
    let seekInterval: Int
    let forwardSeekInterval: Int
    let timelineClock: PlayerControlPreferences.TimelineClock
    @State private var isScrubbing = false
    @State private var scrubTime: TimeInterval = 0
    @State private var dragContact: ImmersiveScrubFeedback.Contact?

    var body: some View {
        PlayerProgressScrubberView(engine: engine, isScrubbing: $isScrubbing, scrubTime: $scrubTime,
            sourceRevision: source, ownsSource: { engine.immersiveTimelineRevision == source },
            motionAnimationsEnabled: motionAnimationsEnabled, seekInterval: seekInterval, seekPreviewImage: nil,
            onScrubBegin: {
                guard dragContact == nil, engine.immersiveTimelineRevision == source else { return }
                let contact = engine.immersiveScrubFeedback.begin(sourceRevision: source,
                    episodeInterval: engine.immersiveEpisodeTimeline.episodeInterval)
                dragContact = contact
                NotificationCenter.default.post(name: .immersiveControlScrubBegan, object: contact)
            }, onPreviewRequest: { time in
                guard let dragContact, engine.immersiveTimelineRevision == source,
                      dragContact.episodeInterval == engine.immersiveEpisodeTimeline.episodeInterval else { return }
                engine.immersiveScrubFeedback.move(to: time, duration: engine.duration, contact: dragContact)
            }, onSeek: submitSeek,
            onScrubEnd: endDrag, forwardSeekInterval: forwardSeekInterval,
            rendersPreviewInTimeline: false, layout: .immersive, episodeInterval: engine.immersiveEpisodeInterval,
            timelineClock: timelineClock)
            .onDisappear(perform: endDrag)
    }

    private func submitSeek(_ time: TimeInterval) {
        let interval = if let dragContact { dragContact.episodeInterval }
            else { engine.immersiveEpisodeTimeline.episodeInterval }
        let request = ImmersiveTimelineSeek(sourceRevision: source, time: time, episodeInterval: interval)
        NotificationCenter.default.post(name: .immersiveControlSeekToTime, object: request)
    }

    private func endDrag() {
        guard let dragContact else { return }
        engine.immersiveScrubFeedback.end(dragContact)
        self.dragContact = nil
        NotificationCenter.default.post(name: .immersiveControlScrubEnded, object: nil)
    }
}

private struct ImmersivePlayerAudioOutput: View {
    let engine: VPPlayerEngine
    let source: UUID
    let menuID: UUID

    var body: some View {
        PlayerToolsVolumeControl(volume: Binding(get: { engine.volume }, set: {
            ImmersivePlayerOutputRequest(source: source, menuID: menuID, change: .volume($0)).post()
        }), onToggleMute: {
            ImmersivePlayerOutputRequest(source: source, menuID: menuID, change: .toggleMute).post()
        })
    }
}

private struct ImmersiveTrackPickerPanel: View {
    @Environment(\.dynamicTypeSize) private var textSize
    let presentation: ImmersiveTrackPicker.Presentation
    let onBack: () -> Void
    let onSelect: (UUID) -> Void
    let onRefresh: () -> Void
    let onOpenCaptionAppearance: () -> Void
    let onCaptionEdit: (ImmersiveTrackPicker.CaptionEdit) -> Void
    let captionAppearanceContext: PlayerCaptionAppearanceContext?
    let captionTiming: ImmersiveTrackPicker.CaptionTiming?
    let onOpenCaptionTiming: () -> Void
    let onCaptionTimingEdit: (ImmersiveTrackPicker.TimingEdit) -> Void
    let subtitleCatalog: ImmersiveSubtitleCatalog.Snapshot?
    let onOpenSubtitleCatalog: () -> Void
    let onSubtitleCatalogAction: (ImmersiveSubtitleCatalog.Action) -> Bool
    let translation: PlayerSubtitleTranslationView?
    let onOpenSubtitleTranslation: () -> Void
    let information: PlayerMediaInformation?
    let episodes: PlayerEpisodesSheet?
    let onBrowseEpisodes: () -> Void
    let sources: PlayerSourceChoiceList?
    let onBrowseSources: () -> Void
    let usesWideCinemaDeck: Bool
    let audioOutput: ImmersivePlayerAudioOutput?

    /// Sources, Episodes and Translate scroll inside themselves.
    private var scrollsInside: Bool {
        switch presentation.kind {
        case .sources: sources != nil
        case .episodes: episodes != nil
        case .subtitleTranslation: translation != nil
        default: false
        }
    }

    private var title: LocalizedStringKey {
        presentation.readySourceFinderID == nil ? LocalizedStringKey(presentation.kind.title) : "Find More Sources"
    }

    private var backLabel: LocalizedStringKey {
        presentation.readySourceFinderID != nil ? "Back to Playback Sources"
            : presentation.kind.returnsToSubtitles ? "Back to Subtitles" : "Back to playback controls"
    }

    /// At the standard sizes the subtitle tools stay in view under the tracks. At the largest they
    /// would leave the tracks no room, so they follow the last track.
    private var keepsToolsInView: Bool { !textSize.isAccessibilitySize }

    var body: some View {
        RoomPanelPage(title: title, backLabel: backLabel, onBack: onBack, scrolls: !scrollsInside) { EmptyView() } content: {
            ImmersiveControlSection { AnyView(self.page) }
            if !keepsToolsInView { captionTools }
        } footer: {
            if keepsToolsInView { captionTools }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var page: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let audioOutput {
                audioOutput
                Divider()
            }
            if presentation.kind == .sources {
                if let sources {
                    let height: CGFloat = textSize.isAccessibilitySize ? 420 : 330
                    ImmersiveControlSection { AnyView(sources) }
                        .frame(idealHeight: height, maxHeight: height)
                } else {
                    availabilityNotice("The video changed. Reopen Playback Sources for the current video.",
                        action: "Refresh Sources")
                }
            } else if presentation.kind == .episodes {
                if let episodes {
                    ImmersiveControlSection { AnyView(episodes) }
                        .frame(idealHeight: 380)
                } else {
                    availabilityNotice("The video changed. Open Episodes for the current series.", action: "Refresh Episodes")
                }
            } else if presentation.kind == .about {
                if let information {
                    if presentation.offersEpisodeBrowser || presentation.offersSourceChoices {
                        RoomPanelToolGrid {
                            if presentation.offersEpisodeBrowser {
                                captionTool("Browse Episodes", icon: "rectangle.stack", identifier: "episodes",
                                            hint: "Find an episode without leaving the room", action: onBrowseEpisodes)
                            }
                            if presentation.offersSourceChoices {
                                captionTool("Playback Sources", icon: "film.stack", identifier: "sources",
                                            hint: "Switch to another source without leaving this room", action: onBrowseSources)
                            }
                        }
                    }
                    PlayerMediaInformationView(information: information, isRoom: true)
                } else {
                    availabilityNotice("The video changed. Reopen About for the current video.", action: "Refresh About")
                }
            } else if presentation.kind == .captionAppearance {
                if let captionAppearanceContext {
                    ImmersiveCaptionAppearanceEditor(context: captionAppearanceContext, onEdit: onCaptionEdit)
                } else {
                    Text("The video changed. Go back to Subtitles to edit the current video.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if presentation.kind == .captionTiming {
                if let captionTiming {
                    ImmersiveCaptionTimingEditor(timing: captionTiming, onEdit: onCaptionTimingEdit)
                } else {
                    Text("This subtitle changed. Go back to Subtitles to adjust the current track.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if presentation.kind == .subtitleCatalog {
                if let subtitleCatalog {
                    ImmersiveSubtitleCatalogView(snapshot: subtitleCatalog, onAction: onSubtitleCatalogAction)
                } else {
                    Text("This video changed. Go back to Subtitles to search again.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if presentation.kind == .subtitleTranslation {
                if let translation {
                    translation
                } else {
                    Text("This video changed. Go back to Subtitles to choose the current track.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if presentation.needsRefresh, presentation.kind == .speed {
                availabilityNotice("The video changed. Reopen the speed choices for the current video.", action: "Refresh Speeds")
            } else if presentation.needsRefresh, presentation.kind == .cinemaSeats {
                availabilityNotice("The viewing session changed. Reopen seats for the current room.", action: "Refresh Seats")
            } else if presentation.needsRefresh {
                availabilityNotice("Tracks changed. Refresh to choose from the current source.")
            } else if presentation.kind == .speed {
                ImmersiveControlSection { AnyView(self.speedChoices) }
            } else if presentation.kind == .cinemaSeats {
                CinemaRoomSeatGrid(rows: presentation.rows, wide: usesWideCinemaDeck, onSelect: onSelect)
            } else if presentation.rows.isEmpty {
                availabilityNotice("No selectable audio tracks for this source.")
            } else if presentation.kind == .audio {
                ImmersiveAudioTrackMenu(rows: presentation.rows, onSelect: onSelect)
            } else {
                if let note = presentation.note {
                    Text(note).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                trackRows
                if presentation.kind == .subtitles, presentation.rows.count == 1 {
                    availabilityNotice("No other subtitles are loaded for this source.")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var hasCaptionTools: Bool {
        !presentation.needsRefresh && (presentation.offersSubtitleCatalog || presentation.offersSubtitleTranslation
            || presentation.offersCaptionTiming || (presentation.offersCaptionAppearance && captionAppearanceContext != nil))
    }

    @ViewBuilder private var captionTools: some View {
        if hasCaptionTools {
            RoomPanelToolGrid {
                if presentation.offersSubtitleCatalog {
                    captionTool("Find Subtitles", icon: "magnifyingglass", identifier: "find",
                                hint: "Searches online for captions for this video", action: onOpenSubtitleCatalog)
                }
                if presentation.offersSubtitleTranslation {
                    captionTool("Translate Subtitles", icon: "character.bubble", identifier: "translate",
                                hint: "Choose a language and review what the provider receives", action: onOpenSubtitleTranslation)
                }
                if presentation.offersCaptionTiming {
                    captionTool("Subtitle Timing", icon: "timer", identifier: "timing",
                                hint: "Moves subtitles earlier or later", action: onOpenCaptionTiming)
                }
                if presentation.offersCaptionAppearance, let captionAppearanceContext {
                    captionTool("Text Caption Style", icon: "textformat", identifier: "appearance",
                                hint: "Adjusts size, color and background for text captions",
                                detail: captionAppearanceContext.shortcutDetail, action: onOpenCaptionAppearance)
                }
            }
        }
    }

    private func captionTool(_ title: LocalizedStringKey, icon: String, identifier: String,
                             hint: LocalizedStringKey, detail: String? = nil, action: @escaping () -> Void) -> some View {
        ImmersiveControlSection {
            AnyView(self.captionToolButton(title, icon: icon, identifier: identifier, hint: hint, detail: detail, action: action))
        }
    }

    private func captionToolButton(_ title: LocalizedStringKey, icon: String, identifier: String,
                                   hint: LocalizedStringKey, detail: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                    if let detail {
                        Text(detail).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .accessibilityHidden(true)
            }
            .font(.callout.weight(.semibold))
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(maxHeight: .infinity)
            .frame(minHeight: ImmersiveControlsPolicy.controlButtonDiameter)
            .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityHint(hint)
        .accessibilityIdentifier("player.immersive.captions.\(identifier)")
    }

    private func availabilityNotice(_ message: String, action: String = "Refresh Tracks") -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(message).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(action, systemImage: "arrow.clockwise", action: onRefresh)
                .buttonStyle(VPButtonStyle(kind: .secondary))
        }
    }

    private var speedChoices: some View {
        // Keep all nine speeds available without a second spatial scroll.
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
            ForEach(presentation.rows) { row in
                Button {
                    onSelect(row.id)
                } label: {
                    HStack(spacing: 6) {
                        Text(row.name)
                            .font(.callout.weight(.semibold).monospacedDigit())
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        if row.isSelected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(VPColor.success)
                                .accessibilityHidden(true)
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, minHeight: ImmersiveControlsPolicy.controlButtonDiameter)
                    .background(.white.opacity(row.isSelected ? 0.20 : 0.08), in: RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .accessibilityAddTraits(row.isSelected ? .isSelected : [])
            }
        }
    }

    private var trackRows: some View {
        VStack(spacing: 6) {
            ForEach(presentation.rows) { row in choiceRow(row) }
        }
    }

    private func choiceRow(_ row: ImmersiveTrackPicker.Row) -> some View {
        Button {
            onSelect(row.id)
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.name).font(.body.weight(.medium)).lineLimit(2)
                    if let detail = row.detail, detail != row.name {
                        Text(detail).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if row.isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(VPColor.success)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(minHeight: ImmersiveControlsPolicy.controlButtonDiameter)
            .background(.white.opacity(row.isSelected ? 0.16 : 0.08), in: RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityAddTraits(row.isSelected ? .isSelected : [])
    }
}

/// The room's Subtitles without a film to choose for: dimmed in its place, like the chapter buttons, and says why.
private struct RoomSubtitlesWait: ViewModifier {
    let reason: String?
    let status: String
    @Environment(\.vpLanguage) private var language

    func body(content: Content) -> some View {
        content
            .disabled(reason != nil)
            .opacity(reason == nil ? 1 : 0.45)
            .accessibilityValue(reason.map { PlayerDockText.text($0, language) } ?? status)
    }
}

/// Match the windowed audio menu without widening the floating deck. Filtering
/// only projects the current inventory; activation still uses its opaque row ID.
struct ImmersiveAudioTrackMenu: View {
    struct Results {
        struct Option: Identifiable {
            let row: ImmersiveTrackPicker.Row
            let track: PlayerTitlePreferences.Track

            var id: UUID { row.id }
        }

        let showsFilter: Bool
        let trackCount: Int
        let current: Option?
        let matches: [Option]

        init(rows: [ImmersiveTrackPicker.Row], query: String) {
            let options = rows.compactMap { row in row.audioTrack.map { Option(row: row, track: $0) } }
            let projection = PlayerAudioTrackMenuProjection(tracks: options.map(\.track),
                selectedIndex: options.firstIndex(where: { $0.row.isSelected }), query: query)
            showsFilter = projection.showsFilter
            trackCount = options.count
            current = projection.pinnedCurrentIndex.map { options[$0] }
            matches = projection.matchingIndices.map { options[$0] }
        }
    }

    @State private var query = ""
    let rows: [ImmersiveTrackPicker.Row]
    let onSelect: (UUID) -> Void

    var body: some View {
        let results = Results(rows: rows, query: query)
        VStack(alignment: .leading, spacing: 8) {
            if results.showsFilter {
                PlayerTrackSearch(
                    query: Binding(get: { query }, set: { query = PlayerTrackFilter.boundedQuery($0) }),
                    matchingCount: results.matches.count, trackCount: results.trackCount, kind: .audio
                )
            }
            if results.current != nil || !results.matches.isEmpty {
                trackRows(results)
            }
        }
    }

    private func trackRows(_ results: Results) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let current = results.current {
                Text("Current Track").font(.caption.weight(.semibold)).accessibilityAddTraits(.isHeader)
                button(current)
                if !results.matches.isEmpty {
                    Text("Matches").font(.caption.weight(.semibold)).accessibilityAddTraits(.isHeader)
                }
            }
            ForEach(results.matches, content: button)
        }
    }

    private func button(_ option: Results.Option) -> some View {
        Button {
            onSelect(option.id)
        } label: {
            PlayerAudioTrackRow(track: option.track, isSelected: option.row.isSelected)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(.white.opacity(option.row.isSelected ? 0.16 : 0.08),
                            in: RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityAddTraits(option.row.isSelected ? .isSelected : [])
    }
}

/// The room attachment has no long scrolling form. Keep the same live preview
/// while switching between three small sets of exact, focusable controls.
struct ImmersiveCaptionAppearanceEditor: View {
    enum Section: String, CaseIterable {
        case size = "Size", color = "Color", background = "Background"
    }

    @Environment(VPPlayerEngine.self) private var engine
    @State private var section: Section
    @State private var mixing = false
    let context: PlayerCaptionAppearanceContext
    let onEdit: (ImmersiveTrackPicker.CaptionEdit) -> Void

    init(initialSection: Section = .size, context: PlayerCaptionAppearanceContext = .preferences,
         onEdit: @escaping (ImmersiveTrackPicker.CaptionEdit) -> Void) {
        _section = State(initialValue: initialSection)
        self.context = context
        self.onEdit = onEdit
    }

    private var fontSize: Double { engine.subtitleFontSizeOverride ?? SubtitleSettingsPolicy.defaultFontSize }
    private var appearance: SubtitleTextAppearance { engine.subtitleTextAppearance }
    private var storage: CaptionAppearanceStorageState { engine.immersiveCaptionAppearanceStorage }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if mixing && storage.permitsEditing {
                PlayerCaptionColorMixer(fontSize: fontSize, appearance: appearance, onCancel: { mixing = false }) {
                    mixing = false
                    onEdit(.appearance($0))
                }
            } else {
                PlayerCaptionAppearanceIntro(fontSize: fontSize, appearance: appearance, context: context)
                if storage != .ready { storageNotice }
            }
            if !mixing && storage.permitsEditing {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { sectionButtons }
                        .fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 6) { sectionButtons }
                }
                switch section {
                case .size: sizeControls
                case .color: colorControls
                case .background: backgroundControls
                }
            }
        }
        .foregroundStyle(.white)
        .onChange(of: storage.permitsEditing) { _, ready in
            if !ready { mixing = false }
        }
    }

    private var sectionButtons: some View {
        ForEach(Section.allCases, id: \.self) { item in
            choice(item.rawValue, selected: section == item) { section = item }
        }
    }

    private var sizeControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Text size · \(PlayerCaptionSizePolicy.label(fontSize))").font(.caption)
            LazyVGrid(columns: columns(3), spacing: 8) {
                ForEach(PlayerCaptionSizePolicy.presets, id: \.self) { size in
                    choice(PlayerCaptionSizePolicy.label(size), selected: abs(fontSize - size) < 0.001) {
                        onEdit(.size(size))
                    }
                }
            }
            HStack(spacing: 8) {
                choice("−5%", accessibility: "Decrease subtitle size by 5 percent") {
                    onEdit(.size(PlayerCaptionSizePolicy.adjusted(fontSize, by: -1)))
                }
                .disabled(fontSize <= SubtitleSettingsPolicy.minFontSize)
                choice("+5%", accessibility: "Increase subtitle size by 5 percent") {
                    onEdit(.size(PlayerCaptionSizePolicy.adjusted(fontSize, by: 1)))
                }
                .disabled(fontSize >= SubtitleSettingsPolicy.maxFontSize)
            }
        }
    }

    private var colorControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Text color · \(appearance.colorName)").font(.caption)
            LazyVGrid(columns: columns(2), spacing: 8) {
                ForEach(SubtitleTextAppearance.presets, id: \.hex) { color in
                    choice(color.name, selected: color.hex == appearance.textColorHex,
                           swatch: SubtitleTextAppearance(textColorHex: color.hex).textColor) {
                        onEdit(.appearance(SubtitleTextAppearance(
                            textColorHex: color.hex, backgroundOpacity: appearance.backgroundOpacity)))
                    }
                }
            }
            choice("Mix a Color") { mixing = true }
        }
    }

    private var backgroundControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Background opacity · \(appearance.backgroundLabel)").font(.caption)
            LazyVGrid(columns: columns(2), spacing: 8) {
                ForEach(SubtitleTextAppearance.backgroundPresets, id: \.self) { opacity in
                    choice(opacity == 0 ? "Clear" : "\(Int((opacity * 100).rounded()))%",
                           selected: abs(opacity - appearance.backgroundOpacity) < 0.001) {
                        changeBackground(opacity)
                    }
                }
            }
            HStack(spacing: 8) {
                choice("−5%", accessibility: "Decrease subtitle background opacity by 5 percent") {
                    changeBackground(appearance.backgroundOpacity - 0.05)
                }
                .disabled(appearance.backgroundOpacity <= 0)
                choice("+5%", accessibility: "Increase subtitle background opacity by 5 percent") {
                    changeBackground(appearance.backgroundOpacity + 0.05)
                }
                .disabled(appearance.backgroundOpacity >= 0.95)
            }
            choice("Reset Color & Background") { onEdit(.appearance(.default)) }
                .disabled(appearance == .default)
        }
    }

    private var storageNotice: some View {
        VStack(alignment: .leading, spacing: 8) {
            if storage == .loading {
                Text("Loading saved appearance…")
            } else {
                Text(storage == .saveFailed
                    ? "Not saved. The preview still shows your changes."
                    : "Couldn’t load saved appearance.")
                    .foregroundStyle(.orange)
                choice(storage == .saveFailed ? "Retry Saving" : "Retry Loading") { onEdit(.retry) }
            }
        }
        .font(.caption)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func columns(_ count: Int) -> [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 8), count: count)
    }

    private func choice(_ title: String, selected: Bool = false, swatch: Color? = nil,
                        accessibility: String? = nil, onSelect: @escaping () -> Void) -> some View {
        Button(action: onSelect) {
            HStack(spacing: 6) {
                if let swatch { Circle().fill(swatch).frame(width: 14, height: 14).accessibilityHidden(true) }
                Text(title).fixedSize(horizontal: false, vertical: true)
                if selected { Image(systemName: "checkmark").font(.caption2).accessibilityHidden(true) }
            }
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: ImmersiveControlsPolicy.controlButtonDiameter)
            // The chosen choice is the plum selection (J48).
            .background {
                if selected { VPNavSelectionBackground(isSelected: true, shape: RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous)) }
                else { RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous).fill(.white.opacity(0.08)) }
            }
            .contentShape(RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel(accessibility ?? title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func changeBackground(_ opacity: Double) {
        onEdit(.appearance(SubtitleTextAppearance(textColorHex: appearance.textColorHex, backgroundOpacity: opacity)))
    }
}

#if DEBUG
private extension ImmersiveControlsAttachmentContent {
    static var contextualBodyStride: Int {
        func stride<V: View>(_ layer: (Self) -> V) -> Int { MemoryLayout<ImmersiveContextualControls<V>.Body>.stride }
        return stride { $0.controls }
    }
}

extension ImmersivePlayerControlsView {
    // Include private layers in the stack-budget test without constructing
    // the controls or making panel implementations part of the module API.
    static var privateLayerStrides: [(String, Int)] {
        func stride<V: View>(_ layer: (Self) -> V) -> Int { MemoryLayout<V>.stride }
        return [
            ("ImmersiveContextualControls", ImmersiveControlsAttachmentContent.contextualBodyStride),
            ("ImmersiveTrackPickerPanel", MemoryLayout<ImmersiveTrackPickerPanel.Body>.stride),
            ("ImmersivePlayerAudioOutput", MemoryLayout<ImmersivePlayerAudioOutput.Body>.stride),
            ("ImmersiveTimelineSource", MemoryLayout<ImmersiveTimelineSource.Body>.stride),
            ("ImmersiveExpansionStatusReader", MemoryLayout<ImmersiveExpansionStatusReader.Body>.stride),
            ("ImmersiveNextEpisodeCard", MemoryLayout<ImmersiveNextEpisodeCard.Body>.stride),
            ("transportPanel", stride { $0.transportPanel }),
            ("singleControlRow", stride { $0.singleControlRow }),
            ("transportRow", stride { $0.transportRow }),
            ("secondaryControlsRow", stride { $0.secondaryControlsRow }),
            ("trackControls", stride { $0.trackControls(showsTitles: true) }),
            ("roomNavigation", stride { $0.roomNavigation(showsTitles: true) })
        ]
    }
}
#endif
#endif
