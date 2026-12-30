#if os(visionOS)
import SwiftUI

extension EnvironmentValues {
    /// The tallest the room's control panel may be, glass and padding included, from the deck's
    /// top line down to the lowest row the room allows. The room works it out from its picture and
    /// its seat only (never from the panel's own size), so a page cannot change it.
    @Entry var roomPanelHeight: CGFloat = .infinity
}

/// What a room leaves below its picture for the control panel, handed from the room's scene to the
/// panel it holds.
@MainActor @Observable
final class RoomPanelSpace {
    /// The panel's own padding inside its glass (see `ImmersivePlayerControlsView`).
    nonisolated static let topPadding: CGFloat = 20
    nonisolated static let bottomPadding: CGFloat = 16

    private(set) var height: CGFloat = .infinity

    func offer(_ points: CGFloat?) {
        guard let points, points.isFinite, points > 0 else { return }
        let whole = points.rounded(.down)
        if height != whole { height = whole }
    }
}

/// The one Back every page of the room's panel starts with: round, at the left.
struct RoomPanelBackButton: View {
    let label: LocalizedStringKey
    var identifier = "room.panel.back"
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.left")
                .font(.callout.weight(.semibold))
                .frame(width: ImmersiveControlsPolicy.controlButtonDiameter,
                       height: ImmersiveControlsPolicy.controlButtonDiameter)
                .background(.white.opacity(0.10), in: VPPillShape())
                .contentShape(VPPillShape())
        }
        .buttonStyle(PlayerTransportPressStyle())
        .hoverEffect(.highlight)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}

/// A page's first row: Back, then the title. The right end is for the page's own action only.
struct RoomPanelHeader<Action: View>: View {
    let title: LocalizedStringKey
    let backLabel: LocalizedStringKey
    let onBack: () -> Void
    var backIdentifier = "room.panel.back"
    @ViewBuilder let action: Action

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                RoomPanelBackButton(label: backLabel, identifier: backIdentifier, action: onBack)
                heading.fixedSize()
                Spacer(minLength: 0)
                action
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    RoomPanelBackButton(label: backLabel, identifier: backIdentifier, action: onBack)
                    heading.fixedSize(horizontal: false, vertical: true)
                }
                action
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var heading: some View {
        Text(title)
            .font(.title3.weight(.semibold))
            .accessibilityAddTraits(.isHeader)
            .reportsCinemaLightLayoutFrame("title")
    }
}

/// One page of the room's control panel. The page is as tall as its rows, up to what the room
/// leaves below its picture (`roomPanelHeight`); past that the rows scroll between a header and a
/// footer that stay. It never shrinks its type and never grows over the picture.
struct RoomPanelPage<Action: View, Content: View, Footer: View>: View {
    let title: LocalizedStringKey
    let backLabel: LocalizedStringKey
    let onBack: () -> Void
    /// False for a page that scrolls inside itself; it gets the same height instead.
    var scrolls = true
    @ViewBuilder let action: Action
    @ViewBuilder let content: Content
    @ViewBuilder let footer: Footer
    @Environment(\.roomPanelHeight) private var panelHeight

    var body: some View {
        RoomPageLayout(limit: panelHeight - RoomPanelSpace.topPadding - RoomPanelSpace.bottomPadding, spacing: 12) {
            RoomPanelHeader(title: title, backLabel: backLabel, onBack: onBack) { action }
                .layoutValue(key: RoomPageLayout.Part.self, value: .header)
            Group {
                if scrolls {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) { content }
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .scrollIndicatorsFlash(onAppear: true)
                    .defaultScrollAnchor(.top)
                    .accessibilityIdentifier("room.panel.page")
                } else {
                    VStack(alignment: .leading, spacing: 12) { content }
                }
            }
            .layoutValue(key: RoomPageLayout.Part.self, value: .rows)
            VStack(alignment: .leading, spacing: 0) { footer }
                .frame(maxWidth: .infinity, alignment: .leading)
                .layoutValue(key: RoomPageLayout.Part.self, value: .footer)
        }
        .foregroundStyle(.white)
    }
}

/// A page's ways on (Find Subtitles, Browse Episodes): two side by side with one height, as one
/// group, or one under another at the accessibility text sizes.
struct RoomPanelToolGrid<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        RoomPanelToolLayout(columns: textSize.isAccessibilitySize ? 1 : 2, spacing: 8) { content }
    }
}

/// Equal columns, each row as tall as its tallest tool. A last tool on its own takes the full row.
struct RoomPanelToolLayout: Layout {
    let columns: Int
    let spacing: CGFloat

    private func frames(width: CGFloat, _ subviews: Subviews) -> (frames: [CGRect], height: CGFloat) {
        let count = max(1, columns)
        var frames: [CGRect] = [], y: CGFloat = 0
        for start in stride(from: 0, to: subviews.count, by: count) {
            let row = start..<min(start + count, subviews.count)
            let cell = max(0, (width - spacing * CGFloat(row.count - 1)) / CGFloat(row.count))
            let height = row.map { subviews[$0].sizeThatFits(ProposedViewSize(width: cell, height: nil)).height.rounded(.up) }.max() ?? 0
            for (column, _) in row.enumerated() {
                frames.append(CGRect(x: CGFloat(column) * (cell + spacing), y: y, width: cell, height: height))
            }
            y += height + spacing
        }
        return (frames, max(0, y - spacing))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        return CGSize(width: width, height: frames(width: width, subviews).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (index, frame) in frames(width: bounds.width, subviews).frames.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), anchor: .topLeading,
                                  proposal: ProposedViewSize(frame.size))
        }
    }
}

/// The room's panel (always the last subview) with what can stand with it: Up Next, Skip, the state
/// of an expansion. Over the transport deck they sit above it. An open page keeps its place on the
/// deck's line and its type: they go below it, and the page gives up rows, not size, so that all of
/// it together stays inside what the room leaves (U35). Worked out in one layout pass.
struct RoomPanelStack: Layout {
    /// What the room leaves below its picture while a page is open; nil for the transport deck.
    let pageLimit: CGFloat?
    var spacing: CGFloat = VPSpace.tight

    private struct Placed { let index: Int; let size: CGSize; let proposal: ProposedViewSize }

    private func arrange(_ subviews: Subviews) -> [Placed] {
        guard let panel = subviews.indices.last else { return [] }
        let width = subviews[panel].sizeThatFits(.unspecified).width
        let others: [Placed] = subviews.indices.dropLast().compactMap { index in
            // Always a width, also its own: a card asked without one counts its text as a single line and
            // then wraps it.
            let own = pageLimit == nil ? subviews[index].sizeThatFits(.unspecified).width.rounded(.up) : width
            let proposal = ProposedViewSize(width: min(own, width), height: nil)
            let size = subviews[index].sizeThatFits(proposal)
            return size.height > 0 ? Placed(index: index, size: size, proposal: proposal) : nil
        }
        guard let pageLimit else {
            return others + [Placed(index: panel, size: subviews[panel].sizeThatFits(.unspecified), proposal: .unspecified)]
        }
        let left = pageLimit - others.reduce(0) { $0 + $1.size.height + spacing }
        let proposal = ProposedViewSize(width: width, height: left.isFinite ? max(0, left) : nil)
        return [Placed(index: panel, size: subviews[panel].sizeThatFits(proposal), proposal: proposal)] + others
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let placed = arrange(subviews)
        return CGSize(width: placed.map(\.size.width).max() ?? 0,
                      height: placed.reduce(0) { $0 + $1.size.height } + spacing * CGFloat(max(0, placed.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for part in arrange(subviews) {
            subviews[part.index].place(at: CGPoint(x: bounds.maxX, y: y), anchor: .topTrailing, proposal: part.proposal)
            y += part.size.height + spacing
        }
    }
}

/// Header and footer at their own heights, the rows in what is left. Worked out inside one layout
/// pass from the width and the limit: nothing is stored and nothing is reported back.
struct RoomPageLayout: Layout {
    /// The rows take what the panel offers when Up Next stands with the page (`RoomPanelStack`).
    private func allowed(_ offered: CGFloat?) -> CGFloat { min(limit, offered ?? .infinity) }

    enum Part: LayoutValueKey {
        case header, rows, footer
        static let defaultValue: Part = .rows
    }

    /// Rows are never squeezed below this, whatever the header needs.
    static let shortestRows: CGFloat = 96
    let limit: CGFloat
    let spacing: CGFloat

    private struct Placed { let index: Int; let y: CGFloat; let height: CGFloat }

    private func arrange(width: CGFloat?, limit: CGFloat, _ subviews: Subviews) -> (rows: [Placed], height: CGFloat) {
        let own = subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height.rounded(.up) }
        let shown = subviews.indices.filter { own[$0] > 0 }
        let fixed = shown.filter { subviews[$0][Part.self] != .rows }.reduce(0) { $0 + own[$1] }
            + spacing * CGFloat(max(0, shown.count - 1))
        var y: CGFloat = 0
        var placed: [Placed] = []
        for index in shown {
            let height = subviews[index][Part.self] == .rows ? min(own[index], max(limit - fixed, Self.shortestRows)) : own[index]
            placed.append(Placed(index: index, y: y, height: height))
            y += height + spacing
        }
        return (placed, max(0, y - spacing))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        return CGSize(width: width, height: arrange(width: width, limit: allowed(proposal.height), subviews).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for part in arrange(width: bounds.width, limit: allowed(proposal.height), subviews).rows {
            subviews[part.index].place(at: CGPoint(x: bounds.minX, y: bounds.minY + part.y), anchor: .topLeading,
                                       proposal: ProposedViewSize(width: bounds.width, height: part.height))
        }
    }
}
#endif
