import Foundation
import Testing
@testable import VPStudio

@Suite("YAWF read-only server reports")
struct YAWFServerOverviewTests {
    @Test(arguments: [7, 30, 90])
    func householdBudgetComparisonsRequireTheMonthlyReport(days: Int) {
        #expect(YAWFServerReportPolicy.canCompareMonthlyBudget(reportDays: days, isHousehold: true) == (days == 30))
        #expect(YAWFServerReportPolicy.canCompareMonthlyBudget(reportDays: days, isHousehold: false))
    }

    @Test(arguments: ["owner", "admin", "member", "restricted", "future-role"])
    func permissionsChooseTheCorrectUsageScopeWithoutRequestingAdminData(role: String) async throws {
        let server = ReportServer(role: role)
        let client = try await server.client()
        let result = try await client.serverOverview(days: 7)
        #expect(result.days == 7)
        #expect(result.identity.username == "viewer")
        #expect(result.identity.role.canAdminister == ["owner", "admin"].contains(role))
        let requests = server.requests
        #expect(requests.allSatisfy { $0.httpMethod == "GET" && $0.httpBody == nil })
        #expect(requests.allSatisfy { $0.url?.host == "stream.example.com" && $0.url?.path.hasPrefix("/root/api/") == true })
        #expect(!requests.contains { $0.value(forHTTPHeaderField: "Authorization") != nil })
        let usage = try #require(requests.first { $0.url?.path.hasSuffix("usage/streams") == true })
        let usageURL = try #require(usage.url)
        #expect(URLComponents(url: usageURL, resolvingAgainstBaseURL: false)?.queryItems == [URLQueryItem(name: "days", value: "7")])
        if result.identity.role.canAdminister {
            #expect(requests.count == 7)
            #expect(usage.url?.path == "/root/api/admin/usage/streams")
            guard case .available(let health) = result.health, case .available(let audit) = result.audit else { Issue.record("Expected actual admin reports"); return }
            #expect(health.counts.activeStreamSessions == 1)
            #expect(audit.events.first?.action == "auth.login")
            #expect(requests.first { $0.url?.path.hasSuffix("audit-log") == true }?.url?.query == "limit=25")
        } else {
            #expect(requests.count == 4)
            #expect(!requests.contains { $0.url?.path.contains("/admin/") == true })
            #expect(result.health == .unavailable(.administratorRequired))
            #expect(result.openStreams == .unavailable(.administratorRequired))
            #expect(result.audit == .unavailable(.administratorRequired))
        }
    }

    @Test(arguments: [403, 404, 405, 500, 501])
    func unavailableReportsAreNotInventedEmptyResults(status: Int) async throws {
        let server = ReportServer()
        server.override("/root/api/admin/health", status: status, body: "{\"error\":\"private upstream token=fixture-secret\"}")
        let result = try await server.client().serverOverview()
        let expected: YAWFServerReportIssue = status == 403 ? .accessDenied : ([404, 405, 501].contains(status) ? .unsupported : .server(status))
        #expect(result.health == .unavailable(expected))
        guard case .available(let usage) = result.usage else { Issue.record("A separate report should still succeed"); return }
        #expect(usage.totalBytes == 300)
        #expect(!expected.message.contains("fixture-secret"))
    }

    @Test func aSinglePanelExpiryDoesNotCreateParallelLoginSessionsOrPublishOtherReports() async throws {
        let server = ReportServer()
        server.override("/root/api/auth/sessions", status: 401, body: "{}")
        let client = try await server.client()
        await #expect(throws: (any Error).self) { try await client.serverOverview() }
        #expect(server.requests.filter { $0.url?.path.hasSuffix("bootstrap") == true }.count == 1)
        #expect(server.requests.allSatisfy { $0.httpMethod == "GET" })
        server.removeOverride("/root/api/auth/sessions")
        let next = try await client.serverOverview()
        #expect(next.identity.role == .owner)
        #expect(server.requests.filter { $0.url?.path.hasSuffix("bootstrap") == true }.count == 2)
    }

    @Test func oversizedMalformedAndMismatchedReportsFailWithoutZeroSubstitution() async throws {
        for body in [String(repeating: " ", count: YAWFServerReportPolicy.maximumBytes) + ReportServer.health,
                     "{\"ok\":true}", ReportServer.health.replacingOccurrences(of: "\"users\":2", with: "\"users\":-2")] {
            let server = ReportServer()
            server.override("/root/api/admin/health", body: body)
            let result = try await server.client().serverOverview()
            #expect(result.health == .unavailable(.invalidData))
        }
        let server = ReportServer()
        server.override("/root/api/admin/usage/streams", body: ReportServer.usage(days: 30, admin: true))
        let result = try await server.client().serverOverview(days: 7)
        #expect(result.usage == .unavailable(.invalidData))
    }

    @Test func aMemberCannotAccidentallyDisplayAnAdminUsagePayload() async throws {
        let server = ReportServer(role: "member")
        server.override("/root/api/usage/streams", body: ReportServer.usage(days: 30, admin: true))
        let result = try await server.client().serverOverview()
        #expect(result.usage == .unavailable(.invalidData))
    }

    @Test func emptyDataIsDistinctFromMissingOrDeniedData() async throws {
        let server = ReportServer(role: "member")
        server.override("/root/api/usage/streams", body: "{\"days\":30,\"totalBytes\":0,\"streamCount\":0,\"sessions\":[]}")
        server.override("/root/api/auth/sessions", body: "{\"sessions\":[]}")
        let result = try await server.client().serverOverview()
        guard case .available(let usage) = result.usage, case .available(let sessions) = result.signIns else { Issue.record("Valid empty reports are available"); return }
        #expect(usage.totalBytes == 0 && usage.sessions?.isEmpty == true)
        #expect(usage.bandwidthUsageBytes == nil)
        #expect(sessions.sessions.isEmpty)
        #expect(result.audit == .unavailable(.administratorRequired))
    }

    @Test func opaqueSecretsAndUnstructuredUpstreamErrorsAreNeverRetainedInReportModels() async throws {
        let result = try await ReportServer().client().serverOverview()
        let description = String(reflecting: result)
        #expect(!description.contains("must-not-retain"))
        guard case .available(let streams) = result.openStreams else { Issue.record("Expected open streams"); return }
        #expect(streams.streams.first?.title == "A real fixture title")
    }

    @Test func aChangedServerSessionOrConfigurationRejectsLateReportCompletion() async throws {
        let server = ReportServer()
        let gate = ReportRequestGate()
        server.gate = gate
        let client = try await server.client()
        let task = Task { try await client.serverOverview() }
        let timer = ContinuousClock()
        let deadline = timer.now + .seconds(3)
        while !gate.hasEntered && timer.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(gate.hasEntered)
        await client.clearSession()
        gate.release()
        do { _ = try await task.value; Issue.record("A cleared session must reject the old report") }
        catch { #expect(error is CancellationError) }
    }

    @Test(arguments: [-1, 0, 366, Int.max])
    func invalidPeriodsNeverReachTheServer(days: Int) async throws {
        let server = ReportServer()
        let client = try await server.client()
        await #expect(throws: YAWFStreamError.invalidResponse) { try await client.serverOverview(days: days) }
        #expect(server.requests.isEmpty)
    }

    @Test func disabledConnectionDoesNotFetchReports() async throws {
        let server = ReportServer()
        let client = try await server.client(enabled: false)
        await #expect(throws: YAWFStreamError.notEnabled) { try await client.serverOverview() }
        #expect(server.requests.isEmpty)
    }

    @Test func reportValidationRejectsAmbiguousIdentityTimingsAndOverflow() throws {
        #expect(throws: (any Error).self) { try decodeReport(YAWFServerHealth.self, ReportServer.health.replacingOccurrences(of: "2026-11-14T00:00:00Z", with: "yesterday")) }
        #expect(throws: (any Error).self) { try decodeReport(YAWFServerUsage.self, ReportServer.usage(days: 30, admin: true).replacingOccurrences(of: "\"totalBytes\":300", with: "\"totalBytes\":301")) }
        #expect(throws: YAWFStreamError.invalidResponse) { try YAWFServerReportPolicy.sum([Int64.max, 1]) }
        #expect(throws: YAWFStreamError.invalidResponse) { try YAWFServerReportPolicy.unique(["same", "same"], maximum: 100) }
        #expect(throws: YAWFStreamError.invalidResponse) { try YAWFServerReportPolicy.text("bad\nname") }
        #expect(throws: YAWFStreamError.invalidResponse) { try YAWFServerReportPolicy.status(999) }
        #expect(throws: YAWFStreamError.invalidResponse) { try YAWFServerReportPolicy.budget(cap: -1, usage: 0, status: "ok") }
        #expect(throws: YAWFStreamError.invalidResponse) { try YAWFServerReportPolicy.budget(cap: nil, usage: 0, status: "mystery") }
        #expect(YAWFServerReportPolicy.date("2026-11-14T00:00:00.123Z") != nil)
        #expect(YAWFServerReportPolicy.date("2026-11-14T00:00:00Z") != nil)
    }

    /// Activity rows read as sentences: known server actions get their names,
    /// and an action this app doesn't know yet still reads as words, not a code.
    @Test func activityActionsReadAsPlainTitles() {
        #expect(YAWFServerActivityPresentation.title(for: "auth.setup_owner") == "Owner account created")
        #expect(YAWFServerActivityPresentation.title(for: "profile.create") == "Profile created")
        #expect(YAWFServerActivityPresentation.title(for: "auth.session.revoke") == "Device signed out")
        #expect(YAWFServerActivityPresentation.title(for: "future.action") == "Future · Action")
        #expect(YAWFServerActivityPresentation.title(for: "future.new_thing") == "Future · New Thing")
    }
}

@Suite("YAWF other-device sign-out")
struct YAWFSignOutTests {
    @Test func memberCanSignOutAnExactDeviceAndVerifyItWithoutSigningOutThisConnection() async throws {
        let server = ReportServer(role: "member", withOtherDevices: true)
        let client = try await server.client()
        let report = try await client.serverOverview()
        let target = try #require(report.otherSignIns.first)
        #expect(report.otherSignIns.map(\.id) == ["sess_other"])
        #expect(target.session.deviceLabel == "Safari on Mac")
        let baseline = server.requests.count

        #expect(try await client.signOutOtherDevice(target) == .signedOut)
        let transaction = Array(server.requests.dropFirst(baseline))
        #expect(transaction.map { $0.url?.path } == [
            "/root/api/auth/session", "/root/api/auth/sessions", "/root/api/auth/sessions/sess_other", "/root/api/auth/sessions"
        ])
        #expect(transaction.map(\.httpMethod) == ["GET", "GET", "DELETE", "GET"])
        let request = transaction[2]
        #expect(request.url?.host == "stream.example.com" && request.httpBody == nil)
        #expect(request.value(forHTTPHeaderField: "x-csrf-token") == "fixture-csrf")
        #expect(request.value(forHTTPHeaderField: "Cookie") == "ds_session=fixture-cookie")
        #expect(request.value(forHTTPHeaderField: "Cache-Control") == "no-store")
        #expect(!request.httpShouldHandleCookies)

        let refreshed = try await client.serverOverview()
        #expect(refreshed.otherSignIns.isEmpty)
        guard case .available(let signIns) = refreshed.signIns else { Issue.record("Sign-ins not available"); return }
        #expect(signIns.sessions.first(where: { $0.current })?.active == true)
        #expect(signIns.sessions.first(where: { $0.id == target.id })?.revokedAt != nil)
        #expect(try await client.signOutOtherDevice(target) == .alreadyInactive)
        #expect(server.requests.filter { $0.httpMethod == "DELETE" }.count == 1)
    }

    @Test(arguments: ["account", "session", "target", "current-marker", "cleared", "settings"])
    func staleTargetsNeverSendAMutation(change: String) async throws {
        let server = ReportServer(role: "member", withOtherDevices: true)
        let (client, settings) = try await server.clientAndSettings()
        let report = try await client.serverOverview()
        let target = try #require(report.otherSignIns.first)
        switch change {
        case "account", "session":
            server.override("/root/api/auth/session", body: server.identity(
                userID: change == "account" ? "new_account" : "account1",
                sessionID: change == "session" ? "new_session" : "session1"))
        case "target":
            server.override("/root/api/auth/sessions", body: ReportServer.sessions)
        case "current-marker":
            server.override("/root/api/auth/sessions", body: ReportServer.deviceList.replacingOccurrences(of: "\"current\":true", with: "\"current\":false"))
        case "cleared":
            await client.clearSession()
        case "settings":
            try await settings.setBool(key: SettingsKeys.yawfStreamEnabled, value: false)
        default:
            Issue.record("Unknown fixture")
        }
        await #expect(throws: change == "target" ? YAWFSignOutError.reportChanged : .connectionChanged) {
            try await client.signOutOtherDevice(target)
        }
        #expect(server.requests.allSatisfy { $0.httpMethod == "GET" })
    }

    @Test func oldServersAndUnsafePathComponentsRemainReadOnly() async throws {
        let server = ReportServer(role: "member", withOtherDevices: true)
        server.override("/root/api/auth/session", body: """
            {"session":{"username":"viewer","displayName":"QA Viewer","profileId":"profile1","role":"member"}}
            """)
        let client = try await server.client()
        #expect(try await client.serverOverview().otherSignIns.isEmpty)
        server.removeOverride("/root/api/auth/session")
        for segment in [".", "..", "../sess_current", "sess%2Fother", "sess/other", String(repeating: "x", count: 121)] {
            server.override("/root/api/auth/sessions", body: ReportServer.deviceList.replacingOccurrences(of: "sess_other", with: segment))
            let readOnly = try await client.serverOverview()
            #expect(readOnly.otherSignIns.isEmpty)
            guard case .available = readOnly.signIns else { Issue.record("Sign-ins should still render"); continue }
        }
        #expect(server.requests.allSatisfy { $0.httpMethod == "GET" })
    }

    @Test(arguments: [401, 403, 405, 500])
    func rejectedOrUncertainMutationDoesNotRetryOrExposeTheServerBody(status: Int) async throws {
        let server = ReportServer(role: "member", withOtherDevices: true)
        let client = try await server.client()
        let target = try #require(try await client.serverOverview().otherSignIns.first)
        server.override("/root/api/auth/sessions/sess_other", status: status, body: """
            {"error":"fixture-secret"}
            """)
        let expected: YAWFSignOutError = [401, 403].contains(status) ? .denied : status == 405 ? .unsupported : .unconfirmed
        await #expect(throws: expected) { try await client.signOutOtherDevice(target) }
        #expect(!expected.localizedDescription.contains("fixture-secret"))
        #expect(server.requests.filter { $0.httpMethod == "DELETE" }.count == 1)
        #expect(server.requests.filter { $0.url?.path.hasSuffix("/bootstrap") == true }.count == 1)
    }

    @Test func successResponseAloneDoesNotConfirmAnActualSignOut() async throws {
        let server = ReportServer(role: "member", withOtherDevices: true)
        let client = try await server.client()
        let target = try #require(try await client.serverOverview().otherSignIns.first)
        server.override("/root/api/auth/sessions/sess_other", body: """
            {"ok":true}
            """)
        await #expect(throws: YAWFSignOutError.unconfirmed) { try await client.signOutOtherDevice(target) }
        #expect(server.requests.filter { $0.httpMethod == "DELETE" }.count == 1)
    }

    @Test func changedSettingsAndParallelRequestsCannotIssueAStaleSignOut() async throws {
        let server = ReportServer(role: "member", withOtherDevices: true)
        let (client, settings) = try await server.clientAndSettings()
        let target = try #require(try await client.serverOverview().otherSignIns.first)
        let gate = ReportRequestGate()
        server.signInGate = gate
        let first = Task { try await client.signOutOtherDevice(target) }
        defer { gate.release() }
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(2)
        while !gate.hasEntered && clock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(gate.hasEntered)
        await #expect(throws: YAWFSignOutError.inProgress) { try await client.signOutOtherDevice(target) }
        try await settings.setString(key: SettingsKeys.yawfStreamBaseURL, value: "https://another.example.com")
        gate.release()
        await #expect(throws: YAWFSignOutError.connectionChanged) { try await first.value }
        #expect(server.requests.allSatisfy { $0.httpMethod == "GET" && $0.url?.host == "stream.example.com" })
    }

    @Test @MainActor func confirmationReloadsRealRowsAndCannotBeRepeatedFromTheOldReport() async throws {
        let server = ReportServer(role: "member", withOtherDevices: true)
        let client = try await server.client()
        let model = YAWFServerOverviewModel()
        await model.refresh(days: 30) { try await client.serverOverview(days: $0) }
        let target = try #require(model.overview?.otherSignIns.first)
        #expect(model.signOutRequest == nil && server.requests.allSatisfy { $0.httpMethod == "GET" })
        model.requestSignOut(target)
        let request = try #require(model.signOutRequest)
        await model.performSignOut(request, days: 30, signOut: { try await client.signOutOtherDevice($0) },
            reload: { try await client.serverOverview(days: $0) })
        #expect(model.signOutNotice == .success("Safari on Mac signed out."))
        #expect(model.signOutRequest == nil && model.overview?.otherSignIns.isEmpty == true)
        model.requestSignOut(target)
        #expect(model.signOutRequest == nil)
        #expect(server.requests.filter { $0.httpMethod == "DELETE" }.count == 1)
    }
}

@Suite("YAWF report lifecycle and privacy")
@MainActor
struct YAWFServerOverviewModelTests {
    @Test func failedRefreshPreservesAnExplicitlyStaleSnapshotButAuthLossClearsIt() async throws {
        let value = try await ReportServer().client().serverOverview()
        let model = YAWFServerOverviewModel()
        await model.refresh(days: 30) { _ in value }
        let date = model.updatedAt
        await model.refresh(days: 7) { _ in throw YAWFStreamError.network("private-token=must-not-retain") }
        #expect(model.overview == value && model.updatedAt == date)
        #expect(model.error != nil && model.error?.contains("must-not-retain") == false && !model.isLoading)
        await model.refresh(days: 30) { _ in throw YAWFStreamError.server(statusCode: 401, message: "password=must-not-retain") }
        #expect(model.overview == nil && model.updatedAt == nil && !model.isLoading)
        #expect(model.error?.contains("must-not-retain") == false)
        await model.refresh(days: 30) { _ in value }
        #expect(model.overview == value && model.error == nil)
    }

    @Test func lateCancellationIgnoringLoadsCannotResurrectClosedOrSupersededReports() async throws {
        let value = try await ReportServer().client().serverOverview()
        let model = YAWFServerOverviewModel()
        let gate = ReportModelGate()
        let old = Task { await model.refresh(days: 30) { _ in await gate.wait(); return value } }
        await awaitEntered(gate)
        model.invalidate()
        await gate.release()
        await old.value
        #expect(model.overview == nil && model.updatedAt == nil && !model.isLoading)

        let nextGate = ReportModelGate()
        let next = Task { await model.refresh(days: 30) { _ in await nextGate.wait(); throw YAWFStreamError.network("old error") } }
        await awaitEntered(nextGate)
        await model.refresh(days: 30) { _ in value }
        await nextGate.release()
        await next.value
        #expect(model.overview == value && model.error == nil && !model.isLoading)
    }

    @Test func cancellationIsNotAnErrorAndCannotPublishAProviderThatIgnoredIt() async throws {
        let value = try await ReportServer().client().serverOverview()
        let model = YAWFServerOverviewModel()
        let gate = ReportModelGate()
        let task = Task { await model.refresh(days: 30) { _ in await gate.wait(); return value } }
        await awaitEntered(gate)
        task.cancel()
        await gate.release()
        await task.value
        #expect(model.overview == nil && model.error == nil && !model.isLoading)
    }

    @Test func authAndConfigurationChangesDiscardPrivatePreviousReports() {
        for error: YAWFStreamError in [.notEnabled, .invalidServerURL, .setupRequired, .credentialsRequired, .invalidResponse,
            .twoFactorCodeRequired, .invalidTwoFactorCode, .server(statusCode: 403, message: "secret")] {
            #expect(YAWFServerOverviewModel.requiresSignIn(error))
        }
        #expect(!YAWFServerOverviewModel.requiresSignIn(YAWFStreamError.network("offline")))
        #expect(!YAWFServerOverviewModel.requiresSignIn(YAWFStreamError.server(statusCode: 503, message: "unavailable")))
    }

    private func awaitEntered(_ gate: ReportModelGate) async {
        let timer = ContinuousClock()
        let deadline = timer.now + .seconds(2)
        while !(await gate.entered), timer.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(await gate.entered)
    }
}

private func decodeReport<Value: YAWFServerReport>(_ type: Value.Type, _ body: String) throws -> Value {
    let value = try JSONDecoder().decode(type, from: Data(body.utf8))
    try value.validate()
    return value
}

private actor ReportModelGate {
    private(set) var entered = false
    private var released = false
    private var continuation: CheckedContinuation<Void, Never>?
    func wait() async {
        entered = true
        guard !released else { return }
        await withCheckedContinuation { continuation = $0 }
    }
    func release() { released = true; continuation?.resume(); continuation = nil }
}

private final class ReportRequestGate: @unchecked Sendable {
    private let lock = NSLock()
    private var entered = false
    private let semaphore = DispatchSemaphore(value: 0)
    var hasEntered: Bool { lock.withLock { entered } }
    func wait() { lock.withLock { entered = true }; _ = semaphore.wait(timeout: .now() + 3) }
    func release() { semaphore.signal() }
}

private final class ReportServer: @unchecked Sendable {
    private let lock = NSLock()
    private let role: String
    private var storage: [URLRequest] = []
    private var overrides: [String: (Int, String)] = [:]
    private let withOtherDevices: Bool
    private var revoked = false
    var gate: ReportRequestGate?
    var signInGate: ReportRequestGate?
    var requests: [URLRequest] { lock.withLock { storage } }
    init(role: String = "owner", withOtherDevices: Bool = false) {
        self.role = role
        self.withOtherDevices = withOtherDevices
    }
    func override(_ path: String, status: Int = 200, body: String) { lock.withLock { overrides[path] = (status, body) } }
    func removeOverride(_ path: String) { _ = lock.withLock { overrides.removeValue(forKey: path) } }

    func client(enabled: Bool = true) async throws -> YAWFStreamClient {
        try await clientAndSettings(enabled: enabled).0
    }

    func clientAndSettings(enabled: Bool = true) async throws -> (YAWFStreamClient, SettingsManager) {
        let database = try DatabaseManager(inMemoryNamed: "yawf-report-\(UUID().uuidString)")
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: TestSecretStore())
        try await settings.setBool(key: SettingsKeys.yawfStreamEnabled, value: enabled)
        try await settings.setString(key: SettingsKeys.yawfStreamBaseURL, value: "https://stream.example.com/root")
        let session = URLProtocolHarness.makeSession { [self] request in
            let path = request.url?.path ?? ""
            let special = lock.withLock { storage.append(request); return overrides[path] }
            if path.hasSuffix("/admin/health") { gate?.wait() }
            if path.hasSuffix("/auth/sessions") { signInGate?.wait() }
            let days = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "days" }?.value.flatMap(Int.init) ?? 30
            let reply: (Int, String)
            if let special { reply = special }
            else if withOtherDevices, request.httpMethod == "DELETE", path == "/root/api/auth/sessions/sess_other" {
                lock.withLock { revoked = true }
                reply = (200, "{\"ok\":true}")
            } else { reply = (200, body(path: path, days: days)) }
            return (HTTPURLResponse(url: request.url!, statusCode: reply.0, httpVersion: nil,
                headerFields: ["Content-Type": "application/json", "Set-Cookie": "ds_session=fixture-cookie; Path=/root; Secure; HttpOnly"])!, Data(reply.1.utf8))
        }
        return (YAWFStreamClient(settingsManager: settings, session: session), settings)
    }

    func identity(userID: String = "account1", sessionID: String = "session1") -> String {
        "{\"session\":{\"username\":\"viewer\",\"displayName\":\"QA Viewer\",\"profileId\":\"profile1\",\"role\":\"\(role)\",\"userId\":\"\(userID)\",\"sessionId\":\"\(sessionID)\"}}"
    }

    private func body(path: String, days: Int) -> String {
        if path.hasSuffix("/bootstrap") { return "{\"session\":{},\"csrfToken\":\"fixture-csrf\"}" }
        if path.hasSuffix("/auth/session") { return identity() }
        if path.hasSuffix("/usage/streams") { return Self.usage(days: days, admin: ["owner", "admin"].contains(role)) }
        if path.hasSuffix("/admin/health") { return Self.health }
        if path.hasSuffix("/streams/active") { return Self.streams }
        if path.hasSuffix("/auth/sessions") {
            guard withOtherDevices else { return Self.sessions }
            return lock.withLock { revoked }
                ? Self.deviceList.replacingOccurrences(of: "\"revokedAt\":null,\"current\":false,\"active\":true",
                    with: "\"revokedAt\":\"2026-11-18T00:00:00Z\",\"current\":false,\"active\":false")
                : Self.deviceList
        }
        if path.hasSuffix("/audit-log") { return Self.audit }
        Issue.record("Unexpected report route: \(path)")
        return "{}"
    }

    static func usage(days: Int, admin: Bool) -> String {
        let details = admin
            ? "\"profiles\":[{\"profileId\":\"p1\",\"username\":\"one\",\"displayName\":\"One\",\"role\":\"member\",\"totalBytes\":100,\"streamCount\":1},{\"profileId\":\"p2\",\"username\":\"two\",\"displayName\":\"Two\",\"role\":\"member\",\"totalBytes\":200,\"streamCount\":2,\"bandwidthCapBytes\":100,\"bandwidthUsageBytes\":200,\"bandwidthStatus\":\"over\"}]"
            : "\"sessions\":[{\"id\":\"stream1\",\"title\":\"A real fixture title\",\"createdAt\":\"2026-11-14T00:00:00Z\",\"bytesServed\":100}],\"bandwidthCapBytes\":1000,\"bandwidthUsageBytes\":300,\"bandwidthStatus\":\"ok\""
        return "{\"days\":\(days),\"totalBytes\":300,\"streamCount\":3,\(details)}"
    }
    static let health = """
    {"ok":true,"serverTime":"2026-11-14T00:00:00Z","setupRequired":false,
     "counts":{"users":2,"profiles":2,"activeSessions":3,"activeStreamSessions":1,"credentials":2,"activeInvites":0,"auditEvents":5,"recentStreamErrors":1},
     "config":{"cookieSecure":true,"cookieSameSite":"lax","trustProxy":true,"corsConfigured":false,"rawStreamUrlsEnabled":false,"webDistConfigured":true,"sessionTtlSeconds":3600},"warnings":[]}
    """
    static let streams = """
    {"streams":[{"id":"stream1","username":"viewer","displayName":"QA Viewer","title":"A real fixture title","contentType":"video/mp4","createdAt":"2026-11-14T00:00:00Z","expiresAt":"2026-11-15T00:00:00Z","bytesServed":100,"lastStatus":206,"lastError":"https://example.com?token=must-not-retain"}]}
    """
    static let sessions = """
    {"sessions":[{"id":"session1","userAgent":"QA visionOS viewer","ipHash":"must-not-retain","createdAt":"2026-11-14T00:00:00Z","expiresAt":"2026-11-15T00:00:00Z","current":true,"active":true}]}
    """
    static let deviceList = """
    {"sessions":[
        {"id":"session1","userAgent":"VPStudio visionOS","createdAt":"2026-11-17T00:00:00Z","expiresAt":"2027-01-01T00:00:00Z","current":true,"active":true},
        {"id":"sess_other","userAgent":"Mozilla/5.0 (Macintosh) Safari/605.1.15","createdAt":"2026-11-16T00:00:00Z","expiresAt":"2027-01-01T00:00:00Z","revokedAt":null,"current":false,"active":true},
        {"id":"sess_expired","createdAt":"2026-11-15T00:00:00Z","expiresAt":"2026-11-16T00:00:00Z","current":false,"active":false}
    ]}
    """
    static let audit = """
    {"events":[{"id":"audit1","actorUsername":"viewer","actorDisplayName":"QA Viewer","action":"auth.login","targetType":"user","targetId":"must-not-retain","metadata":{"password":"must-not-retain"},"createdAt":"2026-11-14T00:00:00Z"}]}
    """
}
