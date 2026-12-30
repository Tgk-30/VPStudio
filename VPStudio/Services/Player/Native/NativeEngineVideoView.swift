import AVFoundation
import UIKit

/// Hosts the engine's display layer in the player window.
final class NativeEngineVideoView: UIView {
    private weak var display: AVSampleBufferDisplayLayer?
    /// Clockwise degrees; a quarter turn lays the layer out with swapped sides.
    var rotation = 0 { didSet { setNeedsLayout() } }

    /// A frame step's held picture, above the video while the step resolves.
    private let still = CALayer()
    var isShowingStill: Bool { still.contents != nil && still.superlayer != nil && !still.isHidden }

    /// Whether the picture can be seen. A layer outside of any window shows none, nor does an app off the display.
    var isSeen: Bool { window?.windowScene.map { $0.activationState != .background } ?? false }

    func attach(_ layer: AVSampleBufferDisplayLayer) {
        display?.removeFromSuperlayer()
        display = layer
        self.layer.addSublayer(layer)
        if still.superlayer != nil { self.layer.addSublayer(still) }
        backgroundColor = .black
        applyGravity()
        setNeedsLayout()
    }

    func applyGravity() {
        switch contentMode {
        case .scaleToFill: display?.videoGravity = .resize; still.contentsGravity = .resize
        case .scaleAspectFill: display?.videoGravity = .resizeAspectFill; still.contentsGravity = .resizeAspectFill
        default: display?.videoGravity = .resizeAspect; still.contentsGravity = .resizeAspect
        }
    }

    /// Shows `image` exactly over the video picture, or removes it. No
    /// implicit fade: the still appears and leaves in one display update.
    func showStill(_ image: CGImage?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let image {
            if still.superlayer == nil { layer.addSublayer(still) }
            still.contents = image
            still.isHidden = false
            applyGravity()
            layoutStill()
        } else {
            still.contents = nil
            still.isHidden = true
            still.removeFromSuperlayer()
        }
        CATransaction.commit()
    }

    private func layoutStill() {
        guard let display, still.superlayer != nil else { return }
        still.setAffineTransform(.identity)
        still.bounds = display.bounds
        still.position = display.position
        still.setAffineTransform(display.affineTransform())
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let display {
            display.setAffineTransform(.identity)
            let turned = rotation % 180 != 0
            display.bounds = CGRect(origin: .zero, size: turned ? CGSize(width: bounds.height, height: bounds.width) : bounds.size)
            display.position = CGPoint(x: bounds.midX, y: bounds.midY)
            display.setAffineTransform(CGAffineTransform(rotationAngle: CGFloat(rotation) * .pi / 180))
        }
        layoutStill()
        CATransaction.commit()
    }
}

extension StreamInfo {
    /// A local-file stream for the native engine when only a URL is known.
    static func nativeLocal(_ url: URL) -> StreamInfo {
        StreamInfo(streamURL: url, quality: .unknown, codec: .unknown, audio: .unknown, source: .unknown, hdr: .sdr,
                   fileName: url.lastPathComponent, sizeBytes: nil, debridService: "local")
    }
}
