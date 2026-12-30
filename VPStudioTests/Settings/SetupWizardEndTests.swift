import SwiftUI
import Testing
import UIKit
@testable import VPStudio

#if os(visionOS)
/// Journey J40: the wizard ended with a green tick and "You're All Set!" after both essentials
/// were skipped. J42: the set-up card's third button wrapped left under a centred title.
@MainActor
@Suite("Setup wizard end and the set-up card", .serialized)
struct SetupWizardEndTests {
    private func lastStep(_ state: AppState) async -> SwiftUIViewDiagnosticHost.LiveHost {
        let host = SwiftUIViewDiagnosticHost.LiveHost(SetupWizardView(initialStep: 4).environment(state), width: 640, height: 640)
        _ = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
            host.accessibleText().contains { $0 == "Almost there" || $0 == "You're All Set!" }
        }
        return host
    }

    @Test func skippingBothEssentialsSaysWhatIsMissingAndWhereToAddIt() async throws {
        let host = await lastStep(IsolatedAppState.make())
        defer { host.close() }
        let text = host.accessibleText()
        #expect(text.contains("Almost there") && !text.contains("You're All Set!"), "\(text)")
        for missing in SetupEssentials.Missing.allCases {
            #expect(text.contains { $0.contains(missing.text) }, "\(missing) row missing: \(text)")
        }
        #expect(text.contains("Start Exploring"), "\(text)")
        try #require(host.activate("Add Debrid Account"), "\(text)")
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(3)) {
            host.accessibleText().contains("Setup progress: Step 3 of 5")
        }, "did not go back to the debrid step: \(host.accessibleText())")
    }

    @Test func bothEssentialsSavedIsAllSet() async throws {
        let state = IsolatedAppState.make()
        try await state.settingsManager.setString(key: SettingsKeys.tmdbApiKey, value: "fixture-not-a-key")
        try await state.database.saveDebridConfig(DebridConfig(id: "qa-wizard-end", serviceType: .realDebrid,
            apiTokenRef: "", isActive: true, priority: 0, createdAt: Date(), updatedAt: Date()))
        let host = await lastStep(state)
        defer { host.close() }
        let text = host.accessibleText()
        #expect(text.contains("You're All Set!") && !text.contains("Almost there"), "\(text)")
        #expect(!text.contains { $0.contains("yet:") }, "\(text)")
    }

    @Test func theSetupCardsButtonsShareOneRowAtTheStandardSize() async throws {
        let host = SwiftUIViewDiagnosticHost.LiveHost(FirstRunSetupCard(onStartSetup: {}, onConnectMetadata: {}, onWatchDownloads: {})
            .frame(maxWidth: .infinity), width: 1_280, height: 600)
        defer { host.close() }
        let root = host.rootView
        func frame(_ label: String) -> CGRect? {
            SwiftUIViewDiagnosticHost.elements(root).first { $0.accessibilityLabel == label }?.accessibilityFrame
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { frame("Watch Downloads") != nil }, "\(host.accessibleText())")
        let frames = try ["Start Setup", "Connect Catalog", "Watch Downloads"].map { try #require(frame($0)) }
        #expect(Set(frames.map { Int($0.midY.rounded()) }).count == 1, "the buttons wrap: \(frames)")
        let row = frames.reduce(frames[0]) { $0.union($1) }
        let title = try #require(frame(FirstRunSetupCard.title))
        #expect(abs(row.midX - title.midX) < 4, "the button row is not centred under the title: \(row) vs \(title)")
    }
}
#endif
