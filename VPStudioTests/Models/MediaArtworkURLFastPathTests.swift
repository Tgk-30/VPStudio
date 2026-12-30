import Foundation
import Testing
@testable import VPStudio

@Suite("Single-pass artwork address resolution")
struct MediaArtworkURLFastPathTests {
    @Test func optimizedAndPreviousParsersReturnIdenticalAddresses() {
        let paths: [String?] = [
            nil, "", "  ", " n/A ", "/n/a", "/poster.jpg", " poster.png\n",
            "/Caf\u{00E9}.png", "/Cafe\u{0301}.png", "/space in file.png",
            "/ep:04.jpg", "folder/scene:04.jpg", "/poster%3Ftest.jpg", "/poster%23test.jpg",
            "/poster.jpg?width=350", "/poster.jpg#label", "//image.tmdb.org/poster.jpg",
            "https://image.tmdb.org/t/p/w342/poster.jpg", "HTTPS://image.tmdb.org/poster.jpg",
            "https://img.omdbapi.com/poster.png", "https://m.media-amazon.com/images/scene.jpg?width=350",
            "https://m.media-amazon.com/images/scene.jpg#example",
            "https://image.tmdb.org/poster%3Flabel.jpg", "https://image.tmdb.org/poster%23label.jpg",
            "https://image.tmdb.org/poster.jpg?", "https://image.tmdb.org/poster.jpg#",
            "https://image.tmdb.org/poster.jpg?token=fixture", "https://image.tmdb.org/poster.jpg#token=fixture",
            "https://example.invalid/poster.jpg", "http://image.tmdb.org/poster.jpg",
            "https://image.tmdb.org:443/poster.jpg", "https://image.tmdb.org:444/poster.jpg",
            "https://name@image.tmdb.org/poster.jpg", "file:///fixture/poster.jpg",
            "https:/poster.jpg", "https:///poster.jpg", "scheme:relative.jpg",
            "/" + String(repeating: "a", count: 600) + ".jpg"
        ]
        for size in ["w342", "w500", "w1280", "original"] {
            for path in paths {
                let expected = previousURL(for: path, size: size)?.absoluteString
                let actual = MediaArtworkURLPolicy.url(for: path, legacyTMDBSizePath: size)?.absoluteString
                #expect(actual == expected)
            }
        }
    }

    @Test func pathNormalizationDoesNotMergeCanonicallyEquivalentCDNNames() {
        let composed = "/Caf\u{00E9}.png"
        let decomposed = "/Cafe\u{0301}.png"
        #expect(composed == decomposed)
        #expect(MediaArtworkURLPolicy.url(for: composed, legacyTMDBSizePath: "w342")?.absoluteString
            == "https://image.tmdb.org/t/p/w342/Caf%C3%A9.png")
        #expect(MediaArtworkURLPolicy.url(for: decomposed, legacyTMDBSizePath: "w342")?.absoluteString
            == "https://image.tmdb.org/t/p/w342/Cafe%CC%81.png")
    }

    /// Pre-change implementation, kept as a differential oracle.
    private func previousURL(for path: String?, size: String) -> URL? {
        guard let path else { return nil }
        let trimmedPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty, trimmedPath.lowercased() != "n/a" else { return nil }
        if let absolute = URL(string: trimmedPath), let scheme = absolute.scheme?.lowercased() {
            let hosts: Set<String> = ["image.tmdb.org", "img.omdbapi.com", "ia.media-imdb.com",
                "images-eu.ssl-images-amazon.com", "images-fe.ssl-images-amazon.com",
                "images-na.ssl-images-amazon.com", "m.media-amazon.com"]
            guard scheme == "https", absolute.port == nil || absolute.port == 443,
                  let host = absolute.host?.lowercased(), !host.isEmpty, hosts.contains(host),
                  absolute.user == nil, absolute.password == nil,
                  !SensitiveURLQueryPolicy.containsSensitiveQueryItem(in: absolute),
                  !SensitiveURLQueryPolicy.containsSensitiveFragment(in: absolute) else { return nil }
            return absolute
        }
        guard !trimmedPath.hasPrefix("//"),
              !trimmedPath.contains("?"), !trimmedPath.contains("#") else { return nil }
        let normalizedPath = trimmedPath.hasPrefix("/") ? trimmedPath : "/\(trimmedPath)"
        return URL(string: "https://image.tmdb.org/t/p/\(size)\(normalizedPath)")
    }
}
