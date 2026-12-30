import Foundation
import Observation
import SwiftUI
import Testing
@testable import VPStudio

/// Pages pushed with `keptDestination`: SwiftUI gets one object, and the open page still follows the page behind it.
/// The loop this ends needs late comparison tables, which a test in this process cannot arrange. It is judged by
/// `perf-2/bench/p21/run3.py`, with the tables held back and the build before as the control.
@MainActor
@Suite("A pushed page is one kept object", .serialized)
struct KeptDestinationTests {
    /// The rule itself. SwiftUI compares these bytes while its tables are late.
    @Test func whatTheDestinationReturnsIsOneObject() {
        let page = KeptDestinationPage(kept: KeptPage { Text("Page") })
        #expect(Mirror(reflecting: page).children.map(\.label) == ["kept"])
        #expect(MemoryLayout.size(ofValue: page) == MemoryLayout<UnsafeRawPointer>.size)
    }

    #if os(visionOS)
    /// The object changes in the run in which the page closes and in no other: a lap of SwiftUI's comparison meets the
    /// same one. The page that leaves stays as it was, and its object goes when nothing shows it any more.
    @Test func eachOpeningHasItsOwnObject() async throws {
        let openings = KeptOpenings<Text>()
        func run(_ isOpen: Bool, _ word: String) -> KeptPage<Text> { openings.page(isOpen: isOpen) { Text(verbatim: word) } }
        weak var gone: KeptPage<Text>?
        do {
            let first = run(false, "closed")
            #expect(run(false, "closed again") === first)
            #expect(run(true, "opens") === first)
            #expect(run(true, "stays open") === first)
            let next = run(false, "closes")
            #expect(next !== first)
            #expect(run(false, "closed after it") === next)
            #expect(run(true, "opens again") === next)
            #expect(first.page == Text(verbatim: "stays open"), "the leaving page followed the next opening")
            #expect(next.page == Text(verbatim: "opens again"))
            gone = first
        }
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { gone == nil }, "the object of a page that has gone is still held")
        // Asked last, so that what hands the objects out was there all the time.
        #expect(run(true, "still open").page == Text(verbatim: "still open"))
    }

    /// The test's hand on the panel, as the player's own tasks have it: it writes the panel's state from outside.
    @MainActor private final class Hand {
        var setStatus: (String) -> Void = { _ in }
        var setPicker: (Bool) -> Void = { _ in }
        var changeFilm: (String) -> Void = { _ in }
        var toolsBuilt = 0
        var acted: [String] = []
    }

    /// The subtitle sheet's shape: one view with all the state, its pages as computed parts of it, a page inside the
    /// page, and a linked page whose Done button depends on the sheet.
    private struct Panel: View {
        let hand: Hand
        var isKept = true
        @State private var film = "A"
        @State private var status = "Counting"
        @State private var showsPicker = true
        @State private var showsTools = false
        @State private var showsTiming = false
        /// Read by the timing page alone and written by the press that opens it, as the translation page's own id is.
        @State private var opening = 0

        var body: some View {
            NavigationStack {
                List {
                    Text("Panel of film \(film)")
                    Button("Open tools") { showsTools = true }
                }
                .pushes(isKept, $showsTools) { tools }
            }
            // One change that sets off three more, all before the next frame. SwiftUI may stop one observer after two
            // turns in a frame, so the last step has an observer of its own.
            .onChange(of: status) { _, now in
                if now == "Chain 1" { status = "Chain 2" } else if now == "Chain 2" { status = "Chain 3" }
            }
            .onChange(of: status == "Chain 3") { _, now in if now { status = "Chain 4" } }
            .onAppear {
                hand.setStatus = { status = $0 }
                hand.setPicker = { showsPicker = $0 }
                hand.changeFilm = { film = $0; showsTools = false; showsTiming = false }
            }
        }

        private var tools: some View {
            hand.toolsBuilt += 1
            let film = self.film
            return List {
                Text("Tools of film \(film)")
                Text("Status \(status)")
                Button("Act") { hand.acted.append("page \(film), now \(self.film)") }
                Button("Open timing") { opening += 1; showsTiming = true }
                NavigationLink("Open style") {
                    List {
                        Text("Style page")
                        if showsPicker { Button("Finish") { hand.changeFilm("closed") } }
                    }
                }
            }
            .pushes(isKept, $showsTiming) {
                List {
                    Text("Timing says \(status)")
                    Text("Opening \(opening)")
                }
            }
        }
    }

    private func mount(_ hand: Hand, isKept: Bool = true) async throws -> SwiftUIViewDiagnosticHost.LiveHost {
        let host = SwiftUIViewDiagnosticHost.LiveHost(Panel(hand: hand, isKept: isKept), width: 700, height: 800)
        try #require(await shows("Panel of film A", host))
        return host
    }

    private func shows(_ text: String, _ host: SwiftUIViewDiagnosticHost.LiveHost, _ there: Bool = true) async -> Bool {
        await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(20)) {
            host.accessibleText().contains { $0.contains(text) } == there
        }
    }

    private func press(_ label: String, _ host: SwiftUIViewDiagnosticHost.LiveHost, for text: String) async throws {
        try #require(host.activate(label), "no \(label) in \(host.accessibleText())")
        try #require(await shows(text, host), "\(label) opened nothing: \(host.accessibleText())")
    }

    @Test func aPageIsNotBuiltBeforeItIsOpened() async throws {
        let hand = Hand(), host = try await mount(hand)
        defer { host.close() }
        hand.setStatus("Ready")
        try await Task.sleep(for: .milliseconds(300))
        #expect(hand.toolsBuilt == 0)
        try await press("Open tools", host, for: "Status Ready")
        #expect(hand.toolsBuilt > 0)
    }

    /// The counting row of Subtitle Tools goes from "Counting" to its result while the page is open. `false` is SwiftUI's
    /// own destination, the control: red there too means that the stand-in asks for more than SwiftUI gives.
    @Test(arguments: [false, true]) func anOpenPageFollowsEveryChangeAndThenRests(isKept: Bool) async throws {
        let hand = Hand(), host = try await mount(hand, isKept: isKept)
        defer { host.close() }
        try await press("Open tools", host, for: "Status Counting")
        hand.setStatus("Ready 1")
        #expect(await shows("Status Ready 1", host), "\(host.accessibleText())")
        // Two in one turn, then a row of them with one turn between: none may be left behind.
        hand.setStatus("Ready 2")
        hand.setStatus("Ready 3")
        #expect(await shows("Status Ready 3", host), "\(host.accessibleText())")
        for step in 1...20 {
            hand.setStatus("Step \(step).")
            await Task.yield()
        }
        #expect(await shows("Status Step 20.", host), "\(host.accessibleText())")
        hand.setStatus("Chain 1")
        #expect(await shows("Status Chain 4", host), "the last change of a chain was lost: \(host.accessibleText())")
        // Its own news must not feed it.
        try await Task.sleep(for: .seconds(1))
        let built = hand.toolsBuilt
        try await Task.sleep(for: .seconds(1))
        #expect(hand.toolsBuilt == built, "the open page works itself out again and again")
    }

    @Test(arguments: [false, true]) func aPageInsideTheOpenPageFollowsToo(isKept: Bool) async throws {
        let hand = Hand(), host = try await mount(hand, isKept: isKept)
        defer { host.close() }
        try await press("Open tools", host, for: "Status Counting")
        try await press("Open timing", host, for: "Timing says Counting")
        #expect(await shows("Opening 1", host), "the page was made before its own press: \(host.accessibleText())")
        hand.setStatus("Half a second later")
        #expect(await shows("Timing says Half a second later", host), "\(host.accessibleText())")
        // A lap through the inner page has to pass through Tools.
        try await Task.sleep(for: .seconds(1))
        let built = hand.toolsBuilt
        try await Task.sleep(for: .seconds(1))
        #expect(hand.toolsBuilt == built, "the two open pages work each other out again and again")
    }

    @Test func theDoneButtonOfALinkedPageFollowsThePanelAndActs() async throws {
        let hand = Hand(), host = try await mount(hand)
        defer { host.close() }
        try await press("Open tools", host, for: "Status Counting")
        try await press("Open style", host, for: "Finish")
        hand.setPicker(false)
        #expect(await shows("Finish", host, false), "Done stayed although the panel is closing")
        hand.setPicker(true)
        #expect(await shows("Finish", host), "Done did not come back")
        try await press("Finish", host, for: "Panel of film closed")
    }

    @Test func aPageGoesWithItsFilmAndTheNextOneActsForTheNewFilm() async throws {
        let hand = Hand(), host = try await mount(hand)
        defer { host.close() }
        try await press("Open tools", host, for: "Tools of film A")
        try #require(host.activate("Act"))
        hand.changeFilm("B")
        try #require(await shows("Tools of film", host, false), "the page of the old film stayed: \(host.accessibleText())")
        try #require(await shows("Panel of film B", host))
        try await press("Open tools", host, for: "Tools of film B")
        try #require(host.activate("Act"))
        #expect(hand.acted == ["page A, now A", "page B, now B"])
    }

    private final class Token {}

    /// The test's hand on the player: `begin` opens a film and its panel, `push` the page, `close` the panel, `end` the film.
    @MainActor private final class Stage {
        var begin: (Token) -> Void = { _ in }
        var push: () -> Void = {}
        var close: () -> Void = {}
        var end: () -> Void = {}
    }

    /// The player's shape: it stays, its panel is a sheet that goes, and the page is a computed part of the player.
    private struct Player: View {
        let stage: Stage
        let isKept: Bool
        @State private var film: Token?
        @State private var showsPanel = false
        @State private var showsPage = false

        var body: some View {
            Text(film == nil ? "No film" : "Film plays")
                .sheet(isPresented: $showsPanel) { panel }
                .onAppear {
                    stage.begin = { film = $0; showsPanel = true }
                    stage.push = { showsPage = true }
                    stage.close = { showsPage = false; showsPanel = false }
                    stage.end = { film = nil }
                }
        }

        private var panel: some View {
            NavigationStack {
                if isKept {
                    Text("Panel").keptDestination(isPresented: $showsPage) { page }
                } else {
                    Text("Panel").navigationDestination(isPresented: $showsPage) { page }
                }
            }
        }

        private var page: some View { Text("Page").id(film.map(ObjectIdentifier.init)) }
    }

    /// The kept page holds a copy of the player's view, and with it the film. Both must go when the panel has closed,
    /// although the player stays. The film ends after the panel, so nothing hands the closed page a newer copy.
    /// SwiftUI's own destination goes first, as the control: if that is not let go either, the test says nothing about
    /// the kept page, and it fails with those words instead of passing.
    @Test func aClosedPanelLetsGoOfItsFilmWhileThePlayerStays() async throws {
        guard try await letsGoOfItsFilm(isKept: false) else {
            Issue.record("PROVES NOTHING: SwiftUI's own destination, the control, still holds the film of a closed panel")
            return
        }
        #expect(try await letsGoOfItsFilm(isKept: true), "the kept page still holds the film of a closed panel")
    }

    private func letsGoOfItsFilm(isKept: Bool) async throws -> Bool {
        let stage = Stage()
        let host = SwiftUIViewDiagnosticHost.LiveHost(Player(stage: stage, isKept: isKept), width: 500, height: 500)
        defer { host.close() }
        func panelShows(_ text: String) async -> Bool {
            await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(20)) {
                host.presentedText().contains { $0.contains(text) }
            }
        }
        try #require(await shows("No film", host))
        weak var held: Token?
        do {
            let token = Token()
            held = token
            stage.begin(token)
        }
        try #require(await panelShows("Panel"), "\(host.presentedText())")
        stage.push()
        try #require(await panelShows("Page"), "\(host.presentedText())")
        try #require(held != nil, "the film was gone before the panel closed")
        stage.close()
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(20)) { host.presentedText().isEmpty })
        stage.end()
        try #require(await shows("No film", host), "\(host.accessibleText())")
        return await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(20)) { held == nil }
    }

    /// What a closed page may hold while the page behind it stays. Only the page and its builder know the film here: no
    /// sheet, whose own builder would hold it, and nothing in the state of the page behind.
    @MainActor private final class Shelf {
        var film: Token?
        var pageHasGone = false
        var setPage: (Bool) -> Void = { _ in }
        var runAgain: () -> Void = {}
    }

    private struct FilmPage: View {
        let film: Token?
        let word: String
        let gone: () -> Void
        var body: some View { Text(word).onDisappear(perform: gone) }
    }

    private struct Behind: View {
        let shelf: Shelf
        let isKept: Bool
        @State private var showsPage = false
        @State private var run = 0

        var body: some View {
            let film = shelf.film
            NavigationStack {
                Text("Behind, run \(run)").pushes(isKept, $showsPage) {
                    FilmPage(film: film, word: film == nil ? "Page without a film" : "Page of a film") { shelf.pageHasGone = true }
                }
            }
            .onAppear {
                shelf.setPage = { showsPage = $0 }
                shelf.runAgain = { run += 1 }
            }
        }
    }

    /// When the film of a closed page is let go. 1: the page has gone and the one behind it was worked out without the
    /// film. 2: the next page is open. 3: all of it is closed. 4: never.
    private func letsGoAt(isKept: Bool) async throws -> Int {
        let shelf = Shelf()
        weak var held: Token?
        do {
            let film = Token()
            held = film
            shelf.film = film
        }
        func isFree() async -> Bool { await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { held == nil } }
        var host: SwiftUIViewDiagnosticHost.LiveHost? =
            SwiftUIViewDiagnosticHost.LiveHost(Behind(shelf: shelf, isKept: isKept), width: 500, height: 500)
        defer { host?.close() }
        if let host {
            try #require(await shows("Behind, run 0", host))
            shelf.setPage(true)
            try #require(await shows("Page of a film", host), "\(host.accessibleText())")
            shelf.setPage(false)
            try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(20)) { shelf.pageHasGone })
            shelf.film = nil
            shelf.runAgain()
            try #require(await shows("Behind, run 1", host), "\(host.accessibleText())")
        }
        if await isFree() { return 1 }
        if let host {
            shelf.setPage(true)
            try #require(await shows("Page without a film", host), "\(host.accessibleText())")
        }
        if await isFree() { return 2 }
        (shelf.setPage, shelf.runAgain) = ({ _ in }, {})
        host?.close()
        host = nil
        return await isFree() ? 3 : 4
    }

    /// Not later than with SwiftUI's own destination, and never for good. The control goes first.
    @Test func aClosedPageLetsGoOfItsFilmNoLaterThanSwiftUIsOwn() async throws {
        let own = try await letsGoAt(isKept: false), kept = try await letsGoAt(isKept: true)
        print("[held] a closed page's film goes at moment \(own) with SwiftUI's own destination, \(kept) with the kept page")
        #expect(own < 4, "PROVES NOTHING: SwiftUI's own destination, the control, never let go of the film")
        #expect(kept < 4 && kept <= own, "the kept page holds the film longer: \(kept) against \(own)")
    }
    #endif
}

#if os(visionOS)
private extension View {
    @ViewBuilder func pushes<Page: View>(_ isKept: Bool, _ isPresented: Binding<Bool>,
                                         @ViewBuilder page: @escaping @MainActor () -> Page) -> some View {
        if isKept {
            keptDestination(isPresented: isPresented, page: page)
        } else {
            navigationDestination(isPresented: isPresented) { page() }
        }
    }
}
#endif
