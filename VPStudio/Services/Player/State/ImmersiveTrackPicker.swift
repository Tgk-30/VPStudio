#if os(visionOS)
import Foundation
import Observation

/// One short-lived inventory for the floating playback and room choosers.
/// Row IDs belong to a single presentation, not a reused video or decoder slot.
@MainActor
@Observable
final class ImmersiveTrackPicker {
    enum Kind {
        case audio
        case subtitles
        case captionAppearance
        case captionTiming
        case subtitleCatalog
        case subtitleTranslation
        case speed
        case cinemaSeats
        case about
        case episodes
        case sources

        var title: String {
            switch self {
            case .audio: "Audio"
            case .subtitles: "Subtitles"
            case .captionAppearance: "Text Caption Style"
            case .captionTiming: "Subtitle Timing"
            case .subtitleCatalog: "Find Subtitles"
            case .subtitleTranslation: "Translate Subtitles"
            case .speed: "Playback Speed"
            case .cinemaSeats: "Cinema Seats"
            case .about: "About"
            case .episodes: "Episodes"
            case .sources: "Playback Sources"
            }
        }

        var notification: Notification.Name {
            switch self {
            case .audio: .immersiveControlToggleAudio
            case .subtitles, .captionAppearance, .captionTiming, .subtitleCatalog, .subtitleTranslation: .immersiveControlToggleSubtitles
            case .speed: .immersiveControlChooseSpeed
            case .cinemaSeats: .immersiveControlChooseCinemaSeat
            case .about: .immersiveControlShowAbout
            case .episodes: .immersiveControlBrowseEpisodes
            case .sources: .immersiveControlChooseSource
            }
        }

        var returnsToSubtitles: Bool {
            self == .captionAppearance || self == .captionTiming || self == .subtitleCatalog || self == .subtitleTranslation
        }
    }

    struct Row: Identifiable {
        let id = UUID()
        let name: String
        let detail: String?
        let isSelected: Bool
        let audioTrack: PlayerTitlePreferences.Track?
        var cinemaSeat: CinemaPreset?
    }

    struct Choice {
        let row: Row
        let select: @MainActor () -> Bool

        init(_ name: String, detail: String? = nil, isSelected: Bool, cinemaSeat: CinemaPreset? = nil,
             select: @escaping @MainActor () -> Bool) {
            row = Row(name: name, detail: detail, isSelected: isSelected, audioTrack: nil, cinemaSeat: cinemaSeat)
            self.select = select
        }

        /// A subtitle track, named as the window's Subtitles panel names it.
        init(subtitle track: PlayerTitlePreferences.Track, extra: String? = nil, isSelected: Bool,
             select: @escaping @MainActor () -> Bool) {
            let title = PlayerTrackNamePolicy.subtitleTitle(track)
            let details = [PlayerTrackNamePolicy.languageDetail(track, title: title), extra].compactMap { $0 }
            self.init(title, detail: details.isEmpty ? nil : details.joined(separator: " · "), isSelected: isSelected, select: select)
        }

        init(audio track: PlayerTitlePreferences.Track, isSelected: Bool, select: @escaping @MainActor () -> Bool) {
            row = Row(name: track.name, detail: track.language, isSelected: isSelected, audioTrack: track)
            self.select = select
        }
    }

    struct Presentation: Identifiable {
        let id = UUID()
        let kind: Kind
        let rows: [Row]
        var offersCaptionAppearance = false
        var offersCaptionTiming = false
        var offersSubtitleCatalog = false
        var offersSubtitleTranslation = false
        var offersEpisodeBrowser = false
        var offersSourceChoices = false
        var sourceSelection: SourceSelection = .idle
        var readySourceFinderID: UUID?
        var needsRefresh = false
        /// One line above the subtitles, about the window's own list.
        var note: String?
    }

    enum SourceSelection: Equatable {
        case idle
        case checking(UUID)
        case failed(String)
    }

    struct SourceAccess {
        let current: StreamInfo
        let streams: [StreamInfo]
        let scope: PlaybackSessionScope
        let currentSourceFailed: Bool
        var makeReadySearch: (@MainActor (_ menuID: UUID, _ pageID: UUID) -> PlayerReadySourceFinderAccess?)? = nil
    }

    enum CaptionEdit: Equatable {
        case size(Double)
        case appearance(SubtitleTextAppearance)
        case retry
    }

    struct CaptionTiming {
        enum Scope {
            case title
            case track(usesTitleDefault: Bool, canSaveTitleDefault: Bool)
        }

        let trackName: String
        let milliseconds: Int
        let scope: Scope
        var indexedLoadState = IndexedSubtitleTimingLoadState.idle
        var defaultSavePhase = PlayerSubtitleTitleDefaultSave.Phase.idle
        var match: PlayerCaptionMatch.Access?
    }

    enum TimingEdit: Equatable {
        case nudge(Int)
        case reset
        case useTitleDefault
        case saveTitleDefault
        case retryIndexed(UUID)
    }

    struct TimingAccess {
        let read: @MainActor () -> CaptionTiming?
        let edit: @MainActor (TimingEdit) -> Bool

        @MainActor
        static func loadedTrack(
            engine: VPPlayerEngine, selection: VPPlayerEngine.ExternalSubtitleTimingSelection, trackName: String,
            clock: @escaping @MainActor () -> TimeInterval? = { nil },
            canMatch: @escaping @MainActor () -> Bool = { true },
            isAvailable: @escaping @MainActor () -> Bool,
            canSaveTitleDefault: @escaping @MainActor () -> Bool,
            saveTitleDefault: @escaping @MainActor () -> Bool,
            defaultSavePhase: @escaping @MainActor () -> PlayerSubtitleTitleDefaultSave.Phase = { .idle }
        ) -> Self {
            // Picker is owned by the engine. Don't retain it from its own
            // per-track callbacks when the room attachment disappears.
            .init(read: { [weak engine] in
                guard isAvailable(), let engine, let timing = engine.externalSubtitleTiming(for: selection) else { return nil }
                let phase = defaultSavePhase()
                return .init(trackName: trackName, milliseconds: timing.milliseconds,
                    scope: engine.externalSubtitleTimingFollowsTitle(for: selection) ? .title
                        : .track(usesTitleDefault: timing.usesTitleDefault, canSaveTitleDefault: canSaveTitleDefault()),
                    defaultSavePhase: phase,
                    match: phase == .saving ? nil : .init(engine: engine, selection: selection, clock: clock) {
                        isAvailable() && canMatch() && defaultSavePhase() != .saving
                    })
            }, edit: { [weak engine] edit in
                guard let engine, isAvailable(), defaultSavePhase() != .saving,
                      let timing = engine.externalSubtitleTiming(for: selection) else { return false }
                switch edit {
                case .nudge(let delta):
                    let adjusted = PlayerSubtitleSyncPolicy.adjusted(timing.milliseconds, by: delta)
                    guard adjusted != timing.milliseconds else { return false }
                    return engine.setExternalSubtitleTiming(adjusted, for: selection)
                case .reset:
                    return timing.milliseconds != 0 && engine.setExternalSubtitleTiming(0, for: selection)
                case .useTitleDefault:
                    return !timing.usesTitleDefault && engine.setExternalSubtitleTiming(nil, for: selection)
                case .saveTitleDefault:
                    return !timing.usesTitleDefault && canSaveTitleDefault() && saveTitleDefault()
                case .retryIndexed:
                    return false
                }
            })
        }
    }

    struct TranslationAccess {
        let ai: AIAssistantManager
        let server: YAWFStreamClient
        let isAvailable: @MainActor () -> Bool
        let select: @MainActor @Sendable (Int) -> Void
    }

    struct EpisodesAccess {
        let id: UUID
        let appState: AppState
        let title: String
        let episodeTitle: String?
        let mediaID: String
        let imdbID: String?
        let tmdbID: Int?
        let backdropURL: URL?
        var posterURL: URL? = nil
        let includesProgress: Bool
        let allowsOnlineCatalog: Bool
        let workspace: PlayerEpisodeWorkspace
        let model: PlayerEpisodeBrowserModel
        var downloadVersionTarget: PlayerSessionRequest.NextEpisodeCandidate? = nil
        var nextGuideCandidate: PlayerSessionRequest.NextEpisodeCandidate? = nil
        let onSelect: @MainActor (Episode, PlayerResumeChoice, PlayerEpisodeSelectionSource) async throws -> Void
        var playingSource = PlayerSavedEpisodeSource.unverified
    }

    private(set) var presentation: Presentation?
    @ObservationIgnored private var choices: [UUID: Choice] = [:]
    @ObservationIgnored private var ownsInventory: (@MainActor () -> Bool)?
    @ObservationIgnored private var onCaptionEdit: (@MainActor (CaptionEdit) -> Bool)?
    @ObservationIgnored private var readCaptionAppearanceContext: (@MainActor () -> PlayerCaptionAppearanceContext)?
    @ObservationIgnored private var timingAccess: TimingAccess?
    @ObservationIgnored private var subtitleCatalogAccess: ImmersiveSubtitleCatalog.Access?
    @ObservationIgnored private var translationAccess: TranslationAccess?
    @ObservationIgnored private var mediaInformation: PlayerMediaInformation?
    @ObservationIgnored private var episodeAccess: EpisodesAccess?
    @ObservationIgnored private var sourceAccess: SourceAccess?
    @ObservationIgnored private var readySearchAccess: PlayerReadySourceFinderAccess?
    @ObservationIgnored private let sourceCheck = PlayerSourceChoicePolicy.PendingCheck()

    func showAbout(_ information: PlayerMediaInformation, offersEpisodes: Bool = false,
                   offersSources: Bool = false,
                   ownsInventory: @escaping @MainActor () -> Bool) {
        show(.about, choices: [], ownsInventory: ownsInventory)
        mediaInformation = information
        presentation?.offersEpisodeBrowser = offersEpisodes
        presentation?.offersSourceChoices = offersSources
    }

    func showSources(_ access: SourceAccess, ownsInventory: @escaping @MainActor () -> Bool) {
        show(.sources, choices: [], ownsInventory: ownsInventory)
        sourceAccess = access
    }

    func sources(in menuID: UUID) -> SourceAccess? {
        guard presentation?.id == menuID, presentation?.kind == .sources,
              presentation?.needsRefresh == false, ownsInventory?() == true else { return nil }
        return sourceAccess
    }

    @discardableResult
    func openReadySourceFinder(in menuID: UUID, refinements: PlayerReadySourceSearchRefinements = .init()) -> Bool {
        guard let source = sources(in: menuID), source.scope.allowsOnlineFeatures,
              presentation?.readySourceFinderID == nil, sourceCheck.id == nil else { return false }
        let pageID = UUID()
        guard let access = source.makeReadySearch?(menuID, pageID) else { return false }
        readySearchAccess = access.withRefinements(refinements)
        presentation?.readySourceFinderID = pageID
        return true
    }

    func ownsReadySourceFinder(_ pageID: UUID, in menuID: UUID) -> Bool {
        sources(in: menuID) != nil && presentation?.readySourceFinderID == pageID
    }

    func readySourceFinder(_ pageID: UUID, in menuID: UUID) -> PlayerReadySourceFinderAccess? {
        guard ownsReadySourceFinder(pageID, in: menuID),
              let access = readySearchAccess, access.ownsPage() else { return nil }
        return access
    }

    func returnFromReadySourceFinder(_ pageID: UUID, in menuID: UUID) {
        guard presentation?.id == menuID, presentation?.readySourceFinderID == pageID else { return }
        readySearchAccess = nil
        presentation?.readySourceFinderID = nil
    }

    func finishReadySourceFinder(_ pageID: UUID, in menuID: UUID) {
        guard presentation?.id == menuID, presentation?.readySourceFinderID == pageID else { return }
        dismiss(menuID)
    }

    func beginSourceSelection(_ row: PlayerSourceChoicePolicy.Row, in menuID: UUID,
                              perform: @escaping @MainActor (UUID) async -> Void) -> Bool {
        guard let access = sources(in: menuID),
              presentation?.readySourceFinderID == nil,
              row.route.canSelect, row.id != access.current.id,
              access.streams.contains(where: { $0.id == row.id && access.scope.admits($0) }),
              let id = sourceCheck.start({ [weak self] id in
                  await perform(id)
                  guard self?.presentation?.id == menuID,
                        self?.presentation?.sourceSelection == .checking(id) else { return }
                  self?.presentation?.sourceSelection = .idle
              }) else { return false }
        presentation?.sourceSelection = .checking(id)
        return true
    }

    func ownsSourceSelection(_ id: UUID, in menuID: UUID) -> Bool {
        sources(in: menuID) != nil && presentation?.sourceSelection == .checking(id) && sourceCheck.id == id
    }

    func cancelSourceSelection(_ id: UUID, in menuID: UUID) {
        guard presentation?.id == menuID, presentation?.sourceSelection == .checking(id) else { return }
        sourceCheck.cancel(id)
        presentation?.sourceSelection = .idle
    }

    func failSourceSelection(_ message: String, requestID: UUID, in menuID: UUID) {
        guard ownsSourceSelection(requestID, in: menuID) else { return }
        presentation?.sourceSelection = .failed(message)
    }

    func dismissSourceSelectionError(_ message: String, in menuID: UUID) {
        guard presentation?.id == menuID, presentation?.sourceSelection == .failed(message) else { return }
        presentation?.sourceSelection = .idle
    }

    func acceptSourceSelection(_ id: UUID, in menuID: UUID) -> Bool {
        guard ownsSourceSelection(id, in: menuID) else { return false }
        sourceCheck.finish(id)
        dismiss(menuID)
        return true
    }

    func showEpisodes(_ access: EpisodesAccess, ownsInventory: @escaping @MainActor () -> Bool) {
        show(.episodes, choices: [], ownsInventory: ownsInventory)
        episodeAccess = access
    }

    func episodes(in menuID: UUID) -> EpisodesAccess? {
        guard presentation?.id == menuID, presentation?.kind == .episodes,
              presentation?.needsRefresh == false, ownsInventory?() == true else { return nil }
        return episodeAccess
    }

    func ownsEpisodeBrowser(_ accessID: UUID) -> Bool {
        guard let menuID = presentation?.id else { return false }
        return episodes(in: menuID)?.id == accessID
    }

    func finishEpisodeBrowser(_ accessID: UUID) {
        if episodeAccess?.id == accessID { dismiss() }
    }

    func about(in menuID: UUID) -> PlayerMediaInformation? {
        guard presentation?.id == menuID, presentation?.kind == .about,
              presentation?.needsRefresh == false, ownsInventory?() == true else { return nil }
        return mediaInformation
    }

    func showSubtitles(choices: [Choice], ownsInventory: @escaping @MainActor () -> Bool,
                       timing: TimingAccess? = nil,
                       catalog: ImmersiveSubtitleCatalog.Access? = nil,
                       translation: TranslationAccess? = nil,
                       note: String? = nil,
                       captionAppearanceContext: (@MainActor () -> PlayerCaptionAppearanceContext)? = nil,
                       onCaptionEdit: @escaping @MainActor (CaptionEdit) -> Bool) {
        show(.subtitles, choices: choices, ownsInventory: ownsInventory, onCaptionEdit: onCaptionEdit)
        readCaptionAppearanceContext = captionAppearanceContext
        presentation?.note = note
        if let timing, timing.read() != nil {
            timingAccess = timing
            presentation?.offersCaptionTiming = true
        }
        if let catalog, catalog.read() != nil {
            subtitleCatalogAccess = catalog
            presentation?.offersSubtitleCatalog = true
        }
        if let translation, translation.isAvailable() {
            translationAccess = translation
            presentation?.offersSubtitleTranslation = true
        }
    }

    func subtitleTranslation(in menuID: UUID) -> TranslationAccess? {
        guard presentation?.id == menuID, presentation?.kind == .subtitleTranslation,
              presentation?.needsRefresh == false, ownsInventory?() == true,
              let access = translationAccess, access.isAvailable() else { return nil }
        return access
    }

    @discardableResult
    func openSubtitleTranslation(from menuID: UUID) -> Bool {
        guard presentation?.id == menuID, presentation?.kind == .subtitles,
              presentation?.needsRefresh == false, presentation?.offersSubtitleTranslation == true else { return false }
        guard ownsInventory?() == true, translationAccess?.isAvailable() == true else { invalidateInventory(); return false }
        choices.removeAll()
        presentation = Presentation(kind: .subtitleTranslation, rows: [])
        return true
    }

    func subtitleCatalog(in menuID: UUID) -> ImmersiveSubtitleCatalog.Snapshot? {
        guard presentation?.id == menuID, presentation?.kind == .subtitleCatalog,
              presentation?.needsRefresh == false, ownsInventory?() == true else { return nil }
        return subtitleCatalogAccess?.read()
    }

    @discardableResult
    func openSubtitleCatalog(from menuID: UUID) -> Bool {
        guard presentation?.id == menuID, presentation?.kind == .subtitles,
              presentation?.needsRefresh == false, presentation?.offersSubtitleCatalog == true else { return false }
        guard ownsInventory?() == true, subtitleCatalogAccess?.read() != nil else { invalidateInventory(); return false }
        choices.removeAll()
        presentation = Presentation(kind: .subtitleCatalog, rows: [])
        return true
    }

    @discardableResult
    func submitSubtitleCatalog(_ action: ImmersiveSubtitleCatalog.Action, in menuID: UUID) -> Bool {
        guard presentation?.id == menuID, presentation?.kind == .subtitleCatalog,
              presentation?.needsRefresh == false else { return false }
        guard subtitleCatalog(in: menuID) != nil else { invalidateInventory(); return false }
        return subtitleCatalogAccess?.submit(action) ?? false
    }

    func ownsSubtitleCatalog(_ accessID: UUID) -> Bool {
        presentation?.kind == .subtitleCatalog && subtitleCatalogAccess?.id == accessID && ownsInventory?() == true
    }

    func finishSubtitleCatalog(_ accessID: UUID) {
        guard ownsSubtitleCatalog(accessID) else { return }
        dismiss()
    }

    func captionTiming(in menuID: UUID) -> CaptionTiming? {
        let ownsMenu: @MainActor () -> Bool = { [weak self] in
            self?.presentation?.id == menuID && self?.presentation?.kind == .captionTiming
                && self?.presentation?.needsRefresh == false && self?.ownsInventory?() == true
        }
        guard ownsMenu(), var timing = timingAccess?.read() else { return nil }
        timing.match = timing.match?.restricted(to: menuID, while: ownsMenu)
        return timing
    }

    @discardableResult
    func openCaptionTiming(from menuID: UUID) -> Bool {
        guard presentation?.id == menuID, presentation?.kind == .subtitles,
              presentation?.needsRefresh == false, presentation?.offersCaptionTiming == true else { return false }
        guard ownsInventory?() == true, timingAccess?.read() != nil else { invalidateInventory(); return false }
        choices.removeAll()
        presentation = Presentation(kind: .captionTiming, rows: [])
        return true
    }

    @discardableResult
    func editCaptionTiming(_ edit: TimingEdit, in menuID: UUID) -> Bool {
        guard presentation?.id == menuID, presentation?.kind == .captionTiming,
              presentation?.needsRefresh == false else { return false }
        guard captionTiming(in: menuID) != nil else { invalidateInventory(); return false }
        return timingAccess?.edit(edit) ?? false
    }

    func captionAppearanceContext(in menuID: UUID) -> PlayerCaptionAppearanceContext? {
        guard let presentation, presentation.id == menuID, !presentation.needsRefresh,
              presentation.kind == .subtitles || presentation.kind == .captionAppearance,
              onCaptionEdit != nil, ownsInventory?() == true else { return nil }
        return readCaptionAppearanceContext?() ?? .preferences
    }

    @discardableResult
    func openCaptionAppearance(from menuID: UUID) -> Bool {
        guard presentation?.id == menuID, presentation?.kind == .subtitles,
              presentation?.needsRefresh == false, onCaptionEdit != nil else { return false }
        guard ownsInventory?() == true else { invalidateInventory(); return false }
        choices.removeAll()
        presentation = Presentation(kind: .captionAppearance, rows: [])
        return true
    }

    @discardableResult
    func editCaptionAppearance(_ edit: CaptionEdit, in menuID: UUID) -> Bool {
        guard presentation?.id == menuID, presentation?.kind == .captionAppearance,
              presentation?.needsRefresh == false else { return false }
        guard ownsInventory?() == true else { invalidateInventory(); return false }
        // Keep the editor open for additional settings changes.
        return onCaptionEdit?(edit) ?? false
    }

    static func speedLabel(_ speed: Float) -> String {
        speed.isFinite && speed > 0 ? String(format: "%g×", speed) : "—"
    }

    func showSpeed(currentRate: Float, ownsInventory: @escaping @MainActor () -> Bool,
                   onSelect: @escaping @MainActor (Float) -> Void) {
        let choices = PlayerControlPreferences.playbackSpeeds.map { speed in
            Choice(Self.speedLabel(speed), isSelected: currentRate == speed) {
                onSelect(speed)
                return true
            }
        }
        show(.speed, choices: choices, ownsInventory: ownsInventory)
    }

    func showCinemaSeats(settings: CinemaSettings, ownsInventory: @escaping @MainActor () -> Bool) {
        let selected = AsterSeat(settings.activeSeatingPreset).preset
        let choices = CinemaPreset.selectablePresets.map { preset in
            Choice(preset.seatingTitle, detail: AsterSeat(preset).detail,
                   isSelected: selected == preset, cinemaSeat: preset) {
                settings.applySeating(preset)
            }
        }
        show(.cinemaSeats, choices: choices, ownsInventory: ownsInventory)
    }

    func show(_ kind: Kind, choices: [Choice], ownsInventory: @escaping @MainActor () -> Bool,
              onCaptionEdit: (@MainActor (CaptionEdit) -> Bool)? = nil) {
        retireSubtitleCatalog()
        retireEpisodeBrowser()
        sourceCheck.cancel()
        sourceAccess = nil
        readySearchAccess = nil
        self.choices = Dictionary(uniqueKeysWithValues: choices.map { ($0.row.id, $0) })
        self.ownsInventory = ownsInventory
        self.onCaptionEdit = kind == .subtitles ? onCaptionEdit : nil
        readCaptionAppearanceContext = nil
        timingAccess = nil
        translationAccess = nil
        mediaInformation = nil
        presentation = Presentation(kind: kind, rows: choices.map(\.row),
                                    offersCaptionAppearance: self.onCaptionEdit != nil)
    }

    func ownsOutputControls(menuID: UUID?) -> Bool {
        guard let menuID else { return presentation == nil }
        return presentation?.id == menuID && presentation?.kind == .audio
            && presentation?.needsRefresh == false && ownsInventory?() == true
    }

    @discardableResult
    func select(_ rowID: UUID, in menuID: UUID) -> Bool {
        guard presentation?.id == menuID, presentation?.needsRefresh == false,
              let choice = choices[rowID] else { return false }
        guard ownsInventory?() == true, choice.select() else {
            if presentation?.id == menuID { invalidateInventory() }
            return false
        }
        dismiss(menuID)
        return true
    }

    func dismiss(_ menuID: UUID? = nil) {
        guard menuID == nil || presentation?.id == menuID else { return }
        retireSubtitleCatalog()
        retireEpisodeBrowser()
        sourceCheck.cancel()
        sourceAccess = nil
        readySearchAccess = nil
        choices.removeAll()
        ownsInventory = nil
        onCaptionEdit = nil
        readCaptionAppearanceContext = nil
        timingAccess = nil
        translationAccess = nil
        mediaInformation = nil
        presentation = nil
    }

    private func invalidateInventory() {
        retireSubtitleCatalog()
        retireEpisodeBrowser()
        sourceCheck.cancel()
        sourceAccess = nil
        readySearchAccess = nil
        presentation?.readySourceFinderID = nil
        choices.removeAll()
        ownsInventory = nil
        onCaptionEdit = nil
        readCaptionAppearanceContext = nil
        timingAccess = nil
        translationAccess = nil
        mediaInformation = nil
        presentation?.needsRefresh = true
    }

    private func retireSubtitleCatalog() {
        let access = subtitleCatalogAccess
        subtitleCatalogAccess = nil
        if presentation?.kind == .subtitleCatalog { access?.dismiss() }
    }

    private func retireEpisodeBrowser() {
        episodeAccess?.model.cancel()
        episodeAccess = nil
    }
}
#endif
