import Foundation
import Testing
@testable import VPStudio

/// Errors from providers (ratings, AI analysis, environment downloads) are
/// shown on screen, so tokens and keys they carry must be redacted first.
@Suite("Error presentation redacts secrets")
struct ErrorPresentationPolicyBehaviourTests {
    struct Failure: LocalizedError { let errorDescription: String? }
    static let secretBearing = Failure(errorDescription:
        "Provider request failed: https://api.example.com/v1/rate?api_key=sk-live-1234567890abcdef&token=tok-0987654321")

    private func expectRedacted(_ shown: String, keeps readable: String) {
        #expect(!shown.contains("sk-live-1234567890abcdef"), "\(shown)")
        #expect(!shown.contains("tok-0987654321"), "\(shown)")
        #expect(shown.contains(readable), "\(shown)")
    }

    @Test func detailRatingAndAIErrorsAreRedacted() {
        expectRedacted(DetailErrorPresentationPolicy.displayMessage(for: Self.secretBearing), keeps: "Provider request failed")
        let prefixed = DetailErrorPresentationPolicy.prefixedMessage("Rating update failed", error: Self.secretBearing)
        #expect(prefixed.hasPrefix("Rating update failed: "))
        expectRedacted(prefixed, keeps: "Provider request failed")
    }

    @Test func searchAIErrorsAreRedacted() {
        expectRedacted(SearchErrorPresentationPolicy.displayMessage(for: Self.secretBearing), keeps: "Provider request failed")
    }

    @Test func environmentPickerErrorsAreRedacted() {
        expectRedacted(EnvironmentErrorPresentationPolicy.displayMessage(for: Self.secretBearing), keeps: "Provider request failed")
        let delete = EnvironmentErrorPresentationPolicy.deleteFailureMessage(for: Self.secretBearing)
        #expect(delete.hasPrefix("Failed to delete: "))
        expectRedacted(delete, keeps: "Provider request failed")
    }
}
