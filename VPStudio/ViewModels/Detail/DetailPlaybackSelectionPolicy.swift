import Foundation

struct DetailPrimaryPlaybackIdentity: Hashable, Sendable {
    let mediaID: String
    let type: MediaType
    let episodeID: String?
    let checkpointID: String?
    let checkpointDate: Date?
    let revision: UInt64
}

struct DetailNextPlaybackAction: Equatable, Sendable {
    let origin: DetailPrimaryPlaybackIdentity
    let episode: Episode
}

enum DetailPrimaryPlaybackSource {
    case downloaded(StreamInfo)
    case instant(StreamInfo, release: TorrentResult)
    case savedResume(StreamInfo, position: TimeInterval)
    case savedResumeFailed(ContinueWatchingResumeError)
    case noInstantSource
    case noReadySourceForPlaybackMode(PlayerPlaybackMode)
    case noPlayableDownloadOrReadySource(PlayerPlaybackMode)
    case savedDownloadUnavailable(mode: PlayerPlaybackMode?)
    case downloadLibraryUnavailable
    case playbackSettingsUnavailable
    case readyLinkTimedOut
    case resolutionFailed
    case superseded
}

enum DetailManualPlaybackSource: Sendable {
    case ready(StreamInfo)
    case readyLinkTimedOut
    case failed
    case superseded
}

enum DetailSourceLimitsAdmission: Equatable {
    case allowed, excluded, unavailable, superseded

    var message: String? {
        switch self {
        case .excluded: "This version no longer matches your saved source limits. Choose another source."
        case .unavailable: "Couldn’t check your saved source limits. Nothing opened. Try again."
        case .allowed, .superseded: nil
        }
    }
}

enum DetailInstantPlayback {
    typealias ReadyAlternate = @MainActor (TorrentResult, Set<DetailInstantSourceIdentity>,
        AutomaticPlaybackSourceBudget.DirectFallbackScope, ContinuousClock.Instant) async -> TorrentResult?

    static let maximumAttempts = AutomaticPlaybackSourceBudget.maximumAttempts
    static let foregroundBudget = AutomaticPlaybackSourceBudget.foreground
    static let readyLinkBudget = AutomaticPlaybackSourceBudget.readyLink
    static let downloadCheckGrace: Duration = .milliseconds(1_250)

    private enum CheckedLink: Sendable {
        case missing
        case admitted(StreamInfo)
        case unsupported(StreamInfo, PlayerPlaybackMode)
        case settingsUnavailable
    }

    private enum LinkEvent: Sendable {
        case preferred(CheckedLink)
        case alternate(TorrentResult, CheckedLink)
        case expired
    }

    @MainActor
    static func resolve(
        deadline: ContinuousClock.Instant = ContinuousClock.now + foregroundBudget,
        perLinkBudget: Duration = readyLinkBudget,
        nextReady: (Set<DetailInstantSourceIdentity>) async -> TorrentResult?,
        nextAlternate: ReadyAlternate? = nil,
        stillSelected: @escaping @MainActor () -> Bool,
        refreshPlaybackRoute: @escaping @MainActor (@MainActor () -> Bool) async throws -> Void = { _ in },
        unavailablePlaybackMode: @escaping @MainActor (StreamInfo) -> PlayerPlaybackMode? = { _ in nil },
        onUnsupportedReadyFile: (TorrentResult, StreamInfo, PlayerPlaybackMode) -> Void = { _, _, _ in },
        resolveCachedBackup: (@MainActor (TorrentResult, DebridServiceType, @MainActor () -> Bool) async -> StreamInfo?)? = nil,
        resolveSource: @escaping @MainActor (TorrentResult, @MainActor () -> Bool) async -> StreamInfo?
    ) async -> DetailPrimaryPlaybackSource {
        var attempted = Set<DetailInstantSourceIdentity>()
        var unavailableMode: PlayerPlaybackMode?
        var timedOut = false
        while attempted.count < maximumAttempts {
            guard !Task.isCancelled, stillSelected() else { return .superseded }
            guard ContinuousClock.now < deadline else { break }
            let candidate = await nextReady(attempted)
            guard !Task.isCancelled, stillSelected() else { return .superseded }
            guard ContinuousClock.now < deadline else { break }
            guard let source = candidate, source.isInstantPlaybackCandidate,
                  attempted.insert(.init(source)).inserted else { break }
            let startedAt = ContinuousClock.now
            let linkDeadline = min(deadline, startedAt + perLinkBudget)
            let broaderGrace = startedAt + AutomaticPlaybackSourceBudget.differentFormatGrace
            func ownsLink() -> Bool {
                !Task.isCancelled && ContinuousClock.now < linkDeadline && stillSelected()
            }
            func checkLink(_ row: TorrentResult, on backup: DebridServiceType? = nil) async -> CheckedLink {
                guard ownsLink() else { return .missing }
                let resolved = if let backup { await resolveCachedBackup?(row, backup, ownsLink) }
                    else { await resolveSource(row, ownsLink) }
                guard let stream = resolved, ownsLink(),
                      PlayerStreamURLPolicy.isLaunchable(stream) else { return .missing }
                // Engine settings can be saved while the provider prepares its
                // reply. The recheck belongs to this attempt's deadline too.
                do {
                    try await refreshPlaybackRoute(ownsLink)
                    guard ownsLink() else { return .missing }
                    return unavailablePlaybackMode(stream).map { .unsupported(stream, $0) } ?? .admitted(stream)
                } catch {
                    return ownsLink() ? .settingsUnavailable : .missing
                }
            }
            var preferredPending = true
            var alternatePending = false
            let (events, updates) = AsyncStream<LinkEvent>.makeStream(bufferingPolicy: .bufferingOldest(3))
            let lookup = Task { @MainActor in
                // Wake the caller even if the selection changed inside the resolver.
                updates.yield(.preferred(await checkLink(source)))
            }
            let timer = Task { @MainActor in
                do { try await ContinuousClock().sleep(until: linkDeadline) } catch { return }
                updates.yield(.expired)
            }
            func startAlternate(after grace: ContinuousClock.Instant) -> Task<Void, Never>? {
                guard let nextAlternate, source.requiresDebridResolution, attempted.count < maximumAttempts,
                      grace < linkDeadline else { return nil }
                let excluded = attempted
                return Task { @MainActor in
                    @MainActor func waitForGrace(_ instant: ContinuousClock.Instant) async -> Bool {
                        if ContinuousClock.now < instant {
                            do { try await ContinuousClock().sleep(until: instant) } catch { return false }
                        }
                        return ownsLink()
                    }
                    @MainActor func findAlternate(scope: AutomaticPlaybackSourceBudget.DirectFallbackScope,
                                                  before limit: ContinuousClock.Instant) async -> (TorrentResult, DebridServiceType?)? {
                        guard ownsLink(), ContinuousClock.now < limit,
                              let row = await nextAlternate(source, excluded, scope, limit), ownsLink() else { return nil }
                        if AutomaticPlaybackSourceBudget.canUseDirectFallback(row, whileWaitingFor: source, scope: scope) {
                            return (row, nil)
                        }
                        if resolveCachedBackup != nil, let provider = AutomaticPlaybackSourceBudget.confirmedBackupProvider(for: row, whileWaitingFor: source) {
                            return (row, provider)
                        }
                        return nil
                    }
                    guard await waitForGrace(grace) else { return }
                    var candidate = await findAlternate(scope: .matchingFormat, before: min(broaderGrace, linkDeadline))
                    if candidate == nil, broaderGrace < linkDeadline, await waitForGrace(broaderGrace) {
                        candidate = await findAlternate(scope: .anyKnownFormat, before: linkDeadline)
                    }
                    guard let (row, provider) = candidate, ownsLink(), attempted.insert(.init(row)).inserted else { return }
                    // Only a direct file or a different release confirmed on
                    // a different provider may overlap the preferred request.
                    alternatePending = true
                    updates.yield(.alternate(row, await checkLink(row, on: provider)))
                }
            }
            var alternate = startAlternate(after: startedAt + AutomaticPlaybackSourceBudget.directLinkGrace)
            defer {
                updates.finish()
                lookup.cancel()
                alternate?.cancel()
                timer.cancel()
            }

            func result(for link: CheckedLink, from candidate: TorrentResult) -> DetailPrimaryPlaybackSource? {
                switch link {
                case .missing: return nil
                case .admitted(let stream): return .instant(stream, release: candidate)
                case .unsupported(let stream, let mode):
                    unavailableMode = mode
                    onUnsupportedReadyFile(candidate, stream, mode)
                    return nil
                case .settingsUnavailable: return .playbackSettingsUnavailable
                }
            }
            waiting: for await event in events {
                guard !Task.isCancelled, stillSelected() else { return .superseded }
                if ContinuousClock.now >= linkDeadline {
                    timedOut = true
                    break waiting
                }
                switch event {
                case .preferred(let link):
                    preferredPending = false
                    if let outcome = result(for: link, from: source) { return outcome }
                    // A refusal cannot retire an already-started alternate
                    // attempt. Don't wait for mere discovery or a grace timer.
                    if !alternatePending { break waiting }
                case .alternate(let candidate, let link):
                    alternatePending = false
                    if let outcome = result(for: link, from: candidate) { return outcome }
                    if !preferredPending { break waiting }
                    // A failed alternate link should not hold another ready
                    // file behind the preferred provider's deadline.
                    alternate = startAlternate(after: ContinuousClock.now)
                case .expired:
                    timedOut = true
                    break waiting
                }
            }
            guard !Task.isCancelled, stillSelected() else { return .superseded }
        }
        if timedOut { return .readyLinkTimedOut }
        if let unavailableMode { return .noReadySourceForPlaybackMode(unavailableMode) }
        return attempted.isEmpty ? .noInstantSource : .resolutionFailed
    }
}

typealias DetailInstantSourceIdentity = PlaybackSourceIdentity

/// Pure selectors for one-tap playback decisions on the Detail surface.
///
/// Kept free of actor isolation / networking so the "play the best cached
/// source" choice can be unit-tested deterministically. Cache status is only
/// known after async debrid enrichment, so callers must treat a `nil` result as
/// "no confirmed-cached source yet — land on Detail, do not force-play".
enum DetailPlaybackSelectionPolicy {
    /// Returns the highest-priority admitted direct or confirmed-cached
    /// source, or `nil` if nothing can start without waiting for a transfer.
    ///
    /// Prefer the saved target resolution when it is available, otherwise pick
    /// the best admitted ready source. The manual picker retains its own order.
    nonisolated static func bestCachedResult(
        from results: [TorrentResult],
        preferredQuality: VideoQuality = .unknown,
        preferCached: Bool = true,
        preferAtmos: Bool = true,
        hdrPreference: HDRPreference = .auto,
        excluding attempted: Set<DetailInstantSourceIdentity> = [],
        isEligible: (TorrentResult) -> Bool = { _ in true }
    ) -> TorrentResult? {
        TorrentRanking.bestReadySource(
            results,
            preferredQuality: preferredQuality, preferCached: preferCached,
            preferAtmos: preferAtmos, hdrPreference: hdrPreference
        ) { (attempted.isEmpty || !attempted.contains(.init($0))) && isEligible($0) }
    }
}
