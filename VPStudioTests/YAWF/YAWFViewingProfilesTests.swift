import Foundation
import Testing
#if canImport(UIKit)
import SwiftUI
import UIKit
#endif
@testable import VPStudio

@Suite("YAWF viewing profiles")
struct YAWFViewingProfilesTests {
    @Test func deletesOnlyTheConfirmedInactiveProfileAndPreservesTheViewer() async throws {
        let server = ProfileServer()
        let (client, db) = try await server.client()
        try await db.saveWatchHistory(.init(id: "local", mediaId: "on-device", title: "Local",
            progress: 41, duration: 70, watchedAt: Date(), isCompleted: false))
        let snapshot = try await client.viewingProfiles()
        let access = try await client.catalogAccess()
        let target = try #require(snapshot.profiles.first { $0.id == "evening" })
        #expect(snapshot.canDelete(target))
        let confirmed = try await client.deleteViewingProfile(target, from: snapshot)
        #expect(confirmed.current == snapshot.current)
        #expect(confirmed.authority == snapshot.authority)
        #expect(confirmed.profiles == snapshot.profiles.filter { $0.id != target.id })
        #expect(server.deletedTargets == ["evening"])
        #expect(server.paths.suffix(3) == ["/y/api/auth/session", "/y/api/account/profiles/evening", "/y/api/auth/session"])
        #expect(server.switchBodies.isEmpty && server.nameWrites.isEmpty)
        #expect(!server.paths.contains("/y/api/auth/login"))
        let _: YAWFViewingHistory.Payload = try await access.read(.viewingHistory)
        #expect(try await db.fetchWatchHistory().map(\.progress) == [41])
    }

    @Test func ownersLimitAnotherProfileButNeverTheOneInUse() async throws {
        let server = ProfileServer(defect: "owner")
        let (client, _) = try await server.client()
        let snapshot = try await client.viewingProfiles()
        let evening = try #require(snapshot.profiles.first { $0.id == "evening" })
        #expect(snapshot.canSetViewingLimit(on: evening))
        #expect(!snapshot.canSetViewingLimit(on: snapshot.current))

        let limited = try await client.setViewingProfileLimit(evening, limit: "PG-13", from: snapshot)
        let updated = try #require(limited.profiles.first { $0.id == "evening" })
        #expect(updated.isKid && updated.maturityMax == "PG-13")
        #expect(YAWFViewingProfiles.limitDescription(updated) == "Kids · rated PG-13 and below")
        #expect(limited.current == snapshot.current)

        let kid = try #require(limited.profiles.first { $0.id == "kid" })
        let cleared = try await client.setViewingProfileLimit(kid, limit: nil, from: limited)
        #expect(cleared.profiles.first { $0.id == "kid" }?.requiresRestrictedSession == false)
        let writes = server.maturityBodies
        #expect(writes.count == 2)
        #expect(writes.first?["isKid"] as? Bool == true && writes.first?["maturityMax"] as? String == "PG-13")
        #expect(writes.last?["isKid"] as? Bool == false && writes.last?["maturityMax"] is NSNull)
        await #expect(throws: YAWFViewingProfilesError.denied) {
            _ = try await client.setViewingProfileLimit(snapshot.current, limit: "G", from: cleared)
        }

        let member = ProfileServer()
        let (memberClient, _) = try await member.client()
        let memberView = try await memberClient.viewingProfiles()
        let other = try #require(memberView.profiles.first { $0.id == "evening" })
        #expect(!memberView.canSetViewingLimit(on: other))
    }

    @Test(arguments: ["default", "current", "restricted", "legacyDefault"])
    func protectedOrUnknownProfileCannotSendADelete(_ defect: String) async throws {
        let server = ProfileServer(active: "evening", defect: defect)
        let (client, _) = try await server.client()
        let snapshot = try await client.viewingProfiles()
        let id = defect == "default" ? "default" : defect == "current" ? "evening" : "pin"
        let target = try #require(snapshot.profiles.first { $0.id == id })
        #expect(!snapshot.canDelete(target))
        let before = server.paths
        await #expect(throws: YAWFProfileDeletionError.protectedProfile) {
            try await client.deleteViewingProfile(target, from: snapshot)
        }
        #expect(server.paths == before && server.deletedTargets.isEmpty)
    }

    @Test(arguments: ["changedChoice", "changedViewer"])
    func staleConfirmationCannotDelete(_ defect: String) async throws {
        let server = ProfileServer(defect: defect)
        let (client, _) = try await server.client()
        let snapshot = try await client.viewingProfiles()
        let target = try #require(snapshot.profiles.first { $0.id == "evening" })
        await #expect(throws: YAWFViewingProfilesError.changed) {
            try await client.deleteViewingProfile(target, from: snapshot)
        }
        #expect(server.deletedTargets.isEmpty)
    }

    @Test(arguments: ["expiredDelete", "deniedDelete", "badDeleteAcknowledgement", "stillPresent", "wrongRemoved"])
    func rejectedOrAmbiguousDeleteNeverReportsSuccessOrReplays(_ defect: String) async throws {
        let server = ProfileServer(defect: defect)
        let (client, _) = try await server.client()
        let snapshot = try await client.viewingProfiles()
        let target = try #require(snapshot.profiles.first { $0.id == "evening" })
        if defect == "expiredDelete" {
            await #expect(throws: YAWFCatalogError.sessionExpired) {
                try await client.deleteViewingProfile(target, from: snapshot)
            }
        } else {
            await #expect(throws: defect == "deniedDelete" ? YAWFProfileDeletionError.denied : .unconfirmed) {
                try await client.deleteViewingProfile(target, from: snapshot)
            }
        }
        #expect(server.deletedTargets == ["evening"])
        #expect(server.switchBodies.isEmpty && !server.paths.contains("/y/api/auth/login"))
    }

    @Test func createsAndRenamesAViewerWithoutChangingTheSessionOrLocalHistory() async throws {
        let server = ProfileServer()
        let (client, db) = try await server.client()
        try await db.saveWatchHistory(.init(id: "local", mediaId: "on-device", title: "Local",
            progress: 41, duration: 70, watchedAt: Date(), isCompleted: false))
        let original = try await client.viewingProfiles()
        let existingAccess = try await client.catalogAccess()
        let added = try await client.editViewingProfileName(.create, name: " Weekend Viewer ", from: original)
        let new = try #require(added.profiles.first { $0.displayName == "Weekend Viewer" })
        #expect(added.current == original.current)
        #expect(added.authority == original.authority)
        let renamed = try await client.editViewingProfileName(.rename(new), name: "Family Movie Night", from: added)
        #expect(renamed.profiles.contains(new.named("Family Movie Night")))
        #expect(renamed.current == original.current)
        let activeRenamed = try await client.editViewingProfileName(.rename(renamed.current), name: "Daytime Viewer", from: renamed)
        #expect(activeRenamed.current == original.current.named("Daytime Viewer"))
        #expect(activeRenamed.authority == original.authority)
        let _: YAWFViewingHistory.Payload = try await existingAccess.read(.viewingHistory)
        #expect(try await db.fetchWatchHistory().map(\.progress) == [41])
        #expect(server.nameWrites == [["displayName": "Weekend Viewer"], ["displayName": "Family Movie Night"],
                                     ["displayName": "Daytime Viewer"]])
        #expect(server.switchBodies.isEmpty && !server.paths.contains("/y/api/auth/login"))
    }

    @Test(arguments: ["", "\n", "A\nB", String(repeating: "x", count: 101), String(repeating: "🎬", count: 51)])
    func invalidNameNeverSendsAWrite(_ name: String) async throws {
        let server = ProfileServer()
        let (client, _) = try await server.client()
        let original = try await client.viewingProfiles()
        await #expect(throws: YAWFProfileNameError.invalidName) {
            try await client.editViewingProfileName(.create, name: name, from: original)
        }
        #expect(server.nameWrites.isEmpty)
    }

    @Test(arguments: ["wrongNameReceipt", "wrongNameConfirmation", "expiredNameWrite"])
    func unverifiedOrExpiredWriteDoesNotReportSuccessOrReplay(_ defect: String) async throws {
        let server = ProfileServer(defect: defect)
        let (client, _) = try await server.client()
        let original = try await client.viewingProfiles()
        if defect == "expiredNameWrite" {
            await #expect(throws: YAWFCatalogError.sessionExpired) {
                try await client.editViewingProfileName(.create, name: "Weekend Viewer", from: original)
            }
        } else {
            await #expect(throws: YAWFProfileNameError.unconfirmed) {
                try await client.editViewingProfileName(.create, name: "Weekend Viewer", from: original)
            }
        }
        #expect(server.nameWrites == [["displayName": "Weekend Viewer"]])
        #expect(!server.paths.contains("/y/api/auth/login"))
    }

    @Test(arguments: ["restricted", "changedViewer", "capacity"])
    func restrictedOrStaleOrFullProfileListCannotCreate(_ defect: String) async throws {
        let server = ProfileServer(defect: defect)
        let (client, _) = try await server.client()
        let original = try await client.viewingProfiles()
        if defect == "changedViewer" {
            await #expect(throws: YAWFViewingProfilesError.changed) {
                try await client.editViewingProfileName(.create, name: "Weekend Viewer", from: original)
            }
        } else {
            await #expect(throws: defect == "restricted" ? YAWFProfileNameError.denied : .limitReached) {
                try await client.editViewingProfileName(.create, name: "Weekend Viewer", from: original)
            }
        }
        #expect(server.nameWrites.isEmpty)
    }

    @Test func switchKeepsTheSessionAndInvalidatesOldProfileCapabilities() async throws {
        let server = ProfileServer()
        let (client, db) = try await server.client()
        try await db.saveWatchHistory(.init(id: "local", mediaId: "on-device", title: "Local",
            progress: 51, duration: 70, watchedAt: Date(), isCompleted: false))
        let original = try await client.viewingProfiles()
        let access = try await client.catalogAccess()
        let history = try await client.viewingHistory()
        let target = try #require(original.profiles.first { $0.id == "evening" })
        let changed = try await client.switchViewingProfile(target, from: original, unlock: nil)
        #expect(changed.current == target)
        #expect(changed.selection(for: target) == .active)
        await #expect(throws: YAWFCatalogError.connectionChanged) {
            let _: YAWFViewingHistory.Payload = try await access.read(.viewingHistory)
        }
        let old = try #require(history.entries.first)
        await #expect(throws: YAWFCatalogError.connectionChanged) {
            try await client.historyResumeSources(entry: old, authority: history.authority)
        }
        let updated = try await client.viewingHistory()
        #expect(updated.identity.profileId == "evening")
        #expect(updated.entries.map(\.title) == ["Evening History"])
        #expect(try await db.fetchWatchHistory().map(\.progress) == [51])
        #expect(server.switchBodies == [["profileId": "evening"]])
        #expect(server.paths.filter { $0 == "/y/api/bootstrap" }.count == 1)
        #expect(!server.paths.contains("/y/api/auth/login"))
    }

    @Test(arguments: ["none", "wrong", "correct"])
    func pinIsSentOnlyWithTheExactProtectedDestination(_ mode: String) async throws {
        let server = ProfileServer()
        let (client, _) = try await server.client()
        let original = try await client.viewingProfiles()
        let target = try #require(original.profiles.first { $0.id == "pin" })
        #expect(original.selection(for: target) == .pin)
        if mode == "none" {
            await #expect(throws: YAWFViewingProfilesError.unlockRequired) {
                try await client.switchViewingProfile(target, from: original, unlock: nil)
            }
        } else if mode == "wrong" {
            await #expect(throws: YAWFViewingProfilesError.unlockRejected) {
                try await client.switchViewingProfile(target, from: original, unlock: "incorrect-test-only")
            }
            #expect(try await client.viewingProfiles().current.id == "default")
        } else {
            #expect(try await client.switchViewingProfile(target, from: original, unlock: "fixture-pin").current.id == "pin")
        }
        #expect(server.switchBodies.count == (mode == "none" ? 0 : 1))
        #expect(!server.paths.contains("/y/api/auth/login"))
    }

    @Test func protectedViewingCannotBeEnteredUntilSignInCanPreserveItsRestrictions() async throws {
        let server = ProfileServer()
        let (client, _) = try await server.client()
        let original = try await client.viewingProfiles()
        let count = server.paths.count
        for target in original.profiles where target.requiresRestrictedSession {
            #expect(original.selection(for: target) == .restrictedProfile)
            await #expect(throws: YAWFViewingProfilesError.unsupportedRestriction) {
                try await client.switchViewingProfile(target, from: original, unlock: nil)
            }
        }
        #expect(server.paths.count == count)
    }

    @Test func leavingAnExistingKidSessionUsesTheAccountPasswordNotTheSavedCredential() async throws {
        let server = ProfileServer(active: "kid")
        let (client, _) = try await server.client()
        let original = try await client.viewingProfiles()
        let open = try #require(original.profiles.first { $0.id == "evening" })
        let locked = try #require(original.profiles.first { $0.id == "pin" })
        #expect(original.selection(for: locked) == .incompatibleLocks)
        #expect(original.selection(for: open) == .accountPassword)
        await #expect(throws: YAWFViewingProfilesError.unlockRequired) {
            try await client.switchViewingProfile(open, from: original, unlock: nil)
        }
        #expect(try await client.switchViewingProfile(open, from: original, unlock: "fixture-account").current.id == "evening")
        #expect(server.switchBodies == [["profileId": "evening", "password": "fixture-account"]])
    }

    @Test(arguments: ["changedChoice", "changedViewer", "missingProfiles", "duplicate", "wrongReceipt", "wrongConfirmation"])
    func inconsistentProfileSnapshotsNeverBecomeAConfirmedSwitch(_ defect: String) async throws {
        let server = ProfileServer(defect: defect)
        let (client, _) = try await server.client()
        if defect == "missingProfiles" {
            await #expect(throws: YAWFViewingProfilesError.unavailable) { try await client.viewingProfiles() }
        } else if defect == "duplicate" {
            await #expect(throws: YAWFStreamError.invalidResponse) { try await client.viewingProfiles() }
        } else {
            let original = try await client.viewingProfiles()
            let target = try #require(original.profiles.first { $0.id == "evening" })
            let afterWrite = defect.hasPrefix("wrong")
            await #expect(throws: afterWrite ? YAWFViewingProfilesError.unconfirmed : .changed) {
                try await client.switchViewingProfile(target, from: original, unlock: nil)
            }
            #expect(server.switchBodies.count == (afterWrite ? 1 : 0))
        }
        #expect(!server.paths.contains("/y/api/auth/login"))
    }

    @MainActor @Test func profileControlsFollowVerifiedReadsAndNeverWriteALocalOverride() async throws {
        let server = ProfileServer()
        let (client, db) = try await server.client()
        let settings = SettingsManager(database: db, secretStore: TestSecretStore())
        let store = BrowsingExperienceStore()
        await store.load(settings, client: client)
        #expect(store.source == .shared(nil))
        #expect(server.paths.isEmpty)
        _ = try await client.viewingProfiles()
        #expect(store.source.mode == .simple)
        #expect(store.source.editable)
        let old = store.source
        await store.select(.advanced, from: old, settings: settings, client: client)
        #expect(!store.failed)
        #expect(store.source.mode == .advanced)
        #expect(server.modeWrites == [["simpleMode": false]])
        #expect(server.paths.filter { $0.hasSuffix("/session") }.count == 3)
        #expect(try await settings.getString(key: BrowsingExperienceStore.storageKey) == nil)
        await store.select(.advanced, from: old, settings: settings, client: client)
        #expect(server.modeWrites.count == 1)
        await client.clearSession()
        #expect(store.source == .shared(nil))
    }

    #if canImport(UIKit)
    @MainActor @Test func profileScopeAndReadOnlyStatesAreDistinct() async throws {
        guard let directory = ProcessInfo.processInfo.environment["VPSTUDIO_EXPERIENCE_OUTPUT"] else { return }
        for id in ["default", "kid", "legacy"] {
            let server = ProfileServer(active: id == "legacy" ? "default" : id, defect: id == "legacy" ? "noMode" : nil)
            let (client, _) = try await server.client()
            _ = try await client.viewingProfiles()
            let source = BrowsingExperienceStore.Source.shared(client.experienceFeed.current)
            #expect(source.editable == (id == "default"))
            let control = ExperiencePicker(source: source, busy: false, failed: false) { _ in
                Issue.record("A render cannot initiate a preference change")
            }
            let content = control.frame(width: 435).background(VPColor.abyss)
                .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, .accessibility5)
            let image = try #require(ImageRenderer(content: content).uiImage)
            try #require(image.pngData()).write(to: URL(fileURLWithPath: directory).appending(path: id + ".png"))
            #expect(server.modeWrites.isEmpty)
        }
    }
    #endif

    @Test func localeChangesOnlyTheChosenFieldAndChecksTheActiveViewer() async throws {
        let server = ProfileServer()
        let (client, db) = try await server.client()
        let original = try await client.loadCatalogLocale()
        #expect(original.viewer.id == "default")
        #expect(original.locale == .init(language: .english, region: .canada))
        let next = try await client.changeCatalogLocale(.language(.french), from: original)
        #expect(next.locale == .init(language: .french, region: .canada))
        let updated = try await client.changeCatalogLocale(.region(.france), from: next)
        #expect(updated.locale == .init(language: .french, region: .france))
        let restored = try await client.loadCatalogLocale()
        #expect(restored == updated)
        await #expect(throws: CatalogLocaleError.changed) {
            try await client.changeCatalogLocale(.language(.japanese), from: original)
        }
        #expect(server.localeWrites == [["key": "metadata_language", "value": "fr-FR"],
                                         ["key": "metadata_region", "value": "FR"]])
        #expect(server.modeWrites.isEmpty)
        #expect(try await db.getSetting(key: SettingsKeys.catalogLocale) == nil)
    }

    @Test func profileLocaleDoesNotTravelToAnotherViewerOrAGuest() async throws {
        for defect in ["switch", "guest", "kid", "restricted", "capped"] {
            let server = ProfileServer(active: ["kid", "capped"].contains(defect) ? defect : "default", defect: defect)
            let (client, db) = try await server.client()
            let original = try await client.loadCatalogLocale()
            switch defect {
            case "switch":
                let profiles = try await client.viewingProfiles()
                let viewer = try #require(profiles.profiles.first { $0.id == "evening" })
                _ = try await client.switchViewingProfile(viewer, from: profiles, unlock: nil)
            case "guest":
                try await db.setSetting(key: SettingsKeys.guestModeEnabled, value: "true")
            default: #expect(!original.canEdit)
            }
            await #expect(throws: (any Error).self) {
                try await client.changeCatalogLocale(.language(.japanese), from: original)
            }
            #expect(server.localeWrites.isEmpty)
        }
    }

    @Test func unknownLocaleOrMidReadProfileChangeDoesNotEnableAnEdit() async throws {
        for defect in ["unknownLocale", "changedViewer"] {
            let server = ProfileServer(defect: defect)
            let (client, _) = try await server.client()
            await #expect(throws: (any Error).self) { try await client.loadCatalogLocale() }
            #expect(server.localeWrites.isEmpty)
        }
    }

    @MainActor @Test func profileLanguageIsOptInAndLocalChoiceSurvivesUnlinking() async throws {
        let server = ProfileServer()
        let (client, db) = try await server.client()
        let settings = SettingsManager(database: db, secretStore: TestSecretStore())
        _ = try await client.viewingProfiles()
        let profile = try #require(client.experienceFeed.current)
        let store = NavigationLanguageStore()
        await store.restore(for: profile, settings: settings, client: client)
        await store.apply(.choose(.italian), from: store.display(for: profile), settings: settings, client: client)
        #expect(!server.paths.contains("/y/api/settings/profile"))
        await store.apply(.follow(true), from: store.display(for: profile), settings: settings, client: client)
        #expect(store.display(for: profile).language == .spanish)
        #expect(server.localeWrites.isEmpty)
        await store.apply(.choose(.french), from: store.display(for: profile), settings: settings, client: client)
        #expect(!store.failed && store.display(for: profile).language == .french)
        let next = NavigationLanguageStore()
        await next.restore(for: profile, settings: settings, client: client)
        #expect(next.display(for: profile).language == .french)
        #expect(next.display(for: nil).language == .italian)
        await next.apply(.follow(false), from: next.display(for: profile), settings: settings, client: client)
        #expect(next.display(for: profile).language == .italian)
        #expect(server.localeWrites == [["key": "interface_language", "value": "fr"]])
        #expect(server.modeWrites.isEmpty)
        let catalog = try await client.loadCatalogLocale()
        #expect(catalog.locale == .init(language: .english, region: .canada))
    }

    @MainActor @Test func oldLanguageChoiceCannotFollowTheNextViewer() async throws {
        let server = ProfileServer()
        let (client, db) = try await server.client()
        let settings = SettingsManager(database: db, secretStore: TestSecretStore())
        let profiles = try await client.viewingProfiles()
        let profile = try #require(client.experienceFeed.current)
        let store = NavigationLanguageStore()
        await store.restore(for: profile, settings: settings, client: client)
        await store.apply(.follow(true), from: store.display(for: profile), settings: settings, client: client)
        let old = store.display(for: profile)
        let target = try #require(profiles.profiles.first { $0.id == "evening" })
        _ = try await client.switchViewingProfile(target, from: profiles, unlock: nil)
        let current = try #require(client.experienceFeed.current)
        #expect(store.display(for: current).language == .system)
        await store.restore(for: current, settings: settings, client: client)
        await store.apply(.choose(.portuguese), from: old, settings: settings, client: client)
        await #expect(throws: CatalogLocaleError.changed) {
            try await client.changeProfileLanguage(.arabic, replacing: .spanish, for: profile)
        }
        #expect(server.localeWrites.isEmpty)
    }

    @Test func profileLanguageGuardsIdentityRestrictionsStaleValuesAndAcknowledgment() async throws {
        for defect in ["kid", "restricted", "guest", "outdated", "expiredLocale", "ignoredLocale", "viewerChangedAfterPUT"] {
            let server = ProfileServer(active: defect == "kid" ? "kid" : "default", defect: defect)
            let (client, db) = try await server.client()
            _ = try await client.viewingProfiles()
            let original = try #require(client.experienceFeed.current)
            if defect == "guest" { try await db.setSetting(key: SettingsKeys.guestModeEnabled, value: "1") }
            let previous: NavigationLanguage = defect == "outdated" ? .german : .spanish
            await #expect(throws: (any Error).self) {
                try await client.changeProfileLanguage(.arabic, replacing: previous, for: original)
            }
            let attempted = ["expiredLocale", "ignoredLocale", "viewerChangedAfterPUT"].contains(defect)
            #expect(server.localeWrites.count == (attempted ? 1 : 0))
            #expect(!server.paths.contains("/y/api/auth/login"))
        }
    }

    @Test func lostOrUnconfirmedProfileWritesAreNotReplayed() async throws {
        for defect in ["expiredLocale", "rejectedLocale", "ignoredLocale", "viewerChangedAfterPUT"] {
            let server = ProfileServer(defect: defect)
            let (client, _) = try await server.client()
            let original = try await client.loadCatalogLocale()
            await #expect(throws: (any Error).self) {
                try await client.changeCatalogLocale(.region(.japan), from: original)
            }
            #expect(server.localeWrites == [["key": "metadata_region", "value": "JP"]])
            #expect(!server.paths.contains("/y/api/auth/login"))
        }
    }

    @Test func missingOrConflictingModesDoNotBlockNormalProfileReads() async throws {
        for defect in ["noMode", "wrongMode"] {
            let server = ProfileServer(defect: defect)
            let (client, _) = try await server.client()
            let profiles = try await client.viewingProfiles()
            #expect(profiles.current.id == "default")
            #expect(client.experienceFeed.current == nil)
            #expect(server.modeWrites.isEmpty)
        }
    }

    @Test func lockedViewersCannotWriteAndAnOldChoiceCannotCrossASwitch() async throws {
        for active in ["kid", "capped", "default"] {
            let server = ProfileServer(active: active, defect: active == "default" ? "restricted" : nil)
            let (client, _) = try await server.client()
            _ = try await client.viewingProfiles()
            let mode = try #require(client.experienceFeed.current)
            #expect(!mode.canChange)
            await #expect(throws: YAWFViewingProfilesError.changed) {
                try await client.saveProfileExperience(simpleMode: !mode.simpleMode, from: mode)
            }
            #expect(server.modeWrites.isEmpty)
        }
        let server = ProfileServer()
        let (client, _) = try await server.client()
        let original = try await client.viewingProfiles()
        let mode = try #require(client.experienceFeed.current)
        let target = try #require(original.profiles.first { $0.id == "evening" })
        _ = try await client.switchViewingProfile(target, from: original, unlock: nil)
        #expect(client.experienceFeed.current?.viewer.id == "evening")
        #expect(client.experienceFeed.current?.simpleMode == false)
        await #expect(throws: YAWFViewingProfilesError.changed) {
            try await client.saveProfileExperience(simpleMode: false, from: mode)
        }
        #expect(server.modeWrites.isEmpty)
    }

    @Test func staleExpiredAndUnconfirmedExperienceChangesAreNeverReplayed() async throws {
        for defect in ["changedViewer", "rejectedMode", "ignoredMode", "expiredMode", "guest"] {
            let server = ProfileServer(defect: defect)
            let (client, db) = try await server.client()
            try await client.reloadProfileExperience()
            let current = try #require(client.experienceFeed.current)
            if defect == "guest" {
                let settings = SettingsManager(database: db, secretStore: TestSecretStore())
                try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: true)
            }
            await #expect(throws: (any Error).self) {
                try await client.saveProfileExperience(simpleMode: false, from: current)
            }
            #expect(client.experienceFeed.current == nil)
            #expect(server.modeWrites.count == (["changedViewer", "guest"].contains(defect) ? 0 : 1))
            #expect(!server.paths.contains("/y/api/auth/login"))
        }
    }
}

private final class ProfileServer: @unchecked Sendable {
    private let lock = NSLock()
    private let defect: String?
    private var active: String
    private var sessionReads = 0
    private var recordedModes: [[String: Bool]] = []
    private var simple = true
    private var localeFields = ["metadata_region": "CA", "interface_language": "es", "unrelated": "skip"]
    private var recordedLocaleChanges: [[String: String]] = []
    var localeWrites: [[String: String]] { lock.withLock { recordedLocaleChanges } }
    var modeWrites: [[String: Bool]] { lock.withLock { recordedModes } }
    private var recordedPaths: [String] = []
    private var recordedBodies: [[String: String]] = []
    private var recordedNameWrites: [[String: String]] = []
    private var recordedDeletes: [String] = []
    private var removedProfiles = Set<String>()
    private var names: [String: String] = [:]
    private var limits: [String: String?] = [:]
    private var recordedMaturity: [[String: Any]] = []
    var maturityBodies: [[String: Any]] { lock.withLock { recordedMaturity } }

    var paths: [String] { lock.withLock { recordedPaths } }
    var switchBodies: [[String: String]] { lock.withLock { recordedBodies } }
    var nameWrites: [[String: String]] { lock.withLock { recordedNameWrites } }
    var deletedTargets: [String] { lock.withLock { recordedDeletes } }

    init(active: String = "default", defect: String? = nil) {
        self.active = active
        self.defect = defect
    }

    func client() async throws -> (YAWFStreamClient, DatabaseManager) {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let settings = SettingsManager(database: db, secretStore: TestSecretStore())
        try await settings.setBool(key: SettingsKeys.yawfStreamEnabled, value: true)
        try await settings.setString(key: SettingsKeys.yawfStreamBaseURL, value: "https://profiles.example.test/y")
        return (YAWFStreamClient(settingsManager: settings, session: URLProtocolHarness.makeSession(handler: respond)), db)
    }

    private func respond(_ request: URLRequest) throws -> (HTTPURLResponse, Data) {
        try lock.withLock {
            let url = try #require(request.url)
            recordedPaths.append(url.path)
            var headers = ["Content-Type": "application/json"]
            var status = 200
            let reply: [String: Any]
            switch url.path {
            case "/y/api/bootstrap":
                headers["Set-Cookie"] = "ds_session=fixture-profile-session; Path=/y; Secure; HttpOnly"
                reply = ["session": [:], "csrfToken": "fixture-csrf", "setupRequired": false]
            case "/y/api/auth/session":
                #expect(request.value(forHTTPHeaderField: "Cookie") == "ds_session=fixture-profile-session")
                sessionReads += 1
                if defect == "changedViewer", sessionReads == 2 { active = "pin" }
                reply = session(profile: defect == "wrongConfirmation" && !recordedBodies.isEmpty ? "default" : active)
            case "/y/api/settings/profile":
                #expect(request.value(forHTTPHeaderField: "Cookie") == "ds_session=fixture-profile-session")
                if request.httpMethod == "PUT" {
                    #expect(request.value(forHTTPHeaderField: "x-csrf-token") == "fixture-csrf")
                    let body = try JSONDecoder().decode([String: String].self, from: bodyBytes(request))
                    recordedLocaleChanges.append(body)
                    let key = try #require(body["key"])
                    let value = try #require(body["value"])
                    if defect == "expiredLocale" { status = 401 }
                    if defect == "viewerChangedAfterPUT" { active = "evening" }
                    if status == 200 && defect != "ignoredLocale" && defect != "rejectedLocale" { localeFields[key] = value }
                    reply = ["ok": defect != "rejectedLocale"]
                } else {
                    #expect(request.httpMethod == "GET")
                    if defect == "unknownLocale" { localeFields["metadata_language"] = "unsupported" }
                    reply = ["settings": localeFields]
                }
            case "/y/api/history":
                reply = ["items": [[
                    "mediaId": "movie-tmdb-32", "lastWatched": "2026-11-20T03:25:00.175Z",
                    "progressSeconds": 18, "durationSeconds": 70, "completed": false,
                    "preview": ["title": active == "evening" ? "Evening History" : "Default History", "type": "movie"],
                ]]]
            case "/y/api/profiles/switch":
                #expect(request.httpMethod == "POST")
                #expect(request.value(forHTTPHeaderField: "Cookie") == "ds_session=fixture-profile-session")
                #expect(request.value(forHTTPHeaderField: "x-csrf-token") == "fixture-csrf")
                let body = try JSONDecoder().decode([String: String].self, from: bodyBytes(request))
                recordedBodies.append(body)
                if body["profileId"] == "pin" && body["password"] != "fixture-pin"
                    || active == "kid" && body["password"] != "fixture-account" {
                    status = 403
                    reply = ["error": "Unlock required"]
                } else {
                    active = try #require(body["profileId"])
                    reply = session(profile: defect == "wrongReceipt" ? "default" : active)
                }
            case "/y/api/account/profiles/evening" where request.httpMethod == "DELETE":
                #expect(request.value(forHTTPHeaderField: "Cookie") == "ds_session=fixture-profile-session")
                #expect(request.value(forHTTPHeaderField: "x-csrf-token") == "fixture-csrf")
                #expect(try bodyBytes(request).isEmpty)
                recordedDeletes.append(url.lastPathComponent)
                switch defect {
                case "expiredDelete":
                    status = 401
                    reply = ["error": "Session ended"]
                case "deniedDelete":
                    status = 403
                    reply = ["error": "Permission denied"]
                case "badDeleteAcknowledgement":
                    reply = ["ok": false]
                case "stillPresent":
                    reply = ["ok": true]
                case "wrongRemoved":
                    removedProfiles.formUnion(["evening", "pin"])
                    reply = ["ok": true]
                default:
                    removedProfiles.insert("evening")
                    reply = ["ok": true]
                }
            case let path where path.hasSuffix("/maturity"):
                #expect(request.httpMethod == "POST")
                #expect(request.value(forHTTPHeaderField: "x-csrf-token") == "fixture-csrf")
                let body = try #require(try JSONSerialization.jsonObject(with: bodyBytes(request)) as? [String: Any])
                recordedMaturity.append(body)
                let id = url.deletingLastPathComponent().lastPathComponent
                limits[id] = .some(body["maturityMax"] as? String)
                reply = ["ok": true]
            case "/y/api/account/profiles", "/y/api/account/profiles/created", "/y/api/account/profiles/default":
                #expect(request.value(forHTTPHeaderField: "Cookie") == "ds_session=fixture-profile-session")
                #expect(request.value(forHTTPHeaderField: "x-csrf-token") == "fixture-csrf")
                let bytes = bodyBytes(request)
                if let body = try? JSONDecoder().decode([String: Bool].self, from: bytes) {
                    #expect(request.httpMethod == "PATCH")
                    #expect(url.lastPathComponent == active)
                    #expect(body.count == 1)
                    let next = try #require(body["simpleMode"])
                    recordedModes.append(body)
                    if defect == "expiredMode" { status = 401 }
                    if defect != "ignoredMode" && defect != "rejectedMode" && status == 200 { simple = next }
                    reply = ["ok": defect != "rejectedMode"]
                    break
                }
                let body = try JSONDecoder().decode([String: String].self, from: bytes)
                let name = try #require(body["displayName"])
                recordedNameWrites.append(body)
                if defect == "expiredNameWrite" {
                    status = 401
                    reply = ["error": "Session ended"]
                } else if url.path == "/y/api/account/profiles" {
                    #expect(request.httpMethod == "POST")
                    if defect != "wrongNameConfirmation" { names["created"] = name }
                    reply = ["profile": ["id": defect == "wrongNameReceipt" ? "evening" : "created", "displayName": name,
                                         "isDefault": false]]
                } else {
                    #expect(request.httpMethod == "PATCH")
                    names[url.lastPathComponent] = name
                    reply = ["ok": true]
                }
            default:
                status = 404
                reply = ["error": "Unexpected path"]
            }
            return (try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)),
                    try JSONSerialization.data(withJSONObject: reply))
        }
    }

    private func session(profile: String) -> [String: Any] {
        func row(_ id: String) -> [String: Any] {
            let defaultLimit: String? = id == "kid" || id == "capped" ? "PG" : nil
            let limit = limits[id] ?? defaultLimit
            return ["id": id, "displayName": names[id] ?? id.capitalized,
             "isKid": limits[id] != nil ? limit != nil : id == "kid",
             "maturityMax": limit as Any? ?? NSNull(),
             "simpleMode": id == "default" && simple,
             "isDefault": defect == "legacyDefault" ? NSNull() as Any : id == "default",
             "hasPin": id == "pin" || (id == "evening" && defect == "changedChoice" && sessionReads > 1)]
        }
        var rows = ["default", "evening", "pin", "kid", "capped"].filter { !removedProfiles.contains($0) }.map(row)
        if names["created"] != nil { rows.append(row("created")) }
        if defect == "capacity" { rows += (1...7).map { row("viewer\($0)") } }
        if defect == "duplicate" { rows.append(row("evening")) }
        var identity = row(profile)
        identity["profileId"] = profile
        if defect == "noMode" { identity.removeValue(forKey: "simpleMode") }
        if defect == "wrongMode" { identity["simpleMode"] = false }
        identity["role"] = defect == "restricted" ? "restricted" : defect == "owner" ? "owner" : "member"
        identity["username"] = "fixture-user"
        identity["userId"] = "user-fixture"
        identity["sessionId"] = "session-fixture"
        var value: [String: Any] = ["session": identity]
        if defect != "missingProfiles" { value["profiles"] = ["activeProfileId": profile, "profiles": rows] }
        return value
    }

    private func bodyBytes(_ request: URLRequest) -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var bytes = [UInt8](repeating: 0, count: 1024)
        var data = Data()
        while true {
            let count = stream.read(&bytes, maxLength: bytes.count)
            guard count > 0 else { return data }
            data.append(contentsOf: bytes.prefix(count))
        }
    }
}
