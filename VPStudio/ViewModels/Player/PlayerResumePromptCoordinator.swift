import Foundation
import Observation

/// A checkpoint decision can survive a retry for the same episode, but the
/// prompt and its buttons belong to just one preparation.
@MainActor
@Observable
final class PlayerResumePromptCoordinator {
    struct Request: Identifiable {
        let id = UUID()
        let preparationID: UUID
        let prompt: PlayerResumePrompt
        let title: String?
        let compactTitle: String?
    }

    private(set) var pending: Request?
    @ObservationIgnored private var reply: AsyncStream<PlayerResumeChoice>.Continuation?

    func ask(_ prompt: PlayerResumePrompt, preparationID: UUID, title: String? = nil,
             compactTitle: String? = nil) async -> PlayerResumeChoice? {
        guard !Task.isCancelled else { return nil }
        retire()
        let request = Request(preparationID: preparationID, prompt: prompt, title: title, compactTitle: compactTitle)
        let (choices, continuation) = AsyncStream<PlayerResumeChoice>.makeStream(bufferingPolicy: .bufferingOldest(1))
        reply = continuation
        pending = request
        defer { if pending?.id == request.id { retire() } }

        var iterator = choices.makeAsyncIterator()
        let choice = await iterator.next()
        guard !Task.isCancelled, pending?.id == request.id else { return nil }
        return choice
    }

    @discardableResult
    func choose(_ choice: PlayerResumeChoice, requestID: UUID, preparationID: UUID?) -> Bool {
        guard let pending, pending.id == requestID, pending.preparationID == preparationID, let reply else { return false }
        self.reply = nil  // A second tap cannot change a confirmed answer.
        let result = reply.yield(choice)
        reply.finish()
        if case .enqueued = result { return true }
        return false
    }

    func retire() {
        pending = nil
        reply?.finish()
        reply = nil
    }
}
