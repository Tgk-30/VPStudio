import SwiftUI

enum KSEmbeddedCaptionPolicy {
    struct TextGroup {
        var position: VPTextPosition
        let text: NSMutableAttributedString
    }

    static func displayText(_ text: NSAttributedString) -> NSAttributedString {
        displayText(text, limit: SubtitleParser.maximumActiveTextCharacters)
    }

    private static func displayText(_ text: NSAttributedString, limit: Int) -> NSAttributedString {
        // Don't split a composed letter or emoji when applying the frame budget.
        let length = limit < text.length
            ? (text.string as NSString).rangeOfComposedCharacterSequence(at: limit).location : text.length
        let bounded = NSMutableAttributedString(attributedString: text.attributedSubstring(
            from: NSRange(location: 0, length: length)))
        // The decoder supplies a package-wide font. Let the app's saved caption
        // size win while retaining emphasis and other attributed text styles.
        bounded.removeAttribute(.font, range: NSRange(location: 0, length: bounded.length))
        bounded.removeAttribute(.foregroundColor, range: NSRange(location: 0, length: bounded.length))
        bounded.removeAttribute(.backgroundColor, range: NSRange(location: 0, length: bounded.length))
        return bounded
    }

    static func bitmapRegions(_ parts: [VPSubtitlePart]) -> [BitmapCaptionOverlay.Region] {
        parts.compactMap { part -> BitmapCaptionOverlay.Region? in
            guard let image = part.image else { return nil }
            return .init(image: Image(decorative: image, scale: 1),
                         size: CGSize(width: image.width, height: image.height),
                         origin: part.origin, canvas: part.bitmapCanvasSize)
        }
    }

    static func groupedText(_ parts: [VPSubtitlePart]) -> [TextGroup] {
        let lineBreak = NSAttributedString(string: "\n")
        var groups: [TextGroup] = []
        var remaining = SubtitleParser.maximumActiveTextCharacters
        func margin(_ value: CGFloat) -> CGFloat { value.isFinite ? max(value, 0) : 0 }

        for part in parts.prefix(SubtitleParser.maximumActiveCueCount) {
            guard remaining > 0, part.image == nil, let text = part.text, text.length > 0 else { continue }
            let position = part.textPosition ?? .standard
            let group = groups.firstIndex { existing in
                existing.position.horizontal == position.horizontal && existing.position.vertical == position.vertical
            }
            let separatorLength = group == nil ? 0 : lineBreak.length
            guard remaining > separatorLength else { continue }
            let cue = displayText(text, limit: remaining - separatorLength)
            guard cue.length > 0 else { continue }
            remaining -= cue.length + separatorLength
            if let group {
                // Same-anchor cues form one readable stack, in decoder order.
                // Use the larger inset so no cue is moved into a reserved edge.
                groups[group].text.append(lineBreak)
                groups[group].text.append(cue)
                groups[group].position.leftMargin = max(groups[group].position.leftMargin, margin(position.leftMargin))
                groups[group].position.rightMargin = max(groups[group].position.rightMargin, margin(position.rightMargin))
                groups[group].position.verticalMargin = max(groups[group].position.verticalMargin, margin(position.verticalMargin))
            } else {
                var safePosition = position
                safePosition.leftMargin = margin(position.leftMargin)
                safePosition.rightMargin = margin(position.rightMargin)
                safePosition.verticalMargin = margin(position.verticalMargin)
                groups.append(.init(position: safePosition, text: NSMutableAttributedString(attributedString: cue)))
            }
        }
        return groups
    }
}

/// Draws timed text and bitmap subtitles over the decoded picture.
struct EmbeddedSubtitleOverlay: View {
    let parts: [VPSubtitlePart]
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
        let parts = Array(parts.prefix(VPSubtitleModel.maximumActiveCues))
        let regions = KSEmbeddedCaptionPolicy.bitmapRegions(parts)
        ZStack {
            if !regions.isEmpty {
                BitmapCaptionOverlay(regions: regions, videoAspectRatio: videoAspectRatio,
                    fillsVideoSurface: fillsVideoSurface, topControlInset: topInset,
                    bottomControlInset: bitmapBottomControlInset, fallbackBottomInset: bottomInset, pictureFraming: pictureFraming)
                .ignoresSafeArea()
            }
            textLayer(parts)
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func textLayer(_ parts: [VPSubtitlePart]) -> some View {
        let groups = KSEmbeddedCaptionPolicy.groupedText(parts)
        if groups.count == 1, let group = groups.first,
           parts.allSatisfy({ $0.image == nil && $0.textPosition == nil }),
           let dialogue = NativeWindowCaptionContent.plain(group.text.string) {
            // Share picture fitting, not text conversion. ASS positions and
            // mixed image sets keep their own authored placement below.
            WindowCaptionStage(content: dialogue, topInset: topInset, bottomInset: bottomInset,
                videoAspectRatio: videoAspectRatio, fontSize: fontSize, fillsVideoSurface: fillsVideoSurface,
                pictureFraming: pictureFraming, dialoguePosition: dialoguePosition) { _, _, _, fittedSize in
                capsule(group.text, fittedSize: fittedSize)
            }
        } else if !groups.isEmpty {
            GeometryReader { stage in
                // Align signs to the fitted picture, not the window's black bars.
                let picture = NativeWindowCaptionGeometry.Canvas(stage: stage.size, videoAspectRatio: videoAspectRatio,
                    topInset: 0, bottomInset: 0, fillsVideoSurface: fillsVideoSurface,
                    pictureFraming: pictureFraming)?.visiblePicture ?? CGRect(origin: .zero, size: stage.size)
                // The control bar is measured from the stage bottom. Do not
                // reserve the letterbox twice on a short or wide picture.
                anchoredText(groups, bottomBarOutsidePicture: stage.size.height - picture.maxY)
                    .frame(width: picture.width, height: picture.height)
                    .position(x: picture.midX, y: picture.midY)
            }
        }
    }

    private func anchoredText(_ groups: [KSEmbeddedCaptionPolicy.TextGroup],
                              bottomBarOutsidePicture: CGFloat = 0) -> some View {
        Group {
            if groups.count > 1 {
                GeometryReader { canvas in
                    ViewThatFits(in: .vertical) {
                        KSCaptionAnchorLayout(canvas: canvas.size, positions: groups.map(\.position)) {
                            ForEach(groups.indices, id: \.self) { index in
                                capsule(groups[index].text)
                            }
                        }
                        // A short window can have space for the words but
                        // not a separate padded capsule for every anchor.
                        capsule(stackedText(groups))
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    }
                    .clipped()
                }
            } else if let group = groups.first {
                let position = group.position
                capsule(group.text)
                    .padding(position.edgeInsets)
                    .frame(maxWidth: .infinity, maxHeight: .infinity,
                        alignment: Alignment(horizontal: position.horizontalAlignment, vertical: position.verticalAlignment))
                    .clipped()
            }
        }
        // Text uses a padded plane. Image captions map the full picture
        // first and then avoid the visible controls as a display set.
        .padding(.horizontal, 40)
        .padding(.top, topInset.isFinite ? max(0, topInset) : 0)
        .padding(.bottom, max(0, bottomInset - bottomBarOutsidePicture))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func capsule(_ text: NSAttributedString, fittedSize: Double? = nil) -> some View {
        Text(AttributedString(text))
            .font(.system(size: fittedSize ?? fontSize, weight: .medium))
            .foregroundStyle(appearance.textColor)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16).padding(.vertical, 8)
            .background(appearance.backgroundColor, in: RoundedRectangle(cornerRadius: VPRadius.caption, style: .continuous))
    }

    private func stackedText(_ groups: [KSEmbeddedCaptionPolicy.TextGroup]) -> NSAttributedString {
        let result = NSMutableAttributedString(string: "")
        for group in groups {
            if result.length > 0 { result.append(NSAttributedString(string: "\n")) }
            result.append(group.text)
        }
        return result
    }
}

private struct KSCaptionAnchorLayout: Layout {
    let canvas: CGSize
    let positions: [VPTextPosition]

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        // Let ViewThatFits try the stacked caption rather than drawing an
        // overlapping or clipped set of authored anchors.
        placements(for: subviews) != nil ? canvas : CGSize(width: canvas.width, height: canvas.height + 1)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let arranged = placements(for: subviews) else { return }
        for (view, placement) in zip(subviews, arranged) {
            view.place(at: CGPoint(x: bounds.minX + placement.frame.minX, y: bounds.minY + placement.frame.minY),
                anchor: .topLeading, proposal: ProposedViewSize(width: placement.width, height: nil))
        }
    }

    private func placements(for subviews: Subviews) -> [(frame: CGRect, width: CGFloat)]? {
        guard canvas.width.isFinite, canvas.height.isFinite, canvas.width > 0, canvas.height > 0,
              subviews.count == positions.count else { return nil }
        var preferred: [CGRect] = []
        var widths: [CGFloat] = []
        for (view, position) in zip(subviews, positions) {
            let insets = position.edgeInsets
            let width = canvas.width - insets.leading - insets.trailing
            let height = canvas.height - insets.top - insets.bottom
            guard width > 0, height > 0 else { return nil }
            let measured = view.sizeThatFits(ProposedViewSize(width: width, height: nil))
            guard measured.width <= width, measured.height <= height else { return nil }
            let x = switch position.horizontal {
            case .leading: insets.leading
            case .trailing: canvas.width - insets.trailing - measured.width
            default: (canvas.width - measured.width) / 2
            }
            let y = switch position.vertical {
            case .top: insets.top
            case .bottom: canvas.height - insets.bottom - measured.height
            default: (canvas.height - measured.height) / 2
            }
            preferred.append(CGRect(origin: CGPoint(x: x, y: y), size: measured))
            widths.append(width)
        }
        return WindowCaptionCollisionPlacement.separate(preferred, minimumY: 0, maximumY: canvas.height, gap: 8)
            .map { Array(zip($0, widths)) }
    }
}
