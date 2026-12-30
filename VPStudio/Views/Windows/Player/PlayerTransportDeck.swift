import SwiftUI

/// Press feedback for the existing, already-sized transport labels. A
/// second glass button style would add padding and change their hit bounds.
struct PlayerTransportPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .brightness(configuration.isPressed ? -0.20 : 0)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.94 : 1)
    }
}

/// A dock that is shown again stands where the film is now. Showing runs in an animation, which must not carry the bar
/// there from its old place, nor a skip button from its old dimness.
struct PlayerDockCatchUp: ViewModifier {
    @Environment(\.playerDockFollowsClock) private var followsClock

    func body(content: Content) -> some View {
        content.transaction(value: followsClock) { $0.animation = nil }
    }
}

extension View {
    func playerTransportVisibility(_ visible: Bool) -> some View {
        opacity(visible ? 1 : 0)
            .allowsHitTesting(visible)
            .accessibilityHidden(!visible)
            .disabled(!visible)
            .environment(\.playerDockFollowsClock, visible)
    }
}

enum PlayerChromeLayoutPolicy {
    static func primaryToolbarWidth(includesSpeed: Bool) -> CGFloat {
        VPSpace.minTapTarget * (includesSpeed ? 4 : 3)
    }

    // The timeline's enlarged target extends toward the picture, not down
    // into the buttons. Its 22pt slot plus these insets totals 62pt.
    static let timelineHitInsetTop: CGFloat = 40
    static let timelineHitInsetBottom: CGFloat = 0
    static let transportRowSpacing: CGFloat = 10
    static let inlineTimelineMinimumTrackWidth: CGFloat = 144
    // The clocks can stack below the rail inside a single control row.
    // Leave enough width for the rail without reserving inline clock space.
    static let compactTimelineMinimumWidth: CGFloat = 184
    // On a wide picture, let the inline rail grow by up to two targets.
    // A separate timeline already spans the full dock.
    static let compactTimelineExtension = 2 * VPSpace.minTapTarget
    static let actionClusterSpacing: CGFloat = 8
    static let horizontalPadding: CGFloat = 12
    static let transportButtonSpacing: CGFloat = 4
    // Three extra targets beside the slider push Play off center even at
    // maximum width. Auto keeps the slider; explicit pins take priority.
    static let extraSlotsBesideVolume = 2
    static let volumeSliderWidth: CGFloat = 88
    static let volumeSpacing: CGFloat = 8
    static let inlineVolumeWidth = VPSpace.minTapTarget + volumeSpacing + volumeSliderWidth
    static let shortWindowHeight: CGFloat = 500
    static let compactEpisodeDeckWidth: CGFloat = 720
    static let windowSideMargin: CGFloat = 20
    static let detachedDockGap: CGFloat = 16
    // Keep the entire enlarged scrub target inside the ornament, even when
    // Compact reflows its timeline onto a separate row.
    static let detachedTopInset = timelineHitInsetTop - detachedDockGap

    static func compactNowPlaying(height: CGFloat, usesAccessibilityText: Bool) -> Bool {
        // Start small before the first measurement. Don't key this to cue
        // presence or the header will jump every time the speaker changes.
        usesAccessibilityText || !height.isFinite || height <= shortWindowHeight
    }

    static func mountsDock(visible: Bool, ready: Bool, locked: Bool, closing: Bool) -> Bool {
        !locked && !closing && (visible || ready)
    }

    enum DockPresentation: Equatable {
        case hidden, overPicture, belowPicture
    }

    static func dockPresentation(position: PlayerControlPreferences.Position, showsDock: Bool,
                                 isWindowCovered: Bool = false, isSwitchingToSystemPlayer: Bool = false)
        -> DockPresentation {
        guard showsDock, !isWindowCovered else { return .hidden }
        if position == .belowPicture {
            return isSwitchingToSystemPlayer ? .hidden : .belowPicture
        }
        return .overPicture
    }

    static func titleUsesDetachedDock(preferred: Bool, dock: DockPresentation,
                                      heldForScrub: Bool? = nil) -> Bool {
        dock == .belowPicture && (heldForScrub ?? preferred)
    }

    static func transportClusterWidth(includesNext: Bool) -> CGFloat {
        let slots: CGFloat = includesNext ? 4 : 3
        return slots * VPSpace.minTapTarget + (slots - 1) * transportButtonSpacing
    }

    static func compactInlineWidth(includesNext: Bool, includesSpeed: Bool = false) -> CGFloat {
        transportClusterWidth(includesNext: includesNext) + primaryToolbarWidth(includesSpeed: includesSpeed) + actionClusterSpacing * 2
            + horizontalPadding * 2 + compactTimelineMinimumWidth
    }

    private static func stackedActionWidth(includesNext: Bool) -> CGFloat {
        transportClusterWidth(includesNext: includesNext) + primaryToolbarWidth(includesSpeed: false)
            + actionClusterSpacing + horizontalPadding * 2
    }

    static func presentationLayout(preferred: PlayerControlPreferences.Layout, container: CGSize,
                                   usesAccessibilityText: Bool, reservesNext: Bool = false,
                                   heldForScrub: PlayerControlPreferences.Layout? = nil)
        -> PlayerControlPreferences.Layout {
        if let heldForScrub { return heldForScrub }
        guard preferred == .comfortable, !usesAccessibilityText,
              container.height.isFinite, container.height > 0, container.height <= shortWindowHeight,
              container.width.isFinite, container.width > 0 else { return preferred }
        // Only borrow Compact if it removes a row without moving an enabled
        // series shortcut into Tools. Reserve its space before it becomes ready.
        return deckWidth(containerWidth: container.width, compactPreference: true, reservesNext: reservesNext)
            >= compactInlineWidth(includesNext: reservesNext)
            ? .compact : preferred
    }

    struct DockAvailability: Equatable {
        let episodes: Bool
        var audio: Bool
        var window: AspectRatioSelection?
        var versionsAvailable = false
        var zoomAvailable = false
        var chaptersAvailable = false
        var timeJumpAvailable = false
        var pictureAvailable = false

        static func hasAlternative(to current: StreamInfo, in queue: [StreamInfo], scope: PlaybackSessionScope) -> Bool {
            guard queue.count > 1 else { return false }
            let currentID = current.id
            return queue.contains { scope.admits($0) && $0.id != currentID }
        }

        func offers(_ shortcut: PlayerControlPreferences.DockShortcut) -> Bool {
            switch shortcut {
            case .episodes: episodes
            case .chapters: chaptersAvailable
            case .jump: timeJumpAvailable
            case .audio: audio
            case .window: window != nil
            case .zoom: zoomAvailable
            #if os(visionOS)
            case .viewing: true
            case .versions: versionsAvailable
            case .picture: pictureAvailable
            #endif
            case .automatic, .off: false
            }
        }

        var windowSymbol: String {
            window == .freeform ? "aspectratio" : PlayerControlPreferences.DockShortcut.window.symbol
        }

        var windowAction: String { window == .freeform ? "Fit window to video" : "Free Resize" }
    }

    /// The film is about to be shown somewhere else, and the dock is still there.
    enum DockMove: CaseIterable {
        case none
        /// The system has been asked for a room, and it has not appeared.
        case room
        /// A move into Apple's expanded player has been asked for, and it has not begun.
        case applePlayer
        /// A room is open and the window with its dock has come back over it: a pause before the first
        /// picture or during a reconnect, or another version opening while paused.
        case openRoom

        /// Why a control waits, for VoiceOver.
        static let reason = "Changing view"
        /// `shortcut` is nil for Subtitles. The room has its own Subtitles, versions, episodes and viewing places; it has
        /// a timeline and its own screen, but no list of chapters, no time to type and no zoom or shape.
        func reason(for shortcut: PlayerControlPreferences.DockShortcut? = nil) -> String {
            guard self == .openRoom else { return Self.reason }
            switch shortcut {
            case .jump, .chapters, .zoom, .window: return "Not available in a room"
            default: return "Shown in the room"
            }
        }

        /// Apple's player opens only with the subtitle it was asked with: another choice would end the move.
        /// With a room open the room has the list.
        var holdsSubtitles: Bool { self == .applePlayer || self == .openRoom }

        /// Whether a press on this shortcut would be refused. It is then dimmed in its place, and says why.
        /// Versions works while a room is on its way: its list asks nothing of the room, as from Tools.
        func holds(_ shortcut: PlayerControlPreferences.DockShortcut) -> Bool {
            switch self {
            case .none: return false
            case .room:
                switch shortcut {
                case .episodes, .jump, .window, .zoom: return true
                #if os(visionOS)
                case .viewing: return true
                #endif
                default: return false
                }
            case .openRoom:
                switch shortcut {
                case .episodes, .jump, .window: return true
                #if os(visionOS)
                case .picture, .versions, .viewing: return true
                #endif
                default: return false
                }
            case .applePlayer:
                switch shortcut {
                case .audio, .zoom, .automatic, .off: return false
                default: return true
                }
            }
        }
    }

    /// Whether the dock's Subtitles has no film to choose for yet. An opening, a reconnect that keeps the
    /// last picture, or no player at all: paused before the first picture, the opening is given up until Play.
    /// After a failure the full list is offered.
    static func subtitlesHaveNoFilm(hasFailed: Bool, isOpening: Bool, keepsOldPicture: Bool, hasPlayer: Bool, hasPlayed: Bool) -> Bool {
        !hasFailed && (isOpening || keepsOldPicture || !hasPlayer && !hasPlayed)
    }

    /// What such a control says meanwhile. Play is asked for only when the viewer has paused: between two
    /// openings nothing is being prepared for a moment, and the film is on its way without a press.
    static func firstPictureWait(hasPicture: Bool, isPreparing: Bool, isAsked: Bool) -> String {
        hasPicture || isPreparing || isAsked ? "Getting ready" : "Press Play first"
    }

    enum DockVolume {
        case tools, mute, slider

        var compactWidth: CGFloat {
            switch self {
            case .tools: 0
            case .mute: VPSpace.minTapTarget
            case .slider: inlineVolumeWidth + actionClusterSpacing
            }
        }
    }

    struct DockPlan: Equatable {
        let showsNextInRow: Bool
        let showsSpeedInRow: Bool
        var volume: DockVolume
        var layout: PlayerControlPreferences.Layout = .comfortable
        var shortcuts: [PlayerControlPreferences.DockShortcut] = []
        var showsInlineVolume: Bool { volume == .slider }

        init(showsNextInRow: Bool, showsSpeedInRow: Bool, showsInlineVolume: Bool,
             layout: PlayerControlPreferences.Layout = .comfortable,
             shortcuts: [PlayerControlPreferences.DockShortcut] = []) {
            self.showsNextInRow = showsNextInRow
            self.showsSpeedInRow = showsSpeedInRow
            self.volume = showsInlineVolume ? .slider : .tools
            self.layout = layout
            self.shortcuts = shortcuts
        }

        var showsGuide: Bool { shortcuts.contains(.episodes) }
        var showsAudio: Bool { shortcuts.contains(.audio) }
        var showsShape: Bool { shortcuts.contains(.window) }
        #if os(visionOS)
        var showsViewing: Bool { shortcuts.contains(.viewing) }
        var showsVersions: Bool { shortcuts.contains(.versions) }
        var showsPicture: Bool { shortcuts.contains(.picture) }
        #endif

        var primaryWidth: CGFloat { primaryToolbarWidth(includesSpeed: showsSpeedInRow) }
        var shortcutWidth: CGFloat { CGFloat(shortcuts.count) * VPSpace.minTapTarget }
        var toolbarWidth: CGFloat { primaryWidth + shortcutWidth }

        // Comfortable groups shortcuts on the left, beside volume. Compact
        // keeps them contiguous with the primary tools to protect the rail.
        var shortcutGap: CGFloat { layout == .comfortable ? actionClusterSpacing : 0 }

        /// Spend only space left after the timeline and the viewer's saved
        /// shortcuts. Neither the transport nor the seek target may shrink.
        func addingShortcuts(width: CGFloat, episodes: Bool, audio: Bool, shape: Bool,
                             versions: Bool = false, chapters: Bool = false, stackedRail: Bool = false) -> Self {
            var plan = self
            let reserved = layout == .compact && !stackedRail
                ? compactInlineWidth(includesNext: showsNextInRow, includesSpeed: showsSpeedInRow)
                : transportClusterWidth(includesNext: showsNextInRow) + primaryToolbarWidth(includesSpeed: showsSpeedInRow)
                    + 2 * horizontalPadding + actionClusterSpacing
                    + (showsInlineVolume ? inlineVolumeWidth + actionClusterSpacing : 0)
            var space = width - reserved - shortcutGap
            func fits(_ offered: Bool) -> Bool {
                guard offered, space.isFinite, space >= VPSpace.minTapTarget,
                      !showsInlineVolume || plan.shortcuts.count < extraSlotsBesideVolume else { return false }
                space -= VPSpace.minTapTarget
                return true
            }
            plan.shortcuts = []
            if fits(episodes) { plan.shortcuts.append(.episodes) }
            if fits(audio) { plan.shortcuts.append(.audio) }
            if fits(chapters) { plan.shortcuts.append(.chapters) }
            #if os(visionOS)
            if fits(versions) { plan.shortcuts.append(.versions) }
            #endif
            if fits(shape) { plan.shortcuts.append(.window) }
            return plan
        }
    }

    static func dockPlan(width: CGFloat, reservesNext: Bool, prefersSpeed: Bool,
                         layout: PlayerControlPreferences.Layout = .comfortable, prefersVolume: Bool = true) -> DockPlan {
        let available = width.isFinite && width > 0 ? width : 0
        if layout == .compact {
            let supportsNext = reservesNext && available >= compactInlineWidth(includesNext: true)
            // Don't give Speed a slot that Next is about to need. Keep
            // the one-row rail and all required targets at their full size.
            let supportsSpeed = prefersSpeed && (!reservesNext || supportsNext)
                && available >= compactInlineWidth(includesNext: supportsNext, includesSpeed: true)
            return DockPlan(showsNextInRow: supportsNext, showsSpeedInRow: supportsSpeed,
                showsInlineVolume: false, layout: layout)
        }
        let tap = VPSpace.minTapTarget
        // Back, Play, Forward and Subtitles, Tools, Expand always remain
        // available. Use the same slot sizes as the rendered controls.
        var needed = stackedActionWidth(includesNext: false)
        let nextWidth = tap + transportButtonSpacing
        let supportsNext = reservesNext && available >= needed + nextWidth
        if supportsNext { needed += nextWidth }
        // Don't briefly expose Speed at widths where the higher-priority
        // episode shortcut is about to take its slot.
        let supportsSpeed = prefersSpeed && (!reservesNext || supportsNext) && available >= needed + tap
        if supportsSpeed { needed += tap }
        return DockPlan(showsNextInRow: supportsNext, showsSpeedInRow: supportsSpeed,
            showsInlineVolume: prefersVolume && available >= needed + inlineVolumeWidth + actionClusterSpacing)
    }

    static func dockPlan(width: CGFloat, hasEpisodes: Bool, preferences: PlayerControlPreferences,
                         presentationLayout: PlayerControlPreferences.Layout? = nil,
                         shortcuts: DockAvailability? = nil, usesAccessibilityText: Bool = false) -> DockPlan {
        let layout = presentationLayout ?? preferences.layout
        let volume: DockVolume = layout == .compact && preferences.prefersVolumeInDock
            ? compactCapacity(available: width, reservesNext: hasEpisodes && preferences.prefersNextInDock,
                              preferences: preferences, usesAccessibilityText: usesAccessibilityText).volume
            : .tools
        var plan = buttonPlan(width: width - volume.compactWidth, hasEpisodes: hasEpisodes, preferences: preferences,
                              layout: layout, shortcuts: shortcuts, usesAccessibilityText: usesAccessibilityText)
        if layout == .compact { plan.volume = volume }
        return plan
    }

    private static func buttonPlan(width: CGFloat, hasEpisodes: Bool, preferences: PlayerControlPreferences,
                                   layout: PlayerControlPreferences.Layout, shortcuts: DockAvailability?,
                                   usesAccessibilityText: Bool) -> DockPlan {
        // At accessibility sizes the Compact timeline is always above the
        // controls. Budget that row like Comfortable, without a volume slider.
        let stackedRail = layout == .compact && usesAccessibilityText
        func essentials(_ available: CGFloat) -> DockPlan {
            var plan = dockPlan(width: available, reservesNext: hasEpisodes && preferences.prefersNextInDock,
                prefersSpeed: preferences.showsSpeedShortcut, layout: stackedRail ? .comfortable : layout,
                prefersVolume: layout == .comfortable && preferences.prefersVolumeInDock)
            plan.layout = layout
            return plan
        }
        let base = essentials(width)
        guard let shortcuts else { return base }
        if preferences.dockShortcut == .automatic {
            // Extra seek space shouldn't turn into more Auto buttons as
            // chapters or tracks arrive. Keep Auto's original slot budget.
            let budget = layout == .compact && !stackedRail
                ? min(width, maximumDeckWidth(layout: layout, reservesNext: hasEpisodes && preferences.prefersNextInDock))
                : width
            return base.addingShortcuts(width: budget, episodes: shortcuts.episodes, audio: shortcuts.audio,
                shape: shortcuts.window != nil, versions: shortcuts.versionsAvailable,
                chapters: shortcuts.chaptersAvailable, stackedRail: stackedRail)
        }
        guard width.isFinite, preferences.dockShortcut != .off else { return base }

        // Pins can displace Speed or Volume, not Next or an inline seek rail.
        // Skip unavailable pins without changing their saved priority.
        let inline = layout == .compact && !usesAccessibilityText
            && width >= compactInlineWidth(includesNext: base.showsNextInRow)
        let required = inline ? compactInlineWidth(includesNext: base.showsNextInRow)
            : stackedActionWidth(includesNext: base.showsNextInRow)
        var remaining = width - base.shortcutGap
        var pins: [PlayerControlPreferences.DockShortcut] = []
        for pin in preferences.dockPins where shortcuts.offers(pin) {
            guard remaining >= required + VPSpace.minTapTarget else { break }
            pins.append(pin)
            remaining -= VPSpace.minTapTarget
        }
        guard !pins.isEmpty else { return base }
        let plan = layout == .compact && !stackedRail && !inline ? base : essentials(remaining)
        return DockPlan(showsNextInRow: base.showsNextInRow,
            showsSpeedInRow: plan.showsSpeedInRow && remaining >= required + VPSpace.minTapTarget,
            showsInlineVolume: plan.showsInlineVolume && pins.count <= extraSlotsBesideVolume,
            layout: layout, shortcuts: pins)
    }

    static func maximumDeckWidth(layout: PlayerControlPreferences.Layout, reservesNext: Bool) -> CGFloat {
        layout == .compact && reservesNext ? compactEpisodeDeckWidth : layout.maximumWidth
    }

    static func deckWidth(containerWidth: CGFloat, compactPreference: Bool, reservesNext: Bool = false,
                          preferences: PlayerControlPreferences = .standard, usesAccessibilityText: Bool = false) -> CGFloat {
        let base = maximumDeckWidth(layout: compactPreference ? .compact : .comfortable, reservesNext: reservesNext)
        guard containerWidth.isFinite, containerWidth > 0 else { return base }
        let available = max(0, containerWidth - 2 * windowSideMargin)
        guard compactPreference else { return min(available, base) }
        return compactCapacity(available: available, reservesNext: reservesNext, preferences: preferences,
                               usesAccessibilityText: usesAccessibilityText).width
    }

    // Budget whole targets from the saved order, not shifting track or
    // chapter availability. Don't grow the rail only to shrink it again
    // when the next saved button fits.
    private static func compactCapacity(available: CGFloat, reservesNext: Bool, preferences: PlayerControlPreferences,
                                        usesAccessibilityText: Bool) -> (width: CGFloat, volume: DockVolume) {
        let base = maximumDeckWidth(layout: .compact, reservesNext: reservesNext)
        guard available.isFinite, available > base else { return (available, .tools) }
        let fixed = usesAccessibilityText ? stackedActionWidth(includesNext: reservesNext)
            : compactInlineWidth(includesNext: reservesNext)
        let tap = VPSpace.minTapTarget
        let included = ((base - fixed) / tap).rounded(.down)
        let requested = CGFloat(preferences.dockPins.count + (preferences.showsSpeedShortcut ? 1 : 0))
        let controls = base + max(0, requested - included) * tap
        guard available >= controls else {
            return (base + ((available - base) / tap).rounded(.down) * tap, .tools)
        }

        // Add a complete control only after protecting the longer inline
        // seek bar. The accessibility layout already has a separate rail.
        let limit = controls + (usesAccessibilityText ? 0 : compactTimelineExtension)
        let spare = available - limit
        guard preferences.prefersVolumeInDock, spare >= DockVolume.mute.compactWidth else {
            return (min(available, limit), .tools)
        }
        let volume: DockVolume = spare >= DockVolume.slider.compactWidth ? .slider : .mute
        return (limit + volume.compactWidth, volume)
    }

    static func showsAppChrome(usesNativeSurface: Bool, isNativeExpanded: Bool) -> Bool {
        !usesNativeSurface || !isNativeExpanded
    }

    static func captionInset(controlsVisible: Bool, dockBottomPadding: CGFloat, deckHeight: CGFloat) -> CGFloat {
        guard controlsVisible else { return 36 }
        let height = deckHeight.isFinite && deckHeight > 0 ? deckHeight : 144
        return max(0, dockBottomPadding.isFinite ? dockBottomPadding : 0) + height + 18
    }

    static func chapterActionInset(controlsVisible: Bool, dockBottomPadding: CGFloat, deckHeight: CGFloat,
                                   captionBottomInset: CGFloat?, captionFontSize: CGFloat) -> CGFloat {
        let dockClearance = controlsVisible
            ? captionInset(controlsVisible: true, dockBottomPadding: dockBottomPadding, deckHeight: deckHeight)
            : 24
        guard let captionBottomInset, captionBottomInset.isFinite, captionBottomInset >= 0 else { return dockClearance }
        // Reserve two dialogue lines rather than moving the action each time
        // a caption arrives or clears. Positioned signs keep their own anchors.
        let font = captionFontSize.isFinite && captionFontSize > 0 ? captionFontSize : 22
        return max(dockClearance, captionBottomInset + font * 2.6 + 16)
    }
}

/// Lay out the same three children in each Compact arrangement. Resizing
/// doesn't recreate the scrubber, the buttons, or their presentation anchors.
private struct PlayerCompactTransportLayout: Layout {
    let allowsOneRow: Bool

    private struct Frames {
        let size: CGSize
        let timeline: CGRect
        let transport: CGRect
        let toolbar: CGRect
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        frames(width: proposal.width, subviews: subviews)?.size ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let layout = frames(width: bounds.width, subviews: subviews) else { return }
        for (view, frame) in zip(subviews, [layout.timeline, layout.transport, layout.toolbar]) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                       anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }

    private func frames(width: CGFloat?, subviews: Subviews) -> Frames? {
        guard subviews.count == 3 else { return nil }
        let transport = subviews[1].sizeThatFits(.unspecified)
        let toolbar = subviews[2].sizeThatFits(.unspecified)
        let gap = PlayerChromeLayoutPolicy.actionClusterSpacing
        let fullWidth = PlayerChromeLayoutPolicy.compactEpisodeDeckWidth - PlayerChromeLayoutPolicy.horizontalPadding * 2
        let proposedWidth = width.flatMap { $0.isFinite ? $0 : nil } ?? fullWidth
        let contentWidth = max(proposedWidth, transport.width, toolbar.width)
        let timelineWidth = contentWidth - transport.width - toolbar.width - gap * 2
        let oneRow = allowsOneRow && timelineWidth >= PlayerChromeLayoutPolicy.compactTimelineMinimumWidth
        let timeline = subviews[0].sizeThatFits(.init(width: oneRow ? timelineWidth : contentWidth, height: nil))

        if oneRow {
            let height = max(timeline.height, transport.height, toolbar.height)
            return Frames(
                size: .init(width: contentWidth, height: height),
                timeline: .init(x: transport.width + gap, y: (height - timeline.height) / 2,
                    width: timelineWidth, height: timeline.height),
                transport: .init(origin: .init(x: 0, y: (height - transport.height) / 2), size: transport),
                toolbar: .init(origin: .init(x: contentWidth - toolbar.width, y: (height - toolbar.height) / 2), size: toolbar)
            )
        }

        let actionsY = timeline.height + PlayerChromeLayoutPolicy.transportRowSpacing
        let timelineFrame = CGRect(x: 0, y: 0, width: contentWidth, height: timeline.height)
        if contentWidth >= transport.width + toolbar.width + gap {
            let height = max(transport.height, toolbar.height)
            return Frames(size: .init(width: contentWidth, height: actionsY + height), timeline: timelineFrame,
                transport: .init(origin: .init(x: 0, y: actionsY + (height - transport.height) / 2), size: transport),
                toolbar: .init(origin: .init(x: contentWidth - toolbar.width, y: actionsY + (height - toolbar.height) / 2),
                               size: toolbar))
        }

        let toolsY = actionsY + transport.height + 6
        return Frames(size: .init(width: contentWidth, height: toolsY + toolbar.height), timeline: timelineFrame,
            transport: .init(origin: .init(x: (contentWidth - transport.width) / 2, y: actionsY), size: transport),
            toolbar: .init(origin: .init(x: (contentWidth - toolbar.width) / 2, y: toolsY), size: toolbar))
    }
}

/// Use the same child order as Compact: timeline, transport, tools and
/// optional volume. The deck can change layouts without replacing anchors.
private struct PlayerComfortableTransportLayout: Layout {
    private typealias Arrangement = (size: CGSize, frames: [CGRect])

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, arrange(width: bounds.width, subviews: subviews).frames) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                       anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }

    private func arrange(width proposed: CGFloat?, subviews: Subviews) -> Arrangement {
        guard subviews.count == 3 || subviews.count == 4 else { return (.zero, []) }
        let actions = arrangeActions(width: proposed, sizes: subviews.dropFirst().map { $0.sizeThatFits(.unspecified) })
        let width = actions.size.width
        let timeline = subviews[0].sizeThatFits(.init(width: width, height: nil))
        let actionY = timeline.height + PlayerChromeLayoutPolicy.transportRowSpacing
        let timelineFrame = CGRect(x: 0, y: 0, width: width, height: timeline.height)
        return (.init(width: width, height: actionY + actions.size.height),
                [timelineFrame] + actions.frames.map { $0.offsetBy(dx: 0, dy: actionY) })
    }

    private func arrangeActions(width proposed: CGFloat?, sizes: [CGSize]) -> Arrangement {
        let transport = sizes[0]
        let tools = sizes[1]
        let leadingGroup = sizes.count == 3 ? sizes[2] : nil
        let gap = PlayerChromeLayoutPolicy.actionClusterSpacing
        let rowGap: CGFloat = 6
        let leading = leadingGroup.map { $0.width + gap } ?? 0
        let needed = leading + transport.width + gap + tools.width
        let width = max(proposed.flatMap { $0.isFinite ? $0 : nil } ?? needed, transport.width, tools.width, leadingGroup?.width ?? 0)

        func rect(_ size: CGSize, _ x: CGFloat, _ y: CGFloat, _ rowHeight: CGFloat) -> CGRect {
            CGRect(origin: .init(x: x, y: y + (rowHeight - size.height) / 2), size: size)
        }
        func centered(_ size: CGSize, at y: CGFloat) -> CGRect {
            rect(size, (width - size.width) / 2, y, size.height)
        }

        if width >= needed {
            let height = max(transport.height, tools.height, leadingGroup?.height ?? 0)
            // Center Play itself, not the entire group including Next.
            // Clamp only when a side group would enter a transport target.
            let coreWidth = min(transport.width, PlayerChromeLayoutPolicy.transportClusterWidth(includesNext: false))
            let transportX = min(max(leading, (width - coreWidth) / 2), width - tools.width - gap - transport.width)
            let actionFrames = [rect(transport, transportX, 0, height), rect(tools, width - tools.width, 0, height)]
            return (.init(width: width, height: height), actionFrames + (leadingGroup.map { [rect($0, 0, 0, height)] } ?? []))
        }

        let secondRow = transport.height + rowGap
        let transportFrame = centered(transport, at: 0)
        guard let leadingGroup else {
            return (.init(width: width, height: secondRow + tools.height),
                    [transportFrame, rect(tools, 0, secondRow, tools.height)])
        }
        if width >= leadingGroup.width + gap + tools.width {
            let height = max(leadingGroup.height, tools.height)
            return (.init(width: width, height: secondRow + height),
                    [transportFrame, rect(tools, width - tools.width, secondRow, height), rect(leadingGroup, 0, secondRow, height)])
        }
        let lastRow = secondRow + leadingGroup.height + rowGap
        return (.init(width: width, height: lastRow + tools.height),
                [transportFrame, centered(tools, at: lastRow), centered(leadingGroup, at: secondRow)])
    }
}

#if os(visionOS)
extension PlayerAppleTheaterPolicy.PrimaryControl {
    var dockTitle: String {
        switch self {
        case .expand, .unavailable: "Expand"
        case .opening: "Opening"
        case .cancelExpansion: "Cancel"
        // Its label stays "Expand view options"; the caption must fit the 60 pt face (journey J31).
        case .viewingOptions: "Expand"
        }
    }
}
#endif

/// A short visual name belongs inside the existing target, not in another
/// action row. The button keeps its full action and accessibility value.
struct PlayerDockToolFace: View {
    let symbol: String
    let title: String
    var rate: Float?
    var active = false
    var prominent = false
    /// False for a control that holds its place in the dock before it can act.
    var ready = true
    @Environment(\.playerDockShowsLabels) private var showsLabels
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.vpLanguage) private var language

    private var name: String {
        let short = switch title {
        case "Player Tools": "Tools"
        case "Free Resize": "Resize"
        case "Fit window to video": "Fit"
        case "Viewing & Environments": "Viewing"
        default: title
        }
        return PlayerDockText.caption(short, language)
    }

    var body: some View {
        let labeled = showsLabels && !size.isAccessibilitySize
        // The largest text sizes drop the captions, so the glyph is all there is to read: it takes
        // the room they leave inside the same 60 pt target, and the row stays one row.
        let large = size.isAccessibilitySize
        let selected = active || rate.map { $0 != 1 } == true
        // Highlight the glyph, not the full tile. Play remains the primary
        // target, and long names don't run against an inverted background.
        VStack(spacing: 3) {
            Group {
                if let rate {
                    Text(String(format: "%g×", rate))
                        .font(.system(size: large ? 23 : 17, weight: .bold, design: .rounded).monospacedDigit())
                        .lineLimit(1).minimumScaleFactor(large ? 0.56 : 0.76)
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: large ? 28 : labeled ? 18 : 21, weight: .medium))
                }
            }
            .frame(width: 44, height: large ? 40 : labeled ? 24 : 32)
            .foregroundStyle(selected ? VPColor.void : Color.white)
            .padding(.horizontal, 4)
            .background {
                if selected { VPPillShape().fill(.white.opacity(0.94)) }
            }
            if labeled {
                Text(LocalizedStringKey(name))
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .frame(width: 54)
                    .opacity(selected || prominent ? 1 : 0.84)
            }
        }
        .foregroundStyle(.white)
        .opacity(ready ? 1 : 0.38)
        .frame(width: VPSpace.minTapTarget, height: VPSpace.minTapTarget)
        .background {
            if prominent {
                RoundedRectangle(cornerRadius: PlayerDockToolGroup.markCorner, style: .continuous)
                    .fill(.white.opacity(0.13))
                    .padding(3)
            }
        }
        .contentShape(VPPillShape())
        #if os(visionOS)
        .hoverEffect(.highlight)
        #endif
    }
}

private struct PlayerDockToolGroup: View {
    /// Concentric from the inside out: the mark behind one tool is 54 pt, the group runs 3 pt
    /// outside it, and the dock's own corner (`PlayerDockPanelPlacement.cornerRadius`) about 10 pt
    /// outside the group. In the circular look the group is a true capsule.
    static let markInset: CGFloat = 3
    static var markCorner: CGFloat { VPRadius.pill(VPSpace.minTapTarget - 2 * markInset) }
    static var corner: CGFloat { VPRadius.outer(markCorner, gap: markInset) }

    var body: some View {
        RoundedRectangle(cornerRadius: Self.corner, style: .continuous)
            .fill(.white.opacity(0.065))
            .overlay {
                RoundedRectangle(cornerRadius: Self.corner, style: .continuous)
                    .strokeBorder(.white.opacity(0.09), lineWidth: 0.5)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Keep the geometry (including caption clearance) independent of presented menus.
/// Extremely narrow windows reflow rather than clipping transport targets.
struct PlayerTransportDeck: View {
    let plan: PlayerChromeLayoutPolicy.DockPlan
    let timeline: AnyView
    var leading: AnyView? = nil
    let transport: AnyView
    let toolbar: AnyView
    var shortcuts: AnyView? = nil
    var floatsAgainstEnvironment = false
    var nowPlaying: AnyView? = nil
    var showsLabels = true
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        #if DEBUG
        let _ = MainThreadPacingProbe.noteBody(.deck)
        #endif
        let timeline = self.timeline.environment(\.stacksPlayerTimelineClocks, plan.layout == .compact)
        let overlayInset: CGFloat = plan.layout == .compact ? 8 : 10
        let hasDetails = floatsAgainstEnvironment && nowPlaying != nil
        VStack(alignment: .leading, spacing: 0) {
            // The ornament is anchored at its top. Start with transport so
            // changing chapter, title and Up Next heights can't move Play
            // or put the Picture button inside the rail's upper hit area.
            dockLayout {
                timeline
                stableTransport
                HStack(spacing: 0) {
                    if plan.layout == .compact {
                        if let leading {
                            leading.frame(width: plan.volume.compactWidth, alignment: .leading)
                        }
                        shortcuts
                    }
                    toolbar.frame(width: plan.primaryWidth)
                        .overlay(alignment: .leading) {
                            if plan.layout == .compact, plan.shortcuts.count > 1 {
                                Capsule().fill(.white.opacity(0.24))
                                    .frame(width: 1, height: 32)
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                            }
                        }
                }
                .background { if !floatsAgainstEnvironment { PlayerDockToolGroup() } }
                if plan.layout == .comfortable, leading != nil || shortcuts != nil {
                    HStack(spacing: plan.shortcutGap) {
                        if let leading {
                            leading.frame(width: PlayerChromeLayoutPolicy.inlineVolumeWidth, alignment: .leading)
                        }
                        shortcuts
                    }
                    .background { if !floatsAgainstEnvironment, shortcuts != nil { PlayerDockToolGroup() } }
                }
            }
            .environment(\.playerDockShowsLabels, showsLabels)
            .padding(.horizontal, PlayerChromeLayoutPolicy.horizontalPadding)
            .padding(.top, floatsAgainstEnvironment ? PlayerChromeLayoutPolicy.detachedTopInset : overlayInset)
            .padding(.bottom, hasDetails ? 5 : overlayInset)

            if floatsAgainstEnvironment, let nowPlaying {
                nowPlaying
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, PlayerChromeLayoutPolicy.horizontalPadding + 4)
                    .padding(.top, 5)
                    .padding(.bottom, 6)
                    .background {
                        UnevenRoundedRectangle(bottomLeadingRadius: PlayerDockPanelPlacement.cornerRadius,
                                               bottomTrailingRadius: PlayerDockPanelPlacement.cornerRadius,
                                               style: .continuous)
                            .fill(.black.opacity(0.22))
                            .overlay(alignment: .top) {
                                Rectangle().fill(.white.opacity(0.12)).frame(height: 1)
                            }
                            .allowsHitTesting(false)
                    }
                    .accessibilityIdentifier("player.detachedNowPlaying")
            }
        }
        .background {
            RoundedRectangle(cornerRadius: PlayerDockPanelPlacement.cornerRadius, style: .continuous)
                .fill(.regularMaterial)
                .overlay {
                    RoundedRectangle(cornerRadius: PlayerDockPanelPlacement.cornerRadius, style: .continuous)
                        .fill(.black.opacity(floatsAgainstEnvironment ? 0.92 : 0.66))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: PlayerDockPanelPlacement.cornerRadius, style: .continuous)
                        .fill(LinearGradient(colors: [Color(red: 0.12, green: 0.15, blue: 0.21).opacity(0.48),
                                                      Color(red: 0.025, green: 0.04, blue: 0.07).opacity(0.5)],
                                             startPoint: .top, endPoint: .bottom))
                }
        }
        .overlay {
            RoundedRectangle(cornerRadius: PlayerDockPanelPlacement.cornerRadius, style: .continuous)
                .strokeBorder(.white.opacity(0.14), lineWidth: 0.8)
        }
        .shadow(color: .black.opacity(0.26), radius: 20, y: 8)
    }

    private var stableTransport: some View {
        // A pending successor must not move Play or resize the scrub rail.
        // Keep the fourth slot as space only, never as an inactive button.
        transport.fixedSize(horizontal: true, vertical: false)
            .frame(minWidth: PlayerChromeLayoutPolicy.transportClusterWidth(includesNext: plan.showsNextInRow),
                   alignment: .leading)
    }

    private var dockLayout: AnyLayout {
        switch plan.layout {
        case .compact: AnyLayout(PlayerCompactTransportLayout(allowsOneRow: !typeSize.isAccessibilitySize))
        case .comfortable: AnyLayout(PlayerComfortableTransportLayout())
        }
    }
}

struct PlayerPictureTitlePlate: View {
    let metadata: AnyView

    var body: some View {
        metadata
            .padding(.horizontal, 14)
            .frame(minHeight: VPSpace.minTapTarget, alignment: .leading)
            .background(.black.opacity(0.82), in: RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous).strokeBorder(.white.opacity(0.14), lineWidth: 1) }
            .frame(maxWidth: 520, alignment: .leading)
    }
}

/// The dock title block's first line: the title, the episode code and the episode's own
/// name, one line (candidate 68: a series took four cramped lines).
enum PlayerDockTitleLine {
    static func text(title: String, coordinate: EpisodePlaybackCoordinate?, episodeTitle: String?) -> String {
        var parts = [title]
        if let coordinate { parts.append("S\(coordinate.season) E\(coordinate.episode)") }
        // Without a coordinate the code before a name is the only number there is: it stays. A name that is
        // only the code is left out either way.
        let name = coordinate == nil ? PlayerEpisodeDisplayPolicy.normalized(episodeTitle) : nameWithoutCode(episodeTitle)
        if let name, name != PlayerEpisodeDisplayPolicy.normalized(title), !isCodeOnly(name) {
            parts.append(name)
        }
        return parts.joined(separator: " · ")
    }

    /// A saved display name can lead with its code, "S01E04 - The You You Are". Beside a number of its own
    /// only the name is wanted; a name that is nothing but the code is no name.
    static func nameWithoutCode(_ episodeTitle: String?) -> String? {
        guard let name = PlayerEpisodeDisplayPolicy.normalized(episodeTitle) else { return nil }
        guard let code = name.range(of: #"^S\d{1,4}\s?E\d{1,6}( - |$)"#, options: [.regularExpression, .caseInsensitive]) else { return name }
        return PlayerEpisodeDisplayPolicy.normalized(String(name[code.upperBound...]))
    }

    /// "S01E02", "s1 e2": a name that is only the episode code adds nothing beside the code.
    static func isCodeOnly(_ name: String) -> Bool {
        name.range(of: #"^\s*S\d+\s*E\d+\s*$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }
}

struct PlayerCompactNowPlayingLabel: View {
    let title: String
    let coordinate: EpisodePlaybackCoordinate?
    let episodeTitle: String?
    let warnings: [String]
    /// A press opens the details: only then the info mark. A warning's mark always shows.
    var opensDetails = true

    private var episode: String? {
        if let coordinate { return "S\(coordinate.season) E\(coordinate.episode)" }
        let name = PlayerEpisodeDisplayPolicy.normalized(episodeTitle)
        return name == PlayerEpisodeDisplayPolicy.normalized(title) ? nil : name
    }

    var body: some View {
        HStack(spacing: 10) {
            if let episode {
                Text(episode)
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.8))
                    .layoutPriority(1)
                    .accessibilityIdentifier("player.currentEpisode")
            }
            Text(title).font(.headline).foregroundStyle(.white)
            if opensDetails || !warnings.isEmpty {
                Image(systemName: warnings.isEmpty ? "info.circle" : "exclamationmark.triangle.fill")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(warnings.isEmpty ? Color.white.opacity(0.8) : .orange)
                    .fixedSize()
            }
        }
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(PlayerEpisodeDisplayPolicy.playbackTitle(seriesTitle: title,
            episodeDisplayTitle: PlayerEpisodeDisplayPolicy.normalized(episodeTitle) ?? episode))
        .accessibilityValue(warnings.joined(separator: ". "))
    }
}

/// Prioritize the chapter when the source details need another line.
struct PlayerNowPlayingFormatLine<Chapter: View>: View {
    let formats: String?
    @ViewBuilder let chapter: () -> Chapter

    var body: some View {
        if let formats {
            let line = Text(formats)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.84))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    line
                    chapter()
                }
                .fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 4) {
                    chapter()
                    line
                }
            }
        } else {
            chapter()
        }
    }
}

enum PlayerChapterActionPlacement: Equatable {
    case hidden, overPicture, belowPicture

    static func resolve(isAvailable: Bool, position: PlayerControlPreferences.Position,
                        canDetach: Bool) -> Self {
        guard isAvailable else { return .hidden }
        // Placement follows the user's choice even when the main dock has
        // auto-hidden. Showing a chapter action must not bring that dock back.
        return canDetach && position == .belowPicture ? .belowPicture : .overPicture
    }
}

struct PlayerChapterSkipButton: View {
    let request: PlayerChapterSkipRequest
    let onSkip: (PlayerChapterSkipRequest) -> Void

    var body: some View {
        let kind = request.marker.kind
        Button { onSkip(request) } label: {
            HStack(spacing: 8) {
                Text(kind.actionTitle)
                    .font(.callout.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Image(systemName: "forward.end.fill")
                    .font(.caption.weight(.bold))
                    .accessibilityHidden(true)
            }
            .foregroundStyle(VPColor.void)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(.white, in: VPPillShape())
            .overlay { VPPillShape().strokeBorder(.black.opacity(0.10), lineWidth: 1) }
            .shadow(color: .black.opacity(0.32), radius: 12, y: 4)
            .frame(minHeight: VPSpace.minTapTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlayerTransportPressStyle())
        .accessibilityLabel(kind.actionTitle)
        .accessibilityHint(kind.accessibilityHint)
        .accessibilityIdentifier("player.chapter.skip")
        #if os(visionOS)
        .hoverEffect(.lift)
        #endif
    }
}

#if os(visionOS)
struct PlayerDetachedTransportContent: View {
    let width: CGFloat
    let transport: AnyView?
    var showsTransport = true
    let chapter: PlayerChapterSkipRequest?
    var seekStatus: PlayerPausedSeekStatusView? = nil
    var returnButton: PlayerScrubReturnButton? = nil
    let motionAnimationsEnabled: Bool
    let onSkip: (PlayerChapterSkipRequest) -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: showsTransport ? 6 : 0) {
            if let transport {
                transport
                    .frame(width: width)
                    .fixedSize(horizontal: false, vertical: true)
                    // Don't push a still-visible chapter or recovery action
                    // down by the height of an invisible transport.
                    .frame(height: !showsTransport && (chapter != nil || seekStatus != nil) ? 0 : nil)
                    .playerTransportVisibility(showsTransport)
                    .accessibilityIdentifier("player.detachedTransportDock")
            }
            // Append rather than insert above the deck. It stays in place
            // while chapter actions or seek recovery appear and clear.
            if let seekStatus {
                seekStatus.allowsHitTesting(seekStatus.state.offersRetry)
            } else if let returnButton, transport != nil {
                if let chapter {
                    let skip = PlayerChapterSkipButton(request: chapter, onSkip: onSkip)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            returnButton.fixedSize()
                            Spacer(minLength: 0)
                            skip.fixedSize()
                        }
                        VStack(alignment: .trailing, spacing: 4) {
                            skip
                            returnButton.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                } else {
                    returnButton.frame(maxWidth: .infinity, alignment: .leading)
                }
            } else if let chapter {
                PlayerChapterSkipButton(request: chapter, onSkip: onSkip)
                    .transition(.opacity)
            }
        }
        .frame(width: width, alignment: .trailing)
        .padding(.top, PlayerChromeLayoutPolicy.detachedDockGap)
        .animation(motionAnimationsEnabled ? .easeOut(duration: 0.16) : nil, value: chapter)
    }
}

struct PlayerDetachedTransportOrnament: ViewModifier {
    let engine: VPPlayerEngine
    let showsTransport: Bool
    let mountsTransport: Bool
    let showsChapterAction: Bool
    let sourceRevision: UUID
    let width: CGFloat
    let motionAnimationsEnabled: Bool
    let onSkip: (PlayerChapterSkipRequest) -> Void
    let seekStatus: PlayerPausedSeekStatusView?
    let returnButton: () -> PlayerScrubReturnButton?
    let transport: () -> AnyView

    #if compiler(>=6.4)
    private static let contentAlignment = Alignment3D(horizontal: .center, vertical: .top, depth: .back)
    #else
    private static let contentAlignment = Alignment.top
    #endif

    func body(content: Content) -> some View {
        let chapter = showsChapterAction ? engine.activeSkipMarker.map {
            PlayerChapterSkipRequest(sourceRevision: sourceRevision, marker: $0)
        } : nil
        let mounted = mountsTransport || chapter != nil || seekStatus != nil
        content.ornament(visibility: mounted ? .visible : .hidden,
                         attachmentAnchor: .scene(.bottom), contentAlignment: Self.contentAlignment) {
            if mounted {
                PlayerDetachedTransportContent(width: width, transport: mountsTransport ? transport() : nil,
                    showsTransport: showsTransport,
                    chapter: chapter, seekStatus: seekStatus, returnButton: showsTransport ? returnButton() : nil,
                    motionAnimationsEnabled: motionAnimationsEnabled, onSkip: onSkip)
                    .playerTransportVisibility(showsTransport || chapter != nil || seekStatus != nil)
            }
        }
    }
}
#endif

struct PlayerNowPlayingEpisodeGuideOffer: Equatable {
    enum Destination: Equatable {
        case device(String)
        case yawf(UUID)
    }

    let destination: Destination
    let scope: PlaybackSessionScope
    let sessionID: UUID?
    let streamID: String
    let trackRevision: UUID
    let episodeID: String
    let dataGeneration: UInt64

    init?(scope: PlaybackSessionScope, sessionID: UUID?, streamID: String, trackRevision: UUID,
          episodeID: String?, dataGeneration: UInt64, deviceMediaID: String?, serverEpisodeID: UUID?) {
        guard let episodeID, !episodeID.isEmpty else { return nil }
        if scope == .serverHistory {
            guard let serverEpisodeID else { return nil }
            destination = .yawf(serverEpisodeID)
        } else {
            guard let deviceMediaID, !deviceMediaID.isEmpty else { return nil }
            destination = .device(deviceMediaID)
        }
        self.scope = scope
        self.sessionID = sessionID
        self.streamID = streamID
        self.trackRevision = trackRevision
        self.episodeID = episodeID
        self.dataGeneration = dataGeneration
    }

    func authorizedDestination(current: Self?, acceptsInput: Bool) -> Destination? {
        acceptsInput && current == self ? destination : nil
    }
}

struct PlayerEpisodeGuideLabel: View {
    let showsLabel: Bool

    // At large accessibility sizes two full targets fit in the space
    // occupied by the labeled guide alone. Keep the current title readable.
    static func showsText(detached: Bool, besideNext: Bool, accessibility: Bool) -> Bool {
        !accessibility || (detached && !besideNext)
    }

    var body: some View {
        VStack(spacing: 3) {
            Image(systemName: "rectangle.stack")
                .font(.system(size: showsLabel ? 17 : 22, weight: .semibold))
                .accessibilityHidden(true)
            if showsLabel {
                Text("Episodes")
                    .font(.caption.weight(.semibold))
                    .fixedSize()
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .frame(minWidth: VPSpace.minTapTarget, minHeight: VPSpace.minTapTarget)
        .foregroundStyle(.white)
        .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: VPRadius.chip, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: VPRadius.chip, style: .continuous))
    }
}

struct PlayerNowPlayingEpisodeGuideButton: View {
    let acceptsInput: Bool
    var isInDetachedDock = false
    var besideNext = false
    let open: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let showsLabel = PlayerEpisodeGuideLabel.showsText(detached: isInDetachedDock, besideNext: besideNext,
            accessibility: typeSize.isAccessibilitySize)
        Button(action: open) {
            PlayerEpisodeGuideLabel(showsLabel: showsLabel)
        }
        .buttonStyle(PlayerTransportPressStyle())
        #if os(visionOS)
        .hoverEffect(.highlight)
        #endif
        .accessibilityLabel("Browse Episodes")
        .accessibilityHint("Opens the season and episode guide without closing the player.")
        .accessibilityIdentifier("player.nowPlaying.episodes")
        .help("Browse Episodes")
        .disabled(!acceptsInput)
    }
}

struct PlayerDockVolumeSlider: View {
    @Binding var volume: Float
    let sourceRevision: UUID
    let onEditingChanged: (PlayerDockAdjustmentHold.Token, Bool) -> Void
    @State private var controlID = UUID()
    @Environment(\.vpLanguage) private var language

    @State private var isDragging = false

    /// Drawn, so the level always shows: a filled part and a knob (journey J31; the
    /// mini system slider read as a blank pill at full volume).
    var body: some View {
        let token = PlayerDockAdjustmentHold.Token(sourceRevision: sourceRevision, controlID: controlID)
        let width = PlayerChromeLayoutPolicy.volumeSliderWidth
        let knob = PlayerDockVolumeTrack.knobDiameter
        let level = CGFloat(min(max(volume.isFinite ? volume : 0, 0), 1))
        PlayerDockVolumeTrack(level: level, width: width)
            .frame(width: width, height: PlayerDockVolumeTrack.targetHeight)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { drag in
                    if !isDragging { isDragging = true; onEditingChanged(token, true) }
                    let travel = max(1, width - knob)
                    volume = Float(min(max((drag.location.x - knob / 2) / travel, 0), 1))
                }
                .onEnded { _ in
                    isDragging = false
                    onEditingChanged(token, false)
                })
            #if os(visionOS)
            .hoverEffect(.highlight)
            #endif
            .accessibilityElement()
            .accessibilityLabel(PlayerDockText.text("Volume", language))
            .accessibilityValue("\(Int((level * 100).rounded()))%")
            .accessibilityAdjustableAction { direction in
                let step: Float = direction == .increment ? 0.1 : -0.1
                volume = min(max(volume + step, 0), 1)
            }
            .onDisappear { onEditingChanged(token, false) }
    }
}

struct PlayerDockVolumeTrack: View {
    static let knobDiameter: CGFloat = 14
    static let trackHeight: CGFloat = 6
    static let targetHeight: CGFloat = VPSpace.minTapTarget
    let level: CGFloat
    let width: CGFloat

    var body: some View {
        let knob = Self.knobDiameter
        let travel = max(0, width - knob)
        ZStack(alignment: .leading) {
            Capsule().fill(.white.opacity(0.2)).frame(height: Self.trackHeight)
            Capsule().fill(.white.opacity(0.62))
                .frame(width: travel * level + knob / 2, height: Self.trackHeight)
            Circle().fill(.white)
                .frame(width: knob, height: knob)
                .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                .offset(x: travel * level)
        }
        .frame(width: width, alignment: .leading)
    }
}

struct PlayerToolsVolumeControl: View {
    @Binding var volume: Float
    let onToggleMute: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    var usesShortRow = false

    var shortRow: Self {
        var row = self
        row.usesShortRow = true
        return row
    }

    var body: some View {
        if usesShortRow && !typeSize.isAccessibilitySize {
            HStack(spacing: 12) {
                Button(action: onToggleMute) {
                    Label(volume > 0 ? "Mute" : "Unmute", systemImage: volume > 0 ? "speaker.wave.2" : "speaker.slash")
                        .labelStyle(.iconOnly)
                        .frame(width: VPSpace.minTapTarget, height: VPSpace.minTapTarget)
                        .background(.white.opacity(0.075), in: VPPillShape())
                        .contentShape(VPPillShape())
                }
                .buttonStyle(PlayerTransportPressStyle())
                .accessibilityIdentifier("player.tools.mute")
                level
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                level
                Button(volume > 0 ? "Mute" : "Unmute", systemImage: volume > 0 ? "speaker.slash" : "speaker.wave.2",
                       action: onToggleMute)
                    // The shared style keeps the 60 pt target; the system's own button is 44 pt tall.
                    .buttonStyle(VPButtonStyle(kind: .secondary))
                    .accessibilityIdentifier("player.tools.mute")
            }
            .padding(.vertical, 5)
        }
    }

    private var level: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if usesShortRow && !typeSize.isAccessibilitySize {
                    Text("Volume")
                } else {
                    Label("Volume", systemImage: "speaker.wave.2")
                }
                Spacer()
                Text(Double(volume), format: .percent.precision(.fractionLength(0)))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .accessibilityHidden(true)
            Slider(value: $volume, in: 0...1) { Text("Volume") }
                .labelsHidden()
                .accessibilityValue(Text(Double(volume), format: .percent.precision(.fractionLength(0))))
        }
    }
}

/// The shared engine still owns a source clock. A windowed timeline can show
/// just the proven episode and translate its user input back to that clock.
struct PlayerEpisodeTimeline: Equatable {
    let sourceDuration: TimeInterval
    let episodeInterval: Range<TimeInterval>?

    init(sourceDuration: TimeInterval, sourceTime: TimeInterval, episodeInterval: Range<TimeInterval>?,
         completedEpisodeBoundary: TimeInterval? = nil) {
        self.sourceDuration = sourceDuration
        if let interval = episodeInterval, PlayerTimelineReadout.hasUsableDuration(sourceDuration),
           interval.lowerBound.isFinite, interval.upperBound.isFinite,
           interval.lowerBound >= 0, interval.upperBound <= sourceDuration, !interval.isEmpty,
           interval.contains(sourceTime) || completedEpisodeBoundary == interval.upperBound
                || (sourceTime == sourceDuration && interval.upperBound == sourceDuration) {
            self.episodeInterval = interval
        } else {
            // A deliberate chapter jump outside the selected episode still
            // has a usable full-file timeline. Do not label it as this episode.
            self.episodeInterval = nil
        }
    }

    var duration: TimeInterval {
        guard let episodeInterval else { return sourceDuration }
        return episodeInterval.upperBound - episodeInterval.lowerBound
    }

    func elapsed(at sourceTime: TimeInterval) -> TimeInterval {
        guard let interval = episodeInterval else { return sourceTime }
        guard sourceTime.isFinite else { return 0 }
        return min(max(0, sourceTime - interval.lowerBound), duration)
    }

    func seekTarget(at elapsed: TimeInterval) -> TimeInterval {
        let elapsed = PlayerViewPolicy.clampedSeekTarget(time: elapsed, duration: duration)
        guard let interval = episodeInterval else { return elapsed }
        // Leave a short decode margin at a following episode's authored
        // start. The full Chapters list remains available for deliberate jumps.
        let lastTarget = interval.upperBound == sourceDuration
            ? interval.upperBound : interval.upperBound - min(0.25, duration / 4)
        return min(interval.lowerBound + elapsed, lastTarget)
    }

    func relativeSeek(from sourceTime: TimeInterval, offset: TimeInterval,
                      hasPlaybackEnded: Bool = false) -> PlayerRelativeSeekDecision {
        guard PlayerTimelineReadout.hasUsableDuration(duration), sourceTime.isFinite,
              offset.isFinite, offset != 0 else { return .unavailable }
        let position = min(max(episodeInterval?.lowerBound ?? 0, sourceTime),
                           episodeInterval?.upperBound ?? sourceDuration)
        let requested = elapsed(at: position) + offset
        guard requested.isFinite else { return .unavailable }
        let target = seekTarget(at: requested)
        if offset > 0 {
            // The episode's last seekable frame can be behind the current
            // playhead. Don't turn a forward skip into a backward seek.
            return !hasPlaybackEnded && target > position ? .seek(target) : .atEnd
        }
        return target < position ? .seek(target) : .atBeginning
    }

    func containsChapter(at sourceTime: TimeInterval) -> Bool {
        episodeInterval?.contains(sourceTime) ?? true
    }

    func bufferedFraction(_ sourceFraction: Double) -> Double {
        let fraction = PlayerViewPolicy.progressBarBufferedPercent(sourceFraction)
        guard episodeInterval != nil else { return fraction }
        return elapsed(at: fraction * sourceDuration) / duration
    }
}

/// The engine orders chapter starts once. Keep that array shared, rather
/// than copying every title into episode time on every drag event.
struct PlayerChapterRail: PlayerScrubChapterLookup {
    let chapters: [VPPlayerEngine.ChapterInfo]
    let clock: PlayerEpisodeTimeline

    private func elapsed(_ index: Int) -> TimeInterval {
        // Do not clamp earlier chapters to zero: they belong to another episode.
        chapters[index].startTime - (clock.episodeInterval?.lowerBound ?? 0)
    }

    private func firstIndex(from start: Int = 0, matching predicate: (TimeInterval) -> Bool) -> Int {
        var low = start
        var high = chapters.count
        while low < high {
            let mid = low + (high - low) / 2
            if predicate(elapsed(mid)) { high = mid } else { low = mid + 1 }
        }
        return low
    }

    func chapterCandidates(near time: TimeInterval) -> [PlayerScrubPolicy.ChapterBoundary] {
        guard time.isFinite, !chapters.isEmpty else { return [] }
        let next = firstIndex { $0 > time }
        return (next - 1...next).compactMap { index in
            guard chapters.indices.contains(index), clock.containsChapter(at: chapters[index].startTime) else { return nil }
            return .init(startTime: elapsed(index), title: chapters[index].title)
        }
    }

    func title(atSourceTime time: TimeInterval) -> String? {
        guard time.isFinite, clock.containsChapter(at: time) else { return nil }
        let index = firstIndex { $0 > clock.elapsed(at: time) } - 1
        guard chapters.indices.contains(index), clock.containsChapter(at: chapters[index].startTime) else { return nil }
        return chapters[index].title
    }

    /// Keep actual authored positions. Leave solid fill between notches
    /// and at both ends even when many chapters share the same pixel.
    func notchCenters(width: CGFloat) -> [CGFloat] {
        let duration = clock.duration
        guard duration.isFinite, duration > 0, width.isFinite, width >= 12, !chapters.isEmpty else { return [] }
        let pitch = max(12, width / 96)
        let inset = pitch / 2
        var minimumX = inset
        var centers: [CGFloat] = []
        var start = 0
        while start < chapters.count && minimumX <= width - inset {
            let index = firstIndex(from: start) { ($0 / duration) * width >= minimumX }
            guard index < chapters.count else { break }
            let x = (elapsed(index) / duration) * width
            guard x <= width - inset else { break }
            centers.append(x)
            minimumX = x + pitch
            start = index + 1
        }
        return centers
    }
}

/// One mask for the played, buffered and remaining sections of the rail.
struct PlayerChapterNotches: Shape {
    let rail: PlayerChapterRail

    func path(in rect: CGRect) -> Path {
        let width = PlayerCinematicChromePolicy.progressChapterTickWidth
        var path = Path()
        for x in rail.notchCenters(width: rect.width) {
            path.addRoundedRect(in: CGRect(x: rect.minX + x - width / 2, y: rect.minY,
                                           width: width, height: rect.height),
                                cornerSize: CGSize(width: width / 2, height: width / 2))
        }
        return path
    }
}

enum PlayerRelativeSeekDecision: Equatable {
    case unavailable
    case reconnecting
    case atBeginning
    case atEnd
    case seek(TimeInterval)

    enum Availability: Equatable {
        case unavailable, reconnecting, atBeginning, atEnd, available

        var reason: String? {
            switch self {
            case .unavailable: String(localized: "Seeking unavailable")
            case .reconnecting: PlayerReconnect.reason
            case .atBeginning: String(localized: "At the beginning")
            case .atEnd: String(localized: "At the end")
            case .available: nil
            }
        }
    }

    var availability: Availability {
        switch self {
        case .unavailable: .unavailable
        case .reconnecting: .reconnecting
        case .atBeginning: .atBeginning
        case .atEnd: .atEnd
        case .seek: .available
        }
    }

    var target: TimeInterval? {
        guard case .seek(let time) = self else { return nil }
        return time
    }

    var unavailableReason: String? { availability.reason }
}

/// Only this reader observes every tick. The button subscribes to changes
/// of case, never to the moving target (resolved afresh when activated).
private struct PlayerSkipAvailabilityReader: View {
    let decision: () -> PlayerRelativeSeekDecision
    let publish: (PlayerRelativeSeekDecision.Availability) -> Void

    var body: some View {
        let _ = MainThreadWork.drew(.skip)
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: decision().availability, initial: true) { _, value in publish(value) }
    }
}

struct PlayerRelativeSeekAvailability: ViewModifier {
    let decision: () -> PlayerRelativeSeekDecision
    @State private var published: PlayerRelativeSeekDecision.Availability?
    @State private var heldWhileHidden = PlayerRelativeSeekDecision.Availability.available
    @Environment(\.playerDockFollowsClock) private var followsClock

    init(decision: @escaping () -> PlayerRelativeSeekDecision) {
        self.decision = decision
    }

    func body(content: Content) -> some View {
        // The first layout (including a detached render) must be accurate.
        // A hidden dock keeps its last answer. It has none published, so that it asks in the same pass that shows it.
        let availability = published ?? (followsClock ? decision().availability : heldWhileHidden)
        return content
            .disabled(availability != .available)
            .opacity(availability != .available ? 0.45 : 1)
            .modifier(PlayerDockCatchUp())
            .accessibilityValue(Text(availability.reason ?? ""))
            .background { if followsClock { PlayerSkipAvailabilityReader(decision: decision) { published = $0 } } }
            .onChange(of: followsClock) { _, follows in
                guard !follows, let last = published else { return }
                heldWhileHidden = last
                published = nil
            }
    }
}

struct PlayerTimelineReadout {
    let elapsed: String
    let remaining: String
    let trailingTime: String
    let widthReference: String
    let canSeek: Bool
    let position: TimeInterval
    let isAtEnd: Bool

    var accessibilityValue: String {
        if isAtEnd { return String(localized: "Finished at \(elapsed)") }
        return canSeek ? String(localized: "\(elapsed) of \(widthReference)") : elapsed
    }

    /// The same value in the dock's language; English is unchanged.
    func accessibilityValue(_ language: NavigationLanguage) -> String {
        guard canSeek, !isAtEnd, language != .system, language != .english else { return accessibilityValue }
        return PlayerDockText.position(elapsed, of: widthReference, language)
    }

    static func hasUsableDuration(_ duration: TimeInterval) -> Bool {
        duration.isFinite && duration > 0 && duration < Double(Int.max)
    }

    init(displayTime: TimeInterval, duration: TimeInterval, isAtEnd: Bool = false,
         completedPosition: TimeInterval? = nil, clock: PlayerControlPreferences.TimelineClock = .remaining) {
        canSeek = Self.hasUsableDuration(duration)
        self.isAtEnd = isAtEnd
        let knownDuration = canSeek ? duration : nil
        let terminalTime = isAtEnd ? completedPosition.flatMap {
            $0.isFinite && $0 >= 0 && $0 < Double(Int.max) ? $0 : nil
        } : nil
        let liveTime = displayTime.isFinite && displayTime < Double(Int.max) ? max(0, displayTime) : 0
        let time = terminalTime ?? liveTime
        // A near-edge completion can use the known edge, but don't turn a
        // verified early AV/HLS end into play time the viewer never saw.
        if let knownDuration, terminalTime != nil,
           PlayerPlaybackEndPolicy.hasReachedEnd(currentTime: time, duration: knownDuration) {
            position = knownDuration
        } else {
            position = knownDuration.map { min($0, time) } ?? time
        }
        elapsed = position.formattedDuration
        if let knownDuration {
            remaining = isAtEnd ? 0.0.formattedDuration : "-\((knownDuration - position).formattedDuration)"
        } else {
            remaining = "—"
        }
        widthReference = knownDuration?.formattedDuration ?? "0:00:00"
        trailingTime = clock == .totalDuration ? (knownDuration == nil ? "—" : widthReference) : remaining
    }
}

enum PlayerChapterBrowserScope: Equatable {
    case wholeFile
    case episode(id: String, coordinate: EpisodePlaybackCoordinate, interval: Range<TimeInterval>)
    case unverified(id: String, coordinate: EpisodePlaybackCoordinate)

    var verifiedEpisodeInterval: Range<TimeInterval>? {
        guard case .episode(_, _, let interval) = self else { return nil }
        return interval
    }

    static func resolve(episodeID: String?, coordinate: EpisodePlaybackCoordinate?, fileName: String,
                        chapters: [VPPlayerEngine.ChapterInfo], duration: TimeInterval) -> Self {
        guard let episodeID, let coordinate,
              let placement = EpisodeTokenMatcher.combinedEpisodePlacement(in: fileName,
                for: .init(season: coordinate.season, episode: coordinate.episode)) else { return .wholeFile }
        // A partial proof can locate Restart, but cannot authorize browsing
        // across the unverified edge of the current episode.
        guard let bounds = PlayerEpisodeChapterBounds.resolve(coordinate: coordinate, fileName: fileName,
                chapters: chapters, duration: duration),
              placement.first == coordinate.episode || bounds.start != nil,
              placement.following == nil || bounds.followingStart != nil else {
            return .unverified(id: episodeID, coordinate: coordinate)
        }
        let start = bounds.start ?? 0
        let end = bounds.followingStart ?? duration
        guard start < end, end <= duration else { return .unverified(id: episodeID, coordinate: coordinate) }
        return .episode(id: episodeID, coordinate: coordinate, interval: start..<end)
    }

    func contains(_ time: TimeInterval) -> Bool {
        guard time.isFinite, time >= 0 else { return false }
        return switch self {
        case .wholeFile: true
        case .episode(_, _, let interval): interval.contains(time)
        case .unverified: false
        }
    }

    func displayTime(for chapter: VPPlayerEngine.ChapterInfo) -> TimeInterval {
        if case .episode(_, _, let interval) = self { return chapter.startTime - interval.lowerBound }
        return chapter.startTime
    }

    func canBrowse(_ time: TimeInterval, duration: TimeInterval) -> Bool {
        duration.isFinite && time < duration && contains(time)
    }

    // Source timestamps are ordered, but chapter IDs can be sparse and a
    // combined file can contain the following episode at the very next ID.
    func position(in chapters: [VPPlayerEngine.ChapterInfo], at time: TimeInterval,
                  duration: TimeInterval) -> (current: Int?, next: Int?) {
        guard canBrowse(time, duration: duration) else { return (nil, nil) }
        let current = chapters.last { $0.startTime <= time && canBrowse($0.startTime, duration: duration) }
        let next = chapters.first { $0.startTime > time && canBrowse($0.startTime, duration: duration) }
        return (current?.id, next?.id)
    }
}

struct PlayerChapterJumpContext: Equatable {
    let sourceRevision: UUID
    let expansionID: UUID?
    var scope: PlayerChapterBrowserScope = .wholeFile

    func offersDockShortcut(chapters: [VPPlayerEngine.ChapterInfo], duration: TimeInterval) -> Bool {
        expansionID == nil && chapters.contains { scope.canBrowse($0.startTime, duration: duration) }
    }

    func target(for requested: VPPlayerEngine.ChapterInfo, current: Self?,
                chapters: [VPPlayerEngine.ChapterInfo], duration: TimeInterval,
                verifiedEpisodeStart: VPPlayerEngine.ChapterInfo? = nil) -> TimeInterval? {
        guard current == self, chapters.contains(requested),
              duration.isFinite, duration > 0,
              requested.startTime.isFinite, requested.startTime >= 0, requested.startTime < duration,
              scope.contains(requested.startTime) || verifiedEpisodeStart == requested
        else { return nil }
        return requested.startTime
    }
}

struct PlayerEpisodeChapterShortcut: Equatable {
    let episodeID: String
    let coordinate: EpisodePlaybackCoordinate
    let chapter: VPPlayerEngine.ChapterInfo

    var title: String { "Go to Start of Episode \(coordinate.episode)" }

    static func resolve(episodeID: String, coordinate: EpisodePlaybackCoordinate, fileName: String,
                        chapters: [VPPlayerEngine.ChapterInfo], duration: TimeInterval) -> Self? {
        guard let bounds = PlayerEpisodeChapterBounds.resolve(coordinate: coordinate, fileName: fileName,
            chapters: chapters, duration: duration), bounds.hasEarlierEpisode else { return nil }
        return .init(episodeID: episodeID, coordinate: coordinate, chapter: bounds.chapter)
    }
}

struct PlayerEpisodeChapterButton: View {
    let shortcut: PlayerEpisodeChapterShortcut
    let onJump: () -> Void

    var body: some View {
        Button(action: onJump) {
            Label {
                VStack(alignment: .leading, spacing: VPSpace.micro) {
                    Text(shortcut.title)
                    Text("Starts at \(shortcut.chapter.startTime.formattedDuration)")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "arrow.turn.down.right").accessibilityHidden(true)
            }
        }
        .accessibilityIdentifier("player.chapters.episodeStart")
        .accessibilityHint("Seeks to the named chapter in this file without changing the selected episode.")
    }
}

struct PlayerChapterBrowserRows: View {
    let engine: VPPlayerEngine
    var scope: PlayerChapterBrowserScope = .wholeFile
    var isCurrent = true
    let onSelect: (VPPlayerEngine.ChapterInfo) -> Void

    var body: some View {
        if !isCurrent {
            note("These chapters are no longer current. Go back and reopen Chapters.")
        } else if case .unverified = scope {
            note("The chapter boundaries for this episode aren’t verified in this file.")
        } else {
            let duration = engine.duration
            let visibleChapters = engine.chapters.filter { scope.canBrowse($0.startTime, duration: duration) }
            let position = scope.position(in: visibleChapters, at: engine.currentTime, duration: duration)
            Section {
                if case .episode(_, let coordinate, _) = scope {
                    VStack(alignment: .leading, spacing: VPSpace.micro) {
                        Text("Season \(coordinate.season), Episode \(coordinate.episode)").font(.headline)
                        note("Chapter times match this episode’s timeline.")
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                if visibleChapters.isEmpty {
                    note("No chapters are available on this timeline.")
                }
                ForEach(visibleChapters) { chapter in
                    let isCurrentChapter = position.current == chapter.id
                    Button {
                        onSelect(chapter)
                    } label: {
                        PlayerChapterOptionLabel(chapter: chapter, isCurrent: isCurrentChapter, isNext: position.next == chapter.id,
                            displayStart: scope.displayTime(for: chapter))
                    }
                    .accessibilityAddTraits(isCurrentChapter ? [.isSelected] : [])
                    .accessibilityIdentifier("player.chapter.\(chapter.id)")
                }
            }
        }
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct PlayerChapterOptionLabel: View {
    let chapter: VPPlayerEngine.ChapterInfo
    var isCurrent = false
    var isNext = false
    var displayStart: TimeInterval?

    private var time: String { (displayStart ?? chapter.startTime).formattedDuration }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: VPSpace.normal) {
                title.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 0)
                timestamp
            }
            VStack(alignment: .leading, spacing: VPSpace.micro) {
                title.fixedSize(horizontal: false, vertical: true)
                timestamp
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(chapter.title))
        .accessibilityValue(Text(isCurrent ? "Current chapter, starts at \(time)" :
            isNext ? "Next chapter, starts at \(time)" : "Starts at \(time)"))
    }

    private var title: some View {
        VStack(alignment: .leading, spacing: VPSpace.micro) {
            Text(chapter.title).fontWeight(isCurrent ? .semibold : .regular)
            if isCurrent || isNext {
                HStack(spacing: VPSpace.micro) {
                    Image(systemName: isCurrent ? "play.fill" : "forward.end")
                    Text(isCurrent ? "Current Chapter" : "Next Chapter")
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(isCurrent ? AnyShapeStyle(VPColor.accentLight) : AnyShapeStyle(.secondary))
            }
        }
    }

    private var timestamp: some View {
        Text(verbatim: time)
            .font(.subheadline.monospacedDigit())
            .foregroundStyle(.secondary)
            .fixedSize()
    }
}

/// The overlay occupies the rail's bounds but never contributes to the
/// transport's intrinsic size. Place the measured card by its bottom edge:
/// wrapping a title or receiving a frame grows it away from the playhead.
private struct PlayerScrubPreviewPlacement: Layout {
    let playheadX: CGFloat
    let knobRadius: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions(by: .zero)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let card = subviews.first, bounds.width > 0 else { return }
        let width = min(bounds.width, PlayerCinematicChromePolicy.scrubPreviewMaximumWidth)
        let cardProposal = ProposedViewSize(width: width, height: nil)
        let size = card.sizeThatFits(cardProposal)
        let center = PlayerViewPolicy.scrubPreviewLabelX(progressX: playheadX, barWidth: bounds.width,
            previewWidth: size.width)
        card.place(at: CGPoint(x: bounds.minX + center,
                               y: bounds.midY - knobRadius - PlayerCinematicChromePolicy.scrubPreviewKnobGap),
                   anchor: .bottom, proposal: cardProposal)
    }
}

struct PlayerScrubPreviewCard: View {
    let time: TimeInterval
    let chapter: String?
    let image: Image?
    let playheadX: CGFloat
    let knobRadius: CGFloat
    let railWidth: CGFloat
    var departure: PlayerScrubDeparture? = nil
    /// The drag's rate by distance; below 1 the card says so ("Half speed").
    var rate: Double = 1
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let padding: CGFloat = 10
        let width = min(railWidth, PlayerCinematicChromePolicy.scrubPreviewMaximumWidth)
        // Leave the vertical space to the time and chapter at the largest
        // sizes, so a decorative image can't push the card off the picture.
        let thumbnailLimit = textSize >= .accessibility4
            ? PlayerCinematicChromePolicy.scrubPreviewLargeTextThumbnailWidth
            : PlayerCinematicChromePolicy.scrubPreviewThumbnailWidth
        let thumbnailWidth = min(thumbnailLimit, width - padding * 2)
        let shape = RoundedRectangle(cornerRadius: PlayerCinematicChromePolicy.scrubPreviewChipCornerRadius)
        if thumbnailWidth > 0 {
            PlayerScrubPreviewPlacement(playheadX: playheadX, knobRadius: knobRadius) {
                VStack(spacing: 4) {
                    if let image {
                        image.resizable().scaledToFit()
                            .frame(width: thumbnailWidth, height: thumbnailWidth * 9 / 16)
                            .background(.black)
                            .clipShape(RoundedRectangle(
                                cornerRadius: PlayerCinematicChromePolicy.scrubPreviewThumbnailCornerRadius))
                            .padding(.bottom, 2)
                    }
                    let target = Text(PlayerScrubPolicy.previewLabel(for: time))
                        .font(.callout.weight(.semibold).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    if let delta = departure?.deltaLabel(to: time) {
                        let offset = Text(delta)
                            .font(.caption.weight(.medium).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.78))
                            .lineLimit(1)
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 10) { target; offset }.fixedSize()
                            VStack(spacing: 2) { target; offset }.fixedSize()
                            target
                        }
                    } else {
                        target
                    }
                    if let chapter {
                        Text(chapter)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.86))
                            .lineLimit(textSize.isAccessibilitySize ? (image == nil ? 4 : 3) : 2)
                    }
                    if let caption = PlayerScrubPolicy.scrubRateCaption(rate) {
                        Label(caption, systemImage: "tortoise.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.78))
                            .lineLimit(1)
                    }
                }
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .padding(.horizontal, padding)
                .padding(.vertical, 8)
                .fixedSize(horizontal: false, vertical: true)
                .background(Color(white: 0.10), in: shape)
                .overlay { shape.strokeBorder(.white.opacity(0.18), lineWidth: 0.5) }
                .shadow(color: .black.opacity(0.24), radius: 5, y: 2)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// Picture First keeps its live timeline below the movie. Draw the one shared
/// preview against the movie canvas instead of overflowing the detached rail.
struct PlayerDetachedScrubPreview: View {
    let time: TimeInterval
    let duration: TimeInterval
    let chapter: String?
    let image: Image?
    let maximumWidth: CGFloat
    let bottomInset: CGFloat
    var departure: PlayerScrubDeparture? = nil
    var rate: Double = 1

    var body: some View {
        GeometryReader { proxy in
            let width = min(maximumWidth, max(0, proxy.size.width - 32))
            let fraction = PlayerViewPolicy.progressBarDisplayPercent(displayTime: time, duration: duration)
            PlayerScrubPreviewCard(time: time, chapter: chapter, image: image,
                playheadX: width * fraction, knobRadius: 0, railWidth: width, departure: departure, rate: rate)
                .frame(width: width, height: 0)
                .position(x: proxy.size.width / 2, y: max(0, proxy.size.height - bottomInset))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Reflow the same seek control, rather than letting ViewThatFits build a
/// second gesture target and switch branches as the width changes.
private struct PlayerTimelineLayout: Layout {
    let stacksClocks: Bool
    private let inlineSpacing: CGFloat = 12
    private let stackedClockGap: CGFloat = 8

    private struct Arrangement {
        let size: CGSize
        let frames: [CGRect]
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrangement(width: proposal.width, subviews: subviews)?.size ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let result = arrangement(width: bounds.width, subviews: subviews) else { return }
        for (view, frame) in zip(subviews, result.frames) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                       anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }

    private func arrangement(width: CGFloat?, subviews: Subviews) -> Arrangement? {
        guard subviews.count == 3 else { return nil }
        let elapsed = subviews[0].sizeThatFits(.unspecified)
        let remaining = subviews[2].sizeThatFits(.unspecified)
        let clockWidth = elapsed.width + remaining.width
        let inlineMinimum = clockWidth + inlineSpacing * 2 + PlayerChromeLayoutPolicy.inlineTimelineMinimumTrackWidth
        let available = width.flatMap { $0.isFinite ? max(0, $0) : nil } ?? inlineMinimum
        let inline = !stacksClocks && available >= inlineMinimum
        let railWidth = inline ? available - clockWidth - inlineSpacing * 2 : available
        let rail = subviews[1].sizeThatFits(.init(width: railWidth, height: nil))

        if inline {
            let height = max(elapsed.height, rail.height, remaining.height)
            return Arrangement(size: CGSize(width: available, height: height), frames: [
                CGRect(origin: CGPoint(x: 0, y: (height - elapsed.height) / 2), size: elapsed),
                CGRect(x: elapsed.width + inlineSpacing, y: (height - rail.height) / 2,
                       width: railWidth, height: rail.height),
                CGRect(origin: CGPoint(x: available - remaining.width, y: (height - remaining.height) / 2), size: remaining)
            ])
        }

        let clockSpace = max(0, available - stackedClockGap)
        let leftWidth = clockWidth <= clockSpace ? elapsed.width : clockSpace / 2
        let rightWidth = clockWidth <= clockSpace ? remaining.width : clockSpace / 2
        let left = subviews[0].sizeThatFits(.init(width: leftWidth, height: nil))
        let right = subviews[2].sizeThatFits(.init(width: rightWidth, height: nil))
        let clocksY = rail.height + PlayerCinematicChromePolicy.progressTimeLabelSpacing
        let clockHeight = max(left.height, right.height)
        return Arrangement(size: CGSize(width: available, height: clocksY + clockHeight), frames: [
            CGRect(x: 0, y: clocksY + (clockHeight - left.height) / 2, width: leftWidth, height: left.height),
            CGRect(x: 0, y: 0, width: railWidth, height: rail.height),
            CGRect(x: available - rightWidth, y: clocksY + (clockHeight - right.height) / 2,
                   width: rightWidth, height: right.height)
        ])
    }
}

private extension EnvironmentValues {
    @Entry var stacksPlayerTimelineClocks = false
}

extension EnvironmentValues {
    /// False in a dock that stays built while it is hidden. It shows nothing, so the film's clock must not draw it
    /// again three to four times a second through the whole film; it reads the clock in the moment it is shown.
    @Entry var playerDockFollowsClock = true
    /// Set by the dock from the viewer's choice and the text size; a tool face reads it.
    @Entry var playerDockShowsLabels = true
}

struct PlayerTimelineStrip<Track: View>: View {
    let readout: PlayerTimelineReadout
    @ViewBuilder var track: () -> Track
    @Environment(\.stacksPlayerTimelineClocks) private var stacksClocks

    var body: some View {
        PlayerTimelineLayout(stacksClocks: stacksClocks) {
            clockLane(readout.elapsed, reference: readout.widthReference, alignment: .leading)
            track()
            // Both clock styles reserve the same lane, including the sign, so
            // showing total duration cannot move the seek target.
            clockLane(readout.trailingTime, reference: "-\(readout.widthReference)", alignment: .trailing)
        }
    }

    // Reserve from the movie's duration, not the text on the current tick.
    // Crossing an hour can't move the seek target or reflow the dock.
    private func clockLane(_ time: String, reference: String, alignment: Alignment) -> some View {
        clockText(reference)
            .frame(maxWidth: .infinity, alignment: alignment)
            .hidden()
            .overlay(alignment: alignment) { clockText(time) }
            .accessibilityHidden(true)
    }

    private func clockText(_ time: String) -> some View {
        Text(verbatim: time)
            .font(.caption.weight(.medium).monospacedDigit())
            .foregroundStyle(.white.opacity(PlayerCinematicVisualPolicy.timeLabelOpacity))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .accessibilityHidden(true)
    }
}

enum PlayerQuickTool: Hashable {
    case customize, audio, episodes, viewing, surroundings
    case subtitles(find: Bool)
    case moveDock(PlayerDockMoveOffer)
    case nextEpisode(PlayerSessionRequest.NextEpisodeCandidate)
    case serverNext(UUID)
    case serverGuide(UUID)
}

struct PlayerToolsNextEpisodePresentation: Equatable {
    let title: String
    let detail: String
    let symbol: String
    let dockCoordinate: String
    let dockAction: String?
    let resumes: Bool

    init(_ next: PlayerSessionRequest.NextEpisodeCandidate) {
        resumes = !next.needsDownloadChoice && next.savedFile?.requiresResume == true
        title = resumes ? "Resume Next Episode" : next.nextActionTitle
        dockCoordinate = "S\(next.seasonNumber) E\(next.episodeNumber)"
        dockAction = next.needsDownloadChoice ? "Versions" : resumes ? "Resume" : nil
        let coordinate = "S\(next.seasonNumber) · E\(next.episodeNumber)"
        if let name = PlayerDockTitleLine.nameWithoutCode(next.title) {
            detail = "\(coordinate) · \(name)"
        } else {
            detail = coordinate
        }
        symbol = next.nextActionSymbol
    }
}

struct PlayerToolsNextEpisodeRow: View {
    let presentation: PlayerToolsNextEpisodePresentation
    let isResolving: Bool
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            PlayerToolRow(icon: presentation.symbol, title: presentation.title, detail: presentation.detail,
                emphasizesDetail: true)
                .padding(.horizontal, 8)
                #if os(visionOS)
                .hoverEffect(.highlight)
                #endif
        }
        .disabled(isResolving)
        .accessibilityLabel(presentation.title)
        .accessibilityValue(presentation.detail)
        .accessibilityIdentifier("player.tools.nextEpisode")
    }
}

/// Acceptance Turn X: the Speed panel covered half the picture with its last row behind
/// the dock. It is capped at the space above the dock and sized to its rows below that.
struct PlayerSpeedPanelSize: Equatable {
    let minHeight: CGFloat
    let maxHeight: CGFloat
    /// The whole space between the dock (or, for the detached dock below the picture, the
    /// window's bottom edge) and the caption band, less margins: no fixed cap.
    let spaceAboveDock: CGFloat

    /// `captionBand` is kept free at the top of the window for the subtitle line while
    /// subtitles are on (PlayerDockMenuCaptionPolicy.band), so a dock menu never covers it.
    /// `dockInWindow` false: the dock is the detached one below the picture, so a panel may
    /// start just above the window's bottom edge (candidate 69).
    init(container: CGSize, deckHeight: CGFloat, dockPadding: CGFloat, usesAccessibilityText: Bool,
         captionBand: CGFloat = 0, dockInWindow: Bool = true) {
        let height = container.height.isFinite && container.height > 0 ? container.height : 720
        let deck = dockInWindow ? (deckHeight.isFinite && deckHeight > 0 ? deckHeight : 120) : 0
        let padding = dockInWindow ? (dockPadding.isFinite ? max(0, dockPadding) : 16) : 0
        let band = captionBand.isFinite ? max(0, captionBand) : 0
        let aboveDock = max(160, height - deck - padding - 24 - band)
        spaceAboveDock = aboveDock
        maxHeight = min(usesAccessibilityText ? 620 : 440, aboveDock)
        minHeight = min(usesAccessibilityText ? 240 : 160, maxHeight)
    }
}

/// A dock menu's canvas (acceptance on candidate 66, J43–J44): as wide as its content prefers
/// (within the window) and no taller than the space above the dock, which is what a popover
/// from the dock gets in the default player window (1280 × 533: about 300 points).
struct PlayerDockMenuCanvas: Equatable {
    let minWidth: CGFloat
    let maxWidth: CGFloat
    let minHeight: CGFloat
    let maxHeight: CGFloat

    init(container: CGSize, deckHeight: CGFloat, dockPadding: CGFloat, preferredWidth: CGFloat,
         usesAccessibilityText: Bool, captionBand: CGFloat = 0, dockInWindow: Bool = true) {
        let width = container.width.isFinite && container.width > 0 ? container.width : 1_280
        let above = PlayerSpeedPanelSize(container: container, deckHeight: deckHeight, dockPadding: dockPadding,
                                         usesAccessibilityText: usesAccessibilityText, captionBand: captionBand,
                                         dockInWindow: dockInWindow)
        maxWidth = max(280, min(preferredWidth, width - 40))
        minWidth = maxWidth
        // Up to the caption band, not a fixed cap: every Tools row shows at the standard size
        // in the default window with the default dock (candidate 69: two rows and a fade).
        maxHeight = above.spaceAboveDock
        minHeight = min(usesAccessibilityText ? 240 : 180, maxHeight)
    }
}

/// A dock menu may not cover the subtitle line: while one is open the line sits above it.
enum PlayerDockMenuCaptionPolicy {
    /// The room kept at the top of the window for the subtitle line while subtitles are on
    /// (acceptance Turn Y: at the largest size the Subtitles menu reached the top and hid it).
    static func band(subtitlesOn: Bool, usesAccessibilityText: Bool) -> CGFloat {
        subtitlesOn ? (usesAccessibilityText ? 140 : 80) : 0
    }

    /// The band the subtitle line needs, from its own size (subtitles don't follow the app's
    /// text size): one line and its margins; the caption stage shrinks a longer cue to fit.
    static func band(subtitlesOn: Bool, fontSize: Double) -> CGFloat {
        guard subtitlesOn else { return 0 }
        let size = fontSize.isFinite ? fontSize : 24
        return max(72, (CGFloat(size) * 1.4 + 32).rounded(.up))
    }

    /// With a band, the line sits in it: never higher than the band's lower edge.
    static func inset(base: CGFloat, openMenuHeight: CGFloat, containerHeight: CGFloat,
                      band: CGFloat = 0) -> CGFloat {
        guard openMenuHeight.isFinite, openMenuHeight > 0 else { return base }
        let ceiling = containerHeight.isFinite && containerHeight > 0
            ? (band > 0 ? containerHeight - band : containerHeight * 0.85) : base + openMenuHeight + 12
        return max(base, min(base + openMenuHeight + 12, ceiling))
    }
}

/// Journey J34: which place the Viewing sheet marks current.
enum PlayerViewingPlacePolicy {
    /// No app room open and the picture in the window, whichever player plays it. Apple's
    /// expanded player (and any Apple environment chosen there) is not ours to mark.
    static func isMovieWindowCurrent(appRoomOpen: Bool, applePlayerPresented: Bool) -> Bool {
        !appRoomOpen && !applePlayerPresented
    }
}

struct PlayerToolsMenuSize: Equatable {
    let minWidth: CGFloat
    let maxWidth: CGFloat
    let minHeight: CGFloat
    let maxHeight: CGFloat

    init(container: CGSize, usesAccessibilityText: Bool) {
        let widthLimit: CGFloat = usesAccessibilityText ? 530 : 436
        let heightLimit: CGFloat = usesAccessibilityText ? 560 : 440
        let availableWidth = container.width.isFinite && container.width > 0
            ? max(280, container.width - 40) : widthLimit
        let availableHeight = container.height.isFinite && container.height > 0
            ? max(280, (container.height - 72).rounded(.down)) : heightLimit
        maxWidth = min(widthLimit, availableWidth)
        maxHeight = min(heightLimit, availableHeight)
        minWidth = min(usesAccessibilityText ? 400 : 348, maxWidth)
        minHeight = min(usesAccessibilityText ? 420 : 344, maxHeight)
    }
}

struct PlayerQuickDockMoveRow: View {
    let offer: PlayerDockMoveOffer
    let onMove: () -> Void

    private var movesBelow: Bool { offer.to == .belowPicture }
    private var title: String { movesBelow ? "Controls Below Picture" : "Controls On Picture" }

    var body: some View {
        Button(action: onMove) {
            PlayerToolsMenuRow(icon: movesBelow ? "arrow.down.to.line" : "arrow.up.to.line", title: title)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(offer.from.title)
        .accessibilityIdentifier("player.tools.moveControls")
    }
}

struct PlayerToolRow: View {
    let icon: String
    let title: String
    let detail: String?
    var emphasizesDetail = false
    @ScaledMetric(relativeTo: .body) private var iconSize = 19.0

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: iconSize, weight: .medium))
                .frame(width: iconSize * 1.45)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body.weight(.medium))
                if let detail {
                    Text(detail).font(.subheadline)
                        .foregroundStyle(emphasizesDetail ? Color.primary.opacity(0.82) : Color.secondary)
                }
            }
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(.primary)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget, alignment: .leading)
        .contentShape(Rectangle())
    }
}

enum PlayerVolumePolicy {
    static func restoredVolume(lastAudibleVolume: Float) -> Float {
        lastAudibleVolume.isFinite && lastAudibleVolume > 0 ? min(1, lastAudibleVolume) : 1
    }
}

enum PlayerTrackNamePolicy {
    static func qualifiedLanguageLabel(_ language: String?, locale: Locale = .current) -> String? {
        let identity = PlayerTitlePreferences.Track(name: "", language: language)
        guard let tag = identity.languageTag else { return nil }
        guard let label = locale.localizedString(forIdentifier: tag),
              label != identity.language.flatMap({ locale.localizedString(forLanguageCode: $0) }) else { return tag }
        return label
    }

    static func displayName(_ name: String, language: String?, locale: Locale = .current) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let language, !language.isEmpty else { return name }
        let base = PlayerTitlePreferences.Track(name: "", language: language).language
        // File titles often keep the three-letter code after the track
        // language has been normalized. Never rewrite an authored description.
        let isLanguageCode = (2...3).contains(trimmed.utf8.count) && base != nil
            && PlayerTitlePreferences.Track(name: "", language: trimmed).language == base
        guard trimmed.isEmpty || trimmed.caseInsensitiveCompare(language) == .orderedSame || isLanguageCode else { return name }
        return locale.localizedString(forLanguageCode: base ?? language) ?? name
    }

    static func subtitleTitle(_ name: String, language: String?, role: PlayerTitlePreferences.Track.Role? = nil,
                              includesVariant: Bool = true) -> String {
        let display = displayName(name, language: language).trimmingCharacters(in: .whitespacesAndNewlines)
        let title: String
        if includesVariant, let variant = qualifiedLanguageLabel(language),
           display.range(of: variant, options: .caseInsensitive) == nil {
            let base = PlayerTitlePreferences.Track(name: "", language: language).language
            let baseName = base.flatMap { Locale.current.localizedString(forLanguageCode: $0) }
            title = display.isEmpty || display == baseName ? variant : "\(display) · \(variant)"
        } else {
            title = display.isEmpty ? "Subtitle track" : display
        }
        guard let role, let label = subtitleRoleLabel(role, unlessNamedIn: title) else { return title }
        return "\(title) · \(label)"
    }

    static func subtitleTitle(_ track: PlayerTitlePreferences.Track) -> String {
        subtitleTitle(track.name, language: track.preferredLanguageIdentifier, role: track.role)
    }

    static func subtitleRoleLabel(_ role: PlayerTitlePreferences.Track.Role?, unlessNamedIn title: String) -> String? {
        guard role == .forced || role == .sdh else { return nil }
        let words = title.lowercased().split { !$0.isLetter && !$0.isNumber }
        if role == .forced {
            return words.contains("forced") ? nil : "Forced subtitles"
        }
        let phrase = words.joined(separator: " ")
        return words.contains("sdh") || phrase.contains("closed captions") || phrase.contains("hearing impaired")
            || phrase.contains("accessibility captions") ? nil : "Accessibility captions"
    }

    static func subtitleDetails(language: String?, role: PlayerTitlePreferences.Track.Role?, title: String) -> [String] {
        let localized = language.flatMap { Locale.current.localizedString(forLanguageCode: $0) }
        let languageLabel = qualifiedLanguageLabel(language) ?? localized ?? PlayerViewPolicy.subtitleTrackLanguageLabel(language)
        let detail = languageLabel.flatMap { title.caseInsensitiveCompare($0) == .orderedSame ? nil : $0 }
        return [subtitleRoleLabel(role, unlessNamedIn: title), detail].compactMap { $0 }
    }

    /// The language of a track in words for a list's second line, the same in the window and in a room.
    /// Nil when the title already says it, by itself or as a region ("Portuguese (Brazil)").
    static func languageDetail(_ track: PlayerTitlePreferences.Track, title: String) -> String? {
        guard let code = track.language, qualifiedLanguageLabel(track.preferredLanguageIdentifier) == nil else { return nil }
        let name = Locale.current.localizedString(forLanguageCode: code) ?? code.uppercased()
        return title.localizedCaseInsensitiveContains(name) ? nil : name
    }

    static func audioTitle(_ track: PlayerTitlePreferences.Track) -> String {
        if let language = track.language,
           track.name.isEmpty || PlayerTitlePreferences.Track(name: "", language: track.name).language == language,
           let localized = qualifiedLanguageLabel(track.preferredLanguageIdentifier)
                ?? Locale.current.localizedString(forLanguageCode: language) { return localized }
        let title = displayName(track.name, language: track.language)
        return title.isEmpty ? "Audio track" : title
    }

    static func audioRoleLabel(_ track: PlayerTitlePreferences.Track) -> String? {
        switch track.role {
        case .audioDescription: return "Audio Description"
        case .enhancedDialogue: return "Enhanced Dialogue"
        case .commentary: return "Commentary"
        case .auxiliary: return "Alternate Audio"
        case .main, .forced, .sdh: return nil
        }
    }

    static func audioDetails(_ track: PlayerTitlePreferences.Track, title: String) -> [String] {
        let language = qualifiedLanguageLabel(track.preferredLanguageIdentifier)
            ?? track.language.flatMap { Locale.current.localizedString(forLanguageCode: $0) }
        return [language, audioRoleLabel(track)].compactMap { detail in
            guard let detail, title.range(of: detail, options: .caseInsensitive) == nil else { return nil }
            return detail
        }
    }

    static func audioLabel(_ track: PlayerTitlePreferences.Track) -> String {
        let title = audioTitle(track)
        var parts = [title] + audioDetails(track, title: title)
        if let channels = channelLabel(track) { parts.append("Source: \(channels)") }
        return parts.joined(separator: ", ")
    }

    static func channelLabel(_ track: PlayerTitlePreferences.Track) -> String? {
        guard let count = track.sourceChannelCount else { return nil }
        return count == 1 ? "1 channel" : "\(count) channels"
    }
}

struct PlayerSubtitleTrackRow: View {
    let name: String
    let language: String?
    let isSelected: Bool
    let role: PlayerTitlePreferences.Track.Role?
    let status: String?
    let formatDetail: String?

    init(name: String, language: String?, isSelected: Bool, role: PlayerTitlePreferences.Track.Role?, status: String?,
         formatDetail: String? = nil) {
        self.name = name
        self.language = language
        self.isSelected = isSelected
        self.role = role
        self.status = status
        self.formatDetail = formatDetail
    }

    init(track: PlayerTitlePreferences.Track, isSelected: Bool, status: String? = nil, formatDetail: String? = nil) {
        self.init(name: track.name, language: track.preferredLanguageIdentifier, isSelected: isSelected,
            role: track.role, status: status, formatDetail: formatDetail)
    }

    var body: some View {
        let title = PlayerTrackNamePolicy.subtitleTitle(name, language: language, includesVariant: false)
        let details = PlayerTrackNamePolicy.subtitleDetails(language: language, role: role, title: title)
            + [formatDetail].compactMap { $0 }
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .foregroundStyle(VPColor.textPrimary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                if !details.isEmpty {
                    Text(details.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let status {
                    Label(status, systemImage: "clock")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if isSelected { PlayerChosenTick() }
        }
    }
}

struct PlayerAudioTrackRow: View {
    let track: PlayerTitlePreferences.Track
    let isSelected: Bool
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let channels = PlayerTrackNamePolicy.channelLabel(track)
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                let title = PlayerTrackNamePolicy.audioTitle(track)
                Text(title)
                    .foregroundStyle(VPColor.textPrimary)
                    .lineLimit(3)
                let details = PlayerTrackNamePolicy.audioDetails(track, title: title)
                if !details.isEmpty {
                    Text(details.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(VPColor.textSecondary)
                }
                if textSize.isAccessibilitySize, let channels { badge(channels) }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            if !textSize.isAccessibilitySize, let channels { badge(channels) }
            if isSelected { PlayerChosenTick() }
        }
        .frame(minHeight: VPSpace.minTapTarget, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(PlayerTrackNamePolicy.audioLabel(track))
    }

    private func badge(_ label: String) -> some View {
        Text(label)
            .font(.caption.weight(.semibold))
            .foregroundStyle(VPColor.textPrimary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(.primary.opacity(0.09), in: VPPillShape())
            .layoutPriority(1)
    }
}

/// The one chosen mark in the player's panels and the room panel (batch 7): drawn on the plum
/// selection fill, white so it reads on it; never the system blue.
struct PlayerChosenTick: View {
    var body: some View {
        Image(systemName: "checkmark")
            .font(.body.weight(.bold))
            .foregroundStyle(.white)
            .accessibilityHidden(true)
    }
}
