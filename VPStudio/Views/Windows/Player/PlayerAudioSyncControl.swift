import SwiftUI

struct PlayerAudioSyncControl: View {
    let milliseconds: Int
    let onChange: (Int) -> Void
    @Environment(\.isEnabled) private var isEnabled
    @State private var sliderEdit = PlayerAudioTimingSliderEdit()

    private var displayedMilliseconds: Int { sliderEdit.preview ?? milliseconds }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(PlayerSubtitleSyncPolicy.formattedValue(displayedMilliseconds)).font(.headline.monospacedDigit())
                Spacer(minLength: 8)
                Button("Reset") { apply(0) }.disabled(milliseconds == 0)
                    .frame(minHeight: VPSpace.minTapTarget)
            }
            Text(sliderEdit.preview == nil ? PlayerAudioSyncPolicy.effect(milliseconds) : "Release to apply")
                .font(.caption).foregroundStyle(.secondary)
            Slider(value: Binding(get: { Double(displayedMilliseconds) }, set: { value in
                if isEnabled, let adjustment = sliderEdit.setValue(value, applied: milliseconds) {
                    onChange(adjustment)
                }
            }), in: -10_000...10_000, step: 100, onEditingChanged: { editing in
                guard isEnabled else { return }
                if editing {
                    sliderEdit.begin(at: milliseconds)
                } else if let adjustment = sliderEdit.end(at: milliseconds) {
                    onChange(adjustment)
                }
            })
            .accessibilityLabel("Audio timing")
            .accessibilityValue(sliderEdit.preview.map {
                "Proposed offset \(PlayerSubtitleSyncPolicy.formattedValue($0)). Release to apply."
            } ?? PlayerAudioSyncPolicy.effect(milliseconds))
            .frame(minHeight: VPSpace.minTapTarget)
            HStack(spacing: 8) {
                nudge("Earlier", delta: -100)
                nudge("Later", delta: 100)
            }
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                ForEach([-10_000, -5_000, 5_000, 10_000], id: \.self) { value in
                    Button { apply(value) } label: {
                        HStack(spacing: 6) {
                            Text("\(abs(value) / 1_000)s \(value < 0 ? "earlier" : "later")")
                            if milliseconds == value { Image(systemName: "checkmark") }
                        }
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget)
                    }
                    .buttonStyle(.bordered).tint(milliseconds == value ? .accentColor : .secondary)
                    .accessibilityAddTraits(milliseconds == value ? .isSelected : [])
                }
            }
            Text("Sound may pause briefly while timing catches up. The movie stays in place.")
                .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .onChange(of: milliseconds) { _, _ in sliderEdit.interrupt() }
        .onChange(of: isEnabled) { _, enabled in
            if enabled {
                sliderEdit = PlayerAudioTimingSliderEdit()
            } else {
                sliderEdit.interrupt()
            }
        }
        .onDisappear { sliderEdit.interrupt() }
    }

    private func apply(_ value: Int) {
        sliderEdit.interrupt()
        if value != milliseconds { onChange(value) }
    }

    private func nudge(_ title: String, delta: Int) -> some View {
        Button { apply(PlayerAudioSyncPolicy.adjusted(milliseconds, by: delta)) } label: {
            VStack(spacing: 2) {
                Text(title).font(.caption.weight(.semibold)).fixedSize()
                Text("0.1s").font(.caption2.monospacedDigit())
            }.frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget)
        }
        .buttonStyle(.bordered)
        .accessibilityLabel("Audio 0.1 seconds \(title.lowercased())")
        .disabled(PlayerAudioSyncPolicy.adjusted(milliseconds, by: delta) == milliseconds)
    }
}
