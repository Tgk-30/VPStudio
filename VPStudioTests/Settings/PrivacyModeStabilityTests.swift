#if canImport(UIKit)
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

/// Privacy & Data after a choice: the choices stay where they are, so that a second press in the same place cannot
/// choose another mode. Each check is made at the usual text size and at the largest one.
@Suite("Privacy choices stay in place", .serialized)
@MainActor
struct PrivacyModeStabilityTests {
    private static let sizes: [DynamicTypeSize] = [.large, .accessibility5]

    @MainActor private final class Page {
        let state: AppState
        private let size: DynamicTypeSize
        private(set) var live: SwiftUIViewDiagnosticHost.LiveHost

        private let height: CGFloat

        init(_ state: AppState, size: DynamicTypeSize, height: CGFloat = 1_600) {
            self.state = state
            self.size = size
            self.height = height
            live = Self.host(state, size, height)
        }

        private static func host(_ state: AppState, _ size: DynamicTypeSize, _ height: CGFloat) -> SwiftUIViewDiagnosticHost.LiveHost {
            SwiftUIViewDiagnosticHost.LiveHost(NavigationStack { PrivacyModeSettingsView() }.environment(state)
                .environment(\.dynamicTypeSize, size), width: 1_100, height: height)
        }

        /// Back, and in again.
        func reopen() async {
            live.close()
            live = Self.host(state, size, height)
            _ = await SwiftUIViewDiagnosticHost.waitUntil { self.frames.count == 3 && self.chosen.count == 1 }
        }

        private var rows: [(mode: NetworkMode, element: NSObject)] {
            SwiftUIViewDiagnosticHost.elements(live.rootView).compactMap { element in
                guard element.accessibilityTraits.contains(.button),
                      let mode = NetworkMode.allCases.first(where: { (element.accessibilityLabel ?? "").hasPrefix($0.title) })
                else { return nil }
                return (mode, element)
            }
        }
        var frames: [NetworkMode: CGRect] {
            Dictionary(rows.map { ($0.mode, $0.element.accessibilityFrame) }, uniquingKeysWith: { first, _ in first })
        }
        var chosen: [NetworkMode] { rows.filter { $0.element.accessibilityTraits.contains(.selected) }.map(\.mode) }
        func says(_ words: String) -> Bool { live.accessibleText().contains { $0.contains(words) } }

        /// Presses whatever is at `point` now, as a hand that has not moved does.
        @discardableResult func press(at point: CGPoint) -> NetworkMode? {
            guard let row = rows.first(where: { $0.element.accessibilityFrame.contains(point) }) else { return nil }
            _ = row.element.accessibilityActivate()
            return row.mode
        }
    }

    private func page(size: DynamicTypeSize, height: CGFloat = 1_600, database: DatabaseManager, in sandbox: ResetSandbox) async throws -> Page {
        let state = IsolatedAppState.make(database: database)
        state.resetDependencies = sandbox.dependencies
        state.networkModeRetryDelay = .seconds(600)
        await state.refreshNetworkMode()
        let page = Page(state, size: size, height: height)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { page.frames.count == 3 }, "\(page.live.accessibleText())")
        return page
    }

    private func settle() async { try? await Task.sleep(for: .milliseconds(200)) }

    /// The places are read once: what is judged is what is printed.
    private func expectUnmoved(_ page: Page, _ before: [NetworkMode: CGRect], _ moment: String = "",
                               sourceLocation: SourceLocation = #_sourceLocation) {
        let now = page.frames
        let stays = now.count == 3 && now.allSatisfy { mode, frame in
            guard let old = before[mode] else { return false }
            return abs(frame.minY - old.minY) < 0.5 && abs(frame.maxY - old.maxY) < 0.5
        }
        #expect(stays, "\(moment): from \(before) to \(now)", sourceLocation: sourceLocation)
    }

    @Test(.timeLimit(.minutes(2)), arguments: sizes, [NetworkMode.offline, .fullLocal, .standard])
    func aRepeatedPressStaysOnTheChosenMode(size: DynamicTypeSize, mode: NetworkMode) async throws {
        let sandbox = try ResetSandbox()
        defer { sandbox.close() }
        let database = try await UnreadableChoiceTests.database()
        let other: NetworkMode = mode == .standard ? .offline : .standard
        try await database.setSetting(key: SettingsKeys.networkMode, value: other.rawValue)
        let page = try await page(size: size, database: database, in: sandbox)
        defer { page.live.close() }
        await settle()
        #expect(page.chosen == [other])
        let before = page.frames
        let point = CGPoint(x: try #require(before[mode]).midX, y: try #require(before[mode]).midY)
        for press in 1...3 {
            #expect(page.press(at: point) == mode, "press \(press) reached another choice")
            #expect(await SwiftUIViewDiagnosticHost.waitUntil { page.chosen == [mode] && page.says("\(mode.title) is on.") },
                    "press \(press): \(page.live.accessibleText())")
            await settle()
            expectUnmoved(page, before, "press \(press)")
        }
        #expect(page.state.network.known == mode)
        #expect(try await database.getSetting(key: SettingsKeys.networkMode) == mode.rawValue)
        // What the mode lets through, from the policy itself and not from the page.
        for category in NetworkCategory.allCases {
            let isOpen = mode == .standard || (mode == .fullLocal && ![.ai, .sync, .environments].contains(category))
            #expect(NetworkModePolicy.allows(category, mode: page.state.network.mode, host: "203.0.113.9") == isOpen, "\(category)")
        }
        await page.reopen()
        #expect(page.chosen == [mode])
        #expect(page.says("\(mode.title) is on."))
        expectUnmoved(page, before, "after Back and in again")
    }

    /// The disk takes its time. The old mode stays marked and in force until the new one is saved.
    @Test(.timeLimit(.minutes(2)), arguments: sizes)
    func aSlowSaveMovesNothingAndTakesOnePress(size: DynamicTypeSize) async throws {
        let sandbox = try ResetSandbox()
        defer { sandbox.close() }
        let database = try await UnreadableChoiceTests.database()
        let page = try await page(size: size, database: database, in: sandbox)
        defer { page.live.close() }
        await settle()
        let before = page.frames
        func middle(_ mode: NetworkMode) throws -> CGPoint {
            let frame = try #require(before[mode])
            return CGPoint(x: frame.midX, y: frame.midY)
        }
        let release = DispatchSemaphore(value: 0)
        let (held, isHeld) = AsyncStream<Void>.makeStream()
        let busy = Task.detached {
            try await database.writeInTransaction { _ in
                isHeld.yield()
                _ = release.wait(timeout: .now() + 30)
            }
        }
        for await _ in held { break }
        #expect(page.press(at: try middle(.offline)) == .offline)
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { page.says("Saving Offline…") }, "\(page.live.accessibleText())")
        #expect(page.chosen == [.standard] && page.state.network.known == .standard)
        expectUnmoved(page, before, "while saving")
        // The same place again, and another choice, while the first is being saved.
        #expect(page.press(at: try middle(.offline)) == .offline)
        page.press(at: try middle(.fullLocal))
        release.signal()
        try await busy.value
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { page.chosen == [.offline] && page.says("Offline is on.") })
        await settle()
        #expect(page.chosen == [.offline] && page.state.network.known == .offline)
        expectUnmoved(page, before, "after the save")
        #expect(page.press(at: try middle(.offline)) == .offline)
        await settle()
        #expect(page.state.network.known == .offline)
    }

    /// Back during a slow save, and in again: the new page knows of the save, takes no other choice meanwhile, and
    /// shows how it ended.
    @Test(.timeLimit(.minutes(2)), arguments: sizes, [true, false])
    func aPageOpenedDuringASaveShowsHowItEnds(size: DynamicTypeSize, succeeds: Bool) async throws {
        let sandbox = try ResetSandbox()
        defer { sandbox.close() }
        let database = try await UnreadableChoiceTests.database()
        let page = try await page(size: size, database: database, in: sandbox)
        defer { page.live.close() }
        await settle()
        let before = page.frames
        let offline = try #require(before[.offline]), local = try #require(before[.fullLocal])
        let release = DispatchSemaphore(value: 0)
        let (held, isHeld) = AsyncStream<Void>.makeStream()
        let busy = Task.detached {
            try await database.writeInTransaction { db in
                if !succeeds { try db.execute(sql: UnreadableChoiceTests.away) }
                isHeld.yield()
                _ = release.wait(timeout: .now() + 30)
            }
        }
        for await _ in held { break }
        #expect(page.press(at: CGPoint(x: offline.midX, y: offline.midY)) == .offline)
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { page.says("Saving Offline…") })
        await page.reopen()
        #expect(page.says("Saving Offline…") && page.chosen == [.standard], "\(page.live.accessibleText())")
        #expect(page.press(at: CGPoint(x: local.midX, y: local.midY)) == .fullLocal)
        await settle()
        #expect(page.says("Saving Offline…"))
        expectUnmoved(page, before, "in again")
        release.signal()
        try await busy.value
        let mode: NetworkMode = succeeds ? .offline : .standard
        let line = succeeds ? "Offline is on." : "Couldn’t save the privacy mode. Standard stays on. Try again."
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { page.chosen == [mode] && page.says(line) },
                "\(page.live.accessibleText())")
        await settle()
        #expect(page.chosen == [mode] && page.says(line) && page.state.network.known == mode)
        expectUnmoved(page, before, "after the save")
    }

    @Test(.timeLimit(.minutes(2)), arguments: sizes)
    func aFailedSaveKeepsTheModeAndSaysSo(size: DynamicTypeSize) async throws {
        let sandbox = try ResetSandbox()
        defer { sandbox.close() }
        let database = try await UnreadableChoiceTests.database()
        try await database.setSetting(key: SettingsKeys.networkMode, value: NetworkMode.offline.rawValue)
        let page = try await page(size: size, database: database, in: sandbox)
        defer { page.live.close() }
        await settle()
        let before = page.frames
        let frame = try #require(before[.fullLocal])
        let point = CGPoint(x: frame.midX, y: frame.midY)
        try await database.writeInTransaction { try $0.execute(sql: UnreadableChoiceTests.away) }
        for _ in 1...2 {
            #expect(page.press(at: point) == .fullLocal)
            #expect(await SwiftUIViewDiagnosticHost.waitUntil { page.says("Couldn’t save the privacy mode. Offline stays on. Try again.") },
                    "\(page.live.accessibleText())")
            await settle()
            #expect(page.chosen == [.offline] && page.state.network.known == .offline)
            #expect(!page.says("is on."))
            expectUnmoved(page, before, "after the failure")
        }
        try await database.writeInTransaction { try $0.execute(sql: "ALTER TABLE fixture_unreadable_settings RENAME TO app_settings") }
        #expect(page.press(at: point) == .fullLocal)
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { page.chosen == [.fullLocal] && page.says("Full Local is on.") })
        #expect(page.state.network.known == .fullLocal && !page.says("Couldn’t save"))
        expectUnmoved(page, before)
    }

    /// In a low window the last choice is pressed with the page scrolled down. The answer has to be in view there, and
    /// must not lie over the choice: it stands at the window's lower edge, outside what scrolls.
    @Test(.timeLimit(.minutes(2)), arguments: sizes)
    func theAnswerIsInViewWhereverThePageIsScrolled(size: DynamicTypeSize) async throws {
        let sandbox = try ResetSandbox()
        defer { sandbox.close() }
        let database = try await UnreadableChoiceTests.database()
        let page = try await page(size: size, height: 600, database: database, in: sandbox)
        defer { page.live.close() }
        await settle()
        let root = page.live.rootView
        func answer(_ words: String) throws -> CGRect {
            let elements = SwiftUIViewDiagnosticHost.elements(root)
            return try #require(elements.first { ($0.accessibilityLabel ?? "").contains(words) }?.accessibilityFrame)
        }
        let window = root.convert(root.bounds, to: nil)
        let rest = try answer("Standard is on.")
        #expect(rest.minY > window.midY && rest.maxY <= window.maxY, "\(rest) in \(window)")
        let before = page.frames
        let offline = try #require(before[.offline])
        try await database.writeInTransaction { try $0.execute(sql: UnreadableChoiceTests.away) }
        page.press(at: CGPoint(x: offline.midX, y: offline.midY))
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { page.says("Couldn’t save the privacy mode. Standard stays on.") })
        await settle()
        let failed = try answer("Couldn’t save")
        #expect(abs(failed.minY - rest.minY) < 0.5 && failed.maxY <= window.maxY, "from \(rest) to \(failed)")
        expectUnmoved(page, before, "after the failure")
        // The end of the page can be scrolled clear of it.
        func scrollView(_ view: UIView) -> UIScrollView? {
            (view as? UIScrollView) ?? view.subviews.lazy.compactMap(scrollView).first
        }
        let scroll = try #require(scrollView(root))
        #expect(scroll.adjustedContentInset.bottom >= window.maxY - rest.minY, "\(scroll.adjustedContentInset)")
    }

    /// The mode could not be read when the page opened. The choice clears that line here and on the card above the
    /// page; neither lets the choices move up.
    @Test(.timeLimit(.minutes(2)), arguments: sizes)
    func theLineForAnUnreadModeLeavesItsRoom(size: DynamicTypeSize) async throws {
        let sandbox = try ResetSandbox()
        defer { sandbox.close() }
        let database = try await UnreadableChoiceTests.database()
        try await database.writeInTransaction { try $0.execute(sql: UnreadableChoiceTests.away) }
        let page = try await page(size: size, database: database, in: sandbox)
        defer { page.live.close() }
        await settle()
        #expect(page.says("couldn’t read your privacy mode") && page.chosen.isEmpty)
        let before = page.frames
        let frame = try #require(before[.standard])
        let point = CGPoint(x: frame.midX, y: frame.midY)
        try await database.writeInTransaction { try $0.execute(sql: "ALTER TABLE fixture_unreadable_settings RENAME TO app_settings") }
        for _ in 1...2 {
            #expect(page.press(at: point) == .standard)
            #expect(await SwiftUIViewDiagnosticHost.waitUntil { page.chosen == [.standard] && page.says("Standard is on.") })
            await settle()
            expectUnmoved(page, before)
        }
        #expect(page.state.networkModeNotice == nil)
    }

    /// The same in the main window: Settings stays where it is when the card for an unread mode goes away.
    @Test(.timeLimit(.minutes(2)))
    func settingsStaysInPlaceWhenTheMainWindowsCardGoes() async throws {
        let sandbox = try ResetSandbox()
        defer { sandbox.close() }
        let database = try await UnreadableChoiceTests.database()
        try await database.writeInTransaction { try $0.execute(sql: UnreadableChoiceTests.away) }
        let state = IsolatedAppState.make(database: database)
        state.resetDependencies = sandbox.dependencies
        state.networkModeRetryDelay = .seconds(600)
        state.isBootstrapping = false
        await state.refreshNetworkMode()
        state.selectedTab = .settings
        let live = SwiftUIViewDiagnosticHost.LiveHost(ContentView(disablesAutomaticTasks: true).environment(state),
                                                      width: 1_280, height: 800)
        defer { live.close() }
        func says(_ words: String) -> Bool { live.accessibleText().contains { $0.contains(words) } }
        /// Where the page's own buttons are.
        func places() -> [String: CGFloat] {
            Dictionary(SwiftUIViewDiagnosticHost.elements(live.rootView).filter {
                $0.accessibilityTraits.contains(.button) && $0.accessibilityLabel?.isEmpty == false && $0.accessibilityLabel != "Try Again"
            }.map { ($0.accessibilityLabel ?? "", $0.accessibilityFrame.minY) }, uniquingKeysWith: { first, _ in first })
        }
        /// The furthest any of them has moved.
        func shift(from before: [String: CGFloat]) -> CGFloat {
            let now = places()
            return before.compactMap { label, y in now[label].map { abs($0 - y) } }.max() ?? .infinity
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(20)) { says("Privacy mode can’t be read") && places().count > 2 },
                     "\(live.accessibleText())")
        // The page's own loading moves its rows too: wait for that to end.
        var before = places()
        var isStill = false
        for _ in 1...40 where !isStill {
            try await Task.sleep(for: .milliseconds(500))
            let now = places()
            isStill = now == before && !says("Refreshing…")
            before = now
        }
        try #require(isStill, "\(live.accessibleText())")
        try await database.writeInTransaction { try $0.execute(sql: "ALTER TABLE fixture_unreadable_settings RENAME TO app_settings") }
        try await state.chooseNetworkMode(.offline)
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { !says("Privacy mode can’t be read") }, "\(live.accessibleText())")
        await settle()
        #expect(shift(from: before) < 0.5, "the page moved from \(before) to \(places())")
    }
}
#endif
