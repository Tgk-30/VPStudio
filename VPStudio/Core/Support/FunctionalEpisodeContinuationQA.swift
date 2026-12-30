#if DEBUG && targetEnvironment(simulator)
import Foundation

private actor EpisodeContinuationFixtureState {
    static let shared = EpisodeContinuationFixtureState()
    private var attempted = Set<String>()
    func first(_ key: String) -> Bool { attempted.insert(key).inserted }
}

extension FunctionalSimulatorQA {
    fileprivate static func episodeSources(season: Int, episode: Int, scenario: String, cached: Bool) -> [TorrentResult] {
        let variants: [(String, VideoQuality, Int64)] = scenario == "bandwidth"
            ? [("a", .uhd4k, 2), ("b", .hd720p, 6), ("c", .hd720p, 2), ("d", .sd480p, 1)]
            : [("a", .hd1080p, 0)]
        return variants.map { prefix, quality, size in
            TorrentResult(
                infoHash: String(repeating: prefix, count: 32) + String(format: "%04d%04d", season, episode),
                title: String(format: "Controlled S%02dE%02d ", season, episode) + quality.rawValue + (size > 0 ? " \(size) GB" : ""),
                sizeBytes: size > 0 ? size * 1_073_741_824 : 1_000_000,
                seeders: 100, leechers: 0, quality: quality,
                codec: scenario == "pickerNative" || episode.isMultiple(of: 2) ? .h264 : .h265,
                audio: .aac, source: .webDL, hdr: .sdr, indexerName: "Simulator QA", isCached: cached
            )
        }
    }

    fileprivate static func episodeMediaName(season: Int, episode: Int, quality: VideoQuality, scenario: String) -> String {
        String(format: "episode-S%02dE%02d", season, episode)
            + (scenario == "bandwidth" ? ".\(quality.rawValue)" : "")
            + (scenario == "pickerNative" || episode.isMultiple(of: 2) ? ".mp4" : ".x265.mkv")
    }

    @MainActor
    static func episodeSourceSelectionModel(appState: AppState) -> DetailViewModel? {
        guard isEnabled,
              ProcessInfo.processInfo.environment["VPSTUDIO_QA_PLAYER_EPISODE_FIXTURE"] == "1" else { return nil }
        let backend = EpisodeSourceSelectionFixture()
        return DetailViewModel(appState: appState,
            metadataConfigurationProviderFactory: { _ in FunctionalQAMetadataProvider() },
            indexerManager: backend, debridManager: backend, yawfStreamProvider: backend)
    }

    @MainActor
    static func detailEpisodeWorkspaceModel(appState: AppState) -> DetailViewModel? {
        let scenario = ProcessInfo.processInfo.environment["VPSTUDIO_QA_PLAYER_EPISODE_SCENARIO"]
        guard scenario == "detailInstantReady" || scenario == "detailInstantUnavailable" else { return nil }
        return episodeSourceSelectionModel(appState: appState)
    }

    static let verifiesFeaturedReadyFallback: Bool = {
        let environment = ProcessInfo.processInfo.environment
        let scenario = environment["VPSTUDIO_QA_PLAYER_EPISODE_SCENARIO"]
        return featuredContinuationMode == "next"
            && environment["VPSTUDIO_QA_PLAYER_EPISODE_FIXTURE"] == "1"
            && environment["VPSTUDIO_QA_LOCAL_HTTP_MEDIA"] == "1"
            && (scenario == "detailInstantReady" || scenario == "detailInstantUnavailable")
    }()

    static let verifiesFeaturedCancellation = verifiesFeaturedReadyFallback
        && ProcessInfo.processInfo.environment["VPSTUDIO_QA_PLAYER_EPISODE_SCENARIO"] == "detailInstantReady"
        && ProcessInfo.processInfo.environment["VPSTUDIO_QA_FEATURED_CANCEL_OPEN"] == "1"

    static let verifiesDetailSourceScopes: Bool = {
        let env = ProcessInfo.processInfo.environment
        let scenario = env["VPSTUDIO_QA_PLAYER_EPISODE_SCENARIO"]
        return isEnabled && Bundle.main.bundleIdentifier?.hasPrefix("com.tgk30.VPStudio.QuietExploreQA.") == true
            && env["VPSTUDIO_QA_DETAIL_SOURCE_SCOPES"] == "1"
            && env["VPSTUDIO_QA_PLAYER_EPISODE_FIXTURE"] == "1" && env["VPSTUDIO_QA_LOCAL_HTTP_MEDIA"] == "1"
            && (scenario == "detailInstantReady" || scenario == "detailInstantUnavailable")
    }()

    static let verifiesDetailPickerRouteChanges: Bool = {
        let env = ProcessInfo.processInfo.environment
        return isEnabled && Bundle.main.bundleIdentifier?.hasPrefix("com.tgk30.VPStudio.QuietExploreQA.") == true
            && env["VPSTUDIO_QA_DETAIL_PICKER_ROUTE_CHANGES"] == "1"
            && env["VPSTUDIO_QA_PLAYER_EPISODE_FIXTURE"] == "1"
            && env["VPSTUDIO_QA_PLAYER_EPISODE_SCENARIO"] == "detailInstantReady"
    }()

    static let verifiesDetailPickerEngineShortcut = verifiesDetailPickerRouteChanges
        && ProcessInfo.processInfo.environment["VPSTUDIO_QA_DETAIL_ENGINE_SHORTCUT"] == "1"

    static func hasDetailEngineShortcutMarker(_ marker: String) -> Bool {
        let path = URL.documentsDirectory.appending(path: "QA", directoryHint: .isDirectory)
            .appendingPathComponent("shortcut-" + marker)
        return FileManager.default.fileExists(atPath: path.path)
    }

    static let verifiesEpisodeSourceCancellation: Bool = {
        let env = ProcessInfo.processInfo.environment
        return isEnabled && Bundle.main.bundleIdentifier?.hasPrefix("com.tgk30.VPStudio.QuietExploreQA.") == true
            && env["VPSTUDIO_QA_PLAYER_EPISODE_SOURCE_CANCEL"] == "1"
            && env["VPSTUDIO_QA_PLAYER_EPISODE_FIXTURE"] == "1"
            && env["VPSTUDIO_QA_PLAYER_EPISODE_SCENARIO"] == "pickerNative"
            && env["VPSTUDIO_QA_PLAYER_EPISODE_PICKER_ACTION"] == "sources"
    }()

    static let verifiesEpisodeSourceAdmission: Bool = {
        let env = ProcessInfo.processInfo.environment
        return isEnabled && Bundle.main.bundleIdentifier?.hasPrefix("com.tgk30.VPStudio.QuietExploreQA.") == true
            && env["VPSTUDIO_QA_PLAYER_EPISODE_FIXTURE"] == "1"
            && env["VPSTUDIO_QA_PLAYER_EPISODE_SCENARIO"] == "pickerAdmission"
            && env["VPSTUDIO_QA_PLAYER_EPISODE_PICKER_ACTION"] == "sources"
    }()

    static func episodeContinuation() -> PlayerEpisodeContinuation? {
        guard isEnabled,
              ProcessInfo.processInfo.environment["VPSTUDIO_QA_PLAYER_EPISODE_FIXTURE"] == "1" else { return nil }
        let scenario = ProcessInfo.processInfo.environment["VPSTUDIO_QA_PLAYER_EPISODE_SCENARIO"] ?? "chain"
        return PlayerEpisodeContinuation(
            search: { episode in
                PlaybackTrace.emit("QA episode fixture search season=\(episode.seasonNumber) episode=\(episode.episodeNumber)")
                if scenario == "delayed" { try await Task.sleep(for: .seconds(20)) }
                return episodeSources(season: episode.seasonNumber, episode: episode.episodeNumber,
                                      scenario: scenario, cached: scenario != "sourceChoice")
            },
            checkCache: { _ in [:] },
            resolveSource: { source, episode in
                let key = "\(episode.seasonNumber)-\(episode.episodeNumber)"
                if scenario == "retryOnce", await EpisodeContinuationFixtureState.shared.first(key) {
                    throw URLError(.cannotConnectToHost)
                }
                let name = episodeMediaName(season: episode.seasonNumber, episode: episode.episodeNumber,
                                            quality: source.quality, scenario: scenario)
                let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("QA", isDirectory: true).appendingPathComponent(name)
                PlaybackTrace.emit("QA episode fixture resolve season=\(episode.seasonNumber) episode=\(episode.episodeNumber) quality=\(source.quality.rawValue) hash=\(source.infoHash)")
                if ProcessInfo.processInfo.environment["VPSTUDIO_QA_LOCAL_HTTP_MEDIA"] == "1",
                   let raw = ProcessInfo.processInfo.environment["VPSTUDIO_QA_FOLLOWING_EPISODE_MEDIA"],
                   let url = URL(string: raw), url.scheme == "http", url.host == "127.0.0.1",
                   url.port != nil, url.path == "/native", url.user == nil, url.password == nil,
                   url.query == nil, url.fragment == nil {
                    return localHTTPPlaybackFixture(StreamInfo(streamURL: url, quality: source.quality,
                        codec: .h264, audio: .aac, source: source.source, hdr: .sdr,
                        fileName: String(format: "episode-S%02dE%02d.h264.mp4", episode.seasonNumber, episode.episodeNumber),
                        sizeBytes: nil, debridService: "Simulator QA"))
                }
                return StreamInfo(streamURL: file, quality: source.quality, codec: source.codec, audio: source.audio,
                    source: source.source, hdr: source.hdr, fileName: name, sizeBytes: source.sizeBytes,
                    debridService: "Simulator QA", recoveryContext: StreamRecoveryContext(
                        infoHash: source.infoHash, seasonNumber: episode.seasonNumber, episodeNumber: episode.episodeNumber
                    ))
            }
        )
    }

    static func controlPlayingEpisodeSuccessorLookup(_ coordinate: EpisodePlaybackCoordinate) async throws {
        guard isEnabled, ProcessInfo.processInfo.environment["VPSTUDIO_QA_PLAYER_EPISODE_FIXTURE"] == "1",
              let scenario = ProcessInfo.processInfo.environment["VPSTUDIO_QA_PLAYING_EPISODE_CATALOG"] else { return }
        PlaybackTrace.emit("QA following episode catalog season=\(coordinate.season) episode=\(coordinate.episode) mode=\(scenario)")
        if scenario == "delay" { try await Task.sleep(for: .seconds(12)) }
        if scenario == "fail" { throw URLError(.cannotConnectToHost) }
        if scenario == "failOnce",
           await EpisodeContinuationFixtureState.shared.first("catalog-\(coordinate.season)-\(coordinate.episode)") {
            throw URLError(.cannotConnectToHost)
        }
    }
}

private struct EpisodeSourceSelectionFixture: DetailIndexerManaging, DetailDebridManaging, DetailYAWFStreamProviding {
    private func admissionSources(season: Int, episode: Int) -> [TorrentResult] {
        let variants = FunctionalSimulatorQA.episodeSources(season: season, episode: episode,
                                                            scenario: "bandwidth", cached: true)
        return zip(variants.prefix(2), ["First edition", "Alternate edition"]).map { result, label in
            var row = result
            row.title = label
            row.codec = .h264
            row.cachedOnService = DebridServiceType.realDebrid.rawValue
            return row
        }
    }

    private func instantSources(season: Int, episode: Int, ready: Bool) -> [TorrentResult] {
        let variants = FunctionalSimulatorQA.episodeSources(season: season, episode: episode,
                                                            scenario: "bandwidth", cached: false)
        guard variants.count >= 3 else { return [] }
        var rows = [variants[0]]
        if FunctionalSimulatorQA.verifiesDetailSourceScopes {
            var requiresTransfer = variants[2]
            requiresTransfer.cacheAvailability = .notCached
            rows.append(requiresTransfer)
        }
        guard ready else { return rows }
        var confirmed = variants[1]
        confirmed.isCached = true
        return rows + [confirmed]
    }

    func initialize() async throws {}

    func search(imdbId: String, type: MediaType, season: Int?, episode: Int?) async throws -> [TorrentResult] {
        guard type == .series, let season, let episode else { return [] }
        PlaybackTrace.emit("QA manual episode sources search season=\(season) episode=\(episode)")
        let scenario = ProcessInfo.processInfo.environment["VPSTUDIO_QA_PLAYER_EPISODE_SCENARIO"] ?? "chain"
        if FunctionalSimulatorQA.verifiesDetailPickerRouteChanges {
            let variants = FunctionalSimulatorQA.episodeSources(season: season, episode: episode, scenario: "bandwidth", cached: false)
            var directOnly = variants[0]
            directOnly.title = "Legacy AVI"
            directOnly.codec = .unknown
            directOnly.directStreamURL = "https://media.example.com/legacy.avi"
            var native = variants[1]
            native.title = "Native MP4"
            native.codec = .h264
            native.directStreamURL = "https://media.example.com/native.mp4"
            return [directOnly, native]
        }
        if FunctionalSimulatorQA.verifiesEpisodeSourceCancellation {
            return FunctionalSimulatorQA.episodeSources(season: season, episode: episode, scenario: scenario, cached: true)
        }
        if FunctionalSimulatorQA.verifiesEpisodeSourceAdmission {
            return admissionSources(season: season, episode: episode)
        }
        if scenario == "detailInstantReady" || scenario == "detailInstantUnavailable" {
            return instantSources(season: season, episode: episode, ready: scenario == "detailInstantReady")
        }
        return FunctionalSimulatorQA.episodeSources(season: season, episode: episode, scenario: scenario, cached: false)
    }

    func searchByQuery(query: String, type: MediaType) async throws -> [TorrentResult] { [] }
    func checkCacheAcrossServices(hashes: [String]) async throws -> [String: (CacheStatus, DebridServiceType)] { [:] }

    func resolveInstantStream(hash: String, preferredService: DebridServiceType?, magnetURI: String?,
                              seasonNumber: Int?, episodeNumber: Int?) async throws -> StreamInfo {
        if FunctionalSimulatorQA.verifiesDetailPickerRouteChanges {
            PlaybackTrace.emit("QA picker route unexpected ready resolve")
            throw PlayerEpisodeContinuationError.invalidSource
        }
        if FunctionalSimulatorQA.verifiesEpisodeSourceAdmission {
            guard let season = seasonNumber, let episode = episodeNumber,
                  let selected = admissionSources(season: season, episode: episode).first(where: { $0.infoHash == hash })
            else { throw PlayerEpisodeContinuationError.invalidSource }
            let isFirst = selected.title == "First edition"
            let name = String(format: "episode-S%02dE%02d", season, episode) + (isFirst ? ".avi" : ".mp4")
            let file = URL.documentsDirectory.appending(path: "QA", directoryHint: .isDirectory).appending(path: name)
            guard FileManager.default.fileExists(atPath: file.path) else { throw PlayerEpisodeContinuationError.invalidSource }
            PlaybackTrace.emit("QA manual episode source delivered episode=\(episode) container=\(file.pathExtension)")
            return StreamInfo(streamURL: file, quality: selected.quality, codec: .h264, audio: .unknown,
                source: .webDL, hdr: .sdr, fileName: name, sizeBytes: nil, debridService: DebridServiceType.realDebrid.rawValue)
        }
        if FunctionalSimulatorQA.verifiesEpisodeSourceCancellation {
            guard let season = seasonNumber, let episode = episodeNumber,
                  FunctionalSimulatorQA.episodeSources(season: season, episode: episode, scenario: "pickerNative", cached: true)
                    .contains(where: { $0.infoHash == hash }) else { throw PlayerEpisodeContinuationError.invalidSource }
            let name = FunctionalSimulatorQA.episodeMediaName(season: season, episode: episode, quality: .hd1080p, scenario: "pickerNative")
            let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("QA", isDirectory: true).appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: file.path) else { throw PlayerEpisodeContinuationError.invalidSource }
            if await EpisodeContinuationFixtureState.shared.first("episode-source-cancel") {
                PlaybackTrace.emit("QA in-player source link held season=\(season) episode=\(episode)")
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    DispatchQueue.global().asyncAfter(deadline: .now() + 6) { continuation.resume() }
                }
                PlaybackTrace.emit("QA in-player source link returned cancelled=\(Task.isCancelled)")
            } else {
                PlaybackTrace.emit("QA in-player source link retried season=\(season) episode=\(episode)")
            }
            return StreamInfo(streamURL: file, quality: .hd1080p, codec: .h264, audio: .aac, source: .webDL,
                              hdr: .sdr, fileName: name, sizeBytes: nil, debridService: "Simulator QA")
        }
        if FunctionalSimulatorQA.verifiesFeaturedReadyFallback || FunctionalSimulatorQA.verifiesDetailSourceScopes {
            let scenario = ProcessInfo.processInfo.environment["VPSTUDIO_QA_PLAYER_EPISODE_SCENARIO"]
            guard let season = seasonNumber, let episode = episodeNumber,
                  let source = instantSources(season: season, episode: episode, ready: scenario == "detailInstantReady")
                    .first(where: { $0.infoHash == hash && $0.isCached }) else {
                PlaybackTrace.emit("QA Featured fallback unexpected unconfirmed ready resolve")
                throw PlayerEpisodeContinuationError.invalidSource
            }
            PlaybackTrace.emit("QA Featured fallback ready resolve season=\(season) episode=\(episode) quality=\(source.quality.rawValue)")
            if FunctionalSimulatorQA.verifiesDetailSourceScopes {
                PlaybackTrace.emit("QA source scopes ready-only resolve season=\(season) episode=\(episode)")
            }
            if FunctionalSimulatorQA.verifiesFeaturedCancellation,
               await EpisodeContinuationFixtureState.shared.first("featured-cancel-ready") {
                PlaybackTrace.emit("QA Featured opening link held")
                // Deliberately ignore cancellation once to prove a late link
                // can't reopen the player after Cancel.
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    DispatchQueue.global().asyncAfter(deadline: .now() + 3.6) { continuation.resume() }
                }
                PlaybackTrace.emit("QA Featured opening link returned cancelled=\(Task.isCancelled)")
            }
            return try instantFixtureStream(for: source)
        }
        return try await resolveStream(hash: hash, preferredService: preferredService, magnetURI: magnetURI,
            seasonNumber: seasonNumber, episodeNumber: episodeNumber)
    }

    func resolveStream(hash: String, preferredService: DebridServiceType?, magnetURI: String?,
                       seasonNumber: Int?, episodeNumber: Int?) async throws -> StreamInfo {
        if FunctionalSimulatorQA.verifiesDetailPickerRouteChanges {
            PlaybackTrace.emit("QA picker route unexpected transfer resolve")
            throw PlayerEpisodeContinuationError.invalidSource
        }
        if FunctionalSimulatorQA.verifiesEpisodeSourceCancellation || FunctionalSimulatorQA.verifiesEpisodeSourceAdmission {
            PlaybackTrace.emit("QA in-player source unexpected transfer resolve")
            throw PlayerEpisodeContinuationError.invalidSource
        }
        if FunctionalSimulatorQA.verifiesFeaturedReadyFallback || FunctionalSimulatorQA.verifiesDetailSourceScopes {
            PlaybackTrace.emit("QA Featured fallback unexpected transfer resolve")
            throw PlayerEpisodeContinuationError.invalidSource
        }
        let scenario = ProcessInfo.processInfo.environment["VPSTUDIO_QA_PLAYER_EPISODE_SCENARIO"] ?? "chain"
        if scenario == "detailInstantReady" || scenario == "detailInstantUnavailable" {
            guard let season = seasonNumber, let episode = episodeNumber,
                  let source = instantSources(season: season, episode: episode, ready: scenario == "detailInstantReady")
                    .first(where: { $0.infoHash == hash }) else { throw PlayerEpisodeContinuationError.invalidSource }
            PlaybackTrace.emit("QA detail instant source resolve season=\(season) episode=\(episode) confirmed=\(source.isCached)")
            return try instantFixtureStream(for: source)
        }
        guard let season = seasonNumber, let episode = episodeNumber,
              let selected = FunctionalSimulatorQA.episodeSources(season: season, episode: episode, scenario: scenario, cached: false)
                .first(where: { $0.infoHash == hash }) else {
            throw PlayerEpisodeContinuationError.invalidSource
        }
        let native = episode.isMultiple(of: 2)
        let name = FunctionalSimulatorQA.episodeMediaName(season: season, episode: episode, quality: selected.quality, scenario: scenario)
        let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("QA", isDirectory: true).appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: file.path) else { throw PlayerEpisodeContinuationError.invalidSource }
        PlaybackTrace.emit("QA manual episode source resolved season=\(season) episode=\(episode) quality=\(selected.quality.rawValue) hash=\(hash)")
        return StreamInfo(streamURL: file, quality: selected.quality, codec: native ? .h264 : .h265,
                          audio: .aac, source: .webDL, hdr: .sdr, fileName: name, sizeBytes: selected.sizeBytes,
                          debridService: "Simulator QA")
    }

    private func instantFixtureStream(for source: TorrentResult) throws -> StreamInfo {
        guard let url = QARuntimeOptions.sampleURLs.first else { throw PlayerEpisodeContinuationError.invalidSource }
        let stream = StreamInfo(streamURL: url, quality: source.quality, codec: .h264, audio: .aac,
                                source: .webDL, hdr: .sdr, fileName: "QA-instant.h264.mp4", sizeBytes: source.sizeBytes,
                                debridService: "Simulator QA")
        return FunctionalSimulatorQA.localHTTPPlaybackFixture(stream)
    }

    func search(imdbID: String, type: MediaType, season: Int?, episode: Int?, title: String?, year: Int?) async throws -> [TorrentResult] {
        throw YAWFStreamError.notEnabled
    }
    func resolveStream(infoHash: String, preferredService: DebridServiceType?, mediaID: String?, mediaType: MediaType?,
                       seasonNumber: Int?, episodeNumber: Int?) async throws -> StreamInfo {
        throw YAWFStreamError.notEnabled
    }
}
#endif
