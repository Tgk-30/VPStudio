import Foundation
import SwiftUI

/// Resolves app-owned visual resources in both the app target and SwiftPM-hosted QA/tests.
///
/// SwiftPM moves processed resources into `Bundle.module`; the production app's asset catalog
/// remains in `Bundle.main`. Keeping that distinction here prevents preview and snapshot hosts
/// from silently rendering named images as empty surfaces.
enum VPStudioBundledArtwork {
    static var bundle: Bundle {
        #if SWIFT_PACKAGE
        .module
        #else
        .main
        #endif
    }

    static func image(named name: String) -> Image {
        Image(name, bundle: bundle)
    }

    /// Existing 16:9 artwork only. These names must never be used in portrait poster slots.
    private static let landscapeFallbackNames = [
        "genre-art-deep",
        "genre-art-drama",
        "genre-art-action",
        "genre-art-scifi",
        "genre-art-mystery",
    ]

    /// Picks a stable, genre-aware landscape fallback for hero and video-stage surfaces.
    static func landscapeAssetName(title: String, genres: [String] = []) -> String {
        let searchable = ([title] + genres)
            .joined(separator: " ")
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .lowercased()

        let routes: [([String], String)] = [
            (["animation", "animated", "anime", "inside out"], "genre-art-animation"),
            (["science fiction", "sci-fi", "sci fi", "space", "futuristic", "dune", "silo", "severance", "fallout"], "genre-art-scifi"),
            (["horror", "slasher", "haunted"], "genre-art-horror"),
            (["fantasy", "magic", "dragon"], "genre-art-fantasy"),
            (["documentary", "docuseries", "biography", "nonfiction"], "genre-art-docs"),
            (["comedy", "sitcom", "funny"], "genre-art-comedy"),
            (["mystery", "crime", "detective", "noir"], "genre-art-mystery"),
            (["action", "adventure", "superhero", "western", "war", "thriller", "spider-man", "deadpool", "mad max", "batman"], "genre-art-action"),
            (["drama", "romance", "oppenheimer", "the bear"], "genre-art-drama"),
        ]

        if let match = routes.first(where: { keywords, _ in
            keywords.contains(where: searchable.contains)
        }) {
            return match.1
        }

        let hash = searchable.unicodeScalars.reduce(0) { partial, scalar in
            (partial &* 31) &+ Int(scalar.value)
        }
        let index = Int(UInt(bitPattern: hash) % UInt(landscapeFallbackNames.count))
        return landscapeFallbackNames[index]
    }
}
