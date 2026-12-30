import Foundation
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

@MainActor
@Suite("YAWF viewing history cards")
struct YAWFHistoryCardTests {
    @Test func serverTitleArtworkUsesTheApprovedBackdropAndPosterWithoutInventingAnEpisodeStill() throws {
        let row = try decodedRow()
        let plan = YAWFHistoryCardPresentation(entry: row).artwork
        #expect(row.detail == "S2 · E3" && row.id.episode == "42-s2e3")
        #expect(plan.landscapeURLs.map(\.absoluteString) == ["https://image.tmdb.org/t/p/w1280/history-bay.jpg"])
        #expect(plan.posterURL?.absoluteString == "https://image.tmdb.org/t/p/w342/history-poster.jpg")
    }

    @Test func disallowedBackdropKeepsOnlyTheApprovedPoster() throws {
        let row = try decodedRow(backdrop: "https://private.example.invalid/latest.jpg")
        let plan = YAWFHistoryCardPresentation(entry: row).artwork
        #expect(plan.landscapeURLs.isEmpty && plan.posterURL?.lastPathComponent == "history-poster.jpg")
        #expect(plan.reservesPictureSlot(savedFrame: nil))
    }

    @Test func remainingTimeDoesNotInventProgressWithoutAComparableDuration() throws {
        let row = try decodedRow()
        let exact = YAWFHistoryCardPresentation(entry: row)
        #expect(exact.entry.status == "Stopped at 17:24")
        #expect(exact.progress == 0.29 && exact.remainingLabel == "43m left")
        for (duration, completed) in [("null", false), ("1044", false), ("1000", false), ("3600", true)] {
            let entry = try decodedRow(duration: duration, completed: completed)
            let state = YAWFHistoryCardPresentation(entry: entry)
            #expect(state.progress == nil && state.remainingLabel == nil)
            #expect(entry.canChooseResumeSource == (duration == "null" && !completed))
        }
    }

    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func exactEpisodeCardRendersWithAndWithoutArtAtBothTextSizes(size: DynamicTypeSize) throws {
        let backdrop = try decodedRow()
        let portrait = try decodedRow(backdrop: "https://private.example.invalid/latest.jpg")
        let noArt = try decodedRow(backdrop: "n/a", poster: "n/a", duration: "null")
        let plan = YAWFHistoryCardPresentation(entry: backdrop).artwork
        let landscapeURL = try #require(plan.landscapeURLs.first)
        let posterURL = try #require(plan.posterURL)
        let cache = SecureArtworkMemoryCache.shared
        cache.store(try sample(width: 320, height: 180, base: UIColor(red: 0.10, green: 0.64, blue: 0.57, alpha: 1)),
                     for: landscapeURL, maximumPixelSize: MediaCardPresentation.continueWatching.maximumPixelSize)
        cache.store(try sample(width: 170, height: 255, base: UIColor(red: 0.73, green: 0.37, blue: 0.12, alpha: 1)),
                     for: posterURL, maximumPixelSize: MediaCardPresentation.poster.maximumPixelSize)
        func capture(_ row: YAWFViewingHistory.Entry, name: String, width: CGFloat) throws -> CGSize {
            let card = YAWFHistoryCard(entry: row, onFindReadySources: {})
                .frame(width: width)
                .padding(16)
                .background(VPColor.abyss)
                .environment(\.colorScheme, .dark)
                .environment(\.dynamicTypeSize, size)
                .environment(\.artworkDemandSuspended, true)
            let renderer = ImageRenderer(content: card)
            renderer.scale = 2
            let image = try #require(renderer.uiImage)
            if let folder = ProcessInfo.processInfo.environment["VPSTUDIO_YAWF_HISTORY_CARD_RENDER"] {
                let suffix = size.isAccessibilitySize ? "largest" : "standard"
                let url = URL(fileURLWithPath: folder).appendingPathComponent("\(name)-\(suffix).png")
                try #require(image.pngData()).write(to: url)
            }
            return image.size
        }
        let withBackdrop = try capture(backdrop, name: "backdrop", width: 632)
        let withPortrait = try capture(portrait, name: "poster", width: 632)
        let withoutArt = try capture(noArt, name: "saved-clock", width: 320)
        #expect(withBackdrop.width == 664 && withBackdrop == withPortrait)
        #expect(withoutArt.width == 352 && withoutArt.height > 100)
    }

    private func sample(width: Int, height: Int, base: UIColor) throws -> CGImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let raster = UIGraphicsImageRenderer(size: bounds.size, format: format).image { context in
            base.setFill()
            context.fill(bounds)
            UIColor(white: 1, alpha: 0.32).setFill()
            context.fill(CGRect(x: width / 8, y: height / 8, width: width * 3 / 4, height: height / 8))
        }
        return try #require(raster.cgImage)
    }

    private func decodedRow(backdrop: String = "/history-bay.jpg", poster: String = "/history-poster.jpg",
                            duration: String = "3600", completed: Bool = false) throws -> YAWFViewingHistory.Entry {
        let data = Data("""
            {"mediaId":"series-tmdb-42","episodeId":"42-s2e3","progressSeconds":1044,
             "durationSeconds":\(duration),"completed":\(completed),"lastWatched":"2026-12-01T20:30:00Z",
             "preview":{"type":"series","title":"Harbor House","year":2025,
                        "posterPath":"\(poster)","backdropPath":"\(backdrop)"}}
            """.utf8)
        let payload = try JSONDecoder().decode(YAWFViewingHistory.Payload.Item.self, from: data)
        let entries = try YAWFViewingHistory.validatedEntries([payload], limit: 1)
        return try #require(entries.first)
    }
}
