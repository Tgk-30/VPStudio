import SwiftUI

/// The system's slider with a 60 pt target. The system draws and answers a band 32 pt high; a pinch
/// just above or below it did nothing. Here a sideways drag that starts in the rest of the 60 pt
/// moves the value by as much as the hand moves, as the system's own knob does.
struct VPTargetSlider: View {
    @Binding var value: Float
    let range: ClosedRange<Float>
    var step: Float = 1
    let label: String
    let valueText: String

    @State private var width: CGFloat = 0
    /// The value a drag began from. A drag that the page's scrolling takes over never ends for this
    /// view; gesture state is cleared then too, so the next drag starts from the value it finds.
    @GestureState private var start: Float?

    /// The value after a drag of `distance` along a slider `width` wide, on a whole step.
    static func value(from start: Float, distance: CGFloat, width: CGFloat, range: ClosedRange<Float>, step: Float) -> Float {
        guard width.isFinite, width > 0, distance.isFinite, start.isFinite else { return start }
        let moved = start + Float(distance / width) * (range.upperBound - range.lowerBound)
        let stepped = step > 0 ? range.lowerBound + ((moved - range.lowerBound) / step).rounded() * step : moved
        return min(max(stepped, range.lowerBound), range.upperBound)
    }

    var body: some View {
        Slider(value: $value, in: range, step: step)
            .frame(minHeight: VPSpace.minTapTarget)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .background {
                // Beside the page's own scrolling: an up or down drag is left to the page.
                Color.clear.contentShape(Rectangle())
                    .simultaneousGesture(DragGesture(minimumDistance: 8)
                        .updating($start) { drag, start, _ in
                            if start == nil, abs(drag.translation.width) > abs(drag.translation.height) { start = value }
                        }
                        .onChanged { drag in
                            guard let start else { return }
                            let next = Self.value(from: start, distance: drag.translation.width, width: width, range: range, step: step)
                            if next != value { value = next }
                        })
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityValue(valueText)
            .accessibilityAdjustableAction { direction in
                value = min(max(value + (direction == .increment ? step : -step), range.lowerBound), range.upperBound)
            }
    }
}
