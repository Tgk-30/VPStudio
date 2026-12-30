import SwiftUI

enum ExploreGenreTilePolicy {
    static let columns = 7
    static let tileWidth: CGFloat = 128
    static let columnSpacing: CGFloat = 14
    static let rowSpacing: CGFloat = 14
    static let cornerRadius: CGFloat = VPRadius.control
    static let defaultFallbackImageName = "genre-ref-deep"
    static let referenceAspectRatio: CGFloat = 128.0 / 142.0
    static let artworkOverscanScale: CGFloat = 1.0
    static let labelFontSize: CGFloat = 14
    static let labelMinimumScale: CGFloat = 0.72
    static let labelHorizontalPadding: CGFloat = 10
    static let labelBottomPadding: CGFloat = 8
    static let labelScrimHeightRatio: CGFloat = 0.44
    static let borderLineWidth: CGFloat = 0.8
    static let borderOpacity: Double = 0.22
    static let readableColumnMinimum: CGFloat = 350
    static var tileHeight: CGFloat {
        tileWidth / referenceAspectRatio
    }
    static var maxGridWidth: CGFloat {
        CGFloat(columns) * tileWidth + CGFloat(columns - 1) * columnSpacing
    }

    static func imageName(for card: ExploreMoodCard) -> String {
        if knownReferenceTileIDs.contains(card.id) {
            return "genre-ref-\(card.id)"
        }

        return defaultFallbackImageName
    }

    static func accessibilityLabel(for card: ExploreMoodCard) -> String {
        "\(card.title), \(card.subtitle)"
    }

    static func gridColumns() -> [GridItem] {
        [GridItem(.adaptive(minimum: tileWidth, maximum: tileWidth), spacing: columnSpacing, alignment: .top)]
    }

    /// A row of seven should reach the page margin in a wide window, not
    /// stop short of it. Narrow windows keep the original tile size.
    static func tileWidth(filling available: CGFloat) -> CGFloat {
        guard available.isFinite, available > maxGridWidth else { return tileWidth }
        return min(200, ((available - CGFloat(columns - 1) * columnSpacing) / CGFloat(columns)).rounded(.down))
    }

    static func columnCount(for availableWidth: CGFloat, itemCount: Int) -> Int {
        guard itemCount > 0 else { return 0 }
        guard availableWidth > 0 else { return 1 }
        let rawCount = Int(floor((availableWidth + columnSpacing) / (tileWidth + columnSpacing)))
        return min(max(rawCount, 1), min(columns, itemCount))
    }

    static func rowCount(for itemCount: Int, availableWidth: CGFloat? = nil) -> Int {
        guard itemCount > 0 else { return 0 }
        let resolvedColumns: Int
        if let availableWidth {
            resolvedColumns = columnCount(for: availableWidth, itemCount: itemCount)
        } else {
            resolvedColumns = min(columns, itemCount)
        }
        return (itemCount + resolvedColumns - 1) / resolvedColumns
    }

    static func gridHeight(for itemCount: Int, availableWidth: CGFloat? = nil) -> CGFloat {
        let rows = rowCount(for: itemCount, availableWidth: availableWidth)
        guard rows > 0 else { return 0 }
        return CGFloat(rows) * tileHeight + CGFloat(rows - 1) * rowSpacing
    }

    private static var knownReferenceTileIDs: Set<String> {
        Set(ExploreGenreCatalog.cards.map(\.id))
    }
}

struct ExploreGenreGrid: View {
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var tileWidth = ExploreGenreTilePolicy.tileWidth
    var title = "Browse Categories"
    let cards: [ExploreMoodCard]
    let onSelect: (ExploreMoodCard) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(textSize.isAccessibilitySize
                    ? .title3.weight(.semibold) : .system(size: 18, weight: .bold, design: .rounded))
                .foregroundStyle(VPColor.neutral)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            if textSize.isAccessibilitySize {
                readableGrid
            } else {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: tileWidth, maximum: tileWidth),
                                       spacing: ExploreGenreTilePolicy.columnSpacing, alignment: .top)],
                    alignment: .leading,
                    spacing: ExploreGenreTilePolicy.rowSpacing
                ) {
                    ForEach(cards) { card in
                        ExploreGenreTile(card: card, width: tileWidth) {
                            onSelect(card)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { ExploreGenreTilePolicy.tileWidth(filling: $0.size.width) } action: {
            tileWidth = $0
        }
    }

    private var readableGrid: some View {
        let minimum = ExploreGenreTilePolicy.readableColumnMinimum
        let gap = ExploreGenreTilePolicy.columnSpacing
        return ViewThatFits(in: .horizontal) {
            LazyVGrid(columns: [GridItem(.flexible(minimum: minimum), spacing: gap, alignment: .top),
                                GridItem(.flexible(minimum: minimum), alignment: .top)],
                      spacing: ExploreGenreTilePolicy.rowSpacing) {
                readableCards
            }
            .frame(minWidth: minimum * 2 + gap)

            LazyVStack(spacing: ExploreGenreTilePolicy.rowSpacing) {
                readableCards
            }
        }
        .frame(maxWidth: ExploreGenreTilePolicy.maxGridWidth, alignment: .leading)
    }

    private var readableCards: some View {
        ForEach(cards) { card in
            ExploreGenreReadableTile(card: card) { onSelect(card) }
        }
    }
}

private struct ExploreGenreReadableTile: View {
    let card: ExploreMoodCard
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: VPSpace.tight) {
                VPStudioBundledArtwork.image(named: ExploreGenreTilePolicy.imageName(for: card))
                    .resizable()
                    .scaledToFill()
                    .frame(width: 56, height: 64)
                    .clipShape(.rect(cornerRadius: VPRadius.control / 2))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: VPSpace.micro) {
                    Text(card.title)
                        .font(.headline)
                        .foregroundStyle(VPColor.textPrimary)
                    Text(card.subtitle.localizedCapitalized)
                        .font(.subheadline)
                        .foregroundStyle(VPColor.textSecondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .layoutPriority(1)

                Image(systemName: "chevron.forward")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(VPColor.textSecondary)
                    .accessibilityHidden(true)
            }
            .padding(VPSpace.normal)
            .frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget, alignment: .leading)
            .glassSurface(.rest, cornerRadius: VPRadius.control)
            .contentShape(.rect(cornerRadius: VPRadius.control))
        }
        .buttonStyle(.plain)
        .vpInteractive()
        .accessibilityLabel(Text(ExploreGenreTilePolicy.accessibilityLabel(for: card)))
    }
}

private struct ExploreGenreTile: View {
    let card: ExploreMoodCard
    var width = ExploreGenreTilePolicy.tileWidth
    private var height: CGFloat { width / ExploreGenreTilePolicy.referenceAspectRatio }
    let onSelect: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: onSelect) {
            ZStack {
                VPStudioBundledArtwork.image(named: ExploreGenreTilePolicy.imageName(for: card))
                    .resizable()
                    .interpolation(.high)
                    .antialiased(true)
                    .scaledToFill()
                    .frame(
                        width: width,
                        height: height
                    )
                    .scaleEffect(ExploreGenreTilePolicy.artworkOverscanScale)
            }
            .frame(
                width: width,
                height: height
            )
            .overlay(alignment: .bottom) {
                LinearGradient(
                    colors: [
                        .clear,
                        .black.opacity(0.34),
                        .black.opacity(0.78),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: height * ExploreGenreTilePolicy.labelScrimHeightRatio)
            }
            .overlay(alignment: .bottom) {
                Text(card.title)
                    .font(.system(
                        size: ExploreGenreTilePolicy.labelFontSize,
                        weight: .semibold,
                        design: .rounded
                    ))
                    .foregroundStyle(.white.opacity(0.94))
                    .lineLimit(1)
                    .minimumScaleFactor(ExploreGenreTilePolicy.labelMinimumScale)
                    .multilineTextAlignment(.center)
                    .frame(
                        width: width
                            - ExploreGenreTilePolicy.labelHorizontalPadding * 2,
                        alignment: .center
                    )
                    .shadow(color: .black.opacity(0.72), radius: 4, y: 1)
                    .padding(.bottom, ExploreGenreTilePolicy.labelBottomPadding)
            }
            .clipShape(tileShape)
            .overlay {
                tileShape
                    .strokeBorder(
                        .white.opacity(ExploreGenreTilePolicy.borderOpacity),
                        lineWidth: ExploreGenreTilePolicy.borderLineWidth
                    )
            }
            .contentShape(tileShape)
        }
        .buttonStyle(.plain)
        // Keep this a button for VoiceOver: ignoring its children removes the action.
        .accessibilityLabel(Text(ExploreGenreTilePolicy.accessibilityLabel(for: card)))
        #if os(visionOS)
        .hoverEffect(.lift)
        #else
        .scaleEffect(isHovered ? 1.03 : 1.0)
        .onHover { hovering in
            withAnimation(.spring(response: 0.28, dampingFraction: 0.78)) {
                isHovered = hovering
            }
        }
        #endif
    }

    private var tileShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: ExploreGenreTilePolicy.cornerRadius, style: .continuous)
    }
}
