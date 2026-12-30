#if os(visionOS)
import SwiftUI

/// Keep on the playing surface, not the menu: automatic shut-off is visible
/// even when Viewing is closed. The owner supplies the current projection and eye layout.
struct PlayerFrameEffectsHost: ViewModifier {
    let session: VPPlaybackSession
    let flat: Bool
    let inRoom: Bool
    var framing: PlayerPictureFraming = .fit
    let changed: () -> Void
    let notify: (String) -> Void
    @Environment(\.displayScale) private var displayScale
    @State private var window = CGSize.zero

    private var pixelSize: FrameSize {
        guard let source = session.displaySize, source.height > 0,
              let stage = PlayerPictureFraming.Stage(window, ratio: source.width / source.height)
        else { return FrameSize(0, 0) }
        let map = framing.mapping(in: stage)
        guard map.source.width > 0, map.source.height > 0 else { return FrameSize(0, 0) }
        // Compare like with like: a cropped image uses only a fraction of the source.
        return FrameSize(Int(map.visible.width * displayScale / map.source.width),
                         Int(map.visible.height * displayScale / map.source.height))
    }

    func body(content: Content) -> some View {
        let effects = session.frameEffects
        let context = PlayerFrameEffects.Context(
            flat: flat && session.frameEffectsAllowed, inRoom: inRoom,
            window: pixelSize
        )
        content
            .onGeometryChange(for: CGSize.self) { $0.size } action: { window = $0 }
            .onChange(of: context, initial: true) { _, value in
                effects.update(value, signal: effects.isActive ? session.frameSignal : nil)
            }
            .onChange(of: effects.needsWindowMirror) { _, _ in changed() }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                if effects.isActive { effects.stop(.memory) }
            }
            .onChange(of: effects.notice) { _, message in
                if let message { notify(message) }
            }
            .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in
                effects.thermalChanged(ProcessInfo.processInfo.thermalState)
            }
    }
}

struct PlayerFrameEffectsChoice: View {
    let session: VPPlaybackSession
    @VPConfirmation private var warning = false
    @State private var receivedPicture = false

    var body: some View {
        let effects = session.frameEffects
        if effects.context.flat, session.frameEffectsAllowed {
            VStack(alignment: .leading, spacing: 10) {
                if let signal = session.frameSignal {
                    let reason = scalingReason(effects, signal: signal)
                    if PlayerFrameEffects.supportsDepth(signal) {
                        if reason == nil {
                            Text("You can use one effect at a time").font(.footnote).foregroundStyle(.secondary)
                        }
                        Toggle(isOn: Binding(get: { effects.showsDepth }, set: { on in
                            if !on { effects.stop() }
                            else if effects.acceptedWarning { effects.enable(.depth, signal: session.frameSignal) }
                            else { warning = true }
                        })) {
                            Text("3D with estimated depth")
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(minHeight: VPSpace.minTapTarget)
                        }
                        .accessibilityIdentifier("player.estimatedDepth")
                        .vpConfirmationReplay($warning)
                        .alert("Turn on estimated 3D?", isPresented: $warning.presentation) {
                            Button("Cancel", role: .cancel) {}
                            Button("Turn On") {
                                effects.enable(.depth, signal: session.frameSignal, acceptingWarning: true)
                            }
                        } message: {
                            Text("VPStudio estimates depth from a 2D picture. Edges may look distorted, and processing uses more power. Turn it off if viewing feels uncomfortable.")
                        }
                        if effects.showsDepth {
                            LabeledContent("Strength", value: effects.strength.formatted(.percent.precision(.fractionLength(0))))
                            Slider(value: Bindable(effects).strength, in: 0...1, step: 0.05)
                                .frame(minHeight: VPSpace.minTapTarget)
                                .accessibilityLabel("Depth strength")
                                .accessibilityIdentifier("player.depthStrength")
                        }
                    }
                    scalingChoice(effects, reason: reason)
                } else if !receivedPicture, session.displayedPicture() == nil {
                    ProgressView("Waiting for a picture…")
                        .task {
                            // The renderer's first display is not an observable session property.
                            while !Task.isCancelled, session.displayedPicture() == nil {
                                try? await Task.sleep(for: .milliseconds(200))
                            }
                            if !Task.isCancelled { receivedPicture = true }
                        }
                } else {
                    scalingChoice(effects, reason: FrameProcessingError.signal.rawValue)
                }
                if effects.preparing {
                    ProgressView(effects.showsDepth ? "Preparing estimated depth…" : "Preparing AI upscaling…")
                }
                if let notice = effects.notice { Text(notice).font(.callout) }
            }
        }
    }

    private func scalingReason(_ effects: PlayerFrameEffects, signal: FrameSignal) -> String? {
        do {
            _ = try effects.scaling(signal)
            return nil
        } catch {
            return (error as? FrameProcessingError ?? .failed).rawValue
        }
    }

    @ViewBuilder
    private func scalingChoice(_ effects: PlayerFrameEffects, reason: String?) -> some View {
        Toggle(isOn: Binding(get: { effects.mode == .upscale }, set: { on in
            if on { effects.enable(.upscale, signal: session.frameSignal) } else { effects.stop() }
        })) {
            Text("AI upscaling")
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: VPSpace.minTapTarget)
        }
        .disabled(reason != nil && effects.mode != .upscale)
        .accessibilityIdentifier("player.aiUpscaling")
        if let reason { Text(reason).font(.footnote).foregroundStyle(.secondary) }
    }
}
#endif
