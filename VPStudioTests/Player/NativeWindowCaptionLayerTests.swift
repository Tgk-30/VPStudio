import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@Suite("Windowed native caption formatting")
struct NativeWindowCaptionLayerTests {
    private let source = """
    WEBVTT
    X-TIMESTAMP-MAP=LOCAL:00:00:04.083,MPEGTS:367470

    00:00:02.833 --> 00:00:04.633 line:13.89%,start position:75%,center align:center
    <b>Legacy &lt;station&gt;</b>
    <i>Gate 4</i>

    00:00:04.083 --> 00:00:04.800
    Ordinary <u>dialogue</u> &amp;lt;

    """

    private func makeEntry(_ body: String, track: Int32 = 2, styled: Bool = true) throws -> NativeAuthoredCaptionCache.Entry {
        let entry = NativeAuthoredCaptionCache.Entry(webVTT: Data(body.utf8), track: track, sequence: 2,
            sourceInterval: 4..<6, clockOffset: 0.083, preservesStyling: styled)
        return try #require(entry)
    }

    @Test func signsAndDialogueRemainIndependentAtAColdResumeAndExpireOnExactBoundaries() throws {
        var cache = NativeAuthoredCaptionCache()
        #expect(cache.retain(try makeEntry(source)))
        let presentation = cache.presentation(track: 2, at: 4.2)
        let content = try #require(presentation?.content)
        #expect(presentation?.text == "Legacy <station>\nGate 4\nOrdinary dialogue &lt;")
        #expect(content.dialogue == [.init(text: "Ordinary "), .init(text: "dialogue", emphasis: .underline),
                                     .init(text: " &lt;")])
        let sign = try #require(content.positioned.first)
        #expect(sign.runs == [.init(text: "Legacy <station>", emphasis: .bold), .init(text: "\n"),
                              .init(text: "Gate 4", emphasis: .italic)])
        #expect(sign.placement.x == 0.75 && abs(sign.placement.y - 0.1389) < 0.000001)
        #expect(cache.presentation(track: 2, at: 4.55)?.content?.positioned.isEmpty == true)
        #expect(cache.presentation(track: 2, at: 4.8)?.content == nil)
        #expect(cache.presentation(track: 3, at: 4.2) == nil)
    }

    @Test func nonadaptedTrackAndMalformedFormattingStayReadableWithoutStyles() throws {
        var cache = NativeAuthoredCaptionCache()
        #expect(cache.retain(try makeEntry(source, styled: false)))
        var visible = cache.presentation(track: 2, at: 4.2)
        #expect(visible?.content == NativeWindowCaptionContent.plain(visible?.text))
        let malformed = source.replacingOccurrences(of: "</b>", with: "</i>")
        #expect(cache.retain(try makeEntry(malformed)))
        visible = cache.presentation(track: 2, at: 4.2)
        #expect(visible?.text?.contains("Legacy <station>") == true)
        #expect(visible?.content?.positioned.isEmpty == true)
    }

    @Test func zoomedPositionUsesTheCroppedPictureAndClampsToVisibleSpace() throws {
        let stage = CGSize(width: 760, height: 480)
        let geometry = try #require(NativeWindowCaptionGeometry.Canvas(stage: stage, videoAspectRatio: 2.35,
            topInset: 55, bottomInset: 108, fillsVideoSurface: true))
        #expect(geometry.picture.minX < 0)
        #expect(geometry.picture.maxX > stage.width)
        let edge = try #require(NativeWindowCaptionContent.Placement(
            settings: "line:8%,start position:5%,line-left align:left"))
        let box = geometry.frame(for: edge, size: CGSize(width: 120, height: 38))
        #expect(box.minX == geometry.usable.minX)
        #expect(box.minX >= 0 && box.maxX <= stage.width)
        #expect(box.minY >= 55 && box.maxY <= stage.height - 108)

        let interior = try #require(NativeWindowCaptionContent.Placement(
            settings: "line:47%,start position:62%,center align:center"))
        let anchored = geometry.frame(for: interior, size: CGSize(width: 120, height: 38))
        #expect(abs(anchored.midX - (geometry.picture.minX + geometry.picture.width * 0.62)) < 0.001)
        #expect(abs(anchored.minY - (geometry.picture.minY + geometry.picture.height * 0.47)) < 0.001)
    }

    @Test func selectedLoadedTextDoesNotReadTheNativeProviderEvenBetweenCues() {
        var nativeReads = 0
        func nativeCaption() -> NativeWindowCaptionContent? {
            nativeReads += 1
            return .plain("Native")
        }
        #expect(NativeWindowCaptionContent.selected(loadedTextSelected: true, externalText: "External", native: nativeCaption()) == .plain("External"))
        #expect(NativeWindowCaptionContent.selected(loadedTextSelected: true, externalText: "", native: nativeCaption()) == nil)
        #expect(NativeWindowCaptionContent.selected(loadedTextSelected: true, externalText: nil, native: nativeCaption()) == nil)
        #expect(nativeReads == 0)
        #expect(NativeWindowCaptionContent.selected(loadedTextSelected: false, externalText: "Stale cue", native: nativeCaption()) == .plain("Native"))
        #expect(nativeReads == 1)
    }

    @Test func loadedDialogueMergesOnlyQualifiedSignsWithoutDuplicatingOrMovingThem() throws {
        let placement = try #require(NativeWindowCaptionContent.Placement(
            settings: "line:10%,start position:60%,line-left align:left"))
        let loaded = NativeWindowCaptionContent(dialogue: [.init(text: "KEEP LEFT", emphasis: .italic),
            .init(text: "\nDialogue")], positioned: [])
        let signs = NativeWindowCaptionContent(dialogue: [.init(text: "KEEP  LEFT\nAnother sign")],
            positioned: [.init(runs: [.init(text: "Station", emphasis: .bold)], placement: placement)])
        let composed = try #require(NativeWindowCaptionContent.selected(loadedTextSelected: true,
            externalText: "KEEP LEFT\nDialogue", externalFormatting: loaded, loadedForcedSigns: signs, native: .plain("Stale")))
        #expect(composed.dialogue.map(\.text).joined() == "KEEP LEFT\nDialogue\nAnother sign")
        #expect(composed.dialogue.first?.emphasis == .italic)
        #expect(composed.positioned == signs.positioned)
        #expect(NativeWindowCaptionContent.selected(loadedTextSelected: true,
            externalText: nil, loadedForcedSigns: signs, native: .plain("Stale")) == signs)
        #expect(NativeWindowCaptionContent.selected(loadedTextSelected: false,
            externalText: nil, loadedForcedSigns: signs, native: nil) == nil)
    }

    @Test func visibleSignBudgetMovesAdditionalSignsToTheDialogueLane() throws {
        let entries = (0..<12).map { index in
            "00:00:04.083 --> 00:00:06.083 line:10%,start position:\(20 + index * 5)%,line-left align:left\n<i>Sign \(index)</i>"
        }
        var cache = NativeAuthoredCaptionCache()
        #expect(cache.retain(try makeEntry("WEBVTT\n\n" + entries.joined(separator: "\n\n"))))
        let output = cache.presentation(track: 2, at: 4.25)
        #expect(output?.content?.positioned.count == 4)
        #expect(output?.content?.dialogue.map(\.text).joined() == (4..<12).map { "Sign \($0)" }.joined(separator: "\n"))
        #expect(output?.text == (0..<12).map { "Sign \($0)" }.joined(separator: "\n"))
    }

    @Test func signsAtOneAnchorStackWithoutLosingEmphasisOrIndependentExpiry() throws {
        let track = """
        WEBVTT

        00:00:04.083 --> 00:00:05.083 line:15%,start position:73%,center align:center
        <b>NORTH TERMINAL</b>

        00:00:04.083 --> 00:00:05.983
        <u>Follow the yellow line.</u>

        00:00:04.183 --> 00:00:05.783 line:15%,start position:73%,center align:center
        <i>BOARDING OPEN</i>

        00:00:04.183 --> 00:00:05.783 line:40%,start position:25%,center align:center
        Other sign

        """
        var cache = NativeAuthoredCaptionCache()
        #expect(cache.retain(try makeEntry(track)))
        let presentation = cache.presentation(track: 2, at: 4.25)
        let content = try #require(presentation?.content)
        let stacked = try #require(content.positioned.first)
        #expect(content.positioned.count == 2)
        #expect(content.positioned.last?.runs == [.init(text: "Other sign")])
        #expect(stacked.placement.x == 0.73 && stacked.placement.y == 0.15)
        #expect(stacked.runs == [
            .init(text: "NORTH TERMINAL", emphasis: .bold),
            .init(text: "\n"),
            .init(text: "BOARDING OPEN", emphasis: .italic),
        ])
        #expect(content.dialogue == [.init(text: "Follow the yellow line.", emphasis: .underline)])
        let firstExpiry = cache.presentation(track: 2, at: 5.2)
        let afterFirstExpiry = try #require(firstExpiry?.content)
        #expect(afterFirstExpiry.positioned.first?.runs == [.init(text: "BOARDING OPEN", emphasis: .italic)])
        #expect(afterFirstExpiry.dialogue == content.dialogue)
        let bothExpired = cache.presentation(track: 2, at: 5.81)
        let afterBothExpire = try #require(bothExpired?.content)
        #expect(afterBothExpire.positioned.isEmpty)
        #expect(afterBothExpire.dialogue == content.dialogue)
    }

    @Test @MainActor func nearbyDifferentAnchorsRenderTwoReadableBands() throws {
        let track = """
        WEBVTT

        00:00:04.083 --> 00:00:05.083 line:14%,start position:73%,center align:center
        <b>NORTH TERMINAL</b>

        00:00:04.083 --> 00:00:05.783 line:16%,start position:73%,center align:center
        <i>BOARDING OPEN</i>

        00:00:04.083 --> 00:00:05.783 line:16%,start position:20%,center align:center
        EAST GATE

        00:00:04.083 --> 00:00:05.983
        Go now.

        """
        var cache = NativeAuthoredCaptionCache()
        try #require(cache.retain(try makeEntry(track)))
        let activeFrame = cache.presentation(track: 2, at: 4.25)
        let expiredFrame = cache.presentation(track: 2, at: 5.25)
        let active = try #require(activeFrame?.content)
        let expired = try #require(expiredFrame?.content)
        #expect(active.positioned.count == 3 && expired.positioned.count == 2)

        for (name, content, font) in [("nearby", active, 26.0), ("nearby-large", active, 40.0),
                                      ("expired", expired, 26.0), ("tight", active, 26.0)] {
            let tight = name == "tight"
            let view = ZStack {
                Color.white
                NativeWindowCaptionLayer(content: content, fontSize: font, appearance: .default,
                    topInset: tight ? 100 : 60, bottomInset: tight ? 90 : 95, videoAspectRatio: 16.0 / 9)
            }.frame(width: 760, height: tight ? 340 : 450)
            let renderer = ImageRenderer(content: view)
            let image = try #require(renderer.cgImage)
            if let path = ProcessInfo.processInfo.environment["VPSTUDIO_POSITIONED_CAPTION_OUTPUT"] {
                try #require(renderer.uiImage?.pngData()).write(to: URL(fileURLWithPath: path).appendingPathComponent(name + ".png"))
            }
            let right = try darkCaptionBands(in: image, columns: 520..<590)
            let left = try darkCaptionBands(in: image, columns: 126..<178)
            if tight {
                let stacked = try darkCaptionBands(in: image, columns: 350..<410)
                #expect(right.isEmpty && left.isEmpty)
                #expect(stacked.count == 1 && stacked.first?.count ?? 0 >= 100)
            } else {
                #expect(right.count == (name == "expired" ? 1 : 2))
                #expect(left.count == 1)
                if right.count == 2 { #expect(right[1].lowerBound - right[0].upperBound >= 5) }
            }
        }
    }

    @Test(arguments: [false, true])
    @MainActor func sizedCueBoxesPaintTheirOwnAlignmentAndFallBackWhenTooNarrow(compatibility: Bool) throws {
        let stage = CGSize(width: 640, height: 360)
        for (name, width, alignment) in [("left", 40, "left"), ("right", 40, "right"), ("tight", 4, "right")] {
            let track = """
            WEBVTT

            00:00:04.083 --> 00:00:05.083 size:\(width)% line:12%,start position:20%,line-left align:\(alignment)
            <b>SIGN</b>
            """
            var cache = NativeAuthoredCaptionCache()
            let retained = cache.retain(try makeEntry(track))
            try #require(retained)
            let sample = cache.presentation(track: 2, at: 4.25)
            let content = try #require(sample?.content)
            #expect(sample?.text == "SIGN" && content.positioned.count == 1)
            let view = ZStack {
                Color.white
                if compatibility {
                    CompatibilityLoadedSubtitleOverlay(text: sample?.text, formatting: content,
                        fontSize: 28, appearance: .default, topInset: 24, bottomInset: 50,
                        videoAspectRatio: 16.0 / 9, fillsVideoSurface: false, onChangeFontSize: { _ in }, onTap: {})
                } else {
                    NativeWindowCaptionLayer(content: content, fontSize: 28, appearance: .default,
                        topInset: 24, bottomInset: 50, videoAspectRatio: 16.0 / 9)
                }
            }.frame(width: stage.width, height: stage.height)
            let renderer = ImageRenderer(content: view)
            let image = try #require(renderer.cgImage)
            let left = try darkCaptionBands(in: image, columns: 147..<167)
            let right = try darkCaptionBands(in: image, columns: 340..<362)
            let middle = try darkCaptionBands(in: image, columns: 301..<330)
            if name == "tight" {
                #expect(left.isEmpty && middle.first?.lowerBound ?? 0 > 200)
                #expect(middle.last?.upperBound ?? 360 <= 310)
            } else {
                let visible = name == "left" ? left : right
                #expect((name == "left" ? right : left).isEmpty)
                #expect(visible.first.map { (24...90).contains($0.lowerBound) } == true)
            }
            if let output = ProcessInfo.processInfo.environment["VPSTUDIO_SIZED_CAPTION_OUTPUT"] {
                let png = try #require(renderer.uiImage?.pngData())
                try png.write(to: URL(fileURLWithPath: output)
                    .appendingPathComponent("\(compatibility ? "loaded" : "native")-\(name).png"))
            }
        }
    }

    @Test @MainActor func wideCaptionLaneIsReservedForPortraitCuesThatWouldOtherwiseTruncate() throws {
        let line = "Hold the door until the signal turns green."
        let position = try #require(NativeWindowCaptionContent.Placement(
            settings: "line:14%,start position:75%,center align:center"))
        let sign = NativeWindowCaptionContent.PositionedCue(
            runs: [.init(text: "NORTH PLATFORM", emphasis: .bold)], placement: position)
        let profiles = [
            ("portrait-short", 9.0 / 16, "Go.", [NativeWindowCaptionContent.PositionedCue](), false),
            ("portrait-long", 9.0 / 16, line, [], true),
            ("portrait-stacked", 9.0 / 16, line, [sign], true),
            ("wide-control", 16.0 / 9, "Go.", [], false)
        ]
        for (name, ratio, text, signs, reflows) in profiles {
            let caption = NativeWindowCaptionContent(dialogue: [.init(text: text)], positioned: signs)
            let view = ZStack {
                Color.white
                NativeWindowCaptionLayer(content: caption, fontSize: 40, appearance: .default,
                    topInset: 80, bottomInset: 100, videoAspectRatio: ratio)
            }.frame(width: 640, height: 360)
            let renderer = ImageRenderer(content: view)
            let image = try #require(renderer.cgImage)
            if let path = ProcessInfo.processInfo.environment["VPSTUDIO_RESUME_GEOMETRY_OUTPUT"] {
                let png = try #require(renderer.uiImage?.pngData())
                try png.write(to: URL(fileURLWithPath: path).appendingPathComponent("\(name).png"))
            }
            // This strip is entirely outside the fitted portrait picture.
            let sideBands = try darkCaptionBands(in: image, columns: 150..<190)
            #expect(!sideBands.isEmpty == reflows, "Unexpected caption reflow in \(name).")
            let center = try darkCaptionBands(in: image, columns: 305..<335)
            #expect(!center.isEmpty, "Missing caption in \(name).")
        }
    }

    @Test(arguments: [false, true], [false, true])
    @MainActor
    func tightChromeFallbackKeepsCaptionsInTheUnobstructedLane(compatibility: Bool, noClearance: Bool) throws {
        let stage = CGSize(width: 520, height: 360)
        let topInset: CGFloat = noClearance ? 144 : 28
        let bottomInset: CGFloat = 224
        let ratio: CGFloat = 8
        #expect(NativeWindowCaptionGeometry.Canvas(stage: stage, videoAspectRatio: ratio,
            topInset: topInset, bottomInset: bottomInset) == nil)
        let placement = try #require(NativeWindowCaptionContent.Placement(
            settings: "line:10%,start position:75%,center align:center"))
        let caption = NativeWindowCaptionContent(dialogue: [.init(text: "Wait for the light.")],
            positioned: [.init(runs: [.init(text: "NORTH PLATFORM", emphasis: .italic)], placement: placement)])
        let view = ZStack {
            Color.white
            if compatibility {
                CompatibilityLoadedSubtitleOverlay(text: "Wait for the light.", formatting: caption,
                    fontSize: 26, appearance: .default, topInset: topInset, bottomInset: bottomInset,
                    videoAspectRatio: ratio, fillsVideoSurface: false, onChangeFontSize: { _ in }, onTap: {})
            } else {
                NativeWindowCaptionLayer(content: caption, fontSize: 26, appearance: .default,
                    topInset: topInset, bottomInset: bottomInset, videoAspectRatio: ratio)
            }
        }.frame(width: stage.width, height: stage.height)
        let renderer = ImageRenderer(content: view)
        let image = try #require(renderer.cgImage)
        let bands = try darkCaptionBands(in: image, columns: 240..<280)
        let name = "\(compatibility ? "loaded" : "native")-\(noClearance ? "covered" : "clear")"
        print("CAPTION_CLEARANCE \(name) \(bands)")
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_CAPTION_CLEARANCE_OUTPUT"] {
            let png = try #require(renderer.uiImage?.pngData())
            try png.write(to: URL(fileURLWithPath: output).appendingPathComponent("\(name).png"))
        }
        if noClearance {
            #expect(bands.isEmpty)
        } else {
            let first = try #require(bands.first)
            let last = try #require(bands.last)
            #expect(first.lowerBound >= Int(topInset))
            #expect(last.upperBound <= Int(stage.height - bottomInset))
        }
    }

    #if !VPSTUDIO_CAPTION_FIT_BASELINE
    @Test func captionFitUsesTheLargestCompleteSizeAndDoesNotPushBelowItsReadableFloor() {
        #expect(WindowCaptionFitPolicy.sizes(preferred: 48) == [48, 42, 36, 30, 26, 22, 18])
        #expect(WindowCaptionFitPolicy.sizes(preferred: 26) == [26, 22, 18])
        #expect(WindowCaptionFitPolicy.sizes(preferred: 12) == [12])
        let variants = WindowCaptionFitPolicy.variants(preferred: 26, canSeparateDialogue: true)
        #expect(variants.map(\.size) == [26, 22, 18, 26, 22, 18])
        #expect(variants.map(\.dialogueOnly) == [false, false, false, true, true, true])
        #expect(Set(variants).count == variants.count)
        let clearance = CGRect(x: 0, y: 56, width: 440, height: 100)
        #expect(WindowCaptionFitPolicy.usableWidth(in: clearance) == 360)
        #expect(WindowCaptionFitPolicy.fits(CGSize(width: 360, height: 100), in: clearance))
        #expect(!WindowCaptionFitPolicy.fits(CGSize(width: 361, height: 100), in: clearance))
        #expect(!WindowCaptionFitPolicy.fits(CGSize(width: 160, height: 101), in: clearance))
    }
    #endif

    @Test(arguments: [false, true])
    @MainActor func windowCaptionFitRendersLongCuesAndKeepsNormalControls(compatibility: Bool) throws {
        let text = "The signal is green.\nTake the north stairs.\nMeet at the bridge."
        let position = try #require(NativeWindowCaptionContent.Placement(
            settings: "line:15%,start position:70%,center align:center"))
        let dialogue = NativeWindowCaptionContent(dialogue: [
            .init(text: "The signal is green.", emphasis: .bold),
            .init(text: "\nTake the north stairs.\nMeet at the bridge.")
        ], positioned: [])
        let sign = NativeWindowCaptionContent.PositionedCue(
            runs: [.init(text: "NORTH PLATFORM", emphasis: .italic)], placement: position)
        let stacked = NativeWindowCaptionContent(dialogue: dialogue.dialogue, positioned: [sign])
        let longSign = NativeWindowCaptionContent.PositionedCue(
            runs: [.init(text: Array(repeating: "NORTH PLATFORM", count: 14).joined(separator: "\n"), emphasis: .italic)],
            placement: position)
        let overflow = NativeWindowCaptionContent(dialogue: [.init(text: "Meet at the bridge.")], positioned: [longSign])
        let cases: [(name: String, stage: CGSize, top: CGFloat, bottom: CGFloat, ratio: CGFloat,
                     cue: NativeWindowCaptionContent)] = [
            ("normal", .init(width: 640, height: 360), 20, 30, 16.0 / 9, dialogue),
            ("short", .init(width: 440, height: 280), 56, 124, 16.0 / 9, dialogue),
            ("portrait-sign", .init(width: 480, height: 300), 45, 130, 9.0 / 16, stacked),
            ("sign-overflow", .init(width: 440, height: 280), 56, 124, 16.0 / 9, overflow),
            ("unreadable", .init(width: 440, height: 280), 140, 120, 16.0 / 9, dialogue)
        ]
        for sample in cases {
            let render = ZStack {
                Color.white
                if compatibility {
                    CompatibilityLoadedSubtitleOverlay(text: text, formatting: sample.cue, fontSize: 48,
                        appearance: .default, topInset: sample.top, bottomInset: sample.bottom,
                        videoAspectRatio: sample.ratio, fillsVideoSurface: false, onChangeFontSize: { _ in }, onTap: {})
                } else {
                    NativeWindowCaptionLayer(content: sample.cue, fontSize: 48, appearance: .default,
                        topInset: sample.top, bottomInset: sample.bottom, videoAspectRatio: sample.ratio)
                }
            }.frame(width: sample.stage.width, height: sample.stage.height)
            let renderer = ImageRenderer(content: render)
            let image = try #require(renderer.cgImage)
            let name = "\(compatibility ? "loaded" : "native")-\(sample.name)"
            if let output = ProcessInfo.processInfo.environment["VPSTUDIO_CAPTION_FIT_OUTPUT"] {
                try #require(renderer.uiImage?.pngData()).write(to: URL(fileURLWithPath: output)
                    .appendingPathComponent(name + ".png"))
            }
            let center = image.width / 2
            let bands = try darkCaptionBands(in: image, columns: (center - 20)..<(center + 20))
            print("CAPTION_FIT \(name) \(bands)")
            #if !VPSTUDIO_CAPTION_FIT_BASELINE
            if sample.name == "unreadable" {
                #expect(bands.isEmpty)
            } else {
                let plate = try #require(bands.first)
                #expect(bands.count == 1)
                #expect(plate.lowerBound >= Int(sample.top) && plate.upperBound <= image.height - Int(sample.bottom))
            }
            #endif
        }
    }

    private func darkCaptionBands(in image: CGImage, columns: Range<Int>) throws -> [Range<Int>] {
        let context = try #require(CGContext(data: nil, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: image.width, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        let stride = context.bytesPerRow
        var start: Int?
        var bands: [Range<Int>] = []
        for y in 0...image.height {
            let dark = y < image.height && columns.filter { data[y * stride + $0] < 160 }.count >= columns.count / 8
            if dark {
                start = start ?? y
            } else if let first = start {
                if y - first >= 12 { bands.append(first..<y) }
                start = nil
            }
        }
        return bands
    }

    @Test func positionUsesVisiblePictureTravelIncludingLetterboxCropAndBothControls() throws {
        let stage = CGSize(width: 800, height: 600)
        let size = CGSize(width: 350, height: 60)
        let fitted = try #require(NativeWindowCaptionGeometry.Canvas(stage: stage, videoAspectRatio: 2,
            topInset: 0, bottomInset: 0))
        let cropped = try #require(NativeWindowCaptionGeometry.Canvas(stage: stage, videoAspectRatio: 0.75,
            topInset: 0, bottomInset: 0, fillsVideoSurface: true))
        let controls = try #require(NativeWindowCaptionGeometry.Canvas(stage: stage, videoAspectRatio: 2,
            topInset: 170, bottomInset: 180))
        func moved(_ canvas: NativeWindowCaptionGeometry.Canvas, _ percent: Int) throws -> CGRect {
            try #require(canvas.moving(canvas.dialogueFrame(size: size), to: percent, avoiding: []))
        }
        #expect(try moved(fitted, 10).minY == 134)
        #expect(try moved(cropped, 10).minY == 54)
        #expect(try moved(controls, 10).minY == 170)
        #expect(try moved(controls, 95).maxY == 420)
        let positions = try WindowCaptionPosition.range.map { try moved(fitted, $0).minY }
        #expect(zip(positions, positions.dropFirst()).allSatisfy { $1 > $0 && $1 - $0 < 4 })
        #expect(WindowCaptionPosition.tapped(y: -1, height: 200) == 10)
        #expect(WindowCaptionPosition.tapped(y: 74, height: 200) == 37)
        #expect(WindowCaptionPosition.tapped(y: 200, height: 200) == 95)
        #expect(WindowCaptionPosition.tapped(y: .nan, height: 200) == nil)
        #expect(WindowCaptionPosition.tapped(y: 120, height: 0) == nil)
    }

    @Test func aHighDialogueChoiceMovesAroundAnAuthoredSignWithoutCoveringIt() throws {
        let canvas = try #require(NativeWindowCaptionGeometry.Canvas(stage: .init(width: 640, height: 360),
            videoAspectRatio: nil, topInset: 52, bottomInset: 80))
        let standard = canvas.dialogueFrame(size: .init(width: 240, height: 54))
        let sign = CGRect(x: 260, y: 52, width: 120, height: 48)
        let raised = try #require(canvas.moving(standard, to: 10, avoiding: [sign]))
        #expect(raised.minY == sign.maxY + 8 && raised.maxY <= canvas.usable.maxY)
        let beside = try #require(canvas.moving(standard, to: 10, avoiding: [sign.offsetBy(dx: -210, dy: 0)]))
        #expect(beside.minY == 52)
        #expect(canvas.moving(standard, to: 10, avoiding: [canvas.usable]) == nil)
    }

    @Test(arguments: [false, true])
    @MainActor func defaultAndLoadedDialogueActuallyMoveBetweenTheTitleAndControls(loaded: Bool) throws {
        let text = "Wait for the light."
        let caption = try #require(NativeWindowCaptionContent.plain(text))
        var rows: [Range<Int>] = []
        for value in [15, 50, 90] {
            let content = ZStack {
                Color.white
                if loaded {
                    CompatibilityLoadedSubtitleOverlay(text: text, formatting: caption, fontSize: 26,
                        appearance: .default, topInset: 45, bottomInset: 65, videoAspectRatio: 16 / 9,
                        fillsVideoSurface: false, dialoguePosition: value, onChangeFontSize: { _ in }, onTap: {})
                } else {
                    NativeWindowCaptionLayer(content: caption, fontSize: 26, appearance: .default,
                        topInset: 45, bottomInset: 65, videoAspectRatio: 16 / 9, dialoguePosition: value)
                }
            }.frame(width: 640, height: 360)
            let image = try #require(ImageRenderer(content: content).cgImage)
            let bands = try darkCaptionBands(in: image, columns: 266..<374)
            try #require(bands.count == 1)
            rows.append(bands[0])
        }
        #expect(rows[0].lowerBound >= 45 && rows[2].upperBound <= 295)
        #expect(rows[0].upperBound < rows[1].lowerBound && rows[1].upperBound < rows[2].lowerBound)
    }

    @Test func mapsPictureCoordinatesAndClampsBothChromeEdges() throws {
        let canvas = try #require(NativeWindowCaptionGeometry.Canvas(stage: .init(width: 1_200, height: 900),
            videoAspectRatio: 16.0 / 9, topInset: 195, bottomInset: 240))
        #expect(canvas.picture == CGRect(x: 0, y: 112.5, width: 1_200, height: 675))
        let top = try #require(NativeWindowCaptionContent.Placement(settings: "line:5%,start position:80%,line-right align:right"))
        let low = try #require(NativeWindowCaptionContent.Placement(settings: "line:96%,end position:0%,line-left align:left"))
        let size = CGSize(width: 260, height: 54)
        #expect(canvas.frame(for: top, size: size) == CGRect(x: 700, y: 195, width: 260, height: 54))
        #expect(canvas.frame(for: low, size: size) == CGRect(x: 16, y: 606, width: 260, height: 54))
        #expect(NativeWindowCaptionGeometry.Canvas(stage: .init(width: 40, height: 60),
            videoAspectRatio: nil, topInset: 30, bottomInset: 32) == nil)
    }

    @Test func dialogueStaysInsideTheLetterboxedPictureAndAboveTheDock() throws {
        let stage = CGSize(width: 800, height: 700)
        let cue = CGSize(width: 480, height: 56)
        let hidden = try #require(NativeWindowCaptionGeometry.Canvas(stage: stage, videoAspectRatio: 2.5,
            topInset: 0, bottomInset: 24))
        #expect(hidden.picture == CGRect(x: 0, y: 190, width: 800, height: 320))
        #expect(hidden.dialogueFrame(size: cue) == CGRect(x: 160, y: 438, width: 480, height: 56))

        let shown = try #require(NativeWindowCaptionGeometry.Canvas(stage: stage, videoAspectRatio: 2.5,
            topInset: 205, bottomInset: 255))
        let dialogue = shown.dialogueFrame(size: cue)
        #expect(dialogue.maxY == 445)
        #expect(shown.usable.contains(dialogue))
    }

    @Test func dialogueWrapsWithinThePillarboxedPictureInsteadOfAcrossTheWindow() throws {
        let canvas = try #require(NativeWindowCaptionGeometry.Canvas(stage: .init(width: 900, height: 450),
            videoAspectRatio: 0.8, topInset: 0, bottomInset: 24))
        let frame = canvas.dialogueFrame(size: .init(width: 650, height: 100))
        #expect(frame == CGRect(x: 286, y: 326, width: 328, height: 100))
        #expect(canvas.usable.contains(frame))
    }

    @Test func tallCaptionCanBorrowTheLetterboxWithoutOverlappingChrome() throws {
        let canvas = try #require(NativeWindowCaptionGeometry.Canvas(stage: .init(width: 800, height: 560),
            videoAspectRatio: 3.2, topInset: 70, bottomInset: 120))
        let caption = canvas.dialogueFrame(size: .init(width: 440, height: 270))
        #expect(caption.height == 270)
        #expect(caption.minY < canvas.picture.minY && caption.minY >= 70)
        #expect(caption.maxY == canvas.usable.maxY)
        let oversized = canvas.dialogueFrame(size: .init(width: 440, height: 900))
        #expect(oversized.minY == 70 && oversized.maxY == 440)
    }

    @Test @MainActor func actualStyledTextRetainsTheUserFontSizeAndUnderline() {
        let styled = NativeWindowCaptionLayer.styledText([
            .init(text: "Bold ", emphasis: .bold), .init(text: "italic ", emphasis: .italic),
            .init(text: "underline", emphasis: .underline)
        ], fontSize: 36)
        #expect(String(styled.characters) == "Bold italic underline")
        let runs = Array(styled.runs)
        #expect(runs.count == 3)
        #expect(runs.first?.font == .system(size: 36, weight: .bold))
        #expect(runs.dropFirst().first?.font == .system(size: 36, weight: .medium).italic())
        #expect(runs.last?.underlineStyle == .single)
    }
}
