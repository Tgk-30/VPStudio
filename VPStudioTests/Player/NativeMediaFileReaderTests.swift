import Darwin
import Foundation
import Testing
@testable import VPStudio

@Suite("Native media stable bounded local input", .serialized)
struct NativeMediaFileReaderTests {
    typealias Reader = NativeMediaFileReader

    @Test func readsSeeksAndConfirmedEOFUseTheSameFile() async throws {
        let fixture = try Fixture(bytes: Data(0..<12))
        defer { fixture.remove() }
        let reader = try Reader(url: fixture.url)
        try await worker { () throws -> Void in
            #expect(try reader.size() == 12)
            #expect(try Self.read(reader, count: 3) == Data([0, 1, 2]))
            #expect(try reader.seek(to: -2, relativeTo: SEEK_END) == 10)
            #expect(try Self.read(reader, count: 10) == Data([10, 11]))
            #expect(try Self.read(reader, count: 1).isEmpty)
            #expect(try reader.seek(to: -9, relativeTo: SEEK_CUR) == 3)
            #expect(try Self.read(reader, count: 2) == Data([3, 4]))
        }
    }

    @Test func invalidSeeksDoNotPoisonOrWrapTheReader() async throws {
        let fixture = try Fixture(bytes: Data(0..<12))
        defer { fixture.remove() }
        let reader = try Reader(url: fixture.url)
        try await worker { () throws -> Void in
            #expect(throws: Reader.Failure.invalidSeek) { try reader.seek(to: -1, relativeTo: SEEK_SET) }
            #expect(throws: Reader.Failure.invalidSeek) { try reader.seek(to: 1, relativeTo: 57) }
            #expect(throws: Reader.Failure.invalidSeek) { try reader.seek(to: Int64.max, relativeTo: SEEK_END) }
            #expect(throws: Reader.Failure.invalidSeek) { try reader.seek(to: 13, relativeTo: SEEK_SET) }
            #expect(throws: Reader.Failure.invalidSeek) { try Self.read(reader, count: 0) }
            #expect(try Self.read(reader, count: 2) == Data([0, 1]))
        }
    }

    @Test func readAllocationAndIOAreBoundedEvenForALargeRequest() async throws {
        let fixture = try Fixture(bytes: Data(repeating: 27, count: 2 * 1_024 * 1_024))
        defer { fixture.remove() }
        let reader = try Reader(url: fixture.url)
        try await worker { () throws -> Void in
            let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 1_024 * 1_024)
            defer { buffer.deallocate() }
            #expect(try reader.read(into: buffer, count: Int.max) == 1_024 * 1_024)
            #expect(buffer[0] == 27 && buffer[1_024 * 1_024 - 1] == 27)
        }
    }

    @Test func emptyRegularFileHasConfirmedEOF() async throws {
        let fixture = try Fixture(bytes: Data())
        defer { fixture.remove() }
        let reader = try Reader(url: fixture.url)
        try await worker { () throws -> Void in
            #expect(try reader.size() == 0)
            #expect(try Self.read(reader, count: 1).isEmpty)
        }
    }

    @Test func cancellationRevokesReadSeekAndSizeWithoutClosingAnActiveDescriptor() async throws {
        let fixture = try Fixture(bytes: Data([1, 2, 3]))
        defer { fixture.remove() }
        let reader = try Reader(url: fixture.url)
        try await worker { () throws -> Void in #expect(try Self.read(reader, count: 1) == Data([1])) }
        reader.cancel()
        try await worker { () throws -> Void in
            #expect(throws: Reader.Failure.cancelled) { try Self.read(reader, count: 1) }
            #expect(throws: Reader.Failure.cancelled) { try reader.seek(to: 0, relativeTo: SEEK_SET) }
            #expect(throws: Reader.Failure.cancelled) { try reader.size() }
        }
    }

    @MainActor @Test func diskReadsCannotRunOnTheMainExecutor() throws {
        let fixture = try Fixture(bytes: Data([1]))
        defer { fixture.remove() }
        let reader = try Reader(url: fixture.url)
        #expect(throws: Reader.Failure.invalidExecutor) { try reader.size() }
    }

    @Test func rejectsURLsDirectoriesSymlinksAndPipes() throws {
        let fixture = try Fixture(bytes: Data([1]))
        defer { fixture.remove() }
        #expect(throws: Reader.Failure.invalidSource) { try Reader(url: URL(string: "https://93.184.216.34/movie.mkv")!) }
        #expect(throws: Reader.Failure.invalidSource) { try Reader(url: fixture.root) }
        #expect(throws: Reader.Failure.invalidSource) { try Reader(url: URL(string: fixture.url.absoluteString + "?token=bad")!) }
        #expect(throws: Reader.Failure.invalidSource) { try Reader(url: URL(string: fixture.url.absoluteString + "%00ignored")!) }
        #expect(throws: Reader.Failure.invalidSource) { try Reader(url: URL(string: "file://remote.invalid" + fixture.url.path)!) }
        let link = fixture.root.appendingPathComponent("link.mkv")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: fixture.url)
        #expect(throws: Reader.Failure.invalidSource) { try Reader(url: link) }
        let pipe = fixture.root.appendingPathComponent("pipe.mkv")
        #expect(mkfifo(pipe.path, 0o600) == 0)
        #expect(throws: Reader.Failure.invalidSource) { try Reader(url: pipe) }
    }

    @Test func editedOrTruncatedFileCannotSupplyLaterBytes() async throws {
        for truncate in [false, true] {
            let fixture = try Fixture(bytes: Data([1, 2, 3, 4]))
            defer { fixture.remove() }
            let reader = try Reader(url: fixture.url)
            try await worker { () throws -> Void in #expect(try Self.read(reader, count: 1) == Data([1])) }
            let handle = try FileHandle(forWritingTo: fixture.url)
            if truncate { try handle.truncate(atOffset: 1) }
            else { try handle.write(contentsOf: Data([8, 7, 6, 5])) }
            try handle.close()
            try await worker { () throws -> Void in
                #expect(throws: Reader.Failure.changedRepresentation) { try Self.read(reader, count: 1) }
                #expect(throws: Reader.Failure.changedRepresentation) { try reader.size() }
            }
        }
    }

    @Test func replacementBetweenGenerationsIsRejectedButSameFileReopens() async throws {
        let fixture = try Fixture(bytes: Data([1, 2, 3]))
        defer { fixture.remove() }
        let pin = Reader.RepresentationPin()
        _ = try Reader(url: fixture.url, representationPin: pin)
        let same = try Reader(url: fixture.url, representationPin: pin)
        try await worker { () throws -> Void in #expect(try same.size() == 3) }
        try Data([4, 5, 6]).write(to: fixture.url, options: .atomic)
        #expect(throws: Reader.Failure.changedRepresentation) { try Reader(url: fixture.url, representationPin: pin) }
    }

    private static func read(_ reader: Reader, count: Int) throws -> Data {
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: max(1, count))
        defer { buffer.deallocate() }
        let amount = try reader.read(into: buffer, count: count)
        return Data(bytes: buffer, count: amount)
    }

    private struct Fixture: Sendable {
        let root: URL
        var url: URL { root.appendingPathComponent("download.mkv") }
        init(bytes: Data) throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("native-file-reader-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try bytes.write(to: url)
        }
        func remove() { try? FileManager.default.removeItem(at: root) }
    }

    private func worker<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(with: Result(catching: body)) }
        }
    }
}
