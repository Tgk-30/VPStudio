import SwiftUI

struct PlayerEpisodeFinder: View {
    @Binding var text: String
    let seasonLabel: String
    let matchCount: Int?
    let suggestedSeason: Season?
    let onShowSeason: (Int) -> Void
    let onClose: () -> Void
    var accessibilityNamespace = "player.episodes.find"
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @FocusState private var editing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Find in \(seasonLabel)")
                .font(.callout.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                : AnyLayout(HStackLayout(spacing: 8))
            layout {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(VPColor.textSecondary)
                        .accessibilityHidden(true)
                    TextField("Number, title, or 2x04", text: $text)
                        .textFieldStyle(.plain)
                        .focused($editing)
                        .onSubmit { editing = false }
                        .accessibilityLabel("Find episode")
                        .accessibilityHint("Enter a title or number, or paste a guide label like S02E04 - Episode Title.")
                        .accessibilityIdentifier(accessibilityNamespace + ".field")
                    if !text.isEmpty {
                        Button { text = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .frame(minWidth: VPSpace.minTapTarget, minHeight: VPSpace.minTapTarget)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Clear episode search")
                        .accessibilityIdentifier(accessibilityNamespace + ".clear")
                    }
                }
                .padding(.horizontal, VPSpace.normal)
                .frame(minHeight: VPSpace.minTapTarget)
                .background(VPColor.glassTintRaised, in: RoundedRectangle(cornerRadius: VPRadius.control))
                .overlay {
                    RoundedRectangle(cornerRadius: VPRadius.control).strokeBorder(VPColor.specularDim)
                        .allowsHitTesting(false)
                }
                Button(action: onClose) {
                    Text("Close Find").frame(minHeight: VPSpace.minTapTarget)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier(accessibilityNamespace + ".close")
            }
            if let suggestedSeason {
                Button {
                    editing = false
                    onShowSeason(suggestedSeason.seasonNumber)
                } label: {
                    Label("Search \(suggestedSeason.name)", systemImage: "arrow.right")
                        .frame(minHeight: VPSpace.minTapTarget)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier(accessibilityNamespace + ".otherSeason")
            } else if let matchCount {
                Text(matchCount == 1 ? "1 episode found" : "\(matchCount) episodes found")
                    .font(.caption)
                    .foregroundStyle(VPColor.textSecondary)
                    .accessibilityIdentifier(accessibilityNamespace + ".count")
            }
        }
        .onChange(of: text) { _, value in
            let clipped = String(value.prefix(PlayerEpisodeFindQuery.maximumLength))
            if clipped != value { text = clipped }
        }
    }
}
