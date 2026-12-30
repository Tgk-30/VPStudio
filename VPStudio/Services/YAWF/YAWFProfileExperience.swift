import Foundation
import Observation

/// A UI preference, never proof of authorization to view a title or edit a profile.
struct YAWFProfileExperience: Equatable, Sendable {
    let authority: YAWFHistoryAuthority
    let viewer: YAWFViewingProfiles.Profile
    let simpleMode: Bool
    let canChange: Bool

    // Decode separately from the normal session response. An old server missing
    // this preference must not break browsing, history or profile switching.
    struct Envelope: Decodable {
        struct Session: Decodable { let simpleMode: Bool }
        struct Profile: Decodable { let id: String; let simpleMode: Bool }
        struct Household: Decodable { let profiles: [Profile] }
        let session: Session
        let profiles: Household
    }

    init(_ value: Envelope, snapshot: YAWFViewingProfiles) throws {
        guard let active = value.profiles.profiles.first(where: { $0.id == snapshot.current.id }),
              active.simpleMode == value.session.simpleMode else { throw YAWFViewingProfilesError.changed }
        authority = snapshot.authority
        viewer = snapshot.current
        simpleMode = active.simpleMode
        canChange = snapshot.canManageNames
    }
}

/// The connection actor publishes only the current, verified viewer. Observing
/// this value never signs in or makes a request on a tab change.
typealias YAWFExperienceFeed = LockedObservableValue<YAWFProfileExperience?>

/// A value one actor publishes and view bodies read (the YAWF experience feed).
///
/// The lock only guards the stored value and is never held while anything
/// else runs. Observers are told after it is released, on the main actor.
/// Before this (Turn AE), `publish` notified observers inside the lock:
/// the observer callback waited for SwiftUI's update lock, which the main
/// thread held while a body waited for this lock, and switching profile
/// deadlocked the app.
@Observable
final class LockedObservableValue<Value: Equatable & Sendable>: @unchecked Sendable {
    @ObservationIgnored private let lock = NSLock()
    @ObservationIgnored private var stored: Value

    init(_ initial: Value) { stored = initial }

    var current: Value {
        access(keyPath: \.current)
        return lock.withLock { stored }
    }

    /// The new value is readable at once (the publisher reads it back);
    /// observers hear of it afterwards on the main actor, with no lock held.
    func publish(_ value: Value) {
        let changed = lock.withLock { () -> Bool in
            guard stored != value else { return false }
            stored = value
            return true
        }
        guard changed else { return }
        if Thread.isMainThread {
            MainActor.assumeIsolated { notifyObservers() }
        } else {
            Task { @MainActor [self] in notifyObservers() }
        }
    }

    @MainActor private func notifyObservers() {
        // Observers re-read `current`; the value is already stored.
        withMutation(keyPath: \.current) {}
    }
}

extension LockedObservableValue where Value == YAWFProfileExperience? {
    convenience init() { self.init(nil) }
}
