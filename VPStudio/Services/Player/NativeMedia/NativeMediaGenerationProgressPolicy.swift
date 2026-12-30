import Foundation

/// A slow, productive local rendition is buffering, not a frozen decoder.
/// Fresh completed generations provide bounded evidence; queued work alone
/// must not suppress recovery from a genuinely blocked reader or encoder.
enum NativeMediaGenerationProgressPolicy {
    static func shouldExtendStartupWait(generationProgressing: Bool, elapsed: TimeInterval, budget: TimeInterval) -> Bool {
        generationProgressing && elapsed.isFinite && budget.isFinite && elapsed >= 0 && elapsed < budget
    }

    static func shouldKeepWaiting(isBuffering: Bool, transportWaiting: Bool, playbackRequested: Bool, stopped: Bool,
                                 activeJobs: Int, lastGenerationUptime: TimeInterval?, nowUptime: TimeInterval) -> Bool {
        guard isBuffering, transportWaiting, playbackRequested, !stopped, activeJobs > 0,
              let lastGenerationUptime, lastGenerationUptime.isFinite, lastGenerationUptime >= 0,
              nowUptime.isFinite, nowUptime >= lastGenerationUptime else { return false }
        return nowUptime - lastGenerationUptime < 15
    }

    static func preferredRecoveryEngine(explicit: PlayerEngineKind?, remuxMatroska: Bool, matchesSource: Bool) -> PlayerEngineKind? {
        guard matchesSource else { return nil }
        return explicit ?? (remuxMatroska ? .avPlayer : nil)
    }

    static func shouldRemux(canAttempt: Bool, pendingHandoffMatches: Bool,
                            recoveryMatches: Bool, recoveryRequestsNative: Bool, activeNativeItemMatches: Bool) -> Bool {
        canAttempt && (pendingHandoffMatches || (recoveryMatches && (recoveryRequestsNative || activeNativeItemMatches)))
    }
}
