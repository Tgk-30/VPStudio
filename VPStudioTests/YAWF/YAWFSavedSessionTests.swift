import Foundation
import GRDB
import SwiftUI
import Testing
@testable import VPStudio

/// The session the server issued survives a relaunch. The app sends the stored
/// password by itself in one state only: a readable record for this server and
/// account that says "no second factor", and then once. Otherwise a read stops
/// and asks. An ended session leaves the keychain. A server stand-in on a recording loader; nothing leaves the Mac.
@Suite("YAWF saved session")
struct YAWFSavedSessionTests {
    private let wire = SessionWire()
    private let secrets = FaultySecretStore()
    private static let savedKey = SecretKey.setting(SettingsKeys.yawfStreamSavedSession)

    /// A fresh client over the same settings and keychain: a relaunch.
    private func relaunch(_ settings: SettingsManager) -> YAWFStreamClient {
        YAWFStreamClient(settingsManager: settings, session: URLProtocolHarness.makeSession(handler: wire.respond))
    }

    private func makeSettings() async throws -> (SettingsManager, DatabaseManager) {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        return (SettingsManager(database: database, secretStore: secrets), database)
    }

    private func signedIn(twoFactor: Bool, server: String = SessionWire.server) async throws -> (SettingsManager, DatabaseManager) {
        wire.twoFactor = twoFactor
        let (settings, database) = try await makeSettings()
        try await relaunch(settings).saveConnection(wire.draft(server: server), intent: .signIn(code: twoFactor ? "012345" : nil))
        wire.reset()
        return (settings, database)
    }

    private func identity(_ client: YAWFStreamClient) async throws -> String {
        try await client.catalogAccess().read(.catalogIdentity, as: Identity.self).session.username
    }

    private var logins: Int { wire.requests.filter { $0.endpoint == "login" || $0.password }.count }

    /// The read stops, no password goes out for it, and the page knows that it
    /// has to ask and whether for a code.
    private func expectAsked(_ client: YAWFStreamClient, code: Bool) async {
        let before = logins
        await #expect(throws: YAWFCatalogError.sessionExpired) { _ = try await identity(client) }
        #expect(logins == before, "this read sent no password")
        let need = await client.signInNeed()
        #expect(need.mustAsk && need.needsCode == code)
    }

    @Test(arguments: [true, false])
    func aRelaunchWithALiveSessionSendsNoSignIn(twoFactor: Bool) async throws {
        let (settings, database) = try await signedIn(twoFactor: twoFactor)
        #expect(try await identity(relaunch(settings)) == "viewer")
        #expect(wire.requests.map(\.endpoint) == ["bootstrap", "session"], "no login request at all")
        #expect(wire.requests.allSatisfy { $0.cookie == "ds_session=live" })

        // Kept in the keychain only: the database holds a reference, not the session.
        let secret = try #require(await secrets.values[Self.savedKey])
        #expect(secret.contains("live"))
        let row = try await database.getSetting(key: SettingsKeys.yawfStreamSavedSession)
        #expect(row?.contains("live") == false)
        #expect(!secret.contains("fixture password"), "the password is not copied into the session")
    }

    @Test func anEndedSessionOnATwoFactorAccountAsksAndThePressSignsIn() async throws {
        let (settings, _) = try await signedIn(twoFactor: true)
        wire.endSessions()
        let client = relaunch(settings)
        await expectAsked(client, code: true)
        await expectAsked(client, code: true)
        #expect(wire.requests.map(\.endpoint) == ["bootstrap", "bootstrap"])
        #expect(wire.requests.map(\.cookie) == ["ds_session=live", nil], "the ended cookie is not sent twice")

        try await client.signInAgain(code: "012345")
        #expect(wire.requests.filter { $0.endpoint == "login" }.map(\.code) == ["012345"])
        #expect(try await identity(client) == "viewer")
        wire.reset()
        #expect(try await identity(relaunch(settings)) == "viewer")
        #expect(wire.requests.map(\.endpoint) == ["bootstrap", "session"], "the new session was kept")
    }

    /// The one state that allows it: the record says "no second factor".
    @Test func anAccountWithoutASecondFactorIsSignedInAgainOnce() async throws {
        let (settings, _) = try await signedIn(twoFactor: false)
        wire.endSessions()
        #expect(try await identity(relaunch(settings)) == "viewer")
        #expect(wire.requests.map(\.endpoint) == ["bootstrap", "login", "session"])
        wire.reset()
        #expect(try await identity(relaunch(settings)) == "viewer")
        #expect(wire.requests.map(\.endpoint) == ["bootstrap", "session"])
        // It succeeded, so the next ended session is taken up the same way.
        wire.endSessions()
        #expect(try await identity(relaunch(settings)) == "viewer")
        #expect(logins == 1)
    }

    /// Two-factor was switched on elsewhere, or the server refuses for another
    /// reason, or the answer is lost: one attempt, then only the viewer.
    @Test(arguments: [Refusal.twoFactorTurnedOn, .wrongPassword, .tooMany, .unavailable, .lostReply])
    func aSignInByTheAppThatFailsIsTheLastOne(refusal: Refusal) async throws {
        let (settings, _) = try await signedIn(twoFactor: false)
        wire.endSessions()
        if refusal == .twoFactorTurnedOn { wire.twoFactor = true } else { wire.refusal = refusal }
        let client = relaunch(settings)
        await #expect(throws: (any Error).self) { _ = try await identity(client) }
        #expect(logins == 1)
        let code = refusal == .twoFactorTurnedOn
        await expectAsked(client, code: code)
        await expectAsked(relaunch(settings), code: code)
        #expect(logins == 1, "never a second one")

        wire.refusal = nil
        try await client.signInAgain(code: code ? "012345" : nil)
        #expect(logins == 2)
        #expect(try await identity(client) == "viewer")
    }

    /// The record that forbids a second attempt is written first. Without it
    /// there is no first attempt either.
    @Test func withoutARecordOfTheAttemptThereIsNoAttempt() async throws {
        let (settings, _) = try await signedIn(twoFactor: false)
        wire.endSessions()
        await secrets.refuse(writes: true)
        await expectAsked(relaunch(settings), code: false)
        await expectAsked(relaunch(settings), code: false)
        #expect(logins == 0)
    }

    @Test func aRecordThatMakesNoSenseIsNoPermission() async throws {
        let (settings, _) = try await signedIn(twoFactor: false)
        try await settings.setString(key: SettingsKeys.yawfStreamSavedSession, value: "{\"cookies\":1}")
        await expectAsked(relaunch(settings), code: false)
        #expect(wire.requests.map(\.endpoint) == ["bootstrap"])
        #expect(wire.requests.map(\.cookie) == [nil])
    }

    /// The first launch with this version, or after a connection was saved
    /// without signing in: there is no record at all.
    @Test(arguments: [true, false])
    func withoutAnyRecordAReadAsksInsteadOfTryingThePassword(twoFactor: Bool) async throws {
        wire.twoFactor = twoFactor
        let (settings, _) = try await makeSettings()
        try await settings.saveYAWFConnection(wire.draft())
        let client = relaunch(settings)
        await expectAsked(client, code: false)
        await #expect(throws: YAWFStreamError.signInRequired(needsCode: false)) {
            _ = try await client.search(imdbID: "tt0000001", type: .movie, season: nil, episode: nil, title: nil, year: nil)
        }
        #expect(wire.requests.map(\.endpoint) == ["bootstrap", "bootstrap"])
        guard twoFactor else { return }
        // The press without a code is refused once; the app remembers why.
        await #expect(throws: YAWFStreamError.twoFactorCodeRequired) { try await client.signInAgain(code: nil) }
        wire.reset()
        await expectAsked(client, code: true)
        await expectAsked(relaunch(settings), code: true)
    }

    @Test func aWrongCodeIsRefusedAndTheCodeIsAskedAgain() async throws {
        let (settings, _) = try await signedIn(twoFactor: true)
        wire.endSessions()
        let client = relaunch(settings)
        await expectAsked(client, code: true)
        await #expect(throws: YAWFStreamError.invalidTwoFactorCode) { try await client.signInAgain(code: "999999") }
        wire.reset()
        await expectAsked(client, code: true)
        try await client.signInAgain(code: "012345")
        #expect(try await identity(client) == "viewer")
    }

    /// Turning the connection off signs out: the cookie goes, the mark that
    /// this account uses a code stays, and turning it on again sends nothing.
    @Test(arguments: [true, false])
    func turningOffRemovesTheCookieAndTurningOnAgainSendsNoSignIn(relaunched: Bool) async throws {
        let (settings, _) = try await signedIn(twoFactor: true)
        var client = relaunch(settings)
        #expect(try await identity(client) == "viewer")
        try await client.saveConnection(wire.draft(isEnabled: false), intent: .settingsOnly)
        #expect(await secrets.values[Self.savedKey]?.contains("live") == false)
        if relaunched { client = relaunch(settings) }
        try await client.saveConnection(wire.draft(), intent: .settingsOnly)
        wire.reset()
        await expectAsked(client, code: true)
        #expect(wire.requests.map(\.endpoint) == ["bootstrap"], "the empty question and nothing else")
        await expectAsked(relaunch(settings), code: true)
        #expect(wire.requests.allSatisfy { $0.cookie == nil })
    }

    /// A save that changes nothing costs neither the session nor a sign-in.
    @Test(arguments: [true, false])
    func savingTheSameConnectionKeepsTheSession(readFirst: Bool) async throws {
        let (settings, _) = try await signedIn(twoFactor: true)
        let client = relaunch(settings)
        if readFirst { #expect(try await identity(client) == "viewer") }
        try await client.saveConnection(wire.draft(), intent: .settingsOnly)
        #expect(try await identity(client) == "viewer")
        #expect(try await identity(relaunch(settings)) == "viewer")
        #expect(logins == 0)
    }

    @Test func savingAnotherAccountDropsTheSessionAndAsks() async throws {
        let (settings, _) = try await signedIn(twoFactor: true)
        let client = relaunch(settings)
        try await client.saveConnection(wire.draft(username: "someone else"), intent: .settingsOnly)
        #expect(await secrets.values[Self.savedKey] == nil)
        await expectAsked(client, code: false)
        #expect(wire.requests.allSatisfy { $0.cookie == nil })
    }

    /// The mark that this account uses a code outlives the session. That every
    /// call ends it is `YAWFEndedSessionTests`.
    @Test func aSessionTheServerEndsDuringTheLaunchIsNotSentAfterAQuit() async throws {
        let (settings, _) = try await signedIn(twoFactor: true)
        let client = relaunch(settings)
        #expect(try await identity(client) == "viewer")
        wire.endSessions()
        await #expect(throws: YAWFCatalogError.sessionExpired) { _ = try await identity(client) }
        #expect(wire.requests.map(\.endpoint) == ["session"])
        #expect(await secrets.values[Self.savedKey]?.contains("live") == false)
        wire.reset()
        await expectAsked(relaunch(settings), code: true)
        #expect(wire.requests.map(\.cookie) == [nil])
    }

    /// An address saved by an earlier version that the HTTP rule now refuses.
    private func savedWithRefusedAddress(_ address: String) async throws -> (SettingsManager, DatabaseManager) {
        let (settings, database) = try await signedIn(twoFactor: false)
        try await settings.setString(key: SettingsKeys.yawfStreamBaseURL, value: address)
        try await settings.setBool(key: SettingsKeys.yawfStreamAllowInsecureHTTP, value: true)
        let configuration = YAWFStreamConfiguration(isEnabled: true, serverURL: try #require(URL(string: address)),
            username: "viewer", password: "fixture password", allowsInsecureHTTP: true)
        #expect(await YAWFSavedSession.replace(with: YAWFSavedSession(configuration: configuration,
            cookies: [.init(name: "ds_session", value: "live", expires: nil)], usesSecondFactor: false), in: settings))
        return (settings, database)
    }

    /// Turning off works whatever is in the address field, signs out on this
    /// device and leaves the saved address alone.
    @Test(arguments: ["http://nas.lan/yawf", "http://nas.internal/yawf", "http://100.64.0.1:8787/yawf",
                      "http://yawf.example.test/yawf"], [nil, "http://[nas", "nas"])
    func aConnectionWithARefusedAddressCanBeTurnedOff(saved: String, typed: String?) async throws {
        let (settings, _) = try await savedWithRefusedAddress(saved)
        func form(isEnabled: Bool, signsIn: Bool) throws -> (connection: YAWFStreamConnectionDraft, refusedAddress: (any Error)?) {
            try YAWFStreamSettingsPolicy.draft(isEnabled: isEnabled, signsIn: signsIn, serverURL: typed ?? saved,
                username: "viewer", password: "fixture password", allowsInsecureHTTP: true)
        }
        let client = relaunch(settings)
        let off = try form(isEnabled: false, signsIn: false)
        #expect(off.refusedAddress != nil, "the page says why the address was left as it was")
        try await client.saveConnection(off.connection, intent: .settingsOnly)

        #expect(try await !settings.getBool(key: SettingsKeys.yawfStreamEnabled))
        #expect(try await settings.getString(key: SettingsKeys.yawfStreamBaseURL) == saved)
        #expect(await secrets.values[Self.savedKey] == nil)
        #expect(wire.requests.isEmpty)
        // Turning it on, and signing in, still need an address that can be used.
        #expect(throws: YAWFStreamError.self) { _ = try form(isEnabled: true, signsIn: false) }
        #expect(throws: YAWFStreamError.self) { _ = try form(isEnabled: false, signsIn: true) }
    }

    /// The same for a caller that hands over the refused address itself, and
    /// for removing the connection by emptying the address.
    @Test(arguments: [true, false])
    func aRefusedAddressDoesNotStandInTheWayOfRemovingTheConnection(emptied: Bool) async throws {
        let saved = "http://nas.lan/yawf"
        let (settings, _) = try await savedWithRefusedAddress(saved)
        let draft = YAWFStreamConnectionDraft(isEnabled: false, serverURL: emptied ? nil : URL(string: saved),
            username: "viewer", password: nil, allowsInsecureHTTP: true)
        try await relaunch(settings).saveConnection(draft, intent: .settingsOnly)
        #expect(try await !settings.getBool(key: SettingsKeys.yawfStreamEnabled))
        #expect(try await settings.getString(key: SettingsKeys.yawfStreamBaseURL) == (emptied ? nil : saved))
        #expect(try await settings.getString(key: SettingsKeys.yawfStreamPassword) == nil)
        #expect(await secrets.values[Self.savedKey] == nil)
        #expect(wire.requests.isEmpty)
    }

    #if os(visionOS)
    /// The page itself: the switch is off, Save is pressed.
    @MainActor @Test func thePageTurnsOffAConnectionWithARefusedAddress() async throws {
        let (settings, database) = try await savedWithRefusedAddress("http://nas.lan/yawf")
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            YAWFStreamSettingsView(initialEnabled: false, initialServerURL: "http://nas.lan/yawf", initialUsername: "viewer",
                initialPassword: "fixture password", initialAllowsInsecureHTTP: true, disablesAutomaticTasks: true)
        }.environment(IsolatedAppState.make(database: database, secretStore: secrets)), width: 1_280, height: 2_400)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) {
            host.activate("Save Without Signing In")
        }, "no Save: \(host.accessibleText())")
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) {
            host.accessibleText().contains { $0.contains("YAWF Stream is disabled") && $0.contains("needs HTTPS") }
        }, "\(host.accessibleText())")
        #expect(try await !settings.getBool(key: SettingsKeys.yawfStreamEnabled))
        #expect(await secrets.values[Self.savedKey] == nil)
    }
    #endif

    /// Save with the connection turned off, when the keychain refuses to change
    /// the item: Save says so and changes nothing.
    @Test func savingWithTheConnectionOffSaysWhenTheSessionCannotBeRemoved() async throws {
        let (settings, _) = try await signedIn(twoFactor: true)
        let client = relaunch(settings)
        #expect(try await identity(client) == "viewer")
        await secrets.refuse(writes: true)
        await #expect(throws: YAWFStreamError.savedSessionNotRemoved) {
            try await client.saveConnection(wire.draft(isEnabled: false), intent: .settingsOnly)
        }
        #expect(try await YAWFStreamConfiguration.load(from: settings).isEnabled)
        #expect(await client.signInNeed().sessionNotRemoved)

        await secrets.refuse(writes: false)
        try await client.saveConnection(wire.draft(isEnabled: false), intent: .settingsOnly)
        #expect(await secrets.values[Self.savedKey]?.contains("live") == false)
        #expect(await !client.signInNeed().sessionNotRemoved)
    }

    /// Nothing failed before the 401: the removal it asks for is the first one.
    /// The viewer is told, and the cookie left behind is never sent again.
    @Test func anEndedSessionThatCannotBeRemovedIsToldAndNotUsed() async throws {
        let (settings, _) = try await signedIn(twoFactor: true)
        let client = relaunch(settings)
        #expect(try await identity(client) == "viewer")
        await secrets.refuse(writes: true)
        #expect(await !client.signInNeed().sessionNotRemoved)
        #expect(try await !settings.getBool(key: SettingsKeys.yawfStreamSavedSessionEnded))

        wire.endSessions()
        await #expect(throws: YAWFCatalogError.sessionExpired) { _ = try await identity(client) }
        #expect(await client.signInNeed().sessionNotRemoved)
        #expect(try await settings.getBool(key: SettingsKeys.yawfStreamSavedSessionEnded))
        #expect(await secrets.values[Self.savedKey]?.contains("live") == true, "the fixture still holds the cookie")
        wire.reset()
        await expectAsked(client, code: true)
        await expectAsked(relaunch(settings), code: true)
        #expect(wire.requests.map(\.cookie) == [nil, nil])

        await secrets.refuse(writes: false)
        try await client.signInAgain(code: "012345")
        #expect(await !client.signInNeed().sessionNotRemoved)
        #expect(try await identity(relaunch(settings)) == "viewer")
    }

    /// Settings in a file, whose database can be made to refuse every change.
    private func withRefusableDatabase(
        _ body: (_ settings: SettingsManager, _ refuses: (Bool) async throws -> Void) async throws -> Void
    ) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("session.sqlite").path
        let database = try DatabaseManager(path: path)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: secrets)
        try await relaunch(settings).saveConnection(wire.draft(), intent: .signIn(code: nil))
        wire.reset()
        let queue = try DatabaseQueue(path: path)
        try await body(settings) { refuses in
            try await queue.write { db in
                for change in ["INSERT", "UPDATE", "DELETE"] {
                    try db.execute(sql: refuses
                        ? "CREATE TRIGGER refuse_\(change) BEFORE \(change) ON app_settings BEGIN SELECT RAISE(ABORT, 'fixture'); END"
                        : "DROP TRIGGER refuse_\(change)")
                }
            }
        }
    }

    /// The database alone refuses while the server ends the session. The
    /// keychain takes the change, so the next launch knows: no cookie, no password.
    @Test func aDatabaseThatRefusesAloneDoesNotKeepAnEndedSession() async throws {
        try await withRefusableDatabase { settings, refuses in
            let client = relaunch(settings)
            #expect(try await identity(client) == "viewer")
            try await refuses(true)
            wire.endSessions()
            await #expect(throws: YAWFCatalogError.sessionExpired) { _ = try await identity(client) }
            #expect(await secrets.values[Self.savedKey]?.contains("live") == false)
            #expect(await !client.signInNeed().sessionNotRemoved)

            try await refuses(false)
            wire.reset()
            await expectAsked(relaunch(settings), code: false)
            #expect(wire.requests.map(\.endpoint) == ["bootstrap"] && wire.requests.map(\.cookie) == [nil])
            #expect(logins == 0)
        }
    }

    /// The same database when a launch finds the session quietly expired: the
    /// one sign-in the rule allows, also when it fails, and none after it.
    @Test func aDatabaseThatRefusesAloneStillAllowsOneSignInOnly() async throws {
        try await withRefusableDatabase { settings, refuses in
            try await refuses(true)
            wire.endSessions()
            wire.refusal = .wrongPassword
            await #expect(throws: (any Error).self) { _ = try await identity(relaunch(settings)) }
            #expect(logins == 1)
            await expectAsked(relaunch(settings), code: false)
            try await refuses(false)
            await expectAsked(relaunch(settings), code: false)
            #expect(logins == 1)
        }
    }

    /// Neither the keychain nor the settings take the change. For this launch
    /// the app itself remembers. A relaunch could send the cookie once more:
    /// a stated limit, not checked here.
    @Test func whenNothingCanBeWrittenThisLaunchStillDoesNotUseTheEndedSession() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("session.sqlite").path
        let database = try DatabaseManager(path: path)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: secrets)
        try await relaunch(settings).saveConnection(wire.draft(), intent: .signIn(code: nil))
        let client = relaunch(settings)
        #expect(try await identity(client) == "viewer")

        await secrets.refuse(writes: true)
        let queue = try DatabaseQueue(path: path)
        try await queue.write { db in
            try db.execute(sql: """
                CREATE TRIGGER reject_ended BEFORE INSERT ON app_settings
                WHEN NEW.key = '\(SettingsKeys.yawfStreamSavedSessionEnded)'
                BEGIN SELECT RAISE(ABORT, 'fixture rejection'); END
                """)
        }
        wire.endSessions()
        await #expect(throws: YAWFCatalogError.sessionExpired) { _ = try await identity(client) }
        #expect(try await !settings.getBool(key: SettingsKeys.yawfStreamSavedSessionEnded), "this write was refused too")
        #expect(await client.signInNeed().sessionNotRemoved)
        wire.reset()
        await expectAsked(client, code: false)
        #expect(wire.requests.map(\.cookie) == [nil])
    }

    @Test func aKeychainThatCannotBeReadIsAnErrorAndSendsNothing() async throws {
        let (settings, _) = try await signedIn(twoFactor: true)
        let client = relaunch(settings)
        await secrets.refuse(reads: true)
        await #expect(throws: YAWFStreamError.savedSessionUnreadable) { _ = try await identity(client) }
        #expect(wire.requests.isEmpty)
        await secrets.refuse(reads: false)
        #expect(try await identity(client) == "viewer")
        #expect(!wire.requests.contains { $0.endpoint == "login" })
    }

    @Test func plainHTTPOutsideTheAllowedAddressesSendsNeitherPasswordNorCookie() async throws {
        // On the local network the switch works as before, also after a relaunch.
        let (local, _) = try await signedIn(twoFactor: false, server: "http://192.168.1.20:8787/yawf")
        #expect(try await identity(relaunch(local)) == "viewer")

        // An address saved by an earlier version gets neither cookie nor password.
        wire.reset()
        let (settings, _) = try await makeSettings()
        try await settings.setString(key: SettingsKeys.yawfStreamBaseURL, value: "http://yawf.example.test/yawf")
        try await settings.setString(key: SettingsKeys.yawfStreamUsername, value: "viewer")
        try await settings.setString(key: SettingsKeys.yawfStreamPassword, value: "fixture password")
        try await settings.setBool(key: SettingsKeys.yawfStreamAllowInsecureHTTP, value: true)
        try await settings.setBool(key: SettingsKeys.yawfStreamEnabled, value: true)
        let client = relaunch(settings)
        for address in ["http://yawf.example.test/yawf", "http://203.0.113.9:8787/yawf",
                        "http://127.0.0.1.example.com/yawf", "http://134744072/yawf",
                        // Private, but the system would refuse these over HTTP.
                        "http://100.64.0.1:8787/yawf", "http://nas.lan/yawf", "http://nas.home.arpa/yawf",
                        "http://nas.internal/yawf"] {
            try await settings.setString(key: SettingsKeys.yawfStreamBaseURL, value: address)
            // Even with a session and a permission kept for exactly this address.
            let configuration = YAWFStreamConfiguration(isEnabled: true, serverURL: try #require(URL(string: address)),
                username: "viewer", password: "fixture password", allowsInsecureHTTP: true)
            let kept = try #require(YAWFSavedSession(configuration: configuration,
                cookies: [.init(name: "ds_session", value: "live", expires: nil)], usesSecondFactor: false))
            #expect(await YAWFSavedSession.replace(with: kept, in: settings))
            await #expect(throws: YAWFStreamError.insecureHTTPLocalOnly) { _ = try await identity(client) }
            await #expect(throws: YAWFStreamError.insecureHTTPLocalOnly) { try await client.signInAgain(code: nil) }
            await #expect(throws: YAWFStreamError.insecureHTTPLocalOnly) {
                try await client.saveConnection(wire.draft(server: address), intent: .signIn(code: nil))
            }
        }
        #expect(wire.requests.isEmpty)
    }

    /// Reads go on while the code is being checked. One that looked for a
    /// session beside it would clear the cookies just received.
    @Test func aReadDuringTheSignInIsRefusedAndSendsNothing() async throws {
        let (settings, _) = try await signedIn(twoFactor: true)
        wire.endSessions()
        let client = relaunch(settings)
        await expectAsked(client, code: true)
        wire.reset()
        wire.holdLogin(true)
        defer { wire.holdLogin(false) }
        let signIn = Task { try await client.signInAgain(code: "012345") }
        let deadline = ContinuousClock.now + .seconds(30)
        while !wire.requests.contains(where: { $0.endpoint == "login" }), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(wire.requests.map(\.endpoint) == ["bootstrap", "login"])
        await #expect(throws: YAWFCatalogError.connectionChanged) { _ = try await identity(client) }
        #expect(wire.requests.map(\.endpoint) == ["bootstrap", "login"], "the read sent nothing")
        wire.holdLogin(false)
        try await signIn.value
        #expect(try await identity(client) == "viewer")
        wire.reset()
        #expect(try await identity(relaunch(settings)) == "viewer")
        #expect(wire.requests.map(\.endpoint) == ["bootstrap", "session"], "the new session is the one that was kept")
    }

    @Test func aServerThatFailsAtLaunchDoesNotCostTheSession() async throws {
        let (settings, _) = try await signedIn(twoFactor: true)
        let client = relaunch(settings)
        wire.fails = true
        await #expect(throws: YAWFStreamError.self) { _ = try await identity(client) }
        wire.fails = false
        #expect(try await identity(client) == "viewer")
        #expect(try await identity(relaunch(settings)) == "viewer")
        #expect(!wire.requests.contains { $0.endpoint == "login" })
    }

    /// Two-factor switched off: signing in without a code says so, and the app
    /// stops asking for one.
    @Test func signingInWithoutACodeStopsAskingForOne() async throws {
        let (settings, _) = try await signedIn(twoFactor: true)
        wire.twoFactor = false
        try await relaunch(settings).saveConnection(wire.draft(), intent: .signIn(code: nil))
        wire.endSessions()
        #expect(try await identity(relaunch(settings)) == "viewer")
        #expect(wire.requests.map(\.endpoint) == ["bootstrap", "login", "session"])
    }

    /// Switched on in the app: the kept record says so from then on.
    @Test func turningTwoFactorOnIsRemembered() async throws {
        let (settings, _) = try await signedIn(twoFactor: false)
        let client = relaunch(settings)
        try await client.confirmTwoFactor(code: "012345")
        wire.twoFactor = true
        wire.endSessions()
        await expectAsked(relaunch(settings), code: true)
        #expect(logins == 0)
    }

    @Test func aSavedSessionIsNotUsedForAnotherAccountOrServerAndNeverPrints() throws {
        let configuration = try wire.draft().configuration()
        let saved = try #require(YAWFSavedSession(configuration: configuration,
            cookies: [.init(name: "ds_session", value: "live", expires: nil)], usesSecondFactor: true))
        #expect(saved.belongs(to: configuration))
        #expect(try !saved.belongs(to: wire.draft(username: "someone else").configuration()))
        #expect(try !saved.belongs(to: wire.draft(server: "https://other.example.test/yawf").configuration()))
        #expect(!"\(saved) \(saved.cookies)".contains("live") && !String(reflecting: saved).contains("live"))
    }

    enum Refusal: Sendable { case twoFactorTurnedOn, wrongPassword, tooMany, unavailable, lostReply }

    fileprivate struct Identity: Decodable {
        struct User: Decodable { let username: String }
        let session: User
    }
}

/// A keychain that can refuse the saved session, and only that item.
private actor FaultySecretStore: SecretStore {
    private(set) var values: [String: String] = [:]
    private var refusesReads = false
    private var refusesWrites = false
    private let item = SecretKey.setting(SettingsKeys.yawfStreamSavedSession)

    func refuse(reads: Bool? = nil, writes: Bool? = nil) {
        refusesReads = reads ?? refusesReads
        refusesWrites = writes ?? refusesWrites
    }

    func setSecret(_ secret: String, for key: String) throws {
        if refusesWrites, key == item { throw SecretStoreError.unexpectedStatus(-25308, operation: "write") }
        values[key] = secret
    }

    func getSecret(for key: String) throws -> String? {
        if refusesReads, key == item { throw SecretStoreError.unexpectedStatus(-25308, operation: "read") }
        return values[key]
    }

    func deleteSecret(for key: String) throws {
        if refusesWrites, key == item { throw SecretStoreError.unexpectedStatus(-25308, operation: "delete") }
        values[key] = nil
    }

    func deleteAllSecrets() { values = [:] }
}

private final class SessionWire: @unchecked Sendable {
    struct Request { let endpoint: String; let cookie: String?; let code: String?; let password: Bool }
    static let server = "https://yawf.example.test/yawf"
    private let lock = NSLock()
    private var ledger: [Request] = []
    private var alive = true
    private var holdsLogin = false
    var twoFactor = false
    var fails = false
    var refusal: YAWFSavedSessionTests.Refusal?

    var requests: [Request] { lock.withLock { ledger } }
    func reset() { lock.withLock { ledger = [] } }
    func endSessions() { lock.withLock { alive = false; ledger = [] } }

    /// Keeps the login's answer back, for a minute at most.
    func holdLogin(_ held: Bool) { lock.withLock { holdsLogin = held } }

    func draft(isEnabled: Bool = true, username: String = "viewer",
               server: String = SessionWire.server) -> YAWFStreamConnectionDraft {
        .init(isEnabled: isEnabled, serverURL: URL(string: server),
              username: username, password: "fixture password", allowsInsecureHTTP: server.hasPrefix("http:"))
    }

    func respond(_ request: URLRequest) throws -> (HTTPURLResponse, Data) {
        let url = try #require(request.url)
        try #require(["yawf.example.test", "192.168.1.20"].contains(url.host))
        let endpoint = url.lastPathComponent
        let cookie = request.value(forHTTPHeaderField: "Cookie")
        struct Login: Decodable { let username: String; let password: String; let totpCode: String? }
        let login: Login? = endpoint == "login" ? try JSONDecoder().decode(Login.self, from: body(of: request)) : nil
        lock.withLock {
            ledger.append(.init(endpoint: endpoint, cookie: cookie, code: login?.totpCode,
                                password: login?.password == "fixture password"))
        }
        if endpoint == "login" {
            let deadline = Date().addingTimeInterval(60)
            while lock.withLock({ holdsLogin }), Date() < deadline { Thread.sleep(forTimeInterval: 0.005) }
        }
        let live = lock.withLock { alive } && cookie == "ds_session=live"
        var headers = ["Content-Type": "application/json"]
        var status = 200
        let text: String
        switch endpoint {
        case _ where fails:
            status = 503
            text = "{}"
        case "bootstrap":
            text = live ? #"{"setupRequired":false,"session":{},"csrfToken":"token"}"# : #"{"setupRequired":false}"#
        case "confirm":
            text = #"{"ok":true,"enabled":true}"#
        case "login" where refusal == .lostReply:
            throw URLError(.networkConnectionLost)
        case "login" where refusal != nil:
            status = refusal == .wrongPassword ? 401 : refusal == .tooMany ? 429 : 503
            text = #"{"error":"Refused."}"#
        case "login":
            if twoFactor && login?.totpCode != "012345" {
                status = 401
                text = login?.totpCode == nil ? #"{"error":"Two-factor code required."}"# : #"{"error":"Invalid two-factor code."}"#
            } else {
                lock.withLock { alive = true }
                headers["Set-Cookie"] = "ds_session=live; Path=/; HttpOnly; Max-Age=86400" + (url.scheme == "https" ? "; Secure" : "")
                text = #"{"csrfToken":"token"}"#
            }
        case "session":
            guard live else {
                status = 401
                text = #"{"error":"Session ended."}"#
                break
            }
            text = #"{"session":{"username":"viewer","displayName":"Viewer","profileId":"profile","role":"owner","userId":"user","sessionId":"session"}}"#
        default:
            status = 404
            text = "{}"
        }
        return (try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)),
                Data(text.utf8))
    }

    private func body(of request: URLRequest) throws -> Data {
        if let body = request.httpBody { return body }
        let stream = try #require(request.httpBodyStream)
        stream.open()
        defer { stream.close() }
        var data = Data()
        var bytes = [UInt8](repeating: 0, count: 1_024)
        while true {
            let count = stream.read(&bytes, maxLength: bytes.count)
            if count < 0 { throw stream.streamError ?? URLError(.cannotDecodeRawData) }
            if count == 0 { break }
            data.append(contentsOf: bytes.prefix(count))
        }
        return data
    }
}
