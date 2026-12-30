#if os(visionOS)
import AVFoundation
import SwiftUI
import Testing
@testable import VPStudio

@Suite("Format-aware Expanded caption style")
@MainActor
struct NativeExpandedCaptionStyleTests {
    @Test func expandedStyleEditsAreBoundToTheCurrentItemAndProof() throws {
        let source: String
        if let before = ProcessInfo.processInfo.environment["VPSTUDIO_PRIOR_EXPANDED_STYLE_SOURCE"] {
            source = try String(contentsOfFile: before, encoding: .utf8)
        } else {
            let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent()
            source = try String(contentsOf: root.appending(path: "VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        }
        let start = try #require(source.range(of: "private var nativePlayerSubtitleTools:"))
        let end = try #require(source.range(of: "private func syncNativeApplePlaybackRate", range: start.upperBound..<source.endIndex))
        let tools = source[start.lowerBound..<end.lowerBound]
        #expect(tools.contains("NativeExpandedCaptionStyleSection(availability: style.availability)"))
        #expect(tools.contains("player.currentItem === item, trackSourceRevision == source"))
        #expect(tools.contains(".admits(target)"))
        #expect(tools.contains("if ownsStyle(target) { applySubtitleFontSize(size) }"))
        #expect(tools.contains("if ownsStyle(target) { applySubtitleTextAppearance(appearance) }"))
        #expect(tools.contains("if ownsStyle(target) { retrySubtitleTextAppearance() }"))
        #expect(tools.contains("returnToWindowForSubtitles(player: player, item: item, presentationID: presentationID)"))
    }

    #if !VPSTUDIO_EXPANDED_STYLE_BASELINE
    @Test func declaredWebVTTAndAuthoredRenditionsAreSupportedButOtherTextFormatsAreNot() {
        typealias Availability = NativeExpandedCaptionStyle.Availability
        #expect(Availability.selected(subtypes: [kCMSubtitleFormatType_WebVTT], authoredWebVTT: false) == .webVTT)
        #expect(Availability.selected(subtypes: [], authoredWebVTT: true) == .webVTT)
        #expect(Availability.selected(subtypes: [0], authoredWebVTT: true) == .webVTT)
        #expect(Availability.selected(subtypes: [], authoredWebVTT: false) == .windowOnly)
        #expect(Availability.selected(subtypes: [kCMSubtitleFormatType_3GText], authoredWebVTT: false) == .windowOnly)
        #expect(Availability.selected(subtypes: [kCMSubtitleFormatType_3GText], authoredWebVTT: true) == .windowOnly)
        #expect(Availability.selected(subtypes: [kCMSubtitleFormatType_WebVTT, kCMSubtitleFormatType_3GText],
                                      authoredWebVTT: false) == .windowOnly)
    }

    @Test func oldStyleActionsCannotApplyAfterTheTrackItemOrPresentationChanges() {
        let item = NSObject()
        let replacement = NSObject()
        let presentation = UUID()
        func target(presentationID: UUID? = nil, item owner: NSObject? = nil,
                    revision: UInt = 0, index: Int = 1) -> NativeExpandedCaptionStyle.Target {
            .init(presentationID: presentationID ?? presentation, item: ObjectIdentifier(owner ?? item),
                  selectionRevision: revision, optionIndex: index)
        }
        let original = target()
        let supported = NativeExpandedCaptionStyle(availability: .webVTT, target: original)
        #expect(supported.admits(original))
        for other in [target(presentationID: UUID()), target(item: replacement), target(revision: 1), target(index: 2)] {
            #expect(!NativeExpandedCaptionStyle(availability: .webVTT, target: other).admits(original))
        }
        for availability: NativeExpandedCaptionStyle.Availability in [.notReady, .selectTrack, .windowOnly] {
            #expect(!NativeExpandedCaptionStyle(availability: availability).admits(original))
        }
    }

    @Test(arguments: ["webVTT", "windowOnly", "selectTrack", "notReady"], [false, true])
    func styleSupportAndWindowFallbackFitTheExpandedSheet(state: String, largest: Bool) throws {
        typealias Availability = NativeExpandedCaptionStyle.Availability
        let availability: Availability = switch state {
        case "webVTT": .webVTT
        case "windowOnly": .windowOnly
        case "selectTrack": .selectTrack
        default: .notReady
        }
        let view = VStack(alignment: .leading, spacing: 18) {
            NativeExpandedSubtitleWindowAction(isReturning: false, didFail: false, hasUnavailableLoadedTrack: false) {
                Issue.record("Rendering must not dismiss Expanded")
            }
            NativeExpandedCaptionStyleSection(availability: availability) {
                PlayerCaptionAppearanceIntro(fontSize: 24, appearance: .default, context: .expandedWebVTT)
            }
        }
        .padding(16)
        .frame(width: 460, alignment: .leading)
        .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
        .environment(\.colorScheme, .dark)
        let ideal = try #require(ImageRenderer(content: view).uiImage?.size)
        #expect(ideal.height <= 478)
        let stage = view.frame(width: 480, height: 492).background(Color(red: 0.04, green: 0.06, blue: 0.08)).clipped()
        let image = try #require(ImageRenderer(content: stage).uiImage)
        if let path = ProcessInfo.processInfo.environment["VPSTUDIO_EXPANDED_STYLE_RENDER"] {
            let name = "\(state)-\(largest ? "largest" : "standard").png"
            try #require(image.pngData()).write(to: URL(fileURLWithPath: path).appendingPathComponent(name))
        }
    }
    #endif
}
#endif
