import SwiftUI
import Testing
@testable import VPStudio

#if os(visionOS)
import UIKit

@MainActor
@Suite("Playback Sources layout")
struct PlayerSourceChoiceVisualTests {
    #if !VPSTUDIO_SOURCE_SELECTOR_LIMITS_BASELINE
    @Test func rendersCombinedEpisodeVersions() throws {
        let current = source("Northern Lights S02E04-E06.mp4")
        let single = source("Northern Lights S02E04.mp4")
        let gap = source("Northern Lights S02E01E04E07.mp4")
        let rows = PlayerSourceChoicePolicy.menuRows(currentID: current.id,
            in: [current, single, gap], mode: .apple, scope: .standard)
        var actions = 0
        for largest in [false, true] {
            let width: CGFloat = largest ? 420 : 620
            func render(_ view: some View, name: String) throws {
                let renderer = ImageRenderer(content: view.padding(20).frame(width: width)
                    .modifier(PlayerSourceReadingSurface())
                    .environment(\.colorScheme, .dark)
                    .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large))
                renderer.scale = 2
                let picture = try #require(renderer.uiImage)
                #expect(picture.size.width == width && picture.size.height > 140)
                if let folder = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_PROGRESSIVE_OUTPUT"] {
                    let file = "episode-file-\(name)-\(largest ? "largest" : "standard").png"
                    try #require(picture.pngData()).write(to: URL(fileURLWithPath: folder).appendingPathComponent(file))
                }
            }
            try render(PlayerSourceChoiceContent(current: current, streams: [current, single, gap],
                scope: .standard, mode: .apple, errorMessage: nil, isExpanded: false,
                onSelect: { _ in actions += 1 }, onFindMore: nil, onRetry: { actions += 1 },
                sourceLimits: .confirmed(.default)), name: "list")
            try render(PlayerSourceVersionBrowser(inventory: .init(rows), mode: .apple, isExpanded: false,
                errorMessage: nil, isChecking: false, onSelect: { _ in actions += 1 },
                onFindMore: { _ in actions += 1 }, onRetry: { actions += 1 }, showsFilters: true, filter: .init()),
                name: "filters")
        }
        #expect(actions == 0)
    }

    @Test func rendersHideCombinedEpisodesStates() throws {
        let single = source("Northern Lights S02E04.mp4")
        let combined = source("Northern Lights S02E04-E06.mp4")
        let filter = PlayerSourceChoicePolicy.VersionFilter(hidesCombinedFiles: true)
        for largest in [false, true] {
            for showSingle in [false, true] {
                let rows = PlayerSourceChoicePolicy.menuRows(currentID: "absent",
                    in: showSingle ? [combined, single] : [combined], mode: .apple, scope: .standard)
                let inventory = PlayerSourceChoicePolicy.VersionInventory(rows)
                #expect(inventory.matching(filter).map(\.id) == (showSingle ? [single.id] : []))
                var actions = 0
                let width: CGFloat = largest ? 420 : 620
                let view = PlayerSourceVersionBrowser(inventory: inventory, mode: .apple, isExpanded: false,
                    errorMessage: nil, isChecking: false, onSelect: { _ in actions += 1 }, onFindMore: { _ in actions += 1 },
                    onRetry: { actions += 1 }, showsFilters: true, filter: filter)
                    .padding(20)
                    .frame(width: width)
                    .modifier(PlayerSourceReadingSurface())
                    .environment(\.colorScheme, .dark)
                    .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                let picture = try #require(renderer.uiImage)
                #expect(picture.size.width == width && picture.size.height > 140)
                #expect(actions == 0)
                if let folder = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_PROGRESSIVE_OUTPUT"] {
                    let file = "episode-file-\(showSingle ? "filtered" : "empty")-\(largest ? "largest" : "standard").png"
                    try #require(picture.pngData()).write(to: URL(fileURLWithPath: folder).appendingPathComponent(file))
                }
            }
        }
    }

    @Test(arguments: ["windowed", "expanded-large", "checking-expanded", "checking-windowed", "refused-windowed-large",
                      "short-copy-large", "failed", "engine-error", "route-choices", "route-choices-large", "direct-choices"])
    func rendersRealSourceChoicesWithoutActivatingAPlaybackAction(variant: String) throws {
        let checking = variant.hasPrefix("checking-")
        let expanded = variant == "expanded-large" || variant == "checking-expanded"
        let refused = variant == "refused-windowed-large"
        let shortCopy = variant == "short-copy-large"
        let failed = variant == "failed"
        let engineError = variant == "engine-error"
        let largest = expanded || refused || shortCopy || variant == "route-choices-large"
        let routes = variant.hasPrefix("route-choices") || variant == "direct-choices"
        let width: CGFloat = largest ? 420 : 620
        let samePrefix = "Northern Lights The Last Winter Expedition 2160p HEVC HDR Restored Edition"
        let current = source("Northern Lights Current Version.mp4")
        let options = routes ? [current, source("Northern Lights Half SBS 3D.mp4"),
            source("Northern Lights 2D Master.mkv"), source("Northern Lights Legacy Edition.avi")] : [
            current,
            source("\(samePrefix) Festival Cut.mp4"),
            source("\(samePrefix) Broadcast Cut.mp4"),
            source("Northern Lights Legacy Edition.avi"),
        ]
        var actionCount = 0
        let error = shortCopy ? PlayerSourcePositionMismatch(requested: 18.5, duration: 12).sourceSwitchMessage
            : (refused ? "Apple's player couldn’t verify this download’s seek index. Your video hasn’t changed."
                : (failed ? "The selected stream expired. Your video hasn’t changed." : nil))
        let content = PlayerSourceChoiceContent(current: current, streams: engineError ? [current] : options,
            scope: .standard, mode: expanded || engineError ? nil : variant == "direct-choices" ? .ksPlayerDirect : .apple,
            errorMessage: engineError ? "Couldn’t load your playback engine." : nil,
            currentSourceFailed: failed, isExpanded: expanded,
            activeEngine: engineError ? nil : (expanded ? .avPlayer : .ksPlayer),
            onSelect: { _ in actionCount += 1 }, onFindMore: expanded ? nil : { _ in actionCount += 1 },
            onRetry: { actionCount += 1 },
            isCheckingSelection: checking, sourceLimits: .confirmed(.default)).padding(20)
        let surface = Group {
            if checking || error != nil {
                ScrollView { content }
                    .modifier(PlayerSourceCheckInset(cancel: checking ? { actionCount += 1 } : nil,
                        failure: error.map { .init(message: $0, dismiss: { actionCount += 1 }) }))
                    .frame(height: largest ? 520 : 360)
            } else {
                content
            }
        }
            .frame(width: width)
            .modifier(PlayerSourceReadingSurface())
            .environment(\.colorScheme, .dark)
        .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
        let renderer = ImageRenderer(content: surface)
        renderer.scale = 2
        let picture = try #require(renderer.uiImage)
        #expect(picture.size.width == width && picture.size.height > 100)
        #expect(actionCount == 0)
        if let folder = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_PROGRESSIVE_OUTPUT"] {
            let png = try #require(picture.pngData())
            try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("sources-\(variant).png"))
        }
        print("SOURCE_CHOICES \(variant) width=\(picture.size.width) height=\(picture.size.height)")
    }

    @Test func sourceReadingSurfaceDoesNotPickUpChangingBackdropColors() throws {
        let current = source("Northern Lights Current Version.mp4")
        let choices = PlayerSourceChoiceContent(current: current, streams: [current],
            scope: .standard, mode: .apple, errorMessage: nil, isExpanded: false, activeEngine: .ksPlayer,
            onSelect: { _ in }, onFindMore: { _ in }, onRetry: {})
            .padding(VPSpace.normal)
            .frame(width: 620, height: 436, alignment: .topLeading)

        func screenshot(backdrop: Color, usesReadingSurface: Bool) throws -> Data {
            let pane = Group {
                if usesReadingSurface { choices.modifier(PlayerSourceReadingSurface()) }
                else { choices.foregroundStyle(VPColor.textPrimary) }
            }
            .background(backdrop)
            .environment(\.colorScheme, .dark)
            let renderer = ImageRenderer(content: pane)
            renderer.scale = 1
            return try #require(renderer.uiImage?.pngData())
        }

        let magenta = Color(red: 1, green: 0, blue: 1)
        let lime = Color(red: 0.2, green: 1, blue: 0)
        let oldMagenta = try screenshot(backdrop: magenta, usesReadingSurface: false)
        let oldLime = try screenshot(backdrop: lime, usesReadingSurface: false)
        let newMagenta = try screenshot(backdrop: magenta, usesReadingSurface: true)
        let newLime = try screenshot(backdrop: lime, usesReadingSurface: true)
        #expect(oldMagenta != oldLime)
        #expect(newMagenta == newLime)

        if let folder = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_PROGRESSIVE_OUTPUT"] {
            let root = URL(fileURLWithPath: folder)
            for (name, data) in [("source-backdrop-control-magenta", oldMagenta), ("source-backdrop-control-lime", oldLime),
                                 ("source-backdrop-clean-magenta", newMagenta), ("source-backdrop-clean-lime", newLime)] {
                try data.write(to: root.appendingPathComponent(name + ".png"))
            }
        }
    }

    @Test(arguments: [false, true])
    func roomOffersReadySearchWithoutAnotherQueuedVersion(atLargestText: Bool) throws {
        let current = source("Northern Lights Current Version.mp4")
        let width: CGFloat = 464 // Narrow 520-point room deck minus its two side gutters.
        let size: DynamicTypeSize = atLargestText ? .accessibility5 : .large
        var actions = 0
        let choices = PlayerSourceChoiceContent(current: current, streams: [current],
            scope: .standard, mode: .apple, errorMessage: nil, isExpanded: false,
            onSelect: { _ in actions += 1 }, onFindMore: { _ in actions += 1 }, onRetry: { actions += 1 },
            findsSourcesInPlayer: true)
        let target = MediaPreview(id: "tt1234567", type: .series, title: "Northern Lights",
            posterPath: nil, episodeId: "s2e4", seasonNumber: 2, episodeNumber: 4, episodeTitle: "The Last Winter Expedition")
        let heading = PlayerReadySourceFinderHeading(preview: target, isExpanded: false, isRoom: true)
        func render(_ view: some View, _ name: String) throws {
            let renderer = ImageRenderer(content: view.padding(VPSpace.normal)
                .frame(width: width, alignment: .leading)
                .modifier(PlayerSourceReadingSurface())
                .environment(\.colorScheme, .dark)
                .environment(\.dynamicTypeSize, size))
            renderer.scale = 2
            let picture = try #require(renderer.uiImage)
            #expect(picture.size.width == width && picture.size.height > 100)
            if let folder = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_PROGRESSIVE_OUTPUT"] {
                try #require(picture.pngData()).write(to: URL(fileURLWithPath: folder)
                    .appendingPathComponent("room-\(name)-\(atLargestText ? "largest" : "standard").png"))
            }
        }
        try render(choices, "only-version")
        try render(heading, "ready-heading")
        #expect(actions == 0)
    }

    @Test(arguments: [false, true])
    func readyFinderShowsATrueCurrentVersionAndDoesNotOfferTransfersOnFailure(atLargestText: Bool) throws {
        let row = Fixtures.torrent(hash: String(repeating: "a", count: 40),
            title: "Northern Lights 1080p H.264", cached: true)
        let current = source("Northern Lights.mp4")
        let error = "The ready link took too long. Your video hasn’t changed."
        let width: CGFloat = atLargestText ? 420 : 620
        let size: DynamicTypeSize = atLargestText ? .accessibility5 : .large
        var activations = 0
        let duplicate = PlayerReadySourceFinderRow(source: row, isOpening: false,
            isSelected: false, restriction: nil, currentVersion: .init(stream: current, hasFailed: false)) {
                activations += 1
            }
        let finderFailure = ScrollView {
            PlayerReadySourceFinderRow(source: row, isOpening: false,
                isSelected: true, restriction: nil) { activations += 1 }
        }
        .modifier(PlayerSourceCheckInset(cancel: nil, failure: .init(message: error,
            retry: { activations += 1 }, dismiss: { activations += 1 })))
        .frame(height: atLargestText ? 520 : 330)
        let detailFailure = TorrentResultRow(torrent: row, isPlayerOpening: .constant(false),
            playerOpeningError: .constant(error), isActivePlay: true, openingAction: .play,
            playbackRestriction: nil, onPlay: { _ in activations += 1 }, onDownload: {})

        func render(_ view: some View, _ kind: String) throws {
            let renderer = ImageRenderer(content: view.frame(width: width, alignment: .leading)
                .modifier(PlayerSourceReadingSurface()).environment(\.colorScheme, .dark)
                .environment(\.dynamicTypeSize, size))
            renderer.scale = 2
            let image = try #require(renderer.uiImage)
            #expect(image.size.width == width && image.size.height >= VPSpace.minTapTarget)
            if let folder = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_PROGRESSIVE_OUTPUT"] {
                let name = "ready-current-\(kind)-\(atLargestText ? "largest" : "standard").png"
                try #require(image.pngData()).write(to: URL(fileURLWithPath: folder).appendingPathComponent(name))
            }
        }
        try render(duplicate, "duplicate")
        try render(finderFailure, "finder-failure")
        try render(detailFailure, "detail-failure")
        #expect(activations == 0)
    }

    @Test(arguments: ["match", "unavailable", "no-match-large", "expanded-filter", "expanded-filter-empty-large"])
    func rendersTheExactMatchOrRecoveryWithoutLeavingThePlayer(variant: String) throws {
        let largest = variant.hasSuffix("-large")
        let expanded = variant == "unavailable"
        let filtersExpanded = variant.hasPrefix("expanded-filter")
        let width: CGFloat = largest ? 420 : 620
        let current = source("Northern Lights Current Version.mp4")
        var match = source("Northern Lights Extended Festival Cut.mp4")
        match.quality = .hd1080p
        let other = source("Northern Lights Broadcast Cut.mp4")
        let unsupported = source("Northern Lights Legacy Edition.avi")
        let stereo = source("Northern Lights Half SBS 3D.mp4")
        let rows = PlayerSourceChoicePolicy.menuRows(currentID: current.id,
            in: [current, other, unsupported, match, stereo], mode: .apple, scope: .standard,
            requiresAppleExpanded: expanded)
        let filter = PlayerSourceChoicePolicy.VersionFilter(
            name: variant == "expanded-filter-empty-large" ? "Half SBS" : largest ? "French Dub" : expanded ? "Legacy Edition" : "festival",
            resolution: filtersExpanded ? nil : expanded ? .uhd4k : .hd1080p,
            onlyExpandedCandidates: filtersExpanded)
        var actions = 0
        let browser = PlayerSourceVersionBrowser(inventory: .init(rows), mode: .apple, isExpanded: expanded,
            errorMessage: nil, isChecking: false,
            onSelect: { _ in actions += 1 }, onFindMore: expanded ? nil : { _ in actions += 1 }, onRetry: { actions += 1 },
            showsFilters: true, filter: filter)
            .padding(20)
            .frame(width: width)
            .modifier(PlayerSourceReadingSurface())
            .environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
        let renderer = ImageRenderer(content: browser)
        renderer.scale = 2
        let picture = try #require(renderer.uiImage)
        #expect(picture.size.width == width && picture.size.height > 140)
        #expect(actions == 0)
        if let folder = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_PROGRESSIVE_OUTPUT"] {
            let png = try #require(picture.pngData())
            try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("versions-\(variant).png"))
        }
    }

    @Test(arguments: ["filtered", "no-match", "checking-unconfirmed"], [false, true])
    func readyFinderRendersTheFiltersAndTheirRecoveryInPlace(state: String, largest: Bool) throws {
        let rows = [
            Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Festival Dual Audio 720p",
                quality: .hd720p, codec: .h264, cached: true),
            Fixtures.torrent(hash: String(repeating: "b", count: 40), title: "Broadcast 4K",
                quality: .uhd4k, codec: .h265, cached: true),
            Fixtures.torrent(hash: String(repeating: "c", count: 40), title: "Festival Dub 720p",
                quality: .hd720p, codec: .h264)
        ]
        let search = TorrentSearchState()
        search.beginPickerPresentation()
        let name = state == "filtered" ? "Dual Audio" : state == "no-match" ? "Extended" : "Dub"
        PlayerReadySourceSearchRefinements(.init(name: name, resolution: .hd720p)).apply(to: search)
        search.setSearchResults(rows, initialBatchSize: 1)
        #expect(search.results.map(\.id) == (state == "filtered" ? [rows[0].id] : []))
        let width: CGFloat = largest ? 420 : 620
        var actions = 0
        let view = VStack(alignment: .leading, spacing: VPSpace.normal) {
            PlayerReadySourceFinderHeading(preview: .init(id: "tt1234567", type: .series,
                title: "Northern Lights", seasonNumber: 2, episodeNumber: 4), isExpanded: true)
            PlayerReadySourceFinderRefinements(search: search)
            if let match = search.results.first {
                PlayerReadySourceFinderRow(source: match, isOpening: false,
                    isSelected: false, restriction: nil) { actions += 1 }
            } else {
                PlayerReadySourceFinderEmpty(isRefined: true, canRecheck: state == "checking-unconfirmed",
                    clearFilters: { actions += 1 }, recheck: { actions += 1 }, searchAgain: { actions += 1 })
            }
        }
        .padding(20)
        .frame(width: width, alignment: .leading)
        .modifier(PlayerSourceReadingSurface())
        .environment(\.colorScheme, .dark)
        .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.uiImage)
        #expect(image.size.width == width && image.size.height > 150 && actions == 0)
        if let folder = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_PROGRESSIVE_OUTPUT"] {
            let file = "ready-filter-\(state)-\(largest ? "ax5" : "std").png"
            try #require(image.pngData()).write(to: URL(fileURLWithPath: folder).appendingPathComponent(file))
        }
    }

    #endif

    @Test func readySearchStaysVisibleWhenSavedLimitsHideEveryOnlineAlternative() throws {
        let current = source("North Shore · Current Version.mp4")
        let excluded = source("North Shore · Alternate 4K Master.mp4")
        let queue = [current, excluded]
        let rows = PlayerSourceChoicePolicy.menuRows(currentID: current.id, in: queue, mode: .apple, scope: .standard)
        #expect(rows.count == 1 && rows[0].route.canSelect)
        var actions = 0
        #if VPSTUDIO_SOURCE_SELECTOR_LIMITS_BASELINE
        let visible = rows
        let content = PlayerSourceChoiceContent(current: current, streams: queue, scope: .standard, mode: .apple,
            errorMessage: nil, isExpanded: false, activeEngine: .avPlayer, onSelect: { _ in actions += 1 },
            onFindMore: { _ in actions += 1 }, onRetry: { actions += 1 }, findsSourcesInPlayer: true)
        #else
        var limits = SourceFilterOptions.default
        limits.dataSaverEnabled = true
        let state: PlayerSourceChoicePolicy.QueuedSourceLimits.ReadState = .confirmed(limits)
        let visible = PlayerSourceChoicePolicy.QueuedSourceLimits.VisibleVersions(rows: rows, scope: .standard, state: state).rows
        let content = PlayerSourceChoiceContent(current: current, streams: queue, scope: .standard, mode: .apple,
            errorMessage: nil, isExpanded: false, activeEngine: .avPlayer, onSelect: { _ in actions += 1 },
            onFindMore: { _ in actions += 1 }, onRetry: { actions += 1 }, findsSourcesInPlayer: true, sourceLimits: state)
        #endif
        #expect(visible.isEmpty)
        for size: DynamicTypeSize in [.large, .accessibility5] {
            try renderLimits(content, as: "all-hidden", textSize: size)
        }
        #expect(actions == 0)
    }

    #if !VPSTUDIO_SOURCE_SELECTOR_LIMITS_BASELINE
    @Test func sourceLimitVisibilityPreservesTheCurrentLocalAndEligibleVersions() throws {
        typealias Limits = PlayerSourceChoicePolicy.QueuedSourceLimits
        let current = source("Current 4K.mp4")
        let excluded = source("Online 4K.mp4")
        var allowed = source("Online 720p.mp4")
        allowed.quality = .hd720p
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("stored-source-\(UUID()).mp4")
        try Data("file-existence stub; not media".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        var local = source("Saved 4K.mp4").withStreamURL(file)
        local.debridService = "local"
        let queue = [current, excluded, allowed, local]
        let rows = PlayerSourceChoicePolicy.menuRows(currentID: current.id, in: queue, mode: .apple, scope: .standard)
        var limits = SourceFilterOptions.default
        limits.dataSaverEnabled = true
        let accepted = Limits.VisibleVersions(rows: rows, scope: .standard, state: .confirmed(limits))
        #expect(accepted.rows.map(\.id) == [allowed.id, local.id])
        #expect(accepted.notice == .hidden(count: 1))
        let allSelectable = accepted.rows.allSatisfy(\.route.canSelect)
        #expect(allSelectable)
        let checking = Limits.VisibleVersions(rows: rows, scope: .standard, state: .checking)
        #expect(checking.rows.map(\.id) == [local.id] && checking.notice == .checking)
        let unavailable = Limits.VisibleVersions(rows: rows, scope: .standard, state: .unavailable)
        #expect(unavailable.rows.map(\.id) == [local.id] && unavailable.notice == .unavailable)
        let localRows = PlayerSourceChoicePolicy.menuRows(currentID: current.id, in: queue, mode: .apple, scope: .downloadsOnly)
        let downloads = Limits.VisibleVersions(rows: localRows, scope: .downloadsOnly, state: .unavailable)
        #expect(downloads.rows.map(\.id) == [local.id] && downloads.notice == nil)
        var effects = 0
        let variants: [(Limits.ReadState, String)] = [(.checking, "checking"), (.unavailable, "retry"), (.confirmed(limits), "mixed")]
        for (state, name) in variants {
            let content = PlayerSourceChoiceContent(current: current, streams: queue, scope: .standard, mode: nil,
                errorMessage: nil, isExpanded: true, activeEngine: .avPlayer, onSelect: { _ in effects += 1 },
                onFindMore: { _ in effects += 1 }, onRetry: { effects += 1 }, findsSourcesInPlayer: true,
                sourceLimits: state, onRetrySourceLimits: { effects += 1 })
            try renderLimits(content, as: name, textSize: .accessibility5)
        }
        #expect(effects == 0)
    }

    @Test func queuedLimitsRefreshRejectsAnEarlierReplyAndRecoversFromReadFailure() async throws {
        typealias Limits = PlayerSourceChoicePolicy.QueuedSourceLimits
        let preference = Limits.Preference()
        #expect(preference.state == .checking)
        let (began, signal) = AsyncStream<Void>.makeStream()
        let (work, release) = AsyncStream<Void>.makeStream()
        defer { signal.finish(); release.finish() }
        let older = Task { @MainActor in
            await preference.refresh {
                signal.yield(())
                for await _ in work { break }
                return .default
            }
        }
        var started = began.makeAsyncIterator()
        _ = await started.next()
        let previousRevision = preference.revision
        preference.invalidate()
        #expect(preference.revision != previousRevision && preference.state == .checking)
        var saved = SourceFilterOptions.default
        saved.dataSaverEnabled = true
        await preference.refresh { saved }
        release.yield(())
        await older.value
        #expect(preference.state == .confirmed(saved))
        preference.invalidate()
        await preference.refresh { throw URLError(.cannotLoadFromNetwork) }
        #expect(preference.state == .unavailable)
        preference.invalidate()
        await preference.refresh { .default }
        #expect(preference.state == .confirmed(.default))
    }

    @Test func sharedSourceListUpdatesFromItsOwnSettingsButKeepsTheCommitCheck() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let folder = root.appendingPathComponent("VPStudio/Views/Windows/Player")
        let list = try String(contentsOf: folder.appendingPathComponent("PlayerSourceChoiceList.swift"), encoding: .utf8)
        let end = try #require(list.range(of: "struct PlayerSavedMovieVersionsAccess"))
        let prefix = list[..<end.lowerBound]
        #expect(prefix.contains("publisher(for: .sourceFilterOptionsDidChange)"))
        #expect(prefix.contains("(notification.object as? SettingsManager) === settings"))
        #expect(prefix.contains("await sourceLimits.refresh { try await SourceFilterOptions.load(settings: settings) }"))
        #expect(prefix.contains("guard sourceLimits.state.shows(row.stream, scope: scope) else { return }"))
        #expect(prefix.contains("sourceLimits: sourceLimits.state, onRetrySourceLimits: { sourceLimits.invalidate() }"))
        let player = try String(contentsOf: folder.appendingPathComponent("PlayerView.swift"), encoding: .utf8)
        #expect(player.contains("try await confirmWindowedSourceCommit(stream, mode: confirmedMode, scope: request.context.scope,\n                        ownsChoice: ownsChoice)"))
        #expect(player.contains("try await confirmQueuedSourceLimits(live, scope: playbackScope, ownsChoice: isCurrent)"))
    }
    #endif

    private func renderLimits(_ content: some View, as name: String, textSize: DynamicTypeSize) throws {
        let width: CGFloat = textSize.isAccessibilitySize ? 464 : 620
        let renderer = ImageRenderer(content: content.padding(VPSpace.normal)
            .frame(width: width, alignment: .topLeading).modifier(PlayerSourceReadingSurface())
            .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, textSize))
        renderer.scale = 2
        let picture = try #require(renderer.uiImage)
        #expect(picture.size.width == width && picture.size.height > 105)
        if let folder = ProcessInfo.processInfo.environment["VPSTUDIO_SOURCE_SELECTOR_LIMITS_RENDER"] {
            let file = "\(name)-\(textSize.isAccessibilitySize ? "largest" : "regular").png"
            try #require(picture.pngData()).write(to: URL(fileURLWithPath: folder).appendingPathComponent(file))
        }
    }

    private func source(_ name: String) -> StreamInfo {
        StreamInfo(streamURL: URL(string: "https://fixture.invalid/opaque")!,
            quality: .uhd4k, codec: .h264, audio: .aac, source: .webDL, hdr: .sdr,
            fileName: name, sizeBytes: 3_221_225_472, debridService: "torbox")
    }
}
#endif
