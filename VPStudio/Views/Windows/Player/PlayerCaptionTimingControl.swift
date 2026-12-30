import SwiftUI

struct PlayerCaptionTimingControl: View {
    let milliseconds: Int
    let onChange: (Int) -> Void
    @State private var showsPresets = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    reading
                    Spacer(minLength: 0)
                    resetButton
                }
                VStack(alignment: .leading, spacing: 8) {
                    reading
                    resetButton
                }
            }
            Slider(value: Binding(get: { Double(milliseconds) }, set: { onChange(Int($0.rounded())) }),
                in: Double(PlayerSubtitleSyncPolicy.minimumMilliseconds)...Double(PlayerSubtitleSyncPolicy.maximumMilliseconds), step: 100)
                .accessibilityLabel("Subtitle timing")
                .accessibilityHint("Adjusts captions up to ten seconds earlier or later without moving the movie.")
                .accessibilityValue(PlayerSubtitleSyncPolicy.accessibilityValue(milliseconds))
                .frame(minHeight: VPSpace.minTapTarget)
                .background { PlayerSliderEdge() }
            HStack(spacing: 8) {
                nudge("Later", delta: -100)
                nudge("Earlier", delta: 100)
            }
            Button {
                showsPresets.toggle()
            } label: {
                HStack(spacing: 8) {
                    Text("Timing Presets").font(.callout.weight(.medium))
                    Spacer(minLength: 0)
                    Image(systemName: showsPresets ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(showsPresets ? "Expanded" : "Collapsed")

            if showsPresets {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    ForEach([-10_000, -5_000, 5_000, 10_000], id: \.self) { value in
                        Button { onChange(value) } label: {
                            HStack(spacing: 6) {
                                Text("\(abs(value) / 1_000)s \(value < 0 ? "later" : "earlier")")
                                if milliseconds == value { Image(systemName: "checkmark").accessibilityHidden(true) }
                            }
                            .font(.caption.weight(.semibold))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 8)
                            .frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget)
                            .background(.white.opacity(milliseconds == value ? 0.18 : 0.09), in: RoundedRectangle(cornerRadius: VPRadius.chip, style: .continuous))
                            .contentShape(RoundedRectangle(cornerRadius: VPRadius.chip, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(PlayerSubtitleSyncPolicy.nudgeLabel(deltaMilliseconds: value))
                        .accessibilityAddTraits(milliseconds == value ? .isSelected : [])
                    }
                }
            }
        }
    }

    private var reading: some View {
        PlayerCaptionTimingReading(value: PlayerSubtitleSyncPolicy.formattedValue(milliseconds),
                                   effect: PlayerSubtitleSyncPolicy.describeEffect(milliseconds))
    }

    private var resetButton: some View {
        Button { onChange(0) } label: {
            // Not a Label: in this list one drew its symbol alone, off the middle of the plate.
            HStack(spacing: VPSpace.tight) {
                Image(systemName: "arrow.counterclockwise").accessibilityHidden(true)
                Text("Reset")
            }
            .font(.callout.weight(.medium))
            .fixedSize()
            .padding(.horizontal, 12)
            .frame(minHeight: VPSpace.minTapTarget)
            .background(.white.opacity(0.09), in: VPPillShape())
            .contentShape(VPPillShape())
        }
        .buttonStyle(.plain)
        .disabled(milliseconds == 0)
        .accessibilityHint("Sets the timing to zero.")
    }

    private func nudge(_ title: String, delta: Int) -> some View {
        Button { onChange(PlayerSubtitleSyncPolicy.adjusted(milliseconds, by: delta)) } label: {
            VStack(spacing: 2) {
                Text(title).font(.caption.weight(.semibold)).fixedSize()
                Text("0.1s").font(.caption2.monospacedDigit())
            }
            .frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget)
        }
        .buttonStyle(.bordered)
        .disabled(!PlayerSubtitleSyncPolicy.canAdjust(milliseconds, by: delta))
        .accessibilityLabel(PlayerSubtitleSyncPolicy.nudgeLabel(deltaMilliseconds: delta))
    }
}

/// The chosen shift, and what it does to the words on screen.
struct PlayerCaptionTimingReading: View {
    let value: String
    let effect: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value).font(.title3.weight(.semibold).monospacedDigit())
            Text(effect).font(.caption).foregroundStyle(VPColor.textSecondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The line around a slider on the player's near black pages. The system's own track stands at 1.1 to 1 there: only the knob
/// was to be seen, with nothing to move it along. Two points higher on each side than that track, so it shows whatever the
/// track is filled with.
struct PlayerSliderEdge: View {
    var body: some View {
        Capsule().strokeBorder(.white.opacity(0.45), lineWidth: 1.5)
            .frame(height: 30)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct PlayerIndexedCaptionTimingFeedback: View {
    let state: IndexedSubtitleTimingLoadState
    let onRetry: (UUID) -> Void

    var body: some View {
        switch state {
        case .idle:
            EmptyView()
        case .loading:
            Label("Loading adjusted subtitles…", systemImage: "hourglass")
                .font(.callout)
                .foregroundStyle(VPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("player.captions.timing.loading")
        case .failed(let id):
            VStack(alignment: .leading, spacing: 8) {
                Text("Couldn’t load subtitles here. Your timing hasn’t changed.")
                    .font(.callout)
                    .foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button { onRetry(id) } label: {
                    Label("Retry Subtitles", systemImage: "arrow.clockwise")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .frame(minHeight: VPSpace.minTapTarget)
                        .background(.white.opacity(0.12), in: VPPillShape())
                        .contentShape(VPPillShape())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("player.captions.timing.retry")
                .accessibilityHint("Tries the adjusted subtitles again without moving the video.")
            }
        }
    }
}

struct PlayerExternalCaptionTimingControl: View {
    let trackName: String
    let milliseconds: Int
    let usesTitleDefault: Bool
    let canSaveTitleDefault: Bool
    var defaultSavePhase: PlayerSubtitleTitleDefaultSave.Phase = .idle
    /// A copy of the title's own embedded track: its timing is the title's
    /// delay, kept like VPStudio Player's, so there is no track scope to explain.
    var followsTitle = false
    let onChange: (Int) -> Void
    let onUseTitleDefault: () -> Void
    let onSaveTitleDefault: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(trackName)
                    .font(.body.weight(.semibold))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                if !followsTitle {
                    Text(usesTitleDefault ? "Using title default" : "Custom timing for this track")
                        .font(.caption).foregroundStyle(VPColor.textSecondary)
                }
            }
            PlayerCaptionTimingControl(milliseconds: milliseconds, onChange: onChange)
                .disabled(defaultSavePhase == .saving)
            if !followsTitle {
                Text("Changes apply to this track until you switch sources or close the video.")
                    .font(.caption).foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !usesTitleDefault && !followsTitle {
                VStack(alignment: .leading, spacing: 8) {
                    Button(action: onUseTitleDefault) {
                        Text("Use Title Default")
                            .frame(minHeight: VPSpace.minTapTarget)
                    }
                    .accessibilityIdentifier("player.captions.timing.useTitleDefault")
                    if canSaveTitleDefault {
                        Button(action: onSaveTitleDefault) {
                            Text("Save as Title Default")
                                .frame(minHeight: VPSpace.minTapTarget)
                        }
                        .accessibilityHint("Applies this timing to other tracks without a custom adjustment.")
                        .accessibilityIdentifier("player.captions.timing.saveTitleDefault")
                    }
                }
                .buttonStyle(.bordered)
                .disabled(defaultSavePhase == .saving)
            }
            PlayerSubtitleTitleDefaultFeedback(phase: defaultSavePhase, canRetry: !usesTitleDefault && canSaveTitleDefault)
        }
    }
}

struct PlayerSubtitleTitleDefaultFeedback: View {
    let phase: PlayerSubtitleTitleDefaultSave.Phase
    let canRetry: Bool

    var body: some View {
        switch phase {
        case .idle:
            EmptyView()
        case .saving:
            Label("Saving subtitle timing…", systemImage: "hourglass")
                .font(.callout)
                .foregroundStyle(VPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("player.captions.timing.savingTitleDefault")
        case .failed:
            if canRetry {
                Label("Couldn’t save the title default. Your track adjustment is still active. Try saving again.",
                      systemImage: "exclamationmark.circle")
                    .font(.callout)
                    .foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("player.captions.timing.failedTitleDefault")
            }
        }
    }
}
