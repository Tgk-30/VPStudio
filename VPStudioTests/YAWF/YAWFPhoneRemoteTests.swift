import Foundation
import Testing
@testable import VPStudio

@Suite("YAWF phone remote", .serialized)
@MainActor
struct YAWFPhoneRemoteTests {
    /// Stands in for the YAWF server's /api/remote routes.
    actor FakeServer: YAWFPhoneRemoteTransport {
        var pairing = YAWFPhoneRemote.Pairing(id: "remote_1", code: "042917",
            codeExpiresAt: .now.addingTimeInterval(900), sessionExpiresAt: .now.addingTimeInterval(43_200))
        var paired = false
        var controllerName: String? = "Pixel"
        var queued: [YAWFPhoneRemote.QueuedCommand] = []
        var afterValues: [Int] = []
        var published: [YAWFPhoneRemote.State] = []
        var ended: [String] = []
        var snapshotError: (any Error)?
        var createError: (any Error)?

        func createPhoneRemote() async throws -> YAWFPhoneRemote.Pairing {
            if let createError { throw createError }
            return pairing
        }
        func phoneRemoteSnapshot(_ id: String, after sequence: Int) async throws -> YAWFPhoneRemote.Snapshot {
            if let snapshotError { throw snapshotError }
            afterValues.append(sequence)
            return .init(isPaired: paired, controllerName: paired ? controllerName : nil,
                         commands: queued.filter { $0.sequence > sequence })
        }
        func publishPhoneRemoteState(_ id: String, state: YAWFPhoneRemote.State) async throws { published.append(state) }
        func endPhoneRemote(_ id: String) async throws { ended.append(id) }

        func pair() { paired = true }
        func enqueue(_ commands: [YAWFPhoneRemote.QueuedCommand]) { queued += commands }
        func fail(_ error: any Error) { snapshotError = error }
        func failCreate(_ error: any Error) { createError = error }
        func expireCode() {
            pairing = .init(id: pairing.id, code: pairing.code, codeExpiresAt: .now.addingTimeInterval(-1),
                            sessionExpiresAt: pairing.sessionExpiresAt)
        }
    }

    final class Player {
        var applied: [YAWFPhoneRemote.Command] = []
        var state = YAWFPhoneRemote.State(title: "Dune: Part Two", subtitle: nil, playing: true,
            positionSeconds: 10, durationSeconds: 9_960, volume: 0.8, muted: false)
    }

    private func hooks(_ player: Player) -> PhoneRemoteHost.Hooks {
        .init(apply: { player.applied.append($0) }, state: { player.state })
    }

    private func until(_ condition: () async -> Bool) async throws {
        for _ in 0..<300 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Timed out")
    }

    @Test func pairedPhoneCommandsRunOnceInOrderAndPlaybackIsReported() async throws {
        let server = FakeServer(), player = Player()
        let host = PhoneRemoteHost(pollInterval: .milliseconds(10), stateRefresh: .seconds(60))
        host.start(transport: server, hooks: hooks(player))
        try await until { if case .waiting(let code, _) = host.phase { code == "042917" } else { false } }
        #expect(await server.published.isEmpty)

        await server.pair()
        try await until { host.phase == .paired(controllerName: "Pixel") }
        try await until { await server.published.count == 1 }
        #expect(await server.published.first?.title == "Dune: Part Two")

        await server.enqueue([.init(sequence: 2, command: .seekRelative(-10)), .init(sequence: 1, command: .pause),
                              .init(sequence: 3, command: nil), .init(sequence: 4, command: .mute(true))])
        try await until { player.applied.count == 3 }
        try await Task.sleep(for: .milliseconds(80))
        #expect(player.applied == [.pause, .seekRelative(-10), .mute(true)])
        #expect(host.lastCommandDescription == "Mute")
        #expect(await server.afterValues.last == 4)

        // Unchanged playback isn't re-sent each poll; a pause or jump is.
        #expect(await server.published.count == 1)
        player.state.playing = false
        try await until { await server.published.count == 2 }
        player.state.positionSeconds = 11
        try await Task.sleep(for: .milliseconds(80))
        #expect(await server.published.count == 3)

        host.stop()
        await server.enqueue([.init(sequence: 5, command: .close)])
        try await Task.sleep(for: .milliseconds(80))
        #expect(!player.applied.contains(.close))
        try await until { await server.ended == ["remote_1"] }
        #expect(host.phase == .idle)
    }

    @Test func playerViewDrainsQueuedCommandsOnlyWhileTheSessionIsActive() async throws {
        let server = FakeServer()
        let host = PhoneRemoteHost(pollInterval: .milliseconds(10))
        host.start(transport: server, hooks: .init(apply: { host.enqueue($0) }, state: { host.reportedState }))
        try await until { if case .waiting = host.phase { true } else { false } }
        await server.pair()
        host.reportedState.playing = false
        await server.enqueue([.init(sequence: 1, command: .pause), .init(sequence: 2, command: .volume(0.5))])
        try await until { host.inbox.count == 2 }
        #expect(host.drainInbox() == [.pause, .volume(0.5)])
        #expect(host.inbox.isEmpty)
        try await until { await server.published.last?.playing == false }
        host.stop()
        host.enqueue(.close)
        #expect(host.drainInbox().isEmpty)
    }

    @Test func anUnusedCodeExpiresAndEndsTheServerSession() async throws {
        let server = FakeServer(), player = Player()
        await server.expireCode()
        let host = PhoneRemoteHost(pollInterval: .milliseconds(10))
        host.start(transport: server, hooks: hooks(player))
        try await until { host.phase == .codeExpired }
        #expect(await server.ended == ["remote_1"])
        #expect(player.applied.isEmpty)
    }

    @Test func aRevokedSessionStopsWithAReasonButNetworkBlipsKeepTrying() async throws {
        let server = FakeServer(), player = Player()
        let host = PhoneRemoteHost(pollInterval: .milliseconds(5))
        host.start(transport: server, hooks: hooks(player))
        try await until { if case .waiting = host.phase { true } else { false } }
        await server.fail(URLError(.timedOut))
        try await Task.sleep(for: .milliseconds(60))
        #expect(host.isActive)
        await server.fail(YAWFStreamError.server(statusCode: 404, message: "Remote session not found."))
        try await until { if case .ended = host.phase { true } else { false } }
        #expect(host.phase == .ended("Your YAWF server ended this remote session."))
    }

    @Test func aRefusedStartExplainsWhy() async throws {
        let server = FakeServer()
        await server.failCreate(YAWFCatalogError.sessionExpired)
        let host = PhoneRemoteHost(pollInterval: .milliseconds(5))
        host.start(transport: server, hooks: hooks(Player()))
        try await until { if case .ended = host.phase { true } else { false } }
        #expect(host.phase == .ended("Your YAWF sign-in expired. Sign in again in Settings, then start the remote."))
        #expect(await server.ended.isEmpty)
    }

    @Test func decodesTheServersRemotePayloads() throws {
        let created = Data(#"{"session":{"id":"Ab_9-x","pairingCode":"004211","pairingExpiresAt":"2026-12-17T20:15:00.000Z","expiresAt":"2026-12-18T08:00:00.000Z"}}"#.utf8)
        let pairing = try JSONDecoder().decode(YAWFPhoneRemote.CreatedEnvelope.self, from: created).pairing()
        #expect(pairing.code == "004211")
        #expect(pairing.codeExpiresAt == YAWFPhoneRemote.date("2026-12-17T20:15:00Z"))

        let bad = Data(#"{"session":{"id":"../x","pairingCode":"12","pairingExpiresAt":"x","expiresAt":"y"}}"#.utf8)
        #expect(throws: YAWFStreamError.self) {
            try JSONDecoder().decode(YAWFPhoneRemote.CreatedEnvelope.self, from: bad).pairing()
        }

        let viewer = Data(#"""
        {"session":{"paired":true,"controllerName":"  Viewer's phone ","expiresAt":"2026-12-18T08:00:00.000Z",
         "state":{"title":null,"subtitle":null,"playing":false,"positionSeconds":0,"durationSeconds":null,"volume":1,"muted":false,"updatedAt":"x"},
         "commands":[{"type":"seek-absolute","value":125.5,"sequence":7,"createdAt":"x"},
                     {"type":"volume","value":4,"sequence":8,"createdAt":"x"},
                     {"type":"mute","value":true,"sequence":9,"createdAt":"x"},
                     {"type":"mute","value":1,"sequence":10,"createdAt":"x"},
                     {"type":"rewind","sequence":11,"createdAt":"x"},
                     {"type":"next","sequence":12,"createdAt":"x"}]}}
        """#.utf8)
        let snapshot = try JSONDecoder().decode(YAWFPhoneRemote.SnapshotEnvelope.self, from: viewer).snapshot()
        #expect(snapshot.isPaired)
        #expect(snapshot.controllerName == "Viewer's phone")
        #expect(snapshot.commands.map(\.sequence) == [7, 8, 9, 10, 11, 12])
        #expect(snapshot.commands.map(\.command) == [.seekAbsolute(125.5), .volume(1), .mute(true), nil, nil, .next])
    }

    @Test func stateBodyMatchesTheServerSchema() throws {
        let state = YAWFPhoneRemote.State(title: "  ", subtitle: String(repeating: "S", count: 400), playing: true,
            positionSeconds: -.infinity, durationSeconds: 0, volume: 1.4, muted: true)
        let body = try JSONSerialization.jsonObject(with: state.requestBody()) as? [String: Any]
        let object = try #require(body)
        #expect(Set(object.keys) == ["title", "subtitle", "playing", "positionSeconds", "durationSeconds", "volume", "muted"])
        #expect(object["title"] is NSNull)
        #expect(object["durationSeconds"] is NSNull)
        #expect((object["subtitle"] as? String)?.count == 300)
        #expect(object["positionSeconds"] as? Double == 0)
        #expect(object["volume"] as? Double == 1)
    }

    @Test func remoteAddressNamesTheServersRemotePage() {
        #expect(PlayerPhoneRemotePage.remoteAddress(serverURL: URL(string: "https://media.example.com")) == "media.example.com/remote")
        #expect(PlayerPhoneRemotePage.remoteAddress(serverURL: URL(string: "http://192.168.1.5:8787/yawf/")) == "192.168.1.5:8787/yawf/remote")
        #expect(PlayerPhoneRemotePage.remoteAddress(serverURL: nil) == nil)
        #expect(PlayerPhoneRemotePage.spaced("042917") == "042 917")
    }
}
