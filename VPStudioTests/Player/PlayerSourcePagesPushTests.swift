import SwiftUI
import Testing
@testable import VPStudio

/// The finder in Playback Sources is opened with a choice made by the same press: which candidates, and the filters.
/// Its page must be built from that choice, not from what the list held before the press.
@MainActor
@Suite("Playback Sources opens its pages with the press's own choice", .serialized)
struct PlayerSourcePagesPushTests {
    #if os(visionOS)
    /// Every working out of a finder and every appearance, by number: a page built from an older choice and replaced
    /// before it appears is seen too, and one page that appears twice is told from two pages.
    private final class Seen {
        struct Sight: CustomStringConvertible {
            let page: Int, finder: Int, first: String, shows: String
            var description: String { "page \(page) finder \(finder) began \(first) shows \(shows)" }
        }
        var built: [Sight] = []
        var appeared: [Sight] = []
        var gone: Set<Int> = []
        private var last = 0
        func number() -> Int { last += 1; return last }
    }

    private struct Finder: View {
        let page: Int
        let choice: String
        let seen: Seen
        /// Both fixed when the finder is made, as its own search is.
        @State private var number: Int
        @State private var first: String

        init(page: Int, choice: String, seen: Seen) {
            (self.page, self.choice, self.seen) = (page, choice, seen)
            _number = State(initialValue: seen.number())
            _first = State(initialValue: choice)
        }

        var body: some View {
            let sight = Seen.Sight(page: page, finder: number, first: first, shows: choice)
            let _ = seen.built.append(sight)
            Text("Finder began with \(first), shows \(choice)")
                .onAppear { seen.appeared.append(sight) }
        }
    }

    private struct Page: View {
        let choice: String
        let seen: Seen
        let back: () -> Void
        @State private var number: Int

        init(choice: String, seen: Seen, back: @escaping () -> Void) {
            (self.choice, self.seen, self.back) = (choice, seen, back)
            _number = State(initialValue: seen.number())
        }

        var body: some View {
            VStack {
                Finder(page: number, choice: choice, seen: seen).id(choice)
                Button("Return", action: back)
            }
            .onDisappear { seen.gone.insert(number) }
        }
    }

    /// `PlayerSourceChoiceList.beginFindingSources`: the choice and the opening are written together.
    private struct Sources: View {
        let seen: Seen
        let isKept: Bool
        @State private var choice = "nothing yet"
        @State private var isFinding = false

        var body: some View {
            NavigationStack {
                if isKept {
                    buttons.keptDestination(isPresented: $isFinding) { page }
                } else {
                    // SwiftUI's own destination does not make this view run again by itself; reading both does.
                    let _ = (choice, isFinding)
                    buttons.navigationDestination(isPresented: $isFinding) { page }
                }
            }
        }

        private var buttons: some View {
            VStack {
                Button("Find ready versions") { choice = "ready"; isFinding = true }
                Button("Find expanded candidates") { choice = "expanded"; isFinding = true }
            }
        }

        private var page: some View { Page(choice: choice, seen: seen) { isFinding = false } }
    }

    /// Opens the finder four times, each time with the other choice, and judges what each press set off.
    private func open(_ seen: Seen, isKept: Bool, waitsForTheSlide: Bool) async throws {
        let host = SwiftUIViewDiagnosticHost.LiveHost(Sources(seen: seen, isKept: isKept), width: 600, height: 600)
        defer { host.close() }
        func wait(_ condition: () -> Bool) async -> Bool {
            await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(20), condition)
        }
        var pressesInTheSlide = 0
        for (press, choice) in [("Find ready", "ready"), ("Find expanded", "expanded"),
                                ("Find ready", "ready"), ("Find expanded", "expanded")] {
            try #require(await wait { host.accessibleText().contains { $0.contains(press) } })
            let known = Set(seen.built.map(\.page)), builds = seen.built.count, appearances = seen.appeared.count
            if !known.subtracting(seen.gone).isEmpty { pressesInTheSlide += 1 }
            try #require(host.activate(press), "\(host.accessibleText())")
            try #require(await wait {
                host.accessibleText().contains { $0.contains("Finder began with \(choice), shows \(choice)") }
            }, "\(host.accessibleText())")
            // The slide in is over in every arm: the page before may have shown the text first.
            try await Task.sleep(for: .milliseconds(700))
            let new = seen.built[builds...].filter { !known.contains($0.page) }
            #expect(new.allSatisfy { $0.first == choice && $0.shows == choice },
                    "a new page was built from an older choice: \(new)")
            let appeared = Array(seen.appeared[appearances...])
            if waitsForTheSlide { #expect(!new.isEmpty, "PROVES NOTHING: no new page was built") }
            #expect(Set(appeared.map(\.finder)).count == 1, "one press made more than one finder: \(appeared)")
            #expect(appeared.count == 1, "one press, more than one appearance: \(appeared)")
            try #require(host.activate("Return"))
            if waitsForTheSlide {
                let page = try #require(seen.appeared.last?.page)
                try #require(await wait { seen.gone.contains(page) }, "the page never went")
                try await Task.sleep(for: .milliseconds(700))
            }
        }
        if !waitsForTheSlide {
            #expect(pressesInTheSlide > 0, "PROVES NOTHING: no press came while the page before was still there")
        }
    }

    /// `false` is SwiftUI's own destination, the control: red there too means that the stand-in asks for more than
    /// SwiftUI gives.
    @Test(arguments: [false, true]) func eachOpeningBeginsWithTheChoiceOfItsOwnPress(isKept: Bool) async throws {
        try await open(Seen(), isKept: isKept, waitsForTheSlide: true)
    }

    /// The next press comes while the page before still slides away. It belongs to the new page alone: with one kept
    /// object for all openings the leaving page built a second finder, and in the app that one searches as well.
    @Test(arguments: [false, true])
    func aPressDuringTheSlideBackMakesOneFinder(isKept: Bool) async throws {
        try await open(Seen(), isKept: isKept, waitsForTheSlide: false)
    }
    #endif
}
