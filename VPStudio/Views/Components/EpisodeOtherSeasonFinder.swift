import SwiftUI

struct EpisodeOtherSeasonFinder: View {
    let search: EpisodeOtherSeasonSearch?
    let onSearch: () -> Void
    let onRetry: () -> Void
    let onCancel: () -> Void
    let onOpen: (EpisodeOtherSeasonSearch.Selection) -> Void
    var accessibilityID = "detail.episodes.find.otherSeasons"

    var body: some View {
        if let search {
            VStack(alignment: .leading, spacing: VPSpace.snug) {
                Text("Other Seasons")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                ForEach(search.matches) { match in
                    seasonMatches(match)
                }
                if let batch = search.batch {
                    let count = batch.seasons.count
                    actionLayout {
                        ProgressView(count == 1 ? "Checking one season…" : "Checking \(count) seasons…")
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                        action("Cancel Search", icon: "xmark", id: "cancel", onCancel)
                    }
                } else {
                    if search.matches.isEmpty && search.failed.isEmpty && search.pending.isEmpty {
                        status("No matching episodes in the other seasons.")
                    }
                    if !search.failed.isEmpty {
                        let count = search.failed.count
                        status(count == 1 ? "One season couldn’t be fully checked." : "\(count) seasons couldn’t be fully checked.")
                    }
                    if !search.pending.isEmpty || !search.failed.isEmpty {
                        actionLayout {
                            if !search.pending.isEmpty {
                                action("Search More", icon: "magnifyingglass", id: "more", onSearch)
                                    .accessibilityHint("Checks the next group of seasons.")
                            }
                            if !search.failed.isEmpty {
                                action("Retry Seasons", icon: "arrow.clockwise", id: "retry", onRetry)
                                    .accessibilityHint("Checks only the seasons that didn’t finish.")
                            }
                        }
                    }
                }
            }
            .padding(VPSpace.normal)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassSurface(.rest)
            .accessibilityIdentifier(accessibilityID + ".results")
        } else {
            action("Search Other Seasons", icon: "magnifyingglass", id: "search", onSearch)
                .accessibilityHint("Looks for this episode title in the other seasons without changing your selection.")
        }
    }

    private func seasonMatches(_ match: EpisodeOtherSeasonSearch.Match) -> some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            Text(match.season.name)
                .font(.callout.weight(.semibold))
                .foregroundStyle(VPColor.textSecondary)
                .accessibilityAddTraits(.isHeader)
            ForEach(match.preview) { episode in
                if let target = EpisodeOtherSeasonSearch.Target(episode) {
                    Button { onOpen(.episode(target)) } label: {
                        HStack(alignment: .firstTextBaseline, spacing: VPSpace.snug) {
                            VStack(alignment: .leading, spacing: VPSpace.micro) {
                                Text(episode.title.flatMap { $0.isEmpty ? nil : $0 } ?? episode.shortLabel)
                                    .font(.callout.weight(.semibold))
                                Text("Open \(episode.shortLabel)")
                                    .font(.subheadline)
                                    .foregroundStyle(VPColor.textSecondary)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                            .multilineTextAlignment(.leading)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.forward").accessibilityHidden(true)
                        }
                        .frame(minHeight: VPSpace.minTapTarget)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.bordered)
                    .accessibilityHint("Opens this episode in the guide without playing it.")
                    .accessibilityIdentifier(accessibilityID + ".episode.\(episode.id)")
                } else {
                    Text(episode.displayTitle)
                        .font(.subheadline)
                        .foregroundStyle(VPColor.textSecondary)
                }
            }
            if match.count > match.preview.count || match.preview.contains(where: { EpisodeOtherSeasonSearch.Target($0) == nil }) {
                action("Show Season Matches", icon: "list.bullet", id: "season.\(match.id)") {
                    onOpen(.season(match.id))
                }
                .accessibilityHint("Opens \(match.season.name) with this episode search still applied.")
            }
        }
    }

    private func status(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(VPColor.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func action(_ title: String, icon: String, id: String, _ perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            HStack(alignment: .firstTextBaseline, spacing: VPSpace.tight) {
                Image(systemName: icon).accessibilityHidden(true)
                Text(title)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
            }
            .frame(minHeight: VPSpace.minTapTarget)
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier(accessibilityID + "." + id)
    }

    private func actionLayout<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: VPSpace.tight, content: content)
                .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: VPSpace.tight, content: content)
        }
    }
}
