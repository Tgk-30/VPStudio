import Foundation

/// Pure-value policy for buffering display and quality-change toasts.
///
/// Centralizes text formatting and timing decisions that would otherwise
/// be scattered across view code.
enum PlayerBufferingPolicy {
    static let readyBufferSecondsAhead: TimeInterval = 2.0

    /// Buffered bytes describe network/demux readiness, not presentation.
    /// A buffering state may become `.playing` only after the playback clock
    /// advances or the renderer reports a newly decoded video frame.
    static func canExitBuffering(
        didAdvancePlaybackTime: Bool,
        didDecodeNewVideoFrame: Bool = false
    ) -> Bool {
        didAdvancePlaybackTime || didDecodeNewVideoFrame
    }

    // MARK: - Buffering Text

    static func surfaceFeedbackText(
        playbackState: PlayerPlaybackState,
        hasPlayedOnce: Bool,
        bufferedSecondsAhead: TimeInterval,
        decoderReady: Bool? = nil,
        activeEngine: PlayerEngineKind? = nil
    ) -> String? {
        guard playbackState == .buffering, hasPlayedOnce else { return nil }
        // A loaded range's end as a fraction of the whole movie is not
        // progress toward playback resuming, especially after a seek.
        // KSPlayer reports actual readiness, including its variable refill
        // target. An old percentage or two seconds of packets can't replace it.
        let ready = decoderReady ?? (bufferedSecondsAhead.isFinite && bufferedSecondsAhead >= readyBufferSecondsAhead)
        let status = ready ? "Resuming playback…" : "Buffering…"
        return activeEngine.map { "\($0.displayName) · \(status)" } ?? status
    }

    /// A timer can offer another copy or an in-place quality change, never apply one.
    struct Recovery: Equatable {
        let context: PlayerSourceChoicePolicy.WindowedContext
        let finder: PlayerInSessionSourceTarget?
        let canReviewVersions: Bool
        let activeEngine: PlayerEngineKind?
        let qualityItemID: UUID?

        init?(context: PlayerSourceChoicePolicy.WindowedContext, hasQueuedVersion: Bool,
              finder: PlayerInSessionSourceTarget?, activeEngine: PlayerEngineKind? = nil, qualityItemID: UUID? = nil) {
            self.finder = !hasQueuedVersion && context.scope.allowsOnlineFeatures ? finder : nil
            canReviewVersions = hasQueuedVersion || self.finder != nil
            self.activeEngine = activeEngine
            self.qualityItemID = activeEngine == .avPlayer ? qualityItemID : nil
            guard canReviewVersions || self.qualityItemID != nil else { return nil }
            self.context = context
        }

        var title: String { finder == nil ? "Choose Version" : "Find Ready Versions" }

        func afterDelay() async -> Self? {
            do {
                try await Task.sleep(for: .seconds(5))
                return Task.isCancelled ? nil : self
            } catch {
                return nil
            }
        }
    }

    // MARK: - Quality Change Toast

    /// Duration in seconds the quality-change toast remains visible.
    static let qualityToastDuration: TimeInterval = 3.0

    /// Formats the quality-change toast message.
    ///
    /// - Parameters:
    ///   - from: The previous quality string (e.g. "1080p").
    ///   - to: The new quality string (e.g. "4K").
    /// - Returns: A display string, or `nil` if the quality hasn't changed.
    static func qualityChangeMessage(from: String, to: String) -> String? {
        guard from != to else { return nil }
        return "Quality: \(from) \u{2192} \(to)"
    }

    // MARK: - Controls Lock

    /// Whether the controls-lock toggle should be shown.
    /// Always true on visionOS (accessibility); optional on macOS.
    static var showsControlsLock: Bool {
        #if os(visionOS)
        true
        #else
        true
        #endif
    }
}
