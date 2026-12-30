import Foundation

struct LibraryScheduledEpisode: Equatable, Sendable {
    let release: ReleaseCalendarEntry
    let today: ReleaseCalendarDay

    var shortDate: String {
        if release.date == today { return "Today" }
        return release.date.label(template: release.date.year == today.year ? "MMM d" : "MMM d y")
    }

    var spokenDate: String {
        release.date.label(template: "EEEE MMMM d y")
    }

    func detail(for savedTitle: MediaPreview) -> MediaPreview {
        var entry = release
        entry.media = savedTitle
        return entry.detailPreview
    }
}

/// Projects the in-memory Calendar snapshot once per update, not once per poster.
struct LibraryScheduledEpisodeIndex: Equatable, Sendable {
    private var byMediaID: [String: ReleaseCalendarEntry] = [:]
    private var byTMDBID: [Int: ReleaseCalendarEntry] = [:]

    init() {}

    init(releases: [ReleaseCalendarEntry], today: ReleaseCalendarDay) {
        for release in releases {
            guard release.date >= today, release.media.type == .series, let episode = release.episode,
                  episode.seasonNumber > 0, episode.episodeNumber > 0, !episode.id.isEmpty else { continue }
            let mediaID = release.media.id
            if shouldReplace(byMediaID[mediaID], with: release) { byMediaID[mediaID] = release }
            if let tmdbID = release.media.tmdbId, tmdbID > 0,
               shouldReplace(byTMDBID[tmdbID], with: release) {
                byTMDBID[tmdbID] = release
            }
        }
    }

    func release(for media: MediaPreview) -> ReleaseCalendarEntry? {
        guard media.type == .series else { return nil }
        if let exact = byMediaID[media.id] {
            if let known = media.tmdbId, let scheduled = exact.media.tmdbId,
               known > 0, scheduled > 0, known != scheduled { return nil }
            return exact
        }
        guard let tmdbID = media.tmdbId, tmdbID > 0 else { return nil }
        return byTMDBID[tmdbID]
    }

    private func shouldReplace(_ entry: ReleaseCalendarEntry?, with candidate: ReleaseCalendarEntry) -> Bool {
        guard let entry, let old = entry.episode, let new = candidate.episode else { return true }
        if candidate.date != entry.date { return candidate.date < entry.date }
        if new.seasonNumber != old.seasonNumber { return new.seasonNumber < old.seasonNumber }
        if new.episodeNumber != old.episodeNumber { return new.episodeNumber < old.episodeNumber }
        return new.id < old.id
    }
}
