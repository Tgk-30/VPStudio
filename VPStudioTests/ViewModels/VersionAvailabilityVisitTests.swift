import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@MainActor @Suite("Version availability for one search")
struct VersionAvailabilityVisitTests {
    private var limits: SourceFilterOptions {
        var options = SourceFilterPreset.custom.defaultOptions
        options.instantStreamsOnly = true
        options.hideConfirmedDownloads = false
        options.hideCamSources = true
        options.minimumSeeders = 2
        options.maximumQuality = .hd1080p
        options.maximumSizeGB = 2
        return options
    }

    private var unknown: TorrentResult {
        Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Film.Extended.1080p")
    }

    private var transfer: TorrentResult {
        var release = Fixtures.torrent(hash: String(repeating: "b", count: 40), title: "Film.Theatrical.1080p")
        release.cacheAvailability = .notCached
        return release
    }

    private func picker(_ rows: [TorrentResult], batch: Int = 10) -> TorrentSearchState {
        let list = TorrentSearchState()
        list.beginPickerPresentation()
        list.setSourceFilterOptions(limits)
        list.setSearchResults(rows, initialBatchSize: batch)
        list.markCompletedSearch(episodeId: nil, contextKey: "film")
        return list
    }

    @Test func temporaryListKeepsAllOtherLimitsAndDoesNotPublishTransferCandidates() {
        let cached = Fixtures.torrent(hash: "c", title: "Film HD", cached: true)
        var direct = Fixtures.torrent(hash: "d", title: "Film Direct")
        direct.directStreamURL = "https://8.8.8.8/film.mp4"
        let excluded = [
            Fixtures.torrent(hash: "e", title: "CAM", source: .cam),
            Fixtures.torrent(hash: "f", title: "Large", sizeBytes: 3_221_225_472),
            Fixtures.torrent(hash: "1", title: "4K", quality: .uhd4k),
            Fixtures.torrent(hash: "2", title: "No peers", seeders: 0)
        ]
        let list = picker([unknown, cached, transfer, direct] + excluded)
        let automatic = list.allResultsSnapshot
        let checks = list.cacheCheckCandidates
        #expect(Set(automatic.map(\.title)) == [cached.title, direct.title])
        #expect(list.hasOtherVersions && list.offersVersionScopeChoice)
        let owner = UUID()
        list.chooseVersionScope(readyOnly: false, owner: owner)
        #expect(Set(list.detailPickerRows.map(\.title)) == [unknown.title, transfer.title, cached.title, direct.title])
        #expect(list.pickerSummary.instant == 2 && list.pickerSummary.total == 4)
        #expect(list.sourceFilterOptions == limits && list.filteredResultCount == excluded.count)
        #expect(list.allResultsSnapshot == automatic && list.cacheCheckCandidates == checks)
        #expect(list.manualChoice(for: cached) == nil)
        for row in excluded { #expect(list.manualChoice(for: row) == nil) }
        list.chooseVersionScope(readyOnly: true, owner: owner)
        #expect(!list.includesOtherVersions && list.results == automatic)
        let blocked = picker(excluded)
        #expect(!blocked.offersVersionScopeChoice)
        blocked.chooseVersionScope(readyOnly: false, owner: owner)
        #expect(blocked.results.isEmpty && !blocked.includesOtherVersions)
        var noDownloads = limits
        noDownloads.hideConfirmedDownloads = true
        list.setSourceFilterOptions(noDownloads)
        list.chooseVersionScope(readyOnly: false, owner: owner)
        #expect(list.results.contains(unknown) && !list.results.contains(transfer))
    }

    @Test func onlyTheExactVisibleManualChoiceCanUseTheException() throws {
        let list = picker([unknown, transfer])
        let owner = UUID()
        list.chooseVersionScope(readyOnly: false, owner: owner)
        let choice = try #require(list.manualChoice(for: unknown))
        #expect(list.admitsRelease(unknown, limits: limits, choice: choice))
        #expect(!list.admitsRelease(unknown, limits: limits, choice: nil))
        #expect(!list.admitsRelease(transfer, limits: limits, choice: choice))
        var replacement = unknown
        replacement.sizeBytes += 10
        #expect(unknown.id == replacement.id)
        #expect(!list.admitsRelease(replacement, limits: limits, choice: choice))
        list.setReleaseSearchText("Theatrical")
        #expect(list.results == [transfer] && list.manualChoice(for: unknown) == nil)
        #expect(!list.admitsRelease(unknown, limits: limits, choice: choice))
        list.setReleaseSearchText("")
        list.endVersionVisit(owner: UUID())
        #expect(list.includesOtherVersions)
        list.endVersionVisit(owner: owner)
        #expect(list.results.isEmpty && list.pickerFilters.instantOnly)
        list.chooseVersionScope(readyOnly: false, owner: UUID())
        #expect(!list.admitsRelease(unknown, limits: limits, choice: choice))
    }

    @Test func restorationKeepsRefinementsButNotTemporaryListPositionOrAccess() throws {
        let rows = [unknown, transfer, Fixtures.torrent(hash: "f", title: "Film Archive")]
        let list = picker(rows, batch: 1)
        var saved: DetailVersionPosition?
        list.onVersionEdit = { saved = $0 }
        list.chooseVersionScope(readyOnly: false, owner: UUID())
        list.setReleaseSearchText("Film")
        let first = try #require(list.detailPickerRows.first)
        #expect(list.manualChoice(for: rows[2]) == nil)
        #expect(list.revealMoreResults(batchSize: 2))
        list.toggleVersionDetails(for: first.id)
        list.rememberVersionRow(first.id)
        let position = try #require(saved)
        #expect(position.name == "Film" && position.filters.instantOnly)
        #expect(position.depth == 1 && position.anchor == nil && position.openDetails.isEmpty)
        list.restoreVersionPosition(position)
        #expect(list.results.isEmpty && !list.includesOtherVersions && list.pickerSummary.total == 0)
        #expect(list.releaseSearchText == "Film")
    }

    @Test func newSearchEpisodeAndSettingsRetireTheTemporaryChoice() throws {
        let list = picker([unknown])
        let owner = UUID()
        for change in 0..<4 {
            list.chooseVersionScope(readyOnly: false, owner: owner)
            let choice = try #require(list.manualChoice(for: unknown))
            switch change {
            case 0: list.resetVersionPage()
            case 1: list.setSearchResults([unknown], initialBatchSize: 1)
            case 2:
                var options = limits
                options.minimumSeeders = 3
                list.setSourceFilterOptions(options)
            default: list.invalidateForEpisodeChange()
            }
            #expect(!list.includesOtherVersions && list.results.isEmpty)
            #expect(!list.admitsRelease(unknown, limits: list.sourceFilterOptions, choice: choice))
        }
    }

    @Test func onlyAnAllUnverifiedLocalSetOpensWithoutAnExplicitChoice() {
        let keys = Set([unknown.infoHash, transfer.infoHash])
        var remote = transfer
        remote.cacheAvailability = .unknown
        remote.resolutionAuthority = .yawfStream
        var unassessed = transfer
        unassessed.cacheAvailability = .unknown
        for other in [transfer, remote, Fixtures.torrent(hash: "f", title: "Ready", cached: true)] {
            let list = picker([unknown, other])
            list.revealFailedChecks(keys, owner: UUID())
            #expect(!list.includesOtherVersions)
        }
        let list = picker([unknown, unassessed])
        list.revealFailedChecks([unknown.infoHash], owner: UUID())
        #expect(!list.includesOtherVersions)
        list.revealFailedChecks(keys, owner: UUID())
        #expect(list.showingFailedChecks && list.results.count == 2)
        #expect(list.pickerSummary.instant == 0 && list.allResultsSnapshot.isEmpty)
        list.updateCacheStatus([unknown.infoHash: (.notCached, .torBox)])
        #expect(!list.includesOtherVersions && list.results.isEmpty)
    }

    @Test func explicitReadyChoiceSurvivesAnotherOutageButDoesNotLeakIntoANewSearch() {
        let list = picker([unknown])
        let owner = UUID()
        let keys = Set([unknown.infoHash])
        list.revealFailedChecks(keys, owner: owner)
        #expect(list.showingFailedChecks)
        list.chooseVersionScope(readyOnly: true, owner: owner)
        list.endVersionVisit(owner: owner)
        list.revealFailedChecks(keys, owner: UUID())
        #expect(!list.includesOtherVersions && list.pickerFilters.instantOnly)
        list.setSearchResults([unknown], initialBatchSize: 10)
        list.markCompletedSearch(episodeId: nil, contextKey: "next")
        list.revealFailedChecks(keys, owner: UUID())
        #expect(list.showingFailedChecks && list.results == [unknown])
        #expect(list.allResultsSnapshot.isEmpty)
    }

    @Test func failedMetadataCheckCanRecoverWithoutAnotherSearchOrChangingSettings() async throws {
        let db = try DatabaseManager(inMemoryNamed: "version-visit-\(UUID())")
        try await db.migrate()
        let keys = TestSecretStore()
        let settings = SettingsManager(database: db, secretStore: keys)
        try await settings.saveSourceFilterOptions(limits)
        let initial = try await settings.sourceFilterOptions()
        try #require(initial == limits)
        let app = AppState(database: db, secretStore: keys, settingsManager: settings)
        let services = AvailabilityFixture(row: unknown)
        let downloads = StubDownloadManager()
        let model = DetailViewModel(appState: app, indexerManager: services, debridManager: services,
                                    yawfStreamProvider: services, downloadManager: downloads)
        defer { model.cancelInFlightWork() }
        model.mediaItem = MediaItem(id: "tt2345612", type: .movie, title: "Film")
        let list = model.torrentSearch
        list.beginPickerPresentation()
        await model.searchTorrents()
        try await waitForChecks(model)
        try #require(model.canReviewFailedAvailability && list.results.isEmpty)
        let owner = UUID()
        model.reviewFailedAvailability(owner: owner)
        let row = try #require(list.detailPickerRows.first)
        #expect(list.showingFailedChecks && !row.isInstantPlaybackCandidate)
        try render(model, name: "unconfirmed", size: .accessibility5)
        let choice = try #require(list.manualChoice(for: row))
        let file = Fixtures.stream()
        #expect(await model.confirmSourceLimitsForHandoff(release: row, stream: file, ownsLaunch: { true }) == .excluded)
        #expect(await model.confirmSourceLimitsForHandoff(release: row, stream: file, choice: choice, ownsLaunch: { false }) == .superseded)
        #expect(await model.confirmSourceLimitsForHandoff(release: row, stream: file, choice: choice, ownsLaunch: { true }) == .allowed)
        #expect(await model.confirmSourceLimitsForHandoff(release: row, stream: Fixtures.stream(quality: .uhd4k),
            choice: choice, ownsLaunch: { true }) == .excluded)
        list.chooseVersionScope(readyOnly: true, owner: owner)
        #expect(await model.confirmSourceLimitsForHandoff(release: row, stream: file, choice: choice, ownsLaunch: { true }) == .excluded)
        model.reviewFailedAvailability(owner: UUID())
        #expect(!list.includesOtherVersions && list.results.isEmpty)
        try render(model, name: "ready-only")
        #expect(list.pickerFilters.instantOnly && !list.includesOtherVersions)
        list.chooseVersionScope(readyOnly: false, owner: owner)
        #expect(!list.showingFailedChecks && list.includesOtherVersions)
        try render(model, name: "manual-all")
        list.endVersionVisit(owner: owner)
        model.reviewFailedAvailability(owner: owner)
        try #require(list.showingFailedChecks)
        model.retrySourceAvailability()
        try await waitForChecks(model)
        #expect(!list.includesOtherVersions && !model.canReviewFailedAvailability)
        #expect(list.pickerSummary.instant == 1 && list.allResultsSnapshot.first?.isCached == true)
        try render(model, name: "confirmed")
        let final = try await settings.sourceFilterOptions()
        #expect(final == initial)
        #expect(await services.queries == 1)
        #expect(await services.probes == [[unknown.infoHash], [unknown.infoHash]])
        #expect(await downloads.downloads.isEmpty)
    }

    private func waitForChecks(_ model: DetailViewModel) async throws {
        for _ in 0..<250 where model.isDiscoveringSources { try await Task.sleep(for: .milliseconds(10)) }
        try #require(!model.isDiscoveringSources)
    }

    private func render(_ model: DetailViewModel, name: String, size: DynamicTypeSize = .large) throws {
        #if os(visionOS)
        guard let root = ProcessInfo.processInfo.environment["VPSTUDIO_VERSION_VISIT_OUTPUT"] else { return }
        let context = SourcePickerPlaybackContext.expandedEpisode
        model.torrentSearch.setPickerPlaybackRoute(context.retainedReadyRoute, context: context)
        let section = DetailTorrentsSection(viewModel: model, mediaType: .movie, streamResultsAnchor: "quiet",
            isPlayerOpening: .constant(false), playerOpeningError: .constant(nil), showsSectionHeading: false,
            playbackContext: context, onPlayTorrent: { _, _ in Issue.record("Unexpected action") })
            .fixedSize(horizontal: false, vertical: true).padding().frame(width: 490, alignment: .topLeading)
            .background(.black).environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, size)
        let image = try #require(ImageRenderer(content: section).uiImage)
        try #require(image.pngData()).write(to: URL(fileURLWithPath: root).appending(path: "\(name).png"))
        #endif
    }
}

// The first catalog check has no provider answer; a retry confirms the same copy.
// No resolver is permitted to run during these metadata-only checks.
private actor AvailabilityFixture: DetailIndexerManaging, DetailDebridManaging, DetailYAWFStreamProviding {
    let row: TorrentResult
    private(set) var queries = 0
    private(set) var probes: [[String]] = []

    init(row: TorrentResult) { self.row = row }
    func initialize() async throws {}
    func search(imdbId: String, type: MediaType, season: Int?, episode: Int?) async throws -> [TorrentResult] {
        queries += 1
        return [row]
    }
    func searchByQuery(query: String, type: MediaType) async throws -> [TorrentResult] { [] }
    func search(imdbID: String, type: MediaType, season: Int?, episode: Int?, title: String?, year: Int?) async throws -> [TorrentResult] { [] }
    func checkCacheAcrossServices(hashes: [String]) async throws -> [String: (CacheStatus, DebridServiceType)] {
        probes.append(hashes)
        return probes.count == 1 ? [:] : [row.infoHash: (.cached(fileId: nil, fileName: nil, fileSize: nil), .torBox)]
    }

    private func unexpected() throws -> StreamInfo {
        Issue.record("Unexpected media resolution")
        throw URLError(.unsupportedURL)
    }
    func resolveStream(hash: String, preferredService: DebridServiceType?, magnetURI: String?,
                       seasonNumber: Int?, episodeNumber: Int?) async throws -> StreamInfo { try unexpected() }
    func resolveInstantStream(hash: String, preferredService: DebridServiceType?, magnetURI: String?,
                              seasonNumber: Int?, episodeNumber: Int?) async throws -> StreamInfo { try unexpected() }
    func unrestrict(link: String, serviceType: DebridServiceType) async throws -> StreamInfo { try unexpected() }
    func resolveStream(infoHash: String, preferredService: DebridServiceType?, mediaID: String?, mediaType: MediaType?,
                       seasonNumber: Int?, episodeNumber: Int?) async throws -> StreamInfo { try unexpected() }
    func resolveReadyStream(infoHash: String, preferredService: DebridServiceType?, mediaID: String?, mediaType: MediaType?,
                            seasonNumber: Int?, episodeNumber: Int?) async throws -> StreamInfo { try unexpected() }
}
