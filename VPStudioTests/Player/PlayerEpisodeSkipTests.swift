import Foundation
import Testing
@testable import VPStudio

@Suite("Episode-scoped chapter actions")
@MainActor
struct PlayerEpisodeSkipTests {
    private typealias Chapter = VPPlayerEngine.ChapterInfo
    private typealias Policy = PlayerSkipMarkerPolicy
    private let file = "Fixture.S02E01E04E06.mkv"
    private let chapters: [Chapter] = [
        .init(id: 1, title: "S02E01", startTime: 0, endTime: 20),
        .init(id: 2, title: "Intro", startTime: 20, endTime: 110),
        .init(id: 3, title: "S02E04", startTime: 600, endTime: 620),
        .init(id: 5, title: "Previously On", startTime: 600, endTime: 620.125),
        .init(id: 7, title: "Intro", startTime: 620.125, endTime: 710.375),
        .init(id: 8, title: "Credits", startTime: 1050, endTime: 1200),
        .init(id: 9, title: "Post-Credits Scene", startTime: 1140.625, endTime: 1200),
        .init(id: 10, title: "S02E06", startTime: 1200, endTime: 1220),
        .init(id: 11, title: "OP2", startTime: 1220, endTime: 1310),
        .init(id: 12, title: "ED", startTime: 1650, endTime: 1800)
    ]

    private func load(_ engine: VPPlayerEngine, episode: Int = 4, excluding: Set<Int> = []) {
        engine.loadChapters(chapters.reversed().filter { !excluding.contains($0.id) },
                            episodeID: "opaque-\(episode)",
                            coordinate: .init(season: 2, episode: episode), fileName: file)
    }

    @Test func middleEpisodeClassifiesRelativeToItsOwnRuntimeAndSeeksOnTheSourceClock() throws {
        let engine = VPPlayerEngine()
        engine.currentTime = 630
        load(engine)
        #expect(engine.skipMarkers.isEmpty)
        engine.duration = 1800
        #expect(engine.activeSkipMarker?.kind == .intro)
        #expect(engine.chapters.count == chapters.count)
        #expect(engine.skipMarkers.map(\.kind) == [.recap, .intro, .credits])
        let revision = UUID()
        for (time, target) in [(600.0, 620.125), (620.125, 710.375), (1120, 1140.625)] {
            engine.currentTime = time
            let marker = try #require(engine.activeSkipMarker)
            let request = PlayerChapterSkipRequest(sourceRevision: revision, marker: marker)
            #expect(request.resolvedTime(sourceRevision: revision, markers: engine.skipMarkers,
                currentTime: time, duration: engine.duration) == target)
            #expect(request.resolvedTime(sourceRevision: UUID(), markers: engine.skipMarkers,
                currentTime: time, duration: engine.duration) == nil)
        }
        for time in [22.0, 598, 619, 709, 730, 1139.125, 1140.625, 1200, 1260, 1700] {
            engine.currentTime = time
            #expect(engine.activeSkipMarker == nil)
        }
        #expect(engine.isInAuthoredCredits(at: 1140.624))
        #expect(!engine.isInAuthoredCredits(at: 1140.625))
    }

    @Test func identicalTableCanMoveBetweenEpisodesWithoutRetainingTheOldAction() throws {
        let engine = VPPlayerEngine()
        engine.duration = 1800
        engine.currentTime = 630
        load(engine)
        let revision = UUID()
        let old = PlayerChapterSkipRequest(sourceRevision: revision, marker: try #require(engine.activeSkipMarker))
        load(engine, episode: 1)
        #expect(engine.skipMarkers.map(\.startTime) == [20])
        #expect(engine.activeSkipMarker == nil)
        #expect(old.resolvedTime(sourceRevision: revision, markers: engine.skipMarkers,
                                 currentTime: 630, duration: 1800) == nil)
        load(engine, episode: 6)
        #expect(engine.skipMarkers.map(\.startTime) == [1220, 1650])
        #expect(engine.skipMarkers.map(\.endTime) == [1310, 1800])
        engine.currentTime = 1700
        #expect(engine.activeSkipMarker?.kind == .credits)
        engine.duration = .nan
        #expect(engine.activeSkipMarker == nil && !engine.isInAuthoredCredits(at: 1700))
        engine.duration = 1800
        #expect(engine.activeSkipMarker?.kind == .credits)
        engine.resetSessionState()
        #expect(engine.skipMarkers.isEmpty && !engine.isInAuthoredCredits(at: 1700))
        engine.duration = 1800
        engine.loadChapters(chapters, fileName: "/S02E01E04E06/movie.mkv")
        #expect(engine.skipMarkers.map(\.startTime) == [20, 1650])
    }

    @Test func aCombinedFileNeverBorrowsOtherEpisodesWhenProofIsMissing() {
        let engine = VPPlayerEngine()
        engine.duration = 1800
        for absent in [1, 3, 10] {
            load(engine, excluding: [absent])
            #expect(engine.skipMarkers.isEmpty)
            #expect(!engine.isInAuthoredCredits(at: 1700))
        }
        load(engine, episode: 5)
        #expect(engine.skipMarkers.isEmpty)
        engine.loadChapters(chapters, fileName: file)
        #expect(engine.skipMarkers.isEmpty)
        engine.loadChapters(chapters + [chapters[2]], episodeID: "four",
                            coordinate: .init(season: 2, episode: 4), fileName: file)
        #expect(engine.skipMarkers.isEmpty)
        load(engine)
        #expect(engine.skipMarkers.count == 3)
        engine.duration = 1200
        #expect(engine.skipMarkers.isEmpty)
    }

    @Test func terminalCreditsCanConfirmAnAdjacentAdvanceButNeverJumpToTheNextEpisode() {
        let engine = VPPlayerEngine()
        engine.duration = 1800
        let coordinate = EpisodePlaybackCoordinate(season: 2, episode: 4)
        let closing = Chapter(id: 8, title: "End Credits", startTime: 970, endTime: 1200)
        engine.loadChapters(chapters.filter { $0.id != 8 && $0.id != 9 } + [closing],
                            episodeID: "show-s2e4", coordinate: coordinate, fileName: file)
        engine.currentTime = 980
        #expect(engine.activeSkipMarker == nil)
        #expect(engine.isInAuthoredCredits(at: 980))
        #expect(!engine.isInAuthoredCredits(at: 1200))
        let snapshot = WatchHistory(id: "h", mediaId: "show", episodeId: "show-s2e4", title: "Four",
            progress: 980, duration: 1800, watchedAt: Date(), isCompleted: false, episodeInterval: 600..<1200)
        func advanced(to episode: Int, at time: TimeInterval) -> Bool {
            PlayerWatchProgressPolicy.finishedByAdvancing(snapshot, from: coordinate,
                to: .init(episodeId: "show-s2e\(episode)", seasonNumber: 2, episodeNumber: episode, title: "Next"),
                inCredits: engine.isInAuthoredCredits(at: time))
        }
        #expect(advanced(to: 5, at: snapshot.progress))
        #expect(!advanced(to: 5, at: 969))
        #expect(!advanced(to: 6, at: snapshot.progress))
    }

    @Test func creditAndThemeLabelsMustBeWholeAndInPosition() {
        for label in ["OP", "op1", "ＯＰ ２", "Chapter 03 — Opening Theme", "01 - Opening Song", "オープニング"] {
            #expect(Policy.kind(forTitle: label, startTime: 60, duration: 1440) == .intro)
            #expect(Policy.kind(forTitle: label, startTime: 1200, duration: 1440) == nil)
        }
        for label in ["ED", "[ED 2]", "ed01", "Ending Theme", "Ending Song", "エンディング"] {
            #expect(Policy.kind(forTitle: label, startTime: 1200, duration: 1440) == .credits)
            #expect(Policy.kind(forTitle: label, startTime: 60, duration: 1440) == nil)
        }
        for label in ["Subtitles", "Introduction to Earth", "Opening", "OP + Scene", "Operation", "Edinburgh",
                      "ED + Preview", "OP100", "ED00", "End Titles / Stinger", "After the Credits", "Credits Scene"] {
            for time in [60.0, 1200, 1440] {
                #expect(Policy.kind(forTitle: label, startTime: time, duration: 1440) == nil)
            }
        }
    }

    @Test func overlongMissingAndConflictingMetadataCannotConsumeOtherScenes() {
        let markers = Policy.markers(chapters: [
            ("After the Credits", 1370, 1440), ("Credits", 1240, 1440),
            ("OP", 3, 90), ("Cold Open", 3, 60), ("Recap", -1, 10),
            ("Opening Titles", 121, .infinity), ("Intro", 100, 103),
            ("ED", 1390, 1390), ("ED", 1440, 1510), ("Credits", .nan, 1380)
        ], duration: 1440)
        #expect(markers == [.init(kind: .credits, startTime: 1240, endTime: 1370)])
    }

    @Test func nativeAndDirectMetadataUseTheSameEpisodeIdentity() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent(
            "VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        #expect(source.contains("engine.loadChapters(chapters, episodeID: activeEpisodeId, coordinate: activeChapterEpisodeCoordinate,"))
        #expect(source.components(separatedBy: "publishChapters(chapters)").count == 5)
        #expect(!source.contains("engine.loadChapters(chapters)"))
        #expect(source.contains("inCredits: engine.isInAuthoredCredits(at: snapshot.progress)"))
    }
}
