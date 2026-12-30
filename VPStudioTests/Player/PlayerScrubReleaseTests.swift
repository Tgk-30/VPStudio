import Foundation
import Testing
@testable import VPStudio

@Suite("Windowed scrub release")
struct PlayerScrubReleaseTests {
    private let source = UUID()

    @Test func releaseUsesTheFinalIncrementAndSnapsExactlyOnce() throws {
        let chapters = [PlayerScrubPolicy.ChapterBoundary(startTime: 50, title: "New chapter")]
        var drag = try #require(PlayerScrubPolicy.DragSession(source: source, startX: 80, width: 200, duration: 100))
        #expect(drag.preview(translationX: 8, velocityX: 500, chapters: chapters)?.time == 44)
        let finish = drag.finish(source: source, startX: 80, translationX: 18, velocityX: 500, chapters: chapters)
        #expect(finish?.time == 50)
        #expect(finish?.snappedChapterTime == 50)
        #expect(drag.finish(source: source, startX: 80, translationX: 18, velocityX: 500, chapters: chapters) == nil)
    }

    @Test func finalFineMotionDoesNotRescaleEarlierMovement() throws {
        var drag = try #require(PlayerScrubPolicy.DragSession(source: source, startX: 20, width: 100, duration: 100))
        #expect(drag.preview(translationX: 30, velocityX: 600, chapters: [])?.time == 50)
        let resolution = drag.finish(source: source, startX: 20, translationX: 38, velocityX: 12, chapters: [])
        let finish = try #require(resolution)
        #expect(abs(finish.time - 52) < 0.0001)
    }

    @Test func oldSourceAndWrongContactCannotCommitOrConsumeTheValidDrag() throws {
        var drag = try #require(PlayerScrubPolicy.DragSession(source: source, startX: 100, width: 250, duration: 120))
        _ = drag.preview(translationX: 0, velocityX: 0, chapters: [])
        #expect(drag.finish(source: UUID(), startX: 100, translationX: 20, velocityX: 500, chapters: []) == nil)
        #expect(drag.finish(source: source, startX: 99, translationX: 20, velocityX: 500, chapters: []) == nil)
        #expect(drag.finish(source: source, startX: 100, translationX: 0, velocityX: 0, chapters: [])?.time == 48)
    }

    @Test func aResetCanDiscardOnlyTheInactiveDragFromThatSource() throws {
        var drag = try #require(PlayerScrubPolicy.DragSession(source: source, startX: 100, width: 250, duration: 120))
        _ = drag.preview(translationX: 20, velocityX: 600, chapters: [])
        #expect(drag.canDiscardAfterReset(drag.id, source: source, contactActive: false))
        #expect(!drag.canDiscardAfterReset(drag.id, source: source, contactActive: true))
        #expect(!drag.canDiscardAfterReset(drag.id, source: UUID(), contactActive: false))

        let newContact = try #require(PlayerScrubPolicy.DragSession(source: source, startX: 100, width: 250, duration: 120))
        #expect(!newContact.canDiscardAfterReset(drag.id, source: source, contactActive: false))
        #expect(newContact.canDiscardAfterReset(newContact.id, source: source, contactActive: false))
    }

    @Test func aSuccessfulReleaseStillCommitsWhenGestureStateHasReset() throws {
        var drag = try #require(PlayerScrubPolicy.DragSession(source: source, startX: 50, width: 100, duration: 100))
        #expect(drag.canDiscardAfterReset(drag.id, source: source, contactActive: false))
        #expect(drag.finish(source: source, startX: 50, translationX: 10, velocityX: 600, chapters: [])?.time == 60)
        #expect(!drag.canDiscardAfterReset(drag.id, source: source, contactActive: false))
    }

    @Test func tapKeepsItsContactPointAndInvalidInputsDoNotSeekToZero() throws {
        #expect(PlayerScrubPolicy.DragSession(source: source, startX: .nan, width: 100, duration: 100) == nil)
        #expect(PlayerScrubPolicy.DragSession(source: source, startX: 0, width: 100, duration: 0) == nil)
        #expect(PlayerScrubPolicy.DragSession(source: source, startX: 0, width: 100, duration: .infinity) == nil)
        var tap = try #require(PlayerScrubPolicy.DragSession(source: source, startX: 50, width: 200, duration: 180))
        #expect(tap.preview(translationX: 0, velocityX: 0, chapters: [])?.time == 45)
        #expect(tap.finish(source: source, startX: 50, translationX: 0, velocityX: 0, chapters: [])?.time == 45)

        var invalid = try #require(PlayerScrubPolicy.DragSession(source: source, startX: 50, width: 200, duration: 180))
        #expect(invalid.finish(source: source, startX: 50, translationX: .nan, velocityX: 0, chapters: []) == nil)
        #expect(invalid.finish(source: source, startX: 50, translationX: 0, velocityX: 0, chapters: []) == nil)
    }

    @Test func exactEndpointsAndOutOfRangeChaptersDoNotStealTheSeek() {
        let chapters = [
            PlayerScrubPolicy.ChapterBoundary(startTime: 1, title: "Opening"),
            PlayerScrubPolicy.ChapterBoundary(startTime: 99, title: "Credits"),
        ]
        #expect(PlayerScrubPolicy.resolveScrub(percent: 0, chapters: chapters, duration: 100).time == 0)
        #expect(PlayerScrubPolicy.resolveScrub(percent: 1, chapters: chapters, duration: 100).time == 100)
        let invalid = [PlayerScrubPolicy.ChapterBoundary(startTime: 101, title: "Past end")]
        #expect(PlayerScrubPolicy.resolveScrub(percent: 0.996, chapters: invalid, duration: 100).snappedChapterTime == nil)
    }

    @Test func wideningTheRailKeepsThePreviewAndScalesOnlyNewMotion() throws {
        var drag = try #require(PlayerScrubPolicy.DragSession(source: source, startX: 50, width: 200, duration: 64))
        #expect(drag.preview(translationX: 25, velocityX: 500, chapters: [])?.time == 24)
        let id = drag.id
        let adopted = drag.adoptTimeline(width: 400, duration: 64)
        #expect(adopted && drag.id == id && drag.owns(source: source, startX: 50))
        #expect(drag.resolution(chapters: []).time == 24)
        let target = drag.finish(source: source, startX: 50, translationX: 50, velocityX: 500, chapters: [])
        #expect(target?.time == 28)
        #expect(drag.finish(source: source, startX: 50, translationX: 50, velocityX: 500, chapters: []) == nil)
    }

    @Test func aCorrectedDurationKeepsTheTimestampAndStopsAtTheNewEnd() throws {
        var drag = try #require(PlayerScrubPolicy.DragSession(source: source, startX: 150, width: 200, duration: 120))
        #expect(drag.preview(translationX: 0, velocityX: 0, chapters: [])?.time == 90)
        let longer = drag.adoptTimeline(width: 200, duration: 180)
        #expect(longer && drag.resolution(chapters: []).time == 90)
        let shorter = drag.adoptTimeline(width: 200, duration: 80)
        let chapters = [PlayerScrubPolicy.ChapterBoundary(startTime: 79, title: "Final scene")]
        #expect(shorter && drag.resolution(chapters: chapters).time == 80)
        let target = drag.finish(source: source, startX: 150, translationX: 0, velocityX: 0, chapters: chapters)
        #expect(target?.time == 80 && target?.isSnapped == false)
    }

    @Test func unusableOrEndedGeometryDoesNotReplaceTheDrag() throws {
        var drag = try #require(PlayerScrubPolicy.DragSession(source: source, startX: 50, width: 200, duration: 64))
        let missingRail = drag.adoptTimeline(width: 0, duration: 64)
        let missingDuration = drag.adoptTimeline(width: 400, duration: .infinity)
        #expect(!missingRail && !missingDuration && drag.resolution(chapters: []).time == 16)
        _ = drag.finish(source: source, startX: 50, translationX: 0, velocityX: 0, chapters: [])
        let afterEnd = drag.adoptTimeline(width: 400, duration: 96)
        #expect(!afterEnd)
    }

    @Test func sharedScrubberRebasesWithoutSeekingAndRechecksGeometryOnRelease() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let start = try #require(source.range(of: "private func rebaseScrub(onRailWidth"))
        let end = try #require(source.range(of: "private func scrubberAccessibilityValue", range: start.upperBound..<source.endIndex))
        let rebase = source[start.upperBound..<end.lowerBound]
        #expect(rebase.contains("session.id != pendingDragResetID"))
        #expect(rebase.contains("preview(position, clock: clock)") && !rebase.contains("onSeek("))
        #expect(rebase.contains("guard dragEpisodeInterval == clock.episodeInterval"))
        let preview = try #require(source.range(of: "private func preview(_ position:", options: .backwards,
            range: source.startIndex..<start.lowerBound))
        #expect(source[preview.lowerBound..<start.lowerBound].contains("onPreviewRequest(target)"))
        #expect(source[preview.lowerBound..<start.lowerBound].contains("clock.seekTarget(at: position.time)"))
        let commit = try #require(source.range(of: "let target = session.finish(source: sourceRevision", range: end.upperBound..<source.endIndex))
        let onEnded = try #require(source.range(of: ".onEnded { value in", options: .backwards,
            range: end.upperBound..<commit.lowerBound))
        #expect(source[onEnded.upperBound..<commit.lowerBound].contains("session.adoptTimeline(width: Double(barWidth), duration: duration)"))
        #expect(source[onEnded.upperBound..<commit.lowerBound].contains("guard dragEpisodeInterval == clock.episodeInterval"))
        #expect(source.contains(".onChange(of: barWidth) { _, width in rebaseScrub(onRailWidth: width, duration: duration) }"))
        #expect(source.contains(".onChange(of: duration) { _, duration in rebaseScrub(onRailWidth: barWidth, duration: duration) }"))
    }
}
