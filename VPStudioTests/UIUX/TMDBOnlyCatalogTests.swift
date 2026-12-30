import Foundation
import Testing
@testable import VPStudio

/// The owner's rule (2026-12-20): "make a TMDB key alone give the whole
/// catalog, with OMDb as optional enrichment". Fixtures only; nothing here
/// contacts a provider.
@MainActor
@Suite("TMDB-only catalog", .serialized)
struct TMDBOnlyCatalogTests {
    private let tmdbOnly = MetadataProviderConfiguration(tmdbApiKey: "fixture-not-a-key")
    private let omdbOnly = MetadataProviderConfiguration(omdbApiKey: "fixture-not-a-key")

    @Test func eitherKeyAloneIsAConfiguredCatalogAndNamesItsProvider() {
        #expect(tmdbOnly.isConfigured && omdbOnly.isConfigured)
        #expect(!MetadataProviderConfiguration().isConfigured)
        #expect(tmdbOnly.providerSummary == "TMDB")
        for configuration in [tmdbOnly, omdbOnly,
                              MetadataProviderConfiguration(omdbApiKey: "a", tmdbApiKey: "b")] {
            #expect(!configuration.providerSummary.localizedCaseInsensitiveContains("legacy"))
            #expect(!configuration.providerSummary.localizedCaseInsensitiveContains("fallback"))
        }
        // The setup copy asks for the key this rule needs.
        #expect(MetadataSetupCopy.requiredKey == "a TMDB key")
        #expect(SetupWizardValidationPolicy.canContinueFromMetadataStep(omdbApiKey: "", tmdbApiKey: "fixture"))
        #expect(SetupWizardValidationPolicy.canContinueFromMetadataStep(omdbApiKey: "fixture", tmdbApiKey: ""))
    }

    @Test func searchIsReadyWithATMDBKeyAlone() {
        let model = SearchViewModel(metadataConfigurationServiceFactory: { _ in StubMetadataProvider() })
        model.configure(configuration: tmdbOnly)
        #expect(model.catalogAccess == .ready)
        model.configure(configuration: MetadataProviderConfiguration())
        #expect(model.catalogAccess == .needsSetup)
    }

    @Test func browseByServiceAndCastBillingWorkWithATMDBKeyAlone() throws {
        #expect(ServiceBrowser.local(tmdbOnly) != nil)
        // An OMDb-only install keeps its curated watch orders.
        #expect(ServiceBrowser.local(omdbOnly) != nil)
        #expect(ServiceBrowser.local(MetadataProviderConfiguration()) == nil)
        let item = MediaItem(id: "movie-omdb-tt1160419", type: .movie, title: "Dune", tmdbId: 438_631)
        let preview = MediaPreview(id: "movie-tmdb-438631", type: .movie, title: "Dune", tmdbId: 438_631)
        #expect(TitleRatingTarget(item: item, preview: preview, configuration: tmdbOnly) != nil)
        #expect(TitleRatingTarget(item: item, preview: preview, configuration: omdbOnly) == nil)
    }

    @Test func settingsCountsATMDBKeyAsConfiguredMetadata() async throws {
        let database = try DatabaseManager(inMemoryNamed: "tmdb-only-\(UUID().uuidString)")
        try await database.migrate()
        let state = AppState(database: database, secretStore: TestSecretStore())
        try await state.settingsManager.setString(key: SettingsKeys.tmdbApiKey, value: "fixture-not-a-key")
        let snapshot = try await SettingsStatusReader.read(in: state, experience: .advanced, includingDetails: true)
        #expect(snapshot.hasMetadataKey)
        let status = SettingsStatusFormatter.status(for: .metadata, snapshot: snapshot)
        #expect(status.kind == .positive && status.message == "TMDB", "\(status.message)")
        #expect(!SettingsServiceReview(snapshot: snapshot, experience: .advanced).warnings.contains(.metadata))
    }

    @Test func aMissingKeyAsksForTMDBAndMentionsOMDbOnlyAsOptional() {
        let message = MetadataSettingsPolicy.providerPrecedenceMessage(for: MetadataProviderConfiguration())
        #expect(message.contains("Add a TMDB key"))
        #expect(message.contains("OMDb is optional"))
        #expect(SettingsStatusFormatter.status(for: .metadata, snapshot: SettingsStatusSnapshot()).message
            == "TMDB key required")
    }
}
