import SwiftUI

/// The face of a button in a title bar, a sheet's bar or a panel's title row: drawn 44 pt, pressed
/// at 60 (the eyes' target). Drawn by the app because the system's bar button is 44 pt all round and
/// a circle whatever the corner preference says.
struct VPBarButtonFace: ViewModifier {
    static let drawn: CGFloat = 44
    /// How far the target reaches past the drawing on each side.
    static let overhang = (VPSpace.minTapTarget - drawn) / 2

    /// White on its own dark material, over artwork or the dark bar.
    var onArtwork = false
    /// A word instead of a symbol.
    var isText = false
    var corners = VPAppearanceStore.shared.preferences.corners
    /// Where the drawing sits in its target. First or last in a bar, at the target's outer edge, so that
    /// it lines up with the page's own margin.
    var side: HorizontalAlignment = .center
    @Environment(\.layoutDirection) private var direction

    private var shape: VPPillShape { VPPillShape(corners: corners) }

    func body(content: Content) -> some View {
        content
            .font(.body.weight(.semibold))
            .lineLimit(1)
            // As the system caps its own bar buttons: a bar has one row, the title keeps its place.
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .foregroundStyle(onArtwork ? .white : VPColor.textPrimary)
            .padding(.horizontal, isText ? VPSpace.normal : 0)
            .frame(minWidth: Self.drawn, minHeight: Self.drawn)
            .background {
                if onArtwork {
                    shape.fill(.regularMaterial)
                        .overlay { shape.fill(.black.opacity(0.28)) }
                        .overlay { shape.strokeBorder(.white.opacity(0.14), lineWidth: 0.8) }
                        .environment(\.colorScheme, .dark)
                } else {
                    shape.fill(VPColor.neutral.opacity(0.10))
                }
            }
            .frame(minWidth: VPSpace.minTapTarget, minHeight: VPSpace.minTapTarget, alignment: Alignment(horizontal: side, vertical: .center))
            .contentShape(Rectangle())
            #if os(visionOS)
            .contentShape(.hoverEffect, VPBarButtonHoverArea(shape: shape, side: side, direction: direction))
            #endif
    }
}

/// Where the eyes' highlight falls: on the drawn face, inside its larger target. It turns itself around for
/// right to left and says so, because SwiftUI would otherwise mirror a shape of the app's own a second time.
struct VPBarButtonHoverArea: Shape {
    var shape: VPPillShape
    var side: HorizontalAlignment
    var direction: LayoutDirection
    var layoutDirectionBehavior: LayoutDirectionBehavior { .fixed }

    func path(in rect: CGRect) -> Path {
        let over = VPBarButtonFace.overhang, outward = side == .leading ? -over : side == .trailing ? over : 0
        return shape.inset(by: over).path(in: rect).offsetBy(dx: direction == .rightToLeft ? -outward : outward, dy: 0)
    }
}

/// `VPBarButtonFace` for any button or menu in a bar.
struct VPBarButtonStyle: ButtonStyle {
    var isText = false
    /// Lays the button out at its drawn 44 pt and lets the target reach over the space around it,
    /// where a taller row would take height from the rows below.
    var overlapsRow = false

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, isText: isText, overlapsRow: overlapsRow)
    }

    private struct Face: View {
        let configuration: Configuration
        let isText: Bool
        let overlapsRow: Bool
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            Group {
                if isText { configuration.label } else { configuration.label.labelStyle(.iconOnly) }
            }
            .modifier(VPBarButtonFace(isText: isText))
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
            #if os(visionOS)
            .hoverEffect(.highlight, isEnabled: isEnabled)
            #endif
            .padding(overlapsRow ? -VPBarButtonFace.overhang : 0)
        }
    }
}
