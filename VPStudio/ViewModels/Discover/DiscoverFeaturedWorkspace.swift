import Foundation
import Observation

/// A browser-window remount or catalog reorder must not reinterpret the
/// viewer's saved position as an index into a different lineup.
@Observable
@MainActor
final class DiscoverFeaturedWorkspace {
    struct RotationRequest: Equatable {
        let owner: UUID
        let titleID: String
        let lineup: [String]
        let revision: UInt64
    }

    private(set) var preferredTitleID: String?
    private(set) var resetGeneration: UInt64 = 0
    private(set) var isRotationHeldBySelection = false
    private var presentedLineup: [String] = []
    private var lineupPresented = false
    private var recoveryPresented = false
    private var rotationRevision: UInt64 = 0
    private var owner: UUID?

    private var interactions: Set<String> = []
    private(set) var pendingPlay: MediaPreview?

    func setInteraction(_ control: String, active: Bool, owner token: UUID) {
        guard owner == token else { return }
        guard interactions.contains(control) != active else { return }
        if active { interactions.insert(control) } else { interactions.remove(control) }
        rotationRevision &+= 1
    }

    func rememberPlay(_ item: MediaPreview, owner token: UUID) {
        guard owner == token, !lineupPresented, pendingPlay == nil, selectedTitle(in: presentedLineup) == item.id else { return }
        pendingPlay = item
        rotationRevision &+= 1
    }

    func cancelPendingPlay(owner token: UUID) {
        guard owner == token else { return }
        pendingPlay = nil
    }

    func takeReadyPlay(for item: MediaPreview, action: DiscoverFeaturedPlaybackPresentation, owner token: UUID) -> Bool {
        guard owner == token, pendingPlay == item, selectedTitle(in: presentedLineup) == item.id,
              !action.isChecking else { return false }
        pendingPlay = nil
        // A failed lookup isn't permission to retry or fall back to local playback.
        switch action.serverAction {
        case nil, .retryHistory, .retryNext, .next(_, retry: true): return false
        default: return true
        }
    }

    func attach(lineup: [String]) -> UUID {
        let token = UUID()
        owner = token
        interactions.removeAll()
        pendingPlay = nil
        presentedLineup = lineup
        lineupPresented = false
        recoveryPresented = false
        return token
    }

    func updateLineup(_ lineup: [String], owner token: UUID) {
        guard owner == token, presentedLineup != lineup else { return }
        presentedLineup = lineup
        if selectedTitle(in: lineup) != pendingPlay?.id { pendingPlay = nil }
        rotationRevision &+= 1
        if lineup.count < 2 { lineupPresented = false }
    }

    func detach(_ token: UUID) {
        guard owner == token else { return }
        owner = nil
        interactions.removeAll()
        pendingPlay = nil
        lineupPresented = false
        recoveryPresented = false
    }

    func isLineupPresented(owner token: UUID) -> Bool {
        owner == token && lineupPresented
    }

    @discardableResult
    func setLineupPresented(_ presented: Bool, owner token: UUID) -> Bool {
        guard owner == token, !presented || presentedLineup.count > 1 else { return false }
        if lineupPresented != presented {
            lineupPresented = presented
            if presented { pendingPlay = nil }
            // A timer already waking up cannot rotate over the sheet or
            // immediately after it closes, even if the selected title is unchanged.
            rotationRevision &+= 1
        }
        return true
    }

    func selectedTitle(in lineup: [String]) -> String? {
        if let preferredTitleID, lineup.contains(preferredTitleID) { return preferredTitleID }
        // An incomplete refresh is not a new selection.
        return lineup.first
    }

    @discardableResult
    func select(_ titleID: String, in lineup: [String], owner token: UUID, holdRotation: Bool = false) -> Bool {
        guard owner == token, presentedLineup == lineup, lineup.contains(titleID) else { return false }
        if pendingPlay?.id != titleID { pendingPlay = nil }
        if preferredTitleID != titleID { preferredTitleID = titleID }
        if holdRotation { isRotationHeldBySelection = true }
        rotationRevision &+= 1
        return true
    }

    @discardableResult
    func releaseSelectionHold(owner token: UUID) -> Bool {
        guard owner == token else { return false }
        if isRotationHeldBySelection {
            isRotationHeldBySelection = false
            rotationRevision &+= 1
        }
        return true
    }

    func setRecoveryPresented(_ presented: Bool, owner token: UUID) {
        guard owner == token, recoveryPresented != presented else { return }
        recoveryPresented = presented
        rotationRevision &+= 1
    }

    func rotationRequest(in lineup: [String], owner token: UUID) -> RotationRequest? {
        guard owner == token, presentedLineup == lineup, lineup.count > 1, !lineupPresented,
              interactions.isEmpty, pendingPlay == nil, !isRotationHeldBySelection, !recoveryPresented,
              let title = selectedTitle(in: lineup) else { return nil }
        return RotationRequest(owner: token, titleID: title, lineup: lineup, revision: rotationRevision)
    }

    @discardableResult
    func advance(_ request: RotationRequest, in lineup: [String]) -> Bool {
        guard rotationRequest(in: lineup, owner: request.owner) == request,
              let index = lineup.firstIndex(of: request.titleID) else { return false }
        return select(lineup[DiscoverHeroRotationPolicy.nextIndex(current: index, count: lineup.count)],
                      in: lineup, owner: request.owner)
    }

    func reset() {
        pendingPlay = nil
        interactions.removeAll()
        preferredTitleID = nil
        presentedLineup = []
        lineupPresented = false
        recoveryPresented = false
        isRotationHeldBySelection = false
        owner = nil
        resetGeneration &+= 1
    }
}
