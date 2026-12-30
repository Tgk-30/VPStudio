import Foundation
import SwiftUI
import Testing
@testable import VPStudio

#if os(visionOS)
@Suite("Debrid Cloud View Coverage")
struct DebridCloudViewCoverageTests {
    @Test
    @MainActor
    func renderShowsNoCloudAccountsStateWhenRowsAreEmpty() throws {
        let database = try DatabaseManager(inMemoryNamed: "debrid-cloud-view-empty-\(UUID().uuidString)")
        let appState = AppState(database: database, secretStore: TestSecretStore())
        let view = DebridCloudView(
            initialRows: [],
            initialFailures: [],
            initialIsLoading: false,
            initialSurfaceError: nil,
            disablesAutomaticTasks: true
        )

        SwiftUIViewDiagnosticHost.render(view.environment(appState), width: 760, height: 900)
    }

    @Test
    @MainActor
    func renderShowsRowsAndNeedsAttentionBanner() throws {
        let database = try DatabaseManager(inMemoryNamed: "debrid-cloud-view-rows-\(UUID().uuidString)")
        let appState = AppState(database: database, secretStore: TestSecretStore())
        let now = Date(timeIntervalSince1970: 1_767_300_000)
        let configuredRows = [
            DebridCloudPolicy.accountRow(
                config: DebridConfig(
                    id: "realdebrid-config",
                    serviceType: .realDebrid,
                    apiTokenRef: "token-real",
                    isActive: true,
                    priority: 0,
                    createdAt: now,
                    updatedAt: now
                ),
                account: DebridAccountInfo(
                    username: "premium-user",
                    email: "premium@example.com",
                    premiumExpiry: now.addingTimeInterval(14 * 24 * 60 * 60),
                    isPremium: true
                ),
                now: now
            ),
            DebridCloudPolicy.accountRow(
                config: DebridConfig(
                    id: "pm-config",
                    serviceType: .premiumize,
                    apiTokenRef: "token-premiumize",
                    isActive: true,
                    priority: 1,
                    createdAt: now,
                    updatedAt: now
                ),
                account: DebridAccountInfo(
                    username: "free-user",
                    email: nil,
                    premiumExpiry: nil,
                    isPremium: false
                ),
                now: now
            )
        ]

        let view = DebridCloudView(
            initialRows: configuredRows,
            initialFailures: ["Premiumize: invalid token format"],
            initialIsLoading: false,
            initialSurfaceError: .unknown("Cloud status check returned a warning"),
            disablesAutomaticTasks: true
        )
        SwiftUIViewDiagnosticHost.render(view.environment(appState), width: 760, height: 900)
    }

    @Test
    @MainActor
    func renderShowsRefreshingStateBeforeRowsOrFailuresAppear() throws {
        let database = try DatabaseManager(inMemoryNamed: "debrid-cloud-view-loading-\(UUID().uuidString)")
        let appState = AppState(database: database, secretStore: TestSecretStore())
        let view = DebridCloudView(
            initialRows: [],
            initialFailures: [],
            initialIsLoading: true,
            initialSurfaceError: nil,
            disablesAutomaticTasks: true
        )

        SwiftUIViewDiagnosticHost.render(view.environment(appState), width: 760, height: 900)
    }
}
#endif
