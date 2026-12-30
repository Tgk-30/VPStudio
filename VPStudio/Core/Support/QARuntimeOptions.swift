import Foundation

struct QADebridFixture: Sendable, Equatable {
    /// One more cached hash with its own link and file name, so a session can
    /// walk a series (VPSTUDIO_QA_DEBRID_FIXTURE_HASHES).
    struct File: Sendable, Equatable {
        var hash: String
        var streamURL: URL
        var fileName: String
    }

    var hash: String
    var serviceType: DebridServiceType
    var streamURLs: [URL]
    var fileName: String
    var moreFiles: [File] = []

    func file(for hash: String) -> File? {
        moreFiles.first { $0.hash == hash }
    }
}

/// Lightweight QA runtime switches used only for simulator/manual validation flows.
enum QARuntimeOptions {
    enum DownloadAction: String {
        case enqueueControlledSample
        case cancelFirstActive
        case retryFirstFailed
        case removeFirst
        case removeFirstGroup
        case playFirstCompleted
        case resumeDownload
        case playNextDownload
    }

    struct EnvironmentSnapshot: Sendable {
        var values: [String: String]

        init(_ values: [String: String] = ProcessInfo.processInfo.environment) {
            self.values = values
        }

        /// Trace switches only write lines (`QAResponsivenessTrace`). They must
        /// not change what the app does, so a launch that carries nothing else
        /// is an ordinary launch, not a QA launch. The test commands' hang limit is
        /// here for the same reason: tests must see the app as it normally is.
        /// So are the AV1 decoder choices: they change which decoder makes the
        /// pictures, never what the viewer can do, and a film compared on two
        /// headsets must open as it does for a viewer.
        static let traceOnlyKeys: Set<String> = [
            QAResponsivenessTrace.hangVariable, QAResponsivenessTrace.frameVariable, QAResponsivenessTrace.launchVariable,
            QAResponsivenessTrace.hangAbortVariable, av1DecoderVariable, av1FailAfterVariable, redrawCausesVariable,
            playerPushRenewedVariable,
        ]
        static let av1DecoderVariable = "VPSTUDIO_QA_AV1_DECODER"
        static let av1FailAfterVariable = "VPSTUDIO_QA_AV1_FAIL_AFTER"
        static let redrawCausesVariable = "VPSTUDIO_QA_REDRAW_CAUSES"
        static let playerPushRenewedVariable = "VPSTUDIO_QA_PLAYER_PUSH_RENEWED"

        var isQAEnabled: Bool {
            values.keys.contains { key in
                let name = key.hasPrefix("SIMCTL_CHILD_") ? String(key.dropFirst("SIMCTL_CHILD_".count)) : key
                return name.hasPrefix("VPSTUDIO_QA_") && !Self.traceOnlyKeys.contains(name)
            }
        }

        func value(_ key: String) -> String? {
            values[key] ?? values["SIMCTL_CHILD_\(key)"]
        }

        func bool(_ key: String) -> Bool {
            guard let value = value(key)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased() else {
                return false
            }
            return ["1", "true", "yes", "on"].contains(value)
        }

        func string(_ key: String) -> String? {
            guard let value = value(key)?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
                return nil
            }
            return value
        }

        func double(_ key: String) -> Double? {
            guard let value = value(key)?
                .trimmingCharacters(in: .whitespacesAndNewlines) else {
                return nil
            }
            return Double(value)
        }

        func stringList(_ key: String) -> [String] {
            guard let value = value(key) else { return [] }
            return value
                .split(whereSeparator: { $0 == "," || $0 == "\n" })
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
    }

    #if DEBUG
    static let environment = EnvironmentSnapshot()
    #else
    // Release navigation and playback must come from the viewer, not a
    // fixture environment left behind by a simulator or launch scheme.
    static let environment = EnvironmentSnapshot([:])
    #endif

    static let isEnabled = environment.isQAEnabled

    /// Whether a title page holds back what it does by itself in ordinary use:
    /// the automatic source search and the action the page was opened with.
    /// QA launches hold them back so a scripted check starts from a still
    /// page. `VPSTUDIO_QA_REAL_FLOW=1` keeps them, for a start-to-finish
    /// session that has to behave as the app does for its owner.
    static func holdsTitlePageActions(in snapshot: EnvironmentSnapshot) -> Bool {
        snapshot.isQAEnabled && !snapshot.bool("VPSTUDIO_QA_REAL_FLOW")
    }

    static let holdsTitlePageActions = holdsTitlePageActions(in: environment)

    private static func env(_ key: String) -> String? {
        environment.value(key)
    }

    private static func bool(_ key: String) -> Bool {
        environment.bool(key)
    }

    private static func string(_ key: String) -> String? {
        environment.string(key)
    }

    private static func double(_ key: String) -> Double? {
        environment.double(key)
    }

    private static func stringList(_ key: String) -> [String] {
        environment.stringList(key)
    }

    static let initialTab: SidebarTab? = {
        guard let rawValue = string("VPSTUDIO_QA_INITIAL_TAB")?.lowercased() else { return nil }
        return SidebarTab.allCases.first {
            $0.rawValue.lowercased() == rawValue || String(describing: $0).lowercased() == rawValue
        }
    }()

    static func absoluteURL(from value: String) -> URL? {
        publicMediaURL(from: value)
    }

    static func publicMediaURL(from value: String) -> URL? {
        // QA harness: allow local file:// URLs so on-simulator playback tests can
        // exercise the engines (esp. KSPlayer's FFmpeg path) against a bundled/
        // pushed local file, without depending on flaky public hosts or ATS.
        // Gated on QA mode: outside a QA session this reduces to the production
        // direct-stream boundary (HTTPS public hosts only), so the file://
        // affordance can never widen the attack surface in a shipped build.
        if isEnabled, value.hasPrefix("file://"), let fileURL = URL(string: value), fileURL.isFileURL {
            return fileURL
        }
        guard let normalized = TorrentResult.normalizedDirectStreamURLString(value) else {
            return nil
        }
        return URL(string: normalized)
    }

    static func sampleURLs(from snapshot: EnvironmentSnapshot) -> [URL] {
        #if DEBUG && targetEnvironment(simulator)
        if snapshot.bool("VPSTUDIO_QA_FUNCTIONAL_FIXTURE"), snapshot.bool("VPSTUDIO_QA_LOCAL_HTTP_MEDIA"),
           let raw = snapshot.string("VPSTUDIO_QA_SAMPLE_URL"), let url = URL(string: raw),
           url.scheme == "http", url.host == "127.0.0.1", url.port != nil,
           ["/native", "/compatibility"].contains(url.path),
           url.user == nil, url.password == nil, url.query == nil, url.fragment == nil {
            // Exercise a second independent range server with the same silent asset.
            if let rawPort = snapshot.string("VPSTUDIO_QA_ALTERNATE_RANGE_PORT"),
               let port = UInt16(rawPort), port > 1024, String(port) == rawPort,
               let first = url.port, (1025...65535).contains(first), first != Int(port),
               raw == "http://127.0.0.1:\(first)\(url.path)",
               let alternate = URL(string: "http://127.0.0.1:\(port)\(url.path)") {
                return [url, alternate]
            }
            return [url]
        }
        #endif
        let configured = snapshot.stringList("VPSTUDIO_QA_SAMPLE_URLS").compactMap(publicMediaURL(from:))
        if !configured.isEmpty {
            return configured
        }
        if let sampleURL = snapshot.value("VPSTUDIO_QA_SAMPLE_URL").flatMap(publicMediaURL(from:)) {
            return [sampleURL]
        }
        return []
    }

    static func debridFixture(from snapshot: EnvironmentSnapshot) -> QADebridFixture? {
        guard let hash = snapshot.string("VPSTUDIO_QA_DEBRID_FIXTURE_HASH")?.lowercased() else {
            return nil
        }

        let streamURLs = snapshot.stringList("VPSTUDIO_QA_DEBRID_FIXTURE_URLS").compactMap(publicMediaURL(from:))
        guard !streamURLs.isEmpty else { return nil }

        let serviceType = snapshot.string("VPSTUDIO_QA_DEBRID_FIXTURE_SERVICE")
            .flatMap(DebridServiceType.init(rawValue:)) ?? .realDebrid
        let configuredFileName = snapshot.string("VPSTUDIO_QA_DEBRID_FIXTURE_FILE_NAME")
        let fileName = configuredFileName ?? "QA.Debrid.\(hash.prefix(8)).mp4"

        // More hashes, in list order: the n-th takes the (n+1)-th link (the last
        // link repeats) and the n-th name of FILE_NAMES, or else FILE_NAME.
        let names = (snapshot.value("VPSTUDIO_QA_DEBRID_FIXTURE_FILE_NAMES") ?? "")
            .split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        var moreFiles: [QADebridFixture.File] = []
        for (index, raw) in snapshot.stringList("VPSTUDIO_QA_DEBRID_FIXTURE_HASHES").enumerated() {
            let extra = raw.lowercased()
            guard extra.count == 40, extra.allSatisfy(\.isHexDigit), extra != hash,
                  !moreFiles.contains(where: { $0.hash == extra }) else { continue }
            let name = index < names.count && !names[index].isEmpty ? names[index]
                : configuredFileName ?? "QA.Debrid.\(extra.prefix(8)).mp4"
            moreFiles.append(.init(hash: extra, streamURL: streamURLs[min(index + 1, streamURLs.count - 1)],
                                   fileName: name))
        }

        return QADebridFixture(
            hash: hash,
            serviceType: serviceType,
            streamURLs: streamURLs,
            fileName: fileName,
            moreFiles: moreFiles
        )
    }

    static func syntheticTorrent(from snapshot: EnvironmentSnapshot) -> TorrentResult? {
        // "0" keeps the debrid fixture but lets the title page search for itself
        // (a loopback indexer answers it).
        guard snapshot.string("VPSTUDIO_QA_SYNTHETIC_TORRENT") != "0",
              let fixture = debridFixture(from: snapshot) else { return nil }

        var torrent = TorrentResult.fromSearch(
            infoHash: fixture.hash,
            title: snapshot.string("VPSTUDIO_QA_SYNTHETIC_TORRENT_TITLE") ?? fixture.fileName,
            sizeBytes: 1_500_000_000,
            seeders: 42,
            leechers: 3,
            indexerName: "QA Debrid Fixture"
        )
        torrent.isCached = true
        torrent.cachedOnService = fixture.serviceType.rawValue
        return torrent
    }

    static func testScreenRawValue(from snapshot: EnvironmentSnapshot) -> String? {
        snapshot.string("VPSTUDIO_QA_TEST_SCREEN")
    }

    static func selectedTab(from snapshot: EnvironmentSnapshot) -> SidebarTab? {
        guard let rawValue = snapshot.string("VPSTUDIO_QA_SELECTED_TAB") else { return nil }
        switch normalizedNavigationValue(rawValue) {
        case "discover": return .discover
        case "search", "explore": return .search
        case "library": return .library
        case "downloads": return .downloads
        case "environments", "environment": return .environments
        case "settings": return .settings
        default:
            return SidebarTab.allCases.first { normalizedNavigationValue($0.rawValue) == normalizedNavigationValue(rawValue) }
        }
    }

    static func navigationLayout(from snapshot: EnvironmentSnapshot) -> NavigationLayout? {
        guard let rawValue = snapshot.string("VPSTUDIO_QA_NAVIGATION_LAYOUT") else { return nil }
        switch normalizedNavigationValue(rawValue) {
        case "bottom", "bottomtab", "bottomtabs", "bottomtabbar", "tabbar", "tabs":
            return .bottomTabBar
        case "sidebar", "leftsidebar", "side":
            return .leftSidebar
        default:
            return NavigationLayout(rawValue: rawValue)
        }
    }

    /// Home stays mounted behind another tab (`BrowserHomeRetention`) unless a QA
    /// launch says `VPSTUDIO_QA_KEEP_HOME=0`, so one build can be driven both ways.
    static func keepsHomeMounted(from snapshot: EnvironmentSnapshot) -> Bool {
        snapshot.value("VPSTUDIO_QA_KEEP_HOME")?.trimmingCharacters(in: .whitespacesAndNewlines) != "0"
    }

    /// A pressed tab is marked first and its page follows a turn later (`BrowserPageFollow`)
    /// unless a QA launch says `VPSTUDIO_QA_PAGE_FOLLOWS_PRESS=0`, for a comparison on one build.
    static func pageFollowsPress(from snapshot: EnvironmentSnapshot) -> Bool {
        snapshot.value("VPSTUDIO_QA_PAGE_FOLLOWS_PRESS")?.trimmingCharacters(in: .whitespacesAndNewlines) != "0"
    }

    /// How long a hidden Home is kept (`BrowserHomeRetention.hiddenLimit`). A QA launch may
    /// shorten it with `VPSTUDIO_QA_KEEP_HOME_SECONDS` so the release can be measured without a
    /// five-minute wait; anything that is not a positive number leaves the limit alone.
    static func keptHomeSeconds(from snapshot: EnvironmentSnapshot) -> Double? {
        guard let seconds = snapshot.double("VPSTUDIO_QA_KEEP_HOME_SECONDS"), seconds.isFinite, seconds > 0 else { return nil }
        return seconds
    }

    /// Measurement only: what a hidden Home is NOT told (`BrowserHiddenHost`).
    /// `VPSTUDIO_QA_KEEP_HOME_PLAIN=1` leaves out all three values sent through its tree;
    /// a list such as `disabled,artwork` leaves out only those. Without `disabled` a hidden
    /// Home is not kept out of focus, so this is never a way to ship.
    static func hiddenHomeLeavesOut(from snapshot: EnvironmentSnapshot) -> Set<BrowserHiddenHostSignal> {
        guard let raw = snapshot.value("VPSTUDIO_QA_KEEP_HOME_PLAIN")?
            .trimmingCharacters(in: .whitespacesAndNewlines) else { return [] }
        if raw == "1" { return Set(BrowserHiddenHostSignal.allCases) }
        return Set(raw.split(separator: ",").compactMap {
            BrowserHiddenHostSignal(rawValue: $0.trimmingCharacters(in: .whitespaces))
        })
    }

    /// AV1 on "software" (dav1d), or "hardware" (also with the viewer's setting
    /// off). Any other word: the app chooses, as it does for a viewer.
    static func av1Decoder(from environment: EnvironmentSnapshot) -> String? {
        environment.string(EnvironmentSnapshot.av1DecoderVariable).flatMap { ["software", "hardware"].contains($0) ? $0 : nil }
    }

    /// The AV1 hardware decoder fails after this many pictures, to show the
    /// change to dav1d in mid-film. Nil unless a whole number from 0 up.
    static func av1FailAfterPictures(from environment: EnvironmentSnapshot) -> Int? {
        environment.string(EnvironmentSnapshot.av1FailAfterVariable).flatMap(Int.init).flatMap { $0 >= 0 ? $0 : nil }
    }

    /// Measurement only (`VPSTUDIO_QA_SINGLE_HOVER=1`): poster cards and Calendar's day tiles leave
    /// out their own `.hoverEffect(.highlight)` and keep the one a plain button brings by itself.
    static func usesSingleHover(from snapshot: EnvironmentSnapshot) -> Bool {
        snapshot.value("VPSTUDIO_QA_SINGLE_HOVER")?.trimmingCharacters(in: .whitespacesAndNewlines) == "1"
    }

    static func suppressQuickStartPrompt(from snapshot: EnvironmentSnapshot) -> Bool {
        snapshot.bool("VPSTUDIO_QA_SUPPRESS_QUICK_START")
            || snapshot.bool("VPSTUDIO_QA_SUPPRESS_QUICK_START_PROMPT")
            || snapshot.bool("VPSTUDIO_QA_SEED_DISCOVER")
            || testScreenRawValue(from: snapshot) != nil
    }

    static let searchQuery = env("VPSTUDIO_QA_SEARCH_QUERY")
    static let autoSubmitSearchQuery = bool("VPSTUDIO_QA_AUTO_SUBMIT_SEARCH")
    static let postSubmitDraftQuery = env("VPSTUDIO_QA_POST_SUBMIT_DRAFT_QUERY")
    static let postSubmitDraftDelaySeconds = double("VPSTUDIO_QA_POST_SUBMIT_DRAFT_DELAY_SECONDS")
        ?? double("VPSTUDIO_QA_POST_SUBMIT_DRAFT_DELAY")
        ?? 1.0
    static let preferredResultTitle = env("VPSTUDIO_QA_PREFERRED_RESULT_TITLE")
    static let autoOpenFirstSearchResult = bool("VPSTUDIO_QA_AUTO_OPEN_FIRST_RESULT")
    static let scrollDebug = bool("VPSTUDIO_QA_SCROLL_DEBUG")
    static let scrollAnchorBottom = bool("VPSTUDIO_QA_SCROLL_ANCHOR_BOTTOM")
    static let seedContinueWatching = bool("VPSTUDIO_QA_CONTINUE_WATCHING")
    static let autoOpenSearchFilterSheet = bool("VPSTUDIO_QA_AUTO_OPEN_FILTER_SHEET")
    static let autoApplySearchFilterSheet = bool("VPSTUDIO_QA_AUTO_APPLY_FILTER_SHEET")
    static let autoSelectFilterGenre = bool("VPSTUDIO_QA_AUTO_SELECT_FILTER_GENRE")
    static let autoSelectMoodCard = bool("VPSTUDIO_QA_AUTO_SELECT_MOOD_CARD")

    static let selectedSeason = Int(env("VPSTUDIO_QA_SELECTED_SEASON") ?? "")
    static let selectedEpisode = Int(env("VPSTUDIO_QA_SELECTED_EPISODE") ?? "")
    static let libraryList = env("VPSTUDIO_QA_LIBRARY_LIST").flatMap(UserLibraryEntry.ListType.init(rawValue:))

    static let autoAddWatchlist = bool("VPSTUDIO_QA_AUTO_ADD_WATCHLIST")
    static let autoAddFavorites = bool("VPSTUDIO_QA_AUTO_ADD_FAVORITES")
    static let autoRemoveWatchlist = bool("VPSTUDIO_QA_AUTO_REMOVE_WATCHLIST")
    static let autoRemoveFavorites = bool("VPSTUDIO_QA_AUTO_REMOVE_FAVORITES")
    static let sampleURL = env("VPSTUDIO_QA_SAMPLE_URL").flatMap(publicMediaURL(from:))
    static let sampleURLs = sampleURLs(from: environment)
    /// Release filename carried by QA sample streams. Real debrid streams get
    /// their name from provider metadata (and engine routing keys off it), so QA
    /// must be able to mirror that for extensionless CDN sample URLs.
    static let sampleFileName = env("VPSTUDIO_QA_SAMPLE_FILE_NAME")
    static let sampleVideoProfile = env("VPSTUDIO_QA_SAMPLE_VIDEO_PROFILE")
    static let sampleRefreshURL = env("VPSTUDIO_QA_SAMPLE_REFRESH_URL").flatMap(publicMediaURL(from:))
    static let sampleRefreshSignalURL = env("VPSTUDIO_QA_SAMPLE_REFRESH_SIGNAL_URL").flatMap(absoluteURL(from:))
    static let autoQueueSampleDownload = bool("VPSTUDIO_QA_AUTO_QUEUE_SAMPLE_DOWNLOAD")
    static let autoPlaySample = bool("VPSTUDIO_QA_AUTO_PLAY_SAMPLE")
    static let debridFixture = debridFixture(from: environment)
    static let autoPlaySyntheticTorrent = bool("VPSTUDIO_QA_AUTO_PLAY_SYNTHETIC_TORRENT")
    static let syntheticTorrent = syntheticTorrent(from: environment)

    static let downloadAction = env("VPSTUDIO_QA_DOWNLOAD_ACTION").flatMap(DownloadAction.init(rawValue:))
    static let playerAutoCloseAfterSeconds = double("VPSTUDIO_QA_PLAYER_AUTOCLOSE_SECONDS")
    #if DEBUG && targetEnvironment(simulator)
    static let dedicatedPlayerWindow = bool("VPSTUDIO_QA_DEDICATED_PLAYER_WINDOW")
    #endif
    // Scripted player-chrome automation for runtime QA (menu open/close + Apple
    // environment expansion) — drives the same code paths as user taps so sim
    // captures can prove menu dismissal re-arms auto-hide and expansion works.
    static let stalePlayerWindow = bool("VPSTUDIO_QA_STALE_PLAYER_WINDOW")
    static let restorationRecoveryDelaySeconds = double("VPSTUDIO_QA_RESTORATION_RECOVERY_DELAY_SECONDS")
    static let playerResumeChoice = env("VPSTUDIO_QA_PLAYER_RESUME_CHOICE")
    static let playerAutoOpenMenu = env("VPSTUDIO_QA_PLAYER_AUTO_OPEN_MENU")
    static let playerControlsPreset = string("VPSTUDIO_QA_PLAYER_CONTROLS_PRESET").flatMap {
        ["focused", "balanced"].contains($0) ? $0 : nil
    }
    static let playerMenuScriptDelaySeconds = double("VPSTUDIO_QA_PLAYER_MENU_SCRIPT_DELAY_SECONDS")
    static let playerAutoCloseMenuAfterSeconds = double("VPSTUDIO_QA_PLAYER_AUTO_CLOSE_MENU_SECONDS")
    static let playerAutoExpandAfterSeconds = double("VPSTUDIO_QA_PLAYER_AUTO_EXPAND_SECONDS")
    /// Seconds after the player appears to auto-open the Cinema Environment via
    /// the same path as tapping "Cinema Environment" in the environment menu —
    /// used for on-sim cinema runtime proof captures.
    static let playerAutoCinemaAfterSeconds = double("VPSTUDIO_QA_PLAYER_AUTO_CINEMA_SECONDS")
    static let playerCinemaPreset = string("VPSTUDIO_QA_PLAYER_CINEMA_PRESET")
    /// Seconds after the player appears to pin the transport scrubber into its
    /// dragging state, at `playerScrubPreviewPercent`. A pinch-drag cannot be
    /// synthesised through `simctl`, so this is the only way a sim capture can
    /// inspect the scrubbing bar, the chapter notches at full strength, and the
    /// floating time + chapter preview chip.
    static let playerScrubPreviewAfterSeconds = double("VPSTUDIO_QA_PLAYER_SCRUB_PREVIEW_SECONDS")
    /// Position (0...1) the scripted scrub preview holds.
    static let playerScrubPreviewPercent = double("VPSTUDIO_QA_PLAYER_SCRUB_PREVIEW_PERCENT")
    /// QA-only: flashes the double-tap seek badge — "back" or "forward" — so a
    /// capture can inspect it without synthesising a double pinch.
    static let playerSeekFeedbackDirection = env("VPSTUDIO_QA_PLAYER_SEEK_FEEDBACK")

    /// QA-only: turns subtitles on and pins a line of text, so captures can cover
    /// subtitle rendering (windowed and immersive) and the subtitle-dependent
    /// chrome — notably the in-player Subtitle Sync controls, which are hidden
    /// unless a subtitle track is active. Seeded fixtures otherwise have no
    /// subtitle track, leaving all of it unreachable from QA.
    static let playerSubtitleText = env("VPSTUDIO_QA_PLAYER_SUBTITLE_TEXT")
    /// QA-only: invokes the real double-tap seek handler at this fraction
    /// (0...1) of the surface width, after `playerDoubleTapAfterSeconds`.
    ///
    /// `simctl` cannot synthesise a double pinch, so this is the only way to
    /// exercise the handler end-to-end — guards, zone mapping, the seek itself,
    /// the badge, and the chrome pinning. Only SwiftUI's delivery of the
    /// `SpatialTapGesture` remains outside its reach.
    static let playerDoubleTapFraction = double("VPSTUDIO_QA_PLAYER_DOUBLE_TAP_FRACTION")
    static let playerDoubleTapAfterSeconds = double("VPSTUDIO_QA_PLAYER_DOUBLE_TAP_SECONDS")
    static let playerDoubleTapNativeSourceTime = double("VPSTUDIO_QA_PLAYER_DOUBLE_TAP_NATIVE_SOURCE_TIME")

    /// QA-only: overrides the seeded player fixture's initial playback state
    /// ("preparing" | "buffering" | "playing" | "failed"), so the loading and
    /// failure overlays — including the rotating loading tips — can be captured.
    /// The fixture otherwise pins `.playing`, which made those states
    /// unreachable from QA entirely.
    static let playerInitialPlaybackState = env("VPSTUDIO_QA_PLAYER_INITIAL_STATE")

    /// QA-only: overrides the seeded fixture's playback position, in seconds, so
    /// position-dependent chrome can be captured — the skip-intro / skip-credits
    /// affordance, chapter labels, and end-of-film states all depend on where the
    /// playhead sits, and the fixture otherwise pins a single mid-film moment.
    static let playerStartSeconds = double("VPSTUDIO_QA_PLAYER_START_SECONDS")

    static let playerAspectRatioSelection = env("VPSTUDIO_QA_PLAYER_ASPECT_RATIO")
    static let showAspectRatioBadge = bool("VPSTUDIO_QA_SHOW_ASPECT_BADGE")
    static let playerAppleEnvironmentMode = bool("VPSTUDIO_QA_PLAYER_APPLE_ENVIRONMENT")

    static let autoOpenResetSheet = bool("VPSTUDIO_QA_AUTO_OPEN_RESET_SHEET")
    static let autoExecuteReset = bool("VPSTUDIO_QA_AUTO_EXECUTE_RESET")
    static let traktRefreshFixturePath = string("VPSTUDIO_QA_TRAKT_REFRESH_FIXTURE")
    static let traktRefreshDelaySeconds = double("VPSTUDIO_QA_TRAKT_REFRESH_DELAY_SECONDS")
        ?? double("VPSTUDIO_QA_TRAKT_REFRESH_DELAY")

    // QA-only visual/debug helpers for deterministic screenshot capture.
    static let forceCompactNavScale = bool("VPSTUDIO_QA_FORCE_COMPACT_NAV_SCALE")
    /// Seeds the main-window Discover tab with realistic metadata artwork (no API key) for visual QA.
    static let seedDiscoverPreview = bool("VPSTUDIO_QA_SEED_DISCOVER")
    static let testScreenRawValue = testScreenRawValue(from: environment)
    static let selectedTab = selectedTab(from: environment)
    static let navigationLayout = navigationLayout(from: environment)
    static let suppressQuickStartPrompt = suppressQuickStartPrompt(from: environment)
    static let keepsHomeMounted = keepsHomeMounted(from: environment)
    static let pageFollowsPress = pageFollowsPress(from: environment)
    static let keptHomeSeconds = keptHomeSeconds(from: environment)
    static let hiddenHomeLeavesOut = hiddenHomeLeavesOut(from: environment)
    static let usesSingleHover = usesSingleHover(from: environment)

    static let av1Decoder = av1Decoder(from: environment)
    static let av1FailAfterPictures = av1FailAfterPictures(from: environment)

    /// The main window, Home, Library, Search, Downloads, a title's host, the title page and a cast
    /// member's page each print a line when they are worked out again (SwiftUI's `_printChanges`, standard output): the names of the
    /// view's own values that changed, never what is in them. A change in a shared object such
    /// as `AppState` says only `@dependencies`. Read once, for a diagnosis only.
    static let printsRedrawCauses = environment.bool(EnvironmentSnapshot.redrawCausesVariable)

    #if DEBUG
    /// Hands the pages a new `BrowserPlayerPush` with every run of the main window's body: what the
    /// closure before it came to. The "before" of a before and after, for a measurement only.
    static let renewsPlayerPush = environment.bool(EnvironmentSnapshot.playerPushRenewedVariable)
    #endif

    static let setupAutoAdvance = bool("VPSTUDIO_QA_SETUP_AUTO_ADVANCE")
    static let setupOMDbApiKey = env("VPSTUDIO_QA_SETUP_OMDB_API_KEY")
    static let setupTMDbApiKey = env("VPSTUDIO_QA_SETUP_TMDB_API_KEY")
    static let setupPreferredQuality = env("VPSTUDIO_QA_SETUP_PREFERRED_QUALITY").flatMap(VideoQuality.init(rawValue:))
    static let setupSubtitleLanguage = env("VPSTUDIO_QA_SETUP_SUBTITLE_LANGUAGE").flatMap(SubtitleLanguageOption.init(rawValue:))

    static func sleepNanoseconds(for seconds: Double) -> UInt64 {
        UInt64(max(0, seconds) * 1_000_000_000)
    }

    private static func normalizedNavigationValue(_ value: String) -> String {
        value
            .lowercased()
            .filter { $0.isLetter || $0.isNumber }
    }
}
