import Foundation
import os
import Testing
@testable import VPStudio

/// The server answers 401 to a request that carried the session: whichever
/// call that was, the session leaves the keychain, the record says "ask", and
/// neither the cookie nor the password goes out again by itself.
/// A server stand-in on a recording loader; nothing leaves the Mac.
@Suite("YAWF ended session")
struct YAWFEndedSessionTests {
    private let wire = HouseholdWire()
    private let secrets = PausingSecretStore()

    private func relaunch(_ settings: SettingsManager) -> YAWFStreamClient {
        YAWFStreamClient(settingsManager: settings, session: URLProtocolHarness.makeSession(handler: wire.respond))
    }

    /// Signed in on an account without a second factor: the one kind the app
    /// could sign in again by itself, so a missing "ask" would show.
    private func signedIn(code: String? = nil) async throws -> SettingsManager {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: secrets)
        try await relaunch(settings).saveConnection(wire.draft, intent: .signIn(code: code))
        if code == nil { try await expectKept(settings) }
        wire.reset()
        return settings
    }

    private func record(_ settings: SettingsManager) async throws -> YAWFSavedSession {
        try #require(try await YAWFSavedSession.load(from: settings, for: wire.draft.configuration()))
    }

    private func expectKept(_ settings: SettingsManager) async throws {
        let kept = try await record(settings)
        #expect(kept.cookies.map(\.value) == [HouseholdWire.live] && kept.allowsSilentSignIn)
    }

    /// The plainest read there is: who is signed in.
    private func read(_ client: YAWFStreamClient) async throws -> String {
        struct Identity: Decodable {
            struct User: Decodable { let username: String }
            let session: User
        }
        return try await client.catalogAccess().read(.catalogIdentity, as: Identity.self).session.username
    }

    private func expectOver(_ settings: SettingsManager, in client: YAWFStreamClient) async throws {
        let secret = try #require(try await secrets.getSecret(for: SecretKey.setting(SettingsKeys.yawfStreamSavedSession)))
        #expect(![HouseholdWire.live, HouseholdWire.next, HouseholdWire.second].contains(where: secret.contains))
        let kept = try await record(settings)
        #expect(kept.cookies.isEmpty && kept.mustAsk)
        wire.reset()
        for reader in [client, relaunch(settings)] {
            await #expect(throws: YAWFCatalogError.sessionExpired) { _ = try await read(reader) }
            #expect(await reader.signInNeed().mustAsk)
        }
        #expect(wire.requests.map(\.endpoint) == ["GET bootstrap", "GET bootstrap"], "no password for either")
        #expect(wire.requests.allSatisfy { $0.cookie == nil })
    }

    @Test(arguments: Call.allCases, [HouseholdWire.SetCookie.nothing, .another])
    func whateverTheCallTheSessionIsOver(call: Call, reply: HouseholdWire.SetCookie) async throws {
        let settings = try await signedIn()
        let client = relaunch(settings)
        let attempt = try await call.prepared(client)
        wire.refuse(call.request, after: call.earlier, setCookie: reply)
        await expectFailure(attempt)
        #expect(wire.refused == [call.request], "the stand-in refused the request this row is about")
        try await expectOver(settings, in: client)
    }

    /// The server also takes the cookie back in the same answer.
    @Test(arguments: [Call.history, .overview, .catalog, .translation])
    func aCookieTakenBackWithTheRefusalChangesNothing(call: Call) async throws {
        let settings = try await signedIn()
        let client = relaunch(settings)
        let attempt = try await call.prepared(client)
        wire.refuse(call.request, setCookie: .emptied)
        await expectFailure(attempt)
        #expect(wire.refused == [call.request])
        try await expectOver(settings, in: client)
    }

    /// The very first request of a launch is the one that carries the kept cookie.
    @Test func aRefusalOfTheKeptCookieItselfEndsItToo() async throws {
        let settings = try await signedIn()
        let client = relaunch(settings)
        wire.refuse("GET bootstrap", setCookie: .another)
        await #expect(throws: YAWFCatalogError.sessionExpired) { _ = try await read(client) }
        #expect(wire.refused == ["GET bootstrap"])
        try await expectOver(settings, in: client)
    }

    // MARK: Two replies at once

    private func relaunchHolding(_ settings: SettingsManager) -> YAWFStreamClient {
        YAWFStreamClient(settingsManager: settings, session: HeldAnswerProtocol.makeSession(wire))
    }

    /// The session with this cookie is the one in memory and in the keychain,
    /// and the app may still take it up by itself.
    private func expectInUse(_ cookie: String, _ settings: SettingsManager, in client: YAWFStreamClient) async throws {
        let kept = try await record(settings)
        #expect(kept.cookies.map(\.value) == [cookie] && kept.allowsSilentSignIn)
        #expect(await !client.signInNeed().mustAsk)
        wire.reset()
        #expect(try await read(client) == "viewer")
        #expect(wire.requests.map(\.endpoint) == ["GET auth/session"], "nothing had to be opened again")
        #expect(try await read(relaunch(settings)) == "viewer")
        #expect(wire.requests.map(\.endpoint) == ["GET auth/session", "GET bootstrap", "GET auth/session"])
        #expect(wire.requests.allSatisfy { $0.cookie == "ds_session=\(cookie)" })
    }

    /// 200, then 401, sent under the same session. The 200 refreshes the
    /// cookie; the 401 still ends the session, though its cookie is no longer
    /// the one held.
    @Test(arguments: [Call.accounts, .subtitleSearch])
    func aRefreshedCookieDoesNotSaveAnEndedSession(refused: Call) async throws {
        let settings = try await signedIn()
        let client = relaunchHolding(settings)
        #expect(try await read(client) == "viewer")
        let attempt = try await refused.prepared(client)
        wire.refresh("GET history")
        wire.hold(["GET history", refused.request])
        defer { wire.releaseAll() }
        let first = Task { _ = try await client.viewingHistory() }
        try #require(await arrives("GET history"))
        wire.refuse(refused.request, setCookie: .nothing)
        let second = Task { await expectFailure(attempt) }
        try #require(await arrives(refused.request))

        wire.release("GET history")
        _ = await first.result
        #expect(wire.refreshed == ["GET history"])
        wire.release(refused.request)
        await second.value
        #expect(wire.refused == [refused.request])
        try await expectOver(settings, in: client)
    }

    /// 401, then 200: the late answer belongs to the session that is over, so
    /// its new cookie does not bring anything back. Both kinds of page. A page
    /// that is no subtitle page clears the memory once more at the next read;
    /// there the answer comes after that read, or the test would not notice.
    @Test(arguments: [(Call.accounts, true), (.subtitleSearch, false), (.translation, false)])
    func aLateAnswerBringsNoCookieBack(refused: Call, afterTheNextRead: Bool) async throws {
        let settings = try await signedIn()
        let client = relaunchHolding(settings)
        let attempt = try await refused.prepared(client)
        wire.refresh("GET history")
        wire.hold(["GET history"])
        defer { wire.releaseAll() }
        let late = Task { _ = try await client.viewingHistory() }
        try #require(await arrives("GET history"))
        wire.refuse(refused.request, setCookie: .nothing)
        await expectFailure(attempt)
        #expect(wire.refused == [refused.request])
        if afterTheNextRead {
            await #expect(throws: YAWFCatalogError.sessionExpired) { _ = try await read(client) }
        }
        let answered = wire.requests.count
        wire.releaseAll()
        await #expect(throws: (any Error).self) { try await late.value }
        #expect(wire.refreshed == ["GET history"])
        #expect(wire.requests.dropFirst(answered).allSatisfy { $0.cookie == nil }, "the late cookie is not sent")
        try await expectOver(settings, in: client)
    }

    /// 401, then the viewer signs in again, then the old answer arrives: a 200
    /// with a new cookie, or another 401. Neither touches the new session.
    @Test(arguments: [Call.subtitleSearch, .translation, .accounts], [true, false])
    func anOldAnswerDoesNotTouchTheNewSession(refused: Call, lateIsRefusal: Bool) async throws {
        let settings = try await signedIn()
        let client = relaunchHolding(settings)
        let attempt = try await refused.prepared(client)
        wire.hold(["GET history"])
        defer { wire.releaseAll() }
        if lateIsRefusal {
            wire.refuse("GET history", setCookie: .another, endsSession: false)
        } else {
            wire.refresh("GET history")
        }
        let late = Task { _ = try await client.viewingHistory() }
        try #require(await arrives("GET history"))
        wire.refuse(refused.request, setCookie: .nothing)
        await expectFailure(attempt)
        try await client.signInAgain(code: nil)
        try await expectInUse(HouseholdWire.second, settings, in: client)

        wire.releaseAll()
        await #expect(throws: (any Error).self) { try await late.value }
        #expect(wire.refused == (lateIsRefusal ? ["GET history", refused.request] : [refused.request]))
        try await expectInUse(HouseholdWire.second, settings, in: client)
    }

    // MARK: While the connection is saved

    /// The launch is still waiting for its first answer when the viewer turns
    /// YAWF off, and the answer comes while Save writes the settings. The
    /// session does not come back with it: nothing is kept, and turning YAWF
    /// on again asks.
    @Test func anAnswerDuringTheSaveDoesNotBringTheSessionBack() async throws {
        let settings = try await signedIn(code: "012345")
        let client = relaunchHolding(settings)
        wire.hold(["GET bootstrap"])
        defer { wire.releaseAll() }
        let launch = Task { try await read(client) }
        try #require(await arrives("GET bootstrap"))
        await secrets.pauseAtThePassword()
        let save = Task { try await client.saveConnection(wire.turnedOff, intent: .settingsOnly) }
        try #require(await secrets.isPaused())
        wire.releaseAll()
        // Whatever the answer sets off is over when the read is.
        _ = await launch.result
        await secrets.goOn()
        try await save.value

        let secret = try #require(try await secrets.getSecret(for: SecretKey.setting(SettingsKeys.yawfStreamSavedSession)))
        #expect(!secret.contains(HouseholdWire.live), "removed, as the page says")
        try await client.saveConnection(wire.draft, intent: .settingsOnly)
        wire.reset()
        await #expect(throws: YAWFCatalogError.sessionExpired) { _ = try await read(client) }
        let need = await client.signInNeed()
        #expect(need.mustAsk && need.needsCode)
        #expect(wire.requests.map(\.endpoint) == ["GET bootstrap"] && wire.requests.allSatisfy { $0.cookie == nil })
    }

    /// Saving the connection unchanged keeps the session. If a 401 ends it
    /// while the settings are written, Save does not put its earlier copy back.
    @Test func aSessionThatEndsDuringTheSaveStaysEnded() async throws {
        let settings = try await signedIn()
        let client = relaunchHolding(settings)
        #expect(try await read(client) == "viewer")
        wire.refuse("GET history", setCookie: .nothing)
        wire.hold(["GET history"])
        defer { wire.releaseAll() }
        let late = Task { _ = try await client.viewingHistory() }
        try #require(await arrives("GET history"))
        await secrets.pauseAtThePassword()
        let save = Task { try await client.saveConnection(wire.draft, intent: .settingsOnly) }
        try #require(await secrets.isPaused())
        wire.releaseAll()
        _ = await late.result
        #expect(wire.refused == ["GET history"])
        await secrets.goOn()
        try await save.value
        try await expectOver(settings, in: client)
    }

    /// A change is written with the session's token and waits for its last
    /// look at the settings. Meanwhile a subtitle search finds the session
    /// over and the viewer signs in again: same server, same account, same
    /// page. Only the token tells, and the change is not sent.
    @Test func aChangeWrittenForAnEarlierSessionIsNotSent() async throws {
        let settings = try await signedIn()
        let pause = Pause()
        let change = Call.phoneRemote.request
        let client = YAWFStreamClient(settingsManager: settings, session: URLProtocolHarness.makeSession(handler: wire.respond),
                                      beforeSendingChange: { if $0.httpMethod == "POST" { await pause.wait() } })
        let search = try await Call.subtitleSearch.prepared(client)
        let pending = Task { _ = try await client.createPhoneRemote() }
        try #require(await pause.isReached())
        wire.refuse(Call.subtitleSearch.request, setCookie: .nothing)
        await expectFailure(search)
        try await client.signInAgain(code: nil)
        await pause.end()
        await #expect(throws: YAWFCatalogError.connectionChanged) { try await pending.value }
        #expect(!wire.requests.contains { $0.endpoint == change })
        try await expectInUse(HouseholdWire.second, settings, in: client)
    }

    /// The viewer leaves the page while the refusal is on its way. That call
    /// ends without a word; the next request finds out and ends the session.
    @Test func aRefusalOfACancelledCallIsFoundByTheNextOne() async throws {
        let settings = try await signedIn()
        let client = relaunchHolding(settings)
        wire.hold(["GET history"])
        defer { wire.releaseAll() }
        wire.refuse("GET history", setCookie: .another)
        let left = Task { _ = try await client.viewingHistory() }
        try #require(await arrives("GET history"))
        left.cancel()
        wire.releaseAll()
        await #expect(throws: (any Error).self) { try await left.value }
        #expect(wire.refused == ["GET history"])
        await #expect(throws: YAWFCatalogError.sessionExpired) { _ = try await read(client) }
        try await expectOver(settings, in: client)
    }

    /// A refusal longer than that call accepts is no answer. Again the next
    /// request finds out.
    @Test func aRefusalThatIsTooLongIsFoundByTheNextOne() async throws {
        let settings = try await signedIn()
        let client = relaunch(settings)
        let attempt = try await Call.enrollTwoFactor.prepared(client)
        wire.refuse(Call.enrollTwoFactor.request, setCookie: .another, padding: 20_000)
        await expectFailure(attempt)
        #expect(wire.refused == [Call.enrollTwoFactor.request])
        await #expect(throws: YAWFCatalogError.sessionExpired) { _ = try await read(client) }
        try await expectOver(settings, in: client)
    }

    private func arrives(_ request: String) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(30)
        while !wire.requests.contains(where: { $0.endpoint == request }), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        return wire.requests.contains { $0.endpoint == request }
    }

    /// Older servers answer a mistyped password or code with 401. That is
    /// about what was typed, not about the session. A cookie in that answer
    /// is not stored: the read that follows would carry it and sign out.
    @Test(arguments: [HouseholdWire.SetCookie.nothing, .emptied, .another])
    func aMistypedPasswordDoesNotSignOut(reply: HouseholdWire.SetCookie) async throws {
        let settings = try await signedIn()
        let client = relaunch(settings)
        #expect(try await read(client) == "viewer")
        wire.refuse("POST auth/totp/disable", setCookie: reply, endsSession: false)
        await #expect(throws: YAWFTwoFactorError.incorrectPasswordOrCode) {
            try await client.disableTwoFactor(password: "mistyped", code: "000000")
        }
        #expect(wire.refused == ["POST auth/totp/disable"])
        try await expectKept(settings)
        try await expectInUse(HouseholdWire.live, settings, in: client)
        #expect(try await client.serverAccounts().entries.count == 2)
    }

    /// A refused sign-in brings no cookie either.
    @Test(arguments: [HouseholdWire.SetCookie.emptied, .another])
    func aRefusedSignInBringsNoCookie(reply: HouseholdWire.SetCookie) async throws {
        let settings = try await signedIn()
        let client = relaunch(settings)
        wire.refuse("GET bootstrap", setCookie: .nothing)
        await #expect(throws: YAWFCatalogError.sessionExpired) { _ = try await read(client) }
        wire.refuse("POST auth/login", setCookie: reply, endsSession: false)
        await #expect(throws: YAWFStreamError.self) { try await client.signInAgain(code: nil) }
        #expect(wire.refused == ["GET bootstrap", "POST auth/login"])
        try await expectOver(settings, in: client)
    }

    /// Sign In & Save tries the new sign-in apart from the one in use.
    @Test(arguments: ["POST auth/login", "GET auth/session"])
    func aRefusedTrialLeavesTheKeptSessionAlone(request: String) async throws {
        let settings = try await signedIn()
        let client = relaunch(settings)
        #expect(try await read(client) == "viewer")
        wire.refuse(request, setCookie: .another, endsSession: false)
        await #expect(throws: (any Error).self) { try await client.saveConnection(wire.draft, intent: .signIn(code: nil)) }
        #expect(wire.refused == [request])
        try await expectKept(settings)
        #expect(try await client.serverAccounts().entries.count == 2)
    }

    private func expectFailure(_ attempt: @Sendable () async throws -> Void) async {
        do {
            try await attempt()
            Issue.record("A refused call must fail")
        } catch {
            #expect(!(error is CancellationError), "a cancellation would show the viewer nothing")
        }
    }

    /// One row for each call that carries the session. The switches have no
    /// default, so a new row cannot be added without its request and its call.
    enum Call: CaseIterable, Sendable {
        case accounts, createAccount, editAccount, changeRole
        case credentials, changeCredential
        case overview, signOutOtherDevice, revokeStream
        case invites, createInvite, revokeInvite
        case switchProfile, confirmSwitch, createProfile, deleteProfile, limitProfile, catalogLocale
        case catalog, history, watchlist, library
        case requestedTitles, reviewRequests, phoneRemote, assistant
        case twoFactorStatus, enrollTwoFactor, confirmTwoFactor
        case subtitleSearch, subtitleFetch, translation
        case sources, resolve, resolveReady

        var request: String {
            switch self {
            case .accounts: "GET profiles"
            case .createAccount: "POST profiles"
            case .editAccount: "PATCH profiles/profile_guest"
            case .changeRole: "POST profiles/profile_guest/role"
            case .credentials: "GET credentials/effective"
            case .changeCredential: "PUT profile/credentials"
            case .overview: "GET admin/health"
            case .signOutOtherDevice: "DELETE auth/sessions/sess_other"
            case .revokeStream: "POST admin/streams/stream1/revoke"
            case .invites: "GET admin/invites"
            case .createInvite: "POST admin/invites"
            case .revokeInvite: "DELETE admin/invites/invite_fixture"
            case .switchProfile: "POST profiles/switch"
            case .confirmSwitch: "GET auth/session"
            case .createProfile: "POST account/profiles"
            case .deleteProfile: "DELETE account/profiles/evening"
            case .limitProfile: "POST account/profiles/evening/maturity"
            case .catalogLocale: "GET settings/profile"
            case .catalog: "GET genres"
            case .history: "GET history"
            case .watchlist: "GET library/watchlist"
            case .library: "GET library/folders"
            case .requestedTitles: "GET library/requested"
            case .reviewRequests: "GET admin/requests"
            case .phoneRemote: "POST remote/sessions"
            case .assistant: "POST ai/recommend"
            case .twoFactorStatus: "GET auth/totp"
            case .enrollTwoFactor: "POST auth/totp/enroll"
            case .confirmTwoFactor: "POST auth/totp/confirm"
            case .subtitleSearch: "POST subtitles/search"
            case .subtitleFetch: "POST subtitles/fetch"
            case .translation: "POST subtitles/translate"
            case .sources: "GET streams/tt0000001"
            case .resolve: "POST streams/resolve"
            case .resolveReady: "POST streams/resolve-ready"
            }
        }

        /// Refuse only after this request, for a path that is also read before.
        var earlier: String? { self == .confirmSwitch ? "POST profiles/switch" : nil }

        /// Everything the call needs beforehand, while the session still works.
        func prepared(_ client: YAWFStreamClient) async throws -> @Sendable () async throws -> Void {
            switch self {
            case .accounts:
                return { _ = try await client.serverAccounts() }
            case .createAccount:
                let directory = try await client.serverAccounts()
                var draft = YAWFServerAccountDraft()
                draft.displayName = "Weekend"
                draft.username = "weekend"
                draft.password = "Fixture-only"
                return { [draft] in _ = try await client.createServerAccount(draft, from: directory) }
            case .editAccount:
                let directory = try await client.serverAccounts()
                let guest = try #require(directory.entries.first { $0.id == "profile_guest" })
                let edit = try YAWFServerAccountEdit(original: guest, displayName: "Renamed", simpleMode: guest.simpleMode)
                return { _ = try await client.editServerAccount(edit, from: directory) }
            case .changeRole:
                let directory = try await client.serverAccounts()
                let guest = try #require(directory.entries.first { $0.id == "profile_guest" })
                let change = try YAWFServerAccountRoleChange(original: guest, role: .member, directory: directory)
                return { _ = try await client.changeServerAccountRole(change, from: directory) }
            case .credentials:
                return { _ = try await client.serverProfileCredentials() }
            case .changeCredential:
                let snapshot = try await client.serverProfileCredentials()
                let row = try #require(snapshot.row(for: .torbox))
                return { _ = try await client.changeYAWFCredential(.save(row, label: "Mine"), value: "fixture", from: snapshot) }
            case .overview:
                return { _ = try await client.serverOverview() }
            case .signOutOtherDevice:
                let other = try #require(try await client.serverOverview().otherSignIns.first)
                return { _ = try await client.signOutOtherDevice(other) }
            case .revokeStream:
                let stream = YAWFServerOpenStreams.Stream(id: "stream1", displayName: "Viewer", username: "viewer", title: nil,
                    contentType: nil, createdAt: "2026-12-01T00:00:00Z", expiresAt: "2026-12-02T00:00:00Z", bytesServed: 0,
                    lastAccessedAt: nil, lastStatus: nil)
                return { try await client.revokeServerStream(stream) }
            case .invites:
                return { _ = try await client.serverInvites() }
            case .createInvite:
                let snapshot = try await client.serverInvites()
                return { _ = try await client.createServerInvite(YAWFInviteDraft(), from: snapshot) }
            case .revokeInvite:
                let snapshot = try await client.serverInvites()
                let invite = try #require(snapshot.invites.first)
                return { _ = try await client.revokeServerInvite(invite, from: snapshot) }
            case .switchProfile, .confirmSwitch:
                let snapshot = try await client.viewingProfiles()
                let evening = try #require(snapshot.profiles.first { $0.id == "evening" })
                return { _ = try await client.switchViewingProfile(evening, from: snapshot, unlock: nil) }
            case .createProfile:
                let snapshot = try await client.viewingProfiles()
                return { _ = try await client.editViewingProfileName(.create, name: "Guest", from: snapshot) }
            case .deleteProfile:
                let snapshot = try await client.viewingProfiles()
                let evening = try #require(snapshot.profiles.first { $0.id == "evening" })
                return { _ = try await client.deleteViewingProfile(evening, from: snapshot) }
            case .limitProfile:
                let snapshot = try await client.viewingProfiles()
                let evening = try #require(snapshot.profiles.first { $0.id == "evening" })
                return { _ = try await client.setViewingProfileLimit(evening, limit: "PG", from: snapshot) }
            case .catalogLocale:
                return { _ = try await client.loadCatalogLocale() }
            case .catalog:
                let access = try await client.catalogAccess()
                return { _ = try await access.read(.genres(.movie), as: [String].self) }
            case .history:
                return { _ = try await client.viewingHistory() }
            case .watchlist:
                return { _ = try await client.serverWatchlist() }
            case .library:
                return { _ = try await client.serverLibrary() }
            case .requestedTitles:
                return { _ = try await client.householdRequestedTitles() }
            case .reviewRequests:
                return { _ = try await client.reviewTitleRequests(.pending) }
            case .phoneRemote:
                return { _ = try await client.createPhoneRemote() }
            case .assistant:
                let scope = try await client.serverAssistantScope(using: client.catalogAccess())
                return { _ = try await client.serverAssistantRecommendations("quiet films", scope: scope) }
            case .twoFactorStatus:
                return { _ = try await client.twoFactorStatus() }
            case .enrollTwoFactor:
                return { _ = try await client.beginTwoFactorEnrollment() }
            case .confirmTwoFactor:
                return { try await client.confirmTwoFactor(code: "000000") }
            case .subtitleSearch:
                return { _ = try await Self.subtitles(client) }
            case .subtitleFetch:
                let entry = try #require(try await Self.subtitles(client).first)
                return { _ = try await client.fetchSubtitleCatalogEntry(entry) }
            case .translation:
                let choice = try #require(try await client.subtitleTranslationDestination())
                let cues = [SubtitleParser.SubtitleCue(id: 0, startTime: 0, endTime: 5, text: "Hello")]
                return { _ = try await client.translateSubtitleCues(cues, language: .french, using: choice) }
            case .sources:
                return {
                    _ = try await client.search(imdbID: "tt0000001", type: .movie, season: nil, episode: nil, title: nil, year: nil)
                }
            case .resolve:
                return {
                    _ = try await client.resolveStream(infoHash: String(repeating: "a", count: 40), preferredService: nil,
                        mediaID: "tt0000001", mediaType: .movie, seasonNumber: nil, episodeNumber: nil)
                }
            case .resolveReady:
                return {
                    _ = try await client.resolveReadyStream(infoHash: String(repeating: "a", count: 40), preferredService: nil,
                        mediaID: "tt0000001", mediaType: .movie, seasonNumber: nil, episodeNumber: nil)
                }
            }
        }

        private static func subtitles(_ client: YAWFStreamClient) async throws -> [YAWFSubtitleCatalogEntry] {
            let film = YAWFSubtitleSearchRequest(imdbId: "tt0000001", query: nil, season: nil, episode: nil, languages: ["en"])
            let playing = try #require(URL(string: HouseholdWire.server + "/api/external-stream/stream1/fixture"))
            return try await client.searchSubtitleCatalog(film, forPlaybackURL: playing)
        }
    }
}

/// One place where the code under test waits until the test lets it go on.
private actor Pause {
    private var reached = false
    private var ended = false

    func wait() async {
        reached = true
        while !ended { await Task { try? await Task.sleep(for: .milliseconds(5)) }.value }
    }

    func isReached() async -> Bool {
        let deadline = ContinuousClock.now + .seconds(30)
        while !reached, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
        return reached
    }

    func end() { ended = true }
}

/// A keychain that can stop Save in the middle: where it writes the password.
private actor PausingSecretStore: SecretStore {
    private var values: [String: String] = [:]
    private var pause: Pause?

    func pauseAtThePassword() { pause = Pause() }
    func isPaused() async -> Bool { await pause?.isReached() ?? false }
    func goOn() async { await pause?.end() }

    func setSecret(_ secret: String, for key: String) async throws {
        if key == SecretKey.setting(SettingsKeys.yawfStreamPassword) { await pause?.wait() }
        values[key] = secret
    }

    func getSecret(for key: String) throws -> String? { values[key] }
    func deleteSecret(for key: String) throws { values[key] = nil }
    func deleteAllSecrets() { values = [:] }
}

/// A household server with one owner, answering every read the calls above
/// need, and 401 to one chosen request.
final class HouseholdWire: @unchecked Sendable {
    enum SetCookie: Sendable { case nothing, emptied, another }
    struct Request { let endpoint: String; let cookie: String? }

    static let server = "https://yawf.example.test/yawf"
    static let live = "live-session"
    static let next = "next-session"
    /// What the second sign-in gets.
    static let second = "second-session"

    private struct Refusal {
        let request: String; let earlier: String?; let setCookie: SetCookie; let endsSession: Bool; let padding: Int
    }
    private let lock = NSLock()
    private var ledger: [Request] = []
    private var refusals: [String] = []
    private var refusal: Refusal?
    /// Cookies that open a session now.
    private var valid: Set<String> = []
    private var signIns = 0
    private var switched = false
    private var refreshing: String?
    private var refreshes: [String] = []
    private var held: Set<String> = []
    private var waiting: [(request: String, delivery: @Sendable () -> Void)] = []

    var requests: [Request] { lock.withLock { ledger } }
    var refused: [String] { lock.withLock { refusals } }
    var refreshed: [String] { lock.withLock { refreshes } }
    func reset() { lock.withLock { ledger = [] } }

    func refuse(_ request: String, after earlier: String? = nil, setCookie: SetCookie, endsSession: Bool = true,
                padding: Int = 0) {
        lock.withLock {
            refusal = .init(request: request, earlier: earlier, setCookie: setCookie, endsSession: endsSession, padding: padding)
        }
    }

    /// The next 200 to this request carries a new cookie for the same session.
    func refresh(_ request: String) { lock.withLock { refreshing = request } }

    /// Keeps the answers to these requests back until they are released, while
    /// others go through. The server has decided them on arrival.
    /// `HeldAnswerProtocol` only.
    func hold(_ requests: Set<String>) { lock.withLock { held = requests } }

    func release(_ request: String) {
        let deliveries = lock.withLock {
            held.remove(request)
            defer { waiting.removeAll { $0.request == request } }
            return waiting.filter { $0.request == request }.map(\.delivery)
        }
        deliveries.forEach { $0() }
    }

    func releaseAll() { lock.withLock { held.union(waiting.map(\.request)) }.forEach(release) }

    fileprivate func deliver(_ request: URLRequest, _ delivery: @escaping @Sendable () -> Void) {
        let isHeld = lock.withLock {
            let endpoint = Self.endpoint(request)
            guard held.contains(endpoint) else { return false }
            waiting.append((endpoint, delivery))
            return true
        }
        if !isHeld { delivery() }
    }

    private static let root = "/yawf/api/"
    private static func endpoint(_ request: URLRequest) -> String {
        "\(request.httpMethod ?? "GET") \(request.url?.path.dropFirst(root.count) ?? "")"
    }

    var draft: YAWFStreamConnectionDraft {
        .init(isEnabled: true, serverURL: URL(string: Self.server), username: "viewer", password: "fixture password",
              allowsInsecureHTTP: false)
    }

    /// The same connection with YAWF turned off.
    var turnedOff: YAWFStreamConnectionDraft {
        .init(isEnabled: false, serverURL: draft.serverURL, username: draft.username, password: draft.password,
              allowsInsecureHTTP: false)
    }

    func respond(_ request: URLRequest) throws -> (HTTPURLResponse, Data) {
        let url = try #require(request.url)
        try #require(url.host == "yawf.example.test" && url.path.hasPrefix(Self.root))
        let endpoint = Self.endpoint(request)
        let cookie = request.value(forHTTPHeaderField: "Cookie")
        var headers = ["Content-Type": "application/json"]
        let (status, text): (Int, String) = lock.withLock {
            let earlier = ledger.map(\.endpoint)
            ledger.append(.init(endpoint: endpoint, cookie: cookie))
            if let refusal, refusal.request == endpoint, refusal.earlier.map(earlier.contains) ?? true {
                self.refusal = nil
                refusals.append(endpoint)
                if refusal.endsSession { valid = [] }
                switch refusal.setCookie {
                case .nothing: break
                case .emptied: headers["Set-Cookie"] = "ds_session=; Path=/yawf; Secure; HttpOnly; Max-Age=0"
                case .another: headers["Set-Cookie"] = "ds_session=\(Self.next); Path=/yawf; Secure; HttpOnly; Max-Age=86400"
                }
                return (401, #"{"error":"Refused."}"# + String(repeating: " ", count: refusal.padding))
            }
            let isLive = cookie.map { valid.contains(String($0.dropFirst("ds_session=".count))) } ?? false
            if isLive, refreshing == endpoint {
                refreshing = nil
                refreshes.append(endpoint)
                valid.insert(Self.next)
                headers["Set-Cookie"] = "ds_session=\(Self.next); Path=/yawf; Secure; HttpOnly; Max-Age=86400"
            }
            switch endpoint {
            case "GET bootstrap":
                return (200, isLive ? #"{"setupRequired":false,"session":{},"csrfToken":"token\#(signIns)"}"# : #"{"setupRequired":false}"#)
            case "POST auth/login":
                signIns += 1
                let cookie = signIns == 1 ? Self.live : Self.second
                // As the server does: signing in ends no other session.
                valid.insert(cookie)
                headers["Set-Cookie"] = "ds_session=\(cookie); Path=/yawf; Secure; HttpOnly; Max-Age=86400"
                return (200, #"{"csrfToken":"token\#(signIns)"}"#)
            case _ where !isLive:
                return (401, #"{"error":"Authentication required."}"#)
            case "POST profiles/switch":
                switched = true
                return (200, session)
            case "GET auth/session":
                return (200, session)
            default:
                return Self.bodies[endpoint].map { (200, $0) } ?? (404, "{}")
            }
        }
        return (try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)),
                Data(text.utf8))
    }

    private var session: String {
        let (id, name) = switched ? ("evening", "Evening") : ("profile", "Viewer")
        return """
        {"session":{"username":"viewer","displayName":"\(name)","profileId":"\(id)","role":"owner","userId":"user",
          "sessionId":"session","isKid":false,"maturityMax":null,"simpleMode":false},
         "profiles":{"activeProfileId":"\(id)","profiles":[
          {"id":"profile","displayName":"Viewer","isKid":false,"maturityMax":null,"hasPin":false,"isDefault":true},
          {"id":"evening","displayName":"Evening","isKid":false,"maturityMax":null,"hasPin":false,"isDefault":false}]}}
        """
    }

    private static let bodies = [
        "GET profiles": """
        {"profiles":[
         {"id":"profile","displayName":"Viewer","username":"viewer","role":"owner","simpleMode":false,"disabled":false},
         {"id":"profile_guest","displayName":"Family guest","username":"guest","role":"restricted","simpleMode":true,"disabled":false}]}
        """,
        "GET credentials/effective": """
        {"credentials":[{"provider":"torbox","id":"shared_server","scope":"server","label":"Shared","profileId":null,
         "isActive":true,"priority":0,"updatedAt":"2026-12-01T00:00:00Z"}]}
        """,
        "GET auth/totp": #"{"enabled":true,"enrollmentPending":false}"#,
        "GET auth/sessions": """
        {"sessions":[
         {"id":"session","createdAt":"2026-12-01T00:00:00Z","expiresAt":"2027-01-01T00:00:00Z","current":true,"active":true},
         {"id":"sess_other","createdAt":"2026-11-16T00:00:00Z","expiresAt":"2027-01-01T00:00:00Z","current":false,"active":true}]}
        """,
        "GET admin/invites": """
        {"invites":[{"id":"invite_fixture","label":"Evening","role":"member","simpleMode":true,"maxUses":1,"usedCount":0,
         "createdAt":"2026-12-01T00:00:00Z","expiresAt":"2027-12-01T00:00:00Z","revokedAt":null,"active":true}]}
        """,
        "POST subtitles/search": #"{"results":[{"fileId":"1","language":"en","release":"Film"}]}"#
    ]
}

/// The stand-in on a loader that can keep one answer back while others go
/// through. The server decides its answer when the request arrives.
private final class HeldAnswerProtocol: URLProtocol, @unchecked Sendable {
    private static let header = "X-VPStudio-Held-Answers"
    private static let wires = OSAllocatedUnfairLock(initialState: [String: HouseholdWire]())
    private let isStopped = OSAllocatedUnfairLock(initialState: false)

    static func makeSession(_ wire: HouseholdWire) -> URLSession {
        let id = UUID().uuidString
        wires.withLock { $0[id] = wire }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HeldAnswerProtocol.self]
        configuration.httpAdditionalHeaders = [header: id]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { request.value(forHTTPHeaderField: header) != nil }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let id = request.value(forHTTPHeaderField: Self.header), let wire = Self.wires.withLock({ $0[id] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        do {
            let (response, data) = try wire.respond(request)
            wire.deliver(request) { [self] in
                guard !isStopped.withLock({ $0 }) else { return }
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            }
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() { isStopped.withLock { $0 = true } }
}
