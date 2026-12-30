#if os(visionOS)
import AVFoundation
import os
import RealityKit
import SwiftUI

private let stereoTrace = Logger(subsystem: "com.vpstudio", category: "playback")

/// Frame-packed 3D in the movie window. A RealityKit video screen shows the
/// stereo-tagged frames from `renderer`, so each eye sees its own view; 2D
/// shows one eye flat, at the right shape, instead of the packed double
/// picture. The screen is fitted inside the view like an aspect-fit picture.
struct StereoVideoSurface: View {
    let renderer: AVSampleBufferVideoRenderer
    var showsDepth = true
    /// Width ÷ height of one eye as it should look. Half-packed eyes are
    /// squeezed in the file; this stretches the screen back to shape.
    var eyeAspect: Float?

    @Environment(\.physicalMetrics) private var metrics
    @State private var meshSize: SIMD2<Float> = .zero
    @State private var events = EventHolder()

    static let entityName = "vpstudio.stereoVideo"

    var body: some View {
        GeometryReader { proxy in
            let bounds = SIMD2<Float>(Float(metrics.convert(proxy.size.width, to: .meters)),
                                      Float(metrics.convert(proxy.size.height, to: .meters)))
            RealityView { content in
                let screen = Entity()
                screen.name = Self.entityName
                var video = VideoPlayerComponent(videoRenderer: renderer)
                video.desiredViewingMode = showsDepth ? .stereo : .mono
                video.isPassthroughTintingEnabled = false
                screen.components.set(video)
                screen.scale = .zero
                content.add(screen)
                events.subscription = content.subscribe(to: VideoPlayerEvents.VideoSizeDidChange.self, on: screen) { event in
                    meshSize = event.screenMeshSize
                    #if DEBUG
                    stereoTrace.log("PBTRACE stereo surface size mesh=\(event.screenMeshSize.x, privacy: .public)x\(event.screenMeshSize.y, privacy: .public) video=\(event.videoDimension.x, privacy: .public)x\(event.videoDimension.y, privacy: .public)")
                    #endif
                }
                #if DEBUG
                stereoTrace.log("PBTRACE stereo surface made renderer=\(UInt(bitPattern: ObjectIdentifier(renderer).hashValue), privacy: .public) status=\(renderer.status.rawValue, privacy: .public)")
                #endif
            } update: { content in
                guard let screen = content.entities.first(where: { $0.name == Self.entityName }) else { return }
                if var video = screen.components[VideoPlayerComponent.self] {
                    let mode: VideoPlaybackController.ViewingMode = showsDepth ? .stereo : .mono
                    if video.desiredViewingMode != mode {
                        video.desiredViewingMode = mode
                        screen.components.set(video)
                    }
                }
                screen.scale = Self.scale(mesh: meshSize, eyeAspect: eyeAspect, in: bounds)
                screen.position = [0, 0, Self.depthOffset]
            }
        }
        .accessibilityHidden(true)
    }

    /// The uniform scale that fits a video screen of `mesh` metres inside
    /// `bounds` metres without cropping; zero until the screen has a size.
    static func fitScale(mesh: SIMD2<Float>, in bounds: SIMD2<Float>) -> Float {
        guard mesh.x > 0, mesh.y > 0, bounds.x > 0, bounds.y > 0 else { return 0 }
        return min(bounds.x / mesh.x, bounds.y / mesh.y)
    }

    /// Non-uniform scale that gives the screen the eye's true shape and fits
    /// it inside `bounds`; zero until the screen has a size.
    static func scale(mesh: SIMD2<Float>, eyeAspect: Float?, in bounds: SIMD2<Float>) -> SIMD3<Float> {
        guard mesh.x > 0, mesh.y > 0 else { return .zero }
        let stretch = (eyeAspect.map { $0 > 0 ? $0 * mesh.y / mesh.x : 1 }) ?? 1
        let shaped = SIMD2<Float>(mesh.x * stretch, mesh.y)
        let fit = fitScale(mesh: shaped, in: bounds)
        return SIMD3(fit * stretch, fit, fit)
    }

    /// Metres in front of the window plane. Level with it, the screen lost the
    /// depth test to the window and its black backing and the movie window
    /// stayed black (simulator, 2026-12-19: 0 m black, 1 cm and 5 cm shown).
    static let depthOffset: Float = 0.01

    /// Keeps the size-event subscription alive without view-state writes.
    final class EventHolder {
        var subscription: EventSubscription?
    }
}
#endif
