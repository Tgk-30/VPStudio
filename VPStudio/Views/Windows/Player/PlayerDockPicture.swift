import SwiftUI

#if os(visionOS)
/// Use the same 60 pt face as the other pins. "Direct" vs. "fallback"
/// belongs in the spoken value and the Picture page, not a squeezed label.
struct PlayerDockPicturePinLabel: View {
    let signal: PlayerPictureSignal
    var ready = true

    var body: some View {
        PlayerDockToolFace(symbol: PlayerControlPreferences.DockShortcut.picture.symbol,
                           title: signal.player.displayName, ready: ready)
    }
}

struct PlayerToolsPictureLabel: View {
    let signal: PlayerPictureSignal
    let showsTechnicalInfo: Bool

    var body: some View {
        let size = showsTechnicalInfo ? signal.compactPicture : nil
        PlayerToolsMenuRow(icon: PlayerControlPreferences.DockShortcut.picture.symbol, title: "Picture",
                           value: size.map { "\(signal.engine) · \($0)" } ?? signal.engine, opensPage: true)
            .accessibilityValue(showsTechnicalInfo ? signal.summary : signal.engine)
    }
}
#endif

/// Keep the chip in the existing title row, not over the picture or in a
/// transport slot. The engine name comes from the live item, never settings.
struct PlayerDockPictureButton: View {
    let signal: PlayerPictureSignal
    let showsTechnicalInfo: Bool
    var compact = false
    /// Why the button is only a place for now; nil when it acts.
    var waitReason: String? = nil
    let action: () -> Void
    @Environment(\.vpLanguage) private var language

    var body: some View {
        Button(action: action) {
            PlayerDockPictureLabel(signal: signal, showsTechnicalInfo: showsTechnicalInfo, compact: compact)
        }
        .buttonStyle(.plain)
        #if os(visionOS)
        .hoverEffect(.highlight)
        #endif
        .accessibilityLabel(PlayerDockText.text("Picture", language))
        .accessibilityValue(waitReason ?? (showsTechnicalInfo ? signal.summary : signal.engine))
        .accessibilityHint("Shows the active player, picture settings and available quality options.")
        .accessibilityIdentifier("player.dock.picture")
        .help("\(PlayerDockText.text("Picture", language)) · \(signal.engine)")
    }
}

struct PlayerDockPictureLabel: View {
    let signal: PlayerPictureSignal
    let showsTechnicalInfo: Bool
    var compact = false
    @Environment(\.dynamicTypeSize) private var textSize

    static func fits(width: CGFloat, accessibility: Bool) -> Bool {
        width.isFinite && width >= (accessibility ? 660 : 520)
    }

    static func usesCompactLabel(width: CGFloat, accessibility: Bool, besideGuide: Bool, besideNext: Bool = false) -> Bool {
        // The first title shortcut uses the guide allowance. A second
        // shortcut needs one additional target and the inter-button gap.
        let alongside = besideGuide || besideNext
        let available = besideGuide && besideNext ? width - VPSpace.minTapTarget - 12 : width
        if accessibility { return available < (alongside ? 824 : 700) }
        return alongside && available < 640
    }

    @Environment(\.vpLanguage) private var language

    var body: some View {
        Group {
            if compact {
                VStack(spacing: 3) {
                    icon
                    ViewThatFits(in: .horizontal) {
                        Text(PlayerDockText.text(signal.player.displayName, language))
                            .font(.caption.weight(.semibold))
                            .fixedSize()
                        shortPlayerName
                    }
                }
                .frame(width: textSize.isAccessibilitySize ? 148 : 100)
            } else {
                fullLabel
            }
        }
        .frame(height: VPSpace.minTapTarget)
        .foregroundStyle(.white)
        .background(.white.opacity(0.095), in: RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
    }

    private var icon: some View {
        Image(systemName: "slider.horizontal.3")
            .font(.system(size: 18, weight: .semibold))
    }

    private var fullLabel: some View {
        HStack(spacing: 8) {
            icon
            ViewThatFits {
                if showsTechnicalInfo, let picture = signal.picture {
                    lines(signal.engine, detail: picture)
                    lines(signal.player.displayName, detail: picture)
                }
                lines(PlayerDockText.text("Picture", language), detail: signal.engine)
                Text(signal.player.displayName).font(.subheadline.weight(.semibold)).fixedSize()
                shortPlayerName
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .frame(width: textSize.isAccessibilitySize ? 226 : 196)
    }

    // Keep the active player identifiable at large sizes. The button
    // still speaks the full player and route, including a fallback.
    private var shortPlayerName: some View {
        Text(signal.player == .ksPlayer ? "VPStudio" : signal.player.displayName)
            .font(.caption.weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.9)
    }

    private func lines(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.subheadline.weight(.semibold))
            Text(detail).font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.8))
        }
        .fixedSize()
    }
}

struct PlayerPictureSignalRow: View {
    let signal: PlayerPictureSignal

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    player.fixedSize()
                    Spacer(minLength: VPSpace.tight)
                    dimensions.fixedSize()
                }
                VStack(alignment: .leading, spacing: VPSpace.micro) {
                    player
                    dimensions
                }
            }
            if let explanation = signal.explanation {
                Text(explanation).font(.callout).foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("player.picture.active")
    }

    private var player: some View {
        Text(signal.engine).font(.headline)
    }

    @ViewBuilder private var dimensions: some View {
        if let picture = signal.picture {
            Text(picture).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
        }
    }
}
