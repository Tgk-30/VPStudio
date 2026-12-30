import SwiftUI

struct AIRecommendationCard: View {
    let recommendation: AIMovieRecommendation
    var onDetails: (() -> Void)? = nil
    var onPlay: (() -> Void)? = nil
    @Environment(\.dynamicTypeSize) private var textSize

    var facts: String {
        [recommendation.type.displayName, recommendation.year.map(String.init)]
            .compactMap { $0 }.joined(separator: " · ")
    }

    var matchPercent: Int? {
        guard let score = recommendation.score, score.isFinite, (0...1).contains(score) else { return nil }
        return Int((score * 100).rounded())
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: VPRadius.card, style: .continuous)
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            Text(facts)
                .font(.caption.weight(.semibold))
                .foregroundStyle(VPColor.textSecondary)
            Text(recommendation.title)
                .font(.title3.weight(.semibold))
                .foregroundStyle(VPColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let matchPercent {
                Text("\(matchPercent)% AI match")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(VPColor.textSecondary)
            }
            if onDetails != nil || onPlay != nil {
                let layout = textSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: VPSpace.tight))
                    : AnyLayout(FlowLayout(spacing: VPSpace.tight))
                layout { actions }
                    .padding(.top, 4)
            }
            if !recommendation.reason.isEmpty {
                Text(recommendation.reason)
                    .font(.callout)
                    .foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(VPSpace.normal)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(VPColor.contentPlane, in: shape)
        .overlay { shape.strokeBorder(VPColor.specularDim).allowsHitTesting(false) }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var actions: some View {
        if let onDetails {
            Button(action: onDetails) {
                Label("Details", systemImage: "info.circle")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(VPButtonStyle(kind: .secondary))
            .accessibilityLabel("Details for \(recommendation.title)")
            .accessibilityIdentifier("search.recommendation.details")
        }
        if let onPlay {
            Button(action: onPlay) {
                Label("Play", systemImage: "play.fill")
            }
            .buttonStyle(VPButtonStyle(kind: .primary))
            .accessibilityLabel("Play \(recommendation.title)")
            .accessibilityHint("Plays the best ready source if one is available.")
            .accessibilityIdentifier("search.recommendation.play")
        }
    }
}
