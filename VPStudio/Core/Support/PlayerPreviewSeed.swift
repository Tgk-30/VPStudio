import Foundation

/// Realistic mock playback state for visual QA of the **real** Player surface (`PlayerView`).
///
/// Mirrors [`DiscoverPreviewSeed`] / [`DetailPreviewSeed`] / [`SearchPreviewSeed`]: instead of a
/// hand-built chrome mock, the Test Mode harness renders the production `PlayerView` with
/// `disablesAutomaticTasks: true` (so `preparePlayback` is skipped — no `AVPlayer` is created, no
/// network, no prepare/cleanup) and a pre-seeded `VPPlayerEngine` injected through the environment,
/// exactly how the live "player" window provides its `sharedEngine`. The seeded engine drives the
/// real scrubber, time labels, buffered fill, chapter ticks/nav, rate pill, and chapter title; the
/// view's `currentStream` / `activeEngine` drive the quality + engine pills and metadata line. The
/// preview passes a bundled artwork asset so the real player fallback renders instead of a blank
/// black stage when no engine surface is attached.
enum PlayerPreviewSeed {
    /// Title shown in the player's top bar and metadata line.
    static let mediaTitle = "Dune: Part Two"

    /// The engine kind reflected by the "AVPlayer" pill and the metadata line.
    static let activeEngine: PlayerEngineKind = .avPlayer

    private static let durationSeconds: TimeInterval = 9960   // 2:46:00 total
    private static let currentSeconds: TimeInterval = 3501    // 58:21 elapsed
    private static let imdbID = "tt15239678"
    static let fallbackArtworkAssetName = "genre-art-scifi"

    /// Placeholder stream describing a believable 4K BluRay source. Its `streamURL` is **never
    /// loaded** — `PlayerView(disablesAutomaticTasks: true)` skips `preparePlayback`, so no AVPlayer
    /// or network request is ever created from it. The quality / codec / HDR / audio values feed the
    /// real quality pill, metadata line, and the stream-quality menu.
    static let stream = StreamInfo(
        streamURL: URL(string: "vpstudio-preview://seeded-player")!,
        quality: .uhd4k,
        codec: .h265,
        audio: .atmos,
        source: .bluRay,
        hdr: .hdr10,
        fileName: "Dune.Part.Two.2024.2160p.BluRay.x265.Atmos.mkv",
        sizeBytes: 24_800_000_000,
        debridService: "Preview"
    )

    /// Initial playback state for the seeded player fixture. Defaults to
    /// `.playing`; `VPSTUDIO_QA_PLAYER_INITIAL_STATE` overrides it so QA can
    /// capture the loading and failure overlays, which the pinned `.playing`
    /// state previously made unreachable.
    static var qaInitialPlaybackState: PlayerPlaybackState {
        switch QARuntimeOptions.playerInitialPlaybackState {
        case "preparing": return .preparing
        case "buffering": return .buffering
        case "failed": return .failed
        default: return .playing
        }
    }

    static var sessionRequest: PlayerSessionRequest {
        PlayerSessionRequest(
            stream: stream,
            mediaTitle: mediaTitle,
            mediaId: imdbID,
            imdbId: imdbID
        )
    }

    /// Builds a fully-seeded engine: roughly a third of the way through a long film, ~58% buffered,
    /// playing at 1.0×, with two audio tracks and a handful of chapters so the real chapter ticks,
    /// chapter-navigation buttons, and chapter title all render. Passthrough dimming is left **off**
    /// so opening the QA preview never darkens the room.
    @MainActor
    static func makeSeededEngine() -> VPPlayerEngine {
        let engine = VPPlayerEngine()
        engine.currentTitle = mediaTitle
        engine.duration = durationSeconds
        engine.currentTime = QARuntimeOptions.playerStartSeconds
            .map { max(0, min(durationSeconds, $0)) }
            ?? currentSeconds
        engine.bufferedPercent = 0.58
        engine.playbackRate = 1.0
        engine.isPlaying = true
        engine.isPlaybackRequested = true
        engine.playbackState = .playing
        engine.hasPlaybackEnded = false
        engine.isBuffering = false
        engine.isDimEnabled = false
        engine.loadAudioTracks([
            VPPlayerEngine.TrackInfo(id: 0, name: "English", language: "en", codec: "Atmos"),
            VPPlayerEngine.TrackInfo(id: 1, name: "English (Commentary)", language: "en", codec: "AAC"),
        ])
        // "Main Titles" and "End Credits" mirror how retail Blu-ray and web rips
        // actually name their bookend chapters, so the skip affordance
        // (`PlayerSkipMarkerPolicy`) has something real to detect. The
        // middle chapters keep their original titles — QA captures and the
        // chapter-label tests reference "The Fremen".
        engine.loadChapters([
            VPPlayerEngine.ChapterInfo(id: 0, title: "Main Titles", startTime: 0, endTime: 95),
            VPPlayerEngine.ChapterInfo(id: 1, title: "Opening", startTime: 95, endTime: 600),
            VPPlayerEngine.ChapterInfo(id: 2, title: "Arrakis", startTime: 600, endTime: 2400),
            VPPlayerEngine.ChapterInfo(id: 3, title: "The Fremen", startTime: 2400, endTime: 4200),
            VPPlayerEngine.ChapterInfo(id: 4, title: "The Battle", startTime: 4200, endTime: 7200),
            VPPlayerEngine.ChapterInfo(id: 5, title: "Finale", startTime: 7200, endTime: durationSeconds - 420),
            VPPlayerEngine.ChapterInfo(
                id: 6,
                title: "End Credits",
                startTime: durationSeconds - 420,
                endTime: durationSeconds
            ),
        ])
        return engine
    }
}
