/// The launch scope is fixed. Privacy settings can change while a title
/// stays open. Local files and embedded tracks need no network permission.
struct PlayerNetworkAccess {
    let scope: PlaybackSessionScope
    var mode: NetworkMode

    var canFindSources: Bool {
        scope.allowsOnlineFeatures && NetworkModePolicy.allows(.indexers, mode: mode, host: nil)
    }

    var canTranslate: Bool {
        scope.allowsOnlineFeatures && NetworkModePolicy.allows(.ai, mode: mode, host: nil)
    }

    func allowsCatalog(_ provider: SubtitleCatalogProvider, playbackHost: String?) -> Bool {
        guard scope.allowsOnlineFeatures else { return false }
        switch provider {
        case .openSubtitles:
            return NetworkModePolicy.allows(.subtitles, mode: mode, host: nil)
        case .yawfStream:
            // The catalog client requires the server and playback origins to match.
            return NetworkModePolicy.allows(.yawfServer, mode: mode, host: playbackHost)
        }
    }
}
