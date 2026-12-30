import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@Suite("YAWF connection verification before save")
struct YAWFConnectionSaveTests {
    @Test func rejectedCodeKeepsTheSavedProfileAndVerifiedCodeCommitsOnlyOnce() async throws {
        let wire = ConnectionSaveWire(requiresCode: true)
        let (client, settings, _) = try await wire.connection()
        let oldAccess = try await client.catalogAccess()
        _ = try await oldAccess.read(.catalogIdentity, as: Identity.self)
        let saved = try await YAWFStreamConfiguration.load(from: settings)

        await #expect(throws: YAWFStreamError.twoFactorCodeRequired) {
            try await client.saveConnection(wire.draft(), intent: .signIn(code: nil))
        }
        await #expect(throws: YAWFStreamError.invalidTwoFactorCode) {
            try await client.saveConnection(wire.draft(), intent: .signIn(code: "111111"))
        }
        #expect(try await YAWFStreamConfiguration.load(from: settings) == saved)
        #expect(try await oldAccess.read(.catalogIdentity, as: Identity.self).session.username == "saved")
        #expect(wire.requests.filter { $0.host == wire.savedHost }.map(\.endpoint) == ["bootstrap", "session", "session"])
        #expect(wire.requests.filter { $0.host == wire.nextHost }.allSatisfy { $0.cookie == nil })

        let candidate = wire.draft()
        try await client.saveConnection(candidate, intent: .signIn(code: " 012345 "))
        #expect(try await YAWFStreamConfiguration.load(from: settings) == candidate.configuration())
        await #expect(throws: YAWFCatalogError.connectionChanged) {
            _ = try await oldAccess.read(.catalogIdentity, as: Identity.self)
        }
        let current = try await client.catalogAccess()
        #expect(try await current.read(.catalogIdentity, as: Identity.self).session.username == "candidate")
        let requests = wire.requests.filter { $0.host == wire.nextHost }
        #expect(requests.map(\.endpoint) == ["bootstrap", "login", "bootstrap", "login", "bootstrap", "login", "session", "session"])
        #expect(requests.suffix(2).allSatisfy { $0.cookie == "ds_session=candidate" })
        #expect(requests.filter { $0.endpoint == "login" }.map(\.codeState) == [.absent, .wrong, .valid])
        #expect(requests.filter { $0.endpoint == "login" }.allSatisfy { $0.hasCandidateCredentials })
    }

    @Test(arguments: [true, false])
    func unconfirmedCookieOrWrongAccountCannotReplaceTheSavedConnection(wrongAccount: Bool) async throws {
        let wire = ConnectionSaveWire(omitsCookie: !wrongAccount, wrongAccount: wrongAccount)
        let (client, settings, _) = try await wire.connection()
        let saved = try await YAWFStreamConfiguration.load(from: settings)
        await #expect(throws: YAWFStreamError.invalidResponse) {
            try await client.saveConnection(wire.draft(), intent: .signIn(code: nil))
        }
        #expect(try await YAWFStreamConfiguration.load(from: settings) == saved)
        #expect(wire.requests.map(\.endpoint) == (wrongAccount ? ["bootstrap", "login", "session"] : ["bootstrap", "login"]))
    }

    @Test(arguments: ["1234567", "١٢٣٤٥٦", "12345"])
    func malformedCodeDoesNotSendPasswordsOrChangeSavedSettings(code: String) async throws {
        let wire = ConnectionSaveWire()
        let (client, settings, _) = try await wire.connection()
        let saved = try await YAWFStreamConfiguration.load(from: settings)
        await #expect(throws: YAWFStreamError.invalidTwoFactorCode) {
            try await client.saveConnection(wire.draft(), intent: .signIn(code: code))
        }
        #expect(wire.requests.isEmpty)
        #expect(try await YAWFStreamConfiguration.load(from: settings) == saved)
    }

    @Test func enablingTheSameVerifiedConnectionDoesNotAskForAnotherCode() async throws {
        let wire = ConnectionSaveWire(requiresCode: true)
        let (client, settings, _) = try await wire.connection()
        let disabled = wire.draft(isEnabled: false)
        try await client.saveConnection(disabled, intent: .signIn(code: "012345"))
        #expect(try await YAWFStreamConfiguration.load(from: settings, requiresEnabled: false) == disabled.configuration())
        try await client.saveConnection(wire.draft(), intent: .settingsOnly)
        let access = try await client.catalogAccess()
        #expect(try await access.read(.catalogIdentity, as: Identity.self).session.username == "candidate")
        #expect(wire.requests.map(\.endpoint) == ["bootstrap", "login", "session", "session"])
        #expect(wire.requests.last?.cookie == "ds_session=candidate")
    }

    @Test(arguments: [false, true])
    func leavingOrResettingBeforeTheConfirmedReplyCannotWriteTheDraft(reset: Bool) async throws {
        let hold = DispatchSemaphore(value: 0)
        let wire = ConnectionSaveWire(holdIdentity: hold)
        let (client, settings, gate) = try await wire.connection()
        let saved = try await YAWFStreamConfiguration.load(from: settings)
        let task = Task { try await client.saveConnection(wire.draft(), intent: .signIn(code: nil)) }
        defer { task.cancel(); hold.signal() }
        let deadline = ContinuousClock.now + .seconds(3)
        while wire.requests.last?.endpoint != "session", ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(wire.requests.map(\.endpoint) == ["bootstrap", "login", "session"])
        #expect(try await YAWFStreamConfiguration.load(from: settings) == saved)
        if reset {
            await gate.beginReset(nextGeneration: 1)
        } else {
            task.cancel()
        }
        hold.signal()
        if reset {
            await #expect(throws: YAWFConnectionUpdateError.saveUnconfirmed) { try await task.value }
            await gate.finishReset()
        } else {
            await #expect(throws: CancellationError.self) { try await task.value }
        }
        #expect(try await YAWFStreamConfiguration.load(from: settings) == saved)
    }

    @MainActor @Test func actionsFitStandardAndLargestTextWithoutInvokingAccountChanges() throws {
        let output = ProcessInfo.processInfo.environment["VPSTUDIO_YAWF_SIGNIN_RENDER"]
        let unavailable: () -> Void = { Issue.record("Rendering must not submit a connection") }
        for (name, size, width) in [("standard", DynamicTypeSize.large, 620.0), ("largest", .accessibility5, 420.0)] {
            let view = VStack(alignment: .leading, spacing: 16) {
                SettingsNoticeBanner(notice: .warning("This server requires a code. Enter the current six-digit code from your authenticator."))
                YAWFConnectionActions(isWorking: false, canSignIn: true, canSaveWithoutSignIn: true,
                    onSignIn: unavailable, onSave: unavailable)
            }
            .padding(24)
            .frame(width: width, alignment: .leading)
            .environment(\.dynamicTypeSize, size)
            .environment(\.colorScheme, .dark)
            .background(.black)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            #if os(visionOS)
            let image = try #require(renderer.uiImage)
            #expect(image.cgImage?.width == Int(width * Double(renderer.scale)))
            #expect(image.size.height <= 440)
            if let output {
                try #require(image.pngData()).write(to: URL(fileURLWithPath: output).appendingPathComponent("\(name).png"))
            }
            #endif
        }
    }

    fileprivate struct Identity: Decodable {
        struct User: Decodable { let username: String }
        let session: User
    }
}

private final class ConnectionSaveWire: @unchecked Sendable {
    enum CodeState: Equatable { case absent, wrong, valid }
    struct Request {
        let host: String
        let endpoint: String
        let cookie: String?
        let codeState: CodeState
        let hasCandidateCredentials: Bool
    }

    let savedHost = "saved.example.test"
    let nextHost = "candidate.example.test"
    private let requiresCode: Bool
    private let omitsCookie: Bool
    private let wrongAccount: Bool
    private let holdIdentity: DispatchSemaphore?
    private let lock = NSLock()
    private var ledger: [Request] = []

    var requests: [Request] { lock.withLock { ledger } }

    init(requiresCode: Bool = false, omitsCookie: Bool = false, wrongAccount: Bool = false, holdIdentity: DispatchSemaphore? = nil) {
        self.requiresCode = requiresCode
        self.omitsCookie = omitsCookie
        self.wrongAccount = wrongAccount
        self.holdIdentity = holdIdentity
    }

    func draft(isEnabled: Bool = true) -> YAWFStreamConnectionDraft {
        .init(isEnabled: isEnabled, serverURL: URL(string: "https://\(nextHost)/yawf"),
            username: "candidate", password: "fixture new", allowsInsecureHTTP: false)
    }

    func connection() async throws -> (YAWFStreamClient, SettingsManager, DataMutationGate) {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let gate = DataMutationGate()
        let settings = SettingsManager(database: database, secretStore: TestSecretStore(), mutationGate: gate, mutationGeneration: 0)
        try await settings.saveYAWFConnection(.init(isEnabled: true, serverURL: URL(string: "https://\(savedHost)/yawf"),
            username: "saved", password: "fixture original", allowsInsecureHTTP: false))
        return (YAWFStreamClient(settingsManager: settings, session: URLProtocolHarness.makeSession(handler: respond)), settings, gate)
    }

    private func respond(_ request: URLRequest) throws -> (HTTPURLResponse, Data) {
        let url = try #require(request.url)
        let host = try #require(url.host)
        try #require(host == nextHost || host == savedHost)
        let endpoint = url.lastPathComponent
        let cookie = request.value(forHTTPHeaderField: "Cookie")
        let isSaved = host == savedHost
        let credentials: Login? = endpoint == "login" ? try JSONDecoder().decode(Login.self, from: body(of: request)) : nil
        let codeState: CodeState = if let code = credentials?.totpCode { code == "012345" ? .valid : .wrong } else { .absent }
        let received = Request(host: host, endpoint: endpoint, cookie: cookie, codeState: codeState,
            hasCandidateCredentials: credentials?.username == "candidate" && credentials?.password == "fixture new")
        lock.withLock { ledger.append(received) }
        var headers = ["Content-Type": "application/json"]
        let status: Int
        let text: String
        switch endpoint {
        case "bootstrap":
            #expect(request.httpMethod == "GET")
            #expect(url.path == "/yawf/api/bootstrap")
            status = 200
            if isSaved {
                headers["Set-Cookie"] = "ds_session=saved; Path=/; Secure; HttpOnly"
                text = #"{"setupRequired":false,"session":{},"csrfToken":"saved"}"#
            } else {
                text = #"{"setupRequired":false}"#
            }
        case "login":
            #expect(!isSaved && received.hasCandidateCredentials && cookie == nil)
            #expect(url.path == "/yawf/api/auth/login" && request.httpMethod == "POST")
            if requiresCode && codeState != .valid {
                status = 401
                text = codeState == .absent ? #"{"error":"Two-factor code required."}"# : #"{"error":"Invalid two-factor code."}"#
            } else {
                status = 200
                if !omitsCookie { headers["Set-Cookie"] = "ds_session=candidate; Path=/; Secure; HttpOnly" }
                text = #"{"csrfToken":"next"}"#
            }
        case "session":
            #expect(url.path == "/yawf/api/auth/session" && request.httpMethod == "GET")
            #expect(cookie == (isSaved ? "ds_session=saved" : "ds_session=candidate"))
            if !isSaved, let holdIdentity {
                try #require(holdIdentity.wait(timeout: .now() + 8) == .success)
            }
            status = 200
            let account = isSaved ? "saved" : wrongAccount ? "another" : "candidate"
            text = #"{"session":{"username":"\#(account)","displayName":"Fixture","profileId":"profile","role":"member","userId":"user","sessionId":"session"}}"#
        default:
            Issue.record("Unexpected request outside connection verification.")
            status = 404
            text = "{}"
        }
        return (try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)),
            Data(text.utf8))
    }

    private struct Login: Decodable {
        let username: String
        let password: String
        let totpCode: String?
    }

    private func body(of request: URLRequest) throws -> Data {
        if let body = request.httpBody { return body }
        let stream = try #require(request.httpBodyStream)
        stream.open()
        defer { stream.close() }
        var data = Data()
        var bytes = [UInt8](repeating: 0, count: 1_024)
        while true {
            let n = stream.read(&bytes, maxLength: bytes.count)
            if n < 0 { throw stream.streamError ?? URLError(.cannotDecodeRawData) }
            if n == 0 { break }
            data.append(contentsOf: bytes.prefix(n))
        }
        return data
    }
}
