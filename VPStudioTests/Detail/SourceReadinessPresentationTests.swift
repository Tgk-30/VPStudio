import Foundation
import Testing
@testable import VPStudio

@Suite("Source readiness and playback actions")
struct SourceReadinessPresentationTests {
    @Test func resolverPlaceholderCannotStealInstantPlayFromARealSource() {
        let resolver = result(1, quality: .uhd4k, link: "https://torrentio.strem.fun/resolve/title")
        let cached = result(2, quality: .hd720p, cached: true)
        #expect(resolver.prefersDebridResolutionOverDirectURL)
        #expect(DetailPlaybackSelectionPolicy.bestCachedResult(from: [resolver]) == nil)
        #expect(DetailPlaybackSelectionPolicy.bestCachedResult(from: [resolver, cached]) == cached)
        let ordered = TorrentRanking.prioritizingAvailability([resolver, cached], preferCached: true)
        #expect(ordered == [cached, resolver])
    }

    @Test func rejectedMediaURLIsNotTreatedAsProofOfInstantPlayback() {
        let unsupported = result(1, quality: .uhd4k, link: "file:///media/fixture.mp4")
        let direct = result(2, quality: .hd720p, link: "https://media.example.com/fixture.mp4")
        #expect(unsupported.directStreamInfo == nil)
        #expect(DetailPlaybackSelectionPolicy.bestCachedResult(from: [unsupported]) == nil)
        #expect(DetailPlaybackSelectionPolicy.bestCachedResult(from: [unsupported, direct]) == direct)
    }

    @Test func theRowDistinguishesDirectCachedUnconfirmedAndTransferChoices() {
        var direct = result(1, link: "https://media.example.com/fixture.mp4")
        direct.cacheAvailability = .notCached  // Not cached is irrelevant to a direct URL.
        let cached = result(2, cached: true)
        let unconfirmed = result(3)
        var transfer = result(4)
        transfer.cacheAvailability = .notCached

        #expect(SourceRowPolicy.cacheBadge(for: direct) == .direct)
        #expect(SourceRowPolicy.cacheBadge(for: cached) == .instant)
        #expect(SourceRowPolicy.cacheBadge(for: unconfirmed) == .none)
        #expect(SourceRowPolicy.cacheBadge(for: transfer) == .mustDownload)
        let actions = [direct, cached, unconfirmed, transfer].map(SourceRowPolicy.primaryPlayAction(for:))
        #expect(actions.map(\.title) == ["Play", "Play", "Play if Ready", "Wait & Play"])
        #expect(actions.map(\.intent) == [.readyOnly, .readyOnly, .readyOnly, .waitForTransfer])

        var options = SourceFilterOptions.default
        options.hideConfirmedDownloads = true
        #expect(SourceFilterPolicy.filtered([transfer, direct], options: options) == [direct])
    }

    @Test func unverifiedYAWFDoesNotPromiseANonWaitingCheck() {
        var remote = result(5)
        remote.resolutionAuthority = .yawfStream
        #expect(SourceRowPolicy.primaryPlayAction(for: remote) == .waitAndPlay)
        #expect(SourceRowPolicy.primaryPlayAction(for: remote).hint.contains("May start a transfer"))
        remote.cacheAvailability = .cached
        #expect(SourceRowPolicy.primaryPlayAction(for: remote) == .play)
    }

    @Test func playbackRestrictionExplainsOnlyKnownDirectIncompatibility() throws {
        let avi = result(1, link: "https://media.example.com/feature.avi")
        let mkv = result(2, link: "https://media.example.com/feature.mkv")
        let cached = result(3, cached: true)
        var server = avi
        server.resolutionAuthority = .yawfStream
        let apple = ReadyPlaybackModePolicy(mode: .apple, allowsExternalPlayback: false)
        let direct = ReadyPlaybackModePolicy(mode: .ksPlayerDirect, allowsExternalPlayback: false)
        let external = ReadyPlaybackModePolicy(mode: .apple, allowsExternalPlayback: true)
        let blocked = try #require(SourceRowPolicy.playbackRestriction(for: avi, context: .title,
            route: apple, filters: .default))
        #expect(blocked.title == "Unavailable in Apple's player" && blocked.showsSettings)
        #expect(SourceRowPolicy.cacheBadge(for: avi) == .direct)
        for source in [mkv, cached, server] {
            #expect(SourceRowPolicy.playbackRestriction(for: source, context: .title, route: apple, filters: .default) == nil)
        }
        for choice in [direct, external, nil] {
            #expect(SourceRowPolicy.playbackRestriction(for: avi, context: .title, route: choice, filters: .default) == nil)
        }
        #expect(SourceRowPolicy.playbackRestriction(for: avi, context: .recovery, route: external, filters: .default) == blocked)
        let expanded = try #require(SourceRowPolicy.playbackRestriction(for: avi, context: .expandedEpisode,
            route: direct, filters: .default))
        #expect(expanded.title == "Unavailable in Apple Expanded View" && !expanded.showsSettings)
        #expect(expanded.detail == "Choose another source to stay expanded.")
    }

    @Test @MainActor func activeExpandedAndRecoveryContextsIgnoreIrrelevantSettings() async {
        let preference = SourcePickerRoutePreference()
        var reads: [String] = []
        func read(_ key: String) async throws -> String? {
            reads.append(key)
            return key == SettingsKeys.playerPlaybackMode ? "ksPlayerDirect" : "vlc"
        }
        await preference.refresh(context: .expandedEpisode, read: read)
        #expect(reads.isEmpty && preference.route?.mode == .apple && preference.route?.requiresAppleExpanded == true)
        await preference.refresh(context: .recovery, read: read)
        #expect(reads == [SettingsKeys.playerPlaybackMode])
        #expect(preference.route?.mode == .ksPlayerDirect && preference.route?.allowsExternalPlayback == false)
        reads = []
        await preference.refresh(context: .title, read: read)
        #expect(reads == [SettingsKeys.playerPlaybackMode, SettingsKeys.externalPlayerApp])
        #expect(preference.route?.allowsExternalPlayback == true)
    }

    @Test @MainActor func retiredPickerReadCannotReplaceTheCurrentSavedModeOrError() async {
        let preference = SourcePickerRoutePreference()
        let (gate, release) = AsyncStream<Void>.makeStream()
        var reading = false
        let old = Task {
            await preference.refresh(context: .title) { _ in
                reading = true
                for await _ in gate {}
                throw URLError(.timedOut)
            }
        }
        for _ in 0..<100 where !reading { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(reading)
        preference.invalidate()
        #expect(preference.route == nil && !preference.readFailed)
        await preference.refresh(context: .title) { _ in throw URLError(.timedOut) }
        #expect(preference.route == nil && preference.readFailed)
        await preference.refresh(context: .title) { $0 == SettingsKeys.playerPlaybackMode ? "ksPlayerDirect" : nil }
        release.finish()
        await old.value
        #expect(preference.route?.mode == .ksPlayerDirect && !preference.readFailed)
    }

    @Test func synchronousAndConcurrentRankingAgreeAcrossAllTiers() async {
        let resolver = result(1, quality: .uhd4k, link: "https://torrentio.strem.fun/resolve/title")
        let cached = result(2, quality: .hd720p, cached: true)
        var transfer = result(3, quality: .uhd4k)
        transfer.cacheAvailability = .notCached
        let direct = result(4, quality: .hd720p, link: "https://media.example.com/fixture.mp4")
        let equalRankUnconfirmed = (5...20).map { result($0) }
        let input = [resolver, transfer, direct] + equalRankUnconfirmed + [cached]
        let synchronous = TorrentRanking.sort(input, preferredQuality: .hd1080p,
            preferCached: true, preferAtmos: true, hdrPreference: .auto)
        let concurrent = await TorrentRanking.sortConcurrently(input, preferredQuality: .hd1080p,
            preferCached: true, preferAtmos: true, hdrPreference: .auto)
        #expect(synchronous == concurrent)
        #expect(synchronous.prefix(2).map(\.id) == [cached.id, direct.id])
        #expect(synchronous.last == transfer)
        #expect(synchronous.filter { equalRankUnconfirmed.contains($0) } == equalRankUnconfirmed)
    }

    private func result(
        _ index: Int,
        quality: VideoQuality = .hd1080p,
        link: String? = nil,
        cached: Bool = false
    ) -> TorrentResult {
        TorrentResult(
            infoHash: String(format: "%040x", index), title: "Source \(index)",
            sizeBytes: 1_000_000, seeders: 10, leechers: 0, quality: quality,
            codec: .h264, audio: .aac, source: .webDL, hdr: .sdr,
            indexerName: "Fixture", directStreamURL: link, isCached: cached
        )
    }
}
