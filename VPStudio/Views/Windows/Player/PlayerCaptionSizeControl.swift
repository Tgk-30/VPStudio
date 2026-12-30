import SwiftUI

enum PlayerCaptionSizePolicy {
    static let step: Double = 0.05
    static let range: ClosedRange<Double> = 0.5...2
    static let presets: [Double] = [12, 18, 24, 30, 36, 48]

    static func scale(for fontSize: Double) -> Double {
        SubtitleSettingsPolicy.clampedFontSize(fontSize) / SubtitleSettingsPolicy.defaultFontSize
    }

    static func fontSize(for scale: Double) -> Double {
        guard scale.isFinite else { return SubtitleSettingsPolicy.defaultFontSize }
        let bounded = max(range.lowerBound, min(range.upperBound, scale))
        return bounded * SubtitleSettingsPolicy.defaultFontSize
    }

    static func adjusted(_ fontSize: Double, by steps: Int) -> Double {
        self.fontSize(for: scale(for: fontSize) + Double(steps) * step)
    }

    static func immersiveFontSize(fontSize: Double, base: Double) -> Double {
        base * scale(for: fontSize)
    }

    static func label(_ fontSize: Double) -> String { "\(Int((scale(for: fontSize) * 100).rounded()))%" }
}

struct CaptionChoiceStyle: ButtonStyle {
    /// Where the chosen mark sits. `leading` is beside the label. `corner` is in the choice's
    /// top trailing corner, for a row of short presets: the chosen one keeps the others' width
    /// and its label stays where it was (beside the label the tick made the chosen size preset
    /// wider than 60 pt, and six no longer fitted the window editor's 392 pt: run 86).
    enum Tick { case leading, corner }

    var selected = false
    var isTab = false
    var tick = Tick.leading
    @Environment(\.isEnabled) private var isEnabled

    init(selected: Bool = false, isTab: Bool = false, tick: Tick = .leading) {
        self.selected = selected
        self.isTab = isTab
        self.tick = tick
    }

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous)
        HStack(spacing: 6) {
            if selected, tick == .leading { PlayerChosenTick() }
            configuration.label
        }
            .font(.callout.weight(.semibold))
            .foregroundStyle(Color.primary)
            .frame(minWidth: VPSpace.minTapTarget, maxWidth: .infinity, minHeight: VPSpace.minTapTarget)
            .overlay(alignment: .topTrailing) {
                // One view whatever the state (see TabBadgeMarker: a condition directly in an
                // overlay is aligned by its bounds).
                Image(systemName: "checkmark")
                    .font(.caption2.weight(.heavy))
                    .foregroundStyle(.white)
                    .padding(.top, 7).padding(.trailing, 8)
                    .opacity(selected && tick == .corner ? 1 : 0)
                    .accessibilityHidden(true)
            }
            // The chosen size is the plum selection (J48), not a white fill.
            .background {
                if selected { VPNavSelectionBackground(isSelected: true, shape: shape) }
                else { shape.fill(Color.primary.opacity(isTab ? 0 : 0.10)) }
            }
            .opacity(isEnabled ? (configuration.isPressed ? 0.65 : 1) : 0.45)
            .contentShape(shape)
            .hoverEffect(.highlight)
    }
}

struct PlayerCaptionSizeControl: View {
    let fontSize: Double
    let onChange: (Double) -> Void
    @ScaledMetric(relativeTo: .body) private var presetMinimumWidth: CGFloat = 64

    var body: some View {
        VStack(spacing: VPSpace.tight) {
            HStack(spacing: VPSpace.snug) {
                Button { onChange(PlayerCaptionSizePolicy.adjusted(fontSize, by: -1)) } label: {
                    Image(systemName: "textformat.size.smaller")
                        .frame(width: VPSpace.minTapTarget, height: VPSpace.minTapTarget)
                }
                .disabled(PlayerCaptionSizePolicy.scale(for: fontSize) <= PlayerCaptionSizePolicy.range.lowerBound)
                .accessibilityLabel("Smaller subtitles")
                .accessibilityIdentifier("player.captions.smaller")
                Slider(value: Binding(get: { PlayerCaptionSizePolicy.scale(for: fontSize) },
                                      set: { onChange(PlayerCaptionSizePolicy.fontSize(for: $0)) }),
                       in: PlayerCaptionSizePolicy.range, step: PlayerCaptionSizePolicy.step)
                    .accessibilityLabel("Subtitle size")
                    .accessibilityValue(PlayerCaptionSizePolicy.label(fontSize))
                Button { onChange(PlayerCaptionSizePolicy.adjusted(fontSize, by: 1)) } label: {
                    Image(systemName: "textformat.size.larger")
                        .frame(width: VPSpace.minTapTarget, height: VPSpace.minTapTarget)
                }
                .disabled(PlayerCaptionSizePolicy.scale(for: fontSize) >= PlayerCaptionSizePolicy.range.upperBound)
                .accessibilityLabel("Larger subtitles")
                .accessibilityIdentifier("player.captions.larger")
            }
            .buttonStyle(.plain)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: VPSpace.micro) { presets }
                // Avoid orphaning the 200% choice in a row of its own.
                LazyVGrid(columns: [GridItem(.adaptive(minimum: presetMinimumWidth), spacing: 8)], spacing: 8) {
                    presets
                }
                .frame(maxWidth: presetMinimumWidth * 4)
            }
            Button("Reset Size") { onChange(SubtitleSettingsPolicy.defaultFontSize) }
                .disabled(abs(fontSize - SubtitleSettingsPolicy.defaultFontSize) < 0.001)
                .accessibilityLabel("Reset subtitle size")
                .accessibilityIdentifier("player.captions.resetSize")
        }
    }

    private var presets: some View {
        ForEach(PlayerCaptionSizePolicy.presets, id: \.self) { size in
            let selected = abs(fontSize - size) < 0.001
            Button { onChange(size) } label: {
                Text(PlayerCaptionSizePolicy.label(size)).monospacedDigit()
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, VPSpace.micro)
            }
            .buttonStyle(CaptionChoiceStyle(selected: selected, tick: .corner))
            .accessibilityLabel("\(PlayerCaptionSizePolicy.label(size)) subtitle size")
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("player.captions.preset.\(Int(PlayerCaptionSizePolicy.scale(for: size) * 100))")
        }
    }
}

extension SubtitleTextAppearance {
    var textColor: Color { Color(red: rgb.red, green: rgb.green, blue: rgb.blue) }
    var backgroundColor: Color { .black.opacity(backgroundOpacity) }
}

enum PlayerCaptionAppearanceContext: Equatable {
    case preferences
    case noSelection
    case imageTrack
    case appleTheater
    case expandedWebVTT

    var guidance: String {
        switch self {
        case .preferences: "These controls style text captions, not image subtitles."
        case .noSelection: "No subtitle track is selected. You can still style text captions."
        case .imageTrack: "Image subtitles keep their original look. Choose a text track to use this style."
        case .appleTheater: "Apple Theater may use the track’s own styling instead."
        case .expandedWebVTT: "Style the selected WebVTT subtitles."
        }
    }

    var shortcutDetail: String? {
        self == .imageTrack ? "Image track · text style only" : nil
    }
}

struct PlayerCaptionAppearanceShortcut: View {
    let fontSize: Double
    let appearance: SubtitleTextAppearance
    var context: PlayerCaptionAppearanceContext = .preferences
    /// Off where the list draws its own chevron.
    var opensPage = false

    var body: some View {
        PlayerSubtitleToolRow("Text Caption Style", symbol: "textformat", detail: summary, opensPage: opensPage,
                              sample: appearance)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Text Caption Style")
        .accessibilityValue(summary)
        .accessibilityHint("Adjusts size, text color and background for text subtitles.")
    }

    private var summary: String {
        context.shortcutDetail ?? "\(PlayerCaptionSizePolicy.label(fontSize)) · \(appearance.summary)"
    }
}

struct PlayerCaptionAppearanceIntro: View {
    let fontSize: Double
    let appearance: SubtitleTextAppearance
    let context: PlayerCaptionAppearanceContext

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(context.guidance)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            PlayerCaptionAppearancePreview(fontSize: fontSize, appearance: appearance)
        }
    }
}

struct PlayerCaptionAppearancePreview: View {
    let fontSize: Double
    let appearance: SubtitleTextAppearance

    var body: some View {
        Text("Stay for the sunset.")
            .font(.system(size: fontSize, weight: .medium))
            .foregroundStyle(appearance.textColor)
            .shadow(color: .black.opacity(0.8), radius: 2)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16).padding(.vertical, 8)
            .background(appearance.backgroundColor, in: RoundedRectangle(cornerRadius: VPRadius.caption, style: .continuous))
            .padding(.horizontal, 12)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 104, alignment: .bottom)
            // Show the same caption across bright and dark areas. On a black
            // settings background the opacity slider otherwise looks inert.
            .background {
                CaptionPreviewSky()
                .clipShape(RoundedRectangle(cornerRadius: VPRadius.control))
                .accessibilityHidden(true)
            }
            .accessibilityLabel("Text caption style preview")
            .accessibilityValue("\(PlayerCaptionSizePolicy.label(fontSize)), \(appearance.summary)")
    }
}

private struct CaptionPreviewSky: View {
    var body: some View {
        Canvas { canvas, size in
            let w = size.width, h = size.height
            let sun = CGPoint(x: w * 0.76, y: h * 0.35)
            let radius = min(17, h * 0.15)
            canvas.fill(Path(CGRect(origin: .zero, size: size)), with: .radialGradient(
                Gradient(colors: [Color(red: 1, green: 0.93, blue: 0.7), Color(red: 0.94, green: 0.57, blue: 0.48),
                                  Color(red: 0.35, green: 0.33, blue: 0.55), Color(red: 0.1, green: 0.14, blue: 0.29)]),
                center: sun, startRadius: radius, endRadius: w * 0.7))
            canvas.fill(Path(ellipseIn: CGRect(x: sun.x - radius, y: sun.y - radius,
                                               width: radius * 2, height: radius * 2)), with: .color(.white))
            var ridge = Path()
            ridge.move(to: CGPoint(x: 0, y: h * 0.14))
            ridge.addCurve(to: CGPoint(x: w, y: h * 0.66),
                           control1: CGPoint(x: w * 0.44, y: h * 0.19),
                           control2: CGPoint(x: w * 0.47, y: h * 1.29))
            ridge.addLine(to: CGPoint(x: w, y: h))
            ridge.addLine(to: CGPoint(x: 0, y: h))
            ridge.closeSubpath()
            canvas.fill(ridge, with: .color(Color(red: 0.06, green: 0.09, blue: 0.2).opacity(0.72)))
        }
    }
}

struct PlayerCaptionPositionControl: View {
    @Binding var position: Int?
    private var current: Int { position ?? WindowCaptionPosition.range.upperBound }

    var body: some View {
        VStack(spacing: VPSpace.tight) {
            HStack(spacing: VPSpace.tight) {
                nudge(-1)
                Text(position.map { "\($0)%" } ?? "Auto")
                    .font(.headline.monospacedDigit())
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("Subtitle position")
                    .accessibilityValue(position.map { "\($0) percent from the top" } ?? "Automatic")
                    .accessibilityAdjustableAction { direction in
                        switch direction {
                        case .increment: move(1)
                        case .decrement: move(-1)
                        @unknown default: break
                        }
                    }
                nudge(1)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: VPSpace.micro) {
                    preset("Auto", nil)
                    preset("High", 15)
                    preset("Middle", 50)
                    preset("Low", 90)
                }
                VStack(spacing: VPSpace.micro) {
                    HStack(spacing: VPSpace.micro) { preset("Auto", nil); preset("High", 15) }
                    HStack(spacing: VPSpace.micro) { preset("Middle", 50); preset("Low", 90) }
                }
            }
        }
    }

    private func move(_ delta: Int) {
        guard WindowCaptionPosition.range.contains(current + delta) else { return }
        position = current + delta
    }

    private func nudge(_ delta: Int) -> some View {
        Button { move(delta) } label: {
            Image(systemName: delta < 0 ? "arrow.up" : "arrow.down")
                .frame(width: VPSpace.minTapTarget, height: VPSpace.minTapTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!WindowCaptionPosition.range.contains(current + delta))
        .accessibilityLabel(delta < 0 ? "Raise subtitles" : "Lower subtitles")
    }

    private func preset(_ name: String, _ value: Int?) -> some View {
        Button { position = value } label: {
            Text(name).fixedSize(horizontal: true, vertical: true).padding(.horizontal, VPSpace.tight)
        }
        .buttonStyle(CaptionChoiceStyle(selected: position == value, tick: .corner))
        .accessibilityAddTraits(position == value ? .isSelected : [])
    }
}

struct PlayerCaptionAppearanceControl: View {
    enum Section: String, CaseIterable {
        case size = "Size", color = "Color", background = "Background", position = "Position"

        var symbol: String {
            switch self {
            case .size: "textformat.size"
            case .color: "paintpalette"
            case .background: "square.lefthalf.filled"
            case .position: "arrow.up.and.down"
            }
        }
    }

    let fontSize: Double
    let appearance: SubtitleTextAppearance
    let context: PlayerCaptionAppearanceContext
    let storageState: CaptionAppearanceStorageState
    let onSizeChange: (Double) -> Void
    let onChange: (SubtitleTextAppearance) -> Void
    let onRetry: () -> Void
    let position: Binding<Int?>?
    @ScaledMetric(relativeTo: .callout) private var tabLabelWidth: CGFloat = 106
    @ScaledMetric(relativeTo: .callout) private var swatchWidth: CGFloat = 64
    @State private var section: Section
    @State private var mixing = false

    init(fontSize: Double, appearance: SubtitleTextAppearance,
         context: PlayerCaptionAppearanceContext = .preferences, storageState: CaptionAppearanceStorageState = .ready,
         onSizeChange: @escaping (Double) -> Void, onChange: @escaping (SubtitleTextAppearance) -> Void,
         onRetry: @escaping () -> Void = {}, position: Binding<Int?>? = nil, initialSection: Section = .size) {
        self.fontSize = fontSize
        self.appearance = appearance
        self.context = context
        self.storageState = storageState
        self.onSizeChange = onSizeChange
        self.onChange = onChange
        self.onRetry = onRetry
        self.position = context == .preferences || context == .noSelection ? position : nil
        _section = State(initialValue: initialSection)
    }

    private var activeSection: Section { position == nil && section == .position ? .size : section }
    private var sections: [Section] { position == nil ? [.size, .color, .background] : Section.allCases }

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.snug) {
            if mixing && storageState.permitsEditing {
                PlayerCaptionColorMixer(fontSize: fontSize, appearance: appearance, onCancel: { mixing = false }) {
                    mixing = false
                    onChange($0)
                }
            } else {
                if activeSection == .position, let position, storageState.permitsEditing {
                    positionPreview(position)
                } else {
                    PlayerCaptionAppearanceIntro(fontSize: fontSize, appearance: appearance, context: context)
                }
                storageNotice
                if storageState.permitsEditing {
                    ViewThatFits(in: .horizontal) {
                        // The segments share equal space. The ideal width of
                        // the strings together isn't enough for Background.
                        tabs(compact: false).frame(minWidth: tabLabelWidth * CGFloat(sections.count) + 16)
                        VStack(spacing: VPSpace.tight) {
                            tabs(compact: true)
                            Text("\(activeSection.rawValue) · \(detail(activeSection))")
                                .font(.callout.weight(.semibold))
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityHidden(true)
                        }
                    }
                    switch activeSection {
                    case .size: PlayerCaptionSizeControl(fontSize: fontSize, onChange: onSizeChange)
                    case .color: colorControls
                    case .background: backgroundControls
                    case .position:
                        if let position { PlayerCaptionPositionControl(position: position) }
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: storageState.permitsEditing) { _, ready in
            if !ready { mixing = false }
        }
    }

    private func positionPreview(_ position: Binding<Int?>) -> some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            Text("Tap the preview to move windowed dialogue. Signs and image subtitles keep their placement.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            GeometryReader { proxy in
                CaptionPreviewSky()
                    .overlay {
                        if let sample = NativeWindowCaptionContent.plain("Stay for the sunset.") {
                            NativeWindowCaptionLayer(content: sample, fontSize: fontSize, appearance: appearance,
                                topInset: 0, bottomInset: 0, videoAspectRatio: nil, dialoguePosition: position.wrappedValue)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: VPRadius.control))
                    .contentShape(Rectangle())
                    .onTapGesture(coordinateSpace: .local) { point in
                        if let value = WindowCaptionPosition.tapped(y: point.y, height: proxy.size.height) {
                            position.wrappedValue = value
                        }
                    }
                    .accessibilityHidden(true)
            }
            .frame(height: 164)
        }
    }

    private func tabs(compact: Bool) -> some View {
        HStack(spacing: compact ? 2 : VPSpace.micro) {
            ForEach(sections, id: \.self) { item in
                let selected = activeSection == item
                Button { section = item } label: {
                    VStack(spacing: 3) {
                        if compact {
                            Image(systemName: item.symbol)
                        } else {
                            Text(item.rawValue).fixedSize()
                            Text(detail(item)).font(.caption).monospacedDigit().fixedSize()
                        }
                    }
                    .padding(.vertical, 6)
                    .padding(.horizontal, VPSpace.tight)
                }
                .buttonStyle(CaptionChoiceStyle(selected: selected, isTab: true))
                .accessibilityLabel(item.rawValue)
                .accessibilityValue(detail(item))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("player.captions.section.\(item.rawValue.lowercased())")
            }
        }
        .padding(VPSpace.micro)
        .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: VPRadius.card))
    }

    private func detail(_ item: Section) -> String {
        switch item {
        case .size: PlayerCaptionSizePolicy.label(fontSize)
        case .color: appearance.colorName
        case .background: appearance.backgroundLabel
        case .position: position?.wrappedValue.map { "\($0)%" } ?? "Auto"
        }
    }

    private var colorControls: some View {
        VStack(spacing: VPSpace.tight) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: VPSpace.tight) { colorButtons }
                    .frame(minWidth: swatchWidth * 4 + 24)
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) { colorButtons }
            }
            Button { mixing = true } label: {
                Label("Mix a Color", systemImage: "slider.horizontal.3")
            }
            .buttonStyle(CaptionChoiceStyle())
            .accessibilityIdentifier("player.captions.mix")
        }
    }

    private var colorButtons: some View {
        ForEach(SubtitleTextAppearance.presets, id: \.hex) { preset in
            let selected = appearance.textColorHex == preset.hex
            Button { onChange(SubtitleTextAppearance(textColorHex: preset.hex, backgroundOpacity: appearance.backgroundOpacity)) } label: {
                VStack(spacing: 6) {
                    Circle().fill(SubtitleTextAppearance(textColorHex: preset.hex).textColor)
                        .overlay(Circle().strokeBorder(.black.opacity(0.3), lineWidth: 1))
                        .overlay {
                            if selected { Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)) }
                        }
                        .frame(width: 26, height: 26)
                    Text(preset.name).fixedSize().padding(.horizontal, VPSpace.tight)
                }
                .padding(.vertical, 8)
            }
            .buttonStyle(CaptionChoiceStyle(selected: selected))
            .accessibilityLabel("\(preset.name) subtitles")
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("player.captions.color.\(preset.name.lowercased())")
        }
    }

    private var backgroundControls: some View {
        VStack(spacing: VPSpace.tight) {
            HStack(spacing: VPSpace.snug) {
                Button { changeBackground(appearance.backgroundOpacity - 0.15) } label: {
                    Image(systemName: "minus").frame(width: VPSpace.minTapTarget, height: VPSpace.minTapTarget)
                }
                .disabled(appearance.backgroundOpacity == 0)
                .accessibilityLabel("Less subtitle background")
                .accessibilityIdentifier("player.captions.background.less")
                Slider(value: Binding(get: { appearance.backgroundOpacity }, set: changeBackground), in: 0...0.95, step: 0.05)
                    .accessibilityLabel("Subtitle background opacity")
                    .accessibilityValue(appearance.backgroundLabel)
                Button { changeBackground(appearance.backgroundOpacity + 0.15) } label: {
                    Image(systemName: "plus").frame(width: VPSpace.minTapTarget, height: VPSpace.minTapTarget)
                }
                .disabled(appearance.backgroundOpacity == 0.95)
                .accessibilityLabel("More subtitle background")
                .accessibilityIdentifier("player.captions.background.more")
            }
            .buttonStyle(.plain)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: VPSpace.tight) { opacityButtons }
                    .frame(minWidth: swatchWidth * 4 + 24)
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) { opacityButtons }
            }
            Button("Reset Color & Background") { onChange(.default) }
                .disabled(appearance == .default)
                .accessibilityIdentifier("player.captions.resetAppearance")
        }
    }

    private var opacityButtons: some View {
        ForEach(SubtitleTextAppearance.backgroundPresets, id: \.self) { opacity in
            let label = opacity == 0 ? "Clear" : "\(Int((opacity * 100).rounded()))%"
            let selected = appearance.backgroundOpacity == opacity
            Button { changeBackground(opacity) } label: {
                Text(label).fixedSize().monospacedDigit().padding(.horizontal, VPSpace.tight)
            }
            .buttonStyle(CaptionChoiceStyle(selected: selected, tick: .corner))
            .accessibilityLabel("\(label) subtitle background")
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("player.captions.background.\(Int((opacity * 100).rounded()))")
        }
    }

    @ViewBuilder private var storageNotice: some View {
        switch storageState {
        case .loading:
            HStack { ProgressView(); Text("Loading saved appearance…") }
        case .loadFailed:
            Text("Couldn't load saved caption appearance. Retry before editing.").foregroundStyle(.orange)
            Button("Retry Loading", action: onRetry)
                .accessibilityIdentifier("player.captions.retryLoad")
        case .saveFailed:
            Text("Couldn't save this text style. The preview still shows your changes.").foregroundStyle(.orange)
            Button("Retry Saving", action: onRetry)
                .accessibilityIdentifier("player.captions.retrySave")
        case .ready:
            EmptyView()
        }
    }

    private func changeBackground(_ opacity: Double) {
        onChange(SubtitleTextAppearance(textColorHex: appearance.textColorHex, backgroundOpacity: opacity))
    }
}

/// Preview the draft locally. A drag must not rewrite the database or rebuild
/// native subtitle styling on every step.
struct PlayerCaptionColorMixer: View {
    let fontSize: Double
    let appearance: SubtitleTextAppearance
    let onCancel: () -> Void
    let onApply: (SubtitleTextAppearance) -> Void
    @State private var draft: SubtitleTextAppearance?

    private var preview: SubtitleTextAppearance { draft ?? appearance }

    var body: some View {
        VStack(spacing: VPSpace.tight) {
            PlayerCaptionAppearancePreview(fontSize: fontSize, appearance: preview)
            Grid(horizontalSpacing: VPSpace.snug, verticalSpacing: 0) {
                ForEach(SubtitleTextAppearance.Channel.allCases, id: \.self) { channel in
                    GridRow {
                        Text(channel.rawValue).gridColumnAlignment(.leading).accessibilityHidden(true)
                        Slider(value: Binding(
                            get: { preview.intensity(channel) },
                            set: { draft = preview.adjusting(channel, to: $0) }
                        ), in: 0...255, step: 1)
                        .frame(minHeight: VPSpace.minTapTarget)
                        .accessibilityLabel("\(channel.rawValue) intensity")
                        .accessibilityValue("\(Int(preview.intensity(channel))) out of 255")
                        .accessibilityIdentifier("player.captions.mix.\(channel.rawValue.lowercased())")
                        Text("\(Int(preview.intensity(channel)))").monospacedDigit().gridColumnAlignment(.trailing)
                            .accessibilityHidden(true)
                    }
                }
            }
            .font(.callout)
            HStack(spacing: VPSpace.tight) {
                Button("Cancel", action: onCancel).buttonStyle(CaptionChoiceStyle())
                Button("Use Color") { onApply(preview) }
                    .buttonStyle(CaptionChoiceStyle(selected: true))
                    .disabled(preview == appearance)
                    .accessibilityIdentifier("player.captions.mix.apply")
            }
        }
        .onChange(of: appearance) { _, _ in draft = nil }
    }
}
