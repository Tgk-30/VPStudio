#if DEBUG && targetEnvironment(simulator)
import Foundation
import os

/// Opt-in executor observations, never response URLs, headers or contents.
enum HTTPBodyDrainDiagnostics {
    struct Event: Sendable, Equatable {
        let startedOnMainThread: Bool
        let finishedOnMainThread: Bool
        let receivedBytes: Int
        let elapsedMilliseconds: Double
    }

    struct Token: Sendable {
        let startedOnMainThread: Bool
        let uptime: TimeInterval
    }

    @TaskLocal static var observer: (@Sendable (Event) -> Void)?
    private static let runtimeEnabled = ProcessInfo.processInfo.environment["VPSTUDIO_QA_HTTP_DRAIN_PROBE"] == "1"
        && ProcessInfo.processInfo.environment["VPSTUDIO_QA_FUNCTIONAL_FIXTURE"] == "1"
    private static let logger = Logger(subsystem: "com.vpstudio", category: "http-body-drain")

    static func begin() -> Token? {
        guard observer != nil || runtimeEnabled else { return nil }
        return Token(startedOnMainThread: Thread.isMainThread, uptime: ProcessInfo.processInfo.systemUptime)
    }

    static func finish(_ token: Token?, receivedBytes: Int) {
        guard let token else { return }
        let event = Event(startedOnMainThread: token.startedOnMainThread,
            finishedOnMainThread: Thread.isMainThread, receivedBytes: receivedBytes,
            elapsedMilliseconds: (ProcessInfo.processInfo.systemUptime - token.uptime) * 1_000)
        observer?(event)
        if runtimeEnabled {
            logger.notice("QA HTTP body drain bytes=\(event.receivedBytes, privacy: .public) startMain=\(event.startedOnMainThread, privacy: .public) endMain=\(event.finishedOnMainThread, privacy: .public) wallMs=\(event.elapsedMilliseconds, privacy: .public)")
        }
    }
}
#endif
