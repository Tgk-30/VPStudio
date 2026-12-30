import Foundation
import Testing
@testable import VPStudio

@Suite("UI Artifact Regressions")
struct UIArtifactRegressionTests {
    @Test
    func insetDetailPosterStaysInsideTheCinematicBanner() {
        let posterTop = DetailHeroArtworkPresentationPolicy.posterTopEdge(
            heroHeight: SeriesDetailPresentationPolicy.heroHeight
        )

        #expect(posterTop > 0)
        #expect(posterTop + DetailHeroArtworkPresentationPolicy.posterCardHeight < SeriesDetailPresentationPolicy.heroHeight)
        #expect(
            DetailHeroArtworkPresentationPolicy.posterCardWidth
                / DetailHeroArtworkPresentationPolicy.posterCardHeight
                == DetailHeroArtworkPresentationPolicy.posterCardAspectRatio
        )
        #expect(
            DetailHeroArtworkPresentationPolicy.posterCardWidth * 3
                == DetailHeroArtworkPresentationPolicy.posterCardHeight * 2
        )
    }

    @Test
    func detailHeaderKeepsRealArtworkAtNarrowWidthsAndAccessibilitySizes() {
        typealias Policy = DetailHeroArtworkPresentationPolicy
        #expect(Policy.layout(for: .backdrop, isNarrow: false, usesAccessibilityText: false) == .cinematic)
        #expect(Policy.layout(for: .posterOnly, isNarrow: false, usesAccessibilityText: false) == .posterLed)
        for art in [Policy.HeroArtworkKind.backdrop, .posterOnly] {
            #expect(Policy.layout(for: art, isNarrow: true, usesAccessibilityText: false) == .stacked)
            #expect(Policy.layout(for: art, isNarrow: false, usesAccessibilityText: true) == .stacked)
            #expect(Policy.layout(for: art, isNarrow: true, usesAccessibilityText: true) == .stacked)
        }
        #expect(Policy.layout(for: .none, isNarrow: false, usesAccessibilityText: false) == .titleOnly)
        #expect(Policy.layout(for: .none, isNarrow: true, usesAccessibilityText: true) == .titleOnly)
        #expect(Policy.compactPortraitHeight > Policy.posterCardHeight)
        #expect(Policy.compactPortraitHeight < SeriesDetailPresentationPolicy.heroHeight)
        #expect(Policy.compactBackdropHeight < SeriesDetailPresentationPolicy.heroHeight)
    }

    @Test @MainActor
    func mediaCardsDefaultToOneSystemHoverModel() {
        let item = MediaPreview(id: "tt-ui-card", type: .movie, title: "Card")
        let card = MediaCardView(item: item)

        #expect(card.interactionMode == .systemHoverOnly)
    }

    private func sourceFile(_ relativePath: String) throws -> String {
        try String(
            contentsOf: repoRoot.appendingPathComponent(relativePath),
            encoding: .utf8
        )
    }

    private func section(
        from startToken: String,
        to endToken: String,
        in source: String,
        usesLastEndToken: Bool = false
    ) throws -> String {
        let start = try #require(source.range(of: startToken))
        let searchRange = start.upperBound..<source.endIndex
        let end = try #require(
            usesLastEndToken
                ? source.range(of: endToken, options: .backwards, range: searchRange)
                : source.range(of: endToken, range: searchRange)
        )
        return String(source[start.lowerBound..<end.lowerBound])
    }

    private var repoRoot: URL {
        TestSourceTree.url(#filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }
}
