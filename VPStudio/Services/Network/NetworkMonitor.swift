import Foundation
import Network
import Observation
#if DEBUG
import notify
#endif

@Observable
@MainActor
final class NetworkMonitor {
    /// One network path as the app reads it. The system monitor and the QA
    /// path hook both deliver these to `receive(_:)`.
    struct PathSnapshot: Equatable, Sendable {
        var isConnected: Bool
        var isExpensive: Bool
        var isConstrained: Bool
    }

    private(set) var isConnected: Bool = true
    private(set) var isExpensive: Bool = false
    // The optimistic initial connection state is for the UI, not permission
    // to fetch anything in the background before the first path arrives.
    private(set) var allowsArtworkPreloading = false
    private(set) var offlineNoticeID: UUID?
    private let monitor: NWPathMonitor
    private let queue: DispatchQueue
    #if DEBUG
    @ObservationIgnored private let qaHook: QANetworkPathHook?
    #endif

    init(monitorsSystemPath: Bool = true, qaPathHook: Bool? = nil) {
        monitor = NWPathMonitor()
        queue = DispatchQueue(label: "com.vpstudio.network-monitor")
        #if DEBUG
        qaHook = (qaPathHook ?? QANetworkPathHook.isOn) ? QANetworkPathHook() : nil
        #endif
        if monitorsSystemPath { startMonitoring() }
        #if DEBUG
        qaHook?.start { [weak self] path in self?.receiveQAPath(path) }
        #endif
    }

    deinit {
        monitor.cancel()
    }

    private func startMonitoring() {
        monitor.pathUpdateHandler = { [weak self] path in
            let snapshot = PathSnapshot(isConnected: path.status == .satisfied, isExpensive: path.isExpensive,
                                        isConstrained: path.isConstrained)
            Task { @MainActor [weak self] in self?.receive(snapshot) }
        }
        monitor.start(queue: queue)
    }

    /// Every path change, from the system or the QA hook, arrives here.
    func receive(_ path: PathSnapshot) {
        observePath(isConnected: path.isConnected, isExpensive: path.isExpensive, isConstrained: path.isConstrained)
    }

    func observePath(isConnected connected: Bool, isExpensive: Bool, isConstrained: Bool = false) {
        if connected != isConnected {
            isConnected = connected
            offlineNoticeID = connected ? nil : UUID()
        }
        self.isExpensive = isExpensive
        allowsArtworkPreloading = connected && !isExpensive && !isConstrained
    }

    @discardableResult
    func dismissOfflineNotice(_ expectedID: UUID) -> Bool {
        // A retired window or a tap delayed through reconnection cannot
        // dismiss an unrelated outage.
        guard !isConnected, offlineNoticeID == expectedID else { return false }
        offlineNoticeID = nil
        return true
    }

    #if DEBUG
    private func receiveQAPath(_ path: QANetworkPath) {
        receive(path.snapshot)
        let line = "VPSTUDIO_QA_NETWORK_PATH path=\(path.rawValue) connected=\(isConnected ? 1 : 0)"
            + " expensive=\(isExpensive ? 1 : 0) constrained=\(path.snapshot.isConstrained ? 1 : 0)"
            + " preloading=\(allowsArtworkPreloading ? 1 : 0)\n"
        FileHandle.standardError.write(Data(line.utf8))
    }
    #endif
}

#if DEBUG
/// QA only (C10): a simulated network path change, delivered through the same
/// `NetworkMonitor.receive(_:)` a real NWPathMonitor update goes through. The
/// Mac's network is never touched. Armed by `VPSTUDIO_QA_NETWORK_PATH_HOOK=1`
/// in a QA launch; compiled out of release builds.
enum QANetworkPath: String, CaseIterable, Sendable {
    case wifi, cellular, constrained, offline

    var snapshot: NetworkMonitor.PathSnapshot {
        switch self {
        case .wifi: .init(isConnected: true, isExpensive: false, isConstrained: false)
        case .cellular: .init(isConnected: true, isExpensive: true, isConstrained: false)
        case .constrained: .init(isConnected: true, isExpensive: false, isConstrained: true)
        case .offline: .init(isConnected: false, isExpensive: false, isConstrained: false)
        }
    }

    /// Posted from the Mac: `xcrun simctl spawn <udid> notifyutil -p <name>`.
    var darwinName: String { "com.tgk30.VPStudio.qa.network.\(rawValue)" }
}

extension Notification.Name {
    /// In-process form for a press driver: `userInfo["path"]` is a `QANetworkPath` raw value.
    static let qaNetworkPathChange = Notification.Name("VPStudioQANetworkPathChange")
}

@MainActor
final class QANetworkPathHook {
    static let isOn = QARuntimeOptions.isEnabled
        && QARuntimeOptions.environment.value("VPSTUDIO_QA_NETWORK_PATH_HOOK") == "1"

    private var tokens: [Int32] = []
    private var observer: NSObjectProtocol?

    func start(_ deliver: @escaping @MainActor (QANetworkPath) -> Void) {
        for path in QANetworkPath.allCases {
            var token: Int32 = 0
            let status = notify_register_dispatch(path.darwinName, &token, DispatchQueue.main) { _ in
                MainActor.assumeIsolated { deliver(path) }
            }
            if status == NOTIFY_STATUS_OK { tokens.append(token) }
        }
        observer = NotificationCenter.default.addObserver(forName: .qaNetworkPathChange, object: nil, queue: .main) { note in
            guard let raw = note.userInfo?["path"] as? String, let path = QANetworkPath(rawValue: raw) else { return }
            MainActor.assumeIsolated { deliver(path) }
        }
        FileHandle.standardError.write(Data("VPSTUDIO_QA_NETWORK_PATH_HOOK armed\n".utf8))
    }

    // Lives as long as its monitor, which is the app's for the whole launch.
}
#endif
