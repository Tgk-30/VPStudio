import Foundation
import Observation

enum LoadingPhase: String, Sendable, Equatable {
    case detail
    case seasonEpisodes
    case torrentSearch
    case streamResolution
    case downloadQueue
    case librarySync

    /// The title page's alert says what failed, not which screen (Turn AB).
    var failureTitle: String {
        switch self {
        case .detail: "Couldn’t Load This Title"
        case .seasonEpisodes: "Couldn’t Load the Episodes"
        case .torrentSearch: "Couldn’t Search for Versions"
        case .streamResolution: "Couldn’t Open This Version"
        case .downloadQueue: "Couldn’t Download This Version"
        case .librarySync: "Couldn’t Update Your Library"
        }
    }
}

enum ViewState: Sendable, Equatable {
    case idle
    case loading(LoadingPhase)
    case loaded
    case error(AppError)
}

enum SourcePickerPlaybackContext: Hashable {
    case title, recovery, playerEpisode, expandedEpisode

    var usesExternalPreference: Bool { self == .title }
    var retainsAVPlayer: Bool { self == .expandedEpisode }
    var canOpenPlaybackSettings: Bool { self == .title || self == .recovery }

    var retainedReadyRoute: ReadyPlaybackModePolicy? {
        retainsAVPlayer ? .init(mode: .apple, allowsExternalPlayback: false, requiresAppleExpanded: true) : nil
    }
}

typealias SourcePickerReadyFilePreference = @MainActor @Sendable (StreamInfo, SourceFilterOptions) -> Bool

@MainActor @Observable
final class SourcePickerRoutePreference {
    private(set) var context: SourcePickerPlaybackContext?
    private(set) var route: ReadyPlaybackModePolicy?
    private(set) var readFailed = false
    private var revision: UInt64 = 0

    func invalidate() {
        revision &+= 1
        route = nil
        readFailed = false
    }

    func refresh(context: SourcePickerPlaybackContext, read: (String) async throws -> String?) async {
        invalidate()
        self.context = context
        let owner = revision
        if let retained = context.retainedReadyRoute {
            route = retained
            return
        }
        do {
            let mode = PlayerPlaybackMode.resolved(try await read(SettingsKeys.playerPlaybackMode))
            let external = context.usesExternalPreference ? try await read(SettingsKeys.externalPlayerApp) : nil
            try Task.checkCancellation()
            guard owner == revision else { return }
            route = .init(mode: mode, allowsExternalPlayback: ExternalPlayerApp.fromStoredValue(external) != .builtIn)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, owner == revision else { return }
            readFailed = true
        }
    }
}

struct SourcePickerFilters: Equatable, Sendable {
    var instantOnly = false
    var quality: VideoQuality?
    var codec: VideoCodec?
    var hidesCombinedFiles = false

    var hasFormatFilters: Bool { quality != nil || codec != nil }
    var hasPickerRefinements: Bool { hasFormatFilters || hidesCombinedFiles }
    var isActive: Bool { instantOnly || hasPickerRefinements }

    func includes(_ source: TorrentResult) -> Bool {
        includesFormat(of: source) && (!instantOnly || source.isInstantPlaybackCandidate)
    }

    func includesFormat(of source: TorrentResult) -> Bool {
        (quality == nil || quality == source.quality)
            && (codec == nil || codec == source.codec)
    }
}

/// Release names use punctuation as separators (e.g. WEB-DL or DUAL.Audio).
/// Search only the displayed name, never a resolver URL, header or hash.
struct SourceReleaseQuery: Equatable {
    static let maximumInputLength = 120
    let terms: [String]

    init(_ text: String) {
        let words = Self.words(text.prefix(Self.maximumInputLength)).split(separator: " ")
        terms = Set(words.map { String($0) }).sorted()
    }

    var isActive: Bool { !terms.isEmpty }

    func matches(_ indexedName: String) -> Bool {
        terms.allSatisfy { indexedName.contains(" " + $0) }
    }

    static func index(_ title: String) -> String {
        " " + words(title.prefix(512))
    }

    private static func words(_ input: Substring) -> String {
        let folded = String(input).folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                                          locale: Locale(identifier: "en_US_POSIX"))
        return folded.split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }
}

struct SourcePickerSummary: Equatable, Sendable {
    fileprivate struct Format: Hashable, Sendable {
        let quality: VideoQuality
        let codec: VideoCodec

        init(_ source: TorrentResult) {
            quality = source.quality
            codec = source.codec
        }
    }

    var total = 0
    var instant = 0
    var hasMorePreviewMatches = false
    var qualities: [VideoQuality] = []
    var codecs: [VideoCodec] = []
    var readyQualities: [VideoQuality] = []
    var readyCodecs: [VideoCodec] = []
    private var formatPairs: Set<Format> = []
    private var readyFormatPairs: Set<Format> = []

    init(_ sources: [TorrentResult] = [], excludingReadyIDs blockedIDs: Set<TorrentResult.ID> = []) {
        total = sources.count
        for source in sources {
            let format = Format(source)
            formatPairs.insert(format)
            if source.isInstantPlaybackCandidate && !blockedIDs.contains(source.id) {
                instant += 1
                readyFormatPairs.insert(format)
            }
        }
        let formats = Set(formatPairs.map(\.codec))
        let readyFormats = Set(readyFormatPairs.map(\.codec))
        qualities = Set(formatPairs.map(\.quality)).sorted(by: >)
        codecs = VideoCodec.allCases.filter { formats.contains($0) }
        readyQualities = Set(readyFormatPairs.map(\.quality)).sorted(by: >)
        readyCodecs = VideoCodec.allCases.filter { readyFormats.contains($0) }
    }

    // Each menu shows values available with the *other* filter. Keep the
    // current choice intact if cache or engine admission later removes it.
    // Work over distinct pairs, not the source rows, when the viewer taps.
    func resolutionOptions(for filters: SourcePickerFilters) -> [VideoQuality] {
        guard let codec = filters.codec else { return filters.instantOnly ? readyQualities : qualities }
        let pairs = filters.instantOnly ? readyFormatPairs : formatPairs
        return Set(pairs.lazy.filter { $0.codec == codec }.map(\.quality)).sorted(by: >)
    }

    func codecOptions(for filters: SourcePickerFilters) -> [VideoCodec] {
        guard let quality = filters.quality else { return filters.instantOnly ? readyCodecs : codecs }
        let pairs = filters.instantOnly ? readyFormatPairs : formatPairs
        let matches = Set(pairs.lazy.filter { $0.quality == quality }.map(\.codec))
        return VideoCodec.allCases.filter { matches.contains($0) }
    }

    fileprivate mutating func useFormats(from catalog: Self) {
        qualities = catalog.qualities
        codecs = catalog.codecs
        readyQualities = catalog.readyQualities
        readyCodecs = catalog.readyCodecs
        formatPairs = catalog.formatPairs
        readyFormatPairs = catalog.readyFormatPairs
    }
}

enum SourcePickerReadiness: Equatable {
    case checking
    case ready(Int, checking: Bool)
    case unconfirmed
    case none
}

/// Other matching releases can remain unverified even while a ready link is visible.
struct SourceCacheRecoveryPresentation: Equatable {
    let unconfirmedCount: Int
    let isChecking: Bool

    init?(unconfirmedCount: Int, isSearching: Bool, hasSearchFailure: Bool, isChecking: Bool) {
        guard unconfirmedCount > 0, !isSearching, !hasSearchFailure else { return nil }
        self.unconfirmedCount = unconfirmedCount
        self.isChecking = isChecking
    }
}

/// Only presentation state may follow a browser route. No source rows,
/// request headers, cache claims or playback actions belong here.
struct DetailVersionPosition: Equatable {
    let filters: SourcePickerFilters
    let name: String
    let depth: Int
    /// A process-local scroll hint, never used to select or resolve a file.
    let anchor: Int?
    var openDetails: Set<Int> = []
}

/// Counts the release names that say 3D and remembers the answer for each
/// name. Judging one takes about 40 microseconds on a Mac: with 200 versions
/// that was 8 ms of the main thread each time their list was redrawn.
struct ThreeDNameCounter {
    /// Enough for the longest list. Every episode of a series searches under
    /// one title, so names of rows long gone pile up: when the memory is full
    /// it starts again from the list being counted.
    static let maximumNames = 2_048
    private let judge: (String, String?) -> Bool
    private var title: String?
    private(set) var answers: [String: Bool] = [:]

    init(judge: @escaping (String, String?) -> Bool = { ThreeDReleaseName.counts($0, catalogueTitle: $1) }) {
        self.judge = judge
    }

    /// `title` is part of the question: its own words don't count as a claim.
    mutating func count(_ names: some Sequence<String>, title: String?) -> Int {
        if title != self.title {
            self.title = title
            answers.removeAll(keepingCapacity: true)
        }
        var count = 0
        for name in names {
            let answer: Bool
            if let known = answers[name] {
                answer = known
            } else {
                answer = judge(name, title)
                if answers.count >= Self.maximumNames { answers.removeAll(keepingCapacity: true) }
                answers[name] = answer
            }
            if answer { count += 1 }
        }
        return count
    }
}

@Observable
@MainActor
final class TorrentSearchState {
    private var rawResults: [TorrentResult] = []
    @ObservationIgnored private var rawCacheIndex = DetailSourceCacheIndex()
    private var allResults: [TorrentResult] = []
    // A picker may show more than the saved instant-only catalog. Never
    // publish these rows to automatic selection, opening reserves or history.
    private struct ExpandedList {
        let owner: UUID
        let id = UUID()
        let afterFailedChecks: Bool
        var rows: [TorrentResult]
    }
    struct ManualVersionChoice: Sendable {
        fileprivate let listID: UUID
        fileprivate let release: TorrentResult
    }
    private var expandedList: ExpandedList?
    // A reconstructed sheet or a second failed check is not a new search.
    private var explicitlyKeptReadyOnly = false
    private var pickerCatalog: [TorrentResult] { expandedList?.rows ?? allResults }
    private(set) var hasOtherVersions = false
    var includesOtherVersions: Bool { expandedList != nil }
    var showingFailedChecks: Bool { expandedList?.afterFailedChecks == true }
    private var otherVersionLimits: SourceFilterOptions {
        var limits = sourceFilterOptions
        limits.instantStreamsOnly = false
        return limits
    }
    private var matchingResults: [TorrentResult] = []
    private var visibleResults: [TorrentResult] = []
    private(set) var sourceFilterOptions: SourceFilterOptions = .default
    private var initialVisibleCount = 0
    private var requestedVisibleCount = 0
    @ObservationIgnored private var returningDepth = 0
    @ObservationIgnored private(set) var versionEditRevision: UInt64 = 0
    @ObservationIgnored private var versionAnchor: Int?
    private var openVersionDetails: Set<Int> = []
    @ObservationIgnored var onVersionEdit: ((DetailVersionPosition?) -> Void)?
    private var versionReturn: (hint: Int, index: Int?)?
    private var prioritizesInstantPlayback = true
    @ObservationIgnored private var readySearchPreview: ReadySearchPreview?
    private var hasPresentedPicker = false
    private var pickerRoute: ReadyPlaybackModePolicy?
    private var pickerContext: SourcePickerPlaybackContext = .title
    private var blockedReadyIDs: Set<TorrentResult.ID> = []
    private enum NativeRejection: Equatable { case expandedOnly, allNative }
    private var observedNativeRejections: [ResolvedReadyFileKey: NativeRejection] = [:]
    private var observedCombinedReadyFiles: Set<ResolvedReadyFileKey> = []
    @ObservationIgnored private var indexedReleaseNames: [String: String] = [:]
    @ObservationIgnored private var settledReleaseAliases: [PlaybackSourceIdentity: Set<String>] = [:]
    private var releaseQuery = SourceReleaseQuery("")
    private(set) var pickerFilters = SourcePickerFilters()
    private(set) var releaseSearchText = ""
    var isFindingRelease: Bool { releaseQuery.isActive }
    @ObservationIgnored private var catalogPickerSummary = SourcePickerSummary()
    private(set) var pickerSummary = SourcePickerSummary()
    private(set) var matchingInstantCount = 0
    private(set) var matchingBlockedReadyCount = 0

    private struct ReadySearchPreview {
        // Share the discovery buffer's value snapshot. Only the bounded
        // projection below feeds grid layout, counts, or selectable rows.
        var candidates: [TorrentResult]
        let limit: Int
        var generalRows: [TorrentResult] = []
        var refinedRows: [TorrentResult] = []
        var formats = SourcePickerSummary()
    }

    private struct PreviewBudget {
        let limit: Int
        let blockedLimit: Int
        var selectable = 0
        private var blocked = 0
        private(set) var hasMore = false
        private(set) var rows: [TorrentResult] = []
        private(set) var identities: Set<PlaybackSourceIdentity> = []

        init(limit: Int, blockedLimit: Int) {
            self.limit = limit
            self.blockedLimit = blockedLimit
        }

        mutating func include(_ row: TorrentResult, identity: PlaybackSourceIdentity, isBlocked: Bool) {
            guard !identities.contains(identity) else { return }
            if isBlocked {
                guard blocked < blockedLimit else { return }
                blocked += 1
            } else {
                guard selectable < limit else {
                    hasMore = true
                    return
                }
                selectable += 1
            }
            identities.insert(identity)
            rows.append(row)
        }
    }

    /// A cached release can resolve differently on another provider. Keep
    /// this observation with the current catalog and provider, not the hash
    /// globally or a delivery URL on disk.
    private struct ResolvedReadyFileKey: Hashable {
        let source: PlaybackSourceIdentity
        let service: DebridServiceType

        init?(_ row: TorrentResult) {
            guard let service = row.readyPlaybackServiceName.flatMap(DebridServiceType.init(rawValue:)) else { return nil }
            source = PlaybackSourceIdentity(row)
            self.service = service
        }

        func identifies(_ resolved: StreamInfo) -> Bool {
            switch source.authority {
            case .localDebrid:
                return !resolved.isTrustedConfiguredServerURL
                    && resolved.recoveryContext?.effectiveResolutionAuthority != .yawfStream
                    && resolved.debridService == service.rawValue
            case .yawfStream:
                // The server may return a label such as "YAWF · TB", and
                // the preferred provider may not be the one that delivered.
                guard resolved.isTrustedConfiguredServerURL, let context = resolved.recoveryContext,
                      context.resolvedFileName == resolved.fileName,
                      context.resolvedDebridServiceType == service else { return false }
                return source.matchesReadyResolution(context)
            }
        }
    }

    // `results` remains writable for compatibility with older call-sites/tests.
    // Direct assignment intentionally publishes all provided results at once.
    var results: [TorrentResult] {
        get { visibleResults }
        set {
            explicitlyKeptReadyOnly = false
            resetAvailability()
            readySearchPreview = nil
            observedNativeRejections.removeAll()
            observedCombinedReadyFiles.removeAll()
            replaceRawResults(newValue)
            initialVisibleCount = newValue.count
            requestedVisibleCount = initialVisibleCount
            updateAdmittedResults(SourceFilterPolicy.filtered(newValue, options: sourceFilterOptions))
        }
    }

    var allHashes: [String] {
        rawResults.compactMap {
            $0.resolutionAuthority == .localDebrid && $0.requiresDebridResolution
                ? $0.infoHash
                : nil
        }
    }

    /// The full ranked result set including those beyond the visible batch. Used
    /// for best-cached selection so a confirmed-cached source ranked outside the
    /// initial visible window is still eligible for one-tap play.
    var allResultsSnapshot: [TorrentResult] { allResults }

    var cacheCheckCandidates: [TorrentResult] {
        sourceFilterOptions.instantStreamsOnly
            ? SourceFilterPolicy.discoveryCandidates(rawResults, options: sourceFilterOptions) : allResults
    }

    /// A foreground choice is not merely a list ID. Cached providers and
    /// direct file metadata can change underneath the same visible release.
    func currentReadySelection(matching presented: TorrentResult) -> TorrentResult? {
        let id = presented.id
        guard !blockedReadyIDs.contains(id), let candidate = matchingResults.first(where: { $0.id == id }),
              candidate.isInstantPlaybackCandidate else { return nil }
        return candidate.matchesReadyListing(presented) ? candidate : nil
    }

    /// Use the order on screen, not a fresh ranking or an unseen page. A
    /// second listing of the same link isn't a way around a failed request.
    func readyAlternative(after failed: TorrentResult.ID, context: SourcePickerPlaybackContext) -> TorrentResult? {
        guard pickerContext == context, pickerRoute != nil || context.retainsAVPlayer else { return nil }
        let visible = detailPickerRows
        guard visible.contains(where: { $0.id == failed }) else { return nil }
        return visible.first { row in
            row.id.source != failed.source && row.isInstantPlaybackCandidate
                && !blockedReadyIDs.contains(row.id)
                && playbackRestriction(for: row, route: pickerRoute, context: context) == nil
        }
    }

    private var includesLastMatch: Bool {
        readySearchPreview == nil && !visibleResults.isEmpty && remainingResultCount == 1
    }

    var canRevealMorePickerRows: Bool { canLoadMoreResults && !includesLastMatch }

    /// Don't require another tap for just one result. Keep the paged cursor
    /// intact for other pickers and never reach past a live preview budget.
    var detailPickerRows: [TorrentResult] {
        guard includesLastMatch else { return visibleResults }
        let shown = Set(visibleResults.map(\.id))
        guard let last = matchingResults.first(where: { !shown.contains($0.id) }) else { return visibleResults }
        return visibleResults + [last]
    }

    var matchingResultCount: Int { matchingResults.count }
    var remainingResultCount: Int { max(matchingResults.count - visibleResults.count, 0) }
    var canLoadMoreResults: Bool { pickerSummary.hasMorePreviewMatches || remainingResultCount > 0 }
    var filteredResultCount: Int { max(0, rawResults.count - pickerCatalog.count) }
    var offersVersionScopeChoice: Bool {
        !sourceFilterOptions.instantStreamsOnly || hasOtherVersions || pickerSummary.total > pickerSummary.instant
    }
    var hasRetainedResults: Bool { !rawResults.isEmpty }
    var activeFilterDescriptions: [String] {
        (includesOtherVersions ? otherVersionLimits : sourceFilterOptions).activeDescriptions
    }

    private func replaceRawResults(_ rows: [TorrentResult]) {
        rawCacheIndex = DetailSourceCacheIndex()
        rawCacheIndex.append(rows)
        rawResults = rows
    }

    func playbackRestriction(for source: TorrentResult, route: ReadyPlaybackModePolicy?,
                             context: SourcePickerPlaybackContext) -> SourceRowPolicy.PlaybackRestriction? {
        if hasObservedNativeRejection(for: source, route: route, context: context) {
            return SourceRowPolicy.nativePlaybackRestriction(context: context, requiresAppleExpanded: route?.requiresAppleExpanded == true)
        }
        return SourceRowPolicy.playbackRestriction(for: source, context: context, route: route, filters: sourceFilterOptions)
    }

    func hasObservedNativeRejection(for source: TorrentResult, route: ReadyPlaybackModePolicy?,
                                    context: SourcePickerPlaybackContext) -> Bool {
        guard !observedNativeRejections.isEmpty, source.requiresDebridResolution, source.isInstantPlaybackCandidate,
              context.retainsAVPlayer || route?.mode == .apple,
              !(context.usesExternalPreference && route?.allowsExternalPlayback == true),
              let key = ResolvedReadyFileKey(source), let rejection = observedNativeRejections[key] else { return false }
        return rejection == .allNative || context.retainsAVPlayer || route?.requiresAppleExpanded == true
    }

    func recordResolvedReadyRejection(for source: TorrentResult, resolved: StreamInfo, mode: PlayerPlaybackMode,
                                      requiresAppleExpanded: Bool = false) {
        guard mode == .apple, source.requiresDebridResolution, source.isInstantPlaybackCandidate,
              let key = ResolvedReadyFileKey(source), key.identifies(resolved) else { return }
        let canOpenWindowed = PlayerEngineSelector().engineOrder(for: resolved, playbackMode: .apple).contains(.avPlayer)
        let observed: NativeRejection = requiresAppleExpanded && canOpenWindowed ? .expandedOnly : .allNative
        guard observedNativeRejections[key] != observed, observedNativeRejections[key] != .allNative else { return }
        observedNativeRejections[key] = observed
        if rebuildReadySearchPreview() { return }
        updatePickerSummary()
        updatePickerResults(keepingVisibleReadyRows: true)
    }

    func clearResolvedReadyRejections() {
        guard !observedNativeRejections.isEmpty else { return }
        observedNativeRejections.removeAll()
        if rebuildReadySearchPreview() { return }
        updatePickerSummary()
        updatePickerResults(keepingVisibleReadyRows: true)
    }

    func isKnownCombinedFile(_ source: TorrentResult) -> Bool {
        if let name = source.explicitDirectVideoFileName {
            return EpisodeTokenMatcher.combinedEpisodeLabel(inFileName: name) != nil
        }
        guard source.requiresDebridResolution, let key = ResolvedReadyFileKey(source) else { return false }
        return observedCombinedReadyFiles.contains(key)
    }

    /// Release listings can describe a pack without revealing the actual
    /// video. Check the selected file after resolve, before committing it.
    func rejectsCombinedReadyFile(_ stream: StreamInfo, for source: TorrentResult) -> Bool {
        guard pickerFilters.hidesCombinedFiles,
              let name = source.requiresDebridResolution ? stream.fileName : source.explicitDirectVideoFileName,
              EpisodeTokenMatcher.combinedEpisodeLabel(inFileName: name) != nil else { return false }
        if source.requiresDebridResolution, let key = ResolvedReadyFileKey(source), key.identifies(stream),
           let context = stream.recoveryContext, context.resolvedFileName == name,
           key.source.matchesReadyResolution(context),
           observedCombinedReadyFiles.insert(key).inserted {
            if !rebuildReadySearchPreview() { updatePickerResults(keepingVisibleReadyRows: true) }
        }
        return true
    }

    func clearResolvedCombinedFiles() {
        guard !observedCombinedReadyFiles.isEmpty else { return }
        observedCombinedReadyFiles.removeAll()
        if !rebuildReadySearchPreview() { updatePickerResults(keepingVisibleReadyRows: true) }
    }

    /// A presentation constraint only. The full catalog still feeds cache
    /// checks and automatic selection, which validates the actual resolved file.
    func setPickerPlaybackRoute(_ route: ReadyPlaybackModePolicy?, context: SourcePickerPlaybackContext) {
        guard !hasPickerPlaybackRoute(route, context: context) else { return }
        pickerRoute = route
        pickerContext = context
        if rebuildReadySearchPreview() { return }
        updatePickerSummary()
        updatePickerResults(keepingVisibleReadyRows: true)
    }

    func hasPickerPlaybackRoute(_ route: ReadyPlaybackModePolicy?, context: SourcePickerPlaybackContext) -> Bool {
        route == pickerRoute && context == pickerContext
    }

    func readyFilePreference(checkingCombinedFiles: Bool = false) -> SourcePickerReadyFilePreference? {
        let selectedRoute = pickerRoute
        let context = pickerContext
        guard let route = SourceRowPolicy.effectiveReadyPlaybackRoute(selectedRoute, context: context),
              route.mode == .apple else { return nil }
        return { [weak self] stream, filters in
            guard let self, self.hasPickerPlaybackRoute(selectedRoute, context: context) else { return true }
            if checkingCombinedFiles, self.pickerFilters.hidesCombinedFiles,
               EpisodeTokenMatcher.combinedEpisodeLabel(inFileName: stream.fileName) != nil { return false }
            return route.prefersReadyFile(stream, filters: filters)
        }
    }

    // Don't allocate a second catalog for a status update. Only check limits
    // for pending or failed hashes, including those hidden until confirmed.
    private var cacheStatusRows: [TorrentResult] {
        sourceFilterOptions.instantStreamsOnly ? rawResults : allResults
    }

    private func matchingCacheKey(_ source: TorrentResult, in keys: Set<String>) -> String? {
        guard source.cacheAvailability == .unknown, let key = source.localCacheKey, keys.contains(key),
              !sourceFilterOptions.instantStreamsOnly || SourceFilterPolicy.isDiscoveryCandidate(source, options: sourceFilterOptions),
              matchesPickerPresentation(source) else { return nil }
        return key
    }

    func pickerReadiness(pendingCacheKeys: Set<String>, unconfirmedCount: Int) -> SourcePickerReadiness {
        let checkingMatchingSources = !pendingCacheKeys.isEmpty && cacheStatusRows.contains {
            matchingCacheKey($0, in: pendingCacheKeys) != nil
        }
        if matchingInstantCount > 0 { return .ready(matchingInstantCount, checking: checkingMatchingSources) }
        if checkingMatchingSources { return .checking }
        return unconfirmedCount > 0 ? .unconfirmed : .none
    }

    func retryableCacheKeys(in unverified: Set<String>) -> [String] {
        guard !unverified.isEmpty else { return [] }
        var seen = Set<String>()
        // Ready only deliberately does not hide failed checks. The current
        // release, format and saved playback limits scope explicit recheck.
        return cacheStatusRows.compactMap { source in
            guard let key = matchingCacheKey(source, in: unverified), seen.insert(key).inserted else { return nil }
            return key
        }
    }

    var didSearch = false
    var lastSearchEpisodeId: String?
    var lastSearchContextKey: String?

    /// The title page's 3D toggle; merged into every limit set this state receives.
    private(set) var threeDOnly = false

    /// The title this search was for; 3D counting sets its own words aside.
    private(set) var threeDTitle: String?

    /// 3D versions among everything this search found, whatever the filters.
    /// The versions list asks on every redraw, so each name is judged once.
    var threeDVersionCount: Int { threeDNames.count(rawResults.lazy.map(\.title), title: threeDTitle) }
    @ObservationIgnored private var threeDNames = ThreeDNameCounter()

    func setThreeDOnly(_ on: Bool) {
        guard on != threeDOnly else { return }
        threeDOnly = on
        var options = sourceFilterOptions
        options.threeDOnly = on
        options.threeDTitle = on ? threeDTitle : nil
        applySourceFilterOptions(options)
    }

    /// The title is this search's own fact. The limits carry it only while
    /// the 3D toggle is on: with it off, an ordinary search's limits must stay
    /// equal to the saved ones, and naming the title must not reset what the
    /// page already knows about availability.
    func setThreeDTitle(_ title: String?) {
        guard title != threeDTitle else { return }
        threeDTitle = title
        guard threeDOnly else { return }
        var options = sourceFilterOptions
        options.threeDTitle = title
        applySourceFilterOptions(options)
    }

    func setSourceFilterOptions(_ options: SourceFilterOptions) {
        var options = options
        options.threeDOnly = threeDOnly
        options.threeDTitle = threeDOnly ? threeDTitle : nil
        applySourceFilterOptions(options)
    }

    private func applySourceFilterOptions(_ options: SourceFilterOptions) {
        guard options != sourceFilterOptions else { return }
        explicitlyKeptReadyOnly = false
        resetAvailability()
        if options.instantStreamsOnly && hasPresentedPicker { pickerFilters.instantOnly = true }
        sourceFilterOptions = options
        if rebuildReadySearchPreview() { return }
        reapplySourceFilter()
    }

    func restoreVersionPosition(_ saved: DetailVersionPosition) {
        if includesOtherVersions {
            resetAvailability()
            updatePickerSummary()
        }
        var filters = saved.filters
        if sourceFilterOptions.instantStreamsOnly && hasOtherVersions { filters.instantOnly = true }
        let sameList = pickerFilters == filters && releaseSearchText == saved.name
        pickerFilters = filters
        releaseSearchText = saved.name
        releaseQuery = SourceReleaseQuery(saved.name)
        // Discovery can publish either a progressive preview or a settled
        // catalog first. Only the first delivery inherits this page depth.
        requestedVisibleCount = max(initialVisibleCount, saved.depth)
        returningDepth = initialVisibleCount == 0 ? saved.depth : 0
        versionAnchor = saved.anchor
        openVersionDetails = saved.openDetails
        versionReturn = saved.anchor.map { ($0, nil) }
        if !rebuildReadySearchPreview() { updatePickerResults(keepingVisibleReadyRows: sameList) }
    }

    // A live ready list can lose a row above the restored edition. A lazy
    // stack estimates offscreen heights, so keeping the offset is not enough.
    // Follow only that edition, only when it moves, and only until user input.
    var versionScrollRequest: Int? {
        guard let versionReturn else { return nil }
        if let index = versionReturn.index {
            let rows = detailPickerRows
            if rows.indices.contains(index), rows[index].id.hashValue == versionReturn.hint { return nil }
        }
        return versionReturn.hint
    }

    func versionScrollTarget(in rows: some Collection<TorrentResult>) -> TorrentResult.ID? {
        guard let hint = versionScrollRequest else { return nil }
        var target: TorrentResult.ID?
        for row in rows where row.id.hashValue == hint {
            guard target == nil else { return nil }
            target = row.id
        }
        return target
    }

    func finishVersionScroll() {
        guard let hint = versionReturn?.hint else { return }
        versionReturn?.index = detailPickerRows.firstIndex { $0.id.hashValue == hint }
    }

    func rememberVersionRow(_ id: TorrentResult.ID?) {
        versionReturn = nil
        guard versionAnchor != id?.hashValue else { return }
        versionAnchor = id?.hashValue
        publishVersionEdit()
    }

    func takeVersionScrollControl() {
        versionEditRevision &+= 1
        versionReturn = nil
    }

    func showsVersionDetails(for id: TorrentResult.ID) -> Bool {
        openVersionDetails.contains(id.hashValue)
    }

    func toggleVersionDetails(for id: TorrentResult.ID) {
        guard detailPickerRows.contains(where: { $0.id == id }) else { return }
        versionReturn = nil
        let hint = id.hashValue
        if openVersionDetails.insert(hint).inserted {
            versionAnchor = hint
        } else {
            openVersionDetails.remove(hint)
        }
        publishVersionEdit()
    }

    func publishVersionEdit() { publishVersionEdit(resetPage: false) }

    private func resetPagePosition() {
        versionAnchor = nil
        openVersionDetails.removeAll()
        versionReturn = nil
        returningDepth = 0
        requestedVisibleCount = initialVisibleCount
    }

    private func publishVersionEdit(resetPage: Bool) {
        versionEditRevision &+= 1
        if resetPage { resetPagePosition() }
        guard let onVersionEdit else { return }
        // A release search is not a place to keep pasted URLs or credentials.
        guard releaseSearchText.allSatisfy({ $0.isLetter || $0.isNumber || $0.isWhitespace || "-._+()[]".contains($0) }) else {
            onVersionEdit(nil)
            return
        }
        if includesOtherVersions {
            // An anchor, a page or an open disclosure in the temporary list
            // has no corresponding position in the saved ready-only list.
            var filters = pickerFilters
            filters.instantOnly = true
            onVersionEdit(.init(filters: filters, name: releaseSearchText, depth: initialVisibleCount, anchor: nil))
            return
        }
        onVersionEdit(.init(filters: pickerFilters, name: releaseSearchText,
                            depth: requestedVisibleCount, anchor: versionAnchor, openDetails: openVersionDetails))
    }

    /// The picker only narrows presentation; it cannot change automatic Play,
    /// saved source limits, or which results are eligible for cache checks.
    func setPickerFilters(_ filters: SourcePickerFilters) {
        guard filters != pickerFilters else { return }
        if filters.instantOnly && includesOtherVersions {
            resetAvailability()
            updatePickerSummary()
        }
        pickerFilters = filters
        publishVersionEdit(resetPage: true)
        if rebuildReadySearchPreview() { return }
        updatePickerResults()
    }

    func setReleaseSearchText(_ text: String) {
        let limited = String(text.prefix(SourceReleaseQuery.maximumInputLength))
        guard limited != releaseSearchText else { return }
        releaseSearchText = limited
        let query = SourceReleaseQuery(limited)
        publishVersionEdit(resetPage: query != releaseQuery)
        guard query != releaseQuery else { return }
        releaseQuery = query
        if rebuildReadySearchPreview() { return }
        updatePickerResults()
    }

    func beginPickerPresentation() {
        guard !hasPresentedPicker else { return }
        hasPresentedPicker = true
        setPickerScope(readyOnly: true)
    }

    func setPickerScope(readyOnly: Bool) {
        var filters = pickerFilters
        filters.instantOnly = readyOnly
        setPickerFilters(filters)
    }

    /// The UI's explicit scope choice is distinct from restoring a filter or
    /// changing an engine. Neither of those may widen the saved limits.
    func chooseVersionScope(readyOnly: Bool, owner: UUID) {
        guard expandedList == nil || expandedList?.owner == owner else { return }
        explicitlyKeptReadyOnly = readyOnly
        if !readyOnly && hasOtherVersions {
            showOtherVersions(owner: owner, afterFailedChecks: false)
        } else {
            setPickerScope(readyOnly: readyOnly)
        }
    }

    func revealFailedChecks(_ unverified: Set<String>, owner: UUID) {
        guard !explicitlyKeptReadyOnly, !unverified.isEmpty, didSearch, hasOtherVersions,
              allResults.isEmpty, !includesOtherVersions else { return }
        let limits = otherVersionLimits
        // A known download, a server-owned claim or even one unassessed
        // local row is not an all-provider outage.
        for row in rawResults where SourceFilterPolicy.shouldKeep(row, options: limits) {
            guard row.cacheAvailability == .unknown, let key = row.localCacheKey,
                  unverified.contains(key) else { return }
        }
        showOtherVersions(owner: owner, afterFailedChecks: true)
    }

    private func showOtherVersions(owner: UUID, afterFailedChecks: Bool) {
        guard expandedList == nil else { return }
        expandedList = ExpandedList(owner: owner, afterFailedChecks: afterFailedChecks, rows: broaderRows())
        pickerFilters.instantOnly = false
        publishVersionEdit(resetPage: true)
        updatePickerSummary()
        updatePickerResults()
    }

    private func resetAvailability() {
        guard expandedList != nil else { return }
        expandedList = nil
        pickerFilters.instantOnly = true
        resetPagePosition()
    }

    func endVersionVisit(owner: UUID) {
        guard expandedList?.owner == owner else { return }
        resetAvailability()
        updatePickerSummary()
        updatePickerResults()
    }

    func manualChoice(for release: TorrentResult) -> ManualVersionChoice? {
        guard let list = expandedList, !pickerFilters.instantOnly, !release.isInstantPlaybackCandidate,
              detailPickerRows.contains(release) else { return nil }
        return .init(listID: list.id, release: release)
    }

    func admitsRelease(_ release: TorrentResult, limits: SourceFilterOptions, choice: ManualVersionChoice?,
                       intent: SourcePlaybackIntent = .readyOnly) -> Bool {
        // A cached badge is permission to check the ready link, not to
        // start a transfer after that link fails.
        let needsOverride = limits.instantStreamsOnly && intent == .waitForTransfer
        if !needsOverride && SourceFilterPolicy.shouldKeep(release, options: limits) { return true }
        guard let choice, choice.listID == expandedList?.id, choice.release == release,
              limits == sourceFilterOptions, limits.instantStreamsOnly,
              !pickerFilters.instantOnly, detailPickerRows.contains(release) else { return false }
        return SourceFilterPolicy.shouldKeep(release, options: otherVersionLimits)
    }

    func setSearchResults(_ newResults: [TorrentResult], initialBatchSize: Int) {
        explicitlyKeptReadyOnly = false
        resetAvailability()
        settledReleaseAliases.removeAll()
        let completesPreview = readySearchPreview != nil
        if let preview = readySearchPreview, !newResults.isEmpty {
            retainDeliveredReleaseAliases(from: preview.candidates, in: newResults)
        }
        readySearchPreview = nil
        replaceRawResults(newResults)
        initialVisibleCount = max(0, initialBatchSize)
        // Settling the same search isn't a new page-one request. Rebuild
        // from the final rows, keeping the depth the viewer opened.
        requestedVisibleCount = max(initialVisibleCount, completesPreview ? requestedVisibleCount : returningDepth)
        returningDepth = 0
        reapplySourceFilter(keepingVisibleReadyRows: completesPreview)
    }

    private func retainDeliveredReleaseAliases(from candidates: [TorrentResult], in settled: [TorrentResult]) {
        var namesByIdentity: [PlaybackSourceIdentity: String] = [:]
        for row in settled {
            namesByIdentity[PlaybackSourceIdentity(row)] = row.title
        }
        for row in candidates where row.isInstantPlaybackCandidate {
            let identity = PlaybackSourceIdentity(row)
            guard let name = namesByIdentity[identity], name != row.title,
                  (settledReleaseAliases[identity]?.count ?? 0) < 8 else { continue }
            // A name is only a search hint; the settled row still owns
            // the displayed metadata, limits and resolution authority.
            settledReleaseAliases[identity, default: []].insert(row.title)
        }
    }

    /// Surface a bounded set of confirmed choices while providers are still
    /// working. A refresh must not replace an existing complete catalog with
    /// a smaller provisional one.
    func showReadySearchPreview(_ candidates: [TorrentResult], limit: Int) {
        guard limit > 0, rawResults.isEmpty || readySearchPreview != nil else { return }
        if readySearchPreview?.limit != limit {
            initialVisibleCount = limit
            requestedVisibleCount = max(limit, returningDepth)
            returningDepth = 0
        }
        readySearchPreview = ReadySearchPreview(candidates: candidates, limit: limit,
            generalRows: readySearchPreview?.generalRows ?? [], refinedRows: readySearchPreview?.refinedRows ?? [],
            formats: readySearchPreview?.formats ?? .init())
        rebuildReadySearchPreview(republishUnchangedRows: false)
    }

    @discardableResult
    private func rebuildReadySearchPreview(republishUnchangedRows: Bool = true) -> Bool {
        guard let preview = readySearchPreview else { return false }
        let hasRoute = pickerRoute != nil || pickerContext.retainsAVPlayer
        let refinesResults = pickerFilters.hasPickerRefinements || isFindingRelease
        let limit = max(preview.limit, requestedVisibleCount)
        var general = PreviewBudget(limit: limit, blockedLimit: preview.limit)
        var refined = general
        var formats: [SourcePickerSummary.Format: (row: TorrentResult, isBlocked: Bool)] = [:]
        var filledPreview = false
        // Retain the general order independently from name/format matches.
        // An indexer's alternate name must be allowed to fill the refined
        // slot even when the same copy already fills a general slot.
        let batches = [(preview.generalRows, true), (preview.refinedRows, false), (preview.candidates, true)]
        for (batch, includesGeneralRows) in batches {
            for candidate in batch {
                let format = SourcePickerSummary.Format(candidate)
                // Once the visible slots and a playable sample of this
                // format are known, do not recheck every release in it.
                if filledPreview, formats[format]?.isBlocked == false { continue }
                guard candidate.isInstantPlaybackCandidate,
                      SourceFilterPolicy.shouldKeep(candidate, options: sourceFilterOptions) else { continue }
                let matchesFormatScope = matchesPickerFormatScope(candidate)
                guard !filledPreview || matchesFormatScope else { continue }
                let isRouteBlocked = hasRoute
                    && playbackRestriction(for: candidate, route: pickerRoute, context: pickerContext) != nil
                if matchesFormatScope,
                   formats[format] == nil || (formats[format]?.isBlocked == true && !isRouteBlocked) {
                    formats[format] = (candidate, isRouteBlocked)
                }
                guard !filledPreview else { continue }
                let identity = PlaybackSourceIdentity(candidate)
                let isBlocked = pickerFilters.instantOnly && isRouteBlocked
                if includesGeneralRows {
                    general.include(candidate, identity: identity, isBlocked: isBlocked)
                }
                if refinesResults, matchesFormatScope, pickerFilters.includesFormat(of: candidate) {
                    refined.include(candidate, identity: identity, isBlocked: isBlocked)
                }
                // One extra distinct, admitted match proves there's a next
                // page. Don't publish it or count the entire provider feed.
                filledPreview = general.selectable == limit && (refinesResults ? refined.hasMore : general.hasMore)
            }
        }
        let ready: [TorrentResult]
        if refined.rows.isEmpty {
            ready = general.rows
        } else {
            let matches = Dictionary(uniqueKeysWithValues: refined.rows.map { (PlaybackSourceIdentity($0), $0) })
            ready = general.rows.map { matches[PlaybackSourceIdentity($0)] ?? $0 }
                + refined.rows.filter { !general.identities.contains(PlaybackSourceIdentity($0)) }
        }
        var summary = SourcePickerSummary(formats.values.map(\.row),
            excludingReadyIDs: Set(formats.values.lazy.filter(\.isBlocked).map { $0.row.id }))
        summary.hasMorePreviewMatches = refinesResults ? refined.hasMore : general.hasMore
        readySearchPreview?.generalRows = general.rows
        readySearchPreview?.refinedRows = refined.rows
        readySearchPreview?.formats = summary
        guard republishUnchangedRows || ready != rawResults || summary != preview.formats else { return true }
        replaceRawResults(ready)
        reapplySourceFilter(keepingVisibleReadyRows: true)
        return true
    }

    func discardReadySearchPreview() {
        guard readySearchPreview != nil else { return }
        setSearchResults([], initialBatchSize: 0)
    }

    @discardableResult
    func revealMoreResults(batchSize: Int) -> Bool {
        guard batchSize > 0 else { return false }
        guard canLoadMoreResults else { return false }
        versionReturn = nil

        let shown = visibleResults.count
        if pickerSummary.hasMorePreviewMatches, let preview = readySearchPreview {
            // Expand the projection of this delivery, not the network search.
            requestedVisibleCount = shown + min(batchSize, preview.candidates.count)
            rebuildReadySearchPreview()
            publishVersionEdit()
            return visibleResults.count > shown
        }
        let nextVisibleCount = shown + min(remainingResultCount, batchSize)
        guard nextVisibleCount > visibleResults.count else { return false }

        // Some already visible ready rows may precede earlier-ranked releases
        // that arrived later. Loading another page must not move those rows.
        let shownIDs = Set(visibleResults.map(\.id))
        let additional = matchingResults.lazy.filter { !shownIDs.contains($0.id) }
            .prefix(nextVisibleCount - visibleResults.count)
        guard !additional.isEmpty else { return false }
        visibleResults.append(contentsOf: additional)
        requestedVisibleCount = visibleResults.count
        publishVersionEdit()
        return true
    }

    func setPrioritizesInstantPlayback(_ value: Bool) {
        guard value != prioritizesInstantPlayback else { return }
        prioritizesInstantPlayback = value
        reapplySourceFilter()
    }

    func updateCacheStatus(_ cacheResults: [String: (CacheStatus, DebridServiceType)]) {
        guard !cacheResults.isEmpty else { return }
        let changes = rawCacheIndex.changes(in: rawResults, for: cacheResults)
        guard !changes.isEmpty else { return }
        for (index, row) in changes { rawResults[index] = row }
        reapplySourceFilter(keepingVisibleReadyRows: true)
    }

    func withdrawReadyClaim(_ claim: PlaybackSourceReadyClaim) {
        if readySearchPreview != nil {
            readySearchPreview?.generalRows.removeAll { PlaybackSourceReadyClaim($0) == claim }
            readySearchPreview?.refinedRows.removeAll { PlaybackSourceReadyClaim($0) == claim }
            readySearchPreview?.candidates.removeAll { PlaybackSourceReadyClaim($0) == claim }
            rebuildReadySearchPreview()
            return
        } else {
            var changed = false
            for index in rawResults.indices {
                if claim.withdraw(from: &rawResults[index]) { changed = true }
            }
            guard changed else { return }
        }
        reapplySourceFilter(keepingVisibleReadyRows: true)
    }

    func markCompletedSearch(episodeId: String?, contextKey: String) {
        didSearch = true
        lastSearchEpisodeId = episodeId
        lastSearchContextKey = contextKey
    }

    func resetVersionPage() {
        explicitlyKeptReadyOnly = false
        if includesOtherVersions {
            resetAvailability()
            updatePickerSummary()
        }
        publishVersionEdit(resetPage: true)
        if !rebuildReadySearchPreview() { updatePickerResults() }
    }

    func clearVersionPosition() {
        if let owner = expandedList?.owner { endVersionVisit(owner: owner) }
        onVersionEdit?(nil)
        onVersionEdit = nil
        setReleaseSearchText("")
        setPickerFilters(.init(instantOnly: hasPresentedPicker))
        resetVersionPage()
    }

    func invalidateForEpisodeChange() {
        explicitlyKeptReadyOnly = false
        resetAvailability()
        onVersionEdit?(nil)
        onVersionEdit = nil
        versionEditRevision &+= 1
        returningDepth = 0
        versionAnchor = nil
        openVersionDetails.removeAll()
        versionReturn = nil
        readySearchPreview = nil
        observedNativeRejections.removeAll()
        observedCombinedReadyFiles.removeAll()
        initialVisibleCount = 0
        requestedVisibleCount = 0
        replaceRawResults([])
        releaseSearchText = ""
        releaseQuery = SourceReleaseQuery("")
        indexedReleaseNames.removeAll()
        settledReleaseAliases.removeAll()
        pickerFilters = SourcePickerFilters(instantOnly: hasPresentedPicker)
        updateAdmittedResults([])
    }

    private func reapplySourceFilter(keepingVisibleReadyRows: Bool = false) {
        updateAdmittedResults(TorrentRanking.prioritizingAvailability(
            SourceFilterPolicy.filtered(rawResults, options: sourceFilterOptions),
            preferCached: prioritizesInstantPlayback),
            keepingVisibleReadyRows: keepingVisibleReadyRows && (prioritizesInstantPlayback || sourceFilterOptions.instantStreamsOnly))
    }

    private func broaderRows() -> [TorrentResult] {
        TorrentRanking.prioritizingAvailability(SourceFilterPolicy.filtered(rawResults, options: otherVersionLimits),
                                                preferCached: prioritizesInstantPlayback)
    }

    private func updateAdmittedResults(_ results: [TorrentResult], keepingVisibleReadyRows: Bool = false) {
        allResults = results
        let limits = otherVersionLimits
        hasOtherVersions = sourceFilterOptions.instantStreamsOnly && rawResults.count > results.count &&
            rawResults.contains { !$0.isInstantPlaybackCandidate && SourceFilterPolicy.shouldKeep($0, options: limits) }
        if includesOtherVersions {
            let rows = broaderRows()
            if !hasOtherVersions || (showingFailedChecks && rows.contains { $0.cacheAvailability != .unknown }) {
                resetAvailability()
            } else {
                expandedList?.rows = rows
            }
        }
        updatePickerSummary()
        updatePickerResults(keepingVisibleReadyRows: keepingVisibleReadyRows)
    }

    private func updatePickerSummary() {
        blockedReadyIDs = Set(allResults.lazy.filter { row in
            row.isInstantPlaybackCandidate
                && self.playbackRestriction(for: row, route: self.pickerRoute, context: self.pickerContext) != nil
        }.map(\.id))
        catalogPickerSummary = SourcePickerSummary(pickerCatalog, excludingReadyIDs: blockedReadyIDs)
    }

    private func updatePickerResults(keepingVisibleReadyRows: Bool = false) {
        let formatScope = isFindingRelease || pickerFilters.hidesCombinedFiles
            ? pickerCatalog.filter { matchesPickerFormatScope($0) } : nil
        let candidates = formatScope ?? pickerCatalog
        var summary = catalogPickerSummary
        if let preview = readySearchPreview {
            summary.useFormats(from: preview.formats)
            summary.hasMorePreviewMatches = preview.formats.hasMorePreviewMatches
        } else if formatScope != nil {
            // Keep the count denominator and automatic Play catalog intact.
            // Menus consider the name and file scope before either format
            // selection, so each can still offer alternatives to itself.
            summary.useFormats(from: SourcePickerSummary(candidates, excludingReadyIDs: blockedReadyIDs))
        }
        if pickerSummary != summary { pickerSummary = summary }
        matchingResults = pickerFilters.instantOnly || pickerFilters.hasFormatFilters ? candidates.filter {
            pickerFilters.includesFormat(of: $0) && (!pickerFilters.instantOnly
                || ($0.isInstantPlaybackCandidate && !blockedReadyIDs.contains($0.id)))
        } : candidates
        matchingBlockedReadyCount = blockedReadyIDs.isEmpty ? 0 : candidates.count {
            blockedReadyIDs.contains($0.id) && pickerFilters.includesFormat(of: $0)
        }
        matchingInstantCount = if pickerFilters.instantOnly {
            matchingResults.count
        } else if pickerFilters.isActive || isFindingRelease {
            matchingResults.count { $0.isInstantPlaybackCandidate && !blockedReadyIDs.contains($0.id) }
        } else {
            pickerSummary.instant
        }
        let retained = keepingVisibleReadyRows ? retainedReadyPrefix() : []
        let retainedIDs = Set(retained.map(\.id))
        extendPageForReturningVersion(after: retainedIDs)
        guard !retained.isEmpty else {
            visibleResults = Array(matchingResults.prefix(requestedVisibleCount))
            return
        }
        // A lazy filtered prefix can walk the same IDs several times when
        // concatenated. Resolve each additional row once, up to this page.
        var page = retained
        for row in matchingResults {
            if page.count == requestedVisibleCount { break }
            if !retainedIDs.contains(row.id) { page.append(row) }
        }
        visibleResults = page
    }

    // New results can push the edition being compared past the old page.
    // Count in display order, not provider order. Never expand the preview
    // budget or put an old result ahead of the current ready choices.
    private func extendPageForReturningVersion(after retained: Set<TorrentResult.ID>) {
        guard let hint = versionReturn?.hint, readySearchPreview == nil,
              initialVisibleCount > 0, matchingResults.count > requestedVisibleCount,
              !retained.contains(where: { $0.hashValue == hint }) else { return }
        var offset = retained.count
        for row in matchingResults {
            let id = row.id
            if retained.contains(id) { continue }
            if id.hashValue == hint {
                if offset >= requestedVisibleCount {
                    let pageStart = offset - offset % initialVisibleCount
                    requestedVisibleCount = pageStart + min(initialVisibleCount, matchingResults.count - pageStart)
                }
                return
            }
            offset += 1
        }
    }

    private func matchesPickerPresentation(_ source: TorrentResult) -> Bool {
        pickerFilters.includesFormat(of: source) && matchesPickerFormatScope(source)
    }

    private func matchesPickerFormatScope(_ source: TorrentResult) -> Bool {
        guard !pickerFilters.hidesCombinedFiles || !isKnownCombinedFile(source) else { return false }
        guard releaseQuery.isActive else { return true }
        if matchesReleaseName(source.title) { return true }
        guard !settledReleaseAliases.isEmpty,
              let aliases = settledReleaseAliases[PlaybackSourceIdentity(source)] else { return false }
        return aliases.contains(where: matchesReleaseName)
    }

    private func matchesReleaseName(_ title: String) -> Bool {
        if let indexed = indexedReleaseNames[title] { return releaseQuery.matches(indexed) }
        let indexed = SourceReleaseQuery.index(title)
        if indexedReleaseNames.count < 2_048 { indexedReleaseNames[title] = indexed }
        return releaseQuery.matches(indexed)
    }

    private func retainedReadyPrefix() -> [TorrentResult] {
        let previouslyShown = visibleResults.prefix(while: \.isInstantPlaybackCandidate)
        guard !previouslyShown.isEmpty, requestedVisibleCount > 0 else { return [] }
        var pending = Set(previouslyShown.map(\.id))
        var updated: [TorrentResult.ID: TorrentResult] = [:]
        // Use fresh, admitted rows only. Never hold a stale URL or widen
        // filters just to keep something at the same on-screen position.
        for row in matchingResults.prefix(while: \.isInstantPlaybackCandidate) {
            if pending.remove(row.id) != nil { updated[row.id] = row }
            if pending.isEmpty { break }
        }
        return Array(previouslyShown.lazy.compactMap { updated[$0.id] }.prefix(requestedVisibleCount))
    }
}

@Observable
@MainActor
final class DebridResolverState {
    var streams: [StreamInfo] = []

    func appendStreamIfNeeded(_ stream: StreamInfo) {
        let variant = PlayerSessionRouting.sessionVariant(stream, alongside: streams)
        guard !streams.contains(where: { $0.id == variant.id }) else { return }
        streams.append(variant)
    }

    func clearStreams() {
        streams = []
    }
}

enum DownloadButtonState: Sendable, Equatable {
    case idle
    case resolving
    case downloading
    case paused
    case completed
    case failed
}

struct DetailSourceDownloadKey: Hashable, Sendable {
    let mediaID: String
    let mediaType: MediaType
    let episodeID: String?
    let episode: EpisodePlaybackCoordinate?
    let infoHash: String
    let authority: StreamResolutionAuthority
}

/// One season pack can supply several independent files. Keep each file's
/// button and async completion tied to the episode that requested it.
struct DetailSourceDownloads {
    private struct Entry {
        let requestID: UUID
        var state: DownloadButtonState
        var taskID: String?
        /// A failure Retry can't change (`DownloadRetryPolicy`): its reason.
        var retryRefusal: String? = nil
    }

    private var entries: [DetailSourceDownloadKey: Entry] = [:]

    func state(for key: DetailSourceDownloadKey) -> DownloadButtonState {
        entries[key]?.state ?? .idle
    }

    func retryRefusal(for key: DetailSourceDownloadKey) -> String? {
        entries[key].flatMap { $0.state == .failed ? $0.retryRefusal : nil }
    }

    var taskIDs: [DetailSourceDownloadKey: String] { entries.compactMapValues(\.taskID) }

    mutating func begin(for key: DetailSourceDownloadKey) -> UUID? {
        let state = state(for: key)
        guard state == .idle || (state == .failed && retryRefusal(for: key) == nil) else { return nil }
        let requestID = UUID()
        entries[key] = Entry(requestID: requestID, state: .resolving)
        return requestID
    }

    mutating func update(_ key: DetailSourceDownloadKey, requestID: UUID, state: DownloadButtonState, taskID: String? = nil,
                         retryRefusal: String? = nil) {
        guard entries[key]?.requestID == requestID else { return }
        if state == .idle {
            entries[key] = nil
        } else {
            entries[key] = Entry(requestID: requestID, state: state, taskID: taskID,
                                 retryRefusal: state == .failed ? retryRefusal : nil)
        }
    }

    @discardableResult
    mutating func refresh(_ snapshot: [String: DownloadStatus], for requested: [DetailSourceDownloadKey: String],
                          retryRefusals: [String: String] = [:]) -> Bool {
        var changed = false
        for (key, taskID) in requested {
            guard let entry = entries[key], entry.taskID == taskID else { continue }
            let state: DownloadButtonState
            switch snapshot[taskID] {
            case .completed: state = .completed
            case .failed, .cancelled: state = .failed
            case .queued, .resolving, .downloading: state = .downloading
            case .paused: state = .paused
            case nil: state = .idle
            }
            let refusal = state == .failed ? retryRefusals[taskID] : nil
            guard state != entry.state || refusal != entry.retryRefusal else { continue }
            changed = true
            if state == .idle {
                entries[key] = nil
            } else {
                entries[key]?.state = state
                entries[key]?.retryRefusal = refusal
            }
        }
        return changed
    }
}

@Observable
@MainActor
final class MediaLibraryState {
    var watchHistory: WatchHistory?
    var isInWatchlist = false
    var isInFavorites = false
    var watchlistFolders: [LibraryFolder] = []
    var favoriteFolders: [LibraryFolder] = []
    var statusMessage: String?
}
