#if os(visionOS)
import SwiftUI

struct PlayerPictureAdjustmentControls: View {
    let session: VPPlaybackSession?

    var body: some View {
        let source = session?.pictureAdjustmentSource ?? .system
        VStack(alignment: .leading, spacing: 10) {
            Text("Picture adjustments").font(.headline)
            if let reason = source.reason {
                Text(reason).font(.footnote).foregroundStyle(.secondary)
            } else if let session {
                PlayerPictureSliders(levels: session.pictureAdjustments.levels) { value in
                    session.pictureAdjustments.apply(value, source: session.pictureAdjustmentSource, in: session.frameEffects)
                }
            }
            if let session {
                if let notice = session.pictureAdjustments.notice { Text(notice).font(.footnote) }
                if source.reason != nil, !session.pictureAdjustments.levels.isNeutral {
                    Button { session.pictureAdjustments.reset(in: session.frameEffects) } label: {
                        Text("Reset picture").frame(minWidth: 60, minHeight: 60)
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct PlayerPictureSliders: View {
    let levels: PlayerPictureLevels
    let change: (PlayerPictureLevels) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            slider("Brightness", key: \.brightness, range: -0.3...0.3)
            slider("Contrast", key: \.contrast, range: 0.5...1.5)
            slider("Saturation", key: \.saturation, range: 0...2)
            Button { change(PlayerPictureLevels()) } label: {
                Text("Reset picture").frame(minWidth: 60, minHeight: 60)
            }
            .disabled(levels.isNeutral)
            Text("Applies in the window and rooms, before estimated depth. Resets with each new title.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func slider(_ title: String, key: WritableKeyPath<PlayerPictureLevels, Double>,
                        range: ClosedRange<Double>) -> some View {
        let value = levels[keyPath: key]
        let label = value.formatted(.percent.precision(.fractionLength(0)))
        return VStack(alignment: .leading, spacing: 0) {
            Text("\(title) · \(label)").monospacedDigit()
            Slider(value: Binding(get: { value }, set: { next in
                var updated = levels
                updated[keyPath: key] = min(range.upperBound, max(range.lowerBound, (next * 100).rounded() / 100))
                change(updated)
            }), in: range, step: 0.01)
            .frame(minHeight: 60)
            .accessibilityLabel(title)
            .accessibilityValue(label)
        }
    }
}
#endif
