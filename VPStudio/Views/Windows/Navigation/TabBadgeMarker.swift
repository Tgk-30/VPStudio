import SwiftUI

struct TabBadgeMarker: View {
    let tab: SidebarTab
    let calendarNewEpisodeCount: Int
    let dotSize: CGFloat

    /// How far the marker reaches back over the glyph it hangs on.
    static let glyphOverlap: CGFloat = 6
    /// A ring in the bar's own tint, so the marker reads against the glyph and a selected tile.
    private static let ringWidth: CGFloat = 1.5

    var body: some View {
        let ring = VPColor.nativeGlassTint.opacity(0.72)
        Group {
            if tab == .calendar {
                Text(TabBadgePolicy.countLabel(calendarNewEpisodeCount))
                    .font(.caption2.weight(.bold)).monospacedDigit()
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .fixedSize(horizontal: true, vertical: true)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4).frame(minWidth: 18, minHeight: 18)
                    .background(Color(red: 0.13, green: 0.32, blue: 0.59), in: Capsule(style: .continuous))
                    .padding(Self.ringWidth)
                    .background(ring, in: Capsule(style: .continuous))
            } else {
                Circle().fill(TabBadgePolicy.badgeColor(for: tab)).frame(width: dotSize, height: dotSize)
                    .padding(Self.ringWidth)
                    .background(ring, in: Circle())
            }
        }
        .accessibilityHidden(true)
    }
}

extension TabBadgeMarker {
    /// How far past the glyph's trailing edge a marker may reach when its tab says nothing.
    static let defaultReach: CGFloat = 14

    /// How far a marker `width` wide lies back over its glyph: `glyphOverlap`, or more when
    /// the marker is a long count that would otherwise leave its tile (`reach` is the room
    /// between the glyph's trailing edge and the tile's).
    static func overlap(width: CGFloat, reach: CGFloat) -> CGFloat {
        max(glyphOverlap, width - max(0, reach))
    }
}

extension View {
    /// Hangs a tab's marker on this glyph's top trailing corner: centred on the glyph's top
    /// edge and reaching `glyphOverlap` back over it. The marker keeps its own size whatever
    /// the glyph proposes, and the glyph keeps the tab's centre.
    ///
    /// The overlay is built here, around one stack, because the guides only count on the
    /// overlay's own view. With the tab's `if` directly inside the overlay SwiftUI aligns
    /// the condition by its bounds, and the marker lands inside the glyph (candidate 85).
    func tabBadgeOnGlyphCorner<Marker: View>(reach: CGFloat = TabBadgeMarker.defaultReach,
                                             @ViewBuilder _ marker: () -> Marker) -> some View {
        overlay(alignment: .topTrailing) {
            ZStack { marker() }
                .fixedSize()
                .alignmentGuide(.trailing) {
                    $0[HorizontalAlignment.leading] + TabBadgeMarker.overlap(width: $0.width, reach: reach)
                }
                .alignmentGuide(.top) { $0[VerticalAlignment.center] }
        }
    }
}
