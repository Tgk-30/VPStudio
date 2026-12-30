import SwiftUI

/// Match dialogue on the source clock. Freeze the mark, not the movie:
/// the viewer can take their time finding the right line.
struct PlayerCaptionMatch {
    struct Context: Equatable {
        let owner: ObjectIdentifier
        let selection: VPPlayerEngine.ExternalSubtitleTimingSelection
        let revision: UInt64
        let interval: Range<TimeInterval>?
        let override: Int?
    }

    struct Line {
        let text: String
        let milliseconds: Int
    }

    struct Receipt {
        let context: Context
        fileprivate let menuID: UUID?
        let previous: Int?
    }

    let context: Context
    private let menuID: UUID?
    let lines: [Line]
    let initialIndex: Int

    private init(source: SubtitleCueTimeline, context: Context, menuID: UUID?, mark: TimeInterval, offset: Int) {
        self.context = context
        self.menuID = menuID
        // File order can differ from dialogue order, especially with
        // overlapping signs. A stable sort keeps simultaneous cues together.
        let matches = source.cues.compactMap { cue -> Line? in
            guard context.interval?.contains(cue.startTime) != false,
                  let milliseconds = Self.correction(for: cue, at: mark) else { return nil }
            let text = cue.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : Line(text: text, milliseconds: milliseconds)
        }.sorted { $0.milliseconds < $1.milliseconds }
        lines = matches
        initialIndex = matches.indices.min {
            abs(matches[$0].milliseconds - offset) < abs(matches[$1].milliseconds - offset)
        } ?? 0
    }

    static func correction(for cue: SubtitleParser.SubtitleCue, at mark: TimeInterval) -> Int? {
        guard mark.isFinite, mark >= 0, cue.startTime.isFinite, cue.startTime >= 0,
              cue.endTime > cue.startTime else { return nil }
        let raw = (cue.startTime - mark) * 1_000
        let low = PlayerSubtitleSyncPolicy.minimumMilliseconds
        let high = PlayerSubtitleSyncPolicy.maximumMilliseconds
        guard raw >= Double(low) - 0.000_001, raw <= Double(high) + 0.000_001 else { return nil }
        // Caption lookup uses [start, end). Pick the first representable
        // millisecond actually in the cue, not a rounded value just before it.
        var ms = max(low, Int(raw.rounded(.down)))
        if mark + Double(ms) / 1_000 < cue.startTime { ms += 1 }
        let shifted = mark + Double(ms) / 1_000
        guard ms <= high, shifted >= cue.startTime, shifted < cue.endTime else { return nil }
        return ms
    }

    /// The room picker lives on the engine. It must not retain its owner,
    /// and an old menu must not be able to edit a replacement selection.
    struct Access {
        let selection: VPPlayerEngine.ExternalSubtitleTimingSelection
        private(set) var menuID: UUID?
        private weak var engine: VPPlayerEngine?
        private let clock: @MainActor () -> TimeInterval?
        private var isAvailable: @MainActor () -> Bool

        init(engine: VPPlayerEngine, selection: VPPlayerEngine.ExternalSubtitleTimingSelection, menuID: UUID? = nil,
             clock: @escaping @MainActor () -> TimeInterval? = { nil },
             isAvailable: @escaping @MainActor () -> Bool) {
            self.engine = engine
            self.selection = selection
            self.menuID = menuID
            self.clock = clock
            self.isAvailable = isAvailable
        }

        func restricted(to menuID: UUID, while ownsMenu: @escaping @MainActor () -> Bool) -> Self {
            var result = self
            result.menuID = menuID
            result.isAvailable = { ownsMenu() && isAvailable() }
            return result
        }

        @MainActor func mark() -> PlayerCaptionMatch? {
            guard isAvailable(), let engine else { return nil }
            let time = clock() ?? engine.currentTime
            guard time.isFinite, time >= 0, engine.duration <= 0 || time < engine.duration,
                  let source = engine.subtitleMatchSource(for: selection), source.context.interval?.contains(time) != false,
                  let timing = engine.externalSubtitleTiming(for: selection) else { return nil }
            return PlayerCaptionMatch(source: source.timeline, context: source.context, menuID: menuID,
                                      mark: time, offset: timing.milliseconds)
        }

        @MainActor func apply(_ match: PlayerCaptionMatch, index: Int) -> Receipt? {
            guard menuID == match.menuID, match.lines.indices.contains(index), isAvailable(), let engine,
                  engine.subtitleMatchSource(for: selection)?.context == match.context,
                  engine.setExternalSubtitleTiming(match.lines[index].milliseconds, for: selection),
                  let updated = engine.subtitleMatchSource(for: selection) else { return nil }
            return Receipt(context: updated.context, menuID: menuID, previous: match.context.override)
        }

        @MainActor func undo(_ receipt: Receipt) -> Bool {
            guard menuID == receipt.menuID, isAvailable(), let engine,
                  engine.subtitleMatchSource(for: selection)?.context == receipt.context else { return false }
            return engine.setExternalSubtitleTiming(receipt.previous, for: selection)
        }
    }
}

struct PlayerCaptionMarkButton: View {
    let mark: () -> Void
    @Environment(\.vpLanguage) private var language

    var body: some View {
        Button(action: mark) {
            VStack(spacing: 1) {
                Label(PlayerDockText.text("Match a line", language), systemImage: "text.quote")
                    .font(.callout.weight(.semibold))
                Text(PlayerDockText.text("Tap as the line starts", language))
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.8))
            }
            .lineLimit(1)
            .minimumScaleFactor(0.65)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget)
            .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
            .contentShape(.rect(cornerRadius: VPRadius.control))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Match a subtitle line")
        .accessibilityHint("Tap when the dialogue starts, then choose the matching line. The movie won't move.")
        .accessibilityIdentifier("player.captions.match.mark")
        #if os(visionOS)
        .hoverEffect(.highlight)
        #endif
    }
}

enum PlayerCaptionMatchStep {
    case manual
    case choose(PlayerCaptionMatch, Int)
    case matched(PlayerCaptionMatch.Receipt)
    case unavailable
}

/// In-place replacement keeps the dock, timing sheet and room controls on
/// their existing navigation paths. No separate sheet over the picture.
struct PlayerCaptionMatchTools<Manual: View>: View {
    let access: PlayerCaptionMatch.Access?
    var compact = false
    @State var step: PlayerCaptionMatchStep = .manual
    @ViewBuilder let manual: (PlayerCaptionMarkButton?) -> Manual

    var body: some View {
        if let access {
            switch step {
            case .manual:
                manual(PlayerCaptionMarkButton { mark(access) })
            default:
                editor(access)
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("player.captions.match.editor")
            }
        } else {
            manual(nil)
        }
    }

    private func mark(_ access: PlayerCaptionMatch.Access) {
        guard let match = access.mark() else { step = .unavailable; return }
        step = .choose(match, match.initialIndex)
    }

    private func editor(_ access: PlayerCaptionMatch.Access) -> some View {
        VStack(spacing: 4) {
            switch step {
            case .choose(let match, let index):
                if match.lines.indices.contains(index) {
                    let line = match.lines[index]
                    HStack(spacing: 8) {
                        action("Cancel") { step = .manual }
                        Text("\(index + 1) / \(match.lines.count)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.76))
                            .lineLimit(1).minimumScaleFactor(0.7)
                            .accessibilityLabel("Line \(index + 1) of \(match.lines.count)")
                        action("Mark again") { mark(access) }
                    }
                    .dynamicTypeSize(...(compact ? DynamicTypeSize.accessibility1 : .accessibility5))
                    dialogue(line.text)
                        .id(index)
                    HStack(spacing: 6) {
                        arrow(previous: true, enabled: index > 0) { step = .choose(match, index - 1) }
                        Button {
                            if let receipt = access.apply(match, index: index) {
                                step = .matched(receipt)
                            } else {
                                step = .unavailable
                            }
                        } label: {
                            VStack(spacing: 1) {
                                Text("Match").font(.callout.weight(.bold))
                                Text(PlayerSubtitleSyncPolicy.shortEffect(line.milliseconds))
                                    .font(.caption.monospacedDigit())
                            }
                            .dynamicTypeSize(...(compact ? DynamicTypeSize.accessibility1 : .accessibility5))
                            .lineLimit(1).minimumScaleFactor(0.5)
                            .padding(.horizontal, 10)
                            .frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget)
                            .foregroundStyle(.black)
                            .background(.white, in: RoundedRectangle(cornerRadius: VPRadius.card, style: .continuous))
                            .contentShape(.rect(cornerRadius: VPRadius.card))
                        }
                        .accessibilityLabel("Match this line")
                        .accessibilityValue(PlayerSubtitleSyncPolicy.describeEffect(line.milliseconds))
                        .accessibilityHint("Adjusts just this track, not the title default.")
                        .accessibilityIdentifier("player.captions.match.apply")
                        #if os(visionOS)
                        .hoverEffect(.highlight)
                        #endif
                        arrow(previous: false, enabled: index + 1 < match.lines.count) {
                            step = .choose(match, index + 1)
                        }
                    }
                } else {
                    message("No lines start within 10 seconds.")
                    HStack {
                        action("Cancel") { step = .manual }
                        action("Mark again") { mark(access) }
                    }
                }
            case .matched(let receipt):
                message("Matched this track")
                Text(PlayerSubtitleSyncPolicy.describeEffect(receipt.context.override ?? 0))
                    .font(.callout.monospacedDigit())
                    .lineLimit(1).minimumScaleFactor(0.65)
                    .padding(.horizontal, 8)
                HStack {
                    action("Undo") { step = access.undo(receipt) ? .manual : .unavailable }
                    action("Done") { step = .manual }
                }
            case .unavailable:
                message("Timing changed. Mark the line again.")
                action("Back") { step = .manual }
            case .manual:
                EmptyView()
            }
        }
    }

    private func dialogue(_ value: String) -> some View {
        let line = Text(verbatim: value)
            .font(.body.weight(.medium))
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .fixedSize(horizontal: false, vertical: true)
        // A long multi-speaker cue must not push Match or Cancel out of reach.
        return ViewThatFits(in: .vertical) {
            line
            if compact { line.dynamicTypeSize(...DynamicTypeSize.xxLarge) }
            ScrollView { line }
                .scrollIndicators(.visible)
        }
        .padding(.horizontal, 8)
        .frame(height: compact ? 60 : 112)
        .accessibilityLabel(value)
        .accessibilityIdentifier("player.captions.match.line")
    }

    private func message(_ value: String) -> some View {
        Text(verbatim: value)
            .font(.body.weight(.medium))
            .multilineTextAlignment(.center)
            .lineLimit(compact ? 3 : nil)
            .minimumScaleFactor(0.65)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity)
            .frame(height: compact ? 60 : nil)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("player.captions.match.line")
    }

    private func action(_ label: LocalizedStringKey, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Text(label)
                .font(.callout.weight(.medium))
                .lineLimit(1).minimumScaleFactor(0.6)
                .padding(.horizontal, 4)
                .frame(minWidth: VPSpace.minTapTarget, maxWidth: .infinity, minHeight: VPSpace.minTapTarget)
                .contentShape(Rectangle())
        }
        #if os(visionOS)
        .hoverEffect(.highlight)
        #endif
    }

    private func arrow(previous: Bool, enabled: Bool, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Image(systemName: previous ? "chevron.backward" : "chevron.forward")
                .font(.body.weight(.semibold))
                .frame(width: VPSpace.minTapTarget, height: VPSpace.minTapTarget)
                .background(.white.opacity(0.12), in: VPPillShape())
                .contentShape(VPPillShape())
        }
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
        .accessibilityLabel(previous ? "Previous line" : "Next line")
        #if os(visionOS)
        .hoverEffect(.highlight)
        #endif
    }
}
