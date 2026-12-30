import SwiftUI

/// Keep the feedback in browser chrome. The destination itself switches immediately.
struct TabTransitionPolicy {
    static let crossfadeDuration: TimeInterval = 0.1
    let reduceMotion: Bool

    var animation: Animation? {
        reduceMotion ? nil : .easeInOut(duration: Self.crossfadeDuration)
    }

    var pageTransition: AnyTransition {
        reduceMotion ? .identity : .opacity
    }

    var selectionTransaction: Transaction {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = reduceMotion
        return transaction
    }
}
