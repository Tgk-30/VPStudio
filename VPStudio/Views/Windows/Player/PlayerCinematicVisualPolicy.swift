import Foundation

enum PlayerCinematicVisualPolicy {
    static let backSymbolName = "chevron.left"
    static let menuSymbolName = "ellipsis"
    static let subtitlesSymbolName = "captions.bubble.fill"
    static let audioSymbolName = "speaker.wave.2.fill"
    static let qualitySymbolName = "line.3.horizontal.decrease.circle.fill"
    static let streamListSymbolName = "rectangle.stack.badge.play.fill"
    static let previousChapterSymbolName = "backward.end.fill"
    static let nextChapterSymbolName = "forward.end.fill"
    static let skipBackSymbolName = "gobackward.10"
    static let skipForwardSymbolName = "goforward.10"

    static let iconSurfaceBorderOpacity: Double = 0.30
    static let iconSurfaceHighlightOpacity: Double = 0.22
    static let iconSurfaceShadowOpacity: Double = 0.44
    static let activeControlBorderOpacity: Double = 0.88

    static let progressTrackOpacity: Double = 0.18
    static let progressBufferedOpacity: Double = 0.32
    /// The brighter line along the middle of the loaded range (see `progressBufferedCoreFraction`).
    static let progressBufferedCoreOpacity: Double = 0.62
    /// Opacity of the elapsed/remaining labels under the scrubber. Raised from
    /// 0.74 to the 0.86 the transport was already hardcoding — the constant had
    /// no callers, so the two had silently drifted apart. The view now reads
    /// this token, at the legibility the player actually shipped.
    static let timeLabelOpacity: Double = 0.86

    /// Chapter boundary notches are punched through the track rather than drawn
    /// over it, so one opacity pair controls how deep the gap cuts in each
    /// state. Idle keeps the film's structure legible at a glance; scrubbing
    /// deepens it so boundaries read as snap targets.
    static let progressChapterTickIdleOpacity: Double = 0.55
    static let progressChapterTickScrubbingOpacity: Double = 0.95
    static let topScrimOpacity: Double = 0.34
    static let bottomScrimOpacity: Double = 0.30
}
