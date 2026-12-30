import Foundation

enum PlayerSessionRouting {
    struct QueueSnapshot: Sendable {
        let activeSource: StreamInfo
        let episodeID: String?
        let scope: PlaybackSessionScope
        let streams: [StreamInfo]

        func owns(_ live: Self) -> Bool {
            func sameEntry(_ left: StreamInfo, _ right: StreamInfo) -> Bool {
                left == right && left.id == right.id && left.matchesPlaybackRequest(right)
                    && left.localCheckpointFingerprint == right.localCheckpointFingerprint
            }
            return episodeID == live.episodeID && scope == live.scope && sameEntry(activeSource, live.activeSource)
                && streams.count == live.streams.count
                && zip(streams, live.streams).allSatisfy { sameEntry($0.0, $0.1) }
        }
    }

    nonisolated static func sessionStreams(primary: StreamInfo, available: [StreamInfo]) -> [StreamInfo] {
        var seen = Set<String>()
        var routed: [StreamInfo] = []
        routed.reserveCapacity(available.count + 1)

        routed.append(primary)
        seen.insert(primary.id)
        var peers = [primary.redactedPlaybackID: [primary]]

        for stream in available where PlayerStreamURLPolicy.isLaunchable(stream) {
            let base = stream.redactedPlaybackID
            let variant = sessionVariant(stream, alongside: peers[base, default: []])
            guard seen.insert(variant.id).inserted else { continue }
            routed.append(variant)
            peers[base, default: []].append(variant)
        }

        return routed
    }

    nonisolated static func sessionVariant(_ stream: StreamInfo, alongside current: [StreamInfo]) -> StreamInfo {
        guard !stream.streamURL.isFileURL else { return stream }
        let base = stream.redactedPlaybackID
        var hasCollision = false
        for existing in current where existing.redactedPlaybackID == base {
            if stream.matchesPlaybackRequest(existing) {
                return stream.identifyingPlaybackVariant(matching: existing)
            }
            // A peer that already has an opaque ID does not reserve the
            // ordinary ID. In particular, renewal must not re-key its sibling.
            if existing.id == stream.id { hasCollision = true }
        }
        return hasCollision ? stream.identifyingPlaybackVariant() : stream
    }

    nonisolated static func playbackQueue(primary: StreamInfo, available: [StreamInfo]) async -> [StreamInfo] {
        let routed = sessionStreams(primary: primary, available: available)
        return await rankFallbacks(routed)
    }

    /// Reorder existing choices, never rebuild or authorize them from launch
    /// arguments on view re-entry. An accepted choice or renewed delivery can
    /// already own the player by the time this ranking returns.
    @MainActor
    static func rankOwnedQueue(_ snapshot: QueueSnapshot, live: () -> QueueSnapshot?,
                               rank: ([StreamInfo]) async -> [StreamInfo] = rankFallbacks) async -> [StreamInfo]? {
        guard !Task.isCancelled, snapshot.streams.count > 2 else { return nil }
        let ranked = await rank(snapshot.streams)
        guard !Task.isCancelled, let current = live(), snapshot.owns(current),
              current.streams.allSatisfy(current.scope.admits) else { return nil }
        let orderedIDs = ranked.map(\.id)
        let currentIDs = current.streams.map(\.id)
        guard orderedIDs != currentIDs, orderedIDs.count == currentIDs.count,
              Set(orderedIDs) == Set(currentIDs),
              orderedIDs.first == currentIDs.first else { return nil }
        // Publish the live entries. Ranking has no authority to replace the
        // runtime credentials or other source metadata on any row.
        let entries = Dictionary(current.streams.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard entries.count == currentIDs.count else { return nil }
        return orderedIDs.compactMap { entries[$0] }
    }

    nonisolated static func rankFallbacks(_ queue: [StreamInfo]) async -> [StreamInfo] {
        guard queue.count > 2, !Task.isCancelled else { return queue }
        let worker = Task.detached(priority: .userInitiated) {
            let scored = queue.dropFirst().map { stream in
                (stream: stream, score: fallbackScore(for: stream), id: stream.id)
            }
            let sorted = scored.sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                if lhs.stream.quality != rhs.stream.quality { return lhs.stream.quality > rhs.stream.quality }
                let lhsSize = lhs.stream.sizeBytes ?? 0
                let rhsSize = rhs.stream.sizeBytes ?? 0
                if lhsSize != rhsSize { return lhsSize > rhsSize }
                return lhs.id < rhs.id
            }.map(\.stream)
            return [queue[0]] + sorted
        }
        return await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
    }

    nonisolated private static func fallbackScore(for stream: StreamInfo) -> Int {
        var score = 0
        score += stream.quality.sortOrder * 140
        score += stream.source.qualityTier * 24

        switch stream.hdr {
        case .dolbyVision:
            score += 40
        case .hdr10Plus, .hdr10:
            score += 28
        case .hlg:
            score += 18
        case .sdr:
            break
        }

        if stream.audio.spatialAudioHint {
            score += 22
        }

        switch stream.codec {
        case .h265:
            score += 14
        case .av1, .vp9:
            score += 12
        case .h264:
            score += 10
        case .xvid:
            score += 4
        case .unknown:
            break
        }

        if let bytes = stream.sizeBytes {
            let gigabytes = min(max(0, Int(bytes / 1_000_000_000)), 4)
            score += min(gigabytes * 3, 12)
        }

        return score
    }
}
