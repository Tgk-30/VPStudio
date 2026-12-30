import Foundation
import Testing
@testable import VPStudio

@Suite("Instant Streams Only")
struct InstantStreamsOnlyTests {
    private var limits: SourceFilterOptions {
        var options = SourceFilterOptions.default
        options.instantStreamsOnly = true
        return options
    }

    @Test(arguments: SourceFilterPreset.allCases)
    func strictAvailabilityIsIndependentOfPresetAndDataSaver(_ preset: SourceFilterPreset) {
        var options = preset.defaultOptions
        #expect(!options.instantStreamsOnly)
        options.instantStreamsOnly = true
        options.dataSaverEnabled = true
        let restored = SourceFilterOptions.fromStorage(options.storageValues)
        #expect(restored == options)
        #expect(restored.activeDescriptions.first == "Instant Streams Only")
        #expect(!restored.activeDescriptions.contains("Hide confirmed downloads"))
        var legacy = options.storageValues
        legacy.removeValue(forKey: SettingsKeys.sourceFilterInstantOnly)
        #expect(!SourceFilterOptions.fromStorage(legacy).instantStreamsOnly)
    }

    @Test func reopeningSettingsKeepsTheLimitAndThePreviousOrderingChoice() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("settings.sqlite").path
        var expected = SourceFilterPreset.custom.defaultOptions
        expected.hideConfirmedDownloads = true
        expected.instantStreamsOnly = true
        expected.maximumSizeGB = 3.5
        do {
            let database = try DatabaseManager(path: path)
            try await database.migrate()
            let settings = SettingsManager(database: database, secretStore: TestSecretStore())
            try await settings.setBool(key: SettingsKeys.preferCachedStreams, value: false)
            try await settings.saveSourceFilterOptions(expected)
        }
        let reopened = try DatabaseManager(path: path)
        let settings = SettingsManager(database: reopened, secretStore: TestSecretStore())
        let saved = try await PlayerSettingsPolicy.loadConfirmedSettings(from: settings,
            runtimeDiagnosticsFallback: false, navigationFallback: .bottomTabBar)
        #expect(saved.settings.sourceFilterOptions == expected)
        #expect(!saved.settings.preferCached)
        let uncertain = Fixtures.torrent(hash: "unchecked", title: "Unknown")
        #expect(!SourceFilterPolicy.shouldKeep(uncertain, options: saved.settings.sourceFilterOptions))
        expected.instantStreamsOnly = false
        try await settings.saveSourceFilterOptions(expected)
        let prefs = try await PlayerSourcePreferences.load(settings: settings)
        #expect(!prefs.preferCached && prefs.filters == expected)
        #expect(SourceFilterPolicy.shouldKeep(uncertain, options: prefs.filters))
    }

    @Test func onlyAdmittedDirectOrCachedRowsSurviveButLocalChecksStillHaveCandidates() {
        let pending = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Pending")
        var transfer = Fixtures.torrent(hash: String(repeating: "b", count: 40), title: "Transfer")
        transfer.cacheAvailability = .notCached
        var direct = Fixtures.torrent(hash: String(repeating: "c", count: 40), title: "Direct")
        direct.directStreamURL = "https://8.8.8.8/film.mp4"
        var resolver = Fixtures.torrent(hash: String(repeating: "d", count: 40), title: "Resolver")
        resolver.directStreamURL = "https://torrentio.strem.fun/resolve/fixture"
        var server = Fixtures.torrent(hash: pending.infoHash, title: "Server")
        server.resolutionAuthority = .yawfStream
        var hit = Fixtures.torrent(hash: String(repeating: "e", count: 40), title: "Hit", cached: true)
        hit.resolutionAuthority = .yawfStream
        hit.cachedOnService = DebridServiceType.torBox.rawValue
        let rows = [pending, transfer, direct, resolver, server, hit]
        #expect(resolver.prefersDebridResolutionOverDirectURL)
        #expect(SourceFilterPolicy.filtered(rows, options: limits).map(\.title) == ["Direct", "Hit"])
        let prefs = PlayerSourcePreferences(filters: limits, preferCached: false)
        #expect(prefs.rankedForDiscovery(rows).map(\.title).sorted() == ["Direct", "Hit", "Pending", "Resolver"])
        #expect(prefs.rankedForAutomaticPlayback(rows).map(\.title).sorted() == ["Direct", "Hit"])
        var queue = DetailSourceDiscoveryBuffer()
        queue.receive(rows, filters: limits)
        #expect(queue.nextCacheBatch(limit: 10) == [pending.infoHash, resolver.infoHash])
        queue.applyCache([pending.infoHash: (.cached(fileId: nil, fileName: nil, fileSize: nil), .torBox)])
        #expect(queue.readyRows.map(\.title) == ["Pending", "Direct", "Hit"])
        let catalog = queue.finishSearch(with: rows, filters: limits)
        #expect(SourceFilterPolicy.filtered(catalog, options: limits) == [catalog[0], direct, hit])
        #expect(queue.nextCacheBatch(limit: 10).isEmpty)
    }

    @Test @MainActor func aLateConfirmationDoesNotMoveTheVisiblePlayTargetWhenOrderingWasOff() throws {
        let firstRanked = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Film 4K", quality: .uhd4k)
        let available = Fixtures.torrent(hash: String(repeating: "b", count: 40), title: "Film HD", cached: true)
        let picker = TorrentSearchState()
        picker.setPrioritizesInstantPlayback(false)
        picker.setSourceFilterOptions(limits)
        picker.beginPickerPresentation()
        picker.setSearchResults([firstRanked, available], initialBatchSize: 2)
        try #require(picker.detailPickerRows == [available])
        picker.updateCacheStatus([firstRanked.infoHash: (.cached(fileId: nil, fileName: nil, fileSize: nil), .torBox)])
        #expect(picker.detailPickerRows.map(\.infoHash) == [available.infoHash, firstRanked.infoHash])
        #expect(picker.allResultsSnapshot.map(\.infoHash) == [firstRanked.infoHash, available.infoHash])
    }

    @Test @MainActor func allVersionsCanExplainFormatRestrictionsButCannotBypassTheLimit() {
        let picker = TorrentSearchState()
        picker.setSourceFilterOptions(limits)
        picker.beginPickerPresentation()
        var incompatible = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Film", codec: .unknown)
        incompatible.directStreamURL = "https://8.8.8.8/legacy.avi"
        let unchecked = Fixtures.torrent(hash: String(repeating: "b", count: 40), title: "More")
        picker.setSearchResults([incompatible, unchecked], initialBatchSize: 2)
        picker.setPickerPlaybackRoute(.init(mode: .apple, allowsExternalPlayback: false), context: .recovery)
        #expect(picker.offersVersionScopeChoice && picker.matchingBlockedReadyCount == 1)
        #expect(picker.results.isEmpty)
        picker.setPickerScope(readyOnly: false)
        #expect(picker.results == [incompatible])
        #expect(picker.currentReadySelection(matching: incompatible) == nil)
        picker.setPickerPlaybackRoute(.init(mode: .ksPlayerDirect, allowsExternalPlayback: false), context: .recovery)
        #expect(picker.offersVersionScopeChoice && picker.hasOtherVersions && picker.results == [incompatible])
        #expect(!picker.includesOtherVersions)
    }

    @Test @MainActor func hiddenChecksRespectReleaseAndFormatUntilAHitIsConfirmedOrWithdrawn() throws {
        let match = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Film Extended")
        let other = Fixtures.torrent(hash: String(repeating: "b", count: 40), title: "Film Cinema")
        let low = Fixtures.torrent(hash: String(repeating: "c", count: 40), title: "Film Extended", quality: .hd720p)
        let cam = Fixtures.torrent(hash: String(repeating: "d", count: 40), title: "Film Extended", source: .cam)
        let all = [other, low, cam, match]
        let picker = TorrentSearchState()
        picker.setSourceFilterOptions(limits)
        picker.setSearchResults(all, initialBatchSize: 1)
        picker.setReleaseSearchText("extended")
        picker.setPickerFilters(.init(instantOnly: true, quality: .hd1080p))
        let keys = Set(all.map(\.infoHash))
        #expect(picker.offersVersionScopeChoice && picker.hasOtherVersions && picker.hasRetainedResults)
        #expect(!picker.includesOtherVersions)
        #expect(picker.allResultsSnapshot.isEmpty && picker.filteredResultCount == 4)
        #expect(picker.cacheCheckCandidates == [other, low, match])
        #expect(picker.retryableCacheKeys(in: keys) == [match.infoHash])
        #expect(picker.pickerReadiness(pendingCacheKeys: keys, unconfirmedCount: 0) == .checking)
        #expect(picker.pickerReadiness(pendingCacheKeys: keys.subtracting([match.infoHash]), unconfirmedCount: 0) == .none)
        picker.setPickerScope(readyOnly: false)
        #expect(picker.results.isEmpty)
        picker.updateCacheStatus([match.infoHash: (.cached(fileId: nil, fileName: nil, fileSize: nil), .torBox)])
        let promoted = try #require(picker.results.first)
        #expect(promoted.infoHash == match.infoHash && promoted.isCached)
        #expect(picker.pickerReadiness(pendingCacheKeys: keys, unconfirmedCount: 0) == .ready(1, checking: false))
        #expect(picker.retryableCacheKeys(in: keys).isEmpty)
        let stale = try #require(PlaybackSourceReadyClaim(promoted))
        picker.withdrawReadyClaim(stale)
        #expect(picker.results.isEmpty && picker.filteredResultCount == 4)
        #expect(picker.retryableCacheKeys(in: keys) == [match.infoHash])
        picker.setSourceFilterOptions(.default)
        #expect(picker.results.map(\.title) == ["Film Extended"])
        #expect(picker.releaseSearchText == "extended" && picker.pickerFilters.quality == .hd1080p)
    }
}
