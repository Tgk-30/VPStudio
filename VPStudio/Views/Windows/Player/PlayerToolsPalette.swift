import SwiftUI

/// A List row can take over the navigation links inside a group of controls.
/// Only the Tools root needs multiple independent destinations in one row.
struct PlayerToolsSurface<Content: View>: View {
    /// Player Tools lays its sections side by side (journey J43); other panels stack.
    var columns = false
    /// Rows in each section, in order, and the list height the panel can give: the columns
    /// are chosen by what fits (batch 6), not by width alone.
    var rowCounts: [Int] = []
    var visibleHeight: CGFloat? = nil
    @ViewBuilder let content: Content

    @State private var moreBelow = false
    @Environment(\.playerToolsCompact) private var compact
    @Environment(\.playerPanelTightMargins) private var tightMargins
    @Environment(\.playerDockPanelMaxHeight) private var layerCap
    @Environment(\.dynamicTypeSize) private var surfaceTypeSize

    /// The list height the panel layer really gives (the caption band included), when it is less.
    private var fittedVisibleHeight: CGFloat? {
        guard let visibleHeight else { return nil }
        guard let layerCap else { return visibleHeight }
        return min(visibleHeight, PlayerDockPanelHeight.listHeight(maxHeight: layerCap,
            accessibility: surfaceTypeSize.isAccessibilitySize, slimTitle: true))
    }

    /// When it must scroll (the largest text sizes), the lower edge fades while more is below.
    var body: some View {
        ScrollView {
            Group {
                if columns {
                    // At the accessibility sizes a 320-pt column wraps most titles onto a second
                    // line, the rows stop being one height, and the panel can't end on a whole row
                    // in every column (candidate 76, largest size with the dock over the picture).
                    PlayerToolsColumns(rowCounts: rowCounts, visibleHeight: fittedVisibleHeight,
                                       maxColumns: surfaceTypeSize.isAccessibilitySize ? 2 : 3) { content }
                } else {
                    VStack(alignment: .leading, spacing: 16) { content }
                }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, PlayerPanelCorners.side())
            .padding(.vertical, compact || tightMargins ? 8 : 16)
            .coordinateSpace(.named(PlayerToolsRowBottoms.space))
            // Its height as laid out in the scroll view, padding included: what the panel needs. Always
            // with the full margins, so that halving them does not change the answer they came from.
            .background {
                GeometryReader { content in
                    Color.clear.preference(key: PlayerToolsContentHeight.self, value: content.size.height
                        + (tightMargins && !compact ? PlayerDockPanelHeight.tightMarginsSave : 0))
                }
            }
        }
        .onScrollGeometryChange(for: Bool.self) { scroll in
            SetupWizardScrollFadePolicy.showsLowerFade(contentHeight: scroll.contentSize.height,
                visibleHeight: scroll.containerSize.height, offset: scroll.contentOffset.y + scroll.contentInsets.top)
        } action: { _, more in
            moreBelow = more
        }
        .mask {
            VStack(spacing: 0) {
                Rectangle().fill(.black)
                LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .top, endPoint: .bottom)
                    .frame(height: moreBelow ? SetupWizardScrollFadePolicy.fadeHeight : 0)
            }
        }
    }
}

struct PlayerToolsDestinationLabel: View {
    let icon: String
    let title: String
    var detail: String? = nil

    var body: some View {
        PlayerToolsMenuRow(icon: icon, title: title, value: detail, opensPage: true)
    }
}

/// Player Tools' sections as columns: three when the width allows (Playback | Picture & View |
/// More), two in between, one when narrower. Each section keeps its rows at their own height,
/// placed in the shortest column (journey J43).
struct PlayerToolsColumns: Layout {
    static let columnWidth: CGFloat = 320
    static let spacing: CGFloat = 16
    /// Three columns and the surface's padding.
    static let preferredWidth: CGFloat = 3 * columnWidth + 2 * spacing + 32

    /// Rows per section, in order; empty leaves the choice to the width.
    var rowCounts: [Int] = []
    /// The height the list can show without scrolling; nil leaves the choice to the width.
    var visibleHeight: CGFloat? = nil
    /// The most columns this panel may use (two at the accessibility text sizes).
    var maxColumns = 3

    /// The most columns the width allows.
    static func columnCount(for width: CGFloat) -> Int {
        guard width.isFinite, width > 0 else { return 1 }
        return max(1, min(3, Int((width + spacing) / (columnWidth * 0.85 + spacing))))
    }

    /// How a column count fills the visible height: rows fully in view in each column and the
    /// rows each column holds.
    struct Fit: Equatable {
        var shown: [Int]
        var held: [Int]
        var total: Int { shown.reduce(0, +) }
        /// Three or more rows in view in every column (or all of a shorter column's rows).
        var showsThreeEach: Bool { zip(shown, held).allSatisfy { held in held.1 == 0 || held.0 >= min(3, held.1) } }
    }

    /// Batch 6 rule: three columns if each shows three rows or more, otherwise two, otherwise
    /// one; when none does, the count that shows the most rows (more columns on a tie).
    static func choose(maxColumns: Int, fit: (Int) -> Fit) -> Int {
        var best = (count: maxColumns, total: -1)
        for count in stride(from: maxColumns, through: 1, by: -1) {
            let result = fit(count)
            if result.showsThreeEach { return count }
            if result.total > best.total { best = (count, result.total) }
        }
        return best.count
    }

    private func arrangement(width: CGFloat, count: Int, subviews: Subviews)
        -> (columnWidth: CGFloat, origins: [CGPoint], sizes: [CGSize], columns: [Int], height: CGFloat) {
        let columnWidth = max(1, (width - CGFloat(count - 1) * Self.spacing) / CGFloat(count))
        var heights = Array(repeating: CGFloat(0), count: count)
        var origins: [CGPoint] = []
        var sizes: [CGSize] = []
        var columns: [Int] = []
        for subview in subviews {
            let column = heights.indices.min { heights[$0] < heights[$1] } ?? 0
            let size = subview.sizeThatFits(ProposedViewSize(width: columnWidth, height: nil))
            let y = heights[column] == 0 ? 0 : heights[column] + Self.spacing
            origins.append(CGPoint(x: CGFloat(column) * (columnWidth + Self.spacing), y: y))
            sizes.append(size)
            columns.append(column)
            heights[column] = y + size.height
        }
        return (columnWidth, origins, sizes, columns, heights.max() ?? 0)
    }

    private func fit(width: CGFloat, count: Int, subviews: Subviews, visible: CGFloat) -> Fit {
        let layout = arrangement(width: width, count: count, subviews: subviews)
        var fit = Fit(shown: Array(repeating: 0, count: count), held: Array(repeating: 0, count: count))
        for index in subviews.indices {
            let rows = index < rowCounts.count ? max(1, rowCounts[index]) : 1
            let height = layout.sizes[index].height
            // The section's title takes the part of its height that isn't rows.
            let row = height / (CGFloat(rows) + 0.4)
            let top = layout.origins[index].y + height - CGFloat(rows) * row
            let column = layout.columns[index]
            fit.held[column] += rows
            for k in 1...rows where top + CGFloat(k) * row <= visible + 0.5 { fit.shown[column] += 1 }
        }
        return fit
    }

    private func count(width: CGFloat, subviews: Subviews) -> Int {
        let most = min(max(1, maxColumns), Self.columnCount(for: width))
        guard let visibleHeight, visibleHeight.isFinite, visibleHeight > 0, !rowCounts.isEmpty else { return most }
        return Self.choose(maxColumns: most) { fit(width: width, count: $0, subviews: subviews, visible: visibleHeight) }
    }

    private func arrangement(width: CGFloat, subviews: Subviews) -> (columnWidth: CGFloat, origins: [CGPoint], height: CGFloat) {
        let layout = arrangement(width: width, count: count(width: width, subviews: subviews), subviews: subviews)
        return (layout.columnWidth, layout.origins, layout.height)
    }

    /// The width to lay out for. SwiftUI also asks for a size at a width of zero (and at no
    /// finite width): one 1-pt column, every section title wrapped a letter per line, over
    /// 1,100 pt tall. The scroll view kept that as its content height, so the panel believed its
    /// rows overflowed, tightened them and still stood at its full height with an empty band
    /// under them (journey J84, read from VPSTUDIO_QA_PANEL on candidates 78 and 79). No panel
    /// is narrower than 248 pt inside its padding, so a width under 120 pt is never a real one.
    static func layoutWidth(proposed: CGFloat?) -> CGFloat {
        guard let proposed, proposed.isFinite, proposed >= 120 else { return preferredWidth - 32 }
        return proposed
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = Self.layoutWidth(proposed: proposal.width)
        return CGSize(width: width, height: arrangement(width: width, subviews: subviews).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = arrangement(width: bounds.width, subviews: subviews)
        for (subview, origin) in zip(subviews, layout.origins) {
            subview.place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), anchor: .topLeading,
                          proposal: ProposedViewSize(width: layout.columnWidth, height: nil))
        }
    }
}

/// Wraps whole options into balanced rows (the streaming-quality chooser).
struct PlayerToolsGrid: Layout {
    let minimumWidth: CGFloat
    let singleColumn: Bool
    private let gap: CGFloat = 8

    func rowCounts(count: Int, width: CGFloat) -> [Int] {
        guard count > 0 else { return [] }
        let capacity: Int
        if singleColumn || width < 2 * minimumWidth + gap {
            capacity = 1
        } else {
            capacity = width >= 3 * minimumWidth + 2 * gap ? 3 : 2
        }
        let rows = (count + capacity - 1) / capacity
        // Balance seven tools as 3/2/2 rather than leaving one stranded.
        return (0..<rows).map { count / rows + ($0 < count % rows ? 1 : 0) }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? max(0, $0) : nil } ?? (minimumWidth * 3 + 2 * gap)
        return CGSize(width: width, height: arrange(width: width, subviews: subviews).last?.rect.maxY ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (index, rect) in arrange(width: bounds.width, subviews: subviews) {
            subviews[index].place(at: CGPoint(x: bounds.minX + rect.minX, y: bounds.minY + rect.minY),
                                  anchor: .topLeading, proposal: ProposedViewSize(rect.size))
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [(index: Int, rect: CGRect)] {
        let order = Array(subviews.indices)
        var frames: [(Int, CGRect)] = []
        var y: CGFloat = 0
        for columns in rowCounts(count: order.count, width: width) {
            let tile = (width - CGFloat(columns - 1) * gap) / CGFloat(columns)
            let row = order[frames.count..<(frames.count + columns)]
            let height = row.reduce(VPSpace.minTapTarget) { tallest, index in
                max(tallest, subviews[index].sizeThatFits(.init(width: tile, height: nil)).height)
            }
            for (column, index) in row.enumerated() {
                frames.append((index, CGRect(x: CGFloat(column) * (tile + gap), y: y, width: tile, height: height)))
            }
            y += height + gap
        }
        return frames
    }
}
