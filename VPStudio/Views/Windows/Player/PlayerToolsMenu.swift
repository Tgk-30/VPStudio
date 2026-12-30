import SwiftUI

/// What the dock's Player Tools menu lists and in what order. Each tool has
/// one home, the most-used groups come first, and a group with nothing
/// available is left out rather than shown empty.
struct PlayerToolsMenuPlan: Equatable {
    enum Tool: String, CaseIterable, Hashable, Identifiable {
        case nextEpisode, serverNext
        case volume, audio, speed, repeatAndStep, jump, chapters, chapterStart, episodes, serverEpisodes
        case picture, versions, zoom, windowFit, viewing, surroundings, moveDock
        case information, phoneRemote, customize, settings

        var id: String { rawValue }
    }

    enum Group: String, CaseIterable, Identifiable {
        case upNext, playback, picture, more

        var id: String { rawValue }
        var title: String? {
            switch self {
            case .upNext: nil
            case .playback: "Playback"
            case .picture: "Picture & View"
            case .more: "More"
            }
        }

        var tools: [Tool] {
            switch self {
            case .upNext: [.nextEpisode, .serverNext]
            case .playback: [.volume, .audio, .speed, .repeatAndStep, .jump, .chapters, .chapterStart, .episodes, .serverEpisodes]
            case .picture: [.picture, .versions, .zoom, .windowFit, .viewing, .surroundings, .moveDock]
            case .more: [.information, .phoneRemote, .customize, .settings]
            }
        }
    }

    struct Section: Equatable, Identifiable {
        let group: Group
        let tools: [Tool]
        var id: Group { group }
    }

    /// Always offered while the menu is open; the rest depend on the video.
    static let permanentTools: Set<Tool> = [.audio, .versions, .information, .customize, .settings]

    let sections: [Section]

    init(available: Set<Tool>) {
        var shown = available.union(Self.permanentTools)
        // One Next action: the device's own episode wins over the YAWF fallback.
        if shown.contains(.nextEpisode) { shown.remove(.serverNext) }
        sections = Group.allCases.compactMap { group in
            let tools = group.tools.filter(shown.contains)
            return tools.isEmpty ? nil : Section(group: group, tools: tools)
        }
    }

    var tools: [Tool] { sections.flatMap(\.tools) }

    /// What the dock had no room for moves into Tools. The movie window and
    /// the Customize preview both read this from the same dock plan.
    static func dockOverflow(_ plan: PlayerChromeLayoutPolicy.DockPlan, showsSpeedShortcut: Bool,
                             hasNextEpisode: Bool) -> Set<Tool> {
        var tools: Set<Tool> = []
        if !plan.showsInlineVolume { tools.insert(.volume) }
        if showsSpeedShortcut && !plan.showsSpeedInRow { tools.insert(.speed) }
        if hasNextEpisode && !plan.showsNextInRow { tools.insert(.nextEpisode) }
        return tools
    }
}

extension PlayerToolsMenuPlan.Tool {
    /// The row leads to a page of its own (and shows a chevron); the rest act
    /// in place. Jump to Time opens its page inside Tools.
    var opensPage: Bool {
        switch self {
        case .audio, .repeatAndStep, .jump, .chapters, .episodes, .serverEpisodes, .picture, .versions, .viewing,
             .information, .phoneRemote, .customize, .settings: true
        case .nextEpisode, .serverNext, .volume, .speed, .chapterStart, .zoom, .windowFit, .surroundings,
             .moveDock: false
        }
    }

    /// Rows that open a picker or sheet hand off through the player's one
    /// dispatcher, the same path the dock's own buttons use.
    var quickTool: PlayerQuickTool? {
        switch self {
        case .audio: .audio
        case .viewing: .viewing
        case .episodes: .episodes
        case .customize: .customize
        case .surroundings: .surroundings
        default: nil
        }
    }
}

extension PlayerAppleTheaterPolicy {
    /// A row value, not a sentence. The Viewing sheet explains the rest.
    static func viewingToolValue(readiness: ExpansionReadiness, canQueueNative: Bool,
                                 systemRefusedExpansion: Bool = false) -> String? {
        switch readiness {
        case .ready: systemRefusedExpansion ? "Unavailable" : nil
        case .waitingForWindow: "Preparing"
        case .waitingForPlayer: canQueueNative ? "Preparing" : nil
        case .waitingForSeek: "After seek"
        case .positionUnconfirmed: "Check position"
        case .compatibility: "Window only"
        case .customStereo: "3D window"
        case .sourceFailed: "Unavailable"
        case .unavailable: nil
        }
    }
}

/// The window-fit (shape) action, from the dock or from Tools.
enum PlayerWindowFitPolicy {
    /// A Tools row acts only on the menu it was tapped in: the same source,
    /// the menu still open on its root, and the shape not back on the dock.
    static func acceptsToolsTap(tappedRevision: UUID, currentRevision: UUID, isToolsOpen: Bool,
                                showsToolsPage: Bool, isPinned: Bool, dockShowsShape: Bool) -> Bool {
        tappedRevision == currentRevision && isToolsOpen && !showsToolsPage && isPinned && !dockShowsShape
    }

    /// Freeform and the fitted shape swap. A tap made against a selection
    /// that has since changed, or is no longer offered, does nothing.
    static func toggled(from selection: AspectRatioSelection, current: AspectRatioSelection,
                        offered: AspectRatioSelection?) -> AspectRatioSelection? {
        guard selection == current, offered == selection else { return nil }
        return selection == .freeform ? .auto : .freeform
    }
}

/// A titled card of rows separated by hairlines.
struct PlayerToolsGroup<Content: View>: View {
    let title: String?
    @ViewBuilder let content: Content
    @Environment(\.playerToolsCompact) private var compact

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 3 : 6) {
            if let title {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .textCase(.uppercase)
                    .tracking(0.6)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 12)
                    .accessibilityAddTraits(.isHeader)
            }
            VStack(spacing: 0) {
                Group(subviews: content) { rows in
                    ForEach(rows) { row in
                        if row.id != rows.first?.id {
                            Divider().padding(.leading, 50)
                        }
                        row
                    }
                }
            }
            .padding(.horizontal, 4)
            .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: VPRadius.control))
        }
        .accessibilityElement(children: .contain)
    }
}

/// Icon, name and the current value on one line. A row that opens a page
/// shows a chevron; one that acts shows none.
struct PlayerToolsMenuRow: View {
    let icon: String
    let title: String
    var value: String? = nil
    var opensPage = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.playerToolsCompact) private var compact
    @ScaledMetric(relativeTo: .body) private var iconSize = 18.0

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: iconSize, weight: .medium))
                .foregroundStyle(VPColor.accent)
                .frame(width: max(26, iconSize * 1.45))
                .accessibilityHidden(true)
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body.weight(.medium))
                    // Every row keeps the value line, so rows are one height and the columns'
                    // rows line up: an overflowing panel can stop on a whole row (batch 8).
                    Text(value ?? " ").font(.subheadline).foregroundStyle(.secondary)
                        .opacity(value == nil ? 0 : 1)
                        .accessibilityHidden(value == nil)
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            } else {
                Text(title).font(.body.weight(.medium)).lineLimit(1)
                    .layoutPriority(1)
                Spacer(minLength: 8)
                if let value {
                    // Two lines at most, never cut: "fallback" vs "Direct" is the point.
                    Text(value).font(.subheadline).foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            // A row that acts shows no chevron but keeps its place, so the values end on one line.
            if opensPage || (value != nil && !typeSize.isAccessibilitySize) {
                Image(systemName: "chevron.forward")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .opacity(opensPage ? 1 : 0)
                    .accessibilityHidden(true)
            }
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: compact ? 52 : VPSpace.minTapTarget, alignment: .leading)
        // Its lower edge in the Tools list, so an overflowing panel can stop on a whole row.
        .background {
            GeometryReader { row in
                let frame = row.frame(in: .named(PlayerToolsRowBottoms.space))
                Color.clear.preference(key: PlayerToolsRowBottoms.self,
                                       value: [PlayerToolsRowBottoms.Span(top: frame.minY, bottom: frame.maxY)])
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: VPRadius.control - 4))
        #if os(visionOS)
        .hoverEffect(.highlight)
        #endif
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(value ?? ""))
    }
}

/// Dim Surroundings, with a failed save explained under its own row rather
/// than at the foot of the menu.
struct PlayerToolsSurroundingsRow: View {
    let isDimmed: Bool
    var feedback: String?
    var isEnabled = true
    var accessibilityValue: String
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: action) {
                PlayerToolsMenuRow(icon: isDimmed ? "sun.min.fill" : "sun.max", title: "Dim Surroundings",
                                   value: isDimmed ? "On" : "Off", opensPage: PlayerToolsMenuPlan.Tool.surroundings.opensPage)
            }
            .accessibilityLabel("Dim Surroundings")
            .accessibilityValue(accessibilityValue)
            .accessibilityIdentifier("player.tools.surroundings")
            .disabled(!isEnabled)
            if let feedback {
                Text(feedback)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 50)
                    .padding(.trailing, 8)
                    .padding(.bottom, 8)
                    .accessibilityIdentifier("player.tools.surroundings.feedback")
            }
        }
    }
}

extension View {
    /// Marks a block of a stacked dock panel (the now-playing details) as one row, so an
    /// overflowing panel can end below it rather than through it (owner item 4).
    func playerToolsRowSpan() -> some View {
        background {
            GeometryReader { row in
                let frame = row.frame(in: .named(PlayerToolsRowBottoms.space))
                Color.clear.preference(key: PlayerToolsRowBottoms.self,
                                       value: [PlayerToolsRowBottoms.Span(top: frame.minY, bottom: frame.maxY)])
            }
        }
    }
}

/// A stacked panel's content height, measured inside its scroll view.
struct PlayerToolsContentHeight: PreferenceKey {
    static var defaultValue: CGFloat { 0 }
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// The lower edges of the Tools rows inside the list's content (batch 8).
struct PlayerToolsRowBottoms: PreferenceKey {
    struct Span: Equatable, Sendable {
        let top: CGFloat
        let bottom: CGFloat
    }
    static let space = "player.tools.list"
    static var defaultValue: [Span] { [] }
    static func reduce(value: inout [Span], nextValue: () -> [Span]) { value += nextValue() }

    /// The lowest row edge at or above `limit` that cuts no row in any column.
    static func wholeRowEdge(_ rows: [Span], limit: CGFloat) -> CGFloat? {
        rows.map(\.bottom).filter { $0 > 0 && $0 <= limit + 0.5 }.sorted(by: >).first { edge in
            rows.allSatisfy { $0.bottom <= edge + 0.5 || $0.top >= edge - 0.5 }
        }
    }
}
