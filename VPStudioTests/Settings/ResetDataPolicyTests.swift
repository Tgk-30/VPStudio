import Foundation
import Testing
@testable import VPStudio

@Suite("Reset Data Policy")
struct ResetDataPolicyTests {
    @Test func confirmationPhraseAllowsOnlyTrimmedResetText() {
        #expect(ResetDataPolicy.requiredConfirmationPhrase == "RESET")
        #expect(ResetDataPolicy.normalizedConfirmationText("  RESET\n") == "RESET")
        #expect(ResetDataPolicy.canExecuteReset(confirmationText: "RESET"))
        #expect(ResetDataPolicy.canExecuteReset(confirmationText: " reset "))
        #expect(!ResetDataPolicy.canExecuteReset(confirmationText: "RESET EVERYTHING"))
        #expect(!ResetDataPolicy.canExecuteReset(confirmationText: ""))
        #expect(!ResetDataPolicy.canExecuteReset(confirmationText: " \n\t "))
    }

    @Test func resettingStateAlwaysDisablesDestructiveAction() {
        #expect(!ResetDataPolicy.canExecuteReset(confirmationText: "RESET", isResetting: true))
        #expect(ResetDataPolicy.canExecuteReset(confirmationText: "RESET", isResetting: false))
    }

    @Test func deletionItemsCoverEveryResetCategoryShownToUsers() {
        #expect(ResetDataPolicy.deletionItems == [
            ResetDataPolicy.DeletionItem(icon: "key.fill", title: "API Keys & Credentials"),
            ResetDataPolicy.DeletionItem(icon: "clock.fill", title: "Watch History & Library"),
            ResetDataPolicy.DeletionItem(icon: "arrow.down.circle.fill", title: "Downloads"),
            ResetDataPolicy.DeletionItem(icon: "mountain.2.fill", title: "Environment Assets"),
            ResetDataPolicy.DeletionItem(icon: "gearshape.fill", title: "All Settings"),
        ])
    }

    @Test func visibleResetControlLabelsStayStableForUITestsAndAccessibility() {
        #expect(ResetDataPolicy.resetButtonTitle == "Reset Everything")
        #expect(ResetDataPolicy.progressAccessibilityLabel == "Reset in progress")
    }

    @Test(arguments: ResetDataStep.allCases)
    func cancelIsAvailableAtEveryUncommittedStepAndClearsThePhrase(step: ResetDataStep) {
        var flow = ResetDataFlow(step: step, confirmationText: "RESET")
        #expect(flow.canNavigate)
        let cancelled = flow.cancel()
        #expect(cancelled)
        #expect(flow.confirmationText.isEmpty)
        #expect(!flow.isResetting)
        #expect(flow.step == step)
    }

    @Test(arguments: ResetDataStep.allCases)
    func beginResetRequiresTheFinalStepAndTheConfirmationPhrase(step: ResetDataStep) {
        var flow = ResetDataFlow(step: step, confirmationText: " RESET ")
        let began = flow.beginReset()
        #expect(began == (step == .finalConfirmation))
        #expect(flow.isResetting == began)
        var blank = ResetDataFlow(step: step)
        let blankBegan = blank.beginReset()
        #expect(!blankBegan)
    }

    @Test func committedResetCannotGoBackAdvanceCancelOrBeginAgain() {
        var flow = ResetDataFlow(step: .finalConfirmation, confirmationText: "RESET")
        let began = flow.beginReset()
        #expect(began)
        let committed = flow
        flow.goBack()
        flow.advance()
        let cancelled = flow.cancel()
        let beganAgain = flow.beginReset()
        #expect(!cancelled)
        #expect(!beganAgain)
        #expect(!flow.canNavigate)
        #expect(flow == committed)
        #expect(flow.statusLabel == ResetDataPolicy.progressAccessibilityLabel)
    }

    @Test func failedResetRestoresCancelAndExplicitRetry() {
        var flow = ResetDataFlow(step: .finalConfirmation, confirmationText: "RESET")
        let began = flow.beginReset()
        #expect(began)
        flow.resetFailed()
        #expect(flow.canNavigate)
        #expect(flow.canExecuteReset)
        let retryBegan = flow.beginReset()
        #expect(retryBegan)
        flow.resetFailed()
        let cancelled = flow.cancel()
        #expect(cancelled)
        #expect(flow.confirmationText.isEmpty)
    }

    @Test func backingOutOfFinalConfirmationRequiresTypingThePhraseAgain() {
        var flow = ResetDataFlow(step: .finalConfirmation, confirmationText: "RESET")
        flow.goBack()
        #expect(flow.step == .secondConfirmation)
        #expect(flow.confirmationText.isEmpty)
        flow.advance()
        #expect(flow.step == .finalConfirmation)
        #expect(!flow.canExecuteReset)
        flow.goBack()
        flow.goBack()
        flow.goBack()
        #expect(flow.step == .warning)
    }

    @Test func phaseLabelsFollowTheActualFlowAndDoNotAdvancePastFinal() {
        var flow = ResetDataFlow()
        for step in ResetDataStep.allCases {
            #expect(flow.step == step)
            #expect(flow.statusLabel == "Step \(step.rawValue + 1) of 3")
            flow.advance()
        }
        #expect(flow.step == .finalConfirmation)
    }

}
