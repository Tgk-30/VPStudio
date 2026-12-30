import SwiftUI

extension PlayerChromeLayoutPolicy.DockPlan {
    /// Use an existing title row, never another row or part of the scrubber.
    func fitsNextInTitle(width: CGFloat, prefersNext: Bool, accessibility: Bool) -> Bool {
        guard prefersNext, !showsNextInRow, width.isFinite else { return false }
        // Keep space for the current episode, its guide, and the title insets.
        return width >= (accessibility ? 440 : 400)
    }
}

struct PlayerDockNextLabel: View {
    // A server lookup has no confirmed destination. Never infer episode + 1.
    let presentation: PlayerToolsNextEpisodePresentation?
    let showsLabels: Bool
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.vpLanguage) private var language

    private var symbol: String {
        if presentation?.resumes == true { return "play.circle" }
        return presentation?.symbol ?? "forward.end.fill"
    }

    var body: some View {
        let labeled = showsLabels && !typeSize.isAccessibilitySize
        VStack(spacing: 3) {
            Group {
                if labeled, let action = presentation?.dockAction {
                    Text(PlayerDockText.caption(action, language))
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: labeled ? 18 : 21, weight: .semibold))
                }
            }
            .frame(width: 52, height: labeled ? 24 : 32)
            if labeled {
                ViewThatFits(in: .horizontal) {
                    if let coordinate = presentation?.dockCoordinate {
                        Text(verbatim: coordinate).monospacedDigit().fixedSize()
                        // Fit long-running series before falling back to the
                        // generic action. Never clip just the trailing digits.
                        Text(verbatim: coordinate.replacingOccurrences(of: " ", with: ""))
                            .font(.system(size: 12, weight: .semibold).width(.condensed))
                            .fixedSize()
                    }
                    Text(PlayerDockText.caption("Next", language))
                }
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
                .frame(width: 54)
                .foregroundStyle(.white.opacity(0.88))
            }
        }
        .foregroundStyle(.white)
        .frame(width: VPSpace.minTapTarget, height: VPSpace.minTapTarget)
        .background {
            RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous)
                .fill(.white.opacity(0.12))
                .padding(3)
        }
        .contentShape(.rect(cornerRadius: VPRadius.control))
    }
}

struct PlayerDockNextButton: View {
    let presentation: PlayerToolsNextEpisodePresentation?
    let showsLabels: Bool
    let action: () -> Void
    @Environment(\.vpLanguage) private var language

    var body: some View {
        // The full phrase is spoken; the face draws only the short words above.
        let title = presentation.map { PlayerDockText.text($0.title, language) }
        Button(action: action) {
            PlayerDockNextLabel(presentation: presentation, showsLabels: showsLabels)
        }
        #if os(visionOS)
        .hoverEffect(.highlight)
        #endif
        .accessibilityLabel(title ?? "Check the next episode on YAWF")
        .accessibilityValue(presentation?.detail ?? "")
        .help(presentation.map { "\(title ?? $0.title) · \($0.detail)" } ?? "Check the next episode on YAWF")
    }
}
