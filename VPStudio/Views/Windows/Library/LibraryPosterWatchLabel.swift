import SwiftUI

struct LibraryPosterWatchLabel: View {
    let status: LibraryPosterWatchStatus

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: VPSpace.micro) {
            Image(systemName: status.symbol)
                .accessibilityHidden(true)
            Text(status.label)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(VPFont.captionEmph)
        .foregroundStyle(VPColor.textSecondary)
    }
}

struct LibraryPosterTile<Poster: View>: View {
    let title: MediaPreview
    let activity: LibraryPosterActivity?
    let isOrganizing: Bool
    let posterSize: VPInterfacePosterSize
    let openGuide: (LibraryPosterEpisode?) -> Void
    @ViewBuilder let poster: (Double?, LibraryPosterWatchStatus?) -> Poster
    @Environment(\.dynamicTypeSize) private var textSize
    @ScaledMetric(relativeTo: .footnote) private var twoLines: CGFloat = 36

    var body: some View {
        let showsGuide = title.type == .series && !isOrganizing
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            poster(activity?.status.fraction, showsGuide ? nil : activity?.status)
            if showsGuide {
                guideButton
                    .frame(width: posterSize.width(accessibilitySize: textSize.isAccessibilitySize))
            }
        }
    }

    // Offer a real guide before History arrives. Enrich that same control
    // in place instead of inserting a new row beneath every active series.
    private var guideButton: some View {
        let episode = activity?.episode
        let coordinate = episode?.coordinate
        let heading = coordinate.map { "S\($0.season) E\($0.episode)" } ?? "Episodes"
        let spoken = coordinate.map { "\(title.title), season \($0.season), episode \($0.episode)" } ?? "\(title.title), episodes"
        return Button { openGuide(episode) } label: {
            HStack(spacing: VPSpace.micro) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(heading)
                        .font(VPFont.captionEmph)
                        .foregroundStyle(VPColor.textPrimary)
                    if let summary = episode?.shortSummary ?? activity?.status.label {
                        Text(summary)
                            .font(VPFont.caption)
                            .foregroundStyle(VPColor.textSecondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.forward")
                    .font(VPFont.micro)
                    .foregroundStyle(VPColor.textSecondary)
            }
            .frame(minHeight: twoLines)
            .padding(.horizontal, VPSpace.snug)
            .padding(.vertical, VPSpace.tight)
            .frame(minHeight: VPSpace.minTapTarget)
            .background(VPColor.glassTintRest, in: RoundedRectangle(cornerRadius: VPRadius.control))
            .contentShape(RoundedRectangle(cornerRadius: VPRadius.control))
        }
        .accessibilityLabel(spoken)
        .accessibilityValue(episode?.summary ?? activity?.status.label ?? "")
        .accessibilityHint("Opens the episode guide")
    }
}
