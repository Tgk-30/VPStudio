import Foundation

/// Detects skippable intro / recap / credits segments from chapter metadata and
/// decides when to offer a skip.
///
/// There is no external segment database here, so detection is driven by the
/// chapter markers already parsed from the asset (`VPPlayerEngine.chapters`).
/// With no verified episode clock or no recognizable authored labels,
/// leave the choice to the viewer rather than guessing from elapsed time.
///
/// Two signals must agree before a segment is offered, because a title match
/// alone is not enough: a chapter called "Credits" three minutes into a film is
/// almost certainly a scene, not the end roll.
enum PlayerSkipMarkerPolicy {

    enum MarkerKind: Equatable, Sendable {
        case intro
        case recap
        case credits

        /// Button text. Named for what the viewer is skipping, not the marker.
        var actionTitle: String {
            switch self {
            case .intro: return "Skip Intro"
            case .recap: return "Skip Recap"
            case .credits: return "Skip Credits"
            }
        }

        var accessibilityHint: String {
            switch self {
            case .intro: return "Jumps past the opening titles."
            case .recap: return "Jumps past the previously-on recap."
            case .credits: return "Jumps past the closing credits."
            }
        }
    }

    struct Marker: Equatable, Sendable {
        let kind: MarkerKind
        let startTime: TimeInterval
        let endTime: TimeInterval
    }

    // MARK: - Title Matching

    // Match complete labels, not substrings. “Subtitles”, “Operation”,
    // “ED + Preview” and “After the Credits” all name possible content.
    private static let introLabels: Set<String> = [
        "intro", "intro sequence", "intro credits", "opening credits", "opening titles", "opening title",
        "main title", "main titles", "titles", "title sequence", "opening sequence",
        "opening theme", "opening theme song", "opening song", "op theme", "オープニング"
    ]
    private static let creditsLabels: Set<String> = [
        "end credits", "closing credits", "credits", "outro", "end title", "end titles",
        "closing titles", "final credits", "ending credits", "ending theme", "ending theme song",
        "ending song", "ed theme", "エンディング"
    ]

    /// An intro or recap must begin within this fraction of the runtime. Guards
    /// against a mid-film chapter that merely happens to be called "Intro".
    static let leadingWindowFraction: Double = 0.25

    /// Absolute cap on how late an intro or recap may begin, regardless of
    /// runtime. Without it the fraction alone allows an "Introduction" chapter
    /// 41 minutes into a long film to offer a skip over twelve minutes of the
    /// second act — the fraction is meant to exclude mid-film matches, and on a
    /// long runtime it stops doing that.
    static let leadingWindowMaximumSeconds: TimeInterval = 15 * 60

    /// Credits must begin after this fraction of the runtime.
    static let trailingWindowFraction: Double = 0.60

    /// Segments shorter than this are not worth a button — the press costs more
    /// than the wait.
    static let minimumSegmentDuration: TimeInterval = 5

    /// Longest opening or recap that may be offered as skippable.
    ///
    /// The leading window bounds where a segment may *start*, not how far the
    /// skip jumps. On a coarse chapter list — common on web rips and discs with
    /// only six or eight chapters — an "Opening Credits" chapter can run until
    /// the first scene break, so a single tap would jump the viewer minutes into
    /// the film. No real title sequence runs longer than this; anything that does
    /// is a chapter containing content.
    ///
    /// Deliberately not applied to credits: an end roll legitimately runs ten
    /// minutes, and skipping all of it is exactly what the viewer wants.
    static let maximumLeadingSegmentDuration: TimeInterval = 5 * 60

    /// Stop offering the skip this close to the segment's end, so the button does
    /// not vanish under a finger already moving toward it.
    static let trailingSuppressionWindow: TimeInterval = 1.5

    private static func normalizedTitle(_ title: String) -> String {
        let folded = title.folding(options: .widthInsensitive, locale: nil).lowercased()
        var words = folded.split { !$0.isLetter && !$0.isNumber }[...]
        // Chapter ordinals are decoration, not part of the label.
        if words.first == "chapter", words.count > 1, words.dropFirst().first?.allSatisfy(\.isNumber) == true {
            words = words.dropFirst(2)
        } else if let number = words.first, number.allSatisfy(\.isNumber) {
            words = words.dropFirst()
        }
        return words.joined(separator: " ")
    }

    private static func isTheme(_ label: String, code: String) -> Bool {
        guard label.hasPrefix(code) else { return false }
        let suffix = label.dropFirst(code.count)
        if suffix.isEmpty { return true }
        let number = suffix.first == " " ? suffix.dropFirst() : suffix
        return (1...2).contains(number.count) && number.allSatisfy(\.isNumber)
            && (Int(number) ?? 0) > 0
    }

    /// An opening must be early both proportionally *and* in absolute terms.
    static func isWithinLeadingWindow(startTime: TimeInterval, position: Double) -> Bool {
        position <= leadingWindowFraction && startTime <= leadingWindowMaximumSeconds
    }

    /// Classifies a chapter title, honoring the positional window for each kind.
    ///
    /// - Parameters:
    ///   - title: The chapter's title.
    ///   - startTime: Where the chapter begins.
    ///   - duration: Total runtime; a non-positive value disables detection,
    ///     since the positional check cannot be evaluated.
    static func kind(
        forTitle title: String,
        startTime: TimeInterval,
        duration: TimeInterval
    ) -> MarkerKind? {
        guard duration.isFinite, duration > 0,
              startTime.isFinite, startTime >= 0, startTime < duration else { return nil }
        let position = startTime / duration
        let leading = isWithinLeadingWindow(startTime: startTime, position: position)
        guard leading || position >= trailingWindowFraction else { return nil }
        let label = normalizedTitle(title)
        if leading {
            if label == "recap" || label == "previously" || label == "previously on"
                || label.hasPrefix("previously on ") { return .recap }
            return introLabels.contains(label) || isTheme(label, code: "op") ? .intro : nil
        }
        return creditsLabels.contains(label) || isTheme(label, code: "ed") ? .credits : nil
    }

    typealias Chapter = (title: String, startTime: TimeInterval, endTime: TimeInterval)

    struct Index: Equatable {
        var markers: [Marker] = []
        var credits: [Range<TimeInterval>] = []
    }

    static func markers(chapters: [Chapter], duration: TimeInterval) -> [Marker] {
        index(chapters: chapters, duration: duration).markers
    }

    /// Classify on the episode clock, but publish exact source timestamps for
    /// all engines. A following scene always wins over an overlapping end.
    static func index(chapters: [Chapter], duration: TimeInterval,
                      episode: Range<TimeInterval>? = nil) -> Index {
        guard duration.isFinite, duration > 0 else { return Index() }
        let interval = episode ?? 0..<duration
        guard interval.lowerBound >= 0, interval.upperBound <= duration, !interval.isEmpty else { return Index() }
        let runtime = interval.upperBound - interval.lowerBound
        let ordered = chapters.filter { interval.contains($0.startTime) }.sorted { $0.startTime < $1.startTime }
        var result = Index()
        for (i, chapter) in ordered.enumerated() {
            let start = chapter.startTime
            let next = i + 1 < ordered.count ? ordered[i + 1].startTime : interval.upperBound
            // Conflicting starts don't establish which segment would be skipped.
            guard next > start, i == 0 || ordered[i - 1].startTime != start,
                  chapter.endTime.isFinite, chapter.endTime > start,
                  let kind = kind(forTitle: chapter.title, startTime: start - interval.lowerBound,
                                  duration: runtime) else { continue }
            let end = min(next, chapter.endTime)
            let length = end - start
            if chapter.endTime > interval.upperBound, end == interval.upperBound, end < duration { continue }
            guard length >= minimumSegmentDuration,
                  kind == .credits || length <= maximumLeadingSegmentDuration else { continue }
            // Credits can be evidence for an explicit Next even when there
            // is no legal skip target before the following episode.
            if kind == .credits { result.credits.append(start..<end) }
            if end == interval.upperBound && end < duration { continue }
            result.markers.append(Marker(kind: kind, startTime: start, endTime: end))
        }
        return result
    }

    /// Whether the player is in a state where a skip may be offered at all.
    ///
    /// Chapters can hydrate while the player is still preparing, so a resume
    /// position inside the opening titles would otherwise float a Skip Intro
    /// button over the "Preparing Playback" spinner. On `.failed` the seek behind
    /// the button would be meaningless, and the failure overlay owns the screen.
    /// `.buffering` deliberately still offers it: that is mid-playback, and
    /// skipping is a reasonable response to a stall inside a long credits roll.
    static func offersSkip(
        playbackState: PlayerPlaybackState,
        hasPlayedOnce: Bool,
        isControlsLocked: Bool
    ) -> Bool {
        guard !isControlsLocked else { return false }
        switch playbackState {
        case .playing:
            return true
        case .buffering:
            // Only a *mid-playback* stall. Allowing `.buffering` outright was
            // wrong: the startup overlay renders while `!hasPlayedOnce`, so
            // buffering before the first frame floated the Skip button on top of
            // the "Preparing Playback" spinner — the very case this gate exists
            // to prevent.
            return hasPlayedOnce
        case .preparing, .failed:
            return false
        }
    }

    /// The marker to offer at the current playback position, if any.
    static func activeMarker(
        at time: TimeInterval,
        in markers: [Marker]
    ) -> Marker? {
        guard time.isFinite else { return nil }
        return markers.first { marker in
            time >= marker.startTime
                && time < (marker.endTime - trailingSuppressionWindow)
        }
    }

    /// Where a skip lands. Clamped inside the runtime so skipping the credits
    /// cannot run past the end and trip end-of-playback handling.
    static func skipTarget(for marker: Marker, duration: TimeInterval) -> TimeInterval {
        guard duration.isFinite, duration > 0 else { return marker.endTime }
        return max(0, min(duration, marker.endTime))
    }
}

/// A rendered action can outlive a source, a seek, or its authored segment.
/// Only jump while the exact segment that drew the action is still current.
struct PlayerChapterSkipRequest: Equatable, Sendable {
    let sourceRevision: UUID
    let marker: PlayerSkipMarkerPolicy.Marker

    func resolvedTime(sourceRevision: UUID, markers: [PlayerSkipMarkerPolicy.Marker],
                      currentTime: TimeInterval, duration: TimeInterval) -> TimeInterval? {
        guard self.sourceRevision == sourceRevision, PlayerTimelineReadout.hasUsableDuration(duration),
              PlayerSkipMarkerPolicy.activeMarker(at: currentTime, in: markers) == marker else { return nil }
        let target = PlayerSkipMarkerPolicy.skipTarget(for: marker, duration: duration)
        return target > currentTime ? target : nil
    }
}
