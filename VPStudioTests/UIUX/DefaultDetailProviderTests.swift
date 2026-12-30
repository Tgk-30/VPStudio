import Foundation
import Testing
@testable import VPStudio

/// The title page's DEFAULT catalog wiring, with no injected factory. Every
/// other title-page test injects a provider, which is how a TMDB-only page
/// fell back to an OMDb service with an empty key unnoticed.
/// This proves which backend the default wiring builds; it makes no request.
/// That the live TMDB page then loads is shown only by the simulator check.
@Suite("Default title-page catalog wiring")
struct DefaultDetailProviderTests {
    private let tmdbOnly = MetadataProviderConfiguration(tmdbApiKey: "fixture-not-a-key")
    private let omdbOnly = MetadataProviderConfiguration(omdbApiKey: "fixture-not-a-key")
    private let both = MetadataProviderConfiguration(omdbApiKey: "fixture-not-a-key", tmdbApiKey: "fixture-not-a-key")

    @Test func aTMDBKeyAloneGivesTheTitlePageATMDBCatalog() {
        #expect(MetadataProviderFactory.makeDetail(configuration: tmdbOnly) is TMDBService)
        let page = DetailViewModel.defaultDetailProvider(configuration: tmdbOnly)
        #expect(page is CachingDetailMetadataProvider)
        // TMDB's lookup rule, not OMDb's: the page reads TMDB.
        #expect(page.detailLookupPreference == .tmdbOrStableID)
        // Trailers and late episode details reach the same catalog.
        #expect(page is any TitleTrailerProviding && page is any EpisodeDetailFilling)
    }

    @Test func omdbOnlyAndBothKeysAreWiredAsBefore() {
        #expect(MetadataProviderFactory.makeDetail(configuration: omdbOnly) == nil)
        #expect(DetailViewModel.defaultDetailProvider(configuration: omdbOnly).detailLookupPreference == .imdbOrTitle)
        var paid = omdbOnly
        paid.omdbPlan = .paid
        #expect(MetadataProviderFactory.makeDetail(configuration: paid) is OMDbService)
        #expect(MetadataProviderFactory.makeDetail(configuration: both) is CompositeMetadataProvider)
        #expect(DetailViewModel.defaultDetailProvider(configuration: both).detailLookupPreference == .omdbOrProviderID)
    }

    @Test func noKeyBuildsNoServiceAndAnInjectedLegacyFactoryStillWins() async {
        let none = DetailViewModel.defaultDetailProvider(configuration: MetadataProviderConfiguration())
        #expect(none is UnconfiguredDetailMetadataProvider)
        await #expect(throws: MetadataProviderError.self) {
            _ = try await none.getDetail(id: "movie-tmdb-1", type: .movie)
        }
        let stub = StubMetadataProvider()
        let legacy = DetailViewModel.defaultDetailProvider(configuration: omdbOnly, legacyFactory: { _ in stub })
        #expect(legacy is StubMetadataProvider)
    }
}
