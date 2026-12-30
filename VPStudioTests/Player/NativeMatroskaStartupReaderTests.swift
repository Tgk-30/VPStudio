import Foundation
import Testing
@testable import VPStudio

@Suite("Native Matroska metadata reader")
struct NativeMatroskaStartupReaderTests {
    private enum Marker: Error, Equatable { case metadata, demux }

    @Test func remoteBootstrapReadsMetadataBeforeOpeningTheAdaptiveDemuxer() async throws {
        let session = try NativeMediaVODSession(container: .matroska,
            metadataReaderFactory: { _ in throw Marker.metadata },
            readerFactory: { _ in throw Marker.demux })
        await #expect(throws: Marker.metadata) {
            _ = try await session.start(preparingSourceTime: 0)
        }
        await session.shutdown()
        #expect(session.snapshot.stopped && session.snapshot.activeJobs == 0)
    }

    @Test func singleReaderBootstrapStillWorksWithoutADedicatedMetadataFactory() async throws {
        let session = try NativeMediaVODSession(container: .matroska,
            readerFactory: { _ in throw Marker.demux })
        await #expect(throws: Marker.demux) {
            _ = try await session.start(preparingSourceTime: 9)
        }
        await session.shutdown()
        #expect(session.snapshot.stopped && session.snapshot.activeJobs == 0)
    }
}
