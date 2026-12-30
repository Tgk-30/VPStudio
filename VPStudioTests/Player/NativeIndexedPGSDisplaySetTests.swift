import CoreGraphics
import CryptoKit
import Foundation
import Testing
@testable import VPStudio

@Suite("Native indexed PGS display sets", .serialized)
struct NativeIndexedPGSDisplaySetTests {
    private typealias Catalog = NativeMatroskaCueCatalog

    @Test func sameLocalFileHasTwoIndependentCaptionPicturesAndExplicitClears() async throws {
        try await Task.detached {
            let pin = NativeMediaFileReader.RepresentationPin()
            let original = try NativeMediaFileReader(url: Self.fixture, representationPin: pin)
            let catalog = try Catalog.read(from: original, allowsIndexedPGS: true)
            let reader = try NativeMediaFileReader(url: Self.fixture, representationPin: pin)
            #expect(catalog.indexOrigin == .authored)
            #expect(catalog.timestampScaleNanoseconds == 1_000_000)
            #expect(catalog.durationTicks == 60_000)
            #expect(catalog.tracks.filter(\.isPGS).map(\.number) == [2, 3])
            let times = [4_000, 11_000, 19_000, 29_000, 31_000, 38_000, 39_000, 56_000].map(Int64.init)
            let english = catalog.cues.filter { $0.trackNumber == 2 }
            let french = catalog.cues.filter { $0.trackNumber == 3 }
            #expect(english.map(\.start) == times && french.map(\.start) == times)
            _ = try reader.seek(to: 13, relativeTo: SEEK_SET)
            // Decode deliberately out of order. No earlier palette/object
            // packet may prime a direct seek or leak across the languages.
            let last = try catalog.indexedPGSDisplay(for: french[6], from: reader)
            let clear = try catalog.indexedPGSDisplay(for: french[7], from: reader)
            let first = try catalog.indexedPGSDisplay(for: english[0], from: reader)
            let switchLanguage = try catalog.indexedPGSDisplay(for: french[0], from: reader)
            let restart = try catalog.indexedPGSDisplay(for: english[0], from: reader)
            #expect(try reader.seek(to: 0, relativeTo: SEEK_CUR) == 13)
            #expect(clear.regions.isEmpty)
            #expect(first.canvas == CGSize(width: 1_920, height: 1_080) && switchLanguage.canvas == first.canvas)
            #expect(first.regions.map(\.origin) == [.init(x: 350, y: 350), .init(x: 420, y: 452)])
            #expect(first.regions.map { $0.image.width } == [266, 230])
            #expect(first.regions.map { $0.image.height } == [68, 72])
            #expect(first.regions.map(\.isForced) == [false, false])
            let fingerprints = Self.fingerprints(first)
            let frenchFingerprints = Self.fingerprints(switchLanguage)
            #expect(last.regions.count == 2 && switchLanguage.regions.count == 2)
            #expect(fingerprints.count == 2 && frenchFingerprints.count == 2)
            #expect(fingerprints != frenchFingerprints)
            #expect(Self.fingerprints(restart) == fingerprints)
            let firstPixels = try #require(first.regions.first?.image.dataProvider?.data as Data?)
            #expect(Array(firstPixels.prefix(4)) == [0, 0, 0, 0])
            #expect(firstPixels[25 * 4 + 3] == 255)
            #expect(firstPixels[25 * 4] > 180)
            print("PGS fixture checked English=\(fingerprints) French=\(frenchFingerprints) clear=56000")
        }.value
    }

    @Test func defaultNativeRouteStillRefusesUnrenderablePGSInsteadOfDroppingCaptions() async throws {
        try await Task.detached {
            let reader = try NativeMediaFileReader(url: Self.fixture)
            #expect(throws: Catalog.Failure.unsupported) { try Catalog.read(from: reader) }
        }.value
    }

    @Test func sameLengthSubstituteCannotUseAnotherReadersCueIndex() async throws {
        try await Task.detached {
            let reader = try NativeMediaFileReader(url: Self.fixture)
            let catalog = try Catalog.read(from: reader, allowsIndexedPGS: true)
            let selected = try #require(catalog.cues.first { $0.trackNumber == 2 })
            let unproven = try NativeMediaFileReader(url: Self.fixture)
            #expect(throws: Catalog.Failure.unsupported) { try catalog.indexedPGSDisplay(for: selected, from: unproven) }
        }.value
    }

    @Test(arguments: [false, true])
    func physicalTimelineKeepsUnindexedClearsAndSupportsBackwardSeek(omitAllPGSCues: Bool) async throws {
        try await Task.detached {
            let file = try Data(contentsOf: Self.fixture)
            // CueTrackPositions offsets independently read from the fixture's
            // EBML metadata. Void only the index element, not the actual block.
            let omitted = omitAllPGSCues
                ? [36612, 36625, 36700, 36712, 36805, 36818, 36930, 36943,
                   36981, 36993, 37080, 37093, 37112, 37125, 37306, 37319]
                : [36700] // English clear at 11 s; French remains indexed.
            var variant = file
            for offset in omitted {
                try #require(variant[offset] == 0xb7)
                variant[offset] = 0xec
            }
            try Self.withFile(variant) { source in
                let pin = NativeMediaFileReader.RepresentationPin()
                let reader = try NativeMediaFileReader(url: source, representationPin: pin)
                _ = try reader.seek(to: 13, relativeTo: SEEK_SET)
                let catalog = try Catalog.read(from: reader, allowsIndexedPGS: true)
                #expect(catalog.cues.filter { $0.trackNumber == 2 || $0.trackNumber == 3 }.count == 16 - omitted.count)
                let timeline = try catalog.verifiedPGSTimeline(from: reader)
                let decodeReader = try NativeMediaFileReader(url: source, representationPin: pin)
                _ = try decodeReader.seek(to: 47, relativeTo: SEEK_SET)
                for track: UInt64 in [2, 3] {
                    for (time, start, end, regions) in [(59.9, 56.0, 60.0, 0), (19, 19, 29, 2), (11, 11, 19, 0),
                                                         (10.999, 4, 11, 2), (1, 0, 4, -1), (4, 4, 11, 2),
                                                         (31, 31, 38, 2), (38, 38, 39, 0), (39, 39, 56, 2)] {
                        let window = try #require(timeline.displayWindow(trackNumber: track, at: time))
                        #expect(window.startTime == start && window.endTime == end)
                        let display = try timeline.decode(window, from: decodeReader)
                        #expect((display?.regions.count ?? -1) == regions)
                    }
                }
                #expect(timeline.displayWindow(trackNumber: 2, at: 60) == nil)
                #expect(timeline.displayWindow(trackNumber: 2, at: .nan) == nil)
                #expect(timeline.displayWindow(trackNumber: 4, at: 5) == nil)
                #expect(try reader.seek(to: 0, relativeTo: SEEK_CUR) == 13)
                #expect(try decodeReader.seek(to: 0, relativeTo: SEEK_CUR) == 47)
                let held = try #require(timeline.displayWindow(trackNumber: 2, at: 5))
                let again = try catalog.verifiedPGSTimeline(from: reader)
                #expect(throws: Catalog.Failure.unsupported) { try again.decode(held, from: decodeReader) }
                let foreign = try NativeMediaFileReader(url: source)
                #expect(throws: Catalog.Failure.unsupported) { try timeline.decode(held, from: foreign) }
            }
        }.value
    }

    @Test func cancelledTimelineScanRestoresPositionWithoutReturningAPartialIndex() async throws {
        try await Task.detached {
            let reader = try NativeMediaFileReader(url: Self.fixture)
            let catalog = try Catalog.read(from: reader, allowsIndexedPGS: true)
            _ = try reader.seek(to: 35, relativeTo: SEEK_SET)
            var checks = 0
            #expect(throws: CancellationError.self) {
                try catalog.verifiedPGSTimeline(from: reader) {
                    checks += 1
                    if checks == 2 { throw CancellationError() }
                }
            }
            #expect(checks == 2)
            #expect(try reader.seek(to: 0, relativeTo: SEEK_CUR) == 35)
            #expect(try catalog.verifiedPGSTimeline(from: reader).displayWindow(trackNumber: 3, at: 57)?.startTime == 56)
        }.value
    }

    @Test func malformedOrAmbiguousPhysicalBitmapClockCannotQualify() async throws {
        try await Task.detached {
            let file = try Data(contentsOf: Self.fixture)
            var laced = file
            try #require(laced[2862] == 0x80)
            laced[2862] = 0x82
            try Self.withFile(laced) { source in
                let reader = try NativeMediaFileReader(url: source)
                let catalog = try Catalog.read(from: reader, allowsIndexedPGS: true)
                #expect(throws: Catalog.Failure.unsupported) { try catalog.verifiedPGSTimeline(from: reader) }
            }
        }.value
    }

    @Test func addressStillHasToMatchTheAuthoredBlockClockAndTrack() async throws {
        try await Task.detached {
            let slot = FileManager.default.temporaryDirectory.appending(path: "indexed-pgs-\(UUID())", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: slot, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: slot) }
            let modified = slot.appending(path: "wrong-clock.mkv")
            var fixture = try Data(contentsOf: Self.fixture)
            // Independent ffprobe packet position for the first PGS SimpleBlock.
            #expect(Array(fixture[2859..<2864]) == [0x82, 0x0f, 0xa0, 0x80, 0x16])
            fixture[2861] = 0xa1
            try fixture.write(to: modified)
            let reader = try NativeMediaFileReader(url: modified)
            let catalog = try Catalog.read(from: reader, allowsIndexedPGS: true)
            let selected = try #require(catalog.cues.first { $0.trackNumber == 2 })
            _ = try reader.seek(to: 7, relativeTo: SEEK_SET)
            #expect(throws: Catalog.Failure.malformed) { try catalog.indexedPGSDisplay(for: selected, from: reader) }
            #expect(try reader.seek(to: 0, relativeTo: SEEK_CUR) == 7)
        }.value
    }

    @Test func incompleteDependentAndOversizedDisplaysDoNotPassAsClears() async throws {
        try await Task.detached {
            let fixture = try Data(contentsOf: Self.fixture)
            let packet = fixture.subdata(in: 2863..<4926)
            #expect(throws: NativePGSDisplaySet.Failure.malformed) {
                try NativePGSDisplaySet(decoding: packet.dropLast())
            }
            var dependent = packet
            dependent[10] = 0 // No epoch reset; a seek cannot prove its state.
            #expect(throws: NativePGSDisplaySet.Failure.dependentDisplay) {
                try NativePGSDisplaySet(decoding: dependent)
            }
            var oversized = packet
            oversized[3] = 0xff
            #expect(throws: NativePGSDisplaySet.Failure.limitExceeded) {
                try NativePGSDisplaySet(decoding: oversized)
            }
        }.value
    }

    private static var fixture: URL {
        TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Fixtures/NativeMedia/PGSTrackSwitch.mkv")
    }

    private static func fingerprints(_ display: NativePGSDisplaySet) -> [String] {
        display.regions.compactMap { region in
            guard let bytes = region.image.dataProvider?.data else { return nil }
            return SHA256.hash(data: bytes as Data).map { String(format: "%02x", $0) }.joined()
        }
    }

    private static func withFile(_ data: Data, _ body: (URL) throws -> Void) throws {
        let slot = FileManager.default.temporaryDirectory.appending(path: "pgs-timeline-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: slot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: slot) }
        let source = slot.appending(path: "bitmap.mkv")
        try data.write(to: source)
        try body(source)
    }
}
