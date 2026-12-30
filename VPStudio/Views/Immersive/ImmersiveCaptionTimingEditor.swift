#if os(visionOS)
import SwiftUI

/// Adjust the caption clock without scrubbing the picture. Deliberate
/// buttons avoid precision slider input in a floating room attachment.
struct ImmersiveCaptionTimingEditor: View {
    let timing: ImmersiveTrackPicker.CaptionTiming
    let onEdit: (ImmersiveTrackPicker.TimingEdit) -> Void

    var body: some View {
        PlayerCaptionMatchTools(access: timing.match) { mark in
            VStack(spacing: 10) {
                mark
                manualControls
            }
        }
        .id(timing.match?.selection.revision)
        .id(timing.match?.menuID)
    }

    private var manualControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(timing.trackName)
                    .font(.callout.weight(.semibold))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Text(PlayerSubtitleSyncPolicy.describeEffect(timing.milliseconds))
                    .font(.headline.monospacedDigit())
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("player.immersive.captions.timing.value")
                Text(scopeDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            PlayerIndexedCaptionTimingFeedback(state: timing.indexedLoadState) { id in
                onEdit(.retryIndexed(id))
            }
            HStack(alignment: .top, spacing: 8) {
                VStack(spacing: 6) { nudge(-100); nudge(-1_000) }
                VStack(spacing: 6) { nudge(100); nudge(1_000) }
            }
            action("Reset to Zero", .reset)
                .disabled(timing.milliseconds == 0)
                .accessibilityHint("Sets the caption adjustment to zero, without moving the video")
            if case .track(false, let canSave) = timing.scope {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { titleActions(canSave) }
                        .fixedSize(horizontal: true, vertical: false)
                    VStack(spacing: 6) { titleActions(canSave) }
                }
            }
            PlayerSubtitleTitleDefaultFeedback(phase: timing.defaultSavePhase, canRetry: canRetryDefaultSave)
        }
    }

    private var canRetryDefaultSave: Bool {
        if case .track(false, true) = timing.scope { return true }
        return false
    }

    private var scopeDescription: LocalizedStringKey {
        switch timing.scope {
        case .title: "Adjusts subtitle timing for this title."
        case .track(true, _): "Using title default. Changes apply to this track."
        case .track(false, _): "Custom timing for this track until you change sources or close."
        }
    }

    @ViewBuilder
    private func titleActions(_ canSave: Bool) -> some View {
        action("Use Title Default", .useTitleDefault)
        if canSave {
            action("Save as Title Default", .saveTitleDefault)
        }
    }

    private func nudge(_ delta: Int) -> some View {
        let title = delta > 0
            ? (delta == 100 ? "0.1s Earlier" : "1s Earlier")
            : (delta == -100 ? "0.1s Later" : "1s Later")
        return action(LocalizedStringKey(title), .nudge(delta))
            .disabled(!PlayerSubtitleSyncPolicy.canAdjust(timing.milliseconds, by: delta))
            .accessibilityLabel(PlayerSubtitleSyncPolicy.nudgeLabel(deltaMilliseconds: delta))
    }

    private func action(_ title: LocalizedStringKey, _ edit: ImmersiveTrackPicker.TimingEdit) -> some View {
        Button { onEdit(edit) } label: {
            Text(title)
                .font(.callout.weight(.semibold))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, minHeight: ImmersiveControlsPolicy.controlButtonDiameter)
                .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .disabled(timing.defaultSavePhase == .saving)
    }
}
#endif
