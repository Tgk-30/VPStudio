import Foundation
import AVFoundation
import CoreVideo
import os
import SwiftUI
import Testing
@testable import VPStudio

@Suite("Ready-only YAWF playback transport")
struct YAWFReadyPlaybackTests {
    @Test(arguments: [false, true])
    func verifiedServerReleaseAliasUsesTheSameEpisodeAndFiltersEveryBatch(progressive: Bool) async throws {
        let catalog = YAWFEpisodeAliasWire(progressive: progressive)
        let wire = ReadyServerWire(episodeSearch: catalog.respond)
        let client = try await wire.client()
        let trace = SourceBatchTrace()
        let rows = try await client.search(imdbID: "tt14986406", type: .series, season: 2, episode: 3,
            title: catalog.primaryTitle, year: 2022) { await trace.record($0) }
        #expect(catalog.requestedTitles == [catalog.primaryTitle, catalog.alternateTitle])
        #expect(wire.routes == ["bootstrap", "tt14986406", "tt14986406"])
        #expect(rows.map(\.infoHash) == [wire.hash])
        #expect(await trace.hashes == [[wire.hash]])
        let row = try #require(rows.first)
        #expect(row.title == catalog.selectedRelease && row.yawfReadyService == .torBox)
        #expect(row.resolutionAuthority == .yawfStream && row.isInstantPlaybackCandidate)
        let next = PlayerSessionRequest.NextEpisodeCandidate(episodeId: "S02E03", seasonNumber: 2,
            episodeNumber: 3, title: "Episode 3")
        let resolver = PlayerEpisodeSourceResolver(local: StubDebridManager(), server: client)
        let stream = try await resolver.resolve(row, episode: next, mediaId: "tmdb-1234")
        #expect(stream.recoveryContext?.reuseExistingTransferOnly == true)
        #expect(wire.routes == ["bootstrap", "tt14986406", "tt14986406", "resolve-ready"])
    }

    @Test(arguments: [false, true])
    func anAlreadyPublishedServerResultDoesNotLaunchAnAlias(endsEmpty: Bool) async throws {
        let catalog = YAWFEpisodeAliasWire(progressive: true, populatedPrimary: true, withdrawsPrimary: endsEmpty)
        let wire = ReadyServerWire(episodeSearch: catalog.respond)
        let client = try await wire.client()
        let trace = SourceBatchTrace()
        let rows = try await client.search(imdbID: "tt14986406", type: .series, season: 2, episode: 3,
            title: catalog.primaryTitle, year: 2022) { await trace.record($0) }
        #expect(await trace.hashes == [[wire.hash]])
        #expect(rows.map(\.infoHash) == (endsEmpty ? [] : [wire.hash]))
        #expect(catalog.requestedTitles == [catalog.primaryTitle])
        #expect(wire.routes == ["bootstrap", "tt14986406"])
    }

    @Test(arguments: [false, true])
    func instantFirstChecksTheVerifiedAliasWhenThePrimaryOnlyOffersTransfers(progressive: Bool) async throws {
        let catalog = YAWFEpisodeAliasWire(progressive: progressive, populatedPrimary: true, primaryCacheStatus: "not_cached")
        let wire = ReadyServerWire(episodeSearch: catalog.respond)
        let client = try await wire.client()
        let trace = SourceBatchTrace()
        let rows = try await client.search(imdbID: "tt14986406", type: .series, season: 2, episode: 3,
            title: catalog.primaryTitle, year: 2022) { await trace.record($0) }
        #expect(catalog.requestedTitles == [catalog.primaryTitle, catalog.alternateTitle])
        #expect(wire.routes == ["bootstrap", "tt14986406", "tt14986406"])
        #expect(rows.map(\.infoHash) == [wire.hash, String(repeating: "f", count: 40)])
        #expect(rows.filter(\.isInstantPlaybackCandidate).map(\.title) == [catalog.selectedRelease])
        #expect(rows.last?.cacheAvailability == .notCached)
        #expect(await trace.readyHashes == [[], [wire.hash]])
    }

    @Test(arguments: [false, true])
    func anExplicitNeighborCannotClaimTheReadySlotBeforeTheCorrectEpisode(progressive: Bool) async throws {
        let catalog = YAWFEpisodeAliasWire(progressive: progressive, populatedPrimary: true,
            primaryReleaseOverride: "Bleach.Thousand-Year.Blood.War.S02E04.1080p")
        let wire = ReadyServerWire(episodeSearch: catalog.respond)
        let client = try await wire.client()
        let trace = SourceBatchTrace()
        let rows = try await client.search(imdbID: "tt14986406", type: .series, season: 2, episode: 3,
            title: catalog.primaryTitle, year: 2022) { await trace.record($0) }
        #expect(catalog.requestedTitles == [catalog.primaryTitle, catalog.alternateTitle])
        #expect(rows.map(\.title) == [catalog.selectedRelease])
        #expect(await trace.readyTitles == [[catalog.selectedRelease]])
        #expect(wire.routes == ["bootstrap", "tt14986406", "tt14986406"])
    }

    @Test(arguments: ["Bleach.WEB.1080p", "Bleach.S02E02-E03.1080p"])
    func theIdScopedSearchStillAllowsUnlabeledAndCoveringReleases(_ name: String) async throws {
        let catalog = YAWFEpisodeAliasWire(progressive: true, populatedPrimary: true, primaryReleaseOverride: name)
        let wire = ReadyServerWire(episodeSearch: catalog.respond)
        let client = try await wire.client()
        let trace = SourceBatchTrace()
        let rows = try await client.search(imdbID: "tt14986406", type: .series, season: 2, episode: 3,
            title: catalog.primaryTitle, year: 2022) { await trace.record($0) }
        #expect(rows.map(\.title) == [name])
        #expect(await trace.readyTitles == [[name]])
        #expect(catalog.requestedTitles == [catalog.primaryTitle])
    }

    @Test(arguments: ["disabled", "unconfirmed", "temporary-failure", "expired"])
    func optionalInstantAliasDoesNotOverridePreferenceOrAuthority(_ control: String) async throws {
        let catalog = YAWFEpisodeAliasWire(progressive: false, populatedPrimary: true,
            primaryCacheStatus: control == "unconfirmed" ? "unknown" : "not_cached",
            alternateStatus: control == "expired" ? 401 : 503)
        let wire = ReadyServerWire(episodeSearch: catalog.respond)
        let client = try await wire.client(preferCached: control != "disabled")
        let query = PlaybackSourceQuery(imdbID: "tt14986406", type: .series, season: 2, episode: 3,
            title: catalog.primaryTitle, year: 2022)
        if control == "expired" {
            await #expect(throws: YAWFStreamError.sourceReconnectRequired) {
                try await client.searchServerSources(query, onBatch: nil)
            }
        } else {
            let rows = try await client.searchServerSources(query, onBatch: nil)
            #expect(!rows.isEmpty && rows.allSatisfy { !$0.isInstantPlaybackCandidate })
        }
        let searchesAlternate = control == "temporary-failure" || control == "expired"
        #expect(catalog.requestedTitles == (searchesAlternate
            ? [catalog.primaryTitle, catalog.alternateTitle] : [catalog.primaryTitle]))
        #expect(wire.routes == (searchesAlternate ? ["bootstrap", "tt14986406", "tt14986406"] : ["bootstrap", "tt14986406"]))
    }

    @Test func anExpiredOriginalSearchNeverStartsAnAliasOrReconnects() async throws {
        let catalog = YAWFEpisodeAliasWire(progressive: false, status: 401)
        let wire = ReadyServerWire(episodeSearch: catalog.respond)
        let client = try await wire.client()
        let trace = SourceBatchTrace()
        for _ in 0..<2 {
            await #expect(throws: YAWFStreamError.sourceReconnectRequired) {
                try await client.search(imdbID: "tt14986406", type: .series, season: 2, episode: 3,
                    title: catalog.primaryTitle, year: 2022) { await trace.record($0) }
            }
        }
        #expect(await trace.hashes.isEmpty)
        #expect(catalog.requestedTitles == [catalog.primaryTitle])
        #expect(wire.routes == ["bootstrap", "tt14986406"])
    }

    @Test func aRetiredConnectionCannotCommitAnAliasReply() async throws {
        let catalog = YAWFEpisodeAliasWire(progressive: true)
        let wire = ReadyServerWire(episodeSearch: catalog.respond)
        let client = try await wire.client()
        let trace = SourceBatchTrace()
        await #expect(throws: CancellationError.self) {
            try await client.search(imdbID: "tt14986406", type: .series, season: 2, episode: 3,
                title: catalog.primaryTitle, year: 2022) {
                    await trace.record($0)
                    await client.clearSession()
                }
        }
        #expect(await trace.hashes == [[wire.hash]])
        #expect(catalog.requestedTitles == [catalog.primaryTitle, catalog.alternateTitle])
        #expect(wire.routes == ["bootstrap", "tt14986406", "tt14986406"])
    }

    @Test @MainActor
    func refusedYAWFReadyFileIsNotOfferedOrResolvedAgainInAVPlayer() async throws {
        let wire = ReadyServerWire(readyOn: "torbox", fileName: "Ready.S02E03.Legacy.avi", codec: "div3", fileSize: 8_192)
        let client = try await wire.client()
        let row = try #require(try await client.search(imdbID: "tt9912001", type: .series, season: 2,
            episode: 3, title: nil, year: nil).first)
        #expect(row.readyPlaybackServiceName == DebridServiceType.torBox.rawValue)
        let apple = ReadyPlaybackModePolicy(mode: .apple, allowsExternalPlayback: false)
        let direct = ReadyPlaybackModePolicy(mode: .ksPlayerDirect, allowsExternalPlayback: false)
        let state = TorrentSearchState()
        state.setSearchResults([row], initialBatchSize: 1)
        state.beginPickerPresentation()
        state.setPickerScope(readyOnly: true)
        state.setPickerPlaybackRoute(apple, context: .playerEpisode)
        #expect(state.results == [row] && state.matchingInstantCount == 1)

        var issued: StreamInfo?
        func play(_ route: ReadyPlaybackModePolicy) async -> DetailPrimaryPlaybackSource {
            await DetailInstantPlayback.resolve(nextReady: { attempted in
                DetailPlaybackSelectionPolicy.bestCachedResult(from: state.allResultsSnapshot, excluding: attempted) {
                    !state.hasObservedNativeRejection(for: $0, route: route, context: .playerEpisode)
                }
            }, stillSelected: { true }, unavailablePlaybackMode: { route.unavailableMode(for: $0) },
               onUnsupportedReadyFile: { state.recordResolvedReadyRejection(for: $0, resolved: $1, mode: $2) },
               resolveSource: { source, ownsLink in
                   guard ownsLink() else { return nil }
                   let resolved = try? await client.resolveReadyStream(infoHash: source.infoHash, preferredService: .torBox,
                       mediaID: "tmdb-1234", mediaType: .series, seasonNumber: 2, episodeNumber: 3)
                   if issued == nil { issued = resolved }
                   return resolved
               })
        }

        guard case .noReadySourceForPlaybackMode(.apple) = await play(apple) else {
            Issue.record("Expected the real resolved file to be refused in AVPlayer")
            return
        }
        let resolved = try #require(issued)
        #expect(resolved.debridService == "YAWF · TB")
        #expect(state.results.isEmpty && state.matchingBlockedReadyCount == 1 && state.matchingInstantCount == 0)
        #expect(state.allResultsSnapshot == [row])
        if case .noInstantSource = await play(apple) {} else { Issue.record("The refused source was attempted again") }
        #expect(wire.routes == ["bootstrap", "tt9912001", "resolve-ready"])

        state.setPickerScope(readyOnly: false)
        let restriction = state.playbackRestriction(for: row, route: apple, context: .playerEpisode)
        #expect(state.results == [row] && restriction?.title == "Unavailable in Apple's player")
        #expect(restriction?.showsSettings == false)
        try exportRefusedReadyRow(row, restriction: restriction)

        let context = try #require(resolved.recoveryContext)
        var providerMismatch = context
        providerMismatch.resolvedDebridService = "RD"
        var hashMismatch = context
        hashMismatch.infoHash = String(repeating: "b", count: 40)
        var waitResolution = context
        waitResolution.reuseExistingTransferOnly = nil
        let untrusted = try JSONDecoder().decode(StreamInfo.self, from: JSONEncoder().encode(resolved))
        let core = TorrentSearchState()
        for other in [resolved.withRecoveryContext(providerMismatch), resolved.withRecoveryContext(hashMismatch),
                      resolved.withRecoveryContext(waitResolution), resolved.withRecoveryContext(nil), untrusted] {
            core.recordResolvedReadyRejection(for: row, resolved: other, mode: .apple)
            #expect(!core.hasObservedNativeRejection(for: row, route: apple, context: .playerEpisode))
        }
        var localMirror = row
        localMirror.resolutionAuthority = .localDebrid
        localMirror.cachedOnService = DebridServiceType.torBox.rawValue
        #expect(!state.hasObservedNativeRejection(for: localMirror, route: apple, context: .playerEpisode))
        var providerMirror = row
        providerMirror.yawfReadyService = .realDebrid
        #expect(!state.hasObservedNativeRejection(for: providerMirror, route: apple, context: .playerEpisode))

        state.setPickerScope(readyOnly: true)
        state.setPickerPlaybackRoute(direct, context: .playerEpisode)
        #expect(state.results == [row] && state.matchingInstantCount == 1)
        guard case .instant(let next, _) = await play(direct) else {
            Issue.record("Explicit Direct should still be able to use this ready copy")
            return
        }
        #expect(next.fileName == resolved.fileName)
        #expect(wire.routes == ["bootstrap", "tt9912001", "resolve-ready", "resolve-ready"])
        state.invalidateForEpisodeChange()
        #expect(!state.hasObservedNativeRejection(for: row, route: apple, context: .playerEpisode))
    }

    @MainActor
    private func exportRefusedReadyRow(_ row: TorrentResult, restriction: SourceRowPolicy.PlaybackRestriction?) throws {
        #if os(visionOS)
        guard let path = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_PROGRESSIVE_OUTPUT"] else { return }
        for (style, size) in [("standard", DynamicTypeSize.large), ("large", .accessibility5)] {
            let view = TorrentResultRow(torrent: row, isPlayerOpening: .constant(false), playerOpeningError: .constant(nil),
                playbackRestriction: restriction, onPlay: { _ in }, onDownload: nil)
                .frame(width: 520, alignment: .leading)
                .padding(20)
                .background(VPColor.abyss)
                .environment(\.colorScheme, .dark)
                .environment(\.dynamicTypeSize, size)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let data = try #require(renderer.uiImage?.pngData())
            try data.write(to: URL(fileURLWithPath: path).appending(path: "yawf-ready-row-\(style).png"))
        }
        #endif
    }

    @Test(arguments: [false, true]) @MainActor
    func deniedLinkUsesTheIssuingConnectionAndReadyOnlyRoute(genericEngineError: Bool) async throws {
        let wire = ReadyServerWire(renewable: true)
        let client = try await wire.client()
        let stale = try await client.resolveReadyStream(infoHash: wire.hash, preferredService: .torBox,
            mediaID: "tmdb-1234", mediaType: .series, seasonNumber: 2, episodeNumber: 3)
        let refusal: Error = genericEngineError ? PlayerEngineError.initializationFailed(.ksPlayer, "HTTP 403")
            : NativeStreamDeliveryIssue.linkUnavailable
        let plan = try #require(PlayerStartupFailurePolicy.refreshPlan(
            after: refusal, stream: stale, priorRefreshAttempts: 0))
        guard case .renewReadyLink(let context) = plan else { Issue.record("Expected a ready-only renewal"); return }
        #expect(context.preferredService == .torBox && context.resolvedDebridService == "TB")
        let refreshed = try await PlayerStreamLinkRecovery.resolve(plan, replacing: stale) {
            try await client.renewReadyPlaybackLink(from: stale.streamURL, context: $0)
        }
        #expect(refreshed.streamURL != stale.streamURL)
        #expect(refreshed.fileName == stale.fileName && refreshed.sizeBytes == stale.sizeBytes)
        #expect(wire.routes == ["bootstrap", "resolve-ready", "resolve-ready"])
        await #expect(throws: YAWFCatalogError.connectionChanged) {
            try await client.renewReadyPlaybackLink(from: URL(string: "https://other.example.test/never")!, context: context)
        }
        await client.clearSession()
        await #expect(throws: YAWFCatalogError.connectionChanged) {
            try await client.renewReadyPlaybackLink(from: stale.streamURL, context: context)
        }
        #expect(wire.routes == ["bootstrap", "resolve-ready", "resolve-ready"])
    }

    @Test(arguments: ["mpeg4", "mp4v", "DiVX", " DX50 "])
    func authoredAVICodecHintsSurviveSearchAndReadyResolution(codec: String) async throws {
        let wire = ReadyServerWire(fileName: "Ready.S02E03.avi", codec: codec)
        let client = try await wire.client()
        let row = try #require(try await client.search(imdbID: "tt9912001", type: .series, season: 2,
            episode: 3, title: nil, year: nil).first)
        #expect(row.codec == .xvid && row.isInstantPlaybackCandidate)
        let stream = try await client.resolveReadyStream(infoHash: wire.hash, preferredService: .torBox,
            mediaID: "tmdb-1234", mediaType: .series, seasonNumber: 2, episodeNumber: 3)
        #expect(stream.fileName == "Ready.S02E03.avi" && stream.codec == .xvid)
        #expect(stream.streamURL.pathExtension.isEmpty && stream.isTrustedConfiguredServerURL)
        #expect(stream.recoveryContext?.reuseExistingTransferOnly == true)
        #expect(PlayerEngineSelector().engineOrder(for: stream, playbackMode: .apple) == [.avPlayer])
        #expect(PlayerEngineSelector().engineOrder(for: stream, playbackMode: .ksPlayerDirect) == [.ksPlayer])
        #expect(wire.routes == ["bootstrap", "tt9912001", "resolve-ready"])
    }

    @Test(arguments: ["fmp4", "mpeg4-unknown", "div3"])
    func unrelatedCodecHintsDoNotAdmitAnUntaggedAVI(codec: String) async throws {
        let wire = ReadyServerWire(fileName: "Ready.S02E03.avi", codec: codec, fileSize: 1234)
        let client = try await wire.client()
        let stream = try await client.resolveReadyStream(infoHash: wire.hash, preferredService: .torBox,
            mediaID: "tmdb-1234", mediaType: .series, seasonNumber: 2, episodeNumber: 3)
        #expect(stream.codec == .unknown)
        #expect(PlayerEngineSelector().engineOrder(for: stream, playbackMode: .apple).isEmpty)
        #expect(wire.routes == ["bootstrap", "resolve-ready"])
    }

    @Test(arguments: ["AVI", "DiVX"])
    func untaggedAVIInspectionRequiresAnExactLiveReadyLink(_ suffix: String) async throws {
        let fileName = "Ready.S02E03.\(suffix)"
        let wire = ReadyServerWire(fileName: fileName, codec: " ", fileSize: 1234)
        let client = try await wire.client()
        let ready = try await client.resolveReadyStream(infoHash: wire.hash, preferredService: .torBox,
            mediaID: "tmdb-1234", mediaType: .series, seasonNumber: 2, episodeNumber: 3)
        let waiting = try await client.resolveStream(infoHash: wire.hash, preferredService: .torBox,
            mediaID: "tmdb-1234", mediaType: .series, seasonNumber: 2, episodeNumber: 3)
        let withoutLength = ReadyServerWire(fileName: fileName)
        let missingSize = try await withoutLength.client().resolveReadyStream(infoHash: withoutLength.hash,
            preferredService: .torBox, mediaID: "tmdb-1234", mediaType: .series, seasonNumber: 2, episodeNumber: 3)
        let restored = try JSONDecoder().decode(StreamInfo.self, from: JSONEncoder().encode(ready))
        let replaced = ready.withStreamURL(ready.streamURL.deletingLastPathComponent().appendingPathComponent("different"))
        var differentFile = ready
        differentFile.fileName = "Other.S02E03.\(suffix)"
        var directlyReplaced = ready
        directlyReplaced.streamURL = ready.streamURL.deletingLastPathComponent().appendingPathComponent("different")
        let changedHeaders = ready.withRequestHeaders(["User-Agent": "Different fixture"])
        let selector = PlayerEngineSelector()
        #expect(ready.fileName == fileName && ready.codec == .unknown)
        #expect(selector.engineOrder(for: ready, playbackMode: .apple) == [.avPlayer])
        #expect(NativeMediaVODSession.readyNativeRangeLength(ready) == 1234)
        #expect(ready == restored)
        for stream in [waiting, missingSize, restored, replaced, differentFile, directlyReplaced, changedHeaders] {
            #expect(selector.engineOrder(for: stream, playbackMode: .apple).isEmpty)
        }
        #expect(wire.routes == ["bootstrap", "resolve-ready", "resolve"])
        #expect(withoutLength.routes == ["bootstrap", "resolve-ready"])
    }

    @Test(arguments: ["avi", "divx"])
    func DX50ReleaseNameIsUsedWhenTheServerOmitsTheCodec(_ suffix: String) async throws {
        let wire = ReadyServerWire(fileName: "Ready.S02E03.DX50.\(suffix)", fileSize: 1234)
        let client = try await wire.client()
        let stream = try await client.resolveReadyStream(infoHash: wire.hash, preferredService: .torBox,
            mediaID: "tmdb-1234", mediaType: .series, seasonNumber: 2, episodeNumber: 3)
        #expect(stream.codec == .xvid)
        #expect(PlayerEngineSelector().supportsNativeBridge(for: stream))
        #expect(NativeMediaVODSession.readyNativeRangeLength(stream) == 1234)
        #expect(VideoCodec.parse(from: "Ready.PartDX50.\(suffix)") == .unknown)
        #expect(VideoCodec.parse(from: "Ready.DX50.mp4") == .unknown)
    }

    @Test(arguments: ["ready", "changed-size", "ordinary"])
    @MainActor
    func issuedMatroskaStartsWithThePinnedRead(_ variant: String) async throws {
        let file = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/NativeMedia/NativeMediaPausedCaptions.mkv")
        let bytes = try Data(contentsOf: file)
        let mediaPath = "/api/external-stream/fixture/abcdef0123456789abcdef0123456789abcdef01234567"
        let origin = try NativeMediaRangeFixtureServer(media: bytes, mediaPath: mediaPath)
        defer { origin.stop() }
        let url = try origin.start()
        var issuer = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        issuer.path = ""
        let wire = ReadyServerWire(fileName: "Ready.S02E03.mkv", codec: "h264",
            fileSize: Int64(bytes.count + (variant == "changed-size" ? 17 : 0)),
            serverOrigin: try #require(issuer.string))
        let client = try await wire.client()
        let stream: StreamInfo
        if variant == "ordinary" {
            stream = try await client.resolveStream(infoHash: wire.hash, preferredService: .torBox,
                mediaID: "tmdb-1234", mediaType: .series, seasonNumber: 2, episodeNumber: 3)
        } else {
            stream = try await client.resolveReadyStream(infoHash: wire.hash, preferredService: .torBox,
                mediaID: "tmdb-1234", mediaType: .series, seasonNumber: 2, episodeNumber: 3)
        }
        #expect(stream.streamURL == url && stream.streamURL.pathExtension.isEmpty)
        try #require(PlayerEngineSelector().supportsNativeBridge(for: stream))
        #expect(origin.receivedRequests.isEmpty)
        let target = 4.25
        if variant == "changed-size" {
            await #expect(throws: NativeStreamDeliveryIssue.fileChanged) {
                let admitted = try await AVPlayerEngine().prepare(stream: stream, remuxMatroska: true, sourceTime: target)
                await AVPlayerEngine.discardPreparedSession(admitted)
            }
            #expect(origin.receivedRequests.count == 1)
        } else {
            let prepared = try await AVPlayerEngine().prepare(stream: stream, remuxMatroska: true, sourceTime: target)
            let player = try #require(prepared.avPlayer)
            let item = try #require(player.currentItem as? NativeMediaVODPlayerItem)
            defer { player.replaceCurrentItem(with: nil); item.nativeMediaSession.stop() }
            #expect(player.rate == 0 && item.nativeMediaSession.authoredRenditionCounts?.audio == 0)
            let session = item.nativeMediaSession
            let master = String(decoding: try await session.resource(.master), as: UTF8.self)
            #expect(master.contains("#EXT-X-START:TIME-OFFSET=4.250000,PRECISE=YES"))
            let window = try #require(session.captionWindow(track: 1, at: target))
            _ = try await session.resource(.subtitle(track: 1, sequence: window.sequence))
            #expect(session.captionPresentation(track: 1, at: target)?.text == "Keep the light on.")
            await AVPlayerEngine.discardPreparedSession(prepared)
        }
        let requests = origin.receivedRequests.map { $0.lowercased() }
        let ranges = requests.compactMap { $0.components(separatedBy: "\r\n").first { $0.hasPrefix("range: bytes=") } }
        let first = variant == "ordinary" ? "range: bytes=0-511" : "range: bytes=0-32767"
        #expect(ranges.first == first, "A ready native source must not make a disposable trial GET")
        #expect(requests.count == ranges.count)
        #expect(requests.allSatisfy { !$0.contains("\r\ncookie:") && !$0.contains("\r\nauthorization:") })
        #expect(wire.routes == ["bootstrap", variant == "ordinary" ? "resolve" : "resolve-ready"])
        print("QA_READY_MKV \(variant) first=\(ranges.first ?? "none") requests=\(ranges.count) bytes=\(origin.responseBodyByteCount)")
    }

    @Test func theIssuedNativeReadDoesNotTransferToAnEditedOrRestoredStream() async throws {
        let wire = ReadyServerWire(fileName: "Ready.S02E03.mkv", codec: "h264", fileSize: 8_192)
        let client = try await wire.client()
        let ready = try await client.resolveReadyStream(infoHash: wire.hash, preferredService: .torBox,
            mediaID: "tmdb-1234", mediaType: .series, seasonNumber: 2, episodeNumber: 3)
        #expect(NativeMediaVODSession.readyNativeRangeLength(ready) == 8_192)
        let derived = try #require(URL(string: "https://ready.example.test/alternate"))
        let replaced = ready.withStreamURL(derived)
        let headers = ready.withRequestHeaders(["User-Agent": "Fixture"])
        var directMutation = ready
        directMutation.streamURL = derived
        directMutation.streamURL = ready.streamURL
        var changedContext = try #require(ready.recoveryContext)
        changedContext.reuseExistingTransferOnly = nil
        var differentFile = ready
        differentFile.fileName = "Another.S02E03.mkv"
        var differentSize = ready
        differentSize.sizeBytes = 4_096
        let genericTrust = try JSONDecoder().decode(StreamInfo.self, from: JSONEncoder().encode(ready))
            .markingTrustedConfiguredServerURL()
        for stream in [replaced, headers, directMutation, ready.withRecoveryContext(changedContext),
                       differentFile, differentSize, genericTrust] {
            #expect(NativeMediaVODSession.readyNativeRangeLength(stream) == nil)
        }
        #expect(NativeMediaVODSession.readyNativeRangeLength(ready) == 8_192)
        #expect(wire.routes == ["bootstrap", "resolve-ready"])
    }

    @Test(arguments: ["ready", "changed-size", "ordinary", "no-captions"])
    @MainActor func issuedProgressiveResumeUsesTheFirstVerifiedRange(_ variant: String) async throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
        let name = variant == "no-captions" ? "ForegroundResumeSilent" : "NativeLocalChapteredCaption"
        let bytes = try Data(contentsOf: root.appendingPathComponent("Fixtures/NativeMedia/\(name).mp4"))
        let mediaPath = "/api/external-stream/fixture/abcdef0123456789abcdef0123456789abcdef01234567"
        let origin = try NativeMediaRangeFixtureServer(media: bytes, mediaPath: mediaPath, avAssetContentType: "video/mp4")
        defer { origin.stop() }
        let url = try origin.start()
        var issuer = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        issuer.path = ""
        let wire = ReadyServerWire(fileName: "Ready.S02E03.mp4", codec: "h264",
            fileSize: Int64(bytes.count + (variant == "changed-size" ? 17 : 0)),
            serverOrigin: try #require(issuer.string))
        let client = try await wire.client()
        let stream: StreamInfo
        if variant == "ordinary" {
            stream = try await client.resolveStream(infoHash: wire.hash, preferredService: .torBox,
                mediaID: "tmdb-1234", mediaType: .series, seasonNumber: 2, episodeNumber: 3)
        } else {
            stream = try await client.resolveReadyStream(infoHash: wire.hash, preferredService: .torBox,
                mediaID: "tmdb-1234", mediaType: .series, seasonNumber: 2, episodeNumber: 3)
        }
        #expect(stream.streamURL == url && stream.streamURL.pathExtension.isEmpty)
        #expect(origin.receivedRequests.isEmpty)
        let target = 30.125
        if variant == "changed-size" {
            await #expect(throws: NativeStreamDeliveryIssue.fileChanged) {
                let opened = try await AVPlayerEngine().prepare(stream: stream, remuxMatroska: false,
                    sourceTime: target, adaptsProgressiveCaptionResume: true)
                await AVPlayerEngine.discardPreparedSession(opened)
            }
            #expect(origin.receivedRequests.count == 1)
        } else {
            let opened = try await AVPlayerEngine().prepare(stream: stream, remuxMatroska: false,
                sourceTime: target, adaptsProgressiveCaptionResume: true)
            let player = try #require(opened.avPlayer)
            let original = try #require(player.currentItem)
            defer { player.replaceCurrentItem(with: nil); (original as? NativeMediaVODPlayerItem)?.nativeMediaSession.stop() }
            if variant == "no-captions" {
                #expect(!(original is NativeMediaVODPlayerItem))
                #expect((original.asset as? AVURLAsset)?.url == url)
            } else {
                let item = try #require(original as? NativeMediaVODPlayerItem)
                let owner = item.nativeMediaSession
                #expect(item.authoredChapters?.map(\.startTime) == [0, 30.125, 54.125])
                #expect(owner.authoredRenditionCounts?.audio == 0 && owner.authoredRenditionCounts?.text == 1)
                let window = try #require(owner.captionWindow(track: 1, at: target))
                _ = try await owner.resource(.subtitle(track: 1, sequence: window.sequence))
                #expect(owner.captionPresentation(track: 1, at: target)?.text == "The lighthouse is clear tonight.")
                if variant == "ready", let path = ProcessInfo.processInfo.environment["VPSTUDIO_READY_PROGRESSIVE_FRAME_OUTPUT"] {
                    let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
                        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                    ])
                    item.add(output)
                    defer { item.remove(output) }
                    try #require(try await item.asset.loadTracks(withMediaType: .audio).isEmpty)
                    try await AVPlayerEngine.waitUntilItemReady(player: player, timeout: 6)
                    let seek = AVPlayerSeekRequest(player: player, to: target)
                    try #require(await seek.wait(timeout: .seconds(6)) == .completed)
                    var display = CMTime.invalid
                    var frame: CVPixelBuffer?
                    let deadline = ContinuousClock.now + .seconds(6)
                    while frame == nil, ContinuousClock.now < deadline {
                        frame = output.copyPixelBuffer(forItemTime: player.currentTime(), itemTimeForDisplay: &display)
                        if frame == nil { try await Task.sleep(for: .milliseconds(20)) }
                    }
                    let pixels = try #require(frame)
                    #expect(AVPlayerSeekRequest.acceptsLanding(actual: display.seconds, target: target))
                    #expect(AVPlayerSeekRequest.acceptsLanding(actual: player.currentTime().seconds, target: target))
                    let width = CVPixelBufferGetWidth(pixels), height = CVPixelBufferGetHeight(pixels)
                    CVPixelBufferLockBaseAddress(pixels, .readOnly)
                    defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
                    let luma = try #require(CVPixelBufferGetBaseAddressOfPlane(pixels, 0))
                    let stride = CVPixelBufferGetBytesPerRowOfPlane(pixels, 0)
                    let data = (0..<height).reduce(into: Data()) {
                        $0.append(Data(bytes: luma.advanced(by: $1 * stride), count: width))
                    }
                    let folder = URL(fileURLWithPath: path)
                    try data.write(to: folder.appendingPathComponent("ready-progressive.y"))
                    print("QA_READY_PROGRESSIVE_FRAME time=\(display.seconds) width=\(width) height=\(height) rate=\(player.rate)")
                }
            }
            #expect(player.rate == 0)
            await AVPlayerEngine.discardPreparedSession(opened)
        }
        let requests = origin.receivedRequests.map { $0.lowercased() }
        let ranges = requests.compactMap { $0.components(separatedBy: "\r\n").first { $0.hasPrefix("range: bytes=") } }
        let first = variant == "ordinary" ? "range: bytes=0-511" : "range: bytes=0-32767"
        #expect(ranges.first == first, "A ready progressive source must not make a disposable trial GET")
        if variant == "no-captions" {
            #expect(ranges.filter { $0 == "range: bytes=0-511" }.count == 1)
        } else {
            #expect(requests.count == ranges.count)
        }
        #expect(requests.allSatisfy { !$0.contains("\r\ncookie:") && !$0.contains("\r\nauthorization:") })
        #expect(wire.routes == ["bootstrap", variant == "ordinary" ? "resolve" : "resolve-ready"])
        print("QA_READY_PROGRESSIVE \(variant) requests=\(requests.count) bytes=\(origin.responseBodyByteCount) ranges=\(ranges.prefix(3))")
    }

    @Test(arguments: ["valid", "bad-index", "changed-size"])
    @MainActor
    func readyUnlabeledAVIIsVerifiedOverRangesBeforeNativeResume(_ variant: String) async throws {
        let file = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/NativeMedia/NativeManagedIndexedAVI.avi")
        var bytes = try Data(contentsOf: file)
        if variant == "bad-index" {
            let index = try #require(bytes.range(of: Data("idx1".utf8), options: .backwards))
            bytes[index.lowerBound + 16] ^= 1
        }
        let mediaPath = "/api/external-stream/fixture/abcdef0123456789abcdef0123456789abcdef01234567"
        let origin = try NativeMediaRangeFixtureServer(media: bytes, mediaPath: mediaPath)
        defer { origin.stop() }
        let url = try origin.start()
        var issuer = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        issuer.path = ""
        let wire = ReadyServerWire(fileName: "Ready.S02E03.avi",
            fileSize: Int64(bytes.count + (variant == "changed-size" ? 17 : 0)),
            serverOrigin: try #require(issuer.string))
        let client = try await wire.client()
        let stream = try await client.resolveReadyStream(infoHash: wire.hash, preferredService: .torBox,
            mediaID: "tmdb-1234", mediaType: .series, seasonNumber: 2, episodeNumber: 3)
        #expect(stream.codec == .unknown && stream.streamURL.pathExtension.isEmpty)
        #expect(stream.streamURL == url && stream.recoveryContext?.reuseExistingTransferOnly == true)
        let selector = PlayerEngineSelector()
        try #require(selector.engineOrder(for: stream, playbackMode: .apple) == [.avPlayer])
        #expect(selector.engineOrder(for: stream, playbackMode: .ksPlayerDirect) == [.ksPlayer])
        #expect(origin.receivedRequests.isEmpty, "Routing must not consume a second trial link")

        let target = 16.24
        if variant != "valid" {
            let session = try NativeMediaVODSession(stream: stream)
            defer { session.stop() }
            if variant == "changed-size" {
                await #expect(throws: NativeStreamDeliveryIssue.fileChanged) {
                    _ = try await session.start(preparingSourceTime: target)
                }
                #expect(origin.receivedRequests.count == 1)
            } else {
                await #expect(throws: NativeAVICueCatalog.Failure.self) {
                    _ = try await session.start(preparingSourceTime: target)
                }
            }
            #expect(session.snapshot.videoEncodingAttempts == 0 && session.transportSnapshot == nil)
            #expect(origin.responseBodyByteCount > 0 && origin.responseBodyByteCount < bytes.count)
            await session.shutdown()
            #expect(wire.routes == ["bootstrap", "resolve-ready"])
            return
        }
        let prepared = try await AVPlayerEngine().prepare(stream: stream,
            remuxMatroska: selector.supportsNativeBridge(for: stream), sourceTime: target)
        let preparedBytes = origin.responseBodyByteCount
        let player = try #require(prepared.avPlayer)
        player.isMuted = true
        let item = try #require(player.currentItem as? NativeMediaVODPlayerItem)
        defer { player.replaceCurrentItem(with: nil); item.nativeMediaSession.stop() }
        #expect(item.nativeMediaSession.authoredRenditionCounts?.audio == 0)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ])
        item.add(output)
        defer { item.remove(output) }
        try await AVPlayerEngine.waitUntilItemReady(player: player, timeout: 12)
        let seek = AVPlayerSeekRequest(player: player, to: target)
        try #require(await seek.wait(timeout: .seconds(12)) == .completed)
        var display = CMTime.invalid
        var frame: CVPixelBuffer?
        let deadline = ContinuousClock.now + .seconds(8)
        while frame == nil, ContinuousClock.now < deadline {
            frame = output.copyPixelBuffer(forItemTime: player.currentTime(), itemTimeForDisplay: &display)
            if frame == nil { try await Task.sleep(for: .milliseconds(25)) }
        }
        let pixels = try #require(frame)
        #expect(player.rate == 0 && abs(display.seconds - target) <= 0.05)
        let width = CVPixelBufferGetWidth(pixels), height = CVPixelBufferGetHeight(pixels)
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        let luma: Data
        do {
            defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
            let first = try #require(CVPixelBufferGetBaseAddressOfPlane(pixels, 0))
            let stride = CVPixelBufferGetBytesPerRowOfPlane(pixels, 0)
            var data = Data()
            for row in 0..<height { data.append(first.advanced(by: row * stride).assumingMemoryBound(to: UInt8.self), count: width) }
            luma = data
        }
        #expect(Set(luma).count > 20)
        #expect(origin.receivedRequests.count > 1)
        #expect(origin.receivedRequests.first?.lowercased().contains("range: bytes=0-32767") == true)
        #expect(origin.receivedRequests.allSatisfy { $0.lowercased().contains("range: bytes=") })
        #expect(origin.receivedRequests.dropFirst().allSatisfy { $0.lowercased().contains("if-range: \"native-range-fixture\"") })
        #expect(preparedBytes < bytes.count && origin.responseBodyByteCount < bytes.count)
        #expect(wire.routes == ["bootstrap", "resolve-ready"])
        print("QA_UNLABELED_AVI target=\(target) display=\(display.seconds) width=\(width) height=\(height) prepared=\(preparedBytes) decoded=\(origin.responseBodyByteCount) source=\(bytes.count) rate=\(player.rate)")
        if let path = ProcessInfo.processInfo.environment["VPSTUDIO_OPENDML_OUTPUT"] {
            try luma.write(to: URL(fileURLWithPath: path).appendingPathComponent("ready-untagged-decoded.y"))
        }
        await AVPlayerEngine.discardPreparedSession(prepared)
    }

    @Test func anOlderServerCannotAdvertiseUnconditionalPlayFromACacheHint() async throws {
        let fixture = ReadyServerWire(capability: false)
        let client = try await fixture.client()
        let rows = try await client.search(imdbID: "tt9912001", type: .series, season: 2, episode: 3, title: nil, year: nil)
        let row = try #require(rows.first)
        #expect(row.cacheAvailability == .unknown)
        #expect(row.cachedOnService == "torbox")
        #expect(!row.isInstantPlaybackCandidate)
        #expect(SourceRowPolicy.primaryPlayAction(for: row) == .waitAndPlay)
    }

    @Test(arguments: [401, 404, 409])
    func rejectionNeverReplaysOrCallsWait(status: Int) async throws {
        let fixture = ReadyServerWire(status: status)
        let client = try await fixture.client()
        await #expect(throws: (any Error).self) {
            try await client.resolveReadyStream(infoHash: fixture.hash, preferredService: .torBox, mediaID: "tmdb-1234",
                mediaType: .series, seasonNumber: 2, episodeNumber: 3)
        }
        #expect(fixture.routes == ["bootstrap", "resolve-ready"])
    }

    @Test func higherPriorityCacheDoesNotHideTheReadyProviderOrChangeTheDownloadProvider() async throws {
        let fixture = ReadyServerWire(cachedOn: "all_debrid", readyOn: "torbox")
        let client = try await fixture.client()
        let rows = try await client.search(imdbID: "tt9912001", type: .series, season: 2, episode: 3, title: nil, year: nil)
        let row = try #require(rows.first)
        #expect(row.cachedOnService == DebridServiceType.allDebrid.rawValue)
        #expect(row.readyPlaybackServiceName == DebridServiceType.torBox.rawValue)
        #expect(SourceRowPolicy.providerLabel(for: row) == DebridServiceType.torBox.displayName)
        #expect(SourceRowPolicy.primaryPlayAction(for: row) == .play)
        let restored = try JSONDecoder().decode(TorrentResult.self, from: JSONEncoder().encode(row))
        #expect(restored == row)
        let episode = PlayerSessionRequest.NextEpisodeCandidate(episodeId: "s02e03", seasonNumber: 2,
            episodeNumber: 3, title: "Ready")
        let local = DebridManager(database: try DatabaseManager(inMemoryNamed: UUID().uuidString), secretStore: TestSecretStore())
        let stream = try await PlayerEpisodeSourceResolver(local: local, server: client)
            .resolve(restored, episode: episode, mediaId: "tmdb-1234")
        #expect(stream.recoveryContext?.preferredService == .torBox)
        #expect(fixture.routes == ["bootstrap", "tt9912001", "resolve-ready"])
    }

    @Test(arguments: ["not_cached", "unavailable"])
    func readyProviderFieldCannotOverrideAConflictingAvailability(status: String) async throws {
        let fixture = ReadyServerWire(cachedOn: "all_debrid", readyOn: "torbox", cacheStatus: status)
        let client = try await fixture.client()
        let rows = try await client.search(imdbID: "tt9912001", type: .series, season: 2, episode: 3, title: nil, year: nil)
        let row = try #require(rows.first)
        #expect(row.yawfReadyService == nil)
        #expect(SourceRowPolicy.primaryPlayAction(for: row) == .waitAndPlay)
    }

    @Test func streamsOnlyConfirmedEarlyRowsAndKeepsFinalProviderPriority() async throws {
        let (first, later) = (String(repeating: "a", count: 40), String(repeating: "b", count: 40))
        let firstRow = readyRow(first)
        let laterRow = readyRow(later)
        let body = [
            #"{"phase":"sources","rows":[\#(laterRow)],"readyPlaybackProviders":["torbox"]}"#,
            #"{"phase":"instant","rows":[\#(firstRow),\#(firstRow)],"readyPlaybackProviders":["torbox"]}"#,
            #"{"phase":"ready","rows":[\#(laterRow),\#(firstRow)],"readyPlaybackProviders":["torbox"]}"#,
        ].joined(separator: "\n") + "\n"
        let fixture = ReadyServerWire(streamingBody: body)
        let client = try await fixture.client()
        let trace = SourceBatchTrace()
        let rows = try await client.search(imdbID: "tt9912001", type: .series,
            season: 2, episode: 3, title: nil, year: nil) { await trace.record($0) }
        #expect(await trace.hashes == [[first], [later]])
        #expect(rows.map(\.infoHash) == [later, first])
        #expect(rows.allSatisfy { $0.cachedOnService == "all_debrid" && $0.readyPlaybackServiceName == "torbox" })
    }

    @Test(arguments: ["", #"{"phase":"ready","rows":[]}"#])
    func incompleteProgressiveReplyCannotCommitTheSearch(trailing: String) async throws {
        let hash = String(repeating: "a", count: 40)
        let body = #"{"phase":"sources","rows":[]}"# + "\n"
            + #"{"phase":"instant","rows":[\#(readyRow(hash))],"readyPlaybackProviders":["torbox"]}"# + "\n" + trailing
        let client = try await ReadyServerWire(streamingBody: body).client()
        let trace = SourceBatchTrace()
        await #expect(throws: YAWFStreamError.invalidResponse) {
            try await client.search(imdbID: "tt9912001", type: .series,
                season: 2, episode: 3, title: nil, year: nil) { await trace.record($0) }
        }
        #expect(await trace.hashes == [[hash]])
    }

    @Test func olderHostCanReturnJSONOnTheSameProgressiveRequest() async throws {
        let fixture = ReadyServerWire()
        let client = try await fixture.client()
        let trace = SourceBatchTrace()
        let rows = try await client.search(imdbID: "tt9912001", type: .series,
            season: 2, episode: 3, title: nil, year: nil) { await trace.record($0) }
        #expect(await trace.hashes == [[fixture.hash]])
        #expect(rows.first?.isInstantPlaybackCandidate == true)
        #expect(fixture.routes == ["bootstrap", "tt9912001"])
    }

    @Test func signingOutDuringAnEarlyBatchCannotCommitTheOldCatalog() async throws {
        let hash = String(repeating: "a", count: 40)
        let body = #"{"phase":"sources","rows":[]}"# + "\n"
            + #"{"phase":"instant","rows":[\#(readyRow(hash))],"readyPlaybackProviders":["torbox"]}"# + "\n"
            + #"{"phase":"ready","rows":[\#(readyRow(hash))],"readyPlaybackProviders":["torbox"]}"# + "\n"
        let client = try await ReadyServerWire(streamingBody: body).client()
        let trace = SourceBatchTrace()
        await #expect(throws: CancellationError.self) {
            try await client.search(imdbID: "tt9912001", type: .series,
                season: 2, episode: 3, title: nil, year: nil) { rows in
                await trace.record(rows)
                await client.clearSession()
            }
        }
        #expect(await trace.hashes == [[hash]])
    }

    private func readyRow(_ hash: String) -> String {
        #"{"result":{"infoHash":"\#(hash)","title":"Ready.S02E03.1080p.mp4"},"cachedOn":"all_debrid","readyOn":"torbox","cacheStatus":"cached"}"#
    }

    @Test func capabilityAndPersistedRecoveryKeepTheSameReadyOnlyScope() async throws {
        let fixture = ReadyServerWire()
        let client = try await fixture.client()
        let rows = try await client.search(imdbID: "tt9912001", type: .series, season: 2, episode: 3, title: nil, year: nil)
        #expect(rows.first?.isInstantPlaybackCandidate == true)
        let stream = try await client.resolveReadyStream(infoHash: fixture.hash, preferredService: .torBox,
            mediaID: "tmdb-1234", mediaType: .series, seasonNumber: 2, episodeNumber: 3)
        #expect(stream.streamURL.path.hasPrefix("/api/external-stream/fixture/"))
        #expect(stream.fileName == "Ready.S02E03.1080p.mp4")
        let original = try #require(stream.recoveryContext)
        #expect(original.reuseExistingTransferOnly == true && original.effectiveResolutionAuthority == .yawfStream)
        let restored = try JSONDecoder().decode(StreamRecoveryContext.self, from: JSONEncoder().encode(original))
        let renewed = try await client.resolveStream(from: restored)
        #expect(renewed.fileName == stream.fileName)
        #expect(renewed.recoveryContext?.reuseExistingTransferOnly == true)
        #expect(fixture.routes == ["bootstrap", "tt9912001", "resolve-ready", "resolve-ready"])
        _ = try await client.resolveStream(infoHash: fixture.hash, preferredService: .torBox,
            mediaID: "tmdb-1234", mediaType: .series, seasonNumber: 2, episodeNumber: 3)
        #expect(fixture.routes.last == "resolve")
    }
}

private actor SourceBatchTrace {
    private(set) var hashes: [[String]] = []
    private(set) var readyHashes: [[String]] = []
    private(set) var readyTitles: [[String]] = []
    func record(_ rows: [TorrentResult]) {
        hashes.append(rows.map(\.infoHash))
        let ready = rows.filter(\.isInstantPlaybackCandidate)
        readyHashes.append(ready.map(\.infoHash))
        readyTitles.append(ready.map(\.title))
    }
}

/// Intercepts only the exact selected episode route; the ready resolver still
/// runs through the ordinary ready-only fixture.
private final class YAWFEpisodeAliasWire: Sendable {
    let primaryTitle = "Bleach: Thousand-Year Blood War"
    let alternateTitle = "Bleach Sennen Kessen-hen"
    let selectedRelease = "[Fixture] Bleach.Sennen.Kessen-hen.S02E03.1080p"
    private let progress: Bool
    private let status: Int
    private let populatedPrimary: Bool
    private let withdrawsPrimary: Bool
    private let primaryCacheStatus: String
    private let alternateStatus: Int
    private let primaryReleaseOverride: String?
    private let requests = OSAllocatedUnfairLock(initialState: [String]())
    var requestedTitles: [String] { requests.withLock { $0 } }

    init(progressive: Bool, status: Int = 200, populatedPrimary: Bool = false, withdrawsPrimary: Bool = false,
         primaryCacheStatus: String = "cached", alternateStatus: Int = 200, primaryReleaseOverride: String? = nil) {
        progress = progressive
        self.status = status
        self.populatedPrimary = populatedPrimary
        self.withdrawsPrimary = withdrawsPrimary
        self.primaryCacheStatus = primaryCacheStatus
        self.alternateStatus = alternateStatus
        self.primaryReleaseOverride = primaryReleaseOverride
    }

    func respond(_ request: URLRequest) throws -> (HTTPURLResponse, Data) {
        let url = try #require(request.url)
        #expect(url.path == "/api/streams/tt14986406" && request.httpMethod == "GET")
        #expect(request.value(forHTTPHeaderField: "Cookie") == "ds_session=fixture")
        let parameters = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        func value(_ key: String) -> String? { parameters.first { $0.name == key }?.value }
        #expect(value("type") == "series" && value("season") == "2" && value("episode") == "3")
        #expect(value("year") == "2022")
        let title = try #require(value("title"))
        requests.withLock { $0.append(title) }
        #expect([primaryTitle, alternateTitle].contains(title))
        let alternate = title == alternateTitle
        let rows: [[String: Any]]
        if alternate {
            rows = [
                row("Bleach.2004.S02E03.2160p", hash: "b"),
                row("Bleach.Sennen.Kessen-hen.S02E04.2160p", hash: "c"),
                row("Bleach.Sennen.Kessen-hen.2004.S02E03.2160p", hash: "d"),
                row("[Fixture] Bleach Sennen Kessen-hen - 16 1080p", hash: "e"),
                row(selectedRelease, hash: "a"),
            ]
        } else {
            if populatedPrimary {
                let first = row(primaryReleaseOverride ?? "Bleach.Thousand-Year.Blood.War.S02E03.1080p",
                    hash: "a", cacheStatus: primaryCacheStatus)
                rows = primaryCacheStatus == "not_cached"
                    ? [first, row("Bleach.Thousand-Year.Blood.War.S02E03.2160p", hash: "f", cacheStatus: primaryCacheStatus)]
                    : [first]
            } else {
                rows = []
            }
        }
        func frame(_ phase: String?) throws -> Data {
            let visible = phase == "ready" && withdrawsPrimary && !alternate ? [] : rows
            var payload: [String: Any] = ["rows": visible, "readyPlaybackProviders": ["torbox"]]
            if let phase { payload["phase"] = phase }
            return try JSONSerialization.data(withJSONObject: payload)
        }
        let data: Data
        let useFrames = progress && status == 200
        if useFrames {
            #expect(value("progressive") == "1" && value("earlyReady") == "1")
            data = Data("{\"phase\":\"sources\",\"rows\":[]}\n".utf8) +
                (try frame("instant")) + Data("\n".utf8) + (try frame("ready")) + Data("\n".utf8)
        } else {
            data = try frame(nil)
        }
        let response = try #require(HTTPURLResponse(url: url, statusCode: alternate ? alternateStatus : status,
            httpVersion: nil, headerFields: ["Content-Type": useFrames ? "application/x-ndjson" : "application/json"]))
        return (response, data)
    }

    private func row(_ title: String, hash: String, cacheStatus: String = "cached") -> [String: Any] {
        ["result": ["infoHash": String(repeating: hash, count: 40), "title": title],
         "cachedOn": "all_debrid", "readyOn": "torbox", "cacheStatus": cacheStatus]
    }
}

@Suite("YAWF original catalog name source lookup")
@MainActor struct YAWFCatalogOriginalNameTests {
    @Test(arguments: [false, true])
    func aLaterSeasonReleaseReachesDetailAndTheReadyOnlyResolver(progressive: Bool) async throws {
        let catalog = CatalogOriginalNameWire(type: .series, progressive: progressive)
        let wire = ReadyServerWire(fileName: "Northbound.S02E03.1080p.mp4", episodeSearch: catalog.respond)
        let client = try await wire.client()
        let database = try DatabaseManager(inMemoryNamed: "original-yawf-detail-\(UUID())")
        try await database.migrate()
        let state = AppState(database: database, secretStore: TestSecretStore())
        let model = DetailViewModel(appState: state, indexerManager: StubIndexerManager(),
            debridManager: StubDebridManager(), yawfStreamProvider: client, downloadManager: StubDownloadManager())
        defer { model.cancelInFlightWork() }
        var title = MediaItem(id: "series-omdb-" + catalog.imdbID, type: .series, title: catalog.primary, year: 2021)
        title.catalogOriginalTitle = catalog.original
        model.mediaItem = title
        model.selectedSeason = 2
        let episode = Episode(id: "original-s2e3", mediaId: title.id, seasonNumber: 2, episodeNumber: 3, airDate: "2025-03-03")
        model.selectEpisode(episode)
        await model.searchTorrents()
        #expect(catalog.titles == [catalog.primary, catalog.original])
        #expect(model.torrentSearch.allResultsSnapshot.map(\.title) == [catalog.selectedRelease])
        let row = try #require(model.torrentSearch.allResultsSnapshot.first)
        #expect(row.yawfReadyService == .torBox && row.resolutionAuthority == .yawfStream)
        let stream = try await PlayerEpisodeSourceResolver(local: StubDebridManager(), server: client)
            .resolve(row, episode: .init(episode: episode), mediaId: "tmdb-1234")
        #expect(stream.recoveryContext?.reuseExistingTransferOnly == true)
        #expect(wire.routes == ["bootstrap", catalog.imdbID, catalog.imdbID, "resolve-ready"])
    }

    @Test(arguments: [false, true])
    func filmFallbackKeepsTheAuthoredYearInEarlyAndFinalRows(progressive: Bool) async throws {
        let catalog = CatalogOriginalNameWire(type: .movie, progressive: progressive)
        let wire = ReadyServerWire(episodeSearch: catalog.respond)
        let client = try await wire.client()
        let query = PlaybackSourceQuery(imdbID: catalog.imdbID, type: .movie, season: nil, episode: nil,
            title: catalog.primary, year: 2021, catalogOriginalTitle: catalog.original)
        let trace = SourceBatchTrace()
        let rows = try await PlaybackSourceSearch(local: StubIndexerManager(), server: client).search(query) {
            await trace.record($0)
        }
        #expect(catalog.titles == [catalog.primary, catalog.original])
        #expect(wire.routes == ["bootstrap", catalog.imdbID, catalog.imdbID])
        #expect(rows.map(\.title) == [catalog.selectedRelease])
        #expect(await trace.hashes == [[wire.hash]])
    }

    @Test func titleWithoutCatalogAuthorityDoesNotSendAnExtraRequest() async throws {
        let catalog = CatalogOriginalNameWire(type: .movie, progressive: false, expectsYear: false)
        let client = try await ReadyServerWire(episodeSearch: catalog.respond).client()
        let query = PlaybackSourceQuery(imdbID: catalog.imdbID, type: .movie, season: nil, episode: nil,
            title: catalog.primary, year: nil, catalogOriginalTitle: catalog.original)
        let rows = try await PlaybackSourceSearch(local: StubIndexerManager(), server: client).search(query)
        #expect(rows.isEmpty)
        #expect(catalog.titles == [catalog.primary])
    }
}

private final class CatalogOriginalNameWire: Sendable {
    let type: MediaType
    let primary = "Northbound at Night"
    let original = "北行き夜行列車"
    let imdbID = "tt29144001"
    let progressive: Bool
    let expectsYear: Bool
    private let requests = OSAllocatedUnfairLock(initialState: [String]())
    var titles: [String] { requests.withLock { $0 } }
    var selectedRelease: String { original + (type == .movie ? ".2021.1080p" : ".2025.S02E03.1080p") }

    init(type: MediaType, progressive: Bool, expectsYear: Bool = true) {
        self.type = type
        self.progressive = progressive
        self.expectsYear = expectsYear
    }

    func respond(_ request: URLRequest) throws -> (HTTPURLResponse, Data) {
        let url = try #require(request.url)
        #expect(url.host == "ready.example.test" && url.path == "/api/streams/" + imdbID)
        #expect(request.value(forHTTPHeaderField: "Cookie") == "ds_session=fixture")
        let parameters = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        func value(_ key: String) -> String? { parameters.first { $0.name == key }?.value }
        #expect(value("type") == type.rawValue && value("year") == (expectsYear ? "2021" : nil))
        #expect(value("season") == (type == .series ? "2" : nil) && value("episode") == (type == .series ? "3" : nil))
        let title = try #require(value("title"))
        requests.withLock { $0.append(title) }
        #expect([primary, original].contains(title))
        let decoys = type == .movie
            ? [original + ".2002.2160p", original + ".2160p", original + ".Behind.The.Scenes.2021.1080p"]
            : [original + ".2002.S02E03.2160p", original + ".2025.S02E04.2160p",
               original + ".Behind.The.Scenes.2025.S02E03.1080p"]
        let rows = title == original ? ([selectedRelease] + decoys).enumerated().map { index, name -> [String: Any] in
            ["result": ["infoHash": String(repeating: ["a", "b", "c", "d"][index], count: 40), "title": name],
             "readyOn": "torbox", "cacheStatus": "cached"]
        } : []
        func frame(_ phase: String?) throws -> Data {
            var payload: [String: Any] = ["rows": rows, "readyPlaybackProviders": ["torbox"]]
            if let phase { payload["phase"] = phase }
            return try JSONSerialization.data(withJSONObject: payload)
        }
        let data: Data
        if progressive {
            #expect(value("progressive") == "1" && value("earlyReady") == "1")
            data = Data("{\"phase\":\"sources\",\"rows\":[]}\n".utf8)
                + (try frame("instant")) + Data("\n".utf8) + (try frame("ready")) + Data("\n".utf8)
        } else {
            data = try frame(nil)
        }
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
            headerFields: ["Content-Type": progressive ? "application/x-ndjson" : "application/json"]))
        return (response, data)
    }
}

private final class ReadyServerWire: @unchecked Sendable {
    let hash = String(repeating: "a", count: 40)
    private let lock = NSLock()
    private var paths: [String] = []
    private let status: Int
    private let capability: Bool
    private let cachedOn: String
    private let readyOn: String?
    private let cacheStatus: String
    private let streamingBody: String?
    private let fileName: String
    private let codec: String?
    private let renewable: Bool
    private let fileSize: Int64?
    private let serverOrigin: String
    private let episodeSearch: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?
    init(status: Int = 200, capability: Bool = true, cachedOn: String = "torbox",
         readyOn: String? = nil, cacheStatus: String = "cached", streamingBody: String? = nil,
         fileName: String = "Ready.S02E03.1080p.mp4", codec: String? = nil, renewable: Bool = false,
         fileSize: Int64? = nil, serverOrigin: String = "https://ready.example.test",
         episodeSearch: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))? = nil) {
        self.status = status
        self.capability = capability
        self.cachedOn = cachedOn
        self.readyOn = readyOn
        self.cacheStatus = cacheStatus
        self.streamingBody = streamingBody
        self.fileName = fileName
        self.codec = codec
        self.renewable = renewable
        self.fileSize = fileSize
        self.serverOrigin = serverOrigin
        self.episodeSearch = episodeSearch
    }
    var routes: [String] { lock.withLock { paths } }

    func client(preferCached: Bool? = nil) async throws -> YAWFStreamClient {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let settings = SettingsManager(database: db, secretStore: TestSecretStore())
        try await settings.setBool(key: SettingsKeys.yawfStreamEnabled, value: true)
        if let preferCached { try await settings.setBool(key: SettingsKeys.preferCachedStreams, value: preferCached) }
        if serverOrigin.hasPrefix("http://127.0.0.1:") {
            try await settings.setBool(key: SettingsKeys.yawfStreamAllowInsecureHTTP, value: true)
        }
        try await settings.setString(key: SettingsKeys.yawfStreamBaseURL, value: serverOrigin)
        return YAWFStreamClient(settingsManager: settings, session: URLProtocolHarness.makeSession(handler: respond))
    }

    private func respond(_ request: URLRequest) throws -> (HTTPURLResponse, Data) {
        let url = try #require(request.url)
        let route = url.lastPathComponent
        lock.withLock { paths.append(route) }
        if url.path.hasPrefix("/api/streams/"), request.httpMethod == "GET", let episodeSearch {
            return try episodeSearch(request)
        }
        var headers = ["Content-Type": "application/json"]
        var responseCode = 200
        let body: String
        let codecField = codec.map { #","codec":"\#($0)""# } ?? ""
        switch route {
        case "bootstrap":
            headers["Set-Cookie"] = "ds_session=fixture; Path=/; Secure; HttpOnly"
            body = #"{"setupRequired":false,"session":{},"csrfToken":"fixture-csrf"}"#
        case "tt9912001":
            #expect(url.path == "/api/streams/tt9912001")
            if let streamingBody {
                let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
                #expect(query?.contains(URLQueryItem(name: "progressive", value: "1")) == true)
                #expect(query?.contains(URLQueryItem(name: "earlyReady", value: "1")) == true)
                headers["Content-Type"] = "application/x-ndjson; charset=utf-8"
                body = streamingBody
                break
            }
            let providers = capability ? #","readyPlaybackProviders":["torbox"]"# : ""
            let readyField = readyOn.map { ",\"readyOn\":\"\($0)\"" } ?? ""
            body = """
                {"rows":[{"result":{"infoHash":"\(hash)","title":"\(fileName)"\(codecField)},"cachedOn":"\(cachedOn)","cacheStatus":"\(cacheStatus)"\(readyField)}]\(providers)}
                """
        case "resolve-ready", "resolve":
            #expect(url.path == "/api/streams/\(route)" && request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: "Cookie") == "ds_session=fixture")
            #expect(request.value(forHTTPHeaderField: "x-csrf-token") == "fixture-csrf")
            // URLProtocol's data task can deliver the transmitted body as a stream.
            let bytes: Data
            if let direct = request.httpBody { bytes = direct }
            else {
                let stream = try #require(request.httpBodyStream)
                stream.open()
                defer { stream.close() }
                var buffer = [UInt8](repeating: 0, count: 1_024)
                let count = stream.read(&buffer, maxLength: buffer.count)
                #expect(count > 0 && count < 1_024)
                bytes = Data(buffer.prefix(max(0, count)))
            }
            let encoded = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            #expect(encoded["infoHash"] as? String == hash && encoded["preferredService"] as? String == "torbox")
            #expect(encoded["mediaType"] as? String == "series" && encoded["mediaId"] as? String == "tmdb-1234")
            #expect(encoded["season"] as? Int == 2 && encoded["episode"] as? Int == 3)
            responseCode = route == "resolve-ready" ? status : 200
            let sessionID = renewable ? "ready-\(routes.filter { $0 == "resolve-ready" }.count)" : "fixture"
            let size = (fileSize ?? (renewable ? 1000 : nil)).map { #","sizeBytes":\#($0)"# } ?? ""
            body = responseCode == 200
                ? #"{"stream":{"streamURL":"/api/stream/\#(sessionID)","playbackAuthorization":"Bearer abcdef0123456789abcdef0123456789abcdef01234567","fileName":"\#(fileName)","debridService":"TB"\#(codecField)\#(size)}}"#
                : #"{"error":"Fixture unavailable"}"#
        default:
            Issue.record("Unexpected request")
            responseCode = 404
            body = "{}"
        }
        let configured = try #require(URL(string: serverOrigin))
        #expect(url.host == configured.host && url.port == configured.port && url.scheme == configured.scheme)
        return (try #require(HTTPURLResponse(url: url, statusCode: responseCode, httpVersion: nil, headerFields: headers)), Data(body.utf8))
    }
}
