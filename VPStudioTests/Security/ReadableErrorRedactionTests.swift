import Foundation
import Testing
@testable import VPStudio

/// Batch 50: the display sanitizer hides credentials and addresses, not words.
/// "Network error: Could not REDACTED select the requested episode file." reached
/// a viewer because every 16+ character run counted as a secret.
@Suite("Readable error redaction")
struct ReadableErrorRedactionTests {
    @Test func aSentenceWithLongWordsSurvivesUnchanged() {
        let sentence = "Network error: Could not deterministically select the requested episode file."
        #expect(IndexerLogSanitizer.redactedMessage(sentence) == sentence)
        // Batch 51: its own case, shown without a "Network error:" prefix.
        let shown = AppError(DebridError.noEpisodeFile(service: "Premiumize")).errorDescription
        #expect(shown == "Premiumize couldn’t tell which file in this version is the episode you chose. Try another version.")
    }

    @Test func credentialsAndAddressesAreStillHidden() {
        let hash = "0123456789abcdef0123456789abcdef01234567"
        let jwt = "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0In0.c2lnbmF0dXJlLXZhbHVl"
        let mixed = "Ab3dEf6hIj9kLm2nOp5qRs8tUv1wXy4z"
        for (secret, message) in [
            (hash, "hash \(hash) was refused"),
            (jwt, "token \(jwt) was refused"),
            (mixed, "key \(mixed) was refused"),
            ("abcdef0123456789", "GET https://indexer.example/api?apikey=abcdef0123456789 failed"),
            ("abcdefghijklmnop", "failed with key apikey-abcdefghijklmnop"),
            ("omdb-secret-value", "failed omdbApiKey=omdb-secret-value"),
        ] {
            let redacted = IndexerLogSanitizer.redactedMessage(message)
            #expect(!redacted.contains(secret), "\(message)")
            #expect(redacted.contains("REDACTED"), "\(message)")
        }
        #expect(IndexerLogSanitizer.redactedMessage("GET https://indexer.example/api?apikey=abcdef0123456789 failed")
            .contains("apikey=REDACTED"))
    }

    @Test func theShapeRuleOnItsOwn() {
        #expect(!IndexerLogSanitizer.looksLikeLooseCredential("deterministically"))
        #expect(!IndexerLogSanitizer.looksLikeLooseCredential("behind-the-scenes"))
        #expect(IndexerLogSanitizer.looksLikeLooseCredential("abcdefghijklmnop1234"))
        #expect(IndexerLogSanitizer.looksLikeLooseCredential("abcdefghIJKLMNOPqrst"))
        #expect(IndexerLogSanitizer.looksLikeLooseCredential("sk_live_abcdefghijkl"))
    }
}
