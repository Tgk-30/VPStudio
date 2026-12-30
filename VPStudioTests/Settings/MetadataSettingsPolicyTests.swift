import Foundation
import Testing
@testable import VPStudio

@Suite("MetadataSettingsPolicy")
struct MetadataSettingsPolicyTests {
    @Test
    func aSelectedPlanWithoutAKeyDoesNotLookSaved() {
        #expect(MetadataSettingsPolicy.providerSetupStatus(currentKey: "", baselineKey: " ", hasUnsavedPlanChange: false) == .needsKey)
        #expect(MetadataSettingsPolicy.providerSetupStatus(currentKey: "fixture", baselineKey: "", hasUnsavedPlanChange: false) == .unsaved)
        #expect(MetadataSettingsPolicy.providerSetupStatus(currentKey: "", baselineKey: "fixture", hasUnsavedPlanChange: false) == .unsaved)
        #expect(MetadataSettingsPolicy.providerSetupStatus(currentKey: "fixture", baselineKey: "fixture", hasUnsavedPlanChange: true) == .unsaved)
        #expect(MetadataSettingsPolicy.providerSetupStatus(currentKey: " fixture ", baselineKey: "fixture", hasUnsavedPlanChange: false) == .saved)
    }

    @Test
    func normalizedAPIKeyTrimsWhitespaceAndRejectsBlankValues() {
        #expect(MetadataSettingsPolicy.normalizedAPIKey("  omdb-key  ") == "omdb-key")
        #expect(MetadataSettingsPolicy.normalizedAPIKey("\n\t  ") == nil)
    }

    @Test
    func unsavedAPIKeyChangeUsesNormalizedValues() {
        #expect(
            MetadataSettingsPolicy.hasUnsavedAPIKeyChange(
                current: "  omdb-key ",
                baseline: "omdb-key"
            ) == false
        )
        #expect(
            MetadataSettingsPolicy.hasUnsavedAPIKeyChange(
                current: "",
                baseline: "omdb-key"
            )
        )
    }

    @Test
    func savedStateInvalidationOnlyTriggersForNormalizedEdits() {
        #expect(
            MetadataSettingsPolicy.shouldInvalidateSavedState(
                newValue: "  omdb-key  ",
                baseline: "omdb-key"
            ) == false
        )
        #expect(
            MetadataSettingsPolicy.shouldInvalidateSavedState(
                newValue: "omdb-key-updated",
                baseline: "omdb-key"
            )
        )
    }

    @Test
    func planChangesCountAsUnsavedMetadataConfigurationChanges() {
        #expect(
            MetadataSettingsPolicy.hasUnsavedConfigurationChange(
                currentOMDb: "omdb",
                baselineOMDb: " omdb ",
                currentOMDbPlan: .free,
                baselineOMDbPlan: .free,
                currentTMDb: "",
                baselineTMDb: "",
                currentTMDbPlan: .paid,
                baselineTMDbPlan: .free
            )
        )
        #expect(
            MetadataSettingsPolicy.hasUnsavedConfigurationChange(
                currentOMDb: "omdb",
                baselineOMDb: " omdb ",
                currentOMDbPlan: .free,
                baselineOMDbPlan: .free,
                currentTMDb: "",
                baselineTMDb: "",
                currentTMDbPlan: .free,
                baselineTMDbPlan: .free
            ) == false
        )
    }

    @Test
    func loadedStateNormalizesPersistedKeyAndMarksOnlyNonEmptyKeysSaved() {
        let saved = MetadataSettingsPolicy.loadedState(for: "  omdb-key  ")
        #expect(saved.visibleValue == "omdb-key")
        #expect(saved.baselineValue == "omdb-key")
        #expect(saved.isSaved)

        let missing = MetadataSettingsPolicy.loadedState(for: "   ")
        #expect(missing.visibleValue.isEmpty)
        #expect(missing.baselineValue.isEmpty)
        #expect(missing.isSaved == false)

        let absent = MetadataSettingsPolicy.loadedState(for: nil)
        #expect(absent.visibleValue.isEmpty)
        #expect(absent.baselineValue.isEmpty)
        #expect(absent.isSaved == false)
    }

    @Test
    func savePresentationMarksDeletedKeyAsRemovedNotSaved() {
        let removed = MetadataSettingsPolicy.savePresentation(for: nil)
        #expect(removed.visibleValue.isEmpty)
        #expect(removed.baselineValue.isEmpty)
        #expect(removed.isSaved == false)
        #expect(removed.noticeMessage == MetadataSettingsPolicy.removedMessage)
        #expect(removed.noticeTone == .success)
        #expect(removed.notice.message == MetadataSettingsPolicy.removedMessage)
    }

    @Test
    func savePresentationMarksNonEmptyKeyAsSaved() {
        let saved = MetadataSettingsPolicy.savePresentation(for: "omdb-key")
        #expect(saved.visibleValue == "omdb-key")
        #expect(saved.baselineValue == "omdb-key")
        #expect(saved.isSaved)
        #expect(saved.noticeMessage == MetadataSettingsPolicy.savedMessage)
        #expect(saved.noticeTone == .success)
    }

    @Test
    func savePresentationNoticeMapsInfoAndWarningTones() {
        let info = MetadataSettingsPolicy.SavePresentation(
            visibleValue: "",
            baselineValue: "",
            isSaved: false,
            noticeMessage: "Informational update",
            noticeTone: .info
        ).notice

        let warning = MetadataSettingsPolicy.SavePresentation(
            visibleValue: "",
            baselineValue: "",
            isSaved: false,
            noticeMessage: "Needs attention",
            noticeTone: .warning
        ).notice

        #expect(info.message == "Informational update")
        #expect(info.tone == .info)
        #expect(warning.message == "Needs attention")
        #expect(warning.tone == .warning)
    }

    @Test
    func missingAPIKeyNoticeUsesWarningTone() {
        let notice = MetadataSettingsPolicy.missingAPIKeyNotice
        #expect(notice.message == MetadataSettingsPolicy.missingKeyMessage)
        #expect(notice.tone == .warning)
        #expect(notice.symbolName == "exclamationmark.triangle.fill")
    }

    @Test
    func saveNoticeTreatsATMDBKeyAloneAsAWorkingCatalog() {
        let tmdbOnly = MetadataSettingsPolicy.saveNotice(
            for: MetadataProviderConfiguration(tmdbApiKey: "tmdb")
        )
        let omdbReady = MetadataSettingsPolicy.saveNotice(
            for: MetadataProviderConfiguration(omdbApiKey: "omdb", tmdbApiKey: "tmdb")
        )

        #expect(tmdbOnly.tone == .success)
        #expect(tmdbOnly.message == MetadataSettingsPolicy.savedMessage)
        #expect(omdbReady.tone == .success)
        #expect(omdbReady.message == MetadataSettingsPolicy.savedMessage)
    }

    @Test
    func validationFailureFallbackMessageStaysUserFacing() {
        #expect(MetadataSettingsPolicy.validationFailureFallbackMessage == "Metadata validation failed.")
        #expect(MetadataSettingsPolicy.validationProbeIMDbID == "tt0111161")
    }

    @Test
    func validationMessagesReportProviderSpecificResults() {
        #expect(
            MetadataSettingsPolicy.validationSuccessMessage(providerNames: ["TMDB", "OMDb"])
                == "TMDB + OMDb metadata is valid."
        )
        #expect(
            MetadataSettingsPolicy.partialValidationWarningMessage(
                validProviderNames: ["OMDb"],
                failedProviderNames: ["TMDb"]
            ) == "OMDb valid. TMDb failed validation. The valid provider will still be used."
        )
        #expect(
            MetadataSettingsPolicy.partialValidationWarningMessage(
                validProviderNames: ["TMDb"],
                failedProviderNames: ["OMDb"],
                failureDescription: "Invalid metadata API key"
            ) == "TMDb valid. OMDb failed validation. Invalid metadata API key. The valid provider will still be used."
        )
        // A failure that already ends its sentence gets no second full stop.
        #expect(
            MetadataSettingsPolicy.partialValidationWarningMessage(
                validProviderNames: ["TMDB"],
                failedProviderNames: ["OMDb"],
                failureDescription: "Unauthorized request."
            ) == "TMDB valid. OMDb failed validation. Unauthorized request. The valid provider will still be used."
        )
        #expect(
            MetadataSettingsPolicy.partialValidationWarningMessage(
                validProviderNames: ["TMDB"],
                failedProviderNames: ["OMDb"],
                failureDescription: "Invalid API key!"
            ) == "TMDB valid. OMDb failed validation. Invalid API key! The valid provider will still be used."
        )
        #expect(MetadataSettingsPolicy.omdbAPIKeyURL.absoluteString == "https://www.omdbapi.com/apikey.aspx")
        #expect(MetadataSettingsPolicy.tmdbAPIKeyURL.absoluteString == "https://www.themoviedb.org/settings/api")
        #expect(MetadataSettingsPolicy.omdbPlanDescription(for: .free).contains("Poster API is patron-only"))
        #expect(MetadataSettingsPolicy.omdbPlanDescription(for: .paid).contains("does not assume undocumented backdrop or banner fields"))
        #expect(MetadataSettingsPolicy.omdbPlanDescription(for: .paid).contains("does not embed API keys"))
        #expect(MetadataSettingsPolicy.tmdbPlanDescription(for: .paid).contains("full image sets"))
        #expect(!MetadataSettingsPolicy.tmdbPlanDescription(for: .free).localizedCaseInsensitiveContains("legacy"))
    }

    @Test
    func validationFailureDescriptionRedactsSensitiveProviderErrors() {
        let redacted = MetadataSettingsPolicy.validationFailureDescription(
            for: SecretBearingMetadataValidationError()
        )

        // Batch 53c: hidden values are left out of shown text, not shown as "REDACTED".
        #expect(!redacted.contains("REDACTED"))
        #expect(!redacted.contains("omdb-validation-secret"))
        #expect(!redacted.contains("tmdb-validation-secret"))
        #expect(!redacted.contains("metadata-client-secret-1234567890"))
    }

    @Test
    func providerPrecedenceMessageMatchesRuntimeProviderMode() {
        #expect(
            MetadataSettingsPolicy.providerPrecedenceMessage(for: MetadataProviderConfiguration())
                == "Add a TMDB key to browse, search and open movies and TV shows. OMDb is optional: it adds IMDb, Rotten Tomatoes and Metacritic ratings."
        )
        #expect(
            MetadataSettingsPolicy.providerPrecedenceMessage(for: MetadataProviderConfiguration(omdbApiKey: "omdb"))
                .contains("OMDb powers IMDb lookup")
        )
        #expect(
            MetadataSettingsPolicy.providerPrecedenceMessage(for: MetadataProviderConfiguration(omdbApiKey: "omdb"))
                .contains("Add a TMDB key for Home rows")
        )
        // A TMDB key alone is the whole catalog; OMDb is described as optional.
        let tmdbOnly = MetadataSettingsPolicy.providerPrecedenceMessage(for: MetadataProviderConfiguration(tmdbApiKey: "tmdb"))
        #expect(tmdbOnly.contains("TMDB powers Home, Search, title pages"))
        #expect(tmdbOnly.contains("OMDb is optional"))
        #expect(!tmdbOnly.localizedCaseInsensitiveContains("legacy") && !tmdbOnly.localizedCaseInsensitiveContains("fallback"))
        // Dual-provider copy must state the split: OMDb owns detail/ratings/identity,
        // TMDb owns catalog browsing. Note both plan combinations resolve to
        // `.dualProviderOMDbArtwork` — `mode(for:)` does not branch on plan here.
        #expect(
            MetadataSettingsPolicy.providerPrecedenceMessage(
                for: MetadataProviderConfiguration(
                    omdbApiKey: "omdb",
                    tmdbApiKey: "tmdb",
                    omdbPlan: .paid,
                    tmdbPlan: .free
                )
            ).contains("OMDb leads title details, ratings, and sync identity")
        )
        #expect(
            MetadataSettingsPolicy.providerPrecedenceMessage(
                for: MetadataProviderConfiguration(
                    omdbApiKey: "omdb",
                    tmdbApiKey: "tmdb",
                    omdbPlan: .paid,
                    tmdbPlan: .paid
                )
            ).contains("TMDB powers Home, genres")
        )
    }

    @Test
    func validationErrorsOnlyBlockWhenEveryConfiguredProviderFails() {
        #expect(
            MetadataSettingsPolicy.shouldSurfaceBlockingValidationError(
                validProviderCount: 0,
                failedProviderCount: 1
            )
        )
        #expect(
            MetadataSettingsPolicy.shouldSurfaceBlockingValidationError(
                validProviderCount: 0,
                failedProviderCount: 2
            )
        )
        #expect(
            !MetadataSettingsPolicy.shouldSurfaceBlockingValidationError(
                validProviderCount: 1,
                failedProviderCount: 1
            )
        )
        #expect(
            !MetadataSettingsPolicy.shouldSurfaceBlockingValidationError(
                validProviderCount: 1,
                failedProviderCount: 0
            )
        )
    }

    @Test
    func providerCardLayoutTokensStayReadableForVisionOS() {
        #expect(MetadataSettingsPolicy.apiKeyFieldMinHeight >= 46)
        #expect(MetadataSettingsPolicy.planOptionMinHeight >= 36)
        #expect(MetadataSettingsPolicy.footerActionMinHeight >= 40)
        #expect(MetadataSettingsPolicy.providerCardContentSpacing >= 14)
    }
}

private struct SecretBearingMetadataValidationError: LocalizedError {
    var errorDescription: String? {
        "Metadata validation failed for https://api.example.com/title?apikey=omdb-validation-secret&token=tmdb-validation-secret clientSecret=metadata-client-secret-1234567890"
    }
}
