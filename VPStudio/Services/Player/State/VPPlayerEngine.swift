import CoreGraphics
import Foundation
import Observation

/// Shared playback state and subtitle renderer for the active player session.
///
/// `VPPlayerEngine` is a pure state-container: it tracks time, buffering,
/// tracks, and rendered subtitle text. Actual player control (AVPlayer /
/// KSPlayer) lives in `PlayerView`. The engine is updated from the outside
/// via direct property writes and the dedicated mutation methods below.
@Observable
@MainActor
final class VPPlayerEngine {
    // MARK: - Media Info

    /// Title of the currently playing media. Set by `PlayerView` when a new
    /// session begins. Read by `ImmersivePlayerControlsView` to show in the
    /// floating panel header.
    var currentTitle: String? {
        didSet {
            guard currentTitle == nil, oldValue != nil else { return }
            isPlaybackRequested = false
            playbackState = .preparing
            hasPlaybackEnded = false
        }
    }

    // MARK: - Playback State

    var isPlaying = false {
        didSet { if isPlaying && !oldValue { transportTools.endSystemFrameStep() } }
    }
    var isBuffering = true
    /// Durable transport intent shared with controls in separate immersive
    /// scenes. Unlike `isPlaying`, this remains true while an engine is waiting
    /// for enough media to honor a play request.
    var isPlaybackRequested = false {
        didSet { if isPlaybackRequested && !oldValue { transportTools.endSystemFrameStep() } }
    }
    /// Coarse player phase mirrored by `PlayerView` for immersive presentation.
    var playbackState: PlayerPlaybackState = .preparing
    /// Terminal end-of-item state, kept separate from an intentional pause so
    /// the next primary action can be Replay instead of Play.
    var hasPlaybackEnded = false {
        didSet {
            if hasPlaybackEnded != oldValue { playbackCompletionRevision &+= 1 }
            if !hasPlaybackEnded {
                completedPlaybackPosition = nil
                completedEpisodeBoundary = nil
            }
        }
    }
    private(set) var playbackCompletionRevision: UInt64 = 0
    /// The ending callback can beat the next coalesced timeline tick. Keep
    /// this for presentation only; captions and checkpoints still use the
    /// observed playback clock.
    private(set) var completedPlaybackPosition: TimeInterval?
    private(set) var completedEpisodeBoundary: TimeInterval?

    func markPlaybackEnded(at position: TimeInterval, episodeBoundary: TimeInterval? = nil) {
        guard !hasPlaybackEnded else { return }
        completedPlaybackPosition = position.isFinite && position >= 0 ? position : nil
        completedEpisodeBoundary = episodeBoundary
        hasPlaybackEnded = true
    }

    var currentTime: TimeInterval = 0 {
        didSet {
            unwatchedTime = currentTime
            if !skipMarkers.isEmpty, currentTime != oldValue { updateActiveSkipMarker() }
        }
    }
    var duration: TimeInterval = 0 {
        didSet { if duration != oldValue { updateSkipMarkers() } }
    }
    let transportTools = PlayerTransportTools()
    var playbackRate: Float = 1.0
    var volume: Float = 1.0
    var bufferedPercent: Double = 0 {
        didSet { unwatchedBufferedPercent = bufferedPercent }
    }
    /// The same two values for a view that must not be drawn again at every step of them: the hidden dock.
    @ObservationIgnored private(set) var unwatchedTime: TimeInterval = 0
    @ObservationIgnored private(set) var unwatchedBufferedPercent: Double = 0
    /// Seconds of contiguously buffered media ahead of the current playback
    /// position. Published here (rather than as `PlayerView` `@State`) so its
    /// frequent updates only invalidate the small subtree that reads it, instead
    /// of the entire player overlay body on every observer tick.
    var bufferedSecondsAhead: TimeInterval = 0
    /// Read by the stalled-status view only. Native playback uses its own
    /// loaded ranges; a new session must not inherit KSPlayer's last state.
    var compatibilityBufferReady: Bool?
    /// The film is closed and opened again, and does not play on yet. A skip
    /// would be lost until then.
    var isReconnecting = false
    /// Why the room's Subtitles has no film to choose for yet; nil when it can be opened.
    var subtitlesWait: String?

    func relativeSeekDecision(in timeline: PlayerEpisodeTimeline, offset: TimeInterval,
                              state: PlayerPlaybackState) -> PlayerRelativeSeekDecision {
        if isReconnecting, error == nil { return .reconnecting }
        guard error == nil, state == .playing || state == .buffering else { return .unavailable }
        return timeline.relativeSeek(from: completedPlaybackPosition ?? currentTime, offset: offset,
                                     hasPlaybackEnded: hasPlaybackEnded)
    }

    // MARK: - Track Info

    #if os(visionOS)
    let immersiveTrackPicker = ImmersiveTrackPicker()
    let immersiveScrubFeedback = ImmersiveScrubFeedback()
    var immersiveCaptionAppearanceStorage = CaptionAppearanceStorageState.loading
    var roomEmbeddedCaptions: ImmersiveEmbeddedCaptions?
    private(set) var immersiveTimelineRevision = UUID()
    private(set) var immersiveEpisodeInterval: Range<TimeInterval>?
    var isImmersiveChapterSkipAvailable = false
    private(set) var immersiveNextEpisodePrompt: ImmersiveNextEpisodePrompt?
    private(set) var immersiveEpisodeLinks: ImmersiveEpisodeLinks?
    var immersiveExpansionControl: ImmersiveExpansionControl?
    var immersiveStartupRecovery: ImmersiveStartupRecovery?
    private(set) var immersiveRoomToolsID: UUID?

    var hasOpenImmersiveControlPanel: Bool {
        immersiveRoomToolsID != nil || immersiveTrackPicker.presentation != nil || immersiveRoomPickerID != nil
    }

    /// Change Environment, shown in place of the room's control panel below
    /// the screen (journey J30), like Room Tools; nil when closed.
    private(set) var immersiveRoomPickerID: UUID?
    /// Three columns, or two when the picker can't fit centred below the
    /// picture at full size (batch 51). Stays two until the picker closes.
    private(set) var immersiveRoomPickerColumns = 3

    @discardableResult
    func openImmersiveRoomPicker() -> UUID {
        let id = UUID()
        immersiveRoomToolsID = nil
        immersiveRoomPickerColumns = 3
        immersiveRoomPickerID = id
        return id
    }

    func narrowImmersiveRoomPicker(_ id: UUID) {
        guard immersiveRoomPickerID == id, immersiveRoomPickerColumns != 2 else { return }
        immersiveRoomPickerColumns = 2
    }

    @discardableResult
    func closeImmersiveRoomPicker(_ id: UUID) -> Bool {
        guard immersiveRoomPickerID == id else { return false }
        immersiveRoomPickerID = nil
        return true
    }

    func openImmersiveRoomTools(source: UUID) -> UUID? {
        guard source == immersiveTimelineRevision, immersiveTrackPicker.presentation == nil,
              immersiveStartupRecovery == nil else { return nil }
        let id = UUID()
        immersiveRoomToolsID = id
        return id
    }

    @discardableResult
    func closeImmersiveRoomTools(_ id: UUID) -> Bool {
        guard immersiveRoomToolsID == id else { return false }
        immersiveRoomToolsID = nil
        return true
    }

    func updateImmersiveNextEpisodePrompt(_ state: PlayerNextEpisodeActionState?) {
        let prompt = state.map {
            ImmersiveNextEpisodePrompt(state: $0, sourceRevision: immersiveTimelineRevision,
                                       previous: immersiveNextEpisodePrompt)
        }
        if immersiveNextEpisodePrompt != prompt { immersiveNextEpisodePrompt = prompt }
    }

    func updateImmersiveEpisodeLinks(_ context: ImmersiveEpisodeLinks.Context?) {
        if let context, context.timeline != immersiveTimelineRevision { return }
        guard immersiveEpisodeLinks?.context != context else { return }
        immersiveEpisodeLinks = context.map(ImmersiveEpisodeLinks.init(context:))
    }

    func roomEpisodeAction(_ request: ImmersiveEpisodeLinks.Request, current: ImmersiveEpisodeLinks.Context?)
        -> ImmersiveEpisodeLinks.Action? {
        guard !hasOpenImmersiveControlPanel, immersiveStartupRecovery == nil,
              current?.timeline == immersiveTimelineRevision,
              !immersiveScrubFeedback.hasContact(for: immersiveTimelineRevision) else { return nil }
        return immersiveEpisodeLinks?.acceptedAction(request, current: current)
    }

    var immersiveEpisodeTimeline: PlayerEpisodeTimeline {
        let seekable = ImmersiveControlsPolicy.seekableDuration(duration, state: playbackState, hasError: error != nil)
        return .init(sourceDuration: seekable, sourceTime: currentTime, episodeInterval: immersiveEpisodeInterval,
                     completedEpisodeBoundary: completedEpisodeBoundary)
    }

    func updateImmersiveEpisodeClock(_ scope: ImmersiveEpisodeClockScope) {
        guard scope.sourceRevision == immersiveTimelineRevision, immersiveEpisodeInterval != scope.interval else { return }
        immersiveEpisodeInterval = scope.interval
        immersiveScrubFeedback.reset()
    }

    func invalidateImmersiveTimeline() {
        subtitleMatchRevision &+= 1
        immersiveRoomToolsID = nil
        immersiveRoomPickerID = nil
        immersiveScrubFeedback.reset()
        immersiveEpisodeInterval = nil
        immersiveTimelineRevision = UUID()
        immersiveEpisodeLinks = nil
        isImmersiveChapterSkipAvailable = false
        updateImmersiveNextEpisodePrompt(nil)
        immersiveExpansionControl = nil
        immersiveStartupRecovery = nil
    }
    #endif
    var audioTracks: [TrackInfo] = []
    var subtitleTracks: [TrackInfo] = []
    var selectedAudioTrack: Int = 0
    var selectedSubtitleTrack: Int = -1 {
        didSet {
            if selectedSubtitleTrack != oldValue { subtitleTranslationRevision &+= 1 }
            if selectedSubtitleTrack == secondLoadedSubtitleID { secondLoadedSubtitleID = nil }
        }
    }
    var subtitlesEnabled: Bool = false {
        didSet { if !subtitlesEnabled { clearSecondSubtitle() } }
    }
    /// What the window dock's Subtitles button says ("English", "Off"):
    /// the player window publishes it so the room's button says the same (J63).
    var subtitleStatusTitle = "Off"
    var secondLoadedSubtitleID: Int?

    // MARK: - Subtitle Display

    var currentSubtitleText: String?
    private(set) var currentSubtitleFormatting: NativeWindowCaptionContent?
    var subtitleOffset: TimeInterval = 0 {
        didSet { if subtitleOffset != oldValue { subtitleMatchRevision &+= 1 } }
    }
    /// A live, explicit appearance choice shared with separate immersive scenes.
    /// Nil preserves each scene's default until a saved/user-selected size exists.
    var subtitleFontSizeOverride: Double?
    var subtitleTextAppearance = SubtitleTextAppearance.default

    // MARK: - Video Info

    var videoSize: CGSize = .zero
    var fps: Double = 0
    var videoBitrate: Int64 = 0

    // MARK: - HDR Metadata

    /// Mastering-display and content-light-level metadata extracted from the
    /// active video track.  `nil` until the first video track is inspected.
    var hdrMetadata: HDRDisplayMetadata?

    // MARK: - Dim Passthrough (visionOS)

    /// Whether the passthrough (real world) should be dimmed during playback.
    /// Persisted via `SettingsKeys.playerDimPassthrough`. Defaults to `true`.
    var isDimEnabled: Bool = true

    // MARK: - 3D / Spatial

    let picturePresentation = PlayerPicturePresentation()
    var stereoMode: StereoMode = .mono
    private(set) var nativeVideoProjection: AssetSpatialVideoFormat.Projection?
    var is3DContent: Bool { stereoMode != .mono }
    var spatialPresentationLabel: String? { nativeVideoProjection?.label ?? (is3DContent ? "3D" : nil) }
    var requiresCustomStereoSurface: Bool { nativeVideoProjection == nil && stereoMode.requiresCustomSurface }
    var allowsFlatVideoPreviews: Bool { nativeVideoProjection == nil && stereoMode == .mono }

    // MARK: - Chapters

    var chapters: [ChapterInfo] = [] {
        didSet { if chapters != oldValue { updateSkipMarkers() } }
    }

    private struct CombinedSource: Equatable {
        let episodeID: String?
        let coordinate: EpisodePlaybackCoordinate?
        let fileName: String
    }

    @ObservationIgnored private var combinedSource: CombinedSource?
    var serverSkipMarkers: [ServerSkipMarker] = [] {
        didSet { if serverSkipMarkers != oldValue { updateSkipMarkers() } }
    }
    private var skipIndex = PlayerSkipMarkerPolicy.Index()
    var skipMarkers: [PlayerSkipMarkerPolicy.Marker] { skipIndex.markers }

    /// Chapter controls need segment changes, not a new render on each tick.
    private(set) var activeSkipMarker: PlayerSkipMarkerPolicy.Marker?

    func isInAuthoredCredits(at position: TimeInterval) -> Bool {
        skipIndex.credits.contains { $0.contains(position) }
    }

    private func verifiedChapterInterval(_ source: CombinedSource) -> Range<TimeInterval>? {
        PlayerChapterBrowserScope.resolve(episodeID: source.episodeID, coordinate: source.coordinate,
            fileName: source.fileName, chapters: chapters, duration: duration).verifiedEpisodeInterval
    }

    private func chapterIndex() -> PlayerSkipMarkerPolicy.Index {
        guard !chapters.isEmpty, duration.isFinite, duration > 0 else { return .init() }
        var interval: Range<TimeInterval>?
        if let source = combinedSource {
            interval = verifiedChapterInterval(source)
            // Neither a missing episode identity nor a partial chapter list
            // authorizes treating a combined file as one long movie.
            guard interval != nil else { return .init() }
        }
        return PlayerSkipMarkerPolicy.index(chapters: chapters.compactMap { chapter in
            // A parent episode and its first segment can start together.
            // Only the proven header is structural, never a competing scene.
            if let coordinate = combinedSource?.coordinate, chapter.startTime == interval?.lowerBound,
               EpisodeTokenMatcher.authoredEpisodeHeader(chapter.title, season: coordinate.season) == coordinate.episode {
                return nil
            }
            return (title: chapter.title, startTime: chapter.startTime, endTime: chapter.endTime)
        }, duration: duration, episode: interval)
    }

    private func updateSkipMarkers() {
        var index = chapterIndex()
        if combinedSource == nil, !serverSkipMarkers.isEmpty {
            index.markers = ServerSkipMarker.merge(serverSkipMarkers, into: index.markers, duration: duration)
        }
        if skipIndex != index {
            skipIndex = index
            updateActiveSkipMarker()
        }
    }

    private func updateActiveSkipMarker() {
        let marker = PlayerSkipMarkerPolicy.activeMarker(at: currentTime, in: skipMarkers)
        if activeSkipMarker != marker { activeSkipMarker = marker }
    }

    // MARK: - Error State

    var error: String?

    // MARK: - Internal Subtitle Storage

    private var subtitleTimelines: [Int: SubtitleCueTimeline] = [:]
    private var subtitleMediaIntervals: [Int: Range<TimeInterval>] = [:]
    private var externalSubtitleTimingOverrides: [Int: Int] = [:]
    /// The player window keeps timing on a copy of the title's own embedded
    /// text track as the title's delay, as VPStudio Player does for the
    /// embedded track itself. A copy of a downloaded subtitle file keeps
    /// per-track, per-session timing either way.
    @ObservationIgnored var embeddedCopyTimingFollowsTitle = false
    struct TitleTimingEdit: Equatable {
        let id = UUID()
        let milliseconds: Int
    }
    /// The latest title delay chosen on such a copy, for the player window to save.
    private(set) var titleTimingFromEmbeddedCopy: TitleTimingEdit?
    @ObservationIgnored private var subtitleMatchRevision: UInt64 = 0
    private var catalogSubtitleTrackIDs: [ExternalSubtitleCatalogKey: Int] = [:]
    private var nextExternalSubtitleTrackID = 0
    static let maximumLoadedSourceSubtitles = 4
    @ObservationIgnored private var loadedSubtitleOwner: UUID?
    @ObservationIgnored private var subtitleFrame: (track: Int, frame: SubtitleCueTimeline.Frame)?
    private var preserveExplicitSubtitleDisable = false
    private var subtitleLoadGeneration: UInt64 = 0
    private(set) var subtitleTranslationRevision: UInt64 = 0
    private struct TranslatedSubtitleTrack {
        let identity = UUID()
        let source: Int
        let language: SubtitleTranslationLanguage
    }
    private var translatedSubtitleTracks: [Int: TranslatedSubtitleTrack] = [:]

    // MARK: - Supporting Types

    struct TrackInfo: Identifiable {
        let id: Int
        let name: String
        let language: String?
        let codec: String?
        var subtitleRole: PlayerTitlePreferences.Track.Role? = nil
        var catalogFingerprint: String? = nil
        var sourceChannelCount: Int? = nil

        var audioPreference: PlayerTitlePreferences.Track {
            .init(name: name, language: language, sourceChannelCount: sourceChannelCount)
        }

        var subtitlePreference: PlayerTitlePreferences.Track {
            .init(name: name, language: language, declaredRole: subtitleRole, catalogFingerprint: catalogFingerprint)
        }
    }

    struct ExternalSubtitleTimingSelection: Equatable, Sendable {
        let trackID: Int
        let revision: UInt64
    }

    struct ChapterInfo: Identifiable, Equatable, Sendable {
        let id: Int
        let title: String
        let startTime: TimeInterval
        let endTime: TimeInterval
    }

    enum StereoMode: String, Sendable {
        case mono
        case sideBySide = "sbs"
        case overUnder = "ou"
        case mvHevc = "mv-hevc"
        case sphere180 = "180"
        case sphere360 = "360"

        var requiresCustomSurface: Bool { self != .mono && self != .mvHevc }
    }

    // MARK: - Stereo Mode Detection

    /// Infers and sets `stereoMode` from a media title or filename and optional codec hint.
    func updateStereoMode(from title: String, codecHint: String? = nil) {
        nativeVideoProjection = nil
        stereoMode = SpatialVideoTitleDetector.stereoMode(fromTitle: title, codecHint: codecHint)
    }

    func applyAssetSpatialFormat(_ format: AssetSpatialVideoFormat) {
        nativeVideoProjection = nil
        switch format {
        case let .projected(projection):
            nativeVideoProjection = projection
            stereoMode = .mono
        case .multiviewHEVC: stereoMode = .mvHevc
        case .sideBySide: stereoMode = .sideBySide
        case .overUnder: stereoMode = .overUnder
        }
    }

    // MARK: - Track Selection

    func selectAudioTrack(_ index: Int) {
        guard audioTracks.isEmpty || audioTracks.contains(where: { $0.id == index }) else {
            return
        }
        selectedAudioTrack = index
    }

    func loadAudioTracks(_ tracks: [TrackInfo], selectedTrackID: Int? = nil) {
        audioTracks = tracks

        guard let firstTrack = tracks.first else {
            selectedAudioTrack = 0
            return
        }

        if let selectedTrackID, tracks.contains(where: { $0.id == selectedTrackID }) {
            selectedAudioTrack = selectedTrackID
        } else if !tracks.contains(where: { $0.id == selectedAudioTrack }) {
            selectedAudioTrack = firstTrack.id
        }
    }

    func selectSubtitleTrack(_ index: Int) {
        let hasLoadedTracks = !subtitleTracks.isEmpty
        guard index == -1 || !hasLoadedTracks || subtitleTracks.contains(where: { $0.id == index }) else {
            return
        }
        selectedSubtitleTrack = index
        if index == -1 {
            preserveExplicitSubtitleDisable = true
        } else {
            preserveExplicitSubtitleDisable = false
        }
        if index == -1 {
            subtitlesEnabled = false
            clearDisplayedSubtitle()
        } else if hasLoadedTracks {
            subtitlesEnabled = true
            updateSubtitleText(at: currentTime)
        } else {
            subtitlesEnabled = false
            clearDisplayedSubtitle()
        }
    }

    func clearSubtitleSelection() {
        selectedSubtitleTrack = -1
        subtitlesEnabled = false
        clearDisplayedSubtitle()
        preserveExplicitSubtitleDisable = false
    }

    var hasSelectedLoadedTextSubtitle: Bool {
        subtitlesEnabled && subtitleTimelines[selectedSubtitleTrack] != nil
    }

    var selectedLoadedSubtitleLanguage: String? {
        guard hasSelectedLoadedTextSubtitle,
              let language = subtitleTracks.first(where: { $0.id == selectedSubtitleTrack })?.language,
              !language.isEmpty else { return nil }
        return language
    }

    /// A replacement decoder has no authority to discard the caption library
    /// for the same file. A new source, episode, or closed session still does.
    func resetSessionState(loadedSubtitleOwner owner: UUID? = nil) {
        transportTools.reset()
        #if os(visionOS)
        clearSecondSubtitle()
        roomEmbeddedCaptions = nil
        immersiveTrackPicker.dismiss()
        invalidateImmersiveTimeline()
        #endif
        let retainsLoadedText = owner != nil && owner == loadedSubtitleOwner
        loadedSubtitleOwner = owner
        let retainsSelection = retainsLoadedText && hasSelectedLoadedTextSubtitle
        currentTitle = nil
        currentTime = 0
        duration = 0
        bufferedPercent = 0
        bufferedSecondsAhead = 0
        compatibilityBufferReady = nil
        isPlaying = false
        isBuffering = true
        isPlaybackRequested = false
        playbackState = .preparing
        hasPlaybackEnded = false
        isReconnecting = false
        subtitlesWait = nil
        audioTracks = []
        selectedAudioTrack = 0
        if !retainsSelection {
            selectedSubtitleTrack = -1
            subtitlesEnabled = false
        }
        clearDisplayedSubtitle()
        subtitleOffset = 0
        videoSize = .zero
        fps = 0
        videoBitrate = 0
        hdrMetadata = nil
        stereoMode = .mono
        nativeVideoProjection = nil
        combinedSource = nil
        serverSkipMarkers = []
        chapters = []
        error = nil
        if !retainsLoadedText {
            subtitleTracks = []
            subtitleTimelines = [:]
            subtitleMediaIntervals = [:]
            externalSubtitleTimingOverrides = [:]
            catalogSubtitleTrackIDs = [:]
            nextExternalSubtitleTrackID = 0
            translatedSubtitleTracks = [:]
            preserveExplicitSubtitleDisable = false
        }
        invalidatePendingSubtitleMutations()
    }

    // MARK: - Playback Rate

    func setRate(_ rate: Float) {
        playbackRate = rate
    }

    func cycleRate() {
        let rates = PlayerControlPreferences.playbackSpeeds
        if let idx = rates.firstIndex(of: playbackRate) {
            setRate(rates[(idx + 1) % rates.count])
        } else {
            setRate(1.0)
        }
    }

    // MARK: - Chapter Navigation

    /// Loads chapter metadata, sorted by start time.
    func loadChapters(_ chapters: [ChapterInfo], episodeID: String? = nil,
                      coordinate: EpisodePlaybackCoordinate? = nil, fileName: String = "") {
        let previous = combinedSource
        combinedSource = !chapters.isEmpty && EpisodeTokenMatcher.isCombinedEpisodeFile(fileName)
            ? CombinedSource(episodeID: episodeID, coordinate: coordinate, fileName: (fileName as NSString).lastPathComponent)
            : nil
        if previous == combinedSource, self.chapters == chapters { return }
        // An indefinite timestamp cannot participate in the scrub rail's
        // ordered lookup. Keep the original chapter IDs, including gaps.
        let ordered = chapters.filter { $0.startTime.isFinite && $0.startTime >= 0 }
            .sorted { $0.startTime < $1.startTime }
        if self.chapters != ordered {
            self.chapters = ordered
        } else if combinedSource != previous {
            // Next can select another episode in the very same chapter table.
            updateSkipMarkers()
        }
    }

    /// Returns the chapter containing the given time, if any.
    func currentChapter(at time: TimeInterval) -> ChapterInfo? {
        chapters.last { $0.startTime <= time }
    }

    /// Returns the start time for the next chapter after the current time,
    /// or `nil` if already in or past the last chapter.
    func nextChapterTime() -> TimeInterval? {
        guard let current = currentChapter(at: currentTime),
              let idx = chapters.firstIndex(where: { $0.id == current.id }),
              chapters.indices.contains(idx + 1) else {
            // If before any chapter, jump to the first one
            if let first = chapters.first, currentTime < first.startTime {
                return first.startTime
            }
            return nil
        }
        return chapters[idx + 1].startTime
    }

    /// Returns the start time for the previous chapter. If more than 3 seconds
    /// into the current chapter, returns the current chapter's start instead.
    func previousChapterTime() -> TimeInterval? {
        guard let current = currentChapter(at: currentTime) else {
            return nil
        }
        // If more than 3s into the current chapter, restart it
        if currentTime - current.startTime > 3 {
            return current.startTime
        }
        // Otherwise go to the previous chapter
        guard let idx = chapters.firstIndex(where: { $0.id == current.id }),
              idx > 0 else {
            return current.startTime
        }
        return chapters[idx - 1].startTime
    }

    // MARK: - External Subtitles

    /// Retire work opened by an earlier source, even when its already loaded
    /// library can follow a verified replacement file.
    func invalidatePendingSubtitleMutations() {
        subtitleTranslationRevision &+= 1
        subtitleLoadGeneration &+= 1
    }

    func loadExternalSubtitles(_ subtitles: [Subtitle]) {
        subtitleLoadGeneration &+= 1
        applyExternalSubtitles(PreparedExternalSubtitle.loadBatch(subtitles, limit: Self.maximumLoadedSourceSubtitles))
    }

    /// Loads downloaded subtitle files without blocking the main actor. The generation check
    /// prevents a slow parse from restoring tracks after the stream or subtitle choice changed.
    func loadExternalSubtitlesAsync(_ subtitles: [Subtitle]) async {
        subtitleLoadGeneration &+= 1
        let generation = subtitleLoadGeneration
        guard !subtitles.isEmpty else {
            applyExternalSubtitles([])
            return
        }

        let limit = Self.maximumLoadedSourceSubtitles
        let parseTask = Task.detached(priority: .userInitiated) {
            PreparedExternalSubtitle.loadBatch(subtitles, limit: limit)
        }
        let prepared = await withTaskCancellationHandler(
            operation: { await parseTask.value },
            onCancel: { parseTask.cancel() }
        )
        guard !Task.isCancelled, subtitleLoadGeneration == generation else { return }
        applyExternalSubtitles(prepared)
    }

    func installPreparedExternalSubtitle(_ prepared: PreparedExternalSubtitle) {
        subtitleLoadGeneration &+= 1
        applyExternalSubtitles([prepared])
        selectSubtitleTrack(0)
    }

    var hasSpaceForAnotherSourceSubtitle: Bool {
        subtitleTracks.lazy.filter { !self.isTranslatedSubtitleTrack($0.id) }.count < Self.maximumLoadedSourceSubtitles
    }

    func loadedSubtitleTrackID(for key: ExternalSubtitleCatalogKey) -> Int? {
        guard let id = catalogSubtitleTrackIDs[key], subtitleTimelines[id] != nil else { return nil }
        return id
    }

    func isLocalFileSubtitleTrack(_ id: Int) -> Bool {
        catalogSubtitleTrackIDs.contains { key, value in
            switch key {
            case .localFile, .localEpisodeFile: return id == value
            default: return false
            }
        }
    }

    func localEpisodeClock(forSubtitleTrack index: Int) -> LocalSubtitleEpisodeClock? {
        let id = translatedSubtitleTracks[index]?.source ?? index
        for (key, value) in catalogSubtitleTrackIDs where value == id {
            if case .localEpisodeFile(_, let clock) = key { return clock }
        }
        return nil
    }

    func removeLoadedSubtitlesWithChangedEpisodeClock(_ current: LocalSubtitleEpisodeClock?) {
        let retired = catalogSubtitleTrackIDs.compactMap { key, value -> Int? in
            guard case .localEpisodeFile(_, let clock) = key, clock != current else { return nil }
            return value
        }
        for id in retired { removeLoadedSubtitleTrack(id) }
    }

    func isEmbeddedTextCopy(_ id: Int) -> Bool {
        catalogSubtitleTrackIDs.contains { key, value in
            switch key {
            case .embeddedTextCopy, .localEmbeddedTextCopy: return id == value
            default: return false
            }
        }
    }

    /// Retains parsed cues, not an open file, stream URL or provider session.
    /// The caller selects the track after releasing the embedded renderer.
    @discardableResult
    func addPreparedExternalSubtitle(_ prepared: PreparedExternalSubtitle, key: ExternalSubtitleCatalogKey?) throws -> Int {
        let subtitle = prepared.subtitle
        let preference = PlayerSubtitlePolicy.catalogTrackPreference(for: subtitle)
        return try addSubtitleTimeline(prepared.timeline, key: key, name: subtitle.fileName,
                                       language: subtitle.language, codec: subtitle.format.rawValue,
                                       subtitleRole: preference.role, mediaInterval: Self.subtitleMediaInterval(for: prepared))
    }

    func addEmbeddedTextCopy(_ timeline: SubtitleCueTimeline, session: UUID, track: Int32,
                             name: String, language: String?) throws -> Int {
        try addEmbeddedTextCopy(timeline, key: .embeddedTextCopy(session: session, track: track),
                                name: name, language: language)
    }

    func addEmbeddedTextCopy(_ timeline: SubtitleCueTimeline, key: ExternalSubtitleCatalogKey,
                             name: String, language: String?) throws -> Int {
        try addSubtitleTimeline(timeline, key: key,
                                name: "\(name) · Text Copy", language: language, codec: "text")
    }

    private func addSubtitleTimeline(_ timeline: SubtitleCueTimeline, key: ExternalSubtitleCatalogKey?,
                                     name: String, language: String?, codec: String,
                                     subtitleRole: PlayerTitlePreferences.Track.Role? = nil,
                                     mediaInterval: Range<TimeInterval>? = nil) throws -> Int {
        if let key, let id = loadedSubtitleTrackID(for: key) { return id }
        guard hasSpaceForAnotherSourceSubtitle, let id = allocateExternalSubtitleTrackID() else {
            throw ExternalSubtitlePreparationError.trackLibraryFull
        }
        subtitleLoadGeneration &+= 1
        subtitleTranslationRevision &+= 1
        subtitleTimelines[id] = timeline
        subtitleMediaIntervals[id] = mediaInterval
        if let key { catalogSubtitleTrackIDs[key] = id }
        subtitleTracks.append(.init(id: id, name: name, language: language, codec: codec, subtitleRole: subtitleRole,
                                    catalogFingerprint: key?.preferenceFingerprint))
        return id
    }

    func loadedSubtitleRemoval(for id: Int) -> PlayerLoadedSubtitleRemoval? {
        guard subtitleTimelines[id] != nil, let track = subtitleTracks.first(where: { $0.id == id }) else { return nil }
        let removed = loadedSubtitleRemovalIDs(for: id)
        return .init(trackID: id, title: PlayerTrackNamePolicy.subtitleTitle(track.subtitlePreference),
            revision: subtitleTranslationRevision, isTranslation: isTranslatedSubtitleTrack(id),
            isCurrentTrack: subtitlesEnabled && selectedSubtitleTrack == id, dependentTranslations: removed.count - 1,
            turnsOffSubtitles: subtitlesEnabled && removed.contains(selectedSubtitleTrack))
    }

    func confirmLoadedSubtitleRemoval(_ removal: PlayerLoadedSubtitleRemoval) -> Bool {
        guard loadedSubtitleRemoval(for: removal.trackID) == removal else { return false }
        return removeLoadedSubtitleTrack(removal.trackID)
    }

    private func loadedSubtitleRemovalIDs(for id: Int) -> Set<Int> {
        Set([id] + translatedSubtitleTracks.compactMap { $0.value.source == id ? $0.key : nil })
    }

    /// Remove the original and its derived translations together, never a
    /// different original's translations. Keep unrelated selections intact.
    @discardableResult
    func removeLoadedSubtitleTrack(_ id: Int) -> Bool {
        guard subtitleTimelines[id] != nil else { return false }
        let removed = loadedSubtitleRemovalIDs(for: id)
        subtitleLoadGeneration &+= 1
        subtitleTranslationRevision &+= 1
        if removed.contains(selectedSubtitleTrack) { selectSubtitleTrack(-1) }
        if let secondLoadedSubtitleID, removed.contains(secondLoadedSubtitleID) { self.secondLoadedSubtitleID = nil }
        for id in removed {
            subtitleTimelines.removeValue(forKey: id)
            subtitleMediaIntervals.removeValue(forKey: id)
            externalSubtitleTimingOverrides.removeValue(forKey: id)
            translatedSubtitleTracks.removeValue(forKey: id)
        }
        catalogSubtitleTrackIDs = catalogSubtitleTrackIDs.filter { !removed.contains($0.value) }
        subtitleTracks.removeAll { removed.contains($0.id) }
        return true
    }

    private func allocateExternalSubtitleTrackID() -> Int? {
        let previousID = subtitleTracks.map(\.id).max() ?? -1
        guard previousID < Int.max else { return nil }
        let id = max(previousID + 1, nextExternalSubtitleTrackID)
        guard id < Int.max else { return nil }
        nextExternalSubtitleTrackID = id + 1
        return id
    }

    private func applyExternalSubtitles(_ prepared: [PreparedExternalSubtitle]) {
        secondLoadedSubtitleID = nil
        subtitleTranslationRevision &+= 1
        translatedSubtitleTracks = [:]
        catalogSubtitleTrackIDs = [:]
        externalSubtitleTimingOverrides = [:]
        let admitted = prepared.prefix(Self.maximumLoadedSourceSubtitles).enumerated()
        nextExternalSubtitleTrackID = admitted.count
        subtitleTimelines = Dictionary(uniqueKeysWithValues: admitted.map { ($0.offset, $0.element.timeline) })
        subtitleMediaIntervals = Dictionary(uniqueKeysWithValues: admitted.compactMap { offset, item in
            Self.subtitleMediaInterval(for: item).map { (offset, $0) }
        })
        subtitleFrame = nil
        subtitleTracks = admitted.map { offset, item in
            let subtitle = item.subtitle
            let preference = PlayerSubtitlePolicy.catalogTrackPreference(for: subtitle)

            return TrackInfo(
                id: offset,
                name: subtitle.fileName,
                language: subtitle.language,
                codec: subtitle.format.rawValue,
                subtitleRole: preference.role
            )
        }

        if subtitleTracks.isEmpty {
            selectedSubtitleTrack = -1
            subtitlesEnabled = false
            clearDisplayedSubtitle()
        } else if selectedSubtitleTrack < 0 || !subtitleTracks.contains(where: { $0.id == selectedSubtitleTrack }) {
            if preserveExplicitSubtitleDisable {
                selectedSubtitleTrack = -1
                subtitlesEnabled = false
                clearDisplayedSubtitle()
            } else {
                selectedSubtitleTrack = subtitleTracks[0].id
                subtitlesEnabled = true
                updateSubtitleText(at: currentTime)
            }
        } else {
            subtitlesEnabled = true
            updateSubtitleText(at: currentTime)
        }
    }

    private static func subtitleMediaInterval(for subtitle: PreparedExternalSubtitle) -> Range<TimeInterval>? {
        subtitle.localEpisodeClock?.interval ?? subtitle.catalogEpisodeClock?.interval
    }

    var externalSubtitleTimingSelection: ExternalSubtitleTimingSelection? {
        guard subtitlesEnabled, selectedSubtitleTrack >= 0, subtitleTimelines[selectedSubtitleTrack] != nil else { return nil }
        return .init(trackID: selectedSubtitleTrack, revision: subtitleTranslationRevision)
    }

    struct NativeLoadedSubtitleSnapshot {
        let revision: UInt64
        let subtitlesEnabled: Bool
        let preferredID: Int?
        let sources: [NativeLoadedSubtitleHLS.Source]
    }

    var nativeLoadedSubtitleSnapshot: NativeLoadedSubtitleSnapshot? {
        let preferredID = externalSubtitleTimingSelection?.trackID
        func source(for track: TrackInfo) -> NativeLoadedSubtitleHLS.Source? {
            guard let timeline = subtitleTimelines[track.id] else { return nil }
            return .init(id: track.id, name: track.name, language: track.language ?? "und",
                         offset: loadedSubtitleOffset(for: track.id), cues: timeline.cues, styles: timeline.styles,
                         mediaInterval: subtitleMediaIntervals[track.id])
        }
        var sources: [NativeLoadedSubtitleHLS.Source] = []
        if let preferredID {
            guard let track = subtitleTracks.first(where: { $0.id == preferredID }),
                  let selected = source(for: track) else { return nil }
            sources.append(selected)
        }
        for track in subtitleTracks where track.id != preferredID {
            if let source = source(for: track) { sources.append(source) }
            if sources.count >= NativeLoadedSubtitleHLS.maximumRenditions { break }
        }
        guard !sources.isEmpty else { return nil }
        return .init(revision: subtitleTranslationRevision, subtitlesEnabled: subtitlesEnabled, preferredID: preferredID, sources: sources)
    }

    func ownsNativeLoadedSubtitleSnapshot(_ snapshot: NativeLoadedSubtitleSnapshot) -> Bool {
        snapshot.revision == subtitleTranslationRevision && snapshot.subtitlesEnabled == subtitlesEnabled
            && snapshot.preferredID == externalSubtitleTimingSelection?.trackID
            && snapshot.sources.allSatisfy {
                $0.offset == loadedSubtitleOffset(for: $0.id) && $0.mediaInterval == subtitleMediaIntervals[$0.id]
            }
    }

    func isLoadedTextTrack(_ id: Int) -> Bool {
        guard let timeline = subtitleTimelines[id] else { return false }
        return timeline.bitmapParts.isEmpty && !timeline.cues.isEmpty
    }

    func secondLoadedText(at time: TimeInterval) -> String? {
        guard let id = secondLoadedSubtitleID, id != selectedSubtitleTrack, isLoadedTextTrack(id),
              time.isFinite, time >= 0, subtitleMediaIntervals[id]?.contains(time) ?? true else { return nil }
        return subtitleTimelines[id]?.frame(at: time + loadedSubtitleOffset(for: id))?.text
    }

    private func loadedSubtitleOffset(for track: Int) -> TimeInterval {
        externalSubtitleTimingOverrides[track].map(PlayerSubtitleSyncPolicy.offsetSeconds(forMilliseconds:)) ?? subtitleOffset
    }

    private func timingFollowsTitle(_ track: Int) -> Bool {
        embeddedCopyTimingFollowsTitle && isEmbeddedTextCopy(track)
    }

    /// Timing on this selection is the title's delay (saved for the title),
    /// not a per-track session override.
    func externalSubtitleTimingFollowsTitle(for selection: ExternalSubtitleTimingSelection) -> Bool {
        selection == externalSubtitleTimingSelection && timingFollowsTitle(selection.trackID)
    }

    func externalSubtitleTiming(for selection: ExternalSubtitleTimingSelection) -> (milliseconds: Int, usesTitleDefault: Bool)? {
        guard selection == externalSubtitleTimingSelection else { return nil }
        if timingFollowsTitle(selection.trackID) {
            return (PlayerSubtitleSyncPolicy.milliseconds(forOffsetSeconds: subtitleOffset), true)
        }
        let override = externalSubtitleTimingOverrides[selection.trackID]
        return (override ?? PlayerSubtitleSyncPolicy.milliseconds(forOffsetSeconds: subtitleOffset), override == nil)
    }

    /// A nil override returns only this track to the title default. An
    /// explicit zero means no shift even when the title default is nonzero.
    @discardableResult
    func setExternalSubtitleTiming(_ milliseconds: Int?, for selection: ExternalSubtitleTimingSelection) -> Bool {
        guard selection == externalSubtitleTimingSelection else { return false }
        if timingFollowsTitle(selection.trackID) {
            // The title's delay: there is no per-track default to return to.
            guard let milliseconds else { return false }
            let clamped = PlayerSubtitleSyncPolicy.clamped(milliseconds)
            subtitleMatchRevision &+= 1
            subtitleOffset = PlayerSubtitleSyncPolicy.offsetSeconds(forMilliseconds: clamped)
            titleTimingFromEmbeddedCopy = .init(milliseconds: clamped)
            updateSubtitleText(at: currentTime)
            return true
        }
        subtitleMatchRevision &+= 1
        externalSubtitleTimingOverrides[selection.trackID] = milliseconds.map(PlayerSubtitleSyncPolicy.clamped)
        updateSubtitleText(at: currentTime)
        return true
    }

    // Read the cue table on a deliberate mark, never on clock ticks. Both
    // the mark and subsequent edits have to belong to the same episode.
    func subtitleMatchSource(for selection: ExternalSubtitleTimingSelection)
        -> (timeline: SubtitleCueTimeline, context: PlayerCaptionMatch.Context)? {
        guard selection == externalSubtitleTimingSelection, !hasPlaybackEnded, playbackState != .failed,
              currentTime.isFinite, currentTime >= 0, duration <= 0 || currentTime < duration,
              let timeline = subtitleTimelines[selection.trackID] else { return nil }
        var interval = subtitleMediaIntervals[selection.trackID]
        if let combinedSource {
            guard let episode = verifiedChapterInterval(combinedSource) else { return nil }
            interval = interval?.clamped(to: episode) ?? episode
        }
        #if os(visionOS)
        if let episode = immersiveEpisodeInterval {
            interval = interval?.clamped(to: episode) ?? episode
        }
        #endif
        guard interval?.contains(currentTime) != false else { return nil }
        return (timeline, .init(owner: ObjectIdentifier(self), selection: selection, revision: subtitleMatchRevision,
                                interval: interval, override: timingFollowsTitle(selection.trackID)
                                    ? PlayerSubtitleSyncPolicy.milliseconds(forOffsetSeconds: subtitleOffset)
                                    : externalSubtitleTimingOverrides[selection.trackID]))
    }

    func updateSubtitleText(at time: TimeInterval) {
        let track = selectedSubtitleTrack
        let offset = loadedSubtitleOffset(for: track)
        let captionTime = time + offset
        guard track >= 0, let timeline = subtitleTimelines[track], time.isFinite, time >= 0,
              subtitleMediaIntervals[track]?.contains(time) ?? true,
              captionTime.isFinite, captionTime >= 0 else {
            clearDisplayedSubtitle()
            return
        }
        let changed = subtitleFrame?.track != track || subtitleFrame?.frame.interval.contains(captionTime) != true
        if changed { subtitleFrame = timeline.frame(at: captionTime).map { (track, $0) } }
        let text = subtitleFrame?.frame.text
        if changed || timeline.usesScriptStyle {
            // Keep the original frame when switching to the viewer's style:
            // turning the override off restores placement even within a cue.
            let enabled = timeline.usesScriptStyle && PlayerSubtitleStyleOverride.isEnabled
            let formatting = timeline.formatting(for: subtitleFrame?.frame, overrideScript: enabled)
            if currentSubtitleFormatting != formatting { currentSubtitleFormatting = formatting }
        }
        if currentSubtitleText != text { currentSubtitleText = text }
    }

    func clearDisplayedSubtitle() {
        subtitleFrame = nil
        if currentSubtitleText != nil { currentSubtitleText = nil }
        if currentSubtitleFormatting != nil { currentSubtitleFormatting = nil }
    }

    var subtitleTranslationSource: SubtitleTranslationSource? {
        guard subtitlesEnabled, !isTranslatedSubtitleTrack(selectedSubtitleTrack),
              let track = subtitleTracks.first(where: { $0.id == selectedSubtitleTrack }),
              let cues = subtitleTimelines[track.id]?.cues, !cues.isEmpty else { return nil }
        return .init(trackID: track.id, name: track.name, revision: subtitleTranslationRevision, cues: cues)
    }

    func isTranslatedSubtitleTrack(_ index: Int) -> Bool { translatedSubtitleTracks[index] != nil }

    func subtitleTranslationIdentity(for index: Int) -> UUID? { translatedSubtitleTracks[index]?.identity }

    struct InstalledSubtitleTranslation: Identifiable, Equatable {
        let id: UUID
        let trackID: Int
        let name: String
        let language: SubtitleTranslationLanguage
    }

    var installedSubtitleTranslations: [InstalledSubtitleTranslation] {
        guard !translatedSubtitleTracks.isEmpty else { return [] }
        return subtitleTracks.compactMap { track in
            guard let translation = translatedSubtitleTracks[track.id] else { return nil }
            return .init(id: translation.identity, trackID: track.id, name: track.name, language: translation.language)
        }
    }

    func existingSubtitleTranslation(from source: SubtitleTranslationSource, language: SubtitleTranslationLanguage) -> Int? {
        guard source.revision == subtitleTranslationRevision, source.trackID == selectedSubtitleTrack, subtitlesEnabled else { return nil }
        return translatedSubtitleTracks.keys.sorted().first {
            translatedSubtitleTracks[$0]?.source == source.trackID && translatedSubtitleTracks[$0]?.language == language
        }
    }

    func validateTranslationSource(_ source: SubtitleTranslationSource) throws {
        guard source.revision == subtitleTranslationRevision, source.trackID == selectedSubtitleTrack,
              subtitlesEnabled, subtitleTimelines[source.trackID] != nil else { throw SubtitleTranslationError.sourceChanged }
        guard translatedSubtitleTracks.count < SubtitleTranslationPolicy.maximumTracks else { throw SubtitleTranslationError.trackLimit }
    }

    /// Session-only text track, never a fabricated file URL or a persisted language preference.
    func installSubtitleTranslation(_ cues: [SubtitleParser.SubtitleCue], from source: SubtitleTranslationSource,
                                    language: SubtitleTranslationLanguage) throws -> Int {
        try installSubtitleTranslation(SubtitleCueTimeline(cues: cues), from: source, language: language)
    }

    func installSubtitleTranslation(_ timeline: SubtitleCueTimeline, from source: SubtitleTranslationSource,
                                    language: SubtitleTranslationLanguage) throws -> Int {
        try validateTranslationSource(source)
        guard timeline.inputCueCount == timeline.cues.count else { throw SubtitleTranslationError.invalidReply }
        try SubtitleTranslationPolicy.validateResult(timeline.cues, source: source.cues)
        guard let id = allocateExternalSubtitleTrackID() else { throw SubtitleTranslationError.trackLimit }
        subtitleTimelines[id] = timeline
        // Translation retains the original cue clocks. Copy its correction
        // at creation so later changes can still be made independently.
        externalSubtitleTimingOverrides[id] = externalSubtitleTimingOverrides[source.trackID]
        subtitleMediaIntervals[id] = subtitleMediaIntervals[source.trackID]
        translatedSubtitleTracks[id] = TranslatedSubtitleTrack(source: source.trackID, language: language)
        let label = SubtitleTranslationPolicy.trackName(for: language, original: source.name,
            occupied: Set(subtitleTracks.map(\.name)))
        subtitleTracks.append(.init(id: id, name: label, language: language.rawValue, codec: "translated text"))
        subtitleTranslationRevision &+= 1
        return id
    }

    // MARK: - Computed

    var progressPercent: Double {
        guard duration.isFinite, duration > 0, currentTime.isFinite else { return 0 }
        return min(1, max(0, currentTime / duration))
    }

    var currentTimeFormatted: String { currentTime.formattedDuration }
    var durationFormatted: String { duration.formattedDuration }
    var remainingFormatted: String { max(0, duration - currentTime).formattedDuration }
}
