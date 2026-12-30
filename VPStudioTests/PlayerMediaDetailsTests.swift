import Foundation
import Testing
@testable import VPStudio

@Suite("Human-facing player information")
struct PlayerMediaDetailsTests {
    private func preview(_ type: MediaType = .movie) -> MediaPreview {
        MediaPreview(id: "show", type: type, title: "A real title", year: 2024,
                     imdbRating: 8.2)
    }

    private func episode(_ number: Int, overview: String? = "The episode story.") -> Episode {
        Episode(id: "show-s1e\(number)", mediaId: "show", seasonNumber: 1,
                episodeNumber: number, title: "Chapter \(number)", overview: overview, runtime: 47)
    }

    private func stream() -> StreamInfo {
        StreamInfo(streamURL: URL(string: "https://example.com/video.mp4")!, quality: .hd1080p,
                   codec: .h264, audio: .aac, source: .webDL, hdr: .sdr,
                   fileName: "video.mp4", sizeBytes: nil, debridService: "test")
    }

    @Test func movieDetailsUseKnownFactsAndCleanGenresWithoutInventingThem() {
        let media = MediaItem(id: "show", type: .movie, title: "Title", year: 1999,
            overview: "  A story.\nAnother sentence. ", genres: [" Drama ", "drama", "", "N/A", "Mystery"],
            imdbRating: 7.8, runtime: 123)
        let details = PlayerMediaDetails(media: media, preview: preview())
        #expect(details.facts == ["1999", "2h 3m", "7.8 IMDb"])
        #expect(details.genres == ["Drama", "Mystery"])
        #expect(details.overview == "A story. Another sentence.")
        #expect(details.navigationTitle == "About This Movie")
    }

    @Test func previewOnlyDoesNotInventSynopsisGenresOrRuntime() {
        let details = PlayerMediaDetails(media: nil, preview: preview())
        #expect(details.facts == ["2024", "8.2 IMDb"])
        #expect(details.overview == nil && details.runtime == nil && details.genres.isEmpty)
    }

    @Test func seriesRuntimeDoesNotMasqueradeAsTheCurrentEpisodeRuntime() {
        let details = PlayerMediaDetails(media: MediaItem(id: "show", type: .series, title: "Show", runtime: 99), preview: preview(.series))
        #expect(details.runtime == nil)
        #expect(details.navigationTitle == "About This Series")
        #expect(PlayerEpisodeDetails(episode(2)).runtime == 47)
        #expect(details.pausedFacts(episode: PlayerEpisodeDetails(episode(2))).last == "Episode · 47m")
    }

    @Test(arguments: [-1, 0, 43_201, Int.max])
    func invalidRuntimeIsOmitted(minutes: Int) {
        #expect(PlayerMetadataTextPolicy.runtime(minutes) == nil)
    }

    @Test func invalidAndMissingProviderValuesAreOmittedAndLongTextIsBounded() {
        let media = MediaItem(id: "show", type: .movie, title: "Title", year: -2,
                              overview: " N/A ", imdbRating: .nan, runtime: -1)
        let details = PlayerMediaDetails(media: media, preview: preview())
        #expect(details.facts == ["8.2 IMDb"])
        #expect(details.overview == nil && details.runtime == nil)
        #expect(PlayerMetadataTextPolicy.text(String(repeating: "x", count: 10_000), limit: 6_000)?.count == 6_000)
        #expect(PlayerMetadataTextPolicy.text("A", limit: 0) == nil)
    }

    @Test func episodeContextCannotLeakIntoADifferentEpisodeOrAMovie() {
        let details = PlayerEpisodeDetails(episode(1))
        #expect(details.matching("show-s1e1") == details)
        #expect(details.matching("show-s1e2") == nil && details.matching(nil) == nil)
        let request = PlayerSessionRequest(stream: stream(), mediaTitle: "Movie", mediaId: "show", episodeDetails: details)
        #expect(request.episodeDetails == nil)
        let candidate = PlayerSessionRequest.NextEpisodeCandidate(episodeId: "other", seasonNumber: 1,
            episodeNumber: 2, title: "Two", details: details)
        #expect(candidate.details == nil)
    }

    @Test func detailAndInPlayerCandidatesRetainActualEpisodeMetadata() async throws {
        let one = episode(1), two = episode(2)
        let next = DetailNextEpisodePolicy.nextCandidate(selectedEpisode: one,
            currentEpisodes: [one, two], seasons: [], nextSeasonEpisodes: [], mediaIDs: [one.mediaId])
        #expect(next?.details == PlayerEpisodeDetails(two))
        let catalog = PlayerEpisodeCatalog(episodes: { _ in [one, two] }, seasons: { [] })
        #expect(try await catalog.successor(season: 1, episode: 1)?.details == PlayerEpisodeDetails(two))
        #expect(await PlayerEpisodeBrowserModel.candidate(two).details == PlayerEpisodeDetails(two))
    }

    @Test func legacyCandidateDecodesAndNewEpisodePayloadIsSanitized() throws {
        let legacy = Data(#"{"episodeId":"e","seasonNumber":1,"episodeNumber":1,"title":"One"}"#.utf8)
        #expect(try JSONDecoder().decode(PlayerSessionRequest.NextEpisodeCandidate.self, from: legacy).details == nil)
        let invalid = Data(#"{"episodeID":"e","overview":" N/A ","runtime":-1}"#.utf8)
        let value = try JSONDecoder().decode(PlayerEpisodeDetails.self, from: invalid)
        #expect(value.overview == nil && value.runtime == nil)
        #expect(value.stillURL == nil)
    }

    @Test func exactEpisodeStillSurvivesTheLiveDetailsAndCatalogRoundTrip() throws {
        var watched = episode(2)
        watched.stillPath = "/actual-episode-still.jpg"
        let details = PlayerEpisodeDetails(watched)
        let copy = try JSONDecoder().decode(PlayerEpisodeDetails.self, from: JSONEncoder().encode(details))
        #expect(copy == details && copy.stillURL == watched.stillURL)
        #expect(copy.catalogEpisode(mediaID: watched.mediaId)?.stillURL == watched.stillURL)
        #expect(copy.matching("show-s1e1") == nil)
        let invalid = Data(#"{"episodeID":"e","stillPath":"https://viewer:private@image.tmdb.org/image.jpg"}"#.utf8)
        #expect(try JSONDecoder().decode(PlayerEpisodeDetails.self, from: invalid).stillURL == nil)
    }

    @Test func sceneArchiveStillContainsOnlyTheOpaqueSessionID() throws {
        let request = PlayerSessionRequest(stream: stream(), mediaTitle: "Private title", mediaId: "show",
            episodeId: "show-s1e1", mediaDetails: PlayerMediaDetails(media: nil, preview: preview()),
            episodeDetails: PlayerEpisodeDetails(episode(1)))
        let data = try JSONEncoder().encode(request)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(object.keys) == ["id"])
        let restored = try JSONDecoder().decode(PlayerSessionRequest.self, from: data)
        #expect(restored.id == request.id && restored.mediaDetails == nil && restored.episodeDetails == nil)
    }

    @Test func aboutArtworkUsesBoundedDecodeAndTheSavedOnlyReaderWhenOffline() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerMediaInformationView.swift"), encoding: .utf8)
        #expect(source.contains("maximumPixelSize: 256"))
        #expect(source.contains("maximumPixelSize: MediaCardPresentation.continueWatching.maximumPixelSize"))
        #expect(source.components(separatedBy: "readsSavedPublicArtworkOnly: usesSavedArtworkOnly").count == 3)
        #expect(source.contains("information.notice == .downloadsOnly"))
        #expect(source.contains("posterSummary(requestsEnabled: phase.error != nil)"))
        #expect(source.range(of: #"case \.failure:\s*identity"#, options: .regularExpression) != nil)
    }

    @Test func sharedAboutKeepsOnlyTheCurrentEpisodeStoryAndHonestScope() {
        var earlier = episode(1, overview: "Earlier story.")
        earlier.stillPath = "/earlier.jpg"
        let previous = PlayerEpisodeDetails(earlier)
        let details = PlayerMediaDetails(media: nil, preview: preview(.series))
        let information = PlayerMediaInformation(title: "A real title", episodeID: "show-s1e2",
            episodeTitle: "Chapter 2", details: details, episode: previous, posterURL: nil, quality: nil,
            player: nil, warnings: [], notice: .downloadsOnly)
        #expect(information.navigationTitle == "About This Series")
        #expect(information.episodeTitle == "Chapter 2")
        #expect(information.episode == nil)
        #expect(information.notice == .downloadsOnly)
        #expect(information.details?.overview == nil)

        var now = episode(2, overview: "Current story.")
        now.stillPath = "/current.jpg"
        let current = PlayerEpisodeDetails(now)
        let updated = PlayerMediaInformation(title: "A real title", episodeID: "show-s1e2",
            episodeTitle: "Chapter 2", details: details, episode: current, posterURL: nil, quality: "1080p",
            player: "AVPlayer", warnings: [], notice: .serverHistory("Progress saved on this profile."))
        #expect(updated.episode?.overview == "Current story.")
        #expect(updated.episode?.runtime == 47)
        #expect(updated.episode?.stillURL?.lastPathComponent == "current.jpg")
        #expect(updated.notice == .serverHistory("Progress saved on this profile."))
    }

    #if os(visionOS)
    @MainActor @Test func roomAboutWithholdsThePreviousStoryAndIgnoresAnOldDismissal() throws {
        let picker = ImmersiveTrackPicker()
        var activeEpisode = "show-s1e1"
        func show(_ number: Int) throws -> UUID {
            let id = "show-s1e\(number)"
            let info = PlayerMediaInformation(title: "Show", episodeID: id, episodeTitle: "Chapter \(number)",
                details: nil, episode: PlayerEpisodeDetails(episode(number, overview: "Story \(number)")),
                posterURL: nil, quality: nil, player: nil, warnings: [], notice: nil)
            picker.showAbout(info) { activeEpisode == id }
            return try #require(picker.presentation?.id)
        }
        let first = try show(1)
        #expect(picker.about(in: first)?.episode?.overview == "Story 1")
        activeEpisode = "show-s1e2"
        #expect(picker.about(in: first) == nil)
        let next = try show(2)
        picker.dismiss(first)
        #expect(picker.about(in: next)?.episode?.overview == "Story 2")
        picker.dismiss(next)
        #expect(picker.about(in: next) == nil)
    }
    #endif

    @Test @MainActor func continuationReplacesEpisodeStoryAndClearsItWhenUnknown() {
        let app = AppState(), media = PlayerMediaDetails(media: nil, preview: preview(.series))
        let original = PlayerSessionRequest(stream: stream(), mediaTitle: "Show", mediaId: "show",
            episodeId: "show-s1e1", mediaDetails: media, episodeDetails: PlayerEpisodeDetails(episode(1)))
        app.activePlayerSession = original
        let continuedStream = stream()
        let second = PlayerSessionRequest.NextEpisodeCandidate(episode: episode(2, overview: "A different story."))
        #expect(app.retainContinuedPlayerEpisode(sessionID: original.id, episode: second, stream: continuedStream))
        #expect(app.activePlayerSession?.mediaDetails == media)
        #expect(app.activePlayerSession?.episodeDetails?.overview == "A different story.")
        let unknown = PlayerSessionRequest.NextEpisodeCandidate(episodeId: "show-s1e3", seasonNumber: 1,
            episodeNumber: 3, title: "Three")
        #expect(app.retainContinuedPlayerEpisode(sessionID: original.id, episode: unknown, stream: continuedStream))
        #expect(app.activePlayerSession?.episodeDetails == nil)
    }
}
