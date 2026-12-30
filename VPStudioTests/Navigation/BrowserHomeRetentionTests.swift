import CoreGraphics
import Observation
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

// Home stays mounted, hidden, while another tab is in front (`BrowserHomeRetention`),
// so returning to it no longer rebuilds its view tree. Three layers here:
//   1. the policy, as a table of plain values;
//   2. the two hosts mounted with stand-in pages, for what "hidden" has to mean
//      (state kept, nothing to press, focus or read out, no artwork demand);
//   3. the real Home mounted on a stub catalogue, for what it does while hidden
//      and on return.
// The probes log what SwiftUI did; UIKit takes views in and out of the window, and
// updates labels, a moment later (run 89, under heavy load). So anything read from the
// window is waited for, never checked in the same instant as a line in the log.
// What none of this shows: the time saved (that is the bench's measurement), or
// how a hidden Home behaves under gaze on a headset.

// MARK: 1. Policy

@Suite("Home kept behind another tab")
struct BrowserHomeRetentionTests {
    private static let otherTabs: [SidebarTab] = [.search, .library, .calendar, .downloads, .environments, .settings]

    /// A policy whose Home has been in front once.
    private func afterHomeWasInFront(isEnabled: Bool = true) -> BrowserHomeRetention {
        var retention = BrowserHomeRetention(isEnabled: isEnabled)
        retention.shown(retention.host(selected: .discover, homeIsAtRoot: true, isResetting: false))
        return retention
    }

    @Test func homeInFrontIsMountedWhateverElseIsTrue() {
        for enabled in [true, false] {
            for atRoot in [true, false] {
                for resetting in [true, false] {
                    let retention = BrowserHomeRetention(isEnabled: enabled)
                    #expect(retention.host(selected: .discover, homeIsAtRoot: atRoot, isResetting: resetting) == .inFront)
                }
            }
        }
    }

    @Test func leavingAnIdleHomeKeepsItHiddenBehindEveryOtherTab() {
        let retention = afterHomeWasInFront()
        for tab in Self.otherTabs {
            #expect(retention.host(selected: tab, homeIsAtRoot: true, isResetting: false) == .hidden, "\(tab)")
        }
    }

    @Test func anAppOpenedOnAnotherTabMountsNoHome() {
        var retention = BrowserHomeRetention(isEnabled: true)
        let first = retention.host(selected: .library, homeIsAtRoot: true, isResetting: false)
        #expect(first == .absent)
        retention.shown(first)
        #expect(retention.host(selected: .settings, homeIsAtRoot: true, isResetting: false) == .absent)
    }

    @Test func leavingFromAPushedPageOrDuringAResetTearsHomeDownAsBefore() {
        let retention = afterHomeWasInFront()
        #expect(retention.host(selected: .library, homeIsAtRoot: false, isResetting: false) == .absent)
        #expect(retention.host(selected: .library, homeIsAtRoot: true, isResetting: true) == .absent)
    }

    /// A route set for Home from somewhere else while it is hidden drops it, and it
    /// is not quietly rebuilt out of sight once that route is cleared again.
    @Test func aHomeThatWentAbsentStaysAbsentUntilItIsInFrontAgain() {
        var retention = afterHomeWasInFront()
        retention.shown(retention.host(selected: .library, homeIsAtRoot: true, isResetting: false))
        let withRoute = retention.host(selected: .library, homeIsAtRoot: false, isResetting: false)
        #expect(withRoute == .absent)
        retention.shown(withRoute)
        #expect(retention.host(selected: .library, homeIsAtRoot: true, isResetting: false) == .absent)
        #expect(retention.host(selected: .calendar, homeIsAtRoot: true, isResetting: false) == .absent)

        retention.shown(retention.host(selected: .discover, homeIsAtRoot: true, isResetting: false))
        #expect(retention.host(selected: .library, homeIsAtRoot: true, isResetting: false) == .hidden)
    }

    @Test func movingBetweenOtherTabsLeavesAHiddenHomeAlone() {
        var retention = afterHomeWasInFront()
        for tab in Self.otherTabs + Self.otherTabs.reversed() {
            let host = retention.host(selected: tab, homeIsAtRoot: true, isResetting: false)
            #expect(host == .hidden, "\(tab)")
            retention.shown(host)
        }
    }

    @Test func memoryPressureDropsAHiddenHomeAndLeavesOneInFrontAlone() {
        var hidden = afterHomeWasInFront()
        hidden.shown(hidden.host(selected: .library, homeIsAtRoot: true, isResetting: false))
        hidden.release(selected: .library)
        #expect(hidden.host(selected: .library, homeIsAtRoot: true, isResetting: false) == .absent)

        var inFront = afterHomeWasInFront()
        inFront.release(selected: .discover)
        #expect(inFront.host(selected: .discover, homeIsAtRoot: true, isResetting: false) == .inFront)
        #expect(inFront.host(selected: .library, homeIsAtRoot: true, isResetting: false) == .hidden)
    }

    /// Leave Home with a sheet open, come back: the hidden Home is dropped (its sheet
    /// and every presentation flag go with it), and the return builds a new one.
    @Test func leavingWithSomethingPresentedDropsHomeSoTheNextVisitStartsClean() {
        var retention = afterHomeWasInFront()
        // The body has already hidden Home in the update that changed the tab.
        let hidden = retention.host(selected: .library, homeIsAtRoot: true, isResetting: false)
        #expect(hidden == .hidden)
        retention.shown(hidden)
        // One update later the window is found to be presenting.
        retention.release(selected: .library)
        let dropped = retention.host(selected: .library, homeIsAtRoot: true, isResetting: false)
        #expect(dropped == .absent)
        retention.shown(dropped)
        // Back on Home: in front, built from nothing because nothing was kept.
        #expect(!retention.isMounted)
        #expect(retention.host(selected: .discover, homeIsAtRoot: true, isResetting: false) == .inFront)
    }

    @Test func theLaunchSwitchRestoresARebuildOnEveryReturn() {
        let retention = afterHomeWasInFront(isEnabled: false)
        for tab in Self.otherTabs {
            #expect(retention.host(selected: tab, homeIsAtRoot: true, isResetting: false) == .absent, "\(tab)")
        }
    }

    @Test func theSwitchIsOnUnlessALaunchSaysZero() {
        func keeps(_ values: [String: String]) -> Bool {
            QARuntimeOptions.keepsHomeMounted(from: QARuntimeOptions.EnvironmentSnapshot(values))
        }
        #expect(keeps([:]))
        #expect(keeps(["VPSTUDIO_QA_KEEP_HOME": "1"]))
        #expect(keeps(["VPSTUDIO_QA_KEEP_HOME": ""]))
        #expect(!keeps(["VPSTUDIO_QA_KEEP_HOME": "0"]))
        #expect(!keeps(["VPSTUDIO_QA_KEEP_HOME": " 0\n"]))
        #expect(!keeps(["SIMCTL_CHILD_VPSTUDIO_QA_KEEP_HOME": "0"]))
        #expect(keeps(["VPSTUDIO_QA_KEEP_HOMES": "0"]), "a near-miss name changes nothing")
    }

    @Test func aHiddenHomeIsKeptFiveMinutesUnlessALaunchSaysOtherwise() {
        func seconds(_ values: [String: String]) -> Double? {
            QARuntimeOptions.keptHomeSeconds(from: QARuntimeOptions.EnvironmentSnapshot(values))
        }
        #expect(seconds([:]) == nil)
        #expect(seconds(["VPSTUDIO_QA_KEEP_HOME_SECONDS": "20"]) == 20)
        #expect(seconds(["SIMCTL_CHILD_VPSTUDIO_QA_KEEP_HOME_SECONDS": " 2.5 "]) == 2.5)
        for refused in ["0", "-5", "soon", "", "nan", "inf"] {
            #expect(seconds(["VPSTUDIO_QA_KEEP_HOME_SECONDS": refused]) == nil, "\(refused)")
        }
        // No launch variable in the test process: the limit is the five minutes the app ships with.
        if QARuntimeOptions.keptHomeSeconds == nil { #expect(BrowserHomeRetention.hiddenLimit == .seconds(300)) }
    }

    @Test func aHiddenHomeIsToldEverythingUnlessAMeasurementLeavesSomethingOut() {
        func leavesOut(_ value: String?) -> Set<BrowserHiddenHostSignal> {
            QARuntimeOptions.hiddenHomeLeavesOut(from: QARuntimeOptions.EnvironmentSnapshot(
                value.map { ["VPSTUDIO_QA_KEEP_HOME_PLAIN": $0] } ?? [:]))
        }
        for nothing in [nil, "", "0", "yes", "focus"] { #expect(leavesOut(nothing).isEmpty, "\(nothing ?? "unset")") }
        #expect(leavesOut("1") == [.front, .artwork, .disabled])
        #expect(leavesOut("disabled") == [.disabled])
        #expect(leavesOut(" artwork, front ") == [.artwork, .front])
    }

    @MainActor @Test func aFilmOrARoomIsWhenMemoryMatters() {
        let state = IsolatedAppState.make()
        #expect(!BrowserHomeRetention.memoryMatters(state))
        state.isImmersiveSpaceOpen = true
        #expect(BrowserHomeRetention.memoryMatters(state))
        state.isImmersiveSpaceOpen = false
        state.isImmersiveTransitionInFlight = true
        #expect(BrowserHomeRetention.memoryMatters(state))
        state.isImmersiveTransitionInFlight = false
        state.activePlayerSession = PlayerSessionRequest(stream: Fixtures.stream(), mediaTitle: "Test", mediaId: "tt123")
        #expect(BrowserHomeRetention.memoryMatters(state))
        state.activePlayerSession = nil
        #expect(!BrowserHomeRetention.memoryMatters(state))
    }

    @MainActor @Test func homeIsAtItsRootOnlyWithNothingPushed() {
        let state = IsolatedAppState.make()
        let model = state.discoverViewModel
        #expect(BrowserHomeRetention.homeIsAtRoot(state, model: model))

        state.discoverCollectionSelection = .popularMovies
        #expect(!BrowserHomeRetention.homeIsAtRoot(state, model: model))
        state.discoverCollectionSelection = nil
        #expect(BrowserHomeRetention.homeIsAtRoot(state, model: model))

        let preview = MediaPreview(id: "movie-tmdb-9001", type: .movie, title: "Fixture", year: 2026,
                                   posterPath: "/kept-home-poster.jpg", backdropPath: "/kept-home-backdrop.jpg", tmdbId: 9_001)
        state.discoverDetailRoute = DiscoverNavigationPolicy.browseRoute(for: preview)
        #expect(!BrowserHomeRetention.homeIsAtRoot(state, model: model))
        state.discoverDetailRoute = nil
        #expect(BrowserHomeRetention.homeIsAtRoot(state, model: model))
    }

    @MainActor @Test func aWindowWithNothingPresentedIsNotPresenting() {
        #expect(!BrowserHomeRetention.isPresenting(in: nil))
    }
}

// MARK: 2. The two hosts, with stand-in pages

@MainActor @Observable
private final class ProbeLog {
    struct Home: Equatable {
        var token = UUID()
        var inFront = true
        var artworkSuspended = false
        var enabled = true
    }
    var home: Home?
    var homeAppearances = 0
    var homePresses = 0
    var homeText = ""
    var otherAppearances = 0
    var otherPresses = 0
    var otherText = ""
}

private struct HomeProbe: View {
    let log: ProbeLog
    @State private var token = UUID()
    @State private var text = ""
    @Environment(\.browserHomeIsInFront) private var isInFront
    @Environment(\.artworkDemandSuspended) private var artworkSuspended
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let reading = ProbeLog.Home(token: token, inFront: isInFront, artworkSuspended: artworkSuspended, enabled: isEnabled)
        VStack(spacing: 24) {
            Button("Home action") { log.homePresses += 1 }
            TextField("Home field", text: $text)
        }
        .padding(40)
        .onAppear { log.homeAppearances += 1 }
        .onChange(of: reading, initial: true) { _, now in log.home = now }
        .onChange(of: text) { _, now in log.homeText = now }
    }
}

private struct OtherProbe: View {
    let log: ProbeLog
    @State private var text = ""

    var body: some View {
        VStack(spacing: 24) {
            Button("Other action") { log.otherPresses += 1 }
            TextField("Other field", text: $text)
        }
        .padding(40)
        .onAppear { log.otherAppearances += 1 }
        .onChange(of: text) { _, now in log.otherText = now }
    }
}

private struct ProbeHosts: View {
    @Environment(AppState.self) private var state
    let log: ProbeLog
    let retention: BrowserHomeRetention
    var hiddenLimit: Duration = .seconds(300)
    var leavesOut: Set<BrowserHiddenHostSignal> = []
    @State private var path = NavigationPath()

    var body: some View {
        BrowserTabHosts(rootPath: $path, homeModel: state.discoverViewModel, retention: retention, hiddenLimit: hiddenLimit,
                        hiddenLeavesOut: leavesOut,
                        home: HomeProbe(log: log), other: { _ in OtherProbe(log: log) })
    }
}

/// Time limit: the longest test here took 1.8 s in run 88, and the five-minute-limit test
/// has since been written to sleep about 9 s. A limit only reports a test that waits for
/// ever; it cannot interrupt a main thread that is stuck (`VPSTUDIO_QA_HANG_ABORT_SECONDS` does).
@MainActor
@Suite("Home kept behind another tab, mounted", .serialized, .timeLimit(.minutes(3)))
struct BrowserHomeRetentionMountedTests {
    private func allViews(_ root: UIView) -> [UIView] { [root] + root.subviews.flatMap(allViews) }

    private func field(_ placeholder: String, in host: SwiftUIViewDiagnosticHost.LiveHost) -> UITextField? {
        allViews(host.rootView).compactMap { $0 as? UITextField }.first { $0.placeholder == placeholder }
    }

    private func labels(_ host: SwiftUIViewDiagnosticHost.LiveHost) -> [String] {
        SwiftUIViewDiagnosticHost.elements(host.rootView).compactMap(\.accessibilityLabel)
    }

    private func mount(_ state: AppState, _ log: ProbeLog, enabled: Bool = true,
                       hiddenLimit: Duration = .seconds(300),
                       leavesOut: Set<BrowserHiddenHostSignal> = []) -> SwiftUIViewDiagnosticHost.LiveHost {
        SwiftUIViewDiagnosticHost.LiveHost(
            ProbeHosts(log: log, retention: BrowserHomeRetention(isEnabled: enabled), hiddenLimit: hiddenLimit, leavesOut: leavesOut)
                .environment(state),
            width: 900, height: 600)
    }

    @Test func aHiddenHomeKeepsItsStateAndTakesNoPart() async throws {
        let state = IsolatedAppState.make()
        state.selectedTab = .discover
        let log = ProbeLog()
        let host = mount(state, log)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { log.home != nil && labels(host).contains("Home action") },
                     "\(labels(host))")
        let token = try #require(log.home?.token)
        #expect(log.home == ProbeLog.Home(token: token, inFront: true, artworkSuspended: false, enabled: true))
        // Something typed on Home, to see it again on return.
        let homeField = try #require(field("Home field", in: host))
        homeField.text = "kept"
        homeField.sendActions(for: .editingChanged)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { log.homeText == "kept" })

        state.selectedTab = .library
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { log.otherAppearances == 1 && log.home?.inFront == false },
                     "home \(String(describing: log.home)), other appeared \(log.otherAppearances)")

        // Still the same Home, and it knows it is not in front.
        #expect(log.home == ProbeLog.Home(token: token, inFront: false, artworkSuspended: true, enabled: false))
        #expect(log.homeAppearances == 1)
        // Nothing of it can be read out or pressed.
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { !labels(host).contains("Home action") && labels(host).contains("Other action") },
                "\(labels(host))")
        #expect(!host.activate("Home action"))
        #expect(log.homePresses == 0)
        // Focus and keys: Home's field refuses, the visible tab's field takes them.
        let hiddenField = try #require(field("Home field", in: host), "the kept Home's field left the window")
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { !hiddenField.isEnabled })
        #expect(!hiddenField.becomeFirstResponder(), "a hidden Home took focus")
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { field("Other field", in: host)?.isEnabled == true })
        let otherField = try #require(field("Other field", in: host))
        if !otherField.isFirstResponder { #expect(otherField.becomeFirstResponder(), "the visible tab's field refuses focus") }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { otherField.isFirstResponder }, "the visible tab's field never took focus")
        #expect(!hiddenField.isFirstResponder)
        otherField.insertText("a")
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { log.otherText == "a" }, "the key did not reach the visible tab")
        #expect(log.homeText == "kept", "the key reached the hidden Home: \(log.homeText)")
        otherField.resignFirstResponder()

        // Between two other tabs Home stays as it is; the other tab is rebuilt, as before.
        state.selectedTab = .settings
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { log.otherAppearances == 2 })
        #expect(log.home?.token == token && log.homeAppearances == 1 && log.home?.inFront == false)

        state.selectedTab = .discover
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { log.home?.inFront == true && labels(host).contains("Home action") },
                     "\(labels(host))")
        #expect(log.home == ProbeLog.Home(token: token, inFront: true, artworkSuspended: false, enabled: true))
        #expect(log.homeAppearances == 1, "Home was rebuilt on return")
        #expect(field("Home field", in: host)?.text == "kept")
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { !labels(host).contains("Other action") })
        #expect(host.activate("Home action"))
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { log.homePresses == 1 })
    }

    /// How strongly a view is showing right now: its own layer's opacity and every
    /// ancestor's, as presented on screen (so a fade in progress reads between 0 and 1).
    private func strength(_ view: UIView) -> Float {
        var value: Float = 1
        var layer: CALayer? = view.layer
        while let current = layer {
            value *= (current.presentation() ?? current).opacity
            layer = current.superlayer
        }
        return value
    }

    /// The tab bar changes tab inside a transaction that may carry an animation. Hiding
    /// and showing Home must not take part in it: the other tab leaves at once, so a
    /// Home that faded in would show the bare window for the length of the fade.
    @Test func hidingAndShowingHomeIsNeverAnimatedEvenInsideAnAnimatedTabChange() async throws {
        let state = IsolatedAppState.make()
        state.selectedTab = .discover
        let log = ProbeLog()
        let host = mount(state, log)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { log.home != nil && field("Home field", in: host) != nil })
        try await Task.sleep(for: .milliseconds(100))
        let before = strength(try #require(field("Home field", in: host)))
        try #require(before > 0.99, "this host does not show Home at full strength to begin with: \(before)")

        withAnimation(.easeInOut(duration: 3)) { state.selectedTab = .library }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { log.home?.inFront == false && field("Other field", in: host) != nil })
        // A second is a third of the animation: a Home that faded would still show at about
        // three quarters by then, so waiting that long cannot hide a fade.
        func homeShows() -> Float { field("Home field", in: host).map(strength) ?? -1 }
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(1)) { (0..<0.01).contains(homeShows()) },
                "a second into a 3 s animation the hidden Home shows at \(homeShows())")
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(1)) { (field("Other field", in: host).map(strength) ?? 0) > 0.99 },
                "the tab that was pressed is fading in")

        withAnimation(.easeInOut(duration: 3)) { state.selectedTab = .discover }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { log.home?.inFront == true })
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(1)) { homeShows() > 0.99 },
                "a second after the press, inside a 3 s animation, Home shows at \(homeShows())")
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(1)) { field("Other field", in: host) == nil },
                "the tab that was left is still in the window")
    }

    @Test func withTheSwitchOffHomeIsRebuiltOnEveryReturn() async throws {
        let state = IsolatedAppState.make()
        state.selectedTab = .discover
        let log = ProbeLog()
        let host = mount(state, log, enabled: false)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { log.home != nil })
        let token = try #require(log.home?.token)

        state.selectedTab = .library
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { log.otherAppearances == 1 })
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { field("Home field", in: host) == nil }, "Home is still in the window")

        state.selectedTab = .discover
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { log.homeAppearances == 2 && log.home?.token != token })
    }

    @Test func aRouteSetForHomeWhileItIsHiddenDropsItAndAResetRebuildsIt() async throws {
        let state = IsolatedAppState.make()
        state.selectedTab = .discover
        let log = ProbeLog()
        let host = mount(state, log)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { log.home != nil })
        let first = try #require(log.home?.token)

        state.selectedTab = .library
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { log.home?.inFront == false })
        state.discoverCollectionSelection = .popularMovies
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { field("Home field", in: host) == nil },
                     "a hidden Home stayed mounted with a page waiting to be pushed")
        state.discoverCollectionSelection = nil
        try await Task.sleep(for: .milliseconds(300))
        #expect(field("Home field", in: host) == nil, "Home was rebuilt out of sight")

        state.selectedTab = .discover
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { log.homeAppearances == 2 && log.home?.token != first })
        let second = try #require(log.home?.token)

        // A hard reset replaces Home even while it is in front, as before.
        state.navigationResetID = UUID()
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { log.homeAppearances == 3 && log.home?.token != second })
    }

    /// The measurement switch does what it says and no more: Home is kept and out of
    /// sight, but told nothing. (It is not kept out of focus: never a way to ship.)
    @Test func theMeasurementSwitchHidesHomeWithoutTellingItsTree() async throws {
        let state = IsolatedAppState.make()
        state.selectedTab = .discover
        let log = ProbeLog()
        let host = mount(state, log, leavesOut: Set(BrowserHiddenHostSignal.allCases))
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { log.home != nil && labels(host).contains("Home action") })
        let token = try #require(log.home?.token)
        let told = ProbeLog.Home(token: token, inFront: true, artworkSuspended: false, enabled: true)

        state.selectedTab = .library
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { log.otherAppearances == 1 && labels(host).contains("Other action") })
        try await Task.sleep(for: .milliseconds(150))
        #expect(log.home == told, "a value still reached Home: \(String(describing: log.home))")
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { !labels(host).contains("Home action") })
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { (0..<0.01).contains(field("Home field", in: host).map(strength) ?? -1) })

        state.selectedTab = .discover
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { labels(host).contains("Home action") })
        #expect(log.home == told && log.homeAppearances == 1)
    }

    /// A hidden Home holds its whole tree. Out of sight for the whole limit, it is let go;
    /// a return before that keeps it and starts the count again.
    @Test func aHomeHiddenForTheWholeLimitIsLetGoAndAReturnStartsTheCountAgain() async throws {
        let state = IsolatedAppState.make()
        state.selectedTab = .discover
        let log = ProbeLog()
        // Four seconds, with each time away 2.4 s: one alone is well inside the limit, two added together are past it.
        // A loaded machine can oversleep past the limit, when Home is rightly gone; the test then says so by name instead of blaming Home.
        let clock = ContinuousClock()
        let host = mount(state, log, hiddenLimit: .seconds(4))
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { log.home != nil })
        let first = try #require(log.home?.token)

        // Away for most of the limit, and through a second tab: still kept.
        var left = clock.now
        state.selectedTab = .library
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { log.home?.inFront == false })
        try await Task.sleep(for: .milliseconds(2_400))
        state.selectedTab = .settings
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { log.otherAppearances == 2 })
        let keptThrough = field("Home field", in: host) != nil
        try #require(clock.now - left < .milliseconds(3_900), "the machine was too slow to stay inside the limit: \(clock.now - left)")
        #expect(keptThrough, "let go before the limit")
        state.selectedTab = .discover
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { log.home?.inFront == true })
        #expect(log.home?.token == first && log.homeAppearances == 1)

        // Away again: the count starts from nothing, so 1.2 s later Home is still there.
        left = clock.now
        state.selectedTab = .library
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { log.home?.inFront == false })
        try await Task.sleep(for: .milliseconds(2_400))
        let keptAgain = field("Home field", in: host) != nil
        try #require(clock.now - left < .milliseconds(3_900), "the machine was too slow to stay inside the limit: \(clock.now - left)")
        #expect(keptAgain, "the earlier time away was counted")
        // Past the limit, moving between other tabs does not save it.
        state.selectedTab = .calendar
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) { field("Home field", in: host) == nil },
                "a Home hidden for longer than the limit was kept")
        #expect(field("Other field", in: host) != nil)

        state.selectedTab = .discover
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { log.homeAppearances == 2 && log.home?.token != first })
    }

    /// A film or a room starting while Home is hidden lets it go. One starting while Home is
    /// in front does not, and neither does leaving Home with a room already open.
    @Test func aFilmOrARoomStartingWhileHomeIsHiddenLetsItGo() async throws {
        let state = IsolatedAppState.make()
        state.selectedTab = .discover
        let log = ProbeLog()
        let host = mount(state, log)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { log.home != nil })

        // A film starts from another tab.
        state.selectedTab = .library
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { log.home?.inFront == false })
        #expect(field("Home field", in: host) != nil)
        state.activePlayerSession = PlayerSessionRequest(stream: Fixtures.stream(), mediaTitle: "Test", mediaId: "tt123")
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { field("Home field", in: host) == nil }, "kept through the start of a film")
        state.activePlayerSession = nil
        try await Task.sleep(for: .milliseconds(200))
        #expect(field("Home field", in: host) == nil, "rebuilt out of sight when the film ended")

        // Back on Home (a new one). A room opens while Home is in front: nothing to let go.
        state.selectedTab = .discover
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { log.homeAppearances == 2 })
        let second = try #require(log.home?.token)
        state.isImmersiveSpaceOpen = true
        try await Task.sleep(for: .milliseconds(200))
        #expect(log.home?.token == second && log.homeAppearances == 2)
        // Leaving Home with that room already open keeps Home, or it would never be kept inside a room.
        state.selectedTab = .library
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { log.home?.inFront == false })
        try await Task.sleep(for: .milliseconds(200))
        #expect(field("Home field", in: host) != nil, "not kept while a room is open")
        // The room closes and another one starts while Home is hidden: now it goes.
        state.isImmersiveSpaceOpen = false
        try await Task.sleep(for: .milliseconds(150))
        #expect(field("Home field", in: host) != nil, "let go when a room closed")
        state.isImmersiveTransitionInFlight = true
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { field("Home field", in: host) == nil }, "kept through a room opening")
    }

    /// A hidden Home would be laid out again at every size of a resize. It is let go at
    /// the first change; a Home in front simply resizes.
    @Test func resizingTheWindowWhileHomeIsHiddenLetsItGo() async throws {
        let state = IsolatedAppState.make()
        state.selectedTab = .discover
        let log = ProbeLog()
        let host = mount(state, log)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { log.home != nil })
        let window = try #require(host.rootView.window, "this host has no window to resize")
        let first = try #require(log.home?.token)

        // In front: a resize changes nothing about which Home this is.
        window.frame = CGRect(x: 0, y: 0, width: 1_000, height: 640)
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        #expect(log.home?.token == first && log.homeAppearances == 1)

        state.selectedTab = .library
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { log.home?.inFront == false })
        try await Task.sleep(for: .milliseconds(200))
        #expect(field("Home field", in: host) != nil, "let go without a resize")
        window.frame = CGRect(x: 0, y: 0, width: 860, height: 600)
        window.layoutIfNeeded()
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { field("Home field", in: host) == nil },
                "a hidden Home was kept through a resize")
        #expect(field("Other field", in: host) != nil)

        state.selectedTab = .discover
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { log.homeAppearances == 2 && log.home?.token != first })
    }

    @Test func memoryPressureLetsGoOfAHiddenHome() async throws {
        let state = IsolatedAppState.make()
        state.selectedTab = .discover
        let log = ProbeLog()
        let host = mount(state, log)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { log.home != nil })

        // In front: nothing to let go of.
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: UIApplication.shared)
        try await Task.sleep(for: .milliseconds(200))
        #expect(field("Home field", in: host) != nil)

        state.selectedTab = .library
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { log.home?.inFront == false })
        #expect(field("Home field", in: host) != nil)
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: UIApplication.shared)
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { field("Home field", in: host) == nil }, "the hidden Home was kept")
        #expect(field("Other field", in: host) != nil)
    }
}

// MARK: 3. The real Home

/// Enough of a catalogue for Home to show its banner and shelves; counts what Home asks for.
private struct KeptHomeCatalog: MetadataProvider {
    final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func note() { lock.withLock { count += 1 } }
        var total: Int { lock.withLock { count } }
    }
    let calls: Calls
    var capabilities: MetadataProviderCapabilities { .conservative }

    private func page(_ type: MediaType) -> MetadataSearchResult {
        calls.note()
        let items = (1...6).map { index in
            MediaPreview(id: "\(type.rawValue)-tmdb-\(9_100 + index)", type: type, title: "Kept \(index)",
                         year: 2026, posterPath: "/kept-home-poster-\(index).jpg",
                         backdropPath: "/kept-home-backdrop-\(index).jpg", tmdbId: 9_100 + index)
        }
        return MetadataSearchResult(items: items, page: 1, totalPages: 1, totalResults: items.count)
    }
    func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult { self.page(.movie) }
    func search(query: String, type: MediaType?, page: Int, year: Int?, language: String?) async throws
        -> MetadataSearchResult { self.page(.movie) }
    func getDetail(id: String, type: MediaType) async throws -> MediaItem { MediaItem(id: id, type: type, title: id) }
    func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult {
        self.page(type)
    }
    func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        self.page(type)
    }
    func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult { self.page(type) }
    func searchPersonCredits(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
        self.page(.movie)
    }
    func getGenres(type: MediaType) async throws -> [Genre] { [] }
    func getSeasons(tmdbId: Int) async throws -> [Season] { [] }
    func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] { [] }
    func getSeasons(id: String, type: MediaType) async throws -> [Season] { [] }
    func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] { [] }
    func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds { ExternalIds(imdbId: nil, tvdbId: nil) }
}

private struct RealHomeHosts: View {
    @Environment(AppState.self) private var state
    let model: DiscoverViewModel
    /// A new object with every press, which is what a closure in the environment came to.
    var renewsPush = false
    @State private var path = NavigationPath()
    @State private var push = BrowserPlayerPush()

    var body: some View {
        // As the main window does (`ContentView`): every press runs this body and makes a new Home value.
        let _ = state.selectedTab
        BrowserTabHosts(rootPath: $path, homeModel: model, retention: BrowserHomeRetention(isEnabled: true),
                        home: DiscoverView(viewModel: model), other: { _ in Text("Another tab").padding(40) })
            .environment(\.pushPlayerFromBrowser, currentPush())
    }

    /// Also as the main window does: one object, told anew with every press. No test here pushes a player.
    private func currentPush() -> BrowserPlayerPush {
        let push = renewsPush ? BrowserPlayerPush() : push
        push.update { [state] _ in state.isResettingAllData }
        return push
    }
}

/// Time limit: the longest test here took 6.6 s in run 88. A limit only
/// reports a test that waits for ever; it cannot interrupt a main thread that is stuck
/// (`VPSTUDIO_QA_HANG_ABORT_SECONDS` does that).
@MainActor
@Suite("The real Home kept behind another tab", .serialized, .timeLimit(.minutes(3)))
struct BrowserHomeRetentionRealHomeTests {
    private struct Mounted {
        let state: AppState
        let model: DiscoverViewModel
        let calls: KeptHomeCatalog.Calls
        let host: SwiftUIViewDiagnosticHost.LiveHost
    }

    private func homeControl(_ host: SwiftUIViewDiagnosticHost.LiveHost) -> NSObject? {
        SwiftUIViewDiagnosticHost.elements(host.rootView).first { $0.accessibilityLabel == "Customize Home" }
    }

    /// `watching` gives Home one title to continue, so it shows a Continue Watching shelf.
    private func mountHome(watching: Bool = false, renewsPush: Bool = false) async throws -> Mounted {
        let database = try DatabaseManager(inMemoryNamed: "kept-home-\(UUID().uuidString)")
        try await database.migrate()
        let state = IsolatedAppState.make(database: database)
        // Home re-reads the saved configuration when it appears; without a key it shows the setup card.
        try await state.settingsManager.setString(key: SettingsKeys.tmdbApiKey, value: "fixture-not-a-key")
        state.selectedTab = .discover
        if watching {
            // No artwork address: Continue Watching loads its card art outside the injected pool.
            try await database.saveMediaItem(MediaItem(id: "tt0000001", type: .movie, title: "Harbor Lights", year: 2024,
                posterPath: nil, backdropPath: nil, overview: nil, genres: [],
                imdbRating: nil, runtime: 100, status: nil, tmdbId: 9_101, lastFetched: Date()))
            try await database.saveWatchHistory(WatchHistory(id: "tt0000001-history", mediaId: "tt0000001", episodeId: nil,
                title: "Harbor Lights", progress: 1_200, duration: 6_000, quality: nil, debridService: nil, streamURL: nil,
                watchedAt: Date(), isCompleted: false))
        }
        let calls = KeptHomeCatalog.Calls()
        let model = DiscoverViewModel(database: database, metadataConfigurationServiceFactory: { _ in KeptHomeCatalog(calls: calls) },
                                      metadataSession: NoNetworkHarness.session())
        await model.load(configuration: MetadataProviderConfiguration(tmdbApiKey: "fixture-not-a-key"))
        try #require(!model.featuredBackdrops.isEmpty, "fixture produced no Featured lineup")
        if watching {
            await model.loadContinueWatching()
            try #require(model.continueWatching.count == 1, "fixture: \(model.continueWatching.count) titles to continue")
        }
        // Tall enough that the banner and the shelf under it are laid out at once.
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            RealHomeHosts(model: model, renewsPush: renewsPush).environment(state).environment(\.secureArtworkRequestPool, NoNetworkHarness.artworkPool()),
            width: 1_280, height: watching ? 2_400 : 720)
        guard await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5), { homeControl(host) != nil }) else {
            let text = host.accessibleText()
            host.close()
            throw Failure(text)
        }
        // Let Home's first appearance finish its own reads before anything is counted.
        try await Task.sleep(for: .milliseconds(600))
        return Mounted(state: state, model: model, calls: calls, host: host)
    }

    private struct Failure: Error, CustomStringConvertible {
        let text: [String]
        init(_ text: [String]) { self.text = text }
        var description: String { "Home never showed its controls: \(text)" }
    }

    @Test func aLibraryOrHistoryChangeWhileHiddenRaisesNothingAndPlaysNothing() async throws {
        let refusedBefore = TestNetworkGuard.refusedHosts.count
        let mounted = try await mountHome()
        let host = mounted.host, state = mounted.state
        defer { host.close() }
        let place = try #require(homeControl(host)?.accessibilityFrame)
        let catalogueCalls = mounted.calls.total

        state.selectedTab = .library
        try #require(await SwiftUIViewDiagnosticHost.waitUntil {
            homeControl(host) == nil && host.accessibleText().contains("Another tab")
        }, "\(host.accessibleText())")

        NotificationCenter.default.post(name: .libraryDidChange, object: nil)
        NotificationCenter.default.post(name: .tasteProfileDidChange, object: nil)
        NotificationCenter.default.post(name: .watchHistoryDidChange, object: nil)
        try await Task.sleep(for: .seconds(1))

        #expect(host.presentedText().isEmpty, "a hidden Home presented: \(host.presentedText())")
        #expect(state.activePlayerSession == nil)
        #expect(state.discoverDetailRoute == nil && state.discoverCollectionSelection == nil
                && state.discoverCollectionDetailRoute == nil)
        #expect(!state.isShowingSetup)
        #expect(homeControl(host) == nil, "the hidden Home is in the accessibility tree")
        #expect(mounted.calls.total == catalogueCalls, "the hidden Home asked the catalogue again")

        state.selectedTab = .discover
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { homeControl(host) != nil })
        try await Task.sleep(for: .milliseconds(600))
        let returned = try #require(homeControl(host)?.accessibilityFrame)
        #expect(abs(returned.minY - place.minY) < 1 && abs(returned.minX - place.minX) < 1,
                "Home moved: \(place) then \(returned)")
        #expect(mounted.calls.total == catalogueCalls, "returning to a kept Home loaded the catalogue again")
        #expect(host.presentedText().isEmpty)
        #expect(TestNetworkGuard.refusedHosts.count == refusedBefore, "no request may leave the test process")
    }

    /// A kept Home is a finished page: on return its Continue Watching shelf is there in
    /// the first frame and stays where it was while the return refresh runs. (A rebuilt
    /// Home held that shelf back until the refresh; that wait was hidden inside the rebuild.)
    @Test func continueWatchingStaysPutFromTheReturnUntilTheRefreshHasSettled() async throws {
        let mounted = try await mountHome(watching: true)
        let host = mounted.host, state = mounted.state
        defer { host.close() }
        func frames() -> (shelf: CGRect, card: CGRect)? {
            let elements = SwiftUIViewDiagnosticHost.elements(host.rootView)
            guard let shelf = elements.first(where: { ($0.accessibilityLabel ?? "").hasPrefix("Continue Watching") }),
                  let card = elements.first(where: { ($0.accessibilityLabel ?? "").contains("Harbor Lights") }) else { return nil }
            return (shelf.accessibilityFrame, card.accessibilityFrame)
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(6)) { frames() != nil },
                     "Home shows no Continue Watching card: \(host.accessibleText())")
        try await Task.sleep(for: .milliseconds(600))
        let before = try #require(frames())

        state.selectedTab = .library
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { frames() == nil && host.accessibleText().contains("Another tab") },
                     "\(host.accessibleText())")
        try await Task.sleep(for: .milliseconds(300))

        state.selectedTab = .discover
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { frames() != nil }, "Continue Watching did not come back with Home")
        var looks = 0, missing = 0, moved = 0
        let clock = ContinuousClock()
        let end = clock.now + .milliseconds(1_500)
        while clock.now < end {
            looks += 1
            if let now = frames() {
                if abs(now.card.minX - before.card.minX) >= 1 || abs(now.card.minY - before.card.minY) >= 1
                    || abs(now.card.height - before.card.height) >= 1 || abs(now.shelf.minY - before.shelf.minY) >= 1 {
                    moved += 1
                }
            } else {
                missing += 1
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(looks >= 20, "only \(looks) looks in 1.5 s")
        #expect(missing == 0, "Continue Watching was off the page in \(missing) of \(looks) looks after the return")
        #expect(moved == 0, "Continue Watching was somewhere else in \(moved) of \(looks) looks after the return")
        #expect(mounted.model.continueWatching.count == 1)
    }

    /// The banner's titles are known to be in the Watchlist or not before a button asks, and a
    /// title saved elsewhere while Home is not mounted is known when Home is built again.
    @Test func theBannersWatchlistAnswersOutliveHome() async throws {
        let mounted = try await mountHome()
        let state = mounted.state, titles = mounted.model.visibleFeaturedTitles.map(\.id)
        let known = await SwiftUIViewDiagnosticHost.waitUntil { state.featuredWatchlist.saved.count == Set(titles).count }
        mounted.host.close()
        try #require(known, "asked for \(titles), known: \(state.featuredWatchlist.saved)")
        let title = try #require(titles.first)
        #expect(state.featuredWatchlist.saved[title] == false)
        try await state.database.addToLibraryIfMissing(mediaId: title, listType: .watchlist)
        NotificationCenter.default.post(name: .libraryDidChange, object: nil)
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { state.featuredWatchlist.saved[title] == true },
                "\(state.featuredWatchlist.saved)")
    }

    /// The pages keep one object for opening a player, so what it does must be what the window said last.
    @Test func theObjectThatOpensAPlayerDoesWhatItWasToldLast() {
        let request = PlayerSessionRequest(stream: Fixtures.stream(), mediaTitle: "Film", mediaId: "tt0000001")
        let push = BrowserPlayerPush()
        #expect(!push(request), "it opened a player before the window said how")
        push.update { _ in true }
        #expect(push(request))
        push.update { _ in false }
        #expect(!push(request))
    }

    /// Play is pressed, the link takes seconds, and the window is inactive when it arrives (a system prompt).
    /// The film opens inside the window all the same: the answer is yes, and only a no asks for a second window.
    @Test(arguments: [ScenePhase.active, .inactive, .background])
    func aLinkThatArrivesWhileTheWindowIsInactiveOpensNoSecondWindow(phase: ScenePhase) {
        let request = PlayerSessionRequest(stream: Fixtures.stream(), mediaTitle: "Film", mediaId: "tt0000001")
        var inside: [UUID] = [], pushed: [UUID] = []
        let push = BrowserPlayerPush()
        /// What the main window tells the object with a run of its body.
        func windowIs(_ phase: ScenePhase, hosts: Bool = true, hasWindow: Bool = true) {
            let host: @MainActor (PlayerSessionRequest) -> Bool = { request in inside.append(request.id); return true }
            push.update { request in
                BrowserPlayerPush.open(request, hasWindow: hasWindow, phase: phase, inside: hosts ? host : nil) { request in
                    pushed.append(request.id)
                    return true
                }
            }
        }
        windowIs(.active)
        windowIs(phase)
        #expect(push(request), "a second window was asked for")
        #expect(inside == [request.id])
        #expect(pushed.isEmpty)

        // Without a player of its own the window pushes one, and only an active window can.
        windowIs(phase, hosts: false)
        #expect(push(request) == (phase == .active))
        #expect(pushed.count == (phase == .active ? 1 : 0))
        // No window at all: the caller opens the player's own.
        windowIs(phase, hasWindow: false)
        #expect(!push(request))
        #expect(inside.count == 1)
    }

    /// How often a kept Home works out its own page while the viewer goes from tab to tab.
    /// The line it prints is the measurement; run it before and after a change to what
    /// `DiscoverView.body` reads. A press between two other tabs must cost none: Home is not on
    /// screen and nothing it shows has changed. Leaving and returning tell Home that it is no
    /// longer, or again, in front, and the return also refreshes it: those are printed, not judged.
    /// The control hands Home a new object for opening the player with every press, which must show.
    @Test(arguments: [false, true])
    func aChangeOfTabDoesNotWorkOutHomesPageAgain(renewsPush: Bool) async throws {
        let mounted = try await mountHome(watching: true, renewsPush: renewsPush)
        defer { mounted.host.close() }
        let clock = ContinuousClock()
        /// Home's first reads (or the last change of tab) are over when nothing has been counted
        /// for a second, however long that takes on a busy Mac. False if it never goes quiet.
        func isQuiet() async throws -> Bool {
            let end = clock.now + .seconds(20)
            var last = mounted.model.homeBodyEvaluations, since = clock.now
            while clock.now < end {
                try await Task.sleep(for: .milliseconds(50))
                if mounted.model.homeBodyEvaluations != last { (last, since) = (mounted.model.homeBodyEvaluations, clock.now) }
                if clock.now - since >= .seconds(1) { return true }
            }
            return false
        }
        func evaluations(_ tab: SidebarTab?) async throws -> Int {
            let before = mounted.model.homeBodyEvaluations
            if let tab { mounted.state.selectedTab = tab }
            try await Task.sleep(for: .milliseconds(100))
            #expect(try await isQuiet(), "Home went on working out its page: \(mounted.model.homeBodyEvaluations - before)")
            return mounted.model.homeBodyEvaluations - before
        }
        try #require(mounted.model.homeBodyEvaluations > 0, "nothing was counted")
        try #require(try await isQuiet(), "Home never finished opening: \(mounted.model.homeBodyEvaluations)")
        let still = try await evaluations(nil)
        let leaving = try await evaluations(.library)
        let between = try await evaluations(.settings)
        let betweenAgain = try await evaluations(.library)
        let returning = try await evaluations(.discover)
        print("HOME PAGE EVALUATIONS renewsPush=\(renewsPush) still=\(still) leaving=\(leaving) between=\(between),\(betweenAgain) returning=\(returning)")
        #expect(still == 0, "Home works out its page with nothing happening: \(still)")
        if renewsPush {
            #expect(between > 0 && betweenAgain > 0, "the control: a new object with every press was not noticed, so this test proves nothing")
        } else {
            #expect(between == 0 && betweenAgain == 0, "a press between two other tabs worked out a hidden Home \(between) and \(betweenAgain) times")
        }
    }

    /// Leave Home with its Customize sheet open, come back: no sheet.
    @Test func aSheetLeftOpenOnHomeIsGoneAfterAVisitElsewhere() async throws {
        let mounted = try await mountHome()
        let host = mounted.host, state = mounted.state
        defer { host.close() }
        let window = try #require(host.rootView.window)
        func presented() -> Bool { window.rootViewController?.presentedViewController != nil }

        try #require(host.activate("Customize Home"), "\(host.accessibleText())")
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { presented() }, "the sheet never opened")
        #expect(BrowserHomeRetention.isPresenting(in: window.windowScene))

        // A direct change of tab, as a shelf's See All or Quick Jump makes it.
        state.selectedTab = .library
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { !presented() },
                "Home's sheet stayed up over another tab")
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { homeControl(host) == nil })

        state.selectedTab = .discover
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { homeControl(host) != nil })
        try await Task.sleep(for: .milliseconds(700))
        #expect(!presented(), "the sheet came back with Home: \(host.presentedText())")
    }
}
