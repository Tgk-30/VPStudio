import Foundation

enum SourcePlaybackIntent: Equatable, Sendable {
    case readyOnly
    case waitForTransfer
}

/// Pure mapping from a `TorrentResult` to a display descriptor for the Detail
/// source-selection row. This is the testable seam for the AIOStreams-grade row:
/// it decides start availability, provider label, and formatted metadata
/// strings without importing SwiftUI or AVKit. The view binds the descriptor to
/// concrete `Color`/SF Symbols.
enum SourceRowPolicy {
    struct PlaybackRestriction: Equatable, Sendable {
        let title: String
        let detail: String
        let showsSettings: Bool
    }

    static func playbackRestriction(for source: TorrentResult, context: SourcePickerPlaybackContext,
                                    route: ReadyPlaybackModePolicy?, filters: SourceFilterOptions) -> PlaybackRestriction? {
        let effective = effectiveReadyPlaybackRoute(route, context: context)
        guard effective?.unavailableMode(forKnownDirect: source, filters: filters) != nil else { return nil }
        return nativePlaybackRestriction(context: context, requiresAppleExpanded: effective?.requiresAppleExpanded == true)
    }

    static func effectiveReadyPlaybackRoute(_ route: ReadyPlaybackModePolicy?, context: SourcePickerPlaybackContext)
        -> ReadyPlaybackModePolicy? {
        context.retainedReadyRoute ?? route.map { .init(mode: $0.mode,
            allowsExternalPlayback: context.usesExternalPreference && $0.allowsExternalPlayback,
            requiresAppleExpanded: $0.requiresAppleExpanded) }
    }

    static func nativePlaybackRestriction(context: SourcePickerPlaybackContext,
                                          requiresAppleExpanded: Bool = false) -> PlaybackRestriction {
        let needsExpanded = context.retainsAVPlayer || requiresAppleExpanded
        let detail = context.retainsAVPlayer ? "Choose another source to stay expanded."
            : needsExpanded ? "Choose another source if you want to expand." : "Choose another source to use Apple’s player."
        return .init(title: needsExpanded ? "Unavailable in Apple Expanded View" : "Unavailable in Apple's player",
                     detail: detail, showsSettings: context.canOpenPlaybackSettings)
    }

    /// Start availability for a source, including direct streams.
    enum CacheBadge: Equatable, Sendable {
        /// Instantly playable from a debrid cache — green + bolt.
        case instant
        /// An admissible direct media URL that does not use a debrid transfer.
        case direct
        /// Confirmed uncached, must be downloaded first — orange + download arrow.
        case mustDownload
        /// Cache status not yet known — no badge.
        case none

        /// Stable tint identifier the view maps to a concrete `Color`.
        var tint: BadgeTint? {
            switch self {
            case .instant, .direct: return .green
            case .mustDownload: return .orange
            case .none: return nil
            }
        }

        /// User-facing label, or `nil` when no badge should be drawn.
        var label: String? {
            switch self {
            case .instant: return "Instant"
            case .direct: return "Direct stream"
            case .mustDownload: return "Must Download"
            case .none: return nil
            }
        }

        /// SF Symbol name, or `nil` when no badge should be drawn.
        var symbol: String? {
            switch self {
            case .instant: return "bolt.fill"
            case .direct: return "bolt.fill"
            case .mustDownload: return "arrow.down.circle.fill"
            case .none: return nil
            }
        }
    }

    enum PlayAction: Equatable, Sendable {
        case play
        case playIfReady
        case waitAndPlay

        var intent: SourcePlaybackIntent {
            self == .waitAndPlay ? .waitForTransfer : .readyOnly
        }

        var title: String {
            switch self {
            case .play: "Play"
            case .playIfReady: "Play if Ready"
            case .waitAndPlay: "Wait & Play"
            }
        }

        var symbol: String {
            switch self {
            case .play: "play.fill"
            case .playIfReady: "bolt"
            case .waitAndPlay: "hourglass"
            }
        }

        var progressTitle: String {
            switch self {
            case .play: "Opening stream…"
            case .playIfReady: "Checking for a ready stream…"
            case .waitAndPlay: "Waiting for the source…"
            }
        }

        var retryTitle: String {
            switch self {
            case .play: "Try Again"
            case .playIfReady: "Check Again"
            case .waitAndPlay: "Retry Wait & Play"
            }
        }

        var hint: String {
            switch self {
            case .play: "Opens the ready stream."
            case .playIfReady: "Checks this source without waiting for a transfer."
            case .waitAndPlay: "May start a transfer and waits for the source before opening playback."
            }
        }
    }

    /// Stable, SwiftUI-free tint identifier the view maps to a `Color`.
    enum BadgeTint: Equatable, Sendable {
        case green
        case orange
    }

    /// The full display descriptor for one source row.
    struct Descriptor: Equatable, Sendable {
        var cacheBadge: CacheBadge
        var sizeString: String
        /// Formatted seeders (e.g. `"42"`), or `nil` when there are none to show.
        var seedersString: String?
        /// Provider label: the cached service's display name when cached, else the indexer.
        var providerLabel: String
        /// Trailing release group (e.g. `"RARBG"`), or `nil` when not parsed.
        var releaseGroup: String?
    }

    static func descriptor(for torrent: TorrentResult) -> Descriptor {
        Descriptor(
            cacheBadge: cacheBadge(for: torrent),
            sizeString: torrent.sizeString,
            seedersString: seedersString(for: torrent),
            providerLabel: providerLabel(for: torrent),
            releaseGroup: normalizedReleaseGroup(torrent.releaseGroup)
        )
    }

    static func accessibilityDescription(for torrent: TorrentResult) -> String {
        let release = torrent.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let provider = providerLabel(for: torrent).trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = [release, provider].filter { !$0.isEmpty }
        return parts.isEmpty ? "Unnamed source" : parts.joined(separator: ", ")
    }

    static func cacheBadge(for torrent: TorrentResult) -> CacheBadge {
        if !torrent.requiresDebridResolution { return .direct }
        switch torrent.cacheAvailability {
        case .cached: return .instant
        case .notCached: return .mustDownload
        case .unknown: return .none
        }
    }

    static func primaryPlayAction(for torrent: TorrentResult) -> PlayAction {
        switch cacheBadge(for: torrent) {
        case .instant, .direct: .play
        case .mustDownload: .waitAndPlay
        // The existing YAWF endpoint cannot turn an unverified server row
        // into a guaranteed non-waiting request.
        case .none: torrent.resolutionAuthority == .localDebrid ? .playIfReady : .waitAndPlay
        }
    }

    static func seedersString(for torrent: TorrentResult) -> String? {
        torrent.seeders > 0 ? "\(torrent.seeders)" : nil
    }

    /// Prefers the cached debrid service's display name when the source is cached on
    /// a recognized service; otherwise falls back to the indexer name.
    static func providerLabel(for torrent: TorrentResult) -> String {
        if torrent.cacheAvailability == .cached,
           torrent.requiresDebridResolution,
           let raw = torrent.readyPlaybackServiceName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            if let service = DebridServiceType(rawValue: raw) {
                return service.displayName
            }
            return raw
        }
        return torrent.indexerName
    }

    private static func normalizedReleaseGroup(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
