import SwiftUI
import Testing
@testable import VPStudio

/// Presses in the moment between the panel and its open page: the page is the real shared piece, offered the new film
/// but not yet told, which is that moment held still.
@MainActor
@Suite("A press on a kept page acts only for the film and track it was drawn for")
struct PlayerPagePressTests {
    private final class Player {
        var stream = "film A"
        var track: Int? = 1
        var delays: [String] = []
        var copies: [String] = []
        var key: String? { track.map { "\(stream)#\($0)" } }
    }

    private struct Page: View {
        let later: () -> Void
        let translate: () -> Void
        var body: some View { EmptyView() }
    }

    /// As in PlayerView: the owner is noted when the page is worked out and compared when the button is pressed.
    private func page(_ player: Player) -> Page {
        let stream = player.stream, key = player.key ?? "none"
        return Page(later: {
            guard PlayerPagePress.admitsDelay(madeFor: stream, now: player.stream) else { return }
            player.delays.append("from \(stream) to \(player.stream)")
        }, translate: {
            guard PlayerPagePress.admitsTranslation(madeFor: key, now: player.key) else { return }
            player.copies.append("\(key) as \(player.key ?? "none")")
        })
    }

    @Test func theDelayOfTheFilmBeforeIsNotGivenToTheNextOne() {
        let player = Player(), kept = KeptPage { page(player) }
        let open = kept.page
        player.stream = "film B"
        _ = kept.offer { page(player) }
        open.later()
        #expect(player.delays.isEmpty, "the page of film A moved the captions of film B")
        kept.tell()
        kept.page.later()
        #expect(player.delays == ["from film B to film B"], "the page of film B must work")
    }

    @Test func aTrackThatIsNoLongerChosenIsNotTranslated() {
        let player = Player(), kept = KeptPage { page(player) }
        let first = kept.page
        player.track = 2
        first.translate()
        player.track = nil
        first.translate()
        #expect(player.copies.isEmpty, "track 1 was copied after another choice")
        player.track = 2
        _ = kept.offer { page(player) }
        kept.tell()
        let second = kept.page
        player.stream = "film B"
        second.translate()
        #expect(player.copies.isEmpty, "film A's track was copied under film B")
    }

    /// The same film opened again (a retry, the same link after a dropout, the other engine) keeps the stream's id.
    @Test func aPressOnTheSameFilmIsNeverRefused() {
        let player = Player(), kept = KeptPage { page(player) }
        let open = kept.page
        for _ in 1...3 {
            _ = kept.offer { page(player) }
            open.later()
            open.translate()
        }
        #expect(player.delays.count == 3)
        #expect(player.copies.count == 3)
    }

    @Test func aRenewedLinkToTheSameFileIsTheSameFilm() throws {
        func stream(_ link: String) throws -> StreamInfo {
            StreamInfo(streamURL: try #require(URL(string: link)), quality: .hd720p, codec: .h264, audio: .aac, source: .unknown,
                       hdr: .sdr, fileName: "A.720p.x264.mkv", sizeBytes: 1, debridService: "test")
        }
        let before = try stream("https://films.invalid/a?ticket=1"), after = try stream("https://films.invalid/a?ticket=2")
        #expect(PlayerPagePress.admitsDelay(madeFor: before.id, now: after.id))
        #expect(!PlayerPagePress.admitsDelay(madeFor: before.id, now: try stream("https://films.invalid/b").id))
    }

    /// PlayerView's order when the copy is ready: keep it, ask, and only then select it and open its page.
    private func finishCopy(in engine: VPPlayerEngine, session: UUID, madeFor track: String, now selected: String?,
                            toolsAreOpen: Bool, isCovered: Bool = false) throws -> (id: Int, opened: Bool) {
        let id = try engine.addEmbeddedTextCopy(.init(cues: [.init(id: 1, startTime: 4, endTime: 8, text: "Hello")]),
                                                session: session, track: 1, name: "English", language: "en")
        guard PlayerPagePress.showsFinishedCopy(of: track, now: selected, toolsAreOpen: toolsAreOpen,
                                                isCovered: isCovered) else { return (id, false) }
        engine.selectSubtitleTrack(id)
        return (id, true)
    }

    /// Off, another track, or a loaded one, chosen while the copy was being made.
    @Test(arguments: [nil, "film A#2"])
    func aCopyThatEndsAfterAnotherChoiceStaysInTheListUnselected(selected: String?) throws {
        let engine = VPPlayerEngine(), session = UUID(), before = engine.selectedSubtitleTrack
        let copy = try finishCopy(in: engine, session: session, madeFor: "film A#1", now: selected, toolsAreOpen: true)
        #expect(!copy.opened)
        #expect(engine.selectedSubtitleTrack == before, "the captions came back on by themselves")
        try expectKept(copy.id, in: engine, session: session)
    }

    @Test func aCopyThatEndsAfterSubtitleToolsClosedStaysInTheListUnselected() throws {
        let engine = VPPlayerEngine(), session = UUID(), before = engine.selectedSubtitleTrack
        let copy = try finishCopy(in: engine, session: session, madeFor: "film A#1", now: "film A#1", toolsAreOpen: false)
        #expect(!copy.opened)
        #expect(engine.selectedSubtitleTrack == before, "the subtitles changed after the panel was closed")
        try expectKept(copy.id, in: engine, session: session)
    }

    /// Subtitle Timing or Translation lies over Subtitle Tools, which is still open below.
    @Test func aCopyThatEndsUnderAnotherPageDoesNotDisturbIt() throws {
        let engine = VPPlayerEngine(), session = UUID(), before = engine.selectedSubtitleTrack
        let copy = try finishCopy(in: engine, session: session, madeFor: "film A#1", now: "film A#1", toolsAreOpen: true,
                                  isCovered: true)
        #expect(!copy.opened)
        #expect(engine.selectedSubtitleTrack == before, "the subtitle changed while its delay was being set")
        try expectKept(copy.id, in: engine, session: session)
    }

    @Test func aCopyThatEndsWhileTheViewerWaitsIsShown() throws {
        let engine = VPPlayerEngine()
        let copy = try finishCopy(in: engine, session: UUID(), madeFor: "film A#1", now: "film A#1", toolsAreOpen: true)
        #expect(copy.opened)
        #expect(engine.selectedSubtitleTrack == copy.id)
    }

    /// The next press must find the copy, not make it again.
    private func expectKept(_ id: Int, in engine: VPPlayerEngine, session: UUID) throws {
        #expect(engine.loadedSubtitleTrackID(for: .embeddedTextCopy(session: session, track: 1)) == id)
        #expect(engine.subtitleTracks.map(\.id) == [id])
    }
}
