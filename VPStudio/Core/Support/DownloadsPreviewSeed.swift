import Foundation

/// Realistic mock content for visual QA of the **real** Downloads surface (`DownloadsView`).
///
/// Builds two in-flight downloads (one downloading, one resolving), one failed item, and one
/// completed item, grouped the way `DownloadsViewModel` groups them, using the shared IMDb-keyed
/// artwork seed.
/// Wired into Test Mode via a seeded
/// `DownloadsViewModel` rendered behind `DownloadsView(viewModel:disablesAutomaticTasks: true)`,
/// mirroring [`DiscoverPreviewSeed`] / [`DetailPreviewSeed`].
enum DownloadsPreviewSeed {
    static var tasks: [DownloadTask] { groups.flatMap(\.tasks) }
    static var terminalGroups: [DownloadMediaGroup] { groups.filter { !$0.hasActiveDownloads } }

    static var groups: [DownloadMediaGroup] {
        let dune = DiscoverPreviewSeed.movies[0]
        let severance = DiscoverPreviewSeed.shows[0]
        let oppenheimer = DiscoverPreviewSeed.movies[1]
        let spiderVerse = DiscoverPreviewSeed.movies[2]

        let downloading = DownloadTask(
            id: "seed-dl-dune",
            mediaId: dune.imdbId,
            fileName: "Dune.Part.Two.2024.2160p.HDR.mkv",
            status: .downloading,
            progress: 0.62,
            bytesWritten: 5_300_000_000,
            totalBytes: 8_500_000_000,
            mediaTitle: dune.title,
            mediaType: "movie",
            posterPath: dune.poster,
            // Recent start so the average-speed ETA renders realistically in QA
            // (5.3 GB in ~200s ≈ 26 MB/s → ~2 min left on the remaining 3.2 GB).
            createdAt: Date(timeIntervalSinceNow: -200)
        )
        let resolving = DownloadTask(
            id: "seed-dl-severance",
            mediaId: severance.imdbId,
            episodeId: "\(severance.imdbId)-s2e1",
            fileName: "Severance.S02E01.1080p.mkv",
            status: .resolving,
            progress: 0,
            bytesWritten: 0,
            totalBytes: 2_100_000_000,
            mediaTitle: severance.title,
            mediaType: "series",
            posterPath: severance.poster,
            seasonNumber: 2,
            episodeNumber: 1,
            episodeTitle: "Hello, Ms. Cobel",
            createdAt: Date(timeIntervalSince1970: 1_700_000_500)
        )
        let completed = DownloadTask(
            id: "seed-dl-oppenheimer",
            mediaId: oppenheimer.imdbId,
            fileName: "Oppenheimer.2023.2160p.mkv",
            status: .completed,
            progress: 1,
            bytesWritten: 7_900_000_000,
            totalBytes: 7_900_000_000,
            mediaTitle: oppenheimer.title,
            mediaType: "movie",
            posterPath: oppenheimer.poster,
            createdAt: Date(timeIntervalSince1970: 1_699_000_000)
        )
        let failed = DownloadTask(
            id: "seed-dl-spider-verse",
            mediaId: spiderVerse.imdbId,
            fileName: "Spider-Man.Across.The.Spider-Verse.2023.2160p.mkv",
            status: .failed,
            progress: 0.38,
            bytesWritten: 2_400_000_000,
            totalBytes: 6_300_000_000,
            errorMessage: "The connection was interrupted.",
            mediaTitle: spiderVerse.title,
            mediaType: "movie",
            posterPath: spiderVerse.poster,
            createdAt: Date(timeIntervalSince1970: 1_699_500_000)
        )

        return [
            DownloadMediaGroup(
                mediaId: downloading.mediaId,
                mediaTitle: dune.title,
                mediaType: "movie",
                posterPath: dune.poster,
                tasks: [downloading]
            ),
            DownloadMediaGroup(
                mediaId: resolving.mediaId,
                mediaTitle: severance.title,
                mediaType: "series",
                posterPath: severance.poster,
                tasks: [resolving]
            ),
            DownloadMediaGroup(
                mediaId: failed.mediaId,
                mediaTitle: spiderVerse.title,
                mediaType: "movie",
                posterPath: spiderVerse.poster,
                tasks: [failed]
            ),
            DownloadMediaGroup(
                mediaId: completed.mediaId,
                mediaTitle: oppenheimer.title,
                mediaType: "movie",
                posterPath: oppenheimer.poster,
                tasks: [completed]
            ),
        ]
    }
}

#if DEBUG && targetEnvironment(simulator)
/// Controlled transport only; real DownloadManager/URLSession, queue, database and UI.
/// Direct mode retains transport in memory, not a substitute for native Keychain QA.
enum DownloadTransferSimulatorQA {
    static let infoHash = "abcdefabcdefabcdefabcdefabcdefabcdefab12"

    static func stream(from environment: QARuntimeOptions.EnvironmentSnapshot = QARuntimeOptions.environment) -> StreamInfo? {
        guard environment.bool("VPSTUDIO_QA_DOWNLOAD_TRANSFER"),
              environment.bool("VPSTUDIO_QA_FUNCTIONAL_FIXTURE"),
              environment.bool("VPSTUDIO_QA_LOCAL_HTTP_MEDIA"),
              let url = QARuntimeOptions.sampleURLs(from: environment).first,
              url.scheme == "http", url.host == "127.0.0.1", url.port != nil,
              url.path == "/compatibility", url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil,
              let rawBytes = environment.string("VPSTUDIO_QA_DOWNLOAD_SAMPLE_BYTES"),
              let bytes = Int64(rawBytes), bytes > 0, bytes <= 64 * 1_024 * 1_024 else { return nil }
        let direct = environment.bool("VPSTUDIO_QA_DOWNLOAD_TRANSFER_DIRECT")
        var stream = StreamInfo(streamURL: url, quality: .hd720p, codec: .h265, audio: .aac,
                                source: .unknown, hdr: .sdr,
                                fileName: direct ? "QA.Pause.Direct.720p.x265.mkv" : "QA.Pause.Refreshed.720p.x265.mkv",
                                sizeBytes: bytes, debridService: "qa-download-transfer",
                                recoveryContext: direct ? nil : StreamRecoveryContext(infoHash: infoHash, preferredService: .realDebrid))
        stream.isTrustedConfiguredServerURL = true
        return stream
    }

    static func makeManager(database: DatabaseManager) -> DownloadManager? {
        guard let stream = stream() else { return nil }
        return DownloadManager(database: database, streamRefresher: { context in
            guard context.infoHash == infoHash, stream.recoveryContext != nil else { throw URLError(.badURL) }
            return stream
        })
    }
}
#endif
