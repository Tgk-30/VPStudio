import Foundation

/// Only the app's visible room owns an in-place change. AVKit owns its own picker.
enum RoomPickerRoute: Equatable {
    case window, room, system

    init(open: Bool, nativeExpanded: Bool, roomShowsMovie: Bool) {
        if nativeExpanded { self = .system }
        else if open && roomShowsMovie { self = .room }
        else { self = .window }
    }
}

/// An incoming room stays off scene until it can replace the current one.
/// A new choice supersedes a load, never a fade or selection commit.
struct RoomSwitchPolicy {
    enum Phase: Equatable { case idle, loading(UUID), fading(UUID), saving(UUID) }
    private(set) var phase = Phase.idle

    mutating func begin() -> UUID? {
        switch phase {
        case .idle, .loading:
            let id = UUID()
            phase = .loading(id)
            return id
        case .fading, .saving:
            return nil
        }
    }

    mutating func ready(_ id: UUID) -> Bool {
        guard phase == .loading(id) else { return false }
        phase = .fading(id)
        return true
    }

    mutating func save(_ id: UUID) -> Bool {
        guard phase == .fading(id) else { return false }
        phase = .saving(id)
        return true
    }

    mutating func finish(_ id: UUID) {
        if phase == .loading(id) || phase == .fading(id) || phase == .saving(id) { phase = .idle }
    }

    struct Levels: Equatable {
        let old: Float
        let new: Float
    }

    /// As in the study, dip the scenery through dark. Never blend two
    /// coplanar sky spheres or apply opacity to a common scene ancestor.
    func levels(elapsed: TimeInterval, reduced: Bool) -> Levels {
        guard case .fading = phase else {
            if case .saving = phase { return Levels(old: 0, new: 1) }
            return Levels(old: 1, new: 0)
        }
        func ease(_ value: Double) -> Float {
            let t = Float(min(1, max(0, value)))
            return t * t * (3 - 2 * t)
        }
        if reduced { return Levels(old: 0, new: 1) }
        return Levels(old: 1 - ease(elapsed / 0.36), new: ease((elapsed - 0.36) / 0.64))
    }
}
