import SwiftUI

enum WindowCaptionPosition {
    static let range = 10...95

    static func tapped(y: CGFloat, height: CGFloat) -> Int? {
        guard y.isFinite, height.isFinite, height > 0 else { return nil }
        let value = Int((min(1, max(0, y / height)) * 100).rounded())
        return min(range.upperBound, max(range.lowerBound, value))
    }

    /// Interpolate over the cue's travel rather than changing from a top to
    /// a bottom anchor at 50%, which would jump by a whole line of text.
    static func origin(percent: Int, height: CGFloat, picture: CGRect, lane: CGRect) -> CGFloat {
        let fraction = CGFloat(min(range.upperBound, max(range.lowerBound, percent))) / 100
        let y = picture.minY + (picture.height - height) * fraction
        return max(lane.minY, min(lane.maxY - height, y))
    }
}

enum NativeWindowCaptionGeometry {
    static func unobstructedRect(stage: CGSize, topInset: CGFloat, bottomInset: CGFloat) -> CGRect? {
        guard stage.width.isFinite, stage.height.isFinite, stage.width > 0, stage.height > 0 else { return nil }
        let top = topInset.isFinite ? max(0, topInset) : 0
        let bottom = stage.height - (bottomInset.isFinite ? max(0, bottomInset) : 0)
        guard bottom > top else { return nil }
        return CGRect(x: 0, y: top, width: stage.width, height: bottom - top)
    }

    struct Canvas {
        let picture: CGRect
        let visiblePicture: CGRect
        let usable: CGRect
        private let clearOfChrome: ClosedRange<CGFloat>

        init?(stage: CGSize, videoAspectRatio: CGFloat?, topInset: CGFloat, bottomInset: CGFloat,
              fillsVideoSurface: Bool = false, pictureFraming: PlayerPictureFraming = .fit) {
            guard let clearance = NativeWindowCaptionGeometry.unobstructedRect(stage: stage,
                topInset: topInset, bottomInset: bottomInset) else { return nil }
            let stageRect = CGRect(origin: .zero, size: stage)
            let ratio = videoAspectRatio.flatMap { (0.05...20).contains($0) ? $0 : nil } ?? stage.width / stage.height
            let width = fillsVideoSurface ? max(stage.width, stage.height * ratio) : min(stage.width, stage.height * ratio)
            let height = width / ratio
            let fitted = CGRect(x: (stage.width - width) / 2, y: (stage.height - height) / 2, width: width, height: height)
            if !fillsVideoSurface, let bounds = PlayerPictureFraming.Stage(stage, ratio: videoAspectRatio) {
                picture = fitted.applying(pictureFraming.transform(in: bounds))
                visiblePicture = pictureFraming.mapping(in: bounds).visible
            } else {
                picture = fitted
                visiblePicture = picture.intersection(stageRect)
            }
            let margin = min(16, visiblePicture.width / 10, visiblePicture.height / 10)
            let top = max(visiblePicture.minY + margin, clearance.minY)
            let bottom = min(visiblePicture.maxY - margin, clearance.maxY)
            guard bottom - top >= 36, visiblePicture.width - 2 * margin >= 48 else { return nil }
            usable = CGRect(x: visiblePicture.minX + margin, y: top, width: visiblePicture.width - 2 * margin, height: bottom - top)
            clearOfChrome = clearance.minY...clearance.maxY
        }

        var dialogueClearanceHeight: CGFloat { clearOfChrome.upperBound - clearOfChrome.lowerBound }

        func authoredWidth(for placement: NativeWindowCaptionContent.Placement) -> CGFloat? {
            placement.width.map { min(usable.width, picture.width * $0) }
        }

        func dialogueFrame(size: CGSize, widthLimit: CGFloat? = nil) -> CGRect {
            let width = min(size.width, widthLimit ?? usable.width)
            // Dialogue belongs on the fitted picture, not at the bottom of
            // the enclosing window. A large multiline cue can borrow the
            // letterbox rather than being clipped to the picture's height.
            let verticalBounds = size.height <= usable.height ? usable.minY...usable.maxY : clearOfChrome
            let height = min(size.height, verticalBounds.upperBound - verticalBounds.lowerBound)
            let bottom = min(verticalBounds.upperBound, max(usable.maxY, verticalBounds.lowerBound + height))
            return CGRect(x: usable.midX - width / 2, y: bottom - height, width: width, height: height)
        }

        func moving(_ dialogue: CGRect, to percent: Int, avoiding signs: [CGRect]) -> CGRect? {
            var preferred = dialogue
            // The automatic fit may already be borrowing a letterbox for
            // a long cue. Never reintroduce clipping to honor a preference.
            let lane = dialogue.height > usable.height
                ? CGRect(x: usable.minX, y: clearOfChrome.lowerBound, width: usable.width, height: dialogueClearanceHeight)
                : usable
            preferred.origin.y = WindowCaptionPosition.origin(percent: percent, height: dialogue.height,
                picture: visiblePicture, lane: lane)
            guard !signs.isEmpty else { return preferred }
            return WindowCaptionCollisionPlacement.separate([preferred], minimumY: lane.minY, maximumY: lane.maxY,
                gap: 8, fixed: signs)?.first
        }

        func frame(for placement: NativeWindowCaptionContent.Placement, size: CGSize) -> CGRect {
            let width = min(size.width, usable.width), height = min(size.height, usable.height)
            let x = picture.minX + picture.width * placement.x - width * placement.horizontal.fraction
            let y = picture.minY + picture.height * placement.y - height * placement.vertical.fraction
            return CGRect(x: min(max(x, usable.minX), usable.maxX - width),
                          y: min(max(y, usable.minY), usable.maxY - height), width: width, height: height)
        }

        func signFrames(for signs: [(placement: NativeWindowCaptionContent.Placement, size: CGSize)],
                        above dialogue: CGRect?) -> [CGRect]? {
            guard !signs.isEmpty else { return [] }
            let gap: CGFloat = 8
            let bottom = min(usable.maxY, dialogue.map { $0.minY - gap } ?? usable.maxY)
            guard signs.allSatisfy({ $0.size.height <= bottom - usable.minY }) else { return nil }
            let preferred = signs.map { sign -> CGRect in
                var frame = frame(for: sign.placement, size: sign.size)
                frame.origin.y = min(frame.minY, bottom - frame.height)
                return frame
            }

            return WindowCaptionCollisionPlacement.separate(preferred, minimumY: usable.minY,
                maximumY: bottom, gap: gap)
        }
    }
}

enum WindowCaptionCollisionPlacement {
    static func separate(_ preferred: [CGRect], minimumY: CGFloat, maximumY: CGFloat, gap: CGFloat,
                         fixed: [CGRect] = []) -> [CGRect]? {
        func conflicts(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
            lhs.minX < rhs.maxX && lhs.maxX > rhs.minX
                && lhs.minY < rhs.maxY + gap && lhs.maxY + gap > rhs.minY
        }
        var frames = [CGRect?](repeating: nil, count: preferred.count)
        var occupied = fixed
        // Keep unaffected signs at their authored positions. A moved sign
        // must not cover a third cue that already had space of its own.
        for index in preferred.indices where !fixed.contains(where: { conflicts(preferred[index], $0) }) && !preferred.indices.contains(where: {
            $0 != index && conflicts(preferred[index], preferred[$0])
        }) {
            frames[index] = preferred[index]
            occupied.append(preferred[index])
        }
        for index in preferred.indices where frames[index] == nil {
            let frame = preferred[index]
            let possibleY = [frame.minY] + occupied.flatMap { [$0.maxY + gap, $0.minY - gap - frame.height] }
            let allowed = possibleY.compactMap { y -> CGRect? in
                guard y >= minimumY, y <= maximumY - frame.height else { return nil }
                var candidate = frame
                candidate.origin.y = y
                return occupied.contains { conflicts(candidate, $0) } ? nil : candidate
            }
            guard let nearest = allowed.min(by: {
                let lhs = abs($0.minY - frame.minY), rhs = abs($1.minY - frame.minY)
                return lhs == rhs ? $0.minY > $1.minY : lhs < rhs
            }) else { return nil }
            frames[index] = nearest
            occupied.append(nearest)
        }
        return frames.compactMap { $0 }
    }
}

/// A windowed layer only. The same native item still owns Apple Expanded
/// playback and AVKit continues to draw its own captions there.
struct NativeWindowCaptionLayer: View, Equatable {
    let content: NativeWindowCaptionContent
    let fontSize: Double
    let appearance: SubtitleTextAppearance
    let topInset: CGFloat
    let bottomInset: CGFloat
    let videoAspectRatio: CGFloat?
    var fillsVideoSurface = false
    var pictureFraming = PlayerPictureFraming.fit
    var dialoguePosition: Int?

    var body: some View {
        WindowCaptionStage(content: content, topInset: topInset, bottomInset: bottomInset,
            videoAspectRatio: videoAspectRatio, fontSize: fontSize, fillsVideoSurface: fillsVideoSurface,
            pictureFraming: pictureFraming, dialoguePosition: dialoguePosition) { runs, alignment, _, fittedSize in
            Text(Self.styledText(runs, fontSize: fittedSize))
                .foregroundStyle(appearance.textColor)
                .multilineTextAlignment(alignment)
                .padding(.horizontal, 16).padding(.vertical, 8)
                .background(appearance.backgroundColor, in: RoundedRectangle(cornerRadius: VPRadius.caption, style: .continuous))
                .clipped()
        }
        .allowsHitTesting(false)
    }

    static func styledText(_ runs: [NativeWindowCaptionContent.Run], fontSize: Double) -> AttributedString {
        var result = AttributedString()
        // SwiftUI text does not position native ruby above the base. Keep
        // the pronunciation readable, distinct, and secondary in the window.
        var readingBudget = max(0, SubtitleParser.maximumActiveTextCharacters - runs.reduce(0) { $0 + $1.text.count })
        for run in runs {
            var span = AttributedString(run.text)
            let font = Font.system(size: fontSize, weight: run.emphasis.contains(.bold) ? .bold : .medium)
            span.font = run.emphasis.contains(.italic) ? font.italic() : font
            if run.emphasis.contains(.underline) { span.underlineStyle = .single }
            result += span
            if let reading = run.rubyReading, reading.count + 3 <= readingBudget {
                var annotation = AttributedString(" (\(reading))")
                annotation.font = .system(size: max(12, fontSize * 0.72), weight: .medium)
                result += annotation
                readingBudget -= reading.count + 3
            }
        }
        return result
    }

    static func dialogueText(_ text: String, formatting: NativeWindowCaptionContent?, fontSize: Double) -> Text {
        if let formatting { return Text(styledText(formatting.stackedRuns, fontSize: fontSize)) }
        return Text(text).font(.system(size: fontSize, weight: .medium))
    }
}

struct CompatibilityLoadedSubtitleOverlay: View {
    let text: String?
    let formatting: NativeWindowCaptionContent?
    let fontSize: Double
    let appearance: SubtitleTextAppearance
    let topInset: CGFloat
    let bottomInset: CGFloat
    let videoAspectRatio: CGFloat?
    let fillsVideoSurface: Bool
    var pictureFraming = PlayerPictureFraming.fit
    var dialoguePosition: Int?
    let onChangeFontSize: (Double) -> Void
    let onTap: () -> Void

    var body: some View {
        if let parts = formatting?.bitmapParts, !parts.isEmpty {
            BitmapCaptionOverlay(regions: KSEmbeddedCaptionPolicy.bitmapRegions(parts),
                videoAspectRatio: videoAspectRatio, fillsVideoSurface: fillsVideoSurface,
                topControlInset: topInset, bottomControlInset: bottomInset,
                fallbackBottomInset: bottomInset, pictureFraming: pictureFraming)
                .ignoresSafeArea()
                .allowsHitTesting(false)
        } else if let text, !text.isEmpty, let content = formatting ?? .plain(text) {
            WindowCaptionStage(content: content, topInset: topInset, bottomInset: bottomInset,
                videoAspectRatio: videoAspectRatio, fontSize: fontSize, fillsVideoSurface: fillsVideoSurface,
                pictureFraming: pictureFraming, dialoguePosition: dialoguePosition) { runs, alignment, positioned, fittedSize in
                let capsule = Text(NativeWindowCaptionLayer.styledText(runs, fontSize: fittedSize))
                    .foregroundStyle(appearance.textColor)
                    .shadow(color: .black.opacity(0.5), radius: 3, x: 0, y: 1)
                    .multilineTextAlignment(alignment)
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .background(appearance.backgroundColor, in: RoundedRectangle(cornerRadius: VPRadius.caption, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: VPRadius.caption, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 0.5) }
                    .clipped()
                if positioned {
                    // Signs can cover the seek zones. Leave those gestures on the picture.
                    capsule.allowsHitTesting(false)
                } else {
                    capsule
                        .contextMenu {
                            ForEach([18.0, 22.0, 26.0, 30.0, 36.0, 42.0], id: \.self) { size in
                                Button("Size \(Int(size))pt") { onChangeFontSize(size) }
                            }
                        }
                        .onTapGesture(perform: onTap)
                }
            }
        }
    }
}

enum WindowCaptionFitPolicy {
    static let readableFallbackSize: Double = 18

    struct Variant: Hashable {
        let size: Double
        let dialogueOnly: Bool
    }

    static func sizes(preferred: Double) -> [Double] {
        let preferred = SubtitleSettingsPolicy.clampedFontSize(preferred)
        return [preferred] + [42, 36, 30, 26, 22, readableFallbackSize].filter { $0 < preferred }
    }

    static func usableWidth(in clearance: CGRect) -> CGFloat {
        clearance.width - 2 * min(40, clearance.width * 0.1)
    }

    static func fits(_ size: CGSize, in clearance: CGRect) -> Bool {
        size.width > 0 && size.width <= usableWidth(in: clearance) && size.height > 0 && size.height <= clearance.height
    }

    static func variants(preferred: Double, canSeparateDialogue: Bool) -> [Variant] {
        let sizes = sizes(preferred: preferred)
        let combined = sizes.map { Variant(size: $0, dialogueOnly: false) }
        // The full cue gets every size before we try leaving a sign out.
        return canSeparateDialogue ? combined + sizes.map { .init(size: $0, dialogueOnly: true) } : combined
    }
}

struct WindowCaptionStage<Capsule: View>: View {
    let content: NativeWindowCaptionContent
    let topInset: CGFloat
    let bottomInset: CGFloat
    let videoAspectRatio: CGFloat?
    let fontSize: Double
    var fillsVideoSurface = false
    var pictureFraming = PlayerPictureFraming.fit
    var dialoguePosition: Int?
    @ViewBuilder let capsule: ([NativeWindowCaptionContent.Run], TextAlignment, _ positioned: Bool, Double) -> Capsule

    var body: some View {
        GeometryReader { stage in
            if let clearance = captionClearance(in: stage.size) {
                ViewThatFits(in: .vertical) {
                    if let canvas = NativeWindowCaptionGeometry.Canvas(stage: stage.size, videoAspectRatio: videoAspectRatio,
                        topInset: clearance.minY, bottomInset: stage.size.height - clearance.maxY,
                        fillsVideoSurface: fillsVideoSurface, pictureFraming: pictureFraming) {
                        captionLayout(stage: stage.size, canvas: canvas)
                        if !content.positioned.isEmpty {
                            NativeWindowCaptionLayout(stage: stage.size, canvas: canvas, hasDialogue: true, placements: [],
                                dialoguePosition: content.dialogue.isEmpty ? nil : dialoguePosition) {
                                capsule(content.stackedRuns, .center, false, fontSize).reportsPlayerCaptionFrame()
                            }
                        }
                    }
                    compactCandidates(stage: stage.size, clearance: clearance)
                    // An unusually large cue can exceed even the readable
                    // minimum. Keep the existing bounded dialogue fallback.
                    boundedFallback(clearance: clearance)
                }
                .frame(width: stage.size.width, height: stage.size.height)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func captionClearance(in size: CGSize) -> CGRect? {
        guard let free = NativeWindowCaptionGeometry.unobstructedRect(stage: size,
            topInset: topInset, bottomInset: bottomInset) else { return nil }
        guard !fillsVideoSurface, let stage = PlayerPictureFraming.Stage(size, ratio: videoAspectRatio) else { return free }
        let clear = free.intersection(pictureFraming.mapping(in: stage).visible)
        // A very shallow movie can be completely behind the transport.
        // Prefer the picture, but keep the readable fallback in the free
        // lane instead of dropping dialogue when not even one line fits.
        let minimum = min(SubtitleSettingsPolicy.clampedFontSize(fontSize), WindowCaptionFitPolicy.readableFallbackSize)
        return clear.height >= minimum + 24 && clear.width >= 48 ? clear : free
    }

    @ViewBuilder
    private func compactCandidates(stage: CGSize, clearance: CGRect) -> some View {
        let stacked = content.stackedRuns
        if !stacked.isEmpty {
            let variants = WindowCaptionFitPolicy.variants(preferred: fontSize,
                canSeparateDialogue: !content.positioned.isEmpty && !content.dialogue.isEmpty)
            ForEach(variants, id: \.self) { variant in
                WindowCaptionFitLayout(stage: stage, clearance: clearance,
                    dialoguePosition: content.dialogue.isEmpty ? nil : dialoguePosition) {
                    capsule(variant.dialogueOnly ? content.dialogue : stacked, .center, false, variant.size)
                        .reportsPlayerCaptionFrame()
                }
            }
        }
    }

    @ViewBuilder
    private func boundedFallback(clearance: CGRect) -> some View {
        let minimum = min(SubtitleSettingsPolicy.clampedFontSize(fontSize), WindowCaptionFitPolicy.readableFallbackSize)
        let runs = content.dialogue.isEmpty ? content.stackedRuns : content.dialogue
        if !runs.isEmpty, clearance.height >= minimum + 24 {
            capsule(runs, .center, false, minimum).reportsPlayerCaptionFrame()
                .padding(.horizontal, min(40, clearance.width * 0.1))
                .frame(width: clearance.width, height: clearance.height, alignment: .bottom)
                .clipped()
                .position(x: clearance.midX, y: clearance.midY)
        } else {
            Color.clear.accessibilityHidden(true)
        }
    }

    private func captionLayout(stage: CGSize, canvas: NativeWindowCaptionGeometry.Canvas) -> some View {
        NativeWindowCaptionLayout(stage: stage, canvas: canvas,
            hasDialogue: !content.dialogue.isEmpty, placements: content.positioned.map(\.placement),
            dialoguePosition: dialoguePosition,
            minimumSignWidth: max(48, fontSize * 2 + 32)) {
            if !content.dialogue.isEmpty {
                capsule(content.dialogue, .center, false, fontSize).reportsPlayerCaptionFrame()
            }
            ForEach(content.positioned.indices, id: \.self) { index in
                let cue = content.positioned[index]
                let alignment: TextAlignment = switch cue.placement.textAlignment {
                case .first: .leading
                case .center: .center
                case .last: .trailing
                }
                let boxAlignment: Alignment = switch cue.placement.textAlignment {
                case .first: .leading
                case .center: .center
                case .last: .trailing
                }
                capsule(cue.runs, alignment, true, fontSize).reportsPlayerCaptionFrame()
                    // Keep the cue box's position independent of alignment
                    // inside it. Its plate can stay fitted to the glyphs.
                    .frame(width: canvas.authoredWidth(for: cue.placement), alignment: boxAlignment)
                    .environment(\.layoutDirection, .leftToRight)
            }
        }
    }
}

private struct WindowCaptionFitLayout: Layout {
    let stage: CGSize
    let clearance: CGRect
    let dialoguePosition: Int?

    private var measurement: ProposedViewSize {
        .init(width: WindowCaptionFitPolicy.usableWidth(in: clearance), height: nil)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let caption = subviews.first, WindowCaptionFitPolicy.fits(caption.sizeThatFits(measurement), in: clearance) else {
            return CGSize(width: stage.width, height: stage.height + 1)
        }
        return stage
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let caption = subviews.first else { return }
        let bottom = dialoguePosition.map { percent in
            let height = caption.sizeThatFits(measurement).height
            return WindowCaptionPosition.origin(percent: percent, height: height,
                picture: CGRect(origin: .zero, size: stage), lane: clearance) + height
        } ?? clearance.maxY
        caption.place(at: .init(x: bounds.minX + clearance.midX, y: bounds.minY + bottom),
            anchor: .bottom, proposal: measurement)
    }
}

private struct NativeWindowCaptionLayout: Layout {
    let stage: CGSize
    let canvas: NativeWindowCaptionGeometry.Canvas
    let hasDialogue: Bool
    let placements: [NativeWindowCaptionContent.Placement]
    let dialoguePosition: Int?
    var minimumSignWidth: CGFloat = 48

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        // Report an overflow so ViewThatFits selects the stacked text rather
        // than painting over dialogue or clipping a positioned caption.
        frames(for: subviews) == nil ? CGSize(width: stage.width, height: stage.height + 1) : stage
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let frames = frames(for: subviews) else { return }
        for (view, frame) in zip(subviews, frames) {
            view.place(at: .init(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                anchor: .topLeading, proposal: .init(frame.size))
        }
    }

    private func frames(for subviews: Subviews) -> [CGRect]? {
        let dialogue: CGRect?
        if hasDialogue, let view = subviews.first {
            guard let frame = dialogueFrame(for: view) else { return nil }
            dialogue = frame
        } else {
            dialogue = nil
        }
        var signs: [(NativeWindowCaptionContent.Placement, CGSize)] = []
        for (view, placement) in zip(subviews.dropFirst(hasDialogue ? 1 : 0), placements) {
            let width = canvas.authoredWidth(for: placement)
            if let width, width < minimumSignWidth { return nil }
            signs.append((placement, view.sizeThatFits(.init(width: width ?? canvas.usable.width, height: nil))))
        }
        if let dialogue, let dialoguePosition, let fixed = canvas.signFrames(for: signs, above: nil),
           let placed = canvas.moving(dialogue, to: dialoguePosition, avoiding: fixed) {
            return [placed] + fixed
        }
        guard let signs = canvas.signFrames(for: signs, above: dialogue) else { return nil }
        return [dialogue].compactMap { $0 } + signs
    }

    private func dialogueFrame(for view: LayoutSubview) -> CGRect? {
        let windowWidth = max(48, stage.width - 80)
        let pictureWidth = min(canvas.usable.width, windowWidth)
        let fitted = view.sizeThatFits(.init(width: pictureWidth, height: nil))
        if fitted.height > canvas.dialogueClearanceHeight, windowWidth > pictureWidth {
            // Long text at the viewer's chosen size can use the sidebars
            // rather than losing dialogue to the height limit. Positioned
            // signs keep their picture anchors unless we have to stack them.
            let wider = view.sizeThatFits(.init(width: windowWidth, height: nil))
            if wider.height <= canvas.dialogueClearanceHeight {
                return canvas.dialogueFrame(size: wider, widthLimit: windowWidth)
            }
        }
        guard fitted.height <= canvas.dialogueClearanceHeight else { return nil }
        return canvas.dialogueFrame(size: fitted)
    }
}
