import Foundation
import Security
import SwiftUI
import Testing
@testable import VPStudio

@Suite("Secret storage recovery", .serialized)
@MainActor
struct SecretStorageRecoveryTests {
    typealias Install = SecretStorageFailureTests.Install

    @Test func theViewerIsToldAndTryAgainBringsTheAccountsBack() async throws {
        let install = try await Install()
        install.keychain.refuse(errSecInteractionNotAllowed)
        let state = install.launch()
        await state.bootstrap()
        #expect(state.secretStorageWarning == SecretStoreError.storageFailureMessage)
        #expect(await state.debridManager.availableServices().isEmpty)

        await state.retrySecretStorage()
        #expect(state.secretStorageWarning != nil, "the warning went away while the keychain still refuses")

        install.keychain.refuse(nil)
        await state.retrySecretStorage()
        #expect(state.secretStorageWarning == nil)
        #expect(await state.debridManager.availableServices() == [.torBox])
        #expect(try await state.settingsManager.getTMDBApiKey() == "synthetic-key")
        #expect(!state.setupRecommendationNeeded && !state.isShowingSetup)
        #expect(install.keychain.values(service: SecretStorageFailureTests.service) == install.secrets)
    }

    /// The other direction: an install that opens as always shows nothing new.
    @Test func anOrdinaryLaunchOpensWithItsSecretsUnchanged() async throws {
        let install = try await Install()
        let before = try await install.rows()
        let state = install.launch()
        await state.bootstrap()
        #expect(state.secretStorageWarning == nil)
        #expect(!state.setupRecommendationNeeded && !state.isShowingSetup)
        #expect(await state.debridManager.availableServices() == [.torBox])
        #expect(try await install.rows() == before)
        #expect(install.keychain.values(service: SecretStorageFailureTests.service) == install.secrets)
    }

    @Test func aSavedKeyThatCouldNotBeReadIsNotClearedByAnEmptyField() async throws {
        let install = try await Install()
        let settings = install.launch().settingsManager
        install.keychain.refuse(errSecInteractionNotAllowed)
        let saved = await SetupWizardPersistencePolicy.savedMetadataKeys(in: settings)
        #expect(saved.tmdb == nil && saved.unread.contains(SettingsKeys.tmdbApiKey))
        install.keychain.refuse(nil)
        guard case .save(let plan) = SetupWizardPersistencePolicy.metadataSavePlan(
            omdbApiKey: "typed", tmdbApiKey: "", selectedAIProvider: .none, aiApiKey: "") else {
            Issue.record("one typed key was refused")
            return
        }
        try await SetupWizardPersistencePolicy.saveMetadataKeys(plan, unread: saved.unread, to: settings)
        #expect(try await settings.getTMDBApiKey() == "synthetic-key")
        #expect(try await settings.getMetadataApiKey() == "typed")
        // A field the viewer saw filled and emptied still clears its key.
        try await SetupWizardPersistencePolicy.saveMetadataKeys(plan, unread: [], to: settings)
        #expect(try await settings.getTMDBApiKey() == nil)
    }

    @Test func aFailedSaveIsSaidInPlainWords() {
        let shown = IndexerLogSanitizer.displayMessage(for: SecretStoreError.unexpectedStatus(errSecInteractionNotAllowed, operation: "add"))
        #expect(shown == SecretStoreError.storageFailureMessage)
        #expect(IndexerLogSanitizer.displayMessage(for: SecretStoreError.invalidSecretData).contains("invalid"))
    }

    #if os(visionOS)
    @Test func theNoticeSaysWhatIsWrongAndOffersTryAgain() {
        let text = SwiftUIViewDiagnosticHost.accessibleText(
            SecretStorageNotice(message: SecretStoreError.storageFailureMessage, isRetrying: false, isActive: true, onRetry: {}),
            width: 900, height: 200)
        #expect(text.contains { $0.contains("Saved sign-ins can’t be read") })
        #expect(text.contains { $0.contains("Try Again") })
    }
    #endif
}
