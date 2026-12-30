import Foundation
import CoreGraphics
import SwiftUI
import Testing
@testable import VPStudio

#if os(visionOS)
import UIKit
#endif

@MainActor
@Suite("Continue Watching card layout", .serialized)
struct ContinueWatchingCardLayoutTests {
    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func missingArtworkUsesTheTextCardAndWarmArtworkKeepsItsSlot(size: DynamicTypeSize) throws {
        var preview = episode(title: "The Long Midnight at the Harbour")
        let artless = try sizedCard(preview, size: size)
        preview.episodeStillPath = "https://image.tmdb.org/t/p/w500/card-geometry-\(UUID()).jpg"
        let cold = try sizedCard(preview, size: size)
        let still = try #require(preview.episodeStillURL)
        let frame = try #require(CGContext(data: nil, width: 320, height: 180, bitsPerComponent: 8, bytesPerRow: 1280,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        frame.setFillColor(CGColor(red: 0.75, green: 0.2, blue: 0.18, alpha: 1))
        frame.fill(CGRect(x: 0, y: 0, width: 320, height: 180))
        SecureArtworkMemoryCache.shared.store(try #require(frame.makeImage()), for: still,
            maximumPixelSize: MediaCardPresentation.continueWatching.maximumPixelSize)
        let warm = try sizedCard(preview, size: size)

        #expect(artless.width == warm.width && Double(warm.width) / 2 == MediaCardPresentation.continueWatching.width)
        #expect(cold.height == warm.height)
        let slotPixels = 2 * Int(MediaCardPresentation.continueWatching.height)
        #expect(warm.height - artless.height == slotPixels)
        #expect(try actionWidth(cold) == actionWidth(warm))
    }

    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func aShortBookmarkSurvivesCardClippingButPlayNextHasNoProgress(size: DynamicTypeSize) throws {
        let swatch = ImageRenderer(content: VPColor.accentLight.frame(width: 2, height: 2))
        let sample = try #require(swatch.cgImage)
        let color = try #require(bitmap(sample).first)
        let preview = episode(title: "Tide Country")
        func marks(_ progress: Double?, next: Bool = false) throws -> [Int] {
            let image = try sizedCard(preview, size: size, progress: progress, next: next)
            let pixels = try bitmap(image)
            return pixels.indices.compactMap { pixels[$0] == color ? $0 % image.width : nil }
        }

        let start = try marks(1.0 / 1_200)
        let middle = try marks(0.5)
        let inset = Int(2 * ContinueWatchingMenuSlot.horizontalInset)
        #expect(start.count >= 20)
        #expect(start.min() == middle.min())
        #expect((start.min() ?? 0) >= inset)
        #expect(abs((middle.max() ?? 0) - Int(MediaCardPresentation.continueWatching.width)) <= 2)
        #expect(try marks(nil).isEmpty)
        #expect(try marks(.nan).isEmpty)
        #expect(try marks(0).isEmpty)
        #expect(try marks(0.8, next: true).isEmpty)
    }

    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func queuedAndResumableEpisodesShareTheSameFooterHeight(size: DynamicTypeSize) throws {
        var preview = episode(title: "Harbor")
        for withArtwork in [false, true] {
            if withArtwork { preview.episodeStillPath = "/harbor-s2e4.jpg" }
            let resume = try sizedCard(preview, size: size)
            let unstarted = try sizedCard(preview, size: size, progress: nil, next: true)
            let unknown = try sizedCard(preview, size: size, progress: nil)
            #expect(resume.height == unstarted.height)
            #expect(resume.height == unknown.height)
        }
    }

    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func separateOptionsTargetDoesNotCoverArtworkTextOrPlaybackAction(size: DynamicTypeSize) throws {
        var preview = episode(title: "The Long Midnight at the Harbour")
        preview.episodeStillPath = "https://image.tmdb.org/t/p/w500/planned-slot.jpg"
        let ordinary = try sizedCard(preview, size: size)
        let measured = try sizedCard(preview, size: size, markOptions: true)
        #expect(ordinary.width == measured.width && ordinary.height == measured.height)
        let markerBounds = try markerRegion(measured)
        #expect(markerBounds.width == 2 * VPSpace.minTapTarget && markerBounds.height == 2 * VPSpace.minTapTarget)
        // The drawn 44 pt button, not its target, ends with the progress bar and the pill beside it
        // (candidate 93 had it 8 pt further in on both sides).
        let drawn = markerBounds.insetBy(dx: 2 * ContinueWatchingMenuSlot.targetOverhang, dy: 2 * ContinueWatchingMenuSlot.targetOverhang)
        #expect(drawn.width == 88 && drawn.height == 88)
        #expect(drawn.maxX == CGFloat(measured.width) - 2 * ContinueWatchingMenuSlot.horizontalInset)
        #expect(size.isAccessibilitySize ? drawn.minY == 2 * ContinueWatchingMenuSlot.verticalInset
            : drawn.maxY == CGFloat(measured.height) - 2 * ContinueWatchingMenuSlot.verticalInset)
        let pixels = try bitmap(ordinary)
        // The target's square corner may leave the card's rounded one; the button's own shape does not.
        let bounds = [Int(drawn.minX), Int(markerBounds.maxX), Int(drawn.minY), Int(drawn.maxY)]
        var colors = Set<UInt32>()
        for y in bounds[2]..<bounds[3] {
            for x in bounds[0]..<bounds[1] { colors.insert(pixels[y * ordinary.width + x]) }
        }
        // The slot is entirely footer material, not text ink, the white
        // play cue or the artwork/matte. The test marker is not a Menu render.
        #expect(colors.count == 1)
    }

    #if os(visionOS)
    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func seriesEpisodeShortcutKeepsTheHomeShelfSizeWhileOpening(size: DynamicTypeSize) throws {
        let current = episode(title: "Thousand-Year Stories")
        let next = MediaPreview(id: "resume-next", type: .series, title: "Harbour Lights", episodeId: "s3e1",
            seasonNumber: 3, episodeNumber: 1, episodeTitle: "The First Crossing")
        let film = MediaPreview(id: "resume-film", type: .movie, title: "Evening Train")
        var playback = 0
        var episodes = 0
        func tile(_ item: MediaPreview, opening: Bool) -> some View {
            let offersNext = item.id == next.id
            let browse: (() -> Void)? = item.type == .series ? { episodes += 1 } : nil
            func primary(_ reservesMenu: Bool) -> some View {
                Button { playback += 1 } label: {
                    MediaCardView(item: item, progressPercent: item.id == current.id ? 0.4 : nil,
                        isResuming: opening && item.id == current.id, presentation: .continueWatching,
                        offersNextEpisode: offersNext, reservesContinueWatchingMenu: reservesMenu)
                }
                .buttonStyle(.plain)
                .disabled(opening)
            }
            #if VPSTUDIO_EPISODE_SHORTCUT_BASELINE
            let actions = ContinueWatchingCardActions(onDetails: {}, onEpisodes: browse, onRemove: {})
            return primary(true).placingContinueWatchingOptions(accessibilityText: size.isAccessibilitySize) {
                ContinueWatchingCardMenu(accessibilityTitle: item.title, actions: actions).disabled(opening)
            }
            #else
            return ContinueWatchingCardTile(item: item, actions: .init(onDetails: {}, onRemove: {}),
                onEpisodes: browse, actionsDisabled: opening) { reservesMenu in
                primary(reservesMenu)
            }
            #endif
        }

        func render(opening: Bool) throws -> UIImage {
            let content = HStack(alignment: .top, spacing: 12) {
                tile(current, opening: opening)
                tile(next, opening: opening)
                tile(film, opening: opening)
            }
                .frame(width: 1040)
                .padding(.vertical, 20)
                .background(VPColor.abyss)
                .environment(\.artworkDemandSuspended, true)
                .environment(\.dynamicTypeSize, size)
                .environment(\.colorScheme, .dark)
            let renderer = ImageRenderer(content: content)
            renderer.scale = 2
            let image = try #require(renderer.uiImage)
            if let output = ProcessInfo.processInfo.environment["VPSTUDIO_HOME_EPISODE_SHORTCUT_RENDER"] {
                let filename = "\(size)-\(opening ? "opening" : "ready").png"
                try #require(image.pngData()).write(to: URL(fileURLWithPath: output).appendingPathComponent(filename))
            }
            return image
        }
        let ready = try render(opening: false)
        let opening = try render(opening: true)
        #expect(ready.size.width == 1040 && ready.size == opening.size)
        #expect(playback == 0 && episodes == 0)
    }

    /// Candidate 88, Home at the standard size (`look-sharp-home.jpg`): the episode's card stood
    /// 22 pt above the films beside it and ran over its own Episodes row, and its More button
    /// was outside the card while theirs were inside. The real shelf row, a short film title, an
    /// episode with its own title line, and a film whose title takes two lines: one top edge,
    /// More inside every card, the Episodes shortcut under its own card and clear of it; at the
    /// standard size one lower edge too.
    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func cardsInTheShelfShareTheirEdgesAndTheEpisodesShortcutHangsBelow(size: DynamicTypeSize) async throws {
        let film = MediaPreview(id: "row-film", type: .movie, title: "Evening Train")
        var series = MediaPreview(id: "row-series", type: .series, title: "Harbour Lights")
        series.episodeId = "s3e1"
        series.seasonNumber = 3
        series.episodeNumber = 1
        series.episodeTitle = "The First Crossing"
        let long = MediaPreview(id: "row-long", type: .movie, title: "A Long Midnight at the Harbour of Glass and Salt")
        let items = [film, series, long]
        let progress = Dictionary(uniqueKeysWithValues: items.map { ($0.continueWatchingRowID, 0.4) })
        let row = MediaRow(title: "Continue Watching", items: items, progressByItemID: progress,
            cardPresentation: .continueWatching, allowsEntranceAnimation: false,
            onViewDetails: { _ in }, onBrowseEpisodes: { _ in }, onRemoveFromShelf: { _ in }, onSelect: { _ in })
            .environment(IsolatedAppState.make())
            .environment(\.artworkDemandSuspended, true)
            .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
        let host = SwiftUIViewDiagnosticHost.LiveHost(row, width: 1_280, height: size.isAccessibilitySize ? 1_400 : 620)
        defer { host.close() }
        func buttons(_ match: (NSObject) -> Bool) -> [CGRect] {
            SwiftUIViewDiagnosticHost.elements(host.rootView)
                .filter { $0.accessibilityTraits.contains(.button) && match($0) }
                .map(\.accessibilityFrame).sorted { $0.minX < $1.minX }
        }
        func cards() -> [CGRect] { buttons { $0.accessibilityHint == "Resume from your saved position." } }
        func more() -> [CGRect] { buttons { ($0.accessibilityLabel ?? "").hasPrefix("More options for") } }
        func episodes() -> [CGRect] { buttons { ($0.accessibilityLabel ?? "").hasPrefix("Browse episodes for") } }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { cards().count == 3 && more().count == 3 && episodes().count == 1 },
                     "found \(cards().count) cards, \(more().count) More, \(episodes().count) Episodes: \(host.accessibleText())")
        let found = cards(), menus = more(), shortcut = try #require(episodes().first)
        print("CW_ROW \(size) cards=\(found) more=\(menus) episodes=\(shortcut)")
        let tops = found.map(\.minY), bottoms = found.map(\.maxY)
        #expect((tops.max() ?? 0) - (tops.min() ?? 0) <= 0.5, "the cards do not share a top edge: \(tops)")
        if !size.isAccessibilitySize {
            #expect((bottoms.max() ?? 0) - (bottoms.min() ?? 0) <= 0.5, "the cards do not share a lower edge: \(bottoms)")
        }
        for (card, menu) in zip(found, menus) {
            #expect(card.insetBy(dx: -0.5, dy: -0.5).contains(menu), "More at \(menu) is not inside its card \(card)")
        }
        // The shortcut belongs to the episode, the second card: under it, in its column, clear of it.
        let own = found[1]
        #expect(shortcut.minY >= own.maxY + 4, "the Episodes shortcut at \(shortcut) runs into its card \(own)")
        #expect(shortcut.minX >= own.minX - 0.5 && shortcut.maxX <= own.maxX + 0.5, "the shortcut is not under its own card")
        for card in found {
            #expect(!card.insetBy(dx: 1, dy: 1).intersects(shortcut), "a card at \(card) overlaps the Episodes shortcut \(shortcut)")
        }
    }
    #endif

    @Test(arguments: [DynamicTypeSize.large, .xxxLarge, .accessibility5])
    func openingKeepsTheCardAndItsActionInPlace(size: DynamicTypeSize) throws {
        for (index, title) in ["Quiet Harbour", "The Midnight Shift", "After the Last Train",
                               "After the Last Train at 7", "The Midnight Shift Ends", "The Night Train Arrives",
                               "A Long Midnight at the Harbour", "Tomorrow Is Never Quite the Same"].enumerated() {
            for menu in [false, true] {
                let before = try render(title: title, size: size, opening: false, index: index, reservesMenu: menu)
                let during = try render(title: title, size: size, opening: true, index: index, reservesMenu: menu)
                #expect(before.size == during.size, "Opening changed the card footprint for \(title) at \(size), menu \(menu).")
                // Different ink can change the longest fully white scanline by
                // one antialiased pixel even when the rounded cap hasn't moved.
                #expect(abs(before.action.lowerBound - during.action.lowerBound) <= 1
                        && abs(before.action.upperBound - during.action.upperBound) <= 1,
                        "Opening moved the action for \(title) at \(size), menu \(menu).")
            }
        }
    }

    private func render(title: String, size: DynamicTypeSize, opening: Bool, index: Int, reservesMenu: Bool) throws
        -> (size: CGSize, action: Range<Int>) {
        var item = MediaPreview(id: "resume-\(index)", type: .series, title: title)
        item.episodeId = "s2e4"
        item.seasonNumber = 2
        item.episodeNumber = 4
        item.episodeTitle = "Night Signal"

        let renderer = ImageRenderer(content: MediaCardView(item: item, progressPercent: 0.40, isResuming: opening,
            presentation: .continueWatching, remainingSeconds: 1_700, reservesContinueWatchingMenu: reservesMenu)
            .environment(\.dynamicTypeSize, size)
            .environment(\.colorScheme, .dark))
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        #if canImport(UIKit)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_RESUME_GEOMETRY_OUTPUT"] {
            let filename = "\(size)-\(index)-\(opening ? "opening" : "idle")\(reservesMenu ? "-menu" : "").png"
            let data = try #require(renderer.uiImage?.pngData())
            try data.write(to: URL(fileURLWithPath: output).appendingPathComponent(filename))
        }
        #endif
        return (CGSize(width: image.width, height: image.height), try actionWidth(image))
    }

    private func episode(title: String) -> MediaPreview {
        var item = MediaPreview(id: "resume-focused", type: .series, title: title)
        item.episodeId = "s2e4"
        item.seasonNumber = 2
        item.episodeNumber = 4
        item.episodeTitle = "Night Signal"
        return item
    }

    private func sizedCard(_ preview: MediaPreview, size: DynamicTypeSize, markOptions: Bool = false,
                           progress: Double? = 0.40, next: Bool = false) throws -> CGImage {
        let content = MediaCardView(item: preview, progressPercent: progress, presentation: .continueWatching,
            remainingSeconds: 1_700, offersNextEpisode: next, reservesContinueWatchingMenu: true)
            .placingContinueWatchingOptions(accessibilityText: size.isAccessibilitySize) {
                if markOptions {
                    Color(red: 1, green: 0, blue: 1)
                        .frame(width: VPSpace.minTapTarget, height: VPSpace.minTapTarget)
                }
            }
            .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
            .environment(\.artworkDemandSuspended, true)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        return try #require(renderer.cgImage)
    }

    private func bitmap(_ image: CGImage) throws -> [UInt32] {
        let context = try #require(CGContext(data: nil, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let data = try #require(context.data).assumingMemoryBound(to: UInt32.self)
        return (0..<(image.width * image.height)).map { UInt32(bigEndian: data[$0]) }
    }

    private func markerRegion(_ image: CGImage) throws -> CGRect {
        let pixels = try bitmap(image)
        var x0 = image.width, x1 = -1, y0 = image.height, y1 = -1
        for (index, value) in pixels.enumerated() where value == 0xFF00FFFF {
            let x = index % image.width, y = index / image.width
            x0 = min(x0, x); x1 = max(x1, x)
            y0 = min(y0, y); y1 = max(y1, y)
        }
        try #require(x0 <= x1 && y0 <= y1)
        return CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1)
    }

    // In this dark, artwork-free fixture the CTA capsule is the only
    // contiguous white fill. Measure one scanline just inside its top edge,
    // above any ink: ImageRenderer draws a tall placeholder for the spinner.
    private func actionWidth(_ image: CGImage) throws -> Range<Int> {
        let stride = image.width * 4
        let context = try #require(CGContext(data: nil, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: stride, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        func longestRun(_ y: Int) -> Range<Int> {
            var longest = 0..<0, start = 0
            for x in 0..<image.width {
                let i = y * stride + x * 4
                if (0..<4).allSatisfy({ pixels[i + $0] >= 240 }) {
                    if x + 1 - start > longest.count { longest = start..<(x + 1) }
                } else {
                    start = x + 1
                }
            }
            return longest
        }
        let top = try #require((0..<image.height).first { longestRun($0).count >= 80 })
        let best = longestRun(min(image.height - 1, top + 4))
        try #require(best.count >= 80)
        return best
    }
}
