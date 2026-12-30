import SwiftUI

struct PlayerStageCatalogArtwork: View {
    let sources: EpisodeLandscapeArtworkSources
    let readsSavedPublicArtworkOnly: Bool
    let requestsEnabled: Bool
    let usesAppleEnvironmentChrome: Bool
    let animatesChanges: Bool

    init(scope: PlaybackSessionScope, episode: PlayerEpisodeDetails?, episodeID: String?,
         posterPath: String?, backdropPath: String?, requestsEnabled: Bool,
         usesAppleEnvironmentChrome: Bool, animatesChanges: Bool) {
        // A two-episode file may retain the previous details during a
        // handoff. Never paint its still for the newly selected episode.
        let allowsCatalogArtwork = scope == .standard || scope == .downloadsOnly
        sources = .init(episodeStillURL: allowsCatalogArtwork ? episode?.matching(episodeID)?.stillURL : nil,
            seriesBackdropURL: allowsCatalogArtwork ? MediaArtworkURLPolicy.url(for: backdropPath, legacyTMDBSizePath: "w1280") : nil,
            seriesPosterURL: allowsCatalogArtwork ? MediaArtworkURLPolicy.url(for: posterPath, legacyTMDBSizePath: "w500") : nil)
        self.readsSavedPublicArtworkOnly = scope == .downloadsOnly
        self.requestsEnabled = allowsCatalogArtwork && requestsEnabled
        self.usesAppleEnvironmentChrome = usesAppleEnvironmentChrome
        self.animatesChanges = animatesChanges
    }

    var body: some View {
        EpisodeLandscapeArtwork(sources: sources, requestsEnabled: requestsEnabled,
            readsSavedPublicArtworkOnly: readsSavedPublicArtworkOnly,
            transaction: Transaction(animation: animatesChanges ? .easeOut(duration: 0.22) : nil)) {
            if let cover = cachedShelfPoster(in: .shared) {
                SecureArtworkImagePolicy.image(from: cover)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(VPColor.abyss)
            } else {
                Color.clear
            }
        }
        // Artwork is still an opening backdrop, not a video frame or a
        // substitute for the startup status and recovery controls.
        .colorMultiply(Color(white: 1 - PlayerArtworkPresentationPolicy.resolvedBackdropFallbackOverlayOpacity(
            usesAppleEnvironmentMode: usesAppleEnvironmentChrome)))
        .allowsHitTesting(false)
    }

    /// A Play action from a shelf can precede the first w500 read. Keep
    /// the smaller portrait behind it, never in place of the real request.
    func cachedShelfPoster(in cache: SecureArtworkMemoryCache) -> CGImage? {
        let generation = cache.generation
        guard let poster = sources.poster, poster.absoluteString.hasPrefix("https://image.tmdb.org/t/p/w500/"),
              let asset = PublicTMDBArtwork.asset(for: poster), asset.size == "w500",
              let preview = MediaArtworkURLPolicy.url(for: String(asset.name), legacyTMDBSizePath: "w342"),
              let image = cache.image(for: preview, maximumPixelSize: MediaCardPresentation.poster.maximumPixelSize,
                                      alternateSizes: ArtworkDecodeReuse.fittedPortraitAlternates, ifGeneration: generation),
              image.height > image.width else { return nil }
        return image
    }
}
