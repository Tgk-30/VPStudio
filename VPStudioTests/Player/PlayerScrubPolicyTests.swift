import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@Suite("PlayerScrubPolicy Chapter Snap Constants")
struct PlayerScrubPolicyChapterSnapConstantsTests {
    @Test("Chapter snap threshold fraction")
    func chapterSnapThresholdFraction() {
        #expect(PlayerScrubPolicy.chapterSnapThresholdFraction == 0.008)
    }

    @Test("Chapter snap minimum seconds")
    func chapterSnapMinimumSeconds() {
        #expect(PlayerScrubPolicy.chapterSnapMinimumSeconds == 2.0)
    }

    @Test("Chapter snap maximum seconds")
    func chapterSnapMaximumSeconds() {
        #expect(PlayerScrubPolicy.chapterSnapMaximumSeconds == 12.0)
    }

    @Test("Minimum is less than maximum")
    func minLessThanMax() {
        #expect(PlayerScrubPolicy.chapterSnapMinimumSeconds < PlayerScrubPolicy.chapterSnapMaximumSeconds)
    }
}

@MainActor
@Suite("Chapter rail density and episode scope")
struct PlayerChapterRailTests {
    private func chapters(count: Int) -> [VPPlayerEngine.ChapterInfo] {
        (0..<count).map { index in
            .init(id: index, title: "Chapter \(index)", startTime: Double(index * 10), endTime: Double(index * 10 + 10))
        }
    }

    @Test func crowdedRailSeparatesNotchesButKeepsEachSnapAndTitle() throws {
        let engine = VPPlayerEngine()
        engine.loadChapters(chapters(count: 256).reversed())
        let clock = PlayerEpisodeTimeline(sourceDuration: 2_560, sourceTime: 0, episodeInterval: nil)
        let rail = PlayerChapterRail(chapters: engine.chapters, clock: clock)
        for width in [184.0, 300, 640, 1_000, 4_000] {
            let centers = rail.notchCenters(width: width)
            #expect(!centers.isEmpty && centers.count <= min(Int(width / 12), 96))
            #expect(zip(centers, centers.dropFirst()).allSatisfy { $1 - $0 >= 12 })
            #expect(centers.allSatisfy { $0 >= 6 && $0 <= width - 6 })
        }
        for entry in engine.chapters {
            let time = entry.startTime + 0.5
            let lookup = rail.chapterCandidates(near: time)
            #expect(lookup.count <= 2)
            #expect(PlayerScrubPolicy.previewChapterTitle(at: time, chapters: rail) == entry.title)
            guard entry.startTime > 0 else { continue }
            let snap = PlayerScrubPolicy.nearestChapterSnap(scrubTime: time, chapters: rail, duration: clock.duration)
            #expect(snap == entry.startTime)
        }
        let revision = UUID()
        var drag = try #require(PlayerScrubPolicy.DragSession(source: revision, startX: 92, width: 184, duration: 2_560))
        let committed = drag.finish(source: revision, startX: 92, translationX: 0, velocityX: 0, chapters: rail)
        #expect(committed?.snappedChapterTime == 1_280)
    }

    @Test func sparseChaptersStayAtAuthoredPositionsAndInvalidStartsCannotBreakLookup() {
        let engine = VPPlayerEngine()
        var input = chapters(count: 9)
        for (id, time) in [Double.nan, .infinity, -.infinity, -1].enumerated() {
            input.insert(.init(id: 100 + id, title: "Invalid", startTime: time, endTime: 130), at: 3)
        }
        engine.loadChapters(input)
        #expect(engine.chapters.map(\.id) == Array(0...8))
        let clock = PlayerEpisodeTimeline(sourceDuration: 80, sourceTime: 50, episodeInterval: nil)
        let rail = PlayerChapterRail(chapters: engine.chapters, clock: clock)
        #expect(rail.notchCenters(width: 240) == [30, 60, 90, 120, 150, 180, 210])
        for width in [CGFloat.nan, .infinity, -50, 0, 8] {
            #expect(rail.notchCenters(width: width).isEmpty)
        }
        #expect(rail.title(atSourceTime: .nan) == nil)
        #expect(PlayerScrubPolicy.previewChapterTitle(at: .infinity, chapters: rail) == nil)
    }

    @Test func everyScrubSurfaceStaysInsideTheVerifiedEpisodeEvenBeforeItsFirstMarker() {
        let engine = VPPlayerEngine()
        engine.loadChapters([
            .init(id: 0, title: "Previous credits", startTime: 596, endTime: 600),
            .init(id: 1, title: "Opening", startTime: 610, endTime: 620),
            .init(id: 2, title: "Act 1", startTime: 620, endTime: 1_200),
            .init(id: 3, title: "Next episode", startTime: 1_200, endTime: 1_400)
        ])
        let clock = PlayerEpisodeTimeline(sourceDuration: 1_400, sourceTime: 605, episodeInterval: 600..<1_200)
        let rail = PlayerChapterRail(chapters: engine.chapters, clock: clock)
        #expect(rail.title(atSourceTime: 605) == nil)
        #expect(rail.title(atSourceTime: 1_200) == nil)
        #expect(rail.notchCenters(width: 600) == [10])
        #expect(PlayerScrubPolicy.nearestChapterSnap(scrubTime: 599, chapters: rail, duration: 600) == nil)
        #expect(PlayerScrubPolicy.nearestChapterSnap(scrubTime: 19, chapters: rail, duration: 600) == 20)
        let reference: [PlayerScrubPolicy.ChapterBoundary] = [
            .init(startTime: 10, title: "Opening"), .init(startTime: 20, title: "Act 1")
        ]
        for elapsed in stride(from: 0.0, to: 600, by: 0.5) {
            let referenceTitle = PlayerScrubPolicy.previewChapterTitle(at: elapsed, chapters: reference)
            #expect(rail.title(atSourceTime: elapsed + 600) == referenceTitle)
            #expect(PlayerScrubPolicy.previewChapterTitle(at: elapsed, chapters: rail) == referenceTitle)
            let snap = PlayerScrubPolicy.nearestChapterSnap(scrubTime: elapsed, chapters: reference, duration: 600)
            #expect(PlayerScrubPolicy.nearestChapterSnap(scrubTime: elapsed, chapters: rail, duration: 600) == snap)
        }
    }

    #if os(visionOS)
    @Test(arguments: [false, true])
    func playedFillStaysVisibleAtTheNativeChapterLimit(dragging: Bool) throws {
        let engine = VPPlayerEngine()
        engine.duration = 2_560
        engine.currentTime = 1_600
        let count = PlayerViewStatePolicy.maximumNativeChapterCount
        func railInk(_ entries: [VPPlayerEngine.ChapterInfo]) throws -> Int {
            engine.loadChapters(entries)
            let bar = PlayerProgressScrubberView(engine: engine, isScrubbing: .constant(dragging),
                scrubTime: .constant(1_600), sourceRevision: UUID(), ownsSource: { true },
                motionAnimationsEnabled: false, seekInterval: 10, seekPreviewImage: nil,
                onScrubBegin: {}, onPreviewRequest: { _ in }, onSeek: { _ in Issue.record("Unexpected seek") },
                onScrubEnd: {}, rendersPreviewInTimeline: false)
                .frame(width: 184).padding(24).background(.black)
                .environment(\.dynamicTypeSize, .large).environment(\.colorScheme, .dark)
            let renderer = ImageRenderer(content: bar)
            renderer.scale = 2
            let image = try #require(renderer.cgImage)
            // Find the solid horizontal span before the playhead, excluding
            // the thumb. Neither clock has a line this long.
            let context = try #require(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
            return (0..<image.height).map { y in
                (58..<246).count { x in bytes[y * image.width + x] > 200 }
            }.max() ?? 0
        }
        let solid = try railInk([])
        let notched = try railInk(chapters(count: count))
        #expect(solid >= 180)
        #expect(notched >= solid * 3 / 4 && notched < solid)
        #expect(engine.currentTime == 1_600 && !engine.isPlaying)
    }
    #endif
}

@Suite("PlayerScrubPolicy Chapter Snap Distance")
struct PlayerScrubPolicyChapterSnapDistanceTests {
    @Test("Zero duration returns minimum")
    func zeroDuration() {
        #expect(PlayerScrubPolicy.chapterSnapDistance(duration: 0) == PlayerScrubPolicy.chapterSnapMinimumSeconds)
    }

    @Test("Negative duration returns minimum")
    func negativeDuration() {
        #expect(PlayerScrubPolicy.chapterSnapDistance(duration: -100) == PlayerScrubPolicy.chapterSnapMinimumSeconds)
    }

    @Test("NaN duration clamps to minimum")
    func nonFiniteDuration() {
        #expect(PlayerScrubPolicy.chapterSnapDistance(duration: .nan) == PlayerScrubPolicy.chapterSnapMinimumSeconds)
    }

    @Test("Short duration returns minimum")
    func shortDuration() {
        #expect(PlayerScrubPolicy.chapterSnapDistance(duration: 10) == PlayerScrubPolicy.chapterSnapMinimumSeconds)
    }

    @Test("Long duration returns maximum")
    func longDuration() {
        #expect(PlayerScrubPolicy.chapterSnapDistance(duration: 10000) == PlayerScrubPolicy.chapterSnapMaximumSeconds)
    }

    @Test("Medium duration is proportional")
    func mediumDuration() {
        let distance = PlayerScrubPolicy.chapterSnapDistance(duration: 1000)
        #expect(distance > PlayerScrubPolicy.chapterSnapMinimumSeconds)
        #expect(distance < PlayerScrubPolicy.chapterSnapMaximumSeconds)
    }
}

@Suite("PlayerScrubPolicy Nearest Chapter Snap")
struct PlayerScrubPolicyNearestChapterSnapTests {
    @Test("Zero duration returns nil")
    func zeroDuration() {
        let chapters = [PlayerScrubPolicy.ChapterBoundary(startTime: 60, title: "Chapter 1")]
        #expect(PlayerScrubPolicy.nearestChapterSnap(scrubTime: 30, chapters: chapters, duration: 0) == nil)
    }

    @Test("No chapters returns nil")
    func noChapters() {
        #expect(PlayerScrubPolicy.nearestChapterSnap(scrubTime: 30, chapters: [], duration: 3600) == nil)
    }

    @Test("Non-finite duration returns nil")
    func nonFiniteDurationReturnsNil() {
        let chapters = [PlayerScrubPolicy.ChapterBoundary(startTime: 60, title: "Chapter 1")]
        #expect(PlayerScrubPolicy.nearestChapterSnap(scrubTime: 30, chapters: chapters, duration: .nan) == nil)
    }

    @Test("Chapter at start time of 0 is ignored")
    func chapterAtZeroIgnored() {
        let chapters = [
            PlayerScrubPolicy.ChapterBoundary(startTime: 0, title: "Intro"),
            PlayerScrubPolicy.ChapterBoundary(startTime: 60, title: "Chapter 1")
        ]
        #expect(PlayerScrubPolicy.nearestChapterSnap(scrubTime: 5, chapters: chapters, duration: 3600) == nil)
    }

    @Test("Finds nearest chapter within threshold")
    func findsNearestChapter() {
        let chapters = [
            PlayerScrubPolicy.ChapterBoundary(startTime: 60, title: "Chapter 1"),
            PlayerScrubPolicy.ChapterBoundary(startTime: 120, title: "Chapter 2")
        ]
        #expect(PlayerScrubPolicy.nearestChapterSnap(scrubTime: 65, chapters: chapters, duration: 3600) == 60)
    }

    @Test("breaks ties by picking earliest chapter")
    func findsNearestChapterByDistanceThenEarliest() {
        let chapters = [
            PlayerScrubPolicy.ChapterBoundary(startTime: 70, title: "Earlier Chapter"),
            PlayerScrubPolicy.ChapterBoundary(startTime: 80, title: "Later Chapter")
        ]
        #expect(PlayerScrubPolicy.nearestChapterSnap(scrubTime: 75, chapters: chapters, duration: 3600) == 70)
    }

    @Test("finds nearest chapter regardless of chapter order")
    func findsNearestChapterWhenUnsorted() {
        let chapters = [
            PlayerScrubPolicy.ChapterBoundary(startTime: 80, title: "Chapter 1"),
            PlayerScrubPolicy.ChapterBoundary(startTime: 70, title: "Chapter 2")
        ]
        #expect(PlayerScrubPolicy.nearestChapterSnap(scrubTime: 74, chapters: chapters, duration: 3600) == 70)
    }

    @Test("Outside threshold returns nil")
    func outsideThreshold() {
        let chapters = [PlayerScrubPolicy.ChapterBoundary(startTime: 60, title: "Chapter 1")]
        #expect(PlayerScrubPolicy.nearestChapterSnap(scrubTime: 100, chapters: chapters, duration: 3600) == nil)
    }
}

@Suite("PlayerScrubPolicy Fine vs Coarse Scrubbing")
struct PlayerScrubPolicyFineCoarseScrubbingTests {
    @Test("Fine scrub velocity threshold")
    func fineScrubVelocityThreshold() {
        #expect(PlayerScrubPolicy.fineScrubVelocityThreshold == 80.0)
    }

    @Test("Fine scrub scale")
    func fineScrubScale() {
        #expect(PlayerScrubPolicy.fineScrubScale == 0.25)
    }

    @Test("Zero bar width returns zero")
    func zeroBarWidth() {
        #expect(PlayerScrubPolicy.scrubPercentDelta(translationX: 100, velocityX: 50, barWidth: 0) == 0)
    }

    @Test("Coarse scrubbing returns raw delta")
    func coarseScrubbing() {
        let delta = PlayerScrubPolicy.scrubPercentDelta(translationX: 100, velocityX: 200, barWidth: 1000)
        #expect(delta == 0.1)
    }

    @Test("Fine scrubbing scales delta down")
    func fineScrubbing() {
        let fineDelta = PlayerScrubPolicy.scrubPercentDelta(translationX: 100, velocityX: 50, barWidth: 1000)
        let coarseDelta = PlayerScrubPolicy.scrubPercentDelta(translationX: 100, velocityX: 200, barWidth: 1000)
        #expect(abs(fineDelta) < abs(coarseDelta))
    }

    @Test("Negative delta preserved")
    func negativeDelta() {
        let delta = PlayerScrubPolicy.scrubPercentDelta(translationX: -100, velocityX: 200, barWidth: 1000)
        #expect(delta == -0.1)
    }

    @Test("Non-finite translation returns zero")
    func nonFiniteTranslationReturnsZero() {
        #expect(
            PlayerScrubPolicy.scrubPercentDelta(
                translationX: .nan,
                velocityX: 50,
                barWidth: 1000
            ) == 0
        )
    }

    @Test("Non-finite velocity returns zero")
    func nonFiniteVelocityReturnsZero() {
        #expect(
            PlayerScrubPolicy.scrubPercentDelta(
                translationX: 100,
                velocityX: .infinity,
                barWidth: 1000
            ) == 0
        )
    }

    @Test("Non-finite bar width returns zero")
    func nonFiniteBarWidthReturnsZero() {
        #expect(
            PlayerScrubPolicy.scrubPercentDelta(
                translationX: 100,
                velocityX: 50,
                barWidth: .nan
            ) == 0
        )
    }
}

@Suite("PlayerScrubPolicy Preview")
struct PlayerScrubPolicyPreviewTests {
    @Test("Preview label formats time")
    func previewLabel() {
        let label = PlayerScrubPolicy.previewLabel(for: 125)
        #expect(!label.isEmpty)
    }

    @Test("Preview chapter title finds correct chapter")
    func previewChapterTitle() {
        let chapters = [
            PlayerScrubPolicy.ChapterBoundary(startTime: 0, title: "Intro"),
            PlayerScrubPolicy.ChapterBoundary(startTime: 60, title: "Chapter 1"),
            PlayerScrubPolicy.ChapterBoundary(startTime: 120, title: "Chapter 2")
        ]
        #expect(PlayerScrubPolicy.previewChapterTitle(at: 90, chapters: chapters) == "Chapter 1")
        #expect(PlayerScrubPolicy.previewChapterTitle(at: 130, chapters: chapters) == "Chapter 2")
    }

    @Test("uses chapter 0 marker for preview title")
    func previewChapterTitleUsesZeroChapter() {
        let chapters = [
            PlayerScrubPolicy.ChapterBoundary(startTime: 0, title: "Intro"),
            PlayerScrubPolicy.ChapterBoundary(startTime: 10, title: "Chapter 1"),
            PlayerScrubPolicy.ChapterBoundary(startTime: 20, title: "Chapter 2")
        ]
        #expect(PlayerScrubPolicy.previewChapterTitle(at: 5, chapters: chapters) == "Intro")
    }

    @Test("does not return title for non-finite times")
    func previewChapterTitleReturnsNilForNonFiniteTime() {
        let chapters = [
            PlayerScrubPolicy.ChapterBoundary(startTime: 10, title: "Chapter 1")
        ]
        #expect(PlayerScrubPolicy.previewChapterTitle(at: .nan, chapters: chapters) == nil)
    }

    @Test("preview title uses nearest previous chapter regardless of chapter order")
    func previewChapterTitleUnsorted() {
        let chapters = [
            PlayerScrubPolicy.ChapterBoundary(startTime: 120, title: "Chapter 2"),
            PlayerScrubPolicy.ChapterBoundary(startTime: 60, title: "Chapter 1"),
            PlayerScrubPolicy.ChapterBoundary(startTime: 0, title: "Intro")
        ]
        #expect(PlayerScrubPolicy.previewChapterTitle(at: 90, chapters: chapters) == "Chapter 1")
    }

    @Test("Preview chapter title returns nil for empty chapters")
    func previewChapterTitleEmpty() {
        #expect(PlayerScrubPolicy.previewChapterTitle(at: 90, chapters: []) == nil)
    }
}
