import SwiftUI

extension PlayerSubtitleSelectionPresentation {
    /// The bubble still identifies the action. Use the label below it for
    /// the current language, never a release name or an inferred preference.
    func dockCaption(locale: Locale = .current) -> String? {
        guard case .semanticTrack(let track, _) = self,
              let language = track.language, let name = locale.localizedString(forLanguageCode: language) else { return nil }
        if let tag = track.languageTag {
            return tag.count <= 7 ? tag.uppercased() : language.uppercased()
        }
        // The language as the picker names the track, in its own language
        // ("Français", not "French"); journey J32.
        let own = Locale(identifier: language)
        let autonym = own.localizedString(forLanguageCode: language).map { $0.prefix(1).uppercased(with: own) + $0.dropFirst() } ?? name
        return autonym.count <= 8 ? autonym : language.uppercased()
    }
}

/// One presentation, not a persisted track preference. A stream can acquire
/// another player item, or the viewer can reopen the menu on the same item.
struct PlayerDockSubtitleVisit: Identifiable, Equatable {
    let id = UUID()
    let source: PlayerSourceChoicePolicy.WindowedContext
    let item: ObjectIdentifier

    init?(source: PlayerSourceChoicePolicy.WindowedContext, item: AnyObject?) {
        guard let item else { return nil }
        self.source = source
        self.item = ObjectIdentifier(item)
    }

    func owns(source: PlayerSourceChoicePolicy.WindowedContext, item: AnyObject?) -> Bool {
        self.source == source && item.map(ObjectIdentifier.init) == self.item
    }

    @MainActor
    func apply(ifCurrent current: Self?, source: PlayerSourceChoicePolicy.WindowedContext,
               item: AnyObject?, select: () -> Bool) -> Result {
        guard current == self, owns(source: source, item: item) else { return .retired }
        return select() ? .selected : .refresh
    }

    enum Result { case selected, refresh, retired }
}

/// Where Subtitles' actions sit at the largest text sizes in the window. With the dock over
/// the picture about 300 pt is free above it: under the tracks, the three actions wrapped to
/// two rows and left the tracks 75 pt, less than one row (candidate 81, "Français" cut through
/// its second line). Beside the tracks they leave the list the panel's whole height.
enum PlayerDockSubtitlesArrangement {
    /// The panel's width with the actions beside the tracks.
    static let besideWidth: CGFloat = 640
    /// In a narrower panel the tracks' names would wrap beside the actions: they stay underneath.
    static let minimumBesideWidth: CGFloat = 600
    static let actionSpacing: CGFloat = 8
    /// The panel's own padding, its header and the gap under it.
    static let chromeHeight: CGFloat = 16 + VPSpace.minTapTarget + 4

    static func panelWidth(limit: CGFloat, container: CGSize, accessibility: Bool, inWindow: Bool) -> CGFloat {
        guard accessibility else { return min(limit, 384) }
        let room = container.width.isFinite && container.width > 0 ? container.width - 40 : 0
        guard inWindow, room >= minimumBesideWidth else { return min(limit, 480) }
        return min(room, besideWidth)
    }

    /// Only where the column of actions is whole: each is one 60-pt target.
    static func actionsBeside(panelWidth: CGFloat, maxHeight: CGFloat, actions: Int) -> Bool {
        guard panelWidth >= minimumBesideWidth, actions > 0 else { return false }
        let column = CGFloat(actions) * VPSpace.minTapTarget + CGFloat(actions - 1) * actionSpacing
        return maxHeight >= chromeHeight + column
    }
}

/// Switch tracks and correct timing without covering the movie with a sheet.
/// Online lookup, file import and translation still live in the full picker.
struct PlayerDockSubtitles: View {
    struct Choice: Identifiable {
        enum ID: Hashable {
            case native(String), compatibility(String), bitmap(Int32), loaded(Int)
        }

        let id: ID
        let track: PlayerTitlePreferences.Track
        let selected: Bool
        var detail: String? = nil
        let select: @MainActor () -> Bool

        /// Keep the regional identity in the title. A release-specific name
        /// like “Signs & Songs” still needs a language, but “English · EN”
        /// wastes a line beside the checkmark at larger text sizes.
        var title: String {
            PlayerTrackNamePolicy.subtitleTitle(track.name, language: track.preferredLanguageIdentifier)
        }

        func details(for title: String) -> String? {
            let labels = [PlayerTrackNamePolicy.languageDetail(track, title: title), detail].compactMap { $0 }
            return labels.isEmpty ? nil : labels.joined(separator: " · ")
        }
    }

    let choices: [Choice]
    let isOff: Bool
    let canFind: Bool
    let container: CGSize
    /// The space above the dock less the subtitle line's band (PlayerSpeedPanelSize), when known.
    var aboveDockHeight: CGFloat? = nil
    /// The video's own tracks are still being read (Subtitles pressed as the film starts).
    var isReading = false
    let choose: (Choice) -> Void
    let turnOff: () -> Void
    let manage: () -> Void
    let find: () -> Void
    let close: () -> Void
    var timing: PlayerDockSubtitleTiming? = nil
    @State var syncTarget: PlayerDockSubtitleTiming.Target? = nil
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.isPlayerDockPanel) private var inWindowPanel
    @Environment(\.playerDockPanelMaxHeight) private var layerCap
    // nil is browsing. An empty query keeps the field and keyboard available.
    @State var query: String? = nil
    @FocusState private var editingFilter: Bool
    @State private var hasShownTracks = false
    /// The track that heads a long list, taken once when the panel has tracks to show and the video's
    /// own have been read: choosing another marks it where it stands. A list must not move under the
    /// finger. A loaded file is listed before the video's tracks; taken then, a chosen track of the
    /// video never headed the list. While they are read the list still grows, so the lead is live.
    @State private var leadingTrack: Choice.ID?
    @State private var hasLeadingTrack = false
    /// Up to this many rows are all in view at the ordinary sizes, so they keep their own order
    /// from one opening to the next as well.
    static let shortListCount = 4

    var orderedChoices: [Choice] {
        if choices.count <= Self.shortListCount, !typeSize.isAccessibilitySize { return choices }
        let lead = hasLeadingTrack ? leadingTrack : currentTrack
        guard let lead, let index = choices.firstIndex(where: { $0.id == lead }), index > 0 else { return choices }
        var result = choices
        let current = result.remove(at: index)
        result.insert(current, at: 0)
        return result
    }

    private var currentTrack: Choice.ID? { isOff ? nil : choices.first(where: \.selected)?.id }

    func results(for query: String?) -> [Choice] {
        guard let query else { return orderedChoices }
        let filter = PlayerTrackFilter(query)
        guard filter.isActive else { return orderedChoices }
        return orderedChoices.filter { filter.matches($0.track) }
    }

    private var menuSize: PlayerToolsMenuSize {
        PlayerToolsMenuSize(container: container, usesAccessibilityText: typeSize.isAccessibilitySize)
    }
    private var panelWidth: CGFloat {
        PlayerDockSubtitlesArrangement.panelWidth(limit: menuSize.maxWidth, container: container,
            accessibility: typeSize.isAccessibilitySize, inWindow: inWindowPanel)
    }
    private var heightCap: CGFloat { min(menuSize.maxHeight, aboveDockHeight ?? .infinity, layerCap ?? .infinity) }
    /// The largest sizes in the window, browsing a list of tracks: the actions stand beside it.
    private var actionsBeside: Bool {
        typeSize.isAccessibilitySize && inWindowPanel && query == nil && !choices.isEmpty
            && PlayerDockSubtitlesArrangement.actionsBeside(panelWidth: panelWidth, maxHeight: heightCap,
                actions: 1 + (timing == nil ? 0 : 1) + (canFind ? 1 : 0))
    }

    var body: some View {
        let maxHeight = heightCap
        return VStack(alignment: .leading, spacing: 4) {
            if let timing, syncTarget == timing.target, query == nil {
                PlayerDockSubtitleSyncPage(timing: timing, back: { syncTarget = nil }, close: close)
            } else {
                // Type-erased: with the list, its filter header and the wrapping foot inline, this
                // body's type passed the 8 KB budget the other screens keep (ScreenBodySizeBudgetTests).
                AnyView(tracks)
            }
        }
        .onChange(of: choices.isEmpty, initial: true) { _, empty in
            if !empty { hasShownTracks = true }
        }
        .onChange(of: choices.isEmpty || isReading, initial: true) { _, unsettled in
            guard !unsettled, !hasLeadingTrack else { return }
            leadingTrack = currentTrack
            hasLeadingTrack = true
        }
        .onChange(of: timing?.target) { _, _ in
            // A new track should never inherit an open set of nudge buttons.
            syncTarget = nil
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(width: panelWidth)
        // An intrinsically sized popover otherwise collapses to a single
        // match and moves the field and footer while the viewer is typing.
        .frame(height: query != nil ? maxHeight : nil)
        .modifier(PlayerDockSubtitlesHeightCap(maxHeight: maxHeight, fitsContent: inWindowPanel))
        .foregroundStyle(.white)
        .playerPanelPage()
        .preferredColorScheme(.dark)
        .accessibilityIdentifier("player.dock.subtitlePicker")
    }

    @ViewBuilder
    private var tracks: some View {
        let filtering = query != nil
        let matches = results(for: query)
        if filtering {
            filterHeader
        } else {
            header
        }
        if choices.isEmpty {
            noTracks
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
        } else if matches.isEmpty {
            Text("No matching tracks")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("player.dock.subtitles.noMatches")
        } else if typeSize.isAccessibilitySize && !filtering {
            // Largest sizes (acceptance Turn AA: "Français" cut to a sliver, actions shortened):
            // every track and the actions, with full labels on their own rows, scroll together
            // under the fixed header, with the lower fade.
            let stack = VStack(alignment: .leading, spacing: 4) {
                trackRows(matches)
                Divider().padding(.horizontal, 8).padding(.vertical, 4)
                footer
            }
            if actionsBeside {
                // Tracks on the leading side, scrolling on whole rows; the actions a fixed column
                // beside them, always whole (PlayerDockSubtitlesArrangement).
                // The line between them is drawn on the actions, not laid out between the two: a
                // divider takes all the height it is offered, so with a third track the panel
                // stood at its cap with 81 pt of empty surface under the last whole row, and
                // pushed the subtitle line up for nothing (candidate 91, over the picture).
                HStack(alignment: .top, spacing: 17) {
                    PlayerFadingScroll(snapsToWholeRows: true) {
                        VStack(alignment: .leading, spacing: 4) { trackRows(matches) }
                    }
                    footer.fixedSize()
                        .overlay(alignment: .leading) {
                            Divider().padding(.vertical, 8).offset(x: -9)
                        }
                }
            } else if inWindowPanel {
                // In the window only the tracks scroll, between the header and the actions; the
                // actions are the panel's fixed foot, always whole, wrapping to whole lines (owner
                // item 4: on 75 "Sync" was half cut and "Find Online" below the edge at rest).
                PlayerFadingScroll(snapsToWholeRows: true) {
                    VStack(alignment: .leading, spacing: 4) { trackRows(matches) }
                }
                .layoutPriority(-1)
                Divider().padding(.horizontal, 8).padding(.vertical, 4)
                footer
            } else {
                ViewThatFits(in: .vertical) {
                    stack.fixedSize(horizontal: false, vertical: true)
                    PlayerFadingScroll { stack }
                }
            }
        } else {
            let rows = trackRows(matches)
            ViewThatFits(in: .vertical) {
                if matches.count <= 4 {
                    VStack(spacing: 4) { rows }.fixedSize(horizontal: false, vertical: true)
                }
                PlayerFadingScroll(snapsToWholeRows: inWindowPanel) {
                    LazyVStack(spacing: 4) { rows }
                }
                .id(query)
            }
            .frame(maxHeight: filtering ? .infinity : nil, alignment: .top)
            .layoutPriority(-1)
        }
        if !(typeSize.isAccessibilitySize && !filtering && !matches.isEmpty && !choices.isEmpty) {
            Divider().padding(.horizontal, 8)
            footer
        }
    }

    /// Never blank: the tracks are being read, went away, or there are none.
    @ViewBuilder
    private var noTracks: some View {
        if hasShownTracks {
            Text("Tracks changed. Open All Options to refresh or add subtitles.")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        } else if isReading {
            HStack(spacing: 10) {
                ProgressView()
                Text("Looking for subtitles in this video…")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("player.dock.subtitles.reading")
        } else {
            PlayerSubtitleTrackEmptyNotice(canFindOnline: canFind, showsFileAction: true)
        }
    }

    private var header: some View {
        HStack(spacing: 4) {
            if choices.count >= PlayerTrackFilter.minimumTrackCount {
                Button { query = "" } label: {
                    ViewThatFits(in: .horizontal) {
                        Label("Filter subtitles", systemImage: "line.3.horizontal.decrease")
                            .labelStyle(.titleAndIcon).fixedSize()
                        Label("Filter", systemImage: "line.3.horizontal.decrease")
                            .labelStyle(.titleAndIcon).fixedSize()
                        Image(systemName: "line.3.horizontal.decrease")
                    }
                    .font(.headline)
                    .padding(.horizontal, 12)
                    .frame(minWidth: VPSpace.minTapTarget, minHeight: VPSpace.minTapTarget)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("Filter subtitle tracks")
                .accessibilityHint("Narrow this list by language, name or caption type.")
                .accessibilityIdentifier("player.dock.subtitles.filter")
                #if os(visionOS)
                .hoverEffect(.highlight)
                #endif
            } else {
                Text("Subtitles")
                    .font(.headline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
                    .padding(.leading, typeSize.isAccessibilitySize ? 4 : 8)
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 0)
            Button(action: turnOff) {
                HStack(spacing: 5) {
                    if isOff { Image(systemName: "checkmark").font(.caption.weight(.bold)) }
                    Text("Off").font(.callout.weight(.semibold))
                }
                .fixedSize()
                .foregroundStyle(.white)
                .padding(.horizontal, typeSize.isAccessibilitySize && container.width < 390 ? 8 : 14)
                .padding(.vertical, 9)
                // Off, when chosen, is the plum selection (J48), not a white fill.
                .background {
                    if isOff { VPNavSelectionBackground(isSelected: true, shape: VPPillShape()) }
                    else { VPPillShape().fill(.white.opacity(0.12)) }
                }
                .frame(minWidth: VPSpace.minTapTarget, minHeight: VPSpace.minTapTarget)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Turn off subtitles")
            .accessibilityAddTraits(isOff ? .isSelected : [])
            .accessibilityIdentifier("player.dock.subtitles.off")
            #if os(visionOS)
            .hoverEffect(.highlight)
            #endif
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.body.weight(.semibold))
                    .frame(width: 40, height: 40)
                    .background(.white.opacity(0.10), in: VPPillShape())
                    .frame(width: VPSpace.minTapTarget, height: VPSpace.minTapTarget)
                    .contentShape(VPPillShape())
            }
            .accessibilityLabel("Close subtitles")
            #if os(visionOS)
            .hoverEffect(.highlight)
            #endif
        }
    }

    private var filterHeader: some View {
        HStack(spacing: 4) {
            Button {
                editingFilter = false
                query = nil
            } label: {
                Image(systemName: "chevron.backward")
                    .frame(width: VPSpace.minTapTarget, height: VPSpace.minTapTarget)
                    .contentShape(VPPillShape())
            }
            .accessibilityLabel("Show all subtitle tracks")
            #if os(visionOS)
            .hoverEffect(.highlight)
            #endif
            TextField("Language or type", text: Binding(
                get: { query ?? "" },
                set: { if query != nil { query = PlayerTrackFilter.boundedQuery($0) } }
            ))
            .textFieldStyle(.plain)
            .autocorrectionDisabled()
            .focused($editingFilter)
            .onAppear { editingFilter = true }
            .onSubmit { editingFilter = false }
            .accessibilityLabel("Filter subtitle tracks")
            .accessibilityIdentifier("player.dock.subtitles.query")
            if query?.isEmpty == false {
                Button {
                    query = ""
                    editingFilter = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .frame(width: VPSpace.minTapTarget, height: VPSpace.minTapTarget)
                        .contentShape(VPPillShape())
                }
                .accessibilityLabel("Clear subtitle filter")
                #if os(visionOS)
                .hoverEffect(.highlight)
                #endif
            }
        }
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
    }

    func trackRows(_ tracks: [Choice]) -> some View {
        ForEach(tracks) { choice in
            let selected = choice.selected && !isOff
            Button { choose(choice) } label: {
                let title = choice.title
                PlayerSubtitleTrackRow(name: title, language: nil, isSelected: selected,
                    role: choice.track.role, status: nil, formatDetail: choice.details(for: title))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget, alignment: .leading)
                    // The chosen track: the plum selection with a tick (batch 7: one mark).
                    .background {
                        if selected { VPNavSelectionBackground(isSelected: true, shape: RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous)) }
                        else { RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous).fill(.white.opacity(0.055)) }
                    }
                    .contentShape(.rect(cornerRadius: VPRadius.control))
                    .playerFadingScrollRow()
            }
            .accessibilityAddTraits(selected ? .isSelected : [])
            #if os(visionOS)
            .hoverEffect(.highlight)
            #endif
        }
    }

    private var footer: some View {
        let quickSync = query == nil ? timing : nil
        let stacked = typeSize.isAccessibilitySize
        // The film is known to have none: the same page as All Options, named for why one goes there.
        let adds = choices.isEmpty && !isReading && !hasShownTracks
        let layout = actionsBeside
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PlayerDockSubtitlesArrangement.actionSpacing))
            : stacked && inWindowPanel ? AnyLayout(FlowLayout(spacing: 8, wrapsWideItems: true))
            : stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            Button(action: manage) {
                quickLabel(adds ? "Add Subtitles" : "All Options", short: adds ? "Add" : "Options",
                           symbol: adds ? "plus" : "slider.horizontal.3")
            }
            .accessibilityLabel(adds ? "Add subtitles" : "All subtitles and tools")
            .accessibilityHint(!adds ? "Opens track search, subtitle files, timing and style."
                               : canFind ? "Opens the full subtitle list, with online search and subtitle files."
                               : "Opens the full subtitle list, where you can open a subtitle file.")
            .accessibilityIdentifier("player.dock.subtitles.manage")
            #if os(visionOS)
            .hoverEffect(.highlight)
            #endif
            if let quickSync {
                Button { syncTarget = quickSync.target } label: {
                    quickLabel("Sync", short: "Sync", symbol: "clock")
                }
                .accessibilityLabel("Adjust subtitle timing")
                .accessibilityValue(quickSync.reading)
                .accessibilityIdentifier("player.dock.subtitles.sync")
                #if os(visionOS)
                .hoverEffect(.highlight)
                #endif
            }
            if canFind {
                Button(action: find) {
                    if quickSync != nil || stacked {
                        quickLabel("Find Online", short: "Online", symbol: "magnifyingglass")
                    } else {
                        ViewThatFits(in: .horizontal) {
                            Label("Find Online", systemImage: "magnifyingglass").fixedSize()
                            Label("Online", systemImage: "magnifyingglass").fixedSize()
                            Image(systemName: "magnifyingglass")
                        }
                        .frame(minWidth: VPSpace.minTapTarget, minHeight: VPSpace.minTapTarget)
                        .padding(.horizontal, 8)
                        .contentShape(Rectangle())
                    }
                }
                .accessibilityLabel("Find subtitles online")
                .accessibilityIdentifier("player.dock.subtitles.find")
                #if os(visionOS)
                .hoverEffect(.highlight)
                #endif
            }
        }
        .font(.callout.weight(.semibold))
        .labelStyle(.titleAndIcon)
    }

    @ViewBuilder
    private func quickLabel(_ title: String, short: String, symbol: String) -> some View {
        if typeSize.isAccessibilitySize && inWindowPanel {
            // A whole chip in the panel's fixed foot, full words; the foot wraps between chips.
            // In the column beside the tracks every chip is the column's width.
            Label(title, systemImage: symbol)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 14)
                .frame(maxWidth: actionsBeside ? .infinity : nil, minHeight: VPSpace.minTapTarget, alignment: .leading)
                .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
        } else if typeSize.isAccessibilitySize {
            // Its own row, full words, wrapping rather than shortening.
            Label(title, systemImage: symbol)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget, alignment: .leading)
                .contentShape(Rectangle())
                .playerFadingScrollRow()
        } else {
            ViewThatFits(in: .horizontal) {
                Label(title, systemImage: symbol).fixedSize()
                Text(short).fixedSize()
                Image(systemName: symbol)
            }
            .frame(minWidth: VPSpace.minTapTarget, maxWidth: .infinity, minHeight: VPSpace.minTapTarget)
            .contentShape(Rectangle())
        }
    }
}

/// A scroll view whose lower edge fades while more is below (as Player Tools).
struct PlayerFadingScroll<Content: View>: View {
    /// In a window panel: the visible height stops on the lowest whole row, so no row is cut at
    /// rest (batch 8). Rows mark themselves with `playerFadingScrollRow()`.
    var snapsToWholeRows = false
    @ViewBuilder let content: Content
    @State private var moreBelow = false
    @State private var rows: [PlayerToolsRowBottoms.Span] = []

    static var space: String { "player.fading.scroll" }

    var body: some View {
        // Snaps to the height it is offered in this layout pass. On 75 it kept the largest
        // height it had ever been given, so a later, smaller panel drew it past its own edge
        // (owner item 4: Subtitles' actions cut at the largest size over the picture).
        PlayerWholeRowsFit(rows: snapsToWholeRows ? rows : []) {
        ScrollView {
            content
                .coordinateSpace(.named(Self.space))
                .onPreferenceChange(PlayerToolsRowBottoms.self) { [$rows] in $rows.wrappedValue = $0 }
        }
            .scrollIndicators(.visible)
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
}

/// A scroll view's height: its content's when that fits the height offered, otherwise the
/// offered height cut back to the lowest whole row inside it (plus the hairline under it).
struct PlayerWholeRowsFit: Layout {
    let rows: [PlayerToolsRowBottoms.Span]

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let offered = child.sizeThatFits(proposal)
        guard !rows.isEmpty, let height = proposal.height, height.isFinite, height > 0 else { return offered }
        let content = child.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)).height
        if content <= height + 0.5 { return CGSize(width: offered.width, height: min(offered.height, content)) }
        guard let edge = PlayerToolsRowBottoms.wholeRowEdge(rows, limit: height - 1) else { return offered }
        return CGSize(width: offered.width, height: min(height, edge + 1))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
    }
}

/// Subtitles' height limit. In the window it is the content's own height, at most `maxHeight`
/// (a flexible `maxHeight` frame grows to whatever it is offered); elsewhere, the frame.
private struct PlayerDockSubtitlesHeightCap: ViewModifier {
    let maxHeight: CGFloat
    let fitsContent: Bool

    func body(content: Content) -> some View {
        if fitsContent {
            PlayerDockPanelFit(maxHeight: maxHeight) { content }
        } else {
            content.frame(maxHeight: maxHeight)
        }
    }
}

extension View {
    /// Marks a row of a PlayerFadingScroll, so a snapping scroll can stop on its edge.
    func playerFadingScrollRow() -> some View {
        background {
            GeometryReader { row in
                let frame = row.frame(in: .named(PlayerFadingScroll<EmptyView>.space))
                Color.clear.preference(key: PlayerToolsRowBottoms.self,
                                       value: [PlayerToolsRowBottoms.Span(top: frame.minY, bottom: frame.maxY)])
            }
        }
    }
}
