import SwiftUI

enum PillPickerAnimationPolicy {
    static let springResponse: Double = 0.35
    static let springDamping: Double = 0.82
    /// Visual height only. The button reserves the full interaction target.
    static let pillHeight: CGFloat = 44
    static let horizontalPadding: CGFloat = 16
    /// The bar's padding around its 60 pt targets.
    static let barInset: CGFloat = 4
    /// The selected pill's corner for the corner look, and the bar's: the pill's plus the gap
    /// between the pill and the bar's edge, so the two are concentric.
    static func pillRadius(corners: VPInterfaceCorners) -> CGFloat { VPRadius.pill(pillHeight, corners: corners) }
    static func barRadius(corners: VPInterfaceCorners) -> CGFloat {
        VPRadius.outer(pillRadius(corners: corners), gap: barInset + (VPSpace.minTapTarget - pillHeight) / 2)
    }
}

/// A glass-morphism segmented picker with a sliding indicator.
///
/// Generic over any `Hashable & CustomStringConvertible` selection type.
/// Uses `matchedGeometryEffect` for a smooth animated pill indicator.
struct GlassPillPicker<SelectionType: Hashable & CustomStringConvertible>: View {
    let options: [SelectionType]
    @Binding var selection: SelectionType
    var label: (SelectionType) -> String = { $0.description }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Namespace private var pillNamespace

    var body: some View {
        let bar = VPPillShape(radius: PillPickerAnimationPolicy.barRadius(corners: VPAppearanceStore.shared.preferences.corners))
        HStack(spacing: 0) {
            ForEach(options, id: \.self) { option in
                pillButton(for: option)
            }
        }
        .padding(PillPickerAnimationPolicy.barInset)
        .background(.regularMaterial, in: bar)
        .overlay {
            bar
                .strokeBorder(
                    LinearGradient(
                        colors: [VPColor.specularBright, VPColor.specularDim],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.07), radius: 24, y: 0)
        .shadow(color: .black.opacity(0.13), radius: 8, y: 4)
    }

    private func pillButton(for option: SelectionType) -> some View {
        let isSelected = selection == option
        return Button {
            withAnimation(reduceMotion ? nil : .spring(
                response: PillPickerAnimationPolicy.springResponse,
                dampingFraction: PillPickerAnimationPolicy.springDamping
            )) {
                selection = option
            }
        } label: {
            Text(label(option))
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .frame(height: PillPickerAnimationPolicy.pillHeight)
                .padding(.horizontal, PillPickerAnimationPolicy.horizontalPadding)
                .background {
                    if isSelected {
                        selectionIndicator
                            .matchedGeometryEffect(id: "pillIndicator", in: pillNamespace)
                    }
                }
                .frame(minWidth: VPSpace.minTapTarget, minHeight: VPSpace.minTapTarget)
                .contentShape(Rectangle())
                .foregroundStyle(
                    isSelected ? VPNavForeground.selected : VPNavForeground.unselected
                )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        #if os(visionOS)
        .hoverEffect(.highlight)
        #endif
    }

    /// The selected-segment affordance. Mirrors the canonical nav selection idiom
    /// (`VPNavSelectionBackground`): a refined glass pill + restrained inner accent tint + neutral
    /// specular hairline. Rendered inline (rather than via `vpNavItemSelection`) so the
    /// `matchedGeometryEffect` slide is preserved.
    private var selectionIndicator: some View {
        // 44 pt tall, so the pill's own proportion gives `pillRadius`.
        let pill = VPPillShape()
        return ZStack {
            // Subtle glass fill (not opaque) — keeps the substrate reading through.
            if reduceTransparency {
                pill.fill(VPColor.contentPlane)
            } else {
                pill.fill(.regularMaterial)
                pill.fill(VPColor.glassTintRaised)
            }
            pill.fill(VPColor.accent.opacity(VPNavSelectionStyle.accentTintOpacity))
            pill.strokeBorder(
                LinearGradient(
                    colors: [VPColor.specularBright, VPColor.specularDim],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: VPNavSelectionStyle.hairlineWidth
            )
        }
    }
}
