import AVFoundation
import Foundation

/// Starts immediately so startup can buffer at the saved position, but exposes
/// a bounded acknowledgement instead of treating a submitted seek as success.
final class AVPlayerSeekRequest: @unchecked Sendable {
    enum Outcome: String, Sendable {
        case completed, interrupted, timedOut, cancelled, invalidTarget
    }

    @MainActor
    final class CaptionSelectionUpdate {
        private weak var item: AVPlayerItem?
        private var update: ((AVPlayerItem) -> Void)?

        init(item: AVPlayerItem, update: @escaping (AVPlayerItem) -> Void) {
            self.item = item
            self.update = update
        }

        @discardableResult
        func apply(to player: AVPlayer) -> Bool {
            defer { update = nil }
            guard let playerItem = player.currentItem else { return false }
            return apply(toItem: playerItem)
        }

        @discardableResult
        func apply(toItem playerItem: AVPlayerItem) -> Bool {
            defer { update = nil }
            guard let update, let item, playerItem === item else { return false }
            update(item)
            return true
        }
    }

    private let lock = NSLock()
    private var outcome: Outcome?
    private let cancelPendingFollowup: @Sendable () -> Void
    private weak var resetRendererItem: AVPlayerItem?

    init(validTarget: Bool = true, resetRendererItem: AVPlayerItem? = nil, cancelPendingFollowup: @escaping @Sendable () -> Void = {},
         start: (@escaping @Sendable (Bool) -> Void) -> Void) {
        self.resetRendererItem = resetRendererItem
        self.cancelPendingFollowup = cancelPendingFollowup
        guard validTarget else { outcome = .invalidTarget; return }
        start { [weak self] completed in
            self?.finish(completed ? .completed : .interrupted)
        }
    }

    @MainActor
    convenience init(player: AVPlayer, to seconds: TimeInterval, refreshesPausedRendering: Bool = false,
                     pausedCaptionLanguage: String? = nil, detachedCaptionChoice: CaptionSelectionUpdate? = nil) {
        self.init(player: player, at: Self.mediaTime(for: seconds), refreshesPausedRendering: refreshesPausedRendering,
            pausedCaptionLanguage: pausedCaptionLanguage, detachedCaptionChoice: detachedCaptionChoice)
    }

    static func mediaTime(for seconds: TimeInterval) -> CMTime {
        guard seconds.isFinite, seconds >= 0 else { return .invalid }
        // AVFoundation can choose different samples for equal times expressed
        // at different scales. Keep the existing clock when it is exact.
        let standard = CMTime(seconds: seconds, preferredTimescale: 600)
        if standard.isNumeric, standard.seconds == seconds { return standard }
        // The 600 Hz UI clock can truncate an authored cut into the preceding
        // frame. Preserve exact Matroska millisecond positions where possible.
        if let milliseconds = Int64(exactly: (seconds * 1_000).rounded()) {
            let authored = CMTime(value: milliseconds, timescale: 1_000)
            if authored.seconds == seconds { return authored }
        }
        let scale: CMTimeScale = 1_000_000_000
        guard let value = Int64(exactly: (seconds * Double(scale)).rounded(.up)) else { return .invalid }
        let time = CMTime(value: value, timescale: scale)
        if time.seconds >= seconds { return time }
        let (next, overflow) = value.addingReportingOverflow(1)
        return overflow ? .invalid : CMTime(value: next, timescale: scale)
    }

    @MainActor
    convenience init(player: AVPlayer, at time: CMTime, refreshesPausedRendering: Bool,
                     pausedCaptionLanguage: String? = nil, detachedCaptionChoice: CaptionSelectionUpdate? = nil,
                     ownsPausedRendererRefresh: @escaping @MainActor () -> Bool = { true }) {
        let validTarget = time.isNumeric && time.seconds >= 0
        var resetItem: AVPlayerItem?
        if validTarget, refreshesPausedRendering, player.rate == 0,
           let item = player.currentItem, item.status == .readyToPlay {
            Self.alignPausedCaptionPreference(in: player, language: pausedCaptionLanguage)
            // A mounted native HLS renderer can retain a corrupted paused
            // picture after a seek. Reattach the same item so AVKit
            // refreshes its rendering graph without replacing the movie,
            // selected tracks, player or expanded experience.
            player.replaceCurrentItem(with: nil)
            detachedCaptionChoice?.apply(toItem: item)
            player.replaceCurrentItem(with: item)
            resetItem = item
        }
        let followup = Followup()
        self.init(validTarget: validTarget, resetRendererItem: resetItem,
                  cancelPendingFollowup: { followup.cancel() }) { completion in
            guard let resetItem else {
                player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero, completionHandler: completion)
                return
            }
            player.seek(to: time,
                        toleranceBefore: .zero, toleranceAfter: .zero) { [weak player, weak resetItem] finished in
                let landed = player.map { Self.acceptsLanding(actual: $0.currentTime().seconds, target: time.seconds) } ?? false
                Task { @MainActor in
                    guard finished, followup.isActive, let player, let resetItem,
                          player.currentItem === resetItem else { completion(false); return }
                    if landed {
                        completion(ownsPausedRendererRefresh())
                        return
                    }
                    // Reattaching HLS can finish its initial seek at EXT-X-START
                    // instead of the requested position. Now that reload has
                    // completed, make one exact seek and verify its real landing.
                    guard followup.claimRetry(ifCurrent: ownsPausedRendererRefresh) else { completion(false); return }
                    player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak player, weak resetItem] retried in
                        let landed = player.map { Self.acceptsLanding(actual: $0.currentTime().seconds, target: time.seconds) } ?? false
                        Task { @MainActor in
                            guard followup.isActive, let player, let resetItem,
                                  player.currentItem === resetItem else { completion(false); return }
                            completion(retried && landed && ownsPausedRendererRefresh())
                        }
                    }
                }
            }
        }
    }

    deinit { cancelPendingFollowup() }

    @MainActor
    func didResetPausedRenderer(for item: AVPlayerItem) -> Bool {
        resetRendererItem === item
    }

    static func manualCaptionLanguage(isAutomatic: Bool, language: String?) -> String? {
        guard !isAutomatic, let language, !language.isEmpty, language.utf8.count <= 128,
              language.split(separator: "-", omittingEmptySubsequences: false).allSatisfy({ part in
                  !part.isEmpty && part.utf8.allSatisfy {
                      (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0)
                  }
              }) else { return nil }
        return language
    }

    @MainActor @discardableResult
    static func alignPausedCaptionPreference(in player: AVPlayer, language: String?) -> Bool {
        guard let language = manualCaptionLanguage(isAutomatic: false, language: language) else { return false }
        // A native paused renderer reset can initialize captions from the old
        // automatic language even while the item reports a newer manual choice.
        // Align only that choice; leave Off, automatic selection and audio alone.
        let characteristics = player.mediaSelectionCriteria(forMediaCharacteristic: .legible)?.preferredMediaCharacteristics
        player.setMediaSelectionCriteria(AVPlayerMediaSelectionCriteria(
            preferredLanguages: [language], preferredMediaCharacteristics: characteristics
        ), forMediaCharacteristic: .legible)
        return true
    }

    static func acceptsLanding(actual: TimeInterval, target: TimeInterval) -> Bool {
        actual.isFinite && target.isFinite && actual >= 0 && target >= 0
            && abs(actual - target) <= 1.0 / 600 + 1e-8
    }

    final class Followup: @unchecked Sendable {
        private let lock = NSLock()
        private var active = true
        private var retried = false
        var isActive: Bool { lock.withLock { active } }
        @MainActor func claimRetry(ifCurrent: () -> Bool) -> Bool {
            // The completion can arrive between ownership polls. Recheck at
            // dispatch before the same item receives a second seek.
            guard ifCurrent() else { return false }
            return lock.withLock {
                guard active, !retried else { return false }
                retried = true
                return true
            }
        }
        func cancel() { lock.withLock { active = false } }
    }

    static func refreshesPausedRendering(isNativeSurface: Bool, hasStarted: Bool,
                                        isPlaybackRequested: Bool, isHLS: Bool) -> Bool {
        isNativeSurface && hasStarted && !isPlaybackRequested && isHLS
    }

    static func acceptsPausedTimeJump(target: TimeInterval, previousTarget: TimeInterval?, isPending: Bool) -> Bool {
        guard !isPending, target.isFinite, target >= 0 else { return false }
        guard let previousTarget, previousTarget.isFinite, previousTarget >= 0 else { return true }
        return abs(previousTarget - target) > 1.0 / 600
    }

    func wait(timeout: Duration = .seconds(30),
              isCurrent: (@Sendable () async -> Bool)? = nil) async -> Outcome {
        await wait(until: ContinuousClock.now + max(.zero, timeout), isCurrent: isCurrent)
    }

    func wait(until deadline: ContinuousClock.Instant,
              isCurrent: (@Sendable () async -> Bool)? = nil) async -> Outcome {
        await withTaskCancellationHandler {
            let clock = ContinuousClock()
            while true {
                // Cancellation wins even if a completion arrived just before Close.
                if Task.isCancelled { return .cancelled }
                if let isCurrent, !(await isCurrent()) { cancelPendingFollowup(); return .cancelled }
                if Task.isCancelled { return .cancelled }
                if let result = result() { return result }
                if clock.now >= deadline { cancelPendingFollowup(); finish(.timedOut); continue }
                do { try await Task.sleep(for: min(.milliseconds(20), clock.now.duration(to: deadline))) }
                catch { return .cancelled }
            }
        } onCancel: { cancelPendingFollowup() }
    }

    private func result() -> Outcome? {
        lock.lock()
        defer { lock.unlock() }
        return outcome
    }

    private func finish(_ value: Outcome) {
        lock.lock()
        defer { lock.unlock() }
        guard outcome == nil else { return }
        outcome = value
    }
}
