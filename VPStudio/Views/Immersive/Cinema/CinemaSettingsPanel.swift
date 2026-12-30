#if os(visionOS)
import SwiftUI

// MARK: - CinemaSettingsPanel

/// A visionOS settings panel for configuring the cinema environment.
/// Can be used inside or outside an immersive space.
public struct CinemaSettingsPanel: View {
    @Bindable public var settings: CinemaSettings
    @VPConfirmation private var isConfirmingRestore = false

    #if DEBUG && targetEnvironment(simulator)
    var observeRestoreConfirmation: ((Binding<Bool>) -> Void)?
    #endif
    @State private var seatChange: CinemaSettings.SeatingChange?

    public init(settings: CinemaSettings) {
        self.settings = settings
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: VPSpace.roomy) {
                Text("These changes apply immediately and are saved. They affect VPStudio Cinema, not Apple Environments.")
                    .font(VPFont.body)
                    .foregroundStyle(VPColor.textSecondary)
                CinemaSeatPresetSection(
                    selected: AsterSeat(settings.activeSeatingPreset).preset,
                    canUndo: canUndoSeat,
                    onSelect: selectPreset,
                    onUndo: undoSeatChange
                )
                CinemaLightPanel(settings: settings)
                environmentSection
                actionsSection
            }
            .padding(VPSpace.roomy)
        }
        .frame(idealWidth: 540, maxWidth: 640)
        .glassBackgroundEffect()
        .onChange(of: settings.seatingGeometry) { _, geometry in
            if geometry != seatChange?.applied { seatChange = nil }
        }
        .vpConfirmationReplay($isConfirmingRestore)
        .alert("Restore Cinema defaults?", isPresented: $isConfirmingRestore.presentation) {
            Button("Restore Defaults", action: restoreDefaults)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Resets the seat, lighting and immersion. It won’t change the movie or its picture ratio.")
        }
        #if DEBUG && targetEnvironment(simulator)
        .task {
            observeRestoreConfirmation?($isConfirmingRestore.presentation)
            await runQALayoutJourney()
        }
        #endif
    }

    // MARK: - 1. Preset Picker

    private var canUndoSeat: Bool {
        seatChange?.applied == settings.seatingGeometry
    }

    private func selectPreset(_ preset: CinemaPreset) {
        if let change = settings.chooseSeat(preset) { seatChange = change }
    }

    private func undoSeatChange() {
        guard let seatChange else { return }
        self.seatChange = nil
        settings.undoSeat(seatChange)
    }

    // MARK: - 2. Environment

    private var environmentSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Room & Surroundings")
                .font(VPFont.sectionHeader)
                .accessibilityAddTraits(.isHeader)

            roomSlider("Room darkness", value: $settings.environmentDarkness)
            roomSlider("Ambient light", value: $settings.ambientLighting)

            Picker("Immersion Style", selection: $settings.immersionStyleRaw) {
                ForEach(CinemaImmersionStyle.allCases, id: \.self) { style in
                    Text(style.rawValue.capitalized)
                        .tag(style.rawValue)
                }
            }
            .pickerStyle(.menu)

            Toggle("Use Surroundings Effect", isOn: $settings.useSurroundingsEffect)
        }
    }

    private func roomSlider(_ title: String, value: Binding<Double>) -> some View {
        let level = value.wrappedValue.formatted(.percent.precision(.fractionLength(0)))
        return VStack(spacing: 0) {
            HStack {
                Text(title).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Text(level).monospacedDigit().fixedSize()
            }
            .font(.callout.weight(.medium))
            .accessibilityHidden(true)
            Slider(value: value, in: 0...1)
                .accessibilityLabel(title)
                .accessibilityValue(level)
        }
    }

    // MARK: - 3. Actions

    private var actionsSection: some View {
        Button {
            isConfirmingRestore = true
        } label: {
            Label("Restore Cinema Defaults", systemImage: "arrow.counterclockwise")
        }
        .buttonStyle(VPButtonStyle(kind: .secondary))
        .accessibilityIdentifier("player.cinema.restore")
    }

    private func restoreDefaults() {
        seatChange = nil
        settings.restoreViewingDefaults()
    }

    #if DEBUG && targetEnvironment(simulator)
    private func runQALayoutJourney() async {
        guard FunctionalSimulatorQA.isEnabled,
              ProcessInfo.processInfo.environment["VPSTUDIO_QA_CINEMA_SETTINGS_JOURNEY"] == "1" else { return }
        func report(_ step: String) {
            let seat = AsterSeat(settings.activeSeatingPreset)
            PlaybackTrace.emit("QA cinema settings step=\(step) preset=\(seat.preset.rawValue) row=\(seat.row + 1) depth=\(seat.distance)")
        }
        report("opened")
        do {
            try await Task.sleep(for: .seconds(5))
            selectPreset(.frontRow)
            report("front")
            try await Task.sleep(for: .seconds(5))
            undoSeatChange()
            report("undo")
            try await Task.sleep(for: .seconds(5))
            isConfirmingRestore = true
            report("confirmation")
            try await Task.sleep(for: .seconds(5))
            restoreDefaults()
            isConfirmingRestore = false
            report("restored")
            try await Task.sleep(for: .seconds(5))
            selectPreset(.backRow)
            report("back")
        } catch {
            return
        }
    }
    #endif
}

struct CinemaLightsButton: View {
    let mode: CinemaLightMode
    let lowered: Bool
    var partiallyRaised = false
    let action: () -> Void

    var body: some View {
        let diameter = ImmersiveControlsPolicy.controlButtonDiameter
        Button(action: action) {
            Image(systemName: partiallyRaised ? "sun.horizon.fill" : (lowered ? "lightbulb" : "lightbulb.fill"))
                .font(.callout)
                .foregroundStyle(partiallyRaised ? Color.orange : (lowered ? .white : .yellow))
                .frame(width: diameter, height: diameter)
                .background(.white.opacity(0.08), in: VPPillShape())
                .contentShape(VPPillShape())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .help("House Lights")
        .accessibilityLabel("House Lights")
        .accessibilityValue("\(mode.title), \(partiallyRaised ? "partially raised" : (lowered ? "dimmed" : "up"))")
        .accessibilityHint("Change the cinema lights without leaving the movie.")
        .accessibilityIdentifier("player.immersive.houseLights")
    }
}

/// Shared by Settings and the in-room deck. A retiring deck must not apply a
/// late slider change to the next movie's saved preferences.
struct CinemaLightPanel: View {
    let settings: CinemaSettings
    var canEdit: () -> Bool = { true }
    var onBack: (() -> Void)?
    @Environment(\.accessibilityDimFlashingLights) private var dimFlashingLights

    func select(_ mode: CinemaLightMode) {
        guard canEdit(), mode != settings.lightMode else { return }
        settings.lightMode = mode
    }

    var amount: Binding<Double> {
        Binding(get: { settings.dimAmount }, set: { value in
            guard canEdit(), settings.lightMode != .raised else { return }
            settings.setDimAmount(value)
        })
    }

    func reflections(dimFlashingLights: Bool) -> Binding<Bool> {
        Binding(get: { settings.movieReflections && !dimFlashingLights }, set: { enabled in
            guard canEdit(), !dimFlashingLights, settings.movieReflections != enabled else { return }
            settings.movieReflections = enabled
        })
    }

    var body: some View {
        if let onBack {
            // In the room: a page of the control panel, like every other.
            RoomPanelPage(title: "House Lights", backLabel: "Back to playback controls", onBack: onBack) { EmptyView() } content: {
                controls
            } footer: { EmptyView() }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(alignment: .leading, spacing: VPSpace.snug) {
                Text("House Lights")
                    .font(VPFont.sectionHeader)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .reportsCinemaLightLayoutFrame("title")
                controls
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private var controls: some View {
        CinemaLightControls(mode: settings.lightMode, amount: amount, select: select)
        reflectionChoice
    }

    private var reflectionChoice: some View {
        let choice = reflections(dimFlashingLights: dimFlashingLights)
        let enabled = choice.wrappedValue
        let detail = dimFlashingLights ? "Off with Dim Flashing Lights" : "Cast screen light onto the seats, walls and floor."
        let shape = RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous)
        return Button { choice.wrappedValue.toggle() } label: {
            HStack(spacing: VPSpace.snug) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Movie reflections").font(.callout.weight(.medium))
                    Text(detail).font(.footnote).foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Text(enabled ? "On" : "Off")
                    .font(.callout.weight(.semibold))
                    .fixedSize()
                    .foregroundStyle(enabled ? Color.black : .primary)
                    .padding(.horizontal, 14).padding(.vertical, 6)
                    .background(enabled ? Color.white : Color.primary.opacity(0.1), in: VPPillShape())
            }
            .padding(VPSpace.snug)
            .frame(minHeight: VPSpace.minTapTarget)
            .background(Color.primary.opacity(0.08), in: shape)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .disabled(dimFlashingLights)
        .accessibilityLabel("Movie reflections")
        .accessibilityValue(enabled ? "On" : "Off")
        .accessibilityHint(Text(detail))
        .accessibilityIdentifier("cinema.movieReflections")
    }
}

/// The preview supplies draft bindings. The room and Settings use live ones.
struct CinemaLightControls: View {
    let mode: CinemaLightMode
    let amount: Binding<Double>
    let select: (CinemaLightMode) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.snug) {
            if typeSize.isAccessibilitySize {
                // One column, as the room's seat grid uses at these sizes.
                // The ViewThatFits below, given an empty first choice here,
                // drew the options on top of each other in the room.
                LazyVGrid(columns: [GridItem(.flexible())], spacing: VPSpace.tight) {
                    ForEach(CinemaLightMode.allCases, id: \.self) { choice($0) }
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: VPSpace.tight) {
                        ForEach(CinemaLightMode.allCases, id: \.self) { choice($0, singleLine: true) }
                    }
                    VStack(spacing: VPSpace.tight) {
                        HStack(spacing: VPSpace.tight) {
                            choice(.automatic)
                            choice(.softPause)
                        }
                        HStack(spacing: VPSpace.tight) {
                            choice(.dimmed)
                            choice(.raised)
                        }
                    }
                }
                // The chosen row takes its own height whatever height it is
                // offered: a hosted panel placed the one-row choice 0 pt tall.
                .fixedSize(horizontal: false, vertical: true)
            }
            Text(mode.description)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            CinemaDimmer(value: amount)
                .disabled(mode == .raised)
                .opacity(mode == .raised ? 0.5 : 1)
        }
    }

    private func choice(_ mode: CinemaLightMode, singleLine: Bool = false) -> some View {
        let selected = self.mode == mode
        let symbol = switch mode {
        case .automatic: "circle.lefthalf.filled"
        case .softPause: "sun.horizon"
        case .dimmed: "moon.fill"
        case .raised: "sun.max.fill"
        }
        let shape = RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous)
        return Button { select(mode) } label: {
            HStack(spacing: 6) {
                Image(systemName: selected ? "checkmark" : symbol)
                    .accessibilityHidden(true)
                Text(mode.title)
                    .fixedSize(horizontal: singleLine, vertical: true)
                    .multilineTextAlignment(.center)
            }
            .font(.callout.weight(.semibold))
            .foregroundStyle(.primary)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget)
            // The chosen mode is the plum selection (J48), not a white fill.
            .background {
                if selected { VPNavSelectionBackground(isSelected: true, shape: shape) }
                else { shape.fill(Color.primary.opacity(0.10)) }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(mode.description)
        .accessibilityIdentifier("cinema.lights.\(mode.rawValue)")
        .reportsCinemaLightLayoutFrame(mode.rawValue)
    }
}

#if DEBUG
/// Where the House Lights title and options are laid out, for layout tests.
/// Nothing reads it in the app; accessibility frames can't be trusted for
/// this (a hosted ViewThatFits reported squeezed heights for working rows).
struct CinemaLightLayoutFramesKey: PreferenceKey {
    static let defaultValue: [CinemaLightLayoutFrame] = []
    static func reduce(value: inout [CinemaLightLayoutFrame], nextValue: () -> [CinemaLightLayoutFrame]) {
        value.append(contentsOf: nextValue())
    }
}

struct CinemaLightLayoutFrame {
    let id: String
    let bounds: Anchor<CGRect>
}
#endif

extension View {
    /// DEBUG only: reports this view's laid-out bounds under `id`.
    @ViewBuilder
    func reportsCinemaLightLayoutFrame(_ id: String) -> some View {
        #if DEBUG
        anchorPreference(key: CinemaLightLayoutFramesKey.self, value: .bounds) { [CinemaLightLayoutFrame(id: id, bounds: $0)] }
        #else
        self
        #endif
    }
}

/// Each mark represents one reachable setting. The whole rail accepts
/// indirect input; only the two end buttons require a precise one-step edit.
struct CinemaDimmer: View {
    @Binding var value: Double
    @Environment(\.layoutDirection) private var direction
    private static let steps = 2...20
    private var step: Int { Int((AsterLighting.dimAmount(value) * 20).rounded()) }

    func nudge(_ delta: Int) {
        let next = min(Self.steps.upperBound, max(Self.steps.lowerBound, step + delta))
        value = Double(next) / 20
    }

    func choose(x: CGFloat, width: CGFloat, mirrored: Bool) {
        guard x.isFinite, width.isFinite, width > 0 else { return }
        let fraction = min(1, max(0, x / width))
        let location = (mirrored ? 1 - fraction : fraction) * CGFloat(Self.steps.count)
        let mark = min(Self.steps.upperBound, Self.steps.lowerBound + Int(location))
        value = Double(mark) / 20
    }

    var body: some View {
        let level = value.formatted(.percent.precision(.fractionLength(0)))
        VStack(spacing: VPSpace.tight) {
            HStack {
                Text("Dim amount").fixedSize(horizontal: false, vertical: true)
                Spacer()
                Text(level).monospacedDigit().fixedSize()
            }
            .font(.callout.weight(.medium))
            .accessibilityHidden(true)
            HStack(spacing: VPSpace.snug) {
                stepButton(-1)
                GeometryReader { proxy in
                    let width = proxy.size.width
                    HStack(spacing: 0) {
                        ForEach(Self.steps, id: \.self) { mark in
                            Capsule()
                                .fill(mark <= step ? Color.primary : Color.primary.opacity(0.2))
                                .frame(height: mark == step ? 26 : 12)
                                .padding(.horizontal, 1.5)
                        }
                    }
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .hoverEffect(.highlight)
                    .onTapGesture(coordinateSpace: .local) { point in
                        choose(x: point.x, width: width, mirrored: direction == .rightToLeft)
                    }
                    .simultaneousGesture(DragGesture(minimumDistance: 8).onChanged { drag in
                        guard abs(drag.translation.width) > abs(drag.translation.height) else { return }
                        choose(x: drag.location.x, width: width, mirrored: direction == .rightToLeft)
                    })
                }
                .frame(height: VPSpace.minTapTarget)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Dim amount")
                .accessibilityValue(level)
                .accessibilityAdjustableAction { change in
                    switch change {
                    case .increment: nudge(1)
                    case .decrement: nudge(-1)
                    @unknown default: break
                    }
                }
                stepButton(1)
            }
        }
    }

    private func stepButton(_ delta: Int) -> some View {
        Button { nudge(delta) } label: {
            Image(systemName: delta < 0 ? "minus" : "plus")
                .font(.callout.weight(.semibold))
                .frame(width: VPSpace.minTapTarget, height: VPSpace.minTapTarget)
                .background(Color.primary.opacity(0.10), in: VPPillShape())
                .contentShape(VPPillShape())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .disabled(!Self.steps.contains(step + delta))
        .accessibilityLabel(delta < 0 ? "Dim less" : "Dim more")
        .accessibilityHint("Changes the dim amount by five percentage points.")
    }
}

struct CinemaSeatPresetSection: View {
    let selected: CinemaPreset
    let canUndo: Bool
    let onSelect: (CinemaPreset) -> Void
    let onUndo: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.cinemaSeatPreview) private var preview

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.snug) {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: VPSpace.tight))
                : AnyLayout(HStackLayout(spacing: VPSpace.roomy))
            layout {
                VStack(alignment: .leading, spacing: VPSpace.tight) {
                    Text("Choose a Seat")
                        .font(VPFont.sectionHeader)
                        .accessibilityAddTraits(.isHeader)
                    Text(preview.explanation)
                        .font(VPFont.caption)
                        .foregroundStyle(VPColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                seatMap
            }
            LazyVGrid(
                columns: typeSize.isAccessibilitySize
                    ? [GridItem(.flexible())]
                    : [GridItem(.adaptive(minimum: 200), spacing: VPSpace.snug)],
                spacing: VPSpace.snug
            ) {
                ForEach(CinemaPreset.selectablePresets) { preset in
                    CinemaSeatCard(preset: preset, isSelected: preset == selected, onSelect: onSelect)
                }
            }
            if canUndo {
                Button("Undo Seat Change", systemImage: "arrow.uturn.backward", action: onUndo)
                    .buttonStyle(VPButtonStyle(kind: .secondary))
                    .accessibilityHint("Restores the previous seat without changing your lighting.")
                    .accessibilityIdentifier("player.cinema.seat.undo")
            }
        }
    }

    private var seatMap: some View {
        let row = AsterSeat(selected).row
        return VStack(spacing: 5) {
            Capsule().fill(VPColor.textPrimary).frame(width: 128, height: 3)
                .padding(.bottom, 6)
            ForEach(0..<AsterSeat.rowCount, id: \.self) { index in
                HStack(spacing: 5) {
                    ForEach(0..<AsterSeat.seatsPerRow, id: \.self) { column in
                        let chosen = index == row && column == AsterSeat.seatsPerRow / 2
                        RoundedRectangle(cornerRadius: 3)
                            .fill(chosen ? VPColor.textPrimary : VPColor.textSecondary.opacity(index == row ? 0.7 : 0.25))
                            .frame(width: 13, height: 9)
                            .scaleEffect(chosen ? 1.3 : 1)
                    }
                }
            }
        }
        .padding(.vertical, VPSpace.tight)
        .accessibilityHidden(true)
    }
}

struct CinemaSeatCard: View {
    let preset: CinemaPreset
    let isSelected: Bool
    var compact = false
    let onSelect: (CinemaPreset) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.cinemaSeatPreview) private var preview

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: VPRadius.control)
        let seat = AsterSeat(preset)
        let horizontal = compact || typeSize.isAccessibilitySize
        let layout = horizontal ? AnyLayout(HStackLayout(spacing: 0))
            : AnyLayout(VStackLayout(spacing: 0))
        Button {
            onSelect(preset)
        } label: {
            layout {
                if horizontal {
                    CinemaSeatView(seat: seat)
                        .frame(width: typeSize.isAccessibilitySize ? 104 : 84)
                        .clipShape(RoundedRectangle(cornerRadius: VPRadius.tag, style: .continuous))
                        .padding(.leading, 8)
                } else {
                    CinemaSeatView(seat: seat)
                }
                VStack(alignment: .leading, spacing: VPSpace.tight) {
                    HStack(spacing: VPSpace.tight) {
                        Text(preset.seatingTitle)
                            .font(VPFont.bodyEmphasis)
                            .foregroundStyle(VPColor.textPrimary)
                        if isSelected {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(VPColor.textPrimary)
                                .accessibilityHidden(true)
                        }
                    }
                    Text(AsterSeat(preset).detail)
                        .font(VPFont.caption)
                        .foregroundStyle(VPColor.textSecondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(compact ? 8 : VPSpace.snug)
            }
            .frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget, alignment: .leading)
            .background(isSelected ? VPColor.glassTintRaised : VPColor.contentPlane)
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(VPColor.textPrimary.opacity(isSelected ? 0.86 : 0.12), lineWidth: isSelected ? 2 : 1)
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel("\(preset.seatingTitle), \(seat.detail)")
        .accessibilityValue(preview.angleDescription(from: seat))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("player.cinema.preset.\(preset.rawValue)")
    }
}
#endif
