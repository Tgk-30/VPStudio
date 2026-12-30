import Testing
@testable import VPStudio

@Suite("Explore search failure guidance")
struct ExploreSearchFailureTests {
    @Test func providerOutageIsNotAResultOrASetupProblem() {
        let error = AppError.network(.server(statusCode: 503, message: "fixture outage"))
        let notice = ExploreSearchFailurePresentation(error: error)
        #expect(notice.title == "The catalog isn’t responding")
        #expect(notice.guidance.contains("titles saved on this device"))
        #expect(!notice.guidance.contains("fixture outage"))
        #expect(!error.requiresMetadataSetupAction)
    }

    @Test func connectionTimeoutAndRateLimitGiveDifferentNextSteps() {
        let offline = ExploreSearchFailurePresentation(error: .network(.offline))
        let timeout = ExploreSearchFailurePresentation(error: .network(.timeout))
        let limited = ExploreSearchFailurePresentation(error: .network(.rateLimited))
        #expect(offline.guidance.contains("Check your connection"))
        #expect(timeout.guidance.contains("without changing your filters"))
        #expect(limited.guidance.contains("Wait briefly"))
    }

    @Test func configurationAndInvalidTitleLinkKeepTheirSpecificInstructions() {
        let missing = AppError.metadataSetupRequired(feature: "Search")
        let setup = ExploreSearchFailurePresentation(error: missing)
        #expect(missing.requiresMetadataSetupAction)
        #expect(setup.title == MetadataSetupCopy.title)
        #expect(setup.guidance.contains("TMDB"))
        let badLink = ExploreSearchFailurePresentation(error: .unknown("Paste an IMDb title link or enter a movie or show name."))
        #expect(badLink.guidance.contains("Paste an IMDb title link"))
    }
}
