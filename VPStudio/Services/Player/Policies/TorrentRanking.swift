import Foundation

enum TorrentRanking {
    private struct RankedSource: Sendable {
        let offset: Int
        let torrent: TorrentResult
        let availability: Int
        let matchesPreferredQuality: Bool
        let score: Int

        nonisolated static func precedes(_ lhs: Self, _ rhs: Self) -> Bool {
            if lhs.availability != rhs.availability { return lhs.availability > rhs.availability }
            if lhs.matchesPreferredQuality != rhs.matchesPreferredQuality { return lhs.matchesPreferredQuality }
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.torrent.seeders != rhs.torrent.seeders { return lhs.torrent.seeders > rhs.torrent.seeders }
            return lhs.offset < rhs.offset
        }
    }

    /// Keep the browse order by default. Automatic playback instead keeps
    /// ready sources ahead of probes and promotes the target within each tier.
    nonisolated static func sort(
        _ torrents: [TorrentResult],
        preferredQuality: VideoQuality,
        preferCached: Bool,
        preferAtmos: Bool,
        hdrPreference: HDRPreference,
        automaticPlayback: Bool = false
    ) -> [TorrentResult] {
        torrents.enumerated().map { offset, torrent in
            rankedSource(torrent, offset: offset, preferredQuality: preferredQuality, preferCached: preferCached,
                         preferAtmos: preferAtmos, hdrPreference: hdrPreference, automaticPlayback: automaticPlayback)
        }.sorted(by: RankedSource.precedes).map(\.torrent)
    }

    /// Uses the same ranking as episode continuation without sorting the
    /// entire list for Detail's one-source decision.
    nonisolated static func bestReadySource(
        _ torrents: [TorrentResult],
        preferredQuality: VideoQuality,
        preferCached: Bool,
        preferAtmos: Bool,
        hdrPreference: HDRPreference,
        isEligible: (TorrentResult) -> Bool
    ) -> TorrentResult? {
        var best: RankedSource?
        for (offset, torrent) in torrents.enumerated() where torrent.isInstantPlaybackCandidate && isEligible(torrent) {
            let candidate = rankedSource(torrent, offset: offset, preferredQuality: preferredQuality, preferCached: preferCached,
                                         preferAtmos: preferAtmos, hdrPreference: hdrPreference, automaticPlayback: true)
            if best.map({ RankedSource.precedes(candidate, $0) }) ?? true { best = candidate }
        }
        return best?.torrent
    }

    nonisolated static func availabilityPriority(_ torrent: TorrentResult, preferCached: Bool) -> Int {
        guard preferCached else { return 0 }
        if torrent.isInstantPlaybackCandidate { return 2 }
        return torrent.cacheAvailability == .notCached ? 0 : 1
    }

    /// Stable partition after asynchronous availability checks. Keep the user's
    /// quality/audio ordering within each availability tier and retain all rows.
    nonisolated static func prioritizingAvailability(_ torrents: [TorrentResult], preferCached: Bool) -> [TorrentResult] {
        guard preferCached else { return torrents }
        var tiers = [[TorrentResult]](repeating: [], count: 3)
        for torrent in torrents {
            tiers[availabilityPriority(torrent, preferCached: true)].append(torrent)
        }
        return tiers.reversed().flatMap { $0 }
    }

    nonisolated static func sortConcurrently(
        _ torrents: [TorrentResult],
        preferredQuality: VideoQuality,
        preferCached: Bool,
        preferAtmos: Bool,
        hdrPreference: HDRPreference
    ) async -> [TorrentResult] {
        guard torrents.count > 8 else {
            return sort(
                torrents,
                preferredQuality: preferredQuality,
                preferCached: preferCached,
                preferAtmos: preferAtmos,
                hdrPreference: hdrPreference
            )
        }

        let scored = await withTaskGroup(of: RankedSource.self) { group in
            for (offset, torrent) in torrents.enumerated() {
                group.addTask {
                    rankedSource(torrent, offset: offset, preferredQuality: preferredQuality, preferCached: preferCached,
                                 preferAtmos: preferAtmos, hdrPreference: hdrPreference)
                }
            }

            var results: [RankedSource] = []
            results.reserveCapacity(torrents.count)
            for await value in group {
                results.append(value)
            }
            return results
        }

        return scored.sorted(by: RankedSource.precedes).map(\.torrent)
    }

    private nonisolated static func rankedSource(
        _ torrent: TorrentResult,
        offset: Int,
        preferredQuality: VideoQuality,
        preferCached: Bool,
        preferAtmos: Bool,
        hdrPreference: HDRPreference,
        automaticPlayback: Bool = false
    ) -> RankedSource {
        RankedSource(
            offset: offset,
            torrent: torrent,
            availability: availabilityPriority(torrent, preferCached: automaticPlayback || preferCached),
            matchesPreferredQuality: automaticPlayback && preferredQuality != .unknown && torrent.quality == preferredQuality,
            score: score(torrent, preferredQuality: preferredQuality, preferCached: preferCached,
                         preferAtmos: preferAtmos, hdrPreference: hdrPreference)
        )
    }

    /// Quality scoring within an availability tier. Instant sources are sorted
    /// first when requested; resolution remains dominant within that tier.
    ///
    /// Each quality tier occupies a 1000-point band so no combination of
    /// sub-tier bonuses (max ~460) can push a lower-resolution result above
    /// a higher-resolution one.
    ///
    /// Within a tier the order is: HDR > audio > codec > source > user prefs > seeders.
    nonisolated static func score(
        _ torrent: TorrentResult,
        preferredQuality: VideoQuality,
        preferCached: Bool,
        preferAtmos: Bool,
        hdrPreference: HDRPreference
    ) -> Int {
        var score = torrent.quality.sortOrder * 1000

        // --- HDR (0-120) ---
        switch torrent.hdr {
        case .dolbyVision: score += 120
        case .hdr10Plus:   score += 100
        case .hdr10:       score += 80
        case .hlg:         score += 40
        case .sdr:         break
        }

        // --- Audio (0-100) ---
        switch torrent.audio {
        case .atmos:   score += 100
        case .trueHD:  score += 80
        case .dtsHDMA: score += 80
        case .eac3:    score += 40
        case .dts:     score += 35
        case .ac3:     score += 30
        case .flac:    score += 25
        case .aac:     score += 10
        case .unknown: break
        }

        // --- Codec (0-60) ---
        switch torrent.codec {
        case .h265: score += 60
        case .av1, .vp9: score += 50
        case .h264: score += 30
        case .xvid: score += 5
        case .unknown: break
        }

        // --- Source (0-50) ---
        switch torrent.source {
        case .bluRay:  score += 50
        case .webDL:   score += 40
        case .webRip:  score += 30
        case .hdRip:   score += 20
        case .hdtv:    score += 15
        case .dvdRip:  score += 10
        case .cam:     break
        case .unknown: break
        }

        // --- User preferences (small boosts; must not override resolution tier) ---
        if preferCached && torrent.isCached {
            switch torrent.quality {
            case .uhd4k:
                score += 80
            case .hd1080p:
                score += 70
            case .hd720p:
                score += 60
            default:
                score += 50
            }
        } else if torrent.isCached {
            score += 20
        }
        if preferAtmos && torrent.audio.spatialAudioHint { score += 20 }
        switch hdrPreference {
        case .auto:        break
        case .dolbyVision: if torrent.hdr == .dolbyVision { score += 20 }
        case .hdr10:       if torrent.hdr == .hdr10 || torrent.hdr == .hdr10Plus { score += 20 }
        }

        // --- Seeders tiebreaker (0-50) ---
        score += min(torrent.seeders, 500) / 10

        return score
    }
}
