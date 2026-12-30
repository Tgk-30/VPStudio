import Foundation
#if os(visionOS)
import os
#endif

enum NativeVideoLookaheadPolicy {
    static func depth(cacheBytes: Int, requested: Int) -> Int {
        guard cacheBytes >= 3 * 16 * 1_024 * 1_024 else { return 0 }
        return min(2, max(0, requested))
    }

    static func permitsInterval(seconds: TimeInterval) -> Bool {
        seconds.isFinite && seconds > 0 && seconds <= 2.1
    }

    static func reportsVideoProgress(includingVideo: Bool, speculative: Bool, cancelled: Bool) -> Bool {
        includingVideo && !speculative && !cancelled
    }

    /// A conservative working reserve, not a documented visionOS memory limit.
    /// Unknown/non-app snapshots do not authorize speculative allocations.
    static func hasMemoryHeadroom() -> Bool {
        #if os(visionOS)
        return os_proc_available_memory() >= 1_024 * 1_024 * 1_024
        #else
        return false
        #endif
    }
}
