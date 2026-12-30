#if os(visionOS)
import CoreVideo
import Metal
import Observation
import Foundation

/// Per-title intent only. A new source must never inherit generated depth.
@MainActor @Observable
final class PlayerFrameEffects {
    enum Mode { case off, depth, upscale }
    struct Context: Equatable {
        let flat: Bool
        let inRoom: Bool
        let window: FrameSize
    }

    let processing = FrameProcessing()
    private(set) var mode: Mode = .off
    private(set) var context = Context(flat: false, inRoom: false, window: FrameSize(0, 0))
    private(set) var notice: String?
    private(set) var acceptedWarning = false
    private(set) var preparing = false
    private var revision: UInt64 = 0
    var isActive: Bool { mode != .off }
    private var hasPreparation = false
    var needsWindowMirror: Bool { isActive || hasPreparation }
    var showsDepth: Bool { mode == .depth }
    var strength: Float = 0.35 {
        didSet { processing.setStrength(strength) }
    }

    func setPicturePreparation(_ stage: FrameProcessing.PicturePreparation?) {
        processing.setPicturePreparation(stage)
        hasPreparation = stage != nil
    }

    static func allows(_ stream: StreamInfo, stereo: NativeStereoLayout?, baseView: Bool,
                       rotation: Int, containerProjection: PictureProjection?) -> Bool {
        // Container metadata is only present for projected sources. The host separately
        // requires a resolved flat, mono presentation belonging to this session.
        guard !baseView, rotation == 0, !stream.requiresVerifiedNative3D,
              containerProjection == nil, PictureProjection.hint(in: stream.fileName) == nil,
              stereo == nil || stereo?.packing == .mono,
              SpatialVideoTitleDetector.stereoMode(fromTitle: stream.fileName, codecHint: stream.codec.rawValue) == .mono
        else { return false }
        let tags = stream.fileName.lowercased().split { !$0.isLetter && !$0.isNumber }
        return !tags.contains { ["3d", "vr180", "180vr", "vr360", "360vr", "fisheye", "equirectangular"].contains($0) }
    }

    static func supportsDepth(_ source: FrameSignal) -> Bool {
        source.size.width <= 4096 && source.size.height <= 2160 && FrameDepthEstimator.modelURL != nil
            && MTLCreateSystemDefaultDevice() != nil
    }

    func scaling(_ source: FrameSignal) throws -> FrameUpscaling {
        guard !context.inRoom else { throw FrameProcessingError.room }
        return try FrameUpscaling.plan(for: source, window: context.window)
    }

    func update(_ context: Context, signal: FrameSignal?) {
        self.context = context
        guard isActive else { return }
        guard context.flat, let signal else { stop(.changed); return }
        if mode == .upscale {
            do { _ = try scaling(signal) }
            catch { stop(error as? FrameProcessingError ?? .failed) }
        }
    }

    func enable(_ mode: Mode, signal: FrameSignal?, acceptingWarning: Bool = false,
                thermal: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState) {
        guard context.flat, let signal else { stop(.changed); return }
        guard !Self.tooWarm(thermal) else { stop(.hot); return }
        let effect: FrameProcessing.Effect
        switch mode {
        case .off: stop(); return
        case .depth:
            guard acceptedWarning || acceptingWarning else { return }
            guard Self.supportsDepth(signal) else { stop(.unavailable); return }
            acceptedWarning = true
            effect = .depth(FrameDepthEstimator(), FrameStereo())
        case .upscale:
            do { effect = .upscale(try scaling(signal)) }
            catch { stop(error as? FrameProcessingError ?? .failed); return }
        }
        revision &+= 1
        self.mode = mode
        notice = nil
        preparing = true
        processing.start(effect, signal: signal, strength: strength, ready: { [weak self, revision] in
            Task { @MainActor [weak self] in
                guard let self, self.revision == revision else { return }
                self.preparing = false
            }
        }) { [weak self, revision] reason in
            Task { @MainActor [weak self] in
                guard let self, self.revision == revision else { return }
                self.stop(reason)
            }
        }
    }

    static func tooWarm(_ thermal: ProcessInfo.ThermalState) -> Bool {
        thermal == .serious || thermal == .critical
    }

    func thermalChanged(_ thermal: ProcessInfo.ThermalState) {
        if isActive, Self.tooWarm(thermal) { stop(.hot) }
    }

    func stop(_ reason: FrameProcessingError? = nil) {
        revision &+= 1
        processing.close(keepingPreparation: hasPreparation)
        preparing = false
        mode = .off
        notice = reason?.rawValue
    }

    func close() {
        hasPreparation = false
        stop()
        acceptedWarning = false
        strength = 0.35
        context = Context(flat: false, inRoom: false, window: FrameSize(0, 0))
    }
}
#endif
