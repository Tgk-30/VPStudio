import Foundation
import Testing
#if os(visionOS)
import SwiftUI
import UIKit
#endif
@testable import VPStudio

@Suite("Native embedded SubRip alignment")
struct NativeEmbeddedSubRipAlignmentTests {
    private static let sign = #"{\an8}<i>North &lt;Gate&gt;</i><br>Watch your step."#
    private static let dialogue = #"{\an2}Wait for me."#
    private static let top = "line:5%,start position:50%,center align:center"

    @Test(arguments: [false, true])
    func embeddedSignKeepsItsPlacementDuringColdReadsAndNormalCaptionPresentation(explicitOffset: Bool) async throws {
        let fixture = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try Self.readCaptions(explicitOffset: explicitOffset) })
            }
        }
        let body = String(decoding: fixture.vtt, as: UTF8.self)
        #expect(body.contains("00:00:04.183 --> 00:00:07.883 \(Self.top)\n<i>North &lt;Gate&gt;</i>\nWatch your step."))
        #expect(body.contains("00:00:04.333 --> 00:00:08.033\nWait for me."))
        #expect(!body.contains(#"{\an"#))
        #expect(fixture.plainCopy == ["North <Gate>\nWatch your step.", "Wait for me."])
        #expect(fixture.interval.cues.map(\.start) == [4_183, 4_333])
        #expect(fixture.interval.cues.map(\.duration) == [3_700, 3_700])
        #expect(fixture.interval.cues.first?.webVTT?.settings == Self.top)
        #expect(fixture.interval.cues.last?.webVTT == nil)

        let entry = try #require(NativeAuthoredCaptionCache.Entry(webVTT: fixture.vtt, track: 0, sequence: 1,
            sourceInterval: 6..<8.1, clockOffset: fixture.interval.clockOffsetSeconds, preservesStyling: true))
        var cache = NativeAuthoredCaptionCache()
        let retained = cache.retain(entry)
        #expect(retained)
        let overlap = try #require(cache.presentation(track: 0, at: 6.2)?.content)
        #if os(visionOS)
        try await MainActor.run {
            guard let output = ProcessInfo.processInfo.environment["VPSTUDIO_EMBEDDED_SRT_RENDER"] else { return }
            let view = ZStack {
                Color(red: 0.09, green: 0.24, blue: 0.39)
                NativeWindowCaptionLayer(content: overlap, fontSize: 26, appearance: .default,
                    topInset: 24, bottomInset: 46, videoAspectRatio: 16.0 / 9)
            }.frame(width: 640, height: 360)
            let image = try #require(ImageRenderer(content: view).uiImage)
            try #require(image.pngData()).write(to: URL(fileURLWithPath: output)
                .appendingPathComponent(explicitOffset ? "explicit.png" : "resolved.png"))
        }
        #endif
        #expect(overlap.dialogue == [.init(text: "Wait for me.")])
        let sign = overlap.positioned.first
        #expect(sign?.placement.webVTTSettings == "line:5.00000%,start position:50.00000%,center align:center")
        #expect(sign?.runs.first == .init(text: "North <Gate>", emphasis: .italic))
        let afterSign = cache.presentation(track: 0, at: 7.81)
        let afterDialogue = cache.presentation(track: 0, at: 8.01)
        let rewound = cache.presentation(track: 0, at: 6.2)
        #expect(afterSign?.text == "Wait for me.")
        #expect(afterDialogue?.text == nil)
        #expect(rewound?.content?.positioned.count == 1)
    }

    @Test func sequentialCaptionPayloadMatchesTheRestoredCue() async throws {
        let fixture = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try Self.readCaptions(explicitOffset: true) })
            }
        }
        let cues = fixture.interval.cues
        let sign = NativeSubtitleWebVTT.subRipPayload(Self.sign)
        let dialogue = NativeSubtitleWebVTT.subRipPayload(Self.dialogue)
        #expect(cues.map(\.text) == [sign.text, dialogue.text])
        #expect(cues.map(\.webVTT) == [sign.webVTT, dialogue.webVTT])
        #expect(sign.text == "<i>North &lt;Gate&gt;</i>\nWatch your step.")
        #expect(sign.webVTT?.settings == Self.top)
        #expect(dialogue.text == "Wait for me." && dialogue.webVTT == nil)
    }

    @Test(arguments: [#"inline {\an8}"#, #"{\an8}{\an7}Repeated"#, #"{\an8\pos(0,0)}Compound"#, #"{\an0}Unknown"#])
    func unsupportedPacketOverridesRemainText(_ body: String) {
        let payload = NativeSubtitleWebVTT.subRipPayload(body)
        #expect(payload.text == body)
        #expect(payload.webVTT == nil)
    }

    private struct Fixture: Sendable {
        let interval: NativeSubtitleInterval
        let vtt: Data
        let plainCopy: [String]
    }

    private static func readCaptions(explicitOffset: Bool) throws -> Fixture {
        typealias Catalog = NativeMatroskaCueCatalog
        func element(_ id: [UInt8], _ bytes: [UInt8]) -> [UInt8] {
            precondition(bytes.count < 127)
            return id + [UInt8(bytes.count) | 0x80] + bytes
        }
        func block(relativeTime: UInt8, text: String) -> [UInt8] {
            element([0xA0], element([0xA1], [0x84, 0, relativeTime, 0] + Array(text.utf8))
                + element([0x9B], [0x0E, 0x74]))
        }
        let clock = element([0xE7], [0x0F, 0xA0])
        let first = block(relativeTime: 100, text: sign)
        let second = block(relativeTime: 250, text: dialogue)
        let bytes = Data(element([0x1F, 0x43, 0xB6, 0x75], clock + first + second))
        let catalog = Catalog(sourceLength: Int64(bytes.count), timestampScaleNanoseconds: 1_000_000,
            durationTicks: 9_000, tracks: [.init(number: 4, type: 17, codecID: "S_TEXT/UTF8", codecPrivate: Data())],
            cues: [.init(trackNumber: 4, start: 4_100, duration: 3_700, clusterOffset: 0,
                         relativeOffset: explicitOffset ? Int64(clock.count) : nil),
                   .init(trackNumber: 4, start: 4_250, duration: 3_700, clusterOffset: 0,
                         relativeOffset: explicitOffset ? Int64(clock.count + first.count) : nil)])
        let reader = MemoryReader(bytes)
        _ = try reader.seek(to: 1, relativeTo: SEEK_SET)
        let interval = try catalog.subtitleInterval(trackNumber: 4, sourceStart: 6_000, sourceEnd: 8_100,
            timestampShiftMicroseconds: 83_000, from: reader)
        let vtt = try catalog.webVTT(trackNumber: 4, sourceStart: 6_000, sourceEnd: 8_100,
            timestampShiftMicroseconds: 83_000, from: reader)
        let copy = try catalog.textCopy(trackIndex: 0, from: reader, checkCancellation: {})
        #expect(try reader.seek(to: 0, relativeTo: SEEK_CUR) == 1)
        return .init(interval: interval, vtt: vtt, plainCopy: copy.cues.map(\.text))
    }

    private final class MemoryReader: NativeMediaByteReader, @unchecked Sendable {
        private let bytes: Data
        private var index = 0
        init(_ bytes: Data) { self.bytes = bytes }
        func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
            let length = min(count, bytes.count - index)
            guard length > 0 else { return 0 }
            bytes.copyBytes(to: UnsafeMutableBufferPointer(start: buffer, count: length), from: index..<(index + length))
            index += length
            return length
        }
        func seek(to offset: Int64, relativeTo origin: Int32) throws -> Int64 {
            let base = origin == SEEK_CUR ? index : origin == SEEK_END ? bytes.count : 0
            let position = Int64(base).addingReportingOverflow(offset)
            guard !position.overflow, (0...Int64(bytes.count)).contains(position.partialValue) else {
                throw NativeMediaHTTPRangeReader.Failure.invalidSeek
            }
            index = Int(position.partialValue)
            return position.partialValue
        }
        func size() throws -> Int64 { Int64(bytes.count) }
        func cancel() {}
    }
}
