import Foundation

enum PlayerStreamLinkRefreshPlan: Equatable, Sendable {
    case replace(StreamInfo)
    case renewReadyLink(StreamRecoveryContext)
}

enum PlayerStreamLinkRecovery {
    /// A new URL need not be a different cut. Require evidence that the
    /// renewal represents the same file before reusing its caption clock.
    static func retainsLoadedSubtitles(replacing previous: StreamInfo, with renewed: StreamInfo) -> Bool {
        guard !previous.fileName.isEmpty, previous.fileName == renewed.fileName else { return false }
        if let priorBytes = previous.recoveryContext?.resolvedFileSizeBytes ?? previous.sizeBytes,
           let nextBytes = renewed.recoveryContext?.resolvedFileSizeBytes ?? renewed.sizeBytes,
           priorBytes != nextBytes {
            return false
        }
        // The UI stream ID discards the query, which can select an entirely
        // different file. Without resolved evidence only reuse the same request.
        if previous.id == renewed.id, previous.streamURL == renewed.streamURL,
           previous.requestHeaders == renewed.requestHeaders,
           previous.recoveryContext == renewed.recoveryContext {
            return true
        }
        guard let prior = previous.recoveryContext, let next = renewed.recoveryContext,
              !prior.infoHash.isEmpty, prior.infoHash == next.infoHash,
              prior.mediaID == next.mediaID, prior.mediaType == next.mediaType,
              prior.seasonNumber == next.seasonNumber, prior.episodeNumber == next.episodeNumber,
              prior.effectiveResolutionAuthority == next.effectiveResolutionAuthority,
              let path = prior.resolvedFileName, !path.isEmpty, path == next.resolvedFileName,
              let bytes = prior.resolvedFileSizeBytes, bytes > 0, bytes == next.resolvedFileSizeBytes else { return false }
        return true
    }

    static func attemptTrackingKey(for stream: StreamInfo) -> String {
        guard let context = normalizedRecoveryContext(for: stream) else {
            return stream.id
        }

        let service = (context.resolvedDebridServiceType ?? context.preferredService)?.rawValue ?? stream.debridService
        let season = context.seasonNumber.map(String.init) ?? "-"
        let episode = context.episodeNumber.map(String.init) ?? "-"
        return "\(service)|\(context.infoHash)|s\(season)|e\(episode)"
    }

    static func refreshPlan(for stream: StreamInfo, priorAttempts: Int) -> PlayerStreamLinkRefreshPlan? {
        refreshPlan(
            for: stream,
            priorAttempts: priorAttempts,
            qaRefreshURL: QARuntimeOptions.sampleRefreshURL
        )
    }

    static func refreshPlan(
        for stream: StreamInfo,
        priorAttempts: Int,
        qaRefreshURL: URL?
    ) -> PlayerStreamLinkRefreshPlan? {
        guard stream.sourceInput == nil, priorAttempts == 0 else { return nil }

        if stream.debridService == "qa-sample",
           let qaRefreshURL {
            return .replace(stream.withStreamURL(qaRefreshURL))
        }

        return readyLinkPlan(for: stream, priorAttempts: priorAttempts)
    }

    /// Recovery borrows only the same ready file. A decoder failure doesn't
    /// authorize selecting another provider or creating/removing a transfer.
    static func readyLinkPlan(for stream: StreamInfo, priorAttempts: Int) -> PlayerStreamLinkRefreshPlan? {
        try? readyLink(for: stream, priorAttempts: priorAttempts).get()
    }

    /// Why the same ready file can't be renewed, named for the playback
    /// trace: no URL, token, title or file name.
    enum ReadyLinkIneligibility: String, Error, Equatable {
        case alreadyRenewed = "already-renewed"
        case localFile = "local-file"
        case noRecoveryContext = "no-recovery-context"
        case invalidInfoHash = "invalid-info-hash"
        case fileNameDiffers = "file-name-differs"
        case fileSizeDiffers = "file-size-differs"
        case noProvider = "no-provider"
        case noReadyTransfer = "no-ready-transfer"
    }

    static func readyLinkIneligibility(for stream: StreamInfo, priorAttempts: Int) -> ReadyLinkIneligibility? {
        if case .failure(let reason) = readyLink(for: stream, priorAttempts: priorAttempts) { return reason }
        return nil
    }

    private static func readyLink(for stream: StreamInfo,
                                  priorAttempts: Int) -> Result<PlayerStreamLinkRefreshPlan, ReadyLinkIneligibility> {
        guard priorAttempts == 0 else { return .failure(.alreadyRenewed) }
        guard stream.sourceInput == nil, !stream.streamURL.isFileURL else { return .failure(.localFile) }
        guard var context = normalizedRecoveryContext(for: stream) else { return .failure(.noRecoveryContext) }
        guard DebridHashValidator.normalizedInfoHash(context.infoHash) != nil else { return .failure(.invalidInfoHash) }
        guard let name = context.resolvedFileName, !name.isEmpty, stream.fileName == name else {
            return .failure(.fileNameDiffers)
        }
        guard let bytes = context.resolvedFileSizeBytes, bytes > 0,
              stream.sizeBytes.map({ $0 == bytes }) ?? true else { return .failure(.fileSizeDiffers) }
        guard let provider = context.resolvedDebridServiceType else { return .failure(.noProvider) }
        if context.effectiveResolutionAuthority == .localDebrid {
            guard DebridReadyTransferReference(context: context) != nil else { return .failure(.noReadyTransfer) }
        }
        context.preferredService = provider
        context.reuseExistingTransferOnly = true
        context.magnetURI = nil
        return .success(.renewReadyLink(context))
    }

    @MainActor
    static func resolveWithinDeadline(
        _ plan: PlayerStreamLinkRefreshPlan,
        replacing stale: StreamInfo,
        budget: Duration,
        using resolveStream: @escaping @MainActor @Sendable (StreamRecoveryContext) async throws -> StreamInfo
    ) async -> PlayerStreamLinkRecoveryOutcome {
        let deadline = ContinuousClock.now.advanced(by: budget)
        do {
            let renewed = try await AutomaticPlaybackSourceBudget.resolveLink(until: deadline) {
                try await resolve(plan, replacing: stale, using: resolveStream)
            }
            return .refreshed(renewed)
        } catch {
            if Task.isCancelled { return .cancelled }
            let timedOut = ContinuousClock.now >= deadline
            // Redacted: the provider's error can quote the link or its token.
            PlaybackTrace.emit("link renewal \(timedOut ? "timed out" : "failed"): \(IndexerLogSanitizer.redactedErrorMessage(error))")
            return timedOut ? .timedOut : .failed
        }
    }

    @MainActor
    static func resolve(_ plan: PlayerStreamLinkRefreshPlan, replacing stale: StreamInfo,
                        using resolveStream: (StreamRecoveryContext) async throws -> StreamInfo) async throws -> StreamInfo {
        try Task.checkCancellation()
        switch plan {
        case .replace(let replacement):
            return replacement
        case .renewReadyLink(let context):
            guard plan == readyLinkPlan(for: stale, priorAttempts: 0) else {
                throw DebridReadyTransferReference.unavailable(because: "plan changed")
            }
            let stream = try await resolveStream(context)
            try Task.checkCancellation()
            if let mismatch = readyFileMismatch(at: stream, replacing: stale, context: context) {
                throw DebridReadyTransferReference.unavailable(because: "renewed \(mismatch)")
            }
            return stream.inheriting3DClaim(from: stale)
        }
    }

    static func isSameReadyFile(at stream: StreamInfo, replacing stale: StreamInfo, context: StreamRecoveryContext) -> Bool {
        readyFileMismatch(at: stream, replacing: stale, context: context) == nil
    }

    /// Why a renewed link can't replace the stale one, in plain words for the
    /// playback trace (nil when it can). "link unchanged" is the provider
    /// handing back the very link that failed, which renews nothing.
    static func readyFileMismatch(at stream: StreamInfo, replacing stale: StreamInfo,
                                  context: StreamRecoveryContext) -> String? {
        guard stream.streamURL != stale.streamURL else { return "link unchanged" }
        guard !stream.streamURL.isFileURL else { return "local file" }
        guard stream.sizeBytes == context.resolvedFileSizeBytes else { return "size differs" }
        guard let renewed = stream.recoveryContext else { return "no renewed context" }
        guard renewed.reuseExistingTransferOnly == true else { return "not limited to the transfer" }
        guard renewed.resolvedDebridServiceType == context.preferredService else { return "provider differs" }
        guard context.effectiveResolutionAuthority == .yawfStream || renewed.torrentId == context.torrentId else {
            return "transfer differs"
        }
        guard retainsLoadedSubtitles(replacing: stale, with: stream) else { return "file name differs" }
        guard PlayerStreamURLPolicy.isLaunchable(stream) else { return "link not launchable" }
        return nil
    }

    private static func normalizedRecoveryContext(for stream: StreamInfo) -> StreamRecoveryContext? {
        guard var context = stream.recoveryContext else { return nil }

        if context.preferredService == nil {
            context.preferredService = TorBoxPlaybackPolicy.preferredService(for: stream)
        }

        return context
    }
}
