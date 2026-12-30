import Foundation
import Testing
@testable import VPStudio

@MainActor
@Suite("Managed AVI source approval stays with the checked file")
struct ManagedAVISourceCommitTests {
    enum Change: String, CaseIterable, Sendable {
        case none, equalBytesReplacement, sameSizeEdit, missing, repaired, changesMode
    }

    @Test(arguments: Change.allCases)
    func embeddedAdmissionDoesNotApplyTheOldIndexToANewRepresentation(change: Change) async throws {
        try await withDownload(initiallyBroken: change == .repaired) { stream, bytes in
            var reads = 0
            let result = await EmbeddedPlaybackAdmission.confirm(stream: stream, ownsLaunch: { true }) {
                reads += 1
                if reads == 2 { try change.apply(to: stream.streamURL, bytes: bytes) }
                return reads == 2 && change == .changesMode ? .ksPlayerDirect : .apple
            }
            #expect(reads == 2)
            if change == .none || change == .changesMode {
                #expect(result == .allowed)
            } else {
                #expect(result != .allowed && result != .unsupported(.apple))
                #expect(result.message?.contains("download changed") == true)
                #expect(result.message?.contains("try again") == true)
            }
            let fresh = await EmbeddedPlaybackAdmission.confirm(stream: stream, ownsLaunch: { true }, readMode: { .apple })
            #expect(fresh == (change == .missing ? .unsupported(.apple) : .allowed))
        }
    }

    @Test(arguments: Change.allCases)
    func sourcePickerKeepsTheCurrentVideoWhenTheCheckedDownloadChanges(change: Change) async throws {
        try await withDownload(initiallyBroken: change == .repaired) { stream, bytes in
            let current = Fixtures.stream(fileName: "Current.mp4")
            let queue = [current, stream]
            var reads = 0
            let chosen = try await PlayerSourceChoicePolicy.selection(id: stream.id, currentID: current.id,
                isCurrent: { true }, currentQueue: { queue }, readMode: {
                    reads += 1
                    if reads == 2 { try change.apply(to: stream.streamURL, bytes: bytes) }
                    return reads == 2 && change == .changesMode ? .ksPlayerDirect : .apple
                }, scope: .downloadsOnly, expectedRoute: .avPlayer, requiresAppleExpanded: true)
            #expect(reads == 2 && queue[1] == stream)
            switch change {
            case .none: #expect(chosen == .switchTo(stream))
            case .changesMode: #expect(chosen == .routeChanged)
            default: #expect(chosen == .obsolete)
            }
            let retry = try await PlayerSourceChoicePolicy.selection(id: stream.id, currentID: current.id,
                isCurrent: { true }, currentQueue: { queue }, readMode: { .apple }, scope: .downloadsOnly,
                expectedRoute: .avPlayer, requiresAppleExpanded: true)
            #expect(retry == (change == .sameSizeEdit || change == .missing ? .unavailable : .switchTo(stream)))
        }
    }

    private func withDownload(initiallyBroken: Bool, _ operation: (StreamInfo, Data) async throws -> Void) async throws {
        let fixtures = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/NativeMedia")
        let original = try Data(contentsOf: fixtures.appendingPathComponent("NativeManagedIndexedAVI.avi"))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("owned-avi-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("Saved Copy.avi")
        try (initiallyBroken ? Data("not a valid AVI index".utf8) : original).write(to: file)
        var local = Fixtures.stream(url: file.absoluteString, codec: .unknown, fileName: file.lastPathComponent)
        local.hdr = .sdr
        local.debridService = "local"
        local.downloadedCopyFingerprint = "avi-copy-test-fixture"
        try await operation(local, original)
    }
}

private extension ManagedAVISourceCommitTests.Change {
    func apply(to file: URL, bytes: Data) throws {
        switch self {
        case .none, .changesMode: break
        case .equalBytesReplacement, .repaired:
            try bytes.write(to: file, options: .atomic)
        case .sameSizeEdit:
            let writer = try FileHandle(forWritingTo: file)
            defer { try? writer.close() }
            try writer.write(contentsOf: Data([0x00]))
            try writer.synchronize()
            let current = try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber
            #expect(current?.intValue == bytes.count)
        case .missing:
            try FileManager.default.removeItem(at: file)
        }
    }
}
