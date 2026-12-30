#if os(visionOS)
import SwiftUI

/// App controls inside AVKit's tools panel, not an overlay on the picture.
struct PlayerExpandedToolsContent<Next: View, Watching: View, Viewing: View, Cinema: View>: View {
    let information: PlayerMediaInformation
    @ViewBuilder let next: () -> Next
    @ViewBuilder let watching: () -> Watching
    @ViewBuilder let viewing: () -> Viewing
    @ViewBuilder let cinema: () -> Cinema
    let closePlayer: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.normal) {
            VStack(alignment: .leading, spacing: VPSpace.micro) {
                Label("Apple Expanded View", systemImage: "arrow.up.left.and.arrow.down.right")
                    .font(.callout).foregroundStyle(VPColor.textSecondary)
                Text(information.title)
                    .font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                if let episode = information.episodeTitle {
                    Text(episode).font(.callout).foregroundStyle(VPColor.textSecondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("player.expanded.nowPlaying")

            next()
            PlayerExpandedToolsGroup(title: "Playback") { watching() }
            PlayerExpandedToolsGroup(title: "Apple Environments", icon: "mountain.2") {
                Text(PlayerAppleTheaterPolicy.expandedPickerHint)
                    .font(.callout).foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                viewing()
            }
            .accessibilityIdentifier("player.expanded.appleEnvironments")

            PlayerExpandedToolsGroup(title: "VPStudio Cinema") {
                Text("Choose a seat and adjust the lights. The screen fits the movie automatically.")
                    .font(.callout).foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                cinema()
            }
            .accessibilityIdentifier("player.expanded.appCinema")

            Button(role: .destructive, action: closePlayer) {
                Label("Close Player", systemImage: "xmark")
            }
            .buttonStyle(VPButtonStyle(kind: .destructive))
            .accessibilityHint("Closes the video and returns to browsing.")
            .accessibilityIdentifier("player.expanded.close")
        }
        .padding(VPSpace.normal)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct PlayerExpandedToolsGroup<Content: View>: View {
    let title: String
    var icon: String? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        VPCard(elevation: .rest, padding: VPSpace.snug) {
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                HStack(alignment: .firstTextBaseline, spacing: VPSpace.tight) {
                    if let icon {
                        Image(systemName: icon)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(VPColor.accent)
                            .frame(width: 24)
                            .accessibilityHidden(true)
                    }
                    Text(title)
                        .font(VPFont.sectionHeader)
                        .fixedSize(horizontal: false, vertical: true)
                        .layoutPriority(1)
                        .accessibilityAddTraits(.isHeader)
                }
                content()
            }
        }
        .accessibilityElement(children: .contain)
    }
}
#endif
