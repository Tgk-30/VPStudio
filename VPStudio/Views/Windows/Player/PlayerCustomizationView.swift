import SwiftUI

struct PlayerCustomizationView: View {
    var previewContext: PlayerDockPreviewContext? = nil
    @AppStorage(PlayerControlPreferences.storageKey) private var preferencesData = Data()
    @State private var presetChange: PlayerControlPresetChange?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var preferences: PlayerControlPreferences { .decode(preferencesData) }

    var body: some View {
        VPPageShell(
            title: "Customize Your Player",
            subtitle: "Changes apply to the movie window. Apple’s expanded player keeps its own controls."
        ) {
            PlayerControlLayoutPanel(preferences: preferences,
                canUndo: presetChange?.undo(ifCurrent: preferences) != nil,
                onPreset: applyPreset, onUndo: undoPreset, previewContext: previewContext,
                onShortcut: editShortcut, showsLabels: binding(\.prefersDockLabels))
            layoutSection
            interactionSection
            shortcutsSection
            PlayerKeyboardCustomizationPanel(configuration: preferences.keyboardConfiguration) {
                binding(\.keyboardMode).wrappedValue = $0
            }
        }
        .defaultScrollAnchor(QARuntimeOptions.scrollAnchorBottom ? .bottom : .top)
        .onChange(of: preferences) { _, current in
            if current != presetChange?.applied { presetChange = nil }
        }
        .navigationTitle("Player Customization")
        #if !os(macOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private var layoutSection: some View {
        VPCard {
            VStack(alignment: .leading, spacing: VPSpace.normal) {
                VPSectionHeader(title: "Dock layout", systemImage: "rectangle.bottomthird.inset.filled")
                VStack(alignment: .leading, spacing: VPSpace.tight) {
                    Text("Control layout").font(VPFont.bodyEmphasis)
                    if dynamicTypeSize.isAccessibilitySize { layoutPicker.pickerStyle(.menu) }
                    else {
                        choiceChips("Control layout", selection: binding(\.layout),
                                    options: PlayerControlPreferences.Layout.allCases.map { ($0.title, $0) })
                    }
                    Text("Compact places the timeline beside the essential controls when there’s room.")
                        .font(VPFont.caption)
                        .foregroundStyle(VPColor.textSecondary)
                }
                VStack(alignment: .leading, spacing: VPSpace.tight) {
                    Text("Dock position").font(VPFont.bodyEmphasis)
                    if dynamicTypeSize.isAccessibilitySize { positionPicker.pickerStyle(.menu) }
                    else {
                        choiceChips("Dock position", selection: binding(\.position),
                                    options: PlayerControlPreferences.Position.availableCases.map { ($0.title, $0) })
                    }
                    if preferences.position == .belowPicture {
                        Text("Keeps the controls below the window, out of the picture.")
                            .font(VPFont.caption)
                            .foregroundStyle(VPColor.textSecondary)
                        Toggle("Move title with dock", isOn: binding(\.prefersTitleInDock))
                            .accessibilityIdentifier("player.customization.dock.title")
                        Text("The title and episode join the controls below the movie. Close stays in the window.")
                            .font(VPFont.caption)
                            .foregroundStyle(VPColor.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                PlayerTimelineClockSettings(clock: binding(\.timelineClock))
                Toggle("Show quality, codec and capability information", isOn: binding(\.showsTechnicalInfo))
                Text("Playback details stay in Player Tools. Errors and recovery actions are always visible.")
                    .font(VPFont.caption)
                    .foregroundStyle(VPColor.textSecondary)
            }
        }
    }

    /// A two- or three-way choice as the app's chips: the chosen one plum (`.selected`), not the
    /// system segmented control's white segment (J48).
    private func choiceChips<Value: Hashable>(_ label: String, selection: Binding<Value>,
                                              options: [(String, Value)]) -> some View {
        HStack(spacing: VPSpace.tight) {
            ForEach(options, id: \.1) { title, value in
                let chosen = selection.wrappedValue == value
                Button { selection.wrappedValue = value } label: {
                    HStack(spacing: 6) {
                        if chosen { PlayerChosenTick() }
                        Text(title)
                    }
                }
                    .buttonStyle(VPButtonStyle(kind: chosen ? .selected : .secondary))
                    .accessibilityLabel(title)
                    .accessibilityAddTraits(chosen ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }

    private var layoutPicker: some View {
        Picker("Control layout", selection: binding(\.layout)) {
            ForEach(PlayerControlPreferences.Layout.allCases) { layout in Text(layout.title).tag(layout) }
        }
        .labelsHidden()
    }

    private var positionPicker: some View {
        Picker("Dock position", selection: binding(\.position)) {
            ForEach(PlayerControlPreferences.Position.availableCases) { position in Text(position.title).tag(position) }
        }
        .labelsHidden()
    }

    private var interactionSection: some View {
        VPCard {
            VStack(alignment: .leading, spacing: VPSpace.normal) {
                VPSectionHeader(title: "Playback interaction", systemImage: "hand.tap")
                let layout = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: VPSpace.tight))
                    : AnyLayout(HStackLayout(spacing: VPSpace.normal))
                layout {
                    Text("Hide controls after")
                        .font(VPFont.body)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Picker("Hide controls after", selection: binding(\.hideAfterSeconds)) {
                        ForEach(PlayerControlPreferences.hideIntervals, id: \.self) { seconds in
                            Text(seconds == 0 ? "Never" : "\(seconds) seconds").tag(seconds)
                        }
                    }
                    .labelsHidden()
                }
                PlayerSkipIntervalSettings(backward: binding(\.skipBackwardSeconds),
                                           forward: binding(\.skipForwardSeconds))
                Text("The buttons, double-tap and timeline adjustments use these intervals. VPStudio rooms use the same controls; Apple’s expanded player keeps its own. VoiceOver keeps controls available.")
                    .font(VPFont.caption)
                    .foregroundStyle(VPColor.textSecondary)
            }
        }
    }

    private var shortcutsSection: some View {
        VPCard {
            VStack(alignment: .leading, spacing: VPSpace.normal) {
                VPSectionHeader(title: "Windowed shortcuts", systemImage: "ellipsis.circle")
                Toggle("Prefer volume in the dock", isOn: binding(\.prefersVolumeInDock))
                    .accessibilityIdentifier("player.customization.dock.volume")
                Toggle("Prefer Play Next in the dock", isOn: binding(\.prefersNextInDock))
                    .accessibilityIdentifier("player.customization.dock.next")
                Toggle("Playback speed shortcut", isOn: binding(\.showsSpeedShortcut))
                Text("Compact adds Mute first, then the volume slider when there’s room. If the slider doesn’t fit, use Player Tools. Look for Next beside the title in Picture First or in Player Tools.")
                    .font(VPFont.caption)
                    .foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                #if os(visionOS)
                Toggle("Viewing in Player Tools", isOn: binding(\.showsEnvironmentShortcut))
                Toggle("Dim surroundings", isOn: binding(\.showsDimShortcut))
                Text("Viewing and Dim Surroundings are also under Picture & Viewing.")
                    .font(VPFont.caption)
                    .foregroundStyle(VPColor.textSecondary)
                #endif
            }
        }
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<PlayerControlPreferences, Value>) -> Binding<Value> {
        Binding(
            get: { preferences[keyPath: keyPath] },
            set: { value in
                var updated = preferences
                updated[keyPath: keyPath] = value
                guard updated != preferences else { return }
                presetChange = nil
                preferencesData = updated.encoded
            }
        )
    }

    private func editShortcut(_ edit: PlayerDockShortcutEdit) {
        guard let updated = edit.applying(to: preferences) else { return }
        presetChange = nil
        preferencesData = updated.encoded
    }

    private func applyPreset(_ preset: PlayerControlPreset) {
        guard let change = PlayerControlPresetChange(current: preferences, preset: preset) else { return }
        presetChange = change
        preferencesData = change.applied.encoded
    }

    private func undoPreset() {
        guard let previous = presetChange?.undo(ifCurrent: preferences) else { return }
        presetChange = nil
        preferencesData = previous.encoded
    }
}

struct PlayerTimelineClockSettings: View {
    @Binding var clock: PlayerControlPreferences.TimelineClock

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            Label("Right-hand clock", systemImage: "clock")
                .font(VPFont.bodyEmphasis)
                .accessibilityAddTraits(.isHeader)
            FlowLayout(spacing: VPSpace.tight, wrapsWideItems: true) {
                ForEach(PlayerControlPreferences.TimelineClock.allCases) { option in
                    Button {
                        clock = option
                    } label: {
                        HStack(spacing: VPSpace.tight) {
                            Image(systemName: clock == option ? "checkmark.circle.fill" : "circle")
                                .accessibilityHidden(true)
                            Text(option.title).fixedSize(horizontal: false, vertical: true)
                        }
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, VPSpace.normal)
                        .padding(.vertical, VPSpace.micro)
                        .frame(minHeight: VPSpace.minTapTarget)
                        .background {
                            VPNavSelectionBackground(isSelected: clock == option, shape: Capsule())
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .vpInteractive()
                    .accessibilityAddTraits(clock == option ? .isSelected : [])
                    .accessibilityIdentifier("player.customization.timeline.\(option.id)")
                }
            }
            Text("Elapsed time stays on the left. This setting also applies in VPStudio rooms, but not in Apple’s expanded player.")
                .font(VPFont.caption)
                .foregroundStyle(VPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct PlayerSkipIntervalSettings: View {
    @Binding var backward: Int
    @Binding var forward: Int
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            row("Rewind", symbol: "gobackward", id: "player.customization.skip.backward", seconds: $backward)
            row("Fast Forward", symbol: "goforward", id: "player.customization.skip.forward", seconds: $forward)
        }
    }

    private func row(_ title: String, symbol: String, id: String, seconds: Binding<Int>) -> some View {
        let heading = Label(title, systemImage: symbol)
            .font(VPFont.body)
            .foregroundStyle(VPColor.textPrimary)
            .accessibilityHidden(true)
        let intervals = PlayerControlPreferences.seekIntervals
        let stacked = VStack(alignment: .leading, spacing: VPSpace.tight) {
            heading
            FlowLayout(spacing: VPSpace.tight) {
                ForEach(intervals, id: \.self) { choice($0, title: title, id: id, seconds: seconds) }
            }
        }
        return ViewThatFits(in: .horizontal) {
            if textSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: VPSpace.tight) {
                    heading
                    Grid(alignment: .leading, horizontalSpacing: VPSpace.tight, verticalSpacing: VPSpace.tight) {
                        GridRow {
                            ForEach(intervals.prefix(2), id: \.self) { choice($0, title: title, id: id, seconds: seconds) }
                        }
                        GridRow {
                            ForEach(intervals.dropFirst(2), id: \.self) { choice($0, title: title, id: id, seconds: seconds) }
                        }
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
            } else {
                HStack(spacing: VPSpace.normal) {
                    heading.fixedSize()
                    Spacer(minLength: VPSpace.tight)
                    HStack(spacing: VPSpace.tight) {
                        ForEach(intervals, id: \.self) { choice($0, title: title, id: id, seconds: seconds) }
                    }
                    .fixedSize()
                }
            }
            stacked
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    private func choice(_ interval: Int, title: String, id: String, seconds: Binding<Int>) -> some View {
        let selected = seconds.wrappedValue == interval
        return Button {
            seconds.wrappedValue = interval
        } label: {
            Text("\(interval) s").fixedSize()
        }
        .buttonStyle(VPButtonStyle(kind: selected ? .selected : .secondary))
        .accessibilityLabel("\(title), \(interval) seconds")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityIdentifier("\(id).\(interval)")
    }
}

struct PlayerKeyboardCustomizationPanel: View {
    let configuration: PlayerKeyboardConfiguration
    let onSelect: (PlayerKeyboardConfiguration.Mode) -> Void

    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        VPCard(padding: VPSpace.normal) {
            VStack(alignment: .leading, spacing: VPSpace.normal) {
                VPSectionHeader(title: "Hardware keyboard", systemImage: "keyboard")
                    .accessibilityAddTraits(.isHeader)
                if textSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: VPSpace.tight) { choices() }
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: VPSpace.tight) { choices(fixedWidth: true) }
                        VStack(alignment: .leading, spacing: VPSpace.tight) { choices() }
                    }
                }
                Text(summary)
                    .font(VPFont.caption)
                    .foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var summary: String {
        switch configuration.mode {
        case .classic:
            "The arrow keys skip \(configuration.arrowSeekSeconds) seconds. J and L skip \(configuration.letterSeekSeconds) seconds."
        case .matchSkipButtons:
            "Left goes back \(configuration.arrowSeekSeconds) seconds; right goes forward \(configuration.forwardArrowSeekSeconds) seconds. J and L still skip \(configuration.letterSeekSeconds) seconds."
        case .off:
            "VPStudio won’t capture player shortcuts. Apple Theater and system shortcuts are unchanged."
        }
    }

    private func choices(fixedWidth: Bool = false) -> some View {
        ForEach(PlayerKeyboardConfiguration.Mode.allCases) { mode in
            let selected = mode == configuration.mode
            Button { onSelect(mode) } label: {
                HStack(spacing: VPSpace.snug) {
                    if selected { Image(systemName: "checkmark").accessibilityHidden(true) }
                    Text(mode.title).fixedSize(horizontal: fixedWidth, vertical: true)
                }
            }
            .buttonStyle(VPButtonStyle(kind: selected ? .selected : .secondary))
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("player.customization.keyboard.\(mode.rawValue)")
        }
    }
}

struct PlayerControlLayoutPanel: View {
    let preferences: PlayerControlPreferences
    let canUndo: Bool
    let onPreset: (PlayerControlPreset) -> Void
    let onUndo: () -> Void
    var previewContext: PlayerDockPreviewContext? = nil
    var onShortcut: ((PlayerDockShortcutEdit) -> Void)? = nil
    var showsLabels: Binding<Bool>? = nil
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var activePreset: PlayerControlPreset? { .matching(preferences) }

    var body: some View {
        VPCard(padding: VPSpace.normal) {
            VStack(alignment: .leading, spacing: VPSpace.normal) {
                VPSectionHeader(title: "Windowed player", systemImage: "play.rectangle")
                Text("Dock style: \(activePreset?.title ?? "Custom")")
                    .font(VPFont.caption.weight(.semibold))
                    .foregroundStyle(VPColor.textSecondary)
                    .accessibilityIdentifier("player.customization.preset.status")
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(spacing: VPSpace.tight) { presetButtons() }
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: VPSpace.tight) { presetButtons(tileWidth: 175) }
                        VStack(spacing: VPSpace.tight) { presetButtons() }
                    }
                }
                Text("Layout only. Your timing, shortcuts and keyboard settings stay.")
                    .font(VPFont.caption)
                    .foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                if canUndo {
                    Button("Undo preset change", systemImage: "arrow.uturn.backward", action: onUndo)
                        .buttonStyle(VPButtonStyle(kind: .secondary))
                        .accessibilityIdentifier("player.customization.preset.undo")
                }
                VStack(alignment: .leading, spacing: VPSpace.tight) {
                    Label("Layout preview", systemImage: "rectangle.dashed")
                        .font(VPFont.bodyEmphasis)
                        .accessibilityAddTraits(.isHeader)
                    Text(previewContext == nil ? "Series example · No video playing" : "This player window · Layout only")
                        .font(VPFont.caption)
                        .foregroundStyle(VPColor.textSecondary)
                    PlayerWindowDockPreview(preferences: preferences, context: previewContext)
                }
                if let showsLabels {
                    Toggle("Show dock button names", isOn: showsLabels)
                        .accessibilityIdentifier("player.customization.dock.labels")
                    if dynamicTypeSize.isAccessibilitySize {
                        Text("At this text size, the dock uses larger icons instead of small labels.")
                            .font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let onShortcut {
                    PlayerDockShortcutPicker(preferences: preferences, previewContext: previewContext, onSelect: onShortcut)
                }
            }
        }
    }

    private func presetButtons(tileWidth: CGFloat? = nil) -> some View {
        ForEach(PlayerControlPreset.allCases) { preset in
            let selected = activePreset == preset
            Button { onPreset(preset) } label: {
                presetContents(preset, selected: selected, isTile: tileWidth != nil)
                .padding(VPSpace.normal)
                .frame(maxWidth: .infinity, minHeight: tileWidth == nil ? VPSpace.minTapTarget : 105, alignment: .leading)
                .frame(width: tileWidth)
                .background(VPColor.accent.opacity(selected ? 0.14 : 0), in: RoundedRectangle(cornerRadius: VPRadius.control))
                .overlay {
                    RoundedRectangle(cornerRadius: VPRadius.control)
                        .strokeBorder(selected ? VPColor.accent.opacity(0.72) : VPColor.specularDim)
                        .allowsHitTesting(false)
                }
                .contentShape(RoundedRectangle(cornerRadius: VPRadius.control))
            }
            .buttonStyle(.plain)
            .glassSurface(.rest, cornerRadius: VPRadius.control)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("player.customization.preset.\(preset.rawValue)")
            #if os(visionOS)
            .hoverEffect(.highlight)
            #endif
        }
    }

    @ViewBuilder
    private func presetContents(_ preset: PlayerControlPreset, selected: Bool, isTile: Bool) -> some View {
        let title = VStack(alignment: .leading, spacing: VPSpace.micro) {
            Text(preset.title).font(VPFont.bodyEmphasis)
            Text(preset.detail)
                .font(VPFont.caption)
                .foregroundStyle(VPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        let icon = Image(systemName: preset.symbol).foregroundStyle(VPColor.accent).accessibilityHidden(true)
        let selection = Image(systemName: "checkmark.circle.fill").foregroundStyle(VPColor.accent)
            .opacity(selected ? 1 : 0).accessibilityHidden(true)
        if isTile {
            VStack(alignment: .leading, spacing: VPSpace.snug) {
                HStack { icon; Spacer(); selection }
                title
            }
        } else {
            HStack(alignment: .top, spacing: VPSpace.snug) {
                icon
                title
                Spacer(minLength: 0)
                selection
            }
        }
    }
}

struct PlayerDockShortcutPicker: View {
    let preferences: PlayerControlPreferences
    var previewContext: PlayerDockPreviewContext? = nil
    let onSelect: (PlayerDockShortcutEdit) -> Void
    @State private var arranging = false

    private var detail: String {
        if !preferences.inactiveDockPins.isEmpty {
            return preferences.dockShortcut == .off
                ? "Extra shortcuts are hidden. Your order is saved."
                : "Auto chooses what fits. Your order is saved."
        }
        return switch preferences.dockShortcut {
        case .automatic: "Auto uses spare room. Choose shortcuts in the order you want them."
        case .off: "Extra shortcuts are hidden. Subtitles, Player Tools and Expand stay on the dock."
        default: "Higher priorities stay on smaller docks. Tap a shortcut again to unpin."
        }
    }

    var body: some View {
        Group {
            if arranging && preferences.dockPins.count > 1 {
                PlayerDockOrder(preferences: preferences, context: previewContext,
                    onEdit: onSelect, onBack: { arranging = false })
            } else {
                VPDeferredSection { AnyView(self.choices) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .buttonStyle(.plain)
        .onChange(of: preferences.dockPins.count) { _, count in
            if count < 2 { arranging = false }
        }
    }

    private var choices: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    heading.fixedSize()
                    Spacer(minLength: VPSpace.tight)
                    HStack(spacing: VPSpace.tight) { modes }.fixedSize()
                }
                VStack(alignment: .leading, spacing: VPSpace.tight) {
                    heading
                    FlowLayout(spacing: VPSpace.tight, wrapsWideItems: true) { modes }
                }
            }
            Text(detail).font(VPFont.caption)
                .foregroundStyle(VPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if preferences.inactiveDockPins.isEmpty {
                pins
            } else {
                PlayerDockRestorePins(preferences: preferences, onEdit: onSelect)
            }
        }
    }

    @ViewBuilder private var pins: some View {
        #if os(visionOS)
        // Measure the unbroken labels, not the compressed grid. In a
        // narrow sheet move whole buttons onto the next line.
        ViewThatFits(in: .horizontal) {
            VStack(spacing: VPSpace.tight) {
                HStack(spacing: VPSpace.tight) {
                    option(.episodes); option(.chapters); option(.audio)
                }
                HStack(spacing: VPSpace.tight) {
                    option(.viewing); option(.versions); option(.picture)
                }
                HStack(spacing: VPSpace.tight) {
                    option(.window); option(.zoom); option(.jump)
                }
            }
            wrappingPins
        }
        #else
        wrappingPins
        #endif
    }

    private var heading: some View {
        Text("Dock shortcuts").font(VPFont.bodyEmphasis).accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private var modes: some View {
        if preferences.dockPins.count > 1 {
            Button { arranging = true } label: {
                Label("Arrange", systemImage: "arrow.up.arrow.down")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, VPSpace.normal)
                    .frame(minHeight: VPSpace.minTapTarget)
                    .foregroundStyle(VPColor.textPrimary)
                    .background(VPColor.glassTintRaised, in: Capsule())
                    .contentShape(Capsule())
            }
            .vpInteractive()
            .accessibilityHint("Change which shortcuts get space first.")
            .accessibilityIdentifier("player.customization.shortcut.arrange")
        }
        option(.automatic, flexible: false)
        option(.off, flexible: false)
    }

    private var wrappingPins: some View {
        FlowLayout(spacing: VPSpace.tight, wrapsWideItems: true) {
            ForEach(PlayerControlPreferences.DockShortcut.allCases.filter { $0 != .automatic && $0 != .off }) { choice in
                option(choice, flexible: false)
            }
        }
    }

    private func option(_ choice: PlayerControlPreferences.DockShortcut, flexible: Bool = true) -> some View {
        let priority = preferences.dockPins.firstIndex(of: choice).map { $0 + 1 }
        let selected = priority != nil || preferences.dockShortcut == choice
        let exclusive = choice == .automatic || choice == .off
        let edit = PlayerDockShortcutEdit(.select(choice), in: preferences)
        return Button { onSelect(edit) } label: {
            HStack(spacing: VPSpace.tight) {
                Image(systemName: choice.symbol).accessibilityHidden(true)
                #if os(visionOS)
                if choice == .viewing && flexible {
                    Text("Viewing").fixedSize()
                } else if choice == .viewing {
                    ViewThatFits(in: .horizontal) {
                        Text(choice.title).fixedSize()
                        Text("Viewing").fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    Text(choice.title).fixedSize(horizontal: flexible, vertical: true)
                }
                #else
                Text(choice.title).fixedSize(horizontal: false, vertical: true)
                #endif
                if !exclusive {
                    Image(systemName: priority.map { "\($0).circle.fill" } ?? "plus.circle")
                        .foregroundStyle(selected ? VPColor.textPrimary : VPColor.textSecondary)
                        .accessibilityHidden(true)
                }
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, VPSpace.normal)
            .padding(.vertical, VPSpace.micro)
            .frame(maxWidth: flexible ? .infinity : nil, minHeight: VPSpace.minTapTarget)
            .foregroundStyle(VPColor.textPrimary)
            // A pinned shortcut is the plum selection (J48), not a white fill.
            .background {
                if selected { VPNavSelectionBackground(isSelected: true, shape: Capsule()) }
                else { Capsule().fill(VPColor.glassTintRaised) }
            }
            .contentShape(Capsule())
        }
        .vpInteractive()
        .accessibilityLabel(choice.title)
        .accessibilityValue(priority.map { "Pinned, priority \($0)" } ?? "")
        .accessibilityHint(exclusive ? "Keeps your saved shortcut order." : selected ? "Unpin from the dock." : "Pin to the dock.")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("player.customization.shortcut.\(choice.id)")
    }
}

/// The movie window, not the settings sheet, owns the dock's available
/// space. Settings without an active movie uses a clearly labelled example.
struct PlayerDockPreviewContext {
    let size: CGSize
    let reservesEpisodeSpace: Bool
    let hasNextEpisode: Bool
    let nextEpisode: PlayerToolsNextEpisodePresentation?
    let mediaTitle: String?
    let episodeTitle: String?
    let pictureSignal: PlayerPictureSignal?
    let shortcuts: PlayerChromeLayoutPolicy.DockAvailability

    init?(size: CGSize, reservesEpisodeSpace: Bool, hasNextEpisode: Bool,
          nextEpisode: PlayerToolsNextEpisodePresentation? = nil,
          mediaTitle: String? = nil, episodeTitle: String? = nil,
          pictureSignal: PlayerPictureSignal? = nil,
          shortcuts: PlayerChromeLayoutPolicy.DockAvailability? = nil) {
        guard size.width.isFinite, size.width > 0, size.height.isFinite, size.height > 0 else { return nil }
        self.size = size
        self.reservesEpisodeSpace = reservesEpisodeSpace
        self.hasNextEpisode = hasNextEpisode || nextEpisode != nil
        self.nextEpisode = nextEpisode
        self.mediaTitle = mediaTitle
        self.episodeTitle = episodeTitle
        self.pictureSignal = pictureSignal
        if var shortcuts {
            // A live preview must also work before Picture has been pinned.
            shortcuts.pictureAvailable = pictureSignal != nil
            self.shortcuts = shortcuts
        } else {
            self.shortcuts = .init(episodes: reservesEpisodeSpace, audio: true, window: .auto,
                                   versionsAvailable: true, zoomAvailable: true, chaptersAvailable: true,
                                   timeJumpAvailable: true, pictureAvailable: true)
        }
    }

    func arrangement(for preferences: PlayerControlPreferences, usesAccessibilityText: Bool)
        -> (width: CGFloat, plan: PlayerChromeLayoutPolicy.DockPlan) {
        let reservesNext = reservesEpisodeSpace && preferences.prefersNextInDock
        let layout = PlayerChromeLayoutPolicy.presentationLayout(preferred: preferences.layout,
            container: size, usesAccessibilityText: usesAccessibilityText, reservesNext: reservesNext)
        let width = PlayerChromeLayoutPolicy.deckWidth(containerWidth: size.width, compactPreference: layout == .compact,
            reservesNext: reservesNext, preferences: preferences, usesAccessibilityText: usesAccessibilityText)
        return (width, PlayerChromeLayoutPolicy.dockPlan(width: width, hasEpisodes: reservesEpisodeSpace,
            preferences: preferences, presentationLayout: layout, shortcuts: shortcuts,
            usesAccessibilityText: usesAccessibilityText))
    }

    func overflow(for plan: PlayerChromeLayoutPolicy.DockPlan, preferences: PlayerControlPreferences) -> [String] {
        var tools: [String] = []
        if !plan.showsInlineVolume { tools.append(plan.volume == .mute ? "Volume slider" : "Volume") }
        if preferences.showsSpeedShortcut && !plan.showsSpeedInRow { tools.append("Speed") }
        if hasNextEpisode && !plan.showsNextInRow { tools.append(nextEpisode?.title ?? "Play Next") }
        return tools
    }

    func shortcutNotice(for plan: PlayerChromeLayoutPolicy.DockPlan, preferences: PlayerControlPreferences) -> String? {
        let hidden = preferences.dockPins.filter { !plan.shortcuts.contains($0) }
        guard !hidden.isEmpty else { return nil }
        let unavailable = hidden.filter { !shortcuts.offers($0) }.map(\.title)
        let overflow = hidden.filter(shortcuts.offers).map(\.title)
        var messages: [String] = []
        if !unavailable.isEmpty { messages.append("Not available here: \(unavailable.joined(separator: ", ")).") }
        if !overflow.isEmpty { messages.append("No room on this dock: \(overflow.joined(separator: ", ")).") }
        return messages.joined(separator: " ")
    }
}

/// A noninteractive example built with the same dock and timeline layout as
/// playback. It doesn't own a player, stream, or playback state.
struct PlayerWindowDockPreview: View {
    let preferences: PlayerControlPreferences
    var context: PlayerDockPreviewContext? = nil
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var titleInDock: Bool {
        PlayerChromeLayoutPolicy.titleUsesDetachedDock(preferred: preferences.prefersTitleInDock,
            dock: PlayerChromeLayoutPolicy.dockPresentation(position: preferences.position, showsDock: true))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.snug) {
            layoutSample
            if let context {
                let plan = context.arrangement(for: preferences, usesAccessibilityText: dynamicTypeSize.isAccessibilitySize).plan
                let tools = context.overflow(for: plan, preferences: preferences)
                if plan.layout != preferences.layout {
                    Text("This window uses Compact because it’s short.")
                        .font(VPFont.caption)
                        .foregroundStyle(VPColor.textSecondary)
                }
                if !tools.isEmpty {
                    Text("In Player Tools: \(tools.joined(separator: ", "))")
                        .font(VPFont.caption)
                        .foregroundStyle(VPColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let notice = context.shortcutNotice(for: plan, preferences: preferences) {
                    Text(notice).font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var layoutSample: some View {
        GeometryReader { geometry in
            let sample = context ?? PlayerDockPreviewContext(
                size: CGSize(width: max(880, geometry.size.width), height: 560), reservesEpisodeSpace: true, hasNextEpisode: true)
            if let sample, geometry.size.width > 0 {
                let scale = min(1, geometry.size.width / sample.size.width)
                canvas(sample: sample)
                    .frame(width: sample.size.width, height: geometry.size.height / scale)
                    .scaleEffect(scale, anchor: .topLeading)
                    .frame(width: sample.size.width * scale, height: geometry.size.height, alignment: .topLeading)
                    .frame(width: geometry.size.width, alignment: .top)
            }
        }
        .frame(height: dynamicTypeSize.isAccessibilitySize ? (titleInDock ? 384 : 336) : 264)
        .environment(\.colorScheme, .dark)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Windowed player layout preview")
        .accessibilityValue(accessibilitySummary)
    }

    private var accessibilitySummary: String {
        let plan = context?.arrangement(for: preferences, usesAccessibilityText: dynamicTypeSize.isAccessibilitySize).plan
        let layout = plan?.layout ?? preferences.layout
        let title = titleInDock ? "title below the picture" : "title on the picture"
        let extras = plan?.shortcuts.map(\.title).joined(separator: ", ")
            ?? (preferences.dockPins.isEmpty ? preferences.dockShortcut.title : preferences.dockPins.map(\.title).joined(separator: ", "))
        var summary = "\(layout.title), \(preferences.position.title), \(title), rewind \(preferences.skipBackwardSeconds) seconds, fast forward \(preferences.skipForwardSeconds) seconds. Right-hand clock: \(preferences.timelineClock.title)."
        if let plan {
            switch plan.volume {
            case .tools: summary += " Volume in Player Tools."
            case .mute: summary += " Mute in the dock. Volume slider in Player Tools."
            case .slider: summary += " Mute and volume slider in the dock."
            }
        }
        return extras.isEmpty ? summary : summary + " Dock shortcuts: \(extras)."
    }

    @ViewBuilder
    private func canvas(sample: PlayerDockPreviewContext) -> some View {
        let arrangement = sample.arrangement(for: preferences, usesAccessibilityText: dynamicTypeSize.isAccessibilitySize)
        let plan = arrangement.plan
        let shape = RoundedRectangle(cornerRadius: VPRadius.card)
        let title = AnyView(previewHeader(sample: sample, width: arrangement.width, plan: plan))
        let picture = LinearGradient(colors: [Color(red: 0.10, green: 0.24, blue: 0.29), VPColor.contentPlane, VPColor.void],
            startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay(alignment: .topLeading) {
                if !titleInDock {
                    PlayerPictureTitlePlate(metadata: title)
                        .padding(VPSpace.tight)
                }
            }
        let dock = PlayerTransportDeck(plan: plan, timeline: AnyView(timeline),
            leading: plan.volume == .tools ? nil : AnyView(volume(plan.volume)),
            transport: AnyView(transport(plan, sample: sample)),
            toolbar: AnyView(toolbar(plan)), shortcuts: shortcutIcons(plan, sample: sample),
            floatsAgainstEnvironment: preferences.position == .belowPicture, nowPlaying: titleInDock ? title : nil,
            showsLabels: preferences.prefersDockLabels)
            .frame(maxWidth: arrangement.width)
        if preferences.position == .belowPicture {
            VStack(spacing: PlayerChromeLayoutPolicy.detachedDockGap) {
                picture.clipShape(shape).overlay { shape.strokeBorder(.white.opacity(0.12)) }
                dock
            }
        } else {
            ZStack(alignment: .bottom) {
                picture
                dock.padding(.bottom, preferences.position.bottomPadding)
            }
            .clipShape(shape)
            .overlay { shape.strokeBorder(.white.opacity(0.12)) }
        }
    }

    @ViewBuilder
    private func previewHeader(sample: PlayerDockPreviewContext, width: CGFloat,
                               plan: PlayerChromeLayoutPolicy.DockPlan) -> some View {
        let showsGuide = sample.shortcuts.episodes && !plan.showsGuide
        let large = dynamicTypeSize.isAccessibilitySize
        if titleInDock {
            let nextInTitle = sample.hasNextEpisode && plan.fitsNextInTitle(width: width,
                prefersNext: preferences.prefersNextInDock, accessibility: large)
            HStack(spacing: 12) {
                previewTitle(sample: sample)
                if showsGuide {
                    PlayerEpisodeGuideLabel(showsLabel: PlayerEpisodeGuideLabel.showsText(detached: true,
                        besideNext: nextInTitle, accessibility: large)).fixedSize()
                }
                if nextInTitle {
                    PlayerDockNextLabel(presentation: sample.nextEpisode, showsLabels: preferences.prefersDockLabels)
                }
                #if os(visionOS)
                if !plan.showsPicture, let signal = sample.pictureSignal,
                   PlayerDockPictureLabel.fits(width: width, accessibility: large) {
                    Spacer(minLength: 0)
                    PlayerDockPictureLabel(signal: signal, showsTechnicalInfo: preferences.showsTechnicalInfo,
                        compact: PlayerDockPictureLabel.usesCompactLabel(width: width, accessibility: large,
                            besideGuide: showsGuide, besideNext: nextInTitle))
                }
                #endif
            }
        } else {
            previewTitle(sample: sample)
        }
    }

    private func previewTitle(sample: PlayerDockPreviewContext) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(sample.mediaTitle ?? (sample.reservesEpisodeSpace ? "Series title" : "Movie title"))
                .font(.title2.weight(.semibold))
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
            if let episode = sample.episodeTitle ?? (sample.mediaTitle == nil && sample.reservesEpisodeSpace ? "S2 · E4" : nil) {
                Text(episode)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white.opacity(0.86))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
            }
        }
        .foregroundStyle(.white)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var timeline: some View {
        PlayerTimelineStrip(readout: .init(displayTime: 752, duration: 2_280, clock: preferences.timelineClock)) {
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(PlayerCinematicVisualPolicy.progressTrackOpacity))
                        .frame(height: PlayerViewPolicy.progressBarHeight(isScrubbing: false))
                    Capsule().fill(.white)
                        .frame(width: geometry.size.width * 752 / 2_280, height: PlayerViewPolicy.progressBarHeight(isScrubbing: false))
                }
                .frame(maxHeight: .infinity)
            }
            .frame(height: PlayerCinematicChromePolicy.progressHitHeight)
        }
    }

    private func transport(_ plan: PlayerChromeLayoutPolicy.DockPlan, sample: PlayerDockPreviewContext) -> some View {
        HStack(spacing: PlayerChromeLayoutPolicy.transportButtonSpacing) {
            transportGlyph(preferences.backSymbol)
            Image(systemName: "play.fill")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(VPColor.void)
                .frame(width: 52 * plan.layout.buttonScale, height: 52 * plan.layout.buttonScale)
                .background(.white, in: Circle())
                .frame(width: VPSpace.minTapTarget, height: VPSpace.minTapTarget)
            transportGlyph(preferences.forwardSymbol)
            if plan.showsNextInRow && sample.hasNextEpisode {
                PlayerDockNextLabel(presentation: sample.nextEpisode, showsLabels: preferences.prefersDockLabels)
            }
        }
    }

    private func shortcutIcons(_ plan: PlayerChromeLayoutPolicy.DockPlan,
                               sample: PlayerDockPreviewContext) -> AnyView? {
        guard !plan.shortcuts.isEmpty else { return nil }
        let availability = sample.shortcuts
        return AnyView(HStack(spacing: 0) {
            ForEach(plan.shortcuts) { pin in
                #if os(visionOS)
                if pin == .picture, let signal = sample.pictureSignal {
                    PlayerDockPicturePinLabel(signal: signal)
                } else {
                    previewShortcut(pin, availability: availability)
                }
                #else
                previewShortcut(pin, availability: availability)
                #endif
            }
        })
    }

    private func previewShortcut(_ pin: PlayerControlPreferences.DockShortcut,
                                 availability: PlayerChromeLayoutPolicy.DockAvailability) -> some View {
        PlayerDockToolFace(symbol: pin == .window ? availability.windowSymbol : pin.symbol,
                           title: pin == .window ? availability.windowAction : pin.title)
    }

    private func toolbar(_ plan: PlayerChromeLayoutPolicy.DockPlan) -> some View {
        HStack(spacing: 0) {
            PlayerDockToolFace(symbol: "captions.bubble", title: "Subtitles")
            if plan.showsSpeedInRow {
                PlayerDockToolFace(symbol: "speedometer", title: "Speed", rate: 1)
            }
            PlayerDockToolFace(symbol: "ellipsis", title: "Player Tools")
            PlayerDockToolFace(symbol: "arrow.up.left.and.arrow.down.right", title: "Expand", prominent: true)
        }
        .foregroundStyle(.white)
    }

    private func volume(_ placement: PlayerChromeLayoutPolicy.DockVolume) -> some View {
        HStack(spacing: PlayerChromeLayoutPolicy.volumeSpacing) {
            PlayerDockToolFace(symbol: "speaker.wave.2", title: "Mute")
            if placement == .slider {
                Capsule().fill(.white.opacity(0.28))
                    .frame(width: PlayerChromeLayoutPolicy.volumeSliderWidth, height: 4)
                    .overlay(alignment: .leading) {
                        Capsule().fill(.white).frame(width: PlayerChromeLayoutPolicy.volumeSliderWidth * 0.6)
                    }
            }
        }
    }

    private func transportGlyph(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 44, height: 44)
            .background(.white.opacity(0.12), in: Circle())
            .frame(width: VPSpace.minTapTarget, height: VPSpace.minTapTarget)
    }
}
