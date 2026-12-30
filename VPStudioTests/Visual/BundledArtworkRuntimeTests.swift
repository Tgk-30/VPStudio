import Foundation
import Testing
@testable import VPStudio

#if os(macOS)
import AppKit

@Suite("Bundled Artwork Runtime")
struct BundledArtworkRuntimeTests {
    @Test
    func everyCatalogLandscapeArtworkResolvesFromTheActiveBundle() {
        let names = ExploreGenreCatalog.cards.compactMap(\.artImageName)

        #expect(names.count == ExploreGenreCatalog.cards.count)
        for name in names {
            #expect(
                VPStudioBundledArtwork.bundle.image(forResource: NSImage.Name(name)) != nil,
                "Missing bundled artwork: \(name)"
            )
        }
    }

    @Test
    func landscapeFallbackRoutingIsGenreAwareAndStable() {
        #expect(
            VPStudioBundledArtwork.landscapeAssetName(
                title: "Dune: Part Two",
                genres: ["Science Fiction", "Adventure"]
            ) == "genre-art-scifi"
        )
        #expect(
            VPStudioBundledArtwork.landscapeAssetName(
                title: "Dune: Part Two",
                genres: ["Science Fiction", "Adventure"]
            ) == VPStudioBundledArtwork.landscapeAssetName(
                title: "Dune: Part Two",
                genres: ["Science Fiction", "Adventure"]
            )
        )
    }

    @Test
    func selectedPillChromeUsesOneRestrainedTokenSet() {
        #expect(VPNavSelectionStyle.accentTintOpacity == 0.10)
        #expect(VPNavSelectionStyle.hairlineWidth == 0.75)
    }
}
#endif
