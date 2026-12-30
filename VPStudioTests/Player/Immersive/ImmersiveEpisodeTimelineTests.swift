import SwiftUI
import Testing
@testable import VPStudio

#if os(visionOS)
@Suite("Immersive episode transport clock")
@MainActor
struct ImmersiveEpisodeTimelineTests {
    @Test func roomSeekKeepsTheExactSourceTimeAndRejectsAnOutdatedClock() throws {
        let source = UUID()
        let interval: Range<TimeInterval> = 1_200..<1_800
        let request = ImmersiveTimelineSeek(sourceRevision: source, time: 1_320.375, episodeInterval: interval)
        #expect(request.resolvedTime(sourceRevision: source, seekableDuration: 3_600, episodeInterval: interval) == 1_320.375)
        #expect(request.resolvedTime(sourceRevision: source, seekableDuration: 3_600) == nil)
        #expect(request.resolvedTime(sourceRevision: source, seekableDuration: 3_600, episodeInterval: 1_200..<1_900) == nil)
        #expect(request.resolvedTime(sourceRevision: UUID(), seekableDuration: 3_600, episodeInterval: interval) == nil)
        #expect(request.resolvedTime(sourceRevision: source, seekableDuration: 0, episodeInterval: interval) == nil)
        let legacy = ImmersiveTimelineSeek(sourceRevision: source, time: 1_320.375)
        #expect(legacy.resolvedTime(sourceRevision: source, seekableDuration: 3_600, episodeInterval: interval) == nil)

        let lastFrame = ImmersiveTimelineSeek(sourceRevision: source, time: 1_799.99, episodeInterval: interval)
        #expect(lastFrame.resolvedTime(sourceRevision: source, seekableDuration: 3_600, episodeInterval: interval) == 1_799.75)
        let adjacent = ImmersiveTimelineSeek(sourceRevision: source, time: 1_800, episodeInterval: interval)
        #expect(adjacent.resolvedTime(sourceRevision: source, seekableDuration: 3_600, episodeInterval: interval) == nil)
    }

    @Test func chapterReflowAndSourceReplacementRetireTheRoomContact() throws {
        let engine = VPPlayerEngine()
        engine.playbackState = .playing
        engine.currentTime = 1_260
        engine.duration = 3_600
        let source = engine.immersiveTimelineRevision
        let original: Range<TimeInterval> = 1_200..<1_800
        engine.updateImmersiveEpisodeClock(.init(sourceRevision: source, interval: original))
        let preview = engine.immersiveScrubFeedback
        let contact = preview.begin(sourceRevision: source, episodeInterval: original)
        // The room must hold auto-next even before a frame or clock sample
        // exists, including when this source cannot make thumbnails.
        #expect(preview.hasContact(for: source))
        #expect(preview.presentation(for: source, episodeInterval: original) == nil)
        preview.move(to: 1_350.375, duration: engine.duration, contact: contact)
        let shown = try #require(preview.presentation(for: source, episodeInterval: original))
        #expect(shown.time == 1_350.375 && shown.elapsed == 150.375)
        #expect(preview.presentation(for: source) == nil)
        #expect(preview.presentation(for: source, episodeInterval: 1_175..<1_800) == nil)

        engine.updateImmersiveEpisodeClock(.init(sourceRevision: source, interval: 1_175..<1_800))
        preview.move(to: 1_350.375, duration: engine.duration, contact: contact)
        #expect(!preview.hasContact(for: source))
        #expect(preview.presentation(for: source, episodeInterval: original) == nil)
        engine.invalidateImmersiveTimeline()
        engine.updateImmersiveEpisodeClock(.init(sourceRevision: source, interval: original))
        #expect(engine.immersiveEpisodeInterval == nil)
        engine.updateImmersiveEpisodeClock(.init(sourceRevision: engine.immersiveTimelineRevision, interval: original))
        #expect(engine.immersiveEpisodeTimeline.episodeInterval == original)
        engine.currentTime = 1_801 // Deliberate jump through the full Chapters list.
        #expect(engine.immersiveEpisodeTimeline.episodeInterval == nil)
        #expect(engine.immersiveEpisodeTimeline.elapsed(at: 1_801) == 1_801)
    }

    @Test func roomRailAndPreviewRenderWithTheSameEpisodeClock() throws {
        let engine = VPPlayerEngine()
        engine.duration = 3_600
        engine.currentTime = 3_360
        engine.currentTitle = "The long signal"
        engine.playbackState = .playing
        engine.loadChapters([
            .init(id: 0, title: "Episode 1", startTime: 0, endTime: 3_300),
            .init(id: 1, title: "S02E04", startTime: 3_300, endTime: 3_600)
        ])
        let scope = ImmersiveEpisodeClockScope(sourceRevision: engine.immersiveTimelineRevision, interval: 3_300..<3_600)
        engine.updateImmersiveEpisodeClock(scope)
        #expect(engine.immersiveEpisodeTimeline.duration == 300)
        #expect(engine.immersiveEpisodeTimeline.elapsed(at: engine.currentTime) == 60)

        for (label, size) in [("standard", DynamicTypeSize.large), ("largest", .accessibility5)] {
            let timeline = ImmersivePlayerTimeline(engine: engine, motionAnimationsEnabled: false,
                seekInterval: 10, forwardSeekInterval: 30)
            try capture(timeline, size: size, label: "room-rail-\(label)")

            let contact = engine.immersiveScrubFeedback.begin(sourceRevision: scope.sourceRevision, episodeInterval: scope.interval)
            engine.immersiveScrubFeedback.move(to: 3_450, duration: engine.duration, contact: contact)
            try capture(ImmersiveMediaHeader(engine: engine), size: size, label: "room-preview-\(label)")
            engine.immersiveScrubFeedback.end(contact)
        }
        #expect(engine.currentTime == 3_360)
    }

    @Test func previewAtChapterStartCannotDecodeThePreviousEpisodesBucket() async throws {
        let fixture = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/NativeMedia/NativeMediaCombinedEpisodeChapters.mkv")
        let input = PlayerSeekPreviewInput(local: fixture)
        let interval: Range<TimeInterval> = 6.125..<12
        let oldBucket = try #require(input.bucket(at: 6.125, duration: 12))
        #expect(oldBucket == 5 && input.bucket(at: 6.125, duration: 12, episodeInterval: interval) == nil)
        let safeBucket = try #require(input.bucket(at: 10.5, duration: 12, episodeInterval: interval))
        #expect(safeBucket == 10)
        let oldResult = await input.image(at: oldBucket)
        let currentResult = await input.image(at: safeBucket)
        let oldPicture = try #require(oldResult)
        let currentPicture = try #require(currentResult)
        let before = try centerPixel(oldPicture)
        let after = try centerPixel(currentPicture)
        #expect(before[2] > 140 && before[2] > before[1] + 80)
        #expect(after[1] > 70 && after[1] > after[2] + 48)
    }

    private func capture(_ view: some View, size: DynamicTypeSize, label: String) throws {
        let surface = view.frame(width: 520).padding(16).background(.black)
            .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, size)
        let renderer = ImageRenderer(content: surface)
        renderer.scale = 2
        let image = try #require(renderer.uiImage)
        #expect(image.size.width == 552 && image.size.height > 45)
        if let folder = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_PROGRESSIVE_OUTPUT"] {
            try #require(image.pngData()).write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(label).png"))
        }
    }

    private func centerPixel(_ image: CGImage) throws -> [Int] {
        let rgba = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue))
        rgba.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let bytes = try #require(rgba.data).assumingMemoryBound(to: UInt8.self)
        return (0..<3).map { Int(bytes[$0]) }
    }
}
#endif
