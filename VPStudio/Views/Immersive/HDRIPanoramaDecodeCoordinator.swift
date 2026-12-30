import Foundation

#if os(visionOS)

/// Serializes HDRI panorama decodes process-wide with per-key coalescing.
///
/// Rapid environment switching used to stack several concurrent 100+ MiB ImageIO
/// decodes (each RealityView rebuild spawned its own detached decode), spiking
/// memory and CPU. This actor funnels every decode through one serial chain:
///
/// - A request for a key already in flight awaits that decode instead of
///   starting a second one (coalescing).
/// - A request for a *different* key waits until the current decode finishes, so
///   at most one decode runs at any instant (serial).
///
/// The heavy synchronous decode runs on a detached task (off this actor and off
/// the main actor); the actor only bookkeeps the serial chain and the in-flight
/// map. Superseded results are discarded by the caller's existing
/// `isCurrentEnvironmentLoad` / generation guards — this coordinator changes only
/// the concurrency shape of the decode, not its failure/staleness semantics.
actor HDRIPanoramaDecodeCoordinator {
    static let shared = HDRIPanoramaDecodeCoordinator()

    /// Decodes currently running or queued, keyed by cache fingerprint.
    private var inFlight: [HDRICacheKey: Task<HDRISkyboxDecodedImages?, Never>] = [:]
    /// How many callers are awaiting each in-flight decode. When the last awaiter
    /// is cancelled the underlying detached job is cancelled too — detached tasks
    /// do NOT inherit cancellation, so without this a superseded environment's
    /// decode would run to completion and stall the serial chain behind dead work.
    private var awaiterCounts: [HDRICacheKey: Int] = [:]
    /// Tail of the serial chain: the next distinct-key decode awaits this before
    /// running its own heavy work.
    private var serialTail: Task<Void, Never>?

    /// Actor-isolated snapshot for observing actual overlap, not task scheduling.
    func pendingRequestCount(for key: HDRICacheKey) -> Int {
        awaiterCounts[key, default: 0]
    }

    /// Returns the decoded images for `key`, running `decode` at most once per
    /// in-flight key and never concurrently with another key's decode. Cancelling
    /// the calling task propagates to the underlying decode once no other caller
    /// is still awaiting it.
    func decodedImages(
        for key: HDRICacheKey,
        url: URL,
        decode: @escaping @Sendable (URL) -> HDRISkyboxDecodedImages?
    ) async -> HDRISkyboxDecodedImages? {
        let job: Task<HDRISkyboxDecodedImages?, Never>
        if let existing = inFlight[key] {
            // Coalesce: an identical request already in flight is awaited, not
            // re-decoded.
            job = existing
        } else {
            let previousTail = serialTail
            job = Task<HDRISkyboxDecodedImages?, Never>.detached(priority: .userInitiated) {
                // Serial gate: wait for the previous decode in the chain to finish
                // so only one heavy decode is resident at a time.
                _ = await previousTail?.value
                guard !Task.isCancelled else { return nil }
                // Bound the peak footprint of transient ImageIO/CoreGraphics
                // buffers to this single decode.
                return autoreleasepool {
                    decode(url)
                }
            }
            inFlight[key] = job
            // Advance the serial tail so the next distinct-key decode waits for
            // this one even if it is cancelled (a cancelled job still finishes).
            serialTail = Task { _ = await job.value }
        }

        awaiterCounts[key, default: 0] += 1
        let result = await withTaskCancellationHandler {
            await job.value
        } onCancel: {
            Task { await self.releaseAwaiter(for: key, job: job) }
        }
        finishAwaiter(for: key, job: job)
        return result
    }

    /// Cancellation path: drop one awaiter; cancel the decode if nobody is left.
    private func releaseAwaiter(for key: HDRICacheKey, job: Task<HDRISkyboxDecodedImages?, Never>) {
        guard inFlight[key] == job else { return }
        let remaining = (awaiterCounts[key] ?? 1) - 1
        if remaining <= 0 {
            awaiterCounts[key] = nil
            job.cancel()
            inFlight[key] = nil
        } else {
            awaiterCounts[key] = remaining
        }
    }

    /// Normal-completion path: drop one awaiter; clear bookkeeping when the last
    /// awaiter finishes. (The cancellation handler may already have cleaned up.)
    private func finishAwaiter(for key: HDRICacheKey, job: Task<HDRISkyboxDecodedImages?, Never>) {
        guard inFlight[key] == job else { return }
        let remaining = (awaiterCounts[key] ?? 1) - 1
        if remaining <= 0 {
            awaiterCounts[key] = nil
            inFlight[key] = nil
        } else {
            awaiterCounts[key] = remaining
        }
    }
}
#endif
