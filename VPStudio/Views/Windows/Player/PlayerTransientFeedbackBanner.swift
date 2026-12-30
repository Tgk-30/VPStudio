import SwiftUI

struct PlayerTransientFeedbackBanner: View {
    let message: String
    var onCancel: (() -> Void)?
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let layout = textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(spacing: 12))
        layout {
            HStack(alignment: .center, spacing: 12) {
                if onCancel != nil {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.85))
                        .accessibilityHidden(true)
                }
                Text(message)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    // With Cancel the words push it to the far edge; alone, the box is as wide as they are.
                    .frame(maxWidth: onCancel == nil ? nil : CGFloat.infinity, alignment: .leading)
            }
            if let onCancel {
                Button("Cancel", action: onCancel)
                    .buttonStyle(VPBarButtonStyle(isText: true))
                    .accessibilityLabel("Cancel expansion")
                    .accessibilityIdentifier("player.expansion.cancel")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.black.opacity(0.82), in: RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous)
                .strokeBorder(.white.opacity(0.16), lineWidth: 0.5)
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.22), radius: 12, y: 6)
        .frame(maxWidth: 520)
    }
}

struct PlayerSubtitleExpansionRecoveryBanner: View {
    let reason: PlayerSubtitleExpansionRecovery.Reason
    let onAction: () -> Void
    let onDismiss: () -> Void
    var onSubtitles: (() -> Void)? = nil
    var destination: PlayerSubtitleExpansionRecovery.Destination = .expanded

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(destination.title(for: reason))
                .font(.callout.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text(destination.detail(for: reason))
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.85))
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { actions }
                    .fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 8) { actions }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: 440, alignment: .leading)
        .background(.black.opacity(0.88), in: RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous)
                .strokeBorder(.white.opacity(0.16), lineWidth: 0.5)
                .allowsHitTesting(false)
        }
        .accessibilityIdentifier("player.expansion.subtitleRecovery")
    }

    @ViewBuilder private var actions: some View {
        Button(action: onAction) {
            Text(destination.actionTitle(for: reason))
                .font(.callout.weight(.semibold))
                .foregroundStyle(.black)
                .padding(.horizontal, 16)
                .frame(minHeight: 44)
                .background(.white, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        #if os(visionOS)
        .hoverEffect(.highlight)
        #endif
        .accessibilityIdentifier("player.expansion.subtitleRecovery.action")
        if let onSubtitles {
            Button("Subtitles", action: onSubtitles)
                .buttonStyle(.plain)
                .padding(8)
                .accessibilityIdentifier("player.expansion.subtitleRecovery.subtitles")
        }
        Button("Dismiss", action: onDismiss)
            .buttonStyle(.plain)
            .padding(8)
            .accessibilityLabel("Dismiss expansion message")
            .accessibilityIdentifier("player.expansion.subtitleRecovery.dismiss")
    }
}
