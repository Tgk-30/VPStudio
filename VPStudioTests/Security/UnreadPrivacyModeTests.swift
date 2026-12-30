import Foundation
import os
import Security
import SwiftUI
import Testing
@testable import VPStudio

/// Launch, retry and the viewer's own choice while the saved privacy mode is not known. Every test has a network
/// state of its own that has read nothing, as the app has when it starts.
@Suite("Privacy mode before it is read", .serialized)
@MainActor
struct UnreadPrivacyModeTests {
    private static let back = "ALTER TABLE fixture_unreadable_settings RENAME TO app_settings"
    private static let line = "VPStudio couldn’t read your privacy mode, so internet connections stay off. It keeps trying."

    private static func state(_ database: DatabaseManager, in sandbox: ResetSandbox,
                              migrate: @escaping @Sendable () async throws -> Void = {},
                              afterRead: (@Sendable () async -> Void)? = nil) -> AppState {
        let state = IsolatedAppState.make(database: database, testHooks: .init(
            migrate: migrate, initializeDebrid: {}, bootstrapEnvironments: {}, fetchActiveEnvironment: { nil },
            fetchDebridConfigs: { [] }, availableDebridServices: { [] }, fetchMetadataApiKey: { nil },
            afterNetworkModeRead: afterRead))
        state.resetDependencies = sandbox.dependencies
        state.networkModeRetryDelay = .milliseconds(20)
        return state
    }

    private static func admitsNothing(_ network: NetworkModeState) -> Bool {
        NetworkCategory.allCases.allSatisfy { !NetworkModePolicy.allows($0, mode: network.mode, host: "api.example.com") }
    }

    /// Holds the first read that has its answer until it is let go; later reads pass.
    private final class HeldRead: Sendable {
        private let reached = AsyncStream<Void>.makeStream(), letGo = AsyncStream<Void>.makeStream()
        private let isFirst = OSAllocatedUnfairLock(initialState: true)

        func hold() async {
            guard isFirst.withLock({ first in defer { first = false }; return first }) else { return }
            reached.continuation.yield()
            for await _ in letGo.stream { return }
        }
        func untilReached() async { for await _ in reached.stream { return } }
        func release() { letGo.continuation.yield() }
    }

    /// The read began before the choice and ends after it.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func aChoiceMadeDuringASlowReadWins(theReadFails: Bool) async throws {
        let sandbox = try ResetSandbox()
        defer { sandbox.close() }
        let database = try await UnreadableChoiceTests.database()
        try await database.setSetting(key: SettingsKeys.networkMode, value: NetworkMode.standard.rawValue)
        let held = HeldRead()
        let state = Self.state(database, in: sandbox, afterRead: { await held.hold() })
        if theReadFails { try await database.writeInTransaction { try $0.execute(sql: UnreadableChoiceTests.away) } }
        let read = Task { await state.refreshNetworkMode() }
        await held.untilReached()
        if theReadFails { try await database.writeInTransaction { try $0.execute(sql: Self.back) } }
        try await state.chooseNetworkMode(.offline)
        held.release()
        await read.value
        #expect(state.network.known == .offline)
        #expect(state.networkModeNotice == nil)
    }

    /// The other order: the read ends first.
    @Test(.timeLimit(.minutes(1)))
    func aChoiceMadeAfterASlowReadHolds() async throws {
        let sandbox = try ResetSandbox()
        defer { sandbox.close() }
        let database = try await UnreadableChoiceTests.database()
        try await database.setSetting(key: SettingsKeys.networkMode, value: NetworkMode.fullLocal.rawValue)
        let held = HeldRead()
        let state = Self.state(database, in: sandbox, afterRead: { await held.hold() })
        let read = Task { await state.refreshNetworkMode() }
        await held.untilReached()
        held.release()
        await read.value
        #expect(state.network.known == .fullLocal)
        try await state.chooseNetworkMode(.offline)
        #expect(state.network.known == .offline)
        await state.refreshNetworkMode()
        #expect(state.network.known == .offline)
    }

    /// A choice that was not saved is no choice: the page says so, and what the read found holds.
    @Test(.timeLimit(.minutes(1)))
    func aChoiceThatCouldNotBeSavedDoesNotStopTheRead() async throws {
        let sandbox = try ResetSandbox()
        defer { sandbox.close() }
        let database = try await UnreadableChoiceTests.database()
        try await database.setSetting(key: SettingsKeys.networkMode, value: NetworkMode.fullLocal.rawValue)
        let held = HeldRead()
        let state = Self.state(database, in: sandbox, afterRead: { await held.hold() })
        let read = Task { await state.refreshNetworkMode() }
        await held.untilReached()
        try await database.writeInTransaction { try $0.execute(sql: UnreadableChoiceTests.away) }
        await #expect(throws: (any Error).self) { try await state.chooseNetworkMode(.offline) }
        #expect(state.network.known == nil && Self.admitsNothing(state.network))
        try await database.writeInTransaction { try $0.execute(sql: Self.back) }
        held.release()
        await read.value
        #expect(state.network.known == .fullLocal)
        #expect(state.networkModeNotice == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func aSlowReadDoesNotBringBackWhatAResetErased() async throws {
        let sandbox = try ResetSandbox()
        defer { sandbox.close() }
        let database = try await UnreadableChoiceTests.database()
        try await database.setSetting(key: SettingsKeys.networkMode, value: NetworkMode.offline.rawValue)
        let held = HeldRead()
        let state = Self.state(database, in: sandbox, afterRead: { await held.hold() })
        let read = Task { await state.refreshNetworkMode() }
        await held.untilReached()
        try await state.resetAllData()
        held.release()
        await read.value
        #expect(state.network.known == .standard)
    }

    @Test(.timeLimit(.minutes(1)))
    func aResetClearsTheLine() async throws {
        let sandbox = try ResetSandbox()
        defer { sandbox.close() }
        let database = try await UnreadableChoiceTests.database()
        let state = Self.state(database, in: sandbox)
        // The retry must not be what clears it.
        state.networkModeRetryDelay = .seconds(600)
        try await database.writeInTransaction { try $0.execute(sql: UnreadableChoiceTests.away) }
        await state.refreshNetworkMode()
        try #require(state.networkModeNotice == Self.line)
        try await database.writeInTransaction { try $0.execute(sql: Self.back) }
        try await state.resetAllData()
        #expect(state.networkModeNotice == nil)
        #expect(state.network.known == .standard)
    }

    /// A page that closes while it reads has not found out that the mode cannot be read.
    @Test(.timeLimit(.minutes(1)))
    func aReadWhosePageHasClosedSaysNothing() async throws {
        let sandbox = try ResetSandbox()
        defer { sandbox.close() }
        let database = try await UnreadableChoiceTests.database()
        try await database.writeInTransaction { try $0.execute(sql: UnreadableChoiceTests.away) }
        let state = Self.state(database, in: sandbox)
        state.networkModeRetryDelay = .seconds(600)
        let read = Task { await state.refreshNetworkMode() }
        read.cancel()
        await read.value
        #expect(state.networkModeNotice == nil)
        // Control: the same read with its page open says it.
        await state.refreshNetworkMode()
        #expect(state.networkModeNotice == Self.line)
    }

    @Test func aFirstLaunchHasNeverChosenAndIsStandard() async throws {
        let sandbox = try ResetSandbox()
        defer { sandbox.close() }
        // Nothing is migrated yet: there is no table to read the choice from.
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        let state = Self.state(database, in: sandbox) { try await database.migrate() }
        #expect(state.network.known == nil && Self.admitsNothing(state.network))
        await state.bootstrap()
        #expect(state.network.known == .standard)
        #expect(state.networkModeNotice == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func aLaunchThatCannotReadTheChoiceAdmitsNothingUntilARetryReadsIt() async throws {
        let sandbox = try ResetSandbox()
        defer { sandbox.close() }
        let database = try await UnreadableChoiceTests.database()
        try await database.setSetting(key: SettingsKeys.networkMode, value: NetworkMode.fullLocal.rawValue)
        try await database.writeInTransaction { try $0.execute(sql: UnreadableChoiceTests.away) }
        let state = Self.state(database, in: sandbox)
        await state.bootstrap()
        #expect(state.network.known == nil && Self.admitsNothing(state.network))
        #expect(state.networkModeNotice == Self.line)

        try await database.writeInTransaction { try $0.execute(sql: Self.back) }
        while state.networkModeNotice != nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(state.network.known == .fullLocal)
    }

    @Test func aStartThatFailsBeforeTheReadSaysSoToo() async throws {
        struct Failure: Error {}
        let sandbox = try ResetSandbox()
        defer { sandbox.close() }
        let state = Self.state(try DatabaseManager(inMemoryNamed: UUID().uuidString), in: sandbox) { throw Failure() }
        await state.bootstrap()
        #expect(Self.admitsNothing(state.network))
        #expect(state.networkModeNotice == Self.line)
    }

    @Test func anEmptyStandInDatabaseIsNotAViewerWhoNeverChose() async throws {
        let sandbox = try ResetSandbox()
        defer { sandbox.close() }
        let state = Self.state(try await UnreadableChoiceTests.database(), in: sandbox)
        state.databaseIsStandIn = true
        await state.refreshNetworkMode()
        #expect(state.network.known == nil && state.networkModeNotice == Self.line)
        // The viewer can still choose, and that choice holds when it is read back.
        try await state.chooseNetworkMode(.standard)
        #expect(state.networkModeNotice == nil)
        await state.refreshNetworkMode()
        #expect(state.network.known == .standard && state.networkModeNotice == nil)
    }

    /// The same by the road the app takes: its database cannot be opened, and an empty one takes its place.
    @Test func aDatabaseOutOfReachIsNotAViewerWhoNeverChose() async throws {
        let sandbox = try ResetSandbox()
        defer { sandbox.close() }
        // Nothing can be made below a file that is not a folder.
        let state = AppState(secretStore: TestSecretStore(), testHooks: .init(databasePath: "/dev/null/VPStudio/vpstudio.sqlite"))
        state.resetDependencies = sandbox.dependencies
        state.networkModeRetryDelay = .seconds(600)
        try await state.database.migrate()
        await state.refreshNetworkMode()
        #expect(state.databaseIsStandIn)
        #expect(state.network.known == nil && state.networkModeNotice == Self.line)
    }

    /// Several failed reads start one loop, and it slows down.
    @Test(.timeLimit(.minutes(1)))
    func theRetryIsOneLoopThatSlowsDown() async throws {
        let sandbox = try ResetSandbox()
        defer { sandbox.close() }
        let database = try await UnreadableChoiceTests.database()
        try await database.writeInTransaction { try $0.execute(sql: UnreadableChoiceTests.away) }
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let state = Self.state(database, in: sandbox, afterRead: { reads.withLock { $0 += 1 } })
        for _ in 0..<3 { await state.refreshNetworkMode() }
        try await Task.sleep(for: .seconds(1))
        // From 20 ms on, doubled: 5 more reads in a second, 7 in three seconds. Three loops make 15, an even one 50.
        let count = reads.withLock { $0 }
        #expect((4...11).contains(count), "\(count)")
        // Ends the loop, once the table is there to save the choice in.
        try await database.writeInTransaction { try $0.execute(sql: Self.back) }
        try await state.chooseNetworkMode(.standard)
    }

    @Test func theRetryNeverWaitsLongerThanAMinute() {
        var delay = Duration.seconds(5), waits = [delay]
        for _ in 0..<6 { delay = AppState.nextNetworkModeDelay(after: delay); waits.append(delay) }
        #expect(waits == [5, 10, 20, 40, 60, 60, 60].map { (seconds: Int) in Duration.seconds(seconds) })
    }

    /// Offline is the viewer's choice, "can't be read" is not. Settings, Home and a refused connection say which.
    @Test func anUnreadModeIsNotCalledOffline() async throws {
        let saved = NetworkModeState.shared.known
        defer { NetworkModeState.shared.known = saved }
        func words() async throws -> [String] {
            let home = DiscoverErrorPresentationPolicy.presentation(for: .unknown("fixture"))
            let session = URLSession(configuration: URLSessionConfiguration.ephemeral.gated(.metadata))
            defer { session.invalidateAndCancel() }
            let url = try #require(URL(string: "https://203.0.113.9/never"))
            let error = await #expect(throws: (any Error).self) { _ = try await session.data(from: url) }
            return [SettingsStatusFormatter.status(for: .privacy, snapshot: SettingsStatusSnapshot()).message,
                    try #require(DiscoverErrorPresentationPolicy.notice(for: NetworkModeState.shared.known)),
                    home.tagText + " " + home.headline + " " + home.message,
                    try #require(error).localizedDescription,
                    try #require(NetworkModeBlockedError().errorDescription)]
        }
        NetworkModeState.shared.known = nil
        #expect(NetworkModeState.shared.mode == .offline)
        for text in try await words() { #expect(text.contains("read") && !text.contains("Offline"), "\(text)") }
        // Control: the viewer chose it.
        NetworkModeState.shared.known = .offline
        for text in try await words() { #expect(text.contains("Offline") && !text.contains("read"), "\(text)") }
        #expect(DiscoverErrorPresentationPolicy.notice(for: .standard) == nil)
        #expect(DiscoverErrorPresentationPolicy.notice(for: .fullLocal) == nil)
    }

    /// Home, the player and the badges follow this. It is a notification of the whole process, so a test can say
    /// that it comes, not that it stays away.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func aChangeOfTheModeIsAnnounced(byTheViewer: Bool) async throws {
        let sandbox = try ResetSandbox()
        defer { sandbox.close() }
        let database = try await UnreadableChoiceTests.database()
        let state = Self.state(database, in: sandbox)
        if !byTheViewer { try await database.setSetting(key: SettingsKeys.networkMode, value: NetworkMode.fullLocal.rawValue) }
        let posts = OSAllocatedUnfairLock(initialState: 0)
        let token = NotificationCenter.default.addObserver(forName: .networkModeDidChange, object: nil, queue: nil) { _ in
            posts.withLock { $0 += 1 }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        if byTheViewer { try await state.chooseNetworkMode(.fullLocal) } else { await state.refreshNetworkMode() }
        #expect(state.network.known == .fullLocal)
        #expect(posts.withLock { $0 } >= 1)
    }

    /// "Cannot be read" becomes "Offline": the rules stay the same, what Home and Settings say does not.
    @Test(.timeLimit(.minutes(1)))
    func anOfflineModeThatIsReadAtLastIsAnnounced() async throws {
        let sandbox = try ResetSandbox()
        defer { sandbox.close() }
        let database = try await UnreadableChoiceTests.database()
        try await database.setSetting(key: SettingsKeys.networkMode, value: NetworkMode.offline.rawValue)
        let state = Self.state(database, in: sandbox)
        try #require(state.network.known == nil)
        let posts = OSAllocatedUnfairLock(initialState: 0)
        let token = NotificationCenter.default.addObserver(forName: .networkModeDidChange, object: nil, queue: nil) { _ in
            posts.withLock { $0 += 1 }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        await state.refreshNetworkMode()
        #expect(state.network.known == .offline)
        #expect(posts.withLock { $0 } >= 1)
    }

    @Test func aKeptRestrictionIsNamed() async throws {
        let sandbox = try ResetSandbox()
        defer { sandbox.close() }
        let database = try await UnreadableChoiceTests.database()
        let state = Self.state(database, in: sandbox)
        try await state.chooseNetworkMode(.fullLocal)
        try await database.writeInTransaction { try $0.execute(sql: UnreadableChoiceTests.away) }
        await state.refreshNetworkMode()
        #expect(state.network.known == .fullLocal)
        #expect(state.networkModeNotice == "VPStudio couldn’t read your privacy mode. It stays in Full Local and keeps trying.")
    }

    #if canImport(UIKit)
    /// Search's Assistant asks, in words, and leads to the page where a provider is chosen.
    @Test func theAssistantAsksWhichProvider() async throws {
        let workspace = SearchAssistantWorkspace(catalog: StubMetadataProvider()) { _ in throw AIError.providerChoiceUnreadable }
        workspace.submit("private")
        try await wait { !workspace.isWorking }
        try #require(workspace.state == .providerUnread)
        #expect(SearchAssistantOutcomeScroll.target(for: workspace.state))
        let live = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            SearchAssistantSheet(workspace: workspace, onClose: {}, onDetails: { _ in })
        }, width: 900, height: 1_400)
        defer { live.close() }
        func says(_ words: String) -> Bool { live.accessibleText().contains { $0.contains(words) } }
        try await wait { says("Which AI provider?") }
        #expect(says("Which AI provider?") && says("so nothing was sent") && says("Open AI Settings"), "\(live.accessibleText())")
    }

    private func mainWindow(_ state: AppState) -> SwiftUIViewDiagnosticHost.LiveHost {
        // A tab whose own pages do not say it.
        state.selectedTab = .settings
        return SwiftUIViewDiagnosticHost.LiveHost(
            ContentView(disablesAutomaticTasks: true).environment(state), width: 1_280, height: 800)
    }

    private func wait(_ seconds: Int = 30, until condition: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(seconds)
        while !condition(), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(50)) }
    }

    @Test(.timeLimit(.minutes(3)))
    func theMainWindowSaysItAndTryAgainReadsAgain() async throws {
        let sandbox = try ResetSandbox()
        defer { sandbox.close() }
        let database = try await UnreadableChoiceTests.database()
        let state = Self.state(database, in: sandbox)
        state.networkModeRetryDelay = .seconds(600)
        state.isBootstrapping = false
        try await database.writeInTransaction { try $0.execute(sql: UnreadableChoiceTests.away) }
        await state.refreshNetworkMode()
        try await database.writeInTransaction { try $0.execute(sql: Self.back) }
        let live = mainWindow(state)
        defer { live.close() }
        func says(_ words: String) -> Bool { live.accessibleText().contains { $0.contains(words) } }
        try await wait { says(Self.line) }
        #expect(says(Self.line) && says("Privacy mode can’t be read"), "\(live.accessibleText())")
        #expect(!says("sign-ins"))
        #expect(live.activate("Try Again"))
        try await wait { !says(Self.line) }
        #expect(!says(Self.line) && state.network.known == .standard)
    }

    /// The keychain refuses and the privacy mode cannot be read: one card, both facts, one button for both.
    @Test(.timeLimit(.minutes(3)))
    func oneCardAndOneButtonForThePrivacyModeAndTheSignIns() async throws {
        let sandbox = try ResetSandbox()
        defer { sandbox.close() }
        let install = try await SecretStorageFailureTests.Install()
        // A mode that this build does not know.
        try await install.database.setSetting(key: SettingsKeys.networkMode, value: "strictest")
        install.keychain.refuse(errSecInteractionNotAllowed)
        let state = install.launch()
        state.resetDependencies = sandbox.dependencies
        state.networkModeRetryDelay = .seconds(600)
        await state.bootstrap()
        try #require(state.secretStorageWarning != nil && state.networkModeNotice == Self.line)
        let live = mainWindow(state)
        defer { live.close() }
        func says(_ words: String) -> Bool { live.accessibleText().contains { $0.contains(words) } }
        try await wait { says("Saved sign-ins and privacy mode can’t be read") }
        #expect(says("Saved sign-ins and privacy mode can’t be read"), "\(live.accessibleText())")
        #expect(says(SecretStoreError.storageFailureMessage) && says(Self.line))
        let buttons = SwiftUIViewDiagnosticHost.elements(live.rootView).filter { $0.accessibilityLabel == "Try Again" }
        #expect(buttons.count == 1)

        try await install.database.setSetting(key: SettingsKeys.networkMode, value: NetworkMode.fullLocal.rawValue)
        install.keychain.refuse(nil)
        #expect(live.activate("Try Again"))
        try await wait { state.secretStorageWarning == nil && state.networkModeNotice == nil && !says("can’t be read") }
        #expect(state.secretStorageWarning == nil && state.networkModeNotice == nil)
        #expect(!says("can’t be read"), "\(live.accessibleText())")
        #expect(state.network.known == .fullLocal)
        #expect(await state.debridManager.availableServices() == [.torBox])
    }

    @Test(.timeLimit(.minutes(1)))
    func theAIPageSaysThatItCouldNotReadTheProvider() async throws {
        let sandbox = try ResetSandbox()
        defer { sandbox.close() }
        let database = try await UnreadableChoiceTests.database()
        let state = Self.state(database, in: sandbox)
        try await database.writeInTransaction { try $0.execute(sql: UnreadableChoiceTests.away) }
        let live = SwiftUIViewDiagnosticHost.LiveHost(
            NavigationStack { AISettingsView(modelFetcher: AIModelListFetcher { _, _ in [] }) }.environment(state),
            width: 900, height: 2_400)
        defer { live.close() }
        func shows() -> Bool { live.accessibleText().contains { $0.contains("so nothing was sent") } }
        let end = ContinuousClock.now + .seconds(20)
        while !shows(), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(50)) }
        #expect(shows(), "\(live.accessibleText())")
    }

    @Test func thePrivacyPageShowsTheLineAndMarksNoModeAsChosen() async throws {
        let sandbox = try ResetSandbox()
        defer { sandbox.close() }
        let database = try await UnreadableChoiceTests.database()
        try await database.writeInTransaction { try $0.execute(sql: UnreadableChoiceTests.away) }
        let state = Self.state(database, in: sandbox)
        await state.refreshNetworkMode()
        let live = SwiftUIViewDiagnosticHost.LiveHost(PrivacyModeSettingsView().environment(state), width: 900, height: 1_200)
        defer { live.close() }
        func chosen() -> [String] {
            SwiftUIViewDiagnosticHost.elements(live.rootView).filter { $0.accessibilityTraits.contains(.selected) }
                .compactMap { $0.accessibilityLabel }
        }
        try await Task.sleep(for: .milliseconds(300))
        #expect(live.accessibleText().contains { $0.contains("couldn’t read your privacy mode") })
        #expect(chosen().isEmpty, "\(chosen())")

        // Control: a mode that is known is marked, and the line goes.
        try await database.writeInTransaction { try $0.execute(sql: Self.back) }
        try await state.chooseNetworkMode(.offline)
        try await Task.sleep(for: .milliseconds(300))
        #expect(chosen().contains { $0.contains("Offline") }, "\(chosen())")
        // A press on the page is a choice: saved, in force, marked.
        let row = SwiftUIViewDiagnosticHost.elements(live.rootView).first { ($0.accessibilityLabel ?? "").contains("Full Local") }
        #expect(try #require(row).accessibilityActivate())
        try await wait { chosen().contains { $0.contains("Full Local") } }
        #expect(state.network.known == .fullLocal)
        #expect(try await database.getSetting(key: SettingsKeys.networkMode) == NetworkMode.fullLocal.rawValue)
        #expect(!live.accessibleText().contains { $0.contains("couldn’t read your privacy mode") })
    }
    #endif
}
