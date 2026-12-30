import Foundation

/// Checking an alternate is not permission to tear down the playing source.
/// One owner either commits the checked resource or discards it exactly once.
enum NativeExpandedSourcePreparation {
    enum Failure: LocalizedError, Equatable {
        case unavailable, timedOut, resumeUnavailable, sourcePositionChanged, positionUnconfirmed, episodeStartUnavailable

        var errorDescription: String? {
            switch self {
            case .unavailable: "Apple's player couldn’t prepare this version. Your video hasn’t changed."
            case .timedOut: "This version took too long to check. Your video hasn’t changed."
            case .resumeUnavailable: "This version couldn’t reach the requested position. Your video hasn’t changed."
            case .sourcePositionChanged: "Playback changed while checking this version. Choose it again to switch at your new position."
            case .positionUnconfirmed: "Wait for the seek to finish or confirm your position on the timeline, then choose this version again."
            case .episodeStartUnavailable: "The start of this episode couldn’t be verified in the combined file. Choose another source. Your video hasn’t changed."
            }
        }
    }

    /// Capture selection intent, not the moving clock. A pending source may
    /// follow normal playback but cannot consume a newer seek or transport action.
    struct SelectionPosition {
        let itemID: ObjectIdentifier?
        let foregroundRevision: UUID
        let nativeJumpRevision: UUID
        let readiness: PlayerAppleTheaterPolicy.NativePositionReadiness

        func requireConfirmed() throws {
            guard itemID != nil, readiness == .settled else { throw Failure.positionUnconfirmed }
        }

        func validate(current: Self) throws {
            try requireConfirmed()
            try current.requireConfirmed()
            guard itemID == current.itemID, foregroundRevision == current.foregroundRevision,
                  nativeJumpRevision == current.nativeJumpRevision else { throw Failure.sourcePositionChanged }
        }
    }

    struct SourceStart {
        let pausedPosition: TimeInterval?

        init(_ handoff: PlayerSourceSwitchHandoff?) {
            pausedPosition = handoff.flatMap { $0.requestsPlayback ? nil : $0.position }
        }

        func validate(current handoff: PlayerSourceSwitchHandoff?) throws {
            // Moving playback still hands off at the latest clock. A paused
            // choice must hand off at the clock the detached item checked.
            switch (pausedPosition, Self(handoff).pausedPosition) {
            case (nil, nil): return
            case let (expected?, actual?) where (expected == 0) == (actual == 0)
                && AVPlayerSeekRequest.acceptsLanding(actual: actual, target: expected): return
            default: throw Failure.sourcePositionChanged
            }
        }
    }

    @MainActor
    static func checkResumeLanding(
        at position: TimeInterval,
        waitForSeek: () async -> AVPlayerSeekRequest.Outcome,
        pausedTime: () -> TimeInterval?
    ) async throws {
        try Task.checkCancellation()
        let outcome = await waitForSeek()
        try Task.checkCancellation()
        switch outcome {
        case .completed: try validateResumeLanding(at: position, pausedTime: pausedTime())
        case .cancelled: throw CancellationError()
        case .timedOut: throw Failure.timedOut
        case .interrupted, .invalidTarget: throw Failure.resumeUnavailable
        }
    }

    static func validateResumeLanding(at position: TimeInterval, pausedTime: TimeInterval?) throws {
        guard let pausedTime, AVPlayerSeekRequest.acceptsLanding(actual: pausedTime, target: position) else {
            throw Failure.resumeUnavailable
        }
    }

    @MainActor
    static func replace<Resource>(
        ownsSelection: () -> Bool,
        prepare: () async throws -> Resource,
        revalidate: (Resource) async throws -> Void = { _ in },
        commit: (Resource) throws -> Void,
        discard: (Resource) async -> Void
    ) async throws {
        try Task.checkCancellation()
        guard ownsSelection() else { throw CancellationError() }
        let resource = try await prepare()
        do {
            try Task.checkCancellation()
            guard ownsSelection() else { throw CancellationError() }
            try await revalidate(resource)
            try Task.checkCancellation()
            guard ownsSelection() else { throw CancellationError() }
            try commit(resource)
        } catch {
            await discard(resource)
            throw error
        }
    }
}
