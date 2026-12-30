import SwiftUI

/// The title's embedded timing and a loaded track's temporary override
/// have different reset destinations. Never promote a track edit here.
struct PlayerDockSubtitleTiming {
    struct Target: Equatable {
        let id: PlayerDockSubtitles.Choice.ID
        let revision: UInt64

        init?(choices: [PlayerDockSubtitles.Choice], revision: UInt64) {
            let selected = choices.filter(\.selected)
            guard selected.count == 1, let choice = selected.first else { return nil }
            if case .bitmap = choice.id { return nil }
            id = choice.id
            self.revision = revision
        }
    }

    enum Scope: Equatable {
        case title, session, track(usesTitleDefault: Bool)

        var label: String {
            switch self {
            case .title: "This title"
            case .session: "This session"
            case .track: "This track only"
            }
        }
    }

    enum Action: Equatable {
        case earlier, later, reset, retry(UUID)

        var delta: Int {
            switch self {
            case .earlier: PlayerSubtitleSyncPolicy.fineStepMilliseconds
            case .later: -PlayerSubtitleSyncPolicy.fineStepMilliseconds
            case .reset, .retry: 0
            }
        }
    }

    let target: Target
    let track: String
    let milliseconds: Int
    let scope: Scope
    var state: IndexedSubtitleTimingLoadState = .idle
    var match: PlayerCaptionMatch.Access? = nil
    let perform: @MainActor (Action) -> Void

    var reading: String {
        PlayerSubtitleSyncPolicy.shortEffect(milliseconds)
    }

    /// Why no line can be matched, in the place of the button that would do it. Only a loaded file has its
    /// lines ready to choose from; it waits while the video is still opening.
    var matchWait: String? {
        guard match == nil else { return nil }
        if case .loaded = target.id { return "Getting ready" }
        return "Only for subtitle files"
    }

    var restoresTitle: Bool {
        if case .track = scope { return true }
        return false
    }

    var canReset: Bool {
        if case .track(let usesTitleDefault) = scope { return !usesTitleDefault }
        return milliseconds != 0
    }

    /// Resolve against the live value, not a potentially older button render.
    /// Nil removes a track override; explicit zero is a real correction.
    static func apply(_ action: Action, current: Int, scope: Scope, change: (Int?) -> Void) {
        switch action {
        case .earlier, .later:
            let next = PlayerSubtitleSyncPolicy.adjusted(current, by: action.delta)
            if next != current { change(next) }
        case .reset:
            if case .track(let usesTitleDefault) = scope {
                if !usesTitleDefault { change(nil) }
            } else if current != 0 {
                change(0)
            }
        case .retry: break
        }
    }
}

struct PlayerDockSubtitleSyncPage: View {
    let timing: PlayerDockSubtitleTiming
    let back: () -> Void
    let close: () -> Void
    @Environment(\.vpLanguage) private var language

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 4) {
                headerButton("chevron.backward", title: "Back to subtitles", action: back)
                ViewThatFits(in: .horizontal) {
                    Text("Subtitle Sync").fixedSize()
                    Text("Sync").fixedSize()
                }
                .font(.headline)
                .frame(maxWidth: .infinity)
                .accessibilityAddTraits(.isHeader)
                headerButton("xmark", title: "Close subtitles", action: close)
            }
            PlayerCaptionMatchTools(access: timing.match, compact: true) { mark in
                VStack(spacing: 0) {
                    Text(mark == nil ? "\(timing.track) · \(timing.scope.label)" : timing.track)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                    reading
                }
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                .frame(height: VPSpace.minTapTarget)
                if let mark {
                    mark
                } else {
                    // Keep the nudge targets in place while an indexed cue reloads.
                    status
                        .font(.callout)
                        .frame(height: VPSpace.minTapTarget)
                }
                HStack(spacing: 8) {
                    nudge(earlier: true)
                    reset
                    nudge(earlier: false)
                }
            }
        }
        .padding(.bottom, 4)
        .accessibilityIdentifier("player.dock.subtitles.syncPage")
    }

    private var reading: some View {
        Text(timing.reading)
            .font(.title.weight(.semibold).monospacedDigit())
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .accessibilityLabel("Subtitle timing")
            .accessibilityValue(timing.reading)
    }

    @ViewBuilder
    private var status: some View {
        switch timing.state {
        case .idle:
            VStack(spacing: 1) {
                Text(PlayerDockText.text("Match a line", language))
                Text(PlayerDockText.text(timing.matchWait ?? "", language)).font(.caption)
            }
            .foregroundStyle(.white.opacity(0.76))
            .lineLimit(1).minimumScaleFactor(0.65)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("player.dock.subtitles.matchWait")
        case .loading:
            Label("Loading subtitles…", systemImage: "hourglass")
                .lineLimit(1).minimumScaleFactor(0.7)
        case .failed(let id):
            Button { timing.perform(.retry(id)) } label: {
                Label("Retry subtitles", systemImage: "arrow.clockwise")
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .padding(.horizontal, 12)
                    .frame(minHeight: VPSpace.minTapTarget)
                    .background(.white.opacity(0.12), in: VPPillShape())
                    .contentShape(VPPillShape())
            }
            .accessibilityHint("Adjusted subtitles couldn’t load. Try again without moving the video.")
            .accessibilityIdentifier("player.dock.subtitles.retry")
            #if os(visionOS)
            .hoverEffect(.highlight)
            #endif
        }
    }

    private func headerButton(_ symbol: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .frame(width: 40, height: 40)
                .background(.white.opacity(0.10), in: VPPillShape())
                .frame(width: VPSpace.minTapTarget, height: VPSpace.minTapTarget)
                .contentShape(VPPillShape())
        }
        .accessibilityLabel(title)
        #if os(visionOS)
        .hoverEffect(.highlight)
        #endif
    }

    private func nudge(earlier: Bool) -> some View {
        let action: PlayerDockSubtitleTiming.Action = earlier ? .earlier : .later
        let delta = action.delta
        let enabled = PlayerSubtitleSyncPolicy.canAdjust(timing.milliseconds, by: delta)
        return Button { timing.perform(action) } label: {
            VStack(spacing: 2) {
                Text(earlier ? "Earlier" : "Later").font(.callout.weight(.semibold))
                Text("0.1s").font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.76))
            }
            .lineLimit(1).minimumScaleFactor(0.7)
            .padding(.horizontal, 6)
            .padding(.vertical, 6)
            .frame(minWidth: VPSpace.minTapTarget, maxWidth: .infinity, minHeight: VPSpace.minTapTarget)
            .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
            .contentShape(.rect(cornerRadius: VPRadius.control))
        }
        .buttonRepeatBehavior(.enabled)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.5)
        .accessibilityLabel(PlayerSubtitleSyncPolicy.nudgeLabel(deltaMilliseconds: delta))
        .accessibilityValue(timing.reading)
        .accessibilityHint("Hold to keep adjusting.")
        .accessibilityIdentifier(earlier ? "player.dock.subtitles.earlier" : "player.dock.subtitles.later")
        #if os(visionOS)
        .hoverEffect(.highlight)
        #endif
    }

    private var reset: some View {
        Button { timing.perform(.reset) } label: {
            VStack(spacing: 3) {
                Image(systemName: "arrow.counterclockwise").font(.callout.weight(.medium))
                Text(timing.restoresTitle ? "Default" : "Reset").font(.caption)
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .padding(.horizontal, 4)
            }
            .frame(minWidth: VPSpace.minTapTarget, maxWidth: .infinity, minHeight: VPSpace.minTapTarget)
            .contentShape(Rectangle())
        }
        .disabled(!timing.canReset)
        .opacity(timing.canReset ? 1 : 0.5)
        .accessibilityLabel(timing.restoresTitle ? "Use title timing for this track" : "Reset subtitle timing to zero")
        .accessibilityIdentifier("player.dock.subtitles.reset")
        #if os(visionOS)
        .hoverEffect(.highlight)
        #endif
    }
}
