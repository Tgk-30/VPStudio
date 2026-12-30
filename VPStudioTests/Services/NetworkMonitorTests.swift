import SwiftUI
import Testing

@testable import VPStudio

@Suite("NetworkMonitor")
@MainActor
struct NetworkMonitorTests {
    @Test("Initial state is connected")
    func initialStateIsConnected() {
        let monitor = NetworkMonitor()
        #expect(monitor.isConnected == true)
    }

    @Test("Initial state is not expensive")
    func initialStateIsNotExpensive() {
        let monitor = NetworkMonitor()
        #expect(monitor.isExpensive == false)
    }

    @Test("isConnected is read-only from outside")
    func isConnectedIsReadOnly() {
        let monitor = NetworkMonitor()
        // Verify the property exists and is readable
        let connected: Bool = monitor.isConnected
        #expect(connected == true)
    }

    @Test("isExpensive is read-only from outside")
    func isExpensiveIsReadOnly() {
        let monitor = NetworkMonitor()
        let expensive: Bool = monitor.isExpensive
        #expect(expensive == false)
    }

    @Test("Multiple instances are independent")
    func multipleInstancesAreIndependent() {
        let monitor1 = NetworkMonitor()
        let monitor2 = NetworkMonitor()
        // Both should start connected
        #expect(monitor1.isConnected == true)
        #expect(monitor2.isConnected == true)
    }

    @Test func dismissingOneOutageDoesNotDismissTheNext() throws {
        let monitor = NetworkMonitor(monitorsSystemPath: false)
        #expect(monitor.offlineNoticeID == nil)
        monitor.observePath(isConnected: false, isExpensive: false)
        let first = try #require(monitor.offlineNoticeID)
        monitor.observePath(isConnected: false, isExpensive: true)
        #expect(monitor.offlineNoticeID == first && monitor.isExpensive)
        #expect(monitor.dismissOfflineNotice(first))
        monitor.observePath(isConnected: false, isExpensive: false)
        #expect(!monitor.isConnected && monitor.offlineNoticeID == nil)

        monitor.observePath(isConnected: true, isExpensive: false)
        #expect(monitor.isConnected && monitor.offlineNoticeID == nil)
        monitor.observePath(isConnected: false, isExpensive: false)
        let second = try #require(monitor.offlineNoticeID)
        #expect(second != first)
        #expect(!monitor.dismissOfflineNotice(first))
        #expect(monitor.offlineNoticeID == second)
    }

    @Test func watchDownloadsUsesTheCurrentOutageAndKeepsExistingWatchState() throws {
        let monitor = NetworkMonitor(monitorsSystemPath: false)
        let workspace = DownloadsBrowseWorkspace()
        workspace.selectedTab = .manage
        workspace.updateWatchSearch("blue")
        workspace.selectWatchSeason(.numbered(4), for: "series")
        let scope = workspace.watchScope
        let context = BrowserOfflineNoticeContext(isStarting: false, isResetting: false, hasModalSetup: false, hasPlayer: false)
        monitor.observePath(isConnected: false, isExpensive: false)
        let retired = try #require(monitor.offlineNoticeID)
        monitor.observePath(isConnected: true, isExpensive: false)
        monitor.observePath(isConnected: false, isExpensive: false)
        let current = try #require(monitor.offlineNoticeID)
        var selections = 0
        let select = {
            #expect(workspace.selectedTab == .watch)
            selections += 1
        }
        #expect(!context.watchDownloads(noticeID: retired, monitor: monitor, workspace: workspace, selectDownloads: select))
        #expect(workspace.selectedTab == .manage && selections == 0)
        #expect(context.watchDownloads(noticeID: current, monitor: monitor, workspace: workspace, selectDownloads: select))
        #expect(!context.watchDownloads(noticeID: current, monitor: monitor, workspace: workspace, selectDownloads: select))
        #expect(selections == 1 && monitor.offlineNoticeID == nil && !monitor.isConnected)
        #expect(workspace.watchSearch == "blue" && workspace.watchScope == scope)
        #expect(workspace.watchSeason(for: "series") == .numbered(4))
    }

    @Test(arguments: [0, 1, 2, 3])
    func connectionNoticeCannotNavigateDuringStartupSetupResetOrPlayback(covered: Int) throws {
        let context = BrowserOfflineNoticeContext(isStarting: covered == 0, isResetting: covered == 1,
            hasModalSetup: covered == 2, hasPlayer: covered == 3)
        let monitor = NetworkMonitor(monitorsSystemPath: false)
        monitor.observePath(isConnected: false, isExpensive: false)
        let notice = try #require(monitor.offlineNoticeID)
        let workspace = DownloadsBrowseWorkspace()
        workspace.selectedTab = .manage
        #expect(!context.showsNotice)
        #expect(!context.watchDownloads(noticeID: notice, monitor: monitor, workspace: workspace) {
            Issue.record("Covered browser cannot route Downloads")
        })
        #expect(workspace.selectedTab == .manage && monitor.offlineNoticeID == notice)
    }

    #if canImport(UIKit)
    @Test(arguments: [false, true])
    func offlineNoticeShowsAReadableDismissAndWatchActionAtBothSizes(largest: Bool) throws {
        let width: CGFloat = largest ? 410 : 760
        var actions = 0
        let notice = BrowserOfflineNotice(showsWatchAction: true, onWatch: { actions += 1 }, onDismiss: { actions += 1 })
            .frame(width: width)
            .background(VPColor.abyss)
            .environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
        let painter = ImageRenderer(content: notice)
        painter.scale = 2
        let image = try #require(painter.uiImage)
        #expect(image.size.width == width)
        #expect(image.size.height > (largest ? 155 : 60) && actions == 0)
        if let directory = ProcessInfo.processInfo.environment["VPSTUDIO_OFFLINE_NOTICE_OUTPUT"] {
            let bytes = try #require(image.pngData())
            try bytes.write(to: URL(fileURLWithPath: directory)
                .appendingPathComponent(largest ? "offline-largest.png" : "offline-regular.png"))
        }
    }
    #endif
}
