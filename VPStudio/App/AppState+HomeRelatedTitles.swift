import Foundation

/// More Like This on the finished screen for a film started from Home (journey J66). A title
/// page hands its own list over with the session; Home has none, so it is read once the film
/// has played, never on the way to the first picture. With no list, no key or in Offline the
/// finished screen is as before, without the row.
struct PlayerHomeRelatedTitles {
    let sessionID: UUID
    var titles: [MediaPreview] = []
}

extension AppState {
    /// Home is what the viewer returns to: no title page or collection is open above it.
    private var isHomeUnderPlayer: Bool {
        selectedTab == .discover && discoverDetailRoute == nil && discoverCollectionSelection == nil
    }

    @discardableResult
    func loadHomeRelatedTitles(for sessionID: UUID?, provider: (any DetailMetadataProviding)? = nil) -> Task<Void, Never>? {
        guard let session = activePlayerSession, session.id == sessionID, homeRelatedTitles?.sessionID != sessionID,
              session.moreLikeThis == nil, session.playbackScope == .standard, isHomeUnderPlayer,
              let tmdbID = session.tmdbId, tmdbID > 0,
              NetworkModePolicy.allows(.metadata, mode: networkMode, host: nil) else { return nil }
        homeRelatedTitles = .init(sessionID: session.id)
        let type = session.mediaDetails?.type ?? (session.episodeId == nil ? .movie : .series)
        return Task(priority: .utility) { [weak self] in
            // The provider the film's own title page would use, and the same rule: never the film itself.
            guard let self else { return }
            let source: any DetailMetadataProviding
            if let provider { source = provider } else {
                guard let configuration = try? await browserMetadataConfiguration() else { return }
                source = DetailViewModel.defaultDetailProvider(configuration: configuration)
            }
            guard let result = try? await source.getRecommendations(tmdbId: tmdbID, type: type, page: 1),
                  activePlayerSession?.id == sessionID, homeRelatedTitles?.sessionID == sessionID, !isResettingAllData else { return }
            homeRelatedTitles?.titles = Array(result.items.filter { $0.id != session.mediaId && $0.tmdbId != tmdbID }
                .prefix(PlayerMoreLikeThis.limit))
        }
    }

    func homeRelatedTitles(for sessionID: UUID?) -> [MediaPreview] {
        guard let list = homeRelatedTitles, list.sessionID == sessionID, isHomeUnderPlayer else { return [] }
        return list.titles
    }

    /// Opens a chosen title above Home, where the viewer lands when the player closes.
    func openHomeRelatedTitle(_ title: MediaPreview, from sessionID: UUID?) -> Bool {
        guard homeRelatedTitles(for: sessionID).contains(where: { $0.id == title.id }) else { return false }
        discoverDetailRoute = DiscoverNavigationPolicy.browseRoute(for: title)
        homeRelatedTitles = nil
        return true
    }
}
