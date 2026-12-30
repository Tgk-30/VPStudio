import Foundation

enum ImmersiveCaptionPolicy {
    static func ribbonLineLimit(width: CGFloat, fontSize: CGFloat) -> Int {
        // Preserve authored dialogue/sign stacks at the viewer's chosen
        // size. Wider screens can present more without an unbounded panel.
        guard width.isFinite, width > 0, fontSize.isFinite, fontSize > 0 else { return 6 }
        let estimatedLineHeight = max(1, fontSize) * 1.25
        let suggestedLines = ((width * 0.55 - 24) / estimatedLineHeight).rounded(.down)
        return Int(min(10, max(6, suggestedLines)))
    }

    static func content(nativeOwnsPresentation: Bool, hasPlaybackEnded: Bool, subtitlesEnabled: Bool,
                        loadedTextSelected: Bool, loadedText: String?, loadedFormatting: NativeWindowCaptionContent?,
                        loadedForcedSigns: () -> NativeWindowCaptionContent? = { nil },
                        embedded: () -> NativeWindowCaptionContent?) -> NativeWindowCaptionContent? {
        guard !nativeOwnsPresentation, !hasPlaybackEnded, subtitlesEnabled else { return nil }
        return NativeWindowCaptionContent.selected(loadedTextSelected: loadedTextSelected,
            externalText: loadedText, externalFormatting: loadedFormatting, loadedForcedSigns: loadedForcedSigns(),
            native: embedded())
    }

    static func ribbonRuns(for content: NativeWindowCaptionContent) -> [NativeWindowCaptionContent.Run] {
        // The custom screen has one subtitle ribbon, not separate authored
        // anchors. Keep signs readable there, including a sign-only interval.
        ([content.dialogue] + content.positioned.map(\.runs))
            .filter { !$0.isEmpty }
            .reduce(into: []) { runs, group in
                if !runs.isEmpty { runs.append(.init(text: "\n")) }
                runs.append(contentsOf: group)
            }
    }
}
