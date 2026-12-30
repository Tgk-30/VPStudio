import Foundation
import Synchronization
import Testing
@testable import VPStudio

@Suite("Viewer-server skip markers")
struct ServerSkipMarkersTests {
    @MainActor
    @Test func originalFileWinsOverlapAndAWithdrawnOrLateMarkerCannotSeek() throws {
        let engine = VPPlayerEngine()
        let input = try SourceRangeInput(length: 1, markers: [
            .init(kind: .intro, start: 2, end: 15),
            .init(kind: .credits, start: 90, end: 101),
            .init(kind: .credits, start: 86, end: 98)
        ]) { _ in Data() }
        input.installSubtitles(in: engine)
        engine.currentTime = 5
        #expect(engine.activeSkipMarker == nil)
        engine.duration = 100
        let current = try #require(engine.activeSkipMarker)
        #expect(current.kind == .intro && current.endTime == 15)
        let request = PlayerChapterSkipRequest(sourceRevision: UUID(), marker: current)
        #expect(request.resolvedTime(sourceRevision: request.sourceRevision, markers: engine.skipMarkers,
                                     currentTime: 5, duration: 100) == 15)
        engine.loadChapters([.init(id: 0, title: "Intro", startTime: 0, endTime: 12)])
        #expect(engine.skipMarkers.map(\.endTime) == [12, 98])
        #expect(request.resolvedTime(sourceRevision: request.sourceRevision, markers: engine.skipMarkers,
                                     currentTime: 5, duration: 100) == nil)
        engine.currentTime = 90
        #expect(engine.activeSkipMarker?.kind == .credits)
        #expect(!engine.isInAuthoredCredits(at: 90))
        engine.duration = 95
        #expect(engine.activeSkipMarker == nil)
        engine.resetSessionState()
        engine.duration = 100
        #expect(engine.skipMarkers.isEmpty)
    }

    @MainActor @Test func aCombinedEpisodeScopeWithdrawsAFileWideSkipEvenWithUnchangedChapters() throws {
        let engine = VPPlayerEngine()
        let input = try SourceRangeInput(length: 1, markers: [.init(kind: .intro, start: 2, end: 15)]) { _ in Data() }
        input.installSubtitles(in: engine)
        engine.duration = 100
        engine.currentTime = 5
        let chapters = [VPPlayerEngine.ChapterInfo(id: 0, title: "Part One", startTime: 0, endTime: 100)]
        engine.loadChapters(chapters, fileName: "Harbor.S02E01.mkv")
        let marker = try #require(engine.activeSkipMarker)
        let shortcut = PlayerChapterSkipRequest(sourceRevision: UUID(), marker: marker)
        engine.loadChapters(chapters, episodeID: "harbor-s02e02", fileName: "Harbor.S02E01E02.mkv")
        #expect(engine.activeSkipMarker == nil)
        #expect(shortcut.resolvedTime(sourceRevision: shortcut.sourceRevision, markers: engine.skipMarkers,
                                      currentTime: 5, duration: 100) == nil)
        engine.loadChapters(chapters, fileName: "Harbor.S02E01.mkv")
        #expect(engine.activeSkipMarker == marker)
    }

    @MainActor @Test func lateServerMarkersPreserveAuthoredIntroAndLeavePostCreditsPlayable() throws {
        let engine = VPPlayerEngine()
        engine.duration = 100
        engine.loadChapters([.init(id: 0, title: "Intro", startTime: 0, endTime: 12)])
        engine.currentTime = 5
        let authored = try #require(engine.activeSkipMarker)
        let input = try SourceRangeInput(length: 1, markers: [
            .init(kind: .intro, start: 2, end: 15), .init(kind: .credits, start: 86, end: 98)
        ]) { _ in Data() }
        input.installSubtitles(in: engine)
        #expect(engine.activeSkipMarker == authored)
        engine.currentTime = 12
        #expect(engine.activeSkipMarker == nil)
        engine.currentTime = 90
        #expect(engine.activeSkipMarker?.kind == .credits && !engine.isInAuthoredCredits(at: 90))
        engine.currentTime = 98
        #expect(engine.activeSkipMarker == nil && !engine.hasPlaybackEnded)
    }

    @Test func invalidSpansAndMalformedPayloadsDoNotBecomeButtons() throws {
        let rows = try JSONDecoder().decode(ServerMarkerRows.self, from: Data(#"[{"type":"intro","startTimeOffset":"bad"}]"#.utf8))
        #expect(rows.plex.isEmpty)
        let rejected = ServerSkipMarker.merge([
            .init(kind: .intro, start: .nan, end: 8), .init(kind: .intro, start: 5, end: .infinity),
            .init(kind: .intro, start: -1, end: 8), .init(kind: .intro, start: 2, end: 1),
            .init(kind: .credits, start: 90, end: 101), .init(kind: .credits, start: 2, end: 80)
        ], into: [], duration: 100)
        #expect(rejected.isEmpty)
    }

    @Test func millisecondsAndTicksPreserveSeparateCreditIntervals() throws {
        let plex = try JSONDecoder().decode(ServerMarkerRows.self, from: Data("""
        [{"type":"intro","startTimeOffset":500,"endTimeOffset":12400},
         {"type":"credits","startTimeOffset":80000,"endTimeOffset":87500},
         {"type":"credits","startTimeOffset":92000,"endTimeOffset":99500}]
        """.utf8))
        #expect(plex.plex.map(\.end) == [12.4, 87.5, 99.5])
        let emby = try JSONDecoder().decode(ServerMarkerRows.self, from: Data("""
        [{"MarkerType":"IntroEnd","StartPositionTicks":500000},
         {"MarkerType":"IntroStart","StartPositionTicks":5000000},
         {"MarkerType":"IntroEnd","StartPositionTicks":124000000},
         {"MarkerType":"CreditsStart","StartPositionTicks":900000000}]
        """.utf8))
        #expect(emby.emby(runtime: 1_000_000_000) == [
            .init(kind: .intro, start: 0.5, end: 12.4), .init(kind: .credits, start: 90, end: 100)
        ])
        #expect(emby.emby(runtime: nil).count == 1)
    }

    @Test func optionalItemLookupIsBoundedAndDoesNotAcceptAnotherEpisode() async throws {
        let id = "23232323232323232323232323232323"
        let calls = Mutex(0)
        let session = URLProtocolHarness.makeSession { request in
            guard let url = request.url, url.path == "/MediaSegments/" + id,
                  let reply = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else {
                throw SourceIssue.address
            }
            calls.withLock { $0 += 1 }
            return (reply, Data("""
            {"Items":[{"ItemId":"23232323-2323-2323-2323-232323232323","Type":"Intro","StartTicks":0,"EndTicks":150000000},
                      {"ItemId":"00000000000000000000000000000000","Type":"Outro","StartTicks":750000000,"EndTicks":900000000},
                      {"ItemId":"\(id)","Type":"Outro","StartTicks":930000000,"EndTicks":1000000000}]}
            """.utf8))
        }
        defer { session.invalidateAndCancel() }
        let http = try SourceHTTP(origin: SourceOrigin("https://127.0.0.1"), configuration: session.configuration)
        let library = try ServerLibrary(kind: .jellyfin, http: http,
            session: .init(userID: "viewer", access: UUID().uuidString, clientID: UUID().uuidString))
        let video = ServerVideo(itemID: id, sourceID: id, path: "video", captions: [], resume: nil, duration: 100)
        let markers = await library.skipMarkers(for: video)
        #expect(markers == [.init(kind: .intro, start: 0, end: 15), .init(kind: .credits, start: 93, end: 100)])
        let count = calls.withLock { $0 }
        #expect(count == 1)
    }
}
