import Foundation

/// A layout can repeat (A → B → A), but a callback from its first render
/// cannot serve the replacement. Keep the owner off SwiftUI's hot scroll path.
@MainActor
final class BrowserScrollCallbackOwner<Layout: Equatable> {
    struct Input: Equatable {
        let viewport: ObjectIdentifier
        let layout: Layout
    }

    struct Lease: Equatable {
        let owner = UUID()
        let input: Input
    }

    private(set) var current: Lease?

    func renew(_ input: Input, replacing previous: Lease?, live: Bool) -> Lease? {
        guard current == previous, !live || previous?.input != input else { return nil }
        let lease = Lease(input: input)
        current = lease
        return lease
    }

    func represents(_ lease: Lease) -> Bool { current?.owner == lease.owner }

    func retire(_ lease: Lease) -> Bool {
        guard represents(lease) else { return false }
        current = nil
        return true
    }
}
