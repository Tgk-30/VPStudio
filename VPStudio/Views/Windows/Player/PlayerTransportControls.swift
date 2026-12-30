import AVFoundation
import SwiftUI

struct PlayerRepeatControls: View {
    let engine: VPPlayerEngine
    let episode: Range<Double>?
    let available: Bool
    let onRepeat: () -> Void

    var body: some View {
        let tools = engine.transportTools
        let source = tools.source
        let clock = PlayerEpisodeTimeline(sourceDuration: engine.duration, sourceTime: engine.currentTime,
                                          episodeInterval: episode)
        let end = clock.episodeInterval?.upperBound ?? clock.sourceDuration
        let ready = available && !engine.hasPlaybackEnded && engine.currentTime.isFinite
            && engine.currentTime >= 0 && end.isFinite && end > 0
        VStack(alignment: .leading, spacing: 8) {
            Text("Repeat").font(.headline)
            action("Off", selected: tools.mode == .off, source: source) { tools.clear() }
            action("Repeat Title", selected: tools.mode == .title, source: source) {
                tools.repeatTitle()
                onRepeat()
            }
            .disabled(!ready)
            action("Mark A", value: tools.mode.a.map { clock.elapsed(at: $0).formattedDuration }, source: source) {
                tools.markA(at: engine.currentTime, duration: end)
            }
            .disabled(!ready || engine.currentTime + 1 > end)
            action("Mark B", value: tools.mode.b.map { clock.elapsed(at: $0).formattedDuration }, source: source) {
                tools.markB(at: engine.currentTime, duration: end)
                if tools.mode.repeats { onRepeat() }
            }
            .disabled(!ready || !tools.canMarkB(at: engine.currentTime, duration: end))
            if tools.mode.a != nil {
                if tools.mode.b == nil {
                    Text("Mark B at least one second after A.").font(.callout).foregroundStyle(.secondary)
                }
                action("Clear A–B", source: source) { tools.clear() }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func action(_ title: LocalizedStringKey, value: String? = nil, selected: Bool = false,
                        source: UUID, perform: @escaping () -> Void) -> some View {
        Button {
            guard source == engine.transportTools.source else { return }
            perform()
        } label: {
            HStack {
                Text(title).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if let value { Text(value).monospacedDigit().fixedSize(horizontal: false, vertical: true) }
                if selected { Image(systemName: "checkmark") }
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 60)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct PlayerRepeatRail: View {
    let tools: PlayerTransportTools
    let clock: PlayerEpisodeTimeline

    var body: some View {
        GeometryReader { proxy in
            if let a = tools.mode.a, clock.duration > 0, clock.duration.isFinite,
               clock.containsChapter(at: a) {
                let width = proxy.size.width
                let x = width * clock.elapsed(at: a) / clock.duration
                if let b = tools.mode.b {
                    let y = width * clock.elapsed(at: b) / clock.duration
                    Capsule().fill(.yellow.opacity(0.8)).frame(width: max(0, y - x), height: 5)
                        .position(x: (x + y) / 2, y: proxy.size.height / 2)
                    mark("B", at: y, in: proxy.size, above: false)
                }
                mark("A", at: x, in: proxy.size, above: true)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func mark(_ label: String, at x: CGFloat, in size: CGSize, above: Bool) -> some View {
        ZStack {
            Capsule().fill(.yellow).frame(width: 3, height: 18)
                .position(x: x, y: size.height / 2)
            Text(label).font(.system(size: 12, weight: .bold)).foregroundStyle(.black)
                .frame(width: 16, height: 16).background(.yellow, in: Circle())
                .position(x: min(max(x, 8), max(8, size.width - 8)), y: size.height / 2 + (above ? -14 : 14))
        }
    }
}

extension VPPlayerEngine {
    /// Real step notifications can be smaller than the periodic clock threshold.
    func publishPausedFrameTime(_ item: AVPlayerItem, player: AVPlayer) {
        guard !transportTools.aligningSystemStep, player.currentItem === item,
              player.timeControlStatus == .paused else { return }
        let position = item.currentTime().seconds
        guard position.isFinite, position >= 0 else { return }
        transportTools.pausedJump(for: ObjectIdentifier(item), to: position)
        currentTime = position
        updateSubtitleText(at: position)
    }
}

struct PlayerFrameControls: View {
    let engine: VPPlayerEngine
    let session: VPPlaybackSession?
    let player: AVPlayer?
    let episode: Range<Double>?
    let available: Bool
    var usesNativePlayerSurface = false
    let seek: (Double) -> Void

    /// nil leaves the original controls alone, including capability reasons.
    var systemFramePreparation: PlayerTransportTools.FramePreparation? {
        guard usesNativePlayerSurface, session == nil else { return nil }
        if engine.transportTools.systemFrameRequest != nil { return .preparing }
        guard available, !engine.isPlaybackRequested,
              !engine.isPlaying, !engine.hasPlaybackEnded, engine.duration.isFinite, engine.duration > 0,
              let player, player.timeControlStatus == .paused, let item = player.currentItem,
              item.status == .readyToPlay, item.canStepForward || item.canStepBackward else { return nil }
        guard item.outputs.contains(where: { $0 is AVPlayerItemVideoOutput }) else { return .notPrepared }
        return engine.transportTools.preparation(for: ObjectIdentifier(item), at: item.currentTime().seconds)
    }

    var systemFramePreparationError: String? { engine.transportTools.systemFramePreparationError }

    @discardableResult
    func prepareSystemFrame(source: UUID) -> Bool {
        let tools = engine.transportTools
        guard tools.source == source, systemFramePreparation == .notPrepared,
              let player, let item = player.currentItem else { return false }
        let clock = item.currentTime()
        var time = CMTime.invalid
        let output = item.outputs.compactMap { $0 as? AVPlayerItemVideoOutput }.first
        let range = episode.flatMap { $0.contains(clock.seconds) ? $0 : nil } ?? 0..<engine.duration
        guard clock.isNumeric, let output,
              output.copyPixelBuffer(forItemTime: clock, itemTimeForDisplay: &time) != nil,
              time.isNumeric, range.contains(time.seconds) else {
            tools.endSystemFrameStep(error: "No decoded picture is available for frame stepping.")
            return false
        }

        // Use the output's original timescale. A rounded clock can fall on
        // the preceding picture. Never seek again or step on completion.
        let anchor = time
        let token = tools.beginSystemFrameStep()
        let request = AVPlayerSeekRequest(player: player, at: anchor, refreshesPausedRendering: false)
        Task { @MainActor [weak player, weak item, weak engine] in
            let result = await request.wait(timeout: .seconds(35)) { @MainActor in
                tools.systemFrameRequest == token
            }
            guard tools.source == source, tools.systemFrameRequest == token else { return }
            guard let engine, let player, let item, player.currentItem === item,
                  player.timeControlStatus == .paused, !engine.isPlaybackRequested,
                  !engine.isPlaying, !engine.hasPlaybackEnded else {
                tools.endSystemFrameStep()
                return
            }
            let landed = item.currentTime().seconds
            guard result == .completed, item.outputs.contains(where: { $0 === output }),
                  abs(landed - anchor.seconds) < 0.000_001 else {
                tools.endSystemFrameStep(error: "The picture didn’t settle. Try starting frame step again.")
                return
            }
            tools.confirmSystemFrame(token, item: ObjectIdentifier(item), at: landed)
            engine.publishPausedFrameTime(item, player: player)
        }
        return true
    }

    private func command(_ direction: PlayerPictureTimes.Direction) -> PlayerFrameCommand {
        if let blocked = PlayerFrameCommand.notPaused(available: available, playbackRequested: engine.isPlaybackRequested,
                                                      playing: engine.isPlaying, ended: engine.hasPlaybackEnded) {
            return blocked
        }
        guard engine.duration.isFinite, engine.duration > 0 else { return .unavailable("Wait for a video timeline.") }
        let range = episode.flatMap { $0.contains(engine.currentTime) ? $0 : nil } ?? 0..<engine.duration
        if let session {
            return .sessionStep(direction, target: session.adjacentFrame(direction),
                                canAwaitNextPicture: session.canAwaitNextPicture,
                                isSettled: session.isReadyToStepFrames, range: range)
        }
        guard !engine.transportTools.aligningSystemStep,
              let player, player.timeControlStatus == .paused, let item = player.currentItem,
              item.status == .readyToPlay else { return .unavailable("Wait for the video to finish loading.") }
        let step = PlayerFrameCommand.systemStep(direction, at: item.currentTime().seconds, range: range,
                                                 backward: item.canStepBackward, forward: item.canStepForward)
        if step.isEnabled, usesNativePlayerSurface, systemFramePreparation != .ready {
            return .unavailable("Start frame step to line up the picture.")
        }
        return step
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Frame by frame").font(.headline)
            let preparation = systemFramePreparation
            let needsSetup = preparation == .notPrepared || preparation == .preparing
            if needsSetup {
                let source = engine.transportTools.source
                PlayerFrameStepSetup(preparing: preparation == .preparing, error: systemFramePreparationError) {
                    prepareSystemFrame(source: source)
                }
            }
            let previous = command(.backward)
            let next = command(.forward)
            step(.backward, "Previous Frame", command: previous)
            step(.forward, "Next Frame", command: next)
            if !needsSetup {
                if case .unavailable(let reason) = previous, !reason.isEmpty { explanation(reason) }
                if case .unavailable(let reason) = next, previous != next, !reason.isEmpty { explanation(reason) }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func explanation(_ reason: String) -> some View {
        Text(reason).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    @discardableResult
    func perform(_ direction: PlayerPictureTimes.Direction, source: UUID) -> Bool {
        guard source == engine.transportTools.source else { return false }
        switch command(direction) {
        case .unavailable: return false
        case .seek(let target): seek(target)
        case .next(let end):
            return session?.stepForward(before: end) { target in
                guard source == engine.transportTools.source, !engine.isPlaybackRequested,
                      !engine.isPlaying, !engine.hasPlaybackEnded else { return }
                seek(target)
            } ?? false
        case .step(let count):
            guard let player, let item = player.currentItem else { return false }
            if usesNativePlayerSurface {
                engine.transportTools.steppingFromAnchor()
                item.step(byCount: count)
                return true
            }
            // When the app displays decoded output, its PTS is the anchor.
            let clock = item.currentTime()
            var displayed = CMTime.invalid
            let output = item.outputs.compactMap { $0 as? AVPlayerItemVideoOutput }.first
            if output?.copyPixelBuffer(forItemTime: clock, itemTimeForDisplay: &displayed) != nil,
               displayed.isNumeric, displayed >= .zero, abs(displayed.seconds - clock.seconds) > 0.000_001 {
                let tools = engine.transportTools
                let anchor = displayed
                tools.aligningDecodedStep = true
                player.seek(to: anchor, toleranceBefore: .zero, toleranceAfter: .zero) { [engine] finished in
                    Task { @MainActor in
                        guard tools.source == source else { return }
                        tools.aligningDecodedStep = false
                        guard finished, player.currentItem === item, player.timeControlStatus == .paused,
                              !engine.isPlaybackRequested, !engine.isPlaying, !engine.hasPlaybackEnded,
                              abs(item.currentTime().seconds - anchor.seconds) < 0.000_001 else { return }
                        item.step(byCount: count)
                    }
                }
            } else {
                item.step(byCount: count)
            }
        }
        return true
    }

    private func step(_ direction: PlayerPictureTimes.Direction, _ title: LocalizedStringKey,
                      command shown: PlayerFrameCommand) -> some View {
        let source = engine.transportTools.source
        return Button {
            perform(direction, source: source)
        } label: {
            Label(title, systemImage: direction == .backward ? "backward.frame.fill" : "forward.frame.fill")
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!shown.isEnabled)
    }
}

struct PlayerFrameStepSetup: View {
    let preparing: Bool
    let error: String?
    let start: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("The picture may move back a frame or two to line up with the playback time.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if preparing {
                ProgressView("Lining up the picture…")
                    .frame(minHeight: 60)
            } else {
                if let error {
                    Text(error).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                Button(action: start) {
                    Label("Start Frame Step", systemImage: "film")
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("player.frameStep.start")
            }
        }
    }
}

enum PlayerFrameCommand: Equatable {
    case unavailable(String), seek(Double), next(before: Double), step(Int)

    var isEnabled: Bool {
        if case .unavailable = self { return false }
        return true
    }

    /// Nil once the video is paused and steppable. A pause the viewer just
    /// asked for, still settling, gives no reason: "Pause the video" would be
    /// false then. Playing with no pause asked for keeps it.
    static func notPaused(available: Bool, playbackRequested: Bool, playing: Bool, ended: Bool) -> Self? {
        guard available, !playbackRequested, !playing, !ended else {
            let pauseSettling = available && !playbackRequested && playing && !ended
            return .unavailable(pauseSettling ? "" : "Pause the video to move one frame.")
        }
        return nil
    }

    /// The direct player's step. While a pause, seek or step is still settling
    /// the session can't step yet: the button stays off with no reason, as
    /// "No next frame" would be false then. Only a settled pause without one
    /// says so.
    static func sessionStep(_ direction: PlayerPictureTimes.Direction, target: Double?, canAwaitNextPicture: Bool,
                            isSettled: Bool, range: Range<Double>) -> Self {
        if direction == .forward, target.map(range.contains) ?? canAwaitNextPicture {
            return .next(before: range.upperBound)
        }
        guard let target, range.contains(target) else {
            guard isSettled else { return .unavailable("") }
            return .unavailable(direction == .backward ? "No previous frame available." : "No next frame available.")
        }
        return .seek(target)
    }

    static func systemStep(_ direction: PlayerPictureTimes.Direction, at time: Double, range: Range<Double>,
                           backward: Bool, forward: Bool) -> Self {
        guard time.isFinite, !range.isEmpty else { return .unavailable("Wait for a video timeline.") }
        if direction == .backward {
            guard time > range.lowerBound else { return .unavailable("At the first frame.") }
            return backward ? .step(-1) : .unavailable("This video doesn’t support stepping back.")
        }
        guard time < range.upperBound else { return .unavailable("At the last frame.") }
        return forward ? .step(1) : .unavailable("This video doesn’t support stepping forward.")
    }
}

/// The selected speed and the player's defaultRate never change during a hold.
struct PlayerHoldSpeedControl: View {
    let engine: VPPlayerEngine
    let available: Bool
    let apply: (Float) -> Void
    @GestureState private var pressing = false
    @State private var id = UUID()
    @Environment(\.scenePhase) private var phase

    private var allowed: Bool { available && engine.isPlaybackRequested && !engine.hasPlaybackEnded }

    var body: some View {
        let tools = engine.transportTools
        let source = tools.source
        let active = tools.holdOwner == id
        Text("Hold for 2×").font(.body.weight(.medium))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14)
            .frame(minWidth: 60, minHeight: 60)
            .background(.white.opacity(active ? 0.32 : 0.12), in: RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
            .contentShape(Rectangle())
            .gesture(LongPressGesture(minimumDuration: 0.3).sequenced(before: DragGesture(minimumDistance: 0))
                .updating($pressing) { value, state, _ in
                    if case .second(true, _) = value { state = true }
                })
            .onChange(of: pressing) { _, down in
                if down, let rate = tools.hold(id, source: source, requested: allowed) { apply(rate) }
                if !down { release() }
            }
            .onChange(of: allowed) { _, enabled in if !enabled { release() } }
            .onChange(of: phase) { _, phase in if phase != .active { release() } }
            .onDisappear { release() }
            .disabled(!allowed)
            .accessibilityAddTraits(.isButton)
            .accessibilityValue(active ? "Double speed" : "Selected speed")
            .accessibilityHint(active ? "Activate to restore the chosen speed." : "Activate for double speed. Activate again to restore the chosen speed.")
            .accessibilityAction { if active { release() } else if let rate = tools.hold(id, source: source, requested: allowed) { apply(rate) } }
    }

    private func release() {
        if let rate = engine.transportTools.release(id, selectedRate: engine.playbackRate) { apply(rate) }
    }
}
