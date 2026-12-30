import SwiftUI

/// Freeze the actual departure on contact. Neither the preview nor the
/// decoder continuing to run during a drag should move this point.
struct PlayerScrubDeparture: Equatable {
    let owner: PlaybackCheckpointIdentity
    let sourceTime: TimeInterval
    private let interval: Range<TimeInterval>?

    init?(owner: PlaybackCheckpointIdentity?, sourceTime: TimeInterval, clock: PlayerEpisodeTimeline) {
        guard let owner, PlayerTimelineReadout.hasUsableDuration(clock.duration),
              sourceTime.isFinite, sourceTime >= 0, sourceTime < clock.sourceDuration,
              clock.containsChapter(at: sourceTime) else { return nil }
        self.owner = owner
        self.sourceTime = sourceTime
        interval = clock.episodeInterval
    }

    var elapsed: TimeInterval { sourceTime - (interval?.lowerBound ?? 0) }

    func belongs(to owner: PlaybackCheckpointIdentity?, clock: PlayerEpisodeTimeline) -> Bool {
        self.owner == owner && interval == clock.episodeInterval
            && PlayerTimelineReadout.hasUsableDuration(clock.duration) && sourceTime < clock.sourceDuration
    }

    func deltaLabel(to preview: TimeInterval) -> String? {
        guard preview.isFinite, preview >= 0, preview < Double(Int.max) else { return nil }
        // Match the two displayed clocks, even either side of a second boundary.
        let seconds = floor(preview) - floor(elapsed)
        guard seconds != 0 else { return nil }
        return (seconds < 0 ? "−" : "+") + abs(seconds).formattedDuration
    }

    func markerX(duration: TimeInterval, width: CGFloat, thumbX: CGFloat) -> CGFloat? {
        guard PlayerTimelineReadout.hasUsableDuration(duration), elapsed < duration,
              width.isFinite, width > 0, thumbX.isFinite else { return nil }
        let x = PlayerViewPolicy.progressBarMarkerX(percent: elapsed / duration, barWidth: width, markerWidth: 12)
        // Don't draw a second thumb inside the chapter snap ring.
        return abs(thumbX - x) >= 21 ? x : nil
    }
}

struct PlayerScrubReturn: Equatable {
    private let id = UUID()
    let departure: PlayerScrubDeparture
    private let destination: TimeInterval

    init?(from departure: PlayerScrubDeparture, to destination: TimeInterval,
          owner: PlaybackCheckpointIdentity?, clock: PlayerEpisodeTimeline) {
        guard departure.belongs(to: owner, clock: clock), destination.isFinite,
              destination >= 0, destination < clock.sourceDuration, clock.containsChapter(at: destination),
              abs(destination - departure.sourceTime) >= 30 else { return nil }
        self.departure = departure
        self.destination = destination
    }

    // Count media time, not wall time. Pausing to look at the new picture or
    // waiting for a range request shouldn't use up the chance to go back.
    func hasPassed(at time: TimeInterval) -> Bool { time >= destination + 30 }

    func target(ifCurrent current: Self?, owner: PlaybackCheckpointIdentity?,
                clock: PlayerEpisodeTimeline, position: TimeInterval) -> TimeInterval? {
        guard current == self, departure.belongs(to: owner, clock: clock),
              position.isFinite, position >= 0, position < clock.sourceDuration, clock.containsChapter(at: position),
              position >= destination - 2, !hasPassed(at: position),
              abs(position - departure.sourceTime) >= 2 else { return nil }
        return clock.seekTarget(at: departure.elapsed)
    }
}

#if os(visionOS)
struct PlayerScrubReturnButton: View {
    let request: PlayerScrubReturn
    let action: (PlayerScrubReturn) -> Void

    var body: some View {
        let time = request.departure.elapsed.formattedDuration
        Button { action(request) } label: {
            HStack(spacing: 8) {
                Image(systemName: "arrow.uturn.backward")
                Text("Return to \(time)").monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.callout.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(Color(white: 0.09).opacity(0.96), in: VPPillShape())
            .overlay { VPPillShape().strokeBorder(.white.opacity(0.24), lineWidth: 1) }
            .frame(minHeight: VPSpace.minTapTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.lift)
        .accessibilityLabel("Return to \(time)")
        .accessibilityHint("Undoes the last timeline jump.")
        .accessibilityIdentifier("player.dock.returnAfterScrub")
    }
}
#endif
