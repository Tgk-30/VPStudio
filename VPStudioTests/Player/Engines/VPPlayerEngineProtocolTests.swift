import Foundation
import Testing
@testable import VPStudio

struct PlayerEngineProtocolTests {

    // MARK: - PlayerEngineKind

    @Test
    func test_playerEngineKind_displayName() {
        #expect(PlayerEngineKind.ksPlayer.displayName == "VPStudio Player")
        #expect(PlayerEngineKind.avPlayer.displayName == "Apple's player")
    }

    @Test
    func test_playerEngineKind_caseIterable() {
        let allCases = PlayerEngineKind.allCases
        #expect(allCases.count == 2)
        #expect(allCases.contains(.ksPlayer))
        #expect(allCases.contains(.avPlayer))
    }

    // MARK: - PlayerPlaybackState

    @Test
    func test_playerPlaybackState_rawValue() {
        #expect(PlayerPlaybackState.preparing.rawValue == "preparing")
        #expect(PlayerPlaybackState.buffering.rawValue == "buffering")
        #expect(PlayerPlaybackState.playing.rawValue == "playing")
        #expect(PlayerPlaybackState.failed.rawValue == "failed")
    }

    // MARK: - PlayerEngineError

    @Test
    func test_playerEngineError_invalidStreamURL() {
        let error = PlayerEngineError.invalidStreamURL("invalid-url")
        #expect(error.errorDescription == "Invalid stream URL: invalid-url")

        let signedURL = PlayerEngineError.invalidStreamURL("https://cdn.example.com/movie.mkv?token=secret-token&quality=1080p")
        #expect(signedURL.errorDescription == "Invalid stream URL: https://cdn.example.com/movie.mkv?token=REDACTED&quality=1080p")
        #expect(signedURL.errorDescription?.contains("secret-token") == false)
    }

    @Test
    func test_playerEngineError_redactedInvalidStreamURLFactory() {
        let signedURL = URL(string: "https://cdn.example.com/movie.mkv?token=secret-token&quality=1080p")!
        let error = PlayerEngineError.redactedInvalidStreamURL(signedURL)

        #expect(error == .invalidStreamURL("https://cdn.example.com/movie.mkv?token=REDACTED&quality=1080p"))
        #expect(String(describing: error).contains("secret-token") == false)
    }

    @Test
    func test_playerEngineError_startupTimeout() {
        let error = PlayerEngineError.startupTimeout(.avPlayer)
        #expect(error.errorDescription == "Apple's player timed out before playback started.")

        let ksError = PlayerEngineError.startupTimeout(.ksPlayer)
        #expect(ksError.errorDescription == "VPStudio Player timed out before playback started.")
    }

    @Test
    func test_playerEngineError_initializationFailed() {
        let error = PlayerEngineError.initializationFailed(.ksPlayer, "codec error")
        #expect(error.errorDescription == "VPStudio Player failed: codec error")

        let avError = PlayerEngineError.initializationFailed(.avPlayer, "timeout")
        #expect(avError.errorDescription == "Apple's player failed: timeout")

        let signedURL = PlayerEngineError.initializationFailed(
            .ksPlayer,
            "Decoder failed for https://cdn.example.com/movie.mkv?token=secret-token&quality=1080p"
        )
        #expect(signedURL.errorDescription?.contains("token=REDACTED") == true)
        #expect(signedURL.errorDescription?.contains("secret-token") == false)
    }

    @Test
    func test_playerEngineError_equatable() {
        let error1 = PlayerEngineError.invalidStreamURL("test")
        let error2 = PlayerEngineError.invalidStreamURL("test")
        let error3 = PlayerEngineError.invalidStreamURL("other")

        #expect(error1 == error2)
        #expect(error1 != error3)
    }
}
