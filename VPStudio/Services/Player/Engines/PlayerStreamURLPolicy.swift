import Foundation

enum PlayerStreamURLPolicy {
    static func isPlayable(_ url: URL) -> Bool {
        guard !StreamInfo.isSourcePlaceholder(url) else { return false }
        if url.isFileURL {
            return !url.path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }

        return TorrentResult.normalizedDirectStreamURLString(url.absoluteString) != nil
    }

    static func permitsResolvedDestination(_ url: URL) -> Bool {
        permitsResolvedDestination(url, lookup: PublicNetworkHostResolver.systemNumericAddresses)
    }

    static func permitsResolvedDestination(_ url: URL, lookup: PublicNetworkHostResolver.NumericAddressLookup) -> Bool {
        if url.isFileURL {
            return true
        }
        guard isPlayable(url) else {
            return false
        }
        return PublicNetworkHostResolver.allowsResolvedDestination(for: url, lookup: lookup)
    }

    static func permitsResolvedDestination(_ stream: StreamInfo) -> Bool {
        permitsResolvedDestination(stream, lookup: PublicNetworkHostResolver.systemNumericAddresses)
    }

    static func permitsResolvedDestination(_ stream: StreamInfo, lookup: PublicNetworkHostResolver.NumericAddressLookup) -> Bool {
        guard stream.sourceInput == nil, !StreamInfo.isSourcePlaceholder(stream.streamURL) else { return false }
        if stream.isTrustedConfiguredServerURL {
            return isTrustedConfiguredServerURL(stream.streamURL, sameOriginAs: stream.streamURL)
        }
        return permitsResolvedDestination(stream.streamURL, lookup: lookup)
    }

    static func isPlayable(_ stream: StreamInfo) -> Bool {
        if stream.sourceInput != nil || StreamInfo.isSourcePlaceholder(stream.streamURL) { return false }
        guard URL(string: stream.streamURL.absoluteString) != nil else {
            return false
        }
        if stream.isTrustedConfiguredServerURL {
            return isTrustedConfiguredServerURL(stream.streamURL, sameOriginAs: stream.streamURL)
        }
        return isPlayable(stream.streamURL)
    }

    static func isLaunchable(_ stream: StreamInfo, fileManager: FileManager = .default) -> Bool {
        // Admission of an opaque capability is not approval of a network URL.
        if stream.sourceInput != nil {
            let url = stream.streamURL
            return StreamInfo.isSourcePlaceholder(url) && url.scheme?.lowercased() == "https"
                && url.user == nil && url.password == nil && url.port == nil && url.query == nil && url.fragment == nil
                && url.path.count > 1 && stream.requestHeaders?.isEmpty != false && stream.recoveryContext == nil
        }
        guard isPlayable(stream) else {
            return false
        }

        guard stream.streamURL.isFileURL else {
            return true
        }

        guard let values = try? stream.streamURL.resourceValues(forKeys: [
            .isRegularFileKey,
            .isSymbolicLinkKey,
            .isDirectoryKey,
        ]) else {
            return false
        }

        return values.isRegularFile == true
            && values.isSymbolicLink != true
            && values.isDirectory != true
            && fileManager.fileExists(atPath: stream.streamURL.path)
            && stream.savedResumeFileIsUnchanged
            && stream.verifiedNative3DFileIsUnchanged
    }

    static func allowsRedirect(to request: URLRequest, trustedServerOrigin: URL? = nil,
        lookup: PublicNetworkHostResolver.NumericAddressLookup = PublicNetworkHostResolver.systemNumericAddresses) -> Bool {
        guard let url = request.url else {
            return false
        }
        if let trustedServerOrigin {
            return isTrustedConfiguredServerURL(url, sameOriginAs: trustedServerOrigin)
        }
        return permitsResolvedDestination(url, lookup: lookup)
    }

    static func permitsFinalResponseURL(_ url: URL?, trustedServerOrigin: URL? = nil,
        lookup: PublicNetworkHostResolver.NumericAddressLookup = PublicNetworkHostResolver.systemNumericAddresses) -> Bool {
        guard let url else {
            return false
        }
        if let trustedServerOrigin {
            return isTrustedConfiguredServerURL(url, sameOriginAs: trustedServerOrigin)
        }
        return permitsResolvedDestination(url, lookup: lookup)
    }

    static func sanitizedPlaybackRequestHeaders(_ headers: [String: String]?) -> [String: String] {
        StreamInfo.normalizedRequestHeaders(headers) ?? [:]
    }

    /// Same-origin test for a capability minted by a server the user explicitly configured.
    ///
    /// Deliberately shared with `DownloadRedirectPolicy` rather than reimplemented there: this
    /// is the one rule that decides whether a private-network origin may be contacted, and two
    /// copies of it would drift into two different security postures.
    static func isTrustedConfiguredServerURL(_ url: URL, sameOriginAs origin: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host?.lowercased(),
              !host.isEmpty,
              url.user == nil,
              url.password == nil,
              url.query == nil,
              url.fragment == nil,
              scheme == origin.scheme?.lowercased(),
              host == origin.host?.lowercased(),
              effectivePort(for: url) == effectivePort(for: origin) else {
            return false
        }
        return true
    }

    private static func effectivePort(for url: URL) -> Int? {
        if let port = url.port { return port }
        switch url.scheme?.lowercased() {
        case "http": return 80
        case "https": return 443
        default: return nil
        }
    }
}
