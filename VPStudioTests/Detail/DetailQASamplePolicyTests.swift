import Foundation
import Testing
@testable import VPStudio

@Suite("DetailQASamplePolicy")
struct DetailQASamplePolicyTests {
    @Test func explicitXviDProfileExercisesIndexedAVIThroughAnOpaqueURL() throws {
        let url = try #require(URL(string: "https://93.184.216.34/native"))
        let fileName = "Archive.Feature.XviD.MP3.avi"
        let tagged = try #require(DetailQASamplePolicy.makeSampleStreams(
            sampleURLs: [url], mediaTitle: "Archive Feature", previewType: .movie,
            selectedEpisode: nil, fileNameOverride: fileName, videoProfileOverride: "xvid")?.first)
        let control = try #require(DetailQASamplePolicy.makeSampleStreams(
            sampleURLs: [url], mediaTitle: "Archive Feature", previewType: .movie,
            selectedEpisode: nil, fileNameOverride: fileName)?.first)

        #expect(tagged.streamURL == url && tagged.fileName == fileName)
        #expect(tagged.codec == .xvid && tagged.hdr == .sdr && tagged.audio == .unknown)
        let selector = PlayerEngineSelector()
        #expect(selector.engineOrder(for: tagged, playbackMode: .apple) == [.avPlayer])
        #expect(selector.engineOrder(for: tagged, playbackMode: .ksPlayerDirect) == [.ksPlayer])
        #expect(control.codec == .h264 && !selector.supportsNativeBridge(for: control))
    }

    @Test(arguments: ["av1", "av1_sdr10", "av1_hdr10", "av1_hlg", "av1_hdr10_4k", "av1_hlg_4k"])
    func explicitAV1ProfilesExerciseActualSourceAdmission(profile: String) throws {
        let streams = try #require(DetailQASamplePolicy.makeSampleStreams(sampleURLs: [URL(string: "https://93.184.216.34/media")!],
            mediaTitle: "QA", previewType: .movie, selectedEpisode: nil, fileNameOverride: "AV1.release.mkv",
            videoProfileOverride: profile))
        let stream = try #require(streams.first)
        #expect(stream.codec == .av1 && stream.audio == .aac)
        #expect(stream.quality == (profile.hasSuffix("_4k") ? .uhd4k : .hd720p))
        #expect(stream.hdr == (profile.contains("hdr10") ? .hdr10 : (profile.contains("hlg") ? .hlg : .sdr)))
        #expect(NativeMediaVODSession.canAttempt(stream))
    }

    @Test(arguments: ["hdr10_4k", "hlg_4k"])
    func explicitHDRControlProfileMatchesTheRealFixture(profile: String) throws {
        let streams = try #require(DetailQASamplePolicy.makeSampleStreams(sampleURLs: [URL(string: "https://example.test/media")!],
            mediaTitle: "QA", previewType: .movie, selectedEpisode: nil, fileNameOverride: "2160p.HEVC.mkv",
            videoProfileOverride: profile))
        let stream = try #require(streams.first)
        #expect(stream.quality == .uhd4k && stream.codec == .h265 && stream.audio == .aac)
        #expect(stream.hdr == (profile == "hdr10_4k" ? .hdr10 : .hlg))
        #expect(AVPlayerEngine.isHighDemandStream(stream))
    }

    @Test
    func previewTaskIdentityIncludesPreviewEpisodeAndInitialActionFields() {
        let preview = MediaPreview(
            id: "show-42",
            type: .series,
            title: "Series",
            year: 2026,
            posterPath: nil,
            backdropPath: nil,
            imdbRating: nil,
            tmdbId: 1234,
            episodeId: "episode-2",
            seasonNumber: 1,
            episodeNumber: 2
        )

        #expect(
            DetailQASamplePolicy.previewTaskIdentity(
                preview: preview,
                initialAction: .resumePlayback
            ) == "series-show-42-1234-episode-2-1-2-resumePlayback"
        )
    }

    @Test
    func previewTaskIdentityUsesNoneForMissingOptionalFields() {
        let preview = MediaPreview(
            id: "movie-1",
            type: .movie,
            title: "Movie",
            year: nil,
            posterPath: nil,
            backdropPath: nil,
            imdbRating: nil,
            tmdbId: nil
        )

        #expect(
            DetailQASamplePolicy.previewTaskIdentity(
                preview: preview,
                initialAction: .none
            ) == "movie-movie-1-none-none-none-none-none"
        )
    }

    @Test
    func makeSampleStreamsReturnsNilForEmptySampleURLList() {
        #expect(
            DetailQASamplePolicy.makeSampleStreams(
                sampleURLs: [],
                mediaTitle: "Movie",
                previewType: .movie,
                selectedEpisode: nil
            ) == nil
        )
    }

    @Test
    func sampleStreamsSurfaceTheSampleURLFileName() throws {
        // Engine routing keys off fileName only, so the sample's real file name
        // must win over the synthetic title name whenever the URL carries one.
        let sampleURLs = [
            URL(string: "https://example.test/one.mp4")!,
            URL(string: "https://example.test/two.mp4")!,
        ]
        let streams = try #require(
            DetailQASamplePolicy.makeSampleStreams(
                sampleURLs: sampleURLs,
                mediaTitle: "Arrival",
                previewType: .movie,
                selectedEpisode: makeEpisode()
            )
        )

        #expect(streams.map(\.fileName) == ["one.mp4", "two.mp4"])
        #expect(streams.map(\.debridService) == ["qa-sample", "qa-sample"])
        #expect(streams.allSatisfy { $0.quality == .hd720p && $0.codec == .h264 && $0.audio == .aac })
    }

    @Test
    func explicitFileNameOverrideWinsOverURLAndSyntheticNames() throws {
        let streams = try #require(
            DetailQASamplePolicy.makeSampleStreams(
                sampleURLs: [URL(string: "https://cdn.example/dld/opaque-token")!],
                mediaTitle: "Arrival",
                previewType: .movie,
                selectedEpisode: nil,
                fileNameOverride: "Solo.Leveling.S02E01.2160p.H.265.mkv"
            )
        )

        #expect(streams.first?.fileName == "Solo.Leveling.S02E01.2160p.H.265.mkv")
    }

    @Test
    func mkvNamedSampleURLKeepsItsNameSoRoutingCanForceKSPlayer() throws {
        // The documented QA recipe: point VPSTUDIO_QA_SAMPLE_URL at a copy named
        // `*.x265.mkv` to force the KSPlayer-first route. That only works if the
        // sample stream's fileName carries the mkv name.
        let streams = try #require(
            DetailQASamplePolicy.makeSampleStreams(
                sampleURLs: [URL(string: "file:///tmp/sample.x265.mkv")!],
                mediaTitle: "Arrival",
                previewType: .movie,
                selectedEpisode: nil
            )
        )

        #expect(streams.first?.fileName == "sample.x265.mkv")
    }

    @Test
    func extensionlessSampleURLFallsBackToSeriesEpisodeFileName() throws {
        let streams = try #require(
            DetailQASamplePolicy.makeSampleStreams(
                sampleURLs: [URL(string: "https://example.test/opaque-token")!],
                mediaTitle: "Severance",
                previewType: .series,
                selectedEpisode: makeEpisode(season: 2, episode: 7)
            )
        )

        #expect(streams.first?.fileName == "Severance-S02E07.mp4")
    }

    @Test
    func extensionlessSampleURLFallsBackToPlainTitleFileName() throws {
        let streams = try #require(
            DetailQASamplePolicy.makeSampleStreams(
                sampleURLs: [URL(string: "https://example.test/opaque-token")!],
                mediaTitle: "Severance",
                previewType: .series,
                selectedEpisode: nil
            )
        )

        #expect(streams.first?.fileName == "Severance.mp4")
    }

    @Test
    func movieSampleDownloadOmitsEpisodeMetadata() {
        let arguments = DetailQASamplePolicy.downloadArguments(
            mediaItem: makeMediaItem(type: .movie),
            previewType: .movie,
            selectedEpisode: makeEpisode()
        )

        #expect(arguments?.mediaId == "media-1")
        #expect(arguments?.mediaType == MediaType.movie.rawValue)
        #expect(arguments?.episodeId == nil)
        #expect(arguments?.seasonNumber == nil)
        #expect(arguments?.episodeNumber == nil)
        #expect(arguments?.episodeTitle == nil)
    }

    @Test
    func seriesSampleDownloadIncludesSelectedEpisodeMetadata() {
        let arguments = DetailQASamplePolicy.downloadArguments(
            mediaItem: makeMediaItem(type: .series),
            previewType: .series,
            selectedEpisode: makeEpisode(id: "episode-7", season: 3, episode: 4, title: "The Signal")
        )

        #expect(arguments?.mediaId == "media-1")
        #expect(arguments?.mediaTitle == "Fixture")
        #expect(arguments?.mediaType == MediaType.series.rawValue)
        #expect(arguments?.posterPath == "/poster.jpg")
        #expect(arguments?.episodeId == "episode-7")
        #expect(arguments?.seasonNumber == 3)
        #expect(arguments?.episodeNumber == 4)
        #expect(arguments?.episodeTitle == "The Signal")
    }

    @Test
    func sampleDownloadReturnsNilWithoutMediaItem() {
        #expect(
            DetailQASamplePolicy.downloadArguments(
                mediaItem: nil,
                previewType: .series,
                selectedEpisode: makeEpisode()
            ) == nil
        )
    }

    private func makeMediaItem(type: MediaType) -> MediaItem {
        MediaItem(
            id: "media-1",
            type: type,
            title: "Fixture",
            year: 2026,
            posterPath: "/poster.jpg"
        )
    }

    private func makeEpisode(
        id: String = "episode-1",
        season: Int = 1,
        episode: Int = 2,
        title: String? = "Pilot"
    ) -> Episode {
        Episode(
            id: id,
            mediaId: "media-1",
            seasonNumber: season,
            episodeNumber: episode,
            title: title,
            overview: nil,
            airDate: nil,
            stillPath: nil,
            runtime: nil
        )
    }
}
