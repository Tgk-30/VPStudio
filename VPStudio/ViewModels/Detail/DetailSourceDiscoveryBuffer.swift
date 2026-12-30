import Foundation

/// Indices in one catalog snapshot. Cache reports identify only local resolver
/// rows; a direct link or a YAWF row is not a second copy of that claim.
struct DetailSourceCacheIndex {
    private var slots: [String: [Int]] = [:]

    mutating func append(_ rows: [TorrentResult], startingAt start: Int = 0) {
        for (offset, row) in rows.enumerated() {
            if let hash = row.localCacheKey { slots[hash, default: []].append(start + offset) }
        }
    }

    func changes(in rows: [TorrentResult], for results: PlaybackSourceCacheResults) -> [(index: Int, row: TorrentResult)] {
        var changes: [(index: Int, row: TorrentResult)] = []
        for (hash, (status, _)) in results where status != .unknown {
            guard let indices = slots[hash] else { continue }
            for index in indices {
                var row = rows[index]
                if row.applyLocalCache(results) { changes.append((index, row)) }
            }
        }
        return changes
    }
}

/// Job-scoped rows for first-ready playback and the picker preview, with one
/// shared cache-check queue. Early cache results carry over to the final catalog.
struct DetailSourceDiscoveryBuffer {
    private(set) var partialRows: [TorrentResult] = []
    private var partialCacheIndex = DetailSourceCacheIndex()
    private var readyIndices = IndexSet()
    // Keep provider delivery order without scanning or copying the unready
    // catalog every time Play or the picker needs its confirmed choices.
    var readyRows: [TorrentResult] { readyIndices.map { partialRows[$0] } }

    struct CacheUpdate {
        let results: PlaybackSourceCacheResults
        let hasNewReadyRows: Bool
    }

    private(set) var outstandingCacheKeys = Set<String>()
    private var issuedCacheKeys = Set<String>()
    private var cacheResults: PlaybackSourceCacheResults = [:]
    private var withdrawnReadyClaims = Set<PlaybackSourceReadyClaim>()
    private var retiredOutstandingCacheServices: [String: Set<DebridServiceType>] = [:]
    private var queuedHashes = Set<String>()
    private var pendingHashes: [String] = []
    private var nextHashOffset = 0

    @discardableResult
    mutating func receive(_ rows: [TorrentResult], filters: SourceFilterOptions) -> Bool {
        let delivered = applyingKnownCache(to: rows)
        let start = partialRows.count
        let previousReadyCount = readyIndices.count
        partialCacheIndex.append(delivered, startingAt: start)
        for (offset, row) in delivered.enumerated() where row.isInstantPlaybackCandidate {
            readyIndices.insert(start + offset)
        }
        partialRows.append(contentsOf: delivered)
        enqueueUnknownSources(SourceFilterPolicy.discoveryCandidates(delivered, options: filters))
        return readyIndices.count != previousReadyCount
    }

    mutating func finishSearch(with rows: [TorrentResult], filters: SourceFilterOptions) -> [TorrentResult] {
        partialRows.removeAll()
        partialCacheIndex = DetailSourceCacheIndex()
        readyIndices.removeAll()
        let delivered = applyingKnownCache(to: rows)
        updateEligibleSources(SourceFilterPolicy.discoveryCandidates(delivered, options: filters))
        return delivered
    }

    /// Keep already issued checks, but don't spend a new request on copies
    /// the viewer can't use. A relaxed limit can admit those rows later.
    mutating func updateEligibleSources(_ rows: [TorrentResult], excluding unverified: Set<String> = []) {
        let unsent = pendingHashes.dropFirst(nextHashOffset)
        if !unsent.isEmpty {
            let eligible = Set(rows.lazy.filter { $0.cacheAvailability == .unknown }.compactMap(\.localCacheKey))
            let withdrawn = Set(unsent).subtracting(eligible)
            if !withdrawn.isEmpty {
                pendingHashes = unsent.filter { !withdrawn.contains($0) }
                nextHashOffset = 0
                outstandingCacheKeys.subtract(withdrawn)
                queuedHashes.subtract(withdrawn)
            }
        }
        enqueueUnknownSources(rows, excluding: unverified)
    }

    mutating func nextCacheBatch(limit: Int) -> [String] {
        guard limit > 0, nextHashOffset < pendingHashes.count else { return [] }
        let end = nextHashOffset + min(limit, pendingHashes.count - nextHashOffset)
        let batch = Array(pendingHashes[nextHashOffset..<end])
        issuedCacheKeys.formUnion(batch)
        nextHashOffset = end
        if end == pendingHashes.count {
            pendingHashes.removeAll(keepingCapacity: true)
            nextHashOffset = 0
        }
        return batch
    }

    @discardableResult
    mutating func applyCache(_ results: PlaybackSourceCacheResults) -> CacheUpdate {
        let current = retiredOutstandingCacheServices.isEmpty ? results : results.filter { hash, result in
            guard let retired = retiredOutstandingCacheServices[hash] else { return true }
            if case .cached = result.0 { return !retired.contains(result.1) }
            return false
        }
        for (hash, result) in current where queuedHashes.contains(hash) {
            if case .cached? = cacheResults[hash]?.0 { continue }
            guard result.0 != .unknown else { continue }
            cacheResults[hash] = result
        }
        let previousReadyCount = readyIndices.count
        for (index, row) in partialCacheIndex.changes(in: partialRows, for: current) {
            partialRows[index] = row
            if row.isInstantPlaybackCandidate { readyIndices.insert(index) }
        }
        return CacheUpdate(results: current, hasNewReadyRows: readyIndices.count != previousReadyCount)
    }

    mutating func withdrawReadyClaim(_ claim: PlaybackSourceReadyClaim, localCacheKey: String?) {
        withdrawnReadyClaims.insert(claim)
        if let hash = localCacheKey {
            if let known = cacheResults[hash], known.1.rawValue == claim.service {
                cacheResults.removeValue(forKey: hash)
            }
            // An older batch can return its first hit after an indexer's
            // own ready claim already failed. Unsent checks are still fresh.
            if issuedCacheKeys.contains(hash),
               let service = claim.service.flatMap(DebridServiceType.init(rawValue:)) {
                retiredOutstandingCacheServices[hash, default: []].insert(service)
            }
            // Require a deliberate recheck rather than another automatic
            // check when the full catalog replaces its ready preview.
            queuedHashes.insert(hash)
        }
        partialRows = applyingKnownCache(to: partialRows)
        readyIndices = IndexSet(partialRows.indices.filter { partialRows[$0].isInstantPlaybackCandidate })
    }

    func unverifiedCacheKeys(in batch: [String]) -> Set<String> {
        Set(batch.filter { DebridHashValidator.normalizedInfoHash($0) == $0 && cacheResults[$0] == nil })
    }

    mutating func completeCacheBatch(_ keys: Set<String>) {
        outstandingCacheKeys.subtract(keys)
        issuedCacheKeys.subtract(keys)
        for hash in keys { retiredOutstandingCacheServices.removeValue(forKey: hash) }
    }

    mutating func retryUnverifiedCacheKeys(_ hashes: [String]) {
        // A retry is admitted only once the normal queue has drained.
        guard pendingHashes.isEmpty else { return }
        var seen = Set<String>()
        for hash in hashes where cacheResults[hash] == nil && seen.insert(hash).inserted {
            // Returning from Settings may retain the published rows without
            // retaining the old task's queue or callbacks.
            queuedHashes.insert(hash)
            pendingHashes.append(hash)
            outstandingCacheKeys.insert(hash)
        }
    }

    private mutating func enqueueUnknownSources(_ rows: [TorrentResult], excluding unverified: Set<String> = []) {
        for row in rows where row.cacheAvailability == .unknown {
            guard let hash = row.localCacheKey, !unverified.contains(hash),
                  queuedHashes.insert(hash).inserted else { continue }
            pendingHashes.append(hash)
            outstandingCacheKeys.insert(hash)
        }
    }

    private func applyingKnownCache(to rows: [TorrentResult]) -> [TorrentResult] {
        guard !cacheResults.isEmpty || !withdrawnReadyClaims.isEmpty else { return rows }
        return rows.map { row in
            var row = row
            if let claim = PlaybackSourceReadyClaim(row), withdrawnReadyClaims.contains(claim) {
                claim.withdraw(from: &row)
            }
            row.applyLocalCache(cacheResults)
            return row
        }
    }
}
