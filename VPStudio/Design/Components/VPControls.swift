import QuartzCore
import SwiftUI

// MARK: - Confirmation re-entry

/// An activation during dismissal is a request to present again, not to
/// confirm. Keep the latest target, never the destructive action.
@propertyWrapper
@MainActor
struct VPConfirmation<Value>: DynamicProperty {
    // A history target can include a full episode and preview. Keep the
    // active and pending copies out of the enclosing screen's view value.
    @State private var request: VPConfirmationRequest<Value>

    init(wrappedValue: Value) where Value == Bool {
        _request = State(initialValue: .init(initial: wrappedValue, empty: false, isActive: { $0 }))
    }

    init<Item>(wrappedValue: Value = nil) where Value == Item? {
        _request = State(initialValue: .init(initial: wrappedValue, empty: nil, isActive: { $0 != nil }))
    }

    var wrappedValue: Value {
        get { request.current }
        nonmutating set { request.set(newValue) }
    }

    var projectedValue: VPConfirmationRequest<Value> { request }
}

@Observable @MainActor
final class VPConfirmationRequest<Value> {
    private(set) var current: Value
    private(set) var dismissalID: UUID?
    @ObservationIgnored private var queued: Value?
    /// A queued request waiting to be shown once the closed confirmation has
    /// reached the screen (`complete`). Still a request, not yet presented.
    @ObservationIgnored private var replaying: Value?
    @ObservationIgnored private var replayRevision = 0
    private let empty: Value
    private let isActive: (Value) -> Bool

    init(initial: Value, empty: Value, isActive: @escaping (Value) -> Bool) {
        current = initial
        self.empty = empty
        self.isActive = isActive
    }

    var presentation: Binding<Bool> {
        Binding(get: { self.isActive(self.current) }, set: { if !$0 { self.beginDismissal() } })
    }

    /// A disappearing download row may clear its own selection, not
    /// a newer row's request.
    func presentation<ID: Equatable>(for id: ID) -> Binding<Bool> where Value == ID? {
        Binding(get: { self.current == id }, set: { shown in
            if !shown && self.current == id { self.beginDismissal() }
        })
    }

    func set(_ value: Value) {
        if !isActive(value) {
            // An explicit owner reset also retires a pending target. The
            // system's dismissal, by contrast, only clears the old one.
            queued = nil
            replaying = nil
            beginDismissal()
        } else if isActive(current) || dismissalID != nil {
            queued = value
        } else if replaying != nil {
            // Keep the latest target; the replay already waits to show it.
            replaying = value
        } else {
            current = value
        }
    }

    private func beginDismissal() {
        guard isActive(current) else { return }
        current = empty
        dismissalID = UUID()
    }

    func complete(_ id: UUID) {
        guard dismissalID == id else { return }
        dismissalID = nil
        guard let queued else { return }
        self.queued = nil
        // Re-arm only after the closed confirmation has been drawn. A re-arm
        // inside the same update can reach SwiftUI's alert before it has
        // carried the false to UIKit: it then sees true → true, presents
        // nothing, and the request reads as shown (batch 44, run 60's 143 ms
        // case). Waiting for rendered frames doesn't depend on main-thread
        // speed or on when this completion was scheduled.
        replaying = queued
        replayRevision &+= 1
        let revision = replayRevision
        VPRenderedFrames.after(2) { [weak self] in self?.finishReplay(revision) }
    }

    private func finishReplay(_ revision: Int) {
        guard revision == replayRevision, let value = replaying else { return }
        replaying = nil
        guard !isActive(current), dismissalID == nil else { return }
        current = value
    }

    func retire() {
        queued = nil
        replaying = nil
        replayRevision &+= 1
        dismissalID = nil
    }
}

/// Runs an action after `count` display frames have been drawn.
@MainActor
private final class VPRenderedFrames: NSObject {
    private var remaining: Int
    private var action: (@MainActor () -> Void)?
    private var link: CADisplayLink?

    static func after(_ count: Int, _ action: @escaping @MainActor () -> Void) {
        let waiter = VPRenderedFrames(count: count, action: action)
        let link = CADisplayLink(target: waiter, selector: #selector(tick))
        waiter.link = link
        link.add(to: .main, forMode: .common)
    }

    private init(count: Int, action: @escaping @MainActor () -> Void) {
        remaining = max(1, count)
        self.action = action
    }

    @objc private func tick() {
        remaining -= 1
        guard remaining <= 0 else { return }
        link?.invalidate()   // releases the waiter
        link = nil
        let action = action
        self.action = nil
        action?()
    }
}

#if DEBUG
/// Tests only: the re-arm's timing. A slow main thread can run the re-arm
/// before SwiftUI has carried the false presentation to UIKit; `immediate`
/// produces that edge on demand, inside the update that observed false.
@MainActor
enum VPConfirmationReplayTiming {
    static var immediate = false
}
#endif

extension View {
    /// UIKit can already be clear while SwiftUI still owns the old alert.
    /// Re-arm once, after SwiftUI has observed the false presentation.
    func vpConfirmationReplay<Value>(_ request: VPConfirmationRequest<Value>, dialog: Bool = false) -> some View {
        onChange(of: request.dismissalID, initial: true) { _, id in
            guard let id else { return }
            #if DEBUG
            if VPConfirmationReplayTiming.immediate { request.complete(id); return }
            #endif
            // A confirmation dialog can retain its old presenter for a
            // few frames longer than an alert. Keep requests during that tail.
            if dialog {
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(80)) { request.complete(id) }
            } else {
                DispatchQueue.main.async { request.complete(id) }
            }
        }
        .onDisappear { request.retire() }
    }
}

/// The source binding is still the sole owner. During dismissal hide it
/// only from SwiftUI, so a new request (or its cancellation) is not lost.
private struct VPReopeningPopover<Item: Identifiable, Panel: View>: ViewModifier {
    @Binding var request: Item?
    /// nil keeps the system's own placement (every popover before journey J33).
    var placement: VPPopoverPlacement? = nil
    let panel: (Item) -> Panel
    @State private var mounted = false
    @State private var retiring: UUID?

    private var binding: Binding<Item?> {
        Binding(
            get: { retiring == nil ? request : nil },
            set: { next in
                guard retiring == nil else { return }
                if next == nil && mounted { retiring = UUID() }
                request = next
            }
        )
    }

    private func tracked(_ item: Item) -> some View {
        panel(item)
            .onAppear { mounted = true }
            .onDisappear {
                mounted = false
                let id = UUID()
                retiring = id
                DispatchQueue.main.async {
                    if retiring == id { retiring = nil }
                }
            }
    }

    @ViewBuilder
    private func presenting(_ content: Content) -> some View {
        if let placement {
            content.popover(item: binding, attachmentAnchor: placement.anchor, arrowEdge: placement.arrowEdge) { tracked($0) }
        } else {
            content.popover(item: binding) { tracked($0) }
        }
    }

    func body(content: Content) -> some View {
        presenting(content)
            .onChange(of: request == nil) { _, closing in
                if closing && mounted && retiring == nil { retiring = UUID() }
            }
    }
}

/// A popover pinned to a point of its source with a chosen arrow edge.
struct VPPopoverPlacement {
    let anchor: PopoverAttachmentAnchor
    let arrowEdge: Edge
    /// The horizontal point of the source the arrow aims at (0 leading, 1 trailing).
    var unitX: CGFloat = 0.5

    /// Above the source's top-trailing corner, growing upward (the dock's Player Tools, journey J33).
    static let aboveTrailing = VPPopoverPlacement(anchor: .point(.topTrailing), arrowEdge: .bottom, unitX: 1)
    /// Above the source, growing upward (the dock's Speed and Subtitles panels).
    static let above = VPPopoverPlacement(anchor: .point(.top), arrowEdge: .bottom)
}

private enum VPActivePopover: Identifiable {
    case active
    var id: Self { self }
}

extension View {
    func vpPopover<Item: Identifiable, Panel: View>(item: Binding<Item?>,
        @ViewBuilder content: @escaping (Item) -> Panel) -> some View {
        modifier(VPReopeningPopover(request: item, panel: content))
    }

    func vpPopover<Item: Identifiable, Panel: View>(item: Binding<Item?>, placement: VPPopoverPlacement?,
        @ViewBuilder content: @escaping (Item) -> Panel) -> some View {
        modifier(VPReopeningPopover(request: item, placement: placement, panel: content))
    }

    func vpPopover<Panel: View>(isPresented: Binding<Bool>, placement: VPPopoverPlacement?,
        @ViewBuilder content: @escaping () -> Panel) -> some View {
        let item = Binding<VPActivePopover?>(
            get: { isPresented.wrappedValue ? .active : nil },
            set: { isPresented.wrappedValue = $0 != nil }
        )
        return modifier(VPReopeningPopover(request: item, placement: placement, panel: { _ in content() }))
    }

    func vpPopover<Panel: View>(isPresented: Binding<Bool>,
        @ViewBuilder content: @escaping () -> Panel) -> some View {
        let item = Binding<VPActivePopover?>(
            get: { isPresented.wrappedValue ? .active : nil },
            set: { isPresented.wrappedValue = $0 != nil }
        )
        return vpPopover(item: item) { _ in content() }
    }
}

// MARK: - Button Style

enum VPButtonKind {
    case primary       // high-contrast solid fill, distinct from glass and accent actions
    case secondary     // glass
    case tertiary      // subtle glass
    case accent        // rare branded/selection CTA: accent-gradient fill + accent glow (the old red look)
    case destructive   // glass with danger glow (never an opaque red slab)
    case selected      // the chosen item in a row of choices: the plum nav selection (Library, Search type, Calendar)
    case icon          // 60pt glass icon button in the corner look's shape (a squircle by default)
}

/// Canonical button style: solid neutral primary action and rare branded accent actions.
/// Enforces the 60pt minimum interactive
/// target, the glass aesthetic, one press animation, and the single hover model.
struct VPButtonStyle: ButtonStyle {
    var kind: VPButtonKind = .secondary

    func makeBody(configuration: Configuration) -> some View {
        VPButtonSurface(kind: kind, configuration: configuration)
    }
}

private struct VPButtonSurface: View {
    let kind: VPButtonKind
    let configuration: ButtonStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    private var reduceMotion: Bool { VPAppearanceStore.shared.preferences.motion.reducesMotion(system: systemReduceMotion) }

    var body: some View {
        let pressed = configuration.isPressed
        // One silhouette for every kind, from the corner look: boxy, a squircle or a capsule
        // (an icon button is then a circle). Its corner follows the button's own height.
        let shape = VPPillShape()
        return configuration.label
            .font(VPFont.label)
            .foregroundStyle(foreground)
            .padding(.horizontal, kind == .icon ? 0 : VPSpace.roomy)
            .modifier(VPButtonFrame(kind: kind))
            .background { background(shape) }
            .overlay { shape.strokeBorder(strokeGradient, lineWidth: 1) }
            .clipShape(shape)
            .shadow(color: shadowColor,
                    radius: (pressed && !reduceMotion) ? 3 : 6,
                    y: (pressed && !reduceMotion) ? 1 : 3)
            .opacity(isEnabled ? 1 : 0.45)
            .scaleEffect(pressed && !reduceMotion ? 0.97 : 1)
            .animation(reduceMotion ? nil : VPMotion.snappy, value: pressed)
            .vpInteractive()
            .contentShape(shape)
    }

    @ViewBuilder
    private func background(_ shape: VPPillShape) -> some View {
        switch kind {
        case .primary:
            shape.fill(VPColor.primaryActionFill)
        case .accent:
            // Rare branded/selection CTA — the old red look, kept for selection/identity only.
            shape.fill(VPColor.accentGradient)
        case .secondary, .icon:
            ZStack {
                if reduceTransparency || VPAppearanceStore.shared.preferences.glass == .solid {
                    shape.fill(VPColor.contentPlane)
                } else {
                    #if !os(visionOS)
                    shape.fill(VPElevation.raised.material)
                    #endif
                    shape.fill(VPColor.neutral.opacity(0.10))
                }
            }
        case .tertiary:
            ZStack {
                if reduceTransparency || VPAppearanceStore.shared.preferences.glass == .solid {
                    shape.fill(VPColor.contentPlane)
                } else {
                    #if !os(visionOS)
                    shape.fill(VPElevation.rest.material)
                    #endif
                    shape.fill(VPColor.neutral.opacity(0.05))
                }
            }
        case .destructive:
            ZStack {
                if reduceTransparency || VPAppearanceStore.shared.preferences.glass == .solid {
                    shape.fill(VPColor.contentPlane)
                } else {
                    #if !os(visionOS)
                    shape.fill(.regularMaterial)
                    #endif
                    shape.fill(VPColor.neutral.opacity(0.05))
                }
                shape.fill(VPColor.danger.opacity(0.16))
            }
        case .selected:
            VPNavSelectionBackground(isSelected: true, shape: shape)
        }
    }

    private var foreground: Color {
        switch kind {
        case .primary:     return VPColor.textOnPrimaryAction
        case .accent:      return VPColor.textOnAccent
        case .destructive: return VPColor.danger
        default:           return VPColor.textPrimary
        }
    }

    private var strokeGradient: LinearGradient {
        let top: Color
        switch kind {
        case .primary:     top = Color.black.opacity(0.12)   // faint edge so the white pill reads on dark glass
        case .accent:      top = Color.white.opacity(0.5)
        case .destructive: top = VPColor.danger.opacity(0.55)
        default:           top = VPElevation.rest.strokeBright
        }
        let bottom: Color = (kind == .primary) ? .clear : VPColor.specularDim
        return LinearGradient(colors: [top, bottom],
                              startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    private var shadowColor: Color {
        switch kind {
        case .primary:     return .black.opacity(0.32)   // neutral lift; white pill never glows red
        case .accent:      return VPColor.accentGlow
        case .destructive: return VPColor.danger.opacity(0.35)
        default:           return .black.opacity(0.10)
        }
    }
}

/// Sizing rule: `.icon` is a fixed 60pt tile (token specular stroke applied by the surface);
/// every other kind fills to the 60pt minimum target and grows with its label.
private struct VPButtonFrame: ViewModifier {
    let kind: VPButtonKind
    func body(content: Content) -> some View {
        if kind == .icon {
            content.frame(width: VPSpace.minTapTarget, height: VPSpace.minTapTarget)
        } else {
            content.frame(minWidth: VPSpace.minTapTarget, minHeight: VPSpace.minTapTarget)
        }
    }
}

// MARK: - Close Button (canonical 60pt "x")

/// The single clear/close control. Fixes the Explore recent-chip close (an ~8.5pt glyph / ~14pt
/// target — far under the 60pt visionOS minimum) by guaranteeing a 60pt hit area everywhere.
struct VPCloseButton: View {
    var systemName: String = "xmark"
    var accessibilityLabel: String = "Close"
    var size: CGFloat = VPSpace.minTapTarget
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: max(13, size * 0.26), weight: .semibold))
                .foregroundStyle(VPColor.textSecondary)
                .frame(width: size, height: size)
                .glassSurface(.rest, cornerRadius: VPRadius.pill(size))
                .contentShape(VPPillShape())
        }
        .buttonStyle(.plain)
        .vpInteractive()
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(.isButton)
    }
}

/// A compact glass label for icon-only `Button` and `Menu` controls, in the corner look's shape.
///
/// The visible surface stays deliberately smaller than the spatial interaction
/// target, so compact actions do not read as oversized bubbles while retaining
/// the app-wide 60pt minimum hit area.
struct VPCompactGlassIconLabel: View {
    let systemName: String
    var tint: Color = VPColor.textPrimary
    var visualDiameter: CGFloat = 42
    var minimumHitTargetDiameter: CGFloat = VPSpace.minTapTarget

    private var resolvedVisualDiameter: CGFloat {
        min(max(visualDiameter, 40), 44)
    }

    private var resolvedHitTargetDiameter: CGFloat {
        max(max(minimumHitTargetDiameter, VPSpace.minTapTarget), resolvedVisualDiameter)
    }

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: resolvedVisualDiameter, height: resolvedVisualDiameter)
            .glassSurface(.rest, cornerRadius: VPRadius.pill(resolvedVisualDiameter))
            .frame(width: resolvedHitTargetDiameter, height: resolvedHitTargetDiameter)
            .contentShape(Rectangle())
    }
}

// MARK: - Badge

/// Small status pill (glass + tinted), used for counts, states, sort indicators.
struct VPBadge: View {
    let text: String
    var systemImage: String? = nil
    var tint: Color = VPColor.textSecondary

    var body: some View {
        HStack(spacing: VPSpace.micro) {
            if let systemImage {
                Image(systemName: systemImage).font(.system(size: 10, weight: .bold))
            }
            Text(text).font(VPFont.captionEmph)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, VPSpace.snug)
        .padding(.vertical, VPSpace.micro + 2)
        .background { VPPillShape().fill(tint.opacity(0.16)) }
        .overlay { VPPillShape().strokeBorder(tint.opacity(VPAppearanceStore.shared.preferences.contrast == .high ? 0.6 : 0.16), lineWidth: 0.75) }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Progress Bar

enum VPProgressBarPresentationPolicy {
    static func clampedValue(_ value: Double) -> Double {
        min(max(value, 0), 1)
    }

    static func fillWidth(
        value: Double,
        trackWidth: CGFloat,
        minimumVisibleWidth: CGFloat
    ) -> CGFloat {
        let clamped = clampedValue(value)
        guard clamped > 0, trackWidth > 0 else { return 0 }
        return min(trackWidth, max(minimumVisibleWidth, trackWidth * clamped))
    }
}

/// Headline progress element (jewel-like specular fill + optional inline label). Replaces hairline
/// progress lines in Downloads/Settings/Library.
struct VPProgressBar: View {
    let value: Double
    var height: CGFloat = 8
    var label: String? = nil
    var tint: Color = VPColor.accent

    private var clamped: Double { VPProgressBarPresentationPolicy.clampedValue(value) }

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            if let label {
                Text(label)
                    .font(VPFont.caption)
                    .foregroundStyle(VPColor.textSecondary)
            }
            GeometryReader { geo in
                let fillWidth = VPProgressBarPresentationPolicy.fillWidth(
                    value: clamped,
                    trackWidth: geo.size.width,
                    minimumVisibleWidth: height
                )
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.12))
                    if fillWidth > 0 {
                        Capsule()
                            .fill(LinearGradient(colors: [tint.opacity(0.85), tint],
                                                 startPoint: .leading, endPoint: .trailing))
                            .frame(width: fillWidth)
                            .shadow(color: tint.opacity(0.5), radius: 6)
                    }
                }
            }
            .frame(height: height)
        }
        .accessibilityElement()
        .accessibilityLabel(label ?? "Progress")
        .accessibilityValue("\(Int((clamped * 100).rounded())) percent")
    }
}

/// Clears a text field. The glyph stays small; the target doesn't, and the
/// field keeps its height.
struct VPClearFieldButton: View {
    var title = "Clear search"
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: "xmark.circle.fill")
                .labelStyle(.iconOnly)
                .frame(width: 44, height: 44)
                .contentShape(.circle)
                #if os(visionOS)
                .contentShape(.hoverEffect, .circle)
                .hoverEffect(.highlight)
                #endif
        }
        .buttonStyle(.plain)
        .padding(-11)
    }
}

/// A picker for pages that can use the light look. visionOS draws a menu
/// picker's label in white and ignores tint, foreground and button styles, so
/// give it a dark backing there. Dark looks and sheets are unchanged.
struct VPPicker<SelectionValue: Hashable, Options: View>: View {
    private let title: String
    @Binding private var selection: SelectionValue
    private let options: Options
    @Environment(\.colorScheme) private var colorScheme

    init(_ title: String, selection: Binding<SelectionValue>, @ViewBuilder content: () -> Options) {
        self.title = title
        _selection = selection
        options = content()
    }

    var body: some View {
        Picker(title, selection: $selection) { options }
            .background(VPColor.usesDaybreak && colorScheme == .light ? VPColor.textSecondary : .clear, in: VPPillShape())
    }
}
