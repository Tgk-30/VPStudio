import SwiftUI

/// Bind to engine.picturePresentation in either the window or the room.
/// Custom changes the same magnification and pan as the held dock buttons.
struct PlayerZoomChoice: View {
    @Bindable var picture: PlayerPicturePresentation
    var ownsSource: () -> Bool = { true }
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let width: CGFloat = textSize.isAccessibilitySize ? 172 : 120
        VStack(alignment: .leading, spacing: VPSpace.snug) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: width), spacing: VPSpace.tight)], spacing: VPSpace.tight) {
                ForEach(PlayerPictureFraming.Mode.allCases, id: \.self) { mode in
                    let active = mode == picture.framing.mode
                    Button {
                        guard ownsSource(), mode != picture.framing.mode else { return }
                        picture.choose(PlayerPictureFraming(mode))
                    } label: {
                        Text(mode.rawValue)
                            .font(.callout.weight(.medium))
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget)
                    }
                    .buttonStyle(VPButtonStyle(kind: active ? .selected : .tertiary))
                    .accessibilityAddTraits(active ? .isSelected : [])
                    .accessibilityIdentifier("player.zoom.\(mode.rawValue)")
                }
            }
            if picture.framing.mode == .custom {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { magnification; pan }
                    VStack(alignment: .leading, spacing: 8) { magnification; pan }
                }
                .buttonRepeatBehavior(.enabled)
            }
        }
    }

    private var magnification: some View {
        HStack(spacing: VPSpace.tight) {
            step(.smaller, "minus", "Zoom out")
            Text("\(picture.framing.percent)%").monospacedDigit()
            step(.larger, "plus", "Zoom in")
        }
    }

    private var pan: some View {
        HStack(spacing: VPSpace.tight) {
            step(.left, "arrow.left", "Move picture left")
            step(.right, "arrow.right", "Move picture right")
            step(.up, "arrow.up", "Move picture up")
            step(.down, "arrow.down", "Move picture down")
        }
    }

    private func step(_ action: PlayerPictureFraming.Action, _ symbol: String, _ label: String) -> some View {
        Button {
            guard ownsSource(), picture.framing.mode == .custom else { return }
            picture.adjust(action)
        } label: {
            Image(systemName: symbol)
        }
        .buttonStyle(VPButtonStyle(kind: .icon))
        .accessibilityLabel(label)
        .disabled(!picture.canAdjust(action))
    }
}
