import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@Suite("Loading and window motion")
@MainActor
struct LoadingMotionTests {
    @Test(arguments: VPInterfaceMotion.allCases, [false, true])
    func effectivePreferenceSuppressesBothInheritedAndDescendantAnimations(
        choice: VPInterfaceMotion, system: Bool
    ) {
        let animation = Animation.easeInOut(duration: 0.18)
        var transaction = Transaction(animation: animation)
        choice.constrain(&transaction, system: system)
        let shouldBeStill = system || choice == .reduced
        #expect(transaction.animation == (shouldBeStill ? nil : animation))
        #expect(transaction.disablesAnimations == shouldBeStill)
    }

    @Test func normalMotionDoesNotOverrideAQuietCaller() {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        VPInterfaceMotion.normal.constrain(&transaction, system: false)
        #expect(transaction.disablesAnimations)
        #expect(transaction.animation == nil)
    }

}
