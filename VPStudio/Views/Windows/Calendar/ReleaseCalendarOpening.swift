import SwiftUI

/// Where Month view opens: with the month row whole at the top as long as today can be seen below it, else with today's
/// week whole and the month row gone. The window's edge never cuts the month and its three buttons (walk of 97, U70).
struct ReleaseCalendarOpening: Equatable {
    static let space = "calendar.content"
    /// The page's own gap above the month row: the edge falls where the row above ends.
    static let gap = VPSpace.normal
    /// Today's number, and a little of its square.
    static let enoughOfToday = VPSpace.minTapTarget + VPSpace.normal

    /// A row's place in the content, from its top.
    struct Span: Equatable {
        var top: CGFloat
        var bottom: CGFloat
    }

    var monthRow: Span?
    var todaysWeek: Span?
    /// The viewer has scrolled, chosen a day or gone to another month: the page is theirs, also when they
    /// come back from a title: a pushed page makes this one disappear, but the visit goes on.
    var isOver = false

    static func offset(viewport: CGFloat, month: Span, week: Span) -> CGFloat {
        // In a month's first weeks the page is right as it is, with its heading and the row of filters.
        if week.bottom + gap <= viewport { return 0 }
        let withMonth = month.top - gap
        if week.top + min(week.bottom - week.top, enoughOfToday) <= withMonth + viewport { return max(0, withMonth) }
        let wholeWeek = min(week.bottom + gap - viewport, week.top - gap)
        return max(0, month.bottom + gap, wholeWeek)
    }
}

extension View {
    func calendarPlace(_ place: WritableKeyPath<ReleaseCalendarOpening, ReleaseCalendarOpening.Span?>,
                       in opening: Binding<ReleaseCalendarOpening>) -> some View {
        onGeometryChange(for: ReleaseCalendarOpening.Span.self) { proxy in
            let frame = proxy.frame(in: .named(ReleaseCalendarOpening.space))
            return .init(top: frame.minY, bottom: frame.maxY)
        } action: { opening.wrappedValue[keyPath: place] = $0 }
    }
}

/// Episodes and films arrive one after the other and make the weeks taller. Until the viewer moves the page it is put right
/// after each; one scroll at the first answer left today, and the month row, wherever the second pushed them.
///
/// A scroll by hand ends that. So does any other move away from the opening place, such as one SwiftUI does not count as a
/// scroll by hand (VoiceOver's or a keyboard's, perhaps): the next answer, or Back from a title, undid it (U75).
struct ReleaseCalendarOpeningScroll: ViewModifier {
    /// Where the page stands, and in what room. Only a move in an unchanged room is somebody's scroll.
    struct Stand: Equatable {
        struct Room: Equatable {
            var content: CGSize
            var container: CGSize
            var insets: EdgeInsets
        }
        var y: CGFloat
        var room: Room

        init(y: CGFloat, room: Room) {
            self.y = y
            self.room = room
        }

        init(_ scroll: ScrollGeometry) {
            self.init(y: scroll.contentOffset.y + scroll.contentInsets.top,
                      room: .init(content: scroll.contentSize, container: scroll.containerSize, insets: scroll.contentInsets))
        }

        /// At the opening place, or at the end of a page that is too short for it.
        func isAt(_ place: CGFloat) -> Bool {
            let end = room.content.height + room.insets.top + room.insets.bottom - room.container.height
            return abs(y - min(place, max(0, end))) <= 1
        }
    }

    @Binding var opening: ReleaseCalendarOpening
    let viewport: CGFloat
    let shows: Bool
    @State private var position = ScrollPosition(idType: String.self)

    private var offset: CGFloat? {
        guard shows, !opening.isOver, viewport > 0, let month = opening.monthRow, let week = opening.todaysWeek else { return nil }
        return ReleaseCalendarOpening.offset(viewport: viewport, month: month, week: week).rounded()
    }

    func body(content: Content) -> some View {
        content
            .scrollPosition($position)
            .onChange(of: offset, initial: true) { _, offset in
                if let offset { position.scrollTo(y: offset) }
            }
            .onChange(of: shows) { was, _ in
                if was { opening.isOver = true }
            }
            .onScrollGeometryChange(for: Stand.self) { Stand($0) } action: { was, now in
                guard let offset, was.isAt(offset), !now.isAt(offset) else { return }
                // In a new room it is the page that has grown: it stood at its end, and now there is space for the place.
                if was.room == now.room { opening.isOver = true } else { position.scrollTo(y: offset) }
            }
            .onScrollPhaseChange { _, phase in
                if phase == .tracking || phase == .interacting { opening.isOver = true }
            }
    }
}
