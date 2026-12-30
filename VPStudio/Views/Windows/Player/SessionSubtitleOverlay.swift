import SwiftUI

/// Draws a `VPPlaybackSession`'s embedded subtitles. Stage B: replaces
/// `KSEmbeddedSubtitleOverlay`, which observes KSPlayer's `SubtitleModel`.
/// `VPSubtitleModel` is `@Observable`, so reading `parts` here is the
/// whole subscription; the drawing is the shared `EmbeddedSubtitleOverlay`.
struct SessionSubtitleOverlay: View {
    let model: VPSubtitleModel
    let fontSize: Double
    var appearance = SubtitleTextAppearance.default
    let topInset: CGFloat
    let bottomInset: CGFloat
    let videoAspectRatio: CGFloat?
    let fillsVideoSurface: Bool
    var bitmapBottomControlInset: CGFloat = 0
    var pictureFraming = PlayerPictureFraming.fit
    var dialoguePosition: Int?

    var body: some View {
        EmbeddedSubtitleOverlay(parts: model.parts, fontSize: fontSize, appearance: appearance, topInset: topInset,
            bottomInset: bottomInset, videoAspectRatio: videoAspectRatio, fillsVideoSurface: fillsVideoSurface,
            bitmapBottomControlInset: bitmapBottomControlInset, pictureFraming: pictureFraming,
            dialoguePosition: dialoguePosition)
    }
}

/// Hosts a session's picture surface in SwiftUI (the replacement for the
/// window's single `KSVideoPlayer`).
struct SessionVideoSurface: UIViewRepresentable {
    let session: VPPlaybackSession
    var fillsSurface = false

    func makeUIView(context: Context) -> NativeEngineVideoView {
        session.view.contentMode = fillsSurface ? .scaleAspectFill : .scaleAspectFit
        session.view.applyGravity()
        return session.view
    }

    func updateUIView(_ view: NativeEngineVideoView, context: Context) {
        let mode: UIView.ContentMode = fillsSurface ? .scaleAspectFill : .scaleAspectFit
        if view.contentMode != mode {
            view.contentMode = mode
            view.applyGravity()
        }
    }
}
