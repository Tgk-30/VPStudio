import Foundation
import notify
import Testing
@testable import VPStudio

/// C10 (batch 53): a QA path-change event goes through the same
/// `NetworkMonitor.receive(_:)` an NWPathMonitor update does, and nothing
/// listens without the QA launch variable. No network is touched.
@MainActor
@Suite("QA network path hook", .serialized)
struct QANetworkPathHookTests {
    private func state(_ monitor: NetworkMonitor) -> [Bool] {
        [monitor.isConnected, monitor.isExpensive, monitor.allowsArtworkPreloading, monitor.offlineNoticeID != nil]
    }

    @Test func aHookEventEndsWhereASystemPathUpdateEnds() async {
        let viaHook = NetworkMonitor(monitorsSystemPath: false, qaPathHook: true)
        let viaSystem = NetworkMonitor(monitorsSystemPath: false, qaPathHook: false)
        for path in [QANetworkPath.wifi, .cellular, .constrained, .offline, .wifi] {
            NotificationCenter.default.post(name: .qaNetworkPathChange, object: nil, userInfo: ["path": path.rawValue])
            viaSystem.receive(path.snapshot) // what the NWPathMonitor handler calls
            #expect(state(viaHook) == state(viaSystem), "\(path)")
        }
        #expect(viaHook.allowsArtworkPreloading)

        // The Darwin form the Mac posts with `notifyutil -p`.
        notify_post(QANetworkPath.cellular.darwinName)
        let arrived = await waitUntil { viaHook.isExpensive }
        #expect(arrived && !viaHook.allowsArtworkPreloading)
        notify_post(QANetworkPath.wifi.darwinName)
        let back = await waitUntil { viaHook.allowsArtworkPreloading }
        #expect(back)
    }

    @Test func withoutTheQALaunchVariableNothingListens() async {
        #expect(!QANetworkPathHook.isOn, "the test process is not a QA launch with the hook variable")
        let monitor = NetworkMonitor(monitorsSystemPath: false)
        monitor.receive(QANetworkPath.wifi.snapshot)
        NotificationCenter.default.post(name: .qaNetworkPathChange, object: nil, userInfo: ["path": "cellular"])
        notify_post(QANetworkPath.offline.darwinName)
        try? await Task.sleep(for: .milliseconds(200))
        #expect(monitor.isConnected && !monitor.isExpensive && monitor.allowsArtworkPreloading)
    }

    private func waitUntil(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<100 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }
}
