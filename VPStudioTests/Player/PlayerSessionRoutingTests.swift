import Foundation
import Testing
@testable import VPStudio

@Suite("Player Session Routing", .serialized)
struct PlayerSessionRoutingTests {
    @MainActor
    @Test func seriesSessionCarriesMediaAndEpisodeContext() {
        let appState = IsolatedAppState.make(testHooks: .init())
        let viewModel = DetailViewModel(appState: appState)

        let episode = Episode(
            id: "tmdb-100-s1e2",
            mediaId: "tmdb-100",
            seasonNumber: 1,
            episodeNumber: 2,
            title: "Episode 2",
            overview: nil,
            airDate: nil,
            stillPath: nil,
            runtime: nil
        )
        viewModel.mediaItem = MediaItem(id: "tt1234567", type: .series, title: "Example Show", tmdbId: 100)
        viewModel.selectedEpisode = episode

        let primaryStream = makeStream(url: "https://cdn.example.com/main.mkv", name: "main.mkv")
        let secondaryStream = makeStream(url: "https://cdn.example.com/alt.mkv", name: "alt.mkv")
        viewModel.streams = [primaryStream, secondaryStream]

        let preview = MediaPreview(id: "series-tmdb-100", type: .series, title: "Preview Show", year: 2025, posterPath: nil, imdbRating: nil, tmdbId: 100)
        let request = viewModel.makePlayerSessionRequest(stream: primaryStream, preview: preview)

        #expect(request.mediaId == "series-omdb-tt1234567")
        #expect(request.imdbId == "tt1234567")
        #expect(request.mediaTitle == "Example Show")
        #expect(request.tmdbId == 100)
        #expect(request.episodeId == episode.id)
        #expect(request.episodeDisplayTitle == "S01E02 - Episode 2")
        #expect(request.availableStreams == [primaryStream, secondaryStream])
    }

    @MainActor
    @Test func previewFallbackIsUsedWhenDetailItemUnavailable() {
        let appState = IsolatedAppState.make(testHooks: .init())
        let viewModel = DetailViewModel(appState: appState)

        let stream = makeStream(url: "https://cdn.example.com/movie.mkv", name: "movie.mkv")
        let preview = MediaPreview(id: "movie-tmdb-90", type: .movie, title: "Preview Movie", year: 2024, posterPath: nil, imdbRating: nil, tmdbId: 90)

        let request = viewModel.makePlayerSessionRequest(stream: stream, preview: preview)

        #expect(request.mediaId == "movie-tmdb-90")
        #expect(request.imdbId == nil)
        #expect(request.mediaTitle == preview.title)
        #expect(request.tmdbId == 90)
        #expect(request.episodeId == nil)
        #expect(request.episodeDisplayTitle == nil)
        #expect(request.availableStreams == [stream])
    }

    @MainActor
    @Test func appScopedOMDbMediaItemCarriesIMDbAliasIntoPlayerSession() {
        let appState = IsolatedAppState.make(testHooks: .init())
        let viewModel = DetailViewModel(appState: appState)

        viewModel.mediaItem = MediaItem(
            id: "movie-omdb-tt1160419",
            type: .movie,
            title: "Dune",
            year: 2021,
            tmdbId: 438_631
        )

        let stream = makeStream(url: "https://cdn.example.com/dune.mkv", name: "dune.mkv")
        let preview = MediaPreview(
            id: "movie-tmdb-438631",
            type: .movie,
            title: "Dune",
            year: 2021,
            posterPath: nil,
            imdbRating: nil,
            tmdbId: 438_631
        )

        let request = viewModel.makePlayerSessionRequest(stream: stream, preview: preview)

        #expect(request.mediaId == "movie-omdb-tt1160419")
        #expect(request.imdbId == "tt1160419")
        #expect(request.tmdbId == 438_631)
    }

    @MainActor
    @Test func streamPoolPinsSelectedPrimaryFirstAndDeduplicates() {
        let appState = IsolatedAppState.make(testHooks: .init())
        let viewModel = DetailViewModel(appState: appState)

        let primary = makeStream(url: "https://cdn.example.com/primary.mkv", name: "primary.mkv")
        let alt = makeStream(url: "https://cdn.example.com/alt.mkv", name: "alt.mkv")
        viewModel.streams = [alt, primary, alt]

        let preview = MediaPreview(
            id: "movie-1",
            type: .movie,
            title: "Movie",
            year: 2026,
            posterPath: nil,
            imdbRating: nil,
            tmdbId: 1
        )

        let request = viewModel.makePlayerSessionRequest(stream: primary, preview: preview)

        #expect(request.availableStreams.first?.id == primary.id)
        #expect(request.availableStreams.count == 2)
    }

    @MainActor
    @Test func streamPoolKeepsDistinctResolvedURLsForSameReleaseMetadata() {
        let appState = IsolatedAppState.make(testHooks: .init())
        let viewModel = DetailViewModel(appState: appState)

        let primary = makeStream(
            url: "https://cdn.example.com/files/stream-a.mkv?token=one",
            name: "Movie.2026.1080p.WEB-DL.mkv"
        )
        let alternate = makeStream(
            url: "https://cdn.example.com/files/stream-b.mkv?token=two",
            name: "Movie.2026.1080p.WEB-DL.mkv"
        )
        let otherRequest = makeStream(
            url: "https://cdn.example.com/files/stream-a.mkv?token=refreshed",
            name: "Movie.2026.1080p.WEB-DL.mkv"
        )
        viewModel.streams = [alternate, otherRequest, alternate, primary]

        let preview = MediaPreview(
            id: "movie-1",
            type: .movie,
            title: "Movie",
            year: 2026,
            posterPath: nil,
            imdbRating: nil,
            tmdbId: 1
        )

        let request = viewModel.makePlayerSessionRequest(stream: primary, preview: preview)

        // A query can select a different file. The path alone does not
        // authorize treating this request as a renewal of the primary.
        #expect(request.availableStreams.map(\.streamURL) == [primary.streamURL, alternate.streamURL, otherRequest.streamURL])
        #expect(Set(request.availableStreams.map(\.id)).count == 3)
        #expect(request.availableStreams.first?.id == primary.id)
        // An explicit renewal does replace the stale request, once.
        let renewed = PlayerStreamRefreshPolicy.queueWithRefreshedPrimary(refreshedStream: otherRequest,
            staleStream: primary, streamQueue: request.availableStreams)
        #expect(renewed.map(\.streamURL) == [otherRequest.streamURL, alternate.streamURL])
        #expect(renewed.map(\.streamURL.path).sorted() == ["/files/stream-a.mkv", "/files/stream-b.mkv"])
    }

    @MainActor
    @Test func explicitStreamOverrideIsUsedForQAPlaybackQueues() {
        let appState = IsolatedAppState.make(testHooks: .init())
        let viewModel = DetailViewModel(appState: appState)

        let primary = makeStream(
            url: "https://cdn.example.com/files/stream-a.mkv?token=one",
            name: "Movie.2026.1080p.WEB-DL.mkv"
        )
        let fallback = makeStream(
            url: "https://cdn.example.com/files/stream-b.mkv?token=two",
            name: "Movie.2026.1080p.WEB-DL.mkv"
        )
        let preview = MediaPreview(
            id: "movie-1",
            type: .movie,
            title: "Movie",
            year: 2026,
            posterPath: nil,
            imdbRating: nil,
            tmdbId: 1
        )

        let request = viewModel.makePlayerSessionRequest(
            stream: primary,
            preview: preview,
            availableStreams: [fallback]
        )

        #expect(request.availableStreams.map(\.id) == [primary.id, fallback.id])
        #expect(request.availableStreams.map(\.streamURL.path) == ["/files/stream-a.mkv", "/files/stream-b.mkv"])
    }

    private func makeStream(url: String, name: String) -> StreamInfo {
        StreamInfo(
            streamURL: URL(string: url)!,
            quality: .hd1080p,
            codec: .h264,
            audio: .aac,
            source: .webDL,
            hdr: .sdr,
            fileName: name,
            sizeBytes: 1_000,
            debridService: DebridServiceType.realDebrid.rawValue
        )
    }
}

@Suite("Player Episode Display Policy")
struct PlayerEpisodeDisplayPolicyTests {
    @Test func usesKnownEpisodeMetadataWithoutInventingCoordinates() {
        #expect(PlayerEpisodeDisplayPolicy.label(season: 1, episode: 8, title: "  Episode\nEight  ") == "S01E08 - Episode Eight")
        #expect(PlayerEpisodeDisplayPolicy.label(season: 0, episode: 1) == "S00E01")
        #expect(PlayerEpisodeDisplayPolicy.label(season: 2, episode: 1, title: " \n ") == "S02E01")
        for coordinates: (Int?, Int?) in [(nil, 1), (1, nil), (-1, 1), (1, 0), (10_000, 1), (1, 100_001)] {
            #expect(PlayerEpisodeDisplayPolicy.label(season: coordinates.0, episode: coordinates.1) == nil)
        }
        #expect(PlayerEpisodeDisplayPolicy.normalized(nil) == nil)
        #expect(PlayerEpisodeDisplayPolicy.playbackTitle(seriesTitle: "Series", episodeDisplayTitle: " S02E01 \n-\tFirst ") == "Series · S02E01 - First")
        #expect(PlayerEpisodeDisplayPolicy.playbackTitle(seriesTitle: "Movie", episodeDisplayTitle: " ") == "Movie")
        #expect(PlayerEpisodeDisplayPolicy.playbackTitle(seriesTitle: "S01E08", episodeDisplayTitle: "S01E08") == "S01E08")
    }

    @Test func currentEpisodeContextRemainsLiveOnlyAndDoesNotChangeSceneIdentity() throws {
        let live = PlayerSessionRequest(stream: Fixtures.stream(), mediaTitle: "Series", mediaId: "series", episodeId: "episode-opaque", episodeDisplayTitle: " S01E08\n- Eight ")
        #expect(live.episodeDisplayTitle == "S01E08 - Eight")
        let data = try JSONEncoder().encode(live)
        let fields = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(fields.keys.sorted() == ["id"])
        let restored = try JSONDecoder().decode(PlayerSessionRequest.self, from: data)
        #expect(restored.episodeDisplayTitle == nil)
        #expect(restored == live)
        #expect(restored.isTransportRedactedRestoration)
        let movie = PlayerSessionRequest(stream: Fixtures.stream(), mediaTitle: "Movie", mediaId: "movie", episodeDisplayTitle: "Unrelated episode")
        #expect(movie.episodeDisplayTitle == nil)
    }
}
