import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@Suite("Matroska text tracks absent from a video seek table", .serialized)
struct NativeMatroskaTextIndexTests {
    private typealias Catalog = NativeMatroskaCueCatalog
    private typealias HTTP = NativeMediaHTTPRangeReader

    @Test(arguments: [false, true], [false, true])
    func videoIndexSurvivesMissingTextEntries(remote: Bool, both: Bool) async throws {
        try await Task.detached {
            let reference = try Self.catalog(.complete, remote: remote)
            let variant: Variant = both ? .videoOnly : .oneMissing
            let recovered = try Self.catalog(variant, remote: remote)
            #expect(recovered.tracks.map(\.number) == [1, 2, 3])
            #expect(recovered.indexOrigin == reference.indexOrigin)
            for track: UInt64 in [1, 2, 3] {
                #expect(recovered.cues.filter { $0.trackNumber == track } == reference.cues.filter { $0.trackNumber == track })
            }
        }.value
    }

    @Test func textOffsetsBelongOnlyToTheOriginalRepresentation() async throws {
        try await Task.detached {
            let bytes = Self.document(.videoOnly)
            let pin = HTTP.RepresentationPin()
            let catalog = try Catalog.read(from: Self.metadata(bytes, pin: pin))
            let first = try #require(catalog.cues.first { $0.trackNumber == 2 })
            let sibling = try Self.metadata(bytes, pin: pin)
            #expect(try catalog.subtitleText(for: first, from: sibling) == "First")
            let fresh = HTTP.RepresentationPin()
            let other = try Self.metadata(bytes, pin: fresh)
            #expect(throws: Catalog.Failure.unsupported) { try catalog.subtitleText(for: first, from: other) }
            #expect(throws: Catalog.Failure.unsupported) {
                try catalog.subtitleInterval(trackNumber: 2, sourceStart: 0, sourceEnd: 100,
                    timestampShiftMicroseconds: 0, from: other)
            }
            #expect(throws: Catalog.Failure.unsupported) {
                try catalog.textCopy(trackIndex: 1, from: other, checkCancellation: {})
            }
            #expect(fresh.cachedByteCount == 0)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mkv")
            try bytes.write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            let local = try NativeMediaFileReader(url: url)
            let localIndex = try Catalog.read(from: local)
            let matching = try NativeMediaFileReader(url: url, representationPin: local.representationPin)
            let unrelated = try NativeMediaFileReader(url: url)
            #expect(try localIndex.subtitleText(for: first, from: matching) == "First")
            #expect(throws: Catalog.Failure.unsupported) { try localIndex.subtitleText(for: first, from: unrelated) }
            #expect(throws: Catalog.Failure.unsupported) { try localIndex.subtitleText(for: first, from: sibling) }
        }.value
    }

    @Test func changedFileOrInappropriateReaderCannotAuthorizeRepair() async throws {
        try await Task.detached {
            let bytes = Self.document(.videoOnly)
            let changed = try Self.metadata(bytes, pin: .init(), changed: true)
            #expect(throws: HTTP.Failure.changedRepresentation) { try Catalog.read(from: changed) }
            let unpinned = try Self.metadata(bytes, pin: nil)
            #expect(throws: Catalog.Failure.unsupported) { try Catalog.read(from: unpinned) }
            let decoder = try Self.metadata(bytes, pin: .init(), chunk: 65_536)
            #expect(throws: Catalog.Failure.unsupported) { try Catalog.read(from: decoder) }
        }.value
    }

    @Test func aClusterOutsideTheVideoIndexIsNotAnInvisibleGap() async throws {
        try await Task.detached {
            let bytes = Self.document(.additional)
            let reader = try Self.metadata(bytes, pin: .init())
            let index = try Catalog.read(from: reader)
            let lines = try index.subtitleInterval(trackNumber: 3, sourceStart: 2_900, sourceEnd: 3_000,
                timestampShiftMicroseconds: 0, from: reader)
            #expect(lines.cues.map(\.text) == ["Elsewhere"])
            #expect(index.cues.filter { $0.trackNumber == 1 }.map(\.start) == [0, 4_000])
            let text = try index.webVTT(trackNumber: 2, sourceStart: 4_000, sourceEnd: 5_000,
                timestampShiftMicroseconds: 0, from: reader)
            #expect(String(decoding: text, as: UTF8.self).contains("First"))
        }.value
    }

    @Test @MainActor func recoveredTracksKeepTheirOwnWordsAndClearAtResume() async throws {
        let entries = try await Task.detached {
            let reader = try Self.metadata(Self.document(.dialogue), pin: .init())
            let catalog = try Catalog.read(from: reader)
            return try [1, 2].map { ordinal in
                let body = try catalog.webVTT(trackNumber: catalog.tracks[ordinal].number, sourceStart: 4_000,
                    sourceEnd: 8_000, timestampShiftMicroseconds: 83_000, from: reader)
                return try #require(NativeAuthoredCaptionCache.Entry(webVTT: body, track: Int32(ordinal),
                    sequence: 1, sourceInterval: 4..<8, clockOffset: 0.083, preservesStyling: true))
            }
        }.value
        var cache = NativeAuthoredCaptionCache()
        for entry in entries {
            let retained = cache.retain(entry)
            #expect(retained)
        }
        let states: [(String, Int32, Double, String?)] = [
            ("resume", 1, 4.5, "The last train left at midnight."),
            ("switch", 2, 4.5, "Le dernier train est parti à minuit."),
            ("clear", 2, 4.9, nil),
            ("end", 1, 5, nil),
            ("next", 1, 6.5, "Then we walk."),
            ("rewind", 1, 4.5, "The last train left at midnight.")
        ]
        for (name, track, time, expected) in states {
            let frame = cache.presentation(track: track, at: time)
            let visible = try #require(frame)
            #expect(visible.text == expected)
            #expect((visible.content == nil) == (expected == nil))
            #if os(visionOS) && targetEnvironment(simulator)
            if let output = ProcessInfo.processInfo.environment["VPSTUDIO_TEXT_INDEX_OUTPUT"] {
                let view = ZStack {
                    Color(white: 0.26)
                    if let content = visible.content {
                        NativeWindowCaptionLayer(content: content, fontSize: 26, appearance: .default,
                            topInset: 44, bottomInset: 112, videoAspectRatio: 2.35)
                    }
                }.frame(width: 560, height: 360)
                let png = try #require(ImageRenderer(content: view).uiImage?.pngData())
                try png.write(to: URL(fileURLWithPath: output).appendingPathComponent(name + ".png"))
            }
            #endif
        }
    }

    @Test func aFailedScanCannotPublishOnlyTheFirstCluster() async throws {
        try await Task.detached {
            for variant in [Variant.noDuration, .badPointer, .badTimestamp, .noBlocks, .invisible, .unbounded,
                            .unknownCluster, .truncated, .laced, .reference, .codecState, .encrypted, .simple,
                            .partial, .duplicate, .badDuration, .noVideo, .missingLastDuration] {
                let bytes = Self.document(variant, padding: 12)
                let reader = try Self.metadata(bytes, pin: .init())
                _ = try reader.seek(to: 13, relativeTo: SEEK_SET)
                #expect(throws: Catalog.Failure.self, "\(variant)") { try Catalog.read(from: reader) }
                #expect(try reader.seek(to: 0, relativeTo: SEEK_CUR) == 13)
            }
        }.value
    }

    @Test func pinnedRangeWorkIsBoundedEvenWhenEveryPageContainsValidHeaders() async throws {
        try await Task.detached {
            for variant in [Variant.manyHeaders, .manyRequests] {
                let bytes = Self.document(variant, padding: 12)
                let pin = HTTP.RepresentationPin()
                let requests = PageCount()
                let reader = try Self.metadata(bytes, pin: pin, requests: requests)
                #expect(throws: Catalog.Failure.limitExceeded) { try Catalog.read(from: reader) }
                #expect(pin.cachedByteCount <= 17 * 32_768)
                // One initial page plus at most 16 scan requests. The
                // segment walk reaches the short terminal page early.
                #expect(requests.count == (variant == .manyRequests ? 17 : 1))
            }
        }.value
    }


    private static func catalog(_ variant: Variant, remote: Bool) throws -> Catalog {
        let bytes = document(variant)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mkv")
        defer { if !remote { try? FileManager.default.removeItem(at: url) } }
        let reader: any NativeMediaByteReader
        let pin = HTTP.RepresentationPin()
        if remote {
            reader = try metadata(bytes, pin: pin)
        } else {
            try bytes.write(to: url)
            reader = try NativeMediaFileReader(url: url)
        }
        _ = try reader.seek(to: 7, relativeTo: SEEK_SET)
        let catalog = try Catalog.read(from: reader)
        #expect(try reader.seek(to: 0, relativeTo: SEEK_CUR) == 7)
        if remote {
            #expect(pin.cachedByteCount <= (variant == .complete ? 1 : 3) * 32 * 1_024)
        }
        // A cold caption request in the second cluster also needs a cue
        // authored before that cluster. Check the exact end and a reverse read.
        func lines(_ track: UInt64, _ start: Int64) throws -> [String] {
            try catalog.subtitleInterval(trackNumber: track, sourceStart: start, sourceEnd: start + 50,
                timestampShiftMicroseconds: 0, from: reader).cues.map(\.text)
        }
        #expect(try lines(2, 4_500) == ["First"])
        #expect(try lines(3, 4_500) == ["Deux"])
        #expect(try lines(2, 5_000).isEmpty)
        #expect(try lines(2, 6_500) == ["Later"])
        #expect(try lines(2, 950).isEmpty)
        #expect(try lines(2, 1_000) == ["First"])
        #expect(try reader.seek(to: 0, relativeTo: SEEK_CUR) == 7)
        return catalog
    }

    private final class PageCount: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func increment() { lock.withLock { value += 1 } }
        var count: Int { lock.withLock { value } }
    }

    private static func metadata(_ bytes: Data, pin: HTTP.RepresentationPin?, chunk: Int = 32_768,
                                 changed: Bool = false, requests: PageCount? = nil) throws -> HTTP {
        let session = URLProtocolHarness.makeSession { request in
            requests?.increment()
            let range = try #require(request.value(forHTTPHeaderField: "Range"))
            let offsets = range.dropFirst(6).split(separator: "-").compactMap { Int($0) }
            try #require(offsets.count == 2)
            let start = offsets[0], end = min(offsets[1], bytes.count - 1)
            try #require(start <= end)
            let tag = changed && start != 0 ? "\"different\"" : "\"same\""
            let url = try #require(request.url)
            let response = try #require(HTTPURLResponse(url: url, statusCode: 206,
                httpVersion: nil, headerFields: ["Content-Range": "bytes \(start)-\(end)/\(bytes.count)", "ETag": tag]))
            return (response, bytes.subdata(in: start..<(end + 1)))
        }
        defer { session.invalidateAndCancel() }
        let stream = StreamInfo(streamURL: try #require(URL(string: "https://93.184.216.34/opaque")),
            quality: .hd1080p, codec: .h264, audio: .unknown, source: .webDL, hdr: .sdr,
            fileName: "Show.S02E06.mkv", sizeBytes: Int64(bytes.count), debridService: "fixture")
        return try HTTP(stream: stream, chunkBytes: chunk, configuration: session.configuration, representationPin: pin)
    }

    private enum Variant {
        case complete, oneMissing, videoOnly, dialogue, noDuration, badPointer, badTimestamp, noBlocks, invisible, unbounded
        case unknownCluster, truncated, laced, reference, codecState, encrypted, simple, additional, partial
        case duplicate, badDuration, noVideo, missingLastDuration, manyHeaders, manyRequests
    }

    // EBML metadata only. The large inert block bodies contain no media.
    // Replacing a CuePoint with Void preserves every other byte offset.
    private static func document(_ variant: Variant, padding: Int = 384 * 1_024) -> Data {
        func uint(_ n: Int) -> Data {
            var value = UInt32(n).bigEndian
            return withUnsafeBytes(of: &value) { Data($0) }
        }
        func element(_ id: Int, _ data: Data) -> Data {
            Data(uint(id).drop(while: { $0 == 0 })) + uint(data.count | 0x1000_0000) + data
        }
        func number(_ id: Int, _ n: Int) -> Data { element(id, uint(n)) }
        let header = element(0x1A45_DFA3, element(0x4282, Data("matroska".utf8)))
        let info = element(0x1549_A966, number(0x4489, Int(Float(8_000).bitPattern)))
        let tracks = element(0x1654_AE6B, (1...3).reduce(into: Data()) { result, n in
            let codec = n == 1 ? "V_MPEG4/ISO/AVC" : "S_TEXT/UTF8"
            result += element(0xAE, number(0xD7, n) + number(0x83, n == 1 ? 1 : 17) + element(0x86, Data(codec.utf8)))
        })
        let picture = element(0xA3, Data([0x81, 0, 0, 0x80]) + Data(repeating: 0xCC, count: padding))
        func caption(_ track: UInt8, _ time: Int16, _ duration: Int, _ text: String) -> Data {
            let prefix: [UInt8] = [0x80 | track, UInt8(truncatingIfNeeded: time >> 8), UInt8(truncatingIfNeeded: time),
                                   variant == .invisible ? 8 : variant == .laced ? 2 : 0]
            let block = element(0xA1, Data(prefix) + Data(text.utf8))
            if variant == .simple { return element(0xA3, Data(prefix) + Data(text.utf8)) }
            let omit = variant == .noDuration || (variant == .missingLastDuration && text == "Later")
            var fields = block + number(omit ? 0xEC : 0x9B, duration)
            if variant == .reference { fields += number(0xFB, 1) }
            if variant == .codecState { fields += number(0xA4, 1) }
            return element(variant == .noBlocks ? 0xEC : 0xA0, fields)
        }
        let first = caption(2, 1_000, 4_000, variant == .dialogue ? "The last train left at <i>midnight</i>." : "First")
        let second = caption(3, -100, 1_000, variant == .dialogue ? "Le dernier train est parti à minuit." : "Deux")
        let later = caption(2, 2_000, 1_000, variant == .dialogue ? "Then we walk." : "Later")
        var body = number(0xE7, 0) + picture + first
        if variant == .duplicate { body += first }
        if variant == .encrypted { body += element(0xAF, Data([1])) }
        if variant == .manyHeaders {
            for _ in 0..<4_096 { body += element(0xEC, Data()) }
        }
        if variant == .manyRequests {
            for _ in 0..<18 { body += element(0xEC, Data(count: 32_768)) }
        }
        var firstCluster = element(0x1F43_B675, body)
        if variant == .unknownCluster { firstCluster.replaceSubrange(4..<8, with: [0x1F, 0xFF, 0xFF, 0xFF]) }
        if variant == .additional {
            firstCluster += element(0x1F43_B675, number(0xE7, 2_000) + caption(3, 500, 600, "Elsewhere"))
        }
        let lastCluster = element(0x1F43_B675, number(0xE7, 4_000) + picture + second + later)
        let clock = number(0xE7, 0).count
        func table(at base: Int) -> Data {
            func point(_ track: Int, _ time: Int, _ length: Int?, _ cluster: Int, _ offset: Int) -> Data {
                let visible = (track == 1 && variant != .noVideo) || variant == .complete
                    || (track == 3 && (variant == .oneMissing || variant == .badDuration))
                    || (track == 2 && variant == .partial && time == 1_000)
                var fields = number(0xF7, track) + number(0xF1, cluster) + number(0xF0, offset)
                if let length { fields += number(0xB2, variant == .badDuration ? length + 1 : length) }
                return element(visible ? 0xBB : 0xEC, number(0xB3, time) + element(0xB7, fields))
            }
            let next = base + firstCluster.count
            var points = point(1, 0, nil, base + (variant == .badPointer ? 1 : 0), clock)
            points += point(2, 1_000, 4_000, base, clock + picture.count)
            points += point(3, 3_900, 1_000, next, clock + picture.count)
            points += point(1, variant == .badTimestamp ? 4_001 : 4_000, nil, next, clock)
            points += point(2, 6_000, 1_000, next, clock + picture.count + second.count)
            return element(0x1C53_BB6B, points)
        }
        let base = info.count + tracks.count + table(at: 0).count
        var segment = element(0x1853_8067, info + tracks + table(at: base) + firstCluster + lastCluster)
        if variant == .unbounded { segment.replaceSubrange(4..<8, with: [0x1F, 0xFF, 0xFF, 0xFF]) }
        if variant == .truncated { segment.removeLast() }
        return header + segment
    }
}

