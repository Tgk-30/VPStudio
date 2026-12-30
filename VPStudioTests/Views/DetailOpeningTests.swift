import Foundation
import SwiftUI
import Testing
#if os(visionOS)
import UIKit
#endif
@testable import VPStudio

@MainActor
@Suite("Opening a title", .serialized)
struct DetailOpeningTests {
    private func preview() -> MediaPreview {
        MediaPreview(id: "series-omdb-tt1260001", type: .series, title: "Tide Country",
                     backdropPath: "/\(UUID().uuidString).jpg")
    }

    @Test func anEarlierRouteNeverOwnsTheNewControls() {
        for preparing in [true, false] {
            #expect(!DetailInitialRenderPolicy.shouldShowContent(hasViewModel: true,
                isPreparingInitialPresentation: preparing, hasResolvedPrimaryMedia: true,
                belongsToCurrentRoute: false))
            #expect(DetailInitialRenderPolicy.shouldShowContent(hasViewModel: true,
                isPreparingInitialPresentation: preparing, hasResolvedPrimaryMedia: true,
                belongsToCurrentRoute: true))
        }
        // A completed lookup without a match must still be able to show its error.
        #expect(DetailInitialRenderPolicy.shouldShowContent(hasViewModel: true,
            isPreparingInitialPresentation: false, hasResolvedPrimaryMedia: false))
    }

    @Test func aSingleURLHasOnlyOneLoaderEvenWhenThePreviewIsTheOnlySource() throws {
        let url = try #require(preview().backdropURL)
        for detail in [nil, url] {
            let role = DetailHeroArtworkSources.Role(detail: detail, preview: url)
            #expect(role.fullSizeURL == url)
            let pending = role.previewPaint(after: .empty, needsLandscape: false)
            #expect(pending.url == url && !pending.mayLoad)
            let failed = role.previewPaint(after: .failure(URLError(.timedOut)), needsLandscape: false)
            #expect(failed.url == url && !failed.mayLoad)
            let ready = role.previewPaint(after: .success(Image(systemName: "photo")), needsLandscape: false)
            #expect(ready.url == nil && !ready.mayLoad)
        }
    }

    @Test func aDistinctPreviewCanPaintImmediatelyButOnlyLoadsForAnUnusableBanner() throws {
        let card = try #require(preview().backdropURL)
        let banner = try #require(preview().backdropURL)
        let role = DetailHeroArtworkSources.Role(detail: banner, preview: card)
        #expect(role.fullSizeURL == banner)
        let pending = role.previewPaint(after: .empty, needsLandscape: false)
        #expect(pending.url == card && !pending.mayLoad)
        #expect(role.previewPaint(after: .failure(URLError(.timedOut)), needsLandscape: false).mayLoad)
        let ready = AsyncImagePhase.success(Image(systemName: "photo"))
        #expect(role.previewPaint(after: ready, needsLandscape: true).mayLoad)
        #expect(role.previewPaint(after: ready, needsLandscape: false).url == nil)
    }

    @Test func matchingTitleTextAloneDoesNotAdmitThePreviousArtwork() {
        let card = preview()
        let other = MediaItem(id: "series-omdb-tt1260002", type: .series, title: card.title)
        let role = DetailHeroArtworkSources(detail: other, preview: card).backdrop
        #expect(role.fullSizeURL == nil)
        #expect(role.previewPaint(after: .empty, needsLandscape: false).url == nil)
    }

    #if os(visionOS)
    @Test func aWarmCardSurvivesMetadataAndYieldsToFullSizeArtwork() throws {
        let card = preview()
        let url = try #require(card.backdropURL)
        let cache = SecureArtworkMemoryCache.shared
        let item = MediaItem(id: card.id, type: card.type, title: card.title, backdropPath: card.backdropPath)
        func hero(_ detail: MediaItem?) throws -> Data {
            try render(DetailHeroHeader(artwork: .init(detail: detail, preview: card),
                                        title: card.title, mediaType: card.type))
        }
        let cold = try hero(nil)
        let opening = try render(DetailOpeningView(preview: card, action: .none))
        cache.store(try image(.blue), for: url, maximumPixelSize: MediaCardPresentation.continueWatching.maximumPixelSize)
        let warm = try hero(nil)
        #expect(warm != cold)
        #expect(try render(DetailOpeningView(preview: card, action: .none)) != opening)
        #expect(try hero(item) == warm)
        #expect(cache.image(for: url) == nil)
        cache.store(try image(.orange), for: url)
        let upgraded = try hero(item)
        #expect(upgraded != warm && upgraded != cold)
        #expect(try hero(nil) == upgraded)
    }

    @Test func theGuideOpensOnItsTitleNotAPreviousEpisodeOrPoster() throws {
        var card = preview()
        let guide = try render(DetailOpeningView(preview: card, action: .browseEpisodes), size: .accessibility5)
        let url = try #require(card.backdropURL)
        SecureArtworkMemoryCache.shared.store(try image(.green), for: url)
        card.seasonNumber = 2
        card.episodeNumber = 6
        card.episodeTitle = "A previous selection"
        #expect(try render(DetailOpeningView(preview: card, action: .browseEpisodes), size: .accessibility5) == guide)
        card.title = "Another Series"
        #expect(try render(DetailOpeningView(preview: card, action: .browseEpisodes), size: .accessibility5) != guide)
    }

    @Test func coldOpeningsExplainTheRequestedAction() throws {
        let card = preview()
        let actions: [DetailInitialAction] = [.none, .browseEpisodes, .chooseSources, .resumePlayback, .playBestCached]
        let renders = try actions.map { try render(DetailOpeningView(preview: card, action: $0)) }
        #expect(Set(renders).count == actions.count)
    }

    @Test func aMemoryResetInvalidatesTheBorrowedPictureWithoutDiscardingNewArtwork() throws {
        let cache = SecureArtworkMemoryCache()
        let url = try #require(preview().backdropURL)
        let generation = cache.generation
        let size = MediaCardPresentation.continueWatching.maximumPixelSize
        cache.store(try image(.blue), for: url, maximumPixelSize: size)
        #expect(cache.image(for: url, alternateSizes: [size], ifGeneration: generation) != nil)
        cache.removeAll()
        cache.store(try image(.green), for: url, maximumPixelSize: size)
        #expect(cache.image(for: url, alternateSizes: [size], ifGeneration: generation) == nil)
        #expect(cache.image(for: url, alternateSizes: [size], ifGeneration: cache.generation) != nil)
    }

    private func image(_ color: UIColor) throws -> CGImage {
        let rect = CGRect(x: 0, y: 0, width: 160, height: 90)
        let bitmap = UIGraphicsImageRenderer(bounds: rect).image { context in
            color.setFill()
            context.fill(rect)
        }
        return try #require(bitmap.cgImage)
    }

    private func render(_ view: some View, size: DynamicTypeSize = .large) throws -> Data {
        let renderer = ImageRenderer(content: view
            .frame(width: 840, height: 560, alignment: .topLeading)
            .environment(\.artworkDemandSuspended, true)
            .environment(\.dynamicTypeSize, size)
            .environment(\.colorScheme, .dark))
        return try #require(renderer.uiImage?.pngData())
    }
    #endif
}
