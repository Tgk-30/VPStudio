import CoreGraphics
import Foundation
import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import VPStudio

@MainActor
@Suite("Episode cover fallback renders", .serialized)
struct EpisodeCoverFallbackVisualTests {
    @Test func detailRailPaintsTheFitCoverWithoutResizingAndPrefersTheActualStill() throws {
        let posterPath = "/series-poster-\(UUID()).jpg"
        let preview = MediaPreview(id: "series-tmdb-42", type: .series, title: "The Lighthouse", posterPath: posterPath)
        let item = MediaItem(id: preview.id, type: .series, title: preview.title)
        var episode = Episode(id: "e4", mediaId: preview.id, seasonNumber: 2, episodeNumber: 4, title: "The Last Signal")
        let art = DetailHeroArtworkSources(detail: item, preview: preview)
        let portraitOnly = art.episodeArtwork(for: episode)
        let poster = try #require(portraitOnly.poster)
        #expect(poster == preview.posterURL && portraitOnly.still == nil && portraitOnly.backdrop == nil)

        func tile(_ sources: EpisodeLandscapeArtworkSources) -> some View {
            SeriesEpisodeRailArtwork(episodeLabel: episode.shortLabel, sources: sources, progress: 0.35, isSelected: true)
        }
        let legacy = try capture(tile(.init(episodeStillURL: nil, seriesBackdropURL: nil)), named: "rail-no-poster-control")
        try warmPortrait(poster)
        let fitted = try capture(tile(portraitOnly), named: "rail-fitted-cover")
        #expect(fitted.width == 220 && fitted.height == 124 && legacy.width == fitted.width && legacy.height == fitted.height)
        #expect(legacy.orange + legacy.cyan == 0)
        #expect(fitted.orange > 140 && fitted.cyan > 140)
        #expect(fitted.coverBounds.map { $0.lowerBound >= 60 && $0.upperBound <= 160 } == true)

        episode.stillPath = "/episode-still-\(UUID()).jpg"
        let pending = art.episodeArtwork(for: episode)
        let waiting = try capture(tile(pending), named: "rail-cover-while-still-pending")
        #expect(waiting == fitted)
        let still = try #require(pending.still)
        try warmLandscape(still)
        let preferred = try capture(tile(pending), named: "rail-episode-still")
        #expect(preferred.width == fitted.width && preferred.height == fitted.height)
        #expect(preferred.orange + preferred.cyan == 0 && preferred.green > 9_000)
    }

    @Test func previewOnlyPosterNeverFollowsAReplacementTitle() throws {
        let preview = MediaPreview(id: "series-omdb-tt1234567", type: .series, title: "One", posterPath: "/one.jpg")
        let replacement = MediaItem(id: "series-omdb-tt2345678", type: .series, title: "Two")
        let episode = Episode(id: "two-episode", mediaId: replacement.id, seasonNumber: 1, episodeNumber: 2)
        #expect(DetailHeroArtworkSources(detail: replacement, preview: preview).episodeArtwork(for: episode).poster == nil)
    }

    @Test func upNextPaintsThePosterOnlyWhereThereIsRoomAndKeepsItsEpisodeAndActions() throws {
        let next = PlayerSessionRequest.NextEpisodeCandidate(episodeId: "e4", seasonNumber: 2, episodeNumber: 4,
            title: "The Last Signal Before the Winter Solstice")
        let path = "/up-next-poster-\(UUID()).jpg"
        let artwork = try #require(PlayerAutoPlayNextPromptStylePolicy.artworkSources(
            for: next, scope: .standard, backdropPath: nil, posterPath: path))
        try warmPortrait(try #require(artwork.poster))
        var presses = 0
        func prompt(_ art: EpisodeLandscapeArtworkSources?, size: DynamicTypeSize, width: CGFloat) -> some View {
            PlayerAutoPlayNextPromptView(nextEpisode: next, remainingSeconds: 7, isResolving: false,
                maximumHeight: 245, onPlayNow: { presses += 1 }, onCancel: { presses += 1 },
                artwork: art, presentedWidth: width)
                .frame(width: width)
                .environment(\.dynamicTypeSize, size)
        }
        let noArt = try capture(prompt(nil, size: .large, width: 440), named: "next-no-poster-control")
        let withArt = try capture(prompt(artwork, size: .large, width: 440), named: "next-fitted-cover")
        #expect(noArt.orange + noArt.cyan == 0)
        #expect(withArt.orange > 80 && withArt.cyan > 80 && withArt.height <= 245)
        #expect(withArt.coverBounds.map { $0.lowerBound >= 22 && $0.upperBound < 135 } == true)
        let narrow = try capture(prompt(artwork, size: .large, width: 350), named: "next-narrow")
        let largest = try capture(prompt(artwork, size: .accessibility5, width: 420), named: "next-largest-text")
        #expect(narrow.orange + narrow.cyan == 0 && largest.orange + largest.cyan == 0)
        #expect(presses == 0)
    }

    private struct Pixels: Equatable {
        let width: Int
        let height: Int
        var orange = 0
        var cyan = 0
        var green = 0
        var coverBounds: ClosedRange<Int>?
    }

    private func capture(_ view: some View, named name: String) throws -> Pixels {
        let renderer = ImageRenderer(content: view
            .background(.black)
            .environment(\.colorScheme, .dark)
            .environment(\.artworkDemandSuspended, true))
        let image = try #require(renderer.cgImage)
        #if canImport(UIKit)
        if let root = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_EPISODE_COVER_OUTPUT"] {
            let path = URL(fileURLWithPath: root, isDirectory: true)
            try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
            try #require(UIImage(cgImage: image).pngData()).write(to: path.appending(path: name + ".png"))
        }
        #endif
        let ctx = try bitmap(width: image.width, height: image.height)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = try #require(ctx.data).assumingMemoryBound(to: UInt8.self)
        var result = Pixels(width: image.width, height: image.height)
        for y in 0..<image.height {
            for x in 0..<image.width {
                let i = y * ctx.bytesPerRow + x * 4
                let r = bytes[i], g = bytes[i + 1], b = bytes[i + 2]
                let orange = r > 155 && (65...167).contains(g) && b < 39
                let cyan = r < 32 && g > 125 && b > 150
                if orange { result.orange += 1 }
                if cyan { result.cyan += 1 }
                if (orange || cyan) && y > 4 && y < image.height - 4 {
                    let extent = result.coverBounds ?? x...x
                    result.coverBounds = min(x, extent.lowerBound)...max(x, extent.upperBound)
                }
                if r < 30 && g > 138 && b < 80 { result.green += 1 }
            }
        }
        return result
    }

    private func bitmap(width: Int, height: Int) throws -> CGContext {
        try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    }

    private func warmPortrait(_ url: URL) throws {
        let ctx = try bitmap(width: 100, height: 150)
        ctx.setFillColor(red: 0.47, green: 0.17, blue: 0.70, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 100, height: 150))
        ctx.setFillColor(red: 1, green: 0.50, blue: 0.03, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 2, width: 100, height: 25))
        ctx.setFillColor(red: 0.03, green: 0.85, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 123, width: 100, height: 25))
        SecureArtworkMemoryCache.shared.store(try #require(ctx.makeImage()), for: url,
            maximumPixelSize: MediaCardPresentation.poster.maximumPixelSize)
    }

    private func warmLandscape(_ url: URL) throws {
        let ctx = try bitmap(width: 320, height: 180)
        ctx.setFillColor(red: 0.04, green: 0.91, blue: 0.14, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 320, height: 180))
        SecureArtworkMemoryCache.shared.store(try #require(ctx.makeImage()), for: url,
            maximumPixelSize: MediaCardPresentation.continueWatching.maximumPixelSize)
    }
}
