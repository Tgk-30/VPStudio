#if DEBUG && targetEnvironment(simulator)
import Foundation
import Testing
@testable import VPStudio

@Suite("Functional simulator fixture")
struct FunctionalSimulatorQATests {
    @Test func featuredDownloadRequiresOptInAndCannotCompeteWithSampleAutoplay() throws {
        let movie = try #require(FunctionalQAMetadataProvider.catalog.first { $0.type == .movie })
        let series = try #require(FunctionalQAMetadataProvider.catalog.first { $0.type == .series })
        let enabled = ["VPSTUDIO_QA_FUNCTIONAL_FIXTURE": "1", "VPSTUDIO_QA_FEATURED_DOWNLOAD": "1"]
        for key in enabled.keys {
            var missing = enabled
            missing[key] = nil
            #expect(!FunctionalSimulatorQA.checksFeaturedDownload(movie, sampleAutoplay: false, environment: missing))
        }
        #expect(!FunctionalSimulatorQA.checksFeaturedDownload(movie, sampleAutoplay: true, environment: enabled))
        #expect(!FunctionalSimulatorQA.checksFeaturedDownload(series, sampleAutoplay: false, environment: enabled))
        #expect(FunctionalSimulatorQA.checksFeaturedDownload(movie, sampleAutoplay: false, environment: enabled))
    }

    @Test func lateResumeRequiresAnExactOptedInLoopbackFixture() throws {
        let context = try #require(StreamRecoveryContext(infoHash: String(repeating: "b", count: 40),
            seasonNumber: 2, episodeNumber: 4, mediaID: "series-omdb-tt11280740", mediaType: .series,
            torrentId: "42", resolvedDebridService: "torbox",
            resolvedFileName: "Long.S02E04.h264.mkv", resolvedFileSizeBytes: 20_717_458))
        let enabled = ["VPSTUDIO_QA_FUNCTIONAL_FIXTURE": "1", "VPSTUDIO_QA_LOCAL_HTTP_MEDIA": "1",
                       "VPSTUDIO_QA_PARITY_RANGE_PORT": "49191"]
        for key in enabled.keys {
            var missing = enabled
            missing[key] = nil
            #expect(FunctionalSimulatorQA.rangeHistoryStream(for: context, environment: missing) == nil)
        }
        for invalid in ["0", "80", "65536", "49191/other", "49191?x", "49191#x", "49191@other"] {
            var malformed = enabled
            malformed["VPSTUDIO_QA_PARITY_RANGE_PORT"] = invalid
            #expect(FunctionalSimulatorQA.rangeHistoryStream(for: context, environment: malformed) == nil)
        }
        var other = context
        other.episodeNumber = 5
        #expect(FunctionalSimulatorQA.rangeHistoryStream(for: other, environment: enabled) == nil)
        let stream = try #require(FunctionalSimulatorQA.rangeHistoryStream(for: context, environment: enabled))
        #expect(stream.streamURL.absoluteString == "http://127.0.0.1:49191/compatibility")
        #expect(stream.recoveryContext == context)
        #expect(PlayerStreamURLPolicy.isLaunchable(stream))
        #expect(!PlayerStreamURLPolicy.isPlayable(stream.streamURL))
    }

    @Test func freeOMDbDetailUsesTheSameFixtureAsSearchWithoutARealProviderRequest() async throws {
        let configuration = MetadataProviderConfiguration(omdbApiKey: "functional-detail-fixture-only")
        #expect(!configuration.hasTMDb && !configuration.omdbPlan.usesPaidResources)
        let provider = try #require(FunctionalSimulatorQA.detailMetadataProvider(configuration: configuration,
            hasInjectedLegacyFactory: false, enabled: true))
        let preview = try #require(FunctionalQAMetadataProvider.catalog.first { $0.title == "Dune: Part Two" })
        let item = try await provider.getDetail(id: IMDbIdentifierPolicy.appScopedID(in: preview.id)!, type: .movie)
        #expect(item.id == preview.id && item.title == preview.title)
        #expect(item.overview?.contains("Deterministic simulator fixture") == true)
    }

    @Test func explicitLegacyProviderAndDisabledFixtureDoNotGetReplaced() {
        let configuration = MetadataProviderConfiguration(omdbApiKey: "functional-detail-fixture-only")
        #expect(FunctionalSimulatorQA.detailMetadataProvider(configuration: configuration,
            hasInjectedLegacyFactory: true, enabled: true) == nil)
        #expect(FunctionalSimulatorQA.detailMetadataProvider(configuration: configuration,
            hasInjectedLegacyFactory: false, enabled: false) == nil)
    }

    @Test func fixtureDetailFailureDoesNotFallThroughToTheRealOMDbProvider() async throws {
        let provider = try #require(FunctionalSimulatorQA.detailMetadataProvider(
            configuration: MetadataProviderConfiguration(omdbApiKey: "functional-detail-fixture-only"),
            hasInjectedLegacyFactory: false, enabled: true))
        await #expect(throws: MetadataProviderError.self) { try await provider.getDetail(id: "tt000000000000", type: .movie) }
    }

    @Test func pagingHasStableUniqueIdentitiesAndAnEnd() async throws {
        let provider = FunctionalQAMetadataProvider()
        var ids: [String] = []
        for page in 1...20 {
            let result = try await provider.search(query: "all", type: nil, page: page)
            #expect(result.page == page)
            #expect(result.totalPages == 20)
            #expect(result.totalResults == 480)
            ids += result.items.map(\.id)
        }
        #expect(ids.count == 480)
        #expect(Set(ids).count == 480)
        #expect(try await provider.search(query: "all", type: nil, page: 21).items.isEmpty)
    }

    @Test func filtersAndEmptyErrorStatesAreReal() async throws {
        let provider = FunctionalQAMetadataProvider()
        let result = try await provider.discover(type: .movie, filters: DiscoverFilters(year: 2024, minRating: 7, sortBy: .ratingDesc))
        #expect(!result.items.isEmpty)
        #expect(result.items.allSatisfy { $0.type == .movie && $0.year == 2024 && ($0.imdbRating ?? 0) >= 7 })
        #expect(result.items.map { $0.imdbRating ?? 0 } == result.items.map { $0.imdbRating ?? 0 }.sorted(by: >))
        #expect(try await provider.search(query: "nomatches", type: nil, page: 1).items.isEmpty)
        await #expect(throws: URLError.self) {
            try await provider.search(query: "error", type: nil, page: 1)
        }
    }

    @Test func detailAndEpisodeIdentitiesFollowTheSelectedTitleAndSeason() async throws {
        let provider = FunctionalQAMetadataProvider()
        let preview = DiscoverPreviewSeed.showPreviews[1]
        let item = try await provider.getDetail(id: IMDbIdentifierPolicy.appScopedID(in: preview.id)!, type: .series)
        #expect(item.id == preview.id)
        let seasons = try await provider.getSeasons(id: item.id, type: .series)
        #expect(seasons.count == 3)
        let episodes = try await provider.getEpisodes(id: item.id, type: .series, season: 2)
        #expect(episodes.count == 8)
        #expect(episodes.allSatisfy { $0.mediaId == item.id && $0.seasonNumber == 2 })
        #expect(Set(episodes.map(\.id)).count == 8)
    }
}
#endif
