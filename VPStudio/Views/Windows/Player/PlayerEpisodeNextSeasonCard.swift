import SwiftUI

struct PlayerEpisodeNextSeasonCard: View {
    let target: PlayerEpisodeNextSeasonTarget
    let reveal: () -> Void
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let layout = textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: VPSpace.tight))
            : AnyLayout(HStackLayout(alignment: .center, spacing: VPSpace.normal))
        VPCard(elevation: .rest, padding: VPSpace.tight) {
            layout {
                VStack(alignment: .leading, spacing: VPSpace.micro) {
                    Text("Next Season").font(VPFont.captionEmph).foregroundStyle(.secondary)
                    Text(target.title).font(VPFont.bodyEmphasis)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                Button(action: reveal) {
                    Label("Show Episode", systemImage: "arrow.right")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .accessibilityLabel("Show \(target.shortLabel) in the episode guide")
                .accessibilityHint("Opens the next season without changing playback")
                .accessibilityIdentifier("player.episodes.showNextSeasonPremiere")
            }
        }
    }
}
