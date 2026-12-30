#if os(visionOS)
import SwiftUI

/// Bind to engine.picturePresentation on the in-room bar. Each control
/// captures its room, so an old slider cannot edit the next room on release.
struct RoomScreenControls: View {
    @Bindable var picture: PlayerPicturePresentation

    var body: some View {
        let settings = picture.screen
        if let room = settings.room {
            VStack(alignment: .leading, spacing: 10) {
                slider("Size", \.size, room.kind.size, "%", room)
                slider("Distance", \.distance, room.kind.distance, "%", room)
                slider("Height", \.height, room.kind.height, "%", room)
                slider("Tilt", \.tilt, room.kind.tilt, "°", room)
                slider("Curve", \.curve, room.kind.curve, "°", room)
                Text(room.kind == .open
                     ? "Distance and height are relative to the original screen. Negative distance brings it closer."
                     : "The screen stays inside the wall. Reduce its size for more height adjustment.")
                    .foregroundStyle(.secondary).font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func slider(_ title: String, _ key: WritableKeyPath<RoomScreenAdjustment, Float>,
                        _ range: ClosedRange<Float>, _ suffix: String, _ room: RoomScreenPreferences.Room) -> some View {
        let settings = picture.screen
        let value = Binding(get: { settings.value[keyPath: key] }, set: { newValue in
            var change = settings.value
            change[keyPath: key] = newValue
            settings.apply(change, in: room)
        })
        let label = "\(Int(value.wrappedValue.rounded()))\(suffix)"
        return VStack(spacing: 0) {
            HStack {
                Text(title)
                Spacer()
                Text(label).monospacedDigit().foregroundStyle(.secondary)
            }
            .font(.callout)
            .accessibilityHidden(true)
            VPTargetSlider(value: value, range: range, label: title, valueText: label)
                .accessibilityIdentifier("room.screen.\(title.lowercased())")
        }
    }
}

/// The Screen page's own action, at the right of its header: back to the room's own placement.
struct RoomScreenReset: View {
    @Bindable var picture: PlayerPicturePresentation
    let room: RoomScreenPreferences.Room

    var body: some View {
        Button { picture.screen.apply(.authored, in: room) } label: {
            Text("Reset").frame(minWidth: VPSpace.minTapTarget, minHeight: VPSpace.minTapTarget)
        }
        .buttonStyle(VPButtonStyle(kind: .secondary))
        .disabled(picture.screen.value == .authored)
        .accessibilityIdentifier("room.screen.reset")
    }
}
#endif
