import Foundation

struct PlayerFailureDetailsContext: Equatable, Sendable {
    let state: PlayerPlaybackState
    let sourceID: String
    let title: String
    let summary: String?
    let reason: String?
    var refusedRetryMode: PlayerPlaybackMode? = nil

    var hasContent: Bool {
        state == .failed && [summary, reason].contains { value in
            value?.contains(where: { !$0.isWhitespace }) == true
        }
    }
}

struct PlayerFailureDetailsContent: Equatable, Sendable {
    let title: String
    let summary: String?
    let reason: String?
}

struct PlayerFailureDetailsRequest: Identifiable, Equatable, Sendable {
    let id: UUID
    let context: PlayerFailureDetailsContext
    let content: PlayerFailureDetailsContent
}

struct PlayerFailureEngineRetryRequest {
    let details: PlayerFailureDetailsRequest
    let preparationSessionID: UUID
    let episodeID: String?
    let mutationGeneration: UInt64

    func isCurrent(context: PlayerFailureDetailsContext, preparationSessionID: UUID,
                   episodeID: String?, mutationGeneration: UInt64) -> Bool {
        self.preparationSessionID == preparationSessionID && self.episodeID == episodeID
            && self.mutationGeneration == mutationGeneration
            && PlayerFailureDetailsPolicy.isCurrent(details, context: context)
    }
}

enum PlayerFailureDetailsPolicy {
    static let maximumInputUTF8Bytes = 32_768
    static let shortenedNotice = "[Message shortened because it exceeds the display limit.]"

    static func permitsRetry(confirmedMode: PlayerPlaybackMode?, refusedMode: PlayerPlaybackMode?) -> Bool {
        guard let refusedMode else { return true }
        guard let confirmedMode else { return false }
        return confirmedMode != refusedMode
    }

    static func request(for context: PlayerFailureDetailsContext) -> PlayerFailureDetailsRequest? {
        guard context.hasContent else { return nil }
        let title = displayText(context.title) ?? "Playback failed"
        let summary = displayText(context.summary)
        let reason = displayText(context.reason)
        return PlayerFailureDetailsRequest(id: UUID(), context: context,
            content: PlayerFailureDetailsContent(title: title, summary: summary,
                reason: reason == summary ? nil : reason))
    }

    static func isCurrent(_ request: PlayerFailureDetailsRequest, context: PlayerFailureDetailsContext) -> Bool {
        context.state == .failed && request.context == context
    }

    private static func displayText(_ value: String?) -> String? {
        guard let value else { return nil }
        let bounded: String
        if value.utf8.count > maximumInputUTF8Bytes {
            // Discard a partial final word, URL or credential before redaction.
            // Never expose a shortened token prefix that no longer matches the
            // existing complete-token sanitizer.
            let head = String(decoding: value.utf8.prefix(maximumInputUTF8Bytes), as: UTF8.self)
            let prefix = head.lastIndex(where: { $0.isWhitespace }).map { String(head[..<$0]) } ?? ""
            bounded = prefix + "\n\n" + shortenedNotice
        } else {
            bounded = value
        }
        let trimmed = bounded.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return PlayerViewStatePolicy.userVisibleErrorDescription(IndexerLogSanitizer.displayText(trimmed))
    }
}
