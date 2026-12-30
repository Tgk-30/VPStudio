import SwiftUI

/// Read-only Rotten Tomatoes or Metacritic score beside the IMDb mark on the
/// title page. Text only: no third-party logos.
struct DetailExternalScoreBadge: View {
    let score: TitleExternalRatings.Score

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(score.value)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(VPColor.neutral)
            Text(score.label)
                .font(.subheadline)
                .foregroundStyle(VPColor.textSecondary)
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: score.accessibilityLabel))
        .accessibilityIdentifier("detail.score.\(score.source.rawValue)")
    }
}

/// What the facts row shows for one title: scores loaded for that title only.
/// A load for an earlier title can never fill in a later one.
struct DetailExternalScoresRequest: Equatable, Sendable {
    let imdbID: String
    let source: TitleExternalRatingsLookup.Source

    init?(item: MediaItem?, source: TitleExternalRatingsLookup.Source?) {
        guard let source, let imdbID = TitleExternalRatingsLookup.imdbID(for: item) else { return nil }
        self.imdbID = imdbID
        self.source = source
    }

    /// IMDb is drawn by the row's existing star mark; these are the others.
    static func additionalScores(_ ratings: TitleExternalRatings?) -> [TitleExternalRatings.Score] {
        (ratings ?? .empty).scores().filter { $0.source != .imdb }
    }
}
