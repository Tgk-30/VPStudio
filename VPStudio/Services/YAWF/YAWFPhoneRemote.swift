import Foundation
import Observation

/// YAWF Stream's TV-mode remote. The player hosts a short-lived server session
/// and shows a six-digit code; a phone signed in to the same YAWF account pairs
/// with it and queues commands. The player polls for those commands and reports
/// what it's playing so the phone can show it.
enum YAWFPhoneRemote {
    struct Pairing: Equatable, Sendable {
        let id: String
        let code: String
        let codeExpiresAt: Date
        let sessionExpiresAt: Date
    }

    enum Command: Equatable, Sendable {
        case play, pause, close, next, fullscreen
        case seekRelative(TimeInterval)
        case seekAbsolute(TimeInterval)
        case volume(Float)
        case mute(Bool)
    }

    struct QueuedCommand: Equatable, Sendable {
        let sequence: Int
        let command: Command?
    }

    struct Snapshot: Equatable, Sendable {
        let isPaired: Bool
        let controllerName: String?
        let commands: [QueuedCommand]
    }

    /// What the phone shows. Matches the server's `remoteStateSchema` limits.
    struct State: Equatable, Sendable {
        var title: String?
        var subtitle: String?
        var playing: Bool
        var positionSeconds: Double
        var durationSeconds: Double?
        var volume: Double
        var muted: Bool

        static let maximumSeconds: Double = 7 * 24 * 60 * 60

        func bounded() -> Self {
            func text(_ value: String?) -> String? {
                guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
                return String(value.prefix(300))
            }
            func seconds(_ value: Double) -> Double { value.isFinite ? min(max(0, value), Self.maximumSeconds) : 0 }
            return .init(title: text(title), subtitle: text(subtitle), playing: playing,
                         positionSeconds: seconds(positionSeconds),
                         durationSeconds: durationSeconds.flatMap { $0.isFinite && $0 > 0 ? seconds($0) : nil },
                         volume: volume.isFinite ? min(max(0, volume), 1) : 1, muted: muted)
        }

        /// The server schema requires title, subtitle and duration even when
        /// they are null, so encode those keys explicitly.
        func requestBody() throws -> Data {
            try JSONEncoder().encode(Body(state: bounded()))
        }

        private struct Body: Encodable {
            let state: State
            enum Key: String, CodingKey { case title, subtitle, playing, positionSeconds, durationSeconds, volume, muted }
            func encode(to encoder: any Encoder) throws {
                var container = encoder.container(keyedBy: Key.self)
                try container.encode(state.title, forKey: .title)
                try container.encode(state.subtitle, forKey: .subtitle)
                try container.encode(state.playing, forKey: .playing)
                try container.encode(state.positionSeconds, forKey: .positionSeconds)
                try container.encode(state.durationSeconds, forKey: .durationSeconds)
                try container.encode(state.volume, forKey: .volume)
                try container.encode(state.muted, forKey: .muted)
            }
        }

        /// Position moves every second; only report it when it jumps or on the
        /// periodic refresh, so a playing title doesn't send a request per tick.
        func differsMeaningfully(from other: Self) -> Bool {
            title != other.title || subtitle != other.subtitle || playing != other.playing
                || durationSeconds != other.durationSeconds || volume != other.volume || muted != other.muted
                || abs(positionSeconds - other.positionSeconds) > (playing ? 3 : 0.5)
        }
    }

    static func isSessionID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 128 && id.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    static func isPairingCode(_ code: String) -> Bool {
        code.utf8.count == 6 && code.utf8.allSatisfy { (48...57).contains($0) }
    }

    // MARK: Server payloads

    struct CreatedEnvelope: Decodable {
        struct Session: Decodable { let id: String; let pairingCode: String; let pairingExpiresAt: String; let expiresAt: String }
        let session: Session

        func pairing() throws -> Pairing {
            guard YAWFPhoneRemote.isSessionID(session.id), YAWFPhoneRemote.isPairingCode(session.pairingCode),
                  let codeExpiry = YAWFPhoneRemote.date(session.pairingExpiresAt),
                  let sessionExpiry = YAWFPhoneRemote.date(session.expiresAt) else { throw YAWFStreamError.invalidResponse }
            return .init(id: session.id, code: session.pairingCode, codeExpiresAt: codeExpiry, sessionExpiresAt: sessionExpiry)
        }
    }

    struct SnapshotEnvelope: Decodable {
        struct Session: Decodable {
            let paired: Bool
            let controllerName: String?
            let commands: [RawCommand]
        }
        struct RawCommand: Decodable {
            enum Value: Decodable {
                case number(Double), flag(Bool)
                init(from decoder: any Decoder) throws {
                    let container = try decoder.singleValueContainer()
                    if let flag = try? container.decode(Bool.self) { self = .flag(flag) }
                    else { self = .number(try container.decode(Double.self)) }
                }
            }
            let type: String
            let value: Value?
            let sequence: Int
        }
        let session: Session

        func snapshot() -> Snapshot {
            let name = session.controllerName?.trimmingCharacters(in: .whitespacesAndNewlines)
            return .init(isPaired: session.paired,
                         controllerName: name.flatMap { $0.isEmpty ? nil : String($0.prefix(80)) },
                         commands: session.commands.suffix(100).map { .init(sequence: $0.sequence, command: Self.command($0)) })
        }

        static func command(_ raw: RawCommand) -> Command? {
            let number: Double? = if case .number(let value) = raw.value, value.isFinite { value } else { nil }
            let flag: Bool? = if case .flag(let value) = raw.value { value } else { nil }
            switch raw.type {
            case "play": return .play
            case "pause": return .pause
            case "close": return .close
            case "next": return .next
            case "fullscreen": return .fullscreen
            case "seek-relative": return number.map { .seekRelative(min(max($0, -6 * 3600), 6 * 3600)) }
            case "seek-absolute": return number.map { .seekAbsolute(min(max($0, 0), State.maximumSeconds)) }
            case "volume": return number.map { .volume(Float(min(max($0, 0), 1))) }
            case "mute": return flag.map { .mute($0) }
            default: return nil
            }
        }
    }

    static func date(_ text: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }
}

protocol YAWFPhoneRemoteTransport: Sendable {
    func createPhoneRemote() async throws -> YAWFPhoneRemote.Pairing
    func phoneRemoteSnapshot(_ id: String, after sequence: Int) async throws -> YAWFPhoneRemote.Snapshot
    func publishPhoneRemoteState(_ id: String, state: YAWFPhoneRemote.State) async throws
    func endPhoneRemote(_ id: String) async throws
}

/// Owned by one player window. Lives across the Tools menu closing, ends with
/// the player, and never applies a command from a session it didn't create.
@MainActor
@Observable
final class PhoneRemoteHost {
    enum Phase: Equatable {
        case idle
        case starting
        case waiting(code: String, expiresAt: Date)
        case codeExpired
        case paired(controllerName: String?)
        case ended(String)
    }

    struct Hooks {
        let apply: @MainActor (YAWFPhoneRemote.Command) -> Void
        let state: @MainActor () -> YAWFPhoneRemote.State
    }

    private(set) var phase: Phase = .idle
    private(set) var lastCommandDescription: String?
    /// Commands waiting for the player view to run them. The view drains this
    /// from an update handler, where its own state is current.
    private(set) var inbox: [YAWFPhoneRemote.Command] = []
    /// What the player view last reported; the view pushes it on change.
    @ObservationIgnored var reportedState = YAWFPhoneRemote.State(title: nil, subtitle: nil, playing: false,
        positionSeconds: 0, durationSeconds: nil, volume: 1, muted: false)

    func enqueue(_ command: YAWFPhoneRemote.Command) { inbox.append(command) }

    func drainInbox() -> [YAWFPhoneRemote.Command] {
        defer { inbox.removeAll() }
        return isActive ? inbox : []
    }
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var sessionID: String?
    @ObservationIgnored private var transport: (any YAWFPhoneRemoteTransport)?
    @ObservationIgnored private let pollInterval: Duration
    @ObservationIgnored private let stateRefresh: Duration
    @ObservationIgnored private let now: @Sendable () -> Date

    init(pollInterval: Duration = .seconds(1), stateRefresh: Duration = .seconds(5),
         now: @escaping @Sendable () -> Date = Date.init) {
        self.pollInterval = pollInterval
        self.stateRefresh = stateRefresh
        self.now = now
    }

    var isActive: Bool {
        switch phase {
        case .starting, .waiting, .paired: true
        case .idle, .codeExpired, .ended: false
        }
    }

    func start(transport: any YAWFPhoneRemoteTransport, hooks: Hooks) {
        stop()
        self.transport = transport
        phase = .starting
        lastCommandDescription = nil
        let generation = UUID()
        currentGeneration = generation
        work = Task { [weak self] in
            await self?.run(transport: transport, hooks: hooks, generation: generation)
        }
    }

    /// Ends the session on the server too, so the phone stops controlling it.
    func stop() {
        work?.cancel()
        work = nil
        inbox.removeAll()
        currentGeneration = nil
        if let sessionID, let transport {
            Task { try? await transport.endPhoneRemote(sessionID) }
        }
        sessionID = nil
        if isActive { phase = .idle }
    }

    @ObservationIgnored private var currentGeneration: UUID?

    private func owns(_ generation: UUID) -> Bool { currentGeneration == generation && !Task.isCancelled }

    private func run(transport: any YAWFPhoneRemoteTransport, hooks: Hooks, generation: UUID) async {
        let pairing: YAWFPhoneRemote.Pairing
        do {
            pairing = try await transport.createPhoneRemote()
        } catch {
            if owns(generation) { phase = .ended(Self.message(for: error, starting: true)) }
            return
        }
        guard owns(generation) else {
            try? await transport.endPhoneRemote(pairing.id)
            return
        }
        sessionID = pairing.id
        phase = .waiting(code: pairing.code, expiresAt: pairing.codeExpiresAt)

        var lastSequence = 0
        var published: YAWFPhoneRemote.State?
        var lastPublish = ContinuousClock.now
        var failures = 0
        while owns(generation) {
            do {
                let snapshot = try await transport.phoneRemoteSnapshot(pairing.id, after: lastSequence)
                guard owns(generation) else { return }
                failures = 0
                if snapshot.isPaired {
                    if phase != .paired(controllerName: snapshot.controllerName) {
                        phase = .paired(controllerName: snapshot.controllerName)
                    }
                } else if now() >= pairing.codeExpiresAt {
                    phase = .codeExpired
                    sessionID = nil
                    try? await transport.endPhoneRemote(pairing.id)
                    return
                }
                if now() >= pairing.sessionExpiresAt {
                    phase = .ended("The remote session reached its 12-hour limit. Start a new one to keep using your phone.")
                    sessionID = nil
                    return
                }
                for queued in snapshot.commands.sorted(by: { $0.sequence < $1.sequence }) where queued.sequence > lastSequence {
                    lastSequence = queued.sequence
                    guard let command = queued.command else { continue }
                    lastCommandDescription = Self.describe(command)
                    hooks.apply(command)
                    guard owns(generation) else { return }
                }
                if snapshot.isPaired {
                    let state = hooks.state().bounded()
                    let stale = ContinuousClock.now - lastPublish >= stateRefresh
                    if published.map({ state.differsMeaningfully(from: $0) || stale }) ?? true {
                        try await transport.publishPhoneRemoteState(pairing.id, state: state)
                        published = state
                        lastPublish = .now
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                guard owns(generation) else { return }
                if Self.isTerminal(error) {
                    phase = .ended(Self.message(for: error, starting: false))
                    sessionID = nil
                    return
                }
                failures += 1
                if failures >= 30 {
                    phase = .ended("Lost contact with your YAWF server. Start the remote again when it’s reachable.")
                    sessionID = nil
                    return
                }
            }
            let delay = failures == 0 ? pollInterval : pollInterval * min(5, failures + 1)
            do { try await Task.sleep(for: delay) } catch { return }
        }
    }

    nonisolated static func isTerminal(_ error: any Error) -> Bool {
        switch error {
        case YAWFStreamError.server(404, _), YAWFStreamError.server(403, _),
             YAWFCatalogError.sessionExpired, YAWFCatalogError.accessDenied, YAWFCatalogError.connectionChanged: true
        default: false
        }
    }

    nonisolated static func message(for error: any Error, starting: Bool) -> String {
        switch error {
        case YAWFStreamError.server(404, _): "Your YAWF server ended this remote session."
        case YAWFStreamError.server(429, _): "Too many remote sessions were started recently. Try again later."
        case YAWFCatalogError.sessionExpired: "Your YAWF sign-in expired. Sign in again in Settings, then start the remote."
        case YAWFCatalogError.connectionChanged: "The YAWF server connection changed. Start the remote again."
        case YAWFCatalogError.accessDenied, YAWFStreamError.server(403, _): "This YAWF account can’t use a phone remote."
        default: starting ? "Couldn’t start a remote session on your YAWF server. Check the connection and try again."
            : "The remote session stopped. Start it again to keep using your phone."
        }
    }

    nonisolated static func describe(_ command: YAWFPhoneRemote.Command) -> String {
        switch command {
        case .play: "Play"
        case .pause: "Pause"
        case .close: "Close"
        case .next: "Next episode"
        case .fullscreen: "Fullscreen (choose Expand on Vision Pro instead)"
        case .seekRelative(let seconds): seconds < 0 ? "Back \(Int(-seconds.rounded())) s" : "Forward \(Int(seconds.rounded())) s"
        case .seekAbsolute(let seconds): "Jump to \(Duration.seconds(seconds).formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond)))"
        case .volume(let level): "Volume \(Int((level * 100).rounded()))%"
        case .mute(let muted): muted ? "Mute" : "Unmute"
        }
    }
}
