import Testing
@testable import VPStudio

@Suite("Player Tools exact successor")
struct PlayerToolsNextEpisodeTests {
    typealias Candidate = PlayerSessionRequest.NextEpisodeCandidate

    @Test func playIdentifiesTheSuccessorByTitleAndCoordinate() {
        let next = Candidate(episodeId: "series-omdb-tt1234567-s2e4", seasonNumber: 2, episodeNumber: 4,
            title: "  A New\n Shore ")
        let row = PlayerToolsNextEpisodePresentation(next)
        #expect(row.title == "Play Next")
        #expect(row.detail == "S2 · E4 · A New Shore")
        #expect(row.symbol == next.nextActionSymbol)
        // The title page saves the name with its code in front (candidate 95: "S1 · E5 · S01E05 - The Grim ...").
        let saved = Candidate(episodeId: next.episodeId, seasonNumber: 2, episodeNumber: 4, title: "S02E04 - A New Shore")
        #expect(PlayerToolsNextEpisodePresentation(saved).detail == "S2 · E4 · A New Shore")
    }

    @Test func multipleDownloadsOfferVersionsWithoutPromisingPlayback() {
        var next = Candidate(episodeId: "series-omdb-tt1234567-s2e4", seasonNumber: 2, episodeNumber: 4, title: "")
        next.requiresDownloadChoice = true
        let row = PlayerToolsNextEpisodePresentation(next)
        #expect(row.title == "Choose Version")
        #expect(row.detail == "S2 · E4")
        #expect(row.symbol == "rectangle.on.rectangle")
    }

    @Test func knownSavedCopyDistinguishesResumeFromAPlainPlay() throws {
        let id = "series-omdb-tt1234567-s2e4"
        let download = DownloadTask(mediaId: "series-omdb-tt1234567", episodeId: id,
            fileName: "Night.Crossing.S02E04.mp4", status: .completed, mediaType: "series")
        let saved = try #require(PlayerSavedEpisode(download: download))
        var next = Candidate(episodeId: id, seasonNumber: 2, episodeNumber: 4, title: "A New Shore",
            savedFile: .init(saved, requiresResume: true))
        #expect(PlayerToolsNextEpisodePresentation(next).title == "Resume Next Episode")
        next.savedFile = .init(saved)
        #expect(PlayerToolsNextEpisodePresentation(next).title == "Play Next")
    }
}
