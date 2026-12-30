#if os(visionOS)
import CoreVideo
import Foundation
import Observation

enum PlayerPictureSource: Equatable {
    case system, waiting, format, colour, available(FrameSignal)

    init(flat: Bool, declaredSDR: Bool, picture: CVPixelBuffer?) {
        guard declaredSDR else { self = .colour; return }
        guard flat else { self = .format; return }
        guard let picture else { self = .waiting; return }
        guard let signal = FrameSignal(picture), PlayerSDRTransform.explicitSDR(picture) else {
            self = .colour
            return
        }
        self = .available(signal)
    }

    var reason: String? {
        switch self {
        case .system: "Picture adjustments require VPStudio Player."
        case .waiting: "Picture adjustments are available after the first frame."
        case .format: "Picture adjustments require a flat 2D source."
        case .colour: "Only confirmed 8-bit SDR pictures can be adjusted. HDR and unknown colour are left unchanged."
        case .available: nil
        }
    }
}

/// One bounded pool per raster, shared between slider snapshots. A previous
/// mirror can finish after a room transition, so serialize access to the pool.
private final class PlayerPicturePool: @unchecked Sendable {
    let signal: FrameSignal
    private let lock = NSLock()
    private let pool: FramePool

    init(_ signal: FrameSignal) throws {
        self.signal = signal
        pool = try FramePool([
            kCVPixelBufferWidthKey as String: signal.size.width,
            kCVPixelBufferHeightKey as String: signal.size.height,
            kCVPixelBufferPixelFormatTypeKey as String: signal.format,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
        ])
    }

    func prepare(_ source: CVPixelBuffer, transform: PlayerSDRTransform) -> CVPixelBuffer? {
        guard FrameSize(source) == signal.size, CVPixelBufferGetPixelFormatType(source) == signal.format,
              let destination = lock.withLock({ try? pool.take() }),
              transform.render(source, into: destination) else { return nil }
        return destination
    }
}

@MainActor @Observable
final class PlayerPictureAdjustments {
    private(set) var levels = PlayerPictureLevels()
    private(set) var notice: String?
    @ObservationIgnored private var pool: PlayerPicturePool?
    @ObservationIgnored private var revision: UInt64 = 0

    func apply(_ value: PlayerPictureLevels, source: PlayerPictureSource, in effects: PlayerFrameEffects) {
        guard case .available(let signal) = source, effects.context.flat,
              let transform = PlayerSDRTransform(value, format: signal.format) else {
            reset(in: effects)
            return
        }
        if pool?.signal != signal { pool = try? PlayerPicturePool(signal) }
        guard let pool else { failed(in: effects); return }
        levels = value
        notice = nil
        revision &+= 1
        effects.setPicturePreparation { [weak self, weak effects, revision] buffer in
            guard let result = pool.prepare(buffer, transform: transform) else {
                Task { @MainActor [weak self, weak effects] in
                    guard let self, let effects, self.revision == revision else { return }
                    self.failed(in: effects)
                }
                return buffer
            }
            return result
        }
    }

    private func failed(in effects: PlayerFrameEffects) {
        reset(in: effects)
        notice = "Picture adjustments stopped. The original picture is playing."
    }

    func reset(in effects: PlayerFrameEffects) {
        revision &+= 1
        notice = nil
        pool = nil
        if !levels.isNeutral {
            levels = PlayerPictureLevels()
            effects.setPicturePreparation(nil)
        }
    }
}
#endif
