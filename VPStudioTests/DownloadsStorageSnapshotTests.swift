import Testing
@testable import VPStudio

@Suite("Downloads Storage Snapshot")
struct DownloadsStorageSnapshotTests {
    @Test func zeroFreeSpaceIsDifferentFromAnUnavailableReading() {
        #expect(DownloadsStorageSnapshot(totalBytes: 100, availableBytes: 0)
            != DownloadsStorageSnapshot(totalBytes: 100, availableBytes: -1))
    }

    @Test
    func snapshotPreservesDeterministicCapacityValues() {
        let snapshot = DownloadsStorageSnapshot(
            totalBytes: Int64(256) * 1_024 * 1_024 * 1_024,
            availableBytes: Int64(192) * 1_024 * 1_024 * 1_024
        )

        #expect(snapshot.totalBytes == 274_877_906_944)
        #expect(snapshot.availableBytes == 206_158_430_208)
    }

    @Test
    func snapshotRejectsInvalidNegativeProbeValues() {
        let snapshot = DownloadsStorageSnapshot(totalBytes: -1, availableBytes: -2)

        #expect(snapshot.totalBytes == 0)
        #expect(snapshot.availableBytes == nil)
    }

    @Test
    func presentationKeepsVisualMinimumOutOfSemanticPercentage() {
        let semanticFraction = DownloadsStoragePresentationPolicy.semanticFraction(
            downloadedBytes: 1,
            totalBytes: 10_000
        )
        let visualFraction = DownloadsStoragePresentationPolicy.visualFraction(
            downloadedBytes: 1,
            totalBytes: 10_000
        )

        #expect(semanticFraction == 0.0001)
        #expect(visualFraction == DownloadsStoragePresentationPolicy.minimumVisibleFraction)
        #expect(DownloadsStoragePresentationPolicy.percentageLabel(downloadedBytes: 1, totalBytes: 10_000) == "<1%")
    }

    @Test
    func presentationShowsTrueZeroWithoutInventingAProgressSliver() {
        #expect(DownloadsStoragePresentationPolicy.semanticFraction(downloadedBytes: 0, totalBytes: 10_000) == 0)
        #expect(DownloadsStoragePresentationPolicy.visualFraction(downloadedBytes: 0, totalBytes: 10_000) == 0)
        #expect(DownloadsStoragePresentationPolicy.percentageLabel(downloadedBytes: 0, totalBytes: 10_000) == "0%")
    }

    @Test
    func presentationDoesNotClaimDevicePercentageWithoutCapacity() {
        #expect(DownloadsStoragePresentationPolicy.semanticFraction(downloadedBytes: 100, totalBytes: 0) == nil)
        #expect(DownloadsStoragePresentationPolicy.visualFraction(downloadedBytes: 100, totalBytes: 0) == 0)
        #expect(DownloadsStoragePresentationPolicy.percentageLabel(downloadedBytes: 100, totalBytes: 0) == nil)
    }

    @Test
    func presentationSaturatesCorruptOverCapacityValues() {
        #expect(DownloadsStoragePresentationPolicy.semanticFraction(downloadedBytes: 200, totalBytes: 100) == 1)
        #expect(DownloadsStoragePresentationPolicy.visualFraction(downloadedBytes: 200, totalBytes: 100) == 1)
        #expect(DownloadsStoragePresentationPolicy.percentageLabel(downloadedBytes: 200, totalBytes: 100) == "100%")
    }
}
