#if os(visionOS)
import RealityKit
import SwiftUI

/// Subtitle text view rendered as a RealityKit SwiftUI attachment in immersive cinema mode.
///
/// Designed to be used inside a `RealityView` `attachments` closure. The parent
/// is responsible for positioning the resulting entity below the cinema screen.
struct ImmersiveSubtitleRenderer: View {
    let text: String
    let fontSize: CGFloat
    let maxWidth: CGFloat
    var appearance = SubtitleTextAppearance.default
    var formatting: NativeWindowCaptionContent?

    var body: some View {
        let content = formatting.map {
            NativeWindowCaptionContent(dialogue: ImmersiveCaptionPolicy.ribbonRuns(for: $0), positioned: [])
        }
        NativeWindowCaptionLayer.dialogueText(text, formatting: content, fontSize: Double(fontSize))
            .foregroundStyle(appearance.textColor)
            .shadow(color: .black.opacity(0.85), radius: 4, x: 0, y: 2)
            .shadow(color: .black.opacity(0.6), radius: 8, x: 0, y: 4)
            .multilineTextAlignment(.center)
            .lineLimit(ImmersiveCaptionPolicy.ribbonLineLimit(width: maxWidth, fontSize: fontSize))
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            // The plate fits the line, as in the window; only the room reserved for it is wide.
            .background(appearance.backgroundColor, in: RoundedRectangle(cornerRadius: VPRadius.caption, style: .continuous))
            .frame(maxWidth: maxWidth)
    }
}

/// RealityView centres the attachment. Reserve an equally tall transparent
/// half so the ribbon starts at the anchor, or ends there in imported rooms
/// where the controls and their taller menus sit just below the movie.
struct ImmersiveCaptionTopAnchor: Layout {
    var anchorsBottom = false

    private func measure(_ caption: LayoutSubview, width: CGFloat?) -> CGSize {
        caption.sizeThatFits(.init(width: width, height: nil))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let caption = subviews.first else { return .zero }
        let ribbon = measure(caption, width: proposal.width)
        return CGSize(width: ribbon.width, height: ribbon.height * 2)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let caption = subviews.first else { return }
        let ribbon = measure(caption, width: bounds.width)
        caption.place(at: CGPoint(x: bounds.midX, y: bounds.midY),
                      anchor: anchorsBottom ? .bottom : .top, proposal: .init(ribbon))
    }
}

/// Both surfaces read the session's already timed display set. SwiftUI
/// observes model.parts directly, including when entering a room mid-cue.
@MainActor
struct ImmersiveEmbeddedCaptions {
    let model: VPSubtitleModel

    var content: NativeWindowCaptionContent? {
        let groups = KSEmbeddedCaptionPolicy.groupedText(model.parts.filter { $0.textPosition == nil })
        return .plain(groups.map { $0.text.string }.joined(separator: "\n"))
    }

    var pictureParts: [VPSubtitlePart] {
        model.parts.filter { $0.image != nil || $0.textPosition != nil }
    }

    var regions: [BitmapCaptionOverlay.Region] {
        KSEmbeddedCaptionPolicy.bitmapRegions(model.parts)
    }
}

/// Bitmaps and ASS signs belong to the picture, not the text ribbon or the
/// room's backing mesh. Map the entire display set onto one normalized plane.
struct ImmersiveBitmapCaptions: View {
    @Environment(AppState.self) private var appState
    @Environment(VPPlayerEngine.self) private var engine
    static let canvas = CGSize(width: 1920, height: 1080)
    static let id = "immersiveBitmapCaptions"

    static func currentParts(engine: VPPlayerEngine, appState: AppState) -> [VPSubtitlePart] {
        guard !appState.isNativePlayerExpanded, !engine.hasPlaybackEnded, engine.playbackState != .failed,
              engine.subtitlesEnabled, engine.selectedSubtitleTrack < 0 else { return [] }
        return engine.roomEmbeddedCaptions?.pictureParts ?? []
    }

    static func currentRegions(engine: VPPlayerEngine, appState: AppState) -> [BitmapCaptionOverlay.Region] {
        KSEmbeddedCaptionPolicy.bitmapRegions(currentParts(engine: engine, appState: appState))
    }

    var body: some View {
        let parts = Self.currentParts(engine: engine, appState: appState)
        if !parts.isEmpty {
            EmbeddedSubtitleOverlay(parts: parts, fontSize: PlayerCaptionSizePolicy.immersiveFontSize(
                fontSize: engine.subtitleFontSizeOverride ?? SubtitleSettingsPolicy.defaultFontSize, base: 48),
                appearance: engine.subtitleTextAppearance, topInset: 0, bottomInset: 0,
                videoAspectRatio: Self.canvas.width / Self.canvas.height, fillsVideoSurface: false)
                .frame(width: Self.canvas.width, height: Self.canvas.height)
                .allowsHitTesting(false)
                .transaction { transaction in
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                }
        }
    }

    static func attach(_ panel: Entity?, to picture: Entity, size: SIMD2<Float>, canvasMetres: CGSize) {
        // Follow seat, pose and visibility changes with the fitted XY video
        // plane, even when the USDZ author's original screen lies in XZ.
        for child in Array(picture.children) where child.name == id && child !== panel {
            child.removeFromParent()
        }
        guard let panel, canvasMetres.width > 0, canvasMetres.height > 0 else { return }
        if panel.parent !== picture {
            panel.name = id
            picture.addChild(panel)
            panel.position = [0, 0, RoomScreenPicture.lift]
        }
        let scale = SIMD3<Float>(size.x / Float(canvasMetres.width), size.y / Float(canvasMetres.height), 1)
        if panel.scale != scale { panel.scale = scale }
    }
}

struct ImmersiveScreenCaptions: View {
    @Environment(AppState.self) private var appState
    @Environment(VPPlayerEngine.self) private var engine
    let baseFontSize: CGFloat
    let fallbackFontSize: Double
    let maxWidth: CGFloat
    var anchorsBottom = false

    static func currentCaption(engine: VPPlayerEngine, appState: AppState) -> NativeWindowCaptionContent? {
        ImmersiveCaptionPolicy.content(nativeOwnsPresentation: appState.isNativePlayerExpanded,
            hasPlaybackEnded: engine.hasPlaybackEnded, subtitlesEnabled: engine.subtitlesEnabled,
            loadedTextSelected: engine.hasSelectedLoadedTextSubtitle, loadedText: engine.currentSubtitleText,
            loadedFormatting: engine.currentSubtitleFormatting, loadedForcedSigns: {
                guard let player = appState.activeAVPlayer else { return nil }
                return appState.activeNativeCaptionPresentation?.loadedForcedCaptionContent(
                    language: engine.selectedLoadedSubtitleLanguage, at: engine.currentTime, player: player)
            }) {
                if let embedded = engine.roomEmbeddedCaptions {
                    return engine.selectedSubtitleTrack < 0 ? embedded.content : nil
                }
                guard let player = appState.activeAVPlayer else { return nil }
                return appState.activeNativeCaptionPresentation?.captionContentForImmersiveScreen(
                    player: player, at: engine.currentTime)
            }
    }

    var body: some View {
        Group {
            let caption = Self.currentCaption(engine: engine, appState: appState)
            if !appState.isNativePlayerExpanded, caption != nil || engine.secondSubtitleText != nil {
                ImmersiveCaptionTopAnchor(anchorsBottom: anchorsBottom) {
                    PlayerRoomCaptionPair(engine: engine, primary: caption,
                        fontSize: PlayerCaptionSizePolicy.immersiveFontSize(
                            fontSize: engine.subtitleFontSizeOverride ?? fallbackFontSize, base: baseFontSize),
                        maxWidth: maxWidth)
                }
            }
        }
        .allowsHitTesting(false)
        // A timed cue must not inherit a room-controls animation when it
        // appears or clears on the same update.
        .transaction { transaction in
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
    }
}

// MARK: - Subtitle Sizing by Preset

extension ScreenSizePreset {
    /// Fraction of the screen's width that subtitles may occupy.
    static let subtitleWidthFraction: CGFloat = 0.8

    /// Design points per metre of subtitle width, not a display conversion.
    ///
    /// Every preset below resolves to exactly this — 1200/4.8, 2000/8, 3200/12.8
    /// — at the reference distance. Aster uses this canvas at the Balanced
    /// seat and converts points to physical units using the scene's metrics.
    static let subtitlePointsPerMetre: CGFloat = 250

    /// Subtitle width cap for a screen of the given width in metres.
    static func subtitleMaxWidth(forScreenWidthMetres width: CGFloat) -> CGFloat {
        max(600, width * subtitleWidthFraction * subtitlePointsPerMetre)
    }

    /// Font size for 3D subtitles, scaled by viewing distance.
    var subtitleFontSize: CGFloat {
        switch self {
        case .personal: 36
        case .cinema:   60
        case .imax:     80
        }
    }

    /// Maximum subtitle width (80% of screen width), in points for the SwiftUI
    /// attachment. Because attachments are rendered at 1 point ≈ 1mm at arm's
    /// length, distant presets need proportionally larger widths.
    var subtitleMaxWidth: CGFloat {
        switch self {
        case .personal: 1200   // 80% of 6m ≈ 4.8m → ~1200pt at scale
        case .cinema:   2000   // 80% of 10m
        case .imax:     3200   // 80% of 16m
        }
    }

    /// Vertical offset (meters) below the screen center for subtitle placement.
    /// Calculated as: (height / 2) + small gap so subtitles sit just below the
    /// bottom edge of the cinema screen.
    var subtitleVerticalOffset: Float {
        let halfHeight = height / 2
        let gap: Float = 0.15  // 15 cm below screen edge
        return halfHeight + gap
    }
}
#endif
