import SwiftUI

struct PlayerDockOrder: View {
    typealias Shortcut = PlayerControlPreferences.DockShortcut

    let preferences: PlayerControlPreferences
    let context: PlayerDockPreviewContext?
    let onEdit: (PlayerDockShortcutEdit) -> Void
    let onBack: () -> Void
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum Placement: String {
        case visible = "On dock"
        case crowded = "Needs more room"
        case unavailable = "Unavailable here"

        init(_ pin: Shortcut, in context: PlayerDockPreviewContext, plan: PlayerChromeLayoutPolicy.DockPlan) {
            if plan.shortcuts.contains(pin) { self = .visible }
            else if context.shortcuts.offers(pin) { self = .crowded }
            else { self = .unavailable }
        }
    }

    var body: some View {
        let pins = preferences.dockPins
        let plan = context?.arrangement(for: preferences, usesAccessibilityText: textSize.isAccessibilitySize).plan
        let reduce = VPAppearanceStore.shared.preferences.motion.reducesMotion(system: reduceMotion)
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            HStack(spacing: VPSpace.snug) {
                Button(action: onBack) {
                    Image(systemName: "chevron.left")
                        .font(.headline)
                        .frame(width: VPSpace.minTapTarget, height: VPSpace.minTapTarget)
                        .background(VPColor.glassTintRaised, in: VPPillShape())
                        .contentShape(VPPillShape())
                }
                .vpInteractive()
                .accessibilityLabel("Back to dock shortcuts")
                .accessibilityIdentifier("player.customization.order.back")
                VStack(alignment: .leading, spacing: VPSpace.micro) {
                    Text("Shortcut order").font(VPFont.bodyEmphasis).accessibilityAddTraits(.isHeader)
                    Text("The first shortcuts that fit get a spot. Changes save immediately.")
                        .font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: VPSpace.micro) {
                ForEach(Array(pins.enumerated()), id: \.element) { index, pin in
                    let placement = context.flatMap { window in plan.map { Placement(pin, in: window, plan: $0) } }
                    row(pin, index: index, count: pins.count, placement: placement)
                }
            }
            .animation(reduce ? nil : .easeInOut(duration: 0.18), value: pins)
        }
        .foregroundStyle(VPColor.textPrimary)
    }

    private func row(_ pin: Shortcut, index: Int, count: Int, placement: Placement?) -> some View {
        let info = HStack(spacing: VPSpace.snug) {
            Text("\(index + 1)").font(.subheadline.monospacedDigit().weight(.semibold))
                .foregroundStyle(VPColor.textSecondary)
            Image(systemName: pin.symbol).font(.headline).frame(minWidth: 26)
            VStack(alignment: .leading, spacing: VPSpace.micro) {
                Text(pin.title).font(VPFont.bodyEmphasis)
                if let placement {
                    HStack(spacing: VPSpace.micro) {
                        if placement == .visible {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(VPColor.success)
                        }
                        Text(placement.rawValue)
                    }
                    .font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(pin.title)
        .accessibilityValue(["Priority \(index + 1) of \(count)", placement?.rawValue].compactMap { $0 }.joined(separator: ". "))

        let buttons = HStack(spacing: VPSpace.micro) {
            move(pin, earlier: true, enabled: index > 0)
            move(pin, earlier: false, enabled: index + 1 < count)
        }

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: VPSpace.tight) {
                info.fixedSize()
                Spacer(minLength: 0)
                buttons
            }
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                info
                buttons.frame(maxWidth: .infinity, alignment: .trailing)
            }
            .padding(.top, VPSpace.snug)
        }
        .padding(.leading, VPSpace.normal)
        .padding(.trailing, VPSpace.micro)
        .padding(.vertical, VPSpace.micro)
        .background(VPColor.glassTintRest, in: RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
        .accessibilityElement(children: .contain)
    }

    private func move(_ pin: Shortcut, earlier: Bool, enabled: Bool) -> some View {
        let edit = PlayerDockShortcutEdit(earlier ? .earlier(pin) : .later(pin), in: preferences)
        let title = earlier ? "Move \(pin.title) up" : "Move \(pin.title) down"
        return Button { onEdit(edit) } label: {
            Image(systemName: earlier ? "arrow.up" : "arrow.down")
                .font(.headline)
                .frame(width: VPSpace.minTapTarget, height: VPSpace.minTapTarget)
                .background(VPColor.glassTintRaised, in: VPPillShape())
                .contentShape(VPPillShape())
        }
        .vpInteractive()
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
        .accessibilityLabel(title)
        .accessibilityIdentifier("player.customization.order.\(pin.id).\(earlier ? "up" : "down")")
        .help(title)
    }
}

struct PlayerDockRestorePins: View {
    let preferences: PlayerControlPreferences
    let onEdit: (PlayerDockShortcutEdit) -> Void

    var body: some View {
        let edit = PlayerDockShortcutEdit(.restore, in: preferences)
        let names = preferences.inactiveDockPins.map(\.title).joined(separator: " · ")
        Button { onEdit(edit) } label: {
            HStack(spacing: VPSpace.snug) {
                Image(systemName: "arrow.uturn.backward")
                VStack(alignment: .leading, spacing: VPSpace.micro) {
                    Text("Use my shortcuts").font(VPFont.bodyEmphasis)
                    Text(names).font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(VPSpace.normal)
            .frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget, alignment: .leading)
            .foregroundStyle(VPColor.textPrimary)
            .background(VPColor.glassTintRaised, in: RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
            .contentShape(.rect(cornerRadius: VPRadius.control))
        }
        .vpInteractive()
        .accessibilityLabel("Use my shortcuts")
        .accessibilityValue(names)
        .accessibilityHint("Restore these shortcuts in their saved order.")
        .accessibilityIdentifier("player.customization.shortcut.restore")
    }
}
