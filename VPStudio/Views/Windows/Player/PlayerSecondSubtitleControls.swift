import SwiftUI

struct PlayerSecondSubtitleControls: View {
    let engine: VPPlayerEngine
    var nativeBitmapSelected = false

    var body: some View {
        let choices = engine.secondSubtitleChoices
        let source = engine.transportTools.source
        VStack(alignment: .leading, spacing: 8) {
            Text("Second Subtitles").font(.headline)
            Text("Text tracks only. Image subtitles can’t be paired.")
                .font(.callout).foregroundStyle(.secondary)
            if nativeBitmapSelected || !engine.hasTextPrimary {
                Text("Choose a text track first.")
            } else if choices.isEmpty {
                Text("Add another subtitle file to show two languages.")
            } else {
                option("Off", selected: !engine.hasSecondSubtitle) {
                    guard engine.transportTools.source == source else { return }
                    engine.clearSecondSubtitle()
                }
                ForEach(choices) { choice in
                    option(choice.name, selected: choice.selected) {
                        guard engine.transportTools.source == source else { return }
                        engine.selectSecondSubtitle(choice.id)
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func option(_ name: String, selected: Bool, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            HStack {
                Text(name).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                if selected { Image(systemName: "checkmark") }
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 60)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Reserve a stable lane between the upper controls and the primary caption
/// canvas. Never scale the picture or move the primary when a second cue ends.
struct PlayerSecondCaptionBand: Equatable {
    let secondary: CGRect
    let primaryTop: CGFloat

    init?(size: CGSize, top: CGFloat, bottom: CGFloat, font: Double) {
        guard let free = NativeWindowCaptionGeometry.unobstructedRect(stage: size, topInset: top, bottomInset: bottom),
              free.height >= 96, font.isFinite else { return nil }
        let height = min(free.height * 0.42, max(42, font * 2.8 + 16))
        secondary = CGRect(x: 0, y: free.minY, width: free.width, height: height)
        primaryTop = secondary.maxY + 8
    }
}

struct PlayerWindowCaptionPair<Primary: View>: View {
    let engine: VPPlayerEngine
    let fontSize: Double
    let topInset: CGFloat
    let bottomInset: CGFloat
    @ViewBuilder let primary: (CGFloat) -> Primary

    var body: some View {
        if engine.hasSecondSubtitle {
            GeometryReader { proxy in
                let band = PlayerSecondCaptionBand(size: proxy.size, top: topInset, bottom: bottomInset, font: fontSize)
                primary(band?.primaryTop ?? topInset)
                    .frame(width: proxy.size.width, height: proxy.size.height)
                if let band, let text = engine.secondSubtitleText {
                    Text(text)
                        .font(.system(size: fontSize, weight: .medium))
                        .foregroundStyle(engine.subtitleTextAppearance.textColor)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .minimumScaleFactor(0.7)
                        .shadow(color: .black, radius: 3)
                        .padding(.horizontal, 16).padding(.vertical, 6)
                        .background(engine.subtitleTextAppearance.backgroundColor, in: RoundedRectangle(cornerRadius: VPRadius.caption, style: .continuous))
                        .reportsPlayerCaptionFrame()
                        .frame(width: band.secondary.width, height: band.secondary.height, alignment: .top)
                        .clipped()
                        .position(x: band.secondary.midX, y: band.secondary.midY)
                        .allowsHitTesting(false)
                }
            }
            .transaction { $0.disablesAnimations = true }
        } else {
            primary(topInset)
        }
    }
}

#if os(visionOS)
/// One attachment, one anchor. A gap in the first track must not hide the second.
struct PlayerRoomCaptionPair: View {
    let engine: VPPlayerEngine
    let primary: NativeWindowCaptionContent?
    let fontSize: CGFloat
    let maxWidth: CGFloat

    var body: some View {
        VStack(spacing: 8) {
            if let second = engine.secondSubtitleText {
                ImmersiveSubtitleRenderer(text: second, fontSize: fontSize, maxWidth: maxWidth,
                                          appearance: engine.subtitleTextAppearance)
            }
            if let primary {
                ImmersiveSubtitleRenderer(text: "", fontSize: fontSize, maxWidth: maxWidth,
                                          appearance: engine.subtitleTextAppearance, formatting: primary)
            }
        }
    }
}
#endif
