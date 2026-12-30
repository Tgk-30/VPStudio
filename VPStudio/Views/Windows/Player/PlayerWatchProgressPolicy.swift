import Foundation

/// Consume a start only once, before the next episode can replace its identity.
struct PlayerScrobbleSession {
    struct Stop: Equatable {
        let episodeID: String?
        let progress: Double
    }

    private var started = false
    private var episodeID: String?

    mutating func start(episodeID: String?) {
        self.episodeID = episodeID
        started = true
    }

    mutating func takeStop(for current: String?, advancingTo next: String? = nil,
                           at position: TimeInterval, duration: TimeInterval) -> Stop? {
        guard started, episodeID == current, next == nil || next != current else { return nil }
        started = false
        return Stop(episodeID: current, progress: PlayerViewPolicy.scrobbleProgressPercent(
            currentTime: position, duration: duration))
    }
}

/// The scrubber can preview a requested time immediately. A persisted
/// checkpoint cannot use that clock before the current decoder settles.
struct PlayerSeekCheckpoint {
    struct Request: Equatable, Sendable {
        let id: UUID
        let owner: PlaybackCheckpointIdentity
        let target: TimeInterval
        let retainedPosition: TimeInterval
    }

    private var pending: Request?
    private var awaitsRecoveryFrame = false
    private var requestedAt: TimeInterval = 0
    /// How long an unconfirmed skip stays the place a recovery resumes at. A
    /// skip that stalls fails within half a minute; an older one either
    /// played on (its confirmation can be missed) or was abandoned, and
    /// sending a much later recovery back to it would rewind the film.
    static let unreachedTargetLifetime: TimeInterval = 45

    mutating func begin(owner: PlaybackCheckpointIdentity?, from position: TimeInterval, to target: TimeInterval) -> Request? {
        guard let owner, position.isFinite, position >= 0, target.isFinite, target >= 0 else { return nil }
        let request = Request(id: UUID(), owner: owner, target: target, retainedPosition: heldPosition(for: owner) ?? position)
        pending = request
        awaitsRecoveryFrame = false
        requestedAt = ProcessInfo.processInfo.systemUptime
        return request
    }

    func heldPosition(for owner: PlaybackCheckpointIdentity?) -> TimeInterval? {
        guard let owner, pending?.owner == owner else { return nil }
        return pending?.retainedPosition
    }

    /// The time a seek asked for that the decoder hasn't confirmed yet. A
    /// recovery that starts meanwhile (a reconnect, a watchdog restart)
    /// resumes there: the viewer's skip must survive the failure it met,
    /// instead of landing back where the picture was before it.
    func unreachedTarget(for owner: PlaybackCheckpointIdentity?,
                         now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> TimeInterval? {
        guard let owner, pending?.owner == owner, now - requestedAt <= Self.unreachedTargetLifetime else { return nil }
        return pending?.target
    }

    /// How far a film had come when it ended. While a skip is open, the last
    /// position seen is the place before it and says nothing: the film came as
    /// far as the engine did, or to the place asked for if that is later.
    func placeAtEnd(stoppedAt: TimeInterval, lastSeen: TimeInterval, for owner: PlaybackCheckpointIdentity?,
                    now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> TimeInterval {
        let known = heldPosition(for: owner) == nil ? lastSeen : unreachedTarget(for: owner, now: now) ?? 0
        return stoppedAt.isFinite ? max(stoppedAt, known) : known
    }

    func needsPositionConfirmation(for owner: PlaybackCheckpointIdentity?) -> Bool {
        awaitsRecoveryFrame && heldPosition(for: owner) != nil
    }

    mutating func resolve(_ request: Request?, owner: PlaybackCheckpointIdentity?,
                          acknowledgedPosition: TimeInterval?, tolerance: TimeInterval) {
        guard let request, request == pending, request.owner == owner else { return }
        if let position = acknowledgedPosition, position.isFinite, position >= 0,
           abs(position - request.target) <= tolerance {
            reset()
        } else {
            // An interrupted or wrong-landing acknowledgement is not progress.
            // A later actual playing frame can give the clock authority again.
            awaitsRecoveryFrame = true
        }
    }

    mutating func confirmResumedPicture(owner: PlaybackCheckpointIdentity?) {
        guard awaitsRecoveryFrame, heldPosition(for: owner) != nil else { return }
        reset()
    }

    mutating func reset() {
        pending = nil
        awaitsRecoveryFrame = false
    }
}

/// Native HLS can publish its new clock before the paused renderer has
/// accepted that frame. Remember the owned playing or acknowledged time
/// independently of the UI clock, including before the jump is delivered.
@MainActor
final class PlayerNativePausedWatchClock {
    private var confirmed: (owner: PlaybackCheckpointIdentity, time: TimeInterval)?

    func record(_ time: TimeInterval, owner: PlaybackCheckpointIdentity) {
        guard time.isFinite, time >= 0 else { return }
        confirmed = (owner, time)
    }

    func time(for owner: PlaybackCheckpointIdentity, preparedStart: TimeInterval?) -> TimeInterval? {
        if confirmed?.owner == owner { return confirmed?.time }
        guard let preparedStart, preparedStart.isFinite, preparedStart >= 0 else { return nil }
        return preparedStart
    }

    static func agreesWithPausedCheckpoint(_ observedTime: TimeInterval, checkpoint: TimeInterval?) -> Bool {
        guard let checkpoint else { return true }
        return abs(observedTime - checkpoint) <= 0.05
    }
}

/// The filename identifies the episodes in a combined copy; only authored
/// chapter times can identify the portions of its timeline.
struct PlayerEpisodeChapterBounds: Equatable, Sendable {
    let coordinate: EpisodePlaybackCoordinate
    let chapter: VPPlayerEngine.ChapterInfo
    let hasEarlierEpisode: Bool
    let followingStart: TimeInterval?

    var start: TimeInterval? { hasEarlierEpisode ? chapter.startTime : nil }

    static func resolve(coordinate: EpisodePlaybackCoordinate, fileName: String,
                        chapters: [VPPlayerEngine.ChapterInfo], duration: TimeInterval) -> Self? {
        guard duration.isFinite, duration > 0,
              let placement = EpisodeTokenMatcher.combinedEpisodePlacement(in: fileName,
                  for: .init(season: coordinate.season, episode: coordinate.episode)) else { return nil }
        let named = chapters.compactMap { chapter -> (episode: Int, chapter: VPPlayerEngine.ChapterInfo)? in
            EpisodeTokenMatcher.authoredEpisodeHeader(chapter.title, season: coordinate.season)
                .map { ($0, chapter) }
        }
        func uniqueChapter(for episode: Int) -> VPPlayerEngine.ChapterInfo? {
            let matches = named.filter { $0.episode == episode }
            guard matches.count == 1, let match = matches.first?.chapter,
                  match.startTime.isFinite, match.startTime >= 0, match.startTime < duration,
                  match.endTime.isFinite, match.endTime > match.startTime else { return nil }
            return match
        }
        guard let selected = uniqueChapter(for: coordinate.episode) else { return nil }
        let hasEarlierEpisode = placement.first != coordinate.episode && uniqueChapter(for: placement.first).map {
            $0.id != selected.id && $0.endTime <= selected.startTime
        } == true
        // The selected chapter's end alone might just be an editorial marker.
        // Require a distinct, non-overlapping start for the next named episode.
        let following = placement.following.flatMap(uniqueChapter).flatMap { next -> TimeInterval? in
            guard next.id != selected.id, selected.endTime <= next.startTime else { return nil }
            return next.startTime
        }
        guard hasEarlierEpisode || following != nil else { return nil }
        return .init(coordinate: coordinate, chapter: selected, hasEarlierEpisode: hasEarlierEpisode, followingStart: following)
    }

    func contains(_ position: TimeInterval) -> Bool {
        PlayerWatchProgressPolicy.canSaveEpisodePosition(position, authoredStart: start, followingStart: followingStart)
    }
}

/// Fresh Play and Start Over have no source-clock position yet. Do not
/// reinterpret a deliberate handoff or infer times from episode numbering.
struct PlayerAuthoredEpisodeStart: Sendable {
    let coordinate: EpisodePlaybackCoordinate
    let fileName: String

    init?(position: TimeInterval?, coordinate: EpisodePlaybackCoordinate?, fileName: String) {
        guard position == nil, let coordinate,
              let placement = EpisodeTokenMatcher.combinedEpisodePlacement(in: fileName,
                  for: .init(season: coordinate.season, episode: coordinate.episode)),
              placement.first != coordinate.episode else { return nil }
        self.coordinate = coordinate
        self.fileName = fileName
    }

    func position(chapters: [VPPlayerEngine.ChapterInfo], duration: TimeInterval) -> TimeInterval? {
        PlayerEpisodeChapterBounds.resolve(coordinate: coordinate, fileName: fileName, chapters: chapters,
                                          duration: duration)?.start
    }
}

/// Only a saved bookmark is checked. A deliberate scrub, source handoff
/// or chapter action has its own source-clock intent.
struct PlayerEpisodeBookmarkCheck: Sendable {
    let position: TimeInterval
    let coordinate: EpisodePlaybackCoordinate
    let fileName: String

    init?(position: TimeInterval?, coordinate: EpisodePlaybackCoordinate?, fileName: String) {
        guard let position, position.isFinite, position > 0, let coordinate,
              EpisodeTokenMatcher.combinedEpisodePlacement(in: fileName,
                  for: .init(season: coordinate.season, episode: coordinate.episode)) != nil else { return nil }
        self.position = position
        self.coordinate = coordinate
        self.fileName = fileName
    }

    func mismatch(chapters: [VPPlayerEngine.ChapterInfo], duration: TimeInterval) -> PlayerSourcePositionMismatch? {
        guard let bounds = PlayerEpisodeChapterBounds.resolve(coordinate: coordinate,
            fileName: fileName, chapters: chapters, duration: duration), !bounds.contains(position) else { return nil }
        return .init(requested: position, duration: duration, authoredEpisodeStart: bounds.chapter.startTime)
    }
}

enum PlayerWatchProgressPolicy {
    static let completionThreshold = 0.9

    /// Only an accepted, adjacent advance can stand in for missing Up Next
    /// metadata. A random jump in the episode guide is not a successor hint.
    static func recordAdvance(_ history: inout WatchHistory, from current: EpisodePlaybackCoordinate?,
                              to selected: PlayerSessionRequest.NextEpisodeCandidate,
                              queued: PlayerSessionRequest.NextEpisodeCandidate?, inCredits: Bool)
        -> PlayerSessionRequest.NextEpisodeCandidate? {
        guard finishedByAdvancing(history, from: current, to: selected, inCredits: inCredits) else {
            return history.isCompleted ? queued : nil
        }
        history.isCompleted = true
        return queued ?? selected
    }

    /// Advancing out of the closing minutes is stronger evidence than
    /// stopping at the same point. Never infer a skipped season or a gap.
    static func finishedByAdvancing(_ history: WatchHistory, from current: EpisodePlaybackCoordinate?,
                                    to next: PlayerSessionRequest.NextEpisodeCandidate, inCredits: Bool) -> Bool {
        guard let current, current.season > 0, current.season == next.seasonNumber,
              current.episode > 0, next.episodeNumber > current.episode,
              next.episodeNumber - current.episode == 1, let id = history.episodeId, id != next.episodeId,
              EpisodePlaybackCoordinate(episodeID: id).map({ $0 == current }) ?? true,
              EpisodePlaybackCoordinate(episodeID: next.episodeId).map({
                  $0.season == next.seasonNumber && $0.episode == next.episodeNumber
              }) ?? true,
              history.hasFiniteNumericValues, history.viewingDuration > 0,
              let remaining = history.remainingSeconds(at: history.progress) else { return false }
        // Preserve an early stop even if the next item was opened to sample it.
        return inCredits || (history.viewedSeconds >= history.viewingDuration * 2 / 3 && remaining <= 360)
    }

    static func hasWatchedEpisode(position: TimeInterval, duration: TimeInterval,
                                  authoredStart: TimeInterval?, followingStart: TimeInterval?) -> Bool {
        let start = authoredStart ?? 0
        let end = followingStart ?? duration
        guard position.isFinite, start.isFinite, end.isFinite, end > start else { return false }
        return (position - start) / (end - start) >= completionThreshold
    }

    static func canSaveEpisodePosition(_ position: TimeInterval, authoredStart: TimeInterval?,
                                       followingStart: TimeInterval? = nil) -> Bool {
        if let authoredStart {
            guard authoredStart.isFinite, authoredStart >= 0, position.isFinite, position >= authoredStart
            else { return false }
        }
        if let followingStart {
            guard followingStart.isFinite, followingStart > (authoredStart ?? 0),
                  position.isFinite, position >= 0, position < followingStart else { return false }
        }
        return true
    }

    static func makeSnapshot(
        mediaId: String?,
        episodeId: String?,
        mediaTitle: String?,
        stream: StreamInfo,
        currentTime: TimeInterval,
        duration: TimeInterval,
        authoredEpisodeStart: TimeInterval? = nil,
        followingEpisodeStart: TimeInterval? = nil,
        lastFrameImagePath: String? = nil,
        watchedAt: Date = Date()
    ) -> WatchHistory? {
        guard let mediaId else { return nil }
        guard duration.isFinite, duration > 0 else { return nil }
        guard canSaveEpisodePosition(currentTime, authoredStart: authoredEpisodeStart, followingStart: followingEpisodeStart),
              authoredEpisodeStart.map({ $0 < duration }) ?? true,
              followingEpisodeStart.map({ $0 < duration }) ?? true else { return nil }
        let safeCurrentTime = currentTime.isFinite ? currentTime : 0
        let normalizedCurrentTime = min(max(0, safeCurrentTime), duration)
        let interval = if authoredEpisodeStart != nil || followingEpisodeStart != nil {
            (authoredEpisodeStart ?? 0)..<(followingEpisodeStart ?? duration)
        } else {
            nil as Range<TimeInterval>?
        }

        return WatchHistory(
            id: episodeId.map { "\(mediaId)-\($0)-progress" } ?? "\(mediaId)-progress",
            mediaId: mediaId,
            episodeId: episodeId,
            title: mediaTitle ?? stream.fileName,
            progress: normalizedCurrentTime,
            duration: duration,
            quality: stream.quality.rawValue,
            debridService: stream.debridService,
            streamURL: stream.streamURL.absoluteString,
            lastFrameImagePath: lastFrameImagePath,
            recoveryContextJSON: encodedRecoveryContext(stream.recoveryContext),
            downloadedCopyFingerprint: stream.localCheckpointFingerprint,
            watchedAt: watchedAt,
            // Keep the bookmark in source time; only the watched decision
            // uses the selected episode's authored portion of that source.
            isCompleted: hasWatchedEpisode(position: normalizedCurrentTime, duration: duration,
                authoredStart: authoredEpisodeStart, followingStart: followingEpisodeStart),
            episodeInterval: interval
        )
    }

    /// JSON-encodes the stream's recovery context so a Continue Watching tap can re-resolve
    /// the source via debrid without re-searching the indexer. Nil when unavailable.
    static func encodedRecoveryContext(_ context: StreamRecoveryContext?) -> String? {
        guard let context else { return nil }
        guard let data = try? JSONEncoder().encode(context) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
