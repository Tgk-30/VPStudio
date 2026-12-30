import SwiftUI

/// Use the same range as the seek bar. A combined file can have hours of
/// video after the current episode, and a confirmed end can precede duration.
struct PlayerSpeedEstimates: Equatable {
    let remaining: TimeInterval

    init?(timeline: PlayerEpisodeTimeline, position: TimeInterval, ended: Bool) {
        guard !ended, position.isFinite, position >= 0,
              PlayerTimelineReadout.hasUsableDuration(timeline.duration) else { return nil }
        remaining = timeline.duration - timeline.elapsed(at: position)
        guard remaining > 0 else { return nil }
    }

    func estimate(at rate: Float) -> Duration? {
        guard rate.isFinite, rate > 0 else { return nil }
        let seconds = remaining / Double(rate)
        // Sub-minute estimates get a separate label, never "0 min".
        if seconds < 60 { return .seconds(seconds) }
        guard let rounded = Int(exactly: (seconds / 60).rounded(.up) * 60) else { return nil }
        return .seconds(rounded)
    }
}

struct PlayerDockSpeedChoices: View {
    enum Layout { case grid, strip }
    /// The dock's compact strip: nine equal chips in one row (two when narrower) and one
    /// time-left line for the selected speed (journey J44).
    static let chipWidth: CGFloat = 68
    static let stripWidth: CGFloat = 9 * chipWidth + 8 * 6 + 32

    let engine: VPPlayerEngine
    var layout: Layout = .grid
    let episodeInterval: Range<TimeInterval>?
    let onSelect: (Float) -> Void
    @ScaledMetric(relativeTo: .headline) private var columnWidth: CGFloat = 82
    @Environment(\.dynamicTypeSize) private var typeSize
    /// At the largest sizes a chip grows with the text so no rate is cut ("0.2…" on 69).
    @ScaledMetric(relativeTo: .headline) private var scaledChipWidth: CGFloat = 60

    var stripChipWidth: CGFloat {
        typeSize.isAccessibilitySize ? max(Self.chipWidth, scaledChipWidth) : Self.chipWidth
    }

    /// Chips per row at the largest sizes, within the strip's width.
    static func chipsPerRow(chipWidth: CGFloat) -> Int {
        max(1, min(9, Int((stripWidth - 32 + 6) / (chipWidth + 6))))
    }

    private var estimates: PlayerSpeedEstimates? {
        let position = engine.currentTime
        let timeline = PlayerEpisodeTimeline(sourceDuration: engine.duration, sourceTime: position,
            episodeInterval: episodeInterval, completedEpisodeBoundary: engine.completedEpisodeBoundary)
        return .init(timeline: timeline, position: position, ended: engine.hasPlaybackEnded)
    }

    var body: some View {
        if layout == .strip { strip } else { grid }
    }

    private var strip: some View {
        let snapshot = estimates
        let speeds = PlayerControlPreferences.playbackSpeeds
        return VStack(alignment: .leading, spacing: 10) {
            if typeSize.isAccessibilitySize {
                // As many whole chips per row as fit; rows as needed, the panel scrolls if it must.
                let perRow = Self.chipsPerRow(chipWidth: stripChipWidth)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(stride(from: 0, to: speeds.count, by: perRow)), id: \.self) { start in
                        HStack(spacing: 6) { chips(Array(speeds[start..<min(start + perRow, speeds.count)])) }
                    }
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) { chips(speeds) }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) { chips(Array(speeds.prefix(5))) }
                        HStack(spacing: 6) { chips(Array(speeds.dropFirst(5))) }
                    }
                }
            }
            if let selected = snapshot?.estimate(at: engine.playbackRate) {
                let speed = PlaybackStartDefaults.speedLabel(engine.playbackRate)
                Label(selected < .seconds(60) ? "Less than a minute left at \(speed)"
                      : "About \(selected.formatted(.units(allowed: [.hours, .minutes], width: .narrow))) left at \(speed)",
                      systemImage: "clock")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white.opacity(0.82))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("player.speed.timeLeft")
            }
        }
    }

    private func chips(_ rates: [Float]) -> some View {
        ForEach(rates, id: \.self) { rate in
            Button { onSelect(rate) } label: {
                PlayerSpeedTile(rate: rate, selected: engine.playbackRate == rate, estimate: nil)
                    .equatable()
                    .frame(width: stripChipWidth)
                    #if os(visionOS)
                    .hoverEffect(.highlight)
                    #endif
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(engine.playbackRate == rate ? .isSelected : [])
            .accessibilityIdentifier("player.speed.\(rate)")
        }
    }

    private var grid: some View {
        let snapshot = estimates
        return VStack(spacing: 14) {
            if snapshot != nil {
                Label("Estimated time left", systemImage: "clock")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white.opacity(0.82))
                    .fixedSize(horizontal: false, vertical: true)
            }
            ViewThatFits(in: .horizontal) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                    choices(snapshot)
                }
                .frame(minWidth: min(columnWidth, 118) * 3 + 16)
                // Player Tools can be narrower than the dock popover.
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 2), spacing: 8) {
                    choices(snapshot)
                }
            }
        }
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
    }

    private func choices(_ estimates: PlayerSpeedEstimates?) -> some View {
        ForEach(PlayerControlPreferences.playbackSpeeds, id: \.self) { rate in
            Button { onSelect(rate) } label: {
                PlayerSpeedTile(rate: rate, selected: engine.playbackRate == rate,
                    estimate: estimates?.estimate(at: rate))
                    .equatable()
                    #if os(visionOS)
                    .hoverEffect(.highlight)
                    #endif
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(engine.playbackRate == rate ? .isSelected : [])
            .accessibilityIdentifier("player.speed.\(rate)")
        }
    }
}

struct PlayerSpeedTile: View, Equatable {
    let rate: Float
    let selected: Bool
    let estimate: Duration?

    private var timeLeft: String? {
        guard let estimate else { return nil }
        return estimate < .seconds(60) ? String(localized: "<1 min")
            : estimate.formatted(.units(allowed: [.hours, .minutes], width: .narrow))
    }

    private var spokenTime: String {
        guard let estimate else { return "" }
        if estimate < .seconds(60) { return String(localized: "Less than one minute left") }
        let time = estimate.formatted(.units(allowed: [.hours, .minutes], width: .wide))
        return String(localized: "About \(time) left")
    }

    var body: some View {
        VStack(spacing: 3) {
            let speed = PlaybackStartDefaults.speedLabel(rate)
            // Keep both baselines stable even as the estimate gets shorter.
            // At very large sizes prioritize the complete rate over the check.
            line(.headline) {
                ViewThatFits(in: .horizontal) {
                    if selected {
                        HStack(spacing: 4) {
                            Image(systemName: "checkmark").font(.caption.bold())
                            Text(speed)
                        }
                        .fixedSize()
                    }
                    Text(speed).underline(selected)
                }
            }
            if let timeLeft {
                line(.subheadline.weight(.medium)) { Text(timeLeft) }
                    .opacity(selected ? 0.8 : 0.76)
            }
        }
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .padding(.vertical, 8)
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget)
        .foregroundStyle(Color.white)
        // The chosen speed is the plum selection (J48), not a white fill (candidate 69).
        .background {
            if selected {
                VPNavSelectionBackground(isSelected: true, shape: RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
            } else {
                RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous).fill(.white.opacity(0.09))
            }
        }
        .contentShape(.rect(cornerRadius: VPRadius.control))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(rate == 1 ? Text("Normal speed") : Text("\(rate, specifier: "%g") times"))
        .accessibilityValue(spokenTime)
    }

    private func line<Content: View>(_ font: Font, @ViewBuilder content: () -> Content) -> some View {
        Text("0").hidden()
            .frame(maxWidth: .infinity)
            .overlay(content: content)
            .font(font)
    }
}
