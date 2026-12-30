import SwiftUI

struct PlayerPCMBoostControls: View {
    let session: VPPlaybackSession?

    var body: some View {
        let route = session?.boostRoute ?? .system
        VStack(alignment: .leading, spacing: 8) {
            Text("Volume boost").font(.headline)
            if let reason = route.reason {
                Text(reason).font(.footnote).foregroundStyle(.secondary)
                if let session, session.pcmBoost.level > 1 {
                    Button { session.pcmBoost.reset() } label: {
                        Text("Turn off boost").frame(minWidth: 60, minHeight: 60)
                    }
                }
            } else if let session, let track = session.audioTracks.first(where: { $0.id == session.selectedAudio }) {
                PlayerPCMBoostSlider(level: session.pcmBoost.level) { value in
                    guard session.audioTracks.contains(where: { $0 === track && $0.id == session.selectedAudio }) else { return }
                    session.pcmBoost.set(value, route: session.boostRoute)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct PlayerPCMBoostSlider: View {
    let level: Float
    let change: (Float) -> Void

    var body: some View {
        let label = level.formatted(.percent.precision(.fractionLength(0)))
        VStack(alignment: .leading, spacing: 4) {
            Text(level == 1 ? "Off · \(label)" : label).monospacedDigit()
            Slider(value: Binding(get: { level }, set: change), in: 1...2, step: 0.05)
                .frame(minHeight: 60)
                .accessibilityLabel("Volume boost")
                .accessibilityValue(label)
            Button { change(1) } label: {
                Text("Turn off boost").frame(minWidth: 60, minHeight: 60)
            }
            .disabled(level == 1)
            Text("Boost can flatten loud passages. It turns off when you change tracks or titles.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}
