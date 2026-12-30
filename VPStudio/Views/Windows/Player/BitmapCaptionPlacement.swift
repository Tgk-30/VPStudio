import SwiftUI

enum BitmapCaptionPlacement {
    static func frame(
        image: CGSize,
        origin: CGPoint,
        canvas: CGSize?,
        stage: CGSize,
        videoAspectRatio: CGFloat?,
        fillsVideoSurface: Bool,
        bottomInset: CGFloat
    ) -> CGRect? {
        guard isUsable(image), isUsable(stage) else { return nil }
        if let canvas, isUsable(canvas), origin.x >= 0, origin.y >= 0,
           origin.x + image.width <= canvas.width, origin.y + image.height <= canvas.height {
            let ratio = videoAspectRatio.flatMap { (0.05 ... 20).contains($0) ? $0 : nil } ?? (canvas.width / canvas.height)
            let width = fillsVideoSurface ? max(stage.width, stage.height * ratio) : min(stage.width, stage.height * ratio)
            let picture = CGSize(width: width, height: width / ratio)
            guard isUsable(picture) else { return nil }
            let scaleX = picture.width / canvas.width, scaleY = picture.height / canvas.height
            return CGRect(x: (stage.width - picture.width) / 2 + origin.x * scaleX,
                          y: (stage.height - picture.height) / 2 + origin.y * scaleY,
                          width: image.width * scaleX, height: image.height * scaleY)
        }

        // Some subtitle codecs do not supply a canvas. Don't invent coordinates
        // or stretch these images to the stage; keep them readable below the picture.
        let inset = bottomInset.isFinite ? min(max(12, bottomInset + 12), stage.height * 0.45) : 0
        let scale = min(stage.width * 0.78 / image.width, stage.height * 0.24 / image.height)
        let size = CGSize(width: image.width * scale, height: image.height * scale)
        guard isUsable(size) else { return nil }
        return CGRect(x: (stage.width - size.width) / 2, y: stage.height - size.height - inset,
                      width: size.width, height: size.height)
    }

    private static func isUsable(_ size: CGSize) -> Bool {
        size.width.isFinite && size.height.isFinite && size.width > 0 && size.height > 0
    }

    // Move a display set as one piece without zooming its glyphs, spreading
    // adjacent tiles apart, or letting the crop hide the edges of a sentence.
    static func reframed(_ frames: [CGRect], stage: CGSize, videoAspectRatio: CGFloat?,
                         framing: PlayerPictureFraming) -> [CGRect] {
        guard framing != .fit, let geometry = PlayerPictureFraming.Stage(stage, ratio: videoAspectRatio) else { return frames }
        let bounds = frames.reduce(CGRect.null) { $0.union($1) }
        guard isUsable(bounds.size) else { return frames }
        let target = CGPoint(x: bounds.midX, y: bounds.midY).applying(framing.transform(in: geometry))
        let visible = framing.mapping(in: geometry).visible
        let scale = min(1, visible.width / bounds.width, visible.height / bounds.height)
        let width = bounds.width * scale, height = bounds.height * scale
        let x = max(visible.minX, min(visible.maxX - width, target.x - width / 2))
        let y = max(visible.minY, min(visible.maxY - height, target.y - height / 2))
        return frames.map {
            CGRect(x: x + ($0.minX - bounds.minX) * scale, y: y + ($0.minY - bounds.minY) * scale,
                   width: $0.width * scale, height: $0.height * scale)
        }
    }

    static func clearOfWindowControls(_ frames: [CGRect], stage: CGSize, topInset: CGFloat, bottomInset: CGFloat) -> [CGRect] {
        guard isUsable(stage) else { return frames }
        let top = topInset.isFinite ? max(0, topInset) : 0
        let bottom = stage.height - (bottomInset.isFinite ? max(0, bottomInset) : 0)
        guard bottom > top else { return frames }
        let viewport = CGRect(origin: .zero, size: stage)
        let needsClearance = frames.contains { frame in
            frame.intersects(viewport)
                && ((top > 0 && frame.minY < top) || (bottom < stage.height && frame.maxY > bottom))
        }
        guard needsClearance else { return frames }
        // Map the full authored picture first. Fit its display set as one
        // unit only when it meets the chrome, preserving relative placement.
        let bounds = frames.reduce(CGRect.null) { $0.union($1) }
        guard isUsable(bounds.size) else { return frames }
        let scale = min(1, (bottom - top) / bounds.height)
        let y = min(max(bounds.minY, top), bottom - bounds.height * scale)
        return frames.map {
            CGRect(x: bounds.midX + ($0.minX - bounds.midX) * scale,
                   y: y + ($0.minY - bounds.minY) * scale,
                   width: $0.width * scale, height: $0.height * scale)
        }
    }
}

/// Shared by the native and compatibility windowed players, not by the
/// decoder or the authored bitmap rendition used in Apple Expanded.
extension BitmapCaptionPlacement {
    /// How far up from the bottom a picture subtitle counts as a caption for
    /// layout around it (the pause card).
    static let reportedBandFraction: CGFloat = 0.3

    static func reportedBand(_ frame: CGRect, stage: CGSize) -> CGRect? {
        let band = CGRect(x: 0, y: stage.height * (1 - reportedBandFraction), width: stage.width,
                          height: stage.height * reportedBandFraction)
        let shown = frame.intersection(band)
        return shown.isNull || shown.isEmpty ? nil : shown
    }
}

struct BitmapCaptionOverlay: View {
    struct Region {
        let image: Image
        let size: CGSize
        let origin: CGPoint
        let canvas: CGSize?
    }

    let regions: [Region]
    let videoAspectRatio: CGFloat?
    let fillsVideoSurface: Bool
    let topControlInset: CGFloat
    let bottomControlInset: CGFloat
    var fallbackBottomInset: CGFloat = 0
    var pictureFraming = PlayerPictureFraming.fit

    var body: some View {
        GeometryReader { geometry in
            let ready = regions.compactMap { region -> (Image, CGRect)? in
                BitmapCaptionPlacement.frame(image: region.size, origin: region.origin, canvas: region.canvas,
                    stage: geometry.size, videoAspectRatio: videoAspectRatio, fillsVideoSurface: fillsVideoSurface,
                    bottomInset: fallbackBottomInset).map { (region.image, $0) }
            }
            let adjusted = BitmapCaptionPlacement.reframed(ready.map(\.1), stage: geometry.size,
                videoAspectRatio: videoAspectRatio, framing: pictureFraming)
            let visible = PlayerPictureFraming.Stage(geometry.size, ratio: videoAspectRatio)
                .map { pictureFraming.mapping(in: $0).visible } ?? CGRect(origin: .zero, size: geometry.size)
            let placed = BitmapCaptionPlacement.clearOfWindowControls(adjusted, stage: geometry.size,
                topInset: max(topControlInset, visible.minY),
                bottomInset: max(bottomControlInset, geometry.size.height - visible.maxY))
            ForEach(ready.indices, id: \.self) { index in
                let rect = placed[index]
                ready[index].0.resizable()
                    .frame(width: rect.width, height: rect.height)
                    .position(x: rect.midX, y: rect.midY)
                // A picture subtitle's box can be the whole frame or a tall
                // region of transparent padding. Report only its part of the
                // picture's lower band, where its glyphs sit, so the pause
                // card isn't pushed off the window by empty pixels.
                if let band = BitmapCaptionPlacement.reportedBand(rect, stage: geometry.size) {
                    Color.clear
                        .frame(width: band.width, height: band.height)
                        .reportsPlayerCaptionFrame()
                        .position(x: band.midX, y: band.midY)
                }
            }
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
