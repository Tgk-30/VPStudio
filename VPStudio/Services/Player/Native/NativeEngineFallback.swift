import Foundation

/// Every time VPStudio Player couldn't open or keep playing a stream, with the
/// container and why, and never a URL. The playback trace prints each event
/// and diagnostics/tests read `events`. A file it can't play goes to the next
/// engine in the route (AVPlayer, when the route allows); a delivery failure
/// stays with VPStudio Player so startup or the mid-film reconnect can renew
/// the link.
@MainActor
enum NativeEngineFallback {
    enum Reason: Equatable, Sendable, CustomStringConvertible {
        /// The file isn't one VPStudio Player can open (container, codec, no picture).
        case unsupportedFormat(String)
        /// Delivery failed (link refused, interrupted, timed out). Another
        /// engine would only meet the same dead link.
        case temporary(String)
        /// It opened, then failed while playing.
        case playbackFailed(String)
        case source(NativeSourceFailure)
        case cancelled

        var description: String {
            switch self {
            case .unsupportedFormat(let detail): "unsupported-format(\(detail))"
            case .temporary(let detail): "temporary(\(detail))"
            case .playbackFailed(let detail): "playback-failed(\(detail))"
            case .source(let issue): "source(\(issue))"
            case .cancelled: "cancelled"
            }
        }

        var isTemporary: Bool { if case .temporary = self { true } else { false } }
    }

    struct Event: Equatable, Sendable {
        /// The container VPStudio Player chose from the provider's file name, or "probed".
        let container: String
        let reason: Reason
        /// False when VPStudio Player kept the failure (a delivery failure or a
        /// cancellation): another engine would only meet the same link.
        var handedOver = true
    }

    /// Only a file VPStudio Player can't play goes to another engine. A link
    /// that refused, dropped or timed out fails here, so startup can renew it.
    nonisolated static func allowsHandOver(_ reason: Reason) -> Bool {
        if case .source = reason { return false }
        return !reason.isTemporary && reason != .cancelled
    }

    private(set) static var events: [Event] = []
    /// How many hand-overs have ever been recorded, and the count when the
    /// last delivery failure (dead or refusing link) was. A startup compares
    /// them with its own starting count: a refused connection must earn a renewed
    /// link, not read as a decode error.
    private(set) static var recordedCount = 0
    private(set) static var lastDeliveryFailureCount = 0

    /// A delivery failure was recorded after `mark` (a `recordedCount` read at
    /// the start of the attempt).
    static func deliveryFailed(since mark: Int) -> Bool { lastDeliveryFailureCount > mark }

    @discardableResult
    static func record(stream: StreamInfo, error: Error) -> Event {
        let container = NativeEngineSource.container(for: stream).map { "\($0)" } ?? "probed"
        let reason = classify(error)
        let event = Event(container: container, reason: reason, handedOver: stream.sourceInput == nil && allowsHandOver(reason))
        events.append(event)
        recordedCount += 1
        if stream.sourceInput == nil, event.reason.isTemporary { lastDeliveryFailureCount = recordedCount }
        if events.count > 32 { events.removeFirst(events.count - 32) }
        PlaybackTrace.emit(event.handedOver
            ? "native engine failed; next engine in route: container=\(container) reason=\(event.reason)"
            : "native engine failed without fallback: container=\(container) reason=\(event.reason)")
        return event
    }

    static func removeAll() { events.removeAll() }

    nonisolated static let transportErrorCodes: Set<Int> = [
        NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed,
        NSURLErrorNetworkConnectionLost, NSURLErrorNotConnectedToInternet, NSURLErrorTimedOut,
    ]

    nonisolated static func classify(_ error: Error) -> Reason {
        switch error {
        case NativeSourceFailure.cancelled:
            return .cancelled
        case let issue as NativeSourceFailure:
            return .source(issue)
        case NativeEngineSource.Failure.unsupportedContainer:
            return .unsupportedFormat("container")
        case NativeMediaInput.Failure.cancelled, NativeMediaHTTPRangeReader.Failure.cancelled:
            return .cancelled
        case NativeMediaInput.Failure.streamDelivery(let issue):
            return .temporary("\(issue)")
        case let failure as NativeMediaHTTPRangeReader.Failure:
            return NativeStreamDeliveryIssue(failure).map { .temporary("\($0)") } ?? .unsupportedFormat("\(failure)")
        case NativeMediaInput.Failure.ffmpeg, NativeMediaInput.Failure.unsupportedInput, NativeMediaInput.Failure.probeBudgetExceeded:
            return .unsupportedFormat("demux")
        case NativeMediaInput.Failure.input:
            return .temporary("read")
        case NativeEnginePipeline.Failure.noVideo:
            return .unsupportedFormat("no video")
        case NativeEnginePipeline.Failure.unsupportedVideo(let codec):
            return .unsupportedFormat("video \(codec)")
        default:
            // A connection the system itself refused or lost ("Could not
            // connect to the server"): a delivery failure, not the file's.
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain, transportErrorCodes.contains(nsError.code) {
                return .temporary("connection")
            }
            // The engine reports open and play failures as text.
            let message = nsError.localizedDescription
            if message.contains("stopped responding") { return .temporary("stalled") }
            // A demux read that kept failing (connection reset, CDN node gone) or a
            // network file that ended early: the link failed mid-film. This reaches
            // PlayerView's mid-playback reconnect, which resumes at the position.
            if message.hasPrefix("read(") { return .temporary(message.contains("ended early") ? "ended early" : "read") }
            if message.hasPrefix("noVideo") { return .unsupportedFormat("no video") }
            if message.hasPrefix("unsupportedVideo") { return .unsupportedFormat("video codec") }
            if message.hasPrefix("open(") { return .unsupportedFormat("open") }
            return .playbackFailed(IndexerLogSanitizer.redactedErrorMessage(error))
        }
    }
}
