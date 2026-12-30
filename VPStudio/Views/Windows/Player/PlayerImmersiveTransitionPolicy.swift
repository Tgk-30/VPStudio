import Foundation
#if os(visionOS)
import SwiftUI
#endif

enum ImmersiveOpenOutcome: Equatable {
    case opened, userCancelled, systemFailure, busy, abandoned

    #if os(visionOS)
    init(_ result: OpenImmersiveSpaceAction.Result) {
        switch result {
        case .opened: self = .opened
        case .userCancelled: self = .userCancelled
        case .error: self = .systemFailure
        @unknown default: self = .systemFailure
        }
    }
    #endif
}

enum PlayerImmersiveTransitionPolicy {
    struct ImportedRoomSource: Equatable {
        let sessionID: UUID?
        let streamID: String
        let episodeID: String?
        let sourceRevision: UUID
        let dataGeneration: UInt64
    }

    @MainActor
    static func openImportedRoom(
        ownsRequest: () -> Bool,
        checkFile: () async -> Bool,
        leaveCurrentRoom: () async -> Bool,
        saveSelection: () async -> Bool,
        presentRoom: () async -> Void
    ) async {
        func isCurrent() -> Bool { !Task.isCancelled && ownsRequest() }
        guard isCurrent(), await checkFile(), isCurrent() else { return }
        guard await leaveCurrentRoom(), isCurrent() else { return }
        guard await saveSelection(), isCurrent() else { return }
        await presentRoom()
    }

    static let transitionBusyMessage = "Finish the current environment transition before changing environments."
    static let cinemaAlreadyOpenMessage = "Cinema Environment is already open."
    static let temporarilyUnavailableWhilePlaying = "The environment file is temporarily unavailable. Playing on a plain screen."

    static func missingAssetMessage(assetName: String) -> String {
        let trimmedName = assetName.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = trimmedName.isEmpty ? "this environment" : "\"\(trimmedName)\""
        return "Environment file missing for \(displayName). Re-import it from Settings."
    }

    static func assetAccessMessage(_ access: EnvironmentAssetAccess, assetName: String) -> String? {
        switch access {
        case .available: return nil
        case .missing: return missingAssetMessage(assetName: assetName)
        case .temporarilyUnavailable:
            return "The environment file is temporarily unavailable. Your import is still saved. Try again."
        }
    }

    static func activationFailureMessage(_ access: EnvironmentAssetAccess, assetName: String) -> String {
        assetAccessMessage(access, assetName: assetName) ?? "Could not select the environment. Try again."
    }

    static func environmentAlreadyOpenMessage(assetName: String) -> String {
        let trimmedName = assetName.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = trimmedName.isEmpty ? "Environment" : "\"\(trimmedName)\""
        return "\(displayName) is already open."
    }

    static func openFailedMessage(assetName: String) -> String {
        let trimmedName = assetName.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = trimmedName.isEmpty ? "this environment" : "\"\(trimmedName)\""
        return "Could not open \(displayName). Try again or choose a different environment."
    }

    enum EnvironmentOpenPlan: Equatable {
        case alreadyOpen
        case switchAndOpen
    }

    enum CinemaOpenPlan: Equatable {
        case unavailable(message: String)
        case alreadyOpen
        case open
    }

    enum TransitionReadiness: Equatable {
        case begin
        case skip
    }

    enum OpenCompletionAction: Equatable {
        case enterImmersiveMode
        case cancelTransition
    }

    enum ActiveRestorePlan: Equatable {
        case skip
        case openSelectedAsset
    }

    enum MemoryPressurePlan: Equatable {
        case ignore
        case dismiss(message: String, reason: ImmersiveDismissReason)
    }

    static func environmentOpenPlan(
        requestedAssetID: String,
        selectedAssetID: String?,
        activeEnvironment: EnvironmentType?,
        isImmersiveSpaceOpen: Bool
    ) -> EnvironmentOpenPlan {
        let normalizedRequestedAssetID = normalizedID(requestedAssetID)
        guard !normalizedRequestedAssetID.isEmpty,
              normalizedRequestedAssetID == normalizedID(selectedAssetID),
              isImmersiveSpaceOpen else {
            return .switchAndOpen
        }

        switch activeEnvironment {
        case .customEnvironment, .hdriSkybox:
            return .alreadyOpen
        case .cinemaEnvironment, nil:
            return .switchAndOpen
        }
    }

    static func cinemaOpenPlan(
        canOpen: Bool,
        hasAVPlayer: Bool,
        activeEnvironment: EnvironmentType?,
        isImmersiveSpaceOpen: Bool
    ) -> CinemaOpenPlan {
        guard canOpen, hasAVPlayer else {
            return .unavailable(message: PlayerCinemaEnvironmentPolicy.unavailableMessage)
        }

        if activeEnvironment == .cinemaEnvironment && isImmersiveSpaceOpen {
            return .alreadyOpen
        }

        return .open
    }

    /// Whether a new immersive-dismiss task should be spawned, or an already
    /// in-flight one joined.
    enum DismissSpawnDecision: Equatable {
        /// No usable in-flight dismiss task — cancel any stale handle and spawn.
        case spawn
        /// A dismiss task has already started its transaction (it is suspended
        /// inside `dismissImmersiveSpace()`). It must be allowed to finish; a
        /// second overlapping dismiss races the beta scene manager.
        case joinExisting
    }

    /// Decides whether a caller (player close, `onDisappear`) may cancel-and-
    /// recreate the immersive-dismiss task or must join the one already running.
    ///
    /// - Parameters:
    ///   - hasInFlightTask: Whether an `immersiveDismissTask` handle is non-nil.
    ///   - hasStarted: Whether that task has begun its dismiss transaction (past
    ///     the point where cancelling it would strand a half-completed dismiss).
    static func dismissSpawnDecision(
        hasInFlightTask: Bool,
        hasStarted: Bool
    ) -> DismissSpawnDecision {
        hasInFlightTask && hasStarted ? .joinExisting : .spawn
    }

    static func openReadiness(isTransitionInFlight: Bool) -> TransitionReadiness {
        isTransitionInFlight ? .skip : .begin
    }

    static func dismissReadiness(
        isImmersiveSpaceOpen: Bool,
        isTransitionInFlight: Bool
    ) -> TransitionReadiness {
        isImmersiveSpaceOpen && !isTransitionInFlight ? .begin : .skip
    }

    static func completionAction(didOpen: Bool) -> OpenCompletionAction {
        didOpen ? .enterImmersiveMode : .cancelTransition
    }

    static func activeRestorePlan(
        hasRestoreRequest: Bool,
        hasSelectedAsset: Bool
    ) -> ActiveRestorePlan {
        hasRestoreRequest && hasSelectedAsset ? .openSelectedAsset : .skip
    }

    static func memoryPressurePlan(isImmersiveSpaceOpen: Bool) -> MemoryPressurePlan {
        guard isImmersiveSpaceOpen else { return .ignore }
        return .dismiss(
            message: "Memory pressure detected. Closed immersive space to stabilize playback.",
            reason: .memoryPressure
        )
    }

    private static func normalizedID(_ id: String?) -> String {
        id?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}
