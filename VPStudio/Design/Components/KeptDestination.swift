import SwiftUI

/// What a pushed page is worked out from: one object for each opening.
///
/// Why: while SwiftUI is still building its comparison tables, it compares what a destination hands over byte by byte.
/// A page made of many values then counts as changed although nobody changed it, SwiftUI pushes it again, and the app
/// stands still until the tables are there: 12.6 s with the tables held for 12 s (Subtitle Tools, candidate 97). An
/// object is compared by its address, with or without a table.
///
/// The object holds the page's builder, not its values, so an open page keeps following the page behind it.
@MainActor @Observable
final class KeptPage<Page: View> {
    @ObservationIgnored private var make: @MainActor () -> Page
    @ObservationIgnored private var isTelling = false
    private var news = 0

    init(_ make: @escaping @MainActor () -> Page) { self.make = make }

    /// The page behind was worked out again. Wakes nobody now: this runs while SwiftUI is updating. The open page is told
    /// in the next turn, once for all that came before it. Not by `onChange`: SwiftUI drops it after two in one frame,
    /// and in a page that another page covers it did not act (the tests of candidate 98, first build).
    func offer(_ make: @escaping @MainActor () -> Page) {
        self.make = make
        guard !isTelling else { return }
        isTelling = true
        Task {
            isTelling = false
            tell()
        }
    }

    /// An open page works itself out again. A closed one is not there to notice.
    func tell() { news &+= 1 }

    var page: Page {
        _ = news
        return make()
    }
}

/// What the destination returns: the object and nothing beside it.
struct KeptDestinationPage<Page: View>: View {
    let kept: KeptPage<Page>

    var body: some View { kept.page }
}

/// Hands out the object. The run in which the page closes puts a new one in place, for the next opening; no other run does.
/// The page that slides away keeps the old one and hears nothing more, as with SwiftUI's own destination. With one object
/// for all openings, a press during the slide was told to the leaving page too, and it built a second finder.
///
/// The change belongs to the closing, not to the opening: what SwiftUI compares while a page is pushed is then the object
/// it already had. Until the next opening the new object gets each newer builder, so it keeps nothing old alive.
@MainActor
final class KeptOpenings<Page: View> {
    private var kept: KeptPage<Page>?
    private var wasOpen = false

    func page(isOpen: Bool, _ make: @escaping @MainActor () -> Page) -> KeptPage<Page> {
        let closes = wasOpen && !isOpen
        wasOpen = isOpen
        if let kept, !closes {
            kept.offer(make)
            return kept
        }
        let next = KeptPage(make)
        kept = next
        return next
    }
}

private struct KeptDestination<Page: View>: ViewModifier {
    @Binding private var isPresented: Bool
    private let make: @MainActor () -> Page
    /// Belongs to the page behind and goes with it. It must not be moved into the state of the view that `make`
    /// captures: that view would then hold itself, and with it a player.
    @State private var openings = KeptOpenings<Page>()

    init(isPresented: Binding<Bool>, make: @escaping @MainActor () -> Page) {
        _isPresented = isPresented
        self.make = make
    }

    func body(content: Content) -> some View {
        let kept = openings.page(isOpen: isPresented, make)
        content.navigationDestination(isPresented: $isPresented) { KeptDestinationPage(kept: kept) }
    }
}

extension View {
    /// Pushes a page while `isPresented` is true. Use this in place of SwiftUI's `navigationDestination(isPresented:)`,
    /// which builds the page every time the page behind is worked out, opened or not, and hands all of it over.
    func keptDestination<Page: View>(isPresented: Binding<Bool>,
                                     @ViewBuilder page: @escaping @MainActor () -> Page) -> some View {
        // The page behind must run again when its page opens: the page is built from what the page behind held at its
        // last run, and the press that opens it may have written more than the switch.
        _ = isPresented.wrappedValue
        return modifier(KeptDestination(isPresented: isPresented, make: page))
    }
}
