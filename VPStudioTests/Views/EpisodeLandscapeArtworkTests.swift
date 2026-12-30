import Foundation
import Testing
@testable import VPStudio

@Suite("Episode landscape artwork")
struct EpisodeLandscapeArtworkTests {
    private let still = URL(string: "https://image.tmdb.org/t/p/w500/episode.jpg")!
    private let backdrop = URL(string: "https://image.tmdb.org/t/p/w1280/series.jpg")!

    @Test func decodedDimensionsKeepNormalWidescreenFullBleedAndFitOtherCompositions() {
        #expect(LandscapeArtworkComposition.layout(for: .init(width: 1920, height: 1080)) == .cover)
        #expect(LandscapeArtworkComposition.layout(for: .init(width: 1850, height: 1080)) == .cover)
        #expect(LandscapeArtworkComposition.layout(for: .init(width: 2400, height: 1000)) == .fitLandscape)
        #expect(LandscapeArtworkComposition.layout(for: .init(width: 216, height: 144)) == .fitLandscape)
        #expect(LandscapeArtworkComposition.layout(for: .init(width: 192, height: 144)) == .fitLandscape)
        #expect(LandscapeArtworkComposition.layout(for: .init(width: 90, height: 144)) == .fitPortrait)
        #expect(LandscapeArtworkComposition.layout(for: .init(width: 144, height: 144)) == .fitPortrait)
        #expect(LandscapeArtworkComposition.layout(for: nil) == .cover)
    }

    @Test("a valid still retains the series backdrop as a second choice")
    func stillAndBackdrop() {
        let sources = EpisodeLandscapeArtworkSources(episodeStillURL: still, seriesBackdropURL: backdrop)
        #expect(sources.still == still)
        #expect(sources.backdrop == backdrop)
    }

    @Test("absent or unapproved stills go directly to the backdrop")
    func fallbackWithoutStill() {
        for url in [nil, URL(string: "https://example.com/episode.jpg")] {
            let sources = EpisodeLandscapeArtworkSources(episodeStillURL: url, seriesBackdropURL: backdrop)
            #expect(sources.still == nil)
            #expect(sources.backdrop == backdrop)
        }
    }

    @Test("the same artwork is not used for two sequential requests")
    func identicalArtwork() {
        let sources = EpisodeLandscapeArtworkSources(episodeStillURL: backdrop, seriesBackdropURL: backdrop)
        #expect(sources.still == nil)
        #expect(sources.backdrop == backdrop)
    }

    @Test("a missing or unapproved backdrop does not block the still or supply alternative artwork")
    func noBackdrop() {
        let sources = EpisodeLandscapeArtworkSources(
            episodeStillURL: still,
            seriesBackdropURL: URL(string: "file:///not-a-series-backdrop.jpg")
        )
        #expect(sources.still == still)
        #expect(sources.backdrop == nil)
        let empty = EpisodeLandscapeArtworkSources(episodeStillURL: nil, seriesBackdropURL: nil)
        #expect(empty.still == nil)
        #expect(empty.backdrop == nil)
    }

    @Test func fittedPosterIsOptInAndRemainsSeparateFromLandscapeRequests() {
        let poster = URL(string: "https://image.tmdb.org/t/p/w500/cover.jpg")!
        let sources = EpisodeLandscapeArtworkSources(episodeStillURL: still, seriesBackdropURL: backdrop,
            seriesPosterURL: poster)
        #expect(sources.still == still && sources.backdrop == backdrop && sources.poster == poster)
        let duplicate = EpisodeLandscapeArtworkSources(episodeStillURL: still, seriesBackdropURL: backdrop,
            seriesPosterURL: still)
        #expect(duplicate.poster == nil)
        let unsafe = EpisodeLandscapeArtworkSources(episodeStillURL: nil, seriesBackdropURL: nil,
            seriesPosterURL: URL(string: "file:///not-a-series-poster.jpg"))
        #expect(unsafe.poster == nil)
        #expect(EpisodeLandscapeArtworkSources(episodeStillURL: still, seriesBackdropURL: backdrop).poster == nil)
    }
}
