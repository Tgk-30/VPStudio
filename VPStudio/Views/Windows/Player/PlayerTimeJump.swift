import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Enter digits from the right, like a timer. Preserve leading zeroes so
/// Delete always reverses one key and an explicit zero can mean Restart.
struct PlayerTimeEntry: Equatable {
    private(set) var digits = ""

    mutating func append(_ digit: Int) {
        guard digits.count < 6, (0...9).contains(digit) else { return }
        digits.append(contentsOf: String(digit))
    }

    mutating func delete() {
        if !digits.isEmpty { digits.removeLast() }
    }

    private var number: Int { Int(digits) ?? 0 }
    private var hours: Int { number / 10_000 }
    private var minutes: Int { number / 100 % 100 }
    private var seconds: Int { number % 100 }

    var label: String {
        if digits.count > 4 {
            return String(format: digits.count == 6 ? "%02d:%02d:%02d" : "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: digits.count == 4 ? "%02d:%02d" : "%d:%02d", minutes, seconds)
    }

    var elapsed: TimeInterval? {
        guard !digits.isEmpty, minutes < 60, seconds < 60 else { return nil }
        return TimeInterval(hours * 3600 + minutes * 60 + seconds)
    }

    func hint(duration: TimeInterval) -> String {
        if seconds >= 60 { return String(localized: "0–59 sec") }
        if minutes >= 60 { return String(localized: "0–59 min") }
        if let elapsed, elapsed >= duration { return String(localized: "Before \(duration.formattedDuration)") }
        return String(localized: "of \(duration.formattedDuration)")
    }
}

struct PlayerTimeJumpVisit: Equatable, Identifiable {
    let id = UUID()
    let sourceRevision: UUID
    let owner: PlaybackCheckpointIdentity
    let timeline: PlayerEpisodeTimeline
    let fromTools: Bool

    /// Recheck the current episode and time range on confirmation. A draft
    /// must never jump into a different episode or a reopened copy.
    func target(_ entry: PlayerTimeEntry, current: Self?, revision: UUID,
                owner: PlaybackCheckpointIdentity?, clock: PlayerEpisodeTimeline) -> TimeInterval? {
        guard self == current, sourceRevision == revision, self.owner == owner,
              timeline.episodeInterval == clock.episodeInterval,
              PlayerTimelineReadout.hasUsableDuration(timeline.duration),
              PlayerTimelineReadout.hasUsableDuration(clock.duration),
              let elapsed = entry.elapsed, elapsed < timeline.duration, elapsed < clock.duration else { return nil }
        return clock.seekTarget(at: elapsed)
    }
}

/// How Jump to Time sits in a dock panel: which pad, and how tall the panel is for it. Both come
/// from things the panel cannot change: the text size, the panel's width, and the most it may be
/// tall. Nothing here is measured from the page or the panel. An earlier version was: the page
/// reported its height, the panel took it, the page measured again, and the window never stopped
/// laying itself out (candidate 89).
struct PlayerTimeJumpPlan: Equatable {
    /// The system's title bar over the page: 92 pt at the standard and the largest text size
    /// (candidates 81 and 88, visionOS 27). If a system draws it taller, the pad scrolls.
    static let barHeight: CGFloat = 92
    /// Added under the pad's own 8 pt, so the last row has the 16 pt the sides have.
    static let bottomMargin: CGFloat = 8

    let arrangement: PlayerTimeJumpPad.Arrangement
    let panelHeight: CGFloat

    init(textSize: DynamicTypeSize, panelWidth: CGFloat, maxHeight: CGFloat) {
        let tall = Self.barHeight + PlayerTimeJumpPad.pageHeight(.tall, textSize: textSize)
        let wide = Self.barHeight + PlayerTimeJumpPad.pageHeight(.wide, textSize: textSize)
        if tall <= maxHeight {
            arrangement = .tall
            panelHeight = min(maxHeight, tall + Self.bottomMargin)
        } else if wide <= maxHeight, panelWidth >= PlayerTimeJumpPad.wideMinWidth(textSize: textSize) {
            arrangement = .wide
            panelHeight = min(maxHeight, wide + Self.bottomMargin)
        } else {
            // Neither shows whole: the tall pad scrolls in all the room there is.
            arrangement = .tall
            panelHeight = max(0, maxHeight)
        }
    }
}

extension EnvironmentValues {
    /// Set by the dock panel around the page. Nil anywhere else.
    @Entry var playerTimeJumpPlan: PlayerTimeJumpPlan? = nil
}

struct PlayerTimeJumpPad: View {
    /// `tall` is the pad as it always was: the time and Jump above three columns of keys.
    /// `wide` is for a shallow panel (the dock over the picture leaves about 200 pt): the
    /// time and Jump stay together, beside the same keys in two rows of six.
    enum Arrangement: Equatable { case tall, wide }

    let duration: TimeInterval
    @Binding var entry: PlayerTimeEntry
    var arrangement = Arrangement.tall
    let onJump: (PlayerTimeEntry) -> Void

    // The pad's fixed sizes: the layout below and `PlayerTimeJumpPlan` read the same ones.
    static let pagePadding = CGSize(width: 16, height: 8)
    private static let keySpacing = CGSize(width: 8, height: 6)
    private static let lineSpacing: CGFloat = 2
    private static let tallSpacing: CGFloat = 10
    private static let wideSpacing: CGFloat = 16

    /// The pad's height with the page's padding, from the text size alone. Only the two lines
    /// of the time follow the text size; every key is one tap target tall.
    static func pageHeight(_ arrangement: Arrangement, textSize: DynamicTypeSize) -> CGFloat {
        func keys(_ rows: CGFloat) -> CGFloat { rows * VPSpace.minTapTarget + (rows - 1) * keySpacing.height }
        let time = max(VPSpace.minTapTarget, timeHeight(textSize: textSize))
        let pad = arrangement == .wide ? max(time, keys(2)) : time + tallSpacing + keys(4)
        return pad + 2 * pagePadding.height
    }

    /// The narrowest panel the wide pad is used in: six keys, and the time beside them at the
    /// widest text of its group of sizes.
    static func wideMinWidth(textSize: DynamicTypeSize) -> CGFloat { textSize.isAccessibilitySize ? 780 : 700 }

    private static func timeHeight(textSize: DynamicTypeSize) -> CGFloat {
        #if canImport(UIKit)
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(textSize))
        func line(_ style: UIFont.TextStyle) -> CGFloat {
            UIFont.preferredFont(forTextStyle: style, compatibleWith: traits).lineHeight.rounded(.up)
        }
        return line(.title2) + lineSpacing + line(.caption1)
        #else
        return VPSpace.minTapTarget
        #endif
    }

    private var wide: Bool { arrangement == .wide }
    private enum Key: Hashable { case digit(Int), clear, delete }
    /// Digits run on from 9 to 0 in the wide pad, like a keyboard's number row; the tall pad
    /// keeps the telephone order.
    private var rows: [[Key]] {
        wide ? [[1, 2, 3, 4, 5, 6].map(Key.digit), [.digit(7), .digit(8), .digit(9), .digit(0), .clear, .delete]]
            : [[1, 2, 3].map(Key.digit), [4, 5, 6].map(Key.digit), [7, 8, 9].map(Key.digit), [.clear, .digit(0), .delete]]
    }

    private var valid: Bool {
        guard let elapsed = entry.elapsed else { return false }
        return PlayerTimelineReadout.hasUsableDuration(duration) && elapsed < duration
    }

    // Reserve both baselines. Changing from a short time to a correction
    // hint must not move the keys while a viewer is entering digits. Beside the keys the
    // time also reserves its longest text's width (`widest`), for the same reason; the hint
    // takes the width the time gives it.
    private func line(_ text: String, font: Font, widest: String = "0") -> some View {
        Text(verbatim: wide ? widest : "0").hidden()
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            .overlay(alignment: .leading) {
                Text(verbatim: text).lineLimit(1).minimumScaleFactor(0.65)
            }
            .font(font)
    }

    var body: some View {
        let hint = entry.hint(duration: duration)
        let stack = wide ? AnyLayout(HStackLayout(spacing: Self.wideSpacing))
            : AnyLayout(VStackLayout(spacing: Self.tallSpacing))
        stack {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: Self.lineSpacing) {
                    line(entry.label, font: .title2.weight(.semibold).monospacedDigit(), widest: "00:00:00")
                        .opacity(entry.digits.isEmpty ? 0.6 : 1)
                    line(hint, font: .caption)
                        .foregroundStyle(.white.opacity(0.8))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Destination: \(entry.label), \(hint)")
                .accessibilityIdentifier("player.jump.time")
                Button {
                    if valid { onJump(entry) }
                } label: {
                    Text("Jump").font(.headline).fixedSize()
                        .foregroundStyle(valid ? VPColor.void : Color.white.opacity(0.65))
                        .padding(.horizontal, 14)
                        .frame(minWidth: VPSpace.minTapTarget, minHeight: VPSpace.minTapTarget)
                        .background(.white.opacity(valid ? 0.96 : 0.12), in: VPPillShape())
                        .contentShape(VPPillShape())
                }
                .disabled(!valid)
                .accessibilityLabel("Jump to \(entry.label)")
                .accessibilityIdentifier("player.jump.confirm")
            }
            .fixedSize(horizontal: wide, vertical: false)
            VStack(spacing: Self.keySpacing.height) {
                ForEach(rows, id: \.self) { row in
                    HStack(spacing: Self.keySpacing.width) {
                        ForEach(row, id: \.self) { button($0) }
                    }
                }
            }
        }
        .foregroundStyle(.white)
    }

    @ViewBuilder private func button(_ key: Key) -> some View {
        switch key {
        case .digit(let number):
            self.key(String(number), enabled: entry.digits.count < 6) {
                Text(String(number)).monospacedDigit()
            } action: { entry.append(number) }
        case .clear:
            self.key("clear", enabled: !entry.digits.isEmpty) {
                Image(systemName: "xmark.circle").accessibilityLabel("Clear time")
            } action: { entry = .init() }
        case .delete:
            self.key("delete", enabled: !entry.digits.isEmpty) {
                Image(systemName: "delete.left").accessibilityLabel("Delete last digit")
            } action: { entry.delete() }
        }
    }

    private func key<Content: View>(_ name: String, enabled: Bool, @ViewBuilder label: () -> Content,
                                    action: @escaping () -> Void) -> some View {
        Button(action: action) {
            label()
                .font(.title3.weight(.medium))
                .opacity(enabled ? 1 : 0.4)
                .frame(minWidth: VPSpace.minTapTarget, maxWidth: .infinity, minHeight: VPSpace.minTapTarget)
                .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 16))
                .contentShape(.rect(cornerRadius: 16))
                #if os(visionOS)
                .hoverEffect(.highlight)
                #endif
        }
        .disabled(!enabled)
        .accessibilityIdentifier("player.jump.\(name)")
    }
}

struct PlayerTimeJumpPage: View {
    let visit: PlayerTimeJumpVisit
    let onJump: (PlayerTimeEntry) -> Bool
    let onBack: () -> Void
    let onClose: () -> Void
    @State private var entry = PlayerTimeEntry()
    @State private var expired = false
    @Environment(\.playerTimeJumpPlan) private var plan

    private func pad(_ arrangement: PlayerTimeJumpPad.Arrangement) -> some View {
        PlayerTimeJumpPad(duration: visit.timeline.duration, entry: $entry, arrangement: arrangement) { entry in
            if !onJump(entry) { expired = true }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, PlayerTimeJumpPad.pagePadding.width).padding(.vertical, PlayerTimeJumpPad.pagePadding.height)
    }

    var body: some View {
        Group {
            if expired {
                ScrollView {
                    Text("The timeline changed. Reopen Jump to Time to try again.").padding()
                }
                .scrollBounceBehavior(.basedOnSize)
            } else if let plan {
                // In a dock panel, already sized for this pad. It scrolls only if the system's
                // title bar turns out taller than the plan's, so no key can be out of reach.
                ScrollView { pad(plan.arrangement) }.scrollBounceBehavior(.basedOnSize)
            } else {
                // Every key shows without scrolling wherever a whole pad fits: the tall pad
                // first, then the wide one (the dock over the picture cut the tall pad after
                // its second row at every text size). Scrolling is what is left for a panel
                // too small for both.
                ViewThatFits {
                    pad(.tall)
                    pad(.wide)
                    ScrollView { pad(.tall) }.scrollBounceBehavior(.basedOnSize)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .navigationTitle(visit.timeline.episodeInterval == nil ? "Jump to Time" : "Jump in Episode")
        #if !os(macOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            if visit.fromTools {
                ToolbarItem(placement: .cancellationAction) {
                    Button(action: onBack) { Label("Back to Player Tools", systemImage: "chevron.left") }
                        .buttonStyle(VPBarButtonStyle())
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button(action: onClose) {
                    Label(PlayerCinematicChromePolicy.closeMenuTitle, systemImage: PlayerCinematicChromePolicy.closeMenuIconName)
                }
                .buttonStyle(VPBarButtonStyle())
            }
        }
    }
}
