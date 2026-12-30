import SwiftUI
import AVKit
#if os(macOS)
import AppKit

struct AVPlayerSurfaceView: NSViewRepresentable {
    let player: AVPlayer
    var videoGravity: AVLayerVideoGravity = .resizeAspect
    var allowsTransparentBackground = false
    var onReadyForDisplayChanged: @MainActor (AVPlayer, Bool) -> Void = { _, _ in }

    func makeNSView(context: Context) -> AVPlayerSurfaceNSView {
        let view = AVPlayerSurfaceNSView()
        view.controlsStyle = .none
        view.videoGravity = videoGravity
        view.onReadyForDisplayChanged = onReadyForDisplayChanged
        view.setSurfacePlayer(player)
        return view
    }

    func updateNSView(_ nsView: AVPlayerSurfaceNSView, context: Context) {
        nsView.onReadyForDisplayChanged = onReadyForDisplayChanged
        nsView.setSurfacePlayer(player)
        nsView.controlsStyle = .none
        nsView.videoGravity = videoGravity
    }

    static func dismantleNSView(_ nsView: AVPlayerSurfaceNSView, coordinator: ()) {
        nsView.dismantleSurface()
    }
}

/// AVPlayerView exposes the same public first-frame signal as AVPlayerLayer on
/// macOS, so the startup path never needs to traverse AVKit's private view tree.
@MainActor
final class AVPlayerSurfaceNSView: AVPlayerView {
    var onReadyForDisplayChanged: (@MainActor (AVPlayer, Bool) -> Void)?

    private var readinessObservation: NSKeyValueObservation?
    private var readinessGeneration = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        observeReadiness()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        observeReadiness()
    }

    func setSurfacePlayer(_ newPlayer: AVPlayer?) {
        guard player !== newPlayer else { return }
        readinessGeneration &+= 1
        player = newPlayer
        publishReadiness(false, for: newPlayer, generation: readinessGeneration)
    }

    func dismantleSurface() {
        let oldPlayer = player
        readinessGeneration &+= 1
        if let oldPlayer {
            onReadyForDisplayChanged?(oldPlayer, false)
        }
        player = nil
        readinessObservation?.invalidate()
        readinessObservation = nil
        onReadyForDisplayChanged = nil
    }

    func reportReadyForDisplayChange(_ isReady: Bool) {
        publishReadiness(isReady, for: player, generation: readinessGeneration)
    }

    var hasActiveReadinessObservation: Bool {
        readinessObservation != nil
    }

    private func observeReadiness() {
        readinessObservation = observe(\.isReadyForDisplay, options: [.new]) { [weak self] layer, change in
            let isReady = change.newValue ?? false
            // Capture the player at KVO-fire time. Re-reading self.player after
            // the MainActor hop would re-stamp a stale A event with the current
            // player B, so B's identity guard would wrongly pass and mark B
            // ready before it renders (black surface, fallback suppressed).
            let observedPlayer = layer.player
            Task { @MainActor [weak self] in
                self?.publishReadiness(isReady, for: observedPlayer, generation: self?.readinessGeneration ?? -1)
            }
        }
    }

    private func publishReadiness(
        _ isReady: Bool,
        for observedPlayer: AVPlayer?,
        generation: Int
    ) {
        guard let observedPlayer else { return }
        Task { @MainActor [weak self, weak observedPlayer] in
            guard let self,
                  let observedPlayer,
                  generation == self.readinessGeneration,
                  self.player === observedPlayer else {
                return
            }
            self.onReadyForDisplayChanged?(observedPlayer, isReady)
        }
    }
}
#elseif canImport(UIKit)
import UIKit
import os

struct AVPlayerSurfaceView: UIViewRepresentable {
    let player: AVPlayer
    var videoGravity: AVLayerVideoGravity = .resizeAspect
    var allowsTransparentBackground = false
    var onReadyForDisplayChanged: @MainActor (AVPlayer, Bool) -> Void = { _, _ in }

    func makeUIView(context: Context) -> AVPlayerSurfaceUIView {
        let view = AVPlayerSurfaceUIView()
        #if DEBUG
        view.teardownRecorder = context.environment.playerTeardownRecorder
        #endif
        configure(view)
        return view
    }

    func updateUIView(_ uiView: AVPlayerSurfaceUIView, context: Context) {
        configure(uiView)
    }

    static func dismantleUIView(_ uiView: AVPlayerSurfaceUIView, coordinator: ()) {
        uiView.dismantleSurface()
        #if DEBUG
        uiView.teardownRecorder?.recordDismantle("AVPlayerSurface")
        #endif
    }

    private func configure(_ view: AVPlayerSurfaceUIView) {
        view.onReadyForDisplayChanged = onReadyForDisplayChanged
        view.setSurfacePlayer(player)
        view.playerLayer.videoGravity = videoGravity
        Self.applyTransparentBackground(to: view, enabled: allowsTransparentBackground)
    }

    static let transparentBackgroundTraversalNodeLimit = 96
    static let transparentBackgroundTraversalDepthLimit = 8

    static func applyTransparentBackground(to view: UIView, enabled: Bool) {
        var queue: [(view: UIView, depth: Int)] = [(view, 0)]
        var visited = Set<ObjectIdentifier>()
        var index = 0
        var visitedCount = 0

        while index < queue.count,
              visitedCount < transparentBackgroundTraversalNodeLimit {
            let item = queue[index]
            index += 1

            let identifier = ObjectIdentifier(item.view)
            guard visited.insert(identifier).inserted else { continue }
            visitedCount += 1

            item.view.backgroundColor = enabled ? .clear : .black
            item.view.isOpaque = !enabled

            guard item.depth < transparentBackgroundTraversalDepthLimit else { continue }
            for subview in item.view.subviews {
                queue.append((subview, item.depth + 1))
            }
        }
    }
}

final class AVPlayerSurfaceUIView: UIView {
    #if DEBUG
    /// Batch 42: a mounted teardown test's recorder (nil in the app).
    var teardownRecorder: PlayerTeardownRecorder?
    #endif
    private static let logger = Logger(subsystem: "com.vpstudio", category: "avplayer-surface")

    override class var layerClass: AnyClass { AVPlayerLayer.self }

    var playerLayer: AVPlayerLayer {
        guard let layer = self.layer as? AVPlayerLayer else {
            Self.logger.error("Expected AVPlayerLayer backing layer.")
            return AVPlayerLayer()
        }
        return layer
    }

    var player: AVPlayer? {
        get { playerLayer.player }
        set { setSurfacePlayer(newValue) }
    }

    var onReadyForDisplayChanged: (@MainActor (AVPlayer, Bool) -> Void)?

    private var readinessObservation: NSKeyValueObservation?
    private var readinessGeneration = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        observeReadiness()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        observeReadiness()
    }

    func setSurfacePlayer(_ newPlayer: AVPlayer?) {
        guard playerLayer.player !== newPlayer else { return }
        readinessGeneration &+= 1
        playerLayer.player = newPlayer
        publishReadiness(false, for: newPlayer, generation: readinessGeneration)
    }

    func dismantleSurface() {
        let oldPlayer = playerLayer.player
        readinessGeneration &+= 1
        if let oldPlayer {
            onReadyForDisplayChanged?(oldPlayer, false)
        }
        playerLayer.player = nil
        readinessObservation?.invalidate()
        readinessObservation = nil
        onReadyForDisplayChanged = nil
    }

    /// Shared by the KVO callback and focused surface-contract tests. Production
    /// callers receive only the value read from the public AVPlayerLayer API.
    func reportReadyForDisplayChange(_ isReady: Bool) {
        publishReadiness(isReady, for: playerLayer.player, generation: readinessGeneration)
    }

    var hasActiveReadinessObservation: Bool {
        readinessObservation != nil
    }

    private func observeReadiness() {
        readinessObservation = playerLayer.observe(\.isReadyForDisplay, options: [.new]) { [weak self] layer, change in
            let isReady = change.newValue ?? false
            // Capture the player at KVO-fire time so a stale event from a
            // replaced player can't be attributed to the current one after the
            // MainActor hop (see the AppKit path for the full rationale).
            let observedPlayer = layer.player
            Task { @MainActor [weak self] in
                self?.publishReadiness(isReady, for: observedPlayer, generation: self?.readinessGeneration ?? -1)
            }
        }
    }

    private func publishReadiness(
        _ isReady: Bool,
        for observedPlayer: AVPlayer?,
        generation: Int
    ) {
        guard let observedPlayer else { return }
        Task { @MainActor [weak self, weak observedPlayer] in
            guard let self,
                  let observedPlayer,
                  generation == self.readinessGeneration,
                  self.playerLayer.player === observedPlayer else {
                return
            }
            self.onReadyForDisplayChanged?(observedPlayer, isReady)
        }
    }
}
#endif
