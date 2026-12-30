#if DEBUG && targetEnvironment(simulator)
import Foundation

/// In-memory service for manual Find Subtitles acceptance. Nothing leaves the simulator.
struct PlayerCaptionCatalogFixture: OpenSubtitlesServicing {
    func search(imdbId: String?, tmdbId: Int?, query: String?, season: Int?, episode: Int?,
                languages: [String]) async throws -> [Subtitle] {
        guard imdbId != nil || tmdbId != nil || query?.isEmpty == false,
              languages.contains("en") else { return [] }
        return [Subtitle(id: "fixture-42", language: "en", fileName: "Simulator.English.srt", url: "",
                         format: .srt, fileId: 42, source: "Simulator")]
    }

    func downloadSubtitle(fileId: Int) async throws -> String {
        guard fileId == 42 else { throw URLError(.fileDoesNotExist) }
        return """
        1
        00:00:00,000 --> 00:00:30,000
        Another speaker.

        2
        00:00:30,000 --> 00:05:00,000
        Hello there.

        """
    }

    func downloadFirstMatch(query: String, languages: [String]) async throws -> Subtitle {
        throw URLError(.unsupportedURL)
    }
}
#endif
