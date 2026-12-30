import SwiftUI

enum PlayerPausedSeekFrameState: Equatable {
    case idle
    case waiting(TimeInterval)
    case failed(TimeInterval)

    var target: TimeInterval? {
        switch self {
        case .idle: nil
        case let .waiting(target), let .failed(target): target
        }
    }

    var offersRetry: Bool {
        if case .failed = self { return true }
        return false
    }
}

/// Display the same clock as the seek rail without changing the source
/// timestamp the two engines need for Retry.
struct PlayerPausedSeekStatusReadout: Equatable {
    let elapsed: TimeInterval
    let isEpisodeTime: Bool

    init?(sourceTarget: TimeInterval, timeline: PlayerEpisodeTimeline?) {
        guard sourceTarget.isFinite, sourceTarget >= 0, sourceTarget < Double(Int.max) else { return nil }
        if let timeline, let interval = timeline.episodeInterval,
           interval.contains(sourceTarget)
            || (sourceTarget == interval.upperBound && sourceTarget == timeline.sourceDuration) {
            elapsed = timeline.elapsed(at: sourceTarget)
            isEpisodeTime = true
        } else {
            elapsed = sourceTarget
            isEpisodeTime = false
        }
    }

    var timeLabel: String { elapsed.formattedDuration }
}

struct PlayerNativePausedSeekFeedback: Equatable {
    struct Scope: Equatable {
        let sourceRevision: UUID
        let playerID: ObjectIdentifier
        let itemID: ObjectIdentifier
    }

    let requestID: UUID
    let scope: Scope
    let target: TimeInterval
    private(set) var failed = false

    static func confirmedLanding(_ outcome: AVPlayerSeekRequest.Outcome, position: TimeInterval,
                                 target: TimeInterval) -> Bool {
        outcome == .completed && target.isFinite && target >= 0 && position.isFinite && position >= 0
            && abs(position - target) <= 0.05
    }

    func finished(_ outcome: AVPlayerSeekRequest.Outcome, position: TimeInterval, in scope: Scope?) -> Self? {
        guard self.scope == scope, outcome != .cancelled,
              !Self.confirmedLanding(outcome, position: position, target: target) else { return nil }
        var result = self
        result.failed = true
        return result
    }

    func state(in scope: Scope?) -> PlayerPausedSeekFrameState {
        guard self.scope == scope else { return .idle }
        return failed ? .failed(target) : .waiting(target)
    }

    func retryTarget(in scope: Scope?, currentRequest: Self?, isSeeking: Bool) -> TimeInterval? {
        guard !isSeeking, self == currentRequest, state(in: scope).offersRetry else { return nil }
        return target
    }
}

/// Anchor feedback below the measured title controls and above the dock.
/// A waiting seek must not turn the picture into an invisible tap target.
struct PlayerPausedSeekStatusOverlay: View {
    let state: PlayerPausedSeekFrameState
    let showsTopControls: Bool
    let topChromeHeight: CGFloat
    let captionBottomInset: CGFloat
    var episodeTimeline: PlayerEpisodeTimeline? = nil
    let onRetry: () -> Void

    static func topInset(showsTopControls: Bool, measuredHeight: CGFloat) -> CGFloat {
        guard showsTopControls else { return 18 }
        let measured = measuredHeight.isFinite && measuredHeight > 0 ? measuredHeight + 8 : 0
        return max(PlayerCinematicChromePolicy.topScrimHeight, measured)
    }

    var body: some View {
        PlayerPausedSeekStatusView(state: state, episodeTimeline: episodeTimeline, onRetry: onRetry)
            .padding(.horizontal, 20)
            .padding(.top, Self.topInset(showsTopControls: showsTopControls, measuredHeight: topChromeHeight))
            .padding(.bottom, captionBottomInset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            .allowsHitTesting(state.offersRetry)
    }
}

struct PlayerPausedSeekStatusView: View {
    @Environment(\.dynamicTypeSize) private var textSize
    let state: PlayerPausedSeekFrameState
    let episodeTimeline: PlayerEpisodeTimeline?
    let onRetry: () -> Void

    var body: some View {
        if let target = state.target,
           let readout = PlayerPausedSeekStatusReadout(sourceTarget: target, timeline: episodeTimeline) {
            Group {
                if state.offersRetry {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 12) {
                            status(readout).fixedSize(horizontal: true, vertical: false)
                            retry(readout).fixedSize(horizontal: true, vertical: false)
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            status(readout)
                            retry(readout)
                        }
                    }
                } else {
                    ViewThatFits(in: .horizontal) {
                        status(readout).fixedSize(horizontal: true, vertical: false)
                        status(readout)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, state.offersRetry ? 8 : 10)
            .background(.black.opacity(0.86), in: RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous)
                    .strokeBorder(.white.opacity(0.16), lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
            .frame(maxWidth: textSize.isAccessibilitySize ? 460 : 380, alignment: .trailing)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("player.seek.status")
        }
    }

    private func status(_ readout: PlayerPausedSeekStatusReadout) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Group {
                if state.offersRetry {
                    Image(systemName: "clock.badge.exclamationmark").foregroundStyle(.orange)
                } else {
                    ProgressView().controlSize(.small).tint(.white)
                }
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(state.offersRetry ? "Couldn’t seek to \(readout.timeLabel)" : "Seeking to \(readout.timeLabel)")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.white)
                if state.offersRetry {
                    Text("Playback is still paused.").font(.footnote).foregroundStyle(.white.opacity(0.82))
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func retry(_ readout: PlayerPausedSeekStatusReadout) -> some View {
        Button(action: onRetry) {
            Text("Retry Seek")
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: VPSpace.minTapTarget)
        }
        .buttonStyle(VPButtonStyle(kind: .primary))
        .accessibilityHint(readout.isEpisodeTime
            ? Text("Tries to show the frame at \(readout.timeLabel) in this episode without playing.")
            : Text("Tries to show the frame at \(readout.timeLabel) without playing."))
        .accessibilityIdentifier("player.seek.retry")
    }
}
