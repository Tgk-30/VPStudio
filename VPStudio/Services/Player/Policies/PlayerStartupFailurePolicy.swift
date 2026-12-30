import Foundation

enum PlayerStartupFailurePolicy {
    private static let directLinkKeywords: [String] = [
        "expired",
        "forbidden",
        "unauthorized",
        "access denied",
        "permission denied",
        "not found",
        "bad server response",
        "file does not exist"
    ]

    private static let directLinkStatusCodes = [401, 403, 404, 410, 451]
    private static let directLinkNSErrorCodes = [-1011, -1100]

    /// Preserve an explicit server denial when AVFoundation puts it in
    /// the failure reason instead of the event. Never copy that text out.
    static func deniedLinkStatus(in failure: NSError) -> Int? {
        guard let reason = (failure.userInfo[NSLocalizedFailureReasonErrorKey] as? String)?.lowercased() else { return nil }
        return directLinkStatusCodes.first { matches(statusCode: $0, in: reason) }
    }

    /// A format refusal can accompany a failed request. A different error
    /// in the log or a second cause isn't evidence for changing decoders.
    static func permitsFormatRecovery(_ failure: NSError, statusCode: Int,
                                      statusDomain: String?, comment: String?) -> Bool {
        guard statusDomain != NSURLErrorDomain,
              statusCode == 0 || (200..<300).contains(statusCode) || statusCode == failure.code,
              !contradictsFormatRefusal(comment), !hasDeliveryEvidence(failure),
              failure.userInfo[NSMultipleUnderlyingErrorsKey] == nil else { return false }
        guard let cause = failure.userInfo[NSUnderlyingErrorKey] else { return true }
        guard let underlying = cause as? NSError, underlying.domain == NSOSStatusErrorDomain else { return false }
        return underlying.userInfo[NSUnderlyingErrorKey] == nil
            && underlying.userInfo[NSMultipleUnderlyingErrorsKey] == nil && !hasDeliveryEvidence(underlying)
    }

    private static func hasDeliveryEvidence(_ error: NSError) -> Bool {
        contradictsFormatRefusal(error.userInfo[NSLocalizedDescriptionKey] as? String)
            || contradictsFormatRefusal(error.userInfo[NSLocalizedFailureReasonErrorKey] as? String)
    }

    private static func contradictsFormatRefusal(_ value: String?) -> Bool {
        guard let text = value?.lowercased() else { return false }
        // Some item logs contain the HTTP response only in the comment.
        // A 503 should block decoder recovery, not cause a link renewal.
        return isDirectLinkFailureDescription(text, allowBareNotFound: false)
            || text.contains("timed out") || text.contains("timeout")
            || text.range(of: #"\b(?:http(?:/\d(?:\.\d)?)?|status(?: code)?|response)\s*[:=]?\s*[345]\d\d\b"#,
                          options: .regularExpression) != nil
    }

    static func shouldSkipRemainingEnginesAndRefreshCurrentStream(
        after error: Error,
        stream: StreamInfo,
        priorRefreshAttempts: Int
    ) -> Bool {
        refreshPlan(after: error, stream: stream, priorRefreshAttempts: priorRefreshAttempts) != nil
    }

    static func refreshPlan(after error: Error, stream: StreamInfo, priorRefreshAttempts: Int) -> PlayerStreamLinkRefreshPlan? {
        if NativeStreamDeliveryIssue.from(error) == .linkUnavailable {
            return PlayerStreamLinkRecovery.readyLinkPlan(for: stream, priorAttempts: priorRefreshAttempts)
        }
        return refreshPlan(after: error, stream: stream, priorRefreshAttempts: priorRefreshAttempts, enginesExhausted: false)
    }

    static func mayRenewHistoryPlaybackLink(after error: Error) -> Bool {
        guard !(error is NativeItemFormatIssue) else { return false }
        if let issue = NativeStreamDeliveryIssue.from(error) { return issue == .linkUnavailable }
        if case .startupTimeout? = error as? PlayerEngineError { return false }
        // AVFoundation and compatibility errors may expose the origin denial
        // only in their nested error. Do not renew on a decoder timeout.
        return isDirectLinkFailureDescription(normalizedDescription(for: error))
    }

    static func confirmAmbiguousHistoryLinkRefusal(after error: Error, stream: StreamInfo) async -> Bool {
        // AVPlayer's progressive loader can collapse an expired HTTP 410
        // into this generic item failure. The message alone isn't evidence.
        guard case let .initializationFailed(.avPlayer, detail)? = error as? PlayerEngineError,
              detail.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "resource unavailable",
              PlaybackSessionScope.serverHistory.admits(stream),
              PlayerStreamLinkRecovery.readyLinkPlan(for: stream, priorAttempts: 0) != nil else { return false }
        return await NativeMediaHTTPRangeReader.confirmsLinkRefusal(stream)
    }

    static func shouldRefreshCurrentStreamAfterEngineExhaustion(
        errors: [Error],
        stream: StreamInfo,
        priorRefreshAttempts: Int
    ) -> Bool {
        refreshPlan(afterEngineExhaustion: errors, stream: stream, priorRefreshAttempts: priorRefreshAttempts) != nil
    }

    static func refreshPlan(afterEngineExhaustion errors: [Error], stream: StreamInfo,
                            priorRefreshAttempts: Int) -> PlayerStreamLinkRefreshPlan? {
        // Keep a verified refusal on the exact ready file, even if another
        // decoder also reported a timeout.
        if errors.contains(where: { NativeStreamDeliveryIssue.from($0) == .linkUnavailable }) {
            return PlayerStreamLinkRecovery.readyLinkPlan(for: stream, priorAttempts: priorRefreshAttempts)
        }
        return errors.lazy.compactMap {
            refreshPlan(after: $0, stream: stream, priorRefreshAttempts: priorRefreshAttempts, enginesExhausted: true)
        }.first
    }

    private static func refreshPlan(after error: Error, stream: StreamInfo, priorRefreshAttempts: Int,
                                    enginesExhausted: Bool) -> PlayerStreamLinkRefreshPlan? {
        guard !(error is NativeItemFormatIssue) else { return nil }
        // The connection failed before the picture started (a refusing or dead
        // CDN node): once every engine is out of options, one renewed link may
        // be served elsewhere. Bounded by the plan's own attempt limit.
        // "Unusable ranges" from a CDN link is the same story seen from the
        // reader's side: on the headset an expired link answered the
        // first read with no usable bytes after minutes of good playback.
        if let issue = NativeStreamDeliveryIssue.from(error), issue == .interrupted || issue == .unusableRanges {
            guard enginesExhausted else { return nil }
            return PlayerStreamLinkRecovery.refreshPlan(for: stream, priorAttempts: priorRefreshAttempts)
        }
        if case .startupTimeout = error as? PlayerEngineError {
            guard enginesExhausted || isTorBoxStream(stream) else { return nil }
        } else {
            guard isDirectLinkFailureDescription(normalizedDescription(for: error)) else { return nil }
        }
        return PlayerStreamLinkRecovery.refreshPlan(for: stream, priorAttempts: priorRefreshAttempts)
    }

    static func normalizedDescription(for error: Error) -> String {
        var fragments: [String] = []

        func append(_ value: String?) {
            guard let value else { return }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            fragments.append(trimmed.lowercased())
        }

        append(error.localizedDescription)

        if let engineError = error as? PlayerEngineError {
            switch engineError {
            case .invalidStreamURL(let value):
                append(IndexerLogSanitizer.redactedMessage(value))
            case .startupTimeout:
                break
            case .initializationFailed(_, let message):
                append(IndexerLogSanitizer.redactedMessage(message))
            }
        }

        let nsError = error as NSError
        append(nsError.domain)
        append("code=\(nsError.code)")
        append(nsError.userInfo[NSLocalizedFailureReasonErrorKey] as? String)

        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError {
            append(underlying.domain)
            append("code=\(underlying.code)")
            append(underlying.localizedDescription)
            append(underlying.userInfo[NSLocalizedFailureReasonErrorKey] as? String)
        }

        return fragments.joined(separator: " | ")
    }

    private static func matches(statusCode: Int, in description: String) -> Bool {
        description.contains("http \(statusCode)") ||
        description.contains("status code \(statusCode)") ||
        description.contains("status=\(statusCode)") ||
        description.contains("response \(statusCode)") ||
        description.contains("error \(statusCode)")
    }

    private static func isDirectLinkFailureDescription(_ description: String, allowBareNotFound: Bool = true) -> Bool {
        guard !description.isEmpty else { return false }

        if directLinkStatusCodes.contains(where: { matches(statusCode: $0, in: description) }) {
            return true
        }

        // A mixed item failure can fall back to a plain error description.
        // "Decoder not found" is still not an HTTP 404 in that path.
        let detail = description.replacingOccurrences(of: "decoder not found", with: "")
        if directLinkKeywords.contains(where: { (allowBareNotFound || $0 != "not found") && detail.contains($0) }) {
            return true
        }

        return directLinkNSErrorCodes.contains(where: {
            description.contains("error \($0)") ||
            description.contains("code=\($0)") ||
            description.contains("code \($0)")
        })
    }

    private static func isTorBoxStream(_ stream: StreamInfo) -> Bool {
        TorBoxPlaybackPolicy.isTorBoxStream(stream)
    }
}
