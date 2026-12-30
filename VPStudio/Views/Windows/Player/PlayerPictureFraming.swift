import SwiftUI

/// Cropping the picture is independent of resizing the window. Store intent,
/// not points: Fill follows a resize, and a manual zoom keeps its magnification.
struct PlayerPictureFraming: Codable, Equatable, Sendable {
    enum Action { case fit, fill, smaller, larger, left, right, up, down }
    enum Mode: String, CaseIterable, Codable, Sendable {
        case fit = "Fit", fill = "Fill", stretch = "Stretch"
        case widescreen = "16:9", classic = "4:3", flat = "1.85:1", scope = "2.39:1", custom = "Custom"

        var aspect: CGFloat? {
            switch self {
            case .widescreen: 16 / 9
            case .classic: 4 / 3
            case .flat: 1.85
            case .scope: 2.39
            default: nil
            }
        }
    }

    private(set) var mode: Mode
    private(set) var percent = 100
    private var x = 0
    private var y = 0
    static let fit = Self(.fit)

    init(_ mode: Mode) { self.mode = mode }

    var validated: Self? {
        guard (100...250).contains(percent), (-50...50).contains(x), (-50...50).contains(y) else { return nil }
        return self
    }

    struct Stage: Equatable, Sendable {
        let size: CGSize
        let ratio: CGFloat

        init?(_ size: CGSize, ratio: CGFloat?) {
            guard let ratio, (0.05...20).contains(ratio),
                  (1...100_000).contains(size.width), (1...100_000).contains(size.height) else { return nil }
            self.size = size
            self.ratio = ratio
        }

        var fillScale: CGFloat {
            let relativeWidth = ratio * size.height / size.width
            return max(relativeWidth, 1 / relativeWidth)
        }
    }

    /// Same visible rectangle and normalized cut of a single eye for the
    /// display layer, room material and subtitle layout. Origin is top left.
    struct Mapping: Equatable {
        let visible: CGRect
        let source: CGRect
    }

    private func fitted(_ aspect: CGFloat, inside size: CGSize) -> CGRect {
        let width = min(size.width, size.height * aspect)
        let height = width / aspect
        return CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height)
    }

    func aperture(in stage: Stage) -> CGRect {
        if let aspect = mode.aspect { return fitted(aspect, inside: stage.size) }
        return CGRect(origin: .zero, size: stage.size)
    }

    func mapping(in stage: Stage) -> Mapping {
        let picture = fitted(stage.ratio, inside: stage.size).applying(transform(in: stage))
        let visible = aperture(in: stage).intersection(picture)
        return Mapping(visible: visible, source: CGRect(
            x: (visible.minX - picture.minX) / picture.width, y: (visible.minY - picture.minY) / picture.height,
            width: visible.width / picture.width, height: visible.height / picture.height))
    }

    func scale(in stage: Stage) -> CGFloat {
        switch mode {
        case .fit: return 1
        case .fill, .stretch: return stage.fillScale
        case .custom: return CGFloat(percent) / 100
        default:
            let target = aperture(in: stage)
            let picture = fitted(stage.ratio, inside: stage.size)
            return max(target.width / picture.width, target.height / picture.height)
        }
    }

    /// Signed percentages of the window. Only the cropped margins can be
    /// panned into view, even when a resize removes one axis of travel.
    private func travel(in stage: Stage) -> (x: CGFloat, y: CGFloat) {
        let width = min(stage.size.width, stage.size.height * stage.ratio) * scale(in: stage)
        let height = width / stage.ratio
        return (min(50, max(0, (width / stage.size.width - 1) * 50)),
                min(50, max(0, (height / stage.size.height - 1) * 50)))
    }

    func transform(in stage: Stage) -> CGAffineTransform {
        guard self != .fit else { return .identity }
        if mode == .stretch {
            let picture = fitted(stage.ratio, inside: stage.size)
            let sx = stage.size.width / picture.width, sy = stage.size.height / picture.height
            return CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: -picture.minX * sx, ty: -picture.minY * sy)
        }
        let scale = scale(in: stage)
        let travel = travel(in: stage)
        let dx = min(max(CGFloat(x), -travel.x), travel.x) / 100
        let dy = min(max(CGFloat(y), -travel.y), travel.y) / 100
        return CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
            tx: stage.size.width * ((1 - scale) / 2 + dx),
            ty: stage.size.height * ((1 - scale) / 2 + dy))
    }

    func applying(_ action: Action, in stage: Stage) -> Self {
        var next = self
        let percent = scale(in: stage) * 100
        switch action {
        case .fit: return .fit
        case .fill:
            guard stage.fillScale > 1.001 else { return .fit }
            next = .fit
            next.mode = .fill
        case .smaller, .larger:
            let increase = action == .larger
            if increase && percent >= 250 { return self }
            let step = increase ? floor(percent / 5 + 0.0001) + 1 : ceil(percent / 5 - 0.0001) - 1
            guard step > 20 else { return .fit }
            next.mode = .custom
            next.percent = Int(min(50, step)) * 5
        case .left, .right, .up, .down: break
        }
        guard next.mode == .custom || next.mode == .fill else { return self }
        let travel = next.travel(in: stage)
        let limitX = Int(ceil(max(0, travel.x - 0.0001)))
        let limitY = Int(ceil(max(0, travel.y - 0.0001)))
        let visibleX = min(limitX, max(-limitX, next.x))
        let visibleY = min(limitY, max(-limitY, next.y))

        // Nudge from the displayed edge, not an offset saved on a larger
        // surface. A blocked or perpendicular nudge must preserve that intent.
        switch action {
        case .left: if visibleX > -limitX { next.x = visibleX - 1 }
        case .right: if visibleX < limitX { next.x = visibleX + 1 }
        case .up: if visibleY > -limitY { next.y = visibleY - 1 }
        case .down: if visibleY < limitY { next.y = visibleY + 1 }
        default:
            next.x = visibleX
            next.y = visibleY
        }
        return next
    }
}

/// A held nudge from an old dock must not move a new picture, even if the
/// viewer has already returned to the same episode and reopened the editor.
struct PlayerWindowPicture {
    private(set) var framing = PlayerPictureFraming.fit
    private(set) var editor: UUID?

    mutating func select(_ value: PlayerPictureFraming) { framing = value }
    mutating func begin() { editor = UUID() }
    mutating func finish() { editor = nil }

    mutating func adjust(_ action: PlayerPictureFraming.Action, in stage: PlayerPictureFraming.Stage, editor id: UUID) {
        guard editor == id else { return }
        framing = framing.applying(action, in: stage)
    }

    mutating func replaceSource(sameFile: Bool = false) {
        finish()
        if !sameFile { framing = .fit }
    }
}

struct PlayerPictureTransform: GeometryEffect {
    let framing: PlayerPictureFraming
    let ratio: CGFloat?

    func effectValue(size: CGSize) -> ProjectionTransform {
        guard let stage = PlayerPictureFraming.Stage(size, ratio: ratio) else { return ProjectionTransform(CGAffineTransform.identity) }
        return ProjectionTransform(framing.transform(in: stage))
    }
}

/// Crop after transforming the video, before any overlay or hit target.
/// A scope crop must hide the image above/below the aperture even when
/// the enclosing window has room to show those pixels.
struct PlayerPictureAperture: Shape {
    let framing: PlayerPictureFraming
    let ratio: CGFloat?

    func path(in rect: CGRect) -> Path {
        guard let stage = PlayerPictureFraming.Stage(rect.size, ratio: ratio) else { return Path(rect) }
        return Path(framing.aperture(in: stage).offsetBy(dx: rect.minX, dy: rect.minY))
    }
}

/// Takes the place of the normal transport while adjusting the picture.
struct PlayerPictureControls: View {
    let framing: PlayerPictureFraming
    let stage: PlayerPictureFraming.Stage
    let onAdjust: (PlayerPictureFraming.Action) -> Void
    let onDone: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { magnification; pan; done }
            VStack(spacing: 0) {
                HStack(spacing: 0) { magnification; done }
                pan
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: VPRadius.surface, style: .continuous))
        .accessibilityAction(.escape, onDone)
        .accessibilityIdentifier("player.picture.controls")
    }

    private var magnification: some View {
        HStack(spacing: 0) {
            let offersFill = framing == .fit && stage.fillScale > 1.001
            Button {
                onAdjust(offersFill ? .fill : .fit)
            } label: {
                Text(offersFill ? "Fill" : "Fit")
                    .frame(minWidth: 60, minHeight: 60)
                    .contentShape(Rectangle())
            }
            .disabled(!offersFill && framing == .fit)
            .accessibilityLabel(offersFill ? "Fill window" : "Fit entire picture")
            .accessibilityHint(offersFill ? "Crops the edges to fill the window." : "Restores the complete picture.")
            step(.smaller, "minus", "Zoom out")
            let percent = Int((framing.scale(in: stage) * 100).rounded())
            Text("\(percent)%")
                .monospacedDigit().fontWeight(.semibold)
                .frame(minWidth: 66)
                .accessibilityLabel("Picture zoom")
                .accessibilityValue("\(percent)%")
                .accessibilityAdjustableAction { direction in
                    onAdjust(direction == .increment ? .larger : .smaller)
                }
            step(.larger, "plus", "Zoom in")
        }
        .font(.callout)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    private var pan: some View {
        HStack(spacing: 0) {
            step(.left, "arrow.left", "Move picture left")
            step(.right, "arrow.right", "Move picture right")
            step(.up, "arrow.up", "Move picture up")
            step(.down, "arrow.down", "Move picture down")
        }
    }

    private func step(_ action: PlayerPictureFraming.Action, _ icon: String, _ title: String) -> some View {
        let available = framing.applying(action, in: stage) != framing
        return Button {
            onAdjust(action)
        } label: {
            Image(systemName: icon)
                .font(.system(size: 19, weight: .semibold))
                .frame(width: 60, height: 60)
                .contentShape(Circle())
        }
        .buttonRepeatBehavior(.enabled)
        .disabled(!available)
        .opacity(available ? 1 : 0.4)
        .accessibilityLabel(title)
        .help(title)
    }

    private var done: some View {
        Button(action: onDone) {
            Image(systemName: "checkmark")
                .font(.system(size: 19, weight: .bold))
                .foregroundStyle(.black)
                .frame(width: 44, height: 44)
                .background(.white, in: Circle())
                .frame(width: 60, height: 60)
                .contentShape(Circle())
        }
        .accessibilityLabel("Done adjusting picture")
        .help("Done")
    }
}
