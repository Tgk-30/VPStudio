import AVFoundation
import Foundation

/// The source clock and duration remain intact. Only an independently
/// identified following episode gives AVPlayer a shorter forward endpoint.
struct PlayerNativeEpisodeBoundary: Equatable {
    let interval: Range<TimeInterval>
    private let endTime: CMTime

    init?(coordinate: EpisodePlaybackCoordinate, fileName: String,
          chapters: [VPPlayerEngine.ChapterInfo], duration: TimeInterval) {
        guard let range = Self.verifiedInterval(coordinate: coordinate, fileName: fileName,
            chapters: chapters, duration: duration) else { return nil }
        let clock = AVPlayerSeekRequest.mediaTime(for: range.upperBound)
        guard clock.isNumeric else { return nil }
        interval = range
        endTime = clock
    }

    static func verifiedInterval(coordinate: EpisodePlaybackCoordinate, fileName: String,
                                 chapters: [VPPlayerEngine.ChapterInfo], duration: TimeInterval) -> Range<TimeInterval>? {
        guard let bounds = PlayerEpisodeChapterBounds.resolve(coordinate: coordinate, fileName: fileName,
            chapters: chapters, duration: duration), let end = bounds.followingStart else { return nil }
        let start: TimeInterval
        if let authoredStart = bounds.start {
            start = authoredStart
        } else {
            guard EpisodeTokenMatcher.combinedEpisodePlacement(in: fileName,
                for: .init(season: coordinate.season, episode: coordinate.episode))?.first == coordinate.episode
            else { return nil }
            start = 0
        }
        guard end > start, end < duration else { return nil }
        return start..<end
    }

    func configure(_ item: AVPlayerItem, forPosition position: TimeInterval) {
        let endpoint = interval.contains(position) ? endTime : .invalid
        if item.forwardPlaybackEndTime != endpoint { item.forwardPlaybackEndTime = endpoint }
    }

    func isInstalled(on item: AVPlayerItem) -> Bool {
        item.forwardPlaybackEndTime == endTime
    }

    func completedEndpoint(reported time: TimeInterval) -> TimeInterval? {
        // HLS can report a small terminal clock offset despite withholding
        // the following picture. This is only called for a real end event.
        abs(time - interval.upperBound) <= 0.01 ? interval.upperBound : nil
    }
}

/// Capture the ending item's clock before main-queue delivery. A later Replay
/// or backward seek must not be completed by this older notification.
struct PlayerAVPlaybackEndEvent {
    let item: AVPlayerItem
    let stoppedAt: TimeInterval
    let forwardEndpoint: TimeInterval?

    init(item: AVPlayerItem, stoppedAt: TimeInterval, forwardEndpoint: TimeInterval? = nil) {
        self.item = item
        self.stoppedAt = stoppedAt
        self.forwardEndpoint = forwardEndpoint
    }

    static func hasRewound(completedAt: TimeInterval?, currentTime: TimeInterval) -> Bool {
        guard let completedAt, completedAt.isFinite, completedAt >= 0,
              currentTime.isFinite, currentTime >= 0 else { return false }
        return currentTime + 0.000_001 < completedAt
    }

    func shouldApply(
        to currentItem: AVPlayerItem?,
        currentTime: TimeInterval,
        playbackIsPaused: Bool,
        hasStarted: Bool,
        acceptsCallbacks: Bool
    ) -> Bool {
        let configured = item.forwardPlaybackEndTime
        let activeEndpoint = configured.isNumeric ? configured.seconds : nil
        return acceptsCallbacks && hasStarted && playbackIsPaused && currentItem === item && forwardEndpoint == activeEndpoint
            && stoppedAt.isFinite && stoppedAt >= 0 && currentTime.isFinite && currentTime >= 0
            && currentTime + 0.000_001 >= stoppedAt
    }
}

extension PlayerAVPlaybackEndEvent {
    init?(notification: Notification) {
        guard notification.name == AVPlayerItem.didPlayToEndTimeNotification,
              let item = notification.object as? AVPlayerItem else { return nil }
        let configured = item.forwardPlaybackEndTime
        self.init(item: item, stoppedAt: item.currentTime().seconds,
                  forwardEndpoint: configured.isNumeric ? configured.seconds : nil)
    }
}
